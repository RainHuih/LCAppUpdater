// LCAppUpdater — AppDownloads internal interface shared by
// LCUpdaterAppDownloads.m and LCUpdaterAppDownloadsPrune.m
// (structural batch 5 split; declarations only, no behavior).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterAppDownloads.h"
#import <UIKit/UIKit.h>
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterArchiveStore.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterRangeDownloadPolicy.h"
#import "LCUpdaterRollbackPolicy.h"
#import "LCUpdaterService.h"

NS_ASSUME_NONNULL_BEGIN

extern const NSTimeInterval LCUpdaterConfirmPinInterval;
extern const NSTimeInterval LCUpdaterAliasAttributionWindow;

NSString * _Nullable LCUpdaterEffectiveBundleForArchivedIPA(
    LCUpdaterArchivedIPA *item);
NSError *LCUpdaterDownloadErrorWithKey(NSString *messageKey,
                                       NSArray * _Nullable arguments);
NSString *LCUpdaterFormatRetryDate(NSDate * _Nullable date);
NSError *LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorCode code,
                                     NSString * _Nullable message,
                                     NSError * _Nullable underlying);
NSError *LCUpdaterProtectedArchiveError(NSDate * _Nullable expiry);
NSError *LCUpdaterArchiveRemovalError(NSError * _Nullable rawError);
NSString *LCUpdaterArchivePathKey(NSString * _Nullable path);
/// NFC + lowercase file-name identity key (route-A part2
/// M2): archiveIndexByFileName is keyed by this, and every
/// lookup/comparison of archive file names must use it.
NSString *LCUpdaterArchiveFileNameKey(NSString * _Nullable fileName);
NSArray<LCUpdaterInstalledAppMarker *> *LCUpdaterInstalledAppMarkers(
    NSSet<NSString *> * _Nullable wantedBundleIDs,
    NSDate * _Nullable modifiedAfter);


// Moved interfaces keep their original (unassumed) nullability.
@interface LCUpdaterInstallHandoff : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, strong) NSDate *handoffDate;
/// IPA actual internal version/build: the attribution target.
@property (nonatomic, copy, nullable) NSString *targetVersion;
@property (nonatomic, copy, nullable) NSString *targetBuild;
/// Source-declared version/build + source key: alias only.
@property (nonatomic, copy, nullable) NSString *declaredVersion;
@property (nonatomic, copy, nullable) NSString *declaredBuild;
@property (nonatomic, copy, nullable) NSString *sourceKey;
@property (nonatomic, copy, nullable) NSString *assetKey;
@property (nonatomic, assign) BOOL aliasRecorded;
@property (nonatomic, copy, nullable) NSString *backupFile;
@property (nonatomic, copy, nullable) NSString *backupDesignation;
@property (nonatomic, assign) BOOL completed;
/// Completed AND proven succeeded: only this may write
/// delete-pending when keep rises above 0. An unproven
/// finished install (signing failure) must not owe a delete.
@property (nonatomic, assign) BOOL completedProven;
/// Finished + proven succeeded but keep-0 auto-delete still
/// blocked by attribution ambiguity: retained for retry until
/// the blocker decays. Persisted (genuine bool only) so a
/// throttled marker scan or relaunch cannot drop the record
/// past its grace window before the retry is re-evaluated;
/// deletion itself always requires fresh marker eligibility.
@property (nonatomic, assign) BOOL ambiguousFinished;
/// A same-path reinstall is currently handed off. Merging a
/// completed/ambiguous-finished earlier record into it must
/// not make the file deletable while LiveContainer may
/// still be reading it for the new install; cleared when a
/// finished marker for this handoff is observed or the
/// prune-protection window ends. Persisted (genuine bool).
@property (nonatomic, assign) BOOL installInProgress;
/// In-memory retry gate for automatic deletion; not persisted.
@property (nonatomic, strong, nullable) NSDate *lastDeleteAttempt;
/// Failed keep-0 auto-delete attempts; persisted so the retry
/// bound survives relaunch instead of resetting forever.
@property (nonatomic, assign) NSUInteger deleteAttempts;
/// Fingerprint of the handed-off file (inode/mtime/size): an
/// externally replaced file at the same path must not inherit
/// this handoff's auto-delete.
@property (nonatomic, copy, nullable) NSDictionary *fileFingerprint;
- (NSDate *)protectionExpiry;
- (NSDictionary *)dictionaryValue;
@end

@interface LCUpdaterRangeTaskContext : NSObject
@property (nonatomic, strong) LCUpdaterAppDownload *download;
/// YES for the 1-byte probe, NO for a chunk.
@property (nonatomic, assign) BOOL isProbe;
@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, strong, nullable) LCUpdaterRangeChunk *chunk;
@property (nonatomic, assign) NSUInteger chunkIndex;
@property (nonatomic, assign) NSUInteger attempts;
@property (nonatomic, assign) int64_t receivedInAttempt;
@property (nonatomic, assign) NSInteger statusCode;
@property (nonatomic, assign) BOOL responseValid;
@property (nonatomic, assign) BOOL overflow;
/// Set synchronously on the write queue when a chunk write
/// fails (atomic: read on the manager queue after draining
/// writes). The async finishError hop alone raced task
/// completion, which could mark the chunk complete first.
@property (atomic, assign) BOOL writeFailed;
/// Probe outcome, recorded at response time.
@property (nonatomic, assign) LCUpdaterRangeProbeDecision probeDecision;
@property (nonatomic, assign) int64_t probeTotalBytes;
@property (nonatomic, copy, nullable) NSString *probeETag;
@property (nonatomic, copy, nullable) NSString *probeLastModified;
/// Final URL after redirects (e.g. signed asset URL): chunks go
/// straight there instead of re-hitting the redirector/API per
/// chunk. Never persisted (may carry a signature).
@property (nonatomic, strong, nullable) NSURL *probeFinalURL;
@end

/// Read-only view of the class-extension state in
/// LCUpdaterAppDownloads.m that the Prune category reads.
/// Readwrite redeclaration stays in that extension, which
/// also drives ivar synthesis.
@interface LCUpdaterAppDownload (PruneInternal)
@property (nonatomic, copy, readonly, nullable) NSString *resumeFileName;
@property (nonatomic, copy, readonly, nullable) NSString *verifiedArchivePath;
@property (nonatomic, copy, readonly, nullable) NSString *stagedPath;
@property (nonatomic, assign, readonly) BOOL verifying;
@property (nonatomic, assign, readonly) BOOL pausing;
@property (nonatomic, assign, readonly) BOOL pauseRequested;
@property (nonatomic, assign, readonly) BOOL cancelRequested;
@end

@interface LCUpdaterAppDownloadManager () <NSURLSessionDownloadDelegate, NSURLSessionDataDelegate>
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) dispatch_queue_t queue;
/// Serial queue for multi-thread chunk file writes only, so
/// seek+write never occupies the manager queue (state, prune,
/// SHA) and vice versa. Drained before any handle close /
/// chunk-completion handling on the manager queue.
@property (nonatomic, strong) dispatch_queue_t writeQueue;
/// Guards the cached snapshots below (read on main, written
/// on the manager queue). Held only for pointer/flag swaps.
@property (nonatomic, strong) NSLock *cacheLock;
@property (nonatomic, strong, nullable) NSArray<LCUpdaterAppDownload *> *cachedDownloads;
@property (nonatomic, assign) BOOL cachedDownloadsKnown;
@property (nonatomic, assign) NSUInteger cachedActiveDownloadCount;
@property (nonatomic, strong, nullable) NSArray<LCUpdaterArchivedIPA *> *cachedArchivedIPAs;
@property (nonatomic, assign) int64_t cachedArchivedBytes;
@property (nonatomic, strong, nullable) NSDate *archiveCacheDate;
@property (nonatomic, assign) BOOL archiveCacheStale;
@property (nonatomic, assign) BOOL archiveRefreshInFlight;
@property (nonatomic, assign) NSUInteger archiveCacheGeneration;
@property (nonatomic, assign) BOOL archiveRefreshNotifyPending;
/// Completions waiting for a fresh archive scan
/// (cacheLock-guarded): a refresh requested while one is
/// in flight must not answer with the stale cache.
@property (nonatomic, strong, nullable) NSMutableArray<void (^)(NSArray<LCUpdaterArchivedIPA *> *)> *archiveRefreshPendingCompletions;
@property (nonatomic, copy, nullable) NSString *archiveCacheSignature;
@property (nonatomic, strong, nullable) NSDate *lastProgressPostDate;
@property (nonatomic, assign) BOOL progressPostScheduled;
@property (nonatomic, assign) BOOL backgroundTaskSyncScheduled;
@property (nonatomic, assign) BOOL backgroundTaskSyncAgain;
@property (nonatomic, assign) int64_t pendingMultiWriteBytes;
/// Chunk bytes delivered by the session delegate but not
/// yet consumed by the manager queue (cacheLock-guarded).
/// The delegate adds synchronously before dispatching and
/// the queue block subtracts when it runs, so a blocked
/// manager queue cannot accumulate unbounded NSData.
@property (nonatomic, assign) int64_t queuedMultiDataBytes;
/// taskIdentifier -> declared size for live single-
/// connection tasks (cacheLock-guarded), so the delegate
/// can enforce overshoot/ceiling synchronously without
/// touching the queue-owned _byTask map.
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NSNumber *> *singleTaskDeclaredBytes;
@property (nonatomic, assign) BOOL reconcileTickQueued;
@property (nonatomic, assign) BOOL reconcileQueued;
/// Tracked downloads, newest first.
@property (nonatomic, strong) NSMutableArray<LCUpdaterAppDownload *> *downloads;
/// Remote URL string -> download in flight.
@property (nonatomic, strong) NSMutableDictionary<NSString *, LCUpdaterAppDownload *> *byURL;
/// Live task -> download.
@property (nonatomic, strong) NSMutableDictionary<NSURLSessionDownloadTask *, LCUpdaterAppDownload *> *byTask;
/// Live probe/chunk data task -> its context.
@property (nonatomic, strong) NSMutableDictionary<NSURLSessionDataTask *, LCUpdaterRangeTaskContext *> *byDataTask;
/// Remote URL string -> waiters attached while in flight.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray<void (^)(LCUpdaterAppDownload *, NSURL * _Nullable, NSError * _Nullable)> *> *waitersByURL;
/// standardized path -> install handoff state (queue-only).
@property (nonatomic, strong) NSMutableDictionary<NSString *, LCUpdaterInstallHandoff *> *handoffs;
/// standardized path -> confirm-card pin count (cacheLock-guarded),
/// with a backstop expiry per path so a leaked pin cannot
/// exempt an archive forever.
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *confirmPresentingCounts;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *confirmPresentingExpiries;
/// standardized path -> in-flight exemption expiry (queue-only).
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *inFlightExemptionExpiries;
/// standardized path -> failed prune delete attempts / next
/// retry date (queue-only, backoff via reconcile timer).
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *pruneRetryAttempts;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *pruneRetryNextDates;
/// Exemption expiries (path|epoch) a reconcile/prune round has
/// already acted on (queue-only): an expired pending-outcome
/// record or retained handoff stays visible after its expiry,
/// and without this every timer tick would re-prune forever.
@property (nonatomic, strong) NSMutableSet<NSString *> *handledExemptionExpiries;
/// Timestamp of the last installed-app metadata scan (queue-only).
@property (nonatomic, strong, nullable) NSDate *lastMarkerScanDate;
/// Main-thread timer while any handoff is pending or awaiting retry.
@property (nonatomic, strong, nullable) NSTimer *reconcileTimer;
/// Interval the next reconcile timer should use (queue-written,
/// main-read via sync): fast while an install normally finishes,
/// slow while only a handed-off backup or an unhanded
/// designation remains, so a flagged backup keeps the timer
/// alive without a 1-second archive scan for hours.
@property (nonatomic, assign) NSTimeInterval desiredReconcileInterval;
@property (nonatomic, strong) LCUpdaterArchiveStore *archiveStore;
/// Background task held while any download is actively
/// downloading, so backgrounding LiveContainer does not
/// suspend a background download mid-flight (system grants
/// a bounded window; expiry just ends the task).
@property (nonatomic, assign) UIBackgroundTaskIdentifier downloadBackgroundTask;
@property (nonatomic, assign) BOOL downloadBackgroundTaskHeld;
/// Completion deliveries in flight (main queue): the background
/// task must outlive the waiter callbacks, not just the transfer
/// — verify/notify/confirm all chain from them, and ending the
/// task when the state flips to finished let suspension kill
/// that chain before it ran.
@property (nonatomic, assign) NSUInteger pendingCompletionDeliveries;
/// Duplicate-clean generation (queue-written, hash-loop-read):
/// bump cancels/supersedes the in-flight duplicate clean.
@property (nonatomic, assign) NSUInteger duplicateCleanGeneration;
- (void)noteSingleTask:(NSURLSessionDownloadTask *)task
         declaredBytes:(int64_t)declaredBytes;
- (void)forgetSingleTask:(nullable NSURLSessionDownloadTask *)task;
- (nullable LCUpdaterArchiveIdentity *)identityForRequest:(LCUpdaterAppDownloadRequest *)request;
- (nullable LCUpdaterArchiveIdentity *)identityForDownload:(LCUpdaterAppDownload *)download;
- (nullable NSString *)provenanceKeyForIdentity:(nullable LCUpdaterArchiveIdentity *)identity;
- (void)stampAliasMetadataOnIdentity:(nullable LCUpdaterArchiveIdentity *)identity
                           sourceKey:(nullable NSString *)sourceKey
                      archiveVersion:(nullable NSString *)archiveVersion;
- (BOOL)reconcileInstallHandoffsOnQueueForce:(BOOL)force;
- (NSTimeInterval)markerScanIntervalForYoungestAge:(NSTimeInterval)youngestAge;
- (void)persistHandoffsOnQueue;
- (void)restoreInstallHandoffsOnQueue;
- (void)syncReconcileTimerForPending:(BOOL)pending;
- (NSArray<LCUpdaterArchivedIPA *> *)scanArchivedIPAs;
- (void)postChangeNotification;
- (NSString *)resumeDataDirectory;
- (NSDictionary<NSString *, NSDictionary *> *)archiveIndexByFileName;
- (BOOL)commitDestinationProtectedAtPath:(NSString *)destinationPath;
- (void)removeArchiveIndexForFileName:(NSString *)fileName;
- (void)removeArchiveIndexForFileNames:(NSSet<NSString *> *)fileNames;
- (BOOL)writeBackupDesignations:
            (NSArray<LCUpdaterBackupDesignation *> *)designations
                    forFileName:(NSString *)fileName;
- (void)setBackupDeletePending:(BOOL)pending
                   forFileName:(NSString *)fileName;
- (BOOL)handoffBlocksBackupDeleteAtPath:(NSString *)path
                                    now:(NSDate *)now;
- (BOOL)handoffBlocksBackupDeleteAtPath:(NSString *)path
                                    now:(NSDate *)now
                          finishedPaths:(nullable NSSet<NSString *> *)finishedPaths;
- (BOOL)reevaluateBackupRetentionForFileName:(NSString *)fileName
                                        path:(NSString *)path;
- (void)stampArchiveFingerprintForFileName:(NSString *)fileName
                                      path:(NSString *)path;
- (void)sweepArchiveIndexFingerprintsOnQueue;
- (void)noteInFlightExemptionForPath:(nullable NSString *)path;
- (void)removeInFlightExemptionForPath:(nullable NSString *)path;
- (void)persistInFlightExemptionsOnQueue;
- (void)restoreInFlightExemptionsOnQueue;
- (NSDictionary<NSString *, NSNumber *> *)pendingOutcomePathDatesAtDate:(NSDate *)now;
- (NSDictionary<NSString *, NSNumber *> *)pendingOutcomeArchivePathDatesAtDate:(NSDate *)now;
- (NSDictionary<NSString *, NSNumber *> *)pendingOutcomeBackupPathDatesAtDate:(NSDate *)now;
/// Queue-only unified exemption map (standardized path ->
/// LCUpdaterArchiveExemptionReason mask) every deleter reads:
/// prune and backup auto-delete honor every bit; explicit
/// Clear All / Storage Clean Selected honor every bit except
/// Backup. `finishedPaths` (marker-proven finished
/// handoffs, when the caller scanned markers) ends handoff and
/// alias-pending exemption at once; nil fails closed.
/// `nextExpiry` is the earliest future exemption expiry (the
/// reconcile timer wakes then); `expiredExemption` is YES once
/// per expiry that has passed unhandled, so that round prunes.
- (NSDictionary<NSString *, NSNumber *> *)
    exemptArchivePathsAtDate:(NSDate *)now
               finishedPaths:(nullable NSSet<NSString *> *)finishedPaths
                  nextExpiry:(NSDate * _Nullable * _Nullable)nextExpiry
            expiredExemption:(nullable BOOL *)expiredExemption;
- (NSDictionary<NSString *, NSNumber *> *)
    exemptArchivePathsAtDate:(NSDate *)now;
- (nullable NSDate *)nextExemptionExpiryAtDate:(NSDate *)now;
/// Queue-only: alias recording still owed for this handoff
/// (narrow predicate; finished/completed does not end the
/// record's retention, only its file exemption).
- (BOOL)aliasRecordPendingForHandoff:(LCUpdaterInstallHandoff *)handoff
                               atDate:(NSDate *)now;
/// Queue-only: path keys whose pending backup designation a
/// newer handed-off backup in the same effective-bundle group
/// supersedes beyond the keep count (see
/// LCUpdaterSupersededBackupDesignationPaths). Read-only: the
/// prune round clears the designations; the retention gate
/// only discounts their exemption so the round runs at all.
- (NSSet<NSString *> *)supersededBackupDesignationPathsForArchives:
        (NSArray<LCUpdaterArchivedIPA *> *)archives
        keep:(NSUInteger)keep
        exceptPath:(nullable NSString *)exceptPath
        now:(NSDate *)now;
/// Queue-only: keep-count/cap plan over this scan deletes
/// something (exempt paths protected, superseded backup
/// designations discounted).
- (BOOL)overRetentionForArchives:(NSArray<LCUpdaterArchivedIPA *> *)archives
                          exempt:(NSDictionary<NSString *, NSNumber *> *)exempt
                            keep:(NSUInteger)keep;
/// Queue-only: seconds until the next exemption expiry or
/// prune-delete retry, INFINITY when neither is owed.
- (NSTimeInterval)secondsUntilNextExpiry:(nullable NSDate *)nextExpiry
                                     now:(NSDate *)now;
- (void)recordPruneDeleteFailureForPath:(NSString *)path
                                  error:(nullable NSError *)error;
- (BOOL)pruneRetryDueAtDate:(NSDate *)now;
- (BOOL)autoBindProvenSourceKey:(nullable NSString *)sourceKey
              installedBundle:(nullable NSString *)installedBundle
               declaredBundle:(nullable NSString *)declaredBundle
                      appName:(nullable NSString *)appName
                      boundAt:(NSTimeInterval)boundAt;
@end

/// Prune-category internals, implemented in
/// LCUpdaterAppDownloadsPrune.m. Category (not class
/// extension) declarations so the primary @implementation
/// in LCUpdaterAppDownloads.m is not incomplete for them.
@interface LCUpdaterAppDownloadManager (PruneInternal)
/// YES while a confirm card pin for pathKey is live.
/// Caller must hold cacheLock (see Prune implementation).
- (BOOL)confirmPinActiveForPathKeyLocked:(NSString *)pathKey;
- (void)pruneArchivesExceptPath:(nullable NSString *)exceptPath;
- (void)pruneArchivesExceptPath:(nullable NSString *)exceptPath
                     forceRetry:(BOOL)forceRetry
                scannedArchives:(nullable NSArray<LCUpdaterArchivedIPA *> *)scannedArchives;
- (void)cleanStorageArchivesAtPaths:(NSArray<NSString *> *)paths
                     duplicatesOnly:(BOOL)duplicatesOnly
                         completion:(nullable void (^)(NSUInteger, int64_t, NSUInteger, NSUInteger))completion;
- (NSSet<NSString *> *)protectedResumeFileNamesOnQueue;
- (NSArray<LCUpdaterStorageItem *> *)storageArchiveItemsOnQueue;
@end

NS_ASSUME_NONNULL_END
