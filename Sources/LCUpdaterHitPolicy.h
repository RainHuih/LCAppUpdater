// LCAppUpdater — expanded hit-region policy (Foundation only).
//
// Compact 32pt controls accept touches in a 44pt-tall region. The
// geometry and routing decisions live here so overlap priority and
// reroute eligibility have executable coverage; UIKit traversal in
// LCUpdaterUI.m only collects frames and applies the verdict.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Minimum interactive height for compact controls.
extern const CGFloat LCUpdaterMinimumHitHeight; // 44

/// Frame grown vertically (centered) to at least the minimum hit
/// height. Already-tall frames are returned unchanged.
CGRect LCUpdaterExpandedHitFrame(CGRect frame);

/// Frame boxing that works on both iOS and macOS (the NSValue
/// CGRect conveniences are iOS-only; host tests compile on macOS).
NSValue *LCUpdaterHitValueWithFrame(CGRect frame);
CGRect LCUpdaterHitFrameFromValue(NSValue *value);

/// Indexes of the expanded buttons whose hit frame contains
/// the point, front-to-back. Frames are in a common
/// coordinate space, in traversal (subview, back-to-front)
/// order, and must already be expanded
/// (LCUpdaterExpandedHitFrame) and clipped to their
/// clipping ancestors by the caller — this never
/// re-expands, so a clipped-away strip cannot hit. The
/// last collected match is the topmost button, so
/// candidates come back in reverse order; the caller
/// walks them applying its own ancestor/occlusion
/// filters and takes the first that passes. (The old
/// first-match target index disagreed with the actual
/// front-to-back routing and was never wired in;
/// batch5 m5.)
NSArray<NSNumber *> *LCUpdaterExpandedHitCandidateIndexes(
    NSArray<NSValue *> *frames, CGPoint point);

/// What the system's hit test landed on, reduced for routing.
typedef NS_ENUM(NSInteger, LCUpdaterHitKind) {
    LCUpdaterHitKindPlainArea,       // container / label / empty space
    LCUpdaterHitKindControl,         // UIControl (incl. the buttons)
    LCUpdaterHitKindScrollableList,  // UITableView / UICollectionView
};

/// Rerouting to an expanded button is only allowed from plain areas;
/// a touch on a real control or list content is never stolen.
BOOL LCUpdaterHitShouldReroute(LCUpdaterHitKind kind);

/// Sources error-row Retry geometry. The pill is 36pt tall
/// visually and expands to the 44pt hit height (±4). Above it
/// sits the 36pt pill row whose 32pt Sort/Layout segments
/// expand 4pt below the row's bottom edge, and below it the
/// scrollable list, whose touches never reroute. The error
/// container's padding is what makes the full 44pt real:
/// stack spacing 3 + top padding 5 puts the pill top 8pt
/// below the pill row, so its expanded top lands exactly
/// where the sort segment's expansion ends (no stolen strip);
/// bottom padding 4 keeps the expanded bottom inside the
/// container's plain area instead of over the list.
extern const CGFloat LCUpdaterSourcesErrorRetryHeight;    // 36
extern const CGFloat LCUpdaterSourcesErrorTopPadding;     // 5
extern const CGFloat LCUpdaterSourcesErrorBottomPadding;  // 4

NS_ASSUME_NONNULL_END
