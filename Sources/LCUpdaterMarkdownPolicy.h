// LCAppUpdater — Markdown structure policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Parsing is delegated to vendored md4c 0.6.0 (MIT, see
// Vendor/md4c/LICENSE.md). This layer maps md4c callbacks to
// the block/run structure the UIKit renderer styles, and owns
// the safety rules release notes need: links/images never
// become tappable/loaded objects (label/alt text only), raw
// HTML is reduced to known formatting tags, script/style/svg
// content is dropped, and entities decode with the historical
// LCAppUpdater mapping (unknown named entities stay literal).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Hard bound on Markdown parsing. Input past this returns
/// nil so callers fall back to plain text showing full notes.
FOUNDATION_EXTERN const NSUInteger LCUpdaterMarkdownMaxParseLength;

/// CRLF / CR / Unicode line separators become LF once, up
/// front, so cache keys and placeholders agree with parsing.
FOUNDATION_EXPORT NSString * _Nullable
LCUpdaterMarkdownNormalizeNewlines(NSString * _Nullable text);

typedef NS_OPTIONS(NSUInteger, LCUpdaterMarkdownTraits) {
    LCUpdaterMarkdownTraitBold = 1 << 0,
    LCUpdaterMarkdownTraitItalic = 1 << 1,
    LCUpdaterMarkdownTraitCode = 1 << 2,
    LCUpdaterMarkdownTraitLink = 1 << 3,
    LCUpdaterMarkdownTraitStrikethrough = 1 << 4,
};

typedef NS_ENUM(NSInteger, LCUpdaterMarkdownBlockKind) {
    LCUpdaterMarkdownBlockParagraph = 0,
    LCUpdaterMarkdownBlockHeading,
    LCUpdaterMarkdownBlockListItem,
    LCUpdaterMarkdownBlockCode,
    LCUpdaterMarkdownBlockTableRow,
};

@interface LCUpdaterMarkdownRun : NSObject
@property (nonatomic, copy, readonly) NSString *text;
@property (nonatomic, readonly) LCUpdaterMarkdownTraits traits;
@end

/// One rendered line/entry. Soft and hard breaks split a
/// Markdown paragraph into entries so the UIKit layer can
/// keep the historical per-line paragraph spacing.
@interface LCUpdaterMarkdownBlock : NSObject
@property (nonatomic, readonly) LCUpdaterMarkdownBlockKind kind;
/// 1-6 for headings, otherwise 0.
@property (nonatomic, readonly) NSUInteger headingLevel;
/// Blockquote/admonition nesting (0 = not quoted).
@property (nonatomic, readonly) NSUInteger quoteDepth;
/// List nesting (0 = not in a list; 1 = outermost list).
@property (nonatomic, readonly) NSUInteger listDepth;
/// Ordered-list marker number; 0 for unordered/continuation.
@property (nonatomic, readonly) NSUInteger orderedNumber;
/// A blank line (or rule) preceded this block.
@property (nonatomic, readonly) BOOL afterBlank;
@property (nonatomic, copy, readonly)
    NSArray<LCUpdaterMarkdownRun *> *runs;
@property (nonatomic, copy, readonly) NSString *plainText;
@end

/// Parse notes into blocks, or nil for empty/oversize/
/// unparseable input (caller plain-text fallback).
FOUNDATION_EXPORT NSArray<LCUpdaterMarkdownBlock *> * _Nullable
LCUpdaterMarkdownParse(NSString * _Nullable notes);

NS_ASSUME_NONNULL_END
