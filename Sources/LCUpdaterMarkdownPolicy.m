// LCAppUpdater — Markdown structure policy (Foundation only).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
// Markdown parsing by vendored md4c (MIT); see Vendor/md4c.

#import "LCUpdaterMarkdownPolicy.h"
#import "Vendor/md4c/md4c.h"

const NSUInteger LCUpdaterMarkdownMaxParseLength = 60000;

NSString *LCUpdaterMarkdownNormalizeNewlines(NSString *text) {
    if (!text.length) {
        return text;
    }
    unichar nelChar = 0x0085;
    NSString *nel = [NSString stringWithCharacters:&nelChar
                                            length:1];
    if ([text rangeOfString:@"\r"].location == NSNotFound &&
        [text rangeOfString:@"\u2028"].location == NSNotFound &&
        [text rangeOfString:@"\u2029"].location == NSNotFound &&
        [text rangeOfString:nel].location == NSNotFound) {
        return text;
    }
    text = [text stringByReplacingOccurrencesOfString:@"\r\n"
                                           withString:@"\n"];
    text = [text stringByReplacingOccurrencesOfString:@"\r"
                                           withString:@"\n"];
    text = [text stringByReplacingOccurrencesOfString:@"\u2028"
                                           withString:@"\n"];
    text = [text stringByReplacingOccurrencesOfString:@"\u2029"
                                           withString:@"\n"];
    return [text stringByReplacingOccurrencesOfString:nel
                                           withString:@"\n"];
}

@interface LCUpdaterMarkdownRun ()
@property (nonatomic, copy, readwrite) NSString *text;
@property (nonatomic, readwrite) LCUpdaterMarkdownTraits traits;
- (instancetype)initWithText:(NSString *)text
                      traits:(LCUpdaterMarkdownTraits)traits;
@end
@implementation LCUpdaterMarkdownRun
- (instancetype)initWithText:(NSString *)text
                      traits:(LCUpdaterMarkdownTraits)traits {
    self = [super init];
    if (self) {
        _text = [text copy];
        _traits = traits;
    }
    return self;
}
@end

@interface LCUpdaterMarkdownBlock ()
@property (nonatomic, readwrite) LCUpdaterMarkdownBlockKind kind;
@property (nonatomic, readwrite) NSUInteger headingLevel;
@property (nonatomic, readwrite) NSUInteger quoteDepth;
@property (nonatomic, readwrite) NSUInteger listDepth;
@property (nonatomic, readwrite) NSUInteger orderedNumber;
@property (nonatomic, readwrite) BOOL afterBlank;
@property (nonatomic, copy, readwrite)
    NSArray<LCUpdaterMarkdownRun *> *runs;
@end
@implementation LCUpdaterMarkdownBlock
- (NSString *)plainText {
    NSMutableString *text = [NSMutableString string];
    for (LCUpdaterMarkdownRun *run in self.runs) {
        [text appendString:run.text ?: @""];
    }
    return text;
}
@end

#pragma mark - Entities

/// query like ?a=1&copy=2 is left alone.
static NSDictionary<NSString *, NSString *> *
LCMarkdownNamedEntities(void) {
    // Packed C table (name + code point; 0 = empty):
    // the @{} literal form cost ~14 KB of CFStrings and
    // dict-init for the same 163 entries.
    static const struct { char name[8]; uint16_t cp; }
        table[] = {
        {"amp", 0x0026},
        {"AMP", 0x0026},
        {"lt", 0x003C},
        {"LT", 0x003C},
        {"gt", 0x003E},
        {"GT", 0x003E},
        {"quot", 0x0022},
        {"QUOT", 0x0022},
        {"apos", 0x0027},
        {"nbsp", 0x0020},
        {"ensp", 0x0020},
        {"emsp", 0x0020},
        {"thinsp", 0x0020},
        {"shy", 0x0000},
        {"zwnj", 0x200C},
        {"zwj", 0x200D},
        {"lrm", 0x200E},
        {"rlm", 0x200F},
        {"Tab", 0x0020},
        {"NewLine", 0x0020},
        {"copy", 0x00A9},
        {"COPY", 0x00A9},
        {"reg", 0x00AE},
        {"REG", 0x00AE},
        {"trade", 0x2122},
        {"hellip", 0x2026},
        {"mdash", 0x2014},
        {"ndash", 0x2013},
        {"lsquo", 0x2018},
        {"rsquo", 0x2019},
        {"sbquo", 0x201A},
        {"ldquo", 0x201C},
        {"rdquo", 0x201D},
        {"bdquo", 0x201E},
        {"laquo", 0x00AB},
        {"raquo", 0x00BB},
        {"middot", 0x00B7},
        {"bull", 0x2022},
        {"dagger", 0x2020},
        {"Dagger", 0x2021},
        {"permil", 0x2030},
        {"prime", 0x2032},
        {"Prime", 0x2033},
        {"larr", 0x2190},
        {"uarr", 0x2191},
        {"rarr", 0x2192},
        {"darr", 0x2193},
        {"harr", 0x2194},
        {"minus", 0x2212},
        {"times", 0x00D7},
        {"divide", 0x00F7},
        {"plusmn", 0x00B1},
        {"deg", 0x00B0},
        {"micro", 0x00B5},
        {"para", 0x00B6},
        {"sect", 0x00A7},
        {"euro", 0x20AC},
        {"pound", 0x00A3},
        {"yen", 0x00A5},
        {"cent", 0x00A2},
        {"curren", 0x00A4},
        {"sup1", 0x00B9},
        {"sup2", 0x00B2},
        {"sup3", 0x00B3},
        {"frac14", 0x00BC},
        {"frac12", 0x00BD},
        {"frac34", 0x00BE},
        {"iexcl", 0x00A1},
        {"iquest", 0x00BF},
        {"szlig", 0x00DF},
        {"agrave", 0x00E0},
        {"eacute", 0x00E9},
        {"Eacute", 0x00C9},
        {"ccedil", 0x00E7},
        {"ntilde", 0x00F1},
        {"auml", 0x00E4},
        {"Auml", 0x00C4},
        {"ouml", 0x00F6},
        {"Ouml", 0x00D6},
        {"uuml", 0x00FC},
        {"Uuml", 0x00DC},
        {"aring", 0x00E5},
        {"oslash", 0x00F8},
        {"aelig", 0x00E6},
        {"oelig", 0x0153},
        {"scaron", 0x0161},
        {"yuml", 0x00FF},
        {"alpha", 0x03B1},
        {"beta", 0x03B2},
        {"gamma", 0x03B3},
        {"delta", 0x03B4},
        {"epsilon", 0x03B5},
        {"lambda", 0x03BB},
        {"mu", 0x03BC},
        {"pi", 0x03C0},
        {"sigma", 0x03C3},
        {"tau", 0x03C4},
        {"phi", 0x03C6},
        {"omega", 0x03C9},
        {"Delta", 0x0394},
        {"Lambda", 0x039B},
        {"Pi", 0x03A0},
        {"Sigma", 0x03A3},
        {"Phi", 0x03A6},
        {"Omega", 0x03A9},
        {"le", 0x2264},
        {"ge", 0x2265},
        {"ne", 0x2260},
        {"approx", 0x2248},
        {"infin", 0x221E},
        {"radic", 0x221A},
        {"sum", 0x2211},
        {"prod", 0x220F},
        {"int", 0x222B},
        {"part", 0x2202},
        {"nabla", 0x2207},
        {"isin", 0x2208},
        {"notin", 0x2209},
        {"cap", 0x2229},
        {"cup", 0x222A},
        {"sub", 0x2282},
        {"sup", 0x2283},
        {"sube", 0x2286},
        {"supe", 0x2287},
        {"oplus", 0x2295},
        {"otimes", 0x2297},
        {"perp", 0x22A5},
        {"sdot", 0x22C5},
        {"check", 0x2713},
        {"cross", 0x2717},
        {"starf", 0x2605},
        {"star", 0x2606},
        {"hearts", 0x2665},
        {"spades", 0x2660},
        {"clubs", 0x2663},
        {"diams", 0x2666},
        {"loz", 0x25CA},
        {"sol", 0x002F},
        {"bsol", 0x005C},
        {"colon", 0x003A},
        {"semi", 0x003B},
        {"comma", 0x002C},
        {"period", 0x002E},
        {"quest", 0x003F},
        {"excl", 0x0021},
        {"commat", 0x0040},
        {"num", 0x0023},
        {"dollar", 0x0024},
        {"percnt", 0x0025},
        {"ast", 0x002A},
        {"plus", 0x002B},
        {"equals", 0x003D},
        {"lpar", 0x0028},
        {"rpar", 0x0029},
        {"lsqb", 0x005B},
        {"rsqb", 0x005D},
        {"lcub", 0x007B},
        {"rcub", 0x007D},
        {"vert", 0x007C},
        {"Hat", 0x005E},
        {"lowbar", 0x005F},
        {"grave", 0x0060},
        {"tilde", 0x02DC},
    };
    static NSDictionary *entities;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *dict =
            [NSMutableDictionary dictionaryWithCapacity:
                sizeof(table) / sizeof(table[0])];
        for (NSUInteger i = 0;
             i < sizeof(table) / sizeof(table[0]); i++) {
            unichar c = table[i].cp;
            dict[@(table[i].name)] = c
                ? [NSString stringWithCharacters:&c length:1]
                : @"";
        }
        entities = [dict copy];
    });
    return entities;
}

static NSString *LCDecodeNumericEntity(NSString *body) {
    BOOL hex = body.length > 1 &&
        ([body characterAtIndex:1] == 'x' ||
         [body characterAtIndex:1] == 'X');
    NSUInteger start = hex ? 2 : 1;
    if (start >= body.length) {
        return nil;
    }
    unsigned long long value = 0;
    for (NSUInteger i = start; i < body.length; i++) {
        unichar c = [body characterAtIndex:i];
        NSUInteger digit;
        if (c >= '0' && c <= '9') {
            digit = c - '0';
        } else if (hex && c >= 'a' && c <= 'f') {
            digit = c - 'a' + 10;
        } else if (hex && c >= 'A' && c <= 'F') {
            digit = c - 'A' + 10;
        } else {
            return nil;
        }
        value = value * (hex ? 16 : 10) + digit;
        if (value > 0x10FFFF) {
            value = 0x110000;
        }
    }
    static const unichar c1[32] = {
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026,
        0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039,
        0x0152, 0x008D, 0x017D, 0x008F, 0x0090, 0x2018,
        0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D,
        0x017E, 0x0178,
    };
    if (value >= 0x80 && value <= 0x9F) {
        value = c1[value - 0x80];
    }
    if (value == 0 || value > 0x10FFFF ||
        (value >= 0xD800 && value <= 0xDFFF)) {
        return @"\uFFFD";
    }
    if (value <= 0xFFFF) {
        unichar c = (unichar)value;
        return [NSString stringWithCharacters:&c length:1];
    }
    unsigned long long v = value - 0x10000;
    unichar pair[2] = {
        (unichar)(0xD800 + (v >> 10)),
        (unichar)(0xDC00 + (v & 0x3FF)),
    };
    return [NSString stringWithCharacters:pair length:2];
}

/// Decode one md4c entity token ("&amp;", "&#150;").
/// Unknown named entities stay literal, as before.
static NSString *LCDecodeEntityToken(NSString *token) {
    if (token.length < 3 || ![token hasPrefix:@"&"] ||
        ![token hasSuffix:@";"]) {
        return token;
    }
    NSString *body = [token substringWithRange:
        NSMakeRange(1, token.length - 2)];
    if ([body hasPrefix:@"#"]) {
        return LCDecodeNumericEntity(body) ?: token;
    }
    return LCMarkdownNamedEntities()[body] ?: token;
}

/// One left-to-right pass over raw-HTML text, so
/// "&amp;lt;" becomes literal "&lt;", never "<".
static NSString *LCDecodeEntitiesInText(NSString *text) {
    if ([text rangeOfString:@"&"].location == NSNotFound) {
        return text;
    }
    NSMutableString *out =
        [NSMutableString stringWithCapacity:text.length];
    NSUInteger cursor = 0;
    while (cursor < text.length) {
        NSRange amp = [text rangeOfString:@"&" options:0
            range:NSMakeRange(cursor, text.length - cursor)];
        if (amp.location == NSNotFound) {
            break;
        }
        [out appendString:[text substringWithRange:
            NSMakeRange(cursor, amp.location - cursor)]];
        NSUInteger limit = MIN(text.length, amp.location + 34);
        NSRange semi = amp.location + 1 < limit
            ? [text rangeOfString:@";" options:0
                  range:NSMakeRange(amp.location + 1,
                                    limit - amp.location - 1)]
            : NSMakeRange(NSNotFound, 0);
        NSString *decoded = nil;
        if (semi.location != NSNotFound &&
            semi.location > amp.location + 1) {
            NSString *token = [text substringWithRange:
                NSMakeRange(amp.location,
                            semi.location - amp.location + 1)];
            NSString *body = [token substringWithRange:
                NSMakeRange(1, token.length - 2)];
            BOOL valid = body.length > 0;
            for (NSUInteger i = 0; valid && i < body.length; i++) {
                unichar c = [body characterAtIndex:i];
                valid = (c >= 'a' && c <= 'z') ||
                    (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') ||
                    (c == '#' && i == 0);
            }
            if (valid) {
                NSString *value = LCDecodeEntityToken(token);
                if (![value isEqualToString:token]) {
                    decoded = value;
                }
            }
        }
        if (decoded) {
            [out appendString:decoded];
            cursor = semi.location + 1;
        } else {
            [out appendString:@"&"];
            cursor = amp.location + 1;
        }
    }
    [out appendString:[text substringFromIndex:cursor]];
    return out;
}

static NSString *LCCollapseWhitespace(NSString *text) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in [text
            componentsSeparatedByCharactersInSet:
                [NSCharacterSet
                    whitespaceAndNewlineCharacterSet]]) {
        if (part.length) {
            [parts addObject:part];
        }
    }
    return [parts componentsJoinedByString:@" "];
}

#pragma mark - Builder

@interface LCMarkdownBuilder : NSObject
@property (nonatomic, strong) NSMutableArray<LCUpdaterMarkdownBlock *> *blocks;
@property (nonatomic, strong) NSMutableArray<NSMutableDictionary *> *frames;
@property (nonatomic, strong) NSMutableArray<NSNumber *> *spanTraits;
@property (nonatomic, strong) NSMutableArray<NSString *> *htmlTraitTags;
@property (nonatomic, strong) NSMutableArray<NSString *> *suppressTags;
@property (nonatomic, strong) LCUpdaterMarkdownBlock *current;
@property (nonatomic, strong) NSMutableArray<LCUpdaterMarkdownRun *> *currentRuns;
@property (nonatomic, strong) NSMutableString *codeText;
@property (nonatomic, strong) NSMutableString *htmlText;
@property (nonatomic, strong) NSMutableArray<NSArray<LCUpdaterMarkdownRun *> *> *rowCells;
@property (nonatomic, strong) NSMutableArray<LCUpdaterMarkdownRun *> *cellRuns;
@property (nonatomic) BOOL pendingAfterBlank;
@property (nonatomic) BOOL continuationPending;
@property (nonatomic) LCUpdaterMarkdownBlockKind continuationKind;
@property (nonatomic) NSUInteger continuationHeadingLevel;
@property (nonatomic) NSUInteger continuationListDepth;
@property (nonatomic) NSUInteger continuationQuoteDepth;
@property (nonatomic) NSUInteger htmlListDepth;
@property (nonatomic) NSUInteger htmlPreDepth;
@property (nonatomic) BOOL htmlTableRowOpen;
@property (nonatomic) BOOL htmlTableCellStarted;
- (void)enterBlock:(MD_BLOCKTYPE)type detail:(void *)detail;
- (void)leaveBlock:(MD_BLOCKTYPE)type detail:(void *)detail;
- (void)enterSpan:(MD_SPANTYPE)type;
- (void)leaveSpan:(MD_SPANTYPE)type;
- (void)text:(MD_TEXTTYPE)type bytes:(const char *)bytes size:(MD_SIZE)size;
- (NSArray<LCUpdaterMarkdownBlock *> *)finish;
@end

@implementation LCMarkdownBuilder

- (instancetype)init {
    self = [super init];
    if (self) {
        _blocks = [NSMutableArray array];
        _frames = [NSMutableArray array];
        _spanTraits = [NSMutableArray array];
        _htmlTraitTags = [NSMutableArray array];
        _suppressTags = [NSMutableArray array];
    }
    return self;
}

- (NSUInteger)quoteDepth {
    NSUInteger depth = 0;
    for (NSDictionary *frame in self.frames) {
        NSInteger type = [frame[@"type"] integerValue];
        if (type == MD_BLOCK_QUOTE ||
            type == MD_BLOCK_ADMONITION) {
            depth++;
        }
    }
    return depth;
}

- (NSUInteger)listDepth {
    NSUInteger depth = 0;
    for (NSDictionary *frame in self.frames) {
        NSInteger type = [frame[@"type"] integerValue];
        if (type == MD_BLOCK_UL || type == MD_BLOCK_OL) {
            depth++;
        }
    }
    return depth;
}

- (NSMutableDictionary *)innermostFrameOfTypes:(NSArray<NSNumber *> *)types {
    for (NSMutableDictionary *frame in self.frames.reverseObjectEnumerator) {
        if ([types containsObject:frame[@"type"]]) {
            return frame;
        }
    }
    return nil;
}

- (LCUpdaterMarkdownTraits)currentTraits {
    LCUpdaterMarkdownTraits traits = 0;
    for (NSNumber *value in self.spanTraits) {
        traits |= value.unsignedIntegerValue;
    }
    for (NSString *tag in self.htmlTraitTags) {
        if ([tag isEqualToString:@"b"] ||
            [tag isEqualToString:@"strong"] ||
            [tag isEqualToString:@"summary"] ||
            [tag hasPrefix:@"h"]) {
            traits |= LCUpdaterMarkdownTraitBold;
        } else if ([tag isEqualToString:@"i"] ||
                   [tag isEqualToString:@"em"]) {
            traits |= LCUpdaterMarkdownTraitItalic;
        } else if ([tag isEqualToString:@"code"]) {
            traits |= LCUpdaterMarkdownTraitCode;
        } else if ([tag isEqualToString:@"a"]) {
            traits |= LCUpdaterMarkdownTraitLink;
        } else if ([tag isEqualToString:@"s"] ||
                   [tag isEqualToString:@"del"]) {
            traits |= LCUpdaterMarkdownTraitStrikethrough;
        }
    }
    return traits;
}

- (void)appendRunText:(NSString *)text
               traits:(LCUpdaterMarkdownTraits)traits
               toRuns:(NSMutableArray<LCUpdaterMarkdownRun *> *)runs {
    if (!text.length) {
        return;
    }
    LCUpdaterMarkdownRun *last = runs.lastObject;
    if (last && last.traits == traits) {
        last.text = [last.text stringByAppendingString:text];
    } else {
        [runs addObject:[[LCUpdaterMarkdownRun alloc]
            initWithText:text traits:traits]];
    }
}

- (void)beginCurrentKind:(LCUpdaterMarkdownBlockKind)kind
            headingLevel:(NSUInteger)headingLevel
           orderedNumber:(NSUInteger)orderedNumber
               listDepth:(NSUInteger)listDepth {
    [self finalizeCurrent];
    LCUpdaterMarkdownBlock *block =
        [[LCUpdaterMarkdownBlock alloc] init];
    block.kind = kind;
    block.headingLevel = headingLevel;
    block.quoteDepth = self.quoteDepth;
    block.listDepth = listDepth;
    block.orderedNumber = orderedNumber;
    block.afterBlank = self.pendingAfterBlank;
    self.pendingAfterBlank = NO;
    self.current = block;
    self.currentRuns = [NSMutableArray array];
    self.continuationPending = NO;
}

- (void)ensureCurrent {
    if (self.current) {
        return;
    }
    if (self.continuationPending) {
        // Same kind/metadata as the entry a break just ended;
        // stored on the builder by finalizeCurrent via frames
        // is overkill — continuation metadata rides in
        // _continuation* ivars set there.
        [self beginCurrentKind:self.continuationKind
                  headingLevel:self.continuationHeadingLevel
                 orderedNumber:0
                     listDepth:self.continuationListDepth];
        self.current.quoteDepth = self.continuationQuoteDepth;
        self.current.afterBlank = NO;
        return;
    }
    NSMutableDictionary *item = [self innermostFrameOfTypes:
        @[@(MD_BLOCK_LI)]];
    if (item && ![item[@"started"] boolValue]) {
        item[@"started"] = @YES;
        [self beginCurrentKind:LCUpdaterMarkdownBlockListItem
                  headingLevel:0
                 orderedNumber:[item[@"number"] unsignedIntegerValue]
                     listDepth:[item[@"depth"] unsignedIntegerValue]];
    } else if (item) {
        [self beginCurrentKind:LCUpdaterMarkdownBlockParagraph
                  headingLevel:0
                 orderedNumber:0
                     listDepth:[item[@"depth"] unsignedIntegerValue]];
    } else {
        [self beginCurrentKind:LCUpdaterMarkdownBlockParagraph
                  headingLevel:0
                 orderedNumber:0
                     listDepth:self.listDepth];
    }
}

- (void)appendText:(NSString *)text
            traits:(LCUpdaterMarkdownTraits)traits {
    if (!text.length || self.suppressTags.count) {
        return;
    }
    if (self.cellRuns) {
        [self appendRunText:text traits:traits toRuns:self.cellRuns];
        return;
    }
    [self ensureCurrent];
    [self appendRunText:text traits:traits toRuns:self.currentRuns];
}

- (NSArray<LCUpdaterMarkdownRun *> *)trimmedRuns:
        (NSArray<LCUpdaterMarkdownRun *> *)runs {
    NSMutableArray<LCUpdaterMarkdownRun *> *out =
        [NSMutableArray array];
    for (LCUpdaterMarkdownRun *run in runs) {
        [self appendRunText:run.text traits:run.traits toRuns:out];
    }
    NSCharacterSet *space =
        [NSCharacterSet whitespaceAndNewlineCharacterSet];
    while (out.count) {
        LCUpdaterMarkdownRun *first = out.firstObject;
        NSString *trimmed = [first.text
            stringByTrimmingCharactersInSet:space];
        // Only leading trim on the first run; internal runs
        // keep their spacing.
        NSUInteger lead = 0;
        while (lead < first.text.length &&
               [space characterIsMember:
                   [first.text characterAtIndex:lead]]) {
            lead++;
        }
        if (lead == first.text.length) {
            [out removeObjectAtIndex:0];
            continue;
        }
        if (lead) {
            first.text = [first.text substringFromIndex:lead];
        }
        (void)trimmed;
        break;
    }
    while (out.count) {
        LCUpdaterMarkdownRun *last = out.lastObject;
        NSUInteger end = last.text.length;
        while (end > 0 &&
               [space characterIsMember:
                   [last.text characterAtIndex:end - 1]]) {
            end--;
        }
        if (end == 0) {
            [out removeLastObject];
            continue;
        }
        if (end < last.text.length) {
            last.text = [last.text substringToIndex:end];
        }
        break;
    }
    return out;
}

- (void)finalizeCurrent {
    if (!self.current) {
        return;
    }
    LCUpdaterMarkdownBlock *block = self.current;
    NSArray<LCUpdaterMarkdownRun *> *runs =
        block.kind == LCUpdaterMarkdownBlockCode
            ? self.currentRuns
            : [self trimmedRuns:self.currentRuns];
    self.current = nil;
    self.currentRuns = nil;
    if (!runs.count &&
        block.kind != LCUpdaterMarkdownBlockCode) {
        self.pendingAfterBlank = YES;
        return;
    }
    block.runs = runs;
    [self.blocks addObject:block];
}

- (void)breakCurrent {
    if (self.cellRuns) {
        [self appendRunText:@" "
                     traits:self.currentTraits
                     toRuns:self.cellRuns];
        return;
    }
    if (!self.current) {
        return;
    }
    self.continuationKind = self.current.kind;
    self.continuationHeadingLevel = self.current.headingLevel;
    self.continuationListDepth = self.current.listDepth;
    self.continuationQuoteDepth = self.current.quoteDepth;
    [self finalizeCurrent];
    self.continuationPending = YES;
}

- (void)appendBlockKind:(LCUpdaterMarkdownBlockKind)kind
           headingLevel:(NSUInteger)headingLevel
                   runs:(NSArray<LCUpdaterMarkdownRun *> *)runs {
    [self finalizeCurrent];
    LCUpdaterMarkdownBlock *block =
        [[LCUpdaterMarkdownBlock alloc] init];
    block.kind = kind;
    block.headingLevel = headingLevel;
    block.quoteDepth = self.quoteDepth;
    block.afterBlank = self.pendingAfterBlank;
    self.pendingAfterBlank = NO;
    block.runs = runs;
    [self.blocks addObject:block];
}

#pragma mark HTML reduction

- (NSString *)htmlAttribute:(NSString *)name
                     inTag:(NSString *)tag {
    // tag is the full "<...>" text. Bounded scan for
    // name= with quoted or unquoted value; a preceding
    // '-' (data-alt) does not count.
    NSString *lower = tag.lowercaseString;
    NSUInteger cursor = 0;
    while (cursor < lower.length) {
        NSRange found = [lower rangeOfString:name options:0
            range:NSMakeRange(cursor, lower.length - cursor)];
        if (found.location == NSNotFound) {
            return nil;
        }
        NSUInteger before = found.location;
        unichar prev = before ? [lower characterAtIndex:before - 1] : ' ';
        NSUInteger i = NSMaxRange(found);
        while (i < tag.length &&
               ([tag characterAtIndex:i] == ' ' ||
                [tag characterAtIndex:i] == '\t')) {
            i++;
        }
        if ((prev == ' ' || prev == '\t' || prev == '/' ||
             prev == '\n') &&
            i < tag.length && [tag characterAtIndex:i] == '=') {
            i++;
            while (i < tag.length &&
                   ([tag characterAtIndex:i] == ' ' ||
                    [tag characterAtIndex:i] == '\t')) {
                i++;
            }
            if (i >= tag.length) {
                return @"";
            }
            unichar quote = [tag characterAtIndex:i];
            if (quote == '"' || quote == '\'') {
                NSUInteger start = i + 1;
                NSUInteger end = start;
                while (end < tag.length &&
                       [tag characterAtIndex:end] != quote) {
                    end++;
                }
                return [tag substringWithRange:
                    NSMakeRange(start, end - start)];
            }
            NSUInteger start = i;
            while (i < tag.length) {
                unichar c = [tag characterAtIndex:i];
                if (c == ' ' || c == '\t' || c == '>' ||
                    c == '\n') {
                    break;
                }
                i++;
            }
            NSString *value = [tag substringWithRange:
                NSMakeRange(start, i - start)];
            if ([value hasSuffix:@"/>"]) {
                value = [value substringToIndex:value.length - 2];
            } else if ([value hasSuffix:@"/"]) {
                value = [value substringToIndex:value.length - 1];
            }
            return value;
        }
        cursor = NSMaxRange(found);
    }
    return nil;
}

- (void)appendHTMLText:(NSString *)text isBlock:(BOOL)isBlock {
    if (!text.length || self.suppressTags.count) {
        return;
    }
    NSString *decoded = LCDecodeEntitiesInText(text);
    if (self.htmlPreDepth) {
        NSArray<NSString *> *lines =
            [decoded componentsSeparatedByString:@"\n"];
        for (NSUInteger i = 0; i < lines.count; i++) {
            if (i) {
                [self breakCurrent];
            }
            [self appendText:lines[i]
                      traits:self.currentTraits];
        }
        return;
    }
    if (isBlock) {
        decoded = [decoded stringByReplacingOccurrencesOfString:@"\n"
                                                     withString:@" "];
    }
    // Whitespace-only text between block tags is layout.
    if (isBlock && !self.current &&
        ![decoded stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].length) {
        return;
    }
    [self appendText:decoded traits:self.currentTraits];
}

- (void)processHTML:(NSString *)html isBlock:(BOOL)isBlock {
    static NSSet<NSString *> *knownTags;
    static NSSet<NSString *> *boundaryTags;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        knownTags = [NSSet setWithArray:@[
            @"h1", @"h2", @"h3", @"h4", @"h5", @"h6",
            @"b", @"strong", @"i", @"em", @"code", @"a",
            @"div", @"p", @"span", @"section", @"article",
            @"header", @"footer", @"main", @"nav",
            @"ul", @"ol", @"li", @"table", @"thead",
            @"tbody", @"tr", @"td", @"th", @"details",
            @"summary", @"blockquote", @"pre", @"sub",
            @"sup", @"small", @"font", @"center",
            @"picture", @"source", @"kbd", @"mark", @"u",
            @"s", @"del", @"ins", @"hr", @"br", @"img",
            @"script", @"style", @"svg",
        ]];
        boundaryTags = [NSSet setWithArray:@[
            @"p", @"div", @"section", @"article",
            @"header", @"footer", @"main", @"nav",
            @"blockquote", @"details", @"table",
            @"thead", @"tbody", @"ul", @"ol",
        ]];
    });
    NSUInteger cursor = 0;
    while (cursor < html.length) {
        NSRange lt = [html rangeOfString:@"<" options:0
            range:NSMakeRange(cursor, html.length - cursor)];
        if (lt.location == NSNotFound) {
            [self appendHTMLText:[html substringFromIndex:cursor]
                         isBlock:isBlock];
            break;
        }
        if (lt.location > cursor) {
            [self appendHTMLText:[html substringWithRange:
                NSMakeRange(cursor, lt.location - cursor)]
                         isBlock:isBlock];
        }
        // Comment: drop through --> (or end).
        if ([html rangeOfString:@"<!--" options:0
                range:NSMakeRange(lt.location,
                    MIN((NSUInteger)4, html.length - lt.location))]
                .location == lt.location) {
            NSRange end = [html rangeOfString:@"-->" options:0
                range:NSMakeRange(lt.location + 4,
                    html.length - lt.location - 4)];
            cursor = end.location == NSNotFound
                ? html.length : NSMaxRange(end);
            continue;
        }
        NSRange gt = [html rangeOfString:@">" options:0
            range:NSMakeRange(lt.location,
                              html.length - lt.location)];
        if (gt.location == NSNotFound) {
            [self appendHTMLText:[html substringFromIndex:lt.location]
                         isBlock:isBlock];
            break;
        }
        NSString *tagText = [html substringWithRange:
            NSMakeRange(lt.location,
                        NSMaxRange(gt) - lt.location)];
        cursor = NSMaxRange(gt);
        NSString *inner = [tagText substringWithRange:
            NSMakeRange(1, tagText.length - 2)];
        inner = [inner stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
        BOOL closing = [inner hasPrefix:@"/"];
        if (closing) {
            inner = [[inner substringFromIndex:1]
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
        }
        BOOL selfClosing = [inner hasSuffix:@"/"];
        NSUInteger nameEnd = 0;
        while (nameEnd < inner.length) {
            unichar c = [inner characterAtIndex:nameEnd];
            BOOL ok = (c >= 'a' && c <= 'z') ||
                (c >= 'A' && c <= 'Z') ||
                (c >= '0' && c <= '9');
            if (!ok) {
                break;
            }
            nameEnd++;
        }
        if (!nameEnd) {
            // "< b", "<3": literal text, as before.
            [self appendHTMLText:tagText isBlock:isBlock];
            continue;
        }
        NSString *name = [[inner substringToIndex:nameEnd]
            lowercaseString];
        if (self.suppressTags.count) {
            if (closing &&
                [name isEqualToString:self.suppressTags.lastObject]) {
                [self.suppressTags removeLastObject];
            } else if (!closing && !selfClosing &&
                       ([name isEqualToString:@"script"] ||
                        [name isEqualToString:@"style"] ||
                        [name isEqualToString:@"svg"])) {
                [self.suppressTags addObject:name];
            }
            continue;
        }
        if (![knownTags containsObject:name]) {
            // Unknown/custom tags stay verbatim by design.
            [self appendHTMLText:tagText isBlock:isBlock];
            continue;
        }
        if ([name isEqualToString:@"script"] ||
            [name isEqualToString:@"style"] ||
            [name isEqualToString:@"svg"]) {
            if (!closing && !selfClosing) {
                [self.suppressTags addObject:name];
            }
            continue;
        }
        if ([name isEqualToString:@"img"]) {
            if (!closing) {
                NSString *alt = [self htmlAttribute:@"alt"
                                              inTag:tagText];
                alt = LCCollapseWhitespace(
                    LCDecodeEntitiesInText(alt ?: @""));
                if (alt.length) {
                    [self appendText:alt
                              traits:self.currentTraits];
                }
            }
            continue;
        }
        if ([name isEqualToString:@"br"]) {
            [self appendText:@" " traits:self.currentTraits];
            continue;
        }
        if ([name isEqualToString:@"hr"]) {
            [self finalizeCurrent];
            self.pendingAfterBlank = YES;
            continue;
        }
        if ([name hasPrefix:@"h"] && name.length == 2 &&
            [name characterAtIndex:1] >= '1' &&
            [name characterAtIndex:1] <= '6') {
            NSUInteger level = [name characterAtIndex:1] - '0';
            if (isBlock) {
                if (!closing) {
                    [self beginCurrentKind:
                        LCUpdaterMarkdownBlockHeading
                        headingLevel:level
                        orderedNumber:0
                        listDepth:0];
                } else {
                    [self finalizeCurrent];
                }
            } else if (!closing && !selfClosing) {
                [self.htmlTraitTags addObject:name];
            } else if (closing) {
                [self.htmlTraitTags removeObject:name];
            }
            continue;
        }
        if ([name isEqualToString:@"li"]) {
            if (isBlock) {
                if (!closing) {
                    [self beginCurrentKind:
                        LCUpdaterMarkdownBlockListItem
                        headingLevel:0
                        orderedNumber:0
                        listDepth:MAX((NSUInteger)1,
                                      self.htmlListDepth)];
                } else {
                    [self finalizeCurrent];
                }
            } else if (!closing) {
                [self appendText:@"\u2022 "
                          traits:self.currentTraits];
            }
            continue;
        }
        if ([name isEqualToString:@"ul"] ||
            [name isEqualToString:@"ol"]) {
            if (isBlock) {
                [self finalizeCurrent];
                if (!closing && !selfClosing) {
                    self.htmlListDepth++;
                } else if (closing && self.htmlListDepth) {
                    self.htmlListDepth--;
                }
            }
            continue;
        }
        if ([name isEqualToString:@"tr"]) {
            if (isBlock) {
                [self finalizeCurrent];
                self.htmlTableRowOpen = !closing;
                self.htmlTableCellStarted = NO;
                if (!closing) {
                    [self beginCurrentKind:
                        LCUpdaterMarkdownBlockTableRow
                        headingLevel:0
                        orderedNumber:0
                        listDepth:0];
                }
            }
            continue;
        }
        if ([name isEqualToString:@"td"] ||
            [name isEqualToString:@"th"]) {
            if (isBlock && !closing) {
                if (!self.htmlTableRowOpen) {
                    [self beginCurrentKind:
                        LCUpdaterMarkdownBlockTableRow
                        headingLevel:0
                        orderedNumber:0
                        listDepth:0];
                    self.htmlTableRowOpen = YES;
                    self.htmlTableCellStarted = NO;
                }
                if (self.htmlTableCellStarted) {
                    [self appendText:@" \u00B7 "
                              traits:self.currentTraits];
                }
                self.htmlTableCellStarted = YES;
            }
            continue;
        }
        if ([name isEqualToString:@"pre"]) {
            if (!closing && !selfClosing) {
                self.htmlPreDepth++;
            } else if (closing && self.htmlPreDepth) {
                self.htmlPreDepth--;
            }
            continue;
        }
        if ([boundaryTags containsObject:name]) {
            if (isBlock) {
                [self finalizeCurrent];
            } else if (closing) {
                [self appendText:@" "
                          traits:self.currentTraits];
            }
            continue;
        }
        // Inline formatting tags.
        if (!closing && !selfClosing) {
            [self.htmlTraitTags addObject:name];
        } else if (closing) {
            // Remove the innermost matching open tag.
            for (NSInteger i = (NSInteger)self.htmlTraitTags.count - 1;
                 i >= 0; i--) {
                if ([self.htmlTraitTags[i] isEqualToString:name]) {
                    [self.htmlTraitTags removeObjectAtIndex:(NSUInteger)i];
                    break;
                }
            }
        }
    }
}

#pragma mark md4c callbacks (builder side)

- (void)enterBlock:(MD_BLOCKTYPE)type detail:(void *)detail {
    switch (type) {
        case MD_BLOCK_DOC:
            return;
        case MD_BLOCK_BLANK:
            [self finalizeCurrent];
            self.pendingAfterBlank = YES;
            return;
        case MD_BLOCK_HR:
            [self finalizeCurrent];
            self.pendingAfterBlank = YES;
            return;
        case MD_BLOCK_ADMONITION: {
            [self finalizeCurrent];
            MD_BLOCK_ADMONITION_DETAIL *admonition = detail;
            NSString *kind = [[NSString alloc]
                initWithBytes:admonition->type.text
                       length:admonition->type.size
                     encoding:NSUTF8StringEncoding].lowercaseString;
            NSDictionary *icons = @{
                @"note": @"\u2139\uFE0F", @"tip": @"\U0001F4A1",
                @"important": @"\u2757", @"warning": @"\u26A0\uFE0F",
                @"caution": @"\u26A0\uFE0F",
            };
            NSString *title = [NSString stringWithFormat:@"%@ %@",
                icons[kind] ?: @"\u26A0\uFE0F",
                kind.capitalizedString ?: @""];
            NSMutableArray *runs = [NSMutableArray array];
            [self appendRunText:title traits:0 toRuns:runs];
            [self appendBlockKind:LCUpdaterMarkdownBlockHeading
                     headingLevel:2 runs:runs];
            [self.frames addObject:[@{
                @"type": @(type),
            } mutableCopy]];
            return;
        }
        case MD_BLOCK_UL:
        case MD_BLOCK_OL: {
            [self finalizeCurrent];
            NSMutableDictionary *frame = [@{
                @"type": @(type),
                @"next": @1,
            } mutableCopy];
            if (type == MD_BLOCK_OL && detail) {
                frame[@"next"] =
                    @(((MD_BLOCK_OL_DETAIL *)detail)->start);
            }
            [self.frames addObject:frame];
            return;
        }
        case MD_BLOCK_LI: {
            [self finalizeCurrent];
            NSMutableDictionary *list = [self innermostFrameOfTypes:
                @[@(MD_BLOCK_UL), @(MD_BLOCK_OL)]];
            NSUInteger number = 0;
            if (list &&
                [list[@"type"] integerValue] == MD_BLOCK_OL) {
                number = [list[@"next"] unsignedIntegerValue];
                list[@"next"] = @(number + 1);
            }
            [self.frames addObject:[@{
                @"type": @(type),
                @"number": @(number),
                @"depth": @(MAX((NSUInteger)1, self.listDepth)),
                @"started": @NO,
            } mutableCopy]];
            return;
        }
        case MD_BLOCK_H: {
            NSUInteger level = detail
                ? ((MD_BLOCK_H_DETAIL *)detail)->level : 1;
            [self beginCurrentKind:LCUpdaterMarkdownBlockHeading
                      headingLevel:MIN(MAX(level, (NSUInteger)1),
                                       (NSUInteger)6)
                     orderedNumber:0
                         listDepth:0];
            [self.frames addObject:[@{@"type": @(type)} mutableCopy]];
            return;
        }
        case MD_BLOCK_P: {
            NSMutableDictionary *item = [self innermostFrameOfTypes:
                @[@(MD_BLOCK_LI)]];
            if (item && ![item[@"started"] boolValue]) {
                item[@"started"] = @YES;
                [self beginCurrentKind:LCUpdaterMarkdownBlockListItem
                          headingLevel:0
                         orderedNumber:[item[@"number"]
                             unsignedIntegerValue]
                             listDepth:[item[@"depth"]
                                 unsignedIntegerValue]];
            } else {
                [self beginCurrentKind:LCUpdaterMarkdownBlockParagraph
                          headingLevel:0
                         orderedNumber:0
                             listDepth:item
                                 ? [item[@"depth"]
                                       unsignedIntegerValue]
                                 : self.listDepth];
            }
            [self.frames addObject:[@{@"type": @(type)} mutableCopy]];
            return;
        }
        case MD_BLOCK_CODE:
            [self finalizeCurrent];
            self.codeText = [NSMutableString string];
            [self.frames addObject:[@{@"type": @(type)} mutableCopy]];
            return;
        case MD_BLOCK_HTML:
            [self finalizeCurrent];
            self.htmlText = [NSMutableString string];
            [self.frames addObject:[@{@"type": @(type)} mutableCopy]];
            return;
        case MD_BLOCK_TABLE:
            [self finalizeCurrent];
            [self.frames addObject:[@{@"type": @(type)} mutableCopy]];
            return;
        case MD_BLOCK_TR:
            self.rowCells = [NSMutableArray array];
            [self.frames addObject:[@{@"type": @(type)} mutableCopy]];
            return;
        case MD_BLOCK_TH:
        case MD_BLOCK_TD:
            self.cellRuns = [NSMutableArray array];
            [self.frames addObject:[@{@"type": @(type)} mutableCopy]];
            return;
        default:
            [self.frames addObject:[@{@"type": @(type)} mutableCopy]];
            return;
    }
}

- (void)popFrame:(MD_BLOCKTYPE)type {
    for (NSInteger i = (NSInteger)self.frames.count - 1; i >= 0; i--) {
        if ([self.frames[i][@"type"] integerValue] == type) {
            [self.frames removeObjectAtIndex:(NSUInteger)i];
            return;
        }
    }
}

- (void)leaveBlock:(MD_BLOCKTYPE)type detail:(void *)detail {
    (void)detail;
    switch (type) {
        case MD_BLOCK_DOC:
        case MD_BLOCK_BLANK:
        case MD_BLOCK_HR:
            return;
        case MD_BLOCK_H:
        case MD_BLOCK_P:
            [self finalizeCurrent];
            self.continuationPending = NO;
            [self popFrame:type];
            return;
        case MD_BLOCK_CODE: {
            NSString *code = self.codeText ?: @"";
            self.codeText = nil;
            [self popFrame:type];
            NSMutableArray<NSString *> *lines = [[code
                componentsSeparatedByString:@"\n"] mutableCopy];
            if (lines.count && !lines.lastObject.length) {
                [lines removeLastObject];
            }
            for (NSString *line in lines) {
                NSMutableArray *runs = [NSMutableArray array];
                [self appendRunText:line
                             traits:LCUpdaterMarkdownTraitCode
                             toRuns:runs];
                LCUpdaterMarkdownBlock *block =
                    [[LCUpdaterMarkdownBlock alloc] init];
                block.kind = LCUpdaterMarkdownBlockCode;
                block.quoteDepth = self.quoteDepth;
                block.listDepth = self.listDepth;
                block.afterBlank = self.pendingAfterBlank;
                self.pendingAfterBlank = NO;
                block.runs = runs;
                [self.blocks addObject:block];
            }
            return;
        }
        case MD_BLOCK_HTML: {
            NSString *html = self.htmlText ?: @"";
            self.htmlText = nil;
            [self popFrame:type];
            [self processHTML:html isBlock:YES];
            [self finalizeCurrent];
            self.continuationPending = NO;
            return;
        }
        case MD_BLOCK_TH:
        case MD_BLOCK_TD:
            if (self.cellRuns) {
                [self.rowCells addObject:
                    [self trimmedRuns:self.cellRuns]];
                self.cellRuns = nil;
            }
            [self popFrame:type];
            return;
        case MD_BLOCK_TR: {
            NSMutableArray *runs = [NSMutableArray array];
            BOOL first = YES;
            for (NSArray<LCUpdaterMarkdownRun *> *cell
                     in self.rowCells) {
                if (!first) {
                    [self appendRunText:@" \u00B7 "
                                 traits:0 toRuns:runs];
                }
                first = NO;
                for (LCUpdaterMarkdownRun *run in cell) {
                    [self appendRunText:run.text
                                 traits:run.traits
                                 toRuns:runs];
                }
            }
            self.rowCells = nil;
            [self popFrame:type];
            if (runs.count) {
                [self appendBlockKind:LCUpdaterMarkdownBlockTableRow
                         headingLevel:0 runs:runs];
            }
            return;
        }
        case MD_BLOCK_LI:
            [self finalizeCurrent];
            self.continuationPending = NO;
            [self popFrame:type];
            return;
        default:
            [self finalizeCurrent];
            self.continuationPending = NO;
            [self popFrame:type];
            return;
    }
}

- (void)enterSpan:(MD_SPANTYPE)type {
    LCUpdaterMarkdownTraits traits = 0;
    switch (type) {
        case MD_SPAN_EM: traits = LCUpdaterMarkdownTraitItalic; break;
        case MD_SPAN_STRONG: traits = LCUpdaterMarkdownTraitBold; break;
        case MD_SPAN_CODE: traits = LCUpdaterMarkdownTraitCode; break;
        case MD_SPAN_A: traits = LCUpdaterMarkdownTraitLink; break;
        case MD_SPAN_DEL:
            traits = LCUpdaterMarkdownTraitStrikethrough; break;
        default: traits = 0; break;
    }
    [self.spanTraits addObject:@(traits)];
}

- (void)leaveSpan:(MD_SPANTYPE)type {
    (void)type;
    if (self.spanTraits.count) {
        [self.spanTraits removeLastObject];
    }
}

- (void)text:(MD_TEXTTYPE)type
       bytes:(const char *)bytes
        size:(MD_SIZE)size {
    if (type == MD_TEXT_BR || type == MD_TEXT_SOFTBR) {
        [self breakCurrent];
        return;
    }
    if (type == MD_TEXT_NULLCHAR) {
        [self appendText:@"\uFFFD" traits:self.currentTraits];
        return;
    }
    NSString *text = [[NSString alloc] initWithBytes:bytes
                                              length:size
                                            encoding:NSUTF8StringEncoding];
    if (!text) {
        // Invalid UTF-8 from untrusted notes: lossy decode
        // rather than dropping the whole render.
        NSData *data = [NSData dataWithBytes:bytes length:size];
        text = [[NSString alloc] initWithData:data
                                     encoding:NSISOLatin1StringEncoding]
            ?: @"";
    }
    switch (type) {
        case MD_TEXT_ENTITY:
            [self appendText:LCDecodeEntityToken(text)
                      traits:self.currentTraits];
            return;
        case MD_TEXT_CODE:
            if (self.codeText) {
                [self.codeText appendString:text];
            } else {
                [self appendText:text
                          traits:self.currentTraits |
                              LCUpdaterMarkdownTraitCode];
            }
            return;
        case MD_TEXT_HTML:
            if (self.htmlText) {
                [self.htmlText appendString:text];
            } else {
                [self processHTML:text isBlock:NO];
            }
            return;
        default:
            [self appendText:text traits:self.currentTraits];
            return;
    }
}

- (NSArray<LCUpdaterMarkdownBlock *> *)finish {
    [self finalizeCurrent];
    // Same-line GitHub alert fallback: "> [!CAUTION] rest"
    // is not an md4c admonition, but the old renderer
    // turned it into an alert heading. Preserve that.
    NSDictionary *icons = @{
        @"NOTE": @"\u2139\uFE0F", @"TIP": @"\U0001F4A1",
        @"IMPORTANT": @"\u2757", @"WARNING": @"\u26A0\uFE0F",
        @"CAUTION": @"\u26A0\uFE0F",
    };
    for (LCUpdaterMarkdownBlock *block in self.blocks) {
        if (block.kind != LCUpdaterMarkdownBlockParagraph ||
            !block.quoteDepth) {
            continue;
        }
        NSString *plain = block.plainText;
        if (![plain hasPrefix:@"[!"]) {
            continue;
        }
        NSRange close = [plain rangeOfString:@"]"];
        if (close.location == NSNotFound || close.location > 12) {
            continue;
        }
        NSString *kind = [[plain substringWithRange:
            NSMakeRange(2, close.location - 2)] uppercaseString];
        if (!icons[kind]) {
            continue;
        }
        NSString *rest = [[plain substringFromIndex:
            NSMaxRange(close)]
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
        NSString *title = [NSString stringWithFormat:@"%@ %@%@",
            icons[kind], kind.capitalizedString,
            rest.length
                ? [@" \u2014 " stringByAppendingString:rest]
                : @""];
        NSMutableArray *runs = [NSMutableArray array];
        [self appendRunText:title traits:0 toRuns:runs];
        block.kind = LCUpdaterMarkdownBlockHeading;
        block.headingLevel = 2;
        block.quoteDepth = 0;
        block.runs = runs;
    }
    return self.blocks.count ? [self.blocks copy] : nil;
}

@end

static int LCEnterBlock(MD_BLOCKTYPE type, void *detail,
                        void *userdata) {
    [(__bridge LCMarkdownBuilder *)userdata enterBlock:type
                                                detail:detail];
    return 0;
}
static int LCLeaveBlock(MD_BLOCKTYPE type, void *detail,
                        void *userdata) {
    [(__bridge LCMarkdownBuilder *)userdata leaveBlock:type
                                                detail:detail];
    return 0;
}
static int LCEnterSpan(MD_SPANTYPE type, void *detail,
                       void *userdata) {
    (void)detail;
    [(__bridge LCMarkdownBuilder *)userdata enterSpan:type];
    return 0;
}
static int LCLeaveSpan(MD_SPANTYPE type, void *detail,
                       void *userdata) {
    (void)detail;
    [(__bridge LCMarkdownBuilder *)userdata leaveSpan:type];
    return 0;
}
static int LCText(MD_TEXTTYPE type, const MD_CHAR *text,
                  MD_SIZE size, void *userdata) {
    [(__bridge LCMarkdownBuilder *)userdata text:type
                                           bytes:text
                                            size:size];
    return 0;
}

NSArray<LCUpdaterMarkdownBlock *> *LCUpdaterMarkdownParse(
        NSString *notes) {
    notes = LCUpdaterMarkdownNormalizeNewlines(notes);
    if (!notes.length ||
        notes.length > LCUpdaterMarkdownMaxParseLength) {
        return nil;
    }
    NSString *trimmed = [notes stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) {
        return nil;
    }
    NSData *data = [notes dataUsingEncoding:NSUTF8StringEncoding];
    if (!data.length) {
        return nil;
    }
    LCMarkdownBuilder *builder = [[LCMarkdownBuilder alloc] init];
    MD_PARSER parser = {0};
    // GitHub dialect minus task lists/footnotes (the old
    // renderer showed "[x]"/"[^1]" literally), plus blank
    // lines for heading spacing, minus indented code (the
    // old renderer showed indented prose as prose).
    parser.flags = MD_FLAG_TABLES | MD_FLAG_STRIKETHROUGH |
        MD_FLAG_PERMISSIVEAUTOLINKS | MD_FLAG_ADMONITIONS |
        MD_FLAG_PRESERVEBLANKLINES |
        MD_FLAG_NOINDENTEDCODEBLOCKS;
    parser.enter_block = LCEnterBlock;
    parser.leave_block = LCLeaveBlock;
    parser.enter_span = LCEnterSpan;
    parser.leave_span = LCLeaveSpan;
    parser.text = LCText;
    int result = md_parse(data.bytes, (MD_SIZE)data.length,
                          &parser, (__bridge void *)builder);
    if (result != 0) {
        return nil;
    }
    return [builder finish];
}
