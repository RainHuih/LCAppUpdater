// LCAppUpdater — macOS tests for expanded hit-region policy.
//
// Covers the PR #27 review gap: 44pt hit geometry, overlap priority,
// and reroute eligibility for compact controls.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterHitPolicy.h"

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

int main(void) {
    @autoreleasepool {
        int failures = 0;

        // 32pt pill grows to 44pt, centered; width unchanged.
        CGRect pill = CGRectMake(14, 4, 80, 32);
        CGRect grown = LCUpdaterExpandedHitFrame(pill);
        failures += LCExpect(
            CGRectGetHeight(grown) == 44 && CGRectGetMinY(grown) == -2 &&
            CGRectGetWidth(grown) == 80 && CGRectGetMinX(grown) == 14,
            @"32pt frame grows to centered 44pt");

        // Already-tall frames unchanged.
        CGRect tall = CGRectMake(0, 0, 100, 50);
        failures += LCExpect(CGRectEqualToRect(LCUpdaterExpandedHitFrame(tall), tall),
                             @"tall frame unchanged");

        // Touch in the expansion strip hits; outside misses.
        NSArray<NSValue *> *frames = @[LCUpdaterHitValueWithFrame(pill)];
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(frames, CGPointMake(50, 0)) == 0,
            @"expansion strip above pill hits");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(frames, CGPointMake(50, 40)) == 0,
            @"expansion strip below pill hits");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(frames, CGPointMake(50, 44)) == NSNotFound,
            @"beyond expansion misses");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(frames, CGPointMake(200, 20)) == NSNotFound,
            @"horizontal outside misses (no width growth)");

        // Stacked menu buttons 8pt apart: expansions overlap in the
        // gap; first in traversal order wins, each visual center
        // still hits its own button.
        CGRect sort = CGRectMake(16, 0, 200, 32);
        CGRect layout = CGRectMake(16, 40, 200, 32);
        NSArray<NSValue *> *stacked = @[LCUpdaterHitValueWithFrame(sort),
                                        LCUpdaterHitValueWithFrame(layout)];
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(stacked, CGPointMake(100, 16)) == 0,
            @"sort center hits sort");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(stacked, CGPointMake(100, 56)) == 1,
            @"layout center hits layout");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(stacked, CGPointMake(100, 36)) == 0,
            @"gap overlap resolves to first button");

        // Empty candidate list never hits.
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(@[], CGPointMake(0, 0)) == NSNotFound,
            @"no candidates no hit");

        // Reroute only from plain areas.
        failures += LCExpect(LCUpdaterHitShouldReroute(LCUpdaterHitKindPlainArea),
                             @"plain area reroutes");
        failures += LCExpect(!LCUpdaterHitShouldReroute(LCUpdaterHitKindControl),
                             @"control touch never stolen");
        failures += LCExpect(!LCUpdaterHitShouldReroute(LCUpdaterHitKindScrollableList),
                             @"list touch never stolen");


        // Sources error Retry geometry: pill row 36 tall at
        // y=0, sort segment 32 centered in it, stack spacing
        // 3, then the error container. Retry's full expanded
        // 44 must clear the sort expansion above and stay
        // inside the container (plain area) below.
        CGRect sortSegment = CGRectMake(300, 2, 36, 32);
        CGFloat retryTop = 36 + 3 + LCUpdaterSourcesErrorTopPadding;
        CGRect retry = CGRectMake(260, retryTop, 64,
                                  LCUpdaterSourcesErrorRetryHeight);
        CGFloat containerBottom = CGRectGetMaxY(retry) +
            LCUpdaterSourcesErrorBottomPadding;
        CGRect sortGrown = LCUpdaterExpandedHitFrame(sortSegment);
        CGRect retryGrown = LCUpdaterExpandedHitFrame(retry);
        failures += LCExpect(
            CGRectGetHeight(retryGrown) == 44,
            @"retry expands to 44");
        failures += LCExpect(
            CGRectGetMinY(retryGrown) >= CGRectGetMaxY(sortGrown),
            @"retry expansion clears sort segment expansion");
        failures += LCExpect(
            CGRectGetMaxY(retryGrown) <= containerBottom,
            @"retry expansion stays in container plain area");
        NSArray<NSValue *> *toolbar = @[
            LCUpdaterHitValueWithFrame(sortSegment),
            LCUpdaterHitValueWithFrame(retry)];
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(
                toolbar,
                CGPointMake(300, CGRectGetMinY(retryGrown))) == 1,
            @"retry top expansion strip hits retry, not sort");
        failures += LCExpect(
            LCUpdaterExpandedHitTargetIndex(
                toolbar,
                CGPointMake(300, CGRectGetMaxY(retryGrown) - 0.5)) == 1,
            @"retry bottom expansion strip hits retry");

        if (failures) {
            fprintf(stderr, "hit policy tests failed: %d\n", failures);
            return 1;
        }
        printf("All hit policy tests passed\n");
        return 0;
    }
}
