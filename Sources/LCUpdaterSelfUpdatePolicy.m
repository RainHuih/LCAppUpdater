// LCAppUpdater — pure self-update decision helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterSelfUpdatePolicy.h"
#import "LCUpdaterSafeValuePolicy.h"
#import "LCUpdaterVersionOrder.h"
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <sys/stat.h>

BOOL LCUpdaterSelfUpdateVersionIsNewer(NSString *installedVersion,
                                       NSString *candidateVersion) {
    if (!candidateVersion.length) {
        return NO;
    }
    if (!installedVersion.length) {
        return YES; // unknown installed: latest counts as available
    }
    if (LCUpdaterVersionCompare(installedVersion, nil,
                                candidateVersion, nil) ==
        NSOrderedSame) {
        return NO;
    }
    return LCUpdaterVersionIsOlder(installedVersion, nil,
                                   candidateVersion, nil);
}

NSString *LCUpdaterSelfUpdateVersionFromTag(id tag) {
    NSString *text = LCSafeString(tag);
    if ([text hasPrefix:@"v"] || [text hasPrefix:@"V"]) {
        return [text substringFromIndex:1];
    }
    return text ?: @"";
}

BOOL LCUpdaterIsSHA256HexString(NSString *value) {
    if (value.length != 64) return NO;
    return [value rangeOfCharacterFromSet:
        [[NSCharacterSet characterSetWithCharactersInString:
            @"0123456789abcdefABCDEF"] invertedSet]].location == NSNotFound;
}

NSString *LCUpdaterAssetSHA256FromDigest(id digest) {
    NSString *text = LCSafeString(digest);
    if ([text hasPrefix:@"sha256:"]) {
        return [text substringFromIndex:@"sha256:".length];
    }
    return nil;
}

static NSString *LCUpdaterSelfNormalizedHost(NSURL *url) {
    NSString *host = url.host.lowercaseString ?: @"";
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    return host;
}

static NSInteger LCUpdaterSelfEffectivePort(NSURL *url) {
    if (url.port) {
        return url.port.integerValue;
    }
    return [url.scheme.lowercaseString isEqualToString:@"https"]
        ? 443 : 80;
}

BOOL LCUpdaterSelfRedirectOriginAllowed(NSURL *originalURL,
                                        NSURL *targetURL) {
    if (![originalURL isKindOfClass:[NSURL class]] ||
        ![targetURL isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSString *fromScheme =
        originalURL.scheme.lowercaseString;
    NSString *toScheme = targetURL.scheme.lowercaseString;
    NSString *fromHost = LCUpdaterSelfNormalizedHost(originalURL);
    NSString *toHost = LCUpdaterSelfNormalizedHost(targetURL);
    if (!fromHost.length || !toHost.length ||
        targetURL.user.length || targetURL.password.length ||
        (![toScheme isEqualToString:@"http"] &&
         ![toScheme isEqualToString:@"https"])) {
        return NO;
    }
    if ([fromScheme isEqualToString:@"http"]) {
        if (![toHost isEqualToString:fromHost]) {
            return NO;
        }
        NSInteger fromPort =
            LCUpdaterSelfEffectivePort(originalURL);
        NSInteger toPort = LCUpdaterSelfEffectivePort(targetURL);
        if ([toScheme isEqualToString:@"http"]) {
            return toPort == fromPort;
        }
        // https upgrade on the same host: default port or
        // the configured port.
        return toPort == 443 || toPort == fromPort;
    }
    if (![fromScheme isEqualToString:@"https"] ||
        ![toScheme isEqualToString:@"https"]) {
        return NO; // no downgrade, no exotic original
    }
    BOOL fromGitHub =
        [fromHost isEqualToString:@"github.com"] ||
        [fromHost isEqualToString:@"api.github.com"] ||
        [fromHost isEqualToString:@"codeload.github.com"] ||
        [fromHost hasSuffix:@".githubusercontent.com"] ||
        [fromHost hasSuffix:@".github.com"];
    if (fromGitHub) {
        BOOL githubHost =
            [toHost isEqualToString:@"github.com"] ||
            [toHost isEqualToString:@"api.github.com"] ||
            [toHost isEqualToString:@"codeload.github.com"] ||
            [toHost hasSuffix:@".githubusercontent.com"];
        return githubHost &&
            LCUpdaterSelfEffectivePort(targetURL) == 443;
    }
    return YES;
}

BOOL LCUpdaterSelfUpdateDylibNameAllowed(NSString *fileName) {
    NSString *name = fileName.lastPathComponent.lowercaseString;
    if ([name isEqualToString:@"lcappupdater.dylib"]) {
        return YES;
    }
    NSString *prefix = @"lcappupdater (";
    NSString *suffix = @").dylib";
    if (![name hasPrefix:prefix] || ![name hasSuffix:suffix] ||
        name.length <= prefix.length + suffix.length) {
        return NO;
    }
    NSString *digits = [name substringWithRange:
        NSMakeRange(prefix.length,
                    name.length - prefix.length - suffix.length)];
    return [digits rangeOfCharacterFromSet:
        [[NSCharacterSet decimalDigitCharacterSet]
            invertedSet]].location == NSNotFound;
}

BOOL LCUpdaterSelfUpdatePathIsUnderRoot(NSString *path,
                                       NSString *root) {
    if (!path.length || !root.length) {
        return NO;
    }
    NSString *standardPath =
        path.stringByStandardizingPath.lowercaseString;
    NSString *standardRoot =
        root.stringByStandardizingPath.lowercaseString;
    while (standardRoot.length > 1 &&
           [standardRoot hasSuffix:@"/"]) {
        standardRoot = [standardRoot
            substringToIndex:standardRoot.length - 1];
    }
    return [standardPath hasPrefix:
        [standardRoot stringByAppendingString:@"/"]];
}

BOOL LCUpdaterSignedFileAcceptable(BOOL pathBound,
                                   BOOL regularFile,
                                   long long linkCount,
                                   BOOL machoOK,
                                   BOOL signatureOK) {
    return pathBound && regularFile && linkCount == 1 &&
        machoOK && signatureOK;
}

NSString *LCUpdaterNormalizedRepoFullName(id input) {
    NSString *text = [LCSafeString(input)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return nil;
    }
    NSString *candidate = text;
    NSURL *url = [NSURL URLWithString:text];
    if (url.host.length &&
        ([url.host.lowercaseString isEqualToString:@"github.com"] ||
         [url.host.lowercaseString isEqualToString:@"www.github.com"])) {
        NSMutableArray<NSString *> *clean = [NSMutableArray array];
        for (NSString *part in [url.path componentsSeparatedByString:@"/"]) {
            if (part.length) {
                [clean addObject:part];
            }
        }
        if (clean.count >= 2 &&
            [url.scheme.lowercaseString isEqualToString:@"https"]) {
            // Only exact .git suffix: stringByDeletingPathExtension
            // turned my.repo into my (different repo).
            NSString *repoPart = clean[1];
            if ([repoPart.lowercaseString hasSuffix:@".git"]) {
                repoPart = [repoPart substringToIndex:repoPart.length - 4];
            }
            candidate = [NSString stringWithFormat:@"%@/%@",
                         clean[0], repoPart];
        }
    }
    // The plain owner/repo form is literal: a repo actually
    // named foo.git stays foo.git. Only the URL form above
    // strips .git, where it is clone-URL syntax, not part of
    // the repository name.
    NSArray<NSString *> *parts =
        [candidate componentsSeparatedByString:@"/"];
    if (parts.count != 2) {
        return nil;
    }
    // Character-by-character, not a "$"-anchored regex: ICU
    // "$" also matches before a trailing line terminator, so
    // "owner\n" passed the old check, produced a URL string
    // NSURL rejected as nil, and crashed requestWithURL:.
    // Trimming above only removes outer whitespace; an
    // interior newline/space/control must reject outright.
    for (NSUInteger i = 0; i < 2; i++) {
        NSString *part = parts[i];
        NSUInteger limit = i == 0 ? 39 : 100;
        if (part.length == 0 || part.length > limit ||
            [part isEqualToString:@"."] ||
            [part isEqualToString:@".."]) {
            return nil;
        }
        for (NSUInteger j = 0; j < part.length; j++) {
            unichar c = [part characterAtIndex:j];
            BOOL ok = (c >= 'A' && c <= 'Z') ||
                      (c >= 'a' && c <= 'z') ||
                      (c >= '0' && c <= '9') ||
                      c == '.' || c == '_' || c == '-';
            if (!ok) {
                return nil;
            }
        }
    }
    return [NSString stringWithFormat:@"%@/%@", parts[0], parts[1]];
}

BOOL LCUpdaterTagLooksLikePrerelease(NSString *tagOrVersion) {
    NSString *text = LCSafeString(tagOrVersion).lowercaseString;
    if (!text.length) {
        return NO;
    }
    // Token markers after a separator: -beta, .rc, _dev, …
    // The marker must start a token (preceded by -, ., _ or
    // a digit boundary handled below) and end at a digit,
    // separator or end of string, so "1.0-precise" or a
    // repo-ish "develop" suffix does not false-positive.
    static NSArray<NSString *> *markers = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        markers = @[@"alpha", @"beta", @"rc", @"dev", @"preview",
                    @"pre", @"nightly", @"snapshot", @"canary",
                    @"test", @"staging", @"internal", @"debug",
                    @"unstable", @"experimental"];
    });
    for (NSString *marker in markers) {
        NSUInteger searchFrom = 0;
        while (searchFrom < text.length) {
            NSRange found = [text rangeOfString:marker
                                        options:0
                                          range:NSMakeRange(
                                              searchFrom,
                                              text.length - searchFrom)];
            if (found.location == NSNotFound) {
                break;
            }
            NSUInteger end = found.location + found.length;
            BOOL beforeOK = found.location > 0 &&
                ([text characterAtIndex:found.location - 1] == '-' ||
                 [text characterAtIndex:found.location - 1] == '.' ||
                 [text characterAtIndex:found.location - 1] == '_' ||
                 ([text characterAtIndex:found.location - 1] >= '0' &&
                  [text characterAtIndex:found.location - 1] <= '9'));
            BOOL afterOK = end >= text.length ||
                ([text characterAtIndex:end] >= '0' &&
                 [text characterAtIndex:end] <= '9') ||
                [text characterAtIndex:end] == '.' ||
                [text characterAtIndex:end] == '-' ||
                [text characterAtIndex:end] == '_';
            if (beforeOK && afterOK) {
                return YES;
            }
            searchFrom = found.location + 1;
        }
    }
    // Compact alpha/beta spellings: "1.0a1" / "2.0b1" — a
    // digit, then a/b, then digits, in a dotted version,
    // ending the string or at a separator. The dot
    // requirement keeps a bare build number ("2024a1")
    // from counting.
    for (NSUInteger i = 1; i + 1 < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c != 'a' && c != 'b') {
            continue;
        }
        unichar before = [text characterAtIndex:i - 1];
        unichar after = [text characterAtIndex:i + 1];
        if (before < '0' || before > '9' ||
            after < '0' || after > '9') {
            continue;
        }
        BOOL dotted = NO;
        for (NSUInteger j = 0; j < i; j++) {
            if ([text characterAtIndex:j] == '.') {
                dotted = YES;
                break;
            }
        }
        if (!dotted) {
            continue;
        }
        NSUInteger end = i + 1;
        while (end < text.length) {
            unichar d = [text characterAtIndex:end];
            if (d < '0' || d > '9') {
                break;
            }
            end++;
        }
        if (end >= text.length ||
            [text characterAtIndex:end] == '.' ||
            [text characterAtIndex:end] == '-' ||
            [text characterAtIndex:end] == '_') {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterPathHasNoSymlinkComponentsBelowRoot(NSString *path,
                                                  NSString *root) {
    if (!path.length || !root.length) {
        return NO;
    }
    NSArray<NSString *> *pathParts =
        path.stringByStandardizingPath.pathComponents;
    NSArray<NSString *> *rootParts =
        root.stringByStandardizingPath.pathComponents;
    if (rootParts.count < 2 ||
        pathParts.count <= rootParts.count) {
        return NO; // must sit strictly under a real root
    }
    for (NSUInteger i = 0; i < rootParts.count; i++) {
        // APFS is case-insensitive and normalization-
        // insensitive; compare folded so a differently
        // spelled root still binds, while the walk below
        // uses the path's own spelling.
        NSString *a = [pathParts[i]
            precomposedStringWithCanonicalMapping].lowercaseString;
        NSString *b = [rootParts[i]
            precomposedStringWithCanonicalMapping].lowercaseString;
        if (![a isEqualToString:b]) {
            return NO;
        }
    }
    // Walk root itself plus every intermediate directory
    // below it: each must exist as a real directory,
    // never a symlink. The final component is the
    // caller's business (regular file, about-to-be-
    // created sibling, or a final symlink whose resolved
    // target the caller separately confines).
    // Start at the root component itself: ancestors above
    // the root legitimately contain symlinks (/var ->
    // /private/var) and are not ours to judge.
    NSString *current = pathParts[0];
    for (NSUInteger i = 1; i + 1 < rootParts.count; i++) {
        current = [current stringByAppendingPathComponent:pathParts[i]];
    }
    for (NSUInteger i = rootParts.count - 1;
         i + 1 < pathParts.count; i++) {
        current = [current stringByAppendingPathComponent:pathParts[i]];
        struct stat info;
        memset(&info, 0, sizeof(info));
        if (lstat(current.fileSystemRepresentation, &info) != 0 ||
            S_ISLNK(info.st_mode) || !S_ISDIR(info.st_mode)) {
            return NO;
        }
    }
    return YES;
}

NSString *LCUpdaterReplaceResidueSuffix(NSString *name) {
    if (![name isKindOfClass:[NSString class]]) {
        return nil;
    }
    if ([name hasSuffix:@".signing-quarantine"]) {
        return @".signing-quarantine";
    }
    if ([name hasSuffix:@".rollback"]) {
        return @".rollback";
    }
    if ([name hasSuffix:@".tmp"]) {
        return @".tmp";
    }
    return nil;
}
