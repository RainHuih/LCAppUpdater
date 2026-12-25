// LCAppUpdater — pure GitHub Release/.dylib selection.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterReleaseSelection : NSObject
@property (nonatomic, strong, readonly) NSDictionary<NSString *, id> *releaseJSON;
@property (nonatomic, strong, readonly) NSDictionary<NSString *, id> *asset;
@property (nonatomic, copy, readonly) NSString *assetName;
@property (nonatomic, assign, readonly, getter=isPrerelease) BOOL prerelease;
@end

/// Unique .dylib asset names in Release order. Draft releases are skipped.
NSArray<NSString *> *LCUpdaterDylibAssetNamesInReleases(NSArray<NSDictionary *> *releases);

/// Newest applicable Release carrying one named tweak asset
/// (.dylib or .deb, exact name match). Stable Releases win over
/// pre-releases, mirroring LCUpdaterSelectReleaseForDylib; drafts
/// are skipped. Used only when a tweak source / import names a
/// .deb asset explicitly — the .dylib resolution above (preferred
/// name, single-asset fallback) is unchanged, so a repo holding
/// one .dylib plus a .deb still resolves its .dylib as before.
LCUpdaterReleaseSelection * _Nullable LCUpdaterSelectReleaseForTweakAsset(
    NSArray<NSDictionary *> *releases,
    NSString *assetName);

/// Find the newest applicable Release for one .dylib.
///
/// `explicitAssetName` is an exact match and has no fallback. When it is nil,
/// `preferredAssetName` is matched case-insensitively. If that also misses and
/// `allowSingleAssetFallback` is YES, the only distinct .dylib name in the
/// supplied history may be used. Stable Releases win over pre-releases; a
/// pre-release is returned only when no stable Release contains the asset.
LCUpdaterReleaseSelection * _Nullable LCUpdaterSelectReleaseForDylib(
    NSArray<NSDictionary *> *releases,
    NSString * _Nullable explicitAssetName,
    NSString * _Nullable preferredAssetName,
    BOOL allowSingleAssetFallback);

/// Newest Release by tag version carrying `assetName` (exact match).
/// Drafts are skipped; pre-releases only when `includePrereleases`.
/// Version order decides, not list order: 1.5.22-beta.1 beats 1.5.21,
/// and the formal 1.5.22 beats its betas. Self-update beta channel.
LCUpdaterReleaseSelection * _Nullable LCUpdaterSelectNewestRelease(
    NSArray<NSDictionary *> *releases,
    NSString *assetName,
    BOOL includePrereleases);

/// Pagination decision for the beta-channel release scan. Fail-closed:
/// any page error fails the whole scan (a partial list must never be
/// presented as complete). Continue only on a full page within bound.
typedef NS_ENUM(NSInteger, LCUpdaterPageAction) {
    LCUpdaterPageActionFail,
    LCUpdaterPageActionContinue,
    LCUpdaterPageActionComplete,
};
LCUpdaterPageAction LCUpdaterReleasePageAction(NSInteger status,
                                               BOOL isArray,
                                               NSUInteger pageCount,
                                               NSInteger page,
                                               NSInteger maxPages);

/// Whether a cached update offer may be shown/installed: only when it
/// was fetched under the current channel and the last check succeeded.
BOOL LCUpdaterOfferIsActionable(BOOL hasOffer,
                                NSInteger offerChannel,
                                NSInteger currentChannel,
                                BOOL lastCheckSucceeded);

NS_ASSUME_NONNULL_END
