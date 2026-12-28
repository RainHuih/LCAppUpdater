// LCAppUpdater — Cloud Sync settings page (issue #35).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"
#import "LCUpdaterSyncCrypto.h"
#import "LCUpdaterSyncPayload.h"

#pragma mark - Shared helpers

/// Shared Settings row style (margins, fonts, separator inset,
/// icon-tile reset); Sync rows additionally reset accessory and
/// selection state, which callers opt back into per row.
static void LCSyncStyleCell(UITableViewCell *cell) {
    LCUpdaterStyleSettingsCell(cell);
    cell.textLabel.textColor = [UIColor labelColor];
    cell.textLabel.textAlignment = NSTextAlignmentNatural;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
}

/// Local device label for the Last Sync row (for example the
/// user's iPhone name). Display only: never synced, never sent
/// anywhere, and no UDID involved. On iOS 16+ without the
/// user-assigned-device-name entitlement the system name is just
/// the generic model class ("iPhone"/"iPad"), so append a short
/// suffix of the random sync device id to tell same-model
/// devices apart; a real custom name is shown as-is.
static NSString *LCSyncDeviceLabel(void) {
    NSString *name = [[UIDevice currentDevice].name
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!name.length) {
        name = [UIDevice currentDevice].userInterfaceIdiom ==
                       UIUserInterfaceIdiomPad
                   ? @"iPad"
                   : @"iPhone";
    }
    if ([name isEqualToString:@"iPhone"] ||
        [name isEqualToString:@"iPad"]) {
        NSString *suffix = [LCUpdaterGistSync sharedSync].shortDeviceId;
        if (suffix.length) {
            return [NSString stringWithFormat:@"%@ %@", name, suffix];
        }
    }
    return name;
}

/// Compact "Dec 25, 10:32 AM" for the Last Sync row: the
/// medium-style LCFormatDateTime wrapped to two lines once the
/// device label was appended.
static NSString *LCSyncShortDateTime(NSDate *date) {
    // Cached per locale+zone (main-thread cell path):
    // alloc + dateFormatFromTemplate per configure is slow.
    static NSDateFormatter *fmt;
    static NSString *fmtKey;
    NSLocale *locale = LCUpdaterUILocale();
    NSString *key = [NSString stringWithFormat:@"%@|%@",
        locale.localeIdentifier, NSTimeZone.localTimeZone.name];
    if (!fmt || ![fmtKey isEqualToString:key]) {
        fmt = [[NSDateFormatter alloc] init];
        fmt.locale = locale;
        fmt.dateFormat = [NSDateFormatter
            dateFormatFromTemplate:@"MMM d j:mm"
                           options:0
                            locale:locale];
        fmtKey = key;
    }
    return [fmt stringFromDate:date];
}

static void LCSyncSetIcon(UITableViewCell *cell, NSString *symbol,
                          UIColor *tint) {
    LCUpdaterSetCellIconTile(cell, symbol, tint);
}

static NSString *LCSyncIssueHint(NSString *code) {
    if ([code isEqualToString:@"tooShort"]) {
        return LCLocalized(@"Use at least 12 characters.");
    }
    if ([code isEqualToString:@"insufficientClasses"]) {
        return LCLocalized(@"Mix at least 3 of: lowercase, uppercase, "
                            @"digits, symbols (or use 16+ characters).");
    }
    if ([code isEqualToString:@"pureDigits"]) {
        return LCLocalized(@"Digits only are not allowed.");
    }
    if ([code isEqualToString:@"sequence"]) {
        return LCLocalized(@"Avoid sequences like abc or 1234.");
    }
    if ([code isEqualToString:@"repeated"]) {
        return LCLocalized(@"Avoid repeated characters or patterns.");
    }
    if ([code isEqualToString:@"commonPassword"]) {
        return LCLocalized(@"This password is too common.");
    }
    if ([code isEqualToString:@"tooLong"]) {
        return LCLocalized(@"Password is too long.");
    }
    return nil;
}

static NSString *LCSyncStrengthName(NSInteger score) {
    if (score < 50) {
        return LCLocalized(@"Weak");
    }
    if (score < 70) {
        return LCLocalized(@"Fair");
    }
    if (score < 85) {
        return LCLocalized(@"Good");
    }
    return LCLocalized(@"Strong");
}

/// Engine completions carry an English message key; render it in
/// the UI language, falling back to a local default when absent.
/// (An already-localized string passes through LCLocalized as-is.)
/// A key containing %@ carries its detail after a newline (the
/// dropped entry's kind/id, the largest kinds): localize the
/// format, then substitute the detail verbatim.
static NSString *LCSyncMessageText(NSString *messageKey,
                                   NSString *fallbackKey) {
    if (!messageKey.length) {
        return fallbackKey.length ? LCLocalized(fallbackKey) : @"";
    }
    NSRange separator = [messageKey rangeOfString:@"\n"];
    if (separator.location != NSNotFound) {
        NSString *format =
            [messageKey substringToIndex:separator.location];
        NSString *detail =
            [messageKey substringFromIndex:separator.location + 1];
        if ([format containsString:@"%@"]) {
            return LCLocalizedFormat(format, detail);
        }
    }
    return LCLocalized(messageKey);
}

static BOOL LCSyncHasToken(void) {
    return LCUpdaterGitHubTokenRead().length > 0;
}

static NSString *LCSyncTokenMessage(void) {
    return LCLocalized(@"Configure a GitHub token first "
                        @"(Settings > GitHub > Edit), then enable "
                        @"Cloud Sync.");
}

#pragma mark - Strength view

/// Live password-strength readout: label + score bar + issue
/// hints. Shared by the enable form and the change/reset forms.
@interface LCSyncStrengthView : UIView
- (void)updateWithPassword:(NSString *)password
                   confirm:(NSString *)confirm;
@end

@implementation LCSyncStrengthView {
    UILabel *_titleLabel;
    UIProgressView *_bar;
    UILabel *_hintLabel;
}

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) {
        return nil;
    }
    _titleLabel = [[UILabel alloc] init];
    _titleLabel.font = LCScaledFont(14, UIFontWeightMedium);
    _titleLabel.adjustsFontForContentSizeCategory = YES;
    _titleLabel.textColor = [UIColor labelColor];
    _bar = [[UIProgressView alloc]
        initWithProgressViewStyle:UIProgressViewStyleDefault];
    [_bar.heightAnchor constraintEqualToConstant:6].active = YES;
    _hintLabel = [[UILabel alloc] init];
    _hintLabel.font = LCScaledFont(13, UIFontWeightRegular);
    _hintLabel.adjustsFontForContentSizeCategory = YES;
    _hintLabel.textColor = [UIColor secondaryLabelColor];
    _hintLabel.numberOfLines = 0;
    UIStackView *stack = [[UIStackView alloc]
        initWithArrangedSubviews:@[_titleLabel, _bar, _hintLabel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 4;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:self.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    [self updateWithPassword:@"" confirm:@""];
    return self;
}

- (void)updateWithPassword:(NSString *)password
                   confirm:(NSString *)confirm {
    LCUpdaterSyncPasswordAssessment *assessment =
        LCUpdaterSyncAssessPassword(password ?: @"");
    if (password.length) {
        _titleLabel.text = LCLocalizedFormat(
            @"Password Strength: %@", LCSyncStrengthName(assessment.score));
    } else {
        _titleLabel.text = LCLocalized(@"Password Strength");
    }
    _bar.progress = password.length
        ? MAX(0.02f, (float)assessment.score / 100.0f) : 0;
    _bar.progressTintColor = assessment.score < 50
        ? [UIColor systemRedColor]
        : (assessment.score < 70 ? [UIColor systemOrangeColor]
                                 : [UIColor systemGreenColor]);
    NSMutableArray<NSString *> *hints = [NSMutableArray array];
    for (NSString *code in assessment.issueCodes) {
        NSString *hint = LCSyncIssueHint(code);
        if (hint.length && ![hints containsObject:hint]) {
            [hints addObject:hint];
        }
    }
    if (confirm.length && ![confirm isEqualToString:password ?: @""]) {
        [hints addObject:LCLocalized(@"Passwords do not match.")];
    }
    _hintLabel.text = [hints componentsJoinedByString:@"\n"];
    _hintLabel.hidden = hints.count == 0;
    self.accessibilityLabel = _hintLabel.text.length
        ? [NSString stringWithFormat:@"%@. %@",
                                     _titleLabel.text, _hintLabel.text]
        : _titleLabel.text;
}

@end

#pragma mark - Password field cell

static const NSInteger kLCSyncFieldTag = 3501;
static const NSInteger kLCSyncStrengthTag = 3502;
static const NSInteger kLCSyncWarningTag = 3503;
static const NSInteger kLCSyncActionButtonTag = 3504;

/// Secure field filling the cell at the Settings margins.
/// The field is created once per cell (tag) and reconfigured on
/// reuse; callers keep the text in an ivar so reloads restore it.
static UITextField *LCSyncFieldInCell(UITableViewCell *cell) {
    UITextField *field =
        (UITextField *)[cell.contentView viewWithTag:kLCSyncFieldTag];
    if (!field) {
        field = [[UITextField alloc] init];
        field.tag = kLCSyncFieldTag;
        field.translatesAutoresizingMaskIntoConstraints = NO;
        field.secureTextEntry = YES;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.keyboardType = UIKeyboardTypeASCIICapable;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.font = LCScaledFont(16, UIFontWeightRegular);
        field.adjustsFontForContentSizeCategory = YES;
        field.textColor = [UIColor labelColor];
        [cell.contentView addSubview:field];
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor
                constraintEqualToAnchor:cell.contentView.leadingAnchor
                               constant:kCellMargin],
            [field.trailingAnchor
                constraintEqualToAnchor:cell.contentView.trailingAnchor
                               constant:-kCellMargin],
            // 8pt scale, matching the strength/warning
            // cells in this file (was 5).
            [field.topAnchor
                constraintEqualToAnchor:cell.contentView.topAnchor
                               constant:8],
            [field.bottomAnchor
                constraintEqualToAnchor:cell.contentView.bottomAnchor
                               constant:-8],
            [field.heightAnchor constraintGreaterThanOrEqualToConstant:34],
        ]];
    }
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return field;
}

static LCSyncStrengthView *LCSyncStrengthInCell(UITableViewCell *cell) {
    LCSyncStrengthView *view = (LCSyncStrengthView *)
        [cell.contentView viewWithTag:kLCSyncStrengthTag];
    if (!view) {
        view = [[LCSyncStrengthView alloc] init];
        view.tag = kLCSyncStrengthTag;
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:view];
        [NSLayoutConstraint activateConstraints:@[
            [view.leadingAnchor
                constraintEqualToAnchor:cell.contentView.leadingAnchor
                               constant:kCellMargin],
            [view.trailingAnchor
                constraintEqualToAnchor:cell.contentView.trailingAnchor
                               constant:-kCellMargin],
            [view.topAnchor
                constraintEqualToAnchor:cell.contentView.topAnchor
                               constant:8],
            [view.bottomAnchor
                constraintEqualToAnchor:cell.contentView.bottomAnchor
                               constant:-8],
        ]];
    }
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return view;
}

/// Multiline warning text with a leading triangle icon.
static void LCSyncConfigureWarningCell(UITableViewCell *cell,
                                       NSString *text) {
    UIView *wrap = [cell.contentView viewWithTag:kLCSyncWarningTag];
    UILabel *label = nil;
    if (!wrap) {
        wrap = [[UIView alloc] init];
        wrap.tag = kLCSyncWarningTag;
        wrap.translatesAutoresizingMaskIntoConstraints = NO;
        UIImageView *icon = [[UIImageView alloc] init];
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration
            configurationWithPointSize:17 weight:UIImageSymbolWeightMedium];
        icon.image = [UIImage systemImageNamed:@"exclamationmark.triangle.fill"
                             withConfiguration:config];
        icon.tintColor = [UIColor systemOrangeColor];
        icon.contentMode = UIViewContentModeCenter;
        label = [[UILabel alloc] init];
        label.tag = 1;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.font = LCScaledFont(13, UIFontWeightRegular);
        label.adjustsFontForContentSizeCategory = YES;
        label.textColor = [UIColor labelColor];
        label.numberOfLines = 0;
        [wrap addSubview:icon];
        [wrap addSubview:label];
        [cell.contentView addSubview:wrap];
        [NSLayoutConstraint activateConstraints:@[
            [wrap.leadingAnchor
                constraintEqualToAnchor:cell.contentView.leadingAnchor
                               constant:kCellMargin],
            [wrap.trailingAnchor
                constraintEqualToAnchor:cell.contentView.trailingAnchor
                               constant:-kCellMargin],
            [wrap.topAnchor
                constraintEqualToAnchor:cell.contentView.topAnchor
                               constant:8],
            [wrap.bottomAnchor
                constraintEqualToAnchor:cell.contentView.bottomAnchor
                               constant:-8],
            [icon.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor],
            [icon.topAnchor constraintEqualToAnchor:wrap.topAnchor],
            [icon.widthAnchor constraintEqualToConstant:24],
            [label.leadingAnchor
                constraintEqualToAnchor:icon.trailingAnchor constant:8],
            [label.trailingAnchor
                constraintEqualToAnchor:wrap.trailingAnchor],
            [label.topAnchor constraintEqualToAnchor:wrap.topAnchor],
            [label.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor],
        ]];
    } else {
        label = (UILabel *)[wrap viewWithTag:1];
    }
    label.text = text;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
}

/// Centered primary-action pill (password form, Enable row):
/// hugs its title (plus spinner) up to a 340pt cap, 44pt
/// tall, never edge-to-edge. The full-width centered text
/// row read as a giant button (Hui, beta.9); the cell keeps
/// its inset-grouped card look and the pill sits inside it.
/// Created once per cell (tag) and reconfigured on reuse by
/// the view controller.
static UIButton *LCSyncActionButtonInCell(UITableViewCell *cell) {
    UIButton *button = (UIButton *)
        [cell.contentView viewWithTag:kLCSyncActionButtonTag];
    if (!button) {
        button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = kLCSyncActionButtonTag;
        button.translatesAutoresizingMaskIntoConstraints = NO;
        button.titleLabel.font =
            LCScaledFont(16, UIFontWeightSemibold);
        button.titleLabel.adjustsFontForContentSizeCategory = YES;
        button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [cell.contentView addSubview:button];
        [NSLayoutConstraint activateConstraints:@[
            [button.centerXAnchor
                constraintEqualToAnchor:cell.contentView.centerXAnchor],
            // Hug content, capped: the side inequalities also
            // keep 16pt clear on narrow cells, where the cap
            // alone would still touch the card edges.
            [button.widthAnchor
                constraintLessThanOrEqualToConstant:340],
            [button.leadingAnchor
                constraintGreaterThanOrEqualToAnchor:
                    cell.contentView.leadingAnchor
                                            constant:16],
            [button.trailingAnchor
                constraintLessThanOrEqualToAnchor:
                    cell.contentView.trailingAnchor
                                         constant:-16],
            [button.heightAnchor constraintEqualToConstant:44],
            [button.topAnchor
                constraintEqualToAnchor:cell.contentView.topAnchor
                               constant:8],
            [button.bottomAnchor
                constraintEqualToAnchor:cell.contentView.bottomAnchor
                               constant:-8],
        ]];
    }
    cell.textLabel.text = nil;
    cell.detailTextLabel.text = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return button;
}

/// Title/state for a primary-action pill. Active (valid or
/// busy) is blue-filled; inactive is gray. Busy shows the
/// configuration spinner. Enabled is separate from active:
/// the Enable pill stays tappable while gray when the token
/// is missing, so a tap can explain what to configure first.
static void LCSyncConfigureActionButton(UIButton *button,
                                        NSString *title,
                                        BOOL active, BOOL busy,
                                        BOOL enabled) {
    UIButtonConfiguration *config =
        [UIButtonConfiguration filledButtonConfiguration];
    config.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    config.background.cornerRadius = 22;
    config.contentInsets =
        NSDirectionalEdgeInsetsMake(0, 24, 0, 24);
    config.titleLineBreakMode = NSLineBreakByTruncatingTail;
    config.title = title;
    if (active) {
        config.baseBackgroundColor = [UIColor systemBlueColor];
        config.baseForegroundColor = [UIColor whiteColor];
    } else {
        config.baseBackgroundColor =
            [UIColor tertiarySystemFillColor];
        config.baseForegroundColor = [UIColor secondaryLabelColor];
    }
    config.showsActivityIndicator = busy;
    button.configuration = config;
    // After configuration: assigning it resets the title font.
    button.titleLabel.font = LCScaledFont(16, UIFontWeightSemibold);
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    button.enabled = enabled;
    button.accessibilityLabel = title;
}

#pragma mark - Change / reset password form

typedef NS_ENUM(NSInteger, LCSyncPasswordMode) {
    LCSyncPasswordModeChange = 0,
    LCSyncPasswordModeReset,
    /// Re-enter the existing sync password (wrong-password /
    /// key-missing recovery). No strength or confirm check: the
    /// password already exists, it only has to decrypt.
    LCSyncPasswordModeReenter,
};

/// Pushed form for Change Password (current/new/confirm) and
/// Forgot Password reset (new/confirm + warning). A pushed page
/// (not a card alert) so the strength readout and the action
/// row's enabled state can update live while typing.
@interface LCUpdaterSyncPasswordViewController
    : UITableViewController <UITextFieldDelegate>
- (instancetype)initWithMode:(LCSyncPasswordMode)mode
                  onFinished:(void (^)(BOOL success,
                                       BOOL needsConfirmation,
                                       NSDictionary *counts,
                                       NSString *messageKey))onFinished;
@end

@implementation LCUpdaterSyncPasswordViewController {
    LCSyncPasswordMode _mode;
    void (^_onFinished)(BOOL success, BOOL needsConfirmation,
                        NSDictionary *counts, NSString *messageKey);
    NSString *_current;
    NSString *_password;
    NSString *_confirm;
    BOOL _busy;
    __weak LCSyncStrengthView *_strengthView;
    __weak UITableViewCell *_actionCell;
}

- (instancetype)initWithMode:(LCSyncPasswordMode)mode
                  onFinished:(void (^)(BOOL, BOOL, NSDictionary *,
                                       NSString *))onFinished {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _mode = mode;
        _onFinished = [onFinished copy];
        _current = @"";
        _password = @"";
        _confirm = @"";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = _mode == LCSyncPasswordModeChange
        ? LCLocalized(@"Change Password")
        : (_mode == LCSyncPasswordModeReset
               ? LCLocalized(@"Forgot Password")
               : LCLocalized(@"Re-enter Password"));
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    // Warning / strength / action-pill rows run well past
    // 44; a 44 estimate made the scroll position jump as
    // real heights landed.
    self.tableView.estimatedRowHeight = 56;
    self.tableView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 2;
    }
    LCApplyCardSectionInset(self.tableView);
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (_busy) {
        // Re-lock after a page pushed over the busy form
        // (viewWillDisappear restored the shared gesture
        // for that page).
        self.navigationItem.hidesBackButton = YES;
        self.navigationController.interactivePopGestureRecognizer
            .enabled = NO;
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Never leave the shared pop gesture disabled for the
    // page that replaces this form.
    self.navigationController.interactivePopGestureRecognizer
        .enabled = YES;
}

- (BOOL)formValid {
    if (_busy || !_password.length) {
        return NO;
    }
    if (_mode == LCSyncPasswordModeReenter) {
        return YES; // Existing password: decrypting is the check.
    }
    if (![_password isEqualToString:_confirm]) {
        return NO;
    }
    if (_mode == LCSyncPasswordModeChange && !_current.length) {
        return NO;
    }
    return LCUpdaterSyncAssessPassword(_password).acceptable;
}

- (NSInteger)fieldCount {
    switch (_mode) {
        case LCSyncPasswordModeChange: return 3;
        case LCSyncPasswordModeReset: return 2;
        case LCSyncPasswordModeReenter: return 1;
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // Change and Reset show the warning card as their own
    // first section: both rotate to a new Gist under the new
    // password and delete the old copy, so other devices stop
    // syncing until the new password is entered on each.
    return _mode == LCSyncPasswordModeReenter ? 2 : 3;
}

// Untitled sections: no default insetGrouped header
// padding (Settings gap mechanism, Hui 2026-12-26).
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 8;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    NSInteger formSection =
        _mode == LCSyncPasswordModeReenter ? 0 : 1;
    if (section == formSection) {
        // Fields + strength readout (re-enter has no readout).
        return [self fieldCount] +
               (_mode == LCSyncPasswordModeReenter ? 0 : 1);
    }
    return 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSInteger formSection =
        _mode == LCSyncPasswordModeReenter ? 0 : 1;
    NSInteger actionSection = formSection + 1;
    if (indexPath.section == actionSection) {
        UITableViewCell *cell =
            [tableView dequeueReusableCellWithIdentifier:@"syncpwaction"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleDefault
              reuseIdentifier:@"syncpwaction"];
        }
        LCSyncStyleCell(cell);
        UIButton *button = LCSyncActionButtonInCell(cell);
        [button removeTarget:self action:NULL
            forControlEvents:UIControlEventTouchUpInside];
        [button addTarget:self action:@selector(actionButtonTapped:)
            forControlEvents:UIControlEventTouchUpInside];
        [self configureActionButton:button];
        _actionCell = cell;
        return cell;
    }
    if (_mode != LCSyncPasswordModeReenter && indexPath.section == 0) {
        UITableViewCell *cell =
            [tableView dequeueReusableCellWithIdentifier:@"syncpwresetwarn"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleDefault
              reuseIdentifier:@"syncpwresetwarn"];
        }
        LCSyncStyleCell(cell);
        LCUpdaterGistSync *sync = [LCUpdaterGistSync sharedSync];
        NSMutableString *warning = [NSMutableString stringWithString:
            _mode == LCSyncPasswordModeChange
                ? LCLocalized(
                      @"Changing the password writes the cloud copy "
                       @"to a new private Gist under the new "
                       @"password and deletes the old cloud copy. "
                       @"Other devices will stop syncing until you "
                       @"enter the new password on each of them.")
                : LCLocalized(
                      @"Resetting writes this device's data under the "
                       @"new password to a new private Gist and deletes "
                       @"the old cloud copy. The old cloud copy can no "
                       @"longer be recovered, and other devices must "
                       @"enable again with the new password.")];
        if (_mode == LCSyncPasswordModeReset &&
            !sync.includeTranslation) {
            [warning appendFormat:@"\n%@", LCLocalized(
                @"Translation settings are excluded on this device, "
                 @"so the cloud translation settings (including API "
                 @"keys) will be deleted unless the saved sync key "
                 @"can still open the old copy.")];
        }
        if (_mode == LCSyncPasswordModeReset &&
            !sync.includeUIPrefs) {
            [warning appendFormat:@"\n%@", LCLocalized(
                @"UI preferences are excluded on this device, so "
                 @"the cloud UI preferences will be deleted unless "
                 @"the saved sync key can still open the old copy.")];
        }
        if (_mode == LCSyncPasswordModeReset) {
            [warning appendFormat:@"\n%@", LCLocalized(
                @"If the GitHub token now belongs to a different "
                 @"account, a new private Gist is created in that "
                 @"account instead.")];
        }
        LCSyncConfigureWarningCell(cell, warning);
        return cell;
    }
    NSInteger fieldCount = [self fieldCount];
    if (indexPath.row == fieldCount) {
        UITableViewCell *cell =
            [tableView dequeueReusableCellWithIdentifier:@"syncpwstrength"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleDefault
              reuseIdentifier:@"syncpwstrength"];
        }
        LCSyncStyleCell(cell);
        _strengthView = LCSyncStrengthInCell(cell);
        [_strengthView updateWithPassword:_password confirm:_confirm];
        return cell;
    }
    BOOL isCurrent = _mode == LCSyncPasswordModeChange &&
        indexPath.row == 0;
    BOOL isConfirm = _mode != LCSyncPasswordModeReenter &&
        indexPath.row == fieldCount - 1;
    NSString *identifier = isCurrent ? @"syncpwcurrent"
        : (isConfirm ? @"syncpwconfirm" : @"syncpwnew");
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleDefault
          reuseIdentifier:identifier];
    }
    LCSyncStyleCell(cell);
    UITextField *field = LCSyncFieldInCell(cell);
    field.placeholder = isCurrent ? LCLocalized(@"Current Password")
        : (isConfirm ? LCLocalized(@"Confirm New Password")
                     : (_mode == LCSyncPasswordModeReenter
                            ? LCLocalized(@"Sync Password")
                            : LCLocalized(@"New Password")));
    field.accessibilityIdentifier = identifier;
    field.text = isCurrent ? _current : (isConfirm ? _confirm : _password);
    field.textContentType =
        (isCurrent || _mode == LCSyncPasswordModeReenter)
            ? UITextContentTypePassword
            : UITextContentTypeNewPassword;
    field.returnKeyType = isConfirm ? UIReturnKeyDone : UIReturnKeyNext;
    field.enabled = !_busy;
    field.delegate = self;
    [field removeTarget:self action:NULL
       forControlEvents:UIControlEventEditingChanged];
    [field addTarget:self action:@selector(fieldChanged:)
        forControlEvents:UIControlEventEditingChanged];
    field.accessibilityLabel = field.placeholder;
    return cell;
}

- (void)fieldChanged:(UITextField *)field {
    NSString *text = field.text ?: @"";
    if ([field.accessibilityIdentifier isEqualToString:@"syncpwcurrent"]) {
        _current = text;
    } else if ([field.accessibilityIdentifier
                   isEqualToString:@"syncpwconfirm"]) {
        _confirm = text;
    } else {
        _password = text;
    }
    [_strengthView updateWithPassword:_password confirm:_confirm];
    [self refreshActionCell];
}

- (void)actionButtonTapped:(UIButton *)button {
    [self submit];
}

/// Title/state for the action pill, shared by cell creation
/// and live refresh while typing. Busy keeps the blue fill
/// with a spinner; invalid is gray and disabled.
- (void)configureActionButton:(UIButton *)button {
    BOOL valid = [self formValid];
    NSString *title = _busy
        ? LCLocalized(@"Working…")
        : (_mode == LCSyncPasswordModeChange
               ? LCLocalized(@"Change Password")
               : (_mode == LCSyncPasswordModeReset
                      ? LCLocalized(@"Reset Password")
                      : LCLocalized(@"Enable Cloud Sync")));
    LCSyncConfigureActionButton(button, title, valid || _busy,
                                _busy, valid && !_busy);
}

- (void)refreshActionCell {
    UITableViewCell *cell = _actionCell;
    if (!cell) {
        return;
    }
    UIButton *button = (UIButton *)
        [cell.contentView viewWithTag:kLCSyncActionButtonTag];
    if (button) {
        [self configureActionButton:button];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)field {
    if ([field.accessibilityIdentifier
            isEqualToString:@"syncpwconfirm"] ||
        _mode == LCSyncPasswordModeReenter) {
        if ([self formValid]) {
            [self submit];
        } else {
            [field resignFirstResponder];
        }
        return NO;
    }
    // Advance to the next field in the form section.
    NSInteger formSection =
        _mode == LCSyncPasswordModeReenter ? 0 : 1;
    NSInteger fieldCount = [self fieldCount];
    for (NSInteger row = 0; row < fieldCount; row++) {
        UITableViewCell *cell = [self.tableView
            cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row
                                                     inSection:formSection]];
        UITextField *candidate =
            (UITextField *)[cell.contentView viewWithTag:kLCSyncFieldTag];
        if (candidate == field && row + 1 < fieldCount) {
            UITableViewCell *next = [self.tableView
                cellForRowAtIndexPath:
                    [NSIndexPath indexPathForRow:row + 1
                                       inSection:formSection]];
            UITextField *nextField = (UITextField *)
                [next.contentView viewWithTag:kLCSyncFieldTag];
            [nextField becomeFirstResponder];
            return NO;
        }
    }
    [field resignFirstResponder];
    return NO;
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSInteger actionSection =
        (_mode == LCSyncPasswordModeReenter ? 0 : 1) + 1;
    if (indexPath.section == actionSection && [self formValid]) {
        [self submit];
    }
}

- (void)submit {
    if (_busy || ![self formValid]) {
        return;
    }
    [self.view endEditing:YES];
    _busy = YES;
    // Lock back navigation while the engine runs: popping
    // mid-submit left the completion to pop whatever page
    // replaced the form. Restored in finish below (and in
    // viewWillDisappear if the page leaves some other way).
    self.navigationItem.hidesBackButton = YES;
    self.navigationController.interactivePopGestureRecognizer
        .enabled = NO;
    [self.tableView reloadData];
    NSString *current = _current;
    NSString *password = _password;
    void (^capturedOnFinished)(BOOL, BOOL, NSDictionary *,
                               NSString *) = _onFinished;
    __weak typeof(self) weakSelf = self;
    __block BOOL finishDelivered = NO;
    void (^finish)(BOOL, BOOL, NSDictionary *, NSString *) =
        ^(BOOL success, BOOL needsConfirmation, NSDictionary *counts,
          NSString *messageKey) {
        dispatch_async(dispatch_get_main_queue(), ^{
            // A double completion must not pop the parent
            // page or deliver the result twice.
            if (finishDelivered) { return; }
            finishDelivered = YES;
            LCUpdaterSyncPasswordViewController *controller = weakSelf;
            if (!controller) {
                // Form popped while busy: the result (merge
                // confirmation / reset outcome) must still
                // reach the parent, not vanish with the form.
                if (capturedOnFinished) {
                    capturedOnFinished(success,
                                       needsConfirmation,
                                       counts, messageKey);
                }
                return;
            }
            controller->_busy = NO;
            controller.navigationItem.hidesBackButton = NO;
            controller.navigationController
                .interactivePopGestureRecognizer.enabled = YES;
            if (success || needsConfirmation) {
                controller->_current = @"";
                controller->_password = @"";
                controller->_confirm = @"";
                void (^onFinished)(BOOL, BOOL, NSDictionary *,
                                   NSString *) =
                    controller->_onFinished;
                controller->_onFinished = nil;
                // Only pop when the form is still the top
                // page: an unconditional pop removed
                // whatever page had been pushed over it.
                // When covered, remove the form from the
                // stack instead: leaving it buried meant
                // backing into a dead form (passwords
                // cleared, onFinished consumed) that could
                // be resubmitted with its result dropped.
                UINavigationController *navigation =
                    controller.navigationController;
                if (navigation.topViewController == controller) {
                    [navigation popViewControllerAnimated:YES];
                } else if (navigation &&
                           [navigation.viewControllers
                               containsObject:controller]) {
                    NSMutableArray<UIViewController *> *stack =
                        [navigation.viewControllers mutableCopy];
                    [stack removeObject:controller];
                    [navigation setViewControllers:stack
                                          animated:NO];
                }
                if (onFinished) {
                    onFinished(success, needsConfirmation, counts,
                               messageKey);
                }
                return;
            }
            [controller.tableView reloadData];
            LCUpdaterNotifyHaptic(NO);
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Cloud Sync")
                                 message:LCSyncMessageText(
                    messageKey,
                    @"Cloud Sync failed. Please try again.")
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                          style:UIAlertActionStyleDefault
                        handler:nil]];
            LCUpdaterPresentFromHost(controller, alert);
        });
    };
    if (_mode == LCSyncPasswordModeChange) {
        [[LCUpdaterGistSync sharedSync]
            changePassword:current
               newPassword:password
                completion:^(BOOL success, NSString *messageKey) {
                    finish(success, NO, nil, messageKey);
                }];
    } else if (_mode == LCSyncPasswordModeReset) {
        [[LCUpdaterGistSync sharedSync]
            resetWithNewPassword:password
                      completion:^(BOOL success, NSString *messageKey) {
                          finish(success, NO, nil, messageKey);
                      }];
    } else {
        [[LCUpdaterGistSync sharedSync]
            enableWithPassword:password
                    completion:^(BOOL success, BOOL needsConfirmation,
                                 NSDictionary *counts,
                                 NSString *messageKey) {
                        finish(success, needsConfirmation, counts,
                               messageKey);
                    }];
    }
}

@end

#pragma mark - Cloud Sync page

static NSNumber *LCSyncCount(NSDictionary *counts,
                             NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        id value = counts[key];
        if ([value isKindOfClass:[NSNumber class]]) {
            return value;
        }
    }
    return nil;
}

@implementation LCUpdaterSyncViewController {
    NSString *_password;
    NSString *_confirm;
    BOOL _busy;
    __weak LCSyncStrengthView *_strengthView;
    __weak UITableViewCell *_enableCell;
    // Include-layer switches, created once and reconfigured
    // per render (dequeueCell nils accessoryView, so the
    // cell cannot carry them across reuse).
    UISwitch *_includeTranslationSwitch;
    UISwitch *_includeUIPrefsSwitch;
    // Last rendered status signature (enabled / last sync /
    // last error / token presence) for the visible-page
    // refresh below; nil until first appear.
    NSString *_statusSignature;
    BOOL _statusRefreshScheduled;
}

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _password = @"";
        _confirm = @"";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Cloud Sync");
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    // Warning / strength / action-pill rows run well past
    // 44; a 44 estimate made the scroll position jump as
    // real heights landed.
    self.tableView.estimatedRowHeight = 56;
    self.tableView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 2;
    }
    LCApplyCardSectionInset(self.tableView);
}

- (NSString *)statusSignature {
    LCUpdaterGistSync *sync = [LCUpdaterGistSync sharedSync];
    return [NSString stringWithFormat:@"%d|%f|%@|%d",
        sync.enabled,
        sync.lastSyncDate.timeIntervalSince1970,
        sync.lastErrorText ?: @"", LCSyncHasToken()];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Token / sync state may have changed on another page.
    _statusSignature = [self statusSignature];
    [self.tableView reloadData];
    // A background sync (foreground pull, defaults-change
    // debounce) writes last-sync / last-error to defaults
    // while this page is up; without an observer the status
    // section stayed stale until the next visit. Observed
    // only while visible, signature-gated so the apply's
    // many defaults writes reload at most the status
    // section, never the password fields being typed in.
    [[NSNotificationCenter defaultCenter] removeObserver:self
        name:NSUserDefaultsDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
        selector:@selector(syncDefaultsDidChange)
            name:NSUserDefaultsDidChangeNotification
          object:nil];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [[NSNotificationCenter defaultCenter] removeObserver:self
        name:NSUserDefaultsDidChangeNotification object:nil];
}

- (void)syncDefaultsDidChange {
    // Defaults writes can land off the main queue (sync
    // apply); hop to main first, then coalesce the burst
    // into one check a runloop later (the flag is only
    // ever touched on the main queue).
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LCUpdaterSyncViewController *controller = weakSelf;
        if (!controller ||
            controller->_statusRefreshScheduled) {
            return;
        }
        controller->_statusRefreshScheduled = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            [controller refreshStatusIfChanged];
        });
    });
}

- (void)refreshStatusIfChanged {
    _statusRefreshScheduled = NO;
    if (!self.isViewLoaded || !self.view.window || _busy) {
        // Busy: the operation's own completion reloads.
        // Off-window: viewWillAppear reloads on return.
        // Either way drop the signature so the next visible
        // check compares against fresh state.
        _statusSignature = nil;
        return;
    }
    NSString *signature = [self statusSignature];
    if ([signature isEqualToString:_statusSignature]) {
        return;
    }
    // No baseline (busy/off-window gap): the enabled state
    // may have flipped unseen, so reload fully.
    BOOL enabledChanged = !_statusSignature ||
        ![signature hasPrefix:
            [_statusSignature substringToIndex:1]];
    _statusSignature = signature;
    if (enabledChanged ||
        [self.tableView numberOfSections] == 0) {
        [self.tableView reloadData];
    } else {
        // Status/token rows only (section 0 in both
        // states); password fields keep first responder.
        [self.tableView
            reloadSections:[NSIndexSet indexSetWithIndex:0]
          withRowAnimation:UITableViewRowAnimationNone];
    }
}

- (BOOL)syncEnabled {
    return [LCUpdaterGistSync sharedSync].enabled;
}

- (BOOL)enableValid {
    // Confirm is required and must match, even when joining an
    // existing copy: the form cannot know whether a cloud copy
    // exists before enabling, and creating one under a mistyped
    // password would lock every other device out. Strength is
    // still enforced by the engine only when creating, so a
    // weak-but-correct existing password is never locked out by
    // rules it predates.
    return !_busy && LCSyncHasToken() &&
           LCUpdaterSyncEnableConfirmMatches(_password, _confirm);
}

#pragma mark Table structure

// Off: 0 warning (+ token row), 1 include switches (reachable
//      before first enable, so translation can be excluded up
//      front), 2 password form, 3 enable, 4 forgot password.
// On:  0 status, 1 sync now, 2 include switches,
//      3 password actions, 4 disable.
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

// Untitled sections: no default insetGrouped header
// padding (Settings gap mechanism, Hui 2026-12-26).
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (UIView *)tableView:(UITableView *)tableView
    viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 8;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    if (![self syncEnabled]) {
        switch (section) {
            case 0: return LCSyncHasToken() ? 1 : 2;
            case 1: return 2;
            case 2: return 3;
            default: return 1;
        }
    }
    switch (section) {
        case 0: {
            NSInteger rows = 2;
            if ([LCUpdaterGistSync sharedSync].lastErrorText.length) {
                rows += 1;
            }
            if (!LCSyncHasToken()) {
                rows += 1;
            }
            return rows;
        }
        case 2: return 2;
        case 3: return 3;
        default: return 1;
    }
}

- (UITableViewCell *)dequeueCell:(NSString *)identifier
                           style:(UITableViewCellStyle)style {
    UITableViewCell *cell =
        [self.tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:style
                                      reuseIdentifier:identifier];
    }
    LCSyncStyleCell(cell);
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    return [self syncEnabled]
        ? [self onCellForRowAtIndexPath:indexPath]
        : [self offCellForRowAtIndexPath:indexPath];
}

#pragma mark Off state

- (UITableViewCell *)offCellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        if (!LCSyncHasToken() && indexPath.row == 0) {
            UITableViewCell *cell = [self dequeueCell:@"synctoken"
                                                style:UITableViewCellStyleSubtitle];
            LCSyncSetIcon(cell, @"key.fill", [UIColor systemOrangeColor]);
            cell.textLabel.text = LCLocalized(@"GitHub Token");
            cell.detailTextLabel.text = LCSyncTokenMessage();
            cell.detailTextLabel.numberOfLines = 0;
            cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        UITableViewCell *cell = [self dequeueCell:@"syncwarning"
                                            style:UITableViewCellStyleDefault];
        LCSyncConfigureWarningCell(cell, LCLocalized(
            @"Sources, tweak links, ignored and followed apps sync "
             @"through an encrypted private Gist. Source URLs may "
             @"contain credentials. Translation settings, including "
             @"the API key, are included by default and protected "
             @"only by this sync password. If you forget the "
             @"password, the cloud copy cannot be recovered."));
        return cell;
    }
    if (indexPath.section == 1) {
        return [self layerCellForRow:indexPath.row];
    }
    if (indexPath.section == 4) {
        UITableViewCell *cell = [self dequeueCell:@"syncforgot"
                                            style:UITableViewCellStyleDefault];
        LCSyncSetIcon(cell, @"questionmark.circle",
                      [UIColor systemBlueColor]);
        cell.textLabel.text = LCLocalized(@"Forgot Password");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = _busy
            ? UITableViewCellSelectionStyleNone
            : UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if (indexPath.section == 3) {
        // Same primary pill as the password form, not a
        // full-width centered text row.
        UITableViewCell *cell = [self dequeueCell:@"syncenable"
                                            style:UITableViewCellStyleDefault];
        UIButton *button = LCSyncActionButtonInCell(cell);
        [button removeTarget:self action:NULL
            forControlEvents:UIControlEventTouchUpInside];
        [button addTarget:self action:@selector(enableButtonTapped:)
            forControlEvents:UIControlEventTouchUpInside];
        [self configureEnableButton:button];
        _enableCell = cell;
        return cell;
    }
    if (indexPath.row == 2) {
        UITableViewCell *cell = [self dequeueCell:@"syncstrength"
                                            style:UITableViewCellStyleDefault];
        _strengthView = LCSyncStrengthInCell(cell);
        [_strengthView updateWithPassword:_password confirm:_confirm];
        return cell;
    }
    BOOL isConfirm = indexPath.row == 1;
    UITableViewCell *cell =
        [self dequeueCell:isConfirm ? @"syncconfirm" : @"syncpassword"
                    style:UITableViewCellStyleDefault];
    UITextField *field = LCSyncFieldInCell(cell);
    field.placeholder = isConfirm
        ? LCLocalized(@"Confirm Password")
        : LCLocalized(@"Sync Password");
    field.accessibilityIdentifier = isConfirm ? @"syncconfirm"
                                              : @"syncpassword";
    field.text = isConfirm ? _confirm : _password;
    field.textContentType = UITextContentTypeNewPassword;
    field.returnKeyType = isConfirm ? UIReturnKeyDone : UIReturnKeyNext;
    field.enabled = !_busy;
    field.delegate = self;
    [field removeTarget:self action:NULL
       forControlEvents:UIControlEventEditingChanged];
    [field addTarget:self action:@selector(fieldChanged:)
        forControlEvents:UIControlEventEditingChanged];
    field.accessibilityLabel = field.placeholder;
    return cell;
}

- (void)fieldChanged:(UITextField *)field {
    if ([field.accessibilityIdentifier isEqualToString:@"syncconfirm"]) {
        _confirm = field.text ?: @"";
    } else {
        _password = field.text ?: @"";
    }
    [_strengthView updateWithPassword:_password confirm:_confirm];
    UIButton *button = (UIButton *)
        [_enableCell.contentView viewWithTag:kLCSyncActionButtonTag];
    if (button) {
        [self configureEnableButton:button];
    }
}

- (void)enableButtonTapped:(UIButton *)button {
    // enableTapped re-checks validity and explains a missing
    // token, which is why the gray pill stays enabled then.
    [self enableTapped];
}

/// Enable pill state, shared by cell creation and live
/// refresh while typing. Busy keeps the blue fill with a
/// spinner; invalid is gray, and disabled unless the token
/// is missing (tap explains what to configure first).
- (void)configureEnableButton:(UIButton *)button {
    BOOL valid = [self enableValid];
    // Weak password: gray (not ready-to-create) but still
    // tappable via enableValid below — joining an existing
    // cloud copy created under a weak password must not be
    // locked out; the engine rejects weak only on create.
    BOOL strongEnough =
        LCUpdaterSyncAssessPassword(_password).acceptable;
    NSString *title = _busy ? LCLocalized(@"Enabling…")
                            : LCLocalized(@"Enable Cloud Sync");
    LCSyncConfigureActionButton(
        button, title, (valid && strongEnough) || _busy, _busy,
        valid || (!LCSyncHasToken() && !_busy));
}

- (BOOL)textFieldShouldReturn:(UITextField *)field {
    if ([field.accessibilityIdentifier isEqualToString:@"syncconfirm"]) {
        if ([self enableValid]) {
            [self enableTapped];
        } else {
            [field resignFirstResponder];
        }
        return NO;
    }
    UITableViewCell *next = [self.tableView
        cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1
                                                 inSection:2]];
    UITextField *nextField =
        (UITextField *)[next.contentView viewWithTag:kLCSyncFieldTag];
    [nextField becomeFirstResponder];
    return NO;
}

/// Include-layer switch row, shared by off and on states so the
/// layers can be chosen before the first enable.
- (UITableViewCell *)layerCellForRow:(NSInteger)row {
    LCUpdaterGistSync *sync = [LCUpdaterGistSync sharedSync];
    BOOL isTranslation = row == 0;
    UITableViewCell *cell =
        [self dequeueCell:isTranslation ? @"syncinctr" : @"syncincui"
                    style:UITableViewCellStyleSubtitle];
    LCSyncSetIcon(cell,
                  isTranslation ? @"character.bubble"
                                : @"slider.horizontal.3",
                  [UIColor systemBlueColor]);
    cell.textLabel.text = isTranslation
        ? LCLocalized(@"Include Translation Settings")
        : LCLocalized(@"Include UI Preferences");
    UISwitch *toggle = isTranslation
        ? (_includeTranslationSwitch
               ?: (_includeTranslationSwitch =
                       [[UISwitch alloc] init]))
        : (_includeUIPrefsSwitch
               ?: (_includeUIPrefsSwitch =
                       [[UISwitch alloc] init]));
    toggle.on = isTranslation ? sync.includeTranslation
                              : sync.includeUIPrefs;
    toggle.enabled = !_busy;
    toggle.accessibilityLabel = cell.textLabel.text;
    [toggle removeTarget:nil action:NULL
        forControlEvents:UIControlEventValueChanged];
    [toggle addTarget:self
               action:isTranslation
                   ? @selector(includeTranslationToggled:)
                   : @selector(includeUIPrefsToggled:)
     forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

#pragma mark On state

- (UITableViewCell *)onCellForRowAtIndexPath:(NSIndexPath *)indexPath {
    LCUpdaterGistSync *sync = [LCUpdaterGistSync sharedSync];
    if (indexPath.section == 0) {
        BOOL hasError = sync.lastErrorText.length > 0;
        BOOL hasToken = LCSyncHasToken();
        if (indexPath.row == 0) {
            UITableViewCell *cell = [self dequeueCell:@"syncstatus"
                                                style:UITableViewCellStyleValue1];
            LCSyncSetIcon(cell, @"icloud.fill",
                          hasError ? [UIColor systemRedColor]
                                   : [UIColor systemBlueColor]);
            cell.textLabel.text = LCLocalized(@"Status");
            cell.detailTextLabel.text = hasError
                ? LCLocalized(@"Failed") : LCLocalized(@"On");
            // Explicit both ways: reused cell must not
            // keep the failure red after sync recovers.
            cell.detailTextLabel.textColor = hasError
                ? [UIColor systemRedColor]
                : [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [self dequeueCell:@"synclast"
                                                style:UITableViewCellStyleValue1];
            LCSyncSetIcon(cell, @"clock.arrow.2.circlepath",
                          [UIColor systemBlueColor]);
            cell.textLabel.text = LCLocalized(@"Last Sync");
            cell.detailTextLabel.text = sync.lastSyncDate
                ? [NSString stringWithFormat:@"%@ · %@",
                                             LCSyncShortDateTime(sync.lastSyncDate),
                                             LCSyncDeviceLabel()]
                : LCLocalized(@"Never");
            cell.detailTextLabel.numberOfLines = 1;
            cell.detailTextLabel.lineBreakMode =
                NSLineBreakByTruncatingTail;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (hasError && indexPath.row == 2) {
            UITableViewCell *cell = [self dequeueCell:@"syncerror"
                                                style:UITableViewCellStyleSubtitle];
            LCSyncSetIcon(cell, @"exclamationmark.triangle.fill",
                          [UIColor systemRedColor]);
            cell.textLabel.text = LCLocalized(@"Last Failure");
            cell.detailTextLabel.text =
                LCSyncMessageText(sync.lastErrorText, nil);
            cell.detailTextLabel.numberOfLines = 0;
            cell.detailTextLabel.textColor = [UIColor systemRedColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        NSInteger tokenRow = hasError ? 3 : 2;
        if (!hasToken && indexPath.row == tokenRow) {
            UITableViewCell *cell = [self dequeueCell:@"synctoken"
                                                style:UITableViewCellStyleSubtitle];
            LCSyncSetIcon(cell, @"key.fill", [UIColor systemOrangeColor]);
            cell.textLabel.text = LCLocalized(@"GitHub Token");
            cell.detailTextLabel.text = LCSyncTokenMessage();
            cell.detailTextLabel.numberOfLines = 0;
            cell.detailTextLabel.textColor = [UIColor systemOrangeColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        // Stale row: error/token state flipped between the
        // row-count query and this configure. Never fall
        // through to the Disable row in section 0; render a
        // neutral status row until the reload lands.
        UITableViewCell *cell = [self dequeueCell:@"syncstatus"
                                            style:UITableViewCellStyleValue1];
        LCSyncSetIcon(cell, @"icloud.fill", [UIColor systemBlueColor]);
        cell.textLabel.text = LCLocalized(@"Status");
        cell.detailTextLabel.text = LCLocalized(@"On");
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [self dequeueCell:@"syncnow"
                                            style:UITableViewCellStyleDefault];
        LCSyncSetIcon(cell, @"arrow.triangle.2.circlepath",
                      [UIColor systemBlueColor]);
        cell.textLabel.text = _busy ? LCLocalized(@"Syncing…")
                                    : LCLocalized(@"Sync Now");
        cell.textLabel.textColor = _busy
            ? [UIColor tertiaryLabelColor] : [UIColor systemBlueColor];
        cell.selectionStyle = _busy
            ? UITableViewCellSelectionStyleNone
            : UITableViewCellSelectionStyleDefault;
        if (_busy) {
            UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
                initWithActivityIndicatorStyle:
                    UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
        } else {
            // Reused cell: the busy spinner must not
            // outlive the sync (sibling of route-D m15).
            cell.accessoryView = nil;
        }
        return cell;
    }
    if (indexPath.section == 2) {
        return [self layerCellForRow:indexPath.row];
    }
    if (indexPath.section == 3) {
        NSArray<NSString *> *identifiers =
            @[ @"syncchange", @"syncreenter", @"syncforgot" ];
        NSArray<NSString *> *symbols = @[
            @"lock.rotation", @"key.fill", @"questionmark.circle",
        ];
        NSArray<NSString *> *titles = @[
            LCLocalized(@"Change Password"),
            LCLocalized(@"Re-enter Password"),
            LCLocalized(@"Forgot Password"),
        ];
        UITableViewCell *cell =
            [self dequeueCell:identifiers[indexPath.row]
                        style:UITableViewCellStyleDefault];
        LCSyncSetIcon(cell, symbols[indexPath.row],
                      [UIColor systemBlueColor]);
        cell.textLabel.text = titles[indexPath.row];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.selectionStyle = _busy
            ? UITableViewCellSelectionStyleNone
            : UITableViewCellSelectionStyleDefault;
        return cell;
    }
    UITableViewCell *cell = [self dequeueCell:@"syncdisable"
                                        style:UITableViewCellStyleDefault];
    LCSyncSetIcon(cell, @"icloud.slash", [UIColor systemRedColor]);
    cell.textLabel.text = LCLocalized(@"Disable Cloud Sync");
    cell.textLabel.textColor = _busy ? [UIColor tertiaryLabelColor]
                                     : [UIColor systemRedColor];
    cell.selectionStyle = _busy ? UITableViewCellSelectionStyleNone
                                : UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)includeTranslationToggled:(UISwitch *)toggle {
    if (!toggle.on) {
        // Turning the layer off pushes a tombstone that
        // removes translation settings (incl. API keys)
        // from the cloud copy (Hui 2026-12-26).
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(
                                         @"Turn Off Translation Sync?")
                             message:LCLocalized(
                @"Translation settings, including API keys, "
                 @"will be removed from the cloud copy on the "
                 @"next sync. This device keeps its local "
                 @"settings. A device that still includes "
                 @"translation sync will upload the keys "
                 @"again, so turn it off there too.")
                      preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Cancel")
                      style:UIAlertActionStyleCancel
                    handler:^(__unused UIAlertAction *action) {
                        [weakSelf.tableView reloadData];
                    }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Turn Off")
                      style:UIAlertActionStyleDestructive
                    handler:^(__unused UIAlertAction *action) {
                        [LCUpdaterGistSync sharedSync]
                            .includeTranslation = NO;
                        LCUpdaterLightHaptic();
                        [weakSelf.tableView reloadData];
                    }]];
        // Switch already flipped visually; if the confirm
        // never lands (presenter busy / host gone), reload
        // so it rolls back to the stored value.
        LCUpdaterPresentFromHostWithResolution(self, alert,
            ^(BOOL presented) {
            if (!presented) {
                [weakSelf.tableView reloadData];
            }
        });
        return;
    }
    // Turning translation sync (back) on puts API keys into the
    // encrypted cloud copy; warn every time, not just at enable.
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Include Translation Settings?")
                         message:LCLocalized(
            @"Translation settings, including per-provider API "
             @"keys, will be included in the encrypted cloud copy "
             @"and protected only by the sync password.")
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:^(__unused UIAlertAction *action) {
                    [weakSelf.tableView reloadData];
                }]];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Include")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
                    [LCUpdaterGistSync sharedSync].includeTranslation = YES;
                    LCUpdaterLightHaptic();
                    [weakSelf.tableView reloadData];
                }]];
    LCUpdaterPresentFromHostWithResolution(self, alert,
        ^(BOOL presented) {
        if (!presented) {
            [weakSelf.tableView reloadData];
        }
    });
}

- (void)includeUIPrefsToggled:(UISwitch *)toggle {
    [LCUpdaterGistSync sharedSync].includeUIPrefs = toggle.on;
    LCUpdaterLightHaptic();
    LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                   LCUpdaterToastStyleSuccess);
}

#pragma mark Selection

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_busy) {
        return;
    }
    if (![self syncEnabled]) {
        if (indexPath.section == 3) {
            if (!LCSyncHasToken()) {
                [self showMessage:LCSyncTokenMessage()];
            } else if ([self enableValid]) {
                [self enableTapped];
            }
        } else if (indexPath.section == 4) {
            [self openPasswordForm:LCSyncPasswordModeReset];
        }
        return;
    }
    if (indexPath.section == 1) {
        [self syncNowTapped];
    } else if (indexPath.section == 3) {
        [self openPasswordForm:indexPath.row == 0
             ? LCSyncPasswordModeChange
             : (indexPath.row == 1 ? LCSyncPasswordModeReenter
                                   : LCSyncPasswordModeReset)];
    } else if (indexPath.section == 4) {
        [self disableTapped];
    }
}

#pragma mark Actions

- (void)showMessage:(NSString *)message {
    [self showMessage:message success:NO];
}
- (void)showMessage:(NSString *)message success:(BOOL)success {
    // Sync on/off/complete/password results are pure
    // notifications; the status section keeps lastError.
    LCUpdaterShowToastOnController(self, message,
        success ? LCUpdaterToastStyleSuccess
                : LCUpdaterToastStyleWarning);
}

- (void)setBusy:(BOOL)busy {
    _busy = busy;
    [self.tableView reloadData];
}

- (void)enableTapped {
    if (![self enableValid]) {
        if (!LCSyncHasToken()) {
            [self showMessage:LCSyncTokenMessage()];
        }
        return;
    }
    [self.view endEditing:YES];
    [self setBusy:YES];
    NSString *password = _password;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterGistSync sharedSync]
        enableWithPassword:password
                completion:^(BOOL success, BOOL needsConfirmation,
                             NSDictionary *counts, NSString *messageKey) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterSyncViewController *controller = weakSelf;
            if (!controller) {
                if (needsConfirmation) {
                    // Nobody left to confirm: drop the
                    // pending enable instead of hanging it.
                    [[LCUpdaterGistSync sharedSync]
                        cancelPendingEnable];
                }
                return;
            }
            if (needsConfirmation) {
                [controller confirmMergeWithCounts:counts
                                        messageKey:messageKey];
                return;
            }
            [controller setBusy:NO];
            if (success) {
                controller->_password = @"";
                controller->_confirm = @"";
                [controller.tableView reloadData];
                LCUpdaterNotifyHaptic(YES);
                [controller showMessage:LCSyncMessageText(
                    messageKey, @"Cloud Sync is on.") success:YES];
            } else {
                LCUpdaterNotifyHaptic(NO);
                [controller showMessage:LCSyncMessageText(
                    messageKey,
                    @"Cloud Sync failed. Please try again.")];
            }
        });
    }];
}


- (void)confirmMergeWithCounts:(NSDictionary *)counts
                    messageKey:(NSString *)messageKey {
    NSNumber *local = LCSyncCount(counts,
        @[@"local", @"localCount", @"device", @"thisDevice"]);
    NSNumber *remote = LCSyncCount(counts,
        @[@"remote", @"remoteCount", @"cloud"]);
    NSNumber *merged = LCSyncCount(counts,
        @[@"merged", @"mergedCount", @"total"]);
    NSString *message = nil;
    if (local && remote && merged) {
        message = LCLocalizedFormat(
            @"This device: %lu items\nCloud: %lu items\n"
             @"After merging: %lu items",
            (unsigned long)local.unsignedLongValue,
            (unsigned long)remote.unsignedLongValue,
            (unsigned long)merged.unsignedLongValue);
    } else if (messageKey.length) {
        message = LCLocalized(messageKey);
    } else {
        message = LCLocalized(
            @"Cloud data was found. Merge it with this device's data?");
    }
    NSMutableString *fullMessage = [message mutableCopy];
    if ([counts[@"createNew"] boolValue]) {
        [fullMessage appendFormat:@"\n\n%@", LCLocalized(
            @"No cloud copy was found in this GitHub account, "
             @"although this device synced before. The token may "
             @"belong to a different account. Creating a new copy "
             @"here will not delete the old account's copy.")];
    } else if ([counts[@"accountChanged"] boolValue]) {
        [fullMessage appendFormat:@"\n\n%@", LCLocalized(
            @"This cloud copy is in a different Gist than the one "
             @"this device used before. The GitHub account may "
             @"have changed.")];
    }
    if ([counts[@"duplicateGists"] boolValue]) {
        [fullMessage appendFormat:@"\n\n%@", LCLocalized(
            @"Multiple cloud sync copies were found. The most "
             @"recently updated private copy is used.")];
    }
    message = fullMessage;
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Merge Cloud Data?")
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:^(__unused UIAlertAction *action) {
        // Cancel discards the pending merge and its retained
        // key; the password fields keep their text so Enable
        // can be retried from scratch.
        [[LCUpdaterGistSync sharedSync] cancelPendingEnable];
        [weakSelf setBusy:NO];
    }]];
    UIAlertAction *merge = [UIAlertAction
        actionWithTitle:LCLocalized(@"Merge")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        LCUpdaterSyncViewController *controller = weakSelf;
        if (!controller) {
            [[LCUpdaterGistSync sharedSync] cancelPendingEnable];
            return;
        }
        // Still busy from enableTapped; confirm runs under it.
        [[LCUpdaterGistSync sharedSync]
            confirmPendingEnableWithCompletion:
                ^(BOOL success, NSString *confirmMessageKey) {
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterSyncViewController *inner = weakSelf;
                if (!inner) {
                    return;
                }
                [inner setBusy:NO];
                if (success) {
                    inner->_password = @"";
                    inner->_confirm = @"";
                    [inner.tableView reloadData];
                    LCUpdaterNotifyHaptic(YES);
                    [inner showMessage:LCSyncMessageText(
                        confirmMessageKey, @"Cloud Sync is on.") success:YES];
                } else {
                    LCUpdaterNotifyHaptic(NO);
                    [inner showMessage:LCSyncMessageText(
                        confirmMessageKey,
                        @"Cloud Sync failed. Please try again.")];
                }
            });
        }];
    }];
    [alert addAction:merge];
    alert.preferredAction = merge;
    // PresentResultIfVisibleTop, not PresentFromHost: the
    // latter drops silently after its retry budget (busy
    // presenter, page covered/gone), which left _busy set
    // forever and the pending merge (with its retained
    // key) hanging. The visible-top variant reports the
    // drop, so the pending enable is cancelled and the
    // page unlocks; the user can enable again.
    LCUpdaterPresentResultIfVisibleTop(self, alert, ^{
        [[LCUpdaterGistSync sharedSync] cancelPendingEnable];
        [weakSelf setBusy:NO];
    });
}

- (void)syncNowTapped {
    if (_busy) {
        return;
    }
    if (!LCSyncHasToken()) {
        [self showMessage:LCSyncTokenMessage()];
        return;
    }
    [self setBusy:YES];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterGistSync sharedSync]
        syncNowWithCompletion:^(BOOL success, NSString *messageKey) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterSyncViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            [controller setBusy:NO];
            LCUpdaterNotifyHaptic(success);
            [controller showMessage:LCSyncMessageText(
                messageKey,
                success ? @"Sync complete."
                        : @"Cloud Sync failed. Please try again.") success:success];
        });
    }];
}

- (void)openPasswordForm:(LCSyncPasswordMode)mode {
    if (!LCSyncHasToken()) {
        [self showMessage:LCSyncTokenMessage()];
        return;
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterSyncPasswordViewController *form =
        [[LCUpdaterSyncPasswordViewController alloc]
            initWithMode:mode
              onFinished:^(BOOL success, BOOL needsConfirmation,
                           NSDictionary *counts, NSString *messageKey) {
        LCUpdaterSyncViewController *controller = weakSelf;
        if (!controller) {
            if (needsConfirmation) {
                [[LCUpdaterGistSync sharedSync]
                    cancelPendingEnable];
            }
            return;
        }
        if (success && !needsConfirmation) {
            // The form's password is now the sync password;
            // leaving it in the main page fields (typed there
            // before, or the same string reset to) made
            // disable + re-enable a one-tap path back into the
            // cloud copy without re-entering anything. Enable
            // and merge success already clear these.
            controller->_password = @"";
            controller->_confirm = @"";
        }
        [controller.tableView reloadData];
        if (needsConfirmation) {
            [controller setBusy:YES];
            // Let the pop finish before presenting the card.
            dispatch_async(dispatch_get_main_queue(), ^{
                [controller confirmMergeWithCounts:counts
                                        messageKey:messageKey];
            });
            return;
        }
        LCUpdaterNotifyHaptic(success);
        // Let the pop finish before presenting the result card.
        dispatch_async(dispatch_get_main_queue(), ^{
            [controller showMessage:LCSyncMessageText(
                messageKey,
                !success
                    ? @"Cloud Sync failed. Please try again."
                    : (mode == LCSyncPasswordModeChange
                           ? @"Password changed."
                           : (mode == LCSyncPasswordModeReset
                                  ? @"Password reset."
                                  : @"Cloud Sync is on.")))
                            success:success];
        });
    }];
    [self.navigationController pushViewController:form animated:YES];
}

- (void)disableTapped {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Disable Cloud Sync?")
                         message:LCLocalized(
            @"Cloud Sync will stop on this device. You can keep "
             @"the encrypted cloud copy for later, or delete it "
             @"from your private Gist.")
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:nil]];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Keep Cloud Copy")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
        [weakSelf disableDeletingRemote:NO];
    }]];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Delete Cloud Copy")
                  style:UIAlertActionStyleDestructive
                handler:^(__unused UIAlertAction *action) {
        [weakSelf disableDeletingRemote:YES];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}

- (void)disableDeletingRemote:(BOOL)deletingRemote {
    if (_busy) {
        return;
    }
    [self setBusy:YES];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterGistSync sharedSync]
        disableDeletingRemote:deletingRemote
                   completion:^(BOOL success, NSString *messageKey) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterSyncViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            [controller setBusy:NO];
            if (success) {
                // Re-enabling must require typing the password
                // again, not reuse fields left over from
                // before the disable.
                controller->_password = @"";
                controller->_confirm = @"";
                [controller.tableView reloadData];
            }
            LCUpdaterNotifyHaptic(success);
            [controller showMessage:LCSyncMessageText(
                messageKey,
                success ? @"Cloud Sync is off."
                        : @"Cloud Sync failed. Please try again.") success:success];
        });
    }];
}

@end
