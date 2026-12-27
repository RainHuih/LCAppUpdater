// LCAppUpdater — installed release-tag alias policy (issue #32).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// When a source's declared version (e.g. a GitHub release tag 1.2.7)
/// differs from the IPA's internal version (e.g. 1.1.5), installing
/// that release must not re-report as an update forever. On a
/// confirmed install we record declared -> actual, keyed by the
/// INSTALLED bundle ID + source key + declared version + declared
/// build + asset identity (the canonical download URL of the exact
/// asset installed), so another source, another declared build, a
/// different asset variant of the same release, or a different
/// installed bundle can never be suppressed by it. Records are effectively permanent (expiry
/// reintroduced #32); a later
/// proven install of the same asset overwrites the record and
/// extends the expiry (a repack's new actual version/build is what
/// must be suppressed, not the first one seen). A record made
/// while the actual build was unknown carries no actualBuild
/// and matches only an installed app whose build is likewise
/// unknown: a known installed build may be a different build
/// of the same version, which the unknown-build record proves
/// nothing about (this also governs pre-existing no-build
/// records — no migration, they simply stop matching known
/// builds). Re-recording with an unreadable build never
/// downgrades a live record that knows the build for the same
/// actual version. A proven install
/// whose actual version and build equal the declared ones clears
/// the record; actual == declared with a different build records
/// that build instead. Legacy records without source/asset/expiry
/// metadata never match (fail closed): recording or matching
/// without an asset identity is a no-op. A declared version
/// carrying its build as a trailing " (build)" suffix with no
/// separate declared build normalizes to that version + build,
/// so the split (record) and raw (query) spellings key alike.
/// Posted (on the recording thread) whenever recording actually
/// changes the stored alias dictionary — a new/overwritten alias
/// or a cleared one. Snapshot classification reads aliases, so
/// observers must refresh the snapshot/badge/detail from it:
/// without this the recorded alias only took effect on some
/// later unrelated refresh and the detail kept showing
/// "Update available" for the release just installed (#32).
FOUNDATION_EXPORT NSString * const
    LCUpdaterInstalledReleaseAliasDidChangeNotification;
FOUNDATION_EXPORT void LCUpdaterRecordInstalledReleaseAlias(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild);
/// Reverse attribution (dictionary layer below): whether any
/// recorded alias proves a source produced the installed app.
/// Whole-source reverse attribution is
/// GitHub-only: a JSON source key is shared by every listing
/// in that source, so bundle+sourceKey would match them all
/// (JSON listings attribute by exact asset instead, below).
/// For a GitHub repo
/// (one repo, one app) attribution is independent of the
/// currently installed version/build — upgrading or rolling
/// back through another route must not lose the link, and a
/// same-version reinstall must not be what revives it; the
/// exact-alias Matches check below remains the only
/// update-suppression test. An unlink tombstone for this
/// bundle+source blocks reverse attribution (suppression is
/// kept). Matching fallback for a GitHub source whose declared
/// bundle is nil/unmatched (#32). Callers that aggregate must
/// still pick only the most recent source (below): a fork and
/// the official repo both having aliases must not merge.
FOUNDATION_EXPORT BOOL LCUpdaterInstalledReleaseAliasMatches(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);
/// Pure record/match over an alias dictionary (host-testable).
/// `now` is seconds since 1970. Recording returns the new
/// dictionary (or the input unchanged when nothing should change).
FOUNDATION_EXPORT NSDictionary *LCUpdaterReleaseAliasDictionaryRecording(
    NSDictionary * _Nullable aliases,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild,
    NSTimeInterval now);
FOUNDATION_EXPORT BOOL LCUpdaterReleaseAliasDictionaryMatches(
    NSDictionary * _Nullable aliases,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild,
    NSTimeInterval now);
FOUNDATION_EXPORT BOOL LCUpdaterReleaseAliasDictionaryHasSource(
    NSDictionary * _Nullable aliases,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild,
    NSTimeInterval now);
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterReleaseAliasKey(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey);
/// The single GitHub source key reverse attribution may use for
/// this bundle: the live, non-tombstoned alias with the most
/// recent recordedAt (deterministic tie-break). Nil when none.
/// Compute once per installed app and compare listing keys
/// against it — never re-derive per listing.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(
    NSDictionary * _Nullable aliases,
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSTimeInterval now);
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterInstalledReleaseAliasMostRecentSourceKey(
    NSString * _Nullable installedBundleIdentifier);
/// As above, also yielding the winning alias's recordedAt
/// (0 when none) so callers can rank alias evidence against
/// an auto binding's boundAt: a stale auto binding must not
/// override a newer proven alias.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterReleaseAliasDictionaryMostRecentSourceKeyWithRecordedAt(
    NSDictionary * _Nullable aliases,
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSTimeInterval now,
    NSTimeInterval * _Nullable outRecordedAt);
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterInstalledReleaseAliasMostRecentSourceKeyWithRecordedAt(
    NSString * _Nullable installedBundleIdentifier,
    NSTimeInterval * _Nullable outRecordedAt);
/// Every live alias source key for this bundle (GitHub and
/// JSON), sorted. Unlink tombstones all of them: tombstoning
/// only the most recent let an older alias source revive the
/// link the moment the newest was blocked.
FOUNDATION_EXPORT NSArray<NSString *> *
LCUpdaterReleaseAliasDictionarySourceKeys(
    NSDictionary * _Nullable aliases,
    NSString * _Nullable installedBundleIdentifier,
    NSTimeInterval now);
FOUNDATION_EXPORT NSArray<NSString *> *
LCUpdaterInstalledReleaseAliasSourceKeys(
    NSString * _Nullable installedBundleIdentifier);
/// Exact-asset attribution for JSON listings: a live alias
/// for bundle+source+declared+asset proves THIS listing
/// produced the installed app, without claiming every other
/// listing sharing the JSON source key. Version-independent
/// like GitHub reverse attribution; tombstone-blocked.
/// Returns the alias recordedAt, or 0 when none.
FOUNDATION_EXPORT NSTimeInterval
LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(
    NSDictionary * _Nullable aliases,
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey,
    NSTimeInterval now);
FOUNDATION_EXPORT NSTimeInterval
LCUpdaterInstalledReleaseAliasExactAssetRecordedAt(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable assetKey);
/// HasSource over explicit dictionaries (host-testable).
FOUNDATION_EXPORT BOOL
LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(
    NSDictionary * _Nullable aliases,
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSTimeInterval now);
/// Unlink tombstones: bundle+source pairs the user explicitly
/// unlinked. They clear reverse attribution and block
/// auto-rebinding until an explicit manual Link clears them;
/// exact-alias update suppression is deliberately unaffected.
FOUNDATION_EXPORT NSDictionary *
LCUpdaterReleaseAliasTombstonesRecording(
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    NSTimeInterval now);
/// Clear tombstones for one bundle+source, or every tombstone
/// for the bundle when sourceKey is nil. Manual Link clears
/// only the linked source: clearing the whole bundle revived
/// every other source the user had unlinked.
FOUNDATION_EXPORT NSDictionary *
LCUpdaterReleaseAliasTombstonesClearing(
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
FOUNDATION_EXPORT BOOL LCUpdaterReleaseAliasTombstoneBlocks(
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
/// Persist an unlink tombstone (posts the change notification
/// when it changes anything).
FOUNDATION_EXPORT void LCUpdaterRecordInstalledReleaseAliasUnlink(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
/// Clear unlink tombstones on explicit manual Link (the
/// linked bundle+source only; nil clears the whole bundle
/// and is not for manual Link).
FOUNDATION_EXPORT void LCUpdaterClearInstalledReleaseAliasUnlink(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
FOUNDATION_EXPORT BOOL LCUpdaterInstalledReleaseAliasUnlinkBlocks(
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey);
/// Post the alias-change notification without recording: an
/// auto-binding created/repointed outside alias recording
/// (actual == declared records no alias) must still refresh
/// snapshot classification.
FOUNDATION_EXPORT void
LCUpdaterPostInstalledReleaseAliasDidChange(void);
/// Config restore: replace one alias store wholesale under
/// the alias store lock. `defaultsKey` must be the aliases or
/// tombstones defaults key; anything else is ignored. Does
/// NOT post the change notification — restore posts once for
/// the whole configuration after every key lands.
FOUNDATION_EXPORT void LCUpdaterRestoreInstalledReleaseAliasStore(
    NSString * _Nullable defaultsKey,
    NSDictionary * _Nullable value);
/// Monotonic counter bumped on every alias/tombstone change
/// (the same events that post the did-change notification).
/// Caches of alias-derived attribution key by this so an
/// unrelated state change does not force an evidence rescan,
/// while an alias change always invalidates them.
FOUNDATION_EXPORT NSUInteger
LCUpdaterInstalledReleaseAliasGeneration(void);
/// Auto-binding decision for a proven install (GitHub repo
/// or JSON source). Create only when the source's declared
/// bundle is nil/mismatched (a declared match needs no
/// binding and must not lock the app to this source);
/// repoint only an existing AUTO binding (genuine auto=@YES)
/// to a newer proven source — including a declared-match
/// source, so a stale auto binding cannot keep overriding
/// the latest proven origin; never touch a manual binding;
/// a tombstone blocks both.
typedef NS_ENUM(NSInteger, LCUpdaterAutoBindingDecision) {
    LCUpdaterAutoBindingDecisionNone = 0,
    LCUpdaterAutoBindingDecisionCreate,
    LCUpdaterAutoBindingDecisionRepoint,
};
FOUNDATION_EXPORT LCUpdaterAutoBindingDecision
LCUpdaterAutoBindingDecisionFor(
    NSDictionary * _Nullable existingBinding,
    NSString * _Nullable declaredBundleIdentifier,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable sourceKey,
    BOOL tombstoneBlocks);
/// YES only for a genuine auto=@YES marker (never a truthy
/// string/number from a malformed import).
FOUNDATION_EXPORT BOOL LCUpdaterBindingIsAuto(
    NSDictionary * _Nullable binding);
/// Source key a stored binding points at (gh:owner/repo or
/// the canonical JSON URL), in the alias/tombstone key space.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterBindingSourceKey(
    NSDictionary * _Nullable binding);
/// Attribution ranking between a stored binding and alias
/// evidence: manual binding always wins; an auto binding
/// wins unless a different source's alias was recorded after
/// the binding was bound (boundAt; a legacy auto binding
/// without boundAt loses to any timed alias). No binding:
/// alias evidence stands.
FOUNDATION_EXPORT BOOL LCUpdaterAttributionPrefersAlias(
    NSDictionary * _Nullable binding,
    NSString * _Nullable aliasSourceKey,
    NSTimeInterval aliasRecordedAt);
/// Self-heal candidate selection: given marker-matching
/// archive candidates (@{bundle, sourceKey, modifiedAt,
/// fileName}), the indexes to auto-bind — exactly one per
/// bundle, the newest archive (deterministic tie-break).
/// Binding every candidate in scan order let the oldest
/// archive win and flip-flopped the binding (with a change
/// notification per repoint) on every reconcile.
FOUNDATION_EXPORT NSArray<NSNumber *> *
LCUpdaterSelfHealCandidateIndexes(
    NSArray<NSDictionary *> * _Nullable candidates);
/// Source key in the alias key space: GitHub keys lowercased;
/// JSON source URLs spelling-normalized (http/https, www,
/// proxy-prefixed, GitHub-raw/jsDelivr, trailing slash and
/// percent-encoding spellings of one source key alike, the
/// same equivalence source-list dedupe applies). Compare
/// listing source keys against alias source keys only in
/// this space. Nil for empty input.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterReleaseAliasNormalizedSourceKey(
    NSString * _Nullable sourceKey);
/// Freshest exact-asset alias evidence among candidate
/// listings (@{sourceKey, declaredVersion, declaredBuild,
/// assetKey}), as @{index, recordedAt, sourceKey}, or nil.
/// One stored-dictionary read for the whole scan; ranking is
/// recordedAt descending, then source key, then index.
FOUNDATION_EXPORT NSDictionary * _Nullable
LCUpdaterReleaseAliasDictionaryExactAssetEvidence(
    NSDictionary * _Nullable aliases,
    NSDictionary * _Nullable tombstones,
    NSString * _Nullable installedBundleIdentifier,
    NSArray<NSDictionary *> * _Nullable candidates,
    NSTimeInterval now);
FOUNDATION_EXPORT NSDictionary * _Nullable
LCUpdaterInstalledReleaseAliasExactAssetEvidence(
    NSString * _Nullable installedBundleIdentifier,
    NSArray<NSDictionary *> * _Nullable candidates);
/// Self-heal eligibility for one archive candidate: the
/// archive must predate (or coincide with) the marker that
/// proves the install — an archive downloaded after the
/// install cannot be its origin — the source must be
/// bindable and not tombstoned, a manual binding is never
/// crossed, an auto binding bound after the archive was
/// committed is newer evidence and is not repointed back,
/// and a declared-match candidate only repoints an existing
/// auto binding (bundle-ID matching links it otherwise).
FOUNDATION_EXPORT BOOL LCUpdaterSelfHealCandidateEligible(
    NSTimeInterval archiveModifiedAt,
    NSTimeInterval markerInstalledAt,
    BOOL declaredMatchesInstalled,
    BOOL hasBinding,
    BOOL bindingIsAuto,
    BOOL boundSourceMatchesCandidate,
    NSTimeInterval boundAt,
    BOOL tombstoneBlocks,
    BOOL bindable);
/// Candidate indexes in self-heal try order: grouped by
/// bundle, newest archive first (deterministic tie-break).
/// The caller tries each bundle's candidates in order until
/// one binds, so an unbindable newest archive does not
/// block an older bindable one.
FOUNDATION_EXPORT NSArray<NSNumber *> *
LCUpdaterSelfHealCandidateOrderIndexes(
    NSArray<NSDictionary *> * _Nullable candidates);
NS_ASSUME_NONNULL_END
