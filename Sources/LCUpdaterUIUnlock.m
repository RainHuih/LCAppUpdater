// LCAppUpdater — locked-source unlock card (split from
// LCUpdaterUI.m, structural batch 3; pure move, behavior
// unchanged).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - Locked source unlock

/// Unlock prompt as a card sheet in the same style as the
/// download / waiting / confirm cards (solid background, small
/// side-by-side buttons), replacing the UIAlertController whose
/// Cancel / Buy / Unlock actions stacked into giant rows. Also
/// used message-only when the source gave no usable unlock
/// address (fields hidden, primary button is OK).
@interface LCUpdaterUnlockViewController : UIViewController <UITextFieldDelegate>
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *cardMessage;
@property (nonatomic, copy, nullable) NSString *storedUDID;
@property (nonatomic, strong, nullable) NSURL *payURL;
@property (nonatomic, assign) BOOL showsFields;
/// NO when the source has no usable HTTPS unlock address:
/// fields still show for the blank-code UDID recovery check,
/// but a non-blank code cannot be redeemed (Unlock stays
/// disabled until the code is cleared).
@property (nonatomic, assign) BOOL redeemAvailable;
@property (nonatomic, copy) void (^onUnlock)(NSString *udid, NSString *code);
@end

@implementation LCUpdaterUnlockViewController {
    UITextField *_udidField;
    UITextField *_codeField;
    UIButton *_unlockButton;
    UIStackView *_stack;
    BOOL _resolved;
    BOOL _didFocus;
    /// Fitting cache (width + Dynamic Type + content):
    /// keyboard frames re-ran full stack text layout.
    NSString *_fittingCacheKey;
    CGFloat _fittingCacheTotal;
    NSLayoutConstraint *_buttonsBottom;
    NSLayoutConstraint *_buttonsKeyboardBottom;
    UIStackView *_buttonsStack;
}
- (UITextField *)makeFieldWithPlaceholder:(NSString *)placeholder
                                     text:(NSString *)text
                       autocapitalization:(UITextAutocapitalizationType)capitalization {
    UITextField *field = [[UITextField alloc] init];
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.placeholder = placeholder;
    field.text = text;
    field.font = LCScaledFont(16, UIFontWeightRegular);
    field.adjustsFontForContentSizeCategory = YES;
    field.textColor = LCUpdaterInkColor();
    field.backgroundColor = LCUpdaterSurfaceColor();
    field.layer.cornerRadius = 12;
    field.layer.cornerCurve = kCACornerCurveContinuous;
    field.autocapitalizationType = capitalization;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    field.returnKeyType = UIReturnKeyNext;
    field.delegate = self;
    field.accessibilityLabel = placeholder;
    UIView *padding = [[UIView alloc]
        initWithFrame:CGRectMake(0, 0, 12, 1)];
    field.leftView = padding;
    field.leftViewMode = UITextFieldViewModeAlways;
    [field.heightAnchor constraintGreaterThanOrEqualToConstant:48].active = YES;
    [field addTarget:self action:@selector(fieldChanged)
        forControlEvents:UIControlEventEditingChanged];
    return field;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.view.backgroundColor = LCUpdaterPaperColor();

    UIView *iconCircle = [[UIView alloc] init];
    iconCircle.translatesAutoresizingMaskIntoConstraints = NO;
    iconCircle.backgroundColor =
        LCUpdaterAccentFillColor();
    iconCircle.layer.cornerRadius = 28;
    iconCircle.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *lock = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"lock.fill"
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithPointSize:24
                                        weight:UIImageSymbolWeightSemibold]]];
    lock.tintColor = LCUpdaterAccentColor();
    lock.contentMode = UIViewContentModeCenter;
    lock.translatesAutoresizingMaskIntoConstraints = NO;
    [iconCircle addSubview:lock];
    UIView *iconRow = [[UIView alloc] init];
    iconRow.translatesAutoresizingMaskIntoConstraints = NO;
    [iconRow addSubview:iconCircle];
    [NSLayoutConstraint activateConstraints:@[
        [iconCircle.widthAnchor constraintEqualToConstant:56],
        [iconCircle.heightAnchor constraintEqualToConstant:56],
        [iconCircle.centerXAnchor constraintEqualToAnchor:iconRow.centerXAnchor],
        [iconCircle.topAnchor constraintEqualToAnchor:iconRow.topAnchor],
        [iconCircle.bottomAnchor constraintEqualToAnchor:iconRow.bottomAnchor],
        [lock.centerXAnchor constraintEqualToAnchor:iconCircle.centerXAnchor],
        [lock.centerYAnchor constraintEqualToAnchor:iconCircle.centerYAnchor],
    ]];

    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = LCUpdaterInkColor();
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 2;
    title.adjustsFontForContentSizeCategory = YES;
    title.text = LCLocalized(@"Unlock");
    title.accessibilityTraits = UIAccessibilityTraitHeader;
    UILabel *appLabel = [[UILabel alloc] init];
    appLabel.translatesAutoresizingMaskIntoConstraints = NO;
    appLabel.font = LCScaledFont(16, UIFontWeightRegular);
    appLabel.textColor = LCUpdaterInkColor();
    appLabel.textAlignment = NSTextAlignmentCenter;
    appLabel.numberOfLines = 2;
    appLabel.adjustsFontForContentSizeCategory = YES;
    appLabel.text = self.appName;
    appLabel.hidden = self.appName.length == 0;
    UILabel *message = [[UILabel alloc] init];
    message.translatesAutoresizingMaskIntoConstraints = NO;
    message.font = LCScaledFont(12, UIFontWeightRegular);
    message.textColor = LCUpdaterSecondaryTextColor();
    message.textAlignment = NSTextAlignmentCenter;
    message.numberOfLines = 0;
    message.adjustsFontForContentSizeCategory = YES;
    message.text = self.cardMessage;

    NSMutableArray<UIView *> *rows = [NSMutableArray arrayWithObjects:
        iconRow, title, appLabel, message, nil];
    if (self.showsFields) {
        _udidField = [self makeFieldWithPlaceholder:@"UDID"
                                               text:self.storedUDID
                                 autocapitalization:UITextAutocapitalizationTypeAllCharacters];
        _codeField = [self makeFieldWithPlaceholder:LCLocalized(@"Unlock Code")
                                               text:nil
                                 autocapitalization:UITextAutocapitalizationTypeNone];
        _codeField.returnKeyType = UIReturnKeyDone;
        // E-m11: an unconsumed unlock code is a credential;
        // never show it in clear (shoulder-surfing / screenshot),
        // matching the Sync password field.
        _codeField.secureTextEntry = YES;
        [rows addObject:_udidField];
        [rows addObject:_codeField];
    }
    if (self.payURL) {
        UIButton *buy = [UIButton buttonWithType:UIButtonTypeSystem];
        buy.translatesAutoresizingMaskIntoConstraints = NO;
        UIButtonConfiguration *buyConfig =
            [UIButtonConfiguration plainButtonConfiguration];
        buyConfig.title = LCLocalized(@"Buy Unlock Code");
        buy.configuration = buyConfig;
        buy.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        buy.accessibilityLabel = LCLocalized(@"Buy Unlock Code");
        [buy addTarget:self action:@selector(buyTapped)
            forControlEvents:UIControlEventTouchUpInside];
        [buy.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
        // Hug-content centered link, not a full-width row:
        // the stack is Fill-aligned, so the button rides a
        // plain row view and only its own frame is tappable
        // (route-D m8, buttons never full-width).
        UIView *buyRow = [[UIView alloc] init];
        buyRow.translatesAutoresizingMaskIntoConstraints = NO;
        [buyRow addSubview:buy];
        [NSLayoutConstraint activateConstraints:@[
            [buy.centerXAnchor constraintEqualToAnchor:buyRow.centerXAnchor],
            [buy.topAnchor constraintEqualToAnchor:buyRow.topAnchor],
            [buy.bottomAnchor constraintEqualToAnchor:buyRow.bottomAnchor],
            [buy.leadingAnchor constraintGreaterThanOrEqualToAnchor:buyRow.leadingAnchor],
            [buy.trailingAnchor constraintLessThanOrEqualToAnchor:buyRow.trailingAnchor],
        ]];
        [rows addObject:buyRow];
    }
    _stack = [[UIStackView alloc] initWithArrangedSubviews:rows];
    for (UIView *row in rows) {
        [row setContentHuggingPriority:UILayoutPriorityRequired
                               forAxis:UILayoutConstraintAxisVertical];
    }
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.alignment = UIStackViewAlignmentFill;
    _stack.spacing = 8;
    [_stack setCustomSpacing:4 afterView:title];
    [_stack setCustomSpacing:16 afterView:message];
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    LCUpdaterHideScrollEdgeEffects(scroll);
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:scroll];
    [scroll addSubview:_stack];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *cancelConfig =
        [UIButtonConfiguration filledButtonConfiguration];
    cancelConfig.baseBackgroundColor = LCUpdaterNeutralFillColor();
    cancelConfig.baseForegroundColor = LCUpdaterInkColor();
    cancelConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    cancelConfig.background.cornerRadius = 14;
    cancelConfig.title = LCLocalized(@"Cancel");
    cancel.configuration = cancelConfig;
    cancel.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    cancel.accessibilityLabel = LCLocalized(@"Cancel");
    cancel.hidden = !self.showsFields;
    [cancel addTarget:self action:@selector(cancelTapped)
        forControlEvents:UIControlEventTouchUpInside];
    _unlockButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _unlockButton.translatesAutoresizingMaskIntoConstraints = NO;
    UIButtonConfiguration *unlockConfig =
        [UIButtonConfiguration filledButtonConfiguration];
    unlockConfig.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    unlockConfig.background.cornerRadius = 14;
    unlockConfig.baseBackgroundColor = LCUpdaterAccentFillColor();
    unlockConfig.baseForegroundColor = LCUpdaterAccentColor();
    unlockConfig.title = self.showsFields ? LCLocalized(@"Unlock")
                                           : LCLocalized(@"OK");
    _unlockButton.configuration = unlockConfig;
    _unlockButton.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    _unlockButton.accessibilityLabel = unlockConfig.title;
    [_unlockButton addTarget:self action:@selector(unlockTapped)
        forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = [[UIStackView alloc]
        initWithArrangedSubviews:@[cancel, _unlockButton]];
    buttons.axis = UILayoutConstraintAxisHorizontal;
    buttons.spacing = 8;
    buttons.distribution = UIStackViewDistributionFillEqually;
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    _buttonsStack = buttons;
    for (UIButton *button in @[cancel, _unlockButton]) {
        button.titleLabel.numberOfLines = 1;
        button.titleLabel.lineBreakMode = NSLineBreakByClipping;
        button.titleLabel.textAlignment = NSTextAlignmentCenter;
        button.titleLabel.adjustsFontSizeToFitWidth = YES;
        button.titleLabel.minimumScaleFactor = 0.7;
    }
    [self.view addSubview:buttons];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    NSLayoutConstraint *buttonsPreferredWidth = [buttons.widthAnchor
        constraintEqualToAnchor:safe.widthAnchor constant:-32];
    buttonsPreferredWidth.priority = UILayoutPriorityDefaultHigh;
    buttonsPreferredWidth.active = YES;
    UILayoutGuide *content = scroll.contentLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-12],
        [_stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16],
        [_stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [_stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
        [_stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [_stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32],
        [buttons.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [buttons.widthAnchor constraintLessThanOrEqualToConstant:340],
        [buttons.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16],
        [buttons.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16],
        [buttons.heightAnchor constraintGreaterThanOrEqualToConstant:LCScaledValue(48)],
    ]];
    // Buttons ride above the keyboard. Rest anchor +
    // keyboard anchor toggled by the handler, with the
    // same top clamp as the card alert (route-D m4
    // sibling): iOS 26 floating sheet rests at the view
    // bottom (keyboard guide rests 34pt higher at the
    // safe-area bottom = blank under buttons); older
    // sheets rest at the safe-area bottom.
    if (@available(iOS 26.0, *)) {
        _buttonsBottom = [buttons.bottomAnchor
            constraintEqualToAnchor:self.view.bottomAnchor
                           constant:-12];
    } else {
        _buttonsBottom = [buttons.bottomAnchor
            constraintEqualToAnchor:safe.bottomAnchor
                           constant:-12];
    }
    _buttonsBottom.active = YES;
    _buttonsKeyboardBottom = [buttons.bottomAnchor
        constraintEqualToAnchor:
            self.view.keyboardLayoutGuide.topAnchor
                       constant:-12];
    _buttonsKeyboardBottom.priority =
        UILayoutPriorityRequired - 1;
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(keyboardFrameChanged:)
               name:UIKeyboardWillChangeFrameNotification
             object:nil];
    [self fieldChanged];
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)keyboardFrameChanged:(NSNotification *)note {
    if (!_buttonsKeyboardBottom) {
        return;
    }
    CGRect frame =
        [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect keyboardInView = [self.view convertRect:frame
                                          fromView:nil];
    // Floating keyboard beside the card must not move
    // the buttons (card-alert sibling rule).
    BOOL overlapsHorizontally =
        CGRectGetMaxX(keyboardInView) > CGRectGetMinX(self.view.bounds) &&
        CGRectGetMinX(keyboardInView) < CGRectGetMaxX(self.view.bounds);
    CGFloat overlap = overlapsHorizontally
        ? MAX(0, CGRectGetMaxY(self.view.bounds) -
              keyboardInView.origin.y)
        : 0;
    // Top clamp (m4 sibling): the scroll view shrinks to
    // zero before the button row leaves the card top.
    CGFloat buttonsHeight =
        CGRectGetHeight(_buttonsStack.bounds);
    if (buttonsHeight <= 0) {
        buttonsHeight = LCScaledValue(48);
    }
    CGFloat keyboardTopY = overlapsHorizontally
        ? keyboardInView.origin.y
        : CGRectGetHeight(self.view.bounds);
    CGFloat minBottomY = self.view.safeAreaInsets.top +
        12 + buttonsHeight;
    CGFloat clampDelta =
        MAX(0, minBottomY - (keyboardTopY - 12));
    BOOL keyboardUp = overlap > self.view.safeAreaInsets.bottom;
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
    [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : 0.25 animations:^{
        [self.view layoutIfNeeded];
    }];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (_didFocus || !self.showsFields) {
        return;
    }
    _didFocus = YES;
    // UDID usually prefilled: go straight to the code.
    if (_udidField.text.length) {
        [_codeField becomeFirstResponder];
    } else {
        [_udidField becomeFirstResponder];
    }
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = CGRectGetWidth(self.view.bounds);
    if (width <= 0 || !_stack) {
        return;
    }
    NSString *fittingKey = [NSString stringWithFormat:
        @"%.1f|%@|%lu:%lu|%lu:%lu|%d|%d",
        width,
        self.traitCollection
            .preferredContentSizeCategory ?: @"",
        (unsigned long)self.appName.hash,
        (unsigned long)self.appName.length,
        (unsigned long)self.cardMessage.hash,
        (unsigned long)self.cardMessage.length,
        self.showsFields ? 1 : 0,
        self.payURL ? 1 : 0];
    fittingKey = [fittingKey stringByAppendingFormat:@"|safe%.1f",
        LCUpdaterCardBottomInset(self.view)];
    CGFloat total;
    if ([fittingKey isEqualToString:_fittingCacheKey]) {
        total = _fittingCacheTotal;
    } else {
        CGFloat stackHeight = LCUpdaterStackFrameHeight(
            _stack, width - 32);
        // 16 top + stack + 16 gap + 48 buttons + 16 bottom +
        // safe-area bottom (no grabber allowance).
        total = stackHeight + 12 + 12 +
            LCScaledValue(48) + 12 +
            LCUpdaterCardBottomInset(self.view);
        LCUpdaterLogCardFit(@"Unlock", total, stackHeight,
                            self.view);
        _fittingCacheKey = fittingKey;
        _fittingCacheTotal = total;
    }
    if (fabs(self.preferredContentSize.height - total) > 1) {
        self.preferredContentSize = CGSizeMake(width, total);
        if (@available(iOS 16.0, *)) {
            [self.sheetPresentationController invalidateDetents];
        }
    }
}
- (void)fieldChanged {
    if (!self.showsFields) {
        _unlockButton.enabled = YES;
        return;
    }
    NSCharacterSet *space =
        [NSCharacterSet whitespaceAndNewlineCharacterSet];
    // Code may stay blank: Unlock then runs the UDID-only
    // recovery check instead of redeeming. Without an HTTPS
    // unlock address only that blank-code check is available,
    // so a typed code disables Unlock until cleared.
    // E-m12: enable only for a VALID UDID. Enabling on any
    // non-empty text dismissed the card before the caller's
    // UDIDIsValid check ran, losing the pasted code on a
    // format typo; now the card (and code) stay until fixed.
    BOOL hasUDID = LCUpdaterUDIDIsValid(
        [_udidField.text stringByTrimmingCharactersInSet:space]);
    BOOL hasCode =
        [_codeField.text stringByTrimmingCharactersInSet:space].length > 0;
    _unlockButton.enabled = hasUDID &&
        (self.redeemAvailable || !hasCode);
}
- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    if (textField == _udidField) {
        [_codeField becomeFirstResponder];
    } else if (_unlockButton.enabled) {
        [self unlockTapped];
    }
    return YES;
}
- (void)buyTapped {
    // Keep the sheet up behind the purchase page so the code can
    // be pasted straight in on return.
    [self.view endEditing:YES];
    if (self.payURL) {
        [[UIApplication sharedApplication] openURL:self.payURL
                                           options:@{}
                                 completionHandler:nil];
    }
}
- (void)cancelTapped {
    if (_resolved) {
        return;
    }
    _resolved = YES;
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)unlockTapped {
    if (_resolved || !_unlockButton.enabled) {
        return;
    }
    if (self.showsFields && !LCUpdaterUDIDIsValid(
            [_udidField.text stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]])) {
        // Defense in depth (fieldChanged already gates the
        // button): refuse in place, never dismiss-and-lose
        // the entered code (E-m12).
        LCUpdaterShowToastOnController(self,
            LCLocalized(@"That UDID does not look valid. Check it and try again."),
            LCUpdaterToastStyleWarning);
        [_udidField becomeFirstResponder];
        return;
    }
    _resolved = YES;
    NSCharacterSet *space =
        [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *udid = [_udidField.text
        stringByTrimmingCharactersInSet:space] ?: @"";
    NSString *code = [_codeField.text
        stringByTrimmingCharactersInSet:space] ?: @"";
    void (^block)(NSString *, NSString *) = self.onUnlock;
    self.onUnlock = nil;
    [self.view endEditing:YES];
    // Dismiss first: the caller presents the waiting card from the
    // host once redemption starts.
    [self dismissViewControllerAnimated:YES completion:^{
        if (block) { block(udid, code); }
    }];
}
@end

static __weak LCUpdaterUnlockViewController *LCUpdaterActiveUnlockCard;
static void LCUpdaterPresentUnlockCardAttempt(UIViewController *host,
                                              LCUpdaterUnlockViewController *card,
                                              NSUInteger attempt);
/// Unlock card never landed (host busy for the whole retry
/// window, or UIKit refused the presentation): say so with a
/// Retry that re-runs the presentation, instead of the tap
/// silently doing nothing. Queued via PresentResult so the
/// alert itself survives whatever is covering the host.
static void LCUpdaterPresentUnlockCardTimeout(UIViewController *host,
                                              LCUpdaterUnlockViewController *card) {
    if (LCUpdaterActiveUnlockCard == card) {
        LCUpdaterActiveUnlockCard = nil;
    }
    LCLogDebug(@"Unlock card not presented (host busy)");
    UIAlertController *failed = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Unlock Failed")
                         message:LCLocalized(@"Unlock could not start. Try again.")
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak UIViewController *weakHost = host;
    [failed addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel handler:nil]];
    [failed addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Retry")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        UIViewController *retryHost = weakHost;
        if (retryHost && !card.presentingViewController) {
            LCUpdaterPresentUnlockCardAttempt(retryHost, card, 0);
        }
    }]];
    LCUpdaterPresentResult(host, failed);
}
static void LCUpdaterPresentUnlockCardAttempt(UIViewController *host,
                                              LCUpdaterUnlockViewController *card,
                                              NSUInteger attempt) {
    // Double-tap guard: a second Unlock tap while a card is up (or
    // still presenting) must not stack another card on top.
    // It must not vanish silently either: say an unlock is
    // already in progress (toast on the active card when it
    // is up, else on whatever covers the host) so the tap
    // reads as refused, not ignored. Not queued: a queued
    // card would surface stale over the first unlock's
    // waiting/result flow; the user re-taps after it ends.
    if (LCUpdaterActiveUnlockCard && LCUpdaterActiveUnlockCard != card) {
        LCLogWarn(@"Unlock card dropped (another unlock active)");
        UIViewController *target =
            LCUpdaterActiveUnlockCard.presentingViewController
                ? (UIViewController *)LCUpdaterActiveUnlockCard
                : (LCUpdaterPresentableHost(host) ?: host);
        LCUpdaterShowToastOnController(target,
            LCLocalized(
                @"An unlock for this source is already in progress."),
            LCUpdaterToastStyleWarning);
        return;
    }
    LCUpdaterActiveUnlockCard = card;
    UIViewController *presenter = LCUpdaterPresentableHost(host);
    // Unified busy: never stack the unlock card over a
    // transient card (waiting / download / confirm / card
    // alert / onboarding — only card alert + unlock were
    // checked before), into a transition, or while the
    // app is inactive. Retry, then the timeout alert.
    if (LCUpdaterPresentationBusy(host, presenter)) {
        // User left the page (tab/segment switch, push):
        // drop after a short transition grace instead of
        // popping the card over whatever they moved to.
        // Weak host: the 10s retry must not retain the host
        // page by itself (the card stays retained — it has
        // no other owner until it lands).
        BOOL hostGone = !host.isViewLoaded || !host.view.window ||
            (host.navigationController &&
             host.navigationController.topViewController != host &&
             ![host isKindOfClass:[UINavigationController class]] &&
             ![host isKindOfClass:[UITabBarController class]]);
        if (hostGone && attempt >= 5) {
            if (LCUpdaterActiveUnlockCard == card) {
                LCUpdaterActiveUnlockCard = nil;
            }
            LCLogWarn(@"Unlock card dropped (host left)");
            return;
        }
        if (attempt < 50) {
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                UIViewController *retryHost = weakHost;
                if (!retryHost) {
                    if (LCUpdaterActiveUnlockCard == card) {
                        LCUpdaterActiveUnlockCard = nil;
                    }
                    return;
                }
                LCUpdaterPresentUnlockCardAttempt(retryHost, card,
                                                  attempt + 1);
            });
        } else {
            LCUpdaterPresentUnlockCardTimeout(host, card);
        }
        return;
    }
    card.modalPresentationStyle = UIModalPresentationPageSheet;
    CGFloat width = CGRectGetWidth(presenter.view.bounds);
    if (width > 0) {
        card.view.frame = CGRectMake(0, 0, width, LCScaledValue(520));
        [card.view layoutIfNeeded];
    }
    if (card.sheetPresentationController) {
        __weak LCUpdaterUnlockViewController *weakCard = card;
        if (@available(iOS 16.0, *)) {
            UISheetPresentationControllerDetent *detent =
                [UISheetPresentationControllerDetent
                    customDetentWithIdentifier:@"LCUpdaterUnlockFit"
                    resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
                        CGFloat height = weakCard.preferredContentSize.height;
                        LCUpdaterLogDetentResolve(@"Unlock", height,
                            context.maximumDetentValue);
                        return MIN(LCUpdaterSanitizedCardHeight(
                                       height, LCScaledValue(480)),
                                   context.maximumDetentValue);
                    }];
            card.sheetPresentationController.detents = @[detent];
            card.sheetPresentationController
                .selectedDetentIdentifier = @"LCUpdaterUnlockFit";
        } else {
            card.sheetPresentationController.detents = @[
                UISheetPresentationControllerDetent.mediumDetent];
        }
        card.sheetPresentationController.prefersGrabberVisible = YES;
        card.sheetPresentationController.preferredCornerRadius = 28;
        LCUpdaterApplySolidSheetBackground(card);
    }
    __weak UIViewController *weakHost = host;
    __weak UIViewController *weakPresenter = presenter;
    LCUpdaterDismissKeyboardForPresentation(presenter);
    [presenter presentViewController:card animated:YES completion:^{
        if (card.presentingViewController ||
            weakPresenter.presentedViewController == card) {
            return;
        }
        // Presentation silently refused: retry within the
        // same budget, then surface the timeout alert.
        UIViewController *retryHost = weakHost;
        if (!retryHost) {
            return;
        }
        if (attempt < 50) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPresentUnlockCardAttempt(retryHost, card,
                                                  attempt + 1);
            });
        } else {
            LCUpdaterPresentUnlockCardTimeout(retryHost, card);
        }
    }];
}

BOOL LCUpdaterAppNeedsUnlock(LCSourceApp *app);

/// Locked (paid) source app: no downloadURL until the source is
/// unlocked for this device. Prompt UDID + unlock code, redeem via
/// unlockURL, refresh that source (now carrying ?udid=, which makes
/// downloadURLs appear), then continue into the normal download.
void LCUpdaterPresentUnlock(UIViewController *host,
                                   LCSourceApp *app,
                                   NSString *installedVersion,
                                   NSString *bundleIdentifier,
                                   NSURL *iconURL, UIImage *iconImage,
                                   LCSourceVersion *preferredVersion) {
    if (!host || !app) { return; }
    if (![NSThread isMainThread]) {
        // Card creation, snapshot reads for presentation,
        // and the present attempt are main-thread work;
        // retry / completion paths can land off-main.
        __weak UIViewController *weakHost = host;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIViewController *strongHost = weakHost;
            if (strongHost) {
                LCUpdaterPresentUnlock(strongHost, app,
                    installedVersion, bundleIdentifier, iconURL,
                    iconImage, preferredVersion);
            }
        });
        return;
    }
    __weak UIViewController *weakHost = host;
    // payURL is opened as-is: https only, any other scheme refused.
    NSURL *payURL = LCUpdaterPayURLIsAllowed(app.payURL) ? app.payURL : nil;
    LCSourceApp *capturedApp = app;
    LCSourceVersion *capturedPreferred = preferredVersion;
    // Known pre-state for the recovery verdict: Unlock is
    // only offered for a locked, undownloadable target, and
    // that is what lets a lock-flag-dropped blank-bundle
    // listing in the UDID fetch prove recovery.
    BOOL capturedTargetWasLockedUndownloadable =
        LCUpdaterAppNeedsUnlock(app);
    // Resolve the exact configured source status up front: the
    // authorization must bind to the configured URL that will be
    // refreshed (exact spelling first, canonical variant as
    // fallback), not merely to the app entry's sourceURL — a
    // spelling mismatch there left the refresh carrying no UDID
    // after a successful redeem.
    LCSourceStatus *configuredStatus = nil;
    NSString *canonicalKey = LCUpdaterCanonicalJSONSourceKey(
        app.sourceURL.absoluteString);
    for (LCSourceStatus *item in
         [LCUpdaterService sharedService].latestSnapshot.jsonStatuses) {
        if ([item.url.absoluteString
                isEqualToString:app.sourceURL.absoluteString ?: @""]) {
            configuredStatus = item;
            break;
        }
    }
    if (!configuredStatus) {
        for (LCSourceStatus *item in
             [LCUpdaterService sharedService].latestSnapshot.jsonStatuses) {
            NSString *itemKey = LCUpdaterCanonicalJSONSourceKey(
                item.url.absoluteString);
            if (canonicalKey.length &&
                [canonicalKey isEqualToString:itemKey ?: @""]) {
                configuredStatus = item;
                break;
            }
        }
    }
    NSURL *configuredURL = configuredStatus.url ?: app.sourceURL;
    // Blank-code recovery only needs the source's https
    // variant + UDID, so the fields show whenever the
    // configured source can be authorized — even with a
    // missing/http unlockURL. Only redeeming a non-blank code
    // requires the https unlockURL. With no authorization key
    // at all (userinfo / non-http(s) source) neither path can
    // persist an unlock, so no fields.
    BOOL redeemAvailable = LCUpdaterURLIsHTTPS(app.unlockURL);
    if (!LCUpdaterUnlockAuthorizationKeyForSourceURL(configuredURL)) {
        LCUpdaterUnlockViewController *card =
            [[LCUpdaterUnlockViewController alloc] init];
        card.appName = app.name;
        card.cardMessage =
            LCLocalized(@"Unlock requires an HTTPS address.");
        card.payURL = payURL;
        card.showsFields = NO;
        LCUpdaterPresentUnlockCardAttempt(host, card, 0);
        return;
    }
    // Disclose exactly which hosts receive the UDID: redeem
    // sends UDID + code to the unlock host, and the refresh
    // after redeem (or the blank-code recovery check) sends
    // the UDID to the source host. Name both, deduped when
    // they are the same host.
    NSString *sourceHost =
        LCUpdaterUnlockHTTPSVariantURL(configuredURL).host
            ?: configuredURL.host ?: @"";
    NSString *disclosure = nil;
    if (redeemAvailable) {
        NSString *unlockHost = app.unlockURL.host ?: @"";
        NSString *hosts = [unlockHost
                caseInsensitiveCompare:sourceHost] == NSOrderedSame
            ? LCLocalizedFormat(
                  @"Your UDID and unlock code will be sent to %@, and your UDID will be sent there again to refresh the source.",
                  unlockHost)
            : LCLocalizedFormat(
                  @"Your UDID and unlock code will be sent to %@. Your UDID will also be sent to %@ to refresh the source.",
                  unlockHost, sourceHost);
        disclosure = [NSString stringWithFormat:@"%@ %@",
            hosts,
            LCLocalized(@"Already unlocked for this UDID? Leave the code blank and tap Unlock to check without using a code.")];
    } else {
        disclosure = LCLocalizedFormat(
            @"Your UDID will be sent to %@ to check whether it is already unlocked and to refresh the source. This source did not provide an HTTPS unlock address, so leave the code blank: a code cannot be redeemed here.",
            sourceHost);
    }
    LCUpdaterUnlockViewController *card =
        [[LCUpdaterUnlockViewController alloc] init];
    card.appName = app.name;
    card.cardMessage = disclosure;
    card.storedUDID = [[LCUpdaterService sharedService] unlockDialogUDID];
    card.payURL = payURL;
    card.showsFields = YES;
    card.redeemAvailable = redeemAvailable;
    card.onUnlock = ^(NSString *udid, NSString *code) {
        UIViewController *controller = weakHost;
        if (!controller) { return; }
        if (!LCUpdaterUDIDIsValid(udid)) {
            // Refuse before anything is stored or sent, with
            // the reason — a mistyped UDID must not overwrite
            // the working one or consume the code.
            LCUpdaterShowToastOnController(controller,
                LCLocalized(@"That UDID does not look valid. Check it and try again."),
                LCUpdaterToastStyleWarning);
            return;
        }
        // Blank code is the UDID-only recovery check, not a
        // code redemption; the waiting card says which.
        UIViewController *wait = LCUpdaterMakeWaitingCard(
            LCLocalized(@"Unlocking"),
            code.length
                ? LCLocalized(@"Checking unlock code…")
                : LCLocalized(@"Checking whether this UDID is already unlocked…"));
        LCUpdaterPresentWaitingAlert(controller, wait, ^{
            // Shared post-unlock continuation (redeem or UDID-only
            // recovery): refresh only this source; the fetch now
            // carries ?udid= so downloadURLs are filled in, then
            // continue into the download below.
            void (^proceedAfterUnlock)(NSString *) =
                ^(NSString *message) {
                LCSourceStatus *status = configuredStatus;
                NSString *key = canonicalKey;
                if (!status) {
                    status = [[LCSourceStatus alloc] init];
                    status.url = configuredURL;
                }
                [[LCUpdaterService sharedService]
                    refreshSingleSourceWithStatus:status
                                       completion:^(LCUpdaterSnapshot *snapshot) {
                    [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
                    // Whole-library rebind scan + per-candidate
                    // download-policy evaluation run off-main
                    // (the waiting card stays up); only the
                    // dismiss/download continuation returns to
                    // the main queue. Model objects are read,
                    // never mutated, in the scan.
                    dispatch_async(dispatch_get_global_queue(
                                       QOS_CLASS_USER_INITIATED, 0), ^{
                    // Rebind to the refreshed app by exact source +
                    // bundle identity (canonical source as fallback).
                    NSMutableArray<LCSourceApp *> *candidates =
                        [NSMutableArray array];
                    NSMutableArray<NSNumber *> *exactSources =
                        [NSMutableArray array];
                    for (LCSourceApp *candidate in snapshot.library) {
                        // Cheap identity first: the canonical
                        // source key parse only runs for a
                        // same-app candidate whose source is
                        // not already an exact string match.
                        // (Previously every library app paid
                        // the canonical parse.)
                        BOOL sameApp = bundleIdentifier.length
                            ? [candidate.bundleIdentifier
                                  caseInsensitiveCompare:bundleIdentifier] == NSOrderedSame
                            : [candidate.name isEqualToString:capturedApp.name];
                        if (!sameApp) {
                            continue;
                        }
                        BOOL exactSource =
                            [candidate.sourceURL.absoluteString
                                isEqualToString:capturedApp.sourceURL.absoluteString ?: @""];
                        BOOL sameSource = exactSource || (key.length &&
                            [key isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                                candidate.sourceURL.absoluteString) ?: @""]);
                        if (sameSource) {
                            [candidates addObject:candidate];
                            [exactSources addObject:@(exactSource)];
                        }
                    }
                    // Continue with the version the user tapped (or
                    // the aggregate target the caller resolved), not
                    // merely the first URL-bearing row: match its
                    // identity in the refreshed app and require the
                    // download policy to allow it. Only with no
                    // preferred version does a policy-allowed
                    // version make a candidate usable. Which
                    // usable candidate is installed is the
                    // rebind policy's call: with a blank bundle
                    // ID the match is name-only, and a free
                    // downloadable same-name twin must never be
                    // installed in place of the locked-flagged
                    // target — the locked candidate wins, and
                    // an ambiguous name match installs nothing.
                    NSMutableArray *usableVersions =
                        [NSMutableArray array];
                    NSMutableArray<NSDictionary *> *candidateFacts =
                        [NSMutableArray array];
                    for (NSUInteger i = 0; i < candidates.count; i++) {
                        LCSourceApp *candidate = candidates[i];
                        LCSourceVersion *usable = nil;
                        for (LCSourceVersion *item in candidate.versions) {
                            BOOL allowed = item.downloadURL &&
                                LCUpdaterEvaluateArchiveDownloadURL(
                                    item.downloadURL,
                                    item.sourceURL ?: candidate.sourceURL,
                                    candidate.isGitHub).allowed;
                            if (!allowed) {
                                continue;
                            }
                            if (capturedPreferred) {
                                BOOL sameVersion =
                                    [item.version isEqualToString:capturedPreferred.version ?: @""] &&
                                    [(item.buildVersion ?: @"")
                                        isEqualToString:capturedPreferred.buildVersion ?: @""] &&
                                    [(item.absoluteVersion ?: @"")
                                        isEqualToString:capturedPreferred.absoluteVersion ?: @""];
                                if (!sameVersion) {
                                    continue;
                                }
                            }
                            usable = item;
                            break;
                        }
                        [usableVersions addObject:
                            usable ?: (id)[NSNull null]];
                        [candidateFacts addObject:@{
                            @"locked": @(candidate.locked),
                            @"exactSource": exactSources[i],
                            @"usable": @(usable != nil),
                        }];
                    }
                    NSInteger rebindIndex =
                        LCUpdaterUnlockRebindCandidateIndex(
                            candidateFacts,
                            bundleIdentifier.length == 0);
                    LCSourceApp *unlocked = nil;
                    LCSourceVersion *version = nil;
                    if (rebindIndex >= 0) {
                        unlocked = candidates[(NSUInteger)rebindIndex];
                        version = usableVersions[(NSUInteger)rebindIndex];
                    }
                    if (!unlocked) {
                        unlocked = candidates.firstObject;
                    }
                    dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterDismissWaitingAlert(wait, ^{
                        UIViewController *host3 = weakHost;
                        if (!host3) { return; }
                        if (!version) {
                            LCUpdaterShowToastOnController(host3,
                                message.length ? message
                                    : LCLocalized(@"Unlocked. Refresh the source to download."),
                                LCUpdaterToastStyleSuccess);
                            return;
                        }
                        LCUpdaterDownloadThenInstall(
                            host3, unlocked.name, installedVersion,
                            version.displayVersion, version,
                            bundleIdentifier.length ? bundleIdentifier
                                : unlocked.bundleIdentifier,
                            LCLocalized(@"Install"));
                        (void)iconURL; (void)iconImage;
                    });
                    });
                    });
                }];
            };
            if (code.length == 0) {
                // UDID-only recovery: the server may already have
                // authorized this UDID (a code redeemed earlier
                // whose authorization was not applied). Check
                // without consuming a code.
                [[LCUpdaterService sharedService]
                    recoverUnlockForSourceURL:configuredURL
                                         udid:udid
                             bundleIdentifier:bundleIdentifier
                                      appName:capturedApp.name
               targetWasLockedUndownloadable:
                   capturedTargetWasLockedUndownloadable
                                   completion:^(BOOL recovered) {
                    if (recovered) {
                        proceedAfterUnlock(nil);
                        return;
                    }
                    UIViewController *host2 = weakHost;
                    LCUpdaterDismissWaitingAlert(wait, ^{
                        UIAlertController *failed = [UIAlertController
                            alertControllerWithTitle:LCLocalized(@"Unlock Failed")
                                             message:redeemAvailable
                                                 ? LCLocalized(@"Could not confirm this UDID is unlocked for this source. Enter an unlock code to continue, or try again.")
                                                 : LCLocalized(@"Could not confirm this UDID is unlocked for this source. Try again later.")
                                      preferredStyle:UIAlertControllerStyleAlert];
                        [failed addAction:[UIAlertAction
                            actionWithTitle:LCLocalized(@"OK")
                                      style:UIAlertActionStyleDefault handler:nil]];
                        LCUpdaterPresentResult(host2, failed);
                    });
                }];
                return;
            }
            [[LCUpdaterService sharedService]
                redeemUnlockCode:code udid:udid
                       unlockURL:capturedApp.unlockURL
                       sourceURL:configuredURL
                bundleIdentifier:bundleIdentifier
                         appName:capturedApp.name
  targetWasLockedUndownloadable:
      capturedTargetWasLockedUndownloadable
                      completion:^(BOOL success, NSString *message) {
                if (!success) {
                    UIViewController *host2 = weakHost;
                    LCUpdaterDismissWaitingAlert(wait, ^{
                        // A code already redeemed for this UDID
                        // fails here; point at the blank-code
                        // recovery check instead of a dead end.
                        NSString *failure = [NSString
                            stringWithFormat:@"%@ %@",
                                message.length ? message
                                    : LCLocalized(@"Unlock failed. Check the code and try again."),
                                LCLocalized(@"If this UDID was already unlocked, leave the code blank and tap Unlock to check without using a code.")];
                        UIAlertController *failed = [UIAlertController
                            alertControllerWithTitle:LCLocalized(@"Unlock Failed")
                                             message:failure
                                      preferredStyle:UIAlertControllerStyleAlert];
                        [failed addAction:[UIAlertAction
                            actionWithTitle:LCLocalized(@"OK")
                                      style:UIAlertActionStyleDefault handler:nil]];
                        LCUpdaterPresentResult(host2, failed);
                    });
                    return;
                }
                proceedAfterUnlock(message);
            }];
        }, ^{
            // Waiting card could not be presented: the unlock never
            // started. Say so, with a way to retry, instead of
            // silently dropping it.
            UIViewController *host2 = weakHost;
            if (!host2) { return; }
            UIAlertController *failed = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Unlock Failed")
                                 message:LCLocalized(@"Unlock could not start. Try again.")
                          preferredStyle:UIAlertControllerStyleAlert];
            [failed addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Cancel")
                          style:UIAlertActionStyleCancel handler:nil]];
            [failed addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Retry")
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                UIViewController *retryHost = weakHost;
                if (retryHost) {
                    LCUpdaterPresentUnlock(retryHost, capturedApp,
                        installedVersion, bundleIdentifier,
                        iconURL, iconImage, capturedPreferred);
                }
            }]];
            LCUpdaterPresentResult(host2, failed);
        });
    };
    LCUpdaterPresentUnlockCardAttempt(host, card, 0);
}

/// YES when the app is locked and still has no downloadable version:
/// the action pill is Unlock, not Install/Update.
BOOL LCUpdaterAppNeedsUnlock(LCSourceApp *app) {
    if (!app.locked) { return NO; }
    for (LCSourceVersion *version in app.versions) {
        if (version.downloadURL) { return NO; }
    }
    return YES;
}
