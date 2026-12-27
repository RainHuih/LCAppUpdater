// LCAppUpdater — UIAddOns migration decisions (Foundation
// only, host-testable). LiveContainer 3.8.17+ loads host UI
// plugins only from Documents/Tweaks/UIAddOns (#39); the
// plugin copies itself there from the legacy Tweaks root so
// upgrading LiveContainer needs no manual file move.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCUpdaterUIAddOnsMigrationAction) {
    /// Self already loads from UIAddOns; nothing to do.
    LCUpdaterUIAddOnsMigrationSkipAlreadyThere,
    /// Self is not under a Tweaks root we own; do not copy
    /// arbitrary loaded images into host plugin storage.
    LCUpdaterUIAddOnsMigrationSkipOutsideTweaks,
    /// LCAppUpdater.dylib.disabled exists in UIAddOns: the
    /// user turned the plugin off in the host manager.
    /// Never resurrect it.
    LCUpdaterUIAddOnsMigrationSkipDisabled,
    /// UIAddOns copy already byte-identical (same SHA).
    LCUpdaterUIAddOnsMigrationSkipIdentical,
    /// Copy (or overwrite a stale copy) into UIAddOns.
    LCUpdaterUIAddOnsMigrationCopy,
    /// Tombstone present and no UIAddOns copy: the user
    /// deleted the UIAddOns copy in our Tweaks page.
    /// Never copy it back from the root copy.
    LCUpdaterUIAddOnsMigrationSkipTombstone,
    /// UIAddOns copy differs and is newer than the root
    /// copy (manual newer install): never downgrade it.
    LCUpdaterUIAddOnsMigrationSkipTargetNewer,
    /// UIAddOns target is a symlink: never follow or
    /// replace through a link planted at our load path.
    LCUpdaterUIAddOnsMigrationSkipTargetSymlink,
};

/// YES when path sits directly in <root>/UIAddOns.
FOUNDATION_EXPORT BOOL LCUpdaterPathIsInUIAddOns(
    NSString * _Nullable path, NSString * _Nullable tweaksRoot);

/// <root>/UIAddOns/LCAppUpdater.dylib, or nil without root.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterUIAddOnsTargetPath(NSString * _Nullable tweaksRoot);

/// The other copy location for self-update sync: root copy
/// <-> UIAddOns copy. Nil when destination is neither
/// (renamed variant, subfolder, outside the root).
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterUIAddOnsSiblingPath(NSString * _Nullable destination,
                            NSString * _Nullable tweaksRoot);

FOUNDATION_EXPORT LCUpdaterUIAddOnsMigrationAction
LCUpdaterUIAddOnsMigrationDecision(
    NSString * _Nullable selfPath,
    NSString * _Nullable tweaksRoot,
    BOOL disabledCopyExists,
    BOOL targetExists,
    BOOL targetIdentical,
    BOOL tombstoneExists,
    BOOL targetIsSymlink,
    BOOL targetNewer);

/// Tombstone marker: <root>/UIAddOns/.lcappupdater-removed.
/// Written when the user deletes/disables the UIAddOns
/// self copy in our Tweaks page, so root-copy migration
/// and self-update sibling sync never resurrect it.
/// Cleared when a UIAddOns copy is present again (manual
/// reinstall / re-enable). Nil without root.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterUIAddOnsTombstonePath(NSString * _Nullable tweaksRoot);
FOUNDATION_EXPORT BOOL LCUpdaterUIAddOnsTombstoneExists(
    NSString * _Nullable tweaksRoot);
FOUNDATION_EXPORT BOOL LCUpdaterUIAddOnsWriteTombstone(
    NSString * _Nullable tweaksRoot);
FOUNDATION_EXPORT BOOL LCUpdaterUIAddOnsClearTombstone(
    NSString * _Nullable tweaksRoot);

/// YES when an existing, non-identical target is newer
/// than self by modification time: a manual newer
/// install must not be downgraded by root migration.
/// (No version is readable from a bare dylib copy, so
/// SHA-difference + mtime is the available signal; a
/// manual older install also reads "newer" and is
/// likewise left alone, which respects the install.)
FOUNDATION_EXPORT BOOL LCUpdaterUIAddOnsTargetIsNewer(
    BOOL targetExists, BOOL targetIdentical,
    NSTimeInterval targetModified, NSTimeInterval selfModified);

/// YES when a host tabBarItems array contains our tag.
/// Elements may be tag strings, dictionaries carrying
/// tag/id/identifier, or model objects answering one of
/// those selectors with a string. Anything else: NO.
FOUNDATION_EXPORT BOOL LCUpdaterTabBarItemsContainTag(
    NSArray * _Nullable items, NSString * _Nullable tag);

/// Host multi-LC status (LCSharedUtils multiLCStatus):
/// 0 = main LiveContainer, non-zero = secondary.
/// -1 when the host does not expose it (old LC / probe
/// shape unknown): callers must not guard on unknown.
FOUNDATION_EXPORT NSInteger LCUpdaterMultiLCStatus(void);

/// Atomic copy: temp file in the destination directory,
/// fsync, rename over the destination, fsync directory.
/// Source must be a regular file (symlink refused);
/// an existing destination must be a regular file
/// (symlink/other refused, re-checked before rename
/// so a raced-in link is never replaced through).
/// NO on any failure (temp cleaned up).
FOUNDATION_EXPORT BOOL LCUpdaterAtomicCopyFile(
    NSString *source, NSString *destination);

/// New-LC entry decision: the official host tab replaces
/// the Sources overlay only when the helper class exists
/// AND tab registration succeeded. Either missing keeps
/// the overlay (old LC, or registration failure).
FOUNDATION_EXPORT BOOL LCUpdaterHostTabSuppressesOverlay(
    BOOL helperPresent, BOOL tabRegistered);

/// Host tab-layout hiding (LiveContainer 3.8.17+): the
/// host persists hidden tab ids in UserDefaults key
/// LCHiddenTabs (string array; "settings" can never be
/// hidden). There is no official API, so the opt-in
/// switch merges/removes exactly our two ids and leaves
/// every other entry (the user's own hidden tabs) as-is.
/// Order preserved, duplicates and non-strings dropped.
FOUNDATION_EXPORT NSArray<NSString *> *
LCUpdaterHiddenTabsByApplying(BOOL hideSourcesAndTweaks,
                              NSArray * _Nullable existing);

/// YES for our own dylib copy at either load location:
/// "LCAppUpdater.dylib" (legacy Tweaks root) or
/// "UIAddOns/LCAppUpdater.dylib", each with optional
/// ".disabled" suffix, any letter case. Used so the
/// Tweaks list never double-counts the plugin and
/// disable/delete of the UIAddOns copy warns first.
FOUNDATION_EXPORT BOOL LCUpdaterRelativePathIsSelfPluginCopy(
    NSString * _Nullable relativePath);

NS_ASSUME_NONNULL_END
