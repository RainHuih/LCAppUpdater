// LCAppUpdater — host tests for the md4c Markdown policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterMarkdownPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

static NSString *Plain(NSArray<LCUpdaterMarkdownBlock *> *blocks) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (LCUpdaterMarkdownBlock *block in blocks) {
        NSString *prefix = @"";
        if (block.kind == LCUpdaterMarkdownBlockHeading) {
            prefix = [@"#" stringByPaddingToLength:block.headingLevel
                                        withString:@"#"
                                   startingAtIndex:0];
            prefix = [prefix stringByAppendingString:@" "];
        } else if (block.kind == LCUpdaterMarkdownBlockListItem) {
            prefix = block.orderedNumber
                ? [NSString stringWithFormat:@"%lu. ",
                      (unsigned long)block.orderedNumber]
                : @"\u2022 ";
        } else if (block.quoteDepth) {
            prefix = @"> ";
        }
        [lines addObject:[prefix stringByAppendingString:
            block.plainText]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

static BOOL HasTrait(NSArray<LCUpdaterMarkdownBlock *> *blocks,
                     NSString *text,
                     LCUpdaterMarkdownTraits trait) {
    for (LCUpdaterMarkdownBlock *block in blocks) {
        for (LCUpdaterMarkdownRun *run in block.runs) {
            if ([run.text containsString:text] &&
                (run.traits & trait)) {
                return YES;
            }
        }
    }
    return NO;
}

int main(void) {
    @autoreleasepool {
        // Real release-notes shape (2.1-beta.13 notes):
        // two list items, EN + Chinese, no markup loss.
        NSArray *beta = LCUpdaterMarkdownParse(
            @"- EN: Version History Expand now opens on the "
            @"first tap. Unsigned IPAs are no longer rejected.\n"
            @"- \u4E2D\u6587\uFF1AExpand \u73B0\u5728\u4E00"
            @"\u70B9\u5373\u5C55\u5F00\u3002");
        CHECK(beta.count == 2 &&
              [Plain(beta) hasPrefix:@"\u2022 EN: Version"] &&
              [Plain(beta) containsString:@"\u4E2D\u6587"],
              "beta notes list items");

        NSArray *doc = LCUpdaterMarkdownParse(
            @"## What's New\n"
            @"- **Fixed** crash &amp; improved `sync` "
            @"[details](https://example.com/x) ![icon](i.png)\n"
            @"- [x] Done task\n"
            @"1. First\n2. Second\n\n"
            @"> [!WARNING]\n> Breaking change ahead\n\n"
            @"> quoted *text*\n\n"
            @"| Name | Value |\n|---|---|\n| A \\| B | 1 |\n");
        NSString *plain = Plain(doc);
        CHECK([plain containsString:@"## What's New"],
              "heading level");
        CHECK([plain containsString:
                  @"\u2022 Fixed crash & improved sync details icon"],
              "inline bold/code/link/image-alt/entity");
        CHECK(HasTrait(doc, @"Fixed", LCUpdaterMarkdownTraitBold) &&
              HasTrait(doc, @"sync", LCUpdaterMarkdownTraitCode) &&
              HasTrait(doc, @"details", LCUpdaterMarkdownTraitLink),
              "inline traits");
        CHECK([plain containsString:@"\u2022 [x] Done task"],
              "task marker stays literal");
        CHECK([plain containsString:@"1. First\n2. Second"],
              "ordered list numbers");
        CHECK([plain containsString:@"## \u26A0\uFE0F Warning"] &&
              [plain containsString:@"> Breaking change ahead"],
              "admonition heading + quoted body");
        CHECK([plain containsString:@"> quoted text"],
              "blockquote");
        CHECK([plain containsString:@"Name \u00B7 Value"] &&
              [plain containsString:@"A | B \u00B7 1"],
              "table rows joined");

        // Same-line alert fallback (old renderer behavior).
        NSArray *alert = LCUpdaterMarkdownParse(
            @"> [!CAUTION] Same line rest\n> next line\n");
        CHECK([Plain(alert) containsString:
                  @"## \u26A0\uFE0F Caution \u2014 Same line rest"] &&
              [Plain(alert) containsString:@"> next line"],
              "same-line alert");

        // Raw HTML reduction: known tags format, unknown
        // tags verbatim, script content dropped, img alt.
        NSArray *html = LCUpdaterMarkdownParse(
            @"<div align=\"center\"><h1>Title</h1>"
            @"<p>Hello <b>bold</b> "
            @"<img alt=\"Logo\" src=\"x.png\"></p>"
            @"<script>alert(1)</script></div>\n\n"
            @"Inline <i>em</i> <unknown>keep</unknown> "
            @"&unknown; &nbsp;end &#150; dash\n");
        NSString *htmlPlain = Plain(html);
        CHECK([htmlPlain containsString:@"# Title"] &&
              [htmlPlain containsString:@"Hello bold Logo"] &&
              ![htmlPlain containsString:@"alert(1)"],
              "html block heading/img/script-drop");
        CHECK(HasTrait(html, @"bold", LCUpdaterMarkdownTraitBold) &&
              HasTrait(html, @"em", LCUpdaterMarkdownTraitItalic),
              "html inline traits");
        CHECK([htmlPlain containsString:@"<unknown>keep</unknown>"] &&
              [htmlPlain containsString:@"&unknown;"] &&
              [htmlPlain containsString:@" end \u2013 dash"],
              "unknown tag/entity literal, nbsp/en-dash decode");

        // Reference links + autolinks: label/text only.
        NSArray *refs = LCUpdaterMarkdownParse(
            @"[ref link][id] and <https://auto.example/a>\n\n"
            @"[id]: https://example.com\n");
        CHECK([Plain(refs) isEqualToString:
                  @"ref link and https://auto.example/a"] &&
              HasTrait(refs, @"ref link",
                       LCUpdaterMarkdownTraitLink),
              "reference + autolink");

        // Fenced code verbatim, entities/tags untouched.
        NSArray *code = LCUpdaterMarkdownParse(
            @"```swift\nlet x = \"<b>&amp;</b>\"\n\nlet y = 2\n```\n");
        CHECK(code.count == 3 &&
              [Plain(code) containsString:@"<b>&amp;</b>"] &&
              HasTrait(code, @"let x", LCUpdaterMarkdownTraitCode),
              "fenced code verbatim + blank line");

        // Bounds and empties fall back to plain text (nil).
        CHECK(LCUpdaterMarkdownParse(@"") == nil &&
              LCUpdaterMarkdownParse(@"  \n\n ") == nil &&
              LCUpdaterMarkdownParse(nil) == nil,
              "empty notes nil");
        NSString *huge = [@"" stringByPaddingToLength:
            LCUpdaterMarkdownMaxParseLength + 1
            withString:@"a" startingAtIndex:0];
        CHECK(LCUpdaterMarkdownParse(huge) == nil,
              "oversize notes nil");

        // CRLF normalization shares the LF render.
        CHECK([Plain(LCUpdaterMarkdownParse(@"# A\r\n\r\n- B\r\n"))
                  isEqualToString:@"# A\n\u2022 B"],
              "crlf normalized");

        if (failures) {
            NSLog(@"%d markdown policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"Markdown policy tests passed");
        return 0;
    }
}
