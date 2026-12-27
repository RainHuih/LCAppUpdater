// LCAppUpdater — tweak enable-conflict precheck policy
// (Foundation only).
//
// Before a tweak is enabled, warn when it would collide with an
// already-enabled tweak in an overlapping scope: a global tweak
// (Tweaks root) is injected everywhere, so it overlaps every
// scope; a folder tweak overlaps its own folder plus the global
// scope. Two collisions are detected:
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
/// Same-source also compares sourceAssetName (see descriptor). GitHub repos compare
/// case-insensitively with any github.com prefix / ".git" suffix
/// stripped; URLs compare with scheme and host lowercased, the
/// fragment and an explicit default port (:443 https, :80 http)
/// dropped, and percent-escape hex uppercased.
/// Returns nil when kind or its repo/URL is empty.
NSString * _Nullable LCUpdaterTweakConflictSourceIdentity(
    NSString * _Nullable kind, NSString * _Nullable repo,
    NSString * _Nullable urlString);

/// Display name normalized for duplicate detection: trimmed,
/// ".disabled" suffix stripped, canonically composed (NFC/NFD
/// twins are one name) and lowercased.
NSString *LCUpdaterTweakConflictNormalizedName(NSString * _Nullable displayName);

/// Whether two tweak relative paths can be injected into the
/// same process: either is global (no folder), or both live in
/// the same folder (case-insensitive).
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

NS_ASSUME_NONNULL_END
