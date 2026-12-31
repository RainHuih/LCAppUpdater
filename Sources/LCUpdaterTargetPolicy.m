// LCAppUpdater — canonical selected-source and aggregate target resolution.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTargetPolicy.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterVersionOrder.h"
#import "LCUpdaterReleaseAliasPolicy.h"
#import <CommonCrypto/CommonDigest.h>


/// Bundle IDs compare/store trimmed everywhere (a padded ID from
/// a source is the same app, never a distinct grouping key).
static NSString *LCUpdaterTrimmedBundleID(NSString *bundleIdentifier) {
    if (![bundleIdentifier isKindOfClass:[NSString class]]) {
        return nil;
    }
    return [bundleIdentifier stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

@implementation LCUpdaterTargetCandidate
@end

static NSString *LCUpdaterTrimmedDisplayField(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return @"";
    }
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSString *LCUpdaterCurrentVersionDisplay(NSString *installedVersion,
                                        NSString *installedBuild,
                                        NSString *declaredVersion,
                                        NSString *declaredBuild,
                                        NSString *declaredDisplayVersion) {
    NSString *installed = LCUpdaterTrimmedDisplayField(installedVersion);
    NSString *declared = LCUpdaterTrimmedDisplayField(declaredVersion);
    NSString *display = LCUpdaterTrimmedDisplayField(declaredDisplayVersion);
    NSString *fallback = display.length ? display
        : (declared.length ? declared : @"?");
    if (!installed.length || !declared.length) {
        return fallback;
    }
    NSString *actualBuild = LCUpdaterTrimmedDisplayField(installedBuild);
    NSString *tagBuild = LCUpdaterTrimmedDisplayField(declaredBuild);
    // Canonical equality, the same comparison that classified
    // the target Current: respellings (1.2 vs 1.2.0, leading
    // zeros, v-prefix on either side, suffix separators) are
    // the same version and must not render as an alias.
    BOOL versionDiffers = LCUpdaterVersionCompare(
        installed, nil, declared, nil) != NSOrderedSame;
    // Builds differ only when both are known and canonically
    // unequal; an unknown build on either side proves nothing
    // (that is exactly how a build-unknown target is Current).
    BOOL buildsDiffer = actualBuild.length && tagBuild.length &&
        LCUpdaterVersionCompare(@"0", actualBuild,
                                @"0", tagBuild) != NSOrderedSame;
    if (!versionDiffers && !buildsDiffer) {
        return fallback;
    }
    // Show each build when the builds are not known-equal: a
    // build-only alias must name the actual build, and a
    // version alias with a one-sided build still says which
    // build is installed/declared. Known-equal builds are
    // noise and stay out, keeping "1.1.5 (v1.2.7)".
    BOOL buildsKnownEqual = actualBuild.length && tagBuild.length &&
        !buildsDiffer;
    NSString *actual = installed;
    if (actualBuild.length && !buildsKnownEqual) {
        actual = [NSString stringWithFormat:@"%@ (%@)",
            installed, actualBuild];
    }
    // Plain declared in the bracket, never displayVersion:
    // its build/asset/prerelease suffixes nested inside the
    // alias parentheses ("1.1.5 (v1.2.7 (456) · App.ipa)").
    NSString *tag = declared;
    if (tagBuild.length && !buildsKnownEqual) {
        tag = [NSString stringWithFormat:@"%@ (%@)",
            declared, tagBuild];
    }
    // Square brackets when the tag itself carries a build
    // parenthesis, so the nesting stays readable.
    return [tag containsString:@"("]
        ? [NSString stringWithFormat:@"%@ [%@]", actual, tag]
        : [NSString stringWithFormat:@"%@ (%@)", actual, tag];
}

BOOL LCUpdaterListingIdentityMatches(NSString *sourceKeyA,
                                     NSString *nameA,
                                     NSString *bundleIdentifierA,
                                     NSString *sourceKeyB,
                                     NSString *nameB,
                                     NSString *bundleIdentifierB) {
    if (!sourceKeyA.length || ![sourceKeyA isEqualToString:sourceKeyB]) {
        return NO;
    }
    if (nameA.length && nameB.length &&
        [nameA caseInsensitiveCompare:nameB] != NSOrderedSame) {
        return NO;
    }
    NSString *bundleA =
        LCUpdaterTrimmedBundleID(bundleIdentifierA).lowercaseString;
    NSString *bundleB =
        LCUpdaterTrimmedBundleID(bundleIdentifierB).lowercaseString;
    return [bundleA ?: @"" isEqualToString:bundleB ?: @""];
}

@implementation LCUpdaterTargetSource
- (void)setBundleIdentifier:(NSString *)bundleIdentifier {
    _bundleIdentifier = [LCUpdaterTrimmedBundleID(bundleIdentifier) copy];
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _candidates = @[];
    }
    return self;
}
@end

@interface LCUpdaterTargetResolution ()
@property (nonatomic, assign, readwrite) BOOL hasAllowedDownload;
@end

@implementation LCUpdaterTargetResolution
- (void)setMetadataBundleIdentifier:(NSString *)metadataBundleIdentifier {
    _metadataBundleIdentifier =
        [LCUpdaterTrimmedBundleID(metadataBundleIdentifier) copy];
}
- (BOOL)hasUpdate {
    return self.state == LCUpdaterTargetStateUpdate;
}
@end

static NSString *LCUpdaterNormalizedTargetSourceKey(LCUpdaterTargetSource *source) {
    if (!source) {
        return @"";
    }
    if (source.isGitHub) {
        NSString *key = LCUpdaterGitHubSourceKey(source.gitHubFullName);
        if (key.length) {
            return key;
        }
    }
    NSString *key = LCUpdaterNormalizedSourceKey(source.sourceKey);
    if (key.length) {
        return key;
    }
    return LCUpdaterCanonicalArchiveURLString(source.sourceURL) ?: @"";
}

static LCUpdaterDownloadURLPolicyResult *
LCUpdaterCandidateDownloadPolicy(LCUpdaterTargetCandidate *candidate,
                                 LCUpdaterTargetSource *source) {
    if (candidate.downloadPolicy) {
        return candidate.downloadPolicy;
    }
    if (!candidate.downloadURL && !candidate.downloadRejected) {
        return nil;
    }
    return LCUpdaterEvaluateArchiveDownloadURL(candidate.downloadURL,
                                               source.sourceURL,
                                               source.isGitHub);
}

static NSInteger LCUpdaterDownloadRank(LCUpdaterTargetCandidate *candidate,
                                       LCUpdaterTargetSource *source) {
    if (candidate.downloadRejected && !candidate.downloadURL) {
        return 1;
    }
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterCandidateDownloadPolicy(candidate, source);
    if (!policy || policy.decision == LCUpdaterDownloadURLDecisionMissing) {
        return candidate.downloadRejected ? 1 : 0;
    }
    return policy.allowed ? 2 : 1;
}

static NSComparisonResult LCUpdaterCompareTargetCandidates(
    LCUpdaterTargetCandidate *a,
    LCUpdaterTargetCandidate *b,
    LCUpdaterTargetSource *sourceA,
    LCUpdaterTargetSource *sourceB) {
    NSInteger ar = LCUpdaterDownloadRank(a, sourceA);
    NSInteger br = LCUpdaterDownloadRank(b, sourceB);
    if (ar != br) {
        return ar > br ? NSOrderedAscending : NSOrderedDescending; // higher rank first
    }
    BOOL an = LCUpdaterVersionIsNumeric(a.version);
    BOOL bn = LCUpdaterVersionIsNumeric(b.version);
    if (an != bn) {
        return an ? NSOrderedAscending : NSOrderedDescending;
    }
    if (an) {
        NSComparisonResult version = LCUpdaterVersionCompare(b.version, b.buildVersion,
                                                            a.version, a.buildVersion);
        if (version != NSOrderedSame) {
            return version; // higher version first
        }
    }
    if (a.releaseDate && b.releaseDate) {
        NSComparisonResult date = [b.releaseDate compare:a.releaseDate];
        if (date != NSOrderedSame) {
            return date;
        }
    } else if (a.releaseDate) {
        return NSOrderedAscending;
    } else if (b.releaseDate) {
        return NSOrderedDescending;
    }
    NSComparisonResult key = [LCUpdaterNormalizedTargetSourceKey(sourceA)
        compare:LCUpdaterNormalizedTargetSourceKey(sourceB)];
    if (key != NSOrderedSame) {
        return key;
    }
    NSString *ad = LCUpdaterCanonicalArchiveURLString(a.downloadURL) ?: @"";
    NSString *bd = LCUpdaterCanonicalArchiveURLString(b.downloadURL) ?: @"";
    // Same version/date/source, several asset variants:
    // lexical URL order picks "-A13-h12-redirect" over the
    // plain release asset ("-" sorts before ".ipa"), so a
    // diagnostic/variant build silently became the update
    // target while Latest sat on the plain row. Prefer the
    // shortest asset name (the plain release asset), then
    // lexical for determinism. An alias-current installed
    // variant still overrides this tie-break below.
    NSString *assetA = ad.lastPathComponent ?: @"";
    NSString *assetB = bd.lastPathComponent ?: @"";
    if (assetA.length != assetB.length) {
        return assetA.length < assetB.length ? NSOrderedAscending
                                     : NSOrderedDescending;
    }
    return [ad compare:bd];
}

static NSUInteger LCUpdaterMetadataPopulation(LCUpdaterTargetSource *source) {
    NSUInteger count = 0;
    count += source.appName.length > 0;
    count += source.developerName.length > 0;
    count += source.iconURL != nil;
    count += source.subtitle.length > 0;
    count += source.appDescription.length > 0;
    return count;
}

static LCUpdaterTargetSource *LCUpdaterSelectMetadataSource(
    NSArray<LCUpdaterTargetSource *> *sources,
    LCUpdaterTargetSource *targetSource) {
    if (sources.count == 0) {
        return nil;
    }
    NSMutableArray<LCUpdaterTargetSource *> *described = [NSMutableArray array];
    for (LCUpdaterTargetSource *source in sources) {
        if (source.subtitle.length > 0 || source.appDescription.length > 0) {
            [described addObject:source];
        }
    }
    if (described.count == 0) {
        if (targetSource) {
            return targetSource;
        }
        LCUpdaterTargetSource *lexical = sources.firstObject;
        for (LCUpdaterTargetSource *source in sources) {
            if ([LCUpdaterNormalizedTargetSourceKey(source) compare:LCUpdaterNormalizedTargetSourceKey(lexical)] == NSOrderedAscending) {
                lexical = source;
            }
        }
        return lexical;
    }
    NSArray<LCUpdaterTargetSource *> *pool = described;
    LCUpdaterTargetSource *best = nil;
    NSUInteger bestPopulation = 0;
    for (LCUpdaterTargetSource *source in pool) {
        NSUInteger population = LCUpdaterMetadataPopulation(source);
        if (!best) {
            best = source;
            bestPopulation = population;
            continue;
        }
        if (population != bestPopulation) {
            if (population > bestPopulation) {
                best = source;
                bestPopulation = population;
            }
            continue;
        }
        BOOL sourceIsTarget = source == targetSource;
        BOOL bestIsTarget = best == targetSource;
        if (sourceIsTarget != bestIsTarget) {
            if (sourceIsTarget) {
                best = source;
                bestPopulation = population;
            }
            continue;
        }
        if ([LCUpdaterNormalizedTargetSourceKey(source) compare:LCUpdaterNormalizedTargetSourceKey(best)] == NSOrderedAscending) {
            best = source;
            bestPopulation = population;
        }
    }
    return best;
}

static void LCUpdaterApplyMetadata(LCUpdaterTargetResolution *resolution,
                                   LCUpdaterTargetSource *source) {
    resolution.metadataSource = source;
    resolution.metadataSourceKey = LCUpdaterNormalizedTargetSourceKey(source);
    resolution.metadataName = source.appName;
    resolution.metadataBundleIdentifier = source.bundleIdentifier;
    resolution.metadataDeveloperName = source.developerName;
    resolution.metadataIconURL = source.iconURL;
    resolution.metadataSubtitle = source.subtitle;
    resolution.metadataAppDescription = source.appDescription;
    resolution.metadataSourceName = source.sourceName;
    resolution.metadataSourceURL = source.sourceURL;
    resolution.metadataIsGitHub = source.isGitHub;
    resolution.metadataGitHubFullName = source.gitHubFullName;
}

NSString *LCUpdaterTargetIdentityForCandidate(LCUpdaterTargetSource *source,
                                               LCUpdaterTargetCandidate *candidate) {
    if (!source || !candidate) {
        return nil;
    }
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterCandidateDownloadPolicy(candidate, source);
    NSURL *resolved = policy.resolvedURL ?: candidate.downloadURL;
    NSString *download = LCUpdaterCanonicalArchiveURLString(resolved) ?: @"";
    NSArray<NSString *> *parts = @[
        LCUpdaterNormalizedTargetSourceKey(source),
        candidate.version ?: @"",
        candidate.buildVersion ?: @"",
        download
    ];
    NSMutableData *data = [NSMutableData data];
    for (NSString *part in parts) {
        NSData *bytes = [part dataUsingEncoding:NSUTF8StringEncoding];
        uint32_t length = (uint32_t)bytes.length;
        unsigned char bigEndian[4] = {
            (unsigned char)((length >> 24) & 0xff),
            (unsigned char)((length >> 16) & 0xff),
            (unsigned char)((length >> 8) & 0xff),
            (unsigned char)(length & 0xff)
        };
        [data appendBytes:bigEndian length:sizeof(bigEndian)];
        [data appendData:bytes];
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return [@"target-sha256:" stringByAppendingString:hex];
}

/// YES when this candidate is the exact asset whose proven
/// install recorded a release alias for the installed app
/// (declared tag differs from the IPA's internal version, #32).
static BOOL LCUpdaterCandidateAliasMatchesInstalled(
    LCUpdaterTargetCandidate *candidate,
    LCUpdaterTargetSource *source,
    NSString *installedBundleIdentifier,
    NSString *installedVersion,
    NSString *installedBuildVersion) {
    // Repack: same asset URL re-uploaded with new bytes
    // normally carries a newer release date than the alias
    // recording; suppressing it forever would hide the
    // repack. A date well after recording re-offers it
    // (reinstall then overwrites/clears the alias).
    NSTimeInterval aliasRecordedAt =
        LCUpdaterInstalledReleaseAliasExactAssetRecordedAt(
            installedBundleIdentifier,
            LCUpdaterNormalizedTargetSourceKey(source),
            candidate.version, candidate.buildVersion,
            LCUpdaterCanonicalArchiveURLString(
                LCUpdaterCandidateDownloadPolicy(candidate, source)
                    .resolvedURL ?: candidate.downloadURL));
    if (aliasRecordedAt > 0 && candidate.releaseDate &&
        candidate.releaseDate.timeIntervalSince1970 >
            aliasRecordedAt + 86400) {
        return NO;
    }
    return LCUpdaterInstalledReleaseAliasMatches(
        installedBundleIdentifier,
        LCUpdaterNormalizedTargetSourceKey(source),
        candidate.version, candidate.buildVersion,
        // Asset identity: canonical URL of the exact asset
        // this candidate would download, matching the key
        // recorded at install. Another variant of the same
        // release has a different URL and is not suppressed.
        LCUpdaterCanonicalArchiveURLString(
            LCUpdaterCandidateDownloadPolicy(candidate, source)
                .resolvedURL ?: candidate.downloadURL),
        installedVersion, installedBuildVersion);
}

/// YES when the best candidate's declared version is strictly
/// newer than a same-source candidate whose proven install
/// alias-matches the installed app. Declared tags can run
/// below the IPA's internal version (tag 0.1-dev.5 wrapping
/// internal 2.0.4): VersionIsOlder(installed, declared) is
/// then NO forever and every newer dev/beta tag classified
/// Install — no badge, no notification. The alias-current
/// candidate pins which declared release is installed, so a
/// strictly newer declared release from the same source is
/// an update regardless of the internal version's magnitude.
static BOOL LCUpdaterBestSupersedesAliasCurrent(
    NSArray<LCUpdaterTargetSource *> *sources,
    LCUpdaterTargetCandidate *bestCandidate,
    LCUpdaterTargetSource *bestSource,
    NSString *installedBundleIdentifier,
    NSString *installedVersion,
    NSString *installedBuildVersion) {
    NSString *bestKey =
        LCUpdaterNormalizedTargetSourceKey(bestSource);
    if (!bestKey.length) {
        return NO;
    }
    for (LCUpdaterTargetSource *source in sources) {
        if (![LCUpdaterNormalizedTargetSourceKey(source)
                isEqualToString:bestKey]) {
            continue;
        }
        for (LCUpdaterTargetCandidate *candidate in
             source.candidates) {
            if (candidate == bestCandidate ||
                LCUpdaterVersionCompare(
                    bestCandidate.version,
                    bestCandidate.buildVersion,
                    candidate.version,
                    candidate.buildVersion) !=
                    NSOrderedDescending) {
                continue;
            }
            if (LCUpdaterCandidateAliasMatchesInstalled(
                    candidate, source,
                    installedBundleIdentifier,
                    installedVersion,
                    installedBuildVersion)) {
                return YES;
            }
        }
    }
    return NO;
}

static LCUpdaterTargetResolution *
LCUpdaterResolveTargets(NSArray<LCUpdaterTargetSource *> *sources,
                        NSString *installedBundleIdentifier,
                        NSString *installedVersion,
                        NSString *installedBuildVersion) {
    LCUpdaterTargetResolution *resolution = [[LCUpdaterTargetResolution alloc] init];
    resolution.state = LCUpdaterTargetStateNoMatchedSource;
    if (sources.count == 0) {
        return resolution;
    }

    LCUpdaterTargetSource *bestSource = nil;
    LCUpdaterTargetCandidate *bestCandidate = nil;
    for (LCUpdaterTargetSource *source in sources) {
        for (LCUpdaterTargetCandidate *candidate in source.candidates) {
            if (!bestCandidate ||
                LCUpdaterCompareTargetCandidates(candidate, bestCandidate, source, bestSource) == NSOrderedAscending) {
                bestCandidate = candidate;
                bestSource = source;
            }
        }
    }

    // Same declared version/build, several asset variants:
    // the lexical/download-URL tie-break must not pick a
    // variant the user did not install over the variant whose
    // proven install recorded an alias — that re-reports the
    // installed release as an update forever and would install
    // the wrong variant (#32). Prefer an alias-current
    // candidate tied with the best on rank and declared
    // version/build; a strictly newer declared candidate
    // still wins and reports its update.
    if (bestCandidate &&
        LCUpdaterDownloadRank(bestCandidate, bestSource) == 2 &&
        !LCUpdaterCandidateAliasMatchesInstalled(
            bestCandidate, bestSource, installedBundleIdentifier,
            installedVersion, installedBuildVersion)) {
        for (LCUpdaterTargetSource *source in sources) {
            BOOL replaced = NO;
            for (LCUpdaterTargetCandidate *candidate in
                 source.candidates) {
                if (candidate == bestCandidate ||
                    LCUpdaterDownloadRank(candidate, source) != 2 ||
                    LCUpdaterVersionCompare(
                        candidate.version, candidate.buildVersion,
                        bestCandidate.version,
                        bestCandidate.buildVersion) !=
                        NSOrderedSame) {
                    continue;
                }
                if (LCUpdaterCandidateAliasMatchesInstalled(
                        candidate, source,
                        installedBundleIdentifier,
                        installedVersion,
                        installedBuildVersion)) {
                    bestCandidate = candidate;
                    bestSource = source;
                    replaced = YES;
                    break;
                }
            }
            if (replaced) {
                break;
            }
        }
    }

    // A downloadable best that is merely Current must not
    // hide a strictly higher version whose download is
    // unavailable (locked/rejected) in another source:
    // rank-first ordering reported "up to date" at 1.0
    // while 2.0 existed but could not download. Surface
    // the higher candidate as DownloadUnavailable instead
    // of offering a same-version reinstall. (When the
    // downloadable best is a real Update/Install it still
    // wins: progress the user can take beats a locked
    // higher version.)
    if (bestCandidate &&
        LCUpdaterDownloadRank(bestCandidate, bestSource) == 2 &&
        installedVersion.length > 0 &&
        (LCUpdaterVersionMatchesInstalled(
             bestCandidate.version, bestCandidate.buildVersion,
             installedVersion, installedBuildVersion) ||
         LCUpdaterCandidateAliasMatchesInstalled(
             bestCandidate, bestSource,
             installedBundleIdentifier, installedVersion,
             installedBuildVersion))) {
        LCUpdaterTargetCandidate *higher = nil;
        LCUpdaterTargetSource *higherSource = nil;
        for (LCUpdaterTargetSource *source in sources) {
            for (LCUpdaterTargetCandidate *candidate in
                 source.candidates) {
                if (candidate == bestCandidate ||
                    LCUpdaterDownloadRank(candidate, source) != 1 ||
                    !LCUpdaterVersionIsNumeric(candidate.version) ||
                    LCUpdaterVersionCompare(
                        candidate.version, candidate.buildVersion,
                        bestCandidate.version,
                        bestCandidate.buildVersion) !=
                        NSOrderedDescending) {
                    continue;
                }
                if (!higher ||
                    LCUpdaterCompareTargetCandidates(
                        candidate, higher, source,
                        higherSource) == NSOrderedAscending) {
                    higher = candidate;
                    higherSource = source;
                }
            }
        }
        if (higher) {
            bestCandidate = higher;
            bestSource = higherSource;
        }
    }

    LCUpdaterTargetSource *metadata = LCUpdaterSelectMetadataSource(sources, bestSource);
    LCUpdaterApplyMetadata(resolution, metadata);
    if (!bestCandidate) {
        resolution.state = LCUpdaterTargetStateNoInstallableVersion;
        return resolution;
    }

    NSInteger rank = LCUpdaterDownloadRank(bestCandidate, bestSource);
    if (rank == 0) {
        resolution.state = LCUpdaterTargetStateNoInstallableVersion;
        return resolution;
    }
    resolution.targetCandidate = bestCandidate;
    resolution.targetSource = bestSource;
    resolution.targetSourceKey = LCUpdaterNormalizedTargetSourceKey(bestSource);
    resolution.targetIdentity =
        LCUpdaterTargetIdentityForCandidate(bestSource, bestCandidate);
    if (rank < 2) {
        resolution.state = LCUpdaterTargetStateDownloadUnavailable;
        return resolution;
    }
    resolution.hasAllowedDownload = YES;
    if (LCUpdaterVersionMatchesInstalled(bestCandidate.version, bestCandidate.buildVersion,
                                         installedVersion, installedBuildVersion) ||
        LCUpdaterCandidateAliasMatchesInstalled(
            bestCandidate, bestSource, installedBundleIdentifier,
            installedVersion, installedBuildVersion)) {
        // Alias: this declared (tag) version was already installed
        // and its IPA carries a different internal version (#32).
        resolution.state = LCUpdaterTargetStateCurrent;
    } else if (installedVersion.length > 0 &&
               (LCUpdaterVersionIsOlder(installedVersion, installedBuildVersion,
                                        bestCandidate.version, bestCandidate.buildVersion) ||
                LCUpdaterBestSupersedesAliasCurrent(
                    sources, bestCandidate, bestSource,
                    installedBundleIdentifier, installedVersion,
                    installedBuildVersion))) {
        resolution.state = LCUpdaterTargetStateUpdate;
    } else {
        resolution.state = LCUpdaterTargetStateInstall;
    }
    return resolution;
}

LCUpdaterTargetResolution *
LCUpdaterResolveSourceTarget(LCUpdaterTargetSource *source,
                             NSString *installedVersion,
                             NSString *installedBuildVersion) {
    return LCUpdaterResolveTargets(source ? @[source] : @[], nil,
                                   installedVersion,
                                   installedBuildVersion);
}

LCUpdaterTargetResolution *
LCUpdaterResolveAggregateTarget(NSArray<LCUpdaterTargetSource *> *sources,
                                NSString *installedVersion,
                                NSString *installedBuildVersion) {
    return LCUpdaterResolveTargets(sources ?: @[], nil,
                                   installedVersion,
                                   installedBuildVersion);
}

LCUpdaterTargetResolution *
LCUpdaterResolveSourceTargetForInstalledBundle(
    LCUpdaterTargetSource *source,
    NSString *installedBundleIdentifier,
    NSString *installedVersion,
    NSString *installedBuildVersion) {
    return LCUpdaterResolveTargets(source ? @[source] : @[],
                                   installedBundleIdentifier,
                                   installedVersion,
                                   installedBuildVersion);
}

LCUpdaterTargetResolution *
LCUpdaterResolveAggregateTargetForInstalledBundle(
    NSArray<LCUpdaterTargetSource *> *sources,
    NSString *installedBundleIdentifier,
    NSString *installedVersion,
    NSString *installedBuildVersion) {
    return LCUpdaterResolveTargets(sources ?: @[],
                                   installedBundleIdentifier,
                                   installedVersion,
                                   installedBuildVersion);
}

@implementation LCUpdaterAggregateDisplay
- (void)setBundleIdentifier:(NSString *)bundleIdentifier {
    _bundleIdentifier = [LCUpdaterTrimmedBundleID(bundleIdentifier) copy];
}
@end

LCUpdaterAggregateDisplay *
LCUpdaterSynthesizeAggregateDisplay(LCUpdaterTargetResolution *resolution,
                                    NSString *installedDisplayName,
                                    NSString *installedBundleIdentifier) {
    LCUpdaterAggregateDisplay *display = [[LCUpdaterAggregateDisplay alloc] init];
    display.name = resolution.metadataName.length
        ? resolution.metadataName
        : (installedDisplayName.length ? installedDisplayName : @"");
    NSString *installedBundle =
        LCUpdaterTrimmedBundleID(installedBundleIdentifier);
    display.bundleIdentifier = installedBundle.length
        ? installedBundle : resolution.metadataBundleIdentifier;
    display.developerName = resolution.metadataDeveloperName;
    display.iconURL = resolution.metadataIconURL;
    display.subtitle = resolution.metadataSubtitle;
    display.appDescription = resolution.metadataAppDescription;
    display.sourceName = resolution.metadataSourceName;
    display.sourceURL = resolution.metadataSourceURL;
    display.isGitHub = resolution.metadataIsGitHub;
    display.gitHubFullName = resolution.metadataGitHubFullName;
    return display;
}

NSArray<NSNumber *> *LCUpdaterLRUTouchedOrder(
    NSArray<NSNumber *> *order, NSNumber *key, NSUInteger capacity) {
    if (!key || capacity == 0) {
        return @[];
    }
    NSMutableArray<NSNumber *> *next =
        [NSMutableArray arrayWithObject:key];
    for (NSNumber *existing in order ?: @[]) {
        if (![existing isEqual:key] &&
            ![next containsObject:existing]) {
            [next addObject:existing];
        }
    }
    if (next.count > capacity) {
        [next removeObjectsInRange:
            NSMakeRange(capacity, next.count - capacity)];
    }
    return [next copy];
}
