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
                  target, root, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipAlreadyThere,
              "already there skips");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  @"/guest/Tweaks/LCAppUpdater.dylib",
                  root, NO, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipOutsideTweaks,
              "outside root skips");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, YES, NO, NO) ==
              LCUpdaterUIAddOnsMigrationSkipDisabled,
              "disabled never resurrects");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, YES, YES) ==
              LCUpdaterUIAddOnsMigrationSkipIdentical,
              "identical SHA skips");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, YES, NO) ==
              LCUpdaterUIAddOnsMigrationCopy,
              "stale copy overwrites");
        CHECK(LCUpdaterUIAddOnsMigrationDecision(
                  legacy, root, NO, NO, NO) ==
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
    }
    return failures ? 1 : 0;
}
