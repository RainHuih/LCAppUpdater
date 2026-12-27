// LCAppUpdater — macOS tests for GitHub Release/.dylib selection.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterReleaseSelection.h"

static NSDictionary *LCRelease(NSString *tag,
                               BOOL prerelease,
                               BOOL draft,
                               NSArray<NSString *> *assetNames) {
    NSMutableArray *assets = [NSMutableArray array];
    for (NSString *name in assetNames) {
        [assets addObject:@{
            @"name": name,
            @"browser_download_url": [@"https://example.com/" stringByAppendingString:name],
            @"url": [@"https://api.github.com/assets/" stringByAppendingString:name],
            @"size": @(1024),
            @"digest": [@"sha256:" stringByAppendingString:name],
        }];
    }
    return @{
        @"tag_name": tag,
        @"body": [@"notes for " stringByAppendingString:tag],
        @"draft": @(draft),
        @"prerelease": @(prerelease),
        @"assets": assets,
    };
}

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCExpectTag(NSString *name,
                       NSArray<NSDictionary *> *releases,
                       NSString *explicitName,
                       NSString *preferredName,
                       NSString *expectedTag) {
    LCUpdaterReleaseSelection *selection = LCUpdaterSelectReleaseForDylib(
        releases, explicitName, preferredName, YES);
    if (![selection.releaseJSON[@"tag_name"] isEqual:expectedTag]) {
        return LCFail(name);
    }
    return LCPass(name);
}

int main(void) {
    int failures = 0;
    NSArray<NSDictionary *> *example = @[
        LCRelease(@"1.0.48", NO, NO, @[@"LCFloatingMenu.dylib"]),
        LCRelease(@"sidestore-translator-settings", YES, NO, @[@"SideStoreTranslator.dylib"]),
        LCRelease(@"1.0.47", NO, NO, @[@"LCFloatingMenu.dylib"]),
    ];
    failures += LCExpectTag(@"example: stable floating-menu asset",
                            example, nil, @"LCFloatingMenu.dylib", @"1.0.48");
    failures += LCExpectTag(@"example: older pre-release translator asset",
                            example, nil, @"SideStoreTranslator.dylib", @"sidestore-translator-settings");

    NSArray<NSDictionary *> *differentPlugins = @[
        LCRelease(@"2.0.0", NO, NO, @[@"PluginB.dylib"]),
        LCRelease(@"1.9.0", NO, NO, @[@"PluginA.dylib"]),
    ];
    failures += LCExpectTag(@"explicit asset finds older Release",
                            differentPlugins, @"PluginA.dylib", @"PluginA.dylib", @"1.9.0");
    LCUpdaterReleaseSelection *missing = LCUpdaterSelectReleaseForDylib(
        differentPlugins, @"Missing.dylib", @"PluginA.dylib", YES);
    if (missing) {
        failures += LCFail(@"explicit missing asset never falls back");
    } else {
        failures += LCPass(@"explicit missing asset never falls back");
    }

    failures += LCExpectTag(@"preferred filename is case-insensitive",
                            differentPlugins, nil, @"plugina.DYLIB", @"1.9.0");

    NSArray<NSDictionary *> *stableWins = @[
        LCRelease(@"3.0.0-beta", YES, NO, @[@"PluginA.dylib"]),
        LCRelease(@"2.9.0", NO, NO, @[@"PluginA.dylib"]),
    ];
    failures += LCExpectTag(@"stable Release wins over newer pre-release",
                            stableWins, nil, @"PluginA.dylib", @"2.9.0");

    NSArray<NSDictionary *> *onlyPrerelease = @[
        LCRelease(@"3.0.0-beta", YES, NO, @[@"PluginA.dylib"]),
        LCRelease(@"2.0.0", NO, NO, @[@"PluginB.dylib"]),
    ];
    failures += LCExpectTag(@"pre-release is used when no stable match exists",
                            onlyPrerelease, nil, @"PluginA.dylib", @"3.0.0-beta");

    LCUpdaterReleaseSelection *ambiguous = LCUpdaterSelectReleaseForDylib(
        differentPlugins, nil, @"Renamed.dylib", YES);
    if (ambiguous) {
        failures += LCFail(@"multiple distinct assets are ambiguous");
    } else {
        failures += LCPass(@"multiple distinct assets are ambiguous");
    }

    NSArray<NSDictionary *> *singleAsset = @[
        LCRelease(@"2.0.0", NO, NO, @[]),
        LCRelease(@"1.0.0", NO, NO, @[@"LegacyName.dylib"]),
    ];
    failures += LCExpectTag(@"single distinct asset is a fallback",
                            singleAsset, nil, @"Renamed.dylib", @"1.0.0");
    LCUpdaterReleaseSelection *notDecisive = LCUpdaterSelectReleaseForDylib(
        singleAsset, nil, @"Renamed.dylib", NO);
    if (notDecisive) {
        failures += LCFail(@"single-asset fallback does not stop pagination");
    } else {
        failures += LCPass(@"single-asset fallback does not stop pagination");
    }

    NSArray<NSDictionary *> *drafts = @[
        LCRelease(@"draft", NO, YES, @[@"DraftOnly.dylib"]),
        LCRelease(@"2.0.0", NO, NO, @[@"PluginB.dylib"]),
        LCRelease(@"1.0.0", NO, NO, @[@"PluginA.dylib"]),
        LCRelease(@"0.9.0", YES, NO, @[@"PluginB.dylib"]),
    ];
    NSArray<NSString *> *names = LCUpdaterDylibAssetNamesInReleases(drafts);
    NSArray<NSString *> *expectedNames = @[@"PluginB.dylib", @"PluginA.dylib"];
    if (![names isEqual:expectedNames]) {
        failures += LCFail(@"asset names are unique, newest-first, draft-free");
    } else {
        failures += LCPass(@"asset names are unique, newest-first, draft-free");
    }

    LCUpdaterReleaseSelection *emptySelection = LCUpdaterSelectReleaseForDylib(
        @[], nil, @"PluginA.dylib", YES);
    NSArray<NSString *> *emptyNames = LCUpdaterDylibAssetNamesInReleases(@[]);
    if (emptySelection || emptyNames.count != 0) {
        failures += LCFail(@"empty history has no selection or asset names");
    } else {
        failures += LCPass(@"empty history has no selection or asset names");
    }

    NSArray<NSDictionary *> *duplicateNames = @[
        LCRelease(@"3.0.0", NO, NO, @[@"PluginA.dylib", @"plugina.DYLIB"]),
        LCRelease(@"2.0.0", NO, NO, @[@"PLUGINA.dylib"]),
    ];
    NSArray<NSString *> *deduplicated = LCUpdaterDylibAssetNamesInReleases(duplicateNames);
    if (![deduplicated isEqual:@[@"PluginA.dylib"]]) {
        failures += LCFail(@"asset names deduplicate case-insensitively");
    } else {
        failures += LCPass(@"asset names deduplicate case-insensitively");
    }

    NSArray<NSDictionary *> *prereleases = @[
        LCRelease(@"3.1.0-beta", YES, NO, @[@"PluginA.dylib"]),
        LCRelease(@"3.0.0-beta", YES, NO, @[@"PluginA.dylib"]),
    ];
    failures += LCExpectTag(@"newest pre-release wins when only pre-releases match",
                            prereleases, nil, @"PluginA.dylib", @"3.1.0-beta");

    // Beta channel selection: newest by version, prereleases optional.
    NSArray<NSDictionary *> *channel = @[
        LCRelease(@"v1.5.22-beta.2", YES, NO, @[@"LCAppUpdater.dylib"]),
        LCRelease(@"v1.5.21", NO, NO, @[@"LCAppUpdater.dylib"]),
        LCRelease(@"v1.5.22-beta.10", YES, NO, @[@"LCAppUpdater.dylib"]),
        LCRelease(@"v1.5.23-beta.1", YES, YES, @[@"LCAppUpdater.dylib"]),
    ];
    LCUpdaterReleaseSelection *betaPick =
        LCUpdaterSelectNewestRelease(channel, @"LCAppUpdater.dylib", YES);
    failures += [betaPick.releaseJSON[@"tag_name"] isEqual:@"v1.5.22-beta.10"] &&
                    betaPick.isPrerelease
        ? LCPass(@"beta channel picks newest beta (beta.10 > beta.2, draft skipped)")
        : LCFail(@"beta channel picks newest beta (beta.10 > beta.2, draft skipped)");
    LCUpdaterReleaseSelection *stablePick =
        LCUpdaterSelectNewestRelease(channel, @"LCAppUpdater.dylib", NO);
    failures += [stablePick.releaseJSON[@"tag_name"] isEqual:@"v1.5.21"] &&
                    !stablePick.isPrerelease
        ? LCPass(@"stable channel ignores prereleases")
        : LCFail(@"stable channel ignores prereleases");
    NSArray<NSDictionary *> *formal = @[
        LCRelease(@"v1.5.22-beta.10", YES, NO, @[@"LCAppUpdater.dylib"]),
        LCRelease(@"v1.5.22", NO, NO, @[@"LCAppUpdater.dylib"]),
    ];
    LCUpdaterReleaseSelection *formalPick =
        LCUpdaterSelectNewestRelease(formal, @"LCAppUpdater.dylib", YES);
    failures += [formalPick.releaseJSON[@"tag_name"] isEqual:@"v1.5.22"]
        ? LCPass(@"formal release beats its betas")
        : LCFail(@"formal release beats its betas");
    failures += LCUpdaterSelectNewestRelease(channel, @"Other.dylib", YES) == nil
        ? LCPass(@"missing asset yields no selection")
        : LCFail(@"missing asset yields no selection");

    // Named tweak asset (.deb): stable wins over a newer
    // pre-release, drafts are skipped, exact name required.
    NSArray<NSDictionary *> *debRepo = @[
        LCRelease(@"2.0.0-beta.1", YES, NO, @[@"Tweak.deb"]),
        LCRelease(@"1.9.0", NO, NO, @[@"Tweak.deb", @"Other.dylib"]),
        LCRelease(@"1.8.0", NO, YES, @[@"Tweak.deb"]),
    ];
    LCUpdaterReleaseSelection *debPick =
        LCUpdaterSelectReleaseForTweakAsset(debRepo, @"Tweak.deb");
    failures += [debPick.releaseJSON[@"tag_name"] isEqual:@"1.9.0"] &&
                    [debPick.assetName isEqual:@"Tweak.deb"] &&
                    !debPick.isPrerelease
        ? LCPass(@"named deb asset prefers stable release")
        : LCFail(@"named deb asset prefers stable release");
    NSArray<NSDictionary *> *debPrereleaseOnly = @[
        LCRelease(@"2.0.0-beta.1", YES, NO, @[@"Tweak.deb"]),
    ];
    failures += LCUpdaterSelectReleaseForTweakAsset(
                    debPrereleaseOnly, @"Tweak.deb").isPrerelease
        ? LCPass(@"named deb asset falls back to prerelease")
        : LCFail(@"named deb asset falls back to prerelease");
    failures += LCUpdaterSelectReleaseForTweakAsset(debRepo, @"Missing.deb") == nil &&
                    LCUpdaterSelectReleaseForTweakAsset(debRepo, @"tweak.deb") == nil &&
                    LCUpdaterSelectReleaseForTweakAsset(debRepo, @"") == nil
        ? LCPass(@"named tweak asset requires exact name")
        : LCFail(@"named tweak asset requires exact name");
    // Preserved behaviour: one .dylib plus a .deb still resolves
    // the .dylib by the single-asset fallback.
    failures += LCExpectTag(@"single dylib fallback ignores deb asset",
                            @[LCRelease(@"1.0.0", NO, NO,
                                        @[@"Only.dylib", @"Tweak.deb"])],
                            nil, nil, @"1.0.0");

    // Pagination: fail-closed on any page error, even after page 1.
    failures += LCUpdaterReleasePageAction(500, NO, 0, 2, 5) == LCUpdaterPageActionFail
        ? LCPass(@"later page HTTP failure fails scan") : LCFail(@"later page HTTP failure fails scan");
    failures += LCUpdaterReleasePageAction(200, NO, 0, 2, 5) == LCUpdaterPageActionFail
        ? LCPass(@"later page invalid JSON fails scan") : LCFail(@"later page invalid JSON fails scan");
    failures += LCUpdaterReleasePageAction(200, YES, 100, 1, 5) == LCUpdaterPageActionContinue
        ? LCPass(@"full page continues") : LCFail(@"full page continues");
    failures += LCUpdaterReleasePageAction(200, YES, 37, 2, 5) == LCUpdaterPageActionComplete
        ? LCPass(@"short page completes") : LCFail(@"short page completes");
    failures += LCUpdaterReleasePageAction(200, YES, 100, 5, 5) == LCUpdaterPageActionComplete
        ? LCPass(@"page bound completes") : LCFail(@"page bound completes");

    // Offer validity: channel match + last check success required.
    failures += LCUpdaterOfferIsActionable(YES, YES, YES, YES)
        ? LCPass(@"same-channel successful offer actionable") : LCFail(@"same-channel successful offer actionable");
    failures += !LCUpdaterOfferIsActionable(YES, YES, YES, NO)
        ? LCPass(@"failed refresh blocks offer") : LCFail(@"failed refresh blocks offer");
    failures += !LCUpdaterOfferIsActionable(YES, YES, NO, YES)
        ? LCPass(@"cross-channel offer blocked") : LCFail(@"cross-channel offer blocked");
    failures += !LCUpdaterOfferIsActionable(NO, NO, NO, YES)
        ? LCPass(@"no offer not actionable") : LCFail(@"no offer not actionable");

    // A04: malformed prerelease reads as prerelease, never stable.
    NSArray *malformedPre = @[@{@"tag_name": @"2.0.0", @"draft": @NO,
        @"prerelease": @[], @"assets": @[@{@"name": @"T.dylib"}]}];
    failures += LCUpdaterSelectReleaseForDylib(malformedPre, nil, nil, YES)
                    .isPrerelease
        ? LCPass(@"A04 malformed prerelease not stable")
        : LCFail(@"A04 malformed prerelease not stable");

    // A04 in the newest-release selector too: malformed
    // prerelease is excluded from the stable channel and
    // flagged prerelease when prereleases are included.
    failures += LCUpdaterSelectNewestRelease(malformedPre, @"T.dylib", NO) == nil
        ? LCPass(@"A04 malformed prerelease excluded from stable")
        : LCFail(@"A04 malformed prerelease excluded from stable");
    failures += LCUpdaterSelectNewestRelease(malformedPre, @"T.dylib", YES)
                    .isPrerelease
        ? LCPass(@"A04 malformed prerelease flagged in beta channel")
        : LCFail(@"A04 malformed prerelease flagged in beta channel");
    NSArray *malformedDictPre = @[@{@"tag_name": @"2.0.0", @"draft": @NO,
        @"prerelease": @{}, @"assets": @[@{@"name": @"T.dylib"}]}];
    failures += LCUpdaterSelectNewestRelease(malformedDictPre, @"T.dylib", NO) == nil &&
                LCUpdaterSelectReleaseForTweakAsset(malformedDictPre, @"T.dylib")
                    .isPrerelease
        ? LCPass(@"A04 dictionary prerelease never stable")
        : LCFail(@"A04 dictionary prerelease never stable");

    return failures == 0 ? 0 : 1;
}
