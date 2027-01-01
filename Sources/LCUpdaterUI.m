// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"
#import <ImageIO/ImageIO.h>
#import <sys/utsname.h>



// Forward declarations: both helpers are called from pages defined
// earlier in this file than their definitions (LCUpdaterPushChoice
// needs LCUpdaterChoiceViewController, declared further down).
void LCUpdaterPushChoiceSelected(UIViewController *host, NSString *title,
                                        NSArray<NSString *> *options,
                                        NSInteger selectedIndex,
                                        void (^onSelect)(NSInteger index));
void LCUpdaterPushChoice(UIViewController *host, NSString *title,
                                NSArray<NSString *> *options,
                                void (^onSelect)(NSInteger index));
void LCUpdaterArmWaitingAlert(UIViewController *alert);
UIViewController *LCUpdaterMakeWaitingCard(NSString *title, NSString *message);
BOOL LCUpdaterBeginWaitingOperation(NSString *key, id alert);
void LCUpdaterEndWaitingOperation(id alert);
BOOL LCUpdaterOperationGuardBusy(NSString *key);
void LCUpdaterPresentWaitingAlert(UIViewController *host,
                                         UIViewController *alert,
                                         void (^start)(void),
                                         void (^onFailure)(void));
UIViewController *LCUpdaterPresentableHost(UIViewController *host);
void LCUpdaterPresentResult(UIViewController *host,
                                   UIViewController *result);
void LCUpdaterPresentResultWithHandlers(UIViewController *host,
                                               UIViewController *result,
                                               void (^onPresented)(void),
                                               void (^onDrop)(void));
void LCUpdaterPushChoiceWhenFree(UIViewController *host,
                                        NSString *title,
                                        NSArray<NSString *> *options,
                                        void (^onSelect)(NSInteger index));
// Defined with the Tweaks page below; Settings diagnostics counts
// every tweak on disk through it.


/// Keep the compact card sheets opaque. On iOS 26.1+, a small
/// page-sheet detent otherwise gets the system's Liquid Glass
/// material, which washes the card out in Dark Mode and lets the
/// page behind show through even though the card view itself has
/// an opaque grouped-background color. Replace that material with
/// a solid UIColorEffect in the same color. Resolved dynamically:
/// older systems keep the existing opaque view background, and the
/// dylib still builds against older SDKs. Call after the sheet's
/// detents are assigned so per-detent effects are covered too.
void LCUpdaterForceRedrawView(UIView *view);
@interface LCUpdaterObserverTokenHolder : NSObject
@property (nonatomic, strong) id token;
@end
@implementation LCUpdaterObserverTokenHolder
- (void)dealloc { if (_token) { [[NSNotificationCenter defaultCenter] removeObserver:_token]; } }
@end
void LCUpdaterApplySolidSheetBackground(UIViewController *controller) {
    if (!controller) {
        return;
    }
    UIColor *background = LCUpdaterPaperColor();
    if (controller.isViewLoaded) {
        controller.view.backgroundColor = background;
        controller.view.opaque = YES;
        LCUpdaterForceRedrawView(controller.view);
    }
    // Returning from background ghosted sheet text over the
    // page behind; redraw on foreground (once per sheet).
    static const void *kForegroundRedrawKey = &kForegroundRedrawKey;
    if (!objc_getAssociatedObject(controller, kForegroundRedrawKey)) {
        __weak UIViewController *weakController = controller;
        id token = [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationWillEnterForegroundNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(__unused NSNotification *note) {
                        UIViewController *strong = weakController;
                        if (strong.isViewLoaded) {
                            strong.view.backgroundColor =
                                LCUpdaterPaperColor();
                            strong.view.opaque = YES;
                            LCUpdaterForceRedrawView(strong.view);
                        }
                    }];
        LCUpdaterObserverTokenHolder *holder = [[LCUpdaterObserverTokenHolder alloc] init];
        holder.token = token;
        objc_setAssociatedObject(controller, kForegroundRedrawKey,
                                 holder, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UISheetPresentationController *sheet =
        controller.sheetPresentationController;
    if (!sheet) {
        return;
    }
    Class colorEffectClass = NSClassFromString(@"UIColorEffect");
    SEL factory = NSSelectorFromString(@"effectWithColor:");
    SEL setter = NSSelectorFromString(@"setBackgroundEffect:");
    if (!colorEffectClass ||
        ![colorEffectClass respondsToSelector:factory]) {
        return;
    }
    id (^makeEffect)(void) = ^id {
        return ((id (*)(id, SEL, id))objc_msgSend)(
            (id)colorEffectClass, factory, background);
    };
    if ([sheet respondsToSelector:setter]) {
        id effect = makeEffect();
        if (effect) {
            ((void (*)(id, SEL, id))objc_msgSend)(sheet, setter, effect);
        }
    }
    for (id detent in sheet.detents) {
        if ([detent respondsToSelector:setter]) {
            id effect = makeEffect();
            if (effect) {
                ((void (*)(id, SEL, id))objc_msgSend)(detent, setter, effect);
            }
        }
    }
}


/// Card-sheet replacement for every remaining system alert
/// (Restart Required, errors, confirms, text input): same call-site
/// API as UIAlertController/UIAlertAction via the macros below, so
/// all 64 alert sites render in the unified card style (solid
/// background, radius 28, small side-by-side buttons) instead of
/// the system alert's giant stacked rows. Semantics preserved:
/// modal-in-presentation (no swipe bypass), handler runs after
/// dismissal, cancel/destructive/preferred styling, text fields.
NSString *LCUpdaterEntryModeLabel(LCUpdaterEntryMode mode) {
    if (mode ==
        LCUpdaterEntryModeSourcesOverlayHideTweaks) {
        return LCLocalized(
            @"Sources Overlay + Hide Tweaks");
    }
    return LCLocalized(@"Sources Overlay");
}

@implementation LCUpdaterCardAction
+ (instancetype)actionWithTitle:(NSString *)title
                          style:(UIAlertActionStyle)style
                        handler:(void (^)(LCUpdaterCardAction *))handler {
    LCUpdaterCardAction *action = [[self alloc] init];
    action.title = title;
    action.style = style;
    action.enabled = YES;
    action.handler = handler;
    return action;
}
@end

CGFloat LCUpdaterCardBottomInset(UIView *view) {
    if (@available(iOS 26.0, *)) {
        return 0;
    }
    return view.safeAreaInsets.bottom;
}
NSLayoutYAxisAnchor *LCUpdaterCardBottomAnchor(UIView *view) {
    if (@available(iOS 26.0, *)) {
        return view.bottomAnchor;
    }
    return view.safeAreaLayoutGuide.bottomAnchor;
}
/// Download progress card height cap (pre-scale points).
/// One constant for the preferredContentSize cap and both
/// detent resolvers: they previously read 260/260/320, and
/// the 320 could never take effect under the 260 content
/// cap (route-D r2 m4). Value is the settled 260 — this
/// unification changes no effective size.
static const CGFloat kLCDownloadCardMaxHeight = 260;
// LCUpdaterSanitizedCardHeight lives in
// LCUpdaterCardHeightPolicy (host-tested, route-E r2 M2).
void LCUpdaterLogCardFit(NSString *name, CGFloat detent,
                         CGFloat content, UIView *view) {
    LCLogDebug(@"CardFit %@ detent=%.0f content=%.0f "
                 @"safeBottom=%.0f bottomInset=%.0f viewH=%.0f",
                 name, detent, content,
                 view.safeAreaInsets.bottom,
                 LCUpdaterCardBottomInset(view),
                 CGRectGetHeight(view.bounds));
}
/// Explicit height floor from the view's own height
/// constraints (>= or == constant), 0 when none.
static CGFloat LCUpdaterExplicitHeight(UIView *view) {
    CGFloat floor = 0;
    for (NSLayoutConstraint *constraint in view.constraints) {
        if (constraint.firstItem == view &&
            constraint.firstAttribute ==
                NSLayoutAttributeHeight &&
            !constraint.secondItem &&
            constraint.relation !=
                NSLayoutRelationLessThanOrEqual) {
            floor = MAX(floor, constraint.constant);
        }
    }
    return floor;
}
/// Intrinsic height of one row, ignoring every constraint
/// outside the row itself. Frame/fitting measures lied on
/// device for scroll-pinned stacks (Restart Required and
/// the IPA prompt, Hui 2026-12-28 screenshots): the stack
/// is pinned top+bottom to the scroll content guide, so
/// in the first tall layout pass its frame stretched to
/// the scroll height, the fitting cache locked that huge
/// total in, and the detent stayed near full-screen with
/// the buttons behind the keyboard. sizeThatFits: reads
/// text/font only and cannot be pulled by the stack.
static CGFloat LCUpdaterRowIntrinsicHeight(UIView *row,
                                           CGFloat width) {
    CGFloat explicit = LCUpdaterExplicitHeight(row);
    if ([row isKindOfClass:[UITextView class]] &&
        CGRectGetHeight(row.bounds) > 0) {
        // Scrollable notes: height is constraint-driven;
        // fitting returns the full text height instead.
        return MAX(explicit, CGRectGetHeight(row.bounds));
    }
    if ([row isKindOfClass:[UIStackView class]]) {
        UIStackView *stack = (UIStackView *)row;
        CGFloat total = 0;
        UIView *previous = nil;
        for (UIView *child in stack.arrangedSubviews) {
            if (child.hidden) { continue; }
            CGFloat childHeight =
                LCUpdaterRowIntrinsicHeight(child, width);
            childHeight = LCUpdaterSanitizedCardHeight(
                childHeight, 0);
            if (stack.axis ==
                UILayoutConstraintAxisHorizontal) {
                total = MAX(total, childHeight);
            } else {
                if (previous) {
                    // No custom spacing set reads back as
                    // UIStackViewSpacingUseDefault (FLT_MAX),
                    // not stack.spacing: adding it made every
                    // CardAlert/Download total FLT_MAX and the
                    // detent clamped to full-screen (device
                    // log CardFit detent=FLT_MAX, 2026-12-28).
                    CGFloat spacing = [stack
                        customSpacingAfterView:previous];
                    total += spacing ==
                            UIStackViewSpacingUseDefault
                        ? stack.spacing
                        : LCUpdaterSanitizedCardHeight(
                              spacing, stack.spacing);
                }
                total += childHeight;
            }
            previous = child;
        }
        return LCUpdaterSanitizedCardHeight(
            MAX(explicit, total), explicit);
    }
    if ([row isKindOfClass:[UILabel class]] ||
        [row isKindOfClass:[UITextField class]] ||
        [row isKindOfClass:[UIButton class]] ||
        [row isKindOfClass:[UISegmentedControl class]] ||
        [row isKindOfClass:[UIActivityIndicatorView class]] ||
        [row isKindOfClass:[UIImageView class]]) {
        CGFloat fitting = ceil([row sizeThatFits:
            CGSizeMake(width, CGFLOAT_MAX)].height);
        return LCUpdaterSanitizedCardHeight(
            MAX(explicit, fitting), explicit);
    }
    // Plain container row (icon row, input card, buy row):
    // tallest subview plus its top/bottom pin constants.
    CGFloat total = explicit;
    for (UIView *sub in row.subviews) {
        if (sub.hidden) { continue; }
        CGFloat padding = 0;
        for (NSLayoutConstraint *constraint
             in row.constraints) {
            if (constraint.firstItem == sub &&
                constraint.secondItem == row &&
                constraint.firstAttribute ==
                    NSLayoutAttributeTop) {
                padding += constraint.constant;
            } else if (constraint.firstItem == sub &&
                constraint.secondItem == row &&
                constraint.firstAttribute ==
                    NSLayoutAttributeBottom) {
                padding -= constraint.constant;
            }
        }
        total = MAX(total, padding +
            LCUpdaterRowIntrinsicHeight(sub, width));
    }
    if (total > 0) {
        return LCUpdaterSanitizedCardHeight(total, explicit);
    }
    CGSize intrinsic = row.intrinsicContentSize;
    if (intrinsic.height > 0 &&
        intrinsic.height != UIViewNoIntrinsicMetric) {
        return LCUpdaterSanitizedCardHeight(
            ceil(intrinsic.height), explicit);
    }
    return LCUpdaterSanitizedCardHeight(
        ceil([row systemLayoutSizeFittingSize:
            CGSizeMake(width, UILayoutFittingCompressedSize.height)
            withHorizontalFittingPriority:UILayoutPriorityRequired
            verticalFittingPriority:UILayoutPriorityFittingSizeLevel]
            .height),
        explicit);
}
CGFloat LCUpdaterStackContentHeight(UIStackView *stack, CGFloat width) {
    return LCUpdaterSanitizedCardHeight(
        ceil(LCUpdaterRowIntrinsicHeight(stack, width)), 0);
}

void LCUpdaterLogDetentResolve(NSString *name, CGFloat height,
                               CGFloat maximum) {
    LCLogDebug(@"CardFitResolve %@ height=%.0f max=%.0f",
                 name, height, maximum);
}
CGFloat LCUpdaterStackFrameHeight(UIStackView *stack, CGFloat width) {
    // Frame height is NOT ground truth for scroll-pinned
    // stacks: pinned top+bottom to the content guide, the
    // frame stretches to the scroll height in a tall first
    // layout pass and the fitting cache locked it in
    // (Restart Required / IPA prompt near full-screen,
    // Hui 2026-12-28). Intrinsic measure only.
    return LCUpdaterStackContentHeight(stack, width);
}
CGFloat LCUpdaterStackNaturalHeight(UIViewController *controller,
                                    UIStackView *stack,
                                    CGFloat width,
                                    CGFloat chromeHeight,
                                    BOOL *remeasuring) {
    CGFloat frameHeight = CGRectGetHeight(stack.bounds);
    if (frameHeight <= 0) {
        return LCUpdaterStackContentHeight(stack, width);
    }
    CGFloat viewHeight = CGRectGetHeight(controller.view.bounds);
    // Slack below the stack: the ceiling never engaged,
    // so the frame height is the natural height. The
    // stack top anchors at safe-top + 12, so safeTop is
    // part of the ceiling arithmetic: leaving it out
    // mistook up to safeTop of compression for slack
    // and cached the squeezed height (batch5 MINOR-4).
    CGFloat effectiveChrome = chromeHeight +
        controller.view.safeAreaInsets.top;
    if (effectiveChrome + frameHeight < viewHeight - 1 ||
        !remeasuring || *remeasuring) {
        return ceil(frameHeight);
    }
    // Filling the view: natural fit and compressed fit
    // look identical. Grow the frame so the ceiling drops
    // away, force layout, re-read, restore. Synchronous on
    // the main thread, so nothing renders at the tall size.
    // iOS 26 anchors the ceiling to the view bottom, so
    // growing the height alone drops it. iOS <26 anchors
    // to the safe-area guide: growing the height alone
    // just grows safeAreaInsets.bottom by the same amount
    // and the guide bottom never moves in view
    // coordinates (batch5 MAJOR M-1) — the re-read stayed
    // compressed and the cache locked it. Shifting the
    // origin up by the same 4000 makes the view cover the
    // whole window safe area, so the guide expands to the
    // full safe height and the ceiling drops with it.
    // (Not done on iOS 26: there the safe-top anchor would
    // chase the origin up and eat the height gain.)
    CGRect savedFrame = controller.view.frame;
    CGFloat tallHeight = CGRectGetHeight(savedFrame) + 4000;
    CGFloat tallOriginY = CGRectGetMinY(savedFrame);
    if (@available(iOS 26.0, *)) {
    } else {
        tallOriginY -= 4000;
    }
    CGFloat naturalHeight = ceil(frameHeight);
    *remeasuring = YES;
    @try {
        @try {
            controller.view.frame = CGRectMake(
                CGRectGetMinX(savedFrame), tallOriginY,
                CGRectGetWidth(savedFrame), tallHeight);
            [controller.view layoutIfNeeded];
            naturalHeight = ceil(CGRectGetHeight(stack.bounds));
        } @finally {
            controller.view.frame = savedFrame;
        }
        // Restoring a constrained card can re-enter viewDidLayoutSubviews
        // synchronously, before the caller has cached the measured height.
        [controller.view layoutIfNeeded];
    } @finally {
        *remeasuring = NO;
    }
    return MAX(naturalHeight, ceil(frameHeight));
}

/// Content key for the card fitting caches below: width
/// + Dynamic Type category + every label/button text
/// (length+hash, never the full string), font size and
/// hidden flag in the measured stacks.
/// viewDidLayoutSubviews runs on keyboard frames, detent
/// changes and label updates; re-measuring an unchanged
/// stack with systemLayoutSizeFittingSize: (full text
/// layout) each pass was pure main-thread cost. The old
/// key embedded full texts — a long message was copied
/// into the key on every layout pass, and the text
/// field's live text changed the key per keystroke,
/// refitting the whole card while typing even though a
/// single-line field's height never depends on its text.
static void LCUpdaterAppendFittingKey(UIView *view,
                                      NSMutableString *key) {
    [key appendFormat:@"%d|", view.hidden ? 1 : 0];
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel *label = (UILabel *)view;
        NSString *text =
            label.attributedText.string ?: label.text ?: @"";
        [key appendFormat:@"%.1f|%lu:%lu|",
             label.font.pointSize,
             (unsigned long)text.length,
             (unsigned long)text.hash];
    } else if ([view isKindOfClass:[UIButton class]]) {
        UIButton *button = (UIButton *)view;
        NSString *title = button.configuration.title ?:
            [button titleForState:UIControlStateNormal] ?: @"";
        [key appendFormat:@"%.1f|%lu:%lu|",
             button.titleLabel.font.pointSize,
             (unsigned long)title.length,
             (unsigned long)title.hash];
    } else if ([view isKindOfClass:[UITextField class]]) {
        UITextField *field = (UITextField *)view;
        // Font only: field height is fixed (>=44) and
        // single-line; text/placeholder never change it.
        [key appendFormat:@"%.1f|", field.font.pointSize];
    }
    for (UIView *sub in view.subviews) {
        LCUpdaterAppendFittingKey(sub, key);
    }
    [key appendString:@";"];
}
NSString *LCUpdaterFittingCacheKey(
        NSArray *roots, CGFloat width,
        UITraitCollection *traits) {
    NSMutableString *key = [NSMutableString
        stringWithFormat:@"%.1f|%@|", width,
        traits.preferredContentSizeCategory ?: @""];
    for (id root in roots) {
        if ([root isKindOfClass:[UIView class]]) {
            LCUpdaterAppendFittingKey(root, key);
        }
        [key appendString:@"#"];
    }
    return key;
}

@interface LCUpdaterCardAlertController () <UITextFieldDelegate>
/// Install the fit detent at presentation time (after the
/// pre-measure layout), like Confirm/Unlock/Waiting: setting
/// detents in viewDidLoad left every CardAlert at the large
/// detent on device (Restart/Unable to Delete/Clear All/
/// IPA prompt all near full-screen, Hui 2026-12-28), while
/// the present-time pattern fits content on sibling cards.
- (void)lc_prepareSheetDetentWithPresenterBottomInset:(CGFloat)inset;
@end
@implementation LCUpdaterCardAlertController {
    NSMutableArray<LCUpdaterCardAction *> *_actions;
    NSMutableArray<UITextField *> *_textFields;
    NSMutableArray<UIButton *> *_buttons;
    UIStackView *_buttonsStack;
    UIStackView *_contentStack;
    BOOL _resolved;
    BOOL _didFocusTextField;
    NSLayoutConstraint *_buttonsBottom;
    NSLayoutConstraint *_buttonsKeyboardBottom;
    NSString *_fittingCacheKey;
    CGFloat _fittingCacheTotal;
    CGFloat _fitHeight;
    BOOL _didAppear;
}
+ (instancetype)alertControllerWithTitle:(NSString *)title
                                 message:(NSString *)message
                          preferredStyle:(UIAlertControllerStyle)style {
    LCUpdaterCardAlertController *alert = [[self alloc] init];
    alert.title = title;
    alert.message = message;
    alert.modalPresentationStyle = UIModalPresentationPageSheet;
    alert.modalInPresentation = YES;
    return alert;
}
- (NSArray<LCUpdaterCardAction *> *)actions { return _actions ?: @[]; }
- (NSArray<UITextField *> *)textFields { return _textFields; }
- (void)addAction:(LCUpdaterCardAction *)action {
    if (!_actions) { _actions = [NSMutableArray array]; }
    if (action) { [_actions addObject:action]; }
}
- (void)addTextFieldWithConfigurationHandler:(void (^)(UITextField *))handler {
    if (!_textFields) { _textFields = [NSMutableArray array]; }
    UITextField *field = [[UITextField alloc] init];
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.backgroundColor = LCUpdaterSurfaceColor();
    field.layer.cornerRadius = 12;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
    field.leftViewMode = UITextFieldViewModeAlways;
    field.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    field.adjustsFontForContentSizeCategory = YES;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    field.returnKeyType = UIReturnKeySearch;
    field.delegate = self;
    if (handler) { handler(field); }
    // Handler may restyle but never strand the field
    // without a return action (Hui 2026-12-28: Search
    // sheet had no visible button / search key).
    if (!field.delegate) { field.delegate = self; }
    [_textFields addObject:field];
}
- (UIButton *)buttonForAction:(LCUpdaterCardAction *)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    BOOL primary = action == self.preferredAction ||
        (self.actions.count <= 2 &&
         action.style != UIAlertActionStyleCancel);
    UIButtonConfiguration *config;
    if (action.style == UIAlertActionStyleDestructive) {
        config = [UIButtonConfiguration filledButtonConfiguration];
        config.baseBackgroundColor =
            LCUpdaterWarningBadgeFillColor();
        config.baseForegroundColor = LCUpdaterDangerColor();
    } else if (primary) {
        config = [UIButtonConfiguration filledButtonConfiguration];
        config.baseBackgroundColor = LCUpdaterAccentFillColor();
        config.baseForegroundColor = LCUpdaterAccentColor();
    } else {
        config = [UIButtonConfiguration filledButtonConfiguration];
        config.baseBackgroundColor = LCUpdaterNeutralFillColor();
        config.baseForegroundColor = LCUpdaterInkColor();
    }
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.background.cornerRadius = 14;
    config.titleLineBreakMode = NSLineBreakByClipping;
    config.title = action.title;
    button.configuration = config;
    button.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByClipping;
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.7;
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.enabled = action.enabled;
    button.accessibilityLabel = action.title;
    [button addTarget:self action:@selector(actionTapped:)
     forControlEvents:UIControlEventTouchUpInside];
    button.tag = [self.actions indexOfObject:action];
    return button;
}
- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    LCUpdaterCardAction *target = self.preferredAction;
    if (!target) {
        for (LCUpdaterCardAction *action in self.actions) {
            if (action.style != UIAlertActionStyleCancel &&
                action.enabled) { target = action; break; }
        }
    }
    if (target && _buttons.count) {
        NSUInteger index = [self.actions indexOfObject:target];
        if (index < _buttons.count) {
            [self actionTapped:_buttons[index]];
            return NO;
        }
    }
    [textField resignFirstResponder];
    return NO;
}
- (void)actionTapped:(UIButton *)button {
    if (_resolved || button.tag >= (NSInteger)self.actions.count) {
        return;
    }
    _resolved = YES;
    LCUpdaterCardAction *action = self.actions[button.tag];
    void (^handler)(LCUpdaterCardAction *) = action.handler;
    [self.view endEditing:YES];
    __block BOOL finished = NO;
    void (^finish)(void) = ^{
        if (finished) {
            return;
        }
        finished = YES;
        if (handler) { handler(action); }
        // Break alert -> actions -> handler -> alert cycles
        // (text-input handlers capture the alert to read fields);
        // otherwise every such alert leaks, secret field included.
        for (LCUpdaterCardAction *each in self->_actions) {
            each.handler = nil;
        }
        self->_actions = nil;
        self->_textFields = nil;
        self->_buttons = nil;
        self->_buttonsStack = nil;
    };
    if (!self.presentingViewController && !self.isBeingPresented) {
        // Dismissing a controller that is not presented may
        // never call its completion: run the handler directly
        // instead of losing the action (and leaking the cycle).
        finish();
        return;
    }
    [self dismissViewControllerAnimated:YES completion:finish];
    // Dismissal-completion fallback: presentation cancelled
    // mid-flight, presenter dismissing itself, or a second
    // dismissal already in progress can drop the completion
    // entirely — handler never ran and the alert->handler
    // cycle leaked. The once-guard makes the timer a no-op
    // after a normal dismissal (~0.35s).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), finish);
}
/// Break the alert -> actions -> handler -> alert cycle
/// without running any handler: a dropped presentation
/// (busy/host-gone/deadline) never reaches actionTapped's
/// finish, so text-field handlers capturing the alert
/// leaked it (secret field included) forever.
- (void)lc_discardWithoutResolving {
    if (_resolved) {
        return;
    }
    _resolved = YES;
    for (LCUpdaterCardAction *each in _actions) {
        each.handler = nil;
    }
    _actions = nil;
    // Text fields/buttons stay: they hold no cycle back to
    // the alert, and a drop callback may still read a field.
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.view.backgroundColor = LCUpdaterPaperColor();
    NSMutableArray<UIView *> *rows = [NSMutableArray array];
    if (self.title.length) {
        UILabel *title = [[UILabel alloc] init];
        title.translatesAutoresizingMaskIntoConstraints = NO;
        title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        title.textColor = LCUpdaterInkColor();
        title.numberOfLines = 0;
        title.adjustsFontForContentSizeCategory = YES;
        title.text = self.title;
        title.accessibilityTraits = UIAccessibilityTraitHeader;
        [rows addObject:title];
    }
    if (self.message.length) {
        UILabel *message = [[UILabel alloc] init];
        message.translatesAutoresizingMaskIntoConstraints = NO;
        message.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        message.textColor = LCUpdaterSecondaryTextColor();
        message.numberOfLines = 0;
        message.adjustsFontForContentSizeCategory = YES;
        message.text = self.message;
        [rows addObject:message];
    }
    for (UITextField *field in _textFields ?: @[]) {
        [field.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        [rows addObject:field];
    }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    // Rows hug intrinsic height: a taller detent leaves
    // blank below the content, never inside a label.
    for (UIView *row in rows) {
        [row setContentHuggingPriority:UILayoutPriorityRequired
                               forAxis:UILayoutConstraintAxisVertical];
    }
    _contentStack = stack;
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    LCUpdaterHideScrollEdgeEffects(scroll);
    [scroll addSubview:stack];
    [self.view addSubview:scroll];

    _buttons = [NSMutableArray array];
    for (LCUpdaterCardAction *action in self.actions) {
        [_buttons addObject:[self buttonForAction:action]];
    }
    if (_buttons.count == 0) {
        LCUpdaterCardAction *ok = [LCUpdaterCardAction
            actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil];
        [self addAction:ok];
        [_buttons addObject:[self buttonForAction:ok]];
    }
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:_buttons];
    _buttonsStack = buttons;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    buttons.spacing = 8;
    if (_buttons.count <= 2) {
        buttons.axis = UILayoutConstraintAxisHorizontal;
        buttons.distribution = UIStackViewDistributionFillEqually;
    } else {
        buttons.axis = UILayoutConstraintAxisVertical;
    }
    [self.view addSubview:buttons];
    NSLayoutConstraint *scrollHug = [scroll.heightAnchor
        constraintEqualToAnchor:stack.heightAnchor];
    scrollHug.priority = UILayoutPriorityDefaultHigh;
    scrollHug.active = YES;
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    // Action row capped at 340 and centered (wide sheets / iPad
    // no longer stretch buttons edge to edge); the 750-priority
    // preferred width still fills safe-32 on narrow screens, so
    // margins stay >= 16 and <=2 buttons share the row equally
    // (FillEqually above), >2 stack at the same capped width.
    NSLayoutConstraint *buttonsPreferredWidth = [buttons.widthAnchor
        constraintEqualToAnchor:safe.widthAnchor constant:-32];
    buttonsPreferredWidth.priority = UILayoutPriorityDefaultHigh;
    // Rest anchor + keyboard anchor, toggled by the
    // keyboard handler so the clamp there applies on
    // every OS (route-D m4). iOS 26 floating sheet rests
    // at the view bottom (the keyboard guide rests at the
    // safe-area bottom, 34pt higher, leaving blank under
    // the buttons); older sheets rest at the safe-area
    // bottom, where the keyboard guide also rests.
    if (@available(iOS 26.0, *)) {
        _buttonsBottom = [buttons.bottomAnchor
            constraintEqualToAnchor:self.view.bottomAnchor
                           constant:-12];
    } else {
        _buttonsBottom = [buttons.bottomAnchor
            constraintEqualToAnchor:safe.bottomAnchor
                           constant:-12];
    }
    _buttonsKeyboardBottom = [buttons.bottomAnchor
        constraintEqualToAnchor:
            self.view.keyboardLayoutGuide.topAnchor
                       constant:-12];
    _buttonsKeyboardBottom.priority =
        UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [scroll.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-12],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
        [buttons.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [buttons.widthAnchor constraintLessThanOrEqualToConstant:340],
        [buttons.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16],
        [buttons.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16],
        buttonsPreferredWidth,
        _buttonsBottom,
    ]];
    for (UIButton *button in _buttons) {
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:LCScaledValue(48)].active = YES;
    }
    // Detents are installed at presentation time by
    // lc_prepareSheetDetent (see its declaration): every
    // sibling card that fits content does it there, after
    // the pre-measure layout at presenter width.
    // Pre-measure so the detent resolver's first read is
    // the content height, not the half-screen fallback
    // (which then had to shrink in). Layout remeasures at
    // the real width/safe inset and invalidates if off.
    CGFloat preWidth = CGRectGetWidth(self.view.bounds);
    if (preWidth > 0) {
        CGFloat buttonHeight = LCScaledValue(48);
        CGFloat buttonsHeight = _buttons.count <= 2
            ? buttonHeight
            : _buttons.count * buttonHeight +
                  (_buttons.count - 1) * 8;
        _fitHeight = 12 + LCUpdaterStackContentHeight(
                         _contentStack, preWidth - 32) +
            12 + buttonsHeight + 12;
        self.preferredContentSize =
            CGSizeMake(preWidth, _fitHeight);
    }
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(keyboardFrameChanged:)
            name:UIKeyboardWillChangeFrameNotification object:nil];
}
- (void)lc_prepareSheetDetentWithPresenterBottomInset:(CGFloat)inset {
    // Pre-measure ran unpresented (safe bottom 0): add the
    // presenter's bottom inset so the first detent already
    // includes the home-indicator area instead of squeezing
    // the buttons until a post-appear invalidate.
    CGFloat missing = inset - LCUpdaterCardBottomInset(self.view);
    if (missing > 0 && _fitHeight > 0) {
        _fitHeight += missing;
        self.preferredContentSize = CGSizeMake(
            CGRectGetWidth(self.view.bounds), _fitHeight);
    }
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    if (!self.sheetPresentationController) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    if (@available(iOS 16.0, *)) {
        self.sheetPresentationController.detents = @[
            [UISheetPresentationControllerDetent
                customDetentWithIdentifier:@"LCUpdaterCardAlertFit"
                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                    __strong typeof(weakSelf) strongSelf = weakSelf;
                    CGFloat height = strongSelf
                        ? strongSelf->_fitHeight : 0;
                    LCUpdaterLogDetentResolve(@"CardAlert", height,
                        context.maximumDetentValue);
                    return MIN(LCUpdaterSanitizedCardHeight(
                                   height, LCScaledValue(240)),
                               context.maximumDetentValue);
                }]];
        self.sheetPresentationController
            .selectedDetentIdentifier = @"LCUpdaterCardAlertFit";
    } else {
        self.sheetPresentationController.detents = @[
            UISheetPresentationControllerDetent.mediumDetent];
    }
    // modalInPresentation=YES: a grabber would promise a
    // swipe-to-dismiss the card then refuses.
    self.sheetPresentationController.prefersGrabberVisible = NO;
    self.sheetPresentationController.preferredCornerRadius = 26;
    LCUpdaterApplySolidSheetBackground(self);
}
- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }
- (void)keyboardFrameChanged:(NSNotification *)note {
    CGRect frame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect keyboardInView = [self.view convertRect:frame fromView:nil];
    // A floating keyboard beside the card (no x-overlap) or
    // one already below it must not move the buttons at all.
    BOOL overlapsHorizontally =
        CGRectGetMaxX(keyboardInView) > CGRectGetMinX(self.view.bounds) &&
        CGRectGetMinX(keyboardInView) < CGRectGetMaxX(self.view.bounds);
    CGFloat overlap = overlapsHorizontally
        ? MAX(0, CGRectGetMaxY(self.view.bounds) -
              keyboardInView.origin.y)
        : 0;
    // Clamp (route-D m4: this math used to be computed
    // and discarded): a keyboard taller than the card
    // would pull the button row above the card top and
    // break the scroll constraints. The row's bottom may
    // rise at most to safe-top + 12 (scroll top) + 12
    // (gap) + row height, i.e. the scroll view shrinks
    // to zero before the row leaves the card. Expressed
    // as a constant delta on the keyboard constraint:
    // -12 normally, higher when clamped.
    CGFloat buttonsHeight = CGRectGetHeight(_buttonsStack.bounds);
    if (buttonsHeight <= 0) {
        CGFloat rowHeight = LCScaledValue(48);
        buttonsHeight = _buttons.count <= 2 ? rowHeight
            : _buttons.count * rowHeight +
                  (_buttons.count - 1) * 8;
    }
    CGFloat keyboardTopY = overlapsHorizontally
        ? keyboardInView.origin.y
        : CGRectGetHeight(self.view.bounds);
    CGFloat desiredBottomY = keyboardTopY - 12;
    CGFloat minBottomY = self.view.safeAreaInsets.top +
        12 + 12 + buttonsHeight;
    CGFloat clampDelta = MAX(0, minBottomY - desiredBottomY);
    BOOL keyboardUp =
        overlap > self.view.safeAreaInsets.bottom;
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
    // Ride the keyboard's own animation, not a fixed
    // 0.25s: mismatched timing left the button row
    // lagging/overshooting the keyboard edge.
    NSTimeInterval duration =
        [note.userInfo[UIKeyboardAnimationDurationUserInfoKey]
            doubleValue];
    UIViewAnimationCurve curve =
        [note.userInfo[UIKeyboardAnimationCurveUserInfoKey]
            integerValue];
    [UIView animateWithDuration:duration > 0 ? duration : 0.25
                          delay:0
                        options:(UIViewAnimationOptions)
                            (curve << 16) |
                            UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        [self.view layoutIfNeeded];
    } completion:nil];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    for (NSUInteger i = 0; i < _buttons.count && i < self.actions.count; i++) {
        _buttons[i].enabled = self.actions[i].enabled;
    }
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0) { return; }
    NSString *fittingKey = [LCUpdaterFittingCacheKey(
        @[_contentStack ?: [NSNull null],
          _buttonsStack ?: [NSNull null]],
        width, self.traitCollection)
        stringByAppendingFormat:@"|safe%.1f",
            LCUpdaterCardBottomInset(self.view)];
    if ([fittingKey isEqualToString:_fittingCacheKey]) {
        _fitHeight = _fittingCacheTotal;
        if (fabs(self.preferredContentSize.height -
                 _fittingCacheTotal) > 1) {
            self.preferredContentSize =
                CGSizeMake(width, _fittingCacheTotal);
            // No invalidate before first appear: the detent
            // installed at presentation already resolves
            // _fitHeight; invalidating mid-presentation made
            // the sheet resize in from the top.
            if (_didAppear) {
                if (@available(iOS 16.0, *)) {
                    [self.sheetPresentationController
                        invalidateDetents];
                }
            }
        }
        return;
    }
    // Scroll view has no intrinsic height: measure the content
    // stack directly so long messages size the card (and scroll
    // only when the detent caps it).
    CGFloat contentHeight = LCUpdaterStackFrameHeight(
        _contentStack, width - 32);
    CGFloat buttonHeight = LCScaledValue(48);
    CGFloat buttonsHeight = _buttons.count <= 2 ? buttonHeight
        : _buttons.count * buttonHeight + (_buttons.count - 1) * 8;
    // Measure the action row intrinsically at its capped
    // width: a long title that wraps at 340 grows past the
    // fixed-height formula. Never read the stack frame:
    // bottom-pinned under a flexible scroll view, the frame
    // stretches in a tall pre-measure pass and inflated the
    // detent toward full-screen.
    if (_buttonsStack) {
        buttonsHeight = MAX(buttonsHeight,
            LCUpdaterRowIntrinsicHeight(
                _buttonsStack, MIN(340, width - 32)));
    }
    // + safe-area bottom: buttons anchor to the safe area,
    // whose bottom inset only exists once presented; the
    // pre-presentation measure (safe 0) otherwise cached a
    // total one home-indicator short and squeezed the card.
    // 16 top + content + 16 gap + buttons + 16 bottom +
    // safe-area bottom; no extra grabber allowance (the
    // 20/14/12 padding stack left visible blank, Hui
    // 2026-12-28).
    CGFloat total = 12 + contentHeight + 12 + buttonsHeight +
        12 + LCUpdaterCardBottomInset(self.view);
    _fittingCacheKey = fittingKey;
    _fittingCacheTotal = total;
    _fitHeight = total;
    if (fabs(self.preferredContentSize.height - total) > 1) {
        LCUpdaterLogCardFit(@"CardAlert", total,
                            contentHeight + buttonsHeight,
                            self.view);
        self.preferredContentSize = CGSizeMake(width, total);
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
    // Focus once, on first appearance only: re-appearing after
    // a covering sheet / picker must not steal first responder
    // back (reopening the keyboard the user had dismissed, or
    // yanking focus from the field they were editing).
    if (!_didFocusTextField && _textFields.count &&
        self.view.window) {
        _didFocusTextField = YES;
        [_textFields.firstObject becomeFirstResponder];
    }
}
@end
// Every alert call site below renders as the card sheet above.

BOOL LCUpdaterHostIsVisibleTop(UIViewController *host) {
    if (!host || !host.isViewLoaded || !host.view.window ||
        host.isBeingDismissed || host.isMovingFromParentViewController) {
        return NO;
    }
    // Walk the ancestor chain: at every container the child
    // on the path to host must be the visible one, and no
    // controller on the path may be covered by a modal.
    for (UIViewController *ancestor = host;
         ancestor;
         ancestor = ancestor.parentViewController) {
        if (ancestor.presentedViewController &&
            !ancestor.presentedViewController.isBeingDismissed) {
            return NO;
        }
        UIViewController *parent = ancestor.parentViewController;
        if ([parent isKindOfClass:[UINavigationController class]] &&
            ((UINavigationController *)parent).topViewController !=
                ancestor) {
            return NO;
        }
        if ([parent isKindOfClass:[UITabBarController class]] &&
            ((UITabBarController *)parent).selectedViewController !=
                ancestor) {
            return NO;
        }
    }
    // A navigation controller host is visible only through
    // its top page; a tab controller through its selection.
    if ([host isKindOfClass:[UINavigationController class]]) {
        return LCUpdaterHostIsVisibleTop(
            ((UINavigationController *)host).topViewController);
    }
    if ([host isKindOfClass:[UITabBarController class]]) {
        return LCUpdaterHostIsVisibleTop(
            ((UITabBarController *)host).selectedViewController);
    }
    return YES;
}

id<UIViewControllerTransitionCoordinator>
LCUpdaterHostTransitionCoordinator(UIViewController *host) {
    // Parent chain first (navigation/tab/container ancestors),
    // then the presenting chain above the root ancestor: a
    // sheet presentation/dismissal transition lives on the
    // presented/presenting controllers, not on the page.
    for (UIViewController *ancestor = host; ancestor;) {
        if (ancestor.transitionCoordinator) {
            return ancestor.transitionCoordinator;
        }
        if (ancestor.navigationController.transitionCoordinator) {
            return ancestor.navigationController
                .transitionCoordinator;
        }
        if (ancestor.tabBarController.transitionCoordinator) {
            return ancestor.tabBarController.transitionCoordinator;
        }
        UIViewController *next =
            ancestor.parentViewController ?:
                ancestor.presentingViewController;
        if (!next || next == ancestor) {
            break;
        }
        ancestor = next;
    }
    return nil;
}

/// Terminal-drop cleanup for a card alert that will never
/// present: clear its action handlers (see
/// lc_discardWithoutResolving). No-op for other controllers
/// and for an alert already presented/resolved.
static void LCUpdaterDiscardDroppedCardAlert(
        UIViewController *controller) {
    if ([controller isKindOfClass:
            [LCUpdaterCardAlertController class]] &&
        !controller.presentingViewController &&
        !controller.isBeingPresented) {
        [(LCUpdaterCardAlertController *)controller
            lc_discardWithoutResolving];
    }
}

/// Resolve a caller-supplied host to the controller that can actually
/// present right now: descend tab/navigation containers to their
/// visible page and follow the presented chain. Presenting from a
/// covered page (its view is out of the window hierarchy) silently
/// fails in UIKit, which used to drop confirm sheets / progress
/// alerts and leak the work chained to their presentation. Returns
/// nil when nothing in the chain is in a window.
UIViewController *LCUpdaterPresentableHost(UIViewController *host) {
    UIViewController *controller = host ?: LCUpdaterHostTopViewController();
    for (NSUInteger depth = 0; controller && depth < 16; depth++) {
        if (controller.presentedViewController &&
            !controller.presentedViewController.isBeingDismissed) {
            controller = controller.presentedViewController;
            continue;
        }
        if ([controller isKindOfClass:[UITabBarController class]]) {
            UIViewController *selected =
                ((UITabBarController *)controller).selectedViewController;
            if (!selected || selected == controller) { break; }
            controller = selected;
            continue;
        }
        if ([controller isKindOfClass:[UINavigationController class]]) {
            UIViewController *top =
                ((UINavigationController *)controller).topViewController;
            if (!top || top == controller) { break; }
            controller = top;
            continue;
        }
        if (!controller.isViewLoaded || !controller.view.window) {
            // Covered page: its container's visible page presents.
            UIViewController *parent = controller.tabBarController ?:
                controller.navigationController ?:
                controller.presentingViewController;
            if (parent && parent != controller) {
                controller = parent;
                continue;
            }
        }
        break;
    }
    if (!controller.isViewLoaded || !controller.view.window ||
        controller.isBeingDismissed) {
        return nil;
    }
    // Native mode: present from the native container, not the
    // leaf page. Leaf pages define their own presentation
    // context (for search) and sit below the segmented row, so
    // a page sheet's background showed the host page behind
    // (Apps) around/through the leaf. The container is the
    // full Update page; as presentation context the sheet
    // background is Update. A sheet already up was descended
    // into above and has no native ancestor, so sheet-on-sheet
    // and busy/transient detection are unchanged.
    for (UIViewController *ancestor = controller; ancestor;
         ancestor = ancestor.parentViewController) {
        if ([ancestor.restorationIdentifier
                isEqualToString:@"LCUpdaterNativeTab"]) {
            ancestor.definesPresentationContext = YES;
            return ancestor;
        }
    }
    return controller;
}

/// System controllers that own the screen transiently:
/// presenting on one loses the new sheet when it is
/// dismissed (its whole presented stack goes with it), and
/// stacking over one buries the answer the user is giving
/// it. One list shared by the presentation-busy verdict
/// and the toast blocked-host check, so the two cannot
/// drift apart again (the busy list used to miss every
/// system class the toast list had). Resolved by name:
/// UIAlertController is macro-replaced by the card alert
/// in this file, and the picker/preview/compose classes
/// are not linked by every host.
static BOOL LCUpdaterPresenterIsSystemTransient(
        UIViewController *presenter) {
    if (!presenter) {
        return NO;
    }
    static NSArray<Class> *systemClasses;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<Class> *classes = [NSMutableArray array];
        for (NSString *name in @[
                 @"UIDocumentPickerViewController",
                 @"UIImagePickerController",
                 @"UIActivityViewController",
                 @"UIAlertController",
                 @"PHPickerViewController",
                 @"SFSafariViewController",
                 @"QLPreviewController",
                 @"CNContactPickerViewController",
                 @"MFMailComposeViewController",
                 @"MFMessageComposeViewController"]) {
            Class cls = NSClassFromString(name);
            if (cls) {
                [classes addObject:cls];
            }
        }
        systemClasses = classes;
    });
    for (Class cls in systemClasses) {
        if ([presenter isKindOfClass:cls]) {
            return YES;
        }
    }
    return NO;
}

/// Transient cards (waiting / download / confirm / card
/// alert / unlock / onboarding) and system alert/picker/
/// activity controllers: presenting on one loses the
/// new sheet when the card is cancelled, times out, or is
/// dismissed by its own completion — and stacking a result /
/// confirm / waiting / download card over one the user is
/// mid-answer on (unlock code, onboarding step, alert text
/// field) buries that answer. Every presenter treats them as
/// busy and retries / queues instead.
BOOL LCUpdaterPresenterIsTransientCard(
        UIViewController *presenter) {
    return [presenter isKindOfClass:
                [LCUpdaterCardAlertController class]] ||
        [presenter isKindOfClass:
                NSClassFromString(@"LCUpdaterWaitingViewController")] ||
        [presenter isKindOfClass:
            [LCUpdaterDownloadProgressViewController class]] ||
        [presenter isKindOfClass:
            [LCUpdaterConfirmInstallViewController class]] ||
        [presenter isKindOfClass:NSClassFromString(
            @"LCUpdaterUnlockViewController")] ||
        [presenter isKindOfClass:
            [LCUpdaterOnboardingViewController class]] ||
        LCUpdaterPresenterIsSystemTransient(presenter);
}

/// The one busy verdict every presenter shares (see the
/// internal header). Transition lookup walks the host and
/// presenter ancestor/presenting chains, so a sheet or
/// container transition above the page counts too.
BOOL LCUpdaterPresentationBusy(UIViewController *host,
                               UIViewController *presenter) {
    if (!presenter || LCUpdaterPresenterIsTransientCard(presenter) ||
        presenter.presentedViewController != nil ||
        presenter.isBeingPresented || presenter.isBeingDismissed ||
        !presenter.isViewLoaded || !presenter.view.window) {
        return YES;
    }
    if (UIApplication.sharedApplication.applicationState !=
            UIApplicationStateActive) {
        return YES;
    }
    return LCUpdaterHostTransitionCoordinator(host) != nil ||
        LCUpdaterHostTransitionCoordinator(presenter) != nil;
}

/// Host page covered inside its own container: pushed over in
/// its navigation stack, or an unselected tab. Resolving the
/// presentable host from such a page lands on the covering
/// page, which is not where the caller asked to present.
static BOOL LCUpdaterHostIsCoveredByContainer(
        UIViewController *host) {
    for (UIViewController *ancestor = host; ancestor;
         ancestor = ancestor.parentViewController) {
        UIViewController *parent = ancestor.parentViewController;
        if ([parent isKindOfClass:[UINavigationController class]] &&
            ((UINavigationController *)parent).topViewController !=
                ancestor) {
            return YES;
        }
        if ([parent isKindOfClass:[UITabBarController class]] &&
            ((UITabBarController *)parent).selectedViewController !=
                ancestor) {
            return YES;
        }
    }
    return NO;
}

void LCUpdaterDismissKeyboardForPresentation(
        UIViewController *presenter) {
    // Window-wide, not presenter.view: a nav-bar search
    // controller's bar lives outside the page view, so
    // [presenter.view endEditing:] left the modal-mode
    // search keyboard up over the sheet.
    if (!presenter.isViewLoaded) {
        return; // never force-load a presenter's view here
    }
    UIWindow *window = presenter.view.window;
    if (window) {
        [window endEditing:YES];
    } else {
        [presenter.view endEditing:YES];
    }
}

/// Cards whose detent resolver reads a fit height computed
/// in viewDidLoad/layout (CardAlert, source editor) must be
/// measured at presenter width BEFORE presenting, on every
/// presentation path: an unmeasured card resolves height 0,
/// falls back to half the maximum detent, opens far taller
/// than its content, then shrinks in from the top once
/// layout runs (Hui 2026-12-28). PresentResult measured;
/// PresentFromHost did not — most alerts take that path.
static void LCUpdaterPremeasureCard(UIViewController *controller,
                                    UIViewController *presenter) {
    if (![controller isKindOfClass:
            [LCUpdaterCardAlertController class]] &&
        ![controller isKindOfClass:
            [LCUpdaterTweakSourceViewController class]]) {
        return;
    }
    CGFloat width = CGRectGetWidth(presenter.view.bounds);
    if (width > 0) {
        controller.view.frame =
            CGRectMake(0, 0, width, 2000);
        [controller.view layoutIfNeeded];
    }
    if ([controller isKindOfClass:
            [LCUpdaterCardAlertController class]]) {
        [(LCUpdaterCardAlertController *)controller
            lc_prepareSheetDetentWithPresenterBottomInset:
                LCUpdaterCardBottomInset(presenter.view)];
    }
}

/// Present a sheet/alert from the correct presenter for the
/// host (the overlay container, else the resolved visible
/// page). Direct [leaf presentViewController:] made every
/// sheet's background the host Apps page. A transiently busy
/// presenter (mid-dismissal, an alert or a waiting/download/
/// confirm / unlock / onboarding card on top, a running
/// transition, or a non-active app — the unified busy
/// definition, presenting on a transient card would lose
/// this sheet when the card goes away) retries
/// briefly (0.2s x 8) instead of dropping on the first busy
/// tick; a controller already presented/presenting is never
/// presented twice, and the completion verifies the sheet
/// actually landed before giving up.
static void LCUpdaterPresentFromHostAttempt(
        UIViewController *host,
        UIViewController *controller,
        NSUInteger attempt,
        BOOL hostWasProvided,
        void (^onResolved)(BOOL presented)) {
    // Retry budget only covers a busy presenter. A sheet
    // whose host page is gone must not land on whatever
    // page replaced it (global review 2026-12-26). A nil
    // host at entry is different: it asks for the current
    // top host, and its retries keep re-resolving it.
    if (hostWasProvided && !host) {
        LCLogWarn(@"Presentation dropped (host gone): %@",
                     NSStringFromClass([controller class]));
        LCUpdaterDiscardDroppedCardAlert(controller);
        if (onResolved) { onResolved(NO); }
        return;
    }
    if (![NSThread isMainThread]) {
        // Weak host: a strong capture kept a dead page alive
        // until the main queue ran, then presented from it.
        __weak UIViewController *weakHost = host;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterPresentFromHostAttempt(weakHost, controller,
                                            attempt,
                                            hostWasProvided,
                                            onResolved);
        });
        return;
    }
    if (!controller || controller.presentingViewController ||
        controller.isBeingPresented) {
        if (onResolved) {
            onResolved(controller.presentingViewController != nil ||
                       controller.isBeingPresented);
        }
        return;
    }
    if (controller.isBeingDismissed) {
        // Re-presenting a controller mid-dismissal is refused
        // (or raises); wait out the dismissal in the same
        // retry budget instead of dropping the sheet.
        if (attempt < 8) {
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentFromHostAttempt(weakHost, controller,
                                                attempt + 1,
                                                hostWasProvided,
                                                onResolved);
            });
        } else {
            LCLogWarn(@"Presentation dropped (controller dismissing): %@",
                         NSStringFromClass([controller class]));
            LCUpdaterDiscardDroppedCardAlert(controller);
            if (onResolved) { onResolved(NO); }
        }
        return;
    }
    if (hostWasProvided &&
        LCUpdaterHostIsCoveredByContainer(host)) {
        // Stale host covered by a push / tab switch: the
        // resolved presenter would be the covering page.
        // Retry briefly (a pop back frees the host), then
        // drop instead of landing on the wrong page.
        if (attempt < 8) {
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentFromHostAttempt(weakHost, controller,
                                                attempt + 1,
                                                hostWasProvided,
                                                onResolved);
            });
        } else {
            LCLogWarn(@"Presentation dropped (host covered): %@",
                         NSStringFromClass([controller class]));
            LCUpdaterDiscardDroppedCardAlert(controller);
            if (onResolved) { onResolved(NO); }
        }
        return;
    }
    UIViewController *presenter = LCUpdaterPresentableHost(host);
    // Unified busy: transient cards (incl. unlock /
    // onboarding), a running transition, and a non-active
    // app all retry here instead of presenting into them
    // (this path used to check neither transition nor
    // app state, unlike PresentResult / waiting).
    BOOL busy = LCUpdaterPresentationBusy(host, presenter);
    if (busy) {
        if (attempt < 8) {
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentFromHostAttempt(weakHost, controller,
                                                attempt + 1,
                                                hostWasProvided,
                                                onResolved);
            });
        } else {
            LCLogWarn(@"Presentation dropped (presenter busy): %@",
                         NSStringFromClass([controller class]));
            LCUpdaterDiscardDroppedCardAlert(controller);
            if (onResolved) { onResolved(NO); }
        }
        return;
    }
    __weak UIViewController *weakHost = host;
    __weak UIViewController *weakPresenter = presenter;
    LCUpdaterPremeasureCard(controller, presenter);
    LCUpdaterDismissKeyboardForPresentation(presenter);
    [presenter presentViewController:controller animated:YES
                          completion:^{
        if (controller.presentingViewController ||
            weakPresenter.presentedViewController == controller) {
            if (onResolved) { onResolved(YES); }
            return;
        }
        // UIKit silently refused (presenter left the window
        // mid-flight): retry within the same budget instead
        // of losing the sheet. A dismissal already running
        // is the user closing it, not a refusal.
        if (controller.isBeingDismissed) {
            // It landed and the user is already closing it.
            if (onResolved) { onResolved(YES); }
            return;
        }
        if (attempt < 8) {
            LCUpdaterPresentFromHostAttempt(weakHost, controller,
                                            attempt + 1,
                                            hostWasProvided,
                                            onResolved);
        } else {
            LCLogWarn(@"Presentation dropped (not landed): %@",
                         NSStringFromClass([controller class]));
            LCUpdaterDiscardDroppedCardAlert(controller);
            if (onResolved) { onResolved(NO); }
        }
    }];
}
void LCUpdaterPresentFromHostWithResolution(
        UIViewController *host,
        UIViewController *controller,
        void (^onResolved)(BOOL presented)) {
    LCUpdaterPresentFromHostAttempt(host, controller, 0,
                                    host != nil, onResolved);
}
void LCUpdaterPresentFromHost(UIViewController *host,
                              UIViewController *controller) {
    LCUpdaterPresentFromHostWithResolution(host, controller, nil);
}

/// In-flight registry for waiting-alert operations. The waiting alert
/// is dismissible (Cancel / 120s timeout) while its work keeps
/// running, so the alert itself cannot be the re-entry guard: without
/// this, cancelling the alert and tapping again started a second
/// install/import/sign over the first. Guards are unified per
/// destination (LCUpdaterFileGuardKey / LCUpdaterFolderGuardKey):
/// install, prepare, rollback, folder signing, folder import and
/// plugin self-update (root-folder guard — its file may live in any
/// subfolder under any name) all conflict with each other when they
/// can touch the same file. Destination guards never expire (see
/// LCUpdaterGuardEntryExpired): a hung file-replace serializes
/// retries until it completes or the process restarts, rather than
/// letting a retry replace the file under the original operation.
/// Only non-destination operations (repo asset listing) expire
/// after 180s so a hung fetch cannot block retries forever.
// Values are [token, startDate]: End only removes the entry when
// its token still matches the holder's token, so a late completion
// can never release a newer operation's guard.
NSMutableDictionary<NSString *, NSArray *> *LCUpdaterWaitingOperations(void) {
    static NSMutableDictionary<NSString *, NSArray *> *operations;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        operations = [NSMutableDictionary dictionary];
    });
    return operations;
}
char kLCUpdaterWaitingKeyAssociation;
char kLCUpdaterWaitingTokenAssociation;
/// Prune expired non-destination entries; return a conflicting
/// in-flight key for `key`, or nil when the destination is free.
NSString *LCUpdaterConflictingOperationKey(NSString *key) {
    NSMutableDictionary<NSString *, NSArray *> *operations =
        LCUpdaterWaitingOperations();
    NSDate *now = [NSDate date];
    for (NSString *existingKey in operations.allKeys) {
        NSArray *existing = operations[existingKey];
        NSDate *started = existing.count > 1 ? existing[1] : nil;
        if (LCUpdaterGuardEntryExpired(existingKey, started, now)) {
            [operations removeObjectForKey:existingKey];
        }
    }
    for (NSString *existingKey in operations) {
        if (LCUpdaterGuardKeysConflict(key, existingKey)) {
            return existingKey;
        }
    }
    return nil;
}
BOOL LCUpdaterOperationGuardBusy(NSString *key) {
    return key.length && LCUpdaterConflictingOperationKey(key) != nil;
}
BOOL LCUpdaterBeginWaitingOperation(NSString *key, id alert) {
    if (!key.length || !alert) {
        return NO;
    }
    NSString *conflict = LCUpdaterConflictingOperationKey(key);
    if (conflict) {
        LCLogDebug(@"Operation already in flight (%@), ignoring re-entry: %@",
                     conflict, key);
        return NO;
    }
    NSString *token = [NSUUID UUID].UUIDString;
    LCUpdaterWaitingOperations()[key] = @[token, [NSDate date]];
    objc_setAssociatedObject(alert, &kLCUpdaterWaitingKeyAssociation,
                             key, OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(alert, &kLCUpdaterWaitingTokenAssociation,
                             token, OBJC_ASSOCIATION_COPY_NONATOMIC);
    return YES;
}
void LCUpdaterEndWaitingOperation(id alert) {
    NSString *key = objc_getAssociatedObject(alert,
                                             &kLCUpdaterWaitingKeyAssociation);
    NSString *token = objc_getAssociatedObject(alert,
                                               &kLCUpdaterWaitingTokenAssociation);
    if (key.length) {
        NSArray *existing = LCUpdaterWaitingOperations()[key];
        if (existing.count && [existing[0] isEqual:token]) {
            [LCUpdaterWaitingOperations() removeObjectForKey:key];
        }
        objc_setAssociatedObject(alert, &kLCUpdaterWaitingKeyAssociation,
                                 nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
        objc_setAssociatedObject(alert, &kLCUpdaterWaitingTokenAssociation,
                                 nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
}

/// Present a result (alert / sheet) without dropping it when the
/// page already shows something. Waiting cards are cancellable
/// while work continues, so by completion time the user may have
/// opened another modal or alert: presenting from the covered page
/// silently fails and the result is lost. Resolve the topmost
/// presentable host (descends the presented chain, so the result
/// lands on top of a sheet) — but NEVER on a transient card
/// (waiting/download/confirm/card alert/unlock/onboarding):
/// those are transient, and presenting on one means
/// the result is killed when the card is cancelled, times out, or
/// is dismissed by its own completion. Queue until a non-transient
/// host frees up (up to ~10 minutes; a card the user left up or an
/// alert they are reading must not silently eat the result after
/// 30s). onDrop fires only if that whole window passes, so callers
/// holding dedupe state (restart prompt) can clear it instead of
/// being poisoned forever.
/// Retry budget for a visible-top (manual-alert) result: it may
/// only surface over its own page, so queueing ~10 minutes like
/// a general result would surface a stale alert long after the
/// failure. ~40 attempts with backoff covers a push/pop
/// transition, a brief backgrounding, or a modal dismissal
/// (~25s worst case); past that it drops and onDrop rolls back.
static NSUInteger LCUpdaterPresentResultMaxAttempt(BOOL requireVisibleTop) {
    return requireVisibleTop ? 40 : 2000;
}
static NSTimeInterval LCUpdaterPresentResultRetryDelay(
        BOOL requireVisibleTop, NSUInteger attempt) {
    if (!requireVisibleTop) {
        return 0.3;
    }
    // Backoff: 0.3s while a transition settles, then widen so a
    // covered/backgrounded page is not polled at full rate.
    return attempt < 10 ? 0.3 : (attempt < 20 ? 0.6 : 1.0);
}
void LCUpdaterPresentResultAttempt(UIViewController *host,
                                          UIViewController *result,
                                          NSUInteger attempt,
                                          BOOL requireVisibleTop,
                                          NSDate *deadline,
                                          void (^onPresented)(void),
                                          void (^onDrop)(void)) {
    if (![NSThread isMainThread]) {
        __weak UIViewController *weakHost = host;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterPresentResultAttempt(weakHost, result, attempt,
                                          requireVisibleTop, deadline,
                                          onPresented, onDrop);
        });
        return;
    }
    // Wall-clock expiry, not just the attempt count: dispatch
    // timers do not run while the app is suspended, so an
    // attempt-counted queue could surface a result hours
    // later over an unrelated page. Past the deadline the
    // result is stale and drops (onDrop rolls back).
    if (deadline && attempt > 0 &&
        [[NSDate date] compare:deadline] != NSOrderedAscending &&
        !result.presentingViewController) {
        LCLogWarn(@"Result dropped (stale, past deadline): %@",
                     result.title ?: NSStringFromClass([result class]));
        LCUpdaterDiscardDroppedCardAlert(result);
        if (onDrop) { onDrop(); }
        return;
    }
    if (!result) {
        if (onDrop) { onDrop(); }
        return;
    }
    if (requireVisibleTop && result.presentingViewController &&
        !result.isBeingDismissed) {
        // Already up (it is what covers the host now): that
        // is a successful presentation, not a gate failure.
        if (onPresented) { onPresented(); }
        return;
    }
    // Visible-top gate, re-checked on EVERY attempt (the
    // retries below recurse through here): a result that may
    // only show over its own page — a manual translation
    // failure alert — must not queue behind whatever covered
    // or replaced that page and then surface over it minutes
    // later. The moment the host is no longer the visible
    // top page the result is dropped and onDrop rolls back
    // any state consumed for it (alert coalescing). Other
    // PresentResult callers pass requireVisibleTop NO and
    // keep the queue-until-free behaviour unchanged.
    if (requireVisibleTop && !LCUpdaterHostIsVisibleTop(host)) {
        LCLogWarn(@"Result dropped (host no longer visible top): %@",
                     result.title ?: NSStringFromClass([result class]));
        LCUpdaterDiscardDroppedCardAlert(result);
        if (onDrop) { onDrop(); }
        return;
    }
    if (result.isBeingDismissed &&
        attempt < LCUpdaterPresentResultMaxAttempt(requireVisibleTop)) {
        __weak UIViewController *weakHost = host;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(LCUpdaterPresentResultRetryDelay(
                          requireVisibleTop, attempt) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            LCUpdaterPresentResultAttempt(weakHost, result, attempt + 1,
                                          requireVisibleTop, deadline,
                                          onPresented, onDrop);
        });
        return;
    }
    if (result.isBeingDismissed) {
        LCUpdaterDiscardDroppedCardAlert(result);
        if (onDrop) { onDrop(); }
        return;
    }
    if (result.presentingViewController) {
        if (onPresented) { onPresented(); }
        return;
    }
    UIViewController *presenter = LCUpdaterPresentableHost(host) ?:
        LCUpdaterPresentableHost(nil);
    // Unified busy (transient card incl. unlock/onboarding,
    // transition, non-active app, ...): presenting into a
    // running push/pop (or while inactive) is silently
    // refused or lands under the transition (#38).
    BOOL busy = LCUpdaterPresentationBusy(host, presenter);
    if (busy) {
        if (attempt < LCUpdaterPresentResultMaxAttempt(requireVisibleTop)) {
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(LCUpdaterPresentResultRetryDelay(
                              requireVisibleTop, attempt) * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentResultAttempt(weakHost, result,
                                              attempt + 1,
                                              requireVisibleTop,
                                              deadline,
                                              onPresented, onDrop);
            });
        } else {
            LCLogDebug(@"Result not presented (host busy): %@",
                         result.title ?: NSStringFromClass([result class]));
            LCUpdaterDiscardDroppedCardAlert(result);
            if (onDrop) { onDrop(); }
        }
        return;
    }
    LCUpdaterPremeasureCard(result, presenter);
    __weak UIViewController *weakPresenter = presenter;
    __weak UIViewController *weakHost = host;
    LCUpdaterDismissKeyboardForPresentation(presenter);
    [presenter presentViewController:result animated:YES completion:^{
        if (result.presentingViewController) {
            if (onPresented) { onPresented(); }
        } else if (result.isBeingDismissed) {
            // User swipe-dismissed during presentation:
            // not a refusal, never resurrect.
            LCUpdaterDiscardDroppedCardAlert(result);
            if (onDrop) { onDrop(); }
        } else if (weakPresenter.presentedViewController != result &&
                   attempt < LCUpdaterPresentResultMaxAttempt(
                                 requireVisibleTop)) {
            LCUpdaterPresentResultAttempt(weakHost, result,
                                          attempt + 1,
                                          requireVisibleTop, deadline,
                                          onPresented, onDrop);
        } else {
            LCUpdaterDiscardDroppedCardAlert(result);
            if (onDrop) { onDrop(); }
        }
    }];
}
void LCUpdaterPresentResultWithHandlers(UIViewController *host,
                                               UIViewController *result,
                                               void (^onPresented)(void),
                                               void (^onDrop)(void)) {
    LCUpdaterPresentResultAttempt(host, result, 0, NO,
                                  [NSDate dateWithTimeIntervalSinceNow:600],
                                  onPresented, onDrop);
}
void LCUpdaterPresentResult(UIViewController *host,
                                   UIViewController *result) {
    LCUpdaterPresentResultAttempt(host, result, 0, NO,
                                  [NSDate dateWithTimeIntervalSinceNow:600],
                                  nil, nil);
}
void LCUpdaterPresentResultIfVisibleTop(UIViewController *host,
                                        UIViewController *result,
                                        void (^onDrop)(void)) {
    LCUpdaterPresentResultAttempt(host, result, 0, YES,
                                  [NSDate dateWithTimeIntervalSinceNow:35],
                                  nil, onDrop);
}

/// Present a waiting alert and only then start its work. If the host
/// cannot present (covered page, another modal), retry for up to
/// ~10s — a mid-dismissal confirm alert, an alert the user is about
/// to dismiss, or a card finishing up all free the host within that
/// window — then run onFailure instead of handing UIKit a
/// presentation that silently fails. The work used to never start
/// while its pin / guard stayed held, and several callers passed a
/// nil onFailure, so e.g. a rollback simply never happened with no
/// error shown. Every caller now presents an error from onFailure.
void LCUpdaterPresentWaitingAlertAttempt(UIViewController *host,
                                                UIViewController *alert,
                                                void (^start)(void),
                                                void (^onFailure)(void),
                                                NSUInteger attempt,
                                                BOOL hostWasProvided) {
    if (hostWasProvided && !host) {
        // Host page gone while retrying: never present on
        // whatever replaced it. Release the guard and run
        // onFailure (pin release / error) like the busy
        // exhaustion below.
        LCLogWarn(@"Waiting card not presented (host gone)");
        LCUpdaterEndWaitingOperation(alert);
        if (onFailure) { onFailure(); }
        return;
    }
    if (![NSThread isMainThread]) {
        __weak UIViewController *weakHost = host;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterPresentWaitingAlertAttempt(weakHost, alert, start,
                                                onFailure, attempt,
                                                hostWasProvided);
        });
        return;
    }
    if (alert.presentingViewController || alert.isBeingPresented) {
        return; // already up; its start block already ran
    }
    UIViewController *presenter = LCUpdaterPresentableHost(host);
    // Unified busy: never present onto a transient card
    // (waiting/download/confirm/card alert/unlock/
    // onboarding — this card would die with it, and its
    // start block would already have run), into a running
    // transition, or while backgrounded. Retry within the
    // existing budget instead.
    BOOL busy = LCUpdaterPresentationBusy(host, presenter) ||
        alert.isBeingDismissed;
    if (busy) {
        if (attempt < 50) {
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentWaitingAlertAttempt(weakHost, alert,
                                                    start, onFailure,
                                                    attempt + 1,
                                                    hostWasProvided);
            });
            return;
        }
        LCLogWarn(@"Waiting card not presented (host busy)");
        LCUpdaterEndWaitingOperation(alert);
        if (onFailure) { onFailure(); }
        return;
    }
    LCUpdaterArmWaitingAlert(alert);
    alert.modalPresentationStyle = UIModalPresentationPageSheet;
    // Both cards size to content (preferredContentSize,
    // maintained in their layout passes).
    BOOL ringCard = [alert isKindOfClass:
        [LCUpdaterDownloadProgressViewController class]];
    // Measure BEFORE presenting (both cards): the detent
    // resolver reads preferredContentSize, and a height-0 read
    // fell back to a fixed tall detent that left a large empty
    // area under the buttons (Hui 2026-12-25 screenshot).
    {
        CGFloat width = CGRectGetWidth(presenter.view.bounds);
        if (width > 0) {
            alert.view.frame = CGRectMake(0, 0, width, 2000); // tall: no compressed first measure (M1)
            [alert.view layoutIfNeeded];
        }
    }
    if (alert.sheetPresentationController) {
        if (@available(iOS 16.0, *)) {
            __weak UIViewController *weakAlert = alert;
            alert.sheetPresentationController.detents = @[
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:ringCard
                        ? @"LCUpdaterDownloadFit" : @"LCUpdaterWaitingFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        CGFloat height =
                            weakAlert.preferredContentSize.height;
                        LCUpdaterLogDetentResolve(
                            ringCard ? @"Download" : @"Waiting",
                            height, context.maximumDetentValue);
                        if (ringCard) {
                            CGFloat safeBottom = weakAlert.isViewLoaded
                                ? LCUpdaterCardBottomInset(
                                      weakAlert.view)
                                : 0;
                            return MIN(LCUpdaterSanitizedCardHeight(
                                           height, LCScaledValue(200)),
                                       MIN(LCScaledValue(kLCDownloadCardMaxHeight) + safeBottom,
                                           context.maximumDetentValue));
                        }
                        return MIN(LCUpdaterSanitizedCardHeight(
                                       height, LCScaledValue(240)),
                                   context.maximumDetentValue);
                    }]];
            alert.sheetPresentationController
                .selectedDetentIdentifier = ringCard
                    ? @"LCUpdaterDownloadFit"
                    : @"LCUpdaterWaitingFit";
        } else {
            alert.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        // Both cards are modalInPresentation; no grabber.
        alert.sheetPresentationController.prefersGrabberVisible = NO;
        alert.sheetPresentationController.preferredCornerRadius = 26;
        LCUpdaterApplySolidSheetBackground(alert);
    }
    __weak UIViewController *weakHost = host;
    __weak UIViewController *weakPresenter = presenter;
    LCUpdaterDismissKeyboardForPresentation(presenter);
    [presenter presentViewController:alert animated:YES completion:^{
        if (alert.presentingViewController) {
            if (start) { start(); }
            return;
        }
        // UIKit refused the presentation (a transition the
        // busy check could not see, presenter leaving the
        // window mid-flight): retry within the same budget
        // instead of failing the operation on the first
        // refusal. Wait out the running transition when
        // there is one; the start block still runs exactly
        // once, only on a presentation that landed. A card
        // already being dismissed is not resurrected.
        if (!alert.isBeingDismissed && attempt < 50) {
            void (^retry)(void) = ^{
                LCUpdaterPresentWaitingAlertAttempt(
                    weakHost, alert, start, onFailure,
                    attempt + 1, hostWasProvided);
            };
            id<UIViewControllerTransitionCoordinator> coordinator =
                LCUpdaterHostTransitionCoordinator(weakPresenter) ?:
                LCUpdaterHostTransitionCoordinator(alert);
            if (coordinator) {
                [coordinator animateAlongsideTransition:nil
                    completion:^(__unused
                        id<UIViewControllerTransitionCoordinatorContext> context) {
                        retry();
                    }];
            } else {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(0.2 * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), retry);
            }
            return;
        }
        LCLogWarn(@"Waiting card not presented (refused)");
        LCUpdaterEndWaitingOperation(alert);
        if (onFailure) { onFailure(); }
    }];
}
void LCUpdaterPresentWaitingAlert(UIViewController *host,
                                         UIViewController *alert,
                                         void (^start)(void),
                                         void (^onFailure)(void)) {
    LCUpdaterPresentWaitingAlertAttempt(host, alert, start, onFailure,
                                        0, host != nil);
}

/// Waiting alerts used to have no button at all: a hung download or
/// signing step trapped the user on a static alert. Give every such
/// alert a Cancel button that dismisses it (the underlying work keeps
/// running and its completion still reports the result), plus a
/// two-minute timeout that dismisses a still-presented alert so a
/// stuck operation can never block the UI indefinitely.
void LCUpdaterArmWaitingAlert(UIViewController *alert) {
    if (!alert) {
        return;
    }
    // Arm once: a refused presentation retries through here,
    // and stacked timers would dismiss the card 120s after
    // the first attempt instead of after it landed.
    static const void *kArmedKey = &kArmedKey;
    if (objc_getAssociatedObject(alert, kArmedKey)) {
        return;
    }
    objc_setAssociatedObject(alert, kArmedKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // The card carries its own small Cancel button; this is only
    // the two-minute timeout so a stuck operation cannot trap the UI.
    __weak UIViewController *weakAlert = alert;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(120 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        UIViewController *strongAlert = weakAlert;
        if (strongAlert.presentingViewController) {
            [strongAlert dismissViewControllerAnimated:YES completion:nil];
        }
    });
}

/// Dismiss a waiting alert and then run the chained completion. When
/// the user already cancelled the alert (or the 120s timeout dismissed
/// it), UIKit never calls a dismiss completion for a controller that
/// is not presented — the result alert / next step would silently
/// never happen. Run the completion immediately in that case.
void LCUpdaterDismissWaitingAlert(UIViewController *alert,
                                         void (^completion)(void)) {
    if (![NSThread isMainThread]) {
        // UIKit dismissal + the chained completion (which
        // presents the next step) are main-thread work;
        // download / signing completions can land off-main.
        // Strong capture, briefly: the guard release below
        // reads the alert's associations, so it must outlive
        // the hop to the main queue.
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterDismissWaitingAlert(alert, completion);
        });
        return;
    }
    // The operation finished (this is its completion path): release
    // the in-flight guard even if the user already cancelled the
    // alert, so the action becomes available again exactly now.
    LCUpdaterEndWaitingOperation(alert);
    // Ring card: stop its timer / block stale re-presentation
    // the moment the work completes, before any dismissal.
    if ([alert respondsToSelector:@selector(markFinished)]) {
        // performSelector: the ring card class is declared
        // further down this file.
        [(id)alert performSelector:@selector(markFinished)];
    }
    if (!alert || !alert.presentingViewController) {
        if (completion) {
            completion();
        }
        return;
    }
    if (alert.isBeingDismissed) {
        // Cancel/timeout dismissal is already animating; a second
        // dismiss may never call its completion, and presenting the
        // next step mid-dismissal can be dropped. Run it just after.
        if (completion) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.45 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), completion);
        }
        return;
    }
    [alert dismissViewControllerAnimated:YES completion:completion];
}


@implementation LCUpdaterDockButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat extraY = MAX(0.0, (44.0 - CGRectGetHeight(self.bounds)) / 2.0);
    return CGRectContainsPoint(CGRectInset(self.bounds, -6.0, -extraY), point);
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.78 : 1.0;
}
@end

/// Compact 32pt-high controls (source pills, Sort/Layout menus,
/// download actions) keep their visual size but accept touches in a
/// 44pt-tall region, matching the dock button's hit expansion.

@implementation LCUpdaterExpandedHitButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(LCUpdaterExpandedHitFrame(self.bounds), point);
}
@end

/// Ancestor bounds clip hit testing before a button's expanded
/// pointInside ever runs (toolbar container is exactly one row tall,
/// pill scroll view 36pt). The browse page's root view re-checks its
/// expanded buttons when the touch landed on a non-interactive area,
/// so the 44pt region is real with zero layout change.
/// Collect expanded buttons with their hit frame already
/// expanded and clipped to the visually clipping ancestors
/// (clipsToBounds containers, scroll views) and the root.
/// A button scrolled out of the pill row or clipped by a
/// container must not reroute touches landing where it is
/// not visible. Non-clipping ancestors do not clip: the
/// expansion exists precisely to reach past a one-row-tall
/// toolbar container's hit bounds.

/// Is `front` drawn in front of `behind`? Compare the
/// branches under their lowest common ancestor. An
/// ancestor is behind its descendants; unrelated trees
/// (no common ancestor) are not in front.
static BOOL LCUpdaterViewIsInFrontOfView(UIView *front,
                                        UIView *behind) {
    if (!front || !behind || front == behind) {
        return NO;
    }
    if ([behind isDescendantOfView:front]) {
        return NO;
    }
    if ([front isDescendantOfView:behind]) {
        return YES;
    }
    NSMutableArray<UIView *> *frontChain = [NSMutableArray array];
    for (UIView *v = front; v; v = v.superview) {
        [frontChain addObject:v];
    }
    for (UIView *v = behind; v; v = v.superview) {
        NSUInteger i = [frontChain indexOfObject:v];
        if (i != NSNotFound && i > 0) {
            UIView *frontBranch = frontChain[i - 1];
            UIView *behindBranch = nil;
            for (UIView *b = behind; b && b.superview != v;
                 b = b.superview) {
                behindBranch = b;
            }
            if (!behindBranch) {
                behindBranch = behind;
            }
            NSArray<UIView *> *siblings = v.subviews;
            return [siblings indexOfObject:frontBranch] >
                [siblings indexOfObject:behindBranch];
        }
    }
    return NO;
}
/// An opaque view in front of the button covering the
/// touch point occludes it: rerouting there stole taps
/// from banners/cards/sheets drawn over the toolbar.
/// Transparent overlays do not occlude (plain-area
/// reroute is the design there); ancestors/descendants
/// of the button never count. Bounded walk.
static BOOL LCUpdaterExpandedButtonOccludedAtPoint(
        UIView *root, UIView *button, CGPoint point) {
    NSMutableArray<UIView *> *stack =
        [NSMutableArray arrayWithObject:root];
    NSUInteger budget = 2048;
    while (stack.count && budget > 0) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        budget--;
        if (view.hidden || view.alpha < 0.01) {
            continue;
        }
        if (view != root && view != button &&
            ![view isDescendantOfView:button] &&
            ![button isDescendantOfView:view]) {
            BOOL opaque = [view isKindOfClass:
                    [UIVisualEffectView class]] ||
                ([view isKindOfClass:[UIImageView class]] &&
                 ((UIImageView *)view).image) ||
                (view.backgroundColor &&
                 CGColorGetAlpha(
                     view.backgroundColor.CGColor) >= 0.99);
            if (opaque) {
                CGRect frame = [view convertRect:view.bounds
                                          toView:root];
                if (CGRectContainsPoint(frame, point) &&
                    LCUpdaterViewIsInFrontOfView(view, button)) {
                    return YES;
                }
            }
        }
        // Table/collection themselves can occlude (checked
        // above); their cell subtrees cannot add an
        // occluder the table's own frame does not cover,
        // and walking them burns the budget.
        if ([view isKindOfClass:[UITableView class]] ||
            [view isKindOfClass:[UICollectionView class]]) {
            continue;
        }
        [stack addObjectsFromArray:view.subviews];
    }
    return NO;
}
static void LCUpdaterCollectExpandedButtonsAtPoint(
        UIView *root, UIView *space, CGRect clip, CGPoint point,
        NSMutableArray<UIView *> *buttons,
        NSMutableArray<NSValue *> *frames) {
    for (UIView *subview in root.subviews) {
        if (subview.hidden || subview.alpha < 0.01 || !subview.userInteractionEnabled) {
            continue;
        }
        // Never descend into a table/collection: this walk
        // runs on every touch on the page root, and the list
        // subtree is thousands of cell views. It cannot
        // contribute a reroute anyway — a touch inside the
        // list is scrollable content (never rerouted), and a
        // touch outside it cannot match a hit frame clipped
        // to the list bounds.
        if ([subview isKindOfClass:[UITableView class]] ||
            [subview isKindOfClass:[UICollectionView class]]) {
            continue;
        }
        if ([subview isKindOfClass:[LCUpdaterExpandedHitButton class]] &&
            [(UIControl *)subview isEnabled]) {
            CGRect frame = [subview convertRect:subview.bounds
                                         toView:space];
            CGRect hitFrame = CGRectIntersection(
                LCUpdaterExpandedHitFrame(frame), clip);
            if (!CGRectIsEmpty(hitFrame)) {
                [buttons addObject:subview];
                [frames addObject:
                    LCUpdaterHitValueWithFrame(hitFrame)];
            }
        }
        CGRect childClip = clip;
        if (subview.clipsToBounds) {
            childClip = CGRectIntersection(clip,
                [subview convertRect:subview.bounds toView:space]);
            // Prune clipped subtrees the point cannot reach:
            // every descendant hit frame is clipped inside
            // childClip, so none can contain the point.
            if (CGRectIsEmpty(childClip) ||
                !CGRectContainsPoint(childClip, point)) {
                continue;
            }
        }
        LCUpdaterCollectExpandedButtonsAtPoint(
            subview, space, childClip, point, buttons, frames);
    }
}

static UIView *LCUpdaterExpandedButtonHitInAncestor(
        UIView *root, CGPoint point, UIView *requiredAncestor) {
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    NSMutableArray<NSValue *> *frames = [NSMutableArray array];
    // Frames arrive expanded + clipped; the policy tests
    // them as-is (no re-expansion past the clip) and
    // returns candidates front-to-back: subview order is
    // back-to-front, so the last collected match is the
    // topmost button. First-match let a covered button
    // steal touches from the one visibly on top where
    // expanded frames overlap.
    LCUpdaterCollectExpandedButtonsAtPoint(root, root, root.bounds,
                                          point, buttons, frames);
    for (NSNumber *candidate in
         LCUpdaterExpandedHitCandidateIndexes(frames, point)) {
        UIView *button = buttons[candidate.unsignedIntegerValue];
        if (requiredAncestor &&
            ![button isDescendantOfView:requiredAncestor]) {
            continue;
        }
        if (LCUpdaterExpandedButtonOccludedAtPoint(
                root, button, point)) {
            continue;
        }
        return button;
    }
    return nil;
}


@implementation LCUpdaterExpandedHitRootView
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (!hit || !CGRectContainsPoint(self.bounds, point)) {
        return hit;
    }
    // Never steal a touch that landed on a real control, cell, or
    // scrollable content; only plain container/label areas reroute.
    LCUpdaterHitKind kind = LCUpdaterHitKindPlainArea;
    UIView *scrollAncestor = nil;
    for (UIView *view = hit; view && view != self; view = view.superview) {
        if ([view isKindOfClass:[UIControl class]]) {
            kind = LCUpdaterHitKindControl;
            break;
        }
        if ([view isKindOfClass:[UITableView class]] ||
            [view isKindOfClass:[UICollectionView class]]) {
            kind = LCUpdaterHitKindScrollableList;
            break;
        }
        if (!scrollAncestor &&
            [view isKindOfClass:[UIScrollView class]]) {
            scrollAncestor = view;
        }
    }
    if (!LCUpdaterHitShouldReroute(kind)) {
        return hit;
    }
    // Blank area inside a plain scroll view (pill row, notes):
    // only that scroll view's own expanded buttons may claim
    // the touch. Rerouting to a button outside it stole the
    // scroll gesture's starting touch.
    return LCUpdaterExpandedButtonHitInAncestor(
               self, point, scrollAncestor) ?: hit;
}
@end


/// Layout toggle for the Installed / Sources toolbars
/// (Hui 2026-12-27 plan D): one tap switches List/Grid,
/// glyph shows the current layout. Sort lives in the
/// Filter/Source menu now; capsule icon count and search
/// width are unchanged.

@implementation LCUpdaterSortLayoutControl {
    UIButton *_menuButton;
    void (^_toggleHandler)(void);
}
- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.translatesAutoresizingMaskIntoConstraints = NO;
        self.backgroundColor = LCUpdaterNeutralFillColor();
        self.layer.cornerRadius = 16;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _menuButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
        _menuButton.translatesAutoresizingMaskIntoConstraints = NO;
        _menuButton.showsMenuAsPrimaryAction = NO;
        __weak typeof(self) weakSelf = self;
        [_menuButton addAction:[UIAction
            actionWithHandler:^(__unused UIAction *action) {
                LCUpdaterSortLayoutControl *strongSelf = weakSelf;
                void (^handler)(void) =
                    strongSelf ? strongSelf->_toggleHandler : nil;
                if (handler) {
                    handler();
                }
            }] forControlEvents:UIControlEventTouchUpInside];
        UIButtonConfiguration *config =
            [UIButtonConfiguration plainButtonConfiguration];
        config.background.backgroundColor = [UIColor clearColor];
        config.baseForegroundColor = LCUpdaterInkColor();
        config.contentInsets = NSDirectionalEdgeInsetsMake(0, 0, 0, 0);
        config.image = [UIImage systemImageNamed:@"list.bullet"];
        config.preferredSymbolConfigurationForImage =
            [UIImageSymbolConfiguration configurationWithPointSize:14
                                                             weight:UIImageSymbolWeightSemibold];
        _menuButton.configuration = config;
        _menuButton.accessibilityLabel = LCLocalized(@"Layout");
        _menuButton.accessibilityHint =
            LCLocalized(@"Switches between list and grid");
        [self addSubview:_menuButton];
        [NSLayoutConstraint activateConstraints:@[
            [_menuButton.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
            [_menuButton.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
            [_menuButton.topAnchor constraintEqualToAnchor:self.topAnchor],
            [_menuButton.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
            [self.widthAnchor constraintEqualToConstant:36],
            [self.heightAnchor constraintEqualToConstant:32]
        ]];
    }
    return self;
}
- (void)setLayoutSymbol:(NSString *)symbol
                  value:(NSString *)value
          toggleHandler:(void (^)(void))handler {
    _toggleHandler = [handler copy];
    UIButtonConfiguration *config = _menuButton.configuration;
    config.image = [UIImage systemImageNamed:symbol];
    _menuButton.configuration = config;
    _menuButton.accessibilityValue = value;
    // Refresh label/hint with the value: init wrote them in
    // the then-current language, and refreshControlMenus
    // (the language-switch path) only reached this setter,
    // so VoiceOver kept the old language (route-D r2 m3).
    _menuButton.accessibilityLabel = LCLocalized(@"Layout");
    _menuButton.accessibilityHint =
        LCLocalized(@"Switches between list and grid");
}
@end


UIView *LCUpdaterGroupedIconCapsule(NSArray<UIView *> *buttons) {
    UIView *capsule = [[UIView alloc] init];
    capsule.translatesAutoresizingMaskIntoConstraints = NO;
    capsule.backgroundColor = LCUpdaterNeutralFillColor();
    capsule.layer.cornerRadius = 16;
    capsule.layer.cornerCurve = kCACornerCurveContinuous;
    NSMutableArray<UIView *> *arranged = [NSMutableArray array];
    for (UIView *button in buttons) {
        if (arranged.count) {
            UIView *separator = [[UIView alloc] init];
            separator.translatesAutoresizingMaskIntoConstraints = NO;
            separator.backgroundColor = LCUpdaterSeparatorColor();
            [separator.widthAnchor constraintEqualToConstant:0.5].active = YES;
            [separator.heightAnchor constraintEqualToConstant:18].active = YES;
            [arranged addObject:separator];
        }
        // Group provides the gray fill; a sort control's own
        // capsule fill would double up inside.
        if ([button isKindOfClass:[LCUpdaterSortLayoutControl class]]) {
            button.backgroundColor = [UIColor clearColor];
        }
        [arranged addObject:button];
    }
    UIStackView *stack =
        [[UIStackView alloc] initWithArrangedSubviews:arranged];
    stack.axis = UILayoutConstraintAxisHorizontal;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [capsule addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [capsule.heightAnchor constraintEqualToConstant:32],
        [stack.leadingAnchor constraintEqualToAnchor:capsule.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:capsule.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:capsule.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:capsule.bottomAnchor]
    ]];
    return capsule;
}

/// Pill row with the sort/layout control pinned at the trailing end
/// (fixed, outside the scrolling pills) — replaces the separate
/// count + toolbar row on Installed/Sources (Hui 2026-12-17).

UIImage *LCUpdaterIconTileImage(NSString *symbol, UIColor *tint) {
    // Full-large tile 44 r12 (Hui 2026-12-31).
    UIColor *glyph = tint ?: LCUpdaterAccentColor();
    return LCUpdaterIconTileImageSized(symbol,
        [glyph colorWithAlphaComponent:0.14], glyph,
        kLCDensityLargeIcon, 12);
}
/// Sized tile (batch3 Tweaks large tier 44/r12, folder
/// page small 28/r8): background + glyph colors explicit
/// so folder rows can be accent-fill + accent glyph
/// (prototype) instead of solid + white.
UIImage *LCUpdaterIconTileImageSized(NSString *symbol,
                                     UIColor *tint,
                                     UIColor *glyphColor,
                                     CGFloat size,
                                     CGFloat radius) {
    static NSMutableDictionary<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
    });
    NSString *key = [NSString stringWithFormat:@"%@|%@|%@|%g|%g",
        symbol, tint, glyphColor, size, radius];
    UIImage *cached = cache[key];
    if (cached) return cached;
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration
            configurationWithPointSize:(size >= 44 ? 20 : 15)
                                weight:UIImageSymbolWeightSemibold];
    UIImage *baseGlyph = [UIImage systemImageNamed:symbol
                              withConfiguration:config];
    if (!baseGlyph) return nil;
    UIImageAsset *asset = [[UIImageAsset alloc] init];
    for (NSNumber *styleNumber in
         @[ @(UIUserInterfaceStyleLight),
            @(UIUserInterfaceStyleDark) ]) {
        UITraitCollection *traits = [UITraitCollection
            traitCollectionWithUserInterfaceStyle:
                (UIUserInterfaceStyle)styleNumber.integerValue];
        UIColor *fill = [tint resolvedColorWithTraitCollection:traits];
        UIImage *glyph = [baseGlyph
            imageWithTintColor:[glyphColor
                resolvedColorWithTraitCollection:traits]
                 renderingMode:UIImageRenderingModeAlwaysOriginal];
        UIGraphicsImageRendererFormat *format =
            [UIGraphicsImageRendererFormat preferredFormat];
        format.opaque = NO;
        UIGraphicsImageRenderer *renderer =
            [[UIGraphicsImageRenderer alloc]
                initWithSize:CGSizeMake(size, size) format:format];
        UIImage *tile = [renderer
            imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
                UIBezierPath *path = [UIBezierPath
                    bezierPathWithRoundedRect:CGRectMake(0, 0, size, size)
                                 cornerRadius:radius];
                [fill setFill];
                [path fill];
                // Center the glyph's alignment rect, not the
                // raw image bounds: SF Symbols carry asymmetric
                // alignment insets (baseline padding), so
                // centering glyph.size left arrow.clockwise
                // visibly up-left, poking out of the tile
                // (Hui device 2026-12-31).
                UIEdgeInsets insets = glyph.alignmentRectInsets;
                CGSize visual = CGSizeMake(
                    MAX(glyph.size.width - insets.left - insets.right, 1),
                    MAX(glyph.size.height - insets.top - insets.bottom, 1));
                CGFloat glyphBox = size >= 44 ? 24 : 19;
                CGFloat scale = MIN(glyphBox / visual.width,
                                    glyphBox / visual.height);
                scale = MIN(scale, 1.0);
                CGSize fitted = CGSizeMake(glyph.size.width * scale,
                                           glyph.size.height * scale);
                [glyph drawInRect:CGRectMake(
                    (size - visual.width * scale) / 2 - insets.left * scale,
                    (size - visual.height * scale) / 2 - insets.top * scale,
                    fitted.width, fitted.height)];
            }];
        [asset registerImage:tile withTraitCollection:traits];
    }
    UIImage *image = [asset imageWithTraitCollection:
        [UITraitCollection currentTraitCollection]];
    cache[key] = image;
    return image;
}

static void LCUpdaterSetCellIconTileImage(UITableViewCell *cell,
                                          UIImage *image);
void LCUpdaterSetCellIconTileLight(UITableViewCell *cell,
                                   NSString *symbol, UIColor *tint) {
    // Settings bricks (UI 2026-12-31): light token fill +
    // colored glyph, never saturated solid + white. Fill
    // derives from the same function tint at 14% so every
    // function color keeps its identity in both modes.
    UIColor *glyph = tint ?: LCUpdaterAccentColor();
    LCUpdaterSetCellIconTileImage(cell,
        LCUpdaterIconTileImageSized(symbol,
            [glyph colorWithAlphaComponent:0.14], glyph,
            kLCDensityLargeIcon, 12));
}
void LCUpdaterSetCellIconTile(UITableViewCell *cell,
                              NSString *symbol, UIColor *tint) {
    // All-field light bricks (UI 2026-12-31, same as
    // Settings): tint 14% fill + tint glyph everywhere,
    // saturated solid + white retired.
    LCUpdaterSetCellIconTileLight(cell, symbol, tint);
}
static void LCUpdaterSetCellIconTileImage(UITableViewCell *cell,
                                          UIImage *image) {
    // Own subview, not cell.imageView: iOS 26 stock layout
    // sizes imageView far beyond the 29pt tile and ignores
    // width/height pins (device-verified beta.6/beta.7).
    cell.imageView.image = nil;
    UIImageView *tile = [cell.contentView viewWithTag:0x4C43];
    if (!tile) {
        tile = [[UIImageView alloc] init];
        tile.tag = 0x4C43;
        tile.translatesAutoresizingMaskIntoConstraints = NO;
        tile.contentMode = UIViewContentModeScaleAspectFit;
        tile.clipsToBounds = YES;
        [cell.contentView addSubview:tile];
        [NSLayoutConstraint activateConstraints:@[
            [tile.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [tile.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [tile.widthAnchor
                constraintEqualToConstant:kLCDensitySmallIcon],
            [tile.heightAnchor
                constraintEqualToConstant:kLCDensitySmallIcon],
        ]];
    }
    tile.hidden = NO;
    tile.image = image;
    UIEdgeInsets margins = cell.contentView.layoutMargins;
    // Text column x=72 (16 margin + 44 tile + 12 gap).
    margins.left = 16 + kLCDensityLargeIcon + 12;
    cell.contentView.layoutMargins = margins;
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
    cell.backgroundColor = LCUpdaterPaperColor();
}

void LCUpdaterHideCellIconTile(UITableViewCell *cell) {
    UIView *tile = [cell.contentView viewWithTag:0x4C43];
    tile.hidden = YES;
    UIEdgeInsets margins = cell.contentView.layoutMargins;
    if (margins.left > 16) {
        margins.left = 16;
        cell.contentView.layoutMargins = margins;
    }
}

/// Plus-menu sheet VC: scrim + floating glass sheet.
@interface LCUpdaterPlusSheetViewController : UIViewController
@property (nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *items;
@property (nonatomic, copy, nullable) void (^onCancel)(void);
@end
@implementation LCUpdaterPlusSheetViewController {
    UIView *_sheet;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [[UIColor blackColor]
        colorWithAlphaComponent:0.32];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(dismissSheet)];
    [self.view addGestureRecognizer:tap];
    _sheet = [[UIView alloc] init];
    _sheet.translatesAutoresizingMaskIntoConstraints = NO;
    _sheet.layer.cornerRadius = 24;
    _sheet.layer.cornerCurve = kCACornerCurveContinuous;
    _sheet.clipsToBounds = YES;
    _sheet.backgroundColor = [LCUpdaterSurfaceColor()
        colorWithAlphaComponent:0.92];
    _sheet.layer.shadowColor = [UIColor blackColor].CGColor;
    _sheet.layer.shadowOffset = CGSizeMake(0, 8);
    _sheet.layer.shadowRadius = 24;
    _sheet.layer.shadowOpacity = 0.12;
    [self.view addSubview:_sheet];
    // Sheet swallows taps so scrim tap only fires outside.
    [_sheet addGestureRecognizer:[[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(sheetTapped)]];
    UIView *grab = [[UIView alloc] init];
    grab.translatesAutoresizingMaskIntoConstraints = NO;
    grab.backgroundColor = LCUpdaterSwitchOffColor();
    grab.layer.cornerRadius = 2;
    [_sheet addSubview:grab];
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.showsVerticalScrollIndicator = NO;
    [_sheet addSubview:scroll];
    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    NSUInteger i = 0;
    for (NSDictionary *item in self.items) {
        UIButton *row = [UIButton buttonWithType:UIButtonTypeCustom];
        row.tag = (NSInteger)i++;
        row.accessibilityLabel = item[@"title"];
        [row addTarget:self action:@selector(rowTapped:)
            forControlEvents:UIControlEventTouchUpInside];
        [row.heightAnchor constraintEqualToConstant:60].active = YES;
        // Same tile renderer as cell bricks: glyph centered
        // by alignment rect inside the 44 r12 light tile.
        UIImageView *tile = [[UIImageView alloc] initWithImage:
            LCUpdaterIconTileImage(item[@"symbol"] ?: @"plus",
                                   LCUpdaterAccentColor())];
        tile.translatesAutoresizingMaskIntoConstraints = NO;
        tile.contentMode = UIViewContentModeScaleAspectFit;
        tile.userInteractionEnabled = NO;
        UILabel *name = [[UILabel alloc] init];
        name.translatesAutoresizingMaskIntoConstraints = NO;
        name.font = [UIFont systemFontOfSize:16];
        name.textColor = LCUpdaterInkColor();
        name.text = item[@"title"];
        name.userInteractionEnabled = NO;
        UILabel *sub = [[UILabel alloc] init];
        sub.translatesAutoresizingMaskIntoConstraints = NO;
        sub.font = [UIFont systemFontOfSize:12];
        sub.textColor = LCUpdaterSecondaryTextColor();
        sub.text = item[@"sub"];
        sub.hidden = ![item[@"sub"] length];
        sub.userInteractionEnabled = NO;
        UIStackView *texts = [[UIStackView alloc]
            initWithArrangedSubviews:@[name, sub]];
        texts.axis = UILayoutConstraintAxisVertical;
        texts.spacing = 4;
        texts.translatesAutoresizingMaskIntoConstraints = NO;
        texts.userInteractionEnabled = NO;
        UIImageView *chev = [[UIImageView alloc] initWithImage:
            [UIImage systemImageNamed:@"chevron.right"
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithPointSize:13
                        weight:UIImageSymbolWeightSemibold]]];
        chev.translatesAutoresizingMaskIntoConstraints = NO;
        chev.contentMode = UIViewContentModeCenter;
        chev.backgroundColor = LCUpdaterNeutralFillColor();
        chev.tintColor = LCUpdaterSecondaryTextColor();
        chev.layer.cornerRadius = 18;
        chev.userInteractionEnabled = NO;
        [row addSubview:tile]; [row addSubview:texts];
        [row addSubview:chev];
        [NSLayoutConstraint activateConstraints:@[
            [tile.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
            [tile.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [tile.widthAnchor constraintEqualToConstant:44],
            [tile.heightAnchor constraintEqualToConstant:44],
            [texts.leadingAnchor constraintEqualToAnchor:tile.trailingAnchor constant:12],
            [texts.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [chev.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
            [chev.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
            [chev.widthAnchor constraintEqualToConstant:36],
            [chev.heightAnchor constraintEqualToConstant:36],
            [texts.trailingAnchor constraintLessThanOrEqualToAnchor:chev.leadingAnchor constant:-12],
        ]];
        if (i < self.items.count) {
            UIView *line = [[UIView alloc] init];
            line.translatesAutoresizingMaskIntoConstraints = NO;
            line.backgroundColor = LCUpdaterSeparatorColor();
            [row addSubview:line];
            [NSLayoutConstraint activateConstraints:@[
                [line.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
                [line.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
                [line.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
                [line.heightAnchor constraintEqualToConstant:1],
            ]];
        }
        [stack addArrangedSubview:row];
    }
    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeCustom];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    [cancel setTitle:LCLocalized(@"Cancel")
        forState:UIControlStateNormal];
    [cancel setTitleColor:LCUpdaterInkColor()
        forState:UIControlStateNormal];
    cancel.titleLabel.font = [UIFont systemFontOfSize:16
        weight:UIFontWeightSemibold];
    cancel.backgroundColor = LCUpdaterNeutralFillColor();
    cancel.layer.cornerRadius = 16;
    cancel.layer.cornerCurve = kCACornerCurveContinuous;
    [cancel addTarget:self action:@selector(dismissSheet)
        forControlEvents:UIControlEventTouchUpInside];
    [_sheet addSubview:cancel];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_sheet.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [_sheet.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [_sheet.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-16],
        [_sheet.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor constant:16],
        [grab.topAnchor constraintEqualToAnchor:_sheet.topAnchor constant:16],
        [grab.centerXAnchor constraintEqualToAnchor:_sheet.centerXAnchor],
        [grab.widthAnchor constraintEqualToConstant:36],
        [grab.heightAnchor constraintEqualToConstant:4],
        [scroll.topAnchor constraintEqualToAnchor:grab.bottomAnchor constant:16],
        [scroll.leadingAnchor constraintEqualToAnchor:_sheet.leadingAnchor constant:16],
        [scroll.trailingAnchor constraintEqualToAnchor:_sheet.trailingAnchor constant:-16],
        [scroll.heightAnchor constraintLessThanOrEqualToConstant:420],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor],
        [cancel.topAnchor constraintEqualToAnchor:scroll.bottomAnchor constant:12],
        [cancel.leadingAnchor constraintEqualToAnchor:_sheet.leadingAnchor constant:16],
        [cancel.trailingAnchor constraintEqualToAnchor:_sheet.trailingAnchor constant:-16],
        [cancel.heightAnchor constraintEqualToConstant:48],
        [cancel.bottomAnchor constraintEqualToAnchor:_sheet.bottomAnchor constant:-16],
    ]];
}
- (void)sheetTapped {}
- (void)dismissSheet {
    void (^onCancel)(void) = self.onCancel;
    [self dismissViewControllerAnimated:YES completion:^{
        if (onCancel) { onCancel(); }
    }];
}
- (void)rowTapped:(UIButton *)row {
    void (^handler)(void) = self.items[(NSUInteger)row.tag][@"handler"];
    [self dismissViewControllerAnimated:YES completion:^{
        if (handler) { handler(); }
    }];
}
@end
void LCUpdaterPresentPlusSheet(UIViewController *host,
    NSArray<NSDictionary<NSString *, id> *> *items) {
    LCUpdaterPresentPlusSheetWithCancel(host, items, nil);
}
void LCUpdaterPresentPlusSheetWithCancel(UIViewController *host,
    NSArray<NSDictionary<NSString *, id> *> *items,
    void (^onCancel)(void)) {
    if (!host || !items.count) {
        if (onCancel) { onCancel(); }
        return;
    }
    LCUpdaterPlusSheetViewController *sheet =
        [[LCUpdaterPlusSheetViewController alloc] init];
    sheet.items = items;
    sheet.onCancel = onCancel;
    sheet.modalPresentationStyle = UIModalPresentationOverFullScreen;
    sheet.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    [host presentViewController:sheet animated:YES completion:nil];
}

void LCUpdaterStyleSettingsCell(UITableViewCell *cell) {
    // Compact rows (~44pt, iOS Settings): 4pt vertical
    // margins keep Dynamic Type growth while tightening
    // the list; the 29pt icon tile sets the floor.
    cell.preservesSuperviewLayoutMargins = NO;
    cell.contentView.preservesSuperviewLayoutMargins = NO;
    UIEdgeInsets margins = cell.contentView.layoutMargins;
    margins.top = 8;
    margins.bottom = 8;
    // Left/right must be explicit: with preservesSuperview-
    // LayoutMargins off, inherited margins are the plain-view
    // default (~8pt), so row icons sat ~8pt from the card's
    // left edge and chevron-less detail text (Account/Token)
    // ~8pt from the right, while the header icon sits at
    // 16pt (Hui device screenshots, beta.37). kCellMargin on
    // the content view aligns both columns symmetrically;
    // the cell's own right margin stays inherited so switches
    // and chevrons keep their current trailing inset.
    margins.left = kCellMargin;
    margins.right = kCellMargin;
    cell.contentView.layoutMargins = margins;
    margins.right = cell.layoutMargins.right;
    cell.layoutMargins = margins;
    cell.textLabel.font = LCScaledFont(
        kLCDensitySmallName, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(
        kLCDensitySmallSub, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = LCUpdaterSecondaryTextColor();
    cell.detailTextLabel.numberOfLines = 2;
    if (cell.detailTextLabel.textAlignment == NSTextAlignmentRight) {
        // Right-side value (1 hour / 0) sat below the title:
        // 12pt detail baseline-aligns low. Larger value font
        // plus an explicit centerY pin centers it.
        cell.detailTextLabel.font = LCScaledFont(
            kLCDensitySmallName, UIFontWeightRegular);
        cell.detailTextLabel.numberOfLines = 1;
    }
    cell.imageView.image = nil; // callers that want an icon set it below
    LCUpdaterHideCellIconTile(cell);
    // Separator aligns with the text column (margin + 29pt
    // icon tile + 12pt gap), iOS Settings style.
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
    cell.backgroundColor = LCUpdaterPaperColor();
}

void LCUpdaterHideScrollEdgeEffects(UIScrollView *scrollView) {
    // Dynamic lookup keeps the iOS 15 deployment target building
    // against older SDKs; the selector guard turns a future
    // rename into a silent no-op instead of a crash.
    if (@available(iOS 26.0, *)) {
        for (NSString *edge in @[@"topEdgeEffect", @"bottomEdgeEffect",
                                 @"leftEdgeEffect", @"rightEdgeEffect"]) {
            SEL getter = NSSelectorFromString(edge);
            if (![scrollView respondsToSelector:getter]) {
                continue;
            }
            id effect = [scrollView valueForKey:edge];
            [effect setValue:@YES forKey:@"hidden"];
        }
    }
}

void LCUpdaterInstallSearch(UIViewController *host, BOOL embedded,
                            UISearchController **outSearch,
                            UISearchBar **outEmbeddedBar,
                            UISearchBar **outBar) {
    if (embedded) {
        // Plain search bar in the header stack, like Tweaks.
        // Tradeoff: no iOS search-suggestion list in embedded
        // mode; history is still recorded (Search button /
        // end editing) and suggestions still show in the modal
        // manager, which keeps the search controller below.
        UISearchBar *bar = [[UISearchBar alloc] init];
        bar.delegate = (id<UISearchBarDelegate>)host;
        bar.placeholder =
            LCLocalized(@"Search apps, bundle IDs, or sources");
        LCUpdaterStyleSearchBar(bar);
        [bar.heightAnchor constraintEqualToConstant:40].active = YES;
        @try {
            [bar setValue:LCLocalized(@"Cancel")
                   forKey:@"cancelButtonText"];
        } @catch (__unused NSException *exception) {
        }
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        if (outEmbeddedBar) { *outEmbeddedBar = bar; }
        if (outBar) { *outBar = bar; }
        return;
    }
    UISearchController *search =
        [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = (id<UISearchResultsUpdating>)host;
    search.delegate = (id<UISearchControllerDelegate>)host;
    search.searchBar.delegate = (id<UISearchBarDelegate>)host;
    LCUpdaterApplySearchSuggestions(search);
    search.obscuresBackgroundDuringPresentation = NO;
    search.automaticallyShowsCancelButton = YES;
    // System Cancel title follows the device language; pin it to
    // the UI language like the Done/Cancel bar buttons.
    @try {
        [search.searchBar setValue:LCLocalized(@"Cancel")
                            forKey:@"cancelButtonText"];
    } @catch (__unused NSException *exception) {
    }
    search.searchBar.placeholder =
        LCLocalized(@"Search apps, bundle IDs, or sources");
    LCUpdaterStyleSearchBar(search.searchBar);
    host.navigationItem.searchController = search;
    if (outSearch) { *outSearch = search; }
    if (outBar) { *outBar = search.searchBar; }
}


BOOL LCUpdaterSnapshotApplyCanRun(UIViewController *host) {
    return host.isViewLoaded && host.view.window &&
        LCUpdaterHostIsVisibleTop(host) &&
        !LCUpdaterHostTransitionCoordinator(host);
}
void LCUpdaterSnapshotGateScheduleFlush(
        UIViewController *host, LCUpdaterSnapshotApplyGate *gate,
        NSTimeInterval delay, void (^flush)(void)) {
    if (gate->scheduled) { return; }
    gate->scheduled = YES;
    __weak UIViewController *weakHost = host;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!weakHost) { return; }
        gate->scheduled = NO;
        flush();
    });
}
void LCUpdaterSnapshotGateFlush(
        UIViewController *host, LCUpdaterSnapshotApplyGate *gate,
        BOOL busy, BOOL provisionalBypassesThrottle,
        void (^apply)(LCUpdaterSnapshot *pending, BOOL provisional),
        void (^flush)(void)) {
    if (!gate->pending) { return; }
    // Pull-refresh / fling in progress: applying now rebuilds
    // menu + regroups/resolves every entry + reloads visible
    // rows while the list is rebounding under the spinner —
    // the semi-transparent row ghosting in Hui's 2026-12-25
    // video. Stash stays latest-only; flush once settled.
    if (busy) {
        LCUpdaterSnapshotGateScheduleFlush(host, gate, 0.3, flush);
        return;
    }
    if (!LCUpdaterSnapshotApplyCanRun(host)) {
        // Covered by a settled detail/modal: no appearance
        // hook fires for this page until it is uncovered;
        // re-check on a short timer while in a window.
        // Off-window (other tab) waits for viewDidAppear.
        if (host.isViewLoaded && host.view.window) {
            LCUpdaterSnapshotGateScheduleFlush(host, gate, 0.45, flush);
        }
        return;
    }
    NSTimeInterval since = gate->lastApplyAt
        ? -[gate->lastApplyAt timeIntervalSinceNow] : 1.0;
    if (since < 0.4 &&
        !(provisionalBypassesThrottle && gate->pendingProvisional)) {
        LCUpdaterSnapshotGateScheduleFlush(host, gate, 0.4 - since, flush);
        return;
    }
    LCUpdaterSnapshot *pending = gate->pending;
    BOOL provisional = gate->pendingProvisional;
    gate->pending = nil;
    gate->lastApplyAt = [NSDate date];
    gate->applying = YES;
    apply(pending, provisional);
    gate->applying = NO;
}
BOOL LCUpdaterSnapshotGateDefer(
        UIViewController *host, LCUpdaterSnapshotApplyGate *gate,
        LCUpdaterSnapshot *snapshot, BOOL provisional,
        BOOL hasSnapshot, BOOL manualRefreshInFlight, BOOL scrolling,
        BOOL provisionalBypassesThrottle,
        void (^endRefreshing)(void), void (^flush)(void)) {
    if (gate->applying || !host.isViewLoaded) {
        return NO;
    }
    BOOL firstPaint = !hasSnapshot && !host.view.window &&
        !LCUpdaterHostTransitionCoordinator(host);
    if (firstPaint) {
        gate->lastApplyAt = [NSDate date];
        return NO;
    }
    NSTimeInterval since = gate->lastApplyAt
        ? -[gate->lastApplyAt timeIntervalSinceNow] : 1.0;
    // During a manual pull-refresh, progressive publishes
    // (~every 150ms) must not apply at all, coalesced or
    // not: each apply regroups/resolves all entries, rebuilds
    // menu, clears the resolution cache and reloads visible
    // rows mid-rebound. Stash latest only; the settled final
    // snapshot applies once (manual completion clears the
    // in-flight flag first).
    // Scrolling counts as busy too: a progressive publish
    // landing mid-fling paid signature + name sort + menu
    // rebuild + reload on the main thread every ~700ms
    // (8000-app source still stuttered after applyFilter
    // moved off-main). Stash latest; flush settles it.
    if (!manualRefreshInFlight && !scrolling &&
        LCUpdaterSnapshotApplyCanRun(host) &&
        ((provisionalBypassesThrottle && provisional) || since >= 0.4)) {
        gate->lastApplyAt = [NSDate date];
        return NO;
    }
    gate->pending = snapshot;
    gate->pendingProvisional = provisional;
    // Visible page: keep the spinner up until the deferred
    // apply lands and reloads, then end it (applySnapshot
    // ends refreshing after applyFilter). Ending it here
    // started the bounce-back animation and the deferred
    // reload + offset restore fought it. Covered/off-window
    // still ends now so the control cannot stick.
    if (!LCUpdaterSnapshotApplyCanRun(host)) {
        endRefreshing();
    }
    id<UIViewControllerTransitionCoordinator> coordinator =
        LCUpdaterHostTransitionCoordinator(host);
    if (coordinator) {
        [coordinator animateAlongsideTransition:nil
                                     completion:^(
            __unused id<UIViewControllerTransitionCoordinatorContext> ctx) {
            flush();
        }];
    }
    LCUpdaterSnapshotGateScheduleFlush(host, gate,
        LCUpdaterSnapshotApplyCanRun(host) ? MAX(0.05, 0.4 - since) : 0.45,
        flush);
    return YES;
}

void LCUpdaterArmManualRefreshWatchdog(
        UIViewController *host, BOOL *inFlight,
        NSUInteger *generation, NSUInteger generationValue,
        NSDate *startedAt, NSTimeInterval delay, BOOL graceRechecked,
        BOOL (^serviceRefreshing)(void), void (^onExpire)(void),
        void (^rearm)(NSTimeInterval delay, BOOL graceRechecked)) {
    __weak UIViewController *weakHost = host;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!weakHost || *generation != generationValue ||
            !*inFlight) { return; }
        NSTimeInterval elapsed =
            [[NSDate date] timeIntervalSinceDate:startedAt];
        BOOL busy = serviceRefreshing();
        NSTimeInterval rearmDelay =
            LCUpdaterManualRefreshWatchdogRearmDelay(
                elapsed, busy, graceRechecked);
        if (rearmDelay >= 0) {
            rearm(rearmDelay, busy ? NO : YES);
            return;
        }
        LCLogWarn(@"Manual refresh watchdog expired after "
                  @"%.0fs (serviceBusy=%d); spinner ended, "
                  @"check continues in background",
                  elapsed, busy);
        *inFlight = NO;
        onExpire();
    });
}
NSUInteger LCUpdaterBeginManualRefreshOwnership(
        BOOL *inFlight, NSUInteger *generation,
        void (^arm)(NSUInteger generation)) {
    *inFlight = YES;
    NSUInteger value = ++*generation;
    arm(value);
    return value;
}

void LCUpdaterSearchBarTextDidChange(UISearchBar *searchBar,
                                    UISearchBar *embeddedBar,
                                    void (^applyQueryChange)(void)) {
    // Embedded plain bar only; the search controller path
    // already routes through updateSearchResultsForSearchController:.
    if (searchBar == embeddedBar) {
        applyQueryChange();
    }
}
void LCUpdaterSearchBarDidBeginEditing(UISearchBar *searchBar,
                                      UISearchBar *embeddedBar) {
    if (searchBar == embeddedBar) {
        [searchBar setShowsCancelButton:YES animated:YES];
    }
}
void LCUpdaterSearchBarDidEndEditing(UISearchBar *searchBar,
                                    UISearchBar *embeddedBar) {
    if (searchBar == embeddedBar) {
        [searchBar setShowsCancelButton:NO animated:YES];
    }
    // Record in both modes (deduped in the recorder):
    // modal blank-tap / Search-key resign used to skip
    // this and only record on search dismissal, which a
    // following Cancel cleared first.
    LCUpdaterRecordSearchQuery(searchBar.text);
}
void LCUpdaterSearchBarCancelClicked(UISearchBar *searchBar,
                                    UISearchBar *embeddedBar,
                                    UISearchController *search,
                                    NSUInteger *generation,
                                    void (^apply)(void)) {
    (*generation)++;
    searchBar.text = nil;
    if (searchBar == embeddedBar) {
        apply();
        [searchBar resignFirstResponder];
    } else if (search) {
        search.active = NO;
        apply();
    }
}
void LCUpdaterSearchBarSearchClicked(UISearchBar *searchBar,
                                    UISearchController *search) {
    LCUpdaterRecordSearchQuery(searchBar.text);
    if (search) {
        LCUpdaterApplySearchSuggestions(search);
    }
    // Both modes: modal (search controller) used to keep
    // the keyboard up on the Search key, unlike embedded
    // here and SourceDetail. Resigning keeps the search
    // active with its query; only the keyboard goes.
    [searchBar resignFirstResponder];
}
void LCUpdaterSearchControllerDidDismiss(
        UISearchController *searchController,
        UISearchController *search) {
    LCUpdaterRecordSearchQuery(searchController.searchBar.text);
    LCUpdaterApplySearchSuggestions(search);
}
void LCUpdaterSearchControllerDidSelectSuggestion(
        UISearchController *searchController,
        UISearchSuggestionItem *searchSuggestion,
        void (^updateResults)(UISearchController *searchController))
        API_AVAILABLE(ios(16.0)) {
    NSString *query = searchSuggestion.representedObject;
    if ([query isKindOfClass:[NSString class]]) {
        searchController.searchBar.text = query;
        updateResults(searchController);
        // Picking a suggestion is a finished search, like
        // the Search key: record it and drop the keyboard.
        LCUpdaterRecordSearchQuery(query);
        [searchController.searchBar resignFirstResponder];
    }
}
void LCUpdaterDebouncedSearchApply(NSString *queryText,
                                  NSUInteger *generation,
                                  BOOL (^isCurrent)(NSUInteger generation),
                                  void (^apply)(void)) {
    // Debounce typing; clearing the query applies immediately.
    NSUInteger value = ++*generation;
    if (LCUpdaterNormalizeBrowseQuery(queryText).length == 0) {
        apply();
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (isCurrent(value)) {
            apply();
        }
    });
}
void LCUpdaterHandleSearchBlankTap(UITapGestureRecognizer *tap,
                                  UISearchBar *searchBar) {
    if (!searchBar.isFirstResponder) {
        return;
    }
    UIView *view = tap.view;
    CGPoint point = [tap locationInView:view];
    BOOL onRow = NO;
    if ([view isKindOfClass:[UITableView class]]) {
        UITableView *tableView = (UITableView *)view;
        NSIndexPath *indexPath =
            [tableView indexPathForRowAtPoint:point];
        // The empty-state row is a row, so it used to count
        // as onRow and tapping "No matching apps" never
        // resigned. It has no navigation of its own (its
        // action buttons still fire: this tap never
        // consumes touches), so treat it as blank area.
        onRow = indexPath != nil &&
            ![[tableView cellForRowAtIndexPath:indexPath]
                isKindOfClass:[LCUpdaterEmptyCell class]];
    } else if ([view isKindOfClass:[UICollectionView class]]) {
        onRow = [(UICollectionView *)view
            indexPathForItemAtPoint:point] != nil;
    }
    if (!onRow) {
        [searchBar resignFirstResponder];
    }
}

UIButton *LCUpdaterMakeAppListMenuButton(NSString *accessibilityLabel,
                                        NSString *accessibilityHint) {
    LCUpdaterExpandedHitButton *button =
        [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeSystem];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.showsMenuAsPrimaryAction = YES;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [button setContentHuggingPriority:UILayoutPriorityRequired
                              forAxis:UILayoutConstraintAxisHorizontal];
    button.accessibilityLabel = accessibilityLabel;
    button.accessibilityHint = accessibilityHint;
    [button.heightAnchor constraintEqualToConstant:32].active = YES;
    [button.widthAnchor constraintEqualToConstant:36].active = YES;
    return button;
}
void LCUpdaterInstallAppListTopStack(
        UIViewController *host, BOOL nativeEmbedded,
        UISearchBar *searchBar, UIButton *menuButton,
        UIView *sortLayoutControl, UIButton *addButton,
        UIView *headerContainer, UIView *extraRow,
        UIView *pageHeader,
        CGFloat controlsRowSpacing,
        UIStackView **outTopStack,
        LCUpdaterTopBarCollapser **outCollapser) {
    NSMutableArray<UIView *> *topRows = [NSMutableArray array];
    // Prototype order: kicker/title/meta header first,
    // search below it (never search-first).
    if (nativeEmbedded && pageHeader) {
        [topRows addObject:pageHeader];
    }
    UIStackView *searchRow = nil;
    // Prototype final: no filter chips / control capsule beside
    // search. Filter, sort and layout stay reachable from the
    // funnel inside the search field (rightView, hidden while
    // editing so the clear button owns that spot); the layout
    // toggle is a submenu of that same menu. sortLayoutControl
    // is retained by the caller for its handler/state only.
    (void)sortLayoutControl;
    if (menuButton) {
        menuButton.frame = CGRectMake(0, 0, 36, 32);
        searchBar.searchTextField.rightView = menuButton;
        searchBar.searchTextField.rightViewMode =
            UITextFieldViewModeUnlessEditing;
    }
    if (nativeEmbedded) {
        // Search (+ Add on Discover) in the header area;
        // navigation bar is hidden in native mode.
        NSMutableArray<UIView *> *rowViews =
            [NSMutableArray arrayWithObject:searchBar];
        if (addButton) { [rowViews addObject:addButton]; }
        searchRow = [[UIStackView alloc]
            initWithArrangedSubviews:rowViews];
        searchRow.axis = UILayoutConstraintAxisHorizontal;
        searchRow.alignment = UIStackViewAlignmentCenter;
        searchRow.spacing = 8;
        // Align with Tweaks search row + segmented row: search
        // field leading ~16, "+" trailing 16 (was flush right).
        searchRow.directionalLayoutMargins =
            NSDirectionalEdgeInsetsMake(0, 8, 0, 16);
        searchRow.layoutMarginsRelativeArrangement = YES;
        searchRow.translatesAutoresizingMaskIntoConstraints = NO;
        [searchBar setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                   forAxis:UILayoutConstraintAxisHorizontal];
        [searchBar setContentHuggingPriority:UILayoutPriorityDefaultLow
                                      forAxis:UILayoutConstraintAxisHorizontal];
        [searchRow.heightAnchor constraintEqualToConstant:40].active = YES;
        [topRows addObject:searchRow];
    } else {
        // Modal: search lives in the nav bar, funnel inside it;
        // no separate controls row (prototype final).
        (void)controlsRowSpacing;
    }
    [topRows addObject:headerContainer];
    if (extraRow) {
        [topRows addObject:extraRow];
    }
    UIStackView *topStack = [[UIStackView alloc]
        initWithArrangedSubviews:topRows];
    topStack.axis = UILayoutConstraintAxisVertical;
    topStack.spacing = 4;
    topStack.translatesAutoresizingMaskIntoConstraints = NO;
    [host.view addSubview:topStack];
    if (outTopStack) { *outTopStack = topStack; }
    if (outCollapser) {
        *outCollapser = [[LCUpdaterTopBarCollapser alloc]
            initWithStack:topStack hostView:host.view
            collapsibleSearchRow:searchRow];
    }
}
void LCUpdaterInstallAppListSurfaces(
        UIViewController *host, UIStackView *topStack,
        CGFloat estimatedRowHeight, CGFloat sectionHeaderHeight,
        UITableView **outTableView,
        UICollectionView **outCollectionView,
        UIRefreshControl **outTableRefresh,
        UIRefreshControl **outCollectionRefresh) {
    UITableView *tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    tableView.translatesAutoresizingMaskIntoConstraints = NO;
    tableView.dataSource = (id<UITableViewDataSource>)host;
    tableView.delegate = (id<UITableViewDelegate>)host;
    tableView.prefetchDataSource =
        (id<UITableViewDataSourcePrefetching>)host;
    tableView.backgroundColor = LCUpdaterPaperColor();
    tableView.rowHeight = UITableViewAutomaticDimension;
    tableView.estimatedRowHeight = estimatedRowHeight;
    tableView.sectionHeaderHeight = sectionHeaderHeight;
    tableView.sectionFooterHeight = 12;
    // Delegate header heights are 40 titled / 12 untitled /
    // 0 hero; estimating the passed 12/24 clipped the
    // first row name under the header (Hui 2026-12-31).
    tableView.estimatedSectionHeaderHeight = 40;
    tableView.sectionHeaderTopPadding = 0;
    LCUpdaterHideScrollEdgeEffects(tableView);
    tableView.estimatedSectionFooterHeight = 12;
    tableView.tableHeaderView = nil;
    [tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [tableView registerClass:[LCUpdaterHeroCell class] forCellReuseIdentifier:@"hero"];
    [tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    UIRefreshControl *tableRefresh = [[UIRefreshControl alloc] init];
    [tableRefresh addTarget:host action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    tableView.refreshControl = tableRefresh;
    [host.view addSubview:tableView];

    UICollectionViewFlowLayout *flow = [[UICollectionViewFlowLayout alloc] init];
    flow.sectionInset = UIEdgeInsetsMake(12, 16, 16, 16);
    flow.minimumLineSpacing = 16;
    flow.minimumInteritemSpacing = 12;
    flow.headerReferenceSize = CGSizeZero;
    flow.footerReferenceSize = CGSizeZero;
    UICollectionView *collectionView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:flow];
    collectionView.translatesAutoresizingMaskIntoConstraints = NO;
    collectionView.dataSource = (id<UICollectionViewDataSource>)host;
    collectionView.delegate = (id<UICollectionViewDelegateFlowLayout>)host;
    collectionView.prefetchDataSource =
        (id<UICollectionViewDataSourcePrefetching>)host;
    collectionView.backgroundColor = LCUpdaterPaperColor();
    LCUpdaterHideScrollEdgeEffects(collectionView);
    collectionView.alwaysBounceVertical = YES;
    [collectionView registerClass:[LCUpdaterBrowseGridCell class] forCellWithReuseIdentifier:@"grid"];
    UIRefreshControl *collectionRefresh = [[UIRefreshControl alloc] init];
    [collectionRefresh addTarget:host action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    collectionView.refreshControl = collectionRefresh;
    [host.view addSubview:collectionView];
    // Three-way keyboard dismissal, same as Tweaks:
    // drag-scroll (OnDrag), blank-area tap, and Cancel.
    // Was None, so only the search key resigned and the
    // keyboard trapped the list.
    tableView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    collectionView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    for (UIScrollView *scrollView in
         @[tableView, collectionView]) {
        UITapGestureRecognizer *blankTap =
            [[UITapGestureRecognizer alloc]
                initWithTarget:host
                        action:@selector(handleBlankTap:)];
        blankTap.cancelsTouchesInView = NO;
        blankTap.delegate = (id<UIGestureRecognizerDelegate>)host;
        [scrollView addGestureRecognizer:blankTap];
    }

    UILayoutGuide *safe = host.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [topStack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:2],
        [topStack.leadingAnchor constraintEqualToAnchor:host.view.leadingAnchor],
        [topStack.trailingAnchor constraintEqualToAnchor:host.view.trailingAnchor],
        [tableView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [tableView.leadingAnchor constraintEqualToAnchor:host.view.leadingAnchor],
        [tableView.trailingAnchor constraintEqualToAnchor:host.view.trailingAnchor],
        [tableView.bottomAnchor constraintEqualToAnchor:host.view.bottomAnchor],
        [collectionView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [collectionView.leadingAnchor constraintEqualToAnchor:host.view.leadingAnchor],
        [collectionView.trailingAnchor constraintEqualToAnchor:host.view.trailingAnchor],
        [collectionView.bottomAnchor constraintEqualToAnchor:host.view.bottomAnchor]
    ]];
    if (outTableView) { *outTableView = tableView; }
    if (outCollectionView) { *outCollectionView = collectionView; }
    if (outTableRefresh) { *outTableRefresh = tableRefresh; }
    if (outCollectionRefresh) { *outCollectionRefresh = collectionRefresh; }
}


/// Collapsing search row, overlay design. The header stack
/// floats above the content: content scroll views extend under
/// it with contentInset.top = expanded header height + padding,
/// and that inset never changes while scrolling, so
/// pull-to-refresh and rubber-banding cannot fight the header.
/// Only the search row collapses (height 52 -> 0, alpha -> 0,
/// 0.25s) once the content scrolls down past 80pt; the summary
/// and pill rows stay put and slide up into its place. Scrolling
/// back to the top, or pulling down past the top, restores it.
/// Never collapses while search is active/focused or the query
/// is non-empty (the owning view controllers expand instead).
/// Modal mode has no search row in the stack (search controller
/// in the nav bar), so nothing collapses there.

@implementation LCUpdaterTopBarCollapser {
    __weak UIView *_stack;
    __weak UIView *_hostView;
    __weak UIView *_searchRow;
    NSLayoutConstraint *_searchHeightConstraint;
    CGFloat _searchExpandedHeight; // measured, 52 fallback
    BOOL _searchCollapsed;
    BOOL _searchAnimating;
    NSUInteger _searchAnimationGeneration;
    UIView *_backdrop;
    NSLayoutConstraint *_backdropBottom;
    NSHashTable<UIScrollView *> *_scrollViews;
    __weak UIScrollView *_trackedScrollView;
    CGFloat _lastOffset;
    CGFloat _expandedHeight; // full header incl. search row
    CGRect _keyboardFrame; // window coordinates, valid when _keyboardUp
    BOOL _keyboardUp;
}
- (instancetype)initWithStack:(UIView *)stack hostView:(UIView *)hostView
        collapsibleSearchRow:(UIView *)searchRow {
    self = [super init];
    if (self) {
        _stack = stack;
        _searchRow = searchRow;
        _searchExpandedHeight = 52;
        _searchRow.clipsToBounds = YES;
        _hostView = hostView;
        _scrollViews = [NSHashTable weakObjectsHashTable];
        stack.backgroundColor = [UIColor clearColor];
        // Solid backdrop behind the stack, same color as the
        // page: content scrolling under the transparent header
        // gaps otherwise shows through as ghost text between
        // the pills (beta.11 videos). Blur material (beta.12)
        // ghosted its stale snapshot on foreground return and
        // read as a gray band split from the black page below
        // in dark mode (beta.12 video) — solid grouped matches
        // top and bottom exactly.
        _backdrop = [[UIView alloc] init];
        _backdrop.backgroundColor =
            LCUpdaterPaperColor();
        _backdrop.opaque = YES;
        _backdrop.translatesAutoresizingMaskIntoConstraints = NO;
        _backdrop.userInteractionEnabled = NO;
        [hostView insertSubview:_backdrop belowSubview:stack];
        _backdropBottom = [_backdrop.bottomAnchor
            constraintEqualToAnchor:stack.bottomAnchor constant:4];
        [NSLayoutConstraint activateConstraints:@[
            [_backdrop.topAnchor constraintEqualToAnchor:hostView.topAnchor],
            [_backdrop.leadingAnchor constraintEqualToAnchor:hostView.leadingAnchor],
            [_backdrop.trailingAnchor constraintEqualToAnchor:hostView.trailingAnchor],
            _backdropBottom,
        ]];
        // Search keyboard: bottom inset must grow while it is up
        // (last results reachable) and restore when it hides.
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(keyboardWillChangeFrame:)
                name:UIKeyboardWillChangeFrameNotification object:nil];
    }
    return self;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
/// Every page owns a collapser and every one receives the
/// keyboard notification; only the visible page's instance
/// may apply insets. Offscreen / unselected-tab / covered
/// instances applying them animated layout and shifted
/// scroll offsets on pages the keyboard does not belong to.
- (BOOL)hostIsKeyboardRelevant {
    if (!_hostView.window || !_hostView.window.isKeyWindow ||
        _hostView.hidden || _hostView.alpha < 0.01) {
        return NO;
    }
    UIViewController *controller = nil;
    for (UIResponder *responder = _hostView; responder;
         responder = responder.nextResponder) {
        if ([responder isKindOfClass:[UIViewController class]]) {
            controller = (UIViewController *)responder;
            break;
        }
    }
    if (!controller) {
        return YES;
    }
    // Covered by a modal presented above the window root
    // (manager sheet over the native tab, a sheet over the
    // manager): only instances inside that top controller
    // are relevant. A presented search controller is the
    // page's own search, so it does not cover the page.
    UIViewController *top =
        _hostView.window.rootViewController;
    while (top.presentedViewController) {
        top = top.presentedViewController;
    }
    if (top && top != _hostView.window.rootViewController &&
        ![top isKindOfClass:[UISearchController class]]) {
        BOOL insideTop = NO;
        for (UIViewController *ancestor = controller; ancestor;
             ancestor = ancestor.parentViewController) {
            if (ancestor == top) {
                insideTop = YES;
                break;
            }
        }
        if (!insideTop) {
            return NO;
        }
    }
    for (UIViewController *ancestor = controller; ancestor;
         ancestor = ancestor.parentViewController) {
        UIViewController *presented =
            ancestor.presentedViewController;
        if (presented && !presented.isBeingDismissed &&
            ![presented isKindOfClass:[UISearchController class]]) {
            return NO;
        }
        UIViewController *parent = ancestor.parentViewController;
        if ([parent isKindOfClass:[UINavigationController class]] &&
            ((UINavigationController *)parent).topViewController !=
                ancestor) {
            return NO;
        }
        if ([parent isKindOfClass:[UITabBarController class]] &&
            ((UITabBarController *)parent).selectedViewController !=
                ancestor) {
            return NO;
        }
    }
    return YES;
}
- (void)keyboardWillChangeFrame:(NSNotification *)note {
    CGRect frame =
        [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    // State always updates, so a page becoming visible
    // later applies the current keyboard inset on its next
    // layout (refreshMetrics); only the inset application
    // is gated to the relevant instance.
    _keyboardFrame = frame;
    // A frame starting at/below the screen bottom is the hidden
    // keyboard (hide animates it off-screen).
    _keyboardUp = CGRectGetMinY(frame) <
        CGRectGetHeight(UIScreen.mainScreen.bounds) - 1;
    if (![self hostIsKeyboardRelevant]) {
        return;
    }
    NSTimeInterval duration =
        [note.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    if (duration > 0) {
        [UIView animateWithDuration:duration animations:^{
            [self applyInsets];
        }];
    } else {
        [self applyInsets];
    }
}
- (void)registerScrollView:(UIScrollView *)scrollView {
    // We own contentInset.top; automatic adjustment adds the safe
    // area again on first layout, then drops it after refresh,
    // making content jump between entry and refreshed states.
    scrollView.contentInsetAdjustmentBehavior =
        UIScrollViewContentInsetAdjustmentNever;
    [_scrollViews addObject:scrollView];
    [self refreshMetrics];
    // Rest at the top under the expanded header from first display.
    if (scrollView.contentOffset.y > -scrollView.adjustedContentInset.top) {
        scrollView.contentOffset =
            CGPointMake(scrollView.contentOffset.x,
                        -scrollView.adjustedContentInset.top);
    }
}
/// Header top padding (2) + gap below header (2); must match the
/// topStack top constraint in the owning view controllers.
- (CGFloat)topInset {
    return LCUpdaterCollapseTopInset(_expandedHeight);
}
/// How far the floating tab bar intrudes into the host view from
/// the bottom. Measured from the bar itself (its height/position
/// changes with iOS version and Dynamic Type), not a constant:
/// the host's safe-area inset alone does not always cover a
/// floating bar. 0 when there is no visible tab bar in the window.
- (CGFloat)tabBarOverlap {
    // Max overlap over every visible tab bar: the first BFS
    // hit can be a stale bar (overlay mode keeps several in
    // the window), which under-inset the scroll content and
    // left the last row trapped under the floating bar.
    // Discovery is cached (LCUpdaterTabBarOverlapInView):
    // this runs from applyInsets on every layout pass.
    return LCUpdaterTabBarOverlapInView(_hostView, nil);
}
- (CGFloat)bottomInset {
    CGFloat keyboardOverlap = 0;
    // Relevance is re-checked here, not only in the keyboard
    // notification: refreshMetrics / applyInsets run on every
    // layout pass of every page, so an offscreen / covered /
    // unselected page used to apply the (stale) keyboard inset
    // anyway, shifting its scroll content under the page the
    // keyboard actually belongs to. A page that becomes
    // relevant applies the current frame on its next layout.
    if (_keyboardUp && _hostView.window &&
        [self hostIsKeyboardRelevant]) {
        CGRect keyboardInHost =
            [_hostView convertRect:_keyboardFrame fromView:nil];
        // Floating / split keyboard beside the host (no
        // x-overlap) reserves no bottom inset.
        BOOL overlapsHorizontally =
            CGRectGetMaxX(keyboardInHost) >
                CGRectGetMinX(_hostView.bounds) &&
            CGRectGetMinX(keyboardInHost) <
                CGRectGetMaxX(_hostView.bounds);
        if (overlapsHorizontally) {
            keyboardOverlap = MIN(
                CGRectGetHeight(_hostView.bounds),
                MAX(0, CGRectGetHeight(_hostView.bounds) -
                    CGRectGetMinY(keyboardInHost)));
        }
    }
    return LCUpdaterCollapseBottomInset(_hostView.safeAreaInsets.bottom,
                                        [self tabBarOverlap],
                                        keyboardOverlap);
}
- (void)applyInsets {
    CGFloat inset = [self topInset];
    CGFloat bottomInset = [self bottomInset];
    BOOL insetChanged = NO;
    for (UIScrollView *scrollView in _scrollViews) {
        // UIRefreshControl temporarily inflates contentInset.top
        // while refreshing; never clobber it mid-refresh. The next
        // layout pass re-applies. The bottom inset is ours alone
        // and still applies mid-refresh.
        BOOL refreshing = scrollView.refreshControl.isRefreshing;
        if (inset > 0 && !refreshing &&
            fabs(scrollView.contentInset.top - inset) > 0.5) {
            UIEdgeInsets contentInset = scrollView.contentInset;
            contentInset.top = inset;
            scrollView.contentInset = contentInset;
            insetChanged = YES;
        }
        if (fabs(scrollView.contentInset.bottom - bottomInset) > 0.5) {
            UIEdgeInsets contentInset = scrollView.contentInset;
            contentInset.bottom = bottomInset;
            scrollView.contentInset = contentInset;
        }
        UIEdgeInsets indicatorInsets = scrollView.verticalScrollIndicatorInsets;
        BOOL indicatorChanged = NO;
        if (inset > 0 && !refreshing &&
            fabs(indicatorInsets.top - inset) > 0.5) {
            indicatorInsets.top = inset;
            indicatorChanged = YES;
        }
        if (fabs(indicatorInsets.bottom - bottomInset) > 0.5) {
            indicatorInsets.bottom = bottomInset;
            indicatorChanged = YES;
        }
        if (indicatorChanged) {
            scrollView.verticalScrollIndicatorInsets = indicatorInsets;
        }
    }
    if (insetChanged && _trackedScrollView) {
        // Changing contentInset.top shifts offsetOf: (contentOffset
        // is invariant, adjustedContentInset is not). Resync the
        // baseline so the inset delta is not read as a scroll delta
        // on the next handleScrollView:.
        _lastOffset = [self offsetOf:_trackedScrollView];
    }
}
- (void)refreshMetrics {
    // Content views are added after the collapser is created;
    // keep backdrop + stack above them. Guarded: this runs on
    // every layout pass, and bringSubviewToFront: reorders +
    // invalidates even when already front.
    NSArray<UIView *> *hostSubviews = _hostView.subviews;
    if (hostSubviews.lastObject != _stack ||
        (hostSubviews.count > 1 &&
         hostSubviews[hostSubviews.count - 2] != _backdrop)) {
        [_hostView bringSubviewToFront:_backdrop];
        [_hostView bringSubviewToFront:_stack];
    }
    if (_searchAnimating) {
        // Mid-animation layout passes land here every frame;
        // the expanded height (and with it the content inset)
        // must not chase the shrinking stack.
        [self applyInsets];
        return;
    }
    if (_searchRow && !_searchCollapsed &&
        !_searchHeightConstraint.active &&
        CGRectGetHeight(_searchRow.bounds) > 1) {
        _searchExpandedHeight = CGRectGetHeight(_searchRow.bounds);
    }
    CGFloat height = _stack.bounds.size.height;
    if (height < 1) {
        // Pre-layout (registration in viewDidLoad): fit at host width
        // so the content inset is set before first display.
        CGFloat width = _hostView.bounds.size.width;
        if (width < 1) {
            return;
        }
        height = [_stack systemLayoutSizeFittingSize:CGSizeMake(width, 0)
            withHorizontalFittingPriority:UILayoutPriorityRequired
            verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height;
        if (height < 1) {
            return;
        }
    }
    // Full expanded height even while the search row is
    // collapsed: the content inset reserves the search row's
    // space permanently, so collapsing only reveals content
    // underneath instead of shifting it.
    if (_searchCollapsed) {
        height += _searchExpandedHeight;
    }
    _expandedHeight = height;
    // Same-value writes every layout pass can re-dirty
    // layout; only write on change (applyInsets already
    // guards its writes the same way).
    if (!CGAffineTransformIsIdentity(_stack.transform)) {
        _stack.transform = CGAffineTransformIdentity;
    }
    if (_stack.alpha != 1) { _stack.alpha = 1; }
    if (_stack.hidden) { _stack.hidden = NO; }
    if (_backdropBottom.constant != 4) {
        _backdropBottom.constant = 4;
    }
    [self applyInsets];
}
/// Current on-screen search-row height, presentation layer
/// first so reversing a mid-flight animation starts where the
/// row actually is, not where it was headed.
- (CGFloat)shownSearchHeight {
    CALayer *presentation = _searchRow.layer.presentationLayer;
    CGFloat shown = presentation
        ? CGRectGetHeight(presentation.bounds)
        : CGRectGetHeight(_searchRow.bounds);
    if (_searchAnimating) {
        // Reversing mid-flight (incl. near the collapsed end,
        // shown ~0): report where the row actually is. The
        // expanded-height fallback snapped it full-height for
        // the first reversed frame, then animated from there.
        return MIN(MAX(shown, 0), _searchExpandedHeight);
    }
    return shown > 0.5 ? shown : _searchExpandedHeight;
}
- (void)collapseSearchAnimated {
    if (!_searchRow || _searchCollapsed) {
        return;
    }
    CGFloat shown = [self shownSearchHeight];
    if (!_searchAnimating && shown > 1) {
        _searchExpandedHeight = shown;
    }
    _searchCollapsed = YES;
    _searchRow.userInteractionEnabled = NO;
    _searchRow.accessibilityElementsHidden = YES;
    if (!_searchHeightConstraint) {
        _searchHeightConstraint =
            [_searchRow.heightAnchor constraintEqualToConstant:shown];
    }
    _searchHeightConstraint.constant = shown;
    _searchHeightConstraint.active = YES;
    [_hostView layoutIfNeeded];
    NSUInteger generation = ++_searchAnimationGeneration;
    _searchAnimating = YES;
    [UIView animateWithDuration:
                UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.25
        delay:0
        options:UIViewAnimationOptionCurveEaseInOut |
                UIViewAnimationOptionBeginFromCurrentState
        animations:^{
            self->_searchHeightConstraint.constant = 0;
            // No alpha fade: the translucent row over the
            // section header sliding under it read as double
            // text (Hui video 2026-12-26). Height clip alone
            // (clipsToBounds) is a clean collapse.
            [self->_hostView layoutIfNeeded];
        } completion:^(__unused BOOL finished) {
            if (generation == self->_searchAnimationGeneration) {
                self->_searchAnimating = NO;
            }
        }];
}
- (void)expandAnimated:(BOOL)animated {
    if (_trackedScrollView) {
        _lastOffset = [self offsetOf:_trackedScrollView];
    }
    if (!_searchRow || (!_searchCollapsed && !_searchAnimating)) {
        return;
    }
    BOOL wasCollapsed = _searchCollapsed;
    _searchCollapsed = NO;
    _searchRow.userInteractionEnabled = YES;
    _searchRow.accessibilityElementsHidden = NO;
    if (!animated) {
        _searchAnimationGeneration++;
        _searchAnimating = NO;
        // Layout animations live on every header subview's
        // layer, not just the search row's.
        NSMutableArray<UIView *> *queue =
            [NSMutableArray arrayWithObject:_stack];
        for (NSUInteger head = 0; head < queue.count; head++) {
            UIView *view = queue[head];
            [view.layer removeAllAnimations];
            [queue addObjectsFromArray:view.subviews];
        }
        _searchHeightConstraint.active = NO;
        _searchRow.alpha = 1;
        _backdrop.alpha = 1;
        [_hostView layoutIfNeeded];
        return;
    }
    if (!wasCollapsed) {
        return;
    }
    CGFloat shown = [self shownSearchHeight];
    if (!_searchHeightConstraint) {
        _searchHeightConstraint =
            [_searchRow.heightAnchor constraintEqualToConstant:shown];
    }
    _searchHeightConstraint.constant = shown;
    _searchHeightConstraint.active = YES;
    [_hostView layoutIfNeeded];
    NSUInteger generation = ++_searchAnimationGeneration;
    _searchAnimating = YES;
    [UIView animateWithDuration:
                UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.25
        delay:0
        options:UIViewAnimationOptionCurveEaseInOut |
                UIViewAnimationOptionBeginFromCurrentState
        animations:^{
            self->_searchHeightConstraint.constant =
                self->_searchExpandedHeight;
            self->_searchRow.alpha = 1;
            [self->_hostView layoutIfNeeded];
        } completion:^(__unused BOOL finished) {
            if (generation != self->_searchAnimationGeneration) {
                return;
            }
            self->_searchAnimating = NO;
            if (!self->_searchCollapsed) {
                // Back to natural height so Dynamic Type can
                // resize the row again.
                self->_searchHeightConstraint.active = NO;
                [self->_hostView layoutIfNeeded];
            }
        }];
}
- (CGFloat)offsetOf:(UIScrollView *)scrollView {
    return scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
}
static BOOL LCUpdaterViewTreeHasFirstResponder(UIView *view) {
    if (view.isFirstResponder) {
        return YES;
    }
    for (UIView *subview in view.subviews) {
        if (LCUpdaterViewTreeHasFirstResponder(subview)) {
            return YES;
        }
    }
    return NO;
}

- (void)handleScrollView:(UIScrollView *)scrollView {
    // Never collapse the search row away while typing. This
    // runs on every scroll event: the old version BFS-walked
    // the whole header stack with a fresh NSMutableArray per
    // event. The search field is the only text input in the
    // header, so walk just its row, allocation-free.
    // Backdrop fade first: pull-to-refresh while the search
    // keyboard is up still needs the spinner visible; the
    // first-responder early return below used to skip it.
    {
        CGFloat fadeOffset = [self offsetOf:scrollView];
        CGFloat backdropAlpha = fadeOffset < -8
            ? MAX(0, 1 + fadeOffset / 60.0) : 1;
        if (fabs(_backdrop.alpha - backdropAlpha) > 0.001) {
            _backdrop.alpha = backdropAlpha;
        }
    }
    if (_searchRow &&
        LCUpdaterViewTreeHasFirstResponder(_searchRow)) {
        _lastOffset = [self offsetOf:scrollView];
        [self expandAnimated:YES];
        return;
    }
    if (scrollView.hidden) {
        // The off-layout scroll view (table vs collection) still
        // fires scroll events on reload/content-size changes; it
        // must not drive the header. Keep its baseline current so
        // unhiding does not read as a delta.
        if (scrollView == _trackedScrollView) {
            _lastOffset = [self offsetOf:scrollView];
        }
        return;
    }
    CGFloat offset = [self offsetOf:scrollView];
    _lastOffset = offset;
    // Pull-to-refresh spinner sits in the scroll view under the
    // opaque backdrop; fade the backdrop out while overscrolled
    // past the top so the spinner is visible, restore at rest.
    // Same-value alpha writes every scroll event still
    // dirty the layer tree; write only on change.
    CGFloat backdropAlpha = offset < -8
        ? MAX(0, 1 + offset / 60.0) : 1;
    if (fabs(_backdrop.alpha - backdropAlpha) > 0.001) {
        _backdrop.alpha = backdropAlpha;
    }
    if (scrollView != _trackedScrollView) {
        // Layout switch (table <-> collection): evaluate the new
        // scroll view's resting position instead of reading its
        // offset as a delta from the other one.
        _trackedScrollView = scrollView;
    }
    [self evaluateOffset:offset];
}
/// Threshold verdict shared by scroll and scroll-end: past
/// 80pt the search row collapses; back at the top (or a
/// deliberate pull-down past it) restores it. Between the two
/// the current state sticks, so the row does not flap.
- (void)evaluateOffset:(CGFloat)offset {
    if (!_searchRow) {
        return;
    }
    if (offset <= LCUpdaterCollapseNearTopOffset ||
        offset < LCUpdaterCollapsePullDownRestoreOffset) {
        [self expandAnimated:YES];
    } else if (offset > 80) {
        [self collapseSearchAnimated];
    }
}
- (void)snapScrollView:(UIScrollView *)scrollView
              velocity:(__unused CGPoint)velocity {
    [self evaluateOffset:[self offsetOf:scrollView]];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                    willDecelerate:(BOOL)decelerate
                         velocity:(CGPoint)velocity {
    if (!decelerate) {
        [self snapScrollView:scrollView velocity:velocity];
    }
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self snapScrollView:scrollView velocity:CGPointZero];
}
@end

NSString *LCUpdaterHostLocalizedString(NSString *key, NSString *fallback) {
    Class defaults = [NSUserDefaults class];
    SEL selector = NSSelectorFromString(@"lcMainBundle");
    if (![defaults respondsToSelector:selector]) {
        return fallback;
    }
    NSBundle *bundle = ((id (*)(id, SEL))objc_msgSend)(defaults, selector);
    if (![bundle isKindOfClass:[NSBundle class]]) {
        return fallback;
    }
    NSString *title = [bundle localizedStringForKey:key value:fallback table:nil];
    return title.length ? title : fallback;
}

BOOL LCUpdaterHostTitleMatches(NSString *title, NSString *key, NSString *fallback) {
    if (!title.length) {
        return NO;
    }
    if ([title caseInsensitiveCompare:key] == NSOrderedSame ||
        [title caseInsensitiveCompare:fallback] == NSOrderedSame) {
        return YES;
    }
    NSString *localized = LCUpdaterHostLocalizedString(key, fallback);
    return localized.length > 0 && [title caseInsensitiveCompare:localized] == NSOrderedSame;
}

BOOL LCUpdaterHostTitleIsAppList(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.appList.myApps", @"My Apps") ||
           LCUpdaterHostTitleMatches(title, @"lc.tabView.apps", @"Apps");
}

BOOL LCUpdaterHostTitleIsSources(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.tabView.sources", @"Sources");
}

BOOL LCUpdaterHostTitleIsTweaks(NSString *title) {
    return LCUpdaterHostTitleMatches(title, @"lc.tabView.tweaks", @"Tweaks");
}

UIViewController *LCUpdaterFindSelectedHostingController(UIViewController *controller,
                                                                 BOOL *outPushedDetail) {
    if (!controller) {
        return nil;
    }
    if ([controller isKindOfClass:[UITabBarController class]]) {
        UIViewController *selected = ((UITabBarController *)controller).selectedViewController;
        return selected && selected != controller
            ? LCUpdaterFindSelectedHostingController(selected, outPushedDetail)
            : nil;
    }
    if ([controller isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)controller;
        if (nav.viewControllers.count > 1) {
            if (outPushedDetail) {
                *outPushedDetail = YES;
            }
            return nav.topViewController;
        }
        if (nav.viewControllers.count == 0) {
            return nil;
        }
        UIViewController *top = nav.topViewController;
        if (!top || top == controller) {
            return nil;
        }
        return LCUpdaterFindSelectedHostingController(top, outPushedDetail);
    }
    // SwiftUI may host its NavigationView inside a hosting controller rather
    // than making the navigation controller the tab's direct child. Descend
    // into an embedded navigation/tab controller before accepting a hosting
    // controller, so a pushed detail page cannot be mistaken for a root tab.
    for (UIViewController *child in controller.childViewControllers) {
        if ([child isKindOfClass:[UINavigationController class]] ||
            [child isKindOfClass:[UITabBarController class]]) {
            UIViewController *found = LCUpdaterFindSelectedHostingController(child, outPushedDetail);
            if (found) {
                return found;
            }
        }
    }
    if ([NSStringFromClass(controller.class) containsString:@"HostingController"]) {
        return controller;
    }
    for (UIViewController *child in controller.childViewControllers) {
        UIViewController *found = LCUpdaterFindSelectedHostingController(child, outPushedDetail);
        if (found) {
            return found;
        }
    }
    return nil;
}

/// Native-tab embedded root pages: segmented switcher already
/// names the page, so no X / title / refresh header row
/// (pull-to-refresh stays). Modal sheet keeps them.
id<LCUpdaterPageContainer> LCUpdaterPluginContainer(UIViewController *controller) {
    for (UIViewController *current = controller; current;
         current = current.parentViewController) {
        if ([current.restorationIdentifier
                isEqualToString:@"LCUpdaterRoot"] &&
            [current conformsToProtocol:@protocol(LCUpdaterPageContainer)]) {
            return (id<LCUpdaterPageContainer>)current;
        }
    }
    return nil;
}

BOOL LCUpdaterIsNativeEmbedded(UIViewController *controller) {
    for (UIViewController *current = controller; current;
         current = current.parentViewController) {
        if ([current.restorationIdentifier
                isEqualToString:@"LCUpdaterNativeTab"]) {
            return YES;
        }
    }
    return NO;
}

/// Native root pages: hide the (empty) navigation bar so no
/// blank title row sits above search/content; pushed detail
/// pages get it back when the root disappears.
void LCUpdaterSyncRootNavigationBar(UIViewController *controller,
                                    BOOL appearing, BOOL animated) {
    if (!LCUpdaterIsNativeEmbedded(controller)) {
        return;
    }
    // Showing the bar for a pushed page must NOT animate:
    // frame sampling (2026-12-26) showed the detail view's
    // safeAreaInsets.top held at 54 for the whole push and
    // snapping to 64 in the first frame after the transition
    // ended, jumping pinned content 10pt (the visible
    // jitter). Unhiding instantly puts the safe area at its
    // final value before the transition's first frame.
    // Hiding on pop keeps the caller's animation.
    [controller.navigationController
        setNavigationBarHidden:appearing
                      animated:appearing ? animated : NO];
}

/// Cached floating-tab-bar discovery shared by the native-tab
/// container and the top collapser. Both used to BFS the whole
/// window (depth 8, one array + NSNumber per node) on EVERY
/// layout pass; push/pop transitions lay out per frame while
/// the nav bar shows/hides, so the walk ran dozens of times
/// inside one transition on the main thread. Bars are cached
/// weakly for 1s per window; overlap itself is recomputed
/// from live frames each call, and a cache whose bars all left
/// the window rediscovers immediately. A non-empty cache
/// lives 5s (bars still in the same window under the same
/// root controller cannot be joined by a new bar without
/// a root/window change); an empty cache stays at 1s so a
/// bar appearing in a bar-less window is picked up fast.
CGFloat LCUpdaterTabBarOverlapInView(UIView *hostView,
                                     UIView *excludedSubtree) {
    UIWindow *window = hostView.window;
    if (!hostView || !window) {
        return 0;
    }
    static NSHashTable<UITabBar *> *cachedBars;
    static __weak UIWindow *cachedWindow;
    static __weak UIViewController *cachedRoot;
    static NSTimeInterval lastDiscovery;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    // Empty result caches too (no tab bar in this window):
    // otherwise the walk repeats on every layout pass.
    NSTimeInterval cacheTTL = cachedBars.count > 0 ? 5.0 : 1.0;
    BOOL cacheUsable = cachedBars &&
        cachedWindow == window &&
        cachedRoot == window.rootViewController &&
        now - lastDiscovery < cacheTTL;
    if (cacheUsable && cachedBars.count > 0) {
        cacheUsable = NO;
        for (UITabBar *bar in cachedBars) {
            if (bar.window == window) {
                cacheUsable = YES;
                break;
            }
        }
    }
    if (!cacheUsable) {
        if (!cachedBars) {
            cachedBars = [NSHashTable weakObjectsHashTable];
        }
        [cachedBars removeAllObjects];
        // Level-order walk, allocation-light: two frontier
        // arrays swapped per depth, no per-node containers.
        NSMutableArray<UIView *> *frontier =
            [NSMutableArray arrayWithObject:window];
        for (NSUInteger depth = 0; depth <= 8 && frontier.count;
             depth++) {
            NSMutableArray<UIView *> *next =
                depth < 8 ? [NSMutableArray array] : nil;
            for (UIView *view in frontier) {
                if ([view isKindOfClass:[UITabBar class]]) {
                    [cachedBars addObject:(UITabBar *)view];
                }
                if (next) {
                    [next addObjectsFromArray:view.subviews];
                }
            }
            frontier = next;
        }
        cachedWindow = window;
        cachedRoot = window.rootViewController;
        lastDiscovery = now;
    }
    CGFloat overlap = 0;
    for (UITabBar *bar in cachedBars) {
        if (bar.window != window || bar.hidden ||
            bar.alpha <= 0.01 ||
            (excludedSubtree &&
             [bar isDescendantOfView:excludedSubtree])) {
            continue;
        }
        // Relevance, not just presence: the cache holds
        // every bar in the window (host, modal manager,
        // plugin), and MAX over all of them let a wrong
        // bar set this host's inset — e.g. the host bar
        // behind a sheet counted for the sheet's page, or
        // a bar in another branch with no x-overlap. The
        // bar must overlap the host horizontally, intrude
        // into its bottom region, and not sit behind the
        // host's branch (a bar the host covers cannot
        // intrude into it).
        if (!LCUpdaterViewIsInFrontOfView(bar, hostView) &&
            ![hostView isDescendantOfView:bar.superview ?: bar]) {
            continue;
        }
        CGRect barInHost = [bar convertRect:bar.bounds
                                     toView:hostView];
        if (!isfinite(barInHost.origin.x) ||
            !isfinite(barInHost.origin.y) ||
            CGRectGetMaxX(barInHost) <=
                CGRectGetMinX(hostView.bounds) ||
            CGRectGetMinX(barInHost) >=
                CGRectGetMaxX(hostView.bounds)) {
            continue;
        }
        CGFloat candidate =
            CGRectGetHeight(hostView.bounds) -
            CGRectGetMinY(barInHost);
        if (candidate <= 0 ||
            CGRectGetMaxY(barInHost) <=
                CGRectGetHeight(hostView.bounds) -
                    (CGRectGetHeight(barInHost) + 40)) {
            continue; // above / not reaching the bottom
        }
        // A bar mostly off-screen (hidden by a push / sheet)
        // intrudes by at most its own height; clamp nonsense
        // from mid-animation frames.
        candidate = MIN(candidate,
                        CGRectGetHeight(barInHost) + 40);
        overlap = MAX(overlap, candidate);
    }
    return overlap;
}

/// Ghosting after page switches / returning from background:
/// stale layers from the previous page can linger over
/// transparent regions. Force a full layout + display pass.
void LCUpdaterForceRedrawView(UIView *view) {
    if (!view) { return; }
    // Coalesce duplicate foreground triggers (WillEnter-
    // Foreground + DidBecomeActive both fire on one return,
    // and a sheet + its container can both ask): one dirty
    // pass per view per 0.5s is the same redraw.
    static __weak UIView *lastRedrawnView;
    static NSTimeInterval lastRedrawAt;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (lastRedrawnView == view && now - lastRedrawAt < 0.5) {
        return;
    }
    lastRedrawnView = view;
    lastRedrawAt = now;
    // Layout once from the root (it propagates); display
    // only where content is actually drawn by the view.
    // The old walk marked EVERY node + layer needsDisplay,
    // so the first foreground frame re-rasterized the whole
    // tree (all label text included). Ghosting came from
    // stale layers over transparent regions: the opaque
    // correction below plus the root display pass cover it;
    // UIKit text controls keep their layer contents.
    [view setNeedsLayout];
    [view setNeedsDisplay];
    [view.layer setNeedsDisplay];
    static NSMutableDictionary<NSNumber *, NSNumber *>
        *drawsCustomContent;
    static dispatch_once_t drawsOnce;
    dispatch_once(&drawsOnce, ^{
        drawsCustomContent = [NSMutableDictionary dictionary];
    });
    // Breadth-first: when the budget runs out on a huge
    // tree, shallow (visible container) nodes have all
    // been processed; the old DFS stack spent the whole
    // budget down one deep branch and left siblings —
    // including the ghosting surface — untouched.
    NSMutableArray<UIView *> *queue =
        [NSMutableArray arrayWithObject:view];
    NSUInteger head = 0;
    NSUInteger budget = 4000;
    while (head < queue.count && budget > 0) {
        UIView *node = queue[head++];
        budget--;
        if (node != view) {
            NSNumber *classKey =
                @((uintptr_t)[node class]);
            NSNumber *custom = drawsCustomContent[classKey];
            if (!custom) {
                BOOL draws =
                    class_getMethodImplementation(
                        [node class], @selector(drawRect:)) !=
                    class_getMethodImplementation(
                        [UIView class], @selector(drawRect:)) &&
                    ![node isKindOfClass:[UILabel class]] &&
                    ![node isKindOfClass:[UIButton class]] &&
                    ![node isKindOfClass:[UITextField class]] &&
                    ![node isKindOfClass:[UITextView class]] &&
                    ![node isKindOfClass:
                        [UISegmentedControl class]];
                custom = @(draws);
                drawsCustomContent[classKey] = custom;
            }
            if (custom.boolValue) {
                [node setNeedsDisplay];
            }
            // Opaque correction is downgrade-only, and
            // only for plain views whose background is
            // transparent: deriving opaque from
            // backgroundColor alone flipped semantics both
            // ways — opaque-content views with no
            // background (image/custom-drawn) lost opaque,
            // and rounded/transparent-drawn views with an
            // opaque background gained it (black corners /
            // stale compositing). Never upgrade here.
            BOOL plainTransparent =
                !custom.boolValue &&
                ![node isKindOfClass:[UIImageView class]] &&
                ![node isKindOfClass:[UIVisualEffectView class]] &&
                ![node isKindOfClass:[UIControl class]] &&
                (!node.backgroundColor ||
                 CGColorGetAlpha(
                     node.backgroundColor.CGColor) < 0.999);
            if (plainTransparent && node.opaque) {
                node.opaque = NO;
            }
        }
        // Hidden / faded / empty / offscreen subtrees
        // cannot ghost; pruning them keeps the budget
        // for what is on screen (table cells below the
        // fold were the usual budget sink).
        for (UIView *sub in node.subviews) {
            if (!sub.hidden && sub.alpha > 0.01 &&
                !CGRectIsEmpty(sub.bounds) &&
                CGRectIntersectsRect(sub.frame, node.bounds)) {
                [queue addObject:sub];
            }
        }
    }
}

UIView *LCUpdaterFlexibleSpacer(void) {
    UIView *spacer = [[UIView alloc] init];
    spacer.translatesAutoresizingMaskIntoConstraints = NO;
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow
                              forAxis:UILayoutConstraintAxisHorizontal];
    [spacer setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                            forAxis:UILayoutConstraintAxisHorizontal];
    return spacer;
}

UIButton *LCUpdaterMakeGroupedPlusButton(NSString *label) {
    // Custom type, not System: a System button's tint and
    // plain configuration background do not render the ink
    // disc (white block, invisible plus on device).
    UIButton *button =
        [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeCustom];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    // Light mode all-light: accent shallow fill +
    // accent icon (was ink disc, Hui 2026-12-31).
    button.backgroundColor = LCUpdaterAccentFillColor();
    button.layer.cornerRadius = 18;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    button.clipsToBounds = YES;
    button.tintColor = LCUpdaterAccentColor();
    [button setImage:[UIImage systemImageNamed:@"plus"
        withConfiguration:[UIImageSymbolConfiguration
            configurationWithPointSize:15
                                weight:UIImageSymbolWeightSemibold]]
            forState:UIControlStateNormal];
    button.accessibilityLabel = label;
    [button.widthAnchor constraintEqualToConstant:36].active = YES;
    [button.heightAnchor constraintEqualToConstant:36].active = YES;
    return button;
}

#pragma mark - Helpers

const void *kLCVersionAssocKey = &kLCVersionAssocKey;

/// Formatter cached per locale identifier: NSDateFormatter
/// alloc is notoriously slow and LCFormatDate runs per
/// version row on detail first layout. Keying by locale id
/// keeps the language-picker behavior (a locale change
/// misses the cache and rebuilds). Main-thread only, like
/// every caller.
static NSDateFormatter *LCDateFormatterForStyle(
    NSDateFormatterStyle dateStyle, NSDateFormatterStyle timeStyle) {
    static NSMutableDictionary<NSString *, NSDateFormatter *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
    });
    NSLocale *locale = LCUpdaterUILocale();
    // Time zone in the key: a cached formatter keeps the zone
    // from creation, so a system zone change mid-process
    // would keep rendering the old zone without it.
    NSString *key = [NSString stringWithFormat:@"%@|%@|%ld|%ld",
        locale.localeIdentifier, NSTimeZone.localTimeZone.name,
        (long)dateStyle, (long)timeStyle];
    NSDateFormatter *fmt = cache[key];
    if (!fmt) {
        if (cache.count > 8) {
            [cache removeAllObjects];
        }
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = locale;
        fmt.dateStyle = dateStyle;
        fmt.timeStyle = timeStyle;
        cache[key] = fmt;
    }
    return fmt;
}
NSString *LCFormatDate(NSDate *date) {
    if (!date) {
        return nil;
    }
    return [LCDateFormatterForStyle(NSDateFormatterMediumStyle,
                                     NSDateFormatterNoStyle)
        stringFromDate:date];
}

NSString *LCFormatSize(NSNumber *size) {
    if (!size) {
        return nil;
    }
    // Manual formatting in the UI language: NSByteCountFormatter has no
    // locale property on this SDK and follows the system locale
    // ("126 字节" in the English UI). Decimal (1000-based) units, as in
    // NSByteCountFormatterCountStyleFile; unit symbols are shared, only
    // the byte word differs ("126 bytes" / "126 字节").
    long long bytes = MAX(size.longLongValue, 0LL);
    if (bytes < 1000) {
        if (LCUpdaterUsesEnglish()) {
            return [NSString stringWithFormat:@"%lld %@", bytes,
                    bytes == 1 ? @"byte" : @"bytes"];
        }
        return [NSString stringWithFormat:@"%lld 字节", bytes];
    }
    static NSString * const units[] = {@"KB", @"MB", @"GB", @"TB", @"PB"};
    double value = (double)bytes;
    NSUInteger unit = 0;
    while (value >= 1000.0 && unit < sizeof(units) / sizeof(units[0])) {
        value /= 1000.0;
        unit++;
    }
    // One decimal below 100 (trimmed when whole: "1.6 MB", "46 KB"),
    // integer at/above 100 ("460 KB"). Promote on rounding overflow
    // (999950 bytes -> "1 MB", not "1000 KB").
    double rounded = value >= 100.0 ? round(value) : round(value * 10.0) / 10.0;
    if (rounded >= 1000.0 && unit < sizeof(units) / sizeof(units[0])) {
        value /= 1000.0;
        unit++;
        rounded = round(value * 10.0) / 10.0;
    }
    if (rounded == floor(rounded)) {
        return [NSString stringWithFormat:@"%.0f %@", rounded, units[unit - 1]];
    }
    return [NSString stringWithFormat:@"%.1f %@", rounded, units[unit - 1]];
}

NSString *LCFormatSpeed(double bps) {
    if (!(bps > 0)) return nil;
    NSString *size = LCFormatSize(@((long long)llround(bps)));
    return size.length ? [size stringByAppendingString:@"/s"] : nil;
}
NSString *LCFormatETA(double seconds) {
    if (!(seconds >= 0)) return nil;
    long long s = llround(seconds);
    if (s < 60) return LCLocalizedFormat(@"%lld sec left", s);
    if (s < 3600) return LCLocalizedFormat(@"%lld min left", (s + 59) / 60);
    return LCLocalizedFormat(@"%lld hr %lld min left", s / 3600, (s % 3600 + 59) / 60);
}
/// Actual size of an archived IPA for exactly this bundle +
/// version (and build, when the source version carries one), or
/// nil. The fallback for versions whose source declares no size:
/// the file already on disk is a fact, never an estimate, so a
/// bundle-less archive, a different build, or two same-version
/// archives with different sizes (source variants) all yield nil
/// rather than a guessed label.
NSNumber *LCUpdaterArchivedDisplaySize(
    NSArray<LCUpdaterArchivedIPA *> *archives,
    NSString *bundleIdentifier,
    LCSourceVersion *version) {
    NSString *bundle = LCTrimmedBundleIdentifier(bundleIdentifier)
        .lowercaseString;
    NSString *wantedVersion = [version.version
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!bundle.length || !wantedVersion.length) {
        return nil;
    }
    NSNumber *found = nil;
    for (LCUpdaterArchivedIPA *archived in archives ?: @[]) {
        // The archive is this source version's asset under
        // either identity: the source may declare a synthetic
        // bundle (Y) for an IPA whose actual bundle is the
        // installed app (X, #32), and callers pass X. Matching
        // only the declared bundle hid the size fact.
        BOOL bundleMatches =
            [LCTrimmedBundleIdentifier(archived.bundleIdentifier)
                  .lowercaseString isEqualToString:bundle] ||
            [LCTrimmedBundleIdentifier(
                 archived.actualBundleIdentifier)
                  .lowercaseString isEqualToString:bundle];
        if (archived.size <= 0 || !bundleMatches) {
            continue;
        }
        NSString *cleanVersion = nil;
        NSString *suffixBuild = nil;
        LCUpdaterSplitArchiveVersion(archived.version, &cleanVersion,
                                     &suffixBuild);
        if (![cleanVersion isEqualToString:wantedVersion]) {
            continue;
        }
        if (version.buildVersion.length) {
            NSString *archivedBuild = archived.buildVersion.length
                ? archived.buildVersion : suffixBuild;
            if (![archivedBuild isEqualToString:version.buildVersion]) {
                continue;
            }
        }
        if (found && found.longLongValue != archived.size) {
            return nil;
        }
        found = @(archived.size);
    }
    return found;
}
/// Prebuilt archived-size index: bundle -> clean version ->
/// {any, builds{build -> size}} (nested, so no separator
/// collision between bundle and version strings), where a
/// size slot holds
/// NSNull once two matching archives disagree (the ambiguity
/// rule LCUpdaterArchivedDisplaySize applies by returning
/// nil). Built once when a scan lands so displaySizeForVersion:
/// is a dictionary lookup per cell instead of a full archive
/// scan with per-archive bundle trimming + version splitting.
/// Semantics are exactly LCUpdaterArchivedDisplaySize's:
/// declared OR actual bundle matches, size > 0, clean version
/// equal, build equal when the source version carries one,
/// disagreeing sizes yield nil. Safe to build off-main (pure
/// reads of the scanned archive objects).
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterArchivedSizeIndex(
    NSArray<LCUpdaterArchivedIPA *> *archives) {
    NSMutableDictionary<NSString *, NSMutableDictionary *> *index =
        [NSMutableDictionary dictionary];
    for (LCUpdaterArchivedIPA *archived in archives ?: @[]) {
        if (archived.size <= 0) {
            continue;
        }
        NSString *cleanVersion = nil;
        NSString *suffixBuild = nil;
        LCUpdaterSplitArchiveVersion(archived.version,
                                     &cleanVersion, &suffixBuild);
        if (!cleanVersion.length) {
            continue;
        }
        NSString *archivedBuild = archived.buildVersion.length
            ? archived.buildVersion : suffixBuild;
        NSString *buildKey = archivedBuild ?: @"";
        NSMutableArray<NSString *> *bundles =
            [NSMutableArray arrayWithCapacity:2];
        NSString *declared = LCTrimmedBundleIdentifier(
            archived.bundleIdentifier).lowercaseString;
        if (declared.length) {
            [bundles addObject:declared];
        }
        NSString *actual = LCTrimmedBundleIdentifier(
            archived.actualBundleIdentifier).lowercaseString;
        if (actual.length && ![actual isEqualToString:declared]) {
            [bundles addObject:actual];
        }
        NSNumber *size = @(archived.size);
        for (NSString *bundle in bundles) {
            NSMutableDictionary *byVersion = index[bundle];
            if (!byVersion) {
                byVersion = [NSMutableDictionary dictionary];
                index[bundle] = byVersion;
            }
            NSMutableDictionary *entry = byVersion[cleanVersion];
            if (!entry) {
                entry = [NSMutableDictionary dictionary];
                entry[@"builds"] = [NSMutableDictionary dictionary];
                byVersion[cleanVersion] = entry;
            }
            id any = entry[@"any"];
            if (!any) {
                entry[@"any"] = size;
            } else if ([any isKindOfClass:[NSNumber class]] &&
                       [any longLongValue] != archived.size) {
                entry[@"any"] = [NSNull null];
            }
            NSMutableDictionary *builds = entry[@"builds"];
            id byBuild = builds[buildKey];
            if (!byBuild) {
                builds[buildKey] = size;
            } else if ([byBuild isKindOfClass:[NSNumber class]] &&
                       [byBuild longLongValue] != archived.size) {
                builds[buildKey] = [NSNull null];
            }
        }
    }
    return [index copy];
}
/// Archived size from a prebuilt index (see above), or nil.
NSNumber *LCUpdaterArchivedDisplaySizeFromIndex(
    NSDictionary<NSString *, NSDictionary *> *index,
    NSString *bundleIdentifier,
    LCSourceVersion *version) {
    NSString *bundle = LCTrimmedBundleIdentifier(bundleIdentifier)
        .lowercaseString;
    NSString *wantedVersion = [version.version
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!bundle.length || !wantedVersion.length || !index) {
        return nil;
    }
    NSDictionary *entry =
        ((NSDictionary *)index[bundle])[wantedVersion];
    if (!entry) {
        return nil;
    }
    id found = version.buildVersion.length
        ? ((NSDictionary *)entry[@"builds"])[version.buildVersion]
        : entry[@"any"];
    return [found isKindOfClass:[NSNumber class]] ? found : nil;
}
/// Size to label a version with: the source-declared size when it
/// is a valid positive value, else the archived IPA's actual
/// size, else nil (the label is hidden, never fabricated).
NSString *LCUpdaterFileSizeLine(NSNumber *size) {
    NSString *formatted = LCFormatSize(
        LCUpdaterNormalizedDeclaredSize(size));
    return formatted.length
        ? LCLocalizedFormat(@"File Size: %@", formatted) : nil;
}
NSString *LCUpdaterSpeedETAText(double bps, double eta) {
    NSString *speed = LCFormatSpeed(bps);
    if (!speed) return nil;
    NSString *etaText = LCFormatETA(eta);
    return etaText.length ? [NSString stringWithFormat:@"%@ · %@", speed, etaText] : speed;
}
NSString *LCFormatDateTime(NSDate *date) {
    if (!date) { return nil; }
    return [LCDateFormatterForStyle(NSDateFormatterMediumStyle,
                                     NSDateFormatterShortStyle)
        stringFromDate:date];
}

/// 1.5.1: exact refresh time with seconds — "11月30日 11:02:33" /
/// "Nov 30, 11:02:33 AM". LCFormatDate (date only) and LCFormatDateTime
/// (hours:minutes, no seconds) stay untouched for release dates.
static NSString *LCFormatRefreshDateTime(NSDate *date) {
    if (!date) { return nil; }
    // Cached per locale+zone like LCDateFormatterForStyle:
    // alloc + dateFormatFromTemplate per call is the slow
    // part. Main-thread only, like every caller.
    static NSDateFormatter *fmt;
    static NSString *fmtKey;
    NSLocale *locale = LCUpdaterUILocale();
    NSString *key = [NSString stringWithFormat:@"%@|%@",
        locale.localeIdentifier, NSTimeZone.localTimeZone.name];
    if (!fmt || ![fmtKey isEqualToString:key]) {
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = locale;
        fmt.dateFormat = [NSDateFormatter
            dateFormatFromTemplate:@"MMM d HH:mm:ss"
                           options:0 locale:locale];
        fmtKey = key;
    }
    return [fmt stringFromDate:date];
}

/// 1.5.1: relative elapsed time with minutes and seconds — "25秒前",
/// "3分12秒前", "2小时15分前", "3天前" / "25s ago", "3m 12s ago", ...
NSString *LCFormatRelativeAgo(NSDate *date) {
    if (!date) { return nil; }
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSinceDate:date];
    if (elapsed < 0) { elapsed = 0; }
    if (elapsed < 60) {
        return LCLocalizedFormat(@"%lus ago", (unsigned long)elapsed);
    }
    if (elapsed < 3600) {
        NSUInteger minutes = (NSUInteger)(elapsed / 60);
        NSUInteger seconds = (NSUInteger)elapsed % 60;
        return LCLocalizedFormat(@"%lum %lus ago", (unsigned long)minutes, (unsigned long)seconds);
    }
    if (elapsed < 86400) {
        NSUInteger hours = (NSUInteger)(elapsed / 3600);
        NSUInteger minutes = ((NSUInteger)elapsed % 3600) / 60;
        return LCLocalizedFormat(@"%luh %lum ago", (unsigned long)hours, (unsigned long)minutes);
    }
    NSUInteger days = (NSUInteger)(elapsed / 86400);
    return LCLocalizedFormat(@"%lud ago", (unsigned long)days);
}

/// 1.5.1: "11月30日 11:02:33（3分12秒前）" — exact time first, relative second.
NSString *LCFormatRefreshText(NSDate *date) {
    if (!date) { return nil; }
    NSString *exact = LCFormatRefreshDateTime(date);
    NSString *ago = LCFormatRelativeAgo(date);
    if (exact.length && ago.length) {
        return LCLocalizedFormat(@"%@ (%@)", exact, ago);
    }
    return exact ?: ago;
}

// Haptics: light impact for taps/drag-snaps, notification for completed work.
void LCUpdaterLightHaptic(void) {
    UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [gen prepare];
    [gen impactOccurred];
}
void LCUpdaterNotifyHaptic(BOOL success) {
    UINotificationFeedbackGenerator *gen = [[UINotificationFeedbackGenerator alloc] init];
    [gen prepare];
    [gen notificationOccurred:success ? UINotificationFeedbackTypeSuccess : UINotificationFeedbackTypeError];
}

// Release notes often open with a bare language/section label
// ("简体中文", "English", "## Changelog") that says nothing in an
// excerpt or at the top of a preview cell. Skip such leading lines.
BOOL LCUpdaterNotesLineIsBareLabel(NSString *trimmed) {
    if (trimmed.length == 0) {
        return YES;
    }
    static NSSet<NSString *> *labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        labels = [NSSet setWithArray:@[
            @"简体中文", @"繁體中文", @"繁体中文", @"中文", @"English",
            @"更新日志", @"更新日誌", @"Changelog", @"Change Log",
            @"Release Notes", @"What's New", @"Whats New", @"更新内容"
        ]];
    });
    NSString *bare = trimmed;
    while ([bare hasPrefix:@"#"]) {
        bare = [bare substringFromIndex:1];
    }
    bare = [bare stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    bare = [bare stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:@":："]];
    return [labels containsObject:bare];
}




// Fixed sizes (v1.2.1, restored in 1.3.1): action pills are 68x30,
// type badges 54x20, "current" badges 40x20. Do not make these adaptive:
// the fixed column keeps rows aligned and matches the settled design.
const CGFloat kActionPillWidth = 68.0;
const CGFloat kActionPillHeight = 30.0;
const CGFloat kActionPillRadius = 15.0;
const CGFloat kCurrentBadgeWidth = 40.0;
const CGFloat kCurrentBadgeHeight = 20.0;
const CGFloat kAppIconSize = 44.0;
const CGFloat kCellMargin = 16.0;
const CGFloat kCellPaddingY = 8.0;
// 1.5.0: tighter vertical padding for app rows (LCUpdaterAppCell only);
// other cells keep kCellPaddingY.
const CGFloat kIconTextGap = 12.0;
const CGFloat kTextButtonGap = 8.0;
NSString * const LCUpdaterSourcesDidChangeNotification = @"LCUpdaterSourcesDidChange";

// Tweaks tab view controllers (defined below the tab-wiring function;
// declared up here so presentManager can reference them).


NSString *LCUpdaterTweakSourceDescription(LCUpdaterTweakSource *source);
UIImage *LCUpdaterTweakSymbol(LCUpdaterTweakItem *item);




@class LCUpdaterAddSourceViewController;
@class LCUpdaterSourceDetailViewController;

void LCUpdaterPresentAddSource(UIViewController *host);
/// Switches to the Tweaks tab root and opens the unified
/// GitHub import there (repo prefilled when given, prompt
/// otherwise). The caller dismisses any sheet covering the
/// tabs first.
void LCUpdaterOpenTweakGitHubImport(id<LCUpdaterPageContainer> tabs,
                                           NSString * _Nullable repo);
void LCUpdaterCopySourceListToClipboard(UIViewController *host);
void LCUpdaterImportSourcesFromClipboard(UIViewController *host);
void LCUpdaterOpenSourceManagement(id<LCUpdaterPageContainer> tabs);
void LCUpdaterOpenSourceDetail(id<LCUpdaterPageContainer> tabs, LCSourceStatus *status);
LCGitHubRepo *LCUpdaterRepoForStatus(LCSourceStatus *status);
NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMap(LCUpdaterSnapshot *snapshot);
NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
    LCUpdaterSnapshot *snapshot,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> * _Nullable gridMarkerBudgets);
LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForStatus(
    LCSourceStatus *status,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceKey(
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map,
    NSString *key,
    NSString *fallbackName,
    NSURL *sourceURL,
    BOOL isGitHub,
    NSString *gitHubFullName);
LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForVersion(
    LCSourceVersion *version,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceApp(
    LCSourceApp *app,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForResolutionSource(
    LCUpdaterTargetSource *source,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map);
static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForVersionWithCurrentSources(LCSourceVersion *version);
NSString *LCUpdaterWideSourceLabel(LCUpdaterSourceDisplayIdentity *identity);

// Scaled fonts are rebuilt per cell configure (5-6 per
// row); the result only depends on size/weight/mono and
// the current content-size category. Cache by those.
static UIFont *LCScaledFontCached(CGFloat size, UIFontWeight weight,
                                  BOOL mono) {
    static NSMutableDictionary<NSString *, UIFont *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
    });
    NSString *category = UIApplication.sharedApplication
        .preferredContentSizeCategory ?: @"";
    NSString *key = [NSString stringWithFormat:@"%.1f|%.2f|%d|%@",
        size, weight, mono, category];
    @synchronized (cache) {
        UIFont *cached = cache[key];
        if (cached) {
            return cached;
        }
        if (cache.count > 64) {
            [cache removeAllObjects];
        }
        UIFont *font = mono
            ? [UIFont monospacedDigitSystemFontOfSize:size
                                               weight:weight]
            : [UIFont systemFontOfSize:size weight:weight];
        // Cap at 1.15x: unbounded Body metrics inflated
        // rows/controls ~1.5x at large Dynamic Type sizes
        // (prototype density is the design size).
        UIFont *scaled = [[UIFontMetrics
            metricsForTextStyle:UIFontTextStyleBody]
            scaledFontForFont:font
            maximumPointSize:size * 1.15];
        cache[key] = scaled;
        return scaled;
    }
}
UIFont *LCScaledFont(CGFloat size, UIFontWeight weight) {
    return LCScaledFontCached(size, weight, NO);
}

UIFont *LCScaledMono(CGFloat size, UIFontWeight weight) {
    return LCScaledFontCached(size, weight, YES);
}

CGFloat LCScaledValue(CGFloat value) {
    CGFloat scaled = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody]
        scaledValueForValue:value];
    return MIN(MAX(scaled, value), value * 1.15);
}

static NSAttributedString *LCVersionTransitionTextWithFont(
        NSString *from, NSString *to, BOOL emphasizeNew,
        UIFont *font) {
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] init];
    if (from.length) {
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:from attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: LCUpdaterSecondaryTextColor()
        }]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"  →  " attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: LCUpdaterSecondaryTextColor()
        }]];
    }
    if (to.length) {
        UIColor *color = emphasizeNew ? LCUpdaterAccentColor() : LCUpdaterSecondaryTextColor();
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:to attributes:@{
            NSFontAttributeName: font,
            NSForegroundColorAttributeName: color
        }]];
    }
    return text;
}
NSAttributedString *LCVersionTransitionText(NSString *from, NSString *to, BOOL emphasizeNew) {
    return LCVersionTransitionTextWithFont(from, to,
        emphasizeNew, LCScaledMono(13, UIFontWeightMedium));
}
/// Updates page locked density: fixed 13pt mono, cap 1.0.
NSAttributedString *LCVersionTransitionTextLocked(NSString *from, NSString *to, BOOL emphasizeNew) {
    return LCVersionTransitionTextWithFont(from, to,
        emphasizeNew,
        [UIFont monospacedDigitSystemFontOfSize:13
                                         weight:UIFontWeightMedium]);
}

// Markdown release-notes rendering: parsing/structure by
// LCUpdaterMarkdownPolicy (vendored md4c), styling here.
// Block/run structure, HTML reduction, entity decoding and
// link/image safety live in the policy; this layer owns
// fonts (Dynamic Type), colors, paragraph spacing, bare
// leading-label dropping in previews, and changelog
// keyword highlighting. Returns nil for empty/oversize
// text so callers fall back to plain text. maxFontSize
// caps heading sizes (cell preview 13pt; 0 = full page).
// highlightKeywords is opt-in for changelog contexts only.
static UIFont *LCMarkdownRunFont(LCUpdaterMarkdownTraits traits,
                                 CGFloat bodySize) {
    BOOL bold = (traits & LCUpdaterMarkdownTraitBold) != 0;
    BOOL italic = (traits & LCUpdaterMarkdownTraitItalic) != 0;
    UIFont *font = (traits & LCUpdaterMarkdownTraitCode)
        ? LCScaledMono(bodySize,
              bold ? UIFontWeightSemibold : UIFontWeightRegular)
        : LCScaledFont(bodySize,
              bold ? UIFontWeightSemibold : UIFontWeightRegular);
    if (italic) {
        UIFontDescriptor *descriptor =
            [font.fontDescriptor fontDescriptorWithSymbolicTraits:
                font.fontDescriptor.symbolicTraits |
                UIFontDescriptorTraitItalic];
        if (descriptor) {
            font = [UIFont fontWithDescriptor:descriptor
                                         size:font.pointSize];
        }
    }
    return font;
}

static NSAttributedString *LCMarkdownAttributedStringInternal(
        NSString *notes, CGFloat maxFontSize, UIColor *textColor,
        BOOL highlightKeywords) {
    NSArray<LCUpdaterMarkdownBlock *> *blocks =
        LCUpdaterMarkdownParse(notes);
    if (!blocks.count) {
        return nil;
    }
    NSMutableArray<LCUpdaterMarkdownBlock *> *entries =
        [blocks mutableCopy];
    // Preview cells: drop a leading bare language/section
    // label ("简体中文", "## Changelog").
    if (maxFontSize > 0 &&
        LCUpdaterNotesLineIsBareLabel(
            [entries.firstObject.plainText
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet
                        whitespaceAndNewlineCharacterSet]])) {
        [entries removeObjectAtIndex:0];
        if (!entries.count) {
            return nil;
        }
    }
    NSMutableAttributedString *out =
        [[NSMutableAttributedString alloc] init];
    NSMutableArray<NSValue *> *headingRanges = [NSMutableArray array];
    NSMutableArray<NSValue *> *quoteRanges = [NSMutableArray array];
    NSMutableArray<NSValue *> *highlightRanges = [NSMutableArray array];
    NSUInteger highlightBudget =
        LCUpdaterChangelogHighlightMaxLength;
    [out beginEditing];
    BOOL firstEntry = YES;
    for (LCUpdaterMarkdownBlock *block in entries) {
        if (!firstEntry) {
            [out appendAttributedString:
                [[NSAttributedString alloc] initWithString:@"\n"]];
        }
        firstEntry = NO;
        NSUInteger lineStart = out.length;
        // Synthetic marker run for list items, styled with
        // the entry below.
        NSMutableArray<NSDictionary *> *runSpans =
            [NSMutableArray array];
        if (block.kind == LCUpdaterMarkdownBlockListItem) {
            NSString *marker = block.orderedNumber
                ? [NSString stringWithFormat:@"%lu. ",
                      (unsigned long)block.orderedNumber]
                : @"\u2022 ";
            NSUInteger start = out.length;
            [out appendAttributedString:
                [[NSAttributedString alloc] initWithString:marker]];
            [runSpans addObject:@{
                @"range": [NSValue valueWithRange:
                    NSMakeRange(start, marker.length)],
                @"traits": @0,
            }];
        }
        for (LCUpdaterMarkdownRun *run in block.runs) {
            NSUInteger start = out.length;
            [out appendAttributedString:
                [[NSAttributedString alloc]
                    initWithString:run.text ?: @""]];
            if (run.text.length) {
                [runSpans addObject:@{
                    @"range": [NSValue valueWithRange:
                        NSMakeRange(start, run.text.length)],
                    @"traits": @(run.traits),
                }];
            }
        }
        NSRange lineRange =
            NSMakeRange(lineStart, out.length - lineStart);
        if (!lineRange.length) {
            continue;
        }
        BOOL isHeading =
            block.kind == LCUpdaterMarkdownBlockHeading;
        if (isHeading) {
            CGFloat headingSize = block.headingLevel == 1 ? 17
                : block.headingLevel == 2 ? 16 : 15;
            CGFloat size = maxFontSize > 0
                ? maxFontSize + 1 : headingSize;
            UIFont *headingFont = [[UIFontMetrics
                metricsForTextStyle:UIFontTextStyleHeadline]
                scaledFontForFont:[UIFont systemFontOfSize:size
                    weight:UIFontWeightSemibold]];
            [out addAttribute:NSFontAttributeName
                        value:headingFont range:lineRange];
            [headingRanges addObject:
                [NSValue valueWithRange:lineRange]];
        } else {
            CGFloat bodySize = maxFontSize > 0 ? maxFontSize : 14.0;
            for (NSDictionary *span in runSpans) {
                NSRange range = [span[@"range"] rangeValue];
                LCUpdaterMarkdownTraits traits =
                    [span[@"traits"] unsignedIntegerValue];
                [out addAttribute:NSFontAttributeName
                            value:LCMarkdownRunFont(traits, bodySize)
                            range:range];
                if (traits &
                    LCUpdaterMarkdownTraitStrikethrough) {
                    [out addAttribute:NSStrikethroughStyleAttributeName
                                value:@(NSUnderlineStyleSingle)
                                range:range];
                }
            }
        }
        NSMutableParagraphStyle *paragraphStyle =
            [[NSMutableParagraphStyle alloc] init];
        paragraphStyle.lineSpacing = 3.0;
        paragraphStyle.paragraphSpacing = isHeading ? 4.0 : 6.0;
        if (isHeading && block.afterBlank) {
            paragraphStyle.paragraphSpacingBefore = 12.0;
        }
        if (block.kind == LCUpdaterMarkdownBlockListItem) {
            paragraphStyle.firstLineHeadIndent = 0;
            paragraphStyle.headIndent =
                16 * MAX((NSUInteger)1, block.listDepth);
        } else if (block.listDepth) {
            paragraphStyle.firstLineHeadIndent =
                16 * block.listDepth;
            paragraphStyle.headIndent = 16 * block.listDepth;
        }
        if (block.quoteDepth) {
            paragraphStyle.firstLineHeadIndent = 16;
            paragraphStyle.headIndent = 16;
            [quoteRanges addObject:
                [NSValue valueWithRange:lineRange]];
        }
        [out addAttribute:NSParagraphStyleAttributeName
                    value:paragraphStyle range:lineRange];
        if (highlightKeywords &&
            block.kind != LCUpdaterMarkdownBlockCode &&
            highlightBudget > 0 &&
            highlightRanges.count <
                LCUpdaterChangelogHighlightMaxRanges) {
            NSMutableArray<NSValue *> *excluded =
                [NSMutableArray array];
            for (NSDictionary *span in runSpans) {
                LCUpdaterMarkdownTraits traits =
                    [span[@"traits"] unsignedIntegerValue];
                if (traits & (LCUpdaterMarkdownTraitLink |
                              LCUpdaterMarkdownTraitCode)) {
                    NSRange range = [span[@"range"] rangeValue];
                    [excluded addObject:[NSValue valueWithRange:
                        NSMakeRange(
                            range.location - lineRange.location,
                            range.length)]];
                }
            }
            NSString *lineText =
                [out.string substringWithRange:lineRange];
            if (lineText.length > highlightBudget) {
                lineText = LCUpdaterBoundedTextPrefix(
                    lineText, highlightBudget, highlightBudget,
                    nil, NULL);
            }
            highlightBudget -= MIN(highlightBudget, lineText.length);
            for (NSValue *value in
                     LCUpdaterChangelogKeywordRanges(
                         lineText, excluded)) {
                if (highlightRanges.count >=
                    LCUpdaterChangelogHighlightMaxRanges) {
                    break;
                }
                NSRange range = value.rangeValue;
                [highlightRanges addObject:
                    [NSValue valueWithRange:NSMakeRange(
                        range.location + lineRange.location,
                        range.length)]];
            }
        }
    }
    NSRange full = NSMakeRange(0, out.length);
    if (!full.length) {
        [out endEditing];
        return nil;
    }
    if (textColor) {
        [out addAttribute:NSForegroundColorAttributeName
                    value:textColor range:full];
    }
    for (NSValue *value in headingRanges) {
        [out addAttribute:NSForegroundColorAttributeName
                    value:LCUpdaterInkColor()
                    range:value.rangeValue];
    }
    for (NSValue *value in quoteRanges) {
        [out addAttribute:NSForegroundColorAttributeName
                    value:LCUpdaterSecondaryTextColor()
                    range:value.rangeValue];
    }
    // Keyword highlight: bold weight on a subtle orange
    // tint, label-colored text — never color alone.
    UIColor *highlightBackground =
        [LCUpdaterTileOrangeColor() colorWithAlphaComponent:0.18];
    for (NSValue *value in highlightRanges) {
        NSRange range = value.rangeValue;
        if (NSMaxRange(range) > out.length) {
            continue;
        }
        NSMutableArray<NSDictionary *> *runs = [NSMutableArray array];
        [out enumerateAttribute:NSFontAttributeName inRange:range
                        options:0
                     usingBlock:^(id fontValue, NSRange runRange,
                                  __unused BOOL *stop) {
            [runs addObject:@{
                @"range": [NSValue valueWithRange:runRange],
                @"font": fontValue ?: [NSNull null],
            }];
        }];
        for (NSDictionary *run in runs) {
            NSRange runRange = [run[@"range"] rangeValue];
            id fontValue = run[@"font"];
            UIFont *font = nil;
            if ([fontValue isKindOfClass:[UIFont class]]) {
                UIFont *base = (UIFont *)fontValue;
                UIFontDescriptor *descriptor =
                    [base.fontDescriptor
                        fontDescriptorWithSymbolicTraits:
                            base.fontDescriptor.symbolicTraits |
                            UIFontDescriptorTraitBold];
                font = descriptor
                    ? [UIFont fontWithDescriptor:descriptor
                                            size:base.pointSize]
                    : [UIFont systemFontOfSize:base.pointSize
                                        weight:UIFontWeightSemibold];
            }
            if (font) {
                [out addAttribute:NSFontAttributeName value:font
                            range:runRange];
            }
        }
        [out addAttribute:NSBackgroundColorAttributeName
                    value:highlightBackground range:range];
        [out addAttribute:NSForegroundColorAttributeName
                    value:LCUpdaterInkColor() range:range];
    }
    [out endEditing];
    if (!out.length) {
        return nil;
    }
    return [out copy];
}

/// Posted on the main queue when a background Markdown
/// parse lands in the cache below; object is the cache
/// key. Surfaces that can refresh (full-notes page)
/// re-ask and get the parsed string. Cell consumers
/// that cache the placeholder object itself are covered
/// by the in-place placeholder swap below.
NSString * const LCMarkdownDidRenderNotification =
    @"LCUpdaterMarkdownDidRender";

/// Live plain placeholders by render key (weak: a
/// placeholder nobody retained needs no swap). Cell
/// pages cache the returned object by text identity
/// and never re-ask, so a ready notification alone
/// left them showing plain text at placeholder row
/// height forever; mutating the placeholder in place
/// makes every cached reference read as the parsed
/// string, and the visible-row refresh below fixes
/// the label + row height on screen.
static NSMutableDictionary<NSString *,
    NSHashTable<NSMutableAttributedString *> *> *
LCMarkdownPendingPlaceholders(void) {
    static NSMutableDictionary *placeholders;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        placeholders = [NSMutableDictionary dictionary];
    });
    return placeholders;
}
static void LCMarkdownRegisterPlaceholder(
        NSString *key, NSMutableAttributedString *placeholder) {
    if (!key || !placeholder) {
        return;
    }
    NSMutableDictionary *all = LCMarkdownPendingPlaceholders();
    @synchronized (all) {
        NSHashTable *set = all[key];
        if (!set) {
            set = [NSHashTable weakObjectsHashTable];
            all[key] = set;
        }
        [set addObject:placeholder];
    }
}
/// Swap visible labels still showing the plain
/// placeholder to the parsed string and reload their
/// rows so automatic row height recomputes. Bounded
/// walk of normal windows; length gate before the
/// string compare keeps it cheap.
static NSString * const LCMarkdownPlaceholderKeyAttribute =
    @"LCUpdaterMarkdownPlaceholderKey";
static void LCMarkdownRefreshVisibleRows(
        NSString *key, NSAttributedString *parsed) {
    if (!key.length || !parsed) {
        return;
    }
    // Tagged identity, never text: another label showing
    // the same words (a second app with identical notes,
    // a title equal to the body) must not be swapped or
    // have its row reloaded by this parse landing. The
    // tag rides in an attribute because UILabel copies
    // attributedText, so pointer identity never survives
    // assignment. Two placeholders for the SAME key are
    // the same render and both refresh, correctly.
    NSMapTable<UITableView *,
        NSMutableSet<NSIndexPath *> *> *rows =
        [NSMapTable weakToStrongObjectsMapTable];
    NSMutableArray<UIView *> *stack = [NSMutableArray array];
    for (UIScene *scene in
         UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        for (UIWindow *window in
             ((UIWindowScene *)scene).windows) {
            if (!window.hidden &&
                window.windowLevel == UIWindowLevelNormal) {
                [stack addObject:window];
            }
        }
    }
    NSUInteger budget = 8192;
    while (stack.count && budget > 0) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        budget--;
        if (view.hidden || view.alpha < 0.01) {
            continue;
        }
        if ([view isKindOfClass:[UILabel class]]) {
            UILabel *label = (UILabel *)view;
            NSAttributedString *shown = label.attributedText;
            if (shown.length &&
                [[shown attribute:
                    LCMarkdownPlaceholderKeyAttribute
                    atIndex:0 effectiveRange:NULL]
                    isEqual:key]) {
                label.attributedText = parsed;
                UITableViewCell *cell = nil;
                UITableView *table = nil;
                for (UIView *ancestor = label.superview;
                     ancestor; ancestor = ancestor.superview) {
                    if (!cell && [ancestor isKindOfClass:
                            [UITableViewCell class]]) {
                        cell = (UITableViewCell *)ancestor;
                    } else if ([ancestor isKindOfClass:
                                   [UITableView class]]) {
                        table = (UITableView *)ancestor;
                        break;
                    }
                }
                NSIndexPath *indexPath = cell && table
                    ? [table indexPathForCell:cell] : nil;
                if (indexPath) {
                    NSMutableSet *set = [rows objectForKey:table];
                    if (!set) {
                        set = [NSMutableSet set];
                        [rows setObject:set forKey:table];
                    }
                    [set addObject:indexPath];
                } else {
                    [label setNeedsLayout];
                    [label.superview setNeedsLayout];
                }
            }
            continue;
        }
        [stack addObjectsFromArray:view.subviews];
    }
    for (UITableView *table in rows.keyEnumerator) {
        [table reloadRowsAtIndexPaths:[rows objectForKey:table].allObjects
                     withRowAnimation:UITableViewRowAnimationNone];
    }
}
/// Main queue: land a finished parse into every live
/// placeholder for the key, notify, refresh rows.
/// A nil parse leaves placeholders plain (final) and
/// posts nothing — notifying would make observers
/// re-ask and miss the cache. The failure itself is
/// recorded in LCMarkdownFinishParse, so a re-ask gets
/// the plain placeholder without re-parsing.
static void LCMarkdownCompletePending(
        NSString *key, NSAttributedString *parsed) {
    NSMutableDictionary *all = LCMarkdownPendingPlaceholders();
    NSArray<NSMutableAttributedString *> *placeholders = nil;
    @synchronized (all) {
        placeholders = [(NSHashTable *)all[key] allObjects];
        [all removeObjectForKey:key];
    }
    if (!parsed) {
        return;
    }
    for (NSMutableAttributedString *placeholder in placeholders) {
        [placeholder setAttributedString:parsed];
    }
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LCMarkdownDidRenderNotification
                      object:key];
    LCMarkdownRefreshVisibleRows(key, parsed);
}
/// Past this, a main-thread cache miss parses in the
/// background and returns a plain-text placeholder:
/// line-by-line parsing of a 20-60k body hitched sheet
/// presentation / cell reload. Small text (confirm
/// excerpts cap at 2000) stays synchronous.
static const NSUInteger LCMarkdownAsyncMinLength = 4000;

static NSCache<NSString *, NSAttributedString *> *
LCMarkdownRenderCache(void) {
    static NSCache<NSString *, NSAttributedString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 12;
        cache.totalCostLimit = 262144;
    });
    return cache;
}
static NSString *LCMarkdownRenderKey(NSString *notes,
                                     CGFloat maxFontSize,
                                     UIColor *textColor,
                                     BOOL highlightKeywords) {
    // Stable color token: -description may embed an
    // address, which would make every key unique (cache
    // never hits, ready observer never matches).
    NSString *colorKey = textColor == LCUpdaterInkColor()
        ? @"label" : (textColor.description ?: @"");
    return [NSString stringWithFormat:@"%@|%.1f|%d|%@|%@",
        LCSHA256Hex(LCUpdaterMarkdownNormalizeNewlines(notes) ?: @""),
        maxFontSize, highlightKeywords ? 1 : 0,
        colorKey,
        UIApplication.sharedApplication
            .preferredContentSizeCategory ?: @""];
}
static NSMutableAttributedString *LCMarkdownPlainPlaceholder(
        NSString *notes, CGFloat maxFontSize,
        UIColor *textColor) {
    NSString *text = [LCUpdaterMarkdownNormalizeNewlines(notes)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet
                whitespaceAndNewlineCharacterSet]];
    if (!text.length) {
        return nil;
    }
    NSMutableParagraphStyle *style =
        [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3.0;
    style.paragraphSpacing = 6.0;
    // Mutable: swapped in place to the parsed string
    // when the background parse lands (see registry).
    return [[NSMutableAttributedString alloc]
        initWithString:text
            attributes:@{
                NSFontAttributeName: LCScaledFont(
                    maxFontSize > 0 ? maxFontSize : 14.0,
                    UIFontWeightRegular),
                NSForegroundColorAttributeName:
                    textColor ?: LCUpdaterInkColor(),
                NSParagraphStyleAttributeName: style,
            }];
}

/// Synchronous parse with the whole-build guard (#38):
/// the per-line parse @try covers the Foundation parser,
/// but attribute enumeration / font-descriptor work on
/// untrusted translated notes can throw too. Any
/// exception degrades to the caller's plain-text
/// fallback, never a host crash.
static NSAttributedString *LCMarkdownParseSync(
        NSString *notes, CGFloat maxFontSize,
        UIColor *textColor, BOOL highlightKeywords) {
    @try {
        return LCMarkdownAttributedStringInternal(
            notes, maxFontSize, textColor, highlightKeywords);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

/// Background-parse admission control. At most 2 parses
/// run at once (each is up to 60k of regex + attributed
/// string work; the global queue alone ran as many as
/// distinct large bodies were asked for), at most 32
/// more queue — newest first, so the body just scrolled
/// to beats stale queued ones — and a key whose parse
/// returned nil is remembered (bounded FIFO) instead of
/// being re-parsed on every reload: nil is deterministic
/// for a key (empty after stripping, or an exception on
/// the same input), so retrying only burns CPU and
/// re-registers placeholders that never swap. Past the
/// queue cap the caller gets the plain placeholder as a
/// final answer for that call (outPending NO, so no
/// observer waits on a notification that will not come);
/// a later re-ask, once capacity frees, parses normally.
static const NSUInteger LCMarkdownMaxConcurrentParses = 2;
static const NSUInteger LCMarkdownMaxQueuedParses = 32;
static const NSUInteger LCMarkdownMaxFailedKeys = 32;
static NSObject *LCMarkdownParseStateLock;
static NSMutableSet<NSString *> *LCMarkdownInFlightKeys;
static NSMutableOrderedSet<NSString *> *LCMarkdownFailedKeys;
static NSMutableArray<dispatch_block_t> *LCMarkdownQueuedJobs;
static NSUInteger LCMarkdownActiveParses;
static void LCMarkdownEnsureParseState(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        LCMarkdownParseStateLock = [[NSObject alloc] init];
        LCMarkdownInFlightKeys = [NSMutableSet set];
        LCMarkdownFailedKeys = [NSMutableOrderedSet orderedSet];
        LCMarkdownQueuedJobs = [NSMutableArray array];
    });
}
/// Background thread: record the outcome, free the slot,
/// start queued jobs, then land the result on the main
/// queue. Failure is recorded here, under the same lock
/// that drops the in-flight key, so a re-ask racing the
/// main-queue completion sees the failure (or the cache)
/// and never schedules a duplicate parse.
static void LCMarkdownFinishParse(NSString *key,
                                  NSAttributedString *parsed) {
    if (parsed) {
        [LCMarkdownRenderCache() setObject:parsed
                                    forKey:key
                                      cost:parsed.length];
    }
    LCMarkdownEnsureParseState();
    NSMutableArray<dispatch_block_t> *toStart =
        [NSMutableArray array];
    @synchronized (LCMarkdownParseStateLock) {
        if (parsed) {
            [LCMarkdownFailedKeys removeObject:key];
        } else {
            [LCMarkdownFailedKeys addObject:key];
            while (LCMarkdownFailedKeys.count >
                   LCMarkdownMaxFailedKeys) {
                [LCMarkdownFailedKeys removeObjectAtIndex:0];
            }
        }
        [LCMarkdownInFlightKeys removeObject:key];
        if (LCMarkdownActiveParses > 0) {
            LCMarkdownActiveParses--;
        }
        while (LCMarkdownActiveParses <
                   LCMarkdownMaxConcurrentParses &&
               LCMarkdownQueuedJobs.count) {
            dispatch_block_t job = LCMarkdownQueuedJobs.lastObject;
            [LCMarkdownQueuedJobs removeLastObject];
            LCMarkdownActiveParses++;
            [toStart addObject:job];
        }
    }
    for (dispatch_block_t job in toStart) {
        dispatch_async(dispatch_get_global_queue(
            QOS_CLASS_USER_INITIATED, 0), job);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        LCMarkdownCompletePending(key, parsed);
    });
}

static NSAttributedString *LCMarkdownAttributedStringPending(
        NSString *notes, CGFloat maxFontSize,
        UIColor *textColor, BOOL highlightKeywords,
        BOOL *outPending) {
    if (outPending) {
        *outPending = NO;
    }
    notes = LCUpdaterMarkdownNormalizeNewlines(notes);
    if (notes.length <= LCMarkdownAsyncMinLength ||
        notes.length > LCUpdaterMarkdownMaxParseLength ||
        ![NSThread isMainThread]) {
        return LCMarkdownParseSync(notes, maxFontSize,
                                   textColor,
                                   highlightKeywords);
    }
    NSString *key = LCMarkdownRenderKey(
        notes, maxFontSize, textColor, highlightKeywords);
    NSAttributedString *cached =
        [LCMarkdownRenderCache() objectForKey:key];
    if (cached) {
        return cached;
    }
    NSMutableAttributedString *placeholder =
        LCMarkdownPlainPlaceholder(notes, maxFontSize,
                                   textColor);
    if (!placeholder) {
        // Whitespace-only body: nothing to parse and
        // nothing to swap in. Final nil — scheduling a
        // parse here left outPending YES with a nil
        // placeholder, so every reload re-asked and
        // full-notes observers waited forever.
        return nil;
    }
    LCMarkdownEnsureParseState();
    dispatch_block_t job = ^{
        NSAttributedString *parsed = LCMarkdownParseSync(
            notes, maxFontSize, textColor,
            highlightKeywords);
        LCMarkdownFinishParse(key, parsed);
    };
    NSAttributedString *racedCache = nil;
    BOOL failed = NO;
    BOOL overloaded = NO;
    dispatch_block_t jobToStart = nil;
    @synchronized (LCMarkdownParseStateLock) {
        // A parse may have landed between the cache check
        // above and this lock.
        racedCache = [LCMarkdownRenderCache() objectForKey:key];
        if (!racedCache) {
            if ([LCMarkdownFailedKeys containsObject:key]) {
                failed = YES;
            } else if ([LCMarkdownInFlightKeys
                           containsObject:key]) {
                // Already running or queued: this
                // placeholder swaps when it lands.
            } else if (LCMarkdownInFlightKeys.count >=
                       LCMarkdownMaxConcurrentParses +
                           LCMarkdownMaxQueuedParses) {
                overloaded = YES;
            } else {
                [LCMarkdownInFlightKeys addObject:key];
                if (LCMarkdownActiveParses <
                    LCMarkdownMaxConcurrentParses) {
                    LCMarkdownActiveParses++;
                    jobToStart = job;
                } else {
                    [LCMarkdownQueuedJobs addObject:job];
                }
            }
        }
    }
    if (racedCache) {
        return racedCache;
    }
    if (failed || overloaded) {
        // Plain text is the final answer for this call:
        // immutable copy (nobody will swap it in place),
        // outPending stays NO. Failed keys are not
        // retried; overloaded ones retry on a later
        // re-ask that finds capacity.
        return [placeholder copy];
    }
    if (jobToStart) {
        dispatch_async(dispatch_get_global_queue(
            QOS_CLASS_USER_INITIATED, 0), jobToStart);
    }
    if (outPending) {
        *outPending = YES;
    }
    if (placeholder.length) {
        [placeholder addAttribute:
            LCMarkdownPlaceholderKeyAttribute value:key
            range:NSMakeRange(0, placeholder.length)];
    }
    LCMarkdownRegisterPlaceholder(key, placeholder);
    return placeholder;
}

NSAttributedString *LCMarkdownAttributedString(NSString *notes, CGFloat maxFontSize, UIColor *textColor, BOOL highlightKeywords) {
    return LCMarkdownAttributedStringPending(
        notes, maxFontSize, textColor, highlightKeywords,
        NULL);
}

static NSAttributedString *LCNotesAttributedStringUncached(NSString *notes, BOOL markdown, BOOL *outPending) {
    if (outPending) {
        *outPending = NO;
    }
    // Full notes: the row collapses to 3 lines with Expand, so
    // the text itself must not be pre-truncated (a 480-char cap
    // made expanded/translated notes incomplete). Generous cap
    // only as a safety valve, same as the description section.
    NSString *text = LCUpdaterBoundedTextPrefix(notes, 30000, 20000, @"…", NULL);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSAttributedString *parsed = LCMarkdownAttributedStringPending(text, 14.0, LCUpdaterInkColor(), markdown, outPending);
    if (parsed) {
        return parsed;
    }
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    style.lineSpacing = 3.0;
    style.lineBreakMode = NSLineBreakByWordWrapping;
    return [[NSAttributedString alloc] initWithString:text attributes:@{
        NSFontAttributeName: LCScaledFont(14, UIFontWeightRegular),
        NSForegroundColorAttributeName: LCUpdaterInkColor(),
        NSParagraphStyleAttributeName: style
    }];
}

/// Cache key for a rendered notes/description string: the
/// Dynamic Type category the fonts were scaled for plus the
/// text. Text past the highlight bound keys by SHA-256 of the
/// bounded prefix that actually renders (the uncached path
/// renders exactly that prefix), so >20k notes/descriptions
/// cache too — keying by the full text retained a second
/// unbounded copy per entry, and skipping the cache re-parsed
/// up to 20k characters on every reload/scroll pass (#38).
/// Two texts differing only past the rendered prefix render
/// identically and correctly share the entry.
static NSString *LCAttributedCacheKey(NSString *text) {
    NSString *category = UIApplication.sharedApplication
        .preferredContentSizeCategory ?: @"";
    if (text.length <= LCUpdaterChangelogHighlightMaxLength) {
        return [NSString stringWithFormat:@"%@\n%@",
                                          category, text];
    }
    NSString *bounded = LCUpdaterBoundedTextPrefix(
        text, 30000, 20000, @"…", NULL);
    // "#hash#" prefix cannot collide with a short-text key,
    // which starts with the content-size category.
    return [NSString stringWithFormat:@"#hash#%@\n%@",
        category, LCSHA256Hex(bounded ?: @"")];
}

/// Detail cells re-render the same notes on every reload/scroll
/// pass; cache the rendered string (count- and cost-bounded,
/// keyed as above). Cost is rendered characters: count alone
/// let 24 entries of ~20k attributed characters (plus keys)
/// sit resident through a memory warning.
NSAttributedString *LCNotesAttributedString(NSString *notes) {
    if (!notes.length) {
        return LCNotesAttributedStringUncached(notes, YES, NULL);
    }
    static NSCache<NSString *, NSAttributedString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 24;
        cache.totalCostLimit = 262144;
    });
    NSString *key = LCAttributedCacheKey(notes);
    NSAttributedString *cached = [cache objectForKey:key];
    if (cached) {
        return cached;
    }
    BOOL pending = NO;
    NSAttributedString *rendered =
        LCNotesAttributedStringUncached(notes, YES, &pending);
    // Never cache the plain placeholder: the next reload
    // after the background parse must re-ask and pick up
    // the rendered string from the Markdown cache.
    if (rendered && !pending) {
        [cache setObject:rendered forKey:key
                    cost:rendered.length];
    }
    return rendered;
}

// 1.5.20: full app description for the version page's 简介 section. Unlike
// release notes (a 480-char preview in 13pt secondary), the description is
// where users read the whole introduction, so it renders untruncated at
// the cell's own 14pt primary styling. The generous cap is only a safety
// valve against pathological source metadata.
NSAttributedString *LCDescriptionAttributedString(NSString *description) {
    // Cached like release notes: the Description cell re-renders
    // on every reload/scroll pass, and re-parsing up to 20k chars
    // each time was main-thread churn during transitions (#38).
    if (!description.length) {
        return LCNotesAttributedStringUncached(description, NO, NULL);
    }
    static NSCache<NSString *, NSAttributedString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 8;
        cache.totalCostLimit = 131072;
    });
    NSString *key = LCAttributedCacheKey(description);
    NSAttributedString *cached = [cache objectForKey:key];
    if (cached) {
        return cached;
    }
    BOOL pending = NO;
    NSAttributedString *rendered =
        LCNotesAttributedStringUncached(description, NO, &pending);
    if (rendered && !pending) {
        [cache setObject:rendered forKey:key
                    cost:rendered.length];
    }
    return rendered;
}

@implementation LCUpdaterActionButton
- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    if (UIAccessibilityIsReduceMotionEnabled()) {
        // Keep the alpha cue, drop the scale motion.
        self.alpha = highlighted ? 0.72 : 1.0;
        self.transform = CGAffineTransformIdentity;
        return;
    }
    [UIView animateWithDuration:0.12
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        self.alpha = highlighted ? 0.72 : 1.0;
        self.transform = highlighted ? CGAffineTransformMakeScale(0.96, 0.96) : CGAffineTransformIdentity;
    } completion:nil];
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat extraY = MAX(0.0, (44.0 - CGRectGetHeight(self.bounds)) / 2.0);
    CGRect area = CGRectInset(self.bounds, -6.0, -extraY);
    return CGRectContainsPoint(area, point);
}
@end

static UIColor *LCUpdaterDynamicColor(uint32_t light,
                                      uint32_t dark) {
    return [UIColor colorWithDynamicProvider:
        ^UIColor *(UITraitCollection *traits) {
            uint32_t rgb =
                traits.userInterfaceStyle ==
                        UIUserInterfaceStyleDark
                    ? dark : light;
            return [UIColor
                colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                       green:((rgb >> 8) & 0xFF) / 255.0
                        blue:(rgb & 0xFF) / 255.0
                       alpha:1];
        }];
}
static UIColor *LCUpdaterHexColor(uint32_t rgb) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:1];
}
UIColor *LCUpdaterPaperColor(void) {
    return LCUpdaterDynamicColor(0xFAF9F6, 0x000000);
}
UIColor *LCUpdaterSurfaceColor(void) {
    return LCUpdaterDynamicColor(0xFFFFFF, 0x1C1C1E);
}
UIColor *LCUpdaterInkColor(void) {
    return LCUpdaterDynamicColor(0x14141A, 0xFFFFFF);
}
UIColor *LCUpdaterAccentColor(void) {
    return LCUpdaterDynamicColor(0x5E5CE6, 0xB8ADFF);
}
UIColor *LCUpdaterAccentSolidColor(void) {
    return LCUpdaterHexColor(0x5E5CE6);
}
UIColor *LCUpdaterAccentFillColor(void) {
    return LCUpdaterDynamicColor(0xE9E5FF, 0x3A3454);
}
UIColor *LCUpdaterNeutralFillColor(void) {
    return LCUpdaterDynamicColor(0xEFEDE8, 0x2C2C2E);
}
UIColor *LCUpdaterSecondaryTextColor(void) {
    return LCUpdaterDynamicColor(0x8A8A94, 0x98989F);
}
UIColor *LCUpdaterSuccessTextColor(void) {
    return LCUpdaterDynamicColor(0x1D9E57, 0x30D158);
}
UIColor *LCUpdaterSuccessFillColor(void) {
    return LCUpdaterDynamicColor(0xE5F6EC, 0x123524);
}
UIColor *LCUpdaterDangerColor(void) {
    return LCUpdaterHexColor(0xFF453A);
}
UIColor *LCUpdaterWarningBadgeFillColor(void) {
    return LCUpdaterDynamicColor(0xFFF1DE, 0x3A2A12);
}
UIColor *LCUpdaterWarningBadgeTextColor(void) {
    return LCUpdaterDynamicColor(0xC93400, 0xFFB340);
}
UIColor *LCUpdaterSwitchOnColor(void) {
    return LCUpdaterHexColor(0x30D158);
}
UIColor *LCUpdaterSwitchOffColor(void) {
    return LCUpdaterDynamicColor(0xDDD9D2, 0x39393D);
}
UIColor *LCUpdaterTilePurpleColor(void) {
    return LCUpdaterHexColor(0x7C5CFF);
}
UIColor *LCUpdaterTileOrangeColor(void) {
    return LCUpdaterHexColor(0xFF9F0A);
}
UIColor *LCUpdaterTileBlueColor(void) {
    return LCUpdaterHexColor(0x0A84FF);
}
UIColor *LCUpdaterTileYellowColor(void) {
    return LCUpdaterHexColor(0xFFCC00);
}
UIColor *LCUpdaterTilePinkColor(void) {
    return LCUpdaterHexColor(0xFF6482);
}
UIColor *LCUpdaterTileCyanColor(void) {
    return LCUpdaterHexColor(0x64D2FF);
}
UIColor *LCUpdaterHeroGradientEndColor(void) {
    return LCUpdaterHexColor(0xBF5AF2);
}
void LCUpdaterStyleSwitch(UISwitch *toggle) {
    toggle.onTintColor = LCUpdaterSwitchOnColor();
    toggle.tintColor = LCUpdaterSwitchOffColor();
}
const CGFloat kLCDensityLargeIcon = 44;
const CGFloat kLCDensityLargeName = 16;
const CGFloat kLCDensityLargeRound = 36;
const CGFloat kLCDensityLargeTitle = 28;
const CGFloat kLCDensityLargeRow = 60;
// One tier only (Hui 2026-12-31 A full-large): the
// former small-tier names alias the large values so
// every existing call site (folder page, Settings,
// secondary shared cells) renders large; new code
// should use the Large names.
const CGFloat kLCDensitySmallIcon = 44;
const CGFloat kLCDensitySmallName = 16;
const CGFloat kLCDensitySmallSub = 12;
const CGFloat kLCDensitySmallRound = 36;
const CGFloat kLCDensitySmallTitle = 28;
const CGFloat kLCDensitySmallRow = 60;
const CGFloat kLCDensitySmallSearch = 40;
const CGFloat kLCPageMargin = 16;

UIView *LCUpdaterSectionHeaderView(NSString *title) {
    if (!title.length) { return nil; }
    UIView *header = [[UIView alloc] init];
    // Opaque paper, own bounds only. Grouped style keeps
    // headers non-sticky (prototype: no sticky header,
    // no frosted mask; Hui 2026-12-31).
    header.backgroundColor = LCUpdaterPaperColor();
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = title;
    label.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    label.textColor = LCUpdaterInkColor();
    label.adjustsFontForContentSizeCategory = NO;
    label.accessibilityTraits = UIAccessibilityTraitHeader;
    [header addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor
                           constant:16],
        [label.trailingAnchor
            constraintLessThanOrEqualToAnchor:
                header.trailingAnchor constant:-16],
        [label.topAnchor
            constraintEqualToAnchor:header.topAnchor
                           constant:16],
        [label.bottomAnchor
            constraintEqualToAnchor:header.bottomAnchor
                           constant:-4],
    ]];
    return header;
}

/// Prototype .sec: title 16/700 left, count 12 gray right,
/// both on the 16 margin line.
UIView *LCUpdaterSectionHeaderViewWithTrailing(
        NSString *title, NSString *trailing) {
    if (!title.length) { return nil; }
    if (!trailing.length) {
        return LCUpdaterSectionHeaderView(title);
    }
    UIView *header = [[UIView alloc] init];
    header.backgroundColor = LCUpdaterPaperColor();
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = title;
    label.font = [UIFont systemFontOfSize:16
                                   weight:UIFontWeightBold];
    label.textColor = LCUpdaterInkColor();
    label.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *count = [[UILabel alloc] init];
    count.translatesAutoresizingMaskIntoConstraints = NO;
    count.text = trailing;
    count.font = [UIFont systemFontOfSize:12
                                   weight:UIFontWeightRegular];
    count.textColor = LCUpdaterSecondaryTextColor();
    [header addSubview:label];
    [header addSubview:count];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor
                           constant:16],
        [label.topAnchor
            constraintEqualToAnchor:header.topAnchor
                           constant:16],
        [label.bottomAnchor
            constraintEqualToAnchor:header.bottomAnchor
                           constant:-4],
        [count.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor
                           constant:-16],
        [count.firstBaselineAnchor
            constraintEqualToAnchor:label.firstBaselineAnchor],
        [label.trailingAnchor
            constraintLessThanOrEqualToAnchor:count.leadingAnchor
                                     constant:-8],
    ]];
    return header;
}


UIColor *LCUpdaterSeparatorColor(void) {
    return LCUpdaterDynamicColor(0xECEAE4, 0x2C2C2E);
}
void LCUpdaterApplyPrototypeTableStyle(UITableView *tableView) {
    if (!tableView) { return; }
    // No scroll-edge blur anywhere (prototype has none;
    // Hui 2026-12-31: frosted band over the previous row).
    // Tables are grouped style so section headers never
    // stick; this kills the iOS 26 edge effect layer.
    LCUpdaterHideScrollEdgeEffects(tableView);
    tableView.backgroundColor = LCUpdaterPaperColor();
    tableView.separatorColor = LCUpdaterSeparatorColor();
    tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
    tableView.sectionHeaderTopPadding = 0;
    tableView.insetsLayoutMarginsFromSafeArea = NO;
    tableView.layoutMargins = UIEdgeInsetsMake(0, 16, 0, 16);
    tableView.directionalLayoutMargins =
        NSDirectionalEdgeInsetsMake(0, 16, 0, 16);
}
static UILabel *LCUpdaterPageHeaderLabel(UIView *header,
                                         NSInteger tag) {
    return (UILabel *)[header viewWithTag:tag];
}
void LCUpdaterUpdatePageHeader(UIView *header,
                               NSString *kicker,
                               NSString *title,
                               NSString *meta) {
    UILabel *k = LCUpdaterPageHeaderLabel(header, 101);
    UILabel *t = LCUpdaterPageHeaderLabel(header, 102);
    UILabel *m = LCUpdaterPageHeaderLabel(header, 103);
    k.attributedText = kicker.length
        ? [[NSAttributedString alloc]
              initWithString:kicker.uppercaseString
                  attributes:@{NSKernAttributeName: @1.4}]
        : nil;
    k.hidden = kicker.length == 0;
    t.text = title;
    t.hidden = title.length == 0;
    m.text = meta;
    m.hidden = meta.length == 0;
}
UIView *LCUpdaterPageHeaderView(NSString *kicker,
                                NSString *title,
                                NSString *meta) {
    return LCUpdaterPageHeaderViewWithInsets(
        kicker, title, meta, 12, 4);
}
/// Former small-tier header; full-large unification
/// (Hui 2026-12-31) makes it identical to the large
/// header (title 28 via the aliased constant).
UIView *LCUpdaterPageHeaderViewSmall(NSString *kicker,
                                     NSString *title,
                                     NSString *meta) {
    return LCUpdaterPageHeaderViewWithTitleSize(
        kicker, title, meta, 12, 4, kLCDensitySmallTitle);
}
UIView *LCUpdaterPageHeaderViewWithInsets(
        NSString *kicker, NSString *title, NSString *meta,
        CGFloat topInset, CGFloat bottomInset) {
    return LCUpdaterPageHeaderViewWithTitleSize(
        kicker, title, meta, topInset, bottomInset,
        kLCDensityLargeTitle);
}
UIView *LCUpdaterPageHeaderViewWithTitleSize(
        NSString *kicker, NSString *title, NSString *meta,
        CGFloat topInset, CGFloat bottomInset,
        CGFloat titleSize) {
    UIView *header = [[UIView alloc] init];
    header.backgroundColor = [UIColor clearColor];
    UILabel *k = [[UILabel alloc] init];
    k.tag = 101;
    k.font = [UIFont systemFontOfSize:12
                               weight:UIFontWeightBold];
    k.textColor = LCUpdaterAccentColor();
    k.numberOfLines = 1;
    k.lineBreakMode = NSLineBreakByTruncatingTail;
    UILabel *t = [[UILabel alloc] init];
    t.tag = 102;
    t.font = [UIFont systemFontOfSize:titleSize
                               weight:UIFontWeightHeavy];
    t.textColor = LCUpdaterInkColor();
    t.numberOfLines = 1;
    t.lineBreakMode = NSLineBreakByTruncatingTail;
    t.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *m = [[UILabel alloc] init];
    m.tag = 103;
    m.font = [UIFont systemFontOfSize:12
                               weight:UIFontWeightRegular];
    m.textColor = LCUpdaterSecondaryTextColor();
    m.numberOfLines = 1;
    m.lineBreakMode = NSLineBreakByTruncatingTail;
    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[k, t, m]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentLeading;
    stack.spacing = 4;
    [stack setCustomSpacing:4 afterView:k];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor
            constraintEqualToAnchor:header.leadingAnchor
                           constant:16],
        [stack.trailingAnchor
            constraintEqualToAnchor:header.trailingAnchor
                           constant:-16],
        [stack.topAnchor
            constraintEqualToAnchor:header.topAnchor
                           constant:topInset],
        [stack.bottomAnchor
            constraintEqualToAnchor:header.bottomAnchor
                           constant:-bottomInset],
    ]];
    LCUpdaterUpdatePageHeader(header, kicker, title, meta);
    return header;
}


void LCUpdaterInstallSecondaryPageHeader(
    UIViewController *controller) {
    if (![controller isKindOfClass:
            [UITableViewController class]]) {
        return;
    }
    UITableViewController *tableController =
        (UITableViewController *)controller;
    NSArray<UIViewController *> *stack =
        controller.navigationController.viewControllers;
    if (stack.count < 2 ||
        stack.lastObject != controller ||
        tableController.tableView.tableHeaderView ||
        !controller.title.length) {
        return;
    }
    NSString *parent =
        stack[stack.count - 2].title;
    NSString *kicker = parent.length
        ? [@"‹ " stringByAppendingString:parent] : nil;
    UIView *header = LCUpdaterPageHeaderView(
        kicker, controller.title, nil);
    LCSizeTableHeader(tableController.tableView, header);
}

void LCUpdaterStyleSearchBar(UISearchBar *bar) {
    bar.searchBarStyle = UISearchBarStyleMinimal;
    bar.backgroundImage = [UIImage new];
    // Prototype search h40 r16, font 14, locked density
    // (cap 1.0) on every page: the scaled 16pt font +
    // Dynamic Type let the system field reach ~52pt
    // capsule-shaped on device (Hui 2026-12-31). Field
    // height pinned 40 here so Updates/Discover/Tweaks
    // and modal search all share the one geometry.
    bar.maximumContentSizeCategory =
        UIContentSizeCategoryLarge;
    UITextField *field = bar.searchTextField;
    // Search fill = neutral token (dark #2C2C2E).
    field.backgroundColor = LCUpdaterNeutralFillColor();
    field.borderStyle = UITextBorderStyleNone;
    field.layer.cornerRadius = 16;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.clipsToBounds = YES;
    field.font = [UIFont systemFontOfSize:14
                                   weight:UIFontWeightRegular];
    field.adjustsFontForContentSizeCategory = NO;
    field.maximumContentSizeCategory =
        UIContentSizeCategoryLarge;
    // No constraints on the field itself: it is frame-
    // managed inside UISearchBar, and pinning its height
    // with autoresizing off collapsed it to invisible on
    // device (Hui 2026-12-31, Updates/Discover search
    // gone, only "+" left). Bar height 40 is pinned at
    // the call sites / search row; font locked above.
}

/// Single source for action-pill colors. Alpha tints over the
/// cell background hold up in dark mode (systemBlue/systemOrange
/// are dynamic); text is the full-strength system color.
static void LCUpdaterPillColors(LCPillStyle style,
                                UIColor **background,
                                UIColor **foreground) {
    switch (style) {
        case LCPillStylePrimary: // Update
        case LCPillStyleSecondary: // Install
            // Light mode all-light (Hui 2026-12-31):
            // accent shallow fill + accent text, no
            // solid/black fill. Dark: deep accent fill.
            *background = LCUpdaterAccentFillColor();
            *foreground = LCUpdaterAccentColor();
            break;
        case LCPillStyleReinstall:
            *background = LCUpdaterWarningBadgeFillColor();
            *foreground = LCUpdaterWarningBadgeTextColor();
            break;
        case LCPillStyleNeutral: // Manage / other
        default:
            *background = LCUpdaterNeutralFillColor();
            *foreground = LCUpdaterSecondaryTextColor();
            break;
    }
}

void LCStylePillButton(UIButton *button, NSString *title, LCPillStyle style) {
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitle:title forState:UIControlStateHighlighted];
    button.titleLabel.font = LCScaledFont(13, UIFontWeightSemibold);
    button.titleLabel.textAlignment = NSTextAlignmentCenter;
    // Fixed 68x30 pills (Hui's settled design): one line, shrink-to-fit.
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.8;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.titleLabel.numberOfLines = 1;
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.layer.cornerRadius = kActionPillRadius;
    button.clipsToBounds = YES;
    UIColor *background = nil;
    UIColor *foreground = nil;
    LCUpdaterPillColors(style, &background, &foreground);
    button.backgroundColor = background;
    [button setTitleColor:foreground forState:UIControlStateNormal];
    [button setTitleColor:foreground forState:UIControlStateHighlighted];
}

void LCActivateFixedSize(UIView *view, CGFloat width, CGFloat height) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [view setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [view setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [view setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    [NSLayoutConstraint activateConstraints:@[
        [view.widthAnchor constraintEqualToConstant:width],
        [view.heightAnchor constraintEqualToConstant:height]
    ]];
}

UIButton *LCUpdaterMakeRoundActionButton(void) {
    return LCUpdaterMakeRoundActionButtonWithSize(36);
}
UIButton *LCUpdaterMakeRoundActionButtonWithSize(CGFloat size) {
    UIButton *button = [LCUpdaterActionButton
        buttonWithType:UIButtonTypeCustom];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.layer.cornerRadius = size / 2;
    button.layer.cornerCurve = kCACornerCurveContinuous;
    button.clipsToBounds = YES;
    [button.widthAnchor constraintEqualToConstant:size].active = YES;
    [button.heightAnchor constraintEqualToConstant:size].active = YES;
    return button;
}

void LCUpdaterStyleRoundActionButtonWithSymbol(
        UIButton *button, NSString *symbol,
        LCPillStyle style) {
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration
            configurationWithPointSize:15
                                weight:UIImageSymbolWeightSemibold];
    [button setImage:[UIImage systemImageNamed:symbol
                             withConfiguration:config]
            forState:UIControlStateNormal];
    [button setTitle:nil forState:UIControlStateNormal];
    UIColor *background = nil;
    UIColor *foreground = nil;
    LCUpdaterPillColors(style, &background, &foreground);
    button.backgroundColor = background;
    button.tintColor = foreground;
}
void LCUpdaterStyleRoundActionButton(UIButton *button,
                                     NSString *title,
                                     LCPillStyle style) {
    NSString *symbol = @"chevron.right";
    if ([title isEqualToString:LCLocalized(@"Update")]) {
        symbol = @"arrow.down";
    } else if ([title isEqualToString:LCLocalized(@"Install")] ||
               [title isEqualToString:
                   LCLocalized(@"Reinstall")]) {
        // Icon unity (Hui 2026-12-31): download / update /
        // install / reinstall all arrow.down;
        // arrow.clockwise is check/refresh/sync/retry only.
        symbol = @"arrow.down";
    } else if ([title isEqualToString:LCLocalized(@"Manage")]) {
        // Prototype Installed row: soft check = up to
        // date; Manage stays on long-press / row tap
        // (Hui 2026-12-31, was ellipsis).
        symbol = @"checkmark";
    }
    // Radius owned by the maker (36 full-large).
    LCUpdaterStyleRoundActionButtonWithSymbol(
        button, symbol, style);
}

UIButton *LCMakeSizedPill(NSString *title, LCPillStyle style, CGFloat width, CGFloat height, CGFloat radius) {
    UIButton *button = [LCUpdaterActionButton buttonWithType:UIButtonTypeCustom];
    LCStylePillButton(button, title, style);
    button.layer.cornerRadius = radius;
    // Fixed size; contentEdgeInsets is not used (deprecated in iOS 15).
    LCActivateFixedSize(button, width, height);
    return button;
}

UIButton *LCMakePillButton(NSString *title, LCPillStyle style) {
    return LCMakeSizedPill(title, style, kActionPillWidth, kActionPillHeight, kActionPillRadius);
}

UIButton *LCMakeCTAButton(NSString *title) {
    return LCMakeSizedPill(title, LCPillStylePrimary, 132.0, 36.0, 18.0);
}

void LCStyleCurrentBadge(UILabel *badge) {
    badge.text = LCLocalized(@"Current");
    badge.font = LCScaledFont(11, UIFontWeightSemibold);
    badge.textAlignment = NSTextAlignmentCenter;
    badge.adjustsFontForContentSizeCategory = YES;
    // Fixed 40x20 badge (settled dimension, do not widen): English
    // "Current"/"Ignored"/"Target"/"Latest" overflow 40pt at 11pt,
    // so shrink the text to fit instead of truncating it.
    badge.numberOfLines = 1;
    badge.adjustsFontSizeToFitWidth = YES;
    badge.minimumScaleFactor = 0.5;
    badge.baselineAdjustment = UIBaselineAdjustmentAlignCenters;
    badge.textColor = LCUpdaterSecondaryTextColor();
    badge.backgroundColor = LCUpdaterNeutralFillColor();
    badge.layer.cornerRadius = 10.0;
    badge.clipsToBounds = YES;
}

UIBarButtonItem *LCSymbolBarItem(NSString *symbol, NSString *fallbackTitle, id target, SEL action) {
    UIImage *image = [UIImage systemImageNamed:symbol];
    UIBarButtonItem *item = image
        ? [[UIBarButtonItem alloc] initWithImage:image style:UIBarButtonItemStylePlain target:target action:action]
        : [[UIBarButtonItem alloc] initWithTitle:fallbackTitle style:UIBarButtonItemStylePlain target:target action:action];
    item.accessibilityLabel = fallbackTitle;
    return item;
}

// Alert name lists: cap at 5 lines so a long failure list cannot push
// the buttons off screen under iOS 26's oversized alert buttons.
NSString *LCUpdaterTruncatedNameList(NSArray<NSString *> *names) {
    if (names.count <= 5) {
        return [names componentsJoinedByString:@"\n"];
    }
    NSMutableArray<NSString *> *lines =
        [[names subarrayWithRange:NSMakeRange(0, 5)] mutableCopy];
    [lines addObject:LCLocalizedFormat(@"More: %lu…", (unsigned long)(names.count - 5))];
    return [lines componentsJoinedByString:@"\n"];
}

static UIImage *LCFallbackAppIcon(void) {
    // Static: every icon-less cell configure asked the
    // system image catalog again.
    static UIImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        image = [UIImage systemImageNamed:@"app.fill"]
            ?: [UIImage systemImageNamed:@"square.dashed"];
    });
    return image;
}

void LCApplyIconBorder(UIImageView *view) {
    if (view.layer.borderWidth != 0.5) {
        view.layer.borderWidth = 0.5;
    }
    CGColorRef border = LCUpdaterSeparatorColor().CGColor;
    if (!CGColorEqualToColor(view.layer.borderColor, border)) {
        view.layer.borderColor = border;
    }
}

UIImageView *LCMakeAppIconView(void) {
    UIImageView *view = [[UIImageView alloc] init];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    view.layer.cornerRadius = 12.0;
    view.layer.cornerCurve = kCACornerCurveContinuous;
    view.clipsToBounds = YES;
    view.contentMode = UIViewContentModeScaleAspectFill;
    view.backgroundColor = LCUpdaterNeutralFillColor();
    LCApplyIconBorder(view);
    return view;
}

void LCApplyIcon(UIImageView *view, UIImage *icon) {
    // Same-value gates: cell configure calls this per
    // dequeue even when the icon is already showing; each
    // write dirties the layer / re-rasterizes the tile.
    UIImage *image = icon ?: LCFallbackAppIcon();
    if (view.image != image) {
        view.image = image;
    }
    UIColor *tint = icon ? nil : LCUpdaterSecondaryTextColor();
    if (view.tintColor != tint &&
        ![view.tintColor isEqual:tint]) {
        view.tintColor = tint;
    }
    UIViewContentMode mode = icon
        ? UIViewContentModeScaleAspectFill
        : UIViewContentModeScaleAspectFit;
    if (view.contentMode != mode) {
        view.contentMode = mode;
    }
    UIColor *background = LCUpdaterNeutralFillColor();
    if (![view.backgroundColor isEqual:background]) {
        view.backgroundColor = background;
    }
    LCApplyIconBorder(view);
}

#pragma mark - Remote icon cache


@interface LCUpdaterIconLoader () <NSURLSessionDataDelegate>
@end

@implementation LCUpdaterIconLoader {
    NSCache<NSString *, UIImage *> *_memory;
    NSURLSession *_session;
    dispatch_queue_t _queue;
    // Bounded decode/PNG-encode queue (max 2): ImageIO
    // thumbnailing a source-controlled body must not run
    // on the serial session delegate queue, where one
    // slow decode stalled every other icon's callbacks.
    NSOperationQueue *_decodeQueue;
    // _queue only: waiters by key, keys waiting for an
    // in-flight slot (FIFO), their URLs, and the number
    // of download tasks currently started.
    NSMutableDictionary<NSString *, NSMutableArray *> *_pending;
    NSMutableArray<NSString *> *_waitingKeys;
    NSMutableDictionary<NSString *, NSURL *> *_waitingURLs;
    NSUInteger _inFlightCount;
    // _queue only: decode jobs waiting for a decode slot
    // (LIFO, capped) and the number currently decoding.
    // Admission is explicit because NSOperationQueue alone
    // bounds concurrency, not queue length: fast-scrolling
    // enqueued a disk-decode operation per distinct icon,
    // each retaining its key/path/waiters, and visible
    // rows waited FIFO behind rows already scrolled past.
    NSMutableArray<NSDictionary *> *_waitingDecodeJobs;
    NSUInteger _decodeInFlightCount;
    // _queue only: bytes retained by waiting decode jobs
    // (network bodies / disk file sizes). Count alone let
    // 128 jobs x the 5 MiB body cap pin ~640 MB.
    NSUInteger _waitingDecodeBytes;
    // _queue only: key -> failure date. Without a negative
    // cache every redisplay of a 404 / undecodable icon
    // re-downloaded it, competing with visible icons.
    NSMutableDictionary<NSString *, NSDate *> *_negativeCache;
    // Disk prune enumerates/stats up to the file cap; on the
    // serial _queue it stalled admission and delivery.
    dispatch_queue_t _pruneQueue;
    BOOL _pruneScheduled; // _queue only
    // Delegate-queue only: in-flight download buffers/keys
    // by task identifier, so the body can be capped while
    // streaming instead of after it is fully buffered.
    NSMutableDictionary<NSNumber *, NSMutableData *> *_taskBuffers;
    NSMutableDictionary<NSNumber *, NSString *> *_taskKeys;
    // Delegate-queue only: HTTP status that cancelled a
    // task (non-2xx / oversized), so the negative cache
    // can tell a permanent 404 from a transient outage.
    // -1 = oversized body (permanent for this URL).
    NSMutableDictionary<NSNumber *, NSNumber *> *_taskStatuses;
    NSString *_diskDirectory;
    NSUInteger _writesSincePrune;
}

// Icon bounds. The URL and the bytes are source-controlled:
// a 5 MiB body can still decode to a 10000x10000 bitmap
// (~400 MB), and every distinct URL added a disk file
// forever. So: body capped while streaming, source pixels
// capped before decode, decode is a 256px thumbnail (the
// largest icon slot is 48pt), only the thumbnail is
// disk-cached, and the disk cache prunes oldest-first to
// a byte/file cap.
static const NSUInteger kIconMaxBodyBytes = 5 * 1024 * 1024;
static const NSUInteger kIconMaxSourceDimension = 4096;
static const NSUInteger kIconMaxSourcePixels = 16 * 1024 * 1024;
static const NSUInteger kIconThumbnailPixels = 144; // 48pt slot @3x
static const unsigned long long kIconDiskMaxBytes =
    32ULL * 1024 * 1024;
static const NSUInteger kIconDiskMaxFiles = 2048;
// Concurrency bounds: every distinct icon URL used to
// start a task immediately, so a source listing hundreds
// of apps opened hundreds of connections (and buffered
// up to the body cap each). At most 8 downloads run at
// once, the rest wait FIFO; decode + PNG encode run on
// a separate queue capped at 2, off the delegate queue.
static const NSUInteger kIconMaxInFlight = 8;
static const NSUInteger kIconMaxConcurrentDecodes = 2;

+ (instancetype)sharedLoader {
    static LCUpdaterIconLoader *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterIconLoader alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _memory = [[NSCache alloc] init];
        _memory.countLimit = 384;
        // Cost is decoded pixels (w*h*4): count alone let 200
        // large icons sit resident through a memory warning.
        _memory.totalCostLimit = 32 * 1024 * 1024;
        _pending = [NSMutableDictionary dictionary];
        _waitingKeys = [NSMutableArray array];
        _waitingURLs = [NSMutableDictionary dictionary];
        _waitingDecodeJobs = [NSMutableArray array];
        _negativeCache = [NSMutableDictionary dictionary];
        _pruneQueue = dispatch_queue_create(
            "com.lcappupdater.icons.prune", DISPATCH_QUEUE_SERIAL);
        _decodeQueue = [[NSOperationQueue alloc] init];
        _decodeQueue.maxConcurrentOperationCount =
            (NSInteger)kIconMaxConcurrentDecodes;
        _decodeQueue.name = @"com.lcappupdater.icons.decode";
        _taskBuffers = [NSMutableDictionary dictionary];
        _taskKeys = [NSMutableDictionary dictionary];
        _taskStatuses = [NSMutableDictionary dictionary];
        _queue = dispatch_queue_create("com.lcappupdater.icons", DISPATCH_QUEUE_SERIAL);
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.timeoutIntervalForRequest = 15;
        config.timeoutIntervalForResource = 30;
        NSOperationQueue *delegateQueue =
            [[NSOperationQueue alloc] init];
        delegateQueue.maxConcurrentOperationCount = 1;
        // The session retains its delegate; the loader is a
        // process-lifetime singleton, so no cycle to break.
        _session = [NSURLSession sessionWithConfiguration:config
                                                 delegate:self
                                            delegateQueue:delegateQueue];
        NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        NSString *directory = [[caches URLByAppendingPathComponent:@"LCAppUpdater" isDirectory:YES] URLByAppendingPathComponent:@"icons" isDirectory:YES].path;
        [[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
        _diskDirectory = directory;
        // Legacy caches hold full-size originals with no cap.
        dispatch_async(_queue, ^{
            [self schedulePruneDiskCache];
        });
    }
    return self;
}

- (NSString *)diskPathForKey:(NSString *)key {
    return [_diskDirectory stringByAppendingPathComponent:[LCSHA256Hex(key) stringByAppendingString:@".img"]];
}

/// Coalesced prune scheduling. _queue only; the prune
/// itself runs on _pruneQueue so enumerating/statting the
/// cache never stalls icon admission on the serial queue.
- (void)schedulePruneDiskCache {
    if (_pruneScheduled) {
        return;
    }
    _pruneScheduled = YES;
    dispatch_async(_pruneQueue, ^{
        [self pruneDiskCache];
        dispatch_async(self->_queue, ^{
            self->_pruneScheduled = NO;
            if (self->_writesSincePrune >= 32) {
                self->_writesSincePrune = 0;
                [self schedulePruneDiskCache];
            }
        });
    });
}

/// Oldest-first prune to the disk byte/file caps. Runs on
/// _pruneQueue (init + after writes).
- (void)pruneDiskCache {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *names =
        [fm contentsOfDirectoryAtPath:_diskDirectory error:nil];
    if (!names.count) {
        return;
    }
    NSMutableArray<NSDictionary *> *files =
        [NSMutableArray array];
    unsigned long long total = 0;
    for (NSString *name in names) {
        NSString *path =
            [_diskDirectory stringByAppendingPathComponent:name];
        NSDictionary *attrs =
            [fm attributesOfItemAtPath:path error:nil];
        if (![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) {
            continue;
        }
        unsigned long long size = [attrs[NSFileSize]
            unsignedLongLongValue];
        total += size;
        [files addObject:@{
            @"path": path,
            @"size": @(size),
            @"date": attrs[NSFileModificationDate] ?: [NSDate date],
        }];
    }
    [files sortUsingComparator:
        ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"date"] compare:b[@"date"]];
        }];
    NSUInteger remaining = files.count;
    NSDate *recentCutoff =
        [NSDate dateWithTimeIntervalSinceNow:-60];
    for (NSDictionary *file in files) {
        if (total <= kIconDiskMaxBytes &&
            remaining <= kIconDiskMaxFiles) {
            break;
        }
        // Never delete a just-written file (or an atomic
        // write's temp file, now that prune no longer
        // serializes with writes on _queue); the next prune
        // collects it if it is still over cap then.
        if ([file[@"date"] compare:recentCutoff] ==
                NSOrderedDescending) {
            continue;
        }
        if ([fm removeItemAtPath:file[@"path"] error:nil]) {
            total -= [file[@"size"] unsignedLongLongValue];
            remaining--;
        }
    }
}

/// Downsampled decode: reject oversized source pixels from
/// the image header before any bitmap is allocated, then
/// let ImageIO produce a thumbnail instead of the full
/// image. nil for non-images / oversized sources.
- (UIImage *)decodedIconFromData:(NSData *)data {
    if (!data.length || data.length > kIconMaxBodyBytes) {
        return nil;
    }
    CGImageSourceRef source = CGImageSourceCreateWithData(
        (__bridge CFDataRef)data, NULL);
    if (!source) {
        return nil;
    }
    UIImage *image = nil;
    if (CGImageSourceGetCount(source) > 0) {
        NSDictionary *props = (__bridge_transfer NSDictionary *)
            CGImageSourceCopyPropertiesAtIndex(source, 0, NULL);
        NSUInteger width =
            [props[(__bridge NSString *)kCGImagePropertyPixelWidth]
                unsignedIntegerValue];
        NSUInteger height =
            [props[(__bridge NSString *)kCGImagePropertyPixelHeight]
                unsignedIntegerValue];
        if (width > 0 && height > 0 &&
            width <= kIconMaxSourceDimension &&
            height <= kIconMaxSourceDimension &&
            width <= kIconMaxSourcePixels / height) {
            NSDictionary *options = @{
                (__bridge NSString *)
                    kCGImageSourceCreateThumbnailFromImageAlways:
                    @YES,
                (__bridge NSString *)
                    kCGImageSourceCreateThumbnailWithTransform:
                    @YES,
                (__bridge NSString *)
                    kCGImageSourceThumbnailMaxPixelSize:
                    @(kIconThumbnailPixels),
                (__bridge NSString *)
                    kCGImageSourceShouldCacheImmediately: @YES,
            };
            CGImageRef thumb = CGImageSourceCreateThumbnailAtIndex(
                source, 0, (__bridge CFDictionaryRef)options);
            if (thumb) {
                image = [UIImage imageWithCGImage:thumb];
                CGImageRelease(thumb);
            }
        }
    }
    CFRelease(source);
    return image;
}

- (void)deliverImage:(UIImage *)image toBlocks:(NSArray *)blocks {
    if (!blocks.count) { return; }
    dispatch_async(dispatch_get_main_queue(), ^{
        for (void (^block)(UIImage *) in blocks) {
            block(image);
        }
    });
}

/// Admit waiting decode jobs LIFO while slots are free.
/// _queue only. Newest first serves the rows on screen,
/// exactly like the download waiting keys.
- (void)pumpDecodeJobs {
    while (_decodeInFlightCount < kIconMaxConcurrentDecodes &&
           _waitingDecodeJobs.count) {
        NSDictionary *job = _waitingDecodeJobs.firstObject;
        [_waitingDecodeJobs removeObjectAtIndex:0];
        NSUInteger jobBytes = [job[@"bytes"] unsignedIntegerValue];
        _waitingDecodeBytes = _waitingDecodeBytes >= jobBytes
            ? _waitingDecodeBytes - jobBytes : 0;
        void (^work)(void) = job[@"work"];
        _decodeInFlightCount++;
        [_decodeQueue addOperationWithBlock:^{
            work();
            dispatch_async(self->_queue, ^{
                if (self->_decodeInFlightCount > 0) {
                    self->_decodeInFlightCount--;
                }
                [self pumpDecodeJobs];
            });
        }];
    }
}

/// Queue one decode job (disk read+decode, or network
/// decode+PNG encode) under the same cap/LIFO discipline
/// as downloads. Past either cap the oldest waiting job
/// is dropped and its waiters resolve nil (placeholder
/// stays; a later display retries) instead of the queue
/// growing without bound. The byte budget is the real
/// bound: a network job retains its body (up to the
/// 5 MiB cap) while it waits, so the old count-only cap
/// (128) could pin ~640 MB behind two decode slots.
/// _queue only; work runs on the decode queue, drop runs
/// here on _queue.
static const NSUInteger kIconMaxWaitingDecodeJobs = 128;
static const NSUInteger kIconMaxWaitingDecodeBytes =
    24 * 1024 * 1024;
- (void)enqueueDecodeJobForKey:(NSString *)key
                         bytes:(NSUInteger)bytes
                          work:(void (^)(void))work
                          drop:(void (^)(void))drop {
    [_waitingDecodeJobs insertObject:@{
        @"key": key ?: @"",
        @"bytes": @(bytes),
        @"work": [work copy],
        @"drop": [drop copy],
    } atIndex:0];
    _waitingDecodeBytes += bytes;
    // Drop oldest (tail of the LIFO queue) until both caps
    // fit; never drop the job just admitted (a single job
    // is at most the 5 MiB body cap, under the budget).
    while (_waitingDecodeJobs.count > 1 &&
           (_waitingDecodeJobs.count >
                kIconMaxWaitingDecodeJobs ||
            _waitingDecodeBytes >
                kIconMaxWaitingDecodeBytes)) {
        NSDictionary *dropped = _waitingDecodeJobs.lastObject;
        [_waitingDecodeJobs removeLastObject];
        NSUInteger droppedBytes =
            [dropped[@"bytes"] unsignedIntegerValue];
        _waitingDecodeBytes =
            _waitingDecodeBytes >= droppedBytes
                ? _waitingDecodeBytes - droppedBytes : 0;
        void (^dropBlock)(void) = dropped[@"drop"];
        if (dropBlock) { dropBlock(); }
    }
    [self pumpDecodeJobs];
}

/// Negative cache, tiered by failure kind. Permanent
/// for this URL (404/other 4xx, undecodable or oversized
/// body, refused redirect): not retried for 5 minutes —
/// every redisplay used to re-download it, and a list
/// full of dead icon URLs kept download slots busy with
/// known failures ahead of visible icons. Transient
/// (offline, timeout, DNS, 408/429/5xx): 15s only, so
/// icons recover promptly when connectivity returns
/// instead of staying blank 5 minutes after a blip.
/// Values are expiry dates. Queue-cap drops are NOT
/// failures and never land here. _queue only.
static const NSTimeInterval kIconNegativeCacheTTL = 300;
static const NSTimeInterval kIconTransientFailureTTL = 15;
static const NSUInteger kIconNegativeCacheMaxEntries = 512;
- (BOOL)iconNegativelyCachedForKey:(NSString *)key {
    NSDate *expiresAt = _negativeCache[key];
    if (!expiresAt) {
        return NO;
    }
    if ([[NSDate date] compare:expiresAt] ==
            NSOrderedAscending) {
        return YES;
    }
    [_negativeCache removeObjectForKey:key];
    return NO;
}
- (void)recordIconFailureForKey:(NSString *)key
                            ttl:(NSTimeInterval)ttl {
    if (!key.length) {
        return;
    }
    _negativeCache[key] =
        [NSDate dateWithTimeIntervalSinceNow:ttl];
    if (_negativeCache.count > kIconNegativeCacheMaxEntries) {
        NSArray<NSString *> *oldestFirst =
            [_negativeCache keysSortedByValueUsingComparator:
                ^NSComparisonResult(id a, id b) {
                    return [(NSDate *)a compare:(NSDate *)b];
                }];
        NSUInteger excess = _negativeCache.count -
            kIconNegativeCacheMaxEntries;
        for (NSUInteger i = 0; i < excess &&
             i < oldestFirst.count; i++) {
            [_negativeCache removeObjectForKey:oldestFirst[i]];
        }
    }
}

- (void)resolveKey:(NSString *)key
              data:(NSData *)data
             error:(NSError *)error
        httpStatus:(NSInteger)httpStatus {
    // Called on the session delegate queue: hand the
    // decode and the PNG encode of the thumbnail to the
    // bounded decode admission instead of stalling every
    // other task's delegate callbacks behind ImageIO.
    // Admission state lives on _queue, so enqueue there;
    // the job retains the body (already capped) only
    // while it waits within the cap.
    dispatch_async(_queue, ^{
        [self enqueueDecodeJobForKey:key
                               bytes:data.length
                                work:^{
            UIImage *image = error ? nil
                : [self decodedIconFromData:data];
            // Only the downsampled thumbnail reaches disk
            // (PNG keeps alpha); the source-controlled
            // original never does.
            NSData *thumbnailData = image
                ? UIImagePNGRepresentation(image) : nil;
            dispatch_async(self->_queue, ^{
                if (image) {
                    [self->_negativeCache removeObjectForKey:key];
                    [self->_memory setObject:image forKey:key
                        cost:(NSUInteger)(image.size.width *
                            image.scale * image.size.height *
                            image.scale * 4)];
                } else {
                    // Tier the negative cache (see above):
                    // network errors and retryable HTTP
                    // statuses are transient; a definitive
                    // HTTP answer, an oversized body
                    // (httpStatus -1, or streaming-cancel
                    // with no status), and an undecodable
                    // body are permanent for this URL.
                    NSTimeInterval ttl = kIconNegativeCacheTTL;
                    if (httpStatus == 408 || httpStatus == 429 ||
                        httpStatus >= 500) {
                        ttl = kIconTransientFailureTTL;
                    } else if (error &&
                        [error.domain isEqualToString:
                            NSURLErrorDomain] &&
                        error.code != NSURLErrorCancelled) {
                        ttl = kIconTransientFailureTTL;
                    } else if (!error && !data.length &&
                               httpStatus == 0) {
                        // No task / no body / no status:
                        // nothing definitive was learned.
                        ttl = kIconTransientFailureTTL;
                    }
                    [self recordIconFailureForKey:key ttl:ttl];
                }
                if (thumbnailData.length) {
                    // Atomic write+rename on the serial IO
                    // (_pruneQueue) queue, not _queue: admission
                    // and cache hits must not queue behind disk.
                    // FIFO there also orders this write before
                    // any later stat of the same key.
                    NSString *writePath =
                        [self diskPathForKey:key];
                    dispatch_async(self->_pruneQueue, ^{
                        [thumbnailData writeToFile:writePath
                                        atomically:YES];
                    });
                    // Prune enumerates+stats the cache; it runs
                    // coalesced on its own queue (see
                    // schedulePruneDiskCache), requested every
                    // 32 writes to bound cap overshoot.
                    if (++self->_writesSincePrune >= 32) {
                        self->_writesSincePrune = 0;
                        [self schedulePruneDiskCache];
                    }
                }
                NSArray *blocks = [self->_pending[key] copy];
                [self->_pending removeObjectForKey:key];
                [self deliverImage:image
                          toBlocks:blocks ?: @[]];
            });
        } drop:^{
            NSArray *blocks = [self->_pending[key] copy];
            [self->_pending removeObjectForKey:key];
            [self deliverImage:nil toBlocks:blocks ?: @[]];
        }];
    });
}

- (void)clearMemoryCache {
    [_memory removeAllObjects];
}

/// Start one download now. _queue only; the caller has
/// already decided a slot is free. The slot is returned
/// in didCompleteWithError (before decode), so a slow
/// decode never holds a network slot.
- (void)startIconDownloadForKey:(NSString *)key
                            url:(NSURL *)url {
    _inFlightCount++;
    NSMutableURLRequest *request =
        [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 15;
    [request setValue:@"LCAppUpdater/1.0 (LiveContainer; iOS)"
        forHTTPHeaderField:@"User-Agent"];
    NSURLSessionDataTask *task =
        [_session dataTaskWithRequest:request];
    if (!task) {
        _inFlightCount--;
        [self resolveKey:key data:nil error:nil httpStatus:0];
        return;
    }
    // Registered before resume; the delegate queue is
    // serial, so buffer/key access stays single-threaded
    // once the task starts. Registration itself must not
    // race a delegate callback for another task.
    NSOperationQueue *delegateQueue = _session.delegateQueue;
    [delegateQueue addOperationWithBlock:^{
        self->_taskBuffers[@(task.taskIdentifier)] =
            [NSMutableData data];
        self->_taskKeys[@(task.taskIdentifier)] = key;
        [task resume];
    }];
}

/// Admit waiting keys FIFO while slots are free.
/// _queue only.
- (void)pumpWaitingIcons {
    while (_inFlightCount < kIconMaxInFlight &&
           _waitingKeys.count) {
        NSString *key = _waitingKeys.firstObject;
        [_waitingKeys removeObjectAtIndex:0];
        NSURL *url = _waitingURLs[key];
        [_waitingURLs removeObjectForKey:key];
        // Pending is removed only when the key resolves,
        // so a waiting key always still has waiters; the
        // check keeps a future cancellation path from
        // starting a download nobody wants.
        if (url && _pending[key]) {
            [self startIconDownloadForKey:key url:url];
        }
    }
}

/// Start now if a slot is free and nobody is ahead in
/// line, else enqueue. _queue only. Waiting keys are LIFO
/// (newest first) and capped: fast-scrolling a 516-row list
/// used to enqueue hundreds of FIFO downloads for rows
/// already scrolled past, and the visible rows' icons
/// waited behind all of them. Newest-first serves the rows
/// on screen; the cap drops the oldest waiters (resolved
/// with nil, placeholder stays) instead of growing forever.
static const NSUInteger kIconMaxWaitingKeys = 128;
- (void)queueOrStartIconDownloadForKey:(NSString *)key
                                   url:(NSURL *)url {
    if (_inFlightCount < kIconMaxInFlight &&
        !_waitingKeys.count) {
        [self startIconDownloadForKey:key url:url];
        return;
    }
    if (!_waitingURLs[key]) {
        [_waitingKeys insertObject:key atIndex:0];
        _waitingURLs[key] = url;
        while (_waitingKeys.count > kIconMaxWaitingKeys) {
            NSString *dropped = _waitingKeys.lastObject;
            [_waitingKeys removeLastObject];
            [_waitingURLs removeObjectForKey:dropped];
            NSArray *blocks = [self->_pending[dropped] copy];
            [self->_pending removeObjectForKey:dropped];
            [self deliverImage:nil toBlocks:blocks ?: @[]];
        }
    }
    [self pumpWaitingIcons];
}

/// One started task finished: return its slot and admit
/// the next waiting key. Safe from any queue.
- (void)iconDownloadFinished {
    dispatch_async(_queue, ^{
        if (self->_inFlightCount > 0) {
            self->_inFlightCount--;
        }
        [self pumpWaitingIcons];
    });
}

- (UIImage *)cachedIconForURL:(NSURL *)url {
    if (!LCUpdaterIconURLAllowed(url)) { return nil; }
    return [_memory objectForKey:url.absoluteString];
}

- (void)loadIconURL:(NSURL *)url completion:(void (^)(UIImage *))completion {
    // Source-controlled URL: public http/https only. file://
    // read the device filesystem, http://192.168… probed the
    // LAN, and neither was checked before. http to a public
    // host stays allowed (http sources exist; display-only,
    // no credentials ride along).
    if (!LCUpdaterIconURLAllowed(url)) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil);
            });
        }
        return;
    }
    NSString *key = url.absoluteString;
    dispatch_async(_queue, ^{
        UIImage *cached = [self->_memory objectForKey:key];
        if (cached) {
            [self deliverImage:cached toBlocks:completion ? @[completion] : @[]];
            return;
        }
        if ([self iconNegativelyCachedForKey:key]) {
            [self deliverImage:nil
                      toBlocks:completion ? @[completion] : @[]];
            return;
        }
        // Coalesce before the disk check: the disk decode
        // below is asynchronous now, and repeat displays
        // of the same icon must join this load instead of
        // decoding / downloading it again.
        NSMutableArray *waiters = self->_pending[key];
        if (waiters) {
            if (completion) {
                [waiters addObject:[completion copy]];
            }
            return;
        }
        waiters = [NSMutableArray array];
        if (completion) {
            [waiters addObject:[completion copy]];
        }
        self->_pending[key] = waiters;
        NSString *diskPath = [self diskPathForKey:key];
        // Stat (and oversized-entry removal) on the serial
        // IO queue, not _queue; pending is already registered
        // so repeat displays coalesce while this runs, and
        // FIFO orders it after any queued write of this key.
        dispatch_async(self->_pruneQueue, ^{
            NSDictionary *attrs = [[NSFileManager defaultManager]
                attributesOfItemAtPath:diskPath error:nil];
            unsigned long long diskSize =
                [attrs[NSFileSize] unsignedLongLongValue];
            if (diskSize > kIconMaxBodyBytes) {
                // Oversized legacy entry: drop it instead of
                // re-stating it on every display.
                [[NSFileManager defaultManager]
                    removeItemAtPath:diskPath error:nil];
                diskSize = 0;
            }
            dispatch_async(self->_queue, ^{
                if (!self->_pending[key]) {
                    return;
                }
                [self continueIconLoadForKey:key
                                         url:url
                                    diskPath:diskPath
                                    diskSize:diskSize];
            });
        });
    });
}

/// Disk-check continuation. _queue only.
- (void)continueIconLoadForKey:(NSString *)key
                           url:(NSURL *)url
                      diskPath:(NSString *)diskPath
                      diskSize:(unsigned long long)diskSize {
        if (diskSize > 0) {
            // Read + decode under decode admission (cap +
            // LIFO), not on _queue (which admits downloads)
            // and not on the delegate queue. Bytes 0: the
            // waiting job retains only the path; the data is
            // read once a decode slot admits it.
            [self enqueueDecodeJobForKey:key
                                   bytes:0
                                    work:^{
                NSData *diskData =
                    [NSData dataWithContentsOfFile:diskPath];
                UIImage *diskImage =
                    [self decodedIconFromData:diskData];
                dispatch_async(self->_queue, ^{
                    if (diskImage) {
                        [self->_negativeCache
                            removeObjectForKey:key];
                        [self->_memory
                            setObject:diskImage forKey:key
                            cost:(NSUInteger)(
                                diskImage.size.width *
                                diskImage.scale *
                                diskImage.size.height *
                                diskImage.scale * 4)];
                        NSArray *blocks =
                            [self->_pending[key] copy];
                        [self->_pending
                            removeObjectForKey:key];
                        [self deliverImage:diskImage
                                  toBlocks:blocks ?: @[]];
                        return;
                    }
                    // Corrupt legacy entry: drop it instead
                    // of re-decoding it on every display,
                    // then fetch over the network. Removal
                    // on the IO queue, ordered before any
                    // rewrite of this key.
                    dispatch_async(self->_pruneQueue, ^{
                        [[NSFileManager defaultManager]
                            removeItemAtPath:diskPath error:nil];
                    });
                    [self queueOrStartIconDownloadForKey:key
                                                     url:url];
                });
            } drop:^{
                NSArray *blocks = [self->_pending[key] copy];
                [self->_pending removeObjectForKey:key];
                [self deliverImage:nil toBlocks:blocks ?: @[]];
            }];
            return;
        }
        [self queueOrStartIconDownloadForKey:key url:url];
}

#pragma mark - NSURLSessionDataDelegate (icon downloads)

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler {
    // A public icon URL must not redirect into the LAN /
    // filesystem: re-check every hop against the same
    // policy. Refusing passes nil, which surfaces the 3xx
    // as the final response and resolves to no icon.
    BOOL allowed = LCUpdaterIconURLAllowed(request.URL);
    if (!allowed) {
        _taskStatuses[@(task.taskIdentifier)] =
            @(response.statusCode);
    }
    completionHandler(allowed ? request : nil);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    NSInteger status = [response isKindOfClass:
        [NSHTTPURLResponse class]]
        ? ((NSHTTPURLResponse *)response).statusCode : 0;
    long long expected = response.expectedContentLength;
    if (status < 200 || status >= 300 ||
        expected > (long long)kIconMaxBodyBytes) {
        _taskStatuses[@(dataTask.taskIdentifier)] =
            @(status < 200 || status >= 300 ? status : -1);
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    NSMutableData *buffer =
        _taskBuffers[@(dataTask.taskIdentifier)];
    if (!buffer) {
        return;
    }
    if (buffer.length + data.length > kIconMaxBodyBytes) {
        // Chunked/lying-length body over the cap: cancel
        // instead of buffering it whole. didComplete then
        // resolves with the cancellation error (no icon).
        [dataTask cancel];
        return;
    }
    [buffer appendData:data];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
    NSNumber *taskID = @(task.taskIdentifier);
    NSData *data = _taskBuffers[taskID];
    NSString *key = _taskKeys[taskID];
    NSInteger httpStatus = _taskStatuses[taskID].integerValue;
    [_taskBuffers removeObjectForKey:taskID];
    [_taskKeys removeObjectForKey:taskID];
    [_taskStatuses removeObjectForKey:taskID];
    // Return the in-flight slot first (admitting the
    // next FIFO key); decode proceeds on its own queue
    // and must not hold a network slot.
    [self iconDownloadFinished];
    if (key) {
        [self resolveKey:key data:data error:error
              httpStatus:httpStatus];
    }
}

@end

void LCDismissAndInstall(UIViewController *from, NSURL *url,
                                NSString *bundleIdentifier,
                                NSString *targetVersion,
                                NSString *targetBuildVersion) {
    if (!url) {
        return;
    }
    if (!from) {
        // Host page is gone (backgrounded download, UI rebuilt):
        // dismissing from nil never runs its completion, so the
        // Install tap silently did nothing. Hand off directly.
        [[LCUpdaterUI sharedUI] noteInstallHandoffForBundleIdentifier:bundleIdentifier
                                                        targetVersion:targetVersion
                                                   targetBuildVersion:targetBuildVersion];
        [[LCUpdaterService sharedService] triggerInstallOfURL:url
                                              preferURLScheme:YES];
        return;
    }
    UIViewController *modal = from;
    while (modal.presentingViewController) {
        UIViewController *presenter = modal.presentingViewController;
        if (!presenter.presentingViewController) {
            break;
        }
        modal = presenter;
    }
    [[LCUpdaterUI sharedUI] noteInstallHandoffForBundleIdentifier:bundleIdentifier
                                                    targetVersion:targetVersion
                                               targetBuildVersion:targetBuildVersion];
    void (^trigger)(void) = ^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [[LCUpdaterService sharedService] triggerInstallOfURL:url preferURLScheme:YES];
        });
    };
    if (modal.presentingViewController) {
        // Inside the manager sheet (or a sheet above it):
        // dismiss first, then hand off.
        [modal dismissViewControllerAnimated:YES completion:trigger];
        return;
    }
    // No modal above us. A sheet we presented ourselves (confirm /
    // picker) still has to go first; dismissing that ancestor runs
    // its completion.
    for (UIViewController *ancestor = from; ancestor;
         ancestor = ancestor.parentViewController) {
        if (ancestor.presentedViewController) {
            [ancestor dismissViewControllerAnimated:YES completion:trigger];
            return;
        }
    }
    // Native tab (or a plain host page): nothing is presented, so
    // dismissViewControllerAnimated: on a non-presented controller
    // may never run its completion and the install would silently
    // not happen. Switch the host tab away from ours and trigger
    // directly instead.
    [[LCUpdaterUI sharedUI] switchHostTabAwayFromNativeTabForInstall];
    trigger();
}

/// Redesigned install-confirmation sheet shared by app installs,
/// tweak updates and plugin self-update: icon + name/source header,
/// old -> new version chips,
/// meta line, notes card, footnote, Cancel/Confirm buttons. Medium
/// detent with grabber. onCancel fires on Cancel tap and on swipe-down
/// dismissal (tweak pin release depends on it); onConfirm fires after
/// dismissal so callers can present progress / hand off.


/// Compact download card: ring progress only, small Pause/Cancel
/// side by side. Replaces the old alert whose two actions stacked
/// into giant full-width rows.
#pragma mark - Waiting card

/// Card-style replacement for waiting alerts: spinner, title,
/// message, one small Cancel button (dismisses the card only; the
/// work keeps running and its completion still reports).
@interface LCUpdaterWaitingViewController : UIViewController
@property (nonatomic, copy) NSString *cardTitle;
@property (nonatomic, copy) NSString *cardMessage;
@end

@implementation LCUpdaterWaitingViewController {
    UIStackView *_stack;
    NSString *_fittingCacheKey;
    CGFloat _fittingCacheTotal;
    BOOL _remeasuringFitting;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.modalInPresentation = YES;
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    spinner.color = LCUpdaterAccentColor();
    [spinner startAnimating];
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = LCUpdaterInkColor();
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = self.cardTitle;
    UILabel *message = [[UILabel alloc] init];
    message.translatesAutoresizingMaskIntoConstraints = NO;
    message.font = LCScaledFont(12, UIFontWeightRegular);
    message.textColor = LCUpdaterSecondaryTextColor();
    message.textAlignment = NSTextAlignmentCenter;
    message.numberOfLines = 3;
    message.adjustsFontForContentSizeCategory = YES;
    message.text = self.cardMessage;
    // Empty message must not hold stack spacing open.
    message.hidden = self.cardMessage.length == 0;
    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *config = [UIButtonConfiguration filledButtonConfiguration];
    config.baseBackgroundColor = LCUpdaterNeutralFillColor();
    config.baseForegroundColor = LCUpdaterInkColor();
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.background.cornerRadius = 14;
    config.titleLineBreakMode = NSLineBreakByClipping;
    config.title = LCLocalized(@"Cancel");
    cancel.configuration = config;
    cancel.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    cancel.titleLabel.numberOfLines = 1;
    cancel.titleLabel.lineBreakMode = NSLineBreakByClipping;
    cancel.titleLabel.adjustsFontSizeToFitWidth = YES;
    cancel.titleLabel.minimumScaleFactor = 0.7;
    cancel.titleLabel.textAlignment = NSTextAlignmentCenter;
    // Low hugging so the 750-priority row width below wins and
    // the single button fills the row instead of shrink-wrapping
    // into a small centered capsule.
    [cancel setContentHuggingPriority:UILayoutPriorityDefaultLow - 1
                              forAxis:UILayoutConstraintAxisHorizontal];
    [cancel addTarget:self action:@selector(cancelTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[spinner, title, message, cancel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentCenter;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    _stack = stack;
    [self.view addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    // Single-button row: min(340, safe-32) centered, same as
    // every other card dialog; never a shrink-wrapped capsule.
    NSLayoutConstraint *cancelPreferredWidth = [cancel.widthAnchor
        constraintEqualToAnchor:safe.widthAnchor constant:-32];
    cancelPreferredWidth.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:LCUpdaterCardBottomAnchor(self.view) constant:-12],
        [cancel.heightAnchor constraintGreaterThanOrEqualToConstant:LCScaledValue(48)],
        [cancel.widthAnchor constraintLessThanOrEqualToConstant:340],
        [cancel.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16],
        [cancel.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16],
        cancelPreferredWidth,
    ]];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (_remeasuringFitting) { return; } // M1 helper
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0 || !_stack) { return; }
    // Safe-area bottom in the key and the total (like the
    // card alert): the stack anchors to the safe area, whose
    // bottom inset only exists once presented; without it
    // the detent cached one home-indicator short and the
    // stack's bottom ceiling compressed the card.
    NSString *fittingKey = [LCUpdaterFittingCacheKey(
        @[_stack], width, self.traitCollection)
        stringByAppendingFormat:@"|safe%.1f",
            LCUpdaterCardBottomInset(self.view)];
    CGFloat total;
    CGFloat contentHeight = 0;
    if ([fittingKey isEqualToString:_fittingCacheKey]) {
        total = _fittingCacheTotal;
    } else {
        contentHeight = LCUpdaterStackNaturalHeight(
            self, _stack, width - 32,
            12 + 12 + LCUpdaterCardBottomInset(self.view),
            &_remeasuringFitting);
        total = 12 + contentHeight + 12 +
            LCUpdaterCardBottomInset(self.view);
        _fittingCacheKey = fittingKey;
        _fittingCacheTotal = total;
    }
    if (fabs(self.preferredContentSize.height - total) > 1) {
        LCUpdaterLogCardFit(@"Waiting", total, contentHeight,
                            self.view);
        [UIView performWithoutAnimation:^{
            self.preferredContentSize = CGSizeMake(width, total);
            if (@available(iOS 16.0, *)) {
                [self.sheetPresentationController invalidateDetents];
            }
        }];
    }
}
- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}
@end

UIViewController *LCUpdaterMakeWaitingCard(NSString *title, NSString *message) {
    LCUpdaterWaitingViewController *card =
        [[LCUpdaterWaitingViewController alloc] init];
    card.cardTitle = title;
    card.cardMessage = message;
    return card;
}


#pragma mark - Tweak enable-conflict precheck

static LCUpdaterTweakConflictDescriptor *
LCUpdaterConflictDescriptorForItem(LCUpdaterTweakItem *item) {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakManager sharedManager]
        sourceForRelativePath:item.relativePath];
    LCUpdaterTweakConflictDescriptor *descriptor =
        [LCUpdaterTweakConflictDescriptor
        descriptorWithRelativePath:item.relativePath
                       displayName:item.displayName
                         isEnabled:item.isEnabled
                          isFolder:item.isFolder
                     isTweakLoader:item.isTweakLoader
                    sourceIdentity:source
                        ? LCUpdaterTweakConflictSourceIdentity(
                              source.kind, source.repo, source.urlString)
                        : nil];
    descriptor.sourceAssetName = source.assetName;
    descriptor.sourceMemberName = [[LCUpdaterTweakManager sharedManager] debMemberNameForRelativePath:item.relativePath];
    descriptor.sourceIsDebPackage =
        [source.kind.lowercaseString isEqualToString:@"deb"] ||
        [source.assetName.lowercaseString hasSuffix:@".deb"];
    return descriptor;
}

/// All-tweaks descriptors, cached across toggles and
/// prewarmed off-main at container load (NativeTab
/// viewDidLoad calls with no candidates). The cold build
/// scans root + every folder and resolves each item's
/// source. Once cached, the enable tap serves the cache
/// as-is (it may lag one toggle) and a single-flight
/// background refresh validates root + folder mtimes
/// (enable/disable/import/delete/rename all move a
/// directory mtime) and rebuilds on any move or past
/// the 15s registry bound — the tap itself never stats
/// or scans. Only a cold main-thread caller with no
/// cache scans synchronously, rather than answering
/// "no conflicts" and skipping the warning.
static NSArray<LCUpdaterTweakConflictDescriptor *>
    *LCUpdaterConflictCachedAll;
static NSDictionary<NSString *, id> *LCUpdaterConflictCachedMtimes;
static NSString *LCUpdaterConflictCachedRoot;
static NSTimeInterval LCUpdaterConflictCachedAt;
/// Last successful mtime validation. Separate from
/// CachedAt (last rebuild): refreshing CachedAt on
/// validation restarted the 15s bound forever, so the
/// registry was never rebuilt while taps kept coming.
static NSTimeInterval LCUpdaterConflictValidatedAt;
static BOOL LCUpdaterConflictRefreshInFlight;

static NSDictionary<NSString *, id> *
LCUpdaterConflictMtimes(NSString *root, NSSet<NSString *> *folders) {
    NSMutableDictionary<NSString *, id> *mtimes =
        [NSMutableDictionary dictionary];
    if (!root.length) {
        return mtimes;
    }
    NSMutableArray<NSString *> *paths =
        [NSMutableArray arrayWithObject:root];
    for (NSString *folder in folders) {
        [paths addObject:
            [root stringByAppendingPathComponent:folder]];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in paths) {
        NSDate *mtime = [fm attributesOfItemAtPath:path
                                             error:nil]
            [NSFileModificationDate];
        mtimes[path] = mtime ?: [NSNull null];
    }
    return mtimes;
}

/// Full disk scan + publish. Runs on the caller's thread:
/// background prewarm/refresh, or a cold main-thread caller
/// with no cache to fall back on.
static NSArray<LCUpdaterTweakConflictDescriptor *> *
LCUpdaterConflictRebuildDescriptors(NSString *root) {
    NSMutableArray<LCUpdaterTweakConflictDescriptor *> *all =
        [NSMutableArray array];
    NSMutableSet<NSString *> *folders = [NSMutableSet set];
    for (LCUpdaterTweakItem *item in LCUpdaterAllTweakItemsOnDisk()) {
        [all addObject:LCUpdaterConflictDescriptorForItem(item)];
        NSRange slash = [item.relativePath
            rangeOfString:@"/" options:NSBackwardsSearch];
        if (slash.location != NSNotFound && slash.location > 0) {
            [folders addObject:[item.relativePath
                substringToIndex:slash.location]];
        }
    }
    // Empty folders hold no items above, but an item
    // landing in one must still invalidate: track every
    // root folder's mtime too (scan is manager-cached).
    // global/ never lists as a root folder on new LC
    // (its items are the Global list), so track it by
    // name or an external add into an empty global/
    // would not invalidate until the 15s bound.
    [folders addObject:@"global"];
    for (LCUpdaterTweakItem *item in
             [[LCUpdaterTweakManager sharedManager]
                 scanRootItems]) {
        if (item.isFolder && item.relativePath.length) {
            [folders addObject:item.relativePath];
        }
    }
    NSDictionary<NSString *, id> *mtimes =
        LCUpdaterConflictMtimes(root, folders);
    @synchronized ([LCUpdaterTweakManager class]) {
        LCUpdaterConflictCachedAll = all;
        LCUpdaterConflictCachedMtimes = mtimes;
        LCUpdaterConflictCachedRoot = root ?: @"";
        LCUpdaterConflictCachedAt =
            [NSDate timeIntervalSinceReferenceDate];
        LCUpdaterConflictValidatedAt =
            LCUpdaterConflictCachedAt;
    }
    return all;
}

/// Single-flight background refresh: validate mtimes off
/// the tap path and rebuild only when they moved or the
/// 15s registry bound expired.
static void LCUpdaterConflictScheduleRefresh(void) {
    @synchronized ([LCUpdaterTweakManager class]) {
        if (LCUpdaterConflictRefreshInFlight) {
            return;
        }
        LCUpdaterConflictRefreshInFlight = YES;
    }
    dispatch_async(dispatch_get_global_queue(
            QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            NSString *root = [[LCUpdaterTweakManager
                sharedManager] tweaksRootPath];
            NSDictionary<NSString *, id> *cachedMtimes;
            NSString *cachedRoot;
            NSTimeInterval cachedAt;
            @synchronized ([LCUpdaterTweakManager class]) {
                cachedMtimes = LCUpdaterConflictCachedMtimes;
                cachedRoot = LCUpdaterConflictCachedRoot;
                cachedAt = LCUpdaterConflictCachedAt;
            }
            BOOL stale = ![cachedRoot
                    isEqualToString:root ?: @""] ||
                [NSDate timeIntervalSinceReferenceDate] -
                    cachedAt >= 15.0;
            if (!stale && cachedMtimes) {
                NSMutableSet<NSString *> *folders =
                    [NSMutableSet set];
                for (NSString *path in cachedMtimes) {
                    if (![path isEqualToString:root] &&
                        path.length > root.length + 1) {
                        [folders addObject:[path
                            substringFromIndex:
                                root.length + 1]];
                    }
                }
                stale = ![LCUpdaterConflictMtimes(
                        root, folders)
                    isEqualToDictionary:cachedMtimes];
            }
            if (stale) {
                LCUpdaterConflictRebuildDescriptors(root);
            } else {
                // Validated: stamp validation only. CachedAt
                // (rebuild time) must keep aging so the 15s
                // bound actually expires and rebuilds.
                @synchronized ([LCUpdaterTweakManager class]) {
                    LCUpdaterConflictValidatedAt =
                        [NSDate timeIntervalSinceReferenceDate];
                }
            }
        } @finally {
            @synchronized ([LCUpdaterTweakManager class]) {
                LCUpdaterConflictRefreshInFlight = NO;
            }
        }
    });
}

static NSArray<LCUpdaterTweakConflictDescriptor *> *
LCUpdaterConflictAllDescriptors(void) {
    NSString *root =
        [[LCUpdaterTweakManager sharedManager] tweaksRootPath];
    NSArray<LCUpdaterTweakConflictDescriptor *> *cached;
    NSString *cachedRoot;
    NSTimeInterval cachedAt;
    NSTimeInterval validatedAt;
    @synchronized ([LCUpdaterTweakManager class]) {
        cached = LCUpdaterConflictCachedAll;
        cachedRoot = LCUpdaterConflictCachedRoot;
        cachedAt = LCUpdaterConflictCachedAt;
        validatedAt = LCUpdaterConflictValidatedAt;
    }
    if (cached && [cachedRoot isEqualToString:root ?: @""]) {
        // Tap path never scans disk: serve the cache (it may
        // lag one toggle until the refresh lands) and let
        // the background validate mtimes / rebuild. The old
        // form statted every folder on each tap and, past
        // the 15s bound or on any mtime move, rescanned the
        // whole tree synchronously on the enable tap.
        // Schedule when the 15s rebuild bound expired, or
        // validation is 5s old (mtime check throttle).
        NSTimeInterval now =
            [NSDate timeIntervalSinceReferenceDate];
        if (now - cachedAt >= 15.0 ||
            now - validatedAt >= 5.0) {
            LCUpdaterConflictScheduleRefresh();
        }
        return cached;
    }
    if ([NSThread isMainThread] && cached) {
        // Root moved (container change): stale-root data
        // must not answer; rebuild below.
    } else if (![NSThread isMainThread]) {
        return LCUpdaterConflictRebuildDescriptors(root);
    }
    // Cold main-thread caller (prewarm has not landed):
    // no cache to serve, and answering "no conflicts"
    // would silently skip the warning, so scan once.
    return LCUpdaterConflictRebuildDescriptors(root);
}

/// Conflicts for enabling `items` against every enabled tweak
/// in every scope (global + all folders), wherever the caller
/// page sits.
NSArray<LCUpdaterTweakConflict *> *
LCUpdaterConflictsForEnablingItems(NSArray<LCUpdaterTweakItem *> *items) {
    NSArray<LCUpdaterTweakConflictDescriptor *> *all =
        LCUpdaterConflictAllDescriptors();
    NSMutableArray<LCUpdaterTweakConflictDescriptor *> *candidates =
        [NSMutableArray array];
    for (LCUpdaterTweakItem *item in items) {
        [candidates addObject:LCUpdaterConflictDescriptorForItem(item)];
    }
    return LCUpdaterTweakConflictsForCandidates(candidates, all);
}

/// Enable Anyway / Cancel card listing the conflicts. Cancel
/// runs `onCancel` (switch revert / batch abort); nothing is
/// enabled unless the user confirms.
void LCUpdaterConfirmEnableDespiteConflicts(
    UIViewController *host,
    NSArray<LCUpdaterTweakConflict *> *conflicts,
    void (^proceed)(void), void (^onCancel)(void)) {
    BOOL anyBatchInternal = NO;
    for (LCUpdaterTweakConflict *c in conflicts) {
        if (!c.existingIsEnabled) { anyBatchInternal = YES; break; }
    }
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:
        anyBatchInternal ? LCLocalized(@"Enabling may conflict:")
        : LCLocalized(@"Enabling may conflict with already-enabled tweaks:")];
    for (LCUpdaterTweakConflict *conflict in conflicts) {
        if (lines.count > 8) {
            [lines addObject:@"…"];
            break;
        }
        BOOL dup = conflict.kind == LCUpdaterTweakConflictDuplicateName;
        [lines addObject:conflict.existingIsEnabled
            ? LCLocalizedFormat(dup ? @"%@: same name as enabled %@ (%@)"
                                    : @"%@: same update source as enabled %@ (%@)",
                  conflict.candidateName, conflict.existingName,
                  conflict.existingPath)
            : LCLocalizedFormat(dup ? @"%@: same name as %@ (%@), also being enabled"
                                    : @"%@: same update source as %@ (%@), also being enabled",
                  conflict.candidateName, conflict.existingName,
                  conflict.existingPath)];
    }
    UIAlertController *card = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Tweak Conflict")
                         message:[lines componentsJoinedByString:@"\n"]
                  preferredStyle:UIAlertControllerStyleAlert];
    [card addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:^(__unused UIAlertAction *action) {
        if (onCancel) { onCancel(); }
    }]];
    [card addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Enable Anyway")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        if (proceed) { proceed(); }
    }]];
    // onDrop (queue window exhausted) must roll back like
    // Cancel: callers hold in-flight state until a callback,
    // and their old 35s timers cleared it while this card
    // was still queued/presented (queue window is ~10min),
    // letting a second toggle race the first confirm.
    LCUpdaterPresentResultWithHandlers(host, card, nil, ^{
        if (onCancel) { onCancel(); }
    });
}


@implementation LCUpdaterDownloadProgressViewController {
    CAShapeLayer *_ringLayer;
    CAShapeLayer *_ringTrackLayer;
    /// Container for the progress arc and its leading-end dot
    /// (kept from the old indeterminate spin; nothing rotates
    /// it now — indeterminate is an empty ring).
    CALayer *_ringSpinLayer;
    /// Round dot centred on the arc end. The arc itself uses a
    /// butt cap (see viewDidLoad), so this dot is the only
    /// roundness and it can never shift the 12-o'clock start.
    CAShapeLayer *_ringEndDotLayer;
    CGFloat _ringFraction;
    /// Last ring bounds the layer paths were built for; layout
    /// passes with unchanged bounds must not rebuild them (see
    /// viewDidLayoutSubviews).
    CGRect _ringLayoutBounds;
    NSString *_fittingCacheKey;
    CGFloat _fittingCacheTotal;
    BOOL _remeasuringFitting;
    UILabel *_percentLabel;
    UILabel *_titleLabel;
    UILabel *_versionLabel;
    UILabel *_detailLabel;
    UIStackView *_stack;
    NSTimer *_timer;
    BOOL _userDismissed;
    BOOL _backgrounded;
    BOOL _finished;
    BOOL _indeterminate;
    /// NO until the first determinate value is on the ring: that
    /// first set must land exactly (arc from 12 o'clock to the
    /// value), never sweep in from the layer's default
    /// strokeEnd of 1 or from 0.
    BOOL _ringHasDeterminateValue;
    int64_t _manualReceived;
    double _manualSpeed; NSTimeInterval _manualSampleTime; int64_t _manualSampleBytes;
    int64_t _manualExpected;
    NSString *_manualStatus;
    NSTimeInterval _lastUIRefresh;
}
- (BOOL)userDismissed { return _userDismissed; }
- (BOOL)backgrounded { return _backgrounded; }
- (BOOL)finished { return _finished; }
- (void)markFinished {
    _finished = YES;
    [_timer invalidate];
    _timer = nil;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.modalInPresentation = YES;

    UIView *ring = [[UIView alloc] init];
    ring.translatesAutoresizingMaskIntoConstraints = NO;
    ring.isAccessibilityElement = YES;
    ring.accessibilityLabel = LCLocalized(@"Downloading…");
    _ringTrackLayer = [CAShapeLayer layer];
    _ringTrackLayer.fillColor = [UIColor clearColor].CGColor;
    _ringTrackLayer.strokeColor =
        [LCUpdaterAccentColor() colorWithAlphaComponent:0.15].CGColor;
    _ringTrackLayer.lineWidth = 4;
    // Butt cap on the progress arc: a round cap extends half
    // the line width before the path start, so the arc tail
    // poked counterclockwise past 12 o'clock and the ring
    // never read as starting at zero (still reported on
    // beta.6). The leading end gets its roundness from
    // _ringEndDotLayer. The track is a full circle, so its
    // round cap only fills the seam where the path ends meet
    // at the top — butt caps there can antialias into a
    // hairline notch at exactly 12 o'clock, and the cap disk
    // lies inside the track band, so it adds no bulge.
    _ringTrackLayer.lineCap = kCALineCapRound;
    [ring.layer addSublayer:_ringTrackLayer];
    _ringLayer = [CAShapeLayer layer];
    _ringLayer.fillColor = [UIColor clearColor].CGColor;
    _ringLayer.strokeColor = LCUpdaterAccentColor().CGColor;
    _ringLayer.lineWidth = 4;
    _ringLayer.lineCap = kCALineCapButt;
    // CAShapeLayer defaults strokeEnd to 1: setting 0 bare would
    // implicitly animate a full ring shrinking to nothing on
    // presentation. Land empty with actions disabled, and stay
    // hidden at 0 so 0% reads as empty (the end dot is
    // hidden at 0 for the same reason).
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _ringLayer.strokeEnd = 0;
    _ringLayer.hidden = YES;
    [CATransaction commit];
    _ringEndDotLayer = [CAShapeLayer layer];
    _ringEndDotLayer.fillColor = LCUpdaterAccentColor().CGColor;
    _ringEndDotLayer.strokeColor = [UIColor clearColor].CGColor;
    _ringEndDotLayer.hidden = YES;
    _ringSpinLayer = [CALayer layer];
    [_ringSpinLayer addSublayer:_ringLayer];
    [_ringSpinLayer addSublayer:_ringEndDotLayer];
    [ring.layer addSublayer:_ringSpinLayer];
    _percentLabel = [[UILabel alloc] init];
    _percentLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _percentLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    _percentLabel.textColor = LCUpdaterInkColor();
    _percentLabel.textAlignment = NSTextAlignmentCenter;
    _percentLabel.numberOfLines = 1;
    _percentLabel.lineBreakMode = NSLineBreakByClipping;
    [ring addSubview:_percentLabel];
    [NSLayoutConstraint activateConstraints:@[
        [_percentLabel.centerXAnchor constraintEqualToAnchor:ring.centerXAnchor],
        [_percentLabel.centerYAnchor constraintEqualToAnchor:ring.centerYAnchor],
        [_percentLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:ring.leadingAnchor constant:8],
        [_percentLabel.trailingAnchor constraintLessThanOrEqualToAnchor:ring.trailingAnchor constant:-8],
        [ring.widthAnchor constraintEqualToConstant:56],
        [ring.heightAnchor constraintEqualToConstant:56],
    ]];

    _titleLabel = [[UILabel alloc] init];
    _titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    _titleLabel.textColor = LCUpdaterInkColor();
    _titleLabel.numberOfLines = 1;
    _titleLabel.textAlignment = NSTextAlignmentNatural;
    _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _titleLabel.adjustsFontForContentSizeCategory = YES;
    _titleLabel.text = self.manualTitle.length ? self.manualTitle
        : (self.download.appName.length
            ? self.download.appName : LCLocalized(@"Download App"));
    _versionLabel = [[UILabel alloc] init];
    _versionLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _versionLabel.font = LCScaledMono(12, UIFontWeightRegular);
    _versionLabel.textColor = LCUpdaterSecondaryTextColor();
    _versionLabel.numberOfLines = 1;
    _versionLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    _versionLabel.adjustsFontForContentSizeCategory = YES;
    NSString *fullVersion = self.download.version.length
        ? self.download.version : self.manualVersion;
    if (LCUpdaterIsUndeclaredIPASourceKey(self.download.sourceKey)) {
        // The bare "direct" placeholder is an archive-slot
        // filler, not a version: hide it on the progress
        // card (a file-name-derived version may still show).
        fullVersion = LCUpdaterDirectLinkDisplayVersion(
            nil, fullVersion);
    }
    // Dev builds carry "-dev.<timestamp>.<sha>": show the base
    // version only, full string stays in accessibility.
    NSRange devRange = [fullVersion rangeOfString:@"-dev."];
    _versionLabel.text = devRange.location != NSNotFound
        ? [fullVersion substringToIndex:devRange.location]
        : fullVersion;
    _versionLabel.accessibilityLabel = fullVersion;
    _versionLabel.hidden = !_versionLabel.text.length;
    _detailLabel = [[UILabel alloc] init];
    _detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    _detailLabel.font = LCScaledFont(12, UIFontWeightRegular);
    _detailLabel.textColor = LCUpdaterSecondaryTextColor();
    _detailLabel.numberOfLines = 1;
    _detailLabel.textAlignment = NSTextAlignmentNatural;
    _detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    _detailLabel.adjustsFontForContentSizeCategory = YES;
    [_detailLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    [_detailLabel setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *textStack = [[UIStackView alloc]
        initWithArrangedSubviews:@[_titleLabel, _versionLabel,
                                   _detailLabel]];
    textStack.axis = UILayoutConstraintAxisVertical;
    textStack.spacing = 2;
    textStack.alignment = UIStackViewAlignmentFill;
    textStack.translatesAutoresizingMaskIntoConstraints = NO;
    // Compact row: 56pt ring left, name/version/status right.
    // The old centered column (88pt ring over centered text in
    // a sheet that sized far past its content) read as a huge
    // mostly-empty card (Hui 2026-12-25).
    UIStackView *header = [[UIStackView alloc]
        initWithArrangedSubviews:@[ring, textStack]];
    header.axis = UILayoutConstraintAxisHorizontal;
    header.spacing = 16;
    header.alignment = UIStackViewAlignmentCenter;
    header.translatesAutoresizingMaskIntoConstraints = NO;

    UIButton *pause = [UIButton buttonWithType:UIButtonTypeSystem];
    pause.hidden = !self.download;
    pause.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *pauseConfig = [UIButtonConfiguration filledButtonConfiguration];
    pauseConfig.baseBackgroundColor = LCUpdaterNeutralFillColor();
    pauseConfig.baseForegroundColor = LCUpdaterInkColor();
    pauseConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    pauseConfig.background.cornerRadius = 14;
    pauseConfig.title = LCLocalized(@"Pause");
    pauseConfig.image = [UIImage systemImageNamed:@"pause.fill"];
    pauseConfig.imagePadding = 6;
    pause.configuration = pauseConfig;
    pause.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    pause.accessibilityLabel = LCLocalized(@"Pause");
    [pause addTarget:self action:@selector(pauseTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *cancelConfig = [UIButtonConfiguration filledButtonConfiguration];
    cancelConfig.baseBackgroundColor = LCUpdaterNeutralFillColor();
    cancelConfig.baseForegroundColor = LCUpdaterInkColor();
    cancelConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    cancelConfig.background.cornerRadius = 14;
    cancelConfig.title = LCLocalized(self.cancelDismissesCardOnly ? @"Close" : @"Cancel");
    if (!self.cancelDismissesCardOnly) {
        cancelConfig.baseForegroundColor = LCUpdaterDangerColor();
    }
    cancel.configuration = cancelConfig;
    cancel.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    cancel.accessibilityLabel = LCLocalized(self.cancelDismissesCardOnly ? @"Close" : @"Cancel Download");
    [cancel addTarget:self action:@selector(cancelTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = [[UIStackView alloc]
        initWithArrangedSubviews:@[pause, cancel]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 8;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    // >=, not equal: a long title wraps and the row (and the
    // fitted sheet height) grows instead of truncating. The
    // sheet height is content-fitted, so no surplus height can
    // stretch the row.
    [buttons.heightAnchor constraintGreaterThanOrEqualToConstant:LCScaledValue(48)].active = YES;
    // App downloads only (not plugin self-update): send the
    // download to the background; progress stays in Downloads
    // and completion posts a notification. Primary filled
    // action above the gray Pause/Cancel row.
    UIButton *background = [UIButton buttonWithType:UIButtonTypeSystem];
    background.hidden = !self.download;
    background.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *backgroundConfig =
        [UIButtonConfiguration filledButtonConfiguration];
    backgroundConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    backgroundConfig.background.cornerRadius = 14;
    backgroundConfig.baseBackgroundColor = LCUpdaterAccentFillColor();
    backgroundConfig.baseForegroundColor = LCUpdaterAccentColor();
    backgroundConfig.title = LCLocalized(@"Background");
    backgroundConfig.image =
        [UIImage systemImageNamed:@"arrow.down"];
    backgroundConfig.imagePadding = 6;
    background.configuration = backgroundConfig;
    background.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    background.accessibilityLabel =
        LCLocalized(@"Download in Background");
    [background addTarget:self action:@selector(backgroundTapped)
        forControlEvents:UIControlEventTouchUpInside];
    // One compact button row like self-update (Hui 2026-12-25:
    // app download as concise as plugin download): Background
    // primary + Pause + Cancel in a single 44pt row, no extra
    // full-width blue row making the sheet taller.
    [buttons removeArrangedSubview:pause];
    [buttons removeArrangedSubview:cancel];
    [pause removeFromSuperview];
    [cancel removeFromSuperview];
    buttons.distribution = UIStackViewDistributionFillEqually;
    [buttons addArrangedSubview:background];
    [buttons addArrangedSubview:pause];
    [buttons addArrangedSubview:cancel];
    // Hugging must stay BELOW the row-width constraint
    // (Required-1 below): Required hugging on Cancel beat the
    // old 750 preferred width, so a lone Close shrink-wrapped
    // into a small capsule. Background flexes most; Pause/
    // Cancel keep intrinsic width via higher hugging plus
    // Required compression resistance, so they are never
    // squeezed out of the three-button row.
    [background setContentHuggingPriority:200
                                  forAxis:UILayoutConstraintAxisHorizontal];
    [pause setContentHuggingPriority:300
                             forAxis:UILayoutConstraintAxisHorizontal];
    [cancel setContentHuggingPriority:300
                              forAxis:UILayoutConstraintAxisHorizontal];
    [pause setContentCompressionResistancePriority:UILayoutPriorityRequired
                                           forAxis:UILayoutConstraintAxisHorizontal];
    [cancel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                            forAxis:UILayoutConstraintAxisHorizontal];
    [background setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];
    for (UIButton *button in @[background, pause, cancel]) {
        // Single line, shrink to fit: "Background" must not
        // hyphen-wrap in its third of the row (Hui 2026-12-25).
        button.titleLabel.numberOfLines = 1;
        button.titleLabel.lineBreakMode = NSLineBreakByClipping;
        button.titleLabel.textAlignment = NSTextAlignmentCenter;
        button.titleLabel.adjustsFontSizeToFitWidth = YES;
        button.titleLabel.minimumScaleFactor = 0.7;
        UIButtonConfiguration *cfg = button.configuration;
        cfg.contentInsets = NSDirectionalEdgeInsetsMake(0, 8, 0, 8);
        cfg.imagePadding = 4;
        cfg.titleLineBreakMode = NSLineBreakByClipping;
        button.configuration = cfg;
    }
    // No flexible spacer and no equal bottom pin: the sheet
    // height is the stack's fitted height (see layout pass),
    // so surplus height can never inflate the card or stretch
    // a row. Bottom is a ceiling only.
    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[header, buttons]];
    _stack = stack;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    // Center alignment only centers the button row: the header
    // is pinned to the full stack width below, so ring/text
    // layout is unchanged. Button row capped at 340 centered
    // (single Close, or Background+Pause+Cancel sharing the
    // capped row with Background flexing); the Required-1
    // preferred width fills the stack on narrow screens, where
    // the 16pt stack margins keep >= 16. Row height is
    // >= LCScaledValue(48) set above.
    stack.alignment = UIStackViewAlignmentCenter;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *buttonsPreferredWidth = [buttons.widthAnchor
        constraintEqualToAnchor:stack.widthAnchor];
    buttonsPreferredWidth.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:safe.topAnchor constant:12],
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintLessThanOrEqualToAnchor:LCUpdaterCardBottomAnchor(self.view) constant:-12],
        [header.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [buttons.widthAnchor constraintLessThanOrEqualToConstant:340],
        [buttons.widthAnchor constraintLessThanOrEqualToAnchor:stack.widthAnchor],
        buttonsPreferredWidth,
    ]];
    [self refreshProgress];
    [self startRefreshTimer];
}
/// Refresh timer lifecycle follows visibility: started on
/// load/appear, stopped on disappear. External dismissal
/// (presenter/host sheet dismissed taking the card with
/// it) sets neither userDismissed nor finished, so the
/// timer used to keep refreshing an offscreen card at
/// 4/s until the download completed.
- (void)startRefreshTimer {
    if (_timer || _userDismissed || _finished || _backgrounded) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES
        block:^(__unused NSTimer *timer) {
            LCUpdaterDownloadProgressViewController *controller = weakSelf;
            if (!controller || controller.userDismissed ||
                controller.finished || !controller.view.window) {
                [timer invalidate];
                if (controller && controller->_timer == timer) {
                    controller->_timer = nil;
                }
                return;
            }
            [controller refreshProgress];
        }];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    [self refreshProgress];
    [self startRefreshTimer];
}
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    // Dismissed externally, covered, or host gone: stop
    // refreshing until (unless) the card appears again.
    [_timer invalidate];
    _timer = nil;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *ring = _percentLabel.superview;
    if (!ring) {
        return;
    }
    CGFloat radius = (MIN(CGRectGetWidth(ring.bounds),
                          CGRectGetHeight(ring.bounds)) -
                      _ringLayer.lineWidth) / 2.0;
    if (radius <= 0) {
        return;
    }
    CGPoint center = CGPointMake(CGRectGetMidX(ring.bounds),
                                 CGRectGetMidY(ring.bounds));
    UIBezierPath *path = [UIBezierPath
        bezierPathWithArcCenter:center
                         radius:radius
                     startAngle:LCUpdaterRingStartAngle
                       endAngle:LCUpdaterRingEndAngle(1)
                      clockwise:YES];
    // Path/frame changes are implicitly animated by default;
    // a layout pass must never morph the arc away from its
    // 12-o'clock start. The path starts at the policy start
    // angle (top) and sweeps clockwise a full turn; the butt
    // cap keeps the visible tail exactly at the top. Only
    // rebuild when the ring bounds actually changed: layout
    // passes also run on every detail-label update, and
    // re-setting the dot path with actions disabled would
    // snap the dot to its end point mid-animation while the
    // arc is still sweeping to meet it.
    // Not during the M1 tall-frame remeasure: the ring
    // bounds there are the stretched geometry, and
    // rebuilding layers/paths for it only snapped the
    // end dot mid-animation (batch5 MINOR-4). The
    // restore layout rebuilds if the final bounds differ
    // from the stored ones.
    if (!_remeasuringFitting &&
        !CGRectEqualToRect(ring.bounds, _ringLayoutBounds)) {
        _ringLayoutBounds = ring.bounds;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _ringTrackLayer.frame = ring.bounds;
        _ringTrackLayer.path = path.CGPath;
        _ringSpinLayer.frame = ring.bounds;
        _ringLayer.frame = _ringSpinLayer.bounds;
        _ringLayer.path = path.CGPath;
        _ringEndDotLayer.frame = _ringSpinLayer.bounds;
        [self updateRingEndDotWithCenter:center radius:radius];
        [CATransaction commit];
    }
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width > 0 && _stack && !_remeasuringFitting) {
        // Measure the content stack directly: fitting the whole
        // view let the sheet detent grow far past the content
        // (huge empty card, Hui 2026-12-25). 20 top + stack +
        // 16 bottom; hard cap keeps it a compact card even at
        // large Dynamic Type. Fitting width stays width-32
        // (16pt stack margins); the 340 button-row cap lives
        // inside the stack and does not change its height
        // (row height >= LCScaledValue(48), wrapping titles grow it).
        // Height-only key: title/version/detail/percent are
        // single-line, so their text (bytes/speed ticking at
        // 4/s) cannot change the fitted height; including it
        // (the generic key) missed every timer tick and
        // re-ran full text layout. Width, Dynamic Type,
        // hidden flags and font sizes are what move height.
        // Safe-area bottom joins key/total/cap (like the
        // card alert): the stack anchors to the safe area,
        // whose bottom inset only exists once presented.
        NSString *fittingKey = [NSString stringWithFormat:
            @"%.1f|%@|%d%d%d|%.1f/%.1f/%.1f|safe%.1f",
            width,
            self.traitCollection
                .preferredContentSizeCategory ?: @"",
            _titleLabel.hidden ? 1 : 0,
            _versionLabel.hidden ? 1 : 0,
            _detailLabel.hidden ? 1 : 0,
            _titleLabel.font.pointSize,
            _versionLabel.font.pointSize,
            _detailLabel.font.pointSize,
            LCUpdaterCardBottomInset(self.view)];
        CGFloat total;
        CGFloat contentHeight = 0;
        if ([fittingKey isEqualToString:_fittingCacheKey]) {
            total = _fittingCacheTotal;
        } else {
            contentHeight = LCUpdaterStackNaturalHeight(
                self, _stack, width - 32,
                12 + 12 + LCUpdaterCardBottomInset(self.view),
                &_remeasuringFitting);
            total = MIN(12 + contentHeight + 12 +
                            LCUpdaterCardBottomInset(self.view),
                        LCScaledValue(kLCDownloadCardMaxHeight) +
                            LCUpdaterCardBottomInset(self.view));
            _fittingCacheKey = fittingKey;
            _fittingCacheTotal = total;
        }
        if (fabs(self.preferredContentSize.height - total) > 1) {
            LCUpdaterLogCardFit(@"Download", total,
                                contentHeight, self.view);
            [UIView performWithoutAnimation:^{
                self.preferredContentSize = CGSizeMake(width, total);
                if (@available(iOS 16.0, *)) {
                    [self.sheetPresentationController invalidateDetents];
                }
            }];
        }
    }
}
/// Place the leading-end dot for _ringFraction. Caller wraps
/// in a CATransaction (disabled actions for layout/first value,
/// timed for progress updates so dot and arc move together).
- (void)updateRingEndDotWithCenter:(CGPoint)center radius:(CGFloat)radius {
    if (_ringFraction <= 0 || radius <= 0) {
        _ringEndDotLayer.hidden = YES;
        _ringEndDotLayer.path = nil;
        return;
    }
    CGPoint end = LCUpdaterRingEndPoint(center, radius, _ringFraction);
    CGFloat dotRadius = _ringLayer.lineWidth / 2.0;
    // Butt cap + leading-end dot (RingPolicy): the dot
    // gives the round leading end without the tail
    // poking past 12 o'clock (route-D m2).
    _ringEndDotLayer.hidden = NO;
    _ringEndDotLayer.path = [UIBezierPath
        bezierPathWithArcCenter:end
                         radius:dotRadius
                     startAngle:0
                       endAngle:2 * M_PI
                      clockwise:YES].CGPath;
}
- (void)updateManualReceived:(int64_t)received
                    expected:(int64_t)expected
                      status:(NSString *)status {
    if (![NSThread isMainThread]) {
        // Download delegates can fire off-main; the ivars and
        // refreshProgress (UIKit) are main-thread state, also
        // touched by the refresh timer.
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf updateManualReceived:received
                                  expected:expected
                                    status:status];
        });
        return;
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (_manualSampleTime > 0 && now - _manualSampleTime >= 0.25 && received >= _manualSampleBytes) {
        _manualSpeed = LCUpdaterSmoothedSpeed(_manualSpeed, (double)(received - _manualSampleBytes) / (now - _manualSampleTime));
        _manualSampleTime = now; _manualSampleBytes = received;
    } else if (_manualSampleTime == 0) { _manualSampleTime = now; _manualSampleBytes = received; }
    _manualReceived = received;
    _manualExpected = expected;
    _manualStatus = [status copy];
    // Download delegates can fire many times per second; the
    // 0.25s timer already refreshes at 4/s. Direct refreshes
    // here made label text churn mid-animation (ghosting).
    BOOL complete = expected > 0 && received >= expected;
    if (self.isViewLoaded && (complete || now - _lastUIRefresh >= 0.25)) {
        [self refreshProgress];
    }
}
- (void)refreshProgress {
    if (_finished) {
        return;
    }
    _lastUIRefresh = [NSDate timeIntervalSinceReferenceDate];
    LCUpdaterAppDownload *download = self.download;
    double progress;
    NSString *received;
    NSString *expected;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (download) {
        progress = download.progress;
        received = LCFormatSize(@(download.receivedBytes));
        expected = LCFormatSize(@(download.expectedBytes));
    } else {
        progress = _manualExpected > 0
            ? MIN(1.0, (double)_manualReceived / (double)_manualExpected) : -1;
        received = LCFormatSize(@(_manualReceived));
        expected = LCFormatSize(@(_manualExpected));
        if (_manualStatus.length &&
            ![_manualStatus isEqualToString:LCLocalized(@"Downloading…")]) {
            [parts addObject:_manualStatus];
        }
    }
    int64_t receivedBytes = download ? download.receivedBytes
                                     : _manualReceived;
    if (progress >= 0 && received.length && expected.length) {
        [parts addObject:[NSString stringWithFormat:@"%@ / %@", received, expected]];
    } else if (received.length && receivedBytes > 0) {
        // Indeterminate with nothing received yet (tweak
        // downloads have no byte counts): "0 bytes" is noise
        // next to the status text.
        [parts addObject:received];
    }
    NSString *speedText = download
        ? LCUpdaterSpeedETAText(download.speedBytesPerSecond, download.etaSeconds)
        : LCUpdaterSpeedETAText(_manualSpeed, LCUpdaterDownloadETASeconds(_manualReceived, _manualExpected, _manualSpeed));
    if (speedText.length) { [parts addObject:speedText]; }
    NSString *detailText = parts.count
        ? [parts componentsJoinedByString:@" · "]
        : LCLocalized(@"Downloading…");
    if (![_detailLabel.text isEqualToString:detailText]) {
        [UIView performWithoutAnimation:^{
            self->_detailLabel.text = detailText;
            [self->_detailLabel layoutIfNeeded];
        }];
    }
    if (progress >= 0) {
        if (_indeterminate) {
            _indeterminate = NO;
            [_ringSpinLayer removeAnimationForKey:@"spin"];
        }
        CGFloat value = (CGFloat)MIN(MAX(progress, 0), 1);
        BOOL firstValue = !_ringHasDeterminateValue;
        _ringHasDeterminateValue = YES;
        // Timer refreshes at 4/s even when progress has not
        // moved (paused / stalled / slow): re-setting
        // strokeEnd + rebuilding the end-dot path under a
        // fresh transaction each tick restarted the arc
        // animation and dirtied the layer for nothing.
        // Sub-0.05% moves are sub-pixel on this ring.
        BOOL ringUnchanged = !firstValue && !_indeterminate &&
            fabs(value - _ringFraction) < 0.0005;
        if (!ringUnchanged) {
        [CATransaction begin];
        if (firstValue || value <= 0 || _ringFraction <= 0) {
            // First value lands exactly (no sweep from full/0);
            // 0% is an empty ring immediately, end dot
            // included in the hiding. Leaving 0 also snaps:
            // the dot was hidden with no path, so it cannot
            // animate in step with the arc and would sit
            // detached at the end point while the arc grows
            // to meet it.
            [CATransaction setDisableActions:YES];
        } else {
            [CATransaction setAnimationDuration:0.2];
            [CATransaction setAnimationTimingFunction:
                [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
        }
        _ringLayer.hidden = value <= 0;
        _ringLayer.strokeEnd = value;
        _ringFraction = value;
        UIView *ring = _percentLabel.superview;
        CGFloat radius = (MIN(CGRectGetWidth(ring.bounds),
                              CGRectGetHeight(ring.bounds)) -
                          _ringLayer.lineWidth) / 2.0;
        [self updateRingEndDotWithCenter:
            CGPointMake(CGRectGetMidX(ring.bounds),
                        CGRectGetMidY(ring.bounds))
                                  radius:radius];
        [CATransaction commit];
        }
        NSString *percentText = [NSString stringWithFormat:@"%ld%%",
            (long)lround(progress * 100)];
        if (![_percentLabel.text isEqualToString:percentText]) {
            [UIView performWithoutAnimation:^{
                self->_percentLabel.text = percentText;
            }];
        }
        if (![_percentLabel.superview.accessibilityValue
                isEqualToString:percentText]) {
            _percentLabel.superview.accessibilityValue = percentText;
        }
    } else {
        if (![_percentLabel.text isEqualToString:@"\u2193"]) {
            [UIView performWithoutAnimation:^{
                self->_percentLabel.text = @"\u2193";
            }];
        }
        if (![_percentLabel.superview.accessibilityValue
                isEqualToString:received]) {
            _percentLabel.superview.accessibilityValue = received;
        }
        if (!_indeterminate) {
            _indeterminate = YES;
            // The next determinate value is a fresh start again:
            // it must land from 0, not sweep.
            _ringHasDeterminateValue = NO;
            // Indeterminate is an empty ring: faint track plus
            // the down arrow only, no blue arc segment. A fixed
            // quarter arc read as 25% progress at 0-1% when the
            // first determinate value landed (Hui 2026-12-25).
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            _ringLayer.hidden = YES;
            _ringLayer.strokeEnd = 0;
            _ringFraction = 0;
            UIView *ring = _percentLabel.superview;
            CGFloat radius = (MIN(CGRectGetWidth(ring.bounds),
                                  CGRectGetHeight(ring.bounds)) -
                              _ringLayer.lineWidth) / 2.0;
            [self updateRingEndDotWithCenter:
                CGPointMake(CGRectGetMidX(ring.bounds),
                            CGRectGetMidY(ring.bounds))
                                      radius:radius];
            [CATransaction commit];
            [_ringSpinLayer removeAnimationForKey:@"spin"];
        }
    }
}
- (void)dismissAsUserWithBlock:(void (^)(void))block {
    if (_userDismissed) {
        return;
    }
    _userDismissed = YES;
    _finished = YES;
    [_timer invalidate];
    _timer = nil;
    // Run Pause/Cancel synchronously, before the dismissal
    // animation (same as Background below): as a dismiss
    // completion the download kept running through the
    // animation — it could finish and hand off after the
    // user tapped Pause — and a card whose presenter was
    // already gone might never call the completion at all,
    // losing the pause/cancel and the flow-guard release.
    if (block) { block(); }
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)backgroundTapped {
    if (_backgrounded || _userDismissed) { return; }
    _backgrounded = YES;
    [_timer invalidate];
    _timer = nil;
    // Run onBackground synchronously, before the dismissal
    // animation: it flips the flow state to backgrounded, and a
    // completion/fallback landing during the animation must
    // already see it (no re-presented progress card, no lost
    // notification). As a dismiss completion it raced both.
    void (^block)(void) = self.onBackground;
    if (block) { block(); }
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)pauseTapped {
    void (^block)(void) = self.onPause;
    [self dismissAsUserWithBlock:block];
}
- (void)cancelTapped {
    void (^block)(void) = self.onCancel;
    [self dismissAsUserWithBlock:block];
}
- (void)dealloc {
    [_timer invalidate];
}
@end

/// Ring download card in manual/indeterminate mode for tweak
/// download/update/import work, which has no byte counts: an
/// empty ring (faint track + down arrow, no arc segment; same
/// ring as app downloads and plugin self-update; Hui
/// 2026-12-20: the tweak
/// path still showed the spinner waiting card). No pause /
/// background buttons; Cancel dismisses the card only and the
/// work's completion still reports, exactly like the waiting
/// card it replaces. Presentation, guard and dismissal stay
/// with LCUpdaterPresentWaitingAlert / LCUpdaterDismissWaitingAlert.
UIViewController *LCUpdaterMakeTweakDownloadCard(
    NSString *title, NSString *version, NSString *status) {
    LCUpdaterDownloadProgressViewController *card =
        [[LCUpdaterDownloadProgressViewController alloc] init];
    card.manualTitle = title;
    card.manualVersion = version;
    card.cancelDismissesCardOnly = YES;
    [card updateManualReceived:0 expected:0 status:status];
    return card;
}

/// One-line progress text for the download alert ("正在下载… 42% ·
// 120 MB / 300 MB"). Unknown totals show no percent.
NSString *LCUpdaterDownloadProgressText(LCUpdaterAppDownload *download) {
    if (download.progress >= 0) {
        NSString *received = LCFormatSize(@(download.receivedBytes));
        NSString *expected = LCFormatSize(@(download.expectedBytes));
        NSString *fraction = (received.length && expected.length)
            ? [NSString stringWithFormat:@" · %@ / %@", received, expected] : @"";
        NSString *speed = LCUpdaterSpeedETAText(download.speedBytesPerSecond, download.etaSeconds);
        return LCLocalizedFormat(@"Downloading… %ld%%%@%@", (long)lround(download.progress * 100), fraction,
            speed.length ? [@" · " stringByAppendingString:speed] : @"");
    }
    NSString *received = LCFormatSize(@(download.receivedBytes));
    return received.length
        ? LCLocalizedFormat(@"Downloading… %@", received)
        : LCLocalized(@"Downloading…");
}

/// The progress card shown while an install's IPA downloads. It
/// stays up until the download finishes, fails, or the user
/// pauses/cancels. Pause leaves the download paused on the
/// Downloads page, where it can be resumed — the install then
/// happens from the archive there. Returns the card so the
/// download completion can dismiss it first.
static BOOL LCUpdaterDownloadProgressAlertUserDismissed(UIViewController *card) {
    return [card isKindOfClass:[LCUpdaterDownloadProgressViewController class]] &&
        [(LCUpdaterDownloadProgressViewController *)card userDismissed];
}
static void LCUpdaterPresentDownloadProgressAttemptImpl(
        UIViewController *host,
        LCUpdaterDownloadProgressViewController *card,
        NSUInteger attempt, BOOL hostWasProvided) {
    if (hostWasProvided && !host) {
        // Host page gone while retrying: drop the card
        // instead of presenting on whatever replaced it.
        // The download itself continues and its completion
        // still reports; the Downloads page shows progress.
        LCLogInfo(@"Download progress card not presented (host gone): %@",
                     card.manualTitle ?: card.download.appName);
        return;
    }
    if (![NSThread isMainThread]) {
        __weak UIViewController *weakHost = host;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterPresentDownloadProgressAttemptImpl(
                weakHost, card, attempt, hostWasProvided);
        });
        return;
    }
    if (card.userDismissed || card.finished ||
        card.presentingViewController || card.isBeingPresented) {
        return;
    }
    UIViewController *presenter = LCUpdaterPresentableHost(host);
    // Unified busy: never present onto a transient card
    // (waiting/download/confirm/card alert/unlock/
    // onboarding — the download card would die with it),
    // into a running transition, or while backgrounded.
    // Cards never stack.
    BOOL busy = LCUpdaterPresentationBusy(host, presenter) ||
        card.isBeingDismissed;
    if (busy) {
        // Host busy/covered right now (e.g. confirm sheet still
        // dismissing, or another card already up): retry for a
        // few seconds, checking the finished flag each time.
        // If it never presents, the download still completes
        // into the confirm step — the Downloads page shows
        // progress meanwhile. Weak host: a strong capture
        // kept a dead page alive for the whole retry window.
        if (attempt < 30) {
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentDownloadProgressAttemptImpl(
                    weakHost, card, attempt + 1, hostWasProvided);
            });
        } else {
            LCLogInfo(@"Download progress card not presented (host busy): %@",
                         card.manualTitle ?: card.download.appName);
        }
        return;
    }
    card.modalPresentationStyle = UIModalPresentationPageSheet;
    CGFloat width = CGRectGetWidth(presenter.view.bounds);
    if (width > 0) {
        card.view.frame = CGRectMake(0, 0, width, 2000); // tall: no compressed first measure (M1)
        [card.view layoutIfNeeded];
    }
    if (card.sheetPresentationController) {
        __weak LCUpdaterDownloadProgressViewController *weakCard = card;
        if (@available(iOS 16.0, *)) {
            UISheetPresentationControllerDetent *detent =
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"LCUpdaterDownloadFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        CGFloat height = weakCard.preferredContentSize.height;
                        LCUpdaterLogDetentResolve(@"Download", height,
                            context.maximumDetentValue);
                        CGFloat safeBottom = weakCard.isViewLoaded
                            ? LCUpdaterCardBottomInset(weakCard.view)
                            : 0;
                        return MIN(LCUpdaterSanitizedCardHeight(
                                       height, LCScaledValue(240)),
                                   MIN(LCScaledValue(kLCDownloadCardMaxHeight) + safeBottom,
                                       context.maximumDetentValue));
                    }];
            card.sheetPresentationController.detents = @[detent];
            card.sheetPresentationController
                .selectedDetentIdentifier = @"LCUpdaterDownloadFit";
        } else {
            card.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        card.sheetPresentationController.prefersGrabberVisible = NO;
        card.sheetPresentationController.preferredCornerRadius = 26;
        LCUpdaterApplySolidSheetBackground(card);
    }
    __weak UIViewController *weakHost = host;
    __weak UIViewController *weakPresenter = presenter;
    LCUpdaterDismissKeyboardForPresentation(presenter);
    [presenter presentViewController:card animated:YES completion:^{
        if (card.presentingViewController ||
            weakPresenter.presentedViewController == card ||
            card.userDismissed || card.finished ||
            card.isBeingDismissed) {
            return;
        }
        // Presentation silently refused: retry within the
        // same budget instead of leaving the download with
        // no card (and no Pause/Cancel) for its whole run.
        if (attempt < 30) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.2 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                    LCUpdaterPresentDownloadProgressAttemptImpl(
                        weakHost, card, attempt + 1,
                        hostWasProvided);
                });
        } else {
            LCLogWarn(
                @"Download progress card not presented (refused): %@",
                card.manualTitle ?: card.download.appName);
        }
    }];
}
void LCUpdaterPresentDownloadProgressAttempt(UIViewController *host,
                                                    LCUpdaterDownloadProgressViewController *card,
                                                    NSUInteger attempt) {
    LCUpdaterPresentDownloadProgressAttemptImpl(host, card, attempt,
                                               host != nil);
}
static LCUpdaterDownloadProgressViewController *
LCUpdaterPresentDownloadProgressAlert(UIViewController *host,
                                      LCUpdaterAppDownload *download) {
    LCUpdaterDownloadProgressViewController *card =
        [[LCUpdaterDownloadProgressViewController alloc] init];
    card.download = download;
    card.onPause = ^{
        // Verifying downloads ignore pause/cancel (the
        // archive lands anyway): report the outcome, not
        // the tap. IgnoredState (already terminal) is
        // silent — the completion reports itself.
        [[LCUpdaterAppDownloadManager sharedManager]
            pauseDownload:download
               completion:^(LCUpdaterDownloadControlOutcome outcome) {
            if (outcome == LCUpdaterDownloadControlApplied) {
                LCUpdaterShowToastGlobal(
                    LCLocalized(@"Download paused"),
                    LCUpdaterToastStyleInfo);
            } else if (outcome ==
                       LCUpdaterDownloadControlIgnoredVerifying) {
                LCUpdaterShowToastGlobal(
                    LCLocalized(@"Verifying download…"),
                    LCUpdaterToastStyleInfo);
            }
        }];
    };
    card.onCancel = ^{
        [[LCUpdaterAppDownloadManager sharedManager]
            cancelDownload:download
                completion:^(LCUpdaterDownloadControlOutcome outcome) {
            if (outcome == LCUpdaterDownloadControlApplied) {
                LCUpdaterShowToastGlobal(
                    LCLocalized(@"Download cancelled"),
                    LCUpdaterToastStyleInfo);
            } else if (outcome ==
                       LCUpdaterDownloadControlIgnoredVerifying) {
                LCUpdaterShowToastGlobal(
                    LCLocalized(@"Verifying download…"),
                    LCUpdaterToastStyleInfo);
            }
        }];
    };
    if (download.state == LCUpdaterAppDownloadStateFinished ||
        download.state == LCUpdaterAppDownloadStateFailed ||
        download.state == LCUpdaterAppDownloadStateCancelled) {
        // Already terminal (cached/fast failure, completion
        // queued on main): never present the card at all,
        // not even for the one runloop before the completion
        // dismisses it. The attempt below no-ops on finished.
        [card markFinished];
    }
    LCUpdaterPresentDownloadProgressAttempt(host, card, 0);
    return card;
}

/// Confirm, then download (unless archived), then install from the local
/// file. `version` carries the download URL, size, date and notes for
/// the confirm dialog; `bundleIdentifier` keys the archive index.
/// `toVersion` is display text only — archive names and lookups use the
/// clean version (N4), never displayVersion.
void LCUpdaterDownloadThenInstall(UIViewController *host,
                                         NSString *appName,
                                         NSString *fromVersion,
                                         NSString *toVersion,
                                         LCSourceVersion *version,
                                         NSString *bundleIdentifier,
                                         NSString *confirmTitle) {
    LCUpdaterSourceDisplayIdentity *sourceIdentity =
        LCUpdaterDisplayIdentityForVersionWithCurrentSources(version);
    LCUpdaterDownloadThenInstallWithSourceIdentity(host, appName, fromVersion, toVersion,
                                                   version, bundleIdentifier, confirmTitle,
                                                   sourceIdentity, nil, nil);
}

void LCUpdaterDownloadThenInstallWithSourceIdentity(
    UIViewController *host,
    NSString *appName,
    NSString *fromVersion,
    NSString *toVersion,
    LCSourceVersion *version,
    NSString *bundleIdentifier,
    NSString *confirmTitle,
    LCUpdaterSourceDisplayIdentity *sourceIdentity,
    NSURL *iconURL, UIImage *iconImage) {
    LCUpdaterDownloadThenInstallWithOptions(host, appName, fromVersion, toVersion,
                                            version, bundleIdentifier, confirmTitle,
                                            sourceIdentity, iconURL, iconImage, YES);
}

/// In-flight download-then-install flows, key -> flow token
/// (main thread only). A duplicate tap for the same request must
/// not start a second lookup/download/card over the first; the
/// token keeps a late completion of an abandoned (paused) flow
/// from releasing a newer flow's guard.
static NSMutableDictionary<NSString *, NSString *> *
LCUpdaterDownloadInstallInFlight(void) {
    static NSMutableDictionary<NSString *, NSString *> *inFlight;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inFlight = [NSMutableDictionary dictionary];
    });
    return inFlight;
}

/// Stable source identity of one version listing, in the same key
/// space as LCUpdaterTargetSourceKeyForSourceApp / source statuses
/// (canonical JSON source URL, or the GitHub repo key), so a tried
/// source can be excluded from fallback candidates.
static NSString *LCUpdaterFallbackSourceKeyForVersion(LCSourceVersion *version) {
    NSString *key = LCUpdaterNormalizedSourceKey(version.sourceKey);
    if (!key.length) {
        key = LCUpdaterCanonicalArchiveURLString(version.sourceURL);
    }
    // Candidates key by LCUpdaterTargetSourceKeyForSourceApp,
    // which alias-normalizes (http/https/www/proxy/raw-mirror
    // spellings are one source). The tried key must live in
    // that same space or fallback repeats the failed source.
    return LCUpdaterReleaseAliasNormalizedSourceKey(key) ?: @"";
}

/// Canonical download identity of one version listing: the URL the
/// download would actually fetch (policy-resolved), canonicalized
/// so mirror listings of the same file dedupe.
static NSString *LCUpdaterFallbackDownloadKeyForVersion(
    LCSourceVersion *version, LCUpdaterDownloadURLPolicyResult *policy) {
    NSURL *url = policy.resolvedURL ?: version.downloadURL;
    return LCUpdaterCanonicalArchiveURLString(url)
        ?: url.absoluteString ?: @"";
}

/// Asset identity for release-alias recording: the canonical
/// download URL only (credential/query text hashed by the
/// canonical form). Nil when the URL cannot be canonicalized —
/// alias recording then fails closed instead of persisting a
/// raw, possibly signed, URL.
static NSString *LCUpdaterAliasAssetKeyForVersion(
    LCSourceVersion *version, LCUpdaterDownloadURLPolicyResult *policy) {
    NSURL *url = policy.resolvedURL ?: version.downloadURL;
    return LCUpdaterCanonicalArchiveURLString(url);
}

/// Library apps by normalized bundle key, cached per
/// snapshot (weak key: the index dies with it; capped at
/// 4 snapshots). Shared by download fallback and the
/// self-plugin check: both used to linearly scan all
/// ~8000 library apps on the calling (main) thread.
/// First build for a snapshot still scans on the caller;
/// the match-index background build prewarms it (see
/// LCUpdaterMatchIndexScheduleBuild), so the common
/// detail/fallback path only reads the bucket.
static NSDictionary<NSString *, NSArray<LCSourceApp *> *> *
LCUpdaterLibraryAppsByBundleKey(LCUpdaterSnapshot *snapshot) {
    if (!snapshot) {
        return @{};
    }
    static NSMapTable<LCUpdaterSnapshot *,
        NSDictionary<NSString *, NSArray<LCSourceApp *> *> *>
        *libraryIndexBySnapshot;
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *index;
    @synchronized ([LCUpdaterSnapshot class]) {
        if (!libraryIndexBySnapshot) {
            libraryIndexBySnapshot = [NSMapTable
                mapTableWithKeyOptions:NSPointerFunctionsWeakMemory
                          valueOptions:NSPointerFunctionsStrongMemory];
        }
        index = [libraryIndexBySnapshot objectForKey:snapshot];
    }
    if (index) {
        return index;
    }
    NSMutableDictionary<NSString *,
        NSMutableArray<LCSourceApp *> *> *built =
        [NSMutableDictionary dictionary];
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        NSString *key =
            LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (!key) { continue; }
        NSMutableArray<LCSourceApp *> *bucket = built[key];
        if (!bucket) {
            bucket = [NSMutableArray array];
            built[key] = bucket;
        }
        [bucket addObject:app];
    }
    index = built;
    @synchronized ([LCUpdaterSnapshot class]) {
        NSDictionary<NSString *, NSArray<LCSourceApp *> *>
            *raced = [libraryIndexBySnapshot
                objectForKey:snapshot];
        if (raced) {
            return raced;
        }
        if (libraryIndexBySnapshot.count >= 4) {
            [libraryIndexBySnapshot removeAllObjects];
        }
        [libraryIndexBySnapshot setObject:index
                                   forKey:snapshot];
    }
    return index;
}

/// Next fallback listing for a failed download, or nil. Candidates
/// come from the CURRENT snapshot's library at failure time (not
/// captured when the download started), so a source disabled, or
/// the app ignored, while the download ran is respected. The
/// library already contains enabled sources only; the live
/// disabled set is still checked per candidate, and the policy
/// (LCUpdaterFallbackPolicy) applies the locked/ignored/bound
/// rules. Source-load failure needs no work here: a source that
/// failed to load simply contributes no (or cached) apps to the
/// library, and aggregate matching/badge already use whichever
/// other enabled source lists the app.
static LCUpdaterFallbackCandidate *LCUpdaterNextFallbackCandidate(
    NSString *bundleIdentifier, NSString *version, NSString *buildVersion,
    NSSet<NSString *> *triedSourceKeys, NSSet<NSString *> *triedDownloadKeys,
    NSUInteger fallbacksAlreadyUsed) {
    if (!LCUpdaterFallbackSourceEnabled()) {
        return nil;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    LCUpdaterSnapshot *snapshot = service.latestSnapshot;
    if (!snapshot) {
        return nil;
    }
    NSMutableSet<NSString *> *disabledKeys = [NSMutableSet set];
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        if (![service isSourceEnabled:status]) {
            NSString *key = LCUpdaterReleaseAliasNormalizedSourceKey(
                LCUpdaterSourceKeyForStatus(status));
            if (key.length) { [disabledKeys addObject:key]; }
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        if (![service isSourceEnabled:status]) {
            NSString *key = LCUpdaterReleaseAliasNormalizedSourceKey(
                LCUpdaterSourceKeyForStatus(status));
            if (key.length) { [disabledKeys addObject:key]; }
        }
    }
    NSString *targetBundle =
        LCUpdaterFollowBundleKey(bundleIdentifier);
    NSMutableArray<LCUpdaterFallbackCandidate *> *entries =
        [NSMutableArray array];
    // Bucket only (library order preserved): the old form
    // walked all ~8000 listings on the failure path,
    // trimming/lowercasing every bundle ID. The bucket key
    // is the same trim+lowercase the filter applied.
    for (LCSourceApp *app in
             LCUpdaterLibraryAppsByBundleKey(snapshot)
                 [targetBundle] ?: @[]) {
        NSString *sourceKey = LCUpdaterTargetSourceKeyForSourceApp(app);
        for (LCSourceVersion *candidate in app.versions ?: @[]) {
            LCUpdaterDownloadURLPolicyResult *policy = candidate.downloadURL
                ? LCUpdaterEvaluateArchiveDownloadURL(candidate.downloadURL,
                                                      candidate.sourceURL,
                                                      candidate.isGitHub)
                : nil;
            LCUpdaterFallbackCandidate *entry =
                [[LCUpdaterFallbackCandidate alloc] init];
            entry.bundleIdentifier = app.bundleIdentifier ?: @"";
            entry.version = candidate.version ?: @"";
            entry.buildVersion = candidate.buildVersion;
            entry.sourceKey = sourceKey.length ? sourceKey
                : LCUpdaterFallbackSourceKeyForVersion(candidate);
            entry.downloadKey =
                LCUpdaterFallbackDownloadKeyForVersion(candidate, policy);
            entry.sourceEnabled =
                ![disabledKeys containsObject:entry.sourceKey];
            entry.locked = app.locked;
            entry.downloadAllowed = policy.allowed;
            entry.hasSHA256 = candidate.assetSHA256.length > 0;
            entry.originalVersion = candidate;
            entry.sourceName = app.sourceName ?: candidate.sourceName;
            [entries addObject:entry];
        }
    }
    BOOL ignored =
        [service ignoredEntryForBundleIdentifier:bundleIdentifier] != nil;
    return LCUpdaterFallbackCandidates(entries, bundleIdentifier, version,
                                       buildVersion, triedSourceKeys,
                                       triedDownloadKeys, YES, ignored,
                                       fallbacksAlreadyUsed).firstObject;
}

/// State of one download-then-install flow across its attempts:
/// the original request, the listing currently being tried, and
/// the fallback bookkeeping (tried sources/downloads, attempts
/// used). The in-flight guard is registered once for the whole
/// flow and released only at a terminal outcome, so a fallback
/// attempt never looks like a duplicate tap and a duplicate tap
/// during fallback is still ignored.
@interface LCUpdaterDownloadFallbackState : NSObject
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *fromVersion;
@property (nonatomic, copy) NSString *confirmTitle;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, strong, nullable) UIImage *iconImage;
@property (nonatomic, assign) BOOL requiresConfirmation;
/// Clean version/build the user asked for; fallback candidates
/// must match these, however many attempts have run.
@property (nonatomic, copy, nullable) NSString *originalVersion;
@property (nonatomic, copy, nullable) NSString *originalBuildVersion;
/// Listing currently being tried (the original, then each
/// fallback candidate), with its display version and source
/// identity for the confirm sheet.
@property (nonatomic, strong, nullable) LCSourceVersion *attemptVersion;
@property (nonatomic, copy, nullable) NSString *attemptToVersion;
@property (nonatomic, strong, nullable)
    LCUpdaterSourceDisplayIdentity *attemptIdentity;
@property (nonatomic, assign) NSUInteger fallbacksUsed;
@property (nonatomic, strong) NSMutableSet<NSString *> *triedSourceKeys;
@property (nonatomic, strong) NSMutableSet<NSString *> *triedDownloadKeys;
@property (nonatomic, copy) NSString *flowKey;
@property (nonatomic, copy) NSString *flowToken;
@property (nonatomic, assign) BOOL flowEnded;
/// User sent the download to the background: no progress card
/// for later fallback attempts, completion/failure notify.
@property (nonatomic, assign) BOOL backgrounded;
/// Pre-update backup prepared before the first attempt downloads
/// (so the download's commit prune cannot delete it), held across
/// fallback attempts, released if the flow ends before handoff,
/// and handed to reconciliation once the install is confirmed.
/// backupStatus is nil when this install replaces nothing
/// (fresh install / reinstall).
@property (nonatomic, copy, nullable) NSString *backupPath;
@property (nonatomic, copy, nullable) NSString *backupDesignation;
@property (nonatomic, copy, nullable) NSString *fromBuildVersion;
@property (nonatomic, copy, nullable) NSString *backupStatus;
@property (nonatomic, assign) BOOL backupStatusWarning;
@property (nonatomic, assign) BOOL backupHandedOff;
/// Handoff fired: endFlow releases the duplicate-tap
/// guard before the confirm is answered, so a stale
/// second confirm must not hand off twice.
@property (nonatomic, assign) BOOL confirmAnswered;
/// Designation held only until the downloaded IPA's actual
/// identity is known (declared version equalled installed):
/// it protects the installed copy from commit pruning, but
/// does not make identity strict or claim a backup status
/// unless the actual IPA replaces the installed version.
@property (nonatomic, assign) BOOL backupSpeculative;
/// Downloading an older version than installed (rollback by
/// download): identity checks are strict, like archived
/// rollback, even when no backup archive exists.
@property (nonatomic, assign) BOOL isRollbackDownload;
/// Background task held across lookup/download/verify/identity.
@property (nonatomic, assign) BOOL backgroundWorkHeld;
/// Direct-link flow (batch 7): no source listing, so
/// attemptVersion carries only the placeholder identity
/// (derived app name/version + the pasted URL) for the
/// archive slot. Actual identity lands here after the
/// download and drives confirm/handoff/notification; the
/// placeholder never reaches them, and no alias records.
@property (nonatomic, assign) BOOL directLink;
@property (nonatomic, strong, nullable) NSURL *directURL;
/// Local-file import variant of the direct flow: directURL
/// is the picked file, localIdentityURL the stable content
/// identity the archive slot keys on, localSHA256 the
/// content hash the staged copy must match.
@property (nonatomic, assign) BOOL localImport;
@property (nonatomic, strong, nullable) NSURL *localIdentityURL;
@property (nonatomic, copy, nullable) NSString *localSHA256;
@property (nonatomic, copy, nullable) NSString *actualAppName;
@property (nonatomic, copy, nullable) NSString *actualBundleIdentifier;
@property (nonatomic, copy, nullable) NSString *actualVersion;
@property (nonatomic, copy, nullable) NSString *actualBuildVersion;
@end

@implementation LCUpdaterDownloadFallbackState
@end

static void LCUpdaterDownloadThenInstallAttempt(
    UIViewController *host, LCUpdaterDownloadFallbackState *state);

void LCUpdaterDownloadThenInstallWithOptions(UIViewController *host,
                                                    NSString *appName,
                                                    NSString *fromVersion,
                                                    NSString *toVersion,
                                                    LCSourceVersion *version,
                                                    NSString *bundleIdentifier,
                                                    NSString *confirmTitle,
                                                    LCUpdaterSourceDisplayIdentity *sourceIdentity,
                                                    NSURL *iconURL,
                                                    UIImage *iconImage,
                                                    BOOL requiresConfirmation) {
    if (!host) {
        return;
    }
    LCUpdaterDownloadFallbackState *state =
        [[LCUpdaterDownloadFallbackState alloc] init];
    state.appName = appName;
    state.fromVersion = fromVersion;
    state.confirmTitle = confirmTitle;
    state.bundleIdentifier = bundleIdentifier;
    state.iconURL = iconURL;
    state.iconImage = iconImage;
    state.requiresConfirmation = requiresConfirmation;
    state.originalVersion = version.version;
    state.originalBuildVersion = version.buildVersion;
    state.attemptVersion = version;
    state.attemptToVersion = toVersion;
    state.attemptIdentity = sourceIdentity;
    state.triedSourceKeys = [NSMutableSet set];
    state.triedDownloadKeys = [NSMutableSet set];
    // Re-entry guard BEFORE the async archive lookup: a second tap
    // while the first flow is looking up / downloading / verifying
    // (including its fallback attempts) is ignored instead of
    // stacking a duplicate progress card (cancelling the top card
    // used to strand the one beneath). Keyed by bundle +
    // version + build, not by source/URL: the same app
    // version tapped from another source mid-flow is the
    // same install, however it would fetch — but the same
    // version with a different build is a different
    // install and must not be silently ignored.
    state.flowKey = [NSString stringWithFormat:@"%@\n%@\n%@",
        LCTrimmedBundleIdentifier(bundleIdentifier).lowercaseString ?: @"",
        version.version ?: toVersion ?: @"",
        version.buildVersion ?: @""];
    state.flowToken = [NSUUID UUID].UUIDString;
    NSMutableDictionary<NSString *, NSString *> *inFlight =
        LCUpdaterDownloadInstallInFlight();
    if (inFlight[state.flowKey]) {
        LCLogInfo(@"Download install already in flight, ignoring "
                     @"duplicate: %@ %@ (%@)", appName ?: @"",
                     toVersion ?: @"", version.buildVersion ?: @"");
        return;
    }
    inFlight[state.flowKey] = state.flowToken;
    // Keep the current version for rollback before anything
    // downloads: designate its archived copy (when Downloads has
    // one) as the protected pre-update backup. No exact copy means
    // no backup — the confirm sheet says so honestly.
    for (LCInstalledApp *installed in
         [LCUpdaterService sharedService].latestSnapshot.installedApps
             ?: @[]) {
        if ([installed.bundleIdentifier
                caseInsensitiveCompare:bundleIdentifier ?: @""] ==
            NSOrderedSame) {
            state.fromBuildVersion = installed.buildVersion;
            break;
        }
    }
    state.isRollbackDownload =
        LCUpdaterArchiveVersionBuildIsRollback(
            version.version, version.buildVersion,
            fromVersion, state.fromBuildVersion);
    if (LCUpdaterInstallReplacesInstalledVersionBuild(
            fromVersion, state.fromBuildVersion,
            version.version, version.buildVersion)) {
        BOOL backupProtected = NO;
        NSString *backupDesignation = nil;
        LCUpdaterArchivedIPA *backup =
            [[LCUpdaterAppDownloadManager sharedManager]
                preparePreUpdateBackupForBundleIdentifier:bundleIdentifier
                                           currentVersion:fromVersion
                                             currentBuild:state.fromBuildVersion
                                            targetVersion:version.version
                                              targetBuild:version.buildVersion
                                            excludingPath:nil
                                             outProtected:&backupProtected
                                         outDesignation:&backupDesignation];
        state.backupPath = backupProtected ? backup.filePath : nil;
        state.backupDesignation =
            backupProtected ? backupDesignation : nil;
        BOOL warning = NO;
        state.backupStatus = LCUpdaterBackupStatusText(
            backup, backupProtected, fromVersion, &warning);
        state.backupStatusWarning = warning;
    }
    LCUpdaterDownloadThenInstallAttempt(host, state);
}

/// Release a flow's prepared backup when the install never reaches
/// the handoff. After handoff, reconciliation owns the protection
/// until the install is confirmed successful.
static void LCUpdaterReleaseFlowBackup(
    LCUpdaterDownloadFallbackState *state) {
    if (!state.backupPath.length || state.backupHandedOff) {
        return;
    }
    [[LCUpdaterAppDownloadManager sharedManager]
        releasePreUpdateBackupAtPath:state.backupPath
                         designation:state.backupDesignation];
    state.backupPath = nil;
    state.backupDesignation = nil;
    state.backupSpeculative = NO;
}

/// The backup was prepared before the download; if it was deleted
/// or superseded meanwhile, the confirm sheet must not still claim
/// it is kept. Re-check the flag right before presenting, against
/// a fresh archive list the caller awaited via
/// refreshArchivedIPAsCacheWithCompletion: (batch3b residual:
/// no synchronous archivedIPAs scan in the confirm flow).
static void LCUpdaterRefreshFlowBackupStatus(
    LCUpdaterDownloadFallbackState *state,
    NSArray<LCUpdaterArchivedIPA *> *archives) {
    if (!state.backupPath.length) {
        return;
    }
    for (LCUpdaterArchivedIPA *item in archives ?: @[]) {
        if (item.preUpdateBackup &&
            [item.filePath isEqualToString:state.backupPath]) {
            return;
        }
    }
    state.backupPath = nil;
    state.backupDesignation = nil;
    BOOL warning = NO;
    state.backupStatus = LCUpdaterBackupStatusText(
        nil, NO, state.fromVersion, &warning);
    state.backupStatusWarning = warning;
}

/// Post-download backup designation (#32): the declared tag
/// may equal the installed version while the IPA's actual
/// internal version replaces it (older = rollback, newer =
/// update). Once the actual identity is known, keep the
/// speculative designation as the real backup (strict from
/// here, status shown), designate the installed copy now if
/// none is held, or release the speculative hold when the
/// actual IPA does not replace the installed copy (same
/// version, different bundle, unreadable) so ordinary
/// warn-and-allow identity rules are unchanged.
static void LCUpdaterApplyPostDownloadBackup(
    LCUpdaterDownloadFallbackState *state,
    LCUpdaterIPAInfo *info, NSString *bundleIdentifier,
    NSString *excludingPath,
    NSArray<LCUpdaterArchivedIPA *> *archives) {
    BOOL sameBundle = info.bundleIdentifier.length &&
        bundleIdentifier.length &&
        [info.bundleIdentifier
            caseInsensitiveCompare:bundleIdentifier] ==
            NSOrderedSame;
    BOOL actualReplaces = sameBundle &&
        LCUpdaterInstallReplacesInstalledVersionBuild(
            state.fromVersion, state.fromBuildVersion,
            info.version, info.buildVersion);
    if (actualReplaces &&
        LCUpdaterArchiveVersionBuildIsRollback(
            info.version, info.buildVersion,
            state.fromVersion, state.fromBuildVersion)) {
        state.isRollbackDownload = YES;
    }
    LCUpdaterPostDownloadBackupAction action =
        LCUpdaterPostDownloadBackupActionFor(
            state.fromVersion.length > 0, actualReplaces,
            state.backupPath.length > 0, state.backupSpeculative);
    LCUpdaterAppDownloadManager *manager =
        [LCUpdaterAppDownloadManager sharedManager];
    switch (action) {
        case LCUpdaterPostDownloadBackupKeepSpeculative: {
            state.backupSpeculative = NO;
            LCUpdaterArchivedIPA *backup = nil;
            for (LCUpdaterArchivedIPA *item in archives ?: @[]) {
                if (item.preUpdateBackup &&
                    [item.filePath
                        isEqualToString:state.backupPath]) {
                    backup = item;
                    break;
                }
            }
            if (!backup) {
                state.backupPath = nil;
                state.backupDesignation = nil;
            }
            BOOL warning = NO;
            state.backupStatus = LCUpdaterBackupStatusText(
                backup, backup != nil, state.fromVersion,
                &warning);
            state.backupStatusWarning = warning;
            break;
        }
        case LCUpdaterPostDownloadBackupReleaseSpeculative:
            LCUpdaterReleaseFlowBackup(state);
            state.backupStatus = nil;
            state.backupStatusWarning = NO;
            break;
        case LCUpdaterPostDownloadBackupPrepare: {
            BOOL backupProtected = NO;
            NSString *backupDesignation = nil;
            LCUpdaterArchivedIPA *backup = [manager
                preparePreUpdateBackupForBundleIdentifier:
                    bundleIdentifier
                                           currentVersion:
                                               state.fromVersion
                                             currentBuild:
                                                 state.fromBuildVersion
                                            targetVersion:info.version
                                              targetBuild:
                                                  info.buildVersion
                                            excludingPath:excludingPath
                                             outProtected:
                                                 &backupProtected
                                         outDesignation:
                                             &backupDesignation];
            state.backupPath =
                backupProtected ? backup.filePath : nil;
            state.backupDesignation =
                backupProtected ? backupDesignation : nil;
            state.backupSpeculative = NO;
            BOOL warning = NO;
            state.backupStatus = LCUpdaterBackupStatusText(
                backup, backupProtected, state.fromVersion,
                &warning);
            state.backupStatusWarning = warning;
            break;
        }
        case LCUpdaterPostDownloadBackupNone:
        default:
            break;
    }
}

/// Current installed app for a bundle, re-scanned from disk
/// (not the possibly stale snapshot): a background outcome can
/// present up to 24h after the flow captured its from-version.
static LCInstalledApp *LCUpdaterCurrentInstalledApp(
    NSString *bundleIdentifier) {
    if (!bundleIdentifier.length) {
        return nil;
    }
    for (LCInstalledApp *installed in
         [[LCUpdaterService sharedService] scanInstalledApps]) {
        if ([installed.bundleIdentifier
                caseInsensitiveCompare:bundleIdentifier] ==
            NSOrderedSame) {
            return installed;
        }
    }
    return nil;
}
static NSString *LCUpdaterCurrentInstalledVersion(
    LCInstalledApp *installed) {
    NSString *version = installed.version;
    return version.length &&
            ![version isEqualToString:@"Unknown"]
        ? version : nil;
}

/// Re-judge a flow against the CURRENT installed version/build
/// at confirm presentation (#32): the captured from-version
/// may be up to 24h stale (background outcome), and the
/// direction-crossing strict check, rollback judgement and
/// backup relevance must use what is installed now. Unchanged
/// installed state keeps the existing backup handling; a
/// changed one releases the now-irrelevant backup, prepares a
/// fresh one for the current version when the actual IPA
/// replaces it, and recomputes rollback/strict inputs.
static void LCUpdaterRefreshFlowInstalledState(
    LCUpdaterDownloadFallbackState *state,
    NSString *bundleIdentifier,
    NSString *actualVersion, NSString *actualBuild,
    NSString *excludingPath,
    NSArray<LCUpdaterArchivedIPA *> *archives) {
    if (!bundleIdentifier.length) {
        LCUpdaterRefreshFlowBackupStatus(state, archives);
        return;
    }
    LCInstalledApp *installed =
        LCUpdaterCurrentInstalledApp(bundleIdentifier);
    NSString *currentVersion =
        LCUpdaterCurrentInstalledVersion(installed);
    if (installed && !currentVersion.length) {
        // Installed but version unreadable: cannot re-judge,
        // keep the captured facts rather than treating the
        // app as uninstalled and dropping strictness/backup.
        LCUpdaterRefreshFlowBackupStatus(state, archives);
        return;
    }
    NSString *currentBuild = installed.buildVersion.length
        ? installed.buildVersion : nil;
    BOOL sameVersion =
        (currentVersion == state.fromVersion) ||
        [currentVersion isEqualToString:state.fromVersion ?: @""];
    BOOL sameBuild =
        (currentBuild == state.fromBuildVersion) ||
        [currentBuild isEqualToString:
            state.fromBuildVersion ?: @""];
    if (sameVersion && sameBuild) {
        LCUpdaterRefreshFlowBackupStatus(state, archives);
        return;
    }
    LCLogInfo(@"Installed version changed before confirm "
                 @"(%@ %@ -> %@ %@); re-judging direction/backup",
                 bundleIdentifier,
                 state.fromVersion ?: @"none",
                 currentVersion ?: @"none",
                 currentBuild ?: @"");
    if (state.backupPath.length && !state.backupHandedOff) {
        LCUpdaterReleaseFlowBackup(state);
    }
    state.fromVersion = currentVersion;
    state.fromBuildVersion = currentBuild;
    state.backupPath = nil;
    state.backupDesignation = nil;
    state.backupSpeculative = NO;
    state.backupStatus = nil;
    state.backupStatusWarning = NO;
    NSString *targetVersion = actualVersion.length
        ? actualVersion : state.originalVersion;
    NSString *targetBuild = actualVersion.length
        ? actualBuild : state.originalBuildVersion;
    state.isRollbackDownload = currentVersion.length &&
        targetVersion.length &&
        LCUpdaterArchiveVersionBuildIsRollback(
            targetVersion, targetBuild,
            currentVersion, currentBuild);
    if (currentVersion.length && targetVersion.length &&
        LCUpdaterInstallReplacesInstalledVersionBuild(
            currentVersion, currentBuild,
            targetVersion, targetBuild)) {
        BOOL backupProtected = NO;
        NSString *backupDesignation = nil;
        LCUpdaterArchivedIPA *backup =
            [[LCUpdaterAppDownloadManager sharedManager]
                preparePreUpdateBackupForBundleIdentifier:
                    bundleIdentifier
                                           currentVersion:
                                               currentVersion
                                             currentBuild:
                                                 currentBuild
                                            targetVersion:
                                                targetVersion
                                              targetBuild:
                                                  targetBuild
                                            excludingPath:
                                                excludingPath
                                             outProtected:
                                                 &backupProtected
                                         outDesignation:
                                             &backupDesignation];
        state.backupPath =
            backupProtected ? backup.filePath : nil;
        state.backupDesignation =
            backupProtected ? backupDesignation : nil;
        BOOL warning = NO;
        state.backupStatus = LCUpdaterBackupStatusText(
            backup, backupProtected, currentVersion, &warning);
        state.backupStatusWarning = warning;
    }
}

/// Direct-link actual identity, applied off-main once the
/// IPA is read: actual name/bundle/version for the confirm
/// card and handoff, plus the currently installed copy of
/// that bundle (unknown until now) for the from -> to line
/// and the post-download backup designation. An unreadable
/// identity leaves the actual fields empty; the caller
/// refuses the install instead of confirming a placeholder.
static void LCUpdaterApplyDirectActualIdentity(
    LCUpdaterDownloadFallbackState *state, LCUpdaterIPAInfo *info) {
    if (!LCUpdaterDirectIPAActualIdentityReadable(
            info.bundleIdentifier, info.version)) {
        return;
    }
    state.actualBundleIdentifier = info.bundleIdentifier;
    state.bundleIdentifier = info.bundleIdentifier;
    state.actualVersion = info.version;
    state.actualBuildVersion = info.buildVersion.length
        ? info.buildVersion : nil;
    state.actualAppName = info.displayName.length
        ? info.displayName : state.appName;
    LCInstalledApp *installed =
        LCUpdaterCurrentInstalledApp(info.bundleIdentifier);
    state.fromVersion =
        LCUpdaterCurrentInstalledVersion(installed);
    state.fromBuildVersion = installed.buildVersion.length
        ? installed.buildVersion : nil;
    state.isRollbackDownload = state.fromVersion.length &&
        LCUpdaterArchiveVersionBuildIsRollback(
            info.version, info.buildVersion,
            state.fromVersion, state.fromBuildVersion);
}

/// Confirm-card subtitle identity for a direct link:
/// "Direct Link · host", built fresh so it follows the UI
/// language at presentation time.
static LCUpdaterSourceDisplayIdentity *
LCUpdaterDirectLinkDisplayIdentity(NSURL *url) {
    LCUpdaterSourceDisplayIdentity *identity =
        [[LCUpdaterSourceDisplayIdentity alloc] init];
    // Local import (file URL, incl. the synthetic identity
    // URL from a reconstructed record): "Local File", no
    // host. Direct link: "Direct Link · host".
    BOOL local = url.isFileURL;
    NSString *host = local ? @"" : (url.host.length ? url.host : @"");
    NSString *origin = LCLocalized(
        local ? @"Local File" : @"Direct Link");
    NSString *label = host.length
        ? [NSString stringWithFormat:@"%@ · %@", origin, host]
        : origin;
    identity.stableKey = local
        ? LCUpdaterLocalImportSourceKey
        : LCUpdaterDirectIPASourceKey;
    identity.humanName = origin;
    identity.spokenOrigin = host;
    identity.wideDisplayName = label;
    identity.gridDisplayName = label;
    identity.accessibleLabel = label;
    return identity;
}

/// Pending background-download outcomes, keyed by notification
/// identifier: [presentBlock, discardBlock, token, createdAt].
/// A backgrounded download's confirm/error card presents only on
/// notification tap (Hui 2026-12-20), fresh against the current
/// host. Records also persist (defaults, not config backup) so a
/// tap after process death reconstructs the outcome from the
/// archive instead of doing nothing. Pending expires after
/// LCUpdaterPendingDownloadOutcomeLifetime: a dismissed
/// notification must not leak backup protection or pop stale.
static NSString * const kPendingDownloadOutcomesKey =
    @"LCAppUpdaterPendingDownloadOutcomes";

static NSMutableDictionary<NSString *, NSDictionary *> *
LCUpdaterPersistedPendingOutcomes(void) {
    NSDictionary *stored = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:kPendingDownloadOutcomesKey];
    return stored ? [stored mutableCopy] : [NSMutableDictionary dictionary];
}
static void LCUpdaterSavePersistedPendingOutcomes(
    NSDictionary *records) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (records.count) {
        [defaults setObject:records forKey:kPendingDownloadOutcomesKey];
    } else {
        [defaults removeObjectForKey:kPendingDownloadOutcomesKey];
    }
}
static void LCUpdaterReleasePersistedBackup(NSDictionary *record) {
    NSString *backupPath = record[@"backupPath"];
    if ([backupPath isKindOfClass:[NSString class]] &&
        backupPath.length) {
        [[LCUpdaterAppDownloadManager sharedManager]
            releasePreUpdateBackupAtPath:backupPath
                             designation:record[@"backupDesignation"]];
    }
}
static NSMutableDictionary<NSString *, NSArray *> *
LCUpdaterPendingDownloadOutcomes(void);
/// A discarded/expired pending outcome ends its archive's
/// prune exemption: reconcile now (decision-gated prune at
/// keep 0, timer re-armed for any remaining exemption)
/// instead of stranding the archive until the next
/// foreground. Queued after the discard's backup release, so
/// the release lands first on the manager queue.
static void LCUpdaterReconcileAfterPendingDiscard(void) {
    [[LCUpdaterAppDownloadManager sharedManager]
        reconcileInstallHandoffs];
}
static void LCUpdaterSweepExpiredPendingOutcomes(void) {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSMutableDictionary *pending = LCUpdaterPendingDownloadOutcomes();
    BOOL discarded = NO;
    for (NSString *identifier in pending.allKeys) {
        NSArray *entry = pending[identifier];
        NSTimeInterval created = entry.count > 3
            ? [entry[3] doubleValue] : 0;
        if (LCUpdaterPendingDownloadOutcomeExpired(created, now)) {
            [pending removeObjectForKey:identifier];
            discarded = YES;
            void (^discard)(void) = entry.count > 1 ? entry[1] : nil;
            if (discard) { discard(); }
        }
    }
    NSMutableDictionary *records = LCUpdaterPersistedPendingOutcomes();
    BOOL changed = NO;
    for (NSString *identifier in records.allKeys) {
        NSDictionary *record = records[identifier];
        if (pending[identifier]) { continue; }
        if (LCUpdaterPendingDownloadOutcomeExpired(
                [record[@"createdAt"] doubleValue], now)) {
            [records removeObjectForKey:identifier];
            changed = YES;
            discarded = YES;
            LCUpdaterReleasePersistedBackup(record);
        }
    }
    if (changed) { LCUpdaterSavePersistedPendingOutcomes(records); }
    if (discarded) { LCUpdaterReconcileAfterPendingDiscard(); }
}
/// Reconstruct an outcome after process death from its record.
static void LCUpdaterPresentPersistedPendingOutcomeSync(
    NSDictionary *record,
    NSArray<LCUpdaterArchivedIPA *> *archives);
/// The fresh archive list is awaited via
/// refreshArchivedIPAsCacheWithCompletion: (batch3b
/// residual: no synchronous archivedIPAs scan), then the
/// installed/backup re-checks run off-main with exact
/// semantics, UI hops back to main inside. The caller's
/// transfer pin stays held across the await until the
/// sync body has queued the confirm (which takes its own
/// pin) or the failure card.
static void LCUpdaterPresentPersistedPendingOutcome(
    NSDictionary *record) {
    NSString *archivePath = record[@"archivePath"];
    [[LCUpdaterAppDownloadManager sharedManager]
        refreshArchivedIPAsCacheWithCompletion:^(
            NSArray<LCUpdaterArchivedIPA *> *archives) {
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
            LCUpdaterPresentPersistedPendingOutcomeSync(
                record, archives);
            if ([archivePath isKindOfClass:[NSString class]] &&
                archivePath.length) {
                [[LCUpdaterAppDownloadManager sharedManager]
                    endConfirmPresentingForArchiveAtPath:archivePath];
            }
        });
    }];
}
static void LCUpdaterPresentPersistedPendingOutcomeSync(
    NSDictionary *record,
    NSArray<LCUpdaterArchivedIPA *> *archives) {
    NSString *appName = record[@"appName"];
    // Display version (absoluteVersion/asset suffix) for the
    // card only; the handoff's declared version is the true
    // source-declared one persisted in the record. Legacy
    // records without it hand off with no declared version
    // (alias recording fails closed) instead of recording the
    // display string as declared.
    NSString *version = record[@"version"];
    NSString *declaredVersion =
        LCUpdaterPendingOutcomeDeclaredVersion(record);
    NSString *bundleIdentifier = record[@"bundleIdentifier"];
    NSString *archivePath = record[@"archivePath"];
    BOOL success = [record[@"success"] boolValue];
    __block UIViewController *host = nil;
    if (success && [archivePath isKindOfClass:[NSString class]] &&
        [[NSFileManager defaultManager] fileExistsAtPath:archivePath]) {
        // Reconstructed confirm: declared version/build (not
        // the display string) for the mismatch verdict, and
        // backup/rollback strictness re-judged against the
        // CURRENT installed version/build (#32) — the record
        // may be up to 24h old, so its persisted from-version
        // must not drive the direction-crossing strict check
        // or claim a backup of a version no longer installed.
        // Process death must not downgrade a strict install
        // to warn-and-allow either: with no actual identity
        // to re-judge from, persisted strictness stands.
        NSString *fromVersion =
            LCUpdaterPendingOutcomeFromVersion(record);
        NSString *fromBuild =
            LCUpdaterPendingOutcomeFromBuild(record);
        BOOL strictIdentity =
            LCUpdaterPendingOutcomeStrictIdentity(record);
        NSDictionary *archiveEntry =
            [[LCUpdaterAppDownloadManager sharedManager]
                archiveIndexEntryForFileName:
                    archivePath.lastPathComponent];
        NSString *actualVersion =
            LCUpdaterPendingOutcomeActualVersion(record) ?:
                LCSafeString(archiveEntry[@"actualVersion"]);
        NSString *actualBuild =
            LCUpdaterPendingOutcomeActualVersion(record)
                ? LCUpdaterPendingOutcomeActualBuild(record)
                : LCSafeString(archiveEntry[@"actualBuild"]);
        // Direct-link record (marker rides the sourceKey
        // field, the one fact slot the persisted-record
        // whitelist keeps): the archive index holds only the
        // placeholder version, so filling alias facts from it
        // would record a placeholder alias and bind the app
        // to the link. Hand off the actual version with no
        // source/asset key instead, exactly like the
        // in-memory direct flow.
        BOOL directLink =
            LCUpdaterIsUndeclaredIPASourceKey(
                LCUpdaterPendingOutcomeSourceKey(record)) ||
            LCUpdaterIsUndeclaredIPASourceKey(
                LCSafeString(archiveEntry[@"sourceKey"]));
        NSString *declaredBuild = nil;
        NSString *sourceKey = nil;
        NSString *assetKey = nil;
        if (directLink) {
            // Actual version/build, empty source/asset: no
            // placeholder alias (shared marker decision).
            LCUpdaterDirectLinkArchiveFacts(
                LCUpdaterIsLocalImportSourceKey(
                    LCUpdaterPendingOutcomeSourceKey(record)) ||
                LCUpdaterIsLocalImportSourceKey(
                    LCSafeString(archiveEntry[@"sourceKey"]))
                    ? LCUpdaterLocalImportSourceKey
                    : LCUpdaterDirectIPASourceKey,
                actualVersion, actualBuild,
                &declaredVersion, &declaredBuild,
                &sourceKey, &assetKey);
        } else {
            // Legacy records lacking alias facts fill from the
            // archive index instead of failing alias recording
            // forever. Display version is never declared version.
            if (!declaredVersion.length) {
                declaredVersion =
                    LCSafeString(archiveEntry[@"declaredVersion"]);
            }
            declaredBuild =
                LCUpdaterPendingOutcomeDeclaredBuild(record) ?:
                    LCSafeString(archiveEntry[@"declaredBuild"]);
            sourceKey = LCUpdaterPendingOutcomeSourceKey(record);
            if (!sourceKey.length) {
                sourceKey =
                    LCSafeString(archiveEntry[@"sourceKey"]);
            }
            if (!sourceKey.length) {
                sourceKey =
                    LCUpdaterSourceKeyFromCanonicalSourceURL(
                        LCSafeString(
                            archiveEntry[@"canonicalSourceURL"]));
            }
            assetKey = LCUpdaterPendingOutcomeAssetKey(record);
            if (!assetKey.length) {
                assetKey = LCSafeString(archiveEntry[@"assetKey"]);
            }
            if (!assetKey.length) {
                assetKey = LCSafeString(
                    archiveEntry[@"canonicalDownloadURL"]);
            }
        }
        BOOL installedKnown = NO;
        if ([bundleIdentifier isKindOfClass:[NSString class]] &&
            bundleIdentifier.length) {
            LCInstalledApp *installed =
                LCUpdaterCurrentInstalledApp(bundleIdentifier);
            NSString *currentVersion =
                LCUpdaterCurrentInstalledVersion(installed);
            if (!installed) {
                fromVersion = nil;
                fromBuild = nil;
                installedKnown = YES;
            } else if (currentVersion.length) {
                fromVersion = currentVersion;
                fromBuild = installed.buildVersion.length
                    ? installed.buildVersion : nil;
                installedKnown = YES;
            }
        }
        BOOL actualReplaces = installedKnown &&
            fromVersion.length && actualVersion.length &&
            LCUpdaterInstallReplacesInstalledVersionBuild(
                fromVersion, fromBuild,
                actualVersion, actualBuild);
        NSString *backupStatus = nil;
        BOOL backupWarning = NO;
        NSString *recordBackupPath = record[@"backupPath"];
        NSString *effectiveBackupPath = nil;
        NSString *effectiveBackupDesignation = nil;
        LCUpdaterArchivedIPA *backup = nil;
        if ([recordBackupPath isKindOfClass:[NSString class]] &&
            recordBackupPath.length) {
            // Same honesty rule as the in-memory confirm: only
            // claim the backup while its flag still stands —
            // and only while it still copies the version
            // installed now.
            for (LCUpdaterArchivedIPA *item in archives ?: @[]) {
                if (item.preUpdateBackup &&
                    [item.filePath
                        isEqualToString:recordBackupPath]) {
                    backup = item;
                    break;
                }
            }
            NSString *backupVersion = backup.actualVersion.length
                ? backup.actualVersion : backup.version;
            NSString *backupBuild = backup.actualVersion.length
                ? backup.actualBuild : backup.buildVersion;
            BOOL backupMatchesCurrent = backup &&
                fromVersion.length &&
                [backupVersion caseInsensitiveCompare:
                    fromVersion] == NSOrderedSame &&
                (!fromBuild.length || !backupBuild.length ||
                 [backupBuild isEqualToString:fromBuild]);
            if ((backupMatchesCurrent && actualReplaces) ||
                (backup && !installedKnown)) {
                // !installedKnown: current version unreadable,
                // keep the recorded backup claim as before.
                effectiveBackupPath = recordBackupPath;
                effectiveBackupDesignation =
                    record[@"backupDesignation"];
                backupStatus = LCUpdaterBackupStatusText(
                    backup, YES, fromVersion, &backupWarning);
            } else if (backup) {
                // Designated for a version no longer
                // installed (or no longer replaced): release
                // it instead of handing off a stale link.
                LCUpdaterReleasePersistedBackup(record);
                backup = nil;
            }
        }
        if (!effectiveBackupPath.length && actualReplaces) {
            // No relevant backup held: designate the current
            // installed copy now if Downloads has one, and
            // say so honestly when it does not.
            BOOL backupProtected = NO;
            NSString *designation = nil;
            LCUpdaterArchivedIPA *prepared =
                [[LCUpdaterAppDownloadManager sharedManager]
                    preparePreUpdateBackupForBundleIdentifier:
                        bundleIdentifier
                                               currentVersion:
                                                   fromVersion
                                                 currentBuild:
                                                     fromBuild
                                                targetVersion:
                                                    actualVersion
                                                  targetBuild:
                                                      actualBuild
                                                excludingPath:
                                                    archivePath
                                                 outProtected:
                                                     &backupProtected
                                             outDesignation:
                                                 &designation];
            if (backupProtected && prepared.filePath.length) {
                effectiveBackupPath = prepared.filePath;
                effectiveBackupDesignation = designation;
            }
            backupStatus = LCUpdaterBackupStatusText(
                prepared, backupProtected, fromVersion,
                &backupWarning);
        }
        if (installedKnown && actualVersion.length) {
            strictIdentity = fromVersion.length &&
                (LCUpdaterArchiveVersionBuildIsRollback(
                     actualVersion, actualBuild,
                     fromVersion, fromBuild) ||
                 effectiveBackupPath.length > 0);
        }
        if (directLink) {
            // Nothing was declared, so there is no listing
            // identity to be strict against; the card shows
            // the actual bundle/version and from -> to, and
            // the user confirms (same as in-memory direct).
            strictIdentity = NO;
        }
        // Badge poll waits for the IPA's actual version, not
        // the declared tag/display string (#32).
        NSString *pollVersion = nil;
        NSString *pollBuild = nil;
        LCUpdaterBadgePollTargetIdentity(
            actualVersion, actualBuild,
            declaredVersion.length ? declaredVersion : version,
            declaredBuild,
            &pollVersion, &pollBuild);
        // Queue on main synchronously (from the global
        // queue): the confirm takes its own archive pin
        // inside, before the caller ends the transfer pin.
        dispatch_sync(dispatch_get_main_queue(), ^{
            host = LCUpdaterHostTopViewController();
            LCUpdaterConfirmInstallQueued(host, YES, appName,
            fromVersion,
            // Direct link: headline is the actual version,
            // never the placeholder the record carried.
            directLink
                ? (LCUpdaterDirectLinkDisplayVersion(
                       actualVersion, version) ?: version)
                : version, nil,
            directLink ? LCUpdaterDirectLinkDisplayIdentity(
                [NSURL URLWithString:LCSafeString(
                    archiveEntry[@"canonicalSourceURL"]) ?: @""])
                       : nil,
            LCLocalized(@"Install"), nil, nil, archivePath,
            directLink ? nil : bundleIdentifier,
            backupStatus, backupWarning,
            directLink ? declaredVersion
                       : (declaredVersion.length
                              ? declaredVersion : version),
            declaredBuild, nil,
            strictIdentity,
            fromBuild, nil,
            ^(NSString *actualBundleIdentifier) {
                NSString *handoffBundle =
                    actualBundleIdentifier.length
                        ? actualBundleIdentifier : bundleIdentifier;
                [[LCUpdaterAppDownloadManager sharedManager]
                    beginInstallHandoffForPath:archivePath
                              bundleIdentifier:handoffBundle
                                 targetVersion:declaredVersion
                                   targetBuild:declaredBuild
                                     sourceKey:sourceKey
                                      assetKey:assetKey
                                    backupPath:effectiveBackupPath
                             backupDesignation:
                                 effectiveBackupDesignation];
                LCDismissAndInstall(
                    LCUpdaterHostTopViewController() ?: host,
                    [NSURL fileURLWithPath:archivePath],
                    handoffBundle, pollVersion, pollBuild);
            }, ^{
                if (effectiveBackupPath.length) {
                    [[LCUpdaterAppDownloadManager sharedManager]
                        releasePreUpdateBackupAtPath:
                            effectiveBackupPath
                                         designation:
                            effectiveBackupDesignation];
                } else {
                    LCUpdaterReleasePersistedBackup(record);
                }
            });
        });
        return;
    }
    NSString *message = record[@"message"];
    if (![message isKindOfClass:[NSString class]] ||
        !message.length) {
        message = success
            ? LCLocalized(@"The downloaded file is no longer available. It may have been cleaned up in Settings > Download Manager.")
            : LCLocalized(@"Download Failed");
    }
    LCUpdaterReleasePersistedBackup(record);
    dispatch_async(dispatch_get_main_queue(), ^{
    host = LCUpdaterHostTopViewController();
    UIAlertController *card = [UIAlertController
        alertControllerWithTitle:success
            ? LCLocalized(@"Download Failed")
            : LCLocalizedFormat(@"%@ Download Failed",
                                appName ?: @"")
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    [card addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"OK")
                  style:UIAlertActionStyleDefault handler:nil]];
    LCUpdaterPresentResult(host, card);
    });
}
static NSMutableDictionary<NSString *, NSArray *> *
LCUpdaterPendingDownloadOutcomes(void) {
    static NSMutableDictionary<NSString *, NSArray *> *pending;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pending = [NSMutableDictionary dictionary];
        LCUpdaterSetDownloadNotificationTapHandler(
            ^(NSString *identifier, NSString *token) {
            LCUpdaterSweepExpiredPendingOutcomes();
            NSArray *entry =
                LCUpdaterPendingDownloadOutcomes()[identifier];
            NSMutableDictionary *records =
                LCUpdaterPersistedPendingOutcomes();
            NSDictionary *record = records[identifier];
            // Stale notification (superseded outcome): token
            // mismatch must not present the newer confirm.
            NSString *entryToken = entry.count > 2 ? entry[2] : nil;
            NSString *recordToken = record[@"token"];
            if (token.length &&
                ((entryToken.length &&
                  ![entryToken isEqualToString:token]) ||
                 (!entry && recordToken.length &&
                  ![recordToken isEqualToString:token]))) {
                LCLogWarn(@"Stale download notification tap: %@",
                             identifier);
                return;
            }
            // Pin before deleting the pending record: between
            // record removal and the confirm card's own pin, a
            // keep-0 prune could delete the IPA. The transfer
            // pin is released after present() returns — by then
            // the confirm has taken its own pin synchronously.
            NSString *tapArchivePath =
                [record[@"archivePath"] isKindOfClass:[NSString class]]
                    ? record[@"archivePath"] : nil;
            if (tapArchivePath.length) {
                [[LCUpdaterAppDownloadManager sharedManager]
                    beginConfirmPresentingForArchiveAtPath:
                        tapArchivePath];
            }
            if (record) {
                [records removeObjectForKey:identifier];
                LCUpdaterSavePersistedPendingOutcomes(records);
            }
            if (entry) {
                [LCUpdaterPendingDownloadOutcomes()
                    removeObjectForKey:identifier];
                void (^present)(void) = entry[0];
                if (present) { present(); }
                if (tapArchivePath.length) {
                    [[LCUpdaterAppDownloadManager sharedManager]
                        endConfirmPresentingForArchiveAtPath:
                            tapArchivePath];
                }
                return;
            }
            if (record &&
                !LCUpdaterPendingDownloadOutcomeExpired(
                    [record[@"createdAt"] doubleValue],
                    [NSDate date].timeIntervalSince1970)) {
                // Pin ownership transfers to the async
                // presenter; it ends the pin after queueing.
                LCUpdaterPresentPersistedPendingOutcome(record);
                return;
            }
            if (tapArchivePath.length) {
                [[LCUpdaterAppDownloadManager sharedManager]
                    endConfirmPresentingForArchiveAtPath:
                        tapArchivePath];
            }
            if (record) { LCUpdaterReleasePersistedBackup(record); }
            LCLogInfo(@"Download notification tap with no "
                         @"pending outcome: %@", identifier);
        });
    });
    return pending;
}
/// Register the tap handler + sweep at overlay install, so a
/// notification tap after relaunch is handled even before any
/// new download flow runs.
void LCUpdaterRegisterPendingDownloadOutcomes(void) {
    (void)LCUpdaterPendingDownloadOutcomes();
    LCUpdaterSweepExpiredPendingOutcomes();
}

/// Present now (foreground), or park behind the completion
/// notification (backgrounded). Unpostable notification falls
/// back to in-app presentation. `record` carries archive/backup
/// facts for post-relaunch reconstruction.
static void LCUpdaterGateDownloadOutcome(
    BOOL backgrounded, NSString *appName, NSString *version,
    NSString *bundleIdentifier, BOOL success, NSString *message,
    NSDictionary *record,
    void (^present)(void), void (^discard)(void)) {
    if (!backgrounded ||
        !LCUpdaterShouldNotifyDownloadOutcome(
            backgrounded,
            success ? LCUpdaterDownloadOutcomeSucceeded
                    : LCUpdaterDownloadOutcomeFailed)) {
        if (present) { present(); }
        return;
    }
    LCUpdaterSweepExpiredPendingOutcomes();
    NSString *identifier = LCUpdaterDownloadNotificationIdentifier(
        bundleIdentifier, appName, version);
    NSMutableDictionary<NSString *, NSArray *> *pending =
        LCUpdaterPendingDownloadOutcomes();
    NSArray *replaced = pending[identifier];
    if (replaced) {
        void (^oldDiscard)(void) = replaced.count > 1
            ? replaced[1] : nil;
        if (oldDiscard) { oldDiscard(); }
    }
    NSString *token = [NSUUID UUID].UUIDString;
    NSTimeInterval created = [NSDate date].timeIntervalSince1970;
    pending[identifier] = @[present ?: ^{}, discard ?: ^{}, token,
                            @(created)];
    NSDictionary *fullRecord =
        LCUpdaterPendingDownloadOutcomeRecord(
            record, appName, version, bundleIdentifier, success,
            message, created, token);
    NSMutableDictionary *records = LCUpdaterPersistedPendingOutcomes();
    records[identifier] = fullRecord;
    LCUpdaterSavePersistedPendingOutcomes(records);
    // Arm reconcile for the pending exemption's expiry (and
    // prune a replaced outcome's archive at keep 0 now that
    // its exemption is gone; the new record above protects
    // its own archive first).
    LCUpdaterReconcileAfterPendingDiscard();
    LCUpdaterPostDownloadNotification(appName, version,
        bundleIdentifier, success, message, token, ^(BOOL posted) {
        if (posted) {
            return; // presents on notification tap
        }
        NSArray *entry = pending[identifier];
        if (entry.count > 2 && [entry[2] isEqualToString:token]) {
            [pending removeObjectForKey:identifier];
            NSMutableDictionary *current =
                LCUpdaterPersistedPendingOutcomes();
            [current removeObjectForKey:identifier];
            LCUpdaterSavePersistedPendingOutcomes(current);
            LCUpdaterRemoveDeliveredDownloadNotification(identifier);
            if (present) { present(); }
        }
    });
}

/// One attempt of a download-then-install flow: archive lookup,
/// download, verify, then the post-download confirm sheet. A
/// failure that is not the user's own pause/cancel first tries a
/// fallback listing of the same bundle ID + version from another
/// configured source (bounded, see LCUpdaterFallbackPolicy); only
/// when no fallback remains does the user see an error, noting
/// that fallback sources were tried when they were. A fallback
/// attempt runs this same function, so it gets the same archive
/// lookup, progress card, verify, and confirm sheet — with the
/// fallback listing's own version/build and source attribution.
static void LCUpdaterDownloadThenInstallAttempt(
    UIViewController *host, LCUpdaterDownloadFallbackState *state) {
    NSString *appName = state.appName;
    NSString *fromVersion = state.fromVersion;
    NSString *toVersion = state.attemptToVersion;
    LCSourceVersion *version = state.attemptVersion;
    NSString *bundleIdentifier = state.bundleIdentifier;
    NSString *confirmTitle = state.confirmTitle;
    LCUpdaterSourceDisplayIdentity *sourceIdentity = state.attemptIdentity;
    NSURL *iconURL = state.iconURL;
    UIImage *iconImage = state.iconImage;
    BOOL requiresConfirmation = state.requiresConfirmation;
    LCUpdaterAppDownloadManager *manager =
        [LCUpdaterAppDownloadManager sharedManager];
    __weak typeof(host) weakHost = host;
    if (!state.backgroundWorkHeld) {
        state.backgroundWorkHeld = YES;
        [manager beginBackgroundWork];
    }
    // Declared version equals installed: the actual IPA may
    // still replace it (#32), and the download's commit prune
    // could delete the installed copy before the confirm.
    // Hold it speculatively (not strict, no status claim)
    // until the actual identity decides; re-held per fallback
    // attempt after a mismatch released it.
    if (!state.backupPath.length && fromVersion.length &&
        bundleIdentifier.length &&
        !LCUpdaterInstallReplacesInstalledVersionBuild(
            fromVersion, state.fromBuildVersion,
            state.originalVersion, state.originalBuildVersion)) {
        BOOL backupProtected = NO;
        NSString *backupDesignation = nil;
        LCUpdaterArchivedIPA *backup = [manager
            prepareSpeculativePreUpdateBackupForBundleIdentifier:
                bundleIdentifier
                                                   currentVersion:
                                                       fromVersion
                                                     currentBuild:
                                                         state.fromBuildVersion
                                                    targetVersion:
                                                        state.originalVersion
                                                      targetBuild:
                                                          state.originalBuildVersion
                                                    excludingPath:nil
                                                     outProtected:
                                                         &backupProtected
                                                 outDesignation:
                                                     &backupDesignation];
        if (backupProtected && backup.filePath.length) {
            state.backupPath = backup.filePath;
            state.backupDesignation = backupDesignation;
            state.backupSpeculative = YES;
        }
    }
    void (^endFlow)(void) = ^{
        if (state.backgroundWorkHeld) {
            state.backgroundWorkHeld = NO;
            [manager endBackgroundWork];
        }
        if (state.flowEnded) {
            return;
        }
        state.flowEnded = YES;
        NSMutableDictionary<NSString *, NSString *> *flows =
            LCUpdaterDownloadInstallInFlight();
        if ([flows[state.flowKey] isEqualToString:state.flowToken]) {
            [flows removeObjectForKey:state.flowKey];
        }
    };
    BOOL (^tryFallback)(void) = ^BOOL {
        if (state.directLink) {
            // No source listing to fall back to: the pasted
            // link is the only origin, failure is terminal.
            return NO;
        }
        // Host gone (backgrounded, page rebuilt) must not skip
        // fallback: the attempt runs host-less in background.
        UIViewController *controller =
            weakHost ?: LCUpdaterHostTopViewController();
        if (state.flowEnded) {
            return NO;
        }
        LCUpdaterFallbackCandidate *candidate =
            LCUpdaterNextFallbackCandidate(bundleIdentifier,
                                           state.originalVersion,
                                           state.originalBuildVersion,
                                           state.triedSourceKeys,
                                           state.triedDownloadKeys,
                                           state.fallbacksUsed);
        LCSourceVersion *fallbackVersion =
            [candidate.originalVersion isKindOfClass:[LCSourceVersion class]]
                ? candidate.originalVersion : nil;
        if (!fallbackVersion) {
            return NO;
        }
        state.fallbacksUsed++;
        state.attemptVersion = fallbackVersion;
        state.attemptToVersion = fallbackVersion.displayVersion;
        state.attemptIdentity =
            LCUpdaterDisplayIdentityForVersionWithCurrentSources(
                fallbackVersion);
        LCLogInfo(@"Download fallback %lu/%lu: %@ %@ from %@",
                     (unsigned long)state.fallbacksUsed,
                     (unsigned long)LCUpdaterFallbackMaxAttempts,
                     appName ?: @"", state.attemptToVersion ?: @"",
                     candidate.sourceName ?: candidate.sourceKey ?: @"");
        LCUpdaterDownloadThenInstallAttempt(controller, state);
        return YES;
    };
    // Terminal failure presentation, after fallback is exhausted.
    // A nil message keeps the previous silent outcome (download
    // finished with neither file nor error).
    void (^failWithTitle)(NSString *, NSString *) =
        ^(NSString *title, NSString *message) {
        if (tryFallback()) {
            return;
        }
        endFlow();
        LCUpdaterReleaseFlowBackup(state);
        if (!message.length && !state.fallbacksUsed) {
            return;
        }
        NSString *shown = !message.length
            ? LCLocalized(@"Fallback sources were also tried.")
            : (state.fallbacksUsed
                ? [NSString stringWithFormat:@"%@\n%@", message,
                      LCLocalized(@"Fallback sources were also tried.")]
                : message);
        if (!title.length) {
            title = LCLocalized(@"Download Failed");
        }
        // Backgrounded: error card on notification tap, not
        // auto-popped on return. Foreground: immediate, as
        // before. Built inside the block so a tapped card is
        // fresh against the then-current host.
        LCUpdaterGateDownloadOutcome(state.backgrounded,
            state.directLink && state.actualAppName.length
                ? state.actualAppName : appName,
            // Direct link failure before the IPA is read:
            // no placeholder sentinel in the notification /
            // persisted record (nil version renders clean).
            state.directLink
                ? LCUpdaterDirectLinkDisplayVersion(
                      state.actualVersion,
                      state.attemptToVersion)
                : state.attemptToVersion,
            state.directLink && state.actualBundleIdentifier.length
                ? state.actualBundleIdentifier : bundleIdentifier,
            NO, shown, nil, ^{
            UIAlertController *failed = [UIAlertController
                alertControllerWithTitle:title
                                 message:shown
                          preferredStyle:UIAlertControllerStyleAlert];
            [failed addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                          style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(
                LCUpdaterHostTopViewController() ?: weakHost, failed);
        }, nil);
    };
    // Strict identity when a backup guards this install or the
    // download itself is a rollback: an unreadable IPA blocks,
    // on both the confirm sheet and the no-confirmation check,
    // fresh and archived alike. A readable bundle mismatch and
    // a version/build mismatch against the declared tag only
    // warn (direction inversion against the installed version
    // aside): the confirm card shows expected vs actual and
    // the user decides; confirming binds the actual bundle to
    // the source on proven install, cancel keeps the archive
    // and installs nothing.
    BOOL (^strictIdentity)(void) = ^BOOL {
        return (state.backupPath.length > 0 &&
                !state.backupSpeculative) ||
            state.isRollbackDownload;
    };
    LCUpdaterDownloadURLPolicyResult *policy = state.localImport
        ? LCUpdaterEvaluateArchiveDownloadURL(
              state.directURL, state.localIdentityURL, NO)
        : state.directLink
        ? LCUpdaterEvaluateDirectIPADownloadURL(state.directURL)
        : (version.downloadURL
            ? LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL, version.sourceURL, version.isGitHub)
            : nil);
    if (!state.directLink) {
        // Record this attempt's source/download before anything can
        // fail, so fallback selection never repeats either.
        NSString *triedSourceKey = LCUpdaterFallbackSourceKeyForVersion(version);
        if (triedSourceKey.length) {
            [state.triedSourceKeys addObject:triedSourceKey];
        }
        NSString *triedDownloadKey =
            LCUpdaterFallbackDownloadKeyForVersion(version, policy);
        if (triedDownloadKey.length) {
            [state.triedDownloadKeys addObject:triedDownloadKey];
        }
    }
    LCUpdaterAppDownloadRequest *request = nil;
    if (policy.allowed && state.localImport) {
        // Local import: fetch reads the picked file, the
        // archive slot keys on the stable content identity
        // URL, and the staged copy must match the content
        // hash taken at pick time. No declared size (the
        // hash is the stronger gate; a size would also arm
        // the range probe against a file URL).
        request = [LCUpdaterAppDownloadRequest
            requestWithAppName:appName
              bundleIdentifier:nil
                       version:version.version
                     remoteURL:state.directURL
                     sourceURL:state.localIdentityURL
                sourceIsGitHub:NO
                  expectedSize:nil
                expectedSHA256:state.localSHA256];
        request.sourceName = LCLocalized(@"Local File");
        request.sourceKey = LCUpdaterLocalImportSourceKey;
        request.declaredBundleIdentifier = @"";
        request.identityURL = state.localIdentityURL;
        request.canonicalSourceURL =
            LCUpdaterCanonicalArchiveURLString(
                state.localIdentityURL);
        request.canonicalDownloadURL =
            request.canonicalSourceURL;
        request.downloadScheme = @"file";
    } else if (policy.allowed && state.directLink) {
        // Placeholder identity only: derived name/version +
        // the pasted link as its own source context. No
        // bundle declared (@"": declared none), no size/SHA
        // to verify against. The non-bindable source key
        // stops the manager deriving the link itself as a
        // source identity in the archive index. Source
        // context is the policy-RESOLVED URL (public http
        // already upgraded), so the http and https spellings
        // of one link share a single archive slot; LAN http
        // resolves to itself and is unaffected.
        request = [LCUpdaterAppDownloadRequest
            requestWithAppName:appName
              bundleIdentifier:nil
                       version:version.version
                     remoteURL:policy.resolvedURL
                     sourceURL:policy.resolvedURL
                sourceIsGitHub:NO
                  expectedSize:nil
                expectedSHA256:nil];
        request.sourceName = state.directURL.host;
        request.sourceKey = LCUpdaterDirectIPASourceKey;
        request.declaredBundleIdentifier = @"";
    } else if (policy.allowed) {
        request = LCUpdaterDownloadRequestForVersion(
            appName, bundleIdentifier, version);
    }
    if (!policy.allowed || !request) {
        LCLogWarn(@"Install rejected by download policy: %@ %@ (%@, %@)",
                     appName ?: @"", toVersion ?: @"",
                     policy.reason ?: @"missing",
                     LCUpdaterDiagnosticSourceOrigin(version.downloadURL));
        failWithTitle(LCLocalized(@"Download unavailable"),
                      state.localImport
                          ? LCLocalized(@"This file is not a supported IPA file.")
                          : state.directLink
                          ? LCLocalized(@"This link is not a supported IPA download link.")
                          : LCLocalized(@"This download link is not supported, so the download did not start. Check the source and try again."));
        return;
    }
    // Persisted background-outcome facts. Direct link: actual
    // identity + the direct-link marker in the sourceKey slot
    // (the record whitelist keeps no other marker field), no
    // declared/asset facts — reconstruction must not fill
    // alias facts from the placeholder archive index.
    NSDictionary *(^outcomeRecord)(NSString *) =
        ^NSDictionary *(NSString *path) {
        if (state.directLink) {
            return @{@"archivePath": path ?: @"",
                     @"backupPath": state.backupPath ?: @"",
                     @"backupDesignation":
                         state.backupDesignation ?: @"",
                     @"sourceKey": state.localImport
                         ? LCUpdaterLocalImportSourceKey
                         : LCUpdaterDirectIPASourceKey,
                     @"actualVersion": state.actualVersion ?: @"",
                     @"actualBuild":
                         state.actualBuildVersion ?: @"",
                     @"fromVersion": state.fromVersion ?: @"",
                     @"fromBuild": state.fromBuildVersion ?: @"",
                     @"strictIdentity": @NO};
        }
        return @{@"archivePath": path ?: @"",
                 @"backupPath": state.backupPath ?: @"",
                 @"backupDesignation":
                     state.backupDesignation ?: @"",
                 @"sourceKey":
                     LCUpdaterFallbackSourceKeyForVersion(version),
                 @"declaredVersion": version.version ?: @"",
                 @"declaredBuild": version.buildVersion ?: @"",
                 @"actualVersion": state.actualVersion ?: @"",
                 @"actualBuild": state.actualBuildVersion ?: @"",
                 @"assetKey":
                     LCUpdaterAliasAssetKeyForVersion(version, policy)
                         ?: @"",
                 @"fromVersion": fromVersion ?: @"",
                 @"fromBuild": state.fromBuildVersion ?: @"",
                 @"strictIdentity": @(strictIdentity())};
    };
    // The download-then-install flow, shared by the fresh-download path
    // and the archived-verify-failure path (S1: a corrupt archive is
    // deleted and re-downloaded instead of installed).
    void (^startDownload)(void) = ^{
        UIViewController *controller =
            weakHost ?: LCUpdaterHostTopViewController();
        if (!controller && !state.backgrounded) {
            endFlow();
            LCUpdaterReleaseFlowBackup(state);
            return;
        }
        __block LCUpdaterDownloadProgressViewController *progressAlert = nil;
        [manager downloadAppAsync:request onStarted:^(LCUpdaterAppDownload *download) {
            if (!state.backgrounded && controller) {
                progressAlert = LCUpdaterPresentDownloadProgressAlert(controller, download);
                if (download.state == LCUpdaterAppDownloadStateFinished ||
                    download.state == LCUpdaterAppDownloadStateFailed ||
                    download.state == LCUpdaterAppDownloadStateCancelled) {
                    // Already terminal (cached/fast failure):
                    // completion is queued on main and dismisses,
                    // but the card must not present/retry after it.
                    [progressAlert markFinished];
                }
            }
            progressAlert.onBackground = ^{
                state.backgrounded = YES;
                // Permission only on this opt-in tap, and only when
                // undetermined (follow-alert pattern); denied still
                // backgrounds — Downloads/confirm remain in-app.
                LCUpdaterUpdateNotificationAuthorization(
                    ^(__unused BOOL authorized, BOOL determined) {
                    if (!determined) {
                        LCUpdaterRequestUpdateNotificationPermission(
                            ^(__unused BOOL granted) {});
                    }
                });
            };
            // Pause/Cancel abandons this flow now (a paused download's
            // completion may not fire until a later resume): release
            // the guard so the app can be tapped again.
            void (^originalPause)(void) = progressAlert.onPause;
            progressAlert.onPause = ^{
                endFlow();
                LCUpdaterReleaseFlowBackup(state);
                if (originalPause) { originalPause(); }
            };
            void (^originalCancel)(void) = progressAlert.onCancel;
            progressAlert.onCancel = ^{
                endFlow();
                LCUpdaterReleaseFlowBackup(state);
                if (originalCancel) { originalCancel(); }
            };
        } completion:^(LCUpdaterAppDownload *finished, NSURL *fileURL, NSError *error) {
            // The completion fires exactly once. Only a user Pause/
            // Cancel abandons the install step (the archive stays on
            // the Downloads page); an alert that never presented
            // (host was busy) must still reach the confirm below.
            LCUpdaterDownloadProgressViewController *alert = progressAlert;
            // Invalidate first: a pending host-busy retry must not
            // present this card now that the download is done.
            [alert markFinished];
            if (LCUpdaterDownloadProgressAlertUserDismissed(alert)) {
                endFlow();
                LCUpdaterReleaseFlowBackup(state);
                return;
            }
            if (error) {
                if (error.code == -999 && [error.domain isEqualToString:@"LCAppUpdater.AppDownloads"]) {
                    // Cancelled (e.g. from Downloads): dismiss the
                    // card instead of stranding it, say nothing
                    // (N7: domain-checked).
                    endFlow();
                    LCUpdaterReleaseFlowBackup(state);
                    LCUpdaterDismissWaitingAlert(alert, nil);
                    return;
                }
                // Not the user's cancel: try a fallback source
                // before showing any error (failWithTitle presents
                // only once fallback is exhausted).
                LCUpdaterDismissWaitingAlert(alert, ^{
                    failWithTitle(LCLocalized(@"Download Failed"),
                                  LCUpdaterLocalizedErrorMessage(error));
                });
                return;
            }
            if (!fileURL) {
                LCUpdaterDismissWaitingAlert(alert, ^{
                    failWithTitle(nil, nil);
                });
                return;
            }
            [manager verifyArchiveForRequest:request filePath:fileURL.path completion:^(BOOL valid, __unused BOOL provenanceMiss) {
                if (!valid) {
                    // Content from this source does not match its
                    // listing; another source may serve the real
                    // file, so this is a fallback-eligible failure.
                    LCUpdaterDismissWaitingAlert(alert, ^{
                        failWithTitle(LCLocalized(@"Download Failed"),
                                      state.directLink
                                          ? LCLocalized(@"The downloaded file is not a readable IPA. It was not handed to LiveContainer.")
                                          : LCLocalized(@"The downloaded content does not match its source. It was not handed to LiveContainer."));
                    });
                    return;
                }
                // "Download complete" toast likewise waits
                // for the identity verdict below: a blocked
                // verdict notifies failure and must not be
                // preceded by a success toast.
                // Hui 2026-12-17: confirm after the download, right
                // before the jump to LiveContainer's install flow.
                // Cancel keeps the downloaded archive (Downloads page)
                // and does not jump. This replaces the old
                // pre-download confirm, so there is exactly one.
                // The flow stays open until identity is checked:
                // a readable mismatch warns on the confirm card
                // below (expected vs actual), never hard-rejects.
                // Actual internal version/build, filled in by
                // the identity read below before any handoff:
                // the badge poll waits for these, not the
                // declared tag (#32).
                __block NSString *actualVersion = nil;
                __block NSString *actualBuild = nil;
                void (^handoff)(NSString *) =
                    ^(NSString *actualBundleIdentifier) {
                    if (state.confirmAnswered) { return; }
                    state.confirmAnswered = YES;
                    NSString *handoffBundle =
                        actualBundleIdentifier.length
                            ? actualBundleIdentifier
                            : (state.directLink
                                   ? state.actualBundleIdentifier
                                   : (LCSafeString(
                                          finished.bundleIdentifier)
                                          ?: bundleIdentifier));
                    state.backupHandedOff = YES;
                    // Direct link hands off the ACTUAL version
                    // with no source/asset key: no alias, and
                    // the placeholder stays in the slot only.
                    [manager beginInstallHandoffForPath:fileURL.path
                                       bundleIdentifier:handoffBundle
                                          targetVersion:state.directLink
                                              ? state.actualVersion
                                              : version.version
                                            targetBuild:state.directLink
                                              ? state.actualBuildVersion
                                              : version.buildVersion
                                              sourceKey:state.directLink
                                                  ? nil
                                                  : LCUpdaterFallbackSourceKeyForVersion(version)
                                               assetKey:state.directLink
                                                  ? nil
                                                  : LCUpdaterAliasAssetKeyForVersion(version, policy)
                                             backupPath:state.backupPath
                                      backupDesignation:state.backupDesignation];
                    LCLogInfo(@"Install handoff (downloaded): %@ %@ -> %@",
                                 state.directLink
                                     ? (state.actualAppName ?: appName)
                                     : finished.appName,
                                 state.directLink
                                     ? state.actualVersion
                                     : finished.version,
                                 fileURL.lastPathComponent);
                    NSString *pollVersion = nil;
                    NSString *pollBuild = nil;
                    LCUpdaterBadgePollTargetIdentity(
                        actualVersion, actualBuild,
                        state.directLink ? state.actualVersion
                                         : version.version,
                        state.directLink
                            ? state.actualBuildVersion
                            : version.buildVersion,
                        &pollVersion, &pollBuild);
                    // Fresh host at confirm time: the page that
                    // started the download may be gone after
                    // backgrounding (Install then did nothing).
                    LCDismissAndInstall(
                        LCUpdaterHostTopViewController() ?: weakHost,
                        fileURL, handoffBundle,
                        pollVersion, pollBuild);
                };
                void (^presentConfirm)(void) = ^{
                    // Queued presentation: host may be gone or
                    // another card up when a background download
                    // finishes; the confirm waits (re-resolving
                    // the top host) instead of being dropped.
                    // Re-read the installed version now: this
                    // presentation may be up to 24h after the
                    // flow captured fromVersion (#32). Await
                    // a fresh archive list (no synchronous
                    // scan), re-check off-main, present on
                    // main.
                    [manager refreshArchivedIPAsCacheWithCompletion:^(
                        NSArray<LCUpdaterArchivedIPA *> *archives) {
                    dispatch_async(dispatch_get_global_queue(
                                       QOS_CLASS_USER_INITIATED, 0), ^{
                        LCUpdaterRefreshFlowInstalledState(
                            state, state.bundleIdentifier,
                            actualVersion, actualBuild,
                            fileURL.path, archives);
                        dispatch_async(
                            dispatch_get_main_queue(), ^{
                    LCUpdaterConfirmInstallQueued(
                        LCUpdaterHostTopViewController() ?: weakHost,
                        YES,
                        state.directLink
                            ? (state.actualAppName ?: appName)
                            : appName,
                        state.fromVersion,
                        state.directLink ? state.actualVersion
                                         : toVersion,
                        state.directLink ? nil : version,
                        state.directLink
                            ? LCUpdaterDirectLinkDisplayIdentity(
                                  state.directURL)
                            : sourceIdentity,
                        confirmTitle, iconURL, iconImage, fileURL.path,
                        state.directLink ? nil : bundleIdentifier,
                        state.backupStatus, state.backupStatusWarning,
                        state.directLink ? nil : version.version,
                        state.directLink ? nil : version.buildVersion,
                        state.directLink ? nil : version.size,
                        state.directLink ? NO : strictIdentity(),
                                    state.fromBuildVersion, nil,
                                            ^(NSString *actualBundleIdentifier) {
                                                handoff(actualBundleIdentifier);
                                            }, ^{
                        LCUpdaterReleaseFlowBackup(state);
                    });
                        });
                    });
                    }];
                };
                LCUpdaterDismissWaitingAlert(alert, ^{
                    dispatch_async(dispatch_get_global_queue(
                                       QOS_CLASS_USER_INITIATED, 0), ^{
                        LCUpdaterIPAInfo *info =
                            LCUpdaterReadIPAInfo(fileURL.path);
                        // Await a fresh archive list, then
                        // apply backup designation off-main
                        // (prepare still blocks on the manager
                        // queue; never on main), exact
                        // semantics, main reads settled state.
                        [manager refreshArchivedIPAsCacheWithCompletion:^(
                            NSArray<LCUpdaterArchivedIPA *> *archives) {
                        dispatch_async(dispatch_get_global_queue(
                                           QOS_CLASS_USER_INITIATED, 0), ^{
                        if (state.directLink) {
                            LCUpdaterApplyDirectActualIdentity(
                                state, info);
                        }
                        LCUpdaterApplyPostDownloadBackup(
                            state, info, state.bundleIdentifier,
                            fileURL.path, archives);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            actualVersion = info.version;
                            actualBuild = info.buildVersion;
                            state.actualVersion = info.version;
                            state.actualBuildVersion =
                                info.buildVersion;
                            if (state.directLink &&
                                !LCUpdaterDirectIPAActualIdentityReadable(
                                    info.bundleIdentifier,
                                    info.version)) {
                                // Nothing was declared, so an
                                // unreadable IPA proves
                                // nothing: refuse, never
                                // confirm a placeholder. The
                                // archive stays in Downloads.
                                failWithTitle(
                                    LCLocalized(@"Download Failed"),
                                    LCLocalized(@"The downloaded file is not a readable IPA. It was not handed to LiveContainer."));
                                return;
                            }
                            LCUpdaterIPAIdentityVerdict verdict =
                                state.directLink
                                    ? LCUpdaterIPAIdentityCheckWithInstalled(
                                          info, nil, nil, nil, NO,
                                          state.fromVersion,
                                          state.fromBuildVersion)
                                    : LCUpdaterIPAIdentityCheckWithInstalled(
                                          info, bundleIdentifier,
                                          version.version,
                                          version.buildVersion,
                                          strictIdentity(),
                                          fromVersion,
                                          state.fromBuildVersion);
                            BOOL sizeMismatch = !state.directLink &&
                                info &&
                                LCUpdaterDeclaredSizeMismatch(
                                    LCUpdaterNormalizedDeclaredSize(version.size),
                                    info.fileSize);
                            if (verdict !=
                                    LCUpdaterIPAIdentityBlocked) {
                                LCUpdaterShowToastGlobal(
                                    LCLocalized(@"Download complete"),
                                    LCUpdaterToastStyleSuccess);
                            }
                            endFlow();
                            // No-confirmation path: a clean IPA
                            // hands off directly; any mismatch
                            // (bundle/version/size, or a strict
                            // block) presents the confirm card
                            // instead of silently allowing or
                            // blocking, so the user sees the
                            // actual bundle ID that would install.
                            // A backgrounded download always
                            // confirms, even when clean: the
                            // handoff must wait for the
                            // notification tap, not jump
                            // LiveContainer's install flow while
                            // the user is elsewhere.
                            if (!requiresConfirmation &&
                                !state.backgrounded &&
                                verdict == LCUpdaterIPAIdentityOK &&
                                !sizeMismatch) {
                                handoff(info.bundleIdentifier);
                                return;
                            }
                            if (verdict != LCUpdaterIPAIdentityOK ||
                                sizeMismatch) {
                                LCLogWarn(@"Install identity/size mismatch for %@, presenting confirm",
                                             bundleIdentifier ?: @"");
                            }
                            // Backgrounded: park the confirm
                            // behind the completion notification
                            // (tap presents it fresh; foreground
                            // banner tap likewise). A blocked
                            // identity notifies as failure, not
                            // "ready to install".
                            BOOL blocked =
                                verdict == LCUpdaterIPAIdentityBlocked;
                            LCUpdaterGateDownloadOutcome(
                                state.backgrounded,
                                state.directLink
                                    ? (state.actualAppName ?: appName)
                                    : appName,
                                state.directLink
                                    ? state.actualVersion : toVersion,
                                state.directLink
                                    ? state.actualBundleIdentifier
                                    : bundleIdentifier,
                                !blocked,
                                blocked ? LCLocalized(@"Install is blocked because this IPA does not match the listing.") : nil,
                                outcomeRecord(fileURL.path),
                                presentConfirm, ^{
                                LCUpdaterReleaseFlowBackup(state);
                            });
                        });
                        });
                        }];
                    });
                });
            }];
        }];
    };
    [manager lookupReusableArchiveForRequest:request completion:^(NSURL *archived, __unused BOOL contentConflict, __unused NSError *lookupError) {
        // Actual internal version/build from the identity
        // read in proceed below, for the badge poll target.
        __block NSString *actualVersion = nil;
        __block NSString *actualBuild = nil;
        void (^installArchived)(NSString *) =
            ^(NSString *actualBundleIdentifier) {
            if (state.confirmAnswered) { return; }
            state.confirmAnswered = YES;
            NSString *handoffBundle =
                actualBundleIdentifier.length
                    ? actualBundleIdentifier
                    : (state.directLink
                           ? state.actualBundleIdentifier
                           : bundleIdentifier);
            state.backupHandedOff = YES;
            [manager beginInstallHandoffForPath:archived.path
                               bundleIdentifier:handoffBundle
                                  targetVersion:state.directLink
                                      ? state.actualVersion
                                      : version.version
                                    targetBuild:state.directLink
                                      ? state.actualBuildVersion
                                      : version.buildVersion
                                      sourceKey:state.directLink
                                          ? nil
                                          : LCUpdaterFallbackSourceKeyForVersion(version)
                                       assetKey:state.directLink
                                          ? nil
                                          : LCUpdaterAliasAssetKeyForVersion(version, policy)
                                     backupPath:state.backupPath
                              backupDesignation:state.backupDesignation];
            LCLogInfo(@"Install handoff (archived): %@ %@ -> %@",
                         state.directLink
                             ? (state.actualAppName ?: appName)
                             : appName,
                         state.directLink ? state.actualVersion
                                          : toVersion,
                         archived.lastPathComponent);
            NSString *pollVersion = nil;
            NSString *pollBuild = nil;
            LCUpdaterBadgePollTargetIdentity(
                actualVersion, actualBuild,
                state.directLink ? state.actualVersion
                                 : version.version,
                state.directLink ? state.actualBuildVersion
                                 : version.buildVersion,
                &pollVersion, &pollBuild);
            // Like every other handoff path: a gone weak host
            // must not strand the recorded handoff with no
            // install — fresh top host, and LCDismissAndInstall
            // itself triggers directly when even that is nil.
            LCDismissAndInstall(
                LCUpdaterHostTopViewController() ?: weakHost,
                archived, handoffBundle,
                pollVersion, pollBuild);
        };
        void (^presentArchivedConfirm)(void) = ^{
            // Re-read the installed version at presentation
            // (background outcome may be up to 24h old, #32).
            // Await fresh archives, re-check off-main,
            // present on main.
            [manager refreshArchivedIPAsCacheWithCompletion:^(
                NSArray<LCUpdaterArchivedIPA *> *archives) {
            dispatch_async(dispatch_get_global_queue(
                               QOS_CLASS_USER_INITIATED, 0), ^{
                LCUpdaterRefreshFlowInstalledState(
                    state, state.bundleIdentifier,
                    actualVersion, actualBuild, archived.path,
                    archives);
                dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterConfirmInstallQueued(
                LCUpdaterHostTopViewController() ?: weakHost,
                YES,
                state.directLink ? (state.actualAppName ?: appName)
                                 : appName,
                state.fromVersion,
                state.directLink ? state.actualVersion : toVersion,
                state.directLink ? nil : version,
                state.directLink
                    ? LCUpdaterDirectLinkDisplayIdentity(
                          state.directURL)
                    : sourceIdentity,
                confirmTitle, iconURL, iconImage, archived.path,
                state.directLink ? nil : bundleIdentifier,
                state.backupStatus, state.backupStatusWarning,
                state.directLink ? nil : version.version,
                state.directLink ? nil : version.buildVersion,
                state.directLink ? nil : version.size,
                state.directLink ? NO : strictIdentity(),
                                    state.fromBuildVersion, nil,
                                    ^(NSString *actualBundleIdentifier) {
                                        installArchived(actualBundleIdentifier);
                                    }, ^{
                LCUpdaterReleaseFlowBackup(state);
            });
                });
            });
            }];
        };
        void (^proceed)(void) = ^{
            if (!archived) {
                startDownload();
                return;
            }
            [manager verifyArchiveForRequest:request filePath:archived.path completion:^(BOOL valid, BOOL provenanceMiss) {
                if (valid) {
                    // Identity first, flow still open: a readable
                    // mismatch keeps the archive and warns at
                    // confirm (expected vs actual).
                    dispatch_async(dispatch_get_global_queue(
                                       QOS_CLASS_USER_INITIATED, 0), ^{
                        LCUpdaterIPAInfo *info =
                            LCUpdaterReadIPAInfo(archived.path);
                        // Await fresh archives, apply backup
                        // designation off-main, main reads
                        // settled state (as downloaded path).
                        [manager refreshArchivedIPAsCacheWithCompletion:^(
                            NSArray<LCUpdaterArchivedIPA *> *archives) {
                        dispatch_async(dispatch_get_global_queue(
                                           QOS_CLASS_USER_INITIATED, 0), ^{
                        if (state.directLink) {
                            LCUpdaterApplyDirectActualIdentity(
                                state, info);
                        }
                        LCUpdaterApplyPostDownloadBackup(
                            state, info, state.bundleIdentifier,
                            archived.path, archives);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            actualVersion = info.version;
                            actualBuild = info.buildVersion;
                            state.actualVersion = info.version;
                            state.actualBuildVersion =
                                info.buildVersion;
                            if (state.directLink &&
                                !LCUpdaterDirectIPAActualIdentityReadable(
                                    info.bundleIdentifier,
                                    info.version)) {
                                failWithTitle(
                                    LCLocalized(@"Download Failed"),
                                    LCLocalized(@"The downloaded file is not a readable IPA. It was not handed to LiveContainer."));
                                return;
                            }
                            endFlow();
                            // Already downloaded: this confirm is
                            // the post-download one; cancel keeps
                            // the archive. No-confirmation installs
                            // hand off only when clean; any
                            // mismatch presents the confirm card.
                            if (requiresConfirmation ||
                                state.backgrounded) {
                                // Backgrounded fallback reuse must
                                // not bypass the notification gate.
                                LCUpdaterGateDownloadOutcome(
                                    state.backgrounded,
                                    state.directLink
                                        ? (state.actualAppName
                                               ?: appName)
                                        : appName,
                                    state.directLink
                                        ? state.actualVersion
                                        : toVersion,
                                    state.directLink
                                        ? state.actualBundleIdentifier
                                        : bundleIdentifier,
                                    YES, nil,
                                    outcomeRecord(archived.path),
                                    presentArchivedConfirm, ^{
                                    LCUpdaterReleaseFlowBackup(state);
                                });
                                return;
                            }
                            LCUpdaterIPAIdentityVerdict verdict =
                                state.directLink
                                    ? LCUpdaterIPAIdentityCheckWithInstalled(
                                          info, nil, nil, nil, NO,
                                          state.fromVersion,
                                          state.fromBuildVersion)
                                    : LCUpdaterIPAIdentityCheckWithInstalled(
                                          info, bundleIdentifier,
                                          version.version,
                                          version.buildVersion,
                                          strictIdentity(),
                                          fromVersion,
                                          state.fromBuildVersion);
                            BOOL sizeMismatch = !state.directLink &&
                                info &&
                                LCUpdaterDeclaredSizeMismatch(
                                    LCUpdaterNormalizedDeclaredSize(version.size),
                                    info.fileSize);
                            if (verdict == LCUpdaterIPAIdentityOK &&
                                !sizeMismatch) {
                                installArchived(info.bundleIdentifier);
                                return;
                            }
                            LCLogWarn(@"Install identity/size mismatch for %@, presenting confirm",
                                         bundleIdentifier ?: @"");
                            LCUpdaterGateDownloadOutcome(
                                state.backgrounded,
                                state.directLink
                                    ? (state.actualAppName ?: appName)
                                    : appName,
                                state.directLink
                                    ? state.actualVersion : toVersion,
                                state.directLink
                                    ? state.actualBundleIdentifier
                                    : bundleIdentifier,
                                YES, nil,
                                outcomeRecord(archived.path),
                                presentArchivedConfirm, ^{
                                LCUpdaterReleaseFlowBackup(state);
                            });
                        });
                        });
                        }];
                    });
                    return;
                }
                if (provenanceMiss) {
                    // Provenance never turns into deletion: leave the old
                    // tuple/provenance file untouched and fetch the exact
                    // request into its own origin-bound slot.
                    startDownload();
                    return;
                }
                LCLogWarn(@"Provenance-matched archive failed content verification, deleting and re-downloading: %@", archived.lastPathComponent);
                [manager deleteArchivedFileAtPath:archived.path completion:^(__unused NSError *deleteError) {
                    startDownload();
                }];
            }];
        };
        // No pre-download confirm anymore: fresh downloads start
        // immediately and confirm once downloaded (above); an
        // existing archive confirms in proceed. One confirm total.
        proceed();
    }];
}





/// Direct IPA link entry: download a pasted .ipa/.tipa (or
/// any http(s) link the archive gates accept) through the
/// shared download-then-install flow. The synthesized
/// version carries placeholder identity only (derived name/
/// version, link as its own source context); confirm,
/// handoff and notifications use the actual IPA identity,
/// and the handoff records no source alias.
void LCUpdaterPresentDirectIPADownload(UIViewController *host,
                                      NSURL *url) {
    if (!host || !url) {
        return;
    }
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterEvaluateDirectIPADownloadURL(url);
    if (!policy.allowed || !policy.resolvedURL) {
        LCLogWarn(@"Direct IPA link rejected (%@, %@)",
                     policy.reason ?: @"missing",
                     LCUpdaterDiagnosticSourceOrigin(url));
        LCUpdaterShowToastGlobal(
            LCLocalized(@"This link is not a supported IPA download link."),
            LCUpdaterToastStyleWarning);
        return;
    }
    NSString *appName = LCUpdaterDirectIPAAppNameForURL(url);
    NSString *placeholder =
        LCUpdaterDirectIPAPlaceholderVersionForURL(url);
    LCSourceVersion *version = [[LCSourceVersion alloc] init];
    version.version = placeholder;
    version.downloadURL = url;
    version.sourceURL = url;
    version.sourceName = url.host;
    version.sourceKey = LCUpdaterDirectIPASourceKey;
    version.declaredBundleIdentifier = @"";
    LCUpdaterDownloadFallbackState *state =
        [[LCUpdaterDownloadFallbackState alloc] init];
    state.directLink = YES;
    state.directURL = url;
    state.appName = appName;
    state.confirmTitle = LCLocalized(@"Install");
    state.requiresConfirmation = YES;
    state.originalVersion = placeholder;
    state.attemptVersion = version;
    state.attemptToVersion = placeholder;
    state.triedSourceKeys = [NSMutableSet set];
    state.triedDownloadKeys = [NSMutableSet set];
    // Duplicate guard keyed by the canonical resolved link
    // (credential query hashed, public http/https spellings
    // of one file dedupe); distinct links never collide on
    // an empty bundle/version pair.
    NSString *canonical =
        LCUpdaterCanonicalArchiveURLString(policy.resolvedURL)
            ?: policy.resolvedURL.absoluteString ?: @"";
    state.flowKey = [@"direct\n" stringByAppendingString:canonical];
    state.flowToken = [NSUUID UUID].UUIDString;
    NSMutableDictionary<NSString *, NSString *> *inFlight =
        LCUpdaterDownloadInstallInFlight();
    if (inFlight[state.flowKey]) {
        LCLogInfo(@"Direct IPA download already in flight: %@",
                     LCUpdaterDiagnosticSourceOrigin(url));
        LCUpdaterShowToastGlobal(
            LCLocalizedFormat(@"Downloading… %@", appName),
            LCUpdaterToastStyleInfo);
        return;
    }
    inFlight[state.flowKey] = state.flowToken;
    LCUpdaterDownloadThenInstallAttempt(host, state);
}

/// Paste-link card for the direct entry (Browse menu,
/// Installed +). Unified card dialog, URL keyboard, clipboard
/// prefill only when it already holds an IPA-looking link
/// (a copied source JSON / web page link is not prefilled;
/// short links without an extension still work pasted by
/// hand).
void LCUpdaterPresentDirectIPADownloadPrompt(
    UIViewController *host) {
    if (!host) {
        return;
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:
            LCLocalized(@"Download IPA from URL")
                         message:LCLocalized(
                             @"Paste a direct download link for an .ipa file.")
                  preferredStyle:UIAlertControllerStyleAlert];
    NSString *clipboard = [[UIPasteboard generalPasteboard].string
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSURL *clipboardURL = clipboard.length &&
            [clipboard rangeOfCharacterFromSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]]
                    .location == NSNotFound
        ? LCSafeURL(clipboard, nil) : nil;
    NSString *prefill =
        LCUpdaterDirectIPAURLLooksLikeIPA(clipboardURL) &&
                LCUpdaterEvaluateDirectIPADownloadURL(clipboardURL)
                    .allowed
            ? clipboard : nil;
    [alert addTextFieldWithConfigurationHandler:^(
        UITextField *textField) {
        textField.placeholder = @"https://…/App.ipa";
        textField.text = prefill;
        textField.keyboardType = UIKeyboardTypeURL;
        textField.autocapitalizationType =
            UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode =
            UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel handler:nil]];
    __weak UIViewController *weakHost = host;
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Download")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        NSString *text = [alert.textFields.firstObject.text
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = LCSafeURL(text, nil);
        // Host may have been released while the card was up
        // (page rebuilt / tab recycled): fall back to the
        // current top host instead of silently dropping the
        // tap, and say so when there is no host at all.
        UIViewController *controller =
            weakHost ?: LCUpdaterHostTopViewController();
        if (!controller) {
            LCUpdaterShowToastGlobal(
                LCLocalized(@"The page closed before the download could start. Paste the link again."),
                LCUpdaterToastStyleWarning);
            return;
        }
        if (!url) {
            LCUpdaterShowToastOnController(
                controller, LCLocalized(@"That is not a valid URL."),
                LCUpdaterToastStyleWarning);
            return;
        }
        if (!LCUpdaterEvaluateDirectIPADownloadURL(url).allowed) {
            LCUpdaterShowToastOnController(
                controller,
                LCLocalized(@"This link is not a supported IPA download link."),
                LCUpdaterToastStyleWarning);
            return;
        }
        LCUpdaterPresentDirectIPADownload(controller, url);
    }]];
    LCUpdaterPresentFromHost(host, alert);
}

/// Local-file import flow start: hash the picked copy off
/// main (the archive slot keys on content, so the same
/// file re-imported reuses its slot instead of piling up
/// copies), then run the shared undeclared-identity flow.
/// A non-IPA pick, an unreadable/vanished copy, or a hash
/// failure stops here with a toast — nothing is archived.
static void LCUpdaterStartLocalIPAImport(
    UIViewController *host, NSURL *fileURL) {
    __weak UIViewController *weakHost = host;
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *sha256 = fileURL.isFileURL
            ? LCSHA256HexOfFileAtPath(fileURL.path) : nil;
        NSURL *identityURL = LCUpdaterLocalImportIdentityURL(
            fileURL.lastPathComponent, sha256);
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *controller =
                weakHost ?: LCUpdaterHostTopViewController();
            if (!identityURL || !sha256.length) {
                LCLogWarn(@"Local IPA import rejected: %@",
                             fileURL.lastPathComponent ?: @"");
                LCUpdaterShowToastGlobal(
                    LCLocalized(@"This file is not a supported IPA file."),
                    LCUpdaterToastStyleWarning);
                return;
            }
            if (!controller) {
                LCUpdaterShowToastGlobal(
                    LCLocalized(@"The page closed before the import could start. Pick the file again."),
                    LCUpdaterToastStyleWarning);
                return;
            }
            NSString *appName =
                LCUpdaterDirectIPAAppNameForURL(fileURL);
            NSString *placeholder =
                LCUpdaterDirectIPAPlaceholderVersionForURLWithFallback(
                    fileURL, @"local");
            LCSourceVersion *version =
                [[LCSourceVersion alloc] init];
            version.version = placeholder;
            version.downloadURL = fileURL;
            version.sourceURL = identityURL;
            version.sourceName = LCLocalized(@"Local File");
            version.sourceKey = LCUpdaterLocalImportSourceKey;
            version.declaredBundleIdentifier = @"";
            LCUpdaterDownloadFallbackState *state =
                [[LCUpdaterDownloadFallbackState alloc] init];
            state.directLink = YES;
            state.localImport = YES;
            state.directURL = fileURL;
            state.localIdentityURL = identityURL;
            state.localSHA256 = sha256;
            state.appName = appName;
            state.confirmTitle = LCLocalized(@"Install");
            state.requiresConfirmation = YES;
            state.originalVersion = placeholder;
            state.attemptVersion = version;
            state.attemptToVersion = placeholder;
            state.triedSourceKeys = [NSMutableSet set];
            state.triedDownloadKeys = [NSMutableSet set];
            // Duplicate guard keyed by content identity:
            // picking the same file twice attaches to the
            // one in-flight import.
            state.flowKey = [@"local\n"
                stringByAppendingString:sha256];
            state.flowToken = [NSUUID UUID].UUIDString;
            NSMutableDictionary<NSString *, NSString *> *inFlight =
                LCUpdaterDownloadInstallInFlight();
            if (inFlight[state.flowKey]) {
                LCUpdaterShowToastGlobal(
                    LCLocalizedFormat(@"Importing… %@", appName),
                    LCUpdaterToastStyleInfo);
                return;
            }
            inFlight[state.flowKey] = state.flowToken;
            LCUpdaterDownloadThenInstallAttempt(controller, state);
        });
    });
}

/// Picker delegate for the local import entry. Retained by
/// the static set until pick/cancel; the host is weak (the
/// flow re-resolves the top host if the page went away).
@interface LCUpdaterLocalIPAImportPickerDelegate
    : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, weak) UIViewController *host;
@end

static NSMutableSet *LCUpdaterLocalImportDelegates(void) {
    static NSMutableSet *delegates;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        delegates = [NSMutableSet set];
    });
    return delegates;
}

@implementation LCUpdaterLocalIPAImportPickerDelegate
- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    [LCUpdaterLocalImportDelegates() removeObject:self];
    NSURL *url = urls.firstObject;
    if (url) {
        LCUpdaterStartLocalIPAImport(
            self.host ?: LCUpdaterHostTopViewController(), url);
    }
}
- (void)documentPickerWasCancelled:
    (UIDocumentPickerViewController *)controller {
    [LCUpdaterLocalImportDelegates() removeObject:self];
}
@end

/// Local-file IPA import entry (Browse/Installed + menus).
/// One file, copied in by the picker (asCopy), so no
/// security-scoped access bookkeeping; the copy is hashed
/// and archived through the shared flow.
void LCUpdaterPresentLocalIPAImport(UIViewController *host) {
    if (!host) {
        return;
    }
    NSMutableArray<UTType *> *types = [NSMutableArray array];
    for (NSString *extension in @[@"ipa", @"tipa"]) {
        UTType *type =
            [UTType typeWithFilenameExtension:extension];
        if (type) {
            [types addObject:type];
        }
    }
    if (!types.count) {
        [types addObject:UTTypeData];
    }
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:types asCopy:YES];
    picker.allowsMultipleSelection = NO;
    LCUpdaterLocalIPAImportPickerDelegate *delegate =
        [[LCUpdaterLocalIPAImportPickerDelegate alloc] init];
    delegate.host = host;
    picker.delegate = delegate;
    [LCUpdaterLocalImportDelegates() addObject:delegate];
    LCUpdaterPresentFromHost(host, picker);
}

/// Translation target follows the UI language: Chinese UI gets
/// Simplified Chinese, English UI gets English.
NSString *LCUpdaterTranslationTargetLanguage(void) {
    return LCUpdaterUsesEnglish() ? @"English" : @"Simplified Chinese";
}

/// Push translation settings for a MANUAL translate tap with no
/// key configured. Deduped: a double tap (or two entry points
/// racing) must not stack settings pages, and a stale handler
/// whose host already left the window must not push at all.
/// Auto-translate never calls this — it stays silent with no key.
static void LCUpdaterPushTranslationSettings(UIViewController *host) {
    UINavigationController *nav = host.navigationController;
    if (!nav || !host.view.window ||
        [nav.topViewController
            isKindOfClass:[LCUpdaterTranslationSettingsViewController class]]) {
        return;
    }
    LCUpdaterTranslationSettingsViewController *settings =
        [[LCUpdaterTranslationSettingsViewController alloc]
            initWithStyle:UITableViewStyleGrouped];
    [nav pushViewController:settings animated:YES];
}

/// Auto/manual translation state for an app's description + subtitle
/// (tagline), shared by the detail page and the Manage page. Same
/// rules as release-notes translation: with an API key configured
/// and the text's language differing from the UI, it translates on
/// its own; the toggle row switches Original/Translate; with no key
/// the toggle opens translation settings; same-language text shows
/// no toggle at all. Description and subtitle translate together so
/// the header tagline and the Description section never disagree.

@implementation LCUpdaterDescriptionTranslator {
    NSString *_description;
    NSString *_subtitle;
    NSString *_translatedDescription;
    NSString *_translatedSubtitle;
    NSString *_language;
    BOOL _needsDescription;
    BOOL _needsSubtitle;
    BOOL _showing;
    BOOL _translating;
    BOOL _autoAttempted;
    NSDate *_autoRetryAfter;
    BOOL _incomplete;
    NSUInteger _generation;
    /// Auto-retry wakeup (queue-full / breaker rejection):
    /// the retry stamp alone never re-fired on a static page,
    /// so one coalesced dispatch_after wakeup re-runs
    /// auto-translate when the stamp expires. Token +
    /// generation checked: a source switch, cancel, or a
    /// superseding earlier wakeup drops the stale block.
    void (^_autoRetryReload)(void);
    NSDate *_autoRetryWakeupDate;
    NSUInteger _autoRetryWakeupToken;
    /// Config epoch/fingerprint the displayed translation
    /// and auto state belong to. Either moving (settings
    /// edit, key rotation, backup restore) clears the
    /// displayed translation, attempted flag and retry
    /// stamp/budget so the next sync re-autos under the
    /// new config — shared by the Versions description
    /// and the Manage page.
    uint64_t _configEpoch;
    NSString *_configFingerprint;
    /// Breaker auto-retries already armed for the current
    /// fingerprint + description/subtitle text, capped by
    /// LCUpdaterTranslationMaxBreakerAutoRetries; reset on
    /// success, text change, and config change.
    NSUInteger _breakerRetriesUsed;
    NSString *_breakerRetryKey;
    /// Raw inputs of the last setDescription:subtitle: that
    /// actually applied, for the identity fast path. Weak:
    /// retaining the unbounded original would defeat the
    /// bound below, and a deallocated original zeroes the
    /// pointer, so a recycled address can never alias it.
    /// Lengths ride along so an in-place mutation that
    /// changes length still misses the fast path.
    __weak NSString *_rawDescription;
    __weak NSString *_rawSubtitle;
    NSUInteger _rawDescriptionLength;
    NSUInteger _rawSubtitleLength;
}
/// Clear displayed translation + auto state (not the
/// originals/needs flags) and drop in-flight completions
/// via the generation.
- (void)clearTranslationStateForConfigChange {
    _translatedDescription = nil;
    _translatedSubtitle = nil;
    _showing = NO;
    _translating = NO;
    _autoAttempted = NO;
    _autoRetryAfter = nil;
    _incomplete = NO;
    _breakerRetriesUsed = 0;
    _breakerRetryKey = nil;
    _generation++;
    _autoRetryWakeupToken++;
    _autoRetryWakeupDate = nil;
    _autoRetryReload = nil;
}
/// Detect a config epoch/fingerprint change since capture.
/// On a change, clear as above so the next
/// autoTranslateWithReload re-autos under the new config
/// instead of showing the old provider/model's text or
/// staying burned by the old config's attempt. First call
/// only captures. Returns YES when state was cleared.
- (BOOL)syncConfigIfChanged {
    uint64_t epoch = LCUpdaterTranslationConfigEpoch();
    NSString *fingerprint =
        LCUpdaterTranslationConfigFingerprint();
    if (!_configFingerprint) {
        _configEpoch = epoch;
        _configFingerprint = fingerprint;
        return NO;
    }
    if (epoch == _configEpoch &&
        [fingerprint isEqualToString:_configFingerprint]) {
        return NO;
    }
    _configEpoch = epoch;
    _configFingerprint = fingerprint;
    [self clearTranslationStateForConfigChange];
    return YES;
}
- (void)setDescription:(NSString *)description
              subtitle:(NSString *)subtitle {
    NSString *language = LCUpdaterTranslationTargetLanguage();
    // Identity fast path: the same raw objects at the same
    // lengths under the same language bound to the same
    // strings as last time, so skip the bounded-prefix scans
    // and the full-text comparisons every header sync paid.
    // Config sync still runs, exactly as the same-text path
    // below does. (A same-length in-place mutation of a
    // mutable original would slip past; callers pass model
    // strings, which are never mutated in place.)
    if (_language && [_language isEqualToString:language] &&
        _rawDescription == description &&
        _rawSubtitle == subtitle &&
        _rawDescriptionLength == description.length &&
        _rawSubtitleLength == subtitle.length) {
        [self syncConfigIfChanged];
        return;
    }
    // Bound what is retained / sent for translation (#38):
    // source metadata can carry an unbounded description, and
    // every header sync copied + language-scanned + chunked
    // it whole. The bound matches the Description section's
    // own render cap, so display is unchanged; the subtitle
    // bound matches its translation-input cap. Compare the
    // bounded forms so an over-cap original does not look
    // "changed" on every sync and reset the translation.
    NSString *boundedDescription = LCUpdaterBoundedTextPrefix(
        description, 30000, 20000, @"…", NULL);
    NSString *boundedSubtitle = LCUpdaterBoundedTextPrefix(
        subtitle, 2000, 1600, @"…", NULL);
    BOOL same = (_description == boundedDescription ||
                 [_description isEqualToString:
                     boundedDescription ?: @""]) &&
                (_subtitle == boundedSubtitle ||
                 [_subtitle isEqualToString:
                     boundedSubtitle ?: @""]) &&
                [_language isEqualToString:language];
    // Record the raw identity either way: the next sync
    // with these exact objects takes the fast path above.
    _rawDescription = description;
    _rawSubtitle = subtitle;
    _rawDescriptionLength = description.length;
    _rawSubtitleLength = subtitle.length;
    if (same && _language) {
        // Same originals, but the config may have moved
        // (returning from translation settings): clear the
        // old config's displayed translation / attempt /
        // retry state so the caller's auto-translate
        // re-runs under the new config.
        [self syncConfigIfChanged];
        return;
    }
    _description = [boundedDescription copy];
    _subtitle = [boundedSubtitle copy];
    _language = language;
    _configEpoch = LCUpdaterTranslationConfigEpoch();
    _configFingerprint =
        LCUpdaterTranslationConfigFingerprint();
    [self clearTranslationStateForConfigChange];
    _needsDescription = _description.length &&
        LCUpdaterTextNeedsTranslation(_description, language);
    _needsSubtitle = _subtitle.length &&
        LCUpdaterTextNeedsTranslation(_subtitle, language);
}
- (NSString *)displayDescription {
    return LCUpdaterTranslationEnabled() && _showing &&
            _translatedDescription.length
        ? _translatedDescription : _description;
}
- (NSString *)displaySubtitle {
    NSString *subtitle = LCUpdaterTranslationEnabled() && _showing &&
            _translatedSubtitle.length
        ? _translatedSubtitle : _subtitle;
    // A subtitle is a tagline, but source metadata can carry a
    // whole paragraph (or a translation can expand one): cap
    // the DISPLAY at ~300 chars so the header cannot grow
    // unboundedly / re-layout in a storm (#38). The full text
    // stays in the Description section.
    return LCUpdaterBoundedTextPrefix(subtitle, 300, 240, @"…", NULL);
}
- (BOOL)hasTranslation {
    return _translatedDescription.length || _translatedSubtitle.length;
}
- (BOOL)showsToggle {
    return LCUpdaterTranslationEnabled() &&
        (_needsDescription || _needsSubtitle ||
         _showing || _translating);
}
- (NSString *)toggleTitle {
    if (_translating) {
        return LCLocalized(@"Translating…");
    }
    return _showing ? LCLocalized(@"Original")
                    : LCLocalized(@"Translate");
}
/// Schedule the single auto-retry wakeup for the current
/// retry stamp, remembering the latest reload block. A wakeup
/// already pending at or before the stamp coalesces (it
/// re-checks on fire); an earlier stamp supersedes a later
/// wakeup via the token.
- (void)scheduleAutoRetryWakeupWithReload:
        (void (^ _Nullable)(void))reload {
    if (reload) {
        _autoRetryReload = [reload copy];
    }
    NSDate *retryAfter = _autoRetryAfter;
    if (!retryAfter ||
        [[NSDate date] compare:retryAfter] !=
            NSOrderedAscending) {
        return;
    }
    if (_autoRetryWakeupDate &&
        [_autoRetryWakeupDate compare:retryAfter] !=
            NSOrderedDescending) {
        return;
    }
    NSUInteger token = ++_autoRetryWakeupToken;
    NSUInteger generation = _generation;
    _autoRetryWakeupDate = retryAfter;
    NSTimeInterval delay =
        [retryAfter timeIntervalSinceNow] + 0.05;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
        LCUpdaterDescriptionTranslator *translator = weakSelf;
        if (!translator ||
            translator->_autoRetryWakeupToken != token ||
            translator->_generation != generation) {
            return;
        }
        translator->_autoRetryWakeupDate = nil;
        // Config moved while the wakeup slept: sync clears
        // the stale stamp/budget/displayed state (and the
        // stored reload), then auto-translate re-runs under
        // the new config with the captured reload.
        void (^reload)(void) = translator->_autoRetryReload;
        [translator syncConfigIfChanged];
        [translator autoTranslateWithReload:reload];
    });
}
- (void)startFromHost:(UIViewController * _Nullable)host
               manual:(BOOL)manual
               reload:(void (^)(void))reload {
    if (_translating || (!_needsDescription && !_needsSubtitle)) {
        return;
    }
    _translating = YES;
    // Weak host: the completion chain must not retain the page
    // (and its whole table) until a slow request lands; a popped
    // page drops the manual alert via the visible-top check.
    __weak UIViewController *weakHost = host;
    // Never reload synchronously: auto-translate starts from
    // viewDidLoad/viewWillAppear/viewDidLayoutSubviews (via
    // reloadAppHeader), and the reload block rebuilds the header
    // and calls reloadData. Doing that nested inside layout /
    // page-load re-enters UIKit table updates and crashes on
    // device (#38). Defer to the next main-queue turn.
    if (reload) {
        dispatch_async(dispatch_get_main_queue(), reload);
    }
    NSUInteger generation = _generation;
    NSString *language = _language;
    // Retry budget identity for this attempt: config
    // fingerprint + description/subtitle text (length-
    // prefixed join so field boundaries cannot collide).
    // A different key than the stored one (text or config
    // changed without a clear) starts a fresh count.
    NSString *retryText = [NSString stringWithFormat:
        @"%lu:%@%lu:%@",
        (unsigned long)(_description.length),
        _description ?: @"",
        (unsigned long)(_subtitle.length),
        _subtitle ?: @""];
    NSString *retryKey = LCUpdaterTranslationAutoRetryKey(
        LCUpdaterTranslationConfigFingerprint(), retryText);
    if (![retryKey isEqualToString:_breakerRetryKey ?: @""]) {
        _breakerRetryKey = retryKey;
        _breakerRetriesUsed = 0;
    }
    __block NSUInteger pending =
        (_needsDescription ? 1 : 0) + (_needsSubtitle ? 1 : 0);
    __block NSString *descriptionResult = nil;
    __block NSString *subtitleResult = nil;
    __block NSString *firstError = nil;
    __block BOOL finished = NO;
    __weak typeof(self) weakSelf = self;
    void (^finishOne)(void) = ^{
        LCUpdaterDescriptionTranslator *translator = weakSelf;
        if (!translator || translator->_generation != generation ||
            finished) {
            return;
        }
        if ([translator syncConfigIfChanged]) {
            // Config moved mid-flight: drop the old
            // config's result/error (state already cleared
            // by the sync), reload originals, and re-auto
            // under the new config. No failure alert for a
            // change the user just made.
            finished = YES;
            if (reload) {
                dispatch_async(dispatch_get_main_queue(), reload);
            }
            [translator autoTranslateWithReload:reload];
            return;
        }
        if (--pending > 0) {
            return;
        }
        // Exactly-once: a duplicate completion (coalesced waiter
        // + leader, retry) must not re-run the finish path,
        // re-alert, or drive pending negative.
        finished = YES;
        translator->_translating = NO;
        if (firstError.length && !descriptionResult.length &&
            !subtitleResult.length) {
            if (LCUpdaterTranslationFailureAllowsAutoRetry(
                    firstError)) {
                // Queue-full / breaker rejection is not a
                // verdict on this text: clear the auto
                // attempt so re-auto stays possible, gated
                // by the retry delay so the reload below
                // cannot loop on a fail-fast rejection.
                // Breaker-class retries are capped per
                // fingerprint+text, or every cooldown expiry
                // re-autos and re-arms forever; queue-full /
                // config-changed do not count.
                if (LCUpdaterTranslationAutoRetryCapAllows(
                        firstError,
                        translator->_breakerRetriesUsed)) {
                    if (LCUpdaterTranslationFailureClassify(
                            firstError) !=
                        LCUpdaterTranslationFailureClassNone) {
                        translator->_breakerRetriesUsed++;
                    }
                    translator->_autoAttempted = NO;
                    translator->_autoRetryAfter =
                        [NSDate dateWithTimeIntervalSinceNow:
                            LCUpdaterTranslationAutoRetryDelay(
                                firstError)];
                    // Wake up when the stamp expires instead
                    // of waiting for a natural
                    // reconfiguration that may never come on
                    // a static page — regardless of manual /
                    // auto: a manual tap that hit the breaker
                    // must still re-auto after the cooldown.
                    [translator
                        scheduleAutoRetryWakeupWithReload:reload];
                } else {
                    // Cap used up: no stamp, no wakeup, the
                    // attempt stays burned so sync cannot
                    // re-auto. Manual toggle is not gated; a
                    // config fix or a success resets the cap.
                    translator->_autoAttempted = YES;
                    translator->_autoRetryAfter = nil;
                }
            }
            if (reload) {
                dispatch_async(dispatch_get_main_queue(), reload);
            }
            // Manual failure only, and only while the host is
            // still the visible top page: view.window stays
            // set under a pushed page or modal, so it alone
            // let the alert surface over whatever covered
            // (or replaced) this page mid-request. The
            // coalescing state is consumed only when the
            // alert will actually present.
            NSDate *alertToken = nil;
            if (manual && LCUpdaterHostIsVisibleTop(weakHost) &&
                LCUpdaterTranslationConsumeFailureAlert(
                    firstError, &alertToken)) {
                UIAlertController *alert = [UIAlertController
                    alertControllerWithTitle:LCLocalized(@"Translation Failed")
                                     message:firstError
                              preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction
                    actionWithTitle:LCLocalized(@"OK")
                              style:UIAlertActionStyleDefault handler:nil]];
                // Visible-top is re-checked on every queue
                // retry: if this page stops being the visible
                // top page while the alert waits, it is dropped
                // instead of surfacing over whatever replaced
                // it, and the consumed coalescing entry is
                // rolled back so a later manual failure can
                // alert again.
                NSString *alertError = firstError;
                LCUpdaterPresentResultIfVisibleTop(weakHost, alert, ^{
                    LCUpdaterTranslationReleaseFailureAlert(
                        alertError, alertToken);
                });
            }
            return;
        }
        if (!firstError.length) {
            // Full success resets the breaker retry budget
            // for this fingerprint+text.
            translator->_breakerRetriesUsed = 0;
            translator->_autoRetryAfter = nil;
        }
        // Partial success still shows what translated; the field
        // that failed keeps its original text.
        translator->_translatedDescription = descriptionResult;
        translator->_translatedSubtitle = subtitleResult;
        translator->_incomplete = firstError.length > 0;
        translator->_showing = YES;
        if (reload) {
            dispatch_async(dispatch_get_main_queue(), reload);
        }
    };
    if (_needsDescription) {
        __block BOOL descriptionDone = NO;
        LCUpdaterTranslateText(_description, language,
            ^(NSString *result, NSString *error) {
            if (descriptionDone) {
                return;
            }
            descriptionDone = YES;
            if (result.length) {
                descriptionResult = result;
            } else if (!firstError.length) {
                firstError = error;
            }
            finishOne();
        });
    }
    if (_needsSubtitle) {
        __block BOOL subtitleDone = NO;
        // Cap the subtitle INPUT too: translating a paragraph-
        // length tagline wastes quota for a 300-char display.
        NSString *subtitleInput =
            LCUpdaterBoundedTextPrefix(_subtitle, 600, 480, @"…", NULL);
        LCUpdaterTranslateText(subtitleInput, language,
            ^(NSString *result, NSString *error) {
            if (subtitleDone) {
                return;
            }
            subtitleDone = YES;
            if (result.length) {
                subtitleResult = result;
            } else if (!firstError.length) {
                firstError = error;
            }
            finishOne();
        });
    }
}
/// Abandon any in-flight translation (page popped/dismissed):
/// bump the generation so completions drop, and clear the busy
/// flags so a page that comes back can start again. The network
/// request itself is shared/coalesced and may still land in the
/// translation cache for other pages.
- (void)cancelPendingTranslation {
    // Drop any pending wakeup even when not translating: a
    // popped page must not auto-translate from the timer.
    // The retry stamp itself is kept, so returning re-arms
    // the wakeup through autoTranslateWithReload instead of
    // re-firing immediately against an open breaker.
    _autoRetryWakeupToken++;
    _autoRetryWakeupDate = nil;
    _autoRetryReload = nil;
    if (!_translating) {
        return;
    }
    _generation++;
    _translating = NO;
    _autoAttempted = NO;
    _autoRetryAfter = nil;
    // Breaker retry budget is kept: leaving and returning
    // must not reset the cap for the same fingerprint+text.
}
- (void)clearCachedTranslation {
    _translatedDescription = nil;
    _translatedSubtitle = nil;
    _showing = NO;
    _incomplete = NO;
    // _autoAttempted is deliberately kept: clearing under a
    // memory warning must not arm an immediate auto
    // re-translate (and its reload) on the next header sync.
}
- (void)autoTranslateWithReload:(void (^)(void))reload {
    // Config change clears displayed/attempted/retry state
    // first, so this call re-autos under the new config.
    [self syncConfigIfChanged];
    if (_autoRetryAfter &&
        [[NSDate date] compare:_autoRetryAfter] ==
            NSOrderedAscending) {
        // Blocked by the stamp: make sure a wakeup is armed
        // (e.g. returning to the page after cancel dropped
        // the previous one).
        [self scheduleAutoRetryWakeupWithReload:reload];
        return;
    }
    _autoRetryAfter = nil;
    if (!LCUpdaterTranslationEnabled() ||
        _autoAttempted || _translating || _showing ||
        [self hasTranslation] ||
        (!_needsDescription && !_needsSubtitle) ||
        !LCUpdaterTranslationAPIKeyRead()) {
        return;
    }
    _autoAttempted = YES;
    [self startFromHost:nil manual:NO reload:reload];
}
- (void)toggleFromHost:(UIViewController *)host
                reload:(void (^)(void))reload {
    // Config change clears the old config's displayed
    // translation first: the tap then translates under
    // the new config instead of toggling the old text.
    [self syncConfigIfChanged];
    if (!LCUpdaterTranslationEnabled() || _translating) {
        return;
    }
    if (_showing) {
        _showing = NO;
        if (reload) {
            dispatch_async(dispatch_get_main_queue(), reload);
        }
        return;
    }
    if ([self hasTranslation] && !_incomplete) {
        _showing = YES;
        if (reload) {
            dispatch_async(dispatch_get_main_queue(), reload);
        }
        return;
    }
    if (!LCUpdaterTranslationAPIKeyRead()) {
        // Manual toggle only (auto-translate checks the key and
        // stays silent); deduped against double taps.
        LCUpdaterPushTranslationSettings(host);
        return;
    }
    [self startFromHost:host manual:YES reload:reload];
}
@end

// Full release notes in a scrollable view — never truncated to a
// footer (only the 60k-grapheme safety cap below applies).
// markdown=YES renders GitHub release bodies as Markdown (headings,
// bold, lists, links); NO keeps plain prose (e.g. the Token help).
/// One full-notes sheet at a time: a double tap (or a tap
/// while the first sheet is still in PresentFromHost's busy
/// retry) used to queue a second identical sheet behind the
/// first. The presenting flag covers the retry window; the
/// weak nav covers the presented lifetime.
static __weak UINavigationController *LCUpdaterFullNotesNav;
static BOOL LCUpdaterFullNotesPresenting;
/// Show Markdown in the full-notes text view. A large
/// body parses in the background (plain placeholder
/// first); when it lands, swap it in — but only if the
/// view still shows that placeholder (a translation
/// toggle meanwhile must not be overwritten).
static void LCUpdaterApplyMarkdownText(UITextView *textView,
                                       NSString *plain) {
    BOOL pending = NO;
    NSAttributedString *parsed =
        LCMarkdownAttributedStringPending(
            plain, 0, LCUpdaterInkColor(), YES, &pending);
    if (parsed) {
        textView.attributedText = parsed;
    } else {
        textView.text = plain;
    }
    if (!pending) {
        return;
    }
    NSString *key = LCMarkdownRenderKey(
        plain, 0, LCUpdaterInkColor(), YES);
    NSString *placeholder =
        [LCUpdaterMarkdownNormalizeNewlines(plain)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet
                whitespaceAndNewlineCharacterSet]];
    __weak UITextView *weakText = textView;
    __block id token = nil;
    token = [[NSNotificationCenter defaultCenter]
        addObserverForName:LCMarkdownDidRenderNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        if (!weakText) {
            [[NSNotificationCenter defaultCenter]
                removeObserver:token];
            token = nil;
            return;
        }
        if (![note.object isEqual:key]) {
            return;
        }
        [[NSNotificationCenter defaultCenter]
            removeObserver:token];
        token = nil;
        UITextView *view = weakText;
        if (!view ||
            ![view.text isEqualToString:placeholder]) {
            return;
        }
        NSAttributedString *rendered =
            LCMarkdownAttributedString(
                plain, 0, LCUpdaterInkColor(), YES);
        if (rendered) {
            view.attributedText = rendered;
        }
    }];
}
void LCUpdaterPresentFullNotes(UIViewController *host, NSString *title, NSString *notes, BOOL markdown) {
    if (![NSThread isMainThread]) {
        __weak UIViewController *weakHost = host;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterPresentFullNotes(weakHost, title, notes,
                                      markdown);
        });
        return;
    }
    if (LCUpdaterFullNotesPresenting ||
        (LCUpdaterFullNotesNav.presentingViewController &&
         !LCUpdaterFullNotesNav.isBeingDismissed)) {
        LCLogWarn(@"Full notes dropped (already presenting)");
        return;
    }
    // Presentation goes through LCUpdaterPresentFromHost
    // below (busy/transient/covered-host retry); resolving
    // a presenter here and presenting directly silently
    // failed on a covered page and could land on a
    // transient card. Host may be nil (current top).
    UIViewController *page = [[UIViewController alloc] init];
    page.title = title.length
        ? LCUpdaterBoundedTextPrefix(title, 512, 200, @"…", NULL)
        : LCLocalized(@"Release Notes");
    UITextView *textView = [[UITextView alloc] initWithFrame:CGRectZero];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.editable = NO;
    textView.selectable = YES;
    textView.font = LCScaledFont(15, UIFontWeightRegular);
    textView.textColor = LCUpdaterInkColor();
    textView.backgroundColor = LCUpdaterPaperColor();
    textView.textContainerInset = UIEdgeInsetsMake(16, 16, 16, 16);
    // Cap source-controlled notes before the text view,
    // the Markdown parser, and any translation request:
    // an unbounded body stalled layout and was sent whole
    // to the translation API. 60k graphemes is far past
    // any real release notes.
    NSString *plain = notes.length
        ? LCUpdaterBoundedTextPrefix(notes, 120000, 60000,
                                     @"\n\n…", NULL)
        : LCLocalized(@"This release did not include update notes.");
    if (markdown) {
        // Past LCUpdaterMarkdownMaxParseLength this is nil and the
        // full notes show as plain text, never truncated.
        // Large bodies show a plain placeholder while the
        // background parse runs, then swap in place.
        LCUpdaterApplyMarkdownText(textView, plain);
    } else {
        textView.text = plain;
    }
    [page.view addSubview:textView];
    [NSLayoutConstraint activateConstraints:@[
        [textView.leadingAnchor constraintEqualToAnchor:page.view.leadingAnchor],
        [textView.trailingAnchor constraintEqualToAnchor:page.view.trailingAnchor],
        [textView.topAnchor constraintEqualToAnchor:page.view.topAnchor],
        [textView.bottomAnchor constraintEqualToAnchor:page.view.bottomAnchor]
    ]];
    __weak UIViewController *weakPage = page;
    UIBarButtonItem *doneItem = [[UIBarButtonItem alloc]
        initWithTitle:LCLocalized(@"Done")
                style:UIBarButtonItemStyleDone
               target:nil action:nil];
    doneItem.primaryAction = [UIAction actionWithHandler:^(__unused UIAction *action) {
        [weakPage dismissViewControllerAnimated:YES completion:nil];
    }];
    page.navigationItem.rightBarButtonItem = doneItem;
    void (^autoTranslate)(void) = nil;
    if (markdown && notes.length && LCUpdaterTranslationEnabled()) {
        __block BOOL showingTranslation = NO;
        __block BOOL translating = NO;
        __block NSString *translated = nil;
        __weak UITextView *weakText = textView;
        void (^applyText)(NSString *) = ^(NSString *text) {
            if (!weakText) {
                return;
            }
            text = LCUpdaterBoundedTextPrefix(
                text, 120000, 60000, @"\n\n…", NULL);
            LCUpdaterApplyMarkdownText(weakText, text);
        };
        UIBarButtonItem *translateItem = [[UIBarButtonItem alloc]
            initWithTitle:LCLocalized(@"Translate")
                    style:UIBarButtonItemStylePlain
                   target:nil action:nil];
        __weak UIBarButtonItem *weakItem = translateItem;
        // manual=NO is the auto-translate on open: its failure
        // stays silent (the Translate button remains for retry),
        // matching the version-row auto-translate (#38). Only a
        // manual tap alerts, and only while the page is still
        // on screen — never after dismissal.
        void (^toggleTranslation)(BOOL) = ^(BOOL manual) {
            // In-flight dedupe: the auto-translate dispatch and a
            // manual tap can race (the button is only disabled
            // once a request starts, and the auto block was
            // queued before the tap). One request per page.
            if (translating) {
                return;
            }
            if (!manual && (showingTranslation || translated.length)) {
                // Auto entry never toggles a translation the user
                // already has (or hid) back off/on.
                return;
            }
            if (showingTranslation) {
                showingTranslation = NO;
                weakItem.title = LCLocalized(@"Translate");
                applyText(plain);
                return;
            }
            if (translated.length) {
                showingTranslation = YES;
                weakItem.title = LCLocalized(@"Original");
                applyText(translated);
                return;
            }
            if (!LCUpdaterTranslationAPIKeyRead()) {
                // Settings page is a manual-tap destination only:
                // auto-translate with no key (e.g. key removed
                // after the auto check below) stays silent.
                if (manual) {
                    LCUpdaterPushTranslationSettings(weakPage);
                }
                return;
            }
            translating = YES;
            weakItem.enabled = NO;
            weakItem.title = LCLocalized(@"Translating…");
            LCUpdaterTranslateText(plain, LCUpdaterTranslationTargetLanguage(),
                ^(NSString *result, NSString *error) {
                translating = NO;
                weakItem.enabled = YES;
                if (result.length) {
                    translated = result;
                    showingTranslation = YES;
                    weakItem.title = LCLocalized(@"Original");
                    applyText(result);
                } else {
                    weakItem.title = LCLocalized(@"Translate");
                    NSDate *alertToken = nil;
                    if (manual &&
                        LCUpdaterHostIsVisibleTop(weakPage) &&
                        LCUpdaterTranslationConsumeFailureAlert(
                            error, &alertToken)) {
                        UIAlertController *alert = [UIAlertController
                            alertControllerWithTitle:LCLocalized(@"Translation Failed")
                                             message:error
                                      preferredStyle:UIAlertControllerStyleAlert];
                        [alert addAction:[UIAlertAction
                            actionWithTitle:LCLocalized(@"OK")
                                      style:UIAlertActionStyleDefault handler:nil]];
                        // Re-check visible-top on every queue
                        // retry; drop + roll back the consumed
                        // coalescing entry if the page is no
                        // longer on top.
                        LCUpdaterPresentResultIfVisibleTop(
                            weakPage, alert, ^{
                            LCUpdaterTranslationReleaseFailureAlert(
                                error, alertToken);
                        });
                    }
                }
            });
        };
        translateItem.primaryAction = [UIAction actionWithHandler:
            ^(__unused UIAction *action) { toggleTranslation(YES); }];
        if (LCUpdaterTextNeedsTranslation(
                plain, LCUpdaterTranslationTargetLanguage())) {
            page.navigationItem.leftBarButtonItem = translateItem;
        }
        if (LCUpdaterTextNeedsTranslation(
                plain, LCUpdaterTranslationTargetLanguage()) &&
            LCUpdaterTranslationAPIKeyRead()) {
            // Auto-translate on open — but only once the
            // sheet actually landed (see the presentation
            // resolution below): starting it here spent a
            // translation request on a sheet that busy-retry
            // might still drop, and applied text to a page
            // nobody saw. The button then toggles
            // Original/Translate like a manual tap would.
            autoTranslate = ^{
                // Window presence is the landed check (the
                // page is the nav's root; its own
                // presentingViewController is the nav's).
                if (weakPage.view.window) {
                    toggleTranslation(NO);
                }
            };
        }
    }
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    LCUpdaterFullNotesNav = nav;
    LCUpdaterFullNotesPresenting = YES;
    LCUpdaterPresentFromHostWithResolution(host, nav,
        ^(BOOL presented) {
            LCUpdaterFullNotesPresenting = NO;
            if (presented && autoTranslate) {
                dispatch_async(dispatch_get_main_queue(),
                               autoTranslate);
            }
        });
}

static char kLCUpdaterTableHeaderHostAssociation;
static char kLCUpdaterTableHeaderSignatureAssociation;

static UIView *LCUpdaterTableHeaderHost(UITableView *tableView) {
    UIView *host = objc_getAssociatedObject(tableView, &kLCUpdaterTableHeaderHostAssociation);
    if (!host) {
        host = [[UIView alloc] initWithFrame:CGRectZero];
        objc_setAssociatedObject(tableView, &kLCUpdaterTableHeaderHostAssociation,
                                 host, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return host;
}

static NSString *LCTableHeaderMetricsSignature(UITableView *tableView) {
    CGFloat width = tableView.bounds.size.width;
    NSString *category = tableView.traitCollection.preferredContentSizeCategory ?:
        UIApplication.sharedApplication.preferredContentSizeCategory;
    BOOL bold = UIAccessibilityIsBoldTextEnabled();
    return [NSString stringWithFormat:@"%.2f|%@|%d", width, category ?: @"", bold ? 1 : 0];
}

BOOL LCTableHeaderNeedsRefresh(UITableView *tableView, CGFloat width) {
    if (width < 1.0) {
        return NO;
    }
    UIView *header = tableView.tableHeaderView;
    if (!header) {
        return YES;
    }
    NSString *stored = objc_getAssociatedObject(tableView,
                                                &kLCUpdaterTableHeaderSignatureAssociation);
    NSString *current = LCTableHeaderMetricsSignature(tableView);
    return fabs(header.frame.size.width - width) > 0.5 ||
        header.frame.size.height < 1.0 ||
        ![stored ?: @"" isEqualToString:current];
}

void LCSizeTableHeader(UITableView *tableView, UIView *header) {
    if (!header) {
        tableView.tableHeaderView = nil;
        return;
    }
    CGFloat width = tableView.bounds.size.width;
    if (width < 1.0) {
        return;
    }
    UIView *host = LCUpdaterTableHeaderHost(tableView);
    CGFloat previousHeight = (tableView.tableHeaderView == host) ? host.frame.size.height : 0;
    for (UIView *subview in [host.subviews copy]) {
        [subview removeFromSuperview];
    }
    host.translatesAutoresizingMaskIntoConstraints = YES;
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [host addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor constraintEqualToAnchor:host.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:host.trailingAnchor],
        [header.topAnchor constraintEqualToAnchor:host.topAnchor],
        [header.bottomAnchor constraintEqualToAnchor:host.bottomAnchor]
    ]];
    host.frame = CGRectMake(0, 0, width, 1);
    CGSize size = [host systemLayoutSizeFittingSize:CGSizeMake(width, 0)
                        withHorizontalFittingPriority:UILayoutPriorityRequired
                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    CGFloat height = MAX(ceil(size.height), 1.0);
    host.frame = CGRectMake(0, 0, width, height);
    tableView.tableHeaderView = host;
    objc_setAssociatedObject(tableView, &kLCUpdaterTableHeaderSignatureAssociation,
                             LCTableHeaderMetricsSignature(tableView),
                             OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (previousHeight > 1.0 && fabs(height - previousHeight) > 0.5 &&
        tableView.contentOffset.y > -tableView.adjustedContentInset.top) {
        CGFloat minimumY = -tableView.adjustedContentInset.top;
        CGFloat maximumY = MAX(minimumY,
            tableView.contentSize.height - tableView.bounds.size.height +
            tableView.adjustedContentInset.bottom);
        CGPoint offset = tableView.contentOffset;
        offset.y = MIN(MAX(offset.y + height - previousHeight, minimumY), maximumY);
        tableView.contentOffset = offset;
    }
}

#pragma mark - Shared snapshot helpers

static NSUInteger LCUpdaterSourceWarningCount(LCUpdaterSnapshot *snapshot) {
    NSUInteger count = 0;
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        if (status.errorMessage.length || status.usedCache) {
            count++;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        if (status.errorMessage.length || status.usedCache) {
            count++;
        }
    }
    return count;
}

void LCUpdaterRefreshAfterSourceChange(void) {
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSourcesDidChangeNotification object:nil];
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
    }];
}

/// Ignore/restore only changes match classification, so a cache-only
/// rebuild (no network) is enough to update badge and filters.
void LCUpdaterRefreshAfterIgnoreChange(void) {
    [[LCUpdaterService sharedService] refreshCacheOnlyWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
    }];
}

BOOL LCUpdaterIgnoreApp(NSString *appName, NSString *bundleIdentifier) {
    if (!bundleIdentifier.length) {
        return NO;
    }
    [[LCUpdaterService sharedService] ignoreAppName:appName
                                  forBundleIdentifier:bundleIdentifier];
    LCUpdaterNotifyHaptic(YES);
    LCUpdaterShowToastGlobal(LCLocalized(@"Ignored"),
                             LCUpdaterToastStyleSuccess);
    LCUpdaterRefreshAfterIgnoreChange();
    return YES;
}

BOOL LCUpdaterIgnoreMatch(LCAppUpdateMatch *match) {
    return LCUpdaterIgnoreApp(match.installed.displayName,
                              match.installed.bundleIdentifier);
}

void LCUpdaterRestoreIgnoredBundle(NSString *bundleIdentifier) {
    [[LCUpdaterService sharedService]
        removeIgnoredAppForBundleIdentifier:bundleIdentifier];
    LCUpdaterNotifyHaptic(YES);
    LCUpdaterShowToastGlobal(LCLocalized(@"Restored"),
                             LCUpdaterToastStyleSuccess);
    LCUpdaterRefreshAfterIgnoreChange();
}

/// Every source identity behind an aggregate match (display/
/// metadata source, locked source, resolution target/metadata,
/// each version's source, and every library source carrying the
/// bundle), plus any extra source apps the page holds. Follow
/// entries gate on ANY of them being LCAppUpdater's own repo:
/// the aggregate metadata source alone let a mirror defeat the
/// self-plugin exclusion.
BOOL LCUpdaterMatchOrSourcesAreSelfPlugin(
    LCAppUpdateMatch *match,
    NSArray<LCSourceApp *> *extraSourceApps,
    LCUpdaterSnapshot *snapshot,
    NSString *bundleIdentifier) {
    NSMutableArray<LCUpdaterSourceIdentity *> *identities =
        [NSMutableArray array];
    void (^add)(NSString *, NSString *) =
        ^(NSString *gitHubFullName, NSString *sourceURLString) {
        [identities addObject:
            [LCUpdaterSourceIdentity
                identityWithGitHubFullName:gitHubFullName
                         sourceURLString:sourceURLString]];
    };
    for (LCSourceApp *app in extraSourceApps ?: @[]) {
        add(app.gitHubFullName, app.sourceURL.absoluteString);
    }
    add(match.sourceApp.gitHubFullName,
        match.sourceApp.sourceURL.absoluteString);
    add(match.lockedSourceApp.gitHubFullName,
        match.lockedSourceApp.sourceURL.absoluteString);
    LCUpdaterTargetResolution *resolution = match.targetResolution;
    add(resolution.targetSource.gitHubFullName,
        resolution.targetSource.sourceURL.absoluteString);
    add(resolution.metadataSource.gitHubFullName,
        resolution.metadataSource.sourceURL.absoluteString);
    add(resolution.metadataGitHubFullName,
        resolution.metadataSourceURL.absoluteString);
    for (LCSourceVersion *version in match.allVersions ?: @[]) {
        add(nil, version.sourceURL.absoluteString);
    }
    // Non-library identities first: a self match there
    // needs no library scan at all.
    if (LCUpdaterAnySourceIdentityIsSelfPlugin(identities)) {
        return YES;
    }
    NSMutableSet<NSString *> *bundleKeys = [NSMutableSet set];
    for (NSString *bundle in @[bundleIdentifier ?: @"",
                               match.installed.bundleIdentifier ?: @"",
                               match.sourceApp.bundleIdentifier ?: @""]) {
        NSString *key = LCUpdaterFollowBundleKey(bundle);
        if (key) {
            [bundleKeys addObject:key];
        }
    }
    if (!bundleKeys.count || !snapshot.library.count) {
        return NO;
    }
    NSDictionary<NSString *, NSArray<LCSourceApp *> *> *index =
        LCUpdaterLibraryAppsByBundleKey(snapshot);
    // Exact old gate on the (tiny) bucket: untrimmed
    // case-insensitive equality with a target spelling,
    // on top of the normalized-key bucket hit.
    NSArray<NSString *> *targets = @[bundleIdentifier ?: @"",
        match.installed.bundleIdentifier ?: @"",
        match.sourceApp.bundleIdentifier ?: @""];
    NSMutableArray<LCUpdaterSourceIdentity *> *libraryIdentities =
        [NSMutableArray array];
    for (NSString *key in bundleKeys) {
        for (LCSourceApp *app in index[key] ?: @[]) {
            BOOL hit = NO;
            for (NSString *target in targets) {
                if (target.length &&
                    [app.bundleIdentifier
                        caseInsensitiveCompare:target] ==
                        NSOrderedSame) {
                    hit = YES;
                    break;
                }
            }
            if (!hit) { continue; }
            [libraryIdentities addObject:
                [LCUpdaterSourceIdentity
                    identityWithGitHubFullName:app.gitHubFullName
                             sourceURLString:
                                 app.sourceURL.absoluteString]];
        }
    }
    return LCUpdaterAnySourceIdentityIsSelfPlugin(libraryIdentities);
}

/// Bundle keys naming the same app as `bundleIdentifier`
/// through manual source bindings: installed X bound to a
/// source listing bundle Y is one app under both IDs, so the
/// Follow state on Y's page (and X's Manage page) must reflect
/// a follow recorded under either identity instead of offering
/// a second Follow. Delegates to the service's shared
/// builder, symmetric from either identity — including
/// after X is uninstalled and no match remains.
NSArray<NSString *> *LCUpdaterFollowEquivalentKeysForBundle(
    NSString *bundleIdentifier, LCUpdaterSnapshot *snapshot) {
    return [[LCUpdaterService sharedService]
        followEquivalentBundleKeysForBundleIdentifier:bundleIdentifier
                                           inSnapshot:snapshot];
}

/// The followed identity for this app, if any: its own key
/// first, then binding equivalents. Toggling must unfollow
/// this identity, not record a second follow under the page's
/// spelling.
NSString *LCUpdaterFollowedKeyForBundle(
    NSString *bundleIdentifier, LCUpdaterSnapshot *snapshot) {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (key && [service followedEntryForBundleIdentifier:key]) {
        return key;
    }
    for (NSString *equivalent in
         LCUpdaterFollowEquivalentKeysForBundle(bundleIdentifier,
                                                snapshot)) {
        if ([service followedEntryForBundleIdentifier:equivalent]) {
            return equivalent;
        }
    }
    return nil;
}

/// Follow/unfollow one app by bundle ID (1.5.24-beta.4). Following
/// is the priority-alert opt-in, independent of the ordinary
/// Update Alerts toggle: the follow is saved first, then — only
/// here, from the user's tap — notification permission is
/// requested when it is still undetermined. Denied permission
/// keeps the follow (alerts start once the user allows
/// notifications in system Settings) and says so on a card;
/// background checks never prompt. `refresh` re-renders the
/// calling page and runs on the main queue.
void LCUpdaterToggleFollowApp(UIViewController *host,
                                     NSString *appName,
                                     NSString *bundleIdentifier,
                                     NSArray<NSString *> *equivalentKeys,
                                     void (^refresh)(void)) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key.length) {
        return;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    // Binding equivalents are one app: if any identity is
    // followed, unfollow removes EVERY equivalent identity
    // (a dual follow recorded under both X and Y must not
    // leave the other still following), baselines included.
    NSMutableArray<NSString *> *allKeys =
        [NSMutableArray arrayWithObject:key];
    for (NSString *equivalent in equivalentKeys ?: @[]) {
        NSString *equivalentKey =
            LCUpdaterFollowBundleKey(equivalent);
        if (equivalentKey &&
            ![allKeys containsObject:equivalentKey]) {
            [allKeys addObject:equivalentKey];
        }
    }
    BOOL followed = NO;
    for (NSString *candidateKey in allKeys) {
        if ([service followedEntryForBundleIdentifier:candidateKey]) {
            followed = YES;
            break;
        }
    }
    if (followed) {
        [service removeFollowedAppsForBundleIdentifiers:allKeys];
        LCUpdaterNotifyHaptic(YES);
        if (host) {
            LCUpdaterShowToastOnController(host,
                LCLocalized(@"Unfollowed"),
                LCUpdaterToastStyleSuccess);
        }
        if (refresh) {
            refresh();
        }
        return;
    }
    NSString *name = appName.length ? appName : bundleIdentifier;
    [service followAppName:name forBundleIdentifier:key];
    // Baseline at the current source version (source-only alerts
    // only; an installed pending update still announces below).
    LCUpdaterSeedFollowBaselineForBundleIdentifier(key);
    LCUpdaterNotifyHaptic(YES);
    if (host) {
        LCUpdaterShowToastOnController(host,
            LCLocalized(@"Following"), LCUpdaterToastStyleSuccess);
    }
    if (refresh) {
        refresh();
    }
    __weak UIViewController *weakHost = host;
    // The authorization round-trips are async: if the user
    // unfollows meanwhile, no permission prompt, denied card or
    // evaluation may follow for a follow that no longer exists.
    BOOL (^stillFollowed)(void) = ^BOOL {
        return [service followedEntryForBundleIdentifier:key] != nil;
    };
    void (^denied)(void) = ^{
        if (!stillFollowed()) {
            return;
        }
        LCUpdaterNotifyHaptic(NO);
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Notifications Are Off")
            message:LCLocalizedFormat(
                @"Following %@. Allow notifications for LiveContainer in system Settings to receive its update alerts.",
                name)
            preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"OK")
                      style:UIAlertActionStyleCancel handler:nil]];
        UIAlertAction *openSettings = [UIAlertAction
            actionWithTitle:LCLocalized(@"Open Settings")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            NSURL *url = [NSURL URLWithString:
                UIApplicationOpenSettingsURLString];
            if (url) {
                [[UIApplication sharedApplication] openURL:url
                    options:@{} completionHandler:nil];
            }
        }];
        [alert addAction:openSettings];
        alert.preferredAction = openSettings;
        UIViewController *presenter = weakHost;
        if (presenter) {
            LCUpdaterPresentResult(presenter, alert);
        }
    };
    LCUpdaterUpdateNotificationAuthorization(
        ^(BOOL authorized, BOOL determined) {
        if (!stillFollowed()) {
            return;
        }
        if (authorized) {
            LCUpdaterEvaluateUpdateNotification();
        } else if (!determined) {
            LCUpdaterRequestUpdateNotificationPermission(
                ^(BOOL granted) {
                if (!stillFollowed()) {
                    return;
                }
                if (!granted) {
                    denied();
                    return;
                }
                // Granted authorization with every presentation
                // surface off still cannot show the alert:
                // recheck presentability before evaluating.
                LCUpdaterUpdateNotificationAuthorization(
                    ^(BOOL presentable, BOOL determined) {
                    (void)determined;
                    if (!stillFollowed()) {
                        return;
                    }
                    if (presentable) {
                        LCUpdaterEvaluateUpdateNotification();
                    } else {
                        denied();
                    }
                });
            });
        } else {
            denied();
        }
    });
}

/// Per-snapshot match index. Cell rendering calls
/// MatchForSourceApp per listing; the linear form rebuilt the
/// matches array and rescanned every bound match (recomputing
/// both source keys per SameListing) for every listing —
/// O(listings x matches) with heavy constants on each tab
/// switch / scroll through a large source.
///
/// Two cache layers with different invalidation:
/// - Snapshot layer (library candidates, first app per source
///   key, first match / installed app per bundle): depends
///   only on the snapshot's immutable library/matches, keyed
///   by snapshot identity.
/// - Claims layer (which listing each bound match attributes
///   to, via binding + alias winner): depends on stored
///   bindings/aliases, which change under a live snapshot
///   during refresh (auto-bind, alias record, unlink, config
///   restore). Keyed by snapshot identity AND the service
///   state generation, which bumps on every such mutation;
///   keying by snapshot alone kept attributing from stale
///   state until the next snapshot published. The generation
///   is captured before building, so a mutation mid-build
///   leaves the stored generation behind the current one and
///   the next lookup rebuilds instead of caching mixed state.
@interface LCUpdaterMatchIndexEntry : NSObject
@property (nonatomic, weak) LCUpdaterSnapshot *snapshot;
@property (nonatomic, strong) NSArray<NSDictionary *> *candidates;
@property (nonatomic, strong) NSArray<LCSourceApp *> *candidateApps;
/// Candidate indexes by normalized (alias-space) source
/// key: claims evidence for a bound match only needs the
/// candidates of its JSON alias sources, not the whole
/// 8000-app candidate list per bound match.
@property (nonatomic, strong)
    NSDictionary<NSString *, NSIndexSet *>
        *candidateIndexesBySourceKey;
@property (nonatomic, strong)
    NSDictionary<NSString *, LCSourceApp *> *firstAppBySourceKey;
@property (nonatomic, strong)
    NSDictionary<NSString *, LCAppUpdateMatch *> *matchByBundle;
@property (nonatomic, strong)
    NSDictionary<NSString *, LCInstalledApp *> *installedByBundle;
@property (nonatomic, strong) NSArray<LCAppUpdateMatch *> *boundMatches;
@property (nonatomic, assign) NSUInteger claimsGeneration;
@property (nonatomic, strong)
    NSDictionary<NSString *, NSArray<NSDictionary *> *>
        *claimsBySourceKey;
/// Same claims sub-bucketed by sourceKey + normalized
/// bundle: a JSON source key is shared by every listing
/// from that source, so the source bucket alone made
/// each cell resolve linearly scan every bound claim
/// from the source. Identity semantics unchanged (the
/// sub-bucket scan applies the same match test).
@property (nonatomic, strong)
    NSDictionary<NSString *, NSArray<NSDictionary *> *>
        *claimsBySourceKeyAndBundle;
/// Exact-object claims (bound/winner listing pointer -> claim),
/// preserving SameListing's pointer-identity shortcut for a
/// listing whose source key is empty and so has no bucket.
@property (nonatomic, strong)
    NSMapTable<LCSourceApp *, NSDictionary *> *claimsByListing;
@property (nonatomic, strong)
    NSMutableDictionary<NSString *, NSDictionary *> *boundCache;
@property (nonatomic, strong)
    NSMutableDictionary<NSString *, NSDictionary *> *winnerCache;
@property (nonatomic, assign) NSUInteger cacheAliasGeneration;
@end

@implementation LCUpdaterMatchIndexEntry
@end

/// One in-flight index/claims build for a snapshot
/// (single-flight): the first caller builds outside the
/// global lock, concurrent callers for the same snapshot
/// and layer wait on the condition, callers for other
/// snapshots (or the other layer) proceed. Holds the
/// snapshot strongly so its address — the registry key —
/// cannot be recycled while the build is registered.
@interface LCUpdaterMatchBuildState : NSObject
@property (nonatomic, strong) LCUpdaterSnapshot *snapshot;
@property (nonatomic, strong) NSThread *builderThread;
@property (nonatomic, strong) NSCondition *condition;
@property (nonatomic, assign) BOOL finished;
- (instancetype)initWithSnapshot:(LCUpdaterSnapshot *)snapshot;
/// YES when finished, NO on timeout. Callers degrade
/// instead of blocking: a main-thread waiter behind a
/// background 8000-app build froze scroll/tap for the
/// whole build with no bound.
- (BOOL)waitUntilFinishedBeforeDate:(NSDate *)date;
- (void)finish;
@end

@implementation LCUpdaterMatchBuildState
- (instancetype)initWithSnapshot:(LCUpdaterSnapshot *)snapshot {
    if ((self = [super init])) {
        _snapshot = snapshot;
        _builderThread = [NSThread currentThread];
        _condition = [[NSCondition alloc] init];
    }
    return self;
}
- (BOOL)waitUntilFinishedBeforeDate:(NSDate *)date {
    [_condition lock];
    while (!_finished) {
        if (![_condition waitUntilDate:date]) {
            break;
        }
    }
    BOOL finished = _finished;
    [_condition unlock];
    return finished;
}
- (void)finish {
    [_condition lock];
    _finished = YES;
    [_condition broadcast];
    [_condition unlock];
}
@end

/// Multi-slot LRU: Installed and Sources (and a detail display
/// copy) alternate between snapshots on every tab switch; the
/// old single slot rebuilt candidates/claims each time, which
/// was the tab-switch hitch on a large library. Entries hold
/// the snapshot weakly; a dead entry's snapshot is nil and
/// never matches a live snapshot, so a recycled address
/// never hits stale data.
static NSMutableArray<LCUpdaterMatchIndexEntry *>
    *LCUpdaterMatchIndexEntries;
static NSArray<NSNumber *> *LCUpdaterMatchIndexOrder;
static const NSUInteger kLCUpdaterMatchIndexCapacity = 4;

/// In-flight builds by snapshot address, one registry per
/// layer so a claims build never blocks index-only queries
/// (and vice versa). Guarded by the match index lock;
/// entries exist only while a build runs.
static NSMutableDictionary<NSNumber *, LCUpdaterMatchBuildState *>
    *LCUpdaterMatchIndexBuilds;
static NSMutableDictionary<NSNumber *, LCUpdaterMatchBuildState *>
    *LCUpdaterClaimsBuilds;
/// Builds a main-thread waiter already timed out on:
/// later main-thread callers degrade immediately instead
/// of each paying the timeout while the same build runs.
/// Weak — cleared when the build state dies after finish.
/// Guarded by the match index lock.
static __weak LCUpdaterMatchBuildState *
    LCUpdaterMatchIndexTimedOutBuild;
static __weak LCUpdaterMatchBuildState *
    LCUpdaterClaimsTimedOutBuild;

static void LCUpdaterMatchIndexPruneDead(void) {
    NSMutableArray<LCUpdaterMatchIndexEntry *> *alive =
        [NSMutableArray array];
    NSMutableArray<NSNumber *> *order = [NSMutableArray array];
    for (LCUpdaterMatchIndexEntry *entry in
             LCUpdaterMatchIndexEntries ?: @[]) {
        if (entry.snapshot) {
            [alive addObject:entry];
            [order addObject:@((uintptr_t)entry.snapshot)];
        }
    }
    LCUpdaterMatchIndexEntries = alive;
    LCUpdaterMatchIndexOrder = order;
}

static void LCUpdaterMatchIndexApplyOrder(void) {
    NSMutableArray<LCUpdaterMatchIndexEntry *> *sorted =
        [NSMutableArray array];
    for (NSNumber *key in LCUpdaterMatchIndexOrder) {
        for (LCUpdaterMatchIndexEntry *candidate in
                 LCUpdaterMatchIndexEntries) {
            if ((uintptr_t)candidate.snapshot ==
                (uintptr_t)key.unsignedLongLongValue) {
                [sorted addObject:candidate];
                break;
            }
        }
    }
    LCUpdaterMatchIndexEntries = sorted;
}

static LCUpdaterMatchIndexEntry *
LCUpdaterMatchIndexEntryForSnapshot(LCUpdaterSnapshot *snapshot) {
    if (!snapshot) {
        return nil;
    }
    // Prune dead entries (weak snapshot nil) so their strong
    // candidate/match payloads do not linger until next store;
    // capacity is 4, so this scan is trivial per cell.
    for (LCUpdaterMatchIndexEntry *entry in
             LCUpdaterMatchIndexEntries ?: @[]) {
        if (!entry.snapshot) {
            LCUpdaterMatchIndexPruneDead();
            break;
        }
    }
    // Already-MRU is the common case.
    if (LCUpdaterMatchIndexEntries.firstObject.snapshot ==
        snapshot) {
        return LCUpdaterMatchIndexEntries.firstObject;
    }
    for (LCUpdaterMatchIndexEntry *entry in
             LCUpdaterMatchIndexEntries) {
        if (entry.snapshot == snapshot) {
            LCUpdaterMatchIndexOrder = LCUpdaterLRUTouchedOrder(
                LCUpdaterMatchIndexOrder,
                @((uintptr_t)snapshot),
                kLCUpdaterMatchIndexCapacity);
            LCUpdaterMatchIndexApplyOrder();
            return entry;
        }
    }
    return nil;
}

static void LCUpdaterMatchIndexStoreEntry(
    LCUpdaterMatchIndexEntry *entry) {
    LCUpdaterMatchIndexPruneDead();
    [LCUpdaterMatchIndexEntries insertObject:entry atIndex:0];
    LCUpdaterMatchIndexOrder = LCUpdaterLRUTouchedOrder(
        LCUpdaterMatchIndexOrder,
        @((uintptr_t)entry.snapshot),
        kLCUpdaterMatchIndexCapacity);
    LCUpdaterMatchIndexApplyOrder();
}

/// The match index LRU and the build registries mutate on
/// read paths (LRU touch, build registration), so those
/// brief check/publish steps serialize on this token.
/// Builds run outside the lock, single-flight per snapshot
/// and layer: holding it across a full candidates/claims
/// build blocked every cell query — main-thread cells
/// included — behind an unrelated snapshot's build, and
/// behind the other layer's build for the same snapshot.
/// Published index fields are immutable and claims fields
/// swap only under the lock, so readers capture what they
/// need under the lock and scan outside it. The bound/
/// winner caches are touched only by the registered
/// claims builder, which single-flight makes exclusive.
/// Build callees (service bindings, alias policy) never
/// query this index; a same-thread re-entry builds an
/// uncached copy instead of waiting on itself.
static NSObject *LCUpdaterMatchIndexLockToken(void) {
    static NSObject *token;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        token = [[NSObject alloc] init];
    });
    return token;
}

/// Per-version candidate assetKey, memoized across
/// snapshots: policy evaluation + URL canonicalization is
/// a pure function of (downloadURL, sourceURL, isGitHub)
/// — no defaults, clock, or network — so progressive
/// publishes reusing the same listings (and the next
/// snapshot with the same source) skip re-deriving every
/// version's key. Tuple key is length-prefixed per field
/// (-1 = nil), so field boundaries can never alias.
/// NSCache only: a signed download URL in a key/value
/// lives in memory, is evicted under pressure, and is
/// never persisted or logged. countLimit bounds it at
/// roughly two 8000-app sources' versions; cost is the
/// key+value length so long signed URLs evict sooner.
static NSString *LCUpdaterCandidateAssetKey(
    NSURL *downloadURL, NSURL *sourceURL, BOOL isGitHub) {
    static NSCache<NSString *, id> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 16384;
        cache.totalCostLimit = 8 * 1024 * 1024;
    });
    NSString *download = downloadURL.absoluteString;
    NSString *source = sourceURL.absoluteString;
    NSString *key = [NSString stringWithFormat:
        @"%ld:%@%ld:%@%d",
        download ? (long)download.length : -1L, download ?: @"",
        source ? (long)source.length : -1L, source ?: @"",
        isGitHub ? 1 : 0];
    id cached = [cache objectForKey:key];
    if (cached) {
        return cached == [NSNull null] ? nil : cached;
    }
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterEvaluateArchiveDownloadURL(
            downloadURL, sourceURL, isGitHub);
    NSString *assetKey = LCUpdaterCanonicalArchiveURLString(
        policy.resolvedURL ?: downloadURL);
    [cache setObject:assetKey ?: [NSNull null]
              forKey:key
                cost:key.length + assetKey.length];
    return assetKey;
}

/// Build a fresh index entry for a snapshot. Pure over the
/// snapshot's immutable library/matches and touches no
/// shared state, so it runs outside the lock (and a
/// same-thread re-entry can build a throwaway copy).
static LCUpdaterMatchIndexEntry *LCUpdaterMatchIndexBuild(
    LCUpdaterSnapshot *snapshot) {
    NSMutableArray<NSDictionary *> *candidates = [NSMutableArray array];
    NSMutableArray<LCSourceApp *> *candidateApps = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableIndexSet *>
        *candidateIndexes = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, LCSourceApp *> *firstByKey =
        [NSMutableDictionary dictionary];
    for (LCSourceApp *sourceApp in snapshot.library ?: @[]) {
        NSString *sourceKey =
            LCUpdaterTargetSourceKeyForSourceApp(sourceApp);
        if (sourceKey.length && !firstByKey[sourceKey]) {
            firstByKey[sourceKey] = sourceApp;
        }
        if (sourceApp.isGitHub) continue;
        for (LCSourceVersion *version in sourceApp.versions ?: @[]) {
            if (!version.downloadURL || !version.version.length) continue;
            NSString *assetKey = LCUpdaterCandidateAssetKey(
                version.downloadURL,
                version.sourceURL ?: sourceApp.sourceURL,
                sourceApp.isGitHub);
            if (!assetKey.length) continue;
            // Index under the normalized alias-space key:
            // alias source keys live in that space, and the
            // candidate's own sourceKey already is that
            // spelling (TargetSourceKey), normalized again
            // here so the two sides cannot drift.
            NSString *indexKey =
                LCUpdaterReleaseAliasNormalizedSourceKey(sourceKey)
                    ?: sourceKey;
            if (indexKey.length) {
                NSMutableIndexSet *indexes =
                    candidateIndexes[indexKey];
                if (!indexes) {
                    indexes = [NSMutableIndexSet indexSet];
                    candidateIndexes[indexKey] = indexes;
                }
                [indexes addIndex:candidates.count];
            }
            [candidates addObject:@{
                @"sourceKey": sourceKey,
                @"declaredVersion": version.version,
                @"declaredBuild": version.buildVersion ?: @"",
                @"assetKey": assetKey,
            }];
            [candidateApps addObject:sourceApp];
        }
    }
    // First match per installed bundle, updates before
    // up-to-date — the order the linear scan returned.
    NSMutableDictionary<NSString *, LCAppUpdateMatch *> *matchByBundle =
        [NSMutableDictionary dictionary];
    NSMutableArray<LCAppUpdateMatch *> *boundMatches =
        [NSMutableArray array];
    for (NSArray<LCAppUpdateMatch *> *group in
             @[snapshot.updates ?: @[], snapshot.upToDate ?: @[]]) {
        for (LCAppUpdateMatch *match in group) {
            NSString *bundle = LCTrimmedBundleIdentifier(
                match.installed.bundleIdentifier).lowercaseString;
            if (bundle.length && !matchByBundle[bundle]) {
                matchByBundle[bundle] = match;
            }
            if (match.bound && match.installed) {
                [boundMatches addObject:match];
            }
        }
    }
    NSMutableDictionary<NSString *, LCInstalledApp *>
        *installedByBundle = [NSMutableDictionary dictionary];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        NSString *bundle = LCTrimmedBundleIdentifier(
            app.bundleIdentifier).lowercaseString;
        if (bundle.length && !installedByBundle[bundle]) {
            installedByBundle[bundle] = app;
        }
    }
    LCUpdaterMatchIndexEntry *entry =
        [[LCUpdaterMatchIndexEntry alloc] init];
    entry.snapshot = snapshot;
    entry.candidates = candidates;
    entry.candidateApps = candidateApps;
    entry.candidateIndexesBySourceKey = candidateIndexes;
    entry.firstAppBySourceKey = firstByKey;
    entry.matchByBundle = matchByBundle;
    entry.installedByBundle = installedByBundle;
    entry.boundMatches = boundMatches;
    entry.boundCache = [NSMutableDictionary dictionary];
    entry.winnerCache = [NSMutableDictionary dictionary];
    return entry;
}

/// Timeout degrade: empty-but-valid entry (candidates nil
/// marks it degraded; claims ensure returns it untouched).
/// Sync callers resolve as no-match/no-installed for this
/// pass; the background build still publishes and the
/// ready notification drives the reload that corrects it.
/// Never stored in the LRU.
static LCUpdaterMatchIndexEntry *
LCUpdaterMatchIndexDegradedEntry(LCUpdaterSnapshot *snapshot) {
    LCUpdaterMatchIndexEntry *entry =
        [[LCUpdaterMatchIndexEntry alloc] init];
    entry.snapshot = snapshot;
    entry.candidateApps = @[];
    entry.candidateIndexesBySourceKey = @{};
    entry.firstAppBySourceKey = @{};
    entry.matchByBundle = @{};
    entry.installedByBundle = @{};
    entry.boundMatches = @[];
    entry.boundCache = [NSMutableDictionary dictionary];
    entry.winnerCache = [NSMutableDictionary dictionary];
    return entry;
}

/// Background index+claims build with ready notification
/// (defined with the scheduled-build registry below).
static void LCUpdaterMatchIndexScheduleBuild(
    LCUpdaterSnapshot *snapshot);
/// First-build size gates for the async path: below
/// these a synchronous build is cheaper than a degraded
/// pass + reload, and small-library callers keep exact
/// synchronous semantics.
static const NSUInteger kLCUpdaterMatchIndexAsyncMinLibrary = 512;
static const NSUInteger kLCUpdaterClaimsAsyncMinBound = 32;

static LCUpdaterMatchIndexEntry *LCUpdaterMatchIndexEnsure(
    LCUpdaterSnapshot *snapshot) {
    if (!snapshot) {
        return nil;
    }
    NSNumber *key = @((uintptr_t)snapshot);
    while (YES) {
        LCUpdaterMatchBuildState *build = nil;
        LCUpdaterMatchBuildState *waitFor = nil;
        BOOL scheduleAsync = NO;
        @synchronized (LCUpdaterMatchIndexLockToken()) {
            LCUpdaterMatchIndexEntry *cached =
                LCUpdaterMatchIndexEntryForSnapshot(snapshot);
            if (cached.candidates) {
                return cached;
            }
            waitFor = LCUpdaterMatchIndexBuilds[key];
            if (!waitFor) {
                if ([NSThread isMainThread] &&
                    snapshot.library.count >
                        kLCUpdaterMatchIndexAsyncMinLibrary) {
                    // First caller on the main thread used
                    // to build the whole 8000-app index
                    // synchronously (the wait-timeout degrade
                    // only helped later callers). Degrade
                    // this pass; the background build
                    // publishes and the ready notification
                    // drives the correcting reload.
                    scheduleAsync = YES;
                } else {
                    build = [[LCUpdaterMatchBuildState alloc]
                        initWithSnapshot:snapshot];
                    if (!LCUpdaterMatchIndexBuilds) {
                        LCUpdaterMatchIndexBuilds =
                            [NSMutableDictionary dictionary];
                    }
                    LCUpdaterMatchIndexBuilds[key] = build;
                }
            }
        }
        if (scheduleAsync) {
            LCUpdaterMatchIndexScheduleBuild(snapshot);
            return LCUpdaterMatchIndexDegradedEntry(snapshot);
        }
        if (waitFor) {
            if (waitFor.builderThread ==
                    [NSThread currentThread]) {
                LCLogDebug(@"MatchIndex re-entry during build; "
                             @"building uncached copy");
                return LCUpdaterMatchIndexBuild(snapshot);
            }
            BOOL mainThread = [NSThread isMainThread];
            BOOL alreadyTimedOut = NO;
            if (mainThread) {
                @synchronized (LCUpdaterMatchIndexLockToken()) {
                    alreadyTimedOut =
                        LCUpdaterMatchIndexTimedOutBuild == waitFor;
                }
            }
            if (alreadyTimedOut) {
                return LCUpdaterMatchIndexDegradedEntry(snapshot);
            }
            // Main thread: 50ms bound, then degrade (above).
            // Background: generous bound only as a stuck-
            // builder backstop; it normally finishes first.
            NSDate *deadline = [NSDate
                dateWithTimeIntervalSinceNow:
                    mainThread ? 0.05 : 10.0];
            if (![waitFor waitUntilFinishedBeforeDate:deadline]) {
                if (mainThread) {
                    @synchronized (LCUpdaterMatchIndexLockToken()) {
                        LCUpdaterMatchIndexTimedOutBuild = waitFor;
                    }
                }
                LCLogWarn(@"MatchIndex wait timed out "
                             @"(main=%d); degrading",
                             mainThread ? 1 : 0);
                return LCUpdaterMatchIndexDegradedEntry(snapshot);
            }
            // Re-check under the lock: normally built, but
            // LRU churn may have evicted it already, in
            // which case one waiter rebuilds.
            continue;
        }
        LCUpdaterMatchIndexEntry *published = nil;
        @try {
            LCUpdaterMatchIndexEntry *built =
                LCUpdaterMatchIndexBuild(snapshot);
            @synchronized (LCUpdaterMatchIndexLockToken()) {
                // Single-flight means no complete entry can
                // have appeared meanwhile; the check keeps
                // publish idempotent if that ever changes.
                LCUpdaterMatchIndexEntry *cached =
                    LCUpdaterMatchIndexEntryForSnapshot(snapshot);
                if (cached.candidates) {
                    published = cached;
                } else {
                    LCUpdaterMatchIndexStoreEntry(built);
                    published = built;
                }
            }
        } @finally {
            @synchronized (LCUpdaterMatchIndexLockToken()) {
                if (LCUpdaterMatchIndexBuilds[key] == build) {
                    [LCUpdaterMatchIndexBuilds
                        removeObjectForKey:key];
                }
            }
            [build finish];
        }
        return published;
    }
}

LCAppUpdateMatch *LCUpdaterMatchForBundleIdentifier(
    LCUpdaterSnapshot *snapshot, NSString *bundleIdentifier) {
    NSString *bundle = LCTrimmedBundleIdentifier(bundleIdentifier);
    if (!snapshot || bundle.length == 0) {
        return nil;
    }
    // matchByBundle is immutable once published.
    return LCUpdaterMatchIndexEnsure(snapshot)
        .matchByBundle[bundle.lowercaseString];
}


/// Same source listing? Pointer identity first, then stable
/// source key + app name + declared bundle (a status-page copy
/// of a library app is the same listing, not a different app
/// from the same source).
BOOL LCUpdaterSourceAppsSameListing(LCSourceApp *a,
                                           LCSourceApp *b) {
    if (!a || !b) {
        return NO;
    }
    if (a == b) {
        return YES;
    }
    return LCUpdaterListingIdentityMatches(
        LCUpdaterTargetSourceKeyForSourceApp(a), a.name,
        a.bundleIdentifier,
        LCUpdaterTargetSourceKeyForSourceApp(b), b.name,
        b.bundleIdentifier);
}

/// One claim entry: @{match, name, bundle} for a listing the
/// match attributes to, bucketed under that listing's source
/// key. A bound match claims its bound listing, and — when
/// alias attribution wins — its alias-winner listing; entries
/// stay in match order within each bucket, so the first
/// claiming match for a listing is the one the linear scan
/// returned.
static NSString *LCUpdaterClaimsBucketKey(
        NSString *sourceKey, NSString *bundleIdentifier) {
    return [NSString stringWithFormat:@"%@\n%@",
        sourceKey ?: @"",
        LCTrimmedBundleIdentifier(bundleIdentifier)
            .lowercaseString ?: @""];
}
static void LCUpdaterClaimsAdd(
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *>
        *claims,
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *>
        *claimsByBundle,
    NSMapTable<LCSourceApp *, NSDictionary *> *byListing,
    LCAppUpdateMatch *match, NSUInteger order, LCSourceApp *listing) {
    if (!listing) {
        return;
    }
    NSDictionary *claim = @{
        @"match": match,
        @"order": @(order),
        @"name": listing.name ?: @"",
        @"bundle": listing.bundleIdentifier ?: @"",
    };
    if (![byListing objectForKey:listing]) {
        [byListing setObject:claim forKey:listing];
    }
    NSString *sourceKey = LCUpdaterTargetSourceKeyForSourceApp(listing);
    if (!sourceKey.length) {
        return; // No bucket: SameListing matches empty keys
                // only by pointer identity, handled above.
    }
    NSMutableArray<NSDictionary *> *bucket = claims[sourceKey];
    if (!bucket) {
        bucket = [NSMutableArray array];
        claims[sourceKey] = bucket;
    }
    [bucket addObject:claim];
    NSString *bucketKey = LCUpdaterClaimsBucketKey(
        sourceKey, listing.bundleIdentifier);
    NSMutableArray<NSDictionary *> *subBucket =
        claimsByBundle[bucketKey];
    if (!subBucket) {
        subBucket = [NSMutableArray array];
        claimsByBundle[bucketKey] = subBucket;
    }
    [subBucket addObject:claim];
}

/// Build claims for an entry into fresh dictionaries,
/// outside the lock. The bound/winner caches are the
/// caller's: the entry's for the registered builder
/// (single-flight makes that exclusive), copies for a
/// same-thread re-entry.
static void LCUpdaterClaimsBuild(
    LCUpdaterSnapshot *snapshot,
    LCUpdaterMatchIndexEntry *entry,
    NSMutableDictionary<NSString *, NSDictionary *> *boundCache,
    NSMutableDictionary<NSString *, NSDictionary *> *winnerCache,
    NSUInteger aliasGeneration,
    NSDictionary<NSString *, NSArray<NSDictionary *> *> **outClaims,
    NSDictionary<NSString *, NSArray<NSDictionary *> *>
        **outClaimsByBundle,
    NSMapTable<LCSourceApp *, NSDictionary *> **outByListing) {
    // Resolution caches surviving claims rebuilds: the state
    // generation also bumps for changes that cannot move
    // attribution (ignore/follow/unlock), and rescanning the
    // library + evidence candidates for every bound match on
    // each such bump would reintroduce the hitch. Bound apps
    // are reused while the stored binding is unchanged;
    // alias winners while the alias generation is unchanged.
    // Both are snapshot-scoped (listings come from its
    // library) and captured before building, like the claims
    // generation, so a mid-build mutation rebuilds next time.
    if (entry.cacheAliasGeneration != aliasGeneration) {
        [winnerCache removeAllObjects];
        // Only the registered builder (entry's own cache)
        // records the clear; a re-entry copy must not claim
        // the entry's cache was cleared when it was not.
        if (winnerCache == entry.winnerCache) {
            entry.cacheAliasGeneration = aliasGeneration;
        }
    }
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *>
        *claims = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *>
        *claimsByBundle = [NSMutableDictionary dictionary];
    NSMapTable<LCSourceApp *, NSDictionary *> *byListing =
        [NSMapTable weakToStrongObjectsMapTable];
    // Bindings once for the whole build: per-match
    // appBindingForBundleIdentifier: re-sanitized the
    // entire store (and boundSourceApp re-read it again).
    NSDictionary<NSString *, NSDictionary *> *bindings =
        [[LCUpdaterService sharedService] appBindingsSnapshot];
    NSTimeInterval claimsStart =
        [NSDate timeIntervalSinceReferenceDate];
    NSUInteger subsetTotal = 0;
    NSUInteger order = 0;
    for (LCAppUpdateMatch *match in entry.boundMatches) {
        order++;
        // Cache keys normalized (trim + lowercase, the
        // bindings-store key space): spelling variants of
        // one bundle share one bound/winner entry instead
        // of rescanning per spelling.
        NSString *bundleKey = LCTrimmedBundleIdentifier(
            match.installed.bundleIdentifier).lowercaseString
            ?: @"";
        NSDictionary *binding = bundleKey.length
            ? LCSafeDictionary(bindings[bundleKey]) : nil;
        NSDictionary *cachedBound = boundCache[bundleKey];
        LCSourceApp *bound = nil;
        id cachedBinding = cachedBound[@"binding"];
        if (cachedBound &&
            ((cachedBinding == [NSNull null] && !binding) ||
             [cachedBinding isEqual:binding])) {
            bound = cachedBound[@"app"] == [NSNull null]
                ? nil : cachedBound[@"app"];
        } else {
            bound = [[LCUpdaterService sharedService]
                boundSourceAppForInstalledApp:match.installed
                                    inLibrary:snapshot.library ?: @[]
                                  withBinding:binding];
            boundCache[bundleKey] = @{
                @"binding": binding ?: [NSNull null],
                @"app": bound ?: [NSNull null],
            };
        }
        LCUpdaterClaimsAdd(claims, claimsByBundle, byListing, match, order, bound);
        // Alias-derived match: the single freshest proven
        // origin wins — most-recent GitHub alias vs freshest
        // JSON exact-asset evidence across the whole library,
        // ranked exactly as Service matching. An older fork
        // alias (GitHub or JSON) must not claim the app, and
        // a JSON source key shared by every listing never
        // reverse-matches without the exact proven asset. A
        // manual binding, or a fresher auto binding to
        // another source, outranks alias evidence.
        NSDictionary *cachedWinner = winnerCache[bundleKey];
        LCSourceApp *winnerApp = nil;
        NSString *winnerSourceKey = nil;
        NSTimeInterval winnerAt = 0;
        if (cachedWinner) {
            winnerApp = cachedWinner[@"app"] == [NSNull null]
                ? nil : cachedWinner[@"app"];
            winnerSourceKey = cachedWinner[@"sourceKey"] == [NSNull null]
                ? nil : cachedWinner[@"sourceKey"];
            winnerAt = [cachedWinner[@"at"] doubleValue];
        } else {
            winnerSourceKey =
                LCUpdaterInstalledReleaseAliasMostRecentSourceKeyWithRecordedAt(
                    match.installed.bundleIdentifier, &winnerAt);
            if (winnerSourceKey.length) {
                winnerApp = entry.firstAppBySourceKey[winnerSourceKey];
                if (!winnerApp) {
                    winnerSourceKey = nil;
                    winnerAt = 0;
                }
            }
            // Exact-asset evidence only over this bundle's
            // JSON alias sources: no JSON alias source means
            // no JSON evidence can exist (the alias key
            // embeds the source), so the scan is skipped
            // outright instead of walking all ~8000
            // candidates per bound match. With alias
            // sources, union their candidate indexes
            // (ascending, so evidence ranking/tie-breaks are
            // identical to the full scan) and scan only
            // that subset, mapping the winner back through
            // the global indexes.
            NSMutableIndexSet *subsetIndexes = nil;
            for (NSString *aliasSource in
                 LCUpdaterInstalledReleaseAliasSourceKeys(
                     match.installed.bundleIdentifier)) {
                if ([aliasSource hasPrefix:@"gh:"]) {
                    continue; // GitHub: most-recent path above
                }
                NSString *indexKey =
                    LCUpdaterReleaseAliasNormalizedSourceKey(
                        aliasSource) ?: aliasSource;
                NSIndexSet *indexes =
                    entry.candidateIndexesBySourceKey[indexKey];
                if (indexes.count) {
                    if (!subsetIndexes) {
                        subsetIndexes = [NSMutableIndexSet indexSet];
                    }
                    [subsetIndexes addIndexes:indexes];
                }
            }
            if (subsetIndexes.count) {
                NSMutableArray<NSDictionary *> *subset =
                    [NSMutableArray arrayWithCapacity:
                        subsetIndexes.count];
                NSMutableArray<NSNumber *> *globalIndexes =
                    [NSMutableArray arrayWithCapacity:
                        subsetIndexes.count];
                [subsetIndexes enumerateIndexesUsingBlock:
                    ^(NSUInteger index, __unused BOOL *stop) {
                    [subset addObject:entry.candidates[index]];
                    [globalIndexes addObject:@(index)];
                }];
                subsetTotal += subset.count;
                NSDictionary *evidence =
                    LCUpdaterInstalledReleaseAliasExactAssetEvidence(
                        match.installed.bundleIdentifier, subset);
                if (evidence) {
                    NSTimeInterval at =
                        [evidence[@"recordedAt"] doubleValue];
                    NSString *sourceKey = evidence[@"sourceKey"];
                    if (!winnerApp || at > winnerAt ||
                        (at == winnerAt &&
                         [sourceKey compare:winnerSourceKey] ==
                             NSOrderedAscending)) {
                        NSUInteger globalIndex = globalIndexes[
                            [evidence[@"index"]
                                unsignedIntegerValue]]
                            .unsignedIntegerValue;
                        winnerApp =
                            entry.candidateApps[globalIndex];
                        winnerSourceKey = sourceKey;
                        winnerAt = at;
                    }
                }
            }
            winnerCache[bundleKey] = @{
                @"app": winnerApp ?: [NSNull null],
                @"sourceKey": winnerSourceKey ?: [NSNull null],
                @"at": @(winnerAt),
            };
        }
        BOOL winnerClaims = winnerApp &&
            ([LCUpdaterBindingSourceKey(binding)
                 isEqualToString:winnerSourceKey] ||
             LCUpdaterAttributionPrefersAlias(
                 binding, winnerSourceKey, winnerAt));
        if (winnerClaims && winnerApp != bound) {
            LCUpdaterClaimsAdd(claims, claimsByBundle, byListing, match, order, winnerApp);
        }
    }
    // Device evidence for the deferred cross-snapshot
    // winner cache: B bound matches, C total candidates,
    // subset actually evidence-scanned, wall ms. If ms
    // stays small with subset << B*C, no further cache.
    LCLogDebug(@"ClaimsBuild B=%lu C=%lu subset=%lu %.1fms",
        (unsigned long)entry.boundMatches.count,
        (unsigned long)entry.candidates.count,
        (unsigned long)subsetTotal,
        ([NSDate timeIntervalSinceReferenceDate] -
            claimsStart) * 1000.0);
    *outClaims = claims;
    *outClaimsByBundle = claimsByBundle;
    *outByListing = byListing;
}

static LCUpdaterMatchIndexEntry *LCUpdaterClaimsEnsure(
    LCUpdaterSnapshot *snapshot) {
    if (!snapshot) {
        return nil;
    }
    LCUpdaterMatchIndexEntry *entry =
        LCUpdaterMatchIndexEnsure(snapshot);
    if (!entry.candidates) {
        // Degraded index (wait timeout): no claims build
        // on an empty entry; resolve falls back to the
        // declared-bundle path with empty maps.
        return entry;
    }
    NSNumber *key = @((uintptr_t)snapshot);
    while (YES) {
        // Captured before checking/building, as before: a
        // mutation mid-build leaves the stored generation
        // behind the current one and the next lookup
        // rebuilds instead of caching mixed state.
        NSUInteger generation =
            [[LCUpdaterService sharedService] stateGeneration];
        LCUpdaterMatchBuildState *build = nil;
        LCUpdaterMatchBuildState *waitFor = nil;
        BOOL scheduleAsync = NO;
        @synchronized (LCUpdaterMatchIndexLockToken()) {
            // >=, not ==: the generation is monotonic and
            // captured outside the lock, so the entry may
            // already hold claims newer than the capture.
            if (entry.claimsGeneration >= generation &&
                entry.claimsBySourceKey) {
                return entry;
            }
            waitFor = LCUpdaterClaimsBuilds[key];
            if (!waitFor) {
                if ([NSThread isMainThread] &&
                    entry.boundMatches.count >
                        kLCUpdaterClaimsAsyncMinBound) {
                    // Same first-caller hitch as the index
                    // layer: serve the entry as-is (stale or
                    // claim-less this pass) and build claims
                    // in the background; ready notification
                    // drives the correcting reload.
                    scheduleAsync = YES;
                } else {
                    build = [[LCUpdaterMatchBuildState alloc]
                        initWithSnapshot:snapshot];
                    if (!LCUpdaterClaimsBuilds) {
                        LCUpdaterClaimsBuilds =
                            [NSMutableDictionary dictionary];
                    }
                    LCUpdaterClaimsBuilds[key] = build;
                }
            }
        }
        if (scheduleAsync) {
            LCUpdaterMatchIndexScheduleBuild(snapshot);
            return entry;
        }
        if (waitFor) {
            if (waitFor.builderThread ==
                    [NSThread currentThread]) {
                // Re-entry from a build callee: resolve from
                // an uncached copy rather than deadlock.
                // Caches are copied so the outer build's
                // memoization is untouched.
                LCLogDebug(@"Claims re-entry during build; "
                             @"building uncached copy");
                LCUpdaterMatchIndexEntry *copy =
                    [[LCUpdaterMatchIndexEntry alloc] init];
                copy.snapshot = snapshot;
                copy.candidates = entry.candidates;
                copy.candidateApps = entry.candidateApps;
                copy.candidateIndexesBySourceKey =
                    entry.candidateIndexesBySourceKey;
                copy.firstAppBySourceKey =
                    entry.firstAppBySourceKey;
                copy.matchByBundle = entry.matchByBundle;
                copy.installedByBundle = entry.installedByBundle;
                copy.boundMatches = entry.boundMatches;
                copy.boundCache = [entry.boundCache mutableCopy];
                copy.winnerCache = [entry.winnerCache mutableCopy];
                copy.cacheAliasGeneration =
                    entry.cacheAliasGeneration;
                NSDictionary<NSString *,
                             NSArray<NSDictionary *> *> *claims = nil;
                NSDictionary<NSString *,
                             NSArray<NSDictionary *> *>
                    *claimsByBundle = nil;
                NSMapTable<LCSourceApp *, NSDictionary *>
                    *byListing = nil;
                LCUpdaterClaimsBuild(
                    snapshot, copy, copy.boundCache,
                    copy.winnerCache,
                    LCUpdaterInstalledReleaseAliasGeneration(),
                    &claims, &claimsByBundle, &byListing);
                copy.claimsGeneration = generation;
                copy.claimsBySourceKey = claims;
                copy.claimsBySourceKeyAndBundle = claimsByBundle;
                copy.claimsByListing = byListing;
                return copy;
            }
            BOOL mainThread = [NSThread isMainThread];
            BOOL alreadyTimedOut = NO;
            if (mainThread) {
                @synchronized (LCUpdaterMatchIndexLockToken()) {
                    alreadyTimedOut =
                        LCUpdaterClaimsTimedOutBuild == waitFor;
                }
            }
            if (alreadyTimedOut) {
                return entry;
            }
            NSDate *deadline = [NSDate
                dateWithTimeIntervalSinceNow:
                    mainThread ? 0.05 : 10.0];
            if (![waitFor waitUntilFinishedBeforeDate:deadline]) {
                if (mainThread) {
                    @synchronized (LCUpdaterMatchIndexLockToken()) {
                        LCUpdaterClaimsTimedOutBuild = waitFor;
                    }
                }
                LCLogWarn(@"Claims wait timed out "
                             @"(main=%d); degrading",
                             mainThread ? 1 : 0);
                // Entry without fresh claims: resolve uses
                // declared-bundle fallback this pass; the
                // builder still publishes for the next one.
                return entry;
            }
            // Re-check: the builder published for its entry,
            // which may differ from this caller's if the
            // LRU evicted and recreated it meanwhile; then
            // one waiter builds for the live entry. A
            // generation bump during the wait also lands
            // here and rebuilds.
            continue;
        }
        @try {
            NSDictionary<NSString *,
                         NSArray<NSDictionary *> *> *claims = nil;
            NSDictionary<NSString *,
                         NSArray<NSDictionary *> *>
                *claimsByBundle = nil;
            NSMapTable<LCSourceApp *, NSDictionary *>
                *byListing = nil;
            LCUpdaterClaimsBuild(
                snapshot, entry, entry.boundCache,
                entry.winnerCache,
                LCUpdaterInstalledReleaseAliasGeneration(),
                &claims, &claimsByBundle, &byListing);
            @synchronized (LCUpdaterMatchIndexLockToken()) {
                entry.claimsGeneration = generation;
                entry.claimsBySourceKey = claims;
                entry.claimsBySourceKeyAndBundle = claimsByBundle;
                entry.claimsByListing = byListing;
            }
        } @finally {
            @synchronized (LCUpdaterMatchIndexLockToken()) {
                if (LCUpdaterClaimsBuilds[key] == build) {
                    [LCUpdaterClaimsBuilds removeObjectForKey:key];
                }
            }
            [build finish];
        }
        return entry;
    }
}

/// Match + installed for a source app in one pass (#32):
/// binding/alias attribution first, declared bundle-ID
/// last — mirroring Service matching. A fork declaring
/// the correct bundle must not claim an app bound/aliased
/// to the official source, and a JSON listing attributes
/// by exact proven asset, never by its shared source key
/// alone. Installed falls back to the declared bundle
/// only when that app is not attributed to another
/// source, or every source declaring the bundle would
/// claim it on its detail page.
static void LCUpdaterResolveSourceAppWithEntry(
    LCUpdaterMatchIndexEntry *entry, LCSourceApp *app,
    LCAppUpdateMatch **outMatch, LCInstalledApp **outInstalled) {
    if (outMatch) {
        *outMatch = nil;
    }
    if (outInstalled) {
        *outInstalled = nil;
    }
    if (!entry || !app) {
        return;
    }
    NSString *sourceKey = LCUpdaterTargetSourceKeyForSourceApp(app);
    NSDictionary *pointerClaim = nil;
    NSArray<NSDictionary *> *bucket = nil;
    @synchronized (LCUpdaterMatchIndexLockToken()) {
        // Capture under the lock: a generation bump may swap
        // the claims on another thread. The captured bucket
        // and claim are immutable and scanned outside it.
        pointerClaim = [entry.claimsByListing objectForKey:app];
        if (sourceKey.length) {
            // Sub-bucket by normalized bundle when present
            // (identity requires bundle equality, so no
            // matching claim lives outside it); fall back
            // to the source bucket for entries built
            // before the sub-index existed.
            bucket = entry.claimsBySourceKeyAndBundle
                ? entry.claimsBySourceKeyAndBundle[
                      LCUpdaterClaimsBucketKey(
                          sourceKey, app.bundleIdentifier)]
                : entry.claimsBySourceKey[sourceKey];
        }
    }
    LCAppUpdateMatch *match = nil;
    if (sourceKey.length) {
        for (NSDictionary *claim in bucket ?: @[]) {
            // Bucket already pins the source key; name/bundle
            // decide, exactly as SameListing did. Bucket order
            // is match order, but an exact-object claim from
            // an earlier match outranks a later bucket claim.
            if (pointerClaim &&
                [pointerClaim[@"order"] unsignedIntegerValue] <
                    [claim[@"order"] unsignedIntegerValue]) {
                match = pointerClaim[@"match"];
                break;
            }
            if (LCUpdaterListingIdentityMatches(
                    sourceKey, claim[@"name"], claim[@"bundle"],
                    sourceKey, app.name, app.bundleIdentifier)) {
                match = claim[@"match"];
                break;
            }
        }
    }
    if (!match) {
        match = pointerClaim[@"match"];
    }
    LCAppUpdateMatch *declared = nil;
    NSString *bundle = nil;
    if (!match || (outInstalled && !match.installed)) {
        bundle = LCTrimmedBundleIdentifier(app.bundleIdentifier);
        declared = bundle.length
            ? entry.matchByBundle[bundle.lowercaseString] : nil;
    }
    if (!match) {
        // The installed app is attributed to another source
        // (binding/alias above did not claim this listing):
        // a correct declared bundle alone must not claim it.
        match = declared.bound ? nil : declared;
    }
    if (outMatch) {
        *outMatch = match;
    }
    if (outInstalled) {
        if (match.installed) {
            *outInstalled = match.installed;
        } else if (!declared.bound && bundle.length) {
            *outInstalled =
                entry.installedByBundle[bundle.lowercaseString];
        }
    }
}

static void LCUpdaterResolveSourceApp(
    LCUpdaterSnapshot *snapshot, LCSourceApp *app,
    LCAppUpdateMatch **outMatch, LCInstalledApp **outInstalled) {
    if (!snapshot || !app) {
        if (outMatch) { *outMatch = nil; }
        if (outInstalled) { *outInstalled = nil; }
        return;
    }
    LCUpdaterResolveSourceAppWithEntry(
        LCUpdaterClaimsEnsure(snapshot), app,
        outMatch, outInstalled);
}

NSString * const LCUpdaterMatchIndexDidBecomeReadyNotification =
    @"LCUpdaterMatchIndexDidBecomeReady";

/// Scheduled background builds, keyed snapshot-address:
/// generation, guarded by the match index lock. The build
/// block retains the snapshot until the key is removed,
/// so its address cannot be recycled under a live key.
static NSMutableSet<NSString *> *LCUpdaterMatchIndexScheduled;

/// Single-flight background index+claims build. Also
/// prewarms the library-by-bundle index so detail /
/// fallback first use does not scan on the main thread.
/// Posts the ready notification once an index is
/// published; if the build degraded (another builder
/// still running), no post — the next caller reschedules
/// instead of reload-looping on a not-ready index.
static void LCUpdaterMatchIndexScheduleBuild(
        LCUpdaterSnapshot *snapshot) {
    if (!snapshot) {
        return;
    }
    NSUInteger generation =
        [[LCUpdaterService sharedService] stateGeneration];
    NSString *key = [NSString stringWithFormat:@"%p:%lu",
        (void *)snapshot, (unsigned long)generation];
    BOOL schedule = NO;
    @synchronized (LCUpdaterMatchIndexLockToken()) {
        if (!LCUpdaterMatchIndexScheduled) {
            LCUpdaterMatchIndexScheduled = [NSMutableSet set];
        }
        if (![LCUpdaterMatchIndexScheduled containsObject:key]) {
            [LCUpdaterMatchIndexScheduled addObject:key];
            schedule = YES;
        }
    }
    if (!schedule) {
        return;
    }
    dispatch_async(
        dispatch_get_global_queue(
            QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            LCUpdaterClaimsEnsure(snapshot);
            (void)LCUpdaterLibraryAppsByBundleKey(snapshot);
        } @finally {
            @synchronized (LCUpdaterMatchIndexLockToken()) {
                [LCUpdaterMatchIndexScheduled
                    removeObject:key];
            }
        }
        BOOL ready = NO;
        @synchronized (LCUpdaterMatchIndexLockToken()) {
            ready = LCUpdaterMatchIndexEntryForSnapshot(
                        snapshot).candidates != nil;
        }
        if (!ready) {
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter]
                postNotificationName:
                    LCUpdaterMatchIndexDidBecomeReadyNotification
                              object:snapshot];
        });
    });
}

LCUpdaterMatchLookupState
LCUpdaterMatchAndInstalledForSourceAppIfReady(
    LCUpdaterSnapshot *snapshot, LCSourceApp *app,
    LCAppUpdateMatch **outMatch,
    LCInstalledApp **outInstalled) {
    if (outMatch) { *outMatch = nil; }
    if (outInstalled) { *outInstalled = nil; }
    if (!snapshot || !app) {
        return LCUpdaterMatchLookupStateUnavailable;
    }
    NSUInteger generation =
        [[LCUpdaterService sharedService] stateGeneration];
    LCUpdaterMatchIndexEntry *entry = nil;
    BOOL ready = NO;
    @synchronized (LCUpdaterMatchIndexLockToken()) {
        entry = LCUpdaterMatchIndexEntryForSnapshot(snapshot);
        ready = entry.candidates && entry.claimsBySourceKey &&
            entry.claimsGeneration >= generation;
    }
    if (ready) {
        // Claims may swap to a newer generation between
        // the peek and the resolve; WithEntry captures
        // the bucket under the lock, so either generation
        // resolves consistently.
        LCUpdaterResolveSourceAppWithEntry(
            entry, app, outMatch, outInstalled);
        return LCUpdaterMatchLookupStateReady;
    }
    LCUpdaterMatchIndexScheduleBuild(snapshot);
    return LCUpdaterMatchLookupStatePending;
}

LCAppUpdateMatch *LCUpdaterMatchForSourceApp(
    LCUpdaterSnapshot *snapshot, LCSourceApp *app) {
    LCAppUpdateMatch *match = nil;
    LCUpdaterResolveSourceApp(snapshot, app, &match, NULL);
    return match;
}

LCInstalledApp *LCUpdaterInstalledAppForSourceApp(
    LCUpdaterSnapshot *snapshot, LCSourceApp *app) {
    LCInstalledApp *installed = nil;
    LCUpdaterResolveSourceApp(snapshot, app, NULL, &installed);
    return installed;
}

void LCUpdaterMatchAndInstalledForSourceApp(
    LCUpdaterSnapshot *snapshot, LCSourceApp *app,
    LCAppUpdateMatch **outMatch, LCInstalledApp **outInstalled) {
    LCUpdaterResolveSourceApp(snapshot, app, outMatch, outInstalled);
}


/// Bundle identity to key an install/detail flow by for a
/// source app: the installed app's bundle when one is matched
/// (bound X over declared Y/nil), else the declared bundle.
NSString *LCUpdaterEffectiveBundleForSourceApp(
    LCSourceApp *app, LCInstalledApp *installed) {
    return installed.bundleIdentifier.length
        ? installed.bundleIdentifier : app.bundleIdentifier;
}

static LCSourceStatus *LCUpdaterFirstWarningStatus(LCUpdaterSnapshot *snapshot) {
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
        if (status.errorMessage.length || status.usedCache) { return status; }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
        if (status.errorMessage.length || status.usedCache) { return status; }
    }
    return nil;
}

static NSString * const kReopenHintShownKey = @"LCAppUpdaterReopenHintShown";

// Combined table header for the main tabs: a warning button naming the failing/cached sources when there is one
// (tapping it opens THAT source's detail page, not just the list); and,
// the first time the
// plugin is ever opened, a one-line hint that long-pressing LC's bottom tab
// bar reopens it (shown once, then the flag is set).
NSString *LCUpdaterSourceWarningText(
    LCUpdaterSnapshot *snapshot,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap) {
    NSUInteger warningCount = LCUpdaterSourceWarningCount(snapshot);
    if (warningCount == 0) { return nil; }
    LCSourceStatus *first = LCUpdaterFirstWarningStatus(snapshot);
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map =
        displayMap ?: LCUpdaterSourceDisplayMap(snapshot);
    NSString *firstName =
        LCUpdaterDisplayIdentityForStatus(first, map).wideDisplayName;
    // Toast-short (Hui 2026-12-26): name + state only, the
    // stale-results detail stays on the source detail page.
    // Long names middle-truncate so the state stays visible.
    if (warningCount == 1 && firstName.length) {
        NSString *name = firstName;
        if (name.length > 16) {
            NSRange head = [name rangeOfComposedCharacterSequencesForRange:
                NSMakeRange(0, 8)];
            NSRange tail = [name rangeOfComposedCharacterSequencesForRange:
                NSMakeRange(name.length - 7, 7)];
            name = [NSString stringWithFormat:@"%@…%@",
                [name substringWithRange:head],
                [name substringWithRange:tail]];
        }
        return first.usedCache
            ? LCLocalizedFormat(@"%@ · using cache", name)
            : LCLocalizedFormat(@"%@ · load failed", name);
    }
    // Cache wording only when every warning source is
    // actually serving cache; none/mixed cache is a load
    // failure (the old text claimed cache unconditionally).
    // Reuses existing localized fragments: no new keys.
    NSUInteger cacheCount = 0;
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
        if ((status.errorMessage.length || status.usedCache) &&
            status.usedCache) {
            cacheCount++;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
        if ((status.errorMessage.length || status.usedCache) &&
            status.usedCache) {
            cacheCount++;
        }
    }
    if (cacheCount == warningCount) {
        return LCLocalizedFormat(@"%lu sources failed · cache",
            (unsigned long)warningCount);
    }
    return LCLocalizedFormat(@"%@ · load failed",
        LCLocalizedFormat(@"%lu sources",
            (unsigned long)warningCount));
}

/// Weak host reference for queued toasts: the queue entry
/// used to retain the host view, so a toast queued behind
/// another kept a dead page alive and then blocked the
/// queue for its full blocked-host retry budget (8s)
/// against a view no longer in any window.
@interface LCUpdaterWeakViewHolder : NSObject
@property (nonatomic, weak) UIView *view;
@end
@implementation LCUpdaterWeakViewHolder
@end

/// Toast button: explicit shadowPath, refreshed in
/// layoutSubviews when bounds change. Without a path the
/// compositor derives the shadow from the alpha mask on
/// every frame content moves under the toast.
@interface LCUpdaterToastButton : UIButton
@end
@implementation LCUpdaterToastButton
/// Pill is ~29pt tall, under the 44pt touch floor:
/// expand the hit region vertically (tap-to-dismiss
/// only; the pill floats over list content, and the
/// expansion stays inside the 24pt gap above the capsule).
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return CGRectContainsPoint(
        CGRectInset(self.bounds, -8, -8), point);
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    if (size.width <= 0 || size.height <= 0) {
        return;
    }
    CGPathRef path = self.layer.shadowPath;
    if (!path ||
        !CGSizeEqualToSize(
            CGPathGetBoundingBox(path).size, size)) {
        self.layer.shadowPath = [UIBezierPath
            bezierPathWithRoundedRect:self.bounds
                         cornerRadius:self.layer.cornerRadius]
            .CGPath;
    }
}
@end

static UIView *LCUpdaterCurrentToast;
/// Generic sheet the showing toast floats over, if any:
/// its bottom-button row, not the capsule behind it, sets
/// the toast's Y (see LCUpdaterToastSheetBottomConstant).
static __weak UIView *LCUpdaterCurrentToastSheetView;
static NSLayoutConstraint *LCUpdaterCurrentToastBottomConstraint;
static NSLayoutConstraint *LCUpdaterCurrentToastWidthConstraint;
static NSMutableArray<NSMutableDictionary *> *LCUpdaterToastQueue;
static BOOL LCUpdaterToastShowing;
static LCUpdaterToastStyle LCUpdaterCurrentToastStyle;
static NSString *LCUpdaterCurrentToastText;
/// Operation the showing toast is bound to (Progress
/// pairing); nil for unbound toasts.
static NSString *LCUpdaterCurrentToastOperation;
static NSString *LCUpdaterCurrentToastActionTitle;
static LCUpdaterToastAction LCUpdaterCurrentToastAction;
static NSUInteger LCUpdaterToastGeneration;
// In-flight (blocked-host retry) toast: not on screen yet,
// so Current* are still nil; tracked separately so dedupe
// and progress preemption cover the retry window too
// (Antigravity review 2026-12-26).
static NSString *LCUpdaterPendingToastText;
static LCUpdaterToastStyle LCUpdaterPendingToastStyle;
static NSString *LCUpdaterPendingToastOperation;
static NSString *LCUpdaterPendingToastActionTitle;
static LCUpdaterToastAction LCUpdaterPendingToastAction;
static NSMutableArray<LCUpdaterToastOutcome> *LCUpdaterPendingToastOutcomes;
/// TTL deadline of the pending toast: blocked-host retries
/// must not outlive it and surface stale.
static NSTimeInterval LCUpdaterPendingToastDeadline;
static NSUInteger LCUpdaterPendingToastGeneration;
static NSTimeInterval LCUpdaterCurrentToastDeadline;
/// Last keyboard frame in screen coordinates; seeded from
/// the keyboard window at first registration (a keyboard
/// already open before the first toast fires no
/// notification for it).
static CGRect LCUpdaterToastKeyboardFrame;
static BOOL LCUpdaterToastKeyboardKnown;
static void LCUpdaterFinishCurrentToast(void);

static NSString *LCUpdaterToastDisplayText(NSString *text);
static void LCUpdaterShowToastAttempt(UIView *hostView, NSString *text,
                                      LCUpdaterToastStyle style,
                                      NSString *actionTitle,
                                      LCUpdaterToastAction action,
                                      NSUInteger attempt,
                                      NSUInteger generation);
/// YES while an outcome callback is running. Outcomes fire
/// synchronously (callers record bookkeeping on YES), but a
/// callback that re-enters the toast API mid-fire used to
/// mutate queue/pending state the firing path had not
/// settled yet (purge enumeration, attach generation,
/// evict index). Re-entrant toast calls defer to the next
/// main-queue turn instead (see the entry points); the
/// outcome itself still runs exactly once, synchronously.
static BOOL LCUpdaterToastFiringOutcomes;
/// Fire every outcome once with `shown`, then empty the
/// list. Main queue only (all toast state is).
static void LCUpdaterToastFireOutcomes(
        NSMutableArray<LCUpdaterToastOutcome> *outcomes,
        BOOL shown) {
    if (!outcomes.count) { return; }
    NSArray<LCUpdaterToastOutcome> *fire = [outcomes copy];
    [outcomes removeAllObjects];
    BOOL wasFiring = LCUpdaterToastFiringOutcomes;
    LCUpdaterToastFiringOutcomes = YES;
    for (LCUpdaterToastOutcome outcome in fire) {
        outcome(shown);
    }
    LCUpdaterToastFiringOutcomes = wasFiring;
}
static void LCUpdaterToastFireOutcome(
        LCUpdaterToastOutcome outcome, BOOL shown) {
    if (!outcome) { return; }
    LCUpdaterToastFireOutcomes(
        [NSMutableArray arrayWithObject:outcome], shown);
}
/// Queue-wait TTL by style: progress goes stale fast;
/// warnings stay true until the next snapshot, so they
/// get longer than a result behind a full queue.
static NSTimeInterval LCUpdaterToastTTL(LCUpdaterToastStyle style) {
    switch (style) {
        case LCUpdaterToastStyleProgress: return 20;
        case LCUpdaterToastStyleWarning: return 30;
        default: return 12;
    }
}
static BOOL LCUpdaterToastSameOperation(NSString *a, NSString *b) {
    return a == b || [a isEqualToString:b];
}
static CGFloat LCUpdaterToastSheetBottomConstant(UIView *sheetView,
                                                 UIView *window);
/// Topmost presented controller in the window, or nil
/// when nothing is presented above the root.
static UIViewController *LCUpdaterToastTopPresentedController(
        UIWindow *window) {
    UIViewController *root = window.rootViewController;
    UIViewController *top = root;
    while (top.presentedViewController) {
        top = top.presentedViewController;
    }
    return top == root ? nil : top;
}
/// UIMenu / context-menu / popover presentations are not
/// sheets: their presented view is the small menu frame
/// (top-anchored for the sort/filter buttons), so the
/// sheet-Y formula (sheet bottom minus button clearance)
/// teleported the toast to the top of the menu for as
/// long as it stayed open (device video 2026-12-27).
/// The private class names all carry Menu/Popover; the
/// frame check is the belt to that suspenders — a real
/// sheet a toast must clear reaches the lower half of
/// the window.
static BOOL LCUpdaterToastIsMenuController(
        UIViewController *controller) {
    if (!controller) {
        return NO;
    }
    NSString *name = NSStringFromClass([controller class]);
    if ([name containsString:@"Menu"] ||
        [name containsString:@"Popover"]) {
        return YES;
    }
    // Public API: a popover's content controller is a
    // plain business VC whose name says nothing.
    if ([controller.presentationController
            isKindOfClass:
                [UIPopoverPresentationController class]]) {
        return YES;
    }
    if (!controller.isViewLoaded) {
        // Reading .view here would force loadView early;
        // an unloaded presented controller has no frame
        // to judge and the callers gate on view.window.
        return NO;
    }
    UIView *view = controller.view;
    UIWindow *window = view.window;
    if (!window) {
        return NO;
    }
    CGRect frame = [view convertRect:view.bounds
                              toView:window];
    return CGRectGetMaxY(frame) <
        CGRectGetHeight(window.bounds) * 0.5;
}
/// Controllers a toast must never float over: card alert /
/// waiting / download / confirm cards and system pickers.
/// One list for the attach check and the covered-toast
/// recheck. Unlock and onboarding are deliberately NOT
/// here (unlike the presentation-busy transient list): a
/// toast is non-modal, the sheet-Y logic floats it clear
/// of their bottom buttons, and the unlock double-tap
/// feedback toast must be visible over the active unlock
/// card instead of retrying behind it and surfacing stale
/// after it dismisses.
static BOOL LCUpdaterToastBlockedByController(
        UIViewController *controller) {
    if (!controller) {
        return NO;
    }
    // Own transient cards (minus unlock/onboarding, see
    // above) plus the shared system list the busy verdict
    // uses — one system list, no drift. Own classes
    // resolved once: this runs on every cover recheck
    // (4/s while a toast shows).
    static NSArray<Class> *ownClasses;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<Class> *classes = [NSMutableArray array];
        for (Class cls in @[
                 NSClassFromString(@"LCUpdaterWaitingViewController"),
                 [LCUpdaterDownloadProgressViewController class],
                 [LCUpdaterConfirmInstallViewController class]]) {
            [classes addObject:cls];
        }
        ownClasses = classes;
    });
    if ([controller isKindOfClass:
            [LCUpdaterCardAlertController class]]) {
        return YES;
    }
    for (Class cls in ownClasses) {
        if ([controller isKindOfClass:cls]) {
            return YES;
        }
    }
    return LCUpdaterPresenterIsSystemTransient(controller);
}
/// The sheet whose bottom buttons the toast must clear:
/// the topmost presented controller that is a real sheet,
/// walking DOWN past menus/popovers/search/root. Taking
/// only the chain top dropped the real sheet when a menu
/// opened over it, and the toast fell back to the capsule
/// anchor over that sheet's buttons (agy review
/// 2026-12-27). Nil when nothing sheet-like is up.
static UIViewController *LCUpdaterToastEffectiveSheetController(
        UIWindow *window) {
    UIViewController *controller =
        LCUpdaterToastTopPresentedController(window);
    while (controller) {
        if (!controller.isBeingDismissed &&
            !LCUpdaterToastIsMenuController(controller) &&
            ![controller isKindOfClass:
                [UISearchController class]] &&
            ![controller.restorationIdentifier
                isEqualToString:@"LCUpdaterRoot"] &&
            controller.isViewLoaded &&
            controller.view.window) {
            return controller;
        }
        controller = controller.presentingViewController;
        if (controller == window.rootViewController) {
            return nil;
        }
    }
    return nil;
}
void LCUpdaterRefreshToastBottomConstant(void) {
    UIView *toast = LCUpdaterCurrentToast;
    if (!toast || !toast.superview ||
        !LCUpdaterCurrentToastBottomConstraint) {
        return;
    }
    // Recheck what is presented NOW, not only the sheet
    // captured when the toast appeared: a sheet presented
    // afterwards covered the toast (window subview under
    // the presentation) or left its Y computed for the
    // capsule behind the sheet, over the sheet's buttons.
    UIViewController *topPresented =
        LCUpdaterToastTopPresentedController(toast.window);
    BOOL chainBlocked = NO;
    for (UIViewController *c = toast.window.rootViewController;
         c; c = c.presentedViewController) {
        if (!c.isBeingDismissed &&
            LCUpdaterToastBlockedByController(c)) {
            chainBlocked = YES; break;
        }
    }
    if (chainBlocked) {
        // A transient card / picker took the screen: the
        // toast ends instead of floating over (or hiding
        // under) it and resurfacing stale afterwards.
        LCUpdaterFinishCurrentToast();
        return;
    }
    UIViewController *sheetController =
        LCUpdaterToastEffectiveSheetController(toast.window);
    UIView *sheetView = sheetController.view;
    LCUpdaterCurrentToastSheetView = sheetView;
    if (toast.superview.subviews.lastObject != toast) {
        [toast.superview bringSubviewToFront:toast];
    }
    CGFloat constant = sheetView
        ? LCUpdaterToastSheetBottomConstant(sheetView,
                                            toast.superview)
        : LCUpdaterToastBottomConstantForHostView(toast.superview);
    if (LCUpdaterToastKeyboardKnown &&
        !CGRectIsEmpty(LCUpdaterToastKeyboardFrame) &&
        toast.window) {
        // Keyboard frame is in screen coordinates; convert
        // into the host (window) instead of assuming the
        // window spans the screen (split view / Stage
        // Manager pushed the toast off the top). Only a
        // docked keyboard lifts the toast: full-width-ish
        // and reaching the window's bottom edge. A floating
        // keyboard must not shove it up.
        CGRect kb = [toast.superview
            convertRect:LCUpdaterToastKeyboardFrame
            fromCoordinateSpace:UIScreen.mainScreen.coordinateSpace];
        CGRect bounds = toast.superview.bounds;
        BOOL docked = CGRectGetWidth(kb) >=
                CGRectGetWidth(bounds) * 0.8 &&
            CGRectGetMaxY(kb) >= CGRectGetHeight(bounds) - 2 &&
            CGRectGetMinY(kb) < CGRectGetHeight(bounds) &&
            CGRectGetHeight(kb) > 0;
        if (docked) {
            CGFloat safeBottomY = CGRectGetHeight(bounds) -
                toast.superview.safeAreaInsets.bottom;
            CGFloat keyboardConstant =
                CGRectGetMinY(kb) - 16 - safeBottomY;
            constant = MIN(constant, keyboardConstant);
        }
    }
    {
        // Never push the toast off the top (tall keyboard /
        // small window): its bottom stays low enough that
        // the whole pill is below the safe-area top. Before
        // first layout bounds height is 0 and a flat 32pt
        // estimate under-clamped a multi-line warning (up
        // to 4 lines) off the top for its whole showing;
        // measure the fitting height at the capped width.
        CGFloat safeBottomY =
            CGRectGetHeight(toast.superview.bounds) -
            toast.superview.safeAreaInsets.bottom;
        CGFloat height = CGRectGetHeight(toast.bounds);
        if (height <= 0) {
            CGFloat hostWidth =
                CGRectGetWidth(toast.superview.bounds);
            CGFloat maxWidth = MIN(300.0,
                hostWidth > 48 ? hostWidth - 48 : 300.0);
            height = ceil([toast sizeThatFits:
                CGSizeMake(maxWidth, CGFLOAT_MAX)].height);
        }
        height = MAX(height, 32);
        CGFloat minConstant =
            toast.superview.safeAreaInsets.top + 16 + height -
            safeBottomY;
        constant = MAX(constant, minConstant);
    }
    if (fabs(LCUpdaterCurrentToastBottomConstraint.constant -
             constant) > 0.5) {
        // One line per Y change: the menu-teleport bug
        // (2026-12-27) had no numbers to show which
        // presented controller drove the constant.
        LCLogDebug(@"Toast Y %.1f -> %.1f top=%@ sheet=%@",
            LCUpdaterCurrentToastBottomConstraint.constant,
            constant,
            topPresented
                ? NSStringFromClass([topPresented class])
                : @"(none)",
            sheetView
                ? NSStringFromCGRect([sheetView
                      convertRect:sheetView.bounds
                           toView:toast.superview])
                : @"(none)");
        LCUpdaterCurrentToastBottomConstraint.constant = constant;
    }
    // Rotation / resize: max width was captured at show
    // time from the then-current host width, so a toast
    // shown in portrait kept its narrow cap (or overflowed
    // its label wrap) in landscape. Refresh runs on
    // container layout, which rotation triggers; recompute
    // the same formula here. Size caps unchanged.
    if (LCUpdaterCurrentToastWidthConstraint &&
        [toast isKindOfClass:[UIButton class]]) {
        CGFloat hostWidth =
            CGRectGetWidth(toast.superview.bounds);
        CGFloat maxWidth = MIN(300.0,
            hostWidth > 48 ? hostWidth - 48 : 300.0);
        if (fabs(LCUpdaterCurrentToastWidthConstraint.constant -
                 maxWidth) > 0.5) {
            LCUpdaterCurrentToastWidthConstraint.constant =
                maxWidth;
            ((UIButton *)toast).titleLabel
                .preferredMaxLayoutWidth =
                maxWidth - 24 - 15 - 6;
        }
    }
}
/// While a toast shows, recheck coverage periodically:
/// container layout (the other Refresh caller) does not
/// run when a sheet presents over the toast, so without
/// this the recheck above would never fire for exactly
/// the case it exists for. Generation-scoped: finishing
/// or replacing the toast stops the chain.
static __weak UIViewController *LCUpdaterToastRecheckLastTop;
static CGRect LCUpdaterToastRecheckLastSheetFrame;
static CGRect LCUpdaterToastRecheckLastHostBounds;
static CGFloat LCUpdaterToastRecheckLastHostSafeBottom;
static CGFloat LCUpdaterToastRecheckLastToastHeight;
static BOOL LCUpdaterToastRecheckLastDismissing;
static NSString *LCUpdaterToastRecheckLastCategory;
static NSUInteger LCUpdaterToastRecheckLastGeneration;
static void LCUpdaterToastScheduleCoverRecheck(
        NSUInteger generation) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(0.25 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            if (generation != LCUpdaterToastGeneration ||
                !LCUpdaterCurrentToast) {
                return;
            }
            // Same-state gate for the sheet case: same top
            // controller, same dismissal state, same sheet
            // frame, toast still frontmost, same host
            // geometry — the refresh would recompute the
            // identical constant and write nothing (its
            // write is already >0.5-gated). The no-sheet
            // case always refreshes: its constant also
            // depends on capsule anchor state this file
            // cannot see. A newly presented (blocking)
            // controller changes the top identity, so cover
            // detection timing is unchanged.
            UIView *toast = LCUpdaterCurrentToast;
            UIViewController *top =
                LCUpdaterToastTopPresentedController(toast.window);
            BOOL gated = NO;
            CGRect sheetFrame = CGRectZero;
            if (top && top.view.window && toast.superview &&
                !LCUpdaterToastIsMenuController(top) &&
                ![top isKindOfClass:[UISearchController class]] &&
                ![top.restorationIdentifier
                    isEqualToString:@"LCUpdaterRoot"]) {
                sheetFrame = [top.view
                    convertRect:top.view.bounds
                         toView:toast.superview];
                // Category joins the gate: the sheet
                // clearance scales with Dynamic Type (M2),
                // so a category change must recompute Y
                // even when the sheet frame has not moved.
                gated = LCUpdaterToastRecheckLastGeneration == generation &&
                    [LCUpdaterToastRecheckLastCategory isEqualToString:
                        UIApplication.sharedApplication
                            .preferredContentSizeCategory ?: @""] &&
                    LCUpdaterToastRecheckLastTop == top &&
                    LCUpdaterToastRecheckLastDismissing == top.isBeingDismissed &&
                    CGRectEqualToRect(sheetFrame, LCUpdaterToastRecheckLastSheetFrame) &&
                    CGRectEqualToRect(toast.superview.bounds,
                                      LCUpdaterToastRecheckLastHostBounds) &&
                    toast.superview.safeAreaInsets.bottom ==
                        LCUpdaterToastRecheckLastHostSafeBottom &&
                    CGRectGetHeight(toast.bounds) ==
                        LCUpdaterToastRecheckLastToastHeight &&
                    toast.superview.subviews.lastObject == toast;
            }
            if (!gated) {
                LCUpdaterRefreshToastBottomConstant();
                LCUpdaterToastRecheckLastGeneration = generation;
                LCUpdaterToastRecheckLastTop = top;
                LCUpdaterToastRecheckLastDismissing = top.isBeingDismissed;
                LCUpdaterToastRecheckLastCategory =
                    UIApplication.sharedApplication
                        .preferredContentSizeCategory ?: @"";
                LCUpdaterToastRecheckLastSheetFrame = sheetFrame;
                LCUpdaterToastRecheckLastHostBounds = toast.superview.bounds;
                LCUpdaterToastRecheckLastHostSafeBottom =
                    toast.superview.safeAreaInsets.bottom;
                LCUpdaterToastRecheckLastToastHeight =
                    toast.superview
                        ? CGRectGetHeight(toast.bounds) : 0;
            }
            if (generation == LCUpdaterToastGeneration &&
                LCUpdaterCurrentToast) {
                LCUpdaterToastScheduleCoverRecheck(generation);
            }
        });
}
static void LCUpdaterToastAdvanceQueue(void) {
    if (LCUpdaterToastShowing || !LCUpdaterToastQueue.count) {
        return;
    }
    NSMutableDictionary *next = nil;
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    while (LCUpdaterToastQueue.count) {
        NSMutableDictionary *candidate =
            LCUpdaterToastQueue.firstObject;
        [LCUpdaterToastQueue removeObjectAtIndex:0];
        NSTimeInterval ttl = LCUpdaterToastTTL(
            (LCUpdaterToastStyle)[candidate[@"style"] integerValue]);
        if (now - [candidate[@"enqueuedAt"] doubleValue] <= ttl) {
            next = candidate; break;
        }
        LCLogWarn(@"Toast dropped (stale): %@",
                     candidate[@"text"]);
        LCUpdaterToastFireOutcomes(candidate[@"outcomes"], NO);
    }
    if (!next) { return; }
    LCUpdaterToastShowing = YES;
    LCUpdaterPendingToastText = next[@"text"];
    LCUpdaterPendingToastStyle =
        (LCUpdaterToastStyle)[next[@"style"] integerValue];
    LCUpdaterPendingToastOperation = next[@"operation"];
    LCUpdaterPendingToastActionTitle = next[@"actionTitle"];
    LCUpdaterPendingToastAction = next[@"action"];
    LCUpdaterPendingToastOutcomes = next[@"outcomes"];
    LCUpdaterPendingToastDeadline =
        [next[@"enqueuedAt"] doubleValue] +
        LCUpdaterToastTTL(LCUpdaterPendingToastStyle);
    NSUInteger generation = ++LCUpdaterPendingToastGeneration;
    LCUpdaterWeakViewHolder *hostHolder = next[@"host"];
    LCUpdaterShowToastAttempt(hostHolder.view, next[@"text"],
                              LCUpdaterPendingToastStyle,
                              LCUpdaterPendingToastActionTitle,
                              LCUpdaterPendingToastAction,
                              0, generation);
}

/// View a toast may attach to right now, or nil when it
/// must wait: no window yet, or the topmost presented
/// controller is a card alert / system picker / transient
/// card / mid-dismissal — attaching there lost the toast
/// silently when that controller went away (document
/// picker callbacks fired while the picker was still up).
static UIView *LCUpdaterToastHostView(UIView *hostView) {
    if (!hostView.window) {
        return nil;
    }
    // Background-scene window: attaching there shows the
    // toast nowhere while its expiry runs unseen. Retry
    // (bounded by TTL) until the scene is foreground.
    UISceneActivationState sceneState =
        hostView.window.windowScene.activationState;
    if (hostView.window.windowScene &&
        sceneState != UISceneActivationStateForegroundActive &&
        sceneState != UISceneActivationStateForegroundInactive) {
        return nil;
    }
    UIViewController *top = hostView.window.rootViewController;
    while (top.presentedViewController) {
        UIViewController *presented = top.presentedViewController;
        if (presented.isBeingDismissed ||
            LCUpdaterToastBlockedByController(presented)) {
            return nil;
        }
        if (LCUpdaterToastIsMenuController(presented)) {
            // Menu over the page: attach to the page/window
            // as usual, never into the menu's own view.
            // (After the blocked check: a small centered
            // alert also fails the frame test.)
            break;
        }
        top = presented;
    }
    if (top.isBeingDismissed || !top.view.window) {
        return nil;
    }
    if (top.view != hostView &&
        ![hostView isDescendantOfView:top.view]) {
        return top.view;
    }
    return hostView;
}

/// Toast bottom constant (against the window safe-area
/// bottom) clearing a generic sheet's bottom-button row:
/// container 16 + button row (scaled 48, matching the
/// cards' >= LCScaledValue(48) row height) + gap 16 above
/// the sheet's safe-area bottom. A fixed 48 under-cleared
/// at large Dynamic Type and the toast ate button taps
/// (route-D M2). The capsule-anchored Y is
/// computed for the page behind the sheet and landed the
/// toast over the sheet's own bottom buttons, intercepting
/// their taps. The manager sheet (LCUpdaterRoot) keeps
/// the capsule anchor: the capsule is inside it.
static CGFloat LCUpdaterToastSheetBottomConstant(UIView *sheetView,
                                                 UIView *window) {
    CGRect sheetInWindow =
        [sheetView convertRect:sheetView.bounds toView:window];
    CGFloat clearance = sheetView.safeAreaInsets.bottom +
        16 + LCScaledValue(48) + 16;
    CGFloat toastBottomY =
        CGRectGetMaxY(sheetInWindow) - clearance;
    CGFloat safeBottomY = CGRectGetHeight(window.bounds) -
        window.safeAreaInsets.bottom;
    return toastBottomY - safeBottomY;
}

/// Window to rehost a toast whose host page is gone, or
/// nil when no normal-level window can take it. Prefer
/// the foreground-active scene's key window, then any
/// foreground-active window, then any key window: the
/// first window enumerated can belong to a background
/// scene, where the toast would show nowhere (or on the
/// wrong display) while blocking the queue.
static UIView *LCUpdaterToastFallbackHostView(void) {
    UIView *best = nil;
    NSInteger bestScore = -1;
    for (UIScene *scene in
         UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        BOOL foregroundActive =
            scene.activationState ==
                UISceneActivationStateForegroundActive;
        for (UIWindow *window in
             ((UIWindowScene *)scene).windows) {
            if (window.hidden || !window.rootViewController ||
                window.windowLevel != UIWindowLevelNormal) {
                continue;
            }
            // Foreground only: a background scene's key
            // window used to win when nothing was active,
            // and the toast expired unseen there.
            if (!foregroundActive &&
                scene.activationState !=
                    UISceneActivationStateForegroundInactive) {
                continue;
            }
            NSInteger score = (foregroundActive ? 2 : 0) +
                (window.isKeyWindow ? 1 : 0);
            if (score > bestScore) {
                bestScore = score;
                best = window;
            }
        }
    }
    return best;
}

void LCUpdaterShowToast(UIView *hostView, NSString *text) {
    LCUpdaterShowToastStyled(hostView, text,
                             LCUpdaterToastStyleWarning);
}
void LCUpdaterShowToastOnController(UIViewController *controller,
                                    NSString *text,
                                    LCUpdaterToastStyle style) {
    LCUpdaterShowToastOnControllerWithOperation(controller, text,
                                                style, nil);
}
void LCUpdaterShowToastOnControllerWithOperation(
        UIViewController *controller, NSString *text,
        LCUpdaterToastStyle style, NSString *operationID) {
    if (!controller) { return; }
    if (![NSThread isMainThread]) {
        // Resolving navigationController/view is UIKit work;
        // callers include background completions.
        __weak UIViewController *weakController = controller;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterShowToastOnControllerWithOperation(
                weakController, text, style, operationID);
        });
        return;
    }
    UIView *host = controller.navigationController.view
        ?: controller.view;
    LCUpdaterShowToastStyledWithOperation(host, text, style,
                                          operationID, nil);
}
void LCUpdaterShowRefreshResultToast(
        UIViewController *controller,
        LCUpdaterSnapshot *snapshot) {
    if (!controller) { return; }
    NSString *warning = snapshot
        ? LCUpdaterSourceWarningText(snapshot, nil) : nil;
    if (!snapshot) {
        LCUpdaterShowToastOnController(controller,
            LCLocalized(@"Refresh failed"),
            LCUpdaterToastStyleWarning);
    } else if (warning.length) {
        // Some source failed / served cache: "Refreshed"
        // success claimed a clean refresh that did not
        // happen. Same text the source-warning toast uses,
        // so the two dedupe into one.
        LCUpdaterShowToastOnController(controller, warning,
                                       LCUpdaterToastStyleWarning);
    } else {
        LCUpdaterShowToastOnController(controller,
            LCLocalized(@"Refreshed"), LCUpdaterToastStyleSuccess);
    }
}
void LCUpdaterShowToastGlobal(NSString *text,
                              LCUpdaterToastStyle style) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterShowToastGlobal(text, style);
        });
        return;
    }
    UIView *host = LCUpdaterToastFallbackHostView();
    if (host) {
        LCUpdaterShowToastStyled(host, text, style);
    }
}
/// A result drops its own operation's still-queued
/// progress toast: "Checking…" after "Up to date" is
/// stale news. Same for that progress toast still
/// retrying against a blocked host: cancel it so the
/// result is not stuck behind its retry budget. Other
/// operations' progress is untouched.
/// Returns YES when the pending (blocked-host retry)
/// progress toast was purged: that frees the showing slot,
/// so the result that purged it must take the queue head
/// (the showing-progress preempt condition cannot see it —
/// purging already cleared Showing/current).
static BOOL LCUpdaterToastPurgeQueuedProgress(NSString *operationID) {
    NSMutableArray<NSMutableDictionary *> *kept =
        [NSMutableArray array];
    NSMutableArray<LCUpdaterToastOutcome> *purgedOutcomes =
        [NSMutableArray array];
    for (NSMutableDictionary *queued in LCUpdaterToastQueue) {
        if ([queued[@"style"] integerValue] ==
                LCUpdaterToastStyleProgress &&
            LCUpdaterToastSameOperation(queued[@"operation"],
                                        operationID)) {
            [purgedOutcomes addObjectsFromArray:
                queued[@"outcomes"] ?: @[]];
            [queued[@"outcomes"] removeAllObjects];
        } else {
            [kept addObject:queued];
        }
    }
    LCUpdaterToastQueue = kept;
    BOOL purgedPending = NO;
    if (LCUpdaterPendingToastText &&
        !LCUpdaterCurrentToast &&
        LCUpdaterPendingToastStyle == LCUpdaterToastStyleProgress &&
        LCUpdaterToastSameOperation(LCUpdaterPendingToastOperation,
                                    operationID)) {
        purgedPending = YES;
        LCUpdaterPendingToastGeneration++;
        LCUpdaterPendingToastText = nil;
        LCUpdaterPendingToastOperation = nil;
        LCUpdaterPendingToastActionTitle = nil;
        LCUpdaterPendingToastAction = nil;
        [purgedOutcomes addObjectsFromArray:
            LCUpdaterPendingToastOutcomes ?: @[]];
        LCUpdaterPendingToastOutcomes = nil;
        LCUpdaterToastShowing = NO;
    }
    // State settled first, outcomes last: a callback must
    // never observe (or mutate) a half-purged queue.
    LCUpdaterToastFireOutcomes(purgedOutcomes, NO);
    return purgedPending;
}

/// A result preempts its own operation's showing progress
/// toast instead of queueing behind its full duration:
/// the update check finishing just after "Checking…"
/// appeared made "Up to date" arrive seconds late (Hui
/// 2026-12-26, toast always half a beat slow). Finishing
/// advances the queue. Returns YES when it preempted.
static BOOL LCUpdaterToastPreemptShowingProgress(
        NSString *operationID) {
    if (LCUpdaterToastShowing && LCUpdaterCurrentToast &&
        LCUpdaterCurrentToastStyle == LCUpdaterToastStyleProgress &&
        LCUpdaterToastSameOperation(LCUpdaterCurrentToastOperation,
                                    operationID)) {
        LCUpdaterFinishCurrentToast();
        return YES;
    }
    return NO;
}
void LCUpdaterToastEndProgress(NSString *operationID) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterToastEndProgress(operationID);
        });
        return;
    }
    if (LCUpdaterToastFiringOutcomes) {
        // Re-entrant call from an outcome callback: defer
        // until the firing path has settled its state.
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterToastEndProgress(operationID);
        });
        return;
    }
    if (!LCUpdaterToastQueue) {
        LCUpdaterToastQueue = [NSMutableArray array];
    }
    LCUpdaterToastPurgeQueuedProgress(operationID);
    if (!LCUpdaterToastPreemptShowingProgress(operationID)) {
        LCUpdaterToastAdvanceQueue();
    }
}

void LCUpdaterShowToastStyled(UIView *hostView, NSString *text,
                              LCUpdaterToastStyle style) {
    LCUpdaterShowToastStyledWithOperation(hostView, text, style,
                                          nil, nil);
}
static void LCUpdaterShowToastCore(
        UIView *hostView, NSString *text,
        LCUpdaterToastStyle style, NSString *operationID,
        NSString *actionTitle, LCUpdaterToastAction action,
        LCUpdaterToastOutcome outcome);
void LCUpdaterShowToastStyledWithOperation(
        UIView *hostView, NSString *text,
        LCUpdaterToastStyle style, NSString *operationID,
        LCUpdaterToastOutcome outcome) {
    LCUpdaterShowToastCore(hostView, text, style, operationID,
                           nil, nil, outcome);
}
void LCUpdaterShowToastWithAction(
        UIView *hostView, NSString *text,
        LCUpdaterToastStyle style, NSString *actionTitle,
        LCUpdaterToastAction action,
        LCUpdaterToastOutcome outcome) {
    LCUpdaterShowToastCore(hostView, text, style, nil,
                           actionTitle, action, outcome);
}
static void LCUpdaterShowToastCore(
        UIView *hostView, NSString *text,
        LCUpdaterToastStyle style, NSString *operationID,
        NSString *actionTitle, LCUpdaterToastAction action,
        LCUpdaterToastOutcome outcome) {
    if (!hostView || !text.length) {
        if (outcome) {
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterToastFireOutcome(outcome, NO);
            });
        }
        return;
    }
    if (!NSThread.isMainThread) {
        __weak UIView *weakHost = hostView;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *strongHost = weakHost;
            if (strongHost) {
                LCUpdaterShowToastCore(
                    strongHost, text, style, operationID,
                    actionTitle, action, outcome);
            } else if (outcome) {
                LCUpdaterToastFireOutcome(outcome, NO);
            }
        });
        return;
    }
    if (LCUpdaterToastFiringOutcomes) {
        // Re-entrant call from an outcome callback: defer
        // until the firing path has settled its state.
        __weak UIView *weakHost = hostView;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *strongHost = weakHost;
            if (strongHost) {
                LCUpdaterShowToastCore(
                    strongHost, text, style, operationID,
                    actionTitle, action, outcome);
            } else if (outcome) {
                LCUpdaterToastFireOutcome(outcome, NO);
            }
        });
        return;
    }
    // Serial queue: a new toast never overwrites the one on
    // screen (a success used to erase a warning mid-read).
    // Warnings jump ahead of queued success/info toasts.
    if (!LCUpdaterToastQueue) {
        LCUpdaterToastQueue = [NSMutableArray array];
    }
    static dispatch_once_t keyboardOnce;
    dispatch_once(&keyboardOnce, ^{
        NSNotificationCenter *center =
            NSNotificationCenter.defaultCenter;
        [center addObserverForName:
            UIKeyboardWillChangeFrameNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(NSNotification *note) {
                LCUpdaterToastKeyboardFrame = [note.userInfo[
                    UIKeyboardFrameEndUserInfoKey] CGRectValue];
                LCUpdaterToastKeyboardKnown = YES;
                LCUpdaterRefreshToastBottomConstant();
            }];
        [center addObserverForName:
            UIKeyboardWillHideNotification
            object:nil queue:NSOperationQueue.mainQueue
            usingBlock:^(__unused NSNotification *note) {
                LCUpdaterToastKeyboardFrame = CGRectZero;
                LCUpdaterToastKeyboardKnown = YES;
                LCUpdaterRefreshToastBottomConstant();
            }];
        // Seed: a keyboard already open before the first
        // toast fired its notifications before this observer
        // existed, so the first toast landed under it. The
        // keyboard lives in its own window; read its frame
        // once (class-name check only, no private calls).
        // Later changes arrive via the notifications above.
        for (UIScene *scene in
             UIApplication.sharedApplication.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            for (UIWindow *window in
                 ((UIWindowScene *)scene).windows) {
                NSString *name = NSStringFromClass(window.class);
                if (!window.hidden && window.alpha > 0 &&
                    [name containsString:@"Keyboard"] &&
                    CGRectGetHeight(window.frame) > 0 &&
                    CGRectGetHeight(window.frame) <
                        UIScreen.mainScreen.bounds.size.height *
                            0.75) {
                    LCUpdaterToastKeyboardFrame = window.frame;
                    LCUpdaterToastKeyboardKnown = YES;
                }
            }
        }
    });
    NSTimeInterval now = NSDate.timeIntervalSinceReferenceDate;
    // Dedupe first: the same message on screen, in the
    // blocked-host retry window, or queued adds nothing
    // but queue latency for whatever follows it.
    // Style is part of the identity: the same words as a
    // warning must not be swallowed by a showing/queued
    // info toast (it preempts it below instead).
    // Operation is part of the identity too: two checks'
    // "Checking…" must not merge, or the first result
    // would leave the second operation with no progress
    // (and its result nothing to preempt).
    NSString *displayText = LCUpdaterToastDisplayText(text);
    BOOL dedupeCurrent =
        ([text isEqualToString:LCUpdaterCurrentToastText] ||
         [displayText isEqualToString:
             LCUpdaterToastDisplayText(
                 LCUpdaterCurrentToastText ?: @"")]) &&
        style == LCUpdaterCurrentToastStyle &&
        LCUpdaterToastSameOperation(LCUpdaterCurrentToastOperation,
                                    operationID) &&
        LCUpdaterToastSameOperation(
            LCUpdaterCurrentToastActionTitle, actionTitle);
    BOOL dedupePending = !dedupeCurrent &&
        ([text isEqualToString:LCUpdaterPendingToastText] ||
         [displayText isEqualToString:
             LCUpdaterToastDisplayText(
                 LCUpdaterPendingToastText ?: @"")]) &&
        style == LCUpdaterPendingToastStyle &&
        LCUpdaterToastSameOperation(LCUpdaterPendingToastOperation,
                                    operationID) &&
        LCUpdaterToastSameOperation(
            LCUpdaterPendingToastActionTitle, actionTitle);
    NSMutableDictionary *dedupeQueued = nil;
    if (!dedupeCurrent && !dedupePending) {
        for (NSMutableDictionary *queued in LCUpdaterToastQueue) {
            if (([text isEqualToString:queued[@"text"]] ||
                 [displayText isEqualToString:
                     LCUpdaterToastDisplayText(
                         queued[@"text"] ?: @"")]) &&
                style == (LCUpdaterToastStyle)
                    [queued[@"style"] integerValue] &&
                LCUpdaterToastSameOperation(queued[@"operation"],
                                            operationID) &&
                LCUpdaterToastSameOperation(
                    queued[@"actionTitle"], actionTitle)) {
                dedupeQueued = queued;
                break;
            }
        }
    }
    if (dedupeCurrent || dedupePending || dedupeQueued) {
        // The duplicate adds nothing, but a result still
        // purges its operation's queued progress toasts and
        // preempts a showing one: returning here used to
        // leave "Checking…" on screen / queued ahead of the
        // already-queued result it was stale against.
        // Renew, never shorten: a repeated event extends
        // the showing toast (the old flat now+2.5 cut a
        // 7 s warning repeated early down to 2.5 s), and
        // refreshes the queued/pending TTL so the repeat
        // is not dropped as stale.
        if (dedupeCurrent) {
            NSTimeInterval renew = style ==
                    LCUpdaterToastStyleProgress ? 90.0
                : style == LCUpdaterToastStyleWarning ? 3.5 : 2.5;
            LCUpdaterCurrentToastDeadline =
                MAX(LCUpdaterCurrentToastDeadline, now + renew);
            LCUpdaterToastFireOutcome(outcome, YES);
        } else if (dedupePending) {
            LCUpdaterPendingToastDeadline =
                MAX(LCUpdaterPendingToastDeadline,
                    now + LCUpdaterToastTTL(style));
            if (outcome) {
                if (!LCUpdaterPendingToastOutcomes) {
                    LCUpdaterPendingToastOutcomes =
                        [NSMutableArray array];
                }
                [LCUpdaterPendingToastOutcomes addObject:outcome];
            }
        } else {
            dedupeQueued[@"enqueuedAt"] = @(now);
            if (outcome) {
                [dedupeQueued[@"outcomes"] addObject:outcome];
            }
        }
        if (style != LCUpdaterToastStyleProgress) {
            LCUpdaterToastPurgeQueuedProgress(operationID);
            // Move the queued duplicate to the head so
            // preempting progress shows it next, not an
            // older queued toast. (Purge may have removed
            // it only if it was progress; it is not.)
            if (dedupeQueued &&
                [LCUpdaterToastQueue containsObject:dedupeQueued]) {
                [LCUpdaterToastQueue removeObject:dedupeQueued];
                [LCUpdaterToastQueue insertObject:dedupeQueued
                                          atIndex:0];
            }
            if (!LCUpdaterToastPreemptShowingProgress(operationID)) {
                LCUpdaterToastAdvanceQueue();
            }
        }
        return;
    }
    BOOL purgedPendingProgress =
        style != LCUpdaterToastStyleProgress &&
        LCUpdaterToastPurgeQueuedProgress(operationID);
    if (LCUpdaterToastQueue.count >= 5) {
        if (style == LCUpdaterToastStyleWarning) {
            // Warnings jump the queue but do not grow it
            // without bound: evict the oldest non-warning,
            // drop the new one when five warnings wait.
            NSUInteger evict = NSNotFound;
            for (NSUInteger i = 0;
                 i < LCUpdaterToastQueue.count; i++) {
                if ([LCUpdaterToastQueue[i][@"style"]
                        integerValue] !=
                    LCUpdaterToastStyleWarning) {
                    evict = i;
                    break;
                }
            }
            if (evict == NSNotFound) {
                LCLogWarn(@"Toast dropped (queue full): %@",
                             text);
                LCUpdaterToastFireOutcome(outcome, NO);
                LCUpdaterToastAdvanceQueue();
                return;
            }
            // Remove before firing: the evict index must not
            // be re-read after a callback ran.
            NSMutableArray<LCUpdaterToastOutcome> *evicted =
                LCUpdaterToastQueue[evict][@"outcomes"];
            [LCUpdaterToastQueue removeObjectAtIndex:evict];
            LCUpdaterToastFireOutcomes(evicted, NO);
        } else {
            LCLogWarn(@"Toast dropped (queue full): %@", text);
            LCUpdaterToastFireOutcome(outcome, NO);
            LCUpdaterToastAdvanceQueue();
            return;
        }
    }
    LCUpdaterWeakViewHolder *hostHolder =
        [[LCUpdaterWeakViewHolder alloc] init];
    hostHolder.view = hostView;
    NSMutableArray<LCUpdaterToastOutcome> *outcomes =
        [NSMutableArray array];
    if (outcome) { [outcomes addObject:outcome]; }
    NSMutableDictionary *entry = [@{
        @"host": hostHolder, @"text": text,
        @"style": @(style), @"enqueuedAt": @(now),
        @"outcomes": outcomes} mutableCopy];
    if (operationID) { entry[@"operation"] = operationID; }
    if (actionTitle.length && action) {
        entry[@"actionTitle"] = actionTitle;
        entry[@"action"] = [action copy];
    }
    if (purgedPendingProgress) {
        // The purge freed the showing slot: this result is
        // next, not behind older queued toasts (it used to
        // append to the tail and could TTL-expire there).
        [LCUpdaterToastQueue insertObject:entry atIndex:0];
    } else if (style == LCUpdaterToastStyleWarning) {
        NSUInteger insertAt = LCUpdaterToastQueue.count;
        for (NSUInteger i = 0; i < LCUpdaterToastQueue.count; i++) {
            if ([LCUpdaterToastQueue[i][@"style"] integerValue] !=
                    LCUpdaterToastStyleWarning) {
                insertAt = i;
                break;
            }
        }
        [LCUpdaterToastQueue insertObject:entry atIndex:insertAt];
    } else if (style != LCUpdaterToastStyleProgress &&
               LCUpdaterToastShowing &&
               LCUpdaterCurrentToastStyle ==
                   LCUpdaterToastStyleProgress &&
               LCUpdaterToastSameOperation(
                   LCUpdaterCurrentToastOperation, operationID)) {
        // Result preempts its operation's progress: it must
        // be next, not behind older queued toasts.
        [LCUpdaterToastQueue insertObject:entry atIndex:0];
    } else {
        [LCUpdaterToastQueue addObject:entry];
    }
    if (style != LCUpdaterToastStyleProgress &&
        LCUpdaterToastPreemptShowingProgress(operationID)) {
        return;
    }
    LCUpdaterToastAdvanceQueue();
}


/// Toast copy compression (Hui 2026-12-26): long sentences
/// truncate mid-word in the 340pt pill. Map known long
/// messages to noun+state shorts at presentation only —
/// modal/status/log keep the full text, and the toast's
/// accessibility label keeps the original. Keys are the
/// English source strings; comparison goes through
/// LCLocalized so both languages match.
static NSString *LCUpdaterToastDisplayText(NSString *text) {
    static NSDictionary<NSString *, NSString *> *exact;
    static NSArray<NSArray<NSString *> *> *formats;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        exact = @{
            @"Checking for Updates…": @"Checking…",
            @"Another operation is in progress. Please try again later.":
                @"Busy, try later",
            @"Enter an https API base URL without credentials, query, or fragment. The previous setting was kept.":
                @"Invalid API URL",
            @"Allow notifications for LiveContainer in system Settings to receive update alerts.":
                @"Notifications off",
            @"This GitHub repository is no longer in the source list. Go back and refresh.":
                @"Repo removed · refresh",
            @"That UDID does not look valid. Check it and try again.":
                @"Invalid UDID",
            @"Unlocked. Refresh the source to download.":
                @"Unlocked",
            @"There is no log to export yet.": @"No log yet",
            @"This tweak's update source changed. Please check for updates again.":
                @"Source changed · recheck",
            @"Invalid repository name. Enter owner/repo or a GitHub repository URL.":
                @"Invalid repo name",
            @"Configure a GitHub token first (Settings > GitHub > Edit), then enable Cloud Sync.":
                @"Token needed first",
            @"Configure a token first, then verify the connection.":
                @"Token needed first",
            @"GitHub returned incomplete account information. Please try again later.":
                @"Account info incomplete",
            @"The token belongs to a different account than the configured one. Check the account or token.":
                @"Token account mismatch",
            @"Takes effect the next time the app launches.":
                @"Next launch",
            @"Language applies the next time the plugin is opened.":
                @"Language: next open",
            @"A GitHub token is required for Cloud Sync.":
                @"Token needed for sync",
            @"The GitHub token was rejected. Check the token in Settings.":
                @"Token rejected",
            @"The GitHub token cannot access Gists. Give the token the Gist permission and try again.":
                @"Token lacks Gist access",
            @"GitHub rate limit reached. Cloud Sync will retry later.":
                @"Rate limited · retry later",
            @"Cloud Sync could not reach GitHub. Check the connection and try again.":
                @"Sync: no connection",
            @"The sync password is wrong, or the cloud copy was changed on another device.":
                @"Wrong sync password",
            @"The sync password is too weak.": @"Password too weak",
            @"There is no cloud merge waiting for confirmation. Enable Cloud Sync again.":
                @"No merge pending",
            @"The cloud copy is not valid sync data.":
                @"Cloud copy invalid",
            @"The sync data is too large.": @"Sync data too large",
            @"Another device's clock is far ahead. Its timestamps were limited during sync.":
                @"Clock skew limited",
            @"The sync key is unavailable on this device. Enable Cloud Sync again with your password.":
                @"Sync key unavailable",
            @"Some synced settings could not be applied on this device.":
                @"Some settings not applied",
            @"Cloud Sync is off, but the cloud copy could not be deleted.":
                @"Off · cloud copy kept",
            @"Cloud Sync failed. Please try again.": @"Sync failed",
            @"The sync data has too many entries. Cloud Sync stopped so entries are not deleted.":
                @"Too many sync entries",
            @"The cloud copy is in a public Gist. Cloud Sync only uses a private Gist; delete the public copy or reset Cloud Sync.":
                @"Public Gist copy found",
            @"Multiple cloud sync copies were found. The most recently updated private copy is used.":
                @"Multiple sync copies",
            @"Multiple cloud sync copies were found. This device keeps using its current copy and has not deleted the others, which may include a public copy. Enable Cloud Sync again with your sync password to merge them, delete the other LCAppUpdater sync Gists in GitHub, or change the sync password, reset, or delete the cloud copy to remove them.":
                @"Multiple sync copies · kept current",
            @"The sync key could not be saved in the Keychain. It is kept in memory only, so you will need your password after restarting the app.":
                @"Key in memory only",
            @"Cloud Sync is off, but the saved sync key could not be removed from the Keychain.":
                @"Off · key kept",
            @"The cloud copy was not found for this GitHub account. Check the token account, then enable Cloud Sync again to create a new copy.":
                @"Cloud copy not found",
            @"Settings changed during sync and will be pushed on the next sync.":
                @"Changes push next sync",
            @"Some changes on this device were overwritten by newer changes from another device during sync.":
                @"Newer changes won",
            @"The cloud copy could not be verified after pushing. Cloud Sync will check again on the next sync.":
                @"Sync verify pending",
            @"The new cloud copy is in use, but an older cloud copy could not be deleted and may still open with the old password. Delete the older LCAppUpdater sync Gist in GitHub, or change the password again.":
                @"Old cloud copy remains",
        };
        formats = @[
            @[@"No repository matching %@ was found on GitHub.",
              @"No match: %@"],
            @[@"Connected, current account: %@", @"Connected: %@"],
            @[@"The cloud copy contains sync entries this version cannot read (%@). Cloud Sync stopped so they are not deleted.",
              @"Unreadable sync entries"],
            @[@"A local sync entry cannot be synced (%@) and also exists in the cloud copy. Cloud Sync stopped so neither copy is overwritten.",
              @"Sync entry conflict"],
            @[@"A local sync entry cannot be synced and was left out (%@). It stays on this device only.",
              @"Entry left out of sync"],
            @[@"The sync data is too large. Largest: %@. Remove some synced items and try again.",
              @"Sync data too large"],
        ];
    });
    for (NSString *key in exact) {
        if ([text isEqualToString:LCLocalized(key)]) {
            return LCLocalized(exact[key]);
        }
    }
    for (NSArray<NSString *> *pair in formats) {
        NSString *format = LCLocalized(pair[0]);
        NSRange slot = [format rangeOfString:@"%@"];
        if (slot.location == NSNotFound) { continue; }
        NSString *head = [format substringToIndex:slot.location];
        NSString *tail = [format substringFromIndex:
            slot.location + slot.length];
        if (head.length && [text hasPrefix:head] &&
            (!tail.length || [text hasSuffix:tail]) &&
            text.length >= head.length + tail.length) {
            NSString *detail = [text substringWithRange:NSMakeRange(
                head.length,
                text.length - head.length - tail.length)];
            if (detail.length > 14) {
                NSRange cut = [detail
                    rangeOfComposedCharacterSequencesForRange:
                        NSMakeRange(0, 14)];
                detail = [[detail substringWithRange:cut]
                    stringByAppendingString:@"…"];
            }
            return LCLocalizedFormat(pair[1], detail);
        }
    }
    // "Title: <long message>" success combos: compress the
    // message half when it is a known long string.
    NSRange colon = [text rangeOfString:@": "];
    if (colon.location != NSNotFound && colon.location < 24) {
        NSString *rest = [text substringFromIndex:
            colon.location + colon.length];
        NSString *shortRest = LCUpdaterToastDisplayText(rest);
        if (![shortRest isEqualToString:rest]) {
            return [NSString stringWithFormat:@"%@ · %@",
                [text substringToIndex:colon.location], shortRest];
        }
    }
    return text;
}

/// Dismiss the showing toast and advance the queue at
/// fade-out start, not completion: serializing on the
/// 0.25s fade added dead time between every pair. The
/// generation bump invalidates the pending expiry timer.
static void LCUpdaterFinishCurrentToast(void) {
    UIView *toast = LCUpdaterCurrentToast;
    if (!toast) { return; }
    LCUpdaterToastGeneration++;
    LCUpdaterCurrentToast = nil;
    LCUpdaterCurrentToastBottomConstraint = nil;
    LCUpdaterCurrentToastWidthConstraint = nil;
    LCUpdaterCurrentToastSheetView = nil;
    LCUpdaterCurrentToastText = nil;
    LCUpdaterCurrentToastOperation = nil;
    LCUpdaterCurrentToastActionTitle = nil;
    LCUpdaterCurrentToastAction = nil;
    LCUpdaterToastShowing = NO;
    // The queue advances at fade-out start, so the fading
    // toast overlaps the next one: it must not intercept
    // taps meant for the new toast (or the page under it).
    toast.userInteractionEnabled = NO;
    [UIView animateWithDuration:
        UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.15
        animations:^{
        toast.alpha = 0;
    } completion:^(__unused BOOL done) {
        [toast removeFromSuperview];
    }];
    LCUpdaterToastAdvanceQueue();
}

/// Expiry timer: re-checks the deadline every round, so a
/// dedupe renewal landing during an extension extends
/// again instead of being cut by the extension's timer.
static void LCUpdaterToastScheduleExpiry(NSUInteger generation,
                                         NSTimeInterval delay) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (generation != LCUpdaterToastGeneration ||
            !LCUpdaterCurrentToast) {
            return;
        }
        NSTimeInterval remaining = LCUpdaterCurrentToastDeadline -
            NSDate.timeIntervalSinceReferenceDate;
        if (remaining > 0.05) {
            LCUpdaterToastScheduleExpiry(generation, remaining);
        } else {
            LCUpdaterFinishCurrentToast();
        }
    });
}
static void LCUpdaterShowToastAttempt(UIView *hostView, NSString *text,
                                      LCUpdaterToastStyle style,
                                      NSString *actionTitle,
                                      LCUpdaterToastAction action,
                                      NSUInteger attempt,
                                      NSUInteger generation) {
    if (generation != LCUpdaterPendingToastGeneration) {
        return; // cancelled while retrying (stale progress)
    }
    if (NSDate.timeIntervalSinceReferenceDate >
            LCUpdaterPendingToastDeadline) {
        // Blocked past its TTL: showing it now would
        // surface stale news and jam the queue behind it.
        LCLogWarn(@"Toast dropped (blocked past TTL): %@", text);
        LCUpdaterPendingToastText = nil;
        LCUpdaterPendingToastOperation = nil;
        LCUpdaterPendingToastActionTitle = nil;
        LCUpdaterPendingToastAction = nil;
        NSMutableArray<LCUpdaterToastOutcome> *dropped =
            LCUpdaterPendingToastOutcomes;
        LCUpdaterPendingToastOutcomes = nil;
        LCUpdaterToastShowing = NO;
        LCUpdaterToastFireOutcomes(dropped, NO);
        LCUpdaterToastAdvanceQueue();
        return;
    }
    UIView *attachView = nil;
    if (hostView.window) {
        attachView = LCUpdaterToastHostView(hostView);
    } else {
        // Dead host (page gone while queued / retrying):
        // rehost to the fallback window immediately. Only
        // drop fast when there is no window at all; a
        // fallback window momentarily blocked by a modal /
        // picker retries below like any blocked host,
        // instead of dropping a toast that would have
        // shown a moment later.
        UIView *fallback = LCUpdaterToastFallbackHostView();
        if (!fallback) {
            LCLogWarn(@"Toast dropped (host gone): %@", text);
            LCUpdaterPendingToastText = nil;
            LCUpdaterPendingToastOperation = nil;
            LCUpdaterPendingToastActionTitle = nil;
            LCUpdaterPendingToastAction = nil;
            NSMutableArray<LCUpdaterToastOutcome> *dropped =
                LCUpdaterPendingToastOutcomes;
            LCUpdaterPendingToastOutcomes = nil;
            LCUpdaterToastShowing = NO;
            LCUpdaterToastFireOutcomes(dropped, NO);
            LCUpdaterToastAdvanceQueue();
            return;
        }
        attachView = LCUpdaterToastHostView(fallback);
        hostView = fallback;
    }
    if (!attachView) {
        // Blocked (modal/picker/dismissing): wait and
        // retry; the expiry timer only starts once the
        // toast is actually on screen. Bounded so a stuck
        // host cannot jam the queue forever. Weak host:
        // if the page dies mid-retry the next attempt
        // rehosts/drops instead of retaining it.
        NSTimeInterval remaining = LCUpdaterPendingToastDeadline -
            NSDate.timeIntervalSinceReferenceDate;
        if (attempt < 128 && remaining > 0) {
            __weak UIView *weakHost = hostView;
            NSTimeInterval delay = MIN(0.25, remaining);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(delay * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterShowToastAttempt(weakHost, text, style,
                                          actionTitle, action,
                                          attempt + 1, generation);
            });
        } else {
            LCLogWarn(@"Toast dropped (host blocked): %@", text);
            LCUpdaterPendingToastText = nil;
            LCUpdaterPendingToastOperation = nil;
            LCUpdaterPendingToastActionTitle = nil;
            LCUpdaterPendingToastAction = nil;
            NSMutableArray<LCUpdaterToastOutcome> *dropped =
                LCUpdaterPendingToastOutcomes;
            LCUpdaterPendingToastOutcomes = nil;
            LCUpdaterToastShowing = NO;
            LCUpdaterToastFireOutcomes(dropped, NO);
            LCUpdaterToastAdvanceQueue();
        }
        return;
    }
    // Global overlay (Hui 2026-12-26): attach to the
    // window, not the page's nav view — the page container
    // removes the old page on tab switch, which took the
    // toast with it. The blocked-modal check above already
    // ran against the original host, so window attachment
    // cannot land over a card alert / picker.
    hostView = attachView.window ?: attachView;
    UIButton *toast =
        [LCUpdaterToastButton buttonWithType:UIButtonTypeSystem];
    toast.translatesAutoresizingMaskIntoConstraints = NO;
    UIColor *tint = style == LCUpdaterToastStyleSuccess
        ? LCUpdaterSuccessTextColor()
        : style == LCUpdaterToastStyleInfo ||
              style == LCUpdaterToastStyleProgress
            ? LCUpdaterAccentColor()
            : LCUpdaterTileOrangeColor();
    UIButtonConfiguration *config =
        [UIButtonConfiguration plainButtonConfiguration];
    config.image = [UIImage systemImageNamed:
        style == LCUpdaterToastStyleSuccess
            ? @"checkmark.circle.fill"
            : style == LCUpdaterToastStyleInfo ||
                  style == LCUpdaterToastStyleProgress
                ? @"info.circle.fill"
                : @"exclamationmark.triangle.fill"];
    config.imagePadding = 6;
    config.preferredSymbolConfigurationForImage =
        [UIImageSymbolConfiguration
            configurationWithPointSize:15
                               weight:UIImageSymbolWeightSemibold];
    config.title = LCUpdaterBoundedTextPrefix(
        LCUpdaterToastDisplayText(text), 96, 96, @"…", NULL);
    config.titleLineBreakMode = NSLineBreakByTruncatingMiddle; // single line, keep extension
    // Smaller pill (Hui 2026-12-26: too conspicuous).
    CGFloat actionWidth = 0;
    if (actionTitle.length && action) {
        actionWidth = ceil([actionTitle
            sizeWithAttributes:@{NSFontAttributeName:
                LCScaledFont(13, UIFontWeightSemibold)}].width) + 16;
    }
    config.contentInsets = NSDirectionalEdgeInsetsMake(
        12, 16, 12, 16 + actionWidth);
    // Opaque dark capsule, white text, style shown by the
    // icon tint only. The old translucent tinted
    // wash let underlying text bleed through (Hui
    // 2026-12-25 screenshot) and read as near-invisible.
    config.baseForegroundColor = LCUpdaterInkColor();
    config.imageColorTransformer =
        ^UIColor *(__unused UIColor *color) { return tint; };
    // Font through the configuration: titleLabel.font is
    // overwritten whenever UIKit reapplies the configuration
    // (state/layout), which would undo the smaller pill.
    config.titleTextAttributesTransformer =
        ^NSDictionary<NSAttributedStringKey, id> *
        (NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *updated =
                [attributes mutableCopy];
            updated[NSFontAttributeName] =
                LCScaledFont(14, UIFontWeightRegular);
            return updated;
        };
    toast.configuration = config;
    // Compact hug-content toast (Hui 2026-12-26): cap the
    // width and the label's wrap width so short text stays
    // a small pill instead of stretching near full-width;
    // long text wraps to at most two lines (full text stays
    // in the accessibility label).
    // Long warnings get up to four lines instead of
    // truncating at two mid-sentence; short toasts keep
    // the exact current size (two-line cap unchanged for
    // success/info, width/insets untouched).
    // Single line fixed height (Hui 2026-12-27: multiline
    // covers the tab bar). Long copy is shortened at the
    // call site; middle truncation keeps the extension.
    toast.titleLabel.numberOfLines = 1;
    toast.titleLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    toast.titleLabel.adjustsFontSizeToFitWidth = NO;
    CGFloat toastMaxWidth = MIN(actionWidth ? 344.0 : 300.0,
        CGRectGetWidth(hostView.bounds) > 32
            ? CGRectGetWidth(hostView.bounds) - 32 : 300.0);
    toast.titleLabel.preferredMaxLayoutWidth =
        toastMaxWidth - 24 - 15 - 6 - actionWidth;
    // White frosted in light mode, deep surface in
    // dark (Hui 2026-12-31: no ink toast fill).
    toast.backgroundColor = [LCUpdaterSurfaceColor()
        colorWithAlphaComponent:0.92];
    toast.layer.cornerRadius = 24;
    toast.layer.cornerCurve = kCACornerCurveContinuous;
    // No colored border: the icon carries the style color.
    // Hairline only, so the dark pill still separates from
    // dark content underneath.
    toast.layer.borderWidth = 0.5;
    toast.layer.borderColor =
        LCUpdaterSeparatorColor().CGColor;
    toast.layer.shadowColor = [UIColor blackColor].CGColor;
    toast.layer.shadowOpacity = 0.12;
    toast.layer.shadowRadius = 24;
    toast.layer.shadowOffset = CGSizeMake(0, 8);
    toast.accessibilityLabel = text;
    toast.accessibilityHint = LCLocalized(@"Tap to dismiss");
    toast.accessibilityTraits |= UIAccessibilityTraitButton;
    // Weak toast: finish is captured by the toast's own
    // UIAction handler, and the button retains that action
    // — a strong capture cycled toast -> action -> finish
    // -> toast and leaked every toast after dismissal.
    __weak UIButton *weakToast = toast;
    void (^finish)(void) = ^{
        if (weakToast && LCUpdaterCurrentToast == weakToast) {
            LCUpdaterFinishCurrentToast();
        }
    };
    [toast addAction:[UIAction actionWithHandler:^(__unused UIAction *a) {
        finish();
    }] forControlEvents:UIControlEventTouchUpInside];
    if (actionWidth > 0) {
        UIButton *actionButton =
            [UIButton buttonWithType:UIButtonTypeSystem];
        actionButton.translatesAutoresizingMaskIntoConstraints = NO;
        [actionButton setTitle:actionTitle
                      forState:UIControlStateNormal];
        [actionButton setTitleColor:LCUpdaterAccentColor()
                           forState:UIControlStateNormal];
        actionButton.titleLabel.font =
            LCScaledFont(13, UIFontWeightSemibold);
        actionButton.accessibilityLabel = actionTitle;
        LCUpdaterToastAction toastAction = [action copy];
        [actionButton addAction:[UIAction
            actionWithHandler:^(__unused UIAction *a) {
                finish();
                if (toastAction) { toastAction(); }
            }] forControlEvents:UIControlEventTouchUpInside];
        [toast addSubview:actionButton];
        [NSLayoutConstraint activateConstraints:@[
            [actionButton.trailingAnchor
                constraintEqualToAnchor:toast.trailingAnchor
                               constant:-4],
            [actionButton.centerYAnchor
                constraintEqualToAnchor:toast.centerYAnchor],
            [actionButton.widthAnchor
                constraintEqualToConstant:actionWidth],
            [actionButton.heightAnchor
                constraintGreaterThanOrEqualToConstant:32],
        ]];
    }
    toast.alpha = 0;
    // Invisible during fade-in: must not intercept (or be
    // dismissed by) a tap aimed at the page underneath.
    toast.userInteractionEnabled = NO;
    [hostView addSubview:toast];
    LCUpdaterCurrentToast = toast;
    LCUpdaterPendingToastText = nil;
    LCUpdaterCurrentToastStyle = style;
    LCUpdaterCurrentToastText = text;
    LCUpdaterCurrentToastOperation = LCUpdaterPendingToastOperation;
    LCUpdaterPendingToastOperation = nil;
    LCUpdaterCurrentToastActionTitle = actionTitle;
    LCUpdaterCurrentToastAction = action;
    LCUpdaterPendingToastActionTitle = nil;
    LCUpdaterPendingToastAction = nil;
    // Outcomes fire at the end, once generation/constraints/
    // deadline are settled (a callback re-entering here used
    // to race all three).
    NSMutableArray<LCUpdaterToastOutcome> *shownOutcomes =
        LCUpdaterPendingToastOutcomes;
    LCUpdaterPendingToastOutcomes = nil;
    NSUInteger toastGeneration = ++LCUpdaterToastGeneration;
    // Sit exactly 24 above the capsule resting top the
    // owning container published in window coordinates
    // (16 more while the batch bar owns the spot),
    // interim -188 before first publish, or clear of
    // the host bar pill at -120 with no capsule. The
    // stored constraint recomputes on container layout
    // / batch toggles, never on scroll-hide (fixed Y).
    // Generic sheet up (not the manager root): clear its
    // bottom-button row instead of the capsule behind it.
    UIView *sheetView =
        LCUpdaterToastEffectiveSheetController(hostView.window)
            .view;
    LCUpdaterCurrentToastSheetView = sheetView;
    CGFloat bottomConstant = sheetView
        ? LCUpdaterToastSheetBottomConstant(sheetView, hostView)
        : LCUpdaterToastBottomConstantForHostView(hostView);
    NSLayoutConstraint *bottomConstraint = [toast.bottomAnchor
        constraintEqualToAnchor:hostView.safeAreaLayoutGuide.bottomAnchor
                       constant:bottomConstant];
    LCUpdaterCurrentToastBottomConstraint = bottomConstraint;
    NSLayoutConstraint *widthConstraint = [toast.widthAnchor
        constraintLessThanOrEqualToConstant:toastMaxWidth];
    LCUpdaterCurrentToastWidthConstraint = widthConstraint;
    [NSLayoutConstraint activateConstraints:@[
        [toast.leadingAnchor
            constraintGreaterThanOrEqualToAnchor:hostView.leadingAnchor
                                        constant:24],
        [toast.trailingAnchor
            constraintLessThanOrEqualToAnchor:hostView.trailingAnchor
                                     constant:-24],
        widthConstraint,
        [toast.centerXAnchor constraintEqualToAnchor:hostView.centerXAnchor],
        bottomConstraint,
    ]];
    NSLayoutConstraint *topConstraint = [toast.topAnchor
        constraintGreaterThanOrEqualToAnchor:hostView.safeAreaLayoutGuide.topAnchor
                                    constant:16];
    topConstraint.priority = 999;
    topConstraint.active = YES;
    [UIView animateWithDuration:
        UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.18
        animations:^{ toast.alpha = 1; }
        completion:^(__unused BOOL done) {
            if (LCUpdaterCurrentToast == toast) {
                toast.userInteractionEnabled = YES;
            }
        }];
    LCUpdaterToastScheduleCoverRecheck(toastGeneration);
    // One geometry line per toast (next runloop, frames
    // laid out): the toast overlapped the capsule on
    // device with no numbers to show why. Capsule rect is
    // the resting spot (hide transform excluded), null
    // when no capsule shares the hierarchy.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (toast.superview != hostView) { return; }
        LCLogDebug(
            @"Toast frame %@ capsule %@ safeBottom %.1f "
            @"bottomConstant %.1f host %@ diag %@",
            NSStringFromCGRect(toast.frame),
            NSStringFromCGRect(
                LCUpdaterTabCapsuleRestingRectInView(hostView)),
            hostView.safeAreaInsets.bottom,
            bottomConstraint.constant,
            NSStringFromCGRect(hostView.bounds),
            LCUpdaterTabCapsuleDiagnosticDescription(
                hostView));
    });
    UIAccessibilityPostNotification(
        UIAccessibilityAnnouncementNotification, text);
    // Short confirmations clear fast; only warnings with
    // real content linger. The old 4s floor made every
    // queued toast behind a short one feel late.
    // Progress stays until its operation ends it
    // (EndProgress / result preempt): the old 2.2-4s
    // expiry dropped "Checking…" mid-operation, leaving
    // no feedback for the rest of a slow check. 90s is
    // only a stuck-caller safety net.
    NSTimeInterval toastDuration = style ==
            LCUpdaterToastStyleProgress
        ? 90.0
        : style == LCUpdaterToastStyleWarning
        ? MIN(8.0, 3.5 + text.length / 24.0)
        : MIN(4.0, 2.2 + text.length / 40.0);
    if (actionWidth > 0) {
        toastDuration = MAX(toastDuration, 6.0);
    }
    LCUpdaterCurrentToastDeadline =
        NSDate.timeIntervalSinceReferenceDate + toastDuration;
    LCUpdaterToastScheduleExpiry(toastGeneration, toastDuration);
    LCUpdaterRefreshToastBottomConstant();
    LCUpdaterToastFireOutcomes(shownOutcomes, YES);
}

// First-open reopen hint only; the failed/cached-source
// warning is a toast now (Hui 2026-12-25: banner ate layout).
UIView *LCMakeTabHeader(CGFloat width,
                               LCUpdaterSnapshot *snapshot,
                               NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
                               void (^warningHandler)(LCSourceStatus *status),
                               BOOL showReopenHint) {
    (void)snapshot; (void)displayMap; (void)warningHandler;
    NSMutableArray<UIView *> *rows = [NSMutableArray array];
    if (showReopenHint && ![[NSUserDefaults standardUserDefaults] boolForKey:kReopenHintShownKey]) {
        UILabel *hint = [[UILabel alloc] init];
        hint.translatesAutoresizingMaskIntoConstraints = NO;
        hint.font = LCScaledFont(12, UIFontWeightRegular);
        hint.textColor = LCUpdaterSecondaryTextColor();
        hint.numberOfLines = 0;
        hint.textAlignment = NSTextAlignmentCenter;
        hint.adjustsFontForContentSizeCategory = YES;
        hint.text = LCLocalized(@"Tip: you can also long-press LiveContainer's bottom tab bar to open the plugin.");
        [rows addObject:hint];
        [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kReopenHintShownKey];
    }
    if (rows.count == 0) { return nil; }
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 8;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-16],
        [stack.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:4],
        [stack.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-2]
    ]];
    return wrap;
}


#pragma mark - Forward declarations


NSArray<LCSourceStatus *> *LCUpdaterAllSourceStatuses(LCUpdaterSnapshot *snapshot) {
    NSMutableArray<LCSourceStatus *> *statuses = [NSMutableArray array];
    [statuses addObjectsFromArray:snapshot.jsonStatuses ?: @[]];
    [statuses addObjectsFromArray:snapshot.gitHubStatuses ?: @[]];
    return statuses;
}

NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMapWithMeasuredSurfaces(
    LCUpdaterSnapshot *snapshot,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> * _Nullable gridMarkerBudgets) {
    NSMutableArray<LCUpdaterSourceIdentityInput *> *inputs = [NSMutableArray array];
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(snapshot)) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if (key.length == 0) {
            continue;
        }
        [inputs addObject:[LCUpdaterSourceIdentityInput inputWithStableKey:key
                                                                 humanName:status.name
                                                                 sourceURL:status.url
                                                                  isGitHub:status.isGitHub
                                                            gitHubFullName:status.gitHubFullName]];
    }
    NSArray<LCUpdaterSourceDisplayIdentity *> *identities =
        LCUpdaterResolveSourceDisplayIdentitiesForSurfacesWithGridMarkerBudgets(
            inputs, measuredHeadsBySurface, gridMarkerBudgets,
            LCLocalized(@"Unnamed Source"), LCLocalized(@"Source"));
    NSMutableDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map =
        [NSMutableDictionary dictionaryWithCapacity:identities.count];
    for (LCUpdaterSourceDisplayIdentity *identity in identities) {
        map[identity.stableKey] = identity;
    }
    return map;
}

NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *
LCUpdaterSourceDisplayMap(LCUpdaterSnapshot *snapshot) {
    return LCUpdaterSourceDisplayMapWithMeasuredSurfaces(snapshot, nil, nil);
}

/// Display signatures live in their own small LRU, not in
/// the match index entry: a signature-only lookup used to
/// insert a placeholder match entry that could evict a
/// built candidates/claims entry, and match-entry churn
/// dropped signatures into a full rehash. Weak snapshot
/// keys (a recycled address never hits), own lock held
/// only for LRU access; the hash runs outside, as before.
@interface LCUpdaterSignatureEntry : NSObject
@property (nonatomic, weak) LCUpdaterSnapshot *snapshot;
@property (nonatomic, copy) NSString *signature;
@end

@implementation LCUpdaterSignatureEntry
@end

static NSMutableArray<LCUpdaterSignatureEntry *>
    *LCUpdaterSignatureEntries;
static const NSUInteger kLCUpdaterSignatureCapacity = 8;

static NSObject *LCUpdaterSignatureLockToken(void) {
    static NSObject *token;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        token = [[NSObject alloc] init];
    });
    return token;
}

/// Caller holds the signature lock. Prunes dead entries
/// and returns the live entry for a snapshot, touched to
/// MRU, or nil.
static LCUpdaterSignatureEntry *LCUpdaterSignatureEntryForSnapshot(
    LCUpdaterSnapshot *snapshot) {
    for (NSInteger i = (NSInteger)LCUpdaterSignatureEntries.count - 1;
         i >= 0; i--) {
        if (!LCUpdaterSignatureEntries[i].snapshot) {
            [LCUpdaterSignatureEntries
                removeObjectAtIndex:(NSUInteger)i];
        }
    }
    for (LCUpdaterSignatureEntry *entry in
             LCUpdaterSignatureEntries ?: @[]) {
        if (entry.snapshot == snapshot) {
            if (LCUpdaterSignatureEntries.firstObject != entry) {
                [LCUpdaterSignatureEntries removeObject:entry];
                [LCUpdaterSignatureEntries insertObject:entry
                                                 atIndex:0];
            }
            return entry;
        }
    }
    return nil;
}

NSString *LCUpdaterSnapshotDisplaySignatureCached(
    LCUpdaterSnapshot *snapshot) {
    if (!snapshot) { return nil; }
    // Precomputed seal (Service, off-main, before publish)
    // is the normal path: no hash, no LRU touch on apply.
    // Only unsealed snapshots — display-derived copies,
    // whose contents differ from their sealed parent — fall
    // through to the LRU + compute below.
    NSString *sealed = snapshot.displaySignature;
    if (sealed) {
        return sealed;
    }
    @synchronized (LCUpdaterSignatureLockToken()) {
        LCUpdaterSignatureEntry *entry =
            LCUpdaterSignatureEntryForSnapshot(snapshot);
        if (entry.signature) {
            return entry.signature;
        }
    }
    NSTimeInterval sigStart =
        [NSDate timeIntervalSinceReferenceDate];
    NSString *signature =
        LCUpdaterComputeSnapshotDisplaySignature(snapshot);
    double sigMs = ([NSDate timeIntervalSinceReferenceDate] -
        sigStart) * 1000.0;
    // Unsealed fallback evidence: once per unsealed
    // snapshot (the LRU serves repeats), so a device log
    // shows whether seals are landing. A sealed snapshot
    // never reaches here.
    LCLogDebug(@"BrowseTiming signature fallback (unsealed): "
                 @"%.1fms library=%lu",
        sigMs, (unsigned long)snapshot.library.count);
    @synchronized (LCUpdaterSignatureLockToken()) {
        LCUpdaterSignatureEntry *entry =
            LCUpdaterSignatureEntryForSnapshot(snapshot);
        if (entry) {
            // First stored wins, as before.
            return entry.signature;
        }
        entry = [[LCUpdaterSignatureEntry alloc] init];
        entry.snapshot = snapshot;
        entry.signature = signature;
        if (!LCUpdaterSignatureEntries) {
            LCUpdaterSignatureEntries = [NSMutableArray array];
        }
        [LCUpdaterSignatureEntries insertObject:entry atIndex:0];
        while (LCUpdaterSignatureEntries.count >
               kLCUpdaterSignatureCapacity) {
            [LCUpdaterSignatureEntries removeLastObject];
        }
        return entry.signature;
    }
}


static NSString *LCUpdaterMeasuredVisibleHead(NSString *text, UIFont *font, CGFloat width) {
    NSArray<NSString *> *parts =
        [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length) { [words addObject:part]; }
    }
    NSString *collapsed = [words componentsJoinedByString:@" "];
    if (collapsed.length == 0 || width <= 0 || font == nil) {
        return collapsed;
    }
    NSDictionary<NSAttributedStringKey, id> *attributes = @{NSFontAttributeName: font};
    if ([collapsed sizeWithAttributes:attributes].width <= width) {
        return collapsed;
    }
    __block NSMutableString *prefix = [NSMutableString string];
    __block BOOL stopped = NO;
    [collapsed enumerateSubstringsInRange:NSMakeRange(0, collapsed.length)
                                 options:NSStringEnumerationByComposedCharacterSequences
                              usingBlock:^(NSString *substring, __unused NSRange range,
                                           __unused NSRange enclosingRange, BOOL *stop) {
        NSString *candidate = [prefix stringByAppendingString:substring];
        if ([candidate sizeWithAttributes:attributes].width > width) {
            *stop = YES;
            stopped = YES;
            return;
        }
        [prefix appendString:substring];
    }];
    return stopped ? [prefix copy] : collapsed;
}

NSUInteger LCUpdaterMeasuredGridMarkerBudget(UIFont *font, CGFloat width, NSUInteger lines) {
    if (!font || width <= 0 || lines == 0) {
        return 0;
    }
    NSDictionary<NSAttributedStringKey, id> *attributes = @{NSFontAttributeName: font};
    CGFloat wideLatin = [@"W" sizeWithAttributes:attributes].width;
    CGFloat wideCJK = [@"宽" sizeWithAttributes:attributes].width;
    CGFloat unit = MAX(wideLatin, wideCJK);
    if (unit <= 0) {
        return 0;
    }
    NSUInteger perLine = (NSUInteger)floor(width / unit);
    if (perLine == 0) {
        perLine = 1;
    }
    return perLine * lines;
}

NSDictionary<NSString *, NSString *> *
LCUpdaterMeasuredSourceHeads(LCUpdaterSnapshot *snapshot, UIFont *font, CGFloat width) {
    NSMutableDictionary<NSString *, NSString *> *heads = [NSMutableDictionary dictionary];
    for (LCSourceStatus *status in LCUpdaterAllSourceStatuses(snapshot)) {
        NSString *key = LCUpdaterSourceKeyForStatus(status);
        if (key.length) {
            heads[key] = LCUpdaterMeasuredVisibleHead(status.name, font, width) ?: @"";
        }
    }
    return heads;
}

LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForStatus(
    LCSourceStatus *status,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!status) {
        return nil;
    }
    return LCUpdaterDisplayIdentityForSourceKey(map ?: @{},
                                                LCUpdaterSourceKeyForStatus(status),
                                                status.name,
                                                status.url,
                                                status.isGitHub,
                                                status.gitHubFullName);
}

LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceKey(
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map,
    NSString *key,
    NSString *fallbackName,
    NSURL *sourceURL,
    BOOL isGitHub,
    NSString *gitHubFullName) {
    NSString *normalizedKey = isGitHub
        ? (LCUpdaterGitHubSourceKey(gitHubFullName) ?: LCUpdaterNormalizedSourceKey(key))
        : (LCUpdaterCanonicalArchiveURLString(sourceURL) ?: LCUpdaterNormalizedSourceKey(key));
    if (normalizedKey.length) {
        key = normalizedKey;
    }
    LCUpdaterSourceDisplayIdentity *identity = key.length ? map[key] : nil;
    if (identity) {
        return identity;
    }
    NSArray<LCUpdaterSourceDisplayIdentity *> *one =
        LCUpdaterResolveSourceDisplayIdentities(@[
            [LCUpdaterSourceIdentityInput inputWithStableKey:key ?: @""
                                                      humanName:fallbackName
                                                      sourceURL:sourceURL
                                                       isGitHub:isGitHub
                                                 gitHubFullName:gitHubFullName]
        ], nil, LCLocalized(@"Unnamed Source"), LCLocalized(@"Source"));
    return one.firstObject;
}

LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForVersion(
    LCSourceVersion *version,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!version) {
        return nil;
    }
    return LCUpdaterDisplayIdentityForSourceKey(map, version.sourceKey, version.sourceName,
                                                version.sourceURL, version.isGitHub, nil);
}

LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForSourceApp(
    LCSourceApp *app,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!app) {
        return nil;
    }
    NSString *key = LCUpdaterTargetSourceKeyForSourceApp(app);
    return LCUpdaterDisplayIdentityForSourceKey(map, key, app.sourceName,
                                                app.sourceURL, app.isGitHub,
                                                app.gitHubFullName);
}

LCUpdaterSourceDisplayIdentity *LCUpdaterDisplayIdentityForResolutionSource(
    LCUpdaterTargetSource *source,
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map) {
    if (!source) {
        return nil;
    }
    if (source.sourceKey.length == 0 && source.sourceName.length == 0 &&
        source.sourceURL == nil && source.gitHubFullName.length == 0) {
        return nil;
    }
    return LCUpdaterDisplayIdentityForSourceKey(map, source.sourceKey, source.sourceName,
                                                source.sourceURL, source.isGitHub,
                                                source.gitHubFullName);
}

NSString *LCUpdaterWideSourceLabel(LCUpdaterSourceDisplayIdentity *identity) {
    return identity.wideDisplayName;
}

static LCUpdaterSourceDisplayIdentity *
LCUpdaterDisplayIdentityForVersionWithCurrentSources(LCSourceVersion *version) {
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *map =
        LCUpdaterSourceDisplayMap([LCUpdaterService sharedService].latestSnapshot);
    return LCUpdaterDisplayIdentityForVersion(version, map);
}

LCUpdaterTargetResolution *LCUpdaterResolutionForSourceApp(LCSourceApp *app,
                                                                  LCUpdaterSnapshot *snapshot) {
    LCAppUpdateMatch *match = LCUpdaterMatchForSourceApp(snapshot, app);
    LCInstalledApp *installed = match.installed ?:
        LCUpdaterInstalledAppForSourceApp(snapshot, app);
    return LCUpdaterResolveSourceTargetForInstalledBundle(
        LCUpdaterTargetSourceFromSourceApp(app),
        installed.bundleIdentifier,
        installed.version, installed.buildVersion);
}

LCUpdaterTargetResolution *LCUpdaterResolutionForMatch(LCAppUpdateMatch *match) {
    if (match.targetResolution) {
        return match.targetResolution;
    }
    return LCUpdaterResolveAggregateTarget(@[], match.installed.version, match.installed.buildVersion);
}


LCSourceVersion *LCUpdaterTargetVersionForResolution(LCUpdaterTargetResolution *resolution) {
    id version = resolution.targetCandidate.originalVersion;
    return [version isKindOfClass:[LCSourceVersion class]] ? (LCSourceVersion *)version : nil;
}

LCUpdaterTargetResolution *LCUpdaterResolutionForSingleVersion(LCSourceVersion *version,
                                                                      LCInstalledApp *installed) {
    LCUpdaterTargetSource *source = [[LCUpdaterTargetSource alloc] init];
    source.sourceKey = LCUpdaterNormalizedSourceKey(version.sourceKey) ?: LCUpdaterCanonicalArchiveURLString(version.sourceURL) ?: @"";
    source.sourceName = version.sourceName ?: @"";
    source.sourceURL = version.sourceURL;
    source.isGitHub = version.isGitHub;
    LCUpdaterTargetCandidate *candidate = [[LCUpdaterTargetCandidate alloc] init];
    candidate.version = version.version ?: @"";
    candidate.buildVersion = version.buildVersion;
    candidate.releaseDate = version.releaseDate;
    candidate.downloadURL = version.downloadURL;
    candidate.downloadPolicy = LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL,
                                                                   version.sourceURL, version.isGitHub);
    candidate.downloadRejected = version.downloadRejected;
    candidate.originalVersion = version;
    source.candidates = @[candidate];
    return LCUpdaterResolveSourceTargetForInstalledBundle(source, installed.bundleIdentifier, installed.version, installed.buildVersion);
}

/// Current-state version text for a resolution: actual
/// installed version/build with the plain declared tag when
/// they differ (release alias), declared display otherwise.
/// Every surface that would otherwise print the tag alone for
/// a Current target goes through here.
NSString *LCUpdaterResolutionCurrentVersionString(
    LCUpdaterTargetResolution *resolution,
    LCInstalledApp *installed) {
    LCSourceVersion *target =
        LCUpdaterTargetVersionForResolution(resolution);
    return LCUpdaterCurrentVersionDisplay(
        installed.version, installed.buildVersion,
        resolution.targetCandidate.version,
        resolution.targetCandidate.buildVersion,
        target.displayVersion ?:
            resolution.targetCandidate.version);
}

NSString *LCUpdaterResolutionHeaderStatus(LCUpdaterTargetResolution *resolution,
                                                 LCInstalledApp *installed) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *version = target.displayVersion ?: resolution.targetCandidate.version ?: @"?";
    switch (resolution.state) {
        case LCUpdaterTargetStateNoMatchedSource:
            return LCLocalized(@"No matching source");
        case LCUpdaterTargetStateNoInstallableVersion:
            return LCLocalized(@"No installable version");
        case LCUpdaterTargetStateDownloadUnavailable:
            return LCLocalized(@"Download unavailable");
        case LCUpdaterTargetStateUpdate:
            return LCLocalizedFormat(@"Update available: %@", version);
        case LCUpdaterTargetStateCurrent:
            // No version here: the header's Installed line (and
            // the Latest line on direct detail) already names
            // it; repeating it read as noise (Hui 2026-12-25).
            return LCLocalized(@"Up to date");
        case LCUpdaterTargetStateInstall:
        default:
            if (installed.version.length) {
                // Header already shows the installed version above.
                return LCLocalizedFormat(@"Version %@ available", version);
            }
            return LCLocalizedFormat(@"Version %@ available", version);
    }
}

// Grid cells are narrow: plain version only (no build/asset/prerelease
// suffixes from displayVersion) and arrow-compact status.
NSString *LCUpdaterGridPlainVersion(LCUpdaterTargetResolution *resolution,
                                           LCInstalledApp * _Nullable installed,
                                           NSString * _Nullable fallback) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    // Current grid cells pair this with "Up to date": the tag
    // alone would read as the installed version under an
    // alias, and the full actual (tag) form is too wide for
    // the fixed grid label, so show the actual plain version.
    if (resolution.state == LCUpdaterTargetStateCurrent) {
        NSString *actual = [installed.version
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (actual.length) {
            return actual;
        }
    }
    // Plain display version: absoluteVersion when the source gave
    // one, matching displayVersion in list/detail (target.version
    // stays the bundle identity for comparison).
    NSString *version = target.absoluteVersion.length ? target.absoluteVersion
        : (target.version.length ? target.version
           : resolution.targetCandidate.version);
    if (version.length == 0) { version = fallback; }
    return version.length ? version : @"?";
}
NSString *LCUpdaterResolutionGridStatus(LCUpdaterTargetResolution *resolution,
                                               LCInstalledApp *installed) {
    NSString *version = LCUpdaterGridPlainVersion(resolution, installed, nil);
    switch (resolution.state) {
        case LCUpdaterTargetStateNoMatchedSource:
            return LCLocalized(@"No matching source");
        case LCUpdaterTargetStateNoInstallableVersion:
            return LCLocalized(@"No installable version");
        case LCUpdaterTargetStateDownloadUnavailable:
            return LCLocalized(@"Download unavailable");
        case LCUpdaterTargetStateUpdate:
            return [NSString stringWithFormat:@"→ %@", version];
        case LCUpdaterTargetStateCurrent:
            return LCLocalized(@"Up to date");
        case LCUpdaterTargetStateInstall:
        default:
            // Plain install: the version line above already says it;
            // repeating "Install X" under it was noise.
            return installed.version.length
                ? [NSString stringWithFormat:@"→ %@", version]
                : nil;
    }
}

NSString *LCUpdaterResolutionActionTitle(LCUpdaterTargetResolution *resolution) {
    // Fixed 68x30 pills carry short titles only. The target version stays
    // in the accessibility label and the install-confirmation dialog.
    switch (resolution.state) {
        case LCUpdaterTargetStateUpdate:
            return LCLocalized(@"Update");
        case LCUpdaterTargetStateCurrent:
            return LCLocalized(@"Reinstall");
        case LCUpdaterTargetStateInstall:
            return LCLocalized(@"Install");
        default:
            return nil;
    }
}

LCPillStyle LCUpdaterResolutionActionStyle(LCUpdaterTargetResolution *resolution) {
    switch (resolution.state) {
        case LCUpdaterTargetStateUpdate:
            return LCPillStylePrimary;
        case LCUpdaterTargetStateCurrent:
            return LCPillStyleReinstall;
        case LCUpdaterTargetStateInstall:
        default:
            return LCPillStyleSecondary;
    }
}

NSString *LCUpdaterInstallAccessibilityHint(void) {
    return LCLocalized(@"Downloads first, then confirms before handing off to LiveContainer");
}

NSString *LCUpdaterResolutionVersionString(LCUpdaterTargetResolution *resolution,
                                                  NSString * _Nullable fallback) {
    LCSourceVersion *target = LCUpdaterTargetVersionForResolution(resolution);
    NSString *version = target.displayVersion ?: resolution.targetCandidate.version;
    if (version.length == 0) {
        version = fallback;
    }
    return version.length ? version : LCLocalized(@"No Version Available");
}

/// Version text for list rows: Current rows show actual (tag)
/// under an alias instead of the tag alone; every other state
/// keeps the target displayVersion (update/install rows name
/// what would be installed, where the tag is correct).
NSString *LCUpdaterResolutionListVersionString(
    LCUpdaterTargetResolution *resolution,
    LCInstalledApp *installed,
    NSString * _Nullable fallback) {
    if (resolution.state == LCUpdaterTargetStateCurrent) {
        return LCUpdaterResolutionCurrentVersionString(resolution,
                                                       installed);
    }
    return LCUpdaterResolutionVersionString(resolution, fallback);
}


NSString *LCUpdaterDetailsAccessibilityLabel(NSString *appName,
                                                    NSString *version,
                                                    LCUpdaterTargetResolution *resolution,
                                                    LCInstalledApp * _Nullable installed,
                                                    NSString * _Nullable subtitle,
                                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (appName.length) { [parts addObject:appName]; }
    if (version.length) { [parts addObject:version]; }
    NSString *state = LCUpdaterResolutionHeaderStatus(resolution, installed);
    if (state.length) { [parts addObject:state]; }
    if (subtitle.length) { [parts addObject:subtitle]; }
    if (sourceIdentity.accessibleLabel.length) { [parts addObject:sourceIdentity.accessibleLabel]; }
    return [parts componentsJoinedByString:LCLocalized(@", ")];
}

NSString *LCUpdaterInstallAccessibilityLabel(LCUpdaterTargetResolution *resolution,
                                                    NSString *appName,
                                                    NSString *version,
                                                    LCUpdaterSourceDisplayIdentity * _Nullable sourceIdentity) {
    NSString *source = sourceIdentity.accessibleLabel ?: @"";
    switch (resolution.state) {
        case LCUpdaterTargetStateUpdate:
            return LCLocalizedFormat(@"Update %@ to %@ from %@", appName, version, source);
        case LCUpdaterTargetStateCurrent:
            return LCLocalizedFormat(@"Reinstall %@ %@ from %@", appName, version, source);
        case LCUpdaterTargetStateInstall:
            return LCLocalizedFormat(@"Install %@ %@ from %@", appName, version, source);
        default:
            return nil;
    }
}




/// 1.5.21: Settings-style single-choice list (checkmark on the current
/// value, explanation as the section footer). Replaces action sheets
/// whose long message iOS 26 renders as oversized capsules that clip
/// the explanation and the last option.

UIView *LCMakeAppSummaryHeader(CGFloat width,
                                      NSString *name,
                                      LCInstalledApp *installed,
                                      __unused LCAppUpdateMatch *match,
                                      LCUpdaterTargetResolution *resolution,
                                      BOOL directSource,
                                      NSString *bundleIdentifier,
                                      NSURL *iconURL,
                                      NSArray<LCSourceVersion *> *versions,
                                      NSString *subtitle,
                                      NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *displayMap,
                                      void (^manageHandler)(void),
                                      NSString *primaryTitle,
                                      LCUpdaterTargetResolution *primaryResolution,
                                      void (^primaryHandler)(void),
                                      NSString *latestLine,
                                      NSString *fileSizeLine) {
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor clearColor];
    card.layer.cornerRadius = 0;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = LCMakeAppIconView();
    LCApplyIcon(icon, installed.icon);
    if (!installed.icon && iconURL.absoluteString.length) {
        // Synchronous cache hit first: Browse/Installed just
        // rendered this icon, so it is normally in memory and
        // the header paints it in the first frame instead of
        // flashing the placeholder until the loader's queue +
        // main-queue completion lands mid-transition.
        UIImage *cached = [[LCUpdaterIconLoader sharedLoader]
            cachedIconForURL:iconURL];
        if (cached) {
            LCApplyIcon(icon, cached);
        } else {
            __weak UIImageView *weakIcon = icon;
            [[LCUpdaterIconLoader sharedLoader] loadIconURL:iconURL completion:^(UIImage *image) {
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
    kicker.text = [LCLocalized(@"App") uppercaseString];
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = [UIFont systemFontOfSize:28 weight:UIFontWeightHeavy];
    title.textColor = LCUpdaterInkColor();
    title.numberOfLines = 1;
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    [title setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    title.adjustsFontForContentSizeCategory = YES;
    title.text = name.length ? name : (installed.displayName ?: LCLocalized(@"App"));
    UILabel *tagline = [[UILabel alloc] init];
    tagline.translatesAutoresizingMaskIntoConstraints = NO;
    tagline.font = LCScaledFont(12, UIFontWeightRegular);
    tagline.textColor = LCUpdaterSecondaryTextColor();
    tagline.numberOfLines = 3;
    tagline.adjustsFontForContentSizeCategory = YES;
    tagline.lineBreakMode = NSLineBreakByTruncatingTail;
    [tagline setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    tagline.text = subtitle.length ? subtitle : nil;
    tagline.hidden = subtitle.length == 0;
    // Compact meta (Hui 2026-12-25): name + tagline + ONE
    // meta line "v1.0.3 \u00b7 858 KB \u00b7 SideStore Team Picks".
    // Bundle ID / not-installed / installed-version / latest /
    // file-size / source lines duplicated each other and the
    // sections below. Status line only when an update exists;
    // other states are named by the CTA and version rows.
    (void)bundleIdentifier;
    (void)directSource;
    (void)latestLine;
    LCUpdaterSourceDisplayIdentity *metadataIdentity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.metadataSource, displayMap);
    LCUpdaterSourceDisplayIdentity *targetIdentity =
        LCUpdaterDisplayIdentityForResolutionSource(resolution.targetSource, displayMap);
    NSMutableArray<NSString *> *metaParts = [NSMutableArray array];
    LCSourceVersion *metaVersion =
        LCUpdaterTargetVersionForResolution(resolution) ?:
        versions.firstObject;
    NSString *metaVersionText = metaVersion.displayVersion.length
        ? metaVersion.displayVersion : installed.version;
    if (metaVersionText.length) {
        [metaParts addObject:[metaVersionText hasPrefix:@"v"]
            ? metaVersionText
            : [@"v" stringByAppendingString:metaVersionText]];
    }
    // fileSizeLine arrives labeled ("File Size: 858 KB");
    // the meta line keeps only the size itself.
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
    if (sizeText.length) {
        [metaParts addObject:sizeText];
    }
    LCUpdaterSourceDisplayIdentity *metaIdentity =
        targetIdentity ?: metadataIdentity;
    NSString *sourceText = LCUpdaterWideSourceLabel(metaIdentity);
    if (sourceText.length) {
        [metaParts addObject:sourceText];
    }
    UILabel *metaLine = [[UILabel alloc] init];
    metaLine.translatesAutoresizingMaskIntoConstraints = NO;
    metaLine.font = LCScaledFont(12, UIFontWeightRegular);
    metaLine.textColor = LCUpdaterSecondaryTextColor();
    metaLine.numberOfLines = 1;
    metaLine.lineBreakMode = NSLineBreakByTruncatingTail;
    metaLine.adjustsFontForContentSizeCategory = YES;
    [metaLine setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    metaLine.text = [metaParts componentsJoinedByString:@" \u00b7 "];
    metaLine.hidden = metaLine.text.length == 0;
    if (metaIdentity.accessibleLabel.length &&
        ![metaIdentity.accessibleLabel isEqualToString:sourceText]) {
        NSMutableArray<NSString *> *accessibleParts =
            [metaParts mutableCopy];
        if (sourceText.length) {
            [accessibleParts removeObject:sourceText];
            [accessibleParts addObject:metaIdentity.accessibleLabel];
        }
        metaLine.accessibilityLabel =
            [accessibleParts componentsJoinedByString:@", "];
    }
    UILabel *status = [[UILabel alloc] init];
    status.translatesAutoresizingMaskIntoConstraints = NO;
    status.font = LCScaledFont(12, UIFontWeightSemibold);
    status.textColor = LCUpdaterAccentColor();
    status.adjustsFontForContentSizeCategory = YES;
    status.numberOfLines = 1;
    status.lineBreakMode = NSLineBreakByTruncatingTail;
    [status setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisVertical];
    BOOL showStatus =
        resolution.state == LCUpdaterTargetStateUpdate;
    status.text = showStatus
        ? LCUpdaterResolutionHeaderStatus(resolution, installed)
        : nil;
    status.hidden = !showStatus || status.text.length == 0;
    // Header actions (Hui 2026-12-25, plan A): one row at the
    // top right — primary pill plus a circular Manage gear —
    // instead of two stacked same-width pills. Colors follow
    // the shared pill semantics: Update solid blue, Install
    // light blue, Reinstall light orange.
    UIButton *primaryButton = nil;
    if (primaryHandler && primaryTitle.length) {
        primaryButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeCustom];
        primaryButton.translatesAutoresizingMaskIntoConstraints = NO;
        // Style/a11y follow the single-version resolution the
        // title was derived from, not the aggregate (another
        // source may hold the update while this target is a
        // reinstall, or vice versa). Unlock passes nil and
        // falls back to the aggregate.
        LCUpdaterTargetResolution *actionResolution =
            primaryResolution ?: resolution;
        // Circular icon button, same 32pt circle as the Manage
        // gear (Hui 2026-12-25): the text pill ("Update 1.2.0
        // (149)") squeezed name/meta into truncation. Solid
        // color + white glyph by action: Update/Install blue,
        // Reinstall orange, Unlock blue. Full action+version
        // stays in the accessibility label below.
        LCPillStyle primaryStyle =
            LCUpdaterResolutionActionStyle(actionResolution);
        BOOL unlockAction = !primaryResolution;
        NSString *primarySymbol = unlockAction
            ? @"lock.open.fill" : @"arrow.down";
        UIButtonConfiguration *primaryConfig =
            [UIButtonConfiguration filledButtonConfiguration];
        primaryConfig.background.backgroundColor =
            primaryStyle == LCPillStyleReinstall
                ? LCUpdaterWarningBadgeFillColor()
                : LCUpdaterAccentFillColor();
        primaryConfig.background.cornerRadius = 18;
        primaryConfig.baseForegroundColor =
            primaryStyle == LCPillStyleReinstall
                ? LCUpdaterWarningBadgeTextColor()
                : LCUpdaterAccentColor();
        primaryConfig.contentInsets = NSDirectionalEdgeInsetsZero;
        primaryConfig.image = [UIImage systemImageNamed:primarySymbol
            withConfiguration:[UIImageSymbolConfiguration
                configurationWithPointSize:15
                                    weight:UIImageSymbolWeightSemibold]];
        primaryButton.configuration = primaryConfig;
        // Visible title drops the version for Reinstall; the
        // accessibility label keeps app + version + source.
        primaryButton.accessibilityLabel =
            LCUpdaterInstallAccessibilityLabel(
                actionResolution,
                name.length ? name
                    : (installed.displayName ?: LCLocalized(@"App")),
                LCUpdaterResolutionVersionString(actionResolution, nil),
                targetIdentity) ?: primaryTitle;
        primaryButton.accessibilityHint = LCUpdaterInstallAccessibilityHint();
        [primaryButton addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            primaryHandler();
        }] forControlEvents:UIControlEventTouchUpInside];
    }
    UIButton *manageButton = nil;
    if (manageHandler) {
        manageButton = [LCUpdaterExpandedHitButton buttonWithType:UIButtonTypeCustom];
        manageButton.translatesAutoresizingMaskIntoConstraints = NO;
        // Icon-only 32x32 circle (plan A); the "Manage" name
        // lives in the accessibility label.
        UIButtonConfiguration *manageConfig =
            [UIButtonConfiguration plainButtonConfiguration];
        UIColor *manageBackground = nil;
        UIColor *manageForeground = nil;
        LCUpdaterPillColors(LCPillStyleNeutral,
                            &manageBackground, &manageForeground);
        manageConfig.background.backgroundColor = manageBackground;
        manageConfig.background.cornerRadius = 18;
        manageConfig.baseForegroundColor = manageForeground;
        manageConfig.contentInsets = NSDirectionalEdgeInsetsZero;
        UIImageSymbolConfiguration *gearConfig =
            [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
        manageConfig.image =
            [UIImage systemImageNamed:@"gearshape" withConfiguration:gearConfig];
        manageButton.configuration = manageConfig;
        manageButton.accessibilityLabel = LCLocalized(@"Manage");
        manageButton.accessibilityHint = LCLocalized(@"Open source linking, archives, and app options");
        [manageButton addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
            manageHandler();
        }] forControlEvents:UIControlEventTouchUpInside];
    }
    // Layout (Hui 2026-12-25, plan A): single action row at
    // the top right, [primary pill][Manage circle] with the
    // gear outermost; either button alone sits at the top
    // right by itself. Title beside the icon truncates before
    // the row, meta lines full width below the icon row. No
    // full-width bars.
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[kicker, title, tagline, metaLine, status]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 4;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    icon.layer.cornerRadius = 12;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    [card addSubview:icon];
    [card addSubview:text];
    if (primaryButton) {
        [card addSubview:primaryButton];
    }
    if (manageButton) {
        [card addSubview:manageButton];
    }
    [wrap addSubview:card];
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [icon.widthAnchor constraintEqualToConstant:44],
        [icon.heightAnchor constraintEqualToConstant:44],
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:0],
        [icon.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:12],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:12],
        [text.bottomAnchor constraintLessThanOrEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [icon.bottomAnchor constraintLessThanOrEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-16],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-4]
    ]];
    // Card height hugs the taller of icon / text stack.
    NSLayoutConstraint *textPull =
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY];
    textPull.priority = UILayoutPriorityDefaultHigh;
    [constraints addObject:textPull];
    NSLayoutConstraint *iconPull =
        [icon.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY];
    iconPull.priority = UILayoutPriorityDefaultHigh;
    [constraints addObject:iconPull];
    if (primaryButton || manageButton) {
        // Row anchored at the card's top right; Manage is
        // outermost, primary sits 8pt to its left when both
        // exist. Compression yields to the 180pt pill cap (a
        // long "Update <version>" title truncates instead of
        // breaking constraints); 999 still beats the title
        // stack's compression, so the name wraps first.
        UIView *rowLeading = nil;
        if (manageButton) {
            [constraints addObjectsFromArray:@[
                [manageButton.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
                [manageButton.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
                [manageButton.widthAnchor constraintEqualToConstant:kLCDensityLargeRound],
                [manageButton.heightAnchor constraintEqualToConstant:kLCDensityLargeRound]
            ]];
            rowLeading = manageButton;
        }
        if (primaryButton) {
            [primaryButton setContentHuggingPriority:UILayoutPriorityDefaultHigh
                                            forAxis:UILayoutConstraintAxisHorizontal];
            [primaryButton setContentCompressionResistancePriority:UILayoutPriorityRequired - 1
                                                          forAxis:UILayoutConstraintAxisHorizontal];
            [constraints addObjectsFromArray:@[
                [primaryButton.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
                [primaryButton.heightAnchor constraintEqualToConstant:kLCDensityLargeRound],
                [primaryButton.widthAnchor constraintEqualToConstant:kLCDensityLargeRound],
                manageButton
                    ? [primaryButton.trailingAnchor constraintEqualToAnchor:manageButton.leadingAnchor constant:-8]
                    : [primaryButton.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin]
            ]];
            rowLeading = primaryButton;
        }
        [constraints addObject:
            [text.trailingAnchor constraintEqualToAnchor:rowLeading.leadingAnchor constant:-kTextButtonGap]];
    } else {
        [constraints addObject:
            [text.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return wrap;
}

