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

NS_ASSUME_NONNULL_END
