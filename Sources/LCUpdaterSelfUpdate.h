// LCAppUpdater — self-update of the host dylib from GitHub Releases.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterMachO.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterSelfUpdateRepoDefaultsKey; // LCAppUpdaterSelfUpdateRepo
FOUNDATION_EXPORT NSString * const LCUpdaterSelfUpdateDefaultRepo;     // RainHuih/LCAppUpdater
FOUNDATION_EXPORT NSString * const LCUpdaterSelfUpdateDidChangeNotification;

@interface LCUpdaterSelfUpdateInfo : NSObject
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *tagName;
@property (nonatomic, copy, nullable) NSString *notes;
@property (nonatomic, strong, nullable) NSURL *browserDownloadURL;
@property (nonatomic, strong, nullable) NSURL *apiAssetURL;
@property (nonatomic, strong, nullable) NSNumber *size;
@property (nonatomic, assign) BOOL isNewer;
@end

@interface LCUpdaterSelfUpdate : NSObject
+ (instancetype)sharedUpdater;

@property (atomic, strong, nullable, readonly) LCUpdaterSelfUpdateInfo *latestInfo;
@property (nonatomic, copy, readonly) NSString *installedVersion;
@property (nonatomic, copy) NSString *repositoryFullName;

- (nullable NSString *)installedDylibPath;

/// Raw download through the same session (token + redirect handling) used
/// for self-update. Completion runs on an arbitrary queue.
- (void)downloadDataFromURL:(NSURL *)url
                     accept:(nullable NSString *)accept
                 completion:(void (^)(NSData * _Nullable data, NSInteger status, NSError * _Nullable error))completion;

/// Fetch the latest Release of an arbitrary GitHub repo, preferring the
/// .dylib asset named `assetName` (or the first .dylib asset when nil).
/// isNewer is computed against `installedVersion`; an empty installed
/// version means "unknown — the latest Release is available".
- (void)fetchLatestReleaseForRepo:(NSString *)repo
                        assetName:(nullable NSString *)assetName
                 installedVersion:(nullable NSString *)installedVersion
                       completion:(void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;

/// Generalized single-file install: the caller downloads and validates the
/// bytes; this backs up, atomically replaces, signs with LC's certificate
/// and rolls back on signing failure — the same pipeline as self-update.
/// `versionLabel` is only used in the success message. `needsRestart` says
/// whether the tweak runs in LiveContainer itself (restart to take effect)
/// or only in guest apps (effective at the next guest launch).
- (void)installDylibData:(NSData *)data
           toDestination:(NSString *)destination
            versionLabel:(nullable NSString *)version
            needsRestart:(BOOL)needsRestart
              completion:(void (^)(BOOL success, NSString *message, BOOL needsRestart))completion;

- (void)checkForUpdateWithCompletion:(void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;
- (void)checkForUpdateForced:(BOOL)force
                  completion:(nullable void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;

- (void)installLatestWithProgress:(nullable void (^)(int64_t received, int64_t expected))progress
                       completion:(void (^)(BOOL success, NSString *message, BOOL needsRestart))completion;

- (BOOL)restartLiveContainer:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
