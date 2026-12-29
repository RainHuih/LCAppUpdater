// LCAppUpdater — source-contract tests for Tweaks cleartext and
// single-tweak .deb update policy.
//
// LCUpdaterTweaks.m imports UIKit (via Core/Model) and cannot
// link into the Foundation-only host tests, so the invariants
// that live only there are pinned as source contracts, like
// LCUpdaterAppDownloadsTests: each check names the invariant
// and fails if the guard/order it depends on is removed.

#import <Foundation/Foundation.h>
#include <stdio.h>

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s\n", name); \
        failures++; \
    } else { \
        printf("PASS: %s\n", name); \
    } \
} while (0)


/// E-M1: source contracts read normalized code, not raw
/// text. Comments are stripped (a needle quoted in a
/// comment cannot fake a guard) and whitespace runs
/// collapse to one space (re-indenting or re-wrapping a
/// guard does not break its anchor, and a negative anchor
/// still matches the forbidden shape at any indent).
/// Route-E r2 M5: string/char literal contents are
/// replaced by @"<str>" / '<chr>' placeholders, so needle
/// text quoted inside a log string cannot fake a guard,
/// and #if 0 branches are dropped before scanning. The
/// few needles that genuinely assert a literal's content
/// (a defaults key, a host suffix) opt in explicitly via
/// ReadSourceLiteral + ContainsLiteral, where adjacent
/// @"a" @"b" literals merge as before.

/// Drop provably-dead preprocessor branches (#if 0 and its
/// #elif/#else complement logic) before normalizing, so a
/// guard quoted inside #if 0 cannot fake an anchor
/// (route-E r2 M5). Unknown conditions keep every branch:
/// the reader cannot evaluate them, and hiding live code
/// would break real anchors.
static NSString *StripDeadCode(NSString *src) {
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    // Frame: parentActive, knownTaken, active (packed bits).
    NSMutableArray<NSNumber *> *stack = [NSMutableArray array];
    BOOL active = YES;
    for (NSString *line in
         [src componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceCharacterSet]];
        BOOL isIf = [trimmed hasPrefix:@"#if "] ||
            [trimmed hasPrefix:@"#ifdef "] ||
            [trimmed hasPrefix:@"#ifndef "] ||
            [trimmed isEqualToString:@"#if"];
        BOOL isElif = [trimmed hasPrefix:@"#elif "];
        BOOL isElse = [trimmed hasPrefix:@"#else"];
        BOOL isEndif = [trimmed hasPrefix:@"#endif"];
        if (!isIf && !isElif && !isElse && !isEndif) {
            if (active) { [kept addObject:line]; }
            continue;
        }
        NSString *expr = @"";
        NSRange space = [trimmed rangeOfString:@" "];
        if (space.location != NSNotFound) {
            expr = [[trimmed substringFromIndex:space.location + 1]
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
        }
        BOOL knownFalse = [expr isEqualToString:@"0"] ||
            [expr isEqualToString:@"(0)"] ||
            [expr isEqualToString:@"false"];
        BOOL knownTrue = [expr isEqualToString:@"1"] ||
            [expr isEqualToString:@"(1)"] ||
            [expr isEqualToString:@"true"];
        if (isIf) {
            BOOL parent = active;
            BOOL branch = parent && !knownFalse;
            NSInteger frame = (parent ? 4 : 0) |
                ((parent && knownTrue) ? 2 : 0) |
                (branch ? 1 : 0);
            [stack addObject:@(frame)];
            active = branch;
        } else if (isElif || isElse) {
            if (!stack.count) { continue; }
            NSInteger frame = stack.lastObject.integerValue;
            BOOL parent = (frame & 4) != 0;
            BOOL knownTaken = (frame & 2) != 0;
            BOOL branch = parent && !knownTaken &&
                (isElse || !knownFalse);
            if (branch && (isElse || knownTrue)) {
                knownTaken = YES;
            }
            frame = (parent ? 4 : 0) |
                (knownTaken ? 2 : 0) | (branch ? 1 : 0);
            stack[stack.count - 1] = @(frame);
            active = branch;
        } else { // #endif
            if (!stack.count) { continue; }
            NSInteger frame = stack.lastObject.integerValue;
            [stack removeLastObject];
            active = (frame & 4) != 0;
        }
    }
    return [kept componentsJoinedByString:@"\n"];
}

static NSString *NormalizedCodeMode(NSString *src,
                                    BOOL keepLiterals) {
    src = StripDeadCode(src);
    NSMutableString *out = [NSMutableString string];
    NSUInteger n = src.length;
    NSUInteger i = 0;
    BOOL pendingSpace = NO;
    BOOL lastWasAtString = NO;
    while (i < n) {
        unichar c = [src characterAtIndex:i];
        unichar next = i + 1 < n ? [src characterAtIndex:i + 1] : 0;
        if (c == '/' && next == '/') {
            while (i < n && [src characterAtIndex:i] != '\n') { i++; }
            pendingSpace = YES;
            continue;
        }
        if (c == '/' && next == '*') {
            i += 2;
            while (i + 1 < n &&
                   !([src characterAtIndex:i] == '*' &&
                     [src characterAtIndex:i + 1] == '/')) { i++; }
            i = i + 1 < n ? i + 2 : n;
            pendingSpace = YES;
            continue;
        }
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r' ||
            c == '\f' || c == '\v') {
            pendingSpace = YES;
            i++;
            continue;
        }
        BOOL atString = c == '@' && next == '"';
        if (atString || c == '"') {
            NSUInteger start = i + (atString ? 2 : 1);
            NSUInteger j = start;
            while (j < n) {
                unichar d = [src characterAtIndex:j];
                if (d == '\\') { j += 2; continue; }
                if (d == '"') { break; }
                j++;
            }
            NSString *body = keepLiterals
                ? [src substringWithRange:
                      NSMakeRange(start, j - start)]
                : @"<str>";
            if (!keepLiterals && atString && lastWasAtString) {
                // Adjacent literals are one placeholder.
            } else if (atString && lastWasAtString && out.length &&
                [out characterAtIndex:out.length - 1] == '"') {
                // Adjacent literal: splice into the previous
                // one instead of emitting @"a" @"b".
                [out deleteCharactersInRange:
                    NSMakeRange(out.length - 1, 1)];
                [out appendString:body];
                [out appendString:@"\""];
            } else {
                if (pendingSpace && out.length) {
                    [out appendString:@" "];
                }
                [out appendString:atString ? @"@\"" : @"\""];
                [out appendString:body];
                [out appendString:@"\""];
            }
            pendingSpace = NO;
            lastWasAtString = atString;
            i = j + 1;
            continue;
        }
        if (c == '\'') {
            NSUInteger j = i + 1;
            while (j < n) {
                unichar d = [src characterAtIndex:j];
                if (d == '\\') { j += 2; continue; }
                if (d == '\'') { break; }
                j++;
            }
            if (pendingSpace && out.length) {
                [out appendString:@" "];
            }
            [out appendString:keepLiterals
                ? [src substringWithRange:
                      NSMakeRange(i, j + 1 - i)]
                : @"'<chr>'"];
            pendingSpace = NO;
            lastWasAtString = NO;
            i = j + 1;
            continue;
        }
        if (pendingSpace && out.length) {
            [out appendString:@" "];
        }
        [out appendFormat:@"%C", c];
        pendingSpace = NO;
        lastWasAtString = NO;
        i++;
    }
    return out;
}

static NSString *NormalizedCode(NSString *src) {
    return NormalizedCodeMode(src, NO);
}

/// Explicit opt-in for needles asserting literal content.
static NSString *NormalizedCodeLiteral(NSString *src) {
    return NormalizedCodeMode(src, YES);
}

/// Needles get the same whitespace treatment as the code
/// they search (literal contents in needles use single
/// spaces, as in the sources).
static NSString *NormalizedNeedleMode(NSString *needle,
                                      BOOL keepLiterals) {
    if (!keepLiterals) {
        // Placeholder mode: a needle quoting @"https" must
        // match the @"<str>" placeholder in normalized code.
        return NormalizedCodeMode(needle, NO);
    }
    NSArray<NSString *> *parts = [needle
        componentsSeparatedByCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    for (NSString *part in parts) {
        if (part.length) { [kept addObject:part]; }
    }
    return [kept componentsJoinedByString:@" "];
}

static NSString *NormalizedNeedle(NSString *needle) {
    return NormalizedNeedleMode(needle, NO);
}

static NSString *ReadSource(NSString *name) {
    for (NSString *prefix in @[@"Sources/", @"../Sources/",
                               @"../../Sources/"]) {
        NSString *path = [prefix stringByAppendingString:name];
        NSString *text = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
        if (text.length) {
            return NormalizedCode(text);
        }
    }
    return @"";
}

/// Same file, literal contents kept. Only for needles
/// explicitly marked ContainsLiteral (route-E r2 M5).
static NSString *ReadSourceLiteral(NSString *name) {
    for (NSString *prefix in @[@"Sources/", @"../Sources/",
                               @"../../Sources/"]) {
        NSString *path = [prefix stringByAppendingString:name];
        NSString *text = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
        if (text.length) {
            return NormalizedCodeLiteral(text);
        }
    }
    return @"";
}

static BOOL Contains(NSString *text, NSString *needle) {
    return [text rangeOfString:NormalizedNeedle(needle)]
               .location != NSNotFound;
}

/// Contains for ReadSourceLiteral text: the needle asserts
/// a string literal's content. Every use is a deliberate
/// opt-in; plain Contains needles cannot be faked by a log
/// string (route-E r2 M5).
static BOOL ContainsLiteral(NSString *text, NSString *needle) {
    return [text rangeOfString:NormalizedNeedleMode(needle, YES)]
               .location != NSNotFound;
}

/// Ordered/Slice for ReadSourceLiteral text (explicit
/// literal-content opt-in, same rule as ContainsLiteral).
static BOOL __attribute__((unused)) OrderedLiteral(NSString *text, NSString *first,
                           NSString *second) {
    NSRange a = [text rangeOfString:NormalizedNeedleMode(first, YES)];
    NSRange b = [text rangeOfString:NormalizedNeedleMode(second, YES)];
    return a.location != NSNotFound && b.location != NSNotFound &&
        a.location < b.location;
}

static NSString * __attribute__((unused)) SliceLiteral(NSString *text, NSString *start,
                              NSString *end) {
    NSRange a = [text rangeOfString:NormalizedNeedleMode(start, YES)];
    if (a.location == NSNotFound) { return @""; }
    NSRange rest = NSMakeRange(a.location, text.length - a.location);
    NSRange b = [text rangeOfString:NormalizedNeedleMode(end, YES)
                                options:0 range:rest];
    if (b.location == NSNotFound) { return @""; }
    return [text substringWithRange:
        NSMakeRange(a.location, b.location - a.location)];
}

/// YES when `first` occurs before `second` in `text`.
static BOOL Ordered(NSString *text, NSString *first,
                    NSString *second) {
    NSRange a = [text rangeOfString:NormalizedNeedle(first)];
    NSRange b = [text rangeOfString:NormalizedNeedle(second)];
    return a.location != NSNotFound && b.location != NSNotFound &&
        a.location < b.location;
}

/// Substring from `start` to the next `end` (method-body slice).
static NSString *Slice(NSString *text, NSString *start,
                       NSString *end) {
    NSRange a = [text rangeOfString:NormalizedNeedle(start)];
    if (a.location == NSNotFound) { return @""; }
    NSRange rest = NSMakeRange(a.location, text.length - a.location);
    NSRange b = [text rangeOfString:NormalizedNeedle(end)
                                options:0 range:rest];
    if (b.location == NSNotFound) { return @""; }
    return [text substringWithRange:
        NSMakeRange(a.location, b.location - a.location)];
}

int main(void) {
    @autoreleasepool {
        // E-M1: the anchor reader itself — comments cannot
        // fake a needle, whitespace shape does not matter,
        // adjacent literals merge.
        CHECK(!Contains(NormalizedCode(
                  @"// cached.host != host\nint x;"),
                  @"cached.host != host"),
              "E-M1 comment cannot fake an anchor");
        CHECK(Contains(NormalizedCode(@"a  ==\n    b {"),
                       @"a == b {"),
              "E-M1 whitespace shape is normalized");
        CHECK(Contains(NormalizedCodeLiteral(
                  @"x = @\"foo \" @\"bar\";"),
                  @"foo bar"),
              "E-M1 adjacent literals merge (literal mode)");
        CHECK(!Contains(NormalizedCode(
                  @"log(@\"cached.host != host\");"),
                  @"cached.host != host"),
              "M5 log string cannot fake an anchor");
        CHECK(Contains(NormalizedCode(
                  @"log(@\"anything\");"),
                  @"log(@\"<str>\")"),
              "M5 literal placeholder keeps call shape");
        CHECK(!Contains(NormalizedCode(
                  @"#if 0\ncached.host != host\n#endif\nint x;"),
                  @"cached.host != host"),
              "M5 #if 0 cannot fake an anchor");
        CHECK(Contains(NormalizedCode(
                  @"#if 0\nint a;\n#else\ncached.host != host\n#endif"),
                  @"cached.host != host"),
              "M5 #else of #if 0 stays live");

        NSString *tweaks = ReadSource(@"LCUpdaterTweaks.m");
        // Literal-content opt-ins (route-E r2 M5).
        NSString *tweaksLiteral =
            ReadSourceLiteral(@"LCUpdaterTweaks.m");
        NSString *localizationLiteral =
            ReadSourceLiteral(@"LCUpdaterLocalization.m");
        NSString *localization =
            ReadSource(@"LCUpdaterLocalization.m");
        CHECK(tweaks.length > 0, "Tweaks source readable");
        CHECK(localization.length > 0,
              "Localization source readable");

        // --- Cleartext classification -------------------------
        // Local = private/loopback/link-local/CGNAT IPv4,
        // ::1/ULA/link-local IPv6 (incl. v4-mapped), localhost
        // and intranet names. Everything else over http is
        // public and refused; inet_aton spellings that could
        // encode a public address are never local.
        NSString *host = Slice(tweaks,
            @"static BOOL LCTweakIPv4BytesAreLocal",
            @"static BOOL LCTweakURLIsPublicHTTP");
        NSString *hostLiteral = SliceLiteral(tweaksLiteral,
            @"static BOOL LCTweakIPv4BytesAreLocal",
            @"static BOOL LCTweakURLIsPublicHTTP");
        CHECK(Contains(host, @"b[0] == 192 && b[1] == 168") &&
              Contains(host, @"b[0] == 10 || b[0] == 127") &&
              Contains(host, @"169 && b[1] == 254") &&
              Contains(host, @"100 && (b[1] & 0xC0) == 0x40") &&
              Contains(host, @"172 && (b[1] & 0xF0) == 0x10"),
              "private/loopback/link-local/CGNAT IPv4 is local");
        CHECK(Contains(host, @"inet_pton(AF_INET6") &&
              Contains(host, @"mappedPrefix") &&
              Contains(host, @"0xFE) == 0xFC"),
              "IPv6 loopback/ULA/link-local/mapped judged");
        CHECK(ContainsLiteral(hostLiteral, @"@\".local\"") &&
              ContainsLiteral(hostLiteral, @"@\"localhost\"") &&
              ContainsLiteral(hostLiteral, @"@\".home.arpa\""),
              "localhost/mDNS/home.arpa names are local");
        // Unreserved suffixes and single-label hosts can
        // resolve off-LAN via public DNS/search domains:
        // plain HTTP to them is public, not local.
        CHECK(!ContainsLiteral(hostLiteral, @"@\".home\"") &&
              !ContainsLiteral(hostLiteral, @"@\".corp\"") &&
              !ContainsLiteral(hostLiteral, @"@\".lan\"") &&
              !ContainsLiteral(hostLiteral, @"@\".intranet\"") &&
              !ContainsLiteral(hostLiteral, @"@\".private\"") &&
              !Contains(host, @"![host containsString"),
              "single-label/.home/.corp/.lan/.intranet/.private not local");
        CHECK(Contains(host, @"parts.count != 4") &&
              ContainsLiteral(hostLiteral, @"hasPrefix:@\"0\"") &&
              ContainsLiteral(hostLiteral, @"hasPrefix:@\"0x\""),
              "inet_aton spellings are never local");
        CHECK(ContainsLiteral(tweaksLiteral,
                  @"Public tweak sources must use HTTPS. "
                  @"Plain HTTP is only allowed for local "
                  @"network addresses.") &&
              ContainsLiteral(localizationLiteral,
                  @"LCUpdaterChineseStringsBlob"),
              "public-http refusal is localized");

        // --- Every entry refuses public http ------------------
        // saveSource: never persisted, guard before the
        // registry write; LAN http is logged as local-network
        // cleartext (editor confirmation is the consent step).
        NSString *save = Slice(tweaks,
            @"- (BOOL)saveSource:(LCUpdaterTweakSource *)source "
            @"forRelativePath:(NSString *)relativePath "
            @"fillMissingSHA:(BOOL)fillMissingSHA "
            @"requireExistingFile:(BOOL)requireExistingFile "
            @"allowSecondaryInstance:(BOOL)allowSecondaryInstance {",
            @"- (void)removeSourceForRelativePath");
        CHECK(Ordered(save, @"LCTweakSourceIsPublicHTTP(source)",
                      @"registry[relativePath] ="),
              "saveSource refuses public http before persisting");
        CHECK(Contains(save, @"LCTweakLogLocalHTTP"),
              "saveSource logs local-network http");

        // check: guard before the HEAD/download leg.
        NSString *check = Slice(tweaks,
            @"if ([source.kind isEqualToString:@\"direct\"] || "
            @"[source.kind isEqualToString:@\"deb\"]) {",
            @"- (void)checkAllUpdatesForItems");
        CHECK(Ordered(check, @"LCTweakURLIsPublicHTTP(url)",
                      @"checkDirectOrDebByHead"),
              "check refuses public http before HEAD/download");
        CHECK(Contains(check, @"LCTweakLogLocalHTTP"),
              "check logs local-network http");

        // autoMatch (the save flow's SHA download).
        NSString *match = Slice(tweaks,
            @"- (void)autoMatchSHAForItem",
            @"- (void)prepareUpdateForItem");
        CHECK(Ordered(match, @"LCTweakURLIsPublicHTTP(url)",
                      @"downloadDataFromURL"),
              "autoMatch refuses public http before download");

        // prepare/install: a result cached against a public
        // http binding must not install without a fresh check.
        NSString *prepare = Slice(tweaks,
            @"- (void)prepareUpdateForItem",
            @"- (void)installUpdateForItem:(LCUpdaterTweakItem *)item\n"
            @"                  updateInfo:(LCUpdaterTweakUpdateInfo *)info\n"
            @"                  completion:");
        CHECK(Contains(prepare, @"LCTweakSourceIsPublicHTTP(source)"),
              "prepareUpdate refuses public http source");
        NSString *install = Slice(tweaks,
            @"            operationClaimed:(BOOL)operationClaimed\n"
            @"                  completion:(void (^)(BOOL, NSString *, BOOL))completion {",
            @"- (void)installExtractedDylibs:(NSArray<NSString *> *)paths");
        CHECK(Ordered(install,
                      @"LCTweakSourceIsPublicHTTP(source)",
                      @"installExtractedDylibs:@[match]"),
              "installUpdate refuses public http source");

        // import: URL import guard before its download; the
        // known-source binding paths (replace/prepare/install
        // plan) refuse a public http source too.
        NSString *import = Slice(tweaks,
            @"           targetItem:(nullable LCUpdaterTweakItem *)targetItem\n"
            @"      replaceExisting:(BOOL)replaceExisting",
            @"static BOOL LCTweakBundleHasEscapingSymlink(NSString *bundlePath) {");
        CHECK(Ordered(import, @"LCTweakURLIsPublicHTTP(url)",
                      @"downloadDataFromURL"),
              "importFromURL refuses public http before download");
        CHECK(Contains(import, @"LCTweakLogLocalHTTP"),
              "importFromURL logs local-network http");
        // Every entry that can persist/install from a bound
        // source guards it in its own body (save/prepare/
        // install above; replace/prepareDeb/preflight here).
        // Per-method slices, not a call count: a comment or a
        // new unrelated caller cannot stand in for a removed
        // guard, and adding a caller does not break the test.
        NSString *replaceGuard = Slice(tweaks,
            @"- (void)replaceDylibData:(NSData *)data "
            @"targetItem:(LCUpdaterTweakItem *)targetItem",
            @"- (void)replaceDylibData:(NSData *)data "
            @"fileName:(NSString *)fileName");
        CHECK(Contains(replaceGuard,
                  @"LCTweakSourceIsPublicHTTP(source)"),
              "replace refuses public http source");
        NSString *prepareDeb = Slice(tweaks,
            @"- (void)prepareDebData:(NSData *)data",
            @"- (void)installDebPlan:(LCUpdaterDebImportPlan *)plan");
        CHECK(Contains(prepareDeb,
                  @"LCTweakSourceIsPublicHTTP(source)"),
              "prepareDeb refuses public http source");
        NSString *preflight = Slice(tweaks,
            @"- (void)installDebPlanPreflight:(LCUpdaterDebImportPlan *)plan",
            @"- (void)installDebPlan:(LCUpdaterDebImportPlan *)plan "
            @"index:(NSUInteger)index");
        CHECK(Contains(preflight,
                  @"LCTweakSourceIsPublicHTTP(plan.source)"),
              "installDebPlan preflight refuses public http source");

        // --- Single-tweak .deb update: matched dylib only -----
        CHECK(Contains(tweaks,
                  @"static NSString *LCTweakMatchedDebDylibPath(") &&
              Contains(tweaks,
                  @"extracted.count == 1 ? extracted.firstObject"),
              "matched dylib = name match or sole member");
        CHECK(Contains(check,
                  @"result.extractedDylibPaths = @[match];") &&
              Contains(prepare,
                  @"info.extractedDylibPaths = @[match];") &&
              Contains(Slice(prepare, @"BOOL githubDebAsset",
                             @"matchesCurrentSourceForRelativePath"),
                  @"info.extractedDylibPaths = @[match];") &&
              !Contains(tweaks, @"extractedDylibPaths = extracted;"),
              "check/prepare keep only the matched dylib");
        CHECK(Contains(install,
                  @"LCTweakMatchedDebDylibPath(\n"
                  @"            extracted, item.displayName)") &&
              Contains(install, @"installExtractedDylibs:@[match]") &&
              !Contains(install, @"installExtractedDylibs:extracted"),
              "installUpdate installs only the matched dylib");
        NSString *installer = Slice(tweaks,
            @"- (void)installExtractedDylibs:",
            @"- (void)installExtractedEntriesWithJournal:");
        CHECK(Contains(installer,
                  @"targetRelativePath.length && paths.count != 1"),
              "targeted installer refuses a multi-dylib set");
        // New .deb imports still install every member.
        CHECK(Contains(tweaks, @"plan.extractedPaths = extracted;"),
              "new .deb import keeps every member");

        // --- Journal rollback parent recreation -----------
        CHECK(Contains(tweaks,
                  @"LCTweakEnsureParentDirectory(root, parent)") &&
              Contains(tweaks, @"mkdir(cumulative.fileSystemRepresentation"),
              "journal rollback recreates deleted parent chain");
        // --- Badge generation + check-failure cache -------
        NSString *badge = Slice(tweaks,
            @"- (NSUInteger)availableTweakUpdateCount {",
            @"- (NSArray<NSString *> *)availableTweakUpdateIdentifiers {");
        CHECK(Contains(badge, @"NSUInteger generation = _badgeCacheGeneration;") &&
              Contains(badge, @"if (_badgeCacheGeneration == generation)"),
              "badge count caches only same-generation result");
        NSString *checkDone = Slice(tweaks,
            @"preserveCachedResultOnFailure:(BOOL)preserve\n"
            @"                completion:(void (^)(LCUpdaterTweakUpdateInfo *, NSError *))completion {",
            @"    if (!item || item.isFolder) {");
        CHECK(!Contains(checkDone,
                  @"discardCachedUpdateResultsForRelativePath:item.relativePath"),
              "failed check preserves cached update result");

        // --- Batch 5: tweak state ---------------------------
        // E-M1: replace/deb record carries bound flags onto the
        // fresh updated source before saving it.
        NSString *replace = Slice(tweaks,
            @"- (void)recordReplaceAtRelativePath:",
            @"- (void)recordPluginSelfUpdateToVersion:");
        CHECK(Ordered(replace, @"updated.followed = bound.followed;",
                      @"[self saveSource:updated"),
              "E-M1 replace record keeps followed/ignored");
        // E-m5: install record re-reads the bound source under
        // the lock and records onto it (flags/HEAD current),
        // never saving the pre-download snapshot whole.
        NSString *record = Slice(tweaks,
            @"- (void)recordInstalledSource:",
            @"- (void)recordReplaceAtRelativePath:(NSString *)relativePath");
        CHECK(Contains(record, @"[[self sharedStateLock] lock];") &&
              Contains(record, @"[current hasSameIdentityAsSource:source]") &&
              Contains(record, @"record = current;") &&
              Contains(record, @"source.followed = current.followed;"),
              "E-m5 install record preserves current flags");
        // E-M2: deb twins deduped at prepare, surfaced on the
        // plan for the duplicate card, refused at install.
        CHECK(Contains(tweaks, @"LCTweakDebMembersDeduped(extracted,") &&
              Contains(tweaks, @"plan.duplicateMemberNames =") &&
              Contains(tweaks,
                       @"self.duplicateMemberNames.count > 0") &&
              Contains(installer, @"if (duplicateMembers.count) {") &&
              Contains(preflight, @"if (duplicateMembers.count) {"),
              "E-M2 deb twins deduped, prompted, install-guarded");
        CHECK(Contains(tweaks, @"LCTweakDebMemberRootKey") &&
              Contains(tweaks, @"digits.integerValue < 2"),
              "E-M2 root key strips extractor -2 suffix only");
        // E-m3: backup migration failure cancels toggle/rename/
        // move-to-folder (file move rolled back, error surfaced
        // once per entry point), backups move before the
        // registry migration.
        NSString *toggle = Slice(tweaks,
            @"- (BOOL)setItem:(LCUpdaterTweakItem *)item",
            @"- (nullable LCUpdaterTweakItem *)renameItem:");
        NSString *toggleLiteral = SliceLiteral(tweaksLiteral,
            @"- (BOOL)setItem:(LCUpdaterTweakItem *)item",
            @"- (nullable LCUpdaterTweakItem *)renameItem:");
        CHECK(toggle.length > 0 &&
              ContainsLiteral(toggleLiteral,
                  @"backups could not be moved, so the change "
                  @"was cancelled") &&
              ContainsLiteral(toggleLiteral, @"Backup migration failed for"),
              "E-m3 backup migration failure surfaces in toggle");
        NSString *rename = Slice(tweaks,
            @"- (nullable LCUpdaterTweakItem *)renameItem:",
            @"- (nullable LCUpdaterTweakItem *)moveItem:");
        NSString *renameLiteral = SliceLiteral(tweaksLiteral,
            @"- (nullable LCUpdaterTweakItem *)renameItem:",
            @"- (nullable LCUpdaterTweakItem *)moveItem:");
        CHECK(Ordered(rename, @"LCUpdaterMoveTweakBackups",
                      @"migrateRegistryFromPrefix"),
              "E-m3 rename moves backups before registry");
        // Anchor on the internal definition's full signature:
        // the class-extension declaration of the
        // allowDisabledTwin variant (global-folder migration)
        // precedes rename/toggle, so a bare moveItem: anchor
        // slices from the declaration and sees the
        // migrateRegistry definition before any backup move.
        NSString *move = Slice(tweaks,
            @"- (nullable LCUpdaterTweakItem *)moveItem:"
            @"(LCUpdaterTweakItem *)item\n"
            @"                                 toFolder:"
            @"(NSString *)folder\n"
            @"                       allowDisabledTwin:"
            @"(BOOL)allowDisabledTwin",
            @"- (void)signFileURLs:(NSArray<NSURL *> *)urls");
        NSString *moveLiteral = SliceLiteral(tweaksLiteral,
            @"- (nullable LCUpdaterTweakItem *)moveItem:"
            @"(LCUpdaterTweakItem *)item\n"
            @"                                 toFolder:"
            @"(NSString *)folder\n"
            @"                       allowDisabledTwin:"
            @"(BOOL)allowDisabledTwin",
            @"- (void)signFileURLs:(NSArray<NSURL *> *)urls");
        CHECK(Ordered(move, @"LCUpdaterMoveTweakBackups",
                      @"migrateRegistryFromPrefix"),
              "E-m3 move moves backups before registry");
        CHECK(ContainsLiteral(renameLiteral,
                  @"backups could not be moved, so the change "
                  @"was cancelled") &&
              ContainsLiteral(renameLiteral, @"Backup migration failed for") &&
              ContainsLiteral(moveLiteral,
                  @"backups could not be moved, so the change "
                  @"was cancelled") &&
              ContainsLiteral(moveLiteral, @"Backup migration failed for"),
              "E-m3 backup migration failure surfaces in rename/move");
        // E-m4: sidecar capped reads, entries pruned to files
        // present and count-capped.
        CHECK(Contains(tweaks,
                  @"kLCTweakMaxBackupMetadataBytes = 256 * 1024") &&
              Contains(Slice(tweaks,
                  @"- (void)recordBackupMetadataForRelativePath:",
                  @"latestBackupMetadataForRelativePath:"),
                  @"kLCTweakMaxBackupMetadataBytes") &&
              Contains(Slice(tweaks,
                  @"latestBackupMetadataForRelativePath:",
                  @"- (NSString *)relativePathForDestination:"),
                  @"kLCTweakMaxBackupMetadataBytes") &&
              !Contains(tweaks,
                        @"dataWithContentsOfFile:sidecar") &&
              Contains(tweaks, @"while (all.count > 32)"),
              "E-m4 metadata sidecar capped and pruned");
        // E-m6: staging leaf truncated to fit NAME_MAX with
        // the .lcXXXXXX suffix; rename temp likewise.
        CHECK(Contains(tweaks,
                       @"LCTweakLeafTruncatedToBytes("
                       @"relativePath.lastPathComponent,") &&
              Contains(tweaks, @"255 - 9") &&
              Contains(tweaks, @"255 - 44"),
              "E-m6 staging/rename names fit NAME_MAX");

        // --- Route-D batch 5c UI contracts -------------------
        // Synthetic examples only; these pin layout/accessibility
        // invariants in UIKit files that cannot link here.
        NSString *uiTweaks = ReadSource(@"LCUpdaterUITweaks.m");
        NSString *uiSettings = ReadSource(@"LCUpdaterUISettings.m");
        NSString *uiSources = ReadSource(@"LCUpdaterUISources.m");
        NSString *uiStorage = ReadSource(@"LCUpdaterUIStorage.m");
        NSString *uiSync = ReadSource(@"LCUpdaterUISync.m");
        CHECK(uiTweaks.length > 0 && uiSettings.length > 0 &&
              uiSources.length > 0 && uiStorage.length > 0 &&
              uiSync.length > 0,
              "D5c UI sources readable");
        // M3: source editor content scrolls; focused field
        // is chased into the visible scroll area.
        CHECK(Contains(uiTweaks, @"_scrollView = [[UIScrollView alloc] init];") &&
              Contains(uiTweaks, @"scrollRectToVisible:") &&
              Contains(uiTweaks, @"UIControlEventEditingDidBegin"),
              "D-M3 editor scrolls with keyboard");
        // M4: both tweak header cards at the 20pt section inset.
        NSString *recommendedCard = Slice(uiTweaks,
            @"@implementation LCUpdaterRecommendedDetailViewController",
            @"@implementation LCUpdaterTweaksViewController");
        NSString *manageCard = Slice(uiTweaks,
            @"static UIView *LCMakeTweakSummaryHeader(",
            @"@implementation LCUpdaterTweakManageViewController");
        CHECK(Contains(recommendedCard,
                  @"constraintEqualToAnchor:wrap.leadingAnchor constant:20]") &&
              Contains(recommendedCard,
                  @"constraintEqualToAnchor:wrap.trailingAnchor constant:-20]") &&
              Contains(manageCard,
                  @"constraintEqualToAnchor:wrap.leadingAnchor constant:20]") &&
              Contains(manageCard,
                  @"constraintEqualToAnchor:wrap.trailingAnchor constant:-20]"),
              "D-M4 header cards align at 20pt");
        // M10: first-scan spinner placeholder, removed on publish.
        CHECK(Contains(uiTweaks, @"updateFirstLoadPlaceholder") &&
              Contains(uiTweaks, @"self.tableView.backgroundView = placeholder;"),
              "D-M10 first-scan placeholder");
        // M11: pickers scan folders off-main (batch 2-fix2).
        NSString *scan = Slice(uiTweaks,
            @"static void LCUpdaterScanFoldersWithCounts(",
            @"static void LCUpdaterPresentTweakMovePicker(");
        CHECK(Contains(scan, @"dispatch_get_global_queue") &&
              Contains(scan, @"scanFolderItems:"),
              "D-M11 picker scan off-main");
        // m10: five subpages take the 20pt section inset
        // (Choice/AboutTokens/Translation in Settings,
        // SourceDetail in Sources, Storage).
        CHECK(Contains(Slice(uiSettings,
                  @"@implementation LCUpdaterChoiceViewController",
                  @"@implementation LCUpdaterAboutTokensViewController"),
                  @"LCApplyCardSectionInset(self.tableView);") &&
              Contains(Slice(uiSettings,
                  @"@implementation LCUpdaterAboutTokensViewController",
                  @"@implementation LCUpdaterTranslationSettingsViewController"),
                  @"LCApplyCardSectionInset(self.tableView);") &&
              Contains(Slice(uiSettings,
                  @"@implementation LCUpdaterTranslationSettingsViewController",
                  @"@implementation LCUpdaterTokenViewController"),
                  @"LCApplyCardSectionInset(self.tableView);") &&
              Contains(Slice(uiSettings,
                  @"@implementation LCUpdaterTokenViewController",
                  @"@end"),
                  @"LCApplyCardSectionInset(self.tableView);") &&
              Contains(Slice(uiSources,
                  @"@implementation LCUpdaterSourcesViewController",
                  @"@implementation LCUpdaterSourceDetailViewController"),
                  @"LCApplyCardSectionInset(self.tableView);") &&
              Contains(Slice(uiSources,
                  @"@implementation LCUpdaterSourceDetailViewController",
                  @"@end"),
                  @"LCApplyCardSectionInset(self.tableView);") &&
              Contains(uiStorage, @"LCApplyCardSectionInset(self.tableView);"),
              "D-m10 subpages use 20pt section inset");
        // m11: Manage + Sources banner refresh on DT signature.
        CHECK(Contains(uiTweaks, @"LCTableHeaderNeedsRefresh(") &&
              Contains(uiSources, @"LCTableHeaderNeedsRefresh("),
              "D-m11 header refresh on Dynamic Type");
        // m12/m14: hidden Install frees the text trailing;
        // Copy row carries no disclosure chevron.
        CHECK(Contains(uiTweaks, @"_showsInstallAction\n        ? [text.trailingAnchor") &&
              !Contains(uiTweaks, @"cell.detailTextLabel.text = _repo;\n        cell.accessoryType =\n            UITableViewCellAccessoryDisclosureIndicator;"),
              "D-m12/m14 trailing gap and copy arrow");
        // m13: plus label, pill object names, editor field
        // labels, Storage aggregate labels.
        CHECK(Contains(uiTweaks, @"_menuItem.accessibilityLabel") &&
              Contains(uiTweaks, @"cell.actionButton.accessibilityLabel") &&
              Contains(uiTweaks, @"_repoField.accessibilityLabel") &&
              Contains(uiTweaks, @"_urlField.accessibilityLabel") &&
              Contains(Slice(uiStorage, @"grandTotalBytes",
                             @"cell.accessibilityValue"),
                  @"cell.accessibilityLabel = title.text;") &&
              Contains(Slice(uiStorage,
                             @"BOOL collapsed = [_collapsedGroups containsObject:@(group)];",
                             @"cell.accessibilityValue"),
                  @"cell.accessibilityLabel = title.text;") &&
              Contains(Slice(uiStorage, @"summary.protectedBytes",
                             @"return cell;"),
                  @"cell.accessibilityLabel = title.text;"),
              "D-m13 VoiceOver labels");
        // m15: Verify busy spinner; Sync sibling clears on reuse.
        CHECK(Contains(uiSettings, @"_verifyingGitHub) {\n                UIActivityIndicatorView *spinner") &&
              Contains(uiSync, @"cell.accessoryView = nil;"),
              "D-m15 verify spinner");
        // Batch1 m3 residual: diagnostics exact list includes
        // every stored UDID copy (device + pending).
        NSString *exact = Slice(uiStorage,
            @"NSArray<NSString *> *LCUpdaterDiagnosticsExactSecrets(void)",
            @"@implementation LCUpdaterLogViewController {");
        CHECK(Contains(exact, @"LCUpdaterDeviceUDIDAllStoredCopies()"),
              "B1-m3 diagnostics exact UDID copies");

        if (failures) {
            fprintf(stderr, "%d Tweaks test(s) failed\n", failures);
            return 1;
        }
        printf("All Tweaks tests passed\n");
        return 0;
    }
}
