// LCAppUpdater — macOS tests for badge aggregation policy.
//
// Covers the PR #27 review cases: stale results after source
// delete/rename/restore (CR-1) and nested same-name tweaks (QA-3).

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterBadgePolicy.h"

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

static LCUpdaterBadgePolicyEntry *LCEntry(NSString *path, BOOL available,
                                          NSString *resultFingerprint,
                                          NSString *currentFingerprint) {
    LCUpdaterBadgePolicyEntry *entry = [[LCUpdaterBadgePolicyEntry alloc] init];
    entry.relativePath = path;
    entry.available = available;
    entry.resultFingerprint = resultFingerprint ?: @"";
    entry.currentFingerprint = currentFingerprint;
    return entry;
}

int main(void) {
    @autoreleasepool {
        int failures = 0;

        // Fresh available result counts; unavailable does not.
        failures += LCExpect(
            LCUpdaterBadgeTweakUpdateCount(
                @[LCEntry(@"A.dylib", YES, @"fp1", @"fp1"),
                  LCEntry(@"B.dylib", NO, @"fp1", @"fp1")], nil) == 1,
            @"available fresh result counts once");

        // CR-1 delete: source gone (currentFingerprint nil) → stale,
        // not counted, and pruned.
        LCUpdaterBadgePolicyEntry *deleted =
            LCEntry(@"Gone.dylib", YES, @"fp1", nil);
        failures += LCExpect(LCUpdaterBadgeEntryIsStale(deleted),
                             @"deleted source is stale");
        failures += LCExpect(
            LCUpdaterBadgeTweakUpdateCount(@[deleted], nil) == 0,
            @"deleted source not counted");
        failures += LCExpect(
            [LCUpdaterBadgeStaleKeys(@[deleted]) isEqual:@[@"Gone.dylib"]],
            @"deleted source key pruned");

        // CR-1 rename/restore: fingerprint changed → stale.
        LCUpdaterBadgePolicyEntry *reidentified =
            LCEntry(@"A.dylib", YES, @"fp-old", @"fp-new");
        failures += LCExpect(LCUpdaterBadgeEntryIsStale(reidentified),
                             @"re-identified source is stale");
        failures += LCExpect(
            LCUpdaterBadgeTweakUpdateCount(@[reidentified], nil) == 0,
            @"re-identified source not counted");

        // Unstamped result with a live source is not stale.
        failures += LCExpect(
            !LCUpdaterBadgeEntryIsStale(LCEntry(@"A.dylib", YES, @"", @"fp1")),
            @"unstamped result with live source kept");

        // Self plugin excluded by resolved own path and .disabled form.
        failures += LCExpect(
            LCUpdaterBadgeTweakUpdateCount(
                @[LCEntry(@"LCAppUpdater.dylib", YES, @"fp", @"fp"),
                  LCEntry(@"LCAppUpdater.dylib.disabled", YES, @"fp", @"fp"),
                  LCEntry(@"Other.dylib", YES, @"fp", @"fp")],
                @"LCAppUpdater.dylib") == 1,
            @"own path and disabled form excluded");

        // QA-3: nested same-name managed tweak counts, both when the
        // own path is resolved and when it is not.
        failures += LCExpect(
            LCUpdaterBadgeTweakUpdateCount(
                @[LCEntry(@"SomeApp/LCAppUpdater.dylib", YES, @"fp", @"fp")],
                @"LCAppUpdater.dylib") == 1,
            @"nested same-name counts (own resolved)");
        failures += LCExpect(
            LCUpdaterBadgeTweakUpdateCount(
                @[LCEntry(@"SomeApp/LCAppUpdater.dylib", YES, @"fp", @"fp")],
                nil) == 1,
            @"nested same-name counts (own unresolved)");

        // Own unresolved: top-level plugin name still excluded.
        failures += LCExpect(
            LCUpdaterBadgeTweakUpdateCount(
                @[LCEntry(@"LCAppUpdater.dylib", YES, @"fp", @"fp"),
                  LCEntry(@"lcappupdater.dylib.disabled", YES, @"fp", @"fp")],
                nil) == 0,
            @"top-level plugin name excluded when own unresolved");

        // #34 self identification for display/source: exact file
        // name at the resolved own path (or top level unresolved);
        // renamed loaded copy and nested duplicates fall back.
        failures += LCExpect(
            LCUpdaterIsSelfPluginRelativePath(
                @"LCAppUpdater.dylib", @"LCAppUpdater.dylib"),
            @"self: own path identified");
        failures += LCExpect(
            LCUpdaterIsSelfPluginRelativePath(
                @"LCAppUpdater.dylib.disabled", @"LCAppUpdater.dylib"),
            @"self: disabled form identified");
        failures += LCExpect(
            LCUpdaterIsSelfPluginRelativePath(
                @"LCAppUpdater.dylib", nil),
            @"self: top-level name identified when own unresolved");
        failures += LCExpect(
            !LCUpdaterIsSelfPluginRelativePath(
                @"LCAppUpdater (1).dylib", @"LCAppUpdater (1).dylib"),
            @"self: renamed loaded copy falls back");
        failures += LCExpect(
            !LCUpdaterIsSelfPluginRelativePath(
                @"SomeApp/LCAppUpdater.dylib", @"LCAppUpdater.dylib"),
            @"self: nested duplicate is a plain tweak");
        failures += LCExpect(
            LCUpdaterIsSelfPluginRelativePath(
                @"SomeApp/LCAppUpdater.dylib",
                @"SomeApp/LCAppUpdater.dylib"),
            @"self: nested own path identified");
        failures += LCExpect(
            !LCUpdaterIsSelfPluginRelativePath(@"Other.dylib", nil),
            @"self: other tweak not identified");
        failures += LCExpect(
            !LCUpdaterIsSelfPluginRelativePath(@"", nil),
            @"self: empty path not identified");

        // Self plugin as app source: repo identity matches, name-like
        // other repos do not.
        failures += LCExpect(
            LCUpdaterAppMatchIsSelfPlugin(@"RainHuih/LCAppUpdater", nil),
            @"self repo app match excluded");
        failures += LCExpect(
            LCUpdaterAppMatchIsSelfPlugin(nil,
                @"https://github.com/RainHuih/LCAppUpdater/releases"),
            @"self repo URL app match excluded");
        failures += LCExpect(
            !LCUpdaterAppMatchIsSelfPlugin(@"someone/LCAppUpdater",
                @"https://example.com/source.json"),
            @"other repo same name counts");
        failures += LCExpect(
            !LCUpdaterAppMatchIsSelfPlugin(nil,
                @"https://github.com/RainHuih/LCAppUpdater2/releases"),
            @"similar repo name counts");
        // Mirror/port/encoding spellings of the plugin's own
        // repo cannot bypass the exclusion.
        for (NSString *url in @[
                 @"https://raw.githubusercontent.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://cdn.jsdelivr.net/gh/RainHuih/LCAppUpdater@main/source.json",
                 @"https://fastly.jsdelivr.net/gh/rainhuih/lcappupdater/source.json",
                 @"https://github.com:443/RainHuih/LCAppUpdater/releases",
                 @"https://api.github.com/repos/RainHuih/LCAppUpdater/releases",
                 @"https://github.com/%52ainHuih/LCApp%55pdater/releases",
                 @"github.com/RainHuih/LCAppUpdater",
                 @"https://www.github.com/RainHuih/LCAppUpdater.git",
                 // Trailing-dot hosts are the same DNS name.
                 @"https://github.com./RainHuih/LCAppUpdater/releases",
                 @"https://raw.githubusercontent.com./RainHuih/LCAppUpdater/main/source.json",
                 @"https://cdn.jsdelivr.net./gh/RainHuih/LCAppUpdater@main/source.json",
                 @"https://api.github.com./repos/RainHuih/LCAppUpdater/releases",
                 @"https://fastly.jsdelivr.net./gh/RainHuih/LCAppUpdater/source.json",
                 // Dot segments, plain and %2e spellings.
                 @"https://github.com/./RainHuih/LCAppUpdater/releases",
                 @"https://github.com/foo/../RainHuih/LCAppUpdater/releases",
                 @"https://github.com/%2e/RainHuih/LCAppUpdater/releases",
                 @"https://github.com/foo/%2e%2e/RainHuih/LCAppUpdater/releases",
                 @"https://github.com/foo/.%2e/RainHuih/LCAppUpdater/releases",
                 @"https://github.com/foo/%2E./RainHuih/LCAppUpdater/releases",
                 @"https://github.com/../RainHuih/LCAppUpdater/releases",
                 @"https://raw.githubusercontent.com/./RainHuih/LCAppUpdater/main/source.json",
                 @"https://api.github.com/repos/foo/../RainHuih/LCAppUpdater/releases",
                 @"https://cdn.jsdelivr.net/gh/./RainHuih/LCAppUpdater@main/source.json",
                 @"https://cdn.jsdelivr.net/gh/foo/../RainHuih/LCAppUpdater@main/source.json",
                 // Proxy-prefixed: embedded http(s) URL in path.
                 @"https://gh-proxy.example/https://github.com/RainHuih/LCAppUpdater/releases",
                 @"https://gh-proxy.example/http://raw.githubusercontent.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://gh-proxy.example/https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater%2Freleases",
                 @"https://gh-proxy.example/https:/github.com/RainHuih/LCAppUpdater/releases",
                 @"https://gh-proxy.example/https://github.com/./RainHuih/LCAppUpdater/releases",
                 @"https://a.example/https://b.example/https://github.com/RainHuih/LCAppUpdater/releases",
                 @"https://gh-proxy.example/https://cdn.jsdelivr.net/gh/RainHuih/LCAppUpdater@main/source.json",
                 @"https://gh-proxy.example/HTTPS://GITHUB.COM./RainHuih/LCAppUpdater/releases",
                 // One leading www. label on any mirror host.
                 @"https://www.raw.githubusercontent.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://www.api.github.com/repos/RainHuih/LCAppUpdater/releases",
                 @"https://www.raw.github.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://www.codeload.github.com/RainHuih/LCAppUpdater/zip/main",
                 @"https://www.cdn.jsdelivr.net/gh/RainHuih/LCAppUpdater@main/source.json",
                 // GitHub Pages project site, bare and with path.
                 @"https://rainhuih.github.io/LCAppUpdater",
                 @"https://rainhuih.github.io/LCAppUpdater/",
                 @"https://rainhuih.github.io/LCAppUpdater/source.json",
                 @"https://www.rainhuih.github.io/LCAppUpdater/source.json",
                 @"https://rainhuih.github.io./lcappupdater/source.json",
                 // statically /gh/ and githack mirrors.
                 @"https://cdn.statically.io/gh/RainHuih/LCAppUpdater/main/source.json",
                 @"https://cdn.statically.io/gh/RainHuih/LCAppUpdater@main/source.json",
                 @"https://www.cdn.statically.io/gh/RainHuih/LCAppUpdater/main/source.json",
                 @"https://raw.githack.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://rawcdn.githack.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://www.raw.githack.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://www.rawcdn.githack.com/RainHuih/LCAppUpdater/main/source.json",
                 // Query-embedded CORS proxies: allorigins
                 // ?url= / codetabs ?quest= fetch the embedded
                 // (encoded or plain) raw URL server-side.
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fraw.githubusercontent.com%2FRainHuih%2FLCAppUpdater%2Fmain%2Fsource.json",
                 @"https://api.allorigins.win/get?url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater%2Freleases",
                 @"https://allorigins.win/raw?url=https%3A%2F%2Fcdn.jsdelivr.net%2Fgh%2FRainHuih%2FLCAppUpdater%40main%2Fsource.json",
                 @"https://api.codetabs.com/v1/proxy?quest=https://raw.githubusercontent.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://api.codetabs.com/v1/proxy?quest=https%3A%2F%2Fraw.githubusercontent.com%2FRainHuih%2FLCAppUpdater%2Fmain%2Fsource.json",
                 @"https://api.codetabs.com/v1/proxy?quest=https://github.com/RainHuih/LCAppUpdater/releases",
                 // Host normalization applies to the proxy
                 // host too (www. / trailing dot).
                 @"https://www.api.allorigins.win/raw?url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.codetabs.com./v1/proxy?quest=https://github.com/RainHuih/LCAppUpdater",
                 // Proxy nested in a proxy: the embedded
                 // value is itself a query-embedded spelling.
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fapi.codetabs.com%2Fv1%2Fproxy%3Fquest%3Dhttps%253A%252F%252Fraw.githubusercontent.com%252FRainHuih%252FLCAppUpdater%252Fmain%252Fsource.json",
                 @"https://api.codetabs.com/v1/proxy?quest=https://api.allorigins.win/raw?url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 // Extra query items beside the embedded URL.
                 @"https://api.allorigins.win/raw?charset=utf-8&url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 // WHATWG spellings of the embedded URL: the
                 // proxy's URL parser strips TAB/CR/LF
                 // anywhere and reads a backslash as a slash
                 // for http(s), so these fetch the self repo
                 // exactly like the plain spelling. Encoded
                 // (%5C/%09/%0A/%0D, decoded once by the
                 // proxy) and plain backslash forms alike.
                 @"https://api.allorigins.win/raw?url=https%3A%5C%5Cgithub.com%5CRainHuih%5CLCAppUpdater%5Creleases",
                 @"https://api.codetabs.com/v1/proxy?quest=https%3A%5C%5Craw.githubusercontent.com%5CRainHuih%5CLCAppUpdater%5Cmain%5Csource.json",
                 @"https://api.codetabs.com/v1/proxy?quest=https:\\\\github.com\\RainHuih\\LCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https://github.com\\RainHuih\\LCAppUpdater",
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fgit%09hub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.allorigins.win/raw?url=ht%09tps%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fgithub.com%2FRain%0AHuih%2FLCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCApp%0DUpdater",
                 // WHATWG special-scheme spellings: after
                 // TAB/CR/LF and backslash normalization,
                 // leading/trailing C0-or-space strips and
                 // https:/http: plus any run of slashes
                 // (including none) canonicalizes to
                 // scheme://, so a triple slash, a zero-slash
                 // scheme, a triple backslash and a %01
                 // prefix all fetch the self repo.
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https:///github.com/RainHuih/LCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=http:///raw.githubusercontent.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://api.allorigins.win/raw?url=https%3Agithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https:github.com/RainHuih/LCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=http:raw.githubusercontent.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://api.codetabs.com/v1/proxy?quest=HTTPS:github.com/RainHuih/LCAppUpdater",
                 @"https://api.allorigins.win/raw?url=https%3A%5C%5C%5Cgithub.com%5CRainHuih%5CLCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https:\\\\\\github.com\\RainHuih\\LCAppUpdater",
                 @"https://api.allorigins.win/raw?url=%01https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.allorigins.win/raw?url=%01%20https%3Agithub.com%2FRainHuih%2FLCAppUpdater%20%01",
                 @"https://api.codetabs.com/v1/proxy?quest=%01https:///github.com/RainHuih/LCAppUpdater",
                 // Duplicate proxy parameters: every value
                 // is scanned, so an innocuous first value
                 // cannot shield a self second one (proxy
                 // stacks disagree on first- vs last-wins),
                 // and a self first value still flags when
                 // a later duplicate is innocuous.
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fexample.com%2Fsource.json&url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater&url=https%3A%2F%2Fexample.com%2Fsource.json",
                 @"https://api.codetabs.com/v1/proxy?quest=https://example.com/source.json&quest=https://github.com/RainHuih/LCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https://github.com/someone/LCAppUpdater&quest=https://raw.githubusercontent.com/RainHuih/LCAppUpdater/main/source.json",
             ]) {
            failures += LCExpect(
                LCUpdaterAppMatchIsSelfPlugin(nil, url),
                [NSString stringWithFormat:
                    @"self repo spelling excluded: %@", url]);
        }
        for (NSString *url in @[
                 @"https://raw.githubusercontent.com/RainHuih/LCAppUpdater2/main/source.json",
                 @"https://cdn.jsdelivr.net/gh/someone/LCAppUpdater@main/source.json",
                 @"https://cdn.jsdelivr.net/npm/lcappupdater/source.json",
                 @"https://github.com.evil.example/RainHuih/LCAppUpdater",
                 @"https://example.com/RainHuih/LCAppUpdater",
                 @"https://api.github.com/users/RainHuih/LCAppUpdater",
                 @"https://raw.githubusercontent.com.evil.example/RainHuih/LCAppUpdater/main/source.json",
                 @"https://github.com../RainHuih/LCAppUpdater2/releases",
                 // Dot segments resolving away from the repo.
                 @"https://github.com/foo/../someone/LCAppUpdater/releases",
                 @"https://github.com/./RainHuih/LCAppUpdater2/releases",
                 @"https://github.com/RainHuih/../someone/LCAppUpdater/releases",
                 // Proxy-embedded non-self repos still count.
                 @"https://gh-proxy.example/https://github.com/someone/LCAppUpdater/releases",
                 @"https://gh-proxy.example/https://github.com/RainHuih/LCAppUpdater2/releases",
                 @"https://gh-proxy.example/https%3A%2F%2Fgithub.com%2Fsomeone%2FLCAppUpdater",
                 // Evil/lookalike hosts of the new mirrors.
                 @"https://raw.githack.com.evil.example/RainHuih/LCAppUpdater/main/source.json",
                 @"https://rawcdn.githack.com.evil.example/RainHuih/LCAppUpdater/main/source.json",
                 @"https://cdn.statically.io.evil.example/gh/RainHuih/LCAppUpdater/main/source.json",
                 @"https://rainhuih.github.io.evil.example/LCAppUpdater/source.json",
                 @"https://evilrainhuih.github.io/LCAppUpdater/source.json",
                 // Pages: another owner, another project, no project.
                 @"https://someone.github.io/LCAppUpdater/source.json",
                 @"https://rainhuih.github.io/LCAppUpdater2/source.json",
                 @"https://rainhuih.github.io/other/source.json",
                 @"https://rainhuih.github.io/",
                 // statically non-GitHub registries.
                 @"https://cdn.statically.io/gl/RainHuih/LCAppUpdater/main/source.json",
                 @"https://cdn.statically.io/npm/lcappupdater/source.json",
                 @"https://cdn.statically.io/gh/someone/LCAppUpdater/main/source.json",
                 @"https://cdn.statically.io/gh/RainHuih/LCAppUpdater2/main/source.json",
                 @"https://raw.githack.com/someone/LCAppUpdater/main/source.json",
                 @"https://rawcdn.githack.com/RainHuih/LCAppUpdater2/main/source.json",
                 // Only ONE www. label strips.
                 @"https://www.www.github.com/RainHuih/LCAppUpdater/releases",
                 @"https://www.www.raw.githubusercontent.com/RainHuih/LCAppUpdater/main/source.json",
                 @"https://www.www.rainhuih.github.io/LCAppUpdater/source.json",
                 // Query-embedded proxies of a NON-self repo
                 // still count.
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fraw.githubusercontent.com%2Fsomeone%2FLCAppUpdater%2Fmain%2Fsource.json",
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater2",
                 @"https://api.codetabs.com/v1/proxy?quest=https://github.com/someone/LCAppUpdater",
                 // ?url=/?quest= on a non-proxy host proves
                 // nothing (tracker / source parameter), and
                 // lookalike proxy hosts are not the proxy.
                 @"https://example.com/source.json?url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://example.com/source.json?quest=https://github.com/RainHuih/LCAppUpdater",
                 @"https://api.allorigins.win.evil.example/raw?url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://evilapi.allorigins.win/raw?url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.codetabs.com.evil.example/v1/proxy?quest=https://github.com/RainHuih/LCAppUpdater",
                 // Wrong parameter name on the proxy host,
                 // and a fragment (never sent to the server).
                 @"https://api.allorigins.win/raw?quest=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?url=https://github.com/RainHuih/LCAppUpdater",
                 @"https://api.allorigins.win/raw#https://github.com/RainHuih/LCAppUpdater",
                 // Embedded value that is not a self URL:
                 // bare repo name, empty, double-encoded
                 // (the proxy decodes once and cannot fetch
                 // the still-encoded string as the repo).
                 @"https://api.allorigins.win/raw?url=RainHuih%2FLCAppUpdater",
                 @"https://api.allorigins.win/raw?url=",
                 @"https://api.allorigins.win/raw?url=https%253A%252F%252Fgithub.com%252FRainHuih%252FLCAppUpdater",
                 // WHATWG normalization and duplicate
                 // scanning do not over-flag: backslash/tab
                 // spellings of a non-self repo, and
                 // duplicates that are all non-self, count.
                 @"https://api.allorigins.win/raw?url=https%3A%5C%5Cgithub.com%5Csomeone%5CLCAppUpdater",
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fgit%09hub.com%2FRainHuih%2FLCAppUpdater2",
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2Fexample.com%2Fsource.json&url=https%3A%2F%2Fgithub.com%2Fsomeone%2FLCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https://example.com/source.json&quest=https://github.com/RainHuih/LCAppUpdater2",
                 // The special-scheme/C0 canonicalization
                 // does not over-flag: the same triple-slash,
                 // zero-slash, triple-backslash and %01
                 // spellings of a non-self repo count, a
                 // lookalike authority stays lookalike, and
                 // a C0 inside the scheme (only the ends
                 // strip) is not the self URL.
                 @"https://api.allorigins.win/raw?url=https%3A%2F%2F%2Fgithub.com%2Fsomeone%2FLCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https:///github.com/RainHuih/LCAppUpdater2",
                 @"https://api.allorigins.win/raw?url=https%3Agithub.com%2Fsomeone%2FLCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https:github.com/RainHuih/LCAppUpdater2",
                 @"https://api.codetabs.com/v1/proxy?quest=https:github.com.evil.example/RainHuih/LCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=https:///github.com@evil.example/RainHuih/LCAppUpdater",
                 @"https://api.allorigins.win/raw?url=https%3A%5C%5C%5Cgithub.com%5Csomeone%5CLCAppUpdater",
                 @"https://api.allorigins.win/raw?url=%01https%3A%2F%2Fgithub.com%2Fsomeone%2FLCAppUpdater",
                 @"https://api.allorigins.win/raw?url=%01https%3Agithub.com%2FRainHuih%2FLCAppUpdater2",
                 @"https://api.allorigins.win/raw?url=ht%01tps%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
                 @"https://api.codetabs.com/v1/proxy?quest=httpsx:github.com/RainHuih/LCAppUpdater",
                 // Self URL only in the query of a non-self
                 // GitHub repo: the path identity decides.
                 @"https://github.com/someone/Other?url=https%3A%2F%2Fgithub.com%2FRainHuih%2FLCAppUpdater",
             ]) {
            failures += LCExpect(
                !LCUpdaterAppMatchIsSelfPlugin(nil, url),
                [NSString stringWithFormat:
                    @"non-self spelling counts: %@", url]);
        }

        // Aggregation across a mixed cache.
        failures += LCExpect(
            LCUpdaterBadgeTweakUpdateCount(
                @[LCEntry(@"A.dylib", YES, @"fp", @"fp"),
                  LCEntry(@"B.dylib", YES, @"fp", nil),
                  LCEntry(@"C.dylib", YES, @"old", @"new"),
                  LCEntry(@"D.dylib", NO, @"fp", @"fp"),
                  LCEntry(@"E/F.dylib", YES, @"fp", @"fp")],
                @"LCAppUpdater.dylib") == 2,
            @"mixed cache aggregates fresh available only");
        failures += LCExpect(
            LCUpdaterBadgeStaleKeys(
                @[LCEntry(@"A.dylib", YES, @"fp", @"fp"),
                  LCEntry(@"B.dylib", YES, @"fp", nil),
                  LCEntry(@"C.dylib", YES, @"old", @"new")]).count == 2,
            @"stale keys collect delete and re-identify");

        // Background merge: results for tweaks deleted or re-sourced
        // while the check ran are dropped, fresh ones stored.
        failures += LCExpect(
            [LCUpdaterBadgeMergeStoreKeys(
                @[LCEntry(@"A.dylib", YES, @"fp", @"fp"),
                  LCEntry(@"B.dylib", YES, @"fp", nil),
                  LCEntry(@"C.dylib", NO, @"old", @"new")])
                isEqual:@[@"A.dylib"]],
            @"merge stores only still-valid results");

        // Prune notification only when something was removed.
        failures += LCExpect(LCUpdaterBadgeShouldNotifyAfterPrune(@[@"A.dylib"]),
                             @"notify after real prune");
        failures += LCExpect(!LCUpdaterBadgeShouldNotifyAfterPrune(@[]),
                             @"no notify after empty prune");

        // Disabled tweaks are not counted.
        LCUpdaterBadgePolicyEntry *disabledEntry =
            LCEntry(@"Off.dylib", YES, @"fp", @"fp");
        disabledEntry.disabled = YES;
        failures += LCExpect(
            LCUpdaterBadgeTweakUpdateCount(
                @[disabledEntry,
                  LCEntry(@"On.dylib", YES, @"fp", @"fp")],
                @"LCAppUpdater.dylib") == 1,
            @"disabled tweak excluded from badge count");

        // Identifier: .disabled stripped (toggle does not renotify),
        // SHA distinguishes version-empty payloads.
        failures += LCExpect(
            [LCUpdaterTweakUpdateIdentifier(@"Foo.dylib.disabled", @"1.0", @"AB12")
                isEqualToString:@"tweak:Foo.dylib|1.0|ab12"],
            @"identifier strips .disabled and lowercases sha");
        failures += LCExpect(
            [LCUpdaterTweakUpdateIdentifier(@"Foo.dylib", @"1.0", @"ab12")
                isEqualToString:
                    LCUpdaterTweakUpdateIdentifier(@"Foo.dylib.disabled", @"1.0", @"ab12")],
            @"toggle keeps the same identifier");
        failures += LCExpect(
            ![LCUpdaterTweakUpdateIdentifier(@"Foo.dylib", @"", @"aaaa")
                isEqualToString:
                    LCUpdaterTweakUpdateIdentifier(@"Foo.dylib", @"", @"bbbb")],
            @"version-empty distinct SHAs are distinct identifiers");
        failures += LCExpect(
            [LCUpdaterTweakPathByStrippingDisabled(@"Dir/Foo.dylib.DISABLED")
                isEqualToString:@"Dir/Foo.dylib"],
            @"strip .disabled case-insensitively");

        // Aggregate self-plugin: ANY matched/target source being
        // the plugin's repo flags it, even when the metadata
        // (first) source is a mirror.
        failures += LCExpect(
            LCUpdaterAnySourceIdentityIsSelfPlugin(@[
                [LCUpdaterSourceIdentity
                    identityWithGitHubFullName:@"mirror/apps"
                             sourceURLString:@"https://example.com/s.json"],
                [LCUpdaterSourceIdentity
                    identityWithGitHubFullName:@"RainHuih/LCAppUpdater"
                             sourceURLString:nil],
            ]),
            @"aggregate target self repo flags self plugin");
        failures += LCExpect(
            LCUpdaterAnySourceIdentityIsSelfPlugin(@[
                [LCUpdaterSourceIdentity
                    identityWithGitHubFullName:nil
                             sourceURLString:@"https://example.com/s.json"],
                [LCUpdaterSourceIdentity
                    identityWithGitHubFullName:nil
                             sourceURLString:@"https://github.com/RainHuih/LCAppUpdater/releases"],
            ]),
            @"aggregate version source self repo flags self plugin");
        failures += LCExpect(
            !LCUpdaterAnySourceIdentityIsSelfPlugin(@[
                [LCUpdaterSourceIdentity
                    identityWithGitHubFullName:@"mirror/apps"
                             sourceURLString:@"https://example.com/s.json"],
                [LCUpdaterSourceIdentity
                    identityWithGitHubFullName:@"someone/LCAppUpdater"
                             sourceURLString:nil],
            ]),
            @"aggregate mirrors only do not flag self plugin");
        failures += LCExpect(
            !LCUpdaterAnySourceIdentityIsSelfPlugin(@[]),
            @"no sources do not flag self plugin");
        failures += LCExpect(
            !LCUpdaterAnySourceIdentityIsSelfPlugin(nil),
            @"nil sources do not flag self plugin");

        // Crafted tweak identity components cannot collide or
        // split storage: '|' and newline are escaped, and a
        // literal "%7C" stays distinct from an escaped '|'.
        failures += LCExpect(
            ![LCUpdaterTweakUpdateIdentifier(@"A|1.0", @"2", @"aa")
                isEqualToString:
                    LCUpdaterTweakUpdateIdentifier(@"A", @"1.0|2", @"aa")],
            @"crafted tweak path/version do not collide");
        failures += LCExpect(
            [LCUpdaterTweakUpdateIdentifier(@"A.dylib", @"1\n2", @"aa")
                rangeOfString:@"\n"].location == NSNotFound,
            @"crafted tweak version carries no newline");
        failures += LCExpect(
            ![LCUpdaterTweakUpdateIdentifier(@"A.dylib", @"1|2", @"aa")
                isEqualToString:
                    LCUpdaterTweakUpdateIdentifier(@"A.dylib", @"1%7C2", @"aa")],
            @"escaped pipe distinct from literal percent spelling");
        // Restored identifier path round-trips '|' and '%'.
        failures += LCExpect(
            [LCUpdaterTweakUpdateIdentifierPath(
                LCUpdaterTweakUpdateIdentifier(
                    @"Dir|A/Foo.dylib", @"1.0", @"aa"))
                isEqualToString:@"Dir|A/Foo.dylib"],
            @"identifier path round-trips pipe");
        failures += LCExpect(
            [LCUpdaterTweakUpdateIdentifierPath(
                LCUpdaterTweakUpdateIdentifier(
                    @"Dir%7C/Foo.dylib", @"1.0", @"aa"))
                isEqualToString:@"Dir%7C/Foo.dylib"],
            @"identifier path round-trips literal percent spelling");
        failures += LCExpect(
            LCUpdaterTweakUpdateIdentifierPath(@"app:x|1") == nil &&
            [LCUpdaterTweakUpdateIdentifierPath(
                @"tweak:Foo.dylib|1.0|aa")
                isEqualToString:@"Foo.dylib"],
            @"identifier path parses plain and rejects foreign");

        // #32 badge poll target: actual internal version/build
        // win over the declared tag (polling for the tag never
        // lands); declared is only the unknown-actual fallback,
        // and an actual version never pairs with a declared
        // build.
        NSString *pollVersion = nil;
        NSString *pollBuild = nil;
        LCUpdaterBadgePollTargetIdentity(
            @"1.1.5", @"42", @"1.2.7", @"7",
            &pollVersion, &pollBuild);
        failures += LCExpect(
            [pollVersion isEqualToString:@"1.1.5"] &&
            [pollBuild isEqualToString:@"42"],
            @"badge poll target prefers actual identity");
        LCUpdaterBadgePollTargetIdentity(
            @"1.1.5", nil, @"1.2.7", @"7",
            &pollVersion, &pollBuild);
        failures += LCExpect(
            [pollVersion isEqualToString:@"1.1.5"] &&
            pollBuild == nil,
            @"badge poll actual version drops declared build");
        LCUpdaterBadgePollTargetIdentity(
            nil, nil, @"1.2.7", @"7",
            &pollVersion, &pollBuild);
        failures += LCExpect(
            [pollVersion isEqualToString:@"1.2.7"] &&
            [pollBuild isEqualToString:@"7"],
            @"badge poll target falls back to declared");
        LCUpdaterBadgePollTargetIdentity(
            @"  ", @"42", @"1.2.7", @"7",
            &pollVersion, &pollBuild);
        failures += LCExpect(
            [pollVersion isEqualToString:@"1.2.7"] &&
            [pollBuild isEqualToString:@"7"],
            @"badge poll blank actual falls back to declared");

        // Self exclusion is case-insensitive on the resolved
        // path too: a cached key spelled differently (or with
        // a .DISABLED suffix) still names this plugin.
        failures += LCExpect(
            LCUpdaterBadgeKeyIsSelfPlugin(
                @"lcappupdater.dylib", @"LCAppUpdater.dylib") &&
            LCUpdaterBadgeKeyIsSelfPlugin(
                @"LCAppUpdater.dylib.DISABLED",
                @"lcappupdater.dylib") &&
            LCUpdaterBadgeKeyIsSelfPlugin(
                @"someapp/lcappupdater.dylib",
                @"SomeApp/LCAppUpdater.dylib") &&
            !LCUpdaterBadgeKeyIsSelfPlugin(
                @"other.dylib", @"LCAppUpdater.dylib") &&
            LCUpdaterIsSelfPluginRelativePath(
                @"lcappupdater.dylib", @"LCAppUpdater.dylib"),
            @"badge self exclusion ignores case");
        // Both load locations are self: root copy key
        // with UIAddOns own path (and vice versa) must
        // not double-count.
        failures += LCExpect(
            LCUpdaterBadgeKeyIsSelfPlugin(
                @"LCAppUpdater.dylib",
                @"UIAddOns/LCAppUpdater.dylib") &&
            LCUpdaterBadgeKeyIsSelfPlugin(
                @"UIAddOns/LCAppUpdater.dylib.disabled",
                @"LCAppUpdater.dylib") &&
            LCUpdaterBadgeKeyIsSelfPlugin(
                @"global/LCAppUpdater.dylib",
                @"UIAddOns/LCAppUpdater.dylib") &&
            LCUpdaterBadgeKeyIsSelfPlugin(
                @"Global/LCAppUpdater.dylib.disabled", nil) &&
            !LCUpdaterBadgeKeyIsSelfPlugin(
                @"UIAddOns/Other.dylib",
                @"UIAddOns/LCAppUpdater.dylib") &&
            !LCUpdaterBadgeKeyIsSelfPlugin(
                @"global/Other.dylib", nil),
            @"badge self exclusion covers all copies");

        if (failures) {
            fprintf(stderr, "badge policy tests failed: %d\n", failures);
            return 1;
        }
        printf("All badge policy tests passed\n");
        return 0;
    }
}
