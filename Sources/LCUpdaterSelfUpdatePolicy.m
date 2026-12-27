// LCAppUpdater — pure self-update decision helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterSelfUpdatePolicy.h"
#import "LCUpdaterSafeValuePolicy.h"
#import "LCUpdaterVersionOrder.h"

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
    if ([fromHost isEqualToString:@"api.github.com"]) {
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
