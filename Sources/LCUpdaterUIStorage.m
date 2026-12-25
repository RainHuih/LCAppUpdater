// LCAppUpdater — Storage / Log UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"

#pragma mark - Storage page (Settings > Data > Storage)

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
    NSSet<NSString *> *protectedDirectories);
static NSArray<LCUpdaterStorageItem *> *LCUpdaterStorageScanRoots(
    NSArray<NSString *> *roots, BOOL recursive,
    NSSet<NSString *> *protectedNames) {
    return LCUpdaterStorageScanRootsProtected(roots, recursive,
                                              protectedNames, nil);
}

static NSArray<LCUpdaterStorageItem *> *
LCUpdaterStorageScanRootsProtected(
    NSArray<NSString *> *roots, BOOL recursive,
    NSSet<NSString *> *protectedNames,
    NSSet<NSString *> *protectedDirectories) {
    NSMutableArray<LCUpdaterStorageItem *> *items = [NSMutableArray array];
    NSUInteger visited = 0;
    for (NSString *root in roots) {
        if (!root.length) {
            continue;
        }
        NSMutableArray<NSArray *> *stack =
            [NSMutableArray arrayWithObject:@[root, @0]];
        while (stack.count && visited < 100000) {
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
        if (item.isProtected ||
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
    BOOL _cleaning;
    NSUInteger _generation;
    NSDate *_lastReload;
    /// Structural change arrived while reload was blocked
    /// (clean/modal/throttle/active download): reload
    /// trailing once unblocked instead of dropping it.
    BOOL _storageDirty;
    BOOL _trailingReloadScheduled;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = LCLocalized(@"Storage");
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 44;
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(downloadsDidChange:)
               name:LCUpdaterAppDownloadsDidChangeNotification
             object:nil];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    _storageDirty = NO;
    [self reloadSnapshot];
}

- (BOOL)storageReloadBlocked {
    if (_cleaning || self.presentedViewController ||
        (_lastReload &&
         [[NSDate date] timeIntervalSinceDate:_lastReload] < 3.0)) {
        return YES;
    }
    for (LCUpdaterAppDownload *download in
         [[LCUpdaterAppDownloadManager sharedManager] allDownloads]) {
        if (download.state == LCUpdaterAppDownloadStateDownloading) {
            return YES;
        }
    }
    return NO;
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
    LCUpdaterDownloadsReloadDecision decision =
        LCUpdaterDownloadsReloadDecisionFor(
            progressOnly, [self storageReloadBlocked]);
    if (decision == LCUpdaterDownloadsReloadIgnoreProgress) {
        return;
    }
    if (decision == LCUpdaterDownloadsReloadMarkDirty) {
        _storageDirty = YES;
        [self scheduleTrailingStorageReload];
        return;
    }
    _storageDirty = NO;
    [self reloadSnapshot];
}

- (NSArray<NSNumber *> *)categoryOrder {
    return @[
        @(LCUpdaterStorageCategoryDownloadedIPAs),
        @(LCUpdaterStorageCategoryDuplicateIPAs),
        @(LCUpdaterStorageCategoryTweakBackups),
        @(LCUpdaterStorageCategorySourceCache),
        @(LCUpdaterStorageCategoryIconCache),
        @(LCUpdaterStorageCategoryTranslationCache),
        @(LCUpdaterStorageCategoryOtherCaches),
    ];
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

- (NSString *)symbolForCategory:(LCUpdaterStorageCategory)category {
    switch (category) {
        case LCUpdaterStorageCategoryDownloadedIPAs:
            return @"arrow.down.circle";
        case LCUpdaterStorageCategoryDuplicateIPAs:
            return @"doc.on.doc";
        case LCUpdaterStorageCategoryTweakBackups:
            return @"clock.arrow.circlepath";
        case LCUpdaterStorageCategorySourceCache:
            return @"tray.full";
        case LCUpdaterStorageCategoryIconCache:
            return @"photo";
        case LCUpdaterStorageCategoryTranslationCache:
            return @"character.bubble";
        case LCUpdaterStorageCategoryOtherCaches:
            return @"archivebox";
    }
    return @"internaldrive";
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
    _lastReload = [NSDate date];
    __weak typeof(self) weakSelf = self;
    LCUpdaterAppDownloadManager *manager =
        [LCUpdaterAppDownloadManager sharedManager];
    [manager storageArchiveItemsWithCompletion:
        ^(NSArray<LCUpdaterStorageItem *> *archiveItems) {
        [manager storageResumeDataWithCompletion:
            ^(NSString *resumeDirectory,
              NSSet<NSString *> *protectedResumeNames) {
            dispatch_async(
                dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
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
                NSMutableArray<LCUpdaterStorageItem *> *otherItems =
                    [LCUpdaterStorageScanRoots(
                        resumeDirectory.length ? @[resumeDirectory] : @[],
                        NO, protectedResumeNames) mutableCopy];
                for (LCUpdaterStorageItem *item in
                     LCUpdaterStorageScanRoots(@[pluginCache], NO, nil)) {
                    [otherItems addObject:item];
                }
                NSDictionary<NSNumber *, NSArray<LCUpdaterStorageItem *> *>
                    *items = @{
                    @(LCUpdaterStorageCategoryDownloadedIPAs): archiveItems,
                    @(LCUpdaterStorageCategoryDuplicateIPAs):
                        LCUpdaterStorageDuplicateItems(archiveItems),
                    @(LCUpdaterStorageCategoryTweakBackups):
                        LCUpdaterStorageScanRootsProtected(
                            tweakRoots, YES, nil,
                            LCUpdaterTweakBackupInUseDirectories()),
                    @(LCUpdaterStorageCategorySourceCache):
                        LCUpdaterStorageScanRoots(sourceRoots, NO, nil),
                    @(LCUpdaterStorageCategoryIconCache):
                        LCUpdaterStorageScanRoots(iconRoots, NO, nil),
                    @(LCUpdaterStorageCategoryTranslationCache):
                        LCUpdaterStorageScanRoots(translationRoots, NO, nil),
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
                    controller->_items = items;
                    controller->_summaries = summaries;
                    controller->_roots = roots;
                    controller->_loaded = YES;
                    [controller.tableView reloadData];
                });
            });
        }];
    }];
}

- (int64_t)grandTotalBytes {
    // Duplicates are a subset of downloaded IPAs: excluded so the
    // total never counts the same bytes twice.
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

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView
    numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : (NSInteger)[self categoryOrder].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell =
            [tableView dequeueReusableCellWithIdentifier:@"total"];
        if (!cell) {
            cell = [[UITableViewCell alloc]
                initWithStyle:UITableViewCellStyleValue1
              reuseIdentifier:@"total"];
        }
        LCUpdaterStyleSettingsCell(cell);
        LCUpdaterSetCellIconTile(cell, @"internaldrive", [UIColor systemBlueColor]);
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = LCLocalized(@"Total");
        cell.textLabel.font = LCScaledFont(16, UIFontWeightSemibold);
        cell.detailTextLabel.text = _loaded
            ? LCFormatSize(@([self grandTotalBytes])) : @"…";
        cell.accessoryType = UITableViewCellAccessoryNone;
        return cell;
    }
    LCUpdaterStorageCategory category =
        (LCUpdaterStorageCategory)[self categoryOrder]
            [(NSUInteger)indexPath.row].integerValue;
    LCUpdaterStorageSummary *summary = _summaries[@(category)];
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:@"category"];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
          reuseIdentifier:@"category"];
    }
    BOOL cleanable = _loaded && !_cleaning && summary.eligibleCount > 0;
    LCUpdaterStyleSettingsCell(cell);
    LCUpdaterSetCellIconTile(cell, [self symbolForCategory:category],
        cleanable ? [UIColor systemBlueColor] : [UIColor systemGrayColor]);
    cell.selectionStyle = cleanable
        ? UITableViewCellSelectionStyleDefault
        : UITableViewCellSelectionStyleNone;
    cell.textLabel.text = [self titleForCategory:category];
    cell.textLabel.textColor = cleanable
        ? [UIColor labelColor] : [UIColor secondaryLabelColor];
    if (!_loaded || !summary) {
        cell.detailTextLabel.text = @"…";
    } else {
        NSString *detail = LCLocalizedFormat(
            @"%lu items · %@", (unsigned long)summary.totalCount,
            LCFormatSize(@(summary.totalBytes)) ?: @"0");
        if (summary.protectedCount > 0) {
            detail = [detail stringByAppendingFormat:@" · %@",
                LCLocalizedFormat(
                    @"Protected: %lu · %@",
                    (unsigned long)summary.protectedCount,
                    LCFormatSize(@(summary.protectedBytes)) ?: @"0")];
        }
        cell.detailTextLabel.text = detail;
    }
    cell.accessoryType = cleanable
        ? UITableViewCellAccessoryDisclosureIndicator
        : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView
    didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1 || !_loaded || _cleaning) {
        return;
    }
    LCUpdaterStorageCategory category =
        (LCUpdaterStorageCategory)[self categoryOrder]
            [(NSUInteger)indexPath.row].integerValue;
    [self confirmCleanCategory:category];
}

/// Confirm card with the exact count + size a clean would delete
/// and what stays protected; the deletion itself re-validates, so
/// these numbers are an upper bound, never a promise to delete a
/// file that has since become protected.
- (void)confirmCleanCategory:(LCUpdaterStorageCategory)category {
    LCUpdaterStorageSummary *summary = _summaries[@(category)];
    if (!summary || summary.eligibleCount == 0) {
        return;
    }
    NSMutableString *message = [NSMutableString stringWithFormat:@"%@",
        LCLocalizedFormat(@"Delete %lu items (%@)?",
                          (unsigned long)summary.eligibleCount,
                          LCFormatSize(@(summary.eligibleBytes)) ?: @"0")];
    if (summary.protectedCount > 0) {
        [message appendFormat:@"\n%@",
            LCLocalizedFormat(@"%lu protected items (%@) will be kept.",
                              (unsigned long)summary.protectedCount,
                              LCFormatSize(@(summary.protectedBytes))
                                  ?: @"0")];
    }
    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:LCLocalizedFormat(
            @"Clean %@?", [self titleForCategory:category])
                         message:message
                  preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Cancel")
                  style:UIAlertActionStyleCancel
                handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction
        actionWithTitle:LCLocalized(@"Clean")
                  style:UIAlertActionStyleDestructive
                handler:^(__unused UIAlertAction *action) {
                    [weakSelf cleanCategory:category];
                }]];
    LCUpdaterPresentFromHost(self, alert);
}

- (void)cleanCategory:(LCUpdaterStorageCategory)category {
    NSArray<LCUpdaterStorageItem *> *eligible =
        LCUpdaterStorageEligibleItems(_items[@(category)]);
    if (!eligible.count || _cleaning) {
        return;
    }
    _cleaning = YES;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    void (^finish)(int64_t, NSUInteger, NSUInteger) =
        ^(int64_t freed, NSUInteger keptProtected, NSUInteger failed) {
            LCUpdaterStorageViewController *controller = weakSelf;
            if (!controller) {
                return;
            }
            controller->_cleaning = NO;
            if (category == LCUpdaterStorageCategoryIconCache) {
                // Disk icons are gone; drop the in-memory copies
                // too so the freed space matches what is shown.
                [[LCUpdaterIconLoader sharedLoader] clearMemoryCache];
            }
            LCUpdaterLog(@"Storage clean (%@): %lld bytes freed",
                         [controller titleForCategory:category],
                         (long long)freed);
            NSMutableString *message = [NSMutableString stringWithFormat:
                @"%@", LCLocalizedFormat(
                    @"Freed %@.", LCFormatSize(@(freed)) ?: @"0")];
            if (keptProtected > 0) {
                [message appendFormat:@"\n%@",
                    LCLocalizedFormat(@"%lu protected items were kept.",
                                      (unsigned long)keptProtected)];
            }
            if (failed > 0) {
                [message appendFormat:@"\n%@",
                    LCLocalizedFormat(
                        @"%lu items could not be deleted.",
                        (unsigned long)failed)];
            }
            UIAlertController *done = [UIAlertController
                alertControllerWithTitle:LCLocalized(@"Storage")
                                 message:message
                          preferredStyle:UIAlertControllerStyleAlert];
            [done addAction:[UIAlertAction
                actionWithTitle:LCLocalized(@"OK")
                          style:UIAlertActionStyleDefault
                        handler:nil]];
            LCUpdaterPresentFromHost(controller, done);
            [controller reloadSnapshot];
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
    NSArray<NSString *> *roots = _roots[@(category)] ?: @[];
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
        UIAlertController *busy = [UIAlertController
            alertControllerWithTitle:LCLocalized(@"Operation Failed")
                             message:LCLocalized(@"Another operation is in progress. Please try again later.")
                      preferredStyle:UIAlertControllerStyleAlert];
        [busy addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK")
                                                 style:UIAlertActionStyleDefault
                                               handler:nil]];
        LCUpdaterPresentResult(presenter, busy);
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
            UIAlertController *result = [UIAlertController alertControllerWithTitle:success ? LCLocalized(@"Update Complete") : LCLocalized(@"Update Failed")
                                                                            message:message
                                                                     preferredStyle:UIAlertControllerStyleAlert];
            [result addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
            LCUpdaterPresentResult(top, result);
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
    [update addAction:[UIAction actionWithHandler:^(__unused UIAction *action) {
        LCUpdaterPresentPluginUpdate(host);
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
        [version.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:5],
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
    _textView.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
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
    NSString *text = LCUpdaterLogContents();
    _textView.text = text.length ? text : LCLocalized(@"The log is empty.");
}
- (void)shareLog {
    NSURL *url = LCUpdaterLogFileURL();
    if (!url || ![[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Log Empty")
                                                                       message:LCLocalized(@"There is no log to export yet.")
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
        LCUpdaterPresentFromHost(self, alert);
        return;
    }
    // Share a scrubbed copy, never the raw log file: credentials,
    // UDIDs and unlock codes are redacted exactly as in Export
    // Diagnostics.
    NSString *scrubbed = LCUpdaterDiagnosticsScrubbedTextWithSecrets(
        LCUpdaterLogContents(), LCUpdaterDiagnosticsExactSecrets());
    NSString *path = [NSTemporaryDirectory()
        stringByAppendingPathComponent:@"LCAppUpdater-Log.txt"];
    if (![scrubbed writeToFile:path atomically:YES
                      encoding:NSUTF8StringEncoding error:nil]) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Log Empty")
                                                                       message:LCLocalized(@"There is no log to export yet.")
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"OK") style:UIAlertActionStyleDefault handler:nil]];
        LCUpdaterPresentFromHost(self, alert);
        return;
    }
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    share.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItems.lastObject;
    LCUpdaterPresentFromHost(self, share);
}
- (void)confirmClearLog {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:LCLocalized(@"Clear Log")
                                                                   message:LCLocalized(@"Are you sure you want to clear the log? This cannot be undone.")
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:LCLocalized(@"Clear") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        LCUpdaterLogClear();
        [weakSelf reloadLog];
    }]];
    LCUpdaterPresentFromHost(self, alert);
}
@end

