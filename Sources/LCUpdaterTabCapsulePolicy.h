// LCAppUpdater — floating tab capsule geometry policy
// (Foundation only, testable).
//
// The page switcher (Installed / Browse / Tweaks / Settings)
// floats in a small icon capsule above the host tab bar
// instead of sitting at the top: permanently the compact
// form (selected segment icon+label, the rest icon-only),
// no expanded state; scrolling up hides it entirely and
// scrolling down (or reaching the top) brings it back.
// These
// functions pin the offsets the container, toast and Tweaks
// batch bar share so the three never disagree about where
// the capsule is. Kept free of UIKit so the overlap /
// fallback / hidden cases have executable coverage
// (Tests/LCUpdaterTabCapsulePolicyTests.m).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Capsule visual height: 40, slimmer than the host tab
/// bar so the two bars keep their hierarchy. The hit area
/// expands past the visual bounds to stay at the 44pt
/// touch floor; the segmented control inside insets 3pt
/// on every side.
extern const double LCUpdaterTabCapsuleHeight;
/// Gap between the capsule bottom and the host tab bar top,
/// and between the toast bottom and the capsule top.
extern const double LCUpdaterTabCapsuleGap;

/// Capsule width for a segment count: room for the selected
/// segment's icon+label plus one icon slot per remaining
/// segment (264 for the usual four pages, narrower when a
/// page is absent). Counts below one clamp to one.
double LCUpdaterTabCapsuleWidth(NSUInteger segmentCount);

/// Distance from the container view's bottom edge to the
/// capsule's bottom edge. With a host tab bar intruding
/// `hostBarOverlap` points into the container, the capsule
/// rests one gap above the bar's top edge. Without a bar
/// (dock / modal fallback) it rests 12pt above the safe
/// area bottom. Negative inputs clamp to zero.
double LCUpdaterTabCapsuleBottomOffset(double hostBarOverlap,
                                       double safeAreaBottom);

/// Bottom additional safe area the page container needs so
/// the last row rests clear of both the capsule and the
/// host bar: the pre-capsule overlap clearance (bar top
/// +12, less whatever the safe area already covers) plus
/// capsule height and one gap (40 + 12 = 52).
double LCUpdaterTabCapsuleContentExtraInset(double hostBarOverlap,
                                            double safeAreaBottom);

/// Toast bottom constraint constant relative to the host
/// view's safe area bottom. With a capsule in the toast's
/// hierarchy the toast bottom sits 36 above the capsule's
/// measured resting top (`capsuleTopFromHostBottom`: host
/// bottom edge to capsule top edge) — measured, never
/// estimated from host bar + gap + 40, which put the
/// resting top too low and overlapped the capsule (Hui
/// screenshot 2026-12-26; the container bottom need not
/// be the window bottom). A capsule present but
/// unmeasured (top <= 0, not laid out yet) falls back to
/// -200 (never the no-capsule spot: a capsule is
/// expected on screen). Only with no capsule
/// registered at all does the toast clear the host
/// tab bar pill at -120. While the
/// Tweaks batch bar owns the capsule spot its top sits
/// at least 16 above the capsule top (56 min height vs
/// the capsule's 40, same bottom edge), so the toast
/// raises 16 more and the fallback drops to -216.
double LCUpdaterTabCapsuleToastBottomConstant(
    double capsuleTopFromHostBottom,
    double safeAreaBottom,
    BOOL capsuleAvailable,
    BOOL batchBarVisible);

/// The capsule hides while a detail page is pushed (nav
/// stack deeper than the root) and while the Tweaks batch
/// bar owns the same spot.
BOOL LCUpdaterTabCapsuleShouldHide(NSUInteger navigationDepth,
                                   BOOL batchBarVisible);

/// Scroll-hide decision for one contentOffset change.
/// Scrolling up (offset increasing) past the threshold
/// hides the capsule entirely; scrolling down past it
/// shows it again. The caller owns the accumulation state
/// (signed points scrolled in the current direction) and
/// passes it by pointer; direction reversals reset it, so
/// jitter never accumulates into a flicker.
typedef NS_ENUM(NSInteger, LCUpdaterTabCapsuleScrollAction) {
    LCUpdaterTabCapsuleScrollActionNone = 0,
    LCUpdaterTabCapsuleScrollActionHide,
    LCUpdaterTabCapsuleScrollActionShow,
};

/// Points of same-direction scroll that toggle visibility.
extern const double LCUpdaterTabCapsuleScrollThreshold;

/// Decide one offset change. `delta` is the signed offset
/// change (positive scrolling up), `offsetFromTop` the
/// distance from the resting top (0 at top, negative in
/// overscroll / pull-to-refresh), `scrollable` whether the
/// content is taller than the viewport, and
/// `beyondBottom` whether the offset is past the resting
/// bottom (bottom overscroll bounce). Near the top and on
/// short content the capsule always shows; bottom bounce
/// never counts as scrolling down.
LCUpdaterTabCapsuleScrollAction LCUpdaterTabCapsuleScrollDecision(
    BOOL currentlyHidden,
    double delta,
    double offsetFromTop,
    BOOL scrollable,
    BOOL beyondBottom,
    double *accumulation);

NS_ASSUME_NONNULL_END
