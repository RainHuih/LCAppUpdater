// LCAppUpdater — cloud-sync payload merge and sanitization (#35).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterSyncPayload.h"

#import "LCUpdaterBatchPolicy.h"

#import <CommonCrypto/CommonDigest.h>

#import <limits.h>
#import <math.h>
#import <string.h>

NSString *const LCUpdaterSyncKindSource = @"source";
NSString *const LCUpdaterSyncKindRepo = @"repo";
NSString *const LCUpdaterSyncKindTweakSource = @"tweakSource";
NSString *const LCUpdaterSyncKindBinding = @"binding";
NSString *const LCUpdaterSyncKindFollow = @"follow";
NSString *const LCUpdaterSyncKindIgnored = @"ignored";
NSString *const LCUpdaterSyncKindOrder = @"order";
NSString *const LCUpdaterSyncKindTranslation = @"translation";
NSString *const LCUpdaterSyncKindUIPrefs = @"uiPrefs";
NSString *const LCUpdaterSyncKindDisabledSources = @"disabledSources";

const NSUInteger LCUpdaterSyncMaxEntries = 10000;
const NSUInteger LCUpdaterSyncMaxEntryIDLength = 512;
const NSUInteger LCUpdaterSyncMaxDeviceIDLength = 128;
const NSUInteger LCUpdaterSyncMaxStringLength = 65536;
const NSUInteger LCUpdaterSyncMaxValueDepth = 16;
const NSUInteger LCUpdaterSyncMaxArrayLength = 10000;
const NSUInteger LCUpdaterSyncMaxDictionaryKeys = 1000;
const NSTimeInterval LCUpdaterSyncTombstoneRetention = 365 * 24 * 60 * 60; // 90d resurrected offline devices
const NSTimeInterval LCUpdaterSyncMaxClockSkew = 60 * 60;
const NSUInteger LCUpdaterSyncEnvelopePlaintextBudget = 720000;

NSString *const LCUpdaterSyncPayloadErrorDomain = @"LCUpdaterSyncPayloadErrorDomain";

static const NSUInteger kSyncPayloadMaxKeyLength = 256;
static const long long kSyncPayloadMaxUpdatedAt = 4102444800LL; // 2100-01-01 UTC.

NSSet<NSString *> *LCUpdaterSyncAllowedKinds(void) {
    return [NSSet setWithArray:@[
        LCUpdaterSyncKindSource, LCUpdaterSyncKindRepo, LCUpdaterSyncKindTweakSource,
        LCUpdaterSyncKindBinding, LCUpdaterSyncKindFollow, LCUpdaterSyncKindIgnored,
        LCUpdaterSyncKindOrder, LCUpdaterSyncKindTranslation, LCUpdaterSyncKindUIPrefs,
        LCUpdaterSyncKindDisabledSources,
    ]];
}

#pragma mark - Helpers

static void LCSetPayloadError(NSError *_Nullable *_Nullable error,
                              LCUpdaterSyncPayloadError code, NSString *message) {
    if (error) {
        *error = [NSError errorWithDomain:LCUpdaterSyncPayloadErrorDomain
                                     code:code
                                 userInfo:@{NSLocalizedDescriptionKey : message}];
    }
}

static NSString *LCSyncSHA256Hex(NSString *value) {
    NSData *data = [(value ?: @"")
        dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex =
        [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

/// Entry id collect derives from a live value, or nil when the
/// kind's id is not value-derived. Binding the sanitized id to
/// this identity stops a remote entry naming an arbitrary id
/// from duplicating the same source / disabled key under two
/// ids (apply writes the value, recollect derives the real id,
/// and the arbitrary-id entry then tombstones/re-adds forever).
static NSString *_Nullable LCValueDerivedEntryID(
    NSString *kind, NSDictionary *value) {
    if ([kind isEqualToString:LCUpdaterSyncKindSource]) {
        NSString *url = [value[@"url"] isKindOfClass:[NSString class]]
                            ? value[@"url"]
                            : nil;
        if (!url.length) {
            return nil;
        }
        NSString *canonical = LCUpdaterCanonicalJSONSourceKey(url);
        return LCSyncSHA256Hex(canonical
                                   ?: [@"raw:" stringByAppendingString:url]);
    }
    if ([kind isEqualToString:LCUpdaterSyncKindDisabledSources]) {
        NSString *key = [value[@"key"] isKindOfClass:[NSString class]]
                            ? value[@"key"]
                            : nil;
        return key.length ? LCSyncSHA256Hex(key) : nil;
    }
    if ([kind isEqualToString:LCUpdaterSyncKindRepo]) {
        NSString *owner =
            [value[@"owner"] isKindOfClass:[NSString class]]
                ? value[@"owner"]
                : nil;
        NSString *repo = [value[@"repo"] isKindOfClass:[NSString class]]
                             ? value[@"repo"]
                             : nil;
        if (!owner.length || !repo.length) {
            return nil;
        }
        return [NSString stringWithFormat:@"%@/%@", owner, repo]
            .lowercaseString;
    }
    return nil;
}

static BOOL LCSyncPayloadIsBoolNumber(NSNumber *number) {
    return strcmp([number objCType], @encode(BOOL)) == 0 ||
           strcmp([number objCType], "c") == 0;
}

/// Trimmed identifier, or nil when empty / oversized / control chars.
static NSString *_Nullable LCTrimmedIdentifier(id _Nullable value, NSUInteger maxLength) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [(NSString *)value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || trimmed.length > maxLength) {
        return nil;
    }
    if ([trimmed rangeOfCharacterFromSet:
                     [NSCharacterSet controlCharacterSet]].location != NSNotFound) {
        return nil;
    }
    return trimmed;
}

/// Lowercase alphanumeric-only form, so `access_token`, `accessToken`
/// and `Access-Token` all normalize to the same sensitive name.
/// Percent-encoding, compatibility forms (fullwidth), zero-width
/// separators, diacritics, common Cyrillic/Greek homoglyphs and
/// leet digits are folded first: `api%6bey`, a fullwidth spelling,
/// or `t0ken` must not smuggle a credential name past the scan
/// merely by changing its spelling.
static NSString *LCNormalizedKey(NSString *key) {
    NSString *decoded = key ?: @"";
    for (NSUInteger i = 0; i < 3; i++) {
        NSString *next = [decoded stringByRemovingPercentEncoding];
        if (!next || [next isEqualToString:decoded]) {
            break;
        }
        decoded = next;
    }
    decoded = [decoded decomposedStringWithCompatibilityMapping] ?: decoded;
    decoded = [decoded stringByApplyingTransform:
                           NSStringTransformStripDiacritics
                                         reverse:NO] ?: decoded;
    NSString *lower = [decoded lowercaseString];
    NSMutableString *normalized =
        [NSMutableString stringWithCapacity:lower.length];
    for (NSUInteger i = 0; i < lower.length; i++) {
        unichar c = [lower characterAtIndex:i];
        switch (c) {
            // Cyrillic / Greek homoglyphs of Latin letters.
            case 0x0430: case 0x03B1: c = 'a'; break;
            case 0x0435: case 0x03B5: c = 'e'; break;
            case 0x043E: case 0x03BF: case 0x03C6: c = 'o'; break;
            case 0x0440: case 0x03C1: c = 'p'; break;
            case 0x0441: c = 'c'; break;
            case 0x0445: case 0x03C7: case 0x03BE: c = 'x'; break;
            case 0x0443: case 0x03B3: case 0x03C8: c = 'y'; break;
            case 0x0456: case 0x03B9: c = 'i'; break;
            case 0x0458: c = 'j'; break;
            case 0x0455: case 0x03C3: case 0x03C2: c = 's'; break;
            case 0x04BB: c = 'h'; break;
            case 0x03C4: c = 't'; break;
            case 0x03BD: c = 'v'; break;
            case 0x03BA: c = 'k'; break;
            case 0x03BC: case 0x03C5: c = 'u'; break;
            case 0x03B2: c = 'b'; break;
            case 0x03B7: case 0x03C0: c = 'n'; break;
            case 0x03C9: c = 'w'; break;
            case 0x03BB: c = 'l'; break;
            case 0x03B4: c = 'd'; break;
            case 0x03B6: c = 'z'; break;
            // Leet spellings of credential names.
            case '0': c = 'o'; break;
            case '1': c = 'i'; break;
            case '3': c = 'e'; break;
            case '4': c = 'a'; break;
            case '5': c = 's'; break;
            case '7': c = 't'; break;
            case '8': c = 'b'; break;
            case '@': c = 'a'; break;
            case '$': c = 's'; break;
            case '!': c = 'i'; break;
            default: break;
        }
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
            [normalized appendFormat:@"%C", c];
        }
    }
    return normalized;
}

static BOOL LCIsSensitiveKey(NSString *key, NSString *kind) {
    NSString *normalized = LCNormalizedKey(key);
    if (normalized.length == 0) {
        return NO;
    }
    // The single allowed credential: the translation API key the
    // user explicitly chose to sync. Exact name only, and only
    // inside a translation entry.
    if ([kind isEqualToString:LCUpdaterSyncKindTranslation] &&
        [normalized isEqualToString:@"apikey"]) {
        return NO;
    }
    // Exact names for short fragments: substring matching "auth"
    // would strip innocent fields such as "author", and "pat"
    // would strip "path". Long fragments match as substrings.
    static NSSet<NSString *> *exact = nil;
    static NSArray<NSString *> *fragments = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        exact = [NSSet setWithArray:@[
            @"auth", @"bearer", @"session", @"jwt", @"pat", @"otp",
            @"totp", @"csrf", @"xsrf", @"pin", @"seed",
            @"pwd", @"pass", @"passcode", @"private",
        ]];
        fragments = @[
            @"token", @"udid", @"unlock", @"password", @"passwd", @"secret",
            @"credential", @"authorization", @"authentication", @"cookie",
            @"apikey", @"privatekey", @"accesskey", @"secretkey",
            @"signingkey", @"encryptionkey", @"masterkey", @"passphrase",
            @"authtoken", @"authkey", @"authheader", @"authcode",
            @"sessionid", @"sessionkey", @"sessiontoken", @"jwttoken",
            @"bearertoken", @"githubpat", @"personalaccess",
            @"seedphrase", @"mnemonic", @"keystore", @"keychain",
        ];
    });
    if ([exact containsObject:normalized]) {
        return YES;
    }
    for (NSString *fragment in fragments) {
        if ([normalized rangeOfString:fragment].location != NSNotFound) {
            return YES;
        }
    }
    // Short credential names with a value/data/code/text/
    // content suffix (singular or plural where listed):
    // authValue, bearerValues, sessionData, jwtText, otpCode,
    // pinContent, pwdText, passValues, passcodeContent (and
    // siblings). Anchored at both ends, so "author"
    // (auth+or), "authorText" and "path"/"pathText" (pat+h…)
    // stay innocent.
    for (NSString *prefix in exact) {
        if (![normalized hasPrefix:prefix] ||
            normalized.length <= prefix.length) {
            continue;
        }
        NSString *suffix =
            [normalized substringFromIndex:prefix.length];
        if ([suffix isEqualToString:@"value"] ||
            [suffix isEqualToString:@"values"] ||
            [suffix isEqualToString:@"data"] ||
            [suffix isEqualToString:@"code"] ||
            [suffix isEqualToString:@"strings"] ||
            [suffix isEqualToString:@"text"] ||
            [suffix isEqualToString:@"content"]) {
            return YES;
        }
    }
    return NO;
}


/// YES when a string carries URL-embedded credentials: userinfo
/// in any authority, or a sensitive query/fragment parameter.
/// Parsed by hand, not NSURL: an invalid URL (bad escapes) parses
/// to nil and would otherwise sail through with the credential
/// still in the string, and NSURL.query misses fragment
/// parameters (OAuth implicit flow) entirely. Any scheme counts
/// (ftp/git/ssh source URLs carry userinfo too), as does a
/// scheme-relative //host form and leading whitespace.
///
/// Every "://" authority is scanned, not just the first: a
/// proxy-embedded source (https://proxy.example/https://
/// user:pass@host/feed) carries the credential in the embedded
/// authority, and proxy spellings are a legitimate source form
/// here, so the embedded URL must be inspected rather than the
/// whole string rejected. Parameter values are percent-decoded
/// and rescanned, so ?next=https%3A%2F%2Fuser%3Apass%40host
/// cannot smuggle userinfo past the check either; a decoded
/// value with no credential (an innocent redirect target or
/// proxy source) stays allowed.
static BOOL LCStringContainsURLCredentialDepth(NSString *string,
                                               NSString *kind,
                                               NSUInteger depth);

/// Authority text after a scheme delimiter (or a leading
/// "//"), up to the first path/query/fragment/whitespace
/// delimiter.
static NSString *LCAuthorityAfterDelimiter(NSString *text,
                                           NSUInteger start) {
    NSUInteger end = text.length;
    NSCharacterSet *delimiters = [NSCharacterSet
        characterSetWithCharactersInString:@"/?# \t\r\n\"'<>"];
    NSRange range = [text rangeOfCharacterFromSet:delimiters
                                          options:0
                                            range:NSMakeRange(
                                                start,
                                                text.length - start)];
    if (range.location != NSNotFound) {
        end = range.location;
    }
    return [text substringWithRange:NSMakeRange(start, end - start)];
}

/// YES when the token immediately before a ":/" at `location`
/// is a plausible scheme (letter, then scheme characters), so
/// prose or a path segment containing "://" is not mistaken
/// for an authority. An embedded URL after "/" or "=" passes:
/// the scan-back stops at that delimiter.
static BOOL LCHasSchemeBeforeDelimiter(NSString *text,
                                       NSUInteger location) {
    if (location == 0) {
        return NO;
    }
    NSUInteger start = location;
    while (start > 0) {
        unichar c = [text characterAtIndex:start - 1];
        BOOL schemeChar = (c >= 'a' && c <= 'z') ||
                          (c >= 'A' && c <= 'Z') ||
                          (c >= '0' && c <= '9') || c == '+' ||
                          c == '-' || c == '.';
        if (!schemeChar) {
            break;
        }
        start--;
    }
    if (start == location) {
        return NO;
    }
    unichar first = [text characterAtIndex:start];
    return (first >= 'a' && first <= 'z') ||
           (first >= 'A' && first <= 'Z');
}

static BOOL LCStringContainsURLCredentialDepth(NSString *string,
                                               NSString *kind,
                                               NSUInteger depth) {
    // Fail closed past the rescan budget: a credential buried
    // under more layers of percent-encoding / nested redirect
    // parameters than this is not proven innocent, so the
    // entry is rejected instead of waved through unscanned.
    if (depth > 4) {
        return YES;
    }
    NSString *text = [string
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // Backslash spellings browsers and URL parsers normalize
    // to slashes: https:\\user:pass@host, https:\/user@host
    // and the escaped-at form user:pass\@host must scan as
    // the authority they become, not as an innocent path.
    text = [text stringByReplacingOccurrencesOfString:@"\\@"
                                            withString:@"@"];
    text = [text stringByReplacingOccurrencesOfString:@"\\"
                                            withString:@"/"];
    // Scheme-relative form: //user:pass@host/...
    if ([text hasPrefix:@"//"]) {
        NSUInteger authorityStart = 0;
        while (authorityStart < text.length &&
               [text characterAtIndex:authorityStart] == '/') {
            authorityStart++;
        }
        if ([LCAuthorityAfterDelimiter(text, authorityStart)
                containsString:@"@"]) {
            return YES;
        }
    }
    // Every authority in the string, embedded ones included.
    // One slash is enough (https:/user:pass@host normalizes
    // to the same authority in browsers), as are three or
    // more; the scheme token before the colon must still be
    // plausible so prose containing ":/" is not an authority.
    NSUInteger searchFrom = 0;
    while (searchFrom < text.length) {
        NSRange schemeEnd = [text rangeOfString:@":/"
                                        options:0
                                          range:NSMakeRange(
                                              searchFrom,
                                              text.length - searchFrom)];
        if (schemeEnd.location == NSNotFound) {
            break;
        }
        if (LCHasSchemeBeforeDelimiter(text, schemeEnd.location)) {
            NSUInteger authorityStart = schemeEnd.location + 1;
            while (authorityStart < text.length &&
                   [text characterAtIndex:authorityStart] == '/') {
                authorityStart++;
            }
            NSString *authority =
                LCAuthorityAfterDelimiter(text, authorityStart);
            if ([authority containsString:@"@"]) {
                return YES; // userinfo, whatever the scheme
            }
        }
        searchFrom = schemeEnd.location + 2;
    }
    // A wholly percent-encoded URL (https%3A%2F%2Fuser%40host)
    // has no literal authority to scan; decode and rescan.
    // Innocent encodings decode to a credential-free string and
    // stay allowed: only a decoded authority carrying "@", or
    // a decoded sensitive parameter, trips the rescan.
    NSString *decodedText = [text stringByRemovingPercentEncoding];
    if (decodedText && ![decodedText isEqualToString:text] &&
        LCStringContainsURLCredentialDepth(decodedText, kind,
                                           depth + 1)) {
        return YES;
    }
    // Query, fragment and matrix parameters: ?token=, #token=
    // and the path matrix form /feed;token= (which rides
    // before any ?/#, so starting the scan at ?/# missed it).
    // Only in a URL-shaped string: a display name containing
    // ";token=" is prose, not a parameter.
    if (![text containsString:@":/"] && ![text hasPrefix:@"//"]) {
        return NO;
    }
    // Names are percent-decoded repeatedly so api%6bey /
    // api%256bey cannot smuggle a sensitive name past the
    // check; values are decoded and rescanned as strings of
    // their own, so an encoded embedded URL is inspected too.
    NSUInteger paramsStart = text.length;
    for (NSString *separator in @[ @"?", @"#", @";" ]) {
        NSRange range = [text rangeOfString:separator];
        if (range.location != NSNotFound &&
            range.location < paramsStart) {
            paramsStart = range.location;
        }
    }
    if (paramsStart >= text.length) {
        return NO;
    }
    NSString *tail = [text substringFromIndex:paramsStart];
    NSCharacterSet *paramSeparators =
        [NSCharacterSet characterSetWithCharactersInString:@"?#&;"];
    BOOL firstPair = YES;
    for (NSString *pair in
         [tail componentsSeparatedByCharactersInSet:paramSeparators]) {
        // The tail starts at a separator, so the first
        // component is empty (or, for a matrix parameter in an
        // embedded URL, never the URL itself): only the
        // name=value pairs after a separator are parameters.
        if (firstPair) {
            firstPair = NO;
            continue;
        }
        NSRange equals = [pair rangeOfString:@"="];
        NSString *name = equals.location == NSNotFound
                             ? pair
                             : [pair substringToIndex:equals.location];
        NSString *value = equals.location == NSNotFound
                              ? nil
                              : [pair substringFromIndex:
                                          equals.location + 1];
        for (NSUInteger i = 0; i < 3; i++) {
            NSString *decoded =
                [name stringByRemovingPercentEncoding];
            if (!decoded || [decoded isEqualToString:name]) {
                break;
            }
            name = decoded;
        }
        if (name.length) {
            if (LCIsSensitiveKey(name, kind)) {
                return YES;
            }
            // Parameter-only names: exact "key"/"code" as
            // dictionary fields are innocent (disabledSources
            // carries {key:..}), but as URL parameters they are
            // credentials (presigned URLs, OAuth codes).
            // "signature" covers X-Amz-Signature and
            // X-Goog-Signature after normalization.
            NSString *normalized = LCNormalizedKey(name);
            if ([normalized isEqualToString:@"key"] ||
                [normalized isEqualToString:@"code"] ||
                [normalized isEqualToString:@"sig"] ||
                [normalized rangeOfString:@"signature"].location !=
                    NSNotFound) {
                return YES;
            }
        }
        if (value.length &&
            LCStringContainsURLCredentialDepth(value, kind,
                                               depth + 1)) {
            return YES;
        }
    }
    return NO;
}

static BOOL LCStringContainsURLCredential(NSString *string,
                                          NSString *kind) {
    return LCStringContainsURLCredentialDepth(string, kind, 0);
}

/// YES when a string itself is a recognizable bare credential:
/// a URL with userinfo/sensitive parameters, or a provider key /
/// token prefix, a JWT, a PEM header. Applied to dictionary
/// keys AND string values: a credential parked under an
/// innocent field name ({"key": "ghp_…"}, {"value":
/// "Bearer …"}) is still a credential. Sensitive key NAMES
/// are handled by LCIsSensitiveKey. The one exception is the
/// translation apiKey value, the credential the user chose to
/// sync; the caller exempts exactly that field.
static BOOL LCStringCarriesBareCredential(NSString *key, NSString *kind) {
    if (LCStringContainsURLCredential(key, kind)) {
        return YES;
    }
    NSString *trimmed = [key
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *lower = trimmed.lowercaseString;
    for (NSString *prefix in @[
             @"sk-", @"sk_live_", @"sk_test_", @"ghp_", @"gho_",
             @"ghu_", @"ghs_", @"ghr_", @"github_pat_", @"akia",
             @"xoxb-", @"xoxp-", @"xoxa-", @"xoxs-", @"AIza",
             // Aligned with the log/diagnostics shape table
             // (gsk_/hf_/xai-/glpat-/npm_/ASIA): a bare key of
             // one of these providers parked under an innocent
             // field name in a whole-package store synced
             // while the same shape was scrubbed from logs.
             @"gsk_", @"hf_", @"xai-", @"glpat-", @"npm_",
             @"asia", @"-----begin", @"bearer ",
         ]) {
        // Real tokens are long; the floor keeps a short
        // identity string that merely starts with a prefix
        // (a repo owner named sk-…) from reading as one.
        // A value containing whitespace is prose starting
        // with the prefix (a follow note "sk-… is …"), not
        // a bare token — except "Bearer <token>" and the
        // PEM header, whose spaces are part of the form.
        BOOL prose = [trimmed
            rangeOfCharacterFromSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]]
                         .location != NSNotFound &&
            ![prefix isEqualToString:@"bearer "] &&
            ![prefix isEqualToString:@"-----begin"];
        if (!prose &&
            [lower hasPrefix:prefix.lowercaseString] &&
            trimmed.length > prefix.length + 8 &&
            trimmed.length >= 20) {
            return YES;
        }
    }
    // JWT: three base64url segments, header segment decodes to
    // JSON naming an alg; the eyJ prefix alone is the practical
    // marker used by every issuer.
    NSArray<NSString *> *segments =
        [trimmed componentsSeparatedByString:@"."];
    if (segments.count == 3 && [trimmed hasPrefix:@"eyJ"] &&
        trimmed.length >= 40) {
        return YES;
    }
    return NO;
}

/// Recursive JSON-value sanitizer. Sets *ok to NO (and returns nil)
/// for non-JSON values or cap violations; sensitive dictionary keys
/// are stripped silently at any depth. A nil return with *ok still
/// YES means "strip this member": an NSNull, or a bare-credential
/// string under an innocent field name in a whole-package store.
/// `fieldKey` is the dictionary key this value sat under (nil at
/// the top level and inside arrays), for the translation apiKey
/// exemption.
static id _Nullable LCSanitizedValue(id _Nullable value, NSString *kind,
                                     NSString *_Nullable fieldKey,
                                     NSUInteger depth, BOOL *ok) {
    if (depth > LCUpdaterSyncMaxValueDepth) {
        *ok = NO;
        return nil;
    }
    if ([value isKindOfClass:[NSNull class]]) {
        // NSNull is not a property-list type: an entry carrying
        // it (a future version's cleared field, or a crafted
        // payload) crashed apply's NSUserDefaults write and
        // re-crashed every round, the poison entry already
        // pushed back to the cloud. Strip nulls instead: a
        // null field means "cleared", which absence already
        // expresses. Dictionary/array handling below drops
        // null members; a bare null value reads as absent.
        return nil;
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *string = (NSString *)value;
        if (string.length > LCUpdaterSyncMaxStringLength) {
            *ok = NO;
            return nil;
        }
        // URL-embedded credentials must not sync: userinfo or
        // sensitive query/fragment params in any string value
        // fail the entry closed (review 2026-12-26). Translation
        // apiKey values are bare keys, not URLs, unaffected; a
        // translation baseURL may still carry ?apiKey= (the one
        // credential the user chose to sync).
        if (LCStringContainsURLCredential(string, kind)) {
            *ok = NO;
            return nil;
        }
        // Bare credential under an innocent name, in the kinds
        // collect copies whole-package from a store (tweak /
        // binding / follow / ignored) or the translation blob's
        // future fields: strip the field, like a sensitive name.
        // Constructed kinds (source/repo/disabled/order) carry
        // identity fields a prefix scan would false-positive on
        // (a GitHub owner literally named sk-…), and collect
        // builds them field by field, so no credential field can
        // ride along. The translation apiKey is exempt: it is
        // the one credential the user chose to sync.
        BOOL wholePackage =
            [kind isEqualToString:LCUpdaterSyncKindTweakSource] ||
            [kind isEqualToString:LCUpdaterSyncKindBinding] ||
            [kind isEqualToString:LCUpdaterSyncKindFollow] ||
            [kind isEqualToString:LCUpdaterSyncKindIgnored] ||
            [kind isEqualToString:LCUpdaterSyncKindTranslation];
        BOOL allowedAPIKey =
            [kind isEqualToString:LCUpdaterSyncKindTranslation] &&
            fieldKey &&
            [LCNormalizedKey(fieldKey) isEqualToString:@"apikey"];
        if (wholePackage && !allowedAPIKey &&
            LCStringCarriesBareCredential(string, kind)) {
            return nil; // strip, *ok stays YES
        }
        return value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        if (!LCSyncPayloadIsBoolNumber((NSNumber *)value) &&
            !isfinite([(NSNumber *)value doubleValue])) {
            *ok = NO;
            return nil;
        }
        return value;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSArray *array = (NSArray *)value;
        if (array.count > LCUpdaterSyncMaxArrayLength) {
            *ok = NO;
            return nil;
        }
        NSMutableArray *sanitized = [NSMutableArray arrayWithCapacity:array.count];
        for (id element in array) {
            id clean =
                LCSanitizedValue(element, kind, nil, depth + 1, ok);
            if (!*ok) {
                return nil;
            }
            if (clean) {
                [sanitized addObject:clean];
            }
        }
        return [sanitized copy];
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dictionary = (NSDictionary *)value;
        if (dictionary.count > LCUpdaterSyncMaxDictionaryKeys) {
            *ok = NO;
            return nil;
        }
        NSMutableDictionary *sanitized =
            [NSMutableDictionary dictionaryWithCapacity:dictionary.count];
        for (id key in dictionary) {
            if (![key isKindOfClass:[NSString class]] ||
                [(NSString *)key length] > kSyncPayloadMaxKeyLength) {
                *ok = NO;
                return nil;
            }
            if (LCIsSensitiveKey((NSString *)key, kind) ||
                LCStringCarriesBareCredential((NSString *)key, kind)) {
                continue;
            }
            id clean = LCSanitizedValue(dictionary[key], kind,
                                        (NSString *)key, depth + 1, ok);
            if (!*ok) {
                return nil;
            }
            if (!clean) {
                continue; // stripped member (null / bare credential)
            }
            // One canonical spelling for the translation key:
            // api_key / ApiKey collapse to apiKey, and an exact
            // apiKey wins over an alias regardless of key order.
            NSString *outKey = (NSString *)key;
            if ([kind isEqualToString:LCUpdaterSyncKindTranslation] &&
                [LCNormalizedKey(outKey) isEqualToString:@"apikey"]) {
                if (![outKey isEqualToString:@"apiKey"] &&
                    sanitized[@"apiKey"]) {
                    continue;
                }
                outKey = @"apiKey";
            }
            sanitized[outKey] = clean;
        }
        return [sanitized copy];
    }
    *ok = NO;
    return nil;
}

/// Singleton kinds carry one blob for the whole layer; force the
/// fixed id so two spellings dedupe instead of both applying.
static NSString *LCSingletonIDForKind(NSString *kind) {
    if ([kind isEqualToString:LCUpdaterSyncKindOrder]) {
        return @"order";
    }
    if ([kind isEqualToString:LCUpdaterSyncKindTranslation]) {
        return @"translation";
    }
    if ([kind isEqualToString:LCUpdaterSyncKindUIPrefs]) {
        return @"uiPrefs";
    }
    return nil;
}

static BOOL LCIsNonEmptyString(id _Nullable value) {
    return [value isKindOfClass:[NSString class]] &&
           [(NSString *)value length] > 0;
}

static BOOL LCIsStringArray(id _Nullable value) {
    if (![value isKindOfClass:[NSArray class]]) {
        return NO;
    }
    for (id item in (NSArray *)value) {
        if (![item isKindOfClass:[NSString class]]) {
            return NO;
        }
    }
    return YES;
}

/// One GitHub owner/repo path component: GitHub's name charset
/// only, so "../", slashes and spaces (path traversal when a
/// consumer interpolates it into an api.github.com path) fail.
static BOOL LCIsGitHubNameComponent(id _Nullable value,
                                    NSUInteger maxLength) {
    NSString *part = value;
    return LCIsNonEmptyString(part) && part.length <= maxLength &&
           ![part isEqualToString:@"."] &&
           ![part isEqualToString:@".."] &&
           [part rangeOfCharacterFromSet:
               [[NSCharacterSet characterSetWithCharactersInString:
                   @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
                    "abcdefghijklmnopqrstuvwxyz0123456789._-"]
                   invertedSet]].location == NSNotFound;
}

/// Basic per-kind value schema. Unknown extra fields are kept for
/// forward compatibility, but a value whose known fields have the
/// wrong types is dropped whole rather than half-applied.
static BOOL LCValueMatchesKindSchema(id _Nullable value, NSString *kind) {
    if (![value isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSDictionary *dict = (NSDictionary *)value;
    if ([kind isEqualToString:LCUpdaterSyncKindSource]) {
        return LCIsNonEmptyString(dict[@"url"]);
    }
    if ([kind isEqualToString:LCUpdaterSyncKindRepo]) {
        return LCIsGitHubNameComponent(dict[@"owner"], 100) &&
               LCIsGitHubNameComponent(dict[@"repo"], 100);
    }
    if ([kind isEqualToString:LCUpdaterSyncKindTweakSource]) {
        NSString *sourceKind = dict[@"kind"];
        if (![@[ @"github", @"direct", @"deb" ]
                containsObject:sourceKind ?: @""]) {
            return NO;
        }
        // {kind:"github"} (or {kind:.., x:1}) must not wipe the
        // stored source; a real source carries its identity:
        // repo for github, url for direct/deb (the fields
        // LCUpdaterTweakSource.dictionaryValue writes). The
        // github repo is a single "owner/repo" string that
        // consumers interpolate into api.github.com paths, so
        // it gets the same charset validation as the repo
        // kind (owner at GitHub's 39-char cap, repo at 100):
        // "../../gists", a URL form, or extra path segments
        // are traversal, not a repo.
        if ([sourceKind isEqualToString:@"github"]) {
            NSString *repo = dict[@"repo"];
            if (!LCIsNonEmptyString(repo)) {
                return NO;
            }
            NSArray<NSString *> *parts =
                [repo componentsSeparatedByString:@"/"];
            return parts.count == 2 &&
                   LCIsGitHubNameComponent(parts[0], 39) &&
                   LCIsGitHubNameComponent(parts[1], 100);
        }
        return LCIsNonEmptyString(dict[@"url"]);
    }
    if ([kind isEqualToString:LCUpdaterSyncKindDisabledSources]) {
        return LCIsNonEmptyString(dict[@"key"]);
    }
    if ([kind isEqualToString:LCUpdaterSyncKindOrder]) {
        // Collect only writes the order entry when at least one
        // list is non-empty; an all-empty order is not a state.
        return (!dict[@"json"] || LCIsStringArray(dict[@"json"])) &&
               (!dict[@"repos"] || LCIsStringArray(dict[@"repos"])) &&
               ([dict[@"json"] count] + [dict[@"repos"] count] > 0);
    }
    if ([kind isEqualToString:LCUpdaterSyncKindTranslation]) {
        // {} is not a state; clearing goes via tombstone. The
        // collected blob always carries enabled+provider+
        // providers together, so a partial blob ({enabled:@YES}
        // alone) would apply as "clear every key/model/base"
        // and must not pass as a state either.
        if (!LCIsNonEmptyString(dict[@"provider"]) ||
            ![dict[@"providers"] isKindOfClass:[NSDictionary class]]) {
            return NO;
        }
        if (dict[@"enabled"] &&
            ![dict[@"enabled"] isKindOfClass:[NSNumber class]]) {
            return NO;
        }
        if (dict[@"provider"] && !LCIsNonEmptyString(dict[@"provider"])) {
            return NO;
        }
        if (dict[@"baseURL"] &&
            ![dict[@"baseURL"] isKindOfClass:[NSString class]]) {
            return NO;
        }
        id providers = dict[@"providers"];
        if (providers && ![providers isKindOfClass:[NSDictionary class]]) {
            return NO;
        }
        for (id provider in (NSDictionary *)providers ?: @{}) {
            id entry = [(NSDictionary *)providers objectForKey:provider];
            if (![entry isKindOfClass:[NSDictionary class]]) {
                return NO;
            }
            NSDictionary *fields = (NSDictionary *)entry;
            if ((fields[@"apiKey"] &&
                 ![fields[@"apiKey"] isKindOfClass:[NSString class]]) ||
                (fields[@"model"] &&
                 ![fields[@"model"] isKindOfClass:[NSString class]])) {
                return NO;
            }
        }
        return YES;
    }
    if ([kind isEqualToString:LCUpdaterSyncKindUIPrefs]) {
        for (NSString *field in @[
                 @"language", @"entryMode", @"browseLayout", @"browseSort",
                 @"sourceDetailSort",
             ]) {
            if (dict[field] &&
                ![dict[field] isKindOfClass:[NSString class]]) {
                return NO;
            }
        }
        id archiveKeep = dict[@"archiveKeep"];
        BOOL anyField = archiveKeep != nil;
        for (NSString *field in @[
                 @"language", @"entryMode", @"browseLayout",
                 @"browseSort", @"sourceDetailSort",
             ]) {
            if (dict[field]) { anyField = YES; }
        }
        return anyField && (!archiveKeep ||
               ([archiveKeep isKindOfClass:[NSNumber class]] &&
                !LCSyncPayloadIsBoolNumber((NSNumber *)archiveKeep)));
    }
    // binding / follow / ignored: non-empty dictionary.
    return dict.count > 0;
}

/// Tweak-source identity is a Tweaks-relative path. The same
/// safety rule the tweak layer applies before joining a path
/// onto the Tweaks root: relative, no empty / dot / dotfile
/// components. Without it a remote entry id ("../../x.dylib",
/// "/abs/x.dylib", "a//b.dylib") passed the sanitizer and
/// landed in the registry as an inert entry no UI surface
/// could delete, round-tripping collect/apply forever.
static BOOL LCIsSafeTweakRelativePath(NSString *path) {
    if (!path.length || [path hasPrefix:@"/"] ||
        [path containsString:@"\\"]) {
        return NO;
    }
    for (NSString *component in
         [path componentsSeparatedByString:@"/"]) {
        if (!component.length || [component hasPrefix:@"."]) {
            return NO;
        }
    }
    return YES;
}

/// Canonical tweak sync id: the ".disabled" suffix is file
/// state, not identity — "foo.dylib" and "foo.dylib.disabled"
/// are one binding, and syncing both spellings as two ids
/// made the registry index ambiguous so neither resolved.
/// Apply preserves a local ".disabled" registry spelling;
/// only the synced identity is normalized.
static NSString *LCCanonicalTweakSyncID(NSString *entryID) {
    NSString *lower = entryID.lowercaseString;
    if ([lower hasSuffix:@".disabled"]) {
        lower = [lower substringToIndex:
                     lower.length - @".disabled".length];
    }
    return lower;
}

static NSDictionary<NSString *, id> *_Nullable LCSanitizedEntryInternal(
    id _Nullable entry, BOOL isRemote, long long now, BOOL *_Nullable clamped) {
    if (clamped) {
        *clamped = NO;
    }
    if (![entry isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDictionary *dictionary = (NSDictionary *)entry;

    id kindValue = dictionary[@"kind"];
    if (![kindValue isKindOfClass:[NSString class]] ||
        ![LCUpdaterSyncAllowedKinds() containsObject:kindValue]) {
        return nil;
    }
    NSString *kind = (NSString *)kindValue;
    NSString *entryID =
        LCTrimmedIdentifier(dictionary[@"id"], LCUpdaterSyncMaxEntryIDLength);
    NSString *deviceID =
        LCTrimmedIdentifier(dictionary[@"deviceId"], LCUpdaterSyncMaxDeviceIDLength);
    if (!entryID || !deviceID) {
        return nil;
    }

    id updatedValue = dictionary[@"updatedAt"];
    if (![updatedValue isKindOfClass:[NSNumber class]] ||
        LCSyncPayloadIsBoolNumber((NSNumber *)updatedValue)) {
        return nil;
    }
    double epoch = [(NSNumber *)updatedValue doubleValue];
    if (!isfinite(epoch) || epoch < 0 || epoch > (double)kSyncPayloadMaxUpdatedAt) {
        return nil;
    }
    long long updatedAt = (long long)floor(epoch);
    if (isRemote && updatedAt > now + (long long)LCUpdaterSyncMaxClockSkew) {
        // A device with a badly skewed clock must not win every
        // merge forever; clamp to the accepted skew bound.
        updatedAt = now + (long long)LCUpdaterSyncMaxClockSkew;
        if (clamped) {
            *clamped = YES;
        }
    }

    BOOL deleted = NO;
    id deletedValue = dictionary[@"deleted"];
    if (deletedValue) {
        if (![deletedValue isKindOfClass:[NSNumber class]]) {
            return nil;
        }
        double flag = [(NSNumber *)deletedValue doubleValue];
        if (flag != 0 && flag != 1) {
            return nil;
        }
        deleted = flag == 1;
    }

    NSMutableDictionary<NSString *, id> *sanitized = [NSMutableDictionary dictionary];
    sanitized[@"kind"] = kind;
    // Bind the id to the identity collect derives from the
    // value, so apply -> recollect reproduces the same id
    // instead of tombstoning the remote spelling and
    // re-adding the entry under a new id every round:
    // repo ids are lowercase owner/repo (derived from the
    // value below for live entries), binding/follow/ignored
    // ids are the lowercase bundle id.
    // Tweak-source paths bind case-insensitively too: the
    // registry lookup already treats case variants as one
    // source, so two case-variant entries would otherwise
    // duplicate one tweak source and fight over its binding.
    BOOL lowercaseID =
        [kind isEqualToString:LCUpdaterSyncKindRepo] ||
        [kind isEqualToString:LCUpdaterSyncKindTweakSource] ||
        [kind isEqualToString:LCUpdaterSyncKindBinding] ||
        [kind isEqualToString:LCUpdaterSyncKindFollow] ||
        [kind isEqualToString:LCUpdaterSyncKindIgnored];
    sanitized[@"id"] = LCSingletonIDForKind(kind) ?:
        (lowercaseID ? entryID.lowercaseString : entryID);
    if ([kind isEqualToString:LCUpdaterSyncKindTweakSource]) {
        NSString *canonical = LCCanonicalTweakSyncID(entryID);
        if (!LCIsSafeTweakRelativePath(canonical)) {
            return nil;
        }
        sanitized[@"id"] = canonical;
    }
    sanitized[@"updatedAt"] = @(updatedAt);
    sanitized[@"deviceId"] = deviceID;
    if (deleted) {
        sanitized[@"deleted"] = @YES;
        // Tombstone values are dropped unread: they carry no state
        // and must not smuggle unsanitized data through a delete.
        return [sanitized copy];
    }
    if (!dictionary[@"value"]) {
        return nil;
    }
    BOOL ok = YES;
    id cleanValue =
        LCSanitizedValue(dictionary[@"value"], kind, nil, 1, &ok);
    if (!ok || !LCValueMatchesKindSchema(cleanValue, kind)) {
        return nil;
    }
    NSString *derivedID =
        LCValueDerivedEntryID(kind, (NSDictionary *)cleanValue);
    if (derivedID.length) {
        sanitized[@"id"] = derivedID;
    }
    sanitized[@"value"] = cleanValue;
    return [sanitized copy];
}

NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncSanitizedEntry(
    NSDictionary<NSString *, id> *_Nullable entry) {
    return LCSanitizedEntryInternal(entry, NO, 0, NULL);
}

/// Config-backup export/restore sanitizer for the tweak-source
/// registry (path -> source dictionary). The registry is a
/// whole-package store like bindings, but backup export and
/// restore used to pass it through raw: a direct/deb url
/// carrying ?token=…/userinfo, a sensitive-named field, or a
/// bare credential under an innocent future field name went
/// into the exported JSON verbatim (backups get shared and
/// stored in cloud drives), and a crafted backup could plant
/// arbitrary registry keys/values on restore. Same standard
/// as sync: sensitive keys and bare credentials stripped,
/// credential-bearing URLs and schema/path violations drop
/// the entry whole. Ordinary source URLs are kept as-is —
/// only the credential part is refused, never redacted into
/// a different source. Registry keys keep their spelling
/// (including ".disabled": enabled/disabled conflict keys
/// are distinct local state); case-variant duplicates keep
/// the first in sorted order, matching collect.
NSDictionary<NSString *, id> *LCUpdaterSanitizedTweakSources(
    id _Nullable raw, NSUInteger *_Nullable droppedCount) {
    if (droppedCount) {
        *droppedCount = 0;
    }
    if (![raw isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    NSDictionary *registry = (NSDictionary *)raw;
    NSMutableDictionary<NSString *, id> *clean =
        [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *seenLower = [NSMutableSet set];
    NSUInteger dropped = 0;
    NSArray *keys = [registry.allKeys
        sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
            return [[a description] compare:[b description]];
        }];
    for (id key in keys) {
        if (![key isKindOfClass:[NSString class]]) {
            dropped++;
            continue;
        }
        NSString *path = [(NSString *)key
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *lower = path.lowercaseString;
        if (!LCIsSafeTweakRelativePath(path) ||
            [seenLower containsObject:lower]) {
            dropped++;
            continue;
        }
        BOOL ok = YES;
        id value = LCSanitizedValue(registry[key],
                                    LCUpdaterSyncKindTweakSource,
                                    nil, 1, &ok);
        if (!ok || !LCValueMatchesKindSchema(
                        value, LCUpdaterSyncKindTweakSource)) {
            dropped++;
            continue;
        }
        [seenLower addObject:lower];
        clean[path] = value;
    }
    if (droppedCount) {
        *droppedCount = dropped;
    }
    return [clean copy];
}

/// Sanitized "kind/id" descriptor for a dropped entry. The raw
/// entry may be hostile (remote) or malformed (local): only an
/// allowed kind is named, and the id is control-stripped and
/// truncated so it is safe in a message or log line.
static NSString *LCDroppedEntryDescriptor(id _Nullable rawEntry) {
    NSDictionary *entry = [rawEntry isKindOfClass:[NSDictionary class]]
                              ? (NSDictionary *)rawEntry
                              : nil;
    NSString *kind = [entry[@"kind"] isKindOfClass:[NSString class]]
                         ? entry[@"kind"]
                         : nil;
    if (![LCUpdaterSyncAllowedKinds() containsObject:kind ?: @""]) {
        kind = @"unknown";
    }
    NSString *entryID = [entry[@"id"] isKindOfClass:[NSString class]]
                            ? entry[@"id"]
                            : nil;
    NSMutableString *cleanID = [NSMutableString string];
    for (NSUInteger i = 0; entryID && i < entryID.length &&
                           cleanID.length < 64;
         i++) {
        unichar c = [entryID characterAtIndex:i];
        if (![[NSCharacterSet controlCharacterSet] characterIsMember:c]) {
            [cleanID appendFormat:@"%C", c];
        }
    }
    if (!cleanID.length) {
        [cleanID appendString:@"(invalid id)"];
    } else if (entryID.length > 64) {
        [cleanID appendString:@"..."];
    }
    return [NSString stringWithFormat:@"%@/%@", kind, cleanID];
}

static NSDictionary *_Nullable LCSyncSafeDictionaryForKey(id _Nullable value) {
    return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

/// Exact "kind\nid" key of a dropped entry, or nil when kind/id
/// were not readable strings (overlap then cannot be proven and
/// the caller must fail closed).
static NSString *_Nullable LCDroppedEntryKey(id _Nullable rawEntry) {
    NSDictionary *entry = [rawEntry isKindOfClass:[NSDictionary class]]
                              ? (NSDictionary *)rawEntry
                              : nil;
    NSString *kind = [entry[@"kind"] isKindOfClass:[NSString class]]
                         ? entry[@"kind"]
                         : nil;
    NSString *entryID = [entry[@"id"] isKindOfClass:[NSString class]]
                            ? entry[@"id"]
                            : nil;
    // Sanitization trims ids; the dropped key must name the
    // same identity or the overlap check compares a spaced
    // local id against the remote's trimmed one and can
    // quarantine an entry that actually overlaps.
    entryID = [entryID
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!kind.length || !entryID.length ||
        [kind rangeOfCharacterFromSet:
                  [NSCharacterSet controlCharacterSet]]
                .location != NSNotFound ||
        [entryID rangeOfCharacterFromSet:
                     [NSCharacterSet controlCharacterSet]]
                .location != NSNotFound) {
        return nil;
    }
    // Singleton kinds are forced to their fixed ids during
    // sanitization; mirror that (and the repo/bundle-id
    // identity binding) so overlap checks compare the
    // identity the entry would have synced under.
    if ([kind isEqualToString:LCUpdaterSyncKindOrder]) {
        entryID = @"order";
    } else if ([kind isEqualToString:LCUpdaterSyncKindTranslation]) {
        entryID = @"translation";
    } else if ([kind isEqualToString:LCUpdaterSyncKindUIPrefs]) {
        entryID = @"uiPrefs";
    } else if ([kind isEqualToString:LCUpdaterSyncKindSource] ||
               [kind isEqualToString:LCUpdaterSyncKindDisabledSources] ||
               [kind isEqualToString:LCUpdaterSyncKindRepo]) {
        NSDictionary *value = LCSyncSafeDictionaryForKey(entry[@"value"]);
        NSString *derivedID =
            value ? LCValueDerivedEntryID(kind, value) : nil;
        entryID = derivedID.length ? derivedID
                                   : entryID.lowercaseString;
    } else if ([kind isEqualToString:LCUpdaterSyncKindTweakSource] ||
               [kind isEqualToString:LCUpdaterSyncKindBinding] ||
               [kind isEqualToString:LCUpdaterSyncKindFollow] ||
               [kind isEqualToString:LCUpdaterSyncKindIgnored]) {
        entryID = entryID.lowercaseString;
    }
    return [NSString stringWithFormat:@"%@\n%@", kind, entryID];
}

#pragma mark - Merge

@interface LCUpdaterSyncMergeResult ()
- (instancetype)initInternal;
@property (nonatomic, readwrite) NSArray<NSDictionary<NSString *, id> *> *entries;
@property (nonatomic, readwrite) BOOL clockClamped;
@property (nonatomic, readwrite) NSUInteger clampedEntryCount;
@property (nonatomic, readwrite) long long clockClampLimit;
@property (nonatomic, readwrite) NSUInteger droppedEntryCount;
@property (nonatomic, readwrite) NSUInteger droppedLocalEntryCount;
@property (nonatomic, readwrite) NSUInteger droppedRemoteEntryCount;
@property (nonatomic, readwrite) NSUInteger droppedOverCapEntryCount;
@property (nonatomic, readwrite) NSArray<NSString *> *droppedLocalDescriptors;
@property (nonatomic, readwrite) NSArray<NSString *> *droppedRemoteDescriptors;
@property (nonatomic, readwrite) NSArray<NSString *> *droppedLocalKeys;
@property (nonatomic, readwrite) NSUInteger droppedLocalUnreadableCount;
@property (nonatomic, readwrite)
    NSDictionary<NSString *, NSString *> *droppedLocalValueCanonicalJSONs;
@property (nonatomic, readwrite) NSUInteger prunedTombstoneCount;
@end

@implementation LCUpdaterSyncMergeResult
- (instancetype)initInternal {
    return [super init];
}
@end

static NSData *LCCanonicalJSON(NSDictionary<NSString *, id> *entry) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:entry
                                                   options:NSJSONWritingSortedKeys
                                                     error:NULL];
    return data ?: [NSData data];
}

/// YES when `candidate` should replace `existing` for the same
/// (kind, id): newer wins, then greater deviceId, then greater
/// canonical JSON. The last step makes the merge order-independent
/// even for same-device, same-second conflicting writes.
static BOOL LCCandidateWins(NSDictionary<NSString *, id> *candidate,
                            NSDictionary<NSString *, id> *existing) {
    long long candidateTime = [candidate[@"updatedAt"] longLongValue];
    long long existingTime = [existing[@"updatedAt"] longLongValue];
    if (candidateTime != existingTime) {
        return candidateTime > existingTime;
    }
    // Same second: a deletion beats a live entry, so an item
    // deleted on one device cannot be resurrected by a same-second
    // edit (or a stale copy stamped in the same second) elsewhere.
    BOOL candidateDeleted = [candidate[@"deleted"] boolValue];
    BOOL existingDeleted = [existing[@"deleted"] boolValue];
    if (candidateDeleted != existingDeleted) {
        return candidateDeleted;
    }
    NSComparisonResult deviceOrder =
        [(NSString *)candidate[@"deviceId"] compare:(NSString *)existing[@"deviceId"]];
    if (deviceOrder != NSOrderedSame) {
        return deviceOrder == NSOrderedDescending;
    }
    NSData *candidateJSON = LCCanonicalJSON(candidate);
    NSData *existingJSON = LCCanonicalJSON(existing);
    NSUInteger shared = MIN(candidateJSON.length, existingJSON.length);
    int order = shared ? memcmp(candidateJSON.bytes, existingJSON.bytes, shared) : 0;
    if (order != 0) {
        return order > 0;
    }
    return candidateJSON.length > existingJSON.length;
}

long long LCUpdaterSyncCappedCollectStamp(long long stamp,
                                          long long now) {
    long long limit = now + (long long)LCUpdaterSyncMaxClockSkew;
    return stamp > limit ? limit : stamp;
}

long long LCUpdaterSyncCollectStamp(
    NSDictionary<NSString *, id> *_Nullable metaRecord,
    BOOL deferChanged, long long now) {
    // A junk-typed meta record / t (array, dictionary, bool
    // from a tampered or migrated defaults store) must not
    // crash on longLongValue: only a non-bool NSNumber stamp
    // counts, anything else reads as no stamp.
    NSDictionary *record =
        [metaRecord isKindOfClass:[NSDictionary class]] ? metaRecord : nil;
    id stampValue = record[@"t"];
    long long last =
        ([stampValue isKindOfClass:[NSNumber class]] &&
         !LCSyncPayloadIsBoolNumber((NSNumber *)stampValue))
            ? MAX([(NSNumber *)stampValue longLongValue], 0)
            : 0;
    long long limit = now + (long long)LCUpdaterSyncMaxClockSkew;
    if (record && last >= limit) {
        return limit; // capped; also keeps last + 1 from overflowing
    }
    long long stamp;
    if (record && deferChanged) {
        stamp = last + 1;
    } else {
        stamp = record ? MAX(now, last + 1) : now;
    }
    return LCUpdaterSyncCappedCollectStamp(stamp, now);
}

BOOL LCUpdaterSyncPurgeLanded(BOOL translationIncluded,
                              BOOL hasTranslationEntry,
                              BOOL entryDeleted, long long entryStamp,
                              long long purgeAt) {
    if (!hasTranslationEntry || entryDeleted) {
        return YES;
    }
    if (entryStamp > purgeAt) {
        return YES; // re-added after the purge was requested
    }
    // Same second: a live entry in a merge the purge
    // tombstone was recorded in would have lost the tie to
    // the tombstone, so a live same-second entry means the
    // merge collected before the toggle. While the layer is
    // still excluded the purge stays pending for the
    // follow-up round; once the user has re-included the
    // layer, the same-second live entry is the re-inclusion
    // itself and the purge is superseded, not pending
    // forever.
    return entryStamp == purgeAt && translationIncluded;
}

long long LCUpdaterSyncPurgeStamp(long long purgeAt, long long now) {
    return LCUpdaterSyncCappedCollectStamp(purgeAt, now);
}

/// First-occurrence dedupe, preserving order.
static NSArray<NSString *> *LCDedupedIDs(NSArray<NSString *> *ids) {
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSString *entryID in ids) {
        if (![seen containsObject:entryID]) {
            [seen addObject:entryID];
            [result addObject:entryID];
        }
    }
    return result;
}

NSDictionary<NSString *, id> *LCUpdaterSyncOrderValueRemovingIDs(
    NSDictionary<NSString *, id> *_Nullable value,
    NSSet<NSString *> *_Nullable jsonIDs,
    NSSet<NSString *> *_Nullable repoIDs) {
    if (![value isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    NSMutableDictionary *result = [value mutableCopy];
    NSDictionary<NSString *, NSSet<NSString *> *> *removals = @{
        @"json" : jsonIDs ?: [NSSet set],
        @"repos" : repoIDs ?: [NSSet set],
    };
    for (NSString *field in removals) {
        id list = value[field];
        if (!LCIsStringArray(list)) {
            continue;
        }
        NSMutableArray<NSString *> *kept = [NSMutableArray array];
        for (NSString *entryID in (NSArray<NSString *> *)list) {
            if (![removals[field] containsObject:entryID]) {
                [kept addObject:entryID];
            }
        }
        result[field] = [kept copy];
    }
    return [result copy];
}

BOOL LCUpdaterSyncOrderRecollectConverges(
    NSDictionary<NSString *, id> *_Nullable mergedValue,
    NSDictionary<NSString *, id> *_Nullable recollectedValue) {
    if (![mergedValue isKindOfClass:[NSDictionary class]] ||
        ![recollectedValue isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    // Cross-field total-set check: an id both sides name
    // must stay in the same list(s). Per-field common-order
    // alone let an id move json -> repos (or swap fields
    // with another id, leaving no common ids per field) and
    // read as convergent, so apply kept moving it back and
    // the order ping-ponged between devices.
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *>
        *mergedFields = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *>
        *recollectedFields = [NSMutableDictionary dictionary];
    for (NSString *field in @[ @"json", @"repos" ]) {
        id mergedList = mergedValue[field];
        id recollectedList = recollectedValue[field];
        if ((mergedList && !LCIsStringArray(mergedList)) ||
            (recollectedList && !LCIsStringArray(recollectedList))) {
            return NO;
        }
        for (NSString *entryID in mergedList ?: @[]) {
            if (!mergedFields[entryID]) {
                mergedFields[entryID] = [NSMutableSet set];
            }
            [mergedFields[entryID] addObject:field];
        }
        for (NSString *entryID in recollectedList ?: @[]) {
            if (!recollectedFields[entryID]) {
                recollectedFields[entryID] = [NSMutableSet set];
            }
            [recollectedFields[entryID] addObject:field];
        }
    }
    for (NSString *entryID in mergedFields) {
        NSSet<NSString *> *recollected = recollectedFields[entryID];
        if (recollected &&
            ![mergedFields[entryID] isEqualToSet:recollected]) {
            return NO;
        }
    }
    for (NSString *field in @[ @"json", @"repos" ]) {
        id mergedList = mergedValue[field];
        id recollectedList = recollectedValue[field];
        NSArray<NSString *> *mergedIDs =
            LCDedupedIDs(mergedList ?: @[]);
        NSArray<NSString *> *recollectedIDs =
            LCDedupedIDs(recollectedList ?: @[]);
        NSSet<NSString *> *mergedSet =
            [NSSet setWithArray:mergedIDs];
        NSSet<NSString *> *recollectedSet =
            [NSSet setWithArray:recollectedIDs];
        NSMutableArray<NSString *> *mergedCommon =
            [NSMutableArray array];
        for (NSString *entryID in mergedIDs) {
            if ([recollectedSet containsObject:entryID]) {
                [mergedCommon addObject:entryID];
            }
        }
        NSMutableArray<NSString *> *recollectedCommon =
            [NSMutableArray array];
        for (NSString *entryID in recollectedIDs) {
            if ([mergedSet containsObject:entryID]) {
                [recollectedCommon addObject:entryID];
            }
        }
        if (![mergedCommon isEqualToArray:recollectedCommon]) {
            return NO;
        }
    }
    return YES;
}

BOOL LCUpdaterSyncSafeBoolValue(id _Nullable value, BOOL fallback) {
    if ([value isKindOfClass:[NSNumber class]] ||
        [value isKindOfClass:[NSString class]]) {
        return [value boolValue];
    }
    return fallback;
}

/// Survivor rank for duplicate spellings of one canonical
/// source, higher wins: direct https > proxy https > direct
/// http > proxy http. A proxy spelling is transport for an
/// embedded source (a second authority in the path), so it
/// ranks below the direct spelling of the same scheme, but
/// an https proxy still beats a direct http spelling: the
/// weaker transport must not survive just because it was
/// stored first. Non-http(s) spellings rank below all.
static NSInteger LCSyncSpellingRank(NSString *_Nullable url) {
    NSString *lower = [url lowercaseString];
    BOOL https = [lower hasPrefix:@"https://"];
    BOOL http = [lower hasPrefix:@"http://"];
    if (!https && !http) {
        return -1;
    }
    NSString *rest = [lower substringFromIndex:
                                 (https ? @"https://" : @"http://").length];
    BOOL proxy = [rest containsString:@"://"];
    if (https) {
        return proxy ? 2 : 3;
    }
    return proxy ? 0 : 1;
}

BOOL LCUpdaterSyncHTTPSURLReplacesHTTP(NSString *_Nullable existing,
                                       NSString *_Nullable candidate) {
    NSInteger candidateRank = LCSyncSpellingRank(candidate);
    return candidateRank >= 0 &&
           candidateRank > LCSyncSpellingRank(existing);
}

BOOL LCUpdaterSyncFreshEntryNeedsRestamp(BOOL differs,
                                         BOOL hasSnapshot,
                                         BOOL deferring,
                                         BOOL changedFromBaseline,
                                         long long entryStamp,
                                         long long snapshotStamp) {
    // A differing fresh entry under deferral re-stamps only
    // when it also changed from the initial collect (the
    // baseline): that is an edit made during the round-trip,
    // whose deferral stamp (epoch 1 / last-synced+1) is not
    // its real time. A fresh entry identical to the baseline
    // that merely differs from the merged snapshot is the
    // pre-existing local value that already lost the initial
    // merge to the cloud copy; restamping it crowned the
    // loser and pushed it back over the intervening cloud
    // edit (or resurrecting tombstone) on the converge round.
    // The caller re-stamps to MAX(now, snapshot + 1), capped.
    // hasSnapshot / stamps stay in the signature for the
    // caller's snapshot math.
    (void)hasSnapshot;
    (void)entryStamp;
    (void)snapshotStamp;
    return differs && deferring && changedFromBaseline;
}

NSInteger LCUpdaterSyncHTTPStatusForDelegate(NSInteger status,
                                             BOOL hasError,
                                             BOOL tooLarge) {
    return (hasError || tooLarge) ? 0 : status;
}

static LCUpdaterSyncMergeResult *LCMergeEntriesInternal(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable localEntries,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable remoteEntries,
    NSDate *now, BOOL pruneExpiredTombstones) {
    double nowEpoch = [now isKindOfClass:[NSDate class]]
                          ? [now timeIntervalSince1970]
                          : [[NSDate date] timeIntervalSince1970];
    if (!isfinite(nowEpoch) || nowEpoch < 0) {
        nowEpoch = [[NSDate date] timeIntervalSince1970];
    }
    long long nowSeconds = (long long)floor(nowEpoch);

    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *winners =
        [NSMutableDictionary dictionary];
    NSUInteger droppedLocal = 0;
    NSUInteger droppedRemote = 0;
    NSUInteger droppedOverCap = 0;
    NSMutableArray<NSString *> *droppedLocalDescriptors =
        [NSMutableArray array];
    NSMutableArray<NSString *> *droppedRemoteDescriptors =
        [NSMutableArray array];
    NSMutableArray<NSString *> *droppedLocalKeys = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *>
        *droppedLocalValueCanonicalJSONs = [NSMutableDictionary dictionary];
    NSUInteger droppedLocalUnreadable = 0;
    NSUInteger clampedCount = 0;

    NSArray<NSArray *> *sides = @[
        [localEntries isKindOfClass:[NSArray class]] ? localEntries : @[],
        [remoteEntries isKindOfClass:[NSArray class]] ? remoteEntries : @[],
    ];
    for (NSUInteger side = 0; side < sides.count; side++) {
        BOOL isRemote = side == 1;
        for (id rawEntry in sides[side]) {
            BOOL clamped = NO;
            NSDictionary<NSString *, id> *entry =
                LCSanitizedEntryInternal(rawEntry, isRemote, nowSeconds, &clamped);
            if (!entry) {
                if (isRemote) {
                    droppedRemote++;
                    if (droppedRemoteDescriptors.count < 8) {
                        [droppedRemoteDescriptors
                            addObject:LCDroppedEntryDescriptor(rawEntry)];
                    }
                } else {
                    droppedLocal++;
                    if (droppedLocalDescriptors.count < 8) {
                        [droppedLocalDescriptors
                            addObject:LCDroppedEntryDescriptor(rawEntry)];
                    }
                    NSString *droppedKey = LCDroppedEntryKey(rawEntry);
                    if (!droppedKey) {
                        droppedLocalUnreadable++;
                    } else {
                        if (![droppedLocalKeys
                                containsObject:droppedKey]) {
                            [droppedLocalKeys addObject:droppedKey];
                        }
                        // Capture the original dropped value
                        // for the quarantine hash (see the
                        // property doc): a later recollect may
                        // already hold an edit made during the
                        // round-trip. First drop per key wins.
                        NSDictionary *rawDictionary =
                            [rawEntry isKindOfClass:
                                          [NSDictionary class]]
                                ? (NSDictionary *)rawEntry
                                : nil;
                        id rawValue = rawDictionary[@"value"];
                        if (rawValue &&
                            !droppedLocalValueCanonicalJSONs
                                 [droppedKey] &&
                            [NSJSONSerialization
                                isValidJSONObject:@{@"v" : rawValue}]) {
                            NSData *canonical = LCCanonicalJSON(
                                @{@"v" : rawValue});
                            if (canonical.length > 0 &&
                                canonical.length <= 1000000) {
                                droppedLocalValueCanonicalJSONs
                                    [droppedKey] =
                                    [[NSString alloc]
                                        initWithData:canonical
                                            encoding:
                                                NSUTF8StringEncoding];
                            }
                        }
                    }
                }
                continue;
            }
            if (clamped) {
                clampedCount++;
            }
            NSString *key = [NSString stringWithFormat:@"%@\x1f%@",
                                                       entry[@"kind"], entry[@"id"]];
            NSDictionary<NSString *, id> *existing = winners[key];
            if (!existing || LCCandidateWins(entry, existing)) {
                winners[key] = entry;
            }
        }
    }

    // Prune expired tombstones after winner selection, so an
    // expired tombstone still beats (and then removes) an older
    // live entry present in the same merge. Parsing a remote
    // payload does NOT prune: the engine merges the parsed
    // entries against local ones afterwards, and an expired
    // tombstone pruned at parse time never got to beat the
    // local live entry it deleted, resurrecting it. The
    // local+remote merge prunes after winning, as here.
    NSMutableArray<NSDictionary<NSString *, id> *> *merged =
        [NSMutableArray arrayWithCapacity:winners.count];
    NSUInteger pruned = 0;
    long long tombstoneCutoff = nowSeconds - (long long)LCUpdaterSyncTombstoneRetention;
    for (NSDictionary<NSString *, id> *entry in winners.allValues) {
        BOOL isTombstone = [entry[@"deleted"] boolValue];
        // The translation singleton tombstone is the
        // anti-rollback record for purged API keys: pruning
        // it after retention let a replayed pre-purge
        // envelope resurrect the keys. One entry, kept
        // indefinitely; a legitimate re-add stamped after
        // it still wins the merge.
        BOOL antiRollback =
            [entry[@"kind"]
                isEqualToString:LCUpdaterSyncKindTranslation];
        if (pruneExpiredTombstones && isTombstone &&
            !antiRollback &&
            [entry[@"updatedAt"] longLongValue] < tombstoneCutoff) {
            pruned++;
            continue;
        }
        [merged addObject:entry];
    }

    if (merged.count > LCUpdaterSyncMaxEntries) {
        // Keep the most recently updated entries; deterministic
        // (kind, id) order breaks timestamp ties.
        [merged sortUsingComparator:^NSComparisonResult(id lhs, id rhs) {
            NSDictionary<NSString *, id> *a = lhs;
            NSDictionary<NSString *, id> *b = rhs;
            long long aTime = [a[@"updatedAt"] longLongValue];
            long long bTime = [b[@"updatedAt"] longLongValue];
            if (aTime != bTime) {
                return aTime > bTime ? NSOrderedAscending : NSOrderedDescending;
            }
            NSComparisonResult kindOrder = [a[@"kind"] compare:b[@"kind"]];
            return kindOrder != NSOrderedSame ? kindOrder
                                              : [a[@"id"] compare:b[@"id"]];
        }];
        droppedOverCap += merged.count - LCUpdaterSyncMaxEntries;
        [merged removeObjectsInRange:
                    NSMakeRange(LCUpdaterSyncMaxEntries,
                                merged.count - LCUpdaterSyncMaxEntries)];
    }

    [merged sortUsingComparator:^NSComparisonResult(id lhs, id rhs) {
        NSDictionary<NSString *, id> *a = lhs;
        NSDictionary<NSString *, id> *b = rhs;
        NSComparisonResult kindOrder = [a[@"kind"] compare:b[@"kind"]];
        return kindOrder != NSOrderedSame ? kindOrder : [a[@"id"] compare:b[@"id"]];
    }];

    LCUpdaterSyncMergeResult *result = [[LCUpdaterSyncMergeResult alloc] initInternal];
    result.entries = [merged copy];
    result.clockClamped = clampedCount > 0;
    result.clampedEntryCount = clampedCount;
    result.clockClampLimit =
        nowSeconds + (long long)LCUpdaterSyncMaxClockSkew;
    result.droppedEntryCount =
        droppedLocal + droppedRemote + droppedOverCap;
    result.droppedLocalEntryCount = droppedLocal;
    result.droppedRemoteEntryCount = droppedRemote;
    result.droppedOverCapEntryCount = droppedOverCap;
    result.droppedLocalDescriptors = [droppedLocalDescriptors copy];
    result.droppedRemoteDescriptors = [droppedRemoteDescriptors copy];
    result.droppedLocalKeys = [droppedLocalKeys copy];
    result.droppedLocalUnreadableCount = droppedLocalUnreadable;
    result.droppedLocalValueCanonicalJSONs =
        [droppedLocalValueCanonicalJSONs copy];
    result.prunedTombstoneCount = pruned;
    return result;
}


LCUpdaterSyncMergeResult *LCUpdaterSyncMergeEntries(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable localEntries,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable remoteEntries,
    NSDate *now) {
    return LCMergeEntriesInternal(localEntries, remoteEntries, now, YES);
}

LCUpdaterSyncMergeResult *LCUpdaterSyncResultByFreezingClampedStamps(
    LCUpdaterSyncMergeResult *result,
    NSDictionary<NSString *, NSDictionary<NSString *, id> *> *metaRecords) {
    if (!result || !result.clockClamped || !metaRecords.count) {
        return result;
    }
    NSMutableArray<NSDictionary<NSString *, id> *> *entries =
        [NSMutableArray arrayWithCapacity:result.entries.count];
    BOOL changed = NO;
    for (NSDictionary<NSString *, id> *entry in result.entries) {
        long long stamp = [entry[@"updatedAt"] longLongValue];
        NSDictionary<NSString *, id> *record = nil;
        if (stamp >= result.clockClampLimit) {
            NSString *key = [NSString
                stringWithFormat:@"%@\n%@", entry[@"kind"], entry[@"id"]];
            id candidate = metaRecords[key];
            record = [candidate isKindOfClass:[NSDictionary class]]
                         ? candidate
                         : nil;
        }
        long long frozen = 0;
        if (record) {
            id recordStamp = record[@"t"];
            long long recordTime =
                ([recordStamp isKindOfClass:[NSNumber class]] &&
                 !LCSyncPayloadIsBoolNumber((NSNumber *)recordStamp))
                    ? [(NSNumber *)recordStamp longLongValue]
                    : 0;
            BOOL sameState;
            if ([entry[@"deleted"] boolValue]) {
                // A tombstone has no value identity: del
                // state alone cannot distinguish this
                // deletion from an earlier one whose
                // resurrect this device never synced.
                // Require the same deleting device at
                // least; a same-device delete-resurrect-
                // redelete under clock skew + offline
                // remains indistinguishable and can still
                // freeze to the old bound (documented
                // residual, needs a deletion generation
                // in the protocol to close).
                sameState =
                    LCUpdaterSyncSafeBoolValue(record[@"del"], NO) &&
                    [record[@"d"] isKindOfClass:[NSString class]] &&
                    [record[@"d"] isEqualToString:
                        entry[@"deviceId"] ?: @""];
            } else {
                NSString *json = [[NSString alloc]
                    initWithData:LCCanonicalJSON(
                                     @{@"v" : entry[@"value"]
                                                  ?: [NSNull null]})
                        encoding:NSUTF8StringEncoding];
                NSString *hash =
                    json.length ? LCSyncSHA256Hex(json) : nil;
                sameState = hash.length &&
                            [hash isEqualToString:record[@"h"] ?: @""];
            }
            if (sameState && recordTime > 0 && recordTime < stamp) {
                frozen = recordTime;
            }
        }
        if (frozen > 0) {
            NSMutableDictionary *copy = [entry mutableCopy];
            copy[@"updatedAt"] = @(frozen);
            [entries addObject:[copy copy]];
            changed = YES;
        } else {
            [entries addObject:entry];
        }
    }
    if (!changed) {
        return result;
    }
    LCUpdaterSyncMergeResult *frozenResult =
        [[LCUpdaterSyncMergeResult alloc] initInternal];
    frozenResult.entries = [entries copy];
    frozenResult.clockClamped = result.clockClamped;
    frozenResult.clampedEntryCount = result.clampedEntryCount;
    frozenResult.clockClampLimit = result.clockClampLimit;
    frozenResult.droppedEntryCount = result.droppedEntryCount;
    frozenResult.droppedLocalEntryCount =
        result.droppedLocalEntryCount;
    frozenResult.droppedRemoteEntryCount =
        result.droppedRemoteEntryCount;
    frozenResult.droppedOverCapEntryCount =
        result.droppedOverCapEntryCount;
    frozenResult.droppedLocalDescriptors =
        result.droppedLocalDescriptors;
    frozenResult.droppedRemoteDescriptors =
        result.droppedRemoteDescriptors;
    frozenResult.droppedLocalKeys = result.droppedLocalKeys;
    frozenResult.droppedLocalUnreadableCount =
        result.droppedLocalUnreadableCount;
    frozenResult.droppedLocalValueCanonicalJSONs =
        result.droppedLocalValueCanonicalJSONs;
    frozenResult.prunedTombstoneCount = result.prunedTombstoneCount;
    return frozenResult;
}

static NSString *LCEntryKeyForEntry(NSDictionary<NSString *, id> *entry) {
    return [NSString stringWithFormat:@"%@\n%@", entry[@"kind"], entry[@"id"]];
}

/// Value identity of an entry: deleted flag plus canonical value
/// JSON. Timestamps/deviceId deliberately excluded — a re-stamp of
/// the same value is not a conflict loss.
static NSString *LCEntryValueIdentity(NSDictionary<NSString *, id> *entry) {
    if ([entry[@"deleted"] boolValue]) {
        return @"deleted";
    }
    NSData *data = [NSJSONSerialization
        dataWithJSONObject:@{@"v" : entry[@"value"] ?: [NSNull null]}
                   options:NSJSONWritingSortedKeys
                     error:NULL];
    NSString *json = data ? [[NSString alloc] initWithData:data
                                                  encoding:NSUTF8StringEncoding]
                          : nil;
    return json ?: @"invalid";
}

static BOOL LCEntriesEqualWithClampLimit(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable lhs,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable rhs,
    long long clampLimit) {
    NSMutableDictionary<NSString *, NSString *> *left =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *right =
        [NSMutableDictionary dictionary];
    NSArray *sides = @[ lhs ?: @[], rhs ?: @[] ];
    for (NSUInteger index = 0; index < sides.count; index++) {
        NSArray *side = sides[index];
        NSMutableDictionary *target = index == 0 ? left : right;
        if (![side isKindOfClass:[NSArray class]]) {
            return NO;
        }
        for (id raw in side) {
            NSDictionary *entry = LCSanitizedEntryInternal(raw, NO, 0, NULL);
            if (!entry) {
                return NO;
            }
            NSString *key = LCEntryKeyForEntry(entry);
            if (target[key]) {
                // Duplicate kind/id within one side: malformed
                // input, never silently keep only the last copy.
                return NO;
            }
            NSDictionary *compared = entry;
            if ([entry[@"updatedAt"] longLongValue] > clampLimit) {
                NSMutableDictionary *clamped = [entry mutableCopy];
                clamped[@"updatedAt"] = @(clampLimit);
                compared = clamped;
            }
            target[key] =
                [[NSString alloc] initWithData:LCCanonicalJSON(compared)
                                      encoding:NSUTF8StringEncoding] ?: @"";
        }
    }
    return [left isEqualToDictionary:right];
}

BOOL LCUpdaterSyncEntriesEqual(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable lhs,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable rhs) {
    return LCEntriesEqualWithClampLimit(lhs, rhs, LLONG_MAX);
}

BOOL LCUpdaterSyncEntriesEqualWithClockClampLimit(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable lhs,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable rhs,
    long long clampLimit) {
    if (clampLimit <= 0) {
        return LCEntriesEqualWithClampLimit(lhs, rhs, LLONG_MAX);
    }
    return LCEntriesEqualWithClampLimit(lhs, rhs, clampLimit);
}

NSUInteger LCUpdaterSyncConflictLossCount(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable localEntries,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable mergedEntries,
    NSSet<NSString *> *_Nullable genuineKeys) {
    if (!genuineKeys.count ||
        ![localEntries isKindOfClass:[NSArray class]]) {
        return 0;
    }
    NSMutableDictionary<NSString *, NSDictionary *> *mergedByKey =
        [NSMutableDictionary dictionary];
    if ([mergedEntries isKindOfClass:[NSArray class]]) {
        for (id raw in mergedEntries) {
            NSDictionary *entry = LCSanitizedEntryInternal(raw, NO, 0, NULL);
            if (entry) {
                mergedByKey[LCEntryKeyForEntry(entry)] = entry;
            }
        }
    }
    NSUInteger losses = 0;
    NSMutableSet<NSString *> *counted = [NSMutableSet set];
    for (id raw in localEntries) {
        NSDictionary *entry = LCSanitizedEntryInternal(raw, NO, 0, NULL);
        if (!entry) {
            continue;
        }
        NSString *key = LCEntryKeyForEntry(entry);
        if (![genuineKeys containsObject:key] || [counted containsObject:key]) {
            continue;
        }
        [counted addObject:key];
        NSDictionary *winner = mergedByKey[key];
        if (!winner ||
            ![LCEntryValueIdentity(winner)
                isEqualToString:LCEntryValueIdentity(entry)]) {
            losses++;
        }
    }
    return losses;
}

#pragma mark - Payload dictionary

NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncPayloadDictionary(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable entries, NSString *deviceId,
    NSDate *updatedAt) {
    NSString *cleanDeviceID =
        LCTrimmedIdentifier(deviceId, LCUpdaterSyncMaxDeviceIDLength);
    if (!cleanDeviceID || ![updatedAt isKindOfClass:[NSDate class]]) {
        return nil;
    }
    double epoch = [updatedAt timeIntervalSince1970];
    if (!isfinite(epoch) || epoch < 0 || epoch > (double)kSyncPayloadMaxUpdatedAt) {
        return nil;
    }
    LCUpdaterSyncMergeResult *merged =
        LCUpdaterSyncMergeEntries(entries, nil, updatedAt);
    // Fail closed like the parse side: silently truncating
    // invalid or over-cap entries here would write the
    // deletion of those entries to the cloud copy. Callers
    // pass already-sanitized merged entries, so a drop means
    // a contract violation upstream, not user data to trim.
    if (merged.droppedEntryCount > 0) {
        return nil;
    }
    return @{
        @"v" : @1,
        @"deviceId" : cleanDeviceID,
        @"updatedAt" : @((long long)floor(epoch)),
        @"entries" : merged.entries,
    };
}

LCUpdaterSyncMergeResult *_Nullable LCUpdaterSyncParsePayloadDictionary(
    NSDictionary<NSString *, id> *_Nullable payload, NSDate *now,
    NSError *_Nullable *_Nullable error) {
    if (![payload isKindOfClass:[NSDictionary class]] ||
        ![now isKindOfClass:[NSDate class]]) {
        LCSetPayloadError(error, LCUpdaterSyncPayloadErrorInvalidPayload,
                          @"Sync payload is invalid.");
        return nil;
    }
    id version = payload[@"v"];
    if (![version isKindOfClass:[NSNumber class]] ||
        LCSyncPayloadIsBoolNumber((NSNumber *)version) ||
        [(NSNumber *)version doubleValue] != 1) {
        LCSetPayloadError(error, LCUpdaterSyncPayloadErrorInvalidPayload,
                          @"Sync payload version is invalid.");
        return nil;
    }
    if (!LCTrimmedIdentifier(payload[@"deviceId"], LCUpdaterSyncMaxDeviceIDLength)) {
        LCSetPayloadError(error, LCUpdaterSyncPayloadErrorInvalidPayload,
                          @"Sync payload device is invalid.");
        return nil;
    }
    id updatedValue = payload[@"updatedAt"];
    if (![updatedValue isKindOfClass:[NSNumber class]] ||
        LCSyncPayloadIsBoolNumber((NSNumber *)updatedValue) ||
        !isfinite([(NSNumber *)updatedValue doubleValue]) ||
        [(NSNumber *)updatedValue doubleValue] < 0 ||
        [(NSNumber *)updatedValue doubleValue] > (double)kSyncPayloadMaxUpdatedAt) {
        LCSetPayloadError(error, LCUpdaterSyncPayloadErrorInvalidPayload,
                          @"Sync payload timestamp is invalid.");
        return nil;
    }
    id entries = payload[@"entries"];
    if (![entries isKindOfClass:[NSArray class]]) {
        LCSetPayloadError(error, LCUpdaterSyncPayloadErrorInvalidPayload,
                          @"Sync payload entries are invalid.");
        return nil;
    }
    if ([(NSArray *)entries count] > LCUpdaterSyncMaxEntries) {
        LCSetPayloadError(error, LCUpdaterSyncPayloadErrorTooManyEntries,
                          @"Sync payload has too many entries.");
        return nil;
    }
    // Empty local side: parse = sanitize + clamp + dedupe.
    // Expired tombstones are retained here so they can still
    // beat a local live entry in the engine's merge; that
    // merge prunes them after winning.
    return LCMergeEntriesInternal(nil, (NSArray *)entries, now, NO);
}

#pragma mark - Sync policy helpers

BOOL LCUpdaterSyncETagFastPathAllowed(BOOL metaEmpty, BOOL dirty,
                                      NSUInteger incompleteKindCount) {
    return !metaEmpty && !dirty && incompleteKindCount == 0;
}

BOOL LCUpdaterSyncEnableConfirmMatches(NSString *_Nullable password,
                                       NSString *_Nullable confirm) {
    return password.length > 0 && confirm.length > 0 &&
           [password isEqualToString:confirm];
}

NSDictionary<NSString *, id> *LCUpdaterSyncEntrySizeReport(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable entries,
    NSUInteger budget) {
    NSMutableDictionary<NSString *, NSMutableDictionary *> *byKind =
        [NSMutableDictionary dictionary];
    NSUInteger total = 0;
    if ([entries isKindOfClass:[NSArray class]]) {
        for (id raw in entries) {
            NSDictionary *entry =
                [raw isKindOfClass:[NSDictionary class]] ? raw : nil;
            NSString *kind =
                [entry[@"kind"] isKindOfClass:[NSString class]]
                    ? entry[@"kind"]
                    : @"unknown";
            NSUInteger bytes = entry ? LCCanonicalJSON(entry).length : 0;
            total += bytes;
            NSMutableDictionary *row = byKind[kind];
            if (!row) {
                row = [@{@"kind" : kind, @"bytes" : @0, @"count" : @0}
                    mutableCopy];
                byKind[kind] = row;
            }
            row[@"bytes"] = @([row[@"bytes"] unsignedIntegerValue] + bytes);
            row[@"count"] = @([row[@"count"] unsignedIntegerValue] + 1);
        }
    }
    NSMutableArray *largest = [byKind.allValues mutableCopy];
    [largest sortUsingComparator:^NSComparisonResult(id lhs, id rhs) {
        NSUInteger a = [lhs[@"bytes"] unsignedIntegerValue];
        NSUInteger b = [rhs[@"bytes"] unsignedIntegerValue];
        if (a != b) {
            return a > b ? NSOrderedAscending : NSOrderedDescending;
        }
        return [lhs[@"kind"] compare:rhs[@"kind"]];
    }];
    if (largest.count > 3) {
        [largest removeObjectsInRange:NSMakeRange(3, largest.count - 3)];
    }
    return @{
        @"totalBytes" : @(total),
        @"overBudget" : @(total > budget),
        @"largestKinds" : [largest copy],
    };
}

NSArray<NSString *> *LCUpdaterSyncGistIdsToDeleteAfterRotation(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable candidates,
    NSString *_Nullable keepGistId) {
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    if (![candidates isKindOfClass:[NSArray class]]) {
        return [ids copy];
    }
    for (id raw in candidates) {
        NSDictionary *candidate =
            [raw isKindOfClass:[NSDictionary class]] ? raw : nil;
        NSString *gistId =
            [candidate[@"id"] isKindOfClass:[NSString class]]
                ? candidate[@"id"]
                : nil;
        if (!gistId.length || [gistId isEqualToString:keepGistId ?: @""] ||
            [ids containsObject:gistId]) {
            continue;
        }
        [ids addObject:gistId];
    }
    return [ids copy];
}

LCUpdaterSyncDroppedDecision LCUpdaterSyncDroppedDecisionForCounts(
    NSUInteger remoteDroppedCount, NSUInteger overCapDroppedCount,
    NSUInteger localDroppedCount, NSUInteger localUnreadableCount,
    NSArray<NSString *> *droppedLocalKeys,
    NSSet<NSString *> *remoteKeys, NSSet<NSString *> *metaLiveKeys) {
    if (remoteDroppedCount > 0) {
        return LCUpdaterSyncDroppedFailRemote;
    }
    if (overCapDroppedCount > 0) {
        return LCUpdaterSyncDroppedFailOverCap;
    }
    if (localDroppedCount == 0) {
        return LCUpdaterSyncDroppedProceed;
    }
    // An unreadable kind/id cannot prove non-overlap.
    if (localUnreadableCount > 0) {
        return LCUpdaterSyncDroppedFailLocalOverlap;
    }
    for (NSString *key in droppedLocalKeys ?: @[]) {
        if ([remoteKeys containsObject:key] ||
            [metaLiveKeys containsObject:key]) {
            return LCUpdaterSyncDroppedFailLocalOverlap;
        }
    }
    return LCUpdaterSyncDroppedQuarantineLocal;
}

NSArray<NSString *> *LCUpdaterSyncPendingCleanupIdsFromStoredValue(
    id storedValue) {
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    NSArray *raw = nil;
    if ([storedValue isKindOfClass:[NSString class]]) {
        // Legacy single-slot marker written by older builds.
        raw = @[ storedValue ];
    } else if ([storedValue isKindOfClass:[NSArray class]]) {
        raw = storedValue;
    }
    for (id item in raw ?: @[]) {
        if ([item isKindOfClass:[NSString class]] &&
            [item length] > 0 && ![ids containsObject:item]) {
            [ids addObject:item];
        }
    }
    return [ids copy];
}

NSArray<NSString *> *LCUpdaterSyncPendingCleanupIdsByAddingId(
    NSArray<NSString *> *pendingIds, NSString *gistId) {
    NSArray<NSString *> *ids =
        LCUpdaterSyncPendingCleanupIdsFromStoredValue(pendingIds);
    if (!gistId.length || [ids containsObject:gistId]) {
        return ids;
    }
    return [ids arrayByAddingObject:gistId];
}

NSArray<NSString *> *LCUpdaterSyncPendingCleanupIdsByRemovingIds(
    NSArray<NSString *> *pendingIds, NSSet<NSString *> *provenIds) {
    NSMutableArray<NSString *> *remaining = [NSMutableArray array];
    for (NSString *gistId in
         LCUpdaterSyncPendingCleanupIdsFromStoredValue(pendingIds)) {
        if (![provenIds containsObject:gistId]) {
            [remaining addObject:gistId];
        }
    }
    return [remaining copy];
}

LCUpdaterSyncPendingCleanupState LCUpdaterSyncPendingCleanupStateForIds(
    NSArray<NSString *> *pendingIds, NSString *storedGistId,
    BOOL verifyFailed) {
    NSArray<NSString *> *ids =
        LCUpdaterSyncPendingCleanupIdsFromStoredValue(pendingIds);
    if (!ids.count) {
        return LCUpdaterSyncPendingCleanupNone;
    }
    if (!storedGistId.length || ![ids containsObject:storedGistId]) {
        return LCUpdaterSyncPendingCleanupStranded;
    }
    return verifyFailed ? LCUpdaterSyncPendingCleanupVerifyBlocked
                        : LCUpdaterSyncPendingCleanupRetry;
}

BOOL LCUpdaterSyncPendingCleanupShouldWarnIds(
    NSArray<NSString *> *pendingIds) {
    return LCUpdaterSyncPendingCleanupIdsFromStoredValue(pendingIds)
               .count > 0;
}

BOOL LCUpdaterSyncPendingCleanupShouldRetryIds(
    NSArray<NSString *> *pendingIds, NSString *storedGistId,
    BOOL verifyFailed) {
    return LCUpdaterSyncPendingCleanupStateForIds(
               pendingIds, storedGistId, verifyFailed) ==
           LCUpdaterSyncPendingCleanupRetry;
}

LCUpdaterSyncPendingCleanupState LCUpdaterSyncPendingCleanupStateFor(
    NSString *pendingCleanupGistId, NSString *storedGistId,
    BOOL verifyFailed) {
    return LCUpdaterSyncPendingCleanupStateForIds(
        LCUpdaterSyncPendingCleanupIdsFromStoredValue(
            pendingCleanupGistId),
        storedGistId, verifyFailed);
}

BOOL LCUpdaterSyncPendingCleanupShouldWarn(
    NSString *pendingCleanupGistId) {
    return pendingCleanupGistId.length > 0;
}

BOOL LCUpdaterSyncPendingCleanupShouldRetry(
    NSString *pendingCleanupGistId, NSString *storedGistId,
    BOOL verifyFailed) {
    return LCUpdaterSyncPendingCleanupStateFor(
               pendingCleanupGistId, storedGistId, verifyFailed) ==
           LCUpdaterSyncPendingCleanupRetry;
}

BOOL LCUpdaterSyncTranslationValueHasUnknownProvider(
    NSDictionary<NSString *, id> *value,
    NSArray<NSString *> *knownProviders) {
    if (![value isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSSet<NSString *> *known =
        [NSSet setWithArray:knownProviders ?: @[]];
    id provider = value[@"provider"];
    if ([provider isKindOfClass:[NSString class]] &&
        [(NSString *)provider length] > 0 &&
        ![known containsObject:provider]) {
        return YES;
    }
    id providers = value[@"providers"];
    if ([providers isKindOfClass:[NSDictionary class]]) {
        for (id candidate in (NSDictionary *)providers) {
            if (![candidate isKindOfClass:[NSString class]] ||
                ![known containsObject:candidate]) {
                return YES;
            }
        }
    }
    return NO;
}

BOOL LCUpdaterSyncUIPrefsValueHasUnknownEnum(
    NSDictionary<NSString *, id> *value) {
    if (![value isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSDictionary<NSString *, NSSet<NSString *> *> *known = @{
        @"entryMode" : [NSSet setWithArray:@[
            @"sourcesOverlay", @"sourcesOverlayHideTweaks",
            @"nativeTab", @"replaceSources", @"floating",
        ]],
        @"browseLayout" : [NSSet setWithArray:@[
            @"list", @"grid4", @"grid3", @"cards",
        ]],
        @"browseSort" : [NSSet setWithArray:@[
            @"default", @"recent", @"name",
        ]],
    };
    for (NSString *field in known) {
        id stored = value[field];
        if ([stored isKindOfClass:[NSString class]] &&
            [(NSString *)stored length] > 0 &&
            ![known[field] containsObject:stored]) {
            return YES;
        }
    }
    return NO;
}

NSDictionary<NSString *, id> *LCUpdaterSyncValueByPreservingUnknownFields(
    NSDictionary<NSString *, id> *value,
    NSDictionary<NSString *, id> *remoteValue,
    NSSet<NSString *> *knownKeys) {
    NSMutableDictionary<NSString *, id> *result =
        [NSMutableDictionary dictionary];
    if ([value isKindOfClass:[NSDictionary class]]) {
        [result addEntriesFromDictionary:value];
    }
    if ([remoteValue isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in remoteValue) {
            if (![knownKeys containsObject:key] && !result[key]) {
                result[key] = remoteValue[key];
            }
        }
    }
    return [result copy];
}

NSDictionary<NSString *, id> *LCUpdaterSyncKnownFieldsValue(
    NSString *kind, NSDictionary<NSString *, id> *value,
    NSArray<NSString *> *knownProviders) {
    if (![value isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    if ([kind isEqualToString:LCUpdaterSyncKindTranslation]) {
        NSMutableDictionary<NSString *, id> *result =
            [NSMutableDictionary dictionary];
        result[@"enabled"] = @([value[@"enabled"] boolValue]);
        NSString *provider =
            [value[@"provider"] isKindOfClass:[NSString class]]
                ? value[@"provider"]
                : nil;
        result[@"provider"] = provider.length ? provider : @"openai";
        NSString *baseURL =
            [value[@"baseURL"] isKindOfClass:[NSString class]]
                ? value[@"baseURL"]
                : nil;
        if (baseURL.length) {
            result[@"baseURL"] = baseURL;
        }
        NSSet<NSString *> *known =
            [NSSet setWithArray:knownProviders ?: @[]];
        NSMutableDictionary<NSString *, id> *providers =
            [NSMutableDictionary dictionary];
        NSDictionary *rawProviders =
            [value[@"providers"] isKindOfClass:[NSDictionary class]]
                ? value[@"providers"]
                : nil;
        for (NSString *candidate in rawProviders) {
            if (![known containsObject:candidate]) {
                continue;
            }
            NSDictionary *entry =
                [rawProviders[candidate]
                        isKindOfClass:[NSDictionary class]]
                    ? rawProviders[candidate]
                    : nil;
            NSMutableDictionary<NSString *, id> *clean =
                [NSMutableDictionary dictionary];
            for (NSString *field in @[ @"apiKey", @"model" ]) {
                NSString *fieldValue =
                    [entry[field] isKindOfClass:[NSString class]]
                        ? entry[field]
                        : nil;
                if (fieldValue.length) {
                    clean[field] = fieldValue;
                }
            }
            if (clean.count) {
                providers[candidate] = [clean copy];
            }
        }
        result[@"providers"] = [providers copy];
        return [result copy];
    }
    if ([kind isEqualToString:LCUpdaterSyncKindUIPrefs]) {
        NSMutableDictionary<NSString *, id> *result =
            [NSMutableDictionary dictionary];
        for (NSString *field in @[
                 @"language", @"entryMode", @"browseLayout",
                 @"browseSort", @"sourceDetailSort",
             ]) {
            NSString *fieldValue =
                [value[field] isKindOfClass:[NSString class]]
                    ? value[field]
                    : nil;
            // Collect cannot reproduce over-long language /
            // detail-sort values (future spellings); the
            // projection drops them too, and apply preserves
            // the local field instead of clearing it, so the
            // pair reads as a clean apply and the graft in
            // the engine carries the future value through
            // pushes instead of a later edit deleting it.
            NSUInteger limit = [field isEqualToString:@"language"]
                                   ? 32
                                   : ([field isEqualToString:
                                                 @"sourceDetailSort"]
                                          ? 64
                                          : NSUIntegerMax);
            if (fieldValue.length && fieldValue.length <= limit) {
                result[field] = fieldValue;
            }
        }
        id archiveKeep = value[@"archiveKeep"];
        if ([archiveKeep isKindOfClass:[NSNumber class]] &&
            !LCSyncPayloadIsBoolNumber((NSNumber *)archiveKeep)) {
            result[@"archiveKeep"] = archiveKeep;
        }
        return [result copy];
    }
    return value;
}

BOOL LCUpdaterSyncGistIDValid(NSString *gistID) {
    if (![gistID isKindOfClass:[NSString class]] ||
        !gistID.length || gistID.length > 64) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"];
    return [gistID rangeOfCharacterFromSet:[allowed invertedSet]].location ==
           NSNotFound;
}
