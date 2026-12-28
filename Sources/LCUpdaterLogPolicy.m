// LCAppUpdater — pure log redaction policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterLogPolicy.h"

NSString *LCUpdaterLogRedactedLineWithSecrets(
        NSString *line, NSArray<NSString *> *secrets,
        NSString *homePath) {
    NSString *redacted = line ?: @"";
    // Longest first: caller order (an NSSet's allObjects)
    // let a short prefix secret eat the head of a longer
    // one and leave its tail. The >5 floor stays (unlike
    // diagnostics/translation >=4): write-time redaction
    // runs on every log line, and a 4-5 char exact value
    // would mangle ordinary prose; no real stored secret
    // (token/UDID/provider key) is that short.
    NSMutableArray<NSString *> *usable = [NSMutableArray array];
    for (id secret in secrets ?: @[]) {
        if ([secret isKindOfClass:[NSString class]] &&
            [(NSString *)secret length] > 5) {
            [usable addObject:secret];
        }
    }
    [usable sortUsingComparator:^NSComparisonResult(
                NSString *a, NSString *b) {
        if (a.length != b.length) {
            return a.length > b.length ? NSOrderedAscending
                                       : NSOrderedDescending;
        }
        return [a compare:b];
    }];
    for (NSString *secret in usable) {
        redacted = [redacted
            stringByReplacingOccurrencesOfString:secret
                                      withString:@"***"];
    }
    // Compile the redaction patterns once, not per log line.
    // A pattern that fails to compile is skipped (nil entry
    // filtered out), matching the old per-call behavior where
    // messaging a nil regex was a no-op. Order matters:
    // header/JSON forms first (they own the rest of the
    // value), URL userinfo before e-mail (pass@host would
    // otherwise match as an address), generic assignments
    // after the shapes they would partially eat.
    static NSArray<NSArray<NSString *> *> *rules;
    static NSArray<NSRegularExpression *> *regexes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        rules = @[
            // Authorization / Cookie headers, any scheme or
            // value shape, to end of line.
            @[@"(?i)\\b((?:proxy-)?authorization\\s*[:=]\\s*)[^\\r\\n]+",
              @"$1***"],
            @[@"(?i)\\b((?:set-)?cookie\\s*[:=]\\s*)[^\\r\\n]+",
              @"$1***"],
            // JSON fields: "token": "value" (either quote
            // style), including compound names.
            @[@"(?i)([\"'](?:[^\"'\\r\\n]*(?:token|password|passwd|secret|api[_-]?key|access[_-]?key|authorization|cookie|session[_-]?id|udid|signature|unlock[_-]?code)[^\"'\\r\\n]*|(?:[A-Za-z0-9]+[_-])*(?:sig|key|auth|pwd|pass|sid|otp|pin|csrf|bearer)(?:[_-][A-Za-z0-9]+)*)[\"']\\s*:\\s*)([\"'])(?:\\\\.|(?!\\2)[^\\\\\\r\\n])*\\2",
              @"$1$2***$2"],
            // URL userinfo: scheme://user:pass@host.
            @[@"\\b([A-Za-z][A-Za-z0-9+.-]*://)[^/\\s@]+@",
              @"$1***@"],
            @[@"(//)[^/\\s@]+@", @"$1***@"],
            // Bare credential shapes.
            @[@"(?i)\\bBearer\\s+\\S+", @"***"],
            @[@"sk-[A-Za-z0-9_-]{8,}", @"***"],
            @[@"gh[pousr]_[A-Za-z0-9]{8,}", @"***"],
            @[@"github_pat_[A-Za-z0-9_]{8,}", @"***"],
            @[@"(?i)Basic\\s+[A-Za-z0-9+/=]{8,}", @"***"],
            // Shapes the diagnostics table already knew and
            // the write-time table did not: a bare key in a
            // log line survived until export.
            @[@"\\bAIza[0-9A-Za-z_-]{20,}\\b", @"***"],
            @[@"\\bgsk_[A-Za-z0-9]{12,}\\b", @"***"],
            @[@"\\bhf_[A-Za-z0-9]{12,}\\b", @"***"],
            @[@"\\bxai-[A-Za-z0-9]{12,}\\b", @"***"],
            @[@"\\bglpat-[A-Za-z0-9_-]{12,}\\b", @"***"],
            @[@"\\bnpm_[A-Za-z0-9]{12,}\\b", @"***"],
            @[@"\\b(?:AKIA|ASIA)[0-9A-Z]{12,}\\b", @"***"],
            @[@"\\bxox[baprs]-[A-Za-z0-9-]{10,}\\b", @"***"],
            @[@"\\beyJ[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\b",
              @"***"],
            @[@"\\b\\d{8,10}:[A-Za-z0-9_-]{30,}\\b", @"***"],
            // Assignments, quoted value first (spaces inside),
            // then bare value with ':' or '='. A comma inside
            // the value is part of it (token=abc,def), while
            // ", " still ends it for prose. The name may be a
            // compound carrying the credential core anywhere
            // (access_token, client_secret, x_api_key,
            // accessToken), mirroring the JSON-field rule
            // above: \b before the bare core never matched
            // inside a compound, so those values leaked.
            // Bare "code" stays standalone-only, so decode=/
            // barcode= assignments stay readable. B3-M3:
            // sig / bare key join as separator-bounded
            // components (signal=/monkey= stay readable),
            // signature (X-Amz-Signature) and unlockCode as
            // compound cores, Bearer case-insensitive — the
            // Diagnostics table already covered all of
            // these; the log table did not. Same for
            // auth/pwd/pass/sid/otp/pin/csrf/bearer= as
            // separator-bounded components (author= stays
            // readable: auth is not a free core) and
            // accessKey/accessKeyId via the access-key core.
            @[@"(?i)\\b((?:[A-Za-z0-9_-]*(?:token|password|passwd|secret|api[_-]?key|(?:private|signing|master|encryption|license|consumer|ssh|activation|product|account|access)[_-]?key|session|udid|authorization|cookie|credential|signature|unlock[_-]?code)[A-Za-z0-9_-]*|(?:[A-Za-z0-9]+[_-])*(?:sig|key|auth|pwd|pass|sid|otp|pin|csrf|bearer)(?:[_-][A-Za-z0-9]+)*|code))(\\s*[:=]\\s*)([\\\"'])(?:\\\\.|(?!\\3)[^\\\\\\r\\n])*\\3",
              @"$1$2$3***$3"],
            @[@"(?i)\\b((?:[A-Za-z0-9_-]*(?:token|password|passwd|secret|api[_-]?key|(?:private|signing|master|encryption|license|consumer|ssh|activation|product|account|access)[_-]?key|session|udid|authorization|cookie|credential|signature|unlock[_-]?code)[A-Za-z0-9_-]*|(?:[A-Za-z0-9]+[_-])*(?:sig|key|auth|pwd|pass|sid|otp|pin|csrf|bearer)(?:[_-][A-Za-z0-9]+)*|code))(\\s*[:=]\\s*)(?![\\\"']\\*\\*\\*[\\\"'])[^\\s,;&\\]}]+(?:,[^\\s,;&\\]}]+)*",
              @"$1$2***"],
            // Multi-word unquoted password/passphrase/
            // passcode: the assignment pass above took only
            // the first word, leaving the rest readable;
            // the rest of the line is the value, as in the
            // diagnostics table. A quoted "***" value is
            // already safe and keeps the rest of its line.
            @[@"(?i)\\b((?:[A-Za-z0-9_-]*(?:password|passphrase|passcode)[A-Za-z0-9_-]*)\\s*[:=]\\s*)(?:\\*\\*\\*[ \t]+[^\\r\\n]+|(?![\\\"'])(?!\\*\\*\\*[\\\"'])\\S[^\\r\\n]*)",
              @"$1***"],
            // E-mail addresses.
            @[@"\\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}\\b",
              @"***"],
            // Device identifiers: UUID, grouped UDID, and the
            // bare undashed forms (24/25-hex modern, 40-hex
            // legacy; a SHA-1 in a log line goes too —
            // conservative, payload hashes are 64-hex).
            @[@"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}",
              @"***"],
            @[@"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}", @"***"],
            @[@"\\b[0-9A-Fa-f]{24,25}\\b", @"***"],
            @[@"\\b[0-9A-Fa-f]{40}\\b", @"***"],
        ];
        NSMutableArray<NSRegularExpression *> *compiled =
            [NSMutableArray array];
        for (NSArray<NSString *> *rule in rules) {
            NSRegularExpression *re =
                [NSRegularExpression regularExpressionWithPattern:rule[0]
                                                          options:0
                                                            error:nil];
            // Keep indexes aligned with rules even when a
            // pattern fails: NSNull placeholder, skipped below.
            [compiled addObject:re ?: (id)[NSNull null]];
        }
        regexes = [compiled copy];
    });
    for (NSUInteger i = 0; i < regexes.count; i++) {
        id entry = regexes[i];
        if (![entry isKindOfClass:[NSRegularExpression class]]) {
            continue;
        }
        redacted = [(NSRegularExpression *)entry
            stringByReplacingMatchesInString:redacted
                                     options:0
                                       range:NSMakeRange(0, redacted.length)
                                withTemplate:rules[i][1]];
    }
    if (homePath.length) {
        redacted = [redacted stringByReplacingOccurrencesOfString:homePath
                                                       withString:@"~"];
    }
    return redacted;
}

NSString *LCUpdaterLogRedactedLine(NSString *line,
                                   NSString *token,
                                   NSString *homePath) {
    return LCUpdaterLogRedactedLineWithSecrets(
        line, token ? @[token] : nil, homePath);
}

NSData *LCUpdaterLogDataAfterTrimming(NSData *existing,
                                      NSUInteger incomingBytes,
                                      NSUInteger maxBytes) {
    if (!existing.length) {
        return [NSData data];
    }
    if (existing.length + incomingBytes <= maxBytes) {
        return existing;
    }
    // The incoming line alone fills (or overfills) the cap:
    // nothing of the old log can stay. The caller truncates
    // the line itself to the cap.
    if (incomingBytes >= maxBytes) {
        return [NSData data];
    }
    // Drop the oldest half (cut at a line boundary) instead of
    // deleting the whole log — but never keep so much that
    // kept + incoming still exceeds the cap, and work on
    // bytes, not decoded text: a non-UTF-8 existing file
    // (corruption, another writer) must not be wiped whole
    // by the next line.
    NSUInteger budget = maxBytes - incomingBytes;
    NSUInteger keepFrom = existing.length / 2;
    BOOL budgetCut = existing.length - keepFrom > budget;
    if (budgetCut) {
        keepFrom = existing.length - budget;
    }
    const unsigned char *bytes = existing.bytes;
    // A budget cut landing exactly on a line boundary keeps
    // from there instead of scanning past the first kept
    // line. (The plain oldest-half cut keeps its historical
    // scan-to-next-line behavior.)
    if (budgetCut &&
        (keepFrom == 0 || bytes[keepFrom - 1] == '\n')) {
        return [existing subdataWithRange:
            NSMakeRange(keepFrom, existing.length - keepFrom)];
    }
    NSUInteger start = keepFrom;
    while (start < existing.length && bytes[start] != '\n') {
        start++;
    }
    if (start >= existing.length) {
        // No line boundary in the kept region: drop it all
        // rather than keep a partial line.
        return [NSData data];
    }
    return [existing subdataWithRange:
        NSMakeRange(start + 1, existing.length - start - 1)];
}
