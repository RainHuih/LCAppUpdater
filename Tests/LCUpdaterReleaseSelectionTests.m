// LCAppUpdater — macOS tests for GitHub Release/.dylib selection.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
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

    return failures == 0 ? 0 : 1;
}
