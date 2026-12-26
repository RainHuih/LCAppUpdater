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

        // Geometry: 44pt touch floor, 12pt gap, width from
        // segment count (264 for four pages, narrower for
        // three, clamped below one).
        failures += LCExpect(
            LCNear(LCUpdaterTabCapsuleHeight, 44) &&
            LCNear(LCUpdaterTabCapsuleGap, 12) &&
            LCNear(LCUpdaterTabCapsuleWidth(4), 264) &&
            LCNear(LCUpdaterTabCapsuleWidth(3), 216) &&
            LCNear(LCUpdaterTabCapsuleWidth(0),
                   LCUpdaterTabCapsuleWidth(1)),
            @"capsule geometry constants");

        if (failures) {
            fprintf(stderr, "%d failure(s)\n", failures);
            return 1;
        }
        printf("All tab capsule policy tests passed\n");
        return 0;
    }
}
