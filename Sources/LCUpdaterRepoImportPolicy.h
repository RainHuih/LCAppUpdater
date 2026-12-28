// LCAppUpdater — unified GitHub repo import policy (Foundation only).
//
// One GitHub import entry serves both app sources and tweaks
// (Issue #30): the user enters owner/repo once and the Release
// assets decide where it goes. This module is the pure part of
// that decision — asset classification, tweak asset names, and
// the routing verdict — so host tests can cover it directly.
// Networking and presentation live in LCUpdaterService /
// LCUpdaterSelfUpdate / LCUpdaterUI. Own implementation.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Installable asset kinds found across a repo's Releases.
/// `.ipa` / `.tipa` make it an app source; `.dylib` / `.deb`
/// make it a tweak repo. A repo can be both.
typedef NS_OPTIONS(NSUInteger, LCUpdaterRepoAssetOptions) {
    LCUpdaterRepoAssetNone = 0,
    LCUpdaterRepoAssetIPA = 1 << 0,
    LCUpdaterRepoAssetTweak = 1 << 1,
};

/// Where a unified GitHub import should go, from assets alone.
/// The entry point the user came from only decides whether a
/// cross-route (app entry -> tweak, tweak entry -> app) asks
/// first; the verdict itself is entry-independent.
typedef NS_ENUM(NSInteger, LCUpdaterRepoImportRoute) {
    /// `.ipa` only: add as an app source.
    LCUpdaterRepoImportRouteAppSource = 0,
    /// `.dylib` / `.deb` only: import as a tweak.
    LCUpdaterRepoImportRouteTweak,
    /// Both kinds present: let the user choose.
    LCUpdaterRepoImportRouteChoice,
    /// Neither kind present: guidance error, nothing to import.
    LCUpdaterRepoImportRouteGuidance,
};

/// Classifies the assets of a raw `releases` array (newest
/// first, as the API returns). Draft releases are skipped,
/// matching every other Release scan in the plugin. Defensive
/// about malformed entries: non-dictionary releases/assets and
/// non-string names are ignored, never crash.
LCUpdaterRepoAssetOptions LCUpdaterRepoAssetsInReleases(
    NSArray *_Nullable releases);

/// Unique `.dylib` / `.deb` asset names across the Releases,
/// in Release order, for the tweak asset picker. Drafts are
/// skipped; duplicates collapse case- and normalization-
/// insensitively (NFC/NFD twins are one asset), keeping the
/// first spelling seen.
NSArray<NSString *> *LCUpdaterTweakAssetNamesInReleases(
    NSArray *_Nullable releases);

/// Routing verdict for a classification. Pure and total:
/// every option combination maps to exactly one route.
LCUpdaterRepoImportRoute LCUpdaterRepoImportRouteForAssets(
    LCUpdaterRepoAssetOptions assets);

/// The one detection window every unified-import entry scans:
/// the newest 100 Releases. Add Source, the Tweaks entry, the
/// app-source load, and the search-binding check all use it, so
/// "no .ipa" / "no tweak" means the same thing everywhere and
/// ancient assets beyond the window cannot pollute routing.
/// One API page (per_page=100) covers the whole window.
extern const NSUInteger LCUpdaterRepoImportWindowReleases;

/// Whether a paged detection scan may stop after a page:
/// both kinds found (routing decided), the window is full, or
/// the last page came back short (history exhausted). Pure.
BOOL LCUpdaterRepoImportScanShouldStop(
    LCUpdaterRepoAssetOptions assets,
    NSUInteger scannedReleases,
    NSUInteger lastPageCount,
    NSUInteger pageSize);

/// What re-importing an asset should offer when a copy is
/// already in the target folder, instead of downloading and
/// then failing with "already exists" (or, for a disabled
/// copy, silently creating an enabled/disabled conflict pair).
typedef NS_ENUM(NSInteger, LCUpdaterDuplicateImportAction) {
    /// No copy present: import normally.
    LCUpdaterDuplicateImportProceed = 0,
    /// Enabled copy bound to an update source: offer
    /// already-imported / check for updates / replace.
    LCUpdaterDuplicateImportCheckUpdate,
    /// Enabled copy with no source: offer binding one
    /// (then check) / replace.
    LCUpdaterDuplicateImportBindSource,
    /// Only a disabled copy: offer enabling it / replace;
    /// never import an enabled twin beside it.
    LCUpdaterDuplicateImportEnableExisting,
    /// Enabled + disabled conflict pair: offer check-update
    /// (bound) or bind (unbound) on the enabled copy; the
    /// pair itself is named, never silently grown.
    LCUpdaterDuplicateImportConflictPair,
};

/// Duplicate verdict from folder state alone. Pure and total.
LCUpdaterDuplicateImportAction LCUpdaterDuplicateImportActionForState(
    BOOL enabledCopyExists,
    BOOL disabledCopyExists,
    BOOL boundToUpdateSource);

/// Which existing copy a replace installs over. The enabled copy
/// is the live tweak: a conflict pair replaces it (the disabled
/// copy is named to the user, never silently updated alone while
/// the enabled copy keeps loading stale bytes); a disabled-only
/// copy is replaced in place, preserving the disabled state.
typedef NS_ENUM(NSInteger, LCUpdaterExistingCopyTarget) {
    LCUpdaterExistingCopyTargetNone = 0,
    LCUpdaterExistingCopyTargetEnabled,
    LCUpdaterExistingCopyTargetDisabled,
    /// Both copies exist: replace the enabled one.
    LCUpdaterExistingCopyTargetConflictEnabled,
};
LCUpdaterExistingCopyTarget LCUpdaterExistingCopyTargetForState(
    BOOL enabledCopyExists,
    BOOL disabledCopyExists);

/// Which extracted .dylib of a .deb belongs to an already-bound
/// (possibly renamed) tweak, so a replace lands on that file
/// instead of creating a twin under the archive's inner name.
/// `nameMatchExists` parallels `extractedNames`: YES when some
/// folder item already carries that inner name. Returns the
/// extracted index, -1 when there is no bound tweak, or -2 when
/// the mapping is ambiguous (several unmatched dylibs and none
/// carries the bound name) — the caller must refuse rather than
/// guess and twin. Pure.
NSInteger LCUpdaterDebBoundTargetIndex(
    NSArray<NSString *> *_Nullable extractedNames,
    NSString *_Nullable boundDisplayName,
    NSArray<NSNumber *> *_Nullable nameMatchExists);

NS_ASSUME_NONNULL_END
