// LCAppUpdater — installed apps, JSON / GitHub sources, and install trigger.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterService : NSObject
+ (instancetype)sharedService;

@property (atomic, strong, nullable, readonly) LCUpdaterSnapshot *latestSnapshot;

- (NSArray<LCInstalledApp *> *)scanInstalledApps;

- (NSArray<NSURL *> *)jsonSourceURLs;
- (nullable NSError *)addJSONSourceURLString:(NSString *)raw;
- (void)removeJSONSourceURL:(NSURL *)url;

- (NSArray<LCGitHubRepo *> *)gitHubRepos;
- (nullable NSError *)addGitHubRepoFromInput:(NSString *)input;
- (void)removeGitHubRepo:(LCGitHubRepo *)repo;
- (void)saveGitHubRepo:(LCGitHubRepo *)repo;

- (nullable NSString *)gitHubToken;
- (void)setGitHubToken:(nullable NSString *)token;

/// Auto-detect: GitHub repo URL / `owner/repo` → GitHub source; otherwise JSON.
- (nullable NSError *)addSourceFromInput:(NSString *)input;

- (void)refreshAllWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion;

/// Dismiss-aware install is handled by the UI. This posts
/// `InstallAppNotification` and/or opens `livecontainer://install?url=…`.
- (void)triggerInstallOfURL:(NSURL *)downloadURL preferURLScheme:(BOOL)preferURLScheme;

+ (BOOL)inputLooksLikeGitHubRepo:(NSString *)input;
@end

NS_ASSUME_NONNULL_END
