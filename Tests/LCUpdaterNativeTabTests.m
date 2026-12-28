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


/// E-M1: source contracts read normalized code, not raw
/// text. Comments are stripped (a needle quoted in a
/// comment cannot fake a guard) and whitespace runs
/// collapse to one space (re-indenting or re-wrapping a
/// guard does not break its anchor, and a negative anchor
/// still matches the forbidden shape at any indent).
/// Route-E r2 M5: string/char literal contents are
/// replaced by @"<str>" / '<chr>' placeholders, so needle
/// text quoted inside a log string cannot fake a guard,
/// and #if 0 branches are dropped before scanning. The
/// few needles that genuinely assert a literal's content
/// (a defaults key, a host suffix) opt in explicitly via
/// ReadSourceLiteral + ContainsLiteral, where adjacent
/// @"a" @"b" literals merge as before.

/// Drop provably-dead preprocessor branches (#if 0 and its
/// #elif/#else complement logic) before normalizing, so a
/// guard quoted inside #if 0 cannot fake an anchor
/// (route-E r2 M5). Unknown conditions keep every branch:
/// the reader cannot evaluate them, and hiding live code
/// would break real anchors.
static NSString *StripDeadCode(NSString *src) {
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    // Frame: parentActive, knownTaken, active (packed bits).
    NSMutableArray<NSNumber *> *stack = [NSMutableArray array];
    BOOL active = YES;
    for (NSString *line in
         [src componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
        BOOL isIf = [trimmed hasPrefix:@"#if "] ||
            [trimmed hasPrefix:@"#ifdef "] ||
            [trimmed hasPrefix:@"#ifndef "] ||
            [trimmed isEqualToString:@"#if"];
        BOOL isElif = [trimmed hasPrefix:@"#elif "];
        BOOL isElse = [trimmed hasPrefix:@"#else"];
        BOOL isEndif = [trimmed hasPrefix:@"#endif"];
        if (!isIf && !isElif && !isElse && !isEndif) {
            if (active) { [kept addObject:line]; }
            continue;
        }
        NSString *expr = @"";
        NSRange space = [trimmed rangeOfString:@" "];
        if (space.location != NSNotFound) {
            expr = [[trimmed substringFromIndex:space.location + 1]
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
        }
        BOOL knownFalse = [expr isEqualToString:@"0"] ||
            [expr isEqualToString:@"(0)"] ||
            [expr isEqualToString:@"false"];
        BOOL knownTrue = [expr isEqualToString:@"1"] ||
            [expr isEqualToString:@"(1)"] ||
            [expr isEqualToString:@"true"];
        if (isIf) {
            BOOL parent = active;
            BOOL branch = parent && !knownFalse;
            NSInteger frame = (parent ? 4 : 0) |
                ((parent && knownTrue) ? 2 : 0) |
                (branch ? 1 : 0);
            [stack addObject:@(frame)];
            active = branch;
        } else if (isElif || isElse) {
            if (!stack.count) { continue; }
            NSInteger frame = stack.lastObject.integerValue;
            BOOL parent = (frame & 4) != 0;
            BOOL knownTaken = (frame & 2) != 0;
            BOOL branch = parent && !knownTaken &&
                (isElse || !knownFalse);
            if (branch && (isElse || knownTrue)) {
                knownTaken = YES;
            }
            frame = (parent ? 4 : 0) |
                (knownTaken ? 2 : 0) | (branch ? 1 : 0);
            stack[stack.count - 1] = @(frame);
            active = branch;
        } else { // #endif
            if (!stack.count) { continue; }
            NSInteger frame = stack.lastObject.integerValue;
            [stack removeLastObject];
            active = (frame & 4) != 0;
        }
    }
    return [kept componentsJoinedByString:@"\n"];
}

static NSString *NormalizedCodeMode(NSString *src,
                                    BOOL keepLiterals) {
    src = StripDeadCode(src);
    NSMutableString *out = [NSMutableString string];
    NSUInteger n = src.length;
    NSUInteger i = 0;
    BOOL pendingSpace = NO;
    BOOL lastWasAtString = NO;
    while (i < n) {
        unichar c = [src characterAtIndex:i];
        unichar next = i + 1 < n ? [src characterAtIndex:i + 1] : 0;
        if (c == '/' && next == '/') {
            while (i < n && [src characterAtIndex:i] != '\n') { i++; }
            pendingSpace = YES;
            continue;
        }
        if (c == '/' && next == '*') {
            i += 2;
            while (i + 1 < n &&
                   !([src characterAtIndex:i] == '*' &&
                     [src characterAtIndex:i + 1] == '/')) { i++; }
            i = i + 1 < n ? i + 2 : n;
            pendingSpace = YES;
            continue;
        }
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r' ||
            c == '\f' || c == '\v') {
            pendingSpace = YES;
            i++;
            continue;
        }
        BOOL atString = c == '@' && next == '"';
        if (atString || c == '"') {
            NSUInteger start = i + (atString ? 2 : 1);
            NSUInteger j = start;
            while (j < n) {
                unichar d = [src characterAtIndex:j];
                if (d == '\\') { j += 2; continue; }
                if (d == '"') { break; }
                j++;
            }
            NSString *body = keepLiterals
                ? [src substringWithRange:
                      NSMakeRange(start, j - start)]
                : @"<str>";
            if (!keepLiterals && atString && lastWasAtString) {
                // Adjacent literals are one placeholder.
            } else if (atString && lastWasAtString && out.length &&
                [out characterAtIndex:out.length - 1] == '"') {
                // Adjacent literal: splice into the previous
                // one instead of emitting @"a" @"b".
                [out deleteCharactersInRange:
                    NSMakeRange(out.length - 1, 1)];
                [out appendString:body];
                [out appendString:@"\""];
            } else {
                if (pendingSpace && out.length) {
                    [out appendString:@" "];
                }
                [out appendString:atString ? @"@\"" : @"\""];
                [out appendString:body];
                [out appendString:@"\""];
            }
            pendingSpace = NO;
            lastWasAtString = atString;
            i = j + 1;
            continue;
        }
        if (c == '\'') {
            NSUInteger j = i + 1;
            while (j < n) {
                unichar d = [src characterAtIndex:j];
                if (d == '\\') { j += 2; continue; }
                if (d == '\'') { break; }
                j++;
            }
            if (pendingSpace && out.length) {
                [out appendString:@" "];
            }
            [out appendString:keepLiterals
                ? [src substringWithRange:
                      NSMakeRange(i, j + 1 - i)]
                : @"'<chr>'"];
            pendingSpace = NO;
            lastWasAtString = NO;
            i = j + 1;
            continue;
        }
        if (pendingSpace && out.length) {
            [out appendString:@" "];
        }
        [out appendFormat:@"%C", c];
        pendingSpace = NO;
        lastWasAtString = NO;
        i++;
    }
    return out;
}

static NSString *NormalizedCode(NSString *src) {
    return NormalizedCodeMode(src, NO);
}

/// Explicit opt-in for needles asserting literal content.
static NSString *NormalizedCodeLiteral(NSString *src) {
    return NormalizedCodeMode(src, YES);
}

/// Needles get the same whitespace treatment as the code
/// they search (literal contents in needles use single
/// spaces, as in the sources).
static NSString *NormalizedNeedleMode(NSString *needle,
                                      BOOL keepLiterals) {
    if (!keepLiterals) {
        // Placeholder mode: a needle quoting @"https" must
        // match the @"<str>" placeholder in normalized code.
        return NormalizedCodeMode(needle, NO);
    }
    NSArray<NSString *> *parts = [needle
        componentsSeparatedByCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length) { [kept addObject:part]; }
    }
    return [kept componentsJoinedByString:@" "];
}

static NSString *NormalizedNeedle(NSString *needle) {
    return NormalizedNeedleMode(needle, NO);
}

static NSString *ReadSource(NSString *name) {
    for (NSString *prefix in @[@"Sources/", @"../Sources/",
                               @"../../Sources/"]) {
        NSString *path = [prefix stringByAppendingString:name];
        NSString *text = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
        if (text.length) {
            return NormalizedCode(text);
        }
    }
    return @"";
}

/// Same file, literal contents kept. Only for needles
/// explicitly marked ContainsLiteral (route-E r2 M5).
static NSString *ReadSourceLiteral(NSString *name) {
    for (NSString *prefix in @[@"Sources/", @"../Sources/",
                               @"../../Sources/"]) {
        NSString *path = [prefix stringByAppendingString:name];
        NSString *text = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
        if (text.length) {
            return NormalizedCodeLiteral(text);
        }
    }
    return @"";
}

static BOOL Contains(NSString *text, NSString *needle) {
    return [text rangeOfString:NormalizedNeedle(needle)]
               .location != NSNotFound;
}

/// Contains for ReadSourceLiteral text: the needle asserts
/// a string literal's content. Every use is a deliberate
/// opt-in; plain Contains needles cannot be faked by a log
/// string (route-E r2 M5).
static BOOL ContainsLiteral(NSString *text, NSString *needle) {
    return [text rangeOfString:NormalizedNeedleMode(needle, YES)]
               .location != NSNotFound;
}

/// Ordered/Slice for ReadSourceLiteral text (explicit
/// literal-content opt-in, same rule as ContainsLiteral).
static BOOL __attribute__((unused)) OrderedLiteral(NSString *text, NSString *first,
                           NSString *second) {
    NSRange a = [text rangeOfString:NormalizedNeedleMode(first, YES)];
    NSRange b = [text rangeOfString:NormalizedNeedleMode(second, YES)];
    return a.location != NSNotFound && b.location != NSNotFound &&
        a.location < b.location;
}

static NSString * __attribute__((unused)) SliceLiteral(NSString *text, NSString *start,
                              NSString *end) {
    NSRange a = [text rangeOfString:NormalizedNeedleMode(start, YES)];
    if (a.location == NSNotFound) { return @""; }
    NSRange rest = NSMakeRange(a.location, text.length - a.location);
    NSRange b = [text rangeOfString:NormalizedNeedleMode(end, YES)
                                options:0 range:rest];
    if (b.location == NSNotFound) { return @""; }
    return [text substringWithRange:
        NSMakeRange(a.location, b.location - a.location)];
}

/// YES when `first` occurs before `second` in `text`.
static BOOL Ordered(NSString *text, NSString *first,
                    NSString *second) {
    NSRange a = [text rangeOfString:NormalizedNeedle(first)];
    NSRange b = [text rangeOfString:NormalizedNeedle(second)];
    return a.location != NSNotFound &&
        b.location != NSNotFound && a.location < b.location;
}

/// Substring from `start` to the next `end` (method-body
/// slice, so a guard in one method cannot be fooled by
/// another method's text).
static NSString *Slice(NSString *text, NSString *start,
                       NSString *end) {
    NSRange a = [text rangeOfString:NormalizedNeedle(start)];
    if (a.location == NSNotFound) { return @""; }
    NSRange rest = NSMakeRange(a.location,
                               text.length - a.location);
    NSRange b = [text rangeOfString:NormalizedNeedle(end)
                                options:0 range:rest];
    if (b.location == NSNotFound) { return @""; }
    return [text substringWithRange:
        NSMakeRange(a.location, b.location - a.location)];
}

int main(void) {
    @autoreleasepool {
        // E-M1: the anchor reader itself — comments cannot
        // fake a needle, whitespace shape does not matter,
        // adjacent literals merge.
        CHECK(!Contains(NormalizedCode(
                  @"// cached.host != host\nint x;"),
                  @"cached.host != host"),
              "E-M1 comment cannot fake an anchor");
        CHECK(Contains(NormalizedCode(@"a  ==\n    b {"),
                       @"a == b {"),
              "E-M1 whitespace shape is normalized");
        CHECK(Contains(NormalizedCodeLiteral(
                  @"x = @\"foo \" @\"bar\";"),
                  @"foo bar"),
              "E-M1 adjacent literals merge (literal mode)");
        CHECK(!Contains(NormalizedCode(
                  @"log(@\"cached.host != host\");"),
                  @"cached.host != host"),
              "M5 log string cannot fake an anchor");
        CHECK(Contains(NormalizedCode(
                  @"log(@\"anything\");"),
                  @"log(@\"<str>\")"),
              "M5 literal placeholder keeps call shape");
        CHECK(!Contains(NormalizedCode(
                  @"#if 0\ncached.host != host\n#endif\nint x;"),
                  @"cached.host != host"),
              "M5 #if 0 cannot fake an anchor");
        CHECK(Contains(NormalizedCode(
                  @"#if 0\nint a;\n#else\ncached.host != host\n#endif"),
                  @"cached.host != host"),
              "M5 #else of #if 0 stays live");

        NSString *src = ReadSource(@"LCUpdaterUINativeTab.m");
        NSString *srcLiteral =
            ReadSourceLiteral(@"LCUpdaterUINativeTab.m");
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
            @"- (BOOL)controller:(UIViewController *)a");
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
            @"- (void)checkEmbeddedHostTabSwitch {");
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
            @"- (void)attachSourcesOverlayToController:");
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
            @"- (UIViewController *)controllerOfNativeTab:(id)tab {");
        CHECK(Contains(cache, @"if (entry.host != host) {"),
              "cache resets sides on host generation change");
        CHECK(Contains(cache, @"entry.uiTab = nil;") &&
              Contains(cache, @"entry.controller = nil;"),
              "generation change drops both cached sides");
        // Both restore branches (UITab and viewControllers
        // representations) refuse a previous host generation;
        // slice the reconcile method so the needle cannot be
        // satisfied by an unrelated comparison elsewhere.
        NSString *reconcile = Slice(src,
            @"- (void)reconcileOverlayTweaksTabForHost:",
            @"- (void)syncSourcesOverlay {");
        NSString *reconcileLiteral = SliceLiteral(srcLiteral,
            @"- (void)reconcileOverlayTweaksTabForHost:",
            @"- (void)syncSourcesOverlay {");
        CHECK(reconcile.length > 0 &&
              Contains(reconcile, @"cached.host != host") &&
              ContainsLiteral(reconcileLiteral,
                  @"Tweaks restore skipped (cached tab from previous host)"),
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
            @"- (void)finishBadgePoll {");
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
