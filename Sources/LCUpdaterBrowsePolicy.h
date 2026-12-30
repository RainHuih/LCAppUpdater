// LCAppUpdater — pure browse-page layout/sort/filter policy (1.5.20).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterPreferenceStorage.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterBrowseLayoutDefaultsKey;
FOUNDATION_EXPORT NSString * const LCUpdaterInstalledLayoutDefaultsKey;
FOUNDATION_EXPORT NSString * const LCUpdaterBrowseSortDefaultsKey;

typedef NS_ENUM(NSInteger, LCUpdaterBrowseLayout) {
    LCUpdaterBrowseLayoutList = 0,
    LCUpdaterBrowseLayoutGrid
};

typedef NS_ENUM(NSInteger, LCUpdaterBrowseSort) {
    /// Historical order: sources by name, apps by name within each
    /// source. Only an explicitly stored "default" selects this;
    /// it is no longer the fallback for an absent preference.
    LCUpdaterBrowseSortDefault = 0,
    /// Latest-version release date, newest first; undated entries
    /// last. The default for a user who has not chosen a sort.
    LCUpdaterBrowseSortRecent,
    /// App name A-Z (localized standard compare).
    LCUpdaterBrowseSortName
};

/// Parse stored preferences. Layout: missing, unknown, or
/// removed-layout values (legacy "cards") fall back to list, so a
/// saved Cards preference migrates to List on load. Sort: only the
/// explicit stored values "default" / "recent" / "name" select
/// that order — a user who chose Default Order keeps it — while a
/// missing, non-string, or unknown value (never chosen, or a
/// backup/sync restore that carried no sort) falls back to
/// Recently Updated.
FOUNDATION_EXPORT LCUpdaterBrowseLayout LCUpdaterBrowseLayoutFromStoredValue(
    id _Nullable stored);
FOUNDATION_EXPORT LCUpdaterBrowseSort LCUpdaterBrowseSortFromStoredValue(
    id _Nullable stored);

/// Canonical stored values ("list"/"grid3"/"grid4" and
/// "default"/"recent"/"name"). Unknown enum values normalize to
/// "list" / "default" respectively; saving is always an explicit
/// choice, so a saved "default" is honoured on the next load.
FOUNDATION_EXPORT NSString *LCUpdaterBrowseLayoutStoredValue(
    LCUpdaterBrowseLayout layout);
FOUNDATION_EXPORT NSString *LCUpdaterBrowseSortStoredValue(
    LCUpdaterBrowseSort sort);

/// Grid column count for a layout (list is single-column).
FOUNDATION_EXPORT NSUInteger LCUpdaterBrowseColumnCount(
    LCUpdaterBrowseLayout layout);

/// Resolve a remembered source-pill selection against the sources that
/// currently exist. Returns the selected key when it is still available,
/// otherwise nil (meaning "all sources") — e.g. after the selected source
/// was removed or renamed.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterBrowseEffectiveSourceKey(
    NSString * _Nullable selectedKey,
    NSArray<NSString *> *availableKeys);

/// One whitespace rule for query, fields, debounce, count, empty/error state,
/// and Retry: trim Unicode edge whitespace/newlines and collapse each internal
/// whitespace run to one ordinary space.
FOUNDATION_EXPORT NSString *LCUpdaterNormalizeBrowseQuery(NSString * _Nullable query);
FOUNDATION_EXPORT NSString *LCUpdaterNormalizeBrowseSearchableField(NSString * _Nullable field);

typedef NS_ENUM(NSInteger, LCUpdaterBrowsePresentationState) {
    LCUpdaterBrowsePresentationStateLoading = 0,
    LCUpdaterBrowsePresentationStateSelectedSourceErrorEmpty,
    LCUpdaterBrowsePresentationStateNoSources,
    LCUpdaterBrowsePresentationStateNoMatches,
    LCUpdaterBrowsePresentationStateEmptySelectedSource,
    LCUpdaterBrowsePresentationStateEmptyAllSources,
    LCUpdaterBrowsePresentationStateContent
};

@interface LCUpdaterBrowseStateResolution : NSObject
@property (nonatomic, assign) LCUpdaterBrowsePresentationState state;
@property (nonatomic, copy) NSString *effectiveQuery;
@property (nonatomic, assign) BOOL effectiveQueryIsEmpty;
@property (nonatomic, assign) BOOL showsTopErrorBar;
/// Test-only: resolution field asserted by tests; UI reads the derived state.
@property (nonatomic, assign) BOOL showsRetry;
@property (nonatomic, readonly) BOOL showsContent;
@property (nonatomic, readonly) BOOL showsCommonEmptyState;
@end

/// Ordered state table shared by list and grid layouts.
FOUNDATION_EXPORT LCUpdaterBrowseStateResolution *LCUpdaterResolveBrowseState(
    BOOL hasSnapshot,
    BOOL selectedSourceExists,
    BOOL selectedSourceFailed,
    NSUInteger selectedSourceUsableCount,
    NSUInteger sourceCount,
    NSString * _Nullable query,
    NSUInteger displayedCount);

/// Persist and load browse preferences exclusively through injected storage.
/// Existing defaults keys and stored values remain unchanged.
/// Loading a sort never writes back: an absent key stays absent
/// (config backup / cloud sync carry no sort, and restoring that
/// absence yields Recently Updated), an explicit "default" stays
/// untouched, and only an explicit user selection saves.
FOUNDATION_EXPORT LCUpdaterBrowseLayout LCUpdaterLoadBrowseLayout(
    id<LCUpdaterPreferenceStorage> _Nullable storage);
FOUNDATION_EXPORT void LCUpdaterSaveBrowseLayout(
    id<LCUpdaterPreferenceStorage> _Nullable storage, LCUpdaterBrowseLayout layout);
/// Updates page layout: own key, defaults to List (the
/// prototype inbox: hero + Also waiting + Installed).
/// Sharing the Browse key let Discover's grid default
/// swallow the hero card on Updates. Only an explicit
/// stored "grid4" selects the grid here.
FOUNDATION_EXPORT LCUpdaterBrowseLayout LCUpdaterInstalledLayoutFromStoredValue(
    id _Nullable stored);
FOUNDATION_EXPORT LCUpdaterBrowseLayout LCUpdaterLoadInstalledLayout(
    id<LCUpdaterPreferenceStorage> _Nullable storage);
FOUNDATION_EXPORT void LCUpdaterSaveInstalledLayout(
    id<LCUpdaterPreferenceStorage> _Nullable storage, LCUpdaterBrowseLayout layout);
FOUNDATION_EXPORT LCUpdaterBrowseSort LCUpdaterLoadBrowseSort(
    id<LCUpdaterPreferenceStorage> _Nullable storage);
FOUNDATION_EXPORT void LCUpdaterSaveBrowseSort(
    id<LCUpdaterPreferenceStorage> _Nullable storage, LCUpdaterBrowseSort sort);

/// Same match for callers filtering a whole list: the query is
/// normalized + lowercased ONCE by the caller
/// (LCUpdaterNormalizeBrowseQuery(query).lowercaseString) instead
/// of per entry. An empty normalized query matches everything.
FOUNDATION_EXPORT BOOL LCUpdaterBrowseMatchesNormalizedQuery(
    NSString * _Nullable normalizedLowercaseQuery,
    NSString * _Nullable name,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable sourceName,
    NSString * _Nullable gitHubFullName);

/// Sort browse entries. Items are opaque; the extractor blocks supply the
/// fields each ordering needs (any may return nil). Default sort returns
/// the input order unchanged (the caller supplies sources-by-name,
/// apps-by-name order). Recent sorts by date descending with undated
/// entries last; ties fall back to name, then source name, then bundle ID
/// so the result is deterministic. Name sorts by localized standard
/// compare with the same tie-breakers.
FOUNDATION_EXPORT NSArray *LCUpdaterBrowseSortedItems(
    NSArray *items,
    LCUpdaterBrowseSort sort,
    NSString * _Nullable (^nameOf)(id item),
    NSDate * _Nullable (^dateOf)(id item),
    NSString * _Nullable (^sourceNameOf)(id item),
    NSString * _Nullable (^bundleIdentifierOf)(id item));

/// Whether a page may skip applying a snapshot because its
/// display signature matches the last applied one. Only a
/// published snapshot replacing a published snapshot may
/// dedupe: a provisional disk-cache paint with the same
/// signature must still be replaced by the published
/// snapshot object (identity checks, status objects and
/// the provisional flag itself all describe the cache
/// paint until the swap), and a provisional paint never
/// dedupes against anything.
FOUNDATION_EXPORT BOOL LCUpdaterSnapshotApplyShouldDedupe(
    BOOL wasProvisional,
    BOOL provisional,
    NSString * _Nullable signature,
    NSString * _Nullable lastSignature);

/// Whether a forced-refresh completion is settled enough
/// to plan/bind/end a spinner from: it must be the latest
/// published snapshot, classified from the current state
/// generation, with no build still running. An
/// early-released waiter holds the pre-fetch base while
/// the stale rebuild runs (refresh in flight, and usually
/// an older generation); planning Auto-Link or ending a
/// manual spinner from it acts on stale data. Callers
/// re-join a bounded number of times, then fall back.
FOUNDATION_EXPORT BOOL LCUpdaterRefreshResultSettled(
    BOOL isLatestPublished,
    BOOL refreshInFlight,
    NSUInteger snapshotGeneration,
    NSUInteger currentGeneration);

/// Whether an unsettled forced-refresh completion re-joins
/// for another build: bounded by attempts AND wall time.
/// Attempts alone let one manual pull chain up to four
/// forced builds (each waiting out the 45 s fetch
/// deadline when a source hangs), holding the spinner
/// for minutes after results already showed; past the
/// time bound the caller gets the freshest published
/// snapshot, exactly like the attempts-exhausted fallback.
FOUNDATION_EXPORT BOOL LCUpdaterRefreshSettledShouldRejoin(
    BOOL settled, NSUInteger attemptsLeft,
    NSTimeInterval elapsed);

/// Manual-refresh watchdog decision: seconds to re-arm
/// for, or -1 to expire (end the spinner). Re-arms while
/// the service is busy, capped at 90 s total — the old
/// 240 s cap read as a stuck spinner (device report
/// 2026-12-30: results shown, spinner still turning);
/// one 2 s grace recheck on a quiet service covers
/// chained builds flipping busy NO then YES.
FOUNDATION_EXPORT NSTimeInterval
LCUpdaterManualRefreshWatchdogRearmDelay(
    NSTimeInterval elapsed, BOOL serviceBusy,
    BOOL graceRechecked);

/// Whether an empty Sources section reads as Loading
/// rather than "no sources": configured sources exist but
/// none is shown yet because no snapshot landed, the
/// shown snapshot is a provisional cache paint (which
/// omits sources without a usable cache), or it predates
/// the current configuration generation.
FOUNDATION_EXPORT BOOL LCUpdaterSourcesEmptyStateIsLoading(
    BOOL hasSnapshot,
    BOOL provisional,
    BOOL snapshotStale,
    NSUInteger configuredCount,
    NSUInteger shownCount);

/// Whether a GitHub rate-limit response pauses core
/// checks (Releases, self-update): only core-endpoint
/// limits do. The search endpoint has its own, much
/// smaller quota; a search limit must not pause every
/// Releases check for the core backoff window.
FOUNDATION_EXPORT BOOL LCUpdaterGitHubRateLimitPausesCoreChecks(
    BOOL searchEndpoint);

NS_ASSUME_NONNULL_END
