// LCAppUpdater — macOS tests for changelog keyword highlighting.
//
// Covers the matching contract the notes renderer relies on:
// English keywords case-insensitive with ASCII word boundaries
// ("prefix" never matches "fix"), Chinese keywords as substrings,
// longest-first overlap resolution, and no matches inside URLs,
// email addresses, bare domains, backtick code spans, raw Markdown
// links, or caller-excluded ranges (rendered link/code runs).

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterChangelogHighlightPolicy.h"

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

/// Matched substrings, in order, for readable expectations.
static NSArray<NSString *> *LCMatched(NSString *text,
                                      NSArray<NSValue *> *excluded) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSValue *value in LCUpdaterChangelogKeywordRanges(text, excluded)) {
        [out addObject:[text substringWithRange:value.rangeValue]];
    }
    return out;
}

static int LCExpectMatches(NSString *text, NSArray<NSString *> *expected,
                           NSString *name) {
    NSArray<NSString *> *actual = LCMatched(text, nil);
    if ([actual isEqualToArray:expected]) {
        return LCPass(name);
    }
    fprintf(stderr, "  text: %s\n  expected: %s\n  actual:   %s\n",
            text.UTF8String,
            [[expected componentsJoinedByString:@"|"] UTF8String],
            [[actual componentsJoinedByString:@"|"] UTF8String]);
    return LCFail(name);
}

int main(void) {
    @autoreleasepool {
        int failures = 0;

        // --- English keywords, case-insensitive ---
        failures += LCExpectMatches(
            @"Breaking change: the old API is deprecated.",
            @[@"Breaking change", @"deprecated"],
            @"breaking change phrase and deprecated match");
        failures += LCExpectMatches(
            @"SECURITY fix for a CRITICAL bug. Important!",
            @[@"SECURITY", @"fix", @"CRITICAL", @"Important"],
            @"case-insensitive security/fix/critical/important");
        failures += LCExpectMatches(
            @"Warning: this fixes the crash; fixed in 1.2.",
            @[@"Warning", @"fixes", @"fixed"],
            @"warning/fixes/fixed match");
        failures += LCExpectMatches(
            @"BREAKING: config format changed",
            @[@"BREAKING"],
            @"bare breaking heading matches");
        failures += LCExpectMatches(
            @"Deprecation notice",
            @[@"Deprecation"],
            @"deprecation matches");

        // --- Word boundaries: no matches inside other words ---
        failures += LCExpectMatches(
            @"prefix suffix fixedly importantly insecure",
            @[],
            @"keywords inside longer words do not match");
        failures += LCExpectMatches(
            @"fix2 2fix security_update",
            @[],
            @"digits/underscore are word characters");
        failures += LCExpectMatches(
            @"(fix) [security] fix: security-related",
            @[@"fix", @"security", @"fix", @"security"],
            @"punctuation and hyphen are boundaries");

        // --- Longest-first overlap resolution ---
        failures += LCExpectMatches(
            @"Breaking changes ahead",
            @[@"Breaking changes"],
            @"breaking changes wins over breaking");
        failures += LCExpectMatches(
            @"breaking-change and breaking  change",
            @[@"breaking-change", @"breaking  change"],
            @"phrase separator may be hyphen or repeated spaces");
        failures += LCExpectMatches(
            @"安全修复与破坏性变更",
            @[@"安全修复", @"破坏性变更"],
            @"Chinese compounds win over their parts");

        // --- Chinese substrings, simplified + traditional ---
        failures += LCExpectMatches(
            @"重要：请注意，本次修复了安全问题，旧接口已弃用。警告！",
            @[@"重要", @"注意", @"修复", @"安全", @"弃用", @"警告"],
            @"Chinese keywords match as substrings");
        failures += LCExpectMatches(
            @"破壞性變更：修復安全問題，舊介面已棄用",
            @[@"破壞性變更", @"修復", @"安全", @"棄用"],
            @"traditional Chinese keywords match");
        failures += LCExpectMatches(
            @"修复fix问题，重要important提示",
            @[@"修复", @"fix", @"重要", @"important"],
            @"mixed CJK/English boundaries still match");

        // --- No matches inside URLs / addresses / code / links ---
        failures += LCExpectMatches(
            @"See https://example.com/security-fix and www.example.com/important for the fix",
            @[@"fix"],
            @"scheme and www. URLs are excluded");
        failures += LCExpectMatches(
            @"(https://example.com/fix). Important",
            @[@"Important"],
            @"URL tail punctuation stays outside the exclusion");
        failures += LCExpectMatches(
            @"Mail security@example.com or visit example.com/warning, then read the warning",
            @[@"warning"],
            @"email and bare domain/path are excluded");
        failures += LCExpectMatches(
            @"Visit security.com. Important",
            @[@"Important"],
            @"bare known-TLD domain is excluded");
        failures += LCExpectMatches(
            @"Run `fix --security` then fix it; ``important`` stays code",
            @[@"fix"],
            @"backtick code spans are excluded");
        failures += LCExpectMatches(
            @"[Important fix](https://example.com/fix) and a real fix",
            @[@"fix"],
            @"raw Markdown link label and destination are excluded");
        failures += LCExpectMatches(
            @"Hello.World notes.txt version 1.5.23 fix",
            @[@"fix"],
            @"prose dots and versions do not exclude following text");

        // --- Caller-excluded ranges (rendered link/code runs) ---
        NSString *linked = @"Important: see the security notes";
        NSRange linkRange = [linked rangeOfString:@"security"];
        NSArray<NSString *> *actual = LCMatched(
            linked, @[[NSValue valueWithRange:linkRange]]);
        failures += [actual isEqualToArray:@[@"Important"]]
            ? LCPass(@"caller-excluded range is not highlighted")
            : LCFail(@"caller-excluded range is not highlighted");
        // A keyword partially overlapping an excluded range is
        // skipped whole, never highlighted in part.
        NSString *partial = @"important warning";
        NSRange overlap = NSMakeRange(5, 10); // "tant warni"
        actual = LCMatched(partial, @[[NSValue valueWithRange:overlap]]);
        failures += [actual isEqualToArray:@[]]
            ? LCPass(@"partially excluded keywords are skipped whole")
            : LCFail(@"partially excluded keywords are skipped whole");
        // Out-of-bounds caller ranges are clamped, not fatal.
        actual = LCMatched(@"fix", @[[NSValue valueWithRange:
            NSMakeRange(2, 100)]]);
        failures += [actual isEqualToArray:@[]]
            ? LCPass(@"out-of-bounds excluded range is clamped")
            : LCFail(@"out-of-bounds excluded range is clamped");

        // --- Degenerate input ---
        failures += LCExpectMatches(@"", @[], @"empty text matches nothing");
        failures += (LCUpdaterChangelogKeywordRanges(nil, nil).count == 0
            ? LCPass(@"nil text matches nothing")
            : LCFail(@"nil text matches nothing"));
        failures += LCExpectMatches(
            @"Just a regular release with new features.",
            @[],
            @"ordinary prose matches nothing");

        // Ranges are exact, sorted and non-overlapping.
        NSString *text = @"fix fix 重要 fix";
        NSArray<NSValue *> *ranges =
            LCUpdaterChangelogKeywordRanges(text, nil);
        BOOL exact = ranges.count == 4 &&
            NSEqualRanges([ranges[0] rangeValue], NSMakeRange(0, 3)) &&
            NSEqualRanges([ranges[1] rangeValue], NSMakeRange(4, 3)) &&
            NSEqualRanges([ranges[2] rangeValue], NSMakeRange(8, 2)) &&
            NSEqualRanges([ranges[3] rangeValue], NSMakeRange(11, 3));
        failures += exact
            ? LCPass(@"ranges are exact and sorted")
            : LCFail(@"ranges are exact and sorted");

        // --- H1: adversarial unmatched brackets/backticks/parens
        // and many excluded ranges stay bounded and correct.
        NSMutableString *adversarial = [NSMutableString string];
        for (NSUInteger i = 0; i < 4000; i++) {
            [adversarial appendString:@"[`( "];
        }
        [adversarial appendString:@"fix"];
        NSArray<NSValue *> *advRanges =
            LCUpdaterChangelogKeywordRanges(adversarial, nil);
        failures += (
            advRanges.count == 1 &&
            [advRanges.firstObject rangeValue].location ==
                adversarial.length - 3 ? LCPass(@"adversarial unmatched brackets still find keyword") : LCFail(@"adversarial highlight case"));
        NSMutableString *manyLinks = [NSMutableString string];
        for (NSUInteger i = 0; i < 400; i++) {
            [manyLinks appendString:@"[fix](https://example.com/x) "];
        }
        [manyLinks appendString:@"security"];
        NSArray<NSValue *> *linkRanges =
            LCUpdaterChangelogKeywordRanges(manyLinks, nil);
        failures += (
            linkRanges.count == 1 ? LCPass(@"keywords inside many links excluded, prose kept") : LCFail(@"adversarial highlight case"));
        NSMutableString *longText = [NSMutableString string];
        for (NSUInteger i = 0; i < 30000; i++) {
            [longText appendString:@"x"];
        }
        [longText appendString:@" fix"];
        failures += (
            LCUpdaterChangelogKeywordRanges(longText, nil).count == 0 ? LCPass(@"highlight input bounded to 20k characters") : LCFail(@"adversarial highlight case"));
        NSMutableString *ticks = [NSMutableString string];
        for (NSUInteger i = 0; i < 5000; i++) {
            [ticks appendString:@"`"];
        }
        [ticks appendString:@" fix `code fix` warning"];
        failures += (
            LCUpdaterChangelogKeywordRanges(ticks, nil).count >= 1 ? LCPass(@"backtick runs do not stall or swallow prose") : LCFail(@"adversarial highlight case"));

        NSMutableString *keywordDense = [NSMutableString string];
        for (NSUInteger i = 0; i < 1000; i++) {
            [keywordDense appendString:@"fix "];
        }
        failures += (
            LCUpdaterChangelogKeywordRanges(keywordDense, nil).count ==
                LCUpdaterChangelogHighlightMaxRanges
                ? LCPass(@"highlight ranges capped")
                : LCFail(@"highlight cap case"));
        NSArray<NSValue *> *equalExcluded = @[
            [NSValue valueWithRange:NSMakeRange(0, 3)],
            [NSValue valueWithRange:NSMakeRange(0, 3)],
        ];
        failures += (
            LCUpdaterChangelogKeywordRanges(@"fix warning",
                                            equalExcluded).count == 1
                ? LCPass(@"equal excluded ranges handled")
                : LCFail(@"equal excluded ranges case"));

        if (failures) {
            fprintf(stderr, "%d changelog highlight test(s) failed\n",
                    failures);
            return 1;
        }
        printf("Changelog highlight policy tests passed\n");
    }
    return 0;
}
