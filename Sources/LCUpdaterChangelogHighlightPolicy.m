// LCAppUpdater — changelog keyword highlight policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Linear-time implementation: the text is copied once into a
// unichar buffer (bounded to LCUpdaterChangelogHighlightMaxLength),
// backtick runs / bracket and paren matches are precomputed in
// single passes, excluded ranges are sorted and merged once, and
// the keyword scan walks a cursor over them. Adversarial notes
// (unmatched backticks/brackets/parens, long URL tails) cannot
// force quadratic rescans on the main thread.

#import "LCUpdaterChangelogHighlightPolicy.h"
#import <stdlib.h>
#import <string.h>

const NSUInteger LCUpdaterChangelogHighlightMaxLength = 20000;
const NSUInteger LCUpdaterChangelogHighlightMaxRanges = 256;

static BOOL LCIsASCIIWordChar(unichar c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
           (c >= '0' && c <= '9') || c == '_';
}

static unichar LCFoldASCII(unichar c) {
    return (c >= 'A' && c <= 'Z') ? (unichar)(c - 'A' + 'a') : c;
}

static BOOL LCIsSpaceChar(unichar c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' ||
           c == 0x00A0 || c == 0x3000;
}

/// Keywords, longest first so the first match at a position is the
/// longest ("breaking changes" before "breaking", "安全修复" before
/// "安全"). English entries are lowercase; matching folds case.
static NSArray<NSString *> *LCChangelogKeywords(void) {
    static NSArray<NSString *> *keywords;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray<NSString *> *all = @[
            @"breaking changes", @"breaking change", @"breaking",
            @"deprecated", @"deprecation", @"important", @"security",
            @"critical", @"warning", @"fixed", @"fixes", @"fix",
            @"破坏性变更", @"破壞性變更", @"破坏性", @"破壞性",
            @"安全修复", @"安全修復", @"安全", @"修复", @"修復",
            @"重要", @"注意", @"警告", @"弃用", @"棄用",
        ];
        keywords = [all sortedArrayUsingComparator:
            ^NSComparisonResult(NSString *a, NSString *b) {
                if (a.length != b.length) {
                    return a.length > b.length ? NSOrderedAscending
                                               : NSOrderedDescending;
                }
                return [a compare:b];
            }];
    });
    return keywords;
}

/// End index (exclusive) if `keyword` matches buf[start..], else
/// NSNotFound. The space inside a phrase matches one or more
/// spaces/tabs/hyphens ("breaking-change", "breaking  change").
static NSUInteger LCMatchKeywordAt(const unichar *buf, NSUInteger length,
                                   NSUInteger start, NSString *keyword) {
    NSUInteger i = start;
    for (NSUInteger k = 0; k < keyword.length; k++) {
        unichar want = [keyword characterAtIndex:k];
        if (want == ' ') {
            NSUInteger sepStart = i;
            while (i < length) {
                unichar c = buf[i];
                if (c != ' ' && c != '\t' && c != '-') { break; }
                i++;
            }
            if (i == sepStart) { return NSNotFound; }
            continue;
        }
        if (i >= length || LCFoldASCII(buf[i]) != want) {
            return NSNotFound;
        }
        i++;
    }
    return i;
}

/// Trim trailing sentence punctuation and unmatched closing
/// brackets from a URL/path span, counting brackets once.
static NSUInteger LCTrimURLTail(const unichar *buf, NSUInteger start,
                                NSUInteger end) {
    NSInteger paren = 0, bracket = 0, brace = 0;
    for (NSUInteger i = start; i < end; i++) {
        unichar c = buf[i];
        if (c == '(') { paren++; }
        else if (c == ')') { paren--; }
        else if (c == '[') { bracket++; }
        else if (c == ']') { bracket--; }
        else if (c == '{') { brace++; }
        else if (c == '}') { brace--; }
    }
    while (end > start) {
        unichar c = buf[end - 1];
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

static NSUInteger LCURLTokenEnd(const unichar *buf, NSUInteger length,
                                NSUInteger start) {
    NSUInteger i = start;
    while (i < length) {
        unichar c = buf[i];
        if (LCIsSpaceChar(c) || c == '<' || c == '>' || c == '"' ||
            c == '\'' || c == '`' || c == '|' ||
            c == 0xFF0C || c == 0x3002 || c == 0xFF1B || c == 0xFF1A ||
            c == 0xFF01 || c == 0xFF1F || c == 0xFF09 || c == 0x3011 ||
            c == 0x3012) {
            break;
        }
        i++;
    }
    return LCTrimURLTail(buf, start, i);
}

static BOOL LCHasFoldedPrefixAt(const unichar *buf, NSUInteger length,
                                NSUInteger start, NSString *prefix) {
    if (start + prefix.length > length) { return NO; }
    for (NSUInteger k = 0; k < prefix.length; k++) {
        if (LCFoldASCII(buf[start + k]) !=
            [prefix characterAtIndex:k]) {
            return NO;
        }
    }
    return YES;
}

static BOOL LCIsKnownDomainToken(const unichar *buf, NSUInteger start,
                                 NSUInteger end) {
    static NSSet<NSString *> *tlds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tlds = [NSSet setWithArray:@[
            @"com", @"net", @"org", @"io", @"dev", @"app", @"co",
            @"cn", @"me", @"info", @"xyz", @"site", @"online",
            @"top", @"edu", @"gov", @"mil", @"int", @"biz", @"cc",
            @"tv", @"us", @"uk", @"de", @"jp", @"ai", @"gg",
        ]];
    });
    NSUInteger dot = NSNotFound;
    for (NSUInteger i = start; i < end; i++) {
        if (buf[i] == '.') { dot = i; }
    }
    if (dot == NSNotFound || dot == start || dot + 1 >= end) {
        return NO;
    }
    NSString *tld = [[NSString stringWithCharacters:buf + dot + 1
                                             length:end - dot - 1]
        lowercaseString];
    return [tlds containsObject:tld];
}

/// Spans that must never be highlighted, found in the text itself:
/// backtick code spans, scheme/www. URLs, email addresses, bare
/// domain/paths and raw Markdown links. All sub-scans are linear:
/// backtick pairing uses a precomputed next-same-length-run table,
/// Markdown links use precomputed next-']'/newline and matching
/// paren tables, so no position ever rescans the tail.
static NSArray<NSValue *> *LCIntrinsicExcludedRanges(
    const unichar *buf, NSUInteger length) {
    NSMutableArray<NSValue *> *excluded = [NSMutableArray array];
    if (length == 0) {
        return excluded;
    }
    // Precompute: backtick runs, matching close paren per '(',
    // next ']' and next newline at/after each index.
    NSUInteger *runStart = malloc(length * sizeof(NSUInteger));
    NSUInteger *runEnd = malloc(length * sizeof(NSUInteger));
    NSUInteger runCount = 0;
    NSInteger *parenMatch = malloc(length * sizeof(NSInteger));
    NSUInteger *nextCloseBracket =
        malloc((length + 1) * sizeof(NSUInteger));
    NSUInteger *nextNewline = malloc((length + 1) * sizeof(NSUInteger));
    if (!runStart || !runEnd || !parenMatch || !nextCloseBracket ||
        !nextNewline) {
        free(runStart); free(runEnd); free(parenMatch);
        free(nextCloseBracket); free(nextNewline);
        return excluded;
    }
    for (NSUInteger i = 0; i < length; i++) {
        parenMatch[i] = -1;
    }
    {
        NSUInteger *stack = malloc(length * sizeof(NSUInteger));
        NSUInteger depth = 0;
        if (stack) {
            for (NSUInteger i = 0; i < length; i++) {
                if (buf[i] == '(') {
                    stack[depth++] = i;
                } else if (buf[i] == ')' && depth > 0) {
                    parenMatch[stack[--depth]] = (NSInteger)i;
                }
            }
            free(stack);
        }
    }
    nextCloseBracket[length] = NSNotFound;
    nextNewline[length] = NSNotFound;
    for (NSInteger i = (NSInteger)length - 1; i >= 0; i--) {
        nextCloseBracket[i] = buf[i] == ']' ? (NSUInteger)i
                                            : nextCloseBracket[i + 1];
        nextNewline[i] = buf[i] == '\n' ? (NSUInteger)i
                                        : nextNewline[i + 1];
    }
    for (NSUInteger i = 0; i < length;) {
        if (buf[i] != '`') {
            i++;
            continue;
        }
        NSUInteger end = i;
        while (end < length && buf[end] == '`') {
            end++;
        }
        runStart[runCount] = i;
        runEnd[runCount] = end;
        runCount++;
        i = end;
    }
    // Next run of the same length for each run (reverse pass).
    NSInteger *nextSameRun = NULL;
    if (runCount) {
        nextSameRun = malloc(runCount * sizeof(NSInteger));
        if (!nextSameRun) {
            free(runStart); free(runEnd); free(parenMatch);
            free(nextCloseBracket); free(nextNewline);
            return excluded;
        }
        NSMutableDictionary<NSNumber *, NSNumber *> *lastByLength =
            [NSMutableDictionary dictionary];
        for (NSInteger r = (NSInteger)runCount - 1; r >= 0; r--) {
            NSNumber *key = @(runEnd[r] - runStart[r]);
            NSNumber *next = lastByLength[key];
            nextSameRun[r] = next ? next.integerValue : -1;
            lastByLength[key] = @(r);
        }
    }
    // Backtick spans, greedy left-to-right like the original:
    // an opener pairs with the next same-length run; everything
    // between is code. Unmatched runs exclude nothing.
    NSMutableArray<NSValue *> *codeSpans = [NSMutableArray array];
    for (NSUInteger r = 0; r < runCount;) {
        NSInteger close = nextSameRun ? nextSameRun[r] : -1;
        if (close >= 0) {
            [codeSpans addObject:[NSValue valueWithRange:
                NSMakeRange(runStart[r],
                            runEnd[close] - runStart[r])]];
            r = (NSUInteger)close + 1;
        } else {
            r++;
        }
    }
    free(nextSameRun);

    NSUInteger codeIndex = 0;
    NSUInteger i = 0;
    while (i < length) {
        while (codeIndex < codeSpans.count &&
               NSMaxRange(codeSpans[codeIndex].rangeValue) <= i) {
            codeIndex++;
        }
        if (codeIndex < codeSpans.count &&
            i >= codeSpans[codeIndex].rangeValue.location &&
            i < NSMaxRange(codeSpans[codeIndex].rangeValue)) {
            [excluded addObject:codeSpans[codeIndex]];
            i = NSMaxRange(codeSpans[codeIndex].rangeValue);
            codeIndex++;
            continue;
        }
        unichar c = buf[i];

        // Raw Markdown link/image: [text](destination).
        if (c == '[') {
            NSUInteger close = i + 1 <= length
                ? nextCloseBracket[i + 1] : NSNotFound;
            NSUInteger newline = i + 1 <= length
                ? nextNewline[i + 1] : NSNotFound;
            if (close != NSNotFound &&
                (newline == NSNotFound || close < newline) &&
                close + 1 < length && buf[close + 1] == '(' &&
                parenMatch[close + 1] >= 0) {
                NSUInteger end = (NSUInteger)parenMatch[close + 1] + 1;
                [excluded addObject:[NSValue valueWithRange:
                    NSMakeRange(i, end - i)]];
                i = end;
                continue;
            }
            i++;
            continue;
        }

        // Scheme / www. URL.
        if ((LCHasFoldedPrefixAt(buf, length, i, @"http://") ||
             LCHasFoldedPrefixAt(buf, length, i, @"https://") ||
             LCHasFoldedPrefixAt(buf, length, i, @"www.")) &&
            (i == 0 || !LCIsASCIIWordChar(buf[i - 1]))) {
            NSUInteger end = LCURLTokenEnd(buf, length, i);
            if (end > i) {
                [excluded addObject:[NSValue valueWithRange:
                    NSMakeRange(i, end - i)]];
                i = end;
                continue;
            }
        }

        // Email address or bare domain/path.
        if (((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
             (c >= '0' && c <= '9')) &&
            (i == 0 || (!LCIsASCIIWordChar(buf[i - 1]) &&
                        buf[i - 1] != '.' && buf[i - 1] != '@' &&
                        buf[i - 1] != '-' && buf[i - 1] != '/'))) {
            NSUInteger j = i;
            BOOL hasDot = NO;
            while (j < length) {
                unichar t = buf[j];
                if (LCIsASCIIWordChar(t) || t == '.' || t == '-' ||
                    t == '%' || t == '+') {
                    if (t == '.') { hasDot = YES; }
                    j++;
                } else {
                    break;
                }
            }
            NSUInteger tokenEnd = j;
            while (tokenEnd > i && buf[tokenEnd - 1] == '.') {
                tokenEnd--;
            }
            if (j < length && buf[j] == '@') {
                NSUInteger domainEnd = j + 1;
                BOOL domainDot = NO;
                while (domainEnd < length) {
                    unichar t = buf[domainEnd];
                    if (LCIsASCIIWordChar(t) || t == '.' || t == '-') {
                        if (t == '.') { domainDot = YES; }
                        domainEnd++;
                    } else {
                        break;
                    }
                }
                if (domainDot && domainEnd > j + 1) {
                    NSUInteger end = LCTrimURLTail(buf, i, domainEnd);
                    [excluded addObject:[NSValue valueWithRange:
                        NSMakeRange(i, end - i)]];
                    i = end;
                    continue;
                }
            } else if (hasDot && tokenEnd > i &&
                       (j >= length || buf[j] != '/') &&
                       LCIsKnownDomainToken(buf, i, tokenEnd)) {
                [excluded addObject:[NSValue valueWithRange:
                    NSMakeRange(i, tokenEnd - i)]];
                i = tokenEnd;
                continue;
            } else if (hasDot && j < length && buf[j] == '/') {
                NSUInteger end = LCURLTokenEnd(buf, length, i);
                if (end > i) {
                    [excluded addObject:[NSValue valueWithRange:
                        NSMakeRange(i, end - i)]];
                    i = end;
                    continue;
                }
            }
            i = j > i ? j : i + 1;
            continue;
        }

        i++;
    }
    free(runStart);
    free(runEnd);
    free(parenMatch);
    free(nextCloseBracket);
    free(nextNewline);
    return excluded;
}

NSArray<NSValue *> *LCUpdaterChangelogKeywordRanges(
    NSString *text, NSArray<NSValue *> *excludedRanges) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        return @[];
    }
    NSUInteger length = MIN(text.length,
                            LCUpdaterChangelogHighlightMaxLength);
    unichar *buf = malloc(length * sizeof(unichar));
    if (!buf) {
        return @[];
    }
    [text getCharacters:buf range:NSMakeRange(0, length)];

    NSMutableArray<NSValue *> *excluded =
        [LCIntrinsicExcludedRanges(buf, length) mutableCopy];
    for (NSValue *value in excludedRanges ?: @[]) {
        NSRange range = value.rangeValue;
        if (range.location >= length || range.length == 0) {
            continue;
        }
        if (NSMaxRange(range) > length) {
            range.length = length - range.location;
        }
        [excluded addObject:[NSValue valueWithRange:range]];
    }
    // Sort and merge once; the scan below walks a cursor over the
    // merged ranges instead of testing every range per position.
    [excluded sortUsingComparator:
        ^NSComparisonResult(NSValue *a, NSValue *b) {
            NSRange ra = a.rangeValue;
            NSRange rb = b.rangeValue;
            if (ra.location != rb.location) {
                return ra.location < rb.location ? NSOrderedAscending
                                                 : NSOrderedDescending;
            }
            if (ra.length == rb.length) {
                return NSOrderedSame;
            }
            return ra.length > rb.length ? NSOrderedAscending
                                         : NSOrderedDescending;
        }];
    NSMutableArray<NSValue *> *merged = [NSMutableArray array];
    for (NSValue *value in excluded) {
        NSRange range = value.rangeValue;
        NSValue *last = merged.lastObject;
        if (last && range.location <= NSMaxRange(last.rangeValue)) {
            NSRange lastRange = last.rangeValue;
            NSUInteger end = MAX(NSMaxRange(lastRange),
                                 NSMaxRange(range));
            merged[merged.count - 1] = [NSValue valueWithRange:
                NSMakeRange(lastRange.location,
                            end - lastRange.location)];
        } else {
            [merged addObject:value];
        }
    }

    NSArray<NSString *> *keywords = LCChangelogKeywords();
    NSMutableArray<NSValue *> *matches = [NSMutableArray array];
    NSUInteger excludedIndex = 0;
    NSUInteger i = 0;
    // The range cap ends the whole scan, not just the keyword
    // loop below: checking it in the outer condition is what
    // stops a keyword-dense text at MaxRanges matches.
    while (i < length &&
           matches.count < LCUpdaterChangelogHighlightMaxRanges) {
        while (excludedIndex < merged.count &&
               NSMaxRange(merged[excludedIndex].rangeValue) <= i) {
            excludedIndex++;
        }
        NSRange nextExcluded = excludedIndex < merged.count
            ? merged[excludedIndex].rangeValue
            : NSMakeRange(NSNotFound, 0);
        if (nextExcluded.location != NSNotFound &&
            i >= nextExcluded.location) {
            i = NSMaxRange(nextExcluded);
            continue;
        }
        BOOL matched = NO;
        for (NSString *keyword in keywords) {
            unichar first = [keyword characterAtIndex:0];
            if (LCFoldASCII(buf[i]) != first) {
                continue;
            }
            BOOL english = (first >= 'a' && first <= 'z');
            if (english && i > 0 && LCIsASCIIWordChar(buf[i - 1])) {
                continue;
            }
            NSUInteger end = LCMatchKeywordAt(buf, length, i, keyword);
            if (end == NSNotFound) {
                continue;
            }
            if (english && end < length &&
                LCIsASCIIWordChar(buf[end])) {
                continue;
            }
            // Intersecting the next excluded range disqualifies
            // this keyword; a shorter one may still fit before it.
            if (nextExcluded.location != NSNotFound &&
                end > nextExcluded.location) {
                continue;
            }
            [matches addObject:[NSValue valueWithRange:
                NSMakeRange(i, end - i)]];
            if (matches.count >=
                LCUpdaterChangelogHighlightMaxRanges) {
                break;
            }
            i = end;
            matched = YES;
            break;
        }
        if (!matched) {
            i++;
        }
    }
    free(buf);
    return matches;
}
