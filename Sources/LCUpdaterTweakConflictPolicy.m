// LCAppUpdater — tweak enable-conflict precheck policy.
// See header.

#import "LCUpdaterTweakConflictPolicy.h"
#import <ctype.h>
#import <objc/runtime.h>
#import <stdlib.h>

@implementation LCUpdaterTweakConflictDescriptor
+ (instancetype)descriptorWithRelativePath:(NSString *)relativePath
                               displayName:(NSString *)displayName
                                 isEnabled:(BOOL)isEnabled
                                  isFolder:(BOOL)isFolder
                             isTweakLoader:(BOOL)isTweakLoader
                            sourceIdentity:(NSString *)sourceIdentity {
    LCUpdaterTweakConflictDescriptor *descriptor =
        [[LCUpdaterTweakConflictDescriptor alloc] init];
    descriptor.relativePath = relativePath ?: @"";
    descriptor.displayName = displayName ?: @"";
    descriptor.isEnabled = isEnabled;
    descriptor.isFolder = isFolder;
    descriptor.isTweakLoader = isTweakLoader;
    descriptor.sourceIdentity = sourceIdentity;
    return descriptor;
}
@end

@implementation LCUpdaterTweakConflict
@end

static NSString *LCUpdaterTrimmed(NSString *value) {
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

/// Name key: APFS is normalization-insensitive, so NFC/NFD
/// spellings are one file; lowercase alone treated twins as
/// distinct and the duplicate precheck missed them. Compose
/// canonically, then fold case (same rule as the dedupe /
/// claim / backup keys elsewhere).
static NSString *LCUpdaterNameKey(NSString *value) {
    return [[LCUpdaterTrimmed(value)
        precomposedStringWithCanonicalMapping] lowercaseString] ?: @"";
}

/// Normalize percent-escapes: an escape of an unreserved
/// character (RFC 3986 ALPHA / DIGIT / "-" / "." / "_" / "~")
/// decodes to that character ("%7E" and "~" are one URL);
/// every other escape keeps its byte with hex uppercased so
/// "%2f" and "%2F" compare equal. Reserved bytes are never
/// decoded ("%2F" is not a path separator).
static NSString *LCUpdaterNormalizedPercentEscapes(NSString *value) {
    if (![value containsString:@"%"]) {
        return value;
    }
    NSMutableString *out =
        [NSMutableString stringWithCapacity:value.length];
    NSCharacterSet *hex = [NSCharacterSet
        characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (c == '%' && i + 2 < value.length &&
            [hex characterIsMember:[value characterAtIndex:i + 1]] &&
            [hex characterIsMember:[value characterAtIndex:i + 2]]) {
            unichar hi = [value characterAtIndex:i + 1];
            unichar lo = [value characterAtIndex:i + 2];
            unsigned byte = (unsigned)strtoul(
                [[NSString stringWithFormat:@"%C%C", hi, lo]
                    UTF8String], NULL, 16);
            BOOL unreserved =
                (byte >= 'A' && byte <= 'Z') ||
                (byte >= 'a' && byte <= 'z') ||
                (byte >= '0' && byte <= '9') ||
                byte == '-' || byte == '.' || byte == '_' ||
                byte == '~';
            if (unreserved) {
                [out appendFormat:@"%C", (unichar)byte];
            } else {
                [out appendFormat:@"%%%C%C",
                    (unichar)toupper(hi), (unichar)toupper(lo)];
            }
            i += 2;
        } else {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

NSString *LCUpdaterTweakConflictSourceIdentity(NSString *kind,
                                               NSString *repo,
                                               NSString *urlString) {
    NSString *normalizedKind = LCUpdaterTrimmed(kind).lowercaseString;
    if (!normalizedKind.length) {
        return nil;
    }
    if ([normalizedKind isEqualToString:@"github"]) {
        NSString *value = LCUpdaterTrimmed(repo);
        // Accept a pasted repo URL as well as bare owner/repo.
        for (NSString *prefix in @[@"https://github.com/",
                                   @"http://github.com/",
                                   @"github.com/"]) {
            if ([value.lowercaseString hasPrefix:prefix]) {
                value = [value substringFromIndex:prefix.length];
                break;
            }
        }
        while ([value hasSuffix:@"/"]) {
            value = [value substringToIndex:value.length - 1];
        }
        if ([value.lowercaseString hasSuffix:@".git"]) {
            value = [value substringToIndex:value.length - 4];
        }
        value = LCUpdaterNameKey(value);
        return value.length
            ? [NSString stringWithFormat:@"github|%@", value] : nil;
    }
    NSString *value = LCUpdaterTrimmed(urlString);
    if (!value.length) {
        // Non-GitHub kinds key on the URL; a repo-only binding of
        // another kind still identifies one source.
        value = LCUpdaterNameKey(repo);
        return value.length
            ? [NSString stringWithFormat:@"%@|%@", normalizedKind, value]
            : nil;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithString:value];
    if (components.scheme.length && components.host.length) {
        components.scheme = components.scheme.lowercaseString;
        components.host = LCUpdaterNameKey(components.host);
        // A fragment never reaches the server, and an explicit
        // default port names the same endpoint as no port:
        // "https://example.com:443/Foo.dylib#x" and
        // "https://example.com/Foo.dylib" are one source, and
        // keeping either spelling distinct let a renamed copy
        // bound to the equivalent address evade same-source.
        components.fragment = nil;
        if (!components.query.length) {
            components.query = nil;
        }
        NSInteger defaultPort = 0;
        if ([components.scheme isEqualToString:@"http"] ||
            [components.scheme isEqualToString:@"ws"]) {
            defaultPort = 80;
        } else if ([components.scheme isEqualToString:@"https"] ||
                   [components.scheme isEqualToString:@"wss"]) {
            defaultPort = 443;
        } else if ([components.scheme isEqualToString:@"ftp"]) {
            defaultPort = 21;
        }
        if (defaultPort &&
            components.port.integerValue == defaultPort) {
            components.port = nil;
        }
        components.percentEncodedPath =
            LCUpdaterNormalizedPercentEscapes(
                components.percentEncodedPath ?: @"");
        if (components.percentEncodedQuery.length) {
            // Query item order is not identity for a warning
            // precheck: "?a=1&b=2" and "?b=2&a=1" fetch the
            // same resource, and keeping the order distinct
            // let a renamed copy evade same-source. (The
            // stored-binding identity in TweakState stays
            // order-sensitive; it preserves baselines.)
            NSArray<NSString *> *items =
                [LCUpdaterNormalizedPercentEscapes(
                     components.percentEncodedQuery)
                    componentsSeparatedByString:@"&"];
            components.percentEncodedQuery =
                [[items sortedArrayUsingSelector:
                      @selector(compare:)]
                    componentsJoinedByString:@"&"];
        }
        NSString *normalized = components.string;
        if (normalized.length) {
            value = normalized;
        }
    }
    while ([value hasSuffix:@"/"]) {
        value = [value substringToIndex:value.length - 1];
    }
    return [NSString stringWithFormat:@"%@|%@", normalizedKind, value];
}

NSString *LCUpdaterTweakConflictNormalizedName(NSString *displayName) {
    NSString *name = LCUpdaterTrimmed(displayName);
    while ([name.lowercaseString hasSuffix:@".disabled"]) {
        name = LCUpdaterTrimmed(
            [name substringToIndex:name.length - @".disabled".length]);
    }
    return LCUpdaterNameKey(name);
}

/// Injection scope of a relative path, by host shape. New
/// host: a direct child of global/ (any folder spelling)
/// injects into host + every guest, a direct child of
/// UIAddOns/ loads in the host only, and a Tweaks-root stray
/// is not loaded at all. Old host: the root injects
/// everywhere and global//UIAddOns are ordinary folders.
/// Anything else is its folder scope; nested paths below
/// global/ or UIAddOns/ are not loaded by the host's
/// non-recursive scan, so they stay ordinary folder scope
/// instead of inheriting the parent folder's reach.
/// Malformed paths (empty leaf, trailing slash) load
/// nowhere.
typedef NS_ENUM(NSInteger, LCUpdaterTweakConflictScopeKind) {
    LCUpdaterTweakConflictScopeNone,
    LCUpdaterTweakConflictScopeEverywhere,
    LCUpdaterTweakConflictScopeHostOnly,
    LCUpdaterTweakConflictScopeFolder,
};

/// Running-host probe, mirroring the tweak manager's
/// usesGlobalTweakFolder signal (LCUITweakHelper tab API).
/// Probed here so existing callers get the right scope
/// model without threading a host flag through the UI.
static BOOL LCUpdaterTweakConflictNewHostPresent(void) {
    Class helper = objc_getClass("LCUITweakHelper");
    return helper && [helper respondsToSelector:
        NSSelectorFromString(
            @"registerTabBarItem:tag:tabBarText:"
            @"tabBarSystemImage:")];
}

static LCUpdaterTweakConflictScopeKind
LCUpdaterTweakConflictScopeOf(NSString *relativePath,
                              BOOL newHost,
                              NSString **outFolderKey) {
    NSString *path = LCUpdaterTrimmed(relativePath);
    if (outFolderKey) {
        *outFolderKey = @"";
    }
    if (!path.length || [path hasSuffix:@"/"]) {
        return LCUpdaterTweakConflictScopeNone;
    }
    // Empty components (leading/double slashes) carry no
    // scope: "/Foo.dylib" is a root tweak, "A//Foo.dylib"
    // lives in folder A. They used to land in a phantom
    // folder scope that overlapped nothing real.
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in
         [path componentsSeparatedByString:@"/"]) {
        if (part.length) {
            [parts addObject:part];
        }
    }
    if (!parts.count) {
        return LCUpdaterTweakConflictScopeNone;
    }
    if (parts.count == 1) {
        return newHost ? LCUpdaterTweakConflictScopeNone
                       : LCUpdaterTweakConflictScopeEverywhere;
    }
    NSString *directory = [[parts subarrayWithRange:
        NSMakeRange(0, parts.count - 1)]
        componentsJoinedByString:@"/"];
    if (outFolderKey) {
        *outFolderKey = LCUpdaterNameKey(directory);
    }
    if (newHost && parts.count == 2) {
        NSString *folder = LCUpdaterNameKey(parts[0]);
        if ([folder isEqualToString:@"global"]) {
            return LCUpdaterTweakConflictScopeEverywhere;
        }
        if ([folder isEqualToString:@"uiaddons"]) {
            return LCUpdaterTweakConflictScopeHostOnly;
        }
    }
    return LCUpdaterTweakConflictScopeFolder;
}

static BOOL LCUpdaterTweakConflictScopeKindsOverlap(
    LCUpdaterTweakConflictScopeKind kindA, NSString *folderA,
    LCUpdaterTweakConflictScopeKind kindB, NSString *folderB) {
    if (kindA == LCUpdaterTweakConflictScopeNone ||
        kindB == LCUpdaterTweakConflictScopeNone) {
        return NO;
    }
    if (kindA == LCUpdaterTweakConflictScopeEverywhere ||
        kindB == LCUpdaterTweakConflictScopeEverywhere) {
        return YES;
    }
    if (kindA == LCUpdaterTweakConflictScopeHostOnly ||
        kindB == LCUpdaterTweakConflictScopeHostOnly) {
        // Host-only overlaps host-only; a per-app folder
        // tweak never enters the host process.
        return kindA == kindB;
    }
    return [folderA isEqualToString:folderB] ||
        [folderA hasPrefix:[folderB stringByAppendingString:@"/"]] ||
        [folderB hasPrefix:[folderA stringByAppendingString:@"/"]];
}

BOOL LCUpdaterTweakConflictScopesOverlapForHost(
    NSString *relativePathA, NSString *relativePathB,
    BOOL newHost) {
    NSString *folderA = nil;
    NSString *folderB = nil;
    LCUpdaterTweakConflictScopeKind kindA =
        LCUpdaterTweakConflictScopeOf(relativePathA, newHost,
                                      &folderA);
    LCUpdaterTweakConflictScopeKind kindB =
        LCUpdaterTweakConflictScopeOf(relativePathB, newHost,
                                      &folderB);
    return LCUpdaterTweakConflictScopeKindsOverlap(
        kindA, folderA, kindB, folderB);
}

BOOL LCUpdaterTweakConflictScopesOverlap(NSString *relativePathA,
                                         NSString *relativePathB) {
    return LCUpdaterTweakConflictScopesOverlapForHost(
        relativePathA, relativePathB,
        LCUpdaterTweakConflictNewHostPresent());
}

static BOOL LCUpdaterTweakConflictEligible(
    LCUpdaterTweakConflictDescriptor *descriptor) {
    return descriptor && !descriptor.isFolder &&
        !descriptor.isTweakLoader && descriptor.relativePath.length;
}

/// Descriptor with every normalized key computed once. The
/// pairwise scan used to recompute name/scope/asset keys for
/// both sides of every pair (O(N*M) normalizations, on the
/// enable tap); preparing each descriptor once keeps the
/// scan to string compares.
@interface LCUpdaterPreparedConflictDescriptor : NSObject
@property (nonatomic, strong) LCUpdaterTweakConflictDescriptor *descriptor;
@property (nonatomic, copy) NSString *pathKey;
@property (nonatomic, copy) NSString *nameKey;
@property (nonatomic, copy) NSString *assetKey;
@property (nonatomic, copy) NSString *memberKey;
@property (nonatomic, copy) NSString *folderKey;
@property (nonatomic, assign) LCUpdaterTweakConflictScopeKind scopeKind;
@end

@implementation LCUpdaterPreparedConflictDescriptor
+ (instancetype)preparedWithDescriptor:
    (LCUpdaterTweakConflictDescriptor *)descriptor
                               newHost:(BOOL)newHost {
    LCUpdaterPreparedConflictDescriptor *prepared =
        [[LCUpdaterPreparedConflictDescriptor alloc] init];
    prepared.descriptor = descriptor;
    prepared.pathKey = LCUpdaterNameKey(descriptor.relativePath);
    prepared.nameKey =
        LCUpdaterTweakConflictNormalizedName(descriptor.displayName);
    prepared.assetKey = LCUpdaterNameKey(descriptor.sourceAssetName);
    prepared.memberKey = LCUpdaterNameKey(descriptor.sourceMemberName);
    NSString *folderKey = nil;
    prepared.scopeKind = LCUpdaterTweakConflictScopeOf(
        descriptor.relativePath, newHost, &folderKey);
    prepared.folderKey = folderKey ?: @"";
    return prepared;
}
@end

static LCUpdaterTweakConflict *LCUpdaterMakeConflict(
    LCUpdaterTweakConflictDescriptor *candidate,
    LCUpdaterTweakConflictDescriptor *existing,
    LCUpdaterTweakConflictKind kind) {
    LCUpdaterTweakConflict *conflict =
        [[LCUpdaterTweakConflict alloc] init];
    conflict.candidatePath = candidate.relativePath;
    conflict.candidateName = candidate.displayName;
    conflict.existingPath = existing.relativePath;
    conflict.existingName = existing.displayName;
    conflict.kind = kind;
    conflict.existingIsEnabled = existing.isEnabled;
    return conflict;
}

static void LCUpdaterAddConflicts(
    NSMutableArray<LCUpdaterTweakConflict *> *conflicts,
    LCUpdaterPreparedConflictDescriptor *preparedCandidate,
    LCUpdaterPreparedConflictDescriptor *preparedExisting) {
    LCUpdaterTweakConflictDescriptor *candidate =
        preparedCandidate.descriptor;
    LCUpdaterTweakConflictDescriptor *existing =
        preparedExisting.descriptor;
    if (!LCUpdaterTweakConflictEligible(candidate) ||
        !LCUpdaterTweakConflictEligible(existing)) {
        return;
    }
    // Self: the exact same file. A disabled twin beside an
    // enabled copy (Foo.dylib.disabled vs Foo.dylib) is a
    // different file and must still warn.
    if ([preparedCandidate.pathKey
            isEqualToString:preparedExisting.pathKey]) {
        return;
    }
    if (!LCUpdaterTweakConflictScopeKindsOverlap(
            preparedCandidate.scopeKind, preparedCandidate.folderKey,
            preparedExisting.scopeKind, preparedExisting.folderKey)) {
        return;
    }
    NSString *candidateName = preparedCandidate.nameKey;
    NSString *existingName = preparedExisting.nameKey;
    BOOL sameName = candidateName.length &&
        [candidateName isEqualToString:existingName];
    if (sameName) {
        [conflicts addObject:LCUpdaterMakeConflict(
            candidate, existing,
            LCUpdaterTweakConflictDuplicateName)];
    }
    // Asset identity: both unspecified match; exactly one
    // unspecified is not proof of the same asset (the
    // unspecified side may install a different asset of the
    // repo), so it no longer wildcards into a warning.
    BOOL assetMatch =
        [preparedCandidate.assetKey
            isEqualToString:preparedExisting.assetKey];
    // .deb siblings share one binding. Known member names
    // decide exactly: same member = one tweak twice (warn
    // even when renamed on disk), different members =
    // legitimate siblings. Unknown members keep the legacy
    // suppression only inside one folder, where a package
    // install actually lands its siblings; the same package
    // bound in two overlapping folders (global + per-app)
    // double-injects every member and warns.
    BOOL debSiblings = NO;
    if (candidate.sourceIsDebPackage &&
        existing.sourceIsDebPackage && !sameName) {
        if (preparedCandidate.memberKey.length &&
            preparedExisting.memberKey.length) {
            debSiblings = ![preparedCandidate.memberKey
                isEqualToString:preparedExisting.memberKey];
        } else {
            debSiblings = [preparedCandidate.folderKey
                isEqualToString:preparedExisting.folderKey];
        }
    }
    if (candidate.sourceIdentity.length &&
        [candidate.sourceIdentity isEqualToString:existing.sourceIdentity] &&
        assetMatch && !debSiblings) {
        [conflicts addObject:LCUpdaterMakeConflict(
            candidate, existing,
            LCUpdaterTweakConflictSameSource)];
    }
}

NSArray<LCUpdaterTweakConflict *> *
LCUpdaterTweakConflictsForCandidatesForHost(
    NSArray<LCUpdaterTweakConflictDescriptor *> *candidates,
    NSArray<LCUpdaterTweakConflictDescriptor *> *all,
    BOOL newHost) {
    NSMutableArray<LCUpdaterTweakConflict *> *conflicts =
        [NSMutableArray array];
    NSMutableArray<LCUpdaterPreparedConflictDescriptor *>
        *preparedCandidates = [NSMutableArray array];
    for (LCUpdaterTweakConflictDescriptor *candidate in candidates) {
        [preparedCandidates addObject:
            [LCUpdaterPreparedConflictDescriptor
                preparedWithDescriptor:candidate newHost:newHost]];
    }
    NSMutableArray<LCUpdaterPreparedConflictDescriptor *>
        *preparedAll = [NSMutableArray array];
    for (LCUpdaterTweakConflictDescriptor *existing in all) {
        [preparedAll addObject:
            [LCUpdaterPreparedConflictDescriptor
                preparedWithDescriptor:existing newHost:newHost]];
    }
    for (LCUpdaterPreparedConflictDescriptor *candidate
             in preparedCandidates) {
        if (!LCUpdaterTweakConflictEligible(candidate.descriptor) ||
            candidate.descriptor.isEnabled) {
            continue; // already enabled: enabling is a no-op
        }
        for (LCUpdaterPreparedConflictDescriptor *existing
                 in preparedAll) {
            if (!existing.descriptor.isEnabled) {
                continue;
            }
            LCUpdaterAddConflicts(conflicts, candidate, existing);
        }
    }
    // Candidates against each other (batch enable): neither is
    // enabled yet, so the loop above cannot see the pair. Each
    // unordered pair is reported once.
    for (NSUInteger i = 0; i < preparedCandidates.count; i++) {
        LCUpdaterPreparedConflictDescriptor *candidate =
            preparedCandidates[i];
        if (!LCUpdaterTweakConflictEligible(candidate.descriptor) ||
            candidate.descriptor.isEnabled) {
            continue;
        }
        for (NSUInteger j = i + 1; j < preparedCandidates.count; j++) {
            LCUpdaterPreparedConflictDescriptor *other =
                preparedCandidates[j];
            if (!LCUpdaterTweakConflictEligible(other.descriptor) ||
                other.descriptor.isEnabled) {
                continue;
            }
            LCUpdaterAddConflicts(conflicts, other, candidate);
        }
    }
    return conflicts;
}

NSArray<LCUpdaterTweakConflict *> *LCUpdaterTweakConflictsForCandidates(
    NSArray<LCUpdaterTweakConflictDescriptor *> *candidates,
    NSArray<LCUpdaterTweakConflictDescriptor *> *all) {
    return LCUpdaterTweakConflictsForCandidatesForHost(
        candidates, all,
        LCUpdaterTweakConflictNewHostPresent());
}
