// LCAppUpdater — download-ring geometry tests.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import <math.h>
#import "LCUpdaterRingPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { failures++; fprintf(stderr, "FAIL: %s\n", name); } \
} while (0)
#define CLOSE(a, b) (fabs((a) - (b)) < 1e-9)

int main(void) {
    @autoreleasepool {
        CGPoint center = CGPointMake(44, 44);
        CGFloat radius = 41;

        // Start is exactly 12 o'clock.
        CHECK(CLOSE(LCUpdaterRingStartAngle, -M_PI_2), "start angle top");
        CGPoint p0 = LCUpdaterRingEndPoint(center, radius, 0);
        CHECK(CLOSE(p0.x, 44) && CLOSE(p0.y, 3), "0% at top");

        // Clockwise sweep: quarter to 3 o'clock, half to 6,
        // three quarters to 9, full back to the top.
        CGPoint p25 = LCUpdaterRingEndPoint(center, radius, 0.25);
        CHECK(CLOSE(p25.x, 85) && CLOSE(p25.y, 44), "25% at 3 o'clock");
        CGPoint p50 = LCUpdaterRingEndPoint(center, radius, 0.5);
        CHECK(CLOSE(p50.x, 44) && CLOSE(p50.y, 85), "50% at 6 o'clock");
        CGPoint p75 = LCUpdaterRingEndPoint(center, radius, 0.75);
        CHECK(CLOSE(p75.x, 3) && CLOSE(p75.y, 44), "75% at 9 o'clock");
        CGPoint p100 = LCUpdaterRingEndPoint(center, radius, 1);
        CHECK(CLOSE(p100.x, 44) && CLOSE(p100.y, 3), "100% back at top");

        // Small progress moves right of the top, never left of it
        // (the round-cap tail used to poke counterclockwise).
        CGPoint pSmall = LCUpdaterRingEndPoint(center, radius, 0.01);
        CHECK(pSmall.x > 44 && pSmall.y > 3, "1% just clockwise of top");

        // Clamping and NaN.
        CHECK(CLOSE(LCUpdaterRingClampedFraction(-0.5), 0), "clamp low");
        CHECK(CLOSE(LCUpdaterRingClampedFraction(1.5), 1), "clamp high");
        CHECK(CLOSE(LCUpdaterRingClampedFraction(NAN), 0), "NaN as 0");
        CHECK(CLOSE(LCUpdaterRingEndAngle(2), 3 * M_PI_2), "end angle clamp");

        if (failures) {
            NSLog(@"%d ring policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"ring policy tests passed");
        return 0;
    }
}
