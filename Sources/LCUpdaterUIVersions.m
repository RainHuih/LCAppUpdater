// LCAppUpdater — Versions UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

/// Full-text secondary page (Hui 2026-12-31 scheme B):
/// What's New / version notes / About push here; detail
/// keeps 3-line preview + More only. Title 28 left16,
/// body 13 left16 right16, Translate/Show Original.
@interface LCUpdaterNotesPageViewController : UIViewController
@property (nonatomic, copy) NSString *pageTitle;
@property (nonatomic, copy) NSString *originalText;
@property (nonatomic, copy) NSString *translatedText;
@end
@implementation LCUpdaterNotesPageViewController {
    UITextView *_textView;
    UIButton *_translateButton;
    BOOL _showingTranslation;
    BOOL _translating;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.navigationItem.title = @"";
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    UILabel *title = [[UILabel alloc] init];
    title.text = self.pageTitle;
    title.font = LCScaledFont(28, UIFontWeightBold);
    title.textColor = LCUpdaterInkColor();
    title.numberOfLines = 0;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:title];
    _translateButton =
        [UIButton buttonWithType:UIButtonTypeSystem];
    _translateButton.translatesAutoresizingMaskIntoConstraints = NO;
    _translateButton.contentHorizontalAlignment =
        UIControlContentHorizontalAlignmentLeading;
    [_translateButton setTitleColor:LCUpdaterAccentColor()
                           forState:UIControlStateNormal];
    _translateButton.titleLabel.font =
        LCScaledFont(13, UIFontWeightSemibold);
    [_translateButton addTarget:self
                         action:@selector(toggleTranslation)
               forControlEvents:UIControlEventTouchUpInside];
    [scroll addSubview:_translateButton];
    _textView = [[UITextView alloc] init];
    _textView.editable = NO;
    _textView.selectable = YES;
    _textView.scrollEnabled = NO;
    _textView.backgroundColor = [UIColor clearColor];
    _textView.textContainerInset = UIEdgeInsetsZero;
    _textView.textContainer.lineFragmentPadding = 0;
    _textView.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:_textView];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:guide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor],
        [title.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16],
        [title.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16],
        [title.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16],
        [title.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32],
        [_translateButton.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [_translateButton.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:8],
        [_textView.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [_textView.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [_textView.topAnchor constraintEqualToAnchor:_translateButton.bottomAnchor constant:8],
        [_textView.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-32],
    ]];
    _showingTranslation = self.translatedText.length > 0;
    [self render];
}
- (void)render {
    NSString *text = _showingTranslation &&
            self.translatedText.length
        ? self.translatedText : self.originalText;
    NSAttributedString *attributed =
        LCNotesAttributedString(text);
    if (attributed.length) {
        _textView.attributedText = attributed;
    } else {
        _textView.font = LCScaledFont(13, UIFontWeightRegular);
        _textView.textColor = LCUpdaterSecondaryTextColor();
        _textView.text = text;
    }
    BOOL canTranslate = LCUpdaterTranslationEnabled();
    _translateButton.hidden = !canTranslate;
    [_translateButton setTitle:
        _translating ? LCLocalized(@"Translating…")
        : _showingTranslation
            ? LCLocalized(@"Show Original")
            : LCLocalized(@"Translate")
                       forState:UIControlStateNormal];
    _translateButton.enabled = !_translating;
}
- (void)toggleTranslation {
    if (_showingTranslation) {
        _showingTranslation = NO;
        [self render];
        return;
    }
    if (self.translatedText.length) {
        _showingTranslation = YES;
        [self render];
        return;
    }
    _translating = YES;
    [self render];
    __weak typeof(self) weakSelf = self;
    LCUpdaterTranslateText(self.originalText,
        LCUpdaterTranslationTargetLanguage(),
        ^(NSString *result, NSString *__unused error) {
        LCUpdaterNotesPageViewController *page = weakSelf;
        if (!page) {
            return;
        }
        page->_translating = NO;
        if (result.length) {
            page.translatedText = result;
            page->_showingTranslation = YES;
        }
        [page render];
    });
}
@end

/// Description collapse is by rendered lines, not
/// characters: >500 characters that fit in 6 lines
/// showed a Show More that changed nothing, and <=500
/// characters of short lines displayed in full.
/// Plain-text measure at the cell font; markdown styling
/// shifts it by a line at most. Width <= 0 (not laid out
/// yet) keeps the old character fallback.
static BOOL LCDescriptionExceedsCollapsedLines(
    NSString *text, CGFloat width) {
    if (!text.length) {
        return NO;
    }
    if (width < 1.0) {
        return text.length > 500;
    }
    UIFont *font = LCScaledFont(13, UIFontWeightRegular);
    CGRect rect = [text boundingRectWithSize:
        CGSizeMake(width, CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin |
                NSStringDrawingUsesFontLeading
        attributes:@{NSFontAttributeName: font}
        context:nil];
    return ceil(CGRectGetHeight(rect) / font.lineHeight) > 6;
}

static BOOL LCNotesExceedsLines(NSString *text,
                                CGFloat width,
                                NSUInteger lines) {
    if (!text.length || width < 1.0) {
        return text.length > 180;
    }
    UIFont *font = LCScaledFont(13, UIFontWeightRegular);
    CGRect rect = [text boundingRectWithSize:
        CGSizeMake(width, CGFLOAT_MAX)
        options:NSStringDrawingUsesLineFragmentOrigin |
                NSStringDrawingUsesFontLeading
        attributes:@{NSFontAttributeName: font}
        context:nil];
    return ceil(CGRectGetHeight(rect) / font.lineHeight) >
        (CGFloat)lines;
}


/// Expanded-notes box (Hui 2026-12-31 scheme A): inline
/// expansion capped at 40% of screen height, long text
/// scrolls inside the box, Less collapses. Neutral fill,
/// radius 16, padding 12; cap rounded down to a multiple
/// of 4. Shared by What's New / version notes / About.
@interface LCUpdaterNotesBoxView : UIView
- (void)configureWithAttributedText:(NSAttributedString *)text
                              width:(CGFloat)width;
- (void)clear;
@end
@implementation LCUpdaterNotesBoxView {
    UITextView *_textView;
    NSLayoutConstraint *_heightConstraint;
    CGFloat _configuredWidth;
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = LCUpdaterNeutralFillColor();
        self.layer.cornerRadius = 16;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.translatesAutoresizingMaskIntoConstraints = NO;
        _textView = [[UITextView alloc] init];
        _textView.editable = NO;
        _textView.selectable = YES;
        _textView.backgroundColor = [UIColor clearColor];
        _textView.textContainerInset = UIEdgeInsetsZero;
        _textView.textContainer.lineFragmentPadding = 0;
        _textView.showsVerticalScrollIndicator = YES;
        _textView.translatesAutoresizingMaskIntoConstraints = NO;
        [self addSubview:_textView];
        _heightConstraint =
            [self.heightAnchor constraintEqualToConstant:48];
        [NSLayoutConstraint activateConstraints:@[
            _heightConstraint,
            [_textView.leadingAnchor
                constraintEqualToAnchor:self.leadingAnchor
                               constant:12],
            [_textView.trailingAnchor
                constraintEqualToAnchor:self.trailingAnchor
                               constant:-12],
            [_textView.topAnchor
                constraintEqualToAnchor:self.topAnchor
                               constant:12],
            [_textView.bottomAnchor
                constraintEqualToAnchor:self.bottomAnchor
                               constant:-12],
        ]];
    }
    return self;
}
- (void)configureWithAttributedText:(NSAttributedString *)text
                              width:(CGFloat)width {
    if (![_textView.attributedText
            isEqualToAttributedString:text ?: 
                [[NSAttributedString alloc] init]]) {
        _textView.attributedText = text;
        _configuredWidth = 0;
    }
    [self updateHeightForWidth:width > 0 ? width
                                         : self.bounds.size.width];
}
- (void)clear {
    _textView.attributedText = nil;
    _configuredWidth = 0;
}
- (void)updateHeightForWidth:(CGFloat)width {
    if (width < 48 ||
        fabs(width - _configuredWidth) < 0.5) {
        return;
    }
    _configuredWidth = width;
    CGSize fit = [_textView sizeThatFits:
        CGSizeMake(width - 24, CGFLOAT_MAX)];
    CGFloat contentHeight = ceil(fit.height / 4) * 4 + 24;
    CGFloat cap = floor(UIScreen.mainScreen.bounds.size.height
                        * 0.4 / 4) * 4;
    _heightConstraint.constant =
        MIN(contentHeight, MAX(cap, 48));
    _textView.scrollEnabled = contentHeight > cap;
    if (!_textView.scrollEnabled) {
        _textView.contentOffset = CGPointZero;
    }
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [self updateHeightForWidth:self.bounds.size.width];
}
@end

#pragma mark - Version history cell

@interface LCUpdaterVersionCell : UITableViewCell
@property (nonatomic, strong) UIImageView *tileView;
@property (nonatomic, strong) UILabel *versionLabel;
@property (nonatomic, strong) UILabel *badgeLabel;
@property (nonatomic, strong) UILabel *betaBadgeLabel;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UILabel *notesLabel;
@property (nonatomic, strong) UIButton *actionButton;
@property (nonatomic, strong) UIButton *expandButton;
@property (nonatomic, strong) UIButton *translateButton;
@property (nonatomic, strong) UIStackView *notesActionsStack;
@property (nonatomic, strong) LCUpdaterNotesBoxView *notesBox;
@property (nonatomic, copy) void (^actionHandler)(void);
@property (nonatomic, copy) void (^expandHandler)(void);
@property (nonatomic, copy) void (^translateHandler)(void);
- (void)setNotesExpanded:(BOOL)expanded hasMore:(BOOL)hasMore;
- (void)setTranslateTitle:(nullable NSString *)title;
/// Same title+style+category as last applied: skip the
/// pill restyle (font/colors/title sets) on reconfigure.
- (void)setActionTitle:(nullable NSString *)title
                 style:(LCPillStyle)style;
/// Prototype version row brick: 44 r12 light tint fill +
/// tint glyph, centered by the tile renderer.
- (void)setTileSymbol:(NSString *)symbol tint:(UIColor *)tint;
@end

@implementation LCUpdaterVersionCell {
    NSString *_translateTitleShown;
    BOOL _translateTitleValid;
    BOOL _notesExpandedShown;
    BOOL _notesHasMoreShown;
    BOOL _notesStateValid;
    NSString *_notesCategoryShown;
    BOOL _notesEnglishShown;
    NSString *_actionTitleShown;
    LCPillStyle _actionStyleShown;
    NSString *_actionCategoryShown;
    BOOL _actionStateValid;
}
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = LCUpdaterPaperColor();
        _tileView = [[UIImageView alloc] init];
        _tileView.translatesAutoresizingMaskIntoConstraints = NO;
        _tileView.contentMode = UIViewContentModeScaleAspectFit;
        _tileView.clipsToBounds = YES;
        _tileView.layer.cornerRadius = 12;
        _tileView.layer.cornerCurve = kCACornerCurveContinuous;
        _tileView.isAccessibilityElement = NO;
        [self.contentView addSubview:_tileView];
        _versionLabel = [[UILabel alloc] init];
        _versionLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        _versionLabel.textColor = LCUpdaterInkColor();
        _versionLabel.adjustsFontForContentSizeCategory = YES;
        _versionLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _badgeLabel = [[UILabel alloc] init];
        LCStyleCurrentBadge(_badgeLabel);
        _badgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        LCActivateFixedSize(_badgeLabel, kCurrentBadgeWidth, kCurrentBadgeHeight);
        // Beta badge mirrors the app-cell badge (UICells):
        // list rows already flag beta targets, the detail
        // version row itself carried no marker.
        _betaBadgeLabel = [[UILabel alloc] init];
        _betaBadgeLabel.text = @"Beta";
        _betaBadgeLabel.font = LCScaledFont(11, UIFontWeightSemibold);
        _betaBadgeLabel.textColor = LCUpdaterTileOrangeColor();
        _betaBadgeLabel.backgroundColor =
            [LCUpdaterTileOrangeColor() colorWithAlphaComponent:0.14];
        _betaBadgeLabel.textAlignment = NSTextAlignmentCenter;
        _betaBadgeLabel.layer.cornerRadius = 8;
        _betaBadgeLabel.layer.cornerCurve = kCACornerCurveContinuous;
        _betaBadgeLabel.clipsToBounds = YES;
        _betaBadgeLabel.hidden = YES;
        _betaBadgeLabel.adjustsFontForContentSizeCategory = YES;
        _betaBadgeLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [_betaBadgeLabel setContentHuggingPriority:UILayoutPriorityRequired
                                          forAxis:UILayoutConstraintAxisHorizontal];
        [_betaBadgeLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                        forAxis:UILayoutConstraintAxisHorizontal];
        [_betaBadgeLabel.widthAnchor constraintGreaterThanOrEqualToConstant:40].active = YES;
        // Floor, not fixed (mirrors UICells, route-D m7):
        // the font scales with Dynamic Type, so a fixed
        // 16 height clipped the glyphs at AX sizes.
        [_betaBadgeLabel.heightAnchor constraintGreaterThanOrEqualToConstant:16].active = YES;
        _metaLabel = [[UILabel alloc] init];
        _metaLabel.font = LCScaledFont(12, UIFontWeightRegular);
        _metaLabel.textColor = LCUpdaterSecondaryTextColor();
        _metaLabel.numberOfLines = 1;
        _metaLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        _metaLabel.adjustsFontForContentSizeCategory = YES;
        _metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _notesLabel = [[UILabel alloc] init];
        _notesLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _notesLabel.textColor = LCUpdaterSecondaryTextColor();
        _notesLabel.numberOfLines = 3;
        _notesLabel.adjustsFontForContentSizeCategory = YES;
        _notesLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _actionButton = LCUpdaterMakeRoundActionButtonWithSize(kLCDensityLargeRound);
        [_actionButton addTarget:self action:@selector(handleAction) forControlEvents:UIControlEventTouchUpInside];
        _expandButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _expandButton.translatesAutoresizingMaskIntoConstraints = NO;
        _expandButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        UIButtonConfiguration *expandConfig = [UIButtonConfiguration plainButtonConfiguration];
        expandConfig.contentInsets = NSDirectionalEdgeInsetsMake(4, 0, 4, 8);
        expandConfig.baseForegroundColor = LCUpdaterAccentColor();
        expandConfig.title = LCLocalized(@"More");
        _expandButton.configuration = expandConfig;
        _expandButton.titleLabel.font = LCScaledFont(13, UIFontWeightSemibold);
        _expandButton.hidden = YES;
        [_expandButton addTarget:self action:@selector(handleExpand) forControlEvents:UIControlEventTouchUpInside];
        _translateButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _translateButton.translatesAutoresizingMaskIntoConstraints = NO;
        _translateButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        UIButtonConfiguration *translateConfig = [UIButtonConfiguration plainButtonConfiguration];
        translateConfig.contentInsets = NSDirectionalEdgeInsetsMake(4, 0, 4, 8);
        translateConfig.baseForegroundColor = LCUpdaterAccentColor();
        translateConfig.title = LCLocalized(@"Translate");
        _translateButton.configuration = translateConfig;
        _translateButton.titleLabel.font = LCScaledFont(13, UIFontWeightSemibold);
        _translateButton.hidden = YES;
        [_translateButton addTarget:self action:@selector(handleTranslate) forControlEvents:UIControlEventTouchUpInside];
        UIStackView *notesActions = [[UIStackView alloc] initWithArrangedSubviews:@[_expandButton, _translateButton]];
        _notesActionsStack = notesActions;
        notesActions.axis = UILayoutConstraintAxisHorizontal;
        notesActions.spacing = 16;
        notesActions.translatesAutoresizingMaskIntoConstraints = NO;
        UIStackView *header = [[UIStackView alloc] initWithArrangedSubviews:@[_versionLabel, _badgeLabel, _betaBadgeLabel]];
        header.axis = UILayoutConstraintAxisHorizontal;
        header.alignment = UIStackViewAlignmentCenter;
        header.spacing = 8;
        header.translatesAutoresizingMaskIntoConstraints = NO;
        [_versionLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [_versionLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        [self.contentView addSubview:header];
        _notesBox = [[LCUpdaterNotesBoxView alloc] init];
        _notesBox.hidden = YES;
        // Expanded box full width left16 (Hui 2026-12-31
        // A); meta/notes/actions keep text column x72 via
        // 56pt stack margins (72-16).
        UIStackView *textStack = [[UIStackView alloc]
            initWithArrangedSubviews:@[_metaLabel,
                                       _notesLabel]];
        textStack.axis = UILayoutConstraintAxisVertical;
        textStack.alignment = UIStackViewAlignmentLeading;
        textStack.spacing = 4;
        textStack.layoutMargins =
            UIEdgeInsetsMake(0, 56, 0, 0);
        textStack.layoutMarginsRelativeArrangement = YES;
        textStack.translatesAutoresizingMaskIntoConstraints = NO;
        // Less/Translate at left16 with the box.
        UIStackView *body = [[UIStackView alloc] initWithArrangedSubviews:@[textStack, _notesBox, notesActions]];
        body.axis = UILayoutConstraintAxisVertical;
        body.alignment = UIStackViewAlignmentLeading;
        body.spacing = 4;
        body.translatesAutoresizingMaskIntoConstraints = NO;
        self.contentView.clipsToBounds = YES;
        [self.contentView addSubview:body];
        [self.contentView addSubview:_actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [_tileView.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [_tileView.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [_tileView.widthAnchor constraintEqualToConstant:kLCDensityLargeIcon],
            [_tileView.heightAnchor constraintEqualToConstant:kLCDensityLargeIcon],
            [_tileView.bottomAnchor constraintLessThanOrEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY],
            [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:kLCDensityLargeRow],
            [header.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:72],
            [header.topAnchor constraintEqualToAnchor:self.contentView.topAnchor constant:kCellPaddingY],
            [header.trailingAnchor constraintEqualToAnchor:_actionButton.leadingAnchor constant:-kTextButtonGap],
            [header.heightAnchor constraintGreaterThanOrEqualToConstant:20],
            [_actionButton.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [_actionButton.centerYAnchor constraintEqualToAnchor:header.centerYAnchor],
            [body.leadingAnchor constraintEqualToAnchor:self.contentView.leadingAnchor constant:kCellMargin],
            [body.trailingAnchor constraintEqualToAnchor:self.contentView.trailingAnchor constant:-kCellMargin],
            [body.topAnchor constraintEqualToAnchor:header.bottomAnchor constant:4],
            [body.bottomAnchor constraintEqualToAnchor:self.contentView.bottomAnchor constant:-kCellPaddingY],
            [textStack.widthAnchor constraintEqualToAnchor:body.widthAnchor],
            [_metaLabel.widthAnchor constraintEqualToAnchor:body.widthAnchor constant:-56],
            [_notesLabel.widthAnchor constraintEqualToAnchor:body.widthAnchor constant:-56],
            [_notesBox.widthAnchor constraintEqualToAnchor:body.widthAnchor],
            [notesActions.widthAnchor constraintEqualToAnchor:body.widthAnchor]
        ]];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    // Multiline label intrinsic height is computed at
    // preferredMaxLayoutWidth, not at the width
    // constraint: without this the expanded (0-line)
    // notes label can report its collapsed height and
    // the row never grows (ExpandDiag 2026-12-28:
    // toggle+reload executed, visual height unchanged).
    CGFloat width = _notesLabel.bounds.size.width;
    if (width > 1.0 &&
        fabs(_notesLabel.preferredMaxLayoutWidth - width) > 0.5) {
        _notesLabel.preferredMaxLayoutWidth = width;
    }
    CGFloat metaWidth = _metaLabel.bounds.size.width;
    if (metaWidth > 1.0 &&
        fabs(_metaLabel.preferredMaxLayoutWidth - metaWidth) > 0.5) {
        _metaLabel.preferredMaxLayoutWidth = metaWidth;
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    // Beta badge: re-derive font + pill radius at the new
    // category (its height floor lets it grow past 16;
    // mirrors the app-cell badge in UICells).
    _betaBadgeLabel.font = LCScaledFont(11, UIFontWeightSemibold);
    _betaBadgeLabel.layer.cornerRadius =
        MAX(8, _betaBadgeLabel.font.lineHeight / 2);
}
/// Expand/Translate are ~24pt tall text buttons inside
/// nested stacks: the stacks' bounds clip hit testing
/// before ExpandedHitButton's expanded pointInside can
/// run, so the 44pt region never existed and taps just
/// above/below the glyphs fell through to the cell.
/// Route the expanded frame (visual size unchanged)
/// here at the cell level, which hit-tests first.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit || hit == _actionButton ||
        [hit isDescendantOfView:_actionButton]) {
        return hit;
    }
    for (UIButton *button in @[_expandButton, _translateButton]) {
        if (button.hidden || !button.enabled ||
            !button.userInteractionEnabled) {
            continue;
        }
        CGRect frame = [button convertRect:button.bounds toView:self];
        CGRect expanded = CGRectInset(
            LCUpdaterExpandedHitFrame(frame), -8, 0);
        if (CGRectContainsPoint(expanded, point)) {
            return button;
        }
    }
    return hit;
}
- (void)handleAction {
    if (self.actionHandler) {
        LCUpdaterLightHaptic();
        self.actionHandler();
    }
}
- (void)handleExpand {
    LCLogDebug(@"ExpandDiag tap handler=%d", self.expandHandler != nil);
    if (self.expandHandler) {
        self.expandHandler();
    }
}
- (void)handleTranslate {
    if (self.translateHandler) {
        self.translateHandler();
    }
}
- (void)setTranslateTitle:(NSString *)title {
    if (_translateTitleValid &&
        ((_translateTitleShown == title) ||
         [_translateTitleShown isEqualToString:title ?: @""])) {
        return;
    }
    _translateTitleValid = YES;
    _translateTitleShown = [title copy];
    _translateButton.hidden = !title.length;
    if (title.length) {
        UIButtonConfiguration *config = _translateButton.configuration;
        config.title = title;
        _translateButton.configuration = config;
        _translateButton.accessibilityLabel = title;
        _translateButton.enabled = ![title isEqualToString:LCLocalized(@"Translating…")];
    }
}
- (void)setNotesExpanded:(BOOL)expanded hasMore:(BOOL)hasMore {
    // Expand/Collapse title is localized + scaled inside:
    // category/language are part of the shown state.
    NSString *category = UIApplication.sharedApplication
        .preferredContentSizeCategory ?: @"";
    BOOL english = LCUpdaterUsesEnglish();
    if (_notesStateValid && _notesExpandedShown == expanded &&
        _notesHasMoreShown == hasMore &&
        [_notesCategoryShown isEqualToString:category] &&
        _notesEnglishShown == english) {
        return;
    }
    _notesStateValid = YES;
    _notesExpandedShown = expanded;
    _notesHasMoreShown = hasMore;
    _notesCategoryShown = [category copy];
    _notesEnglishShown = english;
    _notesLabel.numberOfLines = expanded ? 0 : 3;
    _expandButton.hidden = !hasMore;
    UIButtonConfiguration *config = _expandButton.configuration;
    config.title = expanded ? LCLocalized(@"Less") : LCLocalized(@"More");
    _expandButton.configuration = config;
    _expandButton.accessibilityLabel = config.title;
}
- (void)setActionTitle:(NSString *)title style:(LCPillStyle)style {
    NSString *category = UIApplication.sharedApplication
        .preferredContentSizeCategory ?: @"";
    if (_actionStateValid && _actionStyleShown == style &&
        [_actionTitleShown isEqualToString:title ?: @""] &&
        [_actionCategoryShown isEqualToString:category]) {
        return;
    }
    _actionStateValid = YES;
    _actionTitleShown = [title copy];
    _actionStyleShown = style;
    _actionCategoryShown = [category copy];
    LCUpdaterStyleRoundActionButton(_actionButton, title, style);
    _actionButton.accessibilityLabel = title;
}
- (void)setTileSymbol:(NSString *)symbol tint:(UIColor *)tint {
    _tileView.image = LCUpdaterIconTileImage(symbol, tint);
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.tileView.image = nil;
    self.betaBadgeLabel.hidden = YES;
    self.actionHandler = nil;
    self.expandHandler = nil;
    self.translateHandler = nil;
    self.notesBox.hidden = YES;
    [self.notesBox clear];
    self.notesBox.alpha = 1.0;
    self.notesLabel.alpha = 1.0;
    [self setTranslateTitle:nil];
    [self setNotesExpanded:NO hasMore:NO];
    self.actionButton.transform = CGAffineTransformIdentity;
    self.actionButton.alpha = 1.0;
    self.actionButton.accessibilityLabel = nil;
}
@end



/// What's New body cell (prototype p10): latest-version
/// notes, 3-line default, More/Less + Translate actions
/// at the 16 left line, 13pt secondary text.
@interface LCUpdaterWhatsNewCell : UITableViewCell
@property (nonatomic, strong) UILabel *notesLabel;
@property (nonatomic, strong) UIButton *expandButton;
@property (nonatomic, strong) UIButton *translateButton;
@property (nonatomic, strong) UIStackView *actionsStack;
@property (nonatomic, strong) LCUpdaterNotesBoxView *notesBox;
@property (nonatomic, copy) void (^expandHandler)(void);
@property (nonatomic, copy) void (^translateHandler)(void);
@end
@implementation LCUpdaterWhatsNewCell
- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    self = [super initWithStyle:style reuseIdentifier:reuseIdentifier];
    if (self) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = LCUpdaterPaperColor();
        _notesLabel = [[UILabel alloc] init];
        _notesLabel.font = LCScaledFont(13, UIFontWeightRegular);
        _notesLabel.textColor = LCUpdaterSecondaryTextColor();
        _notesLabel.numberOfLines = 3;
        _notesLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _notesLabel.adjustsFontForContentSizeCategory = YES;
        _notesLabel.translatesAutoresizingMaskIntoConstraints = NO;
        _expandButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _translateButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        for (UIButton *button in @[_expandButton, _translateButton]) {
            button.translatesAutoresizingMaskIntoConstraints = NO;
            button.contentHorizontalAlignment =
                UIControlContentHorizontalAlignmentLeading;
            UIButtonConfiguration *config =
                [UIButtonConfiguration plainButtonConfiguration];
            config.contentInsets =
                NSDirectionalEdgeInsetsMake(4, 0, 4, 8);
            config.baseForegroundColor = LCUpdaterAccentColor();
            button.configuration = config;
            button.titleLabel.font =
                LCScaledFont(13, UIFontWeightSemibold);
            button.hidden = YES;
        }
        [_expandButton addTarget:self
                          action:@selector(handleExpand)
                forControlEvents:UIControlEventTouchUpInside];
        [_translateButton addTarget:self
                             action:@selector(handleTranslate)
                   forControlEvents:UIControlEventTouchUpInside];
        _actionsStack = [[UIStackView alloc]
            initWithArrangedSubviews:@[_expandButton,
                                       _translateButton]];
        _actionsStack.axis = UILayoutConstraintAxisHorizontal;
        _actionsStack.spacing = 16;
        _actionsStack.translatesAutoresizingMaskIntoConstraints = NO;
        _notesBox = [[LCUpdaterNotesBoxView alloc] init];
        _notesBox.hidden = YES;
        UIStackView *body = [[UIStackView alloc]
            initWithArrangedSubviews:@[_notesLabel,
                                       _notesBox,
                                       _actionsStack]];
        body.axis = UILayoutConstraintAxisVertical;
        body.alignment = UIStackViewAlignmentLeading;
        body.spacing = 4;
        body.translatesAutoresizingMaskIntoConstraints = NO;
        [self.contentView addSubview:body];
        [NSLayoutConstraint activateConstraints:@[
            [body.leadingAnchor
                constraintEqualToAnchor:self.contentView.leadingAnchor
                               constant:16],
            [body.trailingAnchor
                constraintEqualToAnchor:self.contentView.trailingAnchor
                               constant:-16],
            [body.topAnchor
                constraintEqualToAnchor:self.contentView.topAnchor
                               constant:4],
            [body.bottomAnchor
                constraintEqualToAnchor:self.contentView.bottomAnchor
                               constant:-8],
            [_notesLabel.widthAnchor
                constraintEqualToAnchor:body.widthAnchor],
            [_notesBox.widthAnchor
                constraintEqualToAnchor:body.widthAnchor],
        ]];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = _notesLabel.bounds.size.width;
    if (width > 1.0 &&
        fabs(_notesLabel.preferredMaxLayoutWidth - width) > 0.5) {
        _notesLabel.preferredMaxLayoutWidth = width;
    }
}
- (void)handleExpand {
    if (self.expandHandler) {
        self.expandHandler();
    }
}
- (void)handleTranslate {
    if (self.translateHandler) {
        self.translateHandler();
    }
}
- (void)prepareForReuse {
    [super prepareForReuse];
    self.expandHandler = nil;
    self.translateHandler = nil;
    self.notesLabel.attributedText = nil;
    self.notesLabel.text = nil;
    self.notesBox.hidden = YES;
    [self.notesBox clear];
    self.notesBox.alpha = 1.0;
    self.notesLabel.alpha = 1.0;
    self.expandButton.hidden = YES;
    self.translateButton.hidden = YES;
}
@end

/// Detail hero card (prototype p10): gradient r24,
/// purple base from frame one (cold-start rule).
@interface LCUpdaterDetailHeroView : UIView
@property (nonatomic, strong) CAGradientLayer *gradient;
@end
@implementation LCUpdaterDetailHeroView
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = LCUpdaterAccentSolidColor();
        self.layer.cornerRadius = 24;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.masksToBounds = YES;
        _gradient = [CAGradientLayer layer];
        _gradient.actions = @{@"bounds": [NSNull null],
                              @"position": [NSNull null],
                              @"contents": [NSNull null]};
        _gradient.colors = @[
            (id)LCUpdaterAccentSolidColor().CGColor,
            (id)LCUpdaterTilePurpleColor().CGColor,
            (id)LCUpdaterHeroGradientEndColor().CGColor];
        _gradient.locations = @[@0, @0.55, @1];
        _gradient.startPoint = CGPointMake(0, 0);
        _gradient.endPoint = CGPointMake(1, 1);
        [self.layer insertSublayer:_gradient atIndex:0];
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    _gradient.frame = self.bounds;
}
@end

#pragma mark - Versions

/// Collapsed version history shows only the latest few rows (plus the
/// current/target rows, pinned into the visible set) so the sections
/// below stay reachable; the section footer expands to the full list.
static const NSUInteger kLCUpdaterCollapsedVersionCount = 3;

/// Same-value label writes: reassigning identical text /
/// attributed text invalidates layout on every reload pass.
static void LCSetLabelTextIfChanged(UILabel *label, NSString *text) {
    if (label.text != text &&
        ![label.text isEqualToString:text ?: @""]) {
        label.text = text;
    }
}
static void LCSetLabelAttributedIfChanged(UILabel *label,
                                          NSAttributedString *text) {
    if (label.attributedText != text &&
        ![label.attributedText isEqualToAttributedString:
            text ?: [[NSAttributedString alloc] init]]) {
        label.attributedText = text;
    }
}

/// candidate bundle == already-trimmed-lowercase target,
/// without allocating trim+lowercase per library app.
/// ASCII fast path is exact (lowercaseString folds ASCII
/// A-Z only there); anything else falls back to the
/// original trim+lowercase comparison.
static BOOL LCBundledIDMatchesNormalized(NSString *candidate,
                                         NSString *normalized) {
    if (!candidate.length || !normalized.length) {
        return NO;
    }
    NSUInteger length = candidate.length;
    if (length == normalized.length) {
        BOOL ascii = YES;
        BOOL equal = YES;
        for (NSUInteger i = 0; i < length; i++) {
            unichar c = [candidate characterAtIndex:i];
            unichar t = [normalized characterAtIndex:i];
            if (c > 127 || t > 127) { ascii = NO; break; }
            if (c >= 'A' && c <= 'Z') { c += 'a' - 'A'; }
            if (c != t) { equal = NO; }
        }
        if (ascii) {
            return equal;
        }
    } else {
        // Length differs: only surrounding whitespace can
        // still match after trimming. No whitespace at
        // either end means trimmed == raw, so no match.
        NSCharacterSet *space =
            [NSCharacterSet whitespaceAndNewlineCharacterSet];
        if (![space characterIsMember:
                [candidate characterAtIndex:0]] &&
            ![space characterIsMember:
                [candidate characterAtIndex:length - 1]]) {
            return NO;
        }
    }
    return [LCTrimmedBundleIdentifier(candidate).lowercaseString
        isEqualToString:normalized];
}

typedef NS_ENUM(NSInteger, LCUpdaterVersionsSectionKind) {
    LCUpdaterVersionsSectionWhatsNew = 0,
    LCUpdaterVersionsSectionSources,
    LCUpdaterVersionsSectionVersions,
    LCUpdaterVersionsSectionDescription,
    LCUpdaterVersionsSectionCopy,
};


/// CADisplayLink retains its target; route through a weak
/// proxy so the transition frame sampler can never keep the
/// detail page alive.
@interface LCUpdaterWeakDisplayLinkTarget : NSObject
@property (nonatomic, weak) id target;
@property (nonatomic, assign) SEL selector;
- (void)tick:(CADisplayLink *)link;
@end
@implementation LCUpdaterWeakDisplayLinkTarget
- (void)tick:(CADisplayLink *)link {
    id target = self.target;
    if (target && [target respondsToSelector:self.selector]) {
        ((void (*)(id, SEL, CADisplayLink *))objc_msgSend)(
            target, self.selector, link);
    } else {
        [link invalidate];
    }
}
@end

@interface LCUpdaterVersionsViewController ()
    <UITableViewDataSourcePrefetching>
- (LCUpdaterVersionsSectionKind)sectionKindAtIndex:(NSInteger)section;
- (void)translateNotesForRow:(NSInteger)versionIndex
                     version:(LCSourceVersion *)version
                      manual:(BOOL)manual;
- (void)reloadVersionRow:(NSInteger)versionIndex
                animated:(BOOL)animated;
- (BOOL)tableCountsMatchCachedCounts;
- (BOOL)coalescedReloadCanRunAllowingTracking:(BOOL)allowTracking;
- (LCUpdaterTargetResolution *)rowResolutionForVersion:
    (LCSourceVersion *)version;
@end

@implementation LCUpdaterVersionsViewController {
    NSString *_pageTitle;
    LCInstalledApp *_installed;
    NSArray<LCSourceVersion *> *_versions;
    LCAppUpdateMatch *_match;
    NSString *_bundleIdentifier;
    NSURL *_iconURL;
    LCUpdaterTargetResolution *_resolution;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    BOOL _directSource;
    NSMutableSet<NSNumber *> *_expandedRows;
    NSMutableSet<NSNumber *> *_fullNotesRows;
    BOOL _whatsNewExpanded;
    NSMutableDictionary<NSNumber *, NSString *> *_translatedNotes;
    /// LRU order for _translatedNotes (oldest first), capped
    /// by count and total characters in storeTranslatedNotes:
    /// a long history page otherwise retained every row's
    /// full translation (up to the 262k output cap each) for
    /// the page's lifetime.
    NSMutableArray<NSNumber *> *_translatedNotesOrder;
    NSMutableSet<NSNumber *> *_translationHidden;
    NSMutableSet<NSNumber *> *_translatingRows;
    NSMutableSet<NSNumber *> *_autoTranslateAttempted;
    /// Earliest re-auto time per row after a queue-full /
    /// breaker rejection cleared its attempted flag.
    NSMutableDictionary<NSNumber *, NSDate *>
        *_autoTranslateRetryAfter;
    /// Breaker auto-retries already armed, keyed by config
    /// fingerprint + row text (not row index: index reuse
    /// with different notes must not inherit a spent
    /// budget). Capped by
    /// LCUpdaterTranslationMaxBreakerAutoRetries; reset on
    /// success and cleared with the rest of the translation
    /// state on snapshot/source/config change.
    NSMutableDictionary<NSString *, NSNumber *>
        *_autoTranslateBreakerRetries;
    /// Config epoch/fingerprint this page's translation
    /// state belongs to. Either moving (settings edit,
    /// key rotation, backup restore) clears attempted /
    /// retry / displayed translations and re-autos under
    /// the new config.
    uint64_t _translationConfigEpoch;
    NSString *_translationConfigFingerprint;
    /// Coalesced auto-retry wakeup: one dispatch_after for
    /// the earliest retry stamp (token-superseded when an
    /// earlier stamp lands), generation-checked on fire.
    /// Without it a queue-full/breaker rejection on a static
    /// page never re-fired until a natural reload/scroll.
    NSDate *_autoRetryWakeupDate;
    NSUInteger _autoRetryWakeupToken;
    /// Bumped whenever _versions is replaced (snapshot
    /// refresh / source switch): row indexes are reused by
    /// the new list, so a translation completing after the
    /// swap must not land on (or alert over) a different
    /// version's row.
    NSUInteger _translationGeneration;
    LCUpdaterDescriptionTranslator *_descriptionTranslator;
    BOOL _showAllVersions;
    BOOL _descriptionExpanded;
    BOOL _descriptionRevealed;
    /// Long-description verdict cache (text identity +
    /// width + category): numberOfRows asks repeatedly
    /// and measuring up to 20k chars per ask is the cost
    /// the cache avoids.
    NSString *_descriptionLongCacheText;
    CGFloat _descriptionLongCacheWidth;
    NSString *_descriptionLongCacheCategory;
    BOOL _descriptionLongCacheValue;
    NSArray<NSNumber *> *_collapsedVersionIndexes;
    NSInteger _selectedSourceIndex;
    /// Archived IPAs scanned once per page load/reload, only when
    /// a version actually needs the actual-size fallback (every
    /// declared size present = no scan at all). Invalidated on
    /// snapshot refresh and on return to the page.
    NSArray<LCUpdaterArchivedIPA *> *_archivedIPAsCache;
    /// Content signature of _archivedIPAsCache: a return
    /// appearance re-checks archives async and reloads
    /// only when this moves (no unconditional rescan).
    NSString *_archivedSignature;
    BOOL _archivedIPAsLoaded;
    BOOL _archivedScanInFlight;
    NSUInteger _archivedScanGeneration;
    /// Generation that owns _archivedScanInFlight: a stale
    /// completion clears it only if it still owns it, and
    /// a generation-mismatched completion must clear it
    /// (else inFlight sticks YES and no scan ever reruns).
    NSUInteger _archivedScanInFlightGeneration;
    /// First appearance already painted from viewDidLoad;
    /// viewWillAppear must not schedule a full header+table
    /// rebuild for it (that flush landed right after the push
    /// transition: reloadData -> header -> reloadData).
    BOOL _hasAppearedOnce;
    /// Coalesced-reload state (#38): translation-driven
    /// reloads (description/notes landing, snapshot refresh,
    /// header rebuilds) never touch the table synchronously.
    /// They set these dirty flags and schedule ONE flush on
    /// the next main-queue turn; the flush itself waits until
    /// the page has appeared and no transition is running, so
    /// a burst of completions during the push transition
    /// becomes a single reloadData after viewDidAppear
    /// instead of stacked reloadData/reloadRows inside the
    /// transition (the beta.3 overview crash).
    BOOL _pendingReloadData;
    BOOL _pendingHeaderRebuild;
    /// Version indexes owing a row-only reload (translation
    /// start/finish): merged into one reloadRows in the
    /// flush instead of a full reloadData per burst.
    NSMutableSet<NSNumber *> *_pendingRowReloads;
    BOOL _coalescedReloadScheduled;
    BOOL _transitionFlushHooked;
    BOOL _viewAppeared;
    /// Snapshot staged until the coalesced flush: mutating the
    /// model (_versions/_sourceApps/sections) while the table
    /// still holds the old cached counts lets UIKit ask for a
    /// stale row index against the new, shorter list (OOB).
    /// The model applies atomically inside the flush, in the
    /// same turn as the reloadData that publishes it.
    LCUpdaterSnapshot *_pendingSnapshot;
    /// Generation of the latest off-main match-index warmup
    /// (snapshotDidRefresh:). Bumped on main, read atomically
    /// on the warmup queue (same pattern as Browse's
    /// _applyFilterGeneration) so a superseded snapshot's
    /// queued warmup aborts instead of building an index
    /// nobody will query.
    NSUInteger _matchIndexWarmupGeneration;
    /// Warmup (match index + picker/rebind precompute) for
    /// the staged snapshot: the flush defers (async retry,
    /// capped) while it runs instead of waiting on the
    /// match-index build lock on the main thread.
    __weak LCUpdaterSnapshot *_warmupSnapshot;
    BOOL _warmupDone;
    NSUInteger _warmupWaitRetries;
    __weak LCUpdaterSnapshot *_warmupWaitSnapshot;
    /// Picker group + rebound source precomputed off-main
    /// in the warmup, validated against the exact inputs
    /// applySnapshotModel: would scan with.
    __weak LCUpdaterSnapshot *_pickerStashSnapshot;
    __weak LCSourceApp *_pickerStashOld;
    NSString *_pickerStashBundle;
    BOOL _pickerStashHadPicker;
    BOOL _pickerStashDirect;
    BOOL _pickerStashGroupComputed;
    NSArray<LCSourceApp *> *_pickerStashGroup;
    LCSourceApp *_pickerStashRebound;
    BOOL _pickerStashValid;
    /// Blocked-flush poll count (backoff + hard cap).
    NSUInteger _flushPollCount;
    /// Async pin scan token (collapsedVersionIndexes).
    NSUInteger _pinScanToken;
    /// Header same-value signature of the last built header.
    NSString *_headerSignature;
    /// UI language at last appearance/apply: a language
    /// switch while covered is the one return-appearance
    /// change no other gate sees.
    NSString *_lastLanguageToken;
    /// Measured row heights by content key (see
    /// heightCacheKeyForIndexPath:): AutomaticDimension
    /// re-measured every row on every reload/scroll pass.
    NSMutableDictionary<NSIndexPath *, NSNumber *> *_rowHeightCache;
    /// Per-version meta line + display identity, keyed by
    /// version identity and validated against the fields
    /// they render (date/size/asset/state/language/map
    /// identity fields): cell config re-formatted and
    /// re-derived the canonical source identity per dequeue.
    NSMutableDictionary<NSValue *, NSDictionary *> *_metaCache;
    /// Canonical source key per version identity (locked
    /// row check), validated by source URL string.
    NSMutableDictionary<NSValue *, NSDictionary *>
        *_canonicalKeyCache;
    NSUInteger _cachedVersionsHash;
    NSArray<LCSourceVersion *> *_cachedVersionsHashFor;
    uint64_t _rowHeightStampHash;
    /// Rendered-notes cache keyed by source-text identity
    /// (entry retains the text, so the pointer key cannot
    /// be recycled under it): markdown render + preview
    /// truncation + needs-translation, per expanded state
    /// and content-size category.
    NSMutableDictionary<NSValue *, NSDictionary *>
        *_notesRenderCache;
    /// Insertion order for _notesRenderCache FIFO
    /// eviction: the old cap cleared the whole cache at
    /// 49 entries, so scrolling back re-rendered every
    /// row's markdown from scratch.
    NSMutableArray<NSValue *> *_notesRenderCacheOrder;
    /// Translation config snapshot for cell configuration
    /// bursts (one reloadData configures many rows):
    /// enabled/target/has-key re-read at most every 100ms
    /// instead of per cell.
    NSTimeInterval _translationSnapshotAt;
    BOOL _translationSnapshotEnabled;
    NSString *_translationSnapshotTarget;
    BOOL _translationSnapshotHasKey;
    /// Picker ordinal per source app (identity-keyed),
    /// built with _sourcePickerCounts.
    NSDictionary<NSValue *, NSNumber *> *_sourcePickerOrdinals;
    /// An animated row reload is in flight; a coalesced
    /// reloadData must not land inside that animation.
    BOOL _rowAnimationInFlight;
    /// Per-version single-resolution cache, keyed by version
    /// object identity and validated against the exact
    /// _versions array + installed version/build it was built
    /// for. First paint previously re-resolved every version
    /// beyond the collapsed head (pin scan) plus every visible
    /// row, each allocating source/candidate and re-evaluating
    /// the download URL policy on the main thread inside the
    /// push transition.
    NSMutableDictionary<NSValue *, LCUpdaterTargetResolution *>
        *_rowResolutionCache;
    NSArray<LCSourceVersion *> *_rowResolutionCacheVersions;
    NSString *_rowResolutionCacheInstalledKey;
    NSTimeInterval _detailTimingStart;
    NSUInteger _navButtonsToken;
    NSString *_hasDescriptionCacheFor;
    BOOL _hasDescriptionCached;
    NSArray<LCSourceApp *> *_sourcePickerCountsFor;
    NSDictionary<NSString *, NSNumber *> *_sourcePickerCounts;
    /// Archived-size index prebuilt when the scan lands
    /// (off-main, beside the scan): displaySizeForVersion:
    /// is a lookup, not a per-cell archive scan. Invalidated
    /// with _archivedIPAsCache.
    NSDictionary<NSString *, NSDictionary *> *_archivedSizeIndex;
    /// Locked-app cache keyed by _versions/_match/
    /// selectedSourceApp identity (+ direct flag): the
    /// needs-unlock scan over the locked app's versions,
    /// the locked version set, and its canonical source key
    /// are computed once per model identity instead of per
    /// cell (containsObject: was a linear scan per row).
    NSArray<LCSourceVersion *> *_lockedCacheVersions;
    LCAppUpdateMatch *_lockedCacheMatch;
    LCSourceApp *_lockedCacheSelected;
    BOOL _lockedCacheDirect;
    BOOL _lockedCacheValid;
    LCSourceApp *_lockedCachedApp;
    NSSet<NSValue *> *_lockedCachedVersionSet;
    NSString *_lockedCachedSourceKey;
    /// Last snapshot this page's model was built/applied
    /// from (sealed display signature + state generation):
    /// an identical re-broadcast dedupes in
    /// snapshotDidRefresh: instead of staging a flush that
    /// rebuilds the model, clears expanded/translation
    /// state, and first-pays the match index on the main
    /// thread. Weak snapshot: identity dedupe must never
    /// retain a superseded library.
    __weak LCUpdaterSnapshot *_lastAppliedSnapshot;
    NSString *_lastAppliedSignature;
    NSUInteger _lastAppliedGeneration;
    BOOL _lastAppliedValid;
    NSUInteger _snapshotDedupeCount;
    /// Nav-menu scan dedupe key (snapshot/generation/model
    /// identity/language of the last scan started): will/
    /// did/apply calls with the same key reuse the in-flight
    /// or applied menu instead of rescanning the library
    /// off-main three times per appearance. Follow/ignore
    /// toggles bump the state generation, so their refresh
    /// always rescans.
    __weak LCUpdaterSnapshot *_navScanSnapshot;
    __weak LCAppUpdateMatch *_navScanMatch;
    __weak LCSourceApp *_navScanSelected;
    __weak NSArray<LCSourceApp *> *_navScanSourceApps;
    __weak LCInstalledApp *_navScanInstalled;
    NSString *_navScanBundle;
    NSUInteger _navScanGeneration;
    BOOL _navScanEnglish;
    BOOL _navScanValid;
    /// DetailTiming evidence: first layout once, and the
    /// first-screen cell-configuration aggregate (n/avg/max
    /// logged at first viewDidAppear, then stopped).
    BOOL _firstLayoutLogged;
    NSUInteger _cellConfigCount;
    double _cellConfigTotalMs;
    double _cellConfigMaxMs;
    BOOL _cellConfigAggregateLogged;
    /// Transition frame sampler (DetailTiming): display-link
    /// frame count / worst frame gap + layout-pass count
    /// between viewWillAppear and transition completion.
    /// Splits "animator duration is long" (duration=~550ms,
    /// gaps ~8-17ms) from "main thread drags the animation"
    /// (duration=~350ms, gaps >> frame interval).
    CADisplayLink *_transitionDisplayLink;
    LCUpdaterWeakDisplayLinkTarget *_transitionLinkTarget;
    NSUInteger _transitionFrames;
    double _transitionLastFrameTs;
    double _transitionMaxGapMs;
    NSUInteger _transitionLayouts;
    /// Per-frame jitter measurement (Hui 2026-12-26: stop
    /// guessing, find the root cause): every display-link
    /// frame during the push transition and for 0.6s after
    /// it completes, buffer offset/insets/header geometry;
    /// dumped to the log when sampling stops so per-frame
    /// log IO cannot perturb the timing being measured.
    /// The frame where a value steps is the jitter frame,
    /// and which value stepped names the mechanism.
    NSMutableData *_transitionFrameSamples;
    double _transitionSamplerStartTs;
}
- (instancetype)initWithTitle:(NSString *)title
                    installed:(LCInstalledApp *)installed
                     versions:(NSArray<LCSourceVersion *> *)versions
                        match:(LCAppUpdateMatch *)match
           bundleIdentifier:(NSString *)bundleIdentifier
                      iconURL:(NSURL *)iconURL {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) {
        _pageTitle = [title copy];
        // Title + large-title mode at init, not viewDidLoad:
        // the nav bar must know both before the push
        // transition starts, or the top bar cross-fades from
        // the root page's hidden/large state late (Hui:
        // top display delay, 2026-12-25).
        self.title = _pageTitle.length ? _pageTitle
            : LCLocalized(@"Version History");
        // Prototype p10: kicker + big title in the header,
        // nav bar carries only back + menu/gear.
        self.navigationItem.title = @"";
        self.navigationItem.backButtonTitle = _pageTitle;
        self.navigationItem.largeTitleDisplayMode =
            UINavigationItemLargeTitleDisplayModeNever;
        _installed = installed;
        _versions = [versions copy] ?: @[];
        _match = match;
        // Installed identity wins over the source-declared
        // bundle: a bound source declaring nil/Y for installed
        // X must key install/ignore/follow/alias flows by X.
        _bundleIdentifier = [LCTrimmedBundleIdentifier(
            installed.bundleIdentifier.length
                ? installed.bundleIdentifier : bundleIdentifier) copy];
        _iconURL = iconURL;
        _expandedRows = [NSMutableSet set];
        _fullNotesRows = [NSMutableSet set];
        _translatedNotes = [NSMutableDictionary dictionary];
        _translatedNotesOrder = [NSMutableArray array];
        _translationHidden = [NSMutableSet set];
        _translatingRows = [NSMutableSet set];
        _autoTranslateAttempted = [NSMutableSet set];
        _autoTranslateRetryAfter = [NSMutableDictionary dictionary];
        _autoTranslateBreakerRetries =
            [NSMutableDictionary dictionary];
        _descriptionTranslator = [[LCUpdaterDescriptionTranslator alloc] init];
    }
    return self;
}
- (void)logDetailTiming:(NSString *)stage {
    if (_detailTimingStart > 0) {
        LCLogDebug(@"DetailTiming %@: %.1fms versions=%lu",
            stage,
            ([NSDate timeIntervalSinceReferenceDate] -
             _detailTimingStart) * 1000.0,
            (unsigned long)_versions.count);
    }
}
- (void)viewDidLoad {
    _detailTimingStart = [NSDate timeIntervalSinceReferenceDate];
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    [self logDetailTiming:@"viewDidLoad-super"];
    self.title = _pageTitle.length ? _pageTitle : LCLocalized(@"Version History");
    self.navigationItem.title = @"";
    self.navigationItem.backButtonTitle = _pageTitle;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    // Navigation buttons (Follow claim scan over the whole
    // snapshot) are deferred to viewDidAppear: they are not
    // needed for the first frame and must not delay the push.
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 128;
    LCApplyCardSectionInset(self.tableView);
    [self.tableView registerClass:[LCUpdaterVersionCell class] forCellReuseIdentifier:@"ver"];
    [self.tableView registerClass:[LCUpdaterWhatsNewCell class] forCellReuseIdentifier:@"whatsnew"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.prefetchDataSource = self;
    _displayMap = self.sourceDisplayMap ?:
        LCUpdaterSourceDisplayMap([LCUpdaterService sharedService].latestSnapshot);
    _sourceApps = self.sourceApps.count > 1 ? self.sourceApps : nil;
    _selectedSourceIndex = -1;
    if (_sourceApps) {
        // Default to the aggregate target's source (the merged
        // entry's representative), else the first source.
        for (NSUInteger i = 0; i < _sourceApps.count; i++) {
            if (_sourceApps[i] == self.selectedSourceApp) {
                _selectedSourceIndex = (NSInteger)i;
                break;
            }
        }
        if (_selectedSourceIndex < 0) {
            _selectedSourceIndex = 0;
            self.selectedSourceApp = _sourceApps[0];
            _versions = self.selectedSourceApp.versions ?: @[];
        }
    }
    _directSource = self.selectedSourceApp != nil;
    if (_directSource) {
        _resolution = LCUpdaterResolveSourceTargetForInstalledBundle(
            LCUpdaterTargetSourceFromSourceApp(self.selectedSourceApp),
            _installed.bundleIdentifier,
            _installed.version, _installed.buildVersion);
    } else {
        _resolution = _match ? LCUpdaterResolutionForMatch(_match)
            : LCUpdaterResolveAggregateTarget(@[], _installed.version, _installed.buildVersion);
    }
    // Capture the snapshot this page was built from, when
    // identity proves it: the presenter resolved match/
    // selected/installed out of the then-latest snapshot,
    // and those exact objects are still in the latest one.
    // A re-broadcast of that snapshot (badge poll, refresh
    // completion) then dedupes in snapshotDidRefresh:
    // instead of staging the flush that first-paid the
    // match index (~310ms) right after the push. A refresh
    // that landed between construction and load fails the
    // identity check and captures nothing, so its apply is
    // never deduped away.
    LCUpdaterSnapshot *builtFrom =
        [LCUpdaterService sharedService].latestSnapshot;
    // Every non-nil model object must be identical in the
    // latest snapshot: a progressive publish reuses
    // unchanged library apps, so selected-app identity
    // alone could capture a newer snapshot than the match/
    // installed the page was actually built from.
    BOOL derivedFromLatest = NO;
    if (builtFrom &&
        (self.selectedSourceApp || _match || _installed)) {
        // (Count guards: indexOfObjectIdenticalTo: on a nil
        // array returns 0, which is not NSNotFound.)
        BOOL selectedOK = !self.selectedSourceApp ||
            (builtFrom.library.count &&
             [builtFrom.library indexOfObjectIdenticalTo:
                 self.selectedSourceApp] != NSNotFound);
        BOOL matchOK = !_match ||
            (builtFrom.updates.count &&
             [builtFrom.updates indexOfObjectIdenticalTo:
                 _match] != NSNotFound) ||
            (builtFrom.upToDate.count &&
             [builtFrom.upToDate indexOfObjectIdenticalTo:
                 _match] != NSNotFound);
        BOOL installedOK = !_installed ||
            (_match && _installed == _match.installed) ||
            (builtFrom.installedApps.count &&
             [builtFrom.installedApps indexOfObjectIdenticalTo:
                 _installed] != NSNotFound) ||
            (builtFrom.unmatchedApps.count &&
             [builtFrom.unmatchedApps indexOfObjectIdenticalTo:
                 _installed] != NSNotFound);
        derivedFromLatest = selectedOK && matchOK && installedOK;
    }
    if (derivedFromLatest) {
        _lastAppliedSnapshot = builtFrom;
        _lastAppliedSignature = builtFrom.displaySignature;
        _lastAppliedGeneration = builtFrom.stateGeneration;
        _lastAppliedValid = YES;
    }
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(contentSizeCategoryDidChange:)
                                                 name:UIContentSizeCategoryDidChangeNotification
                                               object:nil];
    // A refresh (above all a post-unlock one) replaces the library
    // objects this page captured; rebind instead of staying locked
    // on the stale selectedSourceApp/_versions/_resolution.
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(snapshotDidRefresh:)
                                                 name:LCUpdaterSnapshotDidRefreshNotification
                                               object:nil];
    [self logDetailTiming:@"viewDidLoad-preHeader"];
    [self reloadAppHeader];
    [self logDetailTiming:@"viewDidLoad-done"];
}
- (void)dealloc {
    [self stopTransitionFrameSampler];
    [_descriptionTranslator cancelPendingTranslation];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)didReceiveMemoryWarning {
    [super didReceiveMemoryWarning];
    // Drop retained translations/caches; visible labels keep
    // their rendered text until the coalesced reload below
    // republishes originals. No auto re-translate is armed:
    // attempted flags stay, manual Translate still works.
    [self clearTranslatedNotes];
    [_notesRenderCache removeAllObjects];
    [_notesRenderCacheOrder removeAllObjects];
    [_metaCache removeAllObjects];
    [_canonicalKeyCache removeAllObjects];
    [_rowHeightCache removeAllObjects];
    [_translationHidden removeAllObjects];
    [_descriptionTranslator clearCachedTranslation];
    [self invalidateArchivedIPAs];
    [self scheduleCoalescedReloadData:YES header:YES];
}
/// Translated notes for a row, LRU-touched, or nil.
- (NSString *)translatedNotesForKey:(NSNumber *)key {
    NSString *notes = _translatedNotes[key];
    if (notes) {
        [_translatedNotesOrder removeObject:key];
        [_translatedNotesOrder addObject:key];
    }
    return notes;
}
- (void)clearTranslatedNotes {
    [_translatedNotes removeAllObjects];
    [_translatedNotesOrder removeAllObjects];
}
/// Clear every piece of row translation state (displayed
/// translations, attempted flags, retry stamps/budgets,
/// wakeup) and drop in-flight completions via the
/// generation. Shared by snapshot/source swaps (callers
/// add their own expanded/show-all resets) and config
/// changes.
- (void)clearRowTranslationState {
    [self clearTranslatedNotes];
    [_translationHidden removeAllObjects];
    [_translatingRows removeAllObjects];
    [_autoTranslateAttempted removeAllObjects];
    [_autoTranslateRetryAfter removeAllObjects];
    [_autoTranslateBreakerRetries removeAllObjects];
    _autoRetryWakeupToken++;
    _autoRetryWakeupDate = nil;
    _translationGeneration++;
}
/// Detect a translation config change (epoch or
/// fingerprint) since this page captured it. On a change
/// the old config's displayed translations, burned auto
/// attempts and retry stamps/budgets are cleared so the
/// next row configuration / appearance re-autos under the
/// new config instead of showing the old provider/model's
/// text forever or staying untranslated until the page is
/// rebuilt. The description translator syncs itself the
/// same way (forced here so the Description section is
/// consistent with the rows in the same reload). First
/// call only captures. Returns YES when state was cleared.
- (BOOL)syncTranslationConfigIfChanged {
    uint64_t epoch = LCUpdaterTranslationConfigEpoch();
    NSString *fingerprint =
        LCUpdaterTranslationConfigFingerprint();
    if (!_translationConfigFingerprint) {
        _translationConfigEpoch = epoch;
        _translationConfigFingerprint = fingerprint;
        return NO;
    }
    if (epoch == _translationConfigEpoch &&
        [fingerprint isEqualToString:
            _translationConfigFingerprint]) {
        return NO;
    }
    _translationConfigEpoch = epoch;
    _translationConfigFingerprint = fingerprint;
    [self clearRowTranslationState];
    [_descriptionTranslator setDescription:self.appDescription
                                  subtitle:self.appSubtitle];
    return YES;
}
/// Store one row's translation under the LRU caps (32 rows,
/// 1M characters total): evict oldest-first until both fit.
/// A single translation is output-capped at 262,144
/// characters, so the just-stored row always fits alone.
- (void)storeTranslatedNotes:(NSString *)notes
                      forKey:(NSNumber *)key {
    if (!notes.length || !key) {
        return;
    }
    _translatedNotes[key] = notes;
    [_translatedNotesOrder removeObject:key];
    [_translatedNotesOrder addObject:key];
    NSUInteger total = 0;
    for (NSNumber *storedKey in _translatedNotesOrder) {
        total += _translatedNotes[storedKey].length;
    }
    while (_translatedNotesOrder.count > 1 &&
           (_translatedNotesOrder.count > 32 ||
            total > 1048576)) {
        NSNumber *oldest = _translatedNotesOrder.firstObject;
        total -= _translatedNotes[oldest].length;
        [_translatedNotes removeObjectForKey:oldest];
        [_translatedNotesOrder removeObjectAtIndex:0];
        [_translationHidden removeObject:oldest];
    }
}
/// Arm the coalesced wakeup for the earliest future
/// auto-retry stamp. An already-pending wakeup at or before
/// that stamp coalesces; an earlier stamp supersedes a
/// later wakeup via the token. On fire (generation-checked)
/// a coalesced reload reconfigures visible rows, whose cell
/// configuration re-autos rows whose stamp expired; the
/// next future stamp, if any, re-arms.
- (void)scheduleAutoTranslateRetryWakeup {
    NSDate *earliest = nil;
    NSDate *now = [NSDate date];
    for (NSDate *stamp in _autoTranslateRetryAfter.allValues) {
        if ([now compare:stamp] == NSOrderedAscending &&
            (!earliest ||
             [stamp compare:earliest] == NSOrderedAscending)) {
            earliest = stamp;
        }
    }
    if (!earliest) {
        return;
    }
    if (_autoRetryWakeupDate &&
        [_autoRetryWakeupDate compare:earliest] !=
            NSOrderedDescending) {
        return;
    }
    NSUInteger token = ++_autoRetryWakeupToken;
    NSUInteger generation = _translationGeneration;
    _autoRetryWakeupDate = earliest;
    NSTimeInterval delay = [earliest timeIntervalSinceNow] + 0.05;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller ||
            controller->_autoRetryWakeupToken != token ||
            controller->_translationGeneration != generation) {
            return;
        }
        controller->_autoRetryWakeupDate = nil;
        // Config moved while the wakeup slept: clear the
        // old config's state (the reload below re-autos
        // under the new one) instead of firing the stale
        // retry stamp.
        [controller syncTranslationConfigIfChanged];
        [controller scheduleCoalescedReloadData:YES header:NO];
        [controller scheduleAutoTranslateRetryWakeup];
    });
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_transitionDisplayLink) {
        _transitionLayouts++;
    }
    if (!_firstLayoutLogged) {
        _firstLayoutLogged = YES;
        [self logDetailTiming:@"first-layout"];
    }
    // Layout only marks the header dirty: rebuilding assigns
    // tableHeaderView and adjusts contentOffset
    // (LCSizeTableHeader), which re-enters layout/table
    // updates when done inside a layout pass (#38). The
    // coalesced flush rebuilds on the next main-queue turn,
    // after appearance/transition.
    if (LCTableHeaderNeedsRefresh(self.tableView, self.tableView.bounds.size.width)) {
        [self scheduleCoalescedReloadData:NO header:YES];
    }
}
/// Whether a coalesced flush may touch the table now: page
/// appeared (viewDidAppear) and no push/pop/present
/// transition is running on this page or its navigation
/// controller. view.window alone is set throughout the push
/// transition, which is exactly when reloads crashed.
- (BOOL)coalescedReloadCanRun {
    return [self coalescedReloadCanRunAllowingTracking:NO];
}
/// Manual Expand/Collapse taps land while the scroll view
/// is still tracking the touch that tapped, so the plain
/// gate deferred every manual toggle to the 0.4s flush
/// poll: the tap looked dead and a second tap toggled
/// back. A stationary tracking touch (not dragging /
/// decelerating) is safe to reload under; every other
/// blocker still applies.
- (BOOL)coalescedReloadCanRunAllowingTracking:(BOOL)allowTracking {
    // Beyond appeared/no-transition: no modal covering the
    // page (reload under a sheet re-lays-out behind it and can
    // fight its dismissal), app active (no table surgery while
    // backgrounded), user not dragging/decelerating the list,
    // and no animated row reload in flight.
    return self.isViewLoaded && self.view.window && _viewAppeared &&
        LCUpdaterHostIsVisibleTop(self) &&
        UIApplication.sharedApplication.applicationState ==
            UIApplicationStateActive &&
        !self.presentedViewController &&
        !LCUpdaterHostTransitionCoordinator(self) &&
        !self.tableView.isDragging &&
        !self.tableView.isDecelerating &&
        (allowTracking || !self.tableView.isTracking) &&
        !_rowAnimationInFlight;
}
/// Mark reload work dirty and schedule the single flush.
/// Repeated calls before the flush runs coalesce into it:
/// at most one reloadData per main-queue turn from this
/// path, however many translations land together.
- (void)scheduleCoalescedReloadData:(BOOL)reloadData
                             header:(BOOL)header {
    if (!self.isViewLoaded) {
        return;
    }
    if (reloadData || header) {
        // Fresh dirty work re-arms the blocked-flush poll.
        _flushPollCount = 0;
    }
    _pendingReloadData = _pendingReloadData || reloadData;
    _pendingHeaderRebuild = _pendingHeaderRebuild || header;
    if (reloadData) {
        // A full reload republishes every row; queued
        // row-only reloads are superseded.
        [_pendingRowReloads removeAllObjects];
    }
    if (_coalescedReloadScheduled) {
        return;
    }
    _coalescedReloadScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_coalescedReloadScheduled = NO;
        [controller flushCoalescedReload];
    });
}
/// Queue one version row for the coalesced flush's merged
/// reloadRows (translation start/finish bursts): the old
/// path escalated each to a full reloadData.
- (void)scheduleRowReloadForVersionIndex:(NSInteger)versionIndex {
    if (!self.isViewLoaded || versionIndex < 0) {
        return;
    }
    if (!_pendingRowReloads) {
        _pendingRowReloads = [NSMutableSet set];
    }
    [_pendingRowReloads addObject:@(versionIndex)];
    _flushPollCount = 0;
    [self scheduleCoalescedReloadData:NO header:NO];
}
/// Live data-source counts vs the table's cached counts
/// (what UIKit last published via reloadData). Equal means
/// touching the header / laying out cannot query a row the
/// cache does not know about, and vice versa (#38). Same
/// comparison reloadVersionRow:animated: makes before an
/// animated row reload.
- (BOOL)tableCountsMatchCachedCounts {
    NSInteger liveSections =
        [self numberOfSectionsInTableView:self.tableView];
    if (liveSections != [self.tableView numberOfSections]) {
        return NO;
    }
    for (NSInteger i = 0; i < liveSections; i++) {
        if ([self tableView:self.tableView
                numberOfRowsInSection:i] !=
            [self.tableView numberOfRowsInSection:i]) {
            return NO;
        }
    }
    return YES;
}
/// Header rebuild + reloadData with the counts-match gate
/// (#38), shared by the coalesced flush and the synchronous
/// appearance/source-switch rebuilds: the pre-header
/// reloadData only exists to publish changed counts before
/// the header assignment can synchronously lay out against
/// UIKit's cached counts, so when live counts already match
/// the cache it is skipped (one reload total). The
/// post-header reload runs when row content is dirty, when
/// the pre-header reload published rows against pre-sync
/// translator state, or when the header itself moved the
/// counts (description toggle row 1 <-> 2). reloadBlock
/// performs one reloadData (the flush passes its timed
/// counter; synchronous paths pass a plain reload).
/// Out params (either may be NULL) report the pre-header
/// counts match and the header rebuild time for logging.
- (void)performHeaderRebuild:(BOOL)header
                  reloadData:(BOOL)reloadData
                 reloadBlock:(void (^)(void))reloadBlock
       countsMatchPreHeader:(BOOL *)outCountsMatch
                   headerMs:(double *)outHeaderMs
            allowSkipReload:(BOOL)allowSkipReload {
    BOOL countsMatchPreHeader =
        [self tableCountsMatchCachedCounts];
    if (outCountsMatch) {
        *outCountsMatch = countsMatchPreHeader;
    }
    if (outHeaderMs) {
        *outHeaderMs = 0;
    }
    BOOL publishedCountsPreHeader = NO;
    if (header && !countsMatchPreHeader) {
        reloadBlock();
        publishedCountsPreHeader = YES;
    }
    if (header) {
        // The pre-header reload already published the new
        // model; a second reload is owed only when the
        // header rebuild changed what cells render: the
        // description translator sync inside it (display
        // text/subtitle/toggle) or the row counts. The old
        // unconditional post reload doubled every
        // counts-mismatch flush.
        NSString *descBefore =
            _descriptionTranslator.displayDescription;
        NSString *subBefore =
            _descriptionTranslator.displaySubtitle;
        BOOL toggleBefore = _descriptionTranslator.showsToggle;
        NSTimeInterval headerStart =
            [NSDate timeIntervalSinceReferenceDate];
        BOOL headerRebuilt = [self reloadAppHeader];
        if (outHeaderMs) {
            *outHeaderMs =
                ([NSDate timeIntervalSinceReferenceDate] -
                 headerStart) * 1000.0;
        }
        BOOL translatorMoved =
            (descBefore !=
                 _descriptionTranslator.displayDescription &&
             ![descBefore isEqualToString:
                 _descriptionTranslator.displayDescription]) ||
            (subBefore !=
                 _descriptionTranslator.displaySubtitle &&
             ![subBefore isEqualToString:
                 _descriptionTranslator.displaySubtitle]) ||
            toggleBefore != _descriptionTranslator.showsToggle;
        // Content signature unchanged (header skipped) +
        // translator still + counts still + caller proved
        // no row state reset needs publishing: the reload
        // itself is skipped, not just the header rebuild.
        BOOL skipReload = allowSkipReload && !headerRebuilt &&
            !translatorMoved && countsMatchPreHeader;
        if (!skipReload &&
            ((reloadData && !publishedCountsPreHeader) ||
             translatorMoved ||
             ![self tableCountsMatchCachedCounts])) {
            reloadBlock();
        }
    } else if (reloadData) {
        reloadBlock();
    }
}
/// Synchronous full rebuild (non-animated appearance,
/// source switch): model already applied by the caller;
/// pending coalesced flags are satisfied by this rebuild.
/// Counts-match gate applies exactly as in the flush, so
/// the old unconditional reloadData -> header -> reloadData
/// is one reload whenever counts already match.
- (void)reloadHeaderAndTableNow {
    _pendingReloadData = NO;
    _pendingHeaderRebuild = NO;
    __weak typeof(self) weakSelf = self;
    [self performHeaderRebuild:YES
                    reloadData:YES
                   reloadBlock:^{
        [weakSelf.tableView reloadData];
    } countsMatchPreHeader:NULL headerMs:NULL
      allowSkipReload:NO];
}
- (void)flushCoalescedReload {
    if (!self.isViewLoaded ||
        (!_pendingReloadData && !_pendingHeaderRebuild &&
         !_pendingSnapshot && !_pendingRowReloads.count)) {
        return;
    }
    if (![self coalescedReloadCanRun]) {
        // Transient blockers on an appeared page (modal up,
        // dragging, row animation, brief backgrounding) have no
        // appearance/transition hook to wake us: re-check on a
        // short timer while work stays pending. A covered /
        // not-yet-appeared page waits for viewDidAppear instead
        // of polling.
        if (_viewAppeared && self.view.window &&
            _flushPollCount < 120) {
            // Backoff + hard cap: 0.4s x25, then 2s, stop
            // after 120 polls (~3min blocked). Pending work
            // stays dirty; viewDidAppear, the transition
            // hook below, or fresh dirty work re-arms it.
            _flushPollCount++;
            // Tracking-only block (the tap that dirtied the
            // work is still down): retry almost immediately
            // instead of the 0.4s poll, or manual toggles
            // through the coalesced path feel dead.
            BOOL trackingOnly =
                [self coalescedReloadCanRunAllowingTracking:YES];
            NSTimeInterval pollDelay = trackingOnly ? 0.05
                : (_flushPollCount <= 25 ? 0.4 : 2.0);
            __weak typeof(self) weakRetry = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(pollDelay * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterVersionsViewController *controller = weakRetry;
                if (controller &&
                    (controller->_pendingReloadData ||
                     controller->_pendingHeaderRebuild ||
                     controller->_pendingSnapshot ||
                     controller->_pendingRowReloads.count)) {
                    [controller scheduleCoalescedReloadData:NO
                                                     header:NO];
                }
            });
        }
        // Stay dirty until viewDidAppear; if a transition is
        // running, also hook its completion so a cancelled /
        // covered transition still flushes once it settles.
        id<UIViewControllerTransitionCoordinator> coordinator =
            LCUpdaterHostTransitionCoordinator(self);
        if (coordinator && !_transitionFlushHooked) {
            _transitionFlushHooked = YES;
            __weak typeof(self) weakSelf = self;
            [coordinator animateAlongsideTransition:nil
                                         completion:^(
                __unused id<UIViewControllerTransitionCoordinatorContext> context) {
                LCUpdaterVersionsViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                controller->_transitionFlushHooked = NO;
                if (controller->_pendingReloadData ||
                    controller->_pendingHeaderRebuild ||
                    controller->_pendingRowReloads.count) {
                    [controller scheduleCoalescedReloadData:NO
                                                     header:NO];
                }
            }];
        }
        return;
    }
    _flushPollCount = 0;
    if (_pendingSnapshot && _warmupSnapshot == _pendingSnapshot &&
        !_warmupDone) {
        // The staged apply queries the match index; while
        // the off-main warmup is still building it, that
        // query waits on the build lock (~310ms measured)
        // on the main thread. Defer the whole flush and
        // retry async instead: the model stays staged, the
        // table keeps the old consistent model, and the
        // warmup completion schedules the flush. Cap the
        // wait (60 x 50ms) so a lost warmup falls back to
        // the old synchronous apply instead of never
        // publishing.
        if (_warmupWaitSnapshot != _pendingSnapshot) {
            _warmupWaitSnapshot = _pendingSnapshot;
            _warmupWaitRetries = 0;
        }
        if (_warmupWaitRetries < 60) {
            _warmupWaitRetries++;
            __weak typeof(self) weakWait = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.05 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterVersionsViewController *controller = weakWait;
                if (controller &&
                    (controller->_pendingReloadData ||
                     controller->_pendingHeaderRebuild ||
                     controller->_pendingSnapshot ||
                     controller->_pendingRowReloads.count)) {
                    [controller scheduleCoalescedReloadData:NO
                                                     header:NO];
                }
            });
            return;
        }
    }
    NSTimeInterval flushStart = [NSDate timeIntervalSinceReferenceDate];
    BOOL reloadData = _pendingReloadData;
    BOOL header = _pendingHeaderRebuild;
    // As-dirtied flags for the log: a staged snapshot forces
    // both below, which must not rewrite what was pending.
    BOOL pendingReload = reloadData;
    BOOL pendingHeader = header;
    // Clear before running: the header rebuild re-syncs the
    // description translator, whose auto-translate reload
    // must be able to dirty/schedule the NEXT turn instead
    // of being swallowed by (or recursing into) this flush.
    _pendingReloadData = NO;
    _pendingHeaderRebuild = NO;
    // Apply the staged snapshot model atomically with the
    // reload that publishes it (same main-queue turn, no
    // interleaving data-source query can see new model +
    // old cached counts).
    LCUpdaterSnapshot *staged = _pendingSnapshot;
    _pendingSnapshot = nil;
    double applyMs = 0, headerMs = 0;
    __block double reloadMs = 0;
    __block NSUInteger reloadCount = 0;
    // Every reloadData this flush makes goes through here
    // so the log's reloads/reloadMs count actual calls.
    void (^timedReloadData)(void) = ^{
        NSTimeInterval reloadStart =
            [NSDate timeIntervalSinceReferenceDate];
        [self.tableView reloadData];
        reloadMs += ([NSDate timeIntervalSinceReferenceDate] -
                     reloadStart) * 1000.0;
        reloadCount++;
    };
    // Row-state reset publish check for the skip below:
    // applySnapshotModel clears expanded/translated/show-all,
    // so a content-identical staged apply may skip its
    // reload only when none of that state was on screen.
    BOOL rowStateClean = !_expandedRows.count &&
        !_fullNotesRows.count && !_whatsNewExpanded &&
        !_translatedNotes.count && !_showAllVersions;
    if (staged) {
        NSTimeInterval applyStart =
            [NSDate timeIntervalSinceReferenceDate];
        [self applySnapshotModel:staged];
        applyMs = ([NSDate timeIntervalSinceReferenceDate] -
                   applyStart) * 1000.0;
        header = YES;
        reloadData = YES;
    }
    BOOL countsMatchPreHeader = NO;
    CGFloat flushOffsetBefore = self.tableView.contentOffset.y;
    CGFloat flushHeaderHeightBefore =
        self.tableView.tableHeaderView.frame.size.height;
    // Row-only work (translation bursts) with no full
    // reload/header/snapshot riding along: one merged
    // reloadRows for the queued version indexes instead
    // of reloadData. Counts must still match the table
    // cache (#38); a mismatch escalates to the full path.
    NSSet<NSNumber *> *rowReloads = [_pendingRowReloads copy];
    [_pendingRowReloads removeAllObjects];
    if (rowReloads.count && !staged && !reloadData && !header &&
        [self tableCountsMatchCachedCounts]) {
        NSInteger section = [self versionsSectionIndex];
        NSMutableArray<NSIndexPath *> *paths =
            [NSMutableArray array];
        for (NSNumber *boxed in rowReloads) {
            NSInteger versionIndex = boxed.integerValue;
            NSInteger row = versionIndex;
            if ([self versionsCollapsed]) {
                row = (NSInteger)[[self collapsedVersionIndexes]
                    indexOfObject:boxed];
            }
            if (row != NSNotFound && row >= 0 &&
                row < [self tableView:self.tableView
                    numberOfRowsInSection:section]) {
                [paths addObject:[NSIndexPath
                    indexPathForRow:row inSection:section]];
            }
        }
        if ([rowReloads containsObject:@0]) {
            [paths addObject:[NSIndexPath
                indexPathForRow:0 inSection:0]];
        }
        if (paths.count) {
            [UIView performWithoutAnimation:^{
                [self.tableView reloadRowsAtIndexPaths:paths
                    withRowAnimation:
                        UITableViewRowAnimationNone];
            }];
        }
    } else {
        [self performHeaderRebuild:header
                        reloadData:reloadData
                       reloadBlock:timedReloadData
             countsMatchPreHeader:&countsMatchPreHeader
                         headerMs:&headerMs
                  allowSkipReload:staged && rowStateClean];
    }
    double flushMs =
        ([NSDate timeIntervalSinceReferenceDate] - flushStart) * 1000.0;
    if (flushMs > 4.0) {
        // reloads/reloadMs are the reloadData calls actually
        // made, not the pending flags: the old reload=yes/no
        // field hid the second, unconditional reload (a
        // header-only flush logged reload=no while still
        // reloading once).
        LCLogDebug(@"DetailTiming coalesced-flush: %.1fms "
                     @"applyModel=%.1fms header=%.1fms "
                     @"reloads=%lu reloadMs=%.1fms staged=%@ "
                     @"versions=%lu countsMatchPreHeader=%@ "
                     @"pendingReload=%@ pendingHeader=%@ "
                     @"page=%@ library=%lu deduped=%lu "
                     @"offset=%.2f->%.2f headerH=%.2f->%.2f "
                     @"adjTop=%.2f",
            flushMs, applyMs, headerMs,
            (unsigned long)reloadCount, reloadMs,
            staged ? @"Y" : @"N",
            (unsigned long)_versions.count,
            countsMatchPreHeader ? @"Y" : @"N",
            pendingReload ? @"Y" : @"N",
            pendingHeader ? @"Y" : @"N",
            _directSource ? @"direct" : @"aggregate",
            (unsigned long)(staged
                ? staged.library.count
                : [LCUpdaterService sharedService]
                      .latestSnapshot.library.count),
            (unsigned long)_snapshotDedupeCount,
            flushOffsetBefore, self.tableView.contentOffset.y,
            flushHeaderHeightBefore,
            self.tableView.tableHeaderView.frame.size.height,
            self.tableView.adjustedContentInset.top);
    }
}
/// Apply any staged snapshot immediately (appearance / source
/// switch paths that reload in full themselves).
- (void)applyPendingSnapshotIfNeeded {
    LCUpdaterSnapshot *staged = _pendingSnapshot;
    if (!staged) {
        return;
    }
    _pendingSnapshot = nil;
    [self applySnapshotModel:staged];
}
- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    BOOL categoryChanged =
        ![previousTraitCollection.preferredContentSizeCategory
            isEqualToString:self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    boldChanged = previousTraitCollection.legibilityWeight !=
        self.traitCollection.legibilityWeight;
    if (categoryChanged || boldChanged) {
        [self scheduleCoalescedReloadData:NO header:YES];
    }
}
- (void)contentSizeCategoryDidChange:(__unused NSNotification *)note {
    [self scheduleCoalescedReloadData:NO header:YES];
}
- (NSString *)sourceIdentityKeyForApp:(LCSourceApp *)app {
    if (!app) {
        return nil;
    }
    if (app.isGitHub) {
        return [@"gh:" stringByAppendingString:
            app.gitHubFullName.lowercaseString ?: @""];
    }
    NSString *key = LCUpdaterCanonicalJSONSourceKey(
        app.sourceURL.absoluteString);
    return key.length ? key : (app.sourceURL.absoluteString ?: @"");
}
- (void)snapshotDidRefresh:(NSNotification *)note {
    LCUpdaterSnapshot *snapshot =
        [note.object isKindOfClass:[LCUpdaterSnapshot class]]
            ? note.object
            : [LCUpdaterService sharedService].latestSnapshot;
    if (!snapshot || !self.isViewLoaded) {
        return;
    }
    // Identity guard: only the service's latest published
    // snapshot may rebind this page. A stale re-post (an older
    // snapshot object re-notified after a newer one landed)
    // must not roll the page back.
    if (snapshot != [LCUpdaterService sharedService].latestSnapshot) {
        return;
    }
    // Dedupe (Installed/Browse signature rule, plus the
    // state generation): a re-broadcast whose sealed
    // display signature and state generation both match
    // the snapshot this page's model was built/applied
    // from changes nothing the page renders or acts on —
    // the signature covers library versions/descriptions/
    // locked apps, installed apps, and match resolution/
    // ignored/bound state. Staging it anyway rebuilt the
    // model in the flush, cleared expanded/translation
    // state, invalidated the archive cache, and first-paid
    // the match index on the main thread (~310ms) right
    // after the push. Identical object identity dedupes
    // even unsealed; an unsealed different object never
    // dedupes on signature (no main-thread hash here).
    // Pending reload/header flags from other causes stay;
    // only a superseded staged snapshot is dropped, since
    // the latest is display-identical to the applied one
    // and the staged older one must not apply after it.
    if (_lastAppliedValid &&
        snapshot.stateGeneration == _lastAppliedGeneration &&
        (snapshot == _lastAppliedSnapshot ||
         (snapshot.displaySignature.length &&
          [snapshot.displaySignature
              isEqualToString:_lastAppliedSignature]))) {
        _snapshotDedupeCount++;
        if (_pendingSnapshot && _pendingSnapshot != snapshot) {
            _pendingSnapshot = nil;
        }
        LCLogDebug(@"DetailTiming snapshot-dedupe: "
                     @"gen=%lu library=%lu deduped=%lu page=%@",
            (unsigned long)snapshot.stateGeneration,
            (unsigned long)snapshot.library.count,
            (unsigned long)_snapshotDedupeCount,
            _directSource ? @"direct" : @"aggregate");
        return;
    }
    // Stage, do not mutate: the model applies inside the
    // coalesced flush, atomically with its reloadData. Until
    // then the table keeps querying the old, consistent model.
    // A newer arrival simply replaces the staged snapshot.
    _pendingSnapshot = snapshot;
    // Warm the match index off-main before scheduling the
    // flush, giving the build a head start on the flush's
    // applySnapshotModel: match query.
    [self warmMatchIndexForSnapshot:snapshot];
    [self scheduleCoalescedReloadData:YES header:YES];
}
/// Picker group + rebound source for a staged snapshot:
/// the whole-library trim+lowercase group scan and the
/// two-pass rebind scan applySnapshotModel: used to run
/// on the main thread inside the flush. Pure over the
/// captured inputs (model objects are read, never
/// mutated), so the warmup runs it off-main and apply
/// falls back to it inline only when no valid stash
/// exists. Semantics identical to the old inline scan:
/// group = same-bundle library apps (only when a picker
/// existed and a group bundle resolves), rebound = first
/// exact-source same-app candidate, else first canonical-
/// source one. The newMatch fallback stays in apply.
- (void)computePickerGroup:(NSArray<LCSourceApp *> **)outGroup
                   rebound:(LCSourceApp **)outRebound
            groupComputed:(BOOL *)outGroupComputed
               forSnapshot:(LCUpdaterSnapshot *)snapshot
                       old:(LCSourceApp *)old
                    bundle:(NSString *)bundle
                 hadPicker:(BOOL)hadPicker {
    NSMutableArray<LCSourceApp *> *group = [NSMutableArray array];
    NSString *groupBundle = LCTrimmedBundleIdentifier(
        old.bundleIdentifier.length
            ? old.bundleIdentifier
            : bundle).lowercaseString;
    BOOL groupComputed = hadPicker && groupBundle.length > 0;
    if (groupComputed) {
        for (LCSourceApp *candidate in snapshot.library) {
            if (LCBundledIDMatchesNormalized(
                    candidate.bundleIdentifier, groupBundle)) {
                [group addObject:candidate];
            }
        }
    }
    NSString *oldKey = [self sourceIdentityKeyForApp:old];
    NSString *oldTargetKey = old
        ? LCUpdaterTargetSourceKeyForSourceApp(old) : nil;
    NSArray<LCSourceApp *> *pool =
        group.count ? group : snapshot.library;
    LCSourceApp *rebound = nil;
    for (NSUInteger pass = 0; pass < 2 && !rebound; pass++) {
        for (LCSourceApp *candidate in pool) {
            // Cheap identity first; the same-listing check
            // (target source keys for both sides) only runs
            // when bundle/name did not already match, and
            // reuses the precomputed old key.
            BOOL sameApp = bundle.length
                ? LCBundledIDMatchesNormalized(
                      candidate.bundleIdentifier, bundle)
                : [candidate.name isEqualToString:old.name ?: @""];
            if (!sameApp) {
                sameApp = candidate == old ||
                    (old != nil &&
                     LCUpdaterListingIdentityMatches(
                        LCUpdaterTargetSourceKeyForSourceApp(candidate),
                        candidate.name, candidate.bundleIdentifier,
                        oldTargetKey, old.name,
                        old.bundleIdentifier));
            }
            if (!sameApp) {
                continue;
            }
            BOOL sameSource = pass == 0
                ? [candidate.sourceURL.absoluteString
                      isEqualToString:old.sourceURL.absoluteString ?: @""]
                : [oldKey isEqualToString:
                      [self sourceIdentityKeyForApp:candidate] ?: @""];
            if (sameSource) {
                rebound = candidate;
                break;
            }
        }
    }
    if (outGroup) { *outGroup = [group copy]; }
    if (outRebound) { *outRebound = rebound; }
    if (outGroupComputed) { *outGroupComputed = groupComputed; }
}
/// Build the snapshot's match index (whole-library scan:
/// every version's URL policy + claims) and the picker/
/// rebind precompute on a global queue so the coalesced
/// flush neither waits on the index build lock nor scans
/// the library on the main thread: the flush defers
/// (capped async retry) until this lands, then applies
/// with the stash. Only the existing public match query
/// is used: querying any library app triggers the same
/// index+claims build applySnapshotModel: needs (bundle
/// lookup, plus the source-app fallback), exactly as
/// Browse's background compute prewarms it. Generation +
/// latest-snapshot guards drop a queued warmup whose
/// snapshot was superseded (or whose page went away)
/// before it started; a latest-mismatch still marks the
/// warmup done so the flush falls back inline instead of
/// waiting out the cap.
- (void)warmMatchIndexForSnapshot:(LCUpdaterSnapshot *)snapshot {
    NSUInteger generation = __atomic_add_fetch(
        &_matchIndexWarmupGeneration, 1, __ATOMIC_RELAXED);
    _warmupSnapshot = snapshot;
    _warmupDone = NO;
    _pickerStashValid = NO;
    // Capture apply's picker inputs now (main thread):
    // bundle derivation mirrors applySnapshotModel:'s.
    LCSourceApp *old = self.selectedSourceApp;
    NSString *bundle = LCTrimmedBundleIdentifier(
        _installed.bundleIdentifier.length
            ? _installed.bundleIdentifier
            : (_bundleIdentifier.length ? _bundleIdentifier
                : old.bundleIdentifier)).lowercaseString ?: @"";
    BOOL hadPicker = _sourceApps.count > 1;
    BOOL direct = _directSource;
    LCSourceApp *probe = snapshot.library.firstObject;
    if (!probe) {
        // Empty library: no index to build, picker scan is
        // over zero apps. Stash synchronously.
        NSArray<LCSourceApp *> *group = nil;
        LCSourceApp *rebound = nil;
        BOOL groupComputed = NO;
        if (direct || hadPicker) {
            [self computePickerGroup:&group
                             rebound:&rebound
                      groupComputed:&groupComputed
                         forSnapshot:snapshot
                                 old:old
                              bundle:bundle
                           hadPicker:hadPicker];
        }
        _pickerStashSnapshot = snapshot;
        _pickerStashOld = old;
        _pickerStashBundle = bundle;
        _pickerStashHadPicker = hadPicker;
        _pickerStashDirect = direct;
        _pickerStashGroupComputed = groupComputed;
        _pickerStashGroup = group;
        _pickerStashRebound = rebound;
        _pickerStashValid = direct || hadPicker;
        _warmupDone = YES;
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller ||
            __atomic_load_n(
                &controller->_matchIndexWarmupGeneration,
                __ATOMIC_RELAXED) != generation) {
            return;
        }
        NSArray<LCSourceApp *> *group = nil;
        LCSourceApp *rebound = nil;
        BOOL groupComputed = NO;
        BOOL stashValid = NO;
        if ([LCUpdaterService sharedService].latestSnapshot ==
                snapshot) {
            NSTimeInterval warmStart =
                [NSDate timeIntervalSinceReferenceDate];
            LCUpdaterMatchForSourceApp(snapshot, probe);
            double warmMs =
                ([NSDate timeIntervalSinceReferenceDate] -
                 warmStart) * 1000.0;
            NSTimeInterval pickerStart =
                [NSDate timeIntervalSinceReferenceDate];
            if (direct || hadPicker) {
                [controller computePickerGroup:&group
                                       rebound:&rebound
                                groupComputed:&groupComputed
                                   forSnapshot:snapshot
                                           old:old
                                        bundle:bundle
                                     hadPicker:hadPicker];
                stashValid = YES;
            }
            double pickerMs =
                ([NSDate timeIntervalSinceReferenceDate] -
                 pickerStart) * 1000.0;
            if (warmMs > 4.0 || pickerMs > 4.0) {
                LCLogDebug(@"DetailTiming match-warmup: %.1fms "
                             @"picker=%.1fms library=%lu",
                    warmMs, pickerMs,
                    (unsigned long)snapshot.library.count);
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterVersionsViewController *c = weakSelf;
            if (!c ||
                __atomic_load_n(&c->_matchIndexWarmupGeneration,
                                __ATOMIC_RELAXED) != generation ||
                c->_warmupSnapshot != snapshot) {
                return;
            }
            c->_pickerStashSnapshot = snapshot;
            c->_pickerStashOld = old;
            c->_pickerStashBundle = bundle;
            c->_pickerStashHadPicker = hadPicker;
            c->_pickerStashDirect = direct;
            c->_pickerStashGroupComputed = groupComputed;
            c->_pickerStashGroup = group;
            c->_pickerStashRebound = rebound;
            c->_pickerStashValid = stashValid;
            c->_warmupDone = YES;
            if (c->_pendingSnapshot == snapshot &&
                (c->_pendingReloadData ||
                 c->_pendingHeaderRebuild)) {
                [c scheduleCoalescedReloadData:NO header:NO];
            }
        });
    });
}
- (NSString *)expansionKeyForVersion:(LCSourceVersion *)version {
    return [NSString stringWithFormat:@"%@\n%@\n%@",
        version.version ?: @"",
        version.downloadURL.absoluteString ?: @"",
        version.assetName ?: @""];
}
- (void)applySnapshotModel:(LCUpdaterSnapshot *)snapshot {
    // Capture expansion identity before the list swap:
    // snapshot publishes must not auto-collapse expanded
    // notes (Hui 2026-12-31). Only Less / row tap /
    // another version / leaving the page collapses.
    NSMutableSet<NSString *> *expandedKeys =
        [NSMutableSet set];
    NSMutableSet<NSString *> *fullKeys = [NSMutableSet set];
    for (NSNumber *row in _expandedRows) {
        if (row.integerValue >= 0 &&
            row.integerValue < (NSInteger)_versions.count) {
            [expandedKeys addObject:[self
                expansionKeyForVersion:
                    _versions[(NSUInteger)row.integerValue]]];
        }
    }
    for (NSNumber *row in _fullNotesRows) {
        if (row.integerValue >= 0 &&
            row.integerValue < (NSInteger)_versions.count) {
            [fullKeys addObject:[self
                expansionKeyForVersion:
                    _versions[(NSUInteger)row.integerValue]]];
        }
    }
    NSString *whatsNewKey = _whatsNewExpanded &&
            _versions.count
        ? [self expansionKeyForVersion:_versions.firstObject]
        : nil;
    BOOL wasShowAll = _showAllVersions;
    // Record what the model now reflects, for the
    // snapshotDidRefresh: dedupe above.
    _lastAppliedSnapshot = snapshot;
    _lastAppliedSignature = snapshot.displaySignature;
    _lastAppliedGeneration = snapshot.stateGeneration;
    _lastAppliedValid = YES;
    _displayMap = LCUpdaterSourceDisplayMap(snapshot);
    NSString *bundle = LCTrimmedBundleIdentifier(
        _installed.bundleIdentifier.length
            ? _installed.bundleIdentifier
            : (_bundleIdentifier.length ? _bundleIdentifier
                : self.selectedSourceApp.bundleIdentifier)).lowercaseString;
    LCAppUpdateMatch *newMatch = bundle.length
        ? LCUpdaterMatchForBundleIdentifier(snapshot, bundle) : nil;
    if (!newMatch && self.selectedSourceApp) {
        // Bound source declaring nil/Y: resolve through the
        // binding to installed X instead of losing the match.
        newMatch = LCUpdaterMatchForSourceApp(
            snapshot, self.selectedSourceApp);
    }
    if (newMatch) {
        _match = newMatch;
        if (newMatch.installed) {
            _installed = newMatch.installed;
        }
    } else if (!_directSource && bundle.length) {
        _match = nil;
    }
    BOOL hadPicker = _sourceApps.count > 1;
    if (_directSource || hadPicker) {
        // Picker group + rebound: warmup stash when it was
        // computed for exactly these inputs, else the same
        // scan inline (synchronous apply paths, superseded
        // warmup). bundle here is nil when no identity
        // resolved; the stash stores @"" for that.
        LCSourceApp *old = self.selectedSourceApp;
        NSArray<LCSourceApp *> *group = nil;
        LCSourceApp *rebound = nil;
        BOOL groupComputed = NO;
        if (_pickerStashValid &&
            _pickerStashSnapshot == snapshot &&
            _pickerStashOld == old &&
            _pickerStashHadPicker == hadPicker &&
            _pickerStashDirect == _directSource &&
            [_pickerStashBundle isEqualToString:bundle ?: @""]) {
            group = _pickerStashGroup;
            rebound = _pickerStashRebound;
            groupComputed = _pickerStashGroupComputed;
        } else {
            [self computePickerGroup:&group
                             rebound:&rebound
                      groupComputed:&groupComputed
                         forSnapshot:snapshot
                                 old:old
                              bundle:bundle ?: @""
                           hadPicker:hadPicker];
        }
        _pickerStashValid = NO;
        if (groupComputed) {
            _sourceApps = group.count > 1 ? group : nil;
        }
        if (!rebound && group.count) {
            id original = newMatch.targetResolution.targetSource.originalSource;
            rebound = [original isKindOfClass:[LCSourceApp class]] &&
                      [group containsObject:original]
                ? original : group.firstObject;
        }
        if (rebound) {
            self.selectedSourceApp = rebound;
            _selectedSourceIndex = _sourceApps
                ? (NSInteger)[_sourceApps indexOfObject:rebound] : -1;
            if (_selectedSourceIndex == NSNotFound) {
                _selectedSourceIndex = -1;
            }
            _versions = rebound.versions ?: @[];
            _directSource = YES;
            _resolution = LCUpdaterResolveSourceTargetForInstalledBundle(
                LCUpdaterTargetSourceFromSourceApp(rebound),
                _installed.bundleIdentifier,
                _installed.version, _installed.buildVersion);
            if (rebound.iconURL) {
                _iconURL = rebound.iconURL;
            }
            self.appDescription = rebound.appDescription;
            self.appSubtitle = rebound.subtitle;
        } else {
            // The source is gone from the refreshed library: do
            // not keep showing (or unlocking) the stale capture,
            // including its description/subtitle in the header
            // and Description section.
            self.selectedSourceApp = nil;
            self.appDescription = nil;
            self.appSubtitle = nil;
            _sourceApps = nil;
            _selectedSourceIndex = -1;
            _directSource = NO;
            _versions = newMatch.allVersions ?: @[];
            _resolution = newMatch
                ? LCUpdaterResolutionForMatch(newMatch)
                : LCUpdaterResolveAggregateTarget(
                      @[], _installed.version, _installed.buildVersion);
        }
    } else if (newMatch) {
        // Aggregate installed page: follow the refreshed match,
        // locked identity included.
        _versions = newMatch.allVersions ?: @[];
        _resolution = LCUpdaterResolutionForMatch(newMatch);
        if (newMatch.sourceApp.iconURL) {
            _iconURL = newMatch.sourceApp.iconURL;
        }
        self.appDescription = newMatch.sourceApp.appDescription;
        self.appSubtitle = newMatch.sourceApp.subtitle;
    } else if (bundle.length) {
        // Source gone on the aggregate page too: clear the
        // stale description/subtitle with the version list.
        _versions = @[];
        self.appDescription = nil;
        self.appSubtitle = nil;
        _resolution = LCUpdaterResolveAggregateTarget(
            @[], _installed.version, _installed.buildVersion);
    }
    // Duplicate rows (same version+asset from aggregate
    // sources) collapse to one.
    {
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        NSMutableArray<LCSourceVersion *> *unique =
            [NSMutableArray array];
        for (LCSourceVersion *candidate in _versions) {
            NSString *key = [NSString stringWithFormat:
                @"%@\n%@\n%@\n%@",
                candidate.version ?: @"",
                candidate.downloadURL.absoluteString ?: @"",
                candidate.assetName ?: @"",
                candidate.size ?: @""];
            if (![seen containsObject:key]) {
                [seen addObject:key];
                [unique addObject:candidate];
            }
        }
        _versions = [unique copy];
    }
    [_expandedRows removeAllObjects];
    [_fullNotesRows removeAllObjects];
    for (NSUInteger i = 0; i < _versions.count; i++) {
        NSString *key =
            [self expansionKeyForVersion:_versions[i]];
        if ([expandedKeys containsObject:key]) {
            [_expandedRows addObject:@(i)];
        }
        if ([fullKeys containsObject:key]) {
            [_fullNotesRows addObject:@(i)];
        }
    }
    _whatsNewExpanded = whatsNewKey.length &&
        _versions.count &&
        [whatsNewKey isEqualToString:[self
            expansionKeyForVersion:_versions.firstObject]];
    [self clearRowTranslationState];
    _showAllVersions = wasShowAll && _versions.count > 0;
    _collapsedVersionIndexes = nil;
    _pinScanToken++;
    // Archive sizes survive a snapshot apply (same bundle);
    // async re-check only, no rescan+reload per publish.
    [self recheckArchivedIPAsAsync];
    [self refreshDetailNavigationButtons];
    // Caller (the coalesced flush, or an appearance path that
    // reloads in full) rebuilds the header + reloadData in
    // this same turn, publishing the model atomically.
}
/// Bundle ID this detail page can follow by, or nil when there is
/// no stable identity: a source app without a bundle ID can be
/// browsed/installed but never matched to an installed app or a
/// later source version, so it gets no Follow entry instead of a
/// dead one. LCAppUpdater itself (bound/added as an app source)
/// is announced by the plugin update check, so it gets none
/// either.
- (NSString *)followBundleIdentifier {
    LCSourceApp *sourceApp = self.selectedSourceApp
        ?: _sourceApps.firstObject ?: _match.sourceApp;
    NSString *bundle = _installed.bundleIdentifier.length
        ? _installed.bundleIdentifier
        : (sourceApp.bundleIdentifier.length
            ? sourceApp.bundleIdentifier : _bundleIdentifier);
    NSMutableArray<LCSourceApp *> *pageSources = [NSMutableArray array];
    if (self.selectedSourceApp) {
        [pageSources addObject:self.selectedSourceApp];
    }
    [pageSources addObjectsFromArray:_sourceApps ?: @[]];
    BOOL selfPlugin = LCUpdaterMatchOrSourcesAreSelfPlugin(
        _match, pageSources,
        [LCUpdaterService sharedService].latestSnapshot, bundle);
    return LCUpdaterFollowEntryVisible(bundle, selfPlugin)
        ? bundle : nil;
}
- (NSString *)followAppName {
    if (_installed.displayName.length) {
        return _installed.displayName;
    }
    LCSourceApp *sourceApp = self.selectedSourceApp
        ?: _sourceApps.firstObject ?: _match.sourceApp;
    return sourceApp.name.length ? sourceApp.name : _pageTitle;
}
- (void)refreshDetailNavigationButtons {
    // The Follow/Ignore menu state scans the whole snapshot
    // library (self-plugin + binding equivalents: thousands
    // of apps with the Link source added). That ran
    // synchronously in viewDidAppear, freezing the page
    // right as the push transition landed. Gear shows
    // immediately; menu state computes off-main from
    // captured inputs and applies on main (token-guarded
    // so a source switch / follow toggle supersedes).
    // Dedupe: will/did/apply each called this within one
    // appearance, rescanning the library off-main per call
    // and disabling/replacing the menu each time. Same
    // snapshot + state generation + model identity +
    // language as the last scan started means the in-flight
    // or applied menu already describes this state, so
    // keep it (no token bump: the in-flight apply must
    // still land). Follow/ignore toggles bump the state
    // generation and a source switch changes the selected
    // identity, so both always rescan.
    LCUpdaterSnapshot *navSnapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    NSUInteger navGeneration =
        [[LCUpdaterService sharedService] stateGeneration];
    BOOL navEnglish = LCUpdaterUsesEnglish();
    if (_navScanValid &&
        _navScanSnapshot == navSnapshot &&
        _navScanGeneration == navGeneration &&
        _navScanMatch == _match &&
        _navScanSelected == self.selectedSourceApp &&
        _navScanSourceApps == _sourceApps &&
        _navScanInstalled == _installed &&
        [_navScanBundle isEqualToString:_bundleIdentifier ?: @""] &&
        _navScanEnglish == navEnglish) {
        LCLogDebug(@"DetailTiming nav-menu-dedupe: gen=%lu",
            (unsigned long)navGeneration);
        return;
    }
    _navScanSnapshot = navSnapshot;
    _navScanGeneration = navGeneration;
    _navScanMatch = _match;
    _navScanSelected = self.selectedSourceApp;
    _navScanSourceApps = _sourceApps;
    _navScanInstalled = _installed;
    _navScanBundle = [(_bundleIdentifier ?: @"") copy];
    _navScanEnglish = navEnglish;
    _navScanValid = YES;
    NSUInteger token = ++_navButtonsToken;
    // Disable the previous menu while the scan runs: its
    // Follow/Ignore labels describe the pre-refresh state,
    // and a tap mid-scan executed the opposite of the
    // label. The fresh menu replaces these items on apply;
    // handlers also token-check (below) as a second guard.
    for (UIBarButtonItem *item in
             self.navigationItem.rightBarButtonItems) {
        if (item.menu) {
            item.enabled = NO;
        }
    }
    if (!self.navigationItem.rightBarButtonItems.count && _installed) {
        self.navigationItem.rightBarButtonItems = @[
            LCSymbolBarItem(@"gearshape", LCLocalized(@"Manage"),
                            self, @selector(openManage))];
    }
    LCAppUpdateMatch *match = _match;
    LCInstalledApp *installed = _installed;
    NSString *bundleIdentifier = _bundleIdentifier;
    LCSourceApp *selected = self.selectedSourceApp;
    NSArray<LCSourceApp *> *sourceApps = _sourceApps;
    LCUpdaterSnapshot *snapshot = navSnapshot;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        NSTimeInterval navStart =
            [NSDate timeIntervalSinceReferenceDate];
        LCSourceApp *sourceApp = selected
            ?: sourceApps.firstObject ?: match.sourceApp;
        NSString *bundle = installed.bundleIdentifier.length
            ? installed.bundleIdentifier
            : (sourceApp.bundleIdentifier.length
                ? sourceApp.bundleIdentifier : bundleIdentifier);
        NSMutableArray<LCSourceApp *> *pageSources =
            [NSMutableArray array];
        if (selected) {
            [pageSources addObject:selected];
        }
        [pageSources addObjectsFromArray:sourceApps ?: @[]];
        BOOL selfPlugin = LCUpdaterMatchOrSourcesAreSelfPlugin(
            match, pageSources, snapshot, bundle);
        NSString *followBundle =
            LCUpdaterFollowEntryVisible(bundle, selfPlugin)
                ? bundle : nil;
        BOOL followed = followBundle.length &&
            LCUpdaterFollowedKeyForBundle(followBundle, snapshot) != nil;
        // One bundle for query + both actions: the query
        // read _bundleIdentifier while Ignore wrote the
        // installed bundle and Stop Ignoring restored
        // _bundleIdentifier, so a page whose two differ
        // showed/executed mismatched ignore state.
        NSString *ignoreBundle = installed.bundleIdentifier;
        NSDictionary *ignoredEntry = ignoreBundle.length
            ? [[LCUpdaterService sharedService]
                  ignoredEntryForBundleIdentifier:ignoreBundle]
            : nil;
        LCLogDebug(@"DetailTiming nav-menu-scan: %.1fms",
            ([NSDate timeIntervalSinceReferenceDate] - navStart) * 1000.0);
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterVersionsViewController *controller = weakSelf;
            if (!controller || controller->_navButtonsToken != token) {
                return;
            }
            NSMutableArray<UIBarButtonItem *> *items =
                [NSMutableArray array];
            if (controller->_installed) {
                [items addObject:LCSymbolBarItem(@"gearshape",
                    LCLocalized(@"Manage"), controller,
                    @selector(openManage))];
            }
            NSMutableArray<UIMenuElement *> *actions =
                [NSMutableArray array];
            if (followBundle.length) {
                [actions addObject:[UIAction
                    actionWithTitle:followed ? LCLocalized(@"Unfollow")
                                             : LCLocalized(@"Follow")
                              image:[UIImage systemImageNamed:
                                  followed ? @"star.fill" : @"star"]
                         identifier:nil
                            handler:^(__unused UIAction *action) {
                                LCUpdaterVersionsViewController *c =
                                    weakSelf;
                                if (!c ||
                                    c->_navButtonsToken != token) {
                                    return;
                                }
                                NSString *b =
                                    [c followBundleIdentifier];
                                LCUpdaterToggleFollowApp(c,
                                    [c followAppName], b,
                                    LCUpdaterFollowEquivalentKeysForBundle(
                                        b,
                                        [LCUpdaterService sharedService]
                                            .latestSnapshot), ^{
                                    [c refreshDetailNavigationButtons];
                                });
                            }]];
            }
            if (controller->_installed.bundleIdentifier.length) {
                if (!ignoredEntry) {
                    [actions addObject:[UIAction
                        actionWithTitle:LCLocalized(@"Ignore This App")
                                  image:[UIImage systemImageNamed:@"bell.slash"]
                             identifier:nil
                                handler:^(__unused UIAction *action) {
                                    LCUpdaterVersionsViewController *c =
                                        weakSelf;
                                    if (c && c->_navButtonsToken == token &&
                                        !c->_match.ignored &&
                                        LCUpdaterIgnoreApp(c->_installed.displayName, ignoreBundle)) {
                                        c->_match.ignored = YES;
                                        [c refreshDetailNavigationButtons];
                                        [c scheduleCoalescedReloadData:YES
                                                                 header:NO];
                                    }
                                }]];
                } else {
                    [actions addObject:[UIAction
                        actionWithTitle:LCLocalized(@"Stop Ignoring")
                                  image:[UIImage systemImageNamed:@"bell"]
                             identifier:nil
                                handler:^(__unused UIAction *action) {
                                    LCUpdaterVersionsViewController *c =
                                        weakSelf;
                                    if (!c ||
                                        c->_navButtonsToken != token ||
                                        !c->_match.ignored) {
                                        return;
                                    }
                                    LCUpdaterRestoreIgnoredBundle(ignoreBundle);
                                    c->_match.ignored = NO;
                                    [c refreshDetailNavigationButtons];
                                    [c scheduleCoalescedReloadData:YES
                                                             header:NO];
                                }]];
                }
            }
            // Current-version reinstall lives here (the
            // Current row carries no download button).
            NSUInteger reinstallScan = 0;
            for (LCSourceVersion *version in
                     controller->_versions) {
                if (++reinstallScan > 20) {
                    break;
                }
                LCUpdaterTargetResolution *rowResolution =
                    [controller rowResolutionForVersion:version];
                if (rowResolution.state !=
                        LCUpdaterTargetStateCurrent ||
                    !rowResolution.hasAllowedDownload) {
                    continue;
                }
                LCSourceVersion *picked = version;
                LCUpdaterSourceDisplayIdentity *identity =
                    LCUpdaterDisplayIdentityForVersion(
                        version, controller->_displayMap);
                [actions addObject:[UIAction
                    actionWithTitle:LCLocalized(@"Reinstall")
                              image:[UIImage
                                  systemImageNamed:@"arrow.down"]
                         identifier:nil
                            handler:^(__unused UIAction *action) {
                    LCUpdaterVersionsViewController *c =
                        weakSelf;
                    if (!c) {
                        return;
                    }
                    LCUpdaterDownloadThenInstallWithSourceIdentity(
                        c,
                        c->_installed.displayName.length
                            ? c->_installed.displayName
                            : c->_pageTitle,
                        c->_installed.version,
                        picked.displayVersion, picked,
                        c->_bundleIdentifier,
                        LCLocalized(@"Reinstall"), identity,
                        c->_iconURL, c->_installed.icon);
                }]];
                break;
            }
            if (actions.count) {
                UIBarButtonItem *menu = [[UIBarButtonItem alloc]
                    initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"]
                            style:UIBarButtonItemStylePlain
                           target:nil action:nil];
                menu.menu = [UIMenu menuWithTitle:@"" children:actions];
                menu.accessibilityLabel = LCLocalized(@"More Actions");
                [items addObject:menu];
            }
            controller.navigationItem.rightBarButtonItems = items;
        });
    });
}

/// One raw transition frame sample. The tick appends
/// this struct (no string formatting, no per-frame log
/// IO) so sampling cannot perturb the timing it measures;
/// lines are formatted once, in one log write, at stop.
typedef struct {
    double frame;
    double tMs;
    double offsetY;
    double adjTop;
    double insetTop;
    double safeTop;
    double headerH;
    double headerW;
    double boundsW;
    double contentH;
    double layouts;
    double navBarH;
    BOOL pendingH;
    BOOL pendingR;
    BOOL navHidden;
} LCUpdaterTransitionFrameSample;
- (void)transitionDisplayLinkTick:(CADisplayLink *)link {
    double ts = link.timestamp;
    if (_transitionLastFrameTs > 0) {
        double gapMs = (ts - _transitionLastFrameTs) * 1000.0;
        if (gapMs > _transitionMaxGapMs) {
            _transitionMaxGapMs = gapMs;
        }
    }
    _transitionLastFrameTs = ts;
    _transitionFrames++;
    if (_transitionFrameSamples.length <
            240 * sizeof(LCUpdaterTransitionFrameSample)) {
        UITableView *table = self.tableView;
        LCUpdaterTransitionFrameSample sample = {
            .frame = (double)_transitionFrames,
            .tMs = (ts - _transitionSamplerStartTs) * 1000.0,
            .offsetY = table.contentOffset.y,
            .adjTop = table.adjustedContentInset.top,
            .insetTop = table.contentInset.top,
            .safeTop = self.view.safeAreaInsets.top,
            .headerH = table.tableHeaderView.frame.size.height,
            .headerW = table.tableHeaderView.frame.size.width,
            .boundsW = table.bounds.size.width,
            .contentH = table.contentSize.height,
            .layouts = (double)_transitionLayouts,
            .navBarH = self.navigationController.navigationBar
                .frame.size.height,
            .pendingH = _pendingHeaderRebuild,
            .pendingR = _pendingReloadData,
            .navHidden =
                self.navigationController.navigationBarHidden,
        };
        [_transitionFrameSamples appendBytes:&sample
                                      length:sizeof(sample)];
    }
}
- (void)stopTransitionFrameSampler {
    [_transitionDisplayLink invalidate];
    _transitionDisplayLink = nil;
    _transitionLinkTarget = nil;
    NSUInteger count = _transitionFrameSamples.length /
        sizeof(LCUpdaterTransitionFrameSample);
    if (count) {
        const LCUpdaterTransitionFrameSample *samples =
            _transitionFrameSamples.bytes;
        NSMutableString *dump = [NSMutableString string];
        for (NSUInteger i = 0; i < count; i++) {
            const LCUpdaterTransitionFrameSample *f = &samples[i];
            [dump appendFormat:
                @"%@DetailTiming frame: f=%lu t=%.1f offsetY=%.2f "
                @"adjTop=%.2f insetTop=%.2f safeTop=%.2f "
                @"headerH=%.2f headerW=%.2f boundsW=%.2f "
                @"contentH=%.2f layouts=%lu pendingH=%@ "
                @"pendingR=%@ navHidden=%@ navBarH=%.2f",
                i ? @"\n" : @"",
                (unsigned long)f->frame, f->tMs, f->offsetY,
                f->adjTop, f->insetTop, f->safeTop, f->headerH,
                f->headerW, f->boundsW, f->contentH,
                (unsigned long)f->layouts,
                f->pendingH ? @"Y" : @"N",
                f->pendingR ? @"Y" : @"N",
                f->navHidden ? @"Y" : @"N", f->navBarH];
        }
        // Single write for the whole dump: one log append
        // instead of up to 240.
        LCLogDebug(@"%@", dump);
    }
    _transitionFrameSamples = nil;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // No LCUpdaterInstallSecondaryPageHeader here: this
    // page owns its detail header (kicker/meta/hero).
    // viewDidLoad can run at width < 1, where
    // LCSizeTableHeader installs nothing; the generic
    // title-only header then landed first in willAppear
    // and the metrics-signature + header-signature skips
    // stranded it for the page's life (device 50e380b:
    // big title only, no kicker/meta/hero). The
    // headerNeedsRefresh rebuild below installs the real
    // header instead.
    [self logDetailTiming:@"viewWillAppear"];
    // Transition-complete evidence: will->did spans ~520ms
    // in device logs while tap/viewDidLoad are single-digit
    // ms; the coordinator completion stamps where the
    // animation itself ends relative to viewDidAppear and
    // the first flush, splitting animation time from
    // post-transition work.
    id<UIViewControllerTransitionCoordinator> coordinator =
        self.transitionCoordinator;
    if (coordinator) {
        // Animator's own duration vs wall time to completion:
        // equal means the ~550ms is the animation itself
        // (system/LC container), completion >> duration with
        // large frame gaps means main-thread drag.
        LCLogDebug(
            @"DetailTiming transition-start: duration=%.0fms "
            @"interactive=%@ percent=%.2f",
            coordinator.transitionDuration * 1000.0,
            coordinator.isInteractive ? @"Y" : @"N",
            coordinator.percentComplete);
        [self stopTransitionFrameSampler];
        _transitionFrames = 0;
        _transitionLastFrameTs = 0;
        _transitionMaxGapMs = 0;
        _transitionLayouts = 0;
        _transitionFrameSamples = [NSMutableData data];
        _transitionSamplerStartTs = CACurrentMediaTime();
        _transitionLinkTarget =
            [[LCUpdaterWeakDisplayLinkTarget alloc] init];
        _transitionLinkTarget.target = self;
        _transitionLinkTarget.selector =
            @selector(transitionDisplayLinkTick:);
        _transitionDisplayLink = [CADisplayLink
            displayLinkWithTarget:_transitionLinkTarget
                         selector:@selector(tick:)];
        [_transitionDisplayLink
            addToRunLoop:[NSRunLoop mainRunLoop]
                 forMode:NSRunLoopCommonModes];
        __weak typeof(self) weakSelfTransition = self;
        [coordinator animateAlongsideTransition:nil
                                     completion:^(
            id<UIViewControllerTransitionCoordinatorContext> context) {
            LCUpdaterVersionsViewController *controller =
                weakSelfTransition;
            if (controller) {
                LCLogInfo(
                    @"DetailTiming transition-complete: %.1fms "
                    @"cancelled=%@ frames=%lu maxGap=%.1fms "
                    @"layouts=%lu versions=%lu",
                    ([NSDate timeIntervalSinceReferenceDate] -
                     controller->_detailTimingStart) * 1000.0,
                    context.isCancelled ? @"Y" : @"N",
                    (unsigned long)controller->_transitionFrames,
                    controller->_transitionMaxGapMs,
                    (unsigned long)controller->_transitionLayouts,
                    (unsigned long)controller->_versions.count);
                // Keep sampling 0.6s past completion: the
                // jitter may land in the post-transition
                // flush, not inside the animation.
                CADisplayLink *link =
                    controller->_transitionDisplayLink;
                dispatch_after(
                    dispatch_time(DISPATCH_TIME_NOW,
                                  (int64_t)(0.6 * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), ^{
                    if (controller->_transitionDisplayLink == link) {
                        [controller stopTransitionFrameSampler];
                    }
                });
            }
        }];
    }
    _viewAppeared = NO;
    if (!_lastLanguageToken) {
        _lastLanguageToken = [NSString stringWithFormat:@"%@|%@",
            [[NSUserDefaults standardUserDefaults]
                stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
            LCUpdaterUILocale().localeIdentifier ?: @""];
    }
    // Returning from translation settings may have changed
    // the config: clear the old config's attempted/retry/
    // displayed state before any reload below reconfigures
    // rows, so they re-auto under the new config.
    BOOL configChangedOnReturn =
        [self syncTranslationConfigIfChanged];
    if (!_hasAppearedOnce) {
        // Header must be final before the transition runs:
        // viewDidLoad may have sized it at a pre-layout
        // width, and the layout-pass path only marks it
        // dirty for the coalesced flush, which is gated
        // until after viewDidAppear + transition end — the
        // top header then visibly rebuilds ~550ms late.
        // Force layout now (willAppear precedes the
        // animation) and rebuild synchronously if the
        // metrics signature moved.
        [self.view layoutIfNeeded];
        BOOL headerNeedsRefresh = LCTableHeaderNeedsRefresh(
            self.tableView,
            self.tableView.bounds.size.width);
        LCLogDebug(
            @"DetailTiming willAppear-header: width=%.1f "
            @"needsRefresh=%@ headerHeight=%.1f",
            self.tableView.bounds.size.width,
            headerNeedsRefresh ? @"Y" : @"N",
            self.tableView.tableHeaderView.frame.size.height);
        if (headerNeedsRefresh) {
            [self reloadAppHeader];
            // The layout pass above scheduled a coalesced
            // header rebuild; this synchronous rebuild
            // satisfies it. Leaving the flag set made the
            // flush rebuild the header a second time right
            // after the transition (visible top jump).
            _pendingHeaderRebuild = NO;
            // Settle the header assignment's invalidated
            // layout before the transition starts and pin
            // to the top: otherwise the first transition
            // frame applies the new header height and the
            // content visibly jumps once mid-push.
            [self.view layoutIfNeeded];
            self.tableView.contentOffset = CGPointMake(
                0, -self.tableView.adjustedContentInset.top);
            LCLogDebug(
                @"DetailTiming willAppear-settle: "
                @"headerHeight=%.1f insetTop=%.1f offsetY=%.1f",
                self.tableView.tableHeaderView.frame.size.height,
                self.tableView.adjustedContentInset.top,
                self.tableView.contentOffset.y);
        }
        // Right nav buttons were first refreshed in
        // viewDidAppear, then the off-main menu scan took
        // ~238ms more: gear/menu landed ~790ms after tap,
        // the other half of the top display delay. Start
        // here instead: gear installs synchronously, the
        // scan overlaps the transition, and the dedupe
        // makes the viewDidAppear call a no-op.
        [self refreshDetailNavigationButtons];
        // First push: viewDidLoad just built header + model.
        // Invalidating caches and scheduling the full
        // header+table rebuild here made that flush land
        // immediately after the transition (reloadData ->
        // header -> reloadData + archived rescan): the push
        // stutter/garble. A snapshot staged before first
        // appearance still flushes from viewDidAppear.
        return;
    }
    [self refreshDetailNavigationButtons];
    // A download may have archived an IPA while covered,
    // newly providing an actual-size fallback: async
    // re-check, reload only if the archive set moved
    // (the old unconditional invalidate rescanned and
    // reloaded on every return).
    [self recheckArchivedIPAsAsync];
    // A release alias may have been recorded while this page
    // was off-screen (install confirmed in LiveContainer):
    // recompute the direct resolution so it stops showing
    // "Update available" for the release just installed.
    BOOL resolutionMoved = NO;
    if (_directSource && self.selectedSourceApp) {
        LCUpdaterTargetResolution *fresh =
            LCUpdaterResolveSourceTargetForInstalledBundle(
                LCUpdaterTargetSourceFromSourceApp(
                    self.selectedSourceApp),
                _installed.bundleIdentifier,
                _installed.version, _installed.buildVersion);
        resolutionMoved = fresh.state != _resolution.state ||
            ![fresh.targetIdentity ?: @""
                isEqualToString:_resolution.targetIdentity ?: @""] ||
            ![fresh.targetCandidate.version ?: @""
                isEqualToString:
                    _resolution.targetCandidate.version ?: @""] ||
            ![fresh.targetCandidate.buildVersion ?: @""
                isEqualToString:
                    _resolution.targetCandidate.buildVersion ?: @""];
        _resolution = fresh;
    }
    NSString *languageToken = [NSString stringWithFormat:@"%@|%@",
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @""];
    BOOL languageMoved = _lastLanguageToken &&
        ![_lastLanguageToken isEqualToString:languageToken];
    _lastLanguageToken = languageToken;
    // Return-appearance gate: nothing the page renders
    // moved while covered (no staged snapshot, no pending
    // work, same translation config/language/resolution)
    // -- the old code scheduled a full header+table reload
    // here and the flush landed a second one after the
    // pop transition. Snapshot arrivals while covered
    // stage _pendingSnapshot, so they still publish once
    // via viewDidAppear's flush.
    if (!_pendingSnapshot && !_pendingReloadData &&
        !_pendingHeaderRebuild && !_pendingRowReloads.count &&
        !configChangedOnReturn && !resolutionMoved &&
        !languageMoved) {
        return;
    }
    // Something moved: the collapsed index cache keys off
    // the old list state and must not survive the return.
    _collapsedVersionIndexes = nil;
    _pinScanToken++;
    if (animated || LCUpdaterHostTransitionCoordinator(self)) {
        // Inside a push/pop transition the header + reload
        // must not run synchronously (#38): stage the full
        // rebuild in the coalesced flush, which waits for
        // viewDidAppear + visible-top + no ancestor
        // transition. A staged snapshot stays staged and
        // applies atomically in that flush.
        [self scheduleCoalescedReloadData:YES header:YES];
        return;
    }
    // This appearance rebuilds header + table in full, so
    // any coalesced work dirtied while covered is satisfied;
    // a staged snapshot applies first, in this same turn.
    // Counts-match gate (shared with the flush): the
    // pre-header reload only publishes changed counts, so
    // matching counts rebuild in one reload total.
    [self applyPendingSnapshotIfNeeded];
    [self reloadHeaderAndTableNow];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    _viewAppeared = YES;
    _flushPollCount = 0;
    BOOL firstAppear = !_hasAppearedOnce;
    _hasAppearedOnce = YES;
    [self logDetailTiming:@"viewDidAppear"];
    if (firstAppear && !_cellConfigAggregateLogged) {
        _cellConfigAggregateLogged = YES;
        LCLogDebug(@"DetailTiming cell-config first-screen: "
                     @"n=%lu avg=%.2fms max=%.2fms",
            (unsigned long)_cellConfigCount,
            _cellConfigCount
                ? _cellConfigTotalMs / (double)_cellConfigCount
                : 0.0,
            _cellConfigMaxMs);
    }
    [self refreshDetailNavigationButtons];
    if (firstAppear) {
        // Publish pinned collapsed rows deferred during the
        // push (see collapsedVersionIndexes): the scan now
        // runs off-main and reloads only when a pin actually
        // changes the visible set. Clearing the cache and
        // asking once schedules it; head rows stay published
        // until it lands.
        _collapsedVersionIndexes = nil;
        _pinScanToken++;
        [self collapsedVersionIndexes];
    }
    // Config may have moved while covered without a
    // viewWillAppear reload path running first (staged
    // flush): sync again before auto-translate starts.
    BOOL configChanged =
        [self syncTranslationConfigIfChanged];
    // Auto-translate starts only now that the page has
    // appeared (gated in syncDescriptionTranslation and in
    // row configuration): starting it from viewWillAppear /
    // cell configuration during the push transition was the
    // #38 storm. The coalesced reload reconfigures rows so
    // their auto-translate can start from a stable page.
    [self syncDescriptionTranslation];
    if (_pendingReloadData || _pendingHeaderRebuild ||
        _pendingSnapshot || _pendingRowReloads.count) {
        [self scheduleCoalescedReloadData:NO header:NO];
    } else if (configChanged) {
        // Rows must reconfigure to drop the old config's
        // displayed translations and re-auto, even when the
        // new config has no key / is disabled (originals must
        // show again).
        [self scheduleCoalescedReloadData:YES header:NO];
    } else if (LCUpdaterTranslationEnabled() &&
               LCUpdaterTranslationAPIKeyRead()) {
        // Auto-translate arming only needs the visible version
        // rows reconfigured (their first configuration ran
        // before _viewAppeared). A full reloadData here
        // re-measured every section right after the push
        // transition. Deferred past the transition tail and
        // re-gated, so a quick pop/cover drops it.
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            LCUpdaterVersionsViewController *controller = weakSelf;
            if (!controller || !controller->_viewAppeared ||
                !controller.view.window ||
                LCUpdaterHostTransitionCoordinator(controller) ||
                !LCUpdaterHostIsVisibleTop(controller) ||
                controller.tableView.isDragging ||
                controller.tableView.isDecelerating) {
                return;
            }
            NSInteger section = [controller versionsSectionIndex];
            NSMutableArray<NSIndexPath *> *rows =
                [NSMutableArray array];
            for (NSIndexPath *path in
                 controller.tableView.indexPathsForVisibleRows) {
                if (path.section == section) {
                    [rows addObject:path];
                }
            }
            if (rows.count &&
                ![controller tableCountsMatchCachedCounts]) {
                [controller scheduleCoalescedReloadData:YES
                                                 header:NO];
            } else if (rows.count) {
                [UIView performWithoutAnimation:^{
                    [controller.tableView
                        reloadRowsAtIndexPaths:rows
                              withRowAnimation:
                                  UITableViewRowAnimationNone];
                }];
            }
        });
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Pop starts its own willAppear sampler on return; a
    // sampler left running here would count the pop frames
    // into the next push if completion never fired.
    if (!self.transitionCoordinator) {
        [self stopTransitionFrameSampler];
    }
    _viewAppeared = NO;
    // Leaving for good (pop/dismiss, not covered by a push):
    // abandon auto-translation instead of letting completions
    // reload a page that is going away.
    if (self.isMovingFromParentViewController ||
        self.isBeingDismissed) {
        [_descriptionTranslator cancelPendingTranslation];
        _pendingSnapshot = nil;
    }
}
- (void)invalidateArchivedIPAs {
    _archivedIPAsCache = nil;
    _archivedSizeIndex = nil;
    _archivedSignature = nil;
    _archivedIPAsLoaded = NO;
    _archivedScanGeneration++;
    // Release the in-flight slot too: the running scan's
    // result is stale by generation and its completion
    // only clears the slot if it still owns it, so a fresh
    // scan may start now instead of every size lookup
    // no-oping until the stale scan lands (and then still
    // needing another lookup/reload to ever rescan).
    _archivedScanInFlight = NO;
}
/// Content signature of an archive list (the fields the
/// size index reads): equal signature = equal sizes.
+ (NSString *)archivedSignatureForArchives:
    (NSArray<LCUpdaterArchivedIPA *> *)archives {
    NSMutableString *sig = [NSMutableString string];
    for (LCUpdaterArchivedIPA *archived in archives ?: @[]) {
        [sig appendFormat:@"%@|%lld|%@|%@|%@|%@;",
            archived.fileName ?: @"", (long long)archived.size,
            archived.bundleIdentifier ?: @"",
            archived.actualBundleIdentifier ?: @"",
            archived.version ?: @"",
            archived.buildVersion ?: @""];
    }
    return sig;
}
/// Async archive re-check for return appearances and
/// snapshot applies: the old code invalidated the cache
/// unconditionally, so every return rescanned the
/// directory and reloaded header+table when it landed.
/// Now the cached sizes stay up; only a changed archive
/// set swaps the cache and schedules the reload. Not
/// loaded yet = nothing to re-check (the lazy size scan
/// owns first load).
- (void)recheckArchivedIPAsAsync {
    if (!_archivedIPAsLoaded || _archivedScanInFlight) {
        return;
    }
    _archivedScanInFlight = YES;
    NSUInteger generation = _archivedScanGeneration;
    _archivedScanInFlightGeneration = generation;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterAppDownloadManager sharedManager]
        refreshArchivedIPAsCacheWithCompletion:^(
            NSArray<LCUpdaterArchivedIPA *> *archives) {
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (controller->_archivedScanInFlightGeneration ==
                generation) {
            controller->_archivedScanInFlight = NO;
        }
        if (controller->_archivedScanGeneration != generation) {
            // Invalidated mid-recheck: repaint so the size
            // lookups start a fresh scan instead of leaving
            // the cleared cache unloaded until some other
            // reload happens to run.
            if (!controller->_archivedIPAsLoaded) {
                [controller scheduleCoalescedReloadData:YES
                                                 header:YES];
            }
            return;
        }
        NSString *sig = [LCUpdaterVersionsViewController
            archivedSignatureForArchives:archives];
        if ([sig isEqualToString:
                controller->_archivedSignature ?: @""]) {
            return;
        }
        controller->_archivedIPAsCache = archives;
        controller->_archivedSignature = sig;
        // Size index rebuild is a dictionary walk over the
        // archive list; keep it off the landing turn.
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary<NSString *, NSDictionary *> *index =
                LCUpdaterArchivedSizeIndex(archives);
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterVersionsViewController *c = weakSelf;
                if (!c || c->_archivedScanGeneration !=
                        generation ||
                    ![c->_archivedSignature isEqualToString:sig]) {
                    return;
                }
                c->_archivedSizeIndex = index;
                [c scheduleCoalescedReloadData:YES header:YES];
            });
        });
    }];
}
/// Declared size if valid, else the archived IPA's actual size
/// for this page's bundle (scanned once, then cached for the
/// header and every version row).
- (NSNumber *)displaySizeForVersion:(LCSourceVersion *)version {
    if (!version) {
        return nil;
    }
    NSNumber *declared = LCUpdaterNormalizedDeclaredSize(version.size) ?:
        LCUpdaterNormalizedDeclaredSize(version.displaySize);
    if (declared) {
        return declared;
    }
    if (!_archivedIPAsLoaded) {
        // archivedIPAs is a dispatch_sync filesystem scan (IPA
        // index + package reads). Calling it here blocked the
        // main thread inside viewDidLoad's header build and
        // again in cell configuration. Scan off-main once;
        // size lines appear via the coalesced reload when it
        // lands. Declared sizes never reach this path.
        if (!_archivedScanInFlight) {
            _archivedScanInFlight = YES;
            NSUInteger generation = _archivedScanGeneration;
            _archivedScanInFlightGeneration = generation;
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_global_queue(
                               QOS_CLASS_USER_INITIATED, 0), ^{
                NSArray<LCUpdaterArchivedIPA *> *archives =
                    [[LCUpdaterAppDownloadManager sharedManager]
                        archivedIPAs];
                // Prebuild the size index here, off-main with
                // the scan, so the landing reload's cells are
                // dictionary lookups instead of archive scans.
                NSDictionary<NSString *, NSDictionary *> *sizeIndex =
                    LCUpdaterArchivedSizeIndex(archives);
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterVersionsViewController *controller =
                        weakSelf;
                    if (!controller) {
                        return;
                    }
                    if (controller->_archivedScanInFlightGeneration ==
                            generation) {
                        controller->_archivedScanInFlight = NO;
                    }
                    if (controller->_archivedScanGeneration !=
                        generation) {
                        // Invalidated mid-scan: do not publish
                        // stale archives; repaint so the size
                        // lookups rescan instead of waiting
                        // for an unrelated reload.
                        [controller scheduleCoalescedReloadData:YES
                                                         header:YES];
                        return;
                    }
                    controller->_archivedIPAsCache = archives;
                    controller->_archivedSignature =
                        [LCUpdaterVersionsViewController
                            archivedSignatureForArchives:archives];
                    controller->_archivedSizeIndex = sizeIndex;
                    controller->_archivedIPAsLoaded = YES;
                    [controller scheduleCoalescedReloadData:YES
                                                     header:YES];
                });
            });
        }
        return nil;
    }
    NSString *bundle = _bundleIdentifier.length
        ? _bundleIdentifier
        : (_installed.bundleIdentifier.length
            ? _installed.bundleIdentifier
            : self.selectedSourceApp.bundleIdentifier);
    return LCUpdaterArchivedDisplaySizeFromIndex(
        _archivedSizeIndex, bundle, version);
}
- (void)openManage {
    if (!_installed) return;
    LCUpdaterInstalledManageViewController *page =
        [[LCUpdaterInstalledManageViewController alloc] initWithApp:_installed match:_match];
    page.sourceDisplayMap = _displayMap;
    [self.navigationController pushViewController:page animated:YES];
}
- (BOOL)hasSourcePicker {
    return _sourceApps.count > 1;
}
- (NSInteger)versionsSectionIndex {
    // Derive from sectionKindAtIndex: instead of mirroring
    // its arithmetic: the Copy section moved first
    // (2026-12-28) and the hand-mirrored
    // hasSourcePicker-only offset silently pointed every
    // version-row reload (Expand/Translate/coalesced) one
    // section too high, at the 48pt Copy header row
    // (ExpandDiag: reloadRows section=0, version rows in
    // section=1).
    // Versions always precedes Description (the fallback
    // kind), so the scan terminates at the Versions
    // section without needing the section count.
    for (NSInteger section = 0; section < 8; section++) {
        if ([self sectionKindAtIndex:section] ==
            LCUpdaterVersionsSectionVersions) {
            return section;
        }
    }
    return -1;
}
- (void)selectSourceAtIndex:(NSInteger)index {
    if (_pendingSnapshot) {
        // The picker rows on screen are the old model's; the
        // tapped index may not mean the same source in the
        // staged one. Publish the staged snapshot and let the
        // user tap again on fresh rows.
        [self applyPendingSnapshotIfNeeded];
        [self reloadHeaderAndTableNow];
        return;
    }
    if (index < 0 || index >= (NSInteger)_sourceApps.count ||
        index == _selectedSourceIndex) {
        return;
    }
    _selectedSourceIndex = index;
    LCSourceApp *app = _sourceApps[(NSUInteger)index];
    self.selectedSourceApp = app;
    _versions = app.versions ?: @[];
    _directSource = YES;
    _resolution = LCUpdaterResolveSourceTargetForInstalledBundle(
        LCUpdaterTargetSourceFromSourceApp(app),
        _installed.bundleIdentifier,
        _installed.version, _installed.buildVersion);
    if (app.iconURL) {
        _iconURL = app.iconURL;
    }
    self.appDescription = app.appDescription;
    self.appSubtitle = app.subtitle;
    [_expandedRows removeAllObjects];
    [_fullNotesRows removeAllObjects];
    _whatsNewExpanded = NO;
    [self clearRowTranslationState];
    _showAllVersions = NO;
    _collapsedVersionIndexes = nil;
    _pinScanToken++;
    LCUpdaterLightHaptic();
    // The Follow menu gates on the picked source (self-plugin /
    // blank bundle): refresh it, or it stays stale across the
    // source switch.
    [self refreshDetailNavigationButtons];
    // Counts-match gate: picker/versions/description counts
    // usually survive a source switch, so one reload total;
    // changed counts keep the publish-first order (#38).
    [self reloadHeaderAndTableNow];
}
/// The real locked source app behind this page, if unlocking is
/// the way to a download: the picked source on a direct page, or
/// the aggregate match's preserved locked source on the installed
/// (aggregate) page, which has no selectedSourceApp.
/// Locked state for the current model identity, computed
/// once: needs-unlock scans the locked app's versions for
/// a download URL, and the row check below was a linear
/// containsObject: plus two canonical-key derivations per
/// cell. Identity key = _versions/_match/selectedSourceApp
/// pointers + direct flag; a snapshot apply or source
/// switch replaces at least one of them. (In-place
/// mutation of a version's downloadURL under the same
/// identities would stale this, as it would the row
/// resolution cache; unlock refresh publishes new objects.)
- (void)refreshLockedCacheIfNeeded {
    if (_lockedCacheValid &&
        _lockedCacheVersions == _versions &&
        _lockedCacheMatch == _match &&
        _lockedCacheSelected == self.selectedSourceApp &&
        _lockedCacheDirect == _directSource) {
        return;
    }
    _lockedCacheVersions = _versions;
    _lockedCacheMatch = _match;
    _lockedCacheSelected = self.selectedSourceApp;
    _lockedCacheDirect = _directSource;
    _lockedCacheValid = YES;
    LCSourceApp *candidate = _directSource
        ? self.selectedSourceApp : _match.lockedSourceApp;
    _lockedCachedApp = LCUpdaterAppNeedsUnlock(candidate)
        ? candidate : nil;
    if (_lockedCachedApp) {
        NSMutableSet<NSValue *> *versionSet =
            [NSMutableSet setWithCapacity:
                _lockedCachedApp.versions.count];
        for (LCSourceVersion *version in
                 _lockedCachedApp.versions ?: @[]) {
            [versionSet addObject:
                [NSValue valueWithNonretainedObject:version]];
        }
        _lockedCachedVersionSet = [versionSet copy];
        _lockedCachedSourceKey = LCUpdaterCanonicalJSONSourceKey(
            _lockedCachedApp.sourceURL.absoluteString);
    } else {
        _lockedCachedVersionSet = nil;
        _lockedCachedSourceKey = nil;
    }
}
- (LCSourceApp *)lockedSourceApp {
    [self refreshLockedCacheIfNeeded];
    return _lockedCachedApp;
}
/// Locked app for one version row: on the aggregate page only
/// rows belonging to the locked source offer Unlock. O(1):
/// pointer set hit, else one canonical-key derivation for
/// the row against the cached locked key.
- (LCSourceApp *)lockedSourceAppForVersion:(LCSourceVersion *)version {
    LCSourceApp *locked = [self lockedSourceApp];
    if (!locked || _directSource) {
        return locked;
    }
    if (version &&
        [_lockedCachedVersionSet containsObject:
            [NSValue valueWithNonretainedObject:version]]) {
        return locked;
    }
    // Canonical derivation cached per version identity,
    // validated by its source URL: this ran per cell.
    if (!_canonicalKeyCache) {
        _canonicalKeyCache = [NSMutableDictionary dictionary];
    }
    NSValue *cacheKey =
        [NSValue valueWithNonretainedObject:version];
    NSDictionary *cachedKey = _canonicalKeyCache[cacheKey];
    NSString *rowKey = nil;
    if (cachedKey &&
        [cachedKey[@"url"] isEqualToString:
            version.sourceURL.absoluteString ?: @""]) {
        rowKey = cachedKey[@"key"];
    } else {
        rowKey = LCUpdaterCanonicalJSONSourceKey(
            version.sourceURL.absoluteString) ?: @"";
        if (_canonicalKeyCache.count > 512) {
            [_canonicalKeyCache removeAllObjects];
        }
        _canonicalKeyCache[cacheKey] = @{
            @"url": version.sourceURL.absoluteString ?: @"",
            @"key": rowKey,
        };
    }
    return rowKey.length &&
            [rowKey isEqualToString:_lockedCachedSourceKey ?: @""]
        ? locked : nil;
}
/// Point the description translator at the current originals and
/// kick auto-translation (key configured + language differs). The
/// reload rebuilds the header tagline and the Description section.
- (void)syncDescriptionTranslation {
    [_descriptionTranslator setDescription:self.appDescription
                                  subtitle:self.appSubtitle];
    if (!_viewAppeared) {
        // Set the originals (toggle state is correct for the
        // first paint) but do not START auto-translation
        // before the page has appeared; viewDidAppear
        // re-syncs and starts it from a stable page (#38).
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_descriptionTranslator autoTranslateWithReload:^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller || !controller.isViewLoaded) {
            return;
        }
        // Full reloadData (not reloadSections: translation
        // landing flips showsToggle, so the Description
        // section grows 1 -> 2 rows), coalesced and deferred
        // until after appearance/transition (#38): the
        // description + subtitle + version-row completions
        // landing together during the push become ONE
        // header rebuild + reloadData, not a stack of them.
        [controller scheduleCoalescedReloadData:YES header:YES];
    }];
}

/// FNV mix of every version field the rows/header render
/// (notes by length+hash): the header content signature
/// must move when any version's rendered fields move, not
/// just the first/target, or the skip would strand rows.
- (NSUInteger)versionsContentHash {
    if (_cachedVersionsHashFor == _versions) {
        return _cachedVersionsHash;
    }
    uint64_t hash = 1469598103934665603ULL;
    for (LCSourceVersion *version in _versions ?: @[]) {
        NSString *field = version.version;
        hash ^= (uint64_t)field.length; hash *= 1099511628211ULL;
        hash ^= (uint64_t)[field hash]; hash *= 1099511628211ULL;
        field = version.buildVersion;
        hash ^= (uint64_t)field.length; hash *= 1099511628211ULL;
        hash ^= (uint64_t)[field hash]; hash *= 1099511628211ULL;
        field = version.displayVersion;
        hash ^= (uint64_t)field.length; hash *= 1099511628211ULL;
        hash ^= (uint64_t)[field hash]; hash *= 1099511628211ULL;
        field = version.downloadURL.absoluteString;
        hash ^= (uint64_t)field.length; hash *= 1099511628211ULL;
        hash ^= (uint64_t)[field hash]; hash *= 1099511628211ULL;
        field = version.assetName;
        hash ^= (uint64_t)field.length; hash *= 1099511628211ULL;
        hash ^= (uint64_t)[field hash]; hash *= 1099511628211ULL;
        field = version.sourceName;
        hash ^= (uint64_t)field.length; hash *= 1099511628211ULL;
        hash ^= (uint64_t)[field hash]; hash *= 1099511628211ULL;
        field = version.sourceURL.absoluteString;
        hash ^= (uint64_t)field.length; hash *= 1099511628211ULL;
        hash ^= (uint64_t)[field hash]; hash *= 1099511628211ULL;
        hash ^= (uint64_t)version.localizedDescription.length;
        hash *= 1099511628211ULL;
        hash ^= (uint64_t)[version.localizedDescription hash];
        hash *= 1099511628211ULL;
        hash ^= (uint64_t)[version.releaseDate
            timeIntervalSinceReferenceDate];
        hash *= 1099511628211ULL;
        hash ^= (uint64_t)(version.size ?: version.displaySize)
            .unsignedLongLongValue;
        hash *= 1099511628211ULL;
        hash ^= version.prerelease ? 1 : 0;
        hash *= 1099511628211ULL;
    }
    _cachedVersionsHashFor = _versions;
    _cachedVersionsHash = (NSUInteger)hash;
    return _cachedVersionsHash;
}
/// App detail header, prototype p10 exact anatomy:
/// icon 44 left line 16, kicker "< App" 12/700 accent,
/// title 28, meta 12 (installed -> target - source, or
/// v - size - source), then the gradient hero when an
/// Update/Install primary exists (vX available /
/// size - date / white down-Update pill + ghost
/// Versions). Manage gear 36 neutral top-right is the
/// retained Manage entry (prototype p5); Reinstall /
/// Unlock keep the round primary beside it. Tagline
/// (app subtitle) retained under meta.
- (UIView *)detailHeaderViewWithManageHandler:(void (^ _Nullable)(void))manageHandler
                                 primaryTitle:(NSString * _Nullable)primaryTitle
                            primaryResolution:(LCUpdaterTargetResolution * _Nullable)primaryResolution
                               primaryHandler:(void (^ _Nullable)(void))primaryHandler
                                 fileSizeLine:(NSString * _Nullable)fileSizeLine {
    CGFloat width = MAX(self.tableView.bounds.size.width, 1);
    UIView *wrap = [[UIView alloc] initWithFrame:
        CGRectMake(0, 0, width, 1)];
    UIImageView *icon = LCMakeAppIconView();
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    icon.layer.cornerRadius = 12;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    LCApplyIcon(icon, _installed.icon);
    if (!_installed.icon && _iconURL.absoluteString.length) {
        UIImage *cached = [[LCUpdaterIconLoader sharedLoader]
            cachedIconForURL:_iconURL];
        if (cached) {
            LCApplyIcon(icon, cached);
        } else {
            __weak UIImageView *weakIcon = icon;
            [[LCUpdaterIconLoader sharedLoader]
                loadIconURL:_iconURL
                 completion:^(UIImage *image) {
                     if (image) {
                         LCApplyIcon(weakIcon, image);
                     }
                 }];
        }
    }
    UILabel *kicker = [[UILabel alloc] init];
    kicker.translatesAutoresizingMaskIntoConstraints = NO;
    kicker.font = [UIFont systemFontOfSize:12
        weight:UIFontWeightBold];
    kicker.textColor = LCUpdaterAccentColor();
    kicker.attributedText = [[NSAttributedString alloc]
        initWithString:[NSString stringWithFormat:@"\u2039 %@",
            LCLocalized(@"App")]
            attributes:@{NSKernAttributeName: @1.4}];
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = [UIFont systemFontOfSize:28
        weight:UIFontWeightHeavy];
    title.textColor = LCUpdaterInkColor();
    title.numberOfLines = 1;
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    title.text = _pageTitle.length ? _pageTitle
        : (_installed.displayName ?: LCLocalized(@"App"));
    LCSourceVersion *target = [self latestDownloadableVersion];
    LCSourceVersion *metaVersion = target ?: _versions.firstObject;
    LCUpdaterSourceDisplayIdentity *metaIdentity =
        LCUpdaterDisplayIdentityForResolutionSource(
            _resolution.targetSource, _displayMap) ?:
        LCUpdaterDisplayIdentityForResolutionSource(
            _resolution.metadataSource, _displayMap);
    NSString *sourceText = LCUpdaterWideSourceLabel(metaIdentity);
    NSString *sizeText = fileSizeLine;
    NSRange colon = [sizeText rangeOfString:@": "];
    if (colon.location == NSNotFound) {
        colon = [sizeText rangeOfString:@"\uff1a"];
    }
    if (colon.location != NSNotFound) {
        sizeText = [sizeText substringFromIndex:
            colon.location + colon.length];
    }
    sizeText = [sizeText stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    BOOL heroState = primaryHandler &&
        (primaryResolution.state == LCUpdaterTargetStateUpdate ||
         primaryResolution.state == LCUpdaterTargetStateInstall);
    NSMutableArray<NSString *> *metaParts = [NSMutableArray array];
    if (_installed.version.length &&
        metaVersion.displayVersion.length &&
        ![_installed.version isEqualToString:
            metaVersion.version ?: @""]) {
        [metaParts addObject:[NSString stringWithFormat:
            @"%@ \u2192 %@", _installed.version,
            metaVersion.displayVersion]];
    } else if (metaVersion.displayVersion.length) {
        NSString *v = metaVersion.displayVersion;
        [metaParts addObject:[v hasPrefix:@"v"] ? v
            : [@"v" stringByAppendingString:v]];
        if (sizeText.length) {
            [metaParts addObject:sizeText];
        }
    } else if (_installed.version.length) {
        [metaParts addObject:_installed.version];
    }
    if (sourceText.length) {
        [metaParts addObject:sourceText];
    }
    UILabel *meta = [[UILabel alloc] init];
    meta.translatesAutoresizingMaskIntoConstraints = NO;
    meta.font = LCScaledFont(12, UIFontWeightRegular);
    meta.textColor = LCUpdaterSecondaryTextColor();
    meta.numberOfLines = 1;
    meta.lineBreakMode = NSLineBreakByTruncatingTail;
    meta.adjustsFontForContentSizeCategory = YES;
    meta.text = [metaParts componentsJoinedByString:@" \u00b7 "];
    meta.hidden = meta.text.length == 0;
    if (metaIdentity.accessibleLabel.length &&
        ![metaIdentity.accessibleLabel
            isEqualToString:sourceText]) {
        NSMutableArray<NSString *> *parts =
            [metaParts mutableCopy];
        if (sourceText.length) {
            [parts removeObject:sourceText];
            [parts addObject:metaIdentity.accessibleLabel];
        }
        meta.accessibilityLabel =
            [parts componentsJoinedByString:@", "];
    }
    UILabel *tagline = [[UILabel alloc] init];
    tagline.translatesAutoresizingMaskIntoConstraints = NO;
    tagline.font = LCScaledFont(12, UIFontWeightRegular);
    tagline.textColor = LCUpdaterSecondaryTextColor();
    tagline.numberOfLines = 3;
    tagline.lineBreakMode = NSLineBreakByTruncatingTail;
    tagline.adjustsFontForContentSizeCategory = YES;
    tagline.text = _descriptionTranslator.displaySubtitle;
    tagline.hidden = YES; // prototype p10: no tagline row
    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(12, UIFontWeightSemibold);
    status.textColor = LCUpdaterAccentColor();
    status.numberOfLines = 1;
    status.lineBreakMode = NSLineBreakByTruncatingTail;
    status.adjustsFontForContentSizeCategory = YES;
    BOOL showStatus = !heroState &&
        _resolution.state == LCUpdaterTargetStateUpdate;
    status.text = showStatus
        ? LCUpdaterResolutionHeaderStatus(_resolution, _installed)
        : nil;
    status.hidden = YES; // prototype p10: meta+hero carry status
    UIStackView *text = [[UIStackView alloc]
        initWithArrangedSubviews:@[kicker, title, meta,
                                   tagline, status]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    icon.hidden = YES; // prototype p10 head has no icon
    [wrap addSubview:icon];
    [wrap addSubview:text];
    NSMutableArray<NSLayoutConstraint *> *constraints =
        [NSMutableArray arrayWithArray:@[
            [icon.leadingAnchor
                constraintEqualToAnchor:wrap.leadingAnchor
                               constant:16],
            [icon.topAnchor
                constraintEqualToAnchor:wrap.topAnchor
                               constant:12],
            [icon.widthAnchor
                constraintEqualToConstant:kLCDensityLargeIcon],
            [icon.heightAnchor
                constraintEqualToConstant:kLCDensityLargeIcon],
            [text.leadingAnchor
                constraintEqualToAnchor:wrap.leadingAnchor
                               constant:16],
            [text.topAnchor
                constraintEqualToAnchor:wrap.topAnchor
                               constant:12],
        ]];
    // Top-right round actions: Manage gear outermost;
    // round primary only when there is no hero.
    UIView *rowLeading = nil;
    if (manageHandler) {
        UIButton *manage = [LCUpdaterExpandedHitButton
            buttonWithType:UIButtonTypeCustom];
        manage.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *config =
            [UIButtonConfiguration plainButtonConfiguration];
        config.background.backgroundColor =
            LCUpdaterNeutralFillColor();
        config.background.cornerRadius = 18;
        config.baseForegroundColor =
            LCUpdaterSecondaryTextColor();
        config.contentInsets = NSDirectionalEdgeInsetsZero;
        config.image = [UIImage
            systemImageNamed:@"gearshape"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:15
                    weight:UIImageSymbolWeightSemibold]];
        manage.configuration = config;
        manage.accessibilityLabel = LCLocalized(@"Manage");
        manage.accessibilityHint = LCLocalized(
            @"Open source linking, archives, and app options");
        [manage addAction:[UIAction
            actionWithHandler:^(__unused UIAction *action) {
                manageHandler();
            }] forControlEvents:UIControlEventTouchUpInside];
        [wrap addSubview:manage];
        [constraints addObjectsFromArray:@[
            [manage.trailingAnchor
                constraintEqualToAnchor:wrap.trailingAnchor
                               constant:-16],
            [manage.topAnchor
                constraintEqualToAnchor:wrap.topAnchor
                               constant:12],
            [manage.widthAnchor
                constraintEqualToConstant:kLCDensityLargeRound],
            [manage.heightAnchor
                constraintEqualToConstant:kLCDensityLargeRound],
        ]];
        rowLeading = manage;
    }
    if (primaryHandler && primaryTitle.length && !heroState) {
        UIButton *primary = [LCUpdaterExpandedHitButton
            buttonWithType:UIButtonTypeCustom];
        primary.translatesAutoresizingMaskIntoConstraints = NO;
        LCUpdaterTargetResolution *actionResolution =
            primaryResolution ?: _resolution;
        BOOL unlockAction = !primaryResolution;
        BOOL reinstall =
            actionResolution.state == LCUpdaterTargetStateCurrent;
        UIButtonConfiguration *config =
            [UIButtonConfiguration filledButtonConfiguration];
        config.background.backgroundColor = reinstall
            ? LCUpdaterWarningBadgeFillColor()
            : LCUpdaterAccentFillColor();
        config.background.cornerRadius = 18;
        config.baseForegroundColor = reinstall
            ? LCUpdaterWarningBadgeTextColor()
            : LCUpdaterAccentColor();
        config.contentInsets = NSDirectionalEdgeInsetsZero;
        config.image = [UIImage
            systemImageNamed:unlockAction
                ? @"lock.open.fill" : @"arrow.down"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:15
                    weight:UIImageSymbolWeightSemibold]];
        primary.configuration = config;
        primary.accessibilityLabel =
            LCUpdaterInstallAccessibilityLabel(
                actionResolution, title.text,
                LCUpdaterResolutionVersionString(
                    actionResolution, nil),
                LCUpdaterDisplayIdentityForVersion(
                    target, _displayMap)) ?: primaryTitle;
        primary.accessibilityHint =
            LCUpdaterInstallAccessibilityHint();
        [primary addAction:[UIAction
            actionWithHandler:^(__unused UIAction *action) {
                primaryHandler();
            }] forControlEvents:UIControlEventTouchUpInside];
        [wrap addSubview:primary];
        [constraints addObjectsFromArray:@[
            [primary.topAnchor
                constraintEqualToAnchor:wrap.topAnchor
                               constant:12],
            [primary.widthAnchor
                constraintEqualToConstant:kLCDensityLargeRound],
            [primary.heightAnchor
                constraintEqualToConstant:kLCDensityLargeRound],
            rowLeading
                ? [primary.trailingAnchor
                    constraintEqualToAnchor:rowLeading.leadingAnchor
                                   constant:-8]
                : [primary.trailingAnchor
                    constraintEqualToAnchor:wrap.trailingAnchor
                                   constant:-16],
        ]];
        rowLeading = primary;
    }
    [constraints addObject:rowLeading
        ? [text.trailingAnchor
            constraintEqualToAnchor:rowLeading.leadingAnchor
                           constant:-8]
        : [text.trailingAnchor
            constraintEqualToAnchor:wrap.trailingAnchor
                           constant:-16]];
    UIView *bottomAnchorView = text;
    if (heroState) {
        LCUpdaterDetailHeroView *hero =
            [[LCUpdaterDetailHeroView alloc] init];
        hero.translatesAutoresizingMaskIntoConstraints = NO;
        UILabel *heroTitle = [[UILabel alloc] init];
        heroTitle.translatesAutoresizingMaskIntoConstraints = NO;
        heroTitle.font = [UIFont systemFontOfSize:16
            weight:UIFontWeightBold];
        heroTitle.textColor = [UIColor whiteColor];
        heroTitle.numberOfLines = 1;
        heroTitle.lineBreakMode = NSLineBreakByTruncatingTail;
        heroTitle.text = LCLocalizedFormat(@"%@ available",
            metaVersion.displayVersion ?: @"");
        NSMutableArray<NSString *> *heroParts =
            [NSMutableArray array];
        if (sizeText.length) {
            [heroParts addObject:sizeText];
        }
        NSString *date = LCFormatDate(metaVersion.releaseDate);
        if (date.length) {
            [heroParts addObject:date];
        }
        UILabel *heroMeta = [[UILabel alloc] init];
        heroMeta.translatesAutoresizingMaskIntoConstraints = NO;
        heroMeta.font = [UIFont systemFontOfSize:12
            weight:UIFontWeightRegular];
        heroMeta.textColor = [[UIColor whiteColor]
            colorWithAlphaComponent:0.85];
        heroMeta.numberOfLines = 1;
        heroMeta.lineBreakMode = NSLineBreakByTruncatingTail;
        heroMeta.text = [heroParts
            componentsJoinedByString:@" \u00b7 "];
        heroMeta.hidden = heroMeta.text.length == 0;
        UIButton *heroPrimary = [UIButton
            buttonWithType:UIButtonTypeCustom];
        heroPrimary.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *primaryConfig =
            [UIButtonConfiguration plainButtonConfiguration];
        primaryConfig.background.backgroundColor =
            [UIColor whiteColor];
        primaryConfig.background.cornerRadius = 18;
        primaryConfig.baseForegroundColor =
            LCUpdaterAccentSolidColor();
        primaryConfig.image = [UIImage
            systemImageNamed:@"arrow.down"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:14
                    weight:UIImageSymbolWeightBold]];
        primaryConfig.imagePadding = 6;
        primaryConfig.contentInsets =
            NSDirectionalEdgeInsetsMake(0, 20, 0, 20);
        primaryConfig.title =
            LCUpdaterResolutionActionTitle(primaryResolution)
                ?: primaryTitle;
        primaryConfig.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *
            (NSDictionary<NSAttributedStringKey, id> *attrs) {
                NSMutableDictionary<NSAttributedStringKey, id> *m =
                    [attrs mutableCopy];
                m[NSFontAttributeName] =
                    [UIFont systemFontOfSize:14
                        weight:UIFontWeightBold];
                return m;
            };
        heroPrimary.configuration = primaryConfig;
        heroPrimary.accessibilityLabel =
            LCUpdaterInstallAccessibilityLabel(
                primaryResolution ?: _resolution, title.text,
                LCUpdaterResolutionVersionString(
                    primaryResolution ?: _resolution, nil),
                LCUpdaterDisplayIdentityForVersion(
                    target, _displayMap)) ?: primaryTitle;
        heroPrimary.accessibilityHint =
            LCUpdaterInstallAccessibilityHint();
        [heroPrimary addAction:[UIAction
            actionWithHandler:^(__unused UIAction *action) {
                primaryHandler();
            }] forControlEvents:UIControlEventTouchUpInside];
        UIButton *ghost = [UIButton
            buttonWithType:UIButtonTypeCustom];
        ghost.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *ghostConfig =
            [UIButtonConfiguration plainButtonConfiguration];
        ghostConfig.background.backgroundColor =
            [UIColor clearColor];
        ghostConfig.background.cornerRadius = 18;
        ghostConfig.background.strokeWidth = 1.5;
        ghostConfig.background.strokeColor =
            [[UIColor whiteColor] colorWithAlphaComponent:0.6];
        ghostConfig.baseForegroundColor = [UIColor whiteColor];
        ghostConfig.contentInsets =
            NSDirectionalEdgeInsetsMake(0, 16, 0, 16);
        ghostConfig.title = LCLocalized(@"Versions");
        ghostConfig.titleTextAttributesTransformer =
            ^NSDictionary<NSAttributedStringKey, id> *
            (NSDictionary<NSAttributedStringKey, id> *attrs) {
                NSMutableDictionary<NSAttributedStringKey, id> *m =
                    [attrs mutableCopy];
                m[NSFontAttributeName] =
                    [UIFont systemFontOfSize:14
                        weight:UIFontWeightSemibold];
                return m;
            };
        ghost.configuration = ghostConfig;
        __weak typeof(self) weakSelf = self;
        [ghost addAction:[UIAction
            actionWithHandler:^(__unused UIAction *action) {
                LCUpdaterVersionsViewController *controller =
                    weakSelf;
                if (!controller) {
                    return;
                }
                if ([controller versionsCollapsed]) {
                    [controller showAllVersionsTapped];
                }
                NSInteger section =
                    [controller versionsSectionIndex];
                if (section >= 0 &&
                    [controller.tableView numberOfSections]
                        > section &&
                    [controller.tableView
                        numberOfRowsInSection:section] > 0) {
                    [controller.tableView
                        scrollToRowAtIndexPath:
                            [NSIndexPath
                                indexPathForRow:0
                                      inSection:section]
                        atScrollPosition:
                            UITableViewScrollPositionTop
                        animated:YES];
                }
            }] forControlEvents:UIControlEventTouchUpInside];
        for (UIView *view in @[heroTitle, heroMeta,
                               heroPrimary, ghost]) {
            [hero addSubview:view];
        }
        [wrap addSubview:hero];
        [constraints addObjectsFromArray:@[
            [hero.leadingAnchor
                constraintEqualToAnchor:wrap.leadingAnchor
                               constant:16],
            [hero.trailingAnchor
                constraintEqualToAnchor:wrap.trailingAnchor
                               constant:-16],
            [hero.topAnchor
                constraintEqualToAnchor:text.bottomAnchor
                               constant:16],
            [heroTitle.leadingAnchor
                constraintEqualToAnchor:hero.leadingAnchor
                               constant:16],
            [heroTitle.trailingAnchor
                constraintEqualToAnchor:hero.trailingAnchor
                               constant:-16],
            [heroTitle.topAnchor
                constraintEqualToAnchor:hero.topAnchor
                               constant:16],
            [heroMeta.leadingAnchor
                constraintEqualToAnchor:heroTitle.leadingAnchor],
            [heroMeta.trailingAnchor
                constraintEqualToAnchor:heroTitle.trailingAnchor],
            [heroMeta.topAnchor
                constraintEqualToAnchor:heroTitle.bottomAnchor
                               constant:4],
            [heroPrimary.leadingAnchor
                constraintEqualToAnchor:hero.leadingAnchor
                               constant:16],
            [heroPrimary.topAnchor
                constraintEqualToAnchor:heroMeta.bottomAnchor
                               constant:16],
            [heroPrimary.heightAnchor
                constraintEqualToConstant:36],
            [heroPrimary.bottomAnchor
                constraintEqualToAnchor:hero.bottomAnchor
                               constant:-16],
            [ghost.leadingAnchor
                constraintEqualToAnchor:heroPrimary.trailingAnchor
                               constant:8],
            [ghost.centerYAnchor
                constraintEqualToAnchor:heroPrimary.centerYAnchor],
            [ghost.heightAnchor constraintEqualToConstant:36],
            [ghost.trailingAnchor
                constraintLessThanOrEqualToAnchor:
                    hero.trailingAnchor constant:-16],
        ]];
        bottomAnchorView = hero;
    }
    [constraints addObjectsFromArray:@[
        [bottomAnchorView.bottomAnchor
            constraintEqualToAnchor:wrap.bottomAnchor],
        [icon.bottomAnchor
            constraintLessThanOrEqualToAnchor:wrap.bottomAnchor],
        [text.bottomAnchor
            constraintLessThanOrEqualToAnchor:wrap.bottomAnchor],
    ]];
    [NSLayoutConstraint activateConstraints:constraints];
    return wrap;
}
- (BOOL)reloadAppHeader {
    [self syncDescriptionTranslation];
    __weak typeof(self) weakSelf = self;
    void (^manageHandler)(void) = _installed ? ^{
        [weakSelf openManage];
    } : nil;
    // Header primary action: Update (installed detail) or Install/
    // Update (Sources detail) without hunting the version rows.
    // Sources detail also pins a Latest line (version/date);
    // every detail header pins the labeled file-size line below.
    NSString *primaryTitle = nil;
    LCUpdaterTargetResolution *primaryResolution = nil;
    void (^primaryHandler)(void) = nil;
    NSString *latestLine = nil;
    LCSourceVersion *target = [self latestDownloadableVersion];
    LCSourceApp *headerLockedApp = [self lockedSourceApp];
    if (!target && headerLockedApp) {
        primaryTitle = LCLocalized(@"Unlock");
        __weak typeof(self) weakSelfUnlock = self;
        LCSourceApp *lockedApp = headerLockedApp;
        id targetOriginal = _resolution.targetCandidate.originalVersion;
        LCSourceVersion *preferred =
            [targetOriginal isKindOfClass:[LCSourceVersion class]]
                ? targetOriginal : nil;
        primaryHandler = ^{
            LCUpdaterVersionsViewController *controller = weakSelfUnlock;
            if (!controller) return;
            LCUpdaterPresentUnlock(controller, lockedApp,
                controller->_installed.version,
                controller->_bundleIdentifier,
                controller->_iconURL, controller->_installed.icon,
                preferred);
        };
    } else if (target && (_directSource ||
                   _resolution.state == LCUpdaterTargetStateUpdate ||
                   _resolution.state == LCUpdaterTargetStateInstall ||
                   _resolution.state == LCUpdaterTargetStateCurrent)) {
        // Up-to-date aggregate detail included: header pill
        // shows Reinstall (single-resolution state Current),
        // same handler as the version row.
        LCUpdaterTargetResolution *singleResolution =
            LCUpdaterResolutionForSingleVersion(target, _installed);
        primaryResolution = singleResolution;
        NSString *action = LCUpdaterResolutionActionTitle(singleResolution);
        if (!action.length) {
            // Single-version re-evaluation can rank below the
            // aggregate (e.g. no source URL on this version);
            // no action title means no header primary.
            primaryResolution = nil;
        } else {
            // Reinstall drops the version (header Installed/Latest
            // lines already name it); Update/Install keep naming
            // the version that would be installed.
            primaryTitle =
                singleResolution.state == LCUpdaterTargetStateCurrent
                    ? action
                    : LCLocalizedFormat(@"%@ %@", action, target.displayVersion);
            __weak typeof(self) weakSelf2 = self;
            LCSourceVersion *picked = target;
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForVersion(target, _displayMap);
            primaryHandler = ^{
                LCUpdaterVersionsViewController *controller = weakSelf2;
                if (!controller) return;
                LCUpdaterDownloadThenInstallWithSourceIdentity(
                    controller,
                    controller->_installed.displayName.length
                        ? controller->_installed.displayName : controller->_pageTitle,
                    controller->_installed.version,
                    picked.displayVersion, picked,
                    controller->_bundleIdentifier, action,
                    identity, controller->_iconURL,
                    controller->_installed.icon);
            };
        }
    }
    if (_directSource && _versions.count) {
        LCSourceVersion *latestVersion = _versions.firstObject;
        NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:
            LCLocalizedFormat(@"Latest %@", latestVersion.displayVersion)];
        NSString *date = LCFormatDate(latestVersion.releaseDate);
        if (date.length) [parts addObject:date];
        latestLine = [parts componentsJoinedByString:@" · "];
    }
    // Labeled file size on every detail header (Installed
    // aggregate and Sources direct alike): the target/latest
    // downloadable version's size, falling back to the latest
    // version when nothing is downloadable (e.g. locked).
    LCSourceVersion *sizeVersion = target ?: _versions.firstObject;
    NSString *fileSizeLine = LCUpdaterFileSizeLine(
        [self displaySizeForVersion:sizeVersion]);
    // Same-value skip: rebuilding the header view +
    // fitting layout on every flush (translation landings,
    // archived-size landing, trait/layout marks) re-laid
    // out the top of the page even when nothing it shows
    // changed. CONTENT signature only: the old one mixed
    // object pointers (installed/target/locked/first
    // version/displayMap), so every snapshot publish --
    // fresh objects, identical fields -- missed the skip
    // and rebuilt the header in full. Identity fields
    // below are this app's resolved display identity (the
    // only displayMap output the header/handlers read),
    // not the map itself. The metrics check
    // (LCTableHeaderNeedsRefresh) stays authoritative for
    // width/signature drift inside LCSizeTableHeader.
    LCUpdaterSourceDisplayIdentity *targetIdentity =
        LCUpdaterDisplayIdentityForVersion(target, _displayMap);
    LCUpdaterSourceDisplayIdentity *selectedIdentity =
        LCUpdaterDisplayIdentityForSourceApp(
            self.selectedSourceApp, _displayMap);
    LCSourceVersion *firstVersion = _versions.firstObject;
    NSString *headerSignature = [NSString stringWithFormat:
        @"w=%.1f|t=%@|inst=%@/%@/%@/%@/%d/%d"
        @"|res=%ld/%@/%@/%@/%@/%@/%@/%@/%@/%@/%@/%@/%@"
        @"|prim=%ld/%@/%@/%@/%@"
        @"|tgt=%@/%@/%@/%@|lock=%@/%@/%@/%d"
        @"|vers=%lu/%@/%@/%@/%lu|id=%@/%@/%@/%@/%@/%@"
        @"|match=%d/%d/%d/%@/%@"
        @"|sub=%@|bundle=%@|icon=%@|direct=%d|ptitle=%@|latest=%@"
        @"|size=%@|manage=%d|primary=%d|cat=%@|leg=%ld|en=%d",
        self.tableView.bounds.size.width,
        _pageTitle ?: @"",
        _installed.displayName ?: @"",
        _installed.version ?: @"", _installed.buildVersion ?: @"",
        _installed.bundleIdentifier ?: @"",
        _installed.isLocked,
        // Icon presence (installed icon, else the loader
        // cache the builder paints synchronously): a cache
        // landing after a placeholder header must not be
        // skipped over; the image identity itself is not
        // content the signature can compare.
        (_installed.icon ?:
            [[LCUpdaterIconLoader sharedLoader]
                cachedIconForURL:_iconURL]) != nil,
        (long)_resolution.state, _resolution.targetIdentity ?: @"",
        _resolution.targetSourceKey ?: @"",
        _resolution.metadataSourceKey ?: @"",
        _resolution.targetCandidate.version ?: @"",
        _resolution.targetCandidate.buildVersion ?: @"",
        _resolution.targetCandidate.downloadURL.absoluteString ?: @"",
        _resolution.targetSource.sourceName ?: @"",
        _resolution.targetSource.appName ?: @"",
        _resolution.metadataSource.sourceName ?: @"",
        _resolution.metadataName ?: @"",
        _resolution.metadataSubtitle ?: @"",
        _resolution.metadataDeveloperName ?: @"",
        (long)primaryResolution.state,
        primaryResolution.targetIdentity ?: @"",
        primaryResolution.targetCandidate.version ?: @"",
        primaryResolution.targetCandidate.buildVersion ?: @"",
        primaryResolution.targetCandidate.downloadURL
            .absoluteString ?: @"",
        target.version ?: @"", target.buildVersion ?: @"",
        target.displayVersion ?: @"",
        target.downloadURL.absoluteString ?: @"",
        headerLockedApp.name ?: @"",
        headerLockedApp.bundleIdentifier ?: @"",
        headerLockedApp.sourceURL.absoluteString ?: @"",
        headerLockedApp.locked,
        (unsigned long)_versions.count,
        firstVersion.version ?: @"",
        firstVersion.buildVersion ?: @"",
        firstVersion.displayVersion ?: @"",
        (unsigned long)[self versionsContentHash],
        targetIdentity.stableKey ?: @"",
        targetIdentity.wideDisplayName ?: @"",
        targetIdentity.accessibleLabel ?: @"",
        selectedIdentity.stableKey ?: @"",
        selectedIdentity.wideDisplayName ?: @"",
        selectedIdentity.accessibleLabel ?: @"",
        _match.hasUpdate, _match.ignored, _match.bound,
        _match.sourceApp.name ?: @"",
        _match.sourceApp.iconURL.absoluteString ?: @"",
        _descriptionTranslator.displaySubtitle ?: @"",
        _bundleIdentifier ?: @"",
        _iconURL.absoluteString ?: @"",
        _directSource, primaryTitle ?: @"", latestLine ?: @"",
        fileSizeLine ?: @"", manageHandler != nil,
        primaryHandler != nil,
        self.traitCollection.preferredContentSizeCategory ?: @"",
        (long)self.traitCollection.legibilityWeight,
        LCUpdaterUsesEnglish()];
    if ([headerSignature isEqualToString:_headerSignature] &&
        self.tableView.tableHeaderView &&
        self.tableView.tableHeaderView.frame.size.height >= 1.0 &&
        !LCTableHeaderNeedsRefresh(
            self.tableView, self.tableView.bounds.size.width)) {
        return NO;
    }
    // Primary action is the header pill (color-coded);
    // no sticky bottom CTA (Hui 2026-12-25: it distracts).
    (void)latestLine;
    LCSizeTableHeader(self.tableView,
                      [self detailHeaderViewWithManageHandler:manageHandler
                                                 primaryTitle:primaryTitle
                                            primaryResolution:primaryResolution
                                               primaryHandler:primaryHandler
                                                 fileSizeLine:fileSizeLine]);
    // LCSizeTableHeader no-ops at width < 1: only record
    // the signature once a header is actually installed,
    // or the skip above strands a missing/generic header.
    _headerSignature = self.tableView.tableHeaderView
        ? headerSignature : nil;
    return YES;
}
// 1.5.20 section layout: versions first, then the optional introduction,
// then copy actions (bundle ID / latest IPA link). Kinds are computed from
// what is actually available so empty sections never appear.
- (LCUpdaterTargetResolution *)rowResolutionForVersion:
    (LCSourceVersion *)version {
    if (!version) {
        return nil;
    }
    NSString *installedKey = [NSString stringWithFormat:@"%@\n%@",
        _installed.version ?: @"", _installed.buildVersion ?: @""];
    if (_rowResolutionCacheVersions != _versions ||
        ![_rowResolutionCacheInstalledKey
            isEqualToString:installedKey]) {
        _rowResolutionCache = [NSMutableDictionary dictionary];
        _rowResolutionCacheVersions = _versions;
        _rowResolutionCacheInstalledKey = installedKey;
    }
    NSValue *key = [NSValue valueWithNonretainedObject:version];
    LCUpdaterTargetResolution *cached = _rowResolutionCache[key];
    if (!cached) {
        cached = LCUpdaterResolutionForSingleVersion(version,
                                                     _installed);
        if (cached) {
            _rowResolutionCache[key] = cached;
        }
    }
    return cached;
}
- (LCSourceVersion *)latestDownloadableVersion {
    return _resolution.hasAllowedDownload
        ? LCUpdaterTargetVersionForResolution(_resolution) : nil;
}
- (BOOL)hasCopySection {
    // Prototype Info always shows: Copy IPA Link (or
    // bundle fallback) + Description row, the latter
    // even with no description (No description state).
    return YES;
}
- (BOOL)hasAppDescription {
    // Whitespace-only metadata must not produce a blank 简介 section.
    // Cached by string identity: sectionKindAtIndex: asks
    // this for every data-source query, and trimming a
    // long description each time ran through first layout.
    NSString *description = self.appDescription;
    if (_hasDescriptionCacheFor != description) {
        _hasDescriptionCacheFor = description;
        _hasDescriptionCached =
            [description stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
    }
    return _hasDescriptionCached;
}
/// Indexes into _versions shown while collapsed: the latest
/// kLCUpdaterCollapsedVersionCount rows, plus any current/target row
/// beyond them (pinned into the visible set, original order kept).
/// The pin scan resolves every version beyond the head (URL
/// policy + alias checks each); it runs off-main and lands
/// via a coalesced reload, so data-source queries only ever
/// return the cached result or the head rows — never scan
/// synchronously on the main thread (first paint, return
/// from cover, and snapshot apply all hit this).
- (NSArray<NSNumber *> *)collapsedVersionIndexes {
    if (_collapsedVersionIndexes) {
        return _collapsedVersionIndexes;
    }
    NSUInteger head = MIN(kLCUpdaterCollapsedVersionCount, _versions.count);
    NSMutableArray<NSNumber *> *headResult = [NSMutableArray array];
    for (NSUInteger i = 0; i < head; i++) {
        [headResult addObject:@(i)];
    }
    if (!_resolution || !_hasAppearedOnce ||
        _versions.count <= head) {
        // No resolution yet (set in viewDidLoad), first
        // paint during the push, or nothing beyond the
        // head to pin: head only, uncached (viewDidAppear
        // re-asks and schedules the scan).
        if (_resolution && _hasAppearedOnce) {
            _collapsedVersionIndexes = [headResult copy];
        }
        return headResult;
    }
    // Cache head rows now so every data-source query in
    // this reload agrees; the scan replaces the cache and
    // reloads when pins land.
    _collapsedVersionIndexes = [headResult copy];
    [self schedulePinScan];
    return _collapsedVersionIndexes;
}
/// Off-main pin scan for the current model identity.
/// Captured inputs only; landing validates token +
/// versions/resolution/installed identity, merges the
/// computed row resolutions into the main-thread cache,
/// and reloads only when a pin beyond the head changes
/// the visible set.
- (void)schedulePinScan {
    NSUInteger token = ++_pinScanToken;
    NSArray<LCSourceVersion *> *versions = _versions;
    LCUpdaterTargetResolution *resolution = _resolution;
    LCInstalledApp *installed = _installed;
    NSString *installedKey = [NSString stringWithFormat:@"%@\n%@",
        installed.version ?: @"", installed.buildVersion ?: @""];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        NSTimeInterval pinStart =
            [NSDate timeIntervalSinceReferenceDate];
        NSUInteger head = MIN(kLCUpdaterCollapsedVersionCount,
                              versions.count);
        NSMutableIndexSet *indexes = [NSMutableIndexSet
            indexSetWithIndexesInRange:NSMakeRange(0, head)];
        NSMutableDictionary<NSValue *,
            LCUpdaterTargetResolution *> *resolutions =
            [NSMutableDictionary dictionary];
        LCSourceVersion *target =
            LCUpdaterTargetVersionForResolution(resolution);
        for (NSUInteger i = head; i < versions.count; i++) {
            LCSourceVersion *version = versions[i];
            BOOL pinned = version == target;
            if (!pinned &&
                (installed || resolution.targetIdentity.length)) {
                LCUpdaterTargetResolution *rowResolution =
                    LCUpdaterResolutionForSingleVersion(version,
                                                        installed);
                if (rowResolution) {
                    resolutions[[NSValue
                        valueWithNonretainedObject:version]] =
                        rowResolution;
                }
                pinned = rowResolution.state ==
                        LCUpdaterTargetStateCurrent ||
                    (resolution.targetIdentity.length &&
                     [rowResolution.targetIdentity
                         isEqualToString:resolution.targetIdentity]);
            }
            if (pinned) {
                [indexes addIndex:i];
            }
        }
        NSMutableArray<NSNumber *> *result = [NSMutableArray array];
        [indexes enumerateIndexesUsingBlock:^(NSUInteger idx,
                                              BOOL *stop) {
            (void)stop;
            [result addObject:@(idx)];
        }];
        BOOL pinsBeyondHead = result.count > head;
        double pinMs = ([NSDate timeIntervalSinceReferenceDate] -
                        pinStart) * 1000.0;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterVersionsViewController *controller = weakSelf;
            if (!controller ||
                controller->_pinScanToken != token ||
                controller->_versions != versions ||
                controller->_resolution != resolution ||
                controller->_installed != installed) {
                return;
            }
            LCLogDebug(@"DetailTiming pin-check: %.1fms pins=%@",
                pinMs, pinsBeyondHead ? @"yes" : @"no");
            // Merge resolutions the scan already paid for,
            // when the row cache still keys to this model.
            if (controller->_rowResolutionCacheVersions == versions &&
                [controller->_rowResolutionCacheInstalledKey
                    isEqualToString:installedKey]) {
                [controller->_rowResolutionCache
                    addEntriesFromDictionary:resolutions];
            }
            controller->_collapsedVersionIndexes = [result copy];
            if (pinsBeyondHead && !controller->_showAllVersions) {
                // Publish synchronously in this main-queue
                // turn: live count moved 3->4 while UIKit
                // caches 3, and any reloadRows/layout in
                // the async window crashed with invalid
                // update (Hui 2026-12-31). Covered pages
                // keep the pending flag for return.
                if (controller.isViewLoaded &&
                    controller->_viewAppeared &&
                    controller.view.window) {
                    [UIView performWithoutAnimation:^{
                        [controller.tableView reloadData];
                        [controller.tableView layoutIfNeeded];
                    }];
                } else {
                    [controller scheduleCoalescedReloadData:YES
                                                     header:NO];
                }
            }
        });
    });
}
- (BOOL)versionsCollapsed {
    return !_showAllVersions &&
        _versions.count > [self collapsedVersionIndexes].count;
}
- (NSInteger)visibleVersionCount {
    return _showAllVersions ? (NSInteger)_versions.count
        : (NSInteger)[self collapsedVersionIndexes].count;
}
/// Display row -> index into _versions (identity when expanded).
- (NSInteger)versionIndexForDisplayRow:(NSInteger)row {
    if (row < 0) {
        return -1;
    }
    if (_showAllVersions || _versions.count <= kLCUpdaterCollapsedVersionCount) {
        return row < (NSInteger)_versions.count ? row : -1;
    }
    NSArray<NSNumber *> *indexes = [self collapsedVersionIndexes];
    if (row < 0 || row >= (NSInteger)indexes.count) {
        return -1;
    }
    NSInteger index = indexes[(NSUInteger)row].integerValue;
    return index >= 0 && index < (NSInteger)_versions.count
        ? index : -1;
}
- (void)showAllVersionsTapped {
    _showAllVersions = YES;
    // Row count changes here too; coalesced reloadData
    // avoids the cached-count mismatch and cannot stack
    // with a translation flush in the same turn.
    [self scheduleCoalescedReloadData:YES header:NO];
}
- (LCUpdaterVersionsSectionKind)sectionKindAtIndex:(NSInteger)section {
    // Prototype p10 order: Versions, Info (copy rows),
    // then the retained Sources picker and Description
    // body below.
    NSInteger index = section;
    if (index == 0) {
        return LCUpdaterVersionsSectionWhatsNew;
    }
    index--;
    if (index == 0) {
        return LCUpdaterVersionsSectionVersions;
    }
    index--;
    if ([self hasCopySection]) {
        if (index == 0) {
            return LCUpdaterVersionsSectionCopy;
        }
        index--;
    }
    if ([self hasSourcePicker]) {
        if (index == 0) {
            return LCUpdaterVersionsSectionSources;
        }
        index--;
    }
    return LCUpdaterVersionsSectionDescription;
}
- (BOOL)descriptionIsLong {
    NSString *text = _descriptionTranslator.displayDescription;
    // Card inset 20/side + cell text margin 16/side.
    CGFloat width = self.tableView.bounds.size.width - 72;
    NSString *category = UIApplication.sharedApplication
        .preferredContentSizeCategory ?: @"";
    if (_descriptionLongCacheText == text &&
        fabs(_descriptionLongCacheWidth - width) < 0.5 &&
        [_descriptionLongCacheCategory
            isEqualToString:category]) {
        return _descriptionLongCacheValue;
    }
    _descriptionLongCacheText = text;
    _descriptionLongCacheWidth = width;
    _descriptionLongCacheCategory = category;
    _descriptionLongCacheValue =
        LCDescriptionExceedsCollapsedLines(text, width);
    return _descriptionLongCacheValue;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    NSInteger count = 2;
    if ([self hasSourcePicker]) {
        count++;
    }
    if (_descriptionRevealed && [self hasAppDescription]) {
        count++;
    }
    if ([self hasCopySection]) {
        count++;
    }
    return count;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch ([self sectionKindAtIndex:section]) {
        case LCUpdaterVersionsSectionWhatsNew:
            return 1;
        case LCUpdaterVersionsSectionSources:
            return (NSInteger)_sourceApps.count;
        case LCUpdaterVersionsSectionDescription:
            return 1 + ([self descriptionIsLong] ? 1 : 0)
                + (_descriptionTranslator.showsToggle ? 1 : 0);
        case LCUpdaterVersionsSectionCopy: {
            // Copy IPA (bundle ID fallback only when no
            // IPA) + Description row; bundle copy stays
            // in the version-row long-press menu.
            NSInteger rows = 1; // Description, always
            if ([self latestDownloadableVersion] ||
                _bundleIdentifier.length > 0) {
                rows++;
            }
            return rows;
        }
        case LCUpdaterVersionsSectionVersions:
        default:
            return _versions.count > 0 ? [self visibleVersionCount] : 1;
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch ([self sectionKindAtIndex:section]) {
        case LCUpdaterVersionsSectionWhatsNew:
            return LCLocalized(@"What's New");
        case LCUpdaterVersionsSectionSources:
            return LCLocalized(@"Sources");
        case LCUpdaterVersionsSectionDescription:
            return @"";
        case LCUpdaterVersionsSectionCopy:
            return LCLocalized(@"Info");
        case LCUpdaterVersionsSectionVersions:
        default:
            return LCLocalized(@"Versions");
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
    if ([self sectionKindAtIndex:section] ==
            LCUpdaterVersionsSectionWhatsNew) {
        LCSourceVersion *latest = _versions.firstObject;
        NSMutableArray<NSString *> *parts =
            [NSMutableArray array];
        if (latest.displayVersion.length) {
            [parts addObject:latest.displayVersion];
        }
        NSString *date = LCFormatDate(latest.releaseDate);
        if (date.length) {
            [parts addObject:date];
        }
        return LCUpdaterSectionHeaderViewWithTrailing(
            LCLocalized(@"What's New"),
            [parts componentsJoinedByString:@" \u00b7 "]);
    }
    if ([self sectionKindAtIndex:section] ==
            LCUpdaterVersionsSectionVersions) {
        // Prototype .sec trailing: "Latest 3" while
        // collapsed, total count once expanded.
        UIView *header = LCUpdaterSectionHeaderViewWithTrailing(
            LCLocalized(@"Versions"),
            [self versionsCollapsed]
                ? LCLocalized(@"Latest 3")
                : [NSString stringWithFormat:@"%lu",
                      (unsigned long)_versions.count]);
        if ([self versionsCollapsed]) {
            // Latest 3 is the expand entry (prototype has
            // no blue Show All footer); invisible 44pt
            // hit button over the trailing label.
            UIButton *expand = [UIButton
                buttonWithType:UIButtonTypeCustom];
            expand.translatesAutoresizingMaskIntoConstraints = NO;
            expand.accessibilityLabel = LCLocalizedFormat(
                @"Show All %lu Versions",
                (unsigned long)_versions.count);
            [expand addTarget:self
                       action:@selector(showAllVersionsTapped)
             forControlEvents:UIControlEventTouchUpInside];
            [header addSubview:expand];
            [NSLayoutConstraint activateConstraints:@[
                [expand.trailingAnchor
                    constraintEqualToAnchor:header.trailingAnchor],
                [expand.topAnchor
                    constraintEqualToAnchor:header.topAnchor],
                [expand.bottomAnchor
                    constraintEqualToAnchor:header.bottomAnchor],
                [expand.widthAnchor constraintEqualToConstant:96],
            ]];
        }
        return header;
    }
    return LCUpdaterSectionHeaderView(
        [self tableView:tableView
            titleForHeaderInSection:section]);
}
// Pair for viewForFooter below: without a height the
// grouped default footer spacing stacks under the
// next header's 16 top inset (Discover blank ~48
// mechanism, Hui 2026-12-31).
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return CGFLOAT_MIN; // prototype: no Show All footer
}
- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    if (YES) {
        return nil;
    }
    UIView *footer = [[UIView alloc] initWithFrame:
        CGRectMake(0, 0, tableView.bounds.size.width,
                   MAX(LCScaledValue(52), 44))];
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    // Content-sized and centered, not full-width: the
    // frame used to span the whole footer (hit area
    // included) around centered text. 44pt minimum hit
    // height inside the 52pt footer; width hugs the
    // title plus padding, capped to the footer margins.
    UIButtonConfiguration *config =
        [UIButtonConfiguration plainButtonConfiguration];
    config.title = LCLocalizedFormat(@"Show All %lu Versions",
                                     (unsigned long)_versions.count);
    config.contentInsets =
        NSDirectionalEdgeInsetsMake(8, 16, 8, 16);
    config.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *
        (NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated =
                [attributes mutableCopy];
            updated[NSFontAttributeName] =
                LCScaledFont(15, UIFontWeightSemibold);
            return updated;
        };
    button.configuration = config;
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.titleLabel.lineBreakMode =
        NSLineBreakByTruncatingTail;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button addTarget:self action:@selector(showAllVersionsTapped)
     forControlEvents:UIControlEventTouchUpInside];
    [footer addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [button.centerXAnchor
            constraintEqualToAnchor:footer.centerXAnchor],
        [button.centerYAnchor
            constraintEqualToAnchor:footer.centerYAnchor],
        [button.heightAnchor
            constraintGreaterThanOrEqualToConstant:44],
        [button.leadingAnchor
            constraintGreaterThanOrEqualToAnchor:
                footer.leadingAnchor constant:16],
        [button.trailingAnchor
            constraintLessThanOrEqualToAnchor:
                footer.trailingAnchor constant:-16],
    ]];
    return footer;
}
/// Stamp hash for the measured-height cache: everything
/// that can change a row's height without changing its
/// index path. Allocation-free (versions hash is
/// pointer-cached); a stamp move drops the cache.
- (uint64_t)rowHeightStampHash {
    uint64_t hash = 1469598103934665603ULL;
    hash ^= (uint64_t)[self versionsContentHash];
    hash *= 1099511628211ULL;
    hash ^= (uint64_t)self.tableView.bounds.size.width;
    hash *= 1099511628211ULL;
    hash ^= (uint64_t)[self.traitCollection
        .preferredContentSizeCategory hash];
    hash *= 1099511628211ULL;
    hash ^= (uint64_t)self.traitCollection.legibilityWeight;
    hash *= 1099511628211ULL;
    for (NSNumber *row in _expandedRows) {
        hash ^= (uint64_t)(row.unsignedIntegerValue + 1) *
            0x9e3779b97f4a7c15ULL;
        hash *= 1099511628211ULL;
    }
    // Per-row translated length (total alone misses a
    // same-length swap between rows) + which rows hide
    // their translation: both change notes height.
    for (NSNumber *key in _translatedNotes) {
        hash ^= (uint64_t)(key.unsignedIntegerValue + 1) *
            0x9e3779b97f4a7c15ULL;
        hash *= 1099511628211ULL;
        hash ^= (uint64_t)_translatedNotes[key].length;
        hash *= 1099511628211ULL;
    }
    for (NSNumber *row in _translationHidden) {
        hash ^= (uint64_t)(row.unsignedIntegerValue + 1) *
            0xc2b2ae3d27d4eb4fULL;
        hash *= 1099511628211ULL;
    }
    // Archived-size fallback: size text appearing/changing
    // in the meta line can wrap it to another height.
    hash ^= (uint64_t)[_archivedSignature hash];
    hash *= 1099511628211ULL;
    hash ^= (uint64_t)(uintptr_t)_archivedSizeIndex;
    hash *= 1099511628211ULL;
    hash ^= _archivedIPAsLoaded ? 1 : 0;
    hash *= 1099511628211ULL;
    hash ^= _showAllVersions ? 1 : 0;
    hash *= 1099511628211ULL;
    hash ^= (uint64_t)_sourceApps.count;
    hash *= 1099511628211ULL;
    hash ^= (uint64_t)_descriptionTranslator
        .displayDescription.length;
    hash *= 1099511628211ULL;
    hash ^= (uint64_t)[_descriptionTranslator
        .displayDescription hash];
    hash *= 1099511628211ULL;
    hash ^= _descriptionTranslator.showsToggle ? 1 : 0;
    hash *= 1099511628211ULL;
    hash ^= _descriptionExpanded ? 1 : 0;
    hash *= 1099511628211ULL;
    hash ^= _whatsNewExpanded ? 1 : 0;
    hash *= 1099511628211ULL;
    for (NSNumber *row in _fullNotesRows) {
        hash ^= (uint64_t)(row.unsignedIntegerValue + 1) *
            0x9e3779b97f4a7c15ULL;
        hash *= 1099511628211ULL;
    }
    hash *= 1099511628211ULL;
    hash ^= LCUpdaterUsesEnglish() ? 1 : 0;
    hash *= 1099511628211ULL;
    return hash;
}
- (NSNumber *)cachedHeightForIndexPath:(NSIndexPath *)indexPath {
    uint64_t stamp = [self rowHeightStampHash];
    if (stamp != _rowHeightStampHash) {
        _rowHeightStampHash = stamp;
        _rowHeightCache = [NSMutableDictionary dictionary];
        return nil;
    }
    return _rowHeightCache[indexPath];
}
/// Exact height from cache when measured before under the
/// same stamp; AutomaticDimension otherwise (and
/// willDisplay records it). Self-sizing every row on
/// every reload was the scroll/reload measurement churn.
/// Expanded version rows bypass the height cache
/// entirely: willDisplay during the animated reloadRows
/// records the pre-animation (collapsed) bounds under
/// the post-toggle stamp, and every later height query
/// then returns that collapsed height — toggle and
/// reload execute, the row never grows (ExpandDiag
/// 2026-12-28). Expanded rows are few; self-size them.
- (BOOL)isExpandedVersionIndexPath:(NSIndexPath *)indexPath {
    if ([self sectionKindAtIndex:indexPath.section] !=
            LCUpdaterVersionsSectionVersions ||
        _versions.count == 0) {
        return NO;
    }
    NSInteger versionIndex =
        [self versionIndexForDisplayRow:indexPath.row];
    return versionIndex >= 0 &&
        [_expandedRows containsObject:@(versionIndex)];
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if ([self isExpandedVersionIndexPath:indexPath] ||
        ([self sectionKindAtIndex:indexPath.section] ==
             LCUpdaterVersionsSectionWhatsNew &&
         _whatsNewExpanded)) {
        return UITableViewAutomaticDimension;
    }
    NSNumber *cached = [self cachedHeightForIndexPath:indexPath];
    return cached ? cached.doubleValue
                  : UITableViewAutomaticDimension;
}
- (void)tableView:(UITableView *)tableView
    willDisplayCell:(UITableViewCell *)cell
    forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    CGFloat height = cell.bounds.size.height;
    if (height < 1.0) {
        return;
    }
    if ([self sectionKindAtIndex:indexPath.section] ==
            LCUpdaterVersionsSectionVersions) {
        LCLogDebug(@"ExpandDiag willDisplay section=%ld "
                     @"row=%ld height=%.1f expanded=%d anim=%d",
                     (long)indexPath.section, (long)indexPath.row,
                     height,
                     [self isExpandedVersionIndexPath:indexPath],
                     _rowAnimationInFlight);
    }
    // Never record a height mid row-animation (bounds are
    // the pre-animation height) or for an expanded row
    // (bypasses the cache; a recorded collapsed height
    // would poison the collapse direction too).
    if (_rowAnimationInFlight ||
        [self isExpandedVersionIndexPath:indexPath] ||
        ([self sectionKindAtIndex:indexPath.section] ==
             LCUpdaterVersionsSectionWhatsNew &&
         _whatsNewExpanded)) {
        return;
    }
    uint64_t stamp = [self rowHeightStampHash];
    if (stamp != _rowHeightStampHash) {
        _rowHeightStampHash = stamp;
        _rowHeightCache = [NSMutableDictionary dictionary];
    }
    if (_rowHeightCache.count > 1024) {
        [_rowHeightCache removeAllObjects];
    }
    _rowHeightCache[indexPath] = @(height);
}
/// Per-section estimates instead of the flat 128: picker
/// and copy rows are subtitle cells (~60), version rows
/// carry meta + 3-line notes (~170), the description body
/// is tall (~300) with a 44 toggle row. Closer estimates
/// mean less contentSize/offset correction as automatic
/// heights land during the push transition. Scaled with
/// Dynamic Type like the fonts they estimate.
- (CGFloat)tableView:(UITableView *)tableView
    estimatedHeightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    if ([self isExpandedVersionIndexPath:indexPath]) {
        return LCScaledValue(320);
    }
    NSNumber *cached = [self cachedHeightForIndexPath:indexPath];
    if (cached) {
        return cached.doubleValue;
    }
    switch ([self sectionKindAtIndex:indexPath.section]) {
        case LCUpdaterVersionsSectionWhatsNew:
            return LCScaledValue(_whatsNewExpanded ? 320 : 80);
        case LCUpdaterVersionsSectionSources:
        case LCUpdaterVersionsSectionCopy:
            return LCScaledValue(60);
        case LCUpdaterVersionsSectionDescription:
            return LCScaledValue(indexPath.row > 0 ? 44 : 300);
        case LCUpdaterVersionsSectionVersions:
        default:
            return LCScaledValue(60);
    }
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (_cellConfigAggregateLogged) {
        return [self detailCellForRowAtIndexPath:indexPath
                                       tableView:tableView];
    }
    NSTimeInterval cellStart =
        [NSDate timeIntervalSinceReferenceDate];
    UITableViewCell *cell =
        [self detailCellForRowAtIndexPath:indexPath
                                tableView:tableView];
    double cellMs = ([NSDate timeIntervalSinceReferenceDate] -
                     cellStart) * 1000.0;
    _cellConfigCount++;
    _cellConfigTotalMs += cellMs;
    if (cellMs > _cellConfigMaxMs) {
        _cellConfigMaxMs = cellMs;
    }
    return cell;
}
/// Translation config snapshot for a burst of cell
/// configurations: enabled/target/has-key are re-read at
/// most every 100ms (one reloadData configures many rows
/// in a few ms) instead of per cell. Config edits land
/// via syncTranslationConfigIfChanged + reload, well
/// outside the window.
- (void)refreshTranslationSnapshotIfStale {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (_translationSnapshotAt > 0 &&
        now - _translationSnapshotAt < 0.1) {
        return;
    }
    _translationSnapshotAt = now;
    _translationSnapshotEnabled = LCUpdaterTranslationEnabled();
    _translationSnapshotTarget = LCUpdaterTranslationTargetLanguage();
    _translationSnapshotHasKey =
        LCUpdaterTranslationAPIKeyRead().length > 0;
}
/// Render-cache entry for one source text object
/// (identity-keyed, entry retains the text). Holds the
/// markdown render for one expanded/kind/category and
/// the needs-translation verdict for one target, so
/// reload/scroll reconfiguration of the same row does
/// not re-hash/re-parse notes or re-scan 4k characters.
- (NSMutableDictionary *)notesRenderEntryForText:(NSString *)text {
    if (!text.length) {
        return nil;
    }
    if (!_notesRenderCache) {
        _notesRenderCache = [NSMutableDictionary dictionary];
        _notesRenderCacheOrder = [NSMutableArray array];
    }
    NSValue *key = [NSValue valueWithNonretainedObject:text];
    NSMutableDictionary *entry = (NSMutableDictionary *)_notesRenderCache[key];
    if (entry[@"text"] != text) {
        if (!entry) {
            [_notesRenderCacheOrder addObject:key];
        }
        entry = [NSMutableDictionary dictionary];
        entry[@"text"] = text;
        _notesRenderCache[key] = entry;
        // FIFO eviction past 96 entries, down to 64: the
        // whole-cache clear at 49 made scroll-back
        // re-render every row. Preview renders are bounded
        // (~420 chars); expanded full-text entries are the
        // retention cost, hence the cap stays modest.
        if (_notesRenderCache.count > 96) {
            while (_notesRenderCache.count > 64 &&
                   _notesRenderCacheOrder.count) {
                NSValue *oldest =
                    _notesRenderCacheOrder.firstObject;
                [_notesRenderCacheOrder removeObjectAtIndex:0];
                if (![oldest isEqual:key]) {
                    [_notesRenderCache
                        removeObjectForKey:oldest];
                }
            }
        }
    }
    return entry;
}
/// Warm notes render + meta model for version rows about
/// to appear: expanded-history scrolling rendered each
/// row's markdown synchronously in its display frame.
/// Same budget discipline as Browse/Installed prefetch
/// (32 rows / 4ms); never triggers translation.
- (void)tableView:(UITableView *)tableView
    prefetchRowsAtIndexPaths:
        (NSArray<NSIndexPath *> *)indexPaths {
    (void)tableView;
    NSTimeInterval deadline =
        [NSDate timeIntervalSinceReferenceDate] + 0.004;
    NSUInteger checked = 0;
    for (NSIndexPath *indexPath in indexPaths) {
        if (checked >= 32) {
            break;
        }
        if (checked > 0 &&
            [NSDate timeIntervalSinceReferenceDate] >= deadline) {
            break;
        }
        checked++;
        if ([self sectionKindAtIndex:indexPath.section] !=
                LCUpdaterVersionsSectionVersions ||
            _versions.count == 0) {
            continue;
        }
        NSInteger versionIndex =
            [self versionIndexForDisplayRow:indexPath.row];
        if (versionIndex < 0 ||
            versionIndex >= (NSInteger)_versions.count) {
            continue;
        }
        LCSourceVersion *version =
            _versions[(NSUInteger)versionIndex];
        LCUpdaterTargetResolution *rowResolution =
            [self rowResolutionForVersion:version];
        BOOL targetNotFirst = _resolution.hasAllowedDownload &&
            _resolution.targetIdentity.length &&
            [rowResolution.targetIdentity
                isEqualToString:_resolution.targetIdentity] &&
            versionIndex != 0;
        [self metaModelForVersion:version
                       resolution:rowResolution
                   targetNotFirst:targetNotFirst];
        NSString *translated =
            [self translatedNotesForKey:@(versionIndex)];
        BOOL showingTranslation = _translationSnapshotEnabled &&
            translated.length &&
            ![_translationHidden containsObject:@(versionIndex)];
        [self attributedNotesForText:
                  showingTranslation ? translated
                                     : version.localizedDescription
                            expanded:[_fullNotesRows
                                         containsObject:
                                             @(versionIndex)]
                           truncated:NULL];
    }
}
- (NSAttributedString *)attributedNotesForText:(NSString *)text
                                      expanded:(BOOL)expanded
                                     truncated:(BOOL *)outTruncated {
    NSMutableDictionary *entry = [self notesRenderEntryForText:text];
    NSString *category = UIApplication.sharedApplication
        .preferredContentSizeCategory ?: @"";
    if (entry && [entry[@"renderKind"] integerValue] == 0 &&
        [entry[@"renderExpanded"] boolValue] == expanded &&
        [entry[@"renderCategory"] isEqualToString:category] &&
        entry[@"renderAttributed"]) {
        if (outTruncated) {
            *outTruncated = [entry[@"renderTruncated"] boolValue];
        }
        return entry[@"renderAttributed"];
    }
    BOOL previewTruncated = NO;
    NSString *renderedText = expanded ? text
        : LCUpdaterBoundedTextPrefix(text, 420, 340, @"…",
                                     &previewTruncated);
    NSAttributedString *notes = LCNotesAttributedString(renderedText);
    if (entry && notes) {
        entry[@"renderKind"] = @0;
        entry[@"renderExpanded"] = @(expanded);
        entry[@"renderCategory"] = category;
        entry[@"renderAttributed"] = notes;
        entry[@"renderTruncated"] = @(previewTruncated);
    }
    if (outTruncated) {
        *outTruncated = previewTruncated;
    }
    return notes;
}
- (NSAttributedString *)attributedDescriptionForText:(NSString *)text {
    NSMutableDictionary *entry = [self notesRenderEntryForText:text];
    NSString *category = UIApplication.sharedApplication
        .preferredContentSizeCategory ?: @"";
    if (entry && [entry[@"renderKind"] integerValue] == 1 &&
        [entry[@"renderCategory"] isEqualToString:category] &&
        entry[@"renderAttributed"]) {
        return entry[@"renderAttributed"];
    }
    NSAttributedString *notes = LCDescriptionAttributedString(text);
    if (entry && notes) {
        entry[@"renderKind"] = @1;
        entry[@"renderCategory"] = category;
        entry[@"renderAttributed"] = notes;
    }
    return notes;
}
- (BOOL)needsTranslationForText:(NSString *)text
                         target:(NSString *)target {
    NSMutableDictionary *entry = [self notesRenderEntryForText:text];
    if (entry && entry[@"needsValue"] &&
        [entry[@"needsTarget"] isEqualToString:target ?: @""]) {
        return [entry[@"needsValue"] boolValue];
    }
    BOOL needs = LCUpdaterTextNeedsTranslation(text, target);
    if (entry) {
        entry[@"needsTarget"] = target ?: @"";
        entry[@"needsValue"] = @(needs);
    }
    return needs;
}
/// Meta line + display identity for one version row,
/// cached by version identity and validated against every
/// field they render (date/size/asset/resolution state/
/// target flag/language/display-map identity). Cell
/// configuration re-formatted the date/size and re-derived
/// the canonical source identity on every dequeue.
- (NSString *)variantSegmentForVersion:(LCSourceVersion *)version {
    // Duplicate-version rows: show only the part of the
    // asset name that differs (common prefix stripped),
    // so the variant suffix is never truncated away.
    NSString *asset = version.assetName ?: @"";
    NSString *prefix = asset;
    for (LCSourceVersion *candidate in _versions) {
        if ([candidate.version isEqualToString:
                version.version] &&
            candidate.assetName.length) {
            prefix = [prefix commonPrefixWithString:
                candidate.assetName options:0];
        }
    }
    NSString *rest = [asset substringFromIndex:
        MIN(prefix.length, asset.length)];
    rest = [rest stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:
            @"-_. "]];
    if ([rest hasSuffix:@".ipa"]) {
        rest = [rest substringToIndex:rest.length - 4];
    }
    rest = [rest stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:
            @"-_. "]];
    return rest.length ? rest : @"IPA";
}
- (BOOL)versionHasDuplicate:(LCSourceVersion *)version {
    NSUInteger count = 0;
    for (LCSourceVersion *candidate in _versions) {
        if ([candidate.version isEqualToString:
                version.version] && ++count > 1) {
            return YES;
        }
    }
    return NO;
}
- (NSDictionary *)metaModelForVersion:(LCSourceVersion *)version
                           resolution:
    (LCUpdaterTargetResolution *)rowResolution
                       targetNotFirst:(BOOL)targetNotFirst {
    NSNumber *displaySize = [self displaySizeForVersion:version];
    if (!_metaCache) {
        _metaCache = [NSMutableDictionary dictionary];
    }
    NSValue *key = [NSValue valueWithNonretainedObject:version];
    NSDictionary *cached = _metaCache[key];
    if (cached &&
        [cached[@"map"] isEqual:
            [NSValue valueWithNonretainedObject:_displayMap]] &&
        [cached[@"state"] integerValue] ==
            (NSInteger)rowResolution.state &&
        [cached[@"target"] boolValue] == targetNotFirst &&
        [cached[@"english"] boolValue] == LCUpdaterUsesEnglish() &&
        [cached[@"date"] doubleValue] ==
            [version.releaseDate
                timeIntervalSinceReferenceDate] &&
        ((cached[@"size"] == [NSNull null] && !displaySize) ||
         [cached[@"size"] isEqual:displaySize]) &&
        [cached[@"asset"] isEqualToString:
            version.assetName ?: @""] &&
        [cached[@"dup"] boolValue] ==
            [self versionHasDuplicate:version] &&
        [cached[@"source"] isEqualToString:
            version.sourceURL.absoluteString ?: @""]) {
        return cached;
    }
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    NSString *date = LCFormatDate(version.releaseDate);
    if (date.length) {
        [meta addObject:date];
    }
    NSString *size = LCFormatSize(displaySize);
    if (size.length) {
        [meta addObject:size];
    }
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForVersion(version, _displayMap);
    // Prototype vr is date - size only; source identity
    // stays in the row accessibility label. Same-version
    // multi-asset rows add the asset name so variants are
    // distinguishable (middle-truncated in the cell).
    NSUInteger sameVersionCount = 0;
    for (LCSourceVersion *candidate in _versions) {
        if ([candidate.version isEqualToString:
                version.version]) {
            sameVersionCount++;
        }
    }
    if (sameVersionCount > 1 && version.assetName.length) {
        [meta addObject:
            [self variantSegmentForVersion:version]];
    }
    if (rowResolution.state ==
            LCUpdaterTargetStateDownloadUnavailable) {
        [meta addObject:LCLocalized(@"Download unavailable")];
    } else if (rowResolution.state ==
            LCUpdaterTargetStateNoInstallableVersion &&
        !version.downloadURL) {
        [meta addObject:LCLocalized(@"No download link")];
    }
    if (targetNotFirst) {
        [meta addObject:LCLocalized(@"Target Version")];
    }
    NSDictionary *model = @{
        @"map": [NSValue valueWithNonretainedObject:_displayMap],
        @"state": @((NSInteger)rowResolution.state),
        @"target": @(targetNotFirst),
        @"english": @(LCUpdaterUsesEnglish()),
        @"date": @([version.releaseDate
            timeIntervalSinceReferenceDate]),
        @"size": displaySize ?: [NSNull null],
        @"asset": version.assetName ?: @"",
        @"dup": @([self versionHasDuplicate:version]),
        @"source": version.sourceURL.absoluteString ?: @"",
        @"meta": [meta componentsJoinedByString:@" \u00b7 "],
        @"identity": identity ?: [NSNull null],
    };
    if (_metaCache.count > 512) {
        [_metaCache removeAllObjects];
    }
    _metaCache[key] = model;
    return model;
}

/// Shared notes presentation for the What's New cell
/// (latest version) and an expanded version row: same
/// translation state, same 3-line preview / full render.
- (NSDictionary *)notesPresentationForVersionIndex:
        (NSInteger)versionIndex
    version:(LCSourceVersion *)version
       full:(BOOL)full
      width:(CGFloat)width {
    [self refreshTranslationSnapshotIfStale];
    NSString *translated =
        [self translatedNotesForKey:@(versionIndex)];
    BOOL showingTranslation = _translationSnapshotEnabled &&
        translated.length &&
        ![_translationHidden containsObject:@(versionIndex)];
    NSString *notesText = showingTranslation ? translated
        : version.localizedDescription;
    BOOL previewTruncated = NO;
    NSAttributedString *notes =
        [self attributedNotesForText:notesText
                            expanded:full
                           truncated:&previewTruncated];
    BOOL needsTranslation = [self needsTranslationForText:
        version.localizedDescription
        target:_translationSnapshotTarget];
    NSString *translateTitle = nil;
    if (_translationSnapshotEnabled &&
        version.localizedDescription.length &&
        (needsTranslation || showingTranslation ||
         [_translatingRows containsObject:@(versionIndex)])) {
        translateTitle =
            [_translatingRows containsObject:@(versionIndex)]
            ? LCLocalized(@"Translating…")
            : (showingTranslation
                   ? LCLocalized(@"Show Original")
                   : LCLocalized(@"Translate"));
    }
    return @{
        @"text": notesText ?: @"",
        @"attributed": notes ?: [[NSAttributedString alloc] init],
        @"hasMore": @(previewTruncated ||
                      LCNotesExceedsLines(notesText,
                                          width, 3)),
        @"showingTranslation": @(showingTranslation),
        @"needsTranslation": @(needsTranslation),
        @"translated": translated ?: @"",
        @"translateTitle": translateTitle ?: [NSNull null],
    };
}
/// Auto-translate once per row per page visit (old
/// behaviour, restored with the notes): key configured +
/// language differs, no manual tap needed; failure keeps
/// the manual Translate button, retry stamp gates loops.
- (void)maybeAutoTranslateVersionIndex:(NSInteger)versionIndex
                               version:(LCSourceVersion *)version
                          presentation:(NSDictionary *)presentation {
    if (![presentation[@"needsTranslation"] boolValue] ||
        [presentation[@"showingTranslation"] boolValue] ||
        [presentation[@"translated"] length] ||
        [_translatingRows containsObject:@(versionIndex)] ||
        [_autoTranslateAttempted containsObject:@(versionIndex)] ||
        !_translationSnapshotHasKey || !_viewAppeared) {
        return;
    }
    NSDate *autoRetryAfter =
        _autoTranslateRetryAfter[@(versionIndex)];
    BOOL autoRetryReady = !autoRetryAfter ||
        [[NSDate date] compare:autoRetryAfter] !=
            NSOrderedAscending;
    if (!autoRetryReady) {
        return;
    }
    if (autoRetryAfter) {
        [_autoTranslateRetryAfter
            removeObjectForKey:@(versionIndex)];
    }
    [_autoTranslateAttempted addObject:@(versionIndex)];
    NSUInteger generation = _translationGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller ||
            controller->_translationGeneration != generation) {
            return;
        }
        if (!controller->_viewAppeared) {
            [controller->_autoTranslateAttempted
                removeObject:@(versionIndex)];
            return;
        }
        [controller translateNotesForRow:versionIndex
                                 version:version
                                  manual:NO];
    });
}
/// Reload the What's New row (section 0) with the same
/// counts/gate discipline as reloadVersionRow:.
- (void)reloadWhatsNewRowAnimated:(BOOL)animated {
    if (!self.isViewLoaded ||
        ![self tableCountsMatchCachedCounts] ||
        ![self coalescedReloadCanRunAllowingTracking:animated]) {
        [self scheduleCoalescedReloadData:YES header:NO];
        return;
    }
    NSIndexPath *path =
        [NSIndexPath indexPathForRow:0 inSection:0];
    [UIView performWithoutAnimation:^{
        [self.tableView reloadRowsAtIndexPaths:@[path]
                              withRowAnimation:
                                  UITableViewRowAnimationNone];
        [self.tableView layoutIfNeeded];
    }];
    if (animated) {
        UITableViewCell *cell =
            [self.tableView cellForRowAtIndexPath:path];
        cell.contentView.clipsToBounds = YES;
        if ([cell isKindOfClass:
                [LCUpdaterWhatsNewCell class]]) {
            LCUpdaterWhatsNewCell *whatsCell =
                (LCUpdaterWhatsNewCell *)cell;
            UIView *fade = whatsCell.notesBox.hidden
                ? (UIView *)whatsCell.notesLabel
                : (UIView *)whatsCell.notesBox;
            if (!fade.hidden) {
                fade.alpha = 0;
                [UIView animateWithDuration:0.15
                                      delay:0
                                    options:
                    UIViewAnimationOptionCurveEaseOut |
                    UIViewAnimationOptionBeginFromCurrentState
                                 animations:^{
                    fade.alpha = 1;
                } completion:nil];
            }
        }
    }
}
- (UITableViewCell *)detailCellForRowAtIndexPath:(NSIndexPath *)indexPath
                                       tableView:(UITableView *)tableView {
    LCUpdaterVersionsSectionKind kind = [self sectionKindAtIndex:indexPath.section];
    if (kind == LCUpdaterVersionsSectionWhatsNew) {
        LCUpdaterWhatsNewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:@"whatsnew"
                                 forIndexPath:indexPath];
        cell.backgroundColor = LCUpdaterPaperColor();
        LCSourceVersion *latest = _versions.firstObject;
        NSString *rawNotes = latest.localizedDescription;
        BOOL hasNotes = [rawNotes
            stringByTrimmingCharactersInSet:
                [NSCharacterSet
                    whitespaceAndNewlineCharacterSet]].length > 0;
        if (!hasNotes) {
            // Empty state stays visible (never hide).
            cell.notesLabel.attributedText = nil;
            cell.notesLabel.text =
                LCLocalized(@"No release notes");
            cell.notesLabel.numberOfLines = 1;
            cell.notesLabel.hidden = NO;
            cell.notesBox.hidden = YES;
            [cell.notesBox clear];
            cell.expandButton.hidden = YES;
            cell.translateButton.hidden = YES;
            cell.actionsStack.hidden = YES;
            cell.expandHandler = nil;
            cell.translateHandler = nil;
            return cell;
        }
        NSDictionary *presentation =
            [self notesPresentationForVersionIndex:0
                                           version:latest
                                              full:NO
                                             width:self.tableView
                                                 .bounds.size.width
                                                 - 32];
        LCSetLabelAttributedIfChanged(cell.notesLabel,
                                      presentation[@"attributed"]);
        cell.notesLabel.numberOfLines = 3;
        cell.notesLabel.hidden = NO;
        cell.notesBox.hidden = YES;
        [cell.notesBox clear];
        BOOL hasMore = [presentation[@"hasMore"] boolValue];
        cell.expandButton.hidden = !hasMore;
        if (hasMore) {
            UIButtonConfiguration *config =
                cell.expandButton.configuration;
            config.title = LCLocalized(@"More");
            cell.expandButton.configuration = config;
            cell.expandButton.accessibilityLabel = config.title;
        }
        id translateTitle = presentation[@"translateTitle"];
        cell.translateButton.hidden =
            translateTitle == [NSNull null];
        if (translateTitle != [NSNull null]) {
            UIButtonConfiguration *config =
                cell.translateButton.configuration;
            config.title = translateTitle;
            cell.translateButton.configuration = config;
            cell.translateButton.accessibilityLabel =
                translateTitle;
            cell.translateButton.enabled =
                ![translateTitle isEqualToString:
                    LCLocalized(@"Translating…")];
        }
        cell.actionsStack.hidden =
            cell.expandButton.hidden &&
            cell.translateButton.hidden;
        __weak typeof(self) weakSelf = self;
        cell.expandHandler = ^{
            LCUpdaterVersionsViewController *controller =
                weakSelf;
            if (!controller) {
                return;
            }
            [controller pushNotesPageTitle:
                    LCLocalized(@"What's New")
                original:controller->_versions.firstObject
                    .localizedDescription
                translated:[controller
                    translatedNotesForKey:@0]];
        };
        LCSourceVersion *translateVersion = latest;
        cell.translateHandler = ^{
            [weakSelf translateNotesForRow:0
                                   version:translateVersion
                                    manual:YES];
        };
        [self maybeAutoTranslateVersionIndex:0
                                     version:latest
                                presentation:presentation];
        return cell;
    }
    if (kind == LCUpdaterVersionsSectionSources) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"source"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"source"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        if (indexPath.row < 0 ||
            indexPath.row >= (NSInteger)_sourceApps.count) {
            return [[UITableViewCell alloc] init];
        }
        LCSourceApp *app = _sourceApps[(NSUInteger)indexPath.row];
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForSourceApp(app, _displayMap);
        cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        LCSetLabelTextIfChanged(cell.textLabel,
            identity.wideDisplayName.length
            ? identity.wideDisplayName
            : (app.sourceName.length ? app.sourceName : LCLocalized(@"Source")));
        cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
        cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.textColor = LCUpdaterSecondaryTextColor();
        LCSourceVersion *latest = app.latestVersion ?: app.versions.firstObject;
        NSString *detail = latest
            ? LCLocalizedFormat(@"Latest %@", latest.displayVersion ?: @"?")
            : LCLocalized(@"No Version Available");
        // Same-source duplicate listings share the source title:
        // distinguish them by listing name, or by ordinal when the
        // name is also the same, so no picker row is a mystery twin.
        // Same-source counts precomputed once per source
        // list (identity-keyed): the per-cell double scan
        // recomputed every member's target source key for
        // every picker row on the first layout.
        if (_sourcePickerCountsFor != _sourceApps) {
            _sourcePickerCountsFor = _sourceApps;
            NSMutableDictionary<NSString *, NSNumber *> *counts =
                [NSMutableDictionary dictionary];
            for (LCSourceApp *member in _sourceApps) {
                NSString *key =
                    LCUpdaterTargetSourceKeyForSourceApp(member);
                if (!key.length) {
                    continue;
                }
                counts[key] = @(counts[key].unsignedIntegerValue + 1);
                NSString *nameKey = [NSString stringWithFormat:
                    @"%@\n%@", key, member.name ?: @""];
                counts[nameKey] =
                    @(counts[nameKey].unsignedIntegerValue + 1);
            }
            _sourcePickerCounts = [counts copy];
            NSMutableDictionary<NSValue *, NSNumber *> *ordinals =
                [NSMutableDictionary dictionary];
            NSMutableDictionary<NSString *, NSNumber *> *seen =
                [NSMutableDictionary dictionary];
            for (LCSourceApp *member in _sourceApps) {
                NSString *key =
                    LCUpdaterTargetSourceKeyForSourceApp(member);
                if (!key.length) {
                    continue;
                }
                NSUInteger ordinal =
                    seen[key].unsignedIntegerValue + 1;
                seen[key] = @(ordinal);
                ordinals[[NSValue
                    valueWithNonretainedObject:member]] = @(ordinal);
            }
            _sourcePickerOrdinals = [ordinals copy];
        }
        NSString *sourceKey = LCUpdaterTargetSourceKeyForSourceApp(app);
        NSUInteger sameSource = sourceKey.length
            ? _sourcePickerCounts[sourceKey].unsignedIntegerValue : 0;
        if (sameSource > 1 && app.name.length) {
            detail = LCLocalizedFormat(@"%@ \u00b7 %@", detail, app.name);
            NSString *nameKey = [NSString stringWithFormat:
                @"%@\n%@", sourceKey, app.name];
            if (_sourcePickerCounts[nameKey].unsignedIntegerValue > 1) {
                NSUInteger ordinal = _sourcePickerOrdinals[
                    [NSValue valueWithNonretainedObject:app]]
                    .unsignedIntegerValue;
                detail = LCLocalizedFormat(@"%@ (%lu)",
                                            detail,
                                            (unsigned long)ordinal);
            }
        }
        LCSetLabelTextIfChanged(cell.detailTextLabel, detail);
        BOOL selected = indexPath.row == _selectedSourceIndex;
        cell.accessoryType = selected
            ? UITableViewCellAccessoryCheckmark
            : UITableViewCellAccessoryNone;
        cell.accessibilityTraits = UIAccessibilityTraitButton |
            (selected ? UIAccessibilityTraitSelected : 0);
        cell.accessibilityLabel = [NSString stringWithFormat:@"%@, %@",
            cell.textLabel.text, cell.detailTextLabel.text];
        return cell;
    }
    if (kind == LCUpdaterVersionsSectionDescription) {
        if (indexPath.row == 1 && [self descriptionIsLong]) {
            // Show More/Less under the collapsed
            // description (Hui 2026-12-28).
            UITableViewCell *toggle = [tableView dequeueReusableCellWithIdentifier:@"desc-expand"];
            toggle.backgroundColor = LCUpdaterPaperColor();
            if (!toggle) {
                toggle = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"desc-expand"];
                toggle.backgroundColor = LCUpdaterPaperColor();
            }
            toggle.selectionStyle = UITableViewCellSelectionStyleDefault;
            toggle.textLabel.numberOfLines = 1;
            toggle.textLabel.font = LCScaledFont(15, UIFontWeightRegular);
            toggle.textLabel.textColor = LCUpdaterAccentColor();
            toggle.textLabel.adjustsFontForContentSizeCategory = YES;
            toggle.textLabel.text = LCLocalized(
                _descriptionExpanded ? @"Show Less" : @"Show More");
            toggle.accessoryType = UITableViewCellAccessoryNone;
            return toggle;
        }
        if (indexPath.row > 0) {
            UITableViewCell *toggle = [tableView dequeueReusableCellWithIdentifier:@"desc-translate"];
            toggle.backgroundColor = LCUpdaterPaperColor();
            if (!toggle) {
                toggle = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"desc-translate"];
                toggle.backgroundColor = LCUpdaterPaperColor();
            }
            toggle.selectionStyle = UITableViewCellSelectionStyleDefault;
            toggle.textLabel.numberOfLines = 1;
            toggle.textLabel.font = LCScaledFont(15, UIFontWeightRegular);
            toggle.textLabel.textColor = LCUpdaterAccentColor();
            toggle.textLabel.adjustsFontForContentSizeCategory = YES;
            toggle.textLabel.text = _descriptionTranslator.toggleTitle;
            toggle.accessoryType = UITableViewCellAccessoryNone;
            return toggle;
        }
        if (_descriptionExpanded &&
            [self descriptionIsLong]) {
            // About expanded: scheme-A capped scroll box.
            LCUpdaterWhatsNewCell *boxCell = [tableView
                dequeueReusableCellWithIdentifier:@"whatsnew"
                                     forIndexPath:indexPath];
            boxCell.backgroundColor = LCUpdaterPaperColor();
            boxCell.notesLabel.hidden = YES;
            boxCell.notesBox.hidden = NO;
            [boxCell.notesBox configureWithAttributedText:
                [self attributedDescriptionForText:
                    _descriptionTranslator.displayDescription]
                width:self.tableView.bounds.size.width - 32];
            boxCell.expandButton.hidden = YES;
            boxCell.translateButton.hidden = YES;
            boxCell.actionsStack.hidden = YES;
            boxCell.expandHandler = nil;
            boxCell.translateHandler = nil;
            boxCell.selectionStyle =
                UITableViewCellSelectionStyleNone;
            return boxCell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"desc"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"desc"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.numberOfLines =
            (!_descriptionExpanded && [self descriptionIsLong])
                ? 6 : 0;
        cell.textLabel.lineBreakMode =
            NSLineBreakByTruncatingTail;
        cell.textLabel.font = LCScaledFont(13, UIFontWeightRegular);
        cell.textLabel.textColor = LCUpdaterInkColor();
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        NSString *displayDescription = _descriptionTranslator.displayDescription;
        NSAttributedString *notes =
            [self attributedDescriptionForText:displayDescription];
        if (notes.length) {
            LCSetLabelAttributedIfChanged(cell.textLabel, notes);
        } else {
            NSString *bounded = LCUpdaterBoundedTextPrefix(displayDescription, 30000, 20000, @"…", NULL);
            LCSetLabelTextIfChanged(cell.textLabel,
                [bounded stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]]);
        }
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    if (kind == LCUpdaterVersionsSectionCopy) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"copy"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"copy"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        // Prototype Info rows: Copy IPA Link first
        // (Direct download URL), bundle ID second
        // (retained); soft round copy button 36 instead
        // of the disclosure chevron, ink name text.
        BOOL hasIPA = [self latestDownloadableVersion] != nil;
        BOOL hasDesc = [self hasAppDescription];
        NSInteger firstRows = (hasIPA ||
            _bundleIdentifier.length > 0) ? 1 : 0;
        BOOL descRow = indexPath.row >= firstRows;
        BOOL bundleRow = !descRow && !hasIPA;
        LCUpdaterStyleSettingsCell(cell);
        LCUpdaterSetCellIconTile(cell,
            descRow ? @"text.alignleft"
                : (bundleRow ? @"doc.on.doc" : @"link"),
            LCUpdaterTileBlueColor());
        cell.textLabel.textColor = LCUpdaterInkColor();
        cell.detailTextLabel.numberOfLines = 1;
        cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
        cell.accessoryType = UITableViewCellAccessoryNone;
        UIView *copyButton = [cell.contentView viewWithTag:0x4350];
        if (!copyButton) {
            copyButton = [[UIView alloc] initWithFrame:
                CGRectMake(0, 0, 36, 36)];
            copyButton.tag = 0x4350;
            copyButton.backgroundColor = LCUpdaterNeutralFillColor();
            copyButton.layer.cornerRadius = 18;
            copyButton.layer.cornerCurve = kCACornerCurveContinuous;
            copyButton.userInteractionEnabled = NO;
            UIImageView *glyph = [[UIImageView alloc] initWithImage:
                [UIImage systemImageNamed:@"chevron.right"
                    withConfiguration:[UIImageSymbolConfiguration
                        configurationWithPointSize:15
                            weight:UIImageSymbolWeightSemibold]]];
            glyph.tintColor = LCUpdaterSecondaryTextColor();
            glyph.contentMode = UIViewContentModeCenter;
            glyph.frame = copyButton.bounds;
            glyph.autoresizingMask =
                UIViewAutoresizingFlexibleWidth |
                UIViewAutoresizingFlexibleHeight;
            [copyButton addSubview:glyph];
            [cell.contentView addSubview:copyButton];
            copyButton.translatesAutoresizingMaskIntoConstraints = NO;
            [NSLayoutConstraint activateConstraints:@[
                [copyButton.trailingAnchor
                    constraintEqualToAnchor:
                        cell.contentView.trailingAnchor
                                   constant:-16],
                [copyButton.centerYAnchor
                    constraintEqualToAnchor:
                        cell.contentView.centerYAnchor],
                [copyButton.widthAnchor
                    constraintEqualToConstant:36],
                [copyButton.heightAnchor
                    constraintEqualToConstant:36],
            ]];
        }
        copyButton.hidden = descRow && !hasDesc;
        UIImageView *roundGlyph =
            copyButton.subviews.firstObject;
        roundGlyph.image = [UIImage
            systemImageNamed:descRow ? @"chevron.right"
                                     : @"doc.on.doc"
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:15
                    weight:UIImageSymbolWeightSemibold]];
        // Text column stops before the round button:
        // right line 16 + button 36 + gap 12.
        UIEdgeInsets copyMargins = cell.contentView.layoutMargins;
        copyMargins.right = 64;
        cell.contentView.layoutMargins = copyMargins;
        cell.selectionStyle =
            UITableViewCellSelectionStyleDefault;
        if (descRow) {
            cell.textLabel.text = LCLocalized(@"Description");
            cell.detailTextLabel.text = hasDesc
                ? [NSString stringWithFormat:@"%@ \u00b7 %@",
                      LCLocalized(@"About"),
                      LCLocalized(@"Translate")]
                : LCLocalized(@"No description");
            cell.selectionStyle = hasDesc
                ? UITableViewCellSelectionStyleDefault
                : UITableViewCellSelectionStyleNone;
            cell.accessibilityLabel = cell.textLabel.text;
        } else if (bundleRow) {
            cell.textLabel.text = LCLocalized(@"Copy bundle ID");
            cell.detailTextLabel.text = _bundleIdentifier;
            cell.accessibilityLabel = [NSString stringWithFormat:
                @"%@ %@", LCLocalized(@"Copy bundle ID"),
                _bundleIdentifier];
        } else {
            LCSourceVersion *latest = [self latestDownloadableVersion];
            cell.textLabel.text = LCLocalized(@"Copy IPA Link");
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForResolutionSource(_resolution.targetSource, _displayMap);
            cell.detailTextLabel.text =
                LCLocalized(@"Direct download URL");
            cell.accessibilityLabel = LCLocalizedFormat(@"Copy latest version %@ from %@",
                                                        latest.displayVersion ?: @"",
                                                        identity.accessibleLabel ?: @"");
        }
        return cell;
    }
    if (_versions.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        empty.backgroundColor = LCUpdaterPaperColor();
        if (_installed && _match.bound) {
            // Bound source exists but offers no IPA/version:
            // distinct from unmatched (which claims no linked
            // repository exists at all).
            NSString *linked = _match.sourceApp.gitHubFullName.length
                ? _match.sourceApp.gitHubFullName
                : _match.sourceApp.sourceName;
            [empty configureSymbol:@"link" title:LCLocalized(@"No installable version") detail:linked.length ? LCLocalizedFormat(@"Linked to %@ · no IPA available yet.", linked) : LCLocalized(@"Linked source has no IPA available yet.") actionTitle:nil];
        } else if (_installed) {
            [empty configureSymbol:@"questionmark.circle" title:LCLocalized(@"No matching source") detail:LCLocalized(@"No JSON source or linked GitHub repository matches this bundle ID.") actionTitle:nil];
        } else {
            [empty configureSymbol:@"clock" title:LCLocalized(@"No installable version") detail:LCLocalized(@"No downloadable IPA for this app exists in the current sources.") actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterVersionCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ver" forIndexPath:indexPath];
    cell.backgroundColor = LCUpdaterPaperColor();
    NSInteger versionIndex = [self versionIndexForDisplayRow:indexPath.row];
    if (versionIndex < 0 || versionIndex >= (NSInteger)_versions.count) {
        // Stale row index (model shrank under a cached
        // count): blank the reused cell instead of showing
        // the previous row; reload is already queued.
        cell.tileView.image = nil;
        cell.versionLabel.text = nil;
        cell.badgeLabel.text = nil;
        cell.badgeLabel.hidden = YES;
        cell.betaBadgeLabel.hidden = YES;
        cell.metaLabel.text = nil;
        cell.metaLabel.hidden = YES;
        cell.notesLabel.attributedText = nil;
        cell.notesLabel.hidden = YES;
        cell.notesBox.hidden = YES;
        [cell.notesBox clear];
        [cell setNotesExpanded:NO hasMore:NO];
        [cell setTranslateTitle:nil];
        cell.actionButton.hidden = YES;
        cell.actionButton.enabled = NO;
        cell.actionButton.accessibilityElementsHidden = YES;
        cell.actionButton.accessibilityLabel = nil;
        cell.actionButton.accessibilityHint = nil;
        cell.actionHandler = nil;
        cell.expandHandler = nil;
        cell.translateHandler = nil;
        cell.accessibilityLabel = nil;
        [self scheduleCoalescedReloadData:YES header:NO];
        return cell;
    }
    LCSourceVersion *version = _versions[(NSUInteger)versionIndex];
    LCUpdaterTargetResolution *rowResolution =
        [self rowResolutionForVersion:version];
    BOOL current = rowResolution.state == LCUpdaterTargetStateCurrent;
    BOOL targetNotFirst = _resolution.hasAllowedDownload &&
        _resolution.targetIdentity.length &&
        [rowResolution.targetIdentity isEqualToString:_resolution.targetIdentity] &&
        versionIndex != 0;
    LCSetLabelTextIfChanged(cell.versionLabel,
        [self versionHasDuplicate:version]
            ? [NSString stringWithFormat:@"%@ \u00b7 %@",
                  version.version ?: @"?",
                  [self variantSegmentForVersion:version]]
            : [version displayVersion]);
    // Same-version multi-asset: Latest rides the target
    // row, row 0 gets no Latest (Cyanide Terminus bug).
    BOOL sameVersionAsFirst = _versions.count &&
        [version.version isEqualToString:
            _versions.firstObject.version];
    BOOL targetIsVariant = NO;
    if (_resolution.hasAllowedDownload &&
        _resolution.targetIdentity.length &&
        _versions.count) {
        for (NSUInteger i = 1; i < _versions.count; i++) {
            LCSourceVersion *candidate = _versions[i];
            if ([candidate.version isEqualToString:
                    _versions.firstObject.version] &&
                [[self rowResolutionForVersion:candidate]
                    .targetIdentity isEqualToString:
                        _resolution.targetIdentity]) {
                targetIsVariant = YES;
                break;
            }
        }
    }
    BOOL latest = !current &&
        ((versionIndex == 0 && !targetIsVariant) ||
         (targetNotFirst && sameVersionAsFirst));
    BOOL targetBadge = targetNotFirst && !sameVersionAsFirst;
    BOOL ignoredRow = _match.ignored && _match.hasUpdate &&
        [version.version isEqualToString:
            _match.targetResolution.targetCandidate.version];
    // Prototype brick: target/latest down-arrow purple,
    // current check green, ignored/locked orange, other
    // versions down-arrow gray; all light tint fill.
    BOOL rowLocked = [self lockedSourceAppForVersion:version] != nil &&
        !rowResolution.hasAllowedDownload;
    if (current) {
        [cell setTileSymbol:@"checkmark"
                       tint:LCUpdaterSuccessTextColor()];
    } else if (ignoredRow) {
        [cell setTileSymbol:@"nosign"
                       tint:LCUpdaterTileOrangeColor()];
    } else if (rowLocked) {
        [cell setTileSymbol:@"lock.fill"
                       tint:LCUpdaterTileOrangeColor()];
    } else if (latest || targetNotFirst) {
        [cell setTileSymbol:@"arrow.down"
                       tint:LCUpdaterTilePurpleColor()];
    } else {
        [cell setTileSymbol:@"arrow.down"
                       tint:LCUpdaterSecondaryTextColor()];
    }
    cell.badgeLabel.hidden = !(targetBadge || current || latest || ignoredRow);
    if (current) {
        cell.badgeLabel.backgroundColor = LCUpdaterSuccessFillColor();
        cell.badgeLabel.textColor = LCUpdaterSuccessTextColor();
    } else if (ignoredRow) {
        cell.badgeLabel.backgroundColor = LCUpdaterNeutralFillColor();
        cell.badgeLabel.textColor = LCUpdaterSecondaryTextColor();
    } else {
        cell.badgeLabel.backgroundColor =
            LCUpdaterWarningBadgeFillColor();
        cell.badgeLabel.textColor =
            LCUpdaterWarningBadgeTextColor();
    }
    cell.badgeLabel.layer.cornerRadius = 8;
    LCSetLabelTextIfChanged(cell.badgeLabel,
        ignoredRow ? LCLocalized(@"Ignored")
        : (current ? LCLocalized(@"Current")
        : (targetBadge ? LCLocalized(@"Target") : LCLocalized(@"Latest"))));
    // Per-version Beta marker, same rule the list rows
    // summarize as target||latest prerelease.
    cell.betaBadgeLabel.hidden = !version.prerelease;
    NSDictionary *metaModel = [self metaModelForVersion:version
                                             resolution:rowResolution
                                         targetNotFirst:targetBadge];
    id identityValue = metaModel[@"identity"];
    LCUpdaterSourceDisplayIdentity *sourceIdentity =
        identityValue == [NSNull null] ? nil
            : (LCUpdaterSourceDisplayIdentity *)identityValue;
    NSString *metaText = metaModel[@"meta"];
    LCSetLabelTextIfChanged(cell.metaLabel, metaText);
    cell.metaLabel.hidden = metaText.length == 0;
    // Compact 60 default; tapping the row expands that
    // version's notes (3 lines + More/Less + Translate),
    // one version at a time. Latest defaults collapsed:
    // What's New already shows its notes.
    BOOL notesShown = NO; // scheme B: tap pushes notes page
    BOOL notesFull =
        [_fullNotesRows containsObject:@(versionIndex)];
    if (notesShown &&
        version.localizedDescription.length) {
        NSDictionary *presentation =
            [self notesPresentationForVersionIndex:versionIndex
                                           version:version
                                              full:notesFull
                                             width:self.tableView
                                                 .bounds.size.width
                                                 - 88];
        LCSetLabelAttributedIfChanged(cell.notesLabel,
                                      presentation[@"attributed"]);
        cell.notesLabel.hidden = notesFull ||
            [presentation[@"attributed"] length] == 0;
        cell.notesBox.hidden = !notesFull;
        if (notesFull) {
            [cell.notesBox configureWithAttributedText:
                presentation[@"attributed"]
                width:self.tableView.bounds.size.width - 32];
        }
        [cell setNotesExpanded:notesFull
                       hasMore:[presentation[@"hasMore"]
                                   boolValue]];
        __weak typeof(self) weakSelfForExpand = self;
        NSInteger expandRow = versionIndex;
        cell.expandHandler = ^{
            LCUpdaterVersionsViewController *controller =
                weakSelfForExpand;
            if (!controller) {
                return;
            }
            if ([controller->_fullNotesRows
                    containsObject:@(expandRow)]) {
                [controller->_fullNotesRows
                    removeObject:@(expandRow)];
            } else {
                [controller->_fullNotesRows
                    addObject:@(expandRow)];
            }
            [controller reloadVersionRow:expandRow
                                animated:YES];
        };
        id translateTitle = presentation[@"translateTitle"];
        [cell setTranslateTitle:
            translateTitle == [NSNull null]
                ? nil : translateTitle];
        LCSourceVersion *translateVersion = version;
        cell.translateHandler = ^{
            [weakSelfForExpand
                translateNotesForRow:expandRow
                             version:translateVersion
                              manual:YES];
        };
        [self maybeAutoTranslateVersionIndex:versionIndex
                                     version:version
                                presentation:presentation];
    } else {
        cell.notesLabel.attributedText = nil;
        cell.notesLabel.hidden = YES;
        cell.notesBox.hidden = YES;
        [cell.notesBox clear];
        [cell setNotesExpanded:NO hasMore:NO];
        cell.expandHandler = nil;
        [cell setTranslateTitle:nil];
        cell.translateHandler = nil;
    }
    cell.notesActionsStack.hidden =
        cell.expandButton.hidden &&
        cell.translateButton.hidden;
    LCSourceApp *rowLockedApp = [self lockedSourceAppForVersion:version];
    BOOL needsUnlock = !rowResolution.hasAllowedDownload &&
        rowLockedApp != nil;
    // Current row: no download button (reinstall lives
    // in the nav ... menu), never an orange down-arrow.
    BOOL hasAction = (rowResolution.hasAllowedDownload &&
                      !current) || needsUnlock;
    cell.actionButton.hidden = !hasAction && !current;
    cell.actionButton.enabled = hasAction;
    cell.actionButton.userInteractionEnabled = hasAction;
    cell.actionButton.accessibilityElementsHidden =
        !hasAction && !current;
    cell.actionButton.accessibilityLabel = current
        ? LCLocalized(@"Installed") : nil;
    if (current) {
        LCUpdaterStyleRoundActionButtonWithSymbol(
            cell.actionButton, @"checkmark",
            LCPillStyleNeutral);
        cell.actionButton.backgroundColor =
            LCUpdaterSuccessFillColor();
        cell.actionButton.tintColor =
            LCUpdaterSuccessTextColor();
    }
    if (hasAction) {
        NSString *actionTitle = needsUnlock ? LCLocalized(@"Unlock")
            : LCUpdaterResolutionActionTitle(rowResolution);
        [cell setActionTitle:actionTitle
                       style:needsUnlock ? LCPillStylePrimary
                        : LCUpdaterResolutionActionStyle(rowResolution)];
        cell.actionButton.accessibilityLabel = LCLocalizedFormat(@"%@, %@ from %@",
            actionTitle, version.displayVersion, sourceIdentity.accessibleLabel ?: @"");
        cell.actionButton.accessibilityHint = LCUpdaterInstallAccessibilityHint();
    } else {
        cell.actionButton.accessibilityLabel = nil;
    }
    __weak typeof(self) weakSelf = self;
    LCSourceVersion *picked = version;
    LCUpdaterTargetResolution *capturedResolution = rowResolution;
    NSString *capturedAction = LCUpdaterResolutionActionTitle(rowResolution);
    LCInstalledApp *capturedInstalled = _installed;
    NSString *capturedTitle = _pageTitle;
    NSString *capturedBundle = _bundleIdentifier;
    LCUpdaterSourceDisplayIdentity *capturedIdentity = sourceIdentity;
    NSURL *capturedIconURL = _iconURL;
    LCSourceApp *capturedLockedApp = rowLockedApp;
    BOOL capturedNeedsUnlock = needsUnlock;
    cell.actionHandler = ^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (capturedNeedsUnlock) {
            LCUpdaterPresentUnlock(controller, capturedLockedApp,
                capturedInstalled.version, capturedBundle,
                capturedIconURL, capturedInstalled.icon, picked);
            return;
        }
        if (!capturedResolution.hasAllowedDownload) {
            return;
        }
        LCUpdaterDownloadThenInstallWithSourceIdentity(
            controller,
            capturedInstalled.displayName.length ? capturedInstalled.displayName : capturedTitle,
            capturedInstalled.version,
            picked.displayVersion,
            picked,
            capturedBundle,
            capturedAction,
            capturedIdentity, capturedIconURL, capturedInstalled.icon);
    };
    return cell;
}
- (void)copyText:(NSString *)text context:(nullable NSString *)context {
    if (!text.length) {
        return;
    }
    [UIPasteboard generalPasteboard].string = text;
    NSString *shown = text;
    if (text.length > 18) {
        NSRange cut = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, 18)];
        shown = [[text substringToIndex:cut.length] stringByAppendingString:@"…"];
    }
    LCUpdaterShowToastOnController(self,
        context.length
            ? [NSString stringWithFormat:@"%@: %@ %@",
                LCLocalized(@"Copied"), context, shown]
            : [NSString stringWithFormat:@"%@: %@",
                LCLocalized(@"Copied"), shown],
        LCUpdaterToastStyleSuccess);
}
- (void)copyText:(NSString *)text {
    [self copyText:text context:nil];
}

- (void)reloadVersionRow:(NSInteger)versionIndex {
    [self reloadVersionRow:versionIndex animated:NO];
}
/// Reload one version row, or merge into the coalesced full
/// reload when a row reload is not provably safe (#38):
///  * live data-source counts vs the table's cached counts
///    differ (snapshot/description state changed since the
///    last reloadData) — reloadRows against stale counts
///    is the invalid-update crash;
///  * the page has not appeared yet, has no window, or a
///    transition is running — the reload defers to
///    viewDidAppear/transition completion instead of
///    animating rows inside the push.
/// Translation-driven reloads pass animated:NO
/// (AnimationNone); only a manual expand/collapse or manual
/// translation toggle animates, and only while stable.
- (void)reloadVersionRows:(NSArray<NSNumber *> *)indexes {
    // Switch-expand must be ONE reload: two sequential
    // animated calls made the second hit the
    // _rowAnimationInFlight gate and escalate to a full
    // reloadData (ghost/overlap frames, Hui video).
    NSMutableArray<NSIndexPath *> *paths =
        [NSMutableArray array];
    NSInteger section = [self versionsSectionIndex];
    for (NSNumber *boxed in indexes) {
        NSInteger row = boxed.integerValue;
        if ([self versionsCollapsed]) {
            row = (NSInteger)[[self collapsedVersionIndexes]
                indexOfObject:boxed];
        }
        if (row != NSNotFound && row >= 0 && section >= 0) {
            [paths addObject:[NSIndexPath
                indexPathForRow:row inSection:section]];
        }
        if (boxed.integerValue == 0) {
            [paths addObject:[NSIndexPath
                indexPathForRow:0 inSection:0]];
        }
    }
    if (!paths.count ||
        ![self tableCountsMatchCachedCounts] ||
        ![self coalescedReloadCanRunAllowingTracking:YES]) {
        [self scheduleCoalescedReloadData:YES header:NO];
        return;
    }
    _rowAnimationInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_rowAnimationInFlight = NO;
        if (controller->_pendingReloadData ||
            controller->_pendingHeaderRebuild ||
            controller->_pendingSnapshot ||
            controller->_pendingRowReloads.count) {
            [controller scheduleCoalescedReloadData:NO
                                             header:NO];
        }
    }];
    [UIView performWithoutAnimation:^{
        [self.tableView reloadRowsAtIndexPaths:paths
                              withRowAnimation:
                                  UITableViewRowAnimationNone];
        [self.tableView layoutIfNeeded];
    }];
    for (NSIndexPath *path in paths) {
        UITableViewCell *cell =
            [self.tableView cellForRowAtIndexPath:path];
        cell.contentView.clipsToBounds = YES;
        UIView *fade = nil;
        if ([cell isKindOfClass:
                [LCUpdaterVersionCell class]]) {
            LCUpdaterVersionCell *versionCell =
                (LCUpdaterVersionCell *)cell;
            fade = versionCell.notesBox.hidden
                ? (UIView *)versionCell.notesLabel
                : (UIView *)versionCell.notesBox;
        } else if ([cell isKindOfClass:
                       [LCUpdaterWhatsNewCell class]]) {
            LCUpdaterWhatsNewCell *whatsCell =
                (LCUpdaterWhatsNewCell *)cell;
            fade = whatsCell.notesBox.hidden
                ? (UIView *)whatsCell.notesLabel
                : (UIView *)whatsCell.notesBox;
        }
        if (fade && !fade.hidden) {
            fade.alpha = 0;
            [UIView animateWithDuration:0.15
                                  delay:0
                                options:
                UIViewAnimationOptionCurveEaseOut |
                UIViewAnimationOptionBeginFromCurrentState
                             animations:^{
                fade.alpha = 1;
            } completion:nil];
        }
    }
    [CATransaction commit];
}
- (void)reloadVersionRow:(NSInteger)versionIndex
                animated:(BOOL)animated {
    if (!self.isViewLoaded) {
        return;
    }
    NSInteger row = versionIndex;
    if ([self versionsCollapsed]) {
        row = (NSInteger)[[self collapsedVersionIndexes]
            indexOfObject:@(versionIndex)];
        if (row == NSNotFound) {
            return;
        }
    }
    NSInteger section = [self versionsSectionIndex];
    NSInteger liveSections = [self numberOfSectionsInTableView:self.tableView];
    NSInteger cachedSections = [self.tableView numberOfSections];
    BOOL countsMatch = liveSections == cachedSections;
    for (NSInteger i = 0; countsMatch && i < liveSections; i++) {
        countsMatch =
            [self tableView:self.tableView numberOfRowsInSection:i] ==
            [self.tableView numberOfRowsInSection:i];
    }
    if (!countsMatch || section < 0 || section >= liveSections ||
        row < 0 ||
        row >= [self tableView:self.tableView
            numberOfRowsInSection:section]) {
        LCLogWarn(@"ExpandDiag reload deferred counts "
                     @"match=%d section=%ld row=%ld",
                     countsMatch, (long)section, (long)row);
        [self scheduleCoalescedReloadData:YES header:YES];
        return;
    }
    if (![self coalescedReloadCanRunAllowingTracking:animated]) {
        LCLogWarn(@"ExpandDiag reload deferred gate "
                     @"appeared=%d window=%d visibleTop=%d "
                     @"active=%d presented=%d transition=%d "
                     @"dragging=%d decelerating=%d tracking=%d "
                     @"animInFlight=%d",
                     _viewAppeared, self.view.window != nil,
                     LCUpdaterHostIsVisibleTop(self),
                     UIApplication.sharedApplication.applicationState ==
                         UIApplicationStateActive,
                     self.presentedViewController != nil,
                     LCUpdaterHostTransitionCoordinator(self) != nil,
                     self.tableView.isDragging,
                     self.tableView.isDecelerating,
                     self.tableView.isTracking,
                     _rowAnimationInFlight);
        // Defer as row work, not a full reload: the flush
        // re-checks counts when it can run and escalates
        // only on a real mismatch.
        if (animated) {
            [self scheduleCoalescedReloadData:YES header:NO];
        } else {
            [self scheduleRowReloadForVersionIndex:versionIndex];
        }
        return;
    }
    if (animated) {
        _rowAnimationInFlight = YES;
        __weak typeof(self) weakSelf = self;
        [CATransaction begin];
        [CATransaction setCompletionBlock:^{
            LCUpdaterVersionsViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_rowAnimationInFlight = NO;
            if (controller->_pendingReloadData ||
                controller->_pendingHeaderRebuild ||
                controller->_pendingSnapshot ||
                controller->_pendingRowReloads.count) {
                [controller scheduleCoalescedReloadData:NO header:NO];
            }
        }];
        NSMutableArray<NSIndexPath *> *paths =
            [NSMutableArray arrayWithObject:
                [NSIndexPath indexPathForRow:row
                                   inSection:section]];
        if (versionIndex == 0) {
            [paths addObject:[NSIndexPath
                indexPathForRow:0 inSection:0]];
        }
        // No reloadRows height animation (overlap/ghost
        // frames, Hui video): instant layout in one
        // transaction, notes fade in 150ms.
        [UIView performWithoutAnimation:^{
            [self.tableView reloadRowsAtIndexPaths:paths
                                  withRowAnimation:
                                      UITableViewRowAnimationNone];
            [self.tableView layoutIfNeeded];
        }];
        for (NSIndexPath *path in paths) {
            UITableViewCell *cell =
                [self.tableView cellForRowAtIndexPath:path];
            cell.contentView.clipsToBounds = YES;
            UIView *fade = nil;
            if ([cell isKindOfClass:
                    [LCUpdaterVersionCell class]]) {
                LCUpdaterVersionCell *versionCell =
                    (LCUpdaterVersionCell *)cell;
                fade = versionCell.notesBox.hidden
                    ? (UIView *)versionCell.notesLabel
                    : (UIView *)versionCell.notesBox;
            } else if ([cell isKindOfClass:
                           [LCUpdaterWhatsNewCell class]]) {
                LCUpdaterWhatsNewCell *whatsCell =
                    (LCUpdaterWhatsNewCell *)cell;
                fade = whatsCell.notesBox.hidden
                    ? (UIView *)whatsCell.notesLabel
                    : (UIView *)whatsCell.notesBox;
            }
            if (fade && !fade.hidden) {
                fade.alpha = 0;
                [UIView animateWithDuration:0.15
                                      delay:0
                                    options:
                    UIViewAnimationOptionCurveEaseOut |
                    UIViewAnimationOptionBeginFromCurrentState
                                 animations:^{
                    fade.alpha = 1;
                } completion:nil];
            }
        }
        [CATransaction commit];
    } else {
        // Translation start/finish landings are unanimated
        // and arrive in bursts (several rows within 1-2s):
        // merge them into ONE reloadRows in the coalesced
        // flush instead of a full reloadData per burst
        // (#38 counts gate re-checked there). Manual
        // animated reloads keep the row path above.
        [self scheduleRowReloadForVersionIndex:versionIndex];
    }
}

- (void)translateNotesForRow:(NSInteger)versionIndex
                     version:(LCSourceVersion *)version
                      manual:(BOOL)manual {
    // A config change since the row was configured clears
    // the old config's displayed translation / attempts
    // first: a manual tap then translates under the new
    // config instead of toggling the old text, and an auto
    // dispatch queued under the old config re-autos fresh.
    [self syncTranslationConfigIfChanged];
    if (!LCUpdaterTranslationEnabled() || versionIndex < 0 ||
        versionIndex >= (NSInteger)_versions.count || !version) {
        return;
    }
    NSNumber *key = @(versionIndex);
    // In-flight dedupe: the auto-translate dispatch and a manual
    // tap can race (auto was queued from cell configuration,
    // before the tap disabled the button), and a stale cell
    // handler can re-fire. One request per row.
    if ([_translatingRows containsObject:key]) {
        return;
    }
    if (!manual && [self translatedNotesForKey:key].length) {
        // Auto entry never toggles a translation the user
        // already has (or hid) back off/on.
        return;
    }
    if ([self translatedNotesForKey:key].length) {
        if ([_translationHidden containsObject:key]) {
            [_translationHidden removeObject:key];
            // Manual toggle only (auto entry returned above):
            // showing a translation the user asked for expands
            // (one version at a time; What's New shares row 0).
            if (key.integerValue != 0) {
                [_expandedRows removeAllObjects];
                [_fullNotesRows removeAllObjects];
                [_expandedRows addObject:key];
            }
        } else {
            [_translationHidden addObject:key];
        }
        [self reloadVersionRow:versionIndex animated:YES];
        return;
    }
    if (!LCUpdaterTranslationAPIKeyRead()) {
        // Settings page is a manual-tap destination only:
        // auto-translate with no key (e.g. key removed after
        // the cell-configuration check queued this call) stays
        // silent instead of pushing settings unprompted.
        // Deduped: double taps / racing rows must not stack
        // settings pages, nor push from a page off-screen.
        UINavigationController *nav = self.navigationController;
        if (manual && nav && self.view.window &&
            ![nav.topViewController
                isKindOfClass:[LCUpdaterTranslationSettingsViewController class]]) {
            LCUpdaterTranslationSettingsViewController *settings =
                [[LCUpdaterTranslationSettingsViewController alloc]
                    initWithStyle:UITableViewStyleGrouped];
            [nav pushViewController:settings animated:YES];
        }
        return;
    }
    [_translatingRows addObject:key];
    [self reloadVersionRow:versionIndex];
    NSUInteger generation = _translationGeneration;
    // Retry budget identity for this attempt: config
    // fingerprint + row text. Captured now so a completion
    // landing after a config change cannot spend (or
    // reset) the new config's budget.
    NSString *retryKey = LCUpdaterTranslationAutoRetryKey(
        LCUpdaterTranslationConfigFingerprint(),
        version.localizedDescription);
    __weak typeof(self) weakSelf = self;
    LCUpdaterTranslateText(version.localizedDescription,
        LCUpdaterTranslationTargetLanguage(),
        ^(NSString *result, NSString *error) {
        LCUpdaterVersionsViewController *controller = weakSelf;
        if (!controller ||
            controller->_translationGeneration != generation) {
            // Stale: refresh/source switch replaced the rows
            // under this index. Drop the result and the
            // failure alert alike.
            return;
        }
        if ([controller syncTranslationConfigIfChanged]) {
            // Config moved mid-flight: the old config's
            // result/error is dropped (state already
            // cleared by the sync), and the reload re-autos
            // rows + description under the new config. No
            // failure alert for a change the user just made.
            [controller syncDescriptionTranslation];
            [controller scheduleCoalescedReloadData:YES
                                             header:YES];
            return;
        }
        [controller->_translatingRows removeObject:key];
        if (result.length) {
            // Success resets the breaker retry budget (and
            // any pending stamp) for this fingerprint+text.
            [controller->_autoTranslateBreakerRetries
                removeObjectForKey:retryKey];
            [controller->_autoTranslateRetryAfter
                removeObjectForKey:key];
        } else if (LCUpdaterTranslationFailureAllowsAutoRetry(
                       error)) {
            // Queue-full / breaker rejection consumed the
            // attempt without a verdict on this row: clear
            // it so re-auto stays possible once the queue
            // drains / config is fixed / cooldown passes,
            // gated by the retry stamp — but breaker-class
            // retries are capped per fingerprint+text, or
            // every cooldown expiry re-autos and re-arms
            // forever. Queue-full / config-changed do not
            // count against the cap.
            NSUInteger breakerRetriesUsed =
                controller->_autoTranslateBreakerRetries[retryKey]
                    .unsignedIntegerValue;
            if (LCUpdaterTranslationAutoRetryCapAllows(
                    error, breakerRetriesUsed)) {
                if (LCUpdaterTranslationFailureClassify(error) !=
                    LCUpdaterTranslationFailureClassNone) {
                    controller->_autoTranslateBreakerRetries
                        [retryKey] = @(breakerRetriesUsed + 1);
                }
                [controller->_autoTranslateAttempted
                    removeObject:key];
                controller->_autoTranslateRetryAfter[key] =
                    [NSDate dateWithTimeIntervalSinceNow:
                        LCUpdaterTranslationAutoRetryDelay(error)];
                // Wakeup regardless of manual/auto: a manual
                // tap that hit the breaker must still re-auto
                // after the cooldown on a static page, not
                // wait for a natural reload that may never
                // come.
                [controller scheduleAutoTranslateRetryWakeup];
            } else {
                // Cap used up: no stamp, no wakeup, and the
                // attempt stays burned so cell configuration
                // cannot re-auto. Manual Translate is not
                // gated and still works; a config fix (new
                // fingerprint) or a success resets the cap.
                [controller->_autoTranslateAttempted
                    addObject:key];
                [controller->_autoTranslateRetryAfter
                    removeObjectForKey:key];
            }
        }
        NSDate *alertToken = nil;
        if (result.length) {
            [controller storeTranslatedNotes:result forKey:key];
            [controller->_translationHidden removeObject:key];
            // Auto-translate success does NOT auto-expand
            // (#38): every visible row growing to full notes
            // at once during/just after the push transition
            // was a height-change storm. The translated
            // preview shows collapsed; manual Translate /
            // Expand taps still expand.
            if (manual && key.integerValue != 0) {
                [controller->_expandedRows removeAllObjects];
                [controller->_fullNotesRows removeAllObjects];
                [controller->_expandedRows addObject:key];
            }
        } else if (manual &&
                   LCUpdaterHostIsVisibleTop(controller) &&
                   LCUpdaterTranslationConsumeFailureAlert(
                       error, &alertToken)) {
            // Auto-translate failure is silent (manual Translate
            // stays for retry): alerting per auto row presented
            // stacked alerts during the push transition (#38).
            // Manual failure alerts only while this page is
            // still the visible top page — view.window alone
            // stays set under a pushed page or modal, so the
            // alert could surface over whatever covered it.
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Translation Failed")
                                 message:error
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                          style:UIAlertActionStyleDefault handler:nil]];
            // Re-check visible-top on every queue retry; drop
            // + roll back the consumed coalescing entry if
            // this page is no longer on top, instead of the
            // alert surfacing over whatever replaced it.
            LCUpdaterPresentResultIfVisibleTop(controller, alert, ^{
                LCUpdaterTranslationReleaseFailureAlert(
                    error, alertToken);
            });
        }
        [controller reloadVersionRow:versionIndex];
    });
}

/// `versionIndex` indexes _versions, not the display row (the two
/// differ while the list is collapsed to the latest few + pinned).
- (void)pushNotesPageTitle:(NSString *)title
                  original:(NSString *)original
                translated:(NSString *)translated {
    if (!original.length || !self.navigationController ||
        LCUpdaterHostTransitionCoordinator(self)) {
        return;
    }
    LCUpdaterNotesPageViewController *page =
        [[LCUpdaterNotesPageViewController alloc] init];
    page.pageTitle = title;
    page.originalText = original;
    page.translatedText = translated;
    self.navigationItem.backButtonTitle = _pageTitle;
    [self.navigationController pushViewController:page
                                         animated:YES];
}
- (void)toggleNotesExpandedForRow:(NSInteger)versionIndex {
    if (versionIndex < 0 ||
        versionIndex >= (NSInteger)_versions.count) {
        return;
    }
    NSNumber *key = @(versionIndex);
    BOOL wasExpanded = [_expandedRows containsObject:key];
    NSNumber *previouslyExpanded =
        _expandedRows.anyObject;
    [_expandedRows removeAllObjects];
    [_fullNotesRows removeAllObjects];
    if (!wasExpanded) {
        [_expandedRows addObject:key];
    }
    NSInteger section = [self versionsSectionIndex];
    CGFloat heightBefore = 0;
    if (section >= 0 && self.isViewLoaded) {
        NSInteger displayRow = versionIndex;
        if ([self versionsCollapsed]) {
            displayRow = (NSInteger)[[self collapsedVersionIndexes]
                indexOfObject:@(versionIndex)];
        }
        if (displayRow != NSNotFound && displayRow >= 0) {
            heightBefore = [self.tableView
                rectForRowAtIndexPath:
                    [NSIndexPath indexPathForRow:displayRow
                                       inSection:section]]
                .size.height;
        }
    }
    LCLogDebug(@"ExpandDiag toggle section=%ld row=%ld %d->%d "
                 @"heightBefore=%.1f",
                 (long)section, (long)versionIndex,
                 wasExpanded, !wasExpanded, heightBefore);
    if (previouslyExpanded &&
        previouslyExpanded.integerValue != versionIndex) {
        [self reloadVersionRows:@[@(versionIndex),
                                  previouslyExpanded]];
    } else {
        [self reloadVersionRow:versionIndex animated:YES];
    }
    if (section >= 0 && self.isViewLoaded) {
        NSInteger displayRow = versionIndex;
        if ([self versionsCollapsed]) {
            displayRow = (NSInteger)[[self collapsedVersionIndexes]
                indexOfObject:@(versionIndex)];
        }
        if (displayRow != NSNotFound && displayRow >= 0) {
            LCLogDebug(@"ExpandDiag toggle row=%ld "
                         @"heightAfter=%.1f",
                         (long)versionIndex,
                         [self.tableView
                             rectForRowAtIndexPath:
                                 [NSIndexPath
                                     indexPathForRow:displayRow
                                           inSection:section]]
                             .size.height);
        }
    }
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self sectionKindAtIndex:indexPath.section] == LCUpdaterVersionsSectionSources) {
        [self selectSourceAtIndex:indexPath.row];
        return;
    }
    if ([self sectionKindAtIndex:indexPath.section] == LCUpdaterVersionsSectionVersions &&
        indexPath.row >= 0 &&
        indexPath.row < [self visibleVersionCount]) {
        // Tap row (download button is its own control):
        // expand/collapse that version's notes, one at
        // a time. No notes = nothing to expand.
        NSInteger versionIndex =
            [self versionIndexForDisplayRow:indexPath.row];
        if (versionIndex >= 0 &&
            versionIndex < (NSInteger)_versions.count &&
            _versions[(NSUInteger)versionIndex]
                .localizedDescription.length) {
            LCSourceVersion *version =
                _versions[(NSUInteger)versionIndex];
            [self pushNotesPageTitle:
                    version.displayVersion
                original:version.localizedDescription
                translated:[self translatedNotesForKey:
                    @(versionIndex)]];
        }
        return;
    }
    if ([self sectionKindAtIndex:indexPath.section] ==
            LCUpdaterVersionsSectionWhatsNew) {
        [self pushNotesPageTitle:LCLocalized(@"What's New")
            original:_versions.firstObject
                .localizedDescription
            translated:[self translatedNotesForKey:@0]];
        return;
    }
    if ([self sectionKindAtIndex:indexPath.section] == LCUpdaterVersionsSectionDescription) {
        if (indexPath.row == 1 && [self descriptionIsLong]) {
            [self pushNotesPageTitle:
                    LCLocalized(@"Description")
                original:_descriptionTranslator
                    .displayDescription
                translated:nil];
            return;
        }
        if (indexPath.row > 0) {
            __weak typeof(self) weakSelf = self;
            [_descriptionTranslator toggleFromHost:self reload:^{
                LCUpdaterVersionsViewController *controller = weakSelf;
                if (!controller) {
                    return;
                }
                [controller scheduleCoalescedReloadData:YES
                                                 header:YES];
            }];
        }
        return;
    }
    if ([self sectionKindAtIndex:indexPath.section] != LCUpdaterVersionsSectionCopy) {
        return;
    }
    BOOL hasIPA = [self latestDownloadableVersion] != nil;
    NSInteger firstRows = (hasIPA ||
        _bundleIdentifier.length > 0) ? 1 : 0;
    if (indexPath.row >= firstRows) {
        if (![self hasAppDescription]) {
            return; // No description row: not tappable
        }
        [self pushNotesPageTitle:
                LCLocalized(@"Description")
            original:_descriptionTranslator
                .displayDescription
            translated:nil];
        return;
    }
    BOOL bundleRow = !hasIPA;
    if (bundleRow) {
        [self copyText:_bundleIdentifier];
    } else {
        LCSourceVersion *target = [self latestDownloadableVersion];
        LCUpdaterSourceDisplayIdentity *identity =
            LCUpdaterDisplayIdentityForResolutionSource(_resolution.targetSource, _displayMap);
        NSString *context = [NSString stringWithFormat:@"%@ · %@",
                             target.displayVersion ?: @"", identity.wideDisplayName ?: @""];
        [self copyText:target.downloadURL.absoluteString context:context];
    }
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    (void)point;
    if ([self sectionKindAtIndex:indexPath.section] != LCUpdaterVersionsSectionVersions ||
        indexPath.row < 0 ||
        indexPath.row >= [self visibleVersionCount]) {
        return nil;
    }
    NSInteger contextVersionIndex =
        [self versionIndexForDisplayRow:indexPath.row];
    if (contextVersionIndex < 0 ||
        contextVersionIndex >= (NSInteger)_versions.count) {
        return nil;
    }
    LCSourceVersion *version =
        _versions[(NSUInteger)contextVersionIndex];
    LCUpdaterTargetResolution *rowResolution =
        [self rowResolutionForVersion:version];
    if (!rowResolution.hasAllowedDownload && !_bundleIdentifier.length) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    NSString *bundleIdentifier = _bundleIdentifier;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *capturedMap = _displayMap;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                   previewProvider:nil
                                                    actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        (void)suggestedActions;
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
        if (rowResolution.hasAllowedDownload) {
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForVersion(version, capturedMap);
            NSString *context = [NSString stringWithFormat:@"%@ · %@",
                                 version.displayVersion ?: @"", identity.wideDisplayName ?: @""];
            [actions addObject:[UIAction actionWithTitle:LCLocalized(@"Copy IPA Link")
                                                   image:[UIImage systemImageNamed:@"link"]
                                              identifier:nil
                                                 handler:^(__unused UIAction *action) {
                [weakSelf copyText:version.downloadURL.absoluteString context:context];
            }]];
        }
        if (bundleIdentifier.length) {
            [actions addObject:[UIAction actionWithTitle:LCLocalized(@"Copy bundle ID")
                                                   image:[UIImage systemImageNamed:@"doc.on.doc"]
                                              identifier:nil
                                                 handler:^(__unused UIAction *action) {
                [weakSelf copyText:bundleIdentifier];
            }]];
        }
        return [UIMenu menuWithTitle:@"" children:actions];
    }];
}
@end

