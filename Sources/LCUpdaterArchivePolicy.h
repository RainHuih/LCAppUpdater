// LCAppUpdater — pure archive retention, install-handoff and deletion policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Normalize a stored per-app keep-count preference. 0-3 are valid; a
/// missing, Boolean, non-finite, non-number or out-of-range value falls
/// back to the default 2.
FOUNDATION_EXPORT NSUInteger LCUpdaterNormalizeAppArchiveKeepCount(id _Nullable stored);

/// YES for a finite NSNumber that is not CFBoolean. JSON booleans decode as
/// NSNumber subclasses, so exact Core Foundation type checking is required
/// for numeric configuration values.
FOUNDATION_EXPORT BOOL LCUpdaterConfigNumberIsValid(id _Nullable value);

/// Normalize a config-backup Boolean toggle: a genuine CFBoolean
/// (@YES/@NO, what setBool: stores and JSON true/false decode to)
/// or a legacy numeric 0/1 becomes @YES/@NO; anything else (2, 0.5,
/// strings, nil) returns nil so the key is skipped. Bool keys must
/// go through this, not LCUpdaterConfigNumberIsValid, which rejects
/// CFBoolean by design.
FOUNDATION_EXPORT NSNumber * _Nullable LCUpdaterConfigNormalizedBool(
    id _Nullable value);

/// YES only for a genuine persisted Boolean true (CFBoolean).
/// NSNumber 1/@2 and NSString @"yes" are malformed for flags we
/// only ever write as @YES (actualTarget, aliasRecorded) and must
/// fail closed instead of passing through -boolValue.
FOUNDATION_EXPORT BOOL LCUpdaterPersistedBoolIsTrue(id _Nullable value);

/// Config-backup restore caps, generous on purpose (a real
/// backup is kilobytes; thousands of sources/bindings is
/// already far beyond use): reject the whole backup when
/// the file exceeds 16 MiB, when any single collection
/// (array/dictionary, at any nesting depth up to 6) holds
/// more than 2000 entries, or when the total entry count
/// across the document exceeds 20000. Rejecting whole —
/// never truncating — keeps a hostile or corrupted backup
/// from half-restoring, and bounds the parse/sanitize/
/// defaults-write work a picked file can force. A nil
/// document counts as oversized only by byte size.
FOUNDATION_EXPORT BOOL LCUpdaterConfigBackupExceedsCaps(
    NSUInteger byteCount,
    NSDictionary * _Nullable preferences);

/// YES when `path` is a strict descendant of `rootDirectory`, every path
/// component below the canonical root is an existing non-symlink directory,
/// and the final entry exists without being a symlink. When
/// `requireRegularFile` is YES, the final entry must also be a regular file.
FOUNDATION_EXPORT BOOL LCUpdaterPathIsContainedInDirectory(
    NSString * _Nullable path,
    NSString * _Nullable rootDirectory,
    BOOL requireRegularFile);

/// As above, reporting the POSIX reason (ENOENT = truly
/// missing; EPERM = containment/identity mismatch, e.g. a
/// folded identity key passed where a file-system path was
/// required; ELOOP = symlink). Callers must not read every
/// NO as "already gone".
FOUNDATION_EXPORT BOOL LCUpdaterPathIsContainedInDirectoryWithError(
    NSString * _Nullable path,
    NSString * _Nullable rootDirectory,
    BOOL requireRegularFile,
    NSError * _Nullable * _Nullable error);

/// Archive path IDENTITY key: standardized, NFC, lowercased.
/// Identity only — never a file-system path. The archive
/// directory contains uppercase components
/// (Documents/LCAppUpdaterDownloads), so a key fails the
/// case-sensitive containment prefix match and, on a
/// case-sensitive volume, names a different (or no) file.
/// Every file-system operation takes the original spelling;
/// a stored key is turned back into one only through
/// LCUpdaterResolveContainedPathForIdentityKey below.
FOUNDATION_EXPORT NSString *LCUpdaterArchivePathIdentityKey(
    NSString * _Nullable path);

/// Resolve a stored identity key to the actual on-disk
/// spelling of the contained file it names, by matching
/// each component below `rootDirectory` case/NFC-folded
/// against the directory listing. Returns nil when the key
/// does not name a file under the root (truly missing, or
/// an identity that never belonged there) — the two are
/// distinguished from a present file by the caller having
/// an original path to cross-check.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterResolveContainedPathForIdentityKey(
    NSString * _Nullable identityKey,
    NSString * _Nullable rootDirectory);

/// Remove a regular file strictly contained in `rootDirectory` using a
/// component-wise, no-symlink directory-fd walk followed by unlinkat.
/// Symlinks, non-regular entries and paths outside the root fail closed;
/// a missing file reports ENOENT in `error`.
FOUNDATION_EXPORT BOOL LCUpdaterRemoveContainedRegularFile(
    NSString * _Nullable path,
    NSString * _Nullable rootDirectory,
    NSError * _Nullable * _Nullable error);

/// As above, but only when the file still is the snapshot the
/// caller enumerated: same inode, size and mtime (sec+nsec). A
/// file replaced or rewritten since the snapshot is kept (error
/// EPERM). `rootDirectory` may be the file itself (single-file
/// cache roots); its parent then acts as the containment root.
/// A zero inode fails closed.
FOUNDATION_EXPORT BOOL LCUpdaterRemoveContainedRegularFileIfUnchanged(
    NSString * _Nullable path,
    NSString * _Nullable rootDirectory,
    uint64_t expectedInode,
    int64_t expectedSize,
    int64_t expectedMtimeSec,
    int64_t expectedMtimeNsec,
    NSError * _Nullable * _Nullable error);

/// As above, but without the opportunistic quarantine-orphan
/// sweep of the parent directory (which scans up to 20,000
/// entries). For callers deleting under a lock other paths
/// need (confirm-pin recheck): the quarantine rename +
/// unlink stay under the lock, and the caller sweeps the
/// parent with LCUpdaterCleanupQuarantineOrphans after
/// releasing it.
FOUNDATION_EXPORT BOOL
LCUpdaterRemoveContainedRegularFileIfUnchangedDeferringOrphanSweep(
    NSString * _Nullable path,
    NSString * _Nullable rootDirectory,
    uint64_t expectedInode,
    int64_t expectedSize,
    int64_t expectedMtimeSec,
    int64_t expectedMtimeNsec,
    NSError * _Nullable * _Nullable error);

/// Sweep stale quarantine orphans (`.lc-delete-<UUID>`) left
/// in `directory` by a delete whose rename-back failed or a
/// crash between quarantine rename and unlink. Only regular
/// files whose ctime (set by the quarantine rename) is at
/// least `olderThan` seconds old are removed, each through
/// the same inode-verified quarantine delete; in-flight
/// deletes are never touched. Returns the count removed.
/// The contained-delete functions sweep their parent
/// directory opportunistically with a one-hour threshold.
FOUNDATION_EXPORT NSUInteger LCUpdaterCleanupQuarantineOrphans(
    NSString * _Nullable directory,
    NSTimeInterval olderThan);

/// YES when `path` is a regular file holding a structurally
/// complete ZIP (end-of-central-directory and central
/// directory bounds exact, every central entry parses, zip64
/// included) with a `Payload/<App>.app/` bundle carrying a
/// non-empty direct-child `Info.plist` and a plausible main
/// executable (extensionless or exec-bit direct child,
/// non-empty; stored ones CRC-checked): an IPA, not a
/// truncated body, PK-prefixed garbage, or an empty .app
/// shell. Bundle/version identity is checked at commit;
/// this proves the archive is whole enough to install from, so a
/// truncated download can never be archived into (and poison)
/// a provenance slot. Every entry is also judged as an
/// extraction target: absolute / ".." / "." / backslash /
/// control-character names, symlink and other non-regular
/// Unix file types, duplicate names (case-insensitive),
/// and a second Payload/*.app root all fail closed — the
/// installer extracts by name, so an archive whose entries
/// escape, alias, or shadow each other must never reach it.
FOUNDATION_EXPORT BOOL LCUpdaterFileLooksLikeIPAArchive(
    NSString * _Nullable path);

/// Split an archive file name into lossy display app/version strings.
/// Recognizes origin slots (`origin_<app>_<version>_<32 hex>.ipa`), the
/// legacy `<name>_<8 hex>_<version>.ipa` / `_unknown_` forms, and plain
/// `<name>_<version>.ipa`. The digest is never reported as the version, so
/// index loss cannot strand origin archives outside list/prune grouping.
/// Bundle identity still comes from the index, never the file name.
FOUNDATION_EXPORT void LCUpdaterParseArchiveFileName(NSString * _Nullable fileName,
                                                     NSString * _Nullable * _Nullable outAppName,
                                                     NSString * _Nullable * _Nullable outVersion);

/// One archive entry, newest-first, fed to the pruning planner.
@interface LCUpdaterArchivePlanEntry : NSObject
/// Identity key (folded): grouping/protection comparisons.
@property (nonatomic, copy) NSString *path;
/// Original on-disk spelling for file-system operations;
/// defaults to `path` for entries built from a real path.
@property (nonatomic, copy, nullable) NSString *fileSystemPath;
@property (nonatomic, copy) NSString *groupKey;
@property (nonatomic, assign) int64_t size;
/// Scan-time identity the delete must bind to (see
/// LCUpdaterArchivedIPA.fileInode). Zero inode = unbound
/// (legacy/test entries); prune only deletes bound ones
/// through the unchanged-check.
@property (nonatomic, assign) uint64_t fileInode;
@property (nonatomic, assign) int64_t fileMtimeSec;
@property (nonatomic, assign) int64_t fileMtimeNsec;
+ (instancetype)entryWithPath:(NSString *)path
                     groupKey:(NSString *)groupKey
                         size:(int64_t)size;
@end

/// Return the entries to delete: per-app overflow first (only when keepCount
/// is greater than zero), then oldest-first until the global cap is met.
/// keepCount == 0 disables per-app pruning; successful-install cleanup owns
/// those files instead. `exceptPath` and `protectedPaths` are never selected.
FOUNDATION_EXPORT NSArray<LCUpdaterArchivePlanEntry *> *LCUpdaterPlanArchivePruning(
    NSArray<LCUpdaterArchivePlanEntry *> *newestFirst,
    NSUInteger keepCount,
    int64_t maxBytes,
    NSSet<NSString *> *protectedPaths,
    NSString * _Nullable exceptPath);

/// Paths whose pre-update backup designation a newer handed-off
/// backup in the same group supersedes. Two updates of one app
/// in flight at once designate two backups (the copy before
/// update 1, the copy before update 2); each pending
/// designation exempts its file from pruning, so keep 1
/// stranded both. The newer backup is the rollback copy for
/// the install actually in flight, so an older designated
/// backup beyond the keep count loses its designation and
/// returns to ordinary pruning. Only a handed-off newer
/// designation supersedes: a merely prepared/speculative one
/// may still be cancelled, and cancelling must not strand the
/// older rollback. Designations within the keep count, the
/// excepted path, and groups without a newer handed-off backup
/// are untouched. `designatedPaths`/`handedOffPaths` carry
/// pending designations (handed-off is the subset whose
/// install was handed to LiveContainer); paths compare by
/// identity key, group keys case-insensitively, matching
/// LCUpdaterPlanArchivePruning.
FOUNDATION_EXPORT NSSet<NSString *> *
LCUpdaterSupersededBackupDesignationPaths(
    NSArray<LCUpdaterArchivePlanEntry *> *newestFirst,
    NSUInteger keepCount,
    NSSet<NSString *> *designatedPaths,
    NSSet<NSString *> *handedOffPaths,
    NSString * _Nullable exceptPath);

/// Installed-app metadata observed on disk for install-completion detection.
@interface LCUpdaterInstalledAppMarker : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
/// Original bundle ID when LiveContainer rewrote it
/// (doUseLCBundleId / LCOrignalBundleIdentifier): handoffs
/// key on the IPA's original bundle, markers observe the
/// rewritten one. Matching accepts either; success still
/// requires the signed-executable check.
@property (nonatomic, copy, nullable) NSString *alternateBundleIdentifier;
@property (nonatomic, strong, nullable) NSDate *installationDate;
@property (nonatomic, copy, nullable) NSString *bundlePath;
/// YES only when the installed bundle's actual regular main executable is a
/// signed arm64 MH_EXECUTE accepted by the kernel. App-bundle `dontSign` and
/// `is32bit` metadata are untrusted and never prove success.
@property (nonatomic, assign) BOOL installationSucceeded;
/// Installed clean version / build from the bundle Info.plist
/// (CFBundleShortVersionString / CFBundleVersion), when readable.
/// Release/delete attribution requires these to match the
/// handoff's recorded target; unknown never matches a known target.
@property (nonatomic, copy, nullable) NSString *installedVersion;
@property (nonatomic, copy, nullable) NSString *installedBuild;
+ (instancetype)markerWithBundleIdentifier:(NSString *)bundleIdentifier
                          installationDate:(nullable NSDate *)installationDate
                                bundlePath:(nullable NSString *)bundlePath
                     installationSucceeded:(BOOL)installationSucceeded;
@end

/// Installed version for a marker: CFBundleShortVersionString,
/// falling back to CFBundleVersion when the short version is
/// absent (mirroring LCUpdaterReadIPAInfo, so an IPA without a
/// short version still attributes against its own marker).
/// Trimmed; nil when both are absent/blank.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterInstalledVersionWithBuildFallback(
    NSString * _Nullable shortVersion,
    NSString * _Nullable buildVersion);

/// YES when an installed marker's version/build is the handoff
/// target: clean versions equal (a " (build)" suffix on the target
/// splits off), and builds equal — an unknown build on either
/// side matches only an unknown build on the other (the IPA
/// that recorded no CFBundleVersion installs a bundle with
/// none; a marker carrying a build is a different build and
/// must never finish/delete/release on version alone). The
/// target is the IPA's ACTUAL internal version/build
/// recorded at handoff, never the source-declared tag. A
/// nil/empty target never matches: legacy handoffs without an
/// actual target fail closed (no finish, no auto-delete, no
/// backup release) instead of guessing from bundle+date.
FOUNDATION_EXPORT BOOL LCUpdaterMarkerMatchesTargetVersion(
    NSString * _Nullable targetVersion,
    NSString * _Nullable targetBuild,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild);

/// Resolve the observed identity of an installed bundle from its
/// `Info.plist` only. Post-install `LCAppInfo.plist` override fields
/// (`doUseLCBundleId` / `LCOrignalBundleIdentifier`) are deliberately ignored
/// so they cannot forge a match for a different expected handoff bundle.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterObservedInstalledBundleIdentifier(
    id _Nullable infoBundleIdentifier,
    NSDictionary * _Nullable lcAppInfo);

/// YES when a matching bundle has a LiveContainer installation timestamp at
/// or after handoffDate. This means LiveContainer's install pass ended and no
/// longer holds the source IPA, so manual deletion is safe. Bundle IDs are
/// compared case-insensitively; an empty expectedBundleIdentifier never
/// matches (deletion must not guess which app was installed).
FOUNDATION_EXPORT BOOL LCUpdaterInstallHandoffFinished(
    NSString * _Nullable expectedBundleIdentifier,
    NSDate *handoffDate,
    NSArray<LCUpdaterInstalledAppMarker *> *markers);

/// YES only when a matching finished installation is also verified usable
/// (`installationSucceeded == YES`). Only this permits keep=0 auto-deletion.
FOUNDATION_EXPORT BOOL LCUpdaterInstallHandoffSucceeded(
    NSString * _Nullable expectedBundleIdentifier,
    NSDate *handoffDate,
    NSArray<LCUpdaterInstalledAppMarker *> *markers);

/// Combine the observable installation facts into the success bit used by the
/// handoff policy. A missing executable or an unverified signature is never
/// usable. The `signingIntentionallySkipped` argument is retained only for
/// compatibility with the initial integration and is ignored: untrusted
/// app-bundle skip metadata can never replace kernel signature acceptance.
FOUNDATION_EXPORT BOOL LCUpdaterInstalledBundleIsUsable(
    BOOL executableExists,
    BOOL signingIntentionallySkipped,
    BOOL codeSignatureValid);

/// Minimal handoff metadata used to match pending installs against a newly
/// written installationDate.
@interface LCUpdaterPendingHandoffSummary : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, strong) NSDate *handoffDate;
/// Target clean version/build this handoff installs, when known.
@property (nonatomic, copy, nullable) NSString *targetVersion;
@property (nonatomic, copy, nullable) NSString *targetBuild;
/// Opaque release-alias key for this handoff (installed bundle +
/// source + declared version/build + asset), when the handoff
/// carries everything alias recording needs. Uniqueness grouping
/// only; nil means this handoff can never record an alias and
/// still counts as ambiguity for a sibling that could.
@property (nonatomic, copy, nullable) NSString *aliasKey;
/// Normalized source key (gh:owner/repo or JSON URL), when the
/// handoff carries one. Auto-binding attribution groups by
/// this, decoupled from alias eligibility (declared/asset).
@property (nonatomic, copy, nullable) NSString *sourceKey;
/// Pre-update backup file name + flow designation token this
/// handoff stamped, when it designated a backup.
@property (nonatomic, copy, nullable) NSString *backupFile;
@property (nonatomic, copy, nullable) NSString *backupDesignation;
/// Finished + proven succeeded but keep-0 auto-delete was
/// blocked by ambiguity on a previous reconcile; retained for
/// retry. A co-proven blocker (same bundle, target matching
/// the same proving marker) does not block auto-deletion:
/// both archives are copies of the proven installed version.
@property (nonatomic, assign) BOOL ambiguousFinished;
+ (instancetype)summaryWithPath:(NSString *)path
               bundleIdentifier:(nullable NSString *)bundleIdentifier
                    handoffDate:(NSDate *)handoffDate;
@end

/// Validate and decode one persisted install-handoff record. The archive path
/// must exist as a regular file strictly contained under `archiveDirectory`
/// without symlink components. `handoffDate` must be a finite non-Boolean
/// number, and `bundleIdentifier` (when present) must be a string. The
/// persisted `completed` flag is intentionally ignored so restored handoffs
/// must pass fresh reconciliation before any automatic deletion.
FOUNDATION_EXPORT BOOL LCUpdaterParseInstallHandoffRecord(
    id _Nullable record,
    NSString * _Nullable archiveDirectory,
    NSString * _Nullable * _Nullable outPath,
    NSString * _Nullable * _Nullable outBundleIdentifier,
    NSDate * _Nullable * _Nullable outHandoffDate);
/// Extended parse: also target version/build, the pre-update
/// backup file name and its flow designation token, when recorded.
/// `targetVersion`/`targetBuild` are the IPA's actual internal
/// version/build; the source-declared version/build and source
/// key ride separately (alias recording only, never attribution)
/// and are read by LCUpdaterParseInstallHandoffRecordEx2.
FOUNDATION_EXPORT BOOL LCUpdaterParseInstallHandoffRecordEx(
    id _Nullable record,
    NSString * _Nullable archiveDirectory,
    NSString * _Nullable * _Nullable outPath,
    NSString * _Nullable * _Nullable outBundleIdentifier,
    NSDate * _Nullable * _Nullable outHandoffDate,
    NSString * _Nullable * _Nullable outTargetVersion,
    NSString * _Nullable * _Nullable outTargetBuild,
    NSString * _Nullable * _Nullable outBackupFile,
    NSString * _Nullable * _Nullable outBackupDesignation);
FOUNDATION_EXPORT BOOL LCUpdaterParseInstallHandoffRecordEx2(
    id _Nullable record,
    NSString * _Nullable archiveDirectory,
    NSString * _Nullable * _Nullable outPath,
    NSString * _Nullable * _Nullable outBundleIdentifier,
    NSDate * _Nullable * _Nullable outHandoffDate,
    NSString * _Nullable * _Nullable outTargetVersion,
    NSString * _Nullable * _Nullable outTargetBuild,
    NSString * _Nullable * _Nullable outBackupFile,
    NSString * _Nullable * _Nullable outBackupDesignation,
    NSString * _Nullable * _Nullable outDeclaredVersion,
    NSString * _Nullable * _Nullable outDeclaredBuild,
    NSString * _Nullable * _Nullable outSourceKey,
    NSString * _Nullable * _Nullable outAssetKey);

/// Return the paths whose bundle has a marker installed at or after the
/// handoff time. LiveContainer has finished reading those IPAs, so their
/// manual-delete protection can be released, but this does not prove that a
/// particular IPA was the one installed or that signing succeeded.
FOUNDATION_EXPORT NSSet<NSString *> *LCUpdaterFinishedHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers);

/// Return the paths eligible for keep=0 auto-deletion. LiveContainer ignores
/// new install requests while another install is running, so when another
/// handoff for the same bundle (case-insensitive) could have produced the
/// proving marker we cannot know which archive did. In that ambiguous case
/// no path is returned and every archive is retained for manual
/// deletion/retry. A pending handoff without a bundle identifier could
/// belong to any bundle, so it likewise suppresses auto-deletion while it
/// could have produced the marker.
/// Ambiguity is marker-relative: a blocker handed off AFTER the
/// proving marker's installationDate cannot have produced that
/// marker, so it does not suppress auto-deletion (a backup-linked
/// blocker retained past its decay window must not deadlock a
/// confirmation that predates it). A blocker whose recorded
/// actual target is known and does not match the marker likewise
/// cannot have produced it and does not block, however long it
/// is retained. A blocker handed off at or before the marker
/// with a matching or unknown target still blocks, unless it is
/// itself a retained ambiguous-finished handoff co-proven by
/// the same marker (same bundle, target matching): two proven
/// copies of the installed version must not block each other
/// forever.
/// Any one unblocked proving marker makes the handoff eligible.
/// For a unique handoff, both completion and verified usability are required.
FOUNDATION_EXPORT NSSet<NSString *> *LCUpdaterAutoDeleteHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers);

/// Earliest installationDate of a succeeded marker for the bundle
/// matching the recorded actual target, at or after `notBefore`
/// (any date when nil). Nil when no marker proves the target.
/// This is the proof instant ambiguity is judged against: a
/// blocker handed off after it cannot have produced the proof.
FOUNDATION_EXPORT NSDate * _Nullable
LCUpdaterEarliestProvenMarkerDate(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable targetVersion,
    NSString * _Nullable targetBuild,
    NSDate * _Nullable notBefore,
    NSArray<LCUpdaterInstalledAppMarker *> *markers);

/// YES when `summary` makes a backup designation record's
/// confirmation ambiguous: another still-counted handoff for the
/// bundle that could have produced the same marker (same or
/// unknown target; any target while the record's target is only
/// the declared tag), or an unidentified one that is not itself
/// backup-linked. The record's own linked flow never blocks, and
/// neither does a blocker handed off after `proofMarkerDate`
/// (the earliest marker proving this record's install): it
/// cannot have produced that marker, however long its own
/// retention lasts. A nil proof date keeps the conservative
/// time-blind behaviour.
FOUNDATION_EXPORT BOOL LCUpdaterHandoffCreatesBackupAmbiguity(
    LCUpdaterPendingHandoffSummary * _Nullable summary,
    NSString * _Nullable backupBundleIdentifier,
    NSString * _Nullable recordTargetVersion,
    NSString * _Nullable recordTargetBuild,
    BOOL targetIsActual,
    NSDate * _Nullable proofMarkerDate,
    BOOL summaryIsLinkedFlow,
    BOOL summaryBackupLinked);

/// Automatic post-install deletion is only allowed for keep count 0 after a
/// confirmed successful install, and only when the file is not currently
/// busy. Failed, cancelled, signature-failed or unconfirmed installs (and
/// keep count 1-3) always keep the file.
/// YES when an archive is the already-installed copy a keep-0
/// prune may delete without a handoff record (installed before
/// an upgrade, confirmation missed, or keep lowered afterwards).
/// The IPA's actual identity wins; the declared identity is only
/// a fallback when the package identity is unreadable, so a
/// synthetic declared bundle never matches the installed app.
/// The marker must prove a successful install, and a known build
/// mismatch on either side blocks the match.
FOUNDATION_EXPORT BOOL LCUpdaterKeepZeroArchiveMatchesInstalled(
    NSString * _Nullable declaredBundleIdentifier,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable actualBundleIdentifier,
    NSString * _Nullable actualVersion,
    NSString * _Nullable actualBuild,
    NSString * _Nullable installedBundleIdentifier,
    NSString * _Nullable installedVersion,
    NSString * _Nullable installedBuild,
    BOOL installationSucceeded);

/// Keep 0 means retain none, unconditionally: every archive is
/// pruned on launch / foreground / Download Manager open except
/// the in-progress exemptions — designated pre-update backup
/// (rollback safety), an install handoff still in progress
/// (LiveContainer may be reading the IPA), the just-archived
/// exceptPath (its confirm is presenting), and an archive
/// referenced by an unexpired pending background-download
/// outcome (confirm awaiting notification tap) — pending wins
/// over a matches-installed archive unless the proving marker
/// was written after the pending outcome was created (the
/// user installed it another way meanwhile) — an archive in
/// its in-flight exemption window (just committed, confirm/
/// pending not yet registered), an alias-pending handoff
/// archive inside its attribution window (pruning it would
/// destroy the alias state), and an archive whose install
/// confirm card is on screen (or queued to present): prune
/// must never delete the IPA out from under a confirm the
/// user has not answered yet. No mtime grace, no matching
/// requirement: the grace/matching layers stranded residuals
/// across beta.1-beta.3 device reports (Hui 2026-12-21:
/// simplify).
FOUNDATION_EXPORT BOOL LCUpdaterKeepZeroShouldPruneArchive(
    BOOL preUpdateBackup,
    BOOL protectedHandoff,
    BOOL isExceptPath,
    BOOL referencedByPendingOutcome,
    BOOL matchesInstalled,
    BOOL confirmPresenting,
    BOOL installedAfterPendingOutcome,
    BOOL inFlightExempt,
    BOOL aliasPending);
/// YES while a handed-off archive must survive pruning:
/// LiveContainer may still be reading it. Protection runs
/// through the protection + grace (attribution) window, not
/// just the protection window — expiring at 30 minutes with
/// no marker deleted an IPA LC could still hold. A finished
/// marker ends it at once (reconcile then deletes at keep 0);
/// a completed handoff owes its delete and is never protected;
/// past the window the record decays and prune cleans up, so
/// a cancelled install cannot strand the archive forever. An
/// archive with no handoff record gets no protection here
/// (the AirCard residual).
/// `installInProgress` is a same-path reinstall handed off
/// after an earlier completed/ambiguous-finished record was
/// merged into it: the earlier delete state must not make the
/// file deletable while LiveContainer may still be reading it
/// for the new install. A finished marker for the new handoff
/// (or the protection window ending) ends the protection.
FOUNDATION_EXPORT BOOL LCUpdaterHandoffArchivePruneProtected(
    NSDate * _Nullable handoffDate,
    BOOL completed,
    BOOL ambiguousFinished,
    BOOL finishedMarker,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval,
    BOOL installInProgress);

/// Finished handoffs whose every finishing marker could also
/// have been produced by another counted handoff (same bundle
/// or unidentified, handed off at or before the marker, target
/// unknown or matching the marker). Keep-0 finished-delete
/// must defer these inside the attribution window instead of
/// deleting both concurrent same-bundle/version archives on
/// one marker; a co-ambiguous blocker still blocks until the
/// window ends, then keep 0 deletes.
FOUNDATION_EXPORT NSSet<NSString *> *
LCUpdaterAmbiguousFinishedHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers);

/// Keep 0 + finished handoff (LiveContainer wrote
/// installationDate for this bundle/version/build after the
/// handoff, so it no longer reads the IPA) deletes the archive
/// even when success is unproven (dontSign / signing failure)
/// or attribution ambiguous. Requiring proven-unique success
/// stranded just-installed archives behind the handoff
/// exemption and mtime grace (beta.3 device report).
FOUNDATION_EXPORT BOOL LCUpdaterKeepZeroFinishedHandoffShouldDelete(
    NSUInteger keepCount,
    BOOL finished);

FOUNDATION_EXPORT BOOL LCUpdaterShouldAutoDeleteAfterInstall(
    NSUInteger keepCount,
    BOOL installSucceeded,
    BOOL fileBusy);

/// Ambiguity decay for retained handoffs. An expired handoff
/// record kept for backup attribution must not make every later
/// install ambiguous forever: an identified handoff counts
/// toward ambiguity only inside its protection window plus
/// `graceInterval`, and an unidentified handoff (which could
/// belong to any bundle) only inside the protection window
/// itself. The backup's own handoff is exempted by the caller,
/// which knows the linkage.
FOUNDATION_EXPORT BOOL LCUpdaterHandoffCountsForAmbiguity(
    NSDate * _Nullable handoffDate,
    NSString * _Nullable bundleIdentifier,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval);

/// Paths whose recorded target the marker proves installed:
/// identified bundle, known target version/build matching the
/// marker, installation succeeded, at or after the handoff.
/// Such a retained record no longer creates ambiguity and can
/// be dropped even when several handoffs overlapped. A handoff
/// without a recorded target is never proven this way.
FOUNDATION_EXPORT NSSet<NSString *> *
LCUpdaterHandoffPathsProvenInstalledByMarkers(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers);

/// Paths whose install is proven AND uniquely attributable for
/// release-alias recording. Proven means a succeeded marker for
/// the bundle matching the recorded actual target, installed at
/// or after the handoff and within `maxInstallDelay` of it: a
/// marker written days later (the same version installed from
/// another route after this handoff was cancelled) must not
/// record an alias for a source that was never installed.
/// Unique means no other pending handoff could have produced
/// that marker: another same-bundle (or unidentified) handoff
/// inside the same window whose target is unknown or also
/// matches the marker blocks recording, unless every such
/// candidate carries the identical aliasKey (the same asset
/// handed off twice still attributes to that one key). Only
/// summaries with an aliasKey are returned.
FOUNDATION_EXPORT NSSet<NSString *> *
LCUpdaterUniquelyProvenHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers,
    NSTimeInterval maxInstallDelay);
/// Same unique-proof rule grouped by source key instead of
/// alias key, for auto-binding: a proven GitHub install binds
/// even when alias recording is ineligible (actual ==
/// declared, no asset identity, alias already recorded).
/// Only summaries with a sourceKey are returned.
FOUNDATION_EXPORT NSSet<NSString *> *
LCUpdaterUniquelyProvenSourceHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers,
    NSTimeInterval maxInstallDelay);

/// YES when a handed-off install was superseded by a later proven
/// success of the same bundle, so its pre-update backup
/// protection must not stick forever (cancelled update to v2,
/// then a successful v3). Supersession requires the proven
/// install to be STRICTLY NEWER than the backup's own actual
/// version/build (`backupVersion`/`backupBuild`, read from the
/// backup IPA): a rollback/reinstall of the backup version, an
/// older install, or an unknown/incomparable version never
/// supersedes (fail closed — the backup may still be needed).
/// The proof is either a succeeded marker installed strictly
/// after `handoffDate`, newer than the backup, and differing
/// from this record's ACTUAL target, or a marker proving a
/// newer handoff/designation (`newerEvidence`, same bundle,
/// handed off after this record, known target newer than the
/// backup and matching the marker). A legacy record whose
/// target is only the declared tag (`targetIsActual` NO) is
/// never superseded by target difference alone — the marker may
/// be that very install under its internal version — only by
/// newer proven evidence. A marker matching this record's
/// target is confirmation, not supersession, and a failed
/// signing never supersedes.
FOUNDATION_EXPORT BOOL LCUpdaterHandedInstallSupersededByMarkers(
    NSString * _Nullable bundleIdentifier,
    NSDate * _Nullable handoffDate,
    NSString * _Nullable targetVersion,
    NSString * _Nullable targetBuild,
    BOOL targetIsActual,
    NSString * _Nullable backupVersion,
    NSString * _Nullable backupBuild,
    NSArray<LCUpdaterInstalledAppMarker *> *markers,
    NSArray<LCUpdaterPendingHandoffSummary *> *newerEvidence);

/// YES when an expired (protection window elapsed) handoff must
/// fall through to completion/auto-delete instead of being
/// retained or dropped by the expiry branch: a completed
/// handoff whose keep-0 delete was deferred (busy) retries, and
/// a keep-0 handoff whose success is only confirmed after
/// expiry (still uniquely attributed inside the grace window)
/// completes and deletes instead of stranding the archive.
FOUNDATION_EXPORT BOOL LCUpdaterExpiredHandoffFallsThrough(
    NSUInteger keepCount,
    BOOL completed,
    BOOL autoDeleteEligible);

/// YES when a finished keep-0 handoff (proven succeeded or
/// merely finished, e.g. signing failed) not yet uniquely attributable
/// (`autoDeleteEligible` NO) is retained for retry instead of
/// being discarded at finish: while it is inside its protection
/// + grace window, or while a blocker still counts toward its
/// ambiguity (`blockerStillCounts`, decay-filtered by the
/// caller). When the blocker decays the handoff becomes
/// eligible and auto-deletes; when neither holds the record is
/// dropped and the archive retained for manual deletion.
/// Keep counts above 0 are never retained this way. The
/// caller bounds the deferral to the attribution window:
/// past it, keep 0 deletes even if a blocker still counts.
FOUNDATION_EXPORT BOOL
LCUpdaterShouldRetainAmbiguousFinishedHandoff(
    NSUInteger keepCount,
    BOOL finished,
    BOOL ambiguousFinished,
    BOOL autoDeleteEligible,
    NSDate * _Nullable handoffDate,
    NSString * _Nullable bundleIdentifier,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval,
    BOOL blockerStillCounts);

/// YES when a handoff record still protects its archive file
/// from a same-slot re-download commit overwriting it: the
/// record is completed (keep-0 delete deferred/pending, so the
/// old record would delete the new bytes), backup-linked (its
/// content is the update a flagged backup's confirmation reads),
/// owed a final boundary marker scan, retained as an ambiguous
/// finished keep-0 handoff awaiting blocker decay, or still
/// inside its ambiguity window (protection, plus grace when
/// identified). Protection ends only when the record itself is
/// dropped or decays past every one of these.
FOUNDATION_EXPORT BOOL
LCUpdaterHandoffProtectsCommitDestination(
    NSDate * _Nullable handoffDate,
    NSString * _Nullable bundleIdentifier,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval,
    BOOL completed,
    BOOL backupLinked,
    BOOL finalScanPending,
    BOOL ambiguousFinished);

/// YES when an expired handoff record is retained past its
/// protection window: it is not proven installed, and either an
/// alias recording is still pending, it is a flagged backup's
/// own handoff, an identified keep-0 handoff is still inside
/// the ambiguity grace window (so a late confirmation can
/// auto-delete; protection itself stays expired), an identified
/// handoff inside the grace window shares a bundle with a
/// flagged backup, or a final marker scan after the window
/// boundary is still owed (`finalScanPending`). A proven
/// keep-0 handoff whose auto-delete is still blocked by
/// ambiguity (`ambiguousAutoDeletePending`, bounded by
/// LCUpdaterShouldRetainAmbiguousFinishedHandoff) is retained
/// despite being proven: dropping it would strand the archive
/// the retry is meant to delete.
FOUNDATION_EXPORT BOOL LCUpdaterShouldRetainExpiredHandoff(
    NSDate * _Nullable handoffDate,
    NSString * _Nullable bundleIdentifier,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval,
    NSUInteger keepCount,
    BOOL aliasPending,
    BOOL backupLinked,
    BOOL sameBundleBackup,
    BOOL provenInstalled,
    BOOL finalScanPending,
    BOOL ambiguousAutoDeletePending,
    BOOL installStillProtected);

/// YES when a handoff is owed one final marker scan: it was
/// eligible for alias recording and/or keep-0 auto-delete
/// (`eligible`), its attribution window (protection + grace)
/// has ended, and no marker scan has run at or after the window
/// boundary — a throttled scan must not let the record be
/// dropped at the boundary without checking for a marker
/// written just inside the window.
FOUNDATION_EXPORT BOOL LCUpdaterHandoffFinalMarkerScanPending(
    NSDate * _Nullable handoffDate,
    NSString * _Nullable bundleIdentifier,
    NSDate *now,
    NSDate * _Nullable lastMarkerScanDate,
    NSTimeInterval attributionWindow,
    BOOL eligible);

/// YES when a pending handoff is the very flow that stamped one
/// backup designation record, so its confirmed-success shortcut
/// may release that record: same bundle, handed off no earlier
/// than the record, designation token (and backup file) equal
/// when a token is given — a nil token is the synthetic legacy
/// record, matched by the shared handoff timestamp instead —
/// and, when the record carries an actual target, the handoff's
/// recorded target equal to it. A later reinstall of the same
/// archive file under a different flow never matches.
FOUNDATION_EXPORT BOOL LCUpdaterHandoffSummaryMatchesBackupRecord(
    LCUpdaterPendingHandoffSummary * _Nullable summary,
    NSString * _Nullable backupFile,
    NSString * _Nullable backupDesignation,
    NSString * _Nullable bundleIdentifier,
    NSDate * _Nullable handoffDate,
    NSString * _Nullable targetVersion,
    NSString * _Nullable targetBuild,
    BOOL targetIsActual);

typedef NS_ENUM(NSInteger, LCUpdaterArchiveDeleteFailure) {
    LCUpdaterArchiveDeleteFailureNone = 0,
    LCUpdaterArchiveDeleteFailureNotFound,
    LCUpdaterArchiveDeleteFailureBusy,
    LCUpdaterArchiveDeleteFailurePermissionDenied,
    LCUpdaterArchiveDeleteFailureOther,
    /// Internal EPERM: containment/identity mismatch (folded
    /// key used as a path, symlink, swapped/changed file,
    /// unknown inode) — NOT a permission problem. Reporting
    /// it as PermissionDenied sent users to check file
    /// permissions for a path-identity bug (Clear All,
    /// Hui 2026-12-28).
    LCUpdaterArchiveDeleteFailureIdentityMismatch
};

/// Classify an NSFileManager deletion error, including wrapped POSIX errors.
FOUNDATION_EXPORT LCUpdaterArchiveDeleteFailure LCUpdaterClassifyArchiveDeleteError(
    NSError * _Nullable error);

typedef NS_ENUM(NSInteger, LCUpdaterArchiveIndexFingerprintAction) {
    LCUpdaterArchiveIndexFingerprintKeep = 0,
    /// Legacy entry without a recorded file fingerprint whose
    /// recorded size (when present) still matches: adopt the
    /// current file's fingerprint once.
    LCUpdaterArchiveIndexFingerprintAdopt,
    /// File missing, fingerprint mismatch, or recorded-size
    /// mismatch: the index entry (designation / delete-pending /
    /// identity) must not be inherited by whatever file now sits
    /// at that path, or by a later same-name file.
    LCUpdaterArchiveIndexFingerprintDropEntry
};

/// Decide an index entry's fate from the file now at its path.
/// `recordedSizeMatches` is YES when no actual size was recorded
/// or it equals the current size.
FOUNDATION_EXPORT LCUpdaterArchiveIndexFingerprintAction
LCUpdaterArchiveIndexFingerprintActionFor(BOOL fileExists,
                                         BOOL hasFingerprint,
                                         BOOL fingerprintMatches,
                                         BOOL recordedSizeMatches);

/// YES when a failed keep-0 auto-delete should be retried
/// instead of releasing the handoff and stranding the archive:
/// every failure except NotFound (already gone) retries, up to
/// a bounded attempt count so a permanent error cannot spin
/// the reconcile timer forever.
FOUNDATION_EXPORT BOOL LCUpdaterAutoDeleteShouldRetry(
    LCUpdaterArchiveDeleteFailure failure, NSUInteger attemptsSoFar);

/// Backoff before the next auto-delete retry: grows from the
/// base interval, capped at one minute.
FOUNDATION_EXPORT NSTimeInterval LCUpdaterAutoDeleteRetryBackoff(
    NSUInteger attemptsSoFar);

/// Why an archive is exempt from automatic deletion (prune,
/// backup auto-delete). One queue-only helper in the download
/// manager collects these for every path so all deleters agree
/// on the facts; explicit user deletion (Clear All, Storage
/// Clean Selected) honors every bit except Backup.
/// Backup = designated pre-update backup with a pending
/// designation; Handoff = unfinished install handoff inside its
/// attribution window; Confirm = install confirm card on screen
/// or queued; PendingOutcome = unexpired background-download
/// outcome referencing the archive (or as its backup);
/// InFlight = just committed / just looked up, confirm or
/// pending registration not yet landed; AliasPending = handoff
/// whose release-alias recording is still pending and whose
/// install has neither finished nor completed.
typedef NS_OPTIONS(NSUInteger, LCUpdaterArchiveExemptionReason) {
    LCUpdaterArchiveExemptionNone = 0,
    LCUpdaterArchiveExemptionBackup = 1 << 0,
    LCUpdaterArchiveExemptionHandoff = 1 << 1,
    LCUpdaterArchiveExemptionConfirm = 1 << 2,
    LCUpdaterArchiveExemptionPendingOutcome = 1 << 3,
    LCUpdaterArchiveExemptionInFlight = 1 << 4,
    LCUpdaterArchiveExemptionAliasPending = 1 << 5,
};

/// Merge per-reason path sets into path -> reason mask.
/// Malformed entries (non-number keys, non-set values, empty
/// paths) are ignored; a path in several sets carries every bit.
FOUNDATION_EXPORT NSDictionary<NSString *, NSNumber *> *
LCUpdaterArchiveExemptionsByPath(
    NSDictionary<NSNumber *, NSSet<NSString *> *> * _Nullable
        pathsByReason);

/// Earliest expiry still in the future at `now`, or nil when
/// every exemption is timeless (confirm pin, pending backup
/// designation) or already expired. The reconcile timer wakes
/// at this instant so an expired exemption prunes promptly
/// instead of stranding the archive until the next foreground.
FOUNDATION_EXPORT NSDate * _Nullable LCUpdaterNextExemptionExpiry(
    NSArray<NSDate *> * _Nullable expiries, NSDate * _Nullable now);

/// YES when some exemption expiry has already passed at `now`:
/// a reconcile round observing this owes a prune (the archive
/// it protected is deletable now), even on a timer tick.
FOUNDATION_EXPORT BOOL LCUpdaterHasExpiredExemption(
    NSArray<NSDate *> * _Nullable expiries, NSDate * _Nullable now);

/// YES while a handoff's release-alias recording is still owed:
/// not yet recorded, source/asset/declared/target identity all
/// present, declared version differs from the IPA's actual
/// target version (case-insensitive) or the declared build
/// differs from the actual build, and the handoff is still
/// inside the attribution window. Declared == actual records
/// no alias, so it never exempts an archive from pruning.
FOUNDATION_EXPORT BOOL LCUpdaterAliasRecordPending(
    BOOL aliasRecorded,
    NSString * _Nullable sourceKey,
    NSString * _Nullable assetKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable targetVersion,
    NSString * _Nullable targetBuild,
    NSDate * _Nullable handoffDate,
    NSDate * _Nullable now,
    NSTimeInterval attributionWindow);

/// Alias-pending prune exemption: the record is still owed
/// (above) AND the install has neither finished (marker
/// written) nor completed. A finished install's file may
/// delete at keep 0; only its handoff record is retained for
/// the alias recording.
FOUNDATION_EXPORT BOOL LCUpdaterAliasPendingExempt(
    BOOL aliasRecorded,
    NSString * _Nullable sourceKey,
    NSString * _Nullable assetKey,
    NSString * _Nullable declaredVersion,
    NSString * _Nullable declaredBuild,
    NSString * _Nullable targetVersion,
    NSString * _Nullable targetBuild,
    NSDate * _Nullable handoffDate,
    NSDate * _Nullable now,
    NSTimeInterval attributionWindow,
    BOOL completed,
    BOOL finished);

/// Next reconcile timer interval: the sooner of the marker-scan
/// cadence and the next exemption/retry expiry, clamped to
/// 1...3600 seconds. A non-positive or non-finite marker
/// interval means no marker cadence is owed (hourly wake); a
/// non-finite expiry means no expiry is owed; an expiry already
/// due wakes in 1 second.
FOUNDATION_EXPORT NSTimeInterval LCUpdaterNextReconcileInterval(
    NSTimeInterval markerInterval,
    NSTimeInterval secondsUntilNextExpiry);

/// Whether a reconcile round owes a prune. Prune runs at every
/// keep count (keep-count and 2 GB cap retention, not only
/// keep 0), but a 1-second timer tick must not rescan/delete
/// every round: something must have changed — a forced round
/// (launch/foreground/page open), a due prune-delete retry, an
/// exemption that just expired, or retention state changed
/// this round (handoff/backup released or completed) — and
/// there must be something retention could delete: any archive
/// at keep 0, or an over-retention plan (keep-count/cap excess)
/// above 0.
FOUNDATION_EXPORT BOOL LCUpdaterReconcileShouldPrune(
    BOOL force,
    BOOL pruneRetryDue,
    BOOL expiredExemption,
    BOOL retentionStateChanged,
    NSUInteger keepCount,
    NSUInteger archiveCount,
    BOOL overRetention);

/// YES when a recorded actual size does not prove the file
/// changed: no (or a malformed/non-positive) recorded size,
/// or it equals the current size. Legacy/minimal index
/// entries without `actualSize` must adopt/keep, never drop
/// (dropping loses a backup designation/delete-pending).
FOUNDATION_EXPORT BOOL LCUpdaterRecordedSizeMatches(
    id _Nullable recordedSize, int64_t currentSize);

/// YES when a completed keep-0 delete is blocked by the
/// exemption mask. A pending-outcome exemption alone does
/// not block when it is stale (`pendingOutcomeStale`: a
/// succeeded marker for this archive was written after the
/// pending outcome was created, the same exception prune
/// applies); every other reason (backup designation,
/// confirm, in-flight, handoff, alias-pending) still blocks.
FOUNDATION_EXPORT BOOL LCUpdaterCompletedDeleteBlockedByExemptions(
    NSUInteger exemptionReasons, BOOL pendingOutcomeStale);

/// Expiry after a renewal opportunity (foreground return, or
/// a reconcile round while the app is not active): an
/// in-flight exemption bridging commit -> confirm/pending
/// registration must not lapse while the process was
/// suspended and the main queue never got to register the
/// pending outcome. Renewal extends to at least
/// `now + graceInterval`; without renewal the expiry stands.
FOUNDATION_EXPORT NSDate * _Nullable
LCUpdaterExemptionRenewedExpiry(NSDate * _Nullable expiry,
                                NSDate * _Nullable now,
                                NSTimeInterval graceInterval,
                                BOOL renew);

/// Marker-scan cadence by youngest handed-off age: fast
/// while an install normally finishes, then backing off so
/// a replace prompt left waiting for hours does not rescan
/// installed-app metadata every few seconds.
FOUNDATION_EXPORT NSTimeInterval
LCUpdaterMarkerScanIntervalForAge(NSTimeInterval youngestAge);

/// How a same-path second handoff merges alias identity with
/// the record it supersedes. AdoptExisting: the new flow
/// carries no complete alias identity, keep the old pending
/// one. KeepNew: the new flow's own identity wins (a
/// different source/asset must not be attributed to the old
/// flow). AlreadyRecorded: same identity and same actual
/// target, the recorded alias already covers this install.
/// A repack (same identity, different actual target) is
/// KeepNew with recording still owed, so the proven
/// reinstall overwrites/clears the stale alias.
typedef NS_ENUM(NSInteger, LCUpdaterHandoffMergeAliasDecision) {
    LCUpdaterHandoffMergeAliasKeepNew = 0,
    LCUpdaterHandoffMergeAliasAdoptExisting,
    LCUpdaterHandoffMergeAliasAlreadyRecorded,
};
FOUNDATION_EXPORT LCUpdaterHandoffMergeAliasDecision
LCUpdaterHandoffMergeAliasDecisionFor(
    BOOL existingAliasRecorded,
    NSString * _Nullable existingAliasKey,
    NSString * _Nullable newAliasKey,
    NSString * _Nullable existingTargetVersion,
    NSString * _Nullable existingTargetBuild,
    NSString * _Nullable newTargetVersion,
    NSString * _Nullable newTargetBuild);

/// What a Download Manager / Storage page does with a downloads
/// change post. Progress ticks never reload archives (Manage
/// updates cells in place; Storage ignores them). A structural
/// post reloads now, unless the page is blocked (modal/clean/
/// throttle/active download), in which case it marks itself
/// dirty and reloads trailing once unblocked instead of
/// dropping the change and showing deleted rows.
typedef NS_ENUM(NSInteger, LCUpdaterDownloadsReloadDecision) {
    LCUpdaterDownloadsReloadIgnoreProgress = 0,
    LCUpdaterDownloadsReloadNow,
    LCUpdaterDownloadsReloadMarkDirty,
};
FOUNDATION_EXPORT LCUpdaterDownloadsReloadDecision
LCUpdaterDownloadsReloadDecisionFor(BOOL progressOnly, BOOL blocked);

NS_ASSUME_NONNULL_END
