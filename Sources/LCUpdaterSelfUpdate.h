// LCAppUpdater — self-update of the host dylib from GitHub Releases.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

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

- (void)checkForUpdateWithCompletion:(void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;
- (void)checkForUpdateForced:(BOOL)force
                  completion:(nullable void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;

- (void)installLatestWithProgress:(nullable void (^)(int64_t received, int64_t expected))progress
                       completion:(void (^)(BOOL success, NSString *message, BOOL needsRestart))completion;

- (BOOL)restartLiveContainer:(NSError * _Nullable * _Nullable)error;
@end

/// YES when `data` looks like a non-empty Mach-O / fat binary, not HTML/JSON.
BOOL LCUpdaterDataIsMachODylib(NSData *data);

NS_ASSUME_NONNULL_END
