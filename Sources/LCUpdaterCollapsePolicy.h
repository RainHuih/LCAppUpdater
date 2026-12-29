// LCAppUpdater — collapsing-header policy (Foundation only).
//
// Pure decisions behind LCUpdaterTopBarCollapser in LCUpdaterUI.m:
// amount clamping/progress, scroll-delta handling (pull-down
// exclusion, bottom-overscroll rebound, pull-down restore), the
// relative max offset, and the release snap decision (progress,
// velocity, short content, armed restore). UIKit code only measures
// the scroll view, feeds numbers in, and applies the verdict as
// transform/alpha/animation, so the thresholds and their precedence
// have executable coverage (Tests/LCUpdaterCollapsePolicyTests.m).
//
// Offsets are relative to the resting top: 0 at the top, negative
// while pulling down past it. Amount is 0 expanded and
// expandedHeight fully hidden.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Offset at or below which the header counts as resting at the top.
extern const CGFloat LCUpdaterCollapseNearTopOffset; // 8

/// Pulling down past this offset is a deliberate restore gesture.
extern const CGFloat LCUpdaterCollapsePullDownRestoreOffset; // -40

/// Release velocity (pt/s) past which the flick direction overrides
/// the progress-based snap decision. Exactly at the threshold does
/// not override.
extern const CGFloat LCUpdaterCollapseSnapVelocityThreshold; // 500

/// Test-only: collapsing-header spec; UI inlines the equivalent math (only the inset helpers/constants are called).
/// Amount clamped to [0, expandedHeight], exactly as the collapser's
/// setAmount: always has (a zero expanded height pins amount to 0).
CGFloat LCUpdaterCollapseClampedAmount(CGFloat amount,
                                       CGFloat expandedHeight);

/// Test-only: collapsing-header spec; see LCUpdaterCollapseClampedAmount.
/// Collapse progress: amount / expandedHeight, 0 when there is no
/// measured height. Deliberately unclamped, matching the original.
CGFloat LCUpdaterCollapseProgress(CGFloat amount, CGFloat expandedHeight);

/// Test-only (LCUpdaterCollapseRescaledAmount): see the sibling test-only note in this header.
/// Amount after the expanded height changes (header rows appear or
/// disappear): scaled by the old progress, not clamped, so a fully
/// collapsed header stays fully collapsed at the new height and a
/// half-collapsed one keeps its proportion.
CGFloat LCUpdaterCollapseRescaledAmount(CGFloat amount,
                                        CGFloat oldExpandedHeight,
                                        CGFloat newExpandedHeight);

/// Top content inset reserving room for the expanded header:
/// header height plus 4 (2 top padding + 2 gap below), 0 before the
/// header is measured.
CGFloat LCUpdaterCollapseTopInset(CGFloat expandedHeight);

/// Bottom content inset reserving room below the last row: the
/// largest of the host view's bottom safe-area inset (the floating
/// tab bar region), the measured tab-bar overlap, and the keyboard
/// overlap, plus 12pt breathing room. The content scroll views are
/// pinned to the view bottom with automatic inset adjustment off
/// (the collapser owns the top inset), so without this the last row
/// rests under the tab bar / keyboard and cannot be scrolled clear.
/// Negative inputs (bar/keyboard off-screen) count as zero.
CGFloat LCUpdaterCollapseBottomInset(CGFloat safeAreaBottom,
                                     CGFloat tabBarOverlap,
                                     CGFloat keyboardOverlap);

/// Test-only (LCUpdaterCollapseMaxOffset): see the sibling test-only note in this header.
/// Largest relative offset the content can reach:
/// contentHeight + adjusted top/bottom insets - bounds height. The
/// top inset (the header height) must be included; omitting it made
/// short content look like it could not scroll at all and the header
/// could never collapse there. Negative for content much shorter
/// than the viewport.
CGFloat LCUpdaterCollapseMaxOffset(CGFloat contentHeight,
                                   CGFloat adjustedTopInset,
                                   CGFloat adjustedBottomInset,
                                   CGFloat boundsHeight);

/// Test-only (LCUpdaterCollapseDelta): see the sibling test-only note in this header.
/// Scroll delta that moves the header. Only travel above the resting
/// top counts, so pull-to-refresh overscroll and its bounce-back
/// never move the header: both offsets are floored at 0 first.
CGFloat LCUpdaterCollapseDelta(CGFloat offset, CGFloat lastOffset);

/// What a scroll event should do to the header.
typedef NS_ENUM(NSInteger, LCUpdaterCollapseScrollAction) {
    /// Delta is zero; nothing moves.
    LCUpdaterCollapseScrollActionNone,
    /// Apply the delta to the amount (clamped by the caller).
    LCUpdaterCollapseScrollActionApplyDelta,
    /// Bounce-back from bottom overscroll on short content: not a
    /// user scroll-down, do not re-expand.
    LCUpdaterCollapseScrollActionIgnoreRebound,
    /// Deliberate pull-down past the top while the finger is down:
    /// arm restore-on-release instead of starting (and on every
    /// scroll event restarting) the snap animation mid-drag.
    LCUpdaterCollapseScrollActionArmRestore,
    /// Deliberate pull-down past the top with no finger down
    /// (deceleration/refresh settle): restore immediately.
    LCUpdaterCollapseScrollActionRestoreNow,
};

/// Test-only (LCUpdaterCollapseScrollActionForOffset): see the sibling test-only note in this header.
/// Scroll-event verdict. Precedence matches the original collapser:
/// pull-down restore first, then the rebound exclusion, then the
/// delta itself.
LCUpdaterCollapseScrollAction LCUpdaterCollapseScrollActionForOffset(
    CGFloat offset, CGFloat delta, CGFloat maxOffset, BOOL isDragging);

/// Test-only (LCUpdaterCollapseShouldExpandOnLayoutSwitch): see the sibling test-only note in this header.
/// On a layout switch (table <-> collection) the baseline resyncs;
/// if the newly tracked scroll view rests near the top, the header
/// expands rather than staying collapsed over fresh content.
BOOL LCUpdaterCollapseShouldExpandOnLayoutSwitch(CGFloat offset);

/// Where the header settles when scrolling ends.
typedef NS_ENUM(NSInteger, LCUpdaterCollapseSnapDecision) {
    /// Already settled (or no measured height); do nothing.
    LCUpdaterCollapseSnapDecisionNone,
    LCUpdaterCollapseSnapDecisionExpand,
    LCUpdaterCollapseSnapDecisionCollapse,
    /// The armed pull-down restore fires: expand, and the caller
    /// clears its restore-on-release flag. Distinct from a plain
    /// expand so the flag is only consumed when it actually fires
    /// (with no measured height the decision is None and the flag
    /// stays armed, as before).
    LCUpdaterCollapseSnapDecisionRestoreExpand,
};

/// Test-only (LCUpdaterCollapseSnapDecisionForState): see the sibling test-only note in this header.
/// Release snap verdict. Precedence matches the original collapser:
/// no measured height, then armed restore, then resting-at-top
/// (expand, unless short content — maxOffset not beyond the header
/// height — was flicked mostly collapsed, which falls through to
/// the progress/velocity decision and so stays collapsed), then
/// already-settled progress, then progress > 0.5 with a fast flick
/// (velocityY beyond +/-500) overriding the direction.
LCUpdaterCollapseSnapDecision LCUpdaterCollapseSnapDecisionForState(
    CGFloat expandedHeight, CGFloat progress, CGFloat offset,
    CGFloat maxOffset, CGFloat velocityY, BOOL restoreOnRelease);

NS_ASSUME_NONNULL_END
