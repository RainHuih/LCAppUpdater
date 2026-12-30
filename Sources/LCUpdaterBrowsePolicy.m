// LCAppUpdater — pure browse-page layout/sort/filter policy (1.5.20).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterBrowsePolicy.h"

NSString * const LCUpdaterBrowseLayoutDefaultsKey = @"LCAppUpdaterBrowseLayoutV3";
NSString * const LCUpdaterInstalledLayoutDefaultsKey = @"LCAppUpdaterInstalledLayoutV3";
NSString * const LCUpdaterBrowseSortDefaultsKey = @"LCAppUpdaterBrowseSort";

static NSString * const kLCUpdaterBrowseLayoutList = @"list";
// Stored as "grid4" for compatibility with older versions and
// synced prefs; legacy "grid3" migrates to Grid on read.
static NSString * const kLCUpdaterBrowseLayoutGrid3Legacy = @"grid3";
static NSString * const kLCUpdaterBrowseLayoutGrid = @"grid4";
static NSString * const kLCUpdaterBrowseSortDefault = @"default";
static NSString * const kLCUpdaterBrowseSortRecent = @"recent";
static NSString * const kLCUpdaterBrowseSortName = @"name";

NSString *LCUpdaterNormalizeBrowseSearchableField(NSString *field) {
    if (![field isKindOfClass:[NSString class]] || field.length == 0) {
        return @"";
    }
    // Fast path: most searchable fields (names, bundle IDs,
    // repo names) are already normalized — no edge whitespace,
    // no whitespace run, no non-space whitespace. Returning the
    // field itself skips the split/filter/join allocations this
    // ran per field per entry per keystroke on large lists.
    NSCharacterSet *whitespace =
        [NSCharacterSet whitespaceAndNewlineCharacterSet];
    BOOL previousWasSpace = YES; // leading whitespace fails here
    BOOL alreadyNormalized = YES;
    for (NSUInteger i = 0; i < field.length; i++) {
        unichar c = [field characterAtIndex:i];
        if ([whitespace characterIsMember:c]) {
            if (c != ' ' || previousWasSpace) {
                alreadyNormalized = NO;
                break;
            }
            previousWasSpace = YES;
        } else {
            previousWasSpace = NO;
        }
    }
    if (alreadyNormalized && !previousWasSpace) {
        return field;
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
    // v3 prototype: Discover defaults to the 4-column grid.
    // Only an explicit stored "list" (chosen after the V3
    // key migration) selects the list; missing/unknown
    // values, including pre-v3 stored choices under the
    // old key, resolve to Grid.
    if ([stored isKindOfClass:[NSString class]] &&
        [(NSString *)stored
            isEqualToString:kLCUpdaterBrowseLayoutList]) {
        return LCUpdaterBrowseLayoutList;
    }
    return LCUpdaterBrowseLayoutGrid;
}

LCUpdaterBrowseSort LCUpdaterBrowseSortFromStoredValue(id stored) {
    // Recently Updated is the default only when no sort was
    // chosen: a missing, non-string, or unknown stored value
    // (including a backup/sync restore that carried no sort)
    // maps to Recent, while each explicit stored value —
    // "default" included — is respected as the user's choice.
    if (![stored isKindOfClass:[NSString class]]) {
        return LCUpdaterBrowseSortRecent;
    }
    NSString *value = (NSString *)stored;
    if ([value isEqualToString:kLCUpdaterBrowseSortDefault]) {
        return LCUpdaterBrowseSortDefault;
    }
    if ([value isEqualToString:kLCUpdaterBrowseSortName]) {
        return LCUpdaterBrowseSortName;
    }
    // "recent" and anything unrecognised.
    return LCUpdaterBrowseSortRecent;
}

NSString *LCUpdaterBrowseLayoutStoredValue(LCUpdaterBrowseLayout layout) {
    switch (layout) {
        case LCUpdaterBrowseLayoutGrid:
            return kLCUpdaterBrowseLayoutGrid;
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
        case LCUpdaterBrowseLayoutGrid:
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
    // Case-insensitive search on the normalized field instead
    // of allocating a lowercase copy per field per entry per
    // keystroke (8000-app lists x 4 fields).
    NSString *normalized = LCUpdaterNormalizeBrowseSearchableField(field);
    return normalized.length > 0 &&
        [normalized rangeOfString:query
                          options:NSCaseInsensitiveSearch].location !=
            NSNotFound;
}

BOOL LCUpdaterBrowseMatchesNormalizedQuery(NSString *normalized,
                                           NSString *name,
                                           NSString *bundleIdentifier,
                                           NSString *sourceName,
                                           NSString *gitHubFullName) {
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

LCUpdaterBrowseLayout LCUpdaterInstalledLayoutFromStoredValue(id stored) {
    if ([stored isKindOfClass:[NSString class]] &&
        [(NSString *)stored
            isEqualToString:kLCUpdaterBrowseLayoutGrid]) {
        return LCUpdaterBrowseLayoutGrid;
    }
    return LCUpdaterBrowseLayoutList;
}

LCUpdaterBrowseLayout LCUpdaterLoadInstalledLayout(id<LCUpdaterPreferenceStorage> storage) {
    id stored = [storage objectForKey:LCUpdaterInstalledLayoutDefaultsKey];
    return LCUpdaterInstalledLayoutFromStoredValue(
        LCUpdaterNormalizePreferenceIsValid(stored)
            ? LCUpdaterTypedString(stored) : nil);
}

void LCUpdaterSaveInstalledLayout(id<LCUpdaterPreferenceStorage> storage, LCUpdaterBrowseLayout layout) {
    [storage setObject:LCUpdaterBrowseLayoutStoredValue(layout)
                forKey:LCUpdaterInstalledLayoutDefaultsKey];
}

LCUpdaterBrowseSort LCUpdaterLoadBrowseSort(id<LCUpdaterPreferenceStorage> storage) {
    // No write-back migration (unlike the removed Cards layout):
    // writing the resolved Recent here would turn "never chose"
    // into an explicit choice that config backup / cloud sync
    // then propagate, and must never overwrite an explicit
    // "default". The key is written only by an explicit
    // selection (LCUpdaterSaveBrowseSort).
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
    // Decorate-sort-undecorate with parallel arrays (no
    // per-item dictionary): extractor blocks run once per
    // item instead of on every comparison (this runs on
    // each search keystroke, pill tap, and sort switch
    // over potentially 10k+ entries). Nil fields are
    // stored as @"" / NSNull, which compare exactly like
    // the nil the dictionary version passed through. The
    // original index is the final tie-break so fully-tied
    // items keep input order, matching the stable result
    // of the previous comparator sort.
    NSUInteger count = items.count;
    NSMutableArray<NSString *> *names =
        [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSString *> *sources =
        [NSMutableArray arrayWithCapacity:count];
    NSMutableArray<NSString *> *bundles =
        [NSMutableArray arrayWithCapacity:count];
    // Dates only participate in Recent; Name skips the
    // extractor and the array entirely.
    NSMutableArray *dates = sort == LCUpdaterBrowseSortRecent
        ? [NSMutableArray arrayWithCapacity:count] : nil;
    NSMutableArray<NSNumber *> *order =
        [NSMutableArray arrayWithCapacity:count];
    NSUInteger index = 0;
    for (id item in items) {
        [names addObject:(nameOf ? nameOf(item) : nil) ?: @""];
        if (dates) {
            [dates addObject:(dateOf ? dateOf(item) : nil)
                ?: [NSNull null]];
        }
        [sources addObject:
            (sourceNameOf ? sourceNameOf(item) : nil) ?: @""];
        [bundles addObject:
            (bundleIdentifierOf ? bundleIdentifierOf(item) : nil)
                ?: @""];
        [order addObject:@(index++)];
    }
    [order sortUsingComparator:
        ^NSComparisonResult(NSNumber *a, NSNumber *b) {
        NSUInteger ia = a.unsignedIntegerValue;
        NSUInteger ib = b.unsignedIntegerValue;
        if (dates) {
            id dateA = dates[ia];
            id dateB = dates[ib];
            BOOL datedA = dateA != [NSNull null];
            BOOL datedB = dateB != [NSNull null];
            if (datedA && datedB) {
                NSComparisonResult byDate =
                    [(NSDate *)dateB compare:(NSDate *)dateA];
                if (byDate != NSOrderedSame) {
                    return byDate;
                }
            } else if (datedA) {
                return NSOrderedAscending; // dated before undated
            } else if (datedB) {
                return NSOrderedDescending;
            }
        }
        NSComparisonResult byName =
            LCUpdaterBrowseCompareStrings(names[ia], names[ib]);
        if (byName != NSOrderedSame) {
            return byName;
        }
        NSComparisonResult bySource =
            LCUpdaterBrowseCompareStrings(sources[ia], sources[ib]);
        if (bySource != NSOrderedSame) {
            return bySource;
        }
        NSComparisonResult byBundle =
            LCUpdaterBrowseCompareStrings(bundles[ia], bundles[ib]);
        if (byBundle != NSOrderedSame) {
            return byBundle;
        }
        return ia < ib ? NSOrderedAscending
            : (ia > ib ? NSOrderedDescending : NSOrderedSame);
    }];
    NSMutableArray *sorted = [NSMutableArray arrayWithCapacity:count];
    for (NSNumber *position in order) {
        [sorted addObject:items[position.unsignedIntegerValue]];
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

BOOL LCUpdaterRefreshSettledShouldRejoin(
    BOOL settled, NSUInteger attemptsLeft,
    NSTimeInterval elapsed) {
    return !settled && attemptsLeft > 0 && elapsed < 60;
}

NSTimeInterval LCUpdaterManualRefreshWatchdogRearmDelay(
    NSTimeInterval elapsed, BOOL serviceBusy,
    BOOL graceRechecked) {
    if (elapsed < 90 && serviceBusy) {
        return MIN(30.0, 90 - elapsed);
    }
    if (elapsed < 90 && !graceRechecked) {
        return MIN(2.0, 90 - elapsed);
    }
    return -1;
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
