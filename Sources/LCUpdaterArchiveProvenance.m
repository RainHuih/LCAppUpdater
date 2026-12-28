// LCAppUpdater — canonical archive provenance and origin-bound slot identity.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import <CommonCrypto/CommonDigest.h>
#import <CoreFoundation/CoreFoundation.h>
#import <errno.h>
#import <limits.h>
#import <math.h>
#import <stdlib.h>
#import <string.h>

NSString * const LCUpdaterArchiveIndexSchemaKey = @"schemaVersion";
const NSInteger LCUpdaterArchiveProvenanceSchemaVersion = 2;

static NSString *LCUpdaterArchiveHexDigest(NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) {
        return nil;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSString *LCUpdaterTrimmedBundleID(NSString *bundleIdentifier) {
    if (![bundleIdentifier isKindOfClass:[NSString class]]) {
        return nil;
    }
    return [bundleIdentifier stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

/// Percent-encoding spelling normalization: decode triplets
/// naming a character allowed literally (unreserved, plus
/// path sub-delims in paths, so quantumsource%2B%2B.json
/// keys like quantumsource++.json) and uppercase the hex
/// of the rest. Reserved triplets stay encoded.
static NSString *LCUpdaterPercentNormalize(NSString *text,
                                           BOOL pathChars) {
    if (![text containsString:@"%"]) return text ?: @"";
    NSMutableString *out =
        [NSMutableString stringWithCapacity:text.length];
    NSUInteger i = 0;
    while (i < text.length) {
        unichar ch = [text characterAtIndex:i];
        if (ch == '%' && i + 2 < text.length) {
            NSString *hex =
                [text substringWithRange:NSMakeRange(i + 1, 2)];
            NSScanner *scanner =
                [NSScanner scannerWithString:hex];
            unsigned int value = 0;
            if ([scanner scanHexInt:&value] && scanner.atEnd &&
                value < 128) {
                char decoded = (char)value;
                BOOL unreserved =
                    (decoded >= 'A' && decoded <= 'Z') ||
                    (decoded >= 'a' && decoded <= 'z') ||
                    (decoded >= '0' && decoded <= '9') ||
                    decoded == '-' || decoded == '.' ||
                    decoded == '_' || decoded == '~';
                BOOL pathChar = pathChars &&
                    [@"!$&'()*+,;=:@" containsString:
                        [NSString stringWithFormat:@"%c", decoded]];
                if (unreserved || pathChar) {
                    [out appendFormat:@"%c", decoded];
                } else {
                    [out appendFormat:@"%%%02X", value];
                }
                i += 3;
                continue;
            }
        }
        [out appendFormat:@"%C", ch];
        i++;
    }
    return out;
}
static NSString *LCUpdaterCanonicalizePath(NSString *path) {
    if (path.length == 0) {
        return @"";
    }
    BOOL absolute = [path hasPrefix:@"/"];
    NSMutableArray<NSString *> *segments = [[path componentsSeparatedByString:@"/"] mutableCopy];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    BOOL removedTrailingDotSegment = NO;
    for (NSUInteger i = 0; i < segments.count; i++) {
        NSString *segment =
            LCUpdaterPercentNormalize(segments[i], YES);
        if (([segment isEqualToString:@"."] ||
             [segment isEqualToString:@".."]) &&
            ![segments[i] isEqualToString:segment]) {
            // Encoded dot segment (%2E%2E) is a literal name,
            // not traversal: keep it encoded.
            segment = [segment
                stringByReplacingOccurrencesOfString:@"."
                                          withString:@"%2E"];
        }
        BOOL last = i + 1 == segments.count;
        if ([segment isEqualToString:@"."]) {
            if (last) {
                removedTrailingDotSegment = YES;
            }
            continue;
        }
        if ([segment isEqualToString:@".."]) {
            if (out.count > (absolute ? 1 : 0)) {
                [out removeLastObject];
            }
            if (last) {
                removedTrailingDotSegment = YES;
            }
            continue;
        }
        [out addObject:segment];
    }
    NSString *joined = [out componentsJoinedByString:@"/"];
    if (absolute && joined.length == 0) {
        joined = @"/";
    }
    if (removedTrailingDotSegment && ![joined hasSuffix:@"/"]) {
        joined = [joined stringByAppendingString:@"/"];
    }
    return joined.length ? joined : (absolute ? @"/" : @"");
}

/// Hash credential values carried in the PATH itself:
/// /unlock/<secret>/app.ipa, /token=<secret>/…, and
/// ;token=<secret> matrix params. Query/userinfo hashing
/// alone persisted the path verbatim into the resume map,
/// the archive index and the asset key. The segment after
/// a credential keyword (and any credential key=value
/// value) becomes a __lc_path_sha256= marker: identity
/// still distinguishes secrets, plaintext never persists.
/// A persisted marker is kept only on the persisted path;
/// fresh input spelling the marker is hashed like any
/// other value (same anti-forgery rule as query/userinfo).
static NSString *LCUpdaterRedactCanonicalPath(
    NSString *path, BOOL preservePersistedMarker) {
    if (!path.length) {
        return path ?: @"";
    }
    NSString *markerPrefix = @"__lc_path_sha256=";
    NSString *(^redactValue)(NSString *) =
        ^NSString *(NSString *value) {
            if (preservePersistedMarker &&
                [value hasPrefix:markerPrefix]) {
                NSString *candidate = [value
                    substringFromIndex:markerPrefix.length];
                NSCharacterSet *hex = [NSCharacterSet
                    characterSetWithCharactersInString:
                        @"0123456789abcdef"];
                if (candidate.length == 64 &&
                    [candidate rangeOfCharacterFromSet:
                        [hex invertedSet]].location ==
                        NSNotFound) {
                    return value;
                }
            }
            NSString *digest = LCUpdaterArchiveHexDigest(
                value.length ? value : @"\0empty-path-value");
            return digest.length
                ? [markerPrefix stringByAppendingString:digest]
                : markerPrefix;
        };
    NSArray<NSString *> *segments =
        [path componentsSeparatedByString:@"/"];
    NSMutableArray<NSString *> *out =
        [NSMutableArray arrayWithCapacity:segments.count];
    BOOL previousWasKeyword = NO;
    for (NSString *segment in segments) {
        NSString *result = segment;
        if (previousWasKeyword && segment.length) {
            result = redactValue(segment);
        } else if (segment.length) {
            // key=value segment / ;key=value matrix params:
            // redact only the credential values, keep the
            // rest of the segment's identity.
            NSArray<NSString *> *parts =
                [segment componentsSeparatedByString:@";"];
            NSMutableArray<NSString *> *cleanParts =
                [NSMutableArray arrayWithCapacity:parts.count];
            for (NSString *part in parts) {
                NSRange eq = [part rangeOfString:@"="];
                if (eq.location != NSNotFound &&
                    eq.location + 1 < part.length &&
                    LCUpdaterPathSegmentIsCredentialKeyword(
                        [part substringToIndex:eq.location])) {
                    [cleanParts addObject:[NSString
                        stringWithFormat:@"%@=%@",
                            [part substringToIndex:eq.location],
                            redactValue([part
                                substringFromIndex:
                                    eq.location + 1])]];
                } else {
                    [cleanParts addObject:part];
                }
            }
            result = [cleanParts componentsJoinedByString:@";"];
        }
        [out addObject:result];
        // A3-07: an empty segment must not clear the keyword
        // state — /unlock//SECRET/ otherwise persisted the
        // secret in clear, bypassed by a single extra slash.
        // The next non-empty segment is still the value.
        if (segment.length) {
            previousWasKeyword =
                LCUpdaterPathSegmentIsCredentialKeyword(segment);
        }
    }
    return [out componentsJoinedByString:@"/"];
}

/// Canonicalization split (marker forgery): a NEW url (the
/// NSURL entry point — fresh source/download URLs) always
/// hashes its whole query/userinfo, including a literal
/// "__lc_query_sha256=<64hex>" / "__lc_userinfo_sha256=<64hex>"
/// spelling, so a crafted URL cannot collide with the
/// canonical form of a different, credential-bearing URL.
/// Only persisted validation (the NSString entry point,
/// used on stored canonical strings / index records /
/// bindings / resume+handoff restore) recognizes an existing
/// marker, keeping stored entries idempotent: lookup
/// compares the stored record verbatim against the fresh
/// identity, and commit re-canonicalizes the record's
/// already-canonical fields through the persisted path.
static NSString *LCUpdaterCanonicalArchiveURLStringInternal(
    NSURL *url, BOOL preservePersistedMarker) {
    if (![url isKindOfClass:[NSURL class]]) {
        return nil;
    }
    NSString *raw = url.absoluteString;
    if (raw.length == 0) {
        return nil;
    }
    NSRange fragment = [raw rangeOfString:@"#"];
    if (fragment.location != NSNotFound) {
        raw = [raw substringToIndex:fragment.location];
    }
    NSRange schemeSeparator = [raw rangeOfString:@"://"];
    if (schemeSeparator.location == NSNotFound || schemeSeparator.location == 0) {
        return nil;
    }
    NSString *scheme = [[raw substringToIndex:schemeSeparator.location] lowercaseString];
    NSCharacterSet *schemeChars = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+-."];
    if (scheme.length == 0 ||
        [scheme rangeOfCharacterFromSet:[schemeChars invertedSet]].location != NSNotFound) {
        return nil;
    }
    NSString *rest = [raw substringFromIndex:NSMaxRange(schemeSeparator)];
    NSRange authorityEnd = [rest rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/?"]];
    NSString *authority = authorityEnd.location == NSNotFound ? rest : [rest substringToIndex:authorityEnd.location];
    NSString *pathAndQuery = authorityEnd.location == NSNotFound ? @"" : [rest substringFromIndex:authorityEnd.location];
    NSRange queryMark = [pathAndQuery rangeOfString:@"?"];
    NSString *path = queryMark.location == NSNotFound ? pathAndQuery : [pathAndQuery substringToIndex:queryMark.location];
    NSString *query = queryMark.location == NSNotFound ? nil : [pathAndQuery substringFromIndex:queryMark.location + 1];

    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        if (authority.length == 0) {
            return nil;
        }
    }
    if ([scheme isEqualToString:@"file"]) {
        NSString *fileHost = authority.lowercaseString;
        while ([fileHost hasSuffix:@"."]) {
            fileHost = [fileHost substringToIndex:fileHost.length - 1];
        }
        if (fileHost.length != 0 && ![fileHost isEqualToString:@"localhost"]) {
            // file://host/path is not a local source/download. Empty host
            // and localhost are the same local file and normalize alike.
            return nil;
        }
        if (![path hasPrefix:@"/"]) {
            return nil;
        }
        authority = @"";
    }

    NSString *userinfo = nil;
    NSString *hostPort = authority;
    NSRange at = [authority rangeOfString:@"@" options:NSBackwardsSearch];
    if (at.location != NSNotFound) {
        userinfo = [authority substringToIndex:at.location];
        hostPort = [authority substringFromIndex:at.location + 1];
    }
    NSString *host = hostPort;
    NSString *port = nil;
    if ([hostPort hasPrefix:@"["]) {
        NSRange close = [hostPort rangeOfString:@"]"];
        if (close.location == NSNotFound) {
            return nil;
        }
        host = [hostPort substringToIndex:close.location + 1];
        if (NSMaxRange(close) + 1 < hostPort.length) {
            if ([hostPort characterAtIndex:NSMaxRange(close)] != ':') {
                return nil;
            }
            port = [hostPort substringFromIndex:NSMaxRange(close) + 1];
        }
    } else {
        NSRange colon = [hostPort rangeOfString:@":" options:NSBackwardsSearch];
        if (colon.location != NSNotFound) {
            host = [hostPort substringToIndex:colon.location];
            port = [hostPort substringFromIndex:colon.location + 1];
        }
    }
    host = host.lowercaseString;
    while (host.length > 1 && [host hasSuffix:@"."] && ![host hasSuffix:@"]"]) {
        host = [host substringToIndex:host.length - 1];
    }
    if (([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) &&
        host.length == 0) {
        return nil;
    }
    if (port != nil && port.length == 0) {
        port = nil;
    }
    if (port.length) {
        NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
        if ([port rangeOfCharacterFromSet:[digits invertedSet]].location != NSNotFound) {
            return nil;
        }
        long long portValue = port.longLongValue;
        if (portValue < 0 || portValue > 65535) {
            return nil;
        }
        if (([scheme isEqualToString:@"http"] && portValue == 80) ||
            ([scheme isEqualToString:@"https"] && portValue == 443)) {
            port = nil;
        } else {
            port = [NSString stringWithFormat:@"%lld", portValue];
        }
    }

    NSString *normalizedPath = LCUpdaterRedactCanonicalPath(
        LCUpdaterCanonicalizePath(path), preservePersistedMarker);
    NSMutableString *out = [NSMutableString stringWithFormat:@"%@://", scheme];
    if (userinfo.length) {
        // Preserve identity distinction without persisting
        // credentials. The marker form is recognized only
        // when validating a persisted canonical string.
        NSString *markerPrefix = @"__lc_userinfo_sha256=";
        NSString *digest = nil;
        if (preservePersistedMarker &&
            [userinfo hasPrefix:markerPrefix]) {
            NSString *candidate = [userinfo substringFromIndex:markerPrefix.length];
            NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:
                @"0123456789abcdef"];
            if (candidate.length == 64 &&
                [candidate rangeOfCharacterFromSet:[hex invertedSet]].location == NSNotFound) {
                digest = candidate;
            }
        }
        if (!digest) {
            digest = LCUpdaterArchiveHexDigest(userinfo);
        }
        if (!digest.length) {
            return nil;
        }
        [out appendFormat:@"%@%@@", markerPrefix, digest];
    }
    [out appendString:host];
    if (port.length) {
        [out appendFormat:@":%@", port];
    }
    [out appendString:normalizedPath];
    if (query != nil) {
        NSString *markerPrefix = @"__lc_query_sha256=";
        NSString *digest = nil;
        if (preservePersistedMarker &&
            [query hasPrefix:markerPrefix]) {
            NSString *candidate = [query substringFromIndex:markerPrefix.length];
            NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:
                @"0123456789abcdef"];
            if (candidate.length == 64 &&
                [candidate rangeOfCharacterFromSet:[hex invertedSet]].location == NSNotFound) {
                digest = candidate;
            }
        }
        if (!digest) {
            // An empty query is still distinct from no query; hash a
            // sentinel because the digest helper rejects empty input.
            digest = LCUpdaterArchiveHexDigest(query.length ? LCUpdaterPercentNormalize(query, NO) : @"\0empty-query");
        }
        if (!digest.length) {
            return nil;
        }
        [out appendFormat:@"?%@%@", markerPrefix, digest];
    }
    return out;
}

NSString *LCUpdaterCanonicalArchiveURLString(NSURL *url) {
    // New-URL canonicalization: never trust a marker spelling
    // in the input (see the internal function's comment).
    return LCUpdaterCanonicalArchiveURLStringInternal(url, NO);
}

NSString *LCUpdaterCanonicalArchiveURLStringFromFreshString(
    NSString *string) {
    // Fresh input: marker spellings are hashed, never trusted
    // (same rule as the NSURL entry point).
    if (![string isKindOfClass:[NSString class]] || string.length == 0) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:string];
    return url ? LCUpdaterCanonicalArchiveURLStringInternal(url, NO)
               : nil;
}

NSString *LCUpdaterCanonicalArchiveURLStringFromPersistedString(
    NSString *string) {
    // Persisted validation: stored canonical strings keep
    // their marker identity. Callers holding a fresh,
    // untrusted URL must use the Fresh entry above.
    if (![string isKindOfClass:[NSString class]] || string.length == 0) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:string];
    return url ? LCUpdaterCanonicalArchiveURLStringInternal(url, YES)
               : nil;
}

NSString *LCUpdaterCanonicalArchiveURLStringFromString(NSString *string) {
    return LCUpdaterCanonicalArchiveURLStringFromPersistedString(string);
}


/// A3-11: credential-bearing strings WITHOUT "://" — the
/// sanitizers below used to return them verbatim, persisting
/// protocol-relative (//user:pass@host/…), opaque-scheme
/// (https:host/unlock/…, token:…), relative-path
/// (/unlock/<secret>/…) and bare assignment (…?sig=…)
/// credentials in clear. Detection is deliberately narrow:
/// plain names, bundle ids, owner/repo and schemeless
/// host/path identities carry none of these shapes and pass
/// through untouched.
static BOOL LCUpdaterOpaqueStringCarriesCredentials(NSString *text) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) {
        return NO;
    }
    NSString *lower = trimmed.lowercaseString;
    if ([lower hasPrefix:@"bearer "] ||
        [lower containsString:@" bearer "]) {
        return YES;
    }
    // Credential assignment anywhere: token=…, ?sig=…,
    // #access_token=…, ;unlockCode=… (name judged by the
    // same keyword table as path segments).
    NSCharacterSet *separators = [NSCharacterSet
        characterSetWithCharactersInString:@"&;?# \t"];
    for (NSString *pair in
         [trimmed componentsSeparatedByCharactersInSet:separators]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location != NSNotFound && eq.location > 0 &&
            eq.location + 1 < pair.length) {
            NSString *name = [pair substringToIndex:eq.location];
            // Last path component of the name (host/token=…).
            name = [name componentsSeparatedByString:@"/"].lastObject;
            if (LCUpdaterPathSegmentIsCredentialKeyword(name)) {
                return YES;
            }
        }
    }
    // Path-carried: a credential keyword segment followed by
    // a non-empty value segment (empty segments skipped,
    // mirroring the A3-07 redaction rule).
    NSArray<NSString *> *segments =
        [trimmed componentsSeparatedByString:@"/"];
    for (NSUInteger i = 0; i < segments.count; i++) {
        if (!LCUpdaterPathSegmentIsCredentialKeyword(segments[i])) {
            continue;
        }
        for (NSUInteger j = i + 1; j < segments.count; j++) {
            if ([segments[j] length]) {
                return YES;
            }
        }
    }
    // Userinfo shape: user:pass@host (a bare e-mail has no
    // colon before the @ and is not a credential).
    NSRange at = [trimmed rangeOfString:@"@"];
    if (at.location != NSNotFound && at.location > 0) {
        NSString *beforeAt = [trimmed substringToIndex:at.location];
        if ([beforeAt containsString:@":"] &&
            ![beforeAt containsString:@"/"]) {
            return YES;
        }
    }
    // Opaque scheme: scheme:rest with no "//". Known URL
    // schemes are URL-shaped whatever follows; any other
    // scheme counts only when the scheme itself names a
    // credential or the rest carries @/?/#/= structure
    // (so "gh:owner/repo"-style identities and prose
    // "note: text" stay untouched — gh: is validated by
    // its own entry point before reaching here).
    NSRange colon = [trimmed rangeOfString:@":"];
    if (colon.location != NSNotFound && colon.location > 0 &&
        colon.location + 1 < trimmed.length) {
        NSString *scheme =
            [trimmed substringToIndex:colon.location].lowercaseString;
        NSCharacterSet *schemeChars = [NSCharacterSet
            characterSetWithCharactersInString:
                @"abcdefghijklmnopqrstuvwxyz0123456789+-."];
        BOOL schemeShaped =
            [scheme rangeOfCharacterFromSet:
                [schemeChars invertedSet]].location == NSNotFound &&
            scheme.length >= 2;
        if (schemeShaped) {
            static NSSet<NSString *> *urlSchemes;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                urlSchemes = [NSSet setWithArray:@[
                    @"http", @"https", @"ftp", @"ws", @"wss",
                    @"file", @"mailto", @"data", @"blob",
                    @"git", @"ssh"]];
            });
            NSString *rest =
                [trimmed substringFromIndex:colon.location + 1];
            if ([urlSchemes containsObject:scheme] ||
                LCUpdaterPathSegmentIsCredentialKeyword(scheme) ||
                [rest rangeOfCharacterFromSet:
                    [NSCharacterSet characterSetWithCharactersInString:
                        @"@?#="]].location != NSNotFound) {
                return YES;
            }
        }
    }
    return NO;
}

/// Already-hashed opaque form (idempotent re-sanitize).
static BOOL LCUpdaterIsHashedOpaqueString(NSString *text) {
    NSString *prefix = @"invalid-url-sha256:";
    if (![text hasPrefix:prefix]) {
        return NO;
    }
    NSString *candidate = [text substringFromIndex:prefix.length];
    NSCharacterSet *hex = [NSCharacterSet
        characterSetWithCharactersInString:@"0123456789abcdef"];
    return candidate.length == 64 &&
        [candidate rangeOfCharacterFromSet:
            [hex invertedSet]].location == NSNotFound;
}

static NSString *LCUpdaterHashedOpaqueString(NSString *text) {
    if (LCUpdaterIsHashedOpaqueString(text)) {
        return text;
    }
    NSString *digest = LCUpdaterArchiveHexDigest(text);
    return digest.length
        ? [@"invalid-url-sha256:" stringByAppendingString:digest]
        : @"";
}

/// Canonical form for the two non-"://" URL shapes that have
/// one: protocol-relative //host/… and opaque http(s):host/…
/// (read as https/http respectively, so userinfo/query/path
/// credentials hash exactly like the "://" form). Nil for
/// every other shape — callers hash those whole.
static NSString *LCUpdaterCanonicalOpaqueURLString(NSString *text,
                                                   BOOL fresh) {
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *candidate = nil;
    if ([trimmed hasPrefix:@"//"]) {
        candidate = [@"https:" stringByAppendingString:trimmed];
    } else {
        for (NSString *scheme in @[@"https", @"http"]) {
            NSString *prefix = [scheme stringByAppendingString:@":"];
            if ([trimmed.lowercaseString hasPrefix:prefix]) {
                NSString *rest =
                    [trimmed substringFromIndex:prefix.length];
                while ([rest hasPrefix:@"/"]) {
                    rest = [rest substringFromIndex:1];
                }
                if (rest.length) {
                    candidate = [NSString stringWithFormat:
                        @"%@://%@", scheme, rest];
                }
                break;
            }
        }
    }
    if (!candidate) {
        return nil;
    }
    return fresh
        ? LCUpdaterCanonicalArchiveURLStringFromFreshString(candidate)
        : LCUpdaterCanonicalArchiveURLStringFromPersistedString(candidate);
}

NSString *LCUpdaterGitHubSourceKey(NSString *fullName) {
    if (![fullName isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [fullName stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([trimmed hasPrefix:@"/"]) {
        trimmed = [trimmed substringFromIndex:1];
    }
    while ([trimmed hasSuffix:@"/"]) {
        trimmed = [trimmed substringToIndex:trimmed.length - 1];
    }
    NSArray<NSString *> *parts = [trimmed componentsSeparatedByString:@"/"];
    if (parts.count != 2 || parts[0].length == 0 || parts[1].length == 0) {
        return nil;
    }
    // GitHub charset + length caps: without them a crafted
    // full name ("o/r?token", "o/r#x", whitespace/control or
    // %-escapes inside a component) minted a source key that
    // no real repository can own, aliasing/splitting alias
    // and binding identity. Owner: alphanumerics and single
    // hyphens, 1-39, no leading/trailing hyphen. Repo:
    // alphanumerics, '.', '_' and '-', 1-100, never "."/"..".
    NSString *owner = parts[0];
    NSString *repo = parts[1];
    NSCharacterSet *ownerChars = [NSCharacterSet
        characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            @"abcdefghijklmnopqrstuvwxyz0123456789-"];
    NSCharacterSet *repoChars = [NSCharacterSet
        characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            @"abcdefghijklmnopqrstuvwxyz0123456789._-"];
    if (owner.length > 39 || repo.length > 100 ||
        [owner hasPrefix:@"-"] || [owner hasSuffix:@"-"] ||
        [owner containsString:@"--"] ||
        [repo isEqualToString:@"."] ||
        [repo isEqualToString:@".."] ||
        [owner rangeOfCharacterFromSet:
            ownerChars.invertedSet].location != NSNotFound ||
        [repo rangeOfCharacterFromSet:
            repoChars.invertedSet].location != NSNotFound) {
        return nil;
    }
    return [NSString stringWithFormat:@"gh:%@/%@",
            owner.lowercaseString, repo.lowercaseString];
}

static NSString *LCUpdaterNormalizedSourceKeyInternal(
    NSString *sourceKey, BOOL fresh) {
    if (![sourceKey isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [sourceKey stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        return nil;
    }
    if ([[trimmed lowercaseString] hasPrefix:@"gh:"]) {
        return LCUpdaterGitHubSourceKey([trimmed substringFromIndex:3]);
    }
    NSString *canonical = fresh
        ? LCUpdaterCanonicalArchiveURLStringFromFreshString(trimmed)
        : LCUpdaterCanonicalArchiveURLStringFromPersistedString(trimmed);
    if (canonical.length) {
        return canonical;
    }
    if ([trimmed rangeOfString:@"://"].location != NSNotFound) {
        // Never let an unparseable credential-bearing URL become a
        // persisted identity verbatim.
        NSString *digest = LCUpdaterArchiveHexDigest(trimmed);
        return digest.length ? [@"invalid-url-sha256:" stringByAppendingString:digest] : nil;
    }
    // A3-11: protocol-relative / opaque / relative-path /
    // bare-assignment credentials have no "://" yet must
    // never persist verbatim as a source identity.
    NSString *opaque = LCUpdaterCanonicalOpaqueURLString(trimmed, fresh);
    if (opaque.length) {
        return opaque;
    }
    if (LCUpdaterOpaqueStringCarriesCredentials(trimmed)) {
        NSString *hashed = LCUpdaterHashedOpaqueString(trimmed);
        return hashed.length ? hashed : nil;
    }
    return trimmed;
}

NSString *LCUpdaterNormalizedFreshSourceKey(NSString *sourceKey) {
    return LCUpdaterNormalizedSourceKeyInternal(sourceKey, YES);
}

NSString *LCUpdaterNormalizedPersistedSourceKey(NSString *sourceKey) {
    return LCUpdaterNormalizedSourceKeyInternal(sourceKey, NO);
}

NSString *LCUpdaterNormalizedSourceKey(NSString *sourceKey) {
    // Persisted entry (see header): fresh input must use
    // LCUpdaterNormalizedFreshSourceKey so a marker spelling
    // cannot alias a credential-bearing source.
    return LCUpdaterNormalizedSourceKeyInternal(sourceKey, NO);
}

NSString *LCUpdaterSourceKeyFromCanonicalSourceURL(
    NSString *canonicalSourceURL) {
    if (![canonicalSourceURL isKindOfClass:[NSString class]] ||
        canonicalSourceURL.length == 0) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:canonicalSourceURL];
    // Only exactly /owner/repo is a GitHub repository source. A
    // longer github.com path is a JSON (or other) source hosted
    // in a repo — deriving gh:owner/repo from it would alias
    // that source to the repository's releases.
    // A non-default port or userinfo (in canonical form, the
    // hashed userinfo marker) is a different origin than
    // plain github.com: deriving gh:owner/repo would alias
    // it to the repository source. The canonicalizer strips
    // the default port, so any port present is non-default.
    // https only: an http://github.com/owner/repo source is a
    // different (downgradeable) origin and must not alias the
    // repository's gh: key.
    if ([url.scheme.lowercaseString isEqualToString:@"https"] &&
        [url.host.lowercaseString isEqualToString:@"github.com"] &&
        url.pathComponents.count == 3 && !url.query.length &&
        !url.port && !url.user.length && !url.password.length) {
        NSString *key = LCUpdaterGitHubSourceKey(
            [NSString stringWithFormat:@"%@/%@",
                url.pathComponents[1], url.pathComponents[2]]);
        if (key.length) {
            return key;
        }
    }
    return LCUpdaterNormalizedPersistedSourceKey(canonicalSourceURL);
}

NSNumber *LCUpdaterNormalizedDeclaredSize(id value) {
    if ([value isKindOfClass:[NSNumber class]]) {
        NSNumber *number = (NSNumber *)value;
        if (CFGetTypeID((CFTypeRef)number) == CFBooleanGetTypeID()) {
            return nil;
        }
        if (!CFNumberIsFloatType((CFNumberRef)number)) {
            const char *type = number.objCType;
            if (type && (strcmp(type, @encode(unsigned char)) == 0 ||
                         strcmp(type, @encode(unsigned short)) == 0 ||
                         strcmp(type, @encode(unsigned int)) == 0 ||
                         strcmp(type, @encode(unsigned long)) == 0 ||
                         strcmp(type, @encode(unsigned long long)) == 0)) {
                unsigned long long unsignedSize = number.unsignedLongLongValue;
                if (unsignedSize == 0 ||
                    unsignedSize > (unsigned long long)LLONG_MAX) {
                    return nil;
                }
                return @((long long)unsignedSize);
            }
            long long size = number.longLongValue;
            return size > 0 ? @(size) : nil;
        }
        double size = number.doubleValue;
        // (double)LLONG_MAX rounds up to exactly 2^63, so the bound must
        // be strict: converting 2^63 to long long would be undefined.
        if (!(size > 0) || size != floor(size) || size >= 9223372036854775808.0) {
            return nil;
        }
        return @((long long)size);
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (text.length == 0) {
            return nil;
        }
        // Plain integer strings parse exactly (LLONG_MAX included);
        // decimal/exponent spellings fall through to the double path.
        const char *utf8 = text.UTF8String;
        BOOL plainInteger = utf8 && utf8[0] != '\0';
        for (NSUInteger i = (utf8 && utf8[0] == '+') ? 1 : 0;
             plainInteger && utf8[i] != '\0'; i++) {
            plainInteger = utf8[i] >= '0' && utf8[i] <= '9';
        }
        if (plainInteger && (utf8[0] != '+' || text.length > 1)) {
            errno = 0;
            char *end = NULL;
            long long parsed = strtoll(utf8, &end, 10);
            if (errno == ERANGE || !end || *end != '\0' || parsed <= 0) {
                return nil;
            }
            return @(parsed);
        }
        NSScanner *scanner = [NSScanner scannerWithString:text];
        scanner.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        double parsed = 0;
        if (![scanner scanDouble:&parsed] || !scanner.isAtEnd) {
            return nil;
        }
        if (!(parsed > 0) || parsed != floor(parsed) ||
            parsed >= 9223372036854775808.0) {
            return nil;
        }
        return @((long long)parsed);
    }
    return nil;
}

NSNumber *LCUpdaterDeclaredSizeFromDictionary(NSDictionary *dictionary) {
    if (![dictionary isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    // Verification-grade: canonical `size` only (see header).
    return LCUpdaterNormalizedDeclaredSize(dictionary[@"size"]);
}

NSNumber *LCUpdaterDisplayDeclaredSizeFromDictionary(
    NSDictionary *dictionary) {
    if (![dictionary isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    return LCUpdaterNormalizedDeclaredSize(dictionary[@"size"]) ?:
        LCUpdaterNormalizedDeclaredSize(dictionary[@"fileSize"]) ?:
        LCUpdaterNormalizedDeclaredSize(dictionary[@"downloadSize"]);
}

NSString *LCUpdaterNormalizedDeclaredSHA256(id value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *text = [(NSString *)value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if (text.length != 64) {
        return nil;
    }
    NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:
        @"0123456789abcdef"];
    if ([text rangeOfCharacterFromSet:[hex invertedSet]].location != NSNotFound) {
        return nil;
    }
    return text;
}

BOOL LCUpdaterBindingMatchesSource(NSDictionary *binding,
                                   BOOL isGitHub,
                                   NSString *gitHubFullName,
                                   NSURL *sourceURL,
                                   NSString *appName) {
    if (![binding isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    id kindValue = binding[@"kind"];
    NSString *kind = [kindValue isKindOfClass:[NSString class]] ? kindValue : @"";
    if ([kind isEqualToString:@"github"]) {
        if (!isGitHub) {
            return NO;
        }
        id repoValue = binding[@"repo"];
        NSString *boundKey = [repoValue isKindOfClass:[NSString class]]
            ? LCUpdaterGitHubSourceKey(repoValue) : nil;
        NSString *sourceKey = LCUpdaterGitHubSourceKey(gitHubFullName);
        return boundKey.length && [boundKey isEqualToString:sourceKey];
    }
    if ([kind isEqualToString:@"json"]) {
        if (isGitHub) {
            return NO;
        }
        id urlValue = binding[@"url"];
        // Bound URL is persisted canonical form; the candidate
        // source URL is fresh. Fresh bindings must enter via
        // LCUpdaterSanitizedFreshAppBinding, never raw here.
        NSString *bound = [urlValue isKindOfClass:[NSString class]]
            ? LCUpdaterCanonicalArchiveURLStringFromPersistedString(urlValue) : nil;
        NSString *source = LCUpdaterCanonicalArchiveURLString(sourceURL);
        if (!bound.length || ![bound isEqualToString:source]) {
            return NO;
        }
        id nameValue = binding[@"appName"];
        NSString *boundName = [nameValue isKindOfClass:[NSString class]] ? nameValue : @"";
        if (boundName.length == 0) {
            return YES;
        }
        // Messaging nil returns NSOrderedSame (0), which would match any
        // bound name; a missing candidate name must never match a named
        // binding.
        if (appName.length == 0) {
            return NO;
        }
        return [appName caseInsensitiveCompare:boundName] == NSOrderedSame;
    }
    return NO;
}

static NSString *LCUpdaterSanitizedBindingString(NSString *text,
                                                 BOOL fresh) {
    if ([text rangeOfString:@"://"].location == NSNotFound) {
        // A3-11: no "://" is not proof of no credential
        // (//user:pass@host, /unlock/<secret>/, ?sig=…).
        NSString *opaque =
            LCUpdaterCanonicalOpaqueURLString(text, fresh);
        if (opaque.length) {
            return opaque;
        }
        if (LCUpdaterOpaqueStringCarriesCredentials(text)) {
            return LCUpdaterHashedOpaqueString(text);
        }
        return text;
    }
    NSString *canonical = fresh
        ? LCUpdaterCanonicalArchiveURLStringFromFreshString(text)
        : LCUpdaterCanonicalArchiveURLStringFromPersistedString(text);
    if (canonical.length) {
        return canonical;
    }
    NSString *digest = LCUpdaterArchiveHexDigest(text);
    return digest.length ? [@"invalid-url-sha256:" stringByAppendingString:digest] : @"";
}

/// Bounded recursion: bindings arrive from stored defaults /
/// config import / sync restore, so nesting depth, node count
/// and string size are attacker- or corruption-controlled. A
/// crafted 100k-deep value must drop, not overflow the stack;
/// the budget is shared across one whole bindings dictionary
/// so breadth cannot multiply the work either. Node count
/// alone did not bound bytes (200k nodes x 64 KB strings, or
/// one unbounded NSData), so a shared byte budget is charged
/// for every string/key/data payload kept. Legit bindings
/// are flat scalars — every cap here is far above real shape.
static BOOL LCUpdaterBindingChargeBytes(NSUInteger *byteBudget,
                                        NSUInteger bytes) {
    if (bytes > *byteBudget) {
        return NO;
    }
    *byteBudget -= bytes;
    return YES;
}
static NSUInteger LCUpdaterBindingStringBytes(NSString *text) {
    NSUInteger utf8 =
        [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    return MAX(utf8, text.length);
}
static id LCUpdaterSanitizedBindingValue(id value, NSUInteger depth,
                                         NSUInteger *budget,
                                         NSUInteger *byteBudget,
                                         BOOL fresh) {
    if (depth > 6 || *budget == 0) {
        return nil;
    }
    (*budget)--;
    if ([value isKindOfClass:[NSString class]]) {
        if ([(NSString *)value length] > 64 * 1024 ||
            !LCUpdaterBindingChargeBytes(
                byteBudget,
                LCUpdaterBindingStringBytes((NSString *)value))) {
            return nil;
        }
        return LCUpdaterSanitizedBindingString((NSString *)value, fresh);
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *out = [NSMutableDictionary dictionary];
        for (id key in (NSDictionary *)value) {
            if (![key isKindOfClass:[NSString class]] ||
                [(NSString *)key length] > 64 * 1024) {
                continue;
            }
            if (!LCUpdaterBindingChargeBytes(
                    byteBudget,
                    LCUpdaterBindingStringBytes((NSString *)key))) {
                continue;
            }
            id sanitized = LCUpdaterSanitizedBindingValue(
                ((NSDictionary *)value)[key], depth + 1, budget,
                byteBudget, fresh);
            if (sanitized) {
                out[LCUpdaterSanitizedBindingString((NSString *)key, fresh)] = sanitized;
            }
        }
        return out;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *out = [NSMutableArray array];
        for (id item in (NSArray *)value) {
            if (*budget == 0) {
                break;
            }
            id sanitized = LCUpdaterSanitizedBindingValue(
                item, depth + 1, budget, byteBudget, fresh);
            [out addObject:sanitized ?: [NSNull null]];
        }
        return out;
    }
    if ([value isKindOfClass:[NSData class]]) {
        // No legit binding carries data; cap it like a string
        // and charge its bytes (it was previously unbounded).
        if ([(NSData *)value length] > 64 * 1024 ||
            !LCUpdaterBindingChargeBytes(
                byteBudget, [(NSData *)value length])) {
            return nil;
        }
        return value;
    }
    if ([value isKindOfClass:[NSNumber class]] &&
        !isfinite([(NSNumber *)value doubleValue])) {
        // NaN/inf is not plist-persistable and poisons every
        // comparator it reaches (boundAt eviction ranking).
        return nil;
    }
    if ([value isKindOfClass:[NSNumber class]] ||
        [value isKindOfClass:[NSDate class]] ||
        [value isKindOfClass:[NSNull class]]) {
        return LCUpdaterBindingChargeBytes(byteBudget, 16)
            ? value : nil;
    }
    return nil;
}

static NSString *LCUpdaterSanitizedBindingSourceName(
    NSString *sourceName, BOOL fresh) {
    if ([sourceName rangeOfString:@"://"].location == NSNotFound) {
        // A3-11: a display name carrying credentials in a
        // non-"://" shape reduces to its host (protocol-
        // relative / opaque http(s)) or to nothing, never
        // to the verbatim string.
        NSString *opaque =
            LCUpdaterCanonicalOpaqueURLString(sourceName, fresh);
        if (opaque.length) {
            return [NSURL URLWithString:opaque].host ?: @"";
        }
        if (LCUpdaterOpaqueStringCarriesCredentials(sourceName)) {
            return @"";
        }
        return sourceName;
    }
    NSString *canonical = fresh
        ? LCUpdaterCanonicalArchiveURLStringFromFreshString(sourceName)
        : LCUpdaterCanonicalArchiveURLStringFromPersistedString(sourceName);
    NSString *host = canonical.length ? [NSURL URLWithString:canonical].host : nil;
    return host.length ? host : @"";
}

static NSString *LCUpdaterSanitizedBindingRepo(NSString *repo) {
    NSString *text = [repo stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *candidate = nil;
    if ([text rangeOfString:@"://"].location != NSNotFound) {
        // URL form: github.com only. Any other host
        // (https://evil.example/owner/repo) must not collapse
        // into a binding on that GitHub repository; the host
        // check also defeats userinfo spoofing
        // (https://github.com@evil.example/owner/repo).
        NSURL *url = [NSURL URLWithString:text];
        NSString *host = url.host.lowercaseString;
        while ([host hasSuffix:@"."]) {
            host = [host substringToIndex:host.length - 1];
        }
        NSString *scheme = url.scheme.lowercaseString;
        if (!url || (![scheme isEqualToString:@"https"] &&
                     ![scheme isEqualToString:@"http"]) ||
            (![host isEqualToString:@"github.com"] &&
             ![host isEqualToString:@"www.github.com"])) {
            return nil;
        }
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (NSString *part in [url.path componentsSeparatedByString:@"/"]) {
            if (part.length) {
                [parts addObject:part];
            }
        }
        if (parts.count < 2) {
            return nil;
        }
        // Owner/repo are the first two segments; a deeper
        // path (/owner/repo/releases) still names that repo,
        // never the last two segments.
        NSString *name = parts[1];
        if ([name.lowercaseString hasSuffix:@".git"]) {
            name = [name substringToIndex:name.length - 4];
        }
        candidate = [NSString stringWithFormat:@"%@/%@",
                     parts[0], name];
    } else {
        NSRange query = [text rangeOfCharacterFromSet:
            [NSCharacterSet characterSetWithCharactersInString:@"?#"]];
        if (query.location != NSNotFound) {
            text = [text substringToIndex:query.location];
        }
        NSRange at = [text rangeOfString:@"@" options:NSBackwardsSearch];
        if (at.location != NSNotFound) {
            // scp-like form (git@github.com:owner/repo): the
            // host must be github.com too.
            NSString *hostPart = [text substringFromIndex:at.location + 1];
            NSRange colon = [hostPart rangeOfString:@":"];
            NSRange slash = [hostPart rangeOfString:@"/"];
            if (colon.location == NSNotFound ||
                slash.location == NSNotFound ||
                slash.location < colon.location) {
                return nil;
            }
            NSString *host = [hostPart
                substringToIndex:colon.location].lowercaseString;
            if (![host isEqualToString:@"github.com"] &&
                ![host isEqualToString:@"www.github.com"]) {
                return nil;
            }
            text = [hostPart substringFromIndex:colon.location + 1];
        } else {
            // Bare host form (github.com/owner/repo) strips;
            // any other host-shaped prefix is rejected by the
            // exact owner/repo validation below.
            NSString *lower = text.lowercaseString;
            for (NSString *prefix in @[@"www.github.com/",
                                       @"github.com/"]) {
                if ([lower hasPrefix:prefix]) {
                    text = [text substringFromIndex:prefix.length];
                    break;
                }
            }
        }
        while ([text hasSuffix:@"/"]) {
            text = [text substringToIndex:text.length - 1];
        }
        if ([text.lowercaseString hasSuffix:@".git"]) {
            text = [text substringToIndex:text.length - 4];
        }
        candidate = text;
    }
    // Final shape/charset gate (same rule as the source key):
    // exactly owner/repo in GitHub's charset.
    return LCUpdaterGitHubSourceKey(candidate).length
        ? candidate : nil;
}

static NSDictionary *LCUpdaterSanitizedAppBindingWithBudget(
    NSDictionary *binding, NSUInteger *budget,
    NSUInteger *byteBudget, BOOL fresh) {
    if (![binding isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (id key in binding) {
        if (*budget == 0) {
            break;
        }
        (*budget)--;
        if (![key isKindOfClass:[NSString class]] ||
            [(NSString *)key length] > 64 * 1024) {
            continue;
        }
        NSString *field = (NSString *)key;
        if (!LCUpdaterBindingChargeBytes(
                byteBudget,
                LCUpdaterBindingStringBytes(field))) {
            break;
        }
        id value = binding[field];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 64 * 1024) {
            continue;
        }
        // Charge the string value exactly once: special
        // fields are consumed here, generic fields are
        // charged inside LCUpdaterSanitizedBindingValue.
        // Charging both places halved the effective budget
        // and dropped legit bindings near the cap.
        BOOL specialField =
            [field isEqualToString:@"url"] ||
            [field isEqualToString:@"sourceName"] ||
            [field isEqualToString:@"repo"];
        if (specialField &&
            [value isKindOfClass:[NSString class]] &&
            !LCUpdaterBindingChargeBytes(
                byteBudget,
                LCUpdaterBindingStringBytes((NSString *)value))) {
            continue;
        }
        if ([field isEqualToString:@"url"]) {
            NSString *canonical = [value isKindOfClass:[NSString class]]
                ? (fresh
                    ? LCUpdaterCanonicalArchiveURLStringFromFreshString((NSString *)value)
                    : LCUpdaterCanonicalArchiveURLStringFromPersistedString((NSString *)value))
                : nil;
            if (canonical.length) {
                out[field] = canonical;
            }
        } else if ([field isEqualToString:@"sourceName"]) {
            if ([value isKindOfClass:[NSString class]]) {
                out[field] = LCUpdaterSanitizedBindingSourceName((NSString *)value, fresh);
            }
        } else if ([field isEqualToString:@"repo"]) {
            NSString *repo = [value isKindOfClass:[NSString class]]
                ? LCUpdaterSanitizedBindingRepo((NSString *)value) : nil;
            if (repo.length) {
                out[field] = repo;
            }
        } else {
            id sanitized = LCUpdaterSanitizedBindingValue(
                value, 1, budget, byteBudget, fresh);
            if (sanitized) {
                out[LCUpdaterSanitizedBindingString(field, fresh)] = sanitized;
            }
        }
    }
    return out;
}

NSDictionary *LCUpdaterSanitizedAppBinding(NSDictionary *binding) {
    NSUInteger budget = 10000;
    NSUInteger byteBudget = 256 * 1024;
    return LCUpdaterSanitizedAppBindingWithBudget(binding,
                                                  &budget,
                                                  &byteBudget, NO);
}

NSDictionary *LCUpdaterSanitizedFreshAppBinding(
    NSDictionary *binding) {
    NSUInteger budget = 10000;
    NSUInteger byteBudget = 256 * 1024;
    return LCUpdaterSanitizedAppBindingWithBudget(binding,
                                                  &budget,
                                                  &byteBudget, YES);
}

static NSDictionary *LCUpdaterSanitizedAppBindingsInternal(
    NSDictionary *bindings, BOOL fresh) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    if (![bindings isKindOfClass:[NSDictionary class]]) {
        return out;
    }
    // One budget for the whole store (1000 kept bindings of
    // flat scalars need ~10k nodes; this is 20x headroom).
    NSUInteger budget = 200000;
    // 1000 legit bindings of flat scalars are well under
    // 1 MB; 4 MB bounds a crafted store's persisted size.
    NSUInteger byteBudget = 4 * 1024 * 1024;
    for (id key in bindings) {
        if (budget == 0) {
            break;
        }
        budget--; // every entry examined costs, dict or not
        if ([key isKindOfClass:[NSString class]] &&
            !LCUpdaterBindingChargeBytes(
                &byteBudget,
                LCUpdaterBindingStringBytes((NSString *)key))) {
            break;
        }
        if (![key isKindOfClass:[NSString class]] ||
            [(NSString *)key length] > 64 * 1024) {
            continue;
        }
        NSDictionary *sanitized =
            LCUpdaterSanitizedAppBindingWithBudget(bindings[key],
                                                   &budget,
                                                   &byteBudget, fresh);
        if (sanitized) {
            NSString *bundleKey = [LCUpdaterSanitizedBindingString(
                (NSString *)key, fresh) stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]]
                .lowercaseString;
            if (bundleKey.length) {
                out[bundleKey] = sanitized;
            }
        }
    }
    if (out.count > 1000) {
        // Write cap, one sort (never a rescan per
        // eviction): manual bindings outrank auto ones
        // (a manual Link carries no boundAt, so ranking
        // by boundAt alone evicted explicit user links
        // first), then most recently bound (boundAt,
        // missing = oldest), key order breaking ties so
        // the kept set is deterministic.
        NSArray<NSString *> *ranked =
            [out.allKeys sortedArrayUsingComparator:
                ^NSComparisonResult(NSString *a, NSString *b) {
                    BOOL autoA = LCUpdaterPersistedBoolIsTrue(
                        out[a][@"auto"]);
                    BOOL autoB = LCUpdaterPersistedBoolIsTrue(
                        out[b][@"auto"]);
                    if (autoA != autoB) {
                        return autoA ? NSOrderedDescending
                                     : NSOrderedAscending;
                    }
                    id atA = out[a][@"boundAt"];
                    id atB = out[b][@"boundAt"];
                    NSTimeInterval timeA =
                        [atA isKindOfClass:[NSNumber class]] &&
                            isfinite([(NSNumber *)atA doubleValue])
                            ? [(NSNumber *)atA doubleValue] : 0;
                    NSTimeInterval timeB =
                        [atB isKindOfClass:[NSNumber class]] &&
                            isfinite([(NSNumber *)atB doubleValue])
                            ? [(NSNumber *)atB doubleValue] : 0;
                    if (timeA != timeB) {
                        return timeA > timeB
                            ? NSOrderedAscending
                            : NSOrderedDescending;
                    }
                    return [a compare:b];
                }];
        for (NSString *key in
             [ranked subarrayWithRange:
                 NSMakeRange(1000, ranked.count - 1000)]) {
            [out removeObjectForKey:key];
        }
    }
    return out;
}

NSDictionary *LCUpdaterSanitizedAppBindings(NSDictionary *bindings) {
    return LCUpdaterSanitizedAppBindingsInternal(bindings, NO);
}

NSDictionary *LCUpdaterSanitizedFreshAppBindings(
    NSDictionary *bindings) {
    return LCUpdaterSanitizedAppBindingsInternal(bindings, YES);
}

static NSString *LCUpdaterArchiveSanitizedComponent(NSString *value) {
    NSString *text = value.length ? value : @"App";
    NSCharacterSet *keep = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-."];
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    BOOL lastUnderscore = NO;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            [out appendFormat:@"%C", c];
            lastUnderscore = NO;
        } else if (!lastUnderscore) {
            [out appendString:@"_"];
            lastUnderscore = YES;
        }
    }
    while (out.length && ([out characterAtIndex:0] == '.' || [out characterAtIndex:0] == '_')) {
        [out deleteCharactersInRange:NSMakeRange(0, 1)];
    }
    while (out.length && [out characterAtIndex:out.length - 1] == '_') {
        [out deleteCharactersInRange:NSMakeRange(out.length - 1, 1)];
    }
    if (out.length > 64) {
        out = [[out substringToIndex:64] mutableCopy];
    }
    return out.length ? out : @"App";
}

/// Local-import content identity: canonical
/// file:///local-import/<sha256> (the pre-r2 form carried a
/// trailing /<file name>). Returns the name-free canonical
/// form, or nil for any other URL. A renamed copy of the
/// same IPA must land in the same slot (route-A r2 M1), so
/// identity creation, the digest/slot and record comparison
/// all normalize through here; appName/version stay in the
/// record as display facts only.
static NSString *LCUpdaterLocalImportCanonicalKey(
    NSString *canonical) {
    NSString *prefix = @"file:///local-import/";
    if (![canonical isKindOfClass:[NSString class]] ||
        ![canonical hasPrefix:prefix] ||
        canonical.length < prefix.length + 64) {
        return nil;
    }
    NSString *hash = [canonical substringWithRange:
        NSMakeRange(prefix.length, 64)];
    NSCharacterSet *hex = [NSCharacterSet
        characterSetWithCharactersInString:
            @"0123456789abcdef"];
    if ([hash rangeOfCharacterFromSet:hex.invertedSet]
            .location != NSNotFound) {
        return nil;
    }
    NSString *rest = [canonical
        substringFromIndex:prefix.length + 64];
    if (rest.length && ![rest hasPrefix:@"/"]) {
        return nil;
    }
    return [prefix stringByAppendingString:hash];
}

/// YES only when BOTH canonical URLs are the same local-
/// import content identity (the import flow stamps the
/// identity URL as source and download alike).
static BOOL LCUpdaterIsLocalImportCanonicalPair(
    NSString *canonicalSource, NSString *canonicalDownload) {
    NSString *key =
        LCUpdaterLocalImportCanonicalKey(canonicalSource);
    return key.length &&
        [key isEqualToString:
            LCUpdaterLocalImportCanonicalKey(canonicalDownload)];
}

@interface LCUpdaterArchiveIdentity ()
@property (nonatomic, assign, readwrite) BOOL valid;
@end

@implementation LCUpdaterArchiveIdentity
+ (instancetype)identityWithAppName:(NSString *)appName
                   bundleIdentifier:(NSString *)bundleIdentifier
                            version:(NSString *)version
                         sourceURL:(NSURL *)sourceURL
                       downloadURL:(NSURL *)downloadURL
                    downloadScheme:(NSString *)downloadScheme {
    LCUpdaterArchiveIdentity *identity = [[LCUpdaterArchiveIdentity alloc] init];
    identity.appName = [appName isKindOfClass:[NSString class]]
        ? appName : @"";
    identity.bundleIdentifier = LCUpdaterTrimmedBundleID(bundleIdentifier);
    identity.version = [version isKindOfClass:[NSString class]]
        ? version : @"";
    identity.canonicalSourceURL = LCUpdaterCanonicalArchiveURLString(sourceURL) ?: @"";
    identity.canonicalDownloadURL = LCUpdaterCanonicalArchiveURLString(downloadURL) ?: @"";
    // Strip the legacy /<file name> tail from a local-import
    // identity (persisted resume records still carry it) so
    // old and new spellings share one slot/digest.
    if (LCUpdaterIsLocalImportCanonicalPair(
            identity.canonicalSourceURL,
            identity.canonicalDownloadURL)) {
        NSString *key = LCUpdaterLocalImportCanonicalKey(
            identity.canonicalSourceURL);
        identity.canonicalSourceURL = key;
        identity.canonicalDownloadURL = key;
    }
    NSString *scheme = downloadScheme.lowercaseString ?: @"";
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"] ||
        [scheme isEqualToString:@"file"]) {
        identity.downloadScheme = [scheme copy];
    } else {
        identity.downloadScheme = @"";
    }
    // Shared caps with the index sanitizer (see header):
    // accepting a longer field here committed a slot whose
    // record the index then dropped as over-cap, leaving it
    // permanently unreusable. Reject at creation instead.
    identity.valid = identity.appName.length > 0 &&
        identity.appName.length <=
            LCUpdaterArchiveIndexMaxAppNameLength &&
        identity.version.length > 0 &&
        identity.version.length <=
            LCUpdaterArchiveIndexMaxVersionLength &&
        identity.bundleIdentifier.length <=
            LCUpdaterArchiveIndexMaxBundleIDLength &&
        identity.canonicalSourceURL.length > 0 &&
        identity.canonicalSourceURL.length <=
            LCUpdaterArchiveIndexMaxURLLength &&
        identity.canonicalDownloadURL.length > 0 &&
        identity.canonicalDownloadURL.length <=
            LCUpdaterArchiveIndexMaxURLLength &&
        identity.downloadScheme.length > 0;
    return identity.valid ? identity : nil;
}

- (id)copyWithZone:(NSZone *)zone {
    LCUpdaterArchiveIdentity *copy = [[[self class] allocWithZone:zone] init];
    copy.appName = self.appName;
    copy.bundleIdentifier = self.bundleIdentifier;
    copy.version = self.version;
    copy.canonicalSourceURL = self.canonicalSourceURL;
    copy.canonicalDownloadURL = self.canonicalDownloadURL;
    copy.downloadScheme = self.downloadScheme;
    copy.sourceKey = self.sourceKey;
    copy.declaredVersion = self.declaredVersion;
    copy.declaredBuild = self.declaredBuild;
    copy.assetKey = self.assetKey;
    copy.actualBundleIdentifier = self.actualBundleIdentifier;
    copy.actualVersion = self.actualVersion;
    copy.actualBuild = self.actualBuild;
    copy.valid = self.valid;
    return copy;
}

- (NSString *)provenanceDigest {
    if (!self.valid) {
        return nil;
    }
    // Local import: appName/version are file-name-derived
    // placeholders, so they must not split the slot on
    // rename — the content hash in the canonical URL is
    // the whole identity (route-A r2 M1).
    BOOL localImport = LCUpdaterIsLocalImportCanonicalPair(
        self.canonicalSourceURL, self.canonicalDownloadURL);
    NSArray<NSString *> *parts = localImport
        ? @[@"local-import", @"", @"local",
            self.canonicalSourceURL, self.canonicalDownloadURL,
            self.downloadScheme]
        : @[self.appName, self.bundleIdentifier ?: @"", self.version,
            self.canonicalSourceURL, self.canonicalDownloadURL,
            self.downloadScheme];
    NSMutableData *data = [NSMutableData data];
    for (NSString *part in parts) {
        NSData *bytes = [part dataUsingEncoding:NSUTF8StringEncoding];
        uint32_t length = (uint32_t)bytes.length;
        unsigned char bigEndian[4] = {
            (unsigned char)((length >> 24) & 0xff),
            (unsigned char)((length >> 16) & 0xff),
            (unsigned char)((length >> 8) & 0xff),
            (unsigned char)(length & 0xff)
        };
        [data appendBytes:bigEndian length:sizeof(bigEndian)];
        [data appendData:bytes];
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:32];
    for (NSUInteger i = 0; i < 16; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

- (NSString *)slotFileName {
    NSString *digest = self.provenanceDigest;
    if (!digest.length) {
        return nil;
    }
    // Local-import slot name is name-free like its digest:
    // a renamed re-import resolves to this same file.
    BOOL localImport = LCUpdaterIsLocalImportCanonicalPair(
        self.canonicalSourceURL, self.canonicalDownloadURL);
    NSString *app = LCUpdaterArchiveSanitizedComponent(
        localImport ? @"LocalImport" : self.appName);
    NSString *version = LCUpdaterArchiveSanitizedComponent(
        localImport ? @"local" : self.version);
    return [NSString stringWithFormat:@"origin_%@_%@_%@.ipa", app, version, digest];
}
- (BOOL)isValid {
    return _valid;
}
@end

@implementation LCUpdaterArchiveRecord
- (NSDictionary *)dictionaryValue {
    NSMutableDictionary *dict = [@{LCUpdaterArchiveIndexSchemaKey: @(self.schemaVersion),
                                   @"file": self.file ?: @"",
                                   @"appName": self.appName ?: @"",
                                   @"version": self.version ?: @"",
                                   @"canonicalSourceURL":
                                       LCUpdaterCanonicalArchiveURLStringFromPersistedString(self.canonicalSourceURL) ?: @"",
                                   @"canonicalDownloadURL":
                                       LCUpdaterCanonicalArchiveURLStringFromPersistedString(self.canonicalDownloadURL) ?: @"",
                                   @"downloadScheme": self.downloadScheme ?: @""} mutableCopy];
    if (self.bundleIdentifier.length) {
        dict[@"bundleIdentifier"] = self.bundleIdentifier;
    }
    NSNumber *declaredSize = LCUpdaterNormalizedDeclaredSize(self.declaredSize);
    if (declaredSize) {
        dict[@"declaredSize"] = declaredSize;
        // Compatibility projection for older directory-listing consumers.
        dict[@"size"] = declaredSize;
    }
    NSString *declaredSHA256 = LCUpdaterNormalizedDeclaredSHA256(self.declaredSHA256);
    if (declaredSHA256.length) {
        dict[@"declaredSHA256"] = declaredSHA256;
        dict[@"sha256"] = declaredSHA256;
    }
    if (self.actualSize) {
        dict[@"actualSize"] = self.actualSize;
    }
    if (self.actualSHA256.length) {
        dict[@"actualSHA256"] = self.actualSHA256;
    }
    NSString *sourceKey =
        LCUpdaterNormalizedPersistedSourceKey(self.sourceKey);
    if (sourceKey.length &&
        sourceKey.length <= LCUpdaterArchiveIndexMaxSourceKeyLength) {
        dict[@"sourceKey"] = sourceKey;
    }
    NSString *declaredVersion = [self.declaredVersion
        isKindOfClass:[NSString class]]
        ? [self.declaredVersion
              stringByTrimmingCharactersInSet:
                  [NSCharacterSet
                      whitespaceAndNewlineCharacterSet]]
        : nil;
    if (declaredVersion.length &&
        declaredVersion.length <= LCUpdaterArchiveIndexMaxDeclaredFieldLength) {
        dict[@"declaredVersion"] = declaredVersion;
    }
    NSString *declaredBuild = [self.declaredBuild
        isKindOfClass:[NSString class]]
        ? [self.declaredBuild
              stringByTrimmingCharactersInSet:
                  [NSCharacterSet
                      whitespaceAndNewlineCharacterSet]]
        : nil;
    if (declaredBuild.length && declaredBuild.length <= LCUpdaterArchiveIndexMaxDeclaredFieldLength) {
        dict[@"declaredBuild"] = declaredBuild;
    }
    NSString *assetKey =
        LCUpdaterCanonicalArchiveURLStringFromPersistedString(self.assetKey);
    if (assetKey.length &&
        assetKey.length <= LCUpdaterArchiveIndexMaxURLLength) {
        dict[@"assetKey"] = assetKey;
    }
    // Actual internal identity, bounded like the declared
    // fields; malformed values simply do not persist.
    NSString *actualBundle = LCUpdaterTrimmedBundleID(
        self.actualBundleIdentifier);
    if (actualBundle.length && actualBundle.length <= LCUpdaterArchiveIndexMaxBundleIDLength) {
        dict[@"actualBundleIdentifier"] = actualBundle;
    }
    NSString *actualVersion = [self.actualVersion
        isKindOfClass:[NSString class]]
        ? [self.actualVersion
              stringByTrimmingCharactersInSet:
                  [NSCharacterSet
                      whitespaceAndNewlineCharacterSet]]
        : nil;
    if (actualVersion.length && actualVersion.length <= LCUpdaterArchiveIndexMaxDeclaredFieldLength) {
        dict[@"actualVersion"] = actualVersion;
    }
    NSString *actualBuild = [self.actualBuild
        isKindOfClass:[NSString class]]
        ? [self.actualBuild
              stringByTrimmingCharactersInSet:
                  [NSCharacterSet
                      whitespaceAndNewlineCharacterSet]]
        : nil;
    if (actualBuild.length && actualBuild.length <= LCUpdaterArchiveIndexMaxDeclaredFieldLength) {
        dict[@"actualBuild"] = actualBuild;
    }
    return dict;
}
@end

static NSString *LCUpdaterRecordString(NSDictionary *dict, NSString *key) {
    id value = dict[key];
    return [value isKindOfClass:[NSString class]] ? (NSString *)value : nil;
}

/// NSNumber-backed integer fields are trusted only when their CF number type
/// is integral. Fractional values such as @2.5 must not truncate to an
/// otherwise valid schema/size through integerValue.
static BOOL LCUpdaterRecordStrictInteger(NSDictionary *dict,
                                         NSString *key,
                                         BOOL required,
                                         NSNumber **outNumber) {
    if (outNumber) {
        *outNumber = nil;
    }
    id value = dict[key];
    if (!value) {
        return !required;
    }
    if (![value isKindOfClass:[NSNumber class]]) {
        return NO;
    }
    NSNumber *number = (NSNumber *)value;
    if (CFNumberIsFloatType((CFNumberRef)number)) {
        return NO;
    }
    if (outNumber) {
        *outNumber = number;
    }
    return YES;
}

static BOOL LCUpdaterRecordIsHexSHA256(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length != CC_SHA256_DIGEST_LENGTH * 2) {
        return NO;
    }
    NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:
        @"0123456789abcdefABCDEF"];
    return [text rangeOfCharacterFromSet:[hex invertedSet]].location == NSNotFound;
}

LCUpdaterArchiveRecord *LCUpdaterArchiveRecordFromDictionary(id value) {
    NSDictionary *dict = [value isKindOfClass:[NSDictionary class]] ? (NSDictionary *)value : nil;
    if (!dict) {
        return nil;
    }
    NSNumber *schema = nil;
    if (!LCUpdaterRecordStrictInteger(dict, LCUpdaterArchiveIndexSchemaKey, YES, &schema) ||
        !schema || schema.integerValue != LCUpdaterArchiveProvenanceSchemaVersion) {
        return nil;
    }
    LCUpdaterArchiveRecord *record = [[LCUpdaterArchiveRecord alloc] init];
    record.schemaVersion = schema.integerValue;
    record.file = LCUpdaterRecordString(dict, @"file") ?: @"";
    record.appName = LCUpdaterRecordString(dict, @"appName") ?: @"";
    record.bundleIdentifier = LCUpdaterTrimmedBundleID(
        LCUpdaterRecordString(dict, @"bundleIdentifier"));
    record.version = LCUpdaterRecordString(dict, @"version") ?: @"";
    record.canonicalSourceURL = LCUpdaterRecordString(dict, @"canonicalSourceURL") ?: @"";
    record.canonicalDownloadURL = LCUpdaterRecordString(dict, @"canonicalDownloadURL") ?: @"";
    record.downloadScheme = LCUpdaterRecordString(dict, @"downloadScheme") ?: @"";
    // Declared facts are advisory: an old record written before commit-time
    // normalization may carry size 0 / a float / an invalid digest. Drop
    // only that fact; identity and actual facts still decide reuse.
    record.declaredSize = LCUpdaterNormalizedDeclaredSize(dict[@"declaredSize"]);
    record.declaredSHA256 = LCUpdaterNormalizedDeclaredSHA256(dict[@"declaredSHA256"]);
    NSNumber *actualSize = nil;
    if (!LCUpdaterRecordStrictInteger(dict, @"actualSize", YES, &actualSize)) {
        return nil;
    }
    record.actualSize = actualSize;
    record.actualSHA256 = LCUpdaterRecordString(dict, @"actualSHA256");
    // Optional alias metadata: malformed values drop
    // individually, never invalidate the record.
    record.sourceKey = LCUpdaterNormalizedPersistedSourceKey(
        LCUpdaterRecordString(dict, @"sourceKey"));
    if (record.sourceKey.length >
        LCUpdaterArchiveIndexMaxSourceKeyLength) {
        record.sourceKey = nil;
    }
    NSString *declaredVersion =
        LCUpdaterRecordString(dict, @"declaredVersion");
    record.declaredVersion =
        declaredVersion.length > 0 &&
            declaredVersion.length <= LCUpdaterArchiveIndexMaxDeclaredFieldLength
        ? declaredVersion : nil;
    NSString *declaredBuild =
        LCUpdaterRecordString(dict, @"declaredBuild");
    record.declaredBuild =
        declaredBuild.length > 0 && declaredBuild.length <= LCUpdaterArchiveIndexMaxDeclaredFieldLength
        ? declaredBuild : nil;
    record.assetKey =
        LCUpdaterCanonicalArchiveURLStringFromPersistedString(
            LCUpdaterRecordString(dict, @"assetKey"));
    if (record.assetKey.length > LCUpdaterArchiveIndexMaxURLLength) {
        record.assetKey = nil;
    }
    record.actualBundleIdentifier = LCUpdaterTrimmedBundleID(
        LCUpdaterRecordString(dict, @"actualBundleIdentifier"));
    if (record.actualBundleIdentifier.length > LCUpdaterArchiveIndexMaxBundleIDLength) {
        record.actualBundleIdentifier = nil;
    }
    NSString *actualVersion =
        LCUpdaterRecordString(dict, @"actualVersion");
    record.actualVersion =
        actualVersion.length > 0 &&
            actualVersion.length <= LCUpdaterArchiveIndexMaxDeclaredFieldLength
        ? actualVersion : nil;
    NSString *actualBuild =
        LCUpdaterRecordString(dict, @"actualBuild");
    record.actualBuild =
        actualBuild.length > 0 &&
            actualBuild.length <= LCUpdaterArchiveIndexMaxDeclaredFieldLength
        ? actualBuild : nil;
    if (record.file.length == 0 || record.appName.length == 0 || record.version.length == 0 ||
        record.canonicalSourceURL.length == 0 || record.canonicalDownloadURL.length == 0 ||
        record.downloadScheme.length == 0 || !record.actualSize ||
        record.actualSize.longLongValue <= 0 ||
        !LCUpdaterRecordIsHexSHA256(record.actualSHA256)) {
        return nil;
    }
    return record;
}

LCUpdaterArchiveProvenanceMatch
LCUpdaterCompareArchiveRecord(id rawRecord,
                              LCUpdaterArchiveIdentity *expectedIdentity,
                              NSString *expectedSlot) {
    if (!expectedIdentity.isValid || expectedSlot.length == 0) {
        return LCUpdaterArchiveProvenanceMatchMalformed;
    }
    NSDictionary *dict = [rawRecord isKindOfClass:[NSDictionary class]] ? (NSDictionary *)rawRecord : nil;
    if (!dict) {
        return LCUpdaterArchiveProvenanceMatchMalformed;
    }
    id schemaValue = dict[LCUpdaterArchiveIndexSchemaKey];
    if (!schemaValue) {
        return LCUpdaterArchiveProvenanceMatchLegacy;
    }
    NSNumber *schema = nil;
    if (!LCUpdaterRecordStrictInteger(dict, LCUpdaterArchiveIndexSchemaKey, YES, &schema) ||
        !schema) {
        return LCUpdaterArchiveProvenanceMatchMalformed;
    }
    if (schema.integerValue != LCUpdaterArchiveProvenanceSchemaVersion) {
        return LCUpdaterArchiveProvenanceMatchUnknownSchema;
    }
    LCUpdaterArchiveRecord *record = LCUpdaterArchiveRecordFromDictionary(dict);
    if (!record) {
        return LCUpdaterArchiveProvenanceMatchMalformed;
    }
    // Local import: the record's appName/version are the
    // first pick's file-name placeholders and its canonical
    // URLs may carry the legacy /<file name> tail. Neither
    // may reject a renamed re-import of the same bytes —
    // content identity (normalized canonical pair) decides.
    BOOL localImport = LCUpdaterIsLocalImportCanonicalPair(
        expectedIdentity.canonicalSourceURL,
        expectedIdentity.canonicalDownloadURL);
    if (!localImport &&
        (![record.appName isEqualToString:expectedIdentity.appName] ||
         ![record.version isEqualToString:expectedIdentity.version] ||
         ![(record.bundleIdentifier ?: @"") isEqualToString:(expectedIdentity.bundleIdentifier ?: @"")])) {
        return LCUpdaterArchiveProvenanceMatchTupleMismatch;
    }
    NSString *recordSource = localImport
        ? LCUpdaterLocalImportCanonicalKey(record.canonicalSourceURL)
        : record.canonicalSourceURL;
    NSString *recordDownload = localImport
        ? LCUpdaterLocalImportCanonicalKey(record.canonicalDownloadURL)
        : record.canonicalDownloadURL;
    if (![recordSource isEqualToString:expectedIdentity.canonicalSourceURL] ||
        ![recordDownload isEqualToString:expectedIdentity.canonicalDownloadURL] ||
        ![record.downloadScheme isEqualToString:expectedIdentity.downloadScheme]) {
        return LCUpdaterArchiveProvenanceMatchOriginMismatch;
    }
    // Case/NFC-insensitive slot spelling is the same file
    // on the archive volume; tuple/origin above already
    // matched exactly, so a spelling variant cannot alias
    // another slot (route-A part2 M2).
    if (![record.file.precomposedStringWithCanonicalMapping
              .lowercaseString
            isEqualToString:expectedSlot
                .precomposedStringWithCanonicalMapping
                .lowercaseString]) {
        return LCUpdaterArchiveProvenanceMatchSlotMismatch;
    }
    return LCUpdaterArchiveProvenanceMatchExact;
}

NSString *LCUpdaterArchiveSlotFileName(LCUpdaterArchiveIdentity *identity) {
    return identity.isValid ? [identity slotFileName] : nil;
}
