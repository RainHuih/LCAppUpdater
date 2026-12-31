// LCAppUpdater — data models and defensive parsing helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCUpdaterSafeValuePolicy.h"
#import "LCUpdaterTargetPolicy.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterVersion;
FOUNDATION_EXPORT NSString * const LCUpdaterJSONSourceDefaultsKey;   // LCAltStoreSourceURLs
FOUNDATION_EXPORT NSString * const LCUpdaterGitHubReposDefaultsKey;  // LCAppUpdaterGitHubRepos
FOUNDATION_EXPORT NSString * const LCUpdaterAppBindingsDefaultsKey;  // LCAppUpdaterAppBindings
FOUNDATION_EXPORT NSString * const LCUpdaterIgnoredAppsDefaultsKey; // LCAppUpdaterIgnoredApps
FOUNDATION_EXPORT NSString * const LCUpdaterFollowedAppsDefaultsKey; // LCAppUpdaterFollowedApps
FOUNDATION_EXPORT NSString * const LCUpdaterFollowBaselinesDefaultsKey; // LCAppUpdaterFollowedAppBaselines
FOUNDATION_EXPORT NSString * const LCUpdaterFollowBaselineSeedPendingDefaultsKey; // LCAppUpdaterFollowBaselineSeedPending (transient, not backed up)
FOUNDATION_EXPORT NSString * const LCUpdaterLegacyIgnoredVersionsDefaultsKey; // LCAppUpdaterIgnoredVersions (pre per-app ignore, migrated on read)
FOUNDATION_EXPORT NSString * const LCUpdaterGitHubTokenDefaultsKey;  // LCAppUpdaterGitHubToken
FOUNDATION_EXPORT NSString * const LCUpdaterGitHubAccountDefaultsKey;  // LCAppUpdaterGitHubAccount (1.5.9: optional display name for the token owner)
FOUNDATION_EXPORT NSString * const LCUpdaterInstallNotificationName; // InstallAppNotification
FOUNDATION_EXPORT NSString * const LCUpdaterJSONCacheDirectoryName;  // AltStoreSourceCache

#ifdef __cplusplus
extern "C" {
#endif

NSString *LCSHA256Hex(NSString *string);
NSString *LCSHA256HexOfData(NSData *data);

/// Semantic-ish comparison: strips a leading "v", compares numeric components
/// (so 1.10.2 > 1.2.9), then an optional pre-release suffix (1.2.3-beta < 1.2.3),
/// then a build-number tie-breaker when provided.
NSComparisonResult LCCompareVersions(NSString * _Nullable a,
                                     NSString * _Nullable aBuild,
                                     NSString * _Nullable b,
                                     NSString * _Nullable bBuild);

/// YES when both sides parsed as numeric versions (not just "nightly" vs "3.8.0").

#ifdef __cplusplus
}
#endif

@interface LCInstalledApp : NSObject
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *version;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, copy) NSString *folderName;
@property (nonatomic, copy) NSString *bundlePath;
@property (nonatomic, copy, nullable) NSString *remark;
@property (nonatomic, assign) BOOL isShared;
@property (nonatomic, assign) BOOL isHidden;
@property (nonatomic, assign) BOOL isLocked;
/// Lazily decoded from iconFilePaths on first read and held
/// only by a shared cost/count-capped NSCache (plus whoever
/// retains the returned image): a scan of thousands of apps
/// must not decode and pin every icon. An explicitly set
/// icon is retained as before and wins over the paths.
@property (nonatomic, strong, nullable) UIImage *icon;
/// Existing icon files in preference order, resolved at scan
/// time without decoding. Setting replaces the lazy source.
@property (nonatomic, copy, nullable) NSArray<NSString *> *iconFilePaths;
/// Cheap presence check (explicit icon or a resolved path):
/// use this instead of `icon != nil` anywhere that iterates
/// many apps, or the check itself decodes every icon.
/// Optimistic before first decode: if every candidate file
/// turns out undecodable, hasIcon flips to NO after that
/// first `icon` read, so signatures including it can change
/// once. Setting `icon` to nil clears explicitly (no lazy
/// fallback) until iconFilePaths is set again.
@property (nonatomic, readonly) BOOL hasIcon;
- (NSString *)secondaryLabel; // bundle ID, folder, remark
@end

@interface LCSourceVersion : NSObject
/// Bundle version (`version`, matching CFBundleShortVersionString):
/// the identity for installed comparison, target ranking, ignore and
/// archive naming. Never replace it with `absoluteVersion` — sources
/// use that for a tweak version (Emnity 2.2.6 on Discord 177.1) or
/// version.build (Paperback 0.8.11.2 = 0.8.11 build 2), neither of
/// which an installed bundle ever reports as its version.
@property (nonatomic, copy) NSString *version;
/// Source `absoluteVersion`, when present: display text (and a
/// version-sort tiebreaker) only.
@property (nonatomic, copy, nullable) NSString *absoluteVersion;
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, strong, nullable) NSDate *releaseDate;
@property (nonatomic, copy, nullable) NSString *localizedDescription;
@property (nonatomic, strong, nullable) NSURL *downloadURL;
/// GitHub API release-asset endpoint for this version's asset
/// (GitHub sources only, validated against the repo). Fetch
/// target when a token is saved: a private repo's
/// browser_download_url 404s without one, while this endpoint
/// serves the bytes with Authorization + octet-stream Accept.
/// downloadURL stays the identity/display URL either way.
@property (nonatomic, strong, nullable) NSURL *apiAssetURL;
/// YES when the source declared a download target that the archive policy
/// rejected. The rejected URL is never displayed or copied; this preserves
/// the distinction between an unavailable download and a missing link.
@property (nonatomic, assign) BOOL downloadRejected;
/// Canonical declared `size`: the download's expected size.
@property (nonatomic, strong, nullable) NSNumber *size;
/// Display-only declared size (alternate `fileSize` /
/// `downloadSize` spellings, or an app-level size beside
/// `versions`): labels the version, never verifies a download.
@property (nonatomic, strong, nullable) NSNumber *displaySize;
/// SHA-256 of the asset (1.5.17): GitHub Release assets carry it in
/// `digest` ("sha256:<hex>"); JSON sources do not provide one, so this
/// stays nil there and the download is verified by size only.
@property (nonatomic, copy, nullable) NSString *assetSHA256;
@property (nonatomic, copy, nullable) NSString *sourceName;
@property (nonatomic, copy, nullable) NSString *sourceKey;
@property (nonatomic, strong, nullable) NSURL *sourceURL;
/// Bundle ID the SOURCE declared for this listing (JSON
/// `bundleIdentifier`; a GitHub repo's configured bundle),
/// nil when the source declared none. Never the installed
/// app's bundle and never a name-based suggestion: archive
/// index / auto-binding decisions key on this, and stamping
/// the installed bundle here made a declared-nil source look
/// declared-correct, so no binding was created and a repack
/// fell back to "No matching source" (#32).
@property (nonatomic, copy, nullable) NSString *declaredBundleIdentifier;
@property (nonatomic, copy, nullable) NSString *assetName;
@property (nonatomic, assign) BOOL prerelease;
@property (nonatomic, assign) BOOL isGitHub;
- (NSString *)displayVersion;
@end

@interface LCSourceApp : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *developerName;
/// Short tagline from the source metadata (AltStore `subtitle`), when present.
@property (nonatomic, copy, nullable) NSString *subtitle;
/// Longer introduction from the source metadata (AltStore app-level
/// `localizedDescription`), when present. GitHub sources have none; their
/// release notes live on each version instead.
@property (nonatomic, copy, nullable) NSString *appDescription;
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, copy) NSArray<LCSourceVersion *> *versions; // newest first
@property (nonatomic, strong, nullable) LCSourceVersion *latestVersion;
@property (nonatomic, copy, nullable) NSString *sourceName;
@property (nonatomic, strong, nullable) NSURL *sourceURL;
@property (nonatomic, assign) BOOL isGitHub;
@property (nonatomic, copy, nullable) NSString *gitHubFullName;
/// Locked (paid) source app: `lock: 1` with an empty downloadURL
/// until the source is unlocked for this device's UDID. The UI
/// shows Unlock instead of Install while no download is available.
@property (nonatomic, assign) BOOL locked;
@property (nonatomic, strong, nullable) NSURL *unlockURL;
@property (nonatomic, strong, nullable) NSURL *payURL;
@end

@interface LCAppUpdateMatch : NSObject
@property (nonatomic, strong) LCInstalledApp *installed;
@property (nonatomic, strong) LCSourceApp *sourceApp;
@property (nonatomic, copy) NSArray<LCSourceVersion *> *allVersions;
/// Canonical aggregate decision consumed by Installed/Updates/Manage.
@property (nonatomic, strong, nullable) LCUpdaterTargetResolution *targetResolution;
@property (nonatomic, assign) BOOL hasUpdate;
/// YES when this match comes from a manual app binding
/// (LCAppUpdaterAppBindings) rather than a bundle-ID match.
@property (nonatomic, assign) BOOL bound;
/// YES when the user ignored updates for this app (per-app, any
/// version). Excluded from the badge/Updates filter and update
/// notifications until restored; still listed in All with an
/// Ignored badge.
@property (nonatomic, assign) BOOL ignored;
/// Real library source app carrying the lock when the aggregate
/// match has no downloadable version because a source is locked
/// (paid). The aggregate `sourceApp` is synthesized display
/// metadata; unlock must redeem against this app's exact source
/// URL / unlockURL, so it is preserved separately. nil when no
/// matched source is locked without a download.
@property (nonatomic, strong, nullable) LCSourceApp *lockedSourceApp;
@end

@interface LCSourceStatus : NSObject
@property (nonatomic, strong) NSURL *url;
@property (nonatomic, copy) NSString *name;
/// Source-level icon (AltStore top-level `iconURL`; GitHub:
/// owner avatar), for the Manage row tile. nil when the
/// source declares none — the row falls back to a letter
/// tile. Display only.
@property (nonatomic, strong, nullable) NSURL *iconURL;
@property (nonatomic, assign) NSUInteger appCount;
@property (nonatomic, copy) NSArray<LCSourceApp *> *apps;
@property (nonatomic, copy, nullable) NSString *errorMessage;
/// Structured form of errorMessage for re-rendering after a UI
/// language switch (errorMessage alone is frozen in the language
/// it was created in). `error` is the underlying failure when one
/// exists; `errorMessageKey` is the English localization key of a
/// literal message, a fallback when the error maps to nothing, or
/// a format key containing %@ for the mapped error text
/// (@"Using cache. %@"). Both nil with a message present means
/// unstructured text: relocalization replaces it with a generic
/// current-language message rather than showing stale language.
@property (nonatomic, strong, nullable) NSError *error;
@property (nonatomic, copy, nullable) NSString *errorMessageKey;
/// Arguments for errorMessageKey when it is a format key with its
/// own values (not the %@-for-error form): NSString / NSNumber /
/// NSError, re-rendered with the key after a language switch.
@property (nonatomic, copy, nullable) NSArray *errorMessageArguments;
@property (nonatomic, assign) BOOL usedCache;
/// YES only when this status's payload came from a successful
/// network fetch in this launch. Disk-cache reads (relaunch
/// snapshot, TTL cache) and error fallbacks serving cached
/// bytes are NO — `usedCache` alone cannot tell them apart,
/// because a plain disk-cache read sets it NO. A URLCache-
/// served response is likewise not a network fetch:
/// source-payload fetches bypass URLCache
/// (LCUpdaterSourcePayloadCachePolicy), so YES never rests
/// on URLCache bytes. Follow baseline seeding from
/// seed-pending trusts only a successfully fetched payload
/// (see LCUpdaterFollowPolicy).
@property (nonatomic, assign) BOOL payloadSuccessfullyFetched;
@property (nonatomic, strong, nullable) NSDate *lastRefresh;
/// Source health: last successful fetch (or cache write) and last
/// failed fetch, persisted across launches by the service.
@property (nonatomic, strong, nullable) NSDate *lastSuccessAt;
@property (nonatomic, strong, nullable) NSDate *lastFailureAt;
@property (nonatomic, assign) BOOL isGitHub;
@property (nonatomic, copy, nullable) NSString *gitHubFullName;
@property (nonatomic, copy, nullable) NSString *boundBundleIdentifier;
/// User-disabled source: not fetched, its apps are excluded from
/// browse/matching/badge. The status stays listed so it can be
/// re-enabled from source detail. Defaults YES.
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, strong, nullable) NSURL *unlockURL;
@property (nonatomic, strong, nullable) NSURL *payURL;
/// YES when this status was fetched (or read from the unlocked
/// disk cache) with the device UDID after a redeem. A pre-unlock
/// status must never be reused as a post-unlock refresh result.
@property (nonatomic, assign) BOOL unlockedFetch;
/// Hash of the UDID an unlockedFetch status was fetched for
/// (never the UDID itself). Reuse of a previous/cached status
/// requires it to match the current fetch UDID, so a UDID
/// change can never resurrect the old UDID's payload.
@property (nonatomic, copy, nullable) NSString *unlockedUDIDHash;
/// GitHub sources only: the fetched Releases (shared newest-100
/// window) carry a .dylib/.deb asset. The UI offers "Import as
/// Tweak" on the source detail whether or not the repo also has
/// an .ipa, instead of leaving a mis-added tweak repo as a dead
/// end (Issue #30 unified import). Persisted across launches so
/// a disabled source keeps the marker; a successful Releases
/// fetch refreshes it.
@property (nonatomic, assign) BOOL hasTweakReleaseAssets;
/// Shallow copy (apps array shared, treated immutable). A
/// status reused from a published snapshot must be copied
/// before any field is mutated, so the published snapshot
/// never changes under the UI.
- (instancetype)shallowCopy;
@end

@interface LCGitHubRepo : NSObject
@property (nonatomic, copy) NSString *owner;
@property (nonatomic, copy) NSString *repo;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *displayName;
@property (nonatomic, copy, nullable) NSString *repoDescription;
@property (nonatomic, readonly) NSString *fullName;
@property (nonatomic, readonly) NSURL *pageURL;
- (NSDictionary *)dictionaryValue;
+ (nullable instancetype)fromDictionary:(id)dict;
+ (BOOL)parseInput:(NSString *)input owner:(NSString * _Nullable * _Nonnull)owner repo:(NSString * _Nullable * _Nonnull)repo;
@end

@interface LCUpdaterSnapshot : NSObject
@property (nonatomic, copy) NSArray<LCInstalledApp *> *installedApps;
@property (nonatomic, copy) NSArray<LCInstalledApp *> *unmatchedApps;
@property (nonatomic, copy) NSArray<LCAppUpdateMatch *> *updates;
@property (nonatomic, copy) NSArray<LCAppUpdateMatch *> *upToDate;
@property (nonatomic, copy) NSArray<LCSourceApp *> *library;
@property (nonatomic, copy) NSArray<LCSourceStatus *> *jsonStatuses;
@property (nonatomic, copy) NSArray<LCSourceStatus *> *gitHubStatuses;
@property (nonatomic, strong, nullable) NSDate *refreshedAt;
@property (nonatomic, assign) NSUInteger updateCount;
/// Service state generation this snapshot was built from. A
/// config restore that replaces sources/bindings bumps the
/// generation, so a snapshot stamped older predates the
/// restored configuration and must not seed follow baselines
/// or drive a notification wave until the post-restore
/// refresh publishes a snapshot stamped at or after it.
@property (nonatomic, assign) NSUInteger stateGeneration;
/// Display signature sealed by Service on its build queue
/// after fillMatches, before publish (see
/// LCUpdaterSnapshotSignature.h): the main thread reads it
/// instead of hashing an 8000-app library on apply. nil on
/// display-derived copies (their contents differ from the
/// sealed snapshot — never copy the seal) and on any
/// snapshot assembled outside Service; those take the LRU
/// fallback. Written once before publish, read-only after.
@property (nonatomic, copy, nullable) NSString *displaySignature;
@end

NS_ASSUME_NONNULL_END
