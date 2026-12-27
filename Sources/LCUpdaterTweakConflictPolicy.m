// LCAppUpdater — tweak enable-conflict precheck policy.
// See header.

#import "LCUpdaterTweakConflictPolicy.h"
#import <ctype.h>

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

/// Uppercase percent-escape hex digits so "%2f" and "%2F"
/// spellings of one URL path compare equal. Only the two hex
/// digits after '%' change; nothing is decoded.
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
            [out appendFormat:@"%%%C%C",
                (unichar)toupper([value characterAtIndex:i + 1]),
                (unichar)toupper([value characterAtIndex:i + 2])];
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
            components.percentEncodedQuery =
                LCUpdaterNormalizedPercentEscapes(
                    components.percentEncodedQuery);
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

/// Folder scope of a relative path: @"" for global (root), else
/// the directory part as a name key (canonical composition +
/// case fold, so NFC/NFD folder twins share one scope).
static NSString *LCUpdaterTweakConflictScope(NSString *relativePath) {
    NSString *path = LCUpdaterTrimmed(relativePath);
    NSRange slash = [path rangeOfString:@"/" options:NSBackwardsSearch];
    if (slash.location == NSNotFound || slash.location == 0) {
        return @"";
    }
    return LCUpdaterNameKey([path substringToIndex:slash.location]);
}

BOOL LCUpdaterTweakConflictScopesOverlap(NSString *relativePathA,
                                         NSString *relativePathB) {
    NSString *scopeA = LCUpdaterTweakConflictScope(relativePathA);
    NSString *scopeB = LCUpdaterTweakConflictScope(relativePathB);
    if (!scopeA.length || !scopeB.length) {
        return YES; // global overlaps every scope
    }
    return [scopeA isEqualToString:scopeB] ||
        [scopeA hasPrefix:[scopeB stringByAppendingString:@"/"]] ||
        [scopeB hasPrefix:[scopeA stringByAppendingString:@"/"]];
}

static BOOL LCUpdaterTweakConflictEligible(
    LCUpdaterTweakConflictDescriptor *descriptor) {
    return descriptor && !descriptor.isFolder &&
        !descriptor.isTweakLoader && descriptor.relativePath.length;
}

static void LCUpdaterAddConflicts(
    NSMutableArray<LCUpdaterTweakConflict *> *conflicts,
    LCUpdaterTweakConflictDescriptor *candidate,
    LCUpdaterTweakConflictDescriptor *existing) {
    if (!LCUpdaterTweakConflictEligible(candidate) ||
        !LCUpdaterTweakConflictEligible(existing)) {
        return;
    }
    // Self: the exact same file. A disabled twin beside an
    // enabled copy (Foo.dylib.disabled vs Foo.dylib) is a
    // different file and must still warn.
    if ([LCUpdaterNameKey(candidate.relativePath)
            isEqualToString:LCUpdaterNameKey(existing.relativePath)]) {
        return;
    }
    if (!LCUpdaterTweakConflictScopesOverlap(candidate.relativePath,
                                             existing.relativePath)) {
        return;
    }
    NSString *candidateName =
        LCUpdaterTweakConflictNormalizedName(candidate.displayName);
    NSString *existingName =
        LCUpdaterTweakConflictNormalizedName(existing.displayName);
    if (candidateName.length && [candidateName isEqualToString:existingName]) {
        LCUpdaterTweakConflict *conflict =
            [[LCUpdaterTweakConflict alloc] init];
        conflict.candidatePath = candidate.relativePath;
        conflict.candidateName = candidate.displayName;
        conflict.existingPath = existing.relativePath;
        conflict.existingName = existing.displayName;
        conflict.kind = LCUpdaterTweakConflictDuplicateName;
        conflict.existingIsEnabled = existing.isEnabled;
        [conflicts addObject:conflict];
    }
    NSString *candidateAsset = LCUpdaterNameKey(candidate.sourceAssetName);
    NSString *existingAsset = LCUpdaterNameKey(existing.sourceAssetName);
    BOOL assetMatch = !candidateAsset.length || !existingAsset.length ||
        [candidateAsset isEqualToString:existingAsset];
    BOOL debSiblings = candidate.sourceIsDebPackage &&
        existing.sourceIsDebPackage &&
        ![candidateName isEqualToString:existingName];
    if (candidate.sourceIdentity.length &&
        [candidate.sourceIdentity isEqualToString:existing.sourceIdentity] &&
        assetMatch && !debSiblings) {
        LCUpdaterTweakConflict *conflict =
            [[LCUpdaterTweakConflict alloc] init];
        conflict.candidatePath = candidate.relativePath;
        conflict.candidateName = candidate.displayName;
        conflict.existingPath = existing.relativePath;
        conflict.existingName = existing.displayName;
        conflict.kind = LCUpdaterTweakConflictSameSource;
        conflict.existingIsEnabled = existing.isEnabled;
        [conflicts addObject:conflict];
    }
}

NSArray<LCUpdaterTweakConflict *> *LCUpdaterTweakConflictsForCandidates(
    NSArray<LCUpdaterTweakConflictDescriptor *> *candidates,
    NSArray<LCUpdaterTweakConflictDescriptor *> *all) {
    NSMutableArray<LCUpdaterTweakConflict *> *conflicts =
        [NSMutableArray array];
    for (LCUpdaterTweakConflictDescriptor *candidate in candidates) {
        if (!LCUpdaterTweakConflictEligible(candidate) ||
            candidate.isEnabled) {
            continue; // already enabled: enabling is a no-op
        }
        for (LCUpdaterTweakConflictDescriptor *existing in all) {
            if (!existing.isEnabled) {
                continue;
            }
            LCUpdaterAddConflicts(conflicts, candidate, existing);
        }
    }
    // Candidates against each other (batch enable): neither is
    // enabled yet, so the loop above cannot see the pair. Each
    // unordered pair is reported once.
    for (NSUInteger i = 0; i < candidates.count; i++) {
        LCUpdaterTweakConflictDescriptor *candidate = candidates[i];
        if (!LCUpdaterTweakConflictEligible(candidate) ||
            candidate.isEnabled) {
            continue;
        }
        for (NSUInteger j = i + 1; j < candidates.count; j++) {
            LCUpdaterTweakConflictDescriptor *other = candidates[j];
            if (!LCUpdaterTweakConflictEligible(other) ||
                other.isEnabled) {
                continue;
            }
            LCUpdaterAddConflicts(conflicts, other, candidate);
        }
    }
    return conflicts;
}
