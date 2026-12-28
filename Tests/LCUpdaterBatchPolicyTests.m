// LCAppUpdater — macOS tests for clipboard source import/export,
// batch auto-link classification, and notification dedupe policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterBatchPolicy.h"

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCCheck(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

int main(void) {
    int failures = 0;

    // Single-candidate validation.
    NSDictionary *json = LCUpdaterSourceEntryFromString(
        @"https://example.com/apps.json");
    failures += LCCheck(
        [json[LCUpdaterSourceEntryKindKey]
            isEqualToString:LCUpdaterSourceEntryKindJSON],
        @"https URL parses as JSON source");
    NSDictionary *repo = LCUpdaterSourceEntryFromString(@"Owner/Repo");
    failures += LCCheck(
        [repo[LCUpdaterSourceEntryKindKey]
            isEqualToString:LCUpdaterSourceEntryKindGitHub] &&
        [repo[LCUpdaterSourceEntryValueKey] isEqualToString:@"Owner/Repo"],
        @"owner/repo parses as GitHub source");
    NSDictionary *repoURL = LCUpdaterSourceEntryFromString(
        @"https://github.com/Owner/Repo.git");
    failures += LCCheck(
        [repoURL[LCUpdaterSourceEntryKeyKey]
            isEqualToString:repo[LCUpdaterSourceEntryKeyKey]],
        @"github.com repo URL dedupes with owner/repo");
    failures += LCCheck(
        LCUpdaterSourceEntryFromString(
            @"https://github.com/Owner/Repo/releases") == nil,
        @"deep github.com path is invalid, not truncated");
    failures += LCCheck(
        LCUpdaterSourceEntryFromString(@"ftp://example.com/apps.json") == nil,
        @"non-http scheme is invalid");
    failures += LCCheck(
        LCUpdaterSourceEntryFromString(@"not a source") == nil,
        @"free text is invalid");
    failures += LCCheck(
        LCUpdaterSourceEntryFromString(@"-bad/repo") == nil,
        @"invalid owner is rejected");

    // Plain-lines parsing with duplicates and junk.
    LCUpdaterSourceListParseResult *plain = LCUpdaterParseSourceListText(
        @"https://example.com/apps.json\n"
        @"Owner/Repo\n"
        @"# comment\n"
        @"garbage!!\n"
        @"https://EXAMPLE.com/apps.json/\n");
    failures += LCCheck(plain.entries.count == 3 && plain.invalidCount == 1,
                        @"plain lines parse with invalid counted");
    LCUpdaterSourceListParseResult *decorated = LCUpdaterParseSourceListText(
        @"- https://example.com/apps.json # main source\n"
        @"* Owner/Repo\n");
    failures += LCCheck(decorated.entries.count == 2 &&
                        decorated.invalidCount == 0,
                        @"list decoration and trailing comment are ignored");
    LCUpdaterSourceListClassification *classified =
        LCUpdaterClassifySourceEntries(plain.entries, [NSSet set]);
    failures += LCCheck(classified.addedEntries.count == 2 &&
                        classified.duplicateCount == 1,
                        @"within-import duplicate is deduped");

    // Dedupe against existing sources.
    NSString *existingKey = LCUpdaterSourceEntryKey(
        LCUpdaterSourceEntryKindGitHub, @"owner/repo");
    LCUpdaterSourceListClassification *againstExisting =
        LCUpdaterClassifySourceEntries(plain.entries,
                                       [NSSet setWithObject:existingKey]);
    failures += LCCheck(againstExisting.addedEntries.count == 1 &&
                        againstExisting.duplicateCount == 2,
                        @"existing source counts as duplicate");

    // JSON array of strings and objects.
    LCUpdaterSourceListParseResult *jsonArray = LCUpdaterParseSourceListText(
        @"[\"https://example.com/a.json\","
        @" {\"url\": \"https://example.com/b.json\"},"
        @" {\"owner\": \"acme\", \"repo\": \"app\"},"
        @" {\"fullName\": \"acme/other\"}, 42]");
    failures += LCCheck(jsonArray.entries.count == 4 &&
                        jsonArray.invalidCount == 1,
                        @"JSON array strings/objects parse");

    // Config-backup shape.
    LCUpdaterSourceListParseResult *backup = LCUpdaterParseSourceListText(
        @"{\"preferences\": {"
        @"\"LCAltStoreSourceURLs\": [\"https://example.com/a.json\"],"
        @"\"LCAppUpdaterGitHubRepos\": [{\"owner\": \"acme\", \"repo\": \"app\"}]}}");
    failures += LCCheck(backup.entries.count == 2 && backup.invalidCount == 0,
                        @"config backup shape parses");

    // Export round-trips through the parser.
    NSString *exported = LCUpdaterSourceListExportText(
        @[@"https://example.com/apps.json"], @[@"Owner/Repo"]);
    LCUpdaterSourceListParseResult *roundTrip =
        LCUpdaterParseSourceListText(exported);
    failures += LCCheck(roundTrip.entries.count == 2 &&
                        roundTrip.invalidCount == 0,
                        @"export text round-trips");

    // Import cap: excess entries truncate with a count,
    // never parse/canonicalize without bound.
    NSMutableString *many = [NSMutableString string];
    for (NSUInteger i = 0; i < LCUpdaterSourceListMaxEntries + 25; i++) {
        [many appendFormat:@"https://example.com/%lu.json\n",
            (unsigned long)i];
    }
    LCUpdaterSourceListParseResult *capped =
        LCUpdaterParseSourceListText(many);
    failures += LCCheck(
        capped.entries.count == LCUpdaterSourceListMaxEntries &&
        capped.truncatedCount > 0,
        @"source list import caps entries with truncated count");
    // Truncated count is the remaining unexamined lines,
    // not a token +1: 25 lines past the cap count as 25.
    NSMutableArray<NSString *> *capLines = [NSMutableArray array];
    for (NSUInteger i = 0;
         i < LCUpdaterSourceListMaxEntries + 25; i++) {
        [capLines addObject:[NSString stringWithFormat:
            @"https://example.invalid/%lu.json",
            (unsigned long)i]];
    }
    LCUpdaterSourceListParseResult *capCounted =
        LCUpdaterParseSourceListText(
            [capLines componentsJoinedByString:@"\n"]);
    failures += LCCheck(
        capCounted.entries.count ==
            LCUpdaterSourceListMaxEntries &&
        capCounted.truncatedCount == 25,
        @"truncated count equals remaining lines");

    // Auto-link classification: one exact, one ambiguous, one
    // no-match, one already linked; duplicate candidate from the
    // same source is not ambiguity.
    NSArray *candidates = @[
        @{@"bundleID": @"com.example.one", @"key": @"json:a|one",
          @"binding": @{@"kind": @"json"}},
        @{@"bundleID": @"COM.EXAMPLE.ONE", @"key": @"json:a|one",
          @"binding": @{@"kind": @"json"}},
        @{@"bundleID": @"com.example.two", @"key": @"json:a|two",
          @"binding": @{@"kind": @"json"}},
        @{@"bundleID": @"com.example.two", @"key": @"github:acme/two",
          @"binding": @{@"kind": @"github"}},
        @{@"bundleID": @"com.example.four", @"key": @"github:acme/four",
          @"binding": @{@"kind": @"github"}},
    ];
    LCUpdaterAutoLinkPlan *plan = LCUpdaterPlanAutoLinks(
        @[@"com.example.one", @"com.example.two", @"com.example.three",
          @"com.example.four"],
        candidates,
        [NSSet setWithObject:@"com.example.four"]);
    failures += LCCheck(plan.links.count == 1 &&
                        [plan.links.firstObject[@"bundleID"]
                            isEqualToString:@"com.example.one"],
                        @"single exact match links");
    failures += LCCheck(plan.ambiguousCount == 1,
                        @"multiple distinct sources are ambiguous");
    failures += LCCheck(plan.noMatchCount == 1,
                        @"no candidate counts as no match");
    failures += LCCheck(plan.alreadyLinkedCount == 1,
                        @"already linked is never overwritten");

    // Notification dedupe.
    NSString *fingerprint = LCUpdaterUpdateSetFingerprint(
        @[@"app:b|2", @"app:a|1", @"app:a|1"]);
    failures += LCCheck(
        [fingerprint isEqualToString:@"7:app:a|17:app:b|2"] &&
        ![LCUpdaterUpdateSetFingerprint(@[@"a\nb"])
            isEqualToString:LCUpdaterUpdateSetFingerprint(@[@"a", @"b"])],
        @"fingerprint is order-free and deduped");
    failures += LCCheck(
        LCUpdaterShouldNotifyUpdateSet(YES, @[@"app:a|1"], nil),
        @"new set notifies when enabled");
    failures += LCCheck(
        !LCUpdaterShouldNotifyUpdateSet(YES, @[@"app:a|1"],
            LCUpdaterUpdateSetFingerprint(@[@"app:a|1"])),
        @"same set does not renotify");
    failures += LCCheck(
        !LCUpdaterShouldNotifyUpdateSet(NO, @[@"app:a|1"], nil),
        @"disabled never notifies");
    failures += LCCheck(
        !LCUpdaterShouldNotifyUpdateSet(YES, @[], nil),
        @"empty set never notifies");

    // Per-app ignore migration: legacy per-version records become
    // whole-app ignores (version threshold dropped), current
    // per-app records win, malformed records drop.
    NSDictionary *migrated = LCUpdaterMergedIgnoredApps(
        @{@" Com.Example.Current ": @{@"appName": @"Current"},
          @"com.example.both": @{@"appName": @"New Name"},
          @"": @{@"appName": @"No Bundle"},
          @"com.example.bad": @42},
        @{@"com.example.legacy": @{@"version": @"2.0",
                                    @"buildVersion": @"100",
                                    @"appName": @"Legacy"},
          @"COM.EXAMPLE.BOTH": @{@"version": @"1.0",
                                  @"appName": @"Old Name"},
          @"com.example.noversion": @{@"appName": @"Never Valid"},
          @"com.example.emptyversion": @{@"version": @""}});
    failures += LCCheck(
        [migrated[@"com.example.legacy"][@"appName"] isEqual:@"Legacy"],
        @"legacy per-version ignore migrates to per-app");
    failures += LCCheck(
        [migrated[@"com.example.current"][@"appName"] isEqual:@"Current"],
        @"current per-app ignore kept, key normalized");
    failures += LCCheck(
        [migrated[@"com.example.both"][@"appName"] isEqual:@"New Name"],
        @"current entry wins over legacy on conflict");
    failures += LCCheck(
        migrated.count == 3 && !migrated[@"com.example.noversion"] &&
            !migrated[@"com.example.emptyversion"] &&
            !migrated[@"com.example.bad"],
        @"malformed ignore records dropped");
    failures += LCCheck(
        LCUpdaterMergedIgnoredApps(nil, nil).count == 0,
        @"no ignore records merge to empty");

    // Recommended sources: the exact built-in list, in order, every
    // URL parsing as a JSON source (the raw.githubusercontent.com
    // one included — it is not a GitHub repo source).
    NSArray<NSDictionary<NSString *, NSString *> *> *recommended =
        LCUpdaterRecommendedSources();
    NSArray<NSArray<NSString *> *> *expectedRecommended = @[
        @[@"SideStore Community",
          @"https://community-apps.sidestore.io/sidecommunity.json"],
        @[@"AltGallery",
          @"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json"],
        @[@"CyPwn", @"https://ipa.cypwn.xyz/cypwn.json"],
        @[@"Quantum Source++",
          @"https://quarksources.github.io/quantumsource++.json"],
        @[@"WuXu", @"https://wuxu1.github.io/wuxu-complete-plus.json"],
        @[@"OneDuo", @"https://dl.oneduo.app/source.json"],
        @[@"AltSource",
          @"https://raw.githubusercontent.com/vaeann/AltSource/main/apps-all.json"],
    ];
    BOOL recommendedMatches = recommended.count == expectedRecommended.count;
    NSMutableArray<NSDictionary *> *recommendedEntries = [NSMutableArray array];
    for (NSUInteger i = 0; i < recommended.count && recommendedMatches; i++) {
        NSDictionary<NSString *, NSString *> *source = recommended[i];
        recommendedMatches =
            [source[LCUpdaterRecommendedSourceNameKey]
                isEqualToString:expectedRecommended[i][0]] &&
            [source[LCUpdaterRecommendedSourceURLKey]
                isEqualToString:expectedRecommended[i][1]];
        NSDictionary *entry = LCUpdaterSourceEntryFromString(
            source[LCUpdaterRecommendedSourceURLKey]);
        recommendedMatches = recommendedMatches &&
            [entry[LCUpdaterSourceEntryKindKey]
                isEqualToString:LCUpdaterSourceEntryKindJSON];
        if (entry) {
            [recommendedEntries addObject:entry];
        }
    }
    failures += LCCheck(recommendedMatches,
                        @"recommended sources are the exact built-in list");
    // Add All dedupe: none configured -> all seven are new; one
    // already configured (host-case variant) -> six new, one dup.
    LCUpdaterSourceListClassification *addAll =
        LCUpdaterClassifySourceEntries(recommendedEntries, [NSSet set]);
    failures += LCCheck(addAll.addedEntries.count == 7 &&
                        addAll.duplicateCount == 0,
                        @"add all adds every recommended source once");
    NSString *cypwnKey = LCUpdaterSourceEntryKey(
        LCUpdaterSourceEntryKindJSON, @"https://IPA.CYPWN.XYZ/cypwn.json/");
    LCUpdaterSourceListClassification *addAllPartial =
        LCUpdaterClassifySourceEntries(recommendedEntries,
                                       [NSSet setWithObject:cypwnKey]);
    failures += LCCheck(addAllPartial.addedEntries.count == 6 &&
                        addAllPartial.duplicateCount == 1,
                        @"already-added recommended source dedupes");
    // Percent-encoded variants of a recommended URL (the Quantum
    // Source++ "++" is commonly copied as %2B%2B) are the same
    // source, while a reserved triplet stays a different URL.
    NSString *quantumKey = LCUpdaterSourceEntryKey(
        LCUpdaterSourceEntryKindJSON,
        @"https://quarksources.github.io/quantumsource++.json");
    failures += LCCheck(
        [quantumKey isEqualToString:LCUpdaterSourceEntryKey(
            LCUpdaterSourceEntryKindJSON,
            @"https://quarksources.github.io/quantumsource%2b%2B.json")] &&
        [cypwnKey isEqualToString:LCUpdaterSourceEntryKey(
            LCUpdaterSourceEntryKindJSON,
            @"https://ipa.cypwn.xyz/%63ypwn.json")] &&
        ![quantumKey isEqualToString:LCUpdaterSourceEntryKey(
            LCUpdaterSourceEntryKindJSON,
            @"https://quarksources.github.io/quantumsource%2F%2F.json")],
        @"percent-encoded recommended source dedupes, %2F stays distinct");

    // Configured-source dedupe keys use canonical identity
    // directly: a configured github.com/owner/repo-shaped JSON URL
    // (which batch-entry parsing reclassifies as a GitHub entry)
    // still dedupes its http/www spelling, and a non-http entry
    // can never false-match a canonical key.
    NSSet<NSString *> *configuredKeys = LCUpdaterExistingJSONSourceKeys(@[
        @"http://www.github.com/acme/apps",
        @"file:///tmp/local.json",
        @"ghraw:bebound/altgallery/master/all-apps-proxy.json",
    ]);
    failures += LCCheck(
        LCUpdaterJSONSourceIsConfigured(
            @"https://github.com/acme/apps/", configuredKeys) &&
        LCUpdaterJSONSourceIsConfigured(
            @"file:///tmp/local.json", configuredKeys) &&
        !LCUpdaterJSONSourceIsConfigured(
            @"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json",
            configuredKeys) &&
        !LCUpdaterJSONSourceIsConfigured(
            @"https://ipa.cypwn.xyz/cypwn.json", configuredKeys),
        @"configured JSON sources dedupe by canonical identity");
    failures += LCCheck(
        LCUpdaterJSONSourceIsConfigured(
            @"https://github.com/ACME/Apps/",
            LCUpdaterExistingJSONSourceKeys(
                @[@"http://www.github.com/Acme/apps"])) &&
        ![LCUpdaterCanonicalJSONSourceKey(
            @"https://ipa.cypwn.xyz:0/cypwn.json")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                @"https://ipa.cypwn.xyz/cypwn.json")] &&
        ![LCUpdaterCanonicalJSONSourceKey(
            @"https://raw.githubusercontent.com:0/bebound/AltGallery/master/all-apps-proxy.json")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(@"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json")] &&
        [LCUpdaterCanonicalJSONSourceKey(
            @"https://www.raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(@"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json")] &&
        [LCUpdaterCanonicalJSONSourceKey(
            @"https://www.cdn.jsdelivr.net/gh/bebound/AltGallery@master/all-apps-proxy.json")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(@"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json")],
        @"port 0 distinct, www raw/jsdelivr and bare-repo case dedupe");

    // Canonical source identity: spellings of the same source
    // share one key (the AltGallery duplicate: recommended raw URL
    // vs an earlier spelling of the same file).
    NSString *altGallery = LCUpdaterCanonicalJSONSourceKey(
        @"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json");
    failures += LCCheck(
        [altGallery isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"http://raw.githubusercontent.com/bebound/AltGallery/refs/heads/master/all-apps-proxy.json/")] &&
        [altGallery isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://github.com/bebound/AltGallery/raw/master/all-apps-proxy.json")] &&
        [altGallery isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://cdn.jsdelivr.net/gh/bebound/AltGallery@master/all-apps-proxy.json")] &&
        [altGallery isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://gh-proxy.example/https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json")] &&
        [altGallery isEqualToString:LCUpdaterSourceEntryKey(
            LCUpdaterSourceEntryKindJSON,
            @"https://github.com/bebound/AltGallery/raw/master/all-apps-proxy.json")],
        @"github raw spellings of one source dedupe");
    failures += LCCheck(
        [LCUpdaterCanonicalJSONSourceKey(@"https://www.Example.com:443/a//b/../apps.json#frag")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                @"http://example.com/a/apps.json")] &&
        [LCUpdaterCanonicalJSONSourceKey(@"https://example.com/apps.json?b=2&a=1")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                @"https://example.com/apps.json?a=1&b=2")] &&
        ![LCUpdaterCanonicalJSONSourceKey(@"https://example.com/apps.json?token=1")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                @"https://example.com/apps.json?token=2")] &&
        ![LCUpdaterCanonicalJSONSourceKey(@"https://example.com/Apps.json")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                @"https://example.com/apps.json")] &&
        LCUpdaterCanonicalJSONSourceKey(@"file:///tmp/apps.json") == nil &&
        LCUpdaterCanonicalJSONSourceKey(@"not a url") == nil,
        @"canonical key normalizes spelling, keeps path/query identity");

    // Merge existing duplicates on load: first spelling wins,
    // unknown entries preserved, exact local-file repeats merge.
    BOOL mergedChanged = NO;
    NSArray *mergedJSON = LCUpdaterMergedJSONSourceEntries(@[
        @"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json",
        @"https://github.com/bebound/AltGallery/raw/master/all-apps-proxy.json",
        @"http://ipa.cypwn.xyz/cypwn.json",
        @"https://ipa.cypwn.xyz/cypwn.json/",
        @"file:///tmp/local.json",
        @"file:///tmp/local.json",
        @42,
        @"https://example.com/other.json",
    ], &mergedChanged);
    failures += LCCheck(
        mergedChanged && mergedJSON.count == 5 &&
        [mergedJSON[0] isEqualToString:
            @"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json"] &&
        [mergedJSON[1] isEqualToString:
            @"https://ipa.cypwn.xyz/cypwn.json/"] &&
        [mergedJSON[3] isEqual:@42],
        @"stored duplicate sources merge on load, unknown preserved");
    BOOL cleanChanged = YES;
    NSArray *cleanJSON = LCUpdaterMergedJSONSourceEntries(
        @[@"https://example.com/a.json"], &cleanChanged);
    failures += LCCheck(!cleanChanged && cleanJSON.count == 1,
                        @"clean stored list is unchanged");
    BOOL reposChanged = NO;
    NSArray *mergedRepos = LCUpdaterMergedGitHubRepoEntries(@[
        @{@"owner": @"Acme", @"repo": @"App", @"displayName": @"App"},
        @{@"owner": @"acme", @"repo": @"app.git"},
        @{@"owner": @"acme", @"repo": @"other"},
        @"junk",
    ], &reposChanged);
    failures += LCCheck(
        reposChanged && mergedRepos.count == 3 &&
        [mergedRepos[0][@"displayName"] isEqualToString:@"App"] &&
        [mergedRepos[2] isEqualToString:@"junk"],
        @"stored duplicate repos merge on load, malformed preserved");

    // Canonical-key distinctions that must NOT merge: a tag vs a
    // same-named branch, a proxy outer query/userinfo/port, raw /
    // jsDelivr userinfo/port, repeated query keys in another
    // order, and a port that is only the other scheme's default.
    NSString *branchKey = LCUpdaterCanonicalJSONSourceKey(
        @"https://raw.githubusercontent.com/acme/app/refs/heads/v1/apps.json");
    failures += LCCheck(
        [branchKey isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://raw.githubusercontent.com/acme/app/v1/apps.json")] &&
        ![branchKey isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://raw.githubusercontent.com/acme/app/refs/tags/v1/apps.json")],
        @"refs/tags stays distinct from same-named branch");
    NSString *directKey = LCUpdaterCanonicalJSONSourceKey(
        @"https://example.com/apps.json");
    failures += LCCheck(
        [directKey isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://proxy.example/https://example.com/apps.json")] &&
        ![directKey isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://proxy.example/https://example.com/apps.json?token=1")] &&
        ![directKey isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://user@proxy.example/https://example.com/apps.json")] &&
        ![directKey isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://proxy.example:8443/https://example.com/apps.json")],
        @"proxy unwrap only without outer query/userinfo/port");
    failures += LCCheck(
        ![altGallery isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://user@raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json")] &&
        ![altGallery isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://raw.githubusercontent.com:8443/bebound/AltGallery/master/all-apps-proxy.json")] &&
        ![altGallery isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://user@cdn.jsdelivr.net/gh/bebound/AltGallery@master/all-apps-proxy.json")] &&
        ![altGallery isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            @"https://cdn.jsdelivr.net:8443/gh/bebound/AltGallery@master/all-apps-proxy.json")],
        @"raw/jsDelivr userinfo and port stay distinct");
    failures += LCCheck(
        ![LCUpdaterCanonicalJSONSourceKey(
            @"https://example.com/apps.json?a=1&a=2")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                @"https://example.com/apps.json?a=2&a=1")] &&
        [LCUpdaterCanonicalJSONSourceKey(
            @"https://example.com/apps.json?b=2&a=1")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                @"https://example.com/apps.json?a=1&b=2")],
        @"repeated query keys keep order, unique keys sort");
    failures += LCCheck(
        ![LCUpdaterCanonicalJSONSourceKey(@"https://example.com:80/apps.json")
            isEqualToString:directKey] &&
        ![LCUpdaterCanonicalJSONSourceKey(@"http://example.com:443/apps.json")
            isEqualToString:directKey] &&
        [LCUpdaterCanonicalJSONSourceKey(@"https://example.com:443/apps.json")
            isEqualToString:directKey] &&
        [LCUpdaterCanonicalJSONSourceKey(@"http://example.com:80/apps.json")
            isEqualToString:directKey],
        @"only the scheme-matching default port drops");
    // Non-default port keeps its scheme; hashed query/userinfo
    // markers are idempotent and never plaintext.
    NSString *queryKey = LCUpdaterCanonicalJSONSourceKey(
        @"https://example.com/apps.json?token=SECRET99");
    NSString *markerQuery = [queryKey
        substringFromIndex:[queryKey rangeOfString:@"?"].location + 1];
    failures += LCCheck(
        ![LCUpdaterCanonicalJSONSourceKey(
            @"http://example.com:8080/apps.json")
            isEqualToString:LCUpdaterCanonicalJSONSourceKey(
                @"https://example.com:8080/apps.json")] &&
        ![queryKey containsString:@"SECRET99"] &&
        [queryKey isEqualToString:LCUpdaterCanonicalJSONSourceKey(
            [@"https://example.com/apps.json?"
                stringByAppendingString:markerQuery])] &&
        ![LCUpdaterCanonicalJSONSourceKey(
            @"https://user:SECRET99@example.com/apps.json")
            containsString:@"SECRET99"],
        @"non-default scheme distinct, hash markers idempotent");

    // Merge survivor preference: https/direct replaces an earlier
    // http/proxy spelling in place; position is the first slot.
    BOOL preferChanged = NO;
    NSArray *preferred = LCUpdaterMergedJSONSourceEntries(@[
        @"https://proxy.example/https://example.com/apps.json",
        @"http://example.com/apps.json",
        @"https://example.com/apps.json",
        @"https://other.example/apps.json",
    ], &preferChanged);
    failures += LCCheck(
        preferChanged && preferred.count == 2 &&
        [preferred[0] isEqualToString:@"https://example.com/apps.json"] &&
        [preferred[1] isEqualToString:@"https://other.example/apps.json"],
        @"merge prefers https/direct spelling over http/proxy");
    // GitHub merge fills a missing bundle ID / display name from
    // the dropped duplicate, never overwriting the survivor's own.
    BOOL fillChanged = NO;
    NSArray *filledRepos = LCUpdaterMergedGitHubRepoEntries(@[
        @{@"owner": @"Acme", @"repo": @"App"},
        @{@"owner": @"acme", @"repo": @"app.git",
          @"bundleIdentifier": @"com.acme.app",
          @"displayName": @"Acme App"},
        @{@"owner": @"acme", @"repo": @"kept",
          @"bundleIdentifier": @"com.acme.kept"},
        @{@"owner": @"ACME", @"repo": @"KEPT",
          @"bundleIdentifier": @"com.acme.other",
          @"displayName": @"Kept"},
    ], &fillChanged);
    failures += LCCheck(
        fillChanged && filledRepos.count == 2 &&
        [filledRepos[0][@"bundleIdentifier"]
            isEqualToString:@"com.acme.app"] &&
        [filledRepos[0][@"displayName"] isEqualToString:@"Acme App"] &&
        [filledRepos[1][@"bundleIdentifier"]
            isEqualToString:@"com.acme.kept"] &&
        [filledRepos[1][@"displayName"] isEqualToString:@"Kept"],
        @"repo merge fills missing fields from dropped duplicate");

    // Padded bundle IDs are the same app in auto-link planning.
    LCUpdaterAutoLinkPlan *paddedPlan = LCUpdaterPlanAutoLinks(
        @[@" com.example.pad ", @"com.example.linked"],
        @[@{@"bundleID": @"com.example.pad", @"key": @"json:a|pad",
            @"binding": @{@"kind": @"json"}}],
        [NSSet setWithObject:@" com.example.linked "]);
    failures += LCCheck(
        paddedPlan.links.count == 1 &&
        [paddedPlan.links.firstObject[@"bundleID"]
            isEqualToString:@"com.example.pad"] &&
        paddedPlan.alreadyLinkedCount == 1,
        @"auto-link trims bundle IDs");

    // Ignored-apps write cap: deterministic 1000, current
    // entries win over legacy for kept keys.
    {
        NSMutableDictionary *many = [NSMutableDictionary dictionary];
        for (NSUInteger i = 0; i < 1005; i++) {
            many[[NSString stringWithFormat:@"com.example.app%04lu",
                  (unsigned long)i]] = @{@"appName": @"App"};
        }
        NSDictionary *capped =
            LCUpdaterMergedIgnoredApps(many, nil);
        failures += LCCheck(
            capped.count == 1000 &&
                capped[@"com.example.app0000"] &&
                !capped[@"com.example.app1004"],
            @"ignored apps capped at 1000 sorted");
    }

    if (failures > 0) {
        fprintf(stderr, "%d batch policy tests failed\n", failures);
        return 1;
    }
    printf("All batch policy tests passed\n");
    return 0;
}
