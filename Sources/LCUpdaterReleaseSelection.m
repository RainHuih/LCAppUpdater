// LCAppUpdater — pure GitHub Release/.dylib selection.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterReleaseSelection.h"
#import "LCUpdaterVersionOrder.h"

@interface LCUpdaterReleaseSelection ()
@property (nonatomic, strong) NSDictionary<NSString *, id> *releaseJSON;
@property (nonatomic, strong) NSDictionary<NSString *, id> *asset;
@property (nonatomic, copy) NSString *assetName;
@property (nonatomic, assign) BOOL prerelease;
@end

@implementation LCUpdaterReleaseSelection
@end

static NSString *LCRSString(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value stringValue];
    }
    return nil;
}

static BOOL LCRSBool(id value) {
    // A04: only NSNumber/NSString booleans; malformed types are NO,
    // except draft handling in LCRSIsRelease treats non-bool draft as draft.
    if ([value isKindOfClass:[NSNumber class]]) { return [value boolValue]; }
    if ([value isKindOfClass:[NSString class]]) { return [value boolValue]; }
    return NO;
}

/// A04: a malformed (non-NSNumber/NSString) prerelease value
/// reads as prerelease, never stable — every selector shares
/// this, so a crafted payload cannot slip a prerelease into
/// the stable channel through one selector's private parse.
static BOOL LCRSPrerelease(NSDictionary *release) {
    id value = release[@"prerelease"];
    if (value && ![value isKindOfClass:[NSNumber class]] &&
        ![value isKindOfClass:[NSString class]]) {
        return YES;
    }
    return LCRSBool(value);
}

static BOOL LCRSIsRelease(NSDictionary *release) {
    if (![release isKindOfClass:[NSDictionary class]]) { return NO; }
    id draft = release[@"draft"];
    if (draft && ![draft isKindOfClass:[NSNumber class]] && ![draft isKindOfClass:[NSString class]]) { return NO; }
    return !LCRSBool(draft);
}

static NSArray<NSDictionary *> *LCRSDylibAssetsInRelease(NSDictionary *release) {
    if (![release isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    NSArray *assets = [release[@"assets"] isKindOfClass:[NSArray class]] ? release[@"assets"] : @[];
    NSMutableArray<NSDictionary *> *dylibs = [NSMutableArray array];
    for (id item in assets) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *asset = (NSDictionary *)item;
        NSString *name = LCRSString(asset[@"name"]);
        if ([name.lowercaseString hasSuffix:@".dylib"]) {
            [dylibs addObject:asset];
        }
    }
    return dylibs;
}

static NSArray<NSDictionary *> *LCRSTweakAssetsInRelease(NSDictionary *release) {
    if (![release isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    NSArray *assets = [release[@"assets"] isKindOfClass:[NSArray class]] ? release[@"assets"] : @[];
    NSMutableArray<NSDictionary *> *tweaks = [NSMutableArray array];
    for (id item in assets) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *asset = (NSDictionary *)item;
        NSString *name = LCRSString(asset[@"name"]).lowercaseString;
        if ([name hasSuffix:@".dylib"] || [name hasSuffix:@".deb"]) {
            [tweaks addObject:asset];
        }
    }
    return tweaks;
}

static NSDictionary * _Nullable LCRSAssetNamedInAssets(
    NSArray<NSDictionary *> *assets,
    NSString *name,
    BOOL caseInsensitive) {
    for (NSDictionary *asset in assets) {
        NSString *candidate = LCRSString(asset[@"name"]);
        if (candidate.length == 0) {
            continue;
        }
        NSComparisonResult result = caseInsensitive
            ? [candidate caseInsensitiveCompare:name]
            : [candidate compare:name];
        if (result == NSOrderedSame) {
            return asset;
        }
    }
    return nil;
}

static NSDictionary * _Nullable LCRSAssetNamed(NSDictionary *release,
                                                NSString *name,
                                                BOOL caseInsensitive) {
    return LCRSAssetNamedInAssets(LCRSDylibAssetsInRelease(release),
                                  name, caseInsensitive);
}

static BOOL LCRSIsNewerTag(NSString *tag, NSString *best) {
    if (!best.length) { return YES; }
    if (!tag.length) { return NO; }
    return LCUpdaterVersionCompare(tag, nil, best, nil) == NSOrderedDescending;
}
NSArray<NSString *> *LCUpdaterDylibAssetNamesInReleases(NSArray<NSDictionary *> *releases) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in releases) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *release = (NSDictionary *)item;
        if (!LCRSIsRelease(release)) {
            continue;
        }
        for (NSDictionary *asset in LCRSDylibAssetsInRelease(release)) {
            NSString *name = LCRSString(asset[@"name"]);
            NSString *key = name.lowercaseString;
            if (name.length && ![seen containsObject:key]) {
                [seen addObject:key];
                [names addObject:name];
            }
        }
    }
    return names;
}

LCUpdaterReleaseSelection * _Nullable LCUpdaterSelectReleaseForDylib(
    NSArray<NSDictionary *> *releases,
    NSString *explicitAssetName,
    NSString *preferredAssetName,
    BOOL allowSingleAssetFallback) {
    NSArray<NSString *> *allNames = LCUpdaterDylibAssetNamesInReleases(releases);
    BOOL exact = NO;
    NSString *wanted = nil;

    if (explicitAssetName.length) {
        wanted = explicitAssetName;
        exact = YES;
    } else if (preferredAssetName.length) {
        for (NSString *name in allNames) {
            if ([name caseInsensitiveCompare:preferredAssetName] == NSOrderedSame) {
                wanted = name;
                break;
            }
        }
    }
    if (!wanted && !explicitAssetName.length && allowSingleAssetFallback && allNames.count == 1) {
        wanted = allNames.firstObject;
    }
    if (!wanted.length) {
        return nil;
    }

    LCUpdaterReleaseSelection *newestPrerelease = nil;
    LCUpdaterReleaseSelection *newestStable = nil;
    NSString *bestPreTag = nil, *bestStableTag = nil;
    for (id item in releases) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *release = (NSDictionary *)item;
        if (!LCRSIsRelease(release)) {
            continue;
        }
        NSDictionary *asset = LCRSAssetNamed(release, wanted, !exact);
        if (!asset) {
            continue;
        }
        LCUpdaterReleaseSelection *selection = [[LCUpdaterReleaseSelection alloc] init];
        selection.releaseJSON = release;
        selection.asset = asset;
        selection.assetName = LCRSString(asset[@"name"]) ?: wanted;
        selection.prerelease = LCRSPrerelease(release);
        NSString *tag = LCRSString(release[@"tag_name"]);
        if (!selection.prerelease) {
            if (LCRSIsNewerTag(tag, bestStableTag)) { newestStable = selection; bestStableTag = tag; }
        } else if (LCRSIsNewerTag(tag, bestPreTag)) {
            newestPrerelease = selection; bestPreTag = tag;
        }
    }
    return newestStable ?: newestPrerelease;
}

LCUpdaterReleaseSelection * _Nullable LCUpdaterSelectReleaseForTweakAsset(
    NSArray<NSDictionary *> *releases,
    NSString *assetName) {
    if (!assetName.length) {
        return nil;
    }
    LCUpdaterReleaseSelection *newestPrerelease = nil;
    LCUpdaterReleaseSelection *newestStable = nil;
    NSString *bestPreTag = nil, *bestStableTag = nil;
    for (id item in releases) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *release = (NSDictionary *)item;
        if (!LCRSIsRelease(release)) {
            continue;
        }
        NSDictionary *asset = LCRSAssetNamedInAssets(
            LCRSTweakAssetsInRelease(release), assetName, NO);
        if (!asset) {
            continue;
        }
        LCUpdaterReleaseSelection *selection = [[LCUpdaterReleaseSelection alloc] init];
        selection.releaseJSON = release;
        selection.asset = asset;
        selection.assetName = LCRSString(asset[@"name"]) ?: assetName;
        selection.prerelease = LCRSPrerelease(release);
        NSString *tag = LCRSString(release[@"tag_name"]);
        if (!selection.prerelease) {
            if (LCRSIsNewerTag(tag, bestStableTag)) { newestStable = selection; bestStableTag = tag; }
        } else if (LCRSIsNewerTag(tag, bestPreTag)) {
            newestPrerelease = selection; bestPreTag = tag;
        }
    }
    return newestStable ?: newestPrerelease;
}

LCUpdaterReleaseSelection * _Nullable LCUpdaterSelectNewestRelease(
    NSArray<NSDictionary *> *releases,
    NSString *assetName,
    BOOL includePrereleases) {
    LCUpdaterReleaseSelection *best = nil;
    NSString *bestTag = nil;
    for (id item in releases) {
        if (![item isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSDictionary *release = (NSDictionary *)item;
        if (!LCRSIsRelease(release)) {
            continue;
        }
        BOOL prerelease = LCRSPrerelease(release);
        if (prerelease && !includePrereleases) {
            continue;
        }
        NSString *tag = LCRSString(release[@"tag_name"]);
        if (!tag.length) {
            continue;
        }
        NSDictionary *asset = LCRSAssetNamed(release, assetName, NO);
        if (!asset) {
            continue;
        }
        if (bestTag && LCUpdaterVersionCompare(tag, nil, bestTag, nil) != NSOrderedDescending) {
            continue;
        }
        LCUpdaterReleaseSelection *selection = [[LCUpdaterReleaseSelection alloc] init];
        selection.releaseJSON = release;
        selection.asset = asset;
        selection.assetName = LCRSString(asset[@"name"]) ?: assetName;
        selection.prerelease = prerelease;
        best = selection;
        bestTag = tag;
    }
    return best;
}

LCUpdaterPageAction LCUpdaterReleasePageAction(NSInteger status,
                                               BOOL isArray,
                                               NSUInteger pageCount,
                                               NSInteger page,
                                               NSInteger maxPages) {
    if (status >= 400 || !isArray) {
        return LCUpdaterPageActionFail;
    }
    if (pageCount == 100 && page < maxPages) {
        return LCUpdaterPageActionContinue;
    }
    return LCUpdaterPageActionComplete;
}

BOOL LCUpdaterOfferIsActionable(BOOL hasOffer,
                                NSInteger offerChannel,
                                NSInteger currentChannel,
                                BOOL lastCheckSucceeded) {
    return hasOffer && lastCheckSucceeded &&
        offerChannel == currentChannel;
}
