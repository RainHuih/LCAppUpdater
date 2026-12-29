// LCAppUpdater — badge aggregation policy (Foundation only, testable).
//
// Decides which cached tweak-update results count toward the entry
// badge and which are stale. Kept free of UIKit/UserDefaults so the
// delete/rename/restore and nested same-name cases have executable
// coverage (Tests/LCUpdaterBadgePolicyTests.m).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One cached tweak-update result, reduced to what counting needs.
@interface LCUpdaterBadgePolicyEntry : NSObject
@property (nonatomic, copy) NSString *relativePath;
@property (nonatomic, assign) BOOL available;
/// Fingerprint stamped on the result when it was checked ("" if none).
@property (nonatomic, copy) NSString *resultFingerprint;
/// Fingerprint of the source currently registered for the path, or
/// nil when no source is registered anymore (deleted/renamed).
@property (nonatomic, copy, nullable) NSString *currentFingerprint;
/// The tweak file is disabled (".disabled" rename): its updates
/// are neither counted nor notified until it is re-enabled.
@property (nonatomic, assign) BOOL disabled;
@end

/// A result is stale when its source is gone, or was re-identified
/// (fingerprint changed) after the result was cached.
BOOL LCUpdaterBadgeEntryIsStale(LCUpdaterBadgePolicyEntry *entry);

/// Whether a cached key is LCAppUpdater itself, which the self-update
/// check already counts separately. With a resolved own path, only
/// that path (and its .disabled form) is excluded. Unresolved, only a
/// top-level file with the plugin's name can be the plugin; a nested
/// managed tweak sharing the name still counts.
BOOL LCUpdaterBadgeKeyIsSelfPlugin(NSString *relativePath,
                                   NSString *_Nullable ownRelativePath);

/// Whether a Tweaks-relative path IS LCAppUpdater's own dylib for
/// display/source purposes (#34): the badge self-exclusion above
/// AND the exact file name LCAppUpdater.dylib (a renamed loaded
/// copy falls back to a plain tweak row; a nested same-name copy
/// counts only when it is the resolved own path).
BOOL LCUpdaterIsSelfPluginRelativePath(NSString *relativePath,
                                       NSString *_Nullable ownRelativePath);

/// Badge contribution of the cached results: available, non-stale,
/// and not the plugin itself.
/// Whether an app-update match is LCAppUpdater itself (its own GitHub
/// repo added/bound as an app source). The self-update check already
/// announces it separately, so it must not also count as an app update
/// in notifications. Name alone is not enough (another app could share
/// it); the repo identity must match. URL identity is parsed from
/// host + percent-decoded, dot-segment-normalized path
/// (case-insensitive; host trailing dots and one leading
/// "www." label normalized away), recognizing github.com
/// (any port, ./.. and %2e segment spellings),
/// api.github.com/repos/…, raw.githubusercontent.com/…,
/// raw.githack.com/rawcdn.githack.com/…, jsDelivr and
/// cdn.statically.io /gh/… mirrors, and the GitHub Pages
/// site rainhuih.github.io/LCAppUpdater…, and recursing
/// into an http(s) URL embedded in the path (proxy-prefixed
/// spellings, including percent-encoded and single-slash
/// forms) and into the query-embedded URL of the known
/// CORS proxies (allorigins ?url=, codetabs ?quest=,
/// encoded or not, proxies nested in proxies included;
/// every duplicate parameter value is examined and each
/// embedded value is WHATWG-normalized first — TAB/CR/LF
/// stripped, backslash read as slash, leading/trailing
/// C0-or-space stripped, and an https:/http: prefix with
/// any run of slashes (including none, so
/// https:github.com/… and https:///github.com/… alike)
/// canonicalized to scheme://) —
/// only those documented host + parameter pairs, so a
/// ?url= on any other host never flags a legitimate
/// source — so those spellings cannot bypass the exclusion.
BOOL LCUpdaterAppMatchIsSelfPlugin(NSString *_Nullable gitHubFullName,
                                   NSString *_Nullable sourceURLString);

/// One matched/target source reduced to its repo identity.
@interface LCUpdaterSourceIdentity : NSObject
@property (nonatomic, copy, nullable) NSString *gitHubFullName;
@property (nonatomic, copy, nullable) NSString *sourceURLString;
+ (instancetype)identityWithGitHubFullName:
                    (NSString *_Nullable)gitHubFullName
                         sourceURLString:
                    (NSString *_Nullable)sourceURLString;
@end

/// YES when ANY of an aggregate match's sources is LCAppUpdater's
/// own repo. The aggregate display/metadata source is only one of
/// the matched sources: checking it alone let a mirror source's
/// metadata defeat the self-plugin exclusion while the plugin's
/// own repo was also matched/targeted, double-announcing it as
/// an app update.
BOOL LCUpdaterAnySourceIdentityIsSelfPlugin(
    NSArray<LCUpdaterSourceIdentity *> *_Nullable identities);

/// Test-only: badge-count spec; production counts via the badge resolver.
NSUInteger LCUpdaterBadgeTweakUpdateCount(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries,
    NSString *_Nullable ownRelativePath);

/// Keys whose cached results should be pruned.
NSArray<NSString *> *LCUpdaterBadgeStaleKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries);

/// Keys from a finished background check whose results may be stored.
/// A tweak deleted, renamed, or re-sourced while the check ran is
/// stale by merge time and must not be stored (ghost badge).
NSArray<NSString *> *LCUpdaterBadgeMergeStoreKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *freshEntries);

/// Badge observers are notified after pruning only when something
/// was actually removed.
BOOL LCUpdaterBadgeShouldNotifyAfterPrune(NSArray<NSString *> *staleKeys);

/// Relative path with any trailing ".disabled" stripped, so toggling
/// a tweak does not change its update identity.
NSString *LCUpdaterTweakPathByStrippingDisabled(NSString *relativePath);

/// Version/build the post-handoff badge poll waits to see
/// installed. The IPA's ACTUAL internal version/build win over
/// the source-declared tag (#32): polling for the declared tag
/// never lands when the package carries a different internal
/// version, so the poll ran to its deadline and the badge/detail
/// kept showing the update. The declared pair is only the
/// fallback when the actual version is unknown; an actual
/// version never pairs with a declared build.
void LCUpdaterBadgePollTargetIdentity(
    NSString *_Nullable actualVersion,
    NSString *_Nullable actualBuild,
    NSString *_Nullable declaredVersion,
    NSString *_Nullable declaredBuild,
    NSString *_Nullable *_Nullable outVersion,
    NSString *_Nullable *_Nullable outBuild);

/// Stable notification-dedupe identity for one tweak update:
/// "tweak:<path>|<version>|<sha256>". The SHA is part of it because
/// version-empty sources (direct/deb) can ship distinct payloads
/// under the same empty version; without it they dedupe into one.
/// A component containing '%', '|' or a newline is percent-escaped
/// (every component), like the follow/ordinary identities, so a
/// crafted path/version cannot collide with another update or
/// break newline-joined storage; ordinary components keep the
/// historical shape.
NSString *LCUpdaterTweakUpdateIdentifier(NSString *relativePath,
                                         NSString *_Nullable version,
                                         NSString *_Nullable sha256);

/// The relative path inside a tweak update identifier,
/// percent-unescaped (the constructor escapes '%', '|'
/// and newlines when any component carries one), or nil
/// when the identifier is not a tweak identifier. A
/// restored identifier whose path contains '|' used to
/// truncate at the first '|' on read-back.
NSString *_Nullable LCUpdaterTweakUpdateIdentifierPath(
    NSString *_Nullable identifier);

NS_ASSUME_NONNULL_END
