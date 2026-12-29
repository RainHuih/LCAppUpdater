// LCAppUpdater — pre-update backup and rollback eligibility policy
// (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// An installed app cannot be extracted back into an IPA, so an app
// "backup" is only ever an archive that already exists in Downloads
// for the exact installed bundle ID + version. This policy decides
// which archive that is, which archived older version a one-tap
// rollback installs, and when the pre-update backup's protection
// from automatic pruning/cleanup ends. It never fabricates a
// backup: no exact-version archive means no backup, and the UI
// says so. Bundle identity always comes from the archive index,
// never from a file name or display name, so an unindexed archive
// (unknown bundle ID) is eligible for neither role.
//
// Protection semantics: while an update (or rollback) install is
// pending, the designated backup is exempt from per-app keep-count
// pruning and the global size cap. Explicit user deletion — the
// file alone, Clear All, Storage Clean Selected — still deletes
// it; the flag guards against automatic deletion only. Protection ends only when the
// install is confirmed successful (verified usable, uniquely
// attributed — see LCUpdaterArchivePolicy); a finished-but-failed
// signing, a cancelled handoff, or an ambiguous overlap keeps it.
// After confirmation the ordinary retention rule applies again:
// keep 1-3 returns the backup to pruning, keep 0 deletes it (the
// same confirmed-install cleanup that removes the installed IPA).
//
// A rollback is an explicit install of an older archive. It is not
// an update: it never counts toward the update badge and never
// sets or clears the app's ignore state. After a rollback the
// newer version legitimately shows as an available update again
// (unless the app is ignored, which rollback leaves untouched).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Archive-index fields marking the designated pre-update backup.
/// Stored on the backup's own index entry; the directory scan stays
/// authoritative for what exists.
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupIndexKey;
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupForVersionIndexKey;
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupSinceIndexKey;
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupHandoffDateIndexKey;
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupUpdateFileIndexKey;
/// Flow-scoped designation tokens (UUID strings) holding this
/// backup: one per in-flight flow, refcounted by list membership
/// so one flow cancelling never clears another flow's protection.
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupDesignationsIndexKey;
/// Build number of the pending install's target version, recorded
/// alongside the target version so release/delete attribution can
/// require an exact version+build match with the installed marker.
FOUNDATION_EXPORT NSString * const LCUpdaterPreUpdateBackupForBuildIndexKey;
/// Token of the synthetic record standing in for a legacy flag
/// that carries no designation tokens. It is a real, persistable
/// token (never a flow UUID), so a migrated legacy record —
/// actual target included — is written back once and re-parsed
/// as itself instead of being re-synthesized from the shared
/// mirror fields on every reconcile.
FOUNDATION_EXPORT NSString * const
    LCUpdaterLegacyBackupDesignationToken;
/// A confirmed/superseded designation was removed while sibling
/// designations still held the backup (or its keep-0 delete was
/// deferred by a pending handoff): once the last designation is
/// released/expired, retention must be re-evaluated instead of
/// stranding the archive (keep-0 pruning alone never deletes it).
/// Deliberately NOT a backup-protection key: adding a new
/// designation must not erase a prior confirmed delete.
FOUNDATION_EXPORT NSString * const
    LCUpdaterPreUpdateBackupDeletePendingIndexKey;

/// The bundle identity an archive is keyed by for backup,
/// rollback, reconcile and retention: its ACTUAL internal bundle
/// ID when known, else the source-declared one. A bound/synthetic
/// source may declare nil or a different bundle (Y) for an IPA
/// whose actual bundle is the installed app (X, #32); keying on
/// the declared value strands confirmation, rollback labelling
/// and keep-0 cleanup on an identity no marker ever carries.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterEffectiveArchiveBundleIdentifier(
    NSString * _Nullable actualBundleIdentifier,
    NSString * _Nullable declaredBundleIdentifier);

/// YES when an archive's recorded actual identity is incomplete
/// (bundle or version missing), so the package itself must be
/// read to learn it. The declared bundle never gates this: a
/// legacy archive whose index declares a different bundle (Y)
/// than the IPA actually carries (the installed X, #32) is
/// exactly the archive a declared-bundle guard would strand —
/// invisible as a rollback/backup candidate for X, and judged
/// by its declared tag's direction instead of its own.
FOUNDATION_EXPORT BOOL
LCUpdaterArchiveActualIdentityNeedsRead(
    NSString * _Nullable actualBundleIdentifier,
    NSString * _Nullable actualVersion);

/// Index fields backfilling an archive's actual identity from
/// a package read. A complete read (bundle + version) is
/// authoritative and overwrites every recorded actual field
/// (build included: absent from the result when the package
/// carries none, so the caller removes any stale recorded
/// build). A partial read fills only the missing piece and
/// never overwrites a recorded value with a guess. Empty when
/// the read learned nothing new.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *
LCUpdaterArchiveActualIdentityBackfillFields(
    NSString * _Nullable recordedBundleIdentifier,
    NSString * _Nullable recordedVersion,
    NSString * _Nullable readBundleIdentifier,
    NSString * _Nullable readVersion,
    NSString * _Nullable readBuild);

/// Cross-protection between the two keep-0 auto-deletes of one
/// file: a handoff's confirmed-install delete must not remove a
/// file a pending backup designation still protects, and a
/// backup's confirmed delete must not remove a file whose own
/// install handoff is still pending (LiveContainer may still be
/// reading it). Each defers to the other; the backup delete
/// proceeds once the handoff is finished/completed/expired, and
/// the handoff delete proceeds once no designation is pending,
/// so the pair cannot deadlock.
FOUNDATION_EXPORT BOOL LCUpdaterHandoffAutoDeleteBlockedByBackup(
    BOOL backupDesignationPending);
FOUNDATION_EXPORT BOOL LCUpdaterBackupDeleteBlockedByHandoff(
    BOOL handoffPendingUnfinished);

typedef NS_ENUM(NSInteger, LCUpdaterBackupReleaseRetention) {
    /// A designation still holds the backup: keep protecting it.
    LCUpdaterBackupReleaseRetentionKeepProtected = 0,
    /// Last designation gone: ordinary keep-count/cap pruning.
    LCUpdaterBackupReleaseRetentionPrune,
    /// Last designation gone, a prior install already confirmed
    /// (delete-pending), keep 0, no pending handoff: delete now.
    LCUpdaterBackupReleaseRetentionDelete,
    /// Delete is owed but a pending handoff still blocks it:
    /// keep the delete-pending flag and retry in reconcile.
    LCUpdaterBackupReleaseRetentionDeleteDeferred
};
FOUNDATION_EXPORT LCUpdaterBackupReleaseRetention
LCUpdaterBackupReleaseRetentionAction(NSUInteger keepCount,
                                      BOOL deletePending,
                                      BOOL designationPending,
                                      BOOL handoffBlocksDelete);

typedef NS_ENUM(NSInteger, LCUpdaterStaleBackupIndexAction) {
    /// Backup file present with a pending designation: protect.
    LCUpdaterStaleBackupIndexProtect = 0,
    /// No pending designation (never flagged, or every record
    /// expired unhanded): do not block; clear expired records.
    LCUpdaterStaleBackupIndexIgnore,
    /// Index points at an externally deleted backup file: the
    /// designation can never confirm, so drop the stale index
    /// entry instead of blocking the commit slot forever.
    LCUpdaterStaleBackupIndexDropEntry
};
FOUNDATION_EXPORT LCUpdaterStaleBackupIndexAction
LCUpdaterStaleBackupIndexActionFor(BOOL backupFileExists,
                                   BOOL designationPending);

typedef NS_ENUM(NSInteger, LCUpdaterPostDownloadBackupAction) {
    /// No backup change (fresh install, or a non-speculative
    /// backup already guards the install).
    LCUpdaterPostDownloadBackupNone = 0,
    /// Declared version equalled installed but the actual IPA
    /// replaces it: keep the speculative designation as the
    /// real pre-update backup (strict identity from here).
    LCUpdaterPostDownloadBackupKeepSpeculative,
    /// Actual IPA does not replace the installed copy (same
    /// version, different bundle, or unreadable): release the
    /// speculative designation; ordinary identity rules apply.
    LCUpdaterPostDownloadBackupReleaseSpeculative,
    /// Actual IPA replaces installed and no backup is held yet:
    /// designate the installed copy now, before confirm.
    LCUpdaterPostDownloadBackupPrepare
};
/// Decide the post-download backup step once the IPA's actual
/// identity is known. `actualReplacesInstalled` is only YES for
/// a same-bundle actual version/build differing from installed.
FOUNDATION_EXPORT LCUpdaterPostDownloadBackupAction
LCUpdaterPostDownloadBackupActionFor(BOOL hasInstalledVersion,
                                     BOOL actualReplacesInstalled,
                                     BOOL backupHeld,
                                     BOOL backupSpeculative);

/// One archived IPA, reduced to what selection needs.
@interface LCUpdaterRollbackArchiveCandidate : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
/// Clean version, split from any " (build)" suffix the archive
/// index carries ("1.2.3 (45)" -> version "1.2.3", build "45").
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, strong, nullable) NSDate *modifiedDate;
@property (nonatomic, assign) int64_t size;
+ (instancetype)candidateWithPath:(NSString *)path
                 bundleIdentifier:(nullable NSString *)bundleIdentifier
                          version:(NSString *)version
                     modifiedDate:(nullable NSDate *)modifiedDate
                             size:(int64_t)size;
+ (instancetype)candidateWithPath:(NSString *)path
                 bundleIdentifier:(nullable NSString *)bundleIdentifier
                          version:(NSString *)version
                     buildVersion:(nullable NSString *)buildVersion
                     modifiedDate:(nullable NSDate *)modifiedDate
                             size:(int64_t)size;
@end

/// Split an archive/source version string into clean version and
/// build: "1.2.3 (45)" -> ("1.2.3", "45"); a string without a
/// parenthesised build suffix is its own clean version, build nil.
/// An explicit build argument elsewhere always wins over the suffix.
FOUNDATION_EXPORT void LCUpdaterSplitArchiveVersion(
    NSString * _Nullable version,
    NSString * _Nullable * _Nullable outCleanVersion,
    NSString * _Nullable * _Nullable outBuildVersion);

/// YES when an install from `currentVersion` to `targetVersion`
/// replaces the installed version, so a pre-update backup status
/// applies. Fresh installs (no current version) and reinstalls of
/// the same version have no backup status.
FOUNDATION_EXPORT BOOL LCUpdaterInstallReplacesInstalledVersion(
    NSString * _Nullable currentVersion,
    NSString * _Nullable targetVersion);
/// Build-aware form: same clean version with a different known
/// build also replaces the installed copy.
FOUNDATION_EXPORT BOOL LCUpdaterInstallReplacesInstalledVersionBuild(
    NSString * _Nullable currentVersion,
    NSString * _Nullable currentBuild,
    NSString * _Nullable targetVersion,
    NSString * _Nullable targetBuild);

/// The archive to keep as the pre-update backup: same bundle ID
/// (trimmed, case-insensitive) and a version matching the installed
/// version, excluding the file being installed. Among duplicates
/// (same version from several sources) the newest wins. Nil when
/// no such archive exists — there is no backup to keep.
FOUNDATION_EXPORT LCUpdaterRollbackArchiveCandidate * _Nullable
LCUpdaterSelectPreUpdateBackup(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable currentVersion,
    NSString * _Nullable excludingPath);
/// Build-aware form: an exact build match wins over a build-unknown
/// copy, and a copy whose known build differs from the installed
/// build is a different build, never the backup of this install.
FOUNDATION_EXPORT LCUpdaterRollbackArchiveCandidate * _Nullable
LCUpdaterSelectPreUpdateBackupWithBuild(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable currentVersion,
    NSString * _Nullable currentBuild,
    NSString * _Nullable excludingPath);

/// YES when `version` is a comparable version strictly older than
/// the installed version. Equal, newer, missing and incomparable
/// versions are never labelled rollback.
FOUNDATION_EXPORT BOOL LCUpdaterArchiveVersionIsRollback(
    NSString * _Nullable version,
    NSString * _Nullable installedVersion);
/// Build-aware form: the same clean version with a strictly older
/// known build is a rollback; equal/newer/unknown builds are not.
FOUNDATION_EXPORT BOOL LCUpdaterArchiveVersionBuildIsRollback(
    NSString * _Nullable version,
    NSString * _Nullable buildVersion,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);

/// The one-tap rollback target: same bundle ID, strictly older
/// than installed, highest such version first (the previous
/// version), newest copy among duplicates. Nil when no previous
/// version is archived.
FOUNDATION_EXPORT LCUpdaterRollbackArchiveCandidate * _Nullable
LCUpdaterSelectRollbackArchive(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable installedVersion);
FOUNDATION_EXPORT LCUpdaterRollbackArchiveCandidate * _Nullable
LCUpdaterSelectRollbackArchiveWithBuild(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);

/// Parse the backup-protection fields of one archive index entry.
/// Returns YES only for a well-formed flag; malformed companion
/// fields are dropped individually rather than trusted. A nil
/// handoff date means the install has not been handed to
/// LiveContainer yet (download/confirm still pending).
FOUNDATION_EXPORT BOOL LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
    NSDictionary * _Nullable entry,
    NSString * _Nullable * _Nullable outForVersion,
    NSDate * _Nullable * _Nullable outDesignatedSince,
    NSDate * _Nullable * _Nullable outHandoffDate,
    NSString * _Nullable * _Nullable outUpdateFile);
/// Extended parse: also the target build and the flow designation
/// tokens holding the backup (empty for legacy entries written
/// before flow-scoped designations; those keep timestamp-only
/// release semantics and are never stamped by a new flow).
FOUNDATION_EXPORT BOOL LCUpdaterPreUpdateBackupProtectionFromIndexEntryEx(
    NSDictionary * _Nullable entry,
    NSString * _Nullable * _Nullable outForVersion,
    NSString * _Nullable * _Nullable outForBuild,
    NSDate * _Nullable * _Nullable outDesignatedSince,
    NSDate * _Nullable * _Nullable outHandoffDate,
    NSString * _Nullable * _Nullable outUpdateFile,
    NSArray<NSString *> * _Nullable * _Nullable outDesignations);

typedef NS_ENUM(NSInteger, LCUpdaterBackupRetentionAction) {
    /// Install not confirmed successful (or attribution ambiguous):
    /// the backup stays protected from automatic cleanup/prune.
    LCUpdaterBackupRetentionKeepProtected = 0,
    /// Confirmed, keep 1-3: protection ends, ordinary keep-count
    /// and cap pruning applies to the backup again.
    LCUpdaterBackupRetentionReleaseToPruning,
    /// Confirmed, keep 0: delete the backup, mirroring the
    /// confirmed-install auto-delete of the installed IPA.
    LCUpdaterBackupRetentionDeleteAfterConfirm
};

FOUNDATION_EXPORT LCUpdaterBackupRetentionAction
LCUpdaterBackupRetentionActionAfterInstall(NSUInteger keepCount,
                                           BOOL installConfirmedSucceeded,
                                           BOOL attributionAmbiguous);

/// A designation that never reached the install handoff (app killed
/// mid-download, confirm sheet abandoned) expires after 24 hours so
/// a stale flag cannot exempt an archive from retention forever.
/// Once handed off there is no expiry: protection lasts until the
/// install is confirmed successful, superseded by the next update
/// of the same app, or the user deletes the backup manually.
FOUNDATION_EXPORT BOOL LCUpdaterPreUpdateBackupDesignationExpired(
    NSDate * _Nullable designatedSince,
    NSDate * _Nullable handoffDate,
    NSDate *now);

/// One flow's hold on a designated backup. Protection is
/// token-aware end to end: every prepare adds its own record
/// (even when another flow already handed the backup off), a
/// confirmed install removes only its own record, expiry drops
/// only records that never reached handoff and are older than
/// 24 hours, and the shared index fields are a mirror of the
/// earliest handed-off record (or earliest record before any
/// handoff) for legacy readers. Records persist as dictionaries
/// in the designations list; legacy bare token strings parse
/// with the shared fields (the shared handoff, when present, is
/// attributed to the first legacy token only).
@interface LCUpdaterBackupDesignation : NSObject
@property (nonatomic, copy) NSString *token;
@property (nonatomic, strong, nullable) NSDate *designatedSince;
@property (nonatomic, strong, nullable) NSDate *handoffDate;
@property (nonatomic, copy, nullable) NSString *updateFile;
/// Before handoff: source-declared target version/build. After
/// handoff stamping: the IPA's ACTUAL internal version/build
/// (nil when unreadable), with `actualTarget` YES. Confirmation
/// requires actualTarget + strict marker match; legacy records
/// without it are migrated from the update archive once.
@property (nonatomic, copy, nullable) NSString *forVersion;
@property (nonatomic, copy, nullable) NSString *forBuild;
@property (nonatomic, assign) BOOL actualTarget;
+ (instancetype)designationWithToken:(NSString *)token
                     designatedSince:(nullable NSDate *)designatedSince
                          forVersion:(nullable NSString *)forVersion
                            forBuild:(nullable NSString *)forBuild;
- (NSDictionary *)dictionaryValue;
@end

/// Migrate a legacy handed-off record (forVersion was the
/// declared tag) to the update archive's actual identity.
/// Migrates at most once and only when the actual version is
/// readable: a missing/unreadable update archive leaves the
/// record untouched (declared target kept, actualTarget still
/// NO) so a later reconcile can retry instead of burning
/// forVersion=nil + actualTarget=YES and stranding the backup
/// unconfirmable forever. Returns YES when it migrated.
FOUNDATION_EXPORT BOOL
LCUpdaterBackupDesignationMigrateLegacyTarget(
    LCUpdaterBackupDesignation * _Nullable record,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild);

/// Designation records of a flagged index entry (empty when not
/// flagged or when the flag carries no tokens).
FOUNDATION_EXPORT NSArray<LCUpdaterBackupDesignation *> *
LCUpdaterBackupDesignationsFromIndexEntry(
    NSDictionary * _Nullable entry);

/// As above, but a flagged entry with no designation tokens
/// (legacy shared-fields form) yields one synthetic record
/// carrying LCUpdaterLegacyBackupDesignationToken and the
/// shared since/for-version/for-build/handoff/update-file
/// fields, so expiry/confirmation/supersession apply to it and
/// writing the list back persists it exactly once. Callers
/// that add or stamp records use this so a legacy handed-off
/// backup is never silently replaced by a newer flow's record.
FOUNDATION_EXPORT NSArray<LCUpdaterBackupDesignation *> *
LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
    NSDictionary * _Nullable entry);

/// Index fields mirroring a designation list: the flag, the
/// records, and the shared since/for-version/for-build/handoff
/// fields of the earliest handed-off record (earliest record
/// when none handed off). Empty list yields an empty dictionary;
/// the caller then removes every protection key. Keys absent
/// from the result must be removed by the caller (see
/// LCUpdaterBackupProtectionIndexKeys).
FOUNDATION_EXPORT NSDictionary<NSString *, id> *
LCUpdaterBackupIndexFieldsForDesignations(
    NSArray<LCUpdaterBackupDesignation *> *designations);

/// Every index key that carries backup protection, for removal
/// when the last designation goes away.
FOUNDATION_EXPORT NSArray<NSString *> *
LCUpdaterBackupProtectionIndexKeys(void);

/// The list with one token removed (unchanged when absent).
FOUNDATION_EXPORT NSArray<LCUpdaterBackupDesignation *> *
LCUpdaterBackupDesignationsRemovingToken(
    NSArray<LCUpdaterBackupDesignation *> *designations,
    NSString * _Nullable token);

/// The list with expired records dropped: only records that
/// never reached handoff and are older than 24 hours (or carry
/// no designation time) expire; a handed-off record and a recent
/// record always survive, however old a sibling is.
FOUNDATION_EXPORT NSArray<LCUpdaterBackupDesignation *> *
LCUpdaterBackupDesignationsByExpiring(
    NSArray<LCUpdaterBackupDesignation *> *designations,
    NSDate *now);

/// YES while any record awaits install confirmation (handed
/// off) or is an unexpired designation.
FOUNDATION_EXPORT BOOL LCUpdaterBackupDesignationsPending(
    NSArray<LCUpdaterBackupDesignation *> *designations,
    NSDate *now);

/// Backup candidates in preference order (exact build newest
/// first, then build-unknown newest; other known builds
/// excluded), so a caller verifying each archive's actual IPA
/// identity can fall through duplicates on mismatch. The first
/// element is LCUpdaterSelectPreUpdateBackupWithBuild's result.
FOUNDATION_EXPORT NSArray<LCUpdaterRollbackArchiveCandidate *> *
LCUpdaterOrderedPreUpdateBackupCandidates(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable currentVersion,
    NSString * _Nullable currentBuild,
    NSString * _Nullable excludingPath);

/// Rollback candidates in preference order (highest older
/// version/build first, newest copy among duplicates).
FOUNDATION_EXPORT NSArray<LCUpdaterRollbackArchiveCandidate *> *
LCUpdaterOrderedRollbackCandidates(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);

/// YES when an archive's actual IPA identity (from its own
/// Info.plist) is the expected bundle + clean version, and the
/// build matches whenever an expected build is known. When
/// `requireActualBuild` is set (an installed build is known and
/// the backup must prove it is that build), an actual identity
/// without a build never matches. Unreadable identity (nil
/// actual bundle/version) never matches.
FOUNDATION_EXPORT BOOL LCUpdaterArchiveActualIdentityMatches(
    NSString * _Nullable expectedBundleIdentifier,
    NSString * _Nullable expectedVersion,
    NSString * _Nullable expectedBuild,
    NSString * _Nullable actualBundleIdentifier,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild,
    BOOL requireActualBuild);

NS_ASSUME_NONNULL_END
