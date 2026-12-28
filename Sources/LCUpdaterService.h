// LCAppUpdater — installed apps, JSON / GitHub sources, and install trigger.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterGitHubSearchPolicy.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterRepoImportPolicy.h"

NS_ASSUME_NONNULL_BEGIN

/// 1.5.16: source-cache TTL from Settings (default 15 min; 0 = always
/// refresh). The value is an NSTimeInterval in seconds, stored as an
/// NSNumber in UserDefaults.
FOUNDATION_EXPORT NSString * const LCUpdaterSourceRefreshIntervalDefaultsKey;
/// Effective cache TTL in seconds. A missing or out-of-range stored value
/// means the 15-minute default.
NSTimeInterval LCUpdaterSourceCacheTTL(void);
/// Posted on the main queue whenever a snapshot is published
/// (object = the snapshot), whoever triggered the refresh:
/// config restore, a stale-rebuild result and single-source
/// merges publish without a UI completion to broadcast from,
/// and pages/badge must not sit on the pre-publish snapshot
/// (or a refresh spinner) until some unrelated refresh.
FOUNDATION_EXPORT NSString * const LCUpdaterSnapshotDidRefreshNotification;

/// How an app's data containers resolved for deletion.
/// Ambiguous means candidate data exists (or may exist) but
/// ownership could not be proven for this clone alone
/// (several same-bundle containers with no LCDataUUID to
/// disambiguate, a container whose appIdentifier names
/// another bundle, another installed bundle referencing the
/// same data UUID, a same-bundle clone with no recorded
/// UUID, or ownership evidence that could not be read —
/// enumeration failure, hidden clone, present but
/// unreadable/over-limit plist): nothing is returned for
/// deletion and the data stays on disk, so callers must not
/// report it as deleted. Unknown evidence is ambiguous,
/// never "none".
typedef NS_ENUM(NSInteger, LCUpdaterDataContainerResolution) {
    /// No candidate container in the app's own root.
    LCUpdaterDataContainerResolutionNone = 0,
    /// Exactly the returned folder(s), verified as this
    /// app's alone and safe to delete.
    LCUpdaterDataContainerResolutionFound,
    /// Candidate data retained: ownership ambiguous/shared.
    LCUpdaterDataContainerResolutionAmbiguousRetained,
};

/// B09 thread contract: synchronous accessors/mutators are safe
/// from any queue (persisted state is lock-guarded; snapshot
/// properties are atomic). Every completion in this interface
/// runs on the main queue unless its doc says otherwise.
/// Refresh builds run off the main thread.
@interface LCUpdaterService : NSObject
+ (instancetype)sharedService;

@property (atomic, strong, nullable, readonly) LCUpdaterSnapshot *latestSnapshot;
/// Re-render every in-memory snapshot status errorMessage in the
/// current UI language (call after the language picker writes the
/// override; the snapshot outlives the rebuilt manager UI).
- (void)relocalizeSnapshotErrorMessages;
/// YES while a snapshot build (any refresh mode) is running.
/// Notification coalescing waits on this leg like the tweak and
/// plugin legs instead of announcing a partial set.
@property (atomic, assign, readonly) BOOL refreshInFlight;
/// A single-source retry load (or its full-refresh fallback)
/// is in flight. Retry watchdogs re-arm on this too: the
/// load is slot/deadline-bound (~75 s) plus a possible
/// fallback build, so a flat 90 s watchdog expired under a
/// legitimate retry.
@property (atomic, assign, readonly) BOOL singleSourceRefreshInFlight;
/// Configuration written outside the service (a config
/// restore replacing sources/bindings/disabled sources, or
/// the ignored/followed/baseline classification state a
/// snapshot is classified from): bumps the state
/// generation so an in-flight build classified from the
/// old configuration is discarded and rebuilt (and a
/// single-source merge into the pre-restore snapshot is
/// refused), and returns the new generation. Snapshots
/// built from the restored configuration are stamped at
/// or after it; the pre-restore snapshot is stamped
/// older. This is a plain bump only: whether evaluation/
/// seeding must also wait for a refreshed snapshot (the
/// deferred gate, needed when sources/bindings changed)
/// is the caller's decision.
- (NSUInteger)noteRestoredConfiguration;
/// Current state generation (see noteRestoredConfiguration):
/// bumps on every binding/alias/classification mutation, so
/// caches keyed by snapshot identity must also key by this or
/// they keep attributing from pre-mutation state until the
/// next snapshot publishes.
- (NSUInteger)stateGeneration;

- (NSArray<LCInstalledApp *> *)scanInstalledApps;

/// Data-container folders for an app (Documents/Data/Application/<UUID>),
/// matched by LCContainerInfo.plist's appIdentifier and by the app's
/// LCDataUUID, in the app's own root only (shared apps resolve
/// in the App Group root, private apps in the home root).
/// Only folders verified as this app's alone are returned:
/// empty both when the app has no data on disk and when
/// candidate data was retained as ambiguous (see the
/// resolution variant below to tell the two apart).
- (NSArray<NSString *> *)dataContainerPathsForApp:(LCInstalledApp *)app;
/// As above, also reporting the three-state resolution.
- (NSArray<NSString *> *)dataContainerPathsForApp:(LCInstalledApp *)app
    resolution:(LCUpdaterDataContainerResolution * _Nullable)resolution;

/// Uninstalls an installed app: deletes the .app bundle, and when
/// deleteData is YES also its verified data containers; ambiguous
/// or shared candidate data is retained and the message says so
/// instead of claiming the data was deleted. Keychain items are NOT
/// removed — LCUtils.removeAppKeychain is Swift-only and not callable
/// from ObjC; the result message says so.
/// Runs off the main thread; completion on the main queue.
- (void)uninstallInstalledApp:(LCInstalledApp *)app deleteData:(BOOL)deleteData completion:(void (^)(BOOL success, NSString *message))completion;

- (NSArray<NSURL *> *)jsonSourceURLs;
- (nullable NSError *)addJSONSourceURLString:(NSString *)raw;
/// Batch add parsed source-list entries (LCUpdaterBatchPolicy
/// entry dictionaries): one dedupe pass, one persist per
/// kind, one generation bump — the per-entry add loop was
/// O(N^2) canonicalization + N whole-list persists on the
/// caller's (main) thread. Configured sources are capped at
/// LCUpdaterSourceListMaxEntries per kind; excess counts as
/// truncated. Returns {added, duplicates, invalid,
/// truncated} counts (NSNumber values).
- (NSDictionary<NSString *, NSNumber *> *)addSourceEntries:
    (NSArray<NSDictionary *> *)entries;
- (void)removeJSONSourceURL:(NSURL *)url;

- (NSArray<LCGitHubRepo *> *)gitHubRepos;
- (nullable NSError *)addGitHubRepoFromInput:(NSString *)input;
/// Unified GitHub import detection (Issue #30): ONE bounded
/// Releases request (the shared newest-100 detection window,
/// LCUpdaterRepoImportWindowReleases — the same window the
/// Tweaks entry, the app-source load, and the search-binding
/// check read, so the verdict cannot
/// contradict what adding the repo would find) classifying the
/// repo's assets as .ipa and/or .dylib/.deb. Does not add
/// anything. On failure assets is LCUpdaterRepoAssetNone and
/// error is set — callers fall back to their previous behaviour
/// (Add Source adds normally; the refresh then shows the
/// guidance error with an Import-as-Tweak action). Completion
/// runs on the main queue.
- (void)checkGitHubRepoAssets:(NSString *)repoFullName
                   completion:(void (^)(LCUpdaterRepoAssetOptions assets,
                                        NSError * _Nullable error))completion;
- (void)removeGitHubRepo:(LCGitHubRepo *)repo;
- (void)saveGitHubRepo:(LCGitHubRepo *)repo;

/// Source enable/disable: a disabled source is not fetched and its
/// apps are excluded from browse, matching and the badge; it stays
/// in the status list (enabled=NO, no apps) so it can be re-enabled.
- (BOOL)isSourceEnabled:(LCSourceStatus *)status;
- (void)setSourceEnabled:(BOOL)enabled forStatus:(LCSourceStatus *)status;

/// Locked (paid) sources: the device UDID the user entered for
/// unlocking (stored locally; sent only over HTTPS, only to the
/// exact configured source URL the user unlocked, as ?udid= on
/// refresh, and to that source's unlockURL).
- (nullable NSString *)deviceUDID;
/// UDID to prefill the Unlock dialog (last submitted, else the
/// stored device UDID). Prefill only, never fetched with.
- (nullable NSString *)unlockDialogUDID;
/// Redeem an unlock code: GET unlockURL + udid + &code= (HTTPS
/// only). The entered UDID is stored on submit (after
/// validation), whatever the outcome, so a failed attempt does
/// not lose it; on success exactly sourceURL is
/// authorized so its refreshes carry ?udid= (which is what makes
/// downloadURLs appear); canonical variants (http/www/proxy) are
/// not authorized, and removing the source revokes it. One
/// redeem/recovery per source runs at a time (a second attempt
/// while one is in flight is refused, never queued into a
/// second code consumption), and the authorization is persisted
/// only if the source is still configured at that moment. Every
/// redeem is preflighted first (the blank-code recovery fetch
/// over the https variant, targeted by bundleIdentifier/
/// appName), http- and https-configured sources alike:
/// already-authorized for the entered UDID recovers without
/// spending the code (a re-entered code after a successful
/// redeem whose refresh never landed is not consumed again),
/// and a failed fetch or a payload that is not actually this
/// source (empty/error/wrong-variant) refuses the redeem with
/// the code untouched; only a fetchable, still-locked payload
/// of this source proceeds. A successful preflight is also a
/// fetched follow seed-pending observation (still-locked
/// followed apps clear pending without a baseline, persisted
/// before redeeming), so the post-unlock refresh cannot seed
/// the unlocked version as the floor and swallow the alert.
/// Completion on the main queue;
/// message is the server's msg when present.
- (void)redeemUnlockCode:(NSString *)code
                    udid:(NSString *)udid
               unlockURL:(NSURL *)unlockURL
               sourceURL:(nullable NSURL *)sourceURL
        bundleIdentifier:(nullable NSString *)bundleIdentifier
                 appName:(nullable NSString *)appName
targetWasLockedUndownloadable:(BOOL)targetWasLockedUndownloadable
              completion:(void (^)(BOOL success, NSString * _Nullable message))completion;
/// UDID-only unlock recovery (no code): the entered UDID is
/// likewise stored on submit, confirmed or not. Fetch the configured
/// source with ?udid= (https variant) and, when the target app
/// (exact bundle ID; a same-name blank-bundle listing only
/// when no exact-bundle app is present, so a name collision
/// beside the still-locked target proves nothing) or, with
/// the target absent, any locked-flagged app now carries
/// a downloadURL, persist the authorization exactly as a redeem
/// would. For a UDID the server already authorized — e.g. a code
/// was redeemed but the authorization was not applied, so a
/// second redeem only reports the code as used. Never consumes
/// a code; a still-locked payload marks no authorization, but
/// like the redeem preflight it is a fetched follow
/// seed-pending observation (still-locked followed apps clear
/// pending without a baseline, persisted synchronously), so a
/// later unlock alerts instead of seeding the floor.
/// targetWasLockedUndownloadable is the tapped target's
/// pre-state (Unlock is only offered then): with it, a
/// blank-bundle same-name listing the UDID fetch shows
/// downloadable with its lock flag dropped still proves
/// recovery, unless a locked undownloadable same-name twin
/// is present (see LCUpdaterUnlockRecoveryShouldMarkForAppFacts).
/// Completion on the main queue.
- (void)recoverUnlockForSourceURL:(nullable NSURL *)sourceURL
                             udid:(NSString *)udid
                 bundleIdentifier:(nullable NSString *)bundleIdentifier
                          appName:(nullable NSString *)appName
   targetWasLockedUndownloadable:(BOOL)targetWasLockedUndownloadable
                       completion:(void (^)(BOOL recovered))completion;

/// Manual app bindings (1.5.1): an installed app with no automatic
/// bundle-ID match can be bound to a source. Stored in NSUserDefaults
/// under LCAppUpdaterAppBindings, keyed by lowercase bundle ID; value
/// {kind: github|json, repo (github fullName) | url (JSON source URL),
/// sourceName, appName}. A binding only overrides matching — the bound
/// source must still exist in the snapshot library, otherwise the app
/// simply stays unmatched.
/// Ignored apps, keyed by lowercase bundle ID; value {appName}.
/// Ignore is per-app, not per-version: every update for the app is
/// excluded from the badge, Updates filter and notifications until
/// restored, however new. Records written by the old per-version
/// ignore (LCAppUpdaterIgnoredVersions) migrate on first read.
- (NSDictionary<NSString *, NSDictionary *> *)ignoredApps;
- (nullable NSDictionary *)ignoredEntryForBundleIdentifier:(NSString *)bundleIdentifier;
- (void)ignoreAppName:(nullable NSString *)appName
    forBundleIdentifier:(NSString *)bundleIdentifier;
- (void)removeIgnoredAppForBundleIdentifier:(NSString *)bundleIdentifier;
- (void)removeAllIgnoredApps;

/// Followed apps (1.5.24-beta.4), keyed by lowercase bundle ID;
/// value {appName, sourceRepos?} — sourceRepos records the
/// GitHub repos listing the bundle when observed, so a follow
/// whose source bundle was only suggested from the installed
/// apps survives uninstall (the repo identity remains when
/// the suggested bundle ID vanishes). Following is a per-app opt-in to priority
/// update notifications, independent of the ordinary Update
/// Alerts toggle and of ignore (follow wins for notifications;
/// the badge is unchanged). An unmatched installed app can be
/// followed by bundle ID and alerts when a source later matches
/// it; a source app followed before install alerts on new source
/// versions. Stored records are sanitized on read
/// (LCUpdaterFollowPolicy), so a malformed backup import can
/// never resurrect junk entries.
- (NSDictionary<NSString *, NSDictionary *> *)followedApps;
- (nullable NSDictionary *)followedEntryForBundleIdentifier:(NSString *)bundleIdentifier;
- (void)followAppName:(nullable NSString *)appName
    forBundleIdentifier:(NSString *)bundleIdentifier;
/// Unfollow every given identity at once (binding equivalents
/// of one app), baselines included: a dual follow recorded
/// under both X and Y is one app, and unfollowing it from any
/// page must not leave the other identity still following.
- (void)removeFollowedAppsForBundleIdentifiers:
    (NSArray<NSString *> *)bundleIdentifiers;
- (void)removeAllFollowedApps;
/// Record GitHub repo identities for existing follows from a
/// snapshot where their bundle ID is still observable (see
/// sourceRepos above). No-op when nothing is added.
- (void)recordFollowedSourceIdentitiesFromSnapshot:
    (nullable LCUpdaterSnapshot *)snapshot;

- (nullable NSDictionary *)appBindingForBundleIdentifier:(NSString *)bundleIdentifier;
/// Every stored binding in one sanitized read, keyed by
/// lowercase bundle ID. Batch callers (claims build over
/// every bound match) take this once instead of
/// appBindingForBundleIdentifier: per match, which
/// re-sanitizes the whole store on every call.
- (NSDictionary<NSString *, NSDictionary *> *)appBindingsSnapshot;
/// Explicit manual Link: strips any auto marker and clears
/// the unlink tombstone for the linked source only.
- (void)saveAppBinding:(NSDictionary *)binding forBundleIdentifier:(NSString *)bundleIdentifier;
/// Proven-install auto-binding (auto=@YES): creates, or
/// repoints an existing auto binding; never overwrites a
/// manual binding and never crosses an unlink tombstone.
/// Returns YES when the stored binding changed.
- (BOOL)saveAutoAppBinding:(NSDictionary *)binding forBundleIdentifier:(NSString *)bundleIdentifier;
/// boundAt <= 0 stamps now. Self-heal passes the install
/// marker date so a healed binding cannot outrank alias
/// evidence recorded after the install it heals from.
- (BOOL)saveAutoAppBinding:(NSDictionary *)binding
       forBundleIdentifier:(NSString *)bundleIdentifier
                   boundAt:(NSTimeInterval)boundAt;
/// Unlink: deletes the binding and tombstones its source
/// plus every alias source for the bundle, so alias
/// reverse-matching cannot revive the link (not even via an
/// older alias) and auto-rebinding stays blocked until an
/// explicit Link to that source.
- (void)removeAppBindingForBundleIdentifier:(NSString *)bundleIdentifier;
/// Config restore: replace the whole bindings store under the
/// persist lock (sanitized); nil removes it (absent-key
/// sentinel). Caller owns generation/deferral timing for the
/// restore as a whole.
- (void)restoreAppBindings:(nullable NSDictionary *)bindings;

/// Resolve a binding to a library source app, or nil when there is no
/// binding or the bound source is gone.
- (nullable LCSourceApp *)boundSourceAppForInstalledApp:(LCInstalledApp *)app
                                              inLibrary:(NSArray<LCSourceApp *> *)library;
/// As above with a binding the caller already holds (from
/// appBindingsSnapshot), so a batch resolve does not
/// re-read/re-sanitize the store per app.
- (nullable LCSourceApp *)boundSourceAppForInstalledApp:(LCInstalledApp *)app
                                              inLibrary:(NSArray<LCSourceApp *> *)library
                                            withBinding:(nullable NSDictionary *)binding;

/// Follow binding-equivalence pairs for a snapshot: EVERY
/// stored binding resolved against the snapshot library (not
/// only bound matches — an uninstalled X bound to source
/// bundle Y has no match, yet X and Y stay one app from
/// either identity), filtered by LCUpdaterFollowBindingPairs
/// (a binding ignored because installed X also bundle-matches
/// does not merge identities). Nil snapshot yields no pairs.
/// The one builder Notifications and UI share, so follow
/// state can never diverge between pages and alerts.
- (NSArray<NSArray<NSString *> *> *)followBindingPairsForSnapshot:
    (nullable LCUpdaterSnapshot *)snapshot;

/// Bundle keys naming the same app as `bundleIdentifier`
/// through manual bindings in this snapshot (transitive
/// closure, sorted; just its own key when unbound, empty
/// when it has no key). Symmetric: the source identity Y
/// resolves to installed/uninstalled X exactly as X
/// resolves to Y.
- (NSArray<NSString *> *)followEquivalentBundleKeysForBundleIdentifier:
    (nullable NSString *)bundleIdentifier
    inSnapshot:(nullable LCUpdaterSnapshot *)snapshot;

/// Keychain-backed; a legacy UserDefaults token migrates on first
/// read, with UserDefaults as fallback (see LCUpdaterTokenStore).
- (nullable NSString *)gitHubToken;
- (NSInteger)setGitHubToken:(nullable NSString *)token allowPlaintext:(BOOL)allowPlaintext;
/// Optional GitHub account name (1.5.9): only used to check that the token
/// belongs to the expected user. Public username, not a credential.
- (nullable NSString *)gitHubAccount;
- (void)setGitHubAccount:(nullable NSString *)account;

/// Completion on the main queue.
- (void)refreshAllWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion;

/// Like refreshAllWithCompletion:, but the completion is
/// not handed an early-released stale base: while the
/// result is not settled (not the latest published
/// snapshot, classified before the current state
/// generation, or a rebuild still running) it re-joins
/// the forced refresh, bounded, then delivers the latest
/// published snapshot (or the last result when nothing
/// published). Manual-refresh spinners, Auto-Link
/// planning and the single-source fallback use this so
/// they never act on the pre-fetch base an early release
/// hands satisfied waiters. Completion on the main queue.
- (void)refreshAllSettledWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion;

/// 1.5.16: like refreshAllWithCompletion:, but a source whose shared cache
/// file is younger than the Settings TTL is not re-fetched. This is what the
/// launch/foreground refresh and source-list changes use, so opening the
/// plugin or LiveContainer no longer re-downloads every source.
- (void)refreshAllIfNeededWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion;

/// Cache-only refresh: rescans installed apps and rebuilds matches from
/// the previous snapshot / on-disk source caches, with NO network fetch
/// regardless of TTL (including TTL=0) or a source's previous error.
/// Used by the post-install badge poll, which must never refetch
/// sources every tick.
/// Completion on the main queue.
- (void)refreshCacheOnlyWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion;

/// 1.5.16: builds a snapshot from the caches already on disk (no network)
/// and installs it when nothing is loaded yet — instant first paint after a
/// relaunch, offline included. Runs off the main thread; completion is on
/// the main queue.
- (void)loadCachedSnapshotWithCompletion:(void (^ _Nullable)(LCUpdaterSnapshot * _Nullable snapshot))completion;

/// Reload only one source (network + cache fallback) and merge its status into
/// the latest snapshot, instead of re-fetching every source. If there is no
/// latest snapshot yet, this falls back to a full refresh.
- (void)refreshSingleSourceWithStatus:(LCSourceStatus *)status
                           completion:(void (^)(LCUpdaterSnapshot *snapshot))completion;

/// Validate the stored GitHub token via api.github.com/user + /rate_limit.
/// valid=NO with a 401 error means the token is invalid/revoked; remaining/limit
/// come from /rate_limit (60/hour unauthenticated, 5000/hour with a token).
/// Completion on the main queue.
- (void)checkGitHubTokenWithCompletion:(void (^)(BOOL valid, NSString * _Nullable login, NSInteger remaining, NSInteger limit, NSDate * _Nullable resetDate, NSError * _Nullable error))completion;

/// GitHub-wide search for an unmatched app's update source: repository
/// search by bundle ID first, then by app name, merged and scored
/// (LCUpdaterGitHubSearchPolicy), with a Releases IPA check on the
/// best candidates. Uses the stored token when present. Completion
/// is on the main queue; a partial failure (one query or a release
/// check) still returns the candidates that were found, with no
/// error — the error is only set when nothing could be searched.
- (void)searchGitHubCandidatesForAppName:(nullable NSString *)appName
                        bundleIdentifier:(nullable NSString *)bundleIdentifier
                              completion:(void (^)(NSArray<LCUpdaterGitHubCandidate *> *candidates, NSError * _Nullable error))completion;

/// Tweak search: exact owner/repo input fetches that repo
/// directly (kept even if fork/archived); otherwise bounded
/// topic/LiveContainer/general queries, merged, filtered and
/// ranked by LCUpdaterRankGitHubTweakCandidates, with a
/// Releases tweak-asset check on the shortlist. Empty input
/// browses LiveContainer tweaks. Completion on main queue.
- (void)searchGitHubTweakCandidatesForInput:(nullable NSString *)input
                                 completion:(void (^)(NSArray<LCUpdaterGitHubCandidate *> *candidates, NSError * _Nullable error))completion;

/// Dismiss-aware install is handled by the UI. This posts
/// `InstallAppNotification` and/or opens `livecontainer://install?url=…`.
- (void)triggerInstallOfURL:(NSURL *)downloadURL preferURLScheme:(BOOL)preferURLScheme;

+ (BOOL)inputLooksLikeGitHubRepo:(NSString *)input;
@end

NS_ASSUME_NONNULL_END
