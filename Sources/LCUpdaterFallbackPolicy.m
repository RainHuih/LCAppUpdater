// LCAppUpdater — fallback-source selection policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterFallbackPolicy.h"
#import "LCUpdaterPreferenceStorage.h"
#import "LCUpdaterVersionOrder.h"

NSString * const LCUpdaterFallbackSourceDefaultsKey =
    @"LCAppUpdaterFallbackSource";
const NSUInteger LCUpdaterFallbackMaxAttempts = 2;

@implementation LCUpdaterFallbackCandidate
@end

BOOL LCUpdaterFallbackEnabledFromStoredValue(id stored) {
    if ([stored isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)stored boolValue];
    }
    return YES;
}

BOOL LCUpdaterFallbackSourceEnabled(void) {
    return LCUpdaterFallbackEnabledFromStoredValue(
        LCUpdaterTypedNumber([[NSUserDefaults standardUserDefaults]
            objectForKey:LCUpdaterFallbackSourceDefaultsKey]));
}

void LCUpdaterSetFallbackSourceEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
                                            forKey:LCUpdaterFallbackSourceDefaultsKey];
}

static NSString *LCUpdaterFallbackTrimmed(NSString *value) {
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

/// Split a trailing " (build)" suffix off a version, the form
/// some listings carry in the version field itself
/// ("1.2.3 (45)"), with the shared rules in
/// LCUpdaterVersionSplitBuildSuffix.
static void LCUpdaterFallbackSplitVersion(NSString *version,
                                          NSString **outClean,
                                          NSString **outBuild) {
    // Shared split (LCUpdaterVersionOrder); fallback matching
    // spells an unknown/blank clean version as @"".
    LCUpdaterVersionSplitBuildSuffix(version, outClean, outBuild);
    if (outClean && !*outClean) {
        *outClean = @"";
    }
}

/// Effective build: the explicit build when recorded, else the
/// build split off the version suffix.
static NSString *LCUpdaterFallbackEffectiveBuild(NSString *version,
                                                 NSString *build) {
    NSString *explicit = LCUpdaterFallbackTrimmed(build);
    if (explicit.length) {
        return explicit;
    }
    NSString *suffixBuild = nil;
    LCUpdaterFallbackSplitVersion(version, NULL, &suffixBuild);
    return suffixBuild ?: @"";
}

/// Version identity for matching: build suffix split off,
/// trimmed, one leading "v"/"V" dropped when a digit follows
/// ("v1.2" == "1.2", "1.2.3 (45)" == "1.2.3", but a version
/// literally named "version2" keeps its letter).
static NSString *LCUpdaterFallbackNormalizedVersion(NSString *version) {
    NSString *clean = nil;
    LCUpdaterFallbackSplitVersion(version, &clean, NULL);
    NSString *trimmed = clean ?: @"";
    if (trimmed.length > 1 &&
        ([trimmed hasPrefix:@"v"] || [trimmed hasPrefix:@"V"])) {
        unichar next = [trimmed characterAtIndex:1];
        if (next >= '0' && next <= '9') {
            return [trimmed substringFromIndex:1];
        }
    }
    return trimmed;
}

NSArray<LCUpdaterFallbackCandidate *> *LCUpdaterFallbackCandidates(
    NSArray<LCUpdaterFallbackCandidate *> *entries,
    NSString *bundleIdentifier,
    NSString *version,
    NSString *buildVersion,
    NSSet<NSString *> *triedSourceKeys,
    NSSet<NSString *> *triedDownloadKeys,
    BOOL featureEnabled,
    BOOL appIgnored,
    NSUInteger fallbacksAlreadyUsed) {
    if (!featureEnabled || appIgnored ||
        fallbacksAlreadyUsed >= LCUpdaterFallbackMaxAttempts) {
        return @[];
    }
    NSString *targetBundle =
        LCUpdaterFallbackTrimmed(bundleIdentifier).lowercaseString;
    NSString *targetVersion = LCUpdaterFallbackNormalizedVersion(version);
    if (!targetBundle.length || !targetVersion.length) {
        return @[];
    }
    NSString *targetBuild =
        LCUpdaterFallbackEffectiveBuild(version, buildVersion);

    NSMutableArray<LCUpdaterFallbackCandidate *> *eligible =
        [NSMutableArray array];
    for (LCUpdaterFallbackCandidate *entry in entries ?: @[]) {
        if (!entry.sourceEnabled || entry.locked ||
            !entry.downloadAllowed) {
            continue;
        }
        NSString *downloadKey = LCUpdaterFallbackTrimmed(entry.downloadKey);
        if (!downloadKey.length ||
            [triedDownloadKeys containsObject:downloadKey]) {
            continue;
        }
        NSString *sourceKey = LCUpdaterFallbackTrimmed(entry.sourceKey);
        if (sourceKey.length &&
            [triedSourceKeys containsObject:sourceKey]) {
            continue;
        }
        NSString *bundle =
            LCUpdaterFallbackTrimmed(entry.bundleIdentifier).lowercaseString;
        if (![bundle isEqualToString:targetBundle]) {
            continue;
        }
        if (![LCUpdaterFallbackNormalizedVersion(entry.version)
                isEqualToString:targetVersion]) {
            continue;
        }
        [eligible addObject:entry];
    }

    // Exact build first; a SHA-256-verifiable listing before a
    // size-only one; then stable key order. The original listing
    // order is not meaningful (the library is sorted by app name),
    // so it must not leak into the choice.
    [eligible sortUsingComparator:
        ^NSComparisonResult(LCUpdaterFallbackCandidate *a,
                            LCUpdaterFallbackCandidate *b) {
        BOOL aExactBuild = targetBuild.length &&
            [LCUpdaterFallbackEffectiveBuild(a.version, a.buildVersion)
                isEqualToString:targetBuild];
        BOOL bExactBuild = targetBuild.length &&
            [LCUpdaterFallbackEffectiveBuild(b.version, b.buildVersion)
                isEqualToString:targetBuild];
        if (aExactBuild != bExactBuild) {
            return aExactBuild ? NSOrderedAscending : NSOrderedDescending;
        }
        if (a.hasSHA256 != b.hasSHA256) {
            return a.hasSHA256 ? NSOrderedAscending : NSOrderedDescending;
        }
        NSComparisonResult bySource =
            [LCUpdaterFallbackTrimmed(a.sourceKey)
                compare:LCUpdaterFallbackTrimmed(b.sourceKey)];
        if (bySource != NSOrderedSame) {
            return bySource;
        }
        return [LCUpdaterFallbackTrimmed(a.downloadKey)
            compare:LCUpdaterFallbackTrimmed(b.downloadKey)];
    }];

    NSUInteger remaining =
        LCUpdaterFallbackMaxAttempts - fallbacksAlreadyUsed;
    NSMutableArray<LCUpdaterFallbackCandidate *> *result =
        [NSMutableArray array];
    NSMutableSet<NSString *> *seenSources = [NSMutableSet set];
    NSMutableSet<NSString *> *seenDownloads = [NSMutableSet set];
    for (LCUpdaterFallbackCandidate *entry in eligible) {
        if (result.count >= remaining) {
            break;
        }
        NSString *sourceKey = LCUpdaterFallbackTrimmed(entry.sourceKey);
        NSString *downloadKey = LCUpdaterFallbackTrimmed(entry.downloadKey);
        // One attempt per source and per download URL: two listings
        // of the same source (or two sources mirroring the exact
        // same file URL) would just repeat the same failure.
        if ((sourceKey.length && [seenSources containsObject:sourceKey]) ||
            [seenDownloads containsObject:downloadKey]) {
            continue;
        }
        if (sourceKey.length) {
            [seenSources addObject:sourceKey];
        }
        [seenDownloads addObject:downloadKey];
        [result addObject:entry];
    }
    return result;
}
