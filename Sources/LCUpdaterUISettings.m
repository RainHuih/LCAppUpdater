// LCAppUpdater — Settings / Choice / Translation settings UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - Settings

@interface LCUpdaterChoiceViewController : UITableViewController
/// Modal fallback (no navigation controller to pop): show a Cancel
/// button so the page is never a dead end.
@property (nonatomic) BOOL showsCancelButton;
/// Push-style choice: tapping the already-checked row still
/// fires onSelect (which pops/dismisses) instead of doing
/// nothing. Settings-style pages leave this off.
@property (nonatomic) BOOL allowsReselect;
/// Clears the selection (a cancelled pop must leave the page usable).
- (void)resetSelection;
- (instancetype)initWithTitle:(NSString *)title
                       footer:(nullable NSString *)footer
                      options:(NSArray<NSString *> *)options
                selectedIndex:(NSInteger)selectedIndex
                     onSelect:(void (^)(NSInteger index))onSelect;
@end


/// Action-style choice list (link source / choose asset / restore):
/// pushes LCUpdaterChoiceViewController with nothing pre-selected,
/// pops it on selection, and only then runs the handler, so handlers
/// that present alerts or dismiss their own page act on the host page
/// again instead of underneath the choice list. Falls back to a
/// modal presentation when the host has no navigation controller.
static void LCUpdaterPushChoiceAttempt(UIViewController *host, NSString *title,
                                       NSArray<NSString *> *options,
                                       NSInteger selectedIndex,
                                       void (^onSelect)(NSInteger index),
                                       NSUInteger attempt,
                                       NSUInteger maxAttempts) {
    if (!host || options.count == 0 || !onSelect) {
        return;
    }
    // Double-tap / covered-host guard: a choice page is already on
    // top, a modal covers the host (pushing would land underneath
    // it, and the handler would act on a covered page), or the host
    // is not its navigation stack's top page (the choice would pop
    // back to a different page than the one that asked).
    UIViewController *visible = LCUpdaterPresentableHost(host);
    // PresentableHost deliberately returns the overlay
    // container ancestor (sheet-background context), not the leaf
    // page, so visible != host is the normal in-container state —
    // not a covered host. Covered means: the host is not its
    // navigation stack's top page, or visible is neither the host
    // nor one of its ancestors (a modal/other page took over).
    BOOL visibleIsHostOrAncestor = NO;
    for (UIViewController *ancestor = host; ancestor;
         ancestor = ancestor.parentViewController) {
        if (ancestor == visible) {
            visibleIsHostOrAncestor = YES;
            break;
        }
    }
    BOOL hostIsContainer =
        [host isKindOfClass:[UINavigationController class]] ||
        [host isKindOfClass:[UITabBarController class]];
    BOOL hostIsStackTop = hostIsContainer ||
        !host.navigationController ||
        host.navigationController.topViewController == host;
    // A leaf page hidden by a segment switch keeps its own nav
    // stack top but leaves the window; an async completion must
    // not push onto that hidden stack.
    BOOL hostInWindow = host.isViewLoaded && host.view.window != nil;
    if (!visible ||
        [visible isKindOfClass:[LCUpdaterChoiceViewController class]] ||
        [visible isKindOfClass:[UIAlertController class]] ||
        visible.presentedViewController ||
        (!visibleIsHostOrAncestor && !hostIsContainer) ||
        !hostIsStackTop ||
        !hostInWindow) {
        // A choice page already up is a double-tap: never queue a
        // second one. Other busy states (alert/modal up after the
        // user cancelled a waiting card) retry briefly; the
        // WhenFree variant waits ~30s for waiting-card completions
        // whose next step is this choice.
        if (![visible isKindOfClass:[LCUpdaterChoiceViewController class]] &&
            attempt < maxAttempts) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                LCUpdaterPushChoiceAttempt(host, title, options,
                                           selectedIndex, onSelect,
                                           attempt + 1, maxAttempts);
            });
        } else {
            LCUpdaterLog(@"Choice not presented (host busy): %@", title);
        }
        return;
    }
    __block BOOL handled = NO;
    __block __weak LCUpdaterChoiceViewController *weakChoice = nil;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:title
               footer:nil
              options:options
        selectedIndex:selectedIndex
             onSelect:^(NSInteger index) {
                 if (handled) {
                     return;
                 }
                 handled = YES;
                 LCUpdaterChoiceViewController *controller = weakChoice;
                 UINavigationController *navigation = controller.navigationController;
                 if (navigation && navigation.viewControllers.count > 1 &&
                     navigation.topViewController == controller) {
                     [navigation popViewControllerAnimated:YES];
                     id<UIViewControllerTransitionCoordinator> coordinator =
                         navigation.transitionCoordinator;
                     if (coordinator) {
                         [coordinator animateAlongsideTransition:nil
                                                      completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
                             if (context.isCancelled) {
                                 // Pop was cancelled: the choice page is
                                 // still up. Reset so the user can pick
                                 // again instead of a dead page whose
                                 // handled/selected state blocks every row.
                                 handled = NO;
                                 [controller resetSelection];
                                 return;
                             }
                             onSelect(index);
                         }];
                         return;
                     }
                 } else if (controller.presentingViewController) {
                     [controller dismissViewControllerAnimated:YES completion:^{
                         onSelect(index);
                     }];
                     return;
                 }
                 onSelect(index);
             }];
    choice.allowsReselect = YES;
    weakChoice = choice;
    if (host.navigationController) {
        [host.navigationController pushViewController:choice animated:YES];
    } else {
        choice.showsCancelButton = YES;
        UINavigationController *navigation =
            [[UINavigationController alloc] initWithRootViewController:choice];
        LCUpdaterPresentFromHost(visible, navigation);
    }
}
void LCUpdaterPushChoice(UIViewController *host, NSString *title,
                                NSArray<NSString *> *options,
                                void (^onSelect)(NSInteger index)) {
    LCUpdaterPushChoiceAttempt(host, title, options, -1, onSelect, 0, 3);
}
/// Choice page with a current value: checkmark on
/// `selectedIndex` (Language / Provider / Model / bound
/// source). Action-only choices keep the -1 variant.
void LCUpdaterPushChoiceSelected(UIViewController *host, NSString *title,
                                        NSArray<NSString *> *options,
                                        NSInteger selectedIndex,
                                        void (^onSelect)(NSInteger index)) {
    LCUpdaterPushChoiceAttempt(host, title, options, selectedIndex,
                               onSelect, 0, 3);
}
void LCUpdaterPushChoiceWhenFree(UIViewController *host,
                                        NSString *title,
                                        NSArray<NSString *> *options,
                                        void (^onSelect)(NSInteger index)) {
    LCUpdaterPushChoiceAttempt(host, title, options, -1, onSelect, 0, 100);
}


@implementation LCUpdaterChoiceViewController {
    NSString *_footer;
    NSArray<NSString *> *_options;
    NSInteger _selectedIndex;
    NSInteger _initialSelectedIndex;
    void (^_onSelect)(NSInteger index);
}

- (instancetype)initWithTitle:(NSString *)title
                       footer:(nullable NSString *)footer
                      options:(NSArray<NSString *> *)options
                selectedIndex:(NSInteger)selectedIndex
                     onSelect:(void (^)(NSInteger index))onSelect {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        self.title = title;
        _footer = [footer copy];
        _options = [options copy];
        _selectedIndex = selectedIndex;
        _initialSelectedIndex = selectedIndex;
        _onSelect = [onSelect copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Self-sizing rows: GitHub search candidates carry a second
    // score/reason line that a fixed 44pt row would clip.
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 44;
    [self applyCancelButton];
}
- (void)setShowsCancelButton:(BOOL)showsCancelButton {
    _showsCancelButton = showsCancelButton;
    if (self.isViewLoaded) {
        [self applyCancelButton];
    }
}
- (void)applyCancelButton {
    self.navigationItem.leftBarButtonItem = _showsCancelButton
        ? [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Cancel")
                                                        style:UIBarButtonItemStylePlain
                                                        target:self
                                                        action:@selector(cancelTapped)]
        : nil;
}
- (void)cancelTapped {
    [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)resetSelection {
    // Back to the current value's checkmark, not blank.
    _selectedIndex = _initialSelectedIndex;
    if (self.isViewLoaded) {
        [self.tableView reloadData];
    }
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_options.count;
}
// Automatic height, stated explicitly: with only the table-level
// rowHeight set, a reused default cell whose label gained a second
// line (GitHub candidate score line) kept its cached 44pt height
// and clipped. The delegate pair forces per-row self-sizing.
- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    return UITableViewAutomaticDimension;
}
- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    return 44;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return _footer;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuseID = @"LCUpdaterChoiceCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseID];
    }
    cell.textLabel.text = _options[(NSUInteger)indexPath.row];
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.lineBreakMode = NSLineBreakByWordWrapping;
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    [cell.textLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                    forAxis:UILayoutConstraintAxisVertical];
    BOOL selected = indexPath.row == _selectedIndex;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityTraits = selected
        ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
        : UIAccessibilityTraitButton;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == _selectedIndex) {
        if (_allowsReselect && _onSelect) {
            _onSelect(indexPath.row);
        }
        return;
    }
    NSInteger previousIndex = _selectedIndex;
    _selectedIndex = indexPath.row;
    LCUpdaterLightHaptic();
    // Reload only the two checkmark rows: a full reloadData
    // recalculates every automatic height and jumps the scroll
    // position on long choice lists.
    NSMutableArray<NSIndexPath *> *rows =
        [NSMutableArray arrayWithObject:indexPath];
    if (previousIndex >= 0 && previousIndex != indexPath.row &&
        previousIndex < (NSInteger)_options.count) {
        [rows addObject:[NSIndexPath indexPathForRow:previousIndex
                                           inSection:indexPath.section]];
    }
    [UIView performWithoutAnimation:^{
        [tableView reloadRowsAtIndexPaths:rows
                         withRowAnimation:UITableViewRowAnimationNone];
    }];
    if (_onSelect) {
        _onSelect(indexPath.row);
    }
}

@end

#pragma mark - Translation settings

@implementation LCUpdaterTranslationSettingsViewController {
    BOOL _fetchingModels;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Translation");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 5 : 1;
}

- (void)translationEnabledToggled:(UISwitch *)toggle {
    LCUpdaterSetTranslationEnabled(toggle.on);
    LCUpdaterLightHaptic();
    [self.tableView reloadData];
}

- (NSString *)providerDisplayName:(NSString *)provider {
    return LCLocalized(LCUpdaterTranslationProviderDisplayNameKey(provider));
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tr"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                      reuseIdentifier:@"tr"];
    }
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.accessoryView = nil;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (indexPath.section == 0 && indexPath.row == 0) {
        // Master switch, default off: while off there is no
        // auto-translation and no Translate entry anywhere;
        // provider/key/model below stay editable and retained.
        cell.textLabel.text = LCLocalized(@"Enable Translation");
        cell.detailTextLabel.text = nil;
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = LCUpdaterTranslationEnabled();
        toggle.accessibilityLabel = LCLocalized(@"Enable Translation");
        [toggle addTarget:self
                   action:@selector(translationEnabledToggled:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (indexPath.section == 1) {
        cell.textLabel.text = LCLocalized(@"Clear Translation Cache");
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.detailTextLabel.text = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else if (indexPath.row == 1) {
        cell.textLabel.text = LCLocalized(@"Provider");
        cell.detailTextLabel.text =
            [self providerDisplayName:LCUpdaterTranslationProvider()];
    } else if (indexPath.row == 2) {
        cell.textLabel.text = @"API Key";
        // A stored-but-unusable key (bound to another origin,
        // or plaintext) must be visible, not "Not configured":
        // it is still on disk and tapping the row offers an
        // explicit clear.
        switch (LCUpdaterTranslationAPIKeyStoredState()) {
            case LCUpdaterTranslationStoredKeyStateUsable:
                cell.detailTextLabel.text = LCLocalized(@"Saved");
                break;
            case LCUpdaterTranslationStoredKeyStateUsablePlaintext:
                cell.detailTextLabel.text =
                    LCLocalized(@"Saved (not in Keychain)");
                cell.detailTextLabel.textColor =
                    [UIColor systemOrangeColor];
                break;
            case LCUpdaterTranslationStoredKeyStateOtherOrigin:
                cell.detailTextLabel.text = LCLocalized(
                    @"Saved for a different API address");
                cell.detailTextLabel.textColor =
                    [UIColor systemOrangeColor];
                break;
            case LCUpdaterTranslationStoredKeyStateOtherOriginPlaintext:
                cell.detailTextLabel.text = LCLocalized(
                    @"Saved for a different API address (not in Keychain)");
                cell.detailTextLabel.textColor =
                    [UIColor systemOrangeColor];
                break;
            case LCUpdaterTranslationStoredKeyStateNone:
                cell.detailTextLabel.text =
                    LCLocalized(@"Not configured");
                break;
        }
    } else if (indexPath.row == 3) {
        cell.textLabel.text = LCLocalized(@"API Base URL");
        cell.detailTextLabel.text = LCUpdaterTranslationBaseURL()
            ?: LCLocalized(@"Not configured");
    } else {
        cell.textLabel.text = LCLocalized(@"Model");
        cell.detailTextLabel.text = _fetchingModels
            ? LCLocalized(@"Loading Models…")
            : (LCUpdaterTranslationModel()
                   ?: LCLocalized(@"Not configured"));
        cell.selectionStyle = _fetchingModels
            ? UITableViewCellSelectionStyleNone
            : UITableViewCellSelectionStyleDefault;
    }
    return cell;
}

- (void)editTextWithTitle:(NSString *)title
                    value:(NSString *)value
                   secure:(BOOL)secure
                     save:(void (^)(NSString *))save {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = value;
        field.secureTextEntry = secure;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.keyboardType = secure ? UIKeyboardTypeASCIICapable
                                    : UIKeyboardTypeURL;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Save")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        save(alert.textFields.firstObject.text ?: @"");
        [weakSelf.tableView reloadData];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}

/// Fetch /models with the saved key and let the user pick; falls
/// back to manual entry when the list cannot be loaded.
- (void)pickModel {
    if (_fetchingModels) {
        return;
    }
    if (!LCUpdaterTranslationAPIKeyRead()) {
        // Tapping Model must not open the API Key dialog: without a
        // key the model list cannot be fetched, so offer manual
        // entry (model can be set first) or setting the key.
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Model")
                             message:LCLocalized(@"Set an API key to load the model list, or enter a model name manually.")
                      preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Enter Manually")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            [weakSelf editModelManually];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Set API Key")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            [weakSelf editAPIKey];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Cancel")
                      style:UIAlertActionStyleCancel handler:nil]];
        LCUpdaterPresentFromHost(self, alert);
        return;
    }
    _fetchingModels = YES;
    [self.tableView reloadData];
    NSString *providerAtStart = LCUpdaterTranslationProvider();
    NSString *baseAtStart = LCUpdaterTranslationBaseURL();
    __weak typeof(self) weakSelf = self;
    LCUpdaterTranslationFetchModels(^(NSArray<NSString *> *models,
                                      NSString *error) {
        LCUpdaterTranslationSettingsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_fetchingModels = NO;
        [controller.tableView reloadData];
        if (![LCUpdaterTranslationProvider() isEqualToString:providerAtStart] ||
            ![LCUpdaterTranslationBaseURL() ?: @""
                isEqualToString:baseAtStart ?: @""]) {
            // Provider/base switched while fetching: these models
            // belong to the previous endpoint; never save one as
            // the new config's model.
            return;
        }
        if (!models.count) {
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Could Not Load Models")
                                 message:error
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Enter Manually")
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                [controller editModelManually];
            }]];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Cancel")
                          style:UIAlertActionStyleCancel handler:nil]];
            LCUpdaterPresentResult(controller, alert);
            return;
        }
        NSMutableArray<NSString *> *options = [models mutableCopy];
        [options addObject:LCLocalized(@"Custom…")];
        NSUInteger modelIndex = [models
            indexOfObject:LCUpdaterTranslationModel() ?: @""];
        LCUpdaterPushChoiceSelected(controller, LCLocalized(@"Model"),
            options,
            modelIndex == NSNotFound ? -1 : (NSInteger)modelIndex,
            ^(NSInteger index) {
            if (index < (NSInteger)models.count) {
                LCUpdaterTranslationSetModel(models[(NSUInteger)index]);
                [controller.tableView reloadData];
            } else {
                [controller editModelManually];
            }
        });
    });
}

- (void)editModelManually {
    [self editTextWithTitle:LCLocalized(@"Model")
                      value:LCUpdaterTranslationModel()
                     secure:NO
                       save:^(NSString *value) {
        LCUpdaterTranslationSetModel(value);
    }];
}

- (void)editBaseURLWithCompletion:(void (^)(void))completion {
    __weak typeof(self) weakSelf = self;
    [self editTextWithTitle:LCLocalized(@"API Base URL")
                      value:LCUpdaterTranslationBaseURL()
                     secure:NO
                       save:^(NSString *value) {
        BOOL accepted = LCUpdaterTranslationSetBaseURL(value);
        NSString *effective = LCUpdaterTranslationBaseURL();
        BOOL effectiveValid = effective.length &&
            LCUpdaterTranslationOriginForBaseURL(effective).length;
        if (!accepted || (completion && !effectiveValid)) {
            // Invalid input (or a clear in the middle of the
            // key flow): alert and abort — never continue to
            // key/model entry against the old or no endpoint
            // while the user believes the new one was saved.
            // A standalone clear (no completion) is accepted
            // silently above.
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(
                    @"Invalid API base URL")
                message:LCLocalized(
                    @"Enter an https API base URL without credentials, query, or fragment. The previous setting was kept.")
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                style:UIAlertActionStyleDefault handler:nil]];
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterPresentResult(weakSelf, alert);
                [weakSelf.tableView reloadData];
            });
            return;
        }
        if (completion) {
            // Next alert after this one dismisses.
            dispatch_async(dispatch_get_main_queue(), ^{
                (void)weakSelf;
                completion();
            });
        }
    }];
}

- (void)editAPIKey {
    if (LCUpdaterTranslationAPIKeyHasStored() &&
        !LCUpdaterTranslationAPIKeyRead()) {
        // Stored key bound to a different API address (or
        // legacy/plaintext): it cannot be shown or used here.
        // Offer replacing it or explicitly clearing it, so it
        // never sits on disk invisibly.
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"API Key"
            message:LCLocalized(
                @"A saved API key belongs to a different API address and cannot be used here. Enter a new key for the current address, or clear the saved key.")
            preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Enter New Key")
            style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
            [weakSelf editAPIKeyEntry];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Clear Saved Key")
            style:UIAlertActionStyleDestructive
            handler:^(__unused UIAlertAction *action) {
            LCUpdaterTranslationAPIKeyWrite(nil, NO);
            [weakSelf.tableView reloadData];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Cancel")
            style:UIAlertActionStyleCancel handler:nil]];
        LCUpdaterPresentFromHost(self, alert);
        return;
    }
    [self editAPIKeyEntry];
}

- (void)editAPIKeyEntry {
    if (!LCUpdaterTranslationBaseURL()) {
        // Custom provider with no base URL yet: the key binds to
        // the host it is entered for, so set the base first —
        // entering a key now would have nowhere safe to send it.
        __weak typeof(self) weakSelf = self;
        [self editBaseURLWithCompletion:^{
            [weakSelf editAPIKey];
        }];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self editTextWithTitle:@"API Key"
                      value:LCUpdaterTranslationAPIKeyRead()
                     secure:YES
                       save:^(NSString *value) {
        NSString *trimmed = [value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        // Empty Save must not delete a stored key that only looks
        // absent because its bound origin no longer matches; only
        // a deliberately cleared readable key is a clear.
        LCUpdaterTranslationKeyWriteResult result =
            LCUpdaterTranslationKeyWriteKeychain;
        if (trimmed.length || LCUpdaterTranslationAPIKeyRead()) {
            result = LCUpdaterTranslationAPIKeyWrite(value, NO);
        }
        if (result != LCUpdaterTranslationKeyWriteNeedsPlaintextConsent) {
            // Key entered: fetch the model list right away so the
            // user picks a model the key can actually use.
            if (trimmed.length) {
                [weakSelf pickModel];
            }
            return;
        }
        // Consent gate (same as GitHub token): nothing stored
        // yet. Queued presentation + visible failure, and the
        // provider/base are captured so a queued consent cannot
        // land the key in another provider's slot.
        NSString *providerAtSave = LCUpdaterTranslationProvider();
        NSString *baseAtSave = LCUpdaterTranslationBaseURL();
        NSDate *askedAt = [NSDate date];
        UIAlertController *consent = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Keychain Unavailable")
            message:LCLocalized(@"The API key could not be saved to the Keychain. Save it in LiveContainer's UserDefaults in plaintext instead? Anyone with access to the app data could read it.")
            preferredStyle:UIAlertControllerStyleAlert];
        void (^notSaved)(void) = ^{
            UIAlertController *failed = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Keychain Unavailable")
                message:LCLocalized(@"API key was not saved (Keychain unavailable).")
                preferredStyle:UIAlertControllerStyleAlert];
            [failed addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(weakSelf, failed);
            [weakSelf.tableView reloadData];
        };
        [consent addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Don't Save")
            style:UIAlertActionStyleCancel
            handler:^(__unused UIAlertAction *a) { notSaved(); }]];
        [consent addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Save in Plaintext")
            style:UIAlertActionStyleDestructive
            handler:^(__unused UIAlertAction *a) {
                if (-[askedAt timeIntervalSinceNow] > 60 ||
                    ![LCUpdaterTranslationProvider()
                        isEqualToString:providerAtSave] ||
                    ![LCUpdaterTranslationBaseURL()
                        isEqualToString:baseAtSave ?: @""]) {
                    notSaved();
                    return;
                }
                LCUpdaterTranslationAPIKeyWrite(value, YES);
                [weakSelf.tableView reloadData];
                if (trimmed.length) {
                    [weakSelf pickModel];
                }
            }]];
        LCUpdaterPresentResultWithHandlers(weakSelf, consent, nil, notSaved);
    }];
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        LCUpdaterTranslationClearCache();
        LCUpdaterLightHaptic();
        return;
    }
    if (indexPath.row == 0) {
        return; // Enable Translation switch row
    }
    if (indexPath.row == 1) {
        NSArray<NSString *> *providers = LCUpdaterTranslationProviders();
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (NSString *provider in providers) {
            [names addObject:[self providerDisplayName:provider]];
        }
        __weak typeof(self) weakSelf = self;
        NSInteger current = (NSInteger)[providers
            indexOfObject:LCUpdaterTranslationProvider()];
        LCUpdaterPushChoiceSelected(self, LCLocalized(@"Provider"),
            names, current, ^(NSInteger index) {
            LCUpdaterTranslationSetProvider(providers[(NSUInteger)index]);
            [weakSelf.tableView reloadData];
        });
        return;
    }
    if (indexPath.row == 2) {
        [self editAPIKey];
        return;
    }
    if (indexPath.row == 3) {
        [self editBaseURLWithCompletion:nil];
        return;
    }
    [self pickModel];
}

@end

@implementation LCUpdaterTokenViewController {
    NSString *_statusMessage;
    BOOL _checkingUpdate;
    BOOL _lastCheckFailed;
    // Last GitHub verify result (in-memory only; the token itself is
    // Keychain-backed via LCUpdaterTokenStore, UserDefaults fallback).
    NSString *_githubVerifyMessage;
    NSString *_rateLimitText;
    BOOL _verifyingGitHub;
    // Config backup/restore (1.5.1): which document picker is showing —
    // 1 = exporting a backup, 2 = importing one. Distinguishes the two
    // flows in the shared UIDocumentPickerDelegate callbacks below.
    NSInteger _configBackupMode;
    // Update Alerts authorization as last read from the system, so
    // the toggle reflects it instead of diverging (config restore
    // ON-but-unauthorized, permission revoked in Settings).
    BOOL _notifyAuthorizationKnown;
    BOOL _notifyAuthorized;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCUpdaterIsNativeEmbedded(self)
        ? nil : LCLocalized(@"Settings");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (!LCUpdaterIsNativeEmbedded(self)) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
    // 1.3.0: no Save button. Settings save instantly, so closing with X
    // can never silently lose an edit.
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 44;
    if (@available(iOS 15.0, *)) {
        // Compact grouping: inset-grouped defaults leave
        // large gaps between the seven sections.
        self.tableView.sectionHeaderTopPadding = 2;
    }
    LCApplyCardSectionInset(self.tableView);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSourcesDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(downloadsSummaryChanged) name:LCUpdaterAppDownloadsDidChangeNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterSyncRootNavigationBar(self, YES, animated);
    [self refreshHeaderCard];
    [self.tableView reloadData];
    [self refreshNotifyAuthorization];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    LCUpdaterSyncRootNavigationBar(self, NO, animated);
}
- (void)refreshNotifyAuthorization {
    __weak typeof(self) weakSelf = self;
    LCUpdaterUpdateNotificationAuthorization(
        ^(BOOL authorized, BOOL determined) {
        (void)determined;
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller ||
            (controller->_notifyAuthorizationKnown &&
             controller->_notifyAuthorized == authorized)) {
            return;
        }
        controller->_notifyAuthorizationKnown = YES;
        controller->_notifyAuthorized = authorized;
        // Update Alerts is logical section 7, displayed as
        // section 0 row 1 (see settingsLogicalIndexPath:) —
        // reloading logical coordinates never matched a real
        // display row, so the toggle never refreshed.
        NSIndexPath *alertsPath =
            [NSIndexPath indexPathForRow:1 inSection:0];
        if (controller.isViewLoaded &&
            alertsPath.section <
                [controller.tableView numberOfSections] &&
            alertsPath.row <
                [controller.tableView
                    numberOfRowsInSection:alertsPath.section]) {
            [controller.tableView reloadRowsAtIndexPaths:
                @[alertsPath]
                withRowAnimation:UITableViewRowAnimationNone];
        }
    });
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshHeaderCard];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)selfUpdateChanged {
    // Notifications can arrive off-main (sync apply posts
    // from its queue in older paths); UIKit only on main.
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self selfUpdateChanged];
        });
        return;
    }
    if (!self.isViewLoaded) { return; }
    [self refreshHeaderCard];
    [self.tableView reloadData];
}
- (void)downloadsSummaryChanged {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self downloadsSummaryChanged];
        });
        return;
    }
    if (!self.isViewLoaded) { return; }
    NSIndexPath *path = [NSIndexPath indexPathForRow:0 inSection:2];
    if (path.section < [self.tableView numberOfSections] &&
        path.row < [self.tableView numberOfRowsInSection:path.section]) {
        [self.tableView reloadRowsAtIndexPaths:@[path]
                              withRowAnimation:UITableViewRowAnimationNone];
    }
}

/// Header card (1.5.0): icon tile + name + version + update state in one
/// glance, with the Update pill laid out inside the card by Auto Layout.
/// The old design put the pill in a table cell's accessoryView — an
/// Auto Layout button there is laid out at the cell's left edge and
/// overlaps the title. Never use an Auto Layout view as accessoryView.
- (void)refreshHeaderCard {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = [self makeHeaderCardWithWidth:width];
    LCSizeTableHeader(self.tableView, header);
}

- (UIView *)makeHeaderCardWithWidth:(CGFloat)width {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 20;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightSemibold];
    icon.image = [UIImage systemImageNamed:@"arrow.down.app" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.down.circle"];
    // Solid tile + white glyph, same language as the row
    // icon tiles below.
    icon.tintColor = [UIColor whiteColor];
    icon.contentMode = UIViewContentModeCenter;
    icon.backgroundColor = [UIColor systemBlueColor];
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    UILabel *name = [[UILabel alloc] init];
    name.translatesAutoresizingMaskIntoConstraints = NO;
    name.font = LCScaledFont(20, UIFontWeightBold);
    name.textColor = [UIColor labelColor];
    name.adjustsFontForContentSizeCategory = YES;
    name.text = @"LCAppUpdater";
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.textColor = [UIColor secondaryLabelColor];
    version.adjustsFontForContentSizeCategory = YES;
    version.text = LCUpdaterVersion;
    UILabel *state = [[UILabel alloc] init];
    state.translatesAutoresizingMaskIntoConstraints = NO;
    state.font = LCScaledFont(13, UIFontWeightRegular);
    state.adjustsFontForContentSizeCategory = YES;
    state.numberOfLines = 1;
    if (_checkingUpdate) {
        state.text = LCLocalized(@"Checking for Updates…");
        state.textColor = [UIColor secondaryLabelColor];
    } else if (info.isNewer) {
        state.text = info.isPrerelease
            ? LCLocalizedFormat(@"Beta %@ available", info.version)
            : LCLocalizedFormat(@"Version %@ Available", info.version);
        state.textColor = [UIColor systemBlueColor];
    } else if (_lastCheckFailed) {
        state.text = LCLocalized(@"Update Check Failed");
        state.textColor = [UIColor systemRedColor];
    } else {
        state.text = LCLocalized(@"Up to date");
        state.textColor = [UIColor systemGreenColor];
    }
    // Header text truncates before the action pill deforms: the
    // button keeps its intrinsic width (required hugging/compression),
    // labels give way at large Dynamic Type / long state text.
    for (UILabel *label in @[name, version, state]) {
        label.numberOfLines = 1;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];
    }
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, version, state]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 2.0;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        // Top floor with centerY: card can never shrink below
        // icon + 2x8 and clip the text stack (Manage header
        // squeeze pattern); no change at current heights.
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:8],
        [icon.widthAnchor constraintEqualToConstant:44],
        [icon.heightAnchor constraintEqualToConstant:44],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:8],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-8],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:4],
        // Bottom 17, not 4: insetGrouped adds its inter-section
        // spacing between sections but not after the table header,
        // so the first section title sat ~13pt closer to this card
        // than later titles sit to the card above (measured on
        // device: card-to-card 26.7pt first vs 40pt between
        // sections, header height 24 + footer 2 + top padding 2
        // in both). The extra 13 here equalizes all seven titles.
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-17]
    ]];
    // Check / Update lives on the header card's right side; no
    // separate Check row in the LCAppUpdater section below.
    BOOL canUpdate = info.isNewer && !_checkingUpdate;
    UIButton *action = LCMakeAdaptivePillButton(
        _checkingUpdate ? LCLocalized(@"Checking…")
            : (canUpdate ? LCLocalized(@"Update")
                         : LCLocalized(@"Check Updates")),
        canUpdate ? LCPillStylePrimary : LCPillStyleSecondary);
    action.enabled = !_checkingUpdate;
    [action addTarget:self
               action:canUpdate ? @selector(installPluginUpdate)
                                : @selector(checkPluginUpdate)
     forControlEvents:UIControlEventTouchUpInside];
    action.accessibilityLabel = canUpdate
        ? LCLocalizedFormat(@"Update to %@", info.version ?: @"")
        : LCLocalized(@"Check Updates");
    [card addSubview:action];
    [constraints addObjectsFromArray:@[
        [action.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [action.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [text.trailingAnchor constraintEqualToAnchor:action.leadingAnchor constant:-kTextButtonGap]
    ]];
    [NSLayoutConstraint activateConstraints:constraints];
    return wrap;
}
- (void)close {
    [[LCUpdaterUI sharedUI] closeManagerFromController:self];
}
/// Display sections (2026-12-25 regroup, seven groups):
/// 0 Update Checks (interval / alerts / followed / ignored /
/// plugin Beta channel + release notes — plugin update
/// settings live with update checks, no separate
/// LCAppUpdater group), 1 Sources, 2 Downloads
/// (manager / multi-thread / keep), 3 Interface,
/// 4 Sync & Backup (Cloud Sync first, then backup/restore),
/// 5 GitHub, 6 Diagnostics (log / export / storage).
/// Row rendering/selection key off original logical section
/// numbers via settingsLogicalIndexPath: — regrouping only
/// changes this mapping, never the handlers.
- (NSIndexPath *)settingsLogicalIndexPath:(NSIndexPath *)display {
    NSInteger section = display.section, row = display.row;
    switch (section) {
        case 0:
            if (row < 4) {
                NSInteger logical[] = {9, 7, 12, 8};
                section = logical[row];
                row = 0;
            } else {
                section = 1;
                row -= 4;
            }
            break;
        case 1: section = 0; break;
        case 2:
            // Downloads display order manager / multi-thread /
            // keep; logical rows are manager / keep / multi.
            section = 3;
            if (row == 1) row = 2;
            else if (row == 2) row = 1;
            break;
        case 3: { NSInteger logical[] = {13, 10, 11}; section = logical[MIN(row, 2)]; row = 0; break; }
        case 4:
            // Sync & Backup: Cloud Sync (14) first, then
            // backup/restore (5).
            if (row == 0) { section = 14; }
            else { section = 5; row -= 1; }
            break;
        case 5: section = 2; break;
        default:
            // Diagnostics: log / export / storage (6).
            section = 6;
            break;
    }
    return [NSIndexPath indexPathForRow:row inSection:section];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 7; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: {
            LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
            return 4 + ((info.isNewer && info.notes.length) ? 1 : 0) + 1;
        }
        case 1: return 5;
        case 2: return 3;
        case 3: return 3;
        case 4: return 3;
        case 5: return 6;
        // Diagnostics: log / export / storage.
        default: return 3;
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return LCLocalized(@"Update Checks");
        case 1: return LCLocalized(@"Sources");
        case 2: return LCLocalized(@"Downloads");
        case 3: return LCLocalized(@"Interface");
        case 4: return LCLocalized(@"Sync & Backup");
        case 5: return @"GitHub";
        default: return LCLocalized(@"Diagnostics");
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 5 && _rateLimitText.length) return _rateLimitText;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return LCScaledValue(24);
}
- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForHeaderInSection:(NSInteger)section {
    return LCScaledValue(24);
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return [self tableView:tableView titleForFooterInSection:section].length ? UITableViewAutomaticDimension : 2;
}
- (void)styleSettingsCell:(UITableViewCell *)cell {
    // Compact rows (~44pt, iOS Settings): 4pt vertical
    // margins keep Dynamic Type growth while tightening
    // the list; the 29pt icon tile sets the floor.
    cell.preservesSuperviewLayoutMargins = NO;
    cell.contentView.preservesSuperviewLayoutMargins = NO;
    UIEdgeInsets margins = cell.contentView.layoutMargins;
    margins.top = 4;
    margins.bottom = 4;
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
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.imageView.image = nil; // callers that want an icon set it below
    // Separator aligns with the text column (margin + 29pt
    // icon tile + 12pt gap), iOS Settings style.
    cell.separatorInset = UIEdgeInsetsMake(0, kCellMargin + 29 + 12, 0, 0);
}
/// Leading icon tile for a Settings row. Call after
/// styleSettingsCell:.
- (void)setSettingsRowIcon:(UITableViewCell *)cell symbol:(NSString *)symbol tint:(UIColor *)tint {
    LCUpdaterSetCellIconTile(cell, symbol, tint);
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuseID = @"LCUpdaterChoiceCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseID];
    }
    cell.textLabel.text = _options[(NSUInteger)indexPath.row];
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.lineBreakMode = NSLineBreakByWordWrapping;
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    [cell.textLabel setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                    forAxis:UILayoutConstraintAxisVertical];
    BOOL selected = indexPath.row == _selectedIndex;
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.accessibilityTraits = selected
        ? (UIAccessibilityTraitButton | UIAccessibilityTraitSelected)
        : UIAccessibilityTraitButton;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row == _selectedIndex) {
        if (_allowsReselect && _onSelect) {
            _onSelect(indexPath.row);
        }
        return;
    }
    NSInteger previousIndex = _selectedIndex;
    _selectedIndex = indexPath.row;
    LCUpdaterLightHaptic();
    // Reload only the two checkmark rows: a full reloadData
    // recalculates every automatic height and jumps the scroll
    // position on long choice lists.
    NSMutableArray<NSIndexPath *> *rows =
        [NSMutableArray arrayWithObject:indexPath];
    if (previousIndex >= 0 && previousIndex != indexPath.row &&
        previousIndex < (NSInteger)_options.count) {
        [rows addObject:[NSIndexPath indexPathForRow:previousIndex
                                           inSection:indexPath.section]];
    }
    [UIView performWithoutAnimation:^{
        [tableView reloadRowsAtIndexPaths:rows
                         withRowAnimation:UITableViewRowAnimationNone];
    }];
    if (_onSelect) {
        _onSelect(indexPath.row);
    }
}

@end

#pragma mark - Translation settings

@implementation LCUpdaterTranslationSettingsViewController {
    BOOL _fetchingModels;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Translation");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 5 : 1;
}

- (void)translationEnabledToggled:(UISwitch *)toggle {
    LCUpdaterSetTranslationEnabled(toggle.on);
    LCUpdaterLightHaptic();
    [self.tableView reloadData];
}

- (NSString *)providerDisplayName:(NSString *)provider {
    return LCLocalized(LCUpdaterTranslationProviderDisplayNameKey(provider));
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tr"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                      reuseIdentifier:@"tr"];
    }
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.accessoryView = nil;
    cell.textLabel.textColor = [UIColor labelColor];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (indexPath.section == 0 && indexPath.row == 0) {
        // Master switch, default off: while off there is no
        // auto-translation and no Translate entry anywhere;
        // provider/key/model below stay editable and retained.
        cell.textLabel.text = LCLocalized(@"Enable Translation");
        cell.detailTextLabel.text = nil;
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = LCUpdaterTranslationEnabled();
        toggle.accessibilityLabel = LCLocalized(@"Enable Translation");
        [toggle addTarget:self
                   action:@selector(translationEnabledToggled:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (indexPath.section == 1) {
        cell.textLabel.text = LCLocalized(@"Clear Translation Cache");
        cell.textLabel.textColor = [UIColor systemRedColor];
        cell.detailTextLabel.text = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else if (indexPath.row == 1) {
        cell.textLabel.text = LCLocalized(@"Provider");
        cell.detailTextLabel.text =
            [self providerDisplayName:LCUpdaterTranslationProvider()];
    } else if (indexPath.row == 2) {
        cell.textLabel.text = @"API Key";
        // A stored-but-unusable key (bound to another origin,
        // or plaintext) must be visible, not "Not configured":
        // it is still on disk and tapping the row offers an
        // explicit clear.
        switch (LCUpdaterTranslationAPIKeyStoredState()) {
            case LCUpdaterTranslationStoredKeyStateUsable:
                cell.detailTextLabel.text = LCLocalized(@"Saved");
                break;
            case LCUpdaterTranslationStoredKeyStateUsablePlaintext:
                cell.detailTextLabel.text =
                    LCLocalized(@"Saved (not in Keychain)");
                cell.detailTextLabel.textColor =
                    [UIColor systemOrangeColor];
                break;
            case LCUpdaterTranslationStoredKeyStateOtherOrigin:
                cell.detailTextLabel.text = LCLocalized(
                    @"Saved for a different API address");
                cell.detailTextLabel.textColor =
                    [UIColor systemOrangeColor];
                break;
            case LCUpdaterTranslationStoredKeyStateOtherOriginPlaintext:
                cell.detailTextLabel.text = LCLocalized(
                    @"Saved for a different API address (not in Keychain)");
                cell.detailTextLabel.textColor =
                    [UIColor systemOrangeColor];
                break;
            case LCUpdaterTranslationStoredKeyStateNone:
                cell.detailTextLabel.text =
                    LCLocalized(@"Not configured");
                break;
        }
    } else if (indexPath.row == 3) {
        cell.textLabel.text = LCLocalized(@"API Base URL");
        cell.detailTextLabel.text = LCUpdaterTranslationBaseURL()
            ?: LCLocalized(@"Not configured");
    } else {
        cell.textLabel.text = LCLocalized(@"Model");
        cell.detailTextLabel.text = _fetchingModels
            ? LCLocalized(@"Loading Models…")
            : (LCUpdaterTranslationModel()
                   ?: LCLocalized(@"Not configured"));
        cell.selectionStyle = _fetchingModels
            ? UITableViewCellSelectionStyleNone
            : UITableViewCellSelectionStyleDefault;
    }
    return cell;
}

- (void)editTextWithTitle:(NSString *)title
                    value:(NSString *)value
                   secure:(BOOL)secure
                     save:(void (^)(NSString *))save {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:title message:nil
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = value;
        field.secureTextEntry = secure;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.keyboardType = secure ? UIKeyboardTypeASCIICapable
                                    : UIKeyboardTypeURL;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Save")
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        save(alert.textFields.firstObject.text ?: @"");
        [weakSelf.tableView reloadData];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}

/// Fetch /models with the saved key and let the user pick; falls
/// back to manual entry when the list cannot be loaded.
- (void)pickModel {
    if (_fetchingModels) {
        return;
    }
    if (!LCUpdaterTranslationAPIKeyRead()) {
        // Tapping Model must not open the API Key dialog: without a
        // key the model list cannot be fetched, so offer manual
        // entry (model can be set first) or setting the key.
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Model")
                             message:LCLocalized(@"Set an API key to load the model list, or enter a model name manually.")
                      preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Enter Manually")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            [weakSelf editModelManually];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Set API Key")
                      style:UIAlertActionStyleDefault
                    handler:^(__unused UIAlertAction *action) {
            [weakSelf editAPIKey];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Cancel")
                      style:UIAlertActionStyleCancel handler:nil]];
        LCUpdaterPresentFromHost(self, alert);
        return;
    }
    _fetchingModels = YES;
    [self.tableView reloadData];
    NSString *providerAtStart = LCUpdaterTranslationProvider();
    NSString *baseAtStart = LCUpdaterTranslationBaseURL();
    __weak typeof(self) weakSelf = self;
    LCUpdaterTranslationFetchModels(^(NSArray<NSString *> *models,
                                      NSString *error) {
        LCUpdaterTranslationSettingsViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_fetchingModels = NO;
        [controller.tableView reloadData];
        if (![LCUpdaterTranslationProvider() isEqualToString:providerAtStart] ||
            ![LCUpdaterTranslationBaseURL() ?: @""
                isEqualToString:baseAtStart ?: @""]) {
            // Provider/base switched while fetching: these models
            // belong to the previous endpoint; never save one as
            // the new config's model.
            return;
        }
        if (!models.count) {
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Could Not Load Models")
                                 message:error
                          preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Enter Manually")
                          style:UIAlertActionStyleDefault
                        handler:^(__unused UIAlertAction *action) {
                [controller editModelManually];
            }]];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Cancel")
                          style:UIAlertActionStyleCancel handler:nil]];
            LCUpdaterPresentResult(controller, alert);
            return;
        }
        NSMutableArray<NSString *> *options = [models mutableCopy];
        [options addObject:LCLocalized(@"Custom…")];
        NSUInteger modelIndex = [models
            indexOfObject:LCUpdaterTranslationModel() ?: @""];
        LCUpdaterPushChoiceSelected(controller, LCLocalized(@"Model"),
            options,
            modelIndex == NSNotFound ? -1 : (NSInteger)modelIndex,
            ^(NSInteger index) {
            if (index < (NSInteger)models.count) {
                LCUpdaterTranslationSetModel(models[(NSUInteger)index]);
                [controller.tableView reloadData];
            } else {
                [controller editModelManually];
            }
        });
    });
}

- (void)editModelManually {
    [self editTextWithTitle:LCLocalized(@"Model")
                      value:LCUpdaterTranslationModel()
                     secure:NO
                       save:^(NSString *value) {
        LCUpdaterTranslationSetModel(value);
    }];
}

- (void)editBaseURLWithCompletion:(void (^)(void))completion {
    __weak typeof(self) weakSelf = self;
    [self editTextWithTitle:LCLocalized(@"API Base URL")
                      value:LCUpdaterTranslationBaseURL()
                     secure:NO
                       save:^(NSString *value) {
        BOOL accepted = LCUpdaterTranslationSetBaseURL(value);
        NSString *effective = LCUpdaterTranslationBaseURL();
        BOOL effectiveValid = effective.length &&
            LCUpdaterTranslationOriginForBaseURL(effective).length;
        if (!accepted || (completion && !effectiveValid)) {
            // Invalid input (or a clear in the middle of the
            // key flow): alert and abort — never continue to
            // key/model entry against the old or no endpoint
            // while the user believes the new one was saved.
            // A standalone clear (no completion) is accepted
            // silently above.
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(
                    @"Invalid API base URL")
                message:LCLocalized(
                    @"Enter an https API base URL without credentials, query, or fragment. The previous setting was kept.")
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                style:UIAlertActionStyleDefault handler:nil]];
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterPresentResult(weakSelf, alert);
                [weakSelf.tableView reloadData];
            });
            return;
        }
        if (completion) {
            // Next alert after this one dismisses.
            dispatch_async(dispatch_get_main_queue(), ^{
                (void)weakSelf;
                completion();
            });
        }
    }];
}

- (void)editAPIKey {
    if (LCUpdaterTranslationAPIKeyHasStored() &&
        !LCUpdaterTranslationAPIKeyRead()) {
        // Stored key bound to a different API address (or
        // legacy/plaintext): it cannot be shown or used here.
        // Offer replacing it or explicitly clearing it, so it
        // never sits on disk invisibly.
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:@"API Key"
            message:LCLocalized(
                @"A saved API key belongs to a different API address and cannot be used here. Enter a new key for the current address, or clear the saved key.")
            preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakSelf = self;
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Enter New Key")
            style:UIAlertActionStyleDefault
            handler:^(__unused UIAlertAction *action) {
            [weakSelf editAPIKeyEntry];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Clear Saved Key")
            style:UIAlertActionStyleDestructive
            handler:^(__unused UIAlertAction *action) {
            LCUpdaterTranslationAPIKeyWrite(nil, NO);
            [weakSelf.tableView reloadData];
        }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Cancel")
            style:UIAlertActionStyleCancel handler:nil]];
        LCUpdaterPresentFromHost(self, alert);
        return;
    }
    [self editAPIKeyEntry];
}

- (void)editAPIKeyEntry {
    if (!LCUpdaterTranslationBaseURL()) {
        // Custom provider with no base URL yet: the key binds to
        // the host it is entered for, so set the base first —
        // entering a key now would have nowhere safe to send it.
        __weak typeof(self) weakSelf = self;
        [self editBaseURLWithCompletion:^{
            [weakSelf editAPIKey];
        }];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self editTextWithTitle:@"API Key"
                      value:LCUpdaterTranslationAPIKeyRead()
                     secure:YES
                       save:^(NSString *value) {
        NSString *trimmed = [value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        // Empty Save must not delete a stored key that only looks
        // absent because its bound origin no longer matches; only
        // a deliberately cleared readable key is a clear.
        LCUpdaterTranslationKeyWriteResult result =
            LCUpdaterTranslationKeyWriteKeychain;
        if (trimmed.length || LCUpdaterTranslationAPIKeyRead()) {
            result = LCUpdaterTranslationAPIKeyWrite(value, NO);
        }
        if (result != LCUpdaterTranslationKeyWriteNeedsPlaintextConsent) {
            // Key entered: fetch the model list right away so the
            // user picks a model the key can actually use.
            if (trimmed.length) {
                [weakSelf pickModel];
            }
            return;
        }
        // Consent gate (same as GitHub token): nothing stored
        // yet. Queued presentation + visible failure, and the
        // provider/base are captured so a queued consent cannot
        // land the key in another provider's slot.
        NSString *providerAtSave = LCUpdaterTranslationProvider();
        NSString *baseAtSave = LCUpdaterTranslationBaseURL();
        NSDate *askedAt = [NSDate date];
        UIAlertController *consent = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Keychain Unavailable")
            message:LCLocalized(@"The API key could not be saved to the Keychain. Save it in LiveContainer's UserDefaults in plaintext instead? Anyone with access to the app data could read it.")
            preferredStyle:UIAlertControllerStyleAlert];
        void (^notSaved)(void) = ^{
            UIAlertController *failed = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Keychain Unavailable")
                message:LCLocalized(@"API key was not saved (Keychain unavailable).")
                preferredStyle:UIAlertControllerStyleAlert];
            [failed addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(weakSelf, failed);
            [weakSelf.tableView reloadData];
        };
        [consent addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Don't Save")
            style:UIAlertActionStyleCancel
            handler:^(__unused UIAlertAction *a) { notSaved(); }]];
        [consent addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Save in Plaintext")
            style:UIAlertActionStyleDestructive
            handler:^(__unused UIAlertAction *a) {
                if (-[askedAt timeIntervalSinceNow] > 60 ||
                    ![LCUpdaterTranslationProvider()
                        isEqualToString:providerAtSave] ||
                    ![LCUpdaterTranslationBaseURL()
                        isEqualToString:baseAtSave ?: @""]) {
                    notSaved();
                    return;
                }
                LCUpdaterTranslationAPIKeyWrite(value, YES);
                [weakSelf.tableView reloadData];
                if (trimmed.length) {
                    [weakSelf pickModel];
                }
            }]];
        LCUpdaterPresentResultWithHandlers(weakSelf, consent, nil, notSaved);
    }];
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        LCUpdaterTranslationClearCache();
        LCUpdaterLightHaptic();
        return;
    }
    if (indexPath.row == 0) {
        return; // Enable Translation switch row
    }
    if (indexPath.row == 1) {
        NSArray<NSString *> *providers = LCUpdaterTranslationProviders();
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (NSString *provider in providers) {
            [names addObject:[self providerDisplayName:provider]];
        }
        __weak typeof(self) weakSelf = self;
        NSInteger current = (NSInteger)[providers
            indexOfObject:LCUpdaterTranslationProvider()];
        LCUpdaterPushChoiceSelected(self, LCLocalized(@"Provider"),
            names, current, ^(NSInteger index) {
            LCUpdaterTranslationSetProvider(providers[(NSUInteger)index]);
            [weakSelf.tableView reloadData];
        });
        return;
    }
    if (indexPath.row == 2) {
        [self editAPIKey];
        return;
    }
    if (indexPath.row == 3) {
        [self editBaseURLWithCompletion:nil];
        return;
    }
    [self pickModel];
}

@end

@implementation LCUpdaterTokenViewController {
    NSString *_statusMessage;
    BOOL _checkingUpdate;
    BOOL _lastCheckFailed;
    // Last GitHub verify result (in-memory only; the token itself is
    // Keychain-backed via LCUpdaterTokenStore, UserDefaults fallback).
    NSString *_githubVerifyMessage;
    NSString *_rateLimitText;
    BOOL _verifyingGitHub;
    // Config backup/restore (1.5.1): which document picker is showing —
    // 1 = exporting a backup, 2 = importing one. Distinguishes the two
    // flows in the shared UIDocumentPickerDelegate callbacks below.
    NSInteger _configBackupMode;
    // Update Alerts authorization as last read from the system, so
    // the toggle reflects it instead of diverging (config restore
    // ON-but-unauthorized, permission revoked in Settings).
    BOOL _notifyAuthorizationKnown;
    BOOL _notifyAuthorized;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCUpdaterIsNativeEmbedded(self)
        ? nil : LCLocalized(@"Settings");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (!LCUpdaterIsNativeEmbedded(self)) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
    // 1.3.0: no Save button. Settings save instantly, so closing with X
    // can never silently lose an edit.
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 44;
    if (@available(iOS 15.0, *)) {
        // Compact grouping: inset-grouped defaults leave
        // large gaps between the seven sections.
        self.tableView.sectionHeaderTopPadding = 2;
    }
    LCApplyCardSectionInset(self.tableView);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSourcesDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(downloadsSummaryChanged) name:LCUpdaterAppDownloadsDidChangeNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterSyncRootNavigationBar(self, YES, animated);
    [self refreshHeaderCard];
    [self.tableView reloadData];
    [self refreshNotifyAuthorization];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    LCUpdaterSyncRootNavigationBar(self, NO, animated);
}
- (void)refreshNotifyAuthorization {
    __weak typeof(self) weakSelf = self;
    LCUpdaterUpdateNotificationAuthorization(
        ^(BOOL authorized, BOOL determined) {
        (void)determined;
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller ||
            (controller->_notifyAuthorizationKnown &&
             controller->_notifyAuthorized == authorized)) {
            return;
        }
        controller->_notifyAuthorizationKnown = YES;
        controller->_notifyAuthorized = authorized;
        // Update Alerts is logical section 7, displayed as
        // section 0 row 1 (see settingsLogicalIndexPath:) —
        // reloading logical coordinates never matched a real
        // display row, so the toggle never refreshed.
        NSIndexPath *alertsPath =
            [NSIndexPath indexPathForRow:1 inSection:0];
        if (controller.isViewLoaded &&
            alertsPath.section <
                [controller.tableView numberOfSections] &&
            alertsPath.row <
                [controller.tableView
                    numberOfRowsInSection:alertsPath.section]) {
            [controller.tableView reloadRowsAtIndexPaths:
                @[alertsPath]
                withRowAnimation:UITableViewRowAnimationNone];
        }
    });
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (header && fabs(header.frame.size.width - self.tableView.bounds.size.width) > 0.5) {
        [self refreshHeaderCard];
    }
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)selfUpdateChanged {
    // Notifications can arrive off-main (sync apply posts
    // from its queue in older paths); UIKit only on main.
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self selfUpdateChanged];
        });
        return;
    }
    if (!self.isViewLoaded) { return; }
    [self refreshHeaderCard];
    [self.tableView reloadData];
}
- (void)downloadsSummaryChanged {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self downloadsSummaryChanged];
        });
        return;
    }
    if (!self.isViewLoaded) { return; }
    NSIndexPath *path = [NSIndexPath indexPathForRow:0 inSection:2];
    if (path.section < [self.tableView numberOfSections] &&
        path.row < [self.tableView numberOfRowsInSection:path.section]) {
        [self.tableView reloadRowsAtIndexPaths:@[path]
                              withRowAnimation:UITableViewRowAnimationNone];
    }
}

/// Header card (1.5.0): icon tile + name + version + update state in one
/// glance, with the Update pill laid out inside the card by Auto Layout.
/// The old design put the pill in a table cell's accessoryView — an
/// Auto Layout button there is laid out at the cell's left edge and
/// overlaps the title. Never use an Auto Layout view as accessoryView.
- (void)refreshHeaderCard {
    CGFloat width = self.tableView.bounds.size.width ?: self.view.bounds.size.width;
    UIView *header = [self makeHeaderCardWithWidth:width];
    LCSizeTableHeader(self.tableView, header);
}

- (UIView *)makeHeaderCardWithWidth:(CGFloat)width {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 20;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightSemibold];
    icon.image = [UIImage systemImageNamed:@"arrow.down.app" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.down.circle"];
    // Solid tile + white glyph, same language as the row
    // icon tiles below.
    icon.tintColor = [UIColor whiteColor];
    icon.contentMode = UIViewContentModeCenter;
    icon.backgroundColor = [UIColor systemBlueColor];
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    UILabel *name = [[UILabel alloc] init];
    name.translatesAutoresizingMaskIntoConstraints = NO;
    name.font = LCScaledFont(20, UIFontWeightBold);
    name.textColor = [UIColor labelColor];
    name.adjustsFontForContentSizeCategory = YES;
    name.text = @"LCAppUpdater";
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.textColor = [UIColor secondaryLabelColor];
    version.adjustsFontForContentSizeCategory = YES;
    version.text = LCUpdaterVersion;
    UILabel *state = [[UILabel alloc] init];
    state.translatesAutoresizingMaskIntoConstraints = NO;
    state.font = LCScaledFont(13, UIFontWeightRegular);
    state.adjustsFontForContentSizeCategory = YES;
    state.numberOfLines = 1;
    if (_checkingUpdate) {
        state.text = LCLocalized(@"Checking for Updates…");
        state.textColor = [UIColor secondaryLabelColor];
    } else if (info.isNewer) {
        state.text = info.isPrerelease
            ? LCLocalizedFormat(@"Beta %@ available", info.version)
            : LCLocalizedFormat(@"Version %@ Available", info.version);
        state.textColor = [UIColor systemBlueColor];
    } else if (_lastCheckFailed) {
        state.text = LCLocalized(@"Update Check Failed");
        state.textColor = [UIColor systemRedColor];
    } else {
        state.text = LCLocalized(@"Up to date");
        state.textColor = [UIColor systemGreenColor];
    }
    // Header text truncates before the action pill deforms: the
    // button keeps its intrinsic width (required hugging/compression),
    // labels give way at large Dynamic Type / long state text.
    for (UILabel *label in @[name, version, state]) {
        label.numberOfLines = 1;
        label.lineBreakMode = NSLineBreakByTruncatingTail;
        [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                forAxis:UILayoutConstraintAxisHorizontal];
    }
    UIStackView *text = [[UIStackView alloc] initWithArrangedSubviews:@[name, version, state]];
    text.axis = UILayoutConstraintAxisVertical;
    text.spacing = 2.0;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:icon];
    [card addSubview:text];
    [wrap addSubview:card];
    NSMutableArray<NSLayoutConstraint *> *constraints = [NSMutableArray arrayWithArray:@[
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        // Top floor with centerY: card can never shrink below
        // icon + 2x8 and clip the text stack (Manage header
        // squeeze pattern); no change at current heights.
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:8],
        [icon.widthAnchor constraintEqualToConstant:44],
        [icon.heightAnchor constraintEqualToConstant:44],
        [text.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [text.topAnchor constraintEqualToAnchor:card.topAnchor constant:8],
        [text.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-8],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:4],
        // Bottom 17, not 4: insetGrouped adds its inter-section
        // spacing between sections but not after the table header,
        // so the first section title sat ~13pt closer to this card
        // than later titles sit to the card above (measured on
        // device: card-to-card 26.7pt first vs 40pt between
        // sections, header height 24 + footer 2 + top padding 2
        // in both). The extra 13 here equalizes all seven titles.
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-17]
    ]];
    // Check / Update lives on the header card's right side; no
    // separate Check row in the LCAppUpdater section below.
    BOOL canUpdate = info.isNewer && !_checkingUpdate;
    UIButton *action = LCMakeAdaptivePillButton(
        _checkingUpdate ? LCLocalized(@"Checking…")
            : (canUpdate ? LCLocalized(@"Update")
                         : LCLocalized(@"Check Updates")),
        canUpdate ? LCPillStylePrimary : LCPillStyleSecondary);
    action.enabled = !_checkingUpdate;
    [action addTarget:self
               action:canUpdate ? @selector(installPluginUpdate)
                                : @selector(checkPluginUpdate)
     forControlEvents:UIControlEventTouchUpInside];
    action.accessibilityLabel = canUpdate
        ? LCLocalizedFormat(@"Update to %@", info.version ?: @"")
        : LCLocalized(@"Check Updates");
    [card addSubview:action];
    [constraints addObjectsFromArray:@[
        [action.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [action.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [text.trailingAnchor constraintEqualToAnchor:action.leadingAnchor constant:-kTextButtonGap]
    ]];
    [NSLayoutConstraint activateConstraints:constraints];
    return wrap;
}
- (void)close {
    [[LCUpdaterUI sharedUI] closeManagerFromController:self];
}
/// Display sections (2026-12-25 regroup, seven groups):
/// 0 Update Checks (interval / alerts / followed / ignored /
/// plugin Beta channel + release notes — plugin update
/// settings live with update checks, no separate
/// LCAppUpdater group), 1 Sources, 2 Downloads
/// (manager / multi-thread / keep), 3 Interface,
/// 4 Sync & Backup (Cloud Sync first, then backup/restore),
/// 5 GitHub, 6 Diagnostics (log / export / storage).
/// Row rendering/selection key off original logical section
/// numbers via settingsLogicalIndexPath: — regrouping only
/// changes this mapping, never the handlers.
- (NSIndexPath *)settingsLogicalIndexPath:(NSIndexPath *)display {
    NSInteger section = display.section, row = display.row;
    switch (section) {
        case 0:
            if (row < 4) {
                NSInteger logical[] = {9, 7, 12, 8};
                section = logical[row];
                row = 0;
            } else {
                section = 1;
                row -= 4;
            }
            break;
        case 1: section = 0; break;
        case 2:
            // Downloads display order manager / multi-thread /
            // keep; logical rows are manager / keep / multi.
            section = 3;
            if (row == 1) row = 2;
            else if (row == 2) row = 1;
            break;
        case 3: { NSInteger logical[] = {13, 10, 11}; section = logical[MIN(row, 2)]; row = 0; break; }
        case 4:
            // Sync & Backup: Cloud Sync (14) first, then
            // backup/restore (5).
            if (row == 0) { section = 14; }
            else { section = 5; row -= 1; }
            break;
        case 5: section = 2; break;
        default:
            // Diagnostics: log / export / storage (6).
            section = 6;
            break;
    }
    return [NSIndexPath indexPathForRow:row inSection:section];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 7; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
        case 0: {
            LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
            return 4 + ((info.isNewer && info.notes.length) ? 1 : 0) + 1;
        }
        case 1: return 5;
        case 2: return 3;
        case 3: return 3;
        case 4: return 3;
        case 5: return 6;
        // Diagnostics: log / export / storage.
        default: return 3;
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
        case 0: return LCLocalized(@"Update Checks");
        case 1: return LCLocalized(@"Sources");
        case 2: return LCLocalized(@"Downloads");
        case 3: return LCLocalized(@"Interface");
        case 4: return LCLocalized(@"Sync & Backup");
        case 5: return @"GitHub";
        default: return LCLocalized(@"Diagnostics");
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 5 && _rateLimitText.length) return _rateLimitText;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    return LCScaledValue(24);
}
- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForHeaderInSection:(NSInteger)section {
    return LCScaledValue(24);
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return [self tableView:tableView titleForFooterInSection:section].length ? UITableViewAutomaticDimension : 2;
}
- (void)styleSettingsCell:(UITableViewCell *)cell {
    // Compact rows (~44pt, iOS Settings): 4pt vertical
    // margins keep Dynamic Type growth while tightening
    // the list; the 29pt icon tile sets the floor.
    cell.preservesSuperviewLayoutMargins = NO;
    cell.contentView.preservesSuperviewLayoutMargins = NO;
    UIEdgeInsets margins = cell.contentView.layoutMargins;
    margins.top = 4;
    margins.bottom = 4;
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
    cell.textLabel.font = LCScaledFont(16, UIFontWeightRegular);
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.font = LCScaledFont(13, UIFontWeightRegular);
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.imageView.image = nil; // callers that want an icon set it below
    // Separator aligns with the text column (margin + 29pt
    // icon tile + 12pt gap), iOS Settings style.
    cell.separatorInset = UIEdgeInsetsMake(0, kCellMargin + 29 + 12, 0, 0);
}
/// Icon tile image for a Settings row: 29x29 rounded square
/// (cornerRadius 7 continuous) in the row's system color with
/// a white glyph, rendered into the image itself so the
/// stock cell layout and reuse pool need no extra views or
/// constraints. Light/dark variants ride in one image asset
/// so the tile color follows the trait collection.
static UIImage *LCSettingsIconTile(NSString *symbol, UIColor *tint) {
    static NSMutableDictionary<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
    });
    NSString *key = [NSString stringWithFormat:@"%@|%@",
                     symbol, tint];
    UIImage *cached = cache[key];
    if (cached) return cached;
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration
            configurationWithPointSize:15
                                weight:UIImageSymbolWeightSemibold];
    UIImage *glyph = [[UIImage systemImageNamed:symbol
                              withConfiguration:config]
        imageWithTintColor:[UIColor whiteColor]
             renderingMode:UIImageRenderingModeAlwaysOriginal];
    if (!glyph) return nil;
    UIImageAsset *asset = [[UIImageAsset alloc] init];
    for (NSNumber *styleNumber in
         @[ @(UIUserInterfaceStyleLight),
            @(UIUserInterfaceStyleDark) ]) {
        UITraitCollection *traits = [UITraitCollection
            traitCollectionWithUserInterfaceStyle:
                (UIUserInterfaceStyle)styleNumber.integerValue];
        UIColor *fill = [tint resolvedColorWithTraitCollection:traits];
        // Fill is pre-resolved for the trait above, so the
        // renderer format needs no trait of its own.
        UIGraphicsImageRendererFormat *format =
            [UIGraphicsImageRendererFormat preferredFormat];
        UIGraphicsImageRenderer *renderer =
            [[UIGraphicsImageRenderer alloc]
                initWithSize:CGSizeMake(29, 29) format:format];
        UIImage *tile = [renderer
            imageWithActions:^(__unused UIGraphicsImageRendererContext *ctx) {
                UIBezierPath *path = [UIBezierPath
                    bezierPathWithRoundedRect:CGRectMake(0, 0, 29, 29)
                                 cornerRadius:7];
                [fill setFill];
                [path fill];
                // Glyph fitted into a 19pt box, centered;
                // wide symbols shrink instead of clipping.
                CGSize size = glyph.size;
                CGFloat scale = MIN(19.0 / MAX(size.width, 1),
                                    19.0 / MAX(size.height, 1));
                scale = MIN(scale, 1.0);
                CGSize fitted = CGSizeMake(size.width * scale,
                                           size.height * scale);
                [glyph drawInRect:CGRectMake(
                    (29 - fitted.width) / 2,
                    (29 - fitted.height) / 2,
                    fitted.width, fitted.height)];
            }];
        [asset registerImage:tile withTraitCollection:traits];
    }
    UIImage *image = [asset imageWithTraitCollection:
        [UITraitCollection currentTraitCollection]];
    cache[key] = image;
    return image;
}
/// Leading icon tile for a Settings row. Call after
/// styleSettingsCell:.
- (void)setSettingsRowIcon:(UITableViewCell *)cell symbol:(NSString *)symbol tint:(UIColor *)tint {
    cell.imageView.image =
        LCSettingsIconTile(symbol, tint ?: [UIColor systemBlueColor]);
    cell.imageView.contentMode = UIViewContentModeCenter;
    cell.imageView.tintColor = nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)displayIndexPath {
    NSIndexPath *indexPath = [self settingsLogicalIndexPath:displayIndexPath];
    if (indexPath.section == 0 && indexPath.row == 1) {
        // 1.5.16 (item 9): how long a source's cache counts as fresh
        // before it is re-fetched. One row, four choices.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"refreshinterval"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"refreshinterval"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"clock.arrow.2.circlepath" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Refresh Interval");
        cell.detailTextLabel.text = [self refreshIntervalLabel];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 0 && indexPath.row == 4) {
        // Fallback source: a failed app download retries the same
        // bundle ID + version from another configured source.
        // Default ON (see LCUpdaterFallbackPolicy).
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"fallbacksource"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"fallbacksource"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"arrow.left.arrow.right" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Fallback Source");
        UISwitch *toggle = [[UISwitch alloc] init];
        toggle.on = LCUpdaterFallbackSourceEnabled();
        toggle.accessibilityLabel = LCLocalized(@"Fallback Source");
        [toggle addTarget:self action:@selector(fallbackSourceToggled:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 0 && indexPath.row >= 2) {
        BOOL isCopy = indexPath.row == 2;
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:isCopy ? @"srccopy" : @"srcimport"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:isCopy ? @"srccopy" : @"srcimport"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell
                          symbol:isCopy ? @"doc.on.clipboard" : @"clipboard"
                            tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(isCopy ? @"Copy Sources" : @"Import Sources");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sources"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"sources"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"tray.full" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Manage");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        NSUInteger jsonCount = [[LCUpdaterService sharedService] jsonSourceURLs].count;
        NSUInteger repoCount = [[LCUpdaterService sharedService] gitHubRepos].count;
        cell.detailTextLabel.text = LCLocalizedFormat(@"JSON: %lu · GitHub: %lu",
                                                      (unsigned long)jsonCount,
                                                      (unsigned long)repoCount);
        return cell;
    }
    if (indexPath.section == 1) {
        LCUpdaterSelfUpdateInfo *sectionInfo = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        NSInteger betaRow = (sectionInfo.isNewer && sectionInfo.notes.length) ? 1 : 0;
        if (indexPath.row == betaRow) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"beta"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"beta"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"testtube.2" tint:[UIColor systemOrangeColor]];
            cell.textLabel.text = LCLocalized(@"Beta");
            UISwitch *toggle = [[UISwitch alloc] init];
            toggle.on = LCUpdaterBetaChannelEnabled();
            toggle.accessibilityLabel = LCLocalized(@"Beta");
            [toggle addTarget:self action:@selector(betaChannelToggled:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        // Row 0 (only when a newer version has notes): full release notes.
        // The Current Version row and the Install row moved into the
        // header card (1.5.0); the install pill no longer sits in a cell.
        // The repo row is gone in 1.5.1: the repo is fixed to the default
        // and is not displayed or editable.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"notes"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"notes"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"doc.text" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Release Notes");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 2) {
        // 1.5.9: GitHub Access redesigned after dompling/LC-SS-widget-export
        // (LCFloatingMenu GitHub page; AGPL — approach only, no code copied).
        // The inline Token input row is gone: three versions of alignment
        // fixes (1.5.7 icon, 1.5.8 imageView, 1.5.9 constants) could not
        // make a secure field + eye + label sit right in a table cell, so
        // the Token is never shown in the table any more. Status is
        // read-only text; editing happens in one alert (see
        // editGitHubCredentials). The token is Keychain-backed
        // (LCUpdaterTokenStore; a legacy UserDefaults token migrates on
        // first read, UserDefaults stays the fallback), the account is
        // a UserDefaults key (LCAppUpdaterGitHubAccount).
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghaccount"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ghaccount"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"person" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Account");
            NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
            cell.detailTextLabel.text = account.length ? account : LCLocalized(@"Not configured");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghtoken"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ghtoken"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"lock" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Token");
            BOOL hasToken = [[LCUpdaterService sharedService] gitHubToken].length > 0;
            BOOL tokenFallback = hasToken && LCUpdaterGitHubTokenStoredInFallback();
            cell.detailTextLabel.text = tokenFallback
                ? LCLocalized(@"Saved (not in Keychain)")
                : (hasToken ? LCLocalized(@"Saved") : LCLocalized(@"Not configured"));
            cell.detailTextLabel.textColor = tokenFallback
                ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 2) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghedit"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ghedit"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"pencil" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Edit");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            return cell;
        }
        if (indexPath.row == 3) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghverify"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ghverify"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"checkmark.shield" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = _verifyingGitHub ? LCLocalized(@"Verifying connection…") : LCLocalized(@"Verify");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            // 1.5.6: no explanatory subtitle — the title is the action, and
            // the verify result (when there is one) is the subtitle. The
            // full Token explanation lives on the "About Tokens" row.
            cell.detailTextLabel.text = _githubVerifyMessage.length ? _githubVerifyMessage : nil;
            cell.selectionStyle = _verifyingGitHub ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
            return cell;
        }
        if (indexPath.row == 4) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghclear"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ghclear"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"trash" tint:[UIColor systemRedColor]];
            cell.textLabel.text = LCLocalized(@"Clear");
            cell.textLabel.textColor = [UIColor systemRedColor];
            cell.textLabel.textAlignment = NSTextAlignmentNatural;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tokinfo"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"tokinfo"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"info.circle" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"About Tokens");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 3) {
        // 1.5.17: Downloads — open the Downloads page, or pick how many
        // archived IPAs to keep per app (0-3 since 1.5.18, default 2). Both rows are
        // functional, not display-only.
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"downloads"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"downloads"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.down.circle" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Download Manager");
            cell.detailTextLabel.text = LCUpdaterDownloadsCompactSummary();
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if (indexPath.row == 2) {
            // Multi-thread range download for large IPAs (default
            // ON; servers that reject ranges fall back to the
            // single connection automatically).
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"multithread"];
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"multithread"];
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.triangle.branch" tint:[UIColor systemBlueColor]];
            cell.textLabel.text = LCLocalized(@"Multi-Thread Download");
            UISwitch *toggle = [[UISwitch alloc] init];
            toggle.on = LCUpdaterMultiThreadDownloadEnabled();
            toggle.accessibilityLabel = LCLocalized(@"Multi-Thread Download");
            [toggle addTarget:self action:@selector(multiThreadDownloadToggled:)
             forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"archivekeep"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"archivekeep"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"tray.and.arrow.down" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Keep IPAs");
        NSUInteger keep = LCUpdaterAppArchiveKeepCount();
        cell.detailTextLabel.text = keep == 0
            ? LCLocalized(@"Delete All")
            : [NSString stringWithFormat:@"%lu", (unsigned long)keep];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 13) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"entrymode"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"entrymode"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"arrow.down.circle.fill" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Entry Mode");
        NSString *entryLabel =
            LCUpdaterEntryModeLabel(LCUpdaterEntryModeGet());
        if ([[LCUpdaterUI sharedUI] entryFallbackActive]) {
            entryLabel = [NSString stringWithFormat:@"%@ (%@)",
                entryLabel, LCLocalized(@"Fallback")];
            cell.detailTextLabel.textColor =
                [UIColor systemOrangeColor];
        }
        cell.detailTextLabel.text = entryLabel;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 10) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"translation"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"translation"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"character.book.closed" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Translation");
        cell.detailTextLabel.text = !LCUpdaterTranslationEnabled()
            ? LCLocalized(@"Off")
            : (LCUpdaterTranslationAPIKeyRead()
                   ? (LCUpdaterTranslationModel()
                          ?: LCLocalized(@"Not configured"))
                   : (LCUpdaterTranslationAPIKeyHasStored()
                          ? LCLocalized(
                                @"Saved for a different API address")
                          : LCLocalized(@"Not configured")));
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 11) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"language"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"language"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"globe" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Language");
        NSString *override = [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey];
        cell.detailTextLabel.text = !override.length
            ? LCLocalized(@"System")
            : ([override.lowercaseString hasPrefix:@"en"]
                ? @"English" : @"中文");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 14) {
        // Cloud Sync (#35): status detail mirrors the sync page —
        // Off, last sync time, or Failed.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cloudsync"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"cloudsync"];
        }
        [self styleSettingsCell:cell];
        LCUpdaterGistSync *sync = [LCUpdaterGistSync sharedSync];
        BOOL syncFailed = sync.enabled && sync.lastErrorText.length > 0;
        [self setSettingsRowIcon:cell symbol:@"icloud" tint:syncFailed ? [UIColor systemRedColor] : [UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Cloud Sync");
        cell.detailTextLabel.text = !sync.enabled
            ? LCLocalized(@"Off")
            : (syncFailed ? LCLocalized(@"Failed")
                : (sync.lastSyncDate ? LCFormatDateTime(sync.lastSyncDate)
                                     : LCLocalized(@"On")));
        if (syncFailed) {
            cell.detailTextLabel.textColor = [UIColor systemRedColor];
        }
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 5) {
        // 1.5.6: no subtitles — the row titles are the actions. Tapping a
        // row shows a short explanation alert first, then the file picker
        // (see confirmExportConfigBackup / confirmImportConfigBackup).
        BOOL isBackup = (indexPath.row == 0);
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:isBackup ? @"cfgbackup" : @"cfgrestore"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:isBackup ? @"cfgbackup" : @"cfgrestore"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:isBackup ? @"square.and.arrow.up" : @"square.and.arrow.down" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(isBackup ? @"Back Up" : @"Restore");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        return cell;
    }
    if (indexPath.section == 7) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"notify"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"notify"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"bell.badge" tint:[UIColor systemOrangeColor]];
        cell.textLabel.text = LCLocalized(@"Update Alerts");
        BOOL notifyEnabled = LCUpdaterNotifyUpdatesEnabled();
        BOOL notifyUnauthorized = notifyEnabled &&
            _notifyAuthorizationKnown && !_notifyAuthorized;
        cell.detailTextLabel.text = notifyUnauthorized
            ? LCLocalized(@"Notifications Are Off") : nil;
        UISwitch *toggle = [[UISwitch alloc] init];
        // ON-but-unauthorized shows OFF: turning it on re-requests
        // permission instead of silently staying enabled-but-dead.
        toggle.on = notifyEnabled && !notifyUnauthorized;
        toggle.accessibilityLabel = LCLocalized(@"Update Alerts");
        [toggle addTarget:self action:@selector(notifyUpdatesToggled:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 12) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"followed"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"followed"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"star.fill" tint:[UIColor systemYellowColor]];
        cell.textLabel.text = LCLocalized(@"Followed Apps");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)[[LCUpdaterService sharedService] followedApps].count];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 8) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ignored"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ignored"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"bell.slash" tint:[UIColor systemOrangeColor]];
        cell.textLabel.text = LCLocalized(@"Ignored Apps");
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu", (unsigned long)[[LCUpdaterService sharedService] ignoredApps].count];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 9) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"autocheck"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"autocheck"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"timer" tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(@"Check Interval");
        cell.detailTextLabel.text = [self autoCheckIntervalLabel:LCUpdaterAutoCheckInterval()];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 6) {
        // Row 0: diagnostics log viewer (1.5.16). Row 1: one-tap
        // sanitized diagnostics bundle export, preview first.
        // Row 2: storage cleanup page (sizes by category).
        BOOL isLog = (indexPath.row == 0);
        BOOL isStorage = (indexPath.row == 2);
        NSString *identifier = isLog ? @"log"
            : (isStorage ? @"storage" : @"diagnostics");
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell
                          symbol:isLog ? @"doc.text.magnifyingglass"
                              : (isStorage ? @"internaldrive" : @"stethoscope")
                            tint:[UIColor systemBlueColor]];
        cell.textLabel.text = LCLocalized(isLog ? @"View Log"
            : (isStorage ? @"Storage" : @"Export Diagnostics"));
        cell.textLabel.textColor = [UIColor systemBlueColor];
        cell.accessoryType = (isLog || isStorage)
            ? UITableViewCellAccessoryDisclosureIndicator
            : UITableViewCellAccessoryNone;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"about"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"about"];
    }
    return cell; // unreachable; every section is handled above
}

/// 1.5.16 (item 10): push the log viewer.
- (void)openLogViewer {
    LCUpdaterLogViewController *controller = [[LCUpdaterLogViewController alloc] init];
    [self.navigationController pushViewController:controller animated:YES];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)displayIndexPath {
    [tableView deselectRowAtIndexPath:displayIndexPath animated:YES];
    NSIndexPath *indexPath = [self settingsLogicalIndexPath:displayIndexPath];
    if (indexPath.section == 0 && indexPath.row == 1) {
        [self pickRefreshInterval];
        return;
    }
    if (indexPath.section == 0 && indexPath.row == 2) {
        LCUpdaterCopySourceListToClipboard(self);
        return;
    }
    if (indexPath.section == 0 && indexPath.row == 3) {
        LCUpdaterImportSourcesFromClipboard(self);
        return;
    }
    if (indexPath.section == 0 && indexPath.row == 4) {
        // Fallback Source toggle row: the switch handles it.
        return;
    }
    if (indexPath.section == 0) {
        LCUpdaterOpenSourceManagement(LCUpdaterPluginContainer(self));
        return;
    }
    if (indexPath.section == 3 && indexPath.row == 0) {
        LCUpdaterDownloadsViewController *page = [[LCUpdaterDownloadsViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 3 && indexPath.row == 1) {
        [self pickArchiveKeepCount];
        return;
    }
    if (indexPath.section == 3 && indexPath.row == 2) {
        // Multi-thread toggle row: the switch handles it.
        return;
    }
    if (indexPath.section == 13) {
        [self pickEntryMode];
        return;
    }
    if (indexPath.section == 11) {
        [self pickLanguage];
        return;
    }
    if (indexPath.section == 10) {
        LCUpdaterTranslationSettingsViewController *page =
            [[LCUpdaterTranslationSettingsViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 14) {
        LCUpdaterSyncViewController *page =
            [[LCUpdaterSyncViewController alloc] init];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 6 && indexPath.row == 0) {
        [self openLogViewer];
        return;
    }
    if (indexPath.section == 6 && indexPath.row == 1) {
        [self confirmExportDiagnostics];
        return;
    }
    if (indexPath.section == 6 && indexPath.row == 2) {
        LCUpdaterStorageViewController *page =
            [[LCUpdaterStorageViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 12) {
        LCUpdaterFollowedAppsViewController *page =
            [[LCUpdaterFollowedAppsViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 8) {
        LCUpdaterIgnoredAppsViewController *page =
            [[LCUpdaterIgnoredAppsViewController alloc]
                initWithStyle:UITableViewStyleInsetGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 0) {
        LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        if (info.isNewer && info.notes.length) {
            LCUpdaterPresentFullNotes(self, LCLocalizedFormat(@"Release Notes · %@", info.version ?: @""), info.notes, YES);
        }
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 2) {
        [self editGitHubCredentials];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 3 && !_verifyingGitHub) {
        [self verifyGitHubConnection];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 4) {
        [self clearGitHubCredentials];
        return;
    }
    if (indexPath.section == 2 && indexPath.row == 5) {
        // 1.5.1: the full Token explanation moved off the footer onto
        // this detail page; the footer stays one short line.
        // 1.5.9: + the account sentence — the account is optional and only
        // used to check that the token belongs to the expected user.
        LCUpdaterPresentFullNotes(self, LCLocalized(@"About Tokens"),
            LCLocalized(@"Account optional (only checks token owner). No token: GitHub API limited to 60 requests/hour. Private repos return 404 without a token with Contents: Read; use a fine-grained token with minimal permissions. Stored in the Keychain. If the Keychain is unavailable, saving to LiveContainer UserDefaults in plaintext happens only after you confirm it."), NO);
        return;
    }
    if (indexPath.section == 9) {
        [self pickAutoCheckInterval];
        return;
    }
    if (indexPath.section == 5 && indexPath.row == 0) {
        [self confirmExportConfigBackup];
        return;
    }
    if (indexPath.section == 5 && indexPath.row == 1) {
        [self confirmImportConfigBackup];
        return;
    }
}
/// 1.5.16 (item 9): label for the current source-cache TTL.
- (NSString *)refreshIntervalLabel {
    NSTimeInterval ttl = LCUpdaterSourceCacheTTL();
    if (ttl == 1800) {
        return LCLocalized(@"30 minutes");
    }
    if (ttl == 3600) {
        return LCLocalized(@"1 hour");
    }
    if (ttl == 10800) {
        return LCLocalized(@"3 hours");
    }
    if (ttl == 28800) {
        return LCLocalized(@"8 hours");
    }
    if (ttl == 0) {
        return LCLocalized(@"Always refresh");
    }
    return LCLocalized(@"15 minutes");
}
/// 1.5.16 (item 9): four TTL choices in an action sheet. Takes effect on
/// the next check; nothing already cached is thrown away.
- (void)pickRefreshInterval {
    if (self.navigationController.topViewController != self ||
        self.presentedViewController) return;
    NSTimeInterval current = LCUpdaterSourceCacheTTL();
    NSArray<NSNumber *> *values = @[@(900), @(1800), @(3600), @(10800), @(28800), @(0)];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSInteger selected = 0;
    for (NSUInteger i = 0; i < values.count; i++) {
        NSTimeInterval value = values[i].doubleValue;
        [labels addObject:value == 1800 ? LCLocalized(@"30 minutes")
            : value == 3600 ? LCLocalized(@"1 hour")
            : value == 10800 ? LCLocalized(@"3 hours")
            : value == 28800 ? LCLocalized(@"8 hours")
            : value == 0 ? LCLocalized(@"Always refresh")
            : LCLocalized(@"15 minutes")];
        if (value == current) {
            selected = (NSInteger)i;
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"Refresh Interval")
               footer:nil
              options:labels
        selectedIndex:selected
             onSelect:^(NSInteger index) {
                 [[NSUserDefaults standardUserDefaults] setObject:values[(NSUInteger)index]
                                                           forKey:LCUpdaterSourceRefreshIntervalDefaultsKey];
                 [weakSelf.tableView reloadData];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
/// Label for one auto-check interval choice.
- (NSString *)autoCheckIntervalLabel:(NSTimeInterval)interval {
    if (interval == LCUpdaterAutoCheckManualInterval) {
        return LCLocalized(@"Manual only");
    }
    if (interval == 3 * 60 * 60) {
        return LCLocalized(@"3 hours");
    }
    if (interval == 6 * 60 * 60) {
        return LCLocalized(@"6 hours");
    }
    if (interval == 12 * 60 * 60) {
        return LCLocalized(@"12 hours");
    }
    if (interval == 24 * 60 * 60) {
        return LCLocalized(@"24 hours");
    }
    return LCLocalized(@"1 hour");
}
/// Auto-check interval: 1/3/6/12/24 hours or manual only. Throttles
/// every background/badge check leg (app sources, plugin self-update,
/// managed tweaks); manual checks are never gated. Shortening the
/// interval can make a check due right away, so kick the legs once —
/// each still applies its own gate, and manual kicks nothing.
- (void)pickAutoCheckInterval {
    if (self.navigationController.topViewController != self ||
        self.presentedViewController) return;
    NSTimeInterval current = LCUpdaterAutoCheckInterval();
    NSArray<NSNumber *> *values = LCUpdaterAutoCheckIntervalChoices();
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSInteger selected = 0;
    for (NSUInteger i = 0; i < values.count; i++) {
        NSTimeInterval value = values[i].doubleValue;
        [labels addObject:[self autoCheckIntervalLabel:value]];
        if (value == current) {
            selected = (NSInteger)i;
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"Check Interval")
               footer:nil
              options:labels
        selectedIndex:selected
             onSelect:^(NSInteger index) {
                 LCUpdaterSetAutoCheckInterval(values[(NSUInteger)index].doubleValue);
                 [weakSelf.tableView reloadData];
                 [[LCUpdaterCore sharedCore] refreshInBackgroundAfterIntervalChange];
                 [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO completion:nil];
                 [[LCUpdaterTweakManager sharedManager] checkAllTweakUpdatesInBackgroundIfNeeded];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
/// 1.5.17: how many archived IPAs to keep per app (0-3 since 1.5.18, default 2).
/// Takes effect at once: lowering it prunes the extras right away.
/// The 2 GB global cap still applies on top.
- (void)pickArchiveKeepCount {
    if (self.navigationController.topViewController != self ||
        self.presentedViewController) return;
    NSUInteger current = LCUpdaterAppArchiveKeepCount();
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    for (NSUInteger value = 0; value <= 3; value++) {
        [labels addObject:value == 0
            ? LCLocalized(@"0 (delete all, installed or not)")
            : [NSString stringWithFormat:@"%lu", (unsigned long)value]];
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"Keep IPAs")
               footer:nil
              options:labels
        selectedIndex:(NSInteger)MIN(current, 3)
             onSelect:^(NSInteger index) {
                 NSUserDefaults *defaults =
                     [NSUserDefaults standardUserDefaults];
                 [defaults setObject:@(index)
                              forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
                 [[LCUpdaterAppDownloadManager sharedManager] pruneArchivesNow];
                 [weakSelf.tableView reloadData];
             }];
    [self.navigationController pushViewController:choice animated:YES];
}
- (void)pickLanguage {
    NSArray<NSString *> *options = @[LCLocalized(@"System"), @"English", @"中文"];
    NSString *override = [[NSUserDefaults standardUserDefaults]
        stringForKey:LCUpdaterLanguageDefaultsKey];
    NSInteger current = !override.length ? 0
        : ([override.lowercaseString hasPrefix:@"en"] ? 1 : 2);
    __weak typeof(self) weakSelf = self;
    LCUpdaterPushChoiceSelected(self, LCLocalized(@"Language"),
        options, current, ^(NSInteger index) {
        if (index == current) {
            return; // reselect: no rebuild
        }
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if (index == 0) {
            [defaults removeObjectForKey:LCUpdaterLanguageDefaultsKey];
        } else {
            [defaults setObject:index == 1 ? @"en" : @"zh-CN"
                         forKey:LCUpdaterLanguageDefaultsKey];
        }
        // In-memory state outlives the rebuilt UI: re-render its
        // frozen error strings in the new language first.
        [[LCUpdaterService sharedService] relocalizeSnapshotErrorMessages];
        [[LCUpdaterAppDownloadManager sharedManager]
            relocalizeDownloadErrorMessages];
        // Rebuild the manager so every tab/page re-renders in the
        // chosen language (translation target follows it too).
        [[LCUpdaterUI sharedUI]
            rebuildManagerForLanguageFromController:weakSelf];
    });
}

- (void)pickEntryMode {
    if (self.navigationController.topViewController != self ||
        self.presentedViewController) return;
    LCUpdaterEntryMode current = LCUpdaterEntryModeGet();
    NSArray<NSNumber *> *modes = @[
        @(LCUpdaterEntryModeSourcesOverlay),
        @(LCUpdaterEntryModeSourcesOverlayHideTweaks)
    ];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSInteger selected = 0;
    for (NSUInteger i = 0; i < modes.count; i++) {
        LCUpdaterEntryMode mode =
            (LCUpdaterEntryMode)modes[i].integerValue;
        [labels addObject:LCUpdaterEntryModeLabel(mode)];
        if (mode == current) {
            selected = (NSInteger)i;
        }
    }
    __weak typeof(self) weakSelf = self;
    LCUpdaterChoiceViewController *choice =
        [[LCUpdaterChoiceViewController alloc]
            initWithTitle:LCLocalized(@"Entry Mode")
                   footer:nil
                  options:labels
            selectedIndex:selected
                 onSelect:^(NSInteger index) {
                     LCUpdaterEntryModeSet(
                         (LCUpdaterEntryMode)
                             modes[(NSUInteger)index].integerValue);
                     // Fresh attempt: forget the strip
                     // circuit-breaker latch.
                     [[LCUpdaterUI sharedUI]
                         resetNativeTabCircuitBreaker];
                     LCUpdaterLightHaptic();
                     [weakSelf.tableView reloadData];
                     // Deferred: switching overlay variant from
                     // inside it removes this very page.
                     dispatch_async(dispatch_get_main_queue(), ^{
                         [[LCUpdaterUI sharedUI]
                             reloadOverlayPreference];
                     });
                 }];
    [self.navigationController pushViewController:choice
                                         animated:YES];
}
- (void)installPluginUpdate {
    LCUpdaterPresentPluginUpdate(self);
}
- (void)notifyUpdatesToggled:(UISwitch *)toggle {
    LCUpdaterLightHaptic();
    if (!toggle.on) {
        LCUpdaterSetNotifyUpdatesEnabled(NO);
        return;
    }
    // Permission is requested only here, when the user turns the
    // toggle on — never from a background check or config restore.
    toggle.enabled = NO;
    __weak typeof(self) weakSelf = self;
    LCUpdaterRequestUpdateNotificationPermission(^(BOOL granted) {
        if (!granted) {
            LCUpdaterSetNotifyUpdatesEnabled(NO);
            LCUpdaterTokenViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_notifyAuthorizationKnown = YES;
            controller->_notifyAuthorized = NO;
            [controller.tableView reloadData];
            LCUpdaterNotifyHaptic(NO);
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Notifications Are Off")
                message:LCLocalized(@"Allow notifications for LiveContainer in system Settings to receive update alerts.")
                preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(controller, alert);
            return;
        }
        // Granted authorization with every presentation surface
        // off (banner, Notification Center and lock screen all
        // disabled) still cannot show an alert: recheck
        // presentability before leaving the toggle ON, or it
        // sits dead-ON while nothing can ever appear. The
        // denied card is the honest result, like a refusal.
        LCUpdaterUpdateNotificationAuthorization(
            ^(BOOL presentable, BOOL determined) {
            (void)determined;
            LCUpdaterSetNotifyUpdatesEnabled(presentable);
            if (presentable) {
                // Enabling evaluates the current update set now
                // instead of waiting for the next background wave.
                LCUpdaterEvaluateUpdateNotification();
            }
            LCUpdaterTokenViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_notifyAuthorizationKnown = YES;
            controller->_notifyAuthorized = presentable;
            [controller.tableView reloadData];
            if (!presentable) {
                LCUpdaterNotifyHaptic(NO);
                UIAlertController *alert = [UIAlertController
                    alertControllerWithTitle:LCLocalized(@"Notifications Are Off")
                    message:LCLocalized(@"Allow notifications for LiveContainer in system Settings to receive update alerts.")
                    preferredStyle:UIAlertControllerStyleAlert];
                [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                    style:UIAlertActionStyleDefault handler:nil]];
                LCUpdaterPresentResult(controller, alert);
            }
        });
    });
}
- (void)fallbackSourceToggled:(UISwitch *)toggle {
    LCUpdaterSetFallbackSourceEnabled(toggle.on);
    LCUpdaterLightHaptic();
}
- (void)multiThreadDownloadToggled:(UISwitch *)toggle {
    LCUpdaterSetMultiThreadDownloadEnabled(toggle.on);
    LCUpdaterLightHaptic();
}
- (void)betaChannelToggled:(UISwitch *)toggle {
    [[NSUserDefaults standardUserDefaults] setBool:toggle.on
                                            forKey:LCUpdaterBetaChannelDefaultsKey];
    LCUpdaterLightHaptic();
    // Re-check immediately so the offered build matches the channel.
    // Mid-check toggles queue one follow-up check instead of letting
    // the in-flight (old-channel) result present.
    if (!_checkingUpdate) {
        [self checkPluginUpdate];
    }
    // Mid-check: the updater discards the old-channel result and
    // re-runs itself; this completion then carries the new result.
}
- (void)checkPluginUpdate {
    _checkingUpdate = YES;
    _statusMessage = LCLocalized(@"Checking for Updates…");
    [self refreshHeaderCard];
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:YES completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_checkingUpdate = NO;
        if (error) {
            controller->_lastCheckFailed = YES;
            LCUpdaterNotifyHaptic(NO);
            controller->_statusMessage = LCUpdaterLocalizedErrorMessage(error);
            [controller refreshHeaderCard];
            [controller.tableView reloadData];
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Update Check Failed")
                                                                           message:LCUpdaterLocalizedErrorMessage(error)
                                                                    preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(controller, alert);
            return;
        }
        controller->_lastCheckFailed = NO;
        if (info.isNewer) {
            LCUpdaterNotifyHaptic(YES);
            controller->_statusMessage = info.isPrerelease
                ? LCLocalizedFormat(@"Beta %@ available.", info.version)
                : LCLocalizedFormat(@"Version %@ is available.", info.version);
            [controller refreshHeaderCard];
            [controller.tableView reloadData];
            LCUpdaterPresentPluginUpdate(controller);
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        controller->_statusMessage = LCLocalizedFormat(@"Version %@ is up to date.", LCUpdaterVersion);
        [controller refreshHeaderCard];
        [controller.tableView reloadData];
    }];
}
/// Diagnostics bundle: preview what is included first (card sheet,
/// Export/Cancel), then share a sanitized .txt. Redaction itself is
/// LCUpdaterDiagnosticsPolicy — host-only source URLs, whitelist
/// settings scrubbed recursively, log scrubbed for credential
/// shapes, and the exact saved token / translation key / UDID
/// removed verbatim. Those values are read here for removal only;
/// they never enter the bundle.
- (void)confirmExportDiagnostics {
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Export Diagnostics")
                         message:LCLocalized(@"Includes:\n• Plugin, iOS and LiveContainer versions\n• Settings (whitelisted)\n• Sources (hosts only; GitHub owner/repo)\n• Counts of sources, apps, tweaks and downloads\n• Recent log (last 300 lines)\n\nNever includes tokens, API keys, UDID or unlock codes.")
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel")
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    __weak typeof(self) weakSelf = self;
    UIAlertAction *export = [UIAlertAction
        actionWithTitle:LCLocalized(@"Export")
                  style:UIAlertActionStyleDefault
                handler:^(__unused UIAlertAction *action) {
                    [weakSelf exportDiagnostics];
                }];
    [alert addAction:export];
    alert.preferredAction = export;
    LCUpdaterPresentResult(self, alert);
}
- (void)exportDiagnostics {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSArray<NSURL *> *jsonURLs = [service jsonSourceURLs];
    NSArray<LCGitHubRepo *> *repos = [service gitHubRepos];
    NSMutableArray<NSString *> *sources = [NSMutableArray array];
    for (NSURL *url in jsonURLs) {
        if (url.absoluteString.length) {
            [sources addObject:url.absoluteString];
        }
    }
    for (LCGitHubRepo *repo in repos) {
        if (repo.fullName.length) {
            [sources addObject:
                [@"github.com/" stringByAppendingString:repo.fullName]];
        }
    }
    // Settings: the config-backup whitelist, raw values; the policy
    // filters by class, drops credential-looking keys and scrubs
    // every value (source URLs become host-only there).
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary<NSString *, Class> *whitelist = LCConfigBackupWhitelist();
    NSMutableDictionary *rawSettings = [NSMutableDictionary dictionary];
    (void)[service ignoredApps]; // migrate legacy ignores first
    LCUpdaterEntryModeMigrateIfNeeded();
    for (NSString *key in whitelist) {
        if ([key isEqualToString:LCUpdaterLegacyIgnoredVersionsDefaultsKey]) {
            continue;
        }
        id value = [defaults objectForKey:key];
        if (value) {
            rawSettings[key] = value;
        }
    }
    NSArray<NSString *> *secrets =
        LCUpdaterDiagnosticsExactSecrets();
    NSDictionary *settings =
        LCUpdaterDiagnosticsSanitizedSettingsWithSecrets(
            rawSettings, whitelist, secrets);
    LCUpdaterSnapshot *snapshot = service.latestSnapshot;
    NSUInteger appCount = snapshot
        ? snapshot.installedApps.count
        : [service scanInstalledApps].count;
    LCUpdaterAppDownloadManager *downloads =
        [LCUpdaterAppDownloadManager sharedManager];
    struct utsname systemInfo;
    NSString *deviceModel = uname(&systemInfo) == 0
        ? [NSString stringWithUTF8String:systemInfo.machine] : nil;
    NSDictionary *hostInfo = [NSBundle mainBundle].infoDictionary;
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    NSString *bundle = LCUpdaterDiagnosticsBundleText(@{
        @"pluginVersion": LCUpdaterVersion ?: @"",
        @"exportedAt": [iso stringFromDate:[NSDate date]],
        @"iosVersion": [UIDevice currentDevice].systemVersion ?: @"",
        @"deviceModel": deviceModel ?: @"",
        @"hostBundleIdentifier":
            [NSBundle mainBundle].bundleIdentifier ?: @"",
        @"hostVersion":
            hostInfo[@"CFBundleShortVersionString"] ?: @"",
        @"hostBuild": hostInfo[@"CFBundleVersion"] ?: @"",
        @"counts": @{
            @"sources": @(jsonURLs.count + repos.count),
            @"jsonSources": @(jsonURLs.count),
            @"gitHubSources": @(repos.count),
            @"installedApps": @(appCount),
            @"tweaks": @(LCUpdaterAllTweakItemsOnDisk().count),
            @"downloads": @([downloads allDownloads].count),
            @"archivedIPAs": @([downloads archivedIPAs].count),
        },
        @"sources": sources,
        @"settings": settings,
        @"log": LCUpdaterLogContents(),
        @"secrets": secrets,
    });
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"LCAppUpdater-Diagnostics.txt"];
    NSError *error = nil;
    if (![bundle writeToFile:path
                  atomically:YES
                    encoding:NSUTF8StringEncoding
                       error:&error]) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Export Failed")
                                     message:LCLocalized(@"Could not create the diagnostics file.")
                                     success:NO];
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]]
        applicationActivities:nil];
    // iPad popover anchor: the Export Diagnostics row
    // (Diagnostics section, row 1).
    NSIndexPath *rowPath = [NSIndexPath indexPathForRow:1 inSection:6];
    share.popoverPresentationController.sourceView = self.tableView;
    share.popoverPresentationController.sourceRect =
        [self.tableView rectForRowAtIndexPath:rowPath];
    LCUpdaterPresentFromHost(self, share);
}
/// Config backup (1.5.6): explain first, then pick a file. The old
/// subtitles said the same thing on every visit; now the explanation
/// only appears when the row is tapped, and the file picker follows
/// the Export tap.
- (void)confirmExportConfigBackup {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Back Up")
                                                                   message:LCLocalized(@"Exports sources, tweak update sources, links, ignored apps and followed apps to a JSON file. The token is never included in backups.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    UIAlertAction *export = [UIAlertAction actionWithTitle:LCLocalized(@"Export") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf exportConfigBackup];
    }];
    [alert addAction:export];
    alert.preferredAction = export;
    LCUpdaterPresentFromHost(self, alert);
}
- (void)confirmImportConfigBackup {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Restore")
                                                                   message:LCLocalized(@"Restores sources, tweak update sources, links, ignored apps and followed apps from a backup JSON file. Backups never include the token, so your token stays unchanged.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    UIAlertAction *choose = [UIAlertAction actionWithTitle:LCLocalized(@"Choose File") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        [weakSelf importConfigBackup];
    }];
    [alert addAction:choose];
    alert.preferredAction = choose;
    LCUpdaterPresentFromHost(self, alert);
}
/// Config backup (1.5.1): collect the whitelisted preferences, write a
/// {name, version, exportTime, preferences} JSON document to a temp file,
/// and let the user pick where to save it with the Files picker. Same
/// concept as the backup/restore in LCFloatingMenu (LC-SS-widget-export),
/// implemented from scratch here — no code from that AGPL-3.0 repo.
- (void)exportConfigBackup {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *prefs = [NSMutableDictionary dictionary];
    NSDictionary<NSString *, Class> *allowed = LCConfigBackupWhitelist();
    // Migrate any legacy per-version ignores before collecting, so
    // the backup carries per-app ignores only.
    (void)[[LCUpdaterService sharedService] ignoredApps];
    // Migrate entry mode first so legacy bools collected below
    // already match it.
    LCUpdaterEntryModeMigrateIfNeeded();
    for (NSString *key in allowed) {
        if ([key isEqualToString:LCUpdaterLegacyIgnoredVersionsDefaultsKey]) {
            // Legacy ignores migrated into the per-app store
            // above; the sentinel makes restore clear the
            // target's legacy store instead of re-merging
            // its stale per-version ignores over the backup.
            prefs[key] = [NSNull null];
            continue;
        }
        id value = [defaults objectForKey:key];
        Class expected = allowed[key];
        if (!value && [LCConfigBackupBoolKeys() containsObject:key]) {
            // Materialize defaults: an untouched toggle has no
            // defaults entry, and restore is merge-semantics —
            // without this, restoring a default-OFF backup onto
            // an ON device (or default-ON Fallback/MultiThread
            // onto OFF) silently keeps the device value.
            BOOL defaultOn =
                [key isEqualToString:
                    LCUpdaterFallbackSourceDefaultsKey] ||
                [key isEqualToString:
                    LCUpdaterMultiThreadDownloadDefaultsKey] ||
                [key isEqualToString:
                    LCUpdaterNativeTabDefaultsKey];
            prefs[key] = @(defaultOn);
            continue;
        }
        // Absent (or unexportable) non-bool keys export as an
        // NSNull sentinel: restore removes the target's value
        // instead of merge-keeping it, so a backup taken on a
        // device without e.g. follows/bindings/language really
        // restores that state. Bool keys materialize above.
        // Older builds skip NSNull on restore (class check),
        // degrading to the old merge semantics, never a crash.
        if (!value || ![value isKindOfClass:expected]) {
            prefs[key] = [NSNull null];
            continue;
        }
        if ([LCConfigBackupBoolKeys() containsObject:key]) {
            value = LCUpdaterConfigNormalizedBool(value);
            if (!value) { continue; }
        } else if (expected == [NSNumber class] &&
                   !LCUpdaterConfigNumberIsValid(value)) {
            prefs[key] = [NSNull null];
            continue;
        }
        // NSString/NSNumber are always JSON-safe; containers are checked.
        if (([value isKindOfClass:[NSArray class]] || [value isKindOfClass:[NSDictionary class]]) &&
            ![NSJSONSerialization isValidJSONObject:value]) {
            prefs[key] = [NSNull null];
            continue;
        }
        if ([key isEqualToString:LCUpdaterAppBindingsDefaultsKey]) {
            // Bindings persisted before credential redaction must not
            // leak source-URL credentials into an exported file.
            value = LCUpdaterSanitizedAppBindings(value);
        }
        if ([key isEqualToString:LCUpdaterJSONSourceDefaultsKey]) {
            value = LCUpdaterMergedJSONSourceEntries(value, NULL);
        }
        if ([key isEqualToString:LCUpdaterGitHubReposDefaultsKey]) {
            value = LCUpdaterMergedGitHubRepoEntries(value, NULL);
        }
        if ([key isEqualToString:LCUpdaterFollowedAppsDefaultsKey]) {
            value = LCUpdaterSanitizedFollowedApps(value);
        }
        if ([key isEqualToString:LCUpdaterFollowBaselinesDefaultsKey]) {
            value = LCUpdaterSanitizedFollowBaselines(value);
        }
        prefs[key] = value;
    }
    // Entry mode always materialized (migration included) so
    // restore never falls back to stale legacy bools.
    prefs[LCUpdaterEntryModeDefaultsKey] =
        LCUpdaterEntryModeStoredValue(LCUpdaterEntryModeGet());
    NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
    NSDictionary *doc = @{
        @"name": @"LCAppUpdater",
        @"version": LCUpdaterVersion ?: @"",
        @"exportTime": [iso stringFromDate:[NSDate date]],
        @"preferences": prefs,
    };
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:doc options:NSJSONWritingPrettyPrinted error:&error];
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"LCAppUpdater.json"];
    if (!data || ![data writeToFile:path options:NSDataWritingAtomic error:&error]) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Backup Failed") message:LCLocalized(@"Could not create the backup file.") success:NO];
        return;
    }
    NSURL *fileURL = [NSURL fileURLWithPath:path];
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[fileURL] asCopy:YES];
    _configBackupMode = 1;
    picker.delegate = self;
    LCUpdaterPresentFromHost(self, picker);
}

/// Config restore (1.5.1): pick a .json backup file and apply it.
- (void)importConfigBackup {
    UTType *jsonType = [UTType typeWithFilenameExtension:@"json"];
    if (!jsonType) { jsonType = UTTypeJSON; }
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[jsonType] asCopy:YES];
    _configBackupMode = 2;
    picker.delegate = self;
    LCUpdaterPresentFromHost(self, picker);
}

- (void)restoreConfigFromURL:(NSURL *)url {
    BOOL accessing = [url startAccessingSecurityScopedResource];
    // Reject oversized backups whole, before reading one
    // into memory: a picked file must not force an
    // unbounded read/parse/sanitize/defaults write. The
    // byte cap is checked on the file size first, then
    // again with the parsed collections below
    // (LCUpdaterConfigBackupExceedsCaps).
    NSNumber *fileSize = nil;
    [url getResourceValue:&fileSize
                   forKey:NSURLFileSizeKey error:nil];
    BOOL oversized = fileSize &&
        LCUpdaterConfigBackupExceedsCaps(
            fileSize.unsignedLongLongValue, nil);
    NSData *data = oversized
        ? nil : [NSData dataWithContentsOfURL:url];
    if (accessing) { [url stopAccessingSecurityScopedResource]; }
    if (!data) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Restore Failed") message:LCLocalized(oversized ? @"Not a valid LCAppUpdater backup file" : @"Could not read the backup file.") success:NO];
        return;
    }
    NSError *error = nil;
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&error];
    NSDictionary *doc = [json isKindOfClass:[NSDictionary class]] ? json : nil;
    NSDictionary *prefs = nil;
    if (doc) {
        id inner = doc[@"preferences"];
        // Either the {preferences: {...}} document shape or a bare
        // preferences dictionary is accepted.
        prefs = [inner isKindOfClass:[NSDictionary class]] ? inner : doc;
    }
    if (!prefs ||
        LCUpdaterConfigBackupExceedsCaps(data.length, prefs)) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Restore Failed") message:LCLocalized(@"Not a valid LCAppUpdater backup file") success:NO];
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDictionary<NSString *, Class> *allowed = LCConfigBackupWhitelist();
    NSUInteger restored = 0;
    __block BOOL needsRelaunchNote = NO;
    __block BOOL languageRestored = NO;
    __block BOOL nativeTabRestored = NO;
    NSString *restoredEntryMode = nil;
    __block BOOL archiveKeepChanged = NO;
    // Follows + baselines restore as one reconciled pair, not
    // two independent keys (see LCUpdaterApplyRestoredFollowState).
    // The absent-key sentinel is a distinct reset state, not
    // "not in the backup": nil means keep the device pair,
    // reset means the backup had none and the pair clears.
    NSDictionary *restoredFollows = nil;
    NSDictionary *restoredBaselines = nil;
    BOOL followsReset = NO;
    BOOL baselinesReset = NO;
    // Sources/bindings in the backup make the current snapshot
    // stale for seeding/evaluation until the refresh below.
    __block BOOL sourcesOrBindingsRestored = NO;
    __block BOOL tweakSourcesRestored = NO;
    __block BOOL aliasesRestored = NO;
    // Ignored apps (including the legacy per-version store)
    // and follows/baselines are classification state a
    // snapshot build reads: restoring them must bump the
    // state generation like the in-app ignore/follow
    // mutations do, or an in-flight build (or a
    // single-source merge into the pre-restore snapshot)
    // classified from the old sets could still publish.
    __block BOOL classificationRestored = NO;
    // Side-effect flags shared by the value path and the
    // absent-key (NSNull) path: removing a key must trigger
    // exactly the refreshes writing it would.
    void (^noteRestoredKey)(NSString *) = ^(NSString *key) {
        if ([key isEqualToString:LCUpdaterJSONSourceDefaultsKey] ||
            [key isEqualToString:LCUpdaterGitHubReposDefaultsKey] ||
            [key isEqualToString:LCUpdaterAppBindingsDefaultsKey] ||
            [key isEqualToString:LCUpdaterTweakSourcesDefaultsKey] ||
            // Alias/tombstone stores drive attribution exactly
            // like bindings: restoring them alone must bump the
            // state generation (deferred evaluation below), or
            // classification and the match-claims cache keep
            // attributing from the pre-restore aliases.
            [key isEqualToString:@"LCAppUpdaterInstalledReleaseAliases"] ||
            [key isEqualToString:@"LCAppUpdaterReleaseAliasUnlinked"] ||
            [key isEqualToString:@"LCAppUpdaterDisabledSources"]) {
            sourcesOrBindingsRestored = YES;
        }
        if ([key isEqualToString:LCUpdaterTweakSourcesDefaultsKey]) {
            tweakSourcesRestored = YES;
        }
        if ([key isEqualToString:@"LCAppUpdaterInstalledReleaseAliases"] ||
            [key isEqualToString:@"LCAppUpdaterReleaseAliasUnlinked"]) {
            aliasesRestored = YES;
        }
        if ([key isEqualToString:LCUpdaterIgnoredAppsDefaultsKey] ||
            [key isEqualToString:LCUpdaterLegacyIgnoredVersionsDefaultsKey]) {
            classificationRestored = YES;
        }
        if ([key isEqualToString:LCUpdaterAppArchiveKeepCountDefaultsKey]) {
            archiveKeepChanged = YES;
        }
        if ([key isEqualToString:LCUpdaterLanguageDefaultsKey]) {
            needsRelaunchNote = YES;
            languageRestored = YES;
        }
        if ([key isEqualToString:LCUpdaterNativeTabDefaultsKey] ||
            [key isEqualToString:LCUpdaterReplaceSourcesTabDefaultsKey] ||
            [key isEqualToString:LCUpdaterEntryModeDefaultsKey]) {
            nativeTabRestored = YES;
        }
    };
    for (NSString *key in prefs) {
        Class expected = allowed[key];
        if (!expected) { continue; } // never write arbitrary keys; the token is not whitelisted
        id value = prefs[key];
        if ([value isKindOfClass:[NSNull class]]) {
            // Absent-key sentinel (new backups): the backup
            // device had no value, so remove the target's
            // instead of merge-keeping it. Locked stores
            // remove through their locked entry points;
            // follows/baselines reset as a reconciled pair.
            // Old backups carry no sentinel and keep the old
            // merge semantics for absent keys.
            if ([key isEqualToString:LCUpdaterFollowedAppsDefaultsKey]) {
                followsReset = YES;
                classificationRestored = YES;
                restored++;
                continue;
            }
            if ([key isEqualToString:LCUpdaterFollowBaselinesDefaultsKey]) {
                baselinesReset = YES;
                classificationRestored = YES;
                restored++;
                continue;
            }
            if ([key isEqualToString:LCUpdaterAppBindingsDefaultsKey]) {
                [[LCUpdaterService sharedService]
                    restoreAppBindings:nil];
            } else if ([key isEqualToString:
                            @"LCAppUpdaterInstalledReleaseAliases"] ||
                       [key isEqualToString:
                            @"LCAppUpdaterReleaseAliasUnlinked"]) {
                LCUpdaterRestoreInstalledReleaseAliasStore(key, nil);
            } else {
                [defaults removeObjectForKey:key];
            }
            restored++;
            noteRestoredKey(key);
            continue;
        }
        if (![value isKindOfClass:expected]) { continue; }
        if (expected == [NSNumber class]) {
            if ([LCConfigBackupBoolKeys() containsObject:key]) {
                // Bool toggles (incl. legacy entry bools) normalize to a
                // real BOOL; JSON true/false arrive as CFBoolean,
                // which the numeric validator below would reject.
                // Restoring notify=ON never requests permission
                // here; the evaluator simply stays silent until
                // the user grants it via the Settings toggle.
                value = LCUpdaterConfigNormalizedBool(value);
                if (!value) { continue; }
            } else if (!LCUpdaterConfigNumberIsValid(value)) {
                continue;
            } else if ([key isEqualToString:LCUpdaterAppArchiveKeepCountDefaultsKey]) {
                value = @(LCUpdaterNormalizeAppArchiveKeepCount(value));
            } else if ([key isEqualToString:LCUpdaterSourceRefreshIntervalDefaultsKey]) {
                double interval = [(NSNumber *)value doubleValue];
                if (interval != 0 && interval != 900 && interval != 1800 &&
                    interval != 3600 && interval != 10800 && interval != 28800) {
                    continue;
                }
                value = @(interval);
            } else if ([key isEqualToString:LCUpdaterAutoCheckIntervalDefaultsKey]) {
                double interval = [(NSNumber *)value doubleValue];
                if (![LCUpdaterAutoCheckIntervalChoices() containsObject:@(interval)]) {
                    continue;
                }
                value = @(interval);
            }
        }
        if ([key isEqualToString:LCUpdaterAppBindingsDefaultsKey]) {
            value = LCUpdaterSanitizedAppBindings(value);
        }
        // A backup carrying the same source twice (or two spellings
        // of it) restores as one source.
        if ([key isEqualToString:LCUpdaterJSONSourceDefaultsKey]) {
            value = LCUpdaterMergedJSONSourceEntries(value, NULL);
        }
        if ([key isEqualToString:LCUpdaterGitHubReposDefaultsKey]) {
            value = LCUpdaterMergedGitHubRepoEntries(value, NULL);
        }
        // Followed apps/baselines are collected and applied
        // as a reconciled pair below: writing each key as it
        // comes would leave orphan baselines suppressing
        // restored follows, or restored follows with no
        // baseline alerting for the version already current.
        if ([key isEqualToString:LCUpdaterFollowedAppsDefaultsKey]) {
            restoredFollows = value;
            classificationRestored = YES;
            restored++;
            continue;
        }
        if ([key isEqualToString:LCUpdaterFollowBaselinesDefaultsKey]) {
            restoredBaselines = value;
            classificationRestored = YES;
            restored++;
            continue;
        }
        // Bindings and alias/tombstone stores are written
        // through their locked entry points, never defaults
        // directly: a concurrent save/remove/record racing
        // this restore must not resurrect the pre-restore
        // dictionary (or be overwritten by it mid-flight).
        if ([key isEqualToString:LCUpdaterAppBindingsDefaultsKey]) {
            [[LCUpdaterService sharedService]
                restoreAppBindings:value];
        } else if ([key isEqualToString:
                        @"LCAppUpdaterInstalledReleaseAliases"] ||
                   [key isEqualToString:
                        @"LCAppUpdaterReleaseAliasUnlinked"]) {
            LCUpdaterRestoreInstalledReleaseAliasStore(key, value);
        } else {
            [defaults setObject:value forKey:key];
        }
        restored++;
        if ([key isEqualToString:LCUpdaterEntryModeDefaultsKey]) {
            restoredEntryMode = value;
        }
        noteRestoredKey(key);
    }
    if (restored == 0) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Restore Failed") message:LCLocalized(@"Not a valid LCAppUpdater backup file") success:NO];
        return;
    }
    if (nativeTabRestored) {
        // Entry mode in the backup wins (order-independent).
        // A legacy-only backup has no entry mode, so it
        // resolves to plain Sources Overlay — the legacy
        // bools no longer derive a mode. Either way the
        // legacy keys are re-synced to their locked values.
        // Resolve from the backup itself, never local
        // defaults: a backup without an entry mode must not
        // inherit a mode left on this device.
        LCUpdaterEntryModeSet(LCUpdaterEntryModeFromStoredValue(restoredEntryMode));
    }
    if (aliasesRestored) {
        // Wholesale restore bypasses alias recording (and its
        // per-change post): post once here so alias-generation
        // caches invalidate (the service observer also bumps
        // state generation).
        LCUpdaterPostInstalledReleaseAliasDidChange();
    }
    if (sourcesOrBindingsRestored) {
        // The snapshot still describes the pre-restore
        // sources/bindings: defer baseline seeding and
        // notification evaluation until the refresh below
        // publishes a snapshot built from the restored
        // configuration (missing baselines stay seed-pending
        // meanwhile, and a background wave landing in the
        // window cannot seed or alert from the stale one).
        // The deferral bumps the state generation, which
        // also covers any classification state restored
        // alongside the sources/bindings.
        LCUpdaterDeferUpdateEvaluationUntilRefreshedSnapshot();
    } else if (classificationRestored) {
        // Ignored/follows/baselines only: a plain generation
        // bump, NOT the deferred gate. Sources/bindings are
        // unchanged, so the current snapshot still describes
        // them and baseline seeding plus the evaluation
        // below proceed exactly as before — the snapshot's
        // stamped match.ignored may predate a restored
        // ignored/legacy store, but evaluation recomputes
        // each candidate's ignored flag from the current
        // store, so it cannot alert from the pre-restore
        // set; deferring instead would also defer follow
        // seeding that is still valid from this snapshot.
        // The bump only invalidates an in-flight build /
        // single-source merge classified from the
        // pre-restore ignored or follow sets, forcing it to
        // rebuild instead of publishing over the restored
        // state.
        (void)[[LCUpdaterService sharedService]
            noteRestoredConfiguration];
    }
    // A restored legacy per-version ignore store migrates to
    // per-app ignores now (merged with any restored per-app store).
    (void)[[LCUpdaterService sharedService] ignoredApps];
    // Apply the follows+baselines pair reconciled (orphan
    // baselines dropped, missing baselines seeded from the
    // current source version or remembered for seeding when
    // the source appears) before evaluating or refreshing, so
    // no wave can alert a restored follow for the version
    // that was already current.
    if (restoredFollows || restoredBaselines ||
        followsReset || baselinesReset) {
        LCUpdaterApplyRestoredFollowState(
            followsReset ? @{} : restoredFollows,
            baselinesReset ? @{} : restoredBaselines);
    }
    // Sources, tweak sources and bindings are read from defaults on
    // demand, so they take effect as soon as the snapshot refreshes.
    // Entry mode applies now; language and the saved
    // position apply on next launch. The overlay container is
    // the exception: unless this restore is running inside it,
    // it is replaced now so its title/pages do not stay in the
    // old language.
    if (languageRestored) {
        [[LCUpdaterUI sharedUI]
            invalidateNativeTabContainerForLanguageChangeReplacingSelected:NO];
    }
    if (nativeTabRestored) {
        // A restored entry mode is a fresh attempt, like picking
        // it in Settings: reset the strip breaker from any
        // previous give-up.
        [[LCUpdaterUI sharedUI] resetNativeTabCircuitBreaker];
    }
    // Deferred like the manual pick: applying a restored entry
    // mode from inside the overlay must not tear down this page
    // synchronously before the success alert presents.
    dispatch_async(dispatch_get_main_queue(), ^{
        [[LCUpdaterUI sharedUI] reloadOverlayPreference];
    });
    // Restored tweak sources may re-identify cached check
    // results; a backup carrying the registry (value or
    // absent-key sentinel) also invalidates the persisted
    // last-check result, which describes pre-restore sources.
    if (tweakSourcesRestored) {
        [[LCUpdaterTweakManager sharedManager]
            invalidateRestoredCheckResult];
    } else {
        [[LCUpdaterTweakManager sharedManager]
            pruneStaleUpdateResults];
    }
    if (archiveKeepChanged) {
        [[LCUpdaterAppDownloadManager sharedManager] pruneArchivesNow];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSourcesDidChangeNotification object:nil];
    // A restored notify=ON reflects system authorization in the
    // toggle (re-request on tap when unauthorized); restored
    // follows are their own opt-in. Evaluating now announces
    // pending alerts when already authorized and never prompts
    // from restore.
    [self refreshNotifyAuthorization];
    if (!sourcesOrBindingsRestored) {
        LCUpdaterEvaluateUpdateNotification();
    }
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(__unused LCUpdaterSnapshot *snapshot) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (controller) { [controller.tableView reloadData]; }
        if (sourcesOrBindingsRestored) {
            // Post-refresh snapshot: seed pending baselines and
            // evaluate against the restored configuration.
            LCUpdaterEvaluateUpdateNotification();
        }
    }];
    [self.tableView reloadData];
    NSString *message = LCLocalizedFormat(@"Items restored: %lu.", (unsigned long)restored);
    if (needsRelaunchNote) {
        message = LCUpdaterJoinSentences(message, LCLocalized(@"Language applies the next time the plugin is opened."));
    }
    [self showConfigBackupAlertWithTitle:LCLocalized(@"Config Restored") message:message success:YES];
}

- (void)showConfigBackupAlertWithTitle:(NSString *)title message:(NSString *)message success:(BOOL)success {
    LCUpdaterNotifyHaptic(success);
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                     message:message
                                                              preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    LCUpdaterPresentResult(self, alert);
}

#pragma mark - UIDocumentPickerDelegate (config backup / restore)

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (_configBackupMode == 1) {
        _configBackupMode = 0;
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Config Exported") message:LCLocalized(@"The backup file has been saved.") success:YES];
        return;
    }
    if (_configBackupMode != 2 || urls.count == 0) {
        _configBackupMode = 0;
        return;
    }
    _configBackupMode = 0;
    [self restoreConfigFromURL:urls.firstObject];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    _configBackupMode = 0;
}

/// GitHub Access (1.5.9): edit / verify / clear, after dompling's
/// LCFloatingMenu GitHub page (AGPL — flow only, this code is our own).
/// The token is never shown in the table any more; it lives only in the
/// edit alert's secure field while the user types it.
- (void)showGitHubMessage:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"GitHub Access")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
    // Token verification completes async; queue behind any dialog
    // instead of silently dropping the result.
    LCUpdaterPresentResult(self, alert);
}
- (void)editGitHubCredentials {
    if (self.presentedViewController) { return; }
    NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"GitHub Access Settings")
                                                                   message:LCLocalized(@"The account can be left empty. Leaving the token empty keeps the saved token.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = LCLocalized(@"GitHub account (optional)");
        field.text = account ?: @"";
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = LCLocalized(@"Token (leave empty to keep the saved one)");
        field.secureTextEntry = YES;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.spellCheckingType = UITextSpellCheckingTypeNo;
        field.textContentType = UITextContentTypePassword;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAlert = alert;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Save") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        LCUpdaterTokenViewController *controller = weakSelf;
        UIAlertController *editor = weakAlert;
        if (!controller || !editor) { return; }
        [[LCUpdaterService sharedService] setGitHubAccount:editor.textFields[0].text];
        // An empty token keeps the saved one; only a non-empty value
        // overwrites it. The field is cleared so the token never lingers
        // in the alert.
        NSString *token = editor.textFields[1].text;
        editor.textFields[1].text = @"";
        if (token.length) {
            NSInteger result = [[LCUpdaterService sharedService]
                setGitHubToken:token allowPlaintext:NO];
            if (result == LCUpdaterTokenWriteNeedsPlaintextConsent) {
                // C-12: queued presentation with a visible
                // failure state. The old fire-and-forget present
                // could be silently dropped (busy presenter /
                // no window), leaving the user believing the
                // token was saved when nothing was stored.
                controller->_githubVerifyMessage =
                    LCLocalized(@"Keychain unavailable — token not saved yet.");
                NSDate *askedAt = [NSDate date];
                UIAlertController *consent = [UIAlertController
                    alertControllerWithTitle:LCLocalized(@"Keychain Unavailable")
                    message:LCLocalized(@"The token could not be saved to the Keychain. Save it in LiveContainer's UserDefaults in plaintext instead? Anyone with access to the app data could read it.")
                    preferredStyle:UIAlertControllerStyleAlert];
                [consent addAction:[UIAlertAction
                    actionWithTitle:LCLocalized(@"Don't Save")
                    style:UIAlertActionStyleCancel
                    handler:^(__unused UIAlertAction *a) {
                        controller->_githubVerifyMessage =
                            LCLocalized(@"Token was not saved (Keychain unavailable).");
                        [controller.tableView reloadData];
                    }]];
                [consent addAction:[UIAlertAction
                    actionWithTitle:LCLocalized(@"Save in Plaintext")
                    style:UIAlertActionStyleDestructive
                    handler:^(__unused UIAlertAction *a) {
                        // Queued presentation can surface minutes
                        // later; a stale consent must not overwrite
                        // a token saved in the meantime.
                        if (-[askedAt timeIntervalSinceNow] > 60) {
                            controller->_githubVerifyMessage =
                                LCLocalized(@"Token was not saved (Keychain unavailable).");
                            [controller.tableView reloadData];
                            return;
                        }
                        NSInteger written = [[LCUpdaterService sharedService]
                            setGitHubToken:token allowPlaintext:YES];
                        controller->_githubVerifyMessage =
                            written == LCUpdaterTokenWritePlaintextConsented
                            ? nil
                            : LCLocalized(@"Token was not saved (Keychain unavailable).");
                        [controller.tableView reloadData];
                    }]];
                LCUpdaterPresentResultWithHandlers(controller, consent, nil, ^{
                    controller->_githubVerifyMessage =
                        LCLocalized(@"Token was not saved (Keychain unavailable).");
                    [controller.tableView reloadData];
                });
                controller->_rateLimitText = nil;
                [controller.tableView reloadData];
                return;
            }
        }
        // A changed token invalidates the last verify result and the
        // rate-limit line.
        controller->_githubVerifyMessage = nil;
        controller->_rateLimitText = nil;
        [controller.tableView reloadData];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
- (void)clearGitHubCredentials {
    if (self.presentedViewController) { return; }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Clear GitHub Credentials?")
                                                                   message:LCLocalized(@"This removes the saved account and token. Update checks will then use anonymous access.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Remove") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) { return; }
        [[LCUpdaterService sharedService] setGitHubAccount:nil];
        [[LCUpdaterService sharedService] setGitHubToken:nil allowPlaintext:NO];
        controller->_githubVerifyMessage = nil;
        controller->_rateLimitText = nil;
        [controller.tableView reloadData];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
- (void)verifyGitHubConnection {
    if (_verifyingGitHub || self.presentedViewController) { return; }
    if (![[LCUpdaterService sharedService] gitHubToken].length) {
        NSString *message = LCLocalized(@"Configure a token first, then verify the connection.");
        _githubVerifyMessage = message;
        [self.tableView reloadData];
        [self showGitHubMessage:message];
        return;
    }
    _verifyingGitHub = YES;
    _githubVerifyMessage = nil;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubTokenWithCompletion:^(BOOL valid, NSString *login, NSInteger remaining, NSInteger limit, NSDate *resetDate, NSError *error) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) { return; }
        controller->_verifyingGitHub = NO;
        NSString *message = nil;
        if (error || !valid) {
            LCUpdaterNotifyHaptic(NO);
            message = LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Token is invalid");
        } else if (![login isKindOfClass:NSString.class] || !login.length || login.length > 100) {
            LCUpdaterNotifyHaptic(NO);
            message = LCLocalized(@"GitHub returned incomplete account information. Please try again later.");
        } else {
            NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
            if (account.length && [account caseInsensitiveCompare:login] != NSOrderedSame) {
                LCUpdaterNotifyHaptic(NO);
                message = LCLocalized(@"The token belongs to a different account than the configured one. Check the account or token.");
            } else {
                LCUpdaterNotifyHaptic(YES);
                message = LCLocalizedFormat(@"Connected, current account: %@", login);
            }
        }
        controller->_githubVerifyMessage = message;
        if (remaining >= 0 && limit > 0) {
            NSString *reset = resetDate ? LCFormatDateTime(resetDate) : LCLocalized(@"Unknown");
            controller->_rateLimitText = LCLocalizedFormat(@"GitHub API quota remaining: %ld / %ld, resets %@",
                                                           (long)remaining, (long)limit, reset);
        } else {
            controller->_rateLimitText = nil;
        }
        [controller.tableView reloadData];
        [controller showGitHubMessage:message];
    }];
}
@end

