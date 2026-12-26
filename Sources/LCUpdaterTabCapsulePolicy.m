// LCAppUpdater — floating tab capsule geometry policy.
// See LCUpdaterTabCapsulePolicy.h.

#import "LCUpdaterTabCapsulePolicy.h"
#import <math.h>

const double LCUpdaterTabCapsuleHeight = 44.0;
const double LCUpdaterTabCapsuleGap = 12.0;

double LCUpdaterTabCapsuleWidth(NSUInteger segmentCount) {
    double count = segmentCount > 0 ? (double)segmentCount : 1;
    // Selected icon+label segment plus 48pt per icon slot:
    // 264 at four segments, 216 at three.
    return 72.0 + 48.0 * count;
}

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
