// LCAppUpdater — Follow / priority-alert policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Following an app is its own opt-in, independent of the ordinary
// Update Alerts toggle: a followed app's update posts exactly one
// priority notification (naming the app and version) and is never
// also counted in the ordinary notification. Follow wins over
// ignore for notifications; the badge is untouched by following.
//
// This file is the pure decision layer (storage sanitizing,
// candidate partitioning, dedupe/seen-set arithmetic) so the
// follow/unfollow churn, ignore interaction and malformed-backup
// cases have host tests (Tests/LCUpdaterFollowPolicyTests.m).
// LCUpdaterNotifications owns persistence and posting.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Canonical follow key for a bundle ID: trimmed, lowercased, or
/// nil when the value is not a non-empty string. Bundle IDs are
/// case-insensitive everywhere in the plugin, follows included.
NSString * _Nullable LCUpdaterFollowBundleKey(id _Nullable bundleIdentifier);

/// Sanitize a stored/imported followed-apps value into the
/// canonical store: {lowercaseBundleID: {appName?, sourceRepos?}}.
/// `sourceRepos` records the GitHub repos (owner/repo) that listed
/// this bundle ID when the follow was recorded or last observed:
/// a repo with no linked bundle ID only *suggests* one from the
/// installed apps, so after uninstall its source app carries a
/// blank bundle ID and the follow would die without the recorded
/// repo identity. Malformed entries are dropped (non-string/blank
/// bundle IDs, values that are neither a dictionary nor a name
/// string); a string value is read as the app name. Case-variant
/// duplicates collapse to one entry, preferring one that carries
/// a name and merging their repo identities. Non-dictionary input
/// yields an empty dictionary. Field lengths are capped (bundle
/// key and app name 256, source repos as below): oversized fields
/// drop — an over-long name drops alone, an over-long bundle key
/// drops the entry — so a crafted backup cannot bloat defaults.
/// Oversized identity fields are never truncated into a
/// different identity.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterSanitizedFollowedApps(id _Nullable raw);

/// Sanitize followed-app baselines: {lowercaseBundleID:
/// {version, build?}}. A baseline records the source version that
/// was current when a not-yet-installed app was followed, so only
/// a later version alerts. Entries without a non-empty string
/// version are dropped; case-variant duplicates collapse to
/// the newest baseline (never merely the spelling that sorts
/// first — that could lower the floor and re-alert). Bundle
/// keys cap at 256 and version/build at 128 (the upstream
/// source-version cap); an oversized version or build drops
/// the entry whole — dropping only an oversized build would
/// widen the floor to the whole version.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterSanitizedFollowBaselines(id _Nullable raw);

/// YES when the (sanitized) followed store contains this bundle ID
/// in any case/spelling.
BOOL LCUpdaterFollowedAppsContain(
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSString * _Nullable bundleIdentifier);

/// Whether a Follow/Unfollow entry may be shown at all: a stable
/// (non-blank) bundle ID and not LCAppUpdater itself. A blank
/// bundle ID has no identity to follow by, and the plugin is
/// announced by the self-update check, so both get no entry
/// instead of a dead one. Detail and Manage pages share this gate.
BOOL LCUpdaterFollowEntryVisible(NSString * _Nullable bundleIdentifier,
                                 BOOL selfPlugin);

/// Equivalent bundle keys for one app under manual source
/// bindings: installed X bound to a source listing bundle Y is
/// the same app under both IDs, so following either must behave
/// as following the app (never double-notify, never show Follow
/// on the other identity's page). `bindingPairs` holds
/// two-element arrays of bundle IDs (any spelling); the result
/// is the transitive closure containing `bundleIdentifier`'s
/// key, sorted, or empty when it has no key.
NSArray<NSString *> *LCUpdaterFollowEquivalentBundleKeys(
    NSString * _Nullable bundleIdentifier,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs);

/// Binding-equivalence pairs from every resolved manual
/// binding. `resolvedPairs` holds [installedBundleID,
/// sourceBundleID] for each stored binding that resolved to a
/// library source app (any spelling); `installedBundleKeys`
/// and `libraryBundleKeys` name what is installed / listed
/// (any spelling). Pairs are canonicalized, deduped, and
/// self/malformed pairs drop. A pair also drops when its
/// installed key is installed AND the library lists that
/// bundle: a bundle-ID match exists then, the binding is
/// ignored for matching, and merging the identities would
/// follow/alert the wrong app. A pair whose installed key
/// is NOT installed is kept: after X is uninstalled, its
/// binding to source bundle Y must still make X and Y one
/// app from Y's side too (source page, source-only
/// candidate, unfollow), not only from X's.
NSArray<NSArray<NSString *> *> *LCUpdaterFollowBindingPairs(
    NSArray<NSArray<NSString *> *> * _Nullable resolvedPairs,
    NSArray<NSString *> * _Nullable installedBundleKeys,
    NSArray<NSString *> * _Nullable libraryBundleKeys);

/// Followed store with every given bundle key removed (any
/// spelling): unfollowing one identity of a binding-equivalent
/// app unfollows the app, so a dual follow recorded under both
/// X and Y never leaves the other identity still following.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowedAppsRemovingBundleKeys(
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSArray<NSString *> * _Nullable bundleKeys);

/// Baselines with every given bundle key removed: the baseline
/// goes with the follow, for every equivalent identity at once.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselinesRemovingBundleKeys(
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSString *> * _Nullable bundleKeys);

/// Seed-pending keys with every given bundle key removed (any
/// spelling), canonicalized and deduped: unfollowing an app
/// must also drop its pending baseline seed, or a later
/// re-follow inherits the stale pending entry and its first
/// source version is silently swallowed as the baseline.
NSArray<NSString *> *
LCUpdaterFollowSeedPendingKeysRemovingBundleKeys(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSArray<NSString *> * _Nullable bundleKeys);

/// Seed-pending keys still awaiting a seed after a restore
/// reconciliation: only keys whose app is still followed
/// (under its own ID or a binding equivalent) and still has
/// no baseline (under any equivalent). Residue for apps the
/// restore unfollowed, or that gained a baseline, drops
/// instead of unioning forever.
NSArray<NSString *> *
LCUpdaterFollowSeedPendingKeysStillAwaitingSeed(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs);

/// Binding pairs a config-restore reconciliation may use.
/// When the current snapshot predates the restored
/// sources/bindings (`snapshotStale`), its pairs describe the
/// pre-restore configuration: transferring a baseline or
/// keeping a seed-pending entry through one of those
/// equivalences would floor a restored follow from a binding
/// the restored configuration may not even have. A stale
/// snapshot therefore contributes NO pairs; the post-refresh
/// snapshot resolves equivalences again.
NSArray<NSArray<NSString *> *> *LCUpdaterRestoreBindingPairs(
    BOOL snapshotStale,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs);

/// Whether a manual follow must join seed-pending instead of
/// seeding its baseline now: whenever the version current at
/// follow time is not known from a successfully fetched
/// payload — no snapshot yet, a downloadable version known
/// only from a cache/error payload, or the app absent /
/// known only from cache/error with nothing downloadable.
/// The first known version then seeds as the floor instead
/// of alerting as if new. The two no-join answers: a seedable
/// downloadable version (the caller seeds now), and
/// present-but-locked in a fetched payload (a fetched
/// answer — the version alerts once unlocking makes it
/// downloadable, exactly like a restored follow clearing
/// pending without a baseline).
BOOL LCUpdaterFollowManualFollowJoinsSeedPending(
    BOOL hasSnapshot,
    BOOL hasSeedableDownloadable,
    BOOL hasDownloadable,
    BOOL presentWithoutDownloadableInFetchedPayload);

/// Seed-pending keys after a manual follow whose baseline is
/// unknown (`baselineUnknown`: a pre-restore snapshot, or
/// LCUpdaterFollowManualFollowJoinsSeedPending above): the app
/// joins seed-pending (canonicalized, deduped, capped at
/// 1000 with the new key always admitted) and seeds from the
/// first snapshot that knows its current version, like a
/// restored follow. Otherwise the pending set is unchanged
/// apart from canonicalization/capping (the caller seeds
/// now, or the fetched locked answer needs no seed).
NSArray<NSString *> *
LCUpdaterFollowSeedPendingKeysAfterManualFollow(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSString * _Nullable bundleIdentifier,
    BOOL baselineUnknown);

/// YES when any seed-pending key names one of `bundleKeys`
/// (the followed key plus its binding equivalents): that
/// app's baseline has not seeded yet, so its source-only
/// candidate is suppressed until it does.
BOOL LCUpdaterFollowSeedPendingCoversBundleKeys(
    NSArray<NSString *> * _Nullable pendingKeys,
    NSArray<NSString *> * _Nullable bundleKeys);

/// Whether a successfully fetched unlock payload — the redeem
/// preflight or the blank-code recovery fetch, neither of
/// which publishes a snapshot — clears one seed-pending
/// follow WITHOUT a baseline. That fetch is a fetched
/// seed-pending observation exactly like a fetched snapshot:
/// the app present in it with no downloadable version in the
/// payload and none anywhere else (the current snapshot's
/// other sources, cache included) is present-but-locked, so
/// pending clears and the version alerts once unlocking makes
/// it downloadable. Feeding the observation only to the
/// post-unlock refresh instead seeded the unlocked version
/// as the baseline, and the unlock never alerted. Absent
/// from the payload is not an observation (the fetched state
/// of that app is still unknown), a downloadable version in
/// the payload means the app was already unlocked (the
/// post-unlock refresh seeds that current version as the
/// floor, as a restore would), and a downloadable version
/// elsewhere may be the version current at follow/restore
/// time, so pending stays until a fetch seeds it.
/// `downloadableElsewhereKnown` is NO when there is no
/// current snapshot to consult, or the snapshot predates a
/// deferred restore (its sources/bindings are the
/// pre-restore configuration): downloadable-elsewhere is
/// then UNKNOWN, not NO — the restored configuration may
/// list a downloadable version current at follow/restore
/// time that the stale/absent snapshot cannot show — so
/// pending stays until a fresh snapshot answers. The caller
/// applies this to EVERY seed-pending app the payload lists,
/// not only the unlock target, and persists the clear before
/// redeeming/refreshing, so a kill or a failed redeem cannot
/// resurrect the pending entry the locked observation
/// already answered.
BOOL LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
    BOOL presentInFetchedPayload,
    BOOL downloadableInFetchedPayload,
    BOOL downloadableElsewhere,
    BOOL downloadableElsewhereKnown);

/// Whether a single-source refresh may publish its merge
/// into the snapshot it started from (`base`). The merge is
/// only valid while that base is still the published
/// snapshot and all generations agree: the base's own stamp
/// (`baseGeneration`), the generation at capture, and the
/// current generation. A base already stale at capture
/// (built before a restore/toggle/ignore/unlock bumped the
/// generation, with no newer snapshot published yet) must
/// not merge either — capture and current agreeing with
/// each other does not make the pre-change base current —
/// and a generation bump during the load likewise means
/// publishing would resurrect the pre-change snapshot. The
/// caller falls back to a full refresh instead.
BOOL LCUpdaterSingleSourceMergeCanPublish(
    BOOL latestSnapshotIsBase,
    NSUInteger baseGeneration,
    NSUInteger generationAtCapture,
    NSUInteger currentGeneration);

/// Whether a full/cache-only refresh build may publish over
/// the snapshot that was current when the build started.
/// The base identity AND the publish sequence must both be
/// unchanged (a single-source merge publishing during the
/// build advances the sequence and replaces the base; the
/// full build's per-source data may predate that merge, so
/// publishing would overwrite the newer source state), and
/// the state generation must not have moved. The caller
/// checks and assigns atomically (main queue +
/// persist lock, like the single-source merge) and
/// rebuilds once instead of publishing when this fails.
BOOL LCUpdaterFullRefreshCanPublish(
    BOOL latestSnapshotIsBase,
    NSUInteger basePublishSequence,
    NSUInteger currentPublishSequence,
    NSUInteger buildGeneration,
    NSUInteger currentGeneration);

/// Whether a snapshot handed to a page/badge may be applied:
/// only the currently published snapshot (identity), never an
/// unpublished disk-cache paint, an early-released discarded
/// build, or a completion superseded by a newer publish.
/// Nil is never applicable (applying it would wipe the page).
BOOL LCUpdaterSnapshotIsPublished(
    id _Nullable snapshot,
    id _Nullable latestSnapshot);

/// Whether a fetch may write its payload to the disk cache.
/// A cache written at or after this fetch started belongs to
/// a newer fetch and must not be overwritten by this one's
/// older-start data, deadline or not. Past the deadline the
/// write additionally requires a pre-existing cache (a
/// missing file was deleted/cleared while fetching and must
/// not be resurrected); before the deadline a missing cache
/// is the ordinary first write. Nil fetchStart (legacy
/// callers) keeps the deadline-only rule with the deadline
/// itself as the floor.
BOOL LCUpdaterCacheWriteAllowed(
    NSDate * _Nullable cacheModificationDate,
    NSDate * _Nullable fetchStart,
    BOOL deadlinePassed);

/// Whether a fetch may stamp health / tweak-marker state: a
/// stored stamp newer than this fetch's start means a newer
/// fetch already recorded its outcome, and this older-start
/// fetch must not overwrite it. No stored stamp (0) or no
/// fetchStart (unconditional writer, e.g. source removal)
/// always allows.
BOOL LCUpdaterStampWriteAllowed(
    NSTimeInterval storedStamp,
    NSDate * _Nullable fetchStart);

/// Whether a source deletion tombstone blocks a fetch's
/// cache/health/marker write: a fetch that started before
/// the deletion must not resurrect the deleted source's
/// artifacts, even if the source was re-added meanwhile
/// (the re-added source's own fetches start after the
/// tombstone and pass). No tombstone never blocks. A nil
/// fetchStart cannot prove it started after the deletion,
/// so an existing tombstone blocks it.
BOOL LCUpdaterDeletionTombstoneBlocks(
    NSDate * _Nullable tombstone,
    NSDate * _Nullable fetchStart);

/// Whether a cached/previous status may stand in for a
/// fetch in an IfNeeded build: only a clean success. An
/// error, a cache-fallback status (usedCache), or a last
/// failure newer than the last success means the source
/// is due a retry now — reusing it for the rest of the
/// TTL defeated the stale-retry path (the failure's own
/// lastRefresh kept it "fresh").
BOOL LCUpdaterCachedStatusReusableForIfNeeded(
    BOOL hasError,
    BOOL usedCache,
    NSDate * _Nullable lastFailureAt,
    NSDate * _Nullable lastSuccessAt);

/// Whether a cache-only build prefers the previous
/// snapshot's status over the disk-cache status: the
/// previous status wins when its lastRefresh is newer
/// than the cache file's mtime (the disk status's
/// lastRefresh), so a fresher in-memory result (success
/// or failure) is never regressed to older disk data.
/// A previous status with no lastRefresh never wins; a
/// dated previous status wins over an undated cache.
BOOL LCUpdaterCacheOnlyPrefersPrevious(
    NSDate * _Nullable previousLastRefresh,
    NSDate * _Nullable cacheLastRefresh);

/// Honest snapshot refreshedAt from per-source fetch
/// facts ({@"fetched": NSNumber BOOL,
/// @"lastSuccessAt": NSDate, both optional}): the newest
/// lastSuccessAt among sources whose payload was
/// successfully fetched, nil when none was — never a
/// fabricated assembly time. Malformed facts are ignored.
NSDate * _Nullable LCUpdaterRefreshedAtFromFetchFacts(
    NSArray<NSDictionary *> * _Nullable facts);

/// How many queued fetch jobs a bounded dispatcher may start
/// now: refill up to the in-flight cap, never past it, and
/// queued jobs stay off any thread until dispatched.
NSUInteger LCUpdaterFetchDispatchCount(
    NSUInteger queuedCount,
    NSUInteger inFlightCount,
    NSUInteger cap);

/// Cache policy for source-payload fetches (JSON source and
/// its ysign refetch, GitHub Releases): always
/// NSURLRequestReloadIgnoringLocalCacheData. Provenance
/// depends on it: `payloadSuccessfullyFetched` /
/// `successfullyFetched` claim a successful network fetch,
/// and follow baseline seeding trusts that claim. Under
/// NSURLRequestUseProtocolCachePolicy the shared URLCache
/// could serve a still-fresh cached response as an apparent
/// network success — bytes possibly older than the version
/// current at follow/restore time — so seeding from it
/// would clear seed-pending and then alert for that
/// already-current version. Bypassing URLCache on every
/// source-payload fetch keeps "successfully fetched" a
/// network fact. (Other fetches keep their own policies;
/// this is not the fetchURL default.)
NSURLRequestCachePolicy LCUpdaterSourcePayloadCachePolicy(void);

/// Baselines after applying a seed/advance to a whole
/// equivalent group: the newest baseline wins — among the
/// group's existing baselines and the proposed version/build —
/// and is written under every key in the group, so dual
/// follows can never diverge (a seed from an older respelling
/// never lowers the floor, an advance under one identity
/// raises both). A nil/blank proposed version reconciles the
/// existing baselines across the group without adding one.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselinesByApplyingBaseline(
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSString *> * _Nullable bundleKeys,
    NSString * _Nullable version,
    NSString * _Nullable buildVersion);

/// Baselines reconciled across equivalent groups (each group
/// is the bundle keys naming one app): per group the newest
/// existing baseline is written under every key in the group.
/// Groups with no baseline are left alone.
NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselinesReconciledAcrossGroups(
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSArray<NSString *> *> * _Nullable groups);

/// Config-restore reconciliation of the follows+baselines
/// pair, which must never restore as two independent keys:
/// `restoredFollows` / `restoredBaselines` are nil when the
/// backup does not carry that key. The effective follows are
/// the restored ones when present, else the existing ones.
/// Baselines for non-followed apps drop (an orphan baseline
/// would suppress a later follow's alerts); a baseline under
/// a binding equivalent of a followed app transfers to it
/// (newest wins across equivalents). A followed app with no
/// baseline keeps its existing baseline only when it was
/// already followed before the restore and the backup carried
/// no baselines key; otherwise it seeds from `currentVersions`
/// ({bundleKey: {version, build?}}, the newest downloadable
/// source version) so the version current at restore does not
/// alert immediately, or — when no current version is known
/// yet — is reported in `outSeedPendingKeys` for seeding when
/// the source first appears, instead of inheriting a stale
/// orphan baseline. Neither key in the backup leaves both
/// stores untouched (sanitized).
void LCUpdaterReconcileRestoredFollowState(
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredBaselines,
    NSDictionary<NSString *, NSDictionary *> * _Nullable existingFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable existingBaselines,
    NSDictionary<NSString *, NSDictionary *> * _Nullable currentVersions,
    NSArray<NSArray<NSString *> *> * _Nullable bindingPairs,
    NSDictionary<NSString *, NSDictionary *> * _Nullable * _Nullable outFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable * _Nullable outBaselines,
    NSArray<NSString *> * _Nullable * _Nullable outSeedPendingKeys);

/// Whether a notification can actually be seen under the
/// current system settings: authorized (authorized /
/// provisional / ephemeral) AND at least one presentation
/// surface enabled — provisional delivery counts on its own
/// (quiet Notification Center delivery), otherwise a banner
/// (alert), Notification Center, or lock-screen entry must be
/// on. Authorized with every surface off must not post (and
/// must not burn dedupe): the alert would be recorded unseen.
BOOL LCUpdaterNotificationSettingsPresentable(
    BOOL authorized, BOOL provisional, BOOL alertEnabled,
    BOOL notificationCenterEnabled, BOOL lockScreenEnabled);

/// Whether one source version counts as downloadable for follow
/// seeding/candidates. This matches the UI's unlock semantics:
/// the lock flag alone does not make a version undownloadable —
/// a post-unlock payload keeps lock:1 while carrying real
/// download URLs, and the UI only offers Unlock when a locked
/// app has NO downloadable version. So a version with a
/// policy-allowed, non-rejected download URL is downloadable
/// whether or not its app is flagged locked; `locked` is taken
/// (and deliberately ignored) so call sites state the semantics
/// instead of re-deriving them.
BOOL LCUpdaterFollowVersionIsDownloadable(BOOL locked,
                                          BOOL downloadRejected,
                                          BOOL downloadURLAllowed);

/// Whether a manual binding's source identity may stand in for
/// the bound bundle key in follow selection. Mirrors the
/// binding-pair rule: when the bound app is installed AND the
/// library lists its bundle ID, a bundle match exists, the
/// binding is ignored for matching, and following it into the
/// bound source would alert/seed from the wrong app. Otherwise
/// (uninstalled, or no bundle listing) the binding is the only
/// identity a blank-bundle source app has, and it must count.
BOOL LCUpdaterFollowBindingIdentityUsable(BOOL boundKeyInstalled,
                                          BOOL libraryListsBoundKey);

/// Whether a source app belongs to a followed app's source-only
/// selection. `sourceBundleKey` is the app's canonical bundle
/// key (nil when blank), `wantedBundleKeys` the followed key
/// plus its binding equivalents, `storedSourceRepos` the repo
/// identities recorded on the follow entry, and
/// `boundToWantedKey` whether a usable manual binding (above)
/// resolves a wanted key to exactly this app. Included when:
/// the bundle key is wanted; or the app is the bound source
/// (its bundle may be blank — that is the point); or it is a
/// GitHub app from a recorded repo whose bundle is blank or
/// wanted. A recorded repo now listing a DIFFERENT bundle is
/// excluded: it was re-linked/re-suggested to another app, and
/// following it would re-point the follow at that app.
BOOL LCUpdaterFollowSourceAppIncluded(
    NSString * _Nullable sourceBundleKey,
    BOOL isGitHub,
    NSString * _Nullable gitHubFullName,
    NSArray<NSString *> * _Nullable wantedBundleKeys,
    NSArray<NSString *> * _Nullable storedSourceRepos,
    BOOL boundToWantedKey);

/// One source version reduced to what source-only follow
/// selection needs. `downloadable` is per-version
/// (LCUpdaterFollowVersionIsDownloadable): this version's
/// download passes the download-URL policy, lock flag or not
/// (a locked app's downloadable version, or a rejected
/// download on the newest version, must not hide a
/// downloadable version elsewhere in the list).
@interface LCUpdaterFollowSourceVersion : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
/// Other bundle IDs naming this same app through a manual
/// source binding (installed X bound to source bundle Y).
/// Following, dedupe, baseline and ordinary exclusion all
/// resolve through the aliases, so following Y alerts the
/// installed X update once (never also ordinarily / as a
/// source-only app), and a version announced under one
/// identity dedupes under the other.
@property (nonatomic, copy, nullable)
    NSArray<NSString *> *aliasBundleIdentifiers;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, assign) BOOL downloadable;
/// Per-version provenance: the owning source status's payload
/// came from a successful network fetch — not the disk cache
/// (relaunch / TTL cache read, where `usedCache` is NO), not
/// a URLCache-served response (source-payload fetches bypass
/// URLCache via LCUpdaterSourcePayloadCachePolicy, so a
/// success is a network success), not an error fallback
/// serving cached bytes, and not a disabled source.
/// Baseline seeding from seed-pending trusts only
/// this: a cache/error payload may list a version older than
/// the one current at restore/follow time, and seeding from
/// it would clear the pending entry and then alert for that
/// already-current version once a fetch succeeds.
@property (nonatomic, assign) BOOL successfullyFetched;
@end

/// Newest source versions by the shared version comparator
/// across ALL versions of every matching source app — never
/// just each app's date-ordered latestVersion, where a hotfix
/// published after a major (or a locked newest) hides the
/// major / an older downloadable version.
@interface LCUpdaterFollowSourceSelection : NSObject
/// Newest downloadable version, or nil when none downloads.
@property (nonatomic, strong, nullable)
    LCUpdaterFollowSourceVersion *newestDownloadable;
/// Newest version overall, downloadable or not.
@property (nonatomic, strong, nullable)
    LCUpdaterFollowSourceVersion *newestOverall;
/// The version a seed-pending baseline may seed from:
/// `newestDownloadable` when its owning status was
/// successfully fetched, else nil. Deliberately NOT the
/// newest fetched version when a newer downloadable version
/// sits in a cache/error payload — seeding the older fetched
/// floor and clearing pending would alert for that newer
/// already-current version in the same wave. Nil keeps the
/// app seed-pending (and its source-only candidate
/// suppressed) until a successful fetch lists the newest
/// downloadable version — unless
/// `presentWithoutDownloadableInFetchedPayload` below says
/// the fetched payload already answered.
@property (nonatomic, strong, nullable)
    LCUpdaterFollowSourceVersion *newestSeedableDownloadable;
/// YES when a successfully fetched payload lists this app
/// and NO version anywhere (fetched, cache or error) is
/// downloadable: the app is present but locked /
/// undownloadable right now. That is a fetched answer, not
/// an unknown: a seed-pending follow clears WITHOUT a
/// baseline, mirroring a manual follow of a locked app
/// (which never joins seed-pending), so the version alerts
/// once unlocking makes it downloadable instead of being
/// seeded as the floor and swallowed. NO when the app is
/// absent, when it is known only from a cache/error
/// payload (the fetched state is still unknown, so pending
/// stays), and whenever any downloadable version exists —
/// a cache-only downloadable version keeps pending until
/// its fetch succeeds and seeds, exactly as
/// `newestSeedableDownloadable` being nil requires.
@property (nonatomic, assign)
    BOOL presentWithoutDownloadableInFetchedPayload;
@end

LCUpdaterFollowSourceSelection *LCUpdaterSelectFollowSourceVersions(
    NSArray<LCUpdaterFollowSourceVersion *> * _Nullable versions);

/// One app update reduced to what notification partitioning needs.
/// Installed candidates come from snapshot update matches;
/// not-installed candidates are the newest source version of a
/// followed app that is not installed (a followed source app
/// alerts on new source versions even before it is installed).
@interface LCUpdaterFollowCandidate : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
/// Other bundle IDs naming this same app through a manual
/// source binding (installed X bound to source bundle Y).
/// Following, dedupe, baseline and ordinary exclusion all
/// resolve through the aliases, so following Y alerts the
/// installed X update once (never also ordinarily / as a
/// source-only app), and a version announced under one
/// identity dedupes under the other.
@property (nonatomic, copy, nullable)
    NSArray<NSString *> *aliasBundleIdentifiers;
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
/// Installed-app update match (vs. source-only latest version).
@property (nonatomic, assign) BOOL installed;
/// Per-app ignore. Ignored + followed still priority-notifies
/// (follow wins); ignored alone stays out of the ordinary set.
@property (nonatomic, assign) BOOL ignored;
/// LCAppUpdater itself bound/added as an app source: announced
/// once as the plugin update, never as an app update.
@property (nonatomic, assign) BOOL selfPlugin;
/// Source-only candidate whose newest source version cannot be
/// downloaded (locked/paid, download rejected, or no download
/// URL). Skipped for priority without burning dedupe or claiming
/// the bundle, so the same version alerts once it becomes
/// downloadable and an older downloadable version in the same
/// wave can still alert; it stays pending (below), so an
/// ordinary seen mark for it survives while it is locked.
@property (nonatomic, assign) BOOL sourceDownloadUnavailable;
/// Source-only candidate for a followed app whose baseline
/// is still seed-pending (restored/manual follow whose
/// current version is not yet known from a successful
/// fetch). Suppressed for priority without burning dedupe —
/// the version current at restore/follow time is the floor,
/// not news — but still pending, so its ordinary seen mark
/// survives pruning while it waits. Installed candidates
/// are never suppressed by this flag.
@property (nonatomic, assign) BOOL baselineSeedPending;
@end

/// Stable priority-dedupe identity: "follow:<bundle>|<version>|<build>"
/// with the bundle lowercased and version/build in the shared
/// canonical form (LCUpdaterVersionCanonicalComponent — the
/// comparator's own parse, so ordering and dedupe agree):
/// "v2.0", "2" and "2.0.0" are all "2.0", build "020.0" is
/// "20", "2.0:beta" / "2.0-Beta" are "2.0-beta",
/// "2.0-beta.1" / "2.0-beta1" / "2.0-Beta01" are
/// "2.0-beta.1", a numeric build's suffix drops ("20a" and
/// "20b" are both "20"), and a non-numeric "Beta01" matches
/// "beta1". A respelling
/// of the same version therefore dedupes instead of
/// re-notifying, and a stored legacy mark in any of those
/// spellings canonicalizes to the same identity. Build is kept
/// when known (a new build re-notifies), but dedupe matching
/// treats an unknown build on either side as the same update,
/// so build unknown -> known (or known -> unknown) does not
/// re-notify. Version/
/// build are the stable target identity (never display text, which
/// carries asset names and localized tags). Nil without a bundle
/// ID. A component containing '%', '|' or a newline is
/// percent-escaped (%25/%7C/%0A/%0D, applied to every component),
/// so a crafted version/build/bundle can neither collide with a
/// different update's identity nor break newline-joined storage;
/// ordinary components keep the exact stored shape they have
/// always had.
NSString * _Nullable LCUpdaterFollowNotificationIdentifier(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable version,
    NSString * _Nullable buildVersion);

/// Ordinary-set identity for one app update:
/// "app:<bundle>|<version>|<build>", bundle lowercased — the same
/// shape (and escaping) as the priority identity, so a stored set
/// from before follows existed parses unchanged.
NSString * _Nullable LCUpdaterOrdinaryAppIdentifier(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable version,
    NSString * _Nullable buildVersion);

/// Ordinary-set identity for the plugin update: "plugin:<version>"
/// (trimmed, escaped like the identities above).
NSString *LCUpdaterPluginUpdateIdentifier(
    NSString * _Nullable version);

/// Canonical form of a stored notification identifier
/// (app:/follow:/tweak:/plugin:), for migrating stored sets:
/// escapes are decoded, version/build trimmed, then the identity
/// is rebuilt — so a legacy mark stored with a padded version or
/// an unescaped '%' still matches the current candidate. An
/// identifier whose component count is ambiguous (a legacy
/// crafted '|' inside a component) is returned unchanged; the
/// alias checks below still match it where feasible.
NSString *LCUpdaterCanonicalizedNotificationIdentifier(
    NSString *identifier);

/// Newest `limit` identifiers (tail), order preserved: the
/// 500-entry eviction for the stored notified-identifier sets.
/// nil input or a zero limit yields @[]; at or under the limit
/// the input is returned as-is.
NSArray<NSString *> *LCUpdaterIdentifiersCappedToLimit(
    NSArray<NSString *> * _Nullable identifiers, NSUInteger limit);

/// Candidates that should post a priority notification now:
/// followed, not the self plugin, downloadable, identity not
/// already in `notifiedIdentifiers` (legacy unescaped/padded
/// spellings of the same identity count as notified), and — for
/// a not-installed candidate with a follow baseline — strictly
/// newer than the baseline under the shared version comparator
/// (a respelling like "v2.0" vs "2.0", a whitespace-padded build,
/// or a downgrade past the baseline is not news). One candidate
/// per bundle ID (the first wins) so an app never posts twice in
/// one wave. Ignored candidates are included (follow wins).
NSArray<LCUpdaterFollowCandidate *> *LCUpdaterPriorityFollowCandidates(
    NSArray<LCUpdaterFollowCandidate *> * _Nullable candidates,
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps,
    NSDictionary<NSString *, NSDictionary *> * _Nullable baselines,
    NSArray<NSString *> * _Nullable notifiedIdentifiers);

/// Ordinary-visible app identifiers: installed, not followed, not
/// ignored, not the self plugin. Followed apps are excluded here
/// because their priority notification is the announcement; they
/// are never also counted in the ordinary body.
NSArray<NSString *> *LCUpdaterOrdinaryVisibleAppIdentifiers(
    NSArray<LCUpdaterFollowCandidate *> * _Nullable candidates,
    NSDictionary<NSString *, NSDictionary *> * _Nullable followedApps);

/// Every pending app identifier (installed and source-only,
/// followed, ignored and download-unavailable included, self
/// plugin excluded). Used to prune the ordinary seen set:
/// identifiers still pending stay seen across follow/unfollow
/// and ignore/restore, so moving an app in or out of the
/// ordinary set never re-fires the ordinary notification — a
/// priority-announced source version that locks keeps its mark
/// while unavailable instead of re-firing ordinarily when it
/// returns after an unfollow; identifiers that disappeared are
/// dropped, so the same update reappearing later notifies again
/// (unless the follow dedupe store already announced it: see
/// LCUpdaterOrdinaryNewIdentifiersWithFollowNotified).
NSArray<NSString *> *LCUpdaterPendingAppIdentifiers(
    NSArray<LCUpdaterFollowCandidate *> * _Nullable candidates);

/// Whether the ordinary notification should post: alerts enabled
/// and at least one visible identifier is new.
BOOL LCUpdaterShouldNotifyOrdinarySet(
    BOOL enabled,
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable seenIdentifiers);

/// Ordinary-new identifiers also consulting the follow
/// (priority) dedupe store: a version already announced by a
/// priority notification is never new ordinarily, even when its
/// ordinary seen mark was pruned while the version had
/// disappeared or locked and the app was unfollowed meanwhile.
/// Follow identifiers match their ordinary-shape equivalents
/// (normalized spelling, unknown build either side).
NSArray<NSString *> *
LCUpdaterOrdinaryNewIdentifiersWithFollowNotified(
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable seenIdentifiers,
    NSArray<NSString *> * _Nullable followNotifiedIdentifiers);

/// LCUpdaterShouldNotifyOrdinarySet with the follow dedupe
/// store consulted as above.
BOOL LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
    BOOL enabled,
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable seenIdentifiers,
    NSArray<NSString *> * _Nullable followNotifiedIdentifiers);

/// Seen set to store after the ordinary notification posts: the
/// visible identifiers plus previously seen identifiers that are
/// still pending (followed/ignored apps keep their seen mark, so
/// unfollowing/restoring the same version does not renotify).
/// Sorted, unique.
NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterNotify(
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable previousSeenIdentifiers,
    NSArray<NSString *> * _Nullable pendingIdentifiers);

/// Seen set after priority notifications post: previous seen plus
/// the ordinary-shape identifiers of the priority-notified
/// updates, so unfollowing the same version later does not make
/// it a "new" ordinary update. Sorted, unique.
NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiersAfterPriorityNotify(
    NSArray<NSString *> * _Nullable previousSeenIdentifiers,
    NSArray<NSString *> * _Nullable priorityOrdinaryIdentifiers);

/// Seen set pruned by an authoritative evaluation (every leg of
/// the wave finished successfully, so the pending set is whole):
/// previously seen identifiers that are still pending survive —
/// in canonical form, matched against legacy spellings too —
/// and disappeared identifiers drop, so the same update
/// reappearing later notifies again. Applied on every
/// authoritative evaluation, even when nothing posts or only
/// priority notifications post; otherwise a disappeared update's
/// mark would linger and suppress its return. `markVisibleSeen`
/// additionally unions the visible identifiers and is only for
/// evaluations where the ordinary notification is enabled and
/// nothing visible is new (the visible set was already seen):
/// marking unseen visible identifiers without posting would
/// suppress the notification when the user later enables alerts
/// or grants permission. Sorted, unique.
NSArray<NSString *> *
LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
    NSArray<NSString *> * _Nullable visibleIdentifiers,
    NSArray<NSString *> * _Nullable previousSeenIdentifiers,
    NSArray<NSString *> * _Nullable pendingIdentifiers,
    BOOL markVisibleSeen);

NS_ASSUME_NONNULL_END
