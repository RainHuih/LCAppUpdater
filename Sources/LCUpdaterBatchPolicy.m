// LCAppUpdater — pure policy for clipboard source import/export,
// batch auto-link classification, and update-notification dedupe.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterBatchPolicy.h"
#import "LCUpdaterVersionOrder.h"
#import <CommonCrypto/CommonDigest.h>

static NSString *LCBatchHashMarker(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return [@"sha256:" stringByAppendingString:hex];
}

/// An already-hashed identity marker ("sha256:<64 hex>"),
/// normalized to lowercase hex, or nil. Canonical keys are
/// re-cleaned by the alias policy (stored key fields), so a
/// marker must ride through untouched: hashing it again made
/// every query/userinfo source stop matching its own record.
static NSString *LCBatchExistingHashMarker(NSString *value) {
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

/// Marker for a normalized query: a query that already is
/// exactly the marker form ("q=sha256:<hex>") keeps it.
static NSString *LCBatchQueryHashMarker(NSString *query) {
    if ([query hasPrefix:@"q="]) {
        NSString *existing = LCBatchExistingHashMarker(
            [query substringFromIndex:2]);
        if (existing) {
            return existing;
        }
    }
    return LCBatchHashMarker(query);
}

NSString * const LCUpdaterSourceEntryKindKey = @"kind";
NSString * const LCUpdaterSourceEntryValueKey = @"value";
NSString * const LCUpdaterSourceEntryKeyKey = @"key";
NSString * const LCUpdaterSourceEntryKindJSON = @"json";
NSString * const LCUpdaterSourceEntryKindGitHub = @"github";
NSString * const LCUpdaterRecommendedSourceNameKey = @"name";
NSString * const LCUpdaterRecommendedSourceURLKey = @"url";

NSArray<NSDictionary<NSString *, NSString *> *> *
LCUpdaterRecommendedSources(void) {
    static NSArray<NSDictionary<NSString *, NSString *> *> *sources;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sources = @[
            @{
                LCUpdaterRecommendedSourceNameKey: @"SideStore Community",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://community-apps.sidestore.io/sidecommunity.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"AltGallery",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://raw.githubusercontent.com/bebound/AltGallery/master/all-apps-proxy.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"CyPwn",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://ipa.cypwn.xyz/cypwn.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"Quantum Source++",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://quarksources.github.io/quantumsource++.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"WuXu",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://wuxu1.github.io/wuxu-complete-plus.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"OneDuo",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://dl.oneduo.app/source.json",
            },
            @{
                LCUpdaterRecommendedSourceNameKey: @"AltSource",
                LCUpdaterRecommendedSourceURLKey:
                    @"https://raw.githubusercontent.com/vaeann/AltSource/main/apps-all.json",
            },
        ];
    });
    return sources;
}

const NSUInteger LCUpdaterSourceListMaxEntries = 500;
/// Junk bound: stop examining after this many invalid items
/// so a paste of a million garbage tokens stays linear-small.
static const NSUInteger LCBatchMaxInvalidExamined = 5000;
/// Clipboard text bound (characters) before any parsing.
static const NSUInteger LCBatchMaxTextLength = 4 * 1024 * 1024;

@implementation LCUpdaterSourceListParseResult
@end

@implementation LCUpdaterSourceListClassification
@end

@implementation LCUpdaterAutoLinkPlan
@end

static NSString *LCBatchTrimmed(NSString *text) {
    if (![text isKindOfClass:[NSString class]]) {
        return @"";
    }
    return [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

/// owner: alphanumerics and single inner hyphens; repo: alphanumerics
/// plus . _ - (never "." / ".."). Mirrors GitHub's own rules closely
/// enough that a typo'd line counts invalid instead of being added.
static BOOL LCBatchValidOwner(NSString *owner) {
    if (owner.length == 0 || owner.length > 39) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-"];
    if ([owner rangeOfCharacterFromSet:[allowed invertedSet]].location != NSNotFound) {
        return NO;
    }
    return ![owner hasPrefix:@"-"] && ![owner hasSuffix:@"-"] &&
        [owner rangeOfString:@"--"].location == NSNotFound;
}

static BOOL LCBatchValidRepo(NSString *repo) {
    if (repo.length == 0 || repo.length > 100 ||
        [repo isEqualToString:@"."] || [repo isEqualToString:@".."]) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    return [repo rangeOfCharacterFromSet:[allowed invertedSet]].location == NSNotFound;
}

static NSDictionary<NSString *, NSString *> *LCBatchGitHubEntry(
    NSString *owner, NSString *repo) {
    if ([repo.lowercaseString hasSuffix:@".git"]) {
        repo = [repo substringToIndex:repo.length - 4];
    }
    if (!LCBatchValidOwner(owner) || !LCBatchValidRepo(repo)) {
        return nil;
    }
    NSString *value = [NSString stringWithFormat:@"%@/%@", owner, repo];
    return @{
        LCUpdaterSourceEntryKindKey: LCUpdaterSourceEntryKindGitHub,
        LCUpdaterSourceEntryValueKey: value,
        LCUpdaterSourceEntryKeyKey:
            [@"github:" stringByAppendingString:value.lowercaseString],
    };
}

/// Percent-encoding normalization for dedupe keys: decode triplets
/// that name a character allowed literally in the component
/// (unreserved everywhere; path sub-delims/":"/"@" in paths, so
/// quantumsource%2B%2B.json keys the same as quantumsource++.json)
/// and uppercase the hex of the rest. Reserved triplets (%2F, %3F,
/// %26 in a query, …) stay encoded, so distinct URLs stay distinct.
static NSString *LCBatchNormalizedPercentEncoding(NSString *text,
                                                  BOOL decodePathChars) {
    if (![text containsString:@"%"]) {
        return text ?: @"";
    }
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    NSUInteger i = 0;
    while (i < text.length) {
        unichar ch = [text characterAtIndex:i];
        if (ch == '%' && i + 2 < text.length) {
            NSString *hex = [text substringWithRange:NSMakeRange(i + 1, 2)];
            NSScanner *scanner = [NSScanner scannerWithString:hex];
            unsigned int value = 0;
            if ([scanner scanHexInt:&value] && scanner.atEnd && value < 128) {
                char decoded = (char)value;
                BOOL unreserved =
                    (decoded >= 'A' && decoded <= 'Z') ||
                    (decoded >= 'a' && decoded <= 'z') ||
                    (decoded >= '0' && decoded <= '9') ||
                    decoded == '-' || decoded == '.' ||
                    decoded == '_' || decoded == '~';
                BOOL pathChar = decodePathChars &&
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

/// Path segments of a percent-encoded path, normalized: empty
/// (duplicate slashes) and "." segments dropped, ".." pops the
/// previous segment. %2F stays inside its segment, so encoded
/// slashes never become separators.
static NSArray<NSString *> *LCBatchPathSegments(NSString *percentEncodedPath) {
    NSMutableArray<NSString *> *segments = [NSMutableArray array];
    for (NSString *raw in [percentEncodedPath componentsSeparatedByString:@"/"]) {
        NSString *segment = LCBatchNormalizedPercentEncoding(raw, YES);
        if (segment.length == 0 || [segment isEqualToString:@"."]) {
            continue;
        }
        if ([segment isEqualToString:@".."]) {
            if (segments.count) {
                [segments removeLastObject];
            }
            continue;
        }
        [segments addObject:segment];
    }
    return segments;
}

/// GitHub-raw canonical form "ghraw:owner/repo/ref/path" for the
/// spellings that serve the same file, or nil when the host/path
/// is not one of them. Owner/repo are case-insensitive on GitHub;
/// ref and path keep their case.
static NSString *LCBatchGitHubRawKey(NSString *host,
                                     NSArray<NSString *> *segments) {
    NSString *owner = nil;
    NSString *repo = nil;
    NSArray<NSString *> *rest = nil;
    if ([host isEqualToString:@"raw.githubusercontent.com"] &&
        segments.count >= 4) {
        owner = segments[0];
        repo = segments[1];
        rest = [segments subarrayWithRange:NSMakeRange(2, segments.count - 2)];
    } else if (([host isEqualToString:@"github.com"] ||
                [host isEqualToString:@"www.github.com"]) &&
               segments.count >= 5 &&
               [segments[2] isEqualToString:@"raw"]) {
        owner = segments[0];
        repo = segments[1];
        rest = [segments subarrayWithRange:NSMakeRange(3, segments.count - 3)];
    } else if (([host isEqualToString:@"cdn.jsdelivr.net"] ||
                [host isEqualToString:@"fastly.jsdelivr.net"] ||
                [host isEqualToString:@"gcore.jsdelivr.net"] ||
                [host isEqualToString:@"testingcf.jsdelivr.net"]) &&
               segments.count >= 4 &&
               [segments[0] isEqualToString:@"gh"]) {
        // /gh/owner/repo@ref/path — without a ref jsDelivr serves
        // its own "latest" resolution, which is not a fixed file,
        // so only the @ref spelling merges.
        NSArray<NSString *> *repoRef =
            [segments[2] componentsSeparatedByString:@"@"];
        if (repoRef.count != 2 || repoRef[0].length == 0 ||
            repoRef[1].length == 0) {
            return nil;
        }
        owner = segments[1];
        repo = repoRef[0];
        NSMutableArray<NSString *> *tail =
            [NSMutableArray arrayWithObject:repoRef[1]];
        [tail addObjectsFromArray:
            [segments subarrayWithRange:NSMakeRange(3, segments.count - 3)]];
        rest = tail;
    } else {
        return nil;
    }
    if (owner.length == 0 || repo.length == 0 || rest.count < 2) {
        return nil;
    }
    if ([repo.lowercaseString hasSuffix:@".git"]) {
        repo = [repo substringToIndex:repo.length - 4];
    }
    // refs/heads/<branch> spells the same ref as the bare branch
    // name in a raw URL. refs/tags/<tag> does not: a branch and a
    // tag can share a name and serve different files, so the tag
    // spelling keeps its refs/tags prefix and stays distinct from
    // both the bare name and the branch spelling.
    if (rest.count >= 4 && [rest[0] isEqualToString:@"refs"] &&
        [rest[1] isEqualToString:@"heads"]) {
        rest = [rest subarrayWithRange:NSMakeRange(2, rest.count - 2)];
    }
    return [NSString stringWithFormat:@"ghraw:%@/%@/%@",
        owner.lowercaseString, repo.lowercaseString,
        [rest componentsJoinedByString:@"/"]];
}

/// YES when the URL carries a port that is not its own scheme's
/// default (http:80 / https:443). https://host:80 and
/// http://host:443 are non-default endpoints and stay distinct.
static BOOL LCBatchHasNonDefaultPort(NSURLComponents *components,
                                     NSString *scheme) {
    if (!components.port) {
        return NO;
    }
    NSInteger port = components.port.integerValue;
    return !(([scheme isEqualToString:@"http"] && port == 80) ||
             ([scheme isEqualToString:@"https"] && port == 443));
}

static BOOL LCBatchHasUserinfo(NSURLComponents *components) {
    return components.percentEncodedUser.length > 0 ||
        components.percentEncodedPassword.length > 0;
}

/// Normalized query for dedupe keys. Items sort by their full
/// spelling only when every key is unique: with a repeated key
/// (?a=1&a=2 vs ?a=2&a=1) the order can be significant to the
/// server, so repeated-key queries keep their original order.
static NSString *LCBatchNormalizedQuery(NSString *query) {
    if (query.length == 0) {
        return nil;
    }
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    BOOL repeatedKey = NO;
    for (NSString *item in [query componentsSeparatedByString:@"&"]) {
        if (item.length == 0) {
            continue;
        }
        NSString *normalized =
            LCBatchNormalizedPercentEncoding(item, NO);
        NSString *key = [normalized componentsSeparatedByString:@"="]
            .firstObject ?: @"";
        if ([keys containsObject:key]) {
            repeatedKey = YES;
        }
        [keys addObject:key];
        [items addObject:normalized];
    }
    if (items.count == 0) {
        return nil;
    }
    if (!repeatedKey) {
        [items sortUsingSelector:@selector(compare:)];
    }
    return [items componentsJoinedByString:@"&"];
}

static NSString *LCBatchCanonicalJSONSourceKey(NSString *value,
                                                NSUInteger depth) {
    NSString *text = LCBatchTrimmed(value);
    if (text.length == 0) {
        return nil;
    }
    // Literal spaces are how some source URLs are copied around;
    // NSURL rejects them, so encode first (existing %20 untouched).
    text = [text stringByReplacingOccurrencesOfString:@" "
                                           withString:@"%20"];
    NSURL *url = [NSURL URLWithString:text];
    NSString *scheme = url.scheme.lowercaseString;
    if (!([scheme isEqualToString:@"http"] ||
          [scheme isEqualToString:@"https"]) ||
        url.host.length == 0) {
        return nil;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components) {
        return nil;
    }
    NSString *host = url.host.lowercaseString;
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    if ([host hasPrefix:@"www."]) {
        host = [host substringFromIndex:4];
    }
    NSArray<NSString *> *segments =
        LCBatchPathSegments(components.percentEncodedPath ?: @"");
    // Proxy-prefixed URL (https://gh-proxy.example/https://…):
    // the embedded URL is the source; the proxy is transport.
    // Only unwrap when the whole path is one embedded http(s) URL
    // AND the outer URL carries nothing of its own: an outer query,
    // userinfo, or non-default port can change what the proxy
    // serves, so those spellings keep their own identity instead
    // of collapsing onto the embedded URL.
    NSString *path = components.percentEncodedPath ?: @"";
    NSString *embedded = [path hasPrefix:@"/"]
        ? [path substringFromIndex:1] : path;
    NSString *embeddedLower = embedded.lowercaseString;
    if (([embeddedLower hasPrefix:@"http://"] ||
         [embeddedLower hasPrefix:@"https://"]) &&
        components.percentEncodedQuery.length == 0 &&
        !LCBatchHasUserinfo(components) &&
        !LCBatchHasNonDefaultPort(components, scheme)) {
        NSString *inner = depth < 4
            ? LCBatchCanonicalJSONSourceKey(embedded, depth + 1)
            : nil;
        if (inner.length) {
            return inner;
        }
    }
    // GitHub-raw / jsDelivr spellings merge only without userinfo
    // or a non-default port: those distinguish the endpoint, and
    // the plain host key below preserves them instead of dropping
    // them into the shared raw key.
    NSString *rawKey = (!LCBatchHasUserinfo(components) &&
                        !LCBatchHasNonDefaultPort(components, scheme))
        ? LCBatchGitHubRawKey(host, segments) : nil;
    if (rawKey.length) {
        // A query on a raw file (cache-buster / token) still
        // distinguishes it, same as any other source URL.
        NSString *query =
            LCBatchNormalizedQuery(components.percentEncodedQuery);
        if (query.length) {
            return [NSString stringWithFormat:@"json:%@?q=%@",
                rawKey, LCBatchQueryHashMarker(query)];
        }
        return [@"json:" stringByAppendingString:rawKey];
    }
    // A bare github.com/owner/repo JSON URL: owner/repo are
    // case-insensitive on GitHub, like the ghraw/github: keys.
    if ([host isEqualToString:@"github.com"] && segments.count == 2) {
        segments = @[segments[0].lowercaseString,
                     segments[1].lowercaseString];
    }
    // Default-port spellings merge onto https; a non-default
    // port is a distinct endpoint and keeps its own scheme
    // (http://host:8080 must not merge with https://host:8080).
    BOOL nonDefaultPort = LCBatchHasNonDefaultPort(components, scheme);
    NSMutableString *key = [NSMutableString stringWithFormat:
        @"json:%@://", nonDefaultPort ? scheme : @"https"];
    NSString *user = components.percentEncodedUser;
    NSString *password = components.percentEncodedPassword;
    if (user.length || password.length) {
        // Hash marker, never plaintext credentials in a
        // persisted/synced identity key.
        NSString *userinfo = password.length
            ? [NSString stringWithFormat:@"%@:%@",
                  LCBatchNormalizedPercentEncoding(user ?: @"", NO),
                  LCBatchNormalizedPercentEncoding(password, NO)]
            : LCBatchNormalizedPercentEncoding(user ?: @"", NO);
        [key appendFormat:@"%@@",
            LCBatchExistingHashMarker(userinfo) ?:
                LCBatchHashMarker(userinfo)];
    }
    [key appendString:host];
    if (nonDefaultPort) {
        [key appendFormat:@":%ld", (long)components.port.integerValue];
    }
    if (segments.count) {
        [key appendFormat:@"/%@", [segments componentsJoinedByString:@"/"]];
    }
    NSString *query =
        LCBatchNormalizedQuery(components.percentEncodedQuery);
    if (query.length) {
        [key appendFormat:@"?q=%@", LCBatchQueryHashMarker(query)];
    }
    return key;
}

NSString *LCUpdaterCanonicalJSONSourceKey(NSString *value) {
    return LCBatchCanonicalJSONSourceKey(value, 0);
}

/// Survivor preference among duplicate spellings of one source:
/// direct https beats direct http beats a proxy spelling, so a
/// merge never keeps the weaker transport just because it was
/// stored first. Lower is better; ties keep the first spelling.
static NSInteger LCBatchSpellingRank(NSString *text) {
    NSURL *url = [NSURL URLWithString:
        [text stringByReplacingOccurrencesOfString:@" "
                                        withString:@"%20"]];
    NSString *scheme = url.scheme.lowercaseString;
    if (!([scheme isEqualToString:@"http"] ||
          [scheme isEqualToString:@"https"])) {
        return 0;
    }
    NSInteger rank = [scheme isEqualToString:@"http"] ? 1 : 0;
    NSString *path = url.path ?: @"";
    NSString *embedded = [path hasPrefix:@"/"]
        ? [path substringFromIndex:1] : path;
    NSString *embeddedLower = embedded.lowercaseString;
    if ([embeddedLower hasPrefix:@"http://"] ||
        [embeddedLower hasPrefix:@"https://"]) {
        rank += 2; // proxy-prefixed: transport, not the source
    }
    return rank;
}

NSArray *LCUpdaterMergedJSONSourceEntries(NSArray *stored, BOOL *changed) {
    NSMutableArray *merged = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *indexByKey =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *rankByKey =
        [NSMutableDictionary dictionary];
    BOOL dropped = NO;
    for (id item in [stored isKindOfClass:[NSArray class]] ? stored : @[]) {
        NSString *key = nil;
        NSString *text = nil;
        if ([item isKindOfClass:[NSString class]]) {
            text = LCBatchTrimmed(item);
            key = LCUpdaterCanonicalJSONSourceKey(text);
            if (!key.length && text.length) {
                // Local-file and other non-http entries: exact
                // repeats merge, distinct entries are preserved.
                key = [@"raw:" stringByAppendingString:text];
            }
        }
        if (key.length) {
            NSNumber *existing = indexByKey[key];
            if (existing) {
                dropped = YES;
                // Keep the first occurrence's position, but let a
                // stronger spelling (https/direct) replace a weaker
                // survivor (http/proxy) in place.
                NSInteger rank = LCBatchSpellingRank(text);
                if (rank < rankByKey[key].integerValue) {
                    merged[existing.unsignedIntegerValue] = item;
                    rankByKey[key] = @(rank);
                }
                continue;
            }
            indexByKey[key] = @(merged.count);
            rankByKey[key] = @(LCBatchSpellingRank(text));
        }
        [merged addObject:item];
    }
    if (changed) {
        *changed = dropped;
    }
    return merged;
}

NSArray *LCUpdaterMergedGitHubRepoEntries(NSArray *stored, BOOL *changed) {
    NSMutableArray *merged = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *indexByKey =
        [NSMutableDictionary dictionary];
    BOOL dropped = NO;
    for (id item in [stored isKindOfClass:[NSArray class]] ? stored : @[]) {
        NSString *key = nil;
        if ([item isKindOfClass:[NSDictionary class]]) {
            id owner = ((NSDictionary *)item)[@"owner"];
            id repo = ((NSDictionary *)item)[@"repo"];
            if ([owner isKindOfClass:[NSString class]] &&
                [repo isKindOfClass:[NSString class]] &&
                LCBatchTrimmed(owner).length &&
                LCBatchTrimmed(repo).length) {
                NSString *repoText = LCBatchTrimmed(repo);
                if ([repoText.lowercaseString hasSuffix:@".git"]) {
                    repoText = [repoText substringToIndex:
                        repoText.length - 4];
                }
                key = [NSString stringWithFormat:@"github:%@/%@",
                    LCBatchTrimmed(owner).lowercaseString,
                    repoText.lowercaseString];
            }
        }
        if (key.length) {
            NSNumber *existing = indexByKey[key];
            if (existing) {
                dropped = YES;
                // The survivor keeps its own fields, but a linked
                // bundle ID / display name recorded only on the
                // dropped duplicate must not be lost in the merge.
                NSDictionary *survivor =
                    merged[existing.unsignedIntegerValue];
                NSMutableDictionary *filled = nil;
                for (NSString *field in @[@"bundleIdentifier",
                                          @"displayName"]) {
                    id kept = survivor[field];
                    id offered = ((NSDictionary *)item)[field];
                    BOOL keptUsable =
                        [kept isKindOfClass:[NSString class]] &&
                        LCBatchTrimmed(kept).length > 0;
                    BOOL offeredUsable =
                        [offered isKindOfClass:[NSString class]] &&
                        LCBatchTrimmed(offered).length > 0;
                    if (!keptUsable && offeredUsable) {
                        if (!filled) {
                            filled = [survivor mutableCopy];
                        }
                        filled[field] = offered;
                    }
                }
                if (filled) {
                    merged[existing.unsignedIntegerValue] = filled;
                }
                continue;
            }
            indexByKey[key] = @(merged.count);
        }
        [merged addObject:item];
    }
    if (changed) {
        *changed = dropped;
    }
    return merged;
}

static NSDictionary<NSString *, NSString *> *LCBatchJSONEntry(NSURL *url) {
    NSString *key = LCUpdaterCanonicalJSONSourceKey(url.absoluteString);
    if (!key.length) {
        return nil;
    }
    return @{
        LCUpdaterSourceEntryKindKey: LCUpdaterSourceEntryKindJSON,
        LCUpdaterSourceEntryValueKey: url.absoluteString,
        LCUpdaterSourceEntryKeyKey: key,
    };
}

NSDictionary<NSString *, NSString *> *LCUpdaterSourceEntryFromString(
    NSString *candidate) {
    NSString *text = LCBatchTrimmed(candidate);
    // Strip list decoration a pasted list may carry.
    while ([text hasPrefix:@"- "] || [text hasPrefix:@"* "] ||
           [text hasPrefix:@"• "]) {
        text = LCBatchTrimmed([text substringFromIndex:2]);
    }
    if (text.length >= 2 &&
        (([text hasPrefix:@"\""] && [text hasSuffix:@"\""]) ||
         ([text hasPrefix:@"'"] && [text hasSuffix:@"'"]) ||
         ([text hasPrefix:@"<"] && [text hasSuffix:@">"]))) {
        text = LCBatchTrimmed([text substringWithRange:
            NSMakeRange(1, text.length - 2)]);
    }
    while ([text hasSuffix:@","] || [text hasSuffix:@";"]) {
        text = LCBatchTrimmed([text substringToIndex:text.length - 1]);
    }
    if (text.length == 0 || [text rangeOfCharacterFromSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:text];
    NSString *scheme = url.scheme.lowercaseString;
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        NSString *host = url.host.lowercaseString;
        if ([host isEqualToString:@"github.com"] ||
            [host isEqualToString:@"www.github.com"]) {
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            for (NSString *part in [url.path componentsSeparatedByString:@"/"]) {
                if (part.length) {
                    [parts addObject:part];
                }
            }
            // A raw file URL is a JSON source, not a repo source.
            if (parts.count >= 5 && [parts[2] isEqualToString:@"raw"]) {
                return LCBatchJSONEntry(url);
            }
            // Only a bare repo URL is a GitHub source; deeper paths
            // (releases, blob, …) are not silently truncated.
            if (parts.count != 2) {
                return nil;
            }
            return LCBatchGitHubEntry(parts[0], parts[1]);
        }
        return LCBatchJSONEntry(url);
    }
    if (scheme.length) {
        return nil; // ftp:, file:, altstore:, … are not batch sources
    }
    NSString *path = text;
    if ([path.lowercaseString hasPrefix:@"github.com/"]) {
        path = [path substringFromIndex:@"github.com/".length];
    } else if ([path.lowercaseString hasPrefix:@"www.github.com/"]) {
        path = [path substringFromIndex:@"www.github.com/".length];
    }
    while ([path hasSuffix:@"/"]) {
        path = [path substringToIndex:path.length - 1];
    }
    NSArray<NSString *> *parts = [path componentsSeparatedByString:@"/"];
    if (parts.count != 2) {
        return nil;
    }
    return LCBatchGitHubEntry(parts[0], parts[1]);
}

NSString *LCUpdaterSourceEntryKey(NSString *kind, NSString *value) {
    NSDictionary<NSString *, NSString *> *entry =
        LCUpdaterSourceEntryFromString(value);
    if (!entry || ![entry[LCUpdaterSourceEntryKindKey] isEqualToString:kind]) {
        return nil;
    }
    return entry[LCUpdaterSourceEntryKeyKey];
}

NSSet<NSString *> *LCUpdaterExistingJSONSourceKeys(
    NSArray<NSString *> *urlStrings) {
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (NSString *value in urlStrings ?: @[]) {
        if (![value isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *text = LCBatchTrimmed(value);
        if (text.length == 0) {
            continue;
        }
        NSString *key = LCUpdaterCanonicalJSONSourceKey(text)
            ?: [@"raw:" stringByAppendingString:text];
        [keys addObject:key];
    }
    return keys;
}

BOOL LCUpdaterJSONSourceIsConfigured(NSString *urlString,
                                     NSSet<NSString *> *existingKeys) {
    NSString *text = LCBatchTrimmed(urlString);
    if (text.length == 0 || existingKeys.count == 0) {
        return NO;
    }
    NSString *key = LCUpdaterCanonicalJSONSourceKey(text)
        ?: [@"raw:" stringByAppendingString:text];
    return [existingKeys containsObject:key];
}

static void LCBatchCollectJSONValue(id value,
                                    NSMutableArray *entries,
                                    NSUInteger *invalidCount,
                                    NSUInteger *truncatedCount,
                                    NSUInteger depth);

static void LCBatchCollectJSONString(NSString *text,
                                     NSMutableArray *entries,
                                     NSUInteger *invalidCount,
                                     NSUInteger *truncatedCount) {
    if (entries.count >= LCUpdaterSourceListMaxEntries) {
        (*truncatedCount)++;
        return;
    }
    NSDictionary *entry = LCUpdaterSourceEntryFromString(text);
    if (entry) {
        [entries addObject:entry];
    } else if (LCBatchTrimmed(text).length) {
        (*invalidCount)++;
    }
}

static void LCBatchCollectJSONDictionary(NSDictionary *dict,
                                         NSMutableArray *entries,
                                         NSUInteger *invalidCount,
                                         NSUInteger *truncatedCount,
                                         NSUInteger depth) {
    // Container shapes first: {sources: [...]}, this plugin's config
    // backup {preferences: {LCAltStoreSourceURLs: [...],
    // LCAppUpdaterGitHubRepos: [{owner, repo}, …]}}, etc.
    NSArray<NSString *> *containerKeys = @[
        @"sources", @"items", @"urls", @"jsonSources", @"gitHubRepos",
        @"githubRepos", @"repos", @"LCAltStoreSourceURLs",
        @"LCAppUpdaterGitHubRepos",
    ];
    BOOL sawContainer = NO;
    for (NSString *key in containerKeys) {
        id value = dict[key];
        if ([value isKindOfClass:[NSArray class]]) {
            sawContainer = YES;
            NSArray *items = (NSArray *)value;
            for (NSUInteger i = 0; i < items.count; i++) {
                if (entries.count >=
                        LCUpdaterSourceListMaxEntries ||
                    *invalidCount >= LCBatchMaxInvalidExamined) {
                    // Early stop like the bare-array path:
                    // count the remainder, don't walk it.
                    *truncatedCount += items.count - i;
                    break;
                }
                LCBatchCollectJSONValue(items[i], entries,
                                        invalidCount,
                                        truncatedCount, depth + 1);
            }
        }
    }
    if ([dict[@"preferences"] isKindOfClass:[NSDictionary class]]) {
        sawContainer = YES;
        LCBatchCollectJSONDictionary(dict[@"preferences"], entries,
                                     invalidCount, truncatedCount,
                                     depth + 1);
    }
    if (sawContainer) {
        return;
    }
    // {owner, repo} must win over the single-entry "repo" key below:
    // that is this plugin's own stored GitHub-repo shape, and reading
    // the bare repo name alone would count it invalid.
    id owner = dict[@"owner"];
    id repo = dict[@"repo"] ?: dict[@"name"];
    if ([owner isKindOfClass:[NSString class]] &&
        [repo isKindOfClass:[NSString class]] &&
        LCBatchTrimmed(owner).length && LCBatchTrimmed(repo).length) {
        LCBatchCollectJSONString(
            [NSString stringWithFormat:@"%@/%@", LCBatchTrimmed(owner),
                                       LCBatchTrimmed(repo)],
            entries, invalidCount, truncatedCount);
        return;
    }
    // Single-entry object shapes.
    for (NSString *key in @[@"url", @"sourceURL", @"sourceUrl", @"link",
                            @"href", @"repo", @"fullName", @"full_name",
                            @"github", @"source"]) {
        id value = dict[key];
        if ([value isKindOfClass:[NSString class]] &&
            LCBatchTrimmed(value).length) {
            LCBatchCollectJSONString(value, entries, invalidCount, truncatedCount);
            return;
        }
    }
    (*invalidCount)++;
}

static void LCBatchCollectJSONValue(id value,
                                    NSMutableArray *entries,
                                    NSUInteger *invalidCount,
                                    NSUInteger *truncatedCount,
                                    NSUInteger depth) {
    // Pasted JSON nesting is attacker-controlled; unbounded
    // recursion here was a stack-overflow on a crafted list.
    if (depth > 32) {
        (*invalidCount)++;
        return;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSArray *array = (NSArray *)value;
        for (NSUInteger i = 0; i < array.count; i++) {
            if (entries.count >= LCUpdaterSourceListMaxEntries ||
                *invalidCount >= LCBatchMaxInvalidExamined) {
                // Remainder unexamined: count it, don't walk it.
                *truncatedCount += array.count - i;
                break;
            }
            LCBatchCollectJSONValue(array[i], entries, invalidCount,
                                        truncatedCount, depth + 1);
        }
    } else if ([value isKindOfClass:[NSString class]]) {
        LCBatchCollectJSONString(value, entries, invalidCount, truncatedCount);
    } else if ([value isKindOfClass:[NSDictionary class]]) {
        LCBatchCollectJSONDictionary(value, entries, invalidCount,
                                     truncatedCount, depth + 1);
    } else if (value && ![value isKindOfClass:[NSNull class]]) {
        (*invalidCount)++;
    }
}

LCUpdaterSourceListParseResult *LCUpdaterParseSourceListText(NSString *text) {
    LCUpdaterSourceListParseResult *result =
        [[LCUpdaterSourceListParseResult alloc] init];
    NSMutableArray *entries = [NSMutableArray array];
    NSUInteger invalid = 0;
    NSUInteger truncated = 0;
    NSString *trimmed = LCBatchTrimmed(text);
    if (trimmed.length > LCBatchMaxTextLength) {
        // Count the unexamined tail in lines (lower bound,
        // see truncatedCount) without materializing it, and
        // never cut a surrogate pair in half.
        NSUInteger cut = LCBatchMaxTextLength;
        unichar before = [trimmed characterAtIndex:cut - 1];
        unichar after = [trimmed characterAtIndex:cut];
        if (before >= 0xD800 && before <= 0xDBFF &&
            after >= 0xDC00 && after <= 0xDFFF) {
            cut--;
        }
        // Lines starting in the tail: one per newline
        // sequence that is not the final character.
        NSRange tail = NSMakeRange(cut, trimmed.length - cut);
        NSCharacterSet *newlines =
            [NSCharacterSet newlineCharacterSet];
        while (tail.length) {
            NSRange hit = [trimmed rangeOfCharacterFromSet:newlines
                                                   options:0
                                                     range:tail];
            if (hit.location == NSNotFound) {
                break;
            }
            NSUInteger next = NSMaxRange(hit);
            if ([trimmed characterAtIndex:hit.location] == '\r' &&
                next < trimmed.length &&
                [trimmed characterAtIndex:next] == '\n') {
                next++;
            }
            if (next < trimmed.length) {
                truncated++;
            }
            tail = NSMakeRange(next, trimmed.length - next);
        }
        if (!truncated) {
            truncated = 1;
        }
        trimmed = [trimmed substringToIndex:cut];
    }
    if (trimmed.length == 0) {
        result.entries = @[];
        result.invalidCount = 0;
        result.truncatedCount = truncated;
        return result;
    }
    if ([trimmed hasPrefix:@"["] || [trimmed hasPrefix:@"{"]) {
        id json = [NSJSONSerialization JSONObjectWithData:
            [trimmed dataUsingEncoding:NSUTF8StringEncoding]
            options:0 error:nil];
        if ([json isKindOfClass:[NSArray class]] ||
            [json isKindOfClass:[NSDictionary class]]) {
            LCBatchCollectJSONValue(json, entries, &invalid,
                                    &truncated, 0);
            result.entries = entries;
            result.invalidCount = invalid;
            result.truncatedCount = truncated;
            return result;
        }
        // Not actually JSON: fall through to plain-token parsing so a
        // pasted fragment still yields its valid lines.
    }
    // Line-based so #-comments (whole-line and trailing) and list
    // decoration ("- https://…") are dropped as units instead of
    // their words counting as invalid entries.
    NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:
        @" \t,;"];
    NSArray<NSString *> *lines =
        [trimmed componentsSeparatedByCharactersInSet:
            [NSCharacterSet newlineCharacterSet]];
    for (NSUInteger lineIndex = 0; lineIndex < lines.count;
         lineIndex++) {
        NSString *rawLine = lines[lineIndex];
        if (entries.count >= LCUpdaterSourceListMaxEntries ||
            invalid >= LCBatchMaxInvalidExamined) {
            // Remaining unexamined lines (lower bound).
            truncated += lines.count - lineIndex;
            break;
        }
        NSString *line = LCBatchTrimmed(rawLine);
        if (line.length == 0 || [line hasPrefix:@"#"]) {
            continue;
        }
        for (NSString *token in
                 [line componentsSeparatedByCharactersInSet:separators]) {
            NSString *item = LCBatchTrimmed(token);
            if (item.length == 0) {
                continue;
            }
            if ([item hasPrefix:@"#"]) {
                break; // trailing comment: rest of the line is prose
            }
            if ([item isEqualToString:@"-"] || [item isEqualToString:@"*"] ||
                [item isEqualToString:@"•"]) {
                continue; // list bullet, entry follows as next token
            }
            LCBatchCollectJSONString(item, entries, &invalid,
                                    &truncated);
        }
    }
    result.entries = entries;
    result.invalidCount = invalid;
    result.truncatedCount = truncated;
    return result;
}

LCUpdaterSourceListClassification *LCUpdaterClassifySourceEntries(
    NSArray<NSDictionary<NSString *, NSString *> *> *entries,
    NSSet<NSString *> *existingKeys) {
    LCUpdaterSourceListClassification *result =
        [[LCUpdaterSourceListClassification alloc] init];
    NSMutableArray *fresh = [NSMutableArray array];
    NSMutableSet<NSString *> *seen =
        [NSMutableSet setWithSet:existingKeys ?: [NSSet set]];
    NSUInteger duplicates = 0;
    for (NSDictionary *entry in entries ?: @[]) {
        NSString *key = entry[LCUpdaterSourceEntryKeyKey];
        if (!key.length || [seen containsObject:key]) {
            duplicates++;
            continue;
        }
        [seen addObject:key];
        [fresh addObject:entry];
    }
    result.addedEntries = fresh;
    result.duplicateCount = duplicates;
    return result;
}

NSString *LCUpdaterSourceListExportText(NSArray<NSString *> *jsonSourceURLs,
                                        NSArray<NSString *> *gitHubFullNames) {
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    for (NSString *url in jsonSourceURLs ?: @[]) {
        if ([url isKindOfClass:[NSString class]] && LCBatchTrimmed(url).length) {
            [values addObject:LCBatchTrimmed(url)];
        }
    }
    for (NSString *fullName in gitHubFullNames ?: @[]) {
        if ([fullName isKindOfClass:[NSString class]] &&
            LCBatchTrimmed(fullName).length) {
            [values addObject:LCBatchTrimmed(fullName)];
        }
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:values
        options:NSJSONWritingPrettyPrinted error:nil];
    NSString *text = data
        ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
        : nil;
    return text ?: [values componentsJoinedByString:@"\n"];
}

LCUpdaterAutoLinkPlan *LCUpdaterPlanAutoLinks(
    NSArray<NSString *> *unmatchedBundleIdentifiers,
    NSArray<NSDictionary *> *candidates,
    NSSet<NSString *> *alreadyLinkedBundleIdentifiers) {
    LCUpdaterAutoLinkPlan *plan = [[LCUpdaterAutoLinkPlan alloc] init];
    NSMutableSet<NSString *> *linked = [NSMutableSet set];
    for (NSString *bundleID in alreadyLinkedBundleIdentifiers ?: [NSSet set]) {
        // Bundle IDs compare trimmed: a padded ID from a source or
        // a stored binding is the same app, never a distinct one.
        NSString *trimmed = LCBatchTrimmed(bundleID);
        if (trimmed.length) {
            [linked addObject:trimmed.lowercaseString];
        }
    }
    // bundleID (lowercase) -> {candidateKey -> binding}
    NSMutableDictionary<NSString *, NSMutableDictionary *> *byBundle =
        [NSMutableDictionary dictionary];
    for (NSDictionary *candidate in candidates ?: @[]) {
        if (![candidate isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *bundleID = LCBatchTrimmed(candidate[@"bundleID"]);
        NSString *key = candidate[@"key"];
        id binding = candidate[@"binding"];
        if (!bundleID.length ||
            ![key isKindOfClass:[NSString class]] || !key.length ||
            ![binding isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *lower = bundleID.lowercaseString;
        NSMutableDictionary *distinct = byBundle[lower];
        if (!distinct) {
            distinct = [NSMutableDictionary dictionary];
            byBundle[lower] = distinct;
        }
        if (!distinct[key]) {
            distinct[key] = binding;
        }
    }
    NSMutableArray *links = [NSMutableArray array];
    NSMutableSet<NSString *> *counted = [NSMutableSet set];
    for (NSString *rawBundleID in unmatchedBundleIdentifiers ?: @[]) {
        NSString *bundleID = LCBatchTrimmed(rawBundleID);
        if (!bundleID.length) {
            continue;
        }
        NSString *lower = bundleID.lowercaseString;
        if ([counted containsObject:lower]) {
            continue; // same app listed twice counts once
        }
        [counted addObject:lower];
        if ([linked containsObject:lower]) {
            plan.alreadyLinkedCount++;
            continue;
        }
        NSDictionary *distinct = byBundle[lower];
        if (distinct.count == 0) {
            plan.noMatchCount++;
        } else if (distinct.count > 1) {
            plan.ambiguousCount++;
        } else {
            [links addObject:@{
                @"bundleID": bundleID,
                @"binding": distinct.allValues.firstObject,
            }];
        }
    }
    plan.links = links;
    return plan;
}

static NSString *LCBatchIgnoredAppKey(id key) {
    if (![key isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [(NSString *)key
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed.lowercaseString : nil;
}

static NSString *LCBatchIgnoredAppName(id entry) {
    if ([entry isKindOfClass:[NSString class]]) {
        NSString *name = [(NSString *)entry
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return name.length ? name : nil;
    }
    if ([entry isKindOfClass:[NSDictionary class]]) {
        id name = entry[@"appName"];
        if ([name isKindOfClass:[NSString class]]) {
            NSString *trimmed = [(NSString *)name
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            return trimmed.length ? trimmed : nil;
        }
    }
    return nil;
}

NSDictionary<NSString *, NSDictionary *> *
LCUpdaterMergedIgnoredApps(NSDictionary *current, NSDictionary *legacy) {
    NSMutableDictionary *merged = [NSMutableDictionary dictionary];
    // Legacy first so a current per-app entry wins on conflict.
    for (id key in legacy ?: @{}) {
        NSString *bundleID = LCBatchIgnoredAppKey(key);
        id entry = legacy[key];
        // Old records only counted with a version; anything else
        // was ignored by the old reader and must not resurrect.
        BOOL valid = [entry isKindOfClass:[NSDictionary class]] &&
            [entry[@"version"] isKindOfClass:[NSString class]] &&
            [(NSString *)entry[@"version"] length] > 0;
        if (!bundleID.length || !valid) {
            continue;
        }
        NSString *name = LCBatchIgnoredAppName(entry);
        merged[bundleID] = name.length ? @{@"appName": name} : @{};
    }
    for (id key in current ?: @{}) {
        NSString *bundleID = LCBatchIgnoredAppKey(key);
        id entry = current[key];
        if (!bundleID.length ||
            (![entry isKindOfClass:[NSDictionary class]] &&
             ![entry isKindOfClass:[NSString class]])) {
            continue;
        }
        NSString *name = LCBatchIgnoredAppName(entry);
        merged[bundleID] = name.length ? @{@"appName": name} : @{};
    }
    if (merged.count > 1000) {
        // Write cap (deterministic: sorted keys keep the
        // first 1000; entries carry no timestamp to rank
        // by). Current entries already won over legacy
        // above, so truncation never resurrects a legacy
        // spelling over a current one for a kept key.
        NSArray<NSString *> *ranked =
            [merged.allKeys sortedArrayUsingSelector:
                @selector(compare:)];
        for (NSString *key in
             [ranked subarrayWithRange:
                 NSMakeRange(1000, ranked.count - 1000)]) {
            [merged removeObjectForKey:key];
        }
    }
    return merged;
}

NSString *LCUpdaterUpdateSetFingerprint(NSArray<NSString *> *identifiers) {
    NSMutableSet<NSString *> *unique = [NSMutableSet set];
    for (NSString *identifier in identifiers ?: @[]) {
        if ([identifier isKindOfClass:[NSString class]] && identifier.length) {
            [unique addObject:identifier];
        }
    }
    NSArray<NSString *> *sorted =
        [unique.allObjects sortedArrayUsingSelector:@selector(compare:)];
    // Length-prefixed: a newline join let {"a\nb"} collide
    // with {"a", "b"} and suppress a real notification.
    NSMutableString *fingerprint = [NSMutableString string];
    for (NSString *identifier in sorted) {
        [fingerprint appendFormat:@"%lu:%@",
            (unsigned long)identifier.length, identifier];
    }
    return fingerprint;
}

BOOL LCUpdaterShouldNotifyUpdateSet(BOOL enabled,
                                    NSArray<NSString *> *identifiers,
                                    NSString *lastNotifiedFingerprint) {
    if (!enabled) {
        return NO;
    }
    NSString *fingerprint = LCUpdaterUpdateSetFingerprint(identifiers);
    if (fingerprint.length == 0) {
        return NO;
    }
    return ![fingerprint isEqualToString:lastNotifiedFingerprint ?: @""];
}
