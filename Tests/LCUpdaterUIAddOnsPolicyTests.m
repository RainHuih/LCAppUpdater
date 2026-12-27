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
        CHECK(([LCUpdaterHiddenTabsByApplying(YES, @[@"apps"])
                  isEqualToArray:
                      @[@"apps", @"sources", @"tweaks"]]),
              "hide merges keeping user tabs");
        CHECK(([LCUpdaterHiddenTabsByApplying(
                  YES, @[@"tweaks", @"sources", @"tweaks"])
                  isEqualToArray:@[@"tweaks", @"sources"]]),
              "hide dedupes");
        CHECK(([LCUpdaterHiddenTabsByApplying(
                  NO, @[@"apps", @"sources", @"tweaks"])
                  isEqualToArray:@[@"apps"]]),
              "unhide removes only ours");
        CHECK(([LCUpdaterHiddenTabsByApplying(NO, nil)
                  isEqualToArray:@[]]),
              "unhide nil empty");
        CHECK(([LCUpdaterHiddenTabsByApplying(
                  YES, @[@1, @"apps"])
                  isEqualToArray:
                      @[@"apps", @"sources", @"tweaks"]]),
              "hide drops non-strings");
        CHECK(LCUpdaterRelativePathIsSelfPluginCopy(
                  @"LCAppUpdater.dylib"),
              "self root copy");
        CHECK(LCUpdaterRelativePathIsSelfPluginCopy(
                  @"UIAddOns/LCAppUpdater.dylib.disabled"),
              "self UIAddOns disabled copy");
        CHECK(LCUpdaterRelativePathIsSelfPluginCopy(
                  @"uiaddons/lcappupdater.dylib"),
              "self copy any case");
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
    }
    return failures ? 1 : 0;
}
