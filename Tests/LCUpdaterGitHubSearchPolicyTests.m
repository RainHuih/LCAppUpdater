// LCAppUpdater — macOS tests for GitHub-wide candidate search policy.
//
// Covers query construction, search-item parsing, merge/dedupe,
// release IPA scanning, and the scoring order the Manage page's
// "Search GitHub" choice list relies on.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterGitHubSearchPolicy.h"

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCExpect(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

static NSDictionary *LCItem(NSString *owner, NSString *repo,
                            NSString *description, NSInteger stars,
                            NSString *pushedAt, BOOL fork, BOOL archived) {
    return @{
        @"full_name": [NSString stringWithFormat:@"%@/%@", owner, repo],
        @"name": repo,
        @"owner": @{@"login": owner},
        @"description": description ?: [NSNull null],
        @"stargazers_count": @(stars),
        @"pushed_at": pushedAt ?: [NSNull null],
        @"fork": @(fork),
        @"archived": @(archived),
        @"topics": @[@"ios"],
    };
}

int main(void) {
    @autoreleasepool {
        int failures = 0;
        NSDate *now = [NSDate dateWithTimeIntervalSince1970:1767225600]; // 2026-01-01

        // Queries: phrase-quoted, fork-inclusive; junk rejected.
        failures += LCExpect(
            [LCUpdaterGitHubBundleIdentifierQuery(@"com.example.MyApp")
                isEqualToString:@"\"com.example.MyApp\" in:name,description,readme fork:true"],
            @"bundle ID query");
        failures += LCExpect(
            LCUpdaterGitHubBundleIdentifierQuery(@"nodots") == nil &&
            LCUpdaterGitHubBundleIdentifierQuery(@"com.ex\"ample.app") == nil &&
            LCUpdaterGitHubBundleIdentifierQuery(nil) == nil,
            @"bundle ID query rejects junk");
        failures += LCExpect(
            [LCUpdaterGitHubAppNameQuery(@"My App")
                isEqualToString:@"\"My App\" in:name,description fork:true"],
            @"app name query");
        failures += LCExpect(
            LCUpdaterGitHubAppNameQuery(@"a") == nil &&
            LCUpdaterGitHubAppNameQuery(@"  ") == nil &&
            LCUpdaterGitHubAppNameQuery(nil) == nil,
            @"app name query rejects too-short names");
        NSURL *url = LCUpdaterGitHubSearchURL(
            LCUpdaterGitHubBundleIdentifierQuery(@"com.example.MyApp"));
        failures += LCExpect(
            [url.host isEqualToString:@"api.github.com"] &&
            [url.path isEqualToString:@"/search/repositories"] &&
            [url.query containsString:@"per_page=20"],
            @"search URL shape");

        // Parsing: full item, null description, malformed entries.
        LCUpdaterGitHubCandidate *parsed = LCUpdaterGitHubCandidateFromSearchItem(
            LCItem(@"alice", @"MyApp", @"com.example.MyApp IPA builds",
                   1200, @"2025-12-20T00:00:00Z", NO, NO),
            LCUpdaterGitHubMatchViaBundleIdentifier);
        failures += LCExpect(
            [parsed.fullName isEqualToString:@"alice/MyApp"] &&
            parsed.stars == 1200 && parsed.pushedAt != nil &&
            parsed.matchedVia == LCUpdaterGitHubMatchViaBundleIdentifier,
            @"search item parses");
        failures += LCExpect(
            LCUpdaterGitHubCandidateFromSearchItem(@{@"name": @"x"},
                LCUpdaterGitHubMatchViaAppName) == nil &&
            LCUpdaterGitHubCandidateFromSearchItem(@"junk",
                LCUpdaterGitHubMatchViaAppName) == nil &&
            LCUpdaterGitHubCandidateFromSearchItem(nil,
                LCUpdaterGitHubMatchViaAppName) == nil,
            @"malformed search items rejected");
        LCUpdaterGitHubCandidate *fallback =
            LCUpdaterGitHubCandidateFromSearchItem(
                @{@"full_name": @"bob/Thing"}, LCUpdaterGitHubMatchViaAppName);
        failures += LCExpect(
            [fallback.fullName isEqualToString:@"bob/Thing"],
            @"full_name fallback parses");

        // Merge: same repo from both queries collapses, flags OR-ed.
        LCUpdaterGitHubCandidate *byName = LCUpdaterGitHubCandidateFromSearchItem(
            LCItem(@"Alice", @"myapp", nil, 1300,
                   @"2025-12-21T00:00:00Z", NO, NO),
            LCUpdaterGitHubMatchViaAppName);
        NSArray *merged = LCUpdaterMergeGitHubCandidates(@[parsed, byName, fallback]);
        failures += LCExpect(
            merged.count == 2 &&
            ((LCUpdaterGitHubCandidate *)merged[0]).matchedVia ==
                (LCUpdaterGitHubMatchViaBundleIdentifier |
                 LCUpdaterGitHubMatchViaAppName) &&
            ((LCUpdaterGitHubCandidate *)merged[0]).stars == 1300,
            @"merge dedupes and ORs matchedVia");

        // Release scan: drafts skipped, .tipa counts, newest IPA wins.
        LCUpdaterApplyGitHubReleasesToCandidate(parsed, @[
            @{@"tag_name": @"v3-draft", @"draft": @YES,
              @"published_at": @"2025-12-25T00:00:00Z",
              @"assets": @[@{@"name": @"MyApp.ipa"}]},
            @{@"tag_name": @"v2", @"draft": @NO,
              @"published_at": @"2025-12-20T00:00:00Z",
              @"assets": @[@{@"name": @"notes.txt"},
                           @{@"name": @"MyApp.tipa"}]},
            @{@"tag_name": @"v1", @"draft": @NO,
              @"published_at": @"2025-11-01T00:00:00Z",
              @"assets": @[@{@"name": @"MyApp.ipa"}]},
        ]);
        failures += LCExpect(
            parsed.releasesChecked && parsed.hasIPAAsset &&
            [parsed.latestIPATag isEqualToString:@"v2"],
            @"release scan finds latest non-draft IPA");
        // Prerelease IPA is not the installable latest: the
        // stable release below it names latestIPATag.
        LCUpdaterGitHubCandidate *preRepo =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"gina", @"MyApp", @"app", 5,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(preRepo, @[
            @{@"tag_name": @"v3-beta", @"draft": @NO,
              @"prerelease": @YES,
              @"published_at": @"2025-12-25T00:00:00Z",
              @"assets": @[@{@"name": @"MyApp.ipa"},
                           @{@"name": @"MyApp.dylib"}]},
            @{@"tag_name": @"v2", @"draft": @NO,
              @"prerelease": @NO,
              @"published_at": @"2025-12-20T00:00:00Z",
              @"assets": @[@{@"name": @"MyApp.ipa"}]},
        ]);
        failures += LCExpect(
            preRepo.hasIPAAsset &&
            [preRepo.latestIPATag isEqualToString:@"v2"] &&
            preRepo.hasTweakAsset,
            @"prerelease IPA skipped for latest tag");
        LCUpdaterGitHubCandidate *preOnly =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"hank", @"MyApp", @"app", 5,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(preOnly, @[
            @{@"tag_name": @"v1-beta", @"prerelease": @YES,
              @"assets": @[@{@"name": @"MyApp.ipa"}]},
        ]);
        failures += LCExpect(
            preOnly.releasesChecked && !preOnly.hasIPAAsset &&
            preOnly.latestIPATag == nil,
            @"prerelease-only IPA is not installable latest");
        LCUpdaterGitHubCandidate *noIPA = LCUpdaterGitHubCandidateFromSearchItem(
            LCItem(@"carol", @"MyApp", @"My App source", 5,
                   @"2024-01-01T00:00:00Z", NO, NO),
            LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(noIPA, @[
            @{@"tag_name": @"v1", @"assets": @[@{@"name": @"src.zip"}]},
        ]);
        failures += LCExpect(
            noIPA.releasesChecked && !noIPA.hasIPAAsset &&
            !noIPA.hasTweakAsset,
            @"release scan reports no IPA");
        // Tweak assets are recorded even past the first IPA
        // release, and drafts do not count (Issue #30).
        LCUpdaterGitHubCandidate *tweakRepo =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"erin", @"MyTweak", @"a tweak", 5,
                       @"2024-01-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(tweakRepo, @[
            @{@"tag_name": @"v2", @"draft": @YES,
              @"assets": @[@{@"name": @"Draft.dylib"}]},
            @{@"tag_name": @"v1", @"draft": @NO,
              @"assets": @[@{@"name": @"MyTweak.deb"}]},
        ]);
        LCUpdaterScoreGitHubCandidate(tweakRepo, @"My App",
                                      @"com.example.MyApp", now);
        failures += LCExpect(
            tweakRepo.hasTweakAsset && !tweakRepo.hasIPAAsset &&
            (tweakRepo.reasons & LCUpdaterGitHubCandidateReasonHasTweak) &&
            (tweakRepo.reasons & LCUpdaterGitHubCandidateReasonNoIPA),
            @"release scan records tweak asset for import route");

        // Scoring: identity + IPA beats name-only without IPA; fork
        // and archived are penalized; reasons explain the score.
        LCUpdaterScoreGitHubCandidate(parsed, @"My App",
                                      @"com.example.MyApp", now);
        LCUpdaterScoreGitHubCandidate(noIPA, @"My App",
                                      @"com.example.MyApp", now);
        failures += LCExpect(
            parsed.score > noIPA.score && parsed.score <= 100 &&
            (parsed.reasons &
             LCUpdaterGitHubCandidateReasonBundleIdentifierInMetadata) &&
            (parsed.reasons & LCUpdaterGitHubCandidateReasonHasIPA) &&
            (noIPA.reasons & LCUpdaterGitHubCandidateReasonNoIPA),
            @"bundle ID + IPA outscores name-only without IPA");

        LCUpdaterGitHubCandidate *readmeOnly =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"dave", @"unrelated", @"some tool", 0,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaBundleIdentifier);
        LCUpdaterScoreGitHubCandidate(readmeOnly, @"My App",
                                      @"com.example.MyApp", now);
        failures += LCExpect(
            (readmeOnly.reasons &
             LCUpdaterGitHubCandidateReasonBundleIdentifierInReadme) &&
            readmeOnly.score < parsed.score,
            @"README-only bundle match is weaker than metadata match");

        LCUpdaterGitHubCandidate *archivedFork =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"erin", @"MyApp", @"com.example.MyApp", 10,
                       @"2025-12-20T00:00:00Z", YES, YES),
                LCUpdaterGitHubMatchViaBundleIdentifier);
        LCUpdaterApplyGitHubReleasesToCandidate(archivedFork, @[
            @{@"tag_name": @"v1", @"assets": @[@{@"name": @"MyApp.ipa"}]},
        ]);
        LCUpdaterScoreGitHubCandidate(archivedFork, @"My App",
                                      @"com.example.MyApp", now);
        failures += LCExpect(
            archivedFork.score < parsed.score &&
            (archivedFork.reasons & LCUpdaterGitHubCandidateReasonFork) &&
            (archivedFork.reasons & LCUpdaterGitHubCandidateReasonArchived),
            @"fork/archived penalized with reasons");

        // Crafted owner/repo must not smuggle path segments into
        // the releases URL or change which repo gets bound.
        failures += LCExpect(
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"..", @"MyApp", nil, 0, nil, NO, NO),
                LCUpdaterGitHubMatchViaAppName) == nil &&
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"alice", @"a/b", nil, 0, nil, NO, NO),
                LCUpdaterGitHubMatchViaAppName) == nil &&
            LCUpdaterGitHubCandidateFromSearchItem(
                @{@"full_name": @"alice/My App"},
                LCUpdaterGitHubMatchViaAppName) == nil &&
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"alice", @".github", nil, 0, nil, NO, NO),
                LCUpdaterGitHubMatchViaAppName) != nil,
            @"crafted owner/repo rejected, .github kept");

        // Bundle ID must match as a whole identifier: a longer ID
        // that merely contains it is not metadata proof, while
        // sentence punctuation after it still counts.
        LCUpdaterGitHubCandidate *longerID =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"gina", @"other",
                       @"for com.example.application and com.example.app.beta",
                       0, @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaBundleIdentifier);
        LCUpdaterScoreGitHubCandidate(longerID, @"My App",
                                      @"com.example.app", now);
        failures += LCExpect(
            !(longerID.reasons &
              LCUpdaterGitHubCandidateReasonBundleIdentifierInMetadata) &&
            (longerID.reasons &
             LCUpdaterGitHubCandidateReasonBundleIdentifierInReadme),
            @"longer bundle ID is not a metadata match");
        LCUpdaterGitHubCandidate *punctuated =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"hank", @"other",
                       @"Bundle ID: com.example.app. IPA builds",
                       0, @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaBundleIdentifier);
        LCUpdaterScoreGitHubCandidate(punctuated, @"My App",
                                      @"com.example.app", now);
        failures += LCExpect(
            (punctuated.reasons &
             LCUpdaterGitHubCandidateReasonBundleIdentifierInMetadata) != 0,
            @"bundle ID before sentence punctuation matches");

        // Short-name containment is not similarity, and a name
        // inside a longer ASCII word is not a description match;
        // CJK containment still counts.
        LCUpdaterGitHubCandidate *apple =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"ivan", @"Apple", @"going places", 0,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterScoreGitHubCandidate(apple, @"App",
                                      @"com.example.app", now);
        LCUpdaterGitHubCandidate *going =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"judy", @"runner", @"going places", 0,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterScoreGitHubCandidate(going, @"Go",
                                      @"com.example.go", now);
        LCUpdaterGitHubCandidate *similar =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"kate", @"MyAppIOS", nil, 0,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterScoreGitHubCandidate(similar, @"My App",
                                      @"com.example.myapp", now);
        LCUpdaterGitHubCandidate *cjk =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"li", @"helper", @"微信助手工具", 0,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterScoreGitHubCandidate(cjk, @"微信",
                                      @"com.tencent.xin", now);
        failures += LCExpect(
            !(apple.reasons & LCUpdaterGitHubCandidateReasonSimilarName) &&
            !(going.reasons &
              LCUpdaterGitHubCandidateReasonNameInDescription) &&
            (similar.reasons & LCUpdaterGitHubCandidateReasonSimilarName) &&
            (cjk.reasons &
             LCUpdaterGitHubCandidateReasonNameInDescription),
            @"short containment rejected, real similarity kept");

        // Ranking: best first, minimum score and limit honored.
        LCUpdaterGitHubCandidate *weak = LCUpdaterGitHubCandidateFromSearchItem(
            LCItem(@"frank", @"other", @"nothing alike", 0,
                   @"2020-01-01T00:00:00Z", NO, NO),
            LCUpdaterGitHubMatchViaAppName);
        NSArray *ranked = LCUpdaterRankGitHubCandidates(
            @[weak, noIPA, parsed], @"My App", @"com.example.MyApp",
            now, 10, 10);
        failures += LCExpect(
            ranked.count == 2 && ranked[0] == parsed && ranked[1] == noIPA,
            @"ranking sorts best-first and drops weak candidates");
        NSArray *capped = LCUpdaterRankGitHubCandidates(
            @[parsed, noIPA], @"My App", @"com.example.MyApp", now, 0, 1);
        failures += LCExpect(capped.count == 1 && capped[0] == parsed,
                             @"ranking honors limit");

        // A04: bool/int type whitelist. String stars and array
        // fork/archived are malformed; array draft counts as draft.
        LCUpdaterGitHubCandidate *malformed =
            LCUpdaterGitHubCandidateFromSearchItem(
                @{@"owner": @{@"login": @"mallory"}, @"name": @"repo",
                  @"stargazers_count": @"9999", @"fork": @[],
                  @"archived": @{}, @"description": @"x"},
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(malformed, @[
            @{@"draft": @[], @"tag_name": @"v9",
              @"assets": @[@{@"name": @"App.ipa"}]}]);
        failures += LCExpect(
            malformed.stars == 0 && !malformed.isFork &&
            !malformed.isArchived && !malformed.hasIPAAsset,
            @"A04 malformed bool/int metadata rejected");

        // Tweak search: exact input, bounded qualified
        // queries, fork/archived/stale filtering, exact kept.
        failures += LCExpect(
            [LCUpdaterGitHubExactRepoFromInput(@"alice/MyTweak")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"https://github.com/alice/MyTweak.git")
                isEqualToString:@"alice/MyTweak"] &&
            LCUpdaterGitHubExactRepoFromInput(@"grid layout") == nil &&
            LCUpdaterGitHubExactRepoFromInput(@"a/b/c") == nil &&
            LCUpdaterGitHubExactRepoFromInput(nil) == nil,
            @"tweak exact repo input parsing");
        NSArray *tweakQueries =
            LCUpdaterGitHubTweakQueries(@"grid");
        failures += LCExpect(
            tweakQueries.count == 3 &&
            [tweakQueries[0] containsString:@"topic:livecontainer"] &&
            [tweakQueries[0] containsString:@"fork:false"] &&
            LCUpdaterGitHubTweakQueries(@"").count == 2,
            @"tweak queries qualified and bounded");
        LCUpdaterGitHubCandidate *lcTweak =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"alice", @"LCGrid", @"LiveContainer grid",
                       50, @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaTopic);
        LCUpdaterApplyGitHubReleasesToCandidate(lcTweak, @[
            @{@"tag_name": @"v1", @"draft": @NO,
              @"assets": @[@{@"name": @"LCGrid.dylib"}]}]);
        LCUpdaterGitHubCandidate *forkTweak =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"bob", @"LCGrid", @"LiveContainer grid",
                       500, @"2025-12-01T00:00:00Z", YES, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterGitHubCandidate *staleTweak =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"carol", @"oldgrid", @"grid tweak",
                       0, @"2020-01-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterGitHubCandidate *exactFork =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"dave", @"myfork", @"mine",
                       0, @"2020-01-01T00:00:00Z", YES, YES),
                LCUpdaterGitHubMatchViaExactRepo);
        NSArray *tweakRanked = LCUpdaterRankGitHubTweakCandidates(
            @[forkTweak, staleTweak, lcTweak, exactFork],
            @"grid", now, 10);
        failures += LCExpect(
            tweakRanked.count == 2 &&
            tweakRanked[0] == exactFork &&
            tweakRanked[1] == lcTweak &&
            (lcTweak.reasons &
             LCUpdaterGitHubCandidateReasonHasTweak) &&
            (lcTweak.reasons &
             LCUpdaterGitHubCandidateReasonLiveContainer),
            @"tweak ranking filters noise, exact first");

        // Releases fetch failure (nil / malformed payload)
        // must not record "checked, no IPA"; a genuinely
        // empty release list does.
        LCUpdaterGitHubCandidate *failedFetch =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"erin", @"App", @"app", 5,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(failedFetch, nil);
        LCUpdaterApplyGitHubReleasesToCandidate(
            failedFetch, @[@"junk", @42]);
        LCUpdaterGitHubCandidate *emptyReleases =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"frank", @"App", @"app", 5,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(emptyReleases, @[]);
        failures += LCExpect(
            !failedFetch.releasesChecked &&
            emptyReleases.releasesChecked &&
            !emptyReleases.hasIPAAsset,
            @"releases failure not recorded as checked-empty");

        // Exact-repo forms: copied URLs carry a trailing
        // slash and www.; ".git" strips only in URL form —
        // a bare repo may literally be named foo.git.
        failures += LCExpect(
            [LCUpdaterGitHubExactRepoFromInput(
                @"https://www.github.com/alice/MyTweak/")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(@"alice/MyTweak/")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"https://github.com/alice/MyTweak.GIT")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(@"alice/foo.git")
                isEqualToString:@"alice/foo.git"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"https://github.com/alice/MyTweak/tree/main")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"https://github.com/alice/MyTweak/releases/tag/v1")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"https://github.com/alice/MyTweak?tab=readme#top")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"git@github.com:alice/MyTweak.git")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"ssh://git@github.com/alice/MyTweak.git")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"ssh://git@github.com:22/alice/MyTweak.git")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"ssh://git@ssh.github.com:443/alice/MyTweak")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"alice/MyTweak?tab=readme")
                isEqualToString:@"alice/MyTweak"] &&
            [LCUpdaterGitHubExactRepoFromInput(
                @"alice/MyTweak#readme")
                isEqualToString:@"alice/MyTweak"] &&
            LCUpdaterGitHubExactRepoFromInput(
                @"https://github.com/alice/MyTweak/unknownpage/x")
                == nil,
            @"exact repo URL forms, bare .git kept");
        // Keyword qualifier smuggling: fork:/user:/stars:
        // tokens (incl. behind '+'/'-' operators) must not
        // override the queries' own constraints.
        NSArray *smuggled = LCUpdaterGitHubTweakQueries(
            @"grid fork:true +user:evil -topic:other stars:>1000");
        BOOL smuggleFree = smuggled.count == 3;
        for (NSString *query in smuggled) {
            smuggleFree = smuggleFree &&
                ![query containsString:@"fork:true"] &&
                ![query containsString:@"user:evil"] &&
                ![query containsString:@"topic:other"] &&
                ![query containsString:@"stars:>1000"] &&
                [query containsString:@"fork:false"] &&
                [query containsString:@"grid"];
        }
        failures += LCExpect(smuggleFree,
                             @"tweak keyword qualifiers dropped");
        // '+'-joined qualifier: decodes to a space at the
        // query layer, so it must split before sanitizing.
        NSArray *plusSmuggled = LCUpdaterGitHubTweakQueries(
            @"grid+fork:true");
        BOOL plusFree = plusSmuggled.count == 3;
        for (NSString *query in plusSmuggled) {
            plusFree = plusFree &&
                ![query containsString:@"fork:true"] &&
                [query containsString:@"fork:false"] &&
                [query containsString:@"grid"];
        }
        failures += LCExpect(plusFree &&
            [LCUpdaterGitHubSearchURL(
                 LCUpdaterGitHubAppNameQuery(@"C++ App")).query
                containsString:@"C%2B%2B"],
            @"plus qualifier split, literal plus encoded");
        // Tab/newline in an app name collapses instead of
        // smuggling a second query term; over-long bundle
        // IDs and repo components are rejected.
        failures += LCExpect(
            [LCUpdaterGitHubAppNameQuery(@"My\tApp\nPro")
                isEqualToString:
                    @"\"My App Pro\" in:name,description fork:true"] &&
            LCUpdaterGitHubBundleIdentifierQuery(
                [@"com." stringByPaddingToLength:300
                                     withString:@"a"
                                startingAtIndex:0]) == nil &&
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem([@"" stringByPaddingToLength:101
                                         withString:@"a"
                                    startingAtIndex:0],
                       @"repo", nil, 0, nil, NO, NO),
                LCUpdaterGitHubMatchViaAppName) == nil,
            @"query whitespace collapsed, absurd lengths rejected");
        // Empty/junk-key dictionaries are not release
        // objects: the fetch stays unchecked.
        LCUpdaterGitHubCandidate *junkReleases =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"gina", @"App", @"app", 5,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(
            junkReleases, @[@{}, @{@"message": @"Not Found"}]);
        failures += LCExpect(!junkReleases.releasesChecked,
                             @"junk release dicts not a check");
        // Merge keeps a release check done on either copy.
        LCUpdaterGitHubCandidate *checkedCopy =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"hank", @"App", @"app", 5,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(checkedCopy, @[
            @{@"tag_name": @"v1", @"draft": @NO,
              @"assets": @[@{@"name": @"App.ipa"}]}]);
        LCUpdaterGitHubCandidate *uncheckedCopy =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"hank", @"App", @"app", 5,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaTopic);
        NSArray *mergedChecked = LCUpdaterMergeGitHubCandidates(
            @[uncheckedCopy, checkedCopy]);
        failures += LCExpect(
            mergedChecked.count == 1 &&
            ((LCUpdaterGitHubCandidate *)mergedChecked[0])
                .releasesChecked &&
            ((LCUpdaterGitHubCandidate *)mergedChecked[0])
                .hasIPAAsset &&
            [((LCUpdaterGitHubCandidate *)mergedChecked[0])
                .latestIPATag isEqualToString:@"v1"],
            @"merge keeps release check from either copy");
        // Merge of two checked copies keeps the newer IPA tag.
        LCUpdaterGitHubCandidate *olderChecked =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"hank", @"App", @"app", 5,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaAppName);
        LCUpdaterApplyGitHubReleasesToCandidate(olderChecked, @[
            @{@"tag_name": @"v1", @"draft": @NO,
              @"published_at": @"2025-11-01T00:00:00Z",
              @"assets": @[@{@"name": @"App.ipa"}]}]);
        LCUpdaterGitHubCandidate *newerChecked =
            LCUpdaterGitHubCandidateFromSearchItem(
                LCItem(@"hank", @"App", @"app", 5,
                       @"2025-12-01T00:00:00Z", NO, NO),
                LCUpdaterGitHubMatchViaTopic);
        LCUpdaterApplyGitHubReleasesToCandidate(newerChecked, @[
            @{@"tag_name": @"v2", @"draft": @NO,
              @"published_at": @"2025-12-20T00:00:00Z",
              @"assets": @[@{@"name": @"App.ipa"}]}]);
        NSArray *mergedNewer = LCUpdaterMergeGitHubCandidates(
            @[olderChecked, newerChecked]);
        failures += LCExpect(
            mergedNewer.count == 1 &&
            [((LCUpdaterGitHubCandidate *)mergedNewer[0])
                .latestIPATag isEqualToString:@"v2"],
            @"merge keeps newer IPA tag, not stale first copy");
        // A candidate with no repo name must not score as
        // mentioning LiveContainer (nil NSRange location 0).
        LCUpdaterGitHubCandidate *nameless =
            [[LCUpdaterGitHubCandidate alloc] init];
        nameless.owner = @"ivan";
        nameless.topics = (NSArray *)@[@42];
        NSArray *namelessRanked = LCUpdaterRankGitHubTweakCandidates(
            @[nameless], @"grid", now, 10);
        failures += LCExpect(
            namelessRanked.count == 1 &&
            !(nameless.reasons &
              LCUpdaterGitHubCandidateReasonLiveContainer),
            @"nameless candidate no LiveContainer mention");


        // Global-review follow-ups.
        {
            // Bundle query fits GitHub's 256-char limit.
            NSString *maxBundle = [@"com." stringByPaddingToLength:217
                                                        withString:@"a"
                                                   startingAtIndex:0];
            NSString *overBundle = [@"com." stringByPaddingToLength:218
                                                         withString:@"a"
                                                    startingAtIndex:0];
            failures += LCExpect(
                LCUpdaterGitHubBundleIdentifierQuery(maxBundle).length ==
                    256 &&
                LCUpdaterGitHubBundleIdentifierQuery(overBundle) == nil,
                @"bundle query capped at GitHub 256 chars");
            // Pure-numeric colon word kept; C++ not degraded.
            NSArray *numeric = LCUpdaterGitHubTweakQueries(@"12:30 grid");
            NSArray *cpp = LCUpdaterGitHubTweakQueries(@"C++");
            BOOL numericKept = numeric.count == 3;
            for (NSString *q in numeric) {
                numericKept = numericKept &&
                    [q containsString:@"12:30"];
            }
            BOOL cppKept = cpp.count == 3;
            for (NSString *q in cpp) {
                cppKept = cppKept && [q containsString:@"C++"];
            }
            failures += LCExpect(numericKept && cppKept &&
                [LCUpdaterGitHubAppNameQuery(@"C++")
                    containsString:@"C++"],
                @"qualifier numeric word and C++ kept");
            // Merge fills a missing tag; junk releases do not
            // mark checked.
            LCUpdaterGitHubCandidate *tagless =
                LCUpdaterGitHubCandidateFromSearchItem(
                    LCItem(@"alice", @"Tweak", @"d", 1, nil, NO, NO),
                    LCUpdaterGitHubMatchViaTopic);
            tagless.releasesChecked = YES;
            tagless.hasIPAAsset = YES;
            LCUpdaterGitHubCandidate *tagged =
                LCUpdaterGitHubCandidateFromSearchItem(
                    LCItem(@"alice", @"Tweak", @"d", 1, nil, NO, NO),
                    LCUpdaterGitHubMatchViaTopic);
            tagged.releasesChecked = YES;
            tagged.hasIPAAsset = YES;
            tagged.latestIPATag = @"v9";
            NSArray *tagMerged = LCUpdaterMergeGitHubCandidates(
                @[tagless, tagged]);
            LCUpdaterGitHubCandidate *junk =
                LCUpdaterGitHubCandidateFromSearchItem(
                    LCItem(@"bob", @"Junk", @"d", 1, nil, NO, NO),
                    LCUpdaterGitHubMatchViaTopic);
            LCUpdaterApplyGitHubReleasesToCandidate(junk,
                @[@{@"tag_name": @42, @"assets": @"nope"},
                  @{@"junk": @YES}]);
            failures += LCExpect(
                tagMerged.count == 1 &&
                [((LCUpdaterGitHubCandidate *)tagMerged[0])
                    .latestIPATag isEqualToString:@"v9"] &&
                !junk.releasesChecked,
                @"merge tag fill, junk releases unchecked");
        }

        // Owner cap is GitHub's 39 (the bind/reload cap), repo
        // cap 100: a 40-100 char owner must not be shown as a
        // bindable candidate, a 100-char repo still parses.
        {
            NSString *owner39 = [@"" stringByPaddingToLength:39
                withString:@"a" startingAtIndex:0];
            NSString *owner40 = [@"" stringByPaddingToLength:40
                withString:@"a" startingAtIndex:0];
            NSString *repo100 = [@"" stringByPaddingToLength:100
                withString:@"b" startingAtIndex:0];
            NSString *repo101 = [@"" stringByPaddingToLength:101
                withString:@"b" startingAtIndex:0];
            failures += LCExpect(
                LCUpdaterGitHubCandidateFromSearchItem(
                    LCItem(owner39, repo100, nil, 1, nil, NO, NO),
                    LCUpdaterGitHubMatchViaTopic) != nil &&
                LCUpdaterGitHubCandidateFromSearchItem(
                    LCItem(owner40, @"repo", nil, 1, nil, NO, NO),
                    LCUpdaterGitHubMatchViaTopic) == nil &&
                LCUpdaterGitHubCandidateFromSearchItem(
                    LCItem(@"alice", repo101, nil, 1, nil, NO, NO),
                    LCUpdaterGitHubMatchViaTopic) == nil,
                @"owner cap 39 and repo cap 100 at candidate parse");
            failures += LCExpect(
                LCUpdaterGitHubExactRepoFromInput(
                    [NSString stringWithFormat:@"%@/repo", owner39]) != nil &&
                LCUpdaterGitHubExactRepoFromInput(
                    [NSString stringWithFormat:@"%@/repo", owner40]) == nil &&
                LCUpdaterGitHubExactRepoFromInput(
                    [NSString stringWithFormat:@"alice/%@", repo101]) == nil,
                @"owner cap 39 and repo cap 100 at exact-repo parse");
        }

        if (failures) {
            fprintf(stderr, "%d failure(s)\n", failures);
            return 1;
        }
        printf("All GitHub search policy tests passed.\n");
        return 0;
    }
}
