// LCAppUpdater — compatible archive-download scheme policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterDownloadURLPolicy.h"
#import <arpa/inet.h>
#import <netdb.h>
#import <string.h>
#import <sys/socket.h>
#import <objc/runtime.h>

@interface LCUpdaterDownloadURLPolicyResult ()
@property (nonatomic, assign, readwrite) BOOL allowed;
@property (nonatomic, assign, readwrite) LCUpdaterDownloadURLDecision decision;
@property (nonatomic, strong, nullable, readwrite) NSURL *resolvedURL;
@property (nonatomic, copy, readwrite) NSString *reason;
@end

@implementation LCUpdaterDownloadURLPolicyResult
@end

NSString *LCUpdaterPercentNormalizedString(NSString *text,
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

static LCUpdaterDownloadURLPolicyResult *LCUpdaterDownloadPolicyResult(
    LCUpdaterDownloadURLDecision decision,
    NSURL *resolvedURL,
    NSString *reason) {
    LCUpdaterDownloadURLPolicyResult *result = [[LCUpdaterDownloadURLPolicyResult alloc] init];
    result.decision = decision;
    result.resolvedURL = resolvedURL;
    result.reason = reason ?: @"";
    result.allowed = decision == LCUpdaterDownloadURLDecisionAllowed;
    return result;
}

static BOOL LCUpdaterDownloadPolicyIsLocalFileHost(NSURL *url) {
    NSString *host = url.host.lowercaseString ?: @"";
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    return host.length == 0 || [host isEqualToString:@"localhost"];
}

static NSString *LCUpdaterDownloadPolicyString(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value stringValue];
    }
    return nil;
}

// Defined with the icon/redirect policy below; the archive
// policy judges download hosts by the same non-public rules.
static BOOL LCUpdaterIconHostAllowed(NSString *rawHost);
static NSString *LCUpdaterRedirectNormalizedHost(NSURL *url);
static NSInteger LCUpdaterRedirectEffectivePort(NSURL *url);
BOOL LCUpdaterURLsShareOrigin(NSURL * _Nullable firstURL,
                              NSURL * _Nullable secondURL);

LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateArchiveDownloadURL(NSURL *downloadURL,
                                    NSURL *sourceURL,
                                    BOOL sourceIsGitHub) {
    if (![downloadURL isKindOfClass:[NSURL class]] || downloadURL.absoluteString.length == 0) {
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionMissing, nil, @"missing");
    }
    NSURL *absolute = downloadURL.absoluteURL;
    NSString *scheme = absolute.scheme.lowercaseString;
    if (scheme.length == 0) {
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionRelative,
                                             absolute, @"relative");
    }
    if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
        if (absolute.host.length == 0) {
            return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionInvalidHost,
                                                 absolute, @"invalid-host");
        }
        // The download URL comes from source JSON / a GitHub
        // payload, not from the user: a non-public host is
        // only the source's own host+port (a LAN source
        // serving its own downloads). A public source naming
        // 192.168.1.1 / 127.0.0.1:8080, a GitHub source, or
        // no source context at all must not turn an update
        // tap into a blind GET at the LAN. Port must match
        // too: another port on that host is another local
        // service (same rule as redirect hops).
        BOOL publicHost = LCUpdaterIconHostAllowed(absolute.host);
        if (!publicHost) {
            // Scheme must match too: effective-port equality
            // alone let an http LAN source name an https
            // download on port 80 (a different service).
            BOOL sameOrigin = !sourceIsGitHub &&
                LCUpdaterURLsShareOrigin(sourceURL, absolute);
            if (!sameOrigin) {
                return LCUpdaterDownloadPolicyResult(
                    LCUpdaterDownloadURLDecisionPrivateHostNotAllowed,
                    absolute, @"private-host-not-allowed");
            }
        }
        // D03: upgrade plaintext archive downloads to https.
        // Non-public hosts are exempt: they only reach here
        // as the source's own LAN/loopback origin, which
        // typically serves plain http only — upgrading would
        // break the LAN source this policy just allowed.
        if ([scheme isEqualToString:@"http"] && publicHost) {
            NSURLComponents *c = [NSURLComponents componentsWithURL:absolute resolvingAgainstBaseURL:NO];
            c.scheme = @"https";
            if (c.port.integerValue == 80) {
                // The http default port is not an https
                // endpoint; keeping it broke the upgrade.
                c.port = nil;
            }
            if (c.URL) { absolute = c.URL; }
        }
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionAllowed,
                                             absolute, @"http");
    }
    if ([scheme isEqualToString:@"file"]) {
        BOOL sourceIsLocalFile = !sourceIsGitHub &&
            [sourceURL isKindOfClass:[NSURL class]] &&
            sourceURL.isFileURL &&
            [sourceURL.scheme.lowercaseString isEqualToString:@"file"] &&
            LCUpdaterDownloadPolicyIsLocalFileHost(sourceURL) &&
            sourceURL.path.length > 0 &&
            [sourceURL.path hasPrefix:@"/"];
        BOOL downloadIsAbsoluteFile = absolute.isFileURL &&
            [absolute.scheme.lowercaseString isEqualToString:@"file"] &&
            LCUpdaterDownloadPolicyIsLocalFileHost(absolute) &&
            absolute.path.length > 0 &&
            [absolute.path hasPrefix:@"/"];
        if (sourceIsLocalFile && downloadIsAbsoluteFile) {
            return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionAllowed,
                                                 absolute, @"file");
        }
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionLocalFileNotAllowed,
                                             absolute, @"local-file-not-allowed");
    }
    return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionUnsupportedScheme,
                                         absolute, @"unsupported-scheme");
}

LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateRawArchiveDownloadURL(id rawValue,
                                       NSURL *sourceURL,
                                       BOOL sourceIsGitHub) {
    NSURL *direct = [rawValue isKindOfClass:[NSURL class]] ? (NSURL *)rawValue : nil;
    if (direct) {
        if (direct.scheme.length == 0 && sourceURL) {
            direct = [NSURL URLWithString:direct.relativeString relativeToURL:sourceURL].absoluteURL;
        }
        return LCUpdaterEvaluateArchiveDownloadURL(direct, sourceURL, sourceIsGitHub);
    }
    NSString *text = LCUpdaterDownloadPolicyString(rawValue);
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // Sources sometimes emit unencoded spaces in download URLs;
    // NSURL URLWithString: rejects them outright, so percent-encode
    // literal spaces first (existing %20 sequences are untouched).
    text = [text stringByReplacingOccurrencesOfString:@" " withString:@"%20"];
    if (text.length == 0) {
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionMissing, nil, @"missing");
    }
    NSURL *url = [NSURL URLWithString:text];
    if (!url) {
        return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionRelative, nil, @"malformed");
    }
    if (url.scheme.length == 0) {
        if (!sourceURL || ![sourceURL isKindOfClass:[NSURL class]]) {
            return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionRelative, nil, @"relative");
        }
        url = [NSURL URLWithString:text relativeToURL:sourceURL].absoluteURL;
        if (url.scheme.length == 0) {
            return LCUpdaterDownloadPolicyResult(LCUpdaterDownloadURLDecisionRelative, url, @"relative");
        }
    }
    return LCUpdaterEvaluateArchiveDownloadURL(url, sourceURL, sourceIsGitHub);
}

NSString * const LCUpdaterDirectIPASourceKey = @"direct-link";
NSString * const LCUpdaterLocalImportSourceKey = @"local-import";

BOOL LCUpdaterDirectIPAURLLooksLikeIPA(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    // Path only: query/fragment never change the file type,
    // and a signed link keeps its .ipa/.tipa path. Scheme is
    // judged by the download policy, not here, so a
    // file://…/app.ipa pasted into Tweaks routes to the
    // direct flow and gets its refusal, not a tweak error.
    NSString *path = url.path.lowercaseString ?: @"";
    return [path hasSuffix:@".ipa"] || [path hasSuffix:@".tipa"];
}

LCUpdaterDownloadURLPolicyResult *
LCUpdaterEvaluateDirectIPADownloadURL(NSURL *url) {
    // Scheme gate first: with the link as its own source
    // context, a file:// link would otherwise satisfy the
    // local-file-source rule and read the device filesystem.
    // A pasted direct link is http/https only.
    NSString *scheme = [url isKindOfClass:[NSURL class]]
        ? url.scheme.lowercaseString : nil;
    if (scheme.length &&
        ![scheme isEqualToString:@"http"] &&
        ![scheme isEqualToString:@"https"]) {
        return LCUpdaterDownloadPolicyResult(
            [scheme isEqualToString:@"file"]
                ? LCUpdaterDownloadURLDecisionLocalFileNotAllowed
                : LCUpdaterDownloadURLDecisionUnsupportedScheme,
            url.absoluteURL, @"direct-link-scheme-not-allowed");
    }
    // The pasted link is its own source context: public http
    // upgrades to https, LAN http passes the same-origin
    // exemption — exactly the source-download rules, no
    // second stricter gate.
    return LCUpdaterEvaluateArchiveDownloadURL(url, url, NO);
}

/// Truncate without splitting a composed character sequence.
static NSString *LCUpdaterDirectIPATruncated(NSString *text,
                                             NSUInteger limit) {
    if (text.length <= limit) {
        return text;
    }
    NSRange range = [text rangeOfComposedCharacterSequencesForRange:
        NSMakeRange(0, limit)];
    return [text substringWithRange:range];
}

/// One version token: v?digits(.digits){1,3} with optional
/// -/+/. alphanumeric tail segments ("1.2.3-beta.1"), plus an
/// optional trailing _build / (build) digit group, returned
/// in archive form "1.2.3 (45)". Nil when not version-like.
/// A bare number ("App_2") is a name, not a version.
static NSString *LCUpdaterDirectIPAVersionToken(NSString *token) {
    NSString *text = [token stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceCharacterSet]];
    if (text.length > 1 &&
        ([text hasPrefix:@"v"] || [text hasPrefix:@"V"]) &&
        [text characterAtIndex:1] >= '0' &&
        [text characterAtIndex:1] <= '9') {
        text = [text substringFromIndex:1];
    }
    NSString *build = nil;
    if ([text hasSuffix:@")"]) {
        NSRange open = [text rangeOfString:@"("
                                   options:NSBackwardsSearch];
        if (open.location == NSNotFound || open.location == 0) {
            return nil;
        }
        build = [text substringWithRange:NSMakeRange(
            open.location + 1,
            text.length - open.location - 2)];
        text = [[text substringToIndex:open.location]
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
    } else {
        NSRange underscore = [text rangeOfString:@"_"
                                         options:NSBackwardsSearch];
        if (underscore.location != NSNotFound &&
            underscore.location > 0) {
            NSString *tail =
                [text substringFromIndex:underscore.location + 1];
            NSCharacterSet *digits =
                [NSCharacterSet decimalDigitCharacterSet];
            if (tail.length &&
                [tail rangeOfCharacterFromSet:digits.invertedSet]
                        .location == NSNotFound) {
                build = tail;
                text = [text substringToIndex:underscore.location];
            }
        }
    }
    if (build.length) {
        NSCharacterSet *digits =
            [NSCharacterSet decimalDigitCharacterSet];
        if ([build rangeOfCharacterFromSet:digits.invertedSet]
                .location != NSNotFound) {
            return nil;
        }
    }
    // Core: 2-4 dot-separated numeric groups.
    NSUInteger i = 0;
    NSUInteger groups = 0;
    while (i < text.length) {
        NSUInteger start = i;
        while (i < text.length &&
               [text characterAtIndex:i] >= '0' &&
               [text characterAtIndex:i] <= '9') {
            i++;
        }
        if (i == start) {
            return nil;
        }
        groups++;
        if (i < text.length && [text characterAtIndex:i] == '.') {
            // A dot only continues the core when a digit
            // follows; "1.2.beta" leaves ".beta" to the tail.
            if (i + 1 < text.length &&
                [text characterAtIndex:i + 1] >= '0' &&
                [text characterAtIndex:i + 1] <= '9' &&
                groups < 4) {
                i++;
                continue;
            }
        }
        break;
    }
    if (groups < 2) {
        return nil;
    }
    NSString *core = [text substringToIndex:i];
    NSString *tail = [text substringFromIndex:i];
    if (tail.length) {
        // Tail segments: [-+.][0-9A-Za-z]+ repeated.
        NSUInteger j = 0;
        while (j < tail.length) {
            unichar sep = [tail characterAtIndex:j];
            if (sep != '-' && sep != '+' && sep != '.') {
                return nil;
            }
            j++;
            NSUInteger start = j;
            while (j < tail.length) {
                unichar c = [tail characterAtIndex:j];
                BOOL alnum = (c >= '0' && c <= '9') ||
                    (c >= 'a' && c <= 'z') ||
                    (c >= 'A' && c <= 'Z');
                if (!alnum) { break; }
                j++;
            }
            if (j == start) {
                return nil;
            }
        }
    }
    NSString *version = [core stringByAppendingString:tail];
    if (build.length) {
        version = [NSString stringWithFormat:@"%@ (%@)",
                   version, build];
    }
    // Over-long digit soup is a name, not a version; never
    // truncate into a different-looking placeholder.
    return version.length <= 64 ? version : nil;
}

/// Split a direct-link file name into (app name, placeholder
/// version). The version is the first separator-led suffix
/// that parses as a version token, so "App-2-Factor_1.0"
/// keeps its name and takes 1.0. Either side may be nil.
static void LCUpdaterDirectIPASplitFileName(NSURL *url,
                                           NSString **outAppName,
                                           NSString **outVersion) {
    NSString *base = @"";
    if ([url isKindOfClass:[NSURL class]]) {
        // lastPathComponent is percent-decoded; query and
        // fragment are not part of it.
        base = url.lastPathComponent ?: @"";
        NSString *lower = base.lowercaseString;
        if ([lower hasSuffix:@".ipa"] ||
            [lower hasSuffix:@".tipa"]) {
            base = [base stringByDeletingPathExtension];
        }
    }
    base = [base stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *appName = nil;
    NSString *version = nil;
    if (base.length) {
        // Whole name is a version ("1.2.3.ipa"): no app name.
        version = LCUpdaterDirectIPAVersionToken(base);
        if (!version) {
            NSCharacterSet *separators =
                [NSCharacterSet characterSetWithCharactersInString:
                    @"_ -"];
            for (NSUInteger i = 1; i + 1 < base.length; i++) {
                if (![separators characterIsMember:
                        [base characterAtIndex:i]]) {
                    continue;
                }
                NSString *candidate =
                    [base substringFromIndex:i + 1];
                NSString *parsed =
                    LCUpdaterDirectIPAVersionToken(candidate);
                if (parsed) {
                    appName = [base substringToIndex:i];
                    version = parsed;
                    break;
                }
            }
            if (!appName) {
                appName = base;
            }
        }
    }
    if (appName.length) {
        // "My_App" reads as "My App"; collapse the spacing
        // the separators left behind.
        appName = [appName stringByReplacingOccurrencesOfString:@"_"
                                                     withString:@" "];
        NSArray<NSString *> *words = [appName
            componentsSeparatedByCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
        NSMutableArray<NSString *> *kept = [NSMutableArray array];
        for (NSString *word in words) {
            if (word.length) { [kept addObject:word]; }
        }
        appName = [kept componentsJoinedByString:@" "];
        appName = [appName stringByTrimmingCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:
                @" .-"]];
        // A purely numeric/punctuated name ("123", "(2)")
        // names nothing; fall back to host/IPA upstream.
        NSCharacterSet *letters =
            [NSCharacterSet letterCharacterSet];
        if ([appName rangeOfCharacterFromSet:letters].location ==
            NSNotFound) {
            appName = nil;
        }
    }
    if (outAppName) {
        *outAppName = appName.length
            ? LCUpdaterDirectIPATruncated(appName, 128) : nil;
    }
    if (outVersion) {
        *outVersion = version;
    }
}

NSString *LCUpdaterDirectIPAAppNameForURL(NSURL *url) {
    NSString *appName = nil;
    LCUpdaterDirectIPASplitFileName(url, &appName, NULL);
    if (appName.length) {
        return appName;
    }
    NSString *host = [url isKindOfClass:[NSURL class]]
        ? url.host : nil;
    return host.length ? host : @"IPA";
}

NSString *LCUpdaterDirectIPAPlaceholderVersionForURL(NSURL *url) {
    return LCUpdaterDirectIPAPlaceholderVersionForURLWithFallback(
        url, @"direct");
}

NSString *
LCUpdaterDirectIPAPlaceholderVersionForURLWithFallback(
    NSURL *url, NSString *fallback) {
    NSString *version = nil;
    LCUpdaterDirectIPASplitFileName(url, NULL, &version);
    if (version.length) {
        return version;
    }
    return [fallback isKindOfClass:[NSString class]] &&
            fallback.length
        ? fallback : @"direct";
}

BOOL LCUpdaterDirectIPAActualIdentityReadable(
    NSString *bundleIdentifier, NSString *version) {
    NSCharacterSet *space =
        [NSCharacterSet whitespaceAndNewlineCharacterSet];
    return [bundleIdentifier isKindOfClass:[NSString class]] &&
        [bundleIdentifier stringByTrimmingCharactersInSet:space]
            .length > 0 &&
        [version isKindOfClass:[NSString class]] &&
        [version stringByTrimmingCharactersInSet:space].length > 0;
}

BOOL LCUpdaterIsDirectLinkSourceKey(NSString *sourceKey) {
    return [sourceKey isKindOfClass:[NSString class]] &&
        [sourceKey isEqualToString:LCUpdaterDirectIPASourceKey];
}

BOOL LCUpdaterIsLocalImportSourceKey(NSString *sourceKey) {
    return [sourceKey isKindOfClass:[NSString class]] &&
        [sourceKey isEqualToString:LCUpdaterLocalImportSourceKey];
}

BOOL LCUpdaterIsUndeclaredIPASourceKey(NSString *sourceKey) {
    return LCUpdaterIsDirectLinkSourceKey(sourceKey) ||
        LCUpdaterIsLocalImportSourceKey(sourceKey);
}

NSURL *LCUpdaterLocalImportIdentityURL(NSString *fileName,
                                       NSString *sha256Hex) {
    if (![fileName isKindOfClass:[NSString class]] ||
        ![sha256Hex isKindOfClass:[NSString class]] ||
        sha256Hex.length != 64) {
        return nil;
    }
    NSCharacterSet *hex = [NSCharacterSet
        characterSetWithCharactersInString:@"0123456789abcdef"];
    if ([sha256Hex rangeOfCharacterFromSet:hex.invertedSet]
            .location != NSNotFound) {
        return nil;
    }
    // Extension gate only: the file name itself never enters
    // the identity. Keying on it made a renamed copy of the
    // same IPA archive into a second slot (route-A r2 M1);
    // content hash alone is the identity, the picked name
    // stays display-only in the request/record.
    NSString *lower = fileName.lastPathComponent.lowercaseString;
    if (![lower hasSuffix:@".ipa"] &&
        ![lower hasSuffix:@".tipa"]) {
        return nil;
    }
    return [NSURL URLWithString:[NSString stringWithFormat:
        @"file:///local-import/%@", sha256Hex]];
}

BOOL LCUpdaterDirectLinkArchiveFacts(
    NSString *sourceKey, NSString *actualVersion,
    NSString *actualBuild, NSString **outTargetVersion,
    NSString **outTargetBuild, NSString **outSourceKey,
    NSString **outAssetKey) {
    if (outTargetVersion) { *outTargetVersion = nil; }
    if (outTargetBuild) { *outTargetBuild = nil; }
    if (outSourceKey) { *outSourceKey = nil; }
    if (outAssetKey) { *outAssetKey = nil; }
    if (!LCUpdaterIsUndeclaredIPASourceKey(sourceKey)) {
        return NO;
    }
    if (outTargetVersion) {
        *outTargetVersion =
            [actualVersion isKindOfClass:[NSString class]] &&
                    actualVersion.length
                ? actualVersion : nil;
    }
    if (outTargetBuild) {
        *outTargetBuild =
            [actualBuild isKindOfClass:[NSString class]] &&
                    actualBuild.length
                ? actualBuild : nil;
    }
    // Source/asset stay nil: no alias for a direct link.
    return YES;
}

NSString *LCUpdaterDirectLinkDisplayVersion(
    NSString *actualVersion, NSString *placeholderVersion) {
    if ([actualVersion isKindOfClass:[NSString class]] &&
        actualVersion.length) {
        return actualVersion;
    }
    if (![placeholderVersion isKindOfClass:[NSString class]] ||
        !placeholderVersion.length ||
        [placeholderVersion isEqualToString:@"direct"] ||
        [placeholderVersion isEqualToString:@"local"]) {
        return nil;
    }
    return placeholderVersion;
}

/// Lowercase alphanumeric-only form of a query item name, so
/// access_token / accessToken / X-Amz-Signature compare alike.
static NSString *LCUpdaterCredentialNameNormalized(NSString *name) {
    NSMutableString *out = [NSMutableString string];
    NSString *lower = name.lowercaseString ?: @"";
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

static BOOL LCUpdaterCredentialItemName(NSString *name) {
    NSString *normalized = LCUpdaterCredentialNameNormalized(name);
    if (normalized.length == 0) {
        return NO;
    }
    static NSSet<NSString *> *exact = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        exact = [NSSet setWithObjects:
            @"token", @"accesstoken", @"refreshtoken", @"authtoken",
            @"idtoken", @"sessiontoken", @"privatetoken",
            @"downloadtoken", @"auth", @"authorization", @"apikey",
            @"secret", @"password", @"passwd", @"pwd", @"signature",
            @"sig", @"xamzsignature", @"xamzcredential",
            @"xgoogsignature", @"xgoogcredential", @"awsaccesskeyid",
            @"googleaccessid", @"keypairid", @"credential",
            @"credentials", @"jwt", @"code", @"codes", @"udid",
            @"session", @"sessions", @"sessionid", @"policy",
            @"key", @"keys", @"privatekey", @"clientsecret",
            @"tokens", @"secrets", @"passwords", @"apikeys",
            @"cookies", @"signatures", @"authcode",
            @"unlockcode", @"verificationcode", nil];
    });
    if ([exact containsObject:normalized]) {
        return YES;
    }
    // Compound spellings (download_token, authToken, fileSignature):
    // a credential word as the name's tail counts.
    for (NSString *tail in @[@"token", @"tokens", @"signature",
                             @"secret", @"password", @"apikey",
                             @"credential", @"credentials",
                             @"privatekey", @"authcode",
                             @"unlockcode"]) {
        if ([normalized hasSuffix:tail]) {
            return YES;
        }
    }
    return NO;
}

static BOOL LCUpdaterCredentialPairsCarry(NSString *pairs);

BOOL LCUpdaterPathSegmentIsCredentialKeyword(NSString *segment) {
    if (![segment isKindOfClass:[NSString class]] ||
        segment.length == 0) {
        return NO;
    }
    NSString *decoded =
        [segment stringByRemovingPercentEncoding] ?: segment;
    NSString *normalized =
        LCUpdaterCredentialNameNormalized(decoded);
    if (normalized.length == 0) {
        return NO;
    }
    if (LCUpdaterCredentialItemName(decoded) ||
        [normalized isEqualToString:@"unlock"] ||
        [normalized isEqualToString:@"unlocks"] ||
        ([normalized hasPrefix:@"unlock"] &&
            normalized.length <= 12)) {
        return YES;
    }
    return NO;
}

/// Path-carried credentials: /unlock/<secret>/app.ipa, a
/// token=<value> segment, or ;token=<value> matrix params.
/// The canonical redaction marker is a hash, not a secret.
static BOOL LCUpdaterPathCarriesCredentials(NSString *path) {
    if (!path.length) {
        return NO;
    }
    NSArray<NSString *> *segments =
        [path componentsSeparatedByString:@"/"];
    for (NSUInteger i = 0; i < segments.count; i++) {
        NSString *segment = segments[i];
        if (LCUpdaterPathSegmentIsCredentialKeyword(segment) &&
            i + 1 < segments.count &&
            segments[i + 1].length &&
            ![segments[i + 1]
                hasPrefix:@"__lc_path_sha256="]) {
            return YES;
        }
        // key=value segment and ;key=value matrix params.
        NSString *pairs = [segment
            stringByReplacingOccurrencesOfString:@";"
                                      withString:@"&"];
        if ([pairs containsString:@"="] &&
            LCUpdaterCredentialPairsCarry(pairs)) {
            return YES;
        }
    }
    return NO;
}

static BOOL LCUpdaterCredentialPairsCarry(NSString *pairs) {
    // Semicolon is a parameter separator to some servers;
    // a credential after ';' is still persisted in the URL.
    NSString *normalized = [pairs
        stringByReplacingOccurrencesOfString:@";" withString:@"&"];
    for (NSString *pair in [normalized componentsSeparatedByString:@"&"]) {
        NSRange eq = [pair rangeOfString:@"="];
        if (eq.location == NSNotFound ||
            eq.location + 1 >= pair.length) {
            continue; // no value: nothing to leak
        }
        NSString *name = [[pair substringToIndex:eq.location]
            stringByRemovingPercentEncoding];
        if (LCUpdaterCredentialItemName(name)) {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterURLCarriesCredentials(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components) {
        return NO;
    }
    if (components.user.length || components.password.length) {
        return YES;
    }
    for (NSURLQueryItem *item in components.queryItems ?: @[]) {
        if (item.value.length &&
            LCUpdaterCredentialItemName(item.name)) {
            return YES;
        }
    }
    // Semicolon-separated query pairs are invisible to
    // queryItems; judge the raw query too.
    NSString *rawQuery = components.percentEncodedQuery;
    if (rawQuery.length &&
        LCUpdaterCredentialPairsCarry(rawQuery)) {
        return YES;
    }
    if (LCUpdaterPathCarriesCredentials(
            components.percentEncodedPath)) {
        return YES;
    }
    // OAuth-implicit style fragment credentials ride in the
    // archived request URL just like query ones.
    NSString *fragment = components.percentEncodedFragment;
    return fragment.length &&
        LCUpdaterCredentialPairsCarry(fragment);
}

NSString *LCUpdaterDiagnosticSourceOrigin(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return @"unknown source";
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components) {
        return @"unknown source";
    }
    components.user = nil;
    components.password = nil;
    components.query = nil;
    components.fragment = nil;
    // Origin means origin: path can embed secrets
    // (/unlock/<code>/apps.json) and this string is logged.
    components.path = @"";
    NSString *scheme = components.scheme.lowercaseString;
    if ([scheme isEqualToString:@"file"]) {
        return @"file://<local>";
    }
    // Only http(s) with a host has an origin worth logging.
    // Opaque schemes (mailto:, data:, custom:unlock/…) and
    // hostless URLs reduce to a marker, never their payload.
    if (!([scheme isEqualToString:@"http"] ||
          [scheme isEqualToString:@"https"]) ||
        components.host.length == 0) {
        return scheme.length
            ? [NSString stringWithFormat:@"%@://<redacted>", scheme]
            : @"unknown source";
    }
    NSString *sanitized = components.string;
    return sanitized.length ? sanitized : @"unknown source";
}

static NSURL *LCUpdaterStrippedSourceBaseURL(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]] ||
        url.absoluteString.length == 0) {
        return nil;
    }
    NSURL *absolute = url.absoluteURL;
    NSString *scheme = absolute.scheme.lowercaseString;
    BOOL web = [scheme isEqualToString:@"http"] ||
        [scheme isEqualToString:@"https"];
    BOOL file = [scheme isEqualToString:@"file"];
    if ((!web && !file) || (web && absolute.host.length == 0) ||
        (file && absolute.path.length == 0)) {
        return nil;
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithURL:absolute
                  resolvingAgainstBaseURL:NO];
    if (!components) {
        return nil;
    }
    components.user = nil;
    components.password = nil;
    components.query = nil;
    components.fragment = nil;
    return components.URL;
}

NSURL *LCUpdaterSourceRedirectBaseURL(NSURL *responseURL,
                                      NSURL *configuredURL) {
    return LCUpdaterStrippedSourceBaseURL(responseURL) ?:
        LCUpdaterStrippedSourceBaseURL(configuredURL);
}

#pragma mark - Icon URL policy

static BOOL LCUpdaterIconIPv4BytesAllowed(const uint8_t b[4]) {
    // Non-public IPv4 ranges (IANA special-purpose registry).
    if (b[0] == 0 || b[0] == 10 || b[0] == 127) {
        return NO; // "this host", private, loopback
    }
    if (b[0] == 100 && (b[1] & 0xC0) == 0x40) {
        return NO; // 100.64.0.0/10 CGNAT
    }
    if (b[0] == 169 && b[1] == 254) {
        return NO; // link-local (cloud metadata lives here)
    }
    if (b[0] == 172 && (b[1] & 0xF0) == 0x10) {
        return NO; // 172.16.0.0/12 private
    }
    if (b[0] == 192 && b[1] == 0 && b[2] == 0) {
        return NO; // 192.0.0.0/24 protocol assignments
    }
    if (b[0] == 192 && b[1] == 0 && b[2] == 2) {
        return NO; // TEST-NET-1
    }
    if (b[0] == 192 && b[1] == 88 && b[2] == 99) {
        return NO; // 6to4 relay anycast (deprecated)
    }
    if (b[0] == 192 && b[1] == 168) {
        return NO; // private
    }
    if (b[0] == 198 && (b[1] & 0xFE) == 18) {
        return NO; // 198.18.0.0/15 benchmarking
    }
    if (b[0] == 198 && b[1] == 51 && b[2] == 100) {
        return NO; // TEST-NET-2
    }
    if (b[0] == 203 && b[1] == 0 && b[2] == 113) {
        return NO; // TEST-NET-3
    }
    if (b[0] >= 224) {
        return NO; // multicast + reserved + broadcast
    }
    return YES;
}

static BOOL LCUpdaterIconHostAllowed(NSString *rawHost) {
    NSString *host = rawHost.lowercaseString ?: @"";
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    if (host.length == 0 || [host containsString:@"%"]) {
        return NO;
    }
    // IPv6 literal (NSURL strips the brackets): parse and
    // reject non-global ranges; an IPv4-mapped address is
    // judged by its embedded IPv4.
    if ([host containsString:@":"]) {
        struct in6_addr addr;
        if (inet_pton(AF_INET6, host.UTF8String, &addr) != 1) {
            return NO;
        }
        const uint8_t *b = addr.s6_addr;
        static const uint8_t mappedPrefix[12] = {
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF};
        if (memcmp(b, mappedPrefix, 12) == 0) {
            return LCUpdaterIconIPv4BytesAllowed(b + 12);
        }
        // Transition forms embed an IPv4 destination a
        // translator/relay will actually dial, so the
        // embedded address is judged by the IPv4 rules —
        // 64:ff9b::c0a8:101 is 192.168.1.1 wearing IPv6
        // clothes and must not slip past as "global".
        // NAT64 well-known prefix 64:ff9b::/96 (RFC 6052):
        // IPv4 in the last 32 bits.
        if (b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF &&
            b[3] == 0x9B && b[4] == 0 && b[5] == 0 &&
            b[6] == 0 && b[7] == 0 && b[8] == 0 &&
            b[9] == 0 && b[10] == 0 && b[11] == 0) {
            return LCUpdaterIconIPv4BytesAllowed(b + 12);
        }
        if (b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF &&
            b[3] == 0x9B && b[4] == 0x00 && b[5] == 0x01) {
            // 64:ff9b:1::/48 local-use NAT64: the
            // translation is defined by the local network,
            // so the destination is not provably public
            // whatever it embeds. Reject the prefix.
            return NO;
        }
        if (b[0] == 0x20 && b[1] == 0x02) {
            // 6to4 2002::/16: relay IPv4 in bits 16-48.
            return LCUpdaterIconIPv4BytesAllowed(b + 2);
        }
        if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0 &&
            b[3] == 0) {
            // Teredo 2001::/32: server IPv4 in bits 32-64,
            // client external IPv4 XORed with 0xFFFFFFFF in
            // the last 32 bits. Either one private means
            // the tunnel endpoint is not public.
            uint8_t client[4] = {
                (uint8_t)~b[12], (uint8_t)~b[13],
                (uint8_t)~b[14], (uint8_t)~b[15]};
            return LCUpdaterIconIPv4BytesAllowed(b + 4) &&
                LCUpdaterIconIPv4BytesAllowed(client);
        }
        static const uint8_t compatPrefix[12] = {
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0};
        if (memcmp(b, compatPrefix, 12) == 0) {
            // IPv4-compatible ::a.b.c.d (deprecated; :: and
            // ::1 land here too and their embedded 0.0.0.0 /
            // 0.0.0.1 are rejected by the IPv4 rules).
            return LCUpdaterIconIPv4BytesAllowed(b + 12);
        }
        static const uint8_t translatedPrefix[12] = {
            0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0, 0};
        if (memcmp(b, translatedPrefix, 12) == 0) {
            // IPv4-translated ::ffff:0:a.b.c.d (SIIT).
            return LCUpdaterIconIPv4BytesAllowed(b + 12);
        }
        BOOL allZero = YES;
        for (int i = 0; i < 16; i++) {
            if (b[i] != 0) { allZero = NO; break; }
        }
        if (allZero) {
            return NO; // :: unspecified
        }
        if (memcmp(b, (const uint8_t[]){0,0,0,0,0,0,0,0,
                                        0,0,0,0,0,0,0,1},
                   16) == 0) {
            return NO; // ::1 loopback
        }
        if ((b[0] & 0xFE) == 0xFC) {
            return NO; // fc00::/7 unique-local
        }
        if (b[0] == 0xFE && (b[1] & 0xC0) == 0x80) {
            return NO; // fe80::/10 link-local
        }
        if (b[0] == 0xFE && (b[1] & 0xC0) == 0xC0) {
            return NO; // fec0::/10 site-local (deprecated)
        }
        if (b[0] == 0xFF) {
            return NO; // multicast
        }
        if (b[0] == 0x20 && b[1] == 0x01 && b[2] == 0x0D &&
            b[3] == 0xB8) {
            return NO; // 2001:db8::/32 documentation
        }
        return YES;
    }
    // Numeric-looking hosts must be a strict dotted quad:
    // inet_aton forms (2130706433, 0x7f000001, 127.1) resolve
    // to loopback/private in some resolvers, so anything
    // made only of digits/dots/hex that is not a clean quad
    // is rejected outright.
    NSCharacterSet *numeric = [NSCharacterSet
        characterSetWithCharactersInString:@"0123456789."];
    if ([host rangeOfCharacterFromSet:
            numeric.invertedSet].location == NSNotFound) {
        NSArray<NSString *> *parts =
            [host componentsSeparatedByString:@"."];
        if (parts.count != 4) {
            return NO;
        }
        uint8_t bytes[4];
        for (NSUInteger i = 0; i < 4; i++) {
            NSString *part = parts[i];
            if (part.length == 0 || part.length > 3 ||
                (part.length > 1 && [part hasPrefix:@"0"])) {
                return NO; // empty / octal-looking leading zero
            }
            NSInteger value = part.integerValue;
            if (value < 0 || value > 255) {
                return NO;
            }
            bytes[i] = (uint8_t)value;
        }
        return LCUpdaterIconIPv4BytesAllowed(bytes);
    }
    if ([host hasPrefix:@"0x"]) {
        return NO;
    }
    // Names: localhost, mDNS/intranet suffixes, and
    // single-label hosts (router/NAS names) are not public.
    if ([host isEqualToString:@"localhost"] ||
        [host isEqualToString:@"home.arpa"] ||
        [host hasSuffix:@".localhost"] ||
        [host hasSuffix:@".local"] ||
        [host hasSuffix:@".internal"] ||
        [host hasSuffix:@".home.arpa"] ||
        [host hasSuffix:@".home"] ||
        [host hasSuffix:@".corp"] ||
        [host hasSuffix:@".intranet"] ||
        [host hasSuffix:@".private"] ||
        [host hasSuffix:@".lan"] ||
        ![host containsString:@"."]) {
        return NO;
    }
    return YES;
}

static NSString *LCUpdaterRedirectNormalizedHost(NSURL *url) {
    NSString *host = url.host.lowercaseString ?: @"";
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    return host;
}

static NSInteger LCUpdaterRedirectEffectivePort(NSURL *url) {
    if (url.port) {
        return url.port.integerValue;
    }
    return [url.scheme.lowercaseString isEqualToString:@"https"]
        ? 443 : 80;
}

BOOL LCUpdaterURLsShareOrigin(NSURL * _Nullable firstURL,
                              NSURL * _Nullable secondURL) {
    if (![firstURL isKindOfClass:[NSURL class]] ||
        ![secondURL isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSString *firstScheme = firstURL.scheme.lowercaseString;
    NSString *secondScheme = secondURL.scheme.lowercaseString;
    if (![firstScheme isEqualToString:@"http"] &&
        ![firstScheme isEqualToString:@"https"]) {
        return NO;
    }
    if (![firstScheme isEqualToString:secondScheme]) {
        return NO;
    }
    NSString *firstHost = LCUpdaterRedirectNormalizedHost(firstURL);
    NSString *secondHost =
        LCUpdaterRedirectNormalizedHost(secondURL);
    return firstHost.length && secondHost.length &&
        [firstHost isEqualToString:secondHost] &&
        LCUpdaterRedirectEffectivePort(firstURL) ==
            LCUpdaterRedirectEffectivePort(secondURL);
}

BOOL LCUpdaterGitHubAssetURLAllowed(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSURL *absolute = url.absoluteURL;
    NSString *host = LCUpdaterRedirectNormalizedHost(absolute);
    BOOL githubHost = [host isEqualToString:@"github.com"] ||
        [host isEqualToString:@"api.github.com"] ||
        [host isEqualToString:@"codeload.github.com"] ||
        [host hasSuffix:@".githubusercontent.com"];
    return [absolute.scheme.lowercaseString
               isEqualToString:@"https"] &&
        absolute.user.length == 0 &&
        absolute.password.length == 0 &&
        githubHost &&
        (!absolute.port ||
         absolute.port.integerValue == 443);
}

BOOL LCUpdaterIsGitHubAPIReleaseAssetURL(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSURL *absolute = url.absoluteURL;
    if (![absolute.scheme.lowercaseString
            isEqualToString:@"https"] ||
        ![LCUpdaterRedirectNormalizedHost(absolute)
            isEqualToString:@"api.github.com"] ||
        absolute.user.length || absolute.password.length ||
        (absolute.port &&
         absolute.port.integerValue != 443) ||
        absolute.query.length || absolute.fragment.length) {
        return NO;
    }
    NSArray<NSString *> *parts =
        [absolute.path componentsSeparatedByString:@"/"];
    // ["", "repos", owner, repo, "releases", "assets", id]
    if (parts.count != 7 ||
        ![parts[1] isEqualToString:@"repos"] ||
        ![parts[4] isEqualToString:@"releases"] ||
        ![parts[5] isEqualToString:@"assets"] ||
        !parts[2].length || !parts[3].length ||
        !parts[6].length) {
        return NO;
    }
    for (NSUInteger i = 0; i < parts[6].length; i++) {
        unichar c = [parts[6] characterAtIndex:i];
        if (c < '0' || c > '9') {
            return NO;
        }
    }
    return YES;
}

NSURL *LCUpdaterGitHubAPIReleaseAssetURL(id rawValue,
                                         NSString *fullName) {
    NSString *text = LCUpdaterDownloadPolicyString(rawValue);
    text = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length || !fullName.length) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:text];
    if (!LCUpdaterIsGitHubAPIReleaseAssetURL(url)) {
        return nil;
    }
    NSArray<NSString *> *parts =
        [url.path componentsSeparatedByString:@"/"];
    NSString *named = [NSString stringWithFormat:@"%@/%@",
        parts[2], parts[3]];
    // The asset must belong to the repo whose releases were
    // fetched: another repo's asset id in this payload is a
    // tampered/misparsed response, not a download target.
    if ([named caseInsensitiveCompare:fullName] !=
        NSOrderedSame) {
        return nil;
    }
    return url;
}

BOOL LCUpdaterHTTPRedirectAllowed(NSURL *fromURL,
                                  NSURL *redirectURL) {
    if (![fromURL isKindOfClass:[NSURL class]] ||
        ![redirectURL isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSString *fromScheme = fromURL.scheme.lowercaseString;
    NSString *toScheme = redirectURL.scheme.lowercaseString;
    if (![fromScheme isEqualToString:@"http"] &&
        ![fromScheme isEqualToString:@"https"]) {
        return NO; // a file/custom URL never redirects
    }
    if (![toScheme isEqualToString:@"http"] &&
        ![toScheme isEqualToString:@"https"]) {
        return NO;
    }
    NSString *fromHost = LCUpdaterRedirectNormalizedHost(fromURL);
    NSString *toHost = LCUpdaterRedirectNormalizedHost(redirectURL);
    if (toHost.length == 0) {
        return NO;
    }
    BOOL sameHost = fromHost.length &&
        [fromHost isEqualToString:toHost];
    BOOL publicTarget = LCUpdaterIconHostAllowed(toHost);
    if (!sameHost && !publicTarget) {
        return NO;
    }
    if (sameHost && !publicTarget &&
        LCUpdaterRedirectEffectivePort(fromURL) !=
            LCUpdaterRedirectEffectivePort(redirectURL)) {
        return NO;
    }
    if ([fromScheme isEqualToString:@"https"] &&
        [toScheme isEqualToString:@"http"]) {
        return NO; // downgrade refused, same-host included
    }
    return YES;
}

BOOL LCUpdaterIconURLAllowed(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSURL *absolute = url.absoluteURL;
    NSString *scheme = absolute.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] &&
        ![scheme isEqualToString:@"https"]) {
        return NO;
    }
    if (absolute.user.length || absolute.password.length) {
        return NO;
    }
    return LCUpdaterIconHostAllowed(absolute.host);
}


BOOL LCUpdaterDNSAnswersAllowed(NSArray<NSString *> *answers) {
    if (![answers isKindOfClass:[NSArray class]] ||
        answers.count == 0) {
        return NO;
    }
    BOOL allPublic = YES;
    BOOL allFakeIP = YES;
    for (id raw in answers) {
        if (![raw isKindOfClass:[NSString class]]) {
            return NO;
        }
        NSString *answer = (NSString *)raw;
        struct in_addr v4;
        struct in6_addr v6;
        BOOL isV4 = inet_pton(AF_INET, answer.UTF8String,
                              &v4) == 1;
        BOOL isV6 = !isV4 &&
            inet_pton(AF_INET6, answer.UTF8String, &v6) == 1;
        if (!isV4 && !isV6) {
            return NO;
        }
        if (!LCUpdaterIconHostAllowed(answer)) {
            allPublic = NO;
        }
        const uint8_t *bytes = (const uint8_t *)&v4.s_addr;
        BOOL fakeIP = isV4 && bytes[0] == 198 &&
            (bytes[1] & 0xFE) == 18;
        if (!fakeIP) {
            allFakeIP = NO;
        }
    }
    return allPublic || allFakeIP;
}

BOOL LCUpdaterRedirectHopWithinLimit(NSURLSessionTask *task) {
    if (![task isKindOfClass:[NSURLSessionTask class]]) {
        return NO;
    }
    static const void *kHopCountKey = &kHopCountKey;
    @synchronized (task) {
        NSNumber *count = objc_getAssociatedObject(
            task, kHopCountKey);
        NSUInteger hops = count.unsignedIntegerValue + 1;
        objc_setAssociatedObject(
            task, kHopCountKey, @(hops),
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return hops <= 10;
    }
}

static BOOL LCUpdaterURLHostResolvesOnlyPublicUncached(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSString *host = LCUpdaterRedirectNormalizedHost(url);
    if (host.length == 0) {
        return NO;
    }
    // IP literals were judged by the host policy already;
    // non-public names are a configured LAN choice. Only a
    // public NAME can rebind, so only it is resolved.
    // https GitHub asset hosts: TLS binds the hostname and
    // GitHub certifies no LAN address, so resolution adds
    // only fake-IP false positives (198.18.0.0/15 proxy
    // answers fail-closed the api.github.com -> signed
    // asset redirect; self-update surfaced HTTP 302).
    if (LCUpdaterGitHubAssetURLAllowed(url)) {
        return YES;
    }
    struct in_addr v4;
    struct in6_addr v6;
    if (inet_pton(AF_INET, host.UTF8String, &v4) == 1 ||
        inet_pton(AF_INET6, host.UTF8String, &v6) == 1 ||
        !LCUpdaterIconHostAllowed(host)) {
        return YES;
    }
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *answers = NULL;
    if (getaddrinfo(host.UTF8String, NULL, &hints,
                    &answers) != 0 ||
        !answers) {
        if (answers) { freeaddrinfo(answers); }
        return NO; // unresolvable public name: fail closed
    }
    NSMutableArray<NSString *> *literals =
        [NSMutableArray array];
    for (struct addrinfo *answer = answers; answer;
         answer = answer->ai_next) {
        char text[INET6_ADDRSTRLEN];
        const void *addr = NULL;
        if (answer->ai_family == AF_INET &&
            answer->ai_addrlen >= sizeof(struct sockaddr_in)) {
            addr = &((struct sockaddr_in *)answer->ai_addr)
                        ->sin_addr;
        } else if (answer->ai_family == AF_INET6 &&
                   answer->ai_addrlen >=
                       sizeof(struct sockaddr_in6)) {
            addr = &((struct sockaddr_in6 *)answer->ai_addr)
                        ->sin6_addr;
        }
        if (addr &&
            inet_ntop(answer->ai_family, addr, text,
                      sizeof(text))) {
            [literals addObject:
                [NSString stringWithUTF8String:text]];
        }
    }
    freeaddrinfo(answers);
    // fake-IP answers only under https: TLS binds the
    // hostname; plain http fake-IP can mask a LAN target
    // behind the proxy (review B2 2026-12-27).
    BOOL https = [url.scheme.lowercaseString
        isEqualToString:@"https"];
    if (!https) {
        for (NSString *literal in literals) {
            struct in_addr a;
            if (inet_pton(AF_INET, literal.UTF8String, &a) == 1) {
                const uint8_t *b = (const uint8_t *)&a.s_addr;
                if (b[0] == 198 && (b[1] & 0xFE) == 18) {
                    return NO;
                }
            }
        }
    }
    return LCUpdaterDNSAnswersAllowed(literals);
}

/// Timed + cached front end. getaddrinfo has no timeout of
/// its own and callers sit on serial queues (manager,
/// redirect delegate): a hung resolver froze every download
/// behind it. Resolve on a global queue with a 3 s budget —
/// timeout fails closed; the abandoned resolver thread is
/// bounded by the system resolver and its result discarded.
/// Verdicts cache per host (cap 128 hosts) so chunk/redirect
/// re-checks of one host resolve once, but only briefly:
/// the check and the connection are separate resolutions
/// (TOCTOU), and a long-lived positive verdict widens the
/// rebinding window (route-A part2 m1). Positive verdicts
/// hold 15 s, negative 5 s (a transient resolver failure
/// must not park downloads). The cache never widens the
/// verdict: it stores the exact fail-closed result of the
/// uncached check.
BOOL LCUpdaterURLHostResolvesOnlyPublic(NSURL *url) {
    // Synchronous 3 s budget below: callers are redirect
    // delegates (delegateQueue:nil) and the download
    // manager serial queue. Never block the main thread;
    // fail closed if a future caller lands there.
    if ([NSThread isMainThread] ||
        ![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSString *host = LCUpdaterRedirectNormalizedHost(url);
    if (host.length == 0) {
        return NO;
    }
    static NSMutableDictionary<NSString *, NSArray *> *cache;
    static NSLock *cacheLock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
        cacheLock = [[NSLock alloc] init];
    });
    // Cache key includes scheme+port: the https GitHub
    // exemption verdict must not answer for http://host:8080
    // (review B1 2026-12-27).
    NSString *cacheKey = [NSString stringWithFormat:@"%@://%@:%@",
        url.scheme.lowercaseString ?: @"", host,
        url.port ?: @""];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    [cacheLock lock];
    NSArray *hit = cache[cacheKey];
    if (hit) {
        BOOL verdict = [hit[0] boolValue];
        NSTimeInterval ttl = verdict ? 15 : 5;
        if (now - [hit[1] doubleValue] < ttl) {
            [cacheLock unlock];
            return verdict;
        }
    }
    [cacheLock unlock];
    // Locked heap box, not __block: on timeout the caller
    // returns while the resolver still writes; the box is
    // retained by the block and every access is locked,
    // so the late write is race-free and discarded.
    NSMutableArray<NSNumber *> *box =
        [NSMutableArray arrayWithObject:@NO];
    NSLock *boxLock = [[NSLock alloc] init];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            BOOL resolved =
                LCUpdaterURLHostResolvesOnlyPublicUncached(url);
            [boxLock lock];
            box[0] = @(resolved);
            [boxLock unlock];
            dispatch_semaphore_signal(done);
        });
    if (dispatch_semaphore_wait(
            done,
            dispatch_time(DISPATCH_TIME_NOW,
                          3 * NSEC_PER_SEC)) != 0) {
        return NO; // resolver timeout: fail closed, uncached
    }
    [boxLock lock];
    BOOL verdict = box[0].boolValue;
    [boxLock unlock];
    [cacheLock lock];
    if (cache.count >= 128) {
        [cache removeAllObjects];
    }
    cache[cacheKey] = @[@(verdict), @(now)];
    [cacheLock unlock];
    return verdict;
}
