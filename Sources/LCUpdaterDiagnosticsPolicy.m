// LCAppUpdater — diagnostics bundle redaction policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterDiagnosticsPolicy.h"
#import <math.h>

const NSUInteger LCUpdaterDiagnosticsLogLineLimit = 300;

NSString *LCUpdaterDiagnosticsRedactedURLString(NSString *rawURL) {
    if (![rawURL isKindOfClass:[NSString class]]) {
        return @"<redacted-url>";
    }
    NSString *trimmed = [rawURL stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSURLComponents *components =
        [NSURLComponents componentsWithString:trimmed];
    NSString *scheme = components.scheme.lowercaseString;
    if (!scheme.length) {
        return @"<redacted-url>";
    }
    if ([scheme isEqualToString:@"file"]) {
        return @"file://<local>";
    }
    NSString *host = components.host.lowercaseString;
    if (!host.length) {
        return [NSString stringWithFormat:@"%@://<redacted>", scheme];
    }
    // IPv6 hosts come back bracketed from NSURLComponents on some
    // systems and bare on others; normalize to bracketed.
    if ([host containsString:@":"] && ![host hasPrefix:@"["]) {
        host = [NSString stringWithFormat:@"[%@]", host];
    }
    NSNumber *port = components.port;
    if (port) {
        return [NSString stringWithFormat:@"%@://%@:%@",
                scheme, host, port];
    }
    return [NSString stringWithFormat:@"%@://%@", scheme, host];
}

/// Compiled-pattern cache shared by every pass. Patterns are
/// compiled once; a pattern that fails to compile yields nil and
/// its pass is skipped rather than crashing an export.
static NSRegularExpression *LCDiagnosticsRegex(
        NSString *pattern, NSRegularExpressionOptions options) {
    static NSMutableDictionary<NSString *, NSRegularExpression *> *cache;
    static NSMutableArray<NSString *> *cacheOrder;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
        cacheOrder = [NSMutableArray array];
    });
    NSString *cacheKey = [NSString stringWithFormat:@"%lu\n%@",
        (unsigned long)options, pattern];
    NSRegularExpression *regex;
    @synchronized (cache) {
        regex = cache[cacheKey];
        if (!regex) {
            regex = [NSRegularExpression
                regularExpressionWithPattern:pattern
                                     options:options
                                       error:nil];
            if (regex) {
                // B08 FIFO cap (patterns are internal constants,
                // but the cache must still be bounded).
                while (cache.count >= 128 && cacheOrder.count) {
                    [cache removeObjectForKey:cacheOrder.firstObject];
                    [cacheOrder removeObjectAtIndex:0];
                }
                cache[cacheKey] = regex;
                [cacheOrder addObject:cacheKey];
            }
        }
    }
    return regex;
}

/// One regex replacement pass.
static NSString *LCDiagnosticsReplaceWithOptions(
        NSString *text, NSString *pattern, NSString *template,
        NSRegularExpressionOptions options) {
    NSRegularExpression *regex = LCDiagnosticsRegex(pattern, options);
    if (!regex) {
        return text;
    }
    return [regex stringByReplacingMatchesInString:text
                                           options:0
                                             range:NSMakeRange(0, text.length)
                                      withTemplate:template];
}

static NSString *LCDiagnosticsReplace(NSString *text, NSString *pattern,
                                      NSString *template) {
    return LCDiagnosticsReplaceWithOptions(
        text, pattern, template,
        NSRegularExpressionCaseInsensitive);
}

/// Case-sensitive variant for camelCase credential names, where
/// the capital letter is the component boundary ("refreshToken",
/// "tokenValue") and prose lookalikes ("author:", "tokenize:")
/// must stay readable.
static NSString *LCDiagnosticsReplaceCaseSensitive(
        NSString *text, NSString *pattern, NSString *template) {
    return LCDiagnosticsReplaceWithOptions(text, pattern, template, 0);
}

/// Credential name components. A full assignment name may carry
/// any prefix/suffix components around one of these
/// ("access_token", "x-api-key", "client_secret", "session_id",
/// "auth-token", "signing_key", "sig"), so compound names cannot
/// slip past a bare-name pattern. Component boundaries keep prose
/// words that merely contain a component ("author:") unmatched.
static NSString *LCDiagnosticsCredentialNamePattern(void) {
    // Separators may be [_-.] ("session.id", "connect.sid");
    // concatenated spellings are cores of their own
    // ("ACCESSTOKEN", "licensekey", "2fasecret") because no
    // separator exists for the prefix rule to anchor on. A bare
    // "key" core covers every *_key compound ("license_key");
    // "monkey:" still cannot match, as no separator precedes
    // its "key". Over-scrubbing a "key:"/"pin:" value is
    // accepted; leaking one is not.
    return @"(?:[A-Za-z0-9]+[._-])*(?:(?:access|refresh|auth|id|session|bearer|csrf|xsrf)?token|"
           @"(?:client|app|shared|2fa|mfa|totp)?secret|password|passwd|passcode|passphrase|pwd|otp|pin|"
           @"sid|sessid|api[_-]?key|apikey|(?:license|encryption|master|consumer|ssh|activation|"
           @"product|access|private|signing|secret)key|key|auth|session|sessionid|signature|sig|credential|"
           @"bearer|cookie|csrf|xsrf|phpsessid|jsessionid|2fa|(?:unlock|verification|activation|redemption|device|"
           @"login|sms|one[_-]?time)[_-]?code|udid)s?(?:[._-][A-Za-z0-9]+)*";
}

/// Scrub container values of credential assignments:
/// {"token":{"value":"leak"}}. The quoted/unquoted passes stop
/// at the "{" (or eat it alone), leaving every nested member
/// readable, and a regex cannot balance nested braces — so
/// find each credential-assignment prefix ending at a "{" and
/// replace the whole balanced object (quotes and escapes
/// honoured, so a "}" inside a string does not end it early)
/// with {***} (arrays likewise with [***], B3-m4: the old
/// array regex stopped at the first ']', so
/// {"tokens":[["a"],["SECRET"]]} leaked the second
/// sub-array). An unterminated container (truncated log)
/// scrubs to end of text: its members are credential
/// material however much of it survived. Idempotent:
/// {***} / [***] re-scrub to themselves. Note the depth
/// counter tracks only the container's own bracket pair;
/// a mismatched closer of the other kind inside is just
/// content, and quotes are honoured either way.
static NSString *LCDiagnosticsScrubContainerValues(
        NSString *text, NSString *prefixPattern,
        NSRegularExpressionOptions options,
        unichar open, unichar close, NSString *replacement) {
    if (![text containsString:
            [NSString stringWithFormat:@"%C", open]]) {
        return text;
    }
    NSRegularExpression *regex =
        LCDiagnosticsRegex(prefixPattern, options);
    if (!regex) {
        return text;
    }
    NSArray<NSTextCheckingResult *> *matches =
        [regex matchesInString:text
                       options:0
                         range:NSMakeRange(0, text.length)];
    if (!matches.count) {
        return text;
    }
    NSMutableString *result = [NSMutableString string];
    NSUInteger cursor = 0;
    for (NSTextCheckingResult *match in matches) {
        NSUInteger objectStart = NSMaxRange(match.range);
        if (match.range.location < cursor) {
            // Nested inside an object already replaced whole.
            continue;
        }
        NSInteger depth = 0;
        unichar quote = 0;
        BOOL escaped = NO;
        NSUInteger end = text.length;
        BOOL closed = NO;
        for (NSUInteger i = objectStart; i < text.length; i++) {
            unichar c = [text characterAtIndex:i];
            if (quote) {
                if (escaped) {
                    escaped = NO;
                } else if (c == '\\') {
                    escaped = YES;
                } else if (c == quote) {
                    quote = 0;
                }
                continue;
            }
            if (c == '"' || c == '\'') {
                quote = c;
            } else if (c == open) {
                depth++;
            } else if (c == close) {
                depth--;
                if (depth == 0) {
                    end = i + 1;
                    closed = YES;
                    break;
                }
            }
        }
        [result appendString:[text substringWithRange:
            NSMakeRange(cursor, objectStart - cursor)]];
        [result appendString:replacement];
        cursor = end;
        if (!closed) {
            break;
        }
    }
    if (cursor < text.length) {
        [result appendString:[text substringFromIndex:cursor]];
    }
    return result;
}

/// Host part of a URL-looking token, or nil when the token is not
/// really an address. Keeps scheme (or "//") + host + port only.
static NSString *LCDiagnosticsRedactedURLToken(NSString *token) {
    NSString *rest = token;
    NSString *prefix = @"";
    NSRange schemeRange = [rest rangeOfString:@"://"];
    if (schemeRange.location != NSNotFound) {
        prefix = [[rest substringToIndex:schemeRange.location + 3]
            lowercaseString];
        rest = [rest substringFromIndex:schemeRange.location + 3];
    } else if ([rest hasPrefix:@"//"]) {
        prefix = @"//";
        rest = [rest substringFromIndex:2];
    } else {
        // Opaque scheme with a credential query
        // ("json:ghraw:xyz?access_token=…"): nothing is safe.
        NSRange colon = [rest rangeOfString:@":"];
        NSRange query = [rest rangeOfCharacterFromSet:
            [NSCharacterSet characterSetWithCharactersInString:@"?&#"]];
        if (colon.location != NSNotFound &&
            query.location != NSNotFound &&
            colon.location < query.location &&
            [rest rangeOfString:@"/"].location == NSNotFound) {
            return [NSString stringWithFormat:@"%@:<redacted>",
                    [rest substringToIndex:colon.location]
                        .lowercaseString];
        }
    }
    if ([prefix isEqualToString:@"file://"]) {
        return @"file://<local>";
    }
    // Userinfo ends at the last '@' before any path/query.
    NSUInteger authorityEnd = rest.length;
    for (NSUInteger i = 0; i < rest.length; i++) {
        unichar c = [rest characterAtIndex:i];
        if (c == '/' || c == '?' || c == '#') {
            authorityEnd = i;
            break;
        }
    }
    NSString *authority = [rest substringToIndex:authorityEnd];
    NSRange at = [authority rangeOfString:@"@"
                                  options:NSBackwardsSearch];
    if (at.location != NSNotFound) {
        authority = [authority substringFromIndex:at.location + 1];
    }
    if (!authority.length) {
        return nil;
    }
    // The one schemeless form kept whole: a GitHub owner/repo
    // identity in the sources list (no query/fragment/extra path).
    if (!prefix.length &&
        [authority.lowercaseString isEqualToString:@"github.com"]) {
        NSString *tail = [rest substringFromIndex:authorityEnd];
        NSArray<NSString *> *parts =
            [tail componentsSeparatedByString:@"/"];
        if (parts.count == 3 && [parts[1] length] &&
            [parts[2] length] &&
            [tail rangeOfCharacterFromSet:
                [NSCharacterSet characterSetWithCharactersInString:
                    @"?#@ \t"]].location == NSNotFound) {
            return token;
        }
    }
    return [prefix stringByAppendingString:authority.lowercaseString];
}

/// Trim trailing sentence punctuation and unmatched closing
/// brackets from a URL token, counting brackets once (linear):
/// "(see https://x.test/a_(b))." keeps the outer paren outside,
/// the balanced inner pair inside the redacted span.
static NSUInteger LCDiagnosticsTrimURLTail(NSString *text,
                                          NSUInteger start,
                                          NSUInteger end) {
    NSInteger paren = 0, bracket = 0, brace = 0;
    for (NSUInteger i = start; i < end; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '(') { paren++; }
        else if (c == ')') { paren--; }
        else if (c == '[') { bracket++; }
        else if (c == ']') { bracket--; }
        else if (c == '{') { brace++; }
        else if (c == '}') { brace--; }
    }
    while (end > start) {
        unichar c = [text characterAtIndex:end - 1];
        if (c == '.' || c == ',' || c == ';' || c == ':' ||
            c == '!' || c == '?' || c == '\'' || c == '"') {
            end--;
            continue;
        }
        if (c == ')' && paren < 0) { paren++; end--; continue; }
        if (c == ']' && bracket < 0) { bracket++; end--; continue; }
        if (c == '}' && brace < 0) { brace++; end--; continue; }
        break;
    }
    return end;
}

/// Replace every URL-looking run with its redacted form: scheme
/// URLs, protocol-relative URLs, schemeless host/path, IPv4/IPv6
/// authorities, and opaque-scheme tokens carrying a credential
/// query. A path containing a space is still one token when the
/// continuation looks like path/query text or the URL is quoted.
static NSString *LCDiagnosticsRedactURLsInText(NSString *text) {
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *host =
            @"(?:\\[[0-9A-Fa-f:]+\\]|(?:[A-Za-z0-9-]+\\.)+[A-Za-z]{2,}|"
            @"(?:\\d{1,3}\\.){3}\\d{1,3}|localhost)";
        NSString *pattern = [NSString stringWithFormat:
            @"(?:[A-Za-z][A-Za-z0-9+.-]*://[^\\s<>\"']+|//%@(?::\\d+)?(?:/[^\\s<>\"']*|\\?[^\\s<>\"']+|#[^\\s<>\"']+)?"
            @"|(?:[^\\s/@:<>\"']+(?::[^\\s/@<>\"']*)?@)?%@(?::\\d+)?(?:/[^\\s<>\"']*|\\?[^\\s<>\"']+|#[^\\s<>\"']+)"
            @"|[A-Za-z][A-Za-z0-9+.-]*:[^\\s<>\"'/]+[?&#][^\\s<>\"']+)",
            host, host];
        regex = [NSRegularExpression
            regularExpressionWithPattern:pattern
                                 options:0
                                   error:nil];
    });
    if (!regex) {
        return text;
    }
    NSMutableString *result = [NSMutableString string];
    NSUInteger cursor = 0;
    NSArray<NSTextCheckingResult *> *matches =
        [regex matchesInString:text
                       options:0
                         range:NSMakeRange(0, text.length)];
    for (NSTextCheckingResult *match in matches) {
        NSRange range = match.range;
        if (range.location < cursor) {
            continue;
        }
        NSUInteger end = range.location + range.length;
        // Quoted URL with a space in its path: extend to the
        // closing quote on the same line.
        if (range.location > 0) {
            unichar quote = [text characterAtIndex:range.location - 1];
            if (quote == '"' || quote == '\'') {
                NSUInteger scan = end;
                while (scan < text.length &&
                       [text characterAtIndex:scan] != quote &&
                       [text characterAtIndex:scan] != '\n') {
                    scan++;
                }
                if (scan < text.length &&
                    [text characterAtIndex:scan] == quote &&
                    scan > end) {
                    end = scan;
                }
            }
        }
        // Unquoted space-in-path: extend across a single space
        // when the next segment carries query/assignment/file
        // shape, or the token so far ends mid-path.
        for (NSUInteger extensions = 0; extensions < 4; extensions++) {
            if (end + 1 >= text.length ||
                [text characterAtIndex:end] != ' ') {
                break;
            }
            NSUInteger segStart = end + 1;
            NSUInteger segEnd = segStart;
            while (segEnd < text.length) {
                unichar c = [text characterAtIndex:segEnd];
                if (c == ' ' || c == '\t' || c == '\n' || c == '<' ||
                    c == '>' || c == '"' || c == '\'') {
                    break;
                }
                segEnd++;
            }
            if (segEnd == segStart) {
                break;
            }
            NSString *segment = [text substringWithRange:
                NSMakeRange(segStart, segEnd - segStart)];
            BOOL queryLike =
                [segment rangeOfCharacterFromSet:
                    [NSCharacterSet characterSetWithCharactersInString:
                        @"?&#="]].location != NSNotFound;
            BOOL fileLike = [segment rangeOfString:@"."
                options:NSBackwardsSearch].location != NSNotFound &&
                segEnd - segStart > 2;
            BOOL midPath = end > range.location &&
                [text characterAtIndex:end - 1] == '/';
            if (!queryLike && !fileLike && !midPath) {
                break;
            }
            end = segEnd;
        }
        end = LCDiagnosticsTrimURLTail(text, range.location, end);
        if (end <= range.location) {
            continue;
        }
        NSString *token = [text substringWithRange:
            NSMakeRange(range.location, end - range.location)];
        NSString *redacted = LCDiagnosticsRedactedURLToken(token);
        if (!redacted) {
            continue;
        }
        [result appendString:
            [text substringWithRange:NSMakeRange(cursor,
                                                 range.location - cursor)]];
        [result appendString:redacted];
        cursor = end;
    }
    [result appendString:[text substringFromIndex:cursor]];
    return result;
}

/// Percent-decode repeatedly (bounded) so double-encoded forms
/// are judged by what they ultimately spell.
static NSString *LCDiagnosticsPercentDecoded(NSString *token) {
    NSString *decoded = token;
    // Bounded, but deep enough that quadruple-encoded forms
    // are judged by what they ultimately spell.
    for (NSUInteger round = 0; round < 8; round++) {
        NSString *next = [decoded stringByRemovingPercentEncoding];
        if (!next || [next isEqualToString:decoded]) {
            break;
        }
        decoded = next;
    }
    return decoded;
}

/// YES when percent-decoded text carries a credential: a URL
/// (any path/query may hold one), a credential assignment or
/// query parameter, a labelled unlock/verification code, a
/// bare Basic/grouped-code/known-token shape, or an exact
/// known secret (partial percent-encoding of a saved value,
/// "hunt%65r2hunter2", decodes to the secret itself).
/// Plain encoded prose ("hello%20world", "name%3DJohn") is not.
static BOOL LCDiagnosticsDecodedLooksSensitive(
        NSString *decoded, NSArray<NSString *> *secrets) {
    if ([decoded containsString:@"://"] ||
        [decoded hasPrefix:@"//"]) {
        return YES;
    }
    for (id secret in secrets ?: @[]) {
        if ([secret isKindOfClass:[NSString class]] &&
            [secret length] >= 4 &&
            [decoded containsString:secret]) {
            return YES;
        }
    }
    static NSArray<NSRegularExpression *> *regexes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *name = LCDiagnosticsCredentialNamePattern();
        NSArray<NSString *> *patterns = @[
            [NSString stringWithFormat:
                @"\\b[_-]*%@\\s*[:=]", name],
            [NSString stringWithFormat:
                @"[?&#;][_-]*(?:%@|code|key)=", name],
            @"\\b(?:unlock|verification|activation|redemption|device)[_\\- ]?code\\b",
            @"(解锁码|兑换码|激活码|设备码|验证码|校验码|密码|密钥|令牌)",
            @"\\bcode\\s*=",
            // Bare shapes the literal passes scrub, judged
            // decoded too: Bearer values, grouped unlock-style
            // codes ("ABCD-1234"), known token shapes, JWTs,
            // UDIDs. Pure-digit groups (dates) stay, as literal.
            @"\\bbearer\\s+[A-Za-z0-9._~+/=-]{8,}",
            @"\\b(?=[A-Za-z0-9-]*[A-Za-z])(?=[A-Za-z0-9-]*[0-9])[A-Za-z0-9]{4}(?:-[A-Za-z0-9]{4}){1,}\\b",
            @"\\bgh[pousr]_[A-Za-z0-9]{20,}\\b",
            @"\\bgithub_pat_[A-Za-z0-9_]{20,}\\b",
            @"\\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}\\b",
            @"\\bxox[baprs]-[A-Za-z0-9-]{10,}\\b",
            @"\\b(?:AKIA|ASIA)[0-9A-Z]{12,}\\b",
            @"\\bAIza[0-9A-Za-z_-]{20,}\\b",
            @"\\bgsk_[A-Za-z0-9]{12,}\\b",
            @"\\bhf_[A-Za-z0-9]{12,}\\b",
            @"\\bglpat-[A-Za-z0-9_-]{12,}\\b",
            @"\\bnpm_[A-Za-z0-9]{12,}\\b",
            @"\\bxai-[A-Za-z0-9]{12,}\\b",
            @"\\b\\d{8,10}:[A-Za-z0-9_-]{30,}\\b",
            @"\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\b",
            @"\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}\\b",
            @"\\b[0-9A-Fa-f]{24,25}\\b",
            @"\\b[0-9A-Fa-f]{40}\\b",
        ];
        NSMutableArray<NSRegularExpression *> *compiled =
            [NSMutableArray array];
        for (NSString *pattern in patterns) {
            NSRegularExpression *regex = [NSRegularExpression
                regularExpressionWithPattern:pattern
                                     options:
                                         NSRegularExpressionCaseInsensitive
                                       error:nil];
            if (regex) {
                [compiled addObject:regex];
            }
        }
        regexes = [compiled copy];
    });
    for (NSRegularExpression *regex in regexes) {
        if ([regex firstMatchInString:decoded
                              options:0
                                range:NSMakeRange(0, decoded.length)]) {
            return YES;
        }
    }
    // Bare Basic base64 ("Basic dXNlcjpwYXNz"), mirroring the
    // literal pass. Case-sensitive on purpose: under the
    // case-insensitive list above, the [A-Z] lookahead would
    // match lowercase prose ("Basic authentication").
    static NSRegularExpression *basicRegex;
    static dispatch_once_t basicOnce;
    dispatch_once(&basicOnce, ^{
        basicRegex = [NSRegularExpression
            regularExpressionWithPattern:
                @"\\b(?i:basic)\\s+(?=[A-Za-z0-9+/=]*[0-9+/=]|"
                @"[A-Za-z0-9+/=]*[A-Z][A-Za-z0-9+/=]*[A-Z])[A-Za-z0-9+/]{4,}={0,2}(?![A-Za-z0-9+/=])"
                                 options:0
                                   error:nil];
    });
    return basicRegex &&
        [basicRegex firstMatchInString:decoded
                               options:0
                                 range:NSMakeRange(0, decoded.length)] != nil;
}

/// Whole percent-encoded forms slip past every literal pattern
/// above: "https%3A%2F%2Fhost%2Fa.json%3Fcode%3DSECRET" has no
/// "://", "?" or "=" for the URL/assignment passes to anchor
/// on, yet anyone can decode it. Judge each encoded token by
/// its decoded form: a decoded URL reduces to scheme + host
/// like a literal one, any other credential-bearing decoded
/// form is removed whole, and encoded prose is left untouched.
static NSString *LCDiagnosticsRedactPercentEncodedInText(
        NSString *text, NSArray<NSString *> *secrets) {
    if (![text containsString:@"%"]) {
        return text;
    }
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression
            regularExpressionWithPattern:
                @"[^\\s<>\"']*%[0-9A-Fa-f]{2}[^\\s<>\"']*"
                                 options:0
                                   error:nil];
    });
    if (!regex) {
        return text;
    }
    NSMutableString *result = [NSMutableString string];
    NSUInteger cursor = 0;
    NSArray<NSTextCheckingResult *> *matches =
        [regex matchesInString:text
                       options:0
                         range:NSMakeRange(0, text.length)];
    for (NSTextCheckingResult *match in matches) {
        NSRange range = match.range;
        if (range.location < cursor) {
            continue;
        }
        NSUInteger end = LCDiagnosticsTrimURLTail(
            text, range.location, range.location + range.length);
        if (end <= range.location) {
            continue;
        }
        NSString *token = [text substringWithRange:
            NSMakeRange(range.location, end - range.location)];
        NSString *decoded = LCDiagnosticsPercentDecoded(token);
        if ([decoded isEqualToString:token] ||
            !LCDiagnosticsDecodedLooksSensitive(decoded, secrets)) {
            continue;
        }
        NSString *replacement = @"***";
        if ([decoded containsString:@"://"] ||
            [decoded hasPrefix:@"//"]) {
            // The decoded token may carry leading prose glued
            // on by the encoding ("see%20https%3A%2F%2F…"):
            // redact from the scheme onward.
            NSRange scheme = [decoded rangeOfString:@"://"];
            NSString *urlPart = decoded;
            if (scheme.location != NSNotFound &&
                scheme.location > 0) {
                NSUInteger start = scheme.location;
                while (start > 0) {
                    unichar c = [decoded characterAtIndex:start - 1];
                    BOOL schemeChar =
                        (c >= 'A' && c <= 'Z') ||
                        (c >= 'a' && c <= 'z') ||
                        (c >= '0' && c <= '9') ||
                        c == '+' || c == '-' || c == '.';
                    if (!schemeChar) {
                        break;
                    }
                    start--;
                }
                urlPart = [decoded substringFromIndex:start];
            }
            replacement =
                LCDiagnosticsRedactedURLToken(urlPart) ?: @"***";
        }
        [result appendString:
            [text substringWithRange:NSMakeRange(cursor,
                                                 range.location - cursor)]];
        [result appendString:replacement];
        cursor = end;
    }
    [result appendString:[text substringFromIndex:cursor]];
    return result;
}

/// Decode \uXXXX escapes in a token (partial escapes
/// included: "sk-\u0061bc…" decodes to the secret even
/// though neither the exact spelling nor the sk- shape
/// regex matches the escaped form). Non-\u text passes
/// through unchanged.
static NSString *LCDiagnosticsUnicodeDecoded(NSString *token) {
    if (![token containsString:@"\\u"] &&
        ![token containsString:@"\\U"]) {
        return token;
    }
    NSMutableString *decoded =
        [NSMutableString stringWithCapacity:token.length];
    NSUInteger i = 0;
    while (i < token.length) {
        unichar c = [token characterAtIndex:i];
        if (c == '\\' && i + 5 < token.length &&
            ([token characterAtIndex:i + 1] == 'u' ||
             [token characterAtIndex:i + 1] == 'U')) {
            NSString *hex = [token substringWithRange:
                NSMakeRange(i + 2, 4)];
            NSScanner *scanner =
                [NSScanner scannerWithString:hex];
            unsigned int value = 0;
            if ([scanner scanHexInt:&value] &&
                scanner.isAtEnd) {
                [decoded appendFormat:@"%C", (unichar)value];
                i += 6;
                continue;
            }
        }
        [decoded appendFormat:@"%C", c];
        i++;
    }
    return decoded;
}

/// Partially \u-escaped forms, judged decoded like the
/// percent-encoded pass above: a token whose decoding
/// carries a credential (or an exact secret) is removed
/// whole; escaped prose is left untouched.
static NSString *LCDiagnosticsRedactUnicodeEscapedInText(
        NSString *text, NSArray<NSString *> *secrets) {
    if (![text containsString:@"\\u"] &&
        ![text containsString:@"\\U"]) {
        return text;
    }
    NSRegularExpression *regex = LCDiagnosticsRegex(
        @"[^\\s<>\"']*\\\\[uU][0-9A-Fa-f]{4}[^\\s<>\"']*", 0);
    if (!regex) {
        return text;
    }
    NSMutableString *result = [NSMutableString string];
    NSUInteger cursor = 0;
    for (NSTextCheckingResult *match in
             [regex matchesInString:text options:0
                              range:NSMakeRange(0, text.length)]) {
        NSRange range = match.range;
        if (range.location < cursor) {
            continue;
        }
        NSString *token = [text substringWithRange:range];
        NSString *decoded = LCDiagnosticsUnicodeDecoded(token);
        if ([decoded isEqualToString:token] ||
            !LCDiagnosticsDecodedLooksSensitive(decoded,
                                                secrets)) {
            continue;
        }
        [result appendString:[text substringWithRange:
            NSMakeRange(cursor, range.location - cursor)]];
        [result appendString:@"***"];
        cursor = range.location + range.length;
    }
    [result appendString:[text substringFromIndex:cursor]];
    return result;
}

static BOOL LCDiagnosticsDataContainsSecret(
        NSData *data, NSArray<NSString *> *secrets) {
    if (!data.length) {
        return NO;
    }
    for (id secret in secrets ?: @[]) {
        if (![secret isKindOfClass:[NSString class]] ||
            [(NSString *)secret length] < 4) {
            continue;
        }
        NSData *needle = [(NSString *)secret
            dataUsingEncoding:NSUTF8StringEncoding];
        if (needle.length &&
            [data rangeOfData:needle options:0
                        range:NSMakeRange(0, data.length)]
                    .location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

/// Base64 (standard or URL-safe, padded or not, folded
/// across lines) and hex tokens judged by their decoded
/// bytes: a secret embedded at any offset inside a longer
/// encoded blob has no enumerable spelling, but decoding
/// the token and searching for the exact secret catches
/// every offset. Only tokens whose decoding actually
/// contains a known secret are replaced, so ordinary
/// hashes/model ids that merely look encoded stay.
static NSString *LCDiagnosticsRedactEncodedTokensInText(
        NSString *text, NSArray<NSString *> *secrets) {
    BOOL anySecret = NO;
    for (id secret in secrets ?: @[]) {
        if ([secret isKindOfClass:[NSString class]] &&
            [(NSString *)secret length] >= 4) {
            anySecret = YES;
            break;
        }
    }
    if (!anySecret) {
        return text;
    }
    // Folded multi-line blocks first (PEM-style 64-column
    // wrapping breaks the single-token spelling), then
    // single tokens.
    for (NSString *pattern in @[
             @"(?m)^[A-Za-z0-9+/=_-]{16,}(?:\\r?\\n[A-Za-z0-9+/=_-]{4,})+",
             @"[A-Za-z0-9][A-Za-z0-9+/=_-]{15,}"]) {
        NSRegularExpression *regex =
            LCDiagnosticsRegex(pattern, 0);
        if (!regex) {
            continue;
        }
        NSMutableString *result = [NSMutableString string];
        NSUInteger cursor = 0;
        for (NSTextCheckingResult *match in
                 [regex matchesInString:text options:0
                                  range:NSMakeRange(
                                      0, text.length)]) {
            NSRange range = match.range;
            if (range.location < cursor ||
                range.length > 16384) {
                continue;
            }
            NSString *token = [text substringWithRange:range];
            NSString *compact = [[token
                stringByReplacingOccurrencesOfString:@"\r"
                                          withString:@""]
                stringByReplacingOccurrencesOfString:@"\n"
                                          withString:@""];
            // Candidates: the token, plus the suffix after
            // a short name prefix glued on with '='/'-'/'_'
            // ("k=<base64>"): the whole-token decode fails
            // on the mid-string '=', which is how an echo
            // usually carries the blob. A candidate counts
            // only when its decoding contains a known
            // secret, so prose with the same prefix stays.
            NSMutableArray<NSString *> *candidates =
                [NSMutableArray arrayWithObject:compact];
            NSUInteger scan =
                MIN(compact.length, (NSUInteger)33);
            for (NSUInteger i = 1; i < scan; i++) {
                unichar c = [compact characterAtIndex:i];
                if (c != '=' && c != '-' && c != '_') {
                    continue;
                }
                NSString *suffix =
                    [compact substringFromIndex:i + 1];
                if (suffix.length >= 16 &&
                    ![candidates containsObject:suffix]) {
                    [candidates addObject:suffix];
                }
            }
            BOOL sensitive = NO;
            static NSRegularExpression *hexRegex;
            static dispatch_once_t hexOnce;
            dispatch_once(&hexOnce, ^{
                hexRegex = [NSRegularExpression
                    regularExpressionWithPattern:
                        @"^[0-9A-Fa-f]+$" options:0 error:nil];
            });
            for (NSString *candidate in candidates) {
                if (sensitive) {
                    break;
                }
                // Hex decoding (byte-aligned, any offset).
                if (candidate.length % 2 == 0 && hexRegex &&
                    [hexRegex firstMatchInString:candidate
                                         options:0
                                           range:NSMakeRange(
                                               0,
                                               candidate.length)]) {
                    NSMutableData *bytes =
                        [NSMutableData dataWithCapacity:
                            candidate.length / 2];
                    BOOL valid = YES;
                    for (NSUInteger i = 0;
                         i + 1 < candidate.length; i += 2) {
                        NSString *pair = [candidate
                            substringWithRange:
                                NSMakeRange(i, 2)];
                        NSScanner *scanner =
                            [NSScanner scannerWithString:pair];
                        unsigned int value = 0;
                        if (![scanner scanHexInt:&value] ||
                            !scanner.isAtEnd) {
                            valid = NO;
                            break;
                        }
                        unsigned char byte =
                            (unsigned char)value;
                        [bytes appendBytes:&byte length:1];
                    }
                    sensitive = valid &&
                        LCDiagnosticsDataContainsSecret(
                            bytes, secrets);
                }
                if (!sensitive) {
                    NSString *standard = [[candidate
                        stringByReplacingOccurrencesOfString:@"-"
                                                  withString:@"+"]
                        stringByReplacingOccurrencesOfString:@"_"
                                                  withString:@"/"];
                    NSUInteger remainder = standard.length % 4;
                    if (remainder == 1) {
                        continue;
                    }
                    if (remainder) {
                        standard = [standard
                            stringByPaddingToLength:
                                standard.length +
                                    (4 - remainder)
                            withString:@"="
                       startingAtIndex:0];
                    }
                    NSData *decoded = [[NSData alloc]
                        initWithBase64EncodedString:standard
                                            options:0];
                    sensitive =
                        LCDiagnosticsDataContainsSecret(
                            decoded, secrets);
                }
            }
            if (!sensitive) {
                continue;
            }
            [result appendString:[text substringWithRange:
                NSMakeRange(cursor, range.location - cursor)]];
            [result appendString:@"***"];
            cursor = range.location + range.length;
        }
        [result appendString:[text substringFromIndex:cursor]];
        text = result;
    }
    return text;
}

NSArray<NSString *> *LCUpdaterSecretSpellings(
    NSString *secret, BOOL includeUnreservedPercentSpelling) {
    NSMutableSet<NSString *> *spellings = [NSMutableSet set];
    [spellings addObject:secret];
    NSData *json = [NSJSONSerialization
        dataWithJSONObject:@[secret] options:0 error:nil];
    if (json) {
        NSString *encoded = [[NSString alloc] initWithData:json
            encoding:NSUTF8StringEncoding];
        // ["..."] -> the escaped body between the quotes.
        if (encoded.length > 4) {
            NSString *body = [encoded substringWithRange:
                NSMakeRange(2, encoded.length - 4)];
            [spellings addObject:body];
            [spellings addObject:
                [body stringByReplacingOccurrencesOfString:@"/"
                                                withString:@"\\/"]];
        }
    }
    NSMutableString *unicode = [NSMutableString string];
    NSMutableString *unicodeFull = [NSMutableString string];
    NSMutableString *unicodeFullUpper = [NSMutableString string];
    for (NSUInteger i = 0; i < secret.length; i++) {
        unichar c = [secret characterAtIndex:i];
        if (c < 0x20 || c > 0x7E || c == '"' || c == '\\') {
            [unicode appendFormat:@"\\u%04x", c];
        } else {
            [unicode appendFormat:@"%C", c];
        }
        // Every character \u-escaped, either hex case: a JSON
        // encoder that escapes non-ASCII only is the common
        // case, but a fully-escaped spelling decodes the same.
        [unicodeFull appendFormat:@"\\u%04x", c];
        [unicodeFullUpper appendFormat:@"\\u%04X", c];
    }
    [spellings addObject:unicode];
    [spellings addObject:unicodeFull];
    [spellings addObject:unicodeFullUpper];
    NSMutableArray<NSCharacterSet *> *percentAllowed =
        [NSMutableArray array];
    if (includeUnreservedPercentSpelling) {
        [percentAllowed addObject:
            [NSCharacterSet characterSetWithCharactersInString:
                @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
                @"abcdefghijklmnopqrstuvwxyz0123456789-._~"]];
    }
    [percentAllowed addObject:
        [NSCharacterSet alphanumericCharacterSet]];
    for (NSCharacterSet *allowed in percentAllowed) {
        NSString *percent = [secret
            stringByAddingPercentEncodingWithAllowedCharacters:
                allowed];
        if (!percent.length) {
            continue;
        }
        [spellings addObject:percent];
        // Lowercase percent-hex ("%2f" for "%2F") decodes
        // identically and must not survive.
        NSMutableString *percentLower =
            [NSMutableString stringWithCapacity:percent.length];
        for (NSUInteger i = 0; i < percent.length; i++) {
            unichar c = [percent characterAtIndex:i];
            if (c == '%' && i + 2 < percent.length) {
                [percentLower appendFormat:@"%%%@",
                    [[percent substringWithRange:
                        NSMakeRange(i + 1, 2)] lowercaseString]];
                i += 2;
            } else {
                [percentLower appendFormat:@"%C", c];
            }
        }
        [spellings addObject:percentLower];
    }
    // Every UTF-8 byte percent-encoded, either hex case.
    NSData *utf8 = [secret dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8.length) {
        NSMutableString *percentAll = [NSMutableString string];
        NSMutableString *percentAllLower = [NSMutableString string];
        const unsigned char *bytes = utf8.bytes;
        for (NSUInteger i = 0; i < utf8.length; i++) {
            [percentAll appendFormat:@"%%%02X", bytes[i]];
            [percentAllLower appendFormat:@"%%%02x", bytes[i]];
        }
        [spellings addObject:percentAll];
        [spellings addObject:percentAllLower];
        // Base64 in its common spellings: standard, URL-safe,
        // each with and without padding.
        NSString *base64 = [utf8 base64EncodedStringWithOptions:0];
        if (base64.length) {
            NSString *urlSafe = [[base64
                stringByReplacingOccurrencesOfString:@"+"
                                          withString:@"-"]
                stringByReplacingOccurrencesOfString:@"/"
                                          withString:@"_"];
            NSMutableArray<NSString *> *candidates =
                [NSMutableArray array];
            for (NSString *candidate in @[base64, urlSafe]) {
                [candidates addObject:candidate];
                NSUInteger end = candidate.length;
                while (end > 0 &&
                       [candidate characterAtIndex:end - 1] == '=') {
                    end--;
                }
                if (end >= 4 && end < candidate.length) {
                    [candidates addObject:
                        [candidate substringToIndex:end]];
                }
            }
            for (NSString *candidate in candidates) {
                [spellings addObject:candidate];
                // Folded spellings (PEM 64-column, MIME
                // 76-column, LF or CRLF): the continuous
                // spelling never appears in wrapped text.
                for (NSNumber *width in @[@64, @76]) {
                    if (candidate.length <=
                            width.unsignedIntegerValue) {
                        continue;
                    }
                    for (NSString *newline in @[@"\n", @"\r\n"]) {
                        NSMutableString *folded =
                            [NSMutableString string];
                        NSUInteger offset = 0;
                        while (offset < candidate.length) {
                            NSUInteger chunk = MIN(
                                width.unsignedIntegerValue,
                                candidate.length - offset);
                            if (offset) {
                                [folded appendString:newline];
                            }
                            [folded appendString:
                                [candidate substringWithRange:
                                    NSMakeRange(offset, chunk)]];
                            offset += chunk;
                        }
                        [spellings addObject:folded];
                    }
                }
            }
        }
        // Hex spellings, either case. Only for secrets
        // long enough that the hex form cannot collide
        // with an unrelated short hex string.
        if (secret.length >= 8) {
            NSMutableString *hexLower =
                [NSMutableString stringWithCapacity:utf8.length * 2];
            NSMutableString *hexUpper =
                [NSMutableString stringWithCapacity:utf8.length * 2];
            for (NSUInteger i = 0; i < utf8.length; i++) {
                [hexLower appendFormat:@"%02x", bytes[i]];
                [hexUpper appendFormat:@"%02X", bytes[i]];
            }
            [spellings addObject:hexLower];
            [spellings addObject:hexUpper];
        }
    }
    // Longest first: an unpadded base64 spelling is a
    // prefix of the padded one, and replacing it first
    // would leave the padding behind. Set order is
    // unspecified, so sort explicitly.
    return [[spellings allObjects]
        sortedArrayUsingComparator:^NSComparisonResult(
            NSString *a, NSString *b) {
            if (a.length != b.length) {
                return a.length > b.length
                           ? NSOrderedAscending
                           : NSOrderedDescending;
            }
            return [a compare:b];
        }];
}

NSString *LCUpdaterDiagnosticsScrubbedTextWithSecrets(
        NSString *text, NSArray<NSString *> *secrets) {
    if (![text isKindOfClass:[NSString class]] || !text.length) {
        return @"";
    }
    NSString *result = text;
    // Exact known secrets first, in every escaped spelling: pattern
    // rules below are the safety net for shapes, this removes the
    // actual saved values even if they have an unusual shape.
    // Merge every secret's spellings and replace longest
    // first globally: per-secret order left the tail of a
    // longer secret behind when a shorter secret was its
    // prefix ("abcd1234" replaced inside
    // "abcd1234wxyz9876" -> "***wxyz9876").
    NSMutableArray<NSString *> *spellings =
        [NSMutableArray array];
    for (id secret in secrets ?: @[]) {
        if ([secret isKindOfClass:[NSString class]] &&
            [secret length] >= 4) {
            [spellings addObjectsFromArray:
                LCUpdaterSecretSpellings(secret, NO)];
        }
    }
    [spellings sortUsingComparator:^NSComparisonResult(
                   NSString *a, NSString *b) {
        if (a.length != b.length) {
            return a.length > b.length ? NSOrderedAscending
                                       : NSOrderedDescending;
        }
        return [a compare:b];
    }];
    for (NSString *spelling in spellings) {
        if (spelling.length >= 4) {
            result = [result
                stringByReplacingOccurrencesOfString:spelling
                                          withString:@"***"];
        }
    }
    // PEM private key blocks, whole block including the base64
    // body (also when \n-escaped inside a JSON string). An
    // unterminated block scrubs to end of text: a truncated
    // private key is still private key material.
    result = LCDiagnosticsReplaceWithOptions(result,
        @"-----BEGIN [^-\\r\\n]*PRIVATE KEY[^-\\r\\n]*-----.*?-----END [^-\\r\\n]*PRIVATE KEY[^-\\r\\n]*-----",
        @"***",
        NSRegularExpressionCaseInsensitive |
            NSRegularExpressionDotMatchesLineSeparators);
    result = LCDiagnosticsReplaceWithOptions(result,
        @"-----BEGIN [^-\\r\\n]*PRIVATE KEY[^-\\r\\n]*-----.*",
        @"***",
        NSRegularExpressionCaseInsensitive |
            NSRegularExpressionDotMatchesLineSeparators);
    // Container / home paths carry per-install UUIDs and usernames.
    result = LCDiagnosticsReplace(result,
        @"(/private)?/var/(mobile/)?[Cc]ontainers/[^/\\s]+/[^/\\s]+(?:/[0-9A-Fa-f-]{36})?",
        @"~");
    result = LCDiagnosticsReplace(result, @"/Users/[^/\\s]+", @"~");
    // file: URLs without the // authority form
    // (file:/private/.../SECRET, file:relative/path) do not
    // match the URL-token pattern below; the file:// form
    // is reduced there.
    result = LCDiagnosticsReplace(result,
        @"\\bfile:(?!//)[^\\s<>\"'']+", @"file://<local>");
    // Credential-bearing URLs anywhere in the text.
    result = LCDiagnosticsRedactURLsInText(result);
    // Whole percent-encoded URLs/assignments have no literal
    // separators for the passes above; judge them decoded.
    result = LCDiagnosticsRedactPercentEncodedInText(result, secrets);
    // Partially \u-escaped forms and encoded tokens
    // (base64/hex at any offset, folded base64) judged by
    // their decoded form, like the percent pass.
    result = LCDiagnosticsRedactUnicodeEscapedInText(result,
                                                     secrets);
    result = LCDiagnosticsRedactEncodedTokensInText(result,
                                                    secrets);
    NSString *name = LCDiagnosticsCredentialNamePattern();
    // Authorization headers, any scheme (Bearer/Basic/Digest/
    // Token/custom), with or without the colon.
    result = LCDiagnosticsReplace(result,
        @"\\b((?:proxy-)?authorization\\s*[:=]\\s*)[^\\r\\n]+",
        @"$1***");
    result = LCDiagnosticsReplace(result,
        @"\\b((?:proxy-)?authorization\\s+)(?:[A-Za-z][A-Za-z0-9_-]*\\s+)?"
        @"(?=[A-Za-z0-9._~+/=-]*[0-9._~+/=-])[A-Za-z0-9._~+/=-]{8,}",
        @"$1***");
    result = LCDiagnosticsReplace(result,
        @"\\bbearer\\s+[A-Za-z0-9._~+/=-]{8,}", @"Bearer ***");
    // Bare Basic credentials without the Authorization label:
    // "Basic dXNlcjpwYXNz". The value must look like base64
    // (digit, '+'/'/'/'=', or at least two capitals) so prose
    // like "Basic authentication is enabled" stays readable.
    result = LCDiagnosticsReplaceCaseSensitive(result,
        @"\\b[Bb]asic\\s+(?=[A-Za-z0-9+/=]*[0-9+/=]|[A-Za-z0-9+/=]*[A-Z][A-Za-z0-9+/=]*[A-Z])"
        @"[A-Za-z0-9+/]{4,}={0,2}(?![A-Za-z0-9+/=])",
        @"Basic ***");
    // Cookie headers carry session credentials to end of line,
    // with a colon, '=', or bare space before name=value pairs.
    result = LCDiagnosticsReplace(result,
        @"\\b(cookie|set-cookie)(\\s*[:=]\\s*)[^\\r\\n]+", @"$1$2***");
    result = LCDiagnosticsReplace(result,
        @"\\b(cookie|set-cookie)(\\s+)(?=[^\\s=;]+=[^\\s;]+)[^\\r\\n]+",
        @"$1$2***");
    result = LCDiagnosticsReplace(result,
        @"\\b(cookie|set-cookie)(\\s+)(?=\\S*[0-9=;])[^\\r\\n]+",
        @"$1$2***");
    // API-key headers without a colon.
    result = LCDiagnosticsReplace(result,
        @"\\b(x-api-key|api-key|apikey)(\\s+)(?:\"[^\"]*\"|'[^']*'|[^\\s,;]+(?:,[^\\s,;]+)*)",
        @"$1$2***");
    // Chinese credential labels, with 是/为/colon or bare value,
    // including grouped codes ("解锁码 ABCD-1234-EFGH").
    result = LCDiagnosticsReplace(result,
        @"(解锁码|兑换码|激活码|设备码|验证码|校验码|密码|密钥|令牌)(\\s*(?:是|为)?\\s*[:：=]?\\s*)"
        @"[A-Za-z0-9][A-Za-z0-9._-]{2,}(?:[- ][A-Za-z0-9]{2,})*",
        @"$1$2***");
    // "unlock code is X" / "verification code ABCD-1234" and the
    // bare space-separated UDID form.
    result = LCDiagnosticsReplace(result,
        @"\\b(udid|(?:unlock|verification|activation|redemption|device)[_\\- ]?code)(\\s+(?:is\\s+)?|\\s*[:=]\\s*)"
        @"[A-Za-z0-9][A-Za-z0-9._-]{2,}(?:[- ][A-Za-z0-9]{2,})*",
        @"$1$2***");
    result = LCDiagnosticsReplace(result,
        @"\\b(code)(\\s*[:=]?\\s+)[A-Za-z0-9]{4}(?:-[A-Za-z0-9]{4}){2,}\\b",
        @"$1$2***");
    // code: <long/mixed value> (JSON or prose), keeping
    // short numeric status codes readable.
    // Compound names too ("error_code:", "status-code:",
    // camelCase "errorCode:"): a bare-code pattern missed
    // them while the settings-key rule dropped them. The
    // camel prefix is case-sensitive so "decode:"/"barcode:"
    // (no capital boundary) stay readable, and short numeric
    // status values (404) stay readable in every form.
    result = LCDiagnosticsReplace(result,
        @"(\\b[\"']?(?:[A-Za-z0-9]+[_-])*codes?[\"']?\\s*[:=]\\s*[\"']?)"
        @"(?=[A-Za-z0-9._-]*[A-Za-z])(?=[A-Za-z0-9._-]*[0-9])"
        @"[A-Za-z0-9._-]{6,}",
        @"$1***");
    result = LCDiagnosticsReplace(result,
        @"(\\b[\"']?(?:[A-Za-z0-9]+[_-])*codes?[\"']?\\s*[:=]\\s*[\"']?)[0-9]{6,}",
        @"$1***");
    result = LCDiagnosticsReplaceCaseSensitive(result,
        @"(\\b[\"']?[a-z][A-Za-z0-9]*Codes?[\"']?\\s*[:=]\\s*[\"']?)"
        @"(?=[A-Za-z0-9._-]*[A-Za-z])(?=[A-Za-z0-9._-]*[0-9])"
        @"[A-Za-z0-9._-]{6,}",
        @"$1***");
    result = LCDiagnosticsReplaceCaseSensitive(result,
        @"(\\b[\"']?[a-z][A-Za-z0-9]*Codes?[\"']?\\s*[:=]\\s*[\"']?)[0-9]{6,}",
        @"$1***");
    // Explicit session/CSRF names whose separators are not the
    // usual [_-] (connect.sid, _csrf) plus the named camelCase
    // forms, quoted or bare, either separator.
    NSString *explicitName =
        @"(?:refreshToken|authToken|secretKey|tokenValue|passwordHash|sessionId|cookieValue|accessKeyId|"
        @"accountKey|sharedAccessSignature|phpsessid|jsessionid|connect\\.sid|session\\.id|_csrf|passphrase|passcode|"
        @"passCode|otp|pin|sid|sessid|xsrf|loginCode|smsCode|oneTimeCode|licenseKey|encryptionKey|masterKey|"
        @"consumerKey|sshKey|activationKey|productKey)";
    // Generic camelCase credential names: a credential core
    // joined to its neighbours by capital letters instead of
    // [_-] ("myRefreshTokenValue", "userPasswordHash",
    // "sessionId"). Case-sensitive so the capital is a real
    // boundary: "author:", "authenticate:", "tokenize:" and
    // "secretary:" have no capital after the core and stay.
    NSString *camelName =
        @"(?:[A-Za-z0-9][A-Za-z0-9]*?)?(?:Token|Secret|Password|Passwd|Passcode|PassCode|"
        @"Session|Cookie|Signature|Credential|Bearer|Auth|ApiKey|APIKey|AccessKey|PrivateKey|SigningKey|"
        @"ClientSecret|AccountKey|Passphrase|LoginCode|SmsCode|SMSCode|OneTimeCode|OTP|Otp|PIN|Pin|SID|Sid|"
        @"XSRF|Xsrf|CSRF|Csrf|Key|token|secret|password|passwd|passCode|session|cookie|"
        @"signature|credential|bearer|auth|apiKey|accessKey|privateKey|signingKey|clientSecret|accountKey|"
        @"passphrase|loginCode|smsCode|oneTimeCode|otp|pin|sid|sessid|xsrf|csrf)"
        @"(?:[A-Z][A-Za-z0-9]*)*s?[0-9]*";
    // Object values ({"token":{"value":"leak"}}): balanced
    // whole-object replacement, before the passes below can
    // eat the "{" alone and strand the nested members.
    result = LCDiagnosticsScrubContainerValues(result,
        [NSString stringWithFormat:
            @"[\"']?[_-]*(?:%@|(?:[A-Za-z0-9]+[_-])*codes?|%@)[\"']?\\s*[:=]\\s*(?=\\{)",
            name, explicitName],
        NSRegularExpressionCaseInsensitive, '{', '}', @"{***}");
    result = LCDiagnosticsScrubContainerValues(result,
        [NSString stringWithFormat:
            @"[\"']?[_-]*(?:%@|[a-z][A-Za-z0-9]*Codes?)[\"']?\\s*[:=]\\s*(?=\\{)",
            camelName],
        0, '{', '}', @"{***}");
    // Array values ("tokens": ["a", "b"], "codes": [...]): the
    // quoted/unquoted passes below stop at the bracket or
    // first quote and left every element readable. Balanced
    // like objects (B3-m4), for the same three name tables —
    // the old first-']' regex also missed explicit/camel
    // names entirely.
    result = LCDiagnosticsScrubContainerValues(result,
        [NSString stringWithFormat:
            @"[\"']?[_-]*(?:%@|(?:[A-Za-z0-9]+[_-])*codes?|%@)[\"']?\\s*[:=]\\s*(?=\\[)",
            name, explicitName],
        NSRegularExpressionCaseInsensitive, '[', ']', @"[***]");
    result = LCDiagnosticsScrubContainerValues(result,
        [NSString stringWithFormat:
            @"[\"']?[_-]*(?:%@|[a-z][A-Za-z0-9]*Codes?)[\"']?\\s*[:=]\\s*(?=\\[)",
            camelName],
        0, '[', ']', @"[***]");
    // Quoted credential fields, either quote style for the name
    // and the value: "access_token": 'value with spaces'.
    result = LCDiagnosticsReplace(result,
        [NSString stringWithFormat:
            @"([\"'][_-]*%@[\"']\\s*[:=]\\s*)([\"'])(?:\\\\.|(?!\\2)[^\\r\\n])*\\2",
            name],
        @"$1$2***$2");
    result = LCDiagnosticsReplace(result,
        [NSString stringWithFormat:
            @"([\"'][_-]*%@[\"']\\s*[:=]\\s*)[^\\s\"',;&\\]}]+(?:,[^\\s\"',;&\\]}]+)*", name],
        @"$1***");
    // key=value / key: value assignments with compound names and
    // quoted values containing spaces. Bare "code" is excluded so
    // "error code: 404" stays readable; unlock/verification codes
    // and query-style code= are covered separately.
    result = LCDiagnosticsReplace(result,
        [NSString stringWithFormat:
            @"\\b([_-]*%@)(\\s*[:=]\\s*)([\"'])(?:\\\\.|(?!\\3)[^\\r\\n])*\\3",
            name],
        @"$1$2$3***$3");
    result = LCDiagnosticsReplace(result,
        [NSString stringWithFormat:
            @"\\b([_-]*%@)(\\s*[:=]\\s*)[^\\s\"',;&\\]}]+(?:,[^\\s\"',;&\\]}]+)*", name],
        @"$1$2***");
    // Query/fragment parameters with compound names, including
    // inside opaque-scheme strings ("json:ghraw:…?access_token=").
    result = LCDiagnosticsReplace(result,
        [NSString stringWithFormat:
            @"((?:[?&#;]|&amp;)[_-]*(?:%@|code|key)=)[^&\\s\"'<>]+", name],
        @"$1***");
    result = LCDiagnosticsReplace(result,
        [NSString stringWithFormat:
            @"(\\b[\"']?[_-]*%@[\"']?\\s*[:=]\\s*)([\"'])(?:\\\\.|(?!\\2)[^\\r\\n])*\\2",
            explicitName],
        @"$1$2***$2");
    result = LCDiagnosticsReplace(result,
        [NSString stringWithFormat:
            @"(\\b[\"']?[_-]*%@[\"']?\\s*[:=]\\s*)[^\\s\"',;&\\]}]+(?:,[^\\s\"',;&\\]}]+)*",
            explicitName],
        @"$1***");
    result = LCDiagnosticsReplaceCaseSensitive(result,
        [NSString stringWithFormat:
            @"(\\b[\"']?[_-]*%@[\"']?\\s*[:=]\\s*)([\"'])(?:\\\\.|(?!\\2)[^\\r\\n])*\\2",
            camelName],
        @"$1$2***$2");
    result = LCDiagnosticsReplaceCaseSensitive(result,
        [NSString stringWithFormat:
            @"(\\b[\"']?[_-]*%@[\"']?\\s*[:=]\\s*)[^\\s\"',;&\\]}]+(?:,[^\\s\"',;&\\]}]+)*",
            camelName],
        @"$1***");
    // Bare "code=" assignment (equals only): an OAuth/unlock
    // code in assignment form is a credential, while prose
    // "error code: 404" keeps its readable status.
    result = LCDiagnosticsReplace(result,
        @"(\\b[\"']?[_-]*code[\"']?\\s*=\\s*)([\"'])(?:\\\\.|(?!\\2)[^\\r\\n])*\\2",
        @"$1$2***$2");
    result = LCDiagnosticsReplace(result,
        @"(\\b[\"']?[_-]*code[\"']?\\s*=\\s*)(?![=])[^\\s\"',;&\\]}]+(?:,[^\\s\"',;&\\]}]+)*",
        @"$1***");
    // Unterminated quoted credential value: the quoted passes
    // above need a closing quote, so a value that runs to end
    // of line (truncated log, escaped quote with no real close)
    // is scrubbed whole here. An already-scrubbed "***" value
    // is left alone so the pass stays idempotent.
    result = LCDiagnosticsReplace(result,
        [NSString stringWithFormat:
            @"\\b([\"']?[_-]*%@[\"']?\\s*[:=]\\s*)([\"'])(?!\\*\\*\\*\\2)[^\\r\\n]*", name],
        @"$1$2***");
    result = LCDiagnosticsReplaceCaseSensitive(result,
        [NSString stringWithFormat:
            @"\\b([\"']?[_-]*%@[\"']?\\s*[:=]\\s*)([\"'])(?!\\*\\*\\*\\2)[^\\r\\n]*", camelName],
        @"$1$2***");
    // Multi-word unquoted password/passphrase/passcode, with
    // ':', '=', 'is', or a bare space: everything to end of
    // line is the value ("password: word1 word2" — the
    // assignment pass only took word1, leaving "*** word2"
    // for this pass). A quoted "***" value is already safe
    // and does not take the rest of the line with it.
    result = LCDiagnosticsReplace(result,
        @"\\b([_-]*(?:password|passphrase|passcode)[\"']?\\s*(?:[:=]\\s*|\\s+is\\s+|\\s+was\\s+|\\s+))"
        @"(?:\\*\\*\\*[ \\t]+[^\\r\\n]+|(?![\"'])(?!\\*\\*\\*[\"'])\\S[^\\r\\n]*)",
        @"$1***");
    // Space/prose form for every other credential name:
    // "refreshToken <value>", "otp is 123456", "pin 1234".
    // The value must look like a value — quoted, containing a
    // digit, or a long token — so prose like "token expired"
    // or "session ended" stays readable.
    result = LCDiagnosticsReplace(result,
        [NSString stringWithFormat:
            @"\\b([\"']?[_-]*%@[\"']?\\s+(?:is\\s+|was\\s+)?)(?:([\"'])(?:\\\\.|(?!\\2)[^\\r\\n])*\\2|"
            @"(?=[^\\s,;]*[0-9])[^\\s,;]+(?:,[^\\s,;]+)*|[A-Za-z0-9._~+/=-]{8,})", name],
        @"$1***");
    result = LCDiagnosticsReplaceCaseSensitive(result,
        [NSString stringWithFormat:
            @"\\b([\"']?[_-]*%@[\"']?\\s+(?:is\\s+|was\\s+)?)(?:([\"'])(?:\\\\.|(?!\\2)[^\\r\\n])*\\2|"
            @"(?=[^\\s,;]*[0-9])[^\\s,;]+(?:,[^\\s,;]+)*|[A-Za-z0-9._~+/=-]{8,})", camelName],
        @"$1***");
    // Known token shapes (GitHub, OpenAI-style, Slack, AWS,
    // Google, Groq, Hugging Face, GitLab, npm, xAI, Telegram).
    result = LCDiagnosticsReplace(result,
        @"\\bgh[pousr]_[A-Za-z0-9]{20,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bgithub_pat_[A-Za-z0-9_]{20,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bsk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bxox[baprs]-[A-Za-z0-9-]{10,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\b(?:AKIA|ASIA)[0-9A-Z]{12,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bAIza[0-9A-Za-z_-]{20,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bgsk_[A-Za-z0-9]{12,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bhf_[A-Za-z0-9]{12,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bglpat-[A-Za-z0-9_-]{12,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bnpm_[A-Za-z0-9]{12,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\bxai-[A-Za-z0-9]{12,}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\b\\d{8,10}:[A-Za-z0-9_-]{30,}\\b", @"***");
    // JWTs.
    result = LCDiagnosticsReplace(result,
        @"\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\b",
        @"***");
    // Grouped unlock-style codes (letter+digit groups), even
    // without a label — two groups already ("ABCD-1234"), the
    // shape a bare unlock code takes in a log line. Pure-digit
    // groups (dates) and version strings stay.
    result = LCDiagnosticsReplace(result,
        @"\\b(?=[A-Za-z0-9-]*[A-Za-z])(?=[A-Za-z0-9-]*[0-9])[A-Za-z0-9]{4}(?:-[A-Za-z0-9]{4}){1,}\\b",
        @"***");
    // UDIDs: modern grouped form, undashed 24/25-hex, then legacy
    // 40-hex (a SHA-1 in a log line is redacted too —
    // conservative, hashes of payloads are 64-hex SHA-256 and
    // stay).
    result = LCDiagnosticsReplace(result,
        @"\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\b[0-9A-Fa-f]{24,25}\\b", @"***");
    result = LCDiagnosticsReplace(result,
        @"\\b[0-9A-Fa-f]{40}\\b", @"***");
    // UUIDs (container / install identifiers).
    result = LCDiagnosticsReplace(result,
        @"\\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\\b",
        @"<uuid>");
    // E-mail addresses.
    result = LCDiagnosticsReplace(result,
        @"\\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}\\b",
        @"<email>");
    return result;
}

NSString *LCUpdaterDiagnosticsScrubbedText(NSString *text) {
    return LCUpdaterDiagnosticsScrubbedTextWithSecrets(text, nil);
}

/// YES when a dictionary key names a credential. Checked at every
/// depth of the settings tree, whitelist or not. Component-based
/// (snake_case and camelCase split) so "authToken", "session_id",
/// "unlockCode", "cookie" and "verification" drop, while a key
/// merely containing a component as a substring ("author") stays.
static BOOL LCDiagnosticsKeyLooksSecret(NSString *key) {
    NSMutableArray<NSString *> *components = [NSMutableArray array];
    NSMutableString *current = [NSMutableString string];
    for (NSUInteger i = 0; i < key.length; i++) {
        unichar c = [key characterAtIndex:i];
        BOOL upper = c >= 'A' && c <= 'Z';
        BOOL lower = c >= 'a' && c <= 'z';
        BOOL digit = c >= '0' && c <= '9';
        if (!upper && !lower && !digit) {
            if (current.length) {
                [components addObject:current.lowercaseString];
                current = [NSMutableString string];
            }
            continue;
        }
        if (upper && current.length) {
            unichar previous = [current characterAtIndex:
                current.length - 1];
            if ((previous >= 'a' && previous <= 'z') ||
                (previous >= '0' && previous <= '9')) {
                [components addObject:current.lowercaseString];
                current = [NSMutableString string];
            }
        }
        [current appendFormat:@"%C", c];
    }
    if (current.length) {
        [components addObject:current.lowercaseString];
    }
    static NSSet<NSString *> *needles;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        needles = [NSSet setWithArray:@[
            @"token", @"tokens", @"secret", @"secrets",
            @"password", @"passwords", @"passwd", @"pwd",
            @"code", @"codes", @"authentication",
            @"udid", @"unlock", @"verification", @"credential",
            @"credentials", @"authorization", @"auth",
            @"session", @"sessions", @"cookie", @"cookies",
            @"signature", @"signatures", @"sig", @"bearer",
            @"apikey", @"apikeys",
            @"csrf", @"xsrf", @"passphrase", @"passphrases",
            @"passcode", @"passcodes", @"otp", @"otps",
            @"pin", @"sid", @"sessid", @"key", @"keys",
            @"totp", @"mfa",
            @"2fa",
            // Concatenated spellings with no component boundary
            // to split on ("ACCESSTOKEN", "licensekey").
            @"accesstoken", @"refreshtoken", @"authtoken",
            @"idtoken", @"sessionid", @"csrftoken", @"xsrftoken",
            @"licensekey", @"encryptionkey", @"masterkey",
            @"consumerkey", @"sshkey", @"activationkey",
            @"productkey", @"secretkey", @"privatekey",
            @"signingkey", @"accesskey", @"accountkey",
            @"logincode", @"smscode", @"onetimecode",
            @"2fasecret", @"mfasecret", @"totpsecret",
            @"clientsecret", @"appsecret", @"sharedsecret",
        ]];
    });
    for (NSString *component in components) {
        if ([needles containsObject:component]) {
            return YES;
        }
        // A component ending in a credential core with no
        // boundary ("mytoken", "usersecret", "userpassword").
        for (NSString *core in @[@"token", @"tokens", @"secret",
                                 @"secrets", @"password",
                                 @"passwords", @"passphrase",
                                 @"passcode"]) {
            if (component.length > core.length &&
                [component hasSuffix:core]) {
                return YES;
            }
        }
    }
    // Pairs whose parts are innocuous alone: api+key,
    // private+key, signing+key, access+key, pass+code,
    // login+code, sms+code (client+secret is already caught
    // by "secret"). Any pair ending in "key" is a *Key
    // compound ("licenseKey", "license_key") — the bare
    // "key" needle above already catches those, this keeps
    // the rule explicit if the needle list ever narrows.
    for (NSUInteger i = 0; i + 1 < components.count; i++) {
        NSString *pair = [NSString stringWithFormat:@"%@%@",
            components[i], components[i + 1]];
        if ([pair isEqualToString:@"apikey"] ||
            [pair isEqualToString:@"privatekey"] ||
            [pair isEqualToString:@"signingkey"] ||
            [pair isEqualToString:@"accesskey"] ||
            [pair isEqualToString:@"passcode"] ||
            [pair isEqualToString:@"logincode"] ||
            [pair isEqualToString:@"smscode"] ||
            [components[i + 1] isEqualToString:@"key"]) {
            return YES;
        }
    }
    // one+time+code, the one triple whose parts are innocuous.
    for (NSUInteger i = 0; i + 2 < components.count; i++) {
        if ([components[i] isEqualToString:@"one"] &&
            [components[i + 1] isEqualToString:@"time"] &&
            [components[i + 2] isEqualToString:@"code"]) {
            return YES;
        }
    }
    return NO;
}

static id LCDiagnosticsSanitizedValue(id value, NSUInteger depth,
                                      NSArray<NSString *> *secrets) {
    if (depth > 6) {
        return nil;
    }
    if ([value isKindOfClass:[NSString class]]) {
        return LCUpdaterDiagnosticsScrubbedTextWithSecrets(value,
                                                            secrets);
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return isfinite([value doubleValue]) ? value : nil;
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *items = [NSMutableArray array];
        for (id item in (NSArray *)value) {
            if (items.count >= 500) {
                break;
            }
            id sanitized = LCDiagnosticsSanitizedValue(item, depth + 1,
                                                       secrets);
            if (sanitized) {
                [items addObject:sanitized];
            }
        }
        return items;
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *entries = [NSMutableDictionary dictionary];
        NSUInteger scanned = 0;
        for (id key in (NSDictionary *)value) {
            // Same bound as arrays: a tampered settings tree
            // must not make every key pay the regex scrub.
            if (++scanned > 500) {
                break;
            }
            if (![key isKindOfClass:[NSString class]] ||
                LCDiagnosticsKeyLooksSecret(key)) {
                continue;
            }
            // Keys are scrubbed too: a source URL used as a key
            // reduces to its host, an exact secret in a key is
            // removed (and the entry dropped if nothing safe is
            // left of the key).
            NSString *safeKey =
                LCUpdaterDiagnosticsScrubbedTextWithSecrets(key,
                                                            secrets);
            if (!safeKey.length ||
                [safeKey containsString:@"***"]) {
                continue;
            }
            id sanitized = LCDiagnosticsSanitizedValue(
                ((NSDictionary *)value)[key], depth + 1, secrets);
            if (sanitized) {
                entries[safeKey] = sanitized;
            }
        }
        return entries;
    }
    return nil;
}

NSDictionary<NSString *, id> *
LCUpdaterDiagnosticsSanitizedSettingsWithSecrets(
        NSDictionary<NSString *, id> *values,
        NSDictionary<NSString *, Class> *whitelist,
        NSArray<NSString *> *secrets) {
    NSMutableDictionary<NSString *, id> *result =
        [NSMutableDictionary dictionary];
    if (![values isKindOfClass:[NSDictionary class]] ||
        ![whitelist isKindOfClass:[NSDictionary class]]) {
        return result;
    }
    for (NSString *key in whitelist) {
        if (LCDiagnosticsKeyLooksSecret(key)) {
            continue;
        }
        id value = values[key];
        Class expected = whitelist[key];
        if (!value || ![value isKindOfClass:expected]) {
            continue;
        }
        id sanitized = LCDiagnosticsSanitizedValue(value, 0, secrets);
        if (sanitized) {
            result[key] = sanitized;
        }
    }
    return result;
}

NSDictionary<NSString *, id> *LCUpdaterDiagnosticsSanitizedSettings(
        NSDictionary<NSString *, id> *values,
        NSDictionary<NSString *, Class> *whitelist) {
    return LCUpdaterDiagnosticsSanitizedSettingsWithSecrets(
        values, whitelist, nil);
}

static NSString *LCDiagnosticsInfoString(NSDictionary *info,
                                         NSString *key) {
    id value = info[key];
    return [value isKindOfClass:[NSString class]] && [value length]
        ? value : nil;
}

NSString *LCUpdaterDiagnosticsBundleText(NSDictionary<NSString *, id> *info) {
    NSDictionary *safeInfo =
        [info isKindOfClass:[NSDictionary class]] ? info : @{};
    NSArray<NSString *> *secrets =
        [safeInfo[@"secrets"] isKindOfClass:[NSArray class]]
            ? safeInfo[@"secrets"] : nil;
    NSMutableString *bundle = [NSMutableString string];
    [bundle appendString:@"LCAppUpdater Diagnostics\n"];
    [bundle appendString:@"========================\n"];
    [bundle appendFormat:@"Plugin version: %@\n",
        LCDiagnosticsInfoString(safeInfo, @"pluginVersion") ?: @"unknown"];
    NSString *exportedAt = LCDiagnosticsInfoString(safeInfo, @"exportedAt");
    if (exportedAt) {
        [bundle appendFormat:@"Exported: %@\n", exportedAt];
    }
    NSString *ios = LCDiagnosticsInfoString(safeInfo, @"iosVersion");
    NSString *model = LCDiagnosticsInfoString(safeInfo, @"deviceModel");
    if (ios || model) {
        [bundle appendFormat:@"iOS: %@%@\n", ios ?: @"unknown",
            model ? [NSString stringWithFormat:@" (%@)", model] : @""];
    }
    NSString *hostVersion = LCDiagnosticsInfoString(safeInfo, @"hostVersion");
    NSString *hostBuild = LCDiagnosticsInfoString(safeInfo, @"hostBuild");
    NSString *hostBundle =
        LCDiagnosticsInfoString(safeInfo, @"hostBundleIdentifier");
    if (hostVersion || hostBundle) {
        [bundle appendFormat:@"Host app: %@%@%@\n",
            hostBundle ?: @"unknown",
            hostVersion
                ? [NSString stringWithFormat:@" %@", hostVersion] : @"",
            hostBuild
                ? [NSString stringWithFormat:@" (%@)", hostBuild] : @""];
    }

    [bundle appendString:@"\nCounts\n------\n"];
    NSDictionary *counts =
        [safeInfo[@"counts"] isKindOfClass:[NSDictionary class]]
            ? safeInfo[@"counts"] : @{};
    NSArray<NSArray<NSString *> *> *countRows = @[
        @[@"sources", @"Sources"],
        @[@"jsonSources", @"JSON sources"],
        @[@"gitHubSources", @"GitHub sources"],
        @[@"installedApps", @"Installed apps"],
        @[@"tweaks", @"Tweaks"],
        @[@"downloads", @"Downloads"],
        @[@"archivedIPAs", @"Archived IPAs"],
    ];
    BOOL anyCount = NO;
    for (NSArray<NSString *> *row in countRows) {
        id value = counts[row[0]];
        if ([value isKindOfClass:[NSNumber class]]) {
            [bundle appendFormat:@"%@: %@\n", row[1], value];
            anyCount = YES;
        }
    }
    if (!anyCount) {
        [bundle appendString:@"(unavailable)\n"];
    }

    [bundle appendString:@"\nSources (hosts only; GitHub owner/repo)\n"
                          "---------------------------------------\n"];
    NSArray *sources =
        [safeInfo[@"sources"] isKindOfClass:[NSArray class]]
            ? safeInfo[@"sources"] : @[];
    NSUInteger shown = 0;
    for (id entry in sources) {
        if (shown >= 200) {
            [bundle appendFormat:@"… and %lu more\n",
                (unsigned long)(sources.count - shown)];
            break;
        }
        if (![entry isKindOfClass:[NSString class]] ||
            ![entry length]) {
            continue;
        }
        NSString *line = [entry containsString:@"://"]
            ? LCUpdaterDiagnosticsRedactedURLString(entry)
            : LCUpdaterDiagnosticsScrubbedText(entry);
        [bundle appendFormat:@"- %@\n", line];
        shown++;
    }
    if (!shown) {
        [bundle appendString:@"(none)\n"];
    }

    [bundle appendString:@"\nSettings (whitelisted, sanitized)\n"
                          "---------------------------------\n"];
    NSDictionary *settings =
        [safeInfo[@"settings"] isKindOfClass:[NSDictionary class]]
            ? safeInfo[@"settings"] : @{};
    // Sanitize again here: the caller filtered by whitelist, this
    // pass drops credential-looking keys and scrubs values even if
    // a future caller forgets.
    NSMutableDictionary *sanitized = [NSMutableDictionary dictionary];
    for (NSString *key in settings) {
        if (LCDiagnosticsKeyLooksSecret(key)) {
            continue;
        }
        id value = LCDiagnosticsSanitizedValue(settings[key], 0,
                                               secrets);
        if (value) {
            sanitized[key] = value;
        }
    }
    NSData *json = sanitized.count
        ? [NSJSONSerialization dataWithJSONObject:sanitized
                                          options:NSJSONWritingPrettyPrinted |
                                                  NSJSONWritingSortedKeys
                                            error:nil]
        : nil;
    NSString *jsonText = json
        ? [[NSString alloc] initWithData:json
                                encoding:NSUTF8StringEncoding]
        : nil;
    [bundle appendString:jsonText.length ? jsonText : @"{}"];
    [bundle appendString:@"\n"];

    NSString *log = LCDiagnosticsInfoString(safeInfo, @"log") ?: @"";
    NSArray<NSString *> *lines =
        [log componentsSeparatedByString:@"\n"];
    // A trailing newline yields a final empty component; drop it so
    // the line count matches what the reader sees.
    if (lines.count && ![(NSString *)lines.lastObject length]) {
        lines = [lines subarrayWithRange:NSMakeRange(0, lines.count - 1)];
    }
    NSUInteger totalLines = lines.count;
    if (totalLines > LCUpdaterDiagnosticsLogLineLimit) {
        lines = [lines subarrayWithRange:
            NSMakeRange(totalLines - LCUpdaterDiagnosticsLogLineLimit,
                        LCUpdaterDiagnosticsLogLineLimit)];
    }
    [bundle appendFormat:
        @"\nRecent log (last %lu of %lu lines, scrubbed)\n--------------------------------------------\n",
        (unsigned long)lines.count, (unsigned long)totalLines];
    [bundle appendString:lines.count
        ? [lines componentsJoinedByString:@"\n"]
        : @"(log is empty)"];
    [bundle appendString:@"\n"];

    // Final pass over the whole bundle with the exact secrets: no
    // section (counts, sources, settings, log) can bypass redaction.
    return LCUpdaterDiagnosticsScrubbedTextWithSecrets(bundle, secrets);
}
