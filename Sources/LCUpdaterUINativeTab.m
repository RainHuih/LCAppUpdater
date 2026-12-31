// LCAppUpdater — Native tab entry UI (split from LCUpdaterUI.m).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIInternal.h"
#import <QuartzCore/QuartzCore.h>

/// Distinctive tabBarItem tag on the native container, so
/// the official-tab badge overlay can locate our slot in
/// the host's tabBar.items by identity, never by title
/// (a same-named host/plugin tab must not attract it).
static const NSInteger LCUpdaterNativeTabItemTag = 0x4C5550;
/// Defined with the container implementation below;
/// declared here for the container's dealloc.
static void *LCUpdaterPluginTabsKVOContext;

#pragma mark - Main-thread hitch watchdog

/// Breadcrumb for hitch attribution: set on tab switch so a
/// >50ms runloop turn logs which page it landed on.
static NSString *LCUpdaterHitchBreadcrumb;
static void LCUpdaterInstallHitchWatchdog(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static CFTimeInterval turnStart;
        static CFTimeInterval lastLog;
        static NSUInteger coalesced;
        CFRunLoopObserverRef observer =
            CFRunLoopObserverCreateWithHandler(
                NULL,
                kCFRunLoopBeforeSources |
                    kCFRunLoopBeforeWaiting,
                YES, 0,
                ^(CFRunLoopObserverRef __unused obs,
                  CFRunLoopActivity activity) {
                    CFTimeInterval now =
                        CACurrentMediaTime();
                    if (activity ==
                        kCFRunLoopBeforeSources) {
                        turnStart = now;
                        return;
                    }
                    if (turnStart <= 0) {
                        return;
                    }
                    CFTimeInterval dur = now - turnStart;
                    turnStart = 0;
                    if (dur < 0.050) {
                        return;
                    }
                    // Throttle: at most one line/sec; the
                    // log writer rewrites the whole file per
                    // line, so an unthrottled watchdog would
                    // become its own hitch.
                    if (now - lastLog < 1.0) {
                        coalesced++;
                        return;
                    }
                    lastLog = now;
                    LCLogDebug(
                        @"Hitch %.0fms%@%@",
                        dur * 1000,
                        LCUpdaterHitchBreadcrumb
                            ? [NSString stringWithFormat:
                                  @" after %@",
                                  LCUpdaterHitchBreadcrumb]
                            : @"",
                        coalesced
                            ? [NSString stringWithFormat:
                                  @" (+%lu coalesced)",
                                  (unsigned long)coalesced]
                            : @"");
                    coalesced = 0;
                });
        CFRunLoopAddObserver(CFRunLoopGetMain(),
                             observer,
                             kCFRunLoopCommonModes);
        CFRelease(observer);
    });
}

#pragma mark - Floating tab capsule registry

NSString *const
    LCUpdaterTweaksBatchBarVisibilityDidChangeNotification =
        @"LCUpdaterTweaksBatchBarVisibilityDidChange";
NSString *const
    LCUpdaterTabCapsuleScrollVisibilityDidChangeNotification =
        @"LCUpdaterTabCapsuleScrollVisibilityDidChange";

/// Live tab capsules (native containers only; the modal
/// manager keeps its own tab bar and never registers).
/// Weak set, not a single slot: dock and overlay containers
/// coexist, and the single slot held whichever registered
/// last — on device that was not the capsule in the toast
/// host's window branch, measurement returned null, and
/// the toast fell to the no-capsule spot on top of the
/// visible capsule (Hui log 2026-12-26, capsule inf).
static NSHashTable<UIView *> *LCUpdaterRegisteredTabCapsuleViews;
static __weak UIView *LCUpdaterRegisteredTabCapsuleView;
static BOOL LCUpdaterTabCapsuleHiddenForBatchBar;
/// Host-bar overlap last published by a native container's
/// layout pass — the same input that sets the capsule's
/// bottom constraint. Kept for content inset / batch-bar
/// fallback / diagnostics. -1 = unpublished yet.
static CGFloat LCUpdaterPublishedHostBarOverlap = -1;
/// Capsule resting top in WINDOW coordinates, published
/// by the owning container from its own viewDidLayoutSubviews
/// (it knows the capsule bottom constraint and its own
/// frame; conversion starts from the container view
/// itself, never from the capsule view — measuring that
/// returned inf on device, and overlap arithmetic assumed
/// the container bottom is the window bottom, which the
/// overlay sheet falsified: toast overlapped at -142,
/// Hui 2026-12-26). Toast bottom = this - 24 exactly.
/// NaN = unpublished; toast holds interim -188 and snaps
/// on first publish. Scroll-hide transform / hidden flag
/// never move it: resting spot only.
static CGFloat LCUpdaterPublishedCapsuleTopWindowY = NAN;
static __weak id LCUpdaterCapsuleTopPublisher;
/// Window + size the top was published for, and whether
/// the publisher is currently on screen. Host tab
/// switches retain the value (publisherVisible=NO);
/// another window/size makes it stale and unusable.
static __weak UIWindow *LCUpdaterCapsuleTopWindow;
static CGSize LCUpdaterCapsuleTopWindowSize;
static BOOL LCUpdaterCapsuleTopPublisherVisible;
static BOOL LCUpdaterTabCapsuleScrollHidden;
/// Set when the published top is cleared (modal / dismiss /
/// detach / dealloc): the capsule may still be registered
/// behind a sheet, but toast anchoring must fall back to
/// the no-capsule spot (-120), not the interim -188 that
/// means "registered, first publish pending". Cleared by
/// the next publish only — layout re-registration while
/// covered must not resurrect the interim anchor.
static BOOL LCUpdaterCapsuleAnchorSuppressed;

static void LCUpdaterUnregisterTabCapsuleView(UIView *view) {
    if (!view) { return; }
    [LCUpdaterRegisteredTabCapsuleViews removeObject:view];
    if (LCUpdaterRegisteredTabCapsuleView == view) {
        LCUpdaterRegisteredTabCapsuleView =
            LCUpdaterRegisteredTabCapsuleViews.anyObject;
    }
    if (!LCUpdaterRegisteredTabCapsuleViews.count) {
        LCUpdaterTabCapsuleHiddenForBatchBar = NO;
        LCUpdaterTabCapsuleScrollHidden = NO;
    }
}
void LCUpdaterRegisterTabCapsuleView(UIView *view) {
    if (!LCUpdaterRegisteredTabCapsuleViews) {
        LCUpdaterRegisteredTabCapsuleViews =
            [NSHashTable weakObjectsHashTable];
    }
    if (view) {
        [LCUpdaterRegisteredTabCapsuleViews addObject:view];
        LCUpdaterRegisteredTabCapsuleView = view;
    } else {
        // A container going away unregisters only itself;
        // clearing the whole registry would drop a sibling
        // container's live capsule.
        UIView *gone = LCUpdaterRegisteredTabCapsuleView;
        if (gone) {
            [LCUpdaterRegisteredTabCapsuleViews removeObject:gone];
        }
        LCUpdaterRegisteredTabCapsuleView =
            LCUpdaterRegisteredTabCapsuleViews.anyObject;
        if (!LCUpdaterRegisteredTabCapsuleViews.count) {
            LCUpdaterTabCapsuleHiddenForBatchBar = NO;
            LCUpdaterTabCapsuleScrollHidden = NO;
        }
    }
}

/// Publish / retain / clear the capsule resting top.
/// Publish: owning container's layout. Retain: host tab
/// switch (value kept, toast must not move). Clear:
/// dealloc / dismiss / remove / modal, publisher-checked
/// so a sibling container's publish survives.
/// Publisher really on screen: no hidden/faded ancestor,
/// no presented controller anywhere up the chain (a host
/// sheet over the container leaves the container's own
/// presentedViewController nil, so the old check
/// republished under the sheet), foreground scene.
static BOOL LCUpdaterCapsulePublisherVisible(
        UIViewController *publisher) {
    if (!publisher.isViewLoaded || !publisher.view.window ||
        publisher.view.window.windowScene.activationState ==
            UISceneActivationStateBackground) {
        return NO;
    }
    for (UIView *view = publisher.view; view;
         view = view.superview) {
        if (view.hidden || view.alpha <= 0.01) {
            return NO;
        }
    }
    for (UIViewController *vc = publisher; vc;
         vc = vc.parentViewController) {
        if (vc.isBeingDismissed ||
            (vc.presentedViewController &&
             !vc.presentedViewController.isBeingDismissed)) {
            return NO;
        }
    }
    return YES;
}
static void LCUpdaterPublishCapsuleTopWindowY(
    id publisher, CGFloat topWindowY, CGFloat overlap,
    CGRect containerFrameInWindow, CGRect capsuleFrame,
    UIWindow *window) {
    if (!isfinite(topWindowY) || !window) { return; }
    CGSize size = window.bounds.size;
    BOOL contextChanged =
        isfinite(LCUpdaterPublishedCapsuleTopWindowY) &&
        (LCUpdaterCapsuleTopWindow != window ||
         fabs(LCUpdaterCapsuleTopWindowSize.width -
              size.width) > 0.5 ||
         fabs(LCUpdaterCapsuleTopWindowSize.height -
              size.height) > 0.5);
    BOOL changed = contextChanged ||
        !isfinite(LCUpdaterPublishedCapsuleTopWindowY) ||
        fabs(LCUpdaterPublishedCapsuleTopWindowY -
             topWindowY) > 0.5 ||
        !LCUpdaterCapsuleTopPublisherVisible;
    LCUpdaterPublishedCapsuleTopWindowY = topWindowY;
    LCUpdaterCapsuleAnchorSuppressed = NO;
    LCUpdaterCapsuleTopPublisher = publisher;
    LCUpdaterCapsuleTopWindow = window;
    LCUpdaterCapsuleTopWindowSize = size;
    LCUpdaterCapsuleTopPublisherVisible = YES;
    if (changed) {
        // Audit line: overlap input vs actual capsule
        // frame — the pair whose disagreement (container
        // bottom != window bottom) caused the overlap.
        LCLogDebug(
            @"CapsuleTop publish top=%.1f overlap=%.1f "
            @"reason=%@ containerInWindow=%@ "
            @"capsuleFrame=%@",
            topWindowY, overlap,
            contextChanged ? @"window-or-size-change"
                           : @"layout",
            NSStringFromCGRect(containerFrameInWindow),
            NSStringFromCGRect(capsuleFrame));
    }
}
static void LCUpdaterClearCapsuleTop(id publisher,
                                     NSString *reason) {
    if (LCUpdaterCapsuleTopPublisher == publisher &&
        isfinite(LCUpdaterPublishedCapsuleTopWindowY)) {
        LCLogDebug(@"CapsuleTop clear reason=%@ top=%.1f",
                     reason,
                     LCUpdaterPublishedCapsuleTopWindowY);
        LCUpdaterPublishedCapsuleTopWindowY = NAN;
        LCUpdaterCapsuleAnchorSuppressed = YES;
        LCUpdaterCapsuleTopPublisher = nil;
        LCUpdaterCapsuleTopWindow = nil;
        LCUpdaterCapsuleTopWindowSize = CGSizeZero;
        LCUpdaterCapsuleTopPublisherVisible = NO;
    }
}
static void LCUpdaterRetainCapsuleTop(id publisher) {
    if (LCUpdaterCapsuleTopPublisher == publisher &&
        isfinite(LCUpdaterPublishedCapsuleTopWindowY) &&
        LCUpdaterCapsuleTopPublisherVisible) {
        LCUpdaterCapsuleTopPublisherVisible = NO;
        LCLogDebug(
            @"CapsuleTop retain reason=host-tab-switch "
            @"top=%.1f",
            LCUpdaterPublishedCapsuleTopWindowY);
    }
}
static LCUpdaterTabCapsuleAnchorSource
LCUpdaterCapsuleAnchorSourceForHostView(UIView *hostView) {
    UIWindow *window = hostView.window;
    // A nil host window proves nothing: on device the
    // toast host reports window=nil while the toast is on
    // screen (log 2026-12-26 20:23, anchor=stale-window,
    // bottomConstant -188, gap 87 instead of 24). Only a
    // host proven to sit in another window/size makes
    // the published top stale; unknown keeps it, which
    // is what placed the toast at -125 before the retain
    // change added this check.
    BOOL sameWindow = !window ||
        LCUpdaterCapsuleTopWindow == window;
    BOOL sameSize = !window || (sameWindow &&
        fabs(LCUpdaterCapsuleTopWindowSize.width -
             window.bounds.size.width) <= 0.5 &&
        fabs(LCUpdaterCapsuleTopWindowSize.height -
             window.bounds.size.height) <= 0.5);
    return LCUpdaterTabCapsuleAnchorDecision(
        isfinite(LCUpdaterPublishedCapsuleTopWindowY),
        LCUpdaterCapsuleTopPublisherVisible, sameWindow,
        sameSize,
        LCUpdaterRegisteredTabCapsuleViews.count > 0 &&
            !LCUpdaterCapsuleAnchorSuppressed);
}
static NSString *LCUpdaterCapsuleAnchorSourceName(
    LCUpdaterTabCapsuleAnchorSource source) {
    switch (source) {
        case LCUpdaterTabCapsuleAnchorSourcePublished:
            return @"published";
        case LCUpdaterTabCapsuleAnchorSourceRetained:
            return @"retained";
        case LCUpdaterTabCapsuleAnchorSourceInterim:
            return @"interim";
        case LCUpdaterTabCapsuleAnchorSourceStaleWindow:
            return @"stale-window";
        case LCUpdaterTabCapsuleAnchorSourceStaleSize:
            return @"stale-size";
        case LCUpdaterTabCapsuleAnchorSourceNone:
            return @"none";
    }
}

/// Pick the registered capsule that can actually be
/// measured against hostView: same window, has a
/// superview, laid out, finite conversion. Any capsule
/// in the same window converts correctly through window
/// coordinates even across hierarchy branches (overlay
/// sheet vs window root toast host) — ancestry is not
/// required, and requiring it is what failed on device.
static UIView *LCUpdaterMeasurableTabCapsuleInView(
    UIView *hostView) {
    if (!hostView.window) { return nil; }
    for (UIView *capsule in
         LCUpdaterRegisteredTabCapsuleViews) {
        if (!capsule.window ||
            capsule.window != hostView.window ||
            !capsule.superview ||
            CGRectGetHeight(capsule.bounds) < 1 ||
            !isfinite(capsule.center.x) ||
            !isfinite(capsule.center.y)) {
            continue;
        }
        return capsule;
    }
    return nil;
}

void LCUpdaterSetTabCapsuleHiddenForBatchBar(BOOL hidden) {
    LCUpdaterTabCapsuleHiddenForBatchBar = hidden;
}

/// Scroll-hide state. Toast placement ignores it (fixed
/// Y above the capsule's resting spot; following the
/// capsule made the toast jump while scrolling). Changes
/// still post a notification for other consumers.
void LCUpdaterSetTabCapsuleScrollHidden(BOOL hidden) {
    if (LCUpdaterTabCapsuleScrollHidden == hidden) {
        return;
    }
    LCUpdaterTabCapsuleScrollHidden = hidden;
    [[NSNotificationCenter defaultCenter]
        postNotificationName:
            LCUpdaterTabCapsuleScrollVisibilityDidChangeNotification
                      object:nil];
}

/// Scroll-hide input arrives through the root pages'
/// scrollViewDidScroll delegate callbacks, forwarded here
/// to the live native container. Delegate callbacks are
/// the mechanism the collapsing header already relies on
/// every scroll frame. The previous contentOffset KVO
/// binding did not hide the capsule on device (Browse
/// scroll-up, head a2e1227) and was the only KVO scroll
/// observer in the codebase, so it is gone.
/// Weak: the container owns the capsule; a rebuilt or
/// re-appearing container re-registers itself, and the
/// handler ignores scroll views outside its own view
/// tree (modal manager pages forward too and must not
/// drive the overlay capsule).
@protocol LCUpdaterTabCapsuleScrollHandling <NSObject>
- (void)tabCapsuleScrollViewDidScroll:(UIScrollView *)scrollView;
@end
static __weak id<LCUpdaterTabCapsuleScrollHandling>
    LCUpdaterTabCapsuleScrollHandler;
static void LCUpdaterRegisterTabCapsuleScrollHandler(
    id<LCUpdaterTabCapsuleScrollHandling> _Nullable handler) {
    LCUpdaterTabCapsuleScrollHandler = handler;
}
void LCUpdaterTabCapsuleScrollViewDidScroll(
    UIScrollView *scrollView) {
    [LCUpdaterTabCapsuleScrollHandler
        tabCapsuleScrollViewDidScroll:scrollView];
}


/// Dynamic capsule colors. Baked CGColors / rendered
/// segment images cannot follow appearance flips on their
/// own, so the container reapplies them from
/// traitCollectionDidChange.
/// Hairline for the pre-iOS 26 material fallback only;
/// Liquid Glass draws its own edge highlight.
static UIColor *LCUpdaterTabCapsuleBorderColor(void) {
    return LCUpdaterSeparatorColor();
}
/// Selected pill over glass / chrome material, matching
/// the host tab bar: light gray-blue translucent, slightly
/// darker than the bright glass in light mode and slightly
/// lighter in dark mode. The old translucent-white pill
/// read as an opaque plastic chip against the glass.
static UIColor *LCUpdaterTabCapsuleSelectedPillColor(void) {
    return [UIColor colorWithDynamicProvider:
        ^UIColor *(UITraitCollection *traits) {
            (void)traits;
            // Light mode all-light (Hui 2026-12-31):
            // selected pill accent shallow fill, dark
            // deep accent fill. No ink/black fill.
            (void)traits;
            return LCUpdaterAccentFillColor();
        }];
}
/// Segmented-control track removal. backgroundColor clear
/// does not remove the control's own track material (the
/// gray fill inside the capsule on iOS 26, and the gray
/// track below it); only background / divider images do.
/// All segments get a clear image so the capsule glass
/// (plus our pill view) is the only surface.
static UIImage *LCUpdaterTabCapsuleClearImage(void) {
    static UIImage *image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        UIGraphicsImageRenderer *renderer =
            [[UIGraphicsImageRenderer alloc]
                initWithSize:CGSizeMake(1, 1)];
        image = [renderer
            imageWithActions:^(
                UIGraphicsImageRendererContext *ctx) {
                (void)ctx;
            }];
    });
    return image;
}
static void LCUpdaterTabCapsuleApplySwitcherAppearance(
    UISegmentedControl *switcher, UITraitCollection *traits) {
    (void)traits;
    UIImage *clear = LCUpdaterTabCapsuleClearImage();
    // Every state clear, selected included: on iOS 26 the
    // control ignores the selected background image and
    // paints selectedSegmentTintColor as a square-cornered
    // rectangle filling the segment (Hui screenshot
    // 2026-12-26). The rounded pill is our own view behind
    // the switcher (tabCapsulePillView), so the control
    // itself must paint nothing.
    const UIControlState bgStates[] = {
        UIControlStateNormal, UIControlStateSelected,
        UIControlStateHighlighted,
        UIControlStateSelected | UIControlStateHighlighted,
    };
    for (NSUInteger i = 0; i < 4; i++) {
        [switcher setBackgroundImage:clear
                            forState:bgStates[i]
                          barMetrics:UIBarMetricsDefault];
    }
    const UIControlState states[] = {
        UIControlStateNormal, UIControlStateSelected,
        UIControlStateHighlighted,
        UIControlStateSelected | UIControlStateHighlighted,
    };
    for (NSUInteger left = 0; left < 4; left++) {
        for (NSUInteger right = 0; right < 4; right++) {
            [switcher setDividerImage:clear
                  forLeftSegmentState:states[left]
                    rightSegmentState:states[right]
                           barMetrics:UIBarMetricsDefault];
        }
    }
    // No tint: it is what painted the square rectangle.
    switcher.selectedSegmentTintColor = nil;
}
/// Explicit segment widths so the pill view can be framed
/// exactly: icon slots fixed, the selected icon+label
/// segment takes the rest of the switcher width.
static CGFloat LCUpdaterTabCapsuleSegmentWidth(
    NSUInteger index, NSInteger selected, NSUInteger count,
    CGFloat switcherWidth) {
    (void)index;
    (void)selected;
    (void)count;
    (void)switcherWidth;
    // Prototype dock pitch: slot 44 + gap 4 = 48, slot
    // inset 4 each side, capsule 196 at four. The old
    // switcherWidth/count (188/4 = 47, no gap) pulled
    // the end icons 1.5pt in from the prototype centers
    // (27.5/168.5 vs 26/170), so the left blank read
    // larger than the right -- icons right-shifted
    // (Hui 2026-12-31). Switcher insets 2 each side so
    // 48pt segments land slot centers on the prototype.
    return 48;
}
/// Page symbol names in makePages order (Installed /
/// Browse / Tweaks / Settings). The tabBarItem images are
/// the fallback if a name ever stops resolving.
static NSString *LCUpdaterTabCapsuleSymbolName(NSUInteger index,
                                               BOOL filled) {
    static NSArray<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Updates tab = arrow.down (icon unity,
        // Hui 2026-12-31); others unchanged this batch.
        names = @[ @"arrow.down", @"tray.full",
                   @"puzzlepiece", @"gearshape" ];
    });
    if (index >= names.count) {
        return nil;
    }
    return filled
        ? [names[index] stringByAppendingString:@".fill"]
        : names[index];
}
static UIImage *LCUpdaterTabCapsuleIconImage(
    NSUInteger index, BOOL selected, UIImage *fallback,
    UITraitCollection *traits) {
    (void)traits;
    // v3: capsule icons fixed 16, no Dynamic Type.
    UIImageSymbolConfiguration *config =
        [UIImageSymbolConfiguration
            configurationWithPointSize:16
                                weight:UIImageSymbolWeightSemibold];
    // Filled variants in both states, like the host tab
    // bar's solid glyphs; the thin outline icons read as a
    // different, weaker control next to it. Outline is the
    // fallback where a symbol has no fill variant.
    UIImage *image = [UIImage
        systemImageNamed:LCUpdaterTabCapsuleSymbolName(
                             index, YES)
       withConfiguration:config];
    if (!image) {
        NSString *name =
            LCUpdaterTabCapsuleSymbolName(index, NO);
        image = name ? [UIImage systemImageNamed:name
                               withConfiguration:config]
                     : nil;
    }
    if (!image) {
        image = fallback;
    }
    if (!image) {
        return nil;
    }
    // Unselected icons carry full label color: secondary
    // washed out over colorful content under the glass.
    UIColor *tint = selected
        ? [LCUpdaterAccentColor()
              resolvedColorWithTraitCollection:traits]
        : [LCUpdaterSecondaryTextColor()
              resolvedColorWithTraitCollection:traits];
    return [image imageWithTintColor:tint
                       renderingMode:
                           UIImageRenderingModeAlwaysOriginal];
}
/// Capsule rect in hostView coordinates, derived from
/// center + bounds so the hide animation's slide transform
/// never shifts the measured spot.
static CGRect LCUpdaterTabCapsuleRectInView(UIView *capsule,
                                            UIView *hostView) {
    CGRect rect = CGRectMake(
        capsule.center.x - CGRectGetWidth(capsule.bounds) / 2,
        capsule.center.y - CGRectGetHeight(capsule.bounds) / 2,
        CGRectGetWidth(capsule.bounds),
        CGRectGetHeight(capsule.bounds));
    CGRect converted =
        [capsule.superview convertRect:rect toView:hostView];
    return (isfinite(converted.origin.x) &&
            isfinite(converted.origin.y) &&
            isfinite(converted.size.width) &&
            isfinite(converted.size.height))
        ? converted : CGRectNull;
}

CGFloat LCUpdaterTabCapsuleBottomOffsetInView(UIView *hostView) {
    if (!LCUpdaterRegisteredTabCapsuleViews.count ||
        LCUpdaterPublishedHostBarOverlap < 0) {
        return 0;
    }
    // Same arithmetic as the capsule's own bottom
    // constraint (container layout), no view measurement.
    return (CGFloat)LCUpdaterTabCapsuleBottomOffset(
        LCUpdaterPublishedHostBarOverlap,
        hostView.safeAreaInsets.bottom);
}

/// Diagnostic only: why capsule measurement kept
/// returning inf. Position no longer depends on it.
NSString *LCUpdaterTabCapsuleDiagnosticDescription(
    UIView *hostView) {
    NSMutableString *text = [NSMutableString stringWithFormat:
        @"registered=%lu overlap=%.1f publishedTop=%.1f "
        @"anchor=%@ hostWindow=%@",
        (unsigned long)LCUpdaterRegisteredTabCapsuleViews.count,
        LCUpdaterPublishedHostBarOverlap,
        LCUpdaterPublishedCapsuleTopWindowY,
        LCUpdaterCapsuleAnchorSourceName(
            LCUpdaterCapsuleAnchorSourceForHostView(hostView)),
        hostView.window ? @"yes" : @"no"];
    for (UIView *capsule in
         LCUpdaterRegisteredTabCapsuleViews) {
        [text appendFormat:
            @" [window=%@ same=%@ superview=%@ frame=%@ "
            @"center=%@ bounds=%@ hidden=%d alpha=%.2f]",
            capsule.window ? @"yes" : @"no",
            capsule.window == hostView.window
                ? @"yes" : @"no",
            capsule.superview
                ? NSStringFromClass(capsule.superview.class)
                : @"nil",
            NSStringFromCGRect(capsule.frame),
            NSStringFromCGPoint(capsule.center),
            NSStringFromCGRect(capsule.bounds),
            capsule.hidden, capsule.alpha];
    }
    return text;
}

/// Capsule resting rect in hostView coordinates, or
/// CGRectNull when no registered capsule shares
/// hostView's hierarchy. Center + bounds, so the
/// scroll-hide / detail / batch slide transform (and the
/// hidden flag after it) never shifts the measured spot:
/// this is where the capsule sits when shown, which is
/// what toast and batch-bar placement must clear.
CGRect LCUpdaterTabCapsuleRestingRectInView(UIView *hostView) {
    UIView *capsule =
        LCUpdaterMeasurableTabCapsuleInView(hostView);
    if (!capsule) {
        return CGRectNull;
    }
    return LCUpdaterTabCapsuleRectInView(capsule, hostView);
}

CGFloat LCUpdaterToastBottomConstantForHostView(UIView *hostView) {
    // Fixed Y (Hui 2026-12-26): toast bottom sits exactly
    // 24 above the capsule RESTING top the owning
    // container published in window coordinates, shown /
    // scroll-hidden / detail-faded alike. Batch bar owns
    // the spot 16 higher. Unpublished: interim -188 until
    // first publish snaps it (refresh runs on publish).
    // No capsule registered (modal / dock): -120.
    // Retained across host tab switches: same value, so
    // a visible toast does not move. Stale window/size:
    // unusable, falls back by registration.
    LCUpdaterTabCapsuleAnchorSource source =
        LCUpdaterCapsuleAnchorSourceForHostView(hostView);
    BOOL usable =
        source == LCUpdaterTabCapsuleAnchorSourcePublished ||
        source == LCUpdaterTabCapsuleAnchorSourceRetained;
    BOOL available = usable ||
        (LCUpdaterRegisteredTabCapsuleViews.count > 0 &&
         !LCUpdaterCapsuleAnchorSuppressed);
    CGFloat topInHost = usable
        ? LCUpdaterPublishedCapsuleTopWindowY : NAN;
    if (isfinite(topInHost) && hostView.window &&
        hostView != hostView.window) {
        CGRect hostInWindow =
            [hostView convertRect:hostView.bounds
                           toView:hostView.window];
        if (isfinite(hostInWindow.origin.y)) {
            topInHost -= hostInWindow.origin.y;
        }
    }
    return (CGFloat)LCUpdaterTabCapsuleToastBottomConstant(
        topInHost, CGRectGetHeight(hostView.bounds),
        hostView.safeAreaInsets.bottom,
        available, LCUpdaterTabCapsuleHiddenForBatchBar);
}

/// Batch-bar bottom constant against host.bottomAnchor so
/// the bar's bottom edge lands on the capsule's resting
/// bottom (publishedTop + 40), or NaN when unpublished /
/// host not in a window (caller keeps its fallback).
CGFloat LCUpdaterTabCapsuleBatchBarBottomConstantInView(
    UIView *hostView) {
    LCUpdaterTabCapsuleAnchorSource source =
        LCUpdaterCapsuleAnchorSourceForHostView(hostView);
    if (source != LCUpdaterTabCapsuleAnchorSourcePublished &&
        source != LCUpdaterTabCapsuleAnchorSourceRetained) {
        return NAN;
    }
    CGFloat top = LCUpdaterPublishedCapsuleTopWindowY;
    if (!isfinite(top) || !hostView.window) { return NAN; }
    CGRect hostInWindow =
        [hostView convertRect:hostView.bounds
                       toView:hostView.window];
    if (!isfinite(hostInWindow.origin.y) ||
        !isfinite(hostInWindow.size.height)) {
        return NAN;
    }
    CGFloat hostBottomWindowY =
        hostInWindow.origin.y + hostInWindow.size.height;
    return (top + (CGFloat)LCUpdaterTabCapsuleHeight) -
        hostBottomWindowY;
}

/// Capsule container with an expanded hit area: the
/// visual height is 40, below the 44pt touch floor, so
/// touches up to 4pt outside the bounds still land on the
/// segmented control (clamped into it), keeping the tap
/// feel of the old 44-high capsule. The 12pt gap to the
/// host tab bar absorbs the downward expansion.
@interface LCUpdaterTabCapsuleView : UIView
@property (nonatomic, weak, nullable) UIView *hitTargetView;
@end

@implementation LCUpdaterTabCapsuleView
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        LCUpdaterRegisterTabCapsuleView(self);
    } else {
        // Leaving the window (detach / host rebuild / tab
        // switch pruning): leave the registry so toast /
        // batch anchoring never counts an off-screen
        // capsule. The published top is retained across
        // host tab switches by the container, so a visible
        // toast still does not move; re-entry re-registers
        // here and in viewWillAppear.
        LCUpdaterUnregisterTabCapsuleView(self);
    }
    LCUpdaterRefreshToastBottomConstant();
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    return CGRectContainsPoint(
        CGRectInset(self.bounds, -4, -4), point);
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.hidden || !self.userInteractionEnabled ||
        self.alpha < 0.01 ||
        ![self pointInside:point withEvent:event]) {
        return nil;
    }
    UIView *target = self.hitTargetView;
    if (!target) {
        return [super hitTest:point withEvent:event];
    }
    CGPoint clamped = [self convertPoint:point toView:target];
    CGRect bounds = CGRectInset(target.bounds, 1, 1);
    clamped.x = MIN(MAX(clamped.x, CGRectGetMinX(bounds)),
                    CGRectGetMaxX(bounds));
    clamped.y = MIN(MAX(clamped.y, CGRectGetMinY(bounds)),
                    CGRectGetMaxY(bounds));
    return [target hitTest:clamped withEvent:event] ?: target;
}
@end

#pragma mark - Sources Overlay entry

/// One host tab filtered out by Hide Tweaks, retained so
/// switching back to plain overlay restores it at its
/// original index. uiTab / controller merge across host
/// representations: a host that flips between the [UITab]
/// and viewControllers shapes keeps whichever fields were
/// captured, and restore derives the missing side.
typedef NS_ENUM(NSInteger, LCUpdaterReplacedHostTabKind) {
    LCUpdaterReplacedHostTabKindTweaks = 0,
};

@interface LCUpdaterReplacedHostTab : NSObject
@property (nonatomic, assign) LCUpdaterReplacedHostTabKind kind;
@property (nonatomic, strong, nullable) id uiTab;
@property (nonatomic, strong, nullable) UIViewController *controller;
@property (nonatomic, assign) NSInteger index;
/// Host generation both sides were captured from. A
/// rebuild supplies a new host object; sides captured
/// from different hosts are different generations of the
/// tab and must never merge into one restore pair.
@property (nonatomic, weak, nullable)
    UITabBarController *host;
@end

@implementation LCUpdaterReplacedHostTab
@end

/// Container for the Sources Overlay / dock-fallback entry. The
/// plugin's own tab bar controller is built lazily on first
/// selection, so attaching the overlay does not load the
/// Installed / Browse lists at LiveContainer launch. The
/// child is pinned to
/// this controller's bounds (not its safe area): the host tab bar
/// controller already insets this view / propagates the bottom
/// safe area, and the plugin tab bar then sits above the native
/// one instead of overlapping it.
/// Plain page container for native mode. Only the selected
/// page is a child with its view in the hierarchy; switching
/// removes the old page entirely. A nested UITabBarController
/// with a hidden bar (beta.10-12) kept stale page layers that
/// ghosted on foreground return and segment switch.
@implementation LCUpdaterPageContainerViewController {
    NSArray<UIViewController *> *_pages;
    NSUInteger _selectedIndex;
    NSMapTable<UIViewController *, NSArray<NSLayoutConstraint *> *>
        *_pageConstraints;
    NSMapTable<UIViewController *, NSValue *> *_pageInstalledSizes;
    BOOL _lastInstallWasReturn;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.view.opaque = YES;
    [self installSelectedPage];
}
- (NSArray<UIViewController *> *)viewControllers { return _pages; }
- (void)setViewControllers:(NSArray<UIViewController *> *)pages {
    UIViewController *old = self.selectedViewController;
    if (old) {
        // Replacing pages must not leave the keyboard up over
        // the incoming page (search field first responder in
        // the outgoing page's view tree). Presented sheets
        // live outside old.view and are untouched.
        [old.view endEditing:YES];
        [old willMoveToParentViewController:nil];
        [old.view removeFromSuperview];
        [old removeFromParentViewController];
    }
    _pages = [pages copy];
    if (_selectedIndex >= _pages.count && _selectedIndex != 0) {
        [self willChangeValueForKey:@"selectedIndex"];
        _selectedIndex = 0;
        [self didChangeValueForKey:@"selectedIndex"];
    }
    if (self.isViewLoaded) { [self installSelectedPage]; }
}
- (NSUInteger)selectedIndex { return _selectedIndex; }
- (UIViewController *)selectedViewController {
    return _selectedIndex < _pages.count ? _pages[_selectedIndex] : nil;
}
- (void)setSelectedIndex:(NSUInteger)index {
    if (index >= _pages.count || index == _selectedIndex) {
        if (index == _selectedIndex && self.isViewLoaded &&
            self.selectedViewController.view.superview != self.view) {
            [self installSelectedPage];
        }
        return;
    }
    UIViewController *old = self.selectedViewController;
    [self willChangeValueForKey:@"selectedIndex"];
    _selectedIndex = index;
    [self didChangeValueForKey:@"selectedIndex"];
    if (!self.isViewLoaded) { return; }
    // Instant swap, explicitly without animation: the tap
    // arrives inside the segmented control's own selection
    // animation transaction, and implicit layer animations
    // on the incoming page read as a translucent crossfade
    // over the outgoing one (Hui video 2026-12-26). The
    // host tab bar switches instantly; match it.
    [UIView performWithoutAnimation:^{
        if (old) {
            // Segment switch dismisses the keyboard: the
            // outgoing page (Installed/Browse/Tweaks
            // search) must not keep first responder over
            // the incoming page. Presented sheets live
            // outside old.view and are untouched.
            [old.view endEditing:YES];
            [old willMoveToParentViewController:nil];
            [old.view removeFromSuperview];
            [old removeFromParentViewController];
        }
        [self installSelectedPage];
        // Returning page at the same container size is already
        // laid out; forcing layoutIfNeeded here put the whole
        // incoming page's layout pass inside the switch frame
        // (tab-switch hitch). First installs and size changes
        // still lay out synchronously so nothing flashes at a
        // stale frame; the preset frame below covers the rest.
        if (!_lastInstallWasReturn) {
            [self.view layoutIfNeeded];
        }
    }];
}
- (void)installSelectedPage {
    UIViewController *page = self.selectedViewController;
    if (!page) { return; }
    _lastInstallWasReturn = NO;
    if (page.parentViewController == self &&
        page.view.superview == self.view) {
        _lastInstallWasReturn = YES;
        return;
    }
    if (page.parentViewController &&
        page.parentViewController != self) {
        // Reparenting without the willMove/remove dance leaves
        // the old parent believing it still owns the page.
        [page willMoveToParentViewController:nil];
        [page.view removeFromSuperview];
        [page removeFromParentViewController];
    }
    BOOL addedChild = NO;
    if (page.parentViewController != self) {
        [self addChildViewController:page];
        addedChild = YES;
    }
    page.view.translatesAutoresizingMaskIntoConstraints = NO;
    // Opaque page backing: a clear nav-controller view let
    // the outgoing page / host content bleed through during
    // the switch frame.
    if (!page.view.backgroundColor ||
        page.view.backgroundColor == [UIColor clearColor]) {
        page.view.backgroundColor =
            LCUpdaterPaperColor();
    }
    page.view.opaque = YES;
    // Preset the final frame before entering the hierarchy so
    // the first composited frame is full-size even when the
    // forced layout pass is skipped for a returning page.
    page.view.frame = self.view.bounds;
    [self.view addSubview:page.view];
    if (!_pageConstraints) {
        _pageConstraints = [NSMapTable weakToStrongObjectsMapTable];
        _pageInstalledSizes = [NSMapTable weakToStrongObjectsMapTable];
    }
    NSArray<NSLayoutConstraint *> *constraints =
        [_pageConstraints objectForKey:page];
    if (!constraints) {
        constraints = @[
            [page.view.topAnchor constraintEqualToAnchor:self.view.topAnchor],
            [page.view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
            [page.view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
            [page.view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        ];
        [_pageConstraints setObject:constraints forKey:page];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    CGSize size = self.view.bounds.size;
    NSValue *installedSize = [_pageInstalledSizes objectForKey:page];
    _lastInstallWasReturn = installedSize &&
        CGSizeEqualToSize(installedSize.CGSizeValue, size) &&
        size.width > 0 && size.height > 0;
    [_pageInstalledSizes setObject:[NSValue valueWithCGSize:size]
                            forKey:page];
    // didMove pairs with addChild only: repairing a pruned
    // view of a page that is still our child must not
    // re-fire the containment callback.
    if (addedChild) {
        [page didMoveToParentViewController:self];
    }
}
@end

@interface LCUpdaterNativeTabViewController
    : UIViewController <UINavigationControllerDelegate,
                        LCUpdaterTabCapsuleScrollHandling>
@property (nonatomic, strong, nullable) LCUpdaterPageContainerViewController *pluginTabs;
@property (nonatomic, strong, nullable) UISegmentedControl *pageSwitcher;
/// Floating capsule wrapping pageSwitcher above the host
/// tab bar; bottom offset is driven from
/// viewDidLayoutSubviews off the measured bar overlap.
@property (nonatomic, strong, nullable) UIView *tabCapsuleView;
/// Rounded selected pill behind the switcher; the control's
/// own selected painting is square-cornered on iOS 26.
@property (nonatomic, strong, nullable) UIView *tabCapsulePillView;
@property (nonatomic, assign) NSInteger tabCapsulePillIndex;
/// Per-segment badge counts in makePages order (Installed
/// app updates / Browse none / Tweaks managed updates /
/// Settings self-update), pushed by the manager on its
/// existing badge cadence; no extra polling.
@property (nonatomic, copy, nullable)
    NSArray<NSNumber *> *tabCapsuleBadgeCounts;
@property (nonatomic, strong, nullable)
    NSArray<UILabel *> *tabCapsuleBadgeLabels;
/// Rendered segment images keyed index|selected|style|title
/// so a switch re-renders nothing already seen.
@property (nonatomic, strong, nullable)
    NSMutableDictionary<NSString *, UIImage *>
        *tabCapsuleImageCache;
/// Signature of the last applied segment content, so
/// badge-driven syncs do not re-render segment images.
@property (nonatomic, copy, nullable)
    NSString *tabCapsuleContentSignature;
/// Signature of the last CapsuleCal report logged, so the
/// calibration diagnostic logs unconditionally (early
/// returns and no-change passes included) without
/// spamming the log on every sync/layout pass: only a
/// changed report is written.
@property (nonatomic, copy, nullable)
    NSString *tabCapsuleCalSignature;
@property (nonatomic, assign) CGSize tabCapsuleShadowSize;
@property (nonatomic, strong, nullable)
    NSLayoutConstraint *tabCapsuleBottomConstraint;
/// Segment titles / fallback icons for the capsule;
/// accessibility labels keep the titles.
@property (nonatomic, copy, nullable)
    NSArray<NSString *> *tabCapsuleTitles;
@property (nonatomic, copy, nullable)
    NSArray<UIImage *> *tabCapsuleImages;
@property (nonatomic, assign) NSUInteger initialInternalIndex;
/// Built by makeManagerViewController for the host's
/// official tab API: the host owns this controller, so a
/// language change rebuilds its content in place instead
/// of detaching/replacing it (detaching left the host tab
/// blank), and entering a window embeds pages even if the
/// host never forwards viewWillAppear.
@property (nonatomic, assign) BOOL officialHostTab;
@property (nonatomic, copy, nullable) void (^onFirstAppear)(LCUpdaterNativeTabViewController *controller);
@property (nonatomic, assign) BOOL observingPluginTabs;
/// Capsule visibility inputs / applied state. The capsule
/// hides on a pushed detail page, while the Tweaks batch
/// bar owns its spot, and while the user scrolls up
/// (scroll down / top / page switch brings it back).
@property (nonatomic, assign) BOOL tabCapsuleHiddenForBatchBar;
@property (nonatomic, assign) BOOL tabCapsuleScrollHidden;
@property (nonatomic, assign) BOOL tabCapsuleForcedHidden;
@property (nonatomic, assign) BOOL tabCapsuleCurrentlyHidden;
@property (nonatomic, assign) BOOL tabCapsuleVisibilityApplied;
/// Signed same-direction scroll accumulation feeding the
/// policy decision; reset on reversal / page switch /
/// detail or batch transitions.
@property (nonatomic, assign) double tabCapsuleScrollAccumulation;
/// Selected page index last synced, so badge-driven
/// syncPageSwitcher calls do not reset scroll state;
/// only a real page switch does.
@property (nonatomic, assign) NSInteger tabCapsuleSyncedIndex;
/// Last forwarding scroll view + its contentOffset.y, in
/// plain ivars: the per-scroll callback used to walk the
/// view hierarchy (isDescendantOfView:) and allocate an
/// NSNumber into an NSMapTable on every frame. One active
/// scroller at a time is the real shape (table/collection
/// twins alternate only on layout switch, which resets);
/// a different scroll view re-baselines with delta 0 and
/// re-checks descent once.
@property (nonatomic, weak, nullable) UIScrollView *tabCapsuleLastScrollView;
@property (nonatomic, assign) CGFloat tabCapsuleLastOffsetY;
@property (nonatomic, assign) BOOL tabCapsuleLastScrollViewIsDescendant;
/// FrameTiming diagnostic: display link live only while
/// a root page is user-scrolling (started from the scroll
/// forwarding below, invalidated when the scroll view
/// stops), counting frame intervals so a felt lag with
/// clean CPU metrics can be split into dropped frames
/// vs compositor smoothness. Weak scroll view: pages own
/// their table/collection.
@property (nonatomic, strong, nullable)
    CADisplayLink *frameTimingLink;
@property (nonatomic, weak, nullable)
    UIScrollView *frameTimingScrollView;
@property (nonatomic, assign) NSInteger frameTimingPage;
@property (nonatomic, assign) NSUInteger frameTimingFrames;
@property (nonatomic, assign) NSUInteger frameTimingSlow16;
@property (nonatomic, assign) NSUInteger frameTimingSlow33;
@property (nonatomic, assign) double frameTimingMaxMs;
@property (nonatomic, assign) double frameTimingLastTimestamp;
@property (nonatomic, assign) CGFloat frameTimingLastOffsetY;
/// Last forceRedraw time: WillEnterForeground and
/// DidBecomeActive both fire on one return from
/// background; the second is a duplicate whole-tree pass.
@property (nonatomic, assign) NSTimeInterval lastForceRedrawAt;
- (void)syncPageSwitcher;
- (void)observePluginTabs;
- (void)updateTabCapsuleVisibilityAnimated:(BOOL)animated;
- (void)applyTabCapsuleSegmentContent;
- (void)layoutTabCapsuleBadgesAnimated:(BOOL)animated;
- (void)calibrateTabCapsuleIconCenters;
- (void)resetTabCapsuleScrollState;
@end

@implementation LCUpdaterNativeTabViewController
- (void)viewDidLoad {
    [super viewDidLoad];
    if ([self isKindOfClass:[UITableViewController class]]) {
        LCUpdaterApplyPrototypeTableStyle(
            ((UITableViewController *)self).tableView);
    }
    LCUpdaterInstallHitchWatchdog();
    _tabCapsuleSyncedIndex = -1;
    _tabCapsulePillIndex = -1;
    self.view.backgroundColor = LCUpdaterPaperColor();
    self.view.opaque = YES;
    // Returning from background can leave stale layers from
    // the previous page ghosting over transparent regions.
    [[NSNotificationCenter defaultCenter]
        addObserver:self selector:@selector(forceRedraw)
               name:UIApplicationWillEnterForegroundNotification
             object:nil];
    [[NSNotificationCenter defaultCenter]
        addObserver:self selector:@selector(forceRedraw)
               name:UIApplicationDidBecomeActiveNotification
             object:nil];
    [[NSNotificationCenter defaultCenter]
        addObserver:self
           selector:@selector(batchBarVisibilityDidChange:)
               name:LCUpdaterTweaksBatchBarVisibilityDidChangeNotification
             object:nil];
    // Warm the tweak-conflict descriptor cache off-main:
    // the first enable toggle otherwise pays the cold
    // all-folders disk scan + per-item source lookup
    // synchronously on the tap. Empty candidates = scan
    // and cache only, no conflicts computed.
    dispatch_async(dispatch_get_global_queue(
            QOS_CLASS_UTILITY, 0), ^{
        (void)LCUpdaterConflictsForEnablingItems(@[]);
    });
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    // DisplayLink retains its target; never let the
    // diagnostic link keep a disappearing container alive.
    [_frameTimingLink invalidate];
    _frameTimingLink = nil;
    _frameTimingScrollView = nil;
    // Host tab switch: retain the published top and do
    // NOT refresh — a visible toast must not move, and
    // returning republishes the same value (Hui video
    // 2026-12-26: clear-on-disappear dropped it to the
    // fallback, then high on return). Only dismissal,
    // removal, or a modal context change clears.
    BOOL modalContext = self.presentedViewController &&
        !self.presentedViewController.isBeingDismissed;
    if (LCUpdaterTabCapsuleShouldClearOnDisappear(
            self.isBeingDismissed, self.isMovingFromParentViewController,
            modalContext)) {
        LCUpdaterClearCapsuleTop(
            self, modalContext ? @"modal"
                  : self.isBeingDismissed ? @"dismiss"
                                          : @"remove");
        LCUpdaterRefreshToastBottomConstant();
    } else {
        LCUpdaterRetainCapsuleTop(self);
    }
}
- (void)dealloc {
    LCUpdaterClearCapsuleTop(self, @"dealloc");
    if (LCUpdaterTabCapsuleScrollHandler == self) {
        LCUpdaterRegisterTabCapsuleScrollHandler(nil);
    }
    LCUpdaterUnregisterTabCapsuleView(_tabCapsuleView);
    [_frameTimingLink invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (_observingPluginTabs) {
        [_pluginTabs removeObserver:self
                         forKeyPath:@"selectedIndex"
                            context:LCUpdaterPluginTabsKVOContext];
    }
}
- (void)forceRedraw {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - _lastForceRedrawAt < 0.5) {
        return;
    }
    _lastForceRedrawAt = now;
    LCUpdaterForceRedrawView(self.view);
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    // Official tab only: a SwiftUI host can put the view in
    // a window without forwarding viewWillAppear, which
    // left the tab blank (pages embed on first appear).
    if (_officialHostTab && self.view.window &&
        !_pluginTabs && _onFirstAppear) {
        void (^block)(LCUpdaterNativeTabViewController *) =
            _onFirstAppear;
        _onFirstAppear = nil;
        block(self);
    }
    if (!_pluginTabs) { return; }
    // Floating host tab bar overlays content; safe area alone
    // does not always cover it (Settings rows slid under the
    // bar in beta.11 videos). Measure the bar once and drive
    // both bottom consumers from it, single writer: the
    // capsule rests one gap above the bar top, and the page
    // container's bottom additional safe area clears the
    // capsule plus the bar so the last row stays reachable.
    // The inset stays constant while the capsule is faded
    // out (detail push / batch bar): shrinking it mid-push
    // would relayout the incoming page under the transition.
    CGFloat overlap =
        LCUpdaterTabBarOverlapInView(self.view, _pluginTabs.view);
    UIViewController *selectedPage =
        _pluginTabs.selectedViewController;
    BOOL modalOver = (self.presentedViewController &&
        !self.presentedViewController.isBeingDismissed) ||
        (selectedPage.presentedViewController &&
         !selectedPage.presentedViewController
              .isBeingDismissed);
    // Publish only from the visible container: a hidden /
    // off-window / modal-covered sibling still lays out
    // (rebuild, rotation under a sheet) and its overlap
    // (modal bar, stale geometry) overwrote the on-screen
    // container's published value that toast/batch use.
    if (self.view.window && !self.view.hidden &&
        self.view.alpha > 0.01 && !modalOver &&
        LCUpdaterCapsulePublisherVisible(self)) {
        LCUpdaterPublishedHostBarOverlap = overlap;
    }
    CGFloat safeBottom = self.view.safeAreaInsets.bottom;
    CGFloat extra = (CGFloat)LCUpdaterTabCapsuleContentExtraInset(
        overlap, safeBottom);
    if (fabs(_pluginTabs.additionalSafeAreaInsets.bottom - extra) > 0.5) {
        UIEdgeInsets insets = _pluginTabs.additionalSafeAreaInsets;
        insets.bottom = extra;
        _pluginTabs.additionalSafeAreaInsets = insets;
    }
    if (_tabCapsuleBottomConstraint) {
        CGFloat constant =
            -(CGFloat)LCUpdaterTabCapsuleBottomOffset(overlap,
                                                      safeBottom);
        if (fabs(_tabCapsuleBottomConstraint.constant - constant) > 0.5) {
            _tabCapsuleBottomConstraint.constant = constant;
        }
    }
    if (_tabCapsuleView && self.view.window) {
        // In-window only: a detached container kept for
        // reuse still lays out (frame writes on close /
        // rebuild), and re-registering there resurrects an
        // off-screen capsule in the registry after
        // detach/didMoveToWindow unregistered it.
        LCUpdaterRegisterTabCapsuleView(_tabCapsuleView);
    }
    // Publish the capsule resting top in window
    // coordinates from THIS container's own geometry:
    // bottom constraint constant (negative offset from
    // container bottom) + capsule height gives the top
    // in container coordinates; converting a point of
    // self.view (not the capsule view, whose conversion
    // returned inf on device) yields window Y. Only
    // while in a window and visible, so a hidden sibling
    // container never overwrites the on-screen publish.
    // Scroll-hide transform/hidden do not enter: resting
    // spot. A toast shown before first publish snaps
    // from interim -188 via the refresh below.
    // A modal over the container (sheet from the selected
    // page, or presented by the container itself) clears
    // the anchor on disappear; a layout pass under the
    // sheet (rotation / resize) must not republish and
    // re-anchor modal toasts to the covered capsule.
    if (_tabCapsuleView && _tabCapsuleBottomConstraint &&
        self.view.window && !self.view.hidden &&
        self.view.alpha > 0.01 && !modalOver &&
        LCUpdaterCapsulePublisherVisible(self)) {
        CGFloat topInContainer =
            CGRectGetHeight(self.view.bounds) +
            _tabCapsuleBottomConstraint.constant -
            (CGFloat)LCUpdaterTabCapsuleHeight;
        CGPoint topInWindow = [self.view
            convertPoint:CGPointMake(0, topInContainer)
                  toView:nil];
        CGRect containerInWindow =
            [self.view convertRect:self.view.bounds
                            toView:nil];
        CGRect capsuleFrame = CGRectMake(
            _tabCapsuleView.center.x -
                CGRectGetWidth(_tabCapsuleView.bounds) / 2,
            _tabCapsuleView.center.y -
                CGRectGetHeight(_tabCapsuleView.bounds) / 2,
            CGRectGetWidth(_tabCapsuleView.bounds),
            CGRectGetHeight(_tabCapsuleView.bounds));
        LCUpdaterPublishCapsuleTopWindowY(
            self, topInWindow.y, overlap,
            containerInWindow, capsuleFrame,
            self.view.window);
    }
    LCUpdaterRefreshToastBottomConstant();
    // Shadow path follows the capsule size (rotation) so
    // scrolling content under the blur does not force an
    // offscreen shadow render every frame. Rebuilt only on
    // size change; layout passes are frequent.
    if (_tabCapsuleView &&
        CGRectGetWidth(_tabCapsuleView.bounds) > 0 &&
        !CGSizeEqualToSize(_tabCapsuleView.bounds.size,
                           _tabCapsuleShadowSize)) {
        _tabCapsuleShadowSize = _tabCapsuleView.bounds.size;
        UIBezierPath *path = [UIBezierPath
            bezierPathWithRoundedRect:_tabCapsuleView.bounds
                         cornerRadius:CGRectGetHeight(
                             _tabCapsuleView.bounds) / 2];
        _tabCapsuleView.layer.shadowPath = path.CGPath;
        // Pill geometry depends on the laid-out switcher
        // width (narrow-screen clamp). Only on size change:
        // layout passes during a page switch must not snap
        // the pill mid-slide. Segment widths re-apply from
        // the same actual width so pill/segment/badge
        // stay in one caliber after rotation/clamp.
        [self applyTabCapsuleSegmentWidths];
        [self layoutTabCapsulePillAnimated:NO];
        [self layoutTabCapsuleBadgesAnimated:NO];
        [self calibrateTabCapsuleIconCenters];
    }
}
- (void)traitCollectionDidChange:
    (UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    // Border is a CGColor snapshot and segment icons carry
    // baked tints; refresh both when the appearance flips.
    // The pill view's dynamic background color follows on
    // its own, and the switcher paints nothing.
    if (_tabCapsuleView && previousTraitCollection &&
        [self.traitCollection
            hasDifferentColorAppearanceComparedToTraitCollection:
                previousTraitCollection]) {
        _tabCapsuleView.layer.borderColor =
            LCUpdaterTabCapsuleBorderColor().CGColor;
        [self applyTabCapsuleSegmentContent];
    }
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    LCUpdaterInstallSecondaryPageHeader(self);
    if (!_pluginTabs && _onFirstAppear) {
        void (^block)(LCUpdaterNativeTabViewController *) = _onFirstAppear;
        _onFirstAppear = nil;
        block(self);
    }
    // Re-entry lands with the capsule shown, whatever the
    // scroll state was when the overlay was left.
    [self resetTabCapsuleScrollState];
    [self syncPageSwitcher];
    // The visible container owns scroll-hide input; a
    // sibling container (dock vs overlay) may have
    // registered while this one was away. Same for the
    // capsule view itself: registration at creation left
    // the last-built sibling registered, so toast / batch
    // placement measured a capsule that was not the one
    // on screen (or none in this hierarchy, dropping the
    // toast onto the visible capsule).
    if (_tabCapsuleView) {
        LCUpdaterRegisterTabCapsuleScrollHandler(self);
        LCUpdaterRegisterTabCapsuleView(_tabCapsuleView);
        LCUpdaterSetTabCapsuleHiddenForBatchBar(
            _tabCapsuleHiddenForBatchBar);
        LCUpdaterRefreshToastBottomConstant();
    }
    [self updateTabCapsuleVisibilityAnimated:NO];
}
- (void)batchBarVisibilityDidChange:(NSNotification *)note {
    _tabCapsuleHiddenForBatchBar =
        [note.userInfo[@"visible"] boolValue];
    LCUpdaterSetTabCapsuleHiddenForBatchBar(
        _tabCapsuleHiddenForBatchBar);
    [self updateTabCapsuleVisibilityAnimated:YES];
    // A toast already on screen raises past the batch
    // bar's top / settles back with the capsule.
    LCUpdaterRefreshToastBottomConstant();
}
/// Show the capsule and forget scroll accumulation. Page
/// switch, re-entry, and detail/batch transitions land
/// here so the capsule never stays scroll-hidden over a
/// page the user just arrived at.
- (void)resetTabCapsuleScrollState {
    _tabCapsuleScrollAccumulation = 0;
    _tabCapsuleLastScrollView = nil;
    _tabCapsuleLastScrollViewIsDescendant = NO;
    if (_tabCapsuleScrollHidden) {
        _tabCapsuleScrollHidden = NO;
        LCUpdaterSetTabCapsuleScrollHidden(NO);
    }
}
/// Fade + slide the capsule out while a detail page is
/// pushed, the Tweaks batch bar owns its spot, or the
/// user scrolls up; restore it at the root / on scroll
/// down. Depth reads the selected page only: a background
/// page pushing programmatically must not hide the
/// capsule over the page being read; switching to that
/// page re-evaluates via syncPageSwitcher. Entering or
/// leaving a forced hide (detail / batch) resets the
/// scroll state, so returning always shows the capsule.
/// The content inset never changes with visibility, so
/// hiding causes no layout jump.
- (void)updateTabCapsuleVisibilityAnimated:(BOOL)animated {
    if (!_tabCapsuleView || !_pluginTabs) {
        return;
    }
    UIViewController *page = _pluginTabs.selectedViewController;
    NSUInteger depth =
        [page isKindOfClass:[UINavigationController class]]
            ? [(UINavigationController *)page viewControllers].count
            : 1;
    BOOL forcedHide = LCUpdaterTabCapsuleShouldHide(
        depth, _tabCapsuleHiddenForBatchBar);
    if (_tabCapsuleVisibilityApplied &&
        forcedHide != _tabCapsuleForcedHidden) {
        [self resetTabCapsuleScrollState];
    }
    _tabCapsuleForcedHidden = forcedHide;
    BOOL hide = forcedHide || _tabCapsuleScrollHidden;
    if (_tabCapsuleVisibilityApplied &&
        hide == _tabCapsuleCurrentlyHidden) {
        return;
    }
    BOOL scrollDriven = hide && _tabCapsuleScrollHidden &&
        !forcedHide;
    _tabCapsuleVisibilityApplied = YES;
    _tabCapsuleCurrentlyHidden = hide;
    // Hidden capsule intercepts nothing and leaves the
    // accessibility tree; showing re-enables both at
    // animation start, at its resting spot.
    _tabCapsuleView.userInteractionEnabled = !hide;
    _tabCapsuleView.accessibilityElementsHidden = hide;
    // Scroll-hide slides fully away (+64 clears the host
    // bar); detail/batch keep the shorter fade-slide.
    // Reduce Motion: alpha-only, no slide (snap any
    // in-flight translation back before fading).
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    CGAffineTransform transform = hide && !reduceMotion
        ? CGAffineTransformMakeTranslation(
              0, scrollDriven ? 64 : 16)
        : CGAffineTransformIdentity;
    if (reduceMotion) {
        // Kill any in-flight slide so BeginFromCurrentState
        // cannot keep animating the translation back.
        [_tabCapsuleView.layer removeAllAnimations];
        _tabCapsuleView.transform = CGAffineTransformIdentity;
    }
    if (!animated) {
        _tabCapsuleView.alpha = hide ? 0 : 1;
        _tabCapsuleView.transform = transform;
        _tabCapsuleView.hidden = hide;
        return;
    }
    if (!hide) {
        _tabCapsuleView.hidden = NO;
    }
    [UIView animateWithDuration:UIAccessibilityIsReduceMotionEnabled() ? 0 : (scrollDriven || !hide ? 0.3 : 0.25)
                          delay:0
                        options:UIViewAnimationOptionCurveEaseOut |
                                UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self->_tabCapsuleView.alpha = hide ? 0 : 1;
        self->_tabCapsuleView.transform = transform;
    } completion:^(BOOL finished) {
        if (finished && hide &&
            self->_tabCapsuleCurrentlyHidden) {
            self->_tabCapsuleView.hidden = YES;
        }
    }];
}
#pragma mark - Capsule scroll-hide
/// One scrollViewDidScroll forwarded from a root page
/// (Installed / Browse / Tweaks / Settings). Delta comes
/// from the per-scroll-view baseline, refreshed on every
/// callback so programmatic offset jumps (reload, inset,
/// rotation) never read as a user scroll on the next
/// event. Only scroll views inside this container drive
/// the capsule: modal-manager pages forward through the
/// same registry and are ignored here, as are the hidden
/// list/grid twin and detail/batch forced hides
/// (transitions reset scroll state on the way back).
/// Start the FrameTiming link if not already running.
/// Common modes: the default mode does not fire while
/// scroll tracking owns the run loop. The link retains
/// the container until frameTimingTick: sees the scroll
/// stop and invalidates it, so it cannot leak past the
/// scroll (a vanished scroll view also ends it).
- (void)frameTimingStartIfNeededForScrollView:
    (UIScrollView *)scrollView {
    if (_frameTimingLink) {
        // Same scroll continuing (or a twin taking over
        // mid-fling): keep counting, follow the live view
        // and its page, so the end-of-scroll log does not
        // attribute the frames to the previous page.
        _frameTimingScrollView = scrollView;
        _frameTimingPage = _tabCapsuleSyncedIndex;
        return;
    }
    _frameTimingScrollView = scrollView;
    _frameTimingPage = _tabCapsuleSyncedIndex;
    _frameTimingFrames = 0;
    _frameTimingSlow16 = 0;
    _frameTimingSlow33 = 0;
    _frameTimingMaxMs = 0;
    _frameTimingLastTimestamp = 0;
    _frameTimingLastOffsetY = scrollView.contentOffset.y;
    CADisplayLink *link = [CADisplayLink
        displayLinkWithTarget:self
                     selector:@selector(frameTimingTick:)];
    [link addToRunLoop:NSRunLoop.mainRunLoop
               forMode:NSRunLoopCommonModes];
    _frameTimingLink = link;
}
- (void)frameTimingTick:(CADisplayLink *)link {
    UIScrollView *scrollView = _frameTimingScrollView;
    BOOL scrolling = scrollView &&
        (scrollView.isDragging || scrollView.isDecelerating ||
         scrollView.isTracking);
    if (!scrolling) {
        // Scroll end (drag released without deceleration,
        // deceleration finished, or page gone): log once
        // and go idle. Short/no-move scrolls stay silent.
        [link invalidate];
        if (_frameTimingLink == link) {
            _frameTimingLink = nil;
        }
        _frameTimingScrollView = nil;
        if (_frameTimingFrames >= 10) {
            LCLogDebug(
                @"FrameTiming page=%ld frames=%lu slow16=%lu "
                @"slow33=%lu max=%.1fms",
                (long)_frameTimingPage,
                (unsigned long)_frameTimingFrames,
                (unsigned long)_frameTimingSlow16,
                (unsigned long)_frameTimingSlow33,
                _frameTimingMaxMs);
        }
        return;
    }
    // Only intervals where the offset actually moved
    // count: a finger held still mid-drag needs no new
    // frames and would dilute the slow counts.
    CGFloat offsetY = scrollView.contentOffset.y;
    if (fabs(offsetY - _frameTimingLastOffsetY) < 0.01) {
        _frameTimingLastTimestamp = link.timestamp;
        return;
    }
    _frameTimingLastOffsetY = offsetY;
    if (_frameTimingLastTimestamp > 0) {
        double ms =
            (link.timestamp - _frameTimingLastTimestamp) * 1000.0;
        _frameTimingFrames++;
        if (ms > 16.7) { _frameTimingSlow16++; }
        if (ms > 33.3) { _frameTimingSlow33++; }
        if (ms > _frameTimingMaxMs) { _frameTimingMaxMs = ms; }
    }
    _frameTimingLastTimestamp = link.timestamp;
}
- (void)tabCapsuleScrollViewDidScroll:(UIScrollView *)scrollView {
    if (!_tabCapsuleView) {
        return;
    }
    BOOL sameScroller = scrollView == _tabCapsuleLastScrollView;
    if (!sameScroller) {
        _tabCapsuleLastScrollView = scrollView;
        _tabCapsuleLastScrollViewIsDescendant =
            [scrollView isDescendantOfView:self.view];
        _tabCapsuleLastOffsetY = scrollView.contentOffset.y;
    }
    if (!_tabCapsuleLastScrollViewIsDescendant) {
        return;
    }
    CGFloat delta = sameScroller
        ? scrollView.contentOffset.y - _tabCapsuleLastOffsetY
        : 0;
    _tabCapsuleLastOffsetY = scrollView.contentOffset.y;
    // FrameTiming starts on real user scroll even when
    // the capsule is forced hidden (detail/batch): the
    // lag being measured is the list's, not the capsule's.
    if (!scrollView.hidden && scrollView.window &&
        (scrollView.isDragging || scrollView.isDecelerating ||
         scrollView.isTracking)) {
        [self frameTimingStartIfNeededForScrollView:scrollView];
    }
    if (_tabCapsuleForcedHidden || scrollView.hidden ||
        !scrollView.window) {
        return;
    }
    UIEdgeInsets inset = scrollView.adjustedContentInset;
    CGFloat offsetFromTop =
        scrollView.contentOffset.y + inset.top;
    CGFloat viewportHeight =
        CGRectGetHeight(scrollView.bounds) - inset.top - inset.bottom;
    BOOL scrollable =
        scrollView.contentSize.height > viewportHeight + 1;
    CGFloat maxOffset = scrollView.contentSize.height +
        inset.bottom - CGRectGetHeight(scrollView.bounds);
    BOOL beyondBottom =
        scrollView.contentOffset.y > maxOffset + 1;
    // Programmatic offset changes (layout, inset, rotation,
    // keyboard, scroll-to-top animation) never hide; the
    // top / short-content show rules still apply so the
    // capsule cannot strand hidden at the top.
    BOOL userScrolling = scrollView.isDragging ||
        scrollView.isDecelerating || scrollView.isTracking;
    if (!userScrolling && scrollable && offsetFromTop > 8) {
        return;
    }
    double accumulation = _tabCapsuleScrollAccumulation;
    LCUpdaterTabCapsuleScrollAction action =
        LCUpdaterTabCapsuleScrollDecision(
            _tabCapsuleScrollHidden, delta, offsetFromTop,
            scrollable, beyondBottom, &accumulation);
    _tabCapsuleScrollAccumulation = accumulation;
    if (action == LCUpdaterTabCapsuleScrollActionNone) {
        return;
    }
    _tabCapsuleScrollHidden =
        action == LCUpdaterTabCapsuleScrollActionHide;
    LCLogDebug(@"Tab capsule scroll-%@ (page %ld)",
                 _tabCapsuleScrollHidden ? @"hide" : @"show",
                 (long)_tabCapsuleSyncedIndex);
    LCUpdaterSetTabCapsuleScrollHidden(_tabCapsuleScrollHidden);
    [self updateTabCapsuleVisibilityAnimated:YES];
}
/// Apply segment content: content-sized segments, the
/// selected one icon+label composite in accent, the rest
/// icon-only in label color. The capsule never resizes, so
/// this only runs on selection / language / appearance
/// change, never per scroll frame.
/// Frame the pill over the selected segment. Widths are
/// explicit (see LCUpdaterTabCapsuleSegmentWidth), so the
/// frame is exact at every position; the pill insets 2pt
/// inside its segment, radius half its height.
- (void)layoutTabCapsulePillAnimated:(BOOL)animated {
    if (!_tabCapsulePillView || !_pageSwitcher) {
        return;
    }
    NSUInteger count =
        (NSUInteger)MAX(_pageSwitcher.numberOfSegments, 0);
    NSInteger selected = _pageSwitcher.selectedSegmentIndex;
    if (count == 0 || selected < 0 ||
        selected >= (NSInteger)count) {
        _tabCapsulePillView.hidden = YES;
        return;
    }
    CGFloat switcherWidth =
        CGRectGetWidth(_pageSwitcher.bounds);
    if (switcherWidth < 1) {
        switcherWidth =
            (CGFloat)LCUpdaterTabCapsuleWidth(count) - 4;
    }
    // Slot left in material coords: inset 4, pitch 48.
    CGFloat x = 4;
    for (NSUInteger i = 0; i < (NSUInteger)selected; i++) {
        x += LCUpdaterTabCapsuleSegmentWidth(
            i, selected, count, switcherWidth);
    }
    // Selected pill 40x36 centered in its 44 slot
    // (44 read as a wide ellipse on device,
    // Hui 2026-12-31): pill inset 6 from the capsule
    // edge at both ends, symmetric.
    CGFloat pillWidth = 40;
    CGRect frame = CGRectMake(
        x + (44 - pillWidth) / 2, 4, pillWidth,
        (CGFloat)LCUpdaterTabCapsuleHeight - 8);
    _tabCapsulePillView.hidden = NO;
    BOOL indexChanged = _tabCapsulePillIndex != selected;
    _tabCapsulePillIndex = selected;
    if (animated && indexChanged &&
        !UIAccessibilityIsReduceMotionEnabled() &&
        !CGRectIsEmpty(_tabCapsulePillView.frame)) {
        [UIView animateWithDuration:0.28
                              delay:0
             usingSpringWithDamping:0.85
              initialSpringVelocity:0
                            options:UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction
                         animations:^{
                             self->_tabCapsulePillView.frame =
                                 frame;
                         }
                         completion:nil];
    } else {
        _tabCapsulePillView.frame = frame;
    }
}
/// Frame per-segment red badges at the icon's top-right,
/// like the host tab bar. Overlay labels (not baked into
/// segment images) so counts update without re-rendering
/// and the pill slide carries them via the same spring.
- (void)layoutTabCapsuleBadgesAnimated:(BOOL)animated {
    if (!_pageSwitcher || !_tabCapsuleBadgeLabels.count) {
        return;
    }
    NSUInteger count =
        (NSUInteger)MAX(_pageSwitcher.numberOfSegments, 0);
    NSInteger selected = _pageSwitcher.selectedSegmentIndex;
    CGFloat switcherWidth =
        CGRectGetWidth(_pageSwitcher.bounds);
    if (switcherWidth < 1) {
        switcherWidth =
            (CGFloat)LCUpdaterTabCapsuleWidth(count) - 4;
    }
    CGFloat x = 4;
    for (NSUInteger i = 0; i < count &&
         i < _tabCapsuleBadgeLabels.count; i++) {
        CGFloat width = LCUpdaterTabCapsuleSegmentWidth(
            i, selected, count, switcherWidth);
        UILabel *badge = _tabCapsuleBadgeLabels[i];
        NSUInteger n = i < _tabCapsuleBadgeCounts.count
            ? _tabCapsuleBadgeCounts[i].unsignedIntegerValue
            : 0;
        BOOL badgeHidden = n == 0;
        if (badge.hidden != badgeHidden) {
            badge.hidden = badgeHidden;
        }
        if (n > 0) {
            NSString *badgeText = n > 99 ? @"99+"
                : [NSString stringWithFormat:@"%lu",
                      (unsigned long)n];
            BOOL textChanged =
                ![badge.text isEqualToString:badgeText];
            if (textChanged) {
                badge.text = badgeText;
                [badge sizeToFit];
            }
            CGFloat bw = MAX([badgeText
                sizeWithAttributes:@{NSFontAttributeName :
                    badge.font}].width + 8, 16);
            CGFloat bh = 16;
            // Pure-icon capsule: icon at slot center
            // (slot 44 at inset 4, pitch 48). Prototype
            // badge inside the span (top 4, right 8);
            // clamp in material coords (switcher inset
            // 2 each side) so the corner radius never
            // clips it.
            CGFloat iconCenterX = x + 22;
            CGFloat materialWidth = switcherWidth + 4;
            CGFloat bx = MIN(iconCenterX + 4,
                materialWidth - bw - 4);
            CGRect frame = CGRectMake(
                MAX(bx, 4), 4, bw, bh);
            if (badge.layer.cornerRadius != bh / 2) {
                badge.layer.cornerRadius = bh / 2;
            }
            if (animated &&
                !UIAccessibilityIsReduceMotionEnabled() &&
                !CGRectIsEmpty(badge.frame) &&
                !CGRectEqualToRect(badge.frame, frame)) {
                [UIView animateWithDuration:0.28
                    delay:0
                    usingSpringWithDamping:0.85
                    initialSpringVelocity:0
                    options:
                        UIViewAnimationOptionBeginFromCurrentState |
                        UIViewAnimationOptionAllowUserInteraction
                    animations:^{ badge.frame = frame; }
                    completion:nil];
            } else if (!CGRectEqualToRect(badge.frame, frame)) {
                badge.frame = frame;
            }
        }
        x += width;
    }
}
/// Segment widths from the switcher's ACTUAL laid-out
/// width (pill/badge geometry uses the same), falling
/// back to the nominal capsule width before first
/// layout. Applying nominal widths while the capsule
/// is clamped narrow (leading/trailing >= 16) made the
/// control compress segments proportionally while the
/// pill framed nominal-width slots — pill and segment
/// drifted apart. Guarded writes: safe from layout.
- (void)applyTabCapsuleSegmentWidths {
    if (!_pageSwitcher) {
        return;
    }
    NSUInteger count =
        (NSUInteger)MAX(_pageSwitcher.numberOfSegments, 0);
    if (count == 0) {
        return;
    }
    CGFloat switcherWidth =
        CGRectGetWidth(_pageSwitcher.bounds);
    if (switcherWidth < 1) {
        switcherWidth =
            (CGFloat)LCUpdaterTabCapsuleWidth(count) - 4;
    }
    NSInteger selected = _pageSwitcher.selectedSegmentIndex;
    _pageSwitcher.apportionsSegmentWidthsByContent = NO;
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat width = LCUpdaterTabCapsuleSegmentWidth(
            i, selected, count, switcherWidth);
        if (fabs([_pageSwitcher widthForSegmentAtIndex:(NSInteger)i] -
                 width) > 0.5) {
            [_pageSwitcher setWidth:width
                forSegmentAtIndex:(NSInteger)i];
        }
    }
}
/// Runtime icon-center calibration. Constants say segment
/// centers land on the prototype (26 + 48i in capsule
/// coords), but on device the icons sat 1-2pt right
/// (Hui 2026-12-31) -- UISegmentedControl's internal
/// layout (segment frames / image placement inside the
/// segment) is not the nominal geometry. Measure the
/// actual icon image frames in capsule coords and pull
/// each segment's content back onto the prototype center
/// with contentPositionAdjustment. Guarded: only writes
/// on a real delta, capped, so layout passes cannot
/// oscillate. Falls back to the measured -1.5 group
/// shift if the private segment hierarchy is not
/// recognizable. Every pass logs a CapsuleCal report --
/// early returns and no-change passes included, since a
/// silent pass is indistinguishable from calibration
/// never running (Hui log 2026-12-31: no CapsuleCal line
/// at all) -- deduped by report signature so repeated
/// sync/layout passes with identical frames stay quiet.
- (void)logTabCapsuleCalReport:(NSString *)report {
    if ([report isEqualToString:_tabCapsuleCalSignature]) {
        return;
    }
    _tabCapsuleCalSignature = report;
    LCLogInfo(@"%@", report);
}
- (void)calibrateTabCapsuleIconCenters {
    if (!_pageSwitcher || !_tabCapsuleView ||
        CGRectGetWidth(_tabCapsuleView.bounds) < 1) {
        [self logTabCapsuleCalReport:[NSString
            stringWithFormat:
                @"CapsuleCal early-return reason=%@ "
                @"capsule=%@ switcher=%@ changed=0",
                !_pageSwitcher ? @"no-switcher"
                : !_tabCapsuleView ? @"no-capsule"
                                   : @"capsule-width<1",
                _tabCapsuleView
                    ? NSStringFromCGRect(
                          _tabCapsuleView.frame)
                    : @"nil",
                _pageSwitcher
                    ? NSStringFromCGRect(
                          _pageSwitcher.frame)
                    : @"nil"]];
        return;
    }
    NSUInteger count =
        (NSUInteger)MAX(_pageSwitcher.numberOfSegments, 0);
    if (count == 0) {
        [self logTabCapsuleCalReport:[NSString
            stringWithFormat:
                @"CapsuleCal early-return reason=no-segments "
                @"capsule=%@ switcher=%@ changed=0",
                NSStringFromCGRect(_tabCapsuleView.frame),
                NSStringFromCGRect(_pageSwitcher.frame)]];
        return;
    }
    [_pageSwitcher layoutIfNeeded];
    NSMutableArray<UIView *> *segments =
        [NSMutableArray array];
    for (UIView *sub in _pageSwitcher.subviews) {
        CGRect f = sub.frame;
        if (!sub.hidden && CGRectGetHeight(f) >= 20 &&
            CGRectGetWidth(f) >= 20 &&
            CGRectGetWidth(f) <= 80) {
            [segments addObject:sub];
        }
    }
    [segments sortUsingComparator:
        ^NSComparisonResult(UIView *a, UIView *b) {
            CGFloat ax = CGRectGetMinX(a.frame);
            CGFloat bx = CGRectGetMinX(b.frame);
            return ax < bx ? NSOrderedAscending
                   : ax > bx ? NSOrderedDescending
                             : NSOrderedSame;
        }];
    BOOL recognized = segments.count == count;
    NSMutableString *report = [NSMutableString stringWithFormat:
        @"CapsuleCal capsule=%@ switcher=%@ switcherTx=%.2f "
        @"recognized=%d segments=%lu",
        NSStringFromCGRect(_tabCapsuleView.frame),
        NSStringFromCGRect(_pageSwitcher.frame),
        _pageSwitcher.transform.tx, recognized,
        (unsigned long)segments.count];
    BOOL changed = NO;
    CGFloat deltaSum = 0;
    for (NSUInteger i = 0; i < count; i++) {
        CGFloat desired = 26 + 48 * (CGFloat)i;
        CGFloat delta = 1.5; // measured group shift fallback
        if (recognized) {
            UIView *segment = segments[i];
            // The first UIImageView found can be the
            // zero-width separator (Hui log 2026-12-31:
            // iconFrame={{48,0},{0,36}} in all four
            // segments, fake centers 50/99/148/197).
            // Only a real icon counts: positive size and
            // its frame inside the segment.
            UIImageView *icon = nil;
            NSMutableArray<UIView *> *stack =
                [NSMutableArray arrayWithObject:segment];
            while (stack.count) {
                UIView *v = stack.lastObject;
                [stack removeLastObject];
                if (v != segment &&
                    [v isKindOfClass:[UIImageView class]] &&
                    ((UIImageView *)v).image &&
                    CGRectGetWidth(v.frame) > 0 &&
                    CGRectGetWidth(v.frame) < 40 &&
                    CGRectGetHeight(v.frame) > 0 &&
                    v.superview) {
                    CGRect inSegment = [segment
                        convertRect:v.frame
                           fromView:v.superview];
                    CGRect segBox = CGRectMake(
                        0, 0,
                        CGRectGetWidth(segment.frame),
                        CGRectGetHeight(segment.frame));
                    if (CGRectContainsRect(
                            CGRectInset(segBox, -1, -1),
                            inSegment)) {
                        icon = (UIImageView *)v;
                        break;
                    }
                }
                [stack addObjectsFromArray:v.subviews];
            }
            // Convert via superview + frame/center, never
            // bounds: the private segment/icon views carry
            // a non-zero bounds origin, so convertRect:
            // bounds double-counted it (Hui log 2026-12-31:
            // seg x=2/51/100/149 correct, but centers
            // 50/99/148/197, delta 24-27 > cap, no
            // calibration ever applied).
            CGRect segInCapsule = [_tabCapsuleView
                convertRect:segment.frame
                   fromView:segment.superview];
            // Calibration baseline is the segment
            // midpoint: on device segments sit at
            // x=2/51/100/149 w48 (pitch 49, not 48), so
            // midpoints 26/75/124/173 vs prototype
            // 26/74/122/170. A validated icon center
            // refines it; an unvalidated one must not.
            CGFloat segMid = CGRectGetMidX(segInCapsule);
            CGFloat center = segMid;
            if (icon && icon.superview) {
                center = [_tabCapsuleView
                    convertPoint:icon.center
                        fromView:icon.superview].x;
            }
            delta = center - desired;
            [report appendFormat:
                @" [%lu seg=%@ segMid=%.2f center=%.2f "
                @"desired=%.0f delta=%.2f icon=%d "
                @"iconFrame=%@ iconBounds=%@]",
                (unsigned long)i,
                NSStringFromCGRect(segInCapsule), segMid,
                center, desired, delta, icon != nil,
                icon ? NSStringFromCGRect(icon.frame)
                     : @"nil",
                icon ? NSStringFromCGRect(icon.bounds)
                     : @"nil"];
        } else {
            [report appendFormat:
                @" [%lu center=unknown desired=%.0f "
                @"delta=%.2f-fallback]",
                (unsigned long)i, desired, delta];
        }
        // contentPositionAdjustment left the public
        // UISegmentedControl interface in the current
        // SDK (CI 1242); call it dynamically where the
        // runtime still has it, else shift the whole
        // switcher by the average delta (transform on
        // the switcher only -- pill/badges are capsule
        // siblings and stay on prototype coords).
        SEL getSel = NSSelectorFromString(
            @"contentPositionAdjustmentForSegmentAtIndex:"
            @"barMetrics:");
        SEL setSel = NSSelectorFromString(
            @"setContentPositionAdjustment:"
            @"forSegmentAtIndex:barMetrics:");
        if ([_pageSwitcher respondsToSelector:getSel] &&
            [_pageSwitcher respondsToSelector:setSel]) {
            UIOffset cur = ((UIOffset (*)(id, SEL, NSInteger,
                                          UIBarMetrics))
                                objc_msgSend)(
                _pageSwitcher, getSel, (NSInteger)i,
                UIBarMetricsDefault);
            // Unrecognized hierarchy: apply the measured
            // fallback once, never accumulate per sync.
            if (!recognized &&
                fabs(cur.horizontal) > 0.25) {
                delta = 0;
            }
            if (fabs(delta) > 0.25 && fabs(delta) < 6) {
                ((void (*)(id, SEL, UIOffset, NSInteger,
                           UIBarMetrics))objc_msgSend)(
                    _pageSwitcher, setSel,
                    UIOffsetMake(cur.horizontal - delta, 0),
                    (NSInteger)i, UIBarMetricsDefault);
                changed = YES;
            }
        } else {
            deltaSum += delta;
            if (i == count - 1) {
                CGFloat avg = deltaSum / (CGFloat)count;
                CGFloat tx =
                    _pageSwitcher.transform.tx;
                if (fabs(avg) > 0.25 && fabs(avg) < 6 &&
                    (recognized || fabs(tx) < 0.25)) {
                    _pageSwitcher.transform =
                        CGAffineTransformMakeTranslation(
                            tx - avg, 0);
                    changed = YES;
                }
            }
        }
    }
    [report appendFormat:@" changed=%d", changed];
    [self logTabCapsuleCalReport:report];
}
- (void)applyTabCapsuleSegmentContent {
    if (!_pageSwitcher) {
        return;
    }
    NSInteger selected = _pageSwitcher.selectedSegmentIndex;
    // Badge syncs call this every few seconds; re-rendering
    // the icon/composite images and resetting them forced a
    // segmented relayout each time (periodic hitch). Only
    // real changes (selection, titles, appearance) apply.
    NSString *signature = [NSString stringWithFormat:
        @"%ld|%ld|%@|%@", (long)selected,
        (long)self.traitCollection.userInterfaceStyle,
        [_tabCapsuleTitles componentsJoinedByString:@"\n"],
        [_tabCapsuleBadgeCounts componentsJoinedByString:@","]];
    if ([signature isEqualToString:
             _tabCapsuleContentSignature]) {
        return;
    }
    _tabCapsuleContentSignature = signature;
    // Selection change: segment widths, images, pill and
    // badges move in ONE spring. Applying widths/images
    // instantly while the pill sprang behind them left the
    // label at its destination with the pill (and the
    // control's own image crossfade) trailing — two labels
    // read as superimposed mid-switch (Hui video
    // 2026-12-26). Badge/title-only syncs stay instant.
    BOOL selectionChanged = _tabCapsulePillIndex >= 0 &&
        _tabCapsulePillIndex != selected;
    void (^apply)(void) = ^{
    [self applyTabCapsuleSegmentWidths];
    for (NSInteger i = 0;
         i < (NSInteger)self->_pageSwitcher.numberOfSegments; i++) {
        NSUInteger index = (NSUInteger)i;
        NSString *title = index < self->_tabCapsuleTitles.count
            ? self->_tabCapsuleTitles[index] : @"";
        UIImage *fallback = index < self->_tabCapsuleImages.count
            ? self->_tabCapsuleImages[index] : nil;
        if (!self->_tabCapsuleImageCache) {
            self->_tabCapsuleImageCache =
                [NSMutableDictionary dictionary];
        }
        NSString *cacheKey = [NSString stringWithFormat:
            @"%lu|%d|%ld|%@", (unsigned long)index,
            i == selected,
            (long)self.traitCollection.userInterfaceStyle,
            title];
        UIImage *image = self->_tabCapsuleImageCache[cacheKey];
        if (!image) {
            // v3 pure-icon segments; title rides the
            // accessibility label only.
            image = LCUpdaterTabCapsuleIconImage(
                index, i == selected, fallback,
                self.traitCollection);
            if (image) {
                self->_tabCapsuleImageCache[cacheKey] = image;
            }
        }
        if (image) {
            NSUInteger badgeN =
                index < self->_tabCapsuleBadgeCounts.count
                    ? self->_tabCapsuleBadgeCounts[index]
                          .unsignedIntegerValue
                    : 0;
            image.accessibilityLabel = badgeN > 0
                ? [NSString stringWithFormat:@"%@, %lu",
                      title, (unsigned long)badgeN]
                : title;
            [self->_pageSwitcher setImage:image forSegmentAtIndex:i];
        } else {
            [self->_pageSwitcher setTitle:title forSegmentAtIndex:i];
        }
    }
    [self layoutTabCapsulePillAnimated:NO];
    [self layoutTabCapsuleBadgesAnimated:NO];
    [self->_pageSwitcher layoutIfNeeded];
    [self calibrateTabCapsuleIconCenters];
    };
    if (selectionChanged &&
        !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.28
                              delay:0
             usingSpringWithDamping:0.85
              initialSpringVelocity:0
                            options:UIViewAnimationOptionBeginFromCurrentState |
                                    UIViewAnimationOptionAllowUserInteraction
                         animations:apply
                         completion:nil];
    } else {
        [UIView performWithoutAnimation:apply];
    }
}
- (void)navigationController:
            (UINavigationController *)navigationController
      willShowViewController:(__unused UIViewController *)viewController
                    animated:(BOOL)animated {
    if (navigationController ==
        _pluginTabs.selectedViewController) {
        [self updateTabCapsuleVisibilityAnimated:animated];
    }
}
- (void)navigationController:
            (UINavigationController *)navigationController
       didShowViewController:(__unused UIViewController *)viewController
                    animated:(__unused BOOL)animated {
    // Settles interactive pop cancel: willShow fired for
    // the root, then the gesture cancelled back to detail.
    if (navigationController ==
        _pluginTabs.selectedViewController) {
        [self updateTabCapsuleVisibilityAnimated:YES];
    }
}
- (void)syncPageSwitcher {
    if (!_pageSwitcher || !_pluginTabs) {
        return;
    }
    NSUInteger index = _pluginTabs.selectedIndex;
    if (index < (NSUInteger)_pageSwitcher.numberOfSegments &&
        _pageSwitcher.selectedSegmentIndex != (NSInteger)index) {
        _pageSwitcher.selectedSegmentIndex = (NSInteger)index;
    }
    // A real page switch shows the capsule. Badge-driven
    // syncs (same index) leave scroll state alone so the
    // capsule does not pop back mid-scroll.
    BOOL pageSwitched =
        _tabCapsuleSyncedIndex != (NSInteger)index;
    _tabCapsuleSyncedIndex = (NSInteger)index;
    if (pageSwitched) {
        [self resetTabCapsuleScrollState];
    }
    // Segment titles stay plain: a count in the title
    // ("Installed (1)") reads oddly and truncates at narrow
    // widths. The total already badges the host tab (native
    // Update tab / Sources tab in overlay); per-page counts
    // stay on the tabBarItems for the modal manager.
    NSArray<UIViewController *> *pages = _pluginTabs.viewControllers;
    for (NSUInteger i = 0; i < pages.count &&
         i < (NSUInteger)_pageSwitcher.numberOfSegments; i++) {
        UIViewController *page = pages[i];
        if ([page isKindOfClass:[UINavigationController class]]) {
            page = [(UINavigationController *)page viewControllers].firstObject ?: page;
        }
        NSString *title = page.tabBarItem.title ?: @"";
        // Keep the stored titles current (language switch);
        // segment content reapplies below.
        if (i < _tabCapsuleTitles.count &&
            ![_tabCapsuleTitles[i] isEqualToString:title]) {
            NSMutableArray<NSString *> *titles =
                [_tabCapsuleTitles mutableCopy];
            titles[i] = title;
            _tabCapsuleTitles = titles;
            if (i < _tabCapsuleImages.count) {
                _tabCapsuleImages[i].accessibilityLabel = title;
            }
        }
    }
    // Page switch lands instantly, so the capsule state for
    // the incoming page's stack depth applies instantly too
    // (no fade floating over a pushed detail page).
    [self updateTabCapsuleVisibilityAnimated:NO];
    // Page switch only moves the selection: the capsule
    // keeps its size and the selected segment gains the
    // icon+label composite.
    [self applyTabCapsuleSegmentContent];
}
- (void)pageSwitcherChanged:(UISegmentedControl *)sender {
    LCUpdaterHitchBreadcrumb = [NSString stringWithFormat:
        @"tab switch to %ld",
        (long)sender.selectedSegmentIndex];
    if (!_pluginTabs ||
        sender.selectedSegmentIndex < 0 ||
        (NSUInteger)sender.selectedSegmentIndex >=
            _pluginTabs.viewControllers.count) {
        return;
    }
    // Preserve each page's navigation stack across switches.
    // The page container removes the old page's view outright,
    // so nothing stale can ghost over the incoming page.
    _pluginTabs.selectedIndex = (NSUInteger)sender.selectedSegmentIndex;
    [self syncPageSwitcher];
}
static void *LCUpdaterPluginTabsKVOContext =
    &LCUpdaterPluginTabsKVOContext;
- (void)observePluginTabs {
    if (_observingPluginTabs || !_pluginTabs) {
        return;
    }
    [_pluginTabs addObserver:self forKeyPath:@"selectedIndex"
                     options:NSKeyValueObservingOptionNew
                     context:LCUpdaterPluginTabsKVOContext];
    _observingPluginTabs = YES;
}
- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary *)change
                       context:(void *)context {
    if (context == LCUpdaterPluginTabsKVOContext) {
        [self syncPageSwitcher];
    } else {
        [super observeValueForKeyPath:keyPath ofObject:object
                               change:change context:context];
    }
}
@end

@interface LCUpdaterUI () <UIGestureRecognizerDelegate>
@property (nonatomic, strong) NSTimer *visibilityTimer;
@property (nonatomic, assign) NSTimeInterval lastOverlayFullSync;
@property (nonatomic, assign) NSUInteger badgeCount;
@property (nonatomic, assign) BOOL badgeRefreshPending;
@property (nonatomic, strong, nullable) NSTimer *badgePollTimer;
@property (nonatomic, assign) NSUInteger preHandoffBadgeCount;
@property (nonatomic, assign) NSTimeInterval badgePollDeadline;
@property (nonatomic, assign) BOOL badgePollInFlight;
@property (nonatomic, assign) NSUInteger badgePollGeneration;
@property (nonatomic, copy, nullable) NSString *badgePollTargetBundleIdentifier;
@property (nonatomic, copy, nullable) NSString *badgePollTargetVersion;
@property (nonatomic, copy, nullable) NSString *badgePollTargetBuildVersion;
@property (nonatomic, assign) NSUInteger badgePollPresentForcedGeneration;
@property (nonatomic, assign) BOOL aliasSnapshotRefreshInFlight;
@property (nonatomic, assign) BOOL aliasSnapshotRefreshPending;
@property (nonatomic, strong, nullable) LCUpdaterNativeTabViewController *nativeTabContainer;
@property (nonatomic, weak, nullable) UITabBarController *hostTabBarController;
@property (nonatomic, weak, nullable) UITabBarController *modalTabController;
@property (nonatomic, assign) BOOL nativeSyncInProgress;
@property (nonatomic, assign) BOOL nativePreparedForSelection;
@property (nonatomic, assign) BOOL hasEnteredPluginOnce;
// Suppress depth for our own tab-list installs: the swizzled
// setters must not re-filter a list we are installing
// ourselves (Hide Tweaks restore / reconcile).
@property (nonatomic, assign) NSUInteger nativeTabSuppressReaddDepth;
@property (nonatomic, assign) NSTimeInterval lastNativeTabDiagLog;
@property (nonatomic, copy, nullable) NSString *lastNativeTabDiagSignature;
@property (nonatomic, assign) NSTimeInterval lastNativeTabEarlyExitLog;
@property (nonatomic, assign) NSTimeInterval lastNativeTabViewScanTime;
@property (nonatomic, assign) NSTimeInterval lastNativeTabRerankTime;
@property (nonatomic, assign) NSTimeInterval lastHideTweaksLog;
@property (nonatomic, assign) BOOL lastDiscoveryWasNil;
@property (nonatomic, assign) NSTimeInterval lastNativeDiscoveryTime;
@property (nonatomic, weak, nullable) UITabBarController *lastDiscoveredHost;
@property (nonatomic, strong, nullable) NSHashTable<UITabBarController *> *nativeViewScanCandidates;
// Docked tab-accessory fallback: when no Sources page can
// be found (secondary LiveContainer) or discovery fails
// while the Sources tab itself is selected, a docked Update
// button above the host tab bar toggles the plugin embedded
// over the host page. Single-container invariant: the
// container lives in exactly one of {Sources overlay,
// embedded overlay, nowhere}.
@property (nonatomic, strong, nullable) LCUpdaterDockButton *dockButton;
@property (nonatomic, strong, nullable) UILabel *dockLabel;
@property (nonatomic, strong, nullable) UILabel *dockBadge;
@property (nonatomic, assign) BOOL embeddedOpen;
@property (nonatomic, weak, nullable) UIViewController *embeddedRootViewController;
@property (nonatomic, weak, nullable) UITabBarController *embeddedHostTabBarController;
@property (nonatomic, weak, nullable) UITabBarItem *embeddedHostSelectedItem;
@property (nonatomic, copy, nullable) NSString *embeddedHostSelectedTitle;
@property (nonatomic, weak, nullable) UIViewController *embeddedHostSelectedController;
@property (nonatomic, assign) NSTimeInterval lastDockDiagLog;
@property (nonatomic, copy, nullable) NSString *lastDockDiagReason;
// Hide Tweaks: the filtered-out host Tweaks tab/controller
// is retained so switching back to plain overlay restores
// it at its old index.
@property (nonatomic, strong, nullable)
    NSMutableArray<LCUpdaterReplacedHostTab *> *replacedHostTabs;
// Last non-Sources host UITab seen selected, so close /
// install handoff can land back on it.
@property (nonatomic, weak, nullable) id lastHostUITab;
// Sources Overlay: no tab injection. The plugin container
// is a child of the host's own Sources page controller,
// covering it; the host keeps owning tab selection.
@property (nonatomic, assign) BOOL sourcesOverlayAttached;
@property (nonatomic, weak, nullable)
    UIViewController *sourcesOverlayHostController;
@property (nonatomic, assign) BOOL sourcesOverlayFallbackActive;
@property (nonatomic, assign) NSTimeInterval sourcesOverlayMissingSince;
@property (nonatomic, assign) NSTimeInterval lastSourcesOverlayDiagLog;
@property (nonatomic, copy, nullable) NSString *lastSourcesOverlayDiagSignature;
@property (nonatomic, assign) NSUInteger lastBadgeTotal;
// Saved host Sources chrome, restored verbatim on detach.
@property (nonatomic, weak, nullable)
    UIViewController *sourcesOverlayNavItemOwner;
@property (nonatomic, strong, nullable)
    NSArray<UIBarButtonItem *> *savedSourcesLeftItems;
@property (nonatomic, strong, nullable)
    NSArray<UIBarButtonItem *> *savedSourcesRightItems;
@property (nonatomic, strong, nullable)
    UISearchController *savedSourcesSearchController;
@property (nonatomic, assign) BOOL savedSourcesHidesBackButton;
@property (nonatomic, weak, nullable)
    UINavigationController *sourcesOverlayNavController;
@property (nonatomic, assign) BOOL savedSourcesNavBarHidden;
@property (nonatomic, assign) BOOL sourcesOverlayNavBarHiddenByUs;
// Saved badge state of the native Sources tab item / UITab.
@property (nonatomic, weak, nullable) UITabBarItem *sourcesBadgeItem;
@property (nonatomic, copy, nullable) NSString *savedSourcesBadgeValue;
@property (nonatomic, weak, nullable) id sourcesBadgeTab;
@property (nonatomic, copy, nullable) NSString *savedSourcesTabBadgeValue;
@property (nonatomic, assign) BOOL sourcesBadgeApplied;
/// Badge string we last applied. Retained across a clear
/// that could not locate the current item/tab (host
/// mid-rebuild), so a later clear can recognize — and
/// remove — our badge propagated onto rebuilt objects.
@property (nonatomic, copy, nullable)
    NSString *sourcesBadgeAppliedValue;
// Badge-only overlay for the official host tab (new LC
// has no badge API): a red label pinned over the Update
// tab item's frame in the host window.
@property (nonatomic, strong, nullable) UILabel *hostTabBadge;
@property (nonatomic, assign) NSTimeInterval lastHostBadgeSync;
/// Every live container handed to the host's official tab
/// builder (weak: the host owns them). The builder may be
/// called again on a host rebuild; language rebuild and
/// close/install identity checks must recognize any of
/// them, not only the latest _nativeTabContainer.
@property (nonatomic, strong, nullable)
    NSHashTable<LCUpdaterNativeTabViewController *>
        *officialTabContainers;
@property (nonatomic, assign)
    BOOL officialLanguageRebuildPending;
/// Cached tab-bar button for the badge overlay: the timer
/// tick reuses it and only rescans the tab bar subtree
/// when it stops validating (host rebuild / reorder).
@property (nonatomic, weak, nullable) UIView *hostTabBadgeButton;
@property (nonatomic, weak, nullable)
    UITabBar *hostTabBadgeButtonTabBar;
@property (nonatomic, assign) NSUInteger hostTabBadgeButtonIndex;
@property (nonatomic, assign) NSUInteger hostTabBadgeButtonCount;
/// Official setBadge:forTab: path state: last value sent
/// (nil = cleared) so badge ticks do not re-send the same
/// value into a SwiftUI host rebuild.
@property (nonatomic, copy, nullable)
    NSString *officialBadgeAppliedValue;
@property (nonatomic, assign) BOOL officialBadgeApplied;
/// Last overlay scan that found no usable button set:
/// the derived slot frame (title-label anchor / control
/// cluster / equal-width) serves for a few seconds
/// instead of rescanning the subtree every tick, and
/// only while the tab bar frame it was derived from is
/// unchanged (rotation / capsule resize rescans).
@property (nonatomic, assign)
    NSTimeInterval hostTabBadgeScanFailedAt;
@property (nonatomic, assign) CGRect hostTabBadgeCachedFrame;
@property (nonatomic, assign)
    CGRect hostTabBadgeCachedBarFrame;
- (LCUpdaterNativeTabViewController *)makeNativeTabContainer;
- (void)syncNativeTab;
- (void)syncNativeDock;
- (void)syncSourcesOverlay;
- (void)detachSourcesOverlay;
- (void)clearSourcesOverlayBadge;
- (void)applySourcesOverlayBadge;
- (void)syncHostTabBadge;
- (NSUInteger)sourcesOverlayIndexForHost:(UITabBarController * _Nullable)host;
- (NSInteger)sourcesOverlaySelectedIndexForHost:(UITabBarController * _Nullable)host;
- (BOOL)selectHostTabAwayFromSources;
- (BOOL)officialHostTabBadgeSupported;
- (BOOL)applyOfficialHostTabBadgeIfSupported;
- (LCUpdaterNativeTabViewController * _Nullable)
    nativeContainerForController:
        (UIViewController * _Nullable)controller;
- (void)rebuildOfficialTabContainersForLanguageChange;
- (BOOL)selectHostTabAwayFromOfficialTab;
- (NSUInteger)officialTabIndexForHost:
    (UITabBarController * _Nullable)host
    count:(NSUInteger * _Nullable)countOut
    method:(NSString * _Nullable * _Nullable)methodOut;
- (void)embedPluginTabsInNativeContainer:
    (LCUpdaterNativeTabViewController *)container;
- (void)prepareManagerForDisplay:(UIViewController *)tabs;
- (void)resetNativeContainerToInstalledForEntry;
- (UITabBarController * _Nullable)findNativeHostTabBarController;
- (BOOL)isSourcesHostController:(UIViewController *)controller;
- (NSString *)nativeTabDiagTitle:(NSString * _Nullable)title;
- (void)restoreSourcesOverlayChrome;
- (void)restoreSourcesOverlayNavBar;
- (void)closeEmbeddedNativeTab;
- (void)openEmbeddedNativeTabInRoot:(UIViewController *)root;
- (BOOL)isStructurallyValidNativeHost:(UITabBarController *)tabs;
- (BOOL)isOwnNativeTabCandidate:(UITabBarController *)tabs;
- (void)addNativeHostCandidate:(UITabBarController *)tabs
                          into:(NSMutableArray<UITabBarController *> *)out;
- (void)collectNativeHostCandidatesInView:(UIView *)view
                                     into:(NSMutableArray<UITabBarController *> *)out
                                    depth:(NSUInteger)depth
                                   budget:(NSUInteger *)budget;
- (NSUInteger)nativeTabCandidateDepth:(UITabBarController *)tabs;
// Dynamic UITab (iOS 18+) helpers; nil/NO when unavailable.
- (NSArray * _Nullable)nativeTabsOfHost:(UITabBarController *)host;
- (BOOL)applyNativeTabs:(NSArray *)tabs
                forHost:(UITabBarController *)host
               animated:(BOOL)animated;
- (id _Nullable)selectedNativeTabOfHost:(UITabBarController *)host;
- (void)setSelectedNativeTab:(id _Nullable)tab
                     forHost:(UITabBarController *)host;
- (NSString * _Nullable)nativeTabTitleOfTab:(id _Nullable)tab;
- (UIViewController * _Nullable)controllerOfNativeTab:(id _Nullable)tab;
- (NSString * _Nullable)canonicalNativeHostTitle:(NSString * _Nullable)title;
- (NSUInteger)sourcesIndexInNativeTabs:(NSArray * _Nullable)tabs;
- (NSUInteger)tweaksIndexInNativeTabs:(NSArray * _Nullable)tabs;
- (BOOL)isTweaksNativeTabTitle:(NSString * _Nullable)title;
- (BOOL)isTweaksHostController:(UIViewController * _Nullable)controller;
- (NSUInteger)sourcesIndexInControllers:(NSArray<UIViewController *> * _Nullable)controllers;
- (NSUInteger)tweaksIndexInControllers:(NSArray<UIViewController *> * _Nullable)controllers;
- (NSUInteger)knownTopLevelHostTabCountForControllers:(NSArray<UIViewController *> *)controllers items:(NSArray<UITabBarItem *> * _Nullable)items;
- (LCUpdaterReplacedHostTab * _Nullable)replacedHostTabOfKind:(LCUpdaterReplacedHostTabKind)kind;
- (void)cacheReplacedHostTabOfKind:(LCUpdaterReplacedHostTabKind)kind uiTab:(id _Nullable)uiTab controller:(UIViewController * _Nullable)controller index:(NSUInteger)index host:(UITabBarController * _Nullable)host;
- (void)pruneReplacedHostTabsPresentInNativeTabs:(NSArray * _Nullable)tabs;
- (void)pruneReplacedHostTabsPresentInControllers:(NSArray<UIViewController *> * _Nullable)controllers;
@end


@implementation LCUpdaterUI

+ (instancetype)sharedUI {
    static LCUpdaterUI *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterUI alloc] init];
        // Hide Tweaks cold flash: arm the flag + setter swizzle
        // at singleton creation — the earliest point that can
        // read the entry preference safely — instead of waiting
        // for the first overlay sync tick, by which time the
        // host may already have installed (and painted) its
        // Tweaks tab. syncNativeTab remains the reconciler for
        // mode changes and selection-guard installation.
        if (LCUpdaterSourcesOverlayHideTweaksEnabled()) {
            atomic_store_explicit(&LCUpdaterHideTweaksActiveFlag,
                                  YES, memory_order_relaxed);
            LCUpdaterInstallNativeTabSwizzle();
        }
        // 1.5.1: refresh the entry badge when a plugin update
        // check finishes (the singleton never deallocates, so no
        // removal is needed).
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(selfUpdateDidChange)
                                                     name:LCUpdaterSelfUpdateDidChangeNotification
                                                   object:nil];
        // 1.5.21 (Issue #26): recount the badge when tweak update
        // results change (background check, manual check, install).
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(selfUpdateDidChange)
                                                     name:LCUpdaterTweakUpdatesDidChangeNotification
                                                   object:nil];
        // After an install handoff the user returns from
        // LiveContainer's install flow: force a badge refresh then,
        // bypassing the 120s/60min background throttles.
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(applicationDidBecomeActive)
                                                     name:UIApplicationDidBecomeActiveNotification
                                                   object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:instance
            selector:@selector(applicationWillEnterForeground)
                name:UIApplicationWillEnterForegroundNotification
              object:nil];
        // Scene lifecycle fires before the app-level foreground
        // notification; re-attach the overlay at scene level too
        // so a host rebuild while backgrounded is picked up at
        // the earliest foreground stage.
        [[NSNotificationCenter defaultCenter] addObserver:instance
            selector:@selector(applicationWillEnterForeground)
                name:UISceneWillEnterForegroundNotification
              object:nil];
        // A recorded release alias (#32) changes snapshot
        // classification: refresh badge + snapshot at once so
        // the detail stops showing "Update available" for the
        // release just installed, instead of waiting for an
        // unrelated refresh.
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(installedReleaseAliasDidChange)
                                                     name:LCUpdaterInstalledReleaseAliasDidChangeNotification
                                                   object:nil];
        // Every published snapshot broadcasts (Service layer);
        // the badge follows the broadcast so publish paths
        // with no UI completion (config restore, stale
        // rebuild, single-source merge) cannot leave it on
        // the pre-publish count.
        [[NSNotificationCenter defaultCenter] addObserver:instance
                                                 selector:@selector(snapshotDidRefresh:)
                                                     name:LCUpdaterSnapshotDidRefreshNotification
                                                   object:nil];
    });
    return instance;
}

- (void)selfUpdateDidChange {
    [self updateBadgeLabel];
}

- (void)snapshotDidRefresh:(NSNotification *)note {
    // Only the currently published snapshot drives the
    // badge. publishSnapshot is the sole broadcaster and
    // already skips superseded publishes; this identity
    // check is the belt to that braces.
    if (![note.object isKindOfClass:[LCUpdaterSnapshot class]] ||
        note.object != [LCUpdaterService sharedService].latestSnapshot) {
        return;
    }
    LCUpdaterSnapshot *snapshot = note.object;
    // Progressive publishes mostly add apps without changing
    // the update count; the badge/overlay sync is pure churn
    // then (tweak/plugin badge changes have their own
    // notifications).
    if (snapshot.updateCount == _badgeCount) {
        return;
    }
    // A publish landing mid-scroll must not run badge label +
    // page-switcher + overlay-visibility work inside the
    // scroll frame; stash and retry once scrolling settles.
    UIScrollView *scrolling =
        _nativeTabContainer.frameTimingScrollView;
    if (scrolling && (scrolling.isDragging ||
                      scrolling.isDecelerating ||
                      scrolling.isTracking)) {
        [self scheduleDeferredBadgeUpdate];
        return;
    }
    [self updateBadgeWithSnapshot:snapshot];
}
- (void)scheduleDeferredBadgeUpdate {
    static BOOL scheduled;
    if (scheduled) {
        return;
    }
    scheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        scheduled = NO;
        LCUpdaterUI *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // Re-read the published snapshot: only the latest
        // count ever paints, however many publishes queued.
        LCUpdaterSnapshot *latest =
            [LCUpdaterService sharedService].latestSnapshot;
        if (!latest || latest.updateCount == strongSelf->_badgeCount) {
            return;
        }
        UIScrollView *scrolling =
            strongSelf->_nativeTabContainer.frameTimingScrollView;
        if (scrolling && (scrolling.isDragging ||
                          scrolling.isDecelerating ||
                          scrolling.isTracking)) {
            [strongSelf scheduleDeferredBadgeUpdate];
            return;
        }
        [strongSelf updateBadgeWithSnapshot:latest];
    });
}

/// Alias recorded/cleared on the download-manager queue:
/// reclassify from caches (installed rescan, no network) and
/// broadcast, coalescing bursts into one trailing refresh.
- (void)installedReleaseAliasDidChange {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installedReleaseAliasDidChange];
        });
        return;
    }
    if (_aliasSnapshotRefreshInFlight) {
        _aliasSnapshotRefreshPending = YES;
        return;
    }
    _aliasSnapshotRefreshInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterService sharedService]
        refreshCacheOnlyWithCompletion:
            ^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterUI *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        strongSelf->_aliasSnapshotRefreshInFlight = NO;
        [strongSelf updateBadgeWithSnapshot:snapshot];
        if (strongSelf->_aliasSnapshotRefreshPending) {
            strongSelf->_aliasSnapshotRefreshPending = NO;
            [strongSelf installedReleaseAliasDidChange];
        }
    }];
}

- (void)noteInstallHandoffForBundleIdentifier:(NSString *)bundleIdentifier
                                targetVersion:(NSString *)targetVersion
                           targetBuildVersion:(NSString *)targetBuildVersion {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self noteInstallHandoffForBundleIdentifier:bundleIdentifier
                                         targetVersion:targetVersion
                                    targetBuildVersion:targetBuildVersion];
        });
        return;
    }
    // LiveContainer's install flow owns the host UI now.
    // Embedded overlay likewise closes so the host install UI
    // is what the user sees (dock returns on the next tick).
    [self closeEmbeddedNativeTab];
    if (_sourcesOverlayAttached) {
        // Overlay stays attached under the Sources page, but
        // selection moves off Sources so the host install UI
        // is what the user sees.
        [self selectHostTabAwayFromSources];
    }
    // Archived-IPAs carry the archive version string "8.0.60 (123)";
    // split it back into version + build for the landed check.
    if (!targetBuildVersion.length && [targetVersion hasSuffix:@")"]) {
        NSRange open = [targetVersion rangeOfString:@" (" options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location > 0) {
            NSString *build = [targetVersion substringWithRange:
                NSMakeRange(open.location + 2,
                            targetVersion.length - open.location - 3)];
            if (build.length) {
                targetBuildVersion = build;
                targetVersion = [targetVersion substringToIndex:open.location];
            }
        }
    }
    // Returning from LiveContainer's in-process install flow does not
    // reliably fire DidBecomeActive (confirmed on device), so poll:
    // cache-only rescans every 4s for up to ~3min until the installed
    // version matches the target, or the update count changes.
    _badgePollGeneration++;
    _badgeRefreshPending = YES;
    _badgePollTargetBundleIdentifier = bundleIdentifier.length ? bundleIdentifier : nil;
    _badgePollTargetVersion = targetVersion.length ? targetVersion : nil;
    _badgePollTargetBuildVersion = targetBuildVersion.length ? targetBuildVersion : nil;
    _preHandoffBadgeCount = _badgeCount;
    _badgePollDeadline = [NSDate timeIntervalSinceReferenceDate] + 180.0;
    [self stopBadgePollTimer];
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:4.0 repeats:YES block:^(__unused NSTimer *t) {
        [weakSelf badgePollTick];
    }];
    timer.tolerance = 0.5;
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSDefaultRunLoopMode];
    _badgePollTimer = timer;
}

- (void)stopBadgePollTimer {
    [_badgePollTimer invalidate];
    _badgePollTimer = nil;
    // _badgePollInFlight is NOT cleared here: it tracks a
    // cache refresh that is still outstanding, and clearing
    // it on a handoff restart let a second refresh run
    // concurrently with the superseded one. The outstanding
    // completion clears it (badgePollTick), generation
    // match or not; the poll deadline bounds the wait if a
    // completion never lands.
}

/// Ends the poll: bumps the generation so any tick completion still in
/// flight is ignored instead of acting on a superseded handoff.
- (void)finishBadgePoll {
    _badgePollGeneration++;
    _badgeRefreshPending = NO;
    _badgePollTargetBundleIdentifier = nil;
    _badgePollTargetVersion = nil;
    _badgePollTargetBuildVersion = nil;
    [self stopBadgePollTimer];
}

- (BOOL)badgePollTargetLandedInSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (!_badgePollTargetBundleIdentifier.length ||
        !_badgePollTargetVersion.length) {
        return NO;
    }
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        if ([app.bundleIdentifier caseInsensitiveCompare:
                _badgePollTargetBundleIdentifier] == NSOrderedSame) {
            return LCUpdaterVersionMatchesInstalled(_badgePollTargetVersion,
                                                    _badgePollTargetBuildVersion,
                                                    app.version,
                                                    app.buildVersion);
        }
    }
    return NO;
}

- (void)badgePollTick {
    if (!_badgeRefreshPending) {
        [self stopBadgePollTimer];
        return;
    }
    if ([NSDate timeIntervalSinceReferenceDate] > _badgePollDeadline) {
        // One final (full) refresh before stopping, so an install that
        // landed just past the deadline still clears the badge.
        [self finishBadgePoll];
        [self refreshBadgeAfterInstall];
        return;
    }
    if (_badgePollInFlight) {
        return;
    }
    _badgePollInFlight = YES;
    NSUInteger generation = _badgePollGeneration;
    __weak typeof(self) weakSelf = self;
    // Cache-only refresh: installed apps are rescanned, source data
    // comes from cache/previous snapshot — no network per tick,
    // whatever the TTL (0 included) or previous source errors.
    [[LCUpdaterService sharedService] refreshCacheOnlyWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterUI *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        // Exactly one refresh can be outstanding (the tick
        // gate), so this completion always owns the flag —
        // clear it even when superseded, or the new
        // handoff's poll would stall behind a dead flag.
        strongSelf->_badgePollInFlight = NO;
        if (generation != strongSelf->_badgePollGeneration ||
            !strongSelf->_badgeRefreshPending) {
            return; // superseded handoff; do not touch its state
        }
        [strongSelf updateBadgeWithSnapshot:snapshot];
        BOOL landed =
            [strongSelf badgePollTargetLandedInSnapshot:snapshot];
        if (landed) {
            LCUpdaterShowToastGlobal(
                LCLocalized(@"Install complete"),
                LCUpdaterToastStyleSuccess);
        }
        if (landed ||
            snapshot.updateCount != strongSelf->_preHandoffBadgeCount) {
            [strongSelf finishBadgePoll];
            // Full forced pass once the install landed (tweak + plugin).
            [strongSelf refreshBadgeAfterInstall];
        }
    }];
}

- (void)applicationDidBecomeActive {
    // Overlay: the host owns selection; no guard to arm.
    // Just re-attach promptly if the host rebuilt its
    // Sources page while backgrounded.
    _lastOverlayFullSync = 0;
    [self updateOverlayVisibility];
    if (_badgeRefreshPending) {
        [self badgePollTick];
    }
}
/// Identity gate for the selection guards below, mirroring
/// the tab-list setter filters: the recorded host always
/// passes; before discovery records one (or after it
/// deallocs on a host rebuild) only a bar with the LC host
/// shape — 3-5 tabs, Sources present, >=3 known
/// canonical titles, never our own bar — may be redirected.
/// The base-class swizzle reaches every tab bar controller
/// in the process (guest apps included), so an ungated
/// guard redirected any foreign Tweaks-titled selection
/// while _hostTabBarController was nil.
- (BOOL)hideTweaksGuardAppliesToHost:(UITabBarController *)host
                          nativeTabs:(NSArray *)tabs {
    if (!host || [self isOwnNativeTabCandidate:host]) {
        return NO;
    }
    if (_hostTabBarController) {
        return host == _hostTabBarController;
    }
    // Tweaks need not be in the list: the setter filter
    // already removed it, and the selection being guarded
    // is itself the Tweaks tab (checked by the caller).
    if (tabs.count < 3 || tabs.count > 5 ||
        [self sourcesIndexInNativeTabs:tabs] == NSNotFound) {
        return NO;
    }
    NSMutableSet<NSString *> *canonical = [NSMutableSet set];
    for (id tab in tabs) {
        NSString *title = [self canonicalNativeHostTitle:
            [self nativeTabTitleOfTab:tab]];
        if (title) { [canonical addObject:title]; }
    }
    return canonical.count >= 3;
}
- (BOOL)hideTweaksGuardAppliesToHost:(UITabBarController *)host
                         controllers:(NSArray<UIViewController *> *)controllers {
    if (!host || [self isOwnNativeTabCandidate:host]) {
        return NO;
    }
    if (_hostTabBarController) {
        return host == _hostTabBarController;
    }
    return controllers.count >= 3 && controllers.count <= 5 &&
        [self sourcesIndexInControllers:controllers] !=
            NSNotFound &&
        [self knownTopLevelHostTabCountForControllers:controllers
                                                items:nil] >= 3;
}
- (id)guardedSelectedTab:(id)tab forHost:(UITabBarController *)host {
    if (![self hideTweaksGuardAppliesToHost:host
                                 nativeTabs:
                                     [self nativeTabsOfHost:host]]) {
        return tab;
    }
    if (LCUpdaterSourcesOverlayHideTweaksEnabled() && tab &&
        [self isTweaksNativeTabTitle:
            [self nativeTabTitleOfTab:tab]]) {
        // Selection aimed at the filtered-out Tweaks tab
        // (SwiftUI rebuild): land on Sources instead.
        NSArray *hostTabs = [self nativeTabsOfHost:host];
        NSUInteger sourcesIndex =
            [self sourcesIndexInNativeTabs:hostTabs];
        if (sourcesIndex < hostTabs.count) {
            return hostTabs[sourcesIndex];
        }
    }
    return tab;
}
- (NSUInteger)guardedSelectedIndex:(NSUInteger)index
                           forHost:(UITabBarController *)host {
    // No Hide Tweaks redirect on the index setter: index
    // meaning differs across the [UITab] / viewControllers /
    // tab-bar-item representations, and the tab/controller
    // setters above already catch the SwiftUI rebuild path.
    (void)host;
    return index;
}
- (UIViewController *)guardedSelectedViewController:
    (UIViewController *)controller
    forHost:(UITabBarController *)host {
    if (![self hideTweaksGuardAppliesToHost:host
                                controllers:host.viewControllers]) {
        return controller;
    }
    if (LCUpdaterSourcesOverlayHideTweaksEnabled() && controller &&
        [self isTweaksHostController:controller]) {
        NSUInteger sourcesIndex =
            [self sourcesIndexInControllers:host.viewControllers];
        if (sourcesIndex < host.viewControllers.count) {
            return host.viewControllers[sourcesIndex];
        }
    }
    return controller;
}
- (void)applicationWillEnterForeground {
    _lastOverlayFullSync = 0;
    [self updateOverlayVisibility];
}

- (void)dealloc {
    [_badgePollTimer invalidate];
    [_visibilityTimer invalidate];
}

- (void)refreshBadgeAfterInstall {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refreshBadgeAfterInstall];
        });
        return;
    }
    [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
    }];
    [[LCUpdaterTweakManager sharedManager] checkAllTweakUpdatesInBackgroundForced];
    [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:YES completion:nil];
    [self updateBadgeLabel];
}

#pragma mark - Host tab helpers

/// [UITab] of a host, or nil when the iOS 18+ tabs API is
/// unavailable on this system / controller. Never forces view
/// loading.
- (NSArray *)nativeTabsOfHost:(UITabBarController *)host {
    if (!host || !NSClassFromString(@"UITab")) {
        return nil;
    }
    SEL sel = NSSelectorFromString(@"tabs");
    if (![host respondsToSelector:sel]) {
        return nil;
    }
    id tabs = ((id (*)(id, SEL))objc_msgSend)(host, sel);
    return [tabs isKindOfClass:[NSArray class]] ? tabs : nil;
}

- (NSString *)nativeTabTitleOfTab:(id)tab {
    SEL sel = NSSelectorFromString(@"title");
    if (!tab || ![tab respondsToSelector:sel]) {
        return nil;
    }
    id title = ((id (*)(id, SEL))objc_msgSend)(tab, sel);
    return [title isKindOfClass:[NSString class]] ? title : nil;
}

- (BOOL)isSourcesNativeTabTitle:(NSString *)title {
    return LCUpdaterNativeTabTitleIsSources(title) ||
        LCUpdaterNativeTabTitleIsSources(
            [self canonicalNativeHostTitle:title]) ||
        LCUpdaterHostTitleIsSources(title);
}

- (BOOL)isTweaksNativeTabTitle:(NSString *)title {
    return LCUpdaterNativeTabTitleIsTweaks(title) ||
        LCUpdaterNativeTabTitleIsTweaks(
            [self canonicalNativeHostTitle:title]) ||
        LCUpdaterHostTitleIsTweaks(title);
}

/// Canonical title list for index lookup: Sources / Tweaks
/// normalized to their canonical names (any host language),
/// everything else passed through.
- (NSArray<NSString *> *)canonicalTitlesForNativeTabs:(NSArray *)tabs {
    NSMutableArray<NSString *> *canonical = [NSMutableArray array];
    for (id tab in tabs ?: @[]) {
        NSString *title = [self nativeTabTitleOfTab:tab];
        [canonical addObject:
            [self isSourcesNativeTabTitle:title] ? @"Sources"
            : [self isTweaksNativeTabTitle:title] ? @"Tweaks"
            : (title ?: @"")];
    }
    return canonical;
}

- (NSUInteger)sourcesIndexInNativeTabs:(NSArray *)tabs {
    return LCUpdaterReplaceSourcesTabIndex(
        [self canonicalTitlesForNativeTabs:tabs]);
}

- (NSUInteger)tweaksIndexInNativeTabs:(NSArray *)tabs {
    return LCUpdaterReplaceSourcesTweaksTabIndex(
        [self canonicalTitlesForNativeTabs:tabs]);
}

- (BOOL)isHostController:(UIViewController *)controller
         matchingTitle:(BOOL (^)(NSString *))matches {
    if (!controller ||
        [controller isKindOfClass:
            [LCUpdaterNativeTabViewController class]]) {
        return NO;
    }
    for (NSString *title in @[controller.tabBarItem.title ?: @"",
                              controller.navigationItem.title ?: @"",
                              controller.title ?: @""]) {
        if (matches(title)) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)isSourcesHostController:(UIViewController *)controller {
    return [self isHostController:controller matchingTitle:^BOOL(NSString *title) {
        return [self isSourcesNativeTabTitle:title];
    }];
}

- (BOOL)isTweaksHostController:(UIViewController *)controller {
    return [self isHostController:controller matchingTitle:^BOOL(NSString *title) {
        return [self isTweaksNativeTabTitle:title];
    }];
}

- (NSUInteger)sourcesIndexInControllers:
    (NSArray<UIViewController *> *)controllers {
    for (NSUInteger i = 0; i < controllers.count; i++) {
        if ([self isSourcesHostController:controllers[i]]) {
            return i;
        }
    }
    return NSNotFound;
}

- (NSUInteger)tweaksIndexInControllers:
    (NSArray<UIViewController *> *)controllers {
    for (NSUInteger i = 0; i < controllers.count; i++) {
        if ([self isTweaksHostController:controllers[i]]) {
            return i;
        }
    }
    return NSNotFound;
}

#pragma mark - Replaced host tab cache

- (LCUpdaterReplacedHostTab *)replacedHostTabOfKind:
    (LCUpdaterReplacedHostTabKind)kind {
    for (LCUpdaterReplacedHostTab *entry in _replacedHostTabs ?: @[]) {
        if (entry.kind == kind) {
            return entry;
        }
    }
    return nil;
}

/// Retain (or refresh) one filtered-out host tab. A host
/// rebuild supplies fresh tab objects, so an existing entry
/// of the same kind is updated in place, never duplicated.
- (void)cacheReplacedHostTabOfKind:(LCUpdaterReplacedHostTabKind)kind
                             uiTab:(id)uiTab
                        controller:(UIViewController *)controller
                             index:(NSUInteger)index
                              host:(UITabBarController *)host {
    if (!_replacedHostTabs) {
        _replacedHostTabs = [NSMutableArray array];
    }
    LCUpdaterReplacedHostTab *entry =
        [self replacedHostTabOfKind:kind];
    if (!entry) {
        entry = [[LCUpdaterReplacedHostTab alloc] init];
        entry.kind = kind;
        [_replacedHostTabs addObject:entry];
    }
    if (entry.host != host) {
        // New host generation: sides captured from the old
        // host are a discarded tab generation. Merging the
        // fresh side with them restored a stale controller
        // into the rebuilt host on a representation flip.
        entry.uiTab = nil;
        entry.controller = nil;
        entry.host = host;
    }
    // Merge, never clobber — within one generation:
    // caching from one representation (uiTab-only or
    // controller-only) must not erase the other side
    // captured earlier, or a representation flip between
    // hide and restore loses the tab for good. When the
    // correspondence is checkable (the tab has
    // materialized its controller) and the sides disagree,
    // the older side is a previous page generation of the
    // same host and is dropped instead of merged.
    if (uiTab) {
        UIViewController *tabController =
            [self controllerOfNativeTab:uiTab];
        if (tabController && entry.controller &&
            tabController != entry.controller) {
            entry.controller = nil;
        }
        entry.uiTab = uiTab;
    }
    if (controller) {
        UIViewController *tabController = entry.uiTab
            ? [self controllerOfNativeTab:entry.uiTab] : nil;
        if (tabController && tabController != controller) {
            entry.uiTab = nil;
        }
        entry.controller = controller;
    }
    entry.index = (NSInteger)index;
}

/// Controller behind a cached UITab (cross-representation
/// restore into a viewControllers host), or nil when the
/// tab has not materialized one.
- (UIViewController *)controllerOfNativeTab:(id)tab {
    SEL sel = NSSelectorFromString(@"viewController");
    if (!tab || ![tab respondsToSelector:sel]) {
        return nil;
    }
    id controller = ((id (*)(id, SEL))objc_msgSend)(tab, sel);
    return [controller isKindOfClass:[UIViewController class]]
        ? controller : nil;
}

/// UITab wrapping a cached controller (cross-representation
/// restore into a [UITab] host), built dynamically — the
/// iOS 18+ UITab API is not in the deployment SDK surface
/// this file compiles against. Title/image come from the
/// controller's tab bar item so the restored tab reads the
/// same as the one that was hidden.
- (id)nativeTabForController:(UIViewController *)controller {
    Class tabClass = NSClassFromString(@"UITab");
    SEL sel = NSSelectorFromString(
        @"initWithTitle:image:identifier:viewControllerProvider:");
    if (!controller || !tabClass ||
        ![tabClass instancesRespondToSelector:sel]) {
        return nil;
    }
    NSString *title = controller.tabBarItem.title ?:
        controller.navigationItem.title ?:
        controller.title ?: @"Tweaks";
    UIImage *image = controller.tabBarItem.image;
    NSString *identifier = controller.restorationIdentifier.length
        ? controller.restorationIdentifier : title;
    UIViewController *captured = controller;
    id (^provider)(id) = ^id(__unused id tab) {
        return captured;
    };
    id tab = [tabClass alloc];
    tab = ((id (*)(id, SEL, id, id, id, id))objc_msgSend)(
        tab, sel, title, image, identifier, provider);
    return tab;
}

/// Drop cache entries whose tab is present again in the
/// installed list (restore readback). Entries still absent
/// stay cached so a later tick retries instead of leaving
/// Tweaks permanently missing.
- (void)pruneReplacedHostTabsPresentInNativeTabs:(NSArray *)tabs {
    // Presence is by title, not by which representation was
    // cached: a controller-only entry restored as a built
    // UITab is just as present as a captured one.
    if ([self tweaksIndexInNativeTabs:tabs] == NSNotFound) {
        return;
    }
    _replacedHostTabs = nil;
}

- (void)pruneReplacedHostTabsPresentInControllers:
    (NSArray<UIViewController *> *)controllers {
    if ([self tweaksIndexInControllers:controllers] ==
            NSNotFound) {
        return;
    }
    _replacedHostTabs = nil;
}

/// Install `tabs` on the host through the setTabs: setter,
/// suppress-guarded so our own swizzle does not re-filter a
/// restore. Returns whether a tabs setter existed and did
/// not raise; the host may still rebuild the list right
/// after (SwiftUI), which the reconcile tick re-checks.
- (BOOL)applyNativeTabs:(NSArray *)tabs
                forHost:(UITabBarController *)host
               animated:(BOOL)animated {
    SEL animatedSel = NSSelectorFromString(@"setTabs:animated:");
    SEL plainSel = NSSelectorFromString(@"setTabs:");
    BOOL installed = NO;
    _nativeTabSuppressReaddDepth++;
    @try {
        if ([host respondsToSelector:animatedSel]) {
            ((void (*)(id, SEL, id, BOOL))objc_msgSend)(
                host, animatedSel, tabs, animated);
            installed = YES;
        } else if ([host respondsToSelector:plainSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                host, plainSel, tabs);
            installed = YES;
        }
    } @catch (__unused NSException *exception) {
        LCLogDebug(@"Native tab setTabs raised; treating as not kept");
        installed = NO;
    } @finally {
        _nativeTabSuppressReaddDepth--;
    }
    return installed;
}

- (id)selectedNativeTabOfHost:(UITabBarController *)host {
    SEL sel = NSSelectorFromString(@"selectedTab");
    if (!host || ![host respondsToSelector:sel]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(host, sel);
}

- (void)setSelectedNativeTab:(id)tab
                     forHost:(UITabBarController *)host {
    SEL sel = NSSelectorFromString(@"setSelectedTab:");
    if (!host || !tab || ![host respondsToSelector:sel]) {
        return;
    }
    ((void (*)(id, SEL, id))objc_msgSend)(host, sel, tab);
}

- (void)collectNativeHostCandidatesIn:(UIViewController *)controller
                                 into:(NSMutableArray<UITabBarController *> *)out
                                depth:(NSUInteger)depth
                               budget:(NSUInteger *)budget {
    // Budgeted: this runs on the 0.15s tick while
    // unattached, and the host controller tree under a
    // large app list is not bounded by tab structure.
    if (!controller || depth > 32 || *budget == 0 ||
        [controller.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [controller isKindOfClass:[LCUpdaterNativeTabViewController class]] ||
        controller == _modalTabController ||
        (_nativeTabContainer &&
         controller == (UIViewController *)_nativeTabContainer.pluginTabs)) {
        return;
    }
    (*budget)--;
    if ([controller isKindOfClass:[UITabBarController class]]) {
        [self addNativeHostCandidate:(UITabBarController *)controller
                                into:out];
    }
    for (UIViewController *child in controller.childViewControllers) {
        [self collectNativeHostCandidatesIn:child
                                       into:out
                                      depth:depth + 1
                                     budget:budget];
        if (*budget == 0) {
            return;
        }
    }
}

/// Our own tab bars (modal sheet, plugin tabs inside the native
/// container) and anything nested under them / the plugin root
/// must never be mistaken for the LiveContainer host, whichever
/// discovery path surfaced them.
- (BOOL)isOwnNativeTabCandidate:(UITabBarController *)tabs {
    if (!tabs || tabs == _modalTabController ||
        (_nativeTabContainer && tabs == (UITabBarController *)_nativeTabContainer.pluginTabs) ||
        [tabs.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        return YES;
    }
    for (UIViewController *ancestor = tabs.parentViewController;
         ancestor; ancestor = ancestor.parentViewController) {
        if (ancestor == _nativeTabContainer ||
            ancestor == _modalTabController ||
            [ancestor.restorationIdentifier
                isEqualToString:@"LCUpdaterRoot"]) {
            return YES;
        }
    }
    return NO;
}

- (void)addNativeHostCandidate:(UITabBarController *)tabs
                          into:(NSMutableArray<UITabBarController *> *)out {
    if (!tabs || [self isOwnNativeTabCandidate:tabs] ||
        [out containsObject:tabs]) {
        return;
    }
    [out addObject:tabs];
}

/// View-hierarchy discovery: SwiftUI's TabView tab bar controller
/// is not guaranteed to appear in the root's childViewControllers
/// recursion, but its UITabBar is in the window's view tree and
/// the responder chain from that tab bar reaches its controller.
/// Bounded (depth + node budget, cells pruned: a host tab bar
/// never lives inside a collection/table cell) because this runs
/// on the 0.15s visibility tick, throttled by the caller.
- (void)collectNativeHostCandidatesInView:(UIView *)view
                                     into:(NSMutableArray<UITabBarController *> *)out
                                    depth:(NSUInteger)depth
                                   budget:(NSUInteger *)budget {
    if (!view || depth > 64 || *budget == 0) {
        return;
    }
    (*budget)--;
    if ([view isKindOfClass:[UITabBar class]]) {
        for (UIResponder *responder = view; responder;
             responder = responder.nextResponder) {
            if ([responder isKindOfClass:[UITabBarController class]]) {
                [self addNativeHostCandidate:
                    (UITabBarController *)responder into:out];
                break;
            }
        }
        return; // tab-bar buttons hold no host candidate
    }
    if ([view isKindOfClass:[UICollectionViewCell class]] ||
        [view isKindOfClass:[UITableViewCell class]] ||
        (_nativeTabContainer.isViewLoaded &&
         view == _nativeTabContainer.view) ||
        (_modalTabController.isViewLoaded &&
         view == _modalTabController.view)) {
        return;
    }
    for (UIView *subview in view.subviews) {
        [self collectNativeHostCandidatesInView:subview
                                           into:out
                                          depth:depth + 1
                                         budget:budget];
        if (*budget == 0) {
            return;
        }
    }
}

/// Depth below the window (view superview chain), for ranking:
/// the host bar sits shallower than any nested secondary bar.
- (NSUInteger)nativeTabCandidateDepth:(UITabBarController *)tabs {
    if (!tabs.isViewLoaded) {
        return 99;
    }
    NSUInteger depth = 0;
    for (UIView *view = tabs.view; view.superview && depth < 99;
         view = view.superview) {
        depth++;
    }
    return depth;
}

/// One tab-bar item title for diagnostics: nil/empty marked,
/// control characters flattened, length capped. Host tab titles
/// are UI labels, not personal data.
- (NSString *)nativeTabDiagTitle:(NSString *)title {
    if (!title) {
        return @"<nil>";
    }
    if (title.length == 0) {
        return @"<empty>";
    }
    NSString *flat = [[title componentsSeparatedByCharactersInSet:
        [NSCharacterSet controlCharacterSet]]
        componentsJoinedByString:@" "];
    return flat.length > 32 ? [flat substringToIndex:32] : flat;
}

- (NSString *)canonicalNativeHostTitle:(NSString *)title {
    // Map a shown title to a canonical known title, or nil. The
    // shipped EN/zh set is checked directly; host-bundle
    // localization covers other host languages.
    if (LCUpdaterNativeTabTitleIsKnown(title)) {
        return title;
    }
    if (LCUpdaterHostTitleIsSources(title)) {
        return @"Sources";
    }
    if (LCUpdaterHostTitleIsAppList(title)) {
        return @"Apps";
    }
    if (LCUpdaterHostTitleMatches(title, @"lc.tabView.tweaks", @"Tweaks")) {
        return @"Tweaks";
    }
    if (LCUpdaterHostTitleMatches(title, @"lc.tabView.settings", @"Settings")) {
        return @"Settings";
    }
    return nil;
}

- (void)collectNativeHostTitlesIn:(UIViewController *)controller
                             into:(NSMutableArray<NSString *> *)out
                            depth:(NSUInteger)depth {
    if (!controller || depth > 3 ||
        [controller.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [controller isKindOfClass:[LCUpdaterNativeTabViewController class]]) {
        return;
    }
    // A nested tab bar's tabs are not host tabs: do not descend
    // into one (the top-level tab itself, depth 0, is the tab
    // being classified and is always read).
    if (depth > 0 &&
        [controller isKindOfClass:[UITabBarController class]]) {
        return;
    }
    for (NSString *title in @[controller.tabBarItem.title ?: @"",
                              controller.navigationItem.title ?: @"",
                              controller.title ?: @""]) {
        NSString *canonical = [self canonicalNativeHostTitle:title];
        if (canonical) {
            [out addObject:canonical];
        }
    }
    for (UIViewController *child in controller.childViewControllers) {
        [self collectNativeHostTitlesIn:child into:out depth:depth + 1];
    }
}

/// Known host tabs among `controllers`, counted per top-level
/// controller (max one each): one tab whose subtree mentions
/// several known titles cannot identify a host on its own.
/// `items`, when given, pairs with controllers by index.
/// Beta.9: tab-bar items are also counted directly, per item —
/// SwiftUI's UIKitTabBarController has viewControllers == []
/// while items carry [Sources, Apps, Tweaks, Settings], so
/// controller-derived counting alone yielded known=0 and the
/// real host scored -1 on device. Canonicalization covers
/// host-bundle languages beyond the shipped EN/zh set.
- (NSUInteger)knownTopLevelHostTabCountForControllers:
    (NSArray<UIViewController *> *)controllers
                                                items:(NSArray<UITabBarItem *> *)items {
    NSMutableArray<NSArray<NSString *> *> *perTopLevel = [NSMutableArray array];
    NSUInteger index = 0;
    for (UIViewController *controller in controllers) {
        NSMutableArray<NSString *> *titles = [NSMutableArray array];
        if (![controller isKindOfClass:[LCUpdaterNativeTabViewController class]]) {
            [self collectNativeHostTitlesIn:controller into:titles depth:0];
            if (index < items.count) {
                NSString *canonical =
                    [self canonicalNativeHostTitle:items[index].title];
                if (canonical) {
                    [titles addObject:canonical];
                }
            }
        }
        [perTopLevel addObject:titles];
        index++;
    }
    NSUInteger fromControllers =
        LCUpdaterNativeTabKnownTopLevelTabCount(perTopLevel);
    NSMutableArray<NSString *> *itemTitles = [NSMutableArray array];
    NSUInteger canonicalItems = 0;
    for (UITabBarItem *item in items ?: @[]) {
        [itemTitles addObject:[self nativeTabDiagTitle:item.title]];
        if ([self canonicalNativeHostTitle:item.title]) {
            canonicalItems++;
        }
    }
    NSUInteger fromItems = MAX(
        LCUpdaterNativeTabKnownItemTitleCount(itemTitles),
        canonicalItems);
    return MAX(fromControllers, fromItems);
}

/// Titles of a host's [UITab] (iOS 18+), for known counting
/// when items/controllers carry nothing readable.
- (NSArray<NSString *> *)nativeTabTitlesOfHost:
    (UITabBarController *)host {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (id tab in [self nativeTabsOfHost:host] ?: @[]) {
        [titles addObject:[self nativeTabTitleOfTab:tab] ?: @""];
    }
    return titles;
}

/// Known count including [UITab] titles.
- (NSUInteger)knownHostTabCountForHost:(UITabBarController *)host {
    NSUInteger base = [self
        knownTopLevelHostTabCountForControllers:host.viewControllers
                                          items:host.tabBar.items];
    NSArray<NSString *> *tabTitles =
        [self nativeTabTitlesOfHost:host];
    NSUInteger canonical = 0;
    for (NSString *title in tabTitles) {
        if ([self canonicalNativeHostTitle:title]) {
            canonical++;
        }
    }
    NSUInteger fromTabs = MAX(
        LCUpdaterNativeTabKnownItemTitleCount(tabTitles), canonical);
    // #39: host tab structure changed in LC 3.8.17
    // Nightly (plugin manager / Sources page). Log the
    // titles once per process so a device diagnostics
    // export shows the real structure instead of guesses.
    static dispatch_once_t hostTitlesLogOnce;
    dispatch_once(&hostTitlesLogOnce, ^{
        NSMutableArray<NSString *> *itemTitles =
            [NSMutableArray array];
        for (UITabBarItem *item in host.tabBar.items ?: @[]) {
            [itemTitles addObject:[self nativeTabDiagTitle:item.title]];
        }
        NSMutableArray<NSString *> *safeTabTitles =
            [NSMutableArray array];
        for (NSString *title in tabTitles) {
            [safeTabTitles addObject:
                [self nativeTabDiagTitle:title]];
        }
        LCLogDebug(@"Native tab host titles items=%@ tabs=%@",
            [itemTitles componentsJoinedByString:@"|"],
            [safeTabTitles componentsJoinedByString:@"|"]);
    });
    return MAX(base, fromTabs);
}

/// Throttled log for the early exits below: without it, a
/// failure on either line leaves the exported diagnostics
/// blank, indistinguishable from the toggle being off or an
/// old build running.
- (void)logNativeTabEarlyExit:(NSString *)reason {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - _lastNativeTabEarlyExitLog < 30.0) {
        return;
    }
    _lastNativeTabEarlyExitLog = now;
    LCLogDebug(@"Native tab host diag: early-exit %@", reason);
}

- (UITabBarController *)findNativeHostTabBarController {
    if (!LCUpdaterIsHostUI()) {
        [self logNativeTabEarlyExit:@"not-host-ui"];
        return nil;
    }
    UIWindowScene *scene = LCUpdaterActiveScene();
    if (!scene) {
        [self logNativeTabEarlyExit:@"no-active-scene"];
        return nil;
    }
    // Steady state: recorded host (vc==0 SwiftUI or a
    // real UIKit tab list) still structurally the root
    // bar — no rescan. Restricting this to vc==0 sent
    // every other host shape through full controller
    // recursion + diag building every 0.45s forever. A
    // rebuild that replaces the host takes the old bar
    // out of the window, which fails the structural
    // check and falls through to full discovery.
    BOOL recordedHost = _hostTabBarController &&
        MAX(_hostTabBarController.viewControllers.count,
            MAX(_hostTabBarController.tabBar.items.count,
                [self nativeTabsOfHost:_hostTabBarController].count)) >= 2;
    if (_hostTabBarController && recordedHost &&
        [self isStructurallyValidNativeHost:_hostTabBarController]) {
        // A title-unknown recorded host may be a secondary bar
        // adopted first by the setter; re-rank at most every 5s
        // so a later-appearing identified host can win.
        NSTimeInterval rerankNow =
            [NSDate timeIntervalSinceReferenceDate];
        if (rerankNow - _lastNativeTabRerankTime < 5.0) {
            return _hostTabBarController;
        }
        NSUInteger recordedKnown =
            [self knownHostTabCountForHost:_hostTabBarController];
        if (recordedKnown >= 2) {
            _lastNativeTabRerankTime = rerankNow;
            return _hostTabBarController;
        }
        _lastNativeTabRerankTime = rerankNow;
    }
    // Non-steady tick cadence: a just-discovered host that
    // is still structurally valid is returned without a
    // full rescan for 0.45s (every 3rd tick). A nil
    // result is never cached, so first attach keeps the
    // 0.15s latency; a replaced host fails the structural
    // check and falls through to discovery at once.
    NSTimeInterval discoveryNow =
        [NSDate timeIntervalSinceReferenceDate];
    if (_lastDiscoveredHost &&
        discoveryNow - _lastNativeDiscoveryTime < 0.45 &&
        [self isStructurallyValidNativeHost:
            _lastDiscoveredHost]) {
        return _lastDiscoveredHost;
    }
    // Nil results cache briefly too: a host-less window
    // (secondary LC, pre-attach) otherwise re-ran the
    // full recursion on every 0.15s tick. 0.45s keeps
    // first-attach latency at most 3 ticks.
    if (_lastDiscoveryWasNil &&
        discoveryNow - _lastNativeDiscoveryTime < 0.45) {
        return nil;
    }
    NSMutableArray<UIWindow *> *windows = [NSMutableArray array];
    for (UIWindow *window in scene.windows) {
        if (window.hidden || !window.rootViewController ||
            window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        if (window.isKeyWindow) {
            [windows insertObject:window atIndex:0];
        } else {
            [windows addObject:window];
        }
    }
    // Discovery, merged and deduped, key window first:
    // 1. controller-tree recursion from each window root;
    // 2. the selected hosting controller's tabBarController (the
    //    fallback the dock fallback already relied on — the
    //    native path lacked it, a beta.7 failure candidate);
    // 3. view-hierarchy scan for UITabBar + responder chain,
    //    throttled to ~1s with weak caching between scans,
    //    because SwiftUI's tab controller may not be a child
    //    controller of the root at all.
    NSMutableArray<UITabBarController *> *candidates =
        [NSMutableArray array];
    for (UIWindow *window in windows) {
        NSUInteger controllerBudget = 2000;
        [self collectNativeHostCandidatesIn:window.rootViewController
                                       into:candidates
                                      depth:0
                                     budget:&controllerBudget];
        UIViewController *hosting =
            LCUpdaterFindSelectedHostingController(
                window.rootViewController, NULL);
        [self addNativeHostCandidate:hosting.tabBarController
                                into:candidates];
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!_nativeViewScanCandidates ||
        now - _lastNativeTabViewScanTime >= 1.2) {
        _lastNativeTabViewScanTime = now;
        NSMutableArray<UITabBarController *> *scanned =
            [NSMutableArray array];
        for (UIWindow *window in windows) {
            // Cells are pruned, so a host tab bar is
            // reached far inside 6000 nodes; 30000 let a
            // pathological tree burn a whole tick.
            NSUInteger budget = 6000;
            [self collectNativeHostCandidatesInView:window
                                               into:scanned
                                              depth:0
                                             budget:&budget];
        }
        _nativeViewScanCandidates =
            [NSHashTable weakObjectsHashTable];
        for (UITabBarController *tabs in scanned) {
            [_nativeViewScanCandidates addObject:tabs];
        }
    }
    for (UITabBarController *tabs in _nativeViewScanCandidates) {
        [self addNativeHostCandidate:tabs into:candidates];
    }
    // Identification: known titles rank highest; a structurally
    // valid 2-4 tab bar with real tab-bar items is accepted even
    // with zero known titles (SwiftUI Label titles unreadable —
    // the other beta.7 failure candidate), best/shallowest such
    // candidate winning. Guest processes never reach here
    // (IsHostUI gate) and sheets fail the structural check.
    UITabBarController *best = nil;
    NSInteger bestScore = -1;
    // Build diag strings only when the 10s log throttle
    // would let them out; assembling titles/signature
    // every discovery pass was pure per-tick churn.
    BOOL wantDiag = now - _lastNativeTabDiagLog >= 10.0;
    NSMutableArray<NSString *> *diag = wantDiag
        ? [NSMutableArray array] : nil;
    NSUInteger index = 0;
    for (UITabBarController *tabs in candidates) {
        NSUInteger vcCount = tabs.viewControllers.count;
        // Effective item count: [UITab] count when items are
        // not (yet) materialized, so a vc==0 SwiftUI host
        // scores on its real tab count either way.
        NSUInteger itemCount = MAX(tabs.tabBar.items.count,
            [self nativeTabsOfHost:tabs].count);
        NSUInteger known = [self knownHostTabCountForHost:tabs];
        BOOL structural = [self isStructurallyValidNativeHost:tabs];
        // Excluded outright: presented ancestor (sheet), or a
        // loaded view in a hidden / non-normal / other-scene
        // window (stale cache entry). Merely off-window during a
        // rebuild is not excluded; title identification can
        // still rank it, below any structural candidate.
        BOOL excluded = NO;
        for (UIViewController *ancestor = tabs; ancestor;
             ancestor = ancestor.parentViewController) {
            if (ancestor.presentingViewController) {
                excluded = YES;
                break;
            }
        }
        if (!excluded && tabs.isViewLoaded && tabs.view.window &&
            (tabs.view.window.hidden ||
             tabs.view.window.windowLevel != UIWindowLevelNormal ||
             tabs.view.window.windowScene != scene)) {
            excluded = YES;
        }
        if (!excluded && tabs.isViewLoaded && tabs.view.window &&
            tabs.view.window.rootViewController.isViewLoaded &&
            ![tabs.view isDescendantOfView:
                tabs.view.window.rootViewController.view]) {
            excluded = YES; // sheet-embedded, presenter not in chain
        }
        NSUInteger depth = [self nativeTabCandidateDepth:tabs];
        // No tab is injected in overlay mode, so no candidate
        // ever contains ours.
        NSInteger score = LCUpdaterNativeTabHostCandidateScore(
            known, vcCount, itemCount, structural, excluded,
            depth);
        if (score > bestScore) {
            bestScore = score;
            best = tabs;
        }
        if (wantDiag) {
            NSMutableArray<NSString *> *titles =
                [NSMutableArray array];
            for (UITabBarItem *item in tabs.tabBar.items) {
                if (titles.count >= 6) {
                    break;
                }
                [titles addObject:
                    [self nativeTabDiagTitle:item.title]];
            }
            if (titles.count == 0) {
                for (NSString *title in
                     [self nativeTabTitlesOfHost:tabs]) {
                    if (titles.count >= 6) {
                        break;
                    }
                    [titles addObject:
                        [self nativeTabDiagTitle:title]];
                }
            }
            [diag addObject:[NSString stringWithFormat:
                @"#%lu class=%@ vc=%lu items=%lu known=%lu structural=%d "
                @"excluded=%d depth=%lu score=%ld titles=[%@]",
                (unsigned long)index,
                NSStringFromClass([tabs class]),
                (unsigned long)vcCount,
                (unsigned long)itemCount, (unsigned long)known,
                structural, excluded, (unsigned long)depth,
                (long)score,
                [titles componentsJoinedByString:@","]]];
        }
        index++;
    }
    if (bestScore < 0) {
        best = nil;
    }
    _lastDiscoveredHost = best;
    _lastDiscoveryWasNil = best == nil;
    _lastNativeDiscoveryTime = now;
    // Throttled diagnostics: log when the picture changes, at
    // most every 10s, so an exported log shows why no tab (or
    // which bar) was chosen without flooding on the 0.15s tick.
    if (wantDiag) {
    NSString *signature = [NSString stringWithFormat:
        @"candidates=%lu chosen=%@ | %@",
        (unsigned long)candidates.count,
        best ? [NSString stringWithFormat:@"#%lu",
                (unsigned long)[candidates indexOfObject:best]]
             : @"none",
        [diag componentsJoinedByString:@"; "]];
    // Stamp even when unchanged, or wantDiag stays true
    // and diag rebuilds on every pass after the first 10s.
    _lastNativeTabDiagLog = now;
    if (![signature isEqualToString:_lastNativeTabDiagSignature]) {
        _lastNativeTabDiagSignature = signature;
        LCLogDebug(@"Native tab host diag: %@", signature);
    }
    }
    return best;
}

/// Structural host check: the candidate must sit in the active
/// scene's normal-level window under that window's root — by
/// controller ancestry or, when SwiftUI keeps its tab controller
/// out of the child-controller tree, by view ancestry under the
/// root's view — with no presented ancestor (a sheet/secondary
/// presented bar never qualifies; its view is not under the
/// root's view and its controller chain carries a presenter).
/// Never touches `tabs.view` before the view is loaded — forcing
/// loadView inside the host's own setter would run before the
/// original setter stores the controllers.
- (BOOL)isStructurallyValidNativeHost:(UITabBarController *)tabs {
    if (!tabs || !tabs.isViewLoaded ||
        [self isOwnNativeTabCandidate:tabs]) {
        return NO;
    }
    UIViewController *ancestor = tabs;
    while (ancestor) {
        if (ancestor.presentingViewController) {
            return NO; // presented (sheet) subtree
        }
        if (!ancestor.parentViewController) {
            break;
        }
        ancestor = ancestor.parentViewController;
    }
    UIWindow *window = tabs.view.window;
    if (!window || window.hidden ||
        window.windowLevel != UIWindowLevelNormal ||
        window.windowScene != LCUpdaterActiveScene() ||
        !window.rootViewController) {
        return NO;
    }
    if (window.rootViewController == ancestor) {
        return YES;
    }
    UIViewController *root = window.rootViewController;
    if (!root.isViewLoaded) {
        return NO;
    }
    for (UIView *view = tabs.view; view; view = view.superview) {
        if (view == root.view) {
            return YES;
        }
    }
    return NO;
}

- (void)attachNativeTabTapObserver:(UITabBarController *)tabs {
    for (UIGestureRecognizer *recognizer in tabs.tabBar.gestureRecognizers) {
        if ([recognizer isKindOfClass:[UITapGestureRecognizer class]] &&
            recognizer.delegate == self) {
            return;
        }
    }
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc]
        initWithTarget:self action:@selector(handleNativeTabBarTap:)];
    tap.delegate = self;
    tap.cancelsTouchesInView = NO;
    [tabs.tabBar addGestureRecognizer:tap];
}

- (void)resetNativeTabCircuitBreaker {
    // Entry mode flipped: overlay fallback re-earns its
    // grace period instead of showing the dock at once.
    // (Name kept: Settings calls this on every mode change.)
    _sourcesOverlayMissingSince = 0;
    _sourcesOverlayFallbackActive = NO;
}


/// The native container owning `controller`'s plugin
/// pages, across every live official-tab container plus
/// the overlay/dock container. Identity by pluginTabs or
/// by ancestry — the latest builder result alone missed
/// containers the host kept from an earlier builder call,
/// and their close/language actions fell through to a
/// dead dismiss.
- (LCUpdaterNativeTabViewController * _Nullable)
    nativeContainerForController:
        (UIViewController * _Nullable)controller {
    if (!controller) {
        return nil;
    }
    id<LCUpdaterPageContainer> tabs =
        LCUpdaterPluginContainer(controller);
    NSMutableArray<LCUpdaterNativeTabViewController *> *candidates =
        [NSMutableArray array];
    if (_officialTabContainers.count) {
        [candidates addObjectsFromArray:
            _officialTabContainers.allObjects];
    }
    if (_nativeTabContainer &&
        ![candidates containsObject:_nativeTabContainer]) {
        [candidates addObject:_nativeTabContainer];
    }
    if (tabs) {
        for (LCUpdaterNativeTabViewController *candidate in
                 candidates) {
            if ((id<LCUpdaterPageContainer>)candidate.pluginTabs ==
                tabs) {
                return candidate;
            }
        }
    }
    for (UIViewController *current = controller; current;
         current = current.parentViewController) {
        if ([current isKindOfClass:
                [LCUpdaterNativeTabViewController class]] &&
            [candidates containsObject:
                (LCUpdaterNativeTabViewController *)current]) {
            return (LCUpdaterNativeTabViewController *)current;
        }
    }
    // Host wrapper (hosting/nav) around our container:
    // bounded descendant search, candidates only.
    NSMutableArray<UIViewController *> *queue =
        [NSMutableArray arrayWithObject:controller];
    NSUInteger depth = 0;
    while (queue.count && depth < 3) {
        NSMutableArray<UIViewController *> *next =
            [NSMutableArray array];
        for (UIViewController *current in queue) {
            for (UIViewController *child in
                     current.childViewControllers) {
                if ([child isKindOfClass:
                        [LCUpdaterNativeTabViewController
                            class]] &&
                    [candidates containsObject:
                        (LCUpdaterNativeTabViewController *)
                            child]) {
                    return (LCUpdaterNativeTabViewController *)
                        child;
                }
                [next addObject:child];
            }
        }
        queue = next;
        depth++;
    }
    return nil;
}

- (BOOL)containerHasPresentedController:
    (UIViewController *)controller depth:(NSUInteger)depth {
    if (!controller || depth > 4) {
        return NO;
    }
    UIViewController *presented =
        controller.presentedViewController;
    if (presented && !presented.isBeingDismissed) {
        return YES;
    }
    for (UIViewController *child in
             controller.childViewControllers) {
        if ([self containerHasPresentedController:child
                                            depth:depth + 1]) {
            return YES;
        }
    }
    return NO;
}

/// Rebuild one official container's pages in place, in
/// the current language, preserving the internal page.
/// The host owns the container itself; replacing or
/// detaching it (the overlay path) left the host tab
/// holding a detached/empty controller — blank.
- (void)rebuildOfficialTabContainerInPlace:
    (LCUpdaterNativeTabViewController *)container {
    container.tabBarItem.title = LCLocalized(@"Update");
    if (!container.pluginTabs) {
        // Not embedded yet: pages build in the new
        // language on first appear/window entry. Re-arm
        // the embed if a previous appear consumed it
        // without embedding.
        if (!container.onFirstAppear) {
            __weak typeof(self) weakSelf = self;
            container.onFirstAppear =
                ^(LCUpdaterNativeTabViewController *c) {
                    [weakSelf embedPluginTabsInNativeContainer:c];
                };
        }
        return;
    }
    NSUInteger internalIndex =
        container.pluginTabs.selectedIndex;
    if (container.observingPluginTabs) {
        [container.pluginTabs removeObserver:container
                                  forKeyPath:@"selectedIndex"
                                     context:
            LCUpdaterPluginTabsKVOContext];
        container.observingPluginTabs = NO;
    }
    LCUpdaterPageContainerViewController *oldTabs =
        container.pluginTabs;
    container.pluginTabs = nil;
    [oldTabs willMoveToParentViewController:nil];
    [oldTabs.view removeFromSuperview];
    [oldTabs removeFromParentViewController];
    LCUpdaterUnregisterTabCapsuleView(
        container.tabCapsuleView);
    [container.tabCapsuleView removeFromSuperview];
    LCUpdaterClearCapsuleTop(container, @"language-rebuild");
    container.pageSwitcher = nil;
    container.tabCapsuleView = nil;
    container.tabCapsulePillView = nil;
    container.tabCapsuleBadgeLabels = nil;
    container.tabCapsuleTitles = nil;
    container.tabCapsuleImages = nil;
    container.tabCapsuleImageCache = nil;
    container.tabCapsuleContentSignature = nil;
    container.tabCapsuleBadgeCounts = nil;
    container.tabCapsuleBottomConstraint = nil;
    container.tabCapsuleShadowSize = CGSizeZero;
    container.tabCapsuleSyncedIndex = -1;
    container.tabCapsulePillIndex = -1;
    container.tabCapsuleScrollHidden = NO;
    container.tabCapsuleForcedHidden = NO;
    container.tabCapsuleHiddenForBatchBar = NO;
    container.tabCapsuleCurrentlyHidden = NO;
    container.tabCapsuleVisibilityApplied = NO;
    container.tabCapsuleScrollAccumulation = 0;
    container.tabCapsuleLastScrollView = nil;
    container.tabCapsuleLastOffsetY = 0;
    container.tabCapsuleLastScrollViewIsDescendant = NO;
    [container.frameTimingLink invalidate];
    container.frameTimingLink = nil;
    container.frameTimingScrollView = nil;
    container.initialInternalIndex = internalIndex;
    [self embedPluginTabsInNativeContainer:container];
    [container.view setNeedsLayout];
    LCUpdaterRefreshToastBottomConstant();
    LCLogDebug(@"Official tab rebuilt in place "
                 @"page=%lu", (unsigned long)internalIndex);
}

/// Language change: rebuild every live official container
/// in place. Deferred one runloop turn so the Settings
/// choice callback that triggered it is not torn down
/// mid-stack, and deferred while a sheet/alert is up over
/// a container (config-restore success alert) so the
/// rebuild never pulls the presenter out from under it;
/// old-language content stays visible meanwhile, never
/// blank. Coalesced: repeat calls while pending no-op.
- (void)rebuildOfficialTabContainersForLanguageChange {
    if (!_officialTabContainers.count ||
        _officialLanguageRebuildPending) {
        return;
    }
    _officialLanguageRebuildPending = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        NSArray<LCUpdaterNativeTabViewController *> *containers =
            strongSelf->_officialTabContainers.allObjects;
        for (LCUpdaterNativeTabViewController *container in
                 containers) {
            if ([strongSelf
                    containerHasPresentedController:container
                                              depth:0]) {
                // Retry after the presented UI goes away;
                // pending stays set so no second rebuild
                // queues behind this one.
                dispatch_after(
                    dispatch_time(DISPATCH_TIME_NOW,
                                  (int64_t)(0.5 * NSEC_PER_SEC)),
                    dispatch_get_main_queue(), ^{
                        __strong typeof(weakSelf) retrySelf =
                            weakSelf;
                        if (!retrySelf) {
                            return;
                        }
                        retrySelf->_officialLanguageRebuildPending =
                            NO;
                        [retrySelf
                            rebuildOfficialTabContainersForLanguageChange];
                    });
                return;
            }
        }
        strongSelf->_officialLanguageRebuildPending = NO;
        for (LCUpdaterNativeTabViewController *container in
                 containers) {
            [strongSelf rebuildOfficialTabContainerInPlace:
                container];
        }
        [strongSelf updateBadgeLabel];
    });
}

/// Direct host selection away from our official tab, for
/// when the host's selectTab:@"apps" rejects (hidden Apps
/// tab / API drift): prefer the Apps slot, then the last
/// host tab seen, then any non-official slot. Verified by
/// readback; NO when nothing verifiably moved.
- (BOOL)selectHostTabAwayFromOfficialTab {
    UITabBarController *host = _hostTabBarController;
    if (!host || !host.view.window) {
        host = [self findNativeHostTabBarController];
        if (host) {
            _hostTabBarController = host;
        }
    }
    if (!host) {
        return NO;
    }
    NSUInteger count = 0;
    NSUInteger officialIndex =
        [self officialTabIndexForHost:host
                                count:&count
                               method:nil];
    NSArray *tabs = [self nativeTabsOfHost:host];
    if (tabs.count > 1) {
        id target = nil;
        for (NSUInteger i = 0; i < tabs.count; i++) {
            NSString *tabTitle =
                [self nativeTabTitleOfTab:tabs[i]];
            if (i != officialIndex &&
                (LCUpdaterHostTitleIsAppList(tabTitle) ||
                 [[self canonicalNativeHostTitle:tabTitle]
                     isEqualToString:@"Apps"] ||
                 [[self canonicalNativeHostTitle:tabTitle]
                     isEqualToString:@"App"])) {
                target = tabs[i];
                break;
            }
        }
        if (!target && _lastHostUITab &&
            [tabs containsObject:_lastHostUITab] &&
            [tabs indexOfObject:_lastHostUITab] !=
                officialIndex) {
            target = _lastHostUITab;
        }
        if (!target) {
            for (NSUInteger i = 0; i < tabs.count; i++) {
                if (i != officialIndex) {
                    target = tabs[i];
                    break;
                }
            }
        }
        if (!target) {
            return NO;
        }
        [self setSelectedNativeTab:target forHost:host];
        return [self selectedNativeTabOfHost:host] == target;
    }
    if (host.viewControllers.count > 1) {
        NSUInteger targetIndex = NSNotFound;
        NSArray<UITabBarItem *> *items = host.tabBar.items;
        for (NSUInteger i = 0;
             i < host.viewControllers.count; i++) {
            if (i != officialIndex && i < items.count &&
                (LCUpdaterHostTitleIsAppList(items[i].title) ||
                 [[self canonicalNativeHostTitle:items[i].title]
                     isEqualToString:@"Apps"] ||
                 [[self canonicalNativeHostTitle:items[i].title]
                     isEqualToString:@"App"])) {
                targetIndex = i;
                break;
            }
        }
        if (targetIndex == NSNotFound) {
            for (NSUInteger i = 0;
                 i < host.viewControllers.count; i++) {
                if (i != officialIndex) {
                    targetIndex = i;
                    break;
                }
            }
        }
        if (targetIndex == NSNotFound) {
            return NO;
        }
        host.selectedIndex = targetIndex;
        return host.selectedIndex == targetIndex;
    }
    NSArray<UITabBarItem *> *items = host.tabBar.items;
    if (items.count > 1 && officialIndex != NSNotFound) {
        for (NSUInteger i = 0; i < items.count; i++) {
            if (i != officialIndex) {
                host.tabBar.selectedItem = items[i];
                return host.tabBar.selectedItem == items[i];
            }
        }
    }
    return NO;
}

- (void)switchHostTabAwayFromNativeTabForInstall {
    _nativePreparedForSelection = NO;
    [self closeEmbeddedNativeTab];
    if (_sourcesOverlayAttached) {
        if (![self selectHostTabAwayFromSources]) {
            LCLogError(@"Install handoff: could not leave "
                         @"Sources tab");
            LCUpdaterShowToastGlobal(
                LCLocalized(@"Couldn't switch tabs. Tap the "
                            @"Apps tab to continue."),
                LCUpdaterToastStyleWarning);
        }
    } else if (LCUpdaterHostTabRegistered()) {
        // Official tab: hand off to the host Apps tab so
        // its install UI is what the user sees. A rejected
        // selectTab: (hidden Apps tab) must not strand the
        // install UI behind our tab with no feedback.
        if (!LCUpdaterSelectHostAppsTab() &&
            ![self selectHostTabAwayFromOfficialTab]) {
            LCLogInfo(@"Install handoff: selectTab apps "
                         @"rejected, direct select failed");
            LCUpdaterShowToastGlobal(
                LCLocalized(@"Couldn't switch tabs. Tap the "
                            @"Apps tab to continue."),
                LCUpdaterToastStyleWarning);
        }
    }
}

- (void)invalidateNativeTabContainerForLanguageChangeReplacingSelected:
    (BOOL)replacingSelected {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self invalidateNativeTabContainerForLanguageChangeReplacingSelected:
                replacingSelected];
        });
        return;
    }
    // Official tab: the host owns the container(s);
    // rebuild content in place. Falling through to the
    // detach/drop below removed the host tab's controller
    // from its parent and left the tab blank.
    if (_officialTabContainers.count) {
        [self rebuildOfficialTabContainersForLanguageChange];
        if (!_nativeTabContainer ||
            _nativeTabContainer.officialHostTab) {
            return;
        }
    }
    if (!_nativeTabContainer) {
        return;
    }
    if (_sourcesOverlayAttached) {
        // Overlay rebuild in place: swap the container under
        // the Sources page, preserving the internal page.
        // Without replacingSelected, a visible overlay (the
        // user is in it) keeps the relaunch-note behavior.
        UITabBarController *overlayHost = _hostTabBarController;
        BOOL visible = overlayHost &&
            [self sourcesOverlaySelectedIndexForHost:overlayHost] ==
                (NSInteger)[self
                    sourcesOverlayIndexForHost:overlayHost];
        if (visible && !replacingSelected) {
            return;
        }
        NSUInteger internalIndex = _nativeTabContainer.pluginTabs
            ? _nativeTabContainer.pluginTabs.selectedIndex
            : _nativeTabContainer.initialInternalIndex;
        [self detachSourcesOverlay];
        _nativeTabContainer = nil;
        LCUpdaterNativeTabViewController *replacement =
            [self makeNativeTabContainer];
        replacement.initialInternalIndex = internalIndex;
        _nativeTabContainer = replacement;
        [self syncSourcesOverlay];
        [self updateBadgeLabel];
        return;
    }
    if (_embeddedOpen) {
        // Rebuild in place: swap the container under the dock
        // overlay, preserving the plugin's internal tab.
        NSUInteger internalIndex = _nativeTabContainer.pluginTabs
            ? _nativeTabContainer.pluginTabs.selectedIndex
            : _nativeTabContainer.initialInternalIndex;
        UIViewController *root = _embeddedRootViewController;
        [self closeEmbeddedNativeTab];
        _nativeTabContainer = nil;
        if (root) {
            LCUpdaterNativeTabViewController *replacement =
                [self makeNativeTabContainer];
            replacement.initialInternalIndex = internalIndex;
            _nativeTabContainer = replacement;
            [self openEmbeddedNativeTabInRoot:root];
        }
        [self updateBadgeLabel];
        return;
    }
    // Not attached anywhere (overlay pending / dock closed):
    // drop it; the next attach/open builds a fresh container
    // in the new language.
    if (_nativeTabContainer.parentViewController) {
        [_nativeTabContainer willMoveToParentViewController:nil];
        [_nativeTabContainer removeFromParentViewController];
    }
    _nativeTabContainer = nil;
    _nativePreparedForSelection = NO;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:
        (UIGestureRecognizer *)otherGestureRecognizer {
    return YES;
}

- (void)handleNativeTabBarTap:(UITapGestureRecognizer *)tap {
    // Tapping any host tab while the dock overlay is open
    // returns to that host page. (Observer is attached when
    // the embedded overlay opens / its host is replaced.)
    if (_embeddedOpen &&
        (tap.view == _hostTabBarController.tabBar ||
         tap.view == _embeddedHostTabBarController.tabBar)) {
        [self closeEmbeddedNativeTab];
    }
}

/// First entry lands on Installed (page 0); re-entry
/// preserves the last-used page. Resetting on every
/// arrival threw away the user's place: Settings ->
/// host Apps tab -> back to Sources landed on Installed
/// (Hui video 2026-12-26). Called only on entry
/// (overlay selection arriving on the host Sources tab,
/// dock tap-open); in-plugin explicit jumps never pass
/// through here.
- (void)resetNativeContainerToInstalledForEntry {
    if (!_nativeTabContainer) {
        // No container yet: do not consume the first-entry
        // landing on a no-op, or the real first entry
        // preserves whatever page a rebuild left selected.
        return;
    }
    if (_hasEnteredPluginOnce) {
        [_nativeTabContainer syncPageSwitcher];
        return;
    }
    _hasEnteredPluginOnce = YES;
    _nativeTabContainer.initialInternalIndex = 0;
    if (_nativeTabContainer.pluginTabs) {
        _nativeTabContainer.pluginTabs.selectedIndex = 0;
        [_nativeTabContainer syncPageSwitcher];
    }
}

- (LCUpdaterNativeTabViewController *)makeNativeTabContainer {
    LCUpdaterNativeTabViewController *container =
        [[LCUpdaterNativeTabViewController alloc] init];
    container.restorationIdentifier = @"LCUpdaterNativeTab";
    container.tabBarItem = [[UITabBarItem alloc]
        initWithTitle:LCLocalized(@"Update")
                image:[UIImage systemImageNamed:@"arrow.down"]
                  tag:LCUpdaterNativeTabItemTag];
    __weak typeof(self) weakSelf = self;
    container.onFirstAppear =
        ^(LCUpdaterNativeTabViewController *controller) {
            [weakSelf embedPluginTabsInNativeContainer:controller];
        };
    return container;
}

- (void)embedPluginTabsInNativeContainer:
    (LCUpdaterNativeTabViewController *)container {
    if (container.pluginTabs) {
        return;
    }
    // Native mode: plain page container, no inner tab bar
    // controller at all (beta.13; nested hidden-bar tab
    // controller ghosted stale pages). Four pages switch via
    // a segmented control floating in a capsule above the
    // host tab bar (thumb reach; the top switcher was out of
    // reach and read as a second navigation layer). Content
    // pins to the container edges; the bottom additional
    // safe area clears capsule + host bar.
    LCUpdaterPageContainerViewController *tabs =
        [[LCUpdaterPageContainerViewController alloc] init];
    tabs.restorationIdentifier = @"LCUpdaterRoot";
    tabs.viewControllers = [self makePages];
    tabs.additionalSafeAreaInsets = UIEdgeInsetsZero;
    if (container.initialInternalIndex < tabs.viewControllers.count) {
        tabs.selectedIndex = container.initialInternalIndex;
    }
    container.pluginTabs = tabs;
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    NSMutableArray<UIImage *> *images = [NSMutableArray array];
    for (UIViewController *page in tabs.viewControllers) {
        UIViewController *root = page;
        if ([page isKindOfClass:[UINavigationController class]]) {
            root = [(UINavigationController *)page viewControllers].firstObject ?: page;
        }
        NSString *title = root.tabBarItem.title ?: @"";
        [titles addObject:title];
        // Capsule segments show these icons (selected adds
        // its label); the image carries the title as its
        // accessibility label so VoiceOver reads the page
        // name either way.
        UIImage *image = root.tabBarItem.image
            ?: [UIImage systemImageNamed:@"circle"];
        image.accessibilityLabel = title;
        [images addObject:image];
    }
    UISegmentedControl *switcher =
        [[UISegmentedControl alloc] initWithItems:titles];
    switcher.translatesAutoresizingMaskIntoConstraints = NO;
    // No track of its own: the capsule glass is the only
    // surface. backgroundColor clear alone left the
    // control's gray track material inside the glass (a
    // double surface next to the host tab bar's clear
    // glass), so the track and dividers are cleared with
    // background images and the selected segment carries
    // the host bar's gray-blue pill. Title attributes only
    // cover the no-icon fallback; segments carry images.
    switcher.backgroundColor = [UIColor clearColor];
    // Clip the control's own iOS 26 glass/selection mask
    // to the symmetric pill band (h36, r18);
    // unclipped it painted past the pill on one side.
    switcher.clipsToBounds = YES;
    switcher.layer.cornerRadius = 18;
    switcher.layer.cornerCurve = kCACornerCurveContinuous;
    // Explicit widths (applyTabCapsuleSegmentContent) so
    // the pill view frames exactly over the selected
    // segment.
    switcher.apportionsSegmentWidthsByContent = NO;
    LCUpdaterTabCapsuleApplySwitcherAppearance(
        switcher, container.traitCollection);
    [switcher setTitleTextAttributes:@{
        NSFontAttributeName :
            [UIFont systemFontOfSize:13
                              weight:UIFontWeightMedium],
        NSForegroundColorAttributeName :
            LCUpdaterInkColor(),
    } forState:UIControlStateNormal];
    [switcher setTitleTextAttributes:@{
        NSFontAttributeName :
            [UIFont systemFontOfSize:13
                              weight:UIFontWeightSemibold],
        NSForegroundColorAttributeName :
            LCUpdaterAccentColor(),
    } forState:UIControlStateSelected];
    [switcher addTarget:container
                 action:@selector(pageSwitcherChanged:)
       forControlEvents:UIControlEventValueChanged];
    container.pageSwitcher = switcher;
    container.tabCapsuleTitles = titles;
    container.tabCapsuleImages = images;
    // Capsule: outer view carries the shadow only; one
    // material layer clips inside it — Liquid Glass on
    // iOS 26+ (resolved dynamically like the dock button:
    // the CI SDK predates UIGlassEffect), chrome material
    // with a subtle hairline below that. Frosted tint, no
    // opaque base: a single glass surface like the host
    // tab bar's, switcher insets 2 sides / 4 top-bottom
    // of the 44-high capsule. Width comes from the
    // segment count (196 for four pages), centered and
    // visibly narrower than the
    // host tab bar. Soft diffuse shadow, matching the
    // host bar's float.
    LCUpdaterTabCapsuleView *capsule =
        [[LCUpdaterTabCapsuleView alloc] init];
    capsule.hitTargetView = switcher;
    capsule.translatesAutoresizingMaskIntoConstraints = NO;
    capsule.backgroundColor = [UIColor clearColor];
    // Radius = height/2 exactly (prototype dock
    // border-radius 24 on a 44-high box scales to 22
    // in CSS). 24 continuous here made the glass mask
    // fuller at the corners than the shadow path
    // (radius 22) -- stacked silhouettes read as an
    // asymmetric mask (Hui 2026-12-31).
    capsule.layer.cornerRadius = 22;
    capsule.layer.cornerCurve = kCACornerCurveContinuous;
    capsule.layer.shadowColor = [UIColor blackColor].CGColor;
    // Prototype dock shadow, single layer on the outer
    // capsule only: offset (0,8), blur 24, opacity 0.12.
    // Pill/switcher below carry no shadow of their own
    // (Hui 2026-12-31: selected shadow looked offset —
    // stacked shadows read as a shifted edge).
    capsule.layer.shadowOpacity = 0.12;
    capsule.layer.shadowRadius = 24;
    capsule.layer.shadowOffset = CGSizeMake(0, 8);
    UIVisualEffectView *material = nil;
    if (@available(iOS 26.0, *)) {
        Class glassClass = NSClassFromString(@"UIGlassEffect");
        id effect = glassClass ? [[glassClass alloc] init] : nil;
        if (effect) {
            // Non-interactive glass: interactive glass
            // re-samples/deforms against the backdrop on
            // touch, extra compositor work over a scrolling
            // list (Hui lag report 2026-12-26, CPU metrics
            // clean). The switcher's own selection pill is
            // the press feedback; tint/look unchanged.
            if ([effect respondsToSelector:
                            @selector(setIsInteractive:)]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(
                    effect, @selector(setIsInteractive:), NO);
            }
            // Frost the glass: untinted regular glass over a
            // clear segmented track let list text/icons bleed
            // through almost unblurred (Hui video 2026-12-26),
            // unlike the host bar's frosted pill. A dynamic
            // background tint keeps the glass read while
            // knocking the bleed down.
            if ([effect respondsToSelector:
                            @selector(setTintColor:)]) {
                UIColor *tint = [LCUpdaterSurfaceColor()
                    colorWithAlphaComponent:0.72];
                ((void (*)(id, SEL, id))objc_msgSend)(
                    effect, @selector(setTintColor:), tint);
            }
            material = [[UIVisualEffectView alloc]
                initWithEffect:effect];
        }
    }
    if (!material) {
        material = [[UIVisualEffectView alloc]
            initWithEffect:[UIBlurEffect
                effectWithStyle:
                    UIBlurEffectStyleSystemChromeMaterial]];
    }
    // Prototype dock border on every path: glass alone
    // leaves a one-sided specular edge as the only
    // outline (asymmetric mask read).
    capsule.layer.borderWidth =
        1.0 / UIScreen.mainScreen.scale;
    capsule.layer.borderColor =
        LCUpdaterTabCapsuleBorderColor().CGColor;
    material.translatesAutoresizingMaskIntoConstraints = NO;
    // White frosted base (deep gray in dark) under the
    // blur/glass so the capsule reads white, not clear.
    // Near-prototype base (dock bg .94): a thinner base
    // let backdrop content bleed unevenly through the
    // glass, one side darker than the other.
    material.backgroundColor = [LCUpdaterSurfaceColor()
        colorWithAlphaComponent:0.85];
    material.layer.cornerRadius = 22;
    material.layer.cornerCurve = kCACornerCurveContinuous;
    material.clipsToBounds = YES;
    [capsule addSubview:material];
    // Selected pill: our own rounded view behind the
    // switcher (the control's selected painting is a
    // square-cornered rectangle on iOS 26). Dynamic color
    // follows appearance flips without re-rendering.
    // Pill/switcher/badges hang off the capsule, NOT
    // material.contentView: on iOS 26 glass the content
    // view's frame is not guaranteed to equal the
    // material bounds, and any offset there shifted
    // pill + icons together right while the capsule
    // stayed centered (Hui 2026-12-31, centers
    // 27/75/124/172 vs prototype 26/74/122/170, pill
    // right inset small). Capsule coords are the
    // prototype coords.
    UIView *pill = [[UIView alloc] init];
    pill.backgroundColor =
        LCUpdaterTabCapsuleSelectedPillColor();
    pill.layer.cornerRadius = 18;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.layer.shadowOpacity = 0;
    switcher.layer.shadowOpacity = 0;
    pill.userInteractionEnabled = NO;
    pill.accessibilityElementsHidden = YES;
    [capsule addSubview:pill];
    [capsule addSubview:switcher];
    // Per-segment badges above the switcher (host tab bar
    // style: red pill, white count). Non-interactive; the
    // count rides the segment image's accessibility label.
    NSMutableArray<UILabel *> *badgeLabels =
        [NSMutableArray array];
    for (NSUInteger i = 0; i < titles.count; i++) {
        UILabel *badge = [[UILabel alloc] init];
        badge.backgroundColor = LCUpdaterDangerColor();
        badge.textColor = [UIColor whiteColor];
        badge.font = [UIFont systemFontOfSize:10
                                       weight:UIFontWeightBold];
        badge.textAlignment = NSTextAlignmentCenter;
        badge.clipsToBounds = YES;
        badge.userInteractionEnabled = NO;
        badge.accessibilityElementsHidden = YES;
        badge.hidden = YES;
        [capsule addSubview:badge];
        [badgeLabels addObject:badge];
    }
    container.tabCapsuleBadgeLabels = badgeLabels;
    container.tabCapsulePillView = pill;
    container.tabCapsuleView = capsule;
    // Register / publish globals only when already in a
    // window. Embedding happens pre-attach (retained
    // Sources page, dock closed, language rebuild): an
    // off-window embed used to steal the capsule
    // registry + scroll handler from the visible
    // sibling and overwrite the global batch/scroll
    // hidden flags with this container's stale values.
    // viewWillAppear re-registers all four on entry,
    // and didMoveToWindow re-registers the capsule.
    if (container.isViewLoaded && container.view.window) {
        LCUpdaterRegisterTabCapsuleView(capsule);
        LCUpdaterRegisterTabCapsuleScrollHandler(container);
        LCUpdaterSetTabCapsuleHiddenForBatchBar(
            container.tabCapsuleHiddenForBatchBar);
        LCUpdaterSetTabCapsuleScrollHidden(
            container.tabCapsuleScrollHidden);
    }
    // Detail push/pop drives capsule visibility; no other
    // code owns these navigation delegates.
    for (UIViewController *page in tabs.viewControllers) {
        if ([page isKindOfClass:[UINavigationController class]]) {
            [(UINavigationController *)page setDelegate:container];
        }
    }
    // Tweaks "+" lives beside its search field (beta.15, like
    // Browse), not in the switcher row.
    [container addChildViewController:tabs];
    tabs.view.translatesAutoresizingMaskIntoConstraints = NO;
    [container.view addSubview:tabs.view];
    [container.view addSubview:capsule];
    NSLayoutConstraint *capsuleBottom = [capsule.bottomAnchor
        constraintEqualToAnchor:container.view.bottomAnchor
                       constant:-12];
    container.tabCapsuleBottomConstraint = capsuleBottom;
    NSLayoutConstraint *capsuleWidth = [capsule.widthAnchor
        constraintEqualToConstant:
            (CGFloat)LCUpdaterTabCapsuleWidth(titles.count)];
    capsuleWidth.priority = UILayoutPriorityRequired;
    NSLayoutConstraint *capsuleHeight = [capsule.heightAnchor
        constraintEqualToConstant:
            (CGFloat)LCUpdaterTabCapsuleHeight];
    [NSLayoutConstraint activateConstraints:@[
        [tabs.view.topAnchor
            constraintEqualToAnchor:container.view.topAnchor],
        [tabs.view.leadingAnchor
            constraintEqualToAnchor:container.view.leadingAnchor],
        [tabs.view.trailingAnchor
            constraintEqualToAnchor:container.view.trailingAnchor],
        [tabs.view.bottomAnchor
            constraintEqualToAnchor:container.view.bottomAnchor],
        [capsule.centerXAnchor
            constraintEqualToAnchor:container.view.centerXAnchor],
        [capsule.leadingAnchor
            constraintGreaterThanOrEqualToAnchor:
                container.view.leadingAnchor
                                        constant:16],
        [capsule.trailingAnchor
            constraintLessThanOrEqualToAnchor:
                container.view.trailingAnchor
                                     constant:-16],
        capsuleWidth,
        capsuleHeight,
        capsuleBottom,
        [material.topAnchor
            constraintEqualToAnchor:capsule.topAnchor],
        [material.leadingAnchor
            constraintEqualToAnchor:capsule.leadingAnchor],
        [material.trailingAnchor
            constraintEqualToAnchor:capsule.trailingAnchor],
        [material.bottomAnchor
            constraintEqualToAnchor:capsule.bottomAnchor],
        [switcher.topAnchor
            constraintEqualToAnchor:capsule.topAnchor
                           constant:4],
        // Switcher inset 2 each side: 48pt segments
        // (slot 44 + gap 4) land slot centers on the
        // prototype (26/74/122/170 at four), slot
        // inset 4 from each capsule edge.
        [switcher.leadingAnchor
            constraintEqualToAnchor:
                capsule.leadingAnchor
                           constant:2],
        [switcher.trailingAnchor
            constraintEqualToAnchor:
                capsule.trailingAnchor
                           constant:-2],
        [switcher.bottomAnchor
            constraintEqualToAnchor:
                capsule.bottomAnchor
                           constant:-4],
    ]];
    [tabs didMoveToParentViewController:container];
    [container observePluginTabs];
    [container syncPageSwitcher];
    [self updateBadgeLabel];
    [self prepareManagerForDisplay:tabs];
    _nativePreparedForSelection = YES;
}

- (void)syncNativeTab {
    if (![NSThread isMainThread] || _nativeSyncInProgress) {
        return;
    }
    _nativeSyncInProgress = YES;
    @try {
        // Entry is locked to Sources Overlay (plain or Hide
        // Tweaks): keep the Hide Tweaks hot-path flag in step
        // with the mode, install its setter/selection hooks
        // when hiding, then reconcile the overlay. Plain
        // overlay passes host setters through untouched.
        BOOL hideTweaks =
            LCUpdaterSourcesOverlayHideTweaksEnabled();
        atomic_store_explicit(&LCUpdaterHideTweaksActiveFlag,
                              hideTweaks, memory_order_relaxed);
        if (hideTweaks) {
            LCUpdaterInstallNativeTabSwizzle();
            if (_hostTabBarController) {
                LCUpdaterInstallSelectionGuardForHostClass(
                    [_hostTabBarController class]);
            }
        }
        [self syncSourcesOverlay];
    } @finally {
        _nativeSyncInProgress = NO;
    }
}

#pragma mark - Sources Overlay entry

// No tab is injected and (plain variant) no selection
// setter is redirected: the plugin container becomes a
// child view controller of the host's own Sources page,
// covering it with an opaque view. The host (SwiftUI
// TabView) keeps owning tab selection, so foreground
// return cannot flash Apps. Detaching restores the native
// Sources page (nav items / search / badge) verbatim. If
// no Sources page exists (secondary LiveContainer) the
// dock fallback is the entry. The Hide Tweaks variant
// additionally filters the host Tweaks tab out through
// the hook adapter + reconcile below.

/// Index of the host Sources tab across representations:
/// [UITab] titles first (SwiftUI vc==0 host), then
/// viewControllers, then tab-bar items. NSNotFound when no
/// Sources tab is identifiable.
- (NSUInteger)sourcesOverlayIndexForHost:
    (UITabBarController *)host {
    if (!host) {
        return NSNotFound;
    }
    NSUInteger index =
        [self sourcesIndexInNativeTabs:
            [self nativeTabsOfHost:host]];
    if (index != NSNotFound) {
        return index;
    }
    index = [self sourcesIndexInControllers:
        host.viewControllers];
    if (index != NSNotFound) {
        return index;
    }
    NSArray<UITabBarItem *> *items = host.tabBar.items;
    for (NSUInteger i = 0; i < items.count; i++) {
        if ([self isSourcesNativeTabTitle:items[i].title]) {
            return i;
        }
    }
    return NSNotFound;
}

/// Host selected tab index across representations, or -1.
/// selectedTab (UITab) wins, then the tab bar's selected
/// item, then selectedIndex for a real UIKit tab list
/// (meaningless on a vc==0 SwiftUI host).
- (NSInteger)sourcesOverlaySelectedIndexForHost:
    (UITabBarController *)host {
    if (!host) {
        return -1;
    }
    NSArray *tabs = [self nativeTabsOfHost:host];
    id selectedTab = [self selectedNativeTabOfHost:host];
    if (selectedTab && tabs.count > 0) {
        NSUInteger index = [tabs indexOfObject:selectedTab];
        if (index != NSNotFound) {
            return (NSInteger)index;
        }
    }
    UITabBarItem *item = host.tabBar.selectedItem;
    if (item && host.tabBar.items.count > 0) {
        NSUInteger index =
            [host.tabBar.items indexOfObject:item];
        if (index != NSNotFound) {
            return (NSInteger)index;
        }
    }
    if (host.viewControllers.count > 0 &&
        host.selectedIndex != NSNotFound) {
        return (NSInteger)host.selectedIndex;
    }
    return -1;
}

/// Move host selection off the Sources tab (close / install
/// handoff): first tab that is not Sources, preferring the
/// previously recorded host tab when it is not Sources.
/// Returns whether selection verifiably left Sources (or
/// was already elsewhere), so close/install callers can
/// fall back instead of leaving a dead button.
- (BOOL)selectHostTabAwayFromSources {
    UITabBarController *host = _hostTabBarController;
    if (!host) {
        return NO;
    }
    NSUInteger sourcesIndex =
        [self sourcesOverlayIndexForHost:host];
    if (sourcesIndex == NSNotFound) {
        return NO;
    }
    if ([self sourcesOverlaySelectedIndexForHost:host] !=
        (NSInteger)sourcesIndex) {
        return YES; // already off Sources
    }
    NSArray *tabs = [self nativeTabsOfHost:host];
    if (tabs.count > 1) {
        id target = nil;
        if (_lastHostUITab &&
            [tabs containsObject:_lastHostUITab] &&
            [tabs indexOfObject:_lastHostUITab] !=
                sourcesIndex) {
            target = _lastHostUITab;
        } else {
            for (NSUInteger i = 0; i < tabs.count; i++) {
                if (i != sourcesIndex) {
                    target = tabs[i];
                    break;
                }
            }
        }
        if (!target) {
            return NO;
        }
        [self setSelectedNativeTab:target forHost:host];
        return [self selectedNativeTabOfHost:host] == target ||
            [self sourcesOverlaySelectedIndexForHost:host] !=
                (NSInteger)sourcesIndex;
    }
    if (host.viewControllers.count > 1) {
        for (NSUInteger i = 0;
             i < host.viewControllers.count; i++) {
            if (i != sourcesIndex &&
                host.viewControllers[i] !=
                    (UIViewController *)_nativeTabContainer) {
                host.selectedIndex = i;
                return host.selectedIndex == i;
            }
        }
        return NO;
    }
    NSArray<UITabBarItem *> *items = host.tabBar.items;
    if (items.count > 1) {
        for (NSUInteger i = 0; i < items.count; i++) {
            if (i != sourcesIndex) {
                host.tabBar.selectedItem = items[i];
                return host.tabBar.selectedItem == items[i];
            }
        }
    }
    return NO;
}

- (void)logSourcesOverlayDiag:(NSString *)signature {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - _lastSourcesOverlayDiagLog < 10.0 ||
        [signature isEqualToString:
            _lastSourcesOverlayDiagSignature]) {
        return;
    }
    _lastSourcesOverlayDiagLog = now;
    _lastSourcesOverlayDiagSignature = signature;
    LCLogDebug(@"Sources overlay diag: %@", signature);
}

/// Never attach to our own controllers, the modal manager,
/// a tab bar controller, or a presented (sheet) subtree.
- (BOOL)isOwnSourcesOverlayCandidate:
    (UIViewController *)controller {
    if (!controller ||
        controller == (UIViewController *)_nativeTabContainer ||
        controller == (UIViewController *)_modalTabController ||
        [controller isKindOfClass:[UITabBarController class]] ||
        [controller isKindOfClass:
            [LCUpdaterNativeTabViewController class]] ||
        [controller.restorationIdentifier
            isEqualToString:@"LCUpdaterRoot"] ||
        [controller.restorationIdentifier
            isEqualToString:@"LCUpdaterNativeTab"]) {
        return YES;
    }
    for (UIViewController *ancestor = controller;
         ancestor; ancestor = ancestor.parentViewController) {
        if (ancestor ==
                (UIViewController *)_nativeTabContainer ||
            ancestor == (UIViewController *)_modalTabController ||
            ancestor.presentingViewController) {
            return YES;
        }
    }
    return NO;
}

/// Attach target for a tab-page controller: a navigation
/// controller unwraps to its root page, so a pushed native
/// detail still covers the overlay and Back returns to it.
- (UIViewController *)sourcesOverlayAttachTargetFor:
    (UIViewController *)controller {
    if ([controller isKindOfClass:
            [UINavigationController class]]) {
        UIViewController *root =
            ((UINavigationController *)controller)
                .viewControllers.firstObject;
        return root ?: controller;
    }
    return controller;
}

/// Bounded child-controller search for a title-identified
/// Sources page (retained by SwiftUI even when another tab
/// is selected, which lets us pre-attach with no flash on
/// the first Sources tap). Prefer an in-window candidate,
/// then the shallowest.
- (void)collectSourcesOverlayCandidatesIn:
    (UIViewController *)controller
    into:(NSMutableArray<UIViewController *> *)out
    depth:(NSUInteger)depth
    budget:(NSUInteger *)budget {
    if (!controller || depth > 12 || *budget == 0) {
        return;
    }
    (*budget)--;
    // Prune only our own subtree / presented sheets; tab
    // bar and navigation controllers are containers to
    // descend through, never candidates themselves.
    if (controller ==
            (UIViewController *)_nativeTabContainer ||
        controller == (UIViewController *)_modalTabController ||
        [controller.restorationIdentifier
            isEqualToString:@"LCUpdaterRoot"] ||
        [controller.restorationIdentifier
            isEqualToString:@"LCUpdaterNativeTab"] ||
        controller.presentingViewController) {
        return;
    }
    if (![controller isKindOfClass:[UITabBarController class]] &&
        ![controller isKindOfClass:
            [UINavigationController class]] &&
        [self isSourcesHostController:controller]) {
        UIViewController *target =
            [self sourcesOverlayAttachTargetFor:controller];
        if (![self isOwnSourcesOverlayCandidate:target] &&
            ![out containsObject:target]) {
            [out addObject:target];
        }
    }
    for (UIViewController *child in
         controller.childViewControllers) {
        [self collectSourcesOverlayCandidatesIn:child
                                           into:out
                                          depth:depth + 1
                                         budget:budget];
        if (*budget == 0) {
            return;
        }
    }
}

/// Discover the host Sources page controller. Order:
/// 1. viewControllers[sourcesIndex] (real UIKit tab list);
/// 2. the selected page when Sources is selected (the
///    selected hosting controller IS the Sources page even
///    when its title is unreadable — SwiftUI vc==0 host);
/// 3. title-identified retained page in the child tree.
- (UIViewController *)findSourcesOverlayHostControllerForHost:
    (UITabBarController *)host
    sourcesIndex:(NSUInteger)sourcesIndex
    selectedIndex:(NSInteger)selectedIndex {
    if (sourcesIndex < host.viewControllers.count) {
        UIViewController *target =
            [self sourcesOverlayAttachTargetFor:
                host.viewControllers[sourcesIndex]];
        if (![self isOwnSourcesOverlayCandidate:target]) {
            return target;
        }
    }
    if (selectedIndex == (NSInteger)sourcesIndex) {
        UIViewController *selected = host.selectedViewController;
        if (selected && selected != host) {
            UIViewController *target =
                [self sourcesOverlayAttachTargetFor:selected];
            if (![self isOwnSourcesOverlayCandidate:target] &&
                target.isViewLoaded && target.view.window) {
                return target;
            }
        }
        // Selected-hosting fallback, restricted to the
        // host's own window: scanning every scene window
        // attached the overlay to another window's current
        // page (secondary LiveContainer) while the
        // recorded host's Sources page stayed native.
        // A hosting page that belongs to a different tab
        // bar is likewise not this host's Sources page.
        UIWindow *hostWindow = host.isViewLoaded
            ? host.view.window : nil;
        if (hostWindow && !hostWindow.hidden &&
            hostWindow.windowLevel == UIWindowLevelNormal &&
            hostWindow.rootViewController) {
            UIViewController *hosting =
                LCUpdaterFindSelectedHostingController(
                    hostWindow.rootViewController, NULL);
            UITabBarController *owner =
                hosting.tabBarController;
            if (hosting &&
                (!owner || owner == host) &&
                ![self isOwnSourcesOverlayCandidate:hosting] &&
                hosting.isViewLoaded &&
                hosting.view.window == hostWindow) {
                return hosting;
            }
        }
    }
    NSMutableArray<UIViewController *> *candidates =
        [NSMutableArray array];
    NSUInteger budget = 4096;
    [self collectSourcesOverlayCandidatesIn:host
                                       into:candidates
                                      depth:0
                                     budget:&budget];
    if (candidates.count == 0) {
        // Same window restriction as the hosting fallback
        // above: only the host's own window root is
        // searched for a page hosted beside the bar.
        UIWindow *hostWindow = host.isViewLoaded
            ? host.view.window : nil;
        if (hostWindow && !hostWindow.hidden &&
            hostWindow.windowLevel == UIWindowLevelNormal &&
            hostWindow.rootViewController) {
            [self collectSourcesOverlayCandidatesIn:
                      hostWindow.rootViewController
                                               into:candidates
                                              depth:0
                                             budget:&budget];
        }
    }
    UIWindow *hostWindow = host.isViewLoaded
        ? host.view.window : nil;
    UIViewController *best = nil;
    for (UIViewController *candidate in candidates) {
        if (!candidate.isViewLoaded) {
            continue;
        }
        // A candidate on screen in a different window, or
        // owned by a different tab bar, is another
        // window's/bar's page — never attach to it. A
        // retained off-window candidate stays eligible.
        if (candidate.view.window &&
            candidate.view.window != hostWindow) {
            continue;
        }
        UITabBarController *owner =
            candidate.tabBarController;
        if (owner && owner != host) {
            continue;
        }
        if (candidate.view.window) {
            return candidate; // in host window wins outright
        }
        if (!best) {
            best = candidate;
        }
    }
    return best;
}

/// Same page subtree: equal, or one is the other's
/// controller ancestor (nav stack vs its root page,
/// hosting controller vs the page inside it).
- (BOOL)controller:(UIViewController *)a
    isRelatedToController:(UIViewController *)b {
    if (!a || !b) {
        return NO;
    }
    for (UIViewController *ancestor = a; ancestor;
         ancestor = ancestor.parentViewController) {
        if (ancestor == b) {
            return YES;
        }
    }
    for (UIViewController *ancestor = b; ancestor;
         ancestor = ancestor.parentViewController) {
        if (ancestor == a) {
            return YES;
        }
    }
    return NO;
}

/// Still the live Sources page of the CURRENT host.
/// Every sync re-verifies, with no short-circuit:
/// 1. the recorded host itself is still structurally
///    live — in the active scene's normal window under
///    its root, no presented ancestor. A discarded host
///    retained by SwiftUI fails here even though the
///    candidate's ancestry still reaches it; trusting
///    that ancestry kept the overlay on an invisible
///    old page and the entry was lost with no fallback.
/// 2. the candidate is still the host's Sources page:
///    with a real viewControllers list it must be the
///    current Sources entry's subtree (a same-host page
///    replacement invalidates the old candidate); in
///    the vc==0 SwiftUI shape, while Sources is selected
///    it must be on screen in the host's window under
///    the root view or the selected page's subtree,
///    and while another tab shows it may be the
///    retained pre-attached page (host ancestry / view
///    ancestry / host window), re-verified on selection.
- (BOOL)sourcesOverlayCandidateStillValid:
    (UIViewController *)candidate
    host:(UITabBarController *)host {
    if (!candidate || !host || !_nativeTabContainer ||
        _nativeTabContainer.parentViewController != candidate ||
        !candidate.isViewLoaded ||
        ![self isStructurallyValidNativeHost:host]) {
        return NO;
    }
    for (UIViewController *ancestor = candidate;
         ancestor; ancestor = ancestor.parentViewController) {
        if (ancestor.presentingViewController) {
            return NO;
        }
    }
    NSUInteger sourcesIndex =
        [self sourcesOverlayIndexForHost:host];
    if (sourcesIndex == NSNotFound) {
        return NO; // no Sources entry on this host anymore
    }
    if (sourcesIndex < host.viewControllers.count) {
        UIViewController *current =
            [self sourcesOverlayAttachTargetFor:
                host.viewControllers[sourcesIndex]];
        return [self controller:candidate
            isRelatedToController:current] ||
            [self controller:candidate
                isRelatedToController:
                    host.viewControllers[sourcesIndex]];
    }
    NSInteger selectedIndex =
        [self sourcesOverlaySelectedIndexForHost:host];
    UIWindow *hostWindow = host.view.window;
    UIViewController *root = hostWindow.rootViewController;
    BOOL inHostWindowUnderRoot =
        candidate.view.window == hostWindow &&
        root.isViewLoaded &&
        [candidate.view isDescendantOfView:root.view];
    if (selectedIndex == (NSInteger)sourcesIndex) {
        return inHostWindowUnderRoot ||
            [self controller:candidate
                isRelatedToController:
                    host.selectedViewController];
    }
    // Another tab selected: retained pre-attach page.
    if ([self controller:candidate
            isRelatedToController:host] ||
        inHostWindowUnderRoot) {
        return YES;
    }
    return [candidate.view isDescendantOfView:host.view];
}

/// First navigation controller at or below the candidate
/// (SwiftUI NavigationStack inside the hosting controller),
/// bounded. The candidate's own navigationController (an
/// ancestor nav) is handled by the caller.
- (UINavigationController *)sourcesOverlayNavControllerBelow:
    (UIViewController *)controller
    depth:(NSUInteger)depth {
    if (!controller || depth > 6) {
        return nil;
    }
    if ([controller isKindOfClass:
            [UINavigationController class]]) {
        return (UINavigationController *)controller;
    }
    for (UIViewController *child in
         controller.childViewControllers) {
        if (child ==
            (UIViewController *)_nativeTabContainer) {
            continue;
        }
        UINavigationController *found =
            [self sourcesOverlayNavControllerBelow:child
                                             depth:depth + 1];
        if (found) {
            return found;
        }
    }
    return nil;
}

/// Hide the native Sources chrome above the overlay: nav
/// bar items + search on the page's navigationItem, and the
/// whole nav bar when it belongs to this tab's own stack
/// (descendant of the host tab bar, single page showing).
/// Originals are saved once per owner and restored verbatim
/// on detach; SwiftUI re-adding items is re-cleared each
/// poll without overwriting the saved originals. The title
/// is left alone when the bar itself stays visible.
- (void)hideSourcesOverlayChromeForController:
    (UIViewController *)candidate
    host:(UITabBarController *)host {
    UINavigationController *nav =
        candidate.navigationController ?:
        [self sourcesOverlayNavControllerBelow:candidate
                                         depth:0];
    // SwiftUI toolbar/search attach to the nav stack's root
    // page item, which may be below the hosting candidate.
    UIViewController *owner = candidate;
    if (nav && nav.viewControllers.count <= 1 &&
        nav.topViewController &&
        nav.topViewController != candidate) {
        for (UIViewController *ancestor = nav;
             ancestor; ancestor = ancestor.parentViewController) {
            if (ancestor == candidate) {
                owner = nav.topViewController;
                break;
            }
        }
    }
    if (_sourcesOverlayNavItemOwner != owner) {
        [self restoreSourcesOverlayChrome];
        _sourcesOverlayNavItemOwner = owner;
        UINavigationItem *item = owner.navigationItem;
        _savedSourcesLeftItems = item.leftBarButtonItems;
        _savedSourcesRightItems = item.rightBarButtonItems;
        _savedSourcesSearchController = item.searchController;
        _savedSourcesHidesBackButton = item.hidesBackButton;
    }
    UINavigationItem *item = owner.navigationItem;
    if (item.leftBarButtonItems.count > 0) {
        item.leftBarButtonItems = nil;
    }
    if (item.rightBarButtonItems.count > 0) {
        item.rightBarButtonItems = nil;
    }
    if (item.searchController) {
        item.searchController = nil;
    }
    if (!item.hidesBackButton) {
        item.hidesBackButton = YES;
    }
    BOOL navIsTabLocal = NO;
    if (nav) {
        for (UIViewController *ancestor = nav;
             ancestor; ancestor = ancestor.parentViewController) {
            if (ancestor == host) {
                navIsTabLocal = YES;
                break;
            }
        }
        // Candidate inside the nav stack also proves locality
        // when SwiftUI keeps the nav out of the child tree.
        if (!navIsTabLocal &&
            [nav.viewControllers containsObject:candidate]) {
            navIsTabLocal = YES;
        }
    }
    if (!nav || !navIsTabLocal) {
        // Locality lost (nav gone or no longer this tab's
        // stack): a nav bar we hid earlier must come back
        // now, not at detach — the owner may be unchanged,
        // so no other restore path fires and the native
        // page/detail stays bar-less.
        [self restoreSourcesOverlayNavBar];
        return;
    }
    if (_sourcesOverlayNavController != nav) {
        [self restoreSourcesOverlayNavBar];
        _sourcesOverlayNavController = nav;
        _savedSourcesNavBarHidden = nav.isNavigationBarHidden;
        _sourcesOverlayNavBarHiddenByUs = NO;
    }
    // Only while the root page shows: a pushed native detail
    // needs its bar (and Back) back.
    BOOL rootShowing = nav.viewControllers.count <= 1 ||
        nav.topViewController == candidate ||
        nav.topViewController == owner ||
        nav.topViewController ==
            nav.viewControllers.firstObject;
    if (rootShowing && !nav.isNavigationBarHidden) {
        [nav setNavigationBarHidden:YES animated:NO];
        _sourcesOverlayNavBarHiddenByUs = YES;
    } else if (!rootShowing &&
               _sourcesOverlayNavBarHiddenByUs) {
        [nav setNavigationBarHidden:_savedSourcesNavBarHidden
                           animated:NO];
        _sourcesOverlayNavBarHiddenByUs = NO;
    }
}

- (void)restoreSourcesOverlayNavBar {
    if (_sourcesOverlayNavController &&
        _sourcesOverlayNavBarHiddenByUs) {
        [_sourcesOverlayNavController
            setNavigationBarHidden:_savedSourcesNavBarHidden
                          animated:NO];
    }
    _sourcesOverlayNavController = nil;
    _sourcesOverlayNavBarHiddenByUs = NO;
    _savedSourcesNavBarHidden = NO;
}

- (void)restoreSourcesOverlayChrome {
    UIViewController *owner = _sourcesOverlayNavItemOwner;
    if (owner) {
        UINavigationItem *item = owner.navigationItem;
        item.leftBarButtonItems = _savedSourcesLeftItems;
        item.rightBarButtonItems = _savedSourcesRightItems;
        item.searchController = _savedSourcesSearchController;
        item.hidesBackButton = _savedSourcesHidesBackButton;
    }
    _sourcesOverlayNavItemOwner = nil;
    _savedSourcesLeftItems = nil;
    _savedSourcesRightItems = nil;
    _savedSourcesSearchController = nil;
    _savedSourcesHidesBackButton = NO;
    [self restoreSourcesOverlayNavBar];
}

/// Official badge API (LiveContainer 527ea7e):
/// LCUITweakHelper +setBadge:forTab:, nil clears.
/// Probed per badge update, never assumed from the
/// registration API's presence.
- (BOOL)officialHostTabBadgeSupported {
    Class helper = objc_getClass("LCUITweakHelper");
    return helper && [helper respondsToSelector:
        NSSelectorFromString(@"setBadge:forTab:")];
}

/// Send the current total through the official badge
/// API when supported. Returns YES when the official
/// path owns the badge (overlay label hidden, cached
/// button dropped, caller must not run the overlay);
/// NO to fall back to the badge-only overlay. The same
/// value is never re-sent: badge ticks re-asserting into
/// a SwiftUI host can rebuild its tab bar.
- (BOOL)applyOfficialHostTabBadgeIfSupported {
    if (!LCUpdaterHostTabRegistered() ||
        ![self officialHostTabBadgeSupported]) {
        return NO;
    }
    NSString *value = _lastBadgeTotal > 0
        ? [NSString stringWithFormat:@"%lu",
              (unsigned long)_lastBadgeTotal]
        : nil;
    if (!_officialBadgeApplied ||
        (![_officialBadgeAppliedValue isEqualToString:value] &&
         (_officialBadgeAppliedValue || value))) {
        Class helper = objc_getClass("LCUITweakHelper");
        SEL sel = NSSelectorFromString(@"setBadge:forTab:");
        @try {
            ((void (*)(id, SEL, id, id))objc_msgSend)(
                helper, sel, value, @"lcappupdater");
        } @catch (NSException *exception) {
            LCLogDebug(@"BadgeOverlay path=official "
                         @"setBadge failed: %@, overlay "
                         @"fallback", exception);
            _officialBadgeApplied = NO;
            _officialBadgeAppliedValue = nil;
            return NO;
        }
        _officialBadgeApplied = YES;
        _officialBadgeAppliedValue = value;
        LCLogDebug(@"BadgeOverlay path=official "
                     @"value=%@", value ?: @"<nil>");
    }
    _hostTabBadge.hidden = YES;
    [_hostTabBadge removeFromSuperview];
    _hostTabBadgeButton = nil;
    _hostTabBadgeButtonTabBar = nil;
    return YES;
}

/// Our official tab's index in the host, by identity —
/// never by the title "Update", which a same-named host
/// or plugin tab would also match. Strong identity, in
/// order: UITab identifier == registration tag, the tab's
/// controller being one of our official containers, the
/// distinctive tabBarItem tag. Weak structural fallback:
/// exactly one slot whose title is not a known host tab
/// (Apps/Sources/Tweaks/Settings) while at least two
/// known slots anchor the bar — that slot can only be
/// the registered plugin tab. Two unknown slots (another
/// plugin tab) is ambiguous: NSNotFound, no badge.
/// The returned count is the representation's tab count;
/// when tabBar.items is populated the candidate must
/// match its count, or index->button mapping is a guess.
- (NSUInteger)officialTabIndexForHost:
    (UITabBarController * _Nullable)host
    count:(NSUInteger * _Nullable)countOut
    method:(NSString * _Nullable * _Nullable)methodOut {
    if (countOut) { *countOut = 0; }
    if (methodOut) { *methodOut = nil; }
    if (!host) {
        return NSNotFound;
    }
    NSUInteger itemCount = host.tabBar.items.count;
    // Candidate: index, count, method, strength.
    __block NSUInteger bestIndex = NSNotFound;
    __block NSUInteger bestCount = 0;
    __block NSString *bestMethod = nil;
    __block NSInteger bestStrength = -1;
    void (^consider)(NSUInteger, NSUInteger, NSString *,
                     NSInteger) =
        ^(NSUInteger index, NSUInteger count,
          NSString *method, NSInteger strength) {
            if (index == NSNotFound || count == 0 ||
                index >= count) {
                return;
            }
            if (itemCount > 0 && count != itemCount) {
                return;
            }
            if (strength > bestStrength) {
                bestIndex = index;
                bestCount = count;
                bestMethod = method;
                bestStrength = strength;
            }
        };
    NSArray *tabs = [self nativeTabsOfHost:host];
    if (tabs.count) {
        SEL identifierSel =
            NSSelectorFromString(@"identifier");
        NSUInteger identifierMatches = 0;
        NSUInteger identifierIndex = NSNotFound;
        NSUInteger controllerMatches = 0;
        NSUInteger controllerIndex = NSNotFound;
        NSMutableArray<NSString *> *titles =
            [NSMutableArray array];
        for (NSUInteger i = 0; i < tabs.count; i++) {
            id tab = tabs[i];
            id identifier =
                [tab respondsToSelector:identifierSel]
                    ? ((id (*)(id, SEL))objc_msgSend)(
                          tab, identifierSel)
                    : nil;
            if ([identifier isKindOfClass:[NSString class]] &&
                [identifier isEqualToString:@"lcappupdater"]) {
                identifierMatches++;
                identifierIndex = i;
            }
            UIViewController *controller =
                [self controllerOfNativeTab:tab];
            if (controller &&
                [self nativeContainerForController:
                    controller]) {
                controllerMatches++;
                controllerIndex = i;
            }
            [titles addObject:
                [self nativeTabTitleOfTab:tab] ?: @""];
        }
        if (identifierMatches == 1) {
            consider(identifierIndex, tabs.count,
                     @"tab-identifier", 3);
        }
        if (controllerMatches == 1) {
            consider(controllerIndex, tabs.count,
                     @"tab-controller", 3);
        }
        // Structural: unique unknown slot among knowns.
        NSUInteger known = 0;
        NSUInteger unknown = 0;
        NSUInteger unknownIndex = NSNotFound;
        for (NSUInteger i = 0; i < titles.count; i++) {
            if ([self canonicalNativeHostTitle:titles[i]]) {
                known++;
            } else {
                unknown++;
                unknownIndex = i;
            }
        }
        if (known >= 2 && unknown == 1) {
            consider(unknownIndex, tabs.count,
                     @"unique-unknown-slot", 1);
        }
    }
    NSArray<UIViewController *> *controllers =
        host.viewControllers;
    if (controllers.count) {
        NSUInteger matches = 0;
        NSUInteger matchIndex = NSNotFound;
        for (NSUInteger i = 0; i < controllers.count; i++) {
            if ([self nativeContainerForController:
                    controllers[i]]) {
                matches++;
                matchIndex = i;
            }
        }
        if (matches == 1) {
            consider(matchIndex, controllers.count,
                     @"controller", 3);
        }
    }
    NSArray<UITabBarItem *> *items = host.tabBar.items;
    if (items.count) {
        NSUInteger tagMatches = 0;
        NSUInteger tagIndex = NSNotFound;
        NSUInteger known = 0;
        NSUInteger unknown = 0;
        NSUInteger unknownIndex = NSNotFound;
        for (NSUInteger i = 0; i < items.count; i++) {
            if (items[i].tag == LCUpdaterNativeTabItemTag) {
                tagMatches++;
                tagIndex = i;
            }
            if ([self canonicalNativeHostTitle:items[i].title]) {
                known++;
            } else {
                unknown++;
                unknownIndex = i;
            }
        }
        if (tagMatches == 1) {
            consider(tagIndex, items.count, @"item-tag", 2);
        }
        if (known >= 2 && unknown == 1) {
            consider(unknownIndex, items.count,
                     @"unique-unknown-item", 1);
        }
    }
    if (bestIndex != NSNotFound) {
        if (countOut) { *countOut = bestCount; }
        if (methodOut) { *methodOut = bestMethod; }
    }
    return bestIndex;
}

/// Badge-only overlay on the official Update tab, the
/// fallback when the host has no setBadge:forTab: API:
/// pin a small red label over the tab item's frame.
/// Count is the same _lastBadgeTotal as the internal
/// capsule badge. The slot is located by identity (see
/// officialTabIndexForHost), never by title; the button
/// is cached across timer ticks and the tab-bar subtree
/// is rescanned only when the cache stops validating.
/// Any miss (tab hidden, ambiguous slot, sheet up, count
/// zero) hides the label — never guess a position.
- (void)syncHostTabBadge {
    // Throttled diagnostic: log only on reason/count change.
    static NSString *lastBadgeLog;
    void (^badgeLog)(NSString *) = ^(NSString *line) {
        if (![line isEqualToString:lastBadgeLog]) {
            lastBadgeLog = [line copy];
            LCLogDebug(@"BadgeOverlay %@", line);
        }
    };
    _lastHostBadgeSync =
        [NSDate timeIntervalSinceReferenceDate];
    if (!LCUpdaterHostTabRegistered()) {
        badgeLog(@"hidden reason=not-registered");
        _hostTabBadge.hidden = YES;
        return;
    }
    // Official API owns the badge when present, including
    // the clear (total 0 -> nil). The overlay timer is
    // stopped by the caller paths; this also covers a
    // timer already running when support appears.
    if ([self applyOfficialHostTabBadgeIfSupported]) {
        if (_visibilityTimer) {
            [self stopVisibilityTimer];
        }
        return;
    }
    if (_lastBadgeTotal == 0) {
        badgeLog(@"hidden reason=count0 path=overlay");
        _hostTabBadge.hidden = YES;
        return;
    }
    UITabBarController *host = _hostTabBarController;
    if (!host || !host.view.window) {
        host = [self findNativeHostTabBarController];
        if (host) {
            _hostTabBarController = host;
        }
    }
    UITabBar *tabBar = host.tabBar;
    UIWindow *window = tabBar.window;
    // Any presented controller hides the badge, full
    // stop: the label lives on the window above the
    // sheet, so a sheet button landing on the tab slot's
    // coordinates (restart dialog's Later button,
    // 2026-12-27) wore the badge. Walk the whole
    // presented chain from both roots; a menu/popover
    // counts too — badge returns on the next tick.
    BOOL sheetPresented = NO;
    for (UIViewController *root in
             @[window.rootViewController ?: [NSNull null],
               host ?: [NSNull null]]) {
        if (![root isKindOfClass:[UIViewController class]]) {
            continue;
        }
        UIViewController *vc = (UIViewController *)root;
        while (vc.presentedViewController) {
            sheetPresented = YES;
            vc = vc.presentedViewController;
        }
    }
    // Guest app in its own key window (multitask): the
    // badge label lives on the host window and would
    // float over the guest's tab bar (Hui 2026-12-29,
    // red 3 over a guest tab). A different visible key
    // window at normal level or above means the host
    // tab bar is not the front UI. Same-window guests
    // are caught by the occlusion hit test below.
    BOOL otherKeyWindow = NO;
    if (window && !window.isKeyWindow) {
        for (UIWindow *other in
                 window.windowScene.windows) {
            if (other != window && !other.hidden &&
                other.alpha > 0.01 && other.isKeyWindow &&
                other.windowLevel >=
                    window.windowLevel) {
                otherKeyWindow = YES;
                break;
            }
        }
    }
    // Multitask guest (Hui 2026-12-29: single-task has
    // no leak, multitask does): the guest runs in its
    // own window/scene in front while the host window
    // stays alive underneath, possibly still key. Two
    // tells: the host scene is no longer foreground-
    // active, or a visible window ordered above the
    // host window (same scene, back-to-front array)
    // covers the tab bar area. Either hides the badge;
    // it returns on the tick after multitask closes.
    BOOL multitaskCover = NO;
    if (window) {
        UISceneActivationState state =
            window.windowScene.activationState;
        if (state ==
                UISceneActivationStateForegroundInactive ||
            state == UISceneActivationStateBackground) {
            // Inactive also fires for control center /
            // app switcher, where hiding is correct too;
            // DidBecomeActive resyncs on return.
            multitaskCover = YES;
        } else {
            BOOL aboveHost = NO;
            CGRect barFrame =
                [tabBar convertRect:tabBar.bounds
                             toView:window];
            for (UIWindow *other in
                     window.windowScene.windows) {
                if (other == window) {
                    aboveHost = YES;
                    continue;
                }
                if (!aboveHost || other.hidden ||
                    other.alpha <= 0.01 ||
                    other.windowLevel <
                        window.windowLevel) {
                    continue;
                }
                // Keyboard / alert windows sit above but
                // do not cover the tab bar slot area for
                // long; covering it at all still means
                // the badge would float over foreign UI.
                if (CGRectIntersectsRect(other.frame,
                                         barFrame)) {
                    multitaskCover = YES;
                    break;
                }
            }
        }
    }
    if (!host || !window || tabBar.hidden ||
        tabBar.alpha < 0.01 || sheetPresented ||
        otherKeyWindow || multitaskCover) {
        badgeLog([NSString stringWithFormat:
            @"hidden reason=%@ count=%lu path=overlay",
            !host ? @"no-host" : !window ? @"no-window"
            : tabBar.hidden ? @"tabbar-hidden"
            : tabBar.alpha < 0.01 ? @"tabbar-alpha"
            : sheetPresented ? @"sheet-presented"
            : otherKeyWindow ? @"other-key-window"
            : @"multitask-cover",
            (unsigned long)_lastBadgeTotal]);
        _hostTabBadge.hidden = YES;
        return;
    }
    NSUInteger count = 0;
    NSString *method = nil;
    NSUInteger index = [self officialTabIndexForHost:host
                                               count:&count
                                              method:&method];
    if (index == NSNotFound || count == 0) {
        badgeLog([NSString stringWithFormat:
            @"hidden reason=no-identity count=%lu "
            @"items=%lu path=overlay",
            (unsigned long)_lastBadgeTotal,
            (unsigned long)tabBar.items.count]);
        _hostTabBadge.hidden = YES;
        _hostTabBadgeButton = nil;
        _hostTabBadgeButtonTabBar = nil;
        return;
    }
    // Cached button: valid while it stays in this tab bar
    // and window, visible, and the slot/count it was
    // scanned for still match. Frame is re-derived from
    // the live button every tick (rotation / reorder of
    // the bar itself), only the subtree scan is cached.
    UIView *button = _hostTabBadgeButton;
    BOOL cacheValid = button &&
        _hostTabBadgeButtonTabBar == tabBar &&
        _hostTabBadgeButtonIndex == index &&
        _hostTabBadgeButtonCount == count &&
        button.window == window &&
        [button isDescendantOfView:tabBar] &&
        !button.hidden && button.alpha > 0.01 &&
        button.bounds.size.width >= 30 &&
        button.bounds.size.height >= 30;
    CGRect itemFrame = CGRectZero;
    if (cacheValid) {
        itemFrame = [button convertRect:button.bounds
                                 toView:window];
    } else if (_hostTabBadgeButtonTabBar == tabBar &&
               _hostTabBadgeButtonIndex == index &&
               _hostTabBadgeButtonCount == count &&
               _hostTabBadgeScanFailedAt > 0 &&
               [NSDate timeIntervalSinceReferenceDate] -
                       _hostTabBadgeScanFailedAt <
                   5.0 &&
               !CGRectIsEmpty(_hostTabBadgeCachedFrame) &&
               CGRectEqualToRect(
                   _hostTabBadgeCachedBarFrame,
                   [tabBar convertRect:tabBar.bounds
                                toView:window])) {
        // Recent scan derived a slot frame for this exact
        // slot and the bar has not moved/resized since:
        // reuse it without rescanning at tick rate.
        itemFrame = _hostTabBadgeCachedFrame;
    } else {
        _hostTabBadgeButton = nil;
        // Recursive scan: SwiftUI tab bars nest the buttons
        // below container views. Size gate drops stray
        // small controls; ancestor controls wrapping a
        // qualifying button are dropped so one slot is
        // never counted twice.
        NSMutableArray<UIView *> *buttons =
            [NSMutableArray array];
        NSMutableArray<UIView *> *stack =
            [NSMutableArray arrayWithArray:tabBar.subviews];
        while (stack.count) {
            UIView *sub = stack.lastObject;
            [stack removeLastObject];
            if ([sub isKindOfClass:[UIControl class]] &&
                !sub.hidden && sub.alpha > 0.01 &&
                sub.bounds.size.width >= 30 &&
                sub.bounds.size.height >= 30) {
                [buttons addObject:sub];
            }
            [stack addObjectsFromArray:sub.subviews];
        }
        NSMutableArray<UIView *> *leafButtons =
            [NSMutableArray array];
        for (UIView *candidate in buttons) {
            BOOL wrapsAnother = NO;
            for (UIView *other in buttons) {
                if (other != candidate &&
                    [other isDescendantOfView:candidate]) {
                    wrapsAnother = YES;
                    break;
                }
            }
            if (!wrapsAnother) {
                [leafButtons addObject:candidate];
            }
        }
        // Sort by window x: nested buttons' frame origins
        // are in different superview coordinates.
        [leafButtons sortUsingComparator:
            ^NSComparisonResult(UIView *a, UIView *b) {
                CGFloat ax = [a convertRect:a.bounds
                                     toView:window].origin.x;
                CGFloat bx = [b convertRect:b.bounds
                                     toView:window].origin.x;
                if (ax < bx) return NSOrderedAscending;
                if (ax > bx) return NSOrderedDescending;
                return NSOrderedSame;
            }];
        if (leafButtons.count == count &&
            index < leafButtons.count) {
            button = leafButtons[index];
            _hostTabBadgeButton = button;
            _hostTabBadgeButtonTabBar = tabBar;
            _hostTabBadgeButtonIndex = index;
            _hostTabBadgeButtonCount = count;
            _hostTabBadgeScanFailedAt = 0;
            itemFrame = [button convertRect:button.bounds
                                     toView:window];
        } else {
            // Button count mismatch (device: 6 leaf
            // controls for 3 tabs). Equal-width across
            // the full bar frame is wrong for the inset
            // capsule: the bar spans the window while the
            // capsule is centered narrower, so the badge
            // floated at the capsule's left edge instead
            // of the icon's top-right (Hui 2026-12-29).
            // Derive the real slot, in order:
            // 1. Title-label anchor: the tab's own label
            //    is centered under its icon, so its
            //    center x is the icon center x.
            // 2. Control clusters: split leaf controls
            //    into `count` groups at the largest
            //    center-x gaps; the index group's union
            //    is the slot.
            // 3. Equal-width, only when both fail.
            CGRect barFrame =
                [tabBar convertRect:tabBar.bounds
                             toView:window];
            NSString *derive = nil;
            NSString *title = index < tabBar.items.count
                ? tabBar.items[index].title : nil;
            if (title.length) {
                NSMutableArray<UIView *> *labelStack =
                    [NSMutableArray arrayWithArray:
                        tabBar.subviews];
                NSMutableArray<NSValue *> *labelFrames =
                    [NSMutableArray array];
                while (labelStack.count) {
                    UIView *sub = labelStack.lastObject;
                    [labelStack removeLastObject];
                    if ([sub isKindOfClass:
                            [UILabel class]] &&
                        !sub.hidden && sub.alpha > 0.01 &&
                        [((UILabel *)sub).text
                            isEqualToString:title]) {
                        CGRect frame =
                            [sub convertRect:sub.bounds
                                      toView:window];
                        if (CGRectIntersectsRect(
                                frame, barFrame) &&
                            frame.size.width >= 10 &&
                            frame.size.height >= 8 &&
                            frame.size.height <=
                                barFrame.size.height) {
                            [labelFrames addObject:
                                [NSValue valueWithCGRect:
                                    frame]];
                        }
                    }
                    [labelStack
                        addObjectsFromArray:sub.subviews];
                }
                // One label, or several at the same center
                // (shadow copies): anchor. Distinct
                // centers = ambiguous, fall through.
                CGFloat anchorX = 0;
                BOOL ambiguous = NO;
                for (NSValue *value in labelFrames) {
                    CGFloat cx = CGRectGetMidX(
                        value.CGRectValue);
                    if (anchorX == 0) {
                        anchorX = cx;
                    } else if (fabs(cx - anchorX) > 4) {
                        ambiguous = YES;
                    }
                }
                if (labelFrames.count && !ambiguous) {
                    CGFloat slot = barFrame.size.width /
                        count;
                    itemFrame = CGRectMake(
                        anchorX - slot / 2,
                        barFrame.origin.y, slot,
                        barFrame.size.height);
                    derive = @"title-label";
                }
            }
            if (CGRectIsEmpty(itemFrame) &&
                leafButtons.count > count) {
                NSMutableArray<NSValue *> *frames =
                    [NSMutableArray array];
                for (UIView *leaf in leafButtons) {
                    [frames addObject:[NSValue
                        valueWithCGRect:
                            [leaf convertRect:leaf.bounds
                                       toView:window]]];
                }
                [frames sortUsingComparator:
                    ^NSComparisonResult(NSValue *a,
                                       NSValue *b) {
                        CGFloat ax = CGRectGetMidX(
                            a.CGRectValue);
                        CGFloat bx = CGRectGetMidX(
                            b.CGRectValue);
                        if (ax < bx)
                            return NSOrderedAscending;
                        if (ax > bx)
                            return NSOrderedDescending;
                        return NSOrderedSame;
                    }];
                // Split indices at the count-1 largest
                // center-x gaps.
                NSMutableArray<NSNumber *> *gaps =
                    [NSMutableArray array];
                for (NSUInteger i = 1; i < frames.count;
                     i++) {
                    CGFloat gap =
                        CGRectGetMidX(
                            frames[i].CGRectValue) -
                        CGRectGetMidX(
                            frames[i - 1].CGRectValue);
                    [gaps addObject:@(gap)];
                }
                NSMutableIndexSet *splits =
                    [NSMutableIndexSet indexSet];
                for (NSUInteger n = 1; n < count; n++) {
                    NSUInteger best = NSNotFound;
                    CGFloat bestGap = 20;
                    for (NSUInteger i = 0;
                         i < gaps.count; i++) {
                        if ([splits containsIndex:i]) {
                            continue;
                        }
                        if (gaps[i].doubleValue >
                            bestGap) {
                            bestGap =
                                gaps[i].doubleValue;
                            best = i;
                        }
                    }
                    if (best == NSNotFound) {
                        break;
                    }
                    [splits addIndex:best];
                }
                if (splits.count == count - 1) {
                    NSUInteger group = 0;
                    CGRect unionFrame = CGRectNull;
                    for (NSUInteger i = 0;
                         i < frames.count; i++) {
                        if (group == index) {
                            unionFrame = CGRectUnion(
                                unionFrame,
                                frames[i].CGRectValue);
                        }
                        if ([splits containsIndex:i]) {
                            group++;
                        }
                    }
                    if (!CGRectIsNull(unionFrame) &&
                        unionFrame.size.width >= 30) {
                        itemFrame = CGRectMake(
                            unionFrame.origin.x,
                            barFrame.origin.y,
                            unionFrame.size.width,
                            barFrame.size.height);
                        derive = @"control-cluster";
                    }
                }
            }
            if (CGRectIsEmpty(itemFrame)) {
                CGFloat slot = barFrame.size.width /
                    count;
                itemFrame = CGRectMake(
                    barFrame.origin.x + slot * index,
                    barFrame.origin.y, slot,
                    barFrame.size.height);
                derive = @"equal-width";
            }
            _hostTabBadgeButtonTabBar = tabBar;
            _hostTabBadgeButtonIndex = index;
            _hostTabBadgeButtonCount = count;
            _hostTabBadgeCachedFrame = itemFrame;
            _hostTabBadgeCachedBarFrame = barFrame;
            _hostTabBadgeScanFailedAt =
                [NSDate timeIntervalSinceReferenceDate];
            badgeLog([NSString stringWithFormat:
                @"fallback %@ buttons=%lu "
                @"count=%lu index=%lu method=%@",
                derive,
                (unsigned long)leafButtons.count,
                (unsigned long)count,
                (unsigned long)index, method]);
        }
    }
    // The button must live inside a UITabBar (ancestor
    // chain), and the derived frame must sit inside this
    // tab bar's own frame: anything else is a mis-attach
    // onto sheet/host chrome, hide instead.
    BOOL buttonInTabBar = YES;
    if (button) {
        buttonInTabBar = NO;
        for (UIView *ancestor = button; ancestor;
             ancestor = ancestor.superview) {
            if ([ancestor isKindOfClass:[UITabBar class]]) {
                buttonInTabBar = ancestor == tabBar;
                break;
            }
        }
    }
    CGRect tabBarFrame =
        [tabBar convertRect:tabBar.bounds toView:window];
    BOOL frameInTabBar = !CGRectIsEmpty(itemFrame) &&
        CGRectGetMinY(itemFrame) >=
            CGRectGetMinY(tabBarFrame) - 1 &&
        CGRectGetMaxY(itemFrame) <=
            CGRectGetMaxY(tabBarFrame) + 1 &&
        CGRectGetMidX(itemFrame) >=
            CGRectGetMinX(tabBarFrame) &&
        CGRectGetMidX(itemFrame) <=
            CGRectGetMaxX(tabBarFrame);
    if (!buttonInTabBar || !frameInTabBar ||
        CGRectIsEmpty(itemFrame) ||
        !CGRectIntersectsRect(itemFrame, window.bounds)) {
        badgeLog(@"hidden reason=frame-offscreen");
        _hostTabBadge.hidden = YES;
        _hostTabBadgeButton = nil;
        _hostTabBadgeButtonTabBar = nil;
        return;
    }
    // Occlusion: a guest app covering the host in the
    // same window leaves tabBar.hidden/alpha untouched
    // and no presented chain, so every gate above passed
    // and the window-level label floated over the guest
    // tab bar (Hui 2026-12-29). Hit-test the slot
    // center: front UI there must be the tab bar itself
    // (or the transparent window around the capsule).
    // Anything else owns the screen — hide until a tick
    // finds the tab bar front again.
    CGPoint slotCenter = CGPointMake(
        CGRectGetMidX(itemFrame),
        CGRectGetMidY(tabBarFrame));
    UIView *hit = [window hitTest:slotCenter
                        withEvent:nil];
    if (hit && hit != window && hit != _hostTabBadge &&
        ![hit isDescendantOfView:tabBar]) {
        badgeLog([NSString stringWithFormat:
            @"hidden reason=occluded hit=%@ "
            @"count=%lu path=overlay",
            NSStringFromClass(hit.class),
            (unsigned long)_lastBadgeTotal]);
        _hostTabBadge.hidden = YES;
        return;
    }
    if (!_hostTabBadge) {
        UILabel *badge = [[UILabel alloc] init];
        badge.backgroundColor = LCUpdaterDangerColor();
        badge.textColor = [UIColor whiteColor];
        badge.font = [UIFont systemFontOfSize:11
                                       weight:UIFontWeightSemibold];
        badge.textAlignment = NSTextAlignmentCenter;
        badge.clipsToBounds = YES;
        badge.userInteractionEnabled = NO;
        badge.accessibilityElementsHidden = YES;
        _hostTabBadge = badge;
    }
    NSString *text = _lastBadgeTotal > 99
        ? @"99+"
        : [NSString stringWithFormat:@"%lu",
              (unsigned long)_lastBadgeTotal];
    if (![_hostTabBadge.text isEqualToString:text]) {
        _hostTabBadge.text = text;
    }
    CGFloat height = 16;
    CGFloat width = MAX(height,
        [_hostTabBadge sizeThatFits:
            CGSizeMake(60, height)].width + 8);
    _hostTabBadge.layer.cornerRadius = height / 2;
    // Top-right of the item's icon area: item center
    // shifted right, near the tab bar's top edge.
    _hostTabBadge.frame = CGRectMake(
        CGRectGetMidX(itemFrame) + 6,
        CGRectGetMinY(itemFrame) + 2,
        width, height);
    if (_hostTabBadge.superview != window) {
        [_hostTabBadge removeFromSuperview];
        [window addSubview:_hostTabBadge];
    }
    [window bringSubviewToFront:_hostTabBadge];
    _hostTabBadge.hidden = NO;
    badgeLog([NSString stringWithFormat:
        @"shown count=%lu index=%lu method=%@ "
        @"cached=%d frame=%@ path=overlay",
        (unsigned long)_lastBadgeTotal,
        (unsigned long)index, method, cacheValid,
        NSStringFromCGRect(_hostTabBadge.frame)]);
}

/// Badge on the native Sources tab: tab-bar item and/or
/// UITab, whichever the host exposes. Original values are
/// saved per identity and restored on clear, so a host
/// rebuild (new item/tab) never strands our badge on the
/// old object or eats the host's own.
- (void)applySourcesOverlayBadge {
    if (_lastBadgeTotal == 0) {
        // Nothing to show: restore once and stop touching
        // the native item, so a host-set badge is never
        // fought by the re-assert poll. A retained applied
        // value (clear ran while the host was unlocatable)
        // still owes one sweep of the current item/tab.
        if (_sourcesBadgeApplied ||
            _sourcesBadgeAppliedValue) {
            [self clearSourcesOverlayBadge];
        }
        return;
    }
    UITabBarController *host = _hostTabBarController;
    NSUInteger index = [self sourcesOverlayIndexForHost:host];
    UITabBarItem *item = nil;
    id tab = nil;
    if (host && index != NSNotFound) {
        if (index < host.tabBar.items.count) {
            item = host.tabBar.items[index];
        }
        NSArray *tabs = [self nativeTabsOfHost:host];
        if (index < tabs.count) {
            tab = tabs[index];
        }
    }
    NSString *badge = _lastBadgeTotal > 0
        ? [NSString stringWithFormat:@"%lu",
              (unsigned long)_lastBadgeTotal]
        : nil;
    if (_sourcesBadgeItem != item) {
        if (_sourcesBadgeItem && _sourcesBadgeApplied) {
            _sourcesBadgeItem.badgeValue =
                _savedSourcesBadgeValue;
        }
        _sourcesBadgeItem = item;
        // A rebuilt item may already carry our badge
        // (host propagated it); capturing it as the host's
        // own would resurrect it on clear.
        _savedSourcesBadgeValue =
            _sourcesBadgeApplied &&
                    [item.badgeValue isEqualToString:badge]
                ? nil
                : item.badgeValue;
    }
    if (item) {
        NSString *wanted = badge ?: _savedSourcesBadgeValue;
        if (![item.badgeValue isEqualToString:wanted] &&
            (item.badgeValue || wanted)) {
            item.badgeValue = wanted;
        }
    }
    SEL badgeGetter = NSSelectorFromString(@"badgeValue");
    SEL badgeSetter = NSSelectorFromString(@"setBadgeValue:");
    if (_sourcesBadgeTab != tab) {
        if (_sourcesBadgeTab && _sourcesBadgeApplied &&
            [_sourcesBadgeTab respondsToSelector:badgeSetter]) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                _sourcesBadgeTab, badgeSetter,
                _savedSourcesTabBadgeValue);
        }
        _sourcesBadgeTab = tab;
        id current = tab && [tab respondsToSelector:badgeGetter]
            ? ((id (*)(id, SEL))objc_msgSend)(tab, badgeGetter)
            : nil;
        _savedSourcesTabBadgeValue =
            [current isKindOfClass:[NSString class]] &&
                    !(_sourcesBadgeApplied &&
                      [current isEqualToString:badge])
                ? current : nil;
    }
    if (tab && [tab respondsToSelector:badgeSetter]) {
        // Guarded like the item write above: re-setting the
        // same value every poll can notify SwiftUI into a
        // tab rebuild that drops the badge until the next
        // re-assert — visible flicker.
        NSString *wanted = badge ?: _savedSourcesTabBadgeValue;
        id current = [tab respondsToSelector:badgeGetter]
            ? ((id (*)(id, SEL))objc_msgSend)(tab, badgeGetter)
            : nil;
        if (![current isEqual:wanted] && (current || wanted)) {
            ((void (*)(id, SEL, id))objc_msgSend)(
                tab, badgeSetter, wanted);
        }
    }
    _sourcesBadgeApplied = item != nil || tab != nil;
    if (_sourcesBadgeApplied) {
        _sourcesBadgeAppliedValue = badge;
    }
}

- (void)clearSourcesOverlayBadge {
    if (_sourcesBadgeItem && _sourcesBadgeApplied) {
        _sourcesBadgeItem.badgeValue = _savedSourcesBadgeValue;
    }
    SEL badgeGetter = NSSelectorFromString(@"badgeValue");
    SEL badgeSetter = NSSelectorFromString(@"setBadgeValue:");
    if (_sourcesBadgeTab && _sourcesBadgeApplied &&
        [_sourcesBadgeTab respondsToSelector:badgeSetter]) {
        ((void (*)(id, SEL, id))objc_msgSend)(
            _sourcesBadgeTab, badgeSetter,
            _savedSourcesTabBadgeValue);
    }
    // Re-locate the CURRENT item/tab: a host rebuild may
    // have propagated our badge onto fresh objects, and
    // restoring only the recorded ones left the stale
    // count on screen (later zero-total polls never
    // re-checked). Only an exact match of the value we
    // applied is removed — anything else is the host's
    // own badge and stays.
    UITabBarController *host = _hostTabBarController;
    NSUInteger index = [self sourcesOverlayIndexForHost:host];
    NSArray *tabs = host ? [self nativeTabsOfHost:host] : nil;
    BOOL located = host && index != NSNotFound &&
        (index < host.tabBar.items.count ||
         index < tabs.count);
    if (located && _sourcesBadgeAppliedValue) {
        if (index < host.tabBar.items.count) {
            UITabBarItem *item = host.tabBar.items[index];
            if (item != _sourcesBadgeItem &&
                [item.badgeValue isEqualToString:
                    _sourcesBadgeAppliedValue]) {
                item.badgeValue = nil;
            }
        }
        if (index < tabs.count) {
            id tab = tabs[index];
            id current = [tab respondsToSelector:badgeGetter]
                ? ((id (*)(id, SEL))objc_msgSend)(
                      tab, badgeGetter)
                : nil;
            if (tab != _sourcesBadgeTab &&
                [current isEqual:_sourcesBadgeAppliedValue] &&
                [tab respondsToSelector:badgeSetter]) {
                ((void (*)(id, SEL, id))objc_msgSend)(
                    tab, badgeSetter, nil);
            }
        }
    }
    _sourcesBadgeItem = nil;
    _savedSourcesBadgeValue = nil;
    _sourcesBadgeTab = nil;
    _savedSourcesTabBadgeValue = nil;
    _sourcesBadgeApplied = NO;
    if (located) {
        _sourcesBadgeAppliedValue = nil;
    }
    // Not located (host gone / Sources index unknown):
    // keep the applied value so the next clear/zero-total
    // apply sweeps the rebuilt objects once they appear.
}

/// Attach (or re-assert) the plugin container over the
/// Sources page: child VC filling the page view, opaque,
/// frontmost. Sheets present from the container through
/// the existing PresentFromHost ancestor walk (same
/// restorationIdentifier as the native tab container).
- (void)attachSourcesOverlayToController:
    (UIViewController *)candidate
    host:(UITabBarController *)host {
    if (!_nativeTabContainer) {
        _nativeTabContainer = [self makeNativeTabContainer];
    }
    LCUpdaterNativeTabViewController *container =
        _nativeTabContainer;
    BOOL alreadyAttached =
        container.parentViewController == candidate &&
        container.isViewLoaded &&
        container.view.superview == candidate.view;
    if (!alreadyAttached) {
        if (container.parentViewController) {
            [container willMoveToParentViewController:nil];
            [container.view removeFromSuperview];
            [container removeFromParentViewController];
        }
        container.view.backgroundColor =
            LCUpdaterPaperColor();
        container.view.opaque = YES;
        container.view.layer.cornerRadius = 0;
        container.view.clipsToBounds = NO;
        [candidate addChildViewController:container];
        container.view.translatesAutoresizingMaskIntoConstraints =
            NO;
        [candidate.view addSubview:container.view];
        [NSLayoutConstraint activateConstraints:@[
            [container.view.topAnchor
                constraintEqualToAnchor:candidate.view.topAnchor],
            [container.view.leadingAnchor
                constraintEqualToAnchor:
                    candidate.view.leadingAnchor],
            [container.view.trailingAnchor
                constraintEqualToAnchor:
                    candidate.view.trailingAnchor],
            [container.view.bottomAnchor
                constraintEqualToAnchor:
                    candidate.view.bottomAnchor],
        ]];
        [container didMoveToParentViewController:candidate];
        if (!container.pluginTabs) {
            [self embedPluginTabsInNativeContainer:container];
        }
        LCLogDebug(
            @"Sources overlay attached: host=%@ title=%@",
            NSStringFromClass([candidate class]),
            [self nativeTabDiagTitle:
                candidate.navigationItem.title ?:
                    candidate.title]);
    }
    _sourcesOverlayHostController = candidate;
    _sourcesOverlayAttached = YES;
    // SwiftUI may add subviews above us on rebuild; stay
    // frontmost so the native list/search never peeks out.
    if (candidate.view.subviews.lastObject != container.view) {
        [candidate.view bringSubviewToFront:container.view];
    }
    [self hideSourcesOverlayChromeForController:candidate
                                           host:host];
    [self applySourcesOverlayBadge];
}

/// Detach cleanly: native Sources page restored (chrome,
/// badge), container kept for reuse in another mode.
- (void)detachSourcesOverlay {
    BOOL wasAttached = _sourcesOverlayAttached;
    [self restoreSourcesOverlayChrome];
    [self clearSourcesOverlayBadge];
    if (wasAttached && _nativeTabContainer.parentViewController) {
        // Remove from whatever parent it actually has: if the
        // host rebuilt/reparented under us, the recorded host
        // no longer matches, and leaving the container
        // parented elsewhere kept the overlay visible while
        // chrome/badge were already restored.
        [_nativeTabContainer
            willMoveToParentViewController:nil];
        [_nativeTabContainer.view removeFromSuperview];
        [_nativeTabContainer removeFromParentViewController];
        _nativeTabContainer.view.layer.cornerRadius = 0;
    } else if (wasAttached &&
               !_nativeTabContainer.parentViewController) {
        // Host page was discarded under us: drop the orphan
        // view from its dead superview.
        [_nativeTabContainer.view removeFromSuperview];
        _nativeTabContainer.view.layer.cornerRadius = 0;
    }
    // Detached container is kept for reuse; its capsule
    // must leave the registry or toast anchoring counts a
    // capsule that is not on screen.
    LCUpdaterUnregisterTabCapsuleView(
        _nativeTabContainer.tabCapsuleView);
    // Detach while on another host tab fires no
    // viewWillDisappear, so the retained published top
    // would otherwise anchor modal/dock toasts to a
    // capsule that no longer exists on screen.
    LCUpdaterClearCapsuleTop(_nativeTabContainer, @"detach");
    LCUpdaterRefreshToastBottomConstant();
    _sourcesOverlayAttached = NO;
    _sourcesOverlayHostController = nil;
    _nativePreparedForSelection = NO;
    if (wasAttached) {
        LCLogDebug(@"Sources overlay detached");
    }
}

/// Synchronous Hide Tweaks filter for the tab-list setters.
/// Identity gate: incoming list must contain both Sources
/// and Tweaks titles (the LC host shape), never our own bar,
/// at least 3 tabs so filtering cannot empty the bar. The
/// removed tab is cached exactly like the poll reconcile, so
/// switching back to plain overlay restores it in place.
- (NSArray *)overlayFilteredNativeTabs:(NSArray *)incoming
                               forHost:(UITabBarController *)tabs {
    if (!LCUpdaterSourcesOverlayHideTweaksEnabled() ||
        _nativeTabSuppressReaddDepth > 0 || !incoming ||
        incoming.count < 3 || incoming.count > 5 ||
        [tabs.restorationIdentifier
            isEqualToString:@"LCUpdaterRoot"] ||
        tabs == _modalTabController ||
        (_nativeTabContainer &&
         tabs == (UITabBarController *)
             _nativeTabContainer.pluginTabs) ||
        [self isOwnNativeTabCandidate:tabs] ||
        (_hostTabBarController && tabs != _hostTabBarController) ||
        [self sourcesIndexInNativeTabs:incoming] == NSNotFound) {
        return nil;
    }
    // Foreign bar with Sources+Tweaks titles is not the LC
    // host: require >=3 canonical LC titles (Apps/Sources/
    // Tweaks/Settings) before filtering anything out.
    {
        NSMutableSet<NSString *> *canonical = [NSMutableSet set];
        for (id tab in incoming) {
            NSString *title = [self canonicalNativeHostTitle:
                [self nativeTabTitleOfTab:tab]];
            if (title) { [canonical addObject:title]; }
        }
        if (canonical.count < 3) { return nil; }
    }
    NSUInteger tweaksIndex =
        [self tweaksIndexInNativeTabs:incoming];
    if (tweaksIndex == NSNotFound) {
        return nil;
    }
    [self cacheReplacedHostTabOfKind:
              LCUpdaterReplacedHostTabKindTweaks
                               uiTab:incoming[tweaksIndex]
                          controller:nil
                               index:tweaksIndex
                                host:tabs];
    NSMutableArray *kept = [incoming mutableCopy];
    [kept removeObjectAtIndex:tweaksIndex];
    return kept;
}

- (NSArray<UIViewController *> *)
    overlayFilteredNativeTabControllers:
        (NSArray<UIViewController *> *)incoming
        forHost:(UITabBarController *)tabs {
    if (!LCUpdaterSourcesOverlayHideTweaksEnabled() ||
        _nativeTabSuppressReaddDepth > 0 || !incoming ||
        incoming.count < 3 || incoming.count > 5 ||
        [tabs.restorationIdentifier
            isEqualToString:@"LCUpdaterRoot"] ||
        tabs == _modalTabController ||
        (_nativeTabContainer &&
         tabs == (UITabBarController *)
             _nativeTabContainer.pluginTabs) ||
        [self isOwnNativeTabCandidate:tabs] ||
        (_hostTabBarController && tabs != _hostTabBarController) ||
        [self sourcesIndexInControllers:incoming] == NSNotFound ||
        [self knownTopLevelHostTabCountForControllers:incoming
                                                items:nil] < 3) {
        return nil;
    }
    for (UIViewController *controller in incoming) {
        if ([controller.restorationIdentifier
                isEqualToString:@"LCUpdaterRoot"] ||
            [controller isKindOfClass:
                [LCUpdaterNativeTabViewController class]]) {
            return nil; // our own bar rebuilding, not the host
        }
    }
    NSUInteger tweaksIndex =
        [self tweaksIndexInControllers:incoming];
    if (tweaksIndex == NSNotFound) {
        return nil;
    }
    [self cacheReplacedHostTabOfKind:
              LCUpdaterReplacedHostTabKindTweaks
                               uiTab:nil
                          controller:incoming[tweaksIndex]
                               index:tweaksIndex
                                host:tabs];
    NSMutableArray<UIViewController *> *kept =
        [incoming mutableCopy];
    [kept removeObjectAtIndex:tweaksIndex];
    return kept;
}

/// Overlay reconcile on the visibility tick. Fast (0.15s)
/// while unattached so the first Sources tap attaches
/// before the native list is readable; 1Hz once attached
/// (updateOverlayVisibility backoff).
/// Sources Overlay + Hide Tweaks: filter the host Tweaks
/// tab out (cached for restore), or put it back when the
/// plain overlay mode is selected. Runs every overlay
/// sync tick, so a host rebuild that re-adds Tweaks is
/// re-hidden and a failed restore is retried. Selection
/// sitting on Tweaks moves to Sources before removal.
///
/// Reconcile runs every tick; when the host re-adds
/// Tweaks (or a restore cannot land) the same outcome
/// repeats every 0.15s and the log flooded. At most
/// one reconcile line per 10s; the work itself is
/// unchanged.
- (void)logHideTweaksReconcile:(NSString *)message {
    NSTimeInterval now =
        [NSDate timeIntervalSinceReferenceDate];
    if (now - _lastHideTweaksLog < 10.0) {
        return;
    }
    _lastHideTweaksLog = now;
    LCLogDebug(@"%@", message);
}
- (void)reconcileOverlayTweaksTabForHost:
    (UITabBarController *)host {
    if (!host) {
        return;
    }
    BOOL hide = LCUpdaterSourcesOverlayHideTweaksEnabled();
    if (hide) {
        LCUpdaterInstallNativeTabSwizzle();
        LCUpdaterInstallSelectionGuardForHostClass([host class]);
    }
    NSArray *tabs = [self nativeTabsOfHost:host];
    if (tabs.count > 0) {
        NSUInteger tweaksIndex =
            [self tweaksIndexInNativeTabs:tabs];
        if (hide) {
            // Same identity gate as the setter filter: only
            // the LC host shape (Sources + Tweaks, 3-5 tabs)
            // is ever filtered. A wrong/foreign tab bar that
            // merely has a Tweaks-titled tab stays untouched.
            if (tweaksIndex == NSNotFound ||
                tabs.count < 3 || tabs.count > 5 ||
                [self sourcesIndexInNativeTabs:tabs] ==
                    NSNotFound) {
                return;
            }
            {
                NSMutableSet<NSString *> *canonical =
                    [NSMutableSet set];
                for (id tab in tabs) {
                    NSString *title =
                        [self canonicalNativeHostTitle:
                            [self nativeTabTitleOfTab:tab]];
                    if (title) { [canonical addObject:title]; }
                }
                if (canonical.count < 3) { return; }
            }
            id tweaksTab = tabs[tweaksIndex];
            BOOL wasSelected =
                [self selectedNativeTabOfHost:host] ==
                    tweaksTab;
            [self cacheReplacedHostTabOfKind:
                      LCUpdaterReplacedHostTabKindTweaks
                                       uiTab:tweaksTab
                                  controller:nil
                                       index:tweaksIndex
                                        host:host];
            NSMutableArray *kept = [tabs mutableCopy];
            [kept removeObjectAtIndex:tweaksIndex];
            [self applyNativeTabs:kept
                          forHost:host
                         animated:NO];
            if (wasSelected) {
                NSArray *now = [self nativeTabsOfHost:host];
                NSUInteger sourcesIndex =
                    [self sourcesIndexInNativeTabs:now];
                if (sourcesIndex < now.count) {
                    [self setSelectedNativeTab:
                              now[sourcesIndex]
                                       forHost:host];
                }
            }
            [self logHideTweaksReconcile:
                @"Sources overlay: Tweaks tab hidden"];
            return;
        }
        if (tweaksIndex != NSNotFound) {
            [self pruneReplacedHostTabsPresentInNativeTabs:
                      tabs];
            return;
        }
        LCUpdaterReplacedHostTab *cached =
            [self replacedHostTabOfKind:
                LCUpdaterReplacedHostTabKindTweaks];
        if (cached && cached.host != host) {
            // Captured from a previous host generation:
            // inserting its tab/controller into this host
            // resurrects a discarded page. Keep the entry
            // (the original host may return, e.g. window
            // switch) but never restore across generations;
            // a hide on this host re-caches fresh sides.
            [self logHideTweaksReconcile:
                @"Sources overlay: Tweaks restore skipped (cached tab from previous host)"];
            return;
        }
        if (cached && !cached.uiTab && cached.controller) {
            // Representation flip: hidden as a controller,
            // host now speaks [UITab]. Build the tab around
            // the cached controller instead of leaving
            // Tweaks missing until the host rebuilds.
            [self logHideTweaksReconcile:
                @"Sources overlay: Tweaks restore representation mismatch (controller cached, tabs host)"];
            cached.uiTab =
                [self nativeTabForController:cached.controller];
        }
        if (cached.uiTab && [tabs containsObject:cached.uiTab]) {
            // Already back (title changed, so the title check
            // above missed it): inserting the same tab object
            // twice is invalid; drop the stale cache instead.
            _replacedHostTabs = nil;
            return;
        }
        if (cached.uiTab) {
            NSMutableArray *restored = [tabs mutableCopy];
            NSUInteger at = cached.index < 0 ? restored.count
                : MIN((NSUInteger)cached.index,
                      restored.count);
            [restored insertObject:cached.uiTab atIndex:at];
            [self applyNativeTabs:restored
                          forHost:host
                         animated:NO];
            [self pruneReplacedHostTabsPresentInNativeTabs:
                      [self nativeTabsOfHost:host]];
            [self logHideTweaksReconcile:
                @"Sources overlay: Tweaks tab restored"];
        }
        return;
    }
    NSArray<UIViewController *> *controllers =
        host.viewControllers;
    if (controllers.count == 0) {
        return;
    }
    NSUInteger tweaksIndex =
        [self tweaksIndexInControllers:controllers];
    if (hide) {
        // Same identity gate as the setter filter (above).
        if (tweaksIndex == NSNotFound ||
            controllers.count < 3 || controllers.count > 5 ||
            [self sourcesIndexInControllers:controllers] ==
                NSNotFound ||
            [self knownTopLevelHostTabCountForControllers:
                      controllers
                                                    items:nil] < 3) {
            return;
        }
        UIViewController *tweaksController =
            controllers[tweaksIndex];
        BOOL wasSelected =
            host.selectedViewController ==
                tweaksController;
        [self cacheReplacedHostTabOfKind:
                  LCUpdaterReplacedHostTabKindTweaks
                                   uiTab:nil
                              controller:tweaksController
                                   index:tweaksIndex
                                    host:host];
        NSMutableArray<UIViewController *> *kept =
            [controllers mutableCopy];
        [kept removeObjectAtIndex:tweaksIndex];
        _nativeTabSuppressReaddDepth++;
        @try {
            host.viewControllers = kept;
        } @finally {
            _nativeTabSuppressReaddDepth--;
        }
        if (wasSelected) {
            NSUInteger sourcesIndex =
                [self sourcesIndexInControllers:
                    host.viewControllers];
            if (sourcesIndex <
                host.viewControllers.count) {
                host.selectedIndex = sourcesIndex;
            }
        }
        [self logHideTweaksReconcile:@"Sources overlay: Tweaks tab hidden"];
        return;
    }
    if (tweaksIndex != NSNotFound) {
        [self pruneReplacedHostTabsPresentInControllers:
                  controllers];
        return;
    }
    LCUpdaterReplacedHostTab *cached =
        [self replacedHostTabOfKind:
            LCUpdaterReplacedHostTabKindTweaks];
    if (cached && cached.host != host) {
        // Previous host generation — see the [UITab]
        // restore branch above; never insert across hosts.
        [self logHideTweaksReconcile:
            @"Sources overlay: Tweaks restore skipped (cached tab from previous host)"];
        return;
    }
    if (cached && !cached.controller && cached.uiTab) {
        // Representation flip the other way: hidden as a
        // UITab, host now speaks viewControllers. Insert
        // the tab's own controller.
        [self logHideTweaksReconcile:
            @"Sources overlay: Tweaks restore representation mismatch (tab cached, controllers host)"];
        cached.controller =
            [self controllerOfNativeTab:cached.uiTab];
        if (!cached.controller) {
            [self logHideTweaksReconcile:
                @"Sources overlay: cached Tweaks tab has no controller yet; restore deferred"];
        }
    }
    if (cached.controller &&
        [controllers containsObject:cached.controller]) {
        // Already back under a changed title: a duplicate
        // controller in viewControllers raises; drop cache.
        _replacedHostTabs = nil;
        return;
    }
    if (cached.controller) {
        NSMutableArray<UIViewController *> *restored =
            [controllers mutableCopy];
        NSUInteger at = cached.index < 0 ? restored.count
            : MIN((NSUInteger)cached.index, restored.count);
        [restored insertObject:cached.controller
                       atIndex:at];
        _nativeTabSuppressReaddDepth++;
        @try {
            host.viewControllers = restored;
        } @finally {
            _nativeTabSuppressReaddDepth--;
        }
        [self pruneReplacedHostTabsPresentInControllers:
                  host.viewControllers];
        [self logHideTweaksReconcile:@"Sources overlay: Tweaks tab restored"];
    }
}

- (void)syncSourcesOverlay {
    if (_embeddedOpen) {
        // Dock fallback overlay owns the container
        // (single-container invariant); attach resumes
        // after it closes. Host discovery still runs: if
        // the host was rebuilt while embedded, the recorded
        // pointer is a discarded bar and tab-switch
        // detection / Hide Tweaks / badge would keep
        // acting on it, so tapping the new host's tabs
        // never closed the overlay. Discovery's steady
        // path returns the recorded host cheaply while it
        // remains structurally live; a nil result keeps
        // the old pointer rather than losing the host.
        UITabBarController *discovered =
            [self findNativeHostTabBarController];
        if (discovered) {
            _hostTabBarController = discovered;
        }
        // Hide Tweaks reconcile still runs so toggling it
        // while embedded hides/restores the host Tweaks
        // tab instead of waiting for close.
        if (_hostTabBarController) {
            [self reconcileOverlayTweaksTabForHost:
                      _hostTabBarController];
        }
        return;
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!LCUpdaterIsHostUI()) {
        if (_sourcesOverlayAttached) {
            [self detachSourcesOverlay];
        }
        _sourcesOverlayFallbackActive = NO;
        [self logSourcesOverlayDiag:@"not-host-ui"];
        return;
    }
    // Steady state: attached to a still-valid page of the
    // recorded host — re-assert without a discovery scan
    // (also keeps the overlay up under its own sheets,
    // when host discovery may transiently fail).
    if (_sourcesOverlayAttached && _hostTabBarController &&
        [self sourcesOverlayCandidateStillValid:
                  _sourcesOverlayHostController
                                           host:
                                               _hostTabBarController]) {
        UITabBarController *host = _hostTabBarController;
        [self reconcileOverlayTweaksTabForHost:host];
        NSUInteger sourcesIndex =
            [self sourcesOverlayIndexForHost:host];
        NSInteger selectedIndex =
            [self sourcesOverlaySelectedIndexForHost:host];
        [self attachSourcesOverlayToController:
                  _sourcesOverlayHostController
                                          host:host];
        if (selectedIndex == (NSInteger)sourcesIndex) {
            if (_nativeTabContainer.pluginTabs &&
                !_nativePreparedForSelection) {
                [self resetNativeContainerToInstalledForEntry];
                [self prepareManagerForDisplay:
                    _nativeTabContainer.pluginTabs];
                _nativePreparedForSelection = YES;
            }
        } else {
            _nativePreparedForSelection = NO;
            if (selectedIndex >= 0) {
                NSArray *tabs = [self nativeTabsOfHost:host];
                if ((NSUInteger)selectedIndex < tabs.count) {
                    _lastHostUITab = tabs[selectedIndex];
                }
            }
        }
        return;
    }
    UITabBarController *host =
        [self findNativeHostTabBarController];
    if (host) {
        _hostTabBarController = host;
        [self reconcileOverlayTweaksTabForHost:host];
    }
    NSUInteger sourcesIndex =
        [self sourcesOverlayIndexForHost:host];
    NSInteger selectedIndex =
        [self sourcesOverlaySelectedIndexForHost:host];
    UIViewController *candidate = nil;
    if (host && sourcesIndex != NSNotFound) {
        if (_sourcesOverlayAttached &&
            [self sourcesOverlayCandidateStillValid:
                      _sourcesOverlayHostController
                                               host:host]) {
            candidate = _sourcesOverlayHostController;
        } else {
            candidate =
                [self findSourcesOverlayHostControllerForHost:host
                                                 sourcesIndex:
                                                     sourcesIndex
                                                selectedIndex:
                                                    selectedIndex];
        }
    }
    if (candidate) {
        _sourcesOverlayMissingSince = 0;
        if (_sourcesOverlayFallbackActive) {
            _sourcesOverlayFallbackActive = NO;
            LCLogDebug(
                @"Sources overlay fallback off: host found");
        }
        [self attachSourcesOverlayToController:candidate
                                          host:host];
        BOOL sourcesSelected =
            selectedIndex == (NSInteger)sourcesIndex;
        if (sourcesSelected) {
            if (_nativeTabContainer.pluginTabs &&
                !_nativePreparedForSelection) {
                [self resetNativeContainerToInstalledForEntry];
                [self prepareManagerForDisplay:
                    _nativeTabContainer.pluginTabs];
                _nativePreparedForSelection = YES;
            }
        } else {
            _nativePreparedForSelection = NO;
            if (selectedIndex >= 0) {
                NSArray *tabs = [self nativeTabsOfHost:host];
                if ((NSUInteger)selectedIndex < tabs.count) {
                    _lastHostUITab = tabs[selectedIndex];
                }
            }
        }
        [self logSourcesOverlayDiag:[NSString stringWithFormat:
            @"attached host=%@ sources=%lu selected=%ld",
            NSStringFromClass([candidate class]),
            (unsigned long)sourcesIndex, (long)selectedIndex]];
        return;
    }
    // No Sources page controller right now.
    if (_sourcesOverlayAttached) {
        LCLogDebug(
            @"Sources overlay host lost (rebuild?), detaching");
        [self detachSourcesOverlay];
    }
    // Dock fallback only when there is no Sources entry to
    // tap: no host / no Sources tab (secondary LC), or
    // discovery keeps failing while Sources itself is
    // selected. A Sources tab whose page simply has not
    // been created yet keeps the dock hidden.
    BOOL noSourcesEntry = !host || sourcesIndex == NSNotFound;
    BOOL discoveryFailedOnSources =
        sourcesIndex != NSNotFound &&
        selectedIndex == (NSInteger)sourcesIndex;
    BOOL fallbackEligible =
        noSourcesEntry || discoveryFailedOnSources;
    // The grace clock runs only while fallback-eligible:
    // starting it on any missing candidate let time spent
    // on other tabs pre-pay the 2.5s, so the first Sources
    // tap flashed the dock before attach landed.
    if (!fallbackEligible) {
        _sourcesOverlayMissingSince = 0;
    } else if (_sourcesOverlayMissingSince == 0) {
        _sourcesOverlayMissingSince = now;
    }
    NSTimeInterval missingFor = _sourcesOverlayMissingSince
        ? now - _sourcesOverlayMissingSince : 0;
    BOOL fallback = fallbackEligible && missingFor > 2.5;
    if (fallback && !_sourcesOverlayFallbackActive) {
        LCLogDebug(
            @"Sources overlay fallback on: host=%@ "
            @"sources=%@ selected=%ld missing=%.1fs",
            host ? NSStringFromClass([host class]) : @"none",
            sourcesIndex == NSNotFound
                ? @"none"
                : [NSString stringWithFormat:@"%lu",
                      (unsigned long)sourcesIndex],
            (long)selectedIndex, missingFor);
    }
    _sourcesOverlayFallbackActive = fallback;
    [self logSourcesOverlayDiag:[NSString stringWithFormat:
        @"no-host-page host=%@ sources=%@ selected=%ld "
        @"fallback=%d",
        host ? NSStringFromClass([host class]) : @"none",
        sourcesIndex == NSNotFound
            ? @"none"
            : [NSString stringWithFormat:@"%lu",
                  (unsigned long)sourcesIndex],
        (long)selectedIndex, fallback]];
}

#pragma mark - Docked tab-accessory fallback

- (BOOL)entryFallbackActive {
    // Official host tab is the entry on new LC; the
    // missing overlay is not a fallback state there.
    if (LCUpdaterHostTabRegistered()) {
        return NO;
    }
    return _sourcesOverlayFallbackActive &&
        !_sourcesOverlayAttached;
}

- (BOOL)sourcesOverlayAttached {
    return _sourcesOverlayAttached;
}

- (UIViewController *)nativeDockRootViewController {
    UIWindowScene *scene = LCUpdaterActiveScene();
    UIViewController *fallback = nil;
    for (UIWindow *window in scene.windows) {
        if (window.hidden || !window.rootViewController ||
            window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        if (window.isKeyWindow) {
            return window.rootViewController;
        }
        if (!fallback) {
            fallback = window.rootViewController;
        }
    }
    return fallback;
}

- (BOOL)nativeModalPresentedForDock:(UIViewController *)root {
    if (_modalTabController &&
        _modalTabController.presentingViewController) {
        return YES;
    }
    for (UIViewController *vc = root; vc;
         vc = vc.presentedViewController) {
        if (vc.presentedViewController) {
            return YES;
        }
    }
    if (_hostTabBarController.presentedViewController ||
        _nativeTabContainer.presentedViewController ||
        _nativeTabContainer.pluginTabs.presentedViewController) {
        return YES;
    }
    return NO;
}

/// Dock frame in root-view coordinates, anchored to the host
/// tab bar's actual frame when found (just above its top
/// edge, trailing), else the guessed safe-area inset
/// (bottom edge 72pt above the safe-area bottom).
- (CGRect)nativeDockFrameInRootView:(UIView *)rootView {
    CGRect bounds = rootView.bounds;
    UIEdgeInsets safe = rootView.safeAreaInsets;
    NSString *title = LCLocalized(@"Update");
    UIFont *font = [UIFont systemFontOfSize:15
                                     weight:UIFontWeightSemibold];
    CGFloat textWidth = [title sizeWithAttributes:
        @{NSFontAttributeName: font}].width;
    CGFloat width = MIN(MAX(16 + 20 + 8 + ceil(textWidth) + 16, 96.0),
                        CGRectGetWidth(bounds) - safe.left -
                            safe.right - 24);
    CGFloat height = 44.0;
    CGFloat dockBottomY =
        CGRectGetHeight(bounds) - safe.bottom - 72.0;
    UITabBarController *host = _hostTabBarController;
    if (host.isViewLoaded && host.tabBar.superview &&
        host.tabBar.window == rootView.window) {
        CGRect barFrame = [host.tabBar.superview
            convertRect:host.tabBar.frame toView:rootView];
        if (CGRectGetHeight(barFrame) > 0 &&
            CGRectGetMinY(barFrame) > CGRectGetHeight(bounds) * 0.5 &&
            CGRectGetMinY(barFrame) < CGRectGetHeight(bounds)) {
            dockBottomY = CGRectGetMinY(barFrame) - 8.0;
        }
    }
    BOOL rtl = rootView.effectiveUserInterfaceLayoutDirection ==
        UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat x = rtl ? safe.left + 12.0
                    : CGRectGetWidth(bounds) - safe.right - 12.0 - width;
    CGFloat y = MAX(dockBottomY - height, safe.top + 8.0);
    return CGRectMake(x, y, width, height);
}

/// Embedded overlay frame: pinned top/leading/trailing,
/// bottom above the dock so the plugin's own tab bar (incl.
/// its trailing Settings tab) is never covered by the dock.
- (CGRect)embeddedNativeTabFrameInRootView:(UIView *)rootView {
    CGRect dockFrame = [self nativeDockFrameInRootView:rootView];
    CGFloat bottomY = CGRectGetMinY(dockFrame) - 8.0;
    CGFloat minHeight = 200.0;
    if (bottomY < minHeight) {
        bottomY = MIN(CGRectGetHeight(rootView.bounds) -
                          rootView.safeAreaInsets.bottom - 60.0,
                      CGRectGetHeight(rootView.bounds));
    }
    return CGRectMake(0, 0, CGRectGetWidth(rootView.bounds),
                      MAX(bottomY, 0));
}

- (void)buildNativeDockButton {
    LCUpdaterDockButton *dock =
        [LCUpdaterDockButton buttonWithType:UIButtonTypeSystem];
    dock.layer.cornerRadius = 22.0;
    dock.layer.cornerCurve = kCACornerCurveContinuous;
    dock.layer.shadowColor = [UIColor blackColor].CGColor;
    // Same single-layer prototype capsule shadow as the
    // tab capsule: offset (0,8), blur 24, opacity 0.12.
    dock.layer.shadowOpacity = 0.12;
    dock.layer.shadowRadius = 24;
    dock.layer.shadowOffset = CGSizeMake(0, 8);
    dock.accessibilityTraits = UIAccessibilityTraitButton;
    dock.accessibilityHint = LCLocalized(
        @"Tap to open or close LCAppUpdater above the tab bar.");
    // Liquid Glass on iOS 26+, resolved dynamically like the
    // dock button; solid blue below that.
    BOOL glassApplied = NO;
    if (@available(iOS 26.0, *)) {
        Class glassClass = NSClassFromString(@"UIGlassEffect");
        id effect = glassClass ? [[glassClass alloc] init] : nil;
        if (effect) {
            if ([effect respondsToSelector:@selector(setTintColor:)]) {
                ((void (*)(id, SEL, id))objc_msgSend)(
                    effect, @selector(setTintColor:),
                    [LCUpdaterAccentFillColor()
                        colorWithAlphaComponent:0.72]);
            }
            // Non-interactive, like the capsule: no backdrop
            // re-sample on touch; the button highlight is
            // the press feedback.
            if ([effect respondsToSelector:@selector(setIsInteractive:)]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(
                    effect, @selector(setIsInteractive:), NO);
            }
            UIVisualEffectView *glass =
                [[UIVisualEffectView alloc] initWithEffect:effect];
            glass.frame = dock.bounds;
            glass.autoresizingMask =
                UIViewAutoresizingFlexibleWidth |
                UIViewAutoresizingFlexibleHeight;
            glass.layer.cornerRadius = 22.0;
            glass.layer.cornerCurve = kCACornerCurveContinuous;
            glass.clipsToBounds = YES;
            glass.userInteractionEnabled = NO;
            [dock addSubview:glass];
            dock.backgroundColor = [UIColor clearColor];
            glassApplied = YES;
        }
    }
    if (!glassApplied) {
        dock.backgroundColor =
            [LCUpdaterAccentFillColor() colorWithAlphaComponent:0.94];
    }
    dock.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    dock.layer.borderColor =
        [[UIColor whiteColor] colorWithAlphaComponent:0.18].CGColor;
    UIImageSymbolConfiguration *symbolConfig =
        [UIImageSymbolConfiguration configurationWithPointSize:17
                                                        weight:UIImageSymbolWeightSemibold];
    UIImageView *icon = [[UIImageView alloc] initWithImage:
        [UIImage systemImageNamed:@"arrow.down"
                withConfiguration:symbolConfig]];
    icon.tintColor = LCUpdaterAccentColor();
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [dock addSubview:icon];
    UILabel *label = [[UILabel alloc] init];
    label.text = LCLocalized(@"Update");
    label.font = [UIFont systemFontOfSize:15
                                   weight:UIFontWeightSemibold];
    label.textColor = LCUpdaterAccentColor();
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [dock addSubview:label];
    UILabel *badge = [[UILabel alloc] init];
    badge.font = [UIFont monospacedDigitSystemFontOfSize:9
                                                  weight:UIFontWeightBold];
    badge.textColor = UIColor.whiteColor;
    badge.backgroundColor = LCUpdaterDangerColor();
    badge.textAlignment = NSTextAlignmentCenter;
    badge.layer.cornerRadius = 9;
    badge.layer.borderWidth = 1.0 / UIScreen.mainScreen.scale;
    badge.layer.borderColor =
        [[UIColor whiteColor] colorWithAlphaComponent:0.72].CGColor;
    badge.clipsToBounds = YES;
    badge.hidden = YES;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [dock addSubview:badge];
    [NSLayoutConstraint activateConstraints:@[
        [icon.leadingAnchor constraintEqualToAnchor:dock.leadingAnchor
                                           constant:16],
        [icon.centerYAnchor constraintEqualToAnchor:dock.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:20],
        [icon.heightAnchor constraintEqualToConstant:20],
        [label.leadingAnchor constraintEqualToAnchor:icon.trailingAnchor
                                            constant:8],
        [label.centerYAnchor constraintEqualToAnchor:dock.centerYAnchor],
        [badge.topAnchor constraintEqualToAnchor:dock.topAnchor
                                        constant:-3],
        [badge.trailingAnchor constraintEqualToAnchor:dock.trailingAnchor
                                             constant:3],
        [badge.widthAnchor constraintGreaterThanOrEqualToConstant:18],
        [badge.heightAnchor constraintEqualToConstant:18],
    ]];
    [dock addTarget:self
             action:@selector(toggleEmbeddedNativeTab)
   forControlEvents:UIControlEventTouchUpInside];
    _dockButton = dock;
    _dockLabel = label;
    _dockBadge = badge;
    [self updateBadgeLabel];
}

- (void)toggleEmbeddedNativeTab {
    if (_embeddedOpen) {
        [self closeEmbeddedNativeTab];
        return;
    }
    UIViewController *root = [self nativeDockRootViewController];
    if (root) {
        // Entry reset lives in openEmbeddedNativeTabInRoot:
        // after its guards, so a refused open (modal up /
        // not host UI) does not consume the first entry.
        [self openEmbeddedNativeTabInRoot:root];
    }
}

/// Open the plugin embedded over the host page. Overlay
/// sync is blocked while embeddedOpen (single-container
/// invariant) and resumes on the tick after close.
- (void)openEmbeddedNativeTabInRoot:(UIViewController *)root {
    if (_embeddedOpen || !root || !root.isViewLoaded ||
        !LCUpdaterIsHostUI() ||
        [self nativeModalPresentedForDock:root]) {
        return;
    }
    if (!_nativeTabContainer) {
        _nativeTabContainer = [self makeNativeTabContainer];
    }
    // Guards passed and the container exists: this open is
    // a real entry (first lands on Installed, re-entry
    // preserves the page; language-rebuild reopens have
    // already entered, so this only re-syncs the capsule).
    [self resetNativeContainerToInstalledForEntry];
    if (_nativeTabContainer.parentViewController) {
        [_nativeTabContainer willMoveToParentViewController:nil];
        [_nativeTabContainer.view removeFromSuperview];
        [_nativeTabContainer removeFromParentViewController];
    }
    _embeddedOpen = YES;
    _embeddedRootViewController = root;
    _embeddedHostTabBarController = _hostTabBarController;
    id selectedTab = [self selectedNativeTabOfHost:
        _hostTabBarController];
    _embeddedHostSelectedItem =
        _hostTabBarController.tabBar.selectedItem;
    _embeddedHostSelectedTitle = selectedTab
        ? [self nativeTabTitleOfTab:selectedTab]
        : _embeddedHostSelectedItem.title;
    _embeddedHostSelectedController =
        _hostTabBarController.selectedViewController;
    if (_hostTabBarController) {
        [self attachNativeTabTapObserver:_hostTabBarController];
    }
    LCUpdaterNativeTabViewController *container = _nativeTabContainer;
    container.view.backgroundColor =
        LCUpdaterPaperColor();
    container.view.layer.cornerRadius = 16.0;
    container.view.layer.maskedCorners =
        kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner;
    container.view.clipsToBounds = YES;
    container.view.frame =
        [self embeddedNativeTabFrameInRootView:root.view];
    container.view.autoresizingMask =
        UIViewAutoresizingFlexibleWidth |
        UIViewAutoresizingFlexibleHeight;
    [root addChildViewController:container];
    [root.view addSubview:container.view];
    [container didMoveToParentViewController:root];
    if (!container.pluginTabs) {
        [self embedPluginTabsInNativeContainer:container];
    } else if (!_nativePreparedForSelection) {
        [self prepareManagerForDisplay:container.pluginTabs];
        _nativePreparedForSelection = YES;
    }
    if (_dockButton.superview == root.view) {
        [root.view bringSubviewToFront:_dockButton];
    }
    [self updateBadgeLabel];
    LCLogInfo(@"Native tab dock overlay opened");
}

- (void)closeEmbeddedNativeTab {
    if (!_embeddedOpen) {
        return;
    }
    _embeddedOpen = NO;
    _embeddedRootViewController = nil;
    _embeddedHostTabBarController = nil;
    _embeddedHostSelectedItem = nil;
    _embeddedHostSelectedTitle = nil;
    _embeddedHostSelectedController = nil;
    _nativePreparedForSelection = NO;
    if (_nativeTabContainer.parentViewController) {
        [_nativeTabContainer willMoveToParentViewController:nil];
        [_nativeTabContainer.view removeFromSuperview];
        [_nativeTabContainer removeFromParentViewController];
    } else {
        // Parent relation pruned but the view left behind:
        // an orphan view would keep covering the host with
        // the overlay already marked closed.
        [_nativeTabContainer.view removeFromSuperview];
    }
    // Same stale-anchor guard as detachSourcesOverlay:
    // closing while the root is off screen may fire no
    // viewWillDisappear to clear the published top.
    LCUpdaterUnregisterTabCapsuleView(
        _nativeTabContainer.tabCapsuleView);
    LCUpdaterClearCapsuleTop(_nativeTabContainer,
                             @"dock-close");
    LCUpdaterRefreshToastBottomConstant();
    LCLogInfo(@"Native tab dock overlay closed");
}

/// Host tab switch while embedded: selected UITab/item/
/// controller identity changed (title compared too, so a
/// SwiftUI rebuild recreating items for the same tab does
/// not spuriously close). Host-controller replacement alone
/// re-baselines instead of closing.
- (void)checkEmbeddedHostTabSwitch {
    if (!_embeddedOpen) {
        return;
    }
    UITabBarController *host = _hostTabBarController;
    if (!host) {
        return;
    }
    if (host != _embeddedHostTabBarController) {
        _embeddedHostTabBarController = host;
        _embeddedHostSelectedItem = host.tabBar.selectedItem;
        id selectedTab = [self selectedNativeTabOfHost:host];
        _embeddedHostSelectedTitle = selectedTab
            ? [self nativeTabTitleOfTab:selectedTab]
            : _embeddedHostSelectedItem.title;
        _embeddedHostSelectedController = host.selectedViewController;
        [self attachNativeTabTapObserver:host];
        return;
    }
    id selectedTab = [self selectedNativeTabOfHost:host];
    NSString *title = selectedTab
        ? [self nativeTabTitleOfTab:selectedTab]
        : host.tabBar.selectedItem.title;
    BOOL itemChanged =
        host.tabBar.selectedItem != _embeddedHostSelectedItem;
    BOOL controllerChanged = host.selectedViewController &&
        _embeddedHostSelectedController &&
        host.selectedViewController !=
            _embeddedHostSelectedController;
    BOOL titleChanged = title && _embeddedHostSelectedTitle &&
        ![title isEqualToString:_embeddedHostSelectedTitle];
    // Title is the same-tab proof: a SwiftUI rebuild of
    // the SAME tab swaps item + controller together, and
    // closing on that pair alone bypassed the title
    // guard this check exists for. Item+controller only
    // closes when the title cannot vouch for the tab
    // (either side unreadable).
    BOOL titleVouchesSameTab = title &&
        _embeddedHostSelectedTitle && !titleChanged;
    if (titleChanged ||
        (!titleVouchesSameTab && controllerChanged &&
         itemChanged)) {
        [self closeEmbeddedNativeTab];
        return;
    }
    if (title && !titleChanged) {
        _embeddedHostSelectedTitle = title;
    }
    if (itemChanged) {
        _embeddedHostSelectedItem = host.tabBar.selectedItem;
    }
    if (host.selectedViewController) {
        _embeddedHostSelectedController = host.selectedViewController;
    }
}

/// Dock visibility/layout on the 0.15s tick, independent of
/// all host pages, hidden
/// under modals / outside host UI / toggle off / real tab
/// visible. Also lays out the embedded overlay (rotation)
/// and detects host tab switches.
- (void)syncNativeDock {
    if (![NSThread isMainThread]) {
        return;
    }
    BOOL hostUI = LCUpdaterIsHostUI();
    if (_embeddedOpen && !hostUI) {
        [self closeEmbeddedNativeTab];
    }
    UIViewController *root = hostUI
        ? [self nativeDockRootViewController] : nil;
    if (_embeddedOpen) {
        [self checkEmbeddedHostTabSwitch];
    }
    BOOL modal = root ? [self nativeModalPresentedForDock:root] : NO;
    // The dock is only the no-Sources-page fallback. Attached
    // (or Sources tab present but its page not created yet)
    // hides it; fallback-active shows it. Embedded-open
    // keeps it up via the policy.
    BOOL realVisible = _sourcesOverlayAttached ||
        !_sourcesOverlayFallbackActive;
    BOOL show = LCUpdaterNativeTabDockShouldShow(
        hostUI, modal, realVisible) &&
        root && root.isViewLoaded;
    NSString *reason = !hostUI ? @"not-host-ui"
        : !root ? @"no-root"
        : modal ? @"modal"
        : _sourcesOverlayAttached
            ? @"sources-overlay-attached"
        : !_sourcesOverlayFallbackActive
            ? @"sources-overlay-pending"
        : @"show-sources-overlay-fallback";
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (![reason isEqualToString:_lastDockDiagReason] &&
        now - _lastDockDiagLog >= 5.0) {
        _lastDockDiagLog = now;
        _lastDockDiagReason = reason;
        LCLogDebug(@"Native tab dock: %@ (embedded=%d)",
                     reason, _embeddedOpen);
    }
    if (_embeddedOpen && root && _embeddedRootViewController &&
        root != _embeddedRootViewController) {
        // Root replaced under the overlay (scene rebuild):
        // close safely; the dock reappears on the new root.
        [self closeEmbeddedNativeTab];
    }
    if (_embeddedOpen && root && root.isViewLoaded &&
        _nativeTabContainer.isViewLoaded) {
        if (_nativeTabContainer.parentViewController != root) {
            // SwiftUI pruned the child relation (with or
            // without the view): restore containment, not
            // just the subview, or appearance/safe-area
            // propagation stays broken and close leaves an
            // orphan view. didMove pairs with this addChild.
            if (_nativeTabContainer.parentViewController) {
                [_nativeTabContainer
                    willMoveToParentViewController:nil];
                [_nativeTabContainer.view
                    removeFromSuperview];
                [_nativeTabContainer
                    removeFromParentViewController];
            }
            [root addChildViewController:_nativeTabContainer];
            [root.view addSubview:_nativeTabContainer.view];
            [_nativeTabContainer
                didMoveToParentViewController:root];
            _embeddedRootViewController = root;
        } else if (_nativeTabContainer.view.superview !=
                   root.view) {
            // View pruned, containment intact: re-attach
            // the still-open overlay instead of stranding
            // it (no didMove — no new addChild).
            [root.view addSubview:_nativeTabContainer.view];
        }
        _nativeTabContainer.view.frame =
            [self embeddedNativeTabFrameInRootView:root.view];
    }
    if (!show) {
        if (_dockButton && !_dockButton.hidden) {
            _dockButton.hidden = YES;
        }
        return;
    }
    if (!_dockButton) {
        [self buildNativeDockButton];
    }
    if (_dockButton.superview != root.view) {
        [root.view addSubview:_dockButton];
    }
    if (![_dockLabel.text isEqualToString:LCLocalized(@"Update")]) {
        _dockLabel.text = LCLocalized(@"Update");
        _dockButton.accessibilityHint = LCLocalized(
            @"Tap to open or close LCAppUpdater above the tab bar.");
    }
    CGRect dockFrame =
        [self nativeDockFrameInRootView:root.view];
    if (!CGRectEqualToRect(_dockButton.frame, dockFrame)) {
        _dockButton.frame = dockFrame;
    }
    // Explicit shadow path (capsule already has one):
    // without it the compositor derives the shadow from
    // the glass alpha every frame content moves under it.
    // Rebuilt only on size change; this runs on the tick.
    CGSize dockSize = _dockButton.bounds.size;
    if (dockSize.width > 0 &&
        !CGSizeEqualToSize(
            dockSize,
            _dockButton.layer.shadowPath
                ? CGPathGetBoundingBox(
                      _dockButton.layer.shadowPath).size
                : CGSizeZero)) {
        _dockButton.layer.shadowPath = [UIBezierPath
            bezierPathWithRoundedRect:_dockButton.bounds
                         cornerRadius:22.0].CGPath;
    }
    if (_dockButton.hidden) {
        _dockButton.hidden = NO;
    }
    if (root.view.subviews.lastObject != _dockButton) {
        [root.view bringSubviewToFront:_dockButton];
    }
}

- (void)prepareManagerForDisplay:(UIViewController *)tabs {
    [self presentOnboardingIfNeededFrom:tabs];
    if (_badgeRefreshPending &&
        _badgePollPresentForcedGeneration != _badgePollGeneration) {
        _badgePollPresentForcedGeneration = _badgePollGeneration;
        [self refreshBadgeAfterInstall];
    } else if (_badgeRefreshPending) {
        [self badgePollTick];
    }
    if (![LCUpdaterService sharedService].latestSnapshot) {
        [[LCUpdaterService sharedService] refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        }];
    }
    static BOOL autoCheckedPluginUpdate = NO;
    if (!autoCheckedPluginUpdate) {
        autoCheckedPluginUpdate = YES;
        [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO completion:nil];
    }
}

- (void)closeManagerFromController:(UIViewController *)controller {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self closeManagerFromController:controller];
        });
        return;
    }
    LCUpdaterNativeTabViewController *container =
        [self nativeContainerForController:controller];
    BOOL inNative = container != nil;
    if (_embeddedOpen && inNative &&
        container == _nativeTabContainer) {
        [self closeEmbeddedNativeTab];
        return;
    }
    if (_sourcesOverlayAttached && inNative &&
        container == _nativeTabContainer) {
        // Close = leave the Sources page; the overlay stays
        // attached for the next visit. A selection that
        // verifiably did not move must not read as a dead
        // button.
        if (![self selectHostTabAwayFromSources]) {
            LCLogError(@"Close: could not leave Sources tab");
            LCUpdaterShowToastGlobal(
                LCLocalized(@"Couldn't switch tabs. Tap the "
                            @"Apps tab to continue."),
                LCUpdaterToastStyleWarning);
        }
        return;
    }
    if (inNative && container.officialHostTab) {
        // Official tab is not presented; dismiss would
        // forward to an unrelated presenter. Leave via
        // the host Apps tab, then direct host selection,
        // then say so — never a silent no-op.
        if (LCUpdaterSelectHostAppsTab() ||
            [self selectHostTabAwayFromOfficialTab]) {
            return;
        }
        if (container.presentingViewController) {
            [container dismissViewControllerAnimated:YES
                                          completion:nil];
            return;
        }
        LCLogWarn(@"Close: selectTab apps rejected, "
                     @"direct select failed");
        LCUpdaterShowToastGlobal(
            LCLocalized(@"Couldn't switch tabs. Tap the "
                        @"Apps tab to continue."),
            LCUpdaterToastStyleWarning);
        return;
    }
    UIViewController *tabs =
        (UIViewController *)LCUpdaterPluginContainer(controller);
    UIViewController *target = tabs ?: controller;
    if (target.presentingViewController ||
        target.presentedViewController) {
        [target dismissViewControllerAnimated:YES
                                   completion:nil];
    } else if (controller.presentingViewController) {
        [controller dismissViewControllerAnimated:YES
                                       completion:nil];
    } else {
        // Nothing presented and no host tab to leave to:
        // dismiss would be a silent no-op.
        LCLogDebug(@"Close: no presenter and no host tab");
        LCUpdaterShowToastGlobal(
            LCLocalized(@"Couldn't switch tabs. Tap the "
                        @"Apps tab to continue."),
            LCUpdaterToastStyleWarning);
    }
}

- (void)rebuildManagerForLanguageFromController:
    (UIViewController *)controller {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self rebuildManagerForLanguageFromController:controller];
        });
        return;
    }
    UIViewController *tabs =
        (UIViewController *)LCUpdaterPluginContainer(controller);
    LCUpdaterNativeTabViewController *container =
        [self nativeContainerForController:controller];
    if (container && container.officialHostTab) {
        // Host-owned tab: rebuild its content in place in
        // the new language. The old path detached the
        // container, dismissed a non-presented controller,
        // and re-selected the tab — blank.
        [self rebuildOfficialTabContainersForLanguageChange];
        return;
    }
    BOOL inNative = container != nil &&
        container == _nativeTabContainer;
    if (inNative && (_embeddedOpen || _sourcesOverlayAttached)) {
        [self invalidateNativeTabContainerForLanguageChangeReplacingSelected:YES];
        return;
    }
    // Language changed from the modal sheet: any official
    // container rebuilds in place (invalidate handles it),
    // then rebuild the modal as before.
    [self invalidateNativeTabContainerForLanguageChangeReplacingSelected:NO];
    if (!tabs) {
        [self presentManager];
        return;
    }
    if (!tabs.presentingViewController &&
        !tabs.presentedViewController) {
        // Not a presented sheet (host tab / detached):
        // dismiss would no-op and presentManager would
        // stack over it. The in-place rebuild above is
        // the language refresh.
        return;
    }
    [tabs dismissViewControllerAnimated:YES completion:^{
        [self presentManager];
    }];
}

- (void)installOverlay {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installOverlay];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    if (LCUpdaterHostTabRegistered()) {
        // New LC: official Update tab is the entry.
        // No overlay discovery/capsule (double entry,
        // device-verified); download outcome cards are
        // not overlay UI and still register. With the
        // official setBadge:forTab: API the host owns the
        // badge and no timer runs at all; without it the
        // timer drives the badge-only overlay fallback.
        [self syncHostTabBadge];
        if ([self officialHostTabBadgeSupported]) {
            [self stopVisibilityTimer];
            LCLogDebug(@"BadgeOverlay path=official "
                         @"timer=off");
        } else {
            LCLogDebug(@"BadgeOverlay path=overlay "
                         @"timer=on");
            [self startVisibilityTimer];
        }
        LCUpdaterRegisterPendingDownloadOutcomes();
        return;
    }
    // Sources Overlay is the entry; dock fallback shows
    // only when no Sources page can be found.
    [self syncNativeTab];
    [self syncNativeDock];
    [self startVisibilityTimer];
    LCUpdaterAttachFallbackGestures();
    LCUpdaterRegisterPendingDownloadOutcomes();
}

- (void)startVisibilityTimer {
    [self stopVisibilityTimer];
    __weak typeof(self) weakSelf = self;
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(__unused NSTimer *timer) {
        // No host sync while inactive (control center,
        // app switcher, background): nothing visible can
        // change, and DidBecomeActive/WillEnterForeground
        // already force a full sync on return. Gated here,
        // not in updateOverlayVisibility, so those
        // handlers (which fire before state flips back to
        // active) still run.
        if (UIApplication.sharedApplication.applicationState !=
            UIApplicationStateActive) {
            return;
        }
        [weakSelf updateOverlayVisibility];
    }];
    timer.tolerance = 0.04;
    // Default mode, not common: common modes fire during
    // scroll tracking, so the 0.15s host-sync tick landed
    // mid-fling on the main thread (8000-app scroll lag
    // audit 2026-12-26). Overlay attach/badge backstops
    // only matter at rest; the tick resumes the moment
    // tracking ends.
    [[NSRunLoop mainRunLoop] addTimer:timer
                              forMode:NSDefaultRunLoopMode];
    _visibilityTimer = timer;
    [self updateOverlayVisibility];
}

- (void)stopVisibilityTimer {
    [_visibilityTimer invalidate];
    _visibilityTimer = nil;
}

- (void)updateOverlayVisibility {
    if (LCUpdaterHostTabRegistered()) {
        if ([self officialHostTabBadgeSupported]) {
            // Host owns the badge; badge updates arrive
            // via updateBadgeLabel. No polling.
            [self syncHostTabBadge];
            [self stopVisibilityTimer];
            return;
        }
        // Overlay fallback: follow tab order/rotation/
        // hiding at 2Hz, not the 0.15s tick — the button
        // is cached, and badge-count changes sync
        // directly via updateBadgeLabel.
        NSTimeInterval badgeNow =
            [NSDate timeIntervalSinceReferenceDate];
        if (badgeNow - _lastHostBadgeSync < 0.5) {
            return;
        }
        [self syncHostTabBadge];
        return;
    }
    // Never run host-tree sync inside a plugin nav
    // transition: the 0.15s tick / 1Hz full sync landing
    // mid-push is main-thread work competing with the
    // animation frames. The next tick after the transition
    // ends catches up; overlay state cannot change
    // meaningfully during a push.
    // System animator restored (custom animator ghosted in
    // this container, Hui video 2026-12-25): no nav
    // delegate, no own pop gesture. Transition-in-flight
    // is read off the navs' transitionCoordinators.
    for (UIViewController *page in
             _nativeTabContainer.pluginTabs.viewControllers) {
        if ([page isKindOfClass:[UINavigationController class]] &&
            page.transitionCoordinator) { return; }
    }
    for (UIViewController *page in
             _modalTabController.viewControllers) {
        if ([page isKindOfClass:[UINavigationController class]] &&
            page.transitionCoordinator) { return; }
    }
    // Polling backoff: steady state (overlay attached, no
    // embedded overlay, dock hidden) needs only a 0.5Hz
    // full sync; modal/rebuild changes are picked up
    // within 2s, and the badge / Hide-Tweaks backstops
    // below still run at tick rate. Any fallback/embedded
    // state keeps the 0.15s tick.
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    BOOL steady = _sourcesOverlayAttached;
    if (!steady && !_sourcesOverlayFallbackActive &&
        _hostTabBarController) {
        // Overlay pending (Sources page not created yet):
        // 1Hz is enough while another tab shows; the tick
        // after the user taps Sources sees it selected and
        // syncs at once, so attach still lands within 0.15s.
        NSUInteger sourcesIndex =
            [self sourcesOverlayIndexForHost:
                _hostTabBarController];
        steady = sourcesIndex != NSNotFound &&
            [self sourcesOverlaySelectedIndexForHost:
                _hostTabBarController] !=
                (NSInteger)sourcesIndex;
    }
    if (!_embeddedOpen && (!_dockButton || _dockButton.hidden) &&
        steady && now - _lastOverlayFullSync < 2.0) {
        // Hide Tweaks backstop: if a rebuild re-added Tweaks
        // past the setter filter, reconcile at tick rate
        // (0.15s), not after the steady-state backoff.
        BOOL tweaksVisible = NO;
        if (_hostTabBarController &&
            LCUpdaterSourcesOverlayHideTweaksEnabled()) {
            NSArray *hostTabs =
                [self nativeTabsOfHost:_hostTabBarController];
            tweaksVisible = hostTabs.count > 0
                ? [self tweaksIndexInNativeTabs:hostTabs] !=
                      NSNotFound
                : [self tweaksIndexInControllers:
                      _hostTabBarController.viewControllers] !=
                      NSNotFound;
        }
        if (!tweaksVisible) {
            // Badge backstop, same reasoning: a host rebuild
            // (foreground return, tab switch) recreates the
            // Sources item/tab without our badge, and the
            // rebuild lands after DidBecomeActive's sync, so
            // without this the badge stays gone until the
            // full sync — up to two seconds of flicker.
            // applySourcesOverlayBadge is a no-op write when
            // the badge already matches.
            if (_lastBadgeTotal > 0) {
                [self applySourcesOverlayBadge];
            }
            return;
        }
    }
    _lastOverlayFullSync = now;
    [self syncNativeTab];
    [self syncNativeDock];
}

- (void)reloadOverlayPreference {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self reloadOverlayPreference];
        });
        return;
    }
    if (LCUpdaterHostTabRegistered()) {
        if ([self officialHostTabBadgeSupported]) {
            [self syncHostTabBadge];
            [self stopVisibilityTimer];
        } else if (!_visibilityTimer) {
            [self installOverlay];
        } else {
            [self syncHostTabBadge];
        }
        return;
    }
    if (!_visibilityTimer) {
        [self installOverlay];
        return;
    }
    [self syncNativeTab];
    [self syncNativeDock];
    [self updateOverlayVisibility];
}

- (void)updateBadgeWithSnapshot:(LCUpdaterSnapshot *)snapshot {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateBadgeWithSnapshot:snapshot];
        });
        return;
    }
    // Guard at the badge itself, not just at callers: a
    // completion can hold an unpublished disk paint, an
    // early-released base, or a snapshot a newer publish
    // superseded, and badging it regressed the count.
    // Substitute the published snapshot; with nothing
    // published yet keep the current count.
    LCUpdaterSnapshot *latest =
        [LCUpdaterService sharedService].latestSnapshot;
    if (!LCUpdaterSnapshotIsPublished(snapshot, latest)) {
        if (!latest) {
            return;
        }
        snapshot = latest;
    }
    _badgeCount = snapshot.updateCount;
    [self updateBadgeLabel];
    // Badge text changed; position did not — visibility/layout is owned by
    // updateOverlayVisibility, which only lays out when visibility flips.
    [self updateOverlayVisibility];
}

- (void)updateBadgeLabel {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self updateBadgeLabel];
        });
        return;
    }
    NSUInteger tweakCount = [LCUpdaterTweakManager sharedManager].availableTweakUpdateCount;
    BOOL pluginUpdate = [LCUpdaterSelfUpdate sharedUpdater].latestInfo.isNewer;
    NSUInteger total = _badgeCount + tweakCount + (pluginUpdate ? 1 : 0);
    // Keep every live manager instance in sync: the fallback
    // sheet and the native tab can both exist.
    // Native pluginTabs is a plain page container, NOT a
    // UITabBarController: type as the shared protocol so no
    // tabBar/delegate selector can be sent to it.
    NSMutableArray<id<LCUpdaterPageContainer>> *managers =
        [NSMutableArray array];
    if (_modalTabController) {
        [managers addObject:(id<LCUpdaterPageContainer>)_modalTabController];
    }
    if (_nativeTabContainer.pluginTabs &&
        (UIViewController *)_nativeTabContainer.pluginTabs != _modalTabController) {
        [managers addObject:_nativeTabContainer.pluginTabs];
    }
    for (id<LCUpdaterPageContainer> manager in managers) {
        for (UIViewController *child in manager.viewControllers) {
            UIViewController *root = child;
            if ([child isKindOfClass:[UINavigationController class]]) {
                root = ((UINavigationController *)child).viewControllers.firstObject;
            }
            NSString *wanted = nil;
            if (root.tabBarItem.tag == 0) {
                wanted = _badgeCount > 0
                    ? [NSString stringWithFormat:@"%lu", (unsigned long)_badgeCount] : nil;
            } else if (root.tabBarItem.tag == 2) {
                wanted = tweakCount > 0
                    ? [NSString stringWithFormat:@"%lu", (unsigned long)tweakCount] : nil;
            } else {
                continue;
            }
            if (![root.tabBarItem.badgeValue
                    isEqualToString:wanted] &&
                (root.tabBarItem.badgeValue || wanted)) {
                root.tabBarItem.badgeValue = wanted;
            }
        }
    }
    NSString *totalBadge = total > 0
        ? [NSString stringWithFormat:@"%lu", (unsigned long)total] : nil;
    _lastBadgeTotal = total;
    // Badge rides the native Sources tab item (dock badge
    // below covers the fallback). New LC: badge-only
    // label over the official Update tab instead.
    if (LCUpdaterHostTabRegistered()) {
        [self syncHostTabBadge];
    } else {
        [self applySourcesOverlayBadge];
    }
    {
        // Every live container (official builder results
        // the host may still hold, plus overlay/dock), so
        // a non-latest official tab never shows a stale
        // capsule breakdown.
        NSMutableArray<LCUpdaterNativeTabViewController *>
            *containers = [NSMutableArray array];
        if (_officialTabContainers.count) {
            [containers addObjectsFromArray:
                _officialTabContainers.allObjects];
        }
        if (_nativeTabContainer &&
            ![containers containsObject:_nativeTabContainer]) {
            [containers addObject:_nativeTabContainer];
        }
        NSArray<NSNumber *> *counts = @[
            @(_badgeCount), @0, @(tweakCount),
            @(pluginUpdate ? 1 : 0) ];
        for (LCUpdaterNativeTabViewController *container in
                 containers) {
            if (![container.tabBarItem.badgeValue
                    isEqualToString:totalBadge] &&
                (container.tabBarItem.badgeValue ||
                 totalBadge)) {
                container.tabBarItem.badgeValue = totalBadge;
            }
            // Per-segment breakdown, same cadence as the
            // total. Only on a real change: a fresh counts
            // array + syncPageSwitcher per badge tick
            // churned capsule layout.
            if (![counts isEqualToArray:
                    container.tabCapsuleBadgeCounts]) {
                container.tabCapsuleBadgeCounts = counts;
                [container syncPageSwitcher];
            }
        }
    }
    if (_dockBadge) {
        BOOL dockHidden = total == 0;
        if (_dockBadge.hidden != dockHidden) {
            _dockBadge.hidden = dockHidden;
        }
        NSString *dockText = total == 0 ? nil
            : total > 99 ? @"99+"
            : [NSString stringWithFormat:@"%lu", (unsigned long)total];
        if (![_dockBadge.text isEqualToString:dockText] &&
            (_dockBadge.text || dockText)) {
            _dockBadge.text = dockText;
        }
    }
    if (!_dockButton) {
        return;
    }
    // 1.5.21 (Issue #26): the badge counts guest-app updates, managed
    // tweak updates, and a plugin self-update (+1). The old 10pt corner
    // dot for the plugin itself was too easy to miss, so it is gone;
    // the accessibility label below says which kinds are pending.
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (_badgeCount > 0) {
        [parts addObject:LCLocalizedFormat(@"App updates: %lu", (unsigned long)_badgeCount)];
    }
    if (tweakCount > 0) {
        [parts addObject:LCLocalizedFormat(@"Tweak updates: %lu", (unsigned long)tweakCount)];
    }
    if (pluginUpdate) {
        [parts addObject:LCLocalized(@"A new LCAppUpdater version is available")];
    }
    NSString *accessibilityLabel = parts.count
        ? [parts componentsJoinedByString:LCLocalized(@", ")]
        : LCLocalized(@"Update");
    if (![_dockButton.accessibilityLabel
            isEqualToString:accessibilityLabel]) {
        _dockButton.accessibilityLabel = accessibilityLabel;
    }
}

// Host official tab API entry: same native container the
// overlay embeds, built fresh per builder call. The host
// owns the tab; pages embed on first appear or window
// entry. Every live result is tracked (weak) so language
// rebuild / close / badge identity recognize containers
// from earlier builder calls the host may still hold, and
// a rebuild preserves the internal page instead of
// resetting to Installed.
- (UIViewController *)makeManagerViewController {
    if (![NSThread isMainThread]) {
        // Builder contract is a synchronous VC return;
        // UIKit containers must be built on main. The
        // host calls builders on main in practice; log
        // loudly rather than build off-main if it ever
        // does not.
        LCLogDebug(@"Official tab builder called "
                     @"off-main; building anyway");
    }
    NSUInteger preservedIndex = 0;
    BOOL havePreservedIndex = NO;
    LCUpdaterNativeTabViewController *previous =
        _nativeTabContainer.officialHostTab
            ? _nativeTabContainer
            : _officialTabContainers.allObjects.firstObject;
    if (previous) {
        preservedIndex = previous.pluginTabs
            ? previous.pluginTabs.selectedIndex
            : previous.initialInternalIndex;
        havePreservedIndex = YES;
    }
    LCUpdaterNativeTabViewController *container =
        [self makeNativeTabContainer];
    container.officialHostTab = YES;
    if (havePreservedIndex) {
        container.initialInternalIndex = preservedIndex;
    }
    if (!_officialTabContainers) {
        _officialTabContainers =
            [NSHashTable weakObjectsHashTable];
    }
    [_officialTabContainers addObject:container];
    _nativeTabContainer = container;
    if (container.isViewLoaded && container.view.window &&
        !container.pluginTabs) {
        [self embedPluginTabsInNativeContainer:container];
    }
    // The tab is materializing now: re-send the official
    // badge even if the same value was sent before the
    // host had a tab to attach it to.
    _officialBadgeApplied = NO;
    _officialBadgeAppliedValue = nil;
    [self updateBadgeLabel];
    return container;
}

- (UIViewController *)makeSettingsViewController {
    LCUpdaterTokenViewController *settings =
        [[LCUpdaterTokenViewController alloc]
            initWithStyle:UITableViewStyleGrouped];
    settings.title = LCLocalized(@"Settings");
    return settings;
}

- (void)presentManager {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self presentManager];
        });
        return;
    }
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    // New LC: jump to our official tab instead of
    // stacking a sheet. A hidden tab rejects selectTab;
    // fall through to the sheet so entry never vanishes.
    if (LCUpdaterHostTabRegistered() &&
        LCUpdaterSelectHostTab()) {
        return;
    }
    // Direct guards, checked before any top-controller walk (the
    // walk missed these): already in the plugin via the native
    // tab, or the modal sheet is already up — never stack a
    // second manager on either.
    if (_embeddedOpen) {
        return; // already in the plugin via the dock overlay
    }
    if (_sourcesOverlayAttached && _hostTabBarController &&
        [self sourcesOverlaySelectedIndexForHost:
            _hostTabBarController] ==
            (NSInteger)[self sourcesOverlayIndexForHost:
                _hostTabBarController]) {
        return; // already in the plugin via the Sources overlay
    }
    if (_modalTabController &&
        _modalTabController.presentingViewController) {
        return;
    }
    UIViewController *host = LCUpdaterHostTopViewController();
    if (!host) {
        return;
    }
    if ([host.restorationIdentifier isEqualToString:@"LCUpdaterRoot"] ||
        [host.tabBarController.restorationIdentifier isEqualToString:@"LCUpdaterRoot"]) {
        return;
    }
    for (UIViewController *current = host; current;
         current = current.parentViewController) {
        if (current == _nativeTabContainer) {
            return; // already in the plugin via the native tab
        }
    }
    UITabBarController *tabs = [self makeTabBar];
    _modalTabController = tabs;
    // 1.5.2: the sheet's grabber sits on the same row as the navigation
    // bar's buttons and overlaps the nav-bar buttons (reported on
    // device 2026-12-01): the nav bar is laid out flush with the sheet's
    // top edge, with no room reserved for the grabber. Push the whole
    // tab bar controller's content down so the nav bar clears the
    // grabber; the grabber itself stays visible. 16pt clears the ~5pt
    // grabber plus its top margin with a small gap. Applied to the tab
    // bar controller so all tabs move together.
    tabs.additionalSafeAreaInsets = UIEdgeInsetsMake(16.0, 0, 0, 0);
    tabs.modalPresentationStyle = UIModalPresentationPageSheet;
    if (tabs.sheetPresentationController) {
        tabs.sheetPresentationController.detents = @[UISheetPresentationControllerDetent.largeDetent];
        tabs.sheetPresentationController.prefersGrabberVisible = YES;
    }
    LCUpdaterDismissKeyboardForPresentation(host);
    [host presentViewController:tabs animated:YES completion:^{
        [self prepareManagerForDisplay:tabs];
    }];
}

- (void)presentOnboardingIfNeededFrom:(UIViewController *)tabs {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:kOnboardingSeenKey]) {
        return;
    }
    // Upgrading users already have plugin state; don't onboard
    // them. Any prior plugin preference/state counts — including
    // a settings-only user who changed toggles/intervals/language
    // but never added a source or binding (the old hand-listed
    // keys missed exactly that user). Keys written automatically
    // before this first presentation (auto-check stamps, source
    // health, reopen hint, ...) are excluded inside the policy.
    BOOL existingUser = LCUpdaterDefaultsIndicateExistingUser(
        [defaults dictionaryRepresentation]);
    if (existingUser) {
        [defaults setBool:YES forKey:kOnboardingSeenKey];
        return;
    }
    if (tabs.presentedViewController || !tabs.view.window) {
        // Cannot present now: leave the flag unset so the guide
        // still shows on the next manager open instead of being
        // silently consumed.
        return;
    }
    LCUpdaterOnboardingViewController *onboarding =
        [[LCUpdaterOnboardingViewController alloc] init];
    onboarding.modalPresentationStyle = UIModalPresentationPageSheet;
    onboarding.sheetPresentationController.detents =
        @[UISheetPresentationControllerDetent.largeDetent];
    onboarding.sheetPresentationController.prefersGrabberVisible = YES;
    __weak UIViewController *weakTabs = tabs;
    onboarding.onFinish = ^(BOOL goToSources) {
        if (goToSources) {
            LCUpdaterPluginContainer(weakTabs).selectedIndex = 1; // Browse
        }
    };
    // Mark seen only once it actually landed: a presentation
    // UIKit refused (host left the window mid-flight) must
    // not silently consume the one-time guide.
    LCUpdaterDismissKeyboardForPresentation(tabs);
    [tabs presentViewController:onboarding animated:YES completion:^{
        if (onboarding.presentingViewController) {
            [defaults setBool:YES forKey:kOnboardingSeenKey];
        }
    }];
}

- (NSArray<UIViewController *> *)makePages {
    LCUpdaterInstalledViewController *installed = [[LCUpdaterInstalledViewController alloc] init];
    // Discover level-1 source list (Hui 2026-12-31 A);
    // Browse is now the pushed level-2 grid.
    LCUpdaterDiscoverViewController *browse = [[LCUpdaterDiscoverViewController alloc] init];
    LCUpdaterTweaksViewController *tweaks = [[LCUpdaterTweaksViewController alloc] initWithFolder:nil];
    LCUpdaterTokenViewController *settings = [[LCUpdaterTokenViewController alloc] initWithStyle:UITableViewStyleGrouped];
    UIImage *img1 = [UIImage systemImageNamed:@"arrow.down"];
    UIImage *img2 = [UIImage systemImageNamed:@"tray.full"];
    UIImage *img3 = [UIImage systemImageNamed:@"puzzlepiece"];
    UIImage *img4 = [UIImage systemImageNamed:@"gearshape"];
    installed.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Installed") image:img1 tag:0];
    browse.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Browse") image:img2 tag:1];
    tweaks.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Tweaks") image:img3 tag:2];
    settings.tabBarItem = [[UITabBarItem alloc] initWithTitle:LCLocalized(@"Settings") image:img4 tag:3];
    UINavigationController *n2 = [[UINavigationController alloc] initWithRootViewController:installed];
    UINavigationController *n3 = [[UINavigationController alloc] initWithRootViewController:browse];
    UINavigationController *n4 = [[UINavigationController alloc] initWithRootViewController:tweaks];
    UINavigationController *n5 = [[UINavigationController alloc] initWithRootViewController:settings];
    n2.navigationBar.prefersLargeTitles = YES;
    n3.navigationBar.prefersLargeTitles = YES;
    n4.navigationBar.prefersLargeTitles = YES;
    n5.navigationBar.prefersLargeTitles = YES;
    // Opaque navigation bars: transparent bars let the
    // previous page ghost through during push/pop.
    UINavigationBarAppearance *appearance =
        [[UINavigationBarAppearance alloc] init];
    [appearance configureWithOpaqueBackground];
    appearance.backgroundColor = LCUpdaterPaperColor();
    appearance.largeTitleTextAttributes = @{
        NSFontAttributeName :
            [UIFont systemFontOfSize:28
                              weight:UIFontWeightHeavy],
        NSForegroundColorAttributeName :
            LCUpdaterInkColor(),
    };
    appearance.titleTextAttributes = @{
        NSForegroundColorAttributeName :
            LCUpdaterInkColor(),
    };
    for (UINavigationController *nav in @[n2, n3, n4, n5]) {
        nav.view.backgroundColor = LCUpdaterPaperColor();
        nav.view.opaque = YES;
        nav.navigationBar.standardAppearance = appearance;
        nav.navigationBar.scrollEdgeAppearance = appearance;
        nav.navigationBar.compactAppearance = appearance;
    }
    if (_badgeCount > 0) {
        installed.tabBarItem.badgeValue = [NSString stringWithFormat:@"%lu", (unsigned long)_badgeCount];
        // Entry lands on the full inbox (All): hero +
        // Also waiting + Installed/Unmatched/Self
        // continuous per prototype. Forcing the Updates
        // filter here left ~40% blank screen under Also
        // waiting (Hui device 2026-12-31).
    }
    NSUInteger tweakBadge = [LCUpdaterTweakManager sharedManager].availableTweakUpdateCount;
    if (tweakBadge > 0) {
        tweaks.tabBarItem.badgeValue = [NSString stringWithFormat:@"%lu", (unsigned long)tweakBadge];
    }
    return @[n2, n3, n4, n5];
}

- (UITabBarController *)makeTabBar {
    UITabBarController *tabs = [[UITabBarController alloc] init];
    tabs.restorationIdentifier = @"LCUpdaterRoot";
    tabs.view.backgroundColor = LCUpdaterPaperColor();
    tabs.view.opaque = YES;
    tabs.viewControllers = [self makePages];
    // Entry default: Installed, not last-used (fresh sheet
    // each presentation; explicit for clarity).
    tabs.selectedIndex = 0;
    tabs.delegate = self;
    return tabs;
}

/// 1.5.1: every tab is an entry point. Selecting a tab — switching from
/// another tab or re-tapping the current one — returns it to its root
/// page (Installed / Browse / Tweaks / Settings main page).
/// Animated NO: this is a tab switch, not a navigation. The pop runs
/// synchronously at selection time, so programmatic flows that select a
/// tab and then push (LCUpdaterOpenSourceManagement / Detail) are
/// unaffected: their pushes happen after the selection.
- (void)tabBarController:(UITabBarController *)tabBarController
 didSelectViewController:(UIViewController *)viewController {
    if ([viewController isKindOfClass:[UINavigationController class]]) {
        [(UINavigationController *)viewController popToRootViewControllerAnimated:NO];
    }
}

@end

