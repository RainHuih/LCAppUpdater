// LCAppUpdater — floating tab capsule geometry policy.
// See LCUpdaterTabCapsulePolicy.h.

#import "LCUpdaterTabCapsulePolicy.h"
#import <math.h>

const double LCUpdaterTabCapsuleHeight = 40.0;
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
        // Clear the floating host bar itself (~64 tall from
        // the safe bottom): -52 overlapped its top edge.
        return -76.0;
    }
    // Toast bottom 16 above the capsule top, expressed
    // against the safe area bottom the constraint anchors
    // to. The bottom edge is anchored, so a taller toast
    // grows upward and never eats into this gap.
    double constant = fmax(0, safeAreaBottom) -
        capsuleTopFromHostBottom - 16.0;
    // Floor the raise: even a mis-measured capsule top must
    // keep the toast above host bar + capsule + gap
    // (76 + 40 + 16, plus margin), never overlapping either.
    return fmin(-144.0, constant);
}

BOOL LCUpdaterTabCapsuleShouldHide(NSUInteger navigationDepth,
                                   BOOL batchBarVisible) {
    return navigationDepth > 1 || batchBarVisible;
}

const double LCUpdaterTabCapsuleScrollThreshold = 24.0;

LCUpdaterTabCapsuleScrollAction LCUpdaterTabCapsuleScrollDecision(
    BOOL currentlyHidden,
    double delta,
    double offsetFromTop,
    BOOL scrollable,
    BOOL beyondBottom,
    double *accumulation) {
    double accumulated = accumulation ? *accumulation : 0;
    LCUpdaterTabCapsuleScrollAction action =
        LCUpdaterTabCapsuleScrollActionNone;
    if (!scrollable || offsetFromTop <= 8.0) {
        // Short content never hides; the top (including
        // pull-to-refresh overscroll) always shows.
        accumulated = 0;
        action = currentlyHidden
            ? LCUpdaterTabCapsuleScrollActionShow
            : LCUpdaterTabCapsuleScrollActionNone;
    } else if (beyondBottom && delta < 0) {
        // Bottom bounce settling back is not a scroll down;
        // it must not reshow the capsule on its own.
        accumulated = 0;
    } else if (delta != 0) {
        if ((accumulated > 0 && delta < 0) ||
            (accumulated < 0 && delta > 0)) {
            // Direction reversal starts a fresh run.
            accumulated = delta;
        } else {
            accumulated += delta;
        }
        if (!currentlyHidden &&
            accumulated >= LCUpdaterTabCapsuleScrollThreshold) {
            accumulated = 0;
            action = LCUpdaterTabCapsuleScrollActionHide;
        } else if (currentlyHidden &&
                   accumulated <=
                       -LCUpdaterTabCapsuleScrollThreshold) {
            accumulated = 0;
            action = LCUpdaterTabCapsuleScrollActionShow;
        }
    }
    if (accumulation) {
        *accumulation = accumulated;
    }
    return action;
}
