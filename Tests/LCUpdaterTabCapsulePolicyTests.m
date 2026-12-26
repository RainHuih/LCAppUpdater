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
        // capsule 52 and gap 12.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(84, 34),
                   126),
            @"content inset clears capsule and host bar");

        // No host bar (dock / modal fallback): capsule 12
        // above the safe area, inset is capsule + gap only.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(0, 34), 46),
            @"fallback capsule above safe area");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(0, 34),
                   64),
            @"fallback inset is capsule plus gap");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(0, 0), 12),
            @"fallback without safe area");

        // Overlap already covered by the safe area adds no
        // bar clearance beyond capsule + gap.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(20, 34),
                   64),
            @"covered overlap adds no bar clearance");
        // Negative measurements clamp instead of inverting.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleBottomOffset(-5, -1), 12),
            @"negative inputs clamp to fallback");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleContentExtraInset(-5, -1),
                   64),
            @"negative inputs clamp inset");

        // Toast: capsule top 144 above the host bottom,
        // safe bottom 34 -> one gap above the capsule top.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       144, 34, YES),
                   -122),
            @"toast sits above visible capsule");
        // Hidden capsule (detail push / batch bar): settled
        // pill-hugging position.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       144, 34, NO),
                   -52),
            @"toast hugs host pill when capsule hidden");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleToastBottomConstant(
                       0, 34, YES),
                   -52),
            @"unmeasured capsule keeps settled toast");
        // A capsule measured implausibly low never pushes
        // the toast off the bottom edge.
        failures += LCExpect(
            LCUpdaterTabCapsuleToastBottomConstant(10, 34, YES)
                <= -12,
            @"toast constant clamped above bottom edge");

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

        // Scroll-minimize accumulation: same direction
        // adds, reversal restarts from the new delta.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleAccumulateScrollDelta(
                       10, 5),
                   15),
            @"scroll delta accumulates upward");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleAccumulateScrollDelta(
                       10, -3),
                   -3),
            @"scroll reversal restarts accumulation");
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleAccumulateScrollDelta(
                       -10, 4),
                   4),
            @"scroll reversal restarts downward too");

        // Decision: threshold crossing toggles, jitter
        // inside the band keeps the state.
        failures += LCExpect(
            LCUpdaterTabCapsuleScrollDecision(24, NO, YES, NO)
                == LCUpdaterTabCapsuleScrollActionMinimize,
            @"upward threshold minimizes");
        failures += LCExpect(
            LCUpdaterTabCapsuleScrollDecision(23, NO, YES, NO)
                == LCUpdaterTabCapsuleScrollActionNone,
            @"below threshold keeps expanded");
        failures += LCExpect(
            LCUpdaterTabCapsuleScrollDecision(-24, NO, YES, YES)
                == LCUpdaterTabCapsuleScrollActionExpand,
            @"downward threshold expands");
        failures += LCExpect(
            LCUpdaterTabCapsuleScrollDecision(-10, NO, YES, YES)
                == LCUpdaterTabCapsuleScrollActionNone,
            @"below threshold keeps minimized");
        // Top always expands, never minimizes (pull-refresh
        // and bounce included); short lists never minimize.
        failures += LCExpect(
            LCUpdaterTabCapsuleScrollDecision(100, YES, YES, YES)
                == LCUpdaterTabCapsuleScrollActionExpand,
            @"top expands minimized capsule");
        failures += LCExpect(
            LCUpdaterTabCapsuleScrollDecision(100, YES, YES, NO)
                == LCUpdaterTabCapsuleScrollActionNone,
            @"top never minimizes");
        failures += LCExpect(
            LCUpdaterTabCapsuleScrollDecision(100, NO, NO, NO)
                == LCUpdaterTabCapsuleScrollActionNone,
            @"short list never minimizes");
        failures += LCExpect(
            LCUpdaterTabCapsuleScrollDecision(100, NO, NO, YES)
                == LCUpdaterTabCapsuleScrollActionExpand,
            @"short list expands minimized capsule");

        // Geometry constants: expanded narrower than the
        // host bar, minimized at the 44pt touch floor with
        // room for the selected icon+label segment.
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleExpandedWidth, 320) &&
            LCNear(LCUpdaterTabCapsuleGap, 12) &&
            LCNear(LCUpdaterTabCapsuleMinimizedHeight, 44) &&
            LCNear(LCUpdaterTabCapsuleMinimizedWidth, 264),
            @"capsule geometry constants");

        if (failures) {
            fprintf(stderr, "%d failure(s)\n", failures);
            return 1;
        }
        printf("All tab capsule policy tests passed\n");
        return 0;
    }
}
