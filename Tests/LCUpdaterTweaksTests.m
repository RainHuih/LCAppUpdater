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

static NSString *ReadSource(NSString *name) {
    for (NSString *prefix in @[@"Sources/", @"../Sources/",
                               @"../../Sources/"]) {
        NSString *path = [prefix stringByAppendingString:name];
        NSString *text = [NSString stringWithContentsOfFile:path
                                                   encoding:NSUTF8StringEncoding
                                                      error:nil];
        if (text.length) {
            return text;
        }
    }
    return @"";
}

static BOOL Contains(NSString *text, NSString *needle) {
    return [text rangeOfString:needle].location != NSNotFound;
}

static NSUInteger Count(NSString *text, NSString *needle) {
    NSUInteger count = 0;
    NSRange range = NSMakeRange(0, text.length);
    while (range.length) {
        NSRange found = [text rangeOfString:needle options:0
                                      range:range];
        if (found.location == NSNotFound) {
            break;
        }
        count++;
        range = NSMakeRange(found.location + found.length,
                            text.length - found.location -
                                found.length);
    }
    return count;
}

/// YES when `first` occurs before `second` in `text`.
static BOOL Ordered(NSString *text, NSString *first,
                    NSString *second) {
    NSRange a = [text rangeOfString:first];
    NSRange b = [text rangeOfString:second];
    return a.location != NSNotFound && b.location != NSNotFound &&
        a.location < b.location;
}

/// Substring from `start` to the next `end` (method-body slice).
static NSString *Slice(NSString *text, NSString *start,
                       NSString *end) {
    NSRange a = [text rangeOfString:start];
    if (a.location == NSNotFound) { return @""; }
    NSRange rest = NSMakeRange(a.location, text.length - a.location);
    NSRange b = [text rangeOfString:end options:0 range:rest];
    if (b.location == NSNotFound) { return @""; }
    return [text substringWithRange:
        NSMakeRange(a.location, b.location - a.location)];
}

int main(void) {
    @autoreleasepool {
        NSString *tweaks = ReadSource(@"LCUpdaterTweaks.m");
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
        CHECK(Contains(host, @"@\".local\"") &&
              Contains(host, @"@\"localhost\"") &&
              Contains(host, @"@\".home.arpa\""),
              "localhost/mDNS/home.arpa names are local");
        // Unreserved suffixes and single-label hosts can
        // resolve off-LAN via public DNS/search domains:
        // plain HTTP to them is public, not local.
        CHECK(!Contains(host, @"@\".home\"") &&
              !Contains(host, @"@\".corp\"") &&
              !Contains(host, @"@\".lan\"") &&
              !Contains(host, @"@\".intranet\"") &&
              !Contains(host, @"@\".private\"") &&
              !Contains(host, @"![host containsString"),
              "single-label/.home/.corp/.lan/.intranet/.private not local");
        CHECK(Contains(host, @"parts.count != 4") &&
              Contains(host, @"hasPrefix:@\"0\"") &&
              Contains(host, @"hasPrefix:@\"0x\""),
              "inet_aton spellings are never local");
        CHECK(Contains(tweaks,
                  @"Public tweak sources must use HTTPS. "
                  @"Plain HTTP is only allowed for local "
                  @"network addresses.") &&
              Contains(localization,
                  @"公网插件源必须使用 HTTPS"),
              "public-http refusal is localized");

        // --- Every entry refuses public http ------------------
        // saveSource: never persisted, guard before the
        // registry write; LAN http is logged as local-network
        // cleartext (editor confirmation is the consent step).
        NSString *save = Slice(tweaks,
            @"- (void)saveSource:(LCUpdaterTweakSource *)source\n"
            @"    forRelativePath:(NSString *)relativePath\n"
            @"    fillMissingSHA:(BOOL)fillMissingSHA {",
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
            @"// Installer for the dylibs extracted from one .deb.");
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
            @"/// YES when any symlink inside a bundle");
        CHECK(Ordered(import, @"LCTweakURLIsPublicHTTP(url)",
                      @"downloadDataFromURL"),
              "importFromURL refuses public http before download");
        CHECK(Contains(import, @"LCTweakLogLocalHTTP"),
              "importFromURL logs local-network http");
        CHECK(Count(tweaks, @"LCTweakSourceIsPublicHTTP(") >= 7,
              "replace/prepareDeb/installDebPlan/save/prepare/"
              "install all guard the source");

        // --- Single-tweak .deb update: matched dylib only -----
        CHECK(Contains(tweaks,
                  @"static NSString *LCTweakMatchedDebDylibPath(") &&
              Contains(tweaks,
                  @"extracted.count == 1 ? extracted.firstObject"),
              "matched dylib = name match or sole member");
        CHECK(Count(tweaks, @"extractedDylibPaths = @[match];") == 3 &&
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

        if (failures) {
            fprintf(stderr, "%d Tweaks test(s) failed\n", failures);
            return 1;
        }
        printf("All Tweaks tests passed\n");
        return 0;
    }
}
