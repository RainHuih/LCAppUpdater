// LCAppUpdater — swipe-to-switch cycling tests.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterSwipeSwitchPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { failures++; fprintf(stderr, "FAIL: %s\n", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
        // Left flick (+1) advances, wrapping past the last pill.
        CHECK(LCUpdaterSwipeSwitchNextIndex(0, 4, 1) == 1, "next");
        CHECK(LCUpdaterSwipeSwitchNextIndex(3, 4, 1) == 0, "wrap forward");
        // Right flick (-1) goes back, wrapping before the first.
        CHECK(LCUpdaterSwipeSwitchNextIndex(2, 4, -1) == 1, "previous");
        CHECK(LCUpdaterSwipeSwitchNextIndex(0, 4, -1) == 3, "wrap backward");
        // Single / empty pill sets never switch.
        CHECK(LCUpdaterSwipeSwitchNextIndex(0, 1, 1) == 0, "single");
        CHECK(LCUpdaterSwipeSwitchNextIndex(0, 0, 1) == 0, "empty");
        CHECK(LCUpdaterSwipeSwitchNextIndex(0, -3, -1) == 0, "negative count");
        // Zero step and stale current index stay sane.
        CHECK(LCUpdaterSwipeSwitchNextIndex(2, 4, 0) == 2, "zero step");
        CHECK(LCUpdaterSwipeSwitchNextIndex(9, 4, 1) == 1, "stale current");
        CHECK(LCUpdaterSwipeSwitchNextIndex(-2, 4, -1) == 3, "negative current");
        // Duplicate/empty keys never trap cycling.
        NSArray<NSString *> *unique = LCUpdaterSwipeSwitchUniqueKeys(
            (@[@"a", @"", @"b", @"a", @"", @"c", @"b"]));
        CHECK(unique.count == 3, "unique count");
        CHECK([unique[0] isEqualToString:@"a"] &&
              [unique[1] isEqualToString:@"b"] &&
              [unique[2] isEqualToString:@"c"], "unique order");
        CHECK(LCUpdaterSwipeSwitchUniqueKeys(@[]).count == 0, "unique empty");
        CHECK(LCUpdaterSwipeSwitchUniqueKeys((@[@"", @""])).count == 0,
              "unique all empty");
        if (failures) {
            NSLog(@"%d swipe switch test(s) failed", failures);
            return 1;
        }
        NSLog(@"swipe switch tests passed");
        return 0;
    }
}
