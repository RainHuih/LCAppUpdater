// LCAppUpdater — source-contract tests for NativeTab.
//
// LCUpdaterUINativeTab.m imports UIKit and cannot link into
// the Foundation-only host tests, so the batch-2 state
// machine fixes that live only there are pinned as source
// contracts: each check names the invariant and fails if
// the guard/order it depends on is removed or reordered.

#import <Foundation/Foundation.h>
#include <stdio.h>

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s\n", name); \
        failures++; \
    } else { \
        printf("PASS: %s\n", name); \
    } \
} while (0)

static NSString *ReadSource(NSString *name) {
    for (NSString *prefix in @[@"Sources/", @"../Sources/",
                               @"../../Sources/"]) {
        NSString *path = [prefix stringByAppendingString:name];
        NSString *text = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
        if (text.length) {
            return text;
        }
    }
    return @"";
}

static BOOL Contains(NSString *text, NSString *needle) {
    return [text rangeOfString:needle].location != NSNotFound;
}

/// YES when `first` occurs before `second` in `text`.
static BOOL Ordered(NSString *text, NSString *first,
                    NSString *second) {
    NSRange a = [text rangeOfString:first];
    NSRange b = [text rangeOfString:second];
    return a.location != NSNotFound &&
        b.location != NSNotFound && a.location < b.location;
}

/// Substring from `start` to the next `end` (method-body
/// slice, so a guard in one method cannot be fooled by
/// another method's text).
static NSString *Slice(NSString *text, NSString *start,
                       NSString *end) {
    NSRange a = [text rangeOfString:start];
    if (a.location == NSNotFound) { return @""; }
    NSRange rest = NSMakeRange(a.location,
                               text.length - a.location);
    NSRange b = [text rangeOfString:end options:0 range:rest];
    if (b.location == NSNotFound) { return @""; }
    return [text substringWithRange:
        NSMakeRange(a.location, b.location - a.location)];
}

int main(void) {
    @autoreleasepool {
        NSString *src = ReadSource(@"LCUpdaterUINativeTab.m");
        CHECK(src.length > 0, "NativeTab source readable");

        // D-B1: candidate validity re-verifies the recorded
        // host structurally (window/scene/root) before any
        // ancestry trust, and re-checks that the candidate
        // is still the host's current Sources page.
        NSString *valid = Slice(src,
            @"- (BOOL)sourcesOverlayCandidateStillValid:",
            @"- (UINavigationController *)sourcesOverlayNavControllerBelow:");
        CHECK(valid.length > 0, "candidate validity located");
        CHECK(Contains(valid,
                  @"isStructurallyValidNativeHost:host"),
              "validity re-verifies host window/root");
        CHECK(Ordered(valid,
                  @"isStructurallyValidNativeHost:host",
                  @"sourcesOverlayIndexForHost:host"),
              "host structure checked before page identity");
        CHECK(Contains(valid, @"isRelatedToController:current"),
              "validity checks current Sources subtree");
        CHECK(!Contains(valid, @"ancestor == host) {\n            return YES;"),
              "ancestry no longer short-circuits validity");

        // D-M8: hosting/collect fallbacks are restricted to
        // the host's own window and reject candidates owned
        // by a different tab bar.
        NSString *find = Slice(src,
            @"- (UIViewController *)findSourcesOverlayHostControllerForHost:",
            @"/// Same page subtree");
        CHECK(find.length > 0, "candidate discovery located");
        CHECK(!Contains(find, @"for (UIWindow *window in scene.windows)"),
              "discovery fallback does not scan all windows");
        CHECK(Contains(find, @"hosting.view.window == hostWindow"),
              "hosting fallback pinned to host window");
        CHECK(Contains(find, @"candidate.view.window != hostWindow"),
              "collect fallback rejects other-window candidate");
        CHECK(Contains(find, @"owner && owner != host"),
              "discovery rejects other tab bar's page");

        // D-M4: embedded sync re-discovers the host instead
        // of reconciling only against the recorded pointer.
        NSString *sync = Slice(src,
            @"- (void)syncSourcesOverlay {",
            @"#pragma mark - Docked tab-accessory fallback");
        CHECK(sync.length > 0, "overlay sync located");
        CHECK(Ordered(sync, @"if (_embeddedOpen) {",
                      @"findNativeHostTabBarController"),
              "embedded sync re-discovers host");
        CHECK(Contains(sync,
                  @"_hostTabBarController = discovered;"),
              "embedded sync adopts rediscovered host");

        // D-m7: the dock grace clock only runs while
        // fallback-eligible; other-tab time cannot pre-pay it.
        CHECK(Contains(sync, @"if (!fallbackEligible) {"),
              "grace clock gated on fallback eligibility");
        CHECK(Contains(sync,
                  @"_sourcesOverlayMissingSince = 0;\n    } else if"),
              "grace clock resets when not eligible");

        // D-M5: dock prune repair restores containment, and
        // close removes an orphan view even with no parent.
        NSString *dock = Slice(src,
            @"- (void)syncNativeDock {",
            @"- (void)prepareManagerForDisplay:");
        CHECK(Contains(dock,
                  @"parentViewController != root"),
              "dock prune checks parent, not only superview");
        CHECK(Contains(dock,
                  @"[root addChildViewController:_nativeTabContainer]"),
              "dock prune re-adds child relation");
        NSString *close = Slice(src,
            @"- (void)closeEmbeddedNativeTab {",
            @"/// Host tab switch while embedded");
        CHECK(Contains(close, @"} else {"),
              "embedded close handles parentless container");
        CHECK(Contains(close,
                  @"[_nativeTabContainer.view removeFromSuperview];"),
              "embedded close removes orphan view");

        // D-M6: badge clear re-locates the current item/tab
        // and removes only an exact match of the applied
        // value; an unlocatable clear retains the value for
        // a later sweep.
        NSString *clear = Slice(src,
            @"- (void)clearSourcesOverlayBadge {",
            @"/// Attach (or re-assert)");
        CHECK(clear.length > 0, "badge clear located");
        CHECK(Contains(clear, @"sourcesOverlayIndexForHost:host"),
              "badge clear re-locates current item/tab");
        CHECK(Contains(clear, @"_sourcesBadgeAppliedValue"),
              "badge clear matches applied value exactly");
        CHECK(Contains(clear, @"if (located) {"),
              "applied value retained until sweep locates host");
        NSString *apply = Slice(src,
            @"- (void)applySourcesOverlayBadge {",
            @"- (void)clearSourcesOverlayBadge {");
        CHECK(Contains(apply, @"_sourcesBadgeAppliedValue = badge;"),
              "badge apply records applied value");
        CHECK(Contains(apply, @"_sourcesBadgeAppliedValue) {"),
              "zero-total apply sweeps retained badge");

        // D-M7: Hide Tweaks cache is generation-scoped to
        // its host; cross-generation sides never merge and
        // never restore into a different host.
        NSString *cache = Slice(src,
            @"- (void)cacheReplacedHostTabOfKind:",
            @"/// Controller behind a cached UITab");
        CHECK(Contains(cache, @"if (entry.host != host) {"),
              "cache resets sides on host generation change");
        CHECK(Contains(cache, @"entry.uiTab = nil;") &&
              Contains(cache, @"entry.controller = nil;"),
              "generation change drops both cached sides");
        CHECK(Contains(src, @"cached.host != host"),
              "restore refuses previous host generation");

        // D-m8: nav locality loss restores a nav bar we hid.
        NSString *chrome = Slice(src,
            @"- (void)hideSourcesOverlayChromeForController:",
            @"- (void)restoreSourcesOverlayNavBar {");
        CHECK(Ordered(chrome, @"if (!nav || !navIsTabLocal) {",
                      @"[self restoreSourcesOverlayNavBar];"),
              "locality loss restores hidden nav bar");

        // D-m11: didMove pairs with addChild only.
        NSString *install = Slice(src,
            @"- (void)installSelectedPage {",
            @"@end\n\n@interface LCUpdaterNativeTabViewController");
        CHECK(Contains(install, @"BOOL addedChild = NO;"),
              "install tracks whether it added the child");
        CHECK(Ordered(install, @"if (addedChild) {",
                      @"[page didMoveToParentViewController:self];"),
              "didMove only after addChild");

        // D-m12: stopping the badge poll timer must not
        // clear the in-flight flag; the outstanding
        // completion clears it regardless of generation.
        NSString *stop = Slice(src,
            @"- (void)stopBadgePollTimer {",
            @"/// Ends the poll");
        CHECK(stop.length > 0, "badge poll stop located");
        CHECK(!Contains(stop, @"_badgePollInFlight = NO;"),
              "stop does not clear in-flight refresh");
        NSString *tick = Slice(src,
            @"- (void)badgePollTick {",
            @"- (void)applicationDidBecomeActive {");
        CHECK(Ordered(tick, @"strongSelf->_badgePollInFlight = NO;",
                      @"generation != strongSelf->_badgePollGeneration"),
              "completion clears in-flight before generation gate");

        if (failures) {
            fprintf(stderr, "%d check(s) failed\n", failures);
            return 1;
        }
        printf("all NativeTab contract checks passed\n");
        return 0;
    }
}
