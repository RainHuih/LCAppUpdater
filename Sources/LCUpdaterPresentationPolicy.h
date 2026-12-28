// LCAppUpdater — pure presentation identity and text bounds.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterSourceIdentityInput : NSObject
@property (nonatomic, copy) NSString *stableKey;
@property (nonatomic, copy) NSString *humanName;
@property (nonatomic, strong, nullable) NSURL *sourceURL;
@property (nonatomic, assign) BOOL isGitHub;
@property (nonatomic, copy, nullable) NSString *gitHubFullName;
+ (instancetype)inputWithStableKey:(NSString *)stableKey
                         humanName:(nullable NSString *)humanName
                         sourceURL:(nullable NSURL *)sourceURL
                          isGitHub:(BOOL)isGitHub
                    gitHubFullName:(nullable NSString *)gitHubFullName;
@end

@interface LCUpdaterSourceDisplayIdentity : NSObject
@property (nonatomic, copy) NSString *stableKey;
@property (nonatomic, copy) NSString *humanName;
@property (nonatomic, copy, nullable) NSString *marker;
@property (nonatomic, copy) NSString *spokenOrigin;
@property (nonatomic, assign) BOOL collisionMarked;
@property (nonatomic, copy) NSString *wideDisplayName;
@property (nonatomic, copy) NSString *gridDisplayName;
@property (nonatomic, copy) NSString *accessibleLabel;
@end

/// Resolve collision-marked identities without changing selection keys.
/// measuredHeads optionally maps stable keys to normalized visible heads for
/// the current surface/font/width; equal nonempty heads create a collision.
FOUNDATION_EXPORT NSArray<LCUpdaterSourceDisplayIdentity *> *
LCUpdaterResolveSourceDisplayIdentities(
    NSArray<LCUpdaterSourceIdentityInput *> *inputs,
    NSDictionary<NSString *, NSString *> * _Nullable measuredHeads,
    NSString * _Nullable fallbackName,
    NSString * _Nullable ordinalPrefix);

/// Resolve identities while checking measured visible heads from every
/// concrete surface in use (for example pills, list rows, and grids). Equal
/// nonempty heads in any one surface create a collision for that surface's
/// shared display map.
FOUNDATION_EXPORT NSArray<LCUpdaterSourceDisplayIdentity *> *
LCUpdaterResolveSourceDisplayIdentitiesForSurfaces(
    NSArray<LCUpdaterSourceIdentityInput *> *inputs,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSString * _Nullable fallbackName,
    NSString * _Nullable ordinalPrefix);

/// Resolve identities with an optional per-key grid-marker grapheme budget.
/// When a collision marker cannot fit the grid surface budget, gridDisplayName
/// falls back to the deterministic short ordinal while wide/marker/accessible
/// identity keeps the full sanitized context. Keys are never mutated.
FOUNDATION_EXPORT NSArray<LCUpdaterSourceDisplayIdentity *> *
LCUpdaterResolveSourceDisplayIdentitiesForSurfacesWithGridMarkerBudgets(
    NSArray<LCUpdaterSourceIdentityInput *> *inputs,
    NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable measuredHeadsBySurface,
    NSDictionary<NSString *, NSNumber *> * _Nullable gridMarkerBudgets,
    NSString * _Nullable fallbackName,
    NSString * _Nullable ordinalPrefix);

/// Bound raw text before trim, paragraph scanning, Markdown parsing, or other
/// grapheme expansion. Both consumed UTF-16 units and emitted grapheme
/// clusters are capped; a cluster that cannot fit whole is omitted.
FOUNDATION_EXPORT NSString *LCUpdaterBoundedTextPrefix(
    NSString * _Nullable text,
    NSUInteger rawUTF16Ceiling,
    NSUInteger graphemeCeiling,
    NSString * _Nullable ellipsis,
    BOOL * _Nullable outTruncated);

/// In-flight operation guard keys, unified per destination (not per
/// operation type): install / prepare / rollback of one tweak file,
/// signing or importing into its folder, and plugin self-update all
/// conflict with each other instead of racing the same file.
/// relativePath is the tweak path under the Tweaks root (folder may
/// be nil/empty for the root). Keys are normalized (lowercased,
/// slashes trimmed) because the host filesystem is case-insensitive.
FOUNDATION_EXPORT NSString *LCUpdaterFileGuardKey(NSString * _Nullable relativePath);
FOUNDATION_EXPORT NSString *LCUpdaterFolderGuardKey(NSString * _Nullable folder);
/// YES when two guard keys can touch the same file: same file, a
/// folder containing the file/other folder, or the root folder
/// (conflicts with everything). Non-guard keys (plain operation
/// names) conflict only with an identical key.
FOUNDATION_EXPORT BOOL LCUpdaterGuardKeysConflict(NSString * _Nullable a,
                                                  NSString * _Nullable b);
/// Whether an in-flight guard entry may be abandoned as hung.
/// Destination (file/folder) guards NEVER expire: expiring one let a
/// retry replace the file while the original install/rollback/sign
/// was still running. Only non-destination operations (e.g. a repo
/// asset listing) expire, after 180s.
FOUNDATION_EXPORT BOOL LCUpdaterGuardEntryExpired(NSString * _Nullable key,
                                                  NSDate * _Nullable started,
                                                  NSDate *now);

/// First-run onboarding suppression: YES when a defaults snapshot
/// shows prior plugin use. Any LCAppUpdater* preference/state counts
/// (a settings-only user who never added a source is still an
/// existing user), except keys written automatically before the
/// first manager presentation completes (auto-check stamps, source
/// health, notification dedupe, rate-limit, reopen hint) and the
/// onboarding flag itself. Empty collections do not count.
FOUNDATION_EXPORT BOOL LCUpdaterDefaultsIndicateExistingUser(
    NSDictionary<NSString *, id> * _Nullable defaults);

NS_ASSUME_NONNULL_END
