// LCAppUpdater — macOS tests for the unified GitHub repo import
// policy (Issue #30): asset classification, tweak asset names,
// and the routing verdict the single import entry relies on.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterRepoImportPolicy.h"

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

static NSDictionary *LCRelease(BOOL draft, NSArray<NSString *> *assetNames) {
    NSMutableArray *assets = [NSMutableArray array];
    for (NSString *name in assetNames) {
        [assets addObject:@{@"name": name}];
    }
    return @{@"draft": @(draft), @"assets": assets};
}

int main(void) {
    @autoreleasepool {
        int failures = 0;

        // Classification: each kind alone, both, neither.
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(
                @[LCRelease(NO, @[@"App.ipa", @"notes.txt"])]) ==
                LCUpdaterRepoAssetIPA,
            @"ipa-only repo classified as app source");
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(
                @[LCRelease(NO, @[@"App.tipa"])]) ==
                LCUpdaterRepoAssetIPA,
            @"tipa counts as ipa");
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(
                @[LCRelease(NO, @[@"Tweak.dylib"])]) ==
                LCUpdaterRepoAssetTweak,
            @"dylib-only repo classified as tweak");
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(
                @[LCRelease(NO, @[@"com.example.tweak_1.0.deb"])]) ==
                LCUpdaterRepoAssetTweak,
            @"deb-only repo classified as tweak");
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(@[
                LCRelease(NO, @[@"Tweak.dylib"]),
                LCRelease(NO, @[@"App.ipa"]),
            ]) == (LCUpdaterRepoAssetIPA | LCUpdaterRepoAssetTweak),
            @"both kinds across releases classified as both");
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(
                @[LCRelease(NO, @[@"source.zip", @"README.md"])]) ==
                LCUpdaterRepoAssetNone,
            @"neither kind classified as none");
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(@[]) == LCUpdaterRepoAssetNone &&
            LCUpdaterRepoAssetsInReleases(nil) == LCUpdaterRepoAssetNone,
            @"empty and nil releases classified as none");

        // Drafts never route an import; prereleases still count
        // (only the draft flag is consulted).
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(
                @[LCRelease(YES, @[@"App.ipa", @"Tweak.dylib"])]) ==
                LCUpdaterRepoAssetNone,
            @"draft release assets ignored");
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(@[
                @{@"draft": @NO, @"prerelease": @YES,
                  @"assets": @[@{@"name": @"Tweak.deb"}]},
            ]) == LCUpdaterRepoAssetTweak,
            @"prerelease assets count");

        // Case-insensitive suffixes; a name merely containing the
        // suffix does not count.
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(
                @[LCRelease(NO, @[@"APP.IPA", @"Tweak.DyLib"])]) ==
                (LCUpdaterRepoAssetIPA | LCUpdaterRepoAssetTweak),
            @"asset suffixes are case-insensitive");
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(
                @[LCRelease(NO, @[@"App.ipa.zip", @"Tweak.dylib.txt",
                                  @"mydeb", @"ipa"])]) ==
                LCUpdaterRepoAssetNone,
            @"suffix must end the asset name");

        // Malformed payloads are ignored, never crash.
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(@[
                @"junk", @42, [NSNull null],
                @{@"assets": @"not-an-array"},
                @{@"assets": @[@"junk", @{@"name": @42},
                               @{@"name": [NSNull null]},
                               @{@"name": @"Tweak.dylib"}]},
            ]) == LCUpdaterRepoAssetTweak,
            @"malformed releases and assets ignored");

        // Tweak asset names: unique, Release order, drafts and
        // non-tweak assets excluded, first spelling kept.
        NSArray<NSString *> *names = LCUpdaterTweakAssetNamesInReleases(@[
            LCRelease(NO, @[@"Foo.dylib", @"App.ipa", @"Bar.deb"]),
            LCRelease(NO, @[@"foo.DYLIB", @"Baz.dylib"]),
            LCRelease(YES, @[@"Draft.dylib"]),
        ]);
        failures += LCExpect(
            [names isEqualToArray:@[@"Foo.dylib", @"Bar.deb", @"Baz.dylib"]],
            @"tweak asset names unique in release order");
        // NFC/NFD twins of one asset name collapse to one
        // picker row (first spelling kept).
        NSArray<NSString *> *twinNames =
            LCUpdaterTweakAssetNamesInReleases(@[
                LCRelease(NO, @[@"Caf\u00e9.dylib"]),
                LCRelease(NO, @[@"Cafe\u0301.dylib"]),
            ]);
        failures += LCExpect(
            twinNames.count == 1 &&
            [twinNames.firstObject isEqualToString:@"Caf\u00e9.dylib"],
            @"NFC/NFD asset twins dedupe");
        failures += LCExpect(
            LCUpdaterTweakAssetNamesInReleases(nil).count == 0 &&
            LCUpdaterTweakAssetNamesInReleases(
                @[LCRelease(NO, @[@"App.ipa"])]).count == 0,
            @"no tweak assets yields no names");

        // Routing verdict for every classification.
        failures += LCExpect(
            LCUpdaterRepoImportRouteForAssets(LCUpdaterRepoAssetIPA) ==
                LCUpdaterRepoImportRouteAppSource &&
            LCUpdaterRepoImportRouteForAssets(LCUpdaterRepoAssetTweak) ==
                LCUpdaterRepoImportRouteTweak &&
            LCUpdaterRepoImportRouteForAssets(
                LCUpdaterRepoAssetIPA | LCUpdaterRepoAssetTweak) ==
                LCUpdaterRepoImportRouteChoice &&
            LCUpdaterRepoImportRouteForAssets(LCUpdaterRepoAssetNone) ==
                LCUpdaterRepoImportRouteGuidance,
            @"routing verdict for all asset combinations");

        // Detection window: one bounded window for every entry.
        failures += LCExpect(
            LCUpdaterRepoImportWindowReleases == 100,
            @"detection window is the newest 100 releases");
        failures += LCExpect(
            LCUpdaterRepoImportScanShouldStop(
                LCUpdaterRepoAssetIPA | LCUpdaterRepoAssetTweak,
                20, 20, 20) &&
            LCUpdaterRepoImportScanShouldStop(
                LCUpdaterRepoAssetTweak, 100, 100, 100) &&
            LCUpdaterRepoImportScanShouldStop(
                LCUpdaterRepoAssetNone, 37, 17, 20) &&
            LCUpdaterRepoImportScanShouldStop(
                LCUpdaterRepoAssetNone, 0, 0, 0),
            @"scan stops on both kinds, full window, or short page");
        failures += LCExpect(
            !LCUpdaterRepoImportScanShouldStop(
                LCUpdaterRepoAssetTweak, 20, 20, 20) &&
            !LCUpdaterRepoImportScanShouldStop(
                LCUpdaterRepoAssetIPA, 99, 20, 20),
            @"scan continues inside the window on a full page");

        // Duplicate verdicts: never download-then-exists, never
        // an enabled twin beside a disabled copy.
        failures += LCExpect(
            LCUpdaterDuplicateImportActionForState(NO, NO, NO) ==
                LCUpdaterDuplicateImportProceed &&
            LCUpdaterDuplicateImportActionForState(YES, NO, YES) ==
                LCUpdaterDuplicateImportCheckUpdate &&
            LCUpdaterDuplicateImportActionForState(YES, NO, NO) ==
                LCUpdaterDuplicateImportBindSource &&
            LCUpdaterDuplicateImportActionForState(NO, YES, YES) ==
                LCUpdaterDuplicateImportEnableExisting &&
            LCUpdaterDuplicateImportActionForState(NO, YES, NO) ==
                LCUpdaterDuplicateImportEnableExisting &&
            LCUpdaterDuplicateImportActionForState(YES, YES, YES) ==
                LCUpdaterDuplicateImportConflictPair &&
            LCUpdaterDuplicateImportActionForState(YES, YES, NO) ==
                LCUpdaterDuplicateImportConflictPair,
            @"duplicate import verdict for every folder state");

        // Replace target: conflict pair replaces the enabled (live)
        // copy, never only the disabled one; disabled-only keeps
        // its disabled state.
        failures += LCExpect(
            LCUpdaterExistingCopyTargetForState(NO, NO) ==
                LCUpdaterExistingCopyTargetNone &&
            LCUpdaterExistingCopyTargetForState(YES, NO) ==
                LCUpdaterExistingCopyTargetEnabled &&
            LCUpdaterExistingCopyTargetForState(NO, YES) ==
                LCUpdaterExistingCopyTargetDisabled &&
            LCUpdaterExistingCopyTargetForState(YES, YES) ==
                LCUpdaterExistingCopyTargetConflictEnabled,
            @"existing-copy replace target for every folder state");

        // Bound .deb mapping: single dylib, name match, renamed
        // bound tweak (exactly one unmatched inner name), and the
        // ambiguous case that must refuse instead of twinning.
        failures += LCExpect(
            LCUpdaterDebBoundTargetIndex(@[@"Inner.dylib"], @"Renamed.dylib",
                                         @[@NO]) == 0 &&
            LCUpdaterDebBoundTargetIndex(
                @[@"A.dylib", @"B.dylib"], @"b.DYLIB",
                @[@YES, @YES]) == 1 &&
            LCUpdaterDebBoundTargetIndex(
                @[@"A.dylib", @"Inner.dylib"], @"Renamed.dylib",
                @[@YES, @NO]) == 1 &&
            LCUpdaterDebBoundTargetIndex(
                @[@"A.dylib", @"Inner.dylib"], @"Renamed.dylib",
                @[@NO, @NO]) == -2 &&
            LCUpdaterDebBoundTargetIndex(
                @[@"A.dylib", @"B.dylib"], @"Renamed.dylib",
                @[@YES, @YES]) == -2 &&
            LCUpdaterDebBoundTargetIndex(@[@"A.dylib"], nil, @[@NO]) == -1 &&
            LCUpdaterDebBoundTargetIndex(@[], @"Renamed.dylib", @[]) == -1,
            @"bound .deb target mapping incl. renamed and ambiguous");

        // A04: malformed draft counts as draft, not a release.
        failures += LCExpect(
            LCUpdaterRepoAssetsInReleases(@[
                @{@"draft": @[], @"assets": @[@{@"name": @"A.ipa"}]}]) ==
                LCUpdaterRepoAssetNone &&
            LCUpdaterRepoAssetsInReleases(@[
                @{@"assets": @[@{@"name": @"A.ipa"}]}]) !=
                LCUpdaterRepoAssetNone,
            @"A04 malformed draft is not a release");

        if (failures) {
            fprintf(stderr, "%d failure(s)\n", failures);
            return 1;
        }
        printf("All repo import policy tests passed.\n");
        return 0;
    }
}
