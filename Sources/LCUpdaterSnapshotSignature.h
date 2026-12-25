// LCAppUpdater — snapshot display signature (precomputed off-main).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterModel.h"

NS_ASSUME_NONNULL_BEGIN

/// FNV-1a display signature over everything the list pages
/// render or act on (see the implementation for the field
/// list). Pure over the snapshot's immutable contents and
/// safe on any queue; the per-app subhash cache is
/// lock-guarded. Returns nil for a nil snapshot.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterComputeSnapshotDisplaySignature(
    LCUpdaterSnapshot * _Nullable snapshot);

/// Seal a fully assembled snapshot with its display
/// signature, computed on the caller's (background) queue
/// before publish, so the main thread never pays the
/// 8000-app hash on apply. Call exactly once, after the
/// last field mutation (fillMatches); a sealed snapshot is
/// immutable. Display-derived copies must NOT copy the
/// seal — their contents differ, so they stay unsealed and
/// take the LRU fallback in LCUpdaterSnapshotDisplaySignatureCached.
FOUNDATION_EXPORT void LCUpdaterSealSnapshotDisplaySignature(
    LCUpdaterSnapshot * _Nullable snapshot);

NS_ASSUME_NONNULL_END
