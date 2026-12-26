// LCAppUpdater — macOS tests for tab capsule geometry policy.

#import <Foundation/Foundation.h>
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
        // capsule 40 and gap 12.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(84, 34),
                   114),
            @"content inset clears capsule and host bar");

        // No host bar (dock / modal fallback): capsule 12
        // above the safe area, inset is capsule + gap only.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(0, 34), 46),
            @"fallback capsule above safe area");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(0, 34),
                   52),
            @"fallback inset is capsule plus gap");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(0, 0), 12),
            @"fallback without safe area");

        // Overlap already covered by the safe area adds no
        // bar clearance beyond capsule + gap.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(20, 34),
                   52),
            @"covered overlap adds no bar clearance");
        // Negative measurements clamp instead of inverting.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(-5, -1), 12),
            @"negative inputs clamp to fallback");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(-5, -1),
                   52),
            @"negative inputs clamp inset");

        // Toast: bottom exactly 36 above the measured
        // capsule resting top, against the safe bottom:
        // 34-144-36 = -146, 34-200-36 = -202,
        // 34-220-36 = -222. Measured always wins; -200 is
        // only the unmeasured fallback.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       144, 34, YES, NO),
                   -146) &&
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       200, 34, YES, NO),
                   -202) &&
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       220, 34, YES, NO),
                   -222),
            @"toast follows measured capsule top");
        // No capsule in the hierarchy (modal / dock):
        // clear of the floating host bar pill at -120.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       144, 34, NO, NO),
                   -120),
            @"toast clears host bar without capsule");
        // Capsule registered but unmeasured: -200
        // fallback, not the no-capsule spot.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       0, 34, YES, NO),
                   -200),
            @"unmeasured capsule takes fallback");
        // Batch bar owns the spot: its top is at least 16
        // above the capsule top, so the toast raises 16
        // more (34-200-52 = -218, 34-144-52 = -162) and
        // the fallback drops to -216.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       200, 34, YES, YES),
                   -218) &&
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       144, 34, YES, YES),
                   -162) &&
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       0, 34, YES, YES),
                   -216),
            @"toast clears batch bar top");
        // Batch bar under a sheet (no capsule here) does
        // not raise the sheet's toast.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       144, 34, NO, YES),
                   -120),
            @"batch bar ignored without capsule");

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

        // Geometry: 40pt visual height (hit area expands to
        // the 44pt touch floor), 12pt gap, width from
        // segment count (264 for four pages, narrower for
        // three, clamped below one).
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleHeight, 40) &&
            LCNear(LCUpdaterTabCapsuleGap, 12) &&
            LCNear(LCUpdaterTabCapsuleWidth(4), 264) &&
            LCNear(LCUpdaterTabCapsuleWidth(3), 216) &&
            LCNear(LCUpdaterTabCapsuleWidth(0),
                   LCUpdaterTabCapsuleWidth(1)),
            @"capsule geometry constants");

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
