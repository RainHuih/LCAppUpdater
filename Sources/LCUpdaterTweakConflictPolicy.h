// LCAppUpdater — tweak enable-conflict precheck policy
// (Foundation only).
//
// Before a tweak is enabled, warn when it would collide with an
// already-enabled tweak in an overlapping scope. The scope
// model follows the host shape: on new LC a direct global/
// tweak is injected everywhere, a direct UIAddOns/ tweak loads
// in the host only, and a Tweaks-root stray loads nowhere; on
// old LC the root is the everywhere scope and global//UIAddOns
// are ordinary folders. A folder tweak overlaps its own folder
// plus the everywhere scope. Two collisions are detected:
//   (a) same display name (case-insensitive, ".disabled"
//       stripped) — the same tweak would be injected twice;
//   (b) same update-source identity (kind + repo/URL) bound to
//       another enabled tweak — two live copies tracking one
//       source.
// The candidate itself, folders and TweakLoader never conflict.
// Batch enables also check candidates against each other, so
// enabling two colliding disabled copies in one batch warns
// even though neither was enabled beforehand.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCUpdaterTweakConflictKind) {
    LCUpdaterTweakConflictDuplicateName,
    LCUpdaterTweakConflictSameSource,
};

/// Plain descriptor for one tweak, decoupled from the tweak
/// manager so the policy is host-testable.
@interface LCUpdaterTweakConflictDescriptor : NSObject
@property (nonatomic, copy) NSString *relativePath; // "Foo.dylib[.disabled]" / "Folder/Bar.dylib"
@property (nonatomic, copy) NSString *displayName;
@property (nonatomic, assign) BOOL isEnabled;
@property (nonatomic, assign) BOOL isFolder;
@property (nonatomic, assign) BOOL isTweakLoader;
/// Normalized source identity from
/// LCUpdaterTweakConflictSourceIdentity, or nil when unbound.
@property (nonatomic, copy, nullable) NSString *sourceIdentity;
/// Bound asset name (normalized lower in policy), nil = unspecified.
@property (nonatomic, copy, nullable) NSString *sourceAssetName;
/// Source is a .deb package: its sibling dylibs share one binding.
@property (nonatomic, assign) BOOL sourceIsDebPackage;
/// Member file name inside the .deb this tweak came from, when
/// known. Two deb-bound tweaks naming the same member are one
/// tweak twice, however they were renamed on disk; different
/// members are legitimate siblings. Nil = unknown (the stored
/// binding does not record it yet), which keeps the legacy
/// same-folder sibling suppression.
@property (nonatomic, copy, nullable) NSString *sourceMemberName;
+ (instancetype)descriptorWithRelativePath:(NSString *)relativePath
                               displayName:(NSString *)displayName
                                 isEnabled:(BOOL)isEnabled
                                  isFolder:(BOOL)isFolder
                             isTweakLoader:(BOOL)isTweakLoader
                            sourceIdentity:(nullable NSString *)sourceIdentity;
@end

@interface LCUpdaterTweakConflict : NSObject
@property (nonatomic, copy) NSString *candidatePath;
@property (nonatomic, copy) NSString *candidateName;
@property (nonatomic, copy) NSString *existingPath;
@property (nonatomic, copy) NSString *existingName;
@property (nonatomic, assign) LCUpdaterTweakConflictKind kind;
/// NO for batch-internal pairs (neither enabled yet).
@property (nonatomic, assign) BOOL existingIsEnabled;
@end

/// Normalized update-source base identity (kind + repo/URL).
/// Same-source also compares sourceAssetName (see descriptor):
/// both unspecified match, exactly one unspecified does not
/// (an unspecified asset is not proof of the same asset).
/// GitHub repos compare case-insensitively with any github.com
/// prefix / ".git" suffix stripped; URLs compare with scheme
/// and host lowercased, the fragment and an explicit default
/// port (:443 https, :80 http) dropped, percent-escapes of
/// unreserved characters decoded ("%7E" = "~"), other escape
/// hex uppercased, and query items sorted.
/// Returns nil when kind or its repo/URL is empty.
NSString * _Nullable LCUpdaterTweakConflictSourceIdentity(
    NSString * _Nullable kind, NSString * _Nullable repo,
    NSString * _Nullable urlString);

/// Display name normalized for duplicate detection: trimmed,
/// ".disabled" suffix stripped, canonically composed (NFC/NFD
/// twins are one name) and lowercased.
NSString *LCUpdaterTweakConflictNormalizedName(NSString * _Nullable displayName);

/// Whether two tweak relative paths can be injected into the
/// same process on a host with the given shape. New host
/// (LiveContainer 3.8.17+): directly in global/ injects
/// everywhere, directly in UIAddOns/ is host-only, and a
/// Tweaks-root stray is not loaded at all (it overlaps
/// nothing — warning on it was a false positive for every
/// same-named copy). Old host: the Tweaks root injects
/// everywhere and global//UIAddOns are ordinary folders.
/// Nested paths below global/ or UIAddOns/ are ordinary
/// folder scope either way: the host loads those folders
/// non-recursively. Malformed paths (empty leaf, trailing
/// slash) overlap nothing.
BOOL LCUpdaterTweakConflictScopesOverlapForHost(
    NSString *relativePathA, NSString *relativePathB,
    BOOL newHost);
/// Test-only: plain entry probes the running host (file-static probe); production passes the host flag explicitly.
/// Same, probing the running host (LCUITweakHelper tab API,
/// the same signal the tweak manager uses for global/).
BOOL LCUpdaterTweakConflictScopesOverlap(NSString *relativePathA,
                                         NSString *relativePathB);

/// Conflicts for enabling `candidates` given every tweak in
/// `all` (which may include the candidates themselves). Only
/// enabled, non-folder, non-TweakLoader tweaks in `all` count
/// as existing; candidates also conflict with each other.
/// One entry per (candidate, existing, kind); a pair matching
/// both rules yields two entries.
NSArray<LCUpdaterTweakConflict *> *LCUpdaterTweakConflictsForCandidates(
    NSArray<LCUpdaterTweakConflictDescriptor *> *candidates,
    NSArray<LCUpdaterTweakConflictDescriptor *> *all);
/// Same with an explicit host shape (see
/// LCUpdaterTweakConflictScopesOverlapForHost); the plain
/// entry probes the running host.
NSArray<LCUpdaterTweakConflict *> *
LCUpdaterTweakConflictsForCandidatesForHost(
    NSArray<LCUpdaterTweakConflictDescriptor *> *candidates,
    NSArray<LCUpdaterTweakConflictDescriptor *> *all,
    BOOL newHost);

/// Normalize percent-escapes in a URL path/query spelling: an
/// escape of an unreserved character (RFC 3986 ALPHA / DIGIT /
/// "-" / "." / "_" / "~") decodes to that character ("%7E" and
/// "~" are one URL); every other escape keeps its byte with hex
/// uppercased so "%2f" and "%2F" compare equal. Reserved bytes
/// are never decoded ("%2F" is not a path separator). Shared
/// by the conflict precheck and the stored-binding identity
/// (TweakState); their URL-level rules deliberately differ
/// (query order, trailing slashes), this escape rule does not.
NSString *LCUpdaterNormalizedPercentEscapes(
    NSString * _Nullable value);

NS_ASSUME_NONNULL_END
