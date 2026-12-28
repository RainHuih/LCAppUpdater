// LCAppUpdater — card detent height policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// The sentinel defense that keeps a leaked
// UIStackViewSpacingUseDefault (FLT_MAX) or a non-finite
// measure from sizing a card sheet to full screen lives
// here, not in the UIKit file, so the exact function the
// 2026-12-28 device incident produced has host tests
// (route-E r2 M2).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Detent-height defense: a measured height that is
/// non-finite, non-positive or astronomical (>1e6, e.g.
/// the FLT_MAX UIStackViewSpacingUseDefault sentinel
/// leaking into a total) falls back. A legit long-content
/// measure above 10000 clamps to 10000 instead of being
/// zeroed (route-D r2 M1); the resolver's MIN(maximum)
/// caps it on screen. Pure.
CGFloat LCUpdaterSanitizedCardHeight(CGFloat height,
                                     CGFloat fallback);

NS_ASSUME_NONNULL_END
