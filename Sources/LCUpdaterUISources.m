// LCAppUpdater — Sources tab UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"


#pragma mark - Sources tab

static LCUpdaterSourceHealth LCUpdaterSourceHealthForStatus(LCSourceStatus *status) {
    NSUInteger appCount = status.apps.count ?: status.appCount;
    if (status.errorMessage.length && appCount == 0) {
        return LCUpdaterSourceHealthFailed;
    }
    if (status.errorMessage.length || status.usedCache) {
        return LCUpdaterSourceHealthCached;
    }
    return LCUpdaterSourceHealthHealthy;
}

/// Compact relative time for source rows/footer: 2m / 3h / 5d,
/// no seconds precision.
static NSString *LCShortRelativeAgo(NSDate *date) {
    if (!date) { return nil; }
    NSTimeInterval elapsed = MAX(0, [[NSDate date] timeIntervalSinceDate:date]);
    if (elapsed < 3600) {
        return LCLocalizedFormat(@"%lum ago",
                                 (unsigned long)MAX(1, elapsed / 60));
    }
    if (elapsed < 86400) {
        return LCLocalizedFormat(@"%luh ago",
                                 (unsigned long)(elapsed / 3600));
    }
    return LCLocalizedFormat(@"%lud ago",
                             (unsigned long)(elapsed / 86400));
}

LCGitHubRepo *LCUpdaterRepoForStatus(LCSourceStatus *status) {
    if (!status.isGitHub || status.gitHubFullName.length == 0) {
        return nil;
    }
    for (LCGitHubRepo *repo in [[LCUpdaterService sharedService] gitHubRepos]) {
        if ([repo.fullName caseInsensitiveCompare:status.gitHubFullName] == NSOrderedSame) {
            return repo;
        }
    }
    return nil;
}

static void LCUpdaterConfirmSourceDeletion(UIViewController *host,
                                           LCSourceStatus *status,
                                           LCGitHubRepo *repo,
                                           void (^completion)(void)) {
    // Name the source being deleted: a generic title let a
    // swipe on the wrong row (or a duplicate-named source)
    // confirm against a different source than intended.
    // The origin line disambiguates same-named sources;
    // credentials/query never show (diagnostic origin).
    NSString *name = status.isGitHub
        ? (repo.displayName.length ? repo.displayName
           : (status.gitHubFullName.length
                  ? status.gitHubFullName : status.name))
        : (status.name.length ? status.name : status.url.host);
    if (!name.length) {
        name = status.isGitHub ? LCLocalized(@"this repository")
                               : LCLocalized(@"this source");
    }
    if (name.length > 80) {
        name = [[name substringToIndex:80]
            stringByAppendingString:@"…"];
    }
    NSString *title = LCLocalizedFormat(@"Delete %@?", name);
    NSString *origin = status.isGitHub
        ? (status.gitHubFullName.length
               ? status.gitHubFullName : name)
        : LCUpdaterDiagnosticSourceOrigin(status.url);
    NSString *detail = status.isGitHub
        ? LCLocalized(@"This only removes the repository from this plugin. It will no longer be checked for updates.")
        : LCLocalized(@"This address will also be removed from LiveContainer's source list.");
    NSString *message = origin.length &&
            ![origin isEqualToString:name]
        ? [NSString stringWithFormat:@"%@\n\n%@",
                                     origin, detail]
        : detail;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Delete") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        BOOL removed = NO;
        if (status.isGitHub) {
            LCGitHubRepo *target = repo ?: LCUpdaterRepoForStatus(status);
            if (target) {
                [[LCUpdaterService sharedService] removeGitHubRepo:target];
                removed = YES;
            }
        } else if (status.url) {
            [[LCUpdaterService sharedService] removeJSONSourceURL:status.url];
            removed = YES;
        }
        LCUpdaterShowToastOnController(host,
            removed ? LCLocalized(@"Source deleted")
                    : LCLocalized(@"This GitHub repository is no longer in the source list. Go back and refresh."),
            removed ? LCUpdaterToastStyleSuccess
                    : LCUpdaterToastStyleWarning);
        if (completion) {
            completion();
        }
    }]];
    LCUpdaterPresentFromHost(host, alert);
}

/// Reuse the cell's existing switch instead of allocating a
/// new UISwitch (+ target registration) on every dequeue.
static UISwitch *LCUpdaterReuseSwitch(UITableViewCell *cell, BOOL on,
                                      NSString *label, id target,
                                      SEL action) {
    UISwitch *toggle = [cell.accessoryView isKindOfClass:[UISwitch class]]
        ? (UISwitch *)cell.accessoryView : [[UISwitch alloc] init];
    [toggle removeTarget:nil action:NULL
        forControlEvents:UIControlEventValueChanged];
    [toggle addTarget:target action:action
        forControlEvents:UIControlEventValueChanged];
    toggle.on = on;
    toggle.accessibilityLabel = label;
    cell.accessoryView = toggle;
    return toggle;
}

@interface LCUpdaterSourceDetailViewController : UITableViewController
    <UISearchResultsUpdating, UISearchBarDelegate,
     UISearchControllerDelegate, UITableViewDataSourcePrefetching,
     UIGestureRecognizerDelegate>
- (instancetype)initWithStatus:(LCSourceStatus *)status repo:(LCGitHubRepo * _Nullable)repo;
@end

/// Fixed height for app/source rows (44pt tile + 10/10
/// padding, two single-line labels), mirroring Browse:
/// self-sizing measurement per row during scroll was
/// main-thread layout churn. Follows Dynamic Type via the
/// scaled label fonts; empty/info/manage rows keep
/// automatic sizing (few rows, multi-line detail).
static CGFloat LCUpdaterFixedAppRowHeight(void) {
    CGFloat text = LCScaledFont(16, UIFontWeightSemibold).lineHeight +
        2 + LCScaledFont(12, UIFontWeightRegular).lineHeight;
    return ceil(MAX(64, text + 20));
}

@interface LCUpdaterSourcesViewController : UITableViewController
- (void)removeSourceFromDisplay:(LCSourceStatus *)status;
- (void)removeSourcesFromDisplay:
        (NSArray<LCSourceStatus *> *)statuses;
@end

@implementation LCUpdaterSourcesViewController {
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UIRefreshControl *_refresh;
    NSString *_lastDisplaySignature; // C08
    // Manual-refresh spinner ownership, mirroring Browse.
    BOOL _manualRefreshInFlight;
    NSUInteger _manualRefreshGeneration;
    BOOL _provisionalSnapshot;
    NSUInteger _sourcesChangedGeneration;
    // Snapshot-apply gate state, mirroring Browse.
    LCUpdaterSnapshot *_pendingSnapshotApply;
    BOOL _pendingSnapshotProvisional;
    BOOL _snapshotApplyScheduled;
    BOOL _applyingPendingSnapshot;
    NSDate *_lastSnapshotApplyAt;
    CGFloat _cachedRowHeight;
    NSString *_cachedRowHeightCategory;
    // Notification-path work (sourcesChanged /
    // removeSourceFromDisplay) deferred while covered,
    // scrolling, or in a transition, coalesced like the
    // snapshot apply gate below.
    BOOL _pendingSourcesChanged;
    NSMutableArray<LCSourceStatus *> *_pendingRemovedStatuses;
    BOOL _notificationWorkScheduled;
    /// GitHub-token presence captured once per reload
    /// (numberOfSections): row count and cells must agree
    /// even if the token is set/cleared mid-reload.
    BOOL _statusTokenConfigured;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Manage");
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.rightBarButtonItem = LCSymbolBarItem(@"plus", LCLocalized(@"Add"), self, @selector(addSource));
    LCApplyCardSectionInset(self.tableView);
    [self.tableView registerClass:[LCUpdaterSourceCell class] forCellReuseIdentifier:@"src"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    if (!_snapshot) {
        // Cold start, mirroring Browse/Installed: paint
        // the disk caches provisionally, then a
        // TTL-respecting refresh. Without this Manage sat
        // on "No JSON Sources / No GitHub Repositories"
        // (counts 0) until some other page's refresh
        // published, however many sources were configured.
        __weak typeof(self) weakSelf = self;
        [[LCUpdaterService sharedService]
            loadCachedSnapshotWithCompletion:^(LCUpdaterSnapshot *cached) {
            LCUpdaterSourcesViewController *controller = weakSelf;
            if (cached) {
                [controller applyProvisionalSnapshot:cached];
            }
            [[LCUpdaterService sharedService]
                refreshAllIfNeededWithCompletion:^(LCUpdaterSnapshot *snapshot) {
                LCUpdaterSourcesViewController *inner = weakSelf;
                if (snapshot ==
                    [LCUpdaterService sharedService].latestSnapshot) {
                    [[LCUpdaterUI sharedUI]
                        updateBadgeWithSnapshot:snapshot];
                }
                [inner applySnapshot:snapshot];
            }];
        }];
    }
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(sourcesChanged) name:LCUpdaterSourcesDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(selfUpdateChanged) name:LCUpdaterSelfUpdateDidChangeNotification object:nil];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    [self refreshSelfUpdateBanner];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Deferred snapshot flush on the next runloop turn,
    // not inside the appearance frame (Browse parity).
    if (_pendingSnapshotApply && !_snapshotApplyScheduled) {
        _snapshotApplyScheduled = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterSourcesViewController *controller = weakSelf;
            if (!controller) { return; }
            controller->_snapshotApplyScheduled = NO;
            [controller flushPendingSnapshotApply];
            [controller flushPendingNotificationWork];
        });
    } else if (_pendingSourcesChanged ||
               _pendingRemovedStatuses.count) {
        [self scheduleNotificationWorkFlush];
    }
}
- (CGFloat)fixedRowHeight {
    NSString *category =
        self.traitCollection.preferredContentSizeCategory ?: @"";
    if (_cachedRowHeight > 0 &&
        [category isEqualToString:_cachedRowHeightCategory]) {
        return _cachedRowHeight;
    }
    _cachedRowHeight = LCUpdaterFixedAppRowHeight();
    _cachedRowHeightCategory = [category copy];
    return _cachedRowHeight;
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // Width + Dynamic Type/bold signature (route-D
    // m11): width alone kept the banner's old height
    // after a text-size change. No banner (no update)
    // stays a no-op instead of rebuilding nil per
    // layout pass.
    if (self.tableView.tableHeaderView &&
        LCTableHeaderNeedsRefresh(
            self.tableView, self.tableView.bounds.size.width)) {
        [self refreshSelfUpdateBanner];
    }
}
- (void)selfUpdateChanged {
    [self refreshSelfUpdateBanner];
}
- (void)refreshSelfUpdateBanner {
    UIView *banner = LCUpdaterMakeSelfUpdateBanner(self, self.tableView.bounds.size.width ?: self.view.bounds.size.width);
    LCSizeTableHeader(self.tableView, banner);
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)addSource {
    LCUpdaterPresentAddSource(self);
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
/// Notification-path gate (same shape as the snapshot
/// apply gate): synchronous full-copy + reloadData used
/// to run covered, mid-scroll, and inside transitions.
- (BOOL)notificationWorkCanRun {
    return [self snapshotApplyCanRun] &&
        !self.tableView.isDragging &&
        !self.tableView.isDecelerating &&
        !self.tableView.isTracking;
}
- (void)scheduleNotificationWorkFlush {
    if (_notificationWorkScheduled) {
        return;
    }
    _notificationWorkScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.45 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { return; }
        controller->_notificationWorkScheduled = NO;
        [controller flushPendingNotificationWork];
    });
    id<UIViewControllerTransitionCoordinator> coordinator =
        LCUpdaterHostTransitionCoordinator(self);
    if (coordinator) {
        [coordinator animateAlongsideTransition:nil
                                     completion:^(
            __unused id<UIViewControllerTransitionCoordinatorContext> ctx) {
            [weakSelf flushPendingNotificationWork];
        }];
    }
}
- (void)flushPendingNotificationWork {
    if (!_pendingSourcesChanged &&
        !_pendingRemovedStatuses.count) {
        return;
    }
    if (![self notificationWorkCanRun]) {
        // Covered in-window / scrolling: re-check on the
        // coalesced timer; off-window waits for appear.
        if (self.isViewLoaded && self.view.window) {
            [self scheduleNotificationWorkFlush];
        }
        return;
    }
    NSArray<LCSourceStatus *> *removed =
        [_pendingRemovedStatuses copy];
    [_pendingRemovedStatuses removeAllObjects];
    // One batched rebuild for the whole pending set:
    // per-status removal rebuilt library/matches/display
    // map + reloadData once per deleted source.
    [self removeSourcesFromDisplay:removed];
    if (_pendingSourcesChanged) {
        _pendingSourcesChanged = NO;
        [self applySourcesChangedDisplay];
    }
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    (void)scrollView;
    if (!decelerate) {
        [self flushPendingNotificationWork];
    }
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    (void)scrollView;
    [self flushPendingNotificationWork];
}
- (void)sourcesChanged {
    [_refresh beginRefreshing];
    // This spinner had no owner and no watchdog: it ended
    // only if a later applySnapshot happened to run, so a
    // lost/superseded publish spun it forever. Arm the
    // same bounded watchdog shape as manual refresh
    // (re-arm while the service is busy, 240 s cap, one
    // grace recheck); it never ends a manual spinner.
    NSUInteger generation = ++_sourcesChangedGeneration;
    [self armSourcesChangedWatchdogGeneration:generation
                                    startedAt:[NSDate date]
                                        delay:90
                              graceRechecked:NO];
    if (![self notificationWorkCanRun]) {
        _pendingSourcesChanged = YES;
        [self scheduleNotificationWorkFlush];
        return;
    }
    [self applySourcesChangedDisplay];
}
- (void)applySourcesChangedDisplay {
    if (_snapshot) {
        // Reflect the new configuration immediately:
        // deleted rows stay deleted and added sources get
        // a placeholder row instead of waiting for the
        // rebuild publish (an early-released base apply
        // used to resurrect the deleted row here).
        _snapshot = [self displaySnapshotForSnapshot:_snapshot
                                         provisional:_provisionalSnapshot];
        _lastDisplaySignature = nil;
        _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    }
    [self.tableView reloadData];
}

- (void)armSourcesChangedWatchdogGeneration:(NSUInteger)generation
                                  startedAt:(NSDate *)startedAt
                                      delay:(NSTimeInterval)delay
                            graceRechecked:(BOOL)graceRechecked {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller ||
            controller->_sourcesChangedGeneration != generation) {
            return;
        }
        NSTimeInterval elapsed =
            [[NSDate date] timeIntervalSinceDate:startedAt];
        if (elapsed < 240 &&
            ([LCUpdaterService sharedService].refreshInFlight ||
             [LCUpdaterService sharedService]
                 .singleSourceRefreshInFlight)) {
            [controller armSourcesChangedWatchdogGeneration:generation
                                                  startedAt:startedAt
                                                      delay:MIN(30.0, 240 - elapsed)
                                            graceRechecked:NO];
            return;
        }
        if (elapsed < 240 && !graceRechecked) {
            [controller armSourcesChangedWatchdogGeneration:generation
                                                  startedAt:startedAt
                                                      delay:MIN(2.0, 240 - elapsed)
                                            graceRechecked:YES];
            return;
        }
        [controller endRefreshingUnlessManualRefreshInFlight];
    });
}
- (void)removeSourceFromDisplay:(LCSourceStatus *)status {
    if (status) {
        [self removeSourcesFromDisplay:@[status]];
    }
}
- (void)removeSourcesFromDisplay:
        (NSArray<LCSourceStatus *> *)statuses {
    if (!_snapshot || !statuses.count) {
        return;
    }
    if (![self notificationWorkCanRun]) {
        if (!_pendingRemovedStatuses) {
            _pendingRemovedStatuses = [NSMutableArray array];
        }
        [_pendingRemovedStatuses addObjectsFromArray:statuses];
        [self scheduleNotificationWorkFlush];
        return;
    }
    BOOL (^matchesOne)(LCSourceStatus *, LCSourceStatus *) =
        ^BOOL(LCSourceStatus *item, LCSourceStatus *status) {
        if (item.isGitHub || status.isGitHub) {
            return item.isGitHub == status.isGitHub &&
                [item.gitHubFullName caseInsensitiveCompare:status.gitHubFullName] == NSOrderedSame;
        }
        NSString *itemKey = LCUpdaterCanonicalJSONSourceKey(item.url.absoluteString);
        NSString *statusKey = LCUpdaterCanonicalJSONSourceKey(status.url.absoluteString);
        return itemKey.length && statusKey.length
            ? [itemKey isEqualToString:statusKey]
            : [item.url.absoluteString isEqualToString:status.url.absoluteString];
    };
    BOOL (^matches)(LCSourceStatus *) = ^BOOL(LCSourceStatus *item) {
        for (LCSourceStatus *status in statuses) {
            if (matchesOne(item, status)) { return YES; }
        }
        return NO;
    };
    NSMutableArray<LCSourceStatus *> *json = [_snapshot.jsonStatuses mutableCopy] ?: [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *github = [_snapshot.gitHubStatuses mutableCopy] ?: [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *keepJSON = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *keepGitHub = [NSMutableArray array];
    for (LCSourceStatus *item in json) {
        if (!matches(item)) {
            [keepJSON addObject:item];
        }
    }
    for (LCSourceStatus *item in github) {
        if (!matches(item)) {
            [keepGitHub addObject:item];
        }
    }
    // Display-derived copy: displaySignature deliberately
    // NOT copied (contents differ from the sealed parent);
    // it takes the signature LRU fallback.
    // Counts must follow the deletion immediately, not at the
    // next publish: library is the kept enabled statuses' apps,
    // and matches sourced from the deleted source leave
    // updates/upToDate (updateCount = visible updates).
    NSMutableArray<LCSourceApp *> *library = [NSMutableArray array];
    for (LCSourceStatus *item in keepJSON) {
        if (item.enabled) { [library addObjectsFromArray:item.apps ?: @[]]; }
    }
    for (LCSourceStatus *item in keepGitHub) {
        if (item.enabled) { [library addObjectsFromArray:item.apps ?: @[]]; }
    }
    BOOL (^matchFromDeleted)(LCAppUpdateMatch *) =
        ^BOOL(LCAppUpdateMatch *match) {
        LCSourceApp *app = match.sourceApp;
        if (!app) { return NO; }
        for (LCSourceStatus *status in statuses) {
            if (status.isGitHub) {
                if (app.gitHubFullName.length &&
                    [app.gitHubFullName caseInsensitiveCompare:
                        status.gitHubFullName] ==
                        NSOrderedSame) {
                    return YES;
                }
                continue;
            }
            NSString *appKey =
                LCUpdaterCanonicalJSONSourceKey(app.sourceURL.absoluteString);
            NSString *statusKey =
                LCUpdaterCanonicalJSONSourceKey(status.url.absoluteString);
            BOOL hit = appKey.length && statusKey.length
                ? [appKey isEqualToString:statusKey]
                : [app.sourceURL.absoluteString
                      isEqualToString:status.url.absoluteString];
            if (hit) { return YES; }
        }
        return NO;
    };
    NSMutableArray<LCAppUpdateMatch *> *updates = [NSMutableArray array];
    for (LCAppUpdateMatch *match in _snapshot.updates ?: @[]) {
        if (!matchFromDeleted(match)) { [updates addObject:match]; }
    }
    NSMutableArray<LCAppUpdateMatch *> *upToDate = [NSMutableArray array];
    for (LCAppUpdateMatch *match in _snapshot.upToDate ?: @[]) {
        if (!matchFromDeleted(match)) { [upToDate addObject:match]; }
    }
    NSUInteger visibleUpdates = 0;
    for (LCAppUpdateMatch *match in updates) {
        if (!match.ignored) { visibleUpdates++; }
    }
    LCUpdaterSnapshot *display = [[LCUpdaterSnapshot alloc] init];
    display.installedApps = _snapshot.installedApps;
    display.unmatchedApps = _snapshot.unmatchedApps;
    display.updates = updates;
    display.upToDate = upToDate;
    display.library = library;
    display.jsonStatuses = keepJSON;
    display.gitHubStatuses = keepGitHub;
    display.refreshedAt = _snapshot.refreshedAt;
    display.updateCount = visibleUpdates;
    display.stateGeneration = _snapshot.stateGeneration;
    _snapshot = display;
    // Display no longer matches the last applied signature; a
    // re-added identical source must not be deduped away (C08).
    _lastDisplaySignature = nil;
    _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    [self.tableView reloadData];
}
/// Spinner ownership, mirroring Browse: only the manual
/// refresh that started it (its completion or watchdog)
/// may end it; an intermediate snapshot landing
/// mid-refresh must not stop it early.
- (void)endRefreshingUnlessManualRefreshInFlight {
    if (_manualRefreshInFlight) { return; }
    [_refresh endRefreshing];
}

/// Watchdog mirroring Browse: re-arm while the service
/// reports a refresh in flight, capped at 240 s, one
/// 2 s grace recheck on a quiet service.
- (void)armManualRefreshWatchdogGeneration:(NSUInteger)generation
                                 startedAt:(NSDate *)startedAt
                                     delay:(NSTimeInterval)delay
                           graceRechecked:(BOOL)graceRechecked {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller ||
            controller->_manualRefreshGeneration != generation ||
            !controller->_manualRefreshInFlight) { return; }
        NSTimeInterval elapsed =
            [[NSDate date] timeIntervalSinceDate:startedAt];
        if (elapsed < 240 &&
            ([LCUpdaterService sharedService].refreshInFlight ||
             [LCUpdaterService sharedService]
                 .singleSourceRefreshInFlight)) {
            [controller armManualRefreshWatchdogGeneration:generation
                                                 startedAt:startedAt
                                                     delay:MIN(30.0, 240 - elapsed)
                                           graceRechecked:NO];
            return;
        }
        if (elapsed < 240 && !graceRechecked) {
            [controller armManualRefreshWatchdogGeneration:generation
                                                 startedAt:startedAt
                                                     delay:MIN(2.0, 240 - elapsed)
                                           graceRechecked:YES];
            return;
        }
        controller->_manualRefreshInFlight = NO;
        [controller->_refresh endRefreshing];
        [controller.tableView reloadData];
    });
}

- (NSUInteger)beginManualRefreshOwnership {
    _manualRefreshInFlight = YES;
    NSUInteger generation = ++_manualRefreshGeneration;
    [self armManualRefreshWatchdogGeneration:generation
                                   startedAt:[NSDate date]
                                       delay:90
                             graceRechecked:NO];
    return generation;
}

/// Display copy reconciled with the configured source
/// list: statuses for sources no longer configured are
/// dropped (a stale/early-released base must not
/// resurrect a deleted row), and configured sources the
/// snapshot does not account for yet (provisional cache
/// paint omits cache-less sources; a stale base predates
/// an addition) get a placeholder row, so counts and
/// empty states never claim configured sources do not
/// exist. Returns the snapshot itself when it already
/// matches the configuration exactly.
- (LCUpdaterSnapshot *)displaySnapshotForSnapshot:(LCUpdaterSnapshot *)snapshot
                                      provisional:(BOOL)provisional {
    if (!snapshot) {
        return nil;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableSet<NSString *> *jsonKeys = [NSMutableSet set];
    for (NSURL *url in [service jsonSourceURLs]) {
        NSString *key =
            LCUpdaterCanonicalJSONSourceKey(url.absoluteString);
        [jsonKeys addObject:key.length ? key
                                       : url.absoluteString ?: @""];
    }
    NSMutableSet<NSString *> *repoNames = [NSMutableSet set];
    for (LCGitHubRepo *repo in [service gitHubRepos]) {
        [repoNames addObject:repo.fullName.lowercaseString ?: @""];
    }
    NSMutableArray<LCSourceStatus *> *json = [NSMutableArray array];
    NSMutableSet<NSString *> *shownJSON = [NSMutableSet set];
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
        NSString *key =
            LCUpdaterCanonicalJSONSourceKey(status.url.absoluteString);
        key = key.length ? key : status.url.absoluteString ?: @"";
        if ([jsonKeys containsObject:key]) {
            [json addObject:status];
            [shownJSON addObject:key];
        }
    }
    NSMutableArray<LCSourceStatus *> *github = [NSMutableArray array];
    NSMutableSet<NSString *> *shownRepos = [NSMutableSet set];
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
        NSString *name = status.gitHubFullName.lowercaseString ?: @"";
        if ([repoNames containsObject:name]) {
            [github addObject:status];
            [shownRepos addObject:name];
        }
    }
    BOOL changed = json.count != snapshot.jsonStatuses.count ||
        github.count != snapshot.gitHubStatuses.count;
    BOOL incomplete = provisional ||
        snapshot.stateGeneration < [service stateGeneration];
    if (incomplete) {
        for (NSURL *url in [service jsonSourceURLs]) {
            NSString *key =
                LCUpdaterCanonicalJSONSourceKey(url.absoluteString);
            key = key.length ? key : url.absoluteString ?: @"";
            if ([shownJSON containsObject:key]) {
                continue;
            }
            LCSourceStatus *placeholder =
                [[LCSourceStatus alloc] init];
            placeholder.url = url;
            placeholder.name = url.host.length
                ? url.host : LCLocalized(@"JSON Source");
            placeholder.isGitHub = NO;
            placeholder.enabled =
                [service isSourceEnabled:placeholder];
            placeholder.apps = @[];
            placeholder.appCount = 0;
            placeholder.usedCache = YES;
            [json addObject:placeholder];
            changed = YES;
        }
        for (LCGitHubRepo *repo in [service gitHubRepos]) {
            if ([shownRepos containsObject:
                    repo.fullName.lowercaseString ?: @""]) {
                continue;
            }
            LCSourceStatus *placeholder =
                [[LCSourceStatus alloc] init];
            placeholder.url = repo.pageURL;
            placeholder.name = repo.displayName.length
                ? repo.displayName : repo.fullName;
            placeholder.isGitHub = YES;
            placeholder.gitHubFullName = repo.fullName;
            placeholder.boundBundleIdentifier =
                repo.bundleIdentifier;
            placeholder.enabled =
                [service isSourceEnabled:placeholder];
            placeholder.apps = @[];
            placeholder.appCount = 0;
            placeholder.usedCache = YES;
            [github addObject:placeholder];
            changed = YES;
        }
        NSComparator byName =
            ^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
                return [a.name localizedStandardCompare:b.name];
            };
        [json sortUsingComparator:byName];
        [github sortUsingComparator:byName];
    }
    if (!changed) {
        return snapshot;
    }
    // Display-derived copy: no displaySignature copy (see
    // removeSourceFromDisplay) — LRU fallback applies.
    LCUpdaterSnapshot *display = [[LCUpdaterSnapshot alloc] init];
    display.installedApps = snapshot.installedApps;
    display.unmatchedApps = snapshot.unmatchedApps;
    display.updates = snapshot.updates;
    display.upToDate = snapshot.upToDate;
    NSMutableArray<LCSourceApp *> *library = [NSMutableArray array];
    for (LCSourceStatus *status in
         [json arrayByAddingObjectsFromArray:github]) {
        if (status.enabled) {
            [library addObjectsFromArray:status.apps ?: @[]];
        }
    }
    display.library = library;
    display.jsonStatuses = json;
    display.gitHubStatuses = github;
    display.refreshedAt = snapshot.refreshedAt;
    display.updateCount = snapshot.updateCount;
    display.stateGeneration = snapshot.stateGeneration;
    return display;
}

- (void)applyProvisionalSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (!snapshot || (_snapshot && !_provisionalSnapshot)) {
        return;
    }
    [self applySnapshot:snapshot provisional:YES];
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    [self applySnapshot:snapshot provisional:NO];
}

/// Snapshot-apply gate, mirroring Browse: progressive
/// publishes during a refresh must not reload this list
/// mid push/pop, under a pushed detail/modal, off-window
/// (other tab), mid-scroll, or during a manual refresh;
/// bursts coalesce to >=400ms, latest snapshot only.
/// First paint (no snapshot, off-window, no transition)
/// and the provisional cold paint on a settled visible
/// page still apply synchronously.
- (BOOL)snapshotApplyCanRun {
    return self.isViewLoaded && self.view.window &&
        LCUpdaterHostIsVisibleTop(self) &&
        !LCUpdaterHostTransitionCoordinator(self);
}
- (void)scheduleSnapshotApplyFlushAfter:(NSTimeInterval)delay {
    if (_snapshotApplyScheduled) { return; }
    _snapshotApplyScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { return; }
        controller->_snapshotApplyScheduled = NO;
        [controller flushPendingSnapshotApply];
    });
}
- (void)flushPendingSnapshotApply {
    if (!_pendingSnapshotApply) { return; }
    if (_manualRefreshInFlight ||
        self.tableView.isDragging ||
        self.tableView.isDecelerating ||
        self.tableView.isTracking) {
        [self scheduleSnapshotApplyFlushAfter:0.3];
        return;
    }
    if (![self snapshotApplyCanRun]) {
        // Covered in-window: re-check on a timer (no
        // appearance hook until uncovered). Off-window
        // waits for viewDidAppear.
        if (self.isViewLoaded && self.view.window) {
            [self scheduleSnapshotApplyFlushAfter:0.45];
        }
        return;
    }
    NSTimeInterval since = _lastSnapshotApplyAt
        ? -[_lastSnapshotApplyAt timeIntervalSinceNow] : 1.0;
    if (since < 0.4 && !_pendingSnapshotProvisional) {
        [self scheduleSnapshotApplyFlushAfter:0.4 - since];
        return;
    }
    LCUpdaterSnapshot *pending = _pendingSnapshotApply;
    BOOL provisional = _pendingSnapshotProvisional;
    _pendingSnapshotApply = nil;
    _lastSnapshotApplyAt = [NSDate date];
    _applyingPendingSnapshot = YES;
    [self applySnapshot:pending provisional:provisional];
    _applyingPendingSnapshot = NO;
}
/// Returns YES when the snapshot was stashed for later.
- (BOOL)deferSnapshotApplyIfNeeded:(LCUpdaterSnapshot *)snapshot
                       provisional:(BOOL)provisional {
    if (_applyingPendingSnapshot || !self.isViewLoaded) {
        return NO;
    }
    BOOL firstPaint = !_snapshot && !self.view.window &&
        !LCUpdaterHostTransitionCoordinator(self);
    if (firstPaint) {
        _lastSnapshotApplyAt = [NSDate date];
        return NO;
    }
    NSTimeInterval since = _lastSnapshotApplyAt
        ? -[_lastSnapshotApplyAt timeIntervalSinceNow] : 1.0;
    BOOL scrolling = self.tableView.isDragging ||
        self.tableView.isDecelerating || self.tableView.isTracking;
    if (!_manualRefreshInFlight && !scrolling &&
        [self snapshotApplyCanRun] &&
        (provisional || since >= 0.4)) {
        _lastSnapshotApplyAt = [NSDate date];
        return NO;
    }
    _pendingSnapshotApply = snapshot;
    _pendingSnapshotProvisional = provisional;
    // Visible page: keep the spinner until the deferred
    // apply lands and ends it. Covered/off-window ends
    // now so the control cannot stick.
    if (![self snapshotApplyCanRun]) {
        [self endRefreshingUnlessManualRefreshInFlight];
    }
    id<UIViewControllerTransitionCoordinator> coordinator =
        LCUpdaterHostTransitionCoordinator(self);
    if (coordinator) {
        __weak typeof(self) weakSelf = self;
        [coordinator animateAlongsideTransition:nil
                                     completion:^(
            __unused id<UIViewControllerTransitionCoordinatorContext> ctx) {
            [weakSelf flushPendingSnapshotApply];
        }];
    }
    [self scheduleSnapshotApplyFlushAfter:
        [self snapshotApplyCanRun] ? MAX(0.05, 0.4 - since) : 0.45];
    return YES;
}

- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot
          provisional:(BOOL)provisional {
    if ([self deferSnapshotApplyIfNeeded:snapshot
                             provisional:provisional]) {
        return;
    }
    // This apply substitutes the latest published
    // snapshot, so any stashed progressive is superseded.
    _pendingSnapshotApply = nil;
    // Only the published snapshot may be shown, mirroring
    // Browse: substitute the published one for an
    // unpublished/superseded completion; with nothing
    // published yet, keep the current page. The explicit
    // provisional paint is the one exception (disk cache
    // at cold start), and a publish that landed first
    // wins over it.
    LCUpdaterSnapshot *latest =
        [LCUpdaterService sharedService].latestSnapshot;
    if (provisional && latest) {
        provisional = NO;
        snapshot = latest;
    }
    if (!provisional &&
        !LCUpdaterSnapshotIsPublished(snapshot, latest)) {
        if (!latest) {
            [self endRefreshingUnlessManualRefreshInFlight];
            [self.tableView reloadData];
            return;
        }
        snapshot = latest;
    }
    // C08: badge-poll ticks with no display change skip the
    // reload entirely (Browse/Installed already dedupe this way);
    // same source rows in same order reload visible rows only.
    // A published snapshot still replaces a provisional
    // paint with an identical signature.
    BOOL wasProvisional = _provisionalSnapshot;
    NSString *signature = LCUpdaterSnapshotDisplaySignatureCached(snapshot);
    [self endRefreshingUnlessManualRefreshInFlight];
    // Token presence feeds the Status row count: refresh
    // the captured value before dedupe/counts decisions
    // so a token set/cleared since the last reload is
    // not deduped or reloadRows-ed away.
    BOOL tokenConfigured =
        [[LCUpdaterService sharedService] gitHubToken].length > 0;
    BOOL tokenChanged = _snapshot &&
        tokenConfigured != _statusTokenConfigured;
    _statusTokenConfigured = tokenConfigured;
    if (_snapshot && LCUpdaterSnapshotApplyShouldDedupe(
            wasProvisional, provisional, signature,
            _lastDisplaySignature)) {
        if (tokenChanged) {
            [self.tableView reloadData];
        }
        return;
    }
    _provisionalSnapshot = provisional;
    LCUpdaterSnapshot *display =
        [self displaySnapshotForSnapshot:snapshot
                             provisional:provisional];
    BOOL reconciled = display != snapshot;
    snapshot = display;
    NSMutableArray<NSString *> *oldKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _snapshot.jsonStatuses ?: @[]) {
        [oldKeys addObject:LCUpdaterSourceKeyForStatus(status) ?: @""];
    }
    for (LCSourceStatus *status in _snapshot.gitHubStatuses ?: @[]) {
        [oldKeys addObject:LCUpdaterSourceKeyForStatus(status) ?: @""];
    }
    BOOL hadSnapshot = _snapshot != nil;
    _snapshot = snapshot;
    // A reconciled display (placeholder/filtered rows)
    // must not let the next settled publish dedupe away
    // on the incoming snapshot's signature.
    _lastDisplaySignature = reconciled ? nil : signature;
    _displayMap = LCUpdaterSourceDisplayMap(_snapshot);
    NSMutableArray<NSString *> *newKeys = [NSMutableArray array];
    for (LCSourceStatus *status in _snapshot.jsonStatuses ?: @[]) {
        [newKeys addObject:LCUpdaterSourceKeyForStatus(status) ?: @""];
    }
    for (LCSourceStatus *status in _snapshot.gitHubStatuses ?: @[]) {
        [newKeys addObject:LCUpdaterSourceKeyForStatus(status) ?: @""];
    }
    NSArray<NSIndexPath *> *rows = self.tableView.indexPathsForVisibleRows;
    // Counts gate: reloadRows inside begin/endUpdates is an
    // invalid update (crash) when any section's row count
    // changed under it. Equal concatenated keys do not prove
    // equal section counts (a source moving JSON<->GitHub
    // keeps the concatenation), so compare the table's
    // cached counts against the new data source counts.
    BOOL countsMatch = hadSnapshot &&
        [self.tableView numberOfSections] == 4 &&
        [self.tableView numberOfRowsInSection:0] ==
            [self tableView:self.tableView
                numberOfRowsInSection:0] &&
        [self.tableView numberOfRowsInSection:2] ==
            (NSInteger)MAX(_snapshot.jsonStatuses.count, 1) &&
        [self.tableView numberOfRowsInSection:3] ==
            (NSInteger)MAX(_snapshot.gitHubStatuses.count, 1) &&
        [self.tableView numberOfRowsInSection:1] == 3;
    if (countsMatch && newKeys.count > 0 &&
        [newKeys isEqualToArray:oldKeys] && rows.count) {
        [self.tableView beginUpdates];
        [self.tableView reloadRowsAtIndexPaths:rows
                              withRowAnimation:UITableViewRowAnimationNone];
        [self.tableView endUpdates];
    } else {
        [self.tableView reloadData];
    }
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    NSUInteger generation = [self beginManualRefreshOwnership];
    __weak typeof(self) weakSelf = self;
    // Settled: no spinner-down on an early-released base
    // while the rebuild runs (see Browse).
    [[LCUpdaterService sharedService] refreshAllSettledWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (controller->_manualRefreshGeneration == generation) {
            controller->_manualRefreshInFlight = NO;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        LCUpdaterShowRefreshResultToast(controller, snapshot);
    }];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    // 0 Status, 1 Batch Import / Export, 2 JSON sources,
    // 3 GitHub repositories (Hui 2026-12-25: batch actions
    // above the source lists, not below them).
    // Capture token presence here, once per reload: the
    // Status row count and its cells read this, not the
    // live token, so a token change mid-reload cannot
    // desync count vs rows (duplicate/clamped last row).
    _statusTokenConfigured =
        [[LCUpdaterService sharedService] gitHubToken].length > 0;
    return 4;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return _statusTokenConfigured ? 5 : 6;
    }
    if (section == 1) {
        return 3; // Copy, Import, Fallback Source switch
    }
    if (section == 2) {
        NSUInteger count = _snapshot.jsonStatuses.count;
        return count > 0 ? (NSInteger)count : 1;
    }
    NSUInteger count = _snapshot.gitHubStatuses.count;
    return count > 0 ? (NSInteger)count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"Status");
    }
    if (section == 2) {
        return LCLocalizedFormat(@"JSON sources · %lu", (unsigned long)_snapshot.jsonStatuses.count);
    }
    if (section == 1) {
        return LCLocalized(@"Batch Import / Export");
    }
    return LCLocalizedFormat(@"GitHub repositories · %lu", (unsigned long)_snapshot.gitHubStatuses.count);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return nil; // Status facts are list rows now, no prose footer
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"st"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"st"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        LCUpdaterStyleSettingsCell(cell);
        BOOL tokenConfigured = _statusTokenConfigured;
        NSArray<NSArray<NSString *> *> *rows = @[
            @[LCLocalized(@"JSON sources"),
              [NSString stringWithFormat:@"%lu", (unsigned long)_snapshot.jsonStatuses.count]],
            @[LCLocalized(@"GitHub repositories"),
              [NSString stringWithFormat:@"%lu", (unsigned long)_snapshot.gitHubStatuses.count]],
            @[LCLocalized(@"Source apps"),
              [NSString stringWithFormat:@"%lu", (unsigned long)_snapshot.library.count]],
            @[LCLocalized(@"Updates"),
              [NSString stringWithFormat:@"%lu", (unsigned long)_snapshot.updateCount]],
            @[LCLocalized(@"Last refresh"),
              _snapshot.refreshedAt ? LCShortRelativeAgo(_snapshot.refreshedAt)
                                    : LCLocalized(@"Not refreshed yet")],
        ];
        if (!tokenConfigured) {
            rows = [rows arrayByAddingObject:
                @[LCLocalized(@"GitHub Token"),
                  LCLocalized(@"Not configured (60 requests/hour)")]];
        }
        NSArray<NSString *> *row = rows[MIN((NSUInteger)indexPath.row, rows.count - 1)];
        cell.textLabel.text = row[0];
        cell.detailTextLabel.text = row[1];
        // Settings-style 29pt icon tile per row: without it
        // the label sat at the separator inset with a blank
        // column on the left (Hui 2026-12-25 screenshot).
        NSArray<NSArray *> *tiles = @[
            @[@"doc.text.fill", [UIColor systemBlueColor]],
            @[@"chevron.left.forwardslash.chevron.right",
              [UIColor systemGrayColor]],
            @[@"square.grid.2x2.fill", [UIColor systemTealColor]],
            @[@"arrow.down.circle.fill", [UIColor systemGreenColor]],
            @[@"clock.arrow.circlepath", [UIColor systemPurpleColor]],
            @[@"key.fill", [UIColor systemOrangeColor]],
        ];
        NSArray *tile = tiles[MIN((NSUInteger)indexPath.row,
                                  tiles.count - 1)];
        LCUpdaterSetCellIconTile(cell, tile[0], tile[1]);
        return cell;
    }
    if (indexPath.section == 1 && indexPath.row == 2) {
        UITableViewCell *cell = [tableView
            dequeueReusableCellWithIdentifier:@"fallbacksource"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleSubtitle
              reuseIdentifier:@"fallbacksource"];
        }
        LCUpdaterStyleSettingsCell(cell);
        LCUpdaterSetCellIconTile(cell, @"arrow.left.arrow.right",
                                 [UIColor systemBlueColor]);
        cell.textLabel.text = LCLocalized(@"Fallback Source");
        LCUpdaterReuseSwitch(cell, LCUpdaterFallbackSourceEnabled(),
                             LCLocalized(@"Fallback Source"), self,
                             @selector(fallbackSourceToggled:));
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (indexPath.section == 1) {
        BOOL isCopy = indexPath.row == 0;
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:isCopy ? @"srccopy" : @"srcimport"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:isCopy ? @"srccopy" : @"srcimport"];
        }
        LCUpdaterStyleSettingsCell(cell);
        LCUpdaterSetCellIconTile(cell, isCopy ? @"doc.on.clipboard" : @"clipboard", [UIColor systemBlueColor]);
        cell.textLabel.text = LCLocalized(isCopy ? @"Copy Sources" : @"Import Sources");
        cell.textLabel.textColor = [UIColor systemBlueColor];
        return cell;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 2 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (items.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        BOOL json = indexPath.section == 2;
        NSUInteger configured = json
            ? [[LCUpdaterService sharedService] jsonSourceURLs].count
            : [[LCUpdaterService sharedService] gitHubRepos].count;
        BOOL stale = _snapshot &&
            _snapshot.stateGeneration <
                [[LCUpdaterService sharedService] stateGeneration];
        if (LCUpdaterSourcesEmptyStateIsLoading(
                _snapshot != nil, _provisionalSnapshot, stale,
                configured, items.count)) {
            // Configured sources exist but no settled
            // snapshot accounts for them yet: Loading,
            // never "No sources" with an Add action.
            [empty configureSymbol:@"arrow.clockwise"
                             title:LCLocalized(@"Loading sources")
                            detail:nil
                       actionTitle:nil];
            empty.actionHandler = nil;
            [empty setSecondaryActionTitle:nil handler:nil];
            [empty setRecommendedSourcesVisible:NO
                               onSourcesChanged:nil];
            return empty;
        }
        [empty configureSymbol:json ? @"doc.text" : @"chevron.left.forwardslash.chevron.right"
                         title:json ? LCLocalized(@"No JSON Sources") : LCLocalized(@"No GitHub Repositories")
                        detail:LCLocalized(@"Add sources to browse apps and check for updates.")
                   actionTitle:LCLocalized(@"Add Source")];
        __weak typeof(self) weakSelf = self;
        empty.actionHandler = ^{
            [weakSelf addSource];
        };
        [empty setSecondaryActionTitle:LCLocalized(@"Import Sources")
            handler:^{
                LCUpdaterImportSourcesFromClipboard(weakSelf);
            }];
        // Recommended sources are JSON sources, so they belong to
        // the JSON empty state only, not the GitHub one.
        [empty setRecommendedSourcesVisible:json onSourcesChanged:nil];
        return empty;
    }
    LCUpdaterSourceCell *cell = [tableView dequeueReusableCellWithIdentifier:@"src" forIndexPath:indexPath];
    LCSourceStatus *status = items[indexPath.row];
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForStatus(status, _displayMap);
    cell.titleLabel.text = identity.wideDisplayName.length
        ? identity.wideDisplayName : status.name;
    [cell applySourceIconURL:status.iconURL
                        name:cell.titleLabel.text];
    BOOL github = indexPath.section == 3;
    [cell setGitHubBadge:github];
    [cell setHealth:LCUpdaterSourceHealthForStatus(status)];
    // Compact single-line subtitle: "145 apps · 2m ago".
    // Abnormal states lead the line; Normal is dropped (the
    // green dot already says it). Full detail stays in the
    // accessibility label and on the source detail page.
    NSMutableArray *meta = [NSMutableArray array];
    NSMutableArray *spoken = [NSMutableArray array];
    NSString *healthState = nil;
    if (!status.enabled) {
        healthState = LCLocalized(@"Disabled");
    } else if (status.usedCache) {
        healthState = LCLocalized(@"Using Cache");
    } else if (status.errorMessage.length) {
        healthState = LCLocalized(@"Failed to Load");
    }
    if (healthState) {
        [meta addObject:healthState];
        [spoken addObject:healthState];
    }
    [meta addObject:LCLocalizedFormat(@"%lu apps",
                                      (unsigned long)status.appCount)];
    [spoken addObject:LCLocalizedFormat(@"Apps: %lu",
                                        (unsigned long)status.appCount)];
    // lastRefresh is the last attempt (set even when serving cache
    // after a failure); only lastSuccessAt is a success time.
    NSDate *lastSuccess = status.lastSuccessAt;
    if (lastSuccess) {
        [meta addObject:LCShortRelativeAgo(lastSuccess)];
        [spoken addObject:LCLocalizedFormat(@"Last success: %@",
                                            LCFormatRelativeAgo(lastSuccess))];
    } else {
        [spoken addObject:LCLocalized(@"Last success: never")];
    }
    if (status.boundBundleIdentifier.length) {
        [spoken addObject:LCLocalizedFormat(@"Linked to %@",
                                            status.boundBundleIdentifier)];
    }
    if (status.errorMessage.length) {
        [spoken addObject:status.errorMessage];
    }
    cell.detailLabel.text = [meta componentsJoinedByString:@" · "];
    cell.detailLabel.textColor = (status.errorMessage.length || status.usedCache)
        ? [UIColor systemOrangeColor] : [UIColor secondaryLabelColor];
    cell.titleLabel.textColor = status.enabled
        ? [UIColor labelColor] : [UIColor secondaryLabelColor];
    NSString *spokenDetail = [spoken componentsJoinedByString:@", "];
    cell.accessibilityLabel = spokenDetail.length
        ? [NSString stringWithFormat:@"%@, %@", identity.accessibleLabel, spokenDetail]
        : identity.accessibleLabel;
    return cell;
}

- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    // Status / batch rows are single-line tile rows:
    // automatic dimension stretched them to ~93pt with the
    // label floating in blank space (Hui screenshot).
    // Source rows are fixed-height (~64, Browse parity);
    // only the empty-state row keeps automatic sizing.
    if (indexPath.section == 0 || indexPath.section == 1) {
        return LCScaledValue(44);
    }
    NSUInteger count = indexPath.section == 2
        ? _snapshot.jsonStatuses.count
        : _snapshot.gitHubStatuses.count;
    return count > 0 ? [self fixedRowHeight]
                     : UITableViewAutomaticDimension;
}
- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 || indexPath.section == 1) {
        return NO;
    }
    NSArray *items = indexPath.section == 2 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    return items.count > 0;
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 || indexPath.section == 1) { return nil; }
    NSArray<LCSourceStatus *> *items = indexPath.section == 2 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) { return nil; }
    LCSourceStatus *status = items[indexPath.row];
    __weak typeof(self) weakSelf = self;
    UIContextualAction *retry = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleNormal
                                                                        title:LCLocalized(@"Retry")
                                                                      handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { completionHandler(NO); return; }
        LCUpdaterLightHaptic();
        [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:status completion:^(LCUpdaterSnapshot *snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            [controller applySnapshot:snapshot];
            LCSourceStatus *now = nil;
            for (LCSourceStatus *st in
                 [snapshot.jsonStatuses arrayByAddingObjectsFromArray:
                     snapshot.gitHubStatuses ?: @[]]) {
                if ((status.url && [st.url isEqual:status.url]) ||
                    (status.gitHubFullName.length &&
                     [st.gitHubFullName caseInsensitiveCompare:
                         status.gitHubFullName] == NSOrderedSame)) {
                    now = st; break;
                }
            }
            BOOL ok = now && !now.errorMessage.length;
            LCUpdaterNotifyHaptic(ok);
            LCUpdaterShowToastOnController(controller,
                ok ? LCLocalized(@"Refreshed")
                   : (now.errorMessage ?: LCLocalized(@"Refreshed")),
                ok ? LCUpdaterToastStyleSuccess
                   : LCUpdaterToastStyleWarning);
        }];
        completionHandler(YES);
    }];
    retry.backgroundColor = [UIColor systemBlueColor];
    retry.image = [UIImage systemImageNamed:@"arrow.clockwise"];
    LCGitHubRepo *repo = indexPath.section == 3 ? LCUpdaterRepoForStatus(status) : nil;
    UIContextualAction *deleteAction = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive
                                                                               title:LCLocalized(@"Delete")
                                                                             handler:^(__unused UIContextualAction *action, __unused UIView *sourceView, void (^completionHandler)(BOOL)) {
        LCUpdaterSourcesViewController *controller = weakSelf;
        if (!controller) { completionHandler(NO); return; }
        LCUpdaterConfirmSourceDeletion(controller, status, repo, ^{
            [controller removeSourceFromDisplay:status];
            LCUpdaterRefreshAfterSourceChange();
        });
        completionHandler(YES);
    }];
    deleteAction.image = [UIImage systemImageNamed:@"trash"];
    UISwipeActionsConfiguration *config =
        [UISwipeActionsConfiguration
            configurationWithActions:@[deleteAction, retry]];
    // Full swipe would fire Delete (first action); require
    // an explicit tap so a long swipe can't start deletion.
    config.performsFirstActionWithFullSwipe = NO;
    return config;
}
- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete ||
        indexPath.section == 0 || indexPath.section == 1) {
        return;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 2 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCSourceStatus *status = items[indexPath.row];
    LCGitHubRepo *repo = indexPath.section == 3 ? LCUpdaterRepoForStatus(status) : nil;
    __weak typeof(self) weakSelf = self;
    LCUpdaterConfirmSourceDeletion(self, status, repo, ^{
        [weakSelf removeSourceFromDisplay:status];
        LCUpdaterRefreshAfterSourceChange();
    });
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath point:(CGPoint)point {
    if (indexPath.section == 0 || indexPath.section == 1) {
        return nil;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 2 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return nil;
    }
    LCSourceStatus *status = items[indexPath.row];
    BOOL github = indexPath.section == 3;
    NSString *value = github ? status.gitHubFullName : status.url.absoluteString;
    if (!value.length) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(__unused NSArray<UIMenuElement *> *suggestedActions) {
            UIAction *copy = [UIAction actionWithTitle:github ? LCLocalized(@"Copy owner/repo") : LCLocalized(@"Copy URL")
                image:[UIImage systemImageNamed:@"doc.on.doc"]
                identifier:nil
                handler:^(__unused UIAction *action) {
                    [UIPasteboard generalPasteboard].string = value;
                    LCUpdaterLightHaptic();
                    LCUpdaterShowToastGlobal(
                        LCLocalized(@"Copied"),
                        LCUpdaterToastStyleSuccess);
                }];
            UIAction *share = [UIAction actionWithTitle:LCLocalized(@"Share")
                image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                identifier:nil
                handler:^(__unused UIAction *action) {
                    // Delay past the context-menu dismissal
                    // (ghost frame, Hui 2026-12-28).
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                                 (int64_t)(0.35 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        LCUpdaterSourcesViewController *controller = weakSelf;
                        if (!controller) { return; }
                        UIActivityViewController *activity =
                            [[UIActivityViewController alloc] initWithActivityItems:@[value]
                                                              applicationActivities:nil];
                        UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
                        activity.popoverPresentationController.sourceView = cell ?: tableView;
                        activity.popoverPresentationController.sourceRect = (cell ?: tableView).bounds;
                        LCUpdaterPresentFromHost(controller, activity);
                    });
                }];
            return [UIMenu menuWithTitle:@"" children:@[copy, share]];
        }];
}
- (void)fallbackSourceToggled:(UISwitch *)toggle {
    LCUpdaterSetFallbackSourceEnabled(toggle.on);
    LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                   LCUpdaterToastStyleSuccess);
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        return;
    }
    if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            LCUpdaterCopySourceListToClipboard(self);
        } else if (indexPath.row == 1) {
            LCUpdaterImportSourcesFromClipboard(self);
        }
        return;
    }
    NSArray<LCSourceStatus *> *items = indexPath.section == 2 ? _snapshot.jsonStatuses : _snapshot.gitHubStatuses;
    if (indexPath.row >= (NSInteger)items.count) {
        return;
    }
    LCSourceStatus *status = items[indexPath.row];
    LCGitHubRepo *repo = indexPath.section == 3 ? LCUpdaterRepoForStatus(status) : nil;
    LCUpdaterSourceDetailViewController *page = [[LCUpdaterSourceDetailViewController alloc] initWithStatus:status repo:repo];
    [self.navigationController pushViewController:page animated:YES];
}
@end

// Open one specific source's detail page (used by the warning banner, which
// names the failing source). Pushing the detail is deferred a tick so it does
// not race the Source Management push animation.
void LCUpdaterOpenSourceDetail(id<LCUpdaterPageContainer> tabs, LCSourceStatus *status) {
    if (!tabs) { return; }
    if (!status) {
        LCUpdaterOpenSourceManagement(tabs);
        return;
    }
    LCUpdaterOpenSourceManagement(tabs);
    dispatch_async(dispatch_get_main_queue(), ^{
        UINavigationController *nav = [tabs.selectedViewController isKindOfClass:[UINavigationController class]]
            ? (UINavigationController *)tabs.selectedViewController : nil;
        if (!nav) { return; }
        LCGitHubRepo *repo = status.isGitHub ? LCUpdaterRepoForStatus(status) : nil;
        LCUpdaterSourceDetailViewController *page = [[LCUpdaterSourceDetailViewController alloc] initWithStatus:status repo:repo];
        [nav pushViewController:page animated:YES];
    });
}

void LCUpdaterOpenSourceManagement(id<LCUpdaterPageContainer> tabs) {
    if (!tabs) {
        return;
    }
    tabs.selectedIndex = 3; // Settings tab
    UINavigationController *nav = [tabs.selectedViewController isKindOfClass:[UINavigationController class]]
        ? (UINavigationController *)tabs.selectedViewController
        : nil;
    if (!nav) {
        return;
    }
    for (UIViewController *controller in nav.viewControllers) {
        if ([controller isKindOfClass:[LCUpdaterSourcesViewController class]]) {
            [nav popToViewController:controller animated:YES];
            return;
        }
    }
    LCUpdaterSourcesViewController *page = [[LCUpdaterSourcesViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    [nav pushViewController:page animated:YES];
}

#pragma mark - Source detail

/// Manage-section rows. Import-as-Tweak appears for any
/// GitHub source whose Releases carry tweak assets — dual-
/// asset repos included, and disabled sources keep the
/// persisted marker (Issue #30); mapping rows by kind keeps
/// Retry/Delete handling correct whether it is present or not.
typedef NS_ENUM(NSInteger, LCUpdaterSourceManageRow) {
    LCUpdaterSourceManageRowEnabled = 0,
    LCUpdaterSourceManageRowImportTweak,
    LCUpdaterSourceManageRowBind,
    LCUpdaterSourceManageRowRetry,
    LCUpdaterSourceManageRowDelete,
};

/// Order-sensitive hash of the displayed list identity
/// (bundle + name per row, count mixed in), computed with
/// the filter/sort (background for large sources) so the
/// apply path compares hashes instead of walking every
/// row's strings on the main thread. A collision only
/// downgrades a full reload to a visible-rows reload
/// (counts gate still applies); visible rows repaint from
/// the new list either way.
static NSUInteger LCUpdaterDisplayedAppsHash(
    NSArray<LCSourceApp *> *apps) {
    uint64_t hash = 1469598103934665603ULL;
    hash ^= (uint64_t)apps.count;
    hash *= 1099511628211ULL;
    for (LCSourceApp *app in apps ?: @[]) {
        for (NSString *field in @[app.bundleIdentifier ?: @"",
                                  app.name ?: @""]) {
            hash ^= (uint64_t)field.length;
            hash *= 1099511628211ULL;
            for (NSUInteger i = 0; i < field.length; i++) {
                hash ^= [field characterAtIndex:i];
                hash *= 1099511628211ULL;
            }
        }
    }
    return (NSUInteger)hash;
}

@implementation LCUpdaterSourceDetailViewController {
    LCSourceStatus *_status;
    LCGitHubRepo *_repo;
    LCUpdaterSnapshot *_snapshot;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *> *_displayMap;
    UIRefreshControl *_refresh;
    UISearchController *_search;
    UIBarButtonItem *_sortItem;
    LCUpdaterBrowseSort _sort;
    NSArray<LCSourceApp *> *_displayedApps;
    NSUInteger _displayedAppsHash;
    NSUInteger _searchGeneration;
    NSUInteger _rebuildGeneration;
    // Async (>=500 apps) rebuild in flight: _displayedApps
    // still holds the previous list (or the initial empty
    // array), so the empty state reads Loading, sameOrder
    // must not self-compare, and stale rows are not tappable.
    BOOL _rebuildPending;
    // Inputs of the last rebuildDisplayedApps, so
    // viewWillAppear can skip an unchanged rebuild + reload
    // (first paint already rebuilt in viewDidLoad).
    LCSourceStatus *_lastRebuildStatus;
    NSString *_lastRebuildQuery;
    LCUpdaterBrowseSort _lastRebuildSort;
    NSUInteger _lastRebuildStateGeneration;
    NSString *_lastRebuildLanguage;
    BOOL _hasRebuildInputs;
    // Sparse lazy cell VMs keyed by row (only built rows
    // retained), like Browse; dropped when displayed apps /
    // snapshot / display map / state generation / language
    // change. No O(N) NSNull fill/reset over 8000 rows.
    NSMutableDictionary<NSNumber *, LCUpdaterBrowseCellVM *> *_cellVMs;
    NSUInteger _cellVMBuiltCount;
    LCUpdaterSnapshot *_cellVMSnapshot;
    NSDictionary<NSString *, LCUpdaterSourceDisplayIdentity *>
        *_cellVMDisplayMap;
    NSUInteger _cellVMStateGeneration;
    NSString *_cellVMLanguage;
    NSString *_lastDisplaySignature; // C08
    // Manual-refresh / retry spinner ownership, mirroring
    // Browse.
    BOOL _manualRefreshInFlight;
    NSUInteger _manualRefreshGeneration;
    // Snapshot-apply gate state, mirroring Browse.
    LCUpdaterSnapshot *_pendingSnapshotApply;
    BOOL _snapshotApplyScheduled;
    BOOL _applyingPendingSnapshot;
    NSDate *_lastSnapshotApplyAt;
    // Async rebuild installed while covered/scrolling:
    // reload deferred until settled; rows untappable
    // meanwhile (they still show the previous list).
    BOOL _pendingDisplayedReload;
    BOOL _displayedReloadScheduled;
    /// Detail-section signature last rendered vs the one
    /// an async rebuild is carrying: equal signature +
    /// equal displayed hash on landing = skip the reload
    /// (the cached list already shows exactly this).
    NSString *_renderedDetailSignature;
    NSString *_pendingDetailSignature;
    /// Language/state the visible cells were last painted
    /// under (nil until first paint): the async landing
    /// skip compares against these, not the last rebuild
    /// inputs -- a superseded rebuild must not launder a
    /// language/state change into a skip.
    NSString *_renderedLanguage;
    NSInteger _renderedStateGeneration;
    // Bind fallback scan in flight (no snapshot yet).
    BOOL _bindScanInFlight;
    NSUInteger _bindScanGeneration;
    CGFloat _cachedRowHeight;
    NSString *_cachedRowHeightCategory;
}
- (instancetype)initWithStatus:(LCSourceStatus *)status repo:(LCGitHubRepo *)repo {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _status = status;
        _repo = repo;
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Source Details");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    // App rows are fixed-height (~64, heightForRow below);
    // info/manage/empty rows keep automatic sizing.
    self.tableView.estimatedRowHeight = 64;
    LCApplyCardSectionInset(self.tableView);
    [self.tableView registerClass:[LCUpdaterAppCell class] forCellReuseIdentifier:@"app"];
    [self.tableView registerClass:[LCUpdaterEmptyCell class] forCellReuseIdentifier:@"empty"];
    self.tableView.prefetchDataSource = self;
    _refresh = [[UIRefreshControl alloc] init];
    [_refresh addTarget:self action:@selector(manualRefresh) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = _refresh;
    // Search + sort for this source's app list, same field,
    // suggestions and sort choices as Installed/Sources.
    _sort = LCUpdaterBrowseSortFromStoredValue(
        [[NSUserDefaults standardUserDefaults]
            objectForKey:kLCUpdaterSourceDetailSortKey]);
    _displayedApps = @[];
    _sortItem = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"arrow.up.arrow.down"]
                 menu:nil];
    _sortItem.accessibilityLabel = LCLocalized(@"Sort");
    _sortItem.accessibilityHint = LCLocalized(@"Opens sort options");
    self.navigationItem.rightBarButtonItem = _sortItem;
    [self refreshSortMenu];
    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.delegate = self;
    _search.searchBar.delegate = self;
    LCUpdaterApplySearchSuggestions(_search);
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.automaticallyShowsCancelButton = YES;
    @try {
        [_search.searchBar setValue:LCLocalized(@"Cancel")
                             forKey:@"cancelButtonText"];
    } @catch (__unused NSException *exception) {
    }
    _search.searchBar.placeholder = LCLocalized(@"Search apps, bundle IDs, or sources");
    _search.searchBar.searchBarStyle = UISearchBarStyleMinimal;
    self.navigationItem.searchController = _search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;
    // Three-way keyboard dismissal, same as Tweaks:
    // drag-scroll, blank-area tap, Cancel (system button
    // + delegate below clears the query).
    self.tableView.keyboardDismissMode =
        UIScrollViewKeyboardDismissModeOnDrag;
    UITapGestureRecognizer *blankTap =
        [[UITapGestureRecognizer alloc]
            initWithTarget:self
                    action:@selector(handleBlankTap:)];
    blankTap.cancelsTouchesInView = NO;
    blankTap.delegate = self;
    [self.tableView addGestureRecognizer:blankTap];
    [self applySnapshot:[LCUpdaterService sharedService].latestSnapshot];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(snapshotArrived:) name:LCUpdaterSnapshotDidRefreshNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(matchIndexDidBecomeReady:) name:LCUpdaterMatchIndexDidBecomeReadyNotification object:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    BOOL bindingChanged = _status.isGitHub && _repo &&
        ![_repo.bundleIdentifier ?: @"" isEqualToString:_status.boundBundleIdentifier ?: @""];
    // Pick up a sort restored from a config backup while this
    // page already existed.
    LCUpdaterBrowseSort sort = LCUpdaterBrowseSortFromStoredValue(
        [[NSUserDefaults standardUserDefaults]
            objectForKey:kLCUpdaterSourceDetailSortKey]);
    if (sort != _sort) {
        _sort = sort;
        [self refreshSortMenu];
    }
    LCGitHubRepo *previousRepo = _repo;
    [self refreshRepo];
    // Unchanged inputs (status/query/sort) and no rebuild in
    // flight: the displayed list already matches, so skip
    // the rebuild + reloadData pair this used to run on
    // every appearance (and the async completion's second
    // reloadData behind it). A repo change still reloads:
    // the Manage bind row renders it.
    NSString *language = [NSString stringWithFormat:@"%@|%@",
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @""];
    // A snapshot stashed while covered flushes on
    // viewDidAppear (next runloop) and rebuilds+reloads
    // then; rebuilding/reloading here would land inside
    // the pop transition this gate exists to avoid.
    if (_pendingSnapshotApply) {
        if (bindingChanged) {
            [self manualRefresh];
        }
        return;
    }
    BOOL inputsUnchanged = _hasRebuildInputs && !_rebuildPending &&
        _lastRebuildStatus == _status && _lastRebuildSort == _sort &&
        _lastRebuildStateGeneration ==
            [[LCUpdaterService sharedService] stateGeneration] &&
        [_lastRebuildLanguage isEqualToString:language] &&
        [(_lastRebuildQuery ?: @"") isEqualToString:
            (_search.searchBar.text ?: @"")];
    if (!inputsUnchanged) {
        [self rebuildDisplayedApps];
        [self reloadAfterRebuild];
    } else if (previousRepo != _repo) {
        [self.tableView reloadData];
    }
    if (bindingChanged) {
        [self manualRefresh];
    }
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Deferred snapshot/reload flush on the next runloop
    // turn, not inside the appearance frame.
    if ((_pendingSnapshotApply || _pendingDisplayedReload) &&
        !_snapshotApplyScheduled) {
        _snapshotApplyScheduled = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterSourceDetailViewController *controller = weakSelf;
            if (!controller) { return; }
            controller->_snapshotApplyScheduled = NO;
            [controller flushPendingSnapshotApply];
            [controller flushPendingDisplayedReload];
        });
    }
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // Push / pop / close: the search keyboard must not
    // ride over the next page. Query and the active
    // search stay; only first responder goes.
    [_search.searchBar resignFirstResponder];
}
- (CGFloat)fixedRowHeight {
    NSString *category =
        self.traitCollection.preferredContentSizeCategory ?: @"";
    if (_cachedRowHeight > 0 &&
        [category isEqualToString:_cachedRowHeightCategory]) {
        return _cachedRowHeight;
    }
    _cachedRowHeight = LCUpdaterFixedAppRowHeight();
    _cachedRowHeightCategory = [category copy];
    return _cachedRowHeight;
}
- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    (void)tableView;
    // App rows fixed (~64); info/manage rows (multi-line
    // detail) and the empty state keep automatic sizing.
    return indexPath.section == 2 && _displayedApps.count > 0
        ? [self fixedRowHeight]
        : UITableViewAutomaticDimension;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}
- (void)snapshotArrived:(NSNotification *)note {
    if ([note.object isKindOfClass:[LCUpdaterSnapshot class]]) {
        [self applySnapshot:note.object];
    }
}
- (BOOL)statusMatches:(LCSourceStatus *)status {
    if (_status.isGitHub) {
        return [status.gitHubFullName caseInsensitiveCompare:_status.gitHubFullName] == NSOrderedSame;
    }
    NSString *statusKey = LCUpdaterCanonicalJSONSourceKey(status.url.absoluteString);
    NSString *ownKey = LCUpdaterCanonicalJSONSourceKey(_status.url.absoluteString);
    return statusKey.length && ownKey.length
        ? [statusKey isEqualToString:ownKey]
        : [status.url.absoluteString isEqualToString:_status.url.absoluteString];
}
/// Spinner ownership, mirroring Browse (see the list
/// page): only the owning manual refresh / retry (its
/// completion or watchdog) may end the spinner.
- (void)endRefreshingUnlessManualRefreshInFlight {
    if (_manualRefreshInFlight) { return; }
    [_refresh endRefreshing];
}

- (void)armManualRefreshWatchdogGeneration:(NSUInteger)generation
                                 startedAt:(NSDate *)startedAt
                                     delay:(NSTimeInterval)delay
                           graceRechecked:(BOOL)graceRechecked {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller ||
            controller->_manualRefreshGeneration != generation ||
            !controller->_manualRefreshInFlight) { return; }
        NSTimeInterval elapsed =
            [[NSDate date] timeIntervalSinceDate:startedAt];
        if (elapsed < 240 &&
            ([LCUpdaterService sharedService].refreshInFlight ||
             [LCUpdaterService sharedService]
                 .singleSourceRefreshInFlight)) {
            [controller armManualRefreshWatchdogGeneration:generation
                                                 startedAt:startedAt
                                                     delay:MIN(30.0, 240 - elapsed)
                                           graceRechecked:NO];
            return;
        }
        if (elapsed < 240 && !graceRechecked) {
            [controller armManualRefreshWatchdogGeneration:generation
                                                 startedAt:startedAt
                                                     delay:MIN(2.0, 240 - elapsed)
                                           graceRechecked:YES];
            return;
        }
        controller->_manualRefreshInFlight = NO;
        [controller->_refresh endRefreshing];
        [controller.tableView reloadData];
    });
}

- (NSUInteger)beginManualRefreshOwnership {
    _manualRefreshInFlight = YES;
    NSUInteger generation = ++_manualRefreshGeneration;
    [self armManualRefreshWatchdogGeneration:generation
                                   startedAt:[NSDate date]
                                       delay:90
                             graceRechecked:NO];
    return generation;
}

/// Snapshot-apply gate, mirroring Browse: progressive
/// publishes must not rebuild+reload this list mid
/// push/pop, under a pushed page/modal, off-window,
/// mid-scroll, or during a manual refresh/retry; bursts
/// coalesce to >=400ms, latest snapshot only. First
/// paint (no snapshot, off-window, no transition) still
/// applies synchronously so the page renders on push.
- (BOOL)snapshotApplyCanRun {
    return self.isViewLoaded && self.view.window &&
        LCUpdaterHostIsVisibleTop(self) &&
        !LCUpdaterHostTransitionCoordinator(self);
}
- (void)scheduleSnapshotApplyFlushAfter:(NSTimeInterval)delay {
    if (_snapshotApplyScheduled) { return; }
    _snapshotApplyScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller) { return; }
        controller->_snapshotApplyScheduled = NO;
        [controller flushPendingSnapshotApply];
    });
}
- (void)flushPendingSnapshotApply {
    if (!_pendingSnapshotApply) { return; }
    if (_manualRefreshInFlight ||
        self.tableView.isDragging ||
        self.tableView.isDecelerating ||
        self.tableView.isTracking) {
        [self scheduleSnapshotApplyFlushAfter:0.3];
        return;
    }
    if (![self snapshotApplyCanRun]) {
        if (self.isViewLoaded && self.view.window) {
            [self scheduleSnapshotApplyFlushAfter:0.45];
        }
        return;
    }
    NSTimeInterval since = _lastSnapshotApplyAt
        ? -[_lastSnapshotApplyAt timeIntervalSinceNow] : 1.0;
    if (since < 0.4) {
        [self scheduleSnapshotApplyFlushAfter:0.4 - since];
        return;
    }
    LCUpdaterSnapshot *pending = _pendingSnapshotApply;
    _pendingSnapshotApply = nil;
    _lastSnapshotApplyAt = [NSDate date];
    _applyingPendingSnapshot = YES;
    [self applySnapshot:pending];
    _applyingPendingSnapshot = NO;
}
/// Returns YES when the snapshot was stashed for later.
- (BOOL)deferSnapshotApplyIfNeeded:(LCUpdaterSnapshot *)snapshot {
    if (_applyingPendingSnapshot || !self.isViewLoaded) {
        return NO;
    }
    BOOL firstPaint = !_snapshot && !self.view.window &&
        !LCUpdaterHostTransitionCoordinator(self);
    if (firstPaint) {
        _lastSnapshotApplyAt = [NSDate date];
        return NO;
    }
    NSTimeInterval since = _lastSnapshotApplyAt
        ? -[_lastSnapshotApplyAt timeIntervalSinceNow] : 1.0;
    BOOL scrolling = self.tableView.isDragging ||
        self.tableView.isDecelerating || self.tableView.isTracking;
    if (!_manualRefreshInFlight && !scrolling &&
        [self snapshotApplyCanRun] && since >= 0.4) {
        _lastSnapshotApplyAt = [NSDate date];
        return NO;
    }
    _pendingSnapshotApply = snapshot;
    if (![self snapshotApplyCanRun]) {
        [self endRefreshingUnlessManualRefreshInFlight];
    }
    id<UIViewControllerTransitionCoordinator> coordinator =
        LCUpdaterHostTransitionCoordinator(self);
    if (coordinator) {
        __weak typeof(self) weakSelf = self;
        [coordinator animateAlongsideTransition:nil
                                     completion:^(
            __unused id<UIViewControllerTransitionCoordinatorContext> ctx) {
            [weakSelf flushPendingSnapshotApply];
        }];
    }
    [self scheduleSnapshotApplyFlushAfter:
        [self snapshotApplyCanRun] ? MAX(0.05, 0.4 - since) : 0.45];
    return YES;
}
/// Deferred reload for an async rebuild that installed
/// while covered/scrolling (see _pendingDisplayedReload).
- (void)flushPendingDisplayedReload {
    if (!_pendingDisplayedReload) { return; }
    BOOL scrolling = self.tableView.isDragging ||
        self.tableView.isDecelerating || self.tableView.isTracking;
    if (scrolling || ![self snapshotApplyCanRun]) {
        if (self.isViewLoaded && self.view.window &&
            !_displayedReloadScheduled) {
            _displayedReloadScheduled = YES;
            __weak typeof(self) weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.35 * NSEC_PER_SEC)),
                dispatch_get_main_queue(), ^{
                LCUpdaterSourceDetailViewController *controller =
                    weakSelf;
                if (!controller) { return; }
                controller->_displayedReloadScheduled = NO;
                [controller flushPendingDisplayedReload];
            });
        }
        return;
    }
    _pendingDisplayedReload = NO;
    [self.tableView reloadData];
}

/// Signature of the info/manage sections + title inputs
/// (everything except the app rows, whose identity is
/// _displayedAppsHash).
- (NSString *)detailSectionSignature {
    return [NSString stringWithFormat:
        @"%@|%@|%@|%lu|%d|%d|%@|%d|%d|%.0f|%@|%@|%lu|%lu|%@",
        _status.name ?: @"", _status.url.absoluteString ?: @"",
        _status.errorMessage ?: @"",
        (unsigned long)_status.appCount, _status.enabled,
        _status.isGitHub, _status.boundBundleIdentifier ?: @"",
        _status.usedCache, _status.hasTweakReleaseAssets,
        [_status.lastRefresh timeIntervalSinceReferenceDate],
        _repo.fullName ?: @"", _repo.bundleIdentifier ?: @"",
        (unsigned long)[self manageRowKinds].count,
        (unsigned long)[[LCUpdaterService sharedService]
            stateGeneration],
        self.title ?: @""];
}
/// Reload after a rebuild trigger, once: an async
/// rebuild with a cached list on screen defers to its
/// landing reload instead of reloading the stale list
/// now and the new list again on arrival (double
/// reloadData per publish/appearance/search).
- (void)reloadAfterRebuild {
    if (_rebuildPending && _displayedApps.count > 0) {
        return;
    }
    _pendingDisplayedReload = NO;
    _renderedDetailSignature = [self detailSectionSignature];
    _pendingDetailSignature = nil;
    [self.tableView reloadData];
}
- (void)applySnapshot:(LCUpdaterSnapshot *)snapshot {
    if ([self deferSnapshotApplyIfNeeded:snapshot]) {
        return;
    }
    _pendingSnapshotApply = nil;
    // Published-only, mirroring Browse: substitute the
    // published snapshot; with nothing published, keep
    // the current page (apps rebuilt from the status
    // already held, so first paint still renders).
    LCUpdaterSnapshot *latest =
        [LCUpdaterService sharedService].latestSnapshot;
    if (!LCUpdaterSnapshotIsPublished(snapshot, latest)) {
        if (!latest) {
            [self endRefreshingUnlessManualRefreshInFlight];
            [self rebuildDisplayedApps];
            [self reloadAfterRebuild];
            return;
        }
        snapshot = latest;
    }
    NSString *signature = LCUpdaterSnapshotDisplaySignatureCached(snapshot);
    [self endRefreshingUnlessManualRefreshInFlight];
    if (_snapshot && signature.length &&
        [signature isEqualToString:_lastDisplaySignature]) {
        // C08: no display change. A deferred rebuild
        // reload still owes the table its catch-up.
        [self flushPendingDisplayedReload];
        return;
    }
    NSUInteger oldDisplayedCount = _displayedApps.count;
    NSUInteger oldDisplayedHash = _displayedAppsHash;
    _snapshot = snapshot;
    _lastDisplaySignature = signature;
    _displayMap = LCUpdaterSourceDisplayMap(snapshot);
    NSArray<LCSourceStatus *> *items = _status.isGitHub ? snapshot.gitHubStatuses : snapshot.jsonStatuses;
    for (LCSourceStatus *status in items) {
        if ([self statusMatches:status]) {
            _status = status;
            break;
        }
    }
    LCUpdaterSourceDisplayIdentity *identity =
        LCUpdaterDisplayIdentityForStatus(_status, _displayMap);
    self.title = identity.wideDisplayName.length
        ? identity.wideDisplayName : LCLocalized(@"Source Details");
    [self refreshRepo];
    _pendingDetailSignature = [self detailSectionSignature];
    [self rebuildDisplayedApps];
    if (_rebuildPending && oldDisplayedCount > 0) {
        // Cached list stays up; the async landing reloads
        // once (or skips when hash+signature both match).
        return;
    }
    // C08: same apps in same order -> visible rows only. Identity
    // by bundle+name with occurrence suffix (duplicates distinct).
    // Pending async rebuild: _displayedApps is still
    // oldDisplayed itself, so the comparison below would
    // trivially pass and reloadRows would repaint stale
    // rows as if they were the new list. Force reloadData
    // (info/manage sections are new; apps paint Loading or
    // the stale list, untappable until install).
    // Hash compare (computed with the filter/sort)
    // instead of an O(N) string walk on the main thread.
    BOOL sameOrder = !_rebuildPending &&
        oldDisplayedCount > 0 &&
        oldDisplayedCount == _displayedApps.count &&
        oldDisplayedHash == _displayedAppsHash;
    NSArray<NSIndexPath *> *rows = self.tableView.indexPathsForVisibleRows;
    // Counts gate: sameOrder only covers the Apps section.
    // The Manage section shrinks/grows when
    // hasTweakReleaseAssets flips (Import-as-Tweak row), and
    // reloadRows inside begin/endUpdates with a changed
    // section count is an invalid update (crash) — the
    // visible rows can even name a row that no longer
    // exists. Any count change takes the reloadData path.
    BOOL countsMatch =
        [self.tableView numberOfSections] == 3 &&
        [self.tableView numberOfRowsInSection:0] == 5 &&
        [self.tableView numberOfRowsInSection:1] ==
            (NSInteger)[self manageRowKinds].count &&
        [self.tableView numberOfRowsInSection:2] ==
            (NSInteger)MAX(_displayedApps.count, 1);
    // This apply reloads below (visible rows or full),
    // superseding any deferred rebuild reload.
    _pendingDisplayedReload = NO;
    _renderedDetailSignature = _pendingDetailSignature;
    _pendingDetailSignature = nil;
    if (sameOrder && countsMatch && rows.count) {
        [self.tableView beginUpdates];
        [self.tableView reloadRowsAtIndexPaths:rows
                              withRowAnimation:UITableViewRowAnimationNone];
        [self.tableView endUpdates];
    } else {
        [self.tableView reloadData];
    }
}
- (NSString *)sortTitle:(LCUpdaterBrowseSort)sort {
    switch (sort) {
        case LCUpdaterBrowseSortRecent: return LCLocalized(@"Recently Updated");
        case LCUpdaterBrowseSortName: return LCLocalized(@"Name A–Z");
        case LCUpdaterBrowseSortDefault:
        default: return LCLocalized(@"Default Order");
    }
}
- (void)refreshSortMenu {
    __weak typeof(self) weakSelf = self;
    NSMutableArray<UIMenuElement *> *sortActions = [NSMutableArray array];
    NSArray<NSNumber *> *sorts = @[@(LCUpdaterBrowseSortDefault),
                                   @(LCUpdaterBrowseSortRecent),
                                   @(LCUpdaterBrowseSortName)];
    NSArray<NSString *> *sortSymbols = @[@"arrow.up.arrow.down", @"clock",
                                         @"textformat.abc"];
    for (NSUInteger i = 0; i < sorts.count; i++) {
        LCUpdaterBrowseSort sort =
            (LCUpdaterBrowseSort)sorts[i].integerValue;
        UIAction *action = [UIAction actionWithTitle:[self sortTitle:sort]
                                               image:[UIImage systemImageNamed:sortSymbols[i]]
                                          identifier:nil
                                             handler:^(__unused UIAction *a) {
            [weakSelf selectSort:sort];
        }];
        action.state = sort == _sort ? UIMenuElementStateOn
                                     : UIMenuElementStateOff;
        [sortActions addObject:action];
    }
    _sortItem.menu = [UIMenu menuWithTitle:LCLocalized(@"Sort")
                                 children:sortActions];
    _sortItem.accessibilityValue =
        LCLocalizedFormat(@"Current: %@", [self sortTitle:_sort]);
}
- (void)selectSort:(LCUpdaterBrowseSort)sort {
    if (sort == _sort) {
        return;
    }
    _sort = sort;
    [[NSUserDefaults standardUserDefaults]
        setObject:LCUpdaterBrowseSortStoredValue(sort)
           forKey:kLCUpdaterSourceDetailSortKey];
    LCUpdaterLightHaptic();
    [self refreshSortMenu];
    [self rebuildDisplayedApps];
    [self reloadAfterRebuild];
}
/// This source's apps after the search query and sort, in the
/// same matching/ordering semantics as the Sources list
/// (default = the order the source lists them in). Large
/// sources compute on a serial background queue (generation-
/// guarded, latest wins) instead of filtering + sorting
/// thousands of apps on the main thread per publish /
/// keystroke / appearance; the query is normalized once for
/// the whole list. Small sources stay synchronous so first
/// paint and the applySnapshot visible-rows path are exact.
- (NSArray<LCSourceApp *> *)computeDisplayedAppsForStatus:(LCSourceStatus *)status
                                                    query:(NSString *)query
                                                     sort:(LCUpdaterBrowseSort)sort {
    NSString *normalizedQuery =
        LCUpdaterNormalizeBrowseQuery(query).lowercaseString;
    NSMutableArray<LCSourceApp *> *matched = [NSMutableArray array];
    for (LCSourceApp *app in status.apps ?: @[]) {
        if (LCUpdaterBrowseMatchesNormalizedQuery(
                normalizedQuery, app.name, app.bundleIdentifier,
                app.sourceName, app.gitHubFullName)) {
            [matched addObject:app];
        }
    }
    return LCUpdaterBrowseSortedItems(matched, sort,
        ^NSString *(LCSourceApp *app) { return app.name; },
        ^NSDate *(LCSourceApp *app) {
            return app.latestVersion.releaseDate;
        },
        ^NSString *(LCSourceApp *app) { return app.sourceName; },
        ^NSString *(LCSourceApp *app) {
            return LCTrimmedBundleIdentifier(app.bundleIdentifier);
        });
}
- (void)installDisplayedApps:(NSArray<LCSourceApp *> *)apps
                        hash:(NSUInteger)hash {
    _displayedApps = apps ?: @[];
    _displayedAppsHash = hash;
    _rebuildPending = NO;
    _cellVMs = nil;
    _cellVMBuiltCount = 0;
}
- (void)rebuildDisplayedApps {
    // Atomic: the background queue reads this to abort
    // superseded rounds while main bumps it.
    NSUInteger generation = __atomic_add_fetch(
        &_rebuildGeneration, 1, __ATOMIC_RELAXED);
    // Inputs the currently rendered list was built under,
    // captured before overwriting: the async landing skip
    // below must not skip when only language/state moved
    // (identity hash + count are blind to both, and the
    // visible cells still show the old language/state).
    NSString *previousLanguage = _renderedLanguage;
    NSInteger previousStateGeneration =
        _renderedStateGeneration;
    BOOL hadPreviousInputs = previousLanguage != nil;
    LCSourceStatus *status = _status;
    NSString *query = _search.searchBar.text;
    LCUpdaterBrowseSort sort = _sort;
    _lastRebuildStatus = status;
    _lastRebuildQuery = [query copy];
    _lastRebuildSort = sort;
    _lastRebuildStateGeneration =
        [[LCUpdaterService sharedService] stateGeneration];
    _lastRebuildLanguage = [NSString stringWithFormat:@"%@|%@",
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @""];
    _hasRebuildInputs = YES;
    // Small sources stay synchronous (first paint exact,
    // no Loading flash); >=500 filter+sort+hash run on
    // the background queue below.
    if (status.apps.count < 500) {
        NSArray<LCSourceApp *> *apps =
            [self computeDisplayedAppsForStatus:status
                                          query:query sort:sort];
        [self installDisplayedApps:apps
                              hash:LCUpdaterDisplayedAppsHash(apps)];
        _renderedLanguage = _lastRebuildLanguage;
        _renderedStateGeneration =
            (NSInteger)_lastRebuildStateGeneration;
        return;
    }
    _rebuildPending = YES;
    NSUInteger oldHash = _displayedAppsHash;
    NSUInteger oldCount = _displayedApps.count;
    static dispatch_queue_t rebuildQueue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rebuildQueue = dispatch_queue_create(
            "com.lcappupdater.source-detail", DISPATCH_QUEUE_SERIAL);
    });
    __weak typeof(self) weakSelf = self;
    dispatch_async(rebuildQueue, ^{
        LCUpdaterSourceDetailViewController *queued = weakSelf;
        if (!queued ||
            __atomic_load_n(&queued->_rebuildGeneration,
                            __ATOMIC_RELAXED) != generation) {
            return; // superseded before it even started
        }
        NSArray<LCSourceApp *> *apps =
            [queued computeDisplayedAppsForStatus:status
                                            query:query sort:sort];
        NSUInteger hash = LCUpdaterDisplayedAppsHash(apps);
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterSourceDetailViewController *controller = weakSelf;
            if (!controller ||
                controller->_rebuildGeneration != generation) {
                return;
            }
            [controller installDisplayedApps:apps hash:hash];
            // Same list + same detail sections as already
            // rendered: the cached paint was exact, skip
            // the landing reload entirely.
            if (hash == oldHash && apps.count == oldCount &&
                oldCount > 0 && hadPreviousInputs &&
                [previousLanguage isEqualToString:
                    controller->_lastRebuildLanguage] &&
                previousStateGeneration ==
                    (NSInteger)controller
                        ->_lastRebuildStateGeneration &&
                (!controller->_pendingDetailSignature ||
                 [controller->_pendingDetailSignature
                     isEqualToString:
                         controller->_renderedDetailSignature])) {
                controller->_pendingDetailSignature = nil;
                controller->_pendingDisplayedReload = NO;
                return;
            }
            controller->_renderedDetailSignature =
                controller->_pendingDetailSignature ?:
                    [controller detailSectionSignature];
            controller->_pendingDetailSignature = nil;
            controller->_renderedLanguage =
                controller->_lastRebuildLanguage;
            controller->_renderedStateGeneration =
                (NSInteger)controller
                    ->_lastRebuildStateGeneration;
            // Covered/scrolling landing reloads mid-scroll
            // or inside the covering transition; defer the
            // reload until settled (rows untappable via
            // _pendingDisplayedReload meanwhile).
            BOOL scrolling = controller.tableView.isDragging ||
                controller.tableView.isDecelerating ||
                controller.tableView.isTracking;
            if (scrolling || ![controller snapshotApplyCanRun]) {
                controller->_pendingDisplayedReload = YES;
                [controller flushPendingDisplayedReload];
            } else {
                controller->_pendingDisplayedReload = NO;
                [controller.tableView reloadData];
            }
        });
    });
}
/// Lazy VM for a displayed row, sparse-cached like
/// Browse (cap-bounded); nil + *outPending while the large-
/// list match index builds off-main.
- (LCUpdaterBrowseCellVM *)cellVMAtRow:(NSUInteger)row
                               pending:(BOOL *)outPending {
    if (outPending) { *outPending = NO; }
    if (row >= _displayedApps.count) { return nil; }
    // Hit path validates every stamp the miss path would:
    // pointer/count plus state generation and language. A
    // state change (ignore/bind/unlock) or language switch
    // does not always publish a new snapshot or rebuild this
    // controller first, and the old pointer-only hit served
    // the stale VM indefinitely in that window. The token
    // compare is the only allocation; state is an integer.
    if (_cellVMs &&
        _cellVMSnapshot == _snapshot &&
        _cellVMDisplayMap == _displayMap &&
        _cellVMStateGeneration ==
            [[LCUpdaterService sharedService] stateGeneration]) {
        LCUpdaterBrowseCellVM *slot = _cellVMs[@(row)];
        if (slot) {
            NSString *language = [NSString stringWithFormat:@"%@|%@",
                [[NSUserDefaults standardUserDefaults]
                    stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
                LCUpdaterUILocale().localeIdentifier ?: @""];
            if ([_cellVMLanguage isEqualToString:language]) {
                return slot;
            }
        }
    }
    NSString *language = [NSString stringWithFormat:@"%@|%@",
        [[NSUserDefaults standardUserDefaults]
            stringForKey:LCUpdaterLanguageDefaultsKey] ?: @"",
        LCUpdaterUILocale().localeIdentifier ?: @""];
    NSUInteger stateGeneration =
        [[LCUpdaterService sharedService] stateGeneration];
    if (!_cellVMs ||
        _cellVMSnapshot != _snapshot ||
        _cellVMDisplayMap != _displayMap ||
        _cellVMStateGeneration != stateGeneration ||
        ![_cellVMLanguage isEqualToString:language]) {
        _cellVMs = [NSMutableDictionary dictionary];
        _cellVMBuiltCount = 0;
        _cellVMSnapshot = _snapshot;
        _cellVMDisplayMap = _displayMap;
        _cellVMStateGeneration = stateGeneration;
        _cellVMLanguage = language;
    }
    BOOL pending = NO;
    LCUpdaterBrowseCellVM *vm = LCUpdaterBuildSourceAppCellVM(
        _displayedApps[row], _snapshot, _displayMap, &pending);
    if (pending) {
        if (outPending) { *outPending = YES; }
        return nil;
    }
    if (!vm) { return nil; }
    if (_cellVMBuiltCount >= 2000) {
        // Cap reset drops only built VMs (<=2000), not an
        // O(N) slot array; release off-main.
        NSMutableDictionary *old = _cellVMs;
        _cellVMs = [NSMutableDictionary dictionary];
        _cellVMBuiltCount = 0;
        dispatch_async(dispatch_get_global_queue(
            QOS_CLASS_UTILITY, 0), ^{ (void)old; });
    }
    _cellVMs[@(row)] = vm;
    _cellVMBuiltCount++;
    return vm;
}
- (void)tableView:(UITableView *)tableView
    prefetchRowsAtIndexPaths:(NSArray<NSIndexPath *> *)indexPaths {
    NSTimeInterval start = [NSDate timeIntervalSinceReferenceDate];
    // Count budget like Browse list prefetch: a fast fling
    // hands over hundreds of rows and building a VM + icon
    // load for each starves scrolling; rows past the budget
    // build lazily in cellForRow.
    NSUInteger budget = 16;
    for (NSIndexPath *indexPath in indexPaths) {
        if (budget == 0) { break; }
        if (indexPath.section != 2) { continue; }
        budget--;
        // Prefetch is a hint, not a deadline: stop building
        // VMs once this callback has spent its frame budget.
        if ([NSDate timeIntervalSinceReferenceDate] - start > 0.004) {
            break;
        }
        BOOL pending = NO;
        LCUpdaterBrowseCellVM *vm =
            [self cellVMAtRow:(NSUInteger)indexPath.row
                      pending:&pending];
        // Installed icon wins over the remote one in the
        // cell, so prefetching the remote icon for such a
        // row is pure waste (Browse parity). Pending rows
        // show the remote icon in the placeholder: keep it.
        LCInstalledApp *vmInstalled = [(id)vm valueForKey:@"installed"];
        if (!vmInstalled.icon && indexPath.row >= 0 &&
            indexPath.row < (NSInteger)_displayedApps.count) {
            NSURL *iconURL = _displayedApps[indexPath.row].iconURL;
            if (iconURL &&
                ![[LCUpdaterIconLoader sharedLoader]
                    cachedIconForURL:iconURL]) {
                [[LCUpdaterIconLoader sharedLoader]
                    loadIconURL:iconURL completion:nil];
            }
        }
    }
}
- (void)matchIndexDidBecomeReady:(NSNotification *)note {
    if (note.object != _snapshot || !self.isViewLoaded) { return; }
    // Pending placeholders reconfigure in place.
    NSMutableArray<NSIndexPath *> *rows = [NSMutableArray array];
    for (NSIndexPath *indexPath in
             self.tableView.indexPathsForVisibleRows ?: @[]) {
        if (indexPath.section == 2) { [rows addObject:indexPath]; }
    }
    if (rows.count) {
        [self.tableView reloadRowsAtIndexPaths:rows
                              withRowAnimation:UITableViewRowAnimationNone];
    }
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer; (void)otherGestureRecognizer;
    return YES;
}
- (void)handleBlankTap:(UITapGestureRecognizer *)tap {
    if (!_search.searchBar.isFirstResponder) {
        return;
    }
    CGPoint point = [tap locationInView:self.tableView];
    NSIndexPath *indexPath =
        [self.tableView indexPathForRowAtPoint:point];
    // The empty-state row ("No matching apps") is a row,
    // so it used to count as on-row and never resigned;
    // it has no navigation of its own (its Retry button
    // still fires: this tap never consumes touches).
    if (!indexPath ||
        [[self.tableView cellForRowAtIndexPath:indexPath]
            isKindOfClass:[LCUpdaterEmptyCell class]]) {
        [_search.searchBar resignFirstResponder];
    }
}
- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    _searchGeneration++;
    searchBar.text = nil;
    _search.active = NO;
    [self rebuildDisplayedApps];
    [self reloadAfterRebuild];
}
- (void)searchBarTextDidEndEditing:(UISearchBar *)searchBar {
    // Same as Installed/Browse: blank-tap / Search-key
    // resign records the query (deduped in the recorder)
    // instead of waiting for search dismissal, which a
    // following Cancel clears first.
    LCUpdaterRecordSearchQuery(searchBar.text);
}
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    LCUpdaterRecordSearchQuery(searchBar.text);
    LCUpdaterApplySearchSuggestions(_search);
    [searchBar resignFirstResponder];
}
- (void)didDismissSearchController:(UISearchController *)searchController {
    LCUpdaterRecordSearchQuery(searchController.searchBar.text);
    LCUpdaterApplySearchSuggestions(_search);
}
- (void)searchController:(UISearchController *)searchController
    didSelectSearchSuggestion:(UISearchSuggestionItem *)searchSuggestion
    API_AVAILABLE(ios(16.0)) {
    NSString *query = searchSuggestion.representedObject;
    if ([query isKindOfClass:[NSString class]]) {
        searchController.searchBar.text = query;
        [self updateSearchResultsForSearchController:searchController];
        // Picking a suggestion is a finished search, like
        // the Search key: record it and drop the keyboard.
        LCUpdaterRecordSearchQuery(query);
        [searchController.searchBar resignFirstResponder];
    }
}
- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    // Debounce typing; clearing the query applies immediately.
    NSUInteger generation = ++_searchGeneration;
    if (LCUpdaterNormalizeBrowseQuery(_search.searchBar.text).length == 0) {
        [self rebuildDisplayedApps];
        [self reloadAfterRebuild];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (controller && controller->_searchGeneration == generation) {
            [controller rebuildDisplayedApps];
            [controller reloadAfterRebuild];
        }
    });
}
- (void)refreshRepo {
    if (_status.isGitHub) {
        for (LCGitHubRepo *repo in [[LCUpdaterService sharedService] gitHubRepos]) {
            if ([repo.fullName caseInsensitiveCompare:_status.gitHubFullName] == NSOrderedSame) {
                _repo = repo;
                return;
            }
        }
    }
    _repo = nil;
}
/// Bind page push. With a snapshot the installed list is
/// already scanned; without one the fallback scan (file
/// system + plist + icon loads) runs off-main instead of
/// freezing the tap, and pushes only if this page is
/// still on top for the same repo.
- (void)openBindPage {
    if (!_repo) {
        LCUpdaterShowToastOnController(self,
            LCLocalized(@"This GitHub repository is no longer in the source list. Go back and refresh."),
            LCUpdaterToastStyleInfo);
        return;
    }
    NSArray<LCInstalledApp *> *apps = _snapshot.installedApps;
    if (apps) {
        LCUpdaterBindViewController *page =
            [[LCUpdaterBindViewController alloc] initWithRepo:_repo
                                                    installed:apps];
        [self.navigationController pushViewController:page
                                             animated:YES];
        return;
    }
    if (_bindScanInFlight) { return; }
    _bindScanInFlight = YES;
    NSUInteger generation = ++_bindScanGeneration;
    LCGitHubRepo *repo = _repo;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(
        QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<LCInstalledApp *> *scanned =
            [[LCUpdaterService sharedService] scanInstalledApps];
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterSourceDetailViewController *controller =
                weakSelf;
            if (!controller) { return; }
            controller->_bindScanInFlight = NO;
            if (controller->_bindScanGeneration != generation ||
                controller->_repo != repo ||
                controller.navigationController.topViewController !=
                    controller) {
                return;
            }
            LCUpdaterBindViewController *page =
                [[LCUpdaterBindViewController alloc]
                    initWithRepo:repo installed:scanned];
            [controller.navigationController
                pushViewController:page animated:YES];
        });
    });
}
- (void)manualRefresh {
    [_refresh beginRefreshing];
    NSUInteger generation = [self beginManualRefreshOwnership];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshAllSettledWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (controller->_manualRefreshGeneration == generation) {
            controller->_manualRefreshInFlight = NO;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        LCUpdaterShowRefreshResultToast(controller, snapshot);
    }];
}
// Per-source retry: reloads only this source and merges it into the snapshot,
// instead of re-fetching every source (the old behaviour of this page).
- (void)retrySingleSource {
    [_refresh beginRefreshing];
    NSUInteger generation = [self beginManualRefreshOwnership];
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService] refreshSingleSourceWithStatus:_status completion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterSourceDetailViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        if (controller->_manualRefreshGeneration == generation) {
            controller->_manualRefreshInFlight = NO;
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        [controller applySnapshot:snapshot];
        LCSourceStatus *now = nil;
        for (LCSourceStatus *st in
             [snapshot.jsonStatuses arrayByAddingObjectsFromArray:
                 snapshot.gitHubStatuses ?: @[]]) {
            if ([controller statusMatches:st]) { now = st; break; }
        }
        // Cache-served is not a clean refresh either.
        BOOL ok = now && !now.errorMessage.length && !now.usedCache;
        LCUpdaterNotifyHaptic(ok);
        LCUpdaterShowToastOnController(controller,
            ok ? LCLocalized(@"Refreshed")
               : (now.errorMessage.length ? now.errorMessage
                   : (LCUpdaterSourceWarningText(snapshot, nil)
                      ?: LCLocalized(@"Refresh failed"))),
            ok ? LCUpdaterToastStyleSuccess
               : LCUpdaterToastStyleWarning);
    }];
}
- (void)sourceEnabledToggled:(UISwitch *)toggle {
    [[LCUpdaterService sharedService] setSourceEnabled:toggle.on
                                             forStatus:_status];
    LCUpdaterLightHaptic();
    LCUpdaterShowToastOnController(self, LCLocalized(@"Saved"),
                                   LCUpdaterToastStyleSuccess);
    [self.tableView reloadData];
    // Refresh rebuilds the snapshot without (or with) this source:
    // browse, matching and badge all follow from that.
    LCUpdaterRefreshAfterSourceChange();
}
- (NSArray<NSNumber *> *)manageRowKinds {
    NSMutableArray<NSNumber *> *kinds =
        [NSMutableArray arrayWithObject:@(LCUpdaterSourceManageRowEnabled)];
    if (_status.isGitHub && _status.hasTweakReleaseAssets &&
        _status.gitHubFullName.length) {
        [kinds addObject:@(LCUpdaterSourceManageRowImportTweak)];
    }
    if (_status.isGitHub) {
        [kinds addObject:@(LCUpdaterSourceManageRowBind)];
    }
    [kinds addObject:@(LCUpdaterSourceManageRowRetry)];
    [kinds addObject:@(LCUpdaterSourceManageRowDelete)];
    return kinds;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 5; // Address, Status, Last Success, Last Failure, Error
    }
    if (section == 1) {
        return (NSInteger)[self manageRowKinds].count;
    }
    return _displayedApps.count > 0 ? (NSInteger)_displayedApps.count : 1;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return LCLocalized(@"Source Information");
    }
    if (section == 1) {
        return LCLocalized(@"Manage");
    }
    return LCLocalizedFormat(@"Apps · %lu", (unsigned long)_displayedApps.count);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return _status.errorMessage.length ? _status.errorMessage : nil;
    }
    if (section == 1 && _status.isGitHub) {
        return nil;
    }
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"info"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"info"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
        LCUpdaterStyleSettingsCell(cell);
        NSString *infoSymbol = @[@"link", @"checkmark.circle", @"clock",
            @"exclamationmark.triangle", @"xmark.circle"][(NSUInteger)MIN(indexPath.row, 4)];
        LCUpdaterSetCellIconTile(cell, infoSymbol,
            indexPath.row == 4 && _status.errorMessage.length
                ? [UIColor systemOrangeColor] : [UIColor systemBlueColor]);
        if (indexPath.row == 0) {
            LCUpdaterSourceDisplayIdentity *identity =
                LCUpdaterDisplayIdentityForStatus(_status, _displayMap);
            cell.textLabel.text = _status.isGitHub ? LCLocalized(@"Repository") : LCLocalized(@"Address");
            cell.detailTextLabel.text = identity.spokenOrigin;
        } else if (indexPath.row == 1) {
            cell.textLabel.text = LCLocalized(@"Status");
            NSString *state = LCLocalized(@"Normal");
            if (!_status.enabled) {
                state = LCLocalized(@"Disabled");
            } else if (_status.usedCache) {
                state = LCLocalized(@"Using Cache");
            } else if (_status.errorMessage.length) {
                state = LCLocalized(@"Failed to Load");
            }
            cell.detailTextLabel.text = LCLocalizedFormat(@"%@ · Apps: %lu", state, (unsigned long)_status.apps.count);
        } else if (indexPath.row == 2) {
            cell.textLabel.text = LCLocalized(@"Last Success");
            NSDate *success = _status.lastSuccessAt;
            cell.detailTextLabel.text = success
                ? LCFormatRefreshText(success)
                : LCLocalized(@"Never");
        } else if (indexPath.row == 3) {
            cell.textLabel.text = LCLocalized(@"Last Failure");
            cell.detailTextLabel.text = _status.lastFailureAt
                ? LCFormatRefreshText(_status.lastFailureAt)
                : LCLocalized(@"Never");
        } else {
            cell.textLabel.text = LCLocalized(@"Error");
            cell.detailTextLabel.text = _status.errorMessage.length
                ? _status.errorMessage
                : LCLocalized(@"None");
            cell.detailTextLabel.textColor = _status.errorMessage.length
                ? [UIColor systemOrangeColor]
                : [UIColor secondaryLabelColor];
        }
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"manage"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"manage"];
        }
        cell.textLabel.textColor = [UIColor labelColor];
        cell.detailTextLabel.text = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;
        // Keep an existing switch for reuse; other rows clear it.
        if (![cell.accessoryView isKindOfClass:[UISwitch class]]) {
            cell.accessoryView = nil;
        }
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        LCUpdaterStyleSettingsCell(cell);
        LCUpdaterSourceManageRow rowKind =
            (LCUpdaterSourceManageRow)[self manageRowKinds][(NSUInteger)indexPath.row].integerValue;
        if (rowKind == LCUpdaterSourceManageRowEnabled) {
            LCUpdaterSetCellIconTile(cell, @"power", [UIColor systemGreenColor]);
            cell.textLabel.text = LCLocalized(@"Enabled");
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            LCUpdaterReuseSwitch(cell, _status.enabled,
                                 LCLocalized(@"Enabled"), self,
                                 @selector(sourceEnabledToggled:));
        } else if (rowKind == LCUpdaterSourceManageRowImportTweak) {
            cell.accessoryView = nil;
            LCUpdaterSetCellIconTile(cell, @"shippingbox", [UIColor systemBlueColor]);
            cell.textLabel.text = LCLocalized(@"Import as Tweak");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (rowKind == LCUpdaterSourceManageRowBind) {
            cell.accessoryView = nil;
            LCUpdaterSetCellIconTile(cell, @"link", [UIColor systemBlueColor]);
            cell.textLabel.text = LCLocalized(@"Link Installed App");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.detailTextLabel.text = _repo.bundleIdentifier.length ? _repo.bundleIdentifier : LCLocalized(@"Not Linked");
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        } else if (rowKind == LCUpdaterSourceManageRowRetry) {
            cell.accessoryView = nil;
            LCUpdaterSetCellIconTile(cell, @"arrow.clockwise", [UIColor systemBlueColor]);
            cell.textLabel.text = LCLocalized(@"Retry This Source");
            cell.textLabel.textColor = [UIColor systemBlueColor];
            cell.detailTextLabel.text = LCLocalized(@"Reloads only this source, not the others");
        } else {
            cell.accessoryView = nil;
            LCUpdaterSetCellIconTile(cell, @"trash", [UIColor systemRedColor]);
            cell.textLabel.text = _status.isGitHub ? LCLocalized(@"Delete Repository") : LCLocalized(@"Delete Source");
            cell.textLabel.textColor = [UIColor systemRedColor];
        }
        return cell;
    }
    if (_displayedApps.count == 0) {
        LCUpdaterEmptyCell *empty = [tableView dequeueReusableCellWithIdentifier:@"empty" forIndexPath:indexPath];
        empty.actionHandler = nil;
        if (_rebuildPending) {
            // Async rebuild has not installed yet: the empty
            // list is not a result, never claim no matches /
            // no apps for a source still being filtered.
            [empty configureSymbol:@"arrow.clockwise" title:LCLocalized(@"Loading sources") detail:nil actionTitle:nil];
        } else if (_status.apps.count > 0) {
            [empty configureSymbol:@"magnifyingglass" title:LCLocalized(@"No matching apps") detail:LCLocalized(@"Try another keyword or clear the search.") actionTitle:nil];
        } else if (_status.errorMessage.length) {
            [empty configureSymbol:@"exclamationmark.triangle" title:LCLocalized(@"This source failed to load") detail:_status.errorMessage actionTitle:LCLocalized(@"Retry This Source")];
            __weak typeof(self) weakSelf = self;
            empty.actionHandler = ^{
                [weakSelf retrySingleSource];
            };
        } else if (!_status.enabled) {
            [empty configureSymbol:@"pause.circle" title:LCLocalized(@"Source Disabled") detail:nil actionTitle:nil];
        } else {
            [empty configureSymbol:@"tray" title:LCLocalized(@"No apps in this source") detail:nil actionTitle:nil];
        }
        return empty;
    }
    LCUpdaterAppCell *cell = [tableView dequeueReusableCellWithIdentifier:@"app" forIndexPath:indexPath];
    if (indexPath.row < 0 ||
        indexPath.row >= (NSInteger)_displayedApps.count) {
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.actionHandler = nil;
        return cell;
    }
    LCSourceApp *app = _displayedApps[indexPath.row];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    BOOL pending = NO;
    LCUpdaterBrowseCellVM *vm =
        [self cellVMAtRow:(NSUInteger)indexPath.row pending:&pending];
    if (vm) {
        LCUpdaterApplySourceAppCellVM(cell, vm, self);
    } else if (pending) {
        LCUpdaterConfigurePendingSourceAppCell(cell, app);
    } else {
        LCUpdaterConfigureSourceAppCell(cell, app, _snapshot,
                                        _displayMap ?: @{}, self, NO, nil);
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 1) {
        LCUpdaterSourceManageRow rowKind =
            (LCUpdaterSourceManageRow)[self manageRowKinds][(NSUInteger)indexPath.row].integerValue;
        if (rowKind == LCUpdaterSourceManageRowEnabled) {
            return; // Enabled switch row
        }
        if (rowKind == LCUpdaterSourceManageRowImportTweak) {
            LCUpdaterLightHaptic();
            LCUpdaterOpenTweakGitHubImport(LCUpdaterPluginContainer(self),
                                           _status.gitHubFullName);
            return;
        }
        if (rowKind == LCUpdaterSourceManageRowRetry) {
            if (!_status.enabled) { return; }
            LCUpdaterLightHaptic();
            [self retrySingleSource];
            return;
        }
        if (rowKind == LCUpdaterSourceManageRowBind) {
            [self openBindPage];
            return;
        }
        __weak typeof(self) weakSelf = self;
        LCSourceStatus *status = _status;
        LCUpdaterConfirmSourceDeletion(self, status, _repo, ^{
            for (UIViewController *controller in weakSelf.navigationController.viewControllers) {
                if ([controller isKindOfClass:[LCUpdaterSourcesViewController class]]) {
                    [(LCUpdaterSourcesViewController *)controller removeSourceFromDisplay:status];
                    break;
                }
            }
            LCUpdaterRefreshAfterSourceChange();
            [weakSelf.navigationController popViewControllerAnimated:YES];
        });
        return;
    }
    if (indexPath.section == 2 && !_rebuildPending &&
        !_pendingDisplayedReload &&
        indexPath.row >= 0 &&
        indexPath.row < (NSInteger)_displayedApps.count) {
        // Pending: visible rows are the previous list under
        // a new query/sort/snapshot; opening one would push
        // a detail page for an app the current inputs may
        // not even contain. Bounds guard covers a shrink
        // racing the tap.
        LCSourceApp *app = _displayedApps[indexPath.row];
        // One combined resolve instead of match-then-
        // installed rescanning claims twice (Browse tap).
        LCAppUpdateMatch *match = nil;
        LCInstalledApp *installed = nil;
        LCUpdaterMatchAndInstalledForSourceApp(
            _snapshot, app, &match, &installed);
        LCUpdaterVersionsViewController *page = [[LCUpdaterVersionsViewController alloc] initWithTitle:app.name
                                                                                            installed:installed
                                                                                             versions:app.versions
                                                                                                match:match
                                                                                     bundleIdentifier:LCUpdaterEffectiveBundleForSourceApp(app, installed)
                                                                                              iconURL:app.iconURL];
        page.appDescription = app.appDescription;
        page.appSubtitle = app.subtitle;
        page.selectedSourceApp = app;
        page.sourceDisplayMap = _displayMap;
        [self.navigationController pushViewController:page animated:YES];
    } else if (indexPath.section == 2) {
        // Empty-state row / stale-list no-op tap (also the
        // VoiceOver path, where the blank-area tap gesture
        // never fires): drop the search keyboard.
        [_search.searchBar resignFirstResponder];
    }
}
@end

