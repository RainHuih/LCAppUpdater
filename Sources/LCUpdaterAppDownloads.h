// LCAppUpdater — IPA download management for installed apps
// (1.5.17, Livebox idea).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterAppDownloadsDidChangeNotification;
/// UserDefaults key for the per-app archive keep count (NSNumber, 1-3,
/// default 2). Included in the config-backup whitelist.
FOUNDATION_EXPORT NSString * const LCUpdaterAppArchiveKeepCountDefaultsKey;
/// UserDefaults key for the pause/resume map: remote URL string ->
/// @{file, appName, version, bundleIdentifier, size, sha256}.
FOUNDATION_EXPORT NSString * const LCUpdaterAppDownloadResumeMapDefaultsKey;
/// UserDefaults key for the archive index: array of
/// @{file, bundleIdentifier}. The directory scan is authoritative; the
/// index only fills in bundle IDs the file name cannot carry.
FOUNDATION_EXPORT NSString * const LCUpdaterAppDownloadedIPAsDefaultsKey;

/// Effective per-app archive keep count (1-3; a missing or out-of-range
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
@property (nonatomic, strong, nullable) NSDate *modifiedDate;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@end

/// One download (in progress, paused, failed, or finished).
@interface LCUpdaterAppDownload : NSObject
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, strong) NSURL *remoteURL;
@property (nonatomic, strong, nullable) NSNumber *expectedSize;
@property (nonatomic, copy, nullable) NSString *expectedSHA256;
@property (nonatomic, assign) LCUpdaterAppDownloadState state;
@property (nonatomic, assign) int64_t receivedBytes;
@property (nonatomic, assign) int64_t expectedBytes;
@property (nonatomic, copy, nullable) NSString *errorMessage;
@property (nonatomic, strong, nullable) NSURL *archivedFileURL; // set when finished
@property (nonatomic, assign, readonly) BOOL canResume;
@property (nonatomic, assign, readonly) double progress; // 0..1, -1 when unknown
@end

/// One item of a serial batch download (Update All phase 1).
@interface LCUpdaterAppDownloadRequest : NSObject
@property (nonatomic, copy) NSString *appName;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, strong) NSURL *remoteURL;
@property (nonatomic, strong, nullable) NSNumber *expectedSize;
@property (nonatomic, copy, nullable) NSString *expectedSHA256;
+ (instancetype)requestWithAppName:(NSString *)appName
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                           version:(NSString *)version
                         remoteURL:(NSURL *)remoteURL
                      expectedSize:(nullable NSNumber *)expectedSize
                    expectedSHA256:(nullable NSString *)expectedSHA256;
@end

@interface LCUpdaterAppDownloadManager : NSObject
+ (instancetype)sharedManager;

/// Archive directory: Documents/LCAppUpdaterDownloads (sibling of the
/// Tweaks root, visible in Files). Created on demand.
- (NSString *)archiveDirectory;
/// Archive file name for an app + version: sanitized, always .ipa.
+ (NSString *)archiveFileNameForAppName:(NSString *)appName version:(NSString *)version;
/// The archived file for this exact app + version, or nil.
- (nullable NSURL *)archivedFileURLForAppName:(NSString *)appName version:(NSString *)version;
/// All archived IPAs, newest first. Reads the directory, so it never
/// goes stale; the bundle-ID index only fills in metadata.
- (NSArray<LCUpdaterArchivedIPA *> *)archivedIPAs;
/// Total archived size in bytes.
- (int64_t)totalArchivedBytes;

/// All downloads the manager knows about (in progress, paused, failed),
/// newest first. Finished downloads leave this list — they are archives
/// by then.
- (NSArray<LCUpdaterAppDownload *> *)allDownloads;

/// Start (or resume) a download. The returned object is tracked until it
/// finishes, fails, or is cancelled; completion runs on the main queue.
/// If the exact version is already archived, completion is called at
/// once with the archived file and no network. A second call for the
/// same URL while one is in flight attaches to the running download.
- (LCUpdaterAppDownload *)downloadApp:(LCUpdaterAppDownloadRequest *)request
                           completion:(void (^)(LCUpdaterAppDownload *download, NSURL * _Nullable archivedFileURL, NSError * _Nullable error))completion;
- (void)pauseDownload:(LCUpdaterAppDownload *)download;
- (void)resumeDownload:(LCUpdaterAppDownload *)download;
- (void)cancelDownload:(LCUpdaterAppDownload *)download;
/// Retry a failed download from the start.
- (void)retryDownload:(LCUpdaterAppDownload *)download;

/// Serial batch: downloads one item at a time; a single failure is
/// skipped and collected, never stalls the queue. Completion runs on
/// the main queue with the finished downloads (in request order) and
/// the failed requests + errors (@{request, error}).
- (void)downloadBatch:(NSArray<LCUpdaterAppDownloadRequest *> *)requests
           completion:(void (^)(NSArray<LCUpdaterAppDownload *> *finished, NSArray<NSDictionary *> *failures))completion;
- (BOOL)isBatchDownloading;

/// Delete one archived file (and its index entry).
- (void)deleteArchivedIPA:(LCUpdaterArchivedIPA *)archived completion:(nullable void (^)(BOOL success))completion;
/// Delete every archived file. Protected paths (an install handoff is
/// using them) are skipped. Completion runs on the main queue.
- (void)clearAllArchivesWithCompletion:(nullable void (^)(NSUInteger deletedCount))completion;
/// Re-run pruning now (e.g. after the keep count changes).
- (void)pruneArchivesNow;
/// Protect a path from pruning (an install handoff is using it).
/// Protection expires after 30 minutes.
- (void)protectPathFromPruning:(NSString *)path;
@end

NS_ASSUME_NONNULL_END
