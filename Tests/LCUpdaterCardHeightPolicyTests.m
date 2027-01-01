// LCAppUpdater — host tests for the card-height sentinel
// defense (route-E r2 M2). The 2026-12-28 device incident:
// customSpacingAfterView: read back UIStackViewSpacingUseDefault
// (FLT_MAX), the row total became FLT_MAX and the detent
// clamped near full-screen with the buttons behind the
// keyboard. The pure function is tested directly; the
// spacing branch that feeds it stays in UIKit, so it is
// pinned as a source anchor inside its method slice.

#import <Foundation/Foundation.h>
#include <float.h>
#include <math.h>
#include <stdio.h>
#import "LCUpdaterCardHeightPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s\n", name); \
        failures++; \
    } else { \
        printf("PASS: %s\n", name); \
    } \
} while (0)

static BOOL Near(CGFloat a, CGFloat b) {
    return fabs(a - b) < 0.001;
}

int main(void) {
    @autoreleasepool {
        const CGFloat fb = 240;
        // Sentinel / non-finite / non-positive -> fallback.
        CHECK(Near(LCUpdaterSanitizedCardHeight(-1, fb), fb),
              "negative height falls back");
        CHECK(Near(LCUpdaterSanitizedCardHeight(0, fb), fb),
              "zero height falls back");
        CHECK(Near(LCUpdaterSanitizedCardHeight(NAN, fb), fb),
              "NaN height falls back");
        CHECK(Near(LCUpdaterSanitizedCardHeight(INFINITY, fb), fb),
              "+inf height falls back");
        CHECK(Near(LCUpdaterSanitizedCardHeight(-INFINITY, fb), fb),
              "-inf height falls back");
        CHECK(Near(LCUpdaterSanitizedCardHeight(FLT_MAX, fb), fb),
              "FLT_MAX spacing sentinel falls back");
        CHECK(Near(LCUpdaterSanitizedCardHeight(1e6 + 1, fb), fb),
              "astronomical height falls back");
        CHECK(Near(LCUpdaterSanitizedCardHeight(FLT_MAX, 0), 0),
              "sentinel with zero fallback stays zero");
        // Legit measures pass through; long content clamps
        // at 10000 instead of falling back (route-D r2 M1).
        CHECK(Near(LCUpdaterSanitizedCardHeight(320, fb), 320),
              "normal height passes through");
        CHECK(Near(LCUpdaterSanitizedCardHeight(10000, fb), 10000),
              "10000 passes through");
        CHECK(Near(LCUpdaterSanitizedCardHeight(10001, fb), 10000),
              "10001 clamps to 10000, not fallback");
        CHECK(Near(LCUpdaterSanitizedCardHeight(1e6, fb), 10000),
              "1e6 clamps to 10000, not fallback");
        CHECK(Near(LCUpdaterSanitizedCardHeight(0.5, fb), 0.5),
              "sub-point positive height passes through");

        // Spacing branch anchor: inside RowIntrinsicHeight,
        // a customSpacing readback equal to the FLT_MAX
        // sentinel must select stack.spacing, and any other
        // spacing goes through the sanitizer.
        NSString *ui = nil;
        for (NSString *prefix in @[@"Sources/", @"../Sources/",
                                   @"../../Sources/"]) {
            ui = [NSString stringWithContentsOfFile:
                      [prefix stringByAppendingString:
                          @"LCUpdaterUI.m"]
                                           encoding:NSUTF8StringEncoding
                                              error:nil];
            if (ui.length) { break; }
        }
        CHECK(ui.length > 0, "UI source readable for spacing anchor");
        NSRange start = [ui rangeOfString:
            @"LCUpdaterRowIntrinsicHeight(UIView *row"];
        NSString *slice = @"";
        if (start.location != NSNotFound) {
            NSRange rest = NSMakeRange(start.location,
                                       ui.length - start.location);
            NSRange end = [ui rangeOfString:
                @"LCUpdaterSanitizedCardHeight(\n            MAX(explicit, total)"
                                    options:0 range:rest];
            if (end.location != NSNotFound) {
                slice = [ui substringWithRange:
                    NSMakeRange(start.location,
                                end.location - start.location)];
            }
        }
        CHECK(slice.length > 0, "row intrinsic height slice found");
        CHECK([slice rangeOfString:@"customSpacingAfterView:"].location !=
                  NSNotFound &&
              [slice rangeOfString:@"UIStackViewSpacingUseDefault"].location !=
                  NSNotFound &&
              [slice rangeOfString:@"? stack.spacing"].location !=
                  NSNotFound &&
              [slice rangeOfString:@"LCUpdaterSanitizedCardHeight("].location !=
                  NSNotFound,
              "spacing sentinel branch selects stack.spacing in slice");

        // The restored frame can synchronously trigger another
        // viewDidLayoutSubviews before the caller caches the height.
        NSRange helper = [ui rangeOfString:@"CGFloat LCUpdaterStackNaturalHeight("];
        NSString *body = helper.location == NSNotFound ? @"" :
            [[[ui substringFromIndex:helper.location]
                componentsSeparatedByString:@"\n}"] firstObject];
        NSUInteger guard = [body rangeOfString:@"*remeasuring = YES"].location;
        NSUInteger restore = [body rangeOfString:@"controller.view.frame = savedFrame"].location;
        NSUInteger layout = [body rangeOfString:@"[controller.view layoutIfNeeded]"
                                       options:NSBackwardsSearch].location;
        NSUInteger clear = [body rangeOfString:@"*remeasuring = NO"].location;
        CHECK(guard < restore && restore < layout && layout < clear && clear != NSNotFound,
              "guard covers layout after restoring the card frame (#41)");
    }
    return failures ? 1 : 0;
}
