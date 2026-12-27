// LCAppUpdater — macOS tests for collapsing-header policy.
//
// Covers the pure decisions extracted from LCUpdaterTopBarCollapser:
// amount clamping/progress/rescale, max-offset, scroll-delta rules
// (pull-down exclusion, rebound, pull-down restore), and the snap
// decision (progress/velocity/short-content/restore precedence).

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterCollapsePolicy.h"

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

static int LCExpectAmount(CGFloat actual, CGFloat expected, NSString *name) {
    return LCExpect(fabs(actual - expected) < 0.0001, name);
}

int main(void) {
    @autoreleasepool {
        int failures = 0;
        const CGFloat height = 48; // expanded header height

        // Thresholds are the collapser's original literals.
        failures += LCExpectAmount(LCUpdaterCollapseNearTopOffset, 8,
                                   @"near-top offset is 8");
        failures += LCExpectAmount(LCUpdaterCollapsePullDownRestoreOffset,
                                   -40, @"pull-down restore offset is -40");
        failures += LCExpectAmount(LCUpdaterCollapseSnapVelocityThreshold,
                                   500, @"snap velocity threshold is 500");

        // Amount clamping: [0, expandedHeight].
        failures += LCExpectAmount(
            LCUpdaterCollapseClampedAmount(20, height), 20,
            @"amount inside range unchanged");
        failures += LCExpectAmount(
            LCUpdaterCollapseClampedAmount(-5, height), 0,
            @"amount below zero clamps to expanded");
        failures += LCExpectAmount(
            LCUpdaterCollapseClampedAmount(60, height), height,
            @"amount past height clamps to fully hidden");
        failures += LCExpectAmount(LCUpdaterCollapseClampedAmount(20, 0), 0,
                                   @"zero height pins amount to zero");

        // Progress: ratio, 0 without a measured height, unclamped.
        failures += LCExpectAmount(LCUpdaterCollapseProgress(0, height), 0,
                                   @"expanded progress is zero");
        failures += LCExpectAmount(LCUpdaterCollapseProgress(24, height),
                                   0.5, @"half amount is half progress");
        failures += LCExpectAmount(
            LCUpdaterCollapseProgress(height, height), 1,
            @"full amount is full progress");
        failures += LCExpectAmount(LCUpdaterCollapseProgress(24, 0), 0,
                                   @"zero height progress is zero");
        failures += LCExpectAmount(LCUpdaterCollapseProgress(60, height),
                                   1.25, @"progress is not clamped");

        // Rescale on height change keeps the proportion.
        failures += LCExpectAmount(
            LCUpdaterCollapseRescaledAmount(height, height, 80), 80,
            @"fully collapsed stays fully collapsed when header grows");
        failures += LCExpectAmount(
            LCUpdaterCollapseRescaledAmount(24, height, 80), 40,
            @"half-collapsed keeps its proportion when header grows");
        failures += LCExpectAmount(
            LCUpdaterCollapseRescaledAmount(24, height, 24), 12,
            @"half-collapsed keeps its proportion when header shrinks");
        failures += LCExpectAmount(
            LCUpdaterCollapseRescaledAmount(24, 0, 80), 0,
            @"rescale from unmeasured height is zero");

        // Top inset reserves header height + 4, 0 before measuring.
        failures += LCExpectAmount(LCUpdaterCollapseTopInset(height), 52,
                                   @"top inset is height plus 4");
        failures += LCExpectAmount(LCUpdaterCollapseTopInset(0), 0,
                                   @"top inset is zero before measuring");

        // Max offset includes both adjusted insets.
        failures += LCExpectAmount(
            LCUpdaterCollapseMaxOffset(2000, 56, 34, 800), 1290,
            @"max offset includes top and bottom insets");
        failures += LCExpectAmount(
            LCUpdaterCollapseMaxOffset(300, 56, 0, 800), -444,
            @"short content max offset goes negative");
        // Regression: omitting the top inset understated max offset
        // by the header height and short content could not collapse.
        failures += LCExpect(
            LCUpdaterCollapseMaxOffset(760, 56, 0, 800) > 0 &&
                LCUpdaterCollapseMaxOffset(760, 0, 0, 800) <= 0,
            @"top inset is what makes near-viewport content scrollable");

        // Delta: only travel above the resting top counts.
        failures += LCExpectAmount(LCUpdaterCollapseDelta(30, 10), 20,
                                   @"scroll up delta is positive");
        failures += LCExpectAmount(LCUpdaterCollapseDelta(10, 30), -20,
                                   @"scroll down delta is negative");
        failures += LCExpectAmount(LCUpdaterCollapseDelta(-30, -10), 0,
                                   @"pull-down overscroll moves nothing");
        failures += LCExpectAmount(LCUpdaterCollapseDelta(5, -20), 5,
                                   @"returning from pull-down counts from top");
        failures += LCExpectAmount(LCUpdaterCollapseDelta(-20, 5), -5,
                                   @"crossing into pull-down counts to top");

        // Scroll action: ordinary deltas apply, zero is a no-op.
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(30, 20, 1000, YES) ==
                LCUpdaterCollapseScrollActionApplyDelta,
            @"scroll up applies delta");
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(10, -20, 1000, YES) ==
                LCUpdaterCollapseScrollActionApplyDelta,
            @"dragging scroll down applies delta");
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(10, 0, 1000, YES) ==
                LCUpdaterCollapseScrollActionNone,
            @"zero delta is a no-op");

        // Pull-down past -40 restores; exactly -40 does not.
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(-41, 0, 1000, YES) ==
                LCUpdaterCollapseScrollActionArmRestore,
            @"pull-down while dragging arms restore");
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(-41, 0, 1000, NO) ==
                LCUpdaterCollapseScrollActionRestoreNow,
            @"pull-down without finger restores now");
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(-40, 0, 1000, YES) ==
                LCUpdaterCollapseScrollActionNone,
            @"pull-down to exactly -40 does not restore");
        // Restore wins over the rebound exclusion.
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(-50, -5, -100, NO) ==
                LCUpdaterCollapseScrollActionRestoreNow,
            @"pull-down restore takes precedence over rebound");

        // Rebound: negative delta, not dragging, past max offset.
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(120, -10, 100, NO) ==
                LCUpdaterCollapseScrollActionIgnoreRebound,
            @"bottom overscroll bounce-back is ignored");
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(120, -10, 100, YES) ==
                LCUpdaterCollapseScrollActionApplyDelta,
            @"dragging past max offset still applies");
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(100, -10, 100, NO) ==
                LCUpdaterCollapseScrollActionApplyDelta,
            @"at exactly max offset is not rebound");
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(120, 10, 100, NO) ==
                LCUpdaterCollapseScrollActionApplyDelta,
            @"positive delta past max offset still applies");
        // Short content: max offset negative, bounce-back toward the
        // top must not re-expand a collapsed header.
        failures += LCExpect(
            LCUpdaterCollapseScrollActionForOffset(30, -10, -444, NO) ==
                LCUpdaterCollapseScrollActionIgnoreRebound,
            @"short-content bounce-back is ignored");

        // Layout switch expands only when resting near the top.
        failures += LCExpect(LCUpdaterCollapseShouldExpandOnLayoutSwitch(0),
                             @"layout switch at top expands");
        failures += LCExpect(LCUpdaterCollapseShouldExpandOnLayoutSwitch(8),
                             @"layout switch at near-top edge expands");
        failures += LCExpect(
            !LCUpdaterCollapseShouldExpandOnLayoutSwitch(8.5),
            @"layout switch scrolled down keeps state");
        failures += LCExpect(LCUpdaterCollapseShouldExpandOnLayoutSwitch(-20),
                             @"layout switch pulled down expands");

        // Snap: no measured height never decides, restore included.
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(0, 0.5, 100, 1000, 0,
                                                  NO) ==
                LCUpdaterCollapseSnapDecisionNone,
            @"snap with zero height is none");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(0, 0.5, -50, 1000, 0,
                                                  YES) ==
                LCUpdaterCollapseSnapDecisionNone,
            @"restore stays armed while height unmeasured");

        // Armed restore beats every other snap rule.
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 1, 100, 1000,
                                                  -900, YES) ==
                LCUpdaterCollapseSnapDecisionRestoreExpand,
            @"armed restore expands despite collapse flick");

        // Resting at the top expands when content can scroll past
        // the header, even if mostly collapsed or flicked up.
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.8, 0, 1000, 0,
                                                  NO) ==
                LCUpdaterCollapseSnapDecisionExpand,
            @"resting at top expands");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.8, 8, 1000,
                                                  -900, NO) ==
                LCUpdaterCollapseSnapDecisionExpand,
            @"near-top edge expands despite flick");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.999, 0, 1000,
                                                  0, NO) ==
                LCUpdaterCollapseSnapDecisionExpand,
            @"resting at top beats settled-collapsed");

        // Short content at the top: mostly collapsed stays collapsed
        // (falls through), half or less expands, flick down rescues.
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.8, 0, 20, 0,
                                                  NO) ==
                LCUpdaterCollapseSnapDecisionCollapse,
            @"short content flicked mostly-collapsed stays collapsed");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.8, 0, height,
                                                  0, NO) ==
                LCUpdaterCollapseSnapDecisionCollapse,
            @"max offset equal to height still counts as short");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.4, 0, 20, 0,
                                                  NO) ==
                LCUpdaterCollapseSnapDecisionExpand,
            @"short content half-collapsed expands at top");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.8, 0, 20, 600,
                                                  NO) ==
                LCUpdaterCollapseSnapDecisionExpand,
            @"short content flick down expands");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.999, 0, 20, 0,
                                                  NO) ==
                LCUpdaterCollapseSnapDecisionNone,
            @"short content fully collapsed at top is settled");

        // Settled progress away from the top does nothing.
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0, 100, 1000, 0,
                                                  NO) ==
                LCUpdaterCollapseSnapDecisionNone,
            @"fully expanded is settled");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.001, 100, 1000,
                                                  -900, NO) ==
                LCUpdaterCollapseSnapDecisionNone,
            @"settled-expanded edge ignores flick");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 1, 100, 1000, 0,
                                                  NO) ==
                LCUpdaterCollapseSnapDecisionNone,
            @"fully collapsed is settled");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.999, 100, 1000,
                                                  900, NO) ==
                LCUpdaterCollapseSnapDecisionNone,
            @"settled-collapsed edge ignores flick");

        // Mid-scroll snap follows progress, half expands.
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.6, 100, 1000,
                                                  0, NO) ==
                LCUpdaterCollapseSnapDecisionCollapse,
            @"mostly collapsed snaps collapsed");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.4, 100, 1000,
                                                  0, NO) ==
                LCUpdaterCollapseSnapDecisionExpand,
            @"mostly expanded snaps expanded");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.5, 100, 1000,
                                                  0, NO) ==
                LCUpdaterCollapseSnapDecisionExpand,
            @"exactly half snaps expanded");

        // Fast flick overrides progress; exactly 500 does not.
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.4, 100, 1000,
                                                  -501, NO) ==
                LCUpdaterCollapseSnapDecisionCollapse,
            @"flick up collapses despite progress");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.6, 100, 1000,
                                                  501, NO) ==
                LCUpdaterCollapseSnapDecisionExpand,
            @"flick down expands despite progress");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.4, 100, 1000,
                                                  -500, NO) ==
                LCUpdaterCollapseSnapDecisionExpand,
            @"velocity exactly -500 does not override");
        failures += LCExpect(
            LCUpdaterCollapseSnapDecisionForState(height, 0.6, 100, 1000,
                                                  500, NO) ==
                LCUpdaterCollapseSnapDecisionCollapse,
            @"velocity exactly 500 does not override");

        // Bottom inset: largest obstruction wins, plus padding;
        // off-screen (negative) obstructions count as zero.
        failures += LCExpect(
            LCUpdaterCollapseBottomInset(34, 83, 0) == 95,
            @"tab bar overlap wins over safe area");
        failures += LCExpect(
            LCUpdaterCollapseBottomInset(34, 83, 300) == 312,
            @"keyboard overlap wins while searching");
        failures += LCExpect(
            LCUpdaterCollapseBottomInset(34, -20, -300) == 46,
            @"negative overlaps count as zero");
        failures += LCExpect(
            LCUpdaterCollapseBottomInset(0, 0, 0) == 12,
            @"padding only with no obstruction");

        if (failures) {
            fprintf(stderr, "collapse policy tests failed: %d\n", failures);
            return 1;
        }
        printf("All collapse policy tests passed\n");
        return 0;
    }
}
