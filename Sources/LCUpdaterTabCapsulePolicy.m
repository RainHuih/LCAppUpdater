// LCAppUpdater — floating tab capsule geometry policy.
// See LCUpdaterTabCapsulePolicy.h.

#import "LCUpdaterTabCapsulePolicy.h"
#import <math.h>

const double LCUpdaterTabCapsuleHeight = 44.0;
const double LCUpdaterTabCapsuleGap = 12.0;

double LCUpdaterTabCapsuleWidth(NSUInteger segmentCount) {
    double count = segmentCount > 0 ? (double)segmentCount : 1;
    // v3: pure-icon segments, 44pt slot each plus 12pt
    // total side padding: 188 at four segments, 144 at
    // three. Total height 44, floats 12 above the host
    // tab bar, never covering it.
    return 12.0 + 44.0 * count;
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
    double capsuleTopWindowY,
    double hostHeight,
    double safeAreaBottom,
    BOOL capsuleAvailable,
    BOOL batchBarVisible) {
    if (!capsuleAvailable) {
        return -120.0;
    }
    if (!isfinite(capsuleTopWindowY) ||
        !isfinite(hostHeight) || hostHeight <= 0) {
        // Registered but unpublished: interim high spot,
        // snapped to publishedTop-24 on first publish.
        return -188.0;
    }
    double extra = batchBarVisible ? 16.0 : 0;
    double safe = fmax(0, safeAreaBottom);
    return (capsuleTopWindowY - 24.0 - extra) -
        (hostHeight - safe);
}

LCUpdaterTabCapsuleAnchorSource
LCUpdaterTabCapsuleAnchorDecision(BOOL hasPublishedTop,
                                  BOOL publisherVisible,
                                  BOOL sameWindow,
                                  BOOL sameSize,
                                  BOOL capsuleRegistered) {
    if (hasPublishedTop) {
        if (!sameWindow) {
            return LCUpdaterTabCapsuleAnchorSourceStaleWindow;
        }
        if (!sameSize) {
            return LCUpdaterTabCapsuleAnchorSourceStaleSize;
        }
        return publisherVisible
            ? LCUpdaterTabCapsuleAnchorSourcePublished
            : LCUpdaterTabCapsuleAnchorSourceRetained;
    }
    return capsuleRegistered
        ? LCUpdaterTabCapsuleAnchorSourceInterim
        : LCUpdaterTabCapsuleAnchorSourceNone;
}

BOOL LCUpdaterTabCapsuleShouldClearOnDisappear(
    BOOL beingDismissed, BOOL movingFromParent,
    BOOL modalContext) {
    return beingDismissed || movingFromParent ||
        modalContext;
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
