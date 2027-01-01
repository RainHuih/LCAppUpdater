// LCAppUpdater — Settings / Choice / Translation settings UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"
#import "LCUpdaterSyncPayload.h"

/// Defined in LCUpdaterUIDownloads.m; declared here
/// because LCUpdaterUIInternal.h is out of scope for
/// this change. Move there when next touched.
void LCUpdaterDownloadsRefreshCompactSummary(
    void (^completion)(void));

/// Settings header-card action: 40x40 visual, 44x44 hit.
/// ExpandedHitButton only grows height; this card's
/// neighbours leave room on every side (text gap 10,
/// card margin 16, room inside the card vertically), so
/// growing width by 2pt a side steals nothing. The
/// grouped-capsule buttons keep height-only expansion
/// (0.5pt separators there).
@interface LCUpdaterHeaderActionButton : LCUpdaterExpandedHitButton
@end
@implementation LCUpdaterHeaderActionButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat extraX = MAX(0.0,
        (44.0 - CGRectGetWidth(self.bounds)) / 2.0);
    CGFloat extraY = MAX(0.0,
        (44.0 - CGRectGetHeight(self.bounds)) / 2.0);
    return CGRectContainsPoint(
        CGRectInset(self.bounds, -extraX, -extraY), point);
}
@end

/// Export staging: a per-export UUID directory under the
/// temporary directory, keeping the display file name inside
/// it. Fixed names left the last diagnostics/backup snapshot
/// sitting in tmp until the system reaped it; the UUID
/// directory is removed when the share/picker finishes, and
/// staging directories older than a day (crash, dismissed
/// host) are swept on the next export. Call off-main.
static NSString *LCUpdaterExportStagingFilePath(
    NSString *fileName) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmp = NSTemporaryDirectory();
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-86400];
    for (NSString *name in
         [fm contentsOfDirectoryAtPath:tmp error:nil] ?: @[]) {
        if (![name hasPrefix:@"LCAppUpdater-Export-"]) {
            continue;
        }
        NSString *stale = [tmp stringByAppendingPathComponent:name];
        NSDate *modified = [fm attributesOfItemAtPath:stale
                                                error:nil]
            .fileModificationDate;
        if (modified && [modified compare:cutoff] ==
                            NSOrderedAscending) {
            [fm removeItemAtPath:stale error:nil];
        }
    }
    NSString *dir = [tmp stringByAppendingPathComponent:
        [@"LCAppUpdater-Export-"
            stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (![fm createDirectoryAtPath:dir
       withIntermediateDirectories:NO
                        attributes:nil
                             error:nil]) {
        return nil;
    }
    return [dir stringByAppendingPathComponent:fileName];
}

static void LCUpdaterCleanupExportStagingFile(NSString *path) {
    NSString *dir = path.stringByDeletingLastPathComponent;
    if ([dir.lastPathComponent
            hasPrefix:@"LCAppUpdater-Export-"]) {
        [[NSFileManager defaultManager] removeItemAtPath:dir
                                                   error:nil];
    }
}

/// Switch for a settings row, reused across cell
/// reconfigures instead of allocating a fresh UISwitch on
/// every render (reloadRows on return, reloadData on
/// toggle). `existing` carries a switch captured before a
/// shared-identifier cell reset its accessoryView; nil
/// falls back to the cell's current accessoryView.
static UISwitch *LCSettingsSwitchInCell(UITableViewCell *cell,
                                        UISwitch *existing,
                                        id target, SEL action,
                                        BOOL on, NSString *label) {
    UISwitch *toggle = existing
        ?: ([cell.accessoryView isKindOfClass:[UISwitch class]]
                ? (UISwitch *)cell.accessoryView
                : [[UISwitch alloc] init]);
    LCUpdaterStyleSwitch(toggle);
    // Prototype switch 52x32: scale native 51x31.
    toggle.transform = CGAffineTransformMakeScale(
        52.0 / 51.0, 32.0 / 31.0);
    [toggle removeTarget:nil action:NULL
        forControlEvents:UIControlEventValueChanged];
    [toggle addTarget:target action:action
     forControlEvents:UIControlEventValueChanged];
    toggle.on = on;
    // Reused switch: notifyUpdatesToggled: disables it
    // while permission is requested, and the completion
    // reloadData reconfigures this same switch — without
    // the reset it stayed permanently disabled.
    toggle.enabled = YES;
    toggle.accessibilityLabel = label;
    cell.accessoryView = toggle;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return toggle;
}

/// Disclosure -> 36 round soft chevron at trailing
/// (frame layout, accessoryView system positioned).
static void LCSettingsRoundChevron(UITableViewCell *cell) {
    if (cell.accessoryType !=
            UITableViewCellAccessoryDisclosureIndicator ||
        cell.accessoryView) {
        return;
    }
    UIButton *chevron =
        LCUpdaterMakeRoundActionButtonWithSize(36);
    LCUpdaterStyleRoundActionButton(chevron,
        @"Manage", LCPillStyleNeutral);
    [chevron setImage:[UIImage
        systemImageNamed:@"chevron.right"
        withConfiguration:[UIImageSymbolConfiguration
            configurationWithPointSize:13
                                weight:
                                    UIImageSymbolWeightSemibold]]
            forState:UIControlStateNormal];
    chevron.userInteractionEnabled = NO;
    chevron.translatesAutoresizingMaskIntoConstraints = YES;
    chevron.frame = CGRectMake(0, 0, 36, 36);
    cell.accessoryView = chevron;
    cell.accessoryType = UITableViewCellAccessoryNone;
}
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
- (void)resetSelectionToIndex:(NSInteger)index;
- (instancetype)initWithTitle:(NSString *)title
                       footer:(nullable NSString *)footer
                      options:(NSArray<NSString *> *)options
                selectedIndex:(NSInteger)selectedIndex
                     onSelect:(void (^)(NSInteger index))onSelect;
@end

@interface LCUpdaterAboutTokensViewController : UITableViewController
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
        // Long WhenFree wait (~30s) only while the host is
        // still the visible stack top under a covering card;
        // once the user navigates away, drop instead of
        // suddenly pushing the choice when they return.
        // Short grace covers pop/push transitions. Weak host:
        // the retry must not retain the page by itself.
        BOOL hostLeft = !hostInWindow || !hostIsStackTop;
        if (![visible isKindOfClass:[LCUpdaterChoiceViewController class]] &&
            attempt < maxAttempts &&
            !(hostLeft && attempt >= 3)) {
            __weak UIViewController *weakHost = host;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.3 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                UIViewController *retryHost = weakHost;
                if (!retryHost) {
                    LCLogDebug(@"Choice not presented (host gone): %@",
                                 title);
                    return;
                }
                LCUpdaterPushChoiceAttempt(retryHost, title, options,
                                           selectedIndex, onSelect,
                                           attempt + 1, maxAttempts);
            });
        } else {
            LCLogDebug(@"Choice not presented (host busy): %@", title);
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
    self = [super initWithStyle:UITableViewStyleGrouped];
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
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.tableView.backgroundColor = LCUpdaterPaperColor();
    // Self-sizing rows: GitHub search candidates carry a second
    // score/reason line that a fixed 44pt row would clip.
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    // Two-line candidates run past 44; estimating 44 made
    // the scroll position jump as real heights landed.
    self.tableView.estimatedRowHeight = kLCDensityLargeRow;
    LCApplyCardSectionInset(self.tableView);
    [self applyCancelButton];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // Prototype choice pages (20/32): secondary header
    // kicker/title; modal use has no parent stack, so
    // the installer no-ops there.
    LCUpdaterInstallSecondaryPageHeader(self);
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
    [self resetSelectionToIndex:_initialSelectedIndex];
}
- (void)resetSelectionToIndex:(NSInteger)index {
    // Back to the applied value's checkmark, not blank.
    _selectedIndex = index;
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
    return UIContentSizeCategoryIsAccessibilityCategory(
            self.traitCollection.preferredContentSizeCategory)
        ? UITableViewAutomaticDimension
        : kLCDensityLargeRow;
}
- (void)tableView:(UITableView *)tableView
    willDisplayCell:(UITableViewCell *)cell
    forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    LCSettingsRoundChevron(cell);
}
- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    return kLCDensityLargeRow;
}

// Untitled sections: no default insetGrouped header
// padding (Settings gap mechanism, Hui 2026-12-26).
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 8;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return _footer;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *reuseID = @"LCUpdaterChoiceCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:reuseID];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseID];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    LCUpdaterStyleSettingsCell(cell);
    // Full-large row floor 60: 20+20 margins around the
    // 16pt name; two-line candidates still grow.
    UIEdgeInsets choiceMargins = cell.contentView.layoutMargins;
    choiceMargins.top = 20;
    choiceMargins.bottom = 20;
    cell.contentView.layoutMargins = choiceMargins;
    // No icon tile on choice rows: text sits at the plain
    // 16pt margin, so the separator follows it.
    cell.separatorInset = UIEdgeInsetsMake(0, kCellMargin, 0, 0);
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

#pragma mark - About Tokens

@implementation LCUpdaterAboutTokensViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.title = LCLocalized(@"About Tokens");
    self.tableView.backgroundColor = LCUpdaterPaperColor();
    self.navigationItem.largeTitleDisplayMode =
        UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = kLCDensityLargeRow;
    LCApplyCardSectionInset(self.tableView);
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return 5;
}
// Untitled sections: no default insetGrouped header
// padding (Settings gap mechanism, Hui 2026-12-26).
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 8;
}


- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:@"abouttoken"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
          reuseIdentifier:@"abouttoken"];
    }
    LCUpdaterStyleSettingsCell(cell);
    cell.detailTextLabel.numberOfLines = 0;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    switch (indexPath.row) {
        case 0:
            LCUpdaterSetCellIconTileLight(cell, @"person.crop.circle",
                                     LCUpdaterAccentColor());
            cell.textLabel.text = LCLocalized(@"Account Optional");
            cell.detailTextLabel.text =
                LCLocalized(@"Only checks that the token belongs to "
                             @"the expected user.");
            break;
        case 1:
            LCUpdaterSetCellIconTileLight(cell, @"gauge",
                                     LCUpdaterTileOrangeColor());
            cell.textLabel.text = LCLocalized(@"Rate Limit");
            cell.detailTextLabel.text =
                LCLocalized(@"Without a token, the GitHub API is "
                             @"limited to 60 requests/hour.");
            break;
        case 2:
            LCUpdaterSetCellIconTileLight(cell, @"lock.shield",
                                     LCUpdaterTilePurpleColor());
            cell.textLabel.text = LCLocalized(@"Private Repos");
            cell.detailTextLabel.text =
                LCLocalized(@"Private repos return 404 without a "
                             @"token with Contents: Read. Use a "
                             @"fine-grained token with minimal "
                             @"permissions.");
            break;
        case 3:
            LCUpdaterSetCellIconTileLight(cell, @"key.fill",
                                     LCUpdaterSuccessTextColor());
            cell.textLabel.text = LCLocalized(@"Stored in Keychain");
            cell.detailTextLabel.text =
                LCLocalized(@"The token is stored in the Keychain.");
            break;
        default:
            LCUpdaterSetCellIconTileLight(cell,
                                     @"exclamationmark.triangle",
                                     LCUpdaterDangerColor());
            cell.textLabel.text = LCLocalized(@"Plaintext Fallback");
            cell.detailTextLabel.text =
                LCLocalized(@"If the Keychain is unavailable, saving "
                             @"to LiveContainer UserDefaults in "
                             @"plaintext happens only after you "
                             @"confirm it.");
            break;
    }
    return cell;
}

@end

#pragma mark - Translation settings

@implementation LCUpdaterTranslationSettingsViewController {
    BOOL _fetchingModels;
    // Cached LCUpdaterTranslationAPIKeyStoredState: it
    // probes the Keychain (item-exists) uncached, and
    // cellForRow ran it on every appear reload, including
    // mid-pop-transition. Refreshed off-main; the cell
    // renders cache/placeholder only, never a synchronous
    // Keychain read on first paint.
    NSNumber *_cachedAPIKeyStoredState;
    BOOL _apiKeyStateRefreshInFlight;
    BOOL _apiKeyStateRefreshPending;
    BOOL _translationHasAppeared;
    NSUInteger _translationAppearToken;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.title = LCLocalized(@"Translation");
    self.tableView.backgroundColor = LCUpdaterPaperColor();
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = kLCDensityLargeRow;
    LCApplyCardSectionInset(self.tableView);
    [self refreshAPIKeyStoredStateAsync];
}

/// Mutation points (key save/clear, provider/base
/// change) refresh off-main; the stale cache stays as
/// placeholder until it lands instead of forcing the
/// reload they trigger into a synchronous Keychain read.
- (void)invalidateAPIKeyStoredStateCache {
    [self refreshAPIKeyStoredStateAsync];
}
- (void)refreshAPIKeyStoredStateAsync {
    if (_apiKeyStateRefreshInFlight) {
        _apiKeyStateRefreshPending = YES;
        return;
    }
    _apiKeyStateRefreshInFlight = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSNumber *state =
            @(LCUpdaterTranslationAPIKeyStoredState());
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTranslationSettingsViewController
                *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_apiKeyStateRefreshInFlight = NO;
            BOOL changed =
                ![state isEqual:controller
                                     ->_cachedAPIKeyStoredState];
            controller->_cachedAPIKeyStoredState = state;
            if (changed && controller.isViewLoaded &&
                controller.view.window &&
                (!controller.navigationController ||
                 controller.navigationController
                         .topViewController == controller)) {
                [controller reloadAPIKeyRowDeferred:NO];
            }
            if (controller->_apiKeyStateRefreshPending) {
                controller->_apiKeyStateRefreshPending = NO;
                [controller refreshAPIKeyStoredStateAsync];
            }
        });
    });
}

/// Reload the API Key row after the push/pop transition
/// or scroll settles; the async probe often lands inside
/// the push animation it was warmed for.
- (void)reloadAPIKeyRowDeferred:(BOOL)coordinatorHooked {
    if (!self.isViewLoaded || !self.view.window ||
        (self.navigationController &&
         self.navigationController.topViewController != self)) {
        return;
    }
    id<UIViewControllerTransitionCoordinator> coordinator =
        coordinatorHooked
            ? nil : LCUpdaterHostTransitionCoordinator(self);
    BOOL scrolling = self.tableView.isDragging ||
        self.tableView.isDecelerating ||
        self.tableView.isTracking;
    if (coordinator || scrolling) {
        __weak typeof(self) weakSelf = self;
        if (coordinator) {
            [coordinator animateAlongsideTransition:nil
                completion:^(
                    __unused id<UIViewControllerTransitionCoordinatorContext> context) {
                [weakSelf reloadAPIKeyRowDeferred:YES];
            }];
        } else {
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW,
                              (int64_t)(0.25 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                [weakSelf reloadAPIKeyRowDeferred:coordinatorHooked];
            });
        }
        return;
    }
    NSIndexPath *path = [NSIndexPath indexPathForRow:2 inSection:0];
    if (path.section < [self.tableView numberOfSections] &&
        path.row <
            [self.tableView numberOfRowsInSection:path.section]) {
        [self.tableView reloadRowsAtIndexPaths:@[path]
            withRowAnimation:UITableViewRowAnimationNone];
    }
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    if (!_translationHasAppeared) {
        _translationHasAppeared = YES;
        [self.tableView reloadData];
        return;
    }
    // Return: defer the reload batch until the pop
    // transition completes so cell configuration does
    // not compete with it; a cancelled pop skips it and
    // the next appear reschedules.
    NSUInteger token = ++_translationAppearToken;
    __weak typeof(self) weakSelf = self;
    void (^refresh)(void) = ^{
        LCUpdaterTranslationSettingsViewController
            *controller = weakSelf;
        if (!controller ||
            controller->_translationAppearToken != token ||
            !controller.view.window ||
            (controller.navigationController &&
             controller.navigationController.topViewController !=
                 controller)) {
            return;
        }
        [controller.tableView reloadData];
        [controller refreshAPIKeyStoredStateAsync];
    };
    id<UIViewControllerTransitionCoordinator> coordinator =
        animated ? self.transitionCoordinator : nil;
    if (coordinator) {
        [coordinator animateAlongsideTransition:nil
            completion:^(
                id<UIViewControllerTransitionCoordinatorContext>
                    context) {
                if (!context.isCancelled) {
                    refresh();
                }
            }];
    } else {
        dispatch_async(dispatch_get_main_queue(), refresh);
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}
// Untitled sections: no default insetGrouped header
// padding (Settings gap mechanism, Hui 2026-12-26).
- (UIView *)tableView:(UITableView *)tableView
    viewForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 8;
}


- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 5 : 1;
}

- (void)translationEnabledToggled:(UISwitch *)toggle {
    LCUpdaterSetTranslationEnabled(toggle.on);
    LCUpdaterLightHaptic();
    LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                   LCUpdaterToastStyleSuccess);
    [self.tableView reloadData];
}

- (NSString *)providerDisplayName:(NSString *)provider {
    return LCLocalized(LCUpdaterTranslationProviderDisplayNameKey(provider));
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tr"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1
                                      reuseIdentifier:@"tr"];
        cell.backgroundColor = LCUpdaterPaperColor();
    }
    // Shared style also hides any tile left by reuse (all rows
    // share the @"tr" identifier); each branch sets its tile.
    LCUpdaterStyleSettingsCell(cell);
    cell.detailTextLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    UISwitch *existingSwitch =
        [cell.accessoryView isKindOfClass:[UISwitch class]]
            ? (UISwitch *)cell.accessoryView : nil;
    cell.accessoryView = nil;
    cell.textLabel.textColor = LCUpdaterInkColor();
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    if (indexPath.section == 0 && indexPath.row == 0) {
        // Master switch, default off: while off there is no
        // auto-translation and no Translate entry anywhere,
        // and the provider/key/base/model rows below are
        // disabled (values retained) so a disabled feature
        // cannot fire model fetches or key edits.
        LCUpdaterSetCellIconTileLight(cell, @"character.bubble",
                                 LCUpdaterAccentColor());
        cell.textLabel.text = LCLocalized(@"Enable Translation");
        cell.detailTextLabel.text = nil;
        LCSettingsSwitchInCell(cell, existingSwitch, self,
            @selector(translationEnabledToggled:),
            LCUpdaterTranslationEnabled(),
            LCLocalized(@"Enable Translation"));
    } else if (indexPath.section == 1) {
        LCUpdaterSetCellIconTileLight(cell, @"trash",
                                 LCUpdaterDangerColor());
        cell.textLabel.text = LCLocalized(@"Clear Translation Cache");
        cell.textLabel.textColor = LCUpdaterDangerColor();
        cell.detailTextLabel.text = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else if (indexPath.row == 1) {
        LCUpdaterSetCellIconTileLight(cell, @"building.2",
                                 LCUpdaterAccentColor());
        cell.textLabel.text = LCLocalized(@"Provider");
        cell.detailTextLabel.text =
            [self providerDisplayName:LCUpdaterTranslationProvider()];
    } else if (indexPath.row == 2) {
        LCUpdaterSetCellIconTileLight(cell, @"key.fill",
                                 LCUpdaterTileOrangeColor());
        cell.textLabel.text = @"API Key";
        // A stored-but-unusable key (bound to another origin,
        // or plaintext) must be visible, not "Not configured":
        // it is still on disk and tapping the row offers an
        // explicit clear.
        // Explicit color in every case: the shared @"tr"
        // identifier reuses this cell for other rows, so
        // a warning orange must not survive into a
        // non-warning state (style reset alone is an
        // implicit dependency).
        cell.detailTextLabel.textColor =
            LCUpdaterSecondaryTextColor();
        if (!_cachedAPIKeyStoredState) {
            // Placeholder until the off-main probe lands;
            // it reloads this row on arrival.
            cell.detailTextLabel.text = nil;
        } else switch ((LCUpdaterTranslationStoredKeyState)
                    _cachedAPIKeyStoredState.integerValue) {
            case LCUpdaterTranslationStoredKeyStateUsable:
                cell.detailTextLabel.text = LCLocalized(@"Saved");
                break;
            case LCUpdaterTranslationStoredKeyStateUsablePlaintext:
                cell.detailTextLabel.text =
                    LCLocalized(@"Saved (not in Keychain)");
                cell.detailTextLabel.textColor =
                    LCUpdaterTileOrangeColor();
                break;
            case LCUpdaterTranslationStoredKeyStateOtherOrigin:
                cell.detailTextLabel.text = LCLocalized(
                    @"Saved for a different API address");
                cell.detailTextLabel.textColor =
                    LCUpdaterTileOrangeColor();
                break;
            case LCUpdaterTranslationStoredKeyStateOtherOriginPlaintext:
                cell.detailTextLabel.text = LCLocalized(
                    @"Saved for a different API address (not in Keychain)");
                cell.detailTextLabel.textColor =
                    LCUpdaterTileOrangeColor();
                break;
            case LCUpdaterTranslationStoredKeyStateNone:
                cell.detailTextLabel.text =
                    LCLocalized(@"Not configured");
                break;
        }
    } else if (indexPath.row == 3) {
        LCUpdaterSetCellIconTileLight(cell, @"link",
                                 LCUpdaterAccentColor());
        cell.textLabel.text = LCLocalized(@"API Base URL");
        cell.detailTextLabel.text = LCUpdaterTranslationBaseURL()
            ?: LCLocalized(@"Not configured");
    } else {
        LCUpdaterSetCellIconTileLight(cell, @"cpu",
                                 LCUpdaterTilePurpleColor());
        cell.textLabel.text = LCLocalized(@"Model");
        cell.detailTextLabel.text = _fetchingModels
            ? LCLocalized(@"Loading Models…")
            : (LCUpdaterTranslationModel()
                   ?: LCLocalized(@"Not configured"));
        cell.selectionStyle = _fetchingModels
            ? UITableViewCellSelectionStyleNone
            : UITableViewCellSelectionStyleDefault;
    }
    if (indexPath.section == 0 && indexPath.row > 0 &&
        !LCUpdaterTranslationEnabled()) {
        cell.textLabel.textColor = LCUpdaterSecondaryTextColor();
        cell.detailTextLabel.textColor =
            LCUpdaterSecondaryTextColor();
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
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
    if (_fetchingModels || !LCUpdaterTranslationEnabled()) {
        return;
    }
    // Key read off-main (Keychain); _fetchingModels guards
    // re-entry across the probe, and the row shows the
    // loading state meanwhile.
    _fetchingModels = YES;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL hasKey = LCUpdaterTranslationAPIKeyRead().length > 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTranslationSettingsViewController *host =
                weakSelf;
            if (!host) {
                return;
            }
            if (!hasKey) {
                host->_fetchingModels = NO;
                [host.tableView reloadData];
                [host showNoAPIKeyForModelAlert];
                return;
            }
            [host fetchModelsWithSavedKey];
        });
    });
}
- (void)showNoAPIKeyForModelAlert {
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
}
- (void)fetchModelsWithSavedKey {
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
        if (!LCUpdaterTranslationEnabled()) {
            // Switched off mid-fetch: do not present the
            // picker for a disabled feature.
            return;
        }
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
        [weakSelf invalidateAPIKeyStoredStateCache];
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
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterShowToastOnController(weakSelf,
                    LCLocalized(@"Enter an https API base URL without credentials, query, or fragment. The previous setting was kept."),
                    LCUpdaterToastStyleWarning);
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

/// Stored-state probe + key read/write all run off-main:
/// the tap used to pay up to four SecItem calls (stored
/// state, read, write) synchronously before the editor
/// even presented.
- (void)editAPIKey {
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL storedButUnusable =
            LCUpdaterTranslationAPIKeyHasStored() &&
            !LCUpdaterTranslationAPIKeyRead();
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTranslationSettingsViewController *host =
                weakSelf;
            if (!host) {
                return;
            }
            if (!storedButUnusable) {
                [host editAPIKeyEntry];
                return;
            }
            // Stored key bound to a different API address (or
            // legacy/plaintext): it cannot be shown or used here.
            // Offer replacing it or explicitly clearing it, so it
            // never sits on disk invisibly.
            UIAlertController *alert = [UIAlertController
                alertControllerWithTitle:@"API Key"
                message:LCLocalized(
                    @"A saved API key belongs to a different API address and cannot be used here. Enter a new key for the current address, or clear the saved key.")
                preferredStyle:UIAlertControllerStyleAlert];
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
                dispatch_async(
                    dispatch_get_global_queue(
                        QOS_CLASS_USER_INITIATED, 0), ^{
                    LCUpdaterTranslationAPIKeyWrite(nil, NO);
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [weakSelf invalidateAPIKeyStoredStateCache];
                        [weakSelf.tableView reloadData];
                    });
                });
            }]];
            [alert addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"Cancel")
                style:UIAlertActionStyleCancel handler:nil]];
            LCUpdaterPresentFromHost(host, alert);
        });
    });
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
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *currentKey = LCUpdaterTranslationAPIKeyRead();
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTranslationSettingsViewController *host =
                weakSelf;
            if (!host) {
                return;
            }
            [host editTextWithTitle:@"API Key"
                              value:currentKey
                             secure:YES
                               save:^(NSString *value) {
                [weakSelf saveAPIKeyValue:value];
            }];
        });
    });
}
- (void)saveAPIKeyValue:(NSString *)value {
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Empty Save must not delete a stored key that only looks
        // absent because its bound origin no longer matches; only
        // a deliberately cleared readable key is a clear.
        LCUpdaterTranslationKeyWriteResult result =
            LCUpdaterTranslationKeyWriteKeychain;
        BOOL wrote = NO;
        if (trimmed.length || LCUpdaterTranslationAPIKeyRead()) {
            result = LCUpdaterTranslationAPIKeyWrite(value, NO);
            wrote = YES;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTranslationSettingsViewController *host =
                weakSelf;
            if (!host) {
                return;
            }
            if (wrote) {
                [host invalidateAPIKeyStoredStateCache];
                [host.tableView reloadData];
            }
            if (result !=
                LCUpdaterTranslationKeyWriteNeedsPlaintextConsent) {
                // Key entered: fetch the model list right away so the
                // user picks a model the key can actually use.
                if (trimmed.length) {
                    [host pickModel];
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
                    dispatch_async(
                        dispatch_get_global_queue(
                            QOS_CLASS_USER_INITIATED, 0), ^{
                        LCUpdaterTranslationAPIKeyWrite(value, YES);
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [weakSelf
                                invalidateAPIKeyStoredStateCache];
                            [weakSelf.tableView reloadData];
                            if (trimmed.length) {
                                [weakSelf pickModel];
                            }
                        });
                    });
                }]];
            LCUpdaterPresentResultWithHandlers(host, consent, nil,
                                               notSaved);
        });
    });
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        LCUpdaterTranslationClearCache();
        LCUpdaterLightHaptic();
        LCUpdaterShowToastOnController(self, LCLocalized(@"Cleared"),
                                       LCUpdaterToastStyleSuccess);
        return;
    }
    if (indexPath.row == 0) {
        return; // Enable Translation switch row
    }
    if (!LCUpdaterTranslationEnabled()) {
        return; // dependent rows disabled while switch is off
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
            [weakSelf invalidateAPIKeyStoredStateCache];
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
    BOOL _notifyPermissionInFlight;
    // Set when a change notification lands while off-window
    // (or before first appear): viewWillAppear only pays
    // the header rebuild + full reload when something
    // actually changed (63ms Hitch on tab switch to
    // Settings, Hui log 2026-12-26).
    // Split dirty flags: snapshot/downloads notifications
    // land off-window constantly and used to force a full
    // reload + header rebuild on every switch-in (72ms
    // Hitch 2026-12-26 despite the gate). Header only
    // shows self-update state; downloads only its row.
    BOOL _settingsHeaderNeedsRefresh;
    BOOL _settingsDownloadsRowNeedsRefresh;
    // Return-refresh deferral (pop stutter): first appear
    // renders immediately; returns schedule the reload
    // batch for transition completion, token-guarded so
    // only the latest appear's batch runs.
    BOOL _settingsHasAppeared;
    NSUInteger _settingsAppearToken;
    // Cached entry-row summaries whose inputs read the
    // Keychain (Translation API key, GitHub token) plus
    // Dev-row visibility (also a token read, via
    // numberOfRows). Refreshed off-main after appear;
    // cells render cache/placeholder only, so neither
    // first paint nor the return path reads the Keychain.
    NSString *_cachedTranslationEntrySummary;
    NSString *_cachedGitHubEntrySummary;
    NSString *_cachedGitHubTokenSummary;
    BOOL _cachedGitHubTokenFallback;
    BOOL _cachedGitHubTokenSummaryKnown;
    BOOL _cachedDevChannelRowVisible;
    BOOL _cachedDevChannelRowVisibleKnown;
    // Dev-row flip staged until the reload that publishes
    // the new row count actually runs: flipping the cache
    // first left a window (scroll/transition-deferred
    // reload) where settingsLogicalIndexPath mapped taps
    // by the new layout against the still-displayed old
    // rows (Dev row -> section 20, entry -> switch row).
    BOOL _pendingDevChannelRowVisible;
    BOOL _pendingDevChannelRowVisibleKnown;
    BOOL _entrySummariesRefreshInFlight;
    BOOL _entrySummariesRefreshPending;
    // Cell counts (followed/ignored, JSON/GitHub sources):
    // each service read holds the persist lock, copies
    // defaults and sanitizes/merges, and cellForRow ran
    // them on every configure of the return batch.
    // Computed in the same off-main pass as the entry
    // summaries; cells render cache/placeholder only.
    // NSUserDefaultsDidChange marks them stale (any
    // writer: subpages, restore, sync apply); the next
    // configure/appear refreshes once, coalesced.
    NSUInteger _cachedFollowedCount;
    NSUInteger _cachedIgnoredCount;
    NSUInteger _cachedJSONSourceCount;
    NSUInteger _cachedGitHubRepoCount;
    BOOL _cachedCountsKnown;
    BOOL _cachedCountsStale;
    // Config export/restore re-entry guards (background
    // collect/parse; a second tap must not stack pickers
    // or double-apply a restore).
    BOOL _exportingConfig;
    BOOL _restoringConfig;
    // Diagnostics export gathers off-main; guards re-entry
    // while a bundle is being built.
    BOOL _exportingDiagnostics;
    // Staging file of the in-flight config export, removed
    // when the picker finishes or is cancelled.
    NSString *_pendingConfigExportPath;
    // Plan A subtraction: 0 main, 1 updates-more,
    // 2 interface, 3 sync&backup, 4 github, 5 diagnostics.
    NSInteger _settingsPage;
}
- (instancetype)initWithSettingsPage:(NSInteger)page {
    self = [super initWithStyle:UITableViewStyleGrouped];
    if (self) { _settingsPage = page; }
    return self;
}
- (void)pushSettingsPage:(NSInteger)page {
    LCUpdaterTokenViewController *sub =
        [[LCUpdaterTokenViewController alloc]
            initWithSettingsPage:page];
    [self.navigationController pushViewController:sub animated:YES];
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    if (_settingsPage != 0) {
        // Subpage title matches its entry row name/scope.
        NSArray<NSString *> *titles = @[@"",
            LCLocalized(@"Followed & Ignored"),
            LCLocalized(@"Interface"), LCLocalized(@"Cloud Sync"),
            @"GitHub", LCLocalized(@"Diagnostics")];
        self.title = titles[MIN((NSUInteger)_settingsPage, 5)];
    } else {
        self.title = LCUpdaterIsNativeEmbedded(self)
            ? nil : LCLocalized(@"Settings");
    }
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (_settingsPage == 0 && !LCUpdaterIsNativeEmbedded(self)) {
        self.navigationItem.leftBarButtonItem = LCSymbolBarItem(@"xmark", LCLocalized(@"Close"), self, @selector(close));
    }
    // 1.3.0: no Save button. Settings save instantly, so closing with X
    // can never silently lose an edit.
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    // Full-large row 60; subpages automatic height,
    // estimate matches (batch 5 per-page check).
    self.tableView.estimatedRowHeight = kLCDensityLargeRow;
    // Compact grouping: inset-grouped defaults leave
    // large gaps between the seven sections.
    self.tableView.sectionHeaderTopPadding = 0;
    LCApplyCardSectionInset(self.tableView);
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    // Sources/snapshot changes touch no header state and
    // no static row content: they must not dirty the page.
    // (Storage/app-count rows read live on render.)
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(downloadsSummaryChanged:) name:LCUpdaterAppDownloadsDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(settingsDefaultsChanged) name:NSUserDefaultsDidChangeNotification object:nil];
    // Warm the Keychain-backed entry summaries (and, on
    // the main page, the Downloads archive total)
    // off-main so first render and later returns render
    // from cache.
    [self refreshEntrySummariesAsync];
    if (_settingsPage == 0) {
        [self refreshDownloadsSummaryAsync];
    }
}
- (BOOL)isTopSettingsPage {
    return self.isViewLoaded && self.view.window &&
        (!self.navigationController ||
         self.navigationController.topViewController == self);
}
- (void)settingsDefaultsChanged {
    // Posted on the writer's thread; cache state is main-only.
    if (![NSThread isMainThread]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf settingsDefaultsChanged];
        });
        return;
    }
    _cachedCountsStale = YES;
}
/// Reload rows (or the whole table when paths is nil)
/// after the current transition/scroll settles: async
/// summary/count landings used to reloadRows inside the
/// push/pop animation they were warmed for. Bounds and
/// top-page are rechecked at apply time.
- (void)reloadSettingsRowsDeferred:(NSArray<NSIndexPath *> *)paths {
    [self reloadSettingsRowsDeferred:paths coordinatorHooked:NO];
}
- (void)reloadSettingsRowsDeferred:(NSArray<NSIndexPath *> *)paths
                 coordinatorHooked:(BOOL)coordinatorHooked {
    if (![self isTopSettingsPage]) {
        return;
    }
    id<UIViewControllerTransitionCoordinator> coordinator =
        coordinatorHooked
            ? nil : LCUpdaterHostTransitionCoordinator(self);
    BOOL scrolling = self.tableView.isDragging ||
        self.tableView.isDecelerating ||
        self.tableView.isTracking;
    if (coordinator || scrolling) {
        __weak typeof(self) weakSelf = self;
        if (coordinator) {
            [coordinator animateAlongsideTransition:nil
                completion:^(
                    __unused id<UIViewControllerTransitionCoordinatorContext> context) {
                [weakSelf reloadSettingsRowsDeferred:paths
                                   coordinatorHooked:YES];
            }];
        } else {
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW,
                              (int64_t)(0.25 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                [weakSelf reloadSettingsRowsDeferred:paths
                                   coordinatorHooked:coordinatorHooked];
            });
        }
        return;
    }
    if (!paths) {
        if (_pendingDevChannelRowVisibleKnown) {
            _pendingDevChannelRowVisibleKnown = NO;
            _cachedDevChannelRowVisible =
                _pendingDevChannelRowVisible;
            _cachedDevChannelRowVisibleKnown = YES;
        }
        [self.tableView reloadData];
        return;
    }
    NSMutableArray<NSIndexPath *> *valid = [NSMutableArray array];
    for (NSIndexPath *path in paths) {
        if (path.section < [self.tableView numberOfSections] &&
            path.row <
                [self.tableView numberOfRowsInSection:path.section]) {
            [valid addObject:path];
        }
    }
    if (valid.count) {
        [self.tableView reloadRowsAtIndexPaths:valid
            withRowAnimation:UITableViewRowAnimationNone];
    }
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [super viewWillAppear:animated];
    if (_settingsPage == 0) {
        // No floating refresh (prototype): clear any
        // stale nav items from sibling tabs sharing
        // the navigation bar.
        self.navigationItem.leftBarButtonItem = nil;
        self.navigationItem.leftBarButtonItems = nil;
        self.navigationItem.rightBarButtonItem = nil;
        self.navigationItem.rightBarButtonItems = nil;
        // Bottom inset clears capsule 44 + native tab
        // + 16 so last row scrolls out unobscured.
        UIEdgeInsets inset = self.tableView.contentInset;
        inset.bottom = 112;
        self.tableView.contentInset = inset;
        self.tableView.verticalScrollIndicatorInsets = inset;
    }
    LCUpdaterInstallSecondaryPageHeader(self);
    // Only the main page is a root page (nav bar hidden);
    // Plan A subpages reuse this class and must show the
    // bar with title + back button (Hui 2026-12-26:
    // Sync & Backup page had no way back).
    LCUpdaterSyncRootNavigationBar(self, _settingsPage == 0, animated);
    if (_settingsPage != 0) {
        self.navigationItem.title = @"";
    }
    BOOL firstAppear = !_settingsHasAppeared;
    _settingsHasAppeared = YES;
    if (firstAppear ||
        (_settingsPage == 0 && !self.tableView.tableHeaderView)) {
        [self refreshSettingsOnAppear];
        return;
    }
    // Return (pop from a subpage/detail, tab switch):
    // defer the reload batch until the transition
    // completes. Running it in viewWillAppear put ~12
    // row reconfigures — including the Downloads row's
    // archive scan and Keychain-backed summaries — on
    // the pop animation's first frames (user-reported
    // stutter returning from every subpage). Values
    // update a beat after landing instead. A cancelled
    // interactive pop skips the batch; dirty flags stay
    // set and the next appear reschedules.
    NSUInteger token = ++_settingsAppearToken;
    __weak typeof(self) weakSelf = self;
    void (^refresh)(void) = ^{
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller ||
            controller->_settingsAppearToken != token ||
            ![controller isTopSettingsPage]) {
            return;
        }
        [controller refreshSettingsOnAppear];
    };
    id<UIViewControllerTransitionCoordinator> coordinator =
        animated ? self.transitionCoordinator : nil;
    if (coordinator) {
        [coordinator animateAlongsideTransition:nil
            completion:^(
                id<UIViewControllerTransitionCoordinatorContext>
                    context) {
                if (!context.isCancelled) {
                    refresh();
                }
            }];
    } else {
        dispatch_async(dispatch_get_main_queue(), refresh);
    }
}
- (void)refreshSettingsOnAppear {
    if (_settingsPage != 0) {
        _settingsDownloadsRowNeedsRefresh = NO;
        [self.tableView reloadData];
    } else if (!self.tableView.tableHeaderView) {
        _settingsHeaderNeedsRefresh = NO;
        _settingsDownloadsRowNeedsRefresh = NO;
        [self refreshHeaderCard];
        [self.tableView reloadData];
    } else {
        // Header kicker carries Beta/Sync on-states a
        // subpage can flip; rebuild on return (one header,
        // not the full reload the dirty flags avoid).
        _settingsHeaderNeedsRefresh = NO;
        [self refreshHeaderCard];
        // Entry-row summaries (followed counts, language,
        // sync state, GitHub account) may have changed in
        // a subpage; refresh just those rows on return.
        // Row count can change in a subpage (Dev row
        // appears after GitHub credentials are saved):
        // reloading a row the table does not have yet
        // crashes. Full reload when counts moved.
        // Header can exist before the first reloadData
        // (layout width change): cached section count is
        // still 0 and reloadRows below would crash.
        if ([self.tableView numberOfSections] == 0 ||
            [self.tableView numberOfRowsInSection:0] !=
                [self tableView:self.tableView
                    numberOfRowsInSection:0]) {
            [self.tableView reloadData];
        }
        NSMutableArray<NSIndexPath *> *entries =
            [NSMutableArray array];
        NSInteger lastUpdateRow =
            [self tableView:self.tableView
                numberOfRowsInSection:0] - 1;
        NSInteger alertsRow = [self devChannelRowVisible]
            ? 5 : 4;
        // Every row whose value a subpage can change,
        // including a config restore in Sync & Backup.
        // Batch 4 layout: section 0 Updates (check /
        // interval / beta / [dev] / interface / alerts /
        // GitHub), section 1 Sources, section 2 Data
        // (sync / downloads / followed / keep / translation
        // / diagnostics). Pairs are @[row, section];
        // bounds-checked because a count change above may
        // not have landed in the table's cached counts yet.
        // The Downloads row (1,2) is in this batch, so the
        // dirty flag needs no second reload.
        _settingsDownloadsRowNeedsRefresh = NO;
        NSMutableArray<NSArray<NSNumber *> *> *pairs =
            [NSMutableArray arrayWithArray:@[
                @[@0, @0], @[@1, @0], @[@2, @0],
                @[@(alertsRow - 1), @0], @[@(alertsRow), @0],
                @[@(lastUpdateRow), @0],
                @[@0, @1], @[@1, @1],
                @[@0, @2], @[@1, @2], @[@2, @2], @[@3, @2],
                @[@4, @2]]];
        if ([self devChannelRowVisible]) {
            [pairs addObject:@[@3, @0]];
        }
        for (NSArray<NSNumber *> *pair in pairs) {
            NSInteger row = pair[0].integerValue;
            NSInteger section = pair[1].integerValue;
            if (section < [self.tableView numberOfSections] &&
                row < [self.tableView
                    numberOfRowsInSection:section]) {
                [entries addObject:[NSIndexPath
                    indexPathForRow:row inSection:section]];
            }
        }
        if (entries.count) {
            [self.tableView reloadRowsAtIndexPaths:entries
                withRowAnimation:UITableViewRowAnimationNone];
        }
    }
    [self refreshNotifyAuthorization];
    // Keychain-backed summaries + archive total refresh
    // off-main; completions reload just their rows.
    [self refreshEntrySummariesAsync];
    if (_settingsPage == 0) {
        [self refreshDownloadsSummaryAsync];
    }
}
/// Async Downloads-summary refresh; reloads the row on
/// completion when this page is the visible top page.
- (void)refreshDownloadsSummaryAsync {
    __weak typeof(self) weakSelf = self;
    LCUpdaterDownloadsRefreshCompactSummary(^{
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller || ![controller isTopSettingsPage] ||
            controller->_settingsPage != 0) {
            return;
        }
        [controller reloadSettingsRowsDeferred:@[
            [NSIndexPath indexPathForRow:1 inSection:2]]];
    });
}
/// Synchronous summary computes. These read the
/// Keychain (translation key / GitHub token); call them
/// off-main only (async refresh).
- (NSString *)computeTranslationEntrySummary {
    return !LCUpdaterTranslationEnabled()
        ? LCLocalized(@"Off")
        : (LCUpdaterTranslationAPIKeyRead()
               ? (LCUpdaterTranslationModel()
                      ?: LCLocalized(@"Not configured"))
               : (LCUpdaterTranslationAPIKeyHasStored()
                      ? LCLocalized(
                            @"Saved for a different API address")
                      : LCLocalized(@"Not configured")));
}
- (NSString *)computeGitHubEntrySummary {
    NSString *account =
        [[LCUpdaterService sharedService] gitHubAccount];
    BOOL hasToken =
        [[LCUpdaterService sharedService] gitHubToken].length > 0;
    (void)account;
    return hasToken
        ? [NSString stringWithFormat:@"%@ · %@",
              LCLocalized(@"Token"),
              LCLocalized(@"Rate Limit")]
        : LCLocalized(@"Not configured");
}
- (NSString *)computeGitHubTokenSummary:(BOOL *)outFallback {
    BOOL hasToken =
        [[LCUpdaterService sharedService] gitHubToken].length > 0;
    BOOL fallback =
        hasToken && LCUpdaterGitHubTokenStoredInFallback();
    if (outFallback) {
        *outFallback = fallback;
    }
    return fallback
        ? LCLocalized(@"Saved (not in Keychain)")
        : (hasToken ? LCLocalized(@"Saved")
                    : LCLocalized(@"Not configured"));
}
- (BOOL)computeDevChannelRowVisible {
    // Off-main only (entry-summary refresh): the whitelist
    // fetch is synchronous with a short timeout, cached 6h,
    // and falls back to cache / the owner on failure.
    LCUpdaterService *service = [LCUpdaterService sharedService];
    BOOL hasToken = service.gitHubToken.length > 0;
    if (!LCUpdaterDevChannelEnabled() && !hasToken) return NO;
    return LCUpdaterDevRowVisible(
        LCUpdaterDevChannelEnabled(), hasToken,
        service.gitHubAccount,
        LCUpdaterDevChannelEnabled()
            ? nil : LCUpdaterDevWhitelistUsers());
}
/// GitHub credential mutations refresh the summaries /
/// Dev-row visibility off-main. The stale cache stays as
/// the placeholder until the refresh lands: clearing it
/// made the reload they trigger fall back to a
/// synchronous Keychain read on main.
- (void)invalidateEntrySummariesCache {
    [self refreshEntrySummariesAsync];
}
- (void)refreshEntrySummariesAsync {
    if (_entrySummariesRefreshInFlight) {
        _entrySummariesRefreshPending = YES;
        return;
    }
    _entrySummariesRefreshInFlight = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        NSString *translation =
            [controller computeTranslationEntrySummary];
        NSString *github = [controller computeGitHubEntrySummary];
        BOOL tokenFallback = NO;
        NSString *token =
            [controller computeGitHubTokenSummary:&tokenFallback];
        BOOL devVisible = [controller computeDevChannelRowVisible];
        LCUpdaterService *service = [LCUpdaterService sharedService];
        NSUInteger followedCount = [service followedApps].count;
        NSUInteger ignoredCount = [service ignoredApps].count;
        NSUInteger jsonCount = [service jsonSourceURLs].count;
        NSUInteger repoCount = [service gitHubRepos].count;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTokenViewController *page = weakSelf;
            if (!page) {
                return;
            }
            page->_entrySummariesRefreshInFlight = NO;
            BOOL translationChanged = ![translation
                isEqualToString:
                    page->_cachedTranslationEntrySummary];
            BOOL githubChanged = ![github isEqualToString:
                page->_cachedGitHubEntrySummary];
            BOOL tokenChanged =
                !page->_cachedGitHubTokenSummaryKnown ||
                ![token isEqualToString:
                    page->_cachedGitHubTokenSummary] ||
                tokenFallback != page->_cachedGitHubTokenFallback;
            // First landing counts too: the row was hidden
            // as a placeholder until the token read landed.
            BOOL devChanged =
                devVisible != [page devChannelRowVisible];
            BOOL countsChanged =
                !page->_cachedCountsKnown ||
                followedCount != page->_cachedFollowedCount ||
                ignoredCount != page->_cachedIgnoredCount ||
                jsonCount != page->_cachedJSONSourceCount ||
                repoCount != page->_cachedGitHubRepoCount;
            page->_cachedTranslationEntrySummary = translation;
            page->_cachedGitHubEntrySummary = github;
            page->_cachedGitHubTokenSummary = token;
            page->_cachedGitHubTokenFallback = tokenFallback;
            page->_cachedGitHubTokenSummaryKnown = YES;
            BOOL stageDevFlip = devChanged &&
                [page isTopSettingsPage] &&
                page->_settingsPage == 0;
            if (stageDevFlip) {
                // Published by the deferred full reload
                // below, atomically with the new row count.
                page->_pendingDevChannelRowVisible = devVisible;
                page->_pendingDevChannelRowVisibleKnown = YES;
            } else {
                // Covered/subpage: no displayed-row mapping
                // to protect; the return path's count check
                // reloads. A staged flip from an earlier
                // landing that matches again is cancelled.
                page->_pendingDevChannelRowVisibleKnown = NO;
                page->_cachedDevChannelRowVisible = devVisible;
                page->_cachedDevChannelRowVisibleKnown = YES;
            }
            page->_cachedFollowedCount = followedCount;
            page->_cachedIgnoredCount = ignoredCount;
            page->_cachedJSONSourceCount = jsonCount;
            page->_cachedGitHubRepoCount = repoCount;
            page->_cachedCountsKnown = YES;
            page->_cachedCountsStale = NO;
            if ([page isTopSettingsPage]) {
                if (page->_settingsPage == 0 && devChanged) {
                    // Row count moved; a row reload cannot
                    // express it.
                    [page reloadSettingsRowsDeferred:nil];
                } else {
                    NSMutableArray<NSIndexPath *> *paths =
                        [NSMutableArray array];
                    if (page->_settingsPage == 0) {
                        if (translationChanged) {
                            [paths addObject:[NSIndexPath
                                indexPathForRow:4 inSection:2]];
                        }
                        if (githubChanged) {
                            NSInteger lastRow =
                                [page tableView:page.tableView
                                    numberOfRowsInSection:0] - 1;
                            if (lastRow >= 0) {
                                [paths addObject:[NSIndexPath
                                    indexPathForRow:lastRow
                                          inSection:0]];
                            }
                        }
                        if (countsChanged) {
                            // Followed entry (Data row 2) +
                            // Manage sources row.
                            [paths addObject:[NSIndexPath
                                indexPathForRow:2 inSection:2]];
                            [paths addObject:[NSIndexPath
                                indexPathForRow:0 inSection:1]];
                        }
                    } else if (page->_settingsPage == 1 &&
                               countsChanged) {
                        [paths addObject:[NSIndexPath
                            indexPathForRow:0 inSection:0]];
                        [paths addObject:[NSIndexPath
                            indexPathForRow:1 inSection:0]];
                    } else if (page->_settingsPage == 4 &&
                               tokenChanged) {
                        [paths addObject:[NSIndexPath
                            indexPathForRow:1 inSection:0]];
                    }
                    if (paths.count) {
                        [page reloadSettingsRowsDeferred:paths];
                    }
                }
            }
            if (page->_entrySummariesRefreshPending) {
                page->_entrySummariesRefreshPending = NO;
                [page refreshEntrySummariesAsync];
            }
        });
    });
}
- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView == self.tableView) {
        LCUpdaterTabCapsuleScrollViewDidScroll(scrollView);
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Main page disappearing (push subpage/detail): show
    // the bar for the pushed page. Subpage disappearing
    // must not touch it: on pop the main page's
    // viewWillAppear hides it, and touching it here could
    // land after that and leave a blank bar on main.
    if (_settingsPage == 0) {
        LCUpdaterSyncRootNavigationBar(self, NO, animated);
    }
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
        // Alerts is logical section 7, displayed in
        // section 0 (row 5 with Dev, else 4; batch 4) —
        // reloading logical coordinates never matched a real
        // display row, so the toggle never refreshed.
        NSIndexPath *alertsPath = [NSIndexPath
            indexPathForRow:[controller devChannelRowVisible]
                ? 5 : 4
                  inSection:0];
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
    // Rotation/resize: the header card is constraint-based
    // inside its host, so width changes relayout it in
    // place. Rebuilding the whole card here ran every
    // layout frame of the rotation. Only the host frame
    // width is stale; fix that without a rebuild.
    UIView *header = self.tableView.tableHeaderView;
    CGFloat width = self.tableView.bounds.size.width;
    if (header && width > 0.5 &&
        fabs(header.frame.size.width - width) > 0.5) {
        CGRect frame = header.frame;
        frame.size.width = width;
        header.frame = frame;
        [header layoutIfNeeded];
    }
}
- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    // Dynamic Type / bold change: header fonts scale via
    // adjustsFont, but the fixed host height does not —
    // rebuild once so the card height matches the text.
    BOOL categoryChanged =
        ![previous.preferredContentSizeCategory
            isEqualToString:
                self.traitCollection.preferredContentSizeCategory];
    BOOL boldChanged = NO;
    boldChanged = previous.legibilityWeight !=
        self.traitCollection.legibilityWeight;
    if ((categoryChanged || boldChanged) && self.isViewLoaded &&
        _settingsPage == 0 && self.tableView.tableHeaderView) {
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
    // Off-window (another tab selected) or covered by a
    // pushed page (view.window stays non-nil under a
    // push): header rebuild + full reload per snapshot
    // publish was pure waste and competed with the pop
    // transition; viewWillAppear refreshes on return.
    if (![self isTopSettingsPage]) {
        _settingsHeaderNeedsRefresh = YES;
        return;
    }
    if (_settingsPage != 0) { [self.tableView reloadData]; return; }
    [self refreshHeaderCard];
    // Check for Updates row carries the same state
    // (batch 4; it lived in the header button before).
    if ([self.tableView numberOfSections] > 0 &&
        [self.tableView numberOfRowsInSection:0] > 0) {
        [self.tableView reloadRowsAtIndexPaths:@[
            [NSIndexPath indexPathForRow:0 inSection:0]]
            withRowAnimation:UITableViewRowAnimationNone];
    }
}
- (void)downloadsSummaryChanged:(NSNotification *)note {
    // Pure progress ticks (4x/s during a download) change
    // neither the downloading/paused counts nor the stored
    // size the summary row shows — state transitions and
    // archive changes post without the progress key — so
    // ignore them outright instead of re-scanning the
    // archive store (queue sync + directory scan in
    // totalArchivedBytes) on the main thread per tick.
    if ([note.userInfo[LCUpdaterAppDownloadsProgressKey]
            boolValue]) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self downloadsSummaryChanged:note];
        });
        return;
    }
    if (!self.isViewLoaded) { return; }
    // Off-window or covered by a pushed page
    // (view.window stays non-nil under a push, so the
    // old window-only check reloaded — and rescanned
    // the archive store — underneath subpages and
    // during the pop back): only mark dirty; the
    // appear refresh re-renders from cache and kicks
    // the off-main summary refresh.
    if (![self isTopSettingsPage]) {
        _settingsDownloadsRowNeedsRefresh = YES;
        return;
    }
    if (_settingsPage != 0) { return; }
    // Visible top page: refresh the cached summary
    // off-main; its completion reloads the row once
    // fresh values land (no synchronous scan, no
    // double reload).
    [self refreshDownloadsSummaryAsync];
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
    // Prototype Settings header (full-large, batch 4):
    // kicker = full version + channel/sync on-states,
    // title 24, meta = self-update state + last checked.
    // Check/install moved to the Check for Updates row
    // (prototype row 1, tail round 32); no header button.
    LCUpdaterSelfUpdateInfo *info =
        [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    NSString *state;
    if (_checkingUpdate) {
        state = LCLocalized(@"Checking for Updates…");
    } else if (info.isNewer) {
        state = info.isPrerelease
            ? LCLocalizedFormat(@"Beta %@ available",
                                info.version)
            : LCLocalizedFormat(@"Version %@ Available",
                                info.version);
    } else if (_lastCheckFailed) {
        state = LCLocalized(@"Update Check Failed");
    } else {
        state = LCLocalized(@"Up to date");
        NSDate *checked = LCUpdaterAutoCheckLastCheckDate(
            LCUpdaterAutoCheckLegSelfUpdate);
        NSString *ago = LCFormatRelativeAgo(checked);
        if (ago.length) {
            state = [NSString stringWithFormat:@"%@ · %@",
                state, LCLocalizedFormat(
                    @"Last checked %@", ago)];
        }
    }
    // Kicker short version only (prototype
    // "2.1-beta.14 · Beta on · Sync on"): strip any
    // "-dev.<timestamp>.<sha>" build suffix so the
    // line never truncates on device.
    NSString *shortVersion = LCUpdaterVersion;
    NSRange devRange = [shortVersion rangeOfString:@"-dev."];
    if (devRange.location != NSNotFound) {
        shortVersion = [shortVersion
            substringToIndex:devRange.location];
    }
    NSMutableArray<NSString *> *kickerParts =
        [NSMutableArray arrayWithObject:shortVersion];
    if (LCUpdaterBetaChannelEnabled()) {
        [kickerParts addObject:LCLocalized(@"Beta on")];
    }
    if ([LCUpdaterGistSync sharedSync].enabled) {
        [kickerParts addObject:LCLocalized(@"Sync on")];
    }
    UIView *wrap = [[UIView alloc]
        initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *header = LCUpdaterPageHeaderView(
        [kickerParts componentsJoinedByString:@" · "],
        LCLocalized(@"Settings"), state);
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:header];
    [NSLayoutConstraint activateConstraints:@[
        [header.leadingAnchor
            constraintEqualToAnchor:wrap.leadingAnchor],
        [header.trailingAnchor
            constraintEqualToAnchor:wrap.trailingAnchor],
        [header.topAnchor
            constraintEqualToAnchor:wrap.topAnchor],
        [header.bottomAnchor
            constraintEqualToAnchor:wrap.bottomAnchor
                           constant:-8],
    ]];
    return wrap;
}
- (void)close {
    [[LCUpdaterUI sharedUI] closeManagerFromController:self];
}
/// Batch 4 (prototype Settings): main page 3 sections
/// Updates / Sources / Data, 17 rows max (16 without
/// Dev; Sources group kept between Updates and Data —
/// prototype omits it, function must not shrink).
/// Logical sections unchanged; entry rows are
/// pseudo-sections 20 (followed/ignored), 22 (GitHub),
/// 23 (check for updates). Entry name = subpage scope.
/// Sunk: Followed/Ignored/Release Notes -> page 1
/// (Followed & Ignored), Entry Mode -> page 2 (Interface,
/// with Language), Back Up/Restore -> page 3
/// (Sync & Backup, with Cloud Sync), GitHub rows ->
/// page 4, Log/Export -> page 5 (Diagnostics, with
/// Storage), Fallback -> Manage page, Multi-Thread/
/// Keep -> Downloads page.
- (NSIndexPath *)settingsLogicalIndexPath:(NSIndexPath *)display {
    NSInteger section = display.section, row = display.row;
    if (_settingsPage == 1) {
        NSInteger logical[] = {12, 8, 1};
        section = logical[MIN(row, 2)];
        row = (section == 1) ? 2 : 0;
        return [NSIndexPath indexPathForRow:row inSection:section];
    }
    if (_settingsPage == 2) {
        // Language only (new LC; tab visibility is the
        // host's native Tab Bar settings) / + Entry Mode
        // (old LC).
        section = (row == 0) ? 11 : 13;
        return [NSIndexPath indexPathForRow:0 inSection:section];
    }
    if (_settingsPage == 3) {
        if (row == 0) return [NSIndexPath indexPathForRow:0 inSection:14];
        return [NSIndexPath indexPathForRow:row - 1 inSection:5];
    }
    if (_settingsPage == 4) {
        return [NSIndexPath indexPathForRow:row inSection:2];
    }
    if (_settingsPage == 5) {
        NSInteger rows[] = {2, 0, 1};
        return [NSIndexPath indexPathForRow:rows[MIN(row, 2)]
                                  inSection:6];
    }
    switch (section) {
        case 0: {
            // Check / Auto Check / Beta / [Dev] /
            // Interface / Alerts / GitHub Access.
            BOOL dev = [self devChannelRowVisible];
            NSInteger base = dev ? 1 : 0;
            if (row == 0) return [NSIndexPath indexPathForRow:0 inSection:23];
            if (row == 1) return [NSIndexPath indexPathForRow:0 inSection:9];
            if (row == 2) return [NSIndexPath indexPathForRow:0 inSection:1];
            if (dev && row == 3)
                return [NSIndexPath indexPathForRow:1 inSection:1];
            if (row == 3 + base)
                return [NSIndexPath indexPathForRow:0 inSection:11];
            if (row == 4 + base)
                return [NSIndexPath indexPathForRow:0 inSection:7];
            return [NSIndexPath indexPathForRow:0 inSection:22];
        }
        case 1:
            // Sources: Manage / Refresh / Copy / Import.
            return [NSIndexPath indexPathForRow:row inSection:0];
        default: {
            // Data: Sync & Backup / Downloads & Storage /
            // Followed & Ignored / Keep IPAs / Translation
            // / Diagnostics.
            if (row == 0) return [NSIndexPath indexPathForRow:0 inSection:14];
            if (row == 1) return [NSIndexPath indexPathForRow:0 inSection:3];
            if (row == 2) return [NSIndexPath indexPathForRow:0 inSection:20];
            if (row == 3) return [NSIndexPath indexPathForRow:1 inSection:3];
            if (row == 4) return [NSIndexPath indexPathForRow:0 inSection:10];
            return [NSIndexPath indexPathForRow:2 inSection:6];
        }
    }
}
- (BOOL)devChannelRowVisible {
    // Called from numberOfRows / logical-index mapping
    // on every reload, including first paint and the
    // return batch: never read the GitHub token here.
    // Until the async refresh lands, only the defaults
    // Dev toggle (cheap) shows the row; the token-based
    // visibility appears when the refresh publishes.
    if (_cachedDevChannelRowVisibleKnown) {
        return _cachedDevChannelRowVisible;
    }
    return LCUpdaterDevChannelEnabled();
}
/// Counts cell helper: stale counts trigger one coalesced
/// off-main refresh; the cell renders the stale cache (or
/// a blank placeholder before the first landing).
- (void)refreshCountsIfStale {
    if ((!_cachedCountsKnown || _cachedCountsStale) &&
        !_entrySummariesRefreshInFlight) {
        [self refreshEntrySummariesAsync];
    }
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return _settingsPage == 0 ? 3 : 1;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (_settingsPage == 1) {
        LCUpdaterSelfUpdateInfo *info =
            [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        return 2 + ((info.isNewer && info.notes.length) ? 1 : 0);
    }
    if (_settingsPage == 2)
        return LCUpdaterHostTabRegistered() ? 1 : 2;
    if (_settingsPage == 3) return 3;
    if (_settingsPage == 4) return 6;
    if (_settingsPage == 5) return 3;
    switch (section) {
        case 0: return 6 + ([self devChannelRowVisible] ? 1 : 0);
        case 1: return 4;
        default: return 6;
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (_settingsPage != 0) return nil;
    switch (section) {
        case 0: return LCLocalized(@"Updates");
        case 1: return LCLocalized(@"Sources");
        default: return LCLocalized(@"Data");
    }
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (_settingsPage == 4 && _rateLimitText.length)
        return _rateLimitText;
    return nil;
}
- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    if (_settingsPage != 0) return 2;
    return 40;
}
- (CGFloat)tableView:(UITableView *)tableView estimatedHeightForHeaderInSection:(NSInteger)section {
    if (_settingsPage != 0) return 2;
    return 40;
}
/// Full-large row 60 on the main page and subpages
/// (batch 5b); accessibility Dynamic Type keeps
/// automatic height so two-line subtitle rows never clip.
- (void)tableView:(UITableView *)tableView
    willDisplayCell:(UITableViewCell *)cell
    forRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView; (void)indexPath;
    LCSettingsRoundChevron(cell);
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (UIContentSizeCategoryIsAccessibilityCategory(
            self.traitCollection.preferredContentSizeCategory)) {
        return UITableViewAutomaticDimension;
    }
    return kLCDensityLargeRow;
}
- (CGFloat)tableView:(UITableView *)tableView heightForFooterInSection:(NSInteger)section {
    return [self tableView:tableView titleForFooterInSection:section].length ? UITableViewAutomaticDimension : 2;
}
// Delegate heights alone are not authoritative for
// insetGrouped: without these, untitled entry sections
// keep the default header/footer padding and the cards
// float ~70pt apart (Hui screenshot 2026-12-26), same
// mechanism Browse/Installed already guard against.
// Titled sections still render their titleForHeader.
- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    if (![self respondsToSelector:
            @selector(tableView:titleForHeaderInSection:)]) {
        return nil;
    }
    return LCUpdaterSectionHeaderView(
        [self tableView:tableView
            titleForHeaderInSection:section]);
}
- (UIView *)tableView:(UITableView *)tableView viewForFooterInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}
- (void)styleSettingsCell:(UITableViewCell *)cell {
    LCUpdaterStyleSettingsCell(cell);
}
/// Leading icon tile for a Settings row. Call after
/// styleSettingsCell:.
- (void)setSettingsRowIcon:(UITableViewCell *)cell symbol:(NSString *)symbol tint:(UIColor *)tint {
    LCUpdaterSetCellIconTileLight(cell, symbol, tint);
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)displayIndexPath {
    NSIndexPath *indexPath = [self settingsLogicalIndexPath:displayIndexPath];
    if (indexPath.section == 23) {
        // Prototype Updates row 1: check / install self
        // update, tail round 32 (arrow.clockwise check,
        // arrow.down update — icon unity 2026-12-31).
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:@"checkupdates"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleSubtitle
              reuseIdentifier:@"checkupdates"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell
                          symbol:@"arrow.clockwise"
                            tint:LCUpdaterTilePurpleColor()];
        cell.textLabel.text =
            LCLocalized(@"Check for Updates");
        LCUpdaterSelfUpdateInfo *info =
            [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        BOOL canUpdate = info.isNewer && !_checkingUpdate;
        if (_checkingUpdate) {
            cell.detailTextLabel.text =
                LCLocalized(@"Checking for Updates…");
        } else if (info.isNewer) {
            cell.detailTextLabel.text = info.isPrerelease
                ? LCLocalizedFormat(@"Beta %@ available",
                                    info.version)
                : LCLocalizedFormat(
                      @"Version %@ Available", info.version);
        } else if (_lastCheckFailed) {
            cell.detailTextLabel.text =
                LCLocalized(@"Update Check Failed");
        } else {
            NSString *ago = LCFormatRelativeAgo(
                LCUpdaterAutoCheckLastCheckDate(
                    LCUpdaterAutoCheckLegSelfUpdate));
            cell.detailTextLabel.text = ago.length
                ? LCLocalizedFormat(@"Last checked %@", ago)
                : LCLocalized(@"Up to date");
        }
        UIButton *action =
            LCUpdaterMakeRoundActionButtonWithSize(
                kLCDensityLargeRound);
        LCUpdaterStyleRoundActionButton(action,
            canUpdate ? LCLocalized(@"Update")
                      : LCLocalized(@"Manage"),
            canUpdate ? LCPillStylePrimary
                      : LCPillStyleNeutral);
        if (!canUpdate) {
            // Manage style glyph is checkmark (Installed);
            // check action is arrow.clockwise.
            [action setImage:[UIImage
                systemImageNamed:@"arrow.clockwise"
                withConfiguration:[UIImageSymbolConfiguration
                    configurationWithPointSize:15
                                        weight:
                                            UIImageSymbolWeightSemibold]]
                    forState:UIControlStateNormal];
        }
        action.enabled = !_checkingUpdate;
        [action addTarget:self
                   action:canUpdate
                       ? @selector(installPluginUpdate)
                       : @selector(checkPluginUpdate)
         forControlEvents:UIControlEventTouchUpInside];
        action.accessibilityLabel = canUpdate
            ? LCLocalizedFormat(@"Update to %@",
                                info.version ?: @"")
            : LCLocalized(@"Check Updates");
        action.translatesAutoresizingMaskIntoConstraints = YES;
        action.frame = CGRectMake(0, 0, 36, 36);
        cell.accessoryView = action;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle =
            UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if (indexPath.section == 20 || indexPath.section == 22) {
        BOOL followed = indexPath.section == 20;
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:
                followed ? @"followedentry2" : @"githubentry2"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleSubtitle
              reuseIdentifier:followed ? @"followedentry2"
                                       : @"githubentry2"];
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell
                          symbol:followed ? @"star.fill" : @"key.fill"
                            tint:followed ? LCUpdaterTileYellowColor()
                                          : LCUpdaterTileOrangeColor()];
        if (followed) {
            cell.textLabel.text = LCLocalized(@"Followed & Ignored");
            [self refreshCountsIfStale];
            cell.detailTextLabel.text = _cachedCountsKnown
                ? LCLocalizedFormat(
                      @"%lu followed · %lu ignored",
                      (unsigned long)_cachedFollowedCount,
                      (unsigned long)_cachedIgnoredCount)
                : nil;
        } else {
            cell.textLabel.text =
                LCLocalized(@"GitHub Access");
            // Cache/placeholder only: the async refresh
            // reloads this row when the summary lands.
            cell.detailTextLabel.text =
                _cachedGitHubEntrySummary;
        }
        cell.accessoryType =
            UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 0 && indexPath.row == 1) {
        // 1.5.16 (item 9): how long a source's cache counts as fresh
        // before it is re-fetched. One row, four choices.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"refreshinterval"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"refreshinterval"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"clock.arrow.2.circlepath" tint:LCUpdaterSecondaryTextColor()];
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
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"fallbacksource"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"arrow.left.arrow.right" tint:LCUpdaterAccentColor()];
        cell.textLabel.text = LCLocalized(@"Fallback Source");
        LCSettingsSwitchInCell(cell, nil, self,
            @selector(fallbackSourceToggled:), LCUpdaterFallbackSourceEnabled(),
            LCLocalized(@"Fallback Source"));
        return cell;
    }
    if (indexPath.section == 0 && indexPath.row >= 2) {
        BOOL isCopy = indexPath.row == 2;
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:isCopy ? @"srccopy" : @"srcimport"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:isCopy ? @"srccopy" : @"srcimport"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell
                          symbol:isCopy ? @"doc.on.clipboard" : @"clipboard"
                            tint:isCopy ? LCUpdaterTileBlueColor()
                                        : LCUpdaterTilePurpleColor()];
        cell.textLabel.text = LCLocalized(isCopy ? @"Copy Sources" : @"Import Sources");
        cell.textLabel.textColor = LCUpdaterAccentColor();
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"sources"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"sources"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"tray.full" tint:LCUpdaterTilePurpleColor()];
        cell.textLabel.text = LCLocalized(@"Manage");
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        [self refreshCountsIfStale];
        cell.detailTextLabel.text = _cachedCountsKnown
            ? LCLocalizedFormat(@"JSON: %lu · GitHub: %lu",
                  (unsigned long)_cachedJSONSourceCount,
                  (unsigned long)_cachedGitHubRepoCount)
            : nil;
        return cell;
    }
    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"beta"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"beta"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"testtube.2" tint:LCUpdaterTileOrangeColor()];
            cell.textLabel.text = LCLocalized(@"Beta Channel");
            cell.detailTextLabel.text =
                LCLocalized(@"Prereleases included");
            LCSettingsSwitchInCell(cell, nil, self,
                @selector(betaChannelToggled:), LCUpdaterBetaChannelEnabled(),
                LCLocalized(@"Beta Channel"));
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"devchannel"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"devchannel"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"hammer.fill" tint:LCUpdaterHeroGradientEndColor()];
            cell.textLabel.text = LCLocalized(@"Dev Channel");
            cell.detailTextLabel.text =
                LCLocalized(@"Owner only");
            LCSettingsSwitchInCell(cell, nil, self,
                @selector(devChannelToggled:), LCUpdaterDevChannelEnabled(),
                LCLocalized(@"Dev Channel"));
            return cell;
        }
        // Row 2 (only when a newer version has notes): full release notes.
        // The Current Version row and the Install row moved into the
        // header card (1.5.0); the install pill no longer sits in a cell.
        // The repo row is gone in 1.5.1: the repo is fixed to the default
        // and is not displayed or editable.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"notes"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"notes"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"doc.text" tint:LCUpdaterAccentColor()];
        cell.textLabel.text = LCLocalized(@"Release Notes");
        cell.textLabel.textColor = LCUpdaterAccentColor();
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
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ghaccount"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"person" tint:LCUpdaterAccentColor()];
            cell.textLabel.text = LCLocalized(@"Account");
            NSString *account = [[LCUpdaterService sharedService] gitHubAccount];
            cell.detailTextLabel.text = account.length ? account : LCLocalized(@"Not configured");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghtoken"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ghtoken"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"lock" tint:LCUpdaterAccentColor()];
            cell.textLabel.text = LCLocalized(@"Token");
            cell.detailTextLabel.text =
                _cachedGitHubTokenSummaryKnown
                    ? _cachedGitHubTokenSummary : nil;
            cell.detailTextLabel.textColor =
                _cachedGitHubTokenFallback
                ? LCUpdaterTileOrangeColor() : LCUpdaterSecondaryTextColor();
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 2) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghedit"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ghedit"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"pencil" tint:LCUpdaterAccentColor()];
            cell.textLabel.text = LCLocalized(@"Edit");
            cell.textLabel.textColor = LCUpdaterAccentColor();
            return cell;
        }
        if (indexPath.row == 3) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghverify"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"ghverify"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"checkmark.shield" tint:LCUpdaterAccentColor()];
            cell.textLabel.text = _verifyingGitHub ? LCLocalized(@"Verifying connection…") : LCLocalized(@"Verify");
            cell.textLabel.textColor = LCUpdaterAccentColor();
            // 1.5.6: no explanatory subtitle — the title is the action, and
            // the verify result (when there is one) is the subtitle. The
            // full Token explanation lives on the "About Tokens" row.
            cell.detailTextLabel.text = _githubVerifyMessage.length ? _githubVerifyMessage : nil;
            cell.selectionStyle = _verifyingGitHub ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault;
            // Busy spinner like the Sync Now row
            // (route-D m15); cleared explicitly so a
            // reused cell cannot keep spinning.
            if (_verifyingGitHub) {
                UIActivityIndicatorView *spinner =
                    [[UIActivityIndicatorView alloc]
                        initWithActivityIndicatorStyle:
                            UIActivityIndicatorViewStyleMedium];
                [spinner startAnimating];
                cell.accessoryView = spinner;
            } else {
                cell.accessoryView = nil;
            }
            cell.accessoryType = UITableViewCellAccessoryNone;
            return cell;
        }
        if (indexPath.row == 4) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ghclear"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"ghclear"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"trash" tint:LCUpdaterDangerColor()];
            cell.textLabel.text = LCLocalized(@"Clear");
            cell.textLabel.textColor = LCUpdaterDangerColor();
            cell.textLabel.textAlignment = NSTextAlignmentNatural;
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"tokinfo"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"tokinfo"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"info.circle" tint:LCUpdaterAccentColor()];
        cell.textLabel.text = LCLocalized(@"About Tokens");
        cell.textLabel.textColor = LCUpdaterAccentColor();
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 3) {
        // 1.5.17: Downloads — open the Downloads page, or pick how many
        // archived IPAs to keep per app (0-3 since 1.5.18, default 2). Both rows are
        // functional, not display-only.
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"downloads2"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"downloads2"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.down" tint:LCUpdaterTilePurpleColor()];
            cell.textLabel.text = LCLocalized(@"Downloads & Storage");
            cell.detailTextLabel.text = LCUpdaterDownloadsCompactSummary();
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            return cell;
        }
        if (indexPath.row == 2) {
            // Multi-thread range download for large IPAs (default
            // ON; servers that reject ranges fall back to the
            // single connection automatically).
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"multithread"];
            cell.backgroundColor = LCUpdaterPaperColor();
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"multithread"];
                cell.backgroundColor = LCUpdaterPaperColor();
            }
            [self styleSettingsCell:cell];
            [self setSettingsRowIcon:cell symbol:@"arrow.triangle.branch" tint:LCUpdaterAccentColor()];
            cell.textLabel.text = LCLocalized(@"Multi-Thread Download");
            LCSettingsSwitchInCell(cell, nil, self,
                @selector(multiThreadDownloadToggled:), LCUpdaterMultiThreadDownloadEnabled(),
                LCLocalized(@"Multi-Thread Download"));
            return cell;
        }
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"archivekeep2"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"archivekeep2"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"tray.and.arrow.down" tint:LCUpdaterTileOrangeColor()];
        cell.textLabel.text = LCLocalized(@"Keep IPAs");
        cell.detailTextLabel.text =
            LCLocalized(@"Keep downloaded packages");
        LCSettingsSwitchInCell(cell, nil, self,
            @selector(keepIPAsToggled:),
            LCUpdaterAppArchiveKeepCount() > 0,
            LCLocalized(@"Keep IPAs"));
        return cell;
    }
    if (indexPath.section == 13) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"entrymode2"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"entrymode2"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"rectangle.3.group" tint:LCUpdaterSecondaryTextColor()];
        cell.textLabel.text = LCLocalized(@"Entry Mode");
        NSString *entryLabel =
            LCUpdaterEntryModeLabel(LCUpdaterEntryModeGet());
        if ([[LCUpdaterUI sharedUI] entryFallbackActive]) {
            entryLabel = [NSString stringWithFormat:@"%@ (%@)",
                entryLabel, LCLocalized(@"Fallback")];
            cell.detailTextLabel.textColor =
                LCUpdaterTileOrangeColor();
        } else {
            // Explicit reset: reused cell must not keep
            // the fallback orange after it clears.
            cell.detailTextLabel.textColor =
                LCUpdaterSecondaryTextColor();
        }
        cell.detailTextLabel.text = entryLabel;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 10) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"translation2"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"translation2"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"character.book.closed" tint:LCUpdaterTileBlueColor()];
        cell.textLabel.text = LCLocalized(@"Translation");
        cell.detailTextLabel.text =
            _cachedTranslationEntrySummary;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 11) {
        // Main page entry: subtitle scope line (prototype);
        // inside, Language row with right-side value.
        BOOL entryRow = _settingsPage == 0;
        NSString *identifier = entryRow
            ? @"interfaceentry" : @"language";
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:identifier];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:entryRow
                    ? UITableViewCellStyleSubtitle
                    : UITableViewCellStyleValue1
              reuseIdentifier:identifier];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell
                          symbol:entryRow ? @"paintpalette" : @"globe"
                            tint:entryRow
                                ? LCUpdaterSecondaryTextColor()
                                : LCUpdaterAccentColor()];
        cell.textLabel.text = LCLocalized(
            entryRow ? @"Interface" : @"Language");
        if (entryRow) {
            cell.detailTextLabel.text =
                LCLocalized(@"Language · Entry Mode");
        } else {
            NSString *override =
                [[NSUserDefaults standardUserDefaults]
                    stringForKey:LCUpdaterLanguageDefaultsKey];
            cell.detailTextLabel.text = !override.length
                ? LCLocalized(@"System")
                : ([override.lowercaseString hasPrefix:@"en"]
                    ? @"English" : @"中文");
        }
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 14) {
        // Cloud Sync (#35): status detail mirrors the sync page —
        // Off, last sync time, or Failed.
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cloudsync2"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"cloudsync2"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        LCUpdaterGistSync *sync = [LCUpdaterGistSync sharedSync];
        BOOL syncFailed = sync.enabled && sync.lastErrorText.length > 0;
        [self setSettingsRowIcon:cell symbol:@"icloud" tint:syncFailed ? LCUpdaterDangerColor() : LCUpdaterTileBlueColor()];
        // Main entry named for its subpage scope
        // (Cloud Sync + Back Up + Restore).
        cell.textLabel.text = LCLocalized(@"Cloud Sync");
        cell.detailTextLabel.text = !sync.enabled
            ? LCLocalized(@"Off")
            : (syncFailed ? LCLocalized(@"Failed")
                : (sync.lastSyncDate ? LCFormatDateTime(sync.lastSyncDate)
                                     : LCLocalized(@"On")));
        // Explicit both ways: reused cell must not keep
        // the failure red after sync recovers.
        cell.detailTextLabel.textColor = syncFailed
            ? LCUpdaterDangerColor()
            : LCUpdaterSecondaryTextColor();
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 5) {
        // 1.5.6: no subtitles — the row titles are the actions. Tapping a
        // row shows a short explanation alert first, then the file picker
        // (see confirmExportConfigBackup / confirmImportConfigBackup).
        BOOL isBackup = (indexPath.row == 0);
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:isBackup ? @"cfgbackup" : @"cfgrestore"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:isBackup ? @"cfgbackup" : @"cfgrestore"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:isBackup ? @"square.and.arrow.up" : @"square.and.arrow.down" tint:LCUpdaterAccentColor()];
        cell.textLabel.text = LCLocalized(isBackup ? @"Back Up" : @"Restore");
        cell.textLabel.textColor = LCUpdaterAccentColor();
        return cell;
    }
    if (indexPath.section == 7) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"notify"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"notify"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"bell.badge" tint:LCUpdaterDangerColor()];
        cell.textLabel.text = LCLocalized(@"Alerts");
        BOOL notifyEnabled = LCUpdaterNotifyUpdatesEnabled();
        BOOL notifyUnauthorized = notifyEnabled &&
            _notifyAuthorizationKnown && !_notifyAuthorized;
        cell.detailTextLabel.text = notifyUnauthorized
            ? LCLocalized(@"Notifications Are Off")
            : LCLocalized(@"Update notifications");
        // ON-but-unauthorized shows OFF: turning it on re-requests
        // permission instead of silently staying enabled-but-dead.
        UISwitch *notifySwitch = LCSettingsSwitchInCell(cell, nil, self,
            @selector(notifyUpdatesToggled:),
            notifyEnabled && !notifyUnauthorized,
            LCLocalized(@"Alerts"));
        // Reconfigure must not re-enable the switch while a
        // permission request is in flight (the helper resets
        // enabled=YES for reuse).
        notifySwitch.enabled = !_notifyPermissionInFlight;
        return cell;
    }
    if (indexPath.section == 12) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"followed"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"followed"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"star.fill" tint:LCUpdaterTileYellowColor()];
        cell.textLabel.text = LCLocalized(@"Followed Apps");
        [self refreshCountsIfStale];
        cell.detailTextLabel.text = _cachedCountsKnown
            ? [NSString stringWithFormat:@"%lu",
                  (unsigned long)_cachedFollowedCount]
            : nil;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 8) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"ignored"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"ignored"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"bell.slash" tint:LCUpdaterTileOrangeColor()];
        cell.textLabel.text = LCLocalized(@"Ignored Apps");
        [self refreshCountsIfStale];
        cell.detailTextLabel.text = _cachedCountsKnown
            ? [NSString stringWithFormat:@"%lu",
                  (unsigned long)_cachedIgnoredCount]
            : nil;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        return cell;
    }
    if (indexPath.section == 9) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"autocheck2"];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"autocheck2"];
            cell.backgroundColor = LCUpdaterPaperColor();
        }
        [self styleSettingsCell:cell];
        [self setSettingsRowIcon:cell symbol:@"clock" tint:LCUpdaterSecondaryTextColor()];
        cell.textLabel.text = LCLocalized(@"Auto Check");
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
        // Main entry named for its subpage scope
        // (Storage + View Log + Export Diagnostics).
        // No size summary: cached storage total on a
        // Diagnostics row reads as diagnostics size
        // (Hui 2026-12-27, 140 MB).
        BOOL entryRow = _settingsPage == 0 && isStorage;
        NSString *identifier = isLog ? @"log"
            : (entryRow ? @"diagnosticsentry2"
                : (isStorage ? @"storage" : @"diagnostics"));
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
        cell.backgroundColor = LCUpdaterPaperColor();
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:entryRow
                    ? UITableViewCellStyleSubtitle
                    : UITableViewCellStyleDefault
              reuseIdentifier:identifier];
        }
        [self styleSettingsCell:cell];
        if (entryRow) {
            cell.detailTextLabel.text =
                LCLocalized(@"Storage · Log · Export");
        }
        [self setSettingsRowIcon:cell
                          symbol:isLog ? @"doc.text.magnifyingglass"
                              : (entryRow ? @"stethoscope"
                                  : (isStorage ? @"internaldrive"
                                               : @"stethoscope"))
                            tint:entryRow
                                ? LCUpdaterTileBlueColor()
                                : LCUpdaterAccentColor()];
        cell.textLabel.text = LCLocalized(isLog ? @"View Log"
            : (entryRow ? @"Diagnostics"
                : (isStorage ? @"Storage"
                             : @"Export Diagnostics")));
        cell.textLabel.textColor = entryRow
            ? LCUpdaterInkColor() : LCUpdaterAccentColor();
        cell.accessoryType = (isLog || isStorage)
            ? UITableViewCellAccessoryDisclosureIndicator
            : UITableViewCellAccessoryNone;
        return cell;
    }
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"about"];
    cell.backgroundColor = LCUpdaterPaperColor();
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"about"];
        cell.backgroundColor = LCUpdaterPaperColor();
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
    LCLogDebug(@"Settings tap page=%ld display=%ld,%ld logical=%ld,%ld nav=%@ top=%@ transition=%@",
        (long)_settingsPage, (long)displayIndexPath.section,
        (long)displayIndexPath.row, (long)indexPath.section,
        (long)indexPath.row,
        self.navigationController ? @"yes" : @"nil",
        self.navigationController.topViewController == self
            ? @"self" : NSStringFromClass(
                [self.navigationController.topViewController class]),
        self.transitionCoordinator ? @"yes" : @"no");
    if (indexPath.section == 23) {
        LCUpdaterSelfUpdateInfo *info =
            [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
        if (_checkingUpdate) return;
        if (info.isNewer) {
            [self installPluginUpdate];
        } else {
            [self checkPluginUpdate];
        }
        return;
    }
    if (indexPath.section == 20) { [self pushSettingsPage:1]; return; }
    if (indexPath.section == 22) { [self pushSettingsPage:4]; return; }
    if (_settingsPage == 0 && indexPath.section == 11) {
        [self pushSettingsPage:2]; return;
    }
    if (_settingsPage == 0 && indexPath.section == 14) {
        [self pushSettingsPage:3]; return;
    }
    if (_settingsPage == 0 && indexPath.section == 6) {
        [self pushSettingsPage:5]; return;
    }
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
        LCUpdaterDownloadsViewController *page = [[LCUpdaterDownloadsViewController alloc] initWithStyle:UITableViewStyleGrouped];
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
                initWithStyle:UITableViewStyleGrouped];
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
                initWithStyle:UITableViewStyleGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 12) {
        LCUpdaterFollowedAppsViewController *page =
            [[LCUpdaterFollowedAppsViewController alloc]
                initWithStyle:UITableViewStyleGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 8) {
        LCUpdaterIgnoredAppsViewController *page =
            [[LCUpdaterIgnoredAppsViewController alloc]
                initWithStyle:UITableViewStyleGrouped];
        [self.navigationController pushViewController:page animated:YES];
        return;
    }
    if (indexPath.section == 1 && indexPath.row == 2) {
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
        LCUpdaterAboutTokensViewController *page =
            [[LCUpdaterAboutTokensViewController alloc]
                initWithStyle:UITableViewStyleGrouped];
        [self.navigationController pushViewController:page animated:YES];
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
            ? LCLocalized(@"None")
            : (value == 1 ? LCLocalized(@"1 IPA")
                          : LCLocalizedFormat(@"%lu IPAs",
                                              (unsigned long)value))];
    }
    __weak typeof(self) weakSelf = self;
    __block __weak LCUpdaterChoiceViewController *weakChoice = nil;
    // Legacy values can exceed the 0-3 options; reset
    // clamps to the last option like the initial index.
    __block NSInteger appliedKeepCount = (NSInteger)current;
    LCUpdaterChoiceViewController *choice = [[LCUpdaterChoiceViewController alloc]
        initWithTitle:LCLocalized(@"Keep IPAs")
               footer:LCLocalized(@"None deletes every downloaded IPA after install, installed or not.")
              options:labels
        selectedIndex:(NSInteger)MIN(current, 3)
             onSelect:^(NSInteger index) {
                 void (^apply)(void) = ^{
                     appliedKeepCount = index;
                     NSUserDefaults *defaults =
                         [NSUserDefaults standardUserDefaults];
                     [defaults setObject:@(index)
                                  forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
                     [[LCUpdaterAppDownloadManager sharedManager] pruneArchivesNow];
                     [weakSelf.tableView reloadData];
                 };
                 if (index >= appliedKeepCount) {
                     apply();
                     return;
                 }
                 // Lowering prunes stored archives at once:
                 // confirm before deleting anything.
                 UIAlertController *alert = [UIAlertController
                     alertControllerWithTitle:LCLocalized(@"Keep Fewer IPAs?")
                                      message:LCLocalized(@"Archived IPAs above the new limit will be deleted now.")
                               preferredStyle:UIAlertControllerStyleAlert];
                 [alert addAction:[UIAlertAction
                     actionWithTitle:LCLocalized(@"Cancel")
                               style:UIAlertActionStyleCancel
                             handler:^(__unused UIAlertAction *a) {
                                 [weakChoice resetSelectionToIndex:MIN(appliedKeepCount, 3)];
                             }]];
                 [alert addAction:[UIAlertAction
                     actionWithTitle:LCLocalized(@"Delete")
                               style:UIAlertActionStyleDestructive
                             handler:^(__unused UIAlertAction *a) {
                                 apply();
                             }]];
                 UIViewController *host = weakChoice ?: weakSelf;
                 if (host) {
                     LCUpdaterPresentFromHost(host, alert);
                 } else {
                     [weakChoice resetSelectionToIndex:MIN(appliedKeepCount, 3)];
                 }
             }];
    weakChoice = choice;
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
        // Persist now: a restart (or kill) right after the
        // pick must not resurrect the old language.
        [defaults synchronize];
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
    if (_notifyPermissionInFlight) {
        [self.tableView reloadData];
        return;
    }
    LCUpdaterLightHaptic();
    if (!toggle.on) {
        LCUpdaterSetNotifyUpdatesEnabled(NO);
        LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                       LCUpdaterToastStyleSuccess);
        return;
    }
    // Permission is requested only here, when the user turns the
    // toggle on — never from a background check or config restore.
    _notifyPermissionInFlight = YES;
    toggle.enabled = NO;
    __weak typeof(self) weakSelf = self;
    LCUpdaterRequestUpdateNotificationPermission(^(BOOL granted) {
        if (!granted) {
            LCUpdaterSetNotifyUpdatesEnabled(NO);
            LCUpdaterTokenViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_notifyPermissionInFlight = NO;
            controller->_notifyAuthorizationKnown = YES;
            controller->_notifyAuthorized = NO;
            [controller.tableView reloadData];
            LCUpdaterNotifyHaptic(NO);
            LCUpdaterShowToastOnController(controller,
                LCLocalized(@"Allow notifications for LiveContainer in system Settings to receive update alerts."),
                LCUpdaterToastStyleWarning);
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
            controller->_notifyPermissionInFlight = NO;
            controller->_notifyAuthorizationKnown = YES;
            controller->_notifyAuthorized = presentable;
            [controller.tableView reloadData];
            if (!presentable) {
                LCUpdaterNotifyHaptic(NO);
                LCUpdaterShowToastOnController(controller,
                    LCLocalized(@"Allow notifications for LiveContainer in system Settings to receive update alerts."),
                    LCUpdaterToastStyleWarning);
            }
        });
    });
}
- (void)fallbackSourceToggled:(UISwitch *)toggle {
    LCUpdaterSetFallbackSourceEnabled(toggle.on);
    LCUpdaterLightHaptic();
    LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                   LCUpdaterToastStyleSuccess);
}
- (void)keepIPAsToggled:(UISwitch *)toggle {
    [[NSUserDefaults standardUserDefaults]
        setObject:@(toggle.on ? 2 : 0)
           forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
    [[LCUpdaterAppDownloadManager sharedManager]
        pruneArchivesNow];
}
- (void)multiThreadDownloadToggled:(UISwitch *)toggle {
    LCUpdaterSetMultiThreadDownloadEnabled(toggle.on);
    LCUpdaterLightHaptic();
    LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                   LCUpdaterToastStyleSuccess);
}
- (void)betaChannelToggled:(UISwitch *)toggle {
    [[NSUserDefaults standardUserDefaults] setBool:toggle.on
                                            forKey:LCUpdaterBetaChannelDefaultsKey];
    LCUpdaterLightHaptic();
    LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                   LCUpdaterToastStyleSuccess);
    // Re-check immediately so the offered build matches the channel.
    // Mid-check toggles queue one follow-up check instead of letting
    // the in-flight (old-channel) result present.
    if (!_checkingUpdate) {
        [self checkPluginUpdate];
    }
    // Mid-check: the updater discards the old-channel result and
    // re-runs itself; this completion then carries the new result.
}
- (void)devChannelToggled:(UISwitch *)toggle {
    [[NSUserDefaults standardUserDefaults] setBool:toggle.on
                                            forKey:LCUpdaterDevChannelDefaultsKey];
    LCUpdaterLightHaptic();
    LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                   LCUpdaterToastStyleSuccess);
    if (!_checkingUpdate) {
        [self checkPluginUpdate];
    }
}
- (void)checkPluginUpdate {
    _checkingUpdate = YES;
    _statusMessage = LCLocalized(@"Checking for Updates…");
    [self refreshHeaderCard];
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    // Checking toast only when the check actually takes a
    // moment: a fast check goes straight to the result
    // toast. 0.35s, not 1s — at 1s the feedback itself
    // felt late (Hui 2026-12-26), and the result toast
    // now preempts the progress toast instead of
    // queueing behind it.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterTokenViewController *controller = weakSelf;
        if (controller && controller->_checkingUpdate) {
            LCUpdaterShowToastOnControllerWithOperation(controller,
                LCLocalized(@"Checking for Updates…"),
                LCUpdaterToastStyleProgress,
                @"plugin-update-check");
        }
    });
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:YES completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) {
            LCUpdaterToastEndProgress(@"plugin-update-check");
            return;
        }
        controller->_checkingUpdate = NO;
        if (error) {
            controller->_lastCheckFailed = YES;
            LCUpdaterNotifyHaptic(NO);
            controller->_statusMessage = LCUpdaterLocalizedErrorMessage(error);
            [controller refreshHeaderCard];
            [controller.tableView reloadData];
            // Header status already shows the failure;
            // toast the reason instead of a duplicate card.
            LCUpdaterShowToastOnControllerWithOperation(controller,
                LCUpdaterLocalizedErrorMessage(error) ?:
                    LCLocalized(@"Update Check Failed"),
                LCUpdaterToastStyleWarning,
                @"plugin-update-check");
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
            LCUpdaterToastEndProgress(@"plugin-update-check");
            LCUpdaterPresentPluginUpdate(controller);
            return;
        }
        LCUpdaterNotifyHaptic(YES);
        controller->_statusMessage = LCLocalizedFormat(@"Version %@ is up to date.", LCUpdaterVersion);
        [controller refreshHeaderCard];
        [controller.tableView reloadData];
        // Short toast: the full version (a long dev string)
        // already sits in the Settings header card.
        LCUpdaterShowToastOnControllerWithOperation(controller,
            LCLocalized(@"Up to date"),
            LCUpdaterToastStyleSuccess,
            @"plugin-update-check");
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
    if (_exportingDiagnostics) {
        return;
    }
    _exportingDiagnostics = YES;
    // Capture main-thread values first; the gather below
    // (installed-app scan fallback, tweak/archive directory
    // scans, log read, sanitizing, file write) used to run
    // synchronously on the main thread and hitch the page.
    // It now runs on a background queue and only the
    // share/alert presentation returns to main.
    NSString *iosVersion =
        [UIDevice currentDevice].systemVersion ?: @"";
    NSDictionary *hostInfo = [NSBundle mainBundle].infoDictionary;
    NSString *hostBundleId =
        [NSBundle mainBundle].bundleIdentifier ?: @"";
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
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
        NSISO8601DateFormatter *iso = [[NSISO8601DateFormatter alloc] init];
        NSString *bundle = LCUpdaterDiagnosticsBundleText(@{
            @"pluginVersion": LCUpdaterVersion ?: @"",
            @"exportedAt": [iso stringFromDate:[NSDate date]],
            @"iosVersion": iosVersion,
            @"deviceModel": deviceModel ?: @"",
            @"hostBundleIdentifier": hostBundleId,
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
        NSString *path = LCUpdaterExportStagingFilePath(
            @"LCAppUpdater-Diagnostics.txt");
        NSError *error = nil;
        BOOL written = path && [bundle writeToFile:path
                                atomically:YES
                                  encoding:NSUTF8StringEncoding
                                     error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTokenViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_exportingDiagnostics = NO;
            if (!written) {
                LCUpdaterCleanupExportStagingFile(path);
                [controller showConfigBackupAlertWithTitle:
                        LCLocalized(@"Export Failed")
                    message:LCLocalized(
                        @"Could not create the diagnostics file.")
                    success:NO];
                return;
            }
            UIActivityViewController *share =
                [[UIActivityViewController alloc]
                    initWithActivityItems:
                        @[[NSURL fileURLWithPath:path]]
                    applicationActivities:nil];
            // iPad popover anchor: Export row on Diagnostics page.
            NSIndexPath *rowPath =
                [NSIndexPath indexPathForRow:2 inSection:0];
            share.popoverPresentationController.sourceView =
                controller.tableView;
            share.popoverPresentationController.sourceRect =
                [controller.tableView rectForRowAtIndexPath:rowPath];
            share.completionWithItemsHandler =
                ^(__unused UIActivityType activityType,
                  __unused BOOL completed,
                  __unused NSArray *returnedItems,
                  __unused NSError *activityError) {
                    LCUpdaterCleanupExportStagingFile(path);
                };
            LCUpdaterPresentFromHost(controller, share);
        });
    });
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
    if (_exportingConfig) {
        return;
    }
    _exportingConfig = YES;
    __weak typeof(self) weakSelf = self;
    // Collect + sanitize + serialize + write off-main:
    // whitelisted containers can be megabytes (bindings,
    // follows, aliases) and this ran on the tap. Only the
    // picker/alert presentation returns to main.
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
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
        if ([key isEqualToString:LCUpdaterTweakSourcesDefaultsKey]) {
            // Whole-package store like bindings: a source URL
            // carrying credentials (or a bare credential in a
            // future field) must not ride into the exported
            // file, which users share and store in cloud
            // drives. Ordinary source URLs pass unchanged.
            NSUInteger dropped = 0;
            value = LCUpdaterSanitizedTweakSources(value,
                                                   &dropped);
            if (dropped) {
                LCLogWarn(@"Config backup export: dropped "
                             @"%lu tweak source(s) that failed "
                             @"sanitization (credential-bearing "
                             @"URL, schema, or unsafe path)",
                             (unsigned long)dropped);
            }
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
    NSString *path = LCUpdaterExportStagingFilePath(
        @"LCAppUpdater.json");
    BOOL written = data && path &&
        [data writeToFile:path options:NSDataWritingAtomic error:&error];
    dispatch_async(dispatch_get_main_queue(), ^{
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_exportingConfig = NO;
        if (!written) {
            LCUpdaterCleanupExportStagingFile(path);
            [controller showConfigBackupAlertWithTitle:LCLocalized(@"Backup Failed") message:LCLocalized(@"Could not create the backup file.") success:NO];
            return;
        }
        NSURL *fileURL = [NSURL fileURLWithPath:path];
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[fileURL] asCopy:YES];
        controller->_pendingConfigExportPath = path;
        controller->_configBackupMode = 1;
        picker.delegate = controller;
        LCUpdaterPresentFromHost(controller, picker);
    });
    });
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
    if (_restoringConfig) {
        return;
    }
    _restoringConfig = YES;
    __weak typeof(self) weakSelf = self;
    // Read + parse (up to the 16 MB cap) + sanitize/merge
    // off-main into an ordered plan; main only applies the
    // plan (defaults + locked stores) and the UI side
    // effects, in the original order.
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    void (^failWithKey)(NSString *) = ^(NSString *messageKey) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTokenViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_restoringConfig = NO;
            [controller showConfigBackupAlertWithTitle:LCLocalized(@"Restore Failed") message:LCLocalized(messageKey) success:NO];
        });
    };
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
        failWithKey(oversized ? @"Not a valid LCAppUpdater backup file" : @"Could not read the backup file.");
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
        failWithKey(@"Not a valid LCAppUpdater backup file");
        return;
    }
    // Ordered apply plan: {key, value} writes, {key, remove}
    // removals, applied on main in backup iteration order.
    NSMutableArray<NSDictionary *> *plan = [NSMutableArray array];
    NSDictionary<NSString *, Class> *allowed = LCConfigBackupWhitelist();
    NSUInteger restored = 0;
    __block BOOL needsRelaunchNote = NO;
    __block BOOL languageRestored = NO;
    __block BOOL nativeTabRestored = NO;
    NSString *restoredEntryMode = nil;
    __block BOOL archiveKeepChanged = NO;
    __block NSNumber *restoredArchiveKeep = nil;
    __block BOOL archiveKeepRemoved = NO;
    __block NSUInteger preRestoreKeep = 0;
    __block NSUInteger effectiveKeep = 0;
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
            if ([key isEqualToString:
                     LCUpdaterAppArchiveKeepCountDefaultsKey]) {
                archiveKeepRemoved = YES;
            }
            [plan addObject:@{@"key": key, @"remove": @YES}];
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
        if ([key isEqualToString:LCUpdaterTweakSourcesDefaultsKey]) {
            // Same sanitizer as export: a crafted backup must
            // not plant unvalidated registry keys/values (or
            // credential-bearing URLs) the export side would
            // have refused to write.
            NSUInteger dropped = 0;
            value = LCUpdaterSanitizedTweakSources(value,
                                                   &dropped);
            if (dropped) {
                LCLogWarn(@"Config restore: dropped %lu "
                             @"tweak source(s) that failed "
                             @"sanitization (credential-bearing "
                             @"URL, schema, or unsafe path)",
                             (unsigned long)dropped);
            }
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
        [plan addObject:@{@"key": key, @"value": value}];
        restored++;
        if ([key isEqualToString:
                 LCUpdaterAppArchiveKeepCountDefaultsKey] &&
            [value isKindOfClass:[NSNumber class]]) {
            restoredArchiveKeep = value;
        }
        if ([key isEqualToString:LCUpdaterEntryModeDefaultsKey]) {
            restoredEntryMode = value;
        }
        noteRestoredKey(key);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
    void (^applyRestore)(void) = ^{
    _restoringConfig = NO;
    if (restored == 0) {
        [self showConfigBackupAlertWithTitle:LCLocalized(@"Restore Failed") message:LCLocalized(@"Not a valid LCAppUpdater backup file") success:NO];
        return;
    }
    // Apply the plan in order: locked stores through their
    // locked entry points, everything else defaults.
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSDictionary *op in plan) {
        NSString *key = op[@"key"];
        BOOL remove = [op[@"remove"] boolValue];
        id value = remove ? nil : op[@"value"];
        if ([key isEqualToString:LCUpdaterAppBindingsDefaultsKey]) {
            [[LCUpdaterService sharedService]
                restoreAppBindings:value];
        } else if ([key isEqualToString:
                        @"LCAppUpdaterInstalledReleaseAliases"] ||
                   [key isEqualToString:
                        @"LCAppUpdaterReleaseAliasUnlinked"]) {
            LCUpdaterRestoreInstalledReleaseAliasStore(key, value);
        } else if (remove) {
            [defaults removeObjectForKey:key];
        } else {
            [defaults setObject:value forKey:key];
        }
    }
    [self invalidateEntrySummariesCache];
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
    // Prune only on an actual lowering (confirmed above):
    // restoring the same/higher keep must not delete IPAs
    // as a side effect of an unrelated config restore.
    if (archiveKeepChanged && effectiveKeep < preRestoreKeep) {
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
    __weak typeof(self) weakPage = self;
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(__unused LCUpdaterSnapshot *snapshot) {
        LCUpdaterTokenViewController *controller = weakPage;
        if (controller) { [controller.tableView reloadData]; }
        if (sourcesOrBindingsRestored) {
            // Post-refresh snapshot: seed pending baselines and
            // evaluate against the restored configuration.
            LCUpdaterEvaluateUpdateNotification();
        }
    }];
    [self.tableView reloadData];
    NSString *message = LCLocalizedFormat(@"Items restored: %lu.", (unsigned long)restored);
    if (archiveKeepChanged && effectiveKeep < preRestoreKeep) {
        message = LCUpdaterJoinSentences(message, LCLocalized(
            @"Archived IPAs above the new limit were deleted."));
    }
    if (needsRelaunchNote) {
        message = LCUpdaterJoinSentences(message, LCLocalized(@"Language applies the next time the plugin is opened."));
    }
    [self showConfigBackupAlertWithTitle:LCLocalized(@"Config Restored") message:message success:YES];
    };
    preRestoreKeep = LCUpdaterAppArchiveKeepCount();
    effectiveKeep = archiveKeepRemoved
        ? LCUpdaterNormalizeAppArchiveKeepCount(nil)
        : (restoredArchiveKeep
               ? restoredArchiveKeep.unsignedIntegerValue
               : preRestoreKeep);
    if (restored > 0 && archiveKeepChanged &&
        effectiveKeep < preRestoreKeep) {
        // Lowering keep deletes archived IPAs (keep=0: all
        // of them). Confirm before applying anything;
        // Cancel aborts the whole restore.
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Keep Fewer IPAs?")
                             message:LCLocalizedFormat(
                @"Restoring this backup sets Keep IPAs to %lu "
                 @"(now %lu). Archived IPAs above the new limit "
                 @"will be deleted now. Cancel stops the restore.",
                (unsigned long)effectiveKeep,
                (unsigned long)preRestoreKeep)
                      preferredStyle:UIAlertControllerStyleAlert];
        __weak typeof(self) weakPage = self;
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Cancel")
                      style:UIAlertActionStyleCancel
                    handler:^(__unused UIAlertAction *action) {
                        LCUpdaterTokenViewController *page = weakPage;
                        if (page) {
                            page->_restoringConfig = NO;
                        }
                    }]];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"Delete")
                      style:UIAlertActionStyleDestructive
                    handler:^(__unused UIAlertAction *action) {
                        applyRestore();
                    }]];
        LCUpdaterPresentFromHostWithResolution(self, alert,
            ^(BOOL presented) {
            if (!presented) {
                LCUpdaterTokenViewController *page = weakPage;
                if (page) {
                    page->_restoringConfig = NO;
                    [page showConfigBackupAlertWithTitle:
                              LCLocalized(@"Restore Failed")
                        message:LCLocalized(
                            @"Another operation is in progress. "
                             @"Please try again later.")
                        success:NO];
                }
            }
        });
        return;
    }
    applyRestore();
    });
    });
}

- (void)showConfigBackupAlertWithTitle:(NSString *)title message:(NSString *)message success:(BOOL)success {
    LCUpdaterNotifyHaptic(success);
    if (!success) {
        // Restore/export failures keep the card with their
        // detail; a toast expired before it could be read.
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:title message:message
                      preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction
            actionWithTitle:LCLocalized(@"OK")
                      style:UIAlertActionStyleDefault handler:nil]];
        LCUpdaterPresentResult(self, alert);
        return;
    }
    NSString *text = message.length
        ? [NSString stringWithFormat:@"%@: %@", title, message]
        : title;
    LCUpdaterShowToastOnController(self, text,
                                   LCUpdaterToastStyleSuccess);
}

#pragma mark - UIDocumentPickerDelegate (config backup / restore)

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (_configBackupMode == 1) {
        _configBackupMode = 0;
        LCUpdaterCleanupExportStagingFile(
            _pendingConfigExportPath);
        _pendingConfigExportPath = nil;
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
    LCUpdaterCleanupExportStagingFile(_pendingConfigExportPath);
    _pendingConfigExportPath = nil;
}

/// GitHub Access (1.5.9): edit / verify / clear, after dompling's
/// LCFloatingMenu GitHub page (AGPL — flow only, this code is our own).
/// The token is never shown in the table any more; it lives only in the
/// edit alert's secure field while the user types it.
- (void)showGitHubMessage:(NSString *)message success:(BOOL)success {
    // The verify result already shows in the page status;
    // the card was a duplicate. Toast the same text.
    LCUpdaterShowToastOnController(self, message,
        success ? LCUpdaterToastStyleSuccess
                : LCUpdaterToastStyleWarning);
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
        NSString *account = editor.textFields[0].text;
        // An empty token keeps the saved one; only a non-empty value
        // overwrites it. The field is cleared so the token never lingers
        // in the alert.
        NSString *token = editor.textFields[1].text;
        editor.textFields[1].text = @"";
        // Account + token write off-main (Keychain); the
        // consent/UI handling below runs on main with the
        // write result, in the original order.
        dispatch_async(
            dispatch_get_global_queue(
                QOS_CLASS_USER_INITIATED, 0), ^{
            // Token first: the account is only written once
            // the token outcome is known, so a declined /
            // dropped plaintext consent cannot leave a
            // half-saved account+old-token pair behind.
            NSInteger result = token.length
                ? [[LCUpdaterService sharedService]
                      setGitHubToken:token allowPlaintext:NO]
                : LCUpdaterTokenWriteKeychain;
            if (result != LCUpdaterTokenWriteNeedsPlaintextConsent) {
                [[LCUpdaterService sharedService]
                    setGitHubAccount:account];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) { return; }
        if (token.length) {
            if (result == LCUpdaterTokenWriteNeedsPlaintextConsent) {
                // C-12: queued presentation with a visible
                // failure state. The old fire-and-forget present
                // could be silently dropped (busy presenter /
                // no window), leaving the user believing the
                // token was saved when nothing was stored.
                controller->_githubVerifyMessage =
                    LCLocalized(@"Keychain unavailable — account and token not saved yet.");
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
                            LCLocalized(@"Account and token were not saved (Keychain unavailable).");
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
                                LCLocalized(@"Account and token were not saved (Keychain unavailable).");
                            [controller.tableView reloadData];
                            return;
                        }
                        dispatch_async(
                            dispatch_get_global_queue(
                                QOS_CLASS_USER_INITIATED, 0), ^{
                            NSInteger written =
                                [[LCUpdaterService sharedService]
                                    setGitHubToken:token
                                    allowPlaintext:YES];
                            if (written ==
                                LCUpdaterTokenWritePlaintextConsented) {
                                [[LCUpdaterService sharedService]
                                    setGitHubAccount:account];
                            }
                            dispatch_async(
                                dispatch_get_main_queue(), ^{
                                [controller
                                    invalidateEntrySummariesCache];
                                controller->_githubVerifyMessage =
                                    written ==
                                        LCUpdaterTokenWritePlaintextConsented
                                    ? nil
                                    : LCLocalized(@"Account and token were not saved (Keychain unavailable).");
                                [controller.tableView reloadData];
                            });
                        });
                    }]];
                LCUpdaterPresentResultWithHandlers(controller, consent, nil, ^{
                    controller->_githubVerifyMessage =
                        LCLocalized(@"Account and token were not saved (Keychain unavailable).");
                    [controller.tableView reloadData];
                });
                controller->_rateLimitText = nil;
                [controller invalidateEntrySummariesCache];
                [controller.tableView reloadData];
                return;
            }
        }
        // A changed token invalidates the last verify result and the
        // rate-limit line.
        controller->_githubVerifyMessage = nil;
        controller->_rateLimitText = nil;
        [controller invalidateEntrySummariesCache];
        [controller.tableView reloadData];
        LCUpdaterShowToastOnController(controller,
            LCLocalized(@"Credentials saved"),
            LCUpdaterToastStyleSuccess);
            });
        });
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
        dispatch_async(
            dispatch_get_global_queue(
                QOS_CLASS_USER_INITIATED, 0), ^{
            [[LCUpdaterService sharedService] setGitHubAccount:nil];
            NSInteger clearResult =
                [[LCUpdaterService sharedService]
                    setGitHubToken:nil allowPlaintext:NO];
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterTokenViewController *page = weakSelf;
                if (!page) { return; }
                [page invalidateEntrySummariesCache];
                page->_rateLimitText = nil;
                if (clearResult ==
                    LCUpdaterTokenWriteClearFailed) {
                    // The Keychain copy survived the clear
                    // (tombstone prevents resurrection and the
                    // delete retries on read): say so instead
                    // of reporting a clean clear.
                    page->_githubVerifyMessage = LCLocalized(
                        @"The saved token could not be removed "
                        @"from the Keychain. It will not be used, "
                        @"and removal will be retried.");
                    [page.tableView reloadData];
                    LCUpdaterShowToastOnController(
                        page, page->_githubVerifyMessage,
                        LCUpdaterToastStyleWarning);
                    return;
                }
                page->_githubVerifyMessage = nil;
                [page.tableView reloadData];
                LCUpdaterShowToastOnController(page,
                    LCLocalized(@"Credentials cleared"),
                    LCUpdaterToastStyleSuccess);
            });
        });
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
- (void)verifyGitHubConnection {
    if (_verifyingGitHub || self.presentedViewController) { return; }
    // Token presence probe off-main (Keychain); the flag
    // guards re-entry across it.
    _verifyingGitHub = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL hasToken =
            [[LCUpdaterService sharedService] gitHubToken].length > 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTokenViewController *host = weakSelf;
            if (!host) { return; }
            if (!hasToken) {
                host->_verifyingGitHub = NO;
                NSString *message = LCLocalized(@"Configure a token first, then verify the connection.");
                host->_githubVerifyMessage = message;
                [host.tableView reloadData];
                [host showGitHubMessage:message success:NO];
                return;
            }
            [host startGitHubVerification];
        });
    });
}
- (void)startGitHubVerification {
    _githubVerifyMessage = nil;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] checkGitHubTokenWithCompletion:^(BOOL valid, NSString *login, NSInteger remaining, NSInteger limit, NSDate *resetDate, NSError *error) {
        LCUpdaterTokenViewController *controller = weakSelf;
        if (!controller) { return; }
        controller->_verifyingGitHub = NO;
        NSString *message = nil;
        BOOL verifyOK = NO;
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
                verifyOK = YES;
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
        [controller showGitHubMessage:message success:verifyOK];
    }];
}
@end

