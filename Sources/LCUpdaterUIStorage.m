// LCAppUpdater — Storage / Log UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - Storage page (Settings > Data > Storage)

/// Cancellation for one storage scan. A newer reload (or
/// dealloc) cancels the previous token; background stages
/// check it between categories and inside the file walk,
/// so a superseded scan stops instead of running to
/// completion behind the fresh one. Atomic: set on main,
/// read on utility queues.
@interface LCStorageScanToken : NSObject
@property (atomic, assign) BOOL cancelled;
/// Set when the 100k entry cap stopped a walk with entries
/// left: totals are a floor, not the real size.
@property (atomic, assign) BOOL truncated;
@end

@implementation LCStorageScanToken
@end

/// Bounded recursive scan of regular files under `roots` for the
/// storage page. Symlinks are never followed or counted (lstat):
/// a planted link must not pull outside files into a clean. Runs
/// on a background queue; `protectedNames` (file names, resume
/// data) marks matching files in-use. Depth and entry count are
/// capped so a pathological tree cannot stall the page.
static NSArray<LCUpdaterStorageItem *> *
LCUpdaterStorageScanRootsProtected(
    NSArray<NSString *> *roots, BOOL recursive,
    NSSet<NSString *> *protectedNames,
    NSSet<NSString *> *protectedDirectories,
    LCStorageScanToken *token);
static NSArray<LCUpdaterStorageItem *> *LCUpdaterStorageScanRoots(
    NSArray<NSString *> *roots, BOOL recursive,
    NSSet<NSString *> *protectedNames,
    LCStorageScanToken *token) {
    return LCUpdaterStorageScanRootsProtected(roots, recursive,
                                              protectedNames, nil,
                                              token);
}

static NSArray<LCUpdaterStorageItem *> *
LCUpdaterStorageScanRootsProtected(
    NSArray<NSString *> *roots, BOOL recursive,
    NSSet<NSString *> *protectedNames,
    NSSet<NSString *> *protectedDirectories,
    LCStorageScanToken *token) {
    NSMutableArray<LCUpdaterStorageItem *> *items = [NSMutableArray array];
    NSUInteger visited = 0;
    for (NSString *root in roots) {
        if (!root.length) {
            continue;
        }
        NSMutableArray<NSArray *> *stack =
            [NSMutableArray arrayWithObject:@[root, @0]];
        while (stack.count && visited < 100000) {
            if ((visited & 127) == 0 && token.cancelled) {
                return items;
            }
            NSArray *entry = stack.lastObject;
            [stack removeLastObject];
            NSString *path = entry[0];
            NSUInteger depth = [entry[1] unsignedIntegerValue];
            struct stat fileStat;
            if (lstat(path.fileSystemRepresentation, &fileStat) != 0) {
                continue;
            }
            visited++;
            if (S_ISREG(fileStat.st_mode)) {
                // Atomic-write temp files are never counted or
                // cleaned: a writer may still own them.
                if (LCUpdaterStorageIsAtomicTempFileName(
                        path.lastPathComponent)) {
                    continue;
                }
                BOOL protectedName = protectedNames &&
                    [protectedNames containsObject:path.lastPathComponent];
                if (!protectedName && protectedDirectories.count) {
                    NSString *standard =
                        path.stringByStandardizingPath;
                    for (NSString *directory in
                         protectedDirectories) {
                        if ([standard hasPrefix:
                                [directory stringByAppendingString:
                                    @"/"]]) {
                            protectedName = YES;
                            break;
                        }
                    }
                }
                LCUpdaterStorageItem *item = [LCUpdaterStorageItem
                    itemWithPath:path
                            size:(int64_t)fileStat.st_size
                    modifiedDate:[NSDate
                        dateWithTimeIntervalSince1970:
                            (NSTimeInterval)fileStat.st_mtimespec.tv_sec]
                bundleIdentifier:nil
                         version:nil
                      protection:protectedName
                          ? LCUpdaterStorageProtectionInUse
                          : LCUpdaterStorageProtectionNone];
                item.inode = (uint64_t)fileStat.st_ino;
                item.mtimeSec =
                    (int64_t)fileStat.st_mtimespec.tv_sec;
                item.mtimeNsec =
                    (int64_t)fileStat.st_mtimespec.tv_nsec;
                [items addObject:item];
                continue;
            }
            if (!S_ISDIR(fileStat.st_mode) || depth >= 16 ||
                (!recursive && depth > 0)) {
                continue;
            }
            NSArray<NSString *> *names = [[NSFileManager defaultManager]
                contentsOfDirectoryAtPath:path error:nil];
            for (NSString *name in names ?: @[]) {
                [stack addObject:@[
                    [path stringByAppendingPathComponent:name],
                    @(depth + 1)
                ]];
            }
        }
        if (visited >= 100000 && stack.count) {
            token.truncated = YES;
        }
    }
    return items;
}

/// Delete enumerated storage files, re-checking each path at
/// deletion time: it must still be a regular file (not a symlink
/// swapped in since the snapshot) inside one of `roots` (a root
/// may be a single file path, for the translation cache). Returns
/// the bytes actually freed; files created after the snapshot are
/// never touched. Background queue only.
static void LCUpdaterStorageDeleteItems(
    NSArray<LCUpdaterStorageItem *> *items, NSArray<NSString *> *roots,
    NSUInteger *outDeleted, int64_t *outFreed, NSUInteger *outFailed,
    NSUInteger *outKept) {
    NSUInteger deleted = 0;
    NSUInteger failed = 0;
    NSUInteger kept = 0;
    int64_t freed = 0;
    for (LCUpdaterStorageItem *item in items) {
        if (!item.path.length) {
            continue;
        }
        // Re-check in-use protection at deletion: a tweak update
        // or rollback that started after the snapshot keeps its
        // backups; atomic temp files are never deleted.
        if (item.isProtectedFromExplicitClean ||
            LCUpdaterTweakBackupPathIsInUse(item.path) ||
            LCUpdaterStorageIsAtomicTempFileName(
                item.path.lastPathComponent)) {
            kept++;
            continue;
        }
        BOOL removed = NO;
        BOOL gone = NO;
        for (NSString *root in roots) {
            if (!root.length) {
                continue;
            }
            NSError *error = nil;
            // fd-based contained unlink of exactly the snapshotted
            // file (inode+size+mtime): a swapped symlink, a
            // replaced file, or a file changed since the snapshot
            // is kept, never followed outside the root.
            if (LCUpdaterRemoveContainedRegularFileIfUnchanged(
                    item.path, root, item.inode, item.size,
                    item.mtimeSec, item.mtimeNsec, &error)) {
                removed = YES;
                break;
            }
            if (LCUpdaterClassifyArchiveDeleteError(error) ==
                LCUpdaterArchiveDeleteFailureNotFound) {
                gone = YES;
            }
        }
        if (removed) {
            deleted++;
            freed += item.size > 0 ? item.size : 0;
        } else if (!gone) {
            failed++;
        }
    }
    if (outDeleted) { *outDeleted = deleted; }
    if (outFreed) { *outFreed = freed; }
    if (outFailed) { *outFailed = failed; }
    if (outKept) { *outKept = kept; }
}

/// Storage cleanup page: sizes by category (downloaded IPAs,
/// duplicate IPAs, tweak backups, source/icon/translation/other
/// caches), one-tap clean per category behind a confirm card with
/// count + size, protected items always kept (see
/// LCUpdaterStoragePolicy). Sizes are computed off the main
/// thread; the page reloads after every clean and when downloads
/// change.

@implementation LCUpdaterStorageViewController {
    NSDictionary<NSNumber *, NSArray<LCUpdaterStorageItem *> *> *_items;
    NSDictionary<NSNumber *, LCUpdaterStorageSummary *> *_summaries;
    NSDictionary<NSNumber *, NSArray<NSString *> *> *_roots;
    BOOL _loaded;
    BOOL _loading;
    BOOL _cleaning;
    /// Confirm card presented (or retrying to present):
    /// the deletion set is frozen, so selection is locked
    /// until Cancel/Clean/drop resolves it.
    BOOL _confirmingClean;
    __weak UIViewController *_confirmAlert;
    BOOL _confirmAlertPresented;
    NSUInteger _generation;
    NSDate *_lastReload;
    /// Token of the in-flight scan; a newer reload cancels
    /// it so the old background stages stop early.
    LCStorageScanToken *_scanToken;
    /// Last structural-post view of "a download is
    /// running". Progress ticks and the trailing-reload
    /// poll read this instead of syncing allDownloads on
    /// the manager queue several times a second.
    BOOL _hasActiveDownload;
    /// Grand/group totals for the applied summaries,
    /// computed once per snapshot instead of per cell.
    int64_t _cachedGrandTotalBytes;
    int64_t _cachedGroupTotalBytes[3];
    BOOL _totalsValid;
    /// Structural change arrived while reload was blocked
    /// (clean/modal/throttle/active download): reload
    /// trailing once unblocked instead of dropping it.
    BOOL _storageDirty;
    BOOL _trailingReloadScheduled;
    BOOL _pendingScrollReload;
    /// Snapshot computed while scrolling: applied whole
    /// (items+summaries+roots+button) on scroll end so the
    /// button total and the rows never describe different
    /// snapshots (Hui 16:13 total/selection mismatch).
    NSDictionary<NSNumber *, NSArray<LCUpdaterStorageItem *> *>
        *_pendingItems;
    NSDictionary<NSNumber *, LCUpdaterStorageSummary *>
        *_pendingSummaries;
    NSDictionary<NSNumber *, NSArray<NSString *> *> *_pendingRoots;
    /// Reload generation the pending snapshot belongs to;
    /// a newer reload supersedes it, so its flush drops it
    /// instead of applying stale rows over the newer scan.
    NSUInteger _pendingGeneration;
    BOOL _scanTruncated;
    BOOL _pendingScanTruncated;
    BOOL _pendingFlushScheduled;
    /// Categories ticked for the bottom Clean Selected bar.
    /// Only categories with eligible items can enter the set;
    /// Downloaded/Duplicate IPAs are mutually exclusive (the
    /// duplicates are a subset of the downloads).
    NSMutableSet<NSNumber *> *_selected;
    /// Collapsed group indexes; groups start expanded.
    NSMutableSet<NSNumber *> *_collapsedGroups;
    UIButton *_cleanButton;
    UIBarButtonItem *_refreshItem;
    UITableView *_storageTableView;
}

/// UITableViewController's setTableView: also assigns the
/// table to `view` (and setView: removes it from its
/// superview). With the container loadView below that left
/// the zero-frame, constraint-pinned table as the root view
/// and orphaned the container: the page pushed in
/// transparent/blank with Settings showing through. Keep
/// our own storage so `view` stays the container.
- (UITableView *)tableView {
    return _storageTableView;
}

- (void)setTableView:(UITableView *)tableView {
    _storageTableView = tableView;
    tableView.dataSource = self;
    tableView.delegate = self;
}

/// Container view so the Clean Selected bar can stay pinned to
/// the bottom while the table scrolls under it (a subview of
/// the table itself would scroll with the content).
- (void)loadView {
    UIView *container = [[UIView alloc]
        initWithFrame:UIScreen.mainScreen.bounds];
    container.backgroundColor = [UIColor systemGroupedBackgroundColor];
    container.opaque = YES;
    UITableView *table = [[UITableView alloc]
        initWithFrame:CGRectZero
                style:UITableViewStyleInsetGrouped];
    table.backgroundColor = [UIColor systemGroupedBackgroundColor];
    table.opaque = YES;
    // Wired in setTableView: above (our own accessor, so the
    // container stays the root view).
    table.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:table];
    [NSLayoutConstraint activateConstraints:@[
        [table.topAnchor constraintEqualToAnchor:container.topAnchor],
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

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Storage");
    // Fixed heights: AutomaticDimension with a 52 estimate
    // against ~64-140 actual rows churned estimated heights
    // while scrolling and ghosted overlapping cards
    // (Hui video 2026-12-25).
    self.tableView.estimatedRowHeight = 62;
    LCApplyCardSectionInset(self.tableView);
    // Room for the pinned Clean Selected bar (44 button,
    // 8 top padding, button bottom 16 into the safe area —
    // see installCleanBar). The 56 inset is settled
    // geometry; the old comment's arithmetic did not match
    // these constants (route-D r2 m2), so no derived
    // formula is stated here — change the inset only with
    // a device check, not by recomputing from this note.
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 56, 0);
    self.tableView.verticalScrollIndicatorInsets =
        UIEdgeInsetsMake(0, 0, 56, 0);
    _selected = [NSMutableSet set];
    _collapsedGroups = [NSMutableSet set];
    _refreshItem = [[UIBarButtonItem alloc]
        initWithImage:[UIImage systemImageNamed:@"arrow.clockwise"]
                style:UIBarButtonItemStylePlain
               target:self
               action:@selector(refreshTapped)];
    _refreshItem.accessibilityLabel = LCLocalized(@"Refresh");
    self.navigationItem.rightBarButtonItem = _refreshItem;
    [self installCleanBar];
    // Show the header + groups immediately (sizes read "…"/0
    // until the scan lands) instead of a blank page while the
    // off-main scan runs. Force layout now so the placeholder
    // cells are on screen for the push transition's first
    // frame, not after it.
    [self.tableView reloadData];
    [self.view layoutIfNeeded];
    // Seed the active-download flag now: it defaulted NO
    // until the first structural post, so a download
    // already running at open did not block reloads.
    [self refreshActiveDownloadFlag];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(downloadsDidChange:)
               name:LCUpdaterAppDownloadsDidChangeNotification
             object:nil];
}

- (void)installCleanBar {
    UIVisualEffectView *bar = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect
                           effectWithStyle:UIBlurEffectStyleSystemMaterial]];
    bar.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:bar];
    _cleanButton = [UIButton buttonWithType:UIButtonTypeCustom];
    _cleanButton.translatesAutoresizingMaskIntoConstraints = NO;
    _cleanButton.layer.cornerRadius = 16;
    _cleanButton.layer.cornerCurve = kCACornerCurveContinuous;
    _cleanButton.titleLabel.font =
        LCScaledFont(16, UIFontWeightSemibold);
    _cleanButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [_cleanButton addTarget:self
                     action:@selector(confirmCleanSelected)
           forControlEvents:UIControlEventTouchUpInside];
    [bar.contentView addSubview:_cleanButton];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    // Cap the button at 340 wide, centered, instead of
    // stretching full-width on wide screens. The equal-width
    // constraint sits one priority below required so the
    // required >=16 margins win on narrow screens, giving
    // width = min(340, container - 32).
    NSLayoutConstraint *cleanWidth =
        [_cleanButton.widthAnchor constraintEqualToConstant:340];
    cleanWidth.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[
        [bar.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [bar.trailingAnchor
            constraintEqualToAnchor:self.view.trailingAnchor],
        [bar.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [_cleanButton.topAnchor
            constraintEqualToAnchor:bar.contentView.topAnchor
                           constant:8],
        [_cleanButton.centerXAnchor
            constraintEqualToAnchor:bar.contentView.centerXAnchor],
        [_cleanButton.leadingAnchor
            constraintGreaterThanOrEqualToAnchor:bar.contentView.leadingAnchor
                                        constant:16],
        [_cleanButton.trailingAnchor
            constraintLessThanOrEqualToAnchor:bar.contentView.trailingAnchor
                                     constant:-16],
        [_cleanButton.widthAnchor
            constraintLessThanOrEqualToConstant:340],
        cleanWidth,
        [_cleanButton.heightAnchor constraintEqualToConstant:44],
        // +16 into the safe area: the floating tab capsule
        // sits well below the safe-area bottom on iOS 26, so
        // safe-8 left a large blank gap above the capsule
        // (Hui screenshot 2026-12-28). 24 lower still clears
        // the capsule and the home indicator.
        [_cleanButton.bottomAnchor
            constraintEqualToAnchor:safe.bottomAnchor constant:16],
    ]];
    [self updateCleanButton];
}

- (void)refreshTapped {
    if (_loading || _cleaning) {
        return;
    }
    [self reloadSnapshot];
}

- (void)dealloc {
    _scanToken.cancelled = YES;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (_confirmingClean && _confirmAlertPresented &&
        !_confirmAlert.presentingViewController &&
        !_confirmAlert.isBeingPresented) {
        // The confirm card was dismissed with its host
        // (neither action ran): unlock selection instead
        // of leaving it frozen for the page's lifetime.
        _confirmingClean = NO;
        _confirmAlertPresented = NO;
        [self updateCleanButton];
    }
    [self refreshActiveDownloadFlag];
    // A snapshot deferred for scrolling must land on
    // re-entry even inside the 3s throttle below, or the
    // page (and cached total) stays on the old snapshot.
    if (_pendingScrollReload &&
        !self.tableView.isDragging &&
        !self.tableView.isDecelerating) {
        [self flushPendingScrollReload];
    }
    BOOL wasDirty = _storageDirty;
    _storageDirty = NO;
    // Throttle appearance rescans: push/pop and modal
    // returns used to restart the full category scan
    // every time, cancelling the previous one mid-flight.
    // A scan already running, or one started <3s ago with
    // nothing marked dirty since, covers this appearance;
    // structural posts still force a reload via
    // downloadsDidChange / the trailing path.
    if (!wasDirty && _loading) {
        return;
    }
    if (!wasDirty && _loaded && _lastReload &&
        [[NSDate date] timeIntervalSinceDate:_lastReload] < 3.0) {
        return;
    }
    [self reloadSnapshot];
}

- (BOOL)storageReloadBlocked {
    if (_cleaning || self.presentedViewController ||
        (_lastReload &&
         [[NSDate date] timeIntervalSinceDate:_lastReload] < 3.0)) {
        return YES;
    }
    return _hasActiveDownload;
}

/// Refresh the cached active-download flag. Structural
/// posts only (start/pause/finish); ticks never call this.
- (void)refreshActiveDownloadFlag {
    _hasActiveDownload = NO;
    for (LCUpdaterAppDownload *download in
         [[LCUpdaterAppDownloadManager sharedManager] allDownloadsCached]) {
        if (download.state == LCUpdaterAppDownloadStateDownloading) {
            _hasActiveDownload = YES;
            break;
        }
    }
}

- (void)scheduleTrailingStorageReload {
    if (_trailingReloadScheduled) return;
    _trailingReloadScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterStorageViewController *controller = weakSelf;
        if (!controller) return;
        controller->_trailingReloadScheduled = NO;
        if (!controller->_storageDirty) return;
        [controller refreshActiveDownloadFlag];
        if ([controller storageReloadBlocked]) {
            [controller scheduleTrailingStorageReload];
            return;
        }
        controller->_storageDirty = NO;
        [controller reloadSnapshot];
    });
}

- (void)downloadsDidChange:(NSNotification *)note {
    // Progress ticks post several times a second while a
    // download runs; archive sizes do not change until it
    // finishes, and that transition posts structurally.
    // Ignore progress outright; a structural post reloads
    // now or, while blocked (clean/modal/throttle/active
    // download), marks dirty and reloads trailing.
    BOOL progressOnly =
        [note.userInfo[LCUpdaterAppDownloadsProgressKey] boolValue];
    if (progressOnly) {
        // Early return before any blocked check: evaluating
        // it used to sync allDownloads on the manager queue
        // on every progress tick.
        return;
    }
    [self refreshActiveDownloadFlag];
    LCUpdaterDownloadsReloadDecision decision =
        LCUpdaterDownloadsReloadDecisionFor(
            NO, [self storageReloadBlocked]);
    if (decision == LCUpdaterDownloadsReloadMarkDirty) {
        _storageDirty = YES;
        [self scheduleTrailingStorageReload];
        return;
    }
    _storageDirty = NO;
    [self reloadSnapshot];
}

#pragma mark - Groups

/// Display groups over the existing categories. Group totals
/// sum to the grand total: Duplicate IPAs (a subset of
/// Downloaded IPAs) never add bytes of their own.
- (NSArray<NSArray<NSNumber *> *> *)groups {
    // Constant table; built once instead of allocating
    // nested arrays on every data-source/cell query.
    static NSArray<NSArray<NSNumber *> *> *groups;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        groups = @[
            @[@(LCUpdaterStorageCategoryDownloadedIPAs),
              @(LCUpdaterStorageCategoryDuplicateIPAs)],
            @[@(LCUpdaterStorageCategorySourceCache),
              @(LCUpdaterStorageCategoryIconCache),
              @(LCUpdaterStorageCategoryTranslationCache)],
            @[@(LCUpdaterStorageCategoryTweakBackups),
              @(LCUpdaterStorageCategoryOtherCaches)],
        ];
    });
    return groups;
}

- (NSString *)titleForGroup:(NSInteger)group {
    switch (group) {
        case 0: return LCLocalized(@"Downloads");
        case 1: return LCLocalized(@"Caches");
        default: return LCLocalized(@"Backups & Other");
    }
}

- (NSString *)symbolForGroup:(NSInteger)group {
    switch (group) {
        case 0: return @"arrow.down.circle";
        case 1: return @"archivebox";
        default: return @"clock.arrow.circlepath";
    }
}

- (UIColor *)colorForGroup:(NSInteger)group {
    switch (group) {
        case 0: return [UIColor systemBlueColor];
        case 1: return [UIColor systemOrangeColor];
        default: return [UIColor systemPurpleColor];
    }
}

- (int64_t)totalBytesForGroup:(NSInteger)group {
    if (_totalsValid && group >= 0 && group < 3) {
        return _cachedGroupTotalBytes[group];
    }
    int64_t total = 0;
    for (NSNumber *key in [self groups][(NSUInteger)group]) {
        if (key.integerValue == LCUpdaterStorageCategoryDuplicateIPAs) {
            continue;
        }
        total += _summaries[key].totalBytes;
    }
    return total;
}

- (NSArray<NSNumber *> *)categoryOrder {
    static NSArray<NSNumber *> *order;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSNumber *> *built =
            [NSMutableArray array];
        for (NSArray<NSNumber *> *group in [self groups]) {
            [built addObjectsFromArray:group];
        }
        order = [built copy];
    });
    return order;
}

/// Recompute cached grand/group totals from the applied
/// summaries. Call wherever _summaries is replaced.
- (void)recomputeCachedTotals {
    _cachedGrandTotalBytes = 0;
    for (NSInteger group = 0; group < 3; group++) {
        int64_t total = 0;
        for (NSNumber *key in [self groups][(NSUInteger)group]) {
            if (key.integerValue ==
                LCUpdaterStorageCategoryDuplicateIPAs) {
                continue;
            }
            total += _summaries[key].totalBytes;
        }
        _cachedGroupTotalBytes[group] = total;
    }
    // Grand total keeps the policy semantics (positive
    // only, saturating), duplicates excluded.
    NSMutableArray<LCUpdaterStorageSummary *> *summaries =
        [NSMutableArray array];
    for (NSNumber *key in [self categoryOrder]) {
        if (key.integerValue ==
            LCUpdaterStorageCategoryDuplicateIPAs) {
            continue;
        }
        LCUpdaterStorageSummary *summary = _summaries[key];
        if (summary) {
            [summaries addObject:summary];
        }
    }
    _cachedGrandTotalBytes =
        LCUpdaterStorageGrandTotalBytes(summaries);
    _totalsValid = YES;
}

- (NSString *)titleForCategory:(LCUpdaterStorageCategory)category {
    switch (category) {
        case LCUpdaterStorageCategoryDownloadedIPAs:
            return LCLocalized(@"Downloaded IPAs");
        case LCUpdaterStorageCategoryDuplicateIPAs:
            return LCLocalized(@"Duplicate IPAs");
        case LCUpdaterStorageCategoryTweakBackups:
            return LCLocalized(@"Tweak Backups");
        case LCUpdaterStorageCategorySourceCache:
            return LCLocalized(@"Source Cache");
        case LCUpdaterStorageCategoryIconCache:
            return LCLocalized(@"Icon Cache");
        case LCUpdaterStorageCategoryTranslationCache:
            return LCLocalized(@"Translation Cache");
        case LCUpdaterStorageCategoryOtherCaches:
            return LCLocalized(@"Other Caches");
    }
    return LCLocalized(@"Storage");
}

- (BOOL)categoryCleanable:(LCUpdaterStorageCategory)category {
    return _loaded && !_cleaning &&
           _summaries[@(category)].eligibleCount > 0;
}

/// Snapshot every category off the main thread: archives and
/// resume-data protection from the download manager's queue, the
/// file categories by scanning their known roots. Cache roots are
/// exactly the directories the plugin itself writes (source JSON +
/// GitHub releases, icons, translation files, resume data and
/// stray files under Caches/LCAppUpdater); the diagnostics log is
/// not a cache and keeps its own clear action.
- (void)reloadSnapshot {
    NSUInteger generation = ++_generation;
    // Cancel the previous scan's background stages; its
    // manager-queue stage may still finish, but its
    // completion then aborts before scanning further.
    _scanToken.cancelled = YES;
    LCStorageScanToken *token = [[LCStorageScanToken alloc] init];
    _scanToken = token;
    _lastReload = [NSDate date];
    _loading = YES;
    _refreshItem.enabled = NO;
    __weak typeof(self) weakSelf = self;
    LCUpdaterAppDownloadManager *manager =
        [LCUpdaterAppDownloadManager sharedManager];
    [manager storageArchiveItemsWithCompletion:
        ^(NSArray<LCUpdaterStorageItem *> *archiveItems) {
        if (token.cancelled) {
            return;
        }
        [manager storageResumeDataWithCompletion:
            ^(NSString *resumeDirectory,
              NSSet<NSString *> *protectedResumeNames) {
            if (token.cancelled) {
                return;
            }
            dispatch_async(
                dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                if (token.cancelled) {
                    return;
                }
                NSArray<NSString *> *caches =
                    NSSearchPathForDirectoriesInDomains(
                        NSCachesDirectory, NSUserDomainMask, YES);
                NSString *cacheRoot = caches.firstObject ?: @"";
                NSString *pluginCache =
                    [cacheRoot stringByAppendingPathComponent:
                        @"LCAppUpdater"];
                NSArray<NSString *> *sourceRoots = @[
                    [cacheRoot stringByAppendingPathComponent:
                        LCUpdaterJSONCacheDirectoryName],
                    [pluginCache stringByAppendingPathComponent:@"github"],
                ];
                NSArray<NSString *> *iconRoots = @[
                    [pluginCache stringByAppendingPathComponent:@"icons"],
                ];
                NSArray<NSString *> *translationRoots = @[
                    [cacheRoot stringByAppendingPathComponent:
                        @"LCAppUpdaterTranslationCache.v2.json"],
                    [cacheRoot stringByAppendingPathComponent:
                        @"LCAppUpdaterTranslationCache.json"],
                ];
                NSString *tweakBackupsRoot =
                    [[LCUpdaterTweakManager sharedManager]
                        tweakBackupsRootPath];
                NSArray<NSString *> *tweakRoots =
                    tweakBackupsRoot.length ? @[tweakBackupsRoot] : @[];
                // Other caches: resume data (protected while a
                // download still needs it) plus stray regular
                // files directly under Caches/LCAppUpdater.
                // Sequential category scans with a cancel
                // check between each: a superseded scan
                // stops here instead of walking every root.
                NSMutableArray<LCUpdaterStorageItem *> *otherItems =
                    [LCUpdaterStorageScanRoots(
                        resumeDirectory.length ? @[resumeDirectory] : @[],
                        NO, protectedResumeNames, token) mutableCopy];
                if (token.cancelled) { return; }
                [otherItems addObjectsFromArray:
                     LCUpdaterStorageScanRoots(@[pluginCache], NO, nil,
                                               token)];
                if (token.cancelled) { return; }
                NSArray<LCUpdaterStorageItem *> *tweakItems =
                    LCUpdaterStorageScanRootsProtected(
                        tweakRoots, YES, nil,
                        LCUpdaterTweakBackupInUseDirectories(), token);
                if (token.cancelled) { return; }
                NSArray<LCUpdaterStorageItem *> *sourceItems =
                    LCUpdaterStorageScanRoots(sourceRoots, NO, nil,
                                              token);
                if (token.cancelled) { return; }
                NSArray<LCUpdaterStorageItem *> *iconItems =
                    LCUpdaterStorageScanRoots(iconRoots, NO, nil,
                                              token);
                if (token.cancelled) { return; }
                NSArray<LCUpdaterStorageItem *> *translationItems =
                    LCUpdaterStorageScanRoots(translationRoots, NO,
                                              nil, token);
                if (token.cancelled) { return; }
                NSDictionary<NSNumber *, NSArray<LCUpdaterStorageItem *> *>
                    *items = @{
                    @(LCUpdaterStorageCategoryDownloadedIPAs): archiveItems,
                    @(LCUpdaterStorageCategoryDuplicateIPAs):
                        LCUpdaterStorageDuplicateItems(archiveItems),
                    @(LCUpdaterStorageCategoryTweakBackups): tweakItems,
                    @(LCUpdaterStorageCategorySourceCache): sourceItems,
                    @(LCUpdaterStorageCategoryIconCache): iconItems,
                    @(LCUpdaterStorageCategoryTranslationCache):
                        translationItems,
                    @(LCUpdaterStorageCategoryOtherCaches): otherItems,
                };
                NSMutableDictionary<NSNumber *, LCUpdaterStorageSummary *>
                    *summaries = [NSMutableDictionary dictionary];
                for (NSNumber *key in items) {
                    summaries[key] =
                        LCUpdaterStorageCategorySummary(items[key]);
                }
                NSDictionary<NSNumber *, NSArray<NSString *> *> *roots = @{
                    @(LCUpdaterStorageCategoryTweakBackups): tweakRoots,
                    @(LCUpdaterStorageCategorySourceCache): sourceRoots,
                    @(LCUpdaterStorageCategoryIconCache): iconRoots,
                    @(LCUpdaterStorageCategoryTranslationCache):
                        translationRoots,
                    @(LCUpdaterStorageCategoryOtherCaches):
                        resumeDirectory.length
                            ? @[resumeDirectory, pluginCache]
                            : @[pluginCache],
                };
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterStorageViewController *controller = weakSelf;
                    if (!controller ||
                        generation != controller->_generation) {
                        return;
                    }
                    controller->_loading = NO;
                    controller->_refreshItem.enabled =
                        !controller->_cleaning;
                    // The selection set is only ever changed
                    // by user taps (LCUpdaterStorageToggle-
                    // Selection). A refresh must not silently
                    // prune it: transient protection can zero
                    // a category's eligible count for one
                    // snapshot, and pruning then made the
                    // Clean Selected total drift away from
                    // the visible checkmarks (Hui 16:13).
                    // Reloading mid-scroll repositions every
                    // cell under the finger and ghosts the
                    // section cards (Hui video); publish on
                    // scroll end instead — the whole snapshot,
                    // so rows and button total stay on the
                    // same snapshot. Tracking alone (finger
                    // down, no drag) must not defer: lifting
                    // without dragging fires no scroll-end
                    // callback and the pending reload would hang.
                    if (controller.tableView.isDragging ||
                        controller.tableView.isDecelerating) {
                        controller->_pendingItems = items;
                        controller->_pendingSummaries = summaries;
                        controller->_pendingRoots = roots;
                        controller->_pendingGeneration = generation;
                        controller->_pendingScanTruncated =
                            token.truncated;
                        controller->_pendingScrollReload = YES;
                        // Scroll-end callbacks can be missed
                        // (leave mid-deceleration, interrupted
                        // drag): poll until settled so the
                        // pending snapshot cannot hang forever.
                        [controller schedulePendingScrollFlush];
                    } else {
                        controller->_pendingScrollReload = NO;
                        controller->_pendingItems = nil;
                        controller->_pendingSummaries = nil;
                        controller->_pendingRoots = nil;
                        controller->_items = items;
                        controller->_summaries = summaries;
                        controller->_roots = roots;
                        controller->_scanTruncated = token.truncated;
                        controller->_loaded = YES;
                        [controller recomputeCachedTotals];
                        [controller cacheStorageTotal];
                        [controller.tableView reloadData];
                        [controller updateCleanButton];
                    }
                });
            });
        }];
    }];
}

- (void)cacheStorageTotal {
    [[NSUserDefaults standardUserDefaults]
        setObject:@([self grandTotalBytes])
           forKey:LCUpdaterStorageTotalBytesDefaultsKey];
}

- (int64_t)grandTotalBytes {
    // Duplicates are a subset of downloaded IPAs: excluded so the
    // total never counts the same bytes twice. Cached per
    // applied snapshot (recomputeCachedTotals); the header
    // cell asked for this twice per configure.
    if (_totalsValid) {
        return _cachedGrandTotalBytes;
    }
    NSMutableArray<LCUpdaterStorageSummary *> *summaries =
        [NSMutableArray array];
    for (NSNumber *key in [self categoryOrder]) {
        if (key.integerValue == LCUpdaterStorageCategoryDuplicateIPAs) {
            continue;
        }
        LCUpdaterStorageSummary *summary = _summaries[key];
        if (summary) {
            [summaries addObject:summary];
        }
    }
    return LCUpdaterStorageGrandTotalBytes(summaries);
}

#pragma mark - Selection / clean bar

- (int64_t)selectedEligibleBytes {
    // Single source of truth: full recompute from the
    // current selection set against the current summaries.
    return LCUpdaterStorageSelectedEligibleBytes(_selected,
                                                 _summaries);
}

- (NSUInteger)selectedEligibleCount {
    NSUInteger count = 0;
    for (NSNumber *key in _selected) {
        count += _summaries[key].eligibleCount;
    }
    return count;
}

- (void)updateCleanButton {
    // Same condition categoryCleanable uses (eligible
    // count), not bytes: a selection of only 0-byte files
    // is tickable, so the button must be tappable too.
    BOOL enabled = _selected.count > 0 && !_cleaning &&
        !_confirmingClean && _loaded &&
        [self selectedEligibleCount] > 0;
    NSString *title;
    if (_cleaning) {
        title = LCLocalized(@"Working…");
    } else if (_selected.count > 0) {
        title = LCLocalizedFormat(
            @"Clean Selected (%@)",
            LCFormatSize(@([self selectedEligibleBytes])) ?: @"0");
    } else {
        title = LCLocalized(@"Clean Selected");
    }
    // Whole update without animation + forced layout: the
    // tap's own highlight animation otherwise crossfaded
    // the old/new titles into overlapping ghost text, and
    // enabled/background/titleColor changing outside the
    // no-animation block animated on their own.
    [UIView performWithoutAnimation:^{
        self->_cleanButton.enabled = enabled;
        // Opaque in both states: tertiarySystemFill is
        // translucent, so table text scrolling under the blur
        // bar showed through the button as ghost digits.
        self->_cleanButton.backgroundColor = enabled
            ? [UIColor systemRedColor]
            : [UIColor secondarySystemGroupedBackgroundColor];
        [self->_cleanButton setTitleColor:enabled ? [UIColor whiteColor]
                                             : [UIColor secondaryLabelColor]
                           forState:UIControlStateNormal];
        if (![title isEqualToString:
                [self->_cleanButton titleForState:UIControlStateNormal]]) {
            [self->_cleanButton setTitle:title
                                forState:UIControlStateNormal];
        }
        [self->_cleanButton layoutIfNeeded];
    }];
}

- (void)clearPendingScrollReload {
    _pendingScrollReload = NO;
    _pendingItems = nil;
    _pendingSummaries = nil;
    _pendingRoots = nil;
    _pendingScanTruncated = NO;
}

- (void)schedulePendingScrollFlush {
    if (_pendingFlushScheduled) {
        return;
    }
    _pendingFlushScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        LCUpdaterStorageViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        controller->_pendingFlushScheduled = NO;
        if (!controller->_pendingScrollReload) {
            return;
        }
        if (controller.tableView.isDragging ||
            controller.tableView.isDecelerating) {
            [controller schedulePendingScrollFlush];
            return;
        }
        [controller flushPendingScrollReload];
    });
}

- (void)flushPendingScrollReload {
    if (!_pendingScrollReload) {
        return;
    }
    if (_pendingGeneration != _generation) {
        // Superseded by a newer reload still in flight; its
        // completion publishes the fresh snapshot.
        [self clearPendingScrollReload];
        return;
    }
    NSDictionary<NSNumber *, NSArray<LCUpdaterStorageItem *> *>
        *items = _pendingItems;
    NSDictionary<NSNumber *, LCUpdaterStorageSummary *>
        *summaries = _pendingSummaries;
    NSDictionary<NSNumber *, NSArray<NSString *> *> *roots =
        _pendingRoots;
    BOOL truncated = _pendingScanTruncated;
    [self clearPendingScrollReload];
    if (summaries) {
        _items = items;
        _summaries = summaries;
        _roots = roots;
        _scanTruncated = truncated;
        _loaded = YES;
        [self recomputeCachedTotals];
        [self cacheStorageTotal];
    }
    [self.tableView reloadData];
    [self updateCleanButton];
}
- (void)scrollViewDidEndDragging:(UIScrollView *)scrollView
                  willDecelerate:(BOOL)decelerate {
    if (!decelerate) {
        [self flushPendingScrollReload];
    }
}
- (void)scrollViewDidEndDecelerating:(UIScrollView *)scrollView {
    [self flushPendingScrollReload];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1 + (NSInteger)[self groups].count;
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
    if (section == 0) {
        return 1;
    }
    NSInteger group = section - 1;
    if ([_collapsedGroups containsObject:@(group)]) {
        return 1;
    }
    return 1 + (NSInteger)[self groups][(NSUInteger)group].count;
}

/// Per-cell subview cache: viewWithTag walks the whole
/// subtree on every configure (header/group/category,
/// several tags each, on the scroll path). First lookup
/// walks and caches; reuse hits are dictionary reads.
/// Associated dictionary lives and dies with the cell.
static char kLCStorageCellViewsKey;
static char kLCStorageHeaderSignatureKey;

static UIView *LCStorageCachedView(UITableViewCell *cell,
                                   NSInteger tag) {
    NSMutableDictionary<NSNumber *, UIView *> *views =
        objc_getAssociatedObject(cell, &kLCStorageCellViewsKey);
    UIView *view = views[@(tag)];
    if (view) {
        return view;
    }
    view = [cell.contentView viewWithTag:tag];
    if (view) {
        if (!views) {
            views = [NSMutableDictionary dictionary];
            objc_setAssociatedObject(
                cell, &kLCStorageCellViewsKey, views,
                OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        views[@(tag)] = view;
    }
    return view;
}

static void LCStorageCacheView(UITableViewCell *cell, UIView *view) {
    NSMutableDictionary<NSNumber *, UIView *> *views =
        objc_getAssociatedObject(cell, &kLCStorageCellViewsKey);
    if (!views) {
        views = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(
            cell, &kLCStorageCellViewsKey, views,
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    views[@(view.tag)] = view;
}

static void LCStorageSetText(UILabel *label, NSString *text) {
    if (![(label.text ?: @"") isEqualToString:text ?: @""]) {
        label.text = text;
    }
}

static void LCStorageSetImage(UIImageView *icon, UIImage *image,
                              UIColor *tint) {
    if (icon.image != image) {
        icon.image = image;
    }
    if (icon.tintColor != tint &&
        ![icon.tintColor isEqual:tint]) {
        icon.tintColor = tint;
    }
}

static UILabel *LCStorageLabel(UITableViewCell *cell, NSInteger tag,
                               CGFloat size, UIFontWeight weight,
                               UIColor *color) {
    UILabel *label = (UILabel *)LCStorageCachedView(cell, tag);
    if (!label) {
        label = [[UILabel alloc] init];
        label.tag = tag;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.adjustsFontForContentSizeCategory = YES;
        [cell.contentView addSubview:label];
        LCStorageCacheView(cell, label);
    }
    label.font = LCScaledFont(size, weight);
    label.textColor = color;
    if (tag == 103) {
        [label setContentCompressionResistancePriority:
                   UILayoutPriorityRequired
                                              forAxis:
                   UILayoutConstraintAxisHorizontal];
    }
    return label;
}

static UIImageView *LCStorageIcon(UITableViewCell *cell, NSInteger tag) {
    UIImageView *icon = (UIImageView *)LCStorageCachedView(cell, tag);
    if (!icon) {
        icon = [[UIImageView alloc] init];
        icon.tag = tag;
        icon.translatesAutoresizingMaskIntoConstraints = NO;
        icon.contentMode = UIViewContentModeScaleAspectFit;
        [cell.contentView addSubview:icon];
        LCStorageCacheView(cell, icon);
    }
    return icon;
}

- (UITableViewCell *)headerCellForTableView:(UITableView *)tableView {
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:@"storageheader"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleDefault
          reuseIdentifier:@"storageheader"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor =
            [UIColor secondarySystemGroupedBackgroundColor];
        cell.opaque = YES;
        UILabel *title = LCStorageLabel(cell, 101, 13,
                                        UIFontWeightSemibold,
                                        [UIColor secondaryLabelColor]);
        UILabel *size = LCStorageLabel(cell, 102, 30, UIFontWeightBold,
                                       [UIColor labelColor]);
        UILabel *subtitle = LCStorageLabel(cell, 103, 13,
                                           UIFontWeightRegular,
                                           [UIColor secondaryLabelColor]);
        UIView *bar = [[UIView alloc] init];
        bar.tag = 104;
        bar.translatesAutoresizingMaskIntoConstraints = NO;
        bar.backgroundColor = [UIColor tertiarySystemFillColor];
        bar.layer.cornerRadius = 4;
        bar.clipsToBounds = YES;
        [cell.contentView addSubview:bar];
        UIStackView *legend = [[UIStackView alloc] init];
        legend.tag = 105;
        legend.translatesAutoresizingMaskIntoConstraints = NO;
        legend.axis = UILayoutConstraintAxisHorizontal;
        legend.distribution = UIStackViewDistributionFillEqually;
        for (NSInteger i = 0; i < 3; i++) {
            UILabel *label = [[UILabel alloc] init];
            label.tag = 110 + i;
            label.font = LCScaledFont(11, UIFontWeightMedium);
            label.adjustsFontForContentSizeCategory = YES;
            label.textAlignment = i == 0 ? NSTextAlignmentLeft
                : (i == 1 ? NSTextAlignmentCenter
                          : NSTextAlignmentRight);
            [legend addArrangedSubview:label];
        }
        [cell.contentView addSubview:legend];
        UIView *content = cell.contentView;
        [NSLayoutConstraint activateConstraints:@[
            [title.topAnchor constraintEqualToAnchor:content.topAnchor
                                            constant:16],
            [title.leadingAnchor
                constraintEqualToAnchor:content.leadingAnchor
                               constant:16],
            [size.topAnchor constraintEqualToAnchor:title.bottomAnchor
                                           constant:4],
            [size.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
            [subtitle.topAnchor constraintEqualToAnchor:size.bottomAnchor
                                               constant:4],
            [subtitle.leadingAnchor
                constraintEqualToAnchor:title.leadingAnchor],
            [subtitle.trailingAnchor
                constraintLessThanOrEqualToAnchor:content.trailingAnchor
                                         constant:-16],
            [bar.topAnchor constraintEqualToAnchor:subtitle.bottomAnchor
                                          constant:8],
            [bar.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
            [bar.trailingAnchor
                constraintEqualToAnchor:content.trailingAnchor
                               constant:-16],
            [bar.heightAnchor constraintEqualToConstant:8],
            [legend.topAnchor constraintEqualToAnchor:bar.bottomAnchor
                                             constant:4],
            [legend.leadingAnchor constraintEqualToAnchor:bar.leadingAnchor],
            [legend.trailingAnchor
                constraintEqualToAnchor:bar.trailingAnchor],
            [legend.bottomAnchor
                constraintEqualToAnchor:content.bottomAnchor
                               constant:-16],
        ]];
    }
    UILabel *title = (UILabel *)LCStorageCachedView(cell, 101);
    UILabel *size = (UILabel *)LCStorageCachedView(cell, 102);
    UILabel *subtitle = (UILabel *)LCStorageCachedView(cell, 103);
    UIView *bar = LCStorageCachedView(cell, 104);
    LCStorageSetText(title, LCLocalized(@"Total"));
    int64_t total = [self grandTotalBytes];
    LCStorageSetText(size, _loaded
        ? (_scanTruncated
               ? [NSString stringWithFormat:@"≥ %@",
                     LCFormatSize(@(total)) ?: @"0"]
               : LCFormatSize(@(total)))
        : @"…");
    LCStorageSetText(subtitle, _scanTruncated
        ? LCLocalized(@"Minimum total · scan limit reached")
        : LCLocalized(@"By group · select categories to clean"));
    // Aggregate VoiceOver label: the custom labels are
    // not read as one cell otherwise (route-D m13).
    cell.accessibilityLabel = title.text;
    cell.accessibilityValue = [NSString stringWithFormat:
        @"%@, %@", size.text ?: @"", subtitle.text ?: @""];
    // Segment bar + legend rebuild only when their inputs
    // move; tearing down/re-adding segment views and
    // constraints on every header configure churned layout
    // while scrolling back to the top.
    NSString *signature = [NSString stringWithFormat:
        @"%d|%lld|%lld|%lld|%lld|%d|%d|%@",
        _loaded, (long long)total,
        (long long)[self totalBytesForGroup:0],
        (long long)[self totalBytesForGroup:1],
        (long long)[self totalBytesForGroup:2],
        _scanTruncated, LCUpdaterUsesEnglish(),
        self.traitCollection.preferredContentSizeCategory];
    if ([objc_getAssociatedObject(
             cell, &kLCStorageHeaderSignatureKey)
            isEqualToString:signature]) {
        cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
        return cell;
    }
    objc_setAssociatedObject(
        cell, &kLCStorageHeaderSignatureKey, signature,
        OBJC_ASSOCIATION_COPY_NONATOMIC);
    for (UIView *segment in [bar.subviews copy]) {
        [segment removeFromSuperview];
    }
    UIView *previous = nil;
    for (NSInteger group = 0; group < 3; group++) {
        UILabel *legend =
            (UILabel *)LCStorageCachedView(cell, 110 + group);
        LCStorageSetText(legend,
            [NSString stringWithFormat:@"● %@",
                [self titleForGroup:group]]);
        legend.textColor = [self colorForGroup:group];
        int64_t bytes = [self totalBytesForGroup:group];
        if (!_loaded || total <= 0 || bytes <= 0) {
            continue;
        }
        UIView *segment = [[UIView alloc] init];
        segment.translatesAutoresizingMaskIntoConstraints = NO;
        segment.backgroundColor = [self colorForGroup:group];
        [bar addSubview:segment];
        [NSLayoutConstraint activateConstraints:@[
            [segment.topAnchor constraintEqualToAnchor:bar.topAnchor],
            [segment.bottomAnchor
                constraintEqualToAnchor:bar.bottomAnchor],
            [segment.leadingAnchor
                constraintEqualToAnchor:previous
                    ? previous.trailingAnchor : bar.leadingAnchor],
            [segment.widthAnchor
                constraintEqualToAnchor:bar.widthAnchor
                             multiplier:(CGFloat)bytes / (CGFloat)total],
        ]];
        previous = segment;
    }
    cell.separatorInset = UIEdgeInsetsMake(0, 16, 0, 0);
    return cell;
}

- (UITableViewCell *)groupCellForTableView:(UITableView *)tableView
                                     group:(NSInteger)group {
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:@"storagegroup"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleDefault
          reuseIdentifier:@"storagegroup"];
        cell.backgroundColor =
            [UIColor secondarySystemGroupedBackgroundColor];
        cell.opaque = YES;
        cell.contentView.opaque = YES;
        UIImageView *icon = LCStorageIcon(cell, 104);
        UILabel *title = LCStorageLabel(cell, 101, 16,
                                        UIFontWeightSemibold,
                                        [UIColor labelColor]);
        UILabel *size = LCStorageLabel(cell, 103, 15,
                                       UIFontWeightRegular,
                                       [UIColor secondaryLabelColor]);
        UIImageView *chevron = LCStorageIcon(cell, 105);
        UIView *content = cell.contentView;
        [NSLayoutConstraint activateConstraints:@[
            [icon.leadingAnchor constraintEqualToAnchor:content.leadingAnchor
                                               constant:16],
            [icon.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:29],
            [icon.heightAnchor constraintEqualToConstant:29],
            [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor
                                                constant:12],
            [title.centerYAnchor
                constraintEqualToAnchor:content.centerYAnchor],
            [title.topAnchor
                constraintGreaterThanOrEqualToAnchor:content.topAnchor
                                            constant:8],
            [title.bottomAnchor
                constraintLessThanOrEqualToAnchor:content.bottomAnchor
                                         constant:-8],
            [chevron.trailingAnchor
                constraintEqualToAnchor:content.trailingAnchor
                               constant:-16],
            [chevron.centerYAnchor
                constraintEqualToAnchor:content.centerYAnchor],
            [chevron.widthAnchor constraintEqualToConstant:14],
            [chevron.heightAnchor constraintEqualToConstant:14],
            [size.trailingAnchor
                constraintEqualToAnchor:chevron.leadingAnchor
                               constant:-8],
            [size.centerYAnchor
                constraintEqualToAnchor:content.centerYAnchor],
            [size.leadingAnchor
                constraintGreaterThanOrEqualToAnchor:title.trailingAnchor
                                            constant:8],
        ]];
    }
    UIImageView *icon =
        (UIImageView *)LCStorageCachedView(cell, 104);
    UILabel *title = (UILabel *)LCStorageCachedView(cell, 101);
    UILabel *size = (UILabel *)LCStorageCachedView(cell, 103);
    UIImageView *chevron =
        (UIImageView *)LCStorageCachedView(cell, 105);
    // Settings-style tile, same as Manage/Settings rows
    // (global audit 2026-12-26).
    LCStorageSetImage(icon, LCUpdaterIconTileImage(
        [self symbolForGroup:group], [self colorForGroup:group]),
        nil);
    LCStorageSetText(title, [self titleForGroup:group]);
    LCStorageSetText(size, _loaded
        ? LCFormatSize(@([self totalBytesForGroup:group]))
        : @"…");
    LCStorageSetImage(chevron,
        [UIImage systemImageNamed:@"chevron.down"],
        [UIColor tertiaryLabelColor]);
    BOOL collapsed = [_collapsedGroups containsObject:@(group)];
    CGAffineTransform transform = collapsed
        ? CGAffineTransformMakeRotation(-M_PI_2)
        : CGAffineTransformIdentity;
    if (!CGAffineTransformEqualToTransform(chevron.transform,
                                           transform)) {
        chevron.transform = transform;
    }
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.separatorInset = UIEdgeInsetsMake(0, 57, 0, 0);
    cell.accessibilityTraits = UIAccessibilityTraitButton;
    cell.accessibilityLabel = title.text;
    cell.accessibilityValue = [NSString stringWithFormat:
        @"%@, %@", size.text ?: @"",
        collapsed ? LCLocalized(@"Collapsed")
                  : LCLocalized(@"Expanded")];
    return cell;
}

- (UITableViewCell *)categoryCellForTableView:(UITableView *)tableView
                                     category:
    (LCUpdaterStorageCategory)category {
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:@"storagecategory"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleDefault
          reuseIdentifier:@"storagecategory"];
        cell.backgroundColor =
            [UIColor secondarySystemGroupedBackgroundColor];
        cell.opaque = YES;
        cell.contentView.opaque = YES;
        UIImageView *icon = LCStorageIcon(cell, 104);
        UILabel *title = LCStorageLabel(cell, 101, 16,
                                        UIFontWeightRegular,
                                        [UIColor labelColor]);
        UILabel *subtitle = LCStorageLabel(cell, 102, 13,
                                           UIFontWeightRegular,
                                           [UIColor secondaryLabelColor]);
        UILabel *size = LCStorageLabel(cell, 103, 15,
                                       UIFontWeightRegular,
                                       [UIColor secondaryLabelColor]);
        UIView *content = cell.contentView;
        [NSLayoutConstraint activateConstraints:@[
            [icon.leadingAnchor constraintEqualToAnchor:content.leadingAnchor
                                               constant:32],
            [icon.centerYAnchor constraintEqualToAnchor:content.centerYAnchor],
            [icon.widthAnchor constraintEqualToConstant:22],
            [icon.heightAnchor constraintEqualToConstant:22],
            [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor
                                                constant:8],
            [title.topAnchor constraintEqualToAnchor:content.topAnchor
                                            constant:8],
            [subtitle.leadingAnchor
                constraintEqualToAnchor:title.leadingAnchor],
            [subtitle.topAnchor constraintEqualToAnchor:title.bottomAnchor
                                               constant:2],
            [subtitle.bottomAnchor
                constraintEqualToAnchor:content.bottomAnchor
                               constant:-8],
            [size.trailingAnchor
                constraintEqualToAnchor:content.trailingAnchor
                               constant:-16],
            [size.centerYAnchor
                constraintEqualToAnchor:content.centerYAnchor],
            [size.leadingAnchor
                constraintGreaterThanOrEqualToAnchor:title.trailingAnchor
                                            constant:8],
            [subtitle.trailingAnchor
                constraintLessThanOrEqualToAnchor:size.leadingAnchor
                                         constant:-8],
        ]];
    }
    UIImageView *icon =
        (UIImageView *)LCStorageCachedView(cell, 104);
    UILabel *title = (UILabel *)LCStorageCachedView(cell, 101);
    UILabel *subtitle =
        (UILabel *)LCStorageCachedView(cell, 102);
    UILabel *size = (UILabel *)LCStorageCachedView(cell, 103);
    LCUpdaterStorageSummary *summary = _summaries[@(category)];
    BOOL cleanable = [self categoryCleanable:category];
    BOOL selected = [_selected containsObject:@(category)];
    LCStorageSetText(title, [self titleForCategory:category]);
    UIColor *titleColor = cleanable ? [UIColor labelColor]
                                    : [UIColor secondaryLabelColor];
    if (![title.textColor isEqual:titleColor]) {
        title.textColor = titleColor;
    }
    if (cleanable || selected) {
        // Selected-but-uncleanable (became fully protected
        // after ticking) must still show the checkmark so it
        // can be unticked; lock only for never-selected rows.
        LCStorageSetImage(icon,
            [UIImage systemImageNamed:selected
                ? @"checkmark.circle.fill" : @"circle"],
            selected ? [UIColor systemBlueColor]
                     : [UIColor tertiaryLabelColor]);
    } else {
        LCStorageSetImage(icon,
            [UIImage systemImageNamed:@"lock.fill"],
            [UIColor tertiaryLabelColor]);
    }
    if (!_loaded || !summary) {
        LCStorageSetText(subtitle, @"…");
        LCStorageSetText(size, @"…");
    } else {
        LCStorageSetText(size,
            LCFormatSize(@(summary.totalBytes)) ?: @"0");
        NSMutableString *detail = [NSMutableString stringWithFormat:@"%@",
            LCLocalizedFormat(@"%lu items",
                              (unsigned long)summary.totalCount)];
        if (!cleanable && summary.totalCount > 0) {
            [detail appendFormat:@" · %@", LCLocalized(@"Protected")];
        } else if (summary.totalCount == 0) {
            [detail appendFormat:@" · %@", LCLocalized(@"Empty")];
        }
        if (summary.protectedCount > 0 && cleanable) {
            [detail appendFormat:@" · %@",
                LCLocalizedFormat(
                    @"Protected: %lu · %@",
                    (unsigned long)summary.protectedCount,
                    LCFormatSize(@(summary.protectedBytes)) ?: @"0")];
        }
        LCStorageSetText(subtitle, detail);
    }
    cell.selectionStyle = cleanable
        ? UITableViewCellSelectionStyleDefault
        : UITableViewCellSelectionStyleNone;
    cell.separatorInset = UIEdgeInsetsMake(0, 62, 0, 0);
    cell.accessibilityTraits = (cleanable || selected)
        ? (UIAccessibilityTraitButton |
           (selected ? UIAccessibilityTraitSelected : 0))
        : UIAccessibilityTraitStaticText;
    cell.accessibilityLabel = title.text;
    cell.accessibilityValue = [NSString stringWithFormat:
        @"%@, %@", subtitle.text ?: @"", size.text ?: @""];
    return cell;
}

- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        return LCScaledValue(150);
    }
    return indexPath.row == 0 ? LCScaledValue(50)
                              : LCScaledValue(62);
}

- (CGFloat)tableView:(UITableView *)tableView
    estimatedHeightForRowAtIndexPath:(NSIndexPath *)indexPath {
    // Estimates must match the fixed heights: a flat 62
    // estimate against the 150 header shifted contentSize
    // when the header re-entered, overlapping cards while
    // scrolling back up.
    return [self tableView:tableView
        heightForRowAtIndexPath:indexPath];
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        return [self headerCellForTableView:tableView];
    }

    NSInteger group = indexPath.section - 1;
    if (indexPath.row == 0) {
        return [self groupCellForTableView:tableView group:group];
    }
    NSNumber *key = [self groups][(NSUInteger)group]
        [(NSUInteger)indexPath.row - 1];
    return [self categoryCellForTableView:tableView
                                 category:(LCUpdaterStorageCategory)
                                              key.integerValue];
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    // No animated deselect: its fade crossfaded with the
    // checkmark reload into overlapping ghost rows.
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    if (indexPath.section == 0) {
        return;
    }
    NSInteger group = indexPath.section - 1;
    if (indexPath.row == 0) {
        NSNumber *key = @(group);
        if ([_collapsedGroups containsObject:key]) {
            [_collapsedGroups removeObject:key];
        } else {
            [_collapsedGroups addObject:key];
        }
        [tableView reloadSections:
            [NSIndexSet indexSetWithIndex:(NSUInteger)indexPath.section]
                 withRowAnimation:UITableViewRowAnimationAutomatic];
        return;
    }
    NSNumber *key = [self groups][(NSUInteger)group]
        [(NSUInteger)indexPath.row - 1];
    LCUpdaterStorageCategory category =
        (LCUpdaterStorageCategory)key.integerValue;
    if (_cleaning || _confirmingClean) {
        // The deletion set was frozen at confirm time;
        // unticking now only lied about what will be
        // deleted (the frozen set still cleaned, and the
        // completion cleared the selection without trace).
        return;
    }
    // Deselect always works, even if the category is
    // momentarily uncleanable; select requires cleanable.
    // The pure toggle owns Downloaded/Duplicate exclusion
    // (duplicates are a subset of downloads).
    _selected = [LCUpdaterStorageToggleSelection(
        _selected, category,
        [self categoryCleanable:category]) mutableCopy];
    [UIView performWithoutAnimation:^{
        [tableView reloadSections:
            [NSIndexSet indexSetWithIndex:(NSUInteger)indexPath.section]
                 withRowAnimation:UITableViewRowAnimationNone];
        [tableView layoutIfNeeded];
    }];
    [self updateCleanButton];
}

#pragma mark - Clean

/// Confirm card with the exact count + size a clean would delete
/// and what stays protected; the deletion itself re-validates, so
/// these numbers are an upper bound, never a promise to delete a
/// file that has since become protected.
- (void)confirmCleanSelected {
    if (!_selected.count || _cleaning || _confirmingClean ||
        !_loaded) {
        return;
    }
    _confirmingClean = YES;
    [self updateCleanButton];
    NSArray<NSNumber *> *categories = [[self categoryOrder]
        filteredArrayUsingPredicate:
            [NSPredicate predicateWithBlock:
                ^BOOL(id key, NSDictionary *bindings) {
                    (void)bindings;
                    return [self->_selected containsObject:key];
                }]];
    NSUInteger count = 0;
    NSUInteger protectedCount = 0;
    int64_t protectedBytes = 0;
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSNumber *key in categories) {
        LCUpdaterStorageSummary *summary = _summaries[key];
        count += summary.eligibleCount;
        protectedCount += summary.protectedCount;
        protectedBytes += summary.protectedBytes;
        [names addObject:[self titleForCategory:
            (LCUpdaterStorageCategory)key.integerValue]];
    }
    NSMutableString *message = [NSMutableString stringWithFormat:
        @"%@\n%@", [names componentsJoinedByString:@"\n"],
        LCLocalizedFormat(@"Delete %lu items (%@)?",
                          (unsigned long)count,
                          LCFormatSize(@([self selectedEligibleBytes]))
                              ?: @"0")];
    if (protectedCount > 0) {
        [message appendFormat:@"\n%@",
            LCLocalizedFormat(@"%lu protected items (%@) will be kept.",
                              (unsigned long)protectedCount,
                              LCFormatSize(@(protectedBytes)) ?: @"0")];
    }
    // Freeze the exact eligible items (and roots) the
    // numbers above describe. A pending snapshot flush
    // while the alert is up swaps _items; cleaning from
    // the new snapshot would delete a different set than
    // the user confirmed.
    NSMutableDictionary<NSNumber *,
        NSArray<LCUpdaterStorageItem *> *> *frozenItems =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSArray<NSString *> *>
        *frozenRoots = [NSMutableDictionary dictionary];
    for (NSNumber *key in categories) {
        frozenItems[key] =
            LCUpdaterStorageEligibleItems(_items[key]) ?: @[];
        frozenRoots[key] = _roots[key] ?: @[];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalized(@"Clean Selected?")
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:^(__unused UIAlertAction *action) {
                    LCUpdaterStorageViewController *controller =
                        weakSelf;
                    if (controller) {
                        controller->_confirmingClean = NO;
                        [controller updateCleanButton];
                    }
                }]];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Clean")
                  style:UIAlertActionStyleDestructive
                handler:^(__unused UIAlertAction *action) {
                    LCUpdaterStorageViewController *controller =
                        weakSelf;
                    if (controller) {
                        controller->_confirmingClean = NO;
                        [controller updateCleanButton];
                    }
                    [weakSelf cleanCategories:categories
                                  frozenItems:frozenItems
                                  frozenRoots:frozenRoots];
                }]];
    _confirmAlert = alert;
    _confirmAlertPresented = NO;
    // A dropped presentation (busy budget exhausted) must
    // unlock selection again, not leave it frozen forever.
    LCUpdaterPresentFromHostWithResolution(self, alert,
        ^(BOOL presented) {
            LCUpdaterStorageViewController *controller =
                weakSelf;
            if (!controller) {
                return;
            }
            if (presented) {
                controller->_confirmAlertPresented = YES;
            } else {
                controller->_confirmingClean = NO;
                [controller updateCleanButton];
            }
        });
}

/// Clean the ticked categories one at a time through the exact
/// per-category paths, then report the aggregate once.
- (void)cleanCategories:(NSArray<NSNumber *> *)categories
            frozenItems:(NSDictionary<NSNumber *,
                NSArray<LCUpdaterStorageItem *> *> *)frozenItems
            frozenRoots:(NSDictionary<NSNumber *,
                NSArray<NSString *> *> *)frozenRoots {
    if (!categories.count || _cleaning) {
        return;
    }
    _cleaning = YES;
    _refreshItem.enabled = NO;
    [self clearPendingScrollReload];
    [self.tableView reloadData];
    [self updateCleanButton];
    [self cleanNextInCategories:categories index:0 freed:0 kept:0
                         failed:0 frozenItems:frozenItems
                    frozenRoots:frozenRoots];
}

- (void)cleanNextInCategories:(NSArray<NSNumber *> *)categories
                        index:(NSUInteger)index
                        freed:(int64_t)totalFreed
                         kept:(NSUInteger)totalKept
                       failed:(NSUInteger)totalFailed
                  frozenItems:(NSDictionary<NSNumber *,
                      NSArray<LCUpdaterStorageItem *> *> *)frozenItems
                  frozenRoots:(NSDictionary<NSNumber *,
                      NSArray<NSString *> *> *)frozenRoots {
    if (index >= categories.count) {
        _cleaning = NO;
        [_selected removeAllObjects];
        NSMutableString *message = [NSMutableString stringWithFormat:
            @"%@", LCLocalizedFormat(
                @"Freed %@", LCFormatSize(@(totalFreed)) ?: @"0")];
        if (totalKept > 0) {
            [message appendFormat:@" · %@",
                LCLocalizedFormat(@"%lu kept",
                                  (unsigned long)totalKept)];
        }
        if (totalFailed > 0) {
            [message appendFormat:@" · %@",
                LCLocalizedFormat(
                    @"%lu not deleted",
                    (unsigned long)totalFailed)];
        }
        LCUpdaterShowToastOnController(self, message,
            totalFailed > 0 ? LCUpdaterToastStyleWarning
                            : LCUpdaterToastStyleSuccess);
        [self reloadSnapshot];
        [self updateCleanButton];
        return;
    }
    LCUpdaterStorageCategory category =
        (LCUpdaterStorageCategory)categories[index].integerValue;
    // Strong self in the chain completion: leaving the
    // page mid-clean must not silently skip the remaining
    // confirmed categories. Bounded by the clean itself;
    // no cycle (the block is not stored on self).
    [self cleanCategory:category
               eligible:frozenItems[@(category)] ?: @[]
                  roots:frozenRoots[@(category)] ?: @[]
             completion:^(int64_t freed, NSUInteger kept,
                          NSUInteger failed) {
        [self cleanNextInCategories:categories
                                  index:index + 1
                                  freed:totalFreed + freed
                                   kept:totalKept + kept
                                 failed:totalFailed + failed
                            frozenItems:frozenItems
                            frozenRoots:frozenRoots];
    }];
}

- (void)cleanCategory:(LCUpdaterStorageCategory)category
             eligible:(NSArray<LCUpdaterStorageItem *> *)eligible
                roots:(NSArray<NSString *> *)frozenRoots
           completion:(void (^)(int64_t freed, NSUInteger keptProtected,
                                NSUInteger failed))completion {
    // Eligible set frozen at confirm time; deletion still
    // re-validates each file (protection/inode/root).
    if (!eligible.count) {
        completion(0, 0, 0);
        return;
    }
    __weak typeof(self) weakSelf = self;
    void (^finish)(int64_t, NSUInteger, NSUInteger) =
        ^(int64_t freed, NSUInteger keptProtected, NSUInteger failed) {
            LCUpdaterStorageViewController *controller = weakSelf;
            if (controller) {
                if (category == LCUpdaterStorageCategoryIconCache) {
                    // Disk icons are gone; drop the in-memory copies
                    // too so the freed space matches what is shown.
                    [[LCUpdaterIconLoader sharedLoader] clearMemoryCache];
                }
                LCUpdaterLog(@"Storage clean (%@): %lld bytes freed",
                             [controller titleForCategory:category],
                             (long long)freed);
            }
            completion(freed, keptProtected, failed);
        };
    if (category == LCUpdaterStorageCategoryDownloadedIPAs ||
        category == LCUpdaterStorageCategoryDuplicateIPAs) {
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        for (LCUpdaterStorageItem *item in eligible) {
            [paths addObject:item.path];
        }
        LCUpdaterAppDownloadManager *manager =
            [LCUpdaterAppDownloadManager sharedManager];
        void (^archiveCompletion)(NSUInteger, int64_t, NSUInteger,
                                  NSUInteger) =
            ^(NSUInteger deletedCount,
                                          int64_t freedBytes,
                                          NSUInteger keptProtectedCount,
                                          NSUInteger failedCount) {
                                 (void)deletedCount;
                                 finish(freedBytes, keptProtectedCount,
                                        failedCount);
                             };
        if (category == LCUpdaterStorageCategoryDuplicateIPAs) {
            // Fresh duplicate eligibility is re-run on the
            // manager queue at deletion (keeper race).
            [manager cleanStorageDuplicateArchivesAtPaths:paths
                                               completion:
                                                   archiveCompletion];
        } else {
            [manager cleanStorageArchivesAtPaths:paths
                                      completion:archiveCompletion];
        }
        return;
    }
    NSArray<NSString *> *roots = frozenRoots;
    void (^deleteEligible)(NSArray<LCUpdaterStorageItem *> *,
                           NSUInteger) =
        ^(NSArray<LCUpdaterStorageItem *> *items,
          NSUInteger keptProtected) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            NSUInteger deleted = 0;
            NSUInteger failed = 0;
            NSUInteger kept = 0;
            int64_t freed = 0;
            LCUpdaterStorageDeleteItems(items, roots, &deleted, &freed,
                                        &failed, &kept);
            (void)deleted;
            dispatch_async(dispatch_get_main_queue(), ^{
                finish(freed, keptProtected + kept, failed);
            });
        });
    };
    if (category == LCUpdaterStorageCategoryOtherCaches) {
        // Resume-data recheck + delete are one manager-queue
        // turn, so a download paused after the snapshot keeps
        // its resume file.
        [[LCUpdaterAppDownloadManager sharedManager]
            cleanStorageOtherCacheItems:eligible
                                  roots:roots
                             completion:^(NSUInteger deletedCount,
                                          int64_t freedBytes,
                                          NSUInteger keptProtectedCount,
                                          NSUInteger failedCount) {
                                 (void)deletedCount;
                                 finish(freedBytes, keptProtectedCount,
                                        failedCount);
                             }];
        return;
    }
    deleteEligible(eligible, 0);
}

@end

#pragma mark - Token


#pragma mark - Plugin self-update helpers

/// Joins two complete localized sentences. English needs the separating
/// space after the first full stop; Chinese does not want one.
NSString *LCUpdaterJoinSentences(NSString *first, NSString *second) {
    if (!first.length) {
        return second ?: @"";
    }
    if (!second.length) {
        return first;
    }
    return [first stringByAppendingFormat:@"%@%@", LCUpdaterUsesEnglish() ? @" " : @"", second];
}

/// Returns YES only when the prompt was actually presented, so callers can
/// avoid marking a one-per-session prompt as consumed when the host is busy.
BOOL LCUpdaterShowRestartPrompt(UIViewController *host, NSString *message) {
    // Queued-or-shown dedupe: completions after a cancelled waiting
    // card can land while another modal/alert is up. PresentResult
    // waits for a free host instead of dropping the prompt (the old
    // host-busy return lost it); a second prompt while one is
    // queued/shown is the same restart notice, so report success.
    static BOOL restartPromptQueuedOrShown = NO;
    static BOOL restartPromptQueued = NO;
    // Weak holder for the shown alert (a static __weak is not
    // allowed under ARC; the hash table zeroes on dealloc).
    static NSHashTable<UIAlertController *> *restartPromptAlerts;
    if (!restartPromptAlerts) {
        restartPromptAlerts = [NSHashTable weakObjectsHashTable];
    }
    if (restartPromptQueuedOrShown && !restartPromptQueued &&
        !restartPromptAlerts.anyObject.presentingViewController) {
        // Shown once and dismissed without an action handler
        // running (host torn down): do not let the flag poison
        // every later restart prompt for the rest of the process.
        restartPromptQueuedOrShown = NO;
    }
    if (restartPromptQueuedOrShown) {
        return YES;
    }
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    if (!presenter) {
        return NO;
    }
    restartPromptQueuedOrShown = YES;
    restartPromptQueued = YES;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Restart Required")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Later") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        restartPromptQueuedOrShown = NO;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Restart Now") style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
        restartPromptQueuedOrShown = NO;
        // Flush pending defaults (hide-tabs LCHiddenTabs,
        // language, toggles) before the process goes away;
        // restartLiveContainer flushes again after writing
        // its steering keys and drains/fsyncs the log.
        [[NSUserDefaults standardUserDefaults] synchronize];
        NSError *error = nil;
        if (![[LCUpdaterSelfUpdate sharedUpdater] restartLiveContainer:&error]) {
            UIViewController *top = LCUpdaterHostTopViewController() ?: presenter;
            UIAlertController *fail = [UIAlertController alertControllerWithTitle:LCLocalized(@"Automatic Restart Failed")
                                                                         message:LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Remove LiveContainer from the app switcher, then open it again.")
                                                                  preferredStyle:UIAlertControllerStyleAlert];
            [fail addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(top, fail);
        }
    }]];
    [restartPromptAlerts removeAllObjects];
    [restartPromptAlerts addObject:alert];
    LCUpdaterPresentResultWithHandlers(presenter, alert, ^{
        restartPromptQueued = NO;
    }, ^{
        // Dropped after the full queue window: clear the dedupe
        // flag so the next completion can prompt again.
        restartPromptQueued = NO;
        restartPromptQueuedOrShown = NO;
        [restartPromptAlerts removeAllObjects];
    });
    return YES;
}

static void LCUpdaterStartPluginInstall(UIViewController *host,
                                        LCUpdaterSelfUpdateInfo *info) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    if (!presenter) {
        return;
    }
    // Same ring download card as app downloads (manual progress
    // mode; no pause — the install cannot be paused, Cancel only
    // dismisses the card while the work finishes).
    LCUpdaterDownloadProgressViewController *card =
        [[LCUpdaterDownloadProgressViewController alloc] init];
    card.manualTitle = @"LCAppUpdater";
    card.cancelDismissesCardOnly = YES;
    card.manualVersion = info.version;
    if (!LCUpdaterBeginWaitingOperation(LCUpdaterFolderGuardKey(nil), card)) {
        LCUpdaterShowToastOnController(presenter,
            LCLocalized(@"Another operation is in progress. Please try again later."),
            LCUpdaterToastStyleWarning);
        return;
    }
    __weak LCUpdaterDownloadProgressViewController *weakCard = card;
    LCUpdaterPresentDownloadProgressAttempt(presenter, card, 0);
    [[LCUpdaterSelfUpdate sharedUpdater] installInfo:info
        progress:^(int64_t received, int64_t expected) {
        LCUpdaterDownloadProgressViewController *progressCard = weakCard;
        if (!progressCard) { return; }
        NSString *status = (expected > 0 && received >= expected)
            ? LCLocalized(@"Verifying and signing…") : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            [progressCard updateManualReceived:received
                                      expected:expected
                                        status:status];
        });
    } completion:^(BOOL success, NSString *message, BOOL needsRestart) {
        [card markFinished];
        LCUpdaterDismissWaitingAlert(card, ^{
            UIViewController *top = LCUpdaterHostTopViewController() ?: presenter;
            if (success && needsRestart) {
                if (!LCUpdaterShowRestartPrompt(top, message)) {
                    LCUpdaterLog(@"Restart prompt not shown (host busy) after plugin self-update: %@", message);
                }
                return;
            }
            if (success) {
                LCUpdaterShowToastOnController(top,
                    message.length ? message
                        : LCLocalized(@"Update Complete"),
                    LCUpdaterToastStyleSuccess);
            } else {
                UIAlertController *result = [UIAlertController alertControllerWithTitle:LCLocalized(@"Update Failed")
                                                                                message:message
                                                                         preferredStyle:UIAlertControllerStyleAlert];
                [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
                LCUpdaterPresentResult(top, result);
            }
        });
    }];
}

void LCUpdaterPresentPluginUpdate(UIViewController *host) {
    UIViewController *presenter = LCUpdaterHostTopViewController() ?: host;
    LCUpdaterSelfUpdateInfo *latest = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!presenter || !latest.isNewer) {
        return;
    }
    // Capture the shown offer field-by-field: confirming installs
    // exactly this, even if a background check replaces latestInfo
    // while the sheet is up.
    LCUpdaterSelfUpdateInfo *info = [[LCUpdaterSelfUpdateInfo alloc] init];
    info.version = latest.version;
    info.tagName = latest.tagName;
    info.notes = latest.notes;
    info.browserDownloadURL = latest.browserDownloadURL;
    info.apiAssetURL = latest.apiAssetURL;
    info.size = latest.size;
    info.isNewer = latest.isNewer;
    info.isPrerelease = latest.isPrerelease;
    info.assetSHA256 = latest.assetSHA256;
    // Same confirm sheet as app/tweak updates (Hui 2026-12-17: every
    // update prompt uses the new sheet, plugin self-update included).
    // Notes render in the sheet's scrollable card; only when the
    // excerpt cap truncates them does a footnote point at the full
    // text (Settings "查看完整更新说明"). Cancel/swipe-down just
    // closes; onConfirm fires after dismissal so the install wait
    // alert can present from the host.
    BOOL notesTruncated = NO;
    if (info.notes.length) {
        (void)LCUpdaterBoundedTextPrefix(info.notes, 8192, 2000, @"…", &notesTruncated);
    }
    LCUpdaterConfirmInstallViewController *sheet =
        [[LCUpdaterConfirmInstallViewController alloc] init];
    sheet.appName = @"LCAppUpdater";
    sheet.subtitle = LCLocalized(@"LCAppUpdater Update Available");
    sheet.fromVersion = LCUpdaterVersion;
    sheet.toVersion = info.version.length ? info.version : @"?";
    sheet.metaLine = info.size
        ? LCLocalizedFormat(@"Size: %@", LCFormatSize(info.size)) : nil;
    sheet.notesText = LCUpdaterConfirmNotesText(info.notes)
        ?: LCUpdaterConfirmNotesText(LCLocalized(@"This release did not include update notes."));
    sheet.notesRawText = info.notes;
    sheet.backupStatus = LCLocalized(
        @"Backup: current version will be backed up before updating");
    sheet.footnote = notesTruncated
        ? LCLocalized(@"Notes truncated; see Settings for the full text.") : nil;
    sheet.confirmTitle = LCLocalized(@"Update Now");
    sheet.placeholderSymbol = @"arrow.down.app";
    sheet.onConfirm = ^{
        LCUpdaterStartPluginInstall(presenter, info);
    };
    LCUpdaterPresentConfirmSheet(presenter, sheet);
}

UIView *LCUpdaterMakeSelfUpdateBanner(UIViewController *host, CGFloat width) {
    LCUpdaterSelfUpdateInfo *info = [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!info.isNewer) {
        return nil;
    }
    UIView *wrap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MAX(width, 1), 1)];
    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 12;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    UIImageView *icon = [[UIImageView alloc] init];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightMedium];
    icon.image = [UIImage systemImageNamed:@"arrow.down.app" withConfiguration:config] ?: [UIImage systemImageNamed:@"arrow.down.circle"];
    icon.tintColor = [UIColor systemBlueColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.backgroundColor = [[UIColor systemBlueColor] colorWithAlphaComponent:0.12];
    icon.layer.cornerRadius = 11;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    UILabel *title = [[UILabel alloc] init];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    title.font = LCScaledFont(16, UIFontWeightSemibold);
    title.textColor = [UIColor labelColor];
    title.adjustsFontForContentSizeCategory = YES;
    title.text = LCLocalized(@"LCAppUpdater Update Available");
    UILabel *version = [[UILabel alloc] init];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    version.font = LCScaledMono(13, UIFontWeightMedium);
    version.adjustsFontForContentSizeCategory = YES;
    version.attributedText = LCVersionTransitionText(LCUpdaterVersion, info.version, YES);
    UIButton *update = LCMakePillButton(LCLocalized(@"Update"), LCPillStylePrimary);
    // Weak host: banner lives in the host's table header,
    // a strong capture cycles host->header->button->host
    // and leaks the page + its observers every visit.
    __weak UIViewController *weakHost = host;
    [update addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        if (weakHost) {
            LCUpdaterPresentPluginUpdate(weakHost);
        }
    }] forControlEvents:UIControlEventTouchUpInside];
    [card addSubview:icon];
    [card addSubview:title];
    [card addSubview:version];
    [card addSubview:update];
    [wrap addSubview:card];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:kCellMargin],
        [icon.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [icon.topAnchor constraintGreaterThanOrEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [icon.widthAnchor constraintEqualToConstant:kAppIconSize],
        [icon.heightAnchor constraintEqualToConstant:kAppIconSize],
        [title.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor constant:kIconTextGap],
        [title.topAnchor constraintEqualToAnchor:card.topAnchor constant:kCellPaddingY],
        [title.trailingAnchor constraintEqualToAnchor:update.leadingAnchor constant:-kTextButtonGap],
        [version.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [version.trailingAnchor constraintEqualToAnchor:title.trailingAnchor],
        [version.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:4],
        [version.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-kCellPaddingY],
        [update.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-kCellMargin],
        [update.centerYAnchor constraintEqualToAnchor:card.centerYAnchor],
        [card.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [card.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [card.topAnchor constraintEqualToAnchor:wrap.topAnchor constant:8],
        [card.bottomAnchor constraintEqualToAnchor:wrap.bottomAnchor constant:-8]
    ]];
    return wrap;
}

/// Config backup whitelist (1.5.1): this plugin's own user configuration
/// only, with the expected class for each key. The GitHub token is NEVER
/// in this list — a credential must never land in an exported file.
/// Transient state is excluded too: the pending install queue, the
/// reopen-hint flag, the legacy floating-button flag, the fixed self-update
/// repo (its setter is a no-op in 1.5.1), and the tweak original-payload
/// hashes. Note the JSON sources live under LCAltStoreSourceURLs (not
/// LCAppUpdater-prefixed) — included here by constant because it is the
/// software-sources list.
NSDictionary<NSString *, Class> *LCConfigBackupWhitelist(void) {
    static NSDictionary<NSString *, Class> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            LCUpdaterJSONSourceDefaultsKey: [NSArray class],
            LCUpdaterGitHubReposDefaultsKey: [NSArray class],
            LCUpdaterTweakSourcesDefaultsKey: [NSDictionary class],
            LCUpdaterAppBindingsDefaultsKey: [NSDictionary class],
            LCUpdaterIgnoredAppsDefaultsKey: [NSDictionary class],
            // Followed apps and their follow baselines are user
            // configuration; the priority dedupe store is transient
            // state and stays out (a restored backup must not
            // suppress alerts this device never announced).
            LCUpdaterFollowedAppsDefaultsKey: [NSDictionary class],
            @"LCAppUpdaterInstalledReleaseAliases": [NSDictionary class],
            @"LCAppUpdaterReleaseAliasUnlinked": [NSDictionary class],
            LCUpdaterFollowBaselinesDefaultsKey: [NSDictionary class],
            // Legacy per-version ignores: accepted on restore so
            // old backups migrate to per-app ignores on read.
            LCUpdaterLegacyIgnoredVersionsDefaultsKey: [NSDictionary class],
            // 1.5.9: the GitHub account name is a public username, not a
            // credential, so it may be backed up. The token stays out.
            LCUpdaterGitHubAccountDefaultsKey: [NSString class],
            LCUpdaterLanguageDefaultsKey: [NSString class],
            // Disabled-source list is a preference; the device UDID
            // and unlocked-source marks are device state, excluded.
            @"LCAppUpdaterDisabledSources": [NSArray class],
            // Tweak-asset repo markers: without them a restored
            // disabled tweak repo loses its Import-as-Tweak row
            // until its next successful fetch.
            @"LCAppUpdaterTweakAssetRepos": [NSArray class],
            LCUpdaterSourceRefreshIntervalDefaultsKey: [NSNumber class],
            LCUpdaterAutoCheckIntervalDefaultsKey: [NSNumber class],
            // 1.5.17: per-app archive keep count (NSNumber, 0-3).
            LCUpdaterAppArchiveKeepCountDefaultsKey: [NSNumber class],
            LCUpdaterNativeTabDefaultsKey: [NSNumber class],
            LCUpdaterReplaceSourcesTabDefaultsKey: [NSNumber class],
            LCUpdaterEntryModeDefaultsKey: [NSString class],
            // 1.5.20: browse-page layout and sort preferences.
            LCUpdaterBrowseLayoutDefaultsKey: [NSString class],
            LCUpdaterBrowseSortDefaultsKey: [NSString class],
            kLCUpdaterSourceDetailSortKey: [NSString class],
            LCUpdaterBetaChannelDefaultsKey: [NSNumber class],
            // Fallback-source toggle (default on).
            LCUpdaterFallbackSourceDefaultsKey: [NSNumber class],
            // Multi-thread download toggle (default on).
            LCUpdaterMultiThreadDownloadDefaultsKey: [NSNumber class],
            // Update-notification toggle (default off). Its dedupe
            // fingerprint is transient state and stays out, as does
            // the GitHub token above.
            LCUpdaterNotifyUpdatesDefaultsKey: [NSNumber class],
            // Translation provider/base/model are preferences; the
            // API key itself is a credential and stays out, as do
            // the per-provider key origin binding and authoritative
            // store marker — restoring a base URL must never
            // redirect a stored key (the key only reads back when
            // scheme/host/port/path all match the origin it was
            // entered for, so a same-host https->http downgrade in
            // a restored backup cannot receive it).
            // Translation master switch (default off).
            @"LCAppUpdaterTranslationEnabled": [NSNumber class],
            @"LCAppUpdaterTranslationProvider": [NSString class],
            @"LCAppUpdaterTranslationBaseURL": [NSString class],
            @"LCAppUpdaterTranslationModel.openai": [NSString class],
            @"LCAppUpdaterTranslationModel.deepseek": [NSString class],
            @"LCAppUpdaterTranslationModel.qwen": [NSString class],
            @"LCAppUpdaterTranslationModel.custom": [NSString class],
        };
    });
    return map;
}

/// Whitelisted keys whose value is a Boolean toggle. They are
/// stored as CFBoolean (@YES/@NO via setBool:) and JSON true/false
/// decode the same way, so export/restore must normalize them via
/// LCUpdaterConfigNormalizedBool — the numeric validator rejects
/// CFBoolean and would silently drop every one of these keys.
NSSet<NSString *> *LCConfigBackupBoolKeys(void) {
    static NSSet<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[
            LCUpdaterNativeTabDefaultsKey,
            LCUpdaterReplaceSourcesTabDefaultsKey,
            LCUpdaterBetaChannelDefaultsKey,
            LCUpdaterFallbackSourceDefaultsKey,
            LCUpdaterMultiThreadDownloadDefaultsKey,
            LCUpdaterNotifyUpdatesDefaultsKey,
            @"LCAppUpdaterTranslationEnabled",
        ]];
    });
    return keys;
}

/// Every exact secret value diagnostics redaction must remove:
/// both stored GitHub token copies (Keychain + fallback), every
/// translation provider's key (Keychain + fallback, plus legacy),
/// and the device UDID under every defaults key it may live in.
/// Removal only; never rendered or logged.
NSArray<NSString *> *LCUpdaterDiagnosticsExactSecrets(void) {
    NSMutableArray<NSString *> *secrets = [NSMutableArray array];
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    [candidates addObjectsFromArray:
        LCUpdaterGitHubTokenAllStoredCopies() ?: @[]];
    [candidates addObjectsFromArray:
        LCUpdaterTranslationAllStoredAPIKeys() ?: @[]];
    // Device + pending UDID, Keychain + legacy defaults
    // (batch1 m3 residual): the defaults-key sweep below
    // never saw the Keychain pending copy.
    [candidates addObjectsFromArray:
        LCUpdaterDeviceUDIDAllStoredCopies() ?: @[]];
    if ([service gitHubToken].length) {
        [candidates addObject:[service gitHubToken]];
    }
    if ([service deviceUDID].length) {
        [candidates addObject:[service deviceUDID]];
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSString *key in @[@"LCAppUpdaterDeviceUDID",
                            @"LCAppUpdaterPendingDeviceUDID", @"LCUDID",
                            @"UDID", @"DeviceUDID", @"deviceUDID"]) {
        NSString *value = [defaults stringForKey:key];
        if (value.length) {
            [candidates addObject:value];
        }
    }
    for (NSString *candidate in candidates) {
        if (candidate.length &&
            ![secrets containsObject:candidate]) {
            [secrets addObject:candidate];
        }
    }
    return secrets;
}

/// 1.5.16: diagnostics log viewer (Livebox idea). Read-only text view
/// over Caches/LCAppUpdater.log; share exports a scrubbed copy
/// (never the raw file), "清空" truncates it. Viewing stays raw:
/// it is the user's own log on their own device.

@implementation LCUpdaterLogViewController {
    UITextView *_textView;
    /// Bumped per reload/clear so a stale background read
    /// never overwrites a newer one (main queue only).
    NSUInteger _logGeneration;
    BOOL _shareInFlight;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Log");
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _textView = [[UITextView alloc] init];
    _textView.editable = NO;
    _textView.selectable = YES;
    _textView.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleFootnote] scaledFontForFont:[UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular]];
    _textView.adjustsFontForContentSizeCategory = YES;
    _textView.textColor = [UIColor labelColor];
    _textView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    _textView.textContainerInset = UIEdgeInsetsMake(16, 16, 16, 16);
    _textView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:_textView];
    [NSLayoutConstraint activateConstraints:@[
        [_textView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [_textView.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor],
        [_textView.leadingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.leadingAnchor],
        [_textView.trailingAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.trailingAnchor]
    ]];
    self.navigationItem.rightBarButtonItems = @[
        [[UIBarButtonItem alloc] initWithTitle:LCLocalized(@"Clear") style:UIBarButtonItemStylePlain target:self action:@selector(confirmClearLog)],
        [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(shareLog)]
    ];
    [self reloadLog];
}
- (void)reloadLog {
    // LCUpdaterLogContents dispatch_syncs the log queue
    // and reads the file; on main that stalled the push
    // behind queued appends. Read off-main, apply on main.
    NSUInteger generation = ++_logGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *text = LCUpdaterLogContents();
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterLogViewController *controller = weakSelf;
            if (!controller ||
                generation != controller->_logGeneration) {
                return;
            }
            controller->_textView.text = text.length
                ? text : LCLocalized(@"The log is empty.");
            // Newest lines are at the end: land there, not
            // at the top of a long log.
            [controller->_textView layoutIfNeeded];
            NSUInteger length =
                controller->_textView.text.length;
            if (length) {
                [controller->_textView
                    scrollRangeToVisible:
                        NSMakeRange(length - 1, 1)];
            }
        });
    });
}
- (void)shareLog {
    if (_shareInFlight) {
        return;
    }
    _shareInFlight = YES;
    __weak typeof(self) weakSelf = self;
    // Existence check, log read, Keychain secret reads,
    // scrub, and the temp-file write all run off-main;
    // only the toast / share sheet present on main.
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSURL *url = LCUpdaterLogFileURL();
        NSString *path = nil;
        if (url &&
            [[NSFileManager defaultManager]
                fileExistsAtPath:url.path]) {
            // Share a scrubbed copy, never the raw log
            // file: credentials, UDIDs and unlock codes
            // are redacted exactly as in Export Diagnostics.
            NSString *scrubbed =
                LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                    LCUpdaterLogContents(),
                    LCUpdaterDiagnosticsExactSecrets());
            NSString *candidate = [NSTemporaryDirectory()
                stringByAppendingPathComponent:
                    @"LCAppUpdater-Log.txt"];
            if ([scrubbed writeToFile:candidate atomically:YES
                             encoding:NSUTF8StringEncoding
                                error:nil]) {
                path = candidate;
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterLogViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_shareInFlight = NO;
            if (!path.length) {
                LCUpdaterShowToastOnController(controller,
                    LCLocalized(@"There is no log to export yet."),
                    LCUpdaterToastStyleInfo);
                return;
            }
            UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
            share.popoverPresentationController.barButtonItem = controller.navigationItem.rightBarButtonItems.lastObject;
            LCUpdaterPresentFromHost(controller, share);
        });
    });
}
- (void)confirmClearLog {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Clear Log")
                                                                   message:LCLocalized(@"Are you sure you want to clear the log? This cannot be undone.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Clear") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterLogViewController *controller = weakSelf;
        if (!controller) {
            return;
        }
        // Clear dispatch_syncs the log queue; run it
        // off-main, then reload (also off-main). The
        // generation bump invalidates any read still in
        // flight from before the clear.
        controller->_logGeneration++;
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            LCUpdaterLogClear();
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf reloadLog];
                LCUpdaterShowToastGlobal(LCLocalized(@"Cleared"),
                    LCUpdaterToastStyleSuccess);
            });
        });
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
@end
