// LCAppUpdater — macOS tests for canonical target and metadata resolution.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterTargetPolicy.h"
#import "LCUpdaterVersionOrder.h"
#import "LCUpdaterReleaseAliasPolicy.h"

static int LCFail(NSString *name) {
    printf("::error::FAIL %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCCheck(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

static NSDate *LCDate(NSInteger day) {
    return [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)(1704067200 + day * 86400)];
}

static LCUpdaterTargetCandidate *LCCandidate(NSString *version,
                                             NSString *build,
                                             NSDate *date,
                                             NSString *download,
                                             BOOL rejected) {
    LCUpdaterTargetCandidate *candidate = [[LCUpdaterTargetCandidate alloc] init];
    candidate.version = version;
    candidate.buildVersion = build;
    candidate.releaseDate = date;
    candidate.downloadURL = download.length ? [NSURL URLWithString:download] : nil;
    candidate.downloadRejected = rejected;
    return candidate;
}

static LCUpdaterTargetSource *LCSource(NSString *key,
                                       NSString *sourceURL,
                                       NSArray<LCUpdaterTargetCandidate *> *candidates) {
    LCUpdaterTargetSource *source = [[LCUpdaterTargetSource alloc] init];
    source.sourceKey = key;
    source.sourceName = key;
    source.appName = key;
    source.bundleIdentifier = @"com.example.app";
    source.sourceURL = sourceURL.length ? [NSURL URLWithString:sourceURL] : nil;
    source.candidates = candidates ?: @[];
    return source;
}

static LCUpdaterTargetResolution *LCAggregate(NSArray<LCUpdaterTargetSource *> *sources,
                                              NSString *installed,
                                              NSString *installedBuild) {
    return LCUpdaterResolveAggregateTarget(sources, installed, installedBuild);
}

int main(void) {
    int failures = 0;

    LCUpdaterTargetSource *sourceA =
        LCSource(@"https://a.example/apps.json", @"https://a.example/apps.json",
                 @[LCCandidate(@"1.0", nil, LCDate(1),
                               @"https://cdn.example/a-1.0.ipa", NO)]);
    LCUpdaterTargetSource *sourceB =
        LCSource(@"https://b.example/apps.json", @"https://b.example/apps.json",
                 @[LCCandidate(@"2.0", nil, LCDate(2),
                               @"https://cdn.example/b-2.0.ipa", NO)]);

    LCUpdaterTargetResolution *directA =
        LCUpdaterResolveSourceTarget(sourceA, @"1.0", nil);
    LCUpdaterTargetResolution *aggregateAB = LCAggregate(@[sourceA, sourceB], @"1.0", nil);
    LCUpdaterTargetResolution *aggregateBA = LCAggregate(@[sourceB, sourceA], @"1.0", nil);
    failures += LCCheck(directA.state == LCUpdaterTargetStateCurrent &&
                        [directA.targetSourceKey isEqualToString:sourceA.sourceKey],
                        @"direct source resolves only its own current version");
    failures += LCCheck(aggregateAB.state == LCUpdaterTargetStateUpdate &&
                        aggregateBA.state == LCUpdaterTargetStateUpdate &&
                        [aggregateAB.targetSourceKey isEqualToString:sourceB.sourceKey] &&
                        [aggregateBA.targetSourceKey isEqualToString:sourceB.sourceKey] &&
                        [aggregateAB.targetCandidate.version isEqualToString:@"2.0"],
                        @"aggregate resolves source B 2.0 update independently of input order");

    // Date cannot outrank numeric version, including the B-then-A fixture.
    LCUpdaterTargetSource *bDatedJan3 =
        LCSource(@"https://b.example/releases.json", @"https://b.example/releases.json",
                 @[LCCandidate(@"1.0", nil, LCDate(3),
                               @"https://cdn.example/b-1.0.ipa", NO)]);
    LCUpdaterTargetSource *aDatedJan1 =
        LCSource(@"https://a.example/releases.json", @"https://a.example/releases.json",
                 @[LCCandidate(@"2.0", nil, LCDate(1),
                               @"https://cdn.example/a-2.0.ipa", NO)]);
    LCUpdaterTargetResolution *datedBA = LCAggregate(@[bDatedJan3, aDatedJan1], @"1.0", nil);
    LCUpdaterTargetResolution *datedAB = LCAggregate(@[aDatedJan1, bDatedJan3], @"1.0", nil);
    failures += LCCheck(datedBA.state == LCUpdaterTargetStateUpdate &&
                        datedAB.state == LCUpdaterTargetStateUpdate &&
                        [datedBA.targetCandidate.version isEqualToString:@"2.0"] &&
                        [datedAB.targetCandidate.version isEqualToString:@"2.0"] &&
                        [datedBA.targetSourceKey isEqualToString:aDatedJan1.sourceKey] &&
                        [datedAB.targetSourceKey isEqualToString:aDatedJan1.sourceKey],
                        @"B 1.0 dated later cannot displace A 2.0 in either input order");

    LCUpdaterTargetSource *tieA =
        LCSource(@"https://z.example/apps.json", @"https://z.example/apps.json",
                 @[LCCandidate(@"3.0", @"7", LCDate(5),
                               @"https://cdn.example/z.ipa", NO)]);
    LCUpdaterTargetSource *tieB =
        LCSource(@"https://a.example/apps.json", @"https://a.example/apps.json",
                 @[LCCandidate(@"3.0", @"7", LCDate(5),
                               @"https://cdn.example/a.ipa", NO)]);
    LCUpdaterTargetResolution *tieForward = LCAggregate(@[tieA, tieB], @"2.0", nil);
    LCUpdaterTargetResolution *tieReverse = LCAggregate(@[tieB, tieA], @"2.0", nil);
    failures += LCCheck([tieForward.targetSourceKey isEqualToString:tieB.sourceKey] &&
                        [tieReverse.targetSourceKey isEqualToString:tieB.sourceKey],
                        @"fully tied candidates break by lexical stable source key");

    LCUpdaterTargetSource *builds =
        LCSource(@"https://build.example/apps.json", @"https://build.example/apps.json",
                 @[LCCandidate(@"4.0", @"9", LCDate(1),
                               @"https://cdn.example/build9.ipa", NO),
                   LCCandidate(@"4.0", @"10", LCDate(1),
                               @"https://cdn.example/build10.ipa", NO)]);
    failures += LCCheck([LCUpdaterResolveSourceTarget(builds, @"3.0", nil).targetCandidate.buildVersion
                            isEqualToString:@"10"],
                        @"same version compares build numbers numerically");

    LCUpdaterTargetSource *numericVsTag =
        LCSource(@"https://rank.example/apps.json", @"https://rank.example/apps.json",
                 @[LCCandidate(@"nightly", nil, LCDate(100),
                               @"https://cdn.example/nightly.ipa", NO),
                   LCCandidate(@"1.0", nil, LCDate(1),
                               @"https://cdn.example/1.0.ipa", NO)]);
    failures += LCCheck([LCUpdaterResolveSourceTarget(numericVsTag, nil, nil).targetCandidate.version
                            isEqualToString:@"1.0"],
                        @"parseable numeric version ranks before nonnumeric tags");
    LCUpdaterTargetSource *tagsOnly =
        LCSource(@"https://tags.example/apps.json", @"https://tags.example/apps.json",
                 @[LCCandidate(@"alpha", nil, nil,
                               @"https://cdn.example/alpha.ipa", NO),
                   LCCandidate(@"nightly", nil, LCDate(1),
                               @"https://cdn.example/nightly.ipa", NO),
                   LCCandidate(@"beta", nil, LCDate(2),
                               @"https://cdn.example/beta.ipa", NO)]);
    failures += LCCheck([LCUpdaterResolveSourceTarget(tagsOnly, nil, nil).targetCandidate.version
                            isEqualToString:@"beta"],
                        @"nonnumeric tags rank by newest valid date with undated last");

    LCUpdaterTargetSource *rejectedAndValid =
        LCSource(@"https://scheme.example/apps.json", @"https://scheme.example/apps.json",
                 @[LCCandidate(@"9.0", nil, LCDate(9),
                               @"file:///tmp/rejected.ipa", NO),
                   LCCandidate(@"1.0", nil, LCDate(1),
                               @"https://cdn.example/valid.ipa", NO)]);
    LCUpdaterTargetResolution *ranked =
        LCUpdaterResolveSourceTarget(rejectedAndValid, nil, nil);
    failures += LCCheck(ranked.state == LCUpdaterTargetStateInstall &&
                        [ranked.targetCandidate.version isEqualToString:@"1.0"],
                        @"allowed downloadable target ranks ahead of higher rejected target");
    // Installed 1.0, downloadable 1.0 in one source, locked
    // 2.0 in another: must not report Current and hide 2.0.
    LCUpdaterTargetSource *currentDownloadable =
        LCSource(@"https://a.example/apps.json", @"https://a.example/apps.json",
                 @[LCCandidate(@"1.0", nil, LCDate(1),
                               @"https://cdn.example/1.0.ipa", NO)]);
    LCUpdaterTargetSource *lockedHigher =
        LCSource(@"https://b.example/apps.json", @"https://b.example/apps.json",
                 @[LCCandidate(@"2.0", nil, LCDate(2),
                               @"file:///tmp/locked.ipa", NO)]);
    LCUpdaterTargetResolution *hidden =
        LCAggregate(@[currentDownloadable, lockedHigher], @"1.0", nil);
    failures += LCCheck(hidden.state ==
                            LCUpdaterTargetStateDownloadUnavailable &&
                        [hidden.targetCandidate.version
                            isEqualToString:@"2.0"] &&
                        !hidden.hasAllowedDownload,
                        @"locked higher version is not hidden behind Current");
    // But a downloadable real update still wins over the
    // locked higher version (installed 0.9 -> 1.0).
    LCUpdaterTargetResolution *progress =
        LCAggregate(@[currentDownloadable, lockedHigher], @"0.9", nil);
    failures += LCCheck(progress.state == LCUpdaterTargetStateUpdate &&
                        [progress.targetCandidate.version
                            isEqualToString:@"1.0"],
                        @"downloadable update still beats locked higher");
    LCUpdaterTargetSource *rejectedOnly =
        LCSource(@"https://rejected.example/apps.json", @"https://rejected.example/apps.json",
                 @[LCCandidate(@"9.0", nil, LCDate(9), nil, YES)]);
    LCUpdaterTargetResolution *unavailable =
        LCUpdaterResolveSourceTarget(rejectedOnly, nil, nil);
    failures += LCCheck(unavailable.state == LCUpdaterTargetStateDownloadUnavailable &&
                        unavailable.targetCandidate != nil && unavailable.hasAllowedDownload == NO,
                        @"scheme-rejected declared target remains available as unavailable explanation");
    LCUpdaterTargetSource *missingOnly =
        LCSource(@"https://missing.example/apps.json", @"https://missing.example/apps.json",
                 @[LCCandidate(@"1.0", nil, LCDate(1), nil, NO)]);
    LCUpdaterTargetResolution *noLink =
        LCUpdaterResolveSourceTarget(missingOnly, nil, nil);
    failures += LCCheck(noLink.state == LCUpdaterTargetStateNoInstallableVersion &&
                        noLink.targetCandidate == nil,
                        @"missing download link is no installable target rather than unavailable");
    LCUpdaterTargetSource *emptyVersions =
        LCSource(@"https://empty.example/apps.json", @"https://empty.example/apps.json", @[]);
    LCUpdaterTargetResolution *none =
        LCUpdaterResolveSourceTarget(emptyVersions, nil, nil);
    failures += LCCheck(none.state == LCUpdaterTargetStateNoInstallableVersion &&
                        none.targetCandidate == nil &&
                        [none.metadataSourceKey isEqualToString:emptyVersions.sourceKey],
                        @"source with no versions keeps metadata but has no target");

    LCUpdaterTargetResolution *unmatched =
        LCUpdaterResolveSourceTarget(nil, @"1.0", nil);
    failures += LCCheck(unmatched.state == LCUpdaterTargetStateNoMatchedSource &&
                        unmatched.metadataSource == nil && unmatched.targetCandidate == nil,
                        @"no matched source is represented explicitly");

    // State matrix uses shared installed identity/order.
    LCUpdaterTargetSource *matrix =
        LCSource(@"https://matrix.example/apps.json", @"https://matrix.example/apps.json",
                 @[LCCandidate(@"2.0", @"3", LCDate(2),
                               @"https://cdn.example/matrix.ipa", NO)]);
    failures += LCCheck(LCUpdaterResolveSourceTarget(matrix, nil, nil).state ==
                            LCUpdaterTargetStateInstall,
                        @"not installed yields install");
    failures += LCCheck(LCUpdaterResolveSourceTarget(matrix, @"1.9", nil).state ==
                            LCUpdaterTargetStateUpdate,
                        @"older installed version yields update");
    failures += LCCheck(LCUpdaterResolveSourceTarget(matrix, @"2.0", @"3").state ==
                            LCUpdaterTargetStateCurrent,
                        @"equal installed identity yields current/reinstall");
    failures += LCCheck(LCUpdaterResolveSourceTarget(matrix, @"3.0", nil).state ==
                            LCUpdaterTargetStateInstall,
                        @"installed newer/different version is an install, not update or reinstall");
    failures += LCCheck(LCUpdaterResolveSourceTarget(matrix, @"2.0", @"2").state ==
                            LCUpdaterTargetStateUpdate,
                        @"same display version with a newer build is an update");

    LCUpdaterTargetIdentityForCandidate(matrix, matrix.candidates.firstObject);
    LCUpdaterTargetSource *identityOther =
        LCSource(@"https://other.example/apps.json", @"https://other.example/apps.json",
                 @[LCCandidate(@"2.0", @"3", LCDate(2),
                               @"https://cdn.example/matrix.ipa", NO)]);
    failures += LCCheck([LCUpdaterTargetIdentityForCandidate(matrix, matrix.candidates.firstObject)
                            isEqualToString:LCUpdaterResolveSourceTarget(matrix, nil, nil).targetIdentity] &&
                        ![LCUpdaterTargetIdentityForCandidate(matrix, matrix.candidates.firstObject)
                            isEqualToString:LCUpdaterTargetIdentityForCandidate(
                                identityOther, identityOther.candidates.firstObject)],
                        @"target identity includes source/version/build/download, not only version");

    // Metadata source selection is independent from the target and coherent.
    LCUpdaterTargetSource *targetNoMeta =
        LCSource(@"https://target.example/apps.json", @"https://target.example/apps.json",
                 @[LCCandidate(@"5.0", nil, LCDate(5),
                               @"https://cdn.example/target.ipa", NO)]);
    targetNoMeta.appName = @"Target App";
    targetNoMeta.developerName = @"Target Dev";
    targetNoMeta.iconURL = [NSURL URLWithString:@"https://target.example/icon.png"];
    LCUpdaterTargetSource *richMeta =
        LCSource(@"https://meta.example/apps.json", @"https://meta.example/apps.json",
                 @[LCCandidate(@"1.0", nil, LCDate(1),
                               @"https://cdn.example/meta.ipa", NO)]);
    richMeta.appName = @"Metadata App";
    richMeta.sourceName = @"Metadata Source";
    richMeta.developerName = @"Metadata Dev";
    richMeta.iconURL = [NSURL URLWithString:@"https://meta.example/icon.png"];
    richMeta.subtitle = @"Metadata subtitle";
    richMeta.appDescription = @"Metadata description";
    LCUpdaterTargetResolution *split = LCAggregate(@[targetNoMeta, richMeta], @"1.0", nil);
    failures += LCCheck(split.state == LCUpdaterTargetStateUpdate &&
                        [split.targetSourceKey isEqualToString:targetNoMeta.sourceKey] &&
                        [split.metadataSourceKey isEqualToString:richMeta.sourceKey] &&
                        [split.metadataName isEqualToString:@"Metadata App"] &&
                        [split.metadataDeveloperName isEqualToString:@"Metadata Dev"] &&
                        [split.metadataSubtitle isEqualToString:@"Metadata subtitle"] &&
                        [split.metadataAppDescription isEqualToString:@"Metadata description"] &&
                        [split.metadataIconURL isEqual:richMeta.iconURL],
                        @"metadata and target source can split while copying all metadata coherently");
    LCUpdaterAggregateDisplay *splitDisplay =
        LCUpdaterSynthesizeAggregateDisplay(split, @"Installed Fallback", @"com.installed.app");
    failures += LCCheck([splitDisplay.name isEqualToString:@"Metadata App"] &&
                        [splitDisplay.bundleIdentifier isEqualToString:@"com.installed.app"] &&
                        [splitDisplay.developerName isEqualToString:@"Metadata Dev"] &&
                        [splitDisplay.iconURL isEqual:richMeta.iconURL] &&
                        [splitDisplay.subtitle isEqualToString:@"Metadata subtitle"] &&
                        [splitDisplay.appDescription isEqualToString:@"Metadata description"] &&
                        [splitDisplay.sourceName isEqualToString:@"Metadata Source"] &&
                        [splitDisplay.sourceURL isEqual:richMeta.sourceURL] &&
                        splitDisplay.isGitHub == NO,
                        @"synthesized aggregate display carries coherent primary metadata for detail consumers");

    LCUpdaterTargetResolution *noMatch = LCAggregate(@[], @"2.0", nil);
    LCUpdaterAggregateDisplay *fallbackDisplay =
        LCUpdaterSynthesizeAggregateDisplay(noMatch, @"Installed Name", @"com.installed.app");
    failures += LCCheck([fallbackDisplay.name isEqualToString:@"Installed Name"] &&
                        [fallbackDisplay.bundleIdentifier isEqualToString:@"com.installed.app"] &&
                        fallbackDisplay.subtitle == nil &&
                        fallbackDisplay.appDescription == nil &&
                        fallbackDisplay.sourceName == nil,
                        @"aggregate display falls back to installed identity without inventing metadata");

    LCUpdaterTargetSource *noDescTarget =
        LCSource(@"https://a-target.example/apps.json", @"https://a-target.example/apps.json",
                 @[LCCandidate(@"5.0", nil, LCDate(5),
                               @"https://cdn.example/a-target.ipa", NO)]);
    noDescTarget.appName = @"Target";
    noDescTarget.developerName = @"Target only";
    LCUpdaterTargetSource *noDescOther =
        LCSource(@"https://z-other.example/apps.json", @"https://z-other.example/apps.json",
                 @[LCCandidate(@"1.0", nil, LCDate(1),
                               @"https://cdn.example/z-other.ipa", NO)]);
    noDescOther.appName = @"Other";
    noDescOther.developerName = @"Other Dev";
    noDescOther.iconURL = [NSURL URLWithString:@"https://z-other.example/icon.png"];
    LCUpdaterTargetResolution *noDescriptions =
        LCAggregate(@[noDescOther, noDescTarget], @"1.0", nil);
    failures += LCCheck([noDescriptions.metadataSourceKey isEqualToString:noDescTarget.sourceKey],
                        @"without any description metadata prefers the target source");

    LCUpdaterTargetSource *noTargetLexZ =
        LCSource(@"https://z.example/no-versions.json", @"https://z.example/no-versions.json", @[]);
    LCUpdaterTargetSource *noTargetLexA =
        LCSource(@"https://a.example/no-versions.json", @"https://a.example/no-versions.json", @[]);
    LCUpdaterTargetResolution *lexicalMetadata =
        LCAggregate(@[noTargetLexZ, noTargetLexA], nil, nil);
    failures += LCCheck(lexicalMetadata.state == LCUpdaterTargetStateNoInstallableVersion &&
                        [lexicalMetadata.metadataSourceKey isEqualToString:noTargetLexA.sourceKey],
                        @"without target or descriptions metadata uses lexical source key");

    LCUpdaterTargetSource *tieMetaTarget =
        LCSource(@"https://z-meta.example/apps.json", @"https://z-meta.example/apps.json",
                 @[LCCandidate(@"5.0", nil, LCDate(5),
                               @"https://cdn.example/z-meta.ipa", NO)]);
    tieMetaTarget.subtitle = @"Subtitle";
    LCUpdaterTargetSource *tieMetaOther =
        LCSource(@"https://a-meta.example/apps.json", @"https://a-meta.example/apps.json",
                 @[LCCandidate(@"1.0", nil, LCDate(1),
                               @"https://cdn.example/a-meta.ipa", NO)]);
    tieMetaOther.subtitle = @"Subtitle";
    LCUpdaterTargetResolution *metadataTie =
        LCAggregate(@[tieMetaOther, tieMetaTarget], @"1.0", nil);
    failures += LCCheck([metadataTie.metadataSourceKey isEqualToString:tieMetaTarget.sourceKey],
                        @"equal populated metadata ties prefer the target source");

    LCUpdaterTargetSource *fileRejected =
        LCSource(@"https://file-reject.example/apps.json", @"https://file-reject.example/apps.json",
                 @[LCCandidate(@"1.0", nil, LCDate(1),
                               @"file:///tmp/local.ipa", NO)]);
    failures += LCCheck(LCUpdaterResolveSourceTarget(fileRejected, nil, nil).state ==
                            LCUpdaterTargetStateDownloadUnavailable,
                        @"scheme policy rejection is carried through target resolution");

    LCUpdaterTargetSource *signedSource =
        LCSource(@"https://user:pass@source.example/apps.json?token=secret",
                 @"https://user:pass@source.example/apps.json?token=secret",
                 @[LCCandidate(@"1.0", nil, LCDate(1),
                               @"https://cdn.example/app.ipa?signature=signed-secret", NO)]);
    NSString *signedIdentity =
        LCUpdaterTargetIdentityForCandidate(signedSource, signedSource.candidates.firstObject);
    LCUpdaterTargetResolution *signedResolution =
        LCUpdaterResolveSourceTarget(signedSource, nil, nil);
    failures += LCCheck([signedIdentity hasPrefix:@"target-sha256:"] &&
                        signedIdentity.length == @"target-sha256:".length + 64 &&
                        ![signedIdentity containsString:@"secret"] &&
                        ![signedIdentity containsString:@"pass"] &&
                        ![signedResolution.targetSourceKey containsString:@"secret"] &&
                        ![signedResolution.targetSourceKey containsString:@"pass"],
                        @"target identity/source key embed no credentials");

    LCUpdaterTargetSource *ghSource =
        LCSource(@"gh:Owner/Repo", @"https://github.com/Owner/Repo",
                 @[LCCandidate(@"1.0", nil, LCDate(1),
                               @"https://cdn.example/gh.ipa", NO)]);
    ghSource.isGitHub = YES;
    ghSource.gitHubFullName = @"Owner/Repo";
    LCUpdaterTargetResolution *ghResolution =
        LCUpdaterResolveSourceTarget(ghSource, nil, nil);
    failures += LCCheck([ghResolution.targetSourceKey isEqualToString:@"gh:owner/repo"] &&
                        [ghResolution.metadataSourceKey isEqualToString:@"gh:owner/repo"],
                        @"GitHub source keys normalize to lowercase");

    ghSource.bundleIdentifier = @" com.example.gh ";
    failures += LCCheck(
        [ghSource.bundleIdentifier isEqualToString:@"com.example.gh"] &&
        [LCUpdaterResolveSourceTarget(ghSource, nil, nil)
            .metadataBundleIdentifier isEqualToString:@"com.example.gh"],
        @"target bundle IDs are trimmed");
    failures += LCCheck(LCUpdaterVersionMatchesInstalled(@"v3.0.8", nil, @"3.0.8", @"3.0.8"),
                        @"v-prefix equal version, unknown candidate build = current");
    failures += LCCheck(LCUpdaterVersionMatchesInstalled(@"3.0.8", @"3.0.8", @"3.0.8", nil),
                        @"equal version, unknown installed build = current");
    failures += LCCheck(!LCUpdaterVersionMatchesInstalled(@"3.0.8", @"45", @"3.0.8", @"44"),
                        @"known different builds differ");

    // Release alias: installed asset variant is current, the
    // other variant of the same tag still reports an update.
    {
        NSString *assetA =
            @"https://github.com/owner/repo/releases/download/v1.2.7/App-A.ipa";
        NSString *assetB =
            @"https://github.com/owner/repo/releases/download/v1.2.7/App-B.ipa";
        LCUpdaterRecordInstalledReleaseAlias(
            @"com.example.alias-target", @"gh:owner/repo",
            @"1.2.7", nil, assetA, @"1.1.5", @"42");
        LCUpdaterTargetSource *aliasSourceA =
            LCSource(@"gh:owner/repo",
                     @"https://github.com/owner/repo",
                     @[LCCandidate(@"1.2.7", nil, LCDate(1),
                                   assetA, NO)]);
        aliasSourceA.isGitHub = YES;
        aliasSourceA.gitHubFullName = @"owner/repo";
        LCUpdaterTargetSource *aliasSourceB =
            LCSource(@"gh:owner/repo",
                     @"https://github.com/owner/repo",
                     @[LCCandidate(@"1.2.7", nil, LCDate(1),
                                   assetB, NO)]);
        aliasSourceB.isGitHub = YES;
        aliasSourceB.gitHubFullName = @"owner/repo";
        failures += LCCheck(
            LCUpdaterResolveSourceTargetForInstalledBundle(
                aliasSourceA, @"com.example.alias-target",
                @"1.1.5", @"42").state ==
                LCUpdaterTargetStateCurrent,
            @"alias suppresses installed asset variant");
        failures += LCCheck(
            LCUpdaterResolveSourceTargetForInstalledBundle(
                aliasSourceB, @"com.example.alias-target",
                @"1.1.5", @"42").state ==
                LCUpdaterTargetStateUpdate,
            @"alias does not suppress other asset variant");
        // Both variants in ONE source (the aggregate shape):
        // the installed variant B must win the tie over the
        // lexical-first variant A, or the installed release
        // re-reports as an update to the wrong variant.
        LCUpdaterRecordInstalledReleaseAlias(
            @"com.example.alias-target", @"gh:owner/repo",
            @"1.2.7", nil, assetA, @"1.2.7", nil);
        LCUpdaterRecordInstalledReleaseAlias(
            @"com.example.alias-target", @"gh:owner/repo",
            @"1.2.7", nil, assetB, @"1.1.5", @"42");
        LCUpdaterTargetSource *aliasBoth =
            LCSource(@"gh:owner/repo",
                     @"https://github.com/owner/repo",
                     @[LCCandidate(@"1.2.7", nil, LCDate(1),
                                   assetA, NO),
                       LCCandidate(@"1.2.7", nil, LCDate(1),
                                   assetB, NO)]);
        aliasBoth.isGitHub = YES;
        aliasBoth.gitHubFullName = @"owner/repo";
        LCUpdaterTargetResolution *bothResolution =
            LCUpdaterResolveSourceTargetForInstalledBundle(
                aliasBoth, @"com.example.alias-target",
                @"1.1.5", @"42");
        failures += LCCheck(
            bothResolution.state ==
                LCUpdaterTargetStateCurrent &&
            [bothResolution.targetCandidate.downloadURL
                .absoluteString isEqualToString:assetB],
            @"alias-current variant wins same-tag tie");
        // A strictly newer declared candidate still reports
        // its update over the alias-current variant.
        LCUpdaterTargetSource *aliasNewer =
            LCSource(@"gh:owner/repo",
                     @"https://github.com/owner/repo",
                     @[LCCandidate(@"1.2.7", nil, LCDate(1),
                                   assetB, NO),
                       LCCandidate(@"1.2.8", nil, LCDate(2),
                                   @"https://github.com/owner/repo/releases/download/v1.2.8/App-B.ipa",
                                   NO)]);
        aliasNewer.isGitHub = YES;
        aliasNewer.gitHubFullName = @"owner/repo";
        failures += LCCheck(
            LCUpdaterResolveSourceTargetForInstalledBundle(
                aliasNewer, @"com.example.alias-target",
                @"1.1.5", @"42").state ==
                LCUpdaterTargetStateUpdate,
            @"newer tag still updates over alias-current variant");
        // Declared tags below the internal version (dev tags
        // wrapping a higher internal version): a strictly
        // newer declared tag than the alias-current one is
        // an update even though installed > declared.
        NSString *devAsset4 =
            @"https://github.com/owner/repo/releases/download/v0.1-dev.4/App.ipa";
        LCUpdaterRecordInstalledReleaseAlias(
            @"com.example.alias-target", @"gh:owner/repo",
            @"v0.1-dev.4", nil, devAsset4, @"2.0.4", @"52");
        LCUpdaterTargetSource *devTags =
            LCSource(@"gh:owner/repo",
                     @"https://github.com/owner/repo",
                     @[LCCandidate(@"v0.1-dev.4", nil, LCDate(1),
                                   devAsset4, NO),
                       LCCandidate(@"v0.1-dev.5", nil, LCDate(2),
                                   @"https://github.com/owner/repo/releases/download/v0.1-dev.5/App.ipa",
                                   NO)]);
        devTags.isGitHub = YES;
        devTags.gitHubFullName = @"owner/repo";
        failures += LCCheck(
            LCUpdaterResolveSourceTargetForInstalledBundle(
                devTags, @"com.example.alias-target",
                @"2.0.4", @"52").state ==
                LCUpdaterTargetStateUpdate,
            @"newer dev tag below internal version updates");
        LCUpdaterRecordInstalledReleaseAlias(
            @"com.example.alias-target", @"gh:owner/repo",
            @"v0.1-dev.4", nil, devAsset4, @"v0.1-dev.4", nil);
        // Clear the recorded alias again (actual == declared).
        LCUpdaterRecordInstalledReleaseAlias(
            @"com.example.alias-target", @"gh:owner/repo",
            @"1.2.7", nil, assetB, @"1.2.7", nil);
    }

    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.1.5", nil, @"v1.2.7", nil,
                                        @"v1.2.7")
            isEqualToString:@"1.1.5 (v1.2.7)"],
        @"alias current shows actual with tag");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.2.7", nil, @"v1.2.7", nil,
                                        @"v1.2.7")
            isEqualToString:@"v1.2.7"],
        @"equal current shows declared only");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(nil, nil, @"1.2.7", nil, nil)
            isEqualToString:@"1.2.7"],
        @"unknown installed falls back to declared");
    // Canonical equality: respellings Current treats as the
    // same version must not render as an alias.
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.2", nil, @"1.2.0", nil,
                                        @"1.2.0")
            isEqualToString:@"1.2.0"],
        @"trailing zero component is not an alias");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"01.2.7", nil, @"1.2.7", nil,
                                        @"1.2.7")
            isEqualToString:@"1.2.7"],
        @"leading zero component is not an alias");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"v1.2.7", nil, @"1.2.7", nil,
                                        @"1.2.7")
            isEqualToString:@"1.2.7"],
        @"installed v-prefix is not an alias");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"2.0:beta", nil, @"2.0-Beta",
                                        nil, @"2.0-Beta")
            isEqualToString:@"2.0-Beta"],
        @"suffix respelling is not an alias");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"  ", nil, @"1.2.7", nil, nil)
            isEqualToString:@"1.2.7"],
        @"whitespace installed falls back to declared");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@" 1.1.5 ", nil, @" v1.2.7 ",
                                        nil, @"v1.2.7")
            isEqualToString:@"1.1.5 (v1.2.7)"],
        @"alias display trims both sides");
    // Bracket is the plain declared version, never the full
    // displayVersion with nested build/asset/prerelease text.
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(
            @"1.1.5", nil, @"v1.2.7", nil,
            @"v1.2.7 (456) · App.ipa · Pre-release")
            isEqualToString:@"1.1.5 (v1.2.7)"],
        @"alias bracket is plain declared, not displayVersion");
    // Build-only alias: the actual build is what is installed,
    // the declared build must not pose as it.
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.2.7", @"100", @"v1.2.7",
                                        @"456", @"v1.2.7 (456)")
            isEqualToString:@"1.2.7 (100) [v1.2.7 (456)]"],
        @"build-only alias shows actual build");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.2.7", @"042", @"1.2.7",
                                        @"42", @"1.2.7 (42)")
            isEqualToString:@"1.2.7 (42)"],
        @"canonically equal builds are not an alias");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.2.7", @"20a", @"1.2.7",
                                        @"20b", @"1.2.7 (20b)")
            isEqualToString:@"1.2.7 (20b)"],
        @"numeric build suffix respelling is not an alias");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.2.7", nil, @"1.2.7",
                                        @"456", @"1.2.7 (456)")
            isEqualToString:@"1.2.7 (456)"],
        @"unknown installed build falls back to declared");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.1.5", @"42", @"v1.2.7",
                                        @"456", @"v1.2.7 (456)")
            isEqualToString:@"1.1.5 (42) [v1.2.7 (456)]"],
        @"version and build alias shows both builds");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.1.5", @"42", @"v1.2.7",
                                        @"42", @"v1.2.7 (42)")
            isEqualToString:@"1.1.5 (v1.2.7)"],
        @"version alias with equal builds omits builds");
    failures += LCCheck(
        [LCUpdaterCurrentVersionDisplay(@"1.1.5", @"42", @"v1.2.7",
                                        nil, @"v1.2.7")
            isEqualToString:@"1.1.5 (42) (v1.2.7)"],
        @"version alias shows one-sided actual build");

    // Listing identity predicate behind the claim index.
    failures += LCCheck(
        LCUpdaterListingIdentityMatches(@"gh:owner/repo", @"App",
                                        @"com.example.app",
                                        @"gh:owner/repo", @"app",
                                        @" COM.EXAMPLE.APP "),
        @"listing identity matches name/bundle case-insensitively");
    failures += LCCheck(
        !LCUpdaterListingIdentityMatches(@"gh:owner/repo", @"App",
                                         @"com.example.app",
                                         @"gh:other/repo", @"App",
                                         @"com.example.app"),
        @"listing identity requires same source key");
    failures += LCCheck(
        !LCUpdaterListingIdentityMatches(@"", @"App", @"com.example.app",
                                         @"", @"App", @"com.example.app"),
        @"listing identity requires non-empty source key");
    failures += LCCheck(
        LCUpdaterListingIdentityMatches(@"https://example.com/s.json",
                                        nil, nil,
                                        @"https://example.com/s.json",
                                        @"App", nil),
        @"listing identity empty name/bundle wildcards");
    failures += LCCheck(
        !LCUpdaterListingIdentityMatches(@"https://example.com/s.json",
                                         @"App", @"com.example.a",
                                         @"https://example.com/s.json",
                                         @"App", @"com.example.b"),
        @"listing identity requires same bundle when present");
    // LRU order behind per-snapshot match indexes: alternating
    // two snapshots keeps both, no rebuild thrash.
    // Same tag, plain + variant assets: the plain release
    // asset is the update target, never a lexical-first
    // diagnostic/variant asset.
    {
        NSString *plain =
            @"https://github.com/owner/repo/releases/download/beta-9/App-2.0.11-beta9.ipa";
        NSString *diag =
            @"https://github.com/owner/repo/releases/download/beta-9/App-2.0.11-beta9-A13-layout-diag-unsigned.ipa";
        NSString *redirect =
            @"https://github.com/owner/repo/releases/download/beta-9/App-2.0.11-beta9-A13-h12-redirect-unsigned.ipa";
        for (NSArray<NSString *> *assets in
             @[@[plain, diag, redirect],
               @[redirect, diag, plain]]) {
            NSMutableArray *candidates =
                [NSMutableArray array];
            for (NSString *asset in assets) {
                [candidates addObject:
                    LCCandidate(@"beta-9", nil, LCDate(9),
                                asset, NO)];
            }
            LCUpdaterTargetSource *multi =
                LCSource(@"gh:owner/repo",
                         @"https://github.com/owner/repo",
                         candidates);
            multi.isGitHub = YES;
            multi.gitHubFullName = @"owner/repo";
            LCUpdaterTargetResolution *res =
                LCUpdaterResolveSourceTarget(multi,
                                             @"beta-7", nil);
            failures += LCCheck(
                res.state == LCUpdaterTargetStateUpdate &&
                [res.targetCandidate.downloadURL
                    .absoluteString isEqualToString:plain],
                @"same-tag multi-asset target is plain asset");
        }
    }
    NSArray<NSNumber *> *order = LCUpdaterLRUTouchedOrder(nil, @1, 4);
    order = LCUpdaterLRUTouchedOrder(order, @2, 4);
    order = LCUpdaterLRUTouchedOrder(order, @1, 4);
    failures += LCCheck([order isEqual:@[@1, @2]],
                        @"lru alternating keeps both snapshots");
    order = LCUpdaterLRUTouchedOrder(order, @2, 4);
    failures += LCCheck([order isEqual:@[@2, @1]],
                        @"lru touch moves to front");
    order = LCUpdaterLRUTouchedOrder(@[@1, @2, @3, @4], @5, 4);
    failures += LCCheck([order isEqual:@[@5, @1, @2, @3]],
                        @"lru evicts least recent past capacity");
    failures += LCCheck(
        [LCUpdaterLRUTouchedOrder(@[@1, @1, @2], @2, 4)
            isEqual:@[@2, @1]],
        @"lru collapses duplicates");
    failures += LCCheck(
        LCUpdaterLRUTouchedOrder(@[@1], @2, 0).count == 0,
        @"lru zero capacity keeps none");
    return failures == 0 ? 0 : 1;
}
