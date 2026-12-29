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
    /// Self loads from a non-root folder under the Tweaks
    /// root (global/, a per-app folder, nested UIAddOns).
    /// Only the legacy root copy migrates: copying a global/
    /// copy into UIAddOns would leave both in place and the
    /// host would load the plugin twice.
    LCUpdaterUIAddOnsMigrationSkipNotLegacyRoot,
    /// A global/ copy already exists beside the root copy:
    /// migrating the root copy into UIAddOns would create a
    /// third copy and the host would load global + UIAddOns
    /// twice. The existing copies need resolving first.
    LCUpdaterUIAddOnsMigrationSkipGlobalCopyExists,
};

/// YES when path sits directly in <root>/UIAddOns. The
/// folder spelling compares case-insensitively (APFS
/// resolves "uiaddons" to the same directory, and a
/// case-sensitive check read a lowercase-spelled copy as
/// "not UIAddOns" and mirrored self-update beside it).
FOUNDATION_EXPORT BOOL LCUpdaterPathIsInUIAddOns(
    NSString * _Nullable path, NSString * _Nullable tweaksRoot);

/// <root>/UIAddOns/LCAppUpdater.dylib, or nil without root.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterUIAddOnsTargetPath(NSString * _Nullable tweaksRoot);

/// The other copy location for self-update sync: root copy
/// <-> UIAddOns copy. Nil when destination is neither
/// (renamed variant, global/, ordinary subfolder, outside
/// the root), and nil when tweaksRoot does not name a Tweaks
/// root (last component "Tweaks", any case): a caller that
/// derives the root from the destination's parent otherwise
/// invents a nested fake sibling ("global/UIAddOns/...",
/// "App/UIAddOns/...") and reports a sync that never reached
/// the real UIAddOns copy.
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

/// Same, also told whether a global/ copy exists: with one
/// present, root migration would create a third copy
/// (global injects into the host, UIAddOns loads there
/// too), so it skips instead. Callers that can stat
/// <root>/global/LCAppUpdater.dylib should use this entry.
FOUNDATION_EXPORT LCUpdaterUIAddOnsMigrationAction
LCUpdaterUIAddOnsMigrationDecisionWithGlobalCopy(
    NSString * _Nullable selfPath,
    NSString * _Nullable tweaksRoot,
    BOOL disabledCopyExists,
    BOOL targetExists,
    BOOL targetIdentical,
    BOOL tombstoneExists,
    BOOL targetIsSymlink,
    BOOL targetNewer,
    BOOL globalCopyExists);

/// Test-only: tombstone path spec; production checks existence via LCUpdaterUIAddOnsTombstoneExists (fd-based).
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
/// The destination directory itself must be a real
/// directory, opened O_NOFOLLOW and pinned by fd: a
/// symlinked UIAddOns directory never receives the copy
/// outside the Tweaks root. NO on any failure (temp
/// cleaned up).
FOUNDATION_EXPORT BOOL LCUpdaterAtomicCopyFile(
    NSString *source, NSString *destination);

/// New-LC entry decision: the official host tab replaces
/// the Sources overlay only when the helper class exists
/// AND tab registration succeeded. Either missing keeps
/// the overlay (old LC, or registration failure).
FOUNDATION_EXPORT BOOL LCUpdaterHostTabSuppressesOverlay(
    BOOL helperPresent, BOOL tabRegistered);

/// YES for our own dylib copy at any load location:
/// "LCAppUpdater.dylib" (legacy Tweaks root),
/// "UIAddOns/LCAppUpdater.dylib" (new-LC host plugin) or
/// "global/LCAppUpdater.dylib" (new-LC global folder),
/// each with optional ".disabled" suffix, any letter
/// case. Used so the Tweaks list never double-counts
/// the plugin and disable/delete of the UIAddOns copy
/// warns first.
FOUNDATION_EXPORT BOOL LCUpdaterRelativePathIsSelfPluginCopy(
    NSString * _Nullable relativePath);

NS_ASSUME_NONNULL_END
