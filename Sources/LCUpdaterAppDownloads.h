// LCAppUpdater — IPA download management for installed apps
// (1.5.17, Livebox idea).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterStoragePolicy.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterAppDownloadsDidChangeNotification;
/// userInfo key (@YES) on LCUpdaterAppDownloadsDidChangeNotification
/// when the post is only a download-progress tick: archives did not
/// change, so observers may update progress cells in place instead
/// of rescanning. Every other post (archive added/deleted/pruned,
/// backup flag, download state transition) omits it and observers
/// must reload archives too — treating a structural post as a
/// progress tick leaves deleted IPAs listed in Download Manager.
FOUNDATION_EXPORT NSString * const LCUpdaterAppDownloadsProgressKey;
/// UserDefaults key for the per-app archive keep count (NSNumber, 0-3,
/// default 2). Included in the config-backup whitelist.
FOUNDATION_EXPORT NSString * const LCUpdaterAppArchiveKeepCountDefaultsKey;
/// UserDefaults key for the pause/resume map: remote URL string ->
/// @{file, appName, version, bundleIdentifier, size, sha256}.
FOUNDATION_EXPORT NSString * const LCUpdaterAppDownloadResumeMapDefaultsKey;
/// UserDefaults key for the archive index: array of
/// @{file, bundleIdentifier, appName, version, size, sha256}. The
/// directory scan is authoritative; the index only fills in metadata
/// the file name cannot carry. size/sha256 are only present for
/// archives recorded by 1.5.17+ downloads (S1).
FOUNDATION_EXPORT NSString * const LCUpdaterAppDownloadedIPAsDefaultsKey;
/// Error domain/codes returned by archive deletion.
FOUNDATION_EXPORT NSString * const LCUpdaterAppDownloadsDeleteErrorDomain;
typedef NS_ENUM(NSInteger, LCUpdaterAppDownloadsDeleteErrorCode) {
    LCUpdaterAppDownloadsDeleteErrorProtected = 1,
    LCUpdaterAppDownloadsDeleteErrorNotFound,
    LCUpdaterAppDownloadsDeleteErrorBusy,
    LCUpdaterAppDownloadsDeleteErrorPermissionDenied,
    LCUpdaterAppDownloadsDeleteErrorFailed
};

/// Effective per-app archive keep count (0-3; a missing or out-of-range
/// stored value means the default 2).
NSUInteger LCUpdaterAppArchiveKeepCount(void);
/// Global archive cap: 2 GB. When exceeded, the oldest archived IPAs
/// are pruned first.
FOUNDATION_EXPORT const int64_t LCUpdaterAppArchiveMaxBytes;

typedef NS_ENUM(NSInteger, LCUpdaterAppDownloadState) {
    LCUpdaterAppDownloadStateDownloading = 0,
    LCUpdaterAppDownloadStatePaused,
    LCUpdaterAppDownloadStateFailed,
    LCUpdaterAppDownloadStateFinished,
    LCUpdaterAppDownloadStateCancelled
};

/// One archived .ipa on disk.
@interface LCUpdaterArchivedIPA : NSObject
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, copy) NSString *fileName;
@property (nonatomic, assign) int64_t size;
/// Scan-time file identity (inode + exact mtime). Prune /
/// clear-all deletes bind to this snapshot: a file swapped
/// in at the same path after the scan is a different
/// archive that no retention decision ever judged, and
/// must be kept, not deleted under the old file's verdict.
@property (nonatomic, assign) uint64_t fileInode;
@property (nonatomic, assign) int64_t fileMtimeSec;
@property (nonatomic, assign) int64_t fileMtimeNsec;
@property (nonatomic, strong, nullable) NSDate *modifiedDate;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
/// Human-readable origin derived from the index canonical source
/// URL (GitHub owner/repo, else host); nil for legacy archives.
@property (nonatomic, copy, nullable) NSString *sourceLabel;
/// YES while this archive is the designated pre-update backup for
/// a pending install: exempt from automatic pruning and the size
/// cap until that install is confirmed successful. Explicit
/// user deletion — this file alone, Clear All, Storage Clean
/// Selected — still deletes it.
@property (nonatomic, assign) BOOL preUpdateBackup;
/// Version the pending install replaces this backup with, when
/// `preUpdateBackup` is YES and the index recorded it.
@property (nonatomic, copy, nullable) NSString *preUpdateBackupForVersion;
/// Build split from the archive version ("1.2.3 (45)" -> "45").
@property (nonatomic, copy, nullable) NSString *buildVersion;
/// The IPA's actual internal identity recorded at commit, when
/// known (nil for archives committed before it was recorded).
/// `version`/`bundleIdentifier` above stay the source-declared
/// values; backup/rollback comparisons use the actual ones.
@property (nonatomic, copy, nullable) NSString *actualBundleIdentifier;
@property (nonatomic, copy, nullable) NSString *actualVersion;
@property (nonatomic, copy, nullable) NSString *actualBuild;
@end

/// One download (in progress, paused, failed, or finished).
@interface LCUpdaterAppDownload : NSObject
@property (nonatomic, copy) NSString *appName;
/// Effective bundle the install flow keys on (installed
/// bundle when matched, else declared).
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
/// Source-declared bundle for the archive index: nil =
/// unknown (legacy, fall back to bundleIdentifier), @"" =
/// source declared none. The index must never record the
/// installed bundle as declared (#32).
@property (nonatomic, copy, nullable) NSString *declaredBundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, strong) NSURL *remoteURL;
/// Stable source identity used with remoteURL to bind archive reuse.
@property (nonatomic, strong, nullable) NSURL *sourceURL;
@property (nonatomic, assign) BOOL sourceIsGitHub;
@property (nonatomic, copy, nullable) NSString *sourceName;
@property (nonatomic, copy, nullable) NSString *sourceKey;
@property (nonatomic, strong, nullable) NSNumber *expectedSize;
@property (nonatomic, copy, nullable) NSString *expectedSHA256;
@property (nonatomic, copy, nullable) NSString *canonicalSourceURL;
@property (nonatomic, copy, nullable) NSString *canonicalDownloadURL;
@property (nonatomic, copy, nullable) NSString *downloadScheme;
/// Provenance identity override (local-file import): the
/// archive slot keys on this stable content identity URL
/// instead of remoteURL, whose picked-file path changes on
/// every pick. Fetching still reads remoteURL. nil for
/// ordinary source/direct-link downloads.
@property (nonatomic, strong, nullable) NSURL *identityURL;
/// GitHub API release-asset endpoint (private-repo fetch
/// target). When set and a token is saved, fetching uses this
/// URL with Authorization + octet-stream Accept instead of
/// remoteURL, which stays the archive identity. nil for
/// non-GitHub downloads.
@property (nonatomic, strong, nullable) NSURL *apiAssetURL;
@property (nonatomic, assign) LCUpdaterAppDownloadState state;
@property (nonatomic, assign) int64_t receivedBytes;
@property (nonatomic, assign) int64_t expectedBytes;
/// Smoothed bytes/sec while downloading, 0 unknown/paused.
@property (nonatomic, assign) double speedBytesPerSecond;
/// Seconds remaining, -1 unknown.
@property (nonatomic, assign, readonly) double etaSeconds;
@property (nonatomic, copy, nullable) NSString *errorMessage;
/// Structured form of errorMessage for re-rendering after a UI
/// language switch: the underlying failure, or the English
/// localization key of a literal message. See LCSourceStatus.
@property (nonatomic, strong, nullable) NSError *error;
@property (nonatomic, copy, nullable) NSString *errorMessageKey;
/// Arguments for errorMessageKey (NSString / NSNumber / NSError),
/// re-rendered with the key after a language switch.
@property (nonatomic, copy, nullable) NSArray *errorMessageArguments;
@property (nonatomic, strong, nullable) NSURL *archivedFileURL; // set when finished
@property (nonatomic, assign, readonly) double progress; // 0..1, -1 when unknown
@end

/// One app download request.
@interface LCUpdaterAppDownloadRequest : NSObject
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
/// See LCUpdaterAppDownload.declaredBundleIdentifier.
@property (nonatomic, copy, nullable) NSString *declaredBundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, strong) NSURL *remoteURL;
@property (nonatomic, strong, nullable) NSURL *sourceURL;
@property (nonatomic, assign) BOOL sourceIsGitHub;
@property (nonatomic, copy, nullable) NSString *sourceName;
@property (nonatomic, copy, nullable) NSString *sourceKey;
@property (nonatomic, strong, nullable) NSNumber *expectedSize;
@property (nonatomic, copy, nullable) NSString *expectedSHA256;
@property (nonatomic, copy, nullable) NSString *canonicalSourceURL;
@property (nonatomic, copy, nullable) NSString *canonicalDownloadURL;
@property (nonatomic, copy, nullable) NSString *downloadScheme;
/// Provenance identity override (local-file import): the
/// archive slot keys on this stable content identity URL
/// instead of remoteURL, whose picked-file path changes on
/// every pick. Fetching still reads remoteURL. nil for
/// ordinary source/direct-link downloads.
@property (nonatomic, strong, nullable) NSURL *identityURL;
/// GitHub API release-asset endpoint (private-repo fetch
/// target). When set and a token is saved, fetching uses this
/// URL with Authorization + octet-stream Accept instead of
/// remoteURL, which stays the archive identity. nil for
/// non-GitHub downloads.
@property (nonatomic, strong, nullable) NSURL *apiAssetURL;
+ (instancetype)requestWithAppName:(NSString *)appName
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                           version:(NSString *)version
                         remoteURL:(NSURL *)remoteURL
                      expectedSize:(nullable NSNumber *)expectedSize
                    expectedSHA256:(nullable NSString *)expectedSHA256;
+ (instancetype)requestWithAppName:(NSString *)appName
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                           version:(NSString *)version
                         remoteURL:(NSURL *)remoteURL
                         sourceURL:(nullable NSURL *)sourceURL
                    sourceIsGitHub:(BOOL)sourceIsGitHub
                      expectedSize:(nullable NSNumber *)expectedSize
                    expectedSHA256:(nullable NSString *)expectedSHA256;
@end

/// B09 thread contract: all mutable state lives on the
/// manager's serial queue; public methods may be called from
/// any queue and completions run on the main queue unless a
/// method doc says otherwise. Synchronous accessors
/// (archivedIPAs, allDownloads, totals) block briefly on the
/// manager queue — do not call them from that queue.
@interface LCUpdaterAppDownloadManager : NSObject
+ (instancetype)sharedManager;

/// Archive directory: Documents/LCAppUpdaterDownloads (sibling of the
/// Tweaks root, visible in Files). Created on demand.
- (NSString *)archiveDirectory;
/// Index entry for an archived file name (@{file, bundleIdentifier,
/// appName, version, size, sha256}), or nil. Size/sha256 are the
/// values the source declared when the file was downloaded.
- (nullable NSDictionary *)archiveIndexEntryForFileName:(NSString *)fileName;
/// All archived IPAs, newest first. Reads the directory, so it never
/// goes stale; the bundle-ID index only fills in metadata.
/// SYNCHRONOUS: blocks the caller on the manager queue
/// (behind any commit SHA/prune) plus a full directory
/// scan — never call from the main thread in a user flow;
/// use archivedIPAsCached for rendering or
/// refreshArchivedIPAsCacheWithCompletion: when the flow
/// needs state fresh as of now (route-A part2 M3).
- (NSArray<LCUpdaterArchivedIPA *> *)archivedIPAs;
/// Total archived size in bytes.
- (int64_t)totalArchivedBytes;

/// All downloads the manager knows about (in progress, paused, failed),
/// newest first. Finished downloads leave this list — they are archives
/// by then.
- (NSArray<LCUpdaterAppDownload *> *)allDownloads;
/// Non-blocking snapshots for main-thread rendering: return
/// the last cached list immediately (empty before the first
/// seed) and refresh it asynchronously on the manager queue
/// when stale. Membership may lag one structural change;
/// the change notification that follows a refresh lets
/// observers re-render. Exact callers (backup designation,
/// diagnostics) keep using the synchronous accessors above.
- (NSArray<LCUpdaterAppDownload *> *)allDownloadsCached;
- (NSArray<LCUpdaterArchivedIPA *> *)archivedIPAsCached;
/// Test-only: cached-total contract asserted by source-slice tests; UI uses totalArchivedBytes.
- (int64_t)totalArchivedBytesCached;
/// Force an asynchronous archive-cache refresh; completion
/// (main queue) receives a list from a scan that began
/// after this call (queued behind any in-flight scan, with
/// one trailing scan serving all queued completions) —
/// never the stale cache. This is the exact-but-async
/// replacement for archivedIPAs on the main thread.
- (void)refreshArchivedIPAsCacheWithCompletion:
    (nullable void (^)(NSArray<LCUpdaterArchivedIPA *> *))completion;
/// Re-render failed downloads' errorMessage in the current UI
/// language (call after the language picker writes the override;
/// failed downloads outlive the rebuilt manager UI).
- (void)relocalizeDownloadErrorMessages;

/// Async form: never waits on the manager queue (a busy
/// SHA/prune froze the tap). onStarted (main queue, before
/// any completion) receives the tracked download.
- (void)downloadAppAsync:(LCUpdaterAppDownloadRequest *)request
               onStarted:(nullable void (^)(LCUpdaterAppDownload *download))onStarted
              completion:(void (^)(LCUpdaterAppDownload *download, NSURL * _Nullable archivedFileURL, NSError * _Nullable error))completion;
- (void)pauseDownload:(LCUpdaterAppDownload *)download;
- (void)resumeDownload:(LCUpdaterAppDownload *)download;
- (void)cancelDownload:(LCUpdaterAppDownload *)download;
/// Outcome of a pause/resume/cancel request, for honest UI
/// feedback: during verification pause parks the staged
/// file and cancel drops it (both Applied), while a state
/// mismatch (already paused/finished/superseded) applies
/// nothing. Toasting "paused" / "cancelled"
/// unconditionally misreported both. IgnoredVerifying is
/// retained for API compatibility; no path returns it now.
typedef NS_ENUM(NSInteger, LCUpdaterDownloadControlOutcome) {
    LCUpdaterDownloadControlApplied = 0,
    LCUpdaterDownloadControlIgnoredVerifying,
    LCUpdaterDownloadControlIgnoredState,
};
/// Completion (main queue, exactly once). Pause reports
/// Applied only once the download actually reaches Paused
/// (the resume-data callback), not when the tap lands.
- (void)pauseDownload:(LCUpdaterAppDownload *)download
           completion:(nullable void (^)(
               LCUpdaterDownloadControlOutcome))completion;
- (void)resumeDownload:(LCUpdaterAppDownload *)download
            completion:(nullable void (^)(
                LCUpdaterDownloadControlOutcome))completion;
- (void)cancelDownload:(LCUpdaterAppDownload *)download
            completion:(nullable void (^)(
                LCUpdaterDownloadControlOutcome))completion;

/// Designate the archived copy of the currently installed version
/// as the pre-update backup before an update/rollback install
/// starts downloading, so the download's own pruning cannot delete
/// it. Returns that archive, or nil when Downloads holds no exact
/// bundle ID + version (+build, when known) copy — the installed
/// app cannot be extracted, so there is no backup to keep.
/// `outProtected` is YES only when the protection flag was written
/// to the index, and `outDesignation` then carries this flow's
/// UUID designation token: designations are flow-scoped and
/// refcounted in the index, so one flow cancelling never clears
/// another flow's protection, and preparing never supersedes a
/// different flow's backup. A backup already handed off awaiting
/// install confirmation is not re-designated (outProtected YES,
/// designation nil): its protection belongs to that install.
- (nullable LCUpdaterArchivedIPA *)preparePreUpdateBackupForBundleIdentifier:(nullable NSString *)bundleIdentifier
                                                             currentVersion:(nullable NSString *)currentVersion
                                                               currentBuild:(nullable NSString *)currentBuild
                                                              targetVersion:(nullable NSString *)targetVersion
                                                                targetBuild:(nullable NSString *)targetBuild
                                                              excludingPath:(nullable NSString *)excludingPath
                                                               outProtected:(nullable BOOL *)outProtected
                                                           outDesignation:(NSString *_Nullable *_Nullable)outDesignation;
/// Speculative form for a download whose declared version equals
/// the installed version: the IPA's actual internal version is
/// unknown until it lands, and may replace the installed copy
/// (#32). Designates the installed copy before the download so
/// commit pruning cannot delete it; the caller releases the
/// designation after the download if the actual IPA does not
/// replace the installed version, and only then treats it as
/// the real (strict) backup. `targetVersion`/`targetBuild` are
/// the declared values recorded on the designation.
- (nullable LCUpdaterArchivedIPA *)prepareSpeculativePreUpdateBackupForBundleIdentifier:(nullable NSString *)bundleIdentifier
                                                             currentVersion:(nullable NSString *)currentVersion
                                                               currentBuild:(nullable NSString *)currentBuild
                                                              targetVersion:(nullable NSString *)targetVersion
                                                                targetBuild:(nullable NSString *)targetBuild
                                                              excludingPath:(nullable NSString *)excludingPath
                                                               outProtected:(nullable BOOL *)outProtected
                                                           outDesignation:(NSString *_Nullable *_Nullable)outDesignation;
/// Release one flow's prepared backup designation when its install
/// never reached the handoff (download failed/paused/cancelled,
/// confirm cancelled). Only that designation is removed; the flag
/// clears only when no designation remains and no handoff is
/// pending. A backup whose install was already handed off is only
/// released by reconciliation after confirmed success, never here.
- (void)releasePreUpdateBackupAtPath:(nullable NSString *)path
                        designation:(nullable NSString *)designation;
/// The archived previous version a one-tap rollback would install
/// (highest version below installed for this bundle ID, including
/// a same-version older build), or nil. Explicit installs only:
/// rollback never touches the update badge or the ignore state.
- (nullable LCUpdaterArchivedIPA *)rollbackArchiveForBundleIdentifier:(nullable NSString *)bundleIdentifier
                                                      installedVersion:(nullable NSString *)installedVersion
                                                        installedBuild:(nullable NSString *)installedBuild;
/// YES when this archived version is strictly older than the
/// installed version of the same app (Downloads "Roll Back"),
/// including a same-version older build.
- (BOOL)isRollbackArchive:(LCUpdaterArchivedIPA *)archived
         installedVersion:(nullable NSString *)installedVersion
           installedBuild:(nullable NSString *)installedBuild;

/// Track an install handoff to LiveContainer. While unconfirmed, the path is
/// protected from automatic pruning and manual deletion for up to 30 minutes.
/// When LiveContainer records a successful installation at or after the
/// handoff time, reconciliation releases the protection immediately; with
/// keep count 0 the corresponding archive is then deleted automatically.
/// Also stamps exactly the backup this flow designated
/// (`backupPath` + `backupDesignation`) with the handoff, so its
/// protection lasts until this install is confirmed successful
/// (then ordinary retention applies; keep 0 deletes the backup
/// too). No backup/designation means no stamp — never the first
/// flagged archive for the bundle. `targetVersion`/`targetBuild`
/// are the source-DECLARED version/build; the manager reads the
/// IPA's actual internal bundle/version/build from the archive
/// and records those as the attribution target on both the
/// handoff and the backup, so release/delete require an exact
/// installed-marker match even when the declared tag differs
/// (#32). Declared version/build + `sourceKey` + `assetKey`
/// (canonical download URL of the exact asset) ride separately
/// for release-alias recording only. An unreadable IPA records
/// no actual target and fails closed (no auto-delete/release).
/// The record is persisted synchronously before returning, so
/// triggering the install right after cannot outrun it; a
/// second handoff for the same path merges into an unfinished
/// first one instead of destroying its attribution.
- (void)beginInstallHandoffForPath:(NSString *)path
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                     targetVersion:(nullable NSString *)targetVersion
                       targetBuild:(nullable NSString *)targetBuild
                        backupPath:(nullable NSString *)backupPath
                 backupDesignation:(nullable NSString *)backupDesignation;
- (void)beginInstallHandoffForPath:(NSString *)path
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                     targetVersion:(nullable NSString *)targetVersion
                       targetBuild:(nullable NSString *)targetBuild
                         sourceKey:(nullable NSString *)sourceKey
                        backupPath:(nullable NSString *)backupPath
                 backupDesignation:(nullable NSString *)backupDesignation;
- (void)beginInstallHandoffForPath:(NSString *)path
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                     targetVersion:(nullable NSString *)targetVersion
                       targetBuild:(nullable NSString *)targetBuild
                         sourceKey:(nullable NSString *)sourceKey
                          assetKey:(nullable NSString *)assetKey
                        backupPath:(nullable NSString *)backupPath
                 backupDesignation:(nullable NSString *)backupDesignation;
/// Async handoff: same record, completion (main queue)
/// after it is persisted. Callers that trigger the install
/// must do so from completion, never before it.
- (void)beginInstallHandoffForPath:(NSString *)path
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                     targetVersion:(nullable NSString *)targetVersion
                       targetBuild:(nullable NSString *)targetBuild
                         sourceKey:(nullable NSString *)sourceKey
                          assetKey:(nullable NSString *)assetKey
                        backupPath:(nullable NSString *)backupPath
                 backupDesignation:(nullable NSString *)backupDesignation
                        completion:(nullable void (^)(void))completion;
/// Reconcile pending handoffs against LiveContainer's installed-app metadata.
/// Safe to call repeatedly; runs off the main thread.
- (void)reconcileInstallHandoffs;
/// Foreground return: renew in-flight exemptions so a
/// suspension longer than their window cannot let the
/// foreground prune delete an IPA whose confirm/pending
/// registration is still queued on the main queue. Call
/// before reconciling on foreground.
- (void)renewInFlightExemptionsForForeground;
/// Hold/release the download background task across post-download
/// work (verify, identity check, outcome gating) that outlives the
/// completion callback. Balanced pairs, main queue.
- (void)beginBackgroundWork;
- (void)endBackgroundWork;

@end

/// Archive prune / delete / storage cleanup, implemented in
/// LCUpdaterAppDownloadsPrune.m (structural batch 5 split).
/// Declared as a category so the primary @implementation
/// is not incomplete for methods it does not define.
@interface LCUpdaterAppDownloadManager (Prune)
/// Request-bound automatic cache preflight and verification. Missing or
/// mismatched provenance is a cache miss, never a destructive verification
/// failure.
- (void)lookupReusableArchiveForRequest:(LCUpdaterAppDownloadRequest *)request
                             completion:(void (^)(NSURL * _Nullable fileURL,
                                                  BOOL contentConflict,
                                                  NSError * _Nullable error))completion;
- (void)verifyArchiveForRequest:(LCUpdaterAppDownloadRequest *)request
                       filePath:(NSString *)filePath
                     completion:(void (^)(BOOL valid, BOOL provenanceMiss))completion;

/// Verify an archived file against the expected size (when known) and
/// SHA-256 (when the source declared one) before installing it (S1).
/// Runs off the main thread; completion runs on the main queue.
- (void)verifyArchivedFileAtPath:(NSString *)path
                    expectedSize:(nullable NSNumber *)expectedSize
                  expectedSHA256:(nullable NSString *)expectedSHA256
                      completion:(void (^)(BOOL valid))completion;

/// Delete one archived file (and its index entry). Completion runs on the
/// main queue with nil on success, or a localized LCUpdaterAppDownloadsDeleteErrorDomain
/// error explaining a protection window, missing file, busy file, permission
/// failure, or other filesystem error.
- (void)deleteArchivedIPA:(LCUpdaterArchivedIPA *)archived completion:(nullable void (^)(NSError * _Nullable error))completion;
/// Delete one archived file by path (and its index entry).
- (void)deleteArchivedFileAtPath:(NSString *)path completion:(nullable void (^)(NSError * _Nullable error))completion;
/// Delete every archived file, including designated pre-update
/// backups, except ones an active flow still needs (unconfirmed
/// install handoff, confirm card, pending outcome, in-flight
/// exemption, alias-pending handoff). Completion runs on the main queue with the deleted count
/// and localized messages for files that were skipped or failed.
- (void)clearAllArchivesWithCompletion:(nullable void (^)(NSUInteger deletedCount, NSArray<NSString *> *skippedMessages))completion;
/// Re-run pruning now (e.g. after the keep count changes).
- (void)pruneArchivesNow;
/// Pin/unpin an archive while its install confirm card is on
/// screen (or queued): keep-0 prune must not delete the IPA
/// before the user answers. Refcounted; pair every begin.
- (void)beginConfirmPresentingForArchiveAtPath:(nullable NSString *)path;
- (void)endConfirmPresentingForArchiveAtPath:(nullable NSString *)path;

/// Storage page (Settings > Data > Storage): every archived IPA as
/// a policy item with its current protection (pending install
/// handoff, designated pre-update backup, in-progress/paused
/// download of the same bundle ID + version). Runs on the manager
/// queue after reconciling handoffs; completion on the main queue.
- (void)storageArchiveItemsWithCompletion:(void (^)(NSArray<LCUpdaterStorageItem *> *items))completion;
/// Bulk-delete the archives at `paths` (a storage category clean).
/// Protection is re-evaluated on the manager queue at deletion
/// time, so an archive that became protected after the confirm
/// card was shown is kept and counted in `keptProtectedCount`,
/// never deleted. `freedBytes` sums only files actually deleted.
/// Completion runs on the main queue.
- (void)cleanStorageArchivesAtPaths:(NSArray<NSString *> *)paths
                         completion:(nullable void (^)(NSUInteger deletedCount,
                                                        int64_t freedBytes,
                                                        NSUInteger keptProtectedCount,
                                                        NSUInteger failedCount))completion;
/// Duplicate-IPAs clean: like above, but duplicate eligibility is
/// re-run on a fresh snapshot on the manager queue at deletion
/// time — a requested path that became the keeper, became
/// protected, or stopped being a proven duplicate (size/SHA) is
/// kept and counted in `keptProtectedCount`.
- (void)cleanStorageDuplicateArchivesAtPaths:(NSArray<NSString *> *)paths
                                  completion:(nullable void (^)(NSUInteger deletedCount,
                                                                 int64_t freedBytes,
                                                                 NSUInteger keptProtectedCount,
                                                                 NSUInteger failedCount))completion;
/// Cancel an in-flight duplicate clean's off-queue hashing:
/// the generation bump makes the hash loop abort between
/// files and its completion fire with nothing deleted.
/// Starting a new duplicate clean supersedes (cancels) the
/// previous one the same way.
- (void)cancelDuplicateStorageClean;
/// Other-caches clean on the manager queue: resume-data
/// protection is rechecked and the deletion performed in the same
/// queue turn, so a download paused after the snapshot cannot
/// lose its resume file between check and delete. Items carry
/// inode/mtime snapshots; changed files are kept. Roots may
/// include single-file roots.
- (void)cleanStorageOtherCacheItems:(NSArray<LCUpdaterStorageItem *> *)items
                              roots:(NSArray<NSString *> *)roots
                         completion:(nullable void (^)(NSUInteger deletedCount,
                                                        int64_t freedBytes,
                                                        NSUInteger keptProtectedCount,
                                                        NSUInteger failedCount))completion;
/// Resume-data directory (Caches/LCAppUpdaterResumeData) and the
/// file names still needed by tracked downloads or the persisted
/// resume map. Files in the directory outside that set are orphans
/// a storage clean may remove; the named ones are protected.
/// Completion runs on the main queue.
- (void)storageResumeDataWithCompletion:(void (^)(NSString *directory,
                                                   NSSet<NSString *> *protectedFileNames))completion;
@end

NS_ASSUME_NONNULL_END
