// LCAppUpdater — macOS tests for fallback-source selection policy.
//
// Covers the selection rules the download flow relies on: same
// bundle ID + version only, disabled/locked/policy-rejected
// listings skipped, tried sources and download URLs never
// repeated, the hard attempt bound, ignore/feature gates, and
// deterministic ranking (exact build, then SHA-256).

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterFallbackPolicy.h"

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

/// A fully eligible candidate; tests flip one field at a time.
static LCUpdaterFallbackCandidate *LCEntry(NSString *sourceKey,
                                           NSString *downloadKey) {
    LCUpdaterFallbackCandidate *entry =
        [[LCUpdaterFallbackCandidate alloc] init];
    entry.bundleIdentifier = @"com.example.app";
    entry.version = @"1.2.3";
    entry.buildVersion = @"45";
    entry.sourceKey = sourceKey;
    entry.downloadKey = downloadKey;
    entry.sourceEnabled = YES;
    entry.locked = NO;
    entry.downloadAllowed = YES;
    entry.hasSHA256 = NO;
    return entry;
}

static NSArray<LCUpdaterFallbackCandidate *> *LCSelect(
    NSArray<LCUpdaterFallbackCandidate *> *entries) {
    return LCUpdaterFallbackCandidates(
        entries, @"com.example.app", @"1.2.3", @"45",
        [NSSet setWithObject:@"source-a"],
        [NSSet setWithObject:@"https://a.example/app.ipa"],
        YES, NO, 0);
}

int main(void) {
    @autoreleasepool {
        int failures = 0;

        // Basic: another source listing the same bundle + version
        // is selected; the failed primary (tried source and tried
        // download URL) is not.
        LCUpdaterFallbackCandidate *primary =
            LCEntry(@"source-a", @"https://a.example/app.ipa");
        LCUpdaterFallbackCandidate *other =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        NSArray *picked = LCSelect(@[primary, other]);
        failures += LCExpect(picked.count == 1 && picked.firstObject == other,
                             @"other source selected, primary excluded");

        // Same download URL from a different source repeats the
        // same failure: excluded by tried download key alone.
        LCUpdaterFallbackCandidate *mirror =
            LCEntry(@"source-c", @"https://a.example/app.ipa");
        failures += LCExpect(LCSelect(@[mirror]).count == 0,
                             @"tried download URL excluded across sources");

        // Bundle ID match is case/whitespace-insensitive; a
        // different bundle or a different version never matches.
        LCUpdaterFallbackCandidate *padded =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        padded.bundleIdentifier = @" Com.Example.App ";
        failures += LCExpect(LCSelect(@[padded]).count == 1,
                             @"bundle ID trimmed and case-insensitive");
        LCUpdaterFallbackCandidate *wrongBundle =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        wrongBundle.bundleIdentifier = @"com.example.other";
        failures += LCExpect(LCSelect(@[wrongBundle]).count == 0,
                             @"different bundle ID excluded");
        LCUpdaterFallbackCandidate *wrongVersion =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        wrongVersion.version = @"1.2.4";
        failures += LCExpect(LCSelect(@[wrongVersion]).count == 0,
                             @"different version never substituted");
        LCUpdaterFallbackCandidate *vPrefixed =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        vPrefixed.version = @"v1.2.3";
        failures += LCExpect(LCSelect(@[vPrefixed]).count == 1,
                             @"leading v in version ignored");

        // Disabled, locked, and policy-rejected listings are
        // skipped — fallback never bypasses an unlock.
        LCUpdaterFallbackCandidate *disabled =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        disabled.sourceEnabled = NO;
        failures += LCExpect(LCSelect(@[disabled]).count == 0,
                             @"disabled source skipped");
        LCUpdaterFallbackCandidate *locked =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        locked.locked = YES;
        failures += LCExpect(LCSelect(@[locked]).count == 0,
                             @"locked entry skipped");
        LCUpdaterFallbackCandidate *rejected =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        rejected.downloadAllowed = NO;
        failures += LCExpect(LCSelect(@[rejected]).count == 0,
                             @"policy-rejected download skipped");
        LCUpdaterFallbackCandidate *noURL =
            LCEntry(@"source-b", @"");
        failures += LCExpect(LCSelect(@[noURL]).count == 0,
                             @"missing download URL skipped");

        // Feature off / app ignored: no candidates at all.
        failures += LCExpect(
            LCUpdaterFallbackCandidates(@[other], @"com.example.app",
                @"1.2.3", @"45", [NSSet set], [NSSet set],
                NO, NO, 0).count == 0,
            @"feature off selects nothing");
        failures += LCExpect(
            LCUpdaterFallbackCandidates(@[other], @"com.example.app",
                @"1.2.3", @"45", [NSSet set], [NSSet set],
                YES, YES, 0).count == 0,
            @"ignored app selects nothing");

        // Bound: at most LCUpdaterFallbackMaxAttempts fallbacks,
        // counting ones already used; no loop past the bound.
        NSMutableArray *many = [NSMutableArray array];
        for (NSUInteger i = 0; i < 5; i++) {
            [many addObject:LCEntry(
                [NSString stringWithFormat:@"source-%lu", (unsigned long)i],
                [NSString stringWithFormat:@"https://%lu.example/app.ipa",
                    (unsigned long)i])];
        }
        failures += LCExpect(
            LCSelect(many).count == LCUpdaterFallbackMaxAttempts,
            @"candidates capped at max attempts");
        failures += LCExpect(
            LCUpdaterFallbackCandidates(many, @"com.example.app",
                @"1.2.3", @"45", [NSSet set], [NSSet set],
                YES, NO, LCUpdaterFallbackMaxAttempts - 1).count == 1,
            @"already-used attempts count toward the bound");
        failures += LCExpect(
            LCUpdaterFallbackCandidates(many, @"com.example.app",
                @"1.2.3", @"45", [NSSet set], [NSSet set],
                YES, NO, LCUpdaterFallbackMaxAttempts).count == 0,
            @"bound reached selects nothing");

        // Ranking: exact build before differing/missing build,
        // SHA-256-verifiable before size-only within a tier,
        // regardless of listing order.
        LCUpdaterFallbackCandidate *diffBuild =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        diffBuild.buildVersion = @"44";
        diffBuild.hasSHA256 = YES;
        LCUpdaterFallbackCandidate *exactPlain =
            LCEntry(@"source-c", @"https://c.example/app.ipa");
        LCUpdaterFallbackCandidate *exactSHA =
            LCEntry(@"source-d", @"https://d.example/app.ipa");
        exactSHA.hasSHA256 = YES;
        NSArray *ranked = LCSelect(@[diffBuild, exactPlain, exactSHA]);
        failures += LCExpect(
            ranked.count == 2 && ranked[0] == exactSHA &&
                ranked[1] == exactPlain,
            @"exact build first, SHA-256 first within tier");

        // Dedupe: two listings from one source, or two sources
        // mirroring one download URL, yield a single candidate.
        LCUpdaterFallbackCandidate *sameSource1 =
            LCEntry(@"source-b", @"https://b.example/one.ipa");
        LCUpdaterFallbackCandidate *sameSource2 =
            LCEntry(@"source-b", @"https://b.example/two.ipa");
        failures += LCExpect(
            LCSelect(@[sameSource1, sameSource2]).count == 1,
            @"one candidate per source");
        LCUpdaterFallbackCandidate *sameURL1 =
            LCEntry(@"source-b", @"https://cdn.example/app.ipa");
        LCUpdaterFallbackCandidate *sameURL2 =
            LCEntry(@"source-c", @"https://cdn.example/app.ipa");
        failures += LCExpect(
            LCSelect(@[sameURL1, sameURL2]).count == 1,
            @"one candidate per download URL");

        // Empty target identity selects nothing (a version-less
        // listing must not match every other version-less entry).
        failures += LCExpect(
            LCUpdaterFallbackCandidates(@[other], @"", @"1.2.3", nil,
                [NSSet set], [NSSet set], YES, NO, 0).count == 0,
            @"empty bundle ID selects nothing");
        failures += LCExpect(
            LCUpdaterFallbackCandidates(@[other], @"com.example.app",
                @"", nil, [NSSet set], [NSSet set], YES, NO, 0).count == 0,
            @"empty version selects nothing");

        // Version build suffix: "1.2.3 (45)" in the version
        // field matches target "1.2.3", and the suffix build
        // counts as the exact build for ranking; the reverse
        // (suffix on the target) matches too. A different
        // version with a suffix still never matches.
        LCUpdaterFallbackCandidate *suffix =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        suffix.version = @"1.2.3 (45)";
        suffix.buildVersion = nil;
        LCUpdaterFallbackCandidate *suffixDiffBuild =
            LCEntry(@"source-c", @"https://c.example/app.ipa");
        suffixDiffBuild.version = @"1.2.3 (44)";
        suffixDiffBuild.buildVersion = nil;
        suffixDiffBuild.hasSHA256 = YES;
        NSArray *suffixRanked = LCSelect(@[suffixDiffBuild, suffix]);
        failures += LCExpect(
            suffixRanked.count == 2 &&
                suffixRanked[0] == suffix &&
                suffixRanked[1] == suffixDiffBuild,
            @"version suffix split, suffix build ranks exact");
        failures += LCExpect(
            LCUpdaterFallbackCandidates(@[other], @"com.example.app",
                @"1.2.3 (45)", nil, [NSSet set], [NSSet set],
                YES, NO, 0).count == 1,
            @"target version suffix split");
        LCUpdaterFallbackCandidate *suffixOtherVersion =
            LCEntry(@"source-b", @"https://b.example/app.ipa");
        suffixOtherVersion.version = @"1.2.4 (45)";
        suffixOtherVersion.buildVersion = nil;
        failures += LCExpect(LCSelect(@[suffixOtherVersion]).count == 0,
                             @"different version with suffix excluded");

        // Toggle resolution: missing/invalid defaults ON, a stored
        // NSNumber is honored either way.
        failures += LCExpect(LCUpdaterFallbackEnabledFromStoredValue(nil),
                             @"missing toggle defaults on");
        failures += LCExpect(
            LCUpdaterFallbackEnabledFromStoredValue(@"off"),
            @"invalid toggle defaults on");
        failures += LCExpect(
            !LCUpdaterFallbackEnabledFromStoredValue(@NO),
            @"stored off honored");
        failures += LCExpect(
            LCUpdaterFallbackEnabledFromStoredValue(@YES),
            @"stored on honored");

        if (failures) {
            fprintf(stderr, "%d fallback policy test(s) failed\n", failures);
            return 1;
        }
        printf("Fallback policy tests passed\n");
        return 0;
    }
}
