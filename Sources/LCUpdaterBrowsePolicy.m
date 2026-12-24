// LCAppUpdater — pure browse-page layout/sort/filter policy (1.5.20).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterBrowsePolicy.h"

NSString * const LCUpdaterBrowseLayoutDefaultsKey = @"LCAppUpdaterBrowseLayout";
NSString * const LCUpdaterBrowseSortDefaultsKey = @"LCAppUpdaterBrowseSort";

static NSString * const kLCUpdaterBrowseLayoutList = @"list";
static NSString * const kLCUpdaterBrowseLayoutGrid3 = @"grid3";
static NSString * const kLCUpdaterBrowseLayoutGrid4 = @"grid4";
static NSString * const kLCUpdaterBrowseSortDefault = @"default";
static NSString * const kLCUpdaterBrowseSortRecent = @"recent";
static NSString * const kLCUpdaterBrowseSortName = @"name";

NSString *LCUpdaterNormalizeBrowseSearchableField(NSString *field) {
    if (![field isKindOfClass:[NSString class]] || field.length == 0) {
        return @"";
    }
    NSArray<NSString *> *parts =
        [field componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *nonempty = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length > 0) {
            [nonempty addObject:part];
        }
    }
    return [nonempty componentsJoinedByString:@" "];
}

NSString *LCUpdaterNormalizeBrowseQuery(NSString *query) {
    return LCUpdaterNormalizeBrowseSearchableField(query);
}

static BOOL LCUpdaterNormalizePreferenceIsValid(id stored) {
    return [stored isKindOfClass:[NSString class]];
}

LCUpdaterBrowseLayout LCUpdaterBrowseLayoutFromStoredValue(id stored) {
    if (![stored isKindOfClass:[NSString class]]) {
        return LCUpdaterBrowseLayoutList;
    }
    NSString *value = (NSString *)stored;
    if ([value isEqualToString:kLCUpdaterBrowseLayoutGrid3]) {
        return LCUpdaterBrowseLayoutGrid3;
    }
    if ([value isEqualToString:kLCUpdaterBrowseLayoutGrid4]) {
        return LCUpdaterBrowseLayoutGrid4;
    }
    return LCUpdaterBrowseLayoutList;
}

LCUpdaterBrowseSort LCUpdaterBrowseSortFromStoredValue(id stored) {
    if (![stored isKindOfClass:[NSString class]]) {
        return LCUpdaterBrowseSortDefault;
    }
    NSString *value = (NSString *)stored;
    if ([value isEqualToString:kLCUpdaterBrowseSortRecent]) {
        return LCUpdaterBrowseSortRecent;
    }
    if ([value isEqualToString:kLCUpdaterBrowseSortName]) {
        return LCUpdaterBrowseSortName;
    }
    return LCUpdaterBrowseSortDefault;
}

NSString *LCUpdaterBrowseLayoutStoredValue(LCUpdaterBrowseLayout layout) {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid3:
            return kLCUpdaterBrowseLayoutGrid3;
        case LCUpdaterBrowseLayoutGrid4:
            return kLCUpdaterBrowseLayoutGrid4;
        case LCUpdaterBrowseLayoutList:
        default:
            return kLCUpdaterBrowseLayoutList;
    }
}

NSString *LCUpdaterBrowseSortStoredValue(LCUpdaterBrowseSort sort) {
    switch (sort) {
        case LCUpdaterBrowseSortRecent:
            return kLCUpdaterBrowseSortRecent;
        case LCUpdaterBrowseSortName:
            return kLCUpdaterBrowseSortName;
        case LCUpdaterBrowseSortDefault:
        default:
            return kLCUpdaterBrowseSortDefault;
    }
}

NSUInteger LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayout layout) {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid3:
            return 3;
        case LCUpdaterBrowseLayoutGrid4:
            return 4;
        case LCUpdaterBrowseLayoutList:
        default:
            return 1;
    }
}

NSString *LCUpdaterBrowseEffectiveSourceKey(NSString *selectedKey,
                                            NSArray<NSString *> *availableKeys) {
    if (selectedKey.length == 0) {
        return nil;
    }
    return [availableKeys containsObject:selectedKey] ? selectedKey : nil;
}

static BOOL LCUpdaterBrowseFieldContainsQuery(NSString *field, NSString *query) {
    NSString *normalized = LCUpdaterNormalizeBrowseSearchableField(field).lowercaseString;
    return normalized.length > 0 && [normalized containsString:query];
}

BOOL LCUpdaterBrowseMatchesQuery(NSString *query,
                                 NSString *name,
                                 NSString *bundleIdentifier,
                                 NSString *sourceName,
                                 NSString *gitHubFullName) {
    NSString *normalized = LCUpdaterNormalizeBrowseQuery(query).lowercaseString;
    if (normalized.length == 0) {
        return YES;
    }
    return LCUpdaterBrowseFieldContainsQuery(name, normalized) ||
           LCUpdaterBrowseFieldContainsQuery(bundleIdentifier, normalized) ||
           LCUpdaterBrowseFieldContainsQuery(sourceName, normalized) ||
           LCUpdaterBrowseFieldContainsQuery(gitHubFullName, normalized);
}

@implementation LCUpdaterBrowseStateResolution
- (BOOL)showsContent {
    return self.state == LCUpdaterBrowsePresentationStateContent;
}
- (BOOL)showsCommonEmptyState {
    return self.state == LCUpdaterBrowsePresentationStateSelectedSourceErrorEmpty ||
        self.state == LCUpdaterBrowsePresentationStateNoSources ||
        self.state == LCUpdaterBrowsePresentationStateNoMatches ||
        self.state == LCUpdaterBrowsePresentationStateEmptySelectedSource ||
        self.state == LCUpdaterBrowsePresentationStateEmptyAllSources ||
        self.state == LCUpdaterBrowsePresentationStateLoading;
}
@end

LCUpdaterBrowseStateResolution *LCUpdaterResolveBrowseState(
    BOOL hasSnapshot,
    BOOL selectedSourceExists,
    BOOL selectedSourceFailed,
    NSUInteger selectedSourceUsableCount,
    NSUInteger sourceCount,
    NSString *query,
    NSUInteger displayedCount) {
    LCUpdaterBrowseStateResolution *resolution = [[LCUpdaterBrowseStateResolution alloc] init];
    resolution.effectiveQuery = LCUpdaterNormalizeBrowseQuery(query);
    resolution.effectiveQueryIsEmpty = resolution.effectiveQuery.length == 0;
    if (!hasSnapshot) {
        resolution.state = LCUpdaterBrowsePresentationStateLoading;
        return resolution;
    }
    if (selectedSourceExists && selectedSourceFailed && selectedSourceUsableCount == 0) {
        resolution.state = LCUpdaterBrowsePresentationStateSelectedSourceErrorEmpty;
        resolution.showsRetry = YES;
        return resolution;
    }
    if (sourceCount == 0) {
        resolution.state = LCUpdaterBrowsePresentationStateNoSources;
        return resolution;
    }
    resolution.showsTopErrorBar = selectedSourceExists && selectedSourceFailed &&
        selectedSourceUsableCount > 0;
    if (!resolution.effectiveQueryIsEmpty && displayedCount == 0) {
        resolution.state = LCUpdaterBrowsePresentationStateNoMatches;
        return resolution;
    }
    if (displayedCount == 0) {
        resolution.state = selectedSourceExists
            ? LCUpdaterBrowsePresentationStateEmptySelectedSource
            : LCUpdaterBrowsePresentationStateEmptyAllSources;
        return resolution;
    }
    resolution.state = LCUpdaterBrowsePresentationStateContent;
    return resolution;
}

LCUpdaterBrowseLayout LCUpdaterLoadBrowseLayout(id<LCUpdaterPreferenceStorage> storage) {
    id stored = [storage objectForKey:LCUpdaterBrowseLayoutDefaultsKey];
    LCUpdaterBrowseLayout layout = LCUpdaterBrowseLayoutFromStoredValue(
        LCUpdaterNormalizePreferenceIsValid(stored)
            ? LCUpdaterTypedString(stored) : nil);
    // Persist the migration for removed/unknown string values (legacy
    // "cards" -> "list") so the stored preference, config backups and
    // every later load agree instead of re-mapping on each load.
    // Wrong-type values are left untouched.
    if ([stored isKindOfClass:[NSString class]] &&
        ![stored isEqualToString:LCUpdaterBrowseLayoutStoredValue(layout)]) {
        LCUpdaterSaveBrowseLayout(storage, layout);
    }
    return layout;
}

void LCUpdaterSaveBrowseLayout(id<LCUpdaterPreferenceStorage> storage, LCUpdaterBrowseLayout layout) {
    [storage setObject:LCUpdaterBrowseLayoutStoredValue(layout)
                forKey:LCUpdaterBrowseLayoutDefaultsKey];
}

LCUpdaterBrowseSort LCUpdaterLoadBrowseSort(id<LCUpdaterPreferenceStorage> storage) {
    id stored = [storage objectForKey:LCUpdaterBrowseSortDefaultsKey];
    return LCUpdaterBrowseSortFromStoredValue(
        LCUpdaterNormalizePreferenceIsValid(stored)
            ? LCUpdaterTypedString(stored) : nil);
}

void LCUpdaterSaveBrowseSort(id<LCUpdaterPreferenceStorage> storage, LCUpdaterBrowseSort sort) {
    [storage setObject:LCUpdaterBrowseSortStoredValue(sort)
                forKey:LCUpdaterBrowseSortDefaultsKey];
}

static NSComparisonResult LCUpdaterBrowseCompareStrings(NSString *a, NSString *b) {
    return [(a ?: @"") localizedStandardCompare:(b ?: @"")];
}

NSArray *LCUpdaterBrowseSortedItems(NSArray *items,
                                    LCUpdaterBrowseSort sort,
                                    NSString *(^nameOf)(id item),
                                    NSDate *(^dateOf)(id item),
                                    NSString *(^sourceNameOf)(id item),
                                    NSString *(^bundleIdentifierOf)(id item)) {
    if (sort != LCUpdaterBrowseSortRecent && sort != LCUpdaterBrowseSortName) {
        return [items copy] ?: @[];
    }
    // Decorate-sort-undecorate: extractor blocks run once per item instead
    // of on every comparison (this runs on each search keystroke, pill
    // tap, and sort switch over potentially 10k+ entries). The original
    // index is the final tie-break so fully-tied items keep input order,
    // matching the stable result of the previous comparator sort.
    NSMutableArray<NSDictionary *> *decorated = [NSMutableArray arrayWithCapacity:items.count];
    NSUInteger index = 0;
    for (id item in items) {
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithCapacity:6];
        entry[@"item"] = item;
        entry[@"index"] = @(index++);
        NSString *name = nameOf ? nameOf(item) : nil;
        if (name) {
            entry[@"name"] = name;
        }
        if (sort == LCUpdaterBrowseSortRecent) {
            NSDate *date = dateOf ? dateOf(item) : nil;
            if (date) {
                entry[@"date"] = date;
            }
        }
        NSString *sourceName = sourceNameOf ? sourceNameOf(item) : nil;
        if (sourceName) {
            entry[@"source"] = sourceName;
        }
        NSString *bundleIdentifier = bundleIdentifierOf ? bundleIdentifierOf(item) : nil;
        if (bundleIdentifier) {
            entry[@"bundle"] = bundleIdentifier;
        }
        [decorated addObject:entry];
    }
    [decorated sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        if (sort == LCUpdaterBrowseSortRecent) {
            NSDate *dateA = a[@"date"];
            NSDate *dateB = b[@"date"];
            if (dateA && dateB) {
                NSComparisonResult byDate = [dateB compare:dateA];
                if (byDate != NSOrderedSame) {
                    return byDate;
                }
            } else if (dateA) {
                return NSOrderedAscending; // dated before undated
            } else if (dateB) {
                return NSOrderedDescending;
            }
        }
        NSComparisonResult byName = LCUpdaterBrowseCompareStrings(a[@"name"], b[@"name"]);
        if (byName != NSOrderedSame) {
            return byName;
        }
        NSComparisonResult bySource = LCUpdaterBrowseCompareStrings(a[@"source"], b[@"source"]);
        if (bySource != NSOrderedSame) {
            return bySource;
        }
        NSComparisonResult byBundle = LCUpdaterBrowseCompareStrings(a[@"bundle"], b[@"bundle"]);
        if (byBundle != NSOrderedSame) {
            return byBundle;
        }
        return [a[@"index"] compare:b[@"index"]];
    }];
    NSMutableArray *sorted = [NSMutableArray arrayWithCapacity:decorated.count];
    for (NSDictionary *entry in decorated) {
        [sorted addObject:entry[@"item"]];
    }
    return sorted;
}

BOOL LCUpdaterSnapshotApplyShouldDedupe(
    BOOL wasProvisional,
    BOOL provisional,
    NSString *signature,
    NSString *lastSignature) {
    return !wasProvisional && !provisional &&
        signature.length > 0 &&
        [signature isEqualToString:lastSignature];
}

BOOL LCUpdaterRefreshResultSettled(
    BOOL isLatestPublished,
    BOOL refreshInFlight,
    NSUInteger snapshotGeneration,
    NSUInteger currentGeneration) {
    return isLatestPublished && !refreshInFlight &&
        snapshotGeneration == currentGeneration;
}

BOOL LCUpdaterSourcesEmptyStateIsLoading(
    BOOL hasSnapshot,
    BOOL provisional,
    BOOL snapshotStale,
    NSUInteger configuredCount,
    NSUInteger shownCount) {
    return shownCount == 0 && configuredCount > 0 &&
        (!hasSnapshot || provisional || snapshotStale);
}

BOOL LCUpdaterGitHubRateLimitPausesCoreChecks(
    BOOL searchEndpoint) {
    return !searchEndpoint;
}
