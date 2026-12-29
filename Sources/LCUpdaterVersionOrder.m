// LCAppUpdater — shared numerical version ordering and installed identity.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterVersionOrder.h"

static NSString *LCUpdaterVersionSafeString(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value stringValue];
    }
    return nil;
}

/// De-zeroed numeric run ("007" -> "7", "000" -> "0"), kept as a
/// string so components past longLong range stay distinct in
/// canonical identity even where ordering saturates.
static NSString *LCUpdaterDezeroedRun(NSString *run) {
    NSUInteger i = 0;
    while (i + 1 < run.length && [run characterAtIndex:i] == '0') {
        i++;
    }
    return i ? [run substringFromIndex:i] : run;
}

/// YES when every character is alphanumeric or one of the
/// comparator's suffix separators. A clean suffix canonicalizes
/// to alpha/numeric tokens; anything else (crafted punctuation,
/// identity separators) must keep its exact spelling so two
/// different components can never collapse into one identity.
static BOOL LCUpdaterSuffixIsClean(NSString *suffix) {
    NSCharacterSet *clean = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyz"
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            @"0123456789.-+_: "];
    return [suffix rangeOfCharacterFromSet:
                [clean invertedSet]].location == NSNotFound;
}

/// Canonical suffix: lowercased alpha/numeric tokens joined by
/// ".", separators dropped, numeric tokens de-zeroed. This is
/// the one suffix shape both ordering and identity use, so
/// "beta.1" / "beta1" / "Beta01" / ":beta" respellings compare
/// equal AND dedupe equal. A dirty suffix keeps its lowercased
/// exact spelling (separators trimmed) for ordering.
static NSString *LCUpdaterCanonicalSuffix(NSString *rest) {
    NSString *trimmed = [rest stringByTrimmingCharactersInSet:
        [NSCharacterSet characterSetWithCharactersInString:
            @".-+_: "]];
    if (!trimmed.length) {
        return @"";
    }
    if (!LCUpdaterSuffixIsClean(trimmed)) {
        return trimmed.lowercaseString;
    }
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    NSUInteger i = 0;
    NSUInteger len = trimmed.length;
    while (i < len) {
        unichar ch = [trimmed characterAtIndex:i];
        BOOL digit = ch >= '0' && ch <= '9';
        BOOL alpha = (ch >= 'a' && ch <= 'z') ||
                     (ch >= 'A' && ch <= 'Z');
        if (!digit && !alpha) {
            i++; // separator between tokens
            continue;
        }
        NSUInteger start = i;
        while (i < len) {
            unichar c = [trimmed characterAtIndex:i];
            BOOL cDigit = c >= '0' && c <= '9';
            BOOL cAlpha = (c >= 'a' && c <= 'z') ||
                          (c >= 'A' && c <= 'Z');
            if (digit ? !cDigit : !cAlpha) {
                break;
            }
            i++;
        }
        NSString *token =
            [trimmed substringWithRange:NSMakeRange(start, i - start)];
        [tokens addObject:digit ? LCUpdaterDezeroedRun(token)
                                : token.lowercaseString];
    }
    return [tokens componentsJoinedByString:@"."];
}

/// The one shared parse: numeric dot components plus the
/// canonical suffix. Ordering, comparability and canonical
/// identity all read this, never a private re-parse.
static void LCUpdaterParseVersion(NSString *raw,
                                  NSMutableArray<NSString *> **outNums,
                                  NSString **outSuffix) {
    *outNums = [NSMutableArray array];
    *outSuffix = @"";
    NSString *text = [LCUpdaterVersionSafeString(raw) stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return;
    }
    if ([text.lowercaseString hasPrefix:@"v"] && text.length > 1) {
        unichar c = [text characterAtIndex:1];
        if (c >= '0' && c <= '9') {
            text = [text substringFromIndex:1];
        }
    }
    NSUInteger i = 0;
    NSUInteger len = text.length;
    while (i < len) {
        unichar ch = [text characterAtIndex:i];
        if (ch >= '0' && ch <= '9') {
            NSUInteger start = i;
            while (i < len) {
                unichar d = [text characterAtIndex:i];
                if (d < '0' || d > '9') {
                    break;
                }
                i++;
            }
            // De-zeroed string, not longLong: components past
            // LLONG_MAX must order distinctly, matching identity.
            [*outNums addObject:LCUpdaterDezeroedRun(
                [text substringWithRange:NSMakeRange(start, i - start)])];
            if (i < len && [text characterAtIndex:i] == '.') {
                i++;
                continue;
            }
            break;
        } else {
            break;
        }
    }
    if (i < len) {
        NSString *rest = [text substringFromIndex:i];
        // SemVer build metadata (+...) never affects precedence
        // or identity: "1.0+build1" == "1.0", "1.0-beta+5" is beta.
        NSRange plus = [rest rangeOfString:@"+"];
        if (plus.location != NSNotFound) {
            rest = [rest substringToIndex:plus.location];
        }
        *outSuffix = LCUpdaterCanonicalSuffix(rest);
    }
}


/// Numeric-string compare (de-zeroed): longer wins, then lexical.
static NSComparisonResult LCUpdaterCompareNumericStrings(NSString *a, NSString *b) {
    NSString *x = a.length ? a : @"0";
    NSString *y = b.length ? b : @"0";
    if (x.length != y.length) {
        return x.length < y.length ? NSOrderedAscending : NSOrderedDescending;
    }
    return [x compare:y];
}

/// Suffix rank: prerelease (alpha/beta/rc/unknown) < release (no
/// suffix) < post-release (hotfix/patch/sp/final/stable...).
static NSInteger LCUpdaterSuffixRank(NSString *suffix) {
    if (!suffix.length) return 1;
    NSString *first = [suffix componentsSeparatedByString:@"."].firstObject;
    static NSSet *post;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        post = [NSSet setWithObjects:@"hotfix", @"patch", @"sp",
                @"final", @"release", @"stable", @"update", nil];
    });
    return [post containsObject:first] ? 2 : 0;
}

NSString *LCUpdaterVersionCanonicalComponent(NSString *value,
                                             BOOL isBuild) {
    NSString *text = [LCUpdaterVersionSafeString(value)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) {
        return @"";
    }
    NSString *body = text;
    if (body.length > 1 &&
        ([body characterAtIndex:0] == 'v' ||
         [body characterAtIndex:0] == 'V')) {
        unichar next = [body characterAtIndex:1];
        if (next >= '0' && next <= '9') {
            body = [body substringFromIndex:1];
        }
    }
    // Numeric dot components, parsed exactly as the comparator
    // parses them (a dot is consumed even when no digit follows,
    // leaving the rest to the suffix).
    NSMutableArray<NSString *> *components = [NSMutableArray array];
    NSUInteger i = 0;
    NSUInteger len = body.length;
    while (i < len) {
        unichar ch = [body characterAtIndex:i];
        if (ch < '0' || ch > '9') {
            break;
        }
        NSUInteger start = i;
        while (i < len) {
            unichar d = [body characterAtIndex:i];
            if (d < '0' || d > '9') {
                break;
            }
            i++;
        }
        [components addObject:LCUpdaterDezeroedRun(
            [body substringWithRange:NSMakeRange(start, i - start)])];
        if (i < len && [body characterAtIndex:i] == '.') {
            i++;
            continue;
        }
        break;
    }
    NSString *rest = i < len ? [body substringFromIndex:i] : @"";
    if (!isBuild) {
        NSRange plus = [rest rangeOfString:@"+"];
        if (plus.location != NSNotFound) {
            rest = [rest substringToIndex:plus.location];
        }
    }
    if (!components.count) {
        // Non-numeric component ("Beta01"): the whole text is
        // the suffix, canonicalized exactly as the comparator
        // canonicalizes it — clean spellings tokenize, dirty
        // ones keep their lowercased exact spelling with
        // separator edges trimmed, and a version's "+..."
        // build metadata is dropped (already stripped from
        // `rest` above; here the whole body is the rest).
        return LCUpdaterCanonicalSuffix(isBuild ? body : rest);
    }
    if (isBuild) {
        // The comparator ignores a numeric build's suffix
        // entirely ("20a" == "20b" == "20"), so identity must
        // too, or the respelling re-alerts.
        rest = @"";
    }
    // A dirty version suffix falls through to the normalized
    // components + canonical suffix below: the comparator
    // lowercases it and trims its separator edges, and the
    // numeric part de-zeroes / drops trailing zeros / drops
    // the "v" prefix, so "1.0-Beta!", "v1.00-beta!" and
    // "1.0--beta!+meta" are one identity exactly as they are
    // one ordering. Returning the raw text here made each
    // respelling re-alert. Distinct dirty suffixes stay
    // distinct: the canonical suffix keeps their exact
    // (lowercased) punctuation.
    NSUInteger minimum = isBuild ? 1 : 2;
    while (components.count > minimum &&
           [components.lastObject isEqualToString:@"0"]) {
        [components removeLastObject];
    }
    while (components.count < minimum) {
        [components addObject:@"0"];
    }
    NSString *normalized = [components componentsJoinedByString:@"."];
    NSString *suffix = LCUpdaterCanonicalSuffix(rest);
    return suffix.length
        ? [NSString stringWithFormat:@"%@-%@", normalized, suffix]
        : normalized;
}

NSComparisonResult LCUpdaterVersionCompare(NSString *a,
                                           NSString *aBuild,
                                           NSString *b,
                                           NSString *bBuild) {
    NSMutableArray<NSString *> *an = nil;
    NSMutableArray<NSString *> *bn = nil;
    NSString *as = nil;
    NSString *bs = nil;
    LCUpdaterParseVersion(a, &an, &as);
    LCUpdaterParseVersion(b, &bn, &bs);
    NSUInteger count = MAX(an.count, bn.count);
    for (NSUInteger i = 0; i < count; i++) {
        NSComparisonResult c = LCUpdaterCompareNumericStrings(
            i < an.count ? an[i] : nil, i < bn.count ? bn[i] : nil);
        if (c != NSOrderedSame) {
            return c;
        }
    }
    NSInteger aRank = LCUpdaterSuffixRank(as);
    NSInteger bRank = LCUpdaterSuffixRank(bs);
    if (aRank != bRank) {
        return aRank < bRank ? NSOrderedAscending : NSOrderedDescending;
    }
    if (as.length && bs.length) {
        NSComparisonResult suffix = [as compare:bs options:NSNumericSearch];
        if (suffix != NSOrderedSame) {
            return suffix;
        }
    }
    if (LCUpdaterVersionSafeString(aBuild).length || LCUpdaterVersionSafeString(bBuild).length) {
        NSMutableArray<NSString *> *abn = nil;
        NSMutableArray<NSString *> *bbn = nil;
        NSString *absuf = nil;
        NSString *bbsuf = nil;
        LCUpdaterParseVersion(aBuild, &abn, &absuf);
        LCUpdaterParseVersion(bBuild, &bbn, &bbsuf);
        if (abn.count || bbn.count) {
            NSUInteger bcount = MAX(abn.count, bbn.count);
            for (NSUInteger i = 0; i < bcount; i++) {
                NSComparisonResult c = LCUpdaterCompareNumericStrings(
                    i < abn.count ? abn[i] : nil,
                    i < bbn.count ? bbn[i] : nil);
                if (c != NSOrderedSame) {
                    return c;
                }
            }
            // Numeric magnitude tied. When exactly one build
            // is numeric, that magnitude is 0 and the other
            // build is a known non-numeric spelling: they are
            // different builds (canonical identity already
            // says so), never the same version. Class rank
            // matches the Service sort (numeric < non-numeric
            // at zero magnitude; a positive numeric build
            // still outranks a non-numeric one above). An
            // empty build stays tied with "0": unknown build
            // proves nothing either way.
            BOOL aKnown = LCUpdaterVersionSafeString(aBuild).length > 0;
            BOOL bKnown = LCUpdaterVersionSafeString(bBuild).length > 0;
            if (aKnown && bKnown && (abn.count == 0) != (bbn.count == 0)) {
                return abn.count == 0 ? NSOrderedDescending
                                      : NSOrderedAscending;
            }
        } else {
            // Neither build is numeric: compare canonical
            // spellings, so "Beta01" and "beta1" are the same
            // build here exactly as they are in dedupe identity.
            NSString *ab = LCUpdaterVersionCanonicalComponent(
                aBuild, YES);
            NSString *bb = LCUpdaterVersionCanonicalComponent(
                bBuild, YES);
            NSComparisonResult build = [ab compare:bb options:NSNumericSearch];
            if (build != NSOrderedSame) {
                return build;
            }
        }
    }
    return NSOrderedSame;
}

BOOL LCUpdaterVersionsAreComparable(NSString *a, NSString *b) {
    NSMutableArray<NSString *> *an = nil;
    NSMutableArray<NSString *> *bn = nil;
    NSString *as = nil;
    NSString *bs = nil;
    LCUpdaterParseVersion(a, &an, &as);
    LCUpdaterParseVersion(b, &bn, &bs);
    return an.count > 0 && bn.count > 0;
}

BOOL LCUpdaterVersionIsNumeric(NSString *value) {
    NSMutableArray<NSString *> *numbers = nil;
    NSString *suffix = nil;
    LCUpdaterParseVersion(value, &numbers, &suffix);
    return numbers.count > 0;
}

BOOL LCUpdaterVersionIsOlder(NSString *installed,
                             NSString *installedBuild,
                             NSString *latest,
                             NSString *latestBuild) {
    if (LCUpdaterVersionSafeString(latest).length == 0) {
        return NO;
    }
    if (LCUpdaterVersionSafeString(installed).length == 0) {
        return YES;
    }
    if (!LCUpdaterVersionsAreComparable(installed, latest)) {
        NSString *ia = [LCUpdaterVersionSafeString(installed) lowercaseString] ?: @"";
        NSString *lb = [LCUpdaterVersionSafeString(latest) lowercaseString] ?: @"";
        if ([ia isEqualToString:lb]) {
            NSString *ib = LCUpdaterVersionSafeString(installedBuild) ?: @"";
            NSString *lbb = LCUpdaterVersionSafeString(latestBuild) ?: @"";
            return ib.length && lbb.length
                ? ![ib isEqualToString:lbb] &&
                    [ib compare:lbb options:NSNumericSearch] == NSOrderedAscending
                : NO;
        }
        return NO;
    }
    return LCUpdaterVersionCompare(installed, installedBuild, latest, latestBuild) == NSOrderedAscending;
}

BOOL LCUpdaterVersionMatchesInstalled(NSString *version,
                                      NSString *buildVersion,
                                      NSString *installedVersion,
                                      NSString *installedBuild) {
    NSString *iv = LCUpdaterVersionSafeString(installedVersion) ?: @"";
    NSString *sv = LCUpdaterVersionSafeString(version) ?: @"";
    if (iv.length == 0 || sv.length == 0) {
        return NO;
    }
    if (LCUpdaterVersionCompare(iv, installedBuild, sv, buildVersion) == NSOrderedSame) {
        return YES;
    }
    NSString *ia = iv.lowercaseString;
    NSString *sb = sv.lowercaseString;
    if ([ia hasPrefix:@"v"]) {
        ia = [ia substringFromIndex:1];
    }
    if ([sb hasPrefix:@"v"]) {
        sb = [sb substringFromIndex:1];
    }
    // Equal version (ignoring a leading v) is current when either
    // build is unknown; only two known, different builds differ.
    return [ia isEqualToString:sb] &&
        (LCUpdaterVersionSafeString(installedBuild).length == 0 ||
         LCUpdaterVersionSafeString(buildVersion).length == 0 ||
         [LCUpdaterVersionSafeString(installedBuild) isEqualToString:
          LCUpdaterVersionSafeString(buildVersion)]);
}

void LCUpdaterVersionSplitBuildSuffix(NSString *version,
                                     NSString **outCleanVersion,
                                     NSString **outBuildVersion) {
    if (outCleanVersion) { *outCleanVersion = nil; }
    if (outBuildVersion) { *outBuildVersion = nil; }
    if (![version isKindOfClass:[NSString class]]) {
        return;
    }
    NSString *trimmed = [version stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *clean = trimmed;
    NSString *build = nil;
    // Archive versions carry the build as a trailing " (build)"
    // (LCUpdaterArchiveVersionForSourceVersion). Only a final
    // parenthesised group with no nested parens/space inside is a
    // build; anything else is part of the version as written.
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
    if (outCleanVersion) { *outCleanVersion = clean; }
    if (outBuildVersion) { *outBuildVersion = build; }
}
