// LCAppUpdater — installed release-tag alias policy (issue #32).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import "LCUpdaterReleaseAliasPolicy.h"
#import "LCUpdaterVersionOrder.h"
#import <CommonCrypto/CommonDigest.h>

/// Identity marker without plaintext: query/userinfo may
/// carry credentials and keys persist to defaults.
static NSString *LCUpdaterAliasHashMarker(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return [@"sha256:" stringByAppendingString:hex];
}

/// Already-hashed marker ("sha256:<64 hex>") normalized, or
/// nil. Stored alias/tombstone key fields are re-cleaned on
/// every lookup, so a marker must ride through untouched —
/// hashing it again broke matching for every query/userinfo
/// source (and deleted its own alias on declared-match).
static NSString *LCUpdaterAliasExistingHashMarker(NSString *value) {
    if (![value hasPrefix:@"sha256:"] ||
        value.length != @"sha256:".length + 64) {
        return nil;
    }
    NSString *hex = [value substringFromIndex:@"sha256:".length];
    NSCharacterSet *nonHex = [[NSCharacterSet
        characterSetWithCharactersInString:
            @"0123456789abcdefABCDEF"] invertedSet];
    if ([hex rangeOfCharacterFromSet:nonHex].location !=
        NSNotFound) {
        return nil;
    }
    return [@"sha256:" stringByAppendingString:hex.lowercaseString];
}

static const NSTimeInterval LCUpdaterReleaseAliasLifetime =
    100 * 365.25 * 24 * 60 * 60; // effectively permanent: expiry reintroduced #32

/// Split a trailing " (build)" suffix with the same rules as
/// LCUpdaterSplitArchiveVersion: only a final parenthesised
/// group with no nested parens/space inside is a build; anything
/// else (e.g. "1.2.7 (beta build)") is part of the version as
/// written and is never stripped away.
static void LCUpdaterAliasSplitVersion(NSString *version,
                                       NSString **outClean,
                                       NSString **outBuild) {
    if (outClean) *outClean = nil;
    if (outBuild) *outBuild = nil;
    if (![version isKindOfClass:[NSString class]]) return;
    NSString *trimmed = [version stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *clean = trimmed;
    NSString *build = nil;
    if ([trimmed hasSuffix:@")"]) {
        NSRange open = [trimmed rangeOfString:@" ("
                                      options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location > 0) {
            NSString *inner = [trimmed substringWithRange:
                NSMakeRange(open.location + 2,
                            trimmed.length - open.location - 3)];
            NSString *innerTrimmed = [inner
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
            if (innerTrimmed.length &&
                [innerTrimmed rangeOfCharacterFromSet:
                    [NSCharacterSet characterSetWithCharactersInString:
                        @"() \t"]].location == NSNotFound) {
                clean = [trimmed substringToIndex:open.location];
                build = innerTrimmed;
            }
        }
    }
    if (outClean) *outClean = clean.length ? clean : nil;
    if (outBuild) *outBuild = build;
}
/// Pre-canonical spelling (trim / strip v / lowercase only).
/// Kept ONLY to compute the legacy key for records stored
/// before alias identity canonicalized, so they still match
/// and are superseded on re-record.
static NSString *LCUpdaterAliasLegacyCleanVersion(NSString *version) {
    NSString *trimmed = nil;
    LCUpdaterAliasSplitVersion(version, &trimmed, NULL);
    if (!trimmed.length) return nil;
    if (trimmed.length > 1 &&
        ([trimmed hasPrefix:@"v"] || [trimmed hasPrefix:@"V"])) {
        unichar next = [trimmed characterAtIndex:1];
        if (next >= '0' && next <= '9') trimmed = [trimmed substringFromIndex:1];
    }
    return trimmed.length ? trimmed.lowercaseString : nil;
}
/// Canonical version identity, shared with ordering/dedupe:
/// "1.2" == "1.2.0" == "v01.02", suffix separator respellings
/// collapse. Exact-spelling matching lost the alias (and
/// re-reported the update) when a source respelled its tag.
static NSString *LCUpdaterAliasCleanVersion(NSString *version) {
    NSString *trimmed = nil;
    LCUpdaterAliasSplitVersion(version, &trimmed, NULL);
    if (!trimmed.length) return nil;
    NSString *canonical =
        LCUpdaterVersionCanonicalComponent(trimmed, NO);
    return canonical.length ? canonical : nil;
}
static NSString *LCUpdaterAliasCleanField(NSString *value);
/// Canonical build identity ("007" == "7", "Beta01" ==
/// "beta1"); nil for an unknown/blank build.
static NSString *LCUpdaterAliasCleanBuild(NSString *build) {
    NSString *trimmed = LCUpdaterAliasCleanField(build);
    if (!trimmed.length) return nil;
    NSString *canonical =
        LCUpdaterVersionCanonicalComponent(trimmed, YES);
    return canonical.length ? canonical : nil;
}
static NSString *LCUpdaterAliasCleanField(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}
/// Declared version/build normalized as one identity: a
/// declared "1.2.7 (7)" with no separate build is version 1.2.7
/// build 7, exactly like the record path that split the archive
/// version — so recording and querying agree in both directions
/// instead of the suffix being stripped and the build lost. An
/// explicit declared build wins over the suffix.
static void LCUpdaterAliasDeclaredIdentity(NSString *declaredVersion,
                                           NSString *declaredBuild,
                                           NSString **outDeclared,
                                           NSString **outBuild) {
    NSString *suffixBuild = nil;
    LCUpdaterAliasSplitVersion(declaredVersion, NULL, &suffixBuild);
    if (outDeclared) {
        *outDeclared = LCUpdaterAliasCleanVersion(declaredVersion);
    }
    if (outBuild) {
        *outBuild = LCUpdaterAliasCleanBuild(declaredBuild) ?:
            LCUpdaterAliasCleanBuild(suffixBuild);
    }
}
/// Legacy-spelling declared identity for the legacy key.
static void LCUpdaterAliasLegacyDeclaredIdentity(
    NSString *declaredVersion, NSString *declaredBuild,
    NSString **outDeclared, NSString **outBuild) {
    NSString *suffixBuild = nil;
    LCUpdaterAliasSplitVersion(declaredVersion, NULL, &suffixBuild);
    if (outDeclared) {
        *outDeclared =
            LCUpdaterAliasLegacyCleanVersion(declaredVersion);
    }
    if (outBuild) {
        *outBuild = LCUpdaterAliasCleanField(declaredBuild) ?:
            suffixBuild;
    }
}

static NSString *LCUpdaterAliasPercentNormalize(NSString *text,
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
/// Pre-normalization spelling, kept only to find records and
/// tombstones written before source-key spelling
/// normalization existed.
static NSString *LCUpdaterAliasCleanSourceKeyLegacy(
    NSString *sourceKey) {
    NSString *trimmed = LCUpdaterAliasCleanField(sourceKey);
    if (!trimmed.length) return nil;
    if ([trimmed.lowercaseString hasPrefix:@"gh:"]) {
        trimmed = trimmed.lowercaseString;
    }
    while ([trimmed hasSuffix:@"/"] && trimmed.length > 1) {
        trimmed = [trimmed substringToIndex:trimmed.length - 1];
    }
    return trimmed.length ? trimmed : nil;
}
/// Normalized query mirroring LCUpdaterCanonicalJSONSourceKey:
/// items percent-normalized, sorted only when every key is
/// unique (repeated-key order can be significant). Without
/// this, ?b=2&a=1 and ?a=1&b=2 keyed alike for source dedupe
/// but differently here, so the alias stopped matching after
/// duplicate sources merged into the surviving spelling.
static NSString *LCUpdaterAliasNormalizedQuery(NSString *query) {
    if (!query.length) {
        return nil;
    }
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    BOOL repeatedKey = NO;
    for (NSString *item in [query componentsSeparatedByString:@"&"]) {
        if (!item.length) {
            continue;
        }
        NSString *normalized =
            LCUpdaterAliasPercentNormalize(item, NO);
        NSString *key = [normalized componentsSeparatedByString:@"="]
            .firstObject ?: @"";
        if ([keys containsObject:key]) {
            repeatedKey = YES;
        }
        [keys addObject:key];
        [items addObject:normalized];
    }
    if (!items.count) {
        return nil;
    }
    if (!repeatedKey) {
        [items sortUsingSelector:@selector(compare:)];
    }
    return [items componentsJoinedByString:@"&"];
}

/// "?q=sha256:<hex>" suffix for a raw query, or @"" when the
/// query carries nothing. An already-marker query keeps its
/// marker (idempotent re-clean of a stored key field).
static NSString *LCUpdaterAliasQuerySuffix(NSString *query) {
    NSString *normalized = LCUpdaterAliasNormalizedQuery(query);
    if (!normalized.length) {
        return @"";
    }
    if ([normalized hasPrefix:@"q="]) {
        NSString *existing = LCUpdaterAliasExistingHashMarker(
            [normalized substringFromIndex:2]);
        if (existing) {
            return [@"?q=" stringByAppendingString:existing];
        }
    }
    return [@"?q=" stringByAppendingString:
        LCUpdaterAliasHashMarker(normalized)];
}

/// JSON source-key spelling normalization, mirroring the
/// equivalence source-list dedupe already applies
/// (LCUpdaterCanonicalJSONSourceKey): http/https, www,
/// proxy-prefixed and GitHub-raw/jsDelivr spellings of one
/// source must key alike, or an alias recorded under the
/// spelling the user installed from stops matching after
/// duplicate sources merge into the surviving spelling.
/// Query/userinfo identity markers from canonicalization
/// ride through untouched; a non-default port keeps its
/// original scheme (a distinct endpoint, not a spelling).
static NSString *LCUpdaterAliasCleanSourceKeyDepth(
    NSString *sourceKey, NSUInteger depth) {
    NSString *trimmed = LCUpdaterAliasCleanField(sourceKey);
    if (!trimmed.length) return nil;
    if ([trimmed.lowercaseString hasPrefix:@"gh:"]) {
        NSString *key = trimmed.lowercaseString;
        while ([key hasSuffix:@"/"] && key.length > 3) {
            key = [key substringToIndex:key.length - 1];
        }
        return key.length > 3 ? key : nil;
    }
    NSRange schemeSep = [trimmed rangeOfString:@"://"];
    if (schemeSep.location == NSNotFound) {
        return LCUpdaterAliasCleanSourceKeyLegacy(trimmed);
    }
    NSString *scheme =
        [trimmed substringToIndex:schemeSep.location]
            .lowercaseString;
    if (![scheme isEqualToString:@"http"] &&
        ![scheme isEqualToString:@"https"]) {
        return LCUpdaterAliasCleanSourceKeyLegacy(trimmed);
    }
    // Fragment is never identity (canonical key drops it);
    // keeping it split one source into per-fragment aliases
    // and could carry a credential into the persisted key.
    NSRange fragment = [trimmed rangeOfString:@"#"];
    if (fragment.location != NSNotFound &&
        fragment.location > NSMaxRange(schemeSep)) {
        trimmed = [trimmed substringToIndex:fragment.location];
    }
    NSString *rest =
        [trimmed substringFromIndex:NSMaxRange(schemeSep)];
    NSRange authorityEnd = [rest rangeOfCharacterFromSet:
        [NSCharacterSet characterSetWithCharactersInString:@"/?"]];
    NSString *authority = authorityEnd.location == NSNotFound
        ? rest : [rest substringToIndex:authorityEnd.location];
    NSString *pathAndQuery = authorityEnd.location == NSNotFound
        ? @"" : [rest substringFromIndex:authorityEnd.location];
    NSRange queryMark = [pathAndQuery rangeOfString:@"?"];
    NSString *path = queryMark.location == NSNotFound
        ? pathAndQuery
        : [pathAndQuery substringToIndex:queryMark.location];
    NSString *query = queryMark.location == NSNotFound
        ? nil
        : [pathAndQuery substringFromIndex:queryMark.location + 1];
    NSString *userinfo = nil;
    NSString *hostPort = authority;
    NSRange at = [authority rangeOfString:@"@"
                                  options:NSBackwardsSearch];
    if (at.location != NSNotFound) {
        userinfo = [authority substringToIndex:at.location];
        hostPort = [authority substringFromIndex:at.location + 1];
    }
    NSString *host = hostPort;
    NSString *port = nil;
    if ([hostPort hasPrefix:@"["]) {
        NSRange close = [hostPort rangeOfString:@"]"];
        if (close.location == NSNotFound) {
            return LCUpdaterAliasCleanSourceKeyLegacy(trimmed);
        }
        host = [hostPort substringToIndex:close.location + 1];
        if (NSMaxRange(close) + 1 < hostPort.length) {
            if ([hostPort characterAtIndex:NSMaxRange(close)] !=
                ':') {
                return LCUpdaterAliasCleanSourceKeyLegacy(trimmed);
            }
            port = [hostPort
                substringFromIndex:NSMaxRange(close) + 1];
        }
    } else {
        NSRange colon = [hostPort rangeOfString:@":"
                                        options:NSBackwardsSearch];
        if (colon.location != NSNotFound) {
            host = [hostPort substringToIndex:colon.location];
            port = [hostPort substringFromIndex:colon.location + 1];
        }
    }
    host = host.lowercaseString;
    while (host.length > 1 && [host hasSuffix:@"."] &&
           ![host hasSuffix:@"]"]) {
        host = [host substringToIndex:host.length - 1];
    }
    if (!host.length) {
        return LCUpdaterAliasCleanSourceKeyLegacy(trimmed);
    }
    // www. drops before raw/jsDelivr detection, mirroring
    // canonical dedupe (www.cdn.jsdelivr.net/gh/… is the
    // same raw file, not a distinct generic host).
    if ([host hasPrefix:@"www."]) {
        host = [host substringFromIndex:4];
    }
    BOOL defaultPort = !port.length ||
        ([scheme isEqualToString:@"http"] &&
         [port isEqualToString:@"80"]) ||
        ([scheme isEqualToString:@"https"] &&
         [port isEqualToString:@"443"]);
    // Proxy-prefixed spelling: the embedded URL is the
    // source, the proxy is transport — only when the outer
    // URL carries nothing of its own.
    NSString *embedded = [path hasPrefix:@"/"]
        ? [path substringFromIndex:1] : path;
    NSString *embeddedLower = embedded.lowercaseString;
    if (([embeddedLower hasPrefix:@"http://"] ||
         [embeddedLower hasPrefix:@"https://"]) &&
        !query.length && !userinfo.length && defaultPort) {
        return depth < 4
            ? LCUpdaterAliasCleanSourceKeyDepth(embedded, depth + 1)
            : LCUpdaterAliasCleanSourceKeyLegacy(trimmed);
    }
    // GitHub-raw spellings -> raw.githubusercontent.com form.
    NSMutableArray<NSString *> *segments = [NSMutableArray array];
    for (NSString *raw in [path componentsSeparatedByString:@"/"]) {
        NSString *segment =
            LCUpdaterAliasPercentNormalize(raw, YES);
        if (([segment isEqualToString:@"."] ||
             [segment isEqualToString:@".."]) &&
            ![raw isEqualToString:segment]) {
            segment = [segment
                stringByReplacingOccurrencesOfString:@"."
                                          withString:@"%2E"];
        }
        if (!segment.length || [segment isEqualToString:@"."]) {
            continue;
        }
        if ([segment isEqualToString:@".."]) {
            if (segments.count) [segments removeLastObject];
            continue;
        }
        [segments addObject:segment];
    }
    NSString *rawOwner = nil;
    NSString *rawRepo = nil;
    NSArray<NSString *> *rawRest = nil;
    if ([host isEqualToString:@"raw.githubusercontent.com"] &&
        segments.count >= 4) {
        rawOwner = segments[0];
        rawRepo = segments[1];
        rawRest = [segments subarrayWithRange:
            NSMakeRange(2, segments.count - 2)];
    } else if (([host isEqualToString:@"github.com"] ||
                [host isEqualToString:@"www.github.com"]) &&
               segments.count >= 5 &&
               [segments[2] isEqualToString:@"raw"]) {
        rawOwner = segments[0];
        rawRepo = segments[1];
        rawRest = [segments subarrayWithRange:
            NSMakeRange(3, segments.count - 3)];
    } else if (([host isEqualToString:@"cdn.jsdelivr.net"] ||
                [host isEqualToString:@"fastly.jsdelivr.net"] ||
                [host isEqualToString:@"gcore.jsdelivr.net"] ||
                [host isEqualToString:@"testingcf.jsdelivr.net"]) &&
               segments.count >= 4 &&
               [segments[0] isEqualToString:@"gh"]) {
        NSArray<NSString *> *repoRef =
            [segments[2] componentsSeparatedByString:@"@"];
        if (repoRef.count == 2 && repoRef[0].length &&
            repoRef[1].length) {
            rawOwner = segments[1];
            rawRepo = repoRef[0];
            NSMutableArray<NSString *> *tail =
                [NSMutableArray arrayWithObject:repoRef[1]];
            [tail addObjectsFromArray:[segments subarrayWithRange:
                NSMakeRange(3, segments.count - 3)]];
            rawRest = tail;
        }
    }
    if (rawOwner.length && rawRepo.length && rawRest.count >= 2 &&
        !userinfo.length && defaultPort) {
        if ([rawRepo.lowercaseString hasSuffix:@".git"]) {
            rawRepo = [rawRepo substringToIndex:rawRepo.length - 4];
        }
        if (rawRest.count >= 4 &&
            [rawRest[0] isEqualToString:@"refs"] &&
            [rawRest[1] isEqualToString:@"heads"]) {
            rawRest = [rawRest subarrayWithRange:
                NSMakeRange(2, rawRest.count - 2)];
        }
        NSMutableString *key = [NSMutableString stringWithFormat:
            @"https://raw.githubusercontent.com/%@/%@/%@",
            rawOwner.lowercaseString, rawRepo.lowercaseString,
            [rawRest componentsJoinedByString:@"/"]];
        [key appendString:LCUpdaterAliasQuerySuffix(query)];
        return key;
    }
    // Bare github.com/owner/repo: case-insensitive like
    // canonical dedupe.
    if ([host isEqualToString:@"github.com"] &&
        segments.count == 2) {
        segments = [@[segments[0].lowercaseString,
                      segments[1].lowercaseString] mutableCopy];
    }
    NSMutableString *key = [NSMutableString stringWithFormat:
        @"%@://", defaultPort ? @"https" : scheme];
    if (userinfo.length) {
        NSString *normalizedUserinfo =
            LCUpdaterAliasPercentNormalize(userinfo, NO);
        [key appendFormat:@"%@@",
            LCUpdaterAliasExistingHashMarker(normalizedUserinfo) ?:
                LCUpdaterAliasHashMarker(normalizedUserinfo)];
    }
    [key appendString:host];
    if (!defaultPort && port.length) {
        [key appendFormat:@":%@", port];
    }
    if (segments.count) {
        [key appendFormat:@"/%@",
            [segments componentsJoinedByString:@"/"]];
    }
    [key appendString:LCUpdaterAliasQuerySuffix(query)];
    return key;
}
static NSString *LCUpdaterAliasCleanSourceKey(NSString *sourceKey) {
    return LCUpdaterAliasCleanSourceKeyDepth(sourceKey, 0);
}
NSString *LCUpdaterReleaseAliasNormalizedSourceKey(
    NSString *sourceKey) {
    return LCUpdaterAliasCleanSourceKey(sourceKey);
}
static NSString *LCUpdaterReleaseAliasKeyWithSource(
    NSString *installedBundleIdentifier,
    NSString *source,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    BOOL normalizeAsset) {
    NSString *bundle = LCUpdaterAliasCleanField(installedBundleIdentifier);
    NSString *declared = nil;
    NSString *declaredBuildNormalized = nil;
    // normalizeAsset doubles as the canonical-identity flag:
    // the legacy key (NO) keeps the pre-canonical declared
    // version/build spelling its stored records were keyed by.
    if (normalizeAsset) {
        LCUpdaterAliasDeclaredIdentity(declaredVersion, declaredBuild,
                                       &declared,
                                       &declaredBuildNormalized);
    } else {
        LCUpdaterAliasLegacyDeclaredIdentity(
            declaredVersion, declaredBuild, &declared,
            &declaredBuildNormalized);
    }
    // Asset identity is required: without it two variants of one
    // release (same tag, different assets) would suppress each
    // other, and a legacy record keyed without it must never
    // match (fail closed).
    // Asset URL spelling (proxy/http/www/percent/raw-mirror)
    // must key alike, or a spelling change breaks the alias.
    NSString *asset = normalizeAsset
        ? LCUpdaterAliasCleanSourceKey(assetKey)
        : LCUpdaterAliasCleanField(assetKey);
    if (!bundle.length || !source.length || !declared.length ||
        !asset.length) return nil;
    NSString *build = declaredBuildNormalized ?: @"";
    // Length-prefixed fields: no separator collision between parts.
    return [NSString stringWithFormat:
        @"%lu:%@|%lu:%@|%lu:%@|%lu:%@|%lu:%@",
        (unsigned long)bundle.lowercaseString.length,
        bundle.lowercaseString,
        (unsigned long)source.length, source,
        (unsigned long)declared.length, declared,
        (unsigned long)build.length, build,
        (unsigned long)asset.length, asset];
}

NSString *LCUpdaterReleaseAliasKey(NSString *installedBundleIdentifier,
                                   NSString *sourceKey,
                                   NSString *declaredVersion,
                                   NSString *declaredBuild,
                                   NSString *assetKey) {
    return LCUpdaterReleaseAliasKeyWithSource(
        installedBundleIdentifier,
        LCUpdaterAliasCleanSourceKey(sourceKey),
        declaredVersion, declaredBuild, assetKey, YES);
}
static NSString *LCUpdaterReleaseAliasLegacyKey(
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey) {
    return LCUpdaterReleaseAliasKeyWithSource(
        installedBundleIdentifier,
        LCUpdaterAliasCleanSourceKeyLegacy(sourceKey),
        declaredVersion, declaredBuild, assetKey, NO);
}
static BOOL LCUpdaterAliasRecordExpired(id record, NSTimeInterval now) {
    if (![record isKindOfClass:[NSDictionary class]]) return YES;
    id expires = ((NSDictionary *)record)[@"expiresAt"];
    if (![expires isKindOfClass:[NSNumber class]]) return YES;
    NSTimeInterval expiry = [(NSNumber *)expires doubleValue];
    if (!(expiry > 0)) return YES;
    // Future-dated record (clock skew / restored backup): its
    // start (expiresAt - lifetime) clamps to now, so the
    // effective expiry is at most now + lifetime. The record
    // is not judged expired outright for being future-dated.
    NSTimeInterval start = MIN(expiry - LCUpdaterReleaseAliasLifetime,
                               now);
    return now >= start + LCUpdaterReleaseAliasLifetime;
}

/// A future recordedAt clamps to now for ranking: unclamped it
/// outranked every real alias and auto binding until the
/// clock caught up with it.
static NSTimeInterval LCUpdaterAliasClampedRecordedAt(
    id record, NSTimeInterval now) {
    id recordedAt = [record isKindOfClass:[NSDictionary class]]
        ? ((NSDictionary *)record)[@"recordedAt"] : nil;
    NSTimeInterval at =
        [recordedAt isKindOfClass:[NSNumber class]]
            ? [(NSNumber *)recordedAt doubleValue] : 0;
    return at > 0 ? MIN(at, now) : at;
}
/// Evict oldest records down to `cap` in ONE sort (the old
/// rescan-per-eviction loop was O(n^2) on a restored store
/// far over cap). `protectedKey` (the record just written)
/// is never evicted. Timestamps: alias records carry
/// recordedAt, tombstones are bare numbers; anything else
/// counts as oldest. Key order breaks ties deterministically.
static void LCUpdaterAliasEvictOldestToCap(
    NSMutableDictionary *result, NSUInteger cap,
    NSString *protectedKey) {
    if (result.count <= cap) {
        return;
    }
    NSMutableArray<NSString *> *candidates =
        [NSMutableArray array];
    for (id key in result.allKeys) {
        if ([key isKindOfClass:[NSString class]] &&
            ![key isEqualToString:protectedKey ?: @""]) {
            [candidates addObject:key];
        }
    }
    [candidates sortUsingComparator:
        ^NSComparisonResult(NSString *a, NSString *b) {
            id valueA = result[a];
            id valueB = result[b];
            id atA = [valueA isKindOfClass:[NSDictionary class]]
                ? ((NSDictionary *)valueA)[@"recordedAt"]
                : valueA;
            id atB = [valueB isKindOfClass:[NSDictionary class]]
                ? ((NSDictionary *)valueB)[@"recordedAt"]
                : valueB;
            NSTimeInterval timeA =
                [atA isKindOfClass:[NSNumber class]]
                    ? [(NSNumber *)atA doubleValue] : 0;
            NSTimeInterval timeB =
                [atB isKindOfClass:[NSNumber class]]
                    ? [(NSNumber *)atB doubleValue] : 0;
            if (timeA != timeB) {
                return timeA < timeB ? NSOrderedAscending
                                     : NSOrderedDescending;
            }
            return [a compare:b];
        }];
    NSUInteger excess = result.count - cap;
    for (NSUInteger i = 0;
         i < excess && i < candidates.count; i++) {
        [result removeObjectForKey:candidates[i]];
    }
}
static NSArray<NSString *> *LCUpdaterAliasKeyFields(NSString *key);
NSDictionary *LCUpdaterReleaseAliasDictionaryRecording(
    NSDictionary *aliases,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSString *actualVersion,
    NSString *actualBuild,
    NSTimeInterval now) {
    NSString *key = LCUpdaterReleaseAliasKey(
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey);
    NSString *actual = LCUpdaterAliasCleanVersion(actualVersion);
    NSString *declared = nil;
    NSString *declaredBuildNormalized = nil;
    LCUpdaterAliasDeclaredIdentity(declaredVersion, declaredBuild,
                                   &declared,
                                   &declaredBuildNormalized);
    if (!key.length || !actual.length || !declared.length) {
        return aliases ?: @{};
    }
    NSMutableDictionary *result = [aliases isKindOfClass:[NSDictionary class]]
        ? [aliases mutableCopy] : [NSMutableDictionary dictionary];
    NSString *declaredBuildClean = declaredBuildNormalized;
    NSString *actualBuildClean = LCUpdaterAliasCleanBuild(actualBuild);
    NSString *legacyKey = LCUpdaterReleaseAliasLegacyKey(
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey);
    // Build knowledge carried by a record the spelling sweep
    // below removes (see preservedBuild further down).
    NSString *sweptPreservedBuild = nil;
    // Sweep expired/legacy records on every write.
    for (NSString *existing in result.allKeys) {
        if (LCUpdaterAliasRecordExpired(result[existing], now)) {
            [result removeObjectForKey:existing];
        }
    }
    // Supersede any older spelling of this same identity
    // (pre-canonical key, respelled tag/build/asset): left
    // behind, it would resurrect suppression after the
    // canonical record is cleared by a declared match.
    {
        NSString *bundleLower =
            LCUpdaterAliasCleanField(installedBundleIdentifier)
                .lowercaseString;
        NSString *sourceNorm =
            LCUpdaterAliasCleanSourceKey(sourceKey);
        NSString *assetNorm =
            LCUpdaterAliasCleanSourceKey(assetKey);
        for (NSString *existing in result.allKeys) {
            if ([existing isEqualToString:key]) {
                continue;
            }
            NSArray<NSString *> *fields =
                LCUpdaterAliasKeyFields(existing);
            if (fields.count != 5 ||
                ![fields[0] isEqualToString:bundleLower] ||
                ![LCUpdaterAliasCleanSourceKey(fields[1])
                    isEqualToString:sourceNorm] ||
                ![LCUpdaterAliasCleanSourceKey(fields[4])
                    isEqualToString:assetNorm] ||
                ![LCUpdaterAliasCleanVersion(fields[2])
                    isEqualToString:declared]) {
                continue;
            }
            NSString *fieldBuild =
                LCUpdaterAliasCleanBuild(fields[3]);
            // Sweep when builds agree OR either side is
            // unknown: an unknown-build older record left
            // behind resurrects suppression for unknown-
            // build queries after the canonical record is
            // cleared (and vice versa). Only two different
            // KNOWN builds are distinct releases that must
            // both survive. Losing a known-build record to
            // a newer unknown-build recording fails open
            // (update shown), never hides one.
            if (fieldBuild.length &&
                declaredBuildNormalized.length &&
                ![fieldBuild isEqualToString:
                    declaredBuildNormalized]) {
                continue;
            }
            if (!actualBuildClean.length &&
                !sweptPreservedBuild.length) {
                id swept = result[existing];
                if ([swept isKindOfClass:[NSDictionary class]] &&
                    [LCUpdaterAliasCleanVersion(
                        ((NSDictionary *)swept)[@"actualVersion"])
                        isEqualToString:actual]) {
                    sweptPreservedBuild = LCUpdaterAliasCleanBuild(
                        ((NSDictionary *)swept)[@"actualBuild"]);
                }
            }
            [result removeObjectForKey:existing];
        }
    }
    if ([actual isEqualToString:declared] &&
        (!declaredBuildClean.length ||
         [declaredBuildClean isEqualToString:actualBuildClean])) {
        // The source now ships what it declares: any stale alias
        // for this exact key must not hide a real update. This
        // proven install is also the freshest origin, so it
        // supersedes older fork aliases for this bundle from
        // other sources — otherwise reverse attribution keeps
        // claiming the fork after switching to the official
        // declared-match source (no new alias records here).
        [result removeObjectForKey:key];
        if (legacyKey.length) {
            [result removeObjectForKey:legacyKey];
        }
        NSString *bundleLower =
            LCUpdaterAliasCleanField(installedBundleIdentifier)
                .lowercaseString;
        NSString *sourceNorm =
            LCUpdaterAliasCleanSourceKey(sourceKey);
        for (NSString *existing in result.allKeys) {
            // Length-prefixed bundle|source|... fields.
            NSRange c1 = [existing rangeOfString:@":"];
            if (c1.location == NSNotFound) continue;
            NSInteger blen = [[existing substringToIndex:
                c1.location] integerValue];
            NSUInteger bstart = c1.location + 1;
            if (blen <= 0 || bstart + blen >= existing.length ||
                [existing characterAtIndex:bstart + blen] != '|') {
                continue;
            }
            NSString *fieldBundle = [existing substringWithRange:
                NSMakeRange(bstart, blen)];
            if (![fieldBundle isEqualToString:bundleLower]) {
                continue;
            }
            NSUInteger sstart = bstart + blen + 1;
            NSRange c2 = [existing rangeOfString:@":"
                options:0
                range:NSMakeRange(sstart,
                                  existing.length - sstart)];
            if (c2.location == NSNotFound) continue;
            NSInteger slen = [[existing substringWithRange:
                NSMakeRange(sstart, c2.location - sstart)]
                integerValue];
            NSUInteger vstart = c2.location + 1;
            if (slen <= 0 || vstart + slen > existing.length) {
                continue;
            }
            NSString *fieldSource = [existing substringWithRange:
                NSMakeRange(vstart, slen)];
            if (![LCUpdaterAliasCleanSourceKey(fieldSource)
                    isEqualToString:sourceNorm]) {
                [result removeObjectForKey:existing];
            }
        }
        return [result copy];
    }
    // A re-record whose actual build could not be read must
    // not downgrade a live record that already knows the
    // build for this same actual version: dropping it would
    // stop the alias matching the very install it was
    // recorded from (known build vs unknown-build record).
    // Expired records were swept above, so anything left in
    // `result` is live.
    NSString *preservedBuild = sweptPreservedBuild;
    if (!actualBuildClean.length) {
        for (NSString *existingKey in
             @[key, legacyKey ?: @""]) {
            id existing = result[existingKey];
            if (![existing isKindOfClass:[NSDictionary class]]) {
                continue;
            }
            NSString *existingVersion =
                LCUpdaterAliasCleanVersion(
                    ((NSDictionary *)existing)[@"actualVersion"]);
            NSString *existingBuild =
                LCUpdaterAliasCleanBuild(
                    ((NSDictionary *)existing)[@"actualBuild"]);
            if ([existingVersion isEqualToString:actual] &&
                existingBuild.length) {
                preservedBuild = existingBuild;
                break;
            }
        }
    }
    if (legacyKey.length && ![legacyKey isEqualToString:key]) {
        // Supersede the pre-normalization spelling's record.
        [result removeObjectForKey:legacyKey];
    }
    // A proven install overwrites any live record for this exact
    // asset and extends the expiry: a same-tag repack's new
    // actual version/build replaces the first one seen, so the
    // repack does not re-report as an update forever. (Callers
    // only record uniquely attributed proven installs.)
    NSMutableDictionary *record = [NSMutableDictionary dictionary];
    record[@"actualVersion"] = actual;
    NSString *recordBuild = actualBuildClean.length
        ? actualBuildClean : preservedBuild;
    if (recordBuild.length) {
        record[@"actualBuild"] = recordBuild;
    }
    record[@"recordedAt"] = @(now);
    record[@"expiresAt"] = @(now + LCUpdaterReleaseAliasLifetime);
    result[key] = [record copy];
    // Evict oldest other records, never the one just written.
    LCUpdaterAliasEvictOldestToCap(result, 200, key);
    return [result copy];
}
BOOL LCUpdaterReleaseAliasDictionaryMatches(
    NSDictionary *aliases,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSString *installedVersion,
    NSString *installedBuild,
    NSTimeInterval now) {
    NSString *key = LCUpdaterReleaseAliasKey(
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey);
    if (!key.length || ![aliases isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    id record = aliases[key];
    if (LCUpdaterAliasRecordExpired(record, now)) {
        NSString *legacyKey = LCUpdaterReleaseAliasLegacyKey(
            installedBundleIdentifier, sourceKey,
            declaredVersion, declaredBuild, assetKey);
        record = legacyKey.length ? aliases[legacyKey] : nil;
        if (LCUpdaterAliasRecordExpired(record, now)) return NO;
    }
    NSString *recorded = LCUpdaterAliasCleanVersion(
        ((NSDictionary *)record)[@"actualVersion"]);
    NSString *installed = LCUpdaterAliasCleanVersion(installedVersion);
    if (!recorded.length || !installed.length ||
        ![recorded isEqualToString:installed]) {
        return NO;
    }
    NSString *recordedBuild = LCUpdaterAliasCleanBuild(
        ((NSDictionary *)record)[@"actualBuild"]);
    NSString *build = LCUpdaterAliasCleanBuild(installedBuild);
    if (!recordedBuild.length) {
        // Recorded with the actual build unknown (no
        // actualBuild field — including every pre-existing
        // record written that way): it proves the installed
        // version only while the installed build is equally
        // unknown. A known installed build might be a
        // different build of the same version (rollback,
        // sideload, same-tag repack), and an unknown build on
        // one side proves nothing about the other — matching
        // any build here suppressed that update effectively
        // forever (100-year record life).
        return !build.length;
    }
    return build.length && [build isEqualToString:recordedBuild];
}
/// Parse a length-prefixed alias key back into its fields
/// (bundle, source, declared, declaredBuild, asset). Returns nil
/// for anything not exactly that shape (legacy keys fail closed).
static NSArray<NSString *> *LCUpdaterAliasKeyFieldsCount(
    NSString *key, NSUInteger fieldCount) {
    if (![key isKindOfClass:[NSString class]] || !key.length) {
        return nil;
    }
    NSMutableArray<NSString *> *fields = [NSMutableArray array];
    NSUInteger pos = 0;
    for (NSUInteger i = 0; i < fieldCount; i++) {
        NSRange colon = [key rangeOfString:@":"
                                   options:0
                                     range:NSMakeRange(pos,
                                         key.length - pos)];
        if (colon.location == NSNotFound) return nil;
        NSString *lengthText = [key substringWithRange:
            NSMakeRange(pos, colon.location - pos)];
        if (!lengthText.length) return nil;
        NSUInteger length = 0;
        for (NSUInteger j = 0; j < lengthText.length; j++) {
            unichar c = [lengthText characterAtIndex:j];
            if (c < '0' || c > '9') return nil;
            length = length * 10 + (c - '0');
            if (length > key.length) return nil;
        }
        NSUInteger start = colon.location + 1;
        if (start + length > key.length) return nil;
        [fields addObject:[key substringWithRange:
            NSMakeRange(start, length)]];
        pos = start + length;
        if (i + 1 < fieldCount) {
            if (pos >= key.length ||
                [key characterAtIndex:pos] != '|') return nil;
            pos++;
        }
    }
    return pos == key.length ? [fields copy] : nil;
}
static NSArray<NSString *> *LCUpdaterAliasKeyFields(NSString *key) {
    return LCUpdaterAliasKeyFieldsCount(key, 5);
}
static BOOL LCUpdaterAliasSourceIsGitHub(NSString *source) {
    return [source hasPrefix:@"gh:"] && source.length > 3;
}
static NSString *LCUpdaterAliasTombstoneKey(NSString *bundle,
                                            NSString *source) {
    if (!bundle.length || !source.length) return nil;
    return [NSString stringWithFormat:@"%lu:%@|%lu:%@",
        (unsigned long)bundle.length, bundle,
        (unsigned long)source.length, source];
}
BOOL LCUpdaterReleaseAliasTombstoneBlocks(
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    if (!bundle.length || !source.length ||
        ![tombstones isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    for (NSString *key in tombstones) {
        if (![tombstones[key] isKindOfClass:[NSNumber class]]) {
            continue;
        }
        NSArray<NSString *> *fields =
            LCUpdaterAliasKeyFieldsCount(key, 2);
        if (fields.count != 2 ||
            ![fields[0] isEqualToString:bundle]) {
            continue;
        }
        // Stored spelling may predate normalization.
        if ([LCUpdaterAliasCleanSourceKey(fields[1])
                isEqualToString:source]) {
            return YES;
        }
    }
    return NO;
}
NSDictionary *LCUpdaterReleaseAliasTombstonesRecording(
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSTimeInterval now) {
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    NSString *key = LCUpdaterAliasTombstoneKey(bundle, source);
    if (!key.length) {
        return [tombstones isKindOfClass:[NSDictionary class]]
            ? tombstones : @{};
    }
    NSMutableDictionary *result =
        [tombstones isKindOfClass:[NSDictionary class]]
            ? [tombstones mutableCopy]
            : [NSMutableDictionary dictionary];
    for (NSString *existing in result.allKeys) {
        NSArray<NSString *> *fields =
            LCUpdaterAliasKeyFieldsCount(existing, 2);
        if (fields.count == 2 &&
            [fields[0] isEqualToString:bundle] &&
            [LCUpdaterAliasCleanSourceKey(fields[1])
                isEqualToString:source]) {
            [result removeObjectForKey:existing];
        }
    }
    result[key] = @(now);
    LCUpdaterAliasEvictOldestToCap(result, 200, key);
    return [result copy];
}
NSDictionary *LCUpdaterReleaseAliasTombstonesClearing(
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    if (![tombstones isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    if (!bundle.length) return tombstones;
    NSString *source = sourceKey.length
        ? LCUpdaterAliasCleanSourceKey(sourceKey) : nil;
    NSMutableDictionary *result = [tombstones mutableCopy];
    for (NSString *existing in result.allKeys) {
        NSArray<NSString *> *fields =
            LCUpdaterAliasKeyFieldsCount(existing, 2);
        if (fields.count != 2 ||
            ![fields[0] isEqualToString:bundle]) {
            continue;
        }
        if (!source.length ||
            [LCUpdaterAliasCleanSourceKey(fields[1])
                isEqualToString:source]) {
            [result removeObjectForKey:existing];
        }
    }
    return [result copy];
}
BOOL LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(
    NSDictionary *aliases,
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSTimeInterval now) {
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    // GitHub-only: a JSON source key is shared by every listing
    // in that source; reverse-matching it would claim them all.
    if (!bundle.length || !LCUpdaterAliasSourceIsGitHub(source) ||
        ![aliases isKindOfClass:[NSDictionary class]] ||
        LCUpdaterReleaseAliasTombstoneBlocks(
            tombstones, bundle, source)) {
        return NO;
    }
    // Version-independent: any live alias for bundle+repo
    // proves origin, whatever version is installed now.
    for (NSString *key in aliases) {
        NSArray<NSString *> *fields = LCUpdaterAliasKeyFields(key);
        if (fields.count != 5 ||
            ![fields[0] isEqualToString:bundle] ||
            ![LCUpdaterAliasCleanSourceKey(fields[1])
                isEqualToString:source]) {
            continue;
        }
        if (!LCUpdaterAliasRecordExpired(aliases[key], now)) {
            return YES;
        }
    }
    return NO;
}
BOOL LCUpdaterReleaseAliasDictionaryHasSource(
    NSDictionary *aliases,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *installedVersion,
    NSString *installedBuild,
    NSTimeInterval now) {
    (void)installedVersion;
    (void)installedBuild;
    return LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(
        aliases, nil, installedBundleIdentifier, sourceKey, now);
}
NSString *LCUpdaterReleaseAliasDictionaryMostRecentSourceKeyWithRecordedAt(
    NSDictionary *aliases,
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSTimeInterval now,
    NSTimeInterval *outRecordedAt) {
    if (outRecordedAt) *outRecordedAt = 0;
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    if (!bundle.length ||
        ![aliases isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *best = nil;
    NSTimeInterval bestAt = -1;
    for (NSString *key in aliases) {
        NSArray<NSString *> *fields = LCUpdaterAliasKeyFields(key);
        NSString *fieldSource =
            LCUpdaterAliasCleanSourceKey(fields.count == 5
                                           ? fields[1] : nil);
        if (fields.count != 5 ||
            ![fields[0] isEqualToString:bundle] ||
            !LCUpdaterAliasSourceIsGitHub(fieldSource) ||
            LCUpdaterReleaseAliasTombstoneBlocks(
                tombstones, bundle, fieldSource)) {
            continue;
        }
        id record = aliases[key];
        if (LCUpdaterAliasRecordExpired(record, now)) continue;
        NSTimeInterval at =
            LCUpdaterAliasClampedRecordedAt(record, now);
        if (!best || at > bestAt ||
            (at == bestAt &&
             [fieldSource compare:best] == NSOrderedAscending)) {
            best = fieldSource;
            bestAt = at;
        }
    }
    if (best && outRecordedAt) *outRecordedAt = MAX(bestAt, 0);
    return best;
}
NSString *LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(
    NSDictionary *aliases,
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSTimeInterval now) {
    return LCUpdaterReleaseAliasDictionaryMostRecentSourceKeyWithRecordedAt(
        aliases, tombstones, installedBundleIdentifier, now, NULL);
}
NSArray<NSString *> *LCUpdaterReleaseAliasDictionarySourceKeys(
    NSDictionary *aliases,
    NSString *installedBundleIdentifier,
    NSTimeInterval now) {
    NSString *bundle = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    if (!bundle.length ||
        ![aliases isKindOfClass:[NSDictionary class]]) {
        return @[];
    }
    NSMutableSet<NSString *> *sources = [NSMutableSet set];
    for (NSString *key in aliases) {
        NSArray<NSString *> *fields = LCUpdaterAliasKeyFields(key);
        NSString *fieldSource =
            LCUpdaterAliasCleanSourceKey(fields.count == 5
                                           ? fields[1] : nil);
        if (fields.count != 5 ||
            ![fields[0] isEqualToString:bundle] ||
            !fieldSource.length ||
            LCUpdaterAliasRecordExpired(aliases[key], now)) {
            continue;
        }
        [sources addObject:fieldSource];
    }
    return [sources.allObjects
        sortedArrayUsingSelector:@selector(compare:)];
}
NSTimeInterval LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(
    NSDictionary *aliases,
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSTimeInterval now) {
    NSString *key = LCUpdaterReleaseAliasKey(
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey);
    if (!key.length ||
        ![aliases isKindOfClass:[NSDictionary class]] ||
        LCUpdaterReleaseAliasTombstoneBlocks(
            tombstones, installedBundleIdentifier, sourceKey)) {
        return 0;
    }
    id record = aliases[key];
    if (LCUpdaterAliasRecordExpired(record, now)) {
        NSString *legacyKey = LCUpdaterReleaseAliasLegacyKey(
            installedBundleIdentifier, sourceKey,
            declaredVersion, declaredBuild, assetKey);
        record = legacyKey.length ? aliases[legacyKey] : nil;
        if (LCUpdaterAliasRecordExpired(record, now)) return 0;
    }
    NSTimeInterval at =
        LCUpdaterAliasClampedRecordedAt(record, now);
    // A live record with no usable timestamp still attributes;
    // report a minimal positive time so ranking sees it.
    return at > 0 ? at : 1;
}
NSDictionary *LCUpdaterReleaseAliasDictionaryExactAssetEvidence(
    NSDictionary *aliases,
    NSDictionary *tombstones,
    NSString *installedBundleIdentifier,
    NSArray<NSDictionary *> *candidates,
    NSTimeInterval now) {
    NSDictionary *best = nil;
    NSTimeInterval bestAt = 0;
    NSString *bestSource = nil;
    NSUInteger index = 0;
    for (id candidate in candidates ?: @[]) {
        if ([candidate isKindOfClass:[NSDictionary class]]) {
            NSDictionary *dict = candidate;
            NSTimeInterval at =
                LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(
                    aliases, tombstones,
                    installedBundleIdentifier,
                    dict[@"sourceKey"], dict[@"declaredVersion"],
                    dict[@"declaredBuild"], dict[@"assetKey"], now);
            NSString *source = LCUpdaterAliasCleanSourceKey(
                dict[@"sourceKey"]);
            if (at > 0 &&
                (!best || at > bestAt ||
                 (at == bestAt &&
                  [source compare:bestSource ?: @""]
                      == NSOrderedAscending))) {
                bestAt = at;
                bestSource = source;
                best = @{
                    @"index": @(index),
                    @"recordedAt": @(at),
                    @"sourceKey": source ?: @"",
                };
            }
        }
        index++;
    }
    return best;
}
BOOL LCUpdaterBindingIsAuto(NSDictionary *binding) {
    if (![binding isKindOfClass:[NSDictionary class]]) return NO;
    id autoValue = binding[@"auto"];
    // Genuine boolean only: @1 / @"YES" from an import is manual.
    return [autoValue isKindOfClass:[NSNumber class]] &&
        CFGetTypeID((__bridge CFTypeRef)autoValue) ==
            CFBooleanGetTypeID() &&
        [(NSNumber *)autoValue boolValue];
}
NSString *LCUpdaterBindingSourceKey(NSDictionary *binding) {
    if (![binding isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    if ([binding[@"kind"] isEqualToString:@"github"]) {
        NSString *repo = LCUpdaterAliasCleanField(binding[@"repo"]);
        return repo.length
            ? LCUpdaterAliasCleanSourceKey(
                  [@"gh:" stringByAppendingString:repo])
            : nil;
    }
    if ([binding[@"kind"] isEqualToString:@"json"]) {
        return LCUpdaterAliasCleanSourceKey(binding[@"url"]);
    }
    return nil;
}
static BOOL LCUpdaterAliasSourceIsBindable(NSString *source) {
    return LCUpdaterAliasSourceIsGitHub(source) ||
        [source hasPrefix:@"https://"] ||
        [source hasPrefix:@"http://"];
}
BOOL LCUpdaterAttributionPrefersAlias(NSDictionary *binding,
                                      NSString *aliasSourceKey,
                                      NSTimeInterval aliasRecordedAt) {
    NSString *aliasSource =
        LCUpdaterAliasCleanSourceKey(aliasSourceKey);
    if (!aliasSource.length) return NO;
    if (![binding isKindOfClass:[NSDictionary class]] ||
        binding.count == 0) {
        return YES;
    }
    if (!LCUpdaterBindingIsAuto(binding)) return NO;
    NSString *boundSource = LCUpdaterBindingSourceKey(binding);
    if ([boundSource isEqualToString:aliasSource]) return NO;
    id boundAt = binding[@"boundAt"];
    NSTimeInterval boundTime =
        [boundAt isKindOfClass:[NSNumber class]]
            ? [(NSNumber *)boundAt doubleValue] : 0;
    return aliasRecordedAt > boundTime;
}
BOOL LCUpdaterSelfHealCandidateEligible(
    NSTimeInterval archiveModifiedAt,
    NSTimeInterval markerInstalledAt,
    BOOL declaredMatchesInstalled,
    BOOL hasBinding,
    BOOL bindingIsAuto,
    BOOL boundSourceMatchesCandidate,
    NSTimeInterval boundAt,
    BOOL tombstoneBlocks,
    BOOL bindable) {
    if (!bindable || tombstoneBlocks ||
        archiveModifiedAt <= 0 || markerInstalledAt <= 0) {
        return NO;
    }
    // The archive must have existed when the install marker
    // was written (2s clock/mtime tolerance): a copy
    // downloaded after the install cannot be its origin, and
    // binding it would repoint attribution to a source the
    // user merely downloaded from.
    if (archiveModifiedAt > markerInstalledAt + 2.0) {
        return NO;
    }
    if (hasBinding && !bindingIsAuto) {
        return NO;
    }
    if (boundSourceMatchesCandidate) {
        return NO;
    }
    if (hasBinding && boundAt >= archiveModifiedAt) {
        // The existing auto binding was bound from evidence
        // at or after this archive was committed (a proven
        // install, typically): self-heal must not flip
        // attribution back to an older archive on every
        // reconcile.
        return NO;
    }
    if (declaredMatchesInstalled && !hasBinding) {
        return NO;
    }
    return YES;
}
NSArray<NSNumber *> *LCUpdaterSelfHealCandidateOrderIndexes(
    NSArray<NSDictionary *> *candidates) {
    if (![candidates isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray<NSNumber *> *indexes = [NSMutableArray array];
    for (NSUInteger i = 0; i < candidates.count; i++) {
        if ([candidates[i] isKindOfClass:[NSDictionary class]] &&
            LCUpdaterAliasCleanField(
                candidates[i][@"bundle"]).length) {
            [indexes addObject:@(i)];
        }
    }
    [indexes sortUsingComparator:
        ^NSComparisonResult(NSNumber *a, NSNumber *b) {
        NSDictionary *ca = candidates[a.unsignedIntegerValue];
        NSDictionary *cb = candidates[b.unsignedIntegerValue];
        NSString *bundleA = LCUpdaterAliasCleanField(ca[@"bundle"])
            .lowercaseString;
        NSString *bundleB = LCUpdaterAliasCleanField(cb[@"bundle"])
            .lowercaseString;
        NSComparisonResult order = [bundleA compare:bundleB];
        if (order != NSOrderedSame) return order;
        NSTimeInterval atA =
            [ca[@"modifiedAt"] isKindOfClass:[NSNumber class]]
                ? [ca[@"modifiedAt"] doubleValue] : 0;
        NSTimeInterval atB =
            [cb[@"modifiedAt"] isKindOfClass:[NSNumber class]]
                ? [cb[@"modifiedAt"] doubleValue] : 0;
        if (atA != atB) {
            return atA > atB ? NSOrderedAscending
                             : NSOrderedDescending;
        }
        order = [(LCUpdaterAliasCleanField(ca[@"fileName"]) ?: @"")
            compare:LCUpdaterAliasCleanField(cb[@"fileName"]) ?: @""];
        if (order != NSOrderedSame) return order;
        order = [(LCUpdaterAliasCleanField(ca[@"sourceKey"]) ?: @"")
            compare:LCUpdaterAliasCleanField(cb[@"sourceKey"]) ?: @""];
        if (order != NSOrderedSame) return order;
        return [a compare:b];
    }];
    return [indexes copy];
}
NSArray<NSNumber *> *LCUpdaterSelfHealCandidateIndexes(
    NSArray<NSDictionary *> *candidates) {
    NSMutableArray<NSNumber *> *picks = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSNumber *index in
         LCUpdaterSelfHealCandidateOrderIndexes(candidates)) {
        NSString *bundle = LCUpdaterAliasCleanField(
            candidates[index.unsignedIntegerValue][@"bundle"])
            .lowercaseString;
        if ([seen containsObject:bundle]) continue;
        [seen addObject:bundle];
        [picks addObject:index];
    }
    return [picks sortedArrayUsingSelector:@selector(compare:)];
}
LCUpdaterAutoBindingDecision LCUpdaterAutoBindingDecisionFor(
    NSDictionary *existingBinding,
    NSString *declaredBundleIdentifier,
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    BOOL tombstoneBlocks) {
    NSString *installed = LCUpdaterAliasCleanField(
        installedBundleIdentifier).lowercaseString;
    NSString *source = LCUpdaterAliasCleanSourceKey(sourceKey);
    if (!installed.length ||
        !LCUpdaterAliasSourceIsBindable(source) || tombstoneBlocks) {
        return LCUpdaterAutoBindingDecisionNone;
    }
    BOOL hasBinding = [existingBinding isKindOfClass:[NSDictionary class]] &&
        existingBinding.count > 0;
    if (hasBinding && !LCUpdaterBindingIsAuto(existingBinding)) {
        return LCUpdaterAutoBindingDecisionNone;
    }
    if (hasBinding &&
        [LCUpdaterBindingSourceKey(existingBinding)
            isEqualToString:source]) {
        return LCUpdaterAutoBindingDecisionNone;
    }
    NSString *declared = LCUpdaterAliasCleanField(
        declaredBundleIdentifier).lowercaseString;
    if (declared.length && [declared isEqualToString:installed]) {
        // Bundle-ID match already links it; creating a binding
        // would only lock the app to this source (fork first,
        // official later suppressed). But a stale AUTO binding
        // to another source must follow the newest proven
        // origin, or it keeps overriding this source forever.
        return hasBinding ? LCUpdaterAutoBindingDecisionRepoint
                          : LCUpdaterAutoBindingDecisionNone;
    }
    return hasBinding ? LCUpdaterAutoBindingDecisionRepoint
                      : LCUpdaterAutoBindingDecisionCreate;
}
NSString * const LCUpdaterInstalledReleaseAliasDidChangeNotification =
    @"LCAppUpdaterInstalledReleaseAliasDidChange";
static NSString * const LCUpdaterReleaseAliasesDefaultsKey =
    @"LCAppUpdaterInstalledReleaseAliases";
static NSString * const LCUpdaterReleaseAliasUnlinkedDefaultsKey =
    @"LCAppUpdaterReleaseAliasUnlinked";
/// One recursive lock for both alias stores (aliases +
/// tombstones): every read-modify-write below runs under it,
/// so a record/clear/restore racing another cannot resurrect
/// the pre-write dictionary. Recursive (@synchronized) so
/// paired reads and nested entry points compose. The change
/// notification always posts AFTER the lock drops: its
/// observer takes the service persist lock for the generation
/// bump, and binding mutations take persist -> alias, so
/// posting under the alias lock would invert that order
/// (alias -> persist) and deadlock against a concurrent
/// binding save/remove. The generation bump is NOT part of
/// the notification: writers bump it inside the lock, before
/// releasing it, so a racing writer can never read the
/// pre-write cached dictionary and overwrite this write;
/// only the notification posts after the lock drops.
static NSObject *LCUpdaterAliasStoreLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSObject alloc] init]; });
    return lock;
}
static NSUInteger LCUpdaterAliasGenerationCounter;
static NSDictionary *LCUpdaterStoredAliasDictionary(NSString *key) {
    // Resolution checks read both stores per candidate per
    // cell; NSUserDefaults whole-dictionary reads added up
    // during fast scrolling. Cache keyed by the alias
    // generation, which bumps on every recorded change.
    static NSMutableDictionary<NSString *, NSDictionary *> *cache;
    static NSUInteger cacheGeneration = NSUIntegerMax;
    @synchronized (LCUpdaterAliasStoreLock()) {
        NSUInteger generation = __atomic_load_n(
            &LCUpdaterAliasGenerationCounter, __ATOMIC_RELAXED);
        if (!cache || cacheGeneration != generation) {
            cache = [NSMutableDictionary dictionary];
            cacheGeneration = generation;
        }
        NSDictionary *cached = cache[key];
        if (cached) {
            return cached == (id)[NSNull null] ? nil : cached;
        }
        id stored = [[NSUserDefaults standardUserDefaults]
            objectForKey:key];
        NSDictionary *result =
            [stored isKindOfClass:[NSDictionary class]]
                ? stored : nil;
        cache[key] = result ?: (id)[NSNull null];
        return result;
    }
}
/// Both stores as one consistent snapshot (a tombstone write
/// landing between the two reads must not pair new aliases
/// with stale tombstones or vice versa).
static void LCUpdaterStoredAliasDictionaries(
    NSDictionary **outAliases, NSDictionary **outTombstones) {
    @synchronized (LCUpdaterAliasStoreLock()) {
        if (outAliases) {
            *outAliases = LCUpdaterStoredAliasDictionary(
                LCUpdaterReleaseAliasesDefaultsKey);
        }
        if (outTombstones) {
            *outTombstones = LCUpdaterStoredAliasDictionary(
                LCUpdaterReleaseAliasUnlinkedDefaultsKey);
        }
    }
}
NSUInteger LCUpdaterInstalledReleaseAliasGeneration(void) {
    return __atomic_load_n(&LCUpdaterAliasGenerationCounter,
                           __ATOMIC_RELAXED);
}
/// Caller holds the alias store lock and has just written
/// defaults: invalidate the generation-keyed cache before
/// any other writer can take the lock and read it stale.
static void LCUpdaterBumpAliasGenerationLocked(void) {
    __atomic_add_fetch(&LCUpdaterAliasGenerationCounter, 1,
                       __ATOMIC_RELAXED);
}
static void LCUpdaterNotifyAliasDidChange(void) {
    [[NSNotificationCenter defaultCenter]
        postNotificationName:
            LCUpdaterInstalledReleaseAliasDidChangeNotification
                      object:nil];
}
void LCUpdaterPostInstalledReleaseAliasDidChange(void) {
    // External callers (store replaced outside this file):
    // bump under the lock for the same reason writers do.
    @synchronized (LCUpdaterAliasStoreLock()) {
        LCUpdaterBumpAliasGenerationLocked();
    }
    LCUpdaterNotifyAliasDidChange();
}
void LCUpdaterRecordInstalledReleaseAlias(
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSString *actualVersion,
    NSString *actualBuild) {
    BOOL changed = NO;
    @synchronized (LCUpdaterAliasStoreLock()) {
        NSUserDefaults *defaults =
            [NSUserDefaults standardUserDefaults];
        NSDictionary *previous = LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasesDefaultsKey);
        NSDictionary *updated =
            LCUpdaterReleaseAliasDictionaryRecording(
                previous,
                installedBundleIdentifier, sourceKey,
                declaredVersion, declaredBuild, assetKey,
                actualVersion, actualBuild,
                [NSDate date].timeIntervalSince1970);
        if (updated.count) {
            [defaults setObject:updated
                         forKey:LCUpdaterReleaseAliasesDefaultsKey];
        } else {
            [defaults removeObjectForKey:
                LCUpdaterReleaseAliasesDefaultsKey];
        }
        changed = ![updated isEqualToDictionary:previous ?: @{}];
        // A proven install from this source supersedes an
        // older unlink tombstone for it: the user
        // deliberately installed from the source again, so
        // the stale tombstone must not keep blocking
        // attribution for the fresh alias.
        NSDictionary *previousTombstones =
            LCUpdaterStoredAliasDictionary(
                LCUpdaterReleaseAliasUnlinkedDefaultsKey);
        if (previousTombstones.count) {
            NSDictionary *cleared =
                LCUpdaterReleaseAliasTombstonesClearing(
                    previousTombstones,
                    installedBundleIdentifier, sourceKey);
            if (![cleared isEqualToDictionary:
                      previousTombstones]) {
                if (cleared.count) {
                    [defaults setObject:cleared
                                 forKey:
                        LCUpdaterReleaseAliasUnlinkedDefaultsKey];
                } else {
                    [defaults removeObjectForKey:
                        LCUpdaterReleaseAliasUnlinkedDefaultsKey];
                }
                changed = YES;
            }
        }
        if (changed) {
            LCUpdaterBumpAliasGenerationLocked();
        }
    }
    if (changed) {
        LCUpdaterNotifyAliasDidChange();
    }
}
BOOL LCUpdaterInstalledReleaseAliasMatches(
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey,
    NSString *installedVersion,
    NSString *installedBuild) {
    return LCUpdaterReleaseAliasDictionaryMatches(
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasesDefaultsKey),
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey,
        installedVersion, installedBuild,
        [NSDate date].timeIntervalSince1970);
}

NSString *LCUpdaterInstalledReleaseAliasMostRecentSourceKey(
    NSString *installedBundleIdentifier) {
    return LCUpdaterInstalledReleaseAliasMostRecentSourceKeyWithRecordedAt(
        installedBundleIdentifier, NULL);
}
NSString *LCUpdaterInstalledReleaseAliasMostRecentSourceKeyWithRecordedAt(
    NSString *installedBundleIdentifier,
    NSTimeInterval *outRecordedAt) {
    NSDictionary *aliases = nil;
    NSDictionary *tombstones = nil;
    LCUpdaterStoredAliasDictionaries(&aliases, &tombstones);
    return LCUpdaterReleaseAliasDictionaryMostRecentSourceKeyWithRecordedAt(
        aliases, tombstones,
        installedBundleIdentifier,
        [NSDate date].timeIntervalSince1970, outRecordedAt);
}
NSArray<NSString *> *LCUpdaterInstalledReleaseAliasSourceKeys(
    NSString *installedBundleIdentifier) {
    return LCUpdaterReleaseAliasDictionarySourceKeys(
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasesDefaultsKey),
        installedBundleIdentifier,
        [NSDate date].timeIntervalSince1970);
}
NSTimeInterval LCUpdaterInstalledReleaseAliasExactAssetRecordedAt(
    NSString *installedBundleIdentifier,
    NSString *sourceKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *assetKey) {
    NSDictionary *aliases = nil;
    NSDictionary *tombstones = nil;
    LCUpdaterStoredAliasDictionaries(&aliases, &tombstones);
    return LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(
        aliases, tombstones,
        installedBundleIdentifier, sourceKey,
        declaredVersion, declaredBuild, assetKey,
        [NSDate date].timeIntervalSince1970);
}
NSDictionary *LCUpdaterInstalledReleaseAliasExactAssetEvidence(
    NSString *installedBundleIdentifier,
    NSArray<NSDictionary *> *candidates) {
    NSDictionary *aliases = nil;
    NSDictionary *tombstones = nil;
    LCUpdaterStoredAliasDictionaries(&aliases, &tombstones);
    return LCUpdaterReleaseAliasDictionaryExactAssetEvidence(
        aliases, tombstones,
        installedBundleIdentifier, candidates,
        [NSDate date].timeIntervalSince1970);
}
BOOL LCUpdaterInstalledReleaseAliasUnlinkBlocks(
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    return LCUpdaterReleaseAliasTombstoneBlocks(
        LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasUnlinkedDefaultsKey),
        installedBundleIdentifier, sourceKey);
}
/// Caller holds the alias store lock; returns whether the
/// stored tombstones changed (post the notification after
/// the lock drops, per LCUpdaterAliasStoreLock).
static BOOL LCUpdaterStoreAliasTombstonesLocked(
    NSDictionary *updated, NSDictionary *previous) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (updated.count) {
        [defaults setObject:updated
                     forKey:LCUpdaterReleaseAliasUnlinkedDefaultsKey];
    } else {
        [defaults removeObjectForKey:
            LCUpdaterReleaseAliasUnlinkedDefaultsKey];
    }
    return ![updated isEqualToDictionary:previous ?: @{}];
}
void LCUpdaterRecordInstalledReleaseAliasUnlink(
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    BOOL changed = NO;
    @synchronized (LCUpdaterAliasStoreLock()) {
        NSDictionary *previous = LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasUnlinkedDefaultsKey);
        changed = LCUpdaterStoreAliasTombstonesLocked(
            LCUpdaterReleaseAliasTombstonesRecording(
                previous, installedBundleIdentifier, sourceKey,
                [NSDate date].timeIntervalSince1970),
            previous);
        if (changed) {
            LCUpdaterBumpAliasGenerationLocked();
        }
    }
    if (changed) {
        LCUpdaterNotifyAliasDidChange();
    }
}
void LCUpdaterClearInstalledReleaseAliasUnlink(
    NSString *installedBundleIdentifier,
    NSString *sourceKey) {
    BOOL changed = NO;
    @synchronized (LCUpdaterAliasStoreLock()) {
        NSDictionary *previous = LCUpdaterStoredAliasDictionary(
            LCUpdaterReleaseAliasUnlinkedDefaultsKey);
        if (previous.count) {
            changed = LCUpdaterStoreAliasTombstonesLocked(
                LCUpdaterReleaseAliasTombstonesClearing(
                    previous, installedBundleIdentifier, sourceKey),
                previous);
        }
        if (changed) {
            LCUpdaterBumpAliasGenerationLocked();
        }
    }
    if (changed) {
        LCUpdaterNotifyAliasDidChange();
    }
}
void LCUpdaterRestoreInstalledReleaseAliasStore(
    NSString *defaultsKey, NSDictionary *value) {
    NSString *key = nil;
    if ([defaultsKey isEqualToString:
            LCUpdaterReleaseAliasesDefaultsKey]) {
        key = LCUpdaterReleaseAliasesDefaultsKey;
    } else if ([defaultsKey isEqualToString:
                   LCUpdaterReleaseAliasUnlinkedDefaultsKey]) {
        key = LCUpdaterReleaseAliasUnlinkedDefaultsKey;
    }
    if (!key) {
        return;
    }
    if (!value) {
        // Absent-key sentinel: remove under the store lock.
        // Post only on an actual change, like every other
        // store mutation: an unconditional bump made a
        // no-op restore invalidate every generation cache
        // and refresh snapshot classification for nothing.
        BOOL changed = NO;
        @synchronized (LCUpdaterAliasStoreLock()) {
            changed = LCUpdaterStoredAliasDictionary(key) != nil;
            [[NSUserDefaults standardUserDefaults]
                removeObjectForKey:key];
            if (changed) {
                LCUpdaterBumpAliasGenerationLocked();
            }
        }
        if (changed) {
            LCUpdaterNotifyAliasDidChange();
        }
        return;
    }
    if (![value isKindOfClass:[NSDictionary class]]) {
        return;
    }
    // Sanitize before it lands in defaults: a restored
    // backup is untrusted input. Non-string keys make
    // NSUserDefaults raise; non-plist / oversized values
    // bloat every whole-dictionary read. Records are
    // {string: string|number} (<=16 fields), tombstones
    // are bare numbers; anything else drops.
    NSMutableDictionary *sanitized = [NSMutableDictionary dictionary];
    for (id entryKey in value) {
        if (![entryKey isKindOfClass:[NSString class]] ||
            [(NSString *)entryKey length] == 0 ||
            [(NSString *)entryKey length] > 4096) {
            continue;
        }
        id entry = value[entryKey];
        if ([entry isKindOfClass:[NSNumber class]]) {
            sanitized[entryKey] = entry;
        } else if ([entry isKindOfClass:[NSDictionary class]] &&
                   [(NSDictionary *)entry count] <= 16) {
            NSMutableDictionary *record =
                [NSMutableDictionary dictionary];
            BOOL valid = YES;
            for (id field in (NSDictionary *)entry) {
                id fieldValue = ((NSDictionary *)entry)[field];
                if (![field isKindOfClass:[NSString class]] ||
                    [(NSString *)field length] > 128 ||
                    (![fieldValue isKindOfClass:[NSString class]] &&
                     ![fieldValue isKindOfClass:[NSNumber class]]) ||
                    ([fieldValue isKindOfClass:[NSString class]] &&
                     [(NSString *)fieldValue length] > 4096)) {
                    valid = NO;
                    break;
                }
                record[field] = fieldValue;
            }
            if (valid) {
                sanitized[entryKey] = [record copy];
            }
        }
    }
    // Restored store obeys the same 200-record write cap
    // as recording (newest kept, one sort), instead of
    // landing raw and only shrinking on the next record.
    LCUpdaterAliasEvictOldestToCap(sanitized, 200, nil);
    BOOL changed = NO;
    @synchronized (LCUpdaterAliasStoreLock()) {
        NSDictionary *previous =
            LCUpdaterStoredAliasDictionary(key);
        changed = ![sanitized isEqualToDictionary:previous ?: @{}];
        if (sanitized.count) {
            [[NSUserDefaults standardUserDefaults]
                setObject:sanitized forKey:key];
        } else {
            [[NSUserDefaults standardUserDefaults]
                removeObjectForKey:key];
        }
        if (changed) {
            LCUpdaterBumpAliasGenerationLocked();
        }
    }
    // Restore must invalidate generation-keyed read caches
    // when it actually changed the store (bumped above,
    // under the lock).
    if (changed) {
        LCUpdaterNotifyAliasDidChange();
    }
}
