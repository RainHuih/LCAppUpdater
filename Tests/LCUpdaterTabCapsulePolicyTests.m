// LCAppUpdater — macOS tests for tab capsule geometry policy.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import <math.h>
#import "LCUpdaterTabCapsulePolicy.h"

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

static BOOL LCNear(double actual, double expected) {
    return fabs(actual - expected) < 0.001;
}

int main(void) {
    @autoreleasepool {
        int failures = 0;

        // Floating host bar intruding 84pt, safe bottom 34:
        // capsule bottom rests one 12pt gap above bar top.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(84, 34), 96),
            @"capsule rests one gap above host bar top");
        // Content extra: bar clearance 84+12-34=62, plus
        // capsule 44 and gap 12.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(84, 34),
                   118),
            @"content inset clears capsule and host bar");

        // No host bar (dock / modal fallback): capsule 12
        // above the safe area, inset is capsule + gap only.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(0, 34), 46),
            @"fallback capsule above safe area");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(0, 34),
                   56),
            @"fallback inset is capsule plus gap");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(0, 0), 12),
            @"fallback without safe area");

        // Overlap already covered by the safe area adds no
        // bar clearance beyond capsule + gap.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(20, 34),
                   56),
            @"covered overlap adds no bar clearance");
        // Negative measurements clamp instead of inverting.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(-5, -1), 12),
            @"negative inputs clamp to fallback");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(-5, -1),
                   56),
            @"negative inputs clamp inset");

        // Toast: anchored to the container-published
        // capsule resting top in window coordinates.
        // Host 852, safe 34 -> safe-guide bottom y=818.
        // Top 700: bottom 676, constant -142.
        // Top 666 (overlay-sheet container, the device
        // overlap case): bottom 642, constant -176.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       700, 852, 34, YES, NO),
                   -142) &&
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       666, 852, 34, YES, NO),
                   -176),
            @"toast bottom is published capsule top minus 24");
        // Unpublished (NaN top): interim -188, snapped on
        // first publish; never the overlapping spot.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       NAN, 852, 34, YES, NO),
                   -188),
            @"toast interim high before first publish");
        // No capsule (modal / dock): -120.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       700, 852, 34, NO, NO),
                   -120),
            @"toast clears host bar without capsule");
        // Batch bar owns the spot: 16 more (-142-16).
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       700, 852, 34, YES, YES),
                   -158),
            @"toast clears batch bar top");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       700, 852, 34, NO, YES),
                   -120),
            @"batch bar ignored without capsule");

        // Anchor stability across host tab switches
        // (Hui video 2026-12-26): published top retained
        // while publisher off screen, same window/size;
        // clearing on disappear moved the toast to the
        // fallback and back. Only dismiss/remove/modal
        // clears; another window/size is stale, unusable.
        failures += LCExpect(
            LCUpdaterTabCapsuleAnchorDecision(
                YES, YES, YES, YES, YES) ==
                    LCUpdaterTabCapsuleAnchorSourcePublished &&
            LCUpdaterTabCapsuleAnchorDecision(
                YES, NO, YES, YES, YES) ==
                    LCUpdaterTabCapsuleAnchorSourceRetained &&
            LCUpdaterTabCapsuleAnchorDecision(
                YES, NO, NO, YES, YES) ==
                    LCUpdaterTabCapsuleAnchorSourceStaleWindow &&
            LCUpdaterTabCapsuleAnchorDecision(
                YES, NO, YES, NO, YES) ==
                    LCUpdaterTabCapsuleAnchorSourceStaleSize &&
            LCUpdaterTabCapsuleAnchorDecision(
                NO, NO, NO, NO, YES) ==
                    LCUpdaterTabCapsuleAnchorSourceInterim &&
            LCUpdaterTabCapsuleAnchorDecision(
                NO, NO, NO, NO, NO) ==
                    LCUpdaterTabCapsuleAnchorSourceNone,
            @"toast anchor retained across host tab switch");
        failures += LCExpect(
            !LCUpdaterTabCapsuleShouldClearOnDisappear(
                NO, NO, NO) &&
            LCUpdaterTabCapsuleShouldClearOnDisappear(
                YES, NO, NO) &&
            LCUpdaterTabCapsuleShouldClearOnDisappear(
                NO, YES, NO) &&
            LCUpdaterTabCapsuleShouldClearOnDisappear(
                NO, NO, YES),
            @"disappear clears only dismiss/remove/modal");

        // Visibility: root pages show, pushed detail and
        // batch selection hide.
        failures += LCExpect(
            !LCUpdaterTabCapsuleShouldHide(1, NO),
            @"root page shows capsule");
        failures += LCExpect(
            LCUpdaterTabCapsuleShouldHide(2, NO),
            @"pushed detail hides capsule");
        failures += LCExpect(
            LCUpdaterTabCapsuleShouldHide(1, YES),
            @"batch bar hides capsule");
        failures += LCExpect(
            LCUpdaterTabCapsuleShouldHide(3, YES),
            @"detail plus batch hides capsule");

        // Geometry: 44pt total height (v3 pure-icon capsule),
        // 12pt gap, width from segment count (188 for four
        // pages, narrower for three, clamped below one).
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleHeight, 44) &&
            LCNear(LCUpdaterTabCapsuleGap, 12) &&
            LCNear(LCUpdaterTabCapsuleWidth(4), 196) &&
            LCNear(LCUpdaterTabCapsuleWidth(3), 148) &&
            LCNear(LCUpdaterTabCapsuleWidth(0),
                   LCUpdaterTabCapsuleWidth(1)),
            @"capsule geometry constants");
        // Prototype dock arithmetic at four segments:
        // width 196, slot inset 4+4, slot 44, gap 4,
        // pitch 48; switcher inset 2+2 (192 wide) so
        // 48pt segments center icons on the slots
        // (26/74/122/170), pill 40x36 centered in slot.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleWidth(4) - 4, 192) &&
            LCNear((LCUpdaterTabCapsuleWidth(4) - 4) / 4, 48) &&
            LCNear(4 + 44 * 4 + 4 * 3 + 4, 196) &&
            LCNear(LCUpdaterTabCapsuleHeight - 8, 36),
            @"capsule segment and pill geometry");

        // Scroll-hide: 24pt of same-direction scroll toggles.
        {
            double acc = 0;
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    NO, 10, 200, YES, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionNone &&
                LCNear(acc, 10),
                @"scroll up under threshold keeps capsule");
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    NO, 14, 214, YES, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionHide &&
                LCNear(acc, 0),
                @"scroll up past threshold hides capsule");
            // Deceleration continuing up keeps it hidden.
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    YES, 40, 400, YES, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionNone,
                @"continued scroll up stays hidden");
            acc = 0;
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    YES, -10, 390, YES, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionNone &&
                LCUpdaterTabCapsuleScrollDecision(
                    YES, -14, 376, YES, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionShow,
                @"scroll down past threshold shows capsule");
        }
        // Reversal resets accumulation; jitter never toggles.
        {
            double acc = 0;
            LCUpdaterTabCapsuleScrollAction action =
                LCUpdaterTabCapsuleScrollActionNone;
            for (int i = 0; i < 10; i++) {
                action = LCUpdaterTabCapsuleScrollDecision(
                    NO, (i % 2) ? -6 : 6, 300, YES, NO, &acc);
            }
            failures += LCExpect(
                action == LCUpdaterTabCapsuleScrollActionNone,
                @"scroll jitter never hides capsule");
            acc = 20;
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    NO, -4, 300, YES, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionNone &&
                LCNear(acc, -4),
                @"direction reversal resets accumulation");
        }
        // Top / pull-to-refresh / short content always show.
        {
            double acc = 20;
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    YES, -30, 4, YES, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionShow &&
                LCNear(acc, 0),
                @"near top shows capsule");
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    YES, -60, -80, YES, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionShow,
                @"pull-to-refresh shows capsule");
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    NO, 100, 0, NO, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionNone &&
                LCUpdaterTabCapsuleScrollDecision(
                    YES, 100, 50, NO, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionShow,
                @"short content never hides capsule");
        }
        // Bottom bounce does not reshow; a real scroll down
        // after it still does.
        {
            double acc = 0;
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    YES, -50, 900, YES, YES, &acc) ==
                    LCUpdaterTabCapsuleScrollActionNone &&
                LCNear(acc, 0),
                @"bottom bounce keeps capsule hidden");
            failures += LCExpect(
                LCUpdaterTabCapsuleScrollDecision(
                    YES, -24, 850, YES, NO, &acc) ==
                    LCUpdaterTabCapsuleScrollActionShow,
                @"scroll down after bounce shows capsule");
        }

        if (failures) {
            fprintf(stderr, "%d failure(s)\n", failures);
            return 1;
        }
        printf("All tab capsule policy tests passed\n");
        return 0;
    }
}
