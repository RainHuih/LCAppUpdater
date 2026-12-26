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
    double hostBarOverlap,
    double safeAreaBottom,
    BOOL capsuleAvailable,
    BOOL batchBarVisible) {
    if (!capsuleAvailable) {
        // No capsule in this hierarchy (modal sheet, dock):
        // clear the floating host bar pill itself. -76
        // still grazed it; -120 keeps a visible gap. A
        // batch bar under a sheet is not in this hierarchy
        // either, so it does not raise the toast here.
        return -120.0;
    }
    // Batch bar top is at least 16 above the capsule top
    // (see header); extra raises past it, keeping the
    // same 24 gap above the batch bar top.
    double extra = batchBarVisible ? 16.0 : 0;
    // Unpublished layout inputs (no container layout yet):
    // nominal floating-bar overlap until first publish.
    double overlap = hostBarOverlap < 0 ? 100.0
                                        : hostBarOverlap;
    double safe = fmax(0, safeAreaBottom);
    // Capsule top from host bottom = bottom offset
    // (overlap + 12, or safe + 12 without a bar) + 40.
    // Toast bottom 24 above it, against the safe bottom
    // the constraint anchors to; bottom-anchored, so a
    // taller toast grows upward, never into the gap.
    double capsuleTopFromHostBottom =
        LCUpdaterTabCapsuleBottomOffset(overlap, safe) +
        LCUpdaterTabCapsuleHeight;
    return safe - capsuleTopFromHostBottom - 24.0 - extra;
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
