// LCAppUpdater — Tweaks tab UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"
#import "LCUpdaterTweakMovePolicy.h"

/// Manager import entry points (prepare/install deb,
/// import local/dylib, replace) do their file IO —
/// extraction, whole-file reads, copies, hashing —
/// synchronously on the caller's queue and only bounce
/// the completion to main (Tweaks.h thread contract).
/// Every UI call site therefore starts them off-main;
/// calling one from a main-queue completion froze the
/// UI for the whole import (route-C M11).
static void LCUpdaterDispatchImportWork(void (^work)(void)) {
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
        work);
}

/// Interactive-dismiss resolution for a presented card /
/// sheet whose caller holds state until an action runs:
/// an iPad popover outside-tap (or a swipe-dismissed
/// card) runs no UIAlertAction handler, so without this
/// the caller's completion never fired and its queue /
/// in-flight flag wedged for the page's life (route-C
/// M10). Programmatic dismissal after an action does
/// not call this; the caller's exactly-once guard
/// covers any overlap.
@interface LCUpdaterDismissResolver
    : NSObject <UIAdaptivePresentationControllerDelegate,
                UIPopoverPresentationControllerDelegate>
@property (nonatomic, copy) void (^onDismiss)(void);
/// Delegate replaced on the presentation controller:
/// forwarded to, never silently dropped (the source
/// editor sets itself as delegate in viewDidAppear).
@property (nonatomic, weak) id<UIAdaptivePresentationControllerDelegate>
    previousPresentationDelegate;
@property (nonatomic, weak) id<UIPopoverPresentationControllerDelegate>
    previousPopoverDelegate;
@end
@implementation LCUpdaterDismissResolver
- (void)presentationControllerWillDismiss:
    (UIPresentationController *)presentationController {
    if ([self.previousPresentationDelegate respondsToSelector:
            @selector(presentationControllerWillDismiss:)]) {
        [self.previousPresentationDelegate
            presentationControllerWillDismiss:presentationController];
    }
}
- (void)presentationControllerDidDismiss:
    (UIPresentationController *)presentationController {
    if ([self.previousPresentationDelegate respondsToSelector:
            @selector(presentationControllerDidDismiss:)]) {
        [self.previousPresentationDelegate
            presentationControllerDidDismiss:presentationController];
    }
    if (self.onDismiss) { self.onDismiss(); }
}
// No popoverPresentationControllerWillDismissPopover: in
// UIPopoverPresentationControllerDelegate; the will-dismiss
// signal is presentationControllerWillDismiss: above.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
- (void)popoverPresentationControllerDidDismissPopover:
    (UIPopoverPresentationController *)popoverController {
    if ([self.previousPopoverDelegate respondsToSelector:
            @selector(popoverPresentationControllerDidDismissPopover:)]) {
        [self.previousPopoverDelegate
            popoverPresentationControllerDidDismissPopover:
                popoverController];
    }
    if (self.onDismiss) { self.onDismiss(); }
}
#pragma clang diagnostic pop
@end
static void LCUpdaterResolveOnInteractiveDismiss(
        UIViewController *controller, void (^onDismiss)(void)) {
    if (!controller || !onDismiss) {
        return;
    }
    LCUpdaterDismissResolver *resolver =
        [[LCUpdaterDismissResolver alloc] init];
    resolver.onDismiss = onDismiss;
    static const void *kResolverKey = &kResolverKey;
    objc_setAssociatedObject(controller, kResolverKey, resolver,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    resolver.previousPresentationDelegate =
        controller.presentationController.delegate;
    controller.presentationController.delegate = resolver;
    // An action sheet on iPad presents as a popover even
    // though modalPresentationStyle stays Automatic, so
    // test the presentation controller's class, not the
    // style, before wiring the popover delegate.
    if ([controller.presentationController
            isKindOfClass:[UIPopoverPresentationController class]] ||
        controller.modalPresentationStyle ==
            UIModalPresentationPopover) {
        resolver.previousPopoverDelegate =
            controller.popoverPresentationController.delegate;
        controller.popoverPresentationController.delegate =
            resolver;
    }
}

/// Our own copy inside UIAddOns (new LC load location).
/// Only this copy may be disabled/deleted from here,
/// after a confirmation: the Update tab disappears on
/// restart. The legacy root copy stays locked.
static BOOL LCUpdaterItemIsUIAddOnsSelf(
    LCUpdaterTweakItem *item) {
    return item.isSelfPlugin &&
        [item.relativePath.lowercaseString
            hasPrefix:@"uiaddons/"];
}

static void LCUpdaterConfirmDisableSelf(
    UIViewController *host, void (^confirm)(void),
    void (^cancel)(void)) {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:
            LCLocalized(@"Disable LCAppUpdater?")
        message:LCLocalized(
            @"This is LCAppUpdater itself. After "
            @"restarting LiveContainer its Update tab "
            @"will disappear. Re-enable it in "
            @"LiveContainer's plugin manager to get "
            @"it back.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
        style:UIAlertActionStyleCancel
        handler:^(__unused UIAlertAction *action) {
            if (cancel) cancel();
        }]];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Disable")
        style:UIAlertActionStyleDestructive
        handler:^(__unused UIAlertAction *action) {
            if (confirm) confirm();
        }]];
    LCUpdaterPresentFromHost(host, alert);
}

#pragma mark - Tweak row display

/// YES when `text` is dotted digits only ("1.0.49") with at
/// least `minComponents` components. No sign, no build suffix.
static BOOL LCUpdaterIsDottedVersion(NSString *text,
                                     NSUInteger minComponents) {
    if (!text.length) {
        return NO;
    }
    NSArray<NSString *> *parts = [text componentsSeparatedByString:@"."];
    if (parts.count < minComponents) {
        return NO;
    }
    for (NSString *part in parts) {
        if (!part.length) {
            return NO;
        }
        for (NSUInteger i = 0; i < part.length; i++) {
            unichar c = [part characterAtIndex:i];
            if (c < '0' || c > '9') {
                return NO;
            }
        }
    }
    return YES;
}

/// Splits a model display name ("Foo_v1.0.49.dylib", already
/// ".disabled"-stripped by the manager, but stripped again here
/// defensively) into the row title ("Foo") and the version
/// carried by the file name ("1.0.49", no "v"), either of which
/// may be nil/unchanged when nothing unambiguous is present.
/// Display only: the model name, file name and relative path
/// are never rewritten, so rename/delete/manage keep operating
/// on the real file.
///
/// Version suffixes stripped, conservatively:
///   Foo_v1.0.49 / Foo-v1.2   ("v" + dotted, >= 2 components)
///   Foo_1.0.49  / Foo-1.0.49 (bare dotted, >= 3 components;
///                             "Foo_1.2" is left alone, it is
///                             as likely part of the name)
/// "Foo_v2", "Foo_2024", "Foo_v1.0-beta" are left untouched.
static void LCUpdaterTweakDisplayParts(NSString *displayName,
                                       NSString **outName,
                                       NSString **outVersion) {
    NSString *name = displayName ?: @"";
    NSString *version = nil;
    // ".disabled" may trail the whole name (Foo.dylib.disabled)
    // or, in hand-renamed files, sit before the extension.
    for (int pass = 0; pass < 2; pass++) {
        if ([name.lowercaseString hasSuffix:@".disabled"]) {
            name = [name substringToIndex:name.length - @".disabled".length];
        }
        if ([name.lowercaseString hasSuffix:@".dylib"]) {
            name = [name substringToIndex:name.length - @".dylib".length];
        }
    }
    NSRange separator = [name rangeOfCharacterFromSet:
        [NSCharacterSet characterSetWithCharactersInString:@"_-"]
        options:NSBackwardsSearch];
    if (separator.location != NSNotFound && separator.location > 0) {
        NSString *tail = [name substringFromIndex:separator.location + 1];
        NSString *candidate = nil;
        if (tail.length > 1 &&
            ([tail hasPrefix:@"v"] || [tail hasPrefix:@"V"]) &&
            LCUpdaterIsDottedVersion([tail substringFromIndex:1], 2)) {
            candidate = [tail substringFromIndex:1];
        } else if (LCUpdaterIsDottedVersion(tail, 3)) {
            candidate = tail;
        }
        if (candidate.length) {
            NSString *base = [[name substringToIndex:separator.location]
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet characterSetWithCharactersInString:@"_- "]];
            if (base.length) {
                name = base;
                version = candidate;
            }
        }
    }
    if (outName) {
        *outName = name.length ? name : (displayName ?: @"");
    }
    if (outVersion) {
        *outVersion = version;
    }
}

/// "v1.0.49" label for a version from the file name or the
/// bound source. A leading digit gains the "v"; an existing
/// "v"/"V" before a digit is normalized; anything else (a tag
/// like "release-3") is shown as-is rather than dressed up as
/// a version it may not be. Nil for empty input.
static NSString *LCUpdaterTweakVersionLabel(NSString *version) {
    NSString *trimmed = [version stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) {
        return nil;
    }
    unichar first = [trimmed characterAtIndex:0];
    if (first >= '0' && first <= '9') {
        return [@"v" stringByAppendingString:trimmed];
    }
    if ((first == 'v' || first == 'V') && trimmed.length > 1) {
        unichar second = [trimmed characterAtIndex:1];
        if (second >= '0' && second <= '9') {
            return [@"v" stringByAppendingString:
                        [trimmed substringFromIndex:1]];
        }
    }
    return trimmed;
}

/// Short meta date ("Dec 19"), in the UI language. The year is
/// omitted by design (row meta); the manage page keeps the
/// full date. Formatter cached per locale identifier per
/// thread: row models now build on the scan queue while the
/// cell fallback runs on main, and NSDateFormatter is not
/// thread-safe, so each thread keeps its own. Language
/// switch changes the identifier, so the cache never serves
/// a stale locale.
static NSString *LCUpdaterTweakShortDate(NSDate *date) {
    if (!date) {
        return nil;
    }
    NSLocale *locale = LCUpdaterUILocale();
    NSMutableDictionary *threadCache =
        [NSThread currentThread].threadDictionary;
    NSDateFormatter *fmt =
        threadCache[@"LCUpdaterTweakShortDateFormatter"];
    NSString *fmtLocaleID =
        threadCache[@"LCUpdaterTweakShortDateLocaleID"];
    if (!fmt ||
        ![fmtLocaleID isEqualToString:locale.localeIdentifier]) {
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = locale;
        fmt.dateFormat =
            [NSDateFormatter dateFormatFromTemplate:@"MMM d"
                                            options:0
                                             locale:locale];
        threadCache[@"LCUpdaterTweakShortDateFormatter"] = fmt;
        threadCache[@"LCUpdaterTweakShortDateLocaleID"] =
            locale.localeIdentifier ?: @"";
    }
    return [fmt stringFromDate:date];
}

/// Deterministic tile color for a tweak/recommended name:
/// FNV-1a over the lowercased cleaned name (NSString -hash is
/// not a cross-launch contract), so the same tweak keeps its
/// color across launches, enable/disable renames and version
/// bumps. Palette is system colors with enough contrast for
/// the white glyph (no yellow/gray).
static NSUInteger LCUpdaterTweakTileColorIndex(NSString *name) {
    const char *bytes = name.lowercaseString.UTF8String ?: "";
    uint32_t hash = 2166136261u;
    for (const unsigned char *p = (const unsigned char *)bytes; *p; p++) {
        hash ^= *p;
        hash *= 16777619u;
    }
    return hash % 8;
}
static UIColor *LCUpdaterTweakTileColor(NSString *name) {
    static NSArray<UIColor *> *palette;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        palette = @[
        LCUpdaterAccentColor(),
        LCUpdaterTilePurpleColor(),
        LCUpdaterTilePinkColor(),
        LCUpdaterTileOrangeColor(),
        LCUpdaterSuccessTextColor(),
        LCUpdaterTileCyanColor(),
        LCUpdaterAccentColor(),
        LCUpdaterDangerColor(),
        ];
    });
    return palette[LCUpdaterTweakTileColorIndex(name) % palette.count];
}

/// Same-value gates for per-cell label writes: assigning the
/// same text/color still invalidates layout/display in the
/// scroll path, so configure skips no-op writes.
static void LCUpdaterSetLabelText(UILabel *label, NSString *text) {
    if (label.text != text && ![label.text isEqualToString:text]) {
        label.text = text;
    }
}
static void LCUpdaterSetLabelColor(UILabel *label, UIColor *color) {
    if (label.textColor != color) {
        label.textColor = color;
    }
}

#pragma mark - Tweaks

@interface LCUpdaterTweakCell : UITableViewCell
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *detailLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) UISwitch *enableSwitch;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) void (^switchHandler)(BOOL enabled);
/// 29pt Settings-style icon tile (shared helper) plus the
/// text-column shift this custom cell needs: its labels are
/// pinned to the content view's leading anchor, not the
/// layout margins the helper adjusts for stock cells, so
/// without the shift the tile would sit under the title.
- (void)applyIconTileSymbol:(NSString *)symbol
                      color:(UIColor *)color
                     dimmed:(BOOL)dimmed;
/// Batch3 density tiers: large 44/r12 name16 (Tweaks
/// root), small 28/r8 name14 (folder page). Glyph color
/// explicit for accent-fill folder tiles.
- (void)applyIconTileSymbol:(NSString *)symbol
                      color:(UIColor *)color
                 glyphColor:(UIColor *)glyphColor
                     dimmed:(BOOL)dimmed
                       size:(CGFloat)size;
- (void)setBadgeText:(NSString *)text;
/// success=green Self/Current badge, else warning-orange
/// Update badge (prototype b-g / b-o).
- (void)setBadgeText:(NSString *)text success:(BOOL)success;
/// Pill style with same-value gate (title + style + content
/// size category); configure always calls this before display.
- (void)applyPillTitle:(NSString *)title style:(LCPillStyle)style;
@end

@implementation LCUpdaterTweakCell {
    NSLayoutConstraint *_textLeadingConstraint;
    NSLayoutConstraint *_textTopConstraint;
    NSLayoutConstraint *_textBottomConstraint;
    UIStackView *_textStack;
    UIImageView *_tileView;
    NSLayoutConstraint *_tileWidth;
    NSLayoutConstraint *_tileHeight;
    NSString *_lastTileSymbol;
    UIColor *_lastTileColor;
    UIColor *_lastTileGlyphColor;
    CGFloat _lastTileSize;
    BOOL _lastTileDimmed;
    BOOL _tileApplied;
    NSString *_lastPillTitle;
    LCPillStyle _lastPillStyle;
    NSString *_lastPillCategory;
    BOOL _pillApplied;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleDefault;
        self.backgroundColor = LCUpdaterPaperColor();
        _titleLabel = [[UILabel alloc] init];
        _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _titleLabel.textColor = LCUpdaterInkColor();
        _titleLabel.numberOfLines = 1;
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _titleLabel.adjustsFontForContentSizeCategory = YES;
        _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _detailLabel = [[UILabel alloc] init];
        _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _detailLabel.textColor = LCUpdaterSecondaryTextColor();
        // Single-line meta ("v1.0.49 · 1.2 MB · Dec 19"),
        // truncating tail; status parts are ordered so the
        // ones that must survive truncation come first.
        _detailLabel.numberOfLines = 1;
        _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _detailLabel.adjustsFontForContentSizeCategory = YES;
        _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCUpdaterMakeRoundActionButton();
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _actionButton.accessibilityHint = LCLocalized(@"Tap to download first, then confirm before updating this tweak");
        _enableSwitch = [[UISwitch alloc] init];
        LCUpdaterStyleSwitch(_enableSwitch);
        [_enableSwitch addTarget:self action:@selector(handleSwitch) forControlEvents:UIControlEventValueChanged];
        _badgeLabel = [[UILabel alloc] init];
        _badgeLabel.font = [UIFont systemFontOfSize:11
                                             weight:UIFontWeightSemibold];
        _badgeLabel.textColor = LCUpdaterAccentColor();
        _badgeLabel.backgroundColor = LCUpdaterAccentFillColor();
        _badgeLabel.textAlignment = NSTextAlignmentCenter;
        _badgeLabel.layer.cornerRadius = 8;
        _badgeLabel.layer.cornerCurve = kCACornerCurveContinuous;
        _badgeLabel.clipsToBounds = YES;
        _badgeLabel.hidden = YES;
        _badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_badgeLabel.widthAnchor
            constraintGreaterThanOrEqualToConstant:36].active = YES;
        [_badgeLabel.heightAnchor
            constraintEqualToConstant:16].active = YES;
        [_badgeLabel setContentHuggingPriority:UILayoutPriorityRequired
                                       forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *titleRow = [[UIStackView alloc]
            initWithArrangedSubviews:@[_titleLabel, _badgeLabel]];
        titleRow.axis = UILayoutConstraintAxisHorizontal;
        titleRow.alignment = UIStackViewAlignmentCenter;
        titleRow.spacing = 8;
        UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[titleRow, _detailLabel]];
        _textStack = text;
        text.axis = UILayoutConstraintAxisVertical;
        text.spacing = 4.0;
        text.translatesAutoresizingMaskIntoConstraints = NO;
        [text setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [text setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        UIStackView *right = [[UIStackView alloc] initWithArrangedSubviews:@[_actionButton, _enableSwitch]];
        right.axis = UILayoutConstraintAxisHorizontal;
        right.spacing = 8.0;
        right.alignment = UIStackViewAlignmentCenter;
        right.translatesAutoresizingMaskIntoConstraints = NO;
        _tileView = [[UIImageView alloc] init];
        _tileView.tag = 0x4C43;
        _tileView.translatesAutoresizingMaskIntoConstraints = NO;
        _tileView.contentMode = UIViewContentModeScaleAspectFit;
        _tileView.clipsToBounds = YES;
        [self.contentView addSubview:_tileView];
        [self.contentView addSubview:text];
        [self.contentView addSubview:right];
        _tileWidth = [_tileView.widthAnchor
            constraintEqualToConstant:kLCDensityLargeIcon];
        _tileHeight = [_tileView.heightAnchor
            constraintEqualToConstant:kLCDensityLargeIcon];
        [NSLayoutConstraint activateConstraints:@[
            [_tileView.leadingAnchor
                constraintEqualToAnchor:self.contentView.leadingAnchor
                               constant:kCellMargin],
            [_tileView.centerYAnchor
                constraintEqualToAnchor:self.contentView.centerYAnchor],
            _tileWidth, _tileHeight,
        ]];
        _textLeadingConstraint =
            [text.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin];
        _textTopConstraint =
            [text.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY];
        _textBottomConstraint =
            [text.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY];
        [NSLayoutConstraint activateConstraints:@[
            _textLeadingConstraint,
            _textTopConstraint,
            _textBottomConstraint,
            [text.trailingAnchor constraintEqualToAnchor:right.leadingAnchor constant:-kTextButtonGap],
            [right.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [right.centerYAnchor constraintEqualToAnchor:self.contentView.centerYAnchor]
        ]];
    }
    return self;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)handleSwitch {
    if (self.switchHandler) {
        self.switchHandler(self.enableSwitch.isOn);
    }
}
- (void)applyPillTitle:(NSString *)title style:(LCPillStyle)style {
    NSString *category =
        self.traitCollection.preferredContentSizeCategory;
    if (_pillApplied && _lastPillStyle == style &&
        [_lastPillTitle isEqualToString:title] &&
        [_lastPillCategory isEqualToString:category]) {
        return;
    }
    _pillApplied = YES;
    _lastPillTitle = [title copy];
    _lastPillStyle = style;
    _lastPillCategory = category;
    LCUpdaterStyleRoundActionButton(self.actionButton,
                                    title, style);
    // Icon-only: verb is the name; callers may overwrite
    // with a richer label after configure.
    self.actionButton.accessibilityLabel = title;
}
- (void)applyIconTileSymbol:(NSString *)symbol
                      color:(UIColor *)color
                     dimmed:(BOOL)dimmed {
    [self applyIconTileSymbol:symbol color:color
                   glyphColor:[UIColor whiteColor]
                       dimmed:dimmed size:kLCDensityLargeIcon];
}
- (void)applyIconTileSymbol:(NSString *)symbol
                      color:(UIColor *)color
                 glyphColor:(UIColor *)glyphColor
                     dimmed:(BOOL)dimmed
                       size:(CGFloat)size {
    if (_tileApplied && _lastTileColor == color &&
        _lastTileGlyphColor == glyphColor &&
        _lastTileSize == size &&
        _lastTileDimmed == dimmed &&
        [_lastTileSymbol isEqualToString:symbol]) {
        return;
    }
    _tileApplied = YES;
    _lastTileSymbol = [symbol copy];
    _lastTileColor = color;
    _lastTileGlyphColor = glyphColor;
    _lastTileSize = size;
    _lastTileDimmed = dimmed;
    _tileView.image = LCUpdaterIconTileImageSized(
        symbol, color, glyphColor, size,
        size >= 44 ? 12 : 8);
    _tileView.hidden = NO;
    _tileWidth.constant = size;
    _tileHeight.constant = size;
    // Text column: large x=72 (16+44+12), small x=52
    // (16+28+8), prototype alignment lines.
    _textLeadingConstraint.constant =
        kCellMargin + size + (size >= 44 ? 12 : 8);
    _titleLabel.font = LCScaledFont(
        size >= 44 ? kLCDensityLargeName : kLCDensitySmallName,
        UIFontWeightSemibold);
    // Full-large row 60: padding 8/8, spacing 4. The
    // size<44 branch is retained only for any legacy
    // small tile call; density constants now alias 44.
    BOOL large = size >= 44;
    _textTopConstraint.constant = large ? kCellPaddingY : 4;
    _textBottomConstraint.constant = large ? -kCellPaddingY : -4;
    _textStack.spacing = large ? 4.0 : 0.0;
    _tileView.alpha = dimmed ? 0.5 : 1.0;
    self.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
}
- (void)setBadgeText:(NSString *)text {
    [self setBadgeText:text success:NO];
}
- (void)setBadgeText:(NSString *)text success:(BOOL)success {
    _badgeLabel.text = text;
    _badgeLabel.hidden = text.length == 0;
    _badgeLabel.textColor = success
        ? LCUpdaterSuccessTextColor()
        : LCUpdaterWarningBadgeTextColor();
    _badgeLabel.backgroundColor = success
        ? LCUpdaterSuccessFillColor()
        : LCUpdaterWarningBadgeFillColor();
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.actionHandler = nil;
    self.switchHandler = nil;
    // Full visual reset: this class backs tweak rows and the
    // recommended/search/import rows (separate reuse ids, but
    // a row must never inherit the previous row's tile color,
    // dimmed title, pill style or accessibility name).
    // Configure re-applies every one of these per row. The
    // tile itself stays (both row kinds always apply one, and
    // the same-value gate then hits across reuse); only its
    // dim alpha resets. The pill is not restyled here either:
    // configure styles it before display, so restyling in
    // prepareForReuse was a second full style per dequeue.
    [self.contentView viewWithTag:0x4C43].alpha = 1.0;
    _lastTileDimmed = NO;
    [self setBadgeText:nil];
    self.titleLabel.text = nil;
    self.titleLabel.textColor = LCUpdaterInkColor();
    self.titleLabel.alpha = 1.0;
    self.detailLabel.text = nil;
    self.detailLabel.textColor = LCUpdaterSecondaryTextColor();
    self.detailLabel.numberOfLines = 1;
    // Hidden until configure: unhiding here flashed the
    // previous row's Update pill / switch for a frame when
    // reloadData landed inside the refresh-control or
    // keyboard animation transaction (video 2026-12-27).
    // Every configure path sets both explicitly.
    self.actionButton.hidden = YES;
    self.actionButton.enabled = YES;
    self.enableSwitch.hidden = YES;
    self.enableSwitch.enabled = YES;
    self.selectionStyle = UITableViewCellSelectionStyleDefault;
    self.accessoryType = UITableViewCellAccessoryNone;
    self.accessibilityLabel = nil;
    self.accessibilityValue = nil;
    self.actionButton.accessibilityLabel = nil;
    self.actionButton.accessibilityHint = nil;
    self.enableSwitch.accessibilityLabel = nil;
}
@end

/// Every tweak on disk: root tweaks plus every folder's tweaks,
/// regardless of which page asked. "Back Up All" / restore used to
/// only see the current page's rows, so folder tweaks were silently
/// skipped from the root (and root tweaks from inside a folder).
/// Plain directory reads; safe off the main queue.
NSArray<LCUpdaterTweakItem *> *LCUpdaterAllTweakItemsOnDisk(void) {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in [manager scanRootItems]) {
        if (item.isFolder) {
            [all addObjectsFromArray:[manager scanFolderItems:item.relativePath]];
        } else {
            [all addObject:item];
        }
    }
    return all;
}

/// Curated recommended tweaks for the root Tweaks page, in
/// display order: {repo: owner/repo, description: localized
/// key}. Descriptions are generic one-liners justified by the
/// repo name only (not verified against the repos); no
/// version/size/star/date is shown, so nothing here can go
/// stale or read as measured data. Install routes through the
/// existing GitHub import flow for the repo, after the
/// conflict-warning card. LCUpdateChecker is listed neutrally
/// like the rest; it overlaps LCAppUpdater's own update
/// checking, which the warning card calls out.
static NSArray<NSDictionary<NSString *, NSString *> *> *
LCUpdaterRecommendedTweaks(void) {
    return @[
        @{@"repo": @"Kan9e/LCGridLayout",
          @"description": @"Grid layout for LiveContainer"},
        @{@"repo": @"oilycn/LCSwitcher",
          @"description": @"App switcher for LiveContainer"},
        @{@"repo": @"123huaiyy/LCAnimeTheme",
          @"description": @"Anime theme for LiveContainer"},
        @{@"repo": @"dompling/LC-SS-widget-export",
          @"description": @"Floating menu for LiveContainer"},
    ];
}

/// Recommended install state, three ways (Hui device-
/// confirmed same-name claim, restored): a GitHub-bound
/// copy is Installed and locked; a same-named copy with
/// no binding at all (manual install / self-build) also
/// reads Installed — that is what Hui verified on device
/// — but its pill stays tappable as the bind/replace
/// entry, reaching the duplicate card that names the
/// actual copy. Dropping the claim entirely (route-C
/// m23) hid a present tweak; locking it (pre-m23) left
/// no way through. Bound wins over claimed. Enabled
/// state does not matter — a disabled copy is still
/// installed (Hui 2026-12-27).
/// Returns @{@"bound": NSSet, @"claimed": NSSet} of
/// lowercase owner/repo.
static NSDictionary<NSString *, NSSet<NSString *> *> *
LCUpdaterRecommendedRepoStates(
    NSArray<LCUpdaterTweakItem *> *items) {
    NSMutableSet<NSString *> *bound = [NSMutableSet set];
    NSMutableSet<NSString *> *claimed = [NSMutableSet set];
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    for (NSDictionary<NSString *, NSString *> *entry in
         LCUpdaterRecommendedTweaks()) {
        NSString *repo = entry[@"repo"];
        NSString *repoName = [repo lastPathComponent];
        for (LCUpdaterTweakItem *item in items) {
            if (item.isFolder || item.isFramework ||
                item.isTweakLoader || item.isSelfPlugin) {
                continue;
            }
            LCUpdaterTweakSource *source =
                [manager sourceForRelativePath:item.relativePath];
            NSString *cleanedName = nil;
            LCUpdaterTweakDisplayParts(item.displayName,
                                       &cleanedName, nil);
            BOOL nameMatches = cleanedName.length &&
                [cleanedName caseInsensitiveCompare:repoName] ==
                    NSOrderedSame;
            // m5: compare through the binding-identity
            // normalization (GitHub URL / .git / trailing
            // slash spellings of the same repo are bound),
            // and require the asset or file name to
            // correspond — another tweak from the same repo
            // is not this recommendation installed.
            NSString *identity =
                LCUpdaterTweakConflictSourceIdentity(
                    source.kind, source.repo, source.urlString);
            NSString *wantedIdentity =
                LCUpdaterTweakConflictSourceIdentity(
                    @"github", repo, nil);
            BOOL repoMatches = identity.length &&
                [identity isEqualToString:wantedIdentity];
            NSString *assetBase = source.assetName
                .stringByDeletingPathExtension;
            BOOL assetMatches = !source.assetName.length ||
                [assetBase caseInsensitiveCompare:repoName] ==
                    NSOrderedSame ||
                nameMatches;
            if (repoMatches && assetMatches) {
                [bound addObject:repo.lowercaseString];
                break;
            }
            // Same-named copy bound elsewhere (direct/.deb/
            // another repo) or unbound: claimed, pill stays
            // tappable as the bind/replace entry.
            if (nameMatches) {
                [claimed addObject:repo.lowercaseString];
            }
        }
    }
    [claimed minusSet:bound];
    return @{@"bound": bound, @"claimed": claimed};
}

/// Long-press copy for a tweak's update source address (Hui
/// 2026-12-18: Tweaks had no way to copy it, unlike the Sources
/// list). GitHub sources copy owner/repo, direct/.deb copy the URL;
/// nil when the tweak has no usable source.
static UIContextMenuConfiguration *LCUpdaterTweakSourceCopyMenu(LCUpdaterTweakSource *source,
                                                                NSString *relativePath) {
    BOOL github = [source.kind isEqualToString:@"github"];
    NSString *value = github ? source.repo : source.urlString;
    if (!value.length && !relativePath.length) {
        return nil;
    }
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggestedActions) {
            NSMutableArray<UIMenuElement *> *children =
                [NSMutableArray array];
            if (value.length) {
                [children addObject:[UIAction
                    actionWithTitle:github ? LCLocalized(@"Copy owner/repo") : LCLocalized(@"Copy URL")
                    image:[UIImage systemImageNamed:@"doc.on.doc"]
                    identifier:nil
                    handler:^(__unused UIAction *action) {
                        [UIPasteboard generalPasteboard].string = value;
                        LCUpdaterLightHaptic();
                        LCUpdaterShowToastGlobal(
                            LCLocalized(@"Copied"),
                            LCUpdaterToastStyleSuccess);
                    }]];
            }
            if (relativePath.length) {
                [children addObject:[UIAction
                    actionWithTitle:LCLocalized(@"Copy File Path")
                    image:[UIImage systemImageNamed:@"folder"]
                    identifier:nil
                    handler:^(__unused UIAction *action) {
                        [UIPasteboard generalPasteboard].string =
                            relativePath;
                        LCUpdaterLightHaptic();
                        LCUpdaterShowToastGlobal(
                            LCLocalized(@"Copied"),
                            LCUpdaterToastStyleSuccess);
                    }]];
            }
            return [UIMenu menuWithTitle:@"" children:children];
        }];
}


/// Move-to-folder picker (Hui 2026-12-27, plan A): Global +
/// existing folders + New Folder, current location checked.
/// UIAddOns/self moves warn first; conflicts refuse in manager.
static void LCUpdaterPerformTweakMove(UIViewController *host,
                                      LCUpdaterTweakItem *item,
                                      NSString *folder,
                                      void (^onDone)(LCUpdaterTweakItem *)) {
    BOOL wasSelfPlugin = item.isSelfPlugin;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterTweakManager *manager =
            [LCUpdaterTweakManager sharedManager];
        // Stale recheck at execution time: the picker (and
        // the confirm card after it) can sit open while
        // the target folder is deleted/renamed or the
        // tweak itself is removed elsewhere. Refuse with
        // a plain error instead of handing the manager a
        // destination that no longer exists; the manager
        // re-validates under its operation claim, so a
        // change after this check still cannot crash or
        // recreate the folder.
        NSString *staleMessage = nil;
        NSString *root = manager.tweaksRootPath;
        NSFileManager *fm = [NSFileManager defaultManager];
        // UIAddOns row is always offered, but the manager
        // refuses a move into a missing folder and
        // createFolderWithName: rejects the reserved name,
        // so the row was a guaranteed "folder not found"
        // on a fresh install (route-C m22; the install
        // picker already creates it via the import).
        // Create it here, only when absent: an existing
        // file/symlink at that path still fails the stale
        // check below instead of being followed.
        if (root.length &&
            [folder.lowercaseString isEqualToString:@"uiaddons"]) {
            NSString *addOnsDir =
                [root stringByAppendingPathComponent:@"UIAddOns"];
            struct stat addOnsStat;
            if (lstat(addOnsDir.fileSystemRepresentation,
                      &addOnsStat) != 0) {
                [fm createDirectoryAtPath:addOnsDir
              withIntermediateDirectories:NO
                               attributes:nil
                                    error:nil];
            }
        }
        if (!root.length) {
            staleMessage = LCLocalized(@"Tweaks folder not found.");
        } else if (item.relativePath.length &&
                   ![fm fileExistsAtPath:
                       [root stringByAppendingPathComponent:
                           item.relativePath]]) {
            staleMessage = LCLocalized(
                @"The tweak file to replace was not found.");
        } else if (folder.length &&
                   !(LCUpdaterIsGlobalTweakFolderName(folder) &&
                     LCUpdaterHostTabAPIPresent())) {
            // Global on new LC is exempt: the manager
            // creates global/ when missing.
            BOOL isDirectory = NO;
            NSString *targetDir =
                [root stringByAppendingPathComponent:folder];
            if (![fm fileExistsAtPath:targetDir
                          isDirectory:&isDirectory] ||
                !isDirectory) {
                staleMessage =
                    LCLocalized(@"Tweaks folder not found.");
            }
        }
        NSError *error = nil;
        LCUpdaterTweakItem *moved = staleMessage ? nil
            : [manager moveItem:item toFolder:folder error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!moved) {
                UIAlertController *alert = [UIAlertController
                    alertControllerWithTitle:LCLocalized(@"Operation Failed")
                    message:staleMessage ?:
                        error.localizedDescription ?:
                        LCLocalized(@"Unknown Error")
                    preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction
                    actionWithTitle:LCLocalized(@"OK")
                    style:UIAlertActionStyleDefault handler:nil]];
                LCUpdaterPresentFromHost(host, alert);
                return;
            }
            if (wasSelfPlugin) {
                // The manager re-derives isSelfPlugin from
                // the new path, but its own-path still
                // points at the pre-move location, so a
                // self copy moved out of root/UIAddOns
                // comes back unmarked and loses every
                // self gate (source lock, delete/disable
                // warnings) for the rest of the session.
                // Keep the mark on the item the UI holds.
                moved.isSelfPlugin = YES;
            }
            LCUpdaterNotifyHaptic(YES);
            if (onDone) {
                onDone(moved);
            }
            NSString *message = LCLocalizedFormat(
                @"Moved to %@. Restart to apply.",
                (!folder.length ||
                 LCUpdaterIsGlobalTweakFolderName(folder))
                    ? LCLocalized(@"Global Tweaks") : folder);
            // A moved self copy only takes effect (or
            // disappears) on restart, and a rescan before
            // then still cannot re-mark it (see above):
            // offer the restart instead of a toast.
            if (!wasSelfPlugin ||
                !LCUpdaterShowRestartPrompt(host, message)) {
                LCUpdaterShowToastOnController(host, message,
                    LCUpdaterToastStyleSuccess);
            }
        });
    });
}

static void LCUpdaterConfirmTweakMove(UIViewController *host,
                                      LCUpdaterTweakItem *item,
                                      NSString *folder,
                                      void (^onDone)(LCUpdaterTweakItem *)) {
    NSString *parent = [item.relativePath stringByDeletingLastPathComponent];
    BOOL intoAddOns = [folder.lowercaseString isEqualToString:@"uiaddons"];
    BOOL outOfAddOns = [parent.lowercaseString isEqualToString:@"uiaddons"];
    NSString *message = nil;
    if (intoAddOns) {
        message = LCLocalized(@"After restarting LiveContainer, this will load as a host plugin.");
    } else if (outOfAddOns) {
        message = LCLocalized(@"After restarting LiveContainer, this will no longer load as a host plugin and its entry will disappear.");
    } else if (item.isSelfPlugin) {
        message = LCLocalized(@"This is LCAppUpdater itself. Moving it may make its Update tab disappear after restarting LiveContainer.");
    }
    if (!message) {
        LCUpdaterPerformTweakMove(host, item, folder, onDone);
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Move to Folder")
        message:message
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
        style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Move")
        style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            LCUpdaterPerformTweakMove(host, item, folder, onDone);
        }]];
    LCUpdaterPresentFromHost(host, alert);
}

/// Folder list + per-folder counts for the pickers,
/// scanned off-main: scanRootItems + a scanFolderItems
/// per folder ran synchronously on main at tap time
/// (route-C M11 residual). Completion on main.
static void LCUpdaterScanFoldersWithCounts(
    void (^completion)(NSArray<LCUpdaterTweakItem *> *folders,
                       NSDictionary<NSString *, NSNumber *> *counts)) {
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterTweakManager *manager =
            [LCUpdaterTweakManager sharedManager];
        NSMutableArray<LCUpdaterTweakItem *> *folders =
            [NSMutableArray array];
        NSMutableDictionary<NSString *, NSNumber *> *counts =
            [NSMutableDictionary dictionary];
        for (LCUpdaterTweakItem *candidate in
             [manager scanRootItems]) {
            if (candidate.isFolder) {
                [folders addObject:candidate];
                counts[candidate.relativePath] = @(
                    [manager scanFolderItems:
                        candidate.relativePath].count);
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(folders, counts);
            }
        });
    });
}

/// Shared folder-choice sheet (move-to-folder + install-to-
/// folder pickers): Global + existing folders with counts,
/// ⚠ UIAddOns, New Folder… (create + failure alert), Cancel.
/// The pickers differ only in title/message, which folder
/// carries the ✓ (and whether the marked row is disabled),
/// what choosing / creating does, and dismissal handling:
/// onDismissWithoutChoice nil presents plainly (move);
/// non-nil resolves every presentation through
/// PresentFromHostWithResolution / interactive-dismiss so a
/// dropped sheet finishes instead of wedging the caller
/// (install, route-C M10).
static void LCUpdaterPresentFolderChoiceSheet(
        UIViewController *presenter,
        NSArray<LCUpdaterTweakItem *> *folders,
        NSDictionary<NSString *, NSNumber *> *counts,
        NSString *title, NSString *message,
        NSString *globalFolder, NSString *markedFolder,
        BOOL disableMarked,
        void (^onChoose)(NSString *folder),
        void (^onNewFolderCreated)(NSString *relativePath),
        void (^ _Nullable onDismissWithoutChoice)(void)) {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    BOOL newHost = LCUpdaterHostTabAPIPresent();
    void (^dismissHandler)(UIAlertAction *) =
        onDismissWithoutChoice
            ? ^(__unused UIAlertAction *action) {
                  onDismissWithoutChoice();
              }
            : nil;
    void (^present)(UIAlertController *) =
        ^(UIAlertController *alert) {
        if (onDismissWithoutChoice) {
            LCUpdaterResolveOnInteractiveDismiss(
                alert, ^{ onDismissWithoutChoice(); });
            LCUpdaterPresentFromHostWithResolution(
                presenter, alert, ^(BOOL presented) {
                    if (!presented) { onDismissWithoutChoice(); }
                });
        } else {
            LCUpdaterPresentFromHost(presenter, alert);
        }
    };
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:title
        message:message
        preferredStyle:UIAlertControllerStyleActionSheet];
    void (^addChoice)(NSString *, NSString *) = ^(NSString *choiceTitle, NSString *folder) {
        BOOL marked = [(markedFolder ?: @"").lowercaseString
            isEqualToString:(folder ?: @"").lowercaseString];
        UIAlertAction *action = [UIAlertAction
            actionWithTitle:marked
                ? [NSString stringWithFormat:@"✓ %@", choiceTitle] : choiceTitle
            style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *a) {
                onChoose(folder);
            }];
        action.enabled = !disableMarked || !marked;
        [sheet addAction:action];
    };
    // Global is global/ on new LC (root dylibs never
    // load there), the Tweaks root on old LC.
    addChoice(LCLocalized(@"Global Tweaks"), globalFolder);
    for (LCUpdaterTweakItem *folderItem in folders) {
        if ([folderItem.relativePath.lowercaseString
                isEqualToString:@"uiaddons"] ||
            (newHost && LCUpdaterIsGlobalTweakFolderName(
                folderItem.relativePath))) {
            // UIAddOns is added separately below; on new
            // LC global is the Global Tweaks row above,
            // never a duplicate folder row. On old LC a
            // plain "global" folder is an ordinary folder
            // and must stay reachable (route-C m22).
            continue;
        }
        NSUInteger count =
            counts[folderItem.relativePath].unsignedIntegerValue;
        addChoice(LCLocalizedFormat(@"%@ (Tweaks: %lu)",
                      folderItem.displayName, (unsigned long)count),
                  folderItem.relativePath);
    }
    // UIAddOns separate, with warning marker. The folder
    // is created by the move/install when missing;
    // installing there loads as a host plugin after restart.
    addChoice([NSString stringWithFormat:@"⚠ UIAddOns"], @"UIAddOns");
    [sheet addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"New Folder…")
        style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *a) {
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"New Folder")
                message:LCLocalized(@"Folder names cannot contain / and cannot start with .")
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
                textField.placeholder = LCLocalized(@"Folder Name");
                textField.clearButtonMode = UITextFieldViewModeWhileEditing;
                textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
            }];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Cancel")
                style:UIAlertActionStyleCancel
                handler:dismissHandler]];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Create")
                style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *create) {
                    NSError *error = nil;
                    LCUpdaterTweakItem *created = [manager
                        createFolderWithName:alert.textFields.firstObject.text
                                       error:&error];
                    if (!created) {
                        UIAlertController *fail = [UIAlertController
                            alertControllerWithTitle:LCLocalized(@"Operation Failed")
                            message:error.localizedDescription ?: LCLocalized(@"Unknown Error")
                            preferredStyle:UIAlertControllerStyleAlert];
                        [fail addAction:[UIAlertAction
                            actionWithTitle:LCLocalized(@"OK")
                            style:UIAlertActionStyleDefault
                            handler:dismissHandler]];
                        present(fail);
                        return;
                    }
                    onNewFolderCreated(created.relativePath);
                }]];
            present(alert);
        }]];
    [sheet addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
        style:UIAlertActionStyleCancel
        handler:dismissHandler]];
    sheet.popoverPresentationController.sourceView = presenter.view;
    sheet.popoverPresentationController.sourceRect =
        CGRectMake(CGRectGetMidX(presenter.view.bounds),
                   CGRectGetMidY(presenter.view.bounds), 1, 1);
    present(sheet);
}

static void LCUpdaterPresentTweakMovePicker(UIViewController *host,
                                            LCUpdaterTweakItem *item,
                                            void (^onDone)(LCUpdaterTweakItem *)) {
    if (!host || !item || item.isFolder || item.isTweakLoader) {
        return;
    }
    __weak UIViewController *weakHost = host;
    LCUpdaterScanFoldersWithCounts(
        ^(NSArray<LCUpdaterTweakItem *> *folders,
          NSDictionary<NSString *, NSNumber *> *counts) {
    UIViewController *presenter = weakHost;
    if (!presenter) {
        return;
    }
    // Current location compares the item's parent folder,
    // so a global/ item checks the Global row and a root
    // stray does not; the current row is disabled.
    NSString *parent = [item.relativePath stringByDeletingLastPathComponent];
    LCUpdaterPresentFolderChoiceSheet(presenter, folders, counts,
        LCLocalized(@"Move to Folder"), item.displayName,
        LCUpdaterGlobalMoveTargetFolder(
            LCUpdaterHostTabAPIPresent()),
        parent, YES,
        ^(NSString *folder) {
            LCUpdaterConfirmTweakMove(presenter, item, folder, onDone);
        },
        ^(NSString *relativePath) {
            LCUpdaterConfirmTweakMove(presenter, item,
                                      relativePath, onDone);
        },
        nil);
    });
}

/// Install-to-folder picker (Hui 2026-12-28): every new
/// install asks its destination before any download or
/// write — Global (global/ on new LC, root on old),
/// existing folders with counts, ⚠ UIAddOns, New Folder….
/// The remembered last choice (LCUpdaterLastInstallFolder)
/// carries the ✓; a remembered folder that no longer
/// exists falls back to Global. Completion runs exactly
/// once: the chosen folder ("" = old-LC root, never nil),
/// or nil on Cancel — callers must leave no residue then.
/// Every presentation here resolves through
/// PresentFromHostWithResolution / interactive-dismiss:
/// a dropped sheet (busy/covered presenter) or an iPad
/// popover outside-tap finishes nil instead of wedging
/// the caller's import queue (route-C M10).
/// Updates/replaces of an installed copy never come here:
/// they stay in place without asking.
static NSString *const LCUpdaterLastInstallFolderKey =
    @"LCUpdaterLastInstallFolder";
static void LCUpdaterPresentInstallFolderPicker(
        UIViewController *host, NSString *message,
        void (^completion)(NSString *_Nullable folder)) {
    if (!host) {
        if (completion) { completion(nil); }
        return;
    }
    __block BOOL finished = NO;
    void (^finish)(NSString *) = ^(NSString *folder) {
        if (finished) { return; }
        finished = YES;
        if (folder) {
            [[NSUserDefaults standardUserDefaults]
                setObject:folder
                   forKey:LCUpdaterLastInstallFolderKey];
        }
        if (completion) { completion(folder); }
    };
    __weak UIViewController *weakHost = host;
    LCUpdaterScanFoldersWithCounts(
        ^(NSArray<LCUpdaterTweakItem *> *folders,
          NSDictionary<NSString *, NSNumber *> *counts) {
    UIViewController *presenter = weakHost;
    if (!presenter) {
        finish(nil);
        return;
    }
    BOOL newHost = LCUpdaterHostTabAPIPresent();
    NSMutableArray<NSString *> *folderNames = [NSMutableArray array];
    for (LCUpdaterTweakItem *candidate in folders) {
        [folderNames addObject:candidate.relativePath];
    }
    NSString *highlight = LCUpdaterResolvedInstallFolderHighlight(
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLastInstallFolderKey],
        folderNames, newHost);
    LCUpdaterPresentFolderChoiceSheet(presenter, folders, counts,
        LCLocalized(@"Install to Folder"), message,
        LCUpdaterInstallFolderGlobalChoice(newHost),
        highlight, NO,
        ^(NSString *folder) {
            finish(folder);
        },
        ^(NSString *relativePath) {
            finish(relativePath);
        },
        ^{
            finish(nil);
        });
    });
}

/// Precomputed row display model: everything cellForRow used
/// to recompute per dequeue (cleaned name, detail text +
/// warning flag, tile color, source, update info), built once
/// per reload. Tile identity is the palette index, never a
/// UIColor description string.
@interface LCUpdaterTweakRowModel : NSObject
@property (nonatomic, copy) NSString *cleanedName;
@property (nonatomic, copy) NSString *detailText;
@property (nonatomic, assign) BOOL detailWarning;
@property (nonatomic, strong) UIColor *tileColor;
@property (nonatomic, strong) LCUpdaterTweakSource *source;
@property (nonatomic, strong) LCUpdaterTweakUpdateInfo *info;
@end
@implementation LCUpdaterTweakRowModel
@end

/// One capped streaming fetch for the recommended detail
/// page. The old path blocked a global-queue thread on a
/// semaphore per request (3 serial x up to 25s) and read
/// the __block result after a timeout while the task could
/// still write it — a data race — with no response-size
/// bound at all. This accumulates with a hard cap, cancels

@interface LCRecommendedFetch : NSObject
- (instancetype)initWithRequest:(NSURLRequest *)request
                            cap:(NSUInteger)cap
                     completion:(void (^)(NSData *))completion;
- (void)start;
- (void)cancel;
- (void)handleResponse:(NSURLResponse *)response
     completionHandler:
         (void (^)(NSURLSessionResponseDisposition))handler;
- (void)handleData:(NSData *)data;
- (void)handleCompleteWithError:(NSError *)error;
@end
@interface LCRecommendedFetchRouter
    : NSObject <NSURLSessionDataDelegate>
+ (instancetype)shared;
- (void)registerFetch:(LCRecommendedFetch *)fetch
              forTask:(NSURLSessionTask *)task;
- (void)unregisterTask:(NSURLSessionTask *)task;
@end
@implementation LCRecommendedFetchRouter {
    NSMapTable<NSURLSessionTask *, LCRecommendedFetch *> *_byTask;
    NSLock *_lock;
}
+ (instancetype)shared {
    static LCRecommendedFetchRouter *router;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        router = [[LCRecommendedFetchRouter alloc] init];
    });
    return router;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _byTask = [NSMapTable
            weakToWeakObjectsMapTable];
        _lock = [[NSLock alloc] init];
    }
    return self;
}
- (void)registerFetch:(LCRecommendedFetch *)fetch
              forTask:(NSURLSessionTask *)task {
    if (!fetch || !task) { return; }
    [_lock lock];
    [_byTask setObject:fetch forKey:task];
    [_lock unlock];
}
- (void)unregisterTask:(NSURLSessionTask *)task {
    if (!task) { return; }
    [_lock lock];
    [_byTask removeObjectForKey:task];
    [_lock unlock];
}
- (LCRecommendedFetch *)fetchForTask:(NSURLSessionTask *)task {
    [_lock lock];
    LCRecommendedFetch *fetch = [_byTask objectForKey:task];
    [_lock unlock];
    return fetch;
}
- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:
     (void (^)(NSURLSessionResponseDisposition))handler {
    LCRecommendedFetch *fetch = [self fetchForTask:dataTask];
    if (!fetch) {
        handler(NSURLSessionResponseCancel);
        return;
    }
    [fetch handleResponse:response
        completionHandler:handler];
}
- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    [[self fetchForTask:dataTask] handleData:data];
}
- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    LCRecommendedFetch *fetch = [self fetchForTask:task];
    [self unregisterTask:task];
    [fetch handleCompleteWithError:error];
}
@end

/// past it, and finishes exactly once.
@implementation LCRecommendedFetch {
    NSURLRequest *_request;
    NSUInteger _cap;
    void (^_completion)(NSData *);
    NSMutableData *_data;
    NSURLSessionDataTask *_task;
    BOOL _finished;
}
- (instancetype)initWithRequest:(NSURLRequest *)request
                            cap:(NSUInteger)cap
                     completion:(void (^)(NSData *))completion {
    self = [super init];
    if (self) {
        _request = [request copy];
        _cap = cap;
        _completion = [completion copy];
        _data = [NSMutableData data];
    }
    return self;
}
/// One shared ephemeral session for every recommended
/// fetch: three parallel detail requests used to build
/// three sessions and pay three TLS handshakes. A router
/// delegate maps task -> fetch (weak values; the page
/// retains fetches, finish unregisters).
+ (NSURLSession *)sharedSession {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *config =
            [NSURLSessionConfiguration
                ephemeralSessionConfiguration];
        config.timeoutIntervalForRequest = 20;
        config.timeoutIntervalForResource = 25;
        session = [NSURLSession
            sessionWithConfiguration:config
                            delegate:
                                [LCRecommendedFetchRouter shared]
                       delegateQueue:nil];
    });
    return session;
}
- (void)start {
    _task = [[LCRecommendedFetch sharedSession]
        dataTaskWithRequest:_request];
    [[LCRecommendedFetchRouter shared]
        registerFetch:self forTask:_task];
    [_task resume];
}
- (void)cancel {
    [_task cancel];
    [self finish:nil];
}
- (void)finish:(NSData *)data {
    void (^completion)(NSData *) = nil;
    @synchronized (self) {
        if (_finished) { return; }
        _finished = YES;
        completion = _completion;
        _completion = nil;
    }
    [[LCRecommendedFetchRouter shared]
        unregisterTask:_task];
    if (completion) { completion(data); }
}
- (void)handleResponse:(NSURLResponse *)response
     completionHandler:
         (void (^)(NSURLSessionResponseDisposition))handler {
    NSHTTPURLResponse *http =
        [response isKindOfClass:[NSHTTPURLResponse class]]
            ? (NSHTTPURLResponse *)response : nil;
    BOOL bad = !http || http.statusCode >= 400 ||
        (response.expectedContentLength > 0 &&
         (NSUInteger)response.expectedContentLength > _cap);
    if (bad) {
        handler(NSURLSessionResponseCancel);
        [self finish:nil];
        return;
    }
    handler(NSURLSessionResponseAllow);
}
- (void)handleData:(NSData *)data {
    @synchronized (self) {
        if (_finished) { return; }
        [_data appendData:data];
        if (_data.length <= _cap) { return; }
    }
    [_task cancel];
    [self finish:nil];
}
- (void)handleCompleteWithError:(NSError *)error {
    NSData *data = nil;
    @synchronized (self) {
        if (!error && _data.length && _data.length <= _cap) {
            data = [_data copy];
        }
    }
    [self finish:data];
}
@end

/// Parsed detail payloads by lowercase repo, 10-minute
/// TTL, 8 entries: re-entering a recommended detail used
/// to refire all three GitHub requests every time.
static NSCache<NSString *, NSDictionary *> *
LCRecommendedDetailCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 8;
    });
    return cache;
}

/// Recommended tweak detail, laid out like the app detail
/// page (LCUpdaterVersionsViewController): insetGrouped
/// table, summary header card, titled sections. Repo info
/// + README come from the public GitHub API; Install
/// reuses the caller's conflict-card + import flow.
@interface LCUpdaterRecommendedDetailViewController
    : UITableViewController
- (instancetype)initWithRepo:(NSString *)repo
                 description:(NSString *)description
                   installed:(BOOL)installed
          installedUnbound:(BOOL)installedUnbound
                   onInstall:(void (^)(UIViewController *presenter))onInstall;
/// Manage-page entry: no Install pill (already bound),
/// and land scrolled to one section kind
/// (LCRecommendedSection, -1 = top).
@property (nonatomic, assign) BOOL showsInstallAction;
@property (nonatomic, assign) NSInteger initialSectionKind;
@end

typedef NS_ENUM(NSInteger, LCRecommendedSection) {
    LCRecommendedSectionDescription = 0,
    LCRecommendedSectionReleases,
    LCRecommendedSectionReadme,
    LCRecommendedSectionCopy,
};

@implementation LCUpdaterRecommendedDetailViewController {
    NSString *_repo;
    NSString *_fallbackDescription;
    BOOL _installed;
    /// Same-named copy with no binding: reads Installed,
    /// action stays tappable (bind/replace entry).
    BOOL _installedUnbound;
    void (^_onInstall)(UIViewController *presenter);
    NSMutableArray<LCRecommendedFetch *> *_fetches;
    NSUInteger _installedGeneration;
    BOOL _installedRefreshArmed;
    NSString *_descText;
    NSString *_metaLine;
    NSArray<NSArray<NSString *> *> *_releaseRows;
    NSAttributedString *_readmeText;
    BOOL _loading;
    BOOL _loadFailed;
    NSUInteger _loadGeneration;
    BOOL _readmeExpanded;
    BOOL _didScrollToInitialSection;
}
- (instancetype)initWithRepo:(NSString *)repo
                 description:(NSString *)description
                   installed:(BOOL)installed
          installedUnbound:(BOOL)installedUnbound
                   onInstall:(void (^)(UIViewController *presenter))onInstall {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _repo = [repo copy];
        _fallbackDescription = [description copy];
        _descText = [description copy];
        _installed = installed;
        _installedUnbound = installedUnbound && !installed;
        _onInstall = [onInstall copy];
        _showsInstallAction = YES;
        _initialSectionKind = -1;
        self.title = [repo lastPathComponent];
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor =
        LCUpdaterPaperColor();
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    LCApplyCardSectionInset(self.tableView);
    [self reloadHeader];
    [self load];
}
- (void)dealloc {
    for (LCRecommendedFetch *fetch in _fetches) {
        [fetch cancel];
    }
}
/// _installed is a push-time snapshot: installing (or
/// disabling/unbinding) elsewhere left the pill stale for
/// the page's whole life. Re-derive it off-main on every
/// return appearance; only a change rebuilds the header.
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    if (!_installedRefreshArmed) {
        // First appearance: the host just computed it.
        _installedRefreshArmed = YES;
        return;
    }
    NSUInteger generation = ++_installedGeneration;
    NSString *repo = _repo;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterTweakManager *manager =
            [LCUpdaterTweakManager sharedManager];
        NSMutableArray<LCUpdaterTweakItem *> *all =
            [NSMutableArray array];
        for (LCUpdaterTweakItem *item in [manager scanRootItems]) {
            if (item.isFolder) {
                [all addObjectsFromArray:
                    [manager scanFolderItems:item.relativePath]];
            } else {
                [all addObject:item];
            }
        }
        NSDictionary<NSString *, NSSet<NSString *> *> *states =
            LCUpdaterRecommendedRepoStates(all);
        BOOL installed = [states[@"bound"]
            containsObject:repo.lowercaseString];
        BOOL installedUnbound = [states[@"claimed"]
            containsObject:repo.lowercaseString];
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterRecommendedDetailViewController *page =
                weakSelf;
            if (!page ||
                generation != page->_installedGeneration ||
                (installed == page->_installed &&
                 installedUnbound == page->_installedUnbound)) {
                return;
            }
            page->_installed = installed;
            page->_installedUnbound = installedUnbound;
            [page reloadHeader];
        });
    });
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (LCTableHeaderNeedsRefresh(
            self.tableView, self.tableView.bounds.size.width)) {
        [self reloadHeader];
    }
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Once only: returning from the notes sheet used to
    // yank the list back to the initial section.
    if (!_didScrollToInitialSection) {
        _didScrollToInitialSection =
            [self scrollToInitialSection];
    }
}
- (BOOL)scrollToInitialSection {
    if (_initialSectionKind < 0) {
        return YES;
    }
    NSArray<NSNumber *> *sections = [self sections];
    for (NSUInteger i = 0; i < sections.count; i++) {
        if (sections[i].integerValue == _initialSectionKind &&
            [self tableView:self.tableView
                numberOfRowsInSection:(NSInteger)i] > 0) {
            [self.tableView
                scrollToRowAtIndexPath:
                    [NSIndexPath indexPathForRow:0
                                       inSection:(NSInteger)i]
                atScrollPosition:UITableViewScrollPositionTop
                        animated:NO];
            return YES;
        }
    }
    return NO; // section not loaded yet; retry on apply
}
/// Summary header card mirroring LCMakeAppSummaryHeader:
/// 48pt tile, title 19, tagline/meta 12, circular 32pt
/// action at the top right, card inset 16 (aligned with
/// the 16pt section inset below it, route-D M4) / top 8.
- (void)reloadHeader {
    CGFloat width = self.tableView.bounds.size.width;
    UIView *wrap = [[UIView alloc] initWithFrame:
        CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor clearColor];
    card.layer.cornerRadius = 0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    NSString *name = [_repo lastPathComponent];
    UIView *tile = [[UIView alloc] init];
    tile.backgroundColor = LCUpdaterTweakTileColor(name);
    tile.layer.cornerRadius = 12;
    tile.layer.cornerCurve = kCACornerCurveContinuous;
    tile.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageView *glyph = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"puzzlepiece.fill"]];
    glyph.tintColor = [UIColor whiteColor];
    glyph.contentMode = UIViewContentModeScaleAspectFit;
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    [tile addSubview:glyph];
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = [UIFont systemFontOfSize:kLCDensityLargeTitle weight:UIFontWeightHeavy];
    title.textColor = LCUpdaterInkColor();
    title.numberOfLines = 0;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = name;
    UILabel *tagline = [[UILabel alloc] init];
    tagline.translatesAutoresizingMaskIntoConstraints = NO;
    tagline.font = LCScaledFont(12, UIFontWeightRegular);
    tagline.textColor = LCUpdaterSecondaryTextColor();
    tagline.numberOfLines = 1;
    tagline.lineBreakMode = NSLineBreakByTruncatingMiddle;
    tagline.adjustsFontForContentSizeCategory = YES;
    tagline.text = _repo;
    UILabel *meta = [[UILabel alloc] init];
    meta.translatesAutoresizingMaskIntoConstraints = NO;
    meta.font = LCScaledFont(12, UIFontWeightRegular);
    meta.textColor = LCUpdaterSecondaryTextColor();
    meta.numberOfLines = 1;
    meta.lineBreakMode = NSLineBreakByTruncatingTail;
    meta.adjustsFontForContentSizeCategory = YES;
    meta.text = _metaLine;
    meta.hidden = _metaLine.length == 0;
    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(12, UIFontWeightSemibold);
    status.textColor = LCUpdaterSuccessTextColor();
    status.numberOfLines = 1;
    status.adjustsFontForContentSizeCategory = YES;
    status.text = _installed
        ? LCLocalized(@"Installed")
        : _installedUnbound
            ? [NSString stringWithFormat:@"%@ · %@",
                  LCLocalized(@"Installed"),
                  LCLocalized(@"No update source")]
            : nil;
    status.hidden = !_installed && !_installedUnbound;
    UIStackView *text = [[UIStackView alloc]
        initWithArrangedSubviews:@[title, tagline, meta, status]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    UIButton *action = [LCUpdaterExpandedHitButton
        buttonWithType:UIButtonTypeCustom];
    action.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *config =
        [UIButtonConfiguration filledButtonConfiguration];
    config.background.backgroundColor = _installed
        ? LCUpdaterNeutralFillColor()
        : LCUpdaterAccentFillColor();
    config.background.cornerRadius = 18;
    config.baseForegroundColor = _installed
        ? LCUpdaterSecondaryTextColor()
        : LCUpdaterAccentColor();
    config.contentInsets = NSDirectionalEdgeInsetsZero;
    config.image = [UIImage
        systemImageNamed:_installed ? @"checkmark"
                                     : @"arrow.down"
        withConfiguration:[UIImageSymbolConfiguration
            configurationWithPointSize:15
                                weight:UIImageSymbolWeightSemibold]];
    action.configuration = config;
    // Bound: locked checkmark. Same-named unbound: still
    // reads Installed above, but the action stays live as
    // the bind/replace entry (duplicate card names it).
    action.enabled = !_installed;
    action.accessibilityLabel = LCLocalized(
        (_installed || _installedUnbound)
            ? @"Installed" : @"Install");
    action.accessibilityHint = _installedUnbound
        ? LCLocalized(@"No update source") : nil;
    [action addTarget:self action:@selector(installTapped)
      forControlEvents:UIControlEventTouchUpInside];
    action.hidden = !_showsInstallAction;
    [card addSubview:tile];
    [card addSubview:text];
    [card addSubview:action];
    [wrap addSubview:card];
    NSMutableArray<NSLayoutConstraint *> *constraints =
        [NSMutableArray arrayWithArray:@[
        [tile.widthAnchor constraintEqualToConstant:kAppIconSize],
        [tile.heightAnchor constraintEqualToConstant:kAppIconSize],
        [tile.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [tile.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [tile.bottomAnchor constraintLessThanOrEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [glyph.widthAnchor constraintEqualToConstant:24],
        [glyph.heightAnchor constraintEqualToConstant:24],
        [glyph.centerXAnchor constraintEqualToAnchor:tile.centerXAnchor],
        [glyph.centerYAnchor constraintEqualToAnchor:tile.centerYAnchor],
        [text.leadingAnchor constraintEqualToAnchor:tile.trailingAnchor constant:kIconTextGap],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.bottomAnchor constraintLessThanOrEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [action.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [action.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [action.widthAnchor constraintEqualToConstant:
            _showsInstallAction ? kLCDensityLargeRound : 0],
        [action.heightAnchor constraintEqualToConstant:
            _showsInstallAction ? kLCDensityLargeRound : 0],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-16],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4],
    ]];
    // Hidden Install (Manage entry, width 0): the text
    // runs to the card margin instead of stopping a
    // button gap short of a button that is not there
    // (route-D m12).
    [constraints addObject:_showsInstallAction
        ? [text.trailingAnchor
              constraintEqualToAnchor:action.leadingAnchor
                             constant:-kTextButtonGap]
        : [text.trailingAnchor
              constraintEqualToAnchor:card.trailingAnchor
                             constant:-kCellMargin]];
    NSLayoutConstraint *textPull = [text.bottomAnchor
        constraintEqualToAnchor:card.bottomAnchor
                       constant:-kCellPaddingY];
    textPull.priority = UILayoutPriorityDefaultHigh;
    [constraints addObject:textPull];
    NSLayoutConstraint *tilePull = [tile.bottomAnchor
        constraintEqualToAnchor:card.bottomAnchor
                       constant:-kCellPaddingY];
    tilePull.priority = UILayoutPriorityDefaultHigh;
    [constraints addObject:tilePull];
    [NSLayoutConstraint activateConstraints:constraints];
    LCSizeTableHeader(self.tableView, wrap);
}
- (void)installTapped {
    // The host list is covered by this push: presenting
    // the confirm/import chain from it was dropped as a
    // covered host, so Install did nothing. Hand the host
    // this page; it pops back to itself first, then runs
    // the chain from a visible presenter.
    if (_onInstall) { _onInstall(self); }
}
- (NSArray<NSNumber *> *)sections {
    // Bundle ID & Links first, under the header card
    // (Hui 2026-12-28: it was buried under the README).
    NSMutableArray<NSNumber *> *sections =
        [NSMutableArray arrayWithObjects:
            @(LCRecommendedSectionCopy),
            @(LCRecommendedSectionDescription), nil];
    if (_releaseRows.count) {
        [sections addObject:@(LCRecommendedSectionReleases)];
    }
    [sections addObject:@(LCRecommendedSectionReadme)];
    return sections;
}
- (BOOL)readmeIsLong {
    return _readmeText.length > 600;
}
- (NSInteger)sectionKindAt:(NSInteger)section {
    NSArray<NSNumber *> *sections = [self sections];
    if (section < 0 || section >= (NSInteger)sections.count) {
        return -1;
    }
    return sections[(NSUInteger)section].integerValue;
}
- (NSInteger)numberOfSectionsInTableView:
    (UITableView *)tableView {
    (void)tableView;
    return (NSInteger)[self sections].count;
}
- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKindAt:section]) {
        case LCRecommendedSectionReleases:
            return (NSInteger)_releaseRows.count;
        case LCRecommendedSectionReadme:
            return _loadFailed ? 2
                : 1 + ([self readmeIsLong] ? 1 : 0);
        default:
            return 1;
    }
}
- (NSString *)tableView:(UITableView *)tableView
    titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKindAt:section]) {
        case LCRecommendedSectionDescription:
            return LCLocalized(@"Description");
        case LCRecommendedSectionReleases:
            return LCLocalizedFormat(@"Version History · %lu",
                (unsigned long)_releaseRows.count);
        case LCRecommendedSectionReadme:
            return @"README";
        default:
            return LCLocalized(@"Bundle ID & Links");
    }
}
// Prototype section header (16/700 ink, non-sticky
// grouped): title-only system headers rendered gray
// uppercase and, in plain style, frosted sticky.
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    return [self tableView:tableView
        titleForHeaderInSection:section].length ? 40 : CGFLOAT_MIN;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    return LCUpdaterSectionHeaderView(
        [self tableView:tableView
            titleForHeaderInSection:section]);
}
- (UITableViewCell *)tableView:(UITableView *)tableView
    cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSInteger kindValue = [self sectionKindAt:indexPath.section];
    if (kindValue < 0) {
        return [[UITableViewCell alloc] init];
    }
    LCRecommendedSection kind = (LCRecommendedSection)kindValue;
    if (kind == LCRecommendedSectionCopy) {
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:@"rec-copy"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleSubtitle
              reuseIdentifier:@"rec-copy"];
        }
        LCUpdaterStyleSettingsCell(cell);
        LCUpdaterSetCellIconTile(cell, @"doc.on.doc",
                                 LCUpdaterAccentColor());
        cell.textLabel.textColor = LCUpdaterAccentColor();
        cell.textLabel.text = LCLocalized(@"Copy owner/repo");
        cell.detailTextLabel.numberOfLines = 1;
        cell.detailTextLabel.lineBreakMode =
            NSLineBreakByTruncatingMiddle;
        cell.detailTextLabel.text = _repo;
        // Copy action, not navigation: no disclosure
        // chevron (route-D m14; Settings/Sources copy
        // rows carry none either).
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.accessoryView = nil;
        return cell;
    }
    if (kind == LCRecommendedSectionReleases) {
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:@"rec-release"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleValue1
              reuseIdentifier:@"rec-release"];
        }
        NSArray<NSString *> *row =
            indexPath.row >= 0 &&
                    indexPath.row < (NSInteger)_releaseRows.count
                ? _releaseRows[(NSUInteger)indexPath.row] : nil;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.font =
            LCScaledMono(14, UIFontWeightRegular);
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.textLabel.text = row.count > 0 ? row[0] : nil;
        cell.detailTextLabel.font =
            LCScaledFont(13, UIFontWeightRegular);
        cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.text = row.count > 1 ? row[1] : nil;
        BOOL hasNotes = row.count > 2 && row[2].length > 0;
        cell.selectionStyle = hasNotes
            ? UITableViewCellSelectionStyleDefault
            : UITableViewCellSelectionStyleNone;
        cell.accessoryType = hasNotes
            ? UITableViewCellAccessoryDisclosureIndicator
            : UITableViewCellAccessoryNone;
        return cell;
    }
    if (kind == LCRecommendedSectionReadme &&
        indexPath.row > 0 && !_loadFailed) {
        // Show More/Less under the collapsed README
        // (Hui 2026-12-28: default a few lines).
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:@"rec-readme-toggle"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleDefault
              reuseIdentifier:@"rec-readme-toggle"];
        }
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.textLabel.numberOfLines = 1;
        cell.textLabel.font =
            LCScaledFont(15, UIFontWeightRegular);
        cell.textLabel.textColor = LCUpdaterAccentColor();
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.textLabel.text = LCLocalized(
            _readmeExpanded ? @"Show Less" : @"Show More");
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.accessoryView = nil;
        return cell;
    }
    if (kind == LCRecommendedSectionReadme &&
        indexPath.row > 0) {
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:@"rec-retry"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleDefault
              reuseIdentifier:@"rec-retry"];
        }
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.textLabel.numberOfLines = 1;
        cell.textLabel.font =
            LCScaledFont(15, UIFontWeightRegular);
        cell.textLabel.textColor = LCUpdaterAccentColor();
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.textLabel.text = LCLocalized(@"Retry");
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.accessoryView = nil;
        return cell;
    }
    // Description / README body rows, same styling as the
    // app detail Description section.
    UITableViewCell *cell = [tableView
        dequeueReusableCellWithIdentifier:@"rec-body"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleDefault
          reuseIdentifier:@"rec-body"];
    }
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.font = LCScaledFont(14, UIFontWeightRegular);
    cell.textLabel.textColor = LCUpdaterInkColor();
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    if (kind == LCRecommendedSectionDescription) {
        cell.textLabel.attributedText = nil;
        cell.textLabel.text = _descText;
    } else if (_loadFailed) {
        cell.textLabel.attributedText = nil;
        cell.textLabel.text = LCLocalized(
            @"Could not load details. Check your connection and try again.");
    } else if (_readmeText) {
        cell.textLabel.attributedText = _readmeText;
        if (!_readmeExpanded && [self readmeIsLong]) {
            cell.textLabel.numberOfLines = 6;
            cell.textLabel.lineBreakMode =
                NSLineBreakByTruncatingTail;
        }
    } else {
        cell.textLabel.attributedText = nil;
        cell.textLabel.text = _loading ? nil
            : LCLocalized(@"No README available.");
        if (_loading) {
            UIActivityIndicatorView *spinner =
                [[UIActivityIndicatorView alloc]
                    initWithActivityIndicatorStyle:
                        UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
        }
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger kindValue = [self sectionKindAt:indexPath.section];
    if (kindValue < 0) {
        return;
    }
    LCRecommendedSection kind = (LCRecommendedSection)kindValue;
    if (kind == LCRecommendedSectionReleases) {
        NSArray<NSString *> *row =
            indexPath.row >= 0 &&
                    indexPath.row < (NSInteger)_releaseRows.count
                ? _releaseRows[(NSUInteger)indexPath.row] : nil;
        if (row.count > 2 && row[2].length) {
            LCUpdaterLightHaptic();
            LCUpdaterPresentFullNotes(self,
                LCLocalizedFormat(@"Release Notes · %@", row[0]),
                row[2], YES);
        }
    } else if (kind == LCRecommendedSectionCopy) {
        [UIPasteboard generalPasteboard].string = _repo;
        LCUpdaterLightHaptic();
        LCUpdaterShowToastOnController(self,
            LCLocalized(@"Copied"), LCUpdaterToastStyleSuccess);
    } else if (kind == LCRecommendedSectionReadme &&
               indexPath.row > 0) {
        if (_loadFailed) {
            [self loadForce:YES];
        } else {
            _readmeExpanded = !_readmeExpanded;
            [tableView reloadSections:
                [NSIndexSet indexSetWithIndex:
                    (NSUInteger)indexPath.section]
                withRowAnimation:UITableViewRowAnimationAutomatic];
        }
    }
}
- (void)load {
    [self loadForce:NO];
}
/// Retry row forces past the cache; a plain entry serves
/// a fresh (<10 min) cached payload with no requests.
- (void)loadForce:(BOOL)force {
    NSString *cacheKey = _repo.lowercaseString;
    if (!force) {
        NSDictionary *cached =
            [LCRecommendedDetailCache() objectForKey:cacheKey];
        NSDate *at = cached[@"at"];
        if ([at isKindOfClass:[NSDate class]] &&
            -[at timeIntervalSinceNow] < 600) {
            _loadGeneration++;
            for (LCRecommendedFetch *fetch in _fetches) {
                [fetch cancel];
            }
            _fetches = nil;
            [self applyPayload:cached];
            return;
        }
    }
    NSUInteger generation = ++_loadGeneration;
    _loading = YES;
    _loadFailed = NO;
    [self.tableView reloadData];
    for (LCRecommendedFetch *fetch in _fetches) {
        [fetch cancel];
    }
    _fetches = [NSMutableArray array];
    NSArray<NSString *> *parts =
        [_repo componentsSeparatedByString:@"/"];
    if (parts.count != 2 || !parts[0].length || !parts[1].length) {
        _loading = NO;
        _loadFailed = YES;
        [self.tableView reloadData];
        return;
    }
    NSMutableCharacterSet *allowed =
        [[NSCharacterSet URLPathAllowedCharacterSet] mutableCopy];
    [allowed removeCharactersInString:@"/"];
    NSString *repoPath = [NSString stringWithFormat:@"%@/%@",
        [parts[0] stringByAddingPercentEncodingWithAllowedCharacters:allowed],
        [parts[1] stringByAddingPercentEncodingWithAllowedCharacters:allowed]];
    // All three requests in parallel (was serial semaphore
    // waits: worst case ~60s of spinner), each size-capped.
    dispatch_group_t group = dispatch_group_create();
    __block NSDictionary *repoJSON = nil;
    __block NSArray *releases = nil;
    __block NSString *readme = nil;
    NSArray<NSString *> *paths = @[
        [NSString stringWithFormat:@"repos/%@", repoPath],
        [NSString stringWithFormat:
            @"repos/%@/releases?per_page=5", repoPath],
        [NSString stringWithFormat:@"repos/%@/readme", repoPath],
    ];
    NSArray<NSString *> *accepts = @[
        @"application/vnd.github+json",
        @"application/vnd.github+json",
        @"application/vnd.github.raw+json",
    ];
    NSUInteger caps[3] = {256 * 1024, 512 * 1024, 256 * 1024};
    for (int i = 0; i < 3; i++) {
        NSURL *url = [NSURL URLWithString:
            [@"https://api.github.com/"
                stringByAppendingString:paths[(NSUInteger)i]]];
        if (!url) { continue; }
        NSMutableURLRequest *request =
            [NSMutableURLRequest requestWithURL:url];
        request.timeoutInterval = 20;
        [request setValue:accepts[(NSUInteger)i]
       forHTTPHeaderField:@"Accept"];
        dispatch_group_enter(group);
        LCRecommendedFetch *fetch = [[LCRecommendedFetch alloc]
            initWithRequest:request cap:caps[i]
                 completion:^(NSData *data) {
            if (data.length) {
                if (i == 2) {
                    readme = [[NSString alloc] initWithData:data
                        encoding:NSUTF8StringEncoding];
                } else {
                    // Type-checked: an error/rate-limit body
                    // or a hostile payload can be an array,
                    // string or number where a dict/array is
                    // expected; subscripting it crashed.
                    id json = [NSJSONSerialization
                        JSONObjectWithData:data options:0
                                     error:nil];
                    if (i == 0 &&
                        [json isKindOfClass:[NSDictionary class]]) {
                        repoJSON = json;
                    } else if (i == 1 &&
                        [json isKindOfClass:[NSArray class]]) {
                        releases = json;
                    }
                }
            }
            dispatch_group_leave(group);
        }];
        [_fetches addObject:fetch];
        [fetch start];
    }
    __weak typeof(self) weakSelf = self;
    dispatch_group_notify(group,
        dispatch_get_main_queue(), ^{
        LCUpdaterRecommendedDetailViewController *page = weakSelf;
        if (!page || generation != page->_loadGeneration) {
            return;
        }
        page->_fetches = nil;
        if (!repoJSON && !readme.length) {
            page->_loading = NO;
            page->_loadFailed = YES;
            [page.tableView reloadData];
            return;
        }
        NSDictionary *payload =
            [page payloadFromRepoJSON:repoJSON
                             releases:releases
                               readme:readme];
        NSMutableDictionary *stamped = [payload mutableCopy];
        stamped[@"at"] = [NSDate date];
        [LCRecommendedDetailCache() setObject:stamped
                                       forKey:cacheKey];
        [page applyPayload:payload];
    });
}
/// Parse + validate into a cacheable payload (strings and
/// row arrays only; the attributed README renders at
/// apply time so Dynamic Type / color changes stay live).
- (NSDictionary *)payloadFromRepoJSON:(NSDictionary *)repoJSON
                             releases:(NSArray *)releases
                               readme:(NSString *)readme {
    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    id desc = repoJSON[@"description"];
    if ([desc isKindOfClass:[NSString class]] &&
        [(NSString *)desc length]) {
        payload[@"desc"] = desc;
    }
    NSMutableArray<NSArray<NSString *> *> *rows =
        [NSMutableArray array];
    for (id entry in releases ?: @[]) {
        if (![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        id tag = entry[@"tag_name"];
        id date = entry[@"published_at"];
        if ([tag isKindOfClass:[NSString class]] &&
            [(NSString *)tag length]) {
            id body = entry[@"body"];
            NSString *notes = [body isKindOfClass:[NSString class]]
                ? (NSString *)body : @"";
            if (notes.length > 20000) {
                NSRange range = [notes
                    rangeOfComposedCharacterSequencesForRange:
                        NSMakeRange(0, 20000)];
                notes = [notes substringWithRange:range];
            }
            [rows addObject:@[tag,
                [date isKindOfClass:[NSString class]]
                    ? [date substringToIndex:
                          MIN((NSUInteger)10,
                              [(NSString *)date length])]
                    : @"",
                notes]];
        }
        if (rows.count >= 5) { break; }
    }
    payload[@"rows"] = rows;
    // Header meta line, app-detail style:
    // "v0.0.6 · 2026-11-29 · ★ 140".
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    if (rows.count) {
        [meta addObject:rows.firstObject[0]];
        if (rows.firstObject[1].length) {
            [meta addObject:rows.firstObject[1]];
        }
    }
    id stars = repoJSON[@"stargazers_count"];
    if ([stars isKindOfClass:[NSNumber class]] &&
        CFGetTypeID((__bridge CFTypeRef)stars) !=
            CFBooleanGetTypeID()) {
        [meta addObject:[NSString stringWithFormat:@"★ %@", stars]];
    }
    payload[@"meta"] = [meta componentsJoinedByString:@" · "];
    if (readme.length) {
        NSString *capped = readme;
        if (readme.length > 60000) {
            NSRange range = [readme
                rangeOfComposedCharacterSequencesForRange:
                    NSMakeRange(0, 60000)];
            capped = [readme substringWithRange:range];
        }
        payload[@"readme"] = capped;
    }
    return payload;
}
- (void)applyPayload:(NSDictionary *)payload {
    _loading = NO;
    _loadFailed = NO;
    NSString *desc = payload[@"desc"];
    _descText = [desc isKindOfClass:[NSString class]] &&
            desc.length
        ? desc : _fallbackDescription;
    _releaseRows =
        [payload[@"rows"] isKindOfClass:[NSArray class]]
            ? payload[@"rows"] : @[];
    NSString *meta = payload[@"meta"];
    _metaLine = [meta isKindOfClass:[NSString class]] ? meta : nil;
    NSString *readme = payload[@"readme"];
    _readmeText = [readme isKindOfClass:[NSString class]] &&
            readme.length
        ? LCMarkdownAttributedString(readme, 14,
              LCUpdaterInkColor(), NO)
        : nil;
    [self reloadHeader];
    [self.tableView reloadData];
    if (self.view.window) {
        if (!_didScrollToInitialSection) {
            _didScrollToInitialSection =
                [self scrollToInitialSection];
        }
    }
}
@end

@interface LCUpdaterTweaksViewController ()
- (NSString *)detailTextForItem:(LCUpdaterTweakItem *)item
                         source:(LCUpdaterTweakSource *)source;
/// Ivar-free variant for the background scan: same-name
/// counts and update results come from the scanned state,
/// not the published ivars, so row models build off-main.
- (NSString *)detailTextForItem:(LCUpdaterTweakItem *)item
                         source:(LCUpdaterTweakSource *)source
                sameNameCounts:(NSDictionary<NSString *, NSNumber *> *)sameNameCounts
                  updateResults:(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)updateResults;
@end

@implementation LCUpdaterTweaksViewController {
    NSString *_folder; // nil = Tweaks root (or Global folder page)
    BOOL _isGlobalFolderPage; // Folders>Global: root tweaks as folder page
    UIView *_pageHeader;
    NSDictionary<NSString *, NSNumber *> *_folderEnabledCounts;
    NSSet<NSString *> *_folderUpdatePaths;
    NSSet<NSString *> *_folderSelfPaths;
    NSUInteger _totalTweakCount;
    NSArray<LCUpdaterTweakItem *> *_tweaks;
    NSArray<LCUpdaterTweakItem *> *_folders;
    NSDictionary<NSString *, NSNumber *> *_folderCounts;
    /// lowercase displayName -> count, rebuilt once per
    /// reload; detailText used to rescan _tweaks per cell
    /// (O(N^2) while scrolling).
    NSDictionary<NSString *, NSNumber *> *_sameNameCounts;
    NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *_updateResults;
    BOOL _checkingAll;
    BOOL _didShowRestartPrompt; // 1.5.15/1.5.16: one restart prompt per page session, even for multi-file picks
    BOOL _didShowNextLaunchNote; // 1.5.16: folder-tweak note, tracked separately from the restart prompt
    UIBarButtonItem *_checkAllItem;
    UIBarButtonItem *_menuItem;
    UIButton *_searchPlusButton;
    NSMutableSet<NSString *> *_toggleInFlightPaths;
    BOOL _batchInFlight;
    NSUInteger _batchGeneration;
    BOOL _orphanPromptInFlight;
    /// Orphan pairs answered "Not Now" or whose transfer
    /// failed this page session: skipped by
    /// presentNextOrphanTransferPrompt so a failed pair
    /// at the queue head cannot re-present forever
    /// (route-C M4). The manager queue keeps them; a
    /// fresh page / next launch asks again.
    NSMutableSet<NSString *> *_orphanDeferredPairs;
    NSMutableSet<NSString *> *_batchSelectedPaths;
    UIMenu *_plusMenu;
    UIView *_batchBar;
    NSLayoutConstraint *_batchBarBottomConstraint;
    UIButton *_batchEnableButton;
    UIButton *_batchDisableButton;
    UILabel *_batchCountLabel;
    CGFloat _batchBarContentInset; // bottom inset we applied, for restore
    CGFloat _keyboardBottomInset; // keyboard overlap, same restore rule
    UIAction *_selectAction;
    BOOL _backingUp;
    UIRefreshControl *_refresh;
    // Update-source failures live in the manager's shared store
    // (NSError + source fingerprint), not per controller: a UI
    // rebuild for a language switch must not drop the row
    // warnings, and the error re-renders in the new language.
    NSMutableArray<NSURL *> *_pendingLocalImports; // serialized multi-file picks
    BOOL _localImportInFlight;
    NSArray<LCUpdaterTweakItem *> *_visibleTweaks;
    NSArray<LCUpdaterTweakItem *> *_visibleFolders;
    NSString *_searchQuery;
    UISearchBar *_searchBar;
    UILongPressGestureRecognizer *_folderLongPress;
    UITapGestureRecognizer *_blankTap;
    // Root only: lowercase repos from the recommended list
    // already on disk (recomputed in reload, where the disk
    // scan already happens). Empty inside folders.
    NSSet<NSString *> *_installedRecommendedRepos;
    /// Same-named, unbound: Installed label, tappable pill.
    NSSet<NSString *> *_claimedRecommendedRepos;
    BOOL _searchingGitHubTweaks;
    UITableView *_tweaksTableView;
    NSLayoutConstraint *_tableTopConstraint;
    LCUpdaterTopBarCollapser *_topCollapser;
    CGFloat _baseBottomInset;
    NSDictionary<NSString *, LCUpdaterTweakRowModel *> *_rowModels;
    NSArray<NSDictionary<NSString *, NSString *> *> *_recommendedEntries;
    NSString *_lastReloadSignature;
    // Async reload/signature-check generation: only the
    // latest job may publish.
    NSUInteger _reloadGeneration;
    NSUInteger _searchGeneration;
    // Reload coalescing: a request during a scan (or a
    // scroll/transition-deferred publish) marks one
    // trailing rescan instead of starting a parallel scan
    // whose result the generation check would discard.
    BOOL _reloadInFlight;
    BOOL _reloadPending;
    NSString *_pendingReloadPrecomputed;
    NSMutableArray<void (^)(void)> *_pendingReloadCompletions;
    // Deferred-publish tokens: timer + transition-coordinator
    // retries race to publish one scanned state; the handled
    // token makes apply + completion exactly-once.
    NSUInteger _publishToken;
    NSMutableIndexSet *_handledPublishTokens;
    // NO until the first scanned state lands: first paint
    // shows a loading spinner (route-D M10), never the
    // empty-state / recommended rows a not-yet-loaded list
    // would otherwise flash.
    BOOL _hasLoadedOnce;
    UIView *_firstLoadPlaceholder;
    // Duplicate-check (existingCopies) in flight: the async
    // scan must not let a second tap stack a second card.
    BOOL _existingCopiesCheckInFlight;
    CGFloat _cachedRowHeight;
    CGFloat _cachedFolderRowHeight;
    NSString *_cachedRowHeightCategory;
    BOOL _cachedRowHeightBold;
}
- (instancetype)initWithFolder:(NSString *)relativeFolderPath {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _folder = [relativeFolderPath copy];
        _tweaks = @[];
        _folders = @[];
        _visibleTweaks = @[];
        _visibleFolders = @[];
        _pendingReloadCompletions = [NSMutableArray array];
        _handledPublishTokens = [NSMutableIndexSet indexSet];
        // All Tweaks controllers (root + folder drill-downs) share one
        // results cache, so a bulk check from the root is visible inside
        // a folder and vice versa.
        _updateResults = [[LCUpdaterTweakManager sharedManager] sharedUpdateResultsSnapshot];
    }
    return self;
}
- (instancetype)initGlobalFolderPage {
    self = [self initWithFolder:nil];
    if (self) { _isGlobalFolderPage = YES; }
    return self;
}
- (BOOL)isFolderPage { return _folder.length || _isGlobalFolderPage; }
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }
/// UITableViewController's setTableView: also assigns the
/// table to `view`. Keep our own storage so `view` stays
/// the container below (same pattern as Storage).
- (UITableView *)tableView {
    return _tweaksTableView;
}
- (void)setTableView:(UITableView *)tableView {
    _tweaksTableView = tableView;
    tableView.dataSource = self;
    tableView.delegate = self;
}
/// Container view so the native-root search row can float
/// over the table like Browse/Installed (UIViewController
/// + sibling table). As a UITableViewController subview it
/// landed inside the scroll view: leading/trailing anchors
/// resolved against the content area, the width collapsed
/// to the compressed search field, and the row rendered as
/// a narrow capsule at the left edge (Hui screenshot
/// 2026-12-25, head 4533c5b).
- (void)loadView {
    UIView *container = [[UIView alloc]
        initWithFrame:UIScreen.mainScreen.bounds];
    container.backgroundColor = LCUpdaterPaperColor();
    container.opaque = YES;
    UITableView *table = [[UITableView alloc]
        initWithFrame:CGRectZero
                style:UITableViewStyleGrouped];
    table.backgroundColor = LCUpdaterPaperColor();
    table.opaque = YES;
    table.translatesAutoresizingMaskIntoConstraints = NO;
    // Register before the data source is wired (setTableView:)
    // and before any layout can run: viewDidLoad's native-root
    // branch forces layoutIfNeeded for the collapser, which
    // makes the table dequeue the empty-state cell while
    // _visibleTweaks is still nil. Registration used to sit
    // after that layout, so the first dequeue of @"empty"
    // threw NSInternalInconsistencyException (Hui crash
    // 2026-12-26, head 43deb6c).
    [table registerClass:[LCUpdaterTweakCell class]
        forCellReuseIdentifier:@"tweak"];
    [table registerClass:[LCUpdaterTweakCell class]
        forCellReuseIdentifier:@"recommended"];
    [table registerClass:[LCUpdaterTweakCell class]
        forCellReuseIdentifier:@"folder"];
    [table registerClass:[LCUpdaterEmptyCell class]
        forCellReuseIdentifier:@"empty"];
    [container addSubview:table];
    _tableTopConstraint =
        [table.topAnchor constraintEqualToAnchor:container.topAnchor];
    [NSLayoutConstraint activateConstraints:@[
        _tableTopConstraint,
        [table.leadingAnchor
            constraintEqualToAnchor:container.leadingAnchor],
        [table.trailingAnchor
            constraintEqualToAnchor:container.trailingAnchor],
        [table.bottomAnchor
            constraintEqualToAnchor:container.bottomAnchor],
    ]];
    self.view = container;
    self.tableView = table;
}
/// Plus entry points (toolbar item + native-root search-row
/// button) share one enabled state: batch selection, check-all
/// and backup all close the menu. The search-row button used
/// to stay live through all three.
- (void)updatePlusEnabled {
    BOOL enabled = !self.isEditing && !_checkingAll && !_backingUp;
    _menuItem.enabled = enabled;
    _searchPlusButton.enabled = enabled;
}
- (UIMenu *)plusMenu {
    // Lazy: native container reads this before our view loads
    // (initial page is not Tweaks), so building only in
    // viewDidLoad left the switcher-row "+" menu nil.
    if (!_plusMenu) { [self buildPlusMenu]; }
    return _plusMenu;
}
- (void)buildPlusMenu {
    if (_plusMenu) { return; }
    __weak typeof(self) weakSelf = self;
    UIAction *createFolderAction = nil;
    if (![self isFolderPage]) {
        createFolderAction = [UIAction actionWithTitle:LCLocalized(@"New Folder")
                                                 image:[UIImage systemImageNamed:@"folder"]
                                            identifier:nil
                                               handler:^(__unused __kindof UIAction *action) { [weakSelf createFolderTapped]; }];
    }
    NSMutableArray<UIMenuElement *> *menuChildren = [NSMutableArray arrayWithArray:@[
        [UIAction actionWithTitle:LCLocalized(@"Import from Files")
                            image:[UIImage systemImageNamed:@"square.and.arrow.down"]
                       identifier:nil
                          handler:^(__unused __kindof UIAction *action) { [weakSelf importFromFileTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"Import from URL")
                            image:[UIImage systemImageNamed:@"link"]
                       identifier:nil
                          handler:^(__unused __kindof UIAction *action) { [weakSelf importFromURLTapped]; }],
        [UIAction actionWithTitle:LCLocalized(@"Search / Import from GitHub")
                            image:[UIImage systemImageNamed:@"magnifyingglass"]
                       identifier:nil
                          handler:^(__unused __kindof UIAction *action) { [weakSelf importFromGitHubTapped]; }],
        (_selectAction = [UIAction actionWithTitle:LCLocalized(@"Select to Enable/Disable…")
                            image:[UIImage systemImageNamed:@"checkmark.circle"]
                       identifier:nil
                          handler:^(__unused __kindof UIAction *action) { [weakSelf beginBatchSelect]; }]),
        [UIAction actionWithTitle:LCLocalized(@"Back Up All Tweaks")
                            image:[UIImage systemImageNamed:@"archivebox"]
                       identifier:nil
                          handler:^(__unused __kindof UIAction *action) { [weakSelf backupAllTweaks]; }],
        [UIAction actionWithTitle:LCLocalized(@"Restore from Backup…")
                            image:[UIImage systemImageNamed:@"arrow.counterclockwise"]
                       identifier:nil
                          handler:^(__unused __kindof UIAction *action) { [weakSelf restoreFromBackup]; }],
        [UIAction actionWithTitle:LCLocalized(@"Sign Current Folder")
                            image:[UIImage systemImageNamed:@"signature"]
                       identifier:nil
                          handler:^(__unused __kindof UIAction *action) { [weakSelf signAllTapped]; }]
    ]];
    if (createFolderAction) {
        [menuChildren insertObject:createFolderAction atIndex:0];
    }
    if (![self isFolderPage]) {
        // Native root has no toolbar check button (search row
        // + "+" only), so the plus menu carries the check
        // entry; the modal root keeps its toolbar button and
        // gains the same menu item. No layout change.
        [menuChildren insertObject:
            [UIAction actionWithTitle:LCLocalized(@"Check for Updates")
                                image:[UIImage systemImageNamed:@"arrow.clockwise"]
                           identifier:nil
                              handler:^(__unused __kindof UIAction *action) { [weakSelf checkAllTapped]; }]
                           atIndex:0];
    }
    _plusMenu = [UIMenu menuWithTitle:@"" children:menuChildren];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.title = _isGlobalFolderPage ? LCLocalized(@"Global")
        : _folder.length ? [_folder lastPathComponent]
        : (LCUpdaterIsNativeEmbedded(self)
            ? nil : LCLocalized(@"Tweaks"));
    self.view.backgroundColor = LCUpdaterPaperColor();
    // Unify with Installed/Sources (Hui 2026-12-17): inline title.
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (![self isFolderPage] && !LCUpdaterIsNativeEmbedded(self)) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
    // 1.5.1: text button -> arrow.clockwise icon (same action, same
    // enabled/disabled toggling); accessibility label keeps the name.
    _checkAllItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                                                     style:UIBarButtonItemStylePlain
                                                    target:self
                                                    action:@selector(checkAllTapped)];
    _checkAllItem.accessibilityLabel = LCLocalized(@"Check for Updates");
    [self buildPlusMenu];
    _menuItem = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"plus"] menu:_plusMenu];
    _menuItem.accessibilityLabel = LCLocalized(@"Add");
    BOOL nativeRoot = ![self isFolderPage] && LCUpdaterIsNativeEmbedded(self);
    if (!nativeRoot) {
        self.navigationItem.rightBarButtonItems =
            @[_checkAllItem, _menuItem];
    } else {
        // Native root: search row with "+" beside it, aligned
        // with Sources (beta.15; switcher-row "+" read as
        // misplaced). Menu is the same plus menu.
        _searchBar = [[UISearchBar alloc] init];
        _searchBar.delegate = self;
        _searchBar.placeholder = LCLocalized(@"Search tweaks");
        LCUpdaterStyleSearchBar(_searchBar);
        [_searchBar.heightAnchor constraintEqualToConstant:40].active = YES;
        _searchBar.translatesAutoresizingMaskIntoConstraints = NO;
        UIButton *plus = LCUpdaterMakeGroupedPlusButton(LCLocalized(@"Add"));
        _searchPlusButton = plus;
        plus.menu = _plusMenu;
        plus.showsMenuAsPrimaryAction = YES;
        [self updatePlusEnabled];
        UIStackView *searchRow = [[UIStackView alloc]
            initWithArrangedSubviews:@[_searchBar, plus]];
        searchRow.axis = UILayoutConstraintAxisHorizontal;
        searchRow.alignment = UIStackViewAlignmentCenter;
        searchRow.spacing = 8;
        searchRow.directionalLayoutMargins =
            NSDirectionalEdgeInsetsMake(0, 8, 0, 16);
        searchRow.layoutMarginsRelativeArrangement = YES;
        searchRow.translatesAutoresizingMaskIntoConstraints = NO;
        [_searchBar setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                   forAxis:UILayoutConstraintAxisHorizontal];
        [_searchBar setContentHuggingPriority:UILayoutPriorityDefaultLow
                                      forAxis:UILayoutConstraintAxisHorizontal];
        // Same structure as Browse/Installed: overlay search
        // row in a top stack pinned to safeArea top + 2,
        // height 40, leading/trailing to the container
        // (self.view is the container, not the table — see
        // loadView), collapsed on scroll up by the shared
        // LCUpdaterTopBarCollapser. The previous fixed header
        // view only matched the other tabs' position (Hui
        // video 2026-12-25); it never collapsed, so the
        // search row stayed while Browse's hid (Hui
        // 2026-12-26). The collapser's solid backdrop replaces
        // the old opaque header background.
        [searchRow.heightAnchor constraintEqualToConstant:40].active = YES;
        UIView *pageHeader = LCUpdaterPageHeaderView(
            LCLocalizedFormat(@"%lu tweaks · %lu folders",
                (unsigned long)_totalTweakCount,
                (unsigned long)_folders.count + 1),
            LCLocalized(@"Tweaks"),
            LCLocalized(@"Global · UIAddOns · app folders"));
        _pageHeader = pageHeader;
        pageHeader.translatesAutoresizingMaskIntoConstraints = NO;
        UIStackView *topStack = [[UIStackView alloc]
            initWithArrangedSubviews:@[pageHeader, searchRow]];
        topStack.axis = UILayoutConstraintAxisVertical;
        topStack.spacing = 4;
        topStack.translatesAutoresizingMaskIntoConstraints = NO;
        [self.view addSubview:topStack];
        _topCollapser = [[LCUpdaterTopBarCollapser alloc]
            initWithStack:topStack hostView:self.view
            collapsibleSearchRow:searchRow];
        UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
        // Table top moves to the safe area like
        // Browse/Installed: the collapser's top inset
        // (expanded header + 4) is measured from there, and
        // the resting first row lands at the same absolute Y
        // as the old safeTop + 56 inset from the view top.
        // Folder/modal pages keep the container-top anchor
        // and automatic inset adjustment.
        _tableTopConstraint.active = NO;
        [NSLayoutConstraint activateConstraints:@[
            [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor
                                               constant:2],
            [topStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [topStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [self.tableView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        ]];
        // Registered after layout so the header height (and
        // thus the content inset) is known before first
        // display, mirroring Browse/Installed. Registration
        // also switches the table to Never inset adjustment
        // with the collapser owning the top inset.
        [self.view bringSubviewToFront:topStack];
        [self.view layoutIfNeeded];
        [_topCollapser registerScrollView:self.tableView];
    }
    if ([self isFolderPage]) {
        // Folder page header (prototype p34): kicker back
        // link, folder title, counts meta updated on scan.
        _pageHeader = LCUpdaterPageHeaderViewSmall(
            [@"‹ " stringByAppendingString:LCLocalized(@"Tweaks")],
            self.title, nil);
        LCSizeTableHeader(self.tableView, _pageHeader);
    }
    // Keyboard must be dismissible: drag scrolls it away
    // (was None, so only the search key resigned and the
    // keyboard trapped the list). Tap on empty table area
    // resigns too; row taps keep their navigation.
    self.tableView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    _blankTap =
        [[UITapGestureRecognizer alloc]
            initWithTarget:self
                    action:@selector(handleBlankTap:)];
    _blankTap.cancelsTouchesInView = NO;
    _blankTap.delegate = self;
    [self.tableView addGestureRecognizer:_blankTap];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualReload) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    // Search keyboard must not cover the last rows / batch
    // bar: grow the bottom inset by the keyboard overlap.
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(keyboardFrameWillChange:)
            name:UIKeyboardWillChangeFrameNotification object:nil];
    if (![self isFolderPage]) {
        // Orphan evaluation finishes asynchronously after
        // the scan that queued it: viewWillAppear's one
        // dispatch usually ran before the pair existed, so
        // the prompt waited for the next appearance. The
        // manager posts this when the queue changes.
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(orphanTransfersDidChange:)
                name:LCUpdaterOrphanTransfersDidChangeNotification
              object:nil];
    }
    // Long-press a folder row for its management page (tap still drills down).
    // C10: delegate allows simultaneous recognition with the table's
    // context-menu long-press (tweak rows), which otherwise wins the
    // gesture and the folder press never fires (or vice versa).
    _folderLongPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleFolderLongPress:)];
    _folderLongPress.delegate = self;
    [self.tableView addGestureRecognizer:_folderLongPress];
    // Cell classes are registered in loadView, before the
    // data source is wired and before the layoutIfNeeded
    // above can dequeue (see loadView).
    // Fixed row height (heightForRowAtIndexPath): automatic
    // dimension measured every row's constraint stack while
    // scrolling. Accessibility categories fall back to
    // automatic dimension there.
    CGFloat estimatedHeight = [self tweakRowHeight];
    self.tableView.estimatedRowHeight =
        estimatedHeight == UITableViewAutomaticDimension
            ? 72 : estimatedHeight;
    [self updateFirstLoadPlaceholder];
    [self reload];
}
/// First-scan placeholder (route-D M10): the list used
/// to sit blank (zero rows, Recommended gated off)
/// until the root + every folder scan landed, and a
/// language-switch rebuild replayed the blank. A
/// centered spinner as the table background view;
/// removed by the first published state. Spinner only:
/// there is no generic localized "Loading" key and
/// Localization is out of this batch's scope.
- (void)updateFirstLoadPlaceholder {
    if (_hasLoadedOnce) {
        if (self.tableView.backgroundView ==
            _firstLoadPlaceholder) {
            self.tableView.backgroundView = nil;
        }
        _firstLoadPlaceholder = nil;
        return;
    }
    if (_firstLoadPlaceholder) {
        return;
    }
    UIView *placeholder = [[UIView alloc] init];
    UIActivityIndicatorView *spinner =
        [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:
                UIActivityIndicatorViewStyleMedium];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [placeholder addSubview:spinner];
    [NSLayoutConstraint activateConstraints:@[
        [spinner.centerXAnchor
            constraintEqualToAnchor:placeholder.centerXAnchor],
        [spinner.centerYAnchor
            constraintEqualToAnchor:placeholder.centerYAnchor],
    ]];
    [spinner startAnimating];
    _firstLoadPlaceholder = placeholder;
    self.tableView.backgroundView = placeholder;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    if (![self isFolderPage]) {
        LCUpdaterSyncRootNavigationBar(self, YES, animated);
    }
    [_topCollapser expandAnimated:NO];
    // The results cache is shared with the other Tweaks controllers; a
    // bulk check that finished elsewhere shows up on appear.
    // Signature-cached: unchanged disk/registry/results skip
    // the rescan + row-model rebuild.
    [self reloadIfChanged];
    // Orphan-binding transfer prompts queued by the
    // scan (manual move, hash did not auto-claim).
    // Root page only, one at a time, after appear.
    if (![self isFolderPage]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf presentNextOrphanTransferPrompt];
        });
    }
}
- (void)orphanTransfersDidChange:(NSNotification *)note {
    (void)note;
    if ([self isFolderPage] || !self.isViewLoaded ||
        !self.view.window) {
        return;
    }
    // Posted from the manager's background evaluation;
    // presentation belongs on main.
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCUpdaterTweaksViewController *page = weakSelf;
        if (page && ![page isFolderPage] &&
            page.view.window) {
            [page presentNextOrphanTransferPrompt];
        }
    });
}
/// Ask per orphan->target pair. Transfer moves the
/// binding; Ignore dismisses the pair for good; Not Now
/// only defers it for this page session (it used to
/// dismiss permanently under a "Not Now" label, and was
/// the only escape from a failing transfer — route-C
/// M4/m20). Sequential: the next prompt waits for this
/// answer, and deferred/failed pairs are skipped so the
/// queue head cannot re-present in a loop.
- (void)presentNextOrphanTransferPrompt {
    if (_orphanPromptInFlight || !self.view.window ||
        self.presentedViewController) {
        return;
    }
    NSDictionary<NSString *, NSString *> *pair = nil;
    for (NSDictionary<NSString *, NSString *> *candidate in
         [LCUpdaterTweakManager sharedManager]
             .pendingOrphanBindingTransfers) {
        NSString *key = [NSString stringWithFormat:@"%@\n%@",
            candidate[@"orphan"] ?: @"",
            candidate[@"target"] ?: @""];
        if (![_orphanDeferredPairs containsObject:key]) {
            pair = candidate;
            break;
        }
    }
    if (!pair) {
        return;
    }
    _orphanPromptInFlight = YES;
    NSString *orphan = pair[@"orphan"];
    NSString *target = pair[@"target"];
    NSString *pairKey = [NSString stringWithFormat:@"%@\n%@",
        orphan ?: @"", target ?: @""];
    // hashMatch: the target's bytes hash to the orphan
    // binding's recorded payload — same tweak, moved.
    // Say so; it is stronger evidence than name alone.
    BOOL hashMatch = [pair[@"hashMatch"] isEqualToString:@"1"];
    NSString *message = hashMatch
        ? [NSString stringWithFormat:
              LCLocalized(@"%@ has no update source, but its "
                          @"file matches the binding for %@ "
                          @"(file no longer there). Move the "
                          @"binding to it?"),
              target, orphan]
        : [NSString stringWithFormat:
              LCLocalized(@"%@ has no update source. The "
                          @"binding for %@ (file no longer "
                          @"there) can move to it."),
              target, orphan];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:
            LCLocalized(@"Transfer Update Source?")
        message:message
        preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    void (^deferPair)(void) = ^{
        LCUpdaterTweaksViewController *page = weakSelf;
        if (!page) {
            return;
        }
        if (!page->_orphanDeferredPairs) {
            page->_orphanDeferredPairs = [NSMutableSet set];
        }
        [page->_orphanDeferredPairs addObject:pairKey];
    };
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Transfer")
        style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            BOOL transferred =
                [[LCUpdaterTweakManager sharedManager]
                    transferOrphanBindingFrom:orphan to:target];
            LCUpdaterTweaksViewController *page = weakSelf;
            if (page) { page->_orphanPromptInFlight = NO; }
            if (!transferred) {
                // Stale pair (target bound/deleted since
                // queueing, or a sibling pair won): say so
                // once and skip it this session instead of
                // re-presenting the same prompt forever.
                deferPair();
                if (page) {
                    LCUpdaterShowToastOnController(page,
                        LCLocalized(@"Operation Failed"),
                        LCUpdaterToastStyleWarning);
                }
            }
            [page reloadIfChanged];
            [page presentNextOrphanTransferPrompt];
        }]];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Ignore")
        style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            [[LCUpdaterTweakManager sharedManager]
                dismissOrphanBindingFrom:orphan to:target];
            LCUpdaterTweaksViewController *page = weakSelf;
            if (page) { page->_orphanPromptInFlight = NO; }
            [page presentNextOrphanTransferPrompt];
        }]];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Not Now")
        style:UIAlertActionStyleCancel
        handler:^(__unused UIAlertAction *action) {
            deferPair();
            LCUpdaterTweaksViewController *page = weakSelf;
            if (page) { page->_orphanPromptInFlight = NO; }
            [page presentNextOrphanTransferPrompt];
        }]];
    // A dropped presentation must not wedge the flag for
    // the page's life (route-C m21); the pair stays
    // queued and the next appearance retries. An
    // interactive dismiss defers like Not Now.
    LCUpdaterResolveOnInteractiveDismiss(alert, ^{
        deferPair();
        LCUpdaterTweaksViewController *page = weakSelf;
        if (page) { page->_orphanPromptInFlight = NO; }
        [page presentNextOrphanTransferPrompt];
    });
    LCUpdaterPresentFromHostWithResolution(self, alert,
        ^(BOOL presented) {
            if (!presented) {
                LCUpdaterTweaksViewController *page = weakSelf;
                if (page) {
                    page->_orphanPromptInFlight = NO;
                }
            }
        });
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:
                self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    boldChanged = previousTraitCollection.legibilityWeight !=
        self.traitCollection.legibilityWeight;
    if (!categoryChanged && !boldChanged) {
        return;
    }
    // estimatedRowHeight was set once in viewDidLoad: after a
    // Dynamic Type / bold change the table kept estimating
    // (and caching heights) at the old metrics until reload.
    if (self.isViewLoaded) {
        CGFloat estimatedHeight = [self tweakRowHeight];
        self.tableView.estimatedRowHeight =
            estimatedHeight == UITableViewAutomaticDimension
                ? 72 : estimatedHeight;
        [self.tableView reloadData];
    }
}
/// Fixed height for tweak/folder/recommended rows from the
/// scaled title/detail line heights + cell padding, cached
/// per content-size category + bold-text setting. Returns
/// UITableViewAutomaticDimension for accessibility sizes,
/// where fixed heights would clip.
- (CGFloat)tweakRowHeight {
    NSString *category =
        self.traitCollection.preferredContentSizeCategory;
    if (UIContentSizeCategoryIsAccessibilityCategory(category)) {
        return UITableViewAutomaticDimension;
    }
    BOOL bold = UIAccessibilityIsBoldTextEnabled();
    if (_cachedRowHeight > 0 &&
        [_cachedRowHeightCategory isEqualToString:category] &&
        _cachedRowHeightBold == bold) {
        return _cachedRowHeight;
    }
    // Density tiers: root large row 60 (padding 8/8,
    // spacing 4), folder page small row 40 (padding 4/4,
    // spacing 0; name14+detail12 lineHeights ~31.5 + 8
    // fits 40, tile 28 / switch 44x28 centered). Dynamic
    // Type growth past the tier still wins via max(), so
    // larger categories grow instead of clipping.
    CGFloat title = LCScaledFont(
        kLCDensityLargeName,
        UIFontWeightSemibold).lineHeight;
    CGFloat detail = LCScaledFont(12, UIFontWeightRegular).lineHeight;
    CGFloat computed = ceil(kCellPaddingY * 2
        + title + 4 + detail);
    _cachedRowHeight = MAX(computed, kLCDensityLargeRow);
    _cachedFolderRowHeight = _cachedRowHeight;
    _cachedRowHeightCategory = category;
    _cachedRowHeightBold = bold;
    return _cachedRowHeight;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    // Empty-state row keeps automatic height; every real row
    // (tweak / folder / recommended) is the fixed height.
    LCTweakSectionKind kind = [self kindForSection:indexPath.section];
    if ((kind == LCTweakSectionRoot ||
         kind == LCTweakSectionEnabled) &&
        _visibleTweaks.count == 0) {
        return UITableViewAutomaticDimension;
    }
    return [self tweakRowHeight];
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView != _tweaksTableView) {
        return;
    }
    LCUpdaterTabCapsuleScrollViewDidScroll(scrollView);
    // Mirror Browse/Installed: never collapse the search
    // row away while searching (first responder or a live
    // query); the collapser also guards first responder.
    if (_searchBar.isFirstResponder ||
        _searchBar.text.length > 0) {
        [_topCollapser expandAnimated:YES];
        return;
    }
    [_topCollapser handleScrollView:scrollView];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if (scrollView != _tweaksTableView) {
        return;
    }
    [_topCollapser scrollViewDidEndDragging:scrollView
                             willDecelerate:decelerate
                                   velocity:[scrollView.panGestureRecognizer
                                       velocityInView:scrollView]];
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    if (scrollView != _tweaksTableView) {
        return;
    }
    [_topCollapser scrollViewDidEndDecelerating:scrollView];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Push / tab switch / close: the search keyboard must
    // not ride over the next page. Query stays.
    [_searchBar resignFirstResponder];
    if (![self isFolderPage]) {
        LCUpdaterSyncRootNavigationBar(self, NO, animated);
    }
    // Leaving the page (drill-down, tab switch, close) ends batch
    // selection: the toolbar belongs to this page's navigation
    // controller and must not linger over the next page.
    if (self.isEditing) {
        [_batchSelectedPaths removeAllObjects];
        [self setEditing:NO animated:NO];
        _refresh.enabled = YES;
        if (!_checkingAll) {
            _checkAllItem.enabled = YES;
        }
        [self updatePlusEnabled];
    }
    [self removeBatchBar];
}
- (void)close {
    [[LCUpdaterUI sharedUI] closeManagerFromController:self];
}
/// Everything a reload's output depends on, cheaply: root /
/// folder directory mtimes, each known tweak file's mtime +
/// size (in-place replacement), the source registry, shared
/// update results, the self-plugin offer, and UI language.
/// viewWillAppear compares this instead of rescanning disk +
/// rebuilding row models on every tab switch / pop-back.
/// Takes the item lists explicitly so the stat pass can run
/// off-main against a captured / freshly scanned set.
- (NSString *)reloadSignatureForTweaks:(NSArray<LCUpdaterTweakItem *> *)tweaks
                               folders:(NSArray<LCUpdaterTweakItem *> *)folders {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    NSString *root = [manager tweaksRootPath] ?: @"";
    NSMutableString *signature = [NSMutableString stringWithFormat:
        @"%@|%@|%@|%@",
        _isGlobalFolderPage ? @"__global__" : (_folder ?: @""),
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @"",
        [[NSUserDefaults standardUserDefaults]
            dictionaryForKey:LCUpdaterTweakSourcesDefaultsKey] ?: @{}];
    NSMutableArray<NSString *> *directories =
        [NSMutableArray arrayWithObject:root];
    if (_folder.length) {
        [directories addObject:
            [root stringByAppendingPathComponent:_folder]];
    }
    for (LCUpdaterTweakItem *folder in folders ?: @[]) {
        [directories addObject:
            [root stringByAppendingPathComponent:folder.relativePath]];
    }
    // stat() directly: attributesOfItemAtPath allocated a
    // full attribute dictionary per directory/file.
    for (NSString *directory in directories) {
        struct stat st;
        long long mtime = stat(directory.fileSystemRepresentation,
                               &st) == 0
            ? (long long)st.st_mtimespec.tv_sec * 1000 +
                  st.st_mtimespec.tv_nsec / 1000000
            : 0;
        [signature appendFormat:@"|D%@:%lld", directory, mtime];
    }
    for (LCUpdaterTweakItem *item in tweaks ?: @[]) {
        NSString *path =
            [root stringByAppendingPathComponent:item.relativePath];
        struct stat st;
        BOOL ok = stat(path.fileSystemRepresentation, &st) == 0;
        [signature appendFormat:@"|F%@:%lld:%lld",
            item.relativePath,
            ok ? (long long)st.st_mtimespec.tv_sec * 1000 +
                     st.st_mtimespec.tv_nsec / 1000000 : 0,
            ok ? (long long)st.st_size : 0];
        // Source-error warning renders in the row detail but
        // was not keyed: an error appearing/clearing with
        // disk+registry unchanged skipped the reload and the
        // warning never showed (or never cleared).
        NSError *sourceError =
            [manager sourceErrorForRelativePath:item.relativePath];
        if (sourceError) {
            [signature appendFormat:@"|E%@:%@:%ld",
                item.relativePath, sourceError.domain,
                (long)sourceError.code];
        }
    }
    NSDictionary *results = [manager sharedUpdateResultsSnapshot];
    for (NSString *path in [results.allKeys
             sortedArrayUsingSelector:@selector(compare:)]) {
        LCUpdaterTweakUpdateInfo *info = results[path];
        // downloadURL/sha256/unknownInstalled/size decide what
        // the update row offers/installs; keying only
        // available+version let a corrected asset (same
        // version, new URL/hash) dedupe the reload away and
        // keep offering the stale download.
        [signature appendFormat:@"|R%@:%d:%@:%@:%@:%d:%@",
            path, info.available, info.version ?: @"",
            info.downloadURL.absoluteString ?: @"",
            info.sha256 ?: @"", info.unknownInstalled,
            info.size ?: @""];
    }
    LCUpdaterTweakUpdateInfo *selfInfo = [manager selfPluginUpdateInfo];
    [signature appendFormat:@"|S%d:%@:%@:%@:%d:%@",
        selfInfo.available, selfInfo.version ?: @"",
        selfInfo.downloadURL.absoluteString ?: @"",
        selfInfo.sha256 ?: @"", selfInfo.unknownInstalled,
        selfInfo.size ?: @""];
    return signature;
}
/// Appearance path: signature stat pass + (on change) the
/// rescan both run off-main. Unchanged signature publishes
/// nothing — no reloadData, no filter rebuild — the rows
/// on screen already render exactly this state.
- (void)reloadIfChanged {
    // First load (viewDidLoad) still scanning: it covers
    // this appearance; a signature pass + coalesced rescan
    // here would scan root + every folder twice on entry.
    if (!_hasLoadedOnce && _reloadInFlight) {
        return;
    }
    NSUInteger generation = ++_reloadGeneration;
    NSArray<LCUpdaterTweakItem *> *tweaks = _tweaks;
    NSArray<LCUpdaterTweakItem *> *folders = _folders;
    NSString *lastSignature = _lastReloadSignature;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        NSString *signature =
            [controller reloadSignatureForTweaks:tweaks
                                         folders:folders];
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweaksViewController *host = weakSelf;
            if (!host ||
                host->_reloadGeneration != generation) {
                return;
            }
            if (lastSignature &&
                [signature isEqualToString:lastSignature]) {
                host->_updateResults =
                    [[LCUpdaterTweakManager sharedManager]
                        sharedUpdateResultsSnapshot];
                [host refreshSelectActionAvailability];
                if (host.isEditing) {
                    [host updateBatchControls];
                }
                return;
            }
            [host reloadAsyncWithPrecomputedSignature:signature
                                           completion:nil];
        });
    });
}
/// Every reload is async: scan + signature + row models
/// off-main, publish on main (deferred past scroll /
/// transition). Callers that need the fresh rows on
/// screen chain reloadAsyncWithCompletion: instead.
- (void)reload {
    [self reloadAsyncWithCompletion:nil];
}
- (void)manualReload {
    __weak typeof(self) weakSelf = self;
    [self reloadAsyncWithCompletion:^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (controller) {
            LCUpdaterShowToastOnController(controller,
                LCLocalized(@"Refreshed"),
                LCUpdaterToastStyleSuccess);
        }
    }];
}
/// Disk scan half of a reload, ivar-free so it can run
/// off-main: tweaks/folders/counts/recommended/same-name/
/// update-results for one folder (nil = root).
- (NSDictionary *)scanTweaksForFolder:(NSString *)folder {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    NSDictionary *updateResults =
        [manager sharedUpdateResultsSnapshot];
    // A reload re-reads sources from disk; prune warnings whose
    // source was fixed (re-identified) or removed on the Manage
    // page. A warning for the still-current source survives —
    // including the reload after a language-switch rebuild.
    [manager pruneStaleSourceErrors];
    NSArray<LCUpdaterTweakItem *> *tweaks;
    NSArray<LCUpdaterTweakItem *> *folders;
    NSDictionary<NSString *, NSNumber *> *folderCounts;
    NSDictionary<NSString *, NSNumber *> *folderEnabledCounts;
    NSSet<NSString *> *folderUpdatePaths;
    NSSet<NSString *> *folderSelfPaths;
    NSUInteger totalTweakCount = 0;
    NSSet<NSString *> *installedRepos;
    NSSet<NSString *> *claimedRepos;
    if (_isGlobalFolderPage) {
        NSMutableArray<LCUpdaterTweakItem *> *rootOnly =
            [NSMutableArray array];
        for (LCUpdaterTweakItem *item in [manager scanRootItems]) {
            if (!item.isFolder) { [rootOnly addObject:item]; }
        }
        tweaks = rootOnly;
        folders = @[];
        folderCounts = @{};
        folderEnabledCounts = @{};
        folderUpdatePaths = [NSSet set];
        folderSelfPaths = [NSSet set];
        totalTweakCount = tweaks.count;
        installedRepos = [NSSet set];
        claimedRepos = [NSSet set];
    } else if (folder.length) {
        tweaks = [manager scanFolderItems:folder];
        folders = @[];
        folderCounts = @{};
        folderEnabledCounts = @{};
        folderUpdatePaths = [NSSet set];
        folderSelfPaths = [NSSet set];
        totalTweakCount = tweaks.count;
        installedRepos = [NSSet set];
        claimedRepos = [NSSet set];
    } else {
        NSArray<LCUpdaterTweakItem *> *all = [manager scanRootItems];
        NSMutableArray<LCUpdaterTweakItem *> *rootTweaks =
            [NSMutableArray array];
        NSMutableArray<LCUpdaterTweakItem *> *rootFolders =
            [NSMutableArray array];
        for (LCUpdaterTweakItem *item in all) {
            if (item.isFolder) {
                [rootFolders addObject:item];
            } else {
                [rootTweaks addObject:item];
            }
        }
        tweaks = rootTweaks;
        folders = rootFolders;
        NSMutableDictionary<NSString *, NSNumber *> *counts =
            [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSNumber *> *enabledCounts =
            [NSMutableDictionary dictionary];
        NSMutableSet<NSString *> *updatePaths = [NSMutableSet set];
        NSMutableSet<NSString *> *selfPaths = [NSMutableSet set];
        // Recommended installed state covers folder tweaks
        // too; reuse the per-folder scans the counts need
        // instead of scanning the disk a second time.
        NSMutableArray<LCUpdaterTweakItem *> *allTweaks =
            [rootTweaks mutableCopy];
        for (LCUpdaterTweakItem *subfolder in rootFolders) {
            NSArray<LCUpdaterTweakItem *> *folderItems =
                [manager scanFolderItems:subfolder.relativePath];
            counts[subfolder.relativePath] = @(folderItems.count);
            NSUInteger enabled = 0;
            for (LCUpdaterTweakItem *folderItem in folderItems) {
                if (folderItem.isEnabled) { enabled++; }
                if (folderItem.isSelfPlugin) {
                    [selfPaths addObject:subfolder.relativePath];
                }
                LCUpdaterTweakUpdateInfo *info =
                    folderItem.isSelfPlugin
                    ? [manager selfPluginUpdateInfo]
                    : updateResults[folderItem.relativePath];
                if (info && info.available) {
                    [updatePaths addObject:subfolder.relativePath];
                }
            }
            enabledCounts[subfolder.relativePath] = @(enabled);
            [allTweaks addObjectsFromArray:folderItems];
        }
        folderCounts = counts;
        folderEnabledCounts = enabledCounts;
        folderUpdatePaths = updatePaths;
        folderSelfPaths = selfPaths;
        totalTweakCount = allTweaks.count;
        NSDictionary<NSString *, NSSet<NSString *> *> *states =
            LCUpdaterRecommendedRepoStates(allTweaks);
        installedRepos = states[@"bound"];
        claimedRepos = states[@"claimed"];
    }
    NSMutableDictionary<NSString *, NSNumber *> *same =
        [NSMutableDictionary dictionary];
    for (LCUpdaterTweakItem *item in tweaks) {
        NSString *key = item.displayName.lowercaseString;
        if (!key.length) { continue; }
        same[key] = @([same[key] unsignedIntegerValue] + 1);
    }
    // Row models build here, on the scan queue: the O(N)
    // detail-text pass used to run on main inside every
    // async publish, landing in scroll/transition frames.
    NSDictionary<NSString *, LCUpdaterTweakRowModel *> *rowModels =
        [self rowModelsForTweaks:tweaks
                 sameNameCounts:same
                  updateResults:updateResults ?: @{}];
    return @{
        @"tweaks": tweaks ?: @[],
        @"folders": folders ?: @[],
        @"folderCounts": folderCounts ?: @{},
        @"folderEnabledCounts": folderEnabledCounts ?: @{},
        @"folderUpdatePaths": folderUpdatePaths ?: [NSSet set],
        @"folderSelfPaths": folderSelfPaths ?: [NSSet set],
        @"totalTweakCount": @(totalTweakCount),
        @"installedRepos": installedRepos ?: [NSSet set],
        @"claimedRepos": claimedRepos ?: [NSSet set],
        @"sameNameCounts": same,
        @"updateResults": updateResults ?: @{},
        @"rowModels": rowModels,
        @"recommendedEntries": LCUpdaterRecommendedTweaks(),
    };
}
/// Row models once per reload (see LCUpdaterTweakRowModel):
/// cellForRow then only assigns gated values. Ivar-free so
/// the scan queue can build them; detail text reads only
/// the passed counts/results plus the manager's locked
/// registry/error stores and the per-thread date cache.
- (NSDictionary<NSString *, LCUpdaterTweakRowModel *> *)
    rowModelsForTweaks:(NSArray<LCUpdaterTweakItem *> *)tweaks
       sameNameCounts:(NSDictionary<NSString *, NSNumber *> *)sameNameCounts
        updateResults:(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)updateResults {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    NSMutableDictionary<NSString *, LCUpdaterTweakRowModel *> *models =
        [NSMutableDictionary dictionaryWithCapacity:tweaks.count];
    for (LCUpdaterTweakItem *item in tweaks) {
        LCUpdaterTweakRowModel *model =
            [[LCUpdaterTweakRowModel alloc] init];
        NSString *cleanedName = nil;
        LCUpdaterTweakDisplayParts(item.displayName, &cleanedName, nil);
        model.cleanedName = cleanedName;
        model.source = [manager sourceForRelativePath:item.relativePath];
        model.detailText = [self detailTextForItem:item
                                            source:model.source
                                   sameNameCounts:sameNameCounts
                                     updateResults:updateResults];
        model.detailWarning =
            [model.detailText containsString:@"⚠"];
        model.tileColor = LCUpdaterTweakTileColor(cleanedName);
        model.info = item.isSelfPlugin
            ? [manager selfPluginUpdateInfo]
            : updateResults[item.relativePath];
        if (item.relativePath.length) {
            models[item.relativePath] = model;
        }
    }
    return models;
}
/// Publish a scanned state + signature atomically (main).
- (void)applyScannedState:(NSDictionary *)state
                signature:(NSString *)signature {
    _tweaks = state[@"tweaks"];
    _folders = state[@"folders"];
    _folderCounts = state[@"folderCounts"];
    _folderEnabledCounts = state[@"folderEnabledCounts"];
    _folderUpdatePaths = state[@"folderUpdatePaths"];
    _folderSelfPaths = state[@"folderSelfPaths"];
    _totalTweakCount = [state[@"totalTweakCount"] unsignedIntegerValue];
    [self updatePageHeaderCounts];
    _installedRecommendedRepos = state[@"installedRepos"];
    _claimedRecommendedRepos = state[@"claimedRepos"];
    _sameNameCounts = state[@"sameNameCounts"];
    _updateResults = state[@"updateResults"];
    _rowModels = state[@"rowModels"];
    _recommendedEntries = state[@"recommendedEntries"];
    _hasLoadedOnce = YES;
    if (self.isViewLoaded) {
        [self updateFirstLoadPlaceholder];
    }
    [self applySearchFilter];
    _lastReloadSignature = signature;
    if (!self.isViewLoaded) {
        return;
    }
    // Reload before ending the spinner: endRefreshing
    // first started the bounce-back that reloadData then
    // fought (same root cause as Browse/Installed).
    if (_batchSelectedPaths.count) {
        NSMutableSet<NSString *> *existing = [NSMutableSet set];
        for (LCUpdaterTweakItem *item in _tweaks) {
            if (item.relativePath.length) {
                [existing addObject:item.relativePath];
            }
        }
        [_batchSelectedPaths intersectSet:existing];
    }
    // A reload while selecting (async check/import
    // finishing, viewWillAppear) drops the table's
    // selection; restore it from the batch set instead of
    // silently losing the user's picks.
    // No-animation publish: reloadData + endRefreshing
    // inside the refresh bounce / keyboard animation
    // transaction animated cell frames and hidden flags,
    // leaving overlapping ghost cells and a flashing
    // Update pill (video 2026-12-27). Clamp the offset
    // after layout so a shrunk content size (keyboard
    // inset + fewer rows) cannot leave the list parked
    // past its end, then snap back on the next scroll.
    [UIView performWithoutAnimation:^{
        [self reloadDataPreservingBatchSelection];
        [self.tableView layoutIfNeeded];
        CGFloat minY = -self.tableView.adjustedContentInset.top;
        CGFloat maxY = MAX(minY,
            self.tableView.contentSize.height +
            self.tableView.adjustedContentInset.bottom -
            CGRectGetHeight(self.tableView.bounds));
        CGPoint offset = self.tableView.contentOffset;
        offset.y = MIN(MAX(offset.y, minY), maxY);
        if (fabs(offset.y - self.tableView.contentOffset.y) > 0.5 &&
            !_refresh.isRefreshing) {
            self.tableView.contentOffset = offset;
        }
    }];
    [_refresh endRefreshing];
    [self refreshSelectActionAvailability];
}
+ (NSArray<NSString *> *)pathsOfTweaks:(NSArray<LCUpdaterTweakItem *> *)tweaks
                               folders:(NSArray<LCUpdaterTweakItem *> *)folders {
    NSMutableArray<NSString *> *paths =
        [NSMutableArray arrayWithCapacity:tweaks.count +
                                          folders.count];
    for (LCUpdaterTweakItem *item in tweaks ?: @[]) {
        [paths addObject:item.relativePath ?: @""];
    }
    for (LCUpdaterTweakItem *item in folders ?: @[]) {
        [paths addObject:item.relativePath ?: @""];
    }
    return paths;
}
/// Publish one scanned state, deferring past scroll /
/// transition: reloadData mid-fling or mid-push fought
/// the animation (Browse/Installed gate). First paint
/// (nothing loaded yet) and off-window publishes apply
/// immediately — the rows must exist when the page lands,
/// and an off-screen reload costs no frame. Retries ride
/// a short timer plus the transition coordinator's
/// completion; the publish token makes apply +
/// completion exactly-once, and a superseded generation
/// drops the state but still runs its completion.
- (void)publishScannedState:(NSDictionary *)state
                  signature:(NSString *)signature
                 generation:(NSUInteger)generation
                 completion:(void (^)(void))completion {
    NSUInteger token = ++_publishToken;
    [self attemptPublishScannedState:state
                           signature:signature
                          generation:generation
                               token:token
                     coordinatorHooked:NO
                          completion:completion];
}
- (void)attemptPublishScannedState:(NSDictionary *)state
                         signature:(NSString *)signature
                        generation:(NSUInteger)generation
                             token:(NSUInteger)token
                   coordinatorHooked:(BOOL)coordinatorHooked
                        completion:(void (^)(void))completion {
    if ([_handledPublishTokens containsIndex:token]) {
        return;
    }
    if (generation != _reloadGeneration) {
        [_handledPublishTokens addIndex:token];
        if (completion) {
            completion();
        }
        return;
    }
    BOOL busy = _hasLoadedOnce && self.isViewLoaded &&
        self.view.window &&
        (self.tableView.isDragging ||
         self.tableView.isDecelerating ||
         self.tableView.isTracking ||
         LCUpdaterHostTransitionCoordinator(self) != nil);
    if (!busy) {
        [_handledPublishTokens addIndex:token];
        [self applyScannedState:state signature:signature];
        if (completion) {
            completion();
        }
        return;
    }
    __weak typeof(self) weakSelf = self;
    id<UIViewControllerTransitionCoordinator> coordinator =
        LCUpdaterHostTransitionCoordinator(self);
    if (coordinator && !coordinatorHooked) {
        [coordinator animateAlongsideTransition:nil
            completion:^(
                __unused id<UIViewControllerTransitionCoordinatorContext> context) {
            [weakSelf attemptPublishScannedState:state
                                       signature:signature
                                      generation:generation
                                           token:token
                                 coordinatorHooked:YES
                                      completion:completion];
        }];
    }
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)(0.2 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
        [weakSelf attemptPublishScannedState:state
                                   signature:signature
                                  generation:generation
                                       token:token
                             coordinatorHooked:coordinatorHooked ||
                                 coordinator != nil
                                  completion:completion];
    });
}
/// Async reload: scan + signature + row models off-main,
/// publish on main. Only the latest generation publishes;
/// a superseded job still runs its completion (the
/// caller's operation finished either way). Requests
/// during a scan/deferred publish coalesce into one
/// trailing rescan: notifyChange + refresh pairs and
/// check/import completions used to each start a full
/// root+folder scan whose result the generation check
/// then discarded. precomputedSignature is
/// reloadIfChanged's just-computed signature: when the
/// rescan finds the same tweak/folder path set, it is
/// still exact, so the O(N) stat pass is skipped instead
/// of running twice in one appearance. A changed path
/// set (or a plain reload coalesced after it) recomputes.
- (void)reloadAsyncWithPrecomputedSignature:(NSString *)precomputed
                                 completion:(void (^)(void))completion {
    if (_reloadInFlight) {
        _reloadPending = YES;
        _pendingReloadPrecomputed = precomputed;
        if (completion) {
            [_pendingReloadCompletions addObject:[completion copy]];
        }
        return;
    }
    _reloadInFlight = YES;
    NSUInteger generation = ++_reloadGeneration;
    NSString *folder = _folder;
    NSArray<NSString *> *pathsBefore =
        [LCUpdaterTweaksViewController pathsOfTweaks:_tweaks
                                            folders:_folders];
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            if (completion) {
                dispatch_async(dispatch_get_main_queue(), completion);
            }
            return;
        }
        NSDictionary *state =
            [controller scanTweaksForFolder:folder];
        NSArray<NSString *> *pathsAfter =
            [LCUpdaterTweaksViewController
                pathsOfTweaks:state[@"tweaks"]
                      folders:state[@"folders"]];
        NSString *signature =
            precomputed &&
                    [pathsBefore isEqualToArray:pathsAfter]
                ? precomputed
                : [controller
                      reloadSignatureForTweaks:state[@"tweaks"]
                                       folders:state[@"folders"]];
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweaksViewController *host = weakSelf;
            if (!host) {
                if (completion) {
                    completion();
                }
                return;
            }
            [host publishScannedState:state
                            signature:signature
                           generation:generation
                           completion:^{
                LCUpdaterTweaksViewController *page = weakSelf;
                if (page) {
                    page->_reloadInFlight = NO;
                    if (page->_reloadPending) {
                        page->_reloadPending = NO;
                        NSString *pendingPrecomputed =
                            page->_pendingReloadPrecomputed;
                        page->_pendingReloadPrecomputed = nil;
                        NSArray<void (^)(void)> *pending =
                            [page->_pendingReloadCompletions copy];
                        [page->_pendingReloadCompletions
                            removeAllObjects];
                        [page reloadAsyncWithPrecomputedSignature:
                                  pendingPrecomputed
                            completion:^{
                            for (void (^pendingCompletion)(void)
                                     in pending) {
                                pendingCompletion();
                            }
                        }];
                    }
                }
                if (completion) {
                    completion();
                }
            }];
        });
    });
}
- (void)reloadAsyncWithCompletion:(void (^)(void))completion {
    [self reloadAsyncWithPrecomputedSignature:nil
                                   completion:completion];
}
- (void)applySearchFilter {
    NSString *query = [_searchQuery stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if (!query.length) {
        _visibleTweaks = _tweaks ?: @[];
        _visibleFolders = _folders ?: @[];
        return;
    }
    _visibleTweaks = [_tweaks filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(LCUpdaterTweakItem *item,
                                              NSDictionary * __unused bindings) {
            return [item.displayName.lowercaseString containsString:query] ||
                [item.relativePath.lowercaseString containsString:query];
        }]];
    _visibleFolders = [_folders filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(LCUpdaterTweakItem *item,
                                              NSDictionary * __unused bindings) {
            return [item.displayName.lowercaseString containsString:query] ||
                [item.relativePath.lowercaseString containsString:query];
        }]];
}
- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    _searchQuery = searchText;
    // Debounce: filter + reloadData per keystroke churned
    // the list mid-typing. Clearing applies immediately.
    NSUInteger generation = ++_searchGeneration;
    if (!searchText.length) {
        [self applySearchFilter];
        [self reloadDataPreservingBatchSelection];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)(0.18 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller ||
            controller->_searchGeneration != generation) {
            return;
        }
        [controller applySearchFilter];
        [controller reloadDataPreservingBatchSelection];
    });
}
- (void)handleBlankTap:(UITapGestureRecognizer *)tap {
    if (!_searchBar.isFirstResponder) {
        return;
    }
    CGPoint point = [tap locationInView:self.tableView];
    NSIndexPath *indexPath =
        [self.tableView indexPathForRowAtPoint:point];
    // The empty-state row ("No Results") is a row, so it
    // used to count as on-row and never resigned; it has
    // no navigation of its own, treat it as blank area.
    if (!indexPath ||
        [[self.tableView cellForRowAtIndexPath:indexPath]
            isKindOfClass:[LCUpdaterEmptyCell class]]) {
        [_searchBar resignFirstResponder];
    }
}
- (void)searchBarTextDidBeginEditing:(UISearchBar *)searchBar {
    [searchBar setShowsCancelButton:YES animated:YES];
}
- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar {
    [searchBar setShowsCancelButton:NO animated:YES];
}
- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    _searchGeneration++;
    searchBar.text = nil;
    _searchQuery = nil;
    [self applySearchFilter];
    [self reloadDataPreservingBatchSelection];
    [searchBar resignFirstResponder];
}
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    // Flush any pending debounced filter now.
    _searchGeneration++;
    _searchQuery = searchBar.text;
    [self applySearchFilter];
    [self reloadDataPreservingBatchSelection];
    [searchBar resignFirstResponder];
}
/// Select is meaningless with nothing selectable (empty folder, or
/// only the built-in TweakLoader): disable the menu entry instead
/// of entering an empty selection mode.
- (BOOL)hasSelectableTweaks {
    for (LCUpdaterTweakItem *item in _tweaks) {
        if (!item.isTweakLoader && !item.isSelfPlugin) {
            return YES;
        }
    }
    return NO;
}
- (void)refreshSelectActionAvailability {
    _selectAction.attributes = [self hasSelectableTweaks]
        ? 0 : UIMenuElementAttributesDisabled;
}
/// Recommended section: root page only, hidden while
/// searching so results stay installed-only.
- (BOOL)showsRecommendedSection {
    NSString *query = [_searchQuery stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return _hasLoadedOnce && ![self isFolderPage] && !query.length;
}
- (BOOL)isSearching {
    return [_searchQuery stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
}
/// Same-name copies on the root page (Conflicts section).
- (NSArray<LCUpdaterTweakItem *> *)conflictItems {
    if ([self isFolderPage]) { return @[]; }
    NSMutableArray<LCUpdaterTweakItem *> *items =
        [NSMutableArray array];
    for (LCUpdaterTweakItem *item in _visibleTweaks) {
        if ([_sameNameCounts[item.displayName.lowercaseString]
                unsignedIntegerValue] > 1) {
            [items addObject:item];
        }
    }
    return items;
}
- (BOOL)hasConflicts {
    return [self conflictItems].count > 0;
}
/// Batch3 section kinds. Root order (prototype):
/// Folders, Root Tweaks, Conflicts, Recommended,
/// Back Up All. Folder page: Enabled, Disabled, Folder.
/// Every indexPath consumer goes through kind/item
/// helpers; no section==0 assumptions remain.
typedef NS_ENUM(NSInteger, LCTweakSectionKind) {
    LCTweakSectionFolders = 0,
    LCTweakSectionRoot,
    LCTweakSectionConflicts,
    LCTweakSectionRecommended,
    LCTweakSectionBackupAll,
    LCTweakSectionEnabled,
    LCTweakSectionDisabled,
    LCTweakSectionFolderActions,
};
- (BOOL)showsGlobalFolderRow {
    if ([self isFolderPage]) { return NO; }
    if (![self isSearching]) { return YES; }
    return [LCLocalized(@"Global").lowercaseString
        containsString:_searchQuery.lowercaseString] ||
        [@"global" containsString:_searchQuery.lowercaseString];
}
- (NSArray<NSNumber *> *)sectionKinds {
    NSMutableArray<NSNumber *> *kinds = [NSMutableArray array];
    if ([self isFolderPage]) {
        // No empty Enabled header when every visible tweak
        // is disabled (or search matched only disabled);
        // keep it for the empty-state row.
        if ([self enabledItems].count > 0 ||
            _visibleTweaks.count == 0) {
            [kinds addObject:@(LCTweakSectionEnabled)];
        }
        if ([self disabledItems].count > 0) {
            [kinds addObject:@(LCTweakSectionDisabled)];
        }
        [kinds addObject:@(LCTweakSectionFolderActions)];
        return kinds;
    }
    if ([self showsGlobalFolderRow] || _visibleFolders.count > 0) {
        [kinds addObject:@(LCTweakSectionFolders)];
    }
    [kinds addObject:@(LCTweakSectionRoot)];
    if ([self hasConflicts]) {
        [kinds addObject:@(LCTweakSectionConflicts)];
    }
    if ([self showsRecommendedSection]) {
        [kinds addObject:@(LCTweakSectionRecommended)];
    }
    if (_hasLoadedOnce && ![self isSearching]) {
        [kinds addObject:@(LCTweakSectionBackupAll)];
    }
    return kinds;
}
- (LCTweakSectionKind)kindForSection:(NSInteger)section {
    NSArray<NSNumber *> *kinds = [self sectionKinds];
    if (section < 0 || section >= (NSInteger)kinds.count) {
        return LCTweakSectionRoot;
    }
    return (LCTweakSectionKind)kinds[(NSUInteger)section].integerValue;
}
- (BOOL)isFolderSection:(NSInteger)section {
    return [self kindForSection:section] == LCTweakSectionFolders;
}
- (BOOL)isConflictSection:(NSInteger)section {
    return [self kindForSection:section] == LCTweakSectionConflicts;
}
- (BOOL)isRecommendedSection:(NSInteger)section {
    return [self kindForSection:section] == LCTweakSectionRecommended;
}
- (NSArray<LCUpdaterTweakItem *> *)enabledItems {
    NSMutableArray<LCUpdaterTweakItem *> *items = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in _visibleTweaks) {
        if (item.isEnabled) { [items addObject:item]; }
    }
    return items;
}
- (NSArray<LCUpdaterTweakItem *> *)disabledItems {
    NSMutableArray<LCUpdaterTweakItem *> *items = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in _visibleTweaks) {
        if (!item.isEnabled) { [items addObject:item]; }
    }
    return items;
}
/// Tweak item behind a row, nil for folder/action/
/// recommended/backup/empty rows. Conflicts summary row
/// resolves to the first conflict item (tap opens it).
- (LCUpdaterTweakItem *)tweakItemAtIndexPath:(NSIndexPath *)indexPath {
    NSArray<LCUpdaterTweakItem *> *items = nil;
    switch ([self kindForSection:indexPath.section]) {
        case LCTweakSectionRoot: items = _visibleTweaks; break;
        case LCTweakSectionEnabled: items = [self enabledItems]; break;
        case LCTweakSectionDisabled: items = [self disabledItems]; break;
        case LCTweakSectionConflicts: items = [self conflictItems]; break;
        default: return nil;
    }
    if (indexPath.row < 0 ||
        indexPath.row >= (NSInteger)items.count) {
        return nil;
    }
    return items[(NSUInteger)indexPath.row];
}
- (void)updatePageHeaderCounts {
    if (!_pageHeader) { return; }
    if ([self isFolderPage]) {
        NSUInteger enabled = 0;
        for (LCUpdaterTweakItem *item in _tweaks) {
            if (item.isEnabled) { enabled++; }
        }
        NSString *meta = _isGlobalFolderPage
            ? LCLocalizedFormat(
                @"%lu tweaks · %lu enabled · applies to all apps",
                (unsigned long)_tweaks.count,
                (unsigned long)enabled)
            : LCLocalizedFormat(@"%lu tweaks · %lu enabled",
                (unsigned long)_tweaks.count,
                (unsigned long)enabled);
        LCUpdaterUpdatePageHeader(_pageHeader,
            [@"‹ " stringByAppendingString:LCLocalized(@"Tweaks")],
            self.title, meta);
        if (self.tableView.tableHeaderView == _pageHeader) {
            LCSizeTableHeader(self.tableView, _pageHeader);
        }
        return;
    }
    LCUpdaterUpdatePageHeader(_pageHeader,
        LCLocalizedFormat(@"%lu tweaks · %lu folders",
            (unsigned long)_totalTweakCount,
            (unsigned long)_folders.count + 1),
        LCLocalized(@"Tweaks"),
        LCLocalized(@"Global · UIAddOns · app folders"));
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)[self sectionKinds].count;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch ([self kindForSection:section]) {
        case LCTweakSectionFolders:
            return (NSInteger)_visibleFolders.count +
                ([self showsGlobalFolderRow] ? 1 : 0);
        case LCTweakSectionConflicts:
            return 1; // summary row (prototype)
        case LCTweakSectionRecommended:
            return (NSInteger)(_recommendedEntries ?:
                LCUpdaterRecommendedTweaks()).count + 1;
        case LCTweakSectionBackupAll:
        case LCTweakSectionFolderActions:
            return [self kindForSection:section] ==
                LCTweakSectionFolderActions ? 2 : 1;
        case LCTweakSectionEnabled:
            if (_visibleTweaks.count == 0) {
                return _hasLoadedOnce ? 1 : 0;
            }
            return (NSInteger)[self enabledItems].count;
        case LCTweakSectionDisabled:
            return (NSInteger)[self disabledItems].count;
        case LCTweakSectionRoot:
        default:
            if (_visibleTweaks.count == 0) {
                return _hasLoadedOnce ? 1 : 0;
            }
            return (NSInteger)_visibleTweaks.count;
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch ([self kindForSection:section]) {
        case LCTweakSectionFolders: return LCLocalized(@"Folders");
        case LCTweakSectionRoot: return LCLocalized(@"Root Tweaks");
        case LCTweakSectionConflicts: return LCLocalized(@"Conflicts");
        case LCTweakSectionRecommended: return LCLocalized(@"Recommended");
        case LCTweakSectionEnabled: return LCLocalized(@"Enabled");
        case LCTweakSectionDisabled: return LCLocalized(@"Disabled");
        case LCTweakSectionFolderActions: return LCLocalized(@"Folder");
        case LCTweakSectionBackupAll: return nil;
    }
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    // Native root search header: give the first section title
    // its own band so it cannot overlap the search row.
    if (_searchBar && section == 0) { return 40; }
    // Untitled (folder view): no default header padding.
    if (![self tableView:tableView
            titleForHeaderInSection:section].length) {
        return 8;
    }
    return 40;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    NSString *title = [self tableView:tableView
            titleForHeaderInSection:section];
    if (!title.length) { return nil; }
    LCTweakSectionKind kind = [self kindForSection:section];
    NSString *trailing = nil;
    SEL action = NULL;
    switch (kind) {
        case LCTweakSectionFolders:
            trailing = LCLocalized(@"New Folder");
            action = @selector(createFolderTapped);
            break;
        case LCTweakSectionRoot:
        case LCTweakSectionEnabled:
            if ([self hasSelectableTweaks] && !self.isEditing) {
                trailing = LCLocalized(@"Select");
                action = @selector(beginBatchSelect);
            }
            break;
        case LCTweakSectionConflicts:
            trailing = [NSString stringWithFormat:@"%lu",
                (unsigned long)[self conflictItems].count];
            break;
        case LCTweakSectionRecommended:
            trailing = [NSString stringWithFormat:@"%lu",
                (unsigned long)(_recommendedEntries ?:
                    LCUpdaterRecommendedTweaks()).count];
            break;
        case LCTweakSectionDisabled:
            // All-disabled folder: Enabled section is hidden,
            // so Select lives here or batch mode is unreachable
            // from the header.
            if ([self enabledItems].count == 0 &&
                [self hasSelectableTweaks] && !self.isEditing) {
                trailing = LCLocalized(@"Select");
                action = @selector(beginBatchSelect);
            } else {
                trailing = [NSString stringWithFormat:@"%lu",
                    (unsigned long)[self disabledItems].count];
            }
            break;
        default: break;
    }
    if (!trailing.length) {
        return LCUpdaterSectionHeaderView(title);
    }
    if (!action) {
        return LCUpdaterSectionHeaderViewWithTrailing(title, trailing);
    }
    // Tappable trailing (New Folder / Select): same
    // geometry as the shared header, accent text button
    // on the right margin line.
    UIView *header = [[UIView alloc] init];
    header.backgroundColor = [UIColor clearColor];
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = title;
    label.font = [UIFont systemFontOfSize:16
                                   weight:UIFontWeightBold];
    label.textColor = LCUpdaterInkColor();
    label.accessibilityTraits = UIAccessibilityTraitHeader;
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button setTitle:trailing forState:UIControlStateNormal];
    [button setTitleColor:LCUpdaterAccentColor()
                 forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:12
                                               weight:UIFontWeightSemibold];
    [button addTarget:self action:action
        forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:label];
    [header addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor constant:16],
        [label.topAnchor
            constraintEqualToAnchor:header.topAnchor constant:16],
        [label.bottomAnchor
            constraintEqualToAnchor:header.bottomAnchor constant:-4],
        [button.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor constant:-16],
        [button.firstBaselineAnchor
            constraintEqualToAnchor:label.firstBaselineAnchor],
        [label.trailingAnchor
            constraintLessThanOrEqualToAnchor:button.leadingAnchor
                                     constant:-8],
    ]];
    return header;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 2;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
/// Single-line row meta, truncating tail. Order is the
/// truncation priority: warnings and state the user must not
/// miss first, then the core "v1.0.49 · 1.2 MB · Dec 19"
/// facts, then secondary status that may truncate away (the
/// manage page carries the full facts). Missing parts are
/// omitted, never placeholdered: an unknown version shows
/// nothing here instead of "Unknown Version".
- (NSString *)detailTextForItem:(LCUpdaterTweakItem *)item
                         source:(LCUpdaterTweakSource *)source {
    return [self detailTextForItem:item
                            source:source
                   sameNameCounts:_sameNameCounts
                     updateResults:_updateResults];
}
- (NSString *)detailTextForItem:(LCUpdaterTweakItem *)item
                         source:(LCUpdaterTweakSource *)source
                sameNameCounts:(NSDictionary<NSString *, NSNumber *> *)sameNameCounts
                  updateResults:(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)updateResults {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSString *sameNameKey = item.displayName.lowercaseString;
    NSUInteger sameName = sameNameKey.length
        ? [sameNameCounts[sameNameKey] unsignedIntegerValue]
        : 0;
    if (sameName > 1) [parts addObject:LCLocalized(@"⚠ Same-name conflict")];
    BOOL deadSource = source && (([source.kind isEqualToString:@"github"] && !source.repo.length) ||
                                 (![source.kind isEqualToString:@"github"] && !source.urlString.length));
    if (deadSource ||
        [[LCUpdaterTweakManager sharedManager]
            sourceErrorForRelativePath:item.relativePath]) {
        [parts addObject:LCLocalized(@"⚠ Update source unavailable")];
    }
    if (!item.isEnabled) {
        [parts addObject:LCLocalized(@"Disabled")];
    }
    // #34: the plugin's own row always reads the live self-update
    // offer, never a cached tweak result — a channel switch or a
    // failed refresh invalidates the offer, and a stale cached
    // result would keep offering (and installing) it.
    LCUpdaterTweakUpdateInfo *info = item.isSelfPlugin
        ? [[LCUpdaterTweakManager sharedManager] selfPluginUpdateInfo]
        : updateResults[item.relativePath];
    if (info && info.available) {
        if (info.version.length) {
            [parts addObject:LCLocalizedFormat(@"Update available: %@", info.version)];
        } else {
            [parts addObject:LCLocalized(@"Update available")];
        }
    }
    // Core facts: version (bound source first, then the file
    // name's suffix), size, short date.
    if (!item.isFramework && !item.isTweakLoader) {
        NSString *fileVersion = nil;
        LCUpdaterTweakDisplayParts(item.displayName, nil, &fileVersion);
        NSString *version = LCUpdaterTweakVersionLabel(
            source.installedVersion.length ? source.installedVersion
            : (info && !info.available && info.version.length)
                ? info.version
                : fileVersion);
        if (version.length) {
            [parts addObject:version];
        }
    }
    NSString *size = LCFormatSize(item.size);
    if (size.length) {
        [parts addObject:size];
    }
    NSString *date = LCUpdaterTweakShortDate(item.modificationDate);
    if (date.length) {
        [parts addObject:date];
    }
    // Secondary status, preserved from the old two-line meta.
    if (item.isFramework) {
        [parts addObject:LCLocalized(@"Framework")];
    }
    if (item.isTweakLoader) {
        [parts addObject:LCLocalized(@"Built into LiveContainer")];
    }
    if (item.isSelfPlugin) {
        [parts addObject:LCLocalized(@"Official Source")];
    }
    if (!(info && info.available)) {
        if (item.isSelfPlugin && info) {
            [parts addObject:LCLocalized(@"Up to Date")];
        } else if (!item.isFramework && !item.isTweakLoader && !source) {
            [parts addObject:LCLocalized(@"No update source")];
        }
    }
    return [parts componentsJoinedByString:@" · "];
}
/// One recommended-section row: a curated repo (Install /
/// Installed pill), then the merged Search / Import from
/// GitHub entry. Same cell class and tile style
/// as tweak rows; every visual state is set explicitly so a
/// reused cell cannot leak the previous row's.
- (UITableViewCell *)recommendedCellForIndexPath:(NSIndexPath *)indexPath
                                       tableView:(UITableView *)tableView {
    NSInteger row = indexPath.row;
    LCUpdaterTweakCell *cell = [tableView dequeueReusableCellWithIdentifier:@"recommended" forIndexPath:indexPath];
    cell.backgroundColor = LCUpdaterPaperColor();
    NSArray<NSDictionary<NSString *, NSString *> *> *entries =
        _recommendedEntries ?: LCUpdaterRecommendedTweaks();
    cell.enableSwitch.hidden = YES;
    cell.switchHandler = nil;
    LCUpdaterSetLabelColor(cell.detailLabel,
                           LCUpdaterSecondaryTextColor());
    __weak typeof(self) weakSelf = self;
    if (row < (NSInteger)entries.count) {
        NSDictionary<NSString *, NSString *> *entry =
            entries[(NSUInteger)row];
        NSString *repo = entry[@"repo"];
        NSString *name = [repo lastPathComponent];
        BOOL installed = [_installedRecommendedRepos
            containsObject:repo.lowercaseString];
        BOOL claimed = !installed &&
            [_claimedRecommendedRepos
                containsObject:repo.lowercaseString];
        [cell setBadgeText:nil];
        [cell applyIconTileSymbol:@"puzzlepiece.fill"
                            color:LCUpdaterTweakTileColor(name)
                           dimmed:NO];
        LCUpdaterSetLabelText(cell.titleLabel, name);
        LCUpdaterSetLabelColor(cell.titleLabel, LCUpdaterInkColor());
        LCUpdaterSetLabelText(cell.detailLabel,
                              LCLocalized(entry[@"description"]));
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.accessibilityLabel = repo;
        cell.accessibilityValue = cell.detailLabel.text;
        cell.actionButton.accessibilityLabel =
            [NSString stringWithFormat:@"%@, %@",
                LCLocalized((installed || claimed)
                                ? @"Installed" : @"Install"),
                repo];
        cell.actionButton.accessibilityHint = repo;
        cell.actionButton.hidden = NO;
        // Batch selection owns the page, as on tweak rows.
        // Bound Installed is locked; claimed (same-named,
        // unbound) also reads Installed but stays tappable
        // as the bind/replace entry.
        cell.actionButton.enabled = !installed && !tableView.isEditing;
        [cell applyPillTitle:
                  LCLocalized((installed || claimed)
                                  ? @"Installed" : @"Install")
                       style:installed ? LCPillStyleNeutral
                                       : LCPillStyleSecondary];
        if (installed) {
            // Neutral pill at full strength still reads as a
            // button; gray the title to match its disabled
            // state (restyled on every configure, so reuse
            // cannot keep the gray).
            [cell.actionButton setTitleColor:LCUpdaterSecondaryTextColor()
                                    forState:UIControlStateNormal];
            [cell.actionButton setTitleColor:LCUpdaterSecondaryTextColor()
                                    forState:UIControlStateHighlighted];
            cell.actionHandler = nil;
        } else {
            cell.actionHandler = ^{
                [weakSelf confirmInstallRecommendedRepo:repo name:name];
            };
        }
        return cell;
    }
    [cell setBadgeText:nil];
    [cell applyIconTileSymbol:@"magnifyingglass"
                        color:LCUpdaterAccentColor()
                       dimmed:NO];
    LCUpdaterSetLabelText(cell.titleLabel,
        LCLocalized(@"Search / Import from GitHub"));
    LCUpdaterSetLabelColor(cell.titleLabel, LCUpdaterInkColor());
    LCUpdaterSetLabelText(cell.detailLabel,
        LCLocalized(@"Search by keyword, or import owner/repo directly"));
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.accessibilityLabel = cell.titleLabel.text;
    cell.accessibilityValue = cell.detailLabel.text;
    cell.actionButton.accessibilityHint = nil;
    cell.actionButton.hidden = YES;
    cell.actionButton.enabled = NO;
    cell.actionHandler = nil;
    return cell;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if ([self isRecommendedSection:indexPath.section]) {
        return [self recommendedCellForIndexPath:indexPath
                                       tableView:tableView];
    }
    LCTweakSectionKind kind = [self kindForSection:indexPath.section];
    if (kind == LCTweakSectionFolders ||
        kind == LCTweakSectionConflicts ||
        kind == LCTweakSectionBackupAll ||
        kind == LCTweakSectionFolderActions) {
        LCUpdaterTweakCell *cell = [tableView dequeueReusableCellWithIdentifier:@"folder" forIndexPath:indexPath];
        cell.backgroundColor = LCUpdaterPaperColor();
        cell.alpha = 1.0;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.enableSwitch.hidden = YES;
        cell.actionButton.hidden = YES;
        cell.actionButton.enabled = NO;
        cell.actionHandler = nil;
        cell.switchHandler = nil;
        [cell setBadgeText:nil];
        CGFloat tileSize = [self isFolderPage]
            ? kLCDensitySmallIcon : kLCDensityLargeIcon;
        if (kind == LCTweakSectionFolders) {
            BOOL globalRow = [self showsGlobalFolderRow] &&
                indexPath.row == 0;
            LCUpdaterTweakItem *folder = globalRow ? nil :
                _visibleFolders[(NSUInteger)(indexPath.row -
                    ([self showsGlobalFolderRow] ? 1 : 0))];
            [cell applyIconTileSymbol:@"folder.fill"
                                color:LCUpdaterAccentFillColor()
                           glyphColor:LCUpdaterAccentColor()
                               dimmed:NO size:tileSize];
            if (globalRow) {
                NSUInteger enabled = 0;
                for (LCUpdaterTweakItem *item in _tweaks) {
                    if (item.isEnabled) { enabled++; }
                }
                LCUpdaterSetLabelText(cell.titleLabel,
                    LCLocalized(@"Global"));
                LCUpdaterSetLabelText(cell.detailLabel,
                    LCLocalizedFormat(@"%lu tweaks · %lu enabled",
                        (unsigned long)_tweaks.count,
                        (unsigned long)enabled));
            } else {
                LCUpdaterSetLabelText(cell.titleLabel,
                    folder.displayName);
                BOOL hasUpdate = [_folderUpdatePaths
                    containsObject:folder.relativePath];
                BOOL hasSelf = [_folderSelfPaths
                    containsObject:folder.relativePath];
                if (hasSelf) {
                    [cell setBadgeText:LCLocalized(@"Self") success:YES];
                } else if (hasUpdate) {
                    [cell setBadgeText:LCLocalized(@"Update")];
                }
                NSString *detail = hasSelf
                    ? LCLocalizedFormat(
                        @"%lu tweaks · LCAppUpdater self",
                        (unsigned long)[_folderCounts[folder.relativePath]
                            unsignedIntegerValue])
                    : hasUpdate
                    ? LCLocalizedFormat(
                        @"%lu tweaks · update available",
                        (unsigned long)[_folderCounts[folder.relativePath]
                            unsignedIntegerValue])
                    : LCLocalizedFormat(@"%lu tweaks · %lu enabled",
                        (unsigned long)[_folderCounts[folder.relativePath]
                            unsignedIntegerValue],
                        (unsigned long)[_folderEnabledCounts[folder.relativePath]
                            unsignedIntegerValue]);
                LCUpdaterSetLabelText(cell.detailLabel, detail);
            }
        } else if (kind == LCTweakSectionConflicts) {
            [cell applyIconTileSymbol:@"exclamationmark"
                                color:LCUpdaterTileOrangeColor()
                           glyphColor:[UIColor whiteColor]
                               dimmed:NO size:tileSize];
            LCUpdaterSetLabelText(cell.titleLabel,
                LCLocalized(@"Same-name tweaks"));
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            for (LCUpdaterTweakItem *item in [self conflictItems]) {
                NSString *name = nil;
                LCUpdaterTweakDisplayParts(item.displayName, &name, nil);
                NSString *entry = [NSString stringWithFormat:@"%@ (%@)",
                    name ?: item.displayName,
                    item.relativePath.stringByDeletingLastPathComponent
                        .length ? item.relativePath
                            .stringByDeletingLastPathComponent
                        : LCLocalized(@"Global")];
                if (![names containsObject:entry]) {
                    [names addObject:entry];
                }
            }
            LCUpdaterSetLabelText(cell.detailLabel,
                [names componentsJoinedByString:@" · "]);
        } else if (kind == LCTweakSectionBackupAll) {
            [cell applyIconTileSymbol:@"arrow.up"
                                color:LCUpdaterTileBlueColor()
                           glyphColor:[UIColor whiteColor]
                               dimmed:NO size:tileSize];
            LCUpdaterSetLabelText(cell.titleLabel,
                LCLocalized(@"Back Up All Tweaks"));
            LCUpdaterSetLabelText(cell.detailLabel,
                LCLocalized(@"Back up .dylib bundle · all folders"));
            cell.accessoryType = UITableViewCellAccessoryNone;
        } else { // FolderActions
            BOOL moveRow = indexPath.row == 0;
            [cell applyIconTileSymbol:moveRow ? @"folder.fill" : @"arrow.up"
                                color:moveRow
                                    ? LCUpdaterAccentFillColor()
                                    : LCUpdaterTileBlueColor()
                           glyphColor:moveRow
                                    ? LCUpdaterAccentColor()
                                    : [UIColor whiteColor]
                               dimmed:NO size:tileSize];
            LCUpdaterSetLabelText(cell.titleLabel,
                LCLocalized(moveRow ? @"Move Tweaks"
                                    : @"Back Up Folder"));
            LCUpdaterSetLabelText(cell.detailLabel,
                LCLocalized(moveRow ? @"To another folder"
                                    : @"Back up .dylib bundle"));
        }
        LCUpdaterSetLabelColor(cell.titleLabel, LCUpdaterInkColor());
        LCUpdaterSetLabelColor(cell.detailLabel,
                               LCUpdaterSecondaryTextColor());
        cell.accessibilityLabel = cell.titleLabel.text;
        cell.accessibilityValue = cell.detailLabel.text;
        return cell;
    }
    if (_visibleTweaks.count == 0) {
        LCUpdaterEmptyCell *cell = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        cell.backgroundColor = LCUpdaterPaperColor();
        if ([cell.contentView viewWithTag:0x4C43]) {
            LCUpdaterHideCellIconTile(cell);
        }
        cell.alpha = 1.0;
        cell.iconView.image = [UIImage systemImageNamed:@"puzzlepiece"];
        BOOL searching = _searchQuery.length > 0;
        cell.titleLabel.text = LCLocalized(searching ? @"No Results" : @"No Tweaks Yet");
        cell.detailLabel.hidden = searching;
        cell.detailLabel.text = searching ? nil : LCLocalized(@"Tap + at the top right to import a .dylib, .deb or .framework from files, a URL, or a GitHub repo.");
        cell.actionButton.hidden = YES;
        cell.accessibilityLabel = cell.titleLabel.text;
        cell.accessibilityValue = cell.detailLabel.text;
        return cell;
    }
    LCUpdaterTweakCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak" forIndexPath:indexPath];
    cell.backgroundColor = LCUpdaterPaperColor();
    LCUpdaterTweakItem *item =
        [self tweakItemAtIndexPath:indexPath];
    // Precomputed row model (reload); fallback computes the
    // same fields inline if a row somehow has no model.
    LCUpdaterTweakRowModel *model = _rowModels[item.relativePath];
    NSString *cleanedName = model.cleanedName;
    if (!cleanedName) {
        LCUpdaterTweakDisplayParts(item.displayName, &cleanedName, nil);
    }
    BOOL dimmed = !item.isEnabled;
    [cell setBadgeText:nil];
    [cell applyIconTileSymbol:@"puzzlepiece.fill"
                        color:model.tileColor
                             ?: LCUpdaterTweakTileColor(cleanedName)
                   glyphColor:[UIColor whiteColor]
                       dimmed:dimmed
                         size:[self isFolderPage]
                             ? kLCDensitySmallIcon
                             : kLCDensityLargeIcon];
    // Switch full-large 52x32 system size everywhere.
    cell.enableSwitch.transform = CGAffineTransformIdentity;
    LCUpdaterSetLabelText(cell.titleLabel, cleanedName);
    LCUpdaterSetLabelColor(cell.titleLabel,
        dimmed ? LCUpdaterSecondaryTextColor() : LCUpdaterInkColor());
    NSString *detailText = model.detailText ?: [self detailTextForItem:item
        source:[[LCUpdaterTweakManager sharedManager]
            sourceForRelativePath:item.relativePath]];
    LCUpdaterSetLabelText(cell.detailLabel, detailText);
    LCUpdaterSetLabelColor(cell.detailLabel,
        (model ? model.detailWarning
               : [detailText containsString:@"⚠"])
            ? LCUpdaterDangerColor() : LCUpdaterSecondaryTextColor());
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessibilityLabel = item.fileName;
    cell.accessibilityValue = detailText;
    cell.enableSwitch.hidden = item.isTweakLoader;
    if (cell.enableSwitch.on != item.isEnabled) {
        cell.enableSwitch.on = item.isEnabled;
    }
    cell.enableSwitch.accessibilityLabel = LCLocalizedFormat(
        @"Enable %@", cleanedName.length ? cleanedName : (item.fileName ?: @""));
    // Batch selection owns the row: the switch / update button must
    // not fire underneath a selection tap.
    // Root self copy cannot be toggled; the UIAddOns
    // copy can, with a confirmation on disable.
    cell.enableSwitch.enabled =
        !tableView.isEditing &&
        (!item.isSelfPlugin ||
         LCUpdaterItemIsUIAddOnsSelf(item)) &&
        ![_toggleInFlightPaths containsObject:
              item.relativePath ?: @""];
    LCUpdaterTweakUpdateInfo *info = model ? model.info
        : (item.isSelfPlugin
            ? [[LCUpdaterTweakManager sharedManager] selfPluginUpdateInfo]
            : _updateResults[item.relativePath]);
    cell.actionButton.hidden = !(info && info.available);
    cell.actionButton.enabled = !tableView.isEditing;
    cell.actionButton.accessibilityLabel =
        [NSString stringWithFormat:@"%@, %@",
            LCLocalized(@"Update"), item.fileName];
    cell.actionButton.accessibilityHint = LCLocalized(@"Tap to download first, then confirm before updating this tweak");
    [cell applyPillTitle:LCLocalized(@"Update") style:LCPillStylePrimary];
    __weak typeof(self) weakSelf = self;
    cell.actionHandler = ^{
        [weakSelf confirmUpdateForItem:item info:info];
    };
    cell.switchHandler = ^(BOOL enabled) {
        [weakSelf toggleItem:item enabled:enabled];
    };
    return cell;
}
- (NSIndexPath *)tableView:(UITableView *)tableView willSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    // Batch selection only applies to real tweaks: folders and the
    // built-in TweakLoader cannot be enabled/disabled.
    if (tableView.isEditing) {
        LCUpdaterTweakItem *item =
            [self tweakItemAtIndexPath:indexPath];
        LCTweakSectionKind kind =
            [self kindForSection:indexPath.section];
        if (!item || kind == LCTweakSectionConflicts ||
            item.isTweakLoader || item.isSelfPlugin) {
            return nil;
        }
    }
    return indexPath;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if (tableView.isEditing) {
        LCUpdaterTweakItem *item =
            [self tweakItemAtIndexPath:indexPath];
        if (item) {
            if (!_batchSelectedPaths) {
                _batchSelectedPaths = [NSMutableSet set];
            }
            [_batchSelectedPaths addObject:
                item.relativePath ?: @""];
        }
        [self updateBatchControls];
        return;
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self isRecommendedSection:indexPath.section]) {
        // Curated rows act only through their Install pill;
        // the merged entry row acts on tap, like the + menu.
        NSInteger entries = (NSInteger)(_recommendedEntries ?: LCUpdaterRecommendedTweaks()).count;
        if (indexPath.row < entries) {
            NSDictionary<NSString *, NSString *> *entry =
                (_recommendedEntries ?: LCUpdaterRecommendedTweaks())[(NSUInteger)indexPath.row];
            NSString *repo = entry[@"repo"];
            NSString *name = [repo lastPathComponent];
            BOOL installed = [_installedRecommendedRepos
                containsObject:repo.lowercaseString];
            BOOL claimed = !installed &&
                [_claimedRecommendedRepos
                    containsObject:repo.lowercaseString];
            __weak typeof(self) weakSelf = self;
            LCUpdaterRecommendedDetailViewController *page =
                [[LCUpdaterRecommendedDetailViewController alloc]
                    initWithRepo:repo
                     description:LCLocalized(entry[@"description"])
                       installed:installed
              installedUnbound:claimed
                       onInstall:^(UIViewController *presenter) {
                LCUpdaterTweaksViewController *host = weakSelf;
                if (!host) { return; }
                // Confirm + the whole import chain present
                // from the host; while the detail page covers
                // it those presentations drop as covered-host
                // (Install did nothing). Pop back first and
                // confirm once the host is visible again.
                UINavigationController *nav =
                    presenter.navigationController;
                if (!nav || nav.topViewController == host) {
                    [host confirmInstallRecommendedRepo:repo
                                                   name:name];
                    return;
                }
                [nav popToViewController:host animated:YES];
                id<UIViewControllerTransitionCoordinator>
                    coordinator = nav.transitionCoordinator;
                if (coordinator) {
                    [coordinator animateAlongsideTransition:nil
                        completion:^(
                            id<UIViewControllerTransitionCoordinatorContext> context) {
                        if (!context.isCancelled) {
                            [weakSelf
                                confirmInstallRecommendedRepo:repo
                                                         name:name];
                        }
                    }];
                } else {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [weakSelf confirmInstallRecommendedRepo:repo
                                                            name:name];
                    });
                }
            }];
            [self.navigationController pushViewController:page
                                                 animated:YES];
        } else if (indexPath.row == entries) {
            [self importFromGitHubTapped];
        }
        return;
    }
    LCTweakSectionKind kind = [self kindForSection:indexPath.section];
    if (kind == LCTweakSectionFolders) {
        BOOL globalRow = [self showsGlobalFolderRow] &&
            indexPath.row == 0;
        LCUpdaterTweaksViewController *page = globalRow
            ? [[LCUpdaterTweaksViewController alloc]
                  initGlobalFolderPage]
            : [[LCUpdaterTweaksViewController alloc]
                  initWithFolder:_visibleFolders[(NSUInteger)(
                      indexPath.row -
                      ([self showsGlobalFolderRow] ? 1 : 0))]
                      .relativePath];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (kind == LCTweakSectionBackupAll) {
        [self backupAllTweaks];
        return;
    }
    if (kind == LCTweakSectionFolderActions) {
        if (indexPath.row == 0) {
            // Move Tweaks: batch-select entry; per-item
            // move stays on the long-press menu (existing
            // function, no new batch-move semantics).
            [self beginBatchSelect];
        } else {
            [self backupCurrentFolder];
        }
        return;
    }
    if (_visibleTweaks.count == 0) {
        // Empty-state row (also the VoiceOver path, where
        // the blank-area tap gesture never fires).
        [_searchBar resignFirstResponder];
        return;
    }
    LCUpdaterTweakItem *item =
        [self tweakItemAtIndexPath:indexPath];
    if (!item) { return; }
    __weak typeof(self) weakSelf = self;
    LCUpdaterTweakManageViewController *page =
        [[LCUpdaterTweakManageViewController alloc] initWithItem:item onChange:^{
            [weakSelf reload];
        }];
    [self.navigationController pushViewController:page animated:YES];
}
- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    // Non-editable rows show no selection circle in batch mode:
    // folders, the empty-state row, and the built-in TweakLoader
    // (which cannot be enabled/disabled) must not offer a dead one.
    LCUpdaterTweakItem *item =
        [self tweakItemAtIndexPath:indexPath];
    return item &&
        [self kindForSection:indexPath.section] !=
            LCTweakSectionConflicts &&
        !item.isTweakLoader && !item.isSelfPlugin;
}
- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewCellEditingStyleNone;
}
- (void)tableView:(UITableView *)tableView didDeselectRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if (self.isEditing) {
        LCUpdaterTweakItem *item =
            [self tweakItemAtIndexPath:indexPath];
        if (item) {
            [_batchSelectedPaths removeObject:
                item.relativePath ?: @""];
        }
        [self updateBatchControls];
    }
}
/// reloadData drops table selection; the batch set (by
/// relativePath, so search-filtered rows keep theirs too)
/// is the source of truth and visible rows re-select.
- (void)reloadDataPreservingBatchSelection {
    [self.tableView reloadData];
    if (!self.isEditing) {
        return;
    }
    NSInteger sections = [self numberOfSectionsInTableView:self.tableView];
    for (NSInteger section = 0; section < sections; section++) {
        LCTweakSectionKind kind = [self kindForSection:section];
        if (kind != LCTweakSectionRoot &&
            kind != LCTweakSectionEnabled &&
            kind != LCTweakSectionDisabled) {
            continue;
        }
        NSInteger rows = [self tableView:self.tableView
                   numberOfRowsInSection:section];
        for (NSInteger row = 0; row < rows; row++) {
            NSIndexPath *path = [NSIndexPath
                indexPathForRow:row inSection:section];
            LCUpdaterTweakItem *item =
                [self tweakItemAtIndexPath:path];
            if (item && [_batchSelectedPaths containsObject:
                    item.relativePath ?: @""]) {
                [self.tableView selectRowAtIndexPath:path
                    animated:NO
                    scrollPosition:UITableViewScrollPositionNone];
            }
        }
    }
    [self updateBatchControls];
}
/// Enable/Disable only make sense with a selection that would
/// actually change state; both start disabled and track selection.
- (void)updateBatchControls {
    BOOL canEnable = NO;
    BOOL canDisable = NO;
    NSUInteger selected = 0;
    for (LCUpdaterTweakItem *item in _tweaks) {
        if (![_batchSelectedPaths containsObject:
                  item.relativePath ?: @""] ||
            item.isTweakLoader || item.isSelfPlugin) {
            continue;
        }
        selected++;
        if (item.isEnabled) { canDisable = YES; } else { canEnable = YES; }
    }
    _batchEnableButton.enabled = canEnable && !_batchInFlight;
    _batchDisableButton.enabled = canDisable && !_batchInFlight;
    _batchCountLabel.text = selected
        ? LCLocalizedFormat(@"%lu selected", (unsigned long)selected)
        : LCLocalized(@"Select tweaks");
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)otherGestureRecognizer {
    // Only pair our folder press with another long-press (the
    // context-menu interaction's); never with pan/selection.
    // The blank-area tap pairs with everything: it only
    // resigns the keyboard and never consumes the touch.
    if (gestureRecognizer == _blankTap) {
        return YES;
    }
    return gestureRecognizer == _folderLongPress &&
        [otherGestureRecognizer isKindOfClass:
            [UILongPressGestureRecognizer class]];
}
- (void)handleFolderLongPress:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan ||
        [self isFolderPage] || self.isEditing) {
        // Batch selection owns the rows; a long-press must not
        // drill into folder management mid-selection.
        return;
    }
    NSIndexPath *indexPath = [self.tableView indexPathForRowAtPoint:[gesture locationInView:self.tableView]];
    NSInteger folderRow = indexPath.row -
        ([self showsGlobalFolderRow] ? 1 : 0);
    if (!indexPath || ![self isFolderSection:indexPath.section] ||
        folderRow < 0 ||
        folderRow >= (NSInteger)_visibleFolders.count) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterTweakManageViewController *page =
        [[LCUpdaterTweakManageViewController alloc] initWithItem:_visibleFolders[(NSUInteger)folderRow] onChange:^{
            [weakSelf reload];
        }];
    [self.navigationController pushViewController:page animated:YES];
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)point;
    LCUpdaterTweakItem *item =
        [self tweakItemAtIndexPath:indexPath];
    if (tableView.isEditing || !item ||
        [self kindForSection:indexPath.section] ==
            LCTweakSectionConflicts) {
        return nil;
    }
    LCUpdaterTweakSource *source =
        [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
    UIContextMenuConfiguration *copyMenu =
        LCUpdaterTweakSourceCopyMenu(source, nil);
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration
        configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggested) {
            NSMutableArray<UIMenuElement *> *children =
                [NSMutableArray array];
            if (!item.isTweakLoader) {
                [children addObject:[UIAction
                    actionWithTitle:LCLocalized(@"Move to Folder")
                    image:[UIImage systemImageNamed:@"folder"]
                    identifier:nil
                    handler:^(__unused UIAction *action) {
                        LCUpdaterTweaksViewController *controller =
                            weakSelf;
                        if (!controller) {
                            return;
                        }
                        LCUpdaterPresentTweakMovePicker(controller, item,
                            ^(LCUpdaterTweakItem *moved) {
                                (void)moved;
                                [weakSelf reload];
                            });
                    }]];
            }
            if (copyMenu) {
                BOOL github = [source.kind isEqualToString:@"github"];
                NSString *value = github ? source.repo : source.urlString;
                if (value.length) {
                    [children addObject:[UIAction
                        actionWithTitle:github
                            ? LCLocalized(@"Copy owner/repo")
                            : LCLocalized(@"Copy URL")
                        image:[UIImage systemImageNamed:@"doc.on.doc"]
                        identifier:nil
                        handler:^(__unused UIAction *action) {
                            [UIPasteboard generalPasteboard].string = value;
                            LCUpdaterLightHaptic();
                            LCUpdaterShowToastGlobal(
                                LCLocalized(@"Copied"),
                                LCUpdaterToastStyleSuccess);
                        }]];
                }
            }
            return children.count
                ? [UIMenu menuWithTitle:@"" children:children] : nil;
        }];
}
/// Pure notification only (busy / input validation / empty
/// state): toast, no modal. Callers opt in explicitly.
- (void)showNoticeMessage:(NSString *)message {
    LCUpdaterShowToastOnController(self, message,
                                   LCUpdaterToastStyleWarning);
}
- (void)showErrorMessage:(NSString *)message completion:(nullable void (^)(void))completion {
    [self showErrorMessage:message completion:completion modal:YES];
}
- (void)showFailureMessage:(NSString *)message {
    [self showErrorMessage:message completion:nil modal:YES];
}
- (void)showErrorMessage:(NSString *)message
              completion:(nullable void (^)(void))completion
                   modal:(BOOL)modal {
    // Failures keep the card with their detail regardless of
    // length: the old <=140 length rule downgraded short
    // download/import/sign/rollback failures to a toast
    // that expired unread. Only showNoticeMessage toasts.
    (void)modal;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Operation Failed")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        if (!completion) {
            return;
        }
        // The handler runs while the alert is still on screen; present the
        // follow-up on the next runloop turn so UIKit has finished
        // dismissing it.
        dispatch_async(dispatch_get_main_queue(), ^{
            completion();
        });
    }]];
    LCUpdaterPresentResult(self, alert);
}
- (void)showErrorMessage:(NSString *)message {
    [self showErrorMessage:message completion:nil];
}
- (void)showError:(NSError *)error completion:(nullable void (^)(void))completion {
    [self showErrorMessage:LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Unknown Error") completion:completion];
}
- (void)showError:(NSError *)error {
    [self showError:error completion:nil];
}
- (UIButton *)batchBarButtonWithTitle:(NSString *)title
                               action:(SEL)action
                                 bold:(BOOL)bold {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = bold
        ? [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline]
        : [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    return button;
}
/// The navigation controller toolbar shares the bottom edge with
/// the (floating, iOS 26) tab bar and ends up underneath it, so
/// batch actions live in our own bar pinned above the tab bar.
- (void)showBatchBar {
    // Replacing an existing bar must not flash the tab
    // capsule back in between: only the final state posts.
    [self removeBatchBarNotifyingCapsule:NO];
    UIView *host = ((UIViewController *)LCUpdaterPluginContainer(self)).view ?: self.navigationController.view;
    if (!host) {
        [self postBatchBarVisibility:NO];
        return;
    }
    UIView *bar = [[UIView alloc] init];
    bar.backgroundColor = LCUpdaterSurfaceColor();
    bar.layer.cornerRadius = 16;
    bar.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    bar.layer.borderColor = LCUpdaterSeparatorColor().CGColor;
    bar.layer.shadowColor = [UIColor blackColor].CGColor;
    bar.layer.shadowOpacity = 0.18;
    bar.layer.shadowRadius = 12;
    bar.layer.shadowOffset = CGSizeMake(0, 4);
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    _batchCountLabel = [[UILabel alloc] init];
    _batchCountLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _batchCountLabel.adjustsFontForContentSizeCategory = YES;
    _batchCountLabel.textColor = LCUpdaterSecondaryTextColor();
    _batchCountLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [_batchCountLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                       forAxis:UILayoutConstraintAxisHorizontal];
    _batchEnableButton = [self batchBarButtonWithTitle:LCLocalized(@"Enable")
                                                action:@selector(batchEnable) bold:NO];
    _batchDisableButton = [self batchBarButtonWithTitle:LCLocalized(@"Disable")
                                                 action:@selector(batchDisable) bold:NO];
    UIButton *done = [self batchBarButtonWithTitle:LCLocalized(@"Done")
                                            action:@selector(endBatchSelect) bold:YES];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:
        @[_batchCountLabel, _batchEnableButton, _batchDisableButton, done]];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [bar addSubview:stack];
    [host addSubview:bar];
    _batchBar = bar;
    // One anchor form (host.bottomAnchor) for every
    // case, so refreshBatchBarBottomAnchor can recompute
    // the constant on rotation / late capsule publish /
    // keyboard without anchor-semantics mixups. Modal:
    // above the plugin tab bar. Native: the capsule's
    // resting spot. Keyboard: clear of the keyboard.
    _batchBarBottomConstraint =
        [bar.bottomAnchor constraintEqualToAnchor:host.bottomAnchor
            constant:[self batchBarBottomConstantForHost:host]];
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.leadingAnchor constant:16],
        [bar.trailingAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.trailingAnchor constant:-16],
        _batchBarBottomConstraint,
        [stack.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:bar.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:bar.topAnchor constant:8],
        [stack.bottomAnchor constraintEqualToAnchor:bar.bottomAnchor constant:-8],
    ]];
    [host bringSubviewToFront:bar];
    [self updateBatchBarInset];
    [self postBatchBarVisibility:YES];
}
- (void)postBatchBarVisibility:(BOOL)visible {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:
            LCUpdaterTweaksBatchBarVisibilityDidChangeNotification
                      object:self
                    userInfo:@{@"visible" : @(visible)}];
}
/// Keep the last rows reachable above the floating bar. The inset
/// follows the bar's measured height (it grows at large Dynamic
/// Type; a hardcoded 76pt left rows under the bar there) plus the
/// 10pt gap below it and 10pt breathing room above it.
- (void)updateBatchBarInset {
    if (!_batchBar) {
        return;
    }
    [_batchBar.superview layoutIfNeeded];
    // Explicit shadow path so scrolling under the bar
    // does not re-derive its shadow from alpha per frame
    // (capsule/dock already carry one). Size-guarded:
    // this also runs on inset refreshes.
    CGSize barSize = _batchBar.bounds.size;
    if (barSize.width > 0 && barSize.height > 0 &&
        !CGSizeEqualToSize(
            barSize,
            _batchBar.layer.shadowPath
                ? CGPathGetBoundingBox(
                      _batchBar.layer.shadowPath).size
                : CGSizeZero)) {
        _batchBar.layer.shadowPath = [UIBezierPath
            bezierPathWithRoundedRect:_batchBar.bounds
                         cornerRadius:16].CGPath;
    }
    CGFloat height = CGRectGetHeight(_batchBar.bounds);
    if (height < 1) {
        height = [_batchBar systemLayoutSizeFittingSize:
            CGSizeMake(CGRectGetWidth(_batchBar.bounds), 0)
            withHorizontalFittingPriority:UILayoutPriorityRequired
            verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
    }
    if (height < 1) {
        return;
    }
    _batchBarContentInset = height + 20;
    [self applyBottomContentInset];
}
/// Bottom inset is whichever is taller: batch bar or
/// keyboard overlap. One writer so the two never fight.
- (void)applyBottomContentInset {
    CGFloat bottom = MAX(_baseBottomInset,
        MAX(_batchBarContentInset, _keyboardBottomInset));
    UIEdgeInsets inset = self.tableView.contentInset;
    if (fabs(inset.bottom - bottom) > 0.5) {
        inset.bottom = bottom;
        self.tableView.contentInset = inset;
        self.tableView.verticalScrollIndicatorInsets = inset;
    }
    if (_batchBar) {
        [self refreshBatchBarBottomAnchor];
    }
}
- (void)keyboardFrameWillChange:(NSNotification *)note {
    CGRect endFrame = [note.userInfo[UIKeyboardFrameEndUserInfoKey]
        CGRectValue];
    CGRect inView = [self.view convertRect:endFrame fromView:nil];
    CGFloat overlap = MAX(0, CGRectGetMaxY(self.view.bounds) -
                             CGRectGetMinY(inView));
    // Floating/split keyboards may not reach the bottom edge.
    if (CGRectGetMinY(inView) >= CGRectGetMaxY(self.view.bounds)) {
        overlap = 0;
    }
    // Relevance gate: this notification is global. A
    // keyboard from a modal editor / another tab / a
    // floating keyboard beside the list used to grow
    // this page's bottom inset (and shrink it back on
    // hide), jumping the list for someone else's typing.
    // Only our own search bar, docked over our view,
    // counts. Hiding always applies (overlap 0) so a
    // resign-then-hide sequence cannot strand the inset.
    BOOL horizontalOverlap =
        CGRectGetMaxX(inView) > CGRectGetMinX(self.view.bounds) &&
        CGRectGetMinX(inView) < CGRectGetMaxX(self.view.bounds);
    if (overlap > 0 &&
        (!_searchBar.isFirstResponder || !self.view.window ||
         !horizontalOverlap)) {
        return;
    }
    _keyboardBottomInset = overlap;
    // Ride the keyboard's own animation: an instant inset
    // write while scrolled made the list jump a keyboard
    // height in one frame, then clamp back.
    NSTimeInterval duration =
        [note.userInfo[UIKeyboardAnimationDurationUserInfoKey]
            doubleValue];
    UIViewAnimationCurve curve =
        [note.userInfo[UIKeyboardAnimationCurveUserInfoKey]
            integerValue];
    if (duration > 0 && self.view.window) {
        [UIView animateWithDuration:duration delay:0
            options:(UIViewAnimationOptions)(curve << 16) |
                UIViewAnimationOptionBeginFromCurrentState
            animations:^{
                [self applyBottomContentInset];
            } completion:nil];
    } else {
        [self applyBottomContentInset];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_topCollapser) {
        // Collapser first: it owns the top inset and writes
        // its own bottom inset, which the Tweaks bottom
        // writer below then supersedes with the
        // base/batch-bar/keyboard maximum (the batch bar
        // height is unknown to the collapser). Never
        // adjustment also drops the automatic bottom safe
        // area; restore it (plus floating tab overlap) as
        // the base the batch/keyboard insets compete with.
        [_topCollapser refreshMetrics];
        CGFloat baseBottom = self.view.safeAreaInsets.bottom +
            LCUpdaterTabBarOverlapInView(self.view, nil);
        if (fabs(baseBottom - _baseBottomInset) > 0.5) {
            _baseBottomInset = baseBottom;
        }
        [self applyBottomContentInset];
    }
    // Rotation / Dynamic Type while selecting: bar height changes.
    if (_batchBar) {
        [self refreshBatchBarBottomAnchor];
        [self updateBatchBarInset];
    }
}
/// Bottom constant vs host.bottomAnchor. The constant
/// used to be captured once at show time: rotation, a
/// late capsule publish, or the keyboard opening left
/// the bar at the stale Y (under the keyboard, or a
/// capsule-height off). Recomputed on layout + inset
/// changes from the same inputs.
- (CGFloat)batchBarBottomConstantForHost:(UIView *)host {
    CGFloat hostHeight = CGRectGetHeight(host.bounds);
    if (_keyboardBottomInset > 0 && _searchBar.isFirstResponder &&
        host.window) {
        CGRect viewInHost = [self.view convertRect:self.view.bounds
                                            toView:host];
        CGFloat keyboardTop = CGRectGetMaxY(viewInHost) -
            _keyboardBottomInset;
        return keyboardTop - 10 - hostHeight;
    }
    UITabBar *tabBar = [LCUpdaterPluginContainer(self)
        isKindOfClass:[UITabBarController class]]
        ? ((UITabBarController *)LCUpdaterPluginContainer(self)).tabBar
        : nil;
    if (tabBar && !tabBar.hidden && tabBar.window == host.window) {
        CGRect tabInHost = [tabBar convertRect:tabBar.bounds
                                        toView:host];
        if (isfinite(tabInHost.origin.y)) {
            return CGRectGetMinY(tabInHost) - 10 - hostHeight;
        }
    }
    CGFloat published =
        LCUpdaterTabCapsuleBatchBarBottomConstantInView(host);
    if (isfinite(published)) {
        return published;
    }
    CGFloat capsuleOffset =
        LCUpdaterTabCapsuleBottomOffsetInView(host);
    if (capsuleOffset > 0) {
        return -capsuleOffset;
    }
    return -10 - host.safeAreaInsets.bottom;
}
- (void)refreshBatchBarBottomAnchor {
    if (!_batchBar || !_batchBarBottomConstraint ||
        !_batchBar.superview) {
        return;
    }
    CGFloat constant =
        [self batchBarBottomConstantForHost:_batchBar.superview];
    if (isfinite(constant) &&
        fabs(_batchBarBottomConstraint.constant - constant) > 0.5) {
        _batchBarBottomConstraint.constant = constant;
    }
}
- (void)removeBatchBar {
    [self removeBatchBarNotifyingCapsule:YES];
}
- (void)removeBatchBarNotifyingCapsule:(BOOL)notify {
    BOOL hadBar = _batchBar != nil;
    [_batchBar removeFromSuperview];
    _batchBar = nil;
    _batchBarBottomConstraint = nil;
    _batchEnableButton = nil;
    _batchDisableButton = nil;
    _batchCountLabel = nil;
    _batchBarContentInset = 0;
    [self applyBottomContentInset];
    if (notify && hadBar) {
        [self postBatchBarVisibility:NO];
    }
}
- (void)beginBatchSelect {
    if (self.isEditing || _backingUp || _checkingAll ||
        ![self hasSelectableTweaks]) {
        return;
    }
    _batchSelectedPaths = [NSMutableSet set];
    // New session: a batch completion from a previous
    // session (Done tapped mid-run, then re-entered)
    // must not end this one (route-C m25).
    _batchGeneration++;
    self.tableView.allowsMultipleSelectionDuringEditing = YES;
    [self setEditing:YES animated:YES];
    // Pull-to-refresh mid-selection reloads and drops the
    // selection under the batch bar; disable it while selecting
    // (reloads from async completions still refresh the bar via
    // reload's updateBatchControls).
    _refresh.enabled = NO;
    [self showBatchBar];
    // While selecting, the other entry points are disabled: check-all
    // / import / backup acting on rows mid-selection (or a switch
    // toggle under the selection) is how state got out of sync.
    _checkAllItem.enabled = NO;
    [self updatePlusEnabled];
    [self updateBatchControls];
    [self.tableView reloadData];
}
- (void)endBatchSelect {
    [_batchSelectedPaths removeAllObjects];
    [self setEditing:NO animated:YES];
    _refresh.enabled = YES;
    [self removeBatchBar];
    if (!_checkingAll) {
        _checkAllItem.enabled = YES;
    }
    [self updatePlusEnabled];
    [self.tableView reloadData];
}
- (void)batchSetEnabled:(BOOL)enabled {
    if (_batchInFlight) {
        return;
    }
    NSMutableArray<LCUpdaterTweakItem *> *targets = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in _tweaks) {
        if (![_batchSelectedPaths containsObject:
                  item.relativePath ?: @""]) {
            continue;
        }
        if (item.isTweakLoader || item.isSelfPlugin ||
            item.isEnabled == enabled) continue;
        [targets addObject:item];
    }
    if (targets.count == 0) {
        return;
    }
    // Held across conflict scan + renames: a second tap
    // used to re-run the same targets and report spurious
    // failures for files the first run already renamed.
    _batchInFlight = YES;
    NSUInteger batchGeneration = _batchGeneration;
    [self updateBatchControls];
    // Enabling: only prechecked (non-guard-busy) targets may
    // perform. A target excluded as guard-busy must not enable
    // unchecked if its guard releases while the conflict card
    // is up; it counts as failed and can be reselected.
    NSArray<LCUpdaterTweakItem *> *performTargets = targets;
    NSUInteger excludedBusy = 0;
    if (enabled) {
        NSMutableArray<LCUpdaterTweakItem *> *candidates =
            [NSMutableArray array];
        for (LCUpdaterTweakItem *item in targets) {
            if (!LCUpdaterOperationGuardBusy(
                    LCUpdaterFileGuardKey(item.relativePath))) {
                [candidates addObject:item];
            }
        }
        excludedBusy = targets.count - candidates.count;
        performTargets = candidates;
    }
    __weak typeof(self) weakSelf = self;
    void (^perform)(void) = ^{
        // Re-assert after a possible conflict-card timeout.
        LCUpdaterTweaksViewController *host = weakSelf;
        if (host) {
            host->_batchInFlight = YES;
            [host updateBatchControls];
        }
        // File renames off-main; UI publish on main.
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSMutableArray<LCUpdaterTweakItem *> *changedItems =
                [NSMutableArray array];
            NSUInteger failed = excludedBusy;
            for (LCUpdaterTweakItem *item in performTargets) {
                if (LCUpdaterOperationGuardBusy(
                        LCUpdaterFileGuardKey(item.relativePath))) {
                    failed++; // install/rollback/sign in flight on this file
                    continue;
                }
                NSError *itemError = nil;
                if ([[LCUpdaterTweakManager sharedManager] setItem:item enabled:enabled error:&itemError]) {
                    [changedItems addObject:item];
                } else {
                    LCLogError(@"Batch %@ failed for %@: %@",
                                 enabled ? @"enable" : @"disable",
                                 item.relativePath,
                                 itemError.localizedDescription);
                    failed++;
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) return;
                controller->_batchInFlight = NO;
                if (batchGeneration ==
                    controller->_batchGeneration) {
                    [controller endBatchSelect];
                } else {
                    // A newer selection session started
                    // while this batch ran: only re-enable
                    // its controls, never end it.
                    [controller updateBatchControls];
                }
                if (changedItems.count) LCUpdaterNotifyHaptic(YES);
                // Same restart / next-launch prompt as a single
                // toggle. On partial failure the error shows
                // first, then the restart prompt.
                void (^restartPrompt)(void) = ^{
                    if (changedItems.count == 0) {
                        return;
                    }
                    NSString *title = enabled ? LCLocalized(@"Enabled") : LCLocalized(@"Disabled");
                    NSString *line = enabled
                        ? LCLocalizedFormat(@"Enabled tweaks: %lu", (unsigned long)changedItems.count)
                        : LCLocalizedFormat(@"Disabled tweaks: %lu", (unsigned long)changedItems.count);
                    [weakSelf showRestartPromptForItems:changedItems title:title line:line];
                };
                [controller reloadAsyncWithCompletion:^{
                    LCUpdaterTweaksViewController *host = weakSelf;
                    if (!host) return;
                    if (failed) {
                        [host showErrorMessage:LCLocalizedFormat(@"Failed to update %lu tweak(s). %lu succeeded.",
                                                                 (unsigned long)failed,
                                                                 (unsigned long)changedItems.count)
                                    completion:restartPrompt];
                    } else {
                        restartPrompt();
                    }
                }];
            });
        });
    };
    if (enabled) {
        // Conflict precheck (one aggregated card): only targets
        // that would actually enable (not guard-busy) can
        // conflict. The scan reads every enabled tweak, so it
        // runs off-main; Cancel keeps the selection.
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSArray<LCUpdaterTweakConflict *> *conflicts =
                LCUpdaterConflictsForEnablingItems(performTargets);
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) return;
                if (conflicts.count) {
                    LCUpdaterConfirmEnableDespiteConflicts(
                        controller, conflicts, perform, ^{
                        LCUpdaterTweaksViewController *page = weakSelf;
                        if (page) {
                            page->_batchInFlight = NO;
                            [page updateBatchControls];
                        }
                    });
                    return;
                }
                perform();
            });
        });
        return;
    }
    perform();
}
- (void)batchEnable { [self batchSetEnabled:YES]; }
- (void)batchDisable { [self batchSetEnabled:NO]; }
- (void)backupAllTweaks {
    if (_backingUp || _checkingAll || self.isEditing) {
        return;
    }
    _backingUp = YES;
    [self updatePlusEnabled];
    __weak typeof(self) weakSelf = self;
    // Off the main queue: scanning every folder plus copying (and
    // dedupe-reading) every dylib froze the UI for large tweaks.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
        NSUInteger count = 0;
        NSUInteger failed = 0;
        // Same-name conflict pairs (Foo.dylib + Foo.dylib.disabled)
        // share one backup key (relativePath with ".disabled"
        // stripped): back up one per base, or the second copy just
        // evicts the first. Enabled copy first, so a conflict pair
        // backs up the live file.
        NSMutableSet<NSString *> *seenBases = [NSMutableSet set];
        NSArray<LCUpdaterTweakItem *> *ordered =
            [LCUpdaterAllTweakItemsOnDisk() sortedArrayUsingComparator:
            ^NSComparisonResult(LCUpdaterTweakItem *a, LCUpdaterTweakItem *b) {
                BOOL aDisabled = [a.relativePath.lowercaseString hasSuffix:@".disabled"];
                BOOL bDisabled = [b.relativePath.lowercaseString hasSuffix:@".disabled"];
                return aDisabled == bDisabled ? NSOrderedSame
                                              : (aDisabled ? NSOrderedDescending : NSOrderedAscending);
            }];
        for (LCUpdaterTweakItem *item in ordered) {
            if (!item.fullPath.length || item.isFramework) continue;
            NSString *base = item.relativePath ?: @"";
            if ([base.lowercaseString hasSuffix:@".disabled"]) {
                base = [base substringToIndex:base.length - @".disabled".length];
            }
            NSString *baseKey = base.lowercaseString;
            if ([seenBases containsObject:baseKey]) continue;
            [seenBases addObject:baseKey];
            if ([manager backupDylibAtDestination:item.fullPath]) {
                count++;
            } else {
                failed++;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                LCLogError(@"Back Up All finished with no page to report to: %lu ok, %lu failed",
                             (unsigned long)count, (unsigned long)failed);
                return;
            }
            controller->_backingUp = NO;
            [controller updatePlusEnabled];
            NSString *message = failed
                ? LCLocalizedFormat(@"Backed up %lu · failed %lu",
                                    (unsigned long)count, (unsigned long)failed)
                : LCLocalizedFormat(@"Backed up %lu", (unsigned long)count);
            LCUpdaterShowToastOnController(controller, message,
                failed ? LCUpdaterToastStyleWarning
                       : LCUpdaterToastStyleSuccess);
        });
    });
}
/// Back Up Folder (prototype folder page): same dedupe
/// + toast as Back Up All, scoped to this folder's items.
- (void)backupCurrentFolder {
    if (_backingUp || _checkingAll || self.isEditing) {
        return;
    }
    _backingUp = YES;
    [self updatePlusEnabled];
    NSArray<LCUpdaterTweakItem *> *items = _tweaks ?: @[];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterTweakManager *manager =
            [LCUpdaterTweakManager sharedManager];
        NSUInteger count = 0;
        NSUInteger failed = 0;
        NSMutableSet<NSString *> *seenBases = [NSMutableSet set];
        for (LCUpdaterTweakItem *item in items) {
            if (!item.fullPath.length || item.isFramework) continue;
            NSString *base = item.relativePath ?: @"";
            if ([base.lowercaseString hasSuffix:@".disabled"]) {
                base = [base substringToIndex:
                    base.length - @".disabled".length];
            }
            if ([seenBases containsObject:base.lowercaseString]) {
                continue;
            }
            [seenBases addObject:base.lowercaseString];
            if ([manager backupDylibAtDestination:item.fullPath]) {
                count++;
            } else {
                failed++;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) { return; }
            controller->_backingUp = NO;
            [controller updatePlusEnabled];
            NSString *message = failed
                ? LCLocalizedFormat(@"Backed up %lu · failed %lu",
                    (unsigned long)count, (unsigned long)failed)
                : LCLocalizedFormat(@"Backed up %lu",
                    (unsigned long)count);
            LCUpdaterShowToastOnController(controller, message,
                failed ? LCUpdaterToastStyleWarning
                       : LCUpdaterToastStyleSuccess);
        });
    });
}
- (void)restoreFromBackup {
    LCUpdaterTweakManager *manager = [LCUpdaterTweakManager sharedManager];
    __weak typeof(self) weakSelf = self;
    // Full-disk scan + per-item backup-date probe off-main;
    // titles format + choice presents on main.
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSMutableArray<LCUpdaterTweakItem *> *items = [NSMutableArray array];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSMutableArray<NSDate *> *dates = [NSMutableArray array];
    NSArray<LCUpdaterTweakItem *> *all = LCUpdaterAllTweakItemsOnDisk();
    // Same display name in several folders (or an enabled/disabled
    // conflict pair) made identical choice titles; the relative
    // path disambiguates exactly those rows.
    NSMutableDictionary<NSString *, NSNumber *> *nameCounts = [NSMutableDictionary dictionary];
    for (LCUpdaterTweakItem *item in all) {
        NSString *key = item.displayName.lowercaseString ?: @"";
        nameCounts[key] = @(nameCounts[key].unsignedIntegerValue + 1);
    }
    for (LCUpdaterTweakItem *item in all) {
        NSDate *date = [manager latestBackupDateForRelativePath:item.relativePath];
        if (!date) continue;
        [items addObject:item];
        [dates addObject:date];
        BOOL conflict = nameCounts[item.displayName.lowercaseString].unsignedIntegerValue > 1;
        [labels addObject:conflict
            ? [NSString stringWithFormat:@"%@ (%@)", item.displayName, item.relativePath]
            : item.displayName];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
    LCUpdaterTweaksViewController *host = weakSelf;
    if (!host || !host.view.window) return;
    if (!items.count) { [host showNoticeMessage:LCLocalized(@"No tweak backups yet.")]; return; }
    NSMutableArray<NSString *> *titles =
        [NSMutableArray arrayWithCapacity:items.count];
    for (NSUInteger i = 0; i < items.count; i++) {
        [titles addObject:[NSString stringWithFormat:@"%@ · %@",
            labels[i], LCFormatDate(dates[i])]];
    }
    LCUpdaterPushChoice(host, LCLocalized(@"Restore from Backup"), titles, ^(NSInteger index) {
        LCUpdaterTweaksViewController *c = weakSelf; if (!c) return;
        LCUpdaterTweakItem *item = items[(NSUInteger)index];
        // Confirm before replacing the current file (same wording as
        // the Manage page rollback), naming the exact path when the
        // display name alone is ambiguous.
        NSDate *date = [manager latestBackupDateForRelativePath:item.relativePath];
        UIAlertController *confirm = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Roll Back Tweak")
                             message:LCLocalizedFormat(@"This will restore the backup from %@. The current version will be backed up first, so you can roll back again afterwards.",
                                                       (LCFormatDateTime(date) ?: @""))
                      preferredStyle:UIAlertControllerStyleAlert];
        [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                                    style:UIAlertActionStyleCancel
                                                  handler:nil]];
        [confirm addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Roll Back")
                                                    style:UIAlertActionStyleDefault
                                                  handler:^(__unused UIAlertAction *action) {
            // Same waiting card + in-flight guard as the Manage
            // page rollback (shared key, so the two paths cannot
            // roll the same tweak back concurrently). This path
            // used to run bare: no progress, and re-tapping could
            // start a second rollback over the first.
            LCUpdaterTweaksViewController *host = weakSelf;
            if (!host) return;
            UIViewController *wait = LCUpdaterMakeWaitingCard(
                LCLocalized(@"Rolling Back Tweak"),
                LCLocalized(@"Restoring the backup and re-signing…"));
            if (!LCUpdaterBeginWaitingOperation(
                    LCUpdaterFileGuardKey(item.relativePath), wait)) {
                [host showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
                return;
            }
            LCUpdaterPresentWaitingAlert(host, wait, ^{
                [manager rollbackItem:item completion:^(BOOL success, NSString *message, BOOL needsRestart) {
                    [[LCUpdaterTweakManager sharedManager]
                        discardCachedUpdateResultsForRelativePath:item.relativePath];
                    LCUpdaterDismissWaitingAlert(wait, ^{
                        LCUpdaterTweaksViewController *controller = weakSelf;
                        if (!controller) return;
                        [controller reloadAsyncWithCompletion:^{
                            LCUpdaterTweaksViewController *page = weakSelf;
                            if (!page) return;
                            if (!success) {
                                [page showErrorMessage:message ?: LCLocalized(@"Unknown Error")];
                                return;
                            }
                            if (needsRestart &&
                                LCUpdaterShowRestartPrompt(page, message)) {
                                return;
                            }
                            LCUpdaterShowToastOnController(page,
                                message.length ? message
                                    : LCLocalized(@"Rollback Complete"),
                                LCUpdaterToastStyleSuccess);
                        }];
                    });
                }];
            }, ^{
                // Waiting card never presented: the rollback did
                // not run. Say so instead of failing silently.
                [weakSelf showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
            });
        }]];
        LCUpdaterPresentResult(c, confirm);
    });
    });
    });
}
- (void)toggleItem:(LCUpdaterTweakItem *)item enabled:(BOOL)enabled {
    if (!enabled && LCUpdaterItemIsUIAddOnsSelf(item)) {
        __weak typeof(self) weakSelf = self;
        LCUpdaterConfirmDisableSelf(self, ^{
            [weakSelf toggleItemConfirmed:item
                                  enabled:NO];
        }, ^{
            [weakSelf.tableView reloadData];
        });
        return;
    }
    [self toggleItemConfirmed:item enabled:enabled];
}
- (void)toggleItemConfirmed:(LCUpdaterTweakItem *)item
                    enabled:(BOOL)enabled {
    if (!_toggleInFlightPaths) {
        _toggleInFlightPaths = [NSMutableSet set];
    }
    if ([_toggleInFlightPaths containsObject:
             item.relativePath ?: @""]) {
        // Rapid re-toggle while the conflict scan / rename
        // runs: revert the switch, no spurious failure.
        [self.tableView reloadData];
        return;
    }
    [_toggleInFlightPaths addObject:item.relativePath ?: @""];
    if (LCUpdaterOperationGuardBusy(
            LCUpdaterFileGuardKey(item.relativePath))) {
        [_toggleInFlightPaths removeObject:item.relativePath ?: @""];
        [self showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        // Revert the switch now from the published rows;
        // the async reload then refreshes from disk.
        [self.tableView reloadData];
        [self reload];
        return;
    }
    __weak typeof(self) weakSelf = self;
    void (^perform)(void) = ^{
        LCUpdaterTweaksViewController *host = weakSelf;
        if (host) {
            if (!host->_toggleInFlightPaths) {
                host->_toggleInFlightPaths = [NSMutableSet set];
            }
            [host->_toggleInFlightPaths
                addObject:item.relativePath ?: @""];
        }
        // Guard may have been taken while the conflict
        // card was up (install/rollback on this file).
        if (LCUpdaterOperationGuardBusy(
                LCUpdaterFileGuardKey(item.relativePath))) {
            if (host) {
                [host->_toggleInFlightPaths
                    removeObject:item.relativePath ?: @""];
                [host showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
                [host.tableView reloadData];
            }
            return;
        }
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            BOOL ok = [[LCUpdaterTweakManager sharedManager]
                setItem:item enabled:enabled
                allowSelf:LCUpdaterItemIsUIAddOnsSelf(item)
                error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) return;
                [controller->_toggleInFlightPaths
                    removeObject:item.relativePath ?: @""];
                if (!ok) {
                    [controller showError:error];
                    [controller reloadAsyncWithCompletion:nil];
                    return;
                }
                LCUpdaterNotifyHaptic(YES);
                [controller reloadAsyncWithCompletion:^{
                    LCUpdaterTweaksViewController *host = weakSelf;
                    if (!host) return;
                    // 1.5.15: same restart prompt + once-per-
                    // session flag as imports.
                    NSString *title = enabled ? LCLocalized(@"Enabled") : LCLocalized(@"Disabled");
                    NSString *line = enabled
                        ? LCLocalizedFormat(@"Enabled %@.", item.displayName)
                        : LCLocalizedFormat(@"Disabled %@.", item.displayName);
                    [host showRestartPromptForItems:@[item] title:title line:line];
                }];
            });
        });
    };
    if (enabled) {
        // Conflict precheck off-main (scans enabled tweaks):
        // warn before enabling a colliding tweak. Cancel
        // reloads the table only, reverting the switch.
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSArray<LCUpdaterTweakConflict *> *conflicts =
                LCUpdaterConflictsForEnablingItems(@[item]);
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) return;
                if (conflicts.count) {
                    LCUpdaterConfirmEnableDespiteConflicts(
                        controller, conflicts, perform, ^{
                        LCUpdaterTweaksViewController *page = weakSelf;
                        if (page) {
                            [page->_toggleInFlightPaths
                                removeObject:item.relativePath ?: @""];
                            [page.tableView reloadData];
                        }
                    });
                    return;
                }
                perform();
            });
        });
        return;
    }
    perform();
}
/// 1.5.1: create a top-level folder (root only). The manager validates the
/// name and reports the error.
- (void)createFolderTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"New Folder")
                                                                   message:LCLocalized(@"Folder names cannot contain / and cannot start with .")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = LCLocalized(@"Folder Name");
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Create") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *name = alert.textFields.firstObject.text;
        NSError *error = nil;
        LCUpdaterTweakItem *created = [[LCUpdaterTweakManager sharedManager] createFolderWithName:name error:&error];
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (!created) {
            [controller showError:error];
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller reload];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
/// Drops a cached check result, deleting the temp dir of a .deb
/// extraction it owns. Safe to call when the dir was already removed
/// (e.g. by a completed install). Callers must use this instead of
/// removing the entry directly, or extraction dirs leak. Delegates to
/// the manager so pinned results (#7) and folder prefixes (#6) are
/// handled in one place.
- (void)discardUpdateResultForRelativePath:(NSString *)relativePath {
    [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:relativePath];
}
- (void)discardUpdateResultForItem:(LCUpdaterTweakItem *)item {
    [self discardUpdateResultForRelativePath:item.relativePath];
}
/// Reloads this controller and, if the user has drilled into a folder
/// since a check started, the folder controller that is actually visible
/// (#9). The shared cache already has the new results; both controllers
/// read from it.
- (void)reloadVisibleTweaksController {
    [self reload];
    UIViewController *visible = self.navigationController.topViewController;
    if ([visible isKindOfClass:[LCUpdaterTweaksViewController class]] && visible != self) {
        [(LCUpdaterTweaksViewController *)visible reload];
    } else if ([visible isKindOfClass:[LCUpdaterTweakManageViewController class]]) {
        [(LCUpdaterTweakManageViewController *)visible refreshFromDisk];
    }
}
- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkUpdateForItem:item completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        // #8: store the result even if this controller is gone (the user
        // may have popped back from the folder mid-check); the controller
        // is only needed for the UI updates below.
        if (info && !error) {
            [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:item.relativePath];
        }
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (error || !info) {
            // Record before the async reload: its scan prunes
            // only stale errors (source changed/removed), so a
            // current-source failure survives and the rebuilt
            // row models carry the dead-source warning. The
            // old record-after-sync-reload + reloadData never
            // rebuilt the models, so the warning could not show.
            if (error) {
                [[LCUpdaterTweakManager sharedManager]
                    recordSourceError:error
                    forRelativePath:item.relativePath];
            }
            [controller reloadVisibleTweaksController];
            [controller showError:error];
            return;
        }
        [[LCUpdaterTweakManager sharedManager]
            clearSourceErrorForRelativePath:item.relativePath];
        LCUpdaterNotifyHaptic(info.available);
        [controller reloadVisibleTweaksController];
    }];
}
- (void)checkAllTapped {
    if (_checkingAll || self.isEditing || _backingUp) {
        return;
    }
    _checkingAll = YES;
    LCUpdaterShowToastOnControllerWithOperation(self,
        LCLocalized(@"Checking for Updates…"),
        LCUpdaterToastStyleProgress,
        @"tweak-check-all");
    _checkAllItem.enabled = NO;
    [self updatePlusEnabled];
    // Folder scans off-main: check-all from the root used
    // to scan every folder synchronously on the tap.
    NSArray<LCUpdaterTweakItem *> *rootTweaks = _tweaks;
    NSArray<LCUpdaterTweakItem *> *folders =
        _folder.length ? @[] : _folders;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    [all addObjectsFromArray:rootTweaks];
    for (LCUpdaterTweakItem *folder in folders) {
        [all addObjectsFromArray:[[LCUpdaterTweakManager sharedManager] scanFolderItems:folder.relativePath]];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
    [[LCUpdaterTweakManager sharedManager] checkAllUpdatesForItems:all
        completion:^(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results,
                     NSDictionary<NSString *, NSError *> *errors) {
        // #8: store results even if this controller is gone; #9: the
        // visible folder controller (if any) needs the reload, not just
        // the controller that started the check.
        for (NSString *key in results) {
            LCUpdaterTweakUpdateInfo *info = results[key];
            if (info) {
                [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:key];
                [[LCUpdaterTweakManager sharedManager]
                    clearSourceErrorForRelativePath:key];
            }
        }
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            // Record into the shared store so the next page still
            // shows dead-source warnings.
            for (NSString *key in errors) {
                [[LCUpdaterTweakManager sharedManager]
                    recordSourceError:errors[key] forRelativePath:key];
            }
            if (errors.count) {
                LCLogInfo(@"Check-all finished with %lu failure(s), no page to report to",
                             (unsigned long)errors.count);
            }
            LCUpdaterToastEndProgress(@"tweak-check-all");
            return;
        }
        controller->_checkingAll = NO;
        controller->_checkAllItem.enabled = !controller.isEditing;
        [controller updatePlusEnabled];
        NSUInteger available = 0;
        for (LCUpdaterTweakUpdateInfo *info in results.allValues) {
            if (info.available) {
                available++;
            }
        }
        LCUpdaterNotifyHaptic(errors.count == 0);
        if (errors.count == 0) {
            LCUpdaterShowToastOnControllerWithOperation(controller,
                available > 0
                    ? LCLocalizedFormat(
                          @"%lu tweak updates available",
                          (unsigned long)available)
                    : LCLocalized(@"All tweaks up to date"),
                available > 0 ? LCUpdaterToastStyleSuccess
                              : LCUpdaterToastStyleInfo,
                @"tweak-check-all");
        }
        // Failures were silently dropped before: a dead source looked
        // exactly like "up to date". Record them before the async
        // reload (its scan prunes only stale errors), so the
        // rebuilt row models on this page and the visible folder
        // page carry the dead-source warning, and summarize once.
        for (NSString *key in errors) {
            [[LCUpdaterTweakManager sharedManager]
                recordSourceError:errors[key] forRelativePath:key];
        }
        [controller reloadVisibleTweaksController];
        if (errors.count == 0) {
            return;
        }
        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:
            LCLocalizedFormat(@"Update check failed for %lu tweak(s).",
                              (unsigned long)errors.count)];
        NSArray<NSString *> *sortedKeys =
            [errors.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
        for (NSString *key in sortedKeys) {
            if (lines.count > 5) {
                [lines addObject:@"…"];
                break;
            }
            [lines addObject:[NSString stringWithFormat:@"%@: %@",
                              key, LCUpdaterLocalizedErrorMessage(errors[key]) ?: @""]];
        }
        LCUpdaterToastEndProgress(@"tweak-check-all");
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Check for Updates")
                             message:[lines componentsJoinedByString:@"\n"]
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                                  style:UIAlertActionStyleDefault
                                                handler:nil]];
        LCUpdaterPresentResult(controller, alert);
    }];
    });
    });
}
- (void)confirmUpdateForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
    // Refuse a cached result from a source that has since changed: the
    // bytes it carries belong to the old source.
    NSString *currentFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
    if (info.sourceFingerprint.length && ![info.sourceFingerprint isEqualToString:currentFingerprint]) {
        [self discardUpdateResultForItem:item];
        [self showNoticeMessage:LCLocalized(@"This tweak's update source changed. Please check for updates again.")];
        [self checkUpdateForItem:item];
        return;
    }
    // #7: pin the result while downloading/confirming. A bulk recheck
    // finishing in the meantime may replace the cache entry, but it must
    // not delete this result's .deb extraction dir before the user decides.
    [[LCUpdaterTweakManager sharedManager] pinUpdateResult:info];
    __weak typeof(self) weakSelf = self;
    void (^presentSheet)(void) = ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            return;
        }
        NSString *oldLabel = source.installedVersion.length ? source.installedVersion : LCLocalized(@"Unknown Version");
        NSString *newLabel = info.version.length ? info.version : LCLocalized(@"new version");
        if (info.sha256.length && !info.version.length) {
            newLabel = [NSString stringWithFormat:@"%@…", [info.sha256 substringToIndex:MIN(8, info.sha256.length)]];
        }
        LCUpdaterConfirmInstallViewController *sheet =
            [[LCUpdaterConfirmInstallViewController alloc] init];
        sheet.appName = item.displayName;
        sheet.subtitle = LCUpdaterTweakSourceDescription(source);
        sheet.fromVersion = oldLabel;
        sheet.toVersion = newLabel;
        sheet.metaLine = info.size
            ? LCLocalizedFormat(@"Size: %@", LCFormatSize(info.size)) : nil;
        sheet.notesText = LCUpdaterConfirmNotesText(info.notes);
        sheet.notesRawText = info.notes;
        sheet.backupStatus = LCLocalized(
            @"Backup: current version will be backed up before updating");
        sheet.footnote = info.unknownInstalled
            ? LCLocalized(@"Current version is unknown; the latest version will be installed.") : nil;
        sheet.confirmTitle = LCLocalized(@"Update");
        sheet.iconImage = LCUpdaterTweakSymbol(item);
        sheet.placeholderSymbol = @"puzzlepiece";
        sheet.onCancel = ^{
            // Cancel keeps the downloaded payload on the pinned result
            // for the next attempt; only the pin is released.
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        };
        sheet.onConfirm = ^{
            [weakSelf startInstallForItem:item info:info];
        };
        LCUpdaterPresentConfirmSheet(controller, sheet);
    };
    // Hui 2026-12-17: download first, confirm after, then replace.
    // Direct/.deb payloads already arrived with the update check;
    // GitHub downloads now (verified) before the sheet appears.
    if (!item.isSelfPlugin && [source.kind isEqualToString:@"github"] && !info.downloadedData.length) {
        UIViewController *wait = LCUpdaterMakeTweakDownloadCard(item.displayName, info.version, LCLocalized(@"Downloading and verifying…"));
        if (!LCUpdaterBeginWaitingOperation(
                LCUpdaterFileGuardKey(item.relativePath), wait)) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [self showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
            return;
        }
        LCUpdaterPresentWaitingAlert(self, wait, ^{
            [[LCUpdaterTweakManager sharedManager] prepareUpdateForItem:item updateInfo:info
                                                             completion:^(BOOL prepared, NSString *message) {
                LCUpdaterDismissWaitingAlert(wait, ^{
                    if (!prepared) {
                        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
                        [weakSelf showFailureMessage:message ?: LCLocalized(@"Download Failed")];
                        return;
                    }
                    presentSheet();
                });
            }];
        }, ^{
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [weakSelf showFailureMessage:LCLocalized(@"Download Failed")];
        });
        return;
    }
    presentSheet();
}
- (void)startInstallForItem:(LCUpdaterTweakItem *)item info:(LCUpdaterTweakUpdateInfo *)info {
    UIViewController *wait = LCUpdaterMakeTweakDownloadCard(item.displayName, info.version, LCLocalized(@"Downloading, verifying and re-signing…"));
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFileGuardKey(item.relativePath), wait)) {
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        [self showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterTweakManager sharedManager] installUpdateForItem:item updateInfo:info completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            // Release the pin regardless of controller lifetime (#7): the
            // install is done, so the extraction dir may be reclaimed now.
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            [[LCUpdaterUI sharedUI] refreshBadgeAfterInstall];
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller reload];
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(controller, message)) {
                        LCLogDebug(@"Restart prompt not shown (host busy) after tweak update: %@", message);
                    }
                    return;
                }
                if (success) {
                    LCUpdaterShowToastOnController(controller,
                        message.length ? message
                            : LCLocalized(@"Update Complete"),
                        LCUpdaterToastStyleSuccess);
                } else {
                    UIAlertController *result = [UIAlertController alertControllerWithTitle:LCLocalized(@"Update Failed")
                                                                                    message:message
                                                                             preferredStyle:UIAlertControllerStyleAlert];
                    [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                    LCUpdaterPresentResult(controller, result);
                }
            });
        }];
    }, ^{
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        [weakSelf showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
- (void)importFromFileTapped {
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    for (NSString *extension in @[@"dylib", @"deb", @"framework"]) {
        UTType *type = [UTType typeWithFilenameExtension:extension];
        if (type) {
            [types addObject:type];
        }
    }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:types asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = YES;
    LCUpdaterPresentFromHost(self, picker);
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *url in urls) {
        [self importLocalFile:url];
    }
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
}
// 1.5.15: imports used to finish silently — a freshly imported global
// tweak just sat there until the user happened to restart, with nothing
// saying so. Mirror the update-install result: global tweaks get the
// restart prompt (with a real 立即重启), folder tweaks get a plain note.
- (void)showImportFinishedForItems:(NSArray<LCUpdaterTweakItem *> *)items {
    NSString *line = nil;
    if (items.count == 1) {
        line = LCLocalizedFormat(@"Imported %@ and signed it.", items.firstObject.displayName);
    } else {
        line = LCLocalizedFormat(@"Tweaks imported and signed: %lu", (unsigned long)items.count);
    }
    [self showRestartPromptForItems:items title:LCLocalized(@"Imported") line:line];
}
// 1.5.15: shared by imports and toggles — one prompt per page session.
// A restart pending from the first change covers later ones, and a
// second prompt would stack on the first.
// 1.5.16: "restart needed" and "takes effect next launch" are tracked
// separately. A folder-tweak import used to consume the single restart
// flag even though it needs no restart, so the next global import got no
// prompt at all. Each flag is also only set once its alert was really
// presented. The folder note is NOT suppressed by an earlier restart
// prompt — it is also the "import succeeded" confirmation.
- (void)showRestartPromptForItems:(NSArray<LCUpdaterTweakItem *> *)items title:(NSString *)title line:(NSString *)line {
    if (items.count == 0) {
        return;
    }
    BOOL needsRestart = NO;
    for (LCUpdaterTweakItem *item in items) {
        if (item.isGlobal) {
            needsRestart = YES;
            break;
        }
    }
    // Once per multi-file import batch, not once per page
    // session: a later toggle/import after the prompt was
    // dismissed must prompt again. The global prompt
    // dedupe still prevents stacking while one is up.
    BOOL importBatchActive =
        _localImportInFlight || _pendingLocalImports.count > 0;
    if (needsRestart) {
        if (_didShowRestartPrompt && importBatchActive) {
            return;
        }
        if (LCUpdaterShowRestartPrompt(self, LCUpdaterJoinSentences(line, LCLocalized(@"Restart LiveContainer to take effect.")))) {
            _didShowRestartPrompt = YES;
        }
        return;
    }
    if (_didShowNextLaunchNote && importBatchActive) {
        return;
    }
    // Short single-line toast (Hui 2026-12-27): result only,
    // no takes-effect tail truncating the pill.
    LCUpdaterShowToastOnController(self, line,
        LCUpdaterToastStyleSuccess);
    _didShowNextLaunchNote = YES;
}
/// Ends the current local import (releases its folder guard) and
/// drains the next queued pick on the next runloop turn, so this
/// file's result presentation is not raced by the next file.
/// Every local-import path — duplicate card included — finishes
/// through here exactly once: the queue is held until the card
/// is resolved and any replace it started has completed, so two
/// duplicates can never stack racing cards and a queued file can
/// never import underneath an open card (which used to make
/// Replace fail its guard and drop the file).
- (void)finishLocalImportWithGuardHolder:(nullable NSObject *)guardHolder {
    if (guardHolder) {
        LCUpdaterEndWaitingOperation(guardHolder);
    }
    _localImportInFlight = NO;
    if (_pendingLocalImports.count) {
        NSURL *next = _pendingLocalImports.firstObject;
        [_pendingLocalImports removeObjectAtIndex:0];
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf importLocalFile:next];
        });
    } else {
        // Batch drained: next pick/toggle prompts again.
        _didShowRestartPrompt = NO;
        _didShowNextLaunchNote = NO;
    }
}
/// Whole-file import read off-main with a hard cap
/// (.deb 272 MB = the deb parser's own limit; .dylib
/// 256 MB = its member limit). Chunked so a file that
/// grows past the cap mid-read aborts instead of OOMing;
/// the old dataWithContentsOfURL: froze the UI on big
/// picks. Completion on main: (nil, YES) = too large,
/// (nil/empty, NO) = unreadable.
static void LCUpdaterReadImportFile(NSURL *url, BOOL isDeb,
    void (^completion)(NSData *data, BOOL tooLarge)) {
    NSUInteger cap = (isDeb ? 272 : 256) * 1024 * 1024;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *data = nil;
        BOOL tooLarge = NO;
        @try {
            NSFileHandle *handle =
                [NSFileHandle fileHandleForReadingFromURL:url
                                                    error:nil];
            if (handle) {
                NSMutableData *buffer =
                    [NSMutableData dataWithCapacity:1024 * 1024];
                while (YES) {
                    NSData *chunk =
                        [handle readDataOfLength:1024 * 1024];
                    if (!chunk.length) {
                        break;
                    }
                    if (buffer.length + chunk.length > cap) {
                        tooLarge = YES;
                        buffer = nil;
                        break;
                    }
                    [buffer appendData:chunk];
                }
                [handle closeFile];
                data = buffer;
            }
        } @catch (__unused NSException *exception) {
            data = nil;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(data, tooLarge);
        });
    });
}
- (void)importLocalFile:(NSURL *)url {
    __weak typeof(self) weakSelf = self;
    // Multi-file picks run strictly one at a time, duplicate
    // cards included: _localImportInFlight is held from the
    // moment a file starts until its card (if any) is resolved
    // and its import/replace completes.
    if (_localImportInFlight) {
        if (!_pendingLocalImports) {
            _pendingLocalImports = [NSMutableArray array];
        }
        [_pendingLocalImports addObject:url];
        return;
    }
    _localImportInFlight = YES;
    // Ask the destination before reading or writing
    // anything (per file in a multi-file pick). Cancel
    // leaves no residue and drains the next queued pick.
    LCUpdaterPresentInstallFolderPicker(self,
        url.lastPathComponent, ^(NSString *folder) {
        LCUpdaterTweaksViewController *host = weakSelf;
        if (!folder) {
            [host finishLocalImportWithGuardHolder:nil];
            return;
        }
        [host importLocalFile:url intoFolder:folder];
    });
}
- (void)importLocalFile:(NSURL *)url intoFolder:(NSString *)importFolder {
    __weak typeof(self) weakSelf = self;
    // No waiting card on this path, but the import writes into
    // the chosen folder: hold its folder guard on a token
    // holder from the start (card included) so a concurrent
    // install/rollback/sign cannot race it, and Replace cannot
    // lose the guard to a queued pick. Only a foreign operation
    // holding the destination reports busy.
    NSObject *guardHolder = [[NSObject alloc] init];
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFolderGuardKey(importFolder), guardHolder)) {
        [self showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        [self finishLocalImportWithGuardHolder:nil];
        return;
    }
    __block BOOL importFinished = NO;
    void (^finish)(void) = ^{
        if (importFinished) { return; }
        importFinished = YES;
        // Release the guard even when the page is gone:
        // finishLocalImport on a nil weakSelf used to
        // strand the folder guard until process restart.
        LCUpdaterEndWaitingOperation(guardHolder);
        [weakSelf finishLocalImportWithGuardHolder:nil];
    };
    void (^proceedImport)(void) = ^{
    // .deb: inner names are unknown until extraction, so prepare
    // a plan first; a matched existing copy (inner name, or a
    // renamed copy bound to a same-named .deb asset) gets the
    // duplicate/conflict card before anything is installed.
    if ([url.path.lowercaseString hasSuffix:@".deb"]) {
        NSString *folder = importFolder;
        LCUpdaterReadImportFile(url, YES,
            ^(NSData *data, BOOL tooLarge) {
        LCUpdaterTweaksViewController *host = weakSelf;
        if (!data.length) {
            [host showErrorMessage:LCLocalized(tooLarge
                ? @"This file is too large to import."
                : @"Could not read this file.")];
            finish();
            return;
        }
        LCUpdaterDispatchImportWork(^{
        [[LCUpdaterTweakManager sharedManager]
            prepareDebData:data
                intoFolder:folder
                targetItem:nil
                    source:nil
                   version:nil
               assetSHA256:nil
                 assetName:url.lastPathComponent
                completion:^(LCUpdaterDebImportPlan *plan,
                             NSError *planError) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                [plan discard];
                LCUpdaterEndWaitingOperation(guardHolder);
                return;
            }
            if (!plan) {
                [controller showError:planError];
                finish();
                return;
            }
            void (^install)(BOOL) = ^(BOOL deleteDisabled) {
                LCUpdaterDispatchImportWork(^{
                [[LCUpdaterTweakManager sharedManager]
                    installDebPlan:plan
              deleteDisabledCopies:deleteDisabled
                        completion:^(NSArray<LCUpdaterTweakItem *> *items,
                                     NSError *error) {
                    LCUpdaterTweaksViewController *page = weakSelf;
                    if (!page) {
                        finish();
                        return;
                    }
                    [page reload];
                    if (items.count == 0) {
                        [page showError:error];
                    } else if (error) {
                        [page showError:error];
                    } else {
                        LCUpdaterNotifyHaptic(YES);
                        [page showImportFinishedForItems:items];
                    }
                    finish();
                }];
                });
            };
            if (!plan.hasExistingCopies) {
                install(NO);
                return;
            }
            [controller showDebDuplicateCardForPlan:plan
                                            replace:install
                                           resolved:^{
                [plan discard];
                finish();
            }];
        }];
        });
        });
        return;
    }
    LCUpdaterDispatchImportWork(^{
    [[LCUpdaterTweakManager sharedManager] importLocalFileAtURL:url intoFolder:importFolder completion:^(NSArray<LCUpdaterTweakItem *> *items, __unused NSString *kind, NSError *error) {
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            finish();
            return;
        }
        [controller reload];
        if (items.count == 0) {
            [controller showError:error];
        } else if (error) {
            // Imported, but signing failed: surface the warning.
            [controller showError:error];
        } else {
            LCUpdaterNotifyHaptic(YES);
            [controller showImportFinishedForItems:items];
        }
        // Drain the next pick only after this result is
        // queued, so cards stay in pick order.
        finish();
    }];
    });
    };
    // Duplicate .dylib: offer enable/check/replace instead of
    // the exists-error (or an enabled twin beside a disabled
    // copy), replacing the actual matched copy. The scan
    // runs off-main; the folder guard + import queue are
    // held across it, exactly as across the card.
    if ([url.path.lowercaseString hasSuffix:@".dylib"]) {
        [self existingCopiesForAssetName:url.lastPathComponent
                                    repo:nil
                                inFolder:importFolder
                              completion:^(
            LCUpdaterTweakItem *enabled,
            LCUpdaterTweakItem *disabled) {
            LCUpdaterTweaksViewController *host = weakSelf;
            if (!host) {
                finish();
                return;
            }
            if (!enabled && !disabled) {
                proceedImport();
                return;
            }
            LCUpdaterTweakItem *target = enabled ?: disabled;
            LCUpdaterTweakItem *conflict = enabled ? disabled : nil;
            [host showDuplicateImportCardForAssetName:url.lastPathComponent
                                              enabled:enabled
                                             disabled:disabled
                                              replace:^{
                [weakSelf replaceLocalFile:url
                                targetItem:target
                      conflictDisabledItem:conflict
                               guardHolder:guardHolder];
            } bind:nil resolved:finish];
        }];
        return;
    }
    proceedImport();
}
- (void)replaceLocalFile:(NSURL *)url
              targetItem:(LCUpdaterTweakItem *)targetItem
    conflictDisabledItem:(nullable LCUpdaterTweakItem *)conflictDisabledItem
             guardHolder:(NSObject *)guardHolder {
    __weak typeof(self) weakSelf = self;
    LCUpdaterReadImportFile(url, NO,
        ^(NSData *data, BOOL tooLarge) {
    LCUpdaterTweaksViewController *host = weakSelf;
    if (!data.length) {
        [host showErrorMessage:LCLocalized(tooLarge
            ? @"This file is too large to import."
            : @"Could not read this file.")];
        if (host) {
            [host finishLocalImportWithGuardHolder:guardHolder];
        } else {
            LCUpdaterEndWaitingOperation(guardHolder);
        }
        return;
    }
    // Local replace: no known source, so the bound registry
    // entry (if any) gets the new payload SHA, never a version.
    LCUpdaterDispatchImportWork(^{
    [[LCUpdaterTweakManager sharedManager]
        replaceDylibData:data
              targetItem:targetItem
    conflictDisabledItem:conflictDisabledItem
                  source:nil
                 version:nil
                  sha256:nil
              completion:^(LCUpdaterTweakItem *item, NSError *error) {
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            LCUpdaterEndWaitingOperation(guardHolder);
            return;
        }
        [controller reload];
        if (!item) {
            [controller showError:error];
        } else {
            LCUpdaterNotifyHaptic(YES);
            [controller showImportFinishedForItems:@[item]];
        }
        [controller finishLocalImportWithGuardHolder:guardHolder];
    }];
    });
    });
}
/// Duplicate/conflict card for a prepared .deb plan, shown after
/// extraction (inner names unknown before download) and before
/// anything installs — the same explicit handling for GitHub,
/// URL and local .deb imports. `replace` receives whether the
/// disabled conflict copies should be deleted first; `resolved`
/// runs for Cancel / Check for Updates (the caller discards the
/// plan and releases its guard/queue there).
- (void)showDebDuplicateCardForPlan:(LCUpdaterDebImportPlan *)plan
                            replace:(void (^)(BOOL deleteDisabledCopies))replace
                           resolved:(nullable void (^)(void))resolved {
    NSArray<NSString *> *names = plan.existingDisplayNames;
    // Enabled duplicates (same folder or cross-scope:
    // global/ vs per-app) are deleted together with the
    // disabled conflict copies on the destructive choice,
    // and the manager refuses a replace-only install
    // while they exist. The card must say so and must not
    // offer the replace-only dead end.
    NSArray<LCUpdaterTweakItem *> *duplicates =
        plan.duplicateEnabledItems;
    BOOL hasDuplicates = duplicates.count > 0;
    BOOL hasDisabledConflicts =
        plan.conflictDisabledItems.count > 0;
    NSString *message = nil;
    if (hasDuplicates) {
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        for (LCUpdaterTweakItem *duplicate in duplicates) {
            if (![paths containsObject:duplicate.relativePath]) {
                [paths addObject:duplicate.relativePath];
            }
        }
        NSString *pathList =
            [paths componentsJoinedByString:@", "];
        message = hasDisabledConflicts
            ? LCLocalizedFormat(
                  @"%@ is already imported. Enabled copies at %@ and disabled copies would be deleted, otherwise the same tweak would load twice. Delete the copies and install?",
                  names.firstObject ?: pathList, pathList)
            : LCLocalizedFormat(
                  @"%@ is already imported. An enabled copy at %@ would load the same tweak twice if this file is installed. Delete the enabled copy and install?",
                  names.firstObject ?: pathList, pathList);
    } else if (names.count == 1) {
        message = plan.hasConflictPair
            ? LCLocalizedFormat(
                  @"%@ is already imported, with both enabled and disabled copies. Replace the enabled copy?",
                  names.firstObject)
            : LCLocalizedFormat(
                  @"%@ is already imported. Replace it with the new file?",
                  names.firstObject);
    } else {
        message = plan.hasConflictPair
            ? LCLocalizedFormat(
                  @"%lu tweaks are already imported, including enabled and disabled copies. Replace the enabled copies?",
                  (unsigned long)names.count)
            : LCLocalizedFormat(
                  @"%lu tweaks are already imported. Replace them with the new file?",
                  (unsigned long)names.count);
    }
    UIAlertController *card = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Already Imported")
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    LCUpdaterTweakItem *single = plan.existingItems.count == 1
        ? plan.existingItems.firstObject : nil;
    if (single && single.isEnabled &&
        [[LCUpdaterTweakManager sharedManager]
            sourceForRelativePath:single.relativePath]) {
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Check for Updates")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            if (resolved) { resolved(); }
            [weakSelf checkUpdateForItem:single];
        }]];
    }
    if (!hasDuplicates) {
        [card addAction:[UIAlertAction
            actionWithTitle:plan.hasConflictPair
                ? LCLocalized(@"Replace Enabled Copy")
                : LCLocalized(@"Replace")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            replace(NO);
        }]];
    }
    if (hasDuplicates || hasDisabledConflicts) {
        NSString *deleteTitle = hasDuplicates
            ? (hasDisabledConflicts
                   ? LCLocalized(@"Delete Copies and Replace")
                   : LCLocalized(@"Delete Enabled Copy and Replace"))
            : LCLocalized(@"Delete Disabled Copy and Replace");
        [card addAction:[UIAlertAction
            actionWithTitle:deleteTitle
                      style:UIAlertActionStyleDestructive
                    handler:^(__unused UIAlertAction *action) {
            replace(YES);
        }]];
    }
    [card addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:^(__unused UIAlertAction *action) {
        if (resolved) { resolved(); }
    }]];
    // Swipe-dismiss runs no action: resolve like Cancel
    // or the caller's queue/guard wedges (sibling of M10).
    LCUpdaterResolveOnInteractiveDismiss(card, ^{
        if (resolved) { resolved(); }
    });
    // A card dropped after the presentation deadline must
    // also resolve: the queue/guard otherwise wedges for
    // the page's life (route-C M10, four-card sweep).
    LCUpdaterPresentResultWithHandlers(self, card, nil, ^{
        if (resolved) { resolved(); }
    });
}
- (void)importFromURLTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Import from URL")
                                                                   message:LCLocalized(@"Paste a download link for a .dylib, .deb, or .ipa.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"https://…/Tweak.dylib";
        textField.keyboardType = UIKeyboardTypeURL;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Import") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = LCSafeURL(text, nil);
        // 1.5.14: a GitHub repo link is not a file link — a direct
        // .dylib/.deb URL still imports as before; anything else that
        // parses as owner/repo goes to the repo import instead of
        // failing with "只支持 .dylib 和 .deb 链接。".
        if (url && ([url.path.lowercaseString hasSuffix:@".dylib"] || [url.path.lowercaseString hasSuffix:@".deb"])) {
            [weakSelf importFromURLGuarded:url];
            return;
        }
        // An .ipa/.tipa link is an app, not a tweak: route to
        // the direct IPA download flow (its own scheme gate
        // refuses file/other schemes with a clear notice).
        if (url && LCUpdaterDirectIPAURLLooksLikeIPA(url)) {
            LCUpdaterTweaksViewController *host = weakSelf;
            if (host) {
                LCUpdaterPresentDirectIPADownload(host, url);
            }
            return;
        }
        NSString *owner = nil, *repo = nil;
        if ([LCGitHubRepo parseInput:text owner:&owner repo:&repo]) {
            [weakSelf importFromGitHubRepo:[NSString stringWithFormat:@"%@/%@", owner, repo]];
            return;
        }
        if (!url) {
            [weakSelf showNoticeMessage:LCLocalized(@"That is not a valid URL.")];
            return;
        }
        [weakSelf importFromURLGuarded:url];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
/// Conflict-warning card before a recommended/search install
/// routes into the existing GitHub import flow. UIAlertController
/// is the unified card dialog in this codebase (macro to
/// LCUpdaterCardAlertController in LCUpdaterUIInternal.h), so
/// this matches every other confirmation. Cancel does nothing;
/// Install proceeds to importFromGitHubRepo: unchanged, with
/// its own asset choice, duplicate handling and confirmation.
- (void)confirmInstallRecommendedRepo:(NSString *)repo
                                 name:(NSString *)name {
    // Name the exact repo on the card: title + first
    // line, so confirming never installs an unnamed
    // source (search results share this card).
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObjects:
        repo ?: @"",
        LCLocalized(@"Tweaks can conflict with each other and may cause crashes. Install one at a time and test."),
        nil];
    if ([name isEqualToString:@"LCUpdateChecker"]) {
        [lines addObject:LCLocalized(@"LCUpdateChecker and LCAppUpdater both check for updates and may conflict.")];
    } else if ([name isEqualToString:@"LCGridLayout"] ||
               [name isEqualToString:@"LCSwitcher"] ||
               [name isEqualToString:@"LCFloatingMenu"]) {
        [lines addObject:LCLocalized(@"UI tweaks such as LCGridLayout, LCSwitcher and LCFloatingMenu may conflict with each other.")];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:name.length
            ? LCLocalizedFormat(@"Install %@?", name)
            : LCLocalized(@"Install Tweak?")
                         message:[lines componentsJoinedByString:@"\n\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Install")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf importFromGitHubRepo:repo];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
- (void)runGitHubTweakSearchWithInput:(NSString *)input {
    if (_searchingGitHubTweaks) {
        return;
    }
    _searchingGitHubTweaks = YES;
    UIViewController *wait = LCUpdaterMakeWaitingCard(
        LCLocalized(@"Search GitHub"), LCLocalized(@"Searching GitHub…"));
    if (!LCUpdaterBeginWaitingOperation(@"tweak-search-github", wait)) {
        _searchingGitHubTweaks = NO;
        [self showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterService sharedService]
            searchGitHubTweakCandidatesForInput:input
                                     completion:^(
                NSArray<LCUpdaterGitHubCandidate *> *found,
                NSError *error) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                LCUpdaterDismissWaitingAlert(wait, nil);
                return;
            }
            controller->_searchingGitHubTweaks = NO;
            // Dedupe against the curated list above.
            NSMutableSet<NSString *> *curated =
                [NSMutableSet set];
            for (NSDictionary *entry in
                 LCUpdaterRecommendedTweaks()) {
                [curated addObject:
                    [entry[@"repo"] lowercaseString]];
            }
            NSMutableArray<LCUpdaterGitHubCandidate *> *candidates =
                [NSMutableArray array];
            for (LCUpdaterGitHubCandidate *candidate in found) {
                if (![curated containsObject:
                        candidate.fullName.lowercaseString]) {
                    [candidates addObject:candidate];
                }
            }
            LCUpdaterDismissWaitingAlert(wait, ^{
                if (error) {
                    UIAlertController *alert = [UIAlertController
                        alertControllerWithTitle:LCLocalized(@"GitHub Search Failed")
                                         message:LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Unknown Error")
                                  preferredStyle:UIAlertControllerStyleAlert];
                    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                                              style:UIAlertActionStyleDefault
                                                            handler:nil]];
                    LCUpdaterPresentResult(controller, alert);
                    return;
                }
                if (candidates.count == 0) {
                    LCUpdaterShowToastOnController(controller,
                        LCLocalized(@"No tweak found. Paste owner/repo or check Recommended."),
                        LCUpdaterToastStyleInfo);
                    return;
                }
                // Static cache keyed by locale (main only:
                // search completion presents on main).
                static NSDateFormatter *formatter;
                static NSString *formatterLocaleID;
                NSString *localeID = [NSString stringWithFormat:@"%@|%@",
                    [NSLocale currentLocale].localeIdentifier,
                    [NSTimeZone localTimeZone].name];
                if (!formatter ||
                    ![formatterLocaleID isEqualToString:localeID]) {
                    formatter = [[NSDateFormatter alloc] init];
                    formatter.dateStyle =
                        NSDateFormatterMediumStyle;
                    formatter.timeStyle = NSDateFormatterNoStyle;
                    formatterLocaleID = localeID;
                }
                NSMutableArray<NSString *> *titles =
                    [NSMutableArray array];
                for (LCUpdaterGitHubCandidate *candidate in candidates) {
                    NSMutableArray<NSString *> *lines =
                        [NSMutableArray arrayWithObject:candidate.fullName];
                    if (candidate.repoDescription.length) {
                        [lines addObject:candidate.repoDescription];
                    }
                    NSMutableArray<NSString *> *meta =
                        [NSMutableArray array];
                    [meta addObject:[NSString stringWithFormat:
                        @"★ %ld", (long)candidate.stars]];
                    if (candidate.pushedAt) {
                        [meta addObject:LCLocalizedFormat(
                            @"Updated %@",
                            [formatter stringFromDate:
                                candidate.pushedAt])];
                    }
                    if (candidate.reasons &
                        LCUpdaterGitHubCandidateReasonHasTweak) {
                        [meta addObject:
                            LCLocalized(@"Tweak in Releases")];
                    }
                    [lines addObject:
                        [meta componentsJoinedByString:@" · "]];
                    [titles addObject:[lines componentsJoinedByString:@"\n"]];
                }
                LCUpdaterPushChoiceWhenFree(controller,
                    LCLocalized(@"Search GitHub"), titles,
                    ^(NSInteger index) {
                        LCUpdaterTweaksViewController *host = weakSelf;
                        if (host && index >= 0 &&
                            index < (NSInteger)candidates.count) {
                            LCUpdaterGitHubCandidate *candidate =
                                candidates[(NSUInteger)index];
                            [host confirmInstallRecommendedRepo:candidate.fullName
                                                           name:candidate.repo];
                        }
                    });
            });
        }];
    }, ^{
        // Waiting card never presented: work did not start.
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (controller) {
            controller->_searchingGitHubTweaks = NO;
            [controller showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        }
    });
}
/// Merged Search / Import from GitHub entry (Hui
/// 2026-12-28: the two rows duplicated each other). One
/// prompt, two modes: owner/repo or a GitHub link imports
/// directly (apps and tweaks detected automatically);
/// anything else is a search keyword, empty browses. Both
/// modes end in the unified GitHub import, which asks the
/// install folder before downloading.
- (void)importFromGitHubTapped {
    if (_searchingGitHubTweaks) {
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Search / Import from GitHub")
        message:LCLocalized(@"Keyword to search, or owner/repo / GitHub link to import directly. Leave empty to browse.")
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"LiveContainer tweak / owner/repo";
        textField.keyboardType = UIKeyboardTypeDefault;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Next") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *owner = nil, *repo = nil;
        if ([LCGitHubRepo parseInput:text owner:&owner repo:&repo]) {
            [weakSelf importFromGitHubRepo:[NSString stringWithFormat:@"%@/%@", owner, repo]];
            return;
        }
        [weakSelf runGitHubTweakSearchWithInput:text];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
- (void)importFromGitHubRepo:(NSString *)repo {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Importing"), LCLocalized(@"Fetching releases…"));
    if (!LCUpdaterBeginWaitingOperation(
            [NSString stringWithFormat:@"tweak-import-repo:%@", repo], wait)) {
        [self showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterSelfUpdate sharedUpdater] fetchTweakAssetNamesForRepo:repo
            completion:^(NSArray<NSString *> *names,
                         LCUpdaterRepoAssetOptions assets, NSError *error) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                LCUpdaterDismissWaitingAlert(wait, nil);
                return;
            }
            LCUpdaterDismissWaitingAlert(wait, ^{
                if (error || !names) {
                    [controller showError:error];
                    return;
                }
                // Unified import (Issue #30): the same entry
                // serves app and tweak repos; assets decide.
                switch (LCUpdaterRepoImportRouteForAssets(assets)) {
                    case LCUpdaterRepoImportRouteTweak:
                        [controller proceedTweakImportNames:names repo:repo];
                        break;
                    case LCUpdaterRepoImportRouteAppSource:
                    case LCUpdaterRepoImportRouteChoice:
                        [controller showRepoRouteCardForRepo:repo
                                                       names:names
                                                      assets:assets];
                        break;
                    case LCUpdaterRepoImportRouteGuidance:
                        [controller showErrorMessage:LCLocalized(
                            @"This repository has no .ipa, .dylib, or .deb file in its recent releases, so there is nothing to import yet.")];
                        break;
                }
            });
        }];
    }, ^{
        // Waiting card never presented: work did not start.
        [weakSelf showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
/// Existing copies of an asset about to be imported into this
/// folder, detected BEFORE any download: a .dylib asset matches
/// by file name, and any asset (incl. .deb, whose inner names
/// are unknown pre-download) matches an item already bound to
/// this repo + asset. Returns enabled/disabled copies via the
/// out params; either may be nil.
+ (void)existingCopiesInItems:(NSArray<LCUpdaterTweakItem *> *)items
                    assetName:(NSString *)assetName
                         repo:(nullable NSString *)repo
                      enabled:(LCUpdaterTweakItem **)enabledOut
                     disabled:(LCUpdaterTweakItem **)disabledOut {
    LCUpdaterTweakItem *enabled = nil;
    LCUpdaterTweakItem *disabled = nil;
    BOOL dylibAsset = [assetName.lowercaseString hasSuffix:@".dylib"];
    for (LCUpdaterTweakItem *item in items) {
        if (item.isFolder || item.isFramework || item.isTweakLoader) {
            continue;
        }
        BOOL match = dylibAsset &&
            [item.displayName caseInsensitiveCompare:assetName] == NSOrderedSame;
        if (!match && repo.length) {
            LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager]
                sourceForRelativePath:item.relativePath];
            // Bound match needs the asset (or file name) to
            // agree: a repo can hold several tweaks, and a
            // sibling bound without an asset name must not
            // block importing a different one.
            // Length checks: nil caseInsensitiveCompare:
            // returns NSOrderedSame, so a repo/asset-less
            // binding wildcard-matched every import (M1).
            match = [source.kind isEqualToString:@"github"] &&
                source.repo.length &&
                [source.repo caseInsensitiveCompare:repo] == NSOrderedSame &&
                ((source.assetName.length &&
                  [source.assetName caseInsensitiveCompare:assetName] == NSOrderedSame) ||
                 [item.displayName caseInsensitiveCompare:assetName] == NSOrderedSame);
        }
        if (!match) {
            continue;
        }
        // Root scan on new LC merges global/ items with
        // root strays: prefer the loaded global copy
        // over a same-name root stray, like the manager.
        BOOL itemIsGlobal =
            LCUpdaterRelativePathIsInGlobalFolder(
                item.relativePath);
        if (item.isEnabled) {
            if (!enabled || (itemIsGlobal &&
                !LCUpdaterRelativePathIsInGlobalFolder(
                    enabled.relativePath))) {
                enabled = item;
            }
        } else {
            if (!disabled || (itemIsGlobal &&
                !LCUpdaterRelativePathIsInGlobalFolder(
                    disabled.relativePath))) {
                disabled = item;
            }
        }
    }
    // A renamed bound copy may be one half of a conflict pair
    // whose other half matches neither the asset name nor the
    // binding: include the same-display twin so the card names
    // the pair and Replace targets the enabled copy.
    LCUpdaterTweakItem *matched = enabled ?: disabled;
    if (matched && (!enabled || !disabled)) {
        for (LCUpdaterTweakItem *item in items) {
            if (item.isFolder || item.isFramework ||
                item.isTweakLoader ||
                [item.displayName caseInsensitiveCompare:
                    matched.displayName] != NSOrderedSame ||
                // m10: the twin must share the matched
                // copy's scope (global/ vs root stray), or
                // the pair splices two different copies.
                LCUpdaterRelativePathIsInGlobalFolder(
                    item.relativePath) !=
                    LCUpdaterRelativePathIsInGlobalFolder(
                        matched.relativePath)) {
                continue;
            }
            if (item.isEnabled) {
                enabled = enabled ?: item;
            } else {
                disabled = disabled ?: item;
            }
        }
    }
    // m10: same scope-pairing rule as the manager — a
    // root-stray enabled copy and a global disabled
    // namesake are not one conflict pair.
    if (enabled && disabled &&
        LCUpdaterRelativePathIsInGlobalFolder(
            enabled.relativePath) !=
            LCUpdaterRelativePathIsInGlobalFolder(
                disabled.relativePath)) {
        disabled = nil;
    }
    if (enabledOut) { *enabledOut = enabled; }
    if (disabledOut) { *disabledOut = disabled; }
}
/// Async duplicate check: the root/folder scan ran on
/// main at every import tap (and once per asset in the
/// multi-asset picker). Scan + match off-main, completion
/// on main. Tap entry points drop a second check while
/// one runs so cards cannot stack; internal callers that
/// hold a queue/guard (local import) always complete.
- (void)existingCopiesForAssetName:(NSString *)assetName
                              repo:(nullable NSString *)repo
                          inFolder:(nullable NSString *)folder
                        completion:(void (^)(LCUpdaterTweakItem *enabled,
                                             LCUpdaterTweakItem *disabled))completion {
    _existingCopiesCheckInFlight = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Global (root on old LC, global/ on new) scans
        // the merged root set, so an unmigrated root stray
        // still counts as the duplicate it is; any other
        // chosen folder scans only itself.
        NSArray<LCUpdaterTweakItem *> *items =
            (folder.length &&
             !LCUpdaterIsGlobalTweakFolderName(folder))
            ? [[LCUpdaterTweakManager sharedManager]
                  scanFolderItems:folder]
            : [[LCUpdaterTweakManager sharedManager] scanRootItems];
        LCUpdaterTweakItem *enabled = nil;
        LCUpdaterTweakItem *disabled = nil;
        [LCUpdaterTweaksViewController
            existingCopiesInItems:items
                        assetName:assetName
                             repo:repo
                          enabled:&enabled
                         disabled:&disabled];
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (controller) {
                controller->_existingCopiesCheckInFlight = NO;
            }
            if (completion) {
                completion(enabled, disabled);
            }
        });
    });
}
/// Duplicate-import card, shown pre-download instead of the old
/// download-then-"already exists" dead end. `replace` runs the
/// import replacing the actual matched copy (enabled copy in a
/// conflict pair — Replace is offered there too, not only
/// Delete Disabled Copy); `bind` (may be nil) opens the source
/// editor for the existing copy. `resolved` runs for every
/// terminal action except Replace (whose completion owns it),
/// so a caller holding a queue/guard — local multi-file picks —
/// releases it exactly once, after the card is answered.
- (void)showDuplicateImportCardForAssetName:(NSString *)assetName
                                    enabled:(nullable LCUpdaterTweakItem *)enabled
                                   disabled:(nullable LCUpdaterTweakItem *)disabled
                                    replace:(void (^)(void))replace
                                       bind:(nullable void (^)(LCUpdaterTweakItem *))bind
                                   resolved:(nullable void (^)(void))resolved {
    LCUpdaterTweakItem *primary = enabled ?: disabled;
    LCUpdaterTweakSource *enabledSource = enabled
        ? [[LCUpdaterTweakManager sharedManager]
              sourceForRelativePath:enabled.relativePath] : nil;
    LCUpdaterTweakSource *disabledSource = disabled
        ? [[LCUpdaterTweakManager sharedManager]
              sourceForRelativePath:disabled.relativePath] : nil;
    // Check-for-updates only makes sense on the enabled copy: an
    // update installed onto the disabled half of a pair would
    // leave the live copy stale. A binding on the disabled copy
    // still counts as bound (Replace transfers it to the enabled
    // copy), so no duplicate Save-source offer either.
    LCUpdaterDuplicateImportAction action =
        LCUpdaterDuplicateImportActionForState(
            enabled != nil, disabled != nil,
            enabledSource != nil || disabledSource != nil);
    // Self copy: Replace/Enable/Delete/Bind are all
    // refused by the manager (official source fixed),
    // so offering them was a dead end — on the GitHub
    // route only after the download (route-C m24).
    // Check for Updates + Cancel are the real options.
    BOOL primaryIsSelf = enabled.isSelfPlugin ||
        disabled.isSelfPlugin;
    NSString *message = nil;
    switch (action) {
        case LCUpdaterDuplicateImportCheckUpdate:
            message = enabledSource
                ? LCLocalizedFormat(
                      @"%@ is already imported. Check for updates instead of importing it again?",
                      primary.displayName)
                : LCLocalizedFormat(
                      @"%@ is already imported. Replace it with the new file?",
                      primary.displayName);
            break;
        case LCUpdaterDuplicateImportBindSource:
            message = LCLocalizedFormat(
                @"%@ is already imported, but has no update source. Save one, or replace the file?",
                primary.displayName);
            break;
        case LCUpdaterDuplicateImportEnableExisting:
            message = LCLocalizedFormat(
                @"%@ is already imported but disabled. Enable it, or replace it with the new file?",
                primary.displayName);
            break;
        case LCUpdaterDuplicateImportConflictPair:
            message = LCLocalizedFormat(
                @"%@ is already imported, with both enabled and disabled copies. Replace the enabled copy?",
                primary.displayName);
            break;
        case LCUpdaterDuplicateImportProceed:
            if (!primaryIsSelf) {
                replace();
                return;
            }
            message = LCLocalized(@"Official Source");
            break;
    }
    if (primaryIsSelf) {
        message = enabledSource
            ? LCLocalizedFormat(
                  @"%@ is already imported. Check for updates instead of importing it again?",
                  primary.displayName)
            : LCLocalized(@"Official Source");
    }
    UIAlertController *card = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Already Imported")
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    if (!primaryIsSelf &&
        action == LCUpdaterDuplicateImportEnableExisting) {
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Enable")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            void (^enableExisting)(void) = ^{
                // Rename off-main, like the toggle; resolved
                // (queue/guard release) runs after it lands.
                dispatch_async(
                    dispatch_get_global_queue(
                        QOS_CLASS_USER_INITIATED, 0), ^{
                    NSError *error = nil;
                    BOOL enabledOK =
                        [[LCUpdaterTweakManager sharedManager]
                            setItem:disabled enabled:YES error:&error];
                    dispatch_async(dispatch_get_main_queue(), ^{
                        LCUpdaterTweaksViewController *controller =
                            weakSelf;
                        if (resolved) { resolved(); }
                        if (!controller) {
                            return;
                        }
                        if (enabledOK) {
                            LCUpdaterNotifyHaptic(YES);
                            [controller reload];
                            [controller
                                showImportFinishedForItems:@[disabled]];
                        } else {
                            [controller showError:error];
                        }
                    });
                });
            };
            // Same conflict precheck as the toggle: enabling
            // this copy may collide with another enabled tweak.
            // Cancel still resolves the duplicate card exactly
            // once (e.g. discards a prepared .deb plan). The
            // scan reads every enabled tweak, so off-main.
            dispatch_async(
                dispatch_get_global_queue(
                    QOS_CLASS_USER_INITIATED, 0), ^{
                NSArray<LCUpdaterTweakConflict *> *conflicts =
                    LCUpdaterConflictsForEnablingItems(@[disabled]);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (conflicts.count && weakSelf) {
                        LCUpdaterConfirmEnableDespiteConflicts(
                            weakSelf, conflicts, enableExisting, ^{
                            if (resolved) { resolved(); }
                        });
                        return;
                    }
                    enableExisting();
                });
            });
        }]];
    }
    if (enabledSource) {
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Check for Updates")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            if (resolved) { resolved(); }
            [weakSelf checkUpdateForItem:enabled];
        }]];
    }
    if (!primaryIsSelf && !enabledSource && !disabledSource &&
        bind &&
        action != LCUpdaterDuplicateImportEnableExisting) {
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Save Update Source")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            if (resolved) { resolved(); }
            bind(primary);
        }]];
    }
    if (!primaryIsSelf) {
        [card addAction:[UIAlertAction
            actionWithTitle:action == LCUpdaterDuplicateImportConflictPair
                ? LCLocalized(@"Replace Enabled Copy")
                : LCLocalized(@"Replace")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            replace();
        }]];
    }
    if (!primaryIsSelf &&
        action == LCUpdaterDuplicateImportConflictPair) {
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Delete Disabled Copy")
                      style:UIAlertActionStyleDestructive
                    handler:^(__unused UIAlertAction *action) {
            dispatch_async(
                dispatch_get_global_queue(
                    QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *error = nil;
                BOOL deleted = [[LCUpdaterTweakManager sharedManager]
                    deleteItem:disabled error:&error];
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterTweaksViewController *controller =
                        weakSelf;
                    if (resolved) { resolved(); }
                    if (!controller) {
                        return;
                    }
                    if (deleted) {
                        LCUpdaterNotifyHaptic(YES);
                        [controller reload];
                    } else {
                        [controller showError:error];
                    }
                });
            });
        }]];
    }
    [card addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:^(__unused UIAlertAction *action) {
        if (resolved) { resolved(); }
    }]];
    LCUpdaterResolveOnInteractiveDismiss(card, ^{
        if (resolved) { resolved(); }
    });
    LCUpdaterPresentResultWithHandlers(self, card, nil, ^{
        if (resolved) { resolved(); }
    });
}
- (void)proceedTweakImportNames:(NSArray<NSString *> *)names repo:(NSString *)repo {
    if (_existingCopiesCheckInFlight) {
        return;
    }
    // Ask the destination before the asset download (and
    // before the duplicate check, which must look in the
    // chosen folder). Cancel downloads nothing. Every
    // GitHub route — recommended, search, repo/URL entry,
    // unified hand-off — funnels through here.
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentInstallFolderPicker(self, repo,
        ^(NSString *folder) {
        LCUpdaterTweaksViewController *host = weakSelf;
        if (!folder || !host) {
            return;
        }
        if (names.count == 1) {
            [host importGitHubAssetGuarded:names.firstObject
                                      repo:repo intoFolder:folder];
            return;
        }
        [host pickGitHubAsset:names repo:repo intoFolder:folder];
    });
}
/// Pre-download duplicate check for a GitHub asset: an already-
/// imported copy offers check-update / bind / enable / replace
/// instead of downloading and then failing.
- (void)importGitHubAssetGuarded:(NSString *)assetName
                            repo:(NSString *)repo
                      intoFolder:(NSString *)folder {
    if (_existingCopiesCheckInFlight) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self existingCopiesForAssetName:assetName
                                repo:repo
                            inFolder:folder
                          completion:^(
        LCUpdaterTweakItem *enabled,
        LCUpdaterTweakItem *disabled) {
        LCUpdaterTweaksViewController *host = weakSelf;
        if (!host) {
            return;
        }
        if (!enabled && !disabled) {
            [host importGitHubAsset:assetName repo:repo replaceExisting:NO
                         targetItem:nil conflictDisabledItem:nil
                         intoFolder:folder];
            return;
        }
        LCUpdaterTweakItem *target = enabled ?: disabled;
        LCUpdaterTweakItem *conflict = enabled ? disabled : nil;
        [host showDuplicateImportCardForAssetName:assetName
                                          enabled:enabled
                                         disabled:disabled
                                          replace:^{
            // Duplicate replace stays in place, no second ask.
            [weakSelf importGitHubAsset:assetName repo:repo replaceExisting:YES
                             targetItem:target conflictDisabledItem:conflict
                             intoFolder:folder];
        } bind:^(LCUpdaterTweakItem *item) {
            [weakSelf openSourceEditorForItems:@[item]
                                    presetKind:@"github"
                                     presetURL:nil
                                    presetRepo:repo
                               presetAssetName:assetName
                                 presetVersion:nil
                          afterEditorDismissed:nil];
        } resolved:nil];
    }];
}
/// Cross-route / both-assets card: the user came here to
/// import a tweak, so Import as Tweak leads when tweak assets
/// exist; an .ipa-only repo offers Add as App Source instead
/// of the old no-.dylib dead end.
- (void)showRepoRouteCardForRepo:(NSString *)repo
                           names:(NSArray<NSString *> *)names
                          assets:(LCUpdaterRepoAssetOptions)assets {
    BOOL hasTweak = (assets & LCUpdaterRepoAssetTweak) != 0;
    NSString *message = hasTweak
        ? LCLocalizedFormat(
              @"%@ has both .ipa and tweak (.dylib/.deb) files in its releases. Import the tweak, or add it as an app source?", repo)
        : LCLocalizedFormat(
              @"%@ has .ipa files but no tweak (.dylib/.deb) files in its recent releases. Add it as an app source?", repo);
    UIAlertController *card = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Import from GitHub Repo")
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    if (hasTweak) {
        [card addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Import as Tweak")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            [weakSelf proceedTweakImportNames:names repo:repo];
        }]];
    }
    [card addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Add as App Source")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        [weakSelf addRepoAsAppSource:repo];
    }]];
    [card addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                             style:UIAlertActionStyleCancel
                                           handler:nil]];
    LCUpdaterPresentResult(self, card);
}
- (void)addRepoAsAppSource:(NSString *)repo {
    NSError *error = [[LCUpdaterService sharedService]
        addGitHubRepoFromInput:repo];
    // Already added (code 5) is the desired end state, not a
    // failure: refresh and land on Sources either way.
    if (error && error.code != 5) {
        [self showError:error];
        return;
    }
    LCUpdaterNotifyHaptic(YES);
    LCUpdaterRefreshAfterSourceChange();
    LCUpdaterPluginContainer(self).selectedIndex = 1; // Sources
}
- (void)pickGitHubAsset:(NSArray<NSString *> *)names
                   repo:(NSString *)repo
             intoFolder:(NSString *)folder {
    if (_existingCopiesCheckInFlight) {
        return;
    }
    _existingCopiesCheckInFlight = YES;
    __weak typeof(self) weakSelf = self;
    // Mark assets already in this folder, so the duplicate
    // state is visible before choosing (the guard card then
    // offers check-update / enable / replace). One scan
    // for every asset, off-main: this used to rescan the
    // root once per asset on the tap.
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<LCUpdaterTweakItem *> *items =
            (folder.length &&
             !LCUpdaterIsGlobalTweakFolderName(folder))
            ? [[LCUpdaterTweakManager sharedManager]
                  scanFolderItems:folder]
            : [[LCUpdaterTweakManager sharedManager] scanRootItems];
        NSMutableArray<NSNumber *> *imported =
            [NSMutableArray arrayWithCapacity:names.count];
        for (NSString *name in names) {
            LCUpdaterTweakItem *enabled = nil;
            LCUpdaterTweakItem *disabled = nil;
            [LCUpdaterTweaksViewController
                existingCopiesInItems:items
                            assetName:name
                                 repo:repo
                              enabled:&enabled
                             disabled:&disabled];
            [imported addObject:@(enabled != nil || disabled != nil)];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweaksViewController *host = weakSelf;
            if (!host) {
                return;
            }
            host->_existingCopiesCheckInFlight = NO;
            NSMutableArray<NSString *> *titles =
                [NSMutableArray arrayWithCapacity:names.count];
            for (NSUInteger i = 0; i < names.count; i++) {
                [titles addObject:imported[i].boolValue
                    ? [NSString stringWithFormat:@"%@ · %@", names[i],
                          LCLocalized(@"Imported")]
                    : names[i]];
            }
            LCUpdaterPushChoiceWhenFree(host, LCLocalized(@"Choose Asset"), titles, ^(NSInteger index) {
                if (index < 0 || index >= (NSInteger)names.count) {
                    return;
                }
                [weakSelf importGitHubAssetGuarded:names[(NSUInteger)index]
                                              repo:repo intoFolder:folder];
            });
        });
    });
}
- (void)importGitHubAsset:(NSString *)assetName
                     repo:(NSString *)repo
          replaceExisting:(BOOL)replaceExisting
               targetItem:(nullable LCUpdaterTweakItem *)targetItem
     conflictDisabledItem:(nullable LCUpdaterTweakItem *)conflictDisabledItem
               intoFolder:(NSString *)folder {
    UIViewController *wait = LCUpdaterMakeTweakDownloadCard(assetName, nil, LCLocalized(@"Downloading…"));
    // The chosen install folder threads through to every
    // intoFolder below and takes the folder guard
    // (conflicts with an install/rollback/sign touching
    // the same destination). Replace targets ignore it
    // and stay in place.
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFolderGuardKey(folder), wait)) {
        [self showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterSelfUpdate sharedUpdater] fetchLatestReleaseForRepo:repo
                                                             assetName:assetName
                                                    preferredAssetName:nil
                                                      installedVersion:nil
                                                            completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
            LCUpdaterTweaksViewController *controller = weakSelf;
            if (!controller) {
                LCUpdaterDismissWaitingAlert(wait, nil);
                return;
            }
            if (error || !info) {
                LCUpdaterDismissWaitingAlert(wait, ^{
                    [controller showError:error];
                });
                return;
            }
            NSURL *assetURL = info.apiAssetURL ?: info.browserDownloadURL;
            if (!assetURL) {
                LCUpdaterDismissWaitingAlert(wait, ^{
                    [controller showErrorMessage:LCLocalized(@"No usable tweak Release was found.")];
                });
                return;
            }
            // Same URL/Accept choice as the tweak-update install
            // (Tweaks.m): the api.github.com asset URL needs
            // application/octet-stream, the browser download URL does not.
            NSString *accept = info.apiAssetURL ? @"application/octet-stream" : @"*/*";
            [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:assetURL accept:accept completion:^(NSData *data, NSInteger status, NSError *downloadError) {
                // downloadDataFromURL calls back on a background queue.
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterTweaksViewController *controller = weakSelf;
                    if (!controller) {
                        LCUpdaterDismissWaitingAlert(wait, nil);
                        return;
                    }
                    if (downloadError) {
                        LCUpdaterDismissWaitingAlert(wait, ^{
                            [controller showError:downloadError];
                        });
                        return;
                    }
                    if (status >= 400 || !data.length) {
                        LCUpdaterDismissWaitingAlert(wait, ^{
                            [controller showFailureMessage:LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status)];
                        });
                        return;
                    }
                    // .dylib assets import as one file; .deb
                    // assets extract to one or more. Both then
                    // share the save-source offer below, which
                    // binds every extracted dylib with one prompt.
                    void (^finishImport)(NSArray<LCUpdaterTweakItem *> *,
                                         NSError *) =
                    ^(NSArray<LCUpdaterTweakItem *> *items,
                      NSError *importError) {
                        LCUpdaterDismissWaitingAlert(wait, ^{
                            LCUpdaterTweaksViewController *controller = weakSelf;
                            if (!controller) {
                                return;
                            }
                            [controller reload];
                            if (items.count == 0) {
                                [controller showError:importError];
                                return;
                            }
                            // 1.5.15: the restart prompt runs after the
                            // save-source flow, so binding the source is
                            // never lost to an immediate restart.
                            // 1.5.16: a signing failure still offers the
                            // source, but only after the error alert is
                            // dismissed — presenting both in the same
                            // runloop used to drop the offer silently,
                            // since UIKit allows one presented VC at a
                            // time.
                            __weak LCUpdaterTweaksViewController *weakController = controller;
                            void (^offer)(BOOL) = ^(BOOL showFinished) {
                                [weakController offerSaveGitHubSourceForItems:items repo:repo assetName:assetName version:info.version completion:showFinished ? ^{
                                    [weakController showImportFinishedForItems:items];
                                } : nil];
                            };
                            if (importError) {
                                [controller showError:importError completion:^{
                                    offer(NO);
                                }];
                                return;
                            }
                            LCUpdaterNotifyHaptic(YES);
                            offer(YES);
                        });
                    };
                    LCUpdaterTweakSource *knownSource =
                        [LCUpdaterTweakSource sourceWithKind:@"github"];
                    knownSource.repo = repo;
                    knownSource.assetName = assetName;
                    if ([assetName.lowercaseString hasSuffix:@".deb"]) {
                        // Prepare first: a bound copy (renamed
                        // included) is the replace target, and an
                        // unbound same-named copy — undetectable
                        // before download — gets the duplicate /
                        // conflict card instead of a silent
                        // replace. A pre-download card already
                        // authorized this replace, so it installs
                        // straight away.
                        LCUpdaterDispatchImportWork(^{
                        [[LCUpdaterTweakManager sharedManager]
                            prepareDebData:data
                                intoFolder:folder
                                targetItem:targetItem
                                    source:knownSource
                                   version:info.version
                               assetSHA256:info.assetSHA256
                                 assetName:assetName
                                completion:^(LCUpdaterDebImportPlan *plan,
                                             NSError *planError) {
                            LCUpdaterTweaksViewController *page = weakSelf;
                            if (!plan) {
                                finishImport(nil, planError);
                                return;
                            }
                            void (^install)(BOOL) =
                                ^(BOOL deleteDisabled) {
                                LCUpdaterDispatchImportWork(^{
                                [[LCUpdaterTweakManager sharedManager]
                                    installDebPlan:plan
                              deleteDisabledCopies:deleteDisabled
                                        completion:finishImport];
                                });
                            };
                            // replaceExisting authorized
                            // replacing the matched copy, not
                            // deleting enabled duplicates in
                            // another scope: those still get
                            // the card (install(NO) would be
                            // refused by the manager anyway).
                            if ((replaceExisting &&
                                 plan.duplicateEnabledItems.count == 0) ||
                                !plan.hasExistingCopies || !page) {
                                install(NO);
                                return;
                            }
                            // Hand the folder guard from the waiting
                            // card to a holder while the duplicate
                            // card is up, so nothing races the
                            // pending replace.
                            NSObject *guardHolder = [[NSObject alloc] init];
                            LCUpdaterEndWaitingOperation(wait);
                            if (!LCUpdaterBeginWaitingOperation(
                                    LCUpdaterFolderGuardKey(folder),
                                    guardHolder)) {
                                [plan discard];
                                LCUpdaterDismissWaitingAlert(wait, ^{
                                    [page showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
                                });
                                return;
                            }
                            LCUpdaterDismissWaitingAlert(wait, ^{
                                [page showDebDuplicateCardForPlan:plan
                                    replace:^(BOOL deleteDisabled) {
                                    LCUpdaterDispatchImportWork(^{
                                    [[LCUpdaterTweakManager sharedManager]
                                        installDebPlan:plan
                                  deleteDisabledCopies:deleteDisabled
                                            completion:^(NSArray<LCUpdaterTweakItem *> *items,
                                                         NSError *importError) {
                                        LCUpdaterEndWaitingOperation(guardHolder);
                                        finishImport(items, importError);
                                    }];
                                    });
                                } resolved:^{
                                    [plan discard];
                                    LCUpdaterEndWaitingOperation(guardHolder);
                                    [page reload];
                                }];
                            });
                        }];
                        });
                    } else if (replaceExisting) {
                        // Replace the actual matched copy (renamed
                        // bound tweak included), preserving its
                        // filename/state, and record this Release
                        // in its registry entry.
                        LCUpdaterTweakItem *target = targetItem;
                        LCUpdaterTweakItem *conflict = conflictDisabledItem;
                        void (^replaceOrImport)(
                            LCUpdaterTweakItem *,
                            LCUpdaterTweakItem *) = ^(
                            LCUpdaterTweakItem *resolvedTarget,
                            LCUpdaterTweakItem *resolvedConflict) {
                        if (resolvedTarget) {
                            LCUpdaterDispatchImportWork(^{
                            [[LCUpdaterTweakManager sharedManager]
                                replaceDylibData:data
                                      targetItem:resolvedTarget
                            conflictDisabledItem:resolvedConflict
                                          source:knownSource
                                         version:info.version
                                          sha256:info.assetSHA256
                                      completion:^(LCUpdaterTweakItem *item, NSError *importError) {
                                finishImport(item ? @[item] : nil, importError);
                            }];
                            });
                        } else {
                            LCUpdaterDispatchImportWork(^{
                            [[LCUpdaterTweakManager sharedManager] importDylibData:data fileName:assetName intoFolder:folder completion:^(LCUpdaterTweakItem *item, NSError *importError) {
                                finishImport(item ? @[item] : nil, importError);
                            }];
                            });
                        }
                        };
                        if (target) {
                            replaceOrImport(target, conflict);
                        } else {
                            [controller existingCopiesForAssetName:assetName
                                                              repo:repo
                                                          inFolder:folder
                                                        completion:^(
                                LCUpdaterTweakItem *enabled,
                                LCUpdaterTweakItem *disabled) {
                                replaceOrImport(enabled ?: disabled,
                                                enabled ? disabled : nil);
                            }];
                        }
                    } else {
                        LCUpdaterDispatchImportWork(^{
                        [[LCUpdaterTweakManager sharedManager] importDylibData:data fileName:assetName intoFolder:folder completion:^(LCUpdaterTweakItem *item, NSError *importError) {
                            finishImport(item ? @[item] : nil, importError);
                        }];
                        });
                    }
                });
            }];
        }];
    }, ^{
        // Waiting card never presented: work did not start.
        [weakSelf showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
/// One save-source prompt for the whole import: a multi-dylib
/// .deb binds every extracted dylib, not just the first.
/// Items that already have a source are left as they are.
- (void)offerSaveGitHubSourceForItems:(NSArray<LCUpdaterTweakItem *> *)items repo:(NSString *)repo assetName:(NSString *)assetName version:(NSString *)version completion:(nullable void (^)(void))completion {
    NSMutableArray<LCUpdaterTweakItem *> *unbound = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in items ?: @[]) {
        if (![[LCUpdaterTweakManager sharedManager]
                sourceForRelativePath:item.relativePath]) {
            [unbound addObject:item];
        }
    }
    if (unbound.count == 0) {
        if (completion) {
            completion();
        }
        return;
    }
    NSString *message = unbound.count == 1
        ? LCLocalizedFormat(@"Save an update source for %@? You can then check for updates directly.", unbound.firstObject.displayName)
        : LCLocalizedFormat(@"Save an update source for %lu tweaks? You can then check for updates directly.", (unsigned long)unbound.count);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Save Update Source?")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Not Now") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        if (completion) {
            completion();
        }
    }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Save") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf openSourceEditorForItems:unbound presetKind:@"github" presetURL:nil presetRepo:repo presetAssetName:assetName presetVersion:version afterEditorDismissed:completion];
    }]];
    LCUpdaterResolveOnInteractiveDismiss(alert, ^{
        if (completion) { completion(); }
    });
    LCUpdaterPresentResultWithHandlers(self, alert, nil, ^{
        if (completion) { completion(); }
    });
}
/// Pre-download duplicate check for a direct .dylib URL (the
/// file name is known from the link). A .deb link's inner names
/// are unknown until extraction, so its duplicate/conflict card
/// runs on the prepared plan after download (importFromURL:).
- (void)importFromURLGuarded:(NSURL *)url {
    if (_existingCopiesCheckInFlight) {
        return;
    }
    // Ask the destination before any download; the
    // duplicate check then looks in the chosen folder.
    // Cancel downloads nothing.
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentInstallFolderPicker(self,
        url.lastPathComponent, ^(NSString *folder) {
        LCUpdaterTweaksViewController *host = weakSelf;
        if (!folder || !host) {
            return;
        }
        if (![url.path.lowercaseString hasSuffix:@".dylib"]) {
            [host importFromURL:url replaceExisting:NO
                     targetItem:nil conflictDisabledItem:nil
                     intoFolder:folder];
            return;
        }
        [host importFromURL:url intoFolder:folder];
    });
}
- (void)importFromURL:(NSURL *)url intoFolder:(NSString *)folder {
    NSString *fileName = url.lastPathComponent;
    __weak typeof(self) weakSelf = self;
    [self existingCopiesForAssetName:fileName
                                repo:nil
                            inFolder:folder
                          completion:^(
        LCUpdaterTweakItem *enabled,
        LCUpdaterTweakItem *disabled) {
        LCUpdaterTweaksViewController *host = weakSelf;
        if (!host) {
            return;
        }
        if (!enabled && !disabled) {
            [host importFromURL:url replaceExisting:NO
                     targetItem:nil conflictDisabledItem:nil
                     intoFolder:folder];
            return;
        }
        LCUpdaterTweakItem *target = enabled ?: disabled;
        LCUpdaterTweakItem *conflict = enabled ? disabled : nil;
        [host showDuplicateImportCardForAssetName:fileName
                                          enabled:enabled
                                         disabled:disabled
                                          replace:^{
            // Duplicate replace stays in place, no second ask.
            [weakSelf importFromURL:url replaceExisting:YES
                         targetItem:target conflictDisabledItem:conflict
                         intoFolder:folder];
        } bind:^(LCUpdaterTweakItem *item) {
            [weakSelf openSourceEditorForItems:@[item]
                                    presetKind:@"direct"
                                     presetURL:url.absoluteString
                                    presetRepo:nil
                               presetAssetName:nil
                                 presetVersion:nil
                          afterEditorDismissed:nil];
        } resolved:nil];
    }];
}
- (void)importFromURL:(NSURL *)url
      replaceExisting:(BOOL)replaceExisting
           targetItem:(nullable LCUpdaterTweakItem *)targetItem
 conflictDisabledItem:(nullable LCUpdaterTweakItem *)conflictDisabledItem
           intoFolder:(NSString *)folder {
    UIViewController *wait = LCUpdaterMakeTweakDownloadCard(url.lastPathComponent, nil, LCLocalized(@"Downloading…"));
    // Chosen install folder: threads to intoFolder and
    // the folder guard (see importGitHubAsset). Replace
    // targets stay in place.
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFolderGuardKey(folder), wait)) {
        [self showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        void (^finishImport)(NSArray<LCUpdaterTweakItem *> *,
                             NSString *, NSError *) =
        ^(NSArray<LCUpdaterTweakItem *> *items,
          NSString *kind, NSError *error) {
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller reload];
                if (items.count == 0) {
                    [controller showError:error];
                    return;
                }
                // 1.5.15: same as the GitHub import — the restart prompt
                // runs after the save-source flow.
                // 1.5.16: on a signing failure, show the error first and
                // offer the source from its dismissal; two presentations
                // in one runloop lose the second one.
                __weak LCUpdaterTweaksViewController *weakController = controller;
                if (error) {
                    [controller showError:error completion:^{
                        if (kind.length) {
                            [weakController offerSaveSourceForItems:items kind:kind urlString:url.absoluteString completion:nil];
                        }
                    }];
                    return;
                }
                LCUpdaterNotifyHaptic(YES);
                void (^afterOffer)(void) = ^{
                    [weakController showImportFinishedForItems:items];
                };
                if (kind.length) {
                    [controller offerSaveSourceForItems:items kind:kind urlString:url.absoluteString completion:afterOffer];
                } else {
                    afterOffer();
                }
            });
        };
        if ([url.path.lowercaseString hasSuffix:@".deb"]) {
            // Download here so the prepared plan can show the
            // duplicate/conflict card before installing — inner
            // names (and a renamed copy bound to this .deb) are
            // only known after extraction.
            [[LCUpdaterSelfUpdate sharedUpdater]
                downloadDataFromURL:url accept:@"*/*"
                         completion:^(NSData *data, NSInteger status,
                                      NSError *downloadError) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterTweaksViewController *controller = weakSelf;
                    if (!controller) {
                        LCUpdaterDismissWaitingAlert(wait, nil);
                        return;
                    }
                    if (downloadError || status >= 400 || !data.length) {
                        finishImport(nil, @"deb",
                            downloadError ?: [NSError
                                errorWithDomain:@"LCAppUpdater.Tweaks"
                                           code:1
                                       userInfo:@{NSLocalizedDescriptionKey:
                                           LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status)}]);
                        return;
                    }
                    LCUpdaterTweakSource *knownSource =
                        [LCUpdaterTweakSource sourceWithKind:@"deb"];
                    knownSource.urlString = url.absoluteString;
                    LCUpdaterDispatchImportWork(^{
                    [[LCUpdaterTweakManager sharedManager]
                        prepareDebData:data
                            intoFolder:folder
                            targetItem:targetItem
                                source:knownSource
                               version:nil
                           assetSHA256:nil
                             assetName:url.lastPathComponent
                            completion:^(LCUpdaterDebImportPlan *plan,
                                         NSError *planError) {
                        LCUpdaterTweaksViewController *page = weakSelf;
                        if (!plan) {
                            finishImport(nil, @"deb", planError);
                            return;
                        }
                        if (!plan.hasExistingCopies || !page) {
                            LCUpdaterDispatchImportWork(^{
                            [[LCUpdaterTweakManager sharedManager]
                                installDebPlan:plan
                          deleteDisabledCopies:NO
                                    completion:^(NSArray<LCUpdaterTweakItem *> *items,
                                                 NSError *error) {
                                finishImport(items, @"deb", error);
                            }];
                            });
                            return;
                        }
                        NSObject *guardHolder = [[NSObject alloc] init];
                        LCUpdaterEndWaitingOperation(wait);
                        if (!LCUpdaterBeginWaitingOperation(
                                LCUpdaterFolderGuardKey(folder),
                                guardHolder)) {
                            [plan discard];
                            LCUpdaterDismissWaitingAlert(wait, ^{
                                [page showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
                            });
                            return;
                        }
                        LCUpdaterDismissWaitingAlert(wait, ^{
                            [page showDebDuplicateCardForPlan:plan
                                replace:^(BOOL deleteDisabled) {
                                LCUpdaterDispatchImportWork(^{
                                [[LCUpdaterTweakManager sharedManager]
                                    installDebPlan:plan
                              deleteDisabledCopies:deleteDisabled
                                        completion:^(NSArray<LCUpdaterTweakItem *> *items,
                                                     NSError *error) {
                                    LCUpdaterEndWaitingOperation(guardHolder);
                                    finishImport(items, @"deb", error);
                                }];
                                });
                            } resolved:^{
                                [plan discard];
                                LCUpdaterEndWaitingOperation(guardHolder);
                                [page reload];
                            }];
                        });
                    }];
                    });
                });
            }];
            return;
        }
        [[LCUpdaterTweakManager sharedManager] importFromURL:url intoFolder:folder targetItem:targetItem replaceExisting:replaceExisting completion:^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
            finishImport(items, kind, error);
        }];
    }, ^{
        // Waiting card never presented: work did not start.
        [weakSelf showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
- (void)offerSaveSourceForItems:(NSArray<LCUpdaterTweakItem *> *)items kind:(NSString *)kind urlString:(NSString *)urlString completion:(nullable void (^)(void))completion {
    NSMutableArray<LCUpdaterTweakItem *> *unbound = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in items ?: @[]) {
        if (![[LCUpdaterTweakManager sharedManager]
                sourceForRelativePath:item.relativePath]) {
            [unbound addObject:item];
        }
    }
    if (unbound.count == 0) {
        if (completion) {
            completion();
        }
        return;
    }
    NSString *message = unbound.count == 1
        ? LCLocalizedFormat(@"Save an update source for %@? You can then check for updates directly.", unbound.firstObject.displayName)
        : LCLocalizedFormat(@"Save an update source for %lu tweaks? You can then check for updates directly.", (unsigned long)unbound.count);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Save Update Source?")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Not Now") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        if (completion) {
            completion();
        }
    }]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Save") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf openSourceEditorForItems:unbound presetKind:kind presetURL:urlString presetRepo:nil presetAssetName:nil presetVersion:nil afterEditorDismissed:completion];
    }]];
    LCUpdaterResolveOnInteractiveDismiss(alert, ^{
        if (completion) { completion(); }
    });
    LCUpdaterPresentResultWithHandlers(self, alert, nil, ^{
        if (completion) { completion(); }
    });
}
- (void)openSourceEditorForItems:(NSArray<LCUpdaterTweakItem *> *)items presetKind:(NSString *)kind presetURL:(NSString *)url presetRepo:(NSString *)repo presetAssetName:(NSString *)assetName presetVersion:(NSString *)version afterEditorDismissed:(nullable void (^)(void))afterDismissed {
    // #34: the plugin's own official source is fixed; never offer
    // the editor for it (duplicate-import bind included).
    NSMutableArray<LCUpdaterTweakItem *> *editable =
        [NSMutableArray array];
    for (LCUpdaterTweakItem *candidate in items) {
        if (!candidate.isSelfPlugin) {
            [editable addObject:candidate];
        }
    }
    items = editable;
    LCUpdaterTweakItem *item = items.firstObject;
    if (!item) {
        if (afterDismissed) {
            afterDismissed();
        }
        return;
    }
    LCUpdaterTweakSourceViewController *page = [[LCUpdaterTweakSourceViewController alloc] initWithItem:item presetKind:kind presetURL:url presetRepo:repo];
    page.presetInstalledVersion = version;
    page.presetAssetName = assetName;
    page.additionalItems = items.count > 1
        ? [items subarrayWithRange:NSMakeRange(1, items.count - 1)] : nil;
    page.onDismissed = afterDismissed;
    __weak typeof(self) weakSelf = self;
    page.onSaved = ^{
        LCUpdaterTweaksViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        // The cached result belongs to the old source; drop it now (the
        // re-check below replaces it) so the action sheet can never
        // offer the old source's bytes. Every bound sibling re-checks.
        for (LCUpdaterTweakItem *bound in items) {
            [controller discardUpdateResultForItem:bound];
        }
        [controller reload];
        for (LCUpdaterTweakItem *bound in items) {
            [controller checkUpdateForItem:bound];
        }
    };
    page.modalPresentationStyle = UIModalPresentationPageSheet;
    LCUpdaterPresentResult(self, page);
}
- (void)signAllTapped {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Signing"), LCLocalized(@"Signing tweaks in this folder…"));
    NSString *folder = _folder;
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFolderGuardKey(folder), wait)) {
        [self showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterTweakManager sharedManager] signAllInFolder:folder completion:^(BOOL success, NSString *message) {
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweaksViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                if (success) {
                    LCUpdaterShowToastOnController(controller,
                        message.length ? message
                            : LCLocalized(@"Signing Complete"),
                        LCUpdaterToastStyleSuccess);
                } else {
                    UIAlertController *result = [UIAlertController alertControllerWithTitle:LCLocalized(@"Signing Failed")
                                                                                    message:message
                                                                             preferredStyle:UIAlertControllerStyleAlert];
                    [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                    LCUpdaterPresentResult(controller, result);
                }
            });
        }];
    }, ^{
        // Waiting card never presented: work did not start.
        [weakSelf showNoticeMessage:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}
@end

/// Unified GitHub import hand-off (Issue #30): land on the
/// Tweaks tab root — imports from other pages go to the global
/// folder, never into whichever per-app folder was last open —
/// then open the same flow the Tweaks + menu opens, prefilled
/// with the repo the user already entered when there is one.
/// Programmatic tab selection does not fire the tab delegate's
/// pop-to-root, so pop here; the import itself starts on the
/// next runloop turn, after the switch settles.
void LCUpdaterOpenTweakGitHubImport(id<LCUpdaterPageContainer> tabs,
                                           NSString *repo) {
    if (!tabs || tabs.viewControllers.count <= 2) {
        LCLogDebug(@"Unified GitHub import: no Tweaks tab to open");
        return;
    }
    tabs.selectedIndex = 2; // Tweaks
    UINavigationController *nav =
        [tabs.selectedViewController isKindOfClass:[UINavigationController class]]
            ? (UINavigationController *)tabs.selectedViewController : nil;
    if (!nav) {
        return;
    }
    [nav popToRootViewControllerAnimated:NO];
    UIViewController *root = nav.viewControllers.firstObject;
    if (![root isKindOfClass:[LCUpdaterTweaksViewController class]]) {
        return;
    }
    LCUpdaterTweaksViewController *tweaks =
        (LCUpdaterTweaksViewController *)root;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (repo.length) {
            [tweaks importFromGitHubRepo:repo];
        } else {
            [tweaks importFromGitHubTapped];
        }
    });
}

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageSectionKind) {
    LCUpdaterTweakManageSectionUpdates = 0,
    LCUpdaterTweakManageSectionSource,
    LCUpdaterTweakManageSectionGitHub,
    LCUpdaterTweakManageSectionInfo,
    LCUpdaterTweakManageSectionMore,
    LCUpdaterTweakManageSectionActions,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageUpdateRow) {
    LCUpdaterTweakManageUpdateAction = 0,
    LCUpdaterTweakManageUpdateCheck,
    LCUpdaterTweakManageUpdateReinstall,
    LCUpdaterTweakManageUpdateFollow,
    LCUpdaterTweakManageUpdateIgnore,
    LCUpdaterTweakManageUpdateRollback,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageSourceRow) {
    LCUpdaterTweakManageSourceStatus = 0,
    LCUpdaterTweakManageSourceAction,
    LCUpdaterTweakManageSourceSearchGitHub,
    LCUpdaterTweakManageSourceUnlink,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageInfoRow) {
    LCUpdaterTweakManageInfoEnableSwitch = 0,
    LCUpdaterTweakManageInfoVersion,
    LCUpdaterTweakManageInfoSize,
    LCUpdaterTweakManageInfoModified,
    LCUpdaterTweakManageInfoState,
    LCUpdaterTweakManageInfoFolderCount,
};

typedef NS_ENUM(NSInteger, LCUpdaterTweakManageActionRow) {
    LCUpdaterTweakManageActionMove = 0,
    LCUpdaterTweakManageActionRename,
    LCUpdaterTweakManageActionDelete,
};

static NSString *LCUpdaterTweakSourceKindName(LCUpdaterTweakSource *source) {
    if (!source) {
        return nil;
    }
    if ([source.kind isEqualToString:@"github"]) {
        return @"GitHub";
    }
    if ([source.kind isEqualToString:@"direct"]) {
        return LCLocalized(@"Direct URL");
    }
    if ([source.kind isEqualToString:@"deb"]) {
        return @".deb";
    }
    return LCLocalized(@"Unknown update source type.");
}

NSString *LCUpdaterTweakSourceDescription(LCUpdaterTweakSource *source) {
    if (!source) {
        return LCLocalized(@"No update source");
    }
    NSString *kind = LCUpdaterTweakSourceKindName(source);
    if ([source.kind isEqualToString:@"github"]) {
        NSString *repo = source.repo.length ? source.repo : LCLocalized(@"Unknown");
        return source.assetName.length
            ? [NSString stringWithFormat:@"%@ · %@ · %@", kind, repo, source.assetName]
            : [NSString stringWithFormat:@"%@ · %@", kind, repo];
    }
    NSString *url = source.urlString.length ? source.urlString : LCLocalized(@"Unknown");
    return [NSString stringWithFormat:@"%@ · %@", kind, url];
}

UIImage *LCUpdaterTweakSymbol(LCUpdaterTweakItem *item) {
    NSString *name = @"puzzlepiece";
    if (item.isFolder) {
        name = @"folder.fill";
    } else if (item.isTweakLoader) {
        name = @"gearshape.2.fill";
    } else if (item.isFramework) {
        name = @"shippingbox.fill";
    }
    UIImage *image = [UIImage systemImageNamed:name];
    return image ?: [UIImage systemImageNamed:@"puzzlepiece"];
}

static UIView *LCMakeTweakSummaryHeader(CGFloat width,
                                        LCUpdaterTweakItem *item,
                                        LCUpdaterTweakSource *source,
                                        LCUpdaterTweakUpdateInfo *updateInfo,
                                        NSUInteger folderCount) {
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor clearColor];
    card.layer.cornerRadius = 0;
    card.layer.cornerCurve = kCACornerCurveContinuous;

    // Same header tile as the app summary card and the
    // recommended-tweak detail: 48pt colored tile (the
    // list row's deterministic color for this tweak),
    // white filled glyph centered. The old 42pt blue
    // glyph on tertiary fill matched neither.
    NSString *cleanedName = nil;
    LCUpdaterTweakDisplayParts(item.displayName,
                               &cleanedName, nil);
    UIView *icon = [[UIView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.backgroundColor = item.isFolder
        ? LCUpdaterAccentColor()
        : LCUpdaterTweakTileColor(cleanedName);
    icon.layer.cornerRadius = 12;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    NSString *glyphName = item.isFolder ? @"folder.fill"
        : item.isTweakLoader ? @"gearshape.2.fill"
        : item.isFramework ? @"shippingbox.fill"
                           : @"puzzlepiece.fill";
    UIImageView *glyph = [[UIImageView alloc]
        initWithImage:[UIImage systemImageNamed:glyphName]];
    glyph.translatesAutoresizingMaskIntoConstraints = NO;
    glyph.contentMode = UIViewContentModeScaleAspectFit;
    glyph.tintColor = [UIColor whiteColor];
    [icon addSubview:glyph];

    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = [UIFont systemFontOfSize:28 weight:UIFontWeightHeavy];
    title.textColor = LCUpdaterInkColor();
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = item.displayName;

    UILabel *path = [[UILabel alloc] init];
    path.translatesAutoresizingMaskIntoConstraints = NO;
    path.font = LCScaledMono(12, UIFontWeightRegular);
    path.textColor = LCUpdaterSecondaryTextColor();
    path.numberOfLines = 2;
    path.lineBreakMode = NSLineBreakByTruncatingMiddle;
    path.adjustsFontForContentSizeCategory = YES;
    path.text = item.relativePath;

    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(12, UIFontWeightSemibold);
    status.adjustsFontForContentSizeCategory = YES;
    status.numberOfLines = 2;
    if (item.isFolder) {
        status.text = LCLocalizedFormat(@"Tweaks: %lu", (unsigned long)folderCount);
        status.textColor = LCUpdaterSecondaryTextColor();
    } else if (item.isTweakLoader) {
        status.text = LCLocalized(@"Built into LiveContainer");
        status.textColor = LCUpdaterSecondaryTextColor();
    } else if (!item.isEnabled) {
        status.text = LCLocalized(@"Disabled");
        status.textColor = LCUpdaterTileOrangeColor();
    } else if (updateInfo.available) {
        NSString *version = updateInfo.version.length ? updateInfo.version : LCLocalized(@"new version");
        status.text = LCLocalizedFormat(@"Update available: %@", version);
        status.textColor = LCUpdaterAccentColor();
    } else if (updateInfo) {
        status.text = LCLocalized(@"Up to Date");
        status.textColor = LCUpdaterSuccessTextColor();
    } else if (source) {
        status.text = LCLocalized(@"Enabled");
        status.textColor = LCUpdaterSecondaryTextColor();
    } else if (item.isFramework) {
        status.text = LCLocalized(@"Framework");
        status.textColor = LCUpdaterSecondaryTextColor();
    } else {
        status.text = LCLocalized(@"No update source");
        status.textColor = LCUpdaterTileOrangeColor();
    }

    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[title, path, status]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;

    icon.hidden = YES;
    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:0],
        [icon.heightAnchor constraintEqualToConstant:0],
        [glyph.widthAnchor constraintEqualToConstant:24],
        [glyph.heightAnchor constraintEqualToConstant:24],
        [glyph.centerXAnchor constraintEqualToAnchor:icon.centerXAnchor],
        [glyph.centerYAnchor constraintEqualToAnchor:icon.centerYAnchor],
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:0],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:0],
        [text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:0],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-16],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    return wrap;
}

@implementation LCUpdaterTweakManageViewController {
    LCUpdaterTweakItem *_item;
    LCUpdaterTweakSource *_source;
    LCUpdaterTweakUpdateInfo *_updateInfo;
    NSDate *_latestBackupDate; // 1.5.16: newest update backup, nil when none exists
    NSDictionary<NSString *, id> *_latestBackupMetadata;
    BOOL _toggleInFlight;
    BOOL _searchingGitHub;
    NSUInteger _folderCount;
    BOOL _checking;
    BOOL _recheckAfterCurrentCheck;
    void (^_onChange)(void);
    NSTimeInterval _lastRefreshFromDiskAt;
    // Async refresh coalescing, same shape as the list:
    // a request during a scan/deferred publish marks one
    // trailing rescan instead of a parallel scan.
    BOOL _refreshInFlight;
    BOOL _refreshPending;
    NSMutableArray<void (^)(void)> *_pendingRefreshCompletions;
    BOOL _hasLoadedOnce;
}

- (void)dealloc { _onChange = nil; [[NSNotificationCenter defaultCenter] removeObserver:self]; }
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item onChange:(void (^)(void))onChange {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _item = item;
        _onChange = [onChange copy];
        _pendingRefreshCompletions = [NSMutableArray array];
        _source = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
        _updateInfo = [[LCUpdaterTweakManager sharedManager] sharedUpdateResultsSnapshot][item.relativePath];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.title = LCLocalized(@"Manage");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    LCApplyCardSectionInset(self.tableView);
    // Header from the init item right away; the async
    // refresh below replaces it with the scanned state
    // instead of scanning on the push transition.
    [self refreshHeader];
    [self refreshFromDisk];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    // Dedupe viewDidLoad + first viewWillAppear (same turn,
    // two full scans + reloads). Explicit refreshFromDisk
    // calls (operations, onSaved) always run (coalesced
    // into one trailing rescan while one is in flight).
    if (_lastRefreshFromDiskAt > 0 &&
        [NSDate timeIntervalSinceReferenceDate] -
                _lastRefreshFromDiskAt < 1.0) {
        return;
    }
    [self refreshFromDisk];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // Width + Dynamic Type/bold signature, like the
    // recommended detail: a width-only check kept the
    // old header height after a text-size change with
    // the page open (route-D m11).
    if (self.tableView.tableHeaderView &&
        LCTableHeaderNeedsRefresh(
            self.tableView, self.tableView.bounds.size.width)) {
        [self refreshHeader];
    }
}

- (void)refreshFromDisk {
    [self refreshFromDiskWithCompletion:nil];
}
/// Async refresh: parent/root scan + backup probe +
/// folder count off-main, publish on main deferred past
/// scroll/transition (first load and off-window apply
/// immediately). notifyChange + refreshFromDisk pairs
/// scan in parallel on background queues — the list
/// reload coalesces its side, this coalesces repeats
/// here — instead of two synchronous scans + reloads
/// stacked on the transition. Completion runs after the
/// publish (or after the trailing rescan it coalesced
/// into), for callers that read the refreshed _source.
- (void)refreshFromDiskWithCompletion:(void (^)(void))completion {
    if (!_item) {
        if (completion) {
            completion();
        }
        return;
    }
    if (_refreshInFlight) {
        _refreshPending = YES;
        if (completion) {
            [_pendingRefreshCompletions addObject:[completion copy]];
        }
        return;
    }
    _refreshInFlight = YES;
    _lastRefreshFromDiskAt =
        [NSDate timeIntervalSinceReferenceDate];
    LCUpdaterTweakItem *item = _item;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterTweakManager *manager =
            [LCUpdaterTweakManager sharedManager];
        NSArray<LCUpdaterTweakItem *> *items = nil;
        if (item.isFolder) {
            items = [manager scanRootItems];
        } else {
            NSString *parent =
                [item.relativePath stringByDeletingLastPathComponent];
            items = parent.length
                ? [manager scanFolderItems:parent]
                : [manager scanRootItems];
        }
        LCUpdaterTweakItem *current = nil;
        for (LCUpdaterTweakItem *candidate in items) {
            if ([candidate.relativePath
                    isEqualToString:item.relativePath]) {
                current = candidate;
                break;
            }
        }
        NSMutableDictionary *state = [NSMutableDictionary dictionary];
        if (current) {
            state[@"item"] = current;
            LCUpdaterTweakSource *source =
                [manager sourceForRelativePath:current.relativePath];
            if (source) {
                state[@"source"] = source;
            }
            // #34: live self-update offer only (see the list row).
            LCUpdaterTweakUpdateInfo *updateInfo =
                current.isSelfPlugin
                    ? [manager selfPluginUpdateInfo]
                    : [manager sharedUpdateResultsSnapshot]
                          [current.relativePath];
            if (updateInfo) {
                state[@"updateInfo"] = updateInfo;
            }
            NSDate *backupDate = [manager
                latestBackupDateForRelativePath:current.relativePath];
            if (backupDate) {
                state[@"latestBackupDate"] = backupDate;
            }
            NSDictionary *backupMetadata = [manager
                latestBackupMetadataForRelativePath:
                    current.relativePath];
            if (backupMetadata) {
                state[@"latestBackupMetadata"] = backupMetadata;
            }
            state[@"folderCount"] = @(current.isFolder
                ? [[manager scanFolderItems:current.relativePath] count]
                : 0);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweakManageViewController *controller =
                weakSelf;
            if (!controller) {
                if (completion) {
                    completion();
                }
                return;
            }
            [controller publishRefreshedState:state
                              coordinatorHooked:NO
                                     handled:[NSMutableArray
                                                 arrayWithObject:@NO]
                                  completion:^{
                LCUpdaterTweakManageViewController *page = weakSelf;
                if (page) {
                    page->_refreshInFlight = NO;
                    if (page->_refreshPending) {
                        page->_refreshPending = NO;
                        NSArray<void (^)(void)> *pending =
                            [page->_pendingRefreshCompletions copy];
                        [page->_pendingRefreshCompletions
                            removeAllObjects];
                        [page refreshFromDiskWithCompletion:^{
                            for (void (^pendingCompletion)(void)
                                     in pending) {
                                pendingCompletion();
                            }
                        }];
                    }
                }
                if (completion) {
                    completion();
                }
            }];
        });
    });
}
- (void)publishRefreshedState:(NSDictionary *)state
            coordinatorHooked:(BOOL)coordinatorHooked
                     handled:(NSMutableArray<NSNumber *> *)handled
                  completion:(void (^)(void))completion {
    if (handled.firstObject.boolValue) {
        return;
    }
    BOOL busy = _hasLoadedOnce && self.isViewLoaded &&
        self.view.window &&
        (self.tableView.isDragging ||
         self.tableView.isDecelerating ||
         self.tableView.isTracking ||
         LCUpdaterHostTransitionCoordinator(self) != nil);
    if (busy) {
        __weak typeof(self) weakSelf = self;
        id<UIViewControllerTransitionCoordinator> coordinator =
            LCUpdaterHostTransitionCoordinator(self);
        if (coordinator && !coordinatorHooked) {
            [coordinator animateAlongsideTransition:nil
                completion:^(
                    __unused id<UIViewControllerTransitionCoordinatorContext> context) {
                [weakSelf publishRefreshedState:state
                               coordinatorHooked:YES
                                        handled:handled
                                     completion:completion];
            }];
        }
        dispatch_after(
            dispatch_time(DISPATCH_TIME_NOW,
                          (int64_t)(0.2 * NSEC_PER_SEC)),
            dispatch_get_main_queue(), ^{
            [weakSelf publishRefreshedState:state
                           coordinatorHooked:coordinatorHooked ||
                               coordinator != nil
                                    handled:handled
                                 completion:completion];
        });
        return;
    }
    handled[0] = @YES;
    _hasLoadedOnce = YES;
    LCUpdaterTweakItem *current = state[@"item"];
    if (!current) {
        if (self.navigationController.topViewController == self) {
            [self.navigationController popViewControllerAnimated:YES];
        }
    } else {
        _item = current;
        _source = state[@"source"];
        _updateInfo = state[@"updateInfo"];
        _latestBackupDate = state[@"latestBackupDate"];
        _latestBackupMetadata = state[@"latestBackupMetadata"];
        _folderCount = [state[@"folderCount"] unsignedIntegerValue];
        [self refreshHeader];
        [self.tableView reloadData];
    }
    if (completion) {
        completion();
    }
}

- (void)refreshHeader {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = LCMakeTweakSummaryHeader(width, _item, _source, _updateInfo, _folderCount);
    LCSizeTableHeader(self.tableView, header);
}

- (BOOL)supportsUpdate {
    return _item && !_item.isFolder && !_item.isFramework && !_item.isTweakLoader;
}

- (BOOL)isGitHubSource {
    return [_source.kind isEqualToString:@"github"] &&
        _source.repo.length > 0;
}
- (NSArray<NSNumber *> *)sections {
    NSMutableArray<NSNumber *> *sections = [NSMutableArray array];
    if ([self supportsUpdate]) {
        // No status row any more (header shows it): with no
        // source and no backup the Update section is empty.
        if ([self updateRows].count) {
            [sections addObject:@(LCUpdaterTweakManageSectionUpdates)];
        }
        [sections addObject:@(LCUpdaterTweakManageSectionSource)];
        if ([self isGitHubSource]) {
            [sections addObject:@(LCUpdaterTweakManageSectionGitHub)];
        }
    }
    [sections addObject:@(LCUpdaterTweakManageSectionInfo)];
    if (_item && !_item.isFolder) {
        [sections addObject:@(LCUpdaterTweakManageSectionMore)];
    }
    if (_item && !_item.isTweakLoader &&
        [self actionRows].count) {
        [sections addObject:@(LCUpdaterTweakManageSectionActions)];
    }
    return sections;
}
- (NSArray<NSNumber *> *)sourceRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray arrayWithObject:
        @(LCUpdaterTweakManageSourceStatus)];
    if (_item.isSelfPlugin) {
        return rows;
    }
    [rows addObject:@(LCUpdaterTweakManageSourceAction)];
    [rows addObject:@(LCUpdaterTweakManageSourceSearchGitHub)];
    if (_source) {
        [rows addObject:@(LCUpdaterTweakManageSourceUnlink)];
    }
    return rows;
}

- (LCUpdaterTweakManageSectionKind)sectionKind:(NSInteger)section {
    NSArray<NSNumber *> *sections = [self sections];
    if (section < 0 || section >= (NSInteger)sections.count) {
        return LCUpdaterTweakManageSectionInfo;
    }
    return (LCUpdaterTweakManageSectionKind)sections[section].integerValue;
}

- (NSArray<NSNumber *> *)updateRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if (_updateInfo.available) {
        [rows addObject:@(LCUpdaterTweakManageUpdateAction)];
    }
    if (_source) {
        [rows addObject:@(LCUpdaterTweakManageUpdateCheck)];
        if (!_updateInfo.available) {
            [rows addObject:@(LCUpdaterTweakManageUpdateReinstall)];
        }
        if (!_item.isSelfPlugin) {
            [rows addObject:@(LCUpdaterTweakManageUpdateFollow)];
            [rows addObject:@(LCUpdaterTweakManageUpdateIgnore)];
        }
    }
    // 1.5.16: every update keeps a backup (last 3); offer the newest one
    // here. The row disappears when there is no backup yet.
    if (_latestBackupDate) {
        [rows addObject:@(LCUpdaterTweakManageUpdateRollback)];
    }
    return rows;
}

- (NSArray<NSNumber *> *)infoRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    if (_item.isFolder) {
        [rows addObject:@(LCUpdaterTweakManageInfoFolderCount)];
        return rows;
    }
    if (!_item.isTweakLoader &&
        (!_item.isSelfPlugin ||
         LCUpdaterItemIsUIAddOnsSelf(_item))) {
        [rows addObject:@(LCUpdaterTweakManageInfoEnableSwitch)];
    }
    if (!_item.isTweakLoader && !_item.isFramework) {
        [rows addObject:@(LCUpdaterTweakManageInfoVersion)];
    }
    if (_item.size) {
        [rows addObject:@(LCUpdaterTweakManageInfoSize)];
    }
    if (_item.modificationDate) {
        [rows addObject:@(LCUpdaterTweakManageInfoModified)];
    }
    if (_item.isTweakLoader || _item.isSelfPlugin) {
        [rows addObject:@(LCUpdaterTweakManageInfoState)];
    }
    return rows;
}

/// Danger-zone rows that can actually run. Rename is
/// refused for self and for the protected global /
/// UIAddOns folders; Delete likewise, except the
/// UIAddOns self copy (confirmed opt-out). Offering
/// dead rows only surfaced the manager's refusal after
/// the tap (route-C m24).
- (NSArray<NSNumber *> *)actionRows {
    NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
    BOOL protectedFolder = _item.isFolder &&
        ([_item.relativePath.lowercaseString
             isEqualToString:@"uiaddons"] ||
         LCUpdaterIsGlobalTweakFolderName(_item.relativePath));
    if (!_item.isFolder) {
        [rows addObject:@(LCUpdaterTweakManageActionMove)];
    }
    if (!_item.isSelfPlugin && !protectedFolder) {
        [rows addObject:@(LCUpdaterTweakManageActionRename)];
    }
    if (!protectedFolder &&
        (!_item.isSelfPlugin ||
         LCUpdaterItemIsUIAddOnsSelf(_item))) {
        [rows addObject:@(LCUpdaterTweakManageActionDelete)];
    }
    return rows;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return (NSInteger)[self sections].count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return (NSInteger)[self updateRows].count;
        case LCUpdaterTweakManageSectionSource:
            return (NSInteger)[self sourceRows].count;
        case LCUpdaterTweakManageSectionGitHub:
            return 1; // one GitHub row into the detail page
        case LCUpdaterTweakManageSectionInfo:
            return (NSInteger)[self infoRows].count;
        case LCUpdaterTweakManageSectionMore:
            return 1; // View Logs only
        case LCUpdaterTweakManageSectionActions:
            return (NSInteger)[self actionRows].count;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    switch ([self sectionKind:section]) {
        case LCUpdaterTweakManageSectionUpdates:
            return LCLocalized(@"Update");
        case LCUpdaterTweakManageSectionSource:
            return LCLocalized(@"Update Source");
        case LCUpdaterTweakManageSectionGitHub:
            return @"GitHub";
        case LCUpdaterTweakManageSectionMore:
            return LCLocalized(@"More");
        case LCUpdaterTweakManageSectionInfo:
            return _item.isFolder ? LCLocalized(@"Folder Info") : LCLocalized(@"Tweak Info");
        case LCUpdaterTweakManageSectionActions:
            return LCLocalized(@"Danger Zone");
    }
    return nil;
}

// Prototype section header (16/700 ink, non-sticky
// grouped): title-only system headers rendered gray
// uppercase and, in plain style, frosted sticky.
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    return [self tableView:tableView
        titleForHeaderInSection:section].length ? 40 : CGFLOAT_MIN;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    return LCUpdaterSectionHeaderView(
        [self tableView:tableView
            titleForHeaderInSection:section]);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}

- (NSString *)rollbackDetailText {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSString *version = _latestBackupMetadata[@"version"];
    NSString *origin = _latestBackupMetadata[@"source"];
    NSDate *date = _latestBackupMetadata[@"date"];
    if ([version isKindOfClass:[NSString class]] && version.length) {
        [parts addObject:version];
    }
    if ([origin isKindOfClass:[NSString class]] && origin.length) {
        [parts addObject:origin];
    }
    NSDate *shown = [date isKindOfClass:[NSDate class]]
        ? date : _latestBackupDate;
    if (shown) {
        [parts addObject:LCLocalizedFormat(@"Backed up on %@",
            LCFormatDateTime(shown))];
    }
    return [parts componentsJoinedByString:@" · "];
}
- (UITableViewCell *)updateCellForRow:(LCUpdaterTweakManageUpdateRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-update"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-update"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    // Reuse reset: checkmark/disclosure/spinner/switch
    // and selectionStyle from the previous row must not
    // leak into this one.
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (row == LCUpdaterTweakManageUpdateCheck) {
        LCUpdaterStyleManageCell(cell, @"magnifyingglass", LCUpdaterAccentColor(), LCUpdaterAccentColor());
        cell.textLabel.text = LCLocalized(@"Check for Updates");
        if (_checking) {
            UIActivityIndicatorView *spinner =
                [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
            cell.detailTextLabel.text = nil;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        } else {
            cell.accessoryView = nil;
            cell.detailTextLabel.text = nil;
        }
        return cell;
    }
    if (row == LCUpdaterTweakManageUpdateReinstall) {
        LCUpdaterStyleManageCell(cell, @"arrow.clockwise", LCUpdaterAccentColor(), LCUpdaterAccentColor());
        cell.accessoryView = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.textLabel.text = LCLocalized(@"Reinstall");
        // Installs the source's current version, which may
        // differ from the installed one: label that, not
        // the installed version.
        NSString *targetVersion = _updateInfo.version.length
            ? _updateInfo.version : _source.installedVersion;
        cell.detailTextLabel.text = targetVersion.length
            ? LCLocalizedFormat(@"Reinstall %@", targetVersion)
            : LCLocalized(@"Download and install again from the update source");
        return cell;
    }
    if (row == LCUpdaterTweakManageUpdateFollow ||
        row == LCUpdaterTweakManageUpdateIgnore) {
        BOOL followRow = row == LCUpdaterTweakManageUpdateFollow;
        BOOL active = followRow ? _source.followed : _source.ignored;
        // Same symbols/colors as App Manage: Follow is a
        // yellow star, Ignore an orange bell.slash (green
        // bell to restore). All-blue bell/eye read as a
        // different page.
        UIColor *tint = followRow
            ? LCUpdaterTileYellowColor()
            : (active ? LCUpdaterSuccessTextColor()
                      : LCUpdaterTileOrangeColor());
        LCUpdaterStyleManageCell(cell,
            followRow ? (active ? @"star.fill" : @"star")
                      : (active ? @"bell" : @"bell.slash"),
            tint, tint);
        cell.accessoryView = nil;
        cell.accessoryType = active
            ? UITableViewCellAccessoryCheckmark
            : UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.textLabel.text = followRow
            ? LCLocalized(active ? @"Unfollow" : @"Follow")
            : LCLocalized(active ? @"Restore Updates" : @"Ignore Updates");
        cell.detailTextLabel.text = followRow
            ? LCLocalized(@"Always alert me about updates for this tweak")
            : LCLocalized(@"Hide updates for this tweak from badges and alerts");
        return cell;
    }
    if (row == LCUpdaterTweakManageUpdateRollback) {
        // 1.5.16: roll back to the newest pre-update backup.
        LCUpdaterStyleManageCell(cell, @"arrow.uturn.backward", LCUpdaterAccentColor(), LCUpdaterAccentColor());
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.textLabel.text = LCLocalized(@"Roll Back to Previous Version");
        cell.detailTextLabel.text = [self rollbackDetailText];
        return cell;
    }
    LCUpdaterStyleManageCell(cell, @"arrow.down", LCUpdaterAccentColor(), LCUpdaterAccentColor());
    cell.accessoryView = nil;
    NSString *version = _updateInfo.version.length ? _updateInfo.version : LCLocalized(@"new version");
    cell.textLabel.text = LCLocalizedFormat(@"Update to %@", version);
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *size = LCFormatSize(
        LCUpdaterNormalizedDeclaredSize(_updateInfo.size));
    if (size.length) {
        [meta addObject:size];
    }
    if (_updateInfo.unknownInstalled) {
        [meta addObject:LCLocalized(@"Current version unknown")];
    }
    cell.detailTextLabel.text = [meta componentsJoinedByString:@" · "];
    return cell;
}

- (UITableViewCell *)sourceCellForRow:(LCUpdaterTweakManageSourceRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-source"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-source"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    // Reuse reset: checkmark/disclosure/spinner/switch
    // and selectionStyle from the previous row must not
    // leak into this one.
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (row == LCUpdaterTweakManageSourceStatus) {
        LCUpdaterStyleManageCell(cell, @"link", LCUpdaterSecondaryTextColor(), LCUpdaterInkColor());
        cell.textLabel.text = LCLocalized(@"Current Update Source");
        cell.detailTextLabel.text = _item.isSelfPlugin
            ? [NSString stringWithFormat:@"%@ · %@",
                  LCUpdaterTweakSourceDescription(_source),
                  LCLocalized(@"Official Source")]
            : LCUpdaterTweakSourceDescription(_source);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (row == LCUpdaterTweakManageSourceSearchGitHub) {
        LCUpdaterStyleManageCell(cell, @"magnifyingglass",
                                 LCUpdaterAccentColor(), LCUpdaterAccentColor());
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.textLabel.text = LCLocalized(@"Search GitHub");
        cell.detailTextLabel.text =
            LCLocalized(@"Find a repository and bind it as the update source");
        return cell;
    }
    if (row == LCUpdaterTweakManageSourceUnlink) {
        LCUpdaterStyleManageCell(cell, @"minus.circle",
                                 LCUpdaterDangerColor(), LCUpdaterDangerColor());
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.textLabel.text = LCLocalized(@"Unlink");
        cell.detailTextLabel.text = nil;
        return cell;
    }
    LCUpdaterStyleManageCell(cell, _source ? @"arrow.triangle.2.circlepath" : @"plus.circle",
                             LCUpdaterAccentColor(), LCUpdaterAccentColor());
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.textLabel.text = _source ? LCLocalized(@"Edit Update Source") : LCLocalized(@"Set Update Source");
    cell.detailTextLabel.text = nil;
    return cell;
}
- (UITableViewCell *)gitHubCellForTableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-github"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-github"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    // One row into the repo detail page, which keeps
    // Description / README / Release Notes / Version
    // History (Hui 2026-12-28: four rows repeating the
    // repo name was noise).
    LCUpdaterStyleManageCell(cell, @"doc.text",
                             LCUpdaterAccentColor(), LCUpdaterAccentColor());
    cell.textLabel.text = @"GitHub";
    // No repo subtitle: Current Update Source above
    // already names it (Hui 2026-12-28).
    cell.detailTextLabel.text = nil;
    return cell;
}
- (UITableViewCell *)moreCellForTableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-more"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-more"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    // Copy owner/repo + Copy File Path moved to the
    // Current Update Source row's long-press menu.
    LCUpdaterStyleManageCell(cell, @"doc.plaintext",
                             LCUpdaterAccentColor(), LCUpdaterAccentColor());
    cell.textLabel.text = LCLocalized(@"View Logs");
    cell.detailTextLabel.text = nil;
    return cell;
}

- (UITableViewCell *)infoCellForRow:(LCUpdaterTweakManageInfoRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-info"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-info"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    // Reuse reset: checkmark/disclosure/spinner/switch
    // and selectionStyle from the previous row must not
    // leak into this one.
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    NSString *symbol = @"info.circle";
    NSString *title = nil;
    NSString *detail = nil;
    switch (row) {
        case LCUpdaterTweakManageInfoEnableSwitch:
            symbol = @"power";
            title = LCLocalized(@"Enabled");
            // Switch itself shows the state; no subtitle.
            detail = nil;
            break;
        case LCUpdaterTweakManageInfoVersion: {
            symbol = @"tag";
            title = LCLocalized(@"Current Version");
            // Up to Date + known latest = that IS the current
            // version, even if the binding never recorded one
            // (manual bind / orphan transfer); filename suffix
            // next, Unknown only when nothing knows.
            NSString *fileVersion = nil;
            LCUpdaterTweakDisplayParts(_item.displayName, nil,
                                       &fileVersion);
            NSString *known = _source.installedVersion.length
                ? _source.installedVersion
                : ((_updateInfo && !_updateInfo.available &&
                    _updateInfo.version.length)
                       ? _updateInfo.version : fileVersion);
            detail = known.length ? known
                                  : LCLocalized(@"Unknown Version");
            break;
        }
        case LCUpdaterTweakManageInfoSize:
            symbol = @"internaldrive";
            title = LCLocalized(@"File Size");
            detail = LCFormatSize(_item.size) ?: @"—";
            break;
        case LCUpdaterTweakManageInfoModified:
            symbol = @"clock";
            title = LCLocalized(@"Modified");
            detail = LCFormatDate(_item.modificationDate) ?: @"—";
            break;
        case LCUpdaterTweakManageInfoState:
            symbol = @"power";
            title = LCLocalized(@"Enabled State");
            detail = _item.isEnabled ? LCLocalized(@"Enabled") : LCLocalized(@"Disabled");
            break;
        case LCUpdaterTweakManageInfoFolderCount:
            symbol = @"square.grid.2x2";
            title = LCLocalized(@"Tweaks Inside");
            detail = [NSString stringWithFormat:@"%lu",
                      (unsigned long)_folderCount];
            break;
    }
    LCUpdaterStyleManageCell(cell, symbol, LCUpdaterSecondaryTextColor(), LCUpdaterInkColor());
    cell.textLabel.text = title;
    cell.detailTextLabel.text = detail;
    cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (row == LCUpdaterTweakManageInfoEnableSwitch) {
        UISwitch *toggle = [[UISwitch alloc] init];
        LCUpdaterStyleSwitch(toggle);
        toggle.on = _item.isEnabled;
        toggle.enabled = !_toggleInFlight;
        toggle.accessibilityLabel = LCLocalizedFormat(
            @"Enable %@", _item.displayName ?: @"");
        [toggle addTarget:self action:@selector(enableSwitchChanged:)
            forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
    } else {
        cell.accessoryView = nil;
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    return cell;
}

- (UITableViewCell *)actionCellForRow:(LCUpdaterTweakManageActionRow)row tableView:(UITableView *)tableView {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tweak-manage-action"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"tweak-manage-action"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    // Reuse reset: checkmark/disclosure/spinner/switch
    // and selectionStyle from the previous row must not
    // leak into this one.
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    BOOL deleteRow = row == LCUpdaterTweakManageActionDelete;
    BOOL moveRow = row == LCUpdaterTweakManageActionMove;
    LCUpdaterStyleManageCell(cell,
                             deleteRow ? @"trash" : moveRow ? @"folder" : @"pencil",
                             deleteRow ? LCUpdaterDangerColor() : LCUpdaterAccentColor(),
                             deleteRow ? LCUpdaterDangerColor() : LCUpdaterAccentColor());
    cell.textLabel.text = deleteRow ? LCLocalized(@"Delete")
        : moveRow ? LCLocalized(@"Move to Folder")
        : LCLocalized(@"Rename");
    if (moveRow) {
        NSString *parent =
            [_item.relativePath stringByDeletingLastPathComponent];
        cell.detailTextLabel.text =
            (!parent.length ||
             LCUpdaterIsGlobalTweakFolderName(parent))
                ? LCLocalized(@"Global Tweaks") : parent;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
        // Warnings live in the confirmation alerts, not repeated here.
        cell.detailTextLabel.text = nil;
    }
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    // Stale indexPath after an async publish shrank the
    // rows: never subscript past the current row list.
    if (indexPath.row < 0 ||
        indexPath.row >= [self tableView:tableView
                     numberOfRowsInSection:indexPath.section]) {
        return [[UITableViewCell alloc] init];
    }
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterTweakManageSectionUpdates: {
            NSArray<NSNumber *> *rows = [self updateRows];
            return [self updateCellForRow:(LCUpdaterTweakManageUpdateRow)rows[indexPath.row].integerValue
                               tableView:tableView];
        }
        case LCUpdaterTweakManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            return [self sourceCellForRow:(LCUpdaterTweakManageSourceRow)rows[indexPath.row].integerValue tableView:tableView];
        }
        case LCUpdaterTweakManageSectionGitHub:
            return [self gitHubCellForTableView:tableView];
        case LCUpdaterTweakManageSectionMore: {
            return [self moreCellForTableView:tableView];
        }
        case LCUpdaterTweakManageSectionInfo: {
            NSArray<NSNumber *> *rows = [self infoRows];
            return [self infoCellForRow:(LCUpdaterTweakManageInfoRow)rows[indexPath.row].integerValue
                             tableView:tableView];
        }
        case LCUpdaterTweakManageSectionActions:
            return [self actionCellForRow:(LCUpdaterTweakManageActionRow)[self actionRows][indexPath.row].integerValue tableView:tableView];
    }
    return [[UITableViewCell alloc] init];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < 0 ||
        indexPath.row >= [self tableView:tableView
                     numberOfRowsInSection:indexPath.section]) {
        return;
    }
    LCUpdaterLightHaptic();
    switch ([self sectionKind:indexPath.section]) {
        case LCUpdaterTweakManageSectionUpdates: {
            NSArray<NSNumber *> *rows = [self updateRows];
            LCUpdaterTweakManageUpdateRow row =
                (LCUpdaterTweakManageUpdateRow)rows[indexPath.row].integerValue;
            if (row == LCUpdaterTweakManageUpdateAction) {
                [self confirmUpdate];
            } else if (row == LCUpdaterTweakManageUpdateCheck) {
                [self checkForUpdates];
            } else if (row == LCUpdaterTweakManageUpdateReinstall) {
                [self confirmReinstall];
            } else if (row == LCUpdaterTweakManageUpdateFollow) {
                [self toggleFollowed];
            } else if (row == LCUpdaterTweakManageUpdateIgnore) {
                [self toggleIgnored];
            } else if (row == LCUpdaterTweakManageUpdateRollback) {
                [self confirmRollback];
            }
            return;
        }
        case LCUpdaterTweakManageSectionSource: {
            NSArray<NSNumber *> *rows = [self sourceRows];
            LCUpdaterTweakManageSourceRow row =
                (LCUpdaterTweakManageSourceRow)rows[indexPath.row].integerValue;
            if (row == LCUpdaterTweakManageSourceAction) {
                [self openSourceEditor];
            } else if (row == LCUpdaterTweakManageSourceSearchGitHub) {
                [self searchGitHubToBindSource];
            } else if (row == LCUpdaterTweakManageSourceUnlink) {
                [self confirmUnlinkSource];
            }
            return;
        }
        case LCUpdaterTweakManageSectionGitHub:
            [self openGitHubDetail];
            return;
        case LCUpdaterTweakManageSectionMore: {
            LCUpdaterLogViewController *logs =
                [[LCUpdaterLogViewController alloc] init];
            [self.navigationController pushViewController:logs
                                                 animated:YES];
            return;
        }
        case LCUpdaterTweakManageSectionInfo:
            return;
        case LCUpdaterTweakManageSectionActions: {
            LCUpdaterTweakManageActionRow actionRow =
                (LCUpdaterTweakManageActionRow)
                    [self actionRows][indexPath.row].integerValue;
            if (actionRow == LCUpdaterTweakManageActionMove) {
                __weak typeof(self) weakSelf = self;
                LCUpdaterPresentTweakMovePicker(self, _item,
                    ^(LCUpdaterTweakItem *moved) {
                        LCUpdaterTweakManageViewController *controller =
                            weakSelf;
                        if (!controller) {
                            return;
                        }
                        controller->_item = moved;
                        [controller notifyChange];
                        [controller.tableView reloadData];
                    });
            } else if (actionRow == LCUpdaterTweakManageActionRename) {
                [self renameCurrentItem];
            } else if (actionRow == LCUpdaterTweakManageActionDelete) {
                [self deleteCurrentItem];
            }
            return;
        }
    }
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)tableView; (void)point;
    if ([self sectionKind:indexPath.section] != LCUpdaterTweakManageSectionSource ||
        indexPath.row < 0 ||
        indexPath.row >= (NSInteger)[self sourceRows].count ||
        [self sourceRows][indexPath.row].integerValue !=
            LCUpdaterTweakManageSourceStatus) {
        return nil;
    }
    return LCUpdaterTweakSourceCopyMenu(_source, _item.relativePath);
}

- (void)enableSwitchChanged:(UISwitch *)toggle {
    if (!toggle.isOn &&
        LCUpdaterItemIsUIAddOnsSelf(_item)) {
        __weak typeof(self) weakSelf = self;
        LCUpdaterConfirmDisableSelf(self, ^{
            [weakSelf enableSwitchConfirmed:NO];
        }, ^{
            [weakSelf.tableView reloadData];
        });
        return;
    }
    [self enableSwitchConfirmed:toggle.isOn];
}
- (void)enableSwitchConfirmed:(BOOL)enabled {
    LCUpdaterTweakItem *item = _item;
    if (_toggleInFlight || !item || item.isFolder ||
        item.isTweakLoader ||
        (item.isSelfPlugin &&
         !LCUpdaterItemIsUIAddOnsSelf(item)) ||
        item.isEnabled == enabled) {
        [self.tableView reloadData];
        return;
    }
    if (LCUpdaterOperationGuardBusy(
            LCUpdaterFileGuardKey(item.relativePath))) {
        [self showAlertWithTitle:LCLocalized(@"Operation Failed")
            message:LCLocalized(@"Another operation is in progress. Please try again later.")];
        [self.tableView reloadData];
        return;
    }
    _toggleInFlight = YES;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    void (^perform)(void) = ^{
        // Re-check the guard at perform time: an install
        // may have started while the conflict card was up.
        if (LCUpdaterOperationGuardBusy(
                LCUpdaterFileGuardKey(item.relativePath))) {
            LCUpdaterTweakManageViewController *page = weakSelf;
            if (page) {
                page->_toggleInFlight = NO;
                [page showAlertWithTitle:LCLocalized(@"Operation Failed")
                    message:LCLocalized(@"Another operation is in progress. Please try again later.")];
                [page.tableView reloadData];
            }
            return;
        }
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            BOOL ok = [[LCUpdaterTweakManager sharedManager]
                setItem:item enabled:enabled
                allowSelf:LCUpdaterItemIsUIAddOnsSelf(item)
                error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterTweakManageViewController *controller =
                    weakSelf;
                if (!controller) {
                    return;
                }
                controller->_toggleInFlight = NO;
                if (!ok) {
                    [controller showError:error];
                    [controller refreshFromDisk];
                    return;
                }
                LCUpdaterNotifyHaptic(YES);
                [controller notifyChange];
                [controller refreshFromDiskWithCompletion:^{
                    LCUpdaterTweakManageViewController *page =
                        weakSelf;
                    if (!page) {
                        return;
                    }
                    NSString *message = enabled
                        ? LCLocalizedFormat(@"Enabled %@.", item.displayName)
                        : LCLocalizedFormat(@"Disabled %@.", item.displayName);
                    if (!LCUpdaterShowRestartPrompt(page, message)) {
                        LCUpdaterShowToastOnController(page, message,
                            LCUpdaterToastStyleSuccess);
                    }
                }];
            });
        });
    };
    if (enabled) {
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSArray<LCUpdaterTweakConflict *> *conflicts =
                LCUpdaterConflictsForEnablingItems(@[item]);
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterTweakManageViewController *controller =
                    weakSelf;
                if (!controller) {
                    return;
                }
                if (conflicts.count) {
                    LCUpdaterConfirmEnableDespiteConflicts(
                        controller, conflicts, perform, ^{
                        LCUpdaterTweakManageViewController *page =
                            weakSelf;
                        if (page) {
                            page->_toggleInFlight = NO;
                            [page.tableView reloadData];
                        }
                    });
                    return;
                }
                perform();
            });
        });
        return;
    }
    perform();
}
/// Flip Follow/Ignore atomically on the bound source.
/// Saving this page's whole-source snapshot rolled back
/// installed state / a rebind that landed since load, and
/// toasted success even when the save was refused.
- (BOOL)saveFollowed:(BOOL)followed ignored:(BOOL)ignored {
    if (!_source || _item.isSelfPlugin) {
        return NO;
    }
    LCUpdaterTweakSource *saved =
        [[LCUpdaterTweakManager sharedManager]
            setFollowed:followed ignored:ignored
            forRelativePath:_item.relativePath
            expectedFingerprint:
                [LCUpdaterTweakManager
                    fingerprintForSource:_source]];
    if (!saved) {
        [self refreshFromDisk];
        LCUpdaterShowToastOnController(self,
            LCLocalized(@"Operation Failed"),
            LCUpdaterToastStyleWarning);
        return NO;
    }
    _source = saved;
    [self.tableView reloadData];
    [self notifyChange];
    return YES;
}
- (void)toggleFollowed {
    if (!_source) {
        return;
    }
    BOOL followed = !_source.followed;
    if (![self saveFollowed:followed ignored:NO]) {
        return;
    }
    LCUpdaterLightHaptic();
    LCUpdaterShowToastOnController(self,
        LCLocalized(followed ? @"Following" : @"Unfollowed"),
        LCUpdaterToastStyleSuccess);
}
- (void)toggleIgnored {
    if (!_source) {
        return;
    }
    BOOL ignored = !_source.ignored;
    if (![self saveFollowed:NO ignored:ignored]) {
        return;
    }
    LCUpdaterLightHaptic();
    LCUpdaterShowToastOnController(self,
        LCLocalized(ignored ? @"Ignored" : @"Restored"),
        LCUpdaterToastStyleSuccess);
}
- (void)confirmUnlinkSource {
    if (!_source || _item.isSelfPlugin) {
        return;
    }
    LCUpdaterTweakItem *item = _item;
    NSString *fingerprint =
        [LCUpdaterTweakManager fingerprintForSource:_source];
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Unlink")
        message:LCLocalizedFormat(
            @"Remove the update source binding for %@? The tweak file stays.",
            item.displayName)
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Unlink")
                  style:UIAlertActionStyleDestructive
                handler:^(__unused UIAlertAction *action) {
        BOOL removed = [[LCUpdaterTweakManager sharedManager]
            removeSourceForRelativePath:item.relativePath
                  expectedFingerprint:fingerprint];
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!removed) {
            // Rebound while the card was up: keep the new
            // binding, refresh to show it.
            if (controller) {
                [controller refreshFromDisk];
                LCUpdaterShowToastOnController(controller,
                    LCLocalized(@"Operation Failed"),
                    LCUpdaterToastStyleWarning);
            }
            return;
        }
        [[LCUpdaterTweakManager sharedManager]
            discardCachedUpdateResultsForRelativePath:
                item.relativePath];
        if (!controller) {
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        [controller notifyChange];
        [controller refreshFromDisk];
        LCUpdaterShowToastOnController(controller,
            LCLocalized(@"Unlinked"), LCUpdaterToastStyleSuccess);
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
- (void)searchGitHubToBindSource {
    if (_searchingGitHub || _item.isSelfPlugin) {
        return;
    }
    // Default search is the file name (Hui 2026-12-28):
    // run it immediately, no prompt / Search tap. The
    // results list offers a re-search row with the name
    // prefilled for editing.
    NSString *name = [_item.displayName
        stringByDeletingPathExtension];
    [self runGitHubSearchToBindWithInput:
        name.length ? name : _item.displayName];
}
- (void)promptGitHubSearchToBind {
    if (_searchingGitHub || _item.isSelfPlugin) {
        return;
    }
    UIAlertController *prompt = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Search GitHub")
        message:LCLocalized(
            @"Keyword, owner/repo, or leave empty to browse")
        preferredStyle:UIAlertControllerStyleAlert];
    NSString *fallbackInput = [_item.displayName
        stringByDeletingPathExtension];
    [prompt addTextFieldWithConfigurationHandler:
        ^(UITextField *textField) {
        textField.text = fallbackInput;
        textField.placeholder = fallbackInput;
        textField.autocapitalizationType =
            UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.returnKeyType = UIReturnKeySearch;
    }];
    [prompt addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [prompt addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Search")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        NSString *input = [prompt.textFields.firstObject.text
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        [weakSelf runGitHubSearchToBindWithInput:
            input.length ? input : fallbackInput];
    }]];
    LCUpdaterPresentFromHost(self, prompt);
}
- (void)runGitHubSearchToBindWithInput:(NSString *)input {
    if (_searchingGitHub) {
        return;
    }
    _searchingGitHub = YES;
    UIViewController *wait = LCUpdaterMakeWaitingCard(
        LCLocalized(@"Search GitHub"), LCLocalized(@"Searching GitHub…"));
    if (!LCUpdaterBeginWaitingOperation(@"tweak-manage-search-github", wait)) {
        _searchingGitHub = NO;
        [self showAlertWithTitle:LCLocalized(@"Operation Failed")
            message:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterService sharedService]
            searchGitHubTweakCandidatesForInput:input
            completion:^(NSArray<LCUpdaterGitHubCandidate *> *candidates,
                         NSError *error) {
            LCUpdaterTweakManageViewController *controller = weakSelf;
            if (!controller) {
                LCUpdaterDismissWaitingAlert(wait, nil);
                return;
            }
            controller->_searchingGitHub = NO;
            LCUpdaterDismissWaitingAlert(wait, ^{
                if (error) {
                    [controller showError:error];
                    return;
                }
                if (!candidates.count) {
                    LCUpdaterShowToastOnController(controller,
                        LCLocalized(@"No tweak found. Paste owner/repo or check Recommended."),
                        LCUpdaterToastStyleInfo);
                    [controller promptGitHubSearchToBind];
                    return;
                }
                NSMutableArray<NSString *> *titles =
                    [NSMutableArray array];
                for (LCUpdaterGitHubCandidate *candidate in candidates) {
                    NSMutableArray<NSString *> *lines =
                        [NSMutableArray arrayWithObject:candidate.fullName];
                    if (candidate.repoDescription.length) {
                        [lines addObject:candidate.repoDescription];
                    }
                    [lines addObject:[NSString stringWithFormat:
                        @"★ %ld", (long)candidate.stars]];
                    [titles addObject:
                        [lines componentsJoinedByString:@"\n"]];
                }
                [titles addObject:LCLocalized(
                    @"Search with a different keyword…")];
                LCUpdaterPushChoiceWhenFree(controller,
                    LCLocalized(@"Search GitHub"), titles,
                    ^(NSInteger index) {
                    LCUpdaterTweakManageViewController *host = weakSelf;
                    if (!host) { return; }
                    if (index == (NSInteger)candidates.count) {
                        [host promptGitHubSearchToBind];
                    } else if (index >= 0 &&
                        index < (NSInteger)candidates.count) {
                        [host openSourceEditorWithPresetRepo:
                            candidates[(NSUInteger)index].fullName];
                    }
                });
            });
        }];
    }, ^{
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (controller) {
            controller->_searchingGitHub = NO;
        }
    });
}
- (void)openSourceEditorWithPresetRepo:(NSString *)repo {
    if (_item.isSelfPlugin) {
        return;
    }
    LCUpdaterTweakSourceViewController *page =
        [[LCUpdaterTweakSourceViewController alloc]
            initWithItem:_item presetKind:@"github"
              presetURL:nil presetRepo:repo];
    __weak typeof(self) weakSelf = self;
    page.onSaved = ^{
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterTweakManager sharedManager]
            discardCachedUpdateResultsForRelativePath:
                controller->_item.relativePath];
        [controller notifyChange];
        [controller refreshFromDiskWithCompletion:^{
            [weakSelf checkForUpdates];
        }];
    };
    page.modalPresentationStyle = UIModalPresentationPageSheet;
    LCUpdaterPresentFromHost(self, page);
}
- (void)openGitHubDetail {
    if (![self isGitHubSource]) {
        return;
    }
    LCUpdaterRecommendedDetailViewController *page =
        [[LCUpdaterRecommendedDetailViewController alloc]
            initWithRepo:_source.repo
             description:LCLocalized(@"No description available.")
               installed:YES
      installedUnbound:NO
               onInstall:nil];
    page.showsInstallAction = NO;
    [self.navigationController pushViewController:page animated:YES];
}
- (void)confirmReinstall {
    if (!_source || _checking) {
        return;
    }
    if (_updateInfo && !_updateInfo.available) {
        [self confirmInstallWithInfo:_updateInfo reinstall:YES];
        return;
    }
    // No check result yet: check first, then reinstall
    // whatever the source currently offers.
    _checking = YES;
    [self.tableView reloadData];
    LCUpdaterTweakItem *item = _item;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager]
        checkUpdateForItem:item
        completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (info && !error) {
            [[LCUpdaterTweakManager sharedManager]
                storeUpdateResult:info
                forRelativePath:item.relativePath];
        }
        if (!controller) {
            return;
        }
        controller->_checking = NO;
        [controller refreshFromDiskWithCompletion:^{
            LCUpdaterTweakManageViewController *page = weakSelf;
            if (!page) {
                return;
            }
            if (error || !info) {
                [page showError:error];
                return;
            }
            [page confirmInstallWithInfo:info reinstall:YES];
        }];
    }];
}
- (void)notifyChange {
    if (_onChange) {
        _onChange();
    }
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    // Success / no-source / busy are pure notifications;
    // failures with detail keep the card.
    BOOL toastable = [title isEqualToString:
                          LCLocalized(@"Update Complete")] ||
        [title isEqualToString:LCLocalized(@"Rollback Complete")] ||
        [title isEqualToString:LCLocalized(@"No update source")] ||
        [message isEqualToString:LCLocalized(
            @"Another operation is in progress. Please try again later.")];
    if (toastable) {
        NSString *text = message.length
            ? [NSString stringWithFormat:@"%@: %@", title, message]
            : title;
        BOOL busy = [message isEqualToString:LCLocalized(
            @"Another operation is in progress. Please try again later.")];
        LCUpdaterShowToastOnController(self, text,
            busy ? LCUpdaterToastStyleWarning
            : [title isEqualToString:LCLocalized(@"No update source")]
                ? LCUpdaterToastStyleInfo
                : LCUpdaterToastStyleSuccess);
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                             style:UIAlertActionStyleDefault
                                           handler:nil]];
    LCUpdaterPresentResult(self, alert);
}

- (void)showError:(NSError *)error {
    [self showAlertWithTitle:LCLocalized(@"Operation Failed")
                     message:LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Unknown Error")];
}

- (void)checkForUpdates {
    if (!_source) {
        [self showAlertWithTitle:LCLocalized(@"No update source")
                         message:LCLocalized(@"Set an update source first.")];
        return;
    }
    if (_checking) {
        _recheckAfterCurrentCheck = YES;
        return;
    }
    _checking = YES;
    [self.tableView reloadData];
    LCUpdaterTweakItem *item = _item;
    NSString *checkOperation = [NSString stringWithFormat:
        @"tweak-check:%@", item.relativePath ?: @""];
    LCUpdaterShowToastOnControllerWithOperation(self,
        LCLocalized(@"Checking for Updates…"),
        LCUpdaterToastStyleProgress,
        checkOperation);
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] checkUpdateForItem:item completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        if (info && !error) {
            [[LCUpdaterTweakManager sharedManager] storeUpdateResult:info forRelativePath:item.relativePath];
        }
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            LCUpdaterToastEndProgress(checkOperation);
            if (onChange) {
                onChange();
            }
            return;
        }
        controller->_checking = NO;
        // Chain past the async refresh: recheck reads the
        // refreshed _source, and the error/notify ordering
        // matches the old sync refresh.
        [controller refreshFromDiskWithCompletion:^{
            LCUpdaterTweakManageViewController *page = weakSelf;
            if (!page) {
                return;
            }
            BOOL recheck = page->_recheckAfterCurrentCheck;
            page->_recheckAfterCurrentCheck = NO;
            if (recheck) {
                [page checkForUpdates];
                return;
            }
            if (error || !info) {
                LCUpdaterToastEndProgress(checkOperation);
                [page showError:error];
                return;
            }
            LCUpdaterNotifyHaptic(info.available);
            LCUpdaterShowToastOnControllerWithOperation(page,
                info.available
                    ? LCLocalizedFormat(@"%@ Update Available",
                          info.version ?: @"")
                    : LCLocalized(@"Up to Date"),
                info.available ? LCUpdaterToastStyleSuccess
                               : LCUpdaterToastStyleInfo,
                checkOperation);
            [page notifyChange];
        }];
    }];
}

- (void)confirmUpdate {
    [self confirmInstallWithInfo:_updateInfo reinstall:NO];
}
- (void)confirmInstallWithInfo:(LCUpdaterTweakUpdateInfo *)info
                     reinstall:(BOOL)reinstall {
    if (!info || (!info.available && !reinstall)) {
        return;
    }
    LCUpdaterTweakItem *item = _item;
    LCUpdaterTweakSource *source = _source;
    NSString *currentFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
    if (info.sourceFingerprint.length && ![info.sourceFingerprint isEqualToString:currentFingerprint]) {
        [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
        UIAlertController *changed = [UIAlertController alertControllerWithTitle:LCLocalized(@"Operation Failed")
                                                                        message:LCLocalized(@"This tweak's update source changed. Please check for updates again.")
                                                                 preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [changed addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                                   style:UIAlertActionStyleDefault
                                                 handler:^(__unused UIAlertAction *action) {
            [weakSelf checkForUpdates];
        }]];
        LCUpdaterPresentFromHost(self, changed);
        return;
    }
    // Download first, confirm after, then replace — same flow as
    // the Tweaks list. The Manage page used to confirm first with a
    // plain alert and only then download, so cancelling after a
    // long download was impossible and the sheet/notes never showed.
    [[LCUpdaterTweakManager sharedManager] pinUpdateResult:info];
    __weak typeof(self) weakSelf = self;
    void (^presentSheet)(void) = ^{
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            return;
        }
        NSString *oldLabel = source.installedVersion.length ? source.installedVersion : LCLocalized(@"Unknown Version");
        NSString *newLabel = info.version.length ? info.version : LCLocalized(@"new version");
        if (info.sha256.length && !info.version.length) {
            newLabel = [NSString stringWithFormat:@"%@…", [info.sha256 substringToIndex:MIN(8, info.sha256.length)]];
        }
        LCUpdaterConfirmInstallViewController *sheet =
            [[LCUpdaterConfirmInstallViewController alloc] init];
        sheet.appName = item.displayName;
        sheet.subtitle = LCUpdaterTweakSourceDescription(source);
        sheet.fromVersion = oldLabel;
        sheet.toVersion = newLabel;
        sheet.metaLine = info.size
            ? LCLocalizedFormat(@"Size: %@", LCFormatSize(info.size)) : nil;
        sheet.notesText = LCUpdaterConfirmNotesText(info.notes);
        sheet.notesRawText = info.notes;
        sheet.backupStatus = LCLocalized(
            @"Backup: current version will be backed up before updating");
        sheet.footnote = reinstall
            ? LCLocalized(@"The current version will be downloaded and installed again.")
            : info.unknownInstalled
            ? LCLocalized(@"Current version is unknown; the latest version will be installed.") : nil;
        sheet.confirmTitle = LCLocalized(reinstall ? @"Reinstall" : @"Update");
        sheet.iconImage = LCUpdaterTweakSymbol(item);
        sheet.placeholderSymbol = @"puzzlepiece";
        sheet.onCancel = ^{
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        };
        sheet.onConfirm = ^{
            [weakSelf startInstallForItem:item info:info
                               reinstall:reinstall];
        };
        LCUpdaterPresentConfirmSheet(controller, sheet);
    };
    // Prepare whenever bytes are missing: GitHub updates,
    // and direct/.deb reinstalls whose unchanged payload
    // the check discarded.
    BOOL needsPrepare = !item.isSelfPlugin &&
        (!info.downloadedData.length ||
         (([source.kind isEqualToString:@"deb"] ||
           [source.assetName.lowercaseString hasSuffix:@".deb"]) &&
          !info.extractedDylibPaths.count));
    if (needsPrepare) {
        UIViewController *wait = LCUpdaterMakeTweakDownloadCard(item.displayName, info.version, LCLocalized(@"Downloading and verifying…"));
        if (!LCUpdaterBeginWaitingOperation(
                LCUpdaterFileGuardKey(item.relativePath), wait)) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [self showAlertWithTitle:LCLocalized(@"Operation Failed") message:LCLocalized(@"Another operation is in progress. Please try again later.")];
            return;
        }
        LCUpdaterPresentWaitingAlert(self, wait, ^{
            [[LCUpdaterTweakManager sharedManager] prepareUpdateForItem:item updateInfo:info
                                                             reinstall:reinstall
                                                             completion:^(BOOL prepared, NSString *message) {
                LCUpdaterDismissWaitingAlert(wait, ^{
                    if (!prepared) {
                        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
                        [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                                             message:message ?: LCLocalized(@"Download Failed")];
                        return;
                    }
                    presentSheet();
                });
            }];
        }, ^{
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                                 message:LCLocalized(@"Another operation is in progress. Please try again later.")];
        });
        return;
    }
    presentSheet();
}

- (void)startInstallForItem:(LCUpdaterTweakItem *)item
                       info:(LCUpdaterTweakUpdateInfo *)info
                  reinstall:(BOOL)reinstall {
    UIViewController *wait = LCUpdaterMakeTweakDownloadCard(item.displayName, info.version, LCLocalized(@"Downloading, verifying and re-signing…"));
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFileGuardKey(item.relativePath), wait)) {
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        [self showAlertWithTitle:LCLocalized(@"Operation Failed") message:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterTweakManager sharedManager] installUpdateForItem:item updateInfo:info reinstall:reinstall completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweakManageViewController *controller = weakSelf;
                if (!controller) {
                    if (onChange) {
                        onChange();
                    }
                    return;
                }
                [controller notifyChange];
                [controller refreshFromDisk];
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(controller, message)) {
                        LCLogDebug(@"Restart prompt not shown (host busy) after tweak update: %@", message);
                    }
                    return;
                }
                [controller showAlertWithTitle:success ? LCLocalized(@"Update Complete") : LCLocalized(@"Update Failed")
                                      message:message];
            });
        }];
    }, ^{
        [[LCUpdaterTweakManager sharedManager] unpinUpdateResult:info];
        [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                             message:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}

/// 1.5.16: roll back to the newest pre-update backup. The current file is
/// backed up first by the install itself, so a rollback can itself be
/// rolled back.
- (void)confirmRollback {
    if (!_latestBackupDate) {
        return;
    }
    LCUpdaterTweakItem *item = _item;
    NSString *dateLabel = LCFormatDateTime(_latestBackupDate);
    NSString *detail = [self rollbackDetailText];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Roll Back Tweak")
                                                                   message:[NSString stringWithFormat:@"%@\n\n%@",
        detail.length ? detail : dateLabel,
        LCLocalizedFormat(@"This will restore the backup from %@. The current version will be backed up first, so you can roll back again afterwards.", dateLabel)]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                             style:UIAlertActionStyleCancel
                                           handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Roll Back")
                                             style:UIAlertActionStyleDefault
                                           handler:^(__unused UIAlertAction *action) {
        [weakSelf startRollbackForItem:item];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}

- (void)startRollbackForItem:(LCUpdaterTweakItem *)item {
    UIViewController *wait = LCUpdaterMakeWaitingCard(LCLocalized(@"Rolling Back Tweak"), LCLocalized(@"Restoring the backup and re-signing…"));
    if (!LCUpdaterBeginWaitingOperation(
            LCUpdaterFileGuardKey(item.relativePath), wait)) {
        [self showAlertWithTitle:LCLocalized(@"Operation Failed") message:LCLocalized(@"Another operation is in progress. Please try again later.")];
        return;
    }
    void (^onChange)(void) = _onChange;
    __weak typeof(self) weakSelf = self;
    LCUpdaterPresentWaitingAlert(self, wait, ^{
        [[LCUpdaterTweakManager sharedManager] rollbackItem:item completion:^(BOOL success, NSString *message, BOOL needsRestart) {
            [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:item.relativePath];
            LCUpdaterDismissWaitingAlert(wait, ^{
                LCUpdaterTweakManageViewController *controller = weakSelf;
                if (!controller) {
                    if (onChange) {
                        onChange();
                    }
                    return;
                }
                [controller notifyChange];
                [controller refreshFromDisk];
                if (success && needsRestart) {
                    if (!LCUpdaterShowRestartPrompt(controller, message)) {
                        LCLogDebug(@"Restart prompt not shown (host busy) after rollback: %@", message);
                    }
                    return;
                }
                [controller showAlertWithTitle:success ? LCLocalized(@"Rollback Complete") : LCLocalized(@"Rollback Failed")
                                      message:message];
            });
        }];
    }, ^{
        // Waiting card never presented: rollback did not run.
        [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                             message:LCLocalized(@"Another operation is in progress. Please try again later.")];
    });
}

- (void)openSourceEditor {
    if (_item.isSelfPlugin) {
        return; // #34: official source cannot be edited/unbound.
    }
    LCUpdaterTweakSourceViewController *page =
        [[LCUpdaterTweakSourceViewController alloc] initWithItem:_item
                                                     presetKind:nil
                                                      presetURL:nil
                                                     presetRepo:nil];
    __weak typeof(self) weakSelf = self;
    page.onSaved = ^{
        LCUpdaterTweakManageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        [[LCUpdaterTweakManager sharedManager] discardCachedUpdateResultsForRelativePath:controller->_item.relativePath];
        [controller notifyChange];
        // checkForUpdates reads _source: chain it past the
        // async refresh so a just-saved source is the one
        // checked, not the pre-edit cache.
        [controller refreshFromDiskWithCompletion:^{
            [weakSelf checkForUpdates];
        }];
    };
    page.modalPresentationStyle = UIModalPresentationPageSheet;
    LCUpdaterPresentFromHost(self, page);
}

- (void)renameCurrentItem {
    LCUpdaterTweakItem *item = _item;
    void (^onChange)(void) = _onChange;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Rename")
                                                                   message:item.isFolder ? LCLocalized(@"After renaming a folder, apps using it need to pick the folder again.") : nil
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.text = item.displayName;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Rename") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        NSString *guardKey = item.isFolder
            ? LCUpdaterFolderGuardKey(item.relativePath)
            : LCUpdaterFileGuardKey(item.relativePath);
        // Occupy the guard (not just check it) and rename
        // off-main: an install starting in between, or a
        // big folder rename on main, both raced/froze.
        NSObject *guardHolder = [[NSObject alloc] init];
        if (!LCUpdaterBeginWaitingOperation(guardKey, guardHolder)) {
            [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                                 message:LCLocalized(@"Another operation is in progress. Please try again later.")];
            return;
        }
        NSString *newName = alert.textFields.firstObject.text;
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            LCUpdaterTweakItem *renamed =
                [[LCUpdaterTweakManager sharedManager]
                    renameItem:item toName:newName error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterEndWaitingOperation(guardHolder);
                LCUpdaterTweakManageViewController *controller =
                    weakSelf;
                if (!controller) {
                    if (renamed && onChange) {
                        onChange();
                    }
                    return;
                }
                if (!renamed) {
                    [controller showError:error];
                    return;
                }
                LCUpdaterNotifyHaptic(YES);
                [controller notifyChange];
                [controller.navigationController
                    popViewControllerAnimated:YES];
            });
        });
    }]];
    LCUpdaterPresentFromHost(self, alert);
}

- (void)deleteCurrentItem {
    LCUpdaterTweakItem *item = _item;
    void (^onChange)(void) = _onChange;
    BOOL uiAddOnsSelf = LCUpdaterItemIsUIAddOnsSelf(item);
    NSString *message = uiAddOnsSelf
        ? LCLocalized(@"This is LCAppUpdater itself. After restarting LiveContainer its Update tab will disappear. You will need to import it again to get it back.")
        : item.isFolder
        ? LCLocalized(@"This will delete the whole folder and the tweaks inside it.")
        : LCLocalized(@"This will delete the tweak from the Tweaks folder.");
    NSString *title = uiAddOnsSelf
        ? LCLocalized(@"Delete LCAppUpdater?")
        : LCLocalizedFormat(@"Delete %@?", item.displayName);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Delete") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        NSString *guardKey = item.isFolder
            ? LCUpdaterFolderGuardKey(item.relativePath)
            : LCUpdaterFileGuardKey(item.relativePath);
        NSObject *guardHolder = [[NSObject alloc] init];
        if (!LCUpdaterBeginWaitingOperation(guardKey, guardHolder)) {
            [weakSelf showAlertWithTitle:LCLocalized(@"Operation Failed")
                                 message:LCLocalized(@"Another operation is in progress. Please try again later.")];
            return;
        }
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            BOOL deleted = [[LCUpdaterTweakManager sharedManager]
                deleteItem:item
                allowSelf:LCUpdaterItemIsUIAddOnsSelf(item)
                error:&error];
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterEndWaitingOperation(guardHolder);
                LCUpdaterTweakManageViewController *controller =
                    weakSelf;
                if (!controller) {
                    if (deleted && onChange) {
                        onChange();
                    }
                    return;
                }
                if (!deleted) {
                    [controller showError:error];
                    return;
                }
                LCUpdaterNotifyHaptic(YES);
                [controller notifyChange];
                [controller.navigationController
                    popViewControllerAnimated:YES];
            });
        });
    }]];
    LCUpdaterPresentFromHost(self, alert);
}

@end

@implementation LCUpdaterTweakSourceViewController {
    LCUpdaterTweakItem *_item;
    LCUpdaterTweakSource *_existing;
    NSString *_presetURL;
    NSString *_presetRepo;
    NSInteger _kindIndex; // 0 github, 1 direct, 2 deb
    UITextField *_repoField;
    UITextField *_urlField;
    UITextField *_assetField;
    UILabel *_previewLabel;
    UISegmentedControl *_kindControl;
    UILabel *_fieldsHeaderLabel;
    UIView *_githubCard;
    UIView *_urlCard;
    UIButton *_cancelButton;
    UIButton *_saveButton;
    UIStackView *_contentStack;
    UIScrollView *_scrollView;
    __weak UITextField *_focusedField;
    NSLayoutConstraint *_buttonsBottom;
    NSLayoutConstraint *_buttonsKeyboardBottom;
    UIStackView *_buttonsStack;
    BOOL _didAppear;
    BOOL _previewing;
    BOOL _matchingSHA; // 1.5.11: direct/.deb save is matching the SHA
    BOOL _savingSource; // saveSource (file read + SHA) in flight off-main
    // 1.5.16: the editor can go away while an async save step is running —
    // via Cancel or by swiping the sheet down. Both set _cancelled, and
    // every completion checks it before saving/presenting, so a dismissed
    // editor can never write a source or re-present an alert.
    BOOL _cancelled;
    // onDismissed must run exactly once per editor (the import flow chains
    // its restart prompt behind it).
    BOOL _didNotifyDismissed;
    // http tweak source: warn once per editor, never block
    // (Hui 2026-12-22, option c warn-only).
    BOOL _httpWarningConfirmed;
    NSString *_fittingCacheKey;
    CGFloat _fittingCacheTotal;
    // Sheet height maintained in viewDidLayoutSubviews.
    // Stored here, not read back from the nav controller's
    // preferredContentSize: UIKit derives that from the
    // top child and reset it, so the resolver fell back
    // to half the maximum detent and the short form sat
    // in a tall sheet with a large blank (Hui 2026-12-28).
    CGFloat _fitHeight;
}
- (void)dealloc { _cancelled = YES; self.onDismissed = nil; [[NSNotificationCenter defaultCenter] removeObserver:self]; }
- (instancetype)initWithItem:(LCUpdaterTweakItem *)item
                  presetKind:(NSString *)kind
                   presetURL:(NSString *)url
                  presetRepo:(NSString *)repo {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _item = item;
        _existing = [[LCUpdaterTweakManager sharedManager] sourceForRelativePath:item.relativePath];
        _kindIndex = 0;
        if ([kind isEqualToString:@"direct"]) {
            _kindIndex = 1;
        } else if ([kind isEqualToString:@"deb"]) {
            _kindIndex = 2;
        } else if (_existing) {
            _kindIndex = [_existing.kind isEqualToString:@"direct"] ? 1 : ([_existing.kind isEqualToString:@"deb"] ? 2 : 0);
        }
        _presetURL = url;
        _presetRepo = repo;
    }
    return self;
}
- (UITextField *)cardFieldWithPlaceholder:(NSString *)placeholder {
    UITextField *field = [[UITextField alloc] init];
    field.placeholder = placeholder;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    field.adjustsFontForContentSizeCategory = YES;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    [field.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    return field;
}
- (UIView *)inputCardWithFields:(NSArray<UITextField *> *)fields {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = LCUpdaterSurfaceColor();
    card.layer.cornerRadius = 16;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:stack];
    for (NSUInteger i = 0; i < fields.count; i++) {
        [stack addArrangedSubview:fields[i]];
        if (i + 1 < fields.count) {
            UIView *sep = [[UIView alloc] init];
            sep.backgroundColor = LCUpdaterSeparatorColor();
            sep.translatesAutoresizingMaskIntoConstraints = NO;
            [sep.heightAnchor constraintEqualToConstant:0.5].active = YES;
            [stack addArrangedSubview:sep];
        }
    }
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:4],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-4],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
    ]];
    return card;
}
- (UILabel *)sectionLabel:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    label.textColor = LCUpdaterSecondaryTextColor();
    label.adjustsFontForContentSizeCategory = YES;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    return label;
}
- (UIButton *)cardButton:(NSString *)title primary:(BOOL)primary action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *config =
        [UIButtonConfiguration filledButtonConfiguration];
    if (!primary) {
        config.baseBackgroundColor = LCUpdaterNeutralFillColor();
        config.baseForegroundColor = LCUpdaterInkColor();
    }
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.background.cornerRadius = 14;
    if (primary) {
        config.baseBackgroundColor = LCUpdaterAccentFillColor();
        config.baseForegroundColor = LCUpdaterAccentColor();
    }
    config.title = title;
    // Font through the configuration: titleLabel.font is
    // overwritten whenever UIKit reapplies it.
    config.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *
        (NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated =
                [attributes mutableCopy];
            updated[NSFontAttributeName] =
                LCScaledFont(16, UIFontWeightSemibold);
            return updated;
        };
    button.configuration = config;
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:LCScaledValue(48)].active = YES;
    [button addTarget:self action:action
     forControlEvents:UIControlEventTouchUpInside];
    return button;
}
/// Card-style editor (Hui 2026-12-28): same visual language
/// as CardAlert — title, segmented kind, input card,
/// Cancel/Save row — instead of the native grouped table
/// form in a nav controller. Presented directly as a
/// pageSheet so it rises from the bottom like every other
/// card; the nav-wrapped form plus a detent that only
/// resolved after first layout made it shrink in from the
/// top. Initial fit height is set before presentation and
/// detents are not invalidated until after first appear.
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.title = _item.displayName;
    self.view.backgroundColor = LCUpdaterPaperColor();
    UILabel *title = [[UILabel alloc] init];
    title.text = _item.displayName;
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    title.textColor = LCUpdaterInkColor();
    title.numberOfLines = 0;
    title.adjustsFontForContentSizeCategory = YES;
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    _kindControl = [[UISegmentedControl alloc] initWithItems:@[
        LCLocalized(@"GitHub"), LCLocalized(@"Direct URL"), @".deb"]];
    _kindControl.selectedSegmentIndex = _kindIndex;
    _kindControl.translatesAutoresizingMaskIntoConstraints = NO;
    [_kindControl addTarget:self action:@selector(kindChanged:)
           forControlEvents:UIControlEventValueChanged];
    // A preset (Search GitHub / import) is the user's
    // explicit new binding and wins over the existing
    // source; same-repo preset keeps the existing asset.
    BOOL presetRebind = _presetRepo.length &&
        [_presetRepo caseInsensitiveCompare:
             _existing.repo ?: @""] != NSOrderedSame;
    _repoField = [self cardFieldWithPlaceholder:@"owner/repo"];
    _repoField.accessibilityLabel =
        LCLocalized(@"GitHub Repository");
    _repoField.text = _presetRepo.length ? _presetRepo : _existing.repo;
    _assetField = [self cardFieldWithPlaceholder:
        LCLocalized(@"Asset name (optional)")];
    _assetField.accessibilityLabel =
        LCLocalized(@"Asset name (optional)");
    _assetField.text = self.presetAssetName.length
        ? self.presetAssetName
        : (presetRebind ? @"" : _existing.assetName);
    _urlField = [self cardFieldWithPlaceholder:@"https://…"];
    _urlField.accessibilityLabel =
        LCLocalized(@"Download URL");
    _urlField.keyboardType = UIKeyboardTypeURL;
    _urlField.text = _presetURL.length ? _presetURL
                                       : _existing.urlString;
    _githubCard = [self inputCardWithFields:@[_repoField, _assetField]];
    _urlCard = [self inputCardWithFields:@[_urlField]];
    _fieldsHeaderLabel = [self sectionLabel:@""];
    _previewLabel = [[UILabel alloc] init];
    _previewLabel.font = LCScaledFont(14, UIFontWeightRegular);
    _previewLabel.textColor = LCUpdaterSecondaryTextColor();
    _previewLabel.numberOfLines = 0;
    _previewLabel.adjustsFontForContentSizeCategory = YES;
    _previewLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _contentStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        title,
        [self sectionLabel:LCLocalized(@"Update Source Type")],
        _kindControl,
        _fieldsHeaderLabel,
        _githubCard,
        _urlCard,
        _previewLabel,
    ]];
    _contentStack.axis = UILayoutConstraintAxisVertical;
    _contentStack.spacing = 8;
    _contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    for (UIView *row in _contentStack.arrangedSubviews) {
        [row setContentHuggingPriority:UILayoutPriorityRequired
                               forAxis:UILayoutConstraintAxisVertical];
    }
    [_contentStack setCustomSpacing:16 afterView:title];
    [_contentStack setCustomSpacing:8 afterView:_kindControl];
    // Scrollable content (route-D M3, mirroring Unlock):
    // the sheet keeps its no-keyboard fit height while
    // the buttons ride the keyboard, so without a scroll
    // view the stack was compressed/clipped and fields
    // could hide under the keyboard.
    _scrollView = [[UIScrollView alloc] init];
    _scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    LCUpdaterHideScrollEdgeEffects(_scrollView);
    _scrollView.alwaysBounceVertical = YES;
    _scrollView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:_scrollView];
    [_scrollView addSubview:_contentStack];
    for (UITextField *field in
         @[_repoField, _assetField, _urlField]) {
        [field addTarget:self
                  action:@selector(editorFieldEditingBegan:)
        forControlEvents:UIControlEventEditingDidBegin];
        [field addTarget:self
                  action:@selector(editorFieldEditingEnded:)
        forControlEvents:UIControlEventEditingDidEnd];
    }
    _cancelButton = [self cardButton:LCLocalized(@"Cancel")
                             primary:NO action:@selector(cancel)];
    _saveButton = [self cardButton:LCLocalized(@"Save")
                           primary:YES action:@selector(saveTapped)];
    UIStackView *buttons = [[UIStackView alloc]
        initWithArrangedSubviews:@[_cancelButton, _saveButton]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.spacing = 8;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    _buttonsStack = buttons;
    [self.view addSubview:buttons];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    // Rest anchor + keyboard anchor on every OS, toggled
    // by the handler so the top clamp there applies
    // (batch5 MINOR-3, CardAlert/Unlock sibling): iOS 26
    // floating sheet rests at the view bottom (keyboard
    // guide rests 34pt higher at the safe-area bottom =
    // blank under buttons); older sheets rest at the
    // safe-area bottom, where the keyboard guide also
    // rests, so the split changes nothing at rest there.
    if (@available(iOS 26.0, *)) {
        _buttonsBottom = [buttons.bottomAnchor
            constraintEqualToAnchor:self.view.bottomAnchor constant:-12];
    } else {
        _buttonsBottom = [buttons.bottomAnchor
            constraintEqualToAnchor:safe.bottomAnchor constant:-12];
    }
    _buttonsKeyboardBottom = [buttons.bottomAnchor
        constraintEqualToAnchor:
            self.view.keyboardLayoutGuide.topAnchor constant:-12];
    _buttonsKeyboardBottom.priority =
        UILayoutPriorityRequired - 1;
    NSLayoutConstraint *buttonsWidth = [buttons.widthAnchor
        constraintEqualToAnchor:safe.widthAnchor constant:-32];
    buttonsWidth.priority = UILayoutPriorityDefaultHigh;
    UILayoutGuide *content = _scrollView.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_scrollView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_scrollView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_scrollView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_scrollView.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-12],
        [_contentStack.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [_contentStack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [_contentStack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [_contentStack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [_contentStack.widthAnchor constraintEqualToAnchor:_scrollView.frameLayoutGuide.widthAnchor constant:-32],
        [buttons.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [buttons.widthAnchor constraintLessThanOrEqualToConstant:340],
        [buttons.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16],
        [buttons.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16],
        buttonsWidth,
        _buttonsBottom,
    ]];
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(keyboardFrameChanged:)
            name:UIKeyboardWillChangeFrameNotification object:nil];
    [self refreshEditorUI];
    // Fit height before presentation: the detent resolver
    // reads _fitHeight, so the sheet rises at final size.
    // Lay out first so the stack frame height is real
    // (frame-based measure; row fitting inflated).
    self.view.frame = CGRectMake(0, 0, 390, LCScaledValue(600));
    [self.view layoutIfNeeded];
    _fitHeight = [self measuredFitHeightForWidth:390];
    self.preferredContentSize = CGSizeMake(390, _fitHeight);
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sheet =
        self.sheetPresentationController;
    sheet.prefersGrabberVisible = YES;
    sheet.preferredCornerRadius = 28;
    if (@available(iOS 16.0, *)) {
        __weak typeof(self) weakSelf = self;
        sheet.detents = @[
            [UISheetPresentationControllerDetent
                customDetentWithIdentifier:@"LCUpdaterSourceFit"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                    __strong typeof(weakSelf) strongSelf = weakSelf;
                    CGFloat height = strongSelf
                        ? strongSelf->_fitHeight : 0;
                    LCUpdaterLogDetentResolve(@"SourceEditor",
                        height, context.maximumDetentValue);
                    return MIN(LCUpdaterSanitizedCardHeight(
                                   height, LCScaledValue(320)),
                               context.maximumDetentValue);
                }]];
        sheet.selectedDetentIdentifier = @"LCUpdaterSourceFit";
    } else {
        sheet.detents = @[
            UISheetPresentationControllerDetent.mediumDetent,
            UISheetPresentationControllerDetent.largeDetent];
    }
    LCUpdaterApplySolidSheetBackground(self);
}
- (CGFloat)measuredFitHeightForWidth:(CGFloat)width {
    // Fitting cache like the sibling cards (route-D r2
    // m5): viewDidLayoutSubviews runs on every keyboard
    // animation frame, and re-measuring the whole stack
    // each pass was pure main-thread cost. Key covers
    // width, Dynamic Type, texts/hidden flags in the
    // stack, plus the bottom inset folded into the total.
    NSString *fittingKey = [LCUpdaterFittingCacheKey(
        _contentStack ? @[_contentStack] : @[],
        width, self.traitCollection)
        stringByAppendingFormat:@"|safe%.1f",
            LCUpdaterCardBottomInset(self.view)];
    if ([fittingKey isEqualToString:_fittingCacheKey]) {
        return _fittingCacheTotal;
    }
    CGFloat content = LCUpdaterStackFrameHeight(
        _contentStack, MAX(280, width - 32));
    CGFloat total = 12 + content + 12 + LCScaledValue(48) +
        12 + LCUpdaterCardBottomInset(self.view);
    _fittingCacheKey = fittingKey;
    _fittingCacheTotal = total;
    return total;
}
- (void)editorFieldEditingBegan:(UITextField *)field {
    _focusedField = field;
    [self scrollFocusedFieldIntoView];
}
- (void)editorFieldEditingEnded:(UITextField *)field {
    if (_focusedField == field) {
        _focusedField = nil;
    }
}
/// Keep the edited field above the buttons/keyboard:
/// the scroll area shrinks as the buttons ride up, and
/// a plain scroll view does not chase the first
/// responder on its own.
- (void)scrollFocusedFieldIntoView {
    UITextField *field = _focusedField;
    if (!field || !_scrollView) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)(0.35 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
        LCUpdaterTweakSourceViewController *page = weakSelf;
        if (!page || page->_focusedField != field) {
            return;
        }
        CGRect rect = [field convertRect:field.bounds
                                  toView:page->_scrollView];
        [page->_scrollView scrollRectToVisible:
            CGRectInset(rect, 0, -8) animated:YES];
    });
}
- (void)keyboardFrameChanged:(NSNotification *)note {
    if (!_buttonsKeyboardBottom) {
        return;
    }
    CGRect frame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect keyboardInView = [self.view convertRect:frame fromView:nil];
    BOOL overlaps = CGRectGetMaxX(keyboardInView) > CGRectGetMinX(self.view.bounds) &&
        CGRectGetMinX(keyboardInView) < CGRectGetMaxX(self.view.bounds);
    CGFloat overlap = overlaps
        ? MAX(0, CGRectGetMaxY(self.view.bounds) - keyboardInView.origin.y)
        : 0;
    BOOL keyboardUp = overlap > self.view.safeAreaInsets.bottom;
    // Top clamp (batch5 MINOR-3): a keyboard taller than
    // the sheet (split/floating) would pull the button
    // row above the card top and break the scroll
    // constraints. Scroll top is the safe-area top and
    // its bottom is buttons.top - 12, so the row bottom
    // may rise at most to safe-top + 12 + row height —
    // the scroll view shrinks to zero first. Expressed
    // as a constant delta on the keyboard constraint.
    CGFloat buttonsHeight =
        CGRectGetHeight(_buttonsStack.bounds);
    if (buttonsHeight <= 0) {
        buttonsHeight = LCScaledValue(48);
    }
    CGFloat keyboardTopY = overlaps
        ? keyboardInView.origin.y
        : CGRectGetHeight(self.view.bounds);
    CGFloat minBottomY = self.view.safeAreaInsets.top +
        12 + buttonsHeight;
    CGFloat clampDelta =
        MAX(0, minBottomY - (keyboardTopY - 12));
    _buttonsKeyboardBottom.constant =
        keyboardUp ? -12 + clampDelta : -12;
    // Deactivate the losing anchor first and keep the
    // keyboard anchor below required priority: activating
    // it while the rest anchor was still on made two
    // required bottom anchors conflict, Auto Layout broke
    // one, and the buttons stayed behind the keyboard
    // (IPA prompt, Hui 2026-12-28).
    if (keyboardUp) {
        _buttonsBottom.active = NO;
        _buttonsKeyboardBottom.active = YES;
    } else {
        _buttonsKeyboardBottom.active = NO;
        _buttonsBottom.active = YES;
    }
    [UIView animateWithDuration:0.25 animations:^{
        [self.view layoutIfNeeded];
    }];
    if (keyboardUp) {
        [self scrollFocusedFieldIntoView];
    }
}
/// Single refresh point replacing table reloadData:
/// kind visibility, field locking, preview status.
- (void)refreshEditorUI {
    BOOL locked = _previewing || _savingSource || _matchingSHA;
    _kindControl.selectedSegmentIndex = _kindIndex;
    _kindControl.enabled = !locked;
    _repoField.enabled = !locked;
    _assetField.enabled = !locked;
    _urlField.enabled = !locked;
    _githubCard.hidden = _kindIndex != 0;
    _urlCard.hidden = _kindIndex == 0;
    _fieldsHeaderLabel.text = _kindIndex == 0
        ? LCLocalized(@"GitHub Repository")
        : LCLocalized(@"Download URL");
    _previewLabel.hidden = !(_matchingSHA || _previewing);
    if (_matchingSHA) {
        _previewLabel.text = LCLocalized(@"Matching SHA…");
    } else if (_kindIndex == 0) {
        _previewLabel.text = LCLocalized(@"Reading Release history…");
    }
    [self.view setNeedsLayout];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) {
        return;
    }
    CGFloat total = [self measuredFitHeightForWidth:width];
    if (fabs(_fitHeight - total) > 1) {
        LCUpdaterLogCardFit(@"SourceEditor", total,
            total - 16 - LCScaledValue(48) - 16, self.view);
        _fitHeight = total;
        self.preferredContentSize = CGSizeMake(width, total);
        // No invalidateDetents before first appear: resizing
        // mid-presentation is what made the sheet shrink in
        // from the top instead of rising from the bottom.
        if (_didAppear) {
            if (@available(iOS 16.0, *)) {
                [self.sheetPresentationController invalidateDetents];
            }
        }
    }
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    _didAppear = YES;
    // 1.5.16: catch the interactive (swipe-down) dismissal. A pageSheet
    // dismissed by the user never calls any of our code, which used to
    // lose the 1.5.15 restart prompt for an import done right before.
    // The delegate is weak, so the page can point it at itself.
    self.presentationController.delegate = self;
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;
    _cancelled = YES;
    [self notifyDismissedOnce];
}
/// Runs the editor's onDismissed at most once, whatever closed the page.
- (void)notifyDismissedOnce {
    if (_didNotifyDismissed) {
        return;
    }
    _didNotifyDismissed = YES;
    if (self.onDismissed) {
        self.onDismissed();
    }
}
/// Dismisses the whole editor from its presenter. Dismissing from inside
/// the navigation controller would dismiss an alert the page happens to be
/// showing instead of the editor (UIKit dismisses the receiver's presented
/// controller), which used to leave the sheet on screen.
- (void)dismissEditorWithCompletion:(nullable void (^)(void))completion {
    UIViewController *presenter = self.presentingViewController;
    if (!presenter) {
        // Safety net: never leave the editor on screen when UIKit cannot
        // tell us who presented it.
        UIViewController *fallback = self;
        [fallback dismissViewControllerAnimated:YES completion:completion];
        return;
    }
    [presenter dismissViewControllerAnimated:YES completion:completion];
}
- (void)cancel {
    if (_matchingSHA || _savingSource) {
        // Source already saved; SHA match in flight. Cancel
        // is disabled and the sheet is modal in presentation
        // until it finishes (see matchSHAAndFinishSaving:).
        return;
    }
    _cancelled = YES;
    // Deliberately retain self in the completion: the callback must still
    // run if UIKit has already released the presented controller by the
    // time the dismissal animation finishes.
    [self dismissEditorWithCompletion:^{
        [self notifyDismissedOnce];
    }];
}
- (void)kindChanged:(UISegmentedControl *)control {
    if (_previewing || _savingSource || _matchingSHA) {
        control.selectedSegmentIndex = _kindIndex;
        return;
    }
    _kindIndex = control.selectedSegmentIndex;
    [self refreshEditorUI];
}
/// The fields still describe the source asset resolution
/// started from (defense if a lock path is bypassed).
- (BOOL)fieldsStillMatchResolvingSource:(LCUpdaterTweakSource *)source {
    if (_kindIndex != 0) {
        return NO;
    }
    NSString *owner = nil;
    NSString *repo = nil;
    NSString *input = [_repoField.text
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![LCGitHubRepo parseInput:input owner:&owner repo:&repo]) {
        return NO;
    }
    NSString *asset = [_assetField.text
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return [[NSString stringWithFormat:@"%@/%@", owner, repo]
               isEqualToString:source.repo ?: @""] &&
           asset.length == 0;
}
- (void)showErrorMessage:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Save Failed")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    LCUpdaterPresentResult(self, alert);
}
- (void)setSaveButtonTitle:(NSString *)title {
    UIButtonConfiguration *config = _saveButton.configuration;
    config.title = title;
    _saveButton.configuration = config;
}
- (void)saveTapped {
    if (_savingSource || _matchingSHA || _previewing) {
        return;
    }
    LCUpdaterTweakSource *source = [[LCUpdaterTweakSource alloc] init];
    source.installedVersion = @"";
    source.installedSHA256 = @"";
    if (_kindIndex == 0) {
        NSString *owner = nil;
        NSString *repo = nil;
        NSString *input = [_repoField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![LCGitHubRepo parseInput:input owner:&owner repo:&repo]) {
            [self showErrorMessage:LCLocalized(@"Invalid repository name. Enter owner/repo or a GitHub repository URL.")];
            return;
        }
        source.kind = @"github";
        source.repo = [NSString stringWithFormat:@"%@/%@", owner, repo];
        NSString *asset = [_assetField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        source.assetName = asset.length ? asset : nil;
    } else {
        NSString *text = [_urlField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = LCSafeURL(text, nil);
        if (!url) {
            [self showErrorMessage:LCLocalized(@"That is not a valid URL.")];
            return;
        }
        NSString *suffix = _kindIndex == 1 ? @"dylib" : @"deb";
        if (![[url.path.pathExtension lowercaseString] isEqualToString:suffix]) {
            [self showErrorMessage:LCLocalizedFormat(@"The link must end with .%@.", suffix)];
            return;
        }
        source.kind = _kindIndex == 1 ? @"direct" : @"deb";
        source.urlString = url.absoluteString;
        if (!_httpWarningConfirmed &&
            [url.scheme.lowercaseString isEqualToString:@"http"]) {
            // Warn only: plain http can be tampered with in
            // transit, but LAN/self-hosted sources are a
            // legitimate use, so saving stays available.
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Insecure HTTP Source")
                                 message:LCLocalized(@"This source uses plain HTTP, so the download can be modified in transit. Save it anyway?")
                          preferredStyle:UIAlertControllerStyleAlert];
            __weak __typeof(self) weakSelf = self;
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Cancel")
                          style:UIAlertActionStyleCancel
                        handler:nil]];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Save Anyway")
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                            LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
                            if (!strongSelf || strongSelf->_cancelled) {
                                return;
                            }
                            strongSelf->_httpWarningConfirmed = YES;
                            [strongSelf saveTapped];
                        }]];
            LCUpdaterPresentResult(self, alert);
            return;
        }
    }
    if (_kindIndex == 0 && !source.assetName.length) {
        // 1.5.11: no asset name — fetch the Release's tweak asset
        // list (.dylib/.deb) so the user picks the right one
        // instead of silently taking the first (one repo can
        // hold several tweaks).
        [self resolveGitHubAssetAndSave:source];
        return;
    }
    if (_kindIndex != 0) {
        // 1.5.11: direct/.deb — match the SHA before dismissing, so the
        // list's re-check (onSaved) does not report a phantom update.
        // 1.5.19: only do this for a new or changed target. Re-saving the
        // same source keeps its existing baseline (and must not overwrite
        // the reset state left by a rollback).
        BOOL needsSHAMatch = !_existing || ![_existing hasSameIdentityAsSource:source] ||
            self.additionalItems.count > 0;
        __weak typeof(self) weakSelf = self;
        [self saveConfiguredSource:source
                     presetVersion:nil
                        completion:^(BOOL saved) {
            LCUpdaterTweakSourceViewController *controller = weakSelf;
            if (!controller || !saved) return;
            LCUpdaterNotifyHaptic(YES);
            if (needsSHAMatch) {
                [controller matchSHAAndFinishSaving:source];
            } else {
                [controller dismissAndNotifySaved];
            }
        }];
        return;
    }
    [self finishSavingSource:source];
}
/// saveSource fillMissingSHA reads + hashes the installed
/// file (and each sibling's): off-main, completion on main
/// after the write lands — matchSHA / dismiss / onSaved
/// must not race ahead of the saved source. Sheet is modal
/// + Cancel/Save disabled while in flight, like matchSHA.
- (void)saveConfiguredSource:(LCUpdaterTweakSource *)source
               presetVersion:(nullable NSString *)presetVersion
                  completion:(void (^)(BOOL saved))completion {
    if (_savingSource) {
        return;
    }
    _savingSource = YES;
    _cancelButton.enabled = NO;
    [self setSaveButtonTitle:LCLocalized(@"Saving…")];
    _saveButton.enabled = NO;
    self.modalInPresentation = YES;
    NSString *relativePath = _item.relativePath;
    NSArray<LCUpdaterTweakItem *> *siblings =
        self.additionalItems ?: @[];
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    // The file may have been moved/deleted outside the
    // app while the editor was open: saving then wrote
    // an orphan binding the next same-name file would
    // be prompted to claim (route-C m26). Refuse and
    // stay in the editor instead.
    NSString *root =
        [[LCUpdaterTweakManager sharedManager] tweaksRootPath];
    BOOL (^pathExists)(NSString *) = ^BOOL(NSString *path) {
        return root.length && path.length &&
            [[NSFileManager defaultManager]
                fileExistsAtPath:
                    [root stringByAppendingPathComponent:path]];
    };
    if (!pathExists(relativePath)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweakSourceViewController *controller =
                weakSelf;
            if (controller) {
                controller->_savingSource = NO;
                controller->_cancelButton.enabled = YES;
                [controller setSaveButtonTitle:
                    LCLocalized(@"Save")];
                controller->_saveButton.enabled = YES;
                controller.modalInPresentation = NO;
                [controller showErrorMessage:LCLocalized(
                    @"The tweak file to replace was not found.")];
            }
            if (completion) {
                completion(NO);
            }
        });
        return;
    }
    // 1.5.19: source identity may only be final after async asset
    // resolution, so reconcile here. Re-saving the same target keeps its
    // installed version/SHA and HEAD baseline; changing the target clears
    // them and must not backfill the SHA from the old target's cached state.
    // Re-read the bound source now, not the editor-open
    // snapshot: an install/sync/follow toggle landing while
    // the editor was open must not be rolled back by
    // Prepare copying the stale snapshot's fields.
    LCUpdaterTweakSource *existing =
        [[LCUpdaterTweakManager sharedManager]
            sourceForRelativePath:relativePath];
    BOOL allowBackfill = LCUpdaterPrepareTweakSourceForSave(source, existing);
    if (presetVersion.length && !source.installedVersion.length) {
        source.installedVersion = presetVersion;
    }
    // The manager can refuse (secondary instance, symlink
    // component, type mismatch, public HTTP): discarding
    // the BOOL dismissed with a "Saved" toast over a
    // binding that never landed. Stay in the editor.
    BOOL mainSaved =
        [[LCUpdaterTweakManager sharedManager] saveSource:source
                                      forRelativePath:relativePath
                                       fillMissingSHA:allowBackfill];
    if (!mainSaved) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweakSourceViewController *controller =
                weakSelf;
            if (controller) {
                controller->_savingSource = NO;
                controller->_cancelButton.enabled = YES;
                [controller setSaveButtonTitle:
                    LCLocalized(@"Save")];
                controller->_saveButton.enabled = YES;
                controller.modalInPresentation = NO;
                [controller showErrorMessage:LCLocalized(
                    @"The update source could not be saved.")];
            }
            if (completion) {
                completion(NO);
            }
        });
        return;
    }
    NSUInteger siblingFailures = 0;
    // Multi-dylib .deb: bind every sibling extracted from the
    // same package to the same source, each with its own copy
    // (installed SHA/HEAD state is per-file). A sibling that
    // already has a source keeps it — never silently rebind.
    for (LCUpdaterTweakItem *sibling in siblings) {
        if ([sibling.relativePath isEqualToString:relativePath] ||
            !pathExists(sibling.relativePath) ||
            [[LCUpdaterTweakManager sharedManager]
                sourceForRelativePath:sibling.relativePath]) {
            continue;
        }
        LCUpdaterTweakSource *copy = [[LCUpdaterTweakSource alloc] init];
        copy.kind = source.kind;
        copy.repo = source.repo;
        copy.urlString = source.urlString;
        copy.assetName = source.assetName;
        copy.installedVersion = source.installedVersion ?: @"";
        copy.installedSHA256 = @"";
        // Same package, same user intent: siblings used to
        // lose Follow/Ignore the main binding carried.
        copy.followed = source.followed;
        copy.ignored = source.followed ? NO : source.ignored;
        BOOL siblingBackfill =
            LCUpdaterPrepareTweakSourceForSave(copy, nil);
        if (![[LCUpdaterTweakManager sharedManager] saveSource:copy
                                          forRelativePath:sibling.relativePath
                                           fillMissingSHA:siblingBackfill]) {
            siblingFailures++;
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        LCUpdaterTweakSourceViewController *controller = weakSelf;
        if (controller) {
            controller->_savingSource = NO;
            controller->_cancelButton.enabled = YES;
            [controller setSaveButtonTitle:LCLocalized(@"Save")];
            controller->_saveButton.enabled = YES;
            controller.modalInPresentation = NO;
            if (siblingFailures) {
                // Main binding saved; some siblings did
                // not. Single-line toast (the editor is
                // about to dismiss on completion(YES), so
                // an alert here would be torn down).
                LCUpdaterShowToastGlobal(
                    LCLocalizedFormat(
                        @"%lu tweak(s) could not be saved.",
                        (unsigned long)siblingFailures),
                    LCUpdaterToastStyleWarning);
            }
        }
        if (completion) {
            completion(YES);
        }
    });
    });
}
- (void)finishSavingSource:(LCUpdaterTweakSource *)source {
    // 1.5.14: a GitHub import knows the Release version it came from.
    // Record it, otherwise the first check treats an unknown installed
    // version as newer and offers the same version as an update
    // (infoFromSelection) unless the release happens to carry a digest.
    __weak typeof(self) weakSelf = self;
    [self saveConfiguredSource:source
                 presetVersion:self.presetInstalledVersion
                    completion:^(BOOL saved) {
        LCUpdaterTweakSourceViewController *controller = weakSelf;
        if (!controller || !saved) return;
        LCUpdaterNotifyHaptic(YES);
        [controller dismissAndNotifySaved];
    }];
}
- (void)dismissAndNotifySaved {
    // Same reasoning as -cancel: keep the callbacks alive across the
    // dismissal, they are the only signal that the save finished.
    [self dismissEditorWithCompletion:^{
        LCUpdaterShowToastGlobal(LCLocalized(@"Saved"),
                                 LCUpdaterToastStyleSuccess);
        if (self.onSaved) {
            self.onSaved();
        }
        [self notifyDismissedOnce];
    }];
}
- (void)resolveGitHubAssetAndSave:(LCUpdaterTweakSource *)source {
    _previewing = YES;
    _saveButton.enabled = NO;
    [self refreshEditorUI];
    NSString *preferredName = _item.displayName;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] fetchTweakAssetNamesForRepo:source.repo
        completion:^(NSArray<NSString *> *names,
                     LCUpdaterRepoAssetOptions assets, NSError *error) {
        (void)assets;
        LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // 1.5.16: the user may have cancelled (or swiped the sheet away)
        // while the Release history was loading. Do not save a source the
        // user no longer wants, and never present an alert on a page that
        // is already gone.
        if (strongSelf->_cancelled) {
            return;
        }
        strongSelf->_previewing = NO;
        strongSelf->_saveButton.enabled = YES;
        [strongSelf refreshEditorUI];
        if (![strongSelf fieldsStillMatchResolvingSource:source]) {
            [strongSelf showErrorMessage:LCLocalized(
                @"The source changed while loading. "
                 @"Save again to use the new values.")];
            return;
        }
        if (error || !names) {
            // Listing failed: do not silently save without
            // an asset. Stay in the editor so the user can
            // type an asset name or retry.
            [strongSelf showErrorMessage:
                LCUpdaterLocalizedErrorMessage(error) ?:
                LCLocalized(@"Could not list release assets. "
                             @"Enter an asset name or try again.")];
            return;
        }
        NSString *matchingName = nil;
        for (NSString *name in names) {
            if ([name caseInsensitiveCompare:preferredName] == NSOrderedSame) {
                matchingName = name;
                break;
            }
        }
        if (matchingName.length) {
            source.assetName = matchingName;
            strongSelf->_assetField.text = matchingName;
            [strongSelf finishSavingSource:source];
            return;
        }
        if (names.count == 1) {
            source.assetName = names.firstObject;
            strongSelf->_assetField.text = names.firstObject;
            [strongSelf finishSavingSource:source];
            return;
        }
        if (names.count == 0) {
            [strongSelf showErrorMessage:LCLocalized(@"This repository has no .dylib or .deb file in its recent releases. For an .ipa repo, add it as an app source instead.")];
            return;
        }
        // Async completion: queue for a free host (a dialog
        // may have opened while the asset list loaded).
        LCUpdaterPushChoiceWhenFree(strongSelf, LCLocalized(@"Choose Asset"), names, ^(NSInteger index) {
            LCUpdaterTweakSourceViewController *controller = weakSelf;
            if (!controller || controller->_cancelled ||
                index < 0 || index >= (NSInteger)names.count) return;
            if (![controller fieldsStillMatchResolvingSource:source]) {
                [controller showErrorMessage:LCLocalized(
                    @"The source changed while loading. "
                     @"Save again to use the new values.")];
                return;
            }
            source.assetName = names[(NSUInteger)index];
            controller->_assetField.text = source.assetName;
            [controller finishSavingSource:source];
        });
    }];
}
- (void)matchSHAAndFinishSaving:(LCUpdaterTweakSource *)source {
    (void)source;
    _matchingSHA = YES;
    // Saving state: the source is already written and the
    // SHA match must finish (or fail) before dismissal, or
    // the list re-check reports a phantom update. Cancel
    // disabled, swipe-down blocked, Save reads Saving….
    _cancelButton.enabled = NO;
    [self setSaveButtonTitle:LCLocalized(@"Saving…")];
    _saveButton.enabled = NO;
    self.modalInPresentation = YES;
    [self refreshEditorUI];
    // Multi-dylib .deb: every bound sibling needs its own SHA
    // match (the .deb check hashes the dylib matching each
    // file name), run one at a time so downloads never race.
    NSMutableArray<LCUpdaterTweakItem *> *items =
        [NSMutableArray arrayWithObject:_item];
    for (LCUpdaterTweakItem *sibling in self.additionalItems ?: @[]) {
        if (![sibling.relativePath isEqualToString:_item.relativePath]) {
            [items addObject:sibling];
        }
    }
    [self matchSHAForItems:items index:0 failure:nil];
}
- (void)matchSHAForItems:(NSArray<LCUpdaterTweakItem *> *)items
                   index:(NSUInteger)index
                 failure:(nullable NSString *)failure {
    if (index >= items.count) {
        if (_cancelled) {
            return;
        }
        _matchingSHA = NO;
        _cancelButton.enabled = YES;
        [self setSaveButtonTitle:LCLocalized(@"Save")];
        _saveButton.enabled = YES;
        self.modalInPresentation = NO;
        [self refreshEditorUI];
        if (failure.length) {
            // The source is saved; only the SHA match failed. Tell the
            // user, then dismiss — the re-check may still report an
            // update until the file is reinstalled once.
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"SHA Match Failed")
                                                                           message:failure
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            __weak typeof(self) weakSelf = self;
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                [weakSelf dismissAndNotifySaved];
            }]];
            LCUpdaterPresentResult(self, alert);
            return;
        }
        [self dismissAndNotifySaved];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterTweakManager sharedManager] autoMatchSHAForItem:items[index] completion:^(BOOL success, NSString *message) {
        LCUpdaterTweakSourceViewController *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // 1.5.16: cancelled/dismissed while the SHA was being matched. The
        // source is already saved at this point, so there is nothing to
        // undo — just do not dismiss again or show an alert over the
        // caller's page.
        if (strongSelf->_cancelled) {
            return;
        }
        [strongSelf matchSHAForItems:items
                               index:index + 1
                             failure:failure.length ? failure
                                 : (success ? nil : message)];
    }];
}
@end
