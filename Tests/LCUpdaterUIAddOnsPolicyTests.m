// LCAppUpdater — host tests for UIAddOns migration policy:
// already-there, outside-root, disabled never resurrects,
// identical SHA skips, stale copy overwrites, sibling sync.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterUIAddOnsPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
        NSString *root = @"/home/Documents/Tweaks";
        NSString *legacy = [root stringByAppendingPathComponent:
            @"LCAppUpdater.dylib"];
        NSString *target = LCUpdaterUIAddOnsTargetPath(root);
        CHECK([target isEqualToString:
            @"/home/Documents/Tweaks/UIAddOns/LCAppUpdater.dylib"],
            "target path");
        CHECK(LCUpdaterPathIsInUIAddOns(target, root),
              "in UIAddOns");
        CHECK(!LCUpdaterPathIsInUIAddOns(legacy, root),
              "legacy root not UIAddOns");
        CHECK(!LCUpdaterPathIsInUIAddOns(
            @"/home/Documents/Tweaks/UIAddOns/sub/LCAppUpdater.dylib",
            root), "nested not direct UIAddOns");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  target, root, NO, NO, NO, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipAlreadyThere,
              "already there skips");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  @"/guest/Tweaks/LCAppUpdater.dylib",
                  root, NO, NO, NO, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipOutsideTweaks,
              "outside root skips");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, YES, NO, NO, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipDisabled,
              "disabled never resurrects");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, YES, YES, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipIdentical,
              "identical SHA skips");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, YES, NO, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationCopy,
              "stale copy overwrites");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, NO, NO, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationCopy,
              "missing copy migrates");
        CHECK([LCUpdaterUIAddOnsSiblingPath(legacy, root)
                  isEqualToString:target],
              "sibling root to UIAddOns");
        CHECK([LCUpdaterUIAddOnsSiblingPath(target, root)
                  isEqualToString:legacy],
              "sibling UIAddOns to root");
        CHECK(LCUpdaterUIAddOnsSiblingPath(
                  [root stringByAppendingPathComponent:
                      @"LCAppUpdater (1).dylib"], root) == nil,
              "renamed variant no sibling");
        CHECK(LCUpdaterUIAddOnsTargetPath(nil) == nil,
              "nil root no target");
        CHECK(LCUpdaterHostTabSuppressesOverlay(YES, YES),
              "helper+registered suppresses overlay");
        CHECK(!LCUpdaterHostTabSuppressesOverlay(NO, YES),
              "no helper keeps overlay");
        CHECK(!LCUpdaterHostTabSuppressesOverlay(YES, NO),
              "registration failure keeps overlay");
        CHECK(!LCUpdaterHostTabSuppressesOverlay(NO, NO),
              "old LC keeps overlay");
        CHECK(LCUpdaterRelativePathIsSelfPluginCopy(
                  @"LCAppUpdater.dylib"),
              "self root copy");
        CHECK(LCUpdaterRelativePathIsSelfPluginCopy(
                  @"UIAddOns/LCAppUpdater.dylib.disabled"),
              "self UIAddOns disabled copy");
        CHECK(LCUpdaterRelativePathIsSelfPluginCopy(
                  @"uiaddons/lcappupdater.dylib"),
              "self copy any case");
        CHECK(LCUpdaterRelativePathIsSelfPluginCopy(
                  @"global/LCAppUpdater.dylib"),
              "self global copy");
        CHECK(LCUpdaterRelativePathIsSelfPluginCopy(
                  @"Global/LCAppUpdater.dylib.disabled"),
              "self global disabled copy any case");
        CHECK(!LCUpdaterRelativePathIsSelfPluginCopy(
                  @"UIAddOns/Other.dylib"),
              "other plugin not self");
        CHECK(!LCUpdaterRelativePathIsSelfPluginCopy(
                  @"Folder/LCAppUpdater.dylib"),
              "nested copy not self");
        CHECK(!LCUpdaterRelativePathIsSelfPluginCopy(nil),
              "nil not self");

        // Tombstone: deleted UIAddOns copy never copies back;
        // a present target (manual reinstall) beats it.
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, NO, NO, YES, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipTombstone,
              "tombstone blocks resurrection");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, YES, YES, YES, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipIdentical,
              "reinstalled target beats tombstone");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, YES, NO, NO, YES, NO) ==
              LCUpdaterUIAddOnsMigrationSkipTargetSymlink,
              "symlink target refused");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, YES, NO, NO, NO, YES) ==
              LCUpdaterUIAddOnsMigrationSkipTargetNewer,
              "newer target not downgraded");
        CHECK(LCUpdaterUIAddOnsTargetIsNewer(YES, NO, 200, 100),
              "differing newer mtime is newer");
        CHECK(!LCUpdaterUIAddOnsTargetIsNewer(YES, YES, 200, 100),
              "identical is not newer");
        CHECK(!LCUpdaterUIAddOnsTargetIsNewer(YES, NO, 100, 200),
              "older mtime is not newer");
        CHECK(!LCUpdaterUIAddOnsTargetIsNewer(NO, NO, 200, 100),
              "missing target is not newer");
        CHECK([LCUpdaterUIAddOnsTombstonePath(root) isEqualToString:
            @"/home/Documents/Tweaks/UIAddOns/.lcappupdater-removed"],
              "tombstone path");
        CHECK(LCUpdaterUIAddOnsTombstonePath(nil) == nil,
              "nil root no tombstone");
        // /private spelling of the same container matches.
        CHECK(LCUpdaterPathIsInUIAddOns(
            @"/private/var/mobile/Documents/Tweaks/UIAddOns/LCAppUpdater.dylib",
            @"/var/mobile/Documents/Tweaks"),
              "private-var spelling normalised");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  @"/private/var/mobile/Documents/Tweaks/LCAppUpdater.dylib",
                  @"/var/mobile/Documents/Tweaks",
                  NO, NO, NO, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationCopy,
              "private-var self under root migrates");
        // Host tab verification shapes.
        CHECK(LCUpdaterTabBarItemsContainTag(
                  @[@"apps", @"lcappupdater"], @"lcappupdater"),
              "tag string found");
        CHECK(LCUpdaterTabBarItemsContainTag(
                  (@[@{@"tag": @"apps"},
                     @{@"id": @"lcappupdater"}]),
                  @"lcappupdater"),
              "tag dictionary found");
        CHECK(!LCUpdaterTabBarItemsContainTag(
                  @[@"apps", @"sources"], @"lcappupdater"),
              "tag absent");
        CHECK(!LCUpdaterTabBarItemsContainTag(nil,
                  @"lcappupdater"), "nil items no tag");
        CHECK(!LCUpdaterTabBarItemsContainTag(
                  @[@"lcappupdater"], nil), "nil tag no match");
        // No LiveContainer on the test host: unknown, not 0.
        CHECK(LCUpdaterMultiLCStatus() == -1,
              "multiLCStatus unknown off-host");
        // Tombstone write/exists/clear round-trip.
        NSString *tmpRoot = [NSTemporaryDirectory()
            stringByAppendingPathComponent:
                [NSString stringWithFormat:@"lcuiaddons-%@",
                    NSUUID.UUID.UUIDString]];
        CHECK(!LCUpdaterUIAddOnsTombstoneExists(tmpRoot),
              "no tombstone initially");
        CHECK(LCUpdaterUIAddOnsWriteTombstone(tmpRoot),
              "tombstone written");
        CHECK(LCUpdaterUIAddOnsTombstoneExists(tmpRoot),
              "tombstone exists after write");
        CHECK(LCUpdaterUIAddOnsClearTombstone(tmpRoot),
              "tombstone cleared");
        CHECK(!LCUpdaterUIAddOnsTombstoneExists(tmpRoot),
              "tombstone gone after clear");
        [[NSFileManager defaultManager]
            removeItemAtPath:tmpRoot error:nil];
        // M2: only the legacy root copy migrates; a global/
        // or per-app copy must not be copied into UIAddOns
        // (host would load the plugin twice).
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  [root stringByAppendingPathComponent:
                      @"global/LCAppUpdater.dylib"],
                  root, NO, NO, NO, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipNotLegacyRoot,
              "global self does not migrate");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  [root stringByAppendingPathComponent:
                      @"SomeApp/LCAppUpdater.dylib"],
                  root, NO, NO, NO, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipNotLegacyRoot,
              "per-app self does not migrate");
        // M3: lowercase uiaddons is the same directory;
        // sibling contract refuses fake roots.
        CHECK(LCUpdaterPathIsInUIAddOns(
                  [root stringByAppendingPathComponent:
                      @"uiaddons/LCAppUpdater.dylib"], root),
              "lowercase uiaddons recognised");
        CHECK([LCUpdaterUIAddOnsSiblingPath(
                   [root stringByAppendingPathComponent:
                       @"uiaddons/LCAppUpdater.dylib"], root)
                  isEqualToString:legacy],
              "sibling lowercase UIAddOns to root");
        CHECK(LCUpdaterUIAddOnsSiblingPath(
                  [root stringByAppendingPathComponent:
                      @"global/LCAppUpdater.dylib"], root) == nil,
              "global destination has no sibling");
        CHECK(LCUpdaterUIAddOnsSiblingPath(
                  [root stringByAppendingPathComponent:
                      @"global/LCAppUpdater.dylib"],
                  [root stringByAppendingPathComponent:
                      @"global"]) == nil,
              "fake root from global parent refused");
        CHECK(LCUpdaterUIAddOnsSiblingPath(
                  [root stringByAppendingPathComponent:
                      @"SomeApp/LCAppUpdater.dylib"],
                  [root stringByAppendingPathComponent:
                      @"SomeApp"]) == nil,
              "fake root from folder parent refused");
        // Fake root derived from the UIAddOns parent is
        // unambiguous (parent of uiaddons/ is the Tweaks
        // root): sibling recovers the legacy root copy
        // instead of silently skipping the sync.
        CHECK([LCUpdaterUIAddOnsSiblingPath(
                  [root stringByAppendingPathComponent:
                      @"uiaddons/LCAppUpdater.dylib"],
                  [root stringByAppendingPathComponent:
                      @"uiaddons"]) isEqualToString:legacy],
              "fake root from uiaddons parent recovers legacy");
        CHECK([LCUpdaterUIAddOnsSiblingPath(
                  [root stringByAppendingPathComponent:
                      @"UIAddOns/LCAppUpdater.dylib"],
                  [root stringByAppendingPathComponent:
                      @"UIAddOns"]) isEqualToString:legacy],
              "fake root from UIAddOns parent recovers legacy");
        // Global copy beside root: migration must not
        // create a third (double-loading) copy.
        CHECK(LCUpdaterUIAddOnsMigrationDecisionWithGlobalCopy(
                  legacy, root, NO, NO, NO, NO, NO, NO, YES) ==
              LCUpdaterUIAddOnsMigrationSkipGlobalCopyExists,
              "global copy blocks root migration");
        CHECK(LCUpdaterUIAddOnsMigrationDecisionWithGlobalCopy(
                  legacy, root, NO, YES, NO, NO, NO, NO, YES) ==
              LCUpdaterUIAddOnsMigrationCopy,
              "global copy with existing target still updates");
        CHECK(LCUpdaterUIAddOnsMigrationDecisionWithGlobalCopy(
                  legacy, root, NO, NO, NO, NO, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationCopy,
              "no global copy migrates");
        // m9: symlinked UIAddOns directory is never written
        // through (tombstone or atomic copy).
        NSString *linkRoot = [NSTemporaryDirectory()
            stringByAppendingPathComponent:
                [NSString stringWithFormat:@"lclink-%@",
                    NSUUID.UUID.UUIDString]];
        NSString *linkTweaks = [linkRoot
            stringByAppendingPathComponent:@"Tweaks"];
        NSString *outside = [linkRoot
            stringByAppendingPathComponent:@"Outside"];
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:linkTweaks
      withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:outside
      withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createSymbolicLinkAtPath:
                [linkTweaks stringByAppendingPathComponent:
                    @"UIAddOns"]
                 withDestinationPath:outside error:nil];
        CHECK(!LCUpdaterUIAddOnsWriteTombstone(linkTweaks),
              "tombstone refuses symlinked UIAddOns dir");
        CHECK(![fm fileExistsAtPath:
                   [outside stringByAppendingPathComponent:
                       @".lcappupdater-removed"]],
              "no tombstone written outside root");
        CHECK(!LCUpdaterUIAddOnsTombstoneExists(linkTweaks),
              "tombstone exists refuses symlinked dir");
        NSString *copySource = [linkRoot
            stringByAppendingPathComponent:@"Source.dylib"];
        [@"bytes" writeToFile:copySource atomically:YES
                     encoding:NSUTF8StringEncoding error:nil];
        CHECK(!LCUpdaterAtomicCopyFile(copySource,
                  [[linkTweaks stringByAppendingPathComponent:
                      @"UIAddOns"]
                      stringByAppendingPathComponent:
                          @"LCAppUpdater.dylib"]),
              "atomic copy refuses symlinked destination dir");
        CHECK(![fm fileExistsAtPath:
                   [outside stringByAppendingPathComponent:
                       @"LCAppUpdater.dylib"]],
              "no copy written outside root");
        // Atomic copy happy path still lands byte-identical.
        NSString *copyDest = [linkRoot
            stringByAppendingPathComponent:@"Dest.dylib"];
        CHECK(LCUpdaterAtomicCopyFile(copySource, copyDest) &&
              [[NSString stringWithContentsOfFile:copyDest
                                          encoding:NSUTF8StringEncoding
                                             error:nil]
                  isEqualToString:@"bytes"],
              "atomic copy happy path");
        // Long leaf: temp name must stay within NAME_MAX.
        NSString *longLeaf = [[@"" stringByPaddingToLength:240
                                                withString:@"A"
                                           startingAtIndex:0]
            stringByAppendingString:@".dylib"];
        NSString *longDest = [linkRoot
            stringByAppendingPathComponent:longLeaf];
        CHECK(LCUpdaterAtomicCopyFile(copySource, longDest) &&
              [fm fileExistsAtPath:longDest],
              "atomic copy long leaf");
        [fm removeItemAtPath:linkRoot error:nil];

    }
    return failures ? 1 : 0;
}
