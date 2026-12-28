// LCAppUpdater — badge aggregation policy. See the header.

#import "LCUpdaterBadgePolicy.h"

// Own-repo identity, single source for every spelling below.
// Lowercase: all comparisons run on lowercased components.
static NSString * const kSelfRepoOwner = @"rainhuih";
static NSString * const kSelfRepoName = @"lcappupdater";
static NSString * const kSelfRepoFullName = @"rainhuih/lcappupdater";
static NSString * const kSelfPagesHost = @"rainhuih.github.io";
static NSString * const kSelfDylibName = @"lcappupdater.dylib";

@implementation LCUpdaterBadgePolicyEntry
@end

BOOL LCUpdaterBadgeEntryIsStale(LCUpdaterBadgePolicyEntry *entry) {
    if (!entry.currentFingerprint) {
        return YES;
    }
    return entry.resultFingerprint.length &&
        ![entry.resultFingerprint isEqualToString:entry.currentFingerprint];
}

BOOL LCUpdaterBadgeKeyIsSelfPlugin(NSString *relativePath,
                                   NSString *ownRelativePath) {
    if (![relativePath isKindOfClass:[NSString class]]) {
        return NO;
    }
    // Any load location is us: legacy Tweaks root,
    // UIAddOns or global/ (new LC). With several copies
    // on disk the non-loaded ones must not double-count.
    NSString *lower = relativePath.lowercaseString;
    if ([lower hasSuffix:@".disabled"]) {
        lower = [lower substringToIndex:
            lower.length - @".disabled".length];
    }
    if ([lower isEqualToString:kSelfDylibName] ||
        [lower isEqualToString:
            [@"uiaddons/" stringByAppendingString:
                kSelfDylibName]] ||
        [lower isEqualToString:
            [@"global/" stringByAppendingString:
                kSelfDylibName]]) {
        return YES;
    }
    if ([ownRelativePath isKindOfClass:[NSString class]] &&
        ownRelativePath.length) {
        // Case-insensitive, like the branch above and
        // LCUpdaterTweakPathByStrippingDisabled: a cached
        // key whose spelling drifted in case (including a
        // ".DISABLED" suffix) still names this plugin, and
        // counting it double-counts the self-update in the
        // badge.
        return [relativePath caseInsensitiveCompare:
                    ownRelativePath] == NSOrderedSame ||
            [relativePath caseInsensitiveCompare:
                [ownRelativePath stringByAppendingString:
                    @".disabled"]] == NSOrderedSame;
    }
    return NO;
}

BOOL LCUpdaterIsSelfPluginRelativePath(NSString *relativePath,
                                       NSString *ownRelativePath) {
    if (!relativePath.length ||
        !LCUpdaterBadgeKeyIsSelfPlugin(relativePath, ownRelativePath)) {
        return NO;
    }
    NSString *base = relativePath.lastPathComponent.lowercaseString;
    return [base isEqualToString:kSelfDylibName] ||
        [base isEqualToString:[kSelfDylibName stringByAppendingString:@".disabled"]];
}

/// Percent-decoded, lowercased path components of a source URL,
/// with dot segments normalized away. Parsing host + path
/// (instead of substring-matching the raw string) is what
/// closes the spellings that used to bypass the self-plugin
/// exclusion: an explicit port (github.com:443/…),
/// percent-encoded owner/repo (%52ainHuih/…), a trailing-dot
/// host (github.com./… is the same DNS name), one leading
/// "www." label (www.raw.githubusercontent.com/…,
/// www.api.github.com/…), dot segments
/// (github.com/./RainHuih/…, github.com/foo/../RainHuih/…,
/// and their %2e spellings, which percent-decoding turns
/// into "." / ".." components), and the raw/jsDelivr/
/// statically/githack mirrors and the GitHub Pages site of
/// the repo. A schemeless "github.com/owner/repo" still
/// parses. `outDecodedPath` returns the decoded path itself
/// for the embedded-URL (proxy prefix) check below.
static NSArray<NSString *> *LCUpdaterDecodedPathComponents(
    NSString *urlString, NSString **outHost,
    NSString **outDecodedPath) {
    NSString *text = [urlString
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) {
        if (outHost) {
            *outHost = @"";
        }
        if (outDecodedPath) {
            *outDecodedPath = @"";
        }
        return @[];
    }
    NSURL *url = [NSURL URLWithString:text];
    if (!url.host.length && ![text containsString:@"://"]) {
        url = [NSURL URLWithString:
            [@"https://" stringByAppendingString:text]];
    }
    if (outHost) {
        NSString *host = url.host.lowercaseString ?: @"";
        // A trailing dot is the DNS root label: github.com.
        // resolves exactly like github.com, so it must not
        // slip past the host comparisons below.
        while ([host hasSuffix:@"."]) {
            host = [host substringToIndex:host.length - 1];
        }
        // One leading "www." label is the same site
        // (www.github.com, www.raw.githubusercontent.com,
        // www.api.github.com, www.rainhuih.github.io, …).
        // Exactly one: www.www.github.com is a different
        // host and must not normalize into github.com.
        if ([host hasPrefix:@"www."]) {
            host = [host substringFromIndex:@"www.".length];
        }
        *outHost = host;
    }
    NSString *path = url.path ?: @"";
    NSString *decoded =
        [path stringByRemovingPercentEncoding] ?: path;
    if (outDecodedPath) {
        *outDecodedPath = decoded;
    }
    NSMutableArray<NSString *> *components = [NSMutableArray array];
    for (NSString *component in
         [decoded componentsSeparatedByString:@"/"]) {
        NSString *lower = component.lowercaseString;
        if (!lower.length || [lower isEqualToString:@"."]) {
            continue;
        }
        if ([lower isEqualToString:@".."]) {
            // Dot-segment resolution: ".." pops the previous
            // component (and is dropped at the root), exactly
            // as the server resolving this URL would.
            if (components.count) {
                [components removeLastObject];
            }
            continue;
        }
        [components addObject:lower];
    }
    return components;
}

/// The http(s) URL embedded in a proxy-prefixed path
/// (https://gh-proxy.example/https://github.com/owner/repo,
/// its percent-encoded spelling, or the single-slash
/// https:/github.com/… a proxy collapsed), or nil. The
/// decoded path is searched, so %3A%2F%2F spellings are
/// found too. The embedded URL is strictly shorter than the
/// outer string, so recursing on it terminates; nested
/// proxies recurse level by level.
static NSString *LCUpdaterEmbeddedURLInPath(NSString *decodedPath) {
    NSString *lower = decodedPath.lowercaseString ?: @"";
    NSRange best = NSMakeRange(NSNotFound, 0);
    BOOL singleSlash = NO;
    for (NSString *scheme in @[@"https://", @"http://",
                               @"https:/", @"http:/"]) {
        NSRange found = [lower rangeOfString:scheme];
        if (found.location == NSNotFound) {
            continue;
        }
        // The single-slash forms also match the head of the
        // double-slash forms; only count them when the next
        // character is not another slash.
        if ([scheme hasSuffix:@":/"] &&
            ![scheme hasSuffix:@"://"]) {
            NSUInteger next = found.location + found.length;
            if (next < lower.length &&
                [lower characterAtIndex:next] == '/') {
                continue;
            }
        }
        if (best.location == NSNotFound ||
            found.location < best.location) {
            best = found;
            singleSlash = ![scheme hasSuffix:@"://"];
        }
    }
    if (best.location == NSNotFound) {
        return nil;
    }
    NSString *embedded =
        [decodedPath substringFromIndex:best.location];
    if (singleSlash) {
        // https:/github.com/… -> https://github.com/…
        NSUInteger slash = best.length;
        embedded = [[embedded substringToIndex:slash]
            stringByAppendingString:
                [@"/" stringByAppendingString:
                    [embedded substringFromIndex:slash]]];
    }
    return embedded;
}

/// Repo path component, normalized: a jsDelivr "@version"
/// suffix and a ".git" suffix are not part of the repo name;
/// anything else (LCAppUpdater2, LCAppUpdater.json) is a
/// different repo and must not match.
static NSString *LCUpdaterNormalizedRepoComponent(
    NSString *component) {
    NSString *repo = component ?: @"";
    NSRange at = [repo rangeOfString:@"@"];
    if (at.location != NSNotFound) {
        repo = [repo substringToIndex:at.location];
    }
    if ([repo hasSuffix:@".git"]) {
        repo = [repo substringToIndex:repo.length - 4];
    }
    return repo;
}

static BOOL LCUpdaterComponentsNameSelfRepo(
    NSArray<NSString *> *components, NSUInteger ownerIndex) {
    if (components.count <= ownerIndex + 1) {
        return NO;
    }
    return [components[ownerIndex]
               isEqualToString:kSelfRepoOwner] &&
        [LCUpdaterNormalizedRepoComponent(
             components[ownerIndex + 1])
            isEqualToString:kSelfRepoName];
}

/// The URLs embedded in the query of a known CORS-proxy
/// spelling: allorigins (?url=) and codetabs (?quest=)
/// fetch the embedded URL server-side, so
/// https://api.allorigins.win/raw?url=<encoded raw URL of
/// the plugin's own repo> IS the plugin's source, laundered
/// through the proxy host. Only the documented proxy
/// host + parameter pairs are examined — a ?url= parameter
/// on any other host (a tracker, a redirector, the source
/// server's own parameter, a lookalike
/// api.allorigins.win.evil.example) proves nothing about
/// where the payload comes from and must not flag a
/// legitimate source as the plugin. `host` is the already
/// normalized host (lowercased, trailing dots and one
/// leading "www." stripped). The value is percent-decoded
/// exactly once by NSURLComponents, matching the one
/// decode the proxy itself performs: an encoded raw URL
/// unwraps to the raw URL, while a double-encoded value
/// unwraps to a still-encoded non-URL the proxy cannot
/// fetch as the repo, and correctly does not match.
/// Codetabs also accepts the embedded URL unencoded
/// (?quest=https://raw.githubusercontent.com/…); the
/// query-item value carries it verbatim either way.
///
/// Every duplicate parameter value is returned, not just
/// the first: proxy stacks disagree on whether the first
/// or the last duplicate wins, so an innocuous first
/// ?url= must not shield a self-repo second one (or vice
/// versa) — any match flags the source.
///
/// Each value is normalized the way the WHATWG URL parser
/// the proxy fetches with would read it, before recursing:
/// ASCII TAB/CR/LF are removed anywhere in the string and
/// a backslash is a slash for special (http/https)
/// schemes; leading/trailing C0 controls or spaces are
/// stripped; and a special-scheme prefix (https:/http:
/// followed by any run of slashes, including none — so
/// https:github.com/…, https:/github.com/… and
/// https:///github.com/… alike, triple-backslash spellings
/// included once backslashes read as slashes) is
/// canonicalized to scheme://. Without this, spellings
/// like ?url=https%3A%5C%5Cgithub.com%5CRainHuih%5C…,
/// an embedded host/owner split by %09/%0A, a %01-prefixed
/// embedded URL, or https:github.com/… fetch the plugin's
/// own repo through the proxy while NSURL parsing of the
/// embedded value does not recognize it.
static NSString *LCUpdaterWHATWGNormalizedEmbeddedURL(
    NSString *value) {
    NSString *stripped = [[value
        componentsSeparatedByCharactersInSet:
            [NSCharacterSet
                characterSetWithCharactersInString:
                    @"\t\r\n"]]
        componentsJoinedByString:@""];
    NSString *normalized = [stripped
        stringByReplacingOccurrencesOfString:@"\\"
                                  withString:@"/"];
    // Leading/trailing C0 control or space (U+0000–U+0020).
    NSUInteger start = 0;
    NSUInteger end = normalized.length;
    while (start < end &&
           [normalized characterAtIndex:start] <= 0x20) {
        start++;
    }
    while (end > start &&
           [normalized characterAtIndex:end - 1] <= 0x20) {
        end--;
    }
    if (start > 0 || end < normalized.length) {
        normalized = [normalized
            substringWithRange:NSMakeRange(start, end - start)];
    }
    // Special-scheme prefix: https:/http: (any case) plus
    // any run of slashes, including zero, is scheme:// —
    // the authority follows the slashes, however many the
    // spelling carried. Anchored at the start, so a scheme
    // appearing later in the value is untouched here (the
    // path-embedded recursion handles those spellings).
    NSString *lower = normalized.lowercaseString;
    for (NSString *scheme in @[@"https", @"http"]) {
        NSString *prefix =
            [scheme stringByAppendingString:@":"];
        if (![lower hasPrefix:prefix]) {
            continue;
        }
        NSUInteger rest = prefix.length;
        while (rest < normalized.length &&
               [normalized characterAtIndex:rest] == '/') {
            rest++;
        }
        return [NSString stringWithFormat:@"%@://%@",
            scheme, [normalized substringFromIndex:rest]];
    }
    return normalized;
}

static NSArray<NSString *> *LCUpdaterQueryEmbeddedProxyURLs(
    NSString *urlString, NSString *host) {
    NSString *parameter = nil;
    if ([host isEqualToString:@"allorigins.win"] ||
        [host isEqualToString:@"api.allorigins.win"] ||
        [host isEqualToString:@"corsproxy.io"] ||
        [host isEqualToString:@"api.cors.lol"]) {
        parameter = @"url";
    } else if ([host isEqualToString:@"codetabs.com"] ||
               [host isEqualToString:@"api.codetabs.com"]) {
        parameter = @"quest";
    }
    if (!parameter) {
        return @[];
    }
    NSString *text = [urlString
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) {
        return @[];
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithString:text];
    if (!components.host.length &&
        ![text containsString:@"://"]) {
        components = [NSURLComponents componentsWithString:
            [@"https://" stringByAppendingString:text]];
    }
    NSMutableArray<NSString *> *embedded =
        [NSMutableArray array];
    for (NSURLQueryItem *item in components.queryItems ?: @[]) {
        if (![item.name isEqualToString:parameter] ||
            !item.value.length) {
            continue;
        }
        // WHATWG normalization (see above) before recursing.
        NSString *normalized =
            LCUpdaterWHATWGNormalizedEmbeddedURL(item.value);
        if (normalized.length) {
            [embedded addObject:normalized];
        }
    }
    return embedded;
}

static BOOL LCUpdaterAppMatchIsSelfPluginAtDepth(
    NSString *gitHubFullName, NSString *sourceURLString,
    NSUInteger depth);

BOOL LCUpdaterAppMatchIsSelfPlugin(NSString *gitHubFullName,
                                   NSString *sourceURLString) {
    return LCUpdaterAppMatchIsSelfPluginAtDepth(
        gitHubFullName, sourceURLString, 0);
}

static BOOL LCUpdaterAppMatchIsSelfPluginAtDepth(
    NSString *gitHubFullName, NSString *sourceURLString,
    NSUInteger depth) {
    // Embedded URLs (path- or query-embedded) are strictly
    // shorter than the spelling embedding them, so recursion
    // terminates on its own; the depth cap is belt-and-braces
    // against a crafted nesting chain.
    if (depth > 8) {
        return NO;
    }
    NSString *repo = [gitHubFullName stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if ([repo isEqualToString:kSelfRepoFullName] ||
        [repo isEqualToString:[kSelfRepoFullName stringByAppendingString:@".git"]]) {
        return YES;
    }
    NSString *host = nil;
    NSString *decodedPath = nil;
    NSArray<NSString *> *components =
        LCUpdaterDecodedPathComponents(sourceURLString, &host,
                                       &decodedPath);
    BOOL direct = NO;
    // >= 1, not 2: the GitHub Pages spelling names the repo
    // in the first (possibly only) component. The owner/repo
    // branches still require their second component via
    // LCUpdaterComponentsNameSelfRepo.
    if (host.length && components.count >= 1) {
        if ([host isEqualToString:@"github.com"] ||
            [host isEqualToString:@"raw.githubusercontent.com"] ||
            [host isEqualToString:@"raw.github.com"] ||
            [host isEqualToString:@"codeload.github.com"] ||
            [host isEqualToString:@"raw.githack.com"] ||
            [host isEqualToString:@"rawcdn.githack.com"]) {
            // /<owner>/<repo>/… (host already www.-stripped)
            direct = LCUpdaterComponentsNameSelfRepo(components, 0);
        } else if ([host isEqualToString:@"api.github.com"]) {
            // /repos/<owner>/<repo>/…
            direct = [components[0] isEqualToString:@"repos"] &&
                LCUpdaterComponentsNameSelfRepo(components, 1);
        } else if ([host isEqualToString:@"cdn.jsdelivr.net"] ||
                   [host hasSuffix:@".jsdelivr.net"] ||
                   [host isEqualToString:@"cdn.statically.io"]) {
            // /gh/<owner>/<repo>@<version>/… — statically's
            // /gl/ (GitLab) and /npm/ forms are other
            // registries and never match.
            direct = [components[0] isEqualToString:@"gh"] &&
                LCUpdaterComponentsNameSelfRepo(components, 1);
        } else if ([host isEqualToString:kSelfPagesHost]) {
            // GitHub Pages project site: /<repo>/… with the
            // owner in the host. Bare /LCAppUpdater and any
            // path under it; LCAppUpdater2 is another project.
            direct = [LCUpdaterNormalizedRepoComponent(components[0])
                isEqualToString:kSelfRepoName];
        }
    }
    if (direct) {
        return YES;
    }
    // Proxy-prefixed spelling: the real source URL is
    // embedded in this URL's path
    // (https://gh-proxy.example/https://github.com/…).
    // Recurse on it so the proxy host cannot launder the
    // plugin's own repo past the exclusion.
    NSString *embedded = LCUpdaterEmbeddedURLInPath(decodedPath);
    if (embedded.length &&
        LCUpdaterAppMatchIsSelfPluginAtDepth(nil, embedded,
                                            depth + 1)) {
        return YES;
    }
    // Query-embedded proxy spelling (allorigins ?url=,
    // codetabs ?quest=): recurse on every embedded URL
    // the same way — including a proxy nested inside a
    // proxy, whose embedded value is itself a
    // query-embedded spelling examined at the next level.
    // Any duplicate value naming the self repo flags it.
    for (NSString *queryEmbedded in
         LCUpdaterQueryEmbeddedProxyURLs(sourceURLString,
                                         host)) {
        if (LCUpdaterAppMatchIsSelfPluginAtDepth(
                nil, queryEmbedded, depth + 1)) {
            return YES;
        }
    }
    return NO;
}

@implementation LCUpdaterSourceIdentity
+ (instancetype)identityWithGitHubFullName:(NSString *)gitHubFullName
                         sourceURLString:(NSString *)sourceURLString {
    LCUpdaterSourceIdentity *identity =
        [[LCUpdaterSourceIdentity alloc] init];
    identity.gitHubFullName = gitHubFullName;
    identity.sourceURLString = sourceURLString;
    return identity;
}
@end

BOOL LCUpdaterAnySourceIdentityIsSelfPlugin(
    NSArray<LCUpdaterSourceIdentity *> *identities) {
    for (id entry in identities ?: @[]) {
        if (![entry isKindOfClass:[LCUpdaterSourceIdentity class]]) {
            continue;
        }
        LCUpdaterSourceIdentity *identity =
            (LCUpdaterSourceIdentity *)entry;
        if (LCUpdaterAppMatchIsSelfPlugin(identity.gitHubFullName,
                                          identity.sourceURLString)) {
            return YES;
        }
    }
    return NO;
}

NSUInteger LCUpdaterBadgeTweakUpdateCount(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries,
    NSString *ownRelativePath) {
    NSUInteger count = 0;
    for (LCUpdaterBadgePolicyEntry *entry in entries) {
        if (!entry.available || entry.disabled ||
            LCUpdaterBadgeKeyIsSelfPlugin(entry.relativePath, ownRelativePath) ||
            LCUpdaterBadgeEntryIsStale(entry)) {
            continue;
        }
        count++;
    }
    return count;
}

NSArray<NSString *> *LCUpdaterBadgeStaleKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *entries) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (LCUpdaterBadgePolicyEntry *entry in entries) {
        if (LCUpdaterBadgeEntryIsStale(entry)) {
            [keys addObject:entry.relativePath];
        }
    }
    return keys;
}

NSArray<NSString *> *LCUpdaterBadgeMergeStoreKeys(
    NSArray<LCUpdaterBadgePolicyEntry *> *freshEntries) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (LCUpdaterBadgePolicyEntry *entry in freshEntries) {
        if (!LCUpdaterBadgeEntryIsStale(entry)) {
            [keys addObject:entry.relativePath];
        }
    }
    return keys;
}

BOOL LCUpdaterBadgeShouldNotifyAfterPrune(NSArray<NSString *> *staleKeys) {
    return staleKeys.count > 0;
}

void LCUpdaterBadgePollTargetIdentity(
    NSString *actualVersion,
    NSString *actualBuild,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString **outVersion,
    NSString **outBuild) {
    NSString *actual = [actualVersion isKindOfClass:[NSString class]]
        ? [actualVersion stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    if (actual.length) {
        NSString *build = [actualBuild isKindOfClass:[NSString class]]
            ? [actualBuild stringByTrimmingCharactersInSet:
                  [NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : nil;
        if (outVersion) { *outVersion = actual; }
        if (outBuild) { *outBuild = build.length ? build : nil; }
        return;
    }
    if (outVersion) { *outVersion = declaredVersion; }
    if (outBuild) { *outBuild = declaredBuild; }
}

NSString *LCUpdaterTweakPathByStrippingDisabled(NSString *relativePath) {
    NSString *path = relativePath ?: @"";
    if ([path.lowercaseString hasSuffix:@".disabled"]) {
        path = [path substringToIndex:path.length - @".disabled".length];
    }
    return path;
}

NSString *LCUpdaterTweakUpdateIdentifier(NSString *relativePath,
                                         NSString *version,
                                         NSString *sha256) {
    NSString *path =
        LCUpdaterTweakPathByStrippingDisabled(relativePath);
    NSString *trimmedVersion = [(version ?: @"")
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *trimmedSHA = [[(sha256 ?: @"")
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        lowercaseString];
    NSArray<NSString *> *components =
        @[path, trimmedVersion, trimmedSHA];
    NSCharacterSet *special = [NSCharacterSet
        characterSetWithCharactersInString:@"%|\n\r"];
    BOOL escape = NO;
    for (NSString *component in components) {
        if ([component rangeOfCharacterFromSet:special].location !=
            NSNotFound) {
            escape = YES;
            break;
        }
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *component in components) {
        NSString *part = component;
        if (escape) {
            part = [part stringByReplacingOccurrencesOfString:@"%"
                                                   withString:@"%25"];
            part = [part stringByReplacingOccurrencesOfString:@"|"
                                                   withString:@"%7C"];
            part = [part stringByReplacingOccurrencesOfString:@"\n"
                                                   withString:@"%0A"];
            part = [part stringByReplacingOccurrencesOfString:@"\r"
                                                   withString:@"%0D"];
        }
        [parts addObject:part];
    }
    return [NSString stringWithFormat:@"tweak:%@",
        [parts componentsJoinedByString:@"|"]];
}

NSString *LCUpdaterTweakUpdateIdentifierPath(NSString *identifier) {
    if (![identifier isKindOfClass:[NSString class]] ||
        ![identifier hasPrefix:@"tweak:"]) {
        return nil;
    }
    NSString *rest = [identifier substringFromIndex:@"tweak:".length];
    NSString *path =
        [rest componentsSeparatedByString:@"|"].firstObject ?: @"";
    // Unescape in an order that cannot manufacture new
    // escapes: %7C/%0A/%0D first (a literal "%7C" in the
    // path was stored as "%257C", which contains no
    // "%7C"), %25 last.
    path = [path stringByReplacingOccurrencesOfString:@"%7C"
                                           withString:@"|"];
    path = [path stringByReplacingOccurrencesOfString:@"%0A"
                                           withString:@"\n"];
    path = [path stringByReplacingOccurrencesOfString:@"%0D"
                                           withString:@"\r"];
    path = [path stringByReplacingOccurrencesOfString:@"%25"
                                           withString:@"%"];
    return path;
}
