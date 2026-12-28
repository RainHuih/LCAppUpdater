// LCAppUpdater — card detent height policy. See the header.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterCardHeightPolicy.h"
#import <math.h>

CGFloat LCUpdaterSanitizedCardHeight(CGFloat height,
                                     CGFloat fallback) {
    // Sentinel defense without punishing legit long
    // content (route-D r2 M1): only non-finite, non-
    // positive or astronomical values (FLT_MAX spacing
    // sentinel class) fall back; a real measure above
    // 10000 (500-line message) clamps to 10000 and the
    // detent resolver's MIN(maximum) caps it on screen.
    if (!isfinite(height) || height <= 0 || height > 1e6) {
        return fallback;
    }
    return MIN(height, 10000);
}
