// LCAppUpdater — macOS tests for browse-page layout/sort/filter policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterBrowsePolicy.h"

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// Search matching for one browse entry, same semantics as the historical
/// browse search: the query is trimmed and lowercased, an empty query
/// matches everything, otherwise any of name / bundle ID / source name /
/// GitHub full name containing the query (case-insensitive) matches.
static BOOL LCUpdaterBrowseMatchesQuery(NSString *query,
                                 NSString *name,
                                 NSString *bundleIdentifier,
                                 NSString *sourceName,
                                 NSString *gitHubFullName) {
    return LCUpdaterBrowseMatchesNormalizedQuery(
        LCUpdaterNormalizeBrowseQuery(query).lowercaseString,
        name, bundleIdentifier, sourceName, gitHubFullName);
}

@interface LCBrowseMemoryStorage : NSObject <LCUpdaterPreferenceStorage>
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *values;
@end

@implementation LCBrowseMemoryStorage
- (instancetype)init {
    self = [super init];
    if (self) {
        _values = [NSMutableDictionary dictionary];
    }
    return self;
}
- (id)objectForKey:(NSString *)key {
    return self.values[key];
}
- (void)setObject:(id)value forKey:(NSString *)key {
    if (value) {
        self.values[key] = value;
    } else {
        [self.values removeObjectForKey:key];
    }
}
- (void)removeObjectForKey:(NSString *)key {
    [self.values removeObjectForKey:key];
}
@end

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCCheck(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

int main(void) {
    int failures = 0;

    // Stored-value parsing and round-trips.
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(nil) == LCUpdaterBrowseLayoutGrid,
                        @"missing layout defaults to grid");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@"grid3") == LCUpdaterBrowseLayoutGrid,
                        @"grid3 layout is accepted");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@"grid4") == LCUpdaterBrowseLayoutGrid,
                        @"grid4 layout is accepted");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@"cards") == LCUpdaterBrowseLayoutGrid,
                        @"legacy cards layout migrates to grid");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@"unknown") == LCUpdaterBrowseLayoutGrid,
                        @"unknown layout falls back to grid");
    failures += LCCheck(LCUpdaterBrowseLayoutFromStoredValue(@(2)) == LCUpdaterBrowseLayoutGrid,
                        @"non-string layout falls back to grid");
    // Updates page: own key, List default (inbox hero must
    // not be swallowed by Discover's grid default); only an
    // explicit grid4 selects grid.
    failures += LCCheck(LCUpdaterInstalledLayoutFromStoredValue(nil) == LCUpdaterBrowseLayoutList,
                        @"installed missing layout defaults to list");
    failures += LCCheck(LCUpdaterInstalledLayoutFromStoredValue(@"list") == LCUpdaterBrowseLayoutList,
                        @"installed list layout is accepted");
    failures += LCCheck(LCUpdaterInstalledLayoutFromStoredValue(@"grid4") == LCUpdaterBrowseLayoutGrid,
                        @"installed explicit grid4 selects grid");
    failures += LCCheck(LCUpdaterInstalledLayoutFromStoredValue(@"grid3") == LCUpdaterBrowseLayoutList &&
                        LCUpdaterInstalledLayoutFromStoredValue(@"unknown") == LCUpdaterBrowseLayoutList &&
                        LCUpdaterInstalledLayoutFromStoredValue(@(2)) == LCUpdaterBrowseLayoutList,
                        @"installed unknown layout falls back to list");
    failures += LCCheck(![LCUpdaterInstalledLayoutDefaultsKey
                            isEqualToString:LCUpdaterBrowseLayoutDefaultsKey],
                        @"installed layout key is separate from browse");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(nil) == LCUpdaterBrowseSortRecent,
                        @"missing sort defaults to recently updated");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(@"default") == LCUpdaterBrowseSortDefault,
                        @"explicit default sort stays default order");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(@"recent") == LCUpdaterBrowseSortRecent,
                        @"recent sort is accepted");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(@"name") == LCUpdaterBrowseSortName,
                        @"name sort is accepted");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(@"unknown") == LCUpdaterBrowseSortRecent,
                        @"unknown sort falls back to recently updated");
    failures += LCCheck(LCUpdaterBrowseSortFromStoredValue(@(2)) == LCUpdaterBrowseSortRecent &&
                        LCUpdaterBrowseSortFromStoredValue([NSNull null]) == LCUpdaterBrowseSortRecent,
                        @"non-string sort falls back to recently updated");

    NSArray<NSNumber *> *layouts = @[@(LCUpdaterBrowseLayoutList),
                                     @(LCUpdaterBrowseLayoutGrid)];
    BOOL layoutRoundTrip = YES;
    for (NSNumber *value in layouts) {
        LCUpdaterBrowseLayout layout = (LCUpdaterBrowseLayout)value.integerValue;
        if (LCUpdaterBrowseLayoutFromStoredValue(LCUpdaterBrowseLayoutStoredValue(layout)) != layout) {
            layoutRoundTrip = NO;
        }
    }
    failures += LCCheck(layoutRoundTrip, @"layout stored values round-trip");
    failures += LCCheck([LCUpdaterBrowseLayoutStoredValue((LCUpdaterBrowseLayout)99)
                            isEqualToString:@"list"],
                        @"unknown layout enum normalizes to list");

    NSArray<NSNumber *> *sorts = @[@(LCUpdaterBrowseSortDefault), @(LCUpdaterBrowseSortRecent),
                                   @(LCUpdaterBrowseSortName)];
    BOOL sortRoundTrip = YES;
    for (NSNumber *value in sorts) {
        LCUpdaterBrowseSort sort = (LCUpdaterBrowseSort)value.integerValue;
        if (LCUpdaterBrowseSortFromStoredValue(LCUpdaterBrowseSortStoredValue(sort)) != sort) {
            sortRoundTrip = NO;
        }
    }
    failures += LCCheck(sortRoundTrip, @"sort stored values round-trip");
    failures += LCCheck([LCUpdaterBrowseSortStoredValue((LCUpdaterBrowseSort)99)
                            isEqualToString:@"default"],
                        @"unknown sort enum normalizes to default");

    // Persistence round-trip through injected storage (never host defaults).
    LCBrowseMemoryStorage *storage = [[LCBrowseMemoryStorage alloc] init];
    LCUpdaterSaveBrowseLayout(storage, LCUpdaterBrowseLayoutGrid);
    LCUpdaterSaveBrowseSort(storage, LCUpdaterBrowseSortRecent);
    failures += LCCheck(LCUpdaterLoadBrowseLayout(storage) == LCUpdaterBrowseLayoutGrid,
                        @"layout persists through injected storage");
    failures += LCCheck(LCUpdaterLoadBrowseSort(storage) == LCUpdaterBrowseSortRecent,
                        @"sort persists through injected storage");
    failures += LCCheck([storage.values[LCUpdaterBrowseLayoutDefaultsKey] isEqualToString:@"grid4"] &&
                        [storage.values[LCUpdaterBrowseSortDefaultsKey] isEqualToString:@"recent"],
                        @"stored values use canonical strings");
    [storage removeObjectForKey:LCUpdaterBrowseLayoutDefaultsKey];
    [storage removeObjectForKey:LCUpdaterBrowseSortDefaultsKey];
    failures += LCCheck(LCUpdaterLoadBrowseLayout(storage) == LCUpdaterBrowseLayoutGrid &&
                        LCUpdaterLoadBrowseSort(storage) == LCUpdaterBrowseSortRecent,
                        @"removed preference keys fall back to grid and recently updated");
    // Loading never writes the sort back: an absent key (never
    // chose, or a backup/sync restore carrying no sort) stays
    // absent instead of becoming an explicit choice.
    failures += LCCheck(storage.values[LCUpdaterBrowseSortDefaultsKey] == nil,
                        @"missing sort loads as recent without writing back");
    // An explicit Default Order choice is respected and untouched.
    LCUpdaterSaveBrowseSort(storage, LCUpdaterBrowseSortDefault);
    failures += LCCheck(LCUpdaterLoadBrowseSort(storage) == LCUpdaterBrowseSortDefault &&
                        [storage.values[LCUpdaterBrowseSortDefaultsKey]
                            isEqualToString:@"default"],
                        @"explicitly saved default sort stays default order");
    storage.values[LCUpdaterBrowseSortDefaultsKey] = @"not-a-sort";
    failures += LCCheck(LCUpdaterLoadBrowseSort(storage) == LCUpdaterBrowseSortRecent &&
                        [storage.values[LCUpdaterBrowseSortDefaultsKey]
                            isEqualToString:@"not-a-sort"],
                        @"invalid sort loads as recent without overwriting storage");
    storage.values[LCUpdaterBrowseLayoutDefaultsKey] = @(1);
    storage.values[LCUpdaterBrowseSortDefaultsKey] = @NO;
    failures += LCCheck(LCUpdaterLoadBrowseLayout(storage) == LCUpdaterBrowseLayoutGrid &&
                        LCUpdaterLoadBrowseSort(storage) == LCUpdaterBrowseSortRecent,
                        @"wrong-type and false stored preferences fall back safely");
    storage.values[LCUpdaterBrowseLayoutDefaultsKey] = @"not-a-layout";
    storage.values[LCUpdaterBrowseSortDefaultsKey] = [NSNull null];
    failures += LCCheck(LCUpdaterLoadBrowseLayout(storage) == LCUpdaterBrowseLayoutGrid &&
                        LCUpdaterLoadBrowseSort(storage) == LCUpdaterBrowseSortRecent,
                        @"unknown and null stored preferences fall back safely");
    storage.values[LCUpdaterBrowseLayoutDefaultsKey] = @"cards";
    failures += LCCheck(LCUpdaterLoadBrowseLayout(storage) == LCUpdaterBrowseLayoutGrid,
                        @"saved cards preference loads as grid");
    failures += LCCheck([storage.values[LCUpdaterBrowseLayoutDefaultsKey]
                            isEqualToString:@"grid4"],
                        @"saved cards preference migrates to stored grid");
    failures += LCCheck(LCUpdaterLoadBrowseLayout(nil) == LCUpdaterBrowseLayoutGrid &&
                        LCUpdaterLoadBrowseSort(nil) == LCUpdaterBrowseSortRecent,
                        @"nil storage falls back without touching host defaults");
    failures += LCCheck([LCUpdaterBrowseLayoutDefaultsKey isEqualToString:@"LCAppUpdaterBrowseLayoutV3"] &&
                        [LCUpdaterBrowseSortDefaultsKey isEqualToString:@"LCAppUpdaterBrowseSort"],
                        @"storage keys are stable for config backup");

    // A07 typed helpers: wrong class -> nil, right class passes.
    failures += LCCheck(
        LCUpdaterTypedString(@"x") != nil &&
        LCUpdaterTypedString(@1) == nil &&
        LCUpdaterTypedNumber(@1) != nil &&
        LCUpdaterTypedNumber(@"1") == nil &&
        LCUpdaterTypedArray(@[]) != nil &&
        LCUpdaterTypedArray(@{}) == nil &&
        LCUpdaterTypedDictionary(@{}) != nil &&
        LCUpdaterTypedDictionary(@[]) == nil &&
        LCUpdaterTypedDate([NSDate date]) != nil &&
        LCUpdaterTypedDate(@0) == nil &&
        LCUpdaterTypedString([storage objectForKey:LCUpdaterBrowseLayoutDefaultsKey]) != nil &&
        LCUpdaterTypedNumber([storage objectForKey:LCUpdaterBrowseLayoutDefaultsKey]) == nil,
        @"A07 typed storage helpers reject wrong classes");

    // Column counts.
    failures += LCCheck(LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayoutList) == 1 &&
                        LCUpdaterBrowseColumnCount(LCUpdaterBrowseLayoutGrid) == 4,
                        @"column counts per layout");

    // Pill selection resolution.
    failures += LCCheck(LCUpdaterBrowseEffectiveSourceKey(nil, @[@"a", @"b"]) == nil,
                        @"no selection means all sources");
    failures += LCCheck([LCUpdaterBrowseEffectiveSourceKey(@"b", @[@"a", @"b"]) isEqualToString:@"b"],
                        @"existing selection is kept");
    failures += LCCheck(LCUpdaterBrowseEffectiveSourceKey(@"gone", @[@"a", @"b"]) == nil,
                        @"removed source falls back to all sources");
    failures += LCCheck(LCUpdaterBrowseEffectiveSourceKey(@"a", @[]) == nil,
                        @"selection with no sources falls back to all");
    failures += LCCheck(LCUpdaterBrowseEffectiveSourceKey(@"", @[@"a"]) == nil,
                        @"empty selection means all sources");

    // Search matching.
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"", @"WeChat", @"com.tencent.xin", @"Src", nil),
                        @"empty query matches everything");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"  ", @"WeChat", nil, nil, nil),
                        @"whitespace query matches everything");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(nil, @"WeChat", nil, nil, nil),
                        @"nil query matches everything");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"wechat", @"WeChat", nil, nil, nil),
                        @"name match is case-insensitive");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"TENCENT", @"WeChat", @"com.tencent.xin", nil, nil),
                        @"bundle ID match is case-insensitive");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"mysource", @"App", @"com.a", @"MySource", nil),
                        @"source name matches");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"owner/repo", @"App", nil, nil, @"owner/repo"),
                        @"GitHub full name matches");
    failures += LCCheck(!LCUpdaterBrowseMatchesQuery(@"zzz", @"WeChat", @"com.tencent.xin", @"Src", @"o/r"),
                        @"non-matching query is rejected");
    failures += LCCheck(!LCUpdaterBrowseMatchesQuery(@"app", nil, nil, nil, nil),
                        @"all-nil fields do not match a real query");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"WECHAT", @"WeChat", nil, nil, nil) &&
                        LCUpdaterBrowseMatchesQuery(@"my source", nil, nil, @"My\tSource", nil) &&
                        !LCUpdaterBrowseMatchesQuery(@"wechats", @"WeChat", nil, nil, nil),
                        @"case-insensitive field search keeps whitespace rule");

    failures += LCCheck([LCUpdaterNormalizeBrowseQuery(@" \t\n ") isEqualToString:@""] &&
                        [LCUpdaterNormalizeBrowseQuery(@"  My \t  Feed\n") isEqualToString:@"My Feed"] &&
                        [LCUpdaterNormalizeBrowseQuery(nil) isEqualToString:@""],
                        @"query normalization trims edges and collapses internal whitespace");
    failures += LCCheck([LCUpdaterNormalizeBrowseSearchableField(@"Community \t  Alpha")
                            isEqualToString:@"Community Alpha"] &&
                        LCUpdaterBrowseMatchesQuery(@"community alpha", nil, nil,
                                                    @"Community\nAlpha", nil),
                        @"searchable fields use the same whitespace rule");
    failures += LCCheck(LCUpdaterBrowseMatchesQuery(@"   \n\t", @"App", nil, nil, nil),
                        @"whitespace-only normalized query matches all entries");
    // Pre-normalized query variant: identical semantics, query
    // normalized once by the list-filtering caller.
    NSString *normalizedQuery =
        LCUpdaterNormalizeBrowseQuery(@"  Community   ALPHA ").lowercaseString;
    failures += LCCheck(
        LCUpdaterBrowseMatchesNormalizedQuery(normalizedQuery, nil, nil,
                                              @"Community\nAlpha", nil) &&
        !LCUpdaterBrowseMatchesNormalizedQuery(normalizedQuery, @"Beta",
                                               @"com.beta", @"Src", @"o/r") &&
        LCUpdaterBrowseMatchesNormalizedQuery(@"", @"Beta", nil, nil, nil) &&
        LCUpdaterBrowseMatchesNormalizedQuery(nil, @"Beta", nil, nil, nil),
        @"pre-normalized query matches like the per-entry variant");
    // Already-normalized fields pass through unchanged; messy
    // fields still collapse (fast path must not change results).
    failures += LCCheck(
        [LCUpdaterNormalizeBrowseSearchableField(@"Already Clean Name")
            isEqualToString:@"Already Clean Name"] &&
        [LCUpdaterNormalizeBrowseSearchableField(@"com.example.app")
            isEqualToString:@"com.example.app"] &&
        [LCUpdaterNormalizeBrowseSearchableField(@"  lead  trail  ")
            isEqualToString:@"lead trail"] &&
        [LCUpdaterNormalizeBrowseSearchableField(@"a\u00a0b")
            isEqualToString:@"a b"],
        @"normalize fast path preserves normalized fields only");

    // Ordered browse state table used by all layouts.
    LCUpdaterBrowseStateResolution *loading =
        LCUpdaterResolveBrowseState(NO, YES, YES, 0, 1, @"query", 0);
    failures += LCCheck(loading.state == LCUpdaterBrowsePresentationStateLoading &&
                        !loading.showsTopErrorBar && !loading.showsRetry &&
                        !loading.showsContent && loading.showsCommonEmptyState,
                        @"initial loading precedes error and query states");
    LCUpdaterBrowseStateResolution *selectedError =
        LCUpdaterResolveBrowseState(YES, YES, YES, 0, 2, @"real query", 0);
    failures += LCCheck(selectedError.state ==
                            LCUpdaterBrowsePresentationStateSelectedSourceErrorEmpty &&
                        selectedError.showsRetry && !selectedError.showsTopErrorBar &&
                        selectedError.showsCommonEmptyState,
                        @"selected-source error with no usable entries outranks no matches");
    LCUpdaterBrowseStateResolution *noSources =
        LCUpdaterResolveBrowseState(YES, NO, NO, 0, 0, @"", 0);
    failures += LCCheck(noSources.state == LCUpdaterBrowsePresentationStateNoSources &&
                        !noSources.showsRetry,
                        @"no sources precedes empty-query empty state");
    LCUpdaterBrowseStateResolution *noMatches =
        LCUpdaterResolveBrowseState(YES, NO, NO, 0, 2, @"  \tmissing  q ",
                                    0);
    failures += LCCheck(noMatches.state == LCUpdaterBrowsePresentationStateNoMatches &&
                        [noMatches.effectiveQuery isEqualToString:@"missing q"] &&
                        !noMatches.effectiveQueryIsEmpty && !noMatches.showsRetry,
                        @"effective nonempty query with no entries yields no matches");
    LCUpdaterBrowseStateResolution *whitespaceEmpty =
        LCUpdaterResolveBrowseState(YES, YES, NO, 0, 2, @" \t\n ", 0);
    failures += LCCheck(whitespaceEmpty.state ==
                            LCUpdaterBrowsePresentationStateEmptySelectedSource &&
                        whitespaceEmpty.effectiveQueryIsEmpty &&
                        !whitespaceEmpty.showsRetry,
                        @"whitespace-only query with a healthy empty selected source is not no-match");
    LCUpdaterBrowseStateResolution *allEmpty =
        LCUpdaterResolveBrowseState(YES, NO, NO, 0, 2, @"\n", 0);
    failures += LCCheck(allEmpty.state ==
                            LCUpdaterBrowsePresentationStateEmptyAllSources &&
                        allEmpty.effectiveQueryIsEmpty,
                        @"whitespace-only query with no entries in all sources is all-empty");
    LCUpdaterBrowseStateResolution *partialError =
        LCUpdaterResolveBrowseState(YES, YES, YES, 2, 2, @"real", 1);
    failures += LCCheck(partialError.state == LCUpdaterBrowsePresentationStateContent &&
                        partialError.showsTopErrorBar && !partialError.showsRetry &&
                        partialError.showsContent,
                        @"selected-source partial error keeps content and compact error bar");
    LCUpdaterBrowseStateResolution *partialErrorNoMatches =
        LCUpdaterResolveBrowseState(YES, YES, YES, 2, 2, @"real", 0);
    failures += LCCheck(partialErrorNoMatches.state ==
                            LCUpdaterBrowsePresentationStateNoMatches &&
                        partialErrorNoMatches.showsTopErrorBar &&
                        !partialErrorNoMatches.showsRetry,
                        @"partial source error remains a nonactionable bar with no matches");
    LCUpdaterBrowseStateResolution *content =
        LCUpdaterResolveBrowseState(YES, YES, NO, 1, 2, @"   ", 1);
    failures += LCCheck(content.state == LCUpdaterBrowsePresentationStateContent &&
                        content.effectiveQueryIsEmpty && content.showsContent &&
                        !content.showsCommonEmptyState,
                        @"whitespace query with entries shows content");

    // Sorting. Items are dictionaries: name, date (optional), source, bundle.
    NSDate *jan = [NSDate dateWithTimeIntervalSince1970:1704067200]; // 2024-01-01
    NSDate *jun = [NSDate dateWithTimeIntervalSince1970:1717200000]; // 2024-06-01
    NSArray<NSDictionary *> *items = @[
        @{@"name": @"Beta", @"date": jan, @"source": @"S1", @"bundle": @"com.beta"},
        @{@"name": @"Alpine", @"date": jun, @"source": @"S2", @"bundle": @"com.alpine"},
        @{@"name": @"Gamma", @"source": @"S1", @"bundle": @"com.gamma"},
        @{@"name": @"Delta", @"date": jun, @"source": @"S1", @"bundle": @"com.delta"},
        @{@"name": @"Alpha", @"date": jun, @"source": @"S1", @"bundle": @"com.alpha2"},
    ];
    NSString *(^nameOf)(id) = ^NSString *(NSDictionary *item) { return item[@"name"]; };
    NSDate *(^dateOf)(id) = ^NSDate *(NSDictionary *item) { return item[@"date"]; };
    NSString *(^sourceOf)(id) = ^NSString *(NSDictionary *item) { return item[@"source"]; };
    NSString *(^bundleOf)(id) = ^NSString *(NSDictionary *item) { return item[@"bundle"]; };

    NSArray *byDefault = LCUpdaterBrowseSortedItems(items, LCUpdaterBrowseSortDefault,
                                                    nameOf, dateOf, sourceOf, bundleOf);
    failures += LCCheck([byDefault isEqualToArray:items],
                        @"default sort preserves input order");

    NSArray<NSDictionary *> *byRecent = LCUpdaterBrowseSortedItems(items, LCUpdaterBrowseSortRecent,
                                                                   nameOf, dateOf, sourceOf, bundleOf);
    // June entries first (name tie-break: Alpha, Alpine, Delta),
    // then January, undated last.
    NSArray<NSString *> *recentNames = [byRecent valueForKey:@"name"];
    failures += LCCheck([recentNames isEqualToArray:@[@"Alpha", @"Alpine", @"Delta", @"Beta", @"Gamma"]],
                        @"recent sort is newest first, undated last, name tie-break");

    NSArray<NSDictionary *> *byName = LCUpdaterBrowseSortedItems(items, LCUpdaterBrowseSortName,
                                                                 nameOf, dateOf, sourceOf, bundleOf);
    NSArray<NSString *> *nameOrder = [byName valueForKey:@"name"];
    failures += LCCheck([nameOrder isEqualToArray:@[@"Alpha", @"Alpine", @"Beta", @"Delta", @"Gamma"]],
                        @"name sort is A-Z with source tie-break");

    failures += LCCheck(LCUpdaterBrowseSortedItems(@[], LCUpdaterBrowseSortRecent,
                                                   nameOf, dateOf, sourceOf, bundleOf).count == 0,
                        @"sorting an empty list is empty");
    failures += LCCheck(LCUpdaterBrowseSortedItems(items, (LCUpdaterBrowseSort)99,
                                                   nameOf, dateOf, sourceOf, bundleOf).count == items.count,
                        @"unknown sort behaves like default");

    // Ordering semantics pinned for the decorate-sort-undecorate rewrite:
    // localized standard compare is numeric-aware, tie-breaks run
    // name -> source -> bundle, and fully-tied items keep input order.
    NSArray<NSDictionary *> *numeric = @[
        @{@"name": @"App 10", @"source": @"S", @"bundle": @"com.a10"},
        @{@"name": @"App 2", @"source": @"S", @"bundle": @"com.a2"},
        @{@"name": @"App 1", @"source": @"S", @"bundle": @"com.a1"},
    ];
    NSArray<NSString *> *numericOrder =
        [LCUpdaterBrowseSortedItems(numeric, LCUpdaterBrowseSortName,
                                    nameOf, dateOf, sourceOf, bundleOf) valueForKey:@"name"];
    failures += LCCheck([numericOrder isEqualToArray:@[@"App 1", @"App 2", @"App 10"]],
                        @"name sort uses numeric-aware localized ordering");

    NSArray<NSDictionary *> *tied = @[
        @{@"name": @"Same", @"date": jun, @"source": @"B", @"bundle": @"com.same"},
        @{@"name": @"Same", @"date": jun, @"source": @"A", @"bundle": @"com.same2"},
        @{@"name": @"Same", @"date": jun, @"source": @"A", @"bundle": @"com.same1"},
    ];
    NSArray<NSString *> *tiedBundles =
        [LCUpdaterBrowseSortedItems(tied, LCUpdaterBrowseSortName,
                                    nameOf, dateOf, sourceOf, bundleOf) valueForKey:@"bundle"];
    failures += LCCheck([tiedBundles isEqualToArray:@[@"com.same1", @"com.same2", @"com.same"]],
                        @"name ties break by source, then bundle ID");

    NSArray<NSDictionary *> *identical = @[
        @{@"name": @"Twin", @"date": jun, @"source": @"S", @"bundle": @"com.twin", @"tag": @1},
        @{@"name": @"Twin", @"date": jun, @"source": @"S", @"bundle": @"com.twin", @"tag": @2},
        @{@"name": @"Twin", @"date": jun, @"source": @"S", @"bundle": @"com.twin", @"tag": @3},
    ];
    NSArray<NSNumber *> *identicalNameTags =
        [LCUpdaterBrowseSortedItems(identical, LCUpdaterBrowseSortName,
                                    nameOf, dateOf, sourceOf, bundleOf) valueForKey:@"tag"];
    failures += LCCheck([identicalNameTags isEqualToArray:@[@1, @2, @3]],
                        @"fully-tied name sort keeps input order");
    NSArray<NSNumber *> *identicalRecentTags =
        [LCUpdaterBrowseSortedItems(identical, LCUpdaterBrowseSortRecent,
                                    nameOf, dateOf, sourceOf, bundleOf) valueForKey:@"tag"];
    failures += LCCheck([identicalRecentTags isEqualToArray:@[@1, @2, @3]],
                        @"fully-tied recent sort keeps input order");

    NSArray<NSDictionary *> *sparse = @[
        @{@"name": @"Zulu"},
        @{@"source": @"S"},
        @{@"name": @"Alpha", @"date": jan},
    ];
    NSArray *sparseByName = LCUpdaterBrowseSortedItems(sparse, LCUpdaterBrowseSortName,
                                                       nameOf, dateOf, sourceOf, bundleOf);
    failures += LCCheck(sparseByName.count == 3 &&
                        [sparseByName[1][@"name"] isEqualToString:@"Alpha"] &&
                        [sparseByName[2][@"name"] isEqualToString:@"Zulu"],
                        @"missing names sort first without crashing");
    NSArray *sparseByRecent = LCUpdaterBrowseSortedItems(sparse, LCUpdaterBrowseSortRecent,
                                                         nameOf, dateOf, sourceOf, bundleOf);
    failures += LCCheck([sparseByRecent[0][@"name"] isEqualToString:@"Alpha"],
                        @"dated entry precedes undated sparse entries");

    // Extractors run once per item, not once per comparison.
    __block NSUInteger nameCalls = 0;
    NSString *(^countingNameOf)(id) = ^NSString *(NSDictionary *item) {
        nameCalls++;
        return item[@"name"];
    };
    (void)LCUpdaterBrowseSortedItems(items, LCUpdaterBrowseSortName,
                                     countingNameOf, dateOf, sourceOf, bundleOf);
    failures += LCCheck(nameCalls == items.count,
                        @"name extractor runs once per item");

    // Snapshot-apply dedupe: only published-over-published
    // with an identical signature may skip. A provisional
    // cache paint must be replaced by the published object
    // even when the signature is unchanged.
    failures += LCCheck(
        LCUpdaterSnapshotApplyShouldDedupe(NO, NO, @"sig", @"sig"),
        @"published over published, same signature, dedupes");
    failures += LCCheck(
        !LCUpdaterSnapshotApplyShouldDedupe(YES, NO, @"sig", @"sig"),
        @"published replaces provisional despite same signature");
    failures += LCCheck(
        !LCUpdaterSnapshotApplyShouldDedupe(NO, YES, @"sig", @"sig"),
        @"provisional paint never dedupes");
    failures += LCCheck(
        !LCUpdaterSnapshotApplyShouldDedupe(YES, YES, @"sig", @"sig"),
        @"provisional over provisional never dedupes");
    failures += LCCheck(
        !LCUpdaterSnapshotApplyShouldDedupe(NO, NO, @"sig", @"other") &&
        !LCUpdaterSnapshotApplyShouldDedupe(NO, NO, @"", @"") &&
        !LCUpdaterSnapshotApplyShouldDedupe(NO, NO, nil, nil),
        @"different or empty signatures never dedupe");

    // Settled forced-refresh results: latest, current
    // generation, nothing still building. Early-released
    // bases fail at least one leg.
    failures += LCCheck(
        LCUpdaterRefreshResultSettled(YES, NO, 7, 7),
        @"latest current-generation result with no build running settles");
    failures += LCCheck(
        !LCUpdaterRefreshResultSettled(YES, YES, 7, 7),
        @"result while a rebuild runs does not settle");
    failures += LCCheck(
        !LCUpdaterRefreshResultSettled(YES, NO, 6, 7),
        @"pre-change generation does not settle");
    failures += LCCheck(
        !LCUpdaterRefreshResultSettled(NO, NO, 7, 7),
        @"unpublished or superseded result does not settle");

    // Settled rejoin is time-bounded too: attempts alone
    // chained up to four forced builds behind one spinner.
    failures += LCCheck(
        LCUpdaterRefreshSettledShouldRejoin(NO, 3, 10) &&
        LCUpdaterRefreshSettledShouldRejoin(NO, 1, 59),
        @"unsettled result rejoins inside the time bound");
    failures += LCCheck(
        !LCUpdaterRefreshSettledShouldRejoin(NO, 3, 60) &&
        !LCUpdaterRefreshSettledShouldRejoin(NO, 3, 300),
        @"unsettled result past 60s falls back, never rejoins");
    failures += LCCheck(
        !LCUpdaterRefreshSettledShouldRejoin(YES, 3, 10) &&
        !LCUpdaterRefreshSettledShouldRejoin(NO, 0, 10),
        @"settled or attempts-exhausted result never rejoins");

    // Watchdog: re-arm while busy to a 90s cap, one grace
    // recheck when quiet, then expire.
    failures += LCCheck(
        LCUpdaterManualRefreshWatchdogRearmDelay(60, YES, NO) == 30 &&
        LCUpdaterManualRefreshWatchdogRearmDelay(85, YES, NO) == 5,
        @"busy watchdog rearms to the 90s cap");
    failures += LCCheck(
        LCUpdaterManualRefreshWatchdogRearmDelay(90, YES, NO) == -1 &&
        LCUpdaterManualRefreshWatchdogRearmDelay(300, YES, NO) == -1,
        @"watchdog expires at the cap even while busy");
    failures += LCCheck(
        LCUpdaterManualRefreshWatchdogRearmDelay(60, NO, NO) == 2 &&
        LCUpdaterManualRefreshWatchdogRearmDelay(62, NO, YES) == -1,
        @"quiet watchdog grace-rechecks once then expires");

    // Sources empty state: configured-but-unshown reads as
    // Loading only while the snapshot is absent,
    // provisional, or stale; a settled empty snapshot is
    // an honest empty state.
    failures += LCCheck(
        LCUpdaterSourcesEmptyStateIsLoading(NO, NO, NO, 2, 0),
        @"cold start with configured sources loads");
    failures += LCCheck(
        LCUpdaterSourcesEmptyStateIsLoading(YES, YES, NO, 2, 0),
        @"provisional paint missing a kind loads");
    failures += LCCheck(
        LCUpdaterSourcesEmptyStateIsLoading(YES, NO, YES, 2, 0),
        @"stale snapshot missing configured sources loads");
    failures += LCCheck(
        !LCUpdaterSourcesEmptyStateIsLoading(YES, NO, NO, 2, 0),
        @"settled snapshot with none shown is honestly empty");
    failures += LCCheck(
        !LCUpdaterSourcesEmptyStateIsLoading(NO, NO, NO, 0, 0) &&
        !LCUpdaterSourcesEmptyStateIsLoading(NO, NO, NO, 2, 1),
        @"nothing configured or something shown never loads");

    // Search-quota limits do not pause core GitHub checks.
    failures += LCCheck(
        LCUpdaterGitHubRateLimitPausesCoreChecks(NO) &&
        !LCUpdaterGitHubRateLimitPausesCoreChecks(YES),
        @"only core-endpoint rate limits pause core checks");

    if (failures == 0) {
        printf("All browse policy tests passed.\n");
    }
    return failures == 0 ? 0 : 1;
}
