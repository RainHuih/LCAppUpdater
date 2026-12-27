// LCAppUpdater — self-update of the host dylib from GitHub Releases.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterMachO.h"
#import "LCUpdaterRepoImportPolicy.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterSelfUpdateDefaultRepo;     // RainHuih/LCAppUpdater
FOUNDATION_EXPORT NSString * const LCUpdaterSelfUpdateDidChangeNotification;
FOUNDATION_EXPORT NSString * const LCUpdaterBetaChannelDefaultsKey; // LCAppUpdaterBetaChannel
FOUNDATION_EXPORT NSString * const LCUpdaterDevChannelDefaultsKey; // LCAppUpdaterDevChannel

/// Opt-in beta channel (Settings): self-update checks also consider
/// prerelease builds (vX.Y.Z-beta.N). Default off; formal releases
/// always win over their betas by version order.
BOOL LCUpdaterBetaChannelEnabled(void);
BOOL LCUpdaterDevChannelEnabled(void);
/// 0 stable, 1 beta, 2 dev (private repo, token required).
NSInteger LCUpdaterSelfUpdateChannel(void);

@interface LCUpdaterSelfUpdateInfo : NSObject
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy) NSString *tagName;
@property (nonatomic, copy, nullable) NSString *notes;
@property (nonatomic, strong, nullable) NSURL *browserDownloadURL;
@property (nonatomic, strong, nullable) NSURL *apiAssetURL;
@property (nonatomic, strong, nullable) NSNumber *size;
@property (nonatomic, assign) BOOL isNewer;
/// YES when the offered build is a prerelease (beta channel).
@property (nonatomic, assign) BOOL isPrerelease;
/// SHA-256 of the chosen asset, from the release asset's `digest`
/// ("sha256:<hex>") when GitHub provides it; nil otherwise. The Tweaks
/// check uses it to tell a re-tagged identical asset from a real update
/// (1.5.11, multi-tweak repos share one tag).
@property (nonatomic, copy, nullable) NSString *assetSHA256;
@end

@interface LCUpdaterSelfUpdate : NSObject
+ (instancetype)sharedUpdater;

@property (atomic, strong, nullable, readonly) LCUpdaterSelfUpdateInfo *latestInfo;
/// Advisory check state for notification coalescing: a check is in
/// flight, and whether the last finished check succeeded (NO before
/// the first check and after a failure, so an empty update set is
/// not mistaken for an authoritative "nothing pending").
@property (nonatomic, readonly) BOOL updateCheckInFlight;
@property (nonatomic, readonly) BOOL lastUpdateCheckSucceeded;
@property (nonatomic, copy, readonly) NSString *installedVersion;
/// Fixed self-update repository (RainHuih/LCAppUpdater); not configurable.
@property (nonatomic, copy, readonly) NSString *repositoryFullName;

- (nullable NSString *)installedDylibPath;

/// 1.5.16: GitHub rate-limit backoff (Livebox idea). When the API answers
/// 429 — or a 403 that says "rate limit" — further GitHub checks are
/// skipped for 15 minutes instead of hammering the API on every refresh.
/// The deadline is persisted, so a relaunch does not reset it.
+ (BOOL)isGitHubRateLimited;
+ (nullable NSDate *)gitHubRateLimitedUntil;
+ (void)noteGitHubRateLimited;
/// Message for a skipped check, with the remaining minutes.
+ (NSString *)gitHubRateLimitMessage;
/// Structured form of the same message: re-renders after a UI
/// language switch when stored as a source/download error.
+ (NSError *)gitHubRateLimitError;
/// YES when a GitHub API response says "rate limit": a Retry-After header,
/// or "rate limit" in the API's error message (parsed from the raw body).
/// A bare 403 does not count. Shared with the source list, which used to
/// check the header only and missed GitHub's main unauthenticated limit.
+ (BOOL)responseIndicatesGitHubRateLimit:(NSHTTPURLResponse *)response data:(nullable NSData *)data;

/// Raw tweak-asset download with the same token + redirect handling
/// as self-update, size-capped while streaming (272 MB ceiling).
/// Completion runs on an arbitrary queue.
- (void)downloadDataFromURL:(NSURL *)url
                     accept:(nullable NSString *)accept
                 completion:(void (^)(NSData * _Nullable data, NSInteger status, NSError * _Nullable error))completion;

/// HEAD request through the same session: returns the response headers
/// without downloading the body. The tweak direct/.deb check uses it to
/// skip a full download when the file has not changed. Completion runs on
/// an arbitrary queue.
- (void)headRequestForURL:(NSURL *)url
               completion:(void (^)(NSHTTPURLResponse * _Nullable response, NSError * _Nullable error))completion;

/// Find the newest applicable Release for one tweak asset in an
/// arbitrary GitHub repo. The asset is resolved by exact
/// `assetName`, then by the tweak's own `preferredAssetName`,
/// then by a single distinct .dylib in the scanned history. An
/// explicit `.deb` assetName selects that .deb instead (exact
/// name only, no fallback); a nil/.dylib assetName keeps the
/// .dylib resolution exactly as before. Stable Releases win
/// over pre-releases; a
/// pre-release is used only when no stable Release contains the asset.
/// The release history is scanned newest-first, up to 500 entries.
/// Successful pages are reused for up to 60 seconds and concurrent page
/// requests for the same repository/token are coalesced.
/// isNewer is computed against `installedVersion`; an empty installed
/// version means "unknown — the selected Release is available".
/// Completion runs on the main queue.
- (void)fetchLatestReleaseForRepo:(NSString *)repo
                        assetName:(nullable NSString *)assetName
               preferredAssetName:(nullable NSString *)preferredAssetName
                 installedVersion:(nullable NSString *)installedVersion
                       completion:(void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;

/// Unique tweak asset names (.dylib and .deb) across the shared
/// detection window (newest 100 Releases, early stop once both
/// kinds are seen — the same window Add Source scans), plus the
/// repo's asset classification
/// (.ipa and/or tweak) from the same scan — the unified GitHub
/// import entry (Issue #30) routes on the classification and
/// picks from the names, with no second fetch. An empty array
/// means no tweak asset was found. Completion runs on the main
/// queue.
- (void)fetchTweakAssetNamesForRepo:(NSString *)repo
                         completion:(void (^)(NSArray<NSString *> * _Nullable names,
                                              LCUpdaterRepoAssetOptions assets,
                                              NSError * _Nullable error))completion;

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

/// Completion runs on the main queue (also for throttled/cached
/// and rate-limited outcomes).
- (void)checkForUpdateForced:(BOOL)force
                  completion:(nullable void (^)(LCUpdaterSelfUpdateInfo * _Nullable info, NSError * _Nullable error))completion;


/// Install exactly this captured offer (the one shown to the user),
/// without re-reading latestInfo, which a background check may have
/// replaced while the confirm sheet was up. Progress and
/// completion run on the main queue.
- (void)installInfo:(LCUpdaterSelfUpdateInfo *)info
           progress:(nullable void (^)(int64_t received, int64_t expected))progress
         completion:(void (^)(BOOL success, NSString *message, BOOL needsRestart))completion;
/// Reinstall variant: also installs an offer whose version
/// equals the installed build (never an older one).
- (void)installInfo:(LCUpdaterSelfUpdateInfo *)info
          reinstall:(BOOL)reinstall
           progress:(nullable void (^)(int64_t received, int64_t expected))progress
         completion:(void (^)(BOOL success, NSString *message, BOOL needsRestart))completion;

- (BOOL)restartLiveContainer:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
