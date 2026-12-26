// LCAppUpdater — floating tab capsule geometry policy
// (Foundation only, testable).
//
// The page switcher (Installed / Browse / Tweaks / Settings)
// floats in a capsule above the host tab bar instead of
// sitting at the top. These functions pin the offsets the
// container, toast and Tweaks batch bar share so the three
// never disagree about where the capsule is. Kept free of
// UIKit so the overlap / fallback / hidden cases have
// executable coverage (Tests/LCUpdaterTabCapsulePolicyTests.m).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Capsule height; the segmented control inside is 44 with
/// 4pt insets on every side.
extern const double LCUpdaterTabCapsuleHeight;
/// Expanded capsule width cap (layout also keeps 16pt side
/// margins). 320 keeps the capsule visibly narrower than
/// the host tab bar so the two navigation layers do not
/// read as one double bar; the longest EN title
/// ("Installed", 13pt semibold) fits its 78pt segment.
extern const double LCUpdaterTabCapsuleExpandedWidth;
/// Gap between the capsule bottom and the host tab bar top,
/// and between the toast bottom and the capsule top.
extern const double LCUpdaterTabCapsuleGap;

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
/// capsule height and one gap.
double LCUpdaterTabCapsuleContentExtraInset(double hostBarOverlap,
                                            double safeAreaBottom);

/// Toast bottom constraint constant relative to the host
/// view's safe area bottom. Without a visible capsule the
/// toast hugs the host tab bar pill at -52 (the settled
/// position). With the capsule visible it sits one gap
/// above the capsule top: `capsuleTopFromHostBottom` is
/// the measured distance from the host view's bottom edge
/// to the capsule's top edge.
double LCUpdaterTabCapsuleToastBottomConstant(
    double capsuleTopFromHostBottom,
    double safeAreaBottom,
    BOOL capsuleVisible);

/// The capsule hides while a detail page is pushed (nav
/// stack deeper than the root) and while the Tweaks batch
/// bar owns the same spot.
BOOL LCUpdaterTabCapsuleShouldHide(NSUInteger navigationDepth,
                                   BOOL batchBarVisible);

/// Scroll-minimize: upward scroll shrinks the capsule to
/// an icon-only pill, downward scroll or reaching the top
/// restores it. Direction changes accumulate with
/// hysteresis so a few points of jitter never toggles.
extern const double LCUpdaterTabCapsuleMinimizeThreshold;
/// Minimized capsule size: 44 high (HIG touch floor),
/// 264 wide so the selected segment can carry icon+label
/// while the rest stay icon-only.
extern const double LCUpdaterTabCapsuleMinimizedHeight;
extern const double LCUpdaterTabCapsuleMinimizedWidth;

typedef NS_ENUM(NSInteger, LCUpdaterTabCapsuleScrollAction) {
    LCUpdaterTabCapsuleScrollActionNone = 0,
    LCUpdaterTabCapsuleScrollActionMinimize,
    LCUpdaterTabCapsuleScrollActionExpand,
};

/// Fold one contentOffset delta (positive = scrolling up,
/// content moving up) into the running accumulation. A
/// direction reversal restarts from the new delta instead
/// of cancelling through zero, so a deliberate reverse
/// scroll reaches the threshold promptly.
double LCUpdaterTabCapsuleAccumulateScrollDelta(
    double accumulated, double delta);

/// Decide from the accumulated delta. At/above the top
/// (resting, pull-refresh, bounce) always expands and
/// never minimizes; a list too short to scroll never
/// minimizes. Crossing +threshold minimizes, crossing
/// -threshold expands, anything else keeps the state.
LCUpdaterTabCapsuleScrollAction
LCUpdaterTabCapsuleScrollDecision(double accumulatedDelta,
                                  BOOL atTop,
                                  BOOL scrollable,
                                  BOOL minimized);

NS_ASSUME_NONNULL_END
