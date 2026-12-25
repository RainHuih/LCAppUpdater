// LCAppUpdater — storage cleanup eligibility policy.
// See the header for the category and protection semantics.
// Foundation only.

#import "LCUpdaterStoragePolicy.h"

@implementation LCUpdaterStorageItem
+ (instancetype)itemWithPath:(NSString *)path
                        size:(int64_t)size
                modifiedDate:(NSDate *)modifiedDate
            bundleIdentifier:(NSString *)bundleIdentifier
                     version:(NSString *)version
                  protection:(LCUpdaterStorageProtection)protection {
    LCUpdaterStorageItem *item = [[LCUpdaterStorageItem alloc] init];
    item.path = path ?: @"";
    item.size = size;
    item.modifiedDate = modifiedDate;
    item.bundleIdentifier = bundleIdentifier;
    item.version = version;
    item.protection = protection;
    return item;
}
- (BOOL)isProtected {
    return self.protection != LCUpdaterStorageProtectionNone;
}
@end

@implementation LCUpdaterStorageSummary
@end

static NSString *LCUpdaterStorageTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return @"";
    }
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

LCUpdaterStorageProtection LCUpdaterStorageArchiveProtection(
    BOOL preUpdateBackup, NSDate *handoffExpiry, NSDate *now,
    BOOL activeDownloadMatches) {
    LCUpdaterStorageProtection protection = LCUpdaterStorageProtectionNone;
    if (preUpdateBackup) {
        protection |= LCUpdaterStorageProtectionPreUpdateBackup;
    }
    if (activeDownloadMatches) {
        protection |= LCUpdaterStorageProtectionInUse;
    }
    if (handoffExpiry) {
        // Fail closed when "now" is unknown: an unconfirmed install
        // may still be reading this file.
        if (!now || [handoffExpiry timeIntervalSinceDate:now] > 0) {
            protection |= LCUpdaterStorageProtectionInstallHandoff;
        }
    }
    return protection;
}

NSString *LCUpdaterStorageDuplicateGroupKey(NSString *bundleIdentifier,
                                            NSString *version) {
    NSString *bundle = LCUpdaterStorageTrimmed(bundleIdentifier).lowercaseString;
    NSString *release = LCUpdaterStorageTrimmed(version).lowercaseString;
    if ([release hasPrefix:@"v"] && release.length > 1) {
        unichar next = [release characterAtIndex:1];
        if (next >= '0' && next <= '9') {
            release = [release substringFromIndex:1];
        }
    }
    if (!bundle.length || !release.length) {
        return nil;
    }
    return [NSString stringWithFormat:@"%@\n%@", bundle, release];
}

/// Valid items with duplicate paths collapsed (first occurrence
/// wins), so a path listed twice is never counted or deleted twice.
static NSArray<LCUpdaterStorageItem *> *LCUpdaterStorageDedupedItems(
    NSArray<LCUpdaterStorageItem *> *items) {
    NSMutableArray<LCUpdaterStorageItem *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (LCUpdaterStorageItem *item in items ?: @[]) {
        if (![item isKindOfClass:[LCUpdaterStorageItem class]] ||
            !item.path.length || [seen containsObject:item.path]) {
            continue;
        }
        [seen addObject:item.path];
        [result addObject:item];
    }
    return result;
}

static int64_t LCUpdaterStorageItemBytes(LCUpdaterStorageItem *item) {
    return item.size > 0 ? item.size : 0;
}

LCUpdaterStorageSummary *LCUpdaterStorageCategorySummary(
    NSArray<LCUpdaterStorageItem *> *items) {
    LCUpdaterStorageSummary *summary = [[LCUpdaterStorageSummary alloc] init];
    for (LCUpdaterStorageItem *item in LCUpdaterStorageDedupedItems(items)) {
        int64_t bytes = LCUpdaterStorageItemBytes(item);
        summary.totalCount++;
        // Saturate: corrupt/huge sizes must not wrap negative.
        summary.totalBytes = bytes > INT64_MAX - summary.totalBytes
            ? INT64_MAX : summary.totalBytes + bytes;
        if (item.isProtected) {
            summary.protectedCount++;
            summary.protectedBytes = bytes > INT64_MAX - summary.protectedBytes
                ? INT64_MAX : summary.protectedBytes + bytes;
        } else {
            summary.eligibleCount++;
            summary.eligibleBytes = bytes > INT64_MAX - summary.eligibleBytes
                ? INT64_MAX : summary.eligibleBytes + bytes;
        }
    }
    return summary;
}

NSArray<LCUpdaterStorageItem *> *LCUpdaterStorageEligibleItems(
    NSArray<LCUpdaterStorageItem *> *items) {
    NSMutableArray<LCUpdaterStorageItem *> *result = [NSMutableArray array];
    for (LCUpdaterStorageItem *item in LCUpdaterStorageDedupedItems(items)) {
        if (!item.isProtected) {
            [result addObject:item];
        }
    }
    return result;
}

/// Newest-first ordering; the path tie break keeps keeper choice
/// deterministic when copies share a modification date.
static BOOL LCUpdaterStorageItemIsNewer(LCUpdaterStorageItem *candidate,
                                        LCUpdaterStorageItem *current) {
    if (!current) {
        return YES;
    }
    NSDate *candidateDate = candidate.modifiedDate ?: [NSDate distantPast];
    NSDate *currentDate = current.modifiedDate ?: [NSDate distantPast];
    NSComparisonResult order = [candidateDate compare:currentDate];
    if (order != NSOrderedSame) {
        return order == NSOrderedDescending;
    }
    return [candidate.path compare:current.path] == NSOrderedDescending;
}

/// A recorded actual SHA-256, validated: exactly 64 hex digits
/// (surrounding whitespace ignored), normalized lowercase. A
/// declared/short/non-hex value is not proof of anything and
/// returns nil.
static NSString *LCUpdaterStorageValidatedSHA256(NSString *value) {
    NSString *trimmed =
        LCUpdaterStorageTrimmed(value).lowercaseString;
    if (trimmed.length != 64) {
        return nil;
    }
    for (NSUInteger i = 0; i < trimmed.length; i++) {
        unichar c = [trimmed characterAtIndex:i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) {
            return nil;
        }
    }
    return trimmed;
}

/// Direct duplicate proof of `item` against a keeper: a validated
/// actual SHA-256 recorded on BOTH copies and equal. Equal
/// bundle/version/size/build alone never proves two files are
/// byte-identical (a re-signed or re-packed build can share all
/// four), and a source-declared SHA is not the file's actual
/// hash, so neither is accepted here; the caller only ever
/// supplies the indexed actual SHA-256. Size equality is grouped
/// before this is asked.
static BOOL LCUpdaterStorageItemProvesDuplicateOfKeeper(
    LCUpdaterStorageItem *item, LCUpdaterStorageItem *keeper) {
    NSString *itemSHA = LCUpdaterStorageValidatedSHA256(item.sha256);
    NSString *keeperSHA =
        LCUpdaterStorageValidatedSHA256(keeper.sha256);
    return itemSHA && keeperSHA &&
        [itemSHA isEqualToString:keeperSHA];
}

NSArray<LCUpdaterStorageItem *> *LCUpdaterStorageDuplicateItems(
    NSArray<LCUpdaterStorageItem *> *archiveItems) {
    NSMutableDictionary<NSString *, NSMutableArray<LCUpdaterStorageItem *> *>
        *groups = [NSMutableDictionary dictionary];
    for (LCUpdaterStorageItem *item in
         LCUpdaterStorageDedupedItems(archiveItems)) {
        NSString *key = LCUpdaterStorageDuplicateGroupKey(
            item.bundleIdentifier, item.version);
        if (!key || item.size <= 0) {
            continue;
        }
        // Equal size is part of duplicate proof: same bundle +
        // version at a different size is a different build.
        key = [NSString stringWithFormat:@"%@\n%lld", key,
               (long long)item.size];
        NSMutableArray<LCUpdaterStorageItem *> *group = groups[key];
        if (!group) {
            group = [NSMutableArray array];
            groups[key] = group;
        }
        [group addObject:item];
    }
    NSMutableArray<LCUpdaterStorageItem *> *redundant = [NSMutableArray array];
    for (NSString *key in groups) {
        NSMutableArray<LCUpdaterStorageItem *> *remaining =
            [groups[key] mutableCopy];
        // Keeper rounds: copies that do not prove duplicate of
        // this keeper (a different build without matching SHA)
        // stay for their own round, where copies among
        // themselves can still be redundant.
        while (remaining.count >= 2) {
            // Keeper: the newest protected copy when one exists
            // (it can never be deleted, so it is the copy that
            // stays and newer unprotected copies are still
            // redundant), else the newest.
            LCUpdaterStorageItem *keeper = nil;
            for (LCUpdaterStorageItem *item in remaining) {
                if (item.isProtected &&
                    LCUpdaterStorageItemIsNewer(item, keeper)) {
                    keeper = item;
                }
            }
            if (!keeper) {
                for (LCUpdaterStorageItem *item in remaining) {
                    if (LCUpdaterStorageItemIsNewer(item, keeper)) {
                        keeper = item;
                    }
                }
            }
            NSMutableArray<LCUpdaterStorageItem *> *next =
                [NSMutableArray array];
            for (LCUpdaterStorageItem *item in remaining) {
                if (item == keeper) {
                    continue;
                }
                if (LCUpdaterStorageItemProvesDuplicateOfKeeper(
                        item, keeper)) {
                    [redundant addObject:item];
                } else {
                    [next addObject:item];
                }
            }
            remaining = next;
        }
    }
    return [redundant sortedArrayUsingComparator:
        ^NSComparisonResult(LCUpdaterStorageItem *a,
                            LCUpdaterStorageItem *b) {
            return [a.path compare:b.path];
        }];
}

BOOL LCUpdaterStorageIsAtomicTempFileName(NSString *fileName) {
    if (![fileName isKindOfClass:[NSString class]] ||
        !fileName.length) {
        return NO;
    }
    NSString *name = fileName.lastPathComponent.lowercaseString;
    if ([name hasPrefix:@"."]) {
        return YES; // hidden atomic-write temp (".<name>.XXXXXX")
    }
    if ([name hasSuffix:@".tmp"] || [name hasSuffix:@".part"] ||
        [name hasSuffix:@".partial"] || [name hasSuffix:@"~"] ||
        [name containsString:@".tmp."]) {
        return YES;
    }
    return NO;
}

NSSet<NSString *> *LCUpdaterStorageDuplicateEligiblePaths(
    NSArray<LCUpdaterStorageItem *> *freshArchiveItems,
    NSArray<NSString *> *requestedPaths) {
    NSMutableSet<NSString *> *requested = [NSMutableSet set];
    for (id path in requestedPaths ?: @[]) {
        if ([path isKindOfClass:[NSString class]] &&
            [(NSString *)path length]) {
            [requested addObject:path];
        }
    }
    NSMutableSet<NSString *> *eligible = [NSMutableSet set];
    for (LCUpdaterStorageItem *item in
         LCUpdaterStorageDuplicateItems(freshArchiveItems)) {
        if (!item.isProtected && [requested containsObject:item.path]) {
            [eligible addObject:item.path];
        }
    }
    return [eligible copy];
}

LCUpdaterStorageSummary *LCUpdaterStorageDuplicateSummary(
    NSArray<LCUpdaterStorageItem *> *archiveItems) {
    return LCUpdaterStorageCategorySummary(
        LCUpdaterStorageDuplicateItems(archiveItems));
}

int64_t LCUpdaterStorageGrandTotalBytes(
    NSArray<LCUpdaterStorageSummary *> *summaries) {
    int64_t total = 0;
    for (LCUpdaterStorageSummary *summary in summaries ?: @[]) {
        if ([summary isKindOfClass:[LCUpdaterStorageSummary class]] &&
            summary.totalBytes > 0) {
            total = summary.totalBytes > INT64_MAX - total
                ? INT64_MAX : total + summary.totalBytes;
        }
    }
    return total;
}

NSSet<NSNumber *> *LCUpdaterStorageToggleSelection(
    NSSet<NSNumber *> *selected,
    LCUpdaterStorageCategory category,
    BOOL cleanable) {
    NSMutableSet<NSNumber *> *next =
        [NSMutableSet setWithSet:selected ?: [NSSet set]];
    NSNumber *key = @(category);
    if ([next containsObject:key]) {
        [next removeObject:key];
        return [next copy];
    }
    if (!cleanable) {
        return [next copy];
    }
    if (category == LCUpdaterStorageCategoryDownloadedIPAs) {
        [next removeObject:@(LCUpdaterStorageCategoryDuplicateIPAs)];
    } else if (category == LCUpdaterStorageCategoryDuplicateIPAs) {
        [next removeObject:@(LCUpdaterStorageCategoryDownloadedIPAs)];
    }
    [next addObject:key];
    return [next copy];
}

int64_t LCUpdaterStorageSelectedEligibleBytes(
    NSSet<NSNumber *> *selected,
    NSDictionary<NSNumber *, LCUpdaterStorageSummary *> *summaries) {
    BOOL downloadedSelected = [selected containsObject:
        @(LCUpdaterStorageCategoryDownloadedIPAs)];
    int64_t total = 0;
    for (NSNumber *key in selected ?: [NSSet set]) {
        if (downloadedSelected &&
            key.integerValue ==
                LCUpdaterStorageCategoryDuplicateIPAs) {
            continue;
        }
        LCUpdaterStorageSummary *summary = summaries[key];
        if (![summary isKindOfClass:
                [LCUpdaterStorageSummary class]] ||
            summary.eligibleBytes <= 0) {
            continue;
        }
        total = summary.eligibleBytes > INT64_MAX - total
            ? INT64_MAX : total + summary.eligibleBytes;
    }
    return total;
}

BOOL LCUpdaterFreeSpaceAllowsBytes(int64_t freeBytes, BOOL freeKnown,
                                   int64_t neededBytes) {
    if (!freeKnown || neededBytes <= 0) {
        return YES;
    }
    // Headroom: filling the volume to the last byte breaks the
    // host app and the install that follows. Require a margin
    // of needed/16, clamped to [1 MB, 64 MB].
    int64_t margin = neededBytes / 16;
    if (margin < 1024 * 1024) { margin = 1024 * 1024; }
    if (margin > 64LL * 1024 * 1024) { margin = 64LL * 1024 * 1024; }
    // Overflow-safe: a hostile declared size near INT64_MAX
    // (the declared-size normalizer accepts up to LLONG_MAX)
    // must fail the gate, not wrap needed+margin negative
    // and pass it.
    if (neededBytes > INT64_MAX - margin) { return NO; }
    return freeBytes >= neededBytes + margin;
}

int64_t LCUpdaterFreeDiskBytesAtPath(NSString *path) {
    if (!path.length) {
        return -1;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *probe = path;
    while (probe.length > 1 && ![fm fileExistsAtPath:probe]) {
        probe = probe.stringByDeletingLastPathComponent;
    }
    NSDictionary *attrs = [fm attributesOfFileSystemForPath:probe
                                                      error:nil];
    id freeSize = attrs[NSFileSystemFreeSize];
    if (![freeSize isKindOfClass:[NSNumber class]]) {
        return -1;
    }
    int64_t freeBytes = [(NSNumber *)freeSize longLongValue];
    return freeBytes >= 0 ? freeBytes : -1;
}
