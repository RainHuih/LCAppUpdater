// LCAppUpdater — neutral adapter from display source models to target policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTargetAdapter.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterReleaseAliasPolicy.h"

NSString *LCUpdaterTargetSourceKeyForSourceApp(LCSourceApp *sourceApp) {
    // Canonicalizing the source URL (parse + segment joins +
    // alias normalization) ran 3-4x per cell configure for
    // a result that only depends on the source spelling.
    // Cache by spelling; NSCache is thread-safe (background
    // filter compute calls this too).
    static NSCache<NSString *, NSString *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [[NSCache alloc] init];
        cache.countLimit = 512;
    });
    NSString *cacheKey = sourceApp.isGitHub
        ? [@"gh:" stringByAppendingString:
            sourceApp.gitHubFullName ?: @""]
        : [@"url:" stringByAppendingString:
            sourceApp.sourceURL.absoluteString ?: @""];
    NSString *cached = [cache objectForKey:cacheKey];
    if (cached) {
        return cached;
    }
    NSString *key;
    if (sourceApp.isGitHub) {
        key = LCUpdaterGitHubSourceKey(sourceApp.gitHubFullName) ?: @"";
    } else {
        // Alias-normalized space: http/https, www, proxy and
        // raw-mirror spellings of one JSON source are one source
        // for attribution and grouping.
        key = LCUpdaterReleaseAliasNormalizedSourceKey(
            LCUpdaterCanonicalArchiveURLString(sourceApp.sourceURL))
            ?: @"";
    }
    [cache setObject:key forKey:cacheKey];
    return key;
}

LCUpdaterTargetSource *LCUpdaterTargetSourceFromSourceApp(LCSourceApp *sourceApp) {
    LCUpdaterTargetSource *source = [[LCUpdaterTargetSource alloc] init];
    source.sourceKey = LCUpdaterTargetSourceKeyForSourceApp(sourceApp);
    source.sourceName = sourceApp.sourceName ?: @"";
    source.appName = sourceApp.name;
    source.bundleIdentifier = sourceApp.bundleIdentifier;
    source.developerName = sourceApp.developerName;
    source.iconURL = sourceApp.iconURL;
    source.subtitle = sourceApp.subtitle;
    source.appDescription = sourceApp.appDescription;
    source.sourceURL = sourceApp.sourceURL;
    source.isGitHub = sourceApp.isGitHub;
    source.gitHubFullName = sourceApp.gitHubFullName;
    source.originalSource = sourceApp;
    NSMutableArray<LCUpdaterTargetCandidate *> *candidates = [NSMutableArray array];
    for (LCSourceVersion *version in sourceApp.versions ?: @[]) {
        LCUpdaterTargetCandidate *candidate = [[LCUpdaterTargetCandidate alloc] init];
        candidate.version = version.version ?: @"";
        candidate.buildVersion = version.buildVersion;
        candidate.releaseDate = version.releaseDate;
        candidate.downloadURL = version.downloadURL;
        candidate.downloadPolicy = LCUpdaterEvaluateArchiveDownloadURL(version.downloadURL,
                                                                       version.sourceURL ?: sourceApp.sourceURL,
                                                                       sourceApp.isGitHub);
        candidate.downloadRejected = version.downloadRejected;
        candidate.originalVersion = version;
        [candidates addObject:candidate];
    }
    source.candidates = candidates;
    return source;
}
