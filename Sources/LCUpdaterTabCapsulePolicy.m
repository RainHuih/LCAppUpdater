// LCAppUpdater — floating tab capsule geometry policy.
// See LCUpdaterTabCapsulePolicy.h.

#import "LCUpdaterTabCapsulePolicy.h"
#import <math.h>

const double LCUpdaterTabCapsuleHeight = 52.0;
const double LCUpdaterTabCapsuleGap = 12.0;
const double LCUpdaterTabCapsuleExpandedWidth = 320.0;

double LCUpdaterTabCapsuleBottomOffset(double hostBarOverlap,
                                       double safeAreaBottom) {
    double overlap = fmax(0, hostBarOverlap);
    double safe = fmax(0, safeAreaBottom);
    if (overlap > 0) {
        return overlap + LCUpdaterTabCapsuleGap;
    }
    return safe + 12.0;
}

double LCUpdaterTabCapsuleContentExtraInset(double hostBarOverlap,
                                            double safeAreaBottom) {
    double overlap = fmax(0, hostBarOverlap);
    double safe = fmax(0, safeAreaBottom);
    double barClearance = overlap > 0
        ? fmax(0, overlap + 12.0 - safe)
        : 0;
    return barClearance + LCUpdaterTabCapsuleHeight +
        LCUpdaterTabCapsuleGap;
}

double LCUpdaterTabCapsuleToastBottomConstant(
    double capsuleTopFromHostBottom,
    double safeAreaBottom,
    BOOL capsuleVisible) {
    if (!capsuleVisible || capsuleTopFromHostBottom <= 0) {
        return -52.0;
    }
    // Toast bottom one gap above the capsule top, expressed
    // against the safe area bottom the constraint anchors to.
    double constant = fmax(0, safeAreaBottom) -
        capsuleTopFromHostBottom - LCUpdaterTabCapsuleGap;
    // Never let a mis-measured capsule push the toast below
    // the settled pill-hugging position's neighbourhood or
    // off the bottom edge.
    return fmin(-12.0, constant);
}

BOOL LCUpdaterTabCapsuleShouldHide(NSUInteger navigationDepth,
                                   BOOL batchBarVisible) {
    return navigationDepth > 1 || batchBarVisible;
}

const double LCUpdaterTabCapsuleMinimizeThreshold = 24.0;
const double LCUpdaterTabCapsuleMinimizedHeight = 44.0;
const double LCUpdaterTabCapsuleMinimizedWidth = 264.0;

double LCUpdaterTabCapsuleAccumulateScrollDelta(
    double accumulated, double delta) {
    if ((accumulated > 0 && delta < 0) ||
        (accumulated < 0 && delta > 0)) {
        return delta;
    }
    return accumulated + delta;
}

LCUpdaterTabCapsuleScrollAction
LCUpdaterTabCapsuleScrollDecision(double accumulatedDelta,
                                  BOOL atTop,
                                  BOOL scrollable,
                                  BOOL minimized) {
    if (atTop || !scrollable) {
        return minimized
            ? LCUpdaterTabCapsuleScrollActionExpand
            : LCUpdaterTabCapsuleScrollActionNone;
    }
    if (!minimized &&
        accumulatedDelta >= LCUpdaterTabCapsuleMinimizeThreshold) {
        return LCUpdaterTabCapsuleScrollActionMinimize;
    }
    if (minimized &&
        accumulatedDelta <= -LCUpdaterTabCapsuleMinimizeThreshold) {
        return LCUpdaterTabCapsuleScrollActionExpand;
    }
    return LCUpdaterTabCapsuleScrollActionNone;
}
