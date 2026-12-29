// LCAppUpdater — storage cleanup eligibility policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Pure rules behind Settings > Data > Storage. The page shows one
// row per category with a one-tap clean; this policy decides what a
// clean may delete and what the category totals are, so the rules
// are host-testable without touching the file system:
//
// - Downloaded IPAs: every archived IPA. Clean Selected is an
//   explicit, confirmed user action, so it deletes a designated
//   pre-update backup too — the backup flag only exempts the
//   rollback copy from automatic pruning, never from a clean the
//   user asked for (Clear All in Downloads behaves the same).
//   What still blocks an explicit clean is an archive another
//   flow is actively using: an install handoff to LiveContainer
//   still pending inside its protection window (the archive may
//   be mid-install), a download of
//   the same bundle ID + version is currently in progress/paused
//   (the archive is the copy that download is refreshing), its
//   install confirm card is presenting, an unexpired pending
//   background-download outcome references it, it is inside its
//   in-flight exemption window, or its release-alias recording
//   is still pending for an unfinished handoff — the same
//   exemption set automatic pruning honors.
// - Duplicate IPAs: copies beyond the keeper within one bundle ID +
//   version group whose size also matches the keeper's AND whose
//   validated actual SHA-256 (exactly 64 hex digits, recorded at
//   archive time) is present on both copies and equal. Same
//   bundle/version/size/build alone does not prove two files are
//   byte-identical, and a source-declared SHA-256 is not the
//   file's actual hash, so neither proves a duplicate. The keeper is the newest protected copy when the
//   group has one (it is the copy that stays), otherwise the
//   newest copy. A redundant copy carrying any protection other
//   than the backup flag also stays; a backup-only redundant
//   copy is eligible, since the keeper holds identical bytes. Archives without a bundle ID or version cannot be
//   proven duplicates and never appear here. Duplicate bytes are a
//   subset of Downloaded IPAs and are excluded from the grand
//   total so nothing is counted twice.
// - Tweak backups and the cache categories (source, icon,
//   translation, other): eligible unless an item is marked in use
//   (e.g. resume data a paused download still needs). Clearing a
//   cache never touches settings, source health, or error state —
//   those live outside the cache files and the next refresh
//   rebuilds the cache.
//
// Callers re-run this policy on a fresh snapshot at deletion time,
// so an item that became protected after the confirm card was shown
// is kept, and the freed amount is summed from files actually
// deleted, never from the card's estimate.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCUpdaterStorageCategory) {
    LCUpdaterStorageCategoryDownloadedIPAs = 0,
    LCUpdaterStorageCategoryDuplicateIPAs,
    LCUpdaterStorageCategoryTweakBackups,
    LCUpdaterStorageCategorySourceCache,
    LCUpdaterStorageCategoryIconCache,
    LCUpdaterStorageCategoryTranslationCache,
    LCUpdaterStorageCategoryOtherCaches,
};

/// Why an item is protected. Any bit set = protected from
/// automatic deletion; an explicit user clean (Clean Selected)
/// ignores the pre-update-backup bit alone — see
/// isProtectedFromExplicitClean.
typedef NS_OPTIONS(NSUInteger, LCUpdaterStorageProtection) {
    LCUpdaterStorageProtectionNone = 0,
    /// Install handoff to LiveContainer still pending (<30 min).
    LCUpdaterStorageProtectionInstallHandoff = 1 << 0,
    /// Designated pre-update backup (feature 2 flag).
    LCUpdaterStorageProtectionPreUpdateBackup = 1 << 1,
    /// A download of the same bundle ID + version is in progress
    /// or paused, or the file is otherwise currently needed.
    LCUpdaterStorageProtectionInUse = 1 << 2,
    /// Install confirm card on screen or queued for this IPA.
    LCUpdaterStorageProtectionConfirmPresenting = 1 << 3,
    /// Unexpired pending background-download outcome references
    /// this archive (or claims it as its backup).
    LCUpdaterStorageProtectionPendingOutcome = 1 << 4,
    /// Just committed / just looked up: confirm or pending
    /// registration has not landed yet.
    LCUpdaterStorageProtectionInFlightExemption = 1 << 5,
    /// Release-alias recording still pending for an unfinished
    /// install handoff of this archive.
    LCUpdaterStorageProtectionAliasPending = 1 << 6,
};

/// One file considered for cleanup, reduced to what the policy
/// needs. `bundleIdentifier`/`version` are only set for archives.
@interface LCUpdaterStorageItem : NSObject
/// Identity (for archive items the folded path key):
/// grouping/protection/duplicate comparisons only.
@property (nonatomic, copy) NSString *path;
/// Original on-disk spelling for file-system operations;
/// defaults to `path`. Archive items carry the folded key
/// in `path`, so deleting/hashing through `path` failed
/// containment on every file (Storage clean freed 0).
@property (nonatomic, copy, nullable) NSString *fileSystemPath;
@property (nonatomic, assign) int64_t size;
@property (nonatomic, strong, nullable) NSDate *modifiedDate;
@property (nonatomic, copy, nullable) NSString *bundleIdentifier;
@property (nonatomic, copy, nullable) NSString *version;
/// Build number for archives when recorded; nil when unknown.
/// Display/grouping only — never duplicate proof.
@property (nonatomic, copy, nullable) NSString *buildVersion;
@property (nonatomic, assign) LCUpdaterStorageProtection protection;
@property (nonatomic, readonly) BOOL isProtected;
/// YES when an explicit, user-confirmed clean must still keep
/// this item: any protection bit other than the designated
/// pre-update backup. The backup flag guards the rollback copy
/// against automatic pruning; it does not override the user
/// explicitly selecting the category and confirming the clean.
@property (nonatomic, readonly) BOOL isProtectedFromExplicitClean;
/// Indexed ACTUAL SHA-256 for archives when recorded (the only
/// duplicate proof, validated as 64 hex digits by the policy);
/// nil when unknown. Never a source-declared hash.
@property (nonatomic, copy, nullable) NSString *sha256;
/// File identity snapshot (inode + mtime sec/nsec) for fd-based
/// contained deletion: a file changed since enumeration is kept.
/// Zero inode = unknown, deletion fails closed.
@property (nonatomic, assign) uint64_t inode;
@property (nonatomic, assign) int64_t mtimeSec;
@property (nonatomic, assign) int64_t mtimeNsec;
+ (instancetype)itemWithPath:(NSString *)path
                        size:(int64_t)size
                modifiedDate:(nullable NSDate *)modifiedDate
            bundleIdentifier:(nullable NSString *)bundleIdentifier
                     version:(nullable NSString *)version
                  protection:(LCUpdaterStorageProtection)protection;
@end

/// Count/byte totals for one category row. `eligible` is what a
/// clean would delete right now; `protected` is what it must keep.
/// total == eligible + protected, always.
@interface LCUpdaterStorageSummary : NSObject
@property (nonatomic, assign) NSUInteger totalCount;
@property (nonatomic, assign) int64_t totalBytes;
@property (nonatomic, assign) NSUInteger eligibleCount;
@property (nonatomic, assign) int64_t eligibleBytes;
@property (nonatomic, assign) NSUInteger protectedCount;
@property (nonatomic, assign) int64_t protectedBytes;
@end

/// Protection mask for one archive from its live state. The handoff
/// protects only while unexpired (`handoffExpiry` after `now`; a
/// completed or expired handoff passes nil/an old date and does not
/// protect). An expiry more than 24 hours out is corrupt/future-
/// dated and does not protect. A missing `now` means the handoff
/// state is unknown and fails closed: the archive stays protected.
FOUNDATION_EXPORT LCUpdaterStorageProtection
LCUpdaterStorageArchiveProtection(BOOL preUpdateBackup,
                                  NSDate * _Nullable handoffExpiry,
                                  NSDate * _Nullable now,
                                  BOOL activeDownloadMatches);

/// Grouping key for duplicate detection: trimmed, case-insensitive
/// bundle ID + version with one leading "v" stripped ("v1.2" and
/// "1.2" are the same release). Nil when either side is empty —
/// such an archive is never a proven duplicate.
FOUNDATION_EXPORT NSString * _Nullable LCUpdaterStorageDuplicateGroupKey(
    NSString * _Nullable bundleIdentifier,
    NSString * _Nullable version);

/// Summary for a plain category (downloaded IPAs, tweak backups,
/// caches): eligible = unprotected. Duplicate paths (standardized
/// or case-variant spellings) count once with protection merged —
/// a protected listing of a path protects it however the copies
/// are ordered, and listings that disagree on size/date/identity
/// protect it too; negative sizes clamp to 0; items without a
/// path are ignored.
FOUNDATION_EXPORT LCUpdaterStorageSummary *LCUpdaterStorageCategorySummary(
    NSArray<LCUpdaterStorageItem *> * _Nullable items);

/// The unprotected items of a plain category, in input order —
/// exactly the set a clean may delete.
FOUNDATION_EXPORT NSArray<LCUpdaterStorageItem *> *
LCUpdaterStorageEligibleItems(
    NSArray<LCUpdaterStorageItem *> * _Nullable items);

/// Redundant copies across all bundle ID + version groups with
/// more than one copy, keeper excluded (see header). Includes
/// protected redundant copies so the summary can show what is
/// kept; use LCUpdaterStorageEligibleItems on the result for the
/// deletable set. Sorted by path for determinism.
FOUNDATION_EXPORT NSArray<LCUpdaterStorageItem *> *
LCUpdaterStorageDuplicateItems(
    NSArray<LCUpdaterStorageItem *> * _Nullable archiveItems);

/// Duplicate category summary: total = redundant copies (keeper
/// excluded), split into eligible/protected.
FOUNDATION_EXPORT LCUpdaterStorageSummary *
LCUpdaterStorageDuplicateSummary(
    NSArray<LCUpdaterStorageItem *> * _Nullable archiveItems);

/// YES for atomic-write temp file names (Foundation atomic
/// writes, "<name>.<UUID>.tmp", "<name>.part", hidden temp files):
/// never counted or deleted by a storage clean, since a write may
/// be in flight under that name.
FOUNDATION_EXPORT BOOL LCUpdaterStorageIsAtomicTempFileName(
    NSString * _Nullable fileName);

/// Duplicate-clean eligibility re-run on a fresh snapshot: of the
/// requested paths, those still redundant duplicates (keeper
/// excluded) and unprotected right now. A path that became the
/// keeper, became protected, or stopped being a proven duplicate
/// (size/SHA changed) is not returned.
FOUNDATION_EXPORT NSSet<NSString *> *
LCUpdaterStorageDuplicateEligiblePaths(
    NSArray<LCUpdaterStorageItem *> * _Nullable freshArchiveItems,
    NSArray<NSString *> * _Nullable requestedPaths);

/// A05 disk precheck decision: YES when the write may proceed.
/// Unknown free space (filesystem attrs unavailable) and
/// non-positive need always proceed — the precheck must never
/// block on missing information; a known free amount (zero
/// included) below the need blocks.
FOUNDATION_EXPORT BOOL LCUpdaterFreeSpaceAllowsBytes(
    int64_t freeBytes, BOOL freeKnown, int64_t neededBytes);

/// Free bytes on the volume holding `path` (nearest existing
/// ancestor), or -1 when unknown. Pair with
/// LCUpdaterFreeSpaceAllowsBytes(free, free >= 0, needed).
FOUNDATION_EXPORT int64_t LCUpdaterFreeDiskBytesAtPath(
    NSString * _Nullable path);

/// Grand total across category summaries. The duplicate summary
/// must NOT be passed in: its bytes are already inside the
/// downloaded-IPAs total.
FOUNDATION_EXPORT int64_t LCUpdaterStorageGrandTotalBytes(
    NSArray<LCUpdaterStorageSummary *> * _Nullable summaries);

/// Selection toggle for the Clean Selected bar: returns the
/// new selection set (category NSNumber keys). A selected
/// category always deselects; an unselected one joins only
/// when cleanable, evicting its Downloaded/Duplicate
/// counterpart (duplicates are a subset of downloads).
/// Pure: the selection changes only through this function,
/// never as a side effect of a snapshot refresh.
FOUNDATION_EXPORT NSSet<NSNumber *> *
LCUpdaterStorageToggleSelection(NSSet<NSNumber *> * _Nullable selected,
                                LCUpdaterStorageCategory category,
                                BOOL cleanable);

/// Clean Selected total: full recompute from the current
/// selection set against the current summaries (single
/// source of truth; no incremental accumulation). The
/// Duplicate bytes are skipped when Downloaded is also
/// selected (subset), negative eligible bytes clamp to 0,
/// and the sum saturates at INT64_MAX.
FOUNDATION_EXPORT int64_t LCUpdaterStorageSelectedEligibleBytes(
    NSSet<NSNumber *> * _Nullable selected,
    NSDictionary<NSNumber *, LCUpdaterStorageSummary *> * _Nullable
        summaries);

NS_ASSUME_NONNULL_END
