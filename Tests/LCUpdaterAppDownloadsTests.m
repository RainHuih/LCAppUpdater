// LCAppUpdater — source-contract tests for AppDownloads.
//
// LCUpdaterAppDownloads.m / LCUpdaterAppDownloadsPrune.m import
// UIKit and cannot link into the Foundation-only host tests, so
// the semantic fixes that live only there are pinned as source
// contracts: each check names the invariant and fails if the
// guard/order it depends on is removed or reordered. Behavioral
// coverage of the pure policies stays in their own test files.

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
static BOOL Ordered(NSString *text, NSString *first, NSString *second) {
    NSRange a = [text rangeOfString:NormalizedNeedle(first)];
    NSRange b = [text rangeOfString:NormalizedNeedle(second)];
    return a.location != NSNotFound && b.location != NSNotFound &&
        a.location < b.location;
}

/// Substring from `start` to the next `end` (method-body slice,
/// so "no dispatch_sync in X" cannot be fooled by other methods).
static NSString *Slice(NSString *text, NSString *start, NSString *end) {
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

        NSString *downloads = ReadSource(@"LCUpdaterAppDownloads.m");
        NSString *prune = ReadSource(@"LCUpdaterAppDownloadsPrune.m");
        // Literal-content opt-ins (route-E r2 M5): only the
        // ContainsLiteral needles below read these.
        NSString *downloadsLiteral =
            ReadSourceLiteral(@"LCUpdaterAppDownloads.m");
        NSString *pruneLiteral =
            ReadSourceLiteral(@"LCUpdaterAppDownloadsPrune.m");
        CHECK(downloads.length > 0, "AppDownloads source readable");
        CHECK(prune.length > 0, "AppDownloadsPrune source readable");

        // Credential-URL multi resume trap: Paused/Failed attach
        // adopts the fresh request URL, and the redaction guard
        // keeps the multi partial instead of completing Failed
        // (which deletes partial + resume record).
        CHECK(Contains(downloads, @"existing.remoteURL = request.remoteURL"),
              "attach adopts fresh remoteURL");
        CHECK(ContainsLiteral(downloadsLiteral, @"partial kept"),
              "redaction guard keeps multi partial");
        CHECK(Ordered(downloads, @"download.multiPartialPath.length) {",
                      @"[self clearResumeDataForDownload:download]; "
                      @"download.resumeFileName = nil; "
                      @"[self completeDownload:download"),
              "multi guard precedes destructive completion");

        // Journal sync: in-flight exemptions and restore
        // cleanup writes flush defaults like the other journals.
        NSString *persistExemptions = SliceLiteral(downloadsLiteral,
            @"- (void)persistInFlightExemptionsOnQueue {",
            @"- (void)restoreInFlightExemptionsOnQueue {");
        CHECK(OrderedLiteral(persistExemptions,
                      @"forKey:@\"LCAppUpdaterInFlightExemptions\"];",
                      @"[defaults synchronize];"),
              "in-flight exemptions synchronize");
        NSString *restorePaused = Slice(downloads,
            @"- (void)restorePausedDownloads {",
            @"- (BOOL)stageFinishedFileAtPath:(NSString *)path");
        CHECK(Ordered(restorePaused,
                      @"setObject:cleaned forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];",
                      @"[[NSUserDefaults standardUserDefaults] synchronize];"),
              "restore cleanup synchronizes");

        // Duplicate-clean hashing runs off the serial queue and
        // re-verifies fingerprints on the queue before deleting.
        CHECK(Contains(prune, @"dispatch_get_global_queue(QOS_CLASS_UTILITY"),
              "duplicate hashing off serial queue");
        CHECK(Contains(prune, @"finishCleanStorageArchivesAtPaths"),
              "duplicate finish re-verifies on queue");
        CHECK(Contains(prune, @"keeper.inode == keeperSnap.inode"),
              "keeper fingerprint re-verified");
        CHECK(Contains(prune, @"item.inode == snap.inode"),
              "candidate fingerprint re-verified");

        // Retry timer: generation check before marker removal.
        CHECK(Ordered(downloads,
                      @"if (generation != download.multiGeneration)",
                      @"[download.multiRetryPendingChunks removeObject:@(index)]"),
              "retry timer checks generation before marker removal");

        // Downloading size/SHA correction restarts in-flight bytes.
        CHECK(Contains(downloads, @"(sizeChanged || shaChanged) &&"),
              "SHA-only correction restarts downloading");
        CHECK(Contains(downloads, @"restartAfterAttach = YES"),
              "metadata correction schedules restart");

        // hardenResumeFile never follows a symlink leaf.
        CHECK(Contains(downloads, @"O_RDONLY | O_NOFOLLOW | O_CLOEXEC"),
              "harden opens O_NOFOLLOW");
        CHECK(Contains(downloads, @"fchmod(fd, 0600)"),
              "harden fchmods pinned fd");

        // Manual delete protection matches the 24h prune window.
        CHECK(Contains(prune, @"LCUpdaterManualDeleteProtectionInterval =\n    24 * 60 * 60"),
              "manual delete protection is 24h");
        CHECK(!Contains(prune, @"LCUpdaterProtectedArchiveError(handoff.protectionExpiry)"),
              "manual delete no longer uses 30min expiry");

        // Orphan sweep covers every non-kept leaf (atomic temps
        // and legacy names), not just .resume/.multipart.
        CHECK(!ContainsLiteral(downloadsLiteral, @"[name hasSuffix:@\".resume\"]"),
              "orphan sweep not suffix-limited");
        NSString *orphanSweep = Slice(downloads,
            @"- (void)sweepOrphanResumeFilesInDirectory:",
            @"keepingFileNames:(NSSet<NSString *> *)kept {");
        NSString *orphanSweepBody = Slice(downloads,
            @"keepingFileNames:(NSSet<NSString *> *)kept {",
            @"- (void)restorePausedDownloads");
        CHECK(orphanSweep.length > 0 &&
              Contains(orphanSweepBody, @"[kept containsObject:name]") &&
              !Contains(orphanSweepBody, @"hasSuffix:"),
              "orphan sweep covers atomic temps");

        // Prune dead code stays removed.
        CHECK(!Contains(prune, @"(void)failed"),
              "other-cache dead failed counter removed");
        CHECK(!ContainsLiteral(pruneLiteral, @"#import \"LCUpdaterMachO.h\""),
              "prune unused imports removed");
        // --- Cached/async/pin/writeQueue contracts (perf batch) ---
        // Cached readers never wait on the serial queue.
        NSString *cachedArchives = Slice(downloads,
            @"- (NSArray<LCUpdaterArchivedIPA *> *)archivedIPAsCached",
            @"- (int64_t)totalArchivedBytesCached");
        CHECK(cachedArchives.length &&
              !Contains(cachedArchives, @"dispatch_sync"),
              "archivedIPAsCached never dispatch_sync");
        CHECK(Contains(cachedArchives, @"_cacheLock") &&
              Contains(cachedArchives, @"refreshArchivedIPAsCacheWithCompletion"),
              "archivedIPAsCached lock-guarded, refreshes when stale");
        NSString *cachedDownloads = Slice(downloads,
            @"- (NSArray<LCUpdaterAppDownload *> *)allDownloadsCached",
            @"- (void)relocalizeDownloadErrorMessages");
        CHECK(cachedDownloads.length &&
              !Contains(cachedDownloads, @"dispatch_sync") &&
              Contains(cachedDownloads, @"dispatch_async(_queue"),
              "allDownloadsCached async warm-up, no sync wait");
        NSString *cachedBytes = Slice(downloads,
            @"- (int64_t)totalArchivedBytesCached",
            @"#pragma mark - Pre-update backup");
        CHECK(cachedBytes.length &&
              !Contains(cachedBytes, @"dispatch_sync") &&
              !Contains(cachedBytes, @"[self archivedIPAs]"),
              "totalArchivedBytesCached does not rescan");
        // Refresh is single-flight with generation discard.
        NSString *refresh = Slice(downloads,
            @"- (void)refreshArchivedIPAsCacheNotify:",
            @"- (void)invalidateArchivedIPAsCache");
        CHECK(Contains(refresh, @"_archiveRefreshInFlight") &&
              Contains(refresh, @"_archiveCacheGeneration != generation") &&
              Contains(refresh, @"dispatch_async(_queue"),
              "archive refresh single-flight + generation check");
        NSString *invalidate = Slice(downloads,
            @"- (void)invalidateArchivedIPAsCache",
            @"- (NSArray<LCUpdaterArchivedIPA *> *)archivedIPAsCached");
        CHECK(Contains(invalidate, @"_archiveCacheGeneration++") &&
              Contains(invalidate, @"_archiveCacheStale = YES"),
              "invalidate bumps generation and marks stale");
        // downloadAppAsync: onStarted delivered before completion.
        NSString *asyncDL = Slice(downloads,
            @"- (void)downloadAppAsync:",
            @"- (LCUpdaterAppDownload *)downloadAppOnQueue:(LCUpdaterAppDownloadRequest *)request");
        CHECK(asyncDL.length &&
              !Contains(asyncDL, @"dispatch_sync") &&
              Ordered(asyncDL, @"startedDelivered = YES",
                      @"pending()"),
              "downloadAppAsync gates completion behind onStarted");
        // writeQueue: serial, 32MB backpressure, drain before judge.
        CHECK(ContainsLiteral(downloadsLiteral,
                  @"\"com.lcappupdater.appdownloads.write\",\n            DISPATCH_QUEUE_SERIAL"),
              "writeQueue is serial");
        CHECK(Contains(downloads, @"pendingWrites > 32LL * 1024 * 1024") &&
              Contains(downloads, @"_pendingMultiWriteBytes +=") &&
              Contains(downloads, @"_pendingMultiWriteBytes -="),
              "writeQueue 32MB backpressure accounting");
        NSString *drain = Slice(downloads,
            @"- (void)drainMultiWritesOnQueue",
            @"- (void)handleRangeTaskCompletion:");
        CHECK(Contains(drain, @"dispatch_sync(_writeQueue"),
              "drain waits writeQueue");
        NSString *rangeDone = Slice(downloads,
            @"- (void)handleRangeTaskCompletion:",
            @"- (void)pauseDownload:(LCUpdaterAppDownload *)download {");
        CHECK(Contains(rangeDone,
                  @"[self drainMultiWritesOnQueue];"),
              "range completion drains writes first");
        // Confirm pin: synchronous under cacheLock, counted, expiring.
        NSString *pin = Slice(prune,
            @"- (void)beginConfirmPresentingForArchiveAtPath:",
            @"- (void)endConfirmPresentingForArchiveAtPath:");
        CHECK(pin.length &&
              !Contains(pin, @"dispatch_sync") &&
              Contains(pin, @"[self.cacheLock lock]") &&
              Contains(pin, @"count + 1") &&
              Contains(pin, @"LCUpdaterConfirmPinInterval"),
              "confirm pin sync under cacheLock with expiry");
        NSString *unpin = Slice(prune,
            @"- (void)endConfirmPresentingForArchiveAtPath:",
            @"- (void)deleteArchivedIPA:");
        CHECK(Contains(unpin, @"count - 1") &&
              Contains(unpin, @"removeObjectForKey:key"),
              "confirm unpin decrements and removes at zero");
        // Fresh/persisted split stays wired in ArchiveStore.
        NSString *store = ReadSource(@"LCUpdaterArchiveStore.m");
        NSString *storeLiteral =
            ReadSourceLiteral(@"LCUpdaterArchiveStore.m");
        CHECK(Contains(store, @"LCUpdaterNormalizedFreshSourceKey") &&
              Contains(store, @"LCUpdaterNormalizedPersistedSourceKey") &&
              Contains(store,
                  @"LCUpdaterCanonicalArchiveURLStringFromFreshString"),
              "archive store routes fresh vs persisted keys");

        // Core MAJOR batch (2026-12-27): each guard below is
        // pinned so a refactor cannot silently drop it.
        NSString *entry = ReadSource(@"LCUpdaterEntry.m");
        NSString *entryLiteral = ReadSourceLiteral(@"LCUpdaterEntry.m");
        CHECK(Contains(entry,
                  @"LCUpdaterLegacyEntryBundleVerified") &&
              ContainsLiteral(entryLiteral, @"CFBundleIdentifier") &&
              Contains(entry, @"O_NOFOLLOW"),
              "legacy cleanup verifies bundle id before delete");
        NSString *service = ReadSource(@"LCUpdaterService.m");
        NSString *tokenStore =
            ReadSource(@"LCUpdaterTokenStore.m");
        CHECK(!Contains(service, @"kDeviceUDIDKey") &&
              !Contains(service, @"kPendingDeviceUDIDKey") &&
              Contains(service, @"LCUpdaterDeviceUDIDWrite") &&
              Contains(tokenStore, @"kLegacyDeviceUDIDDefaultsKey") &&
              Contains(tokenStore, @"removeObjectForKey:legacyKey"),
              "UDID keychain-only, plaintext defaults migrated away");
        NSString *urlPolicy =
            ReadSource(@"LCUpdaterDownloadURLPolicy.m");
        NSString *urlPolicyLiteral =
            ReadSourceLiteral(@"LCUpdaterDownloadURLPolicy.m");
        CHECK(ContainsLiteral(urlPolicyLiteral,
                  @"[fromScheme isEqualToString:@\"https\"] && "
                  @"[toScheme isEqualToString:@\"http\"]) { return NO;") &&
              Contains(urlPolicy, @"getaddrinfo") &&
              Contains(urlPolicy,
                  @"LCUpdaterURLHostResolvesOnlyPublic"),
              "https downgrade refused + DNS rebinding guard");
        CHECK(Contains(downloads,
                  @"LCUpdaterURLHostResolvesOnlyPublic(request.URL)") &&
              Contains(service,
                  @"LCUpdaterURLHostResolvesOnlyPublic(request.URL)"),
              "redirect delegates resolve-check public names");
        NSString *archivePolicy =
            ReadSource(@"LCUpdaterArchivePolicy.m");
        CHECK(Contains(archivePolicy,
                  @"LCUpdaterZipEntryNameIsSafe") &&
              Contains(archivePolicy, @"seenEntryNames") &&
              Contains(archivePolicy, @"payloadAppRoot"),
              "IPA ZIP traversal/symlink/duplicate/multi-app refused");
        CHECK(Contains(store, @"LCUpdaterArchiveStoreSyncFD") &&
              Ordered(store, @"stagedSynced",
                      @"renameat(parentFd") &&
              ContainsLiteral(storeLiteral,
                  @"staged archive could not be synced to disk") &&
              Contains(store,
                  @"parentSynced = LCUpdaterArchiveStoreSyncFD(parentFd)") &&
              Contains(store, @"if (!parentSynced) {") &&
              Contains(store,
                  @"BOOL rootSynced = publishedStillHashed &&") &&
              Contains(store,
                  @"if (!publishedStillHashed || !rootSynced) {") &&
              ContainsLiteral(storeLiteral,
                  @"archive directory could not be synced to disk"),
              "archive commit fsyncs file and directories");
        CHECK(Contains(prune, @"LCUpdaterPruneDeleteScannedFile") &&
              Contains(prune, @"item.fileInode") &&
              Contains(prune, @"entry.fileInode") &&
              Contains(downloads, @"archived.fileInode"),
              "prune deletes bind scan inode/size/mtime");
        NSString *selfUpdate =
            ReadSource(@"LCUpdaterSelfUpdate.m");
        NSString *selfUpdateLiteral =
            ReadSourceLiteral(@"LCUpdaterSelfUpdate.m");
        CHECK(ContainsLiteral(selfUpdateLiteral, @"inode:%llu:%llu") &&
              Contains(selfUpdate, @"endInstallClaim:") &&
              Contains(selfUpdate, @"token:installClaimToken") &&
              Contains(selfUpdate, @"stagedVerified") &&
              Contains(selfUpdate, @"destinationUnchanged") &&
              Contains(selfUpdate, @"temporaryInfo.st_nlink == 1"),
              "install claim ownership + staged/destination TOCTOU");
        CHECK(ContainsLiteral(downloadsLiteral,
                  @"Resume directory is not a real directory") &&
              Contains(downloads,
                  @"resumeFilePathForFileName") &&
              Contains(downloads, @"O_NOFOLLOW | O_CLOEXEC"),
              "resume journal symlink + basename guards");
        NSString *logSource = ReadSource(@"LCUpdaterLog.m");
        CHECK(Contains(logSource, @"LCUpdaterLogOpenHandle") &&
              Contains(logSource, @"S_ISLNK(info.st_mode)"),
              "log journal symlink refused");
        CHECK(Contains(downloads,
                  @"LCUpdaterRangeUsableETag(download.multiETag).length) {") &&
              !Contains(downloads,
                  @"validator = usableETag.length"),
              "range resume requires strong ETag");
        // Download BLOCKING batch: pause/cancel during
        // stage/verify, strict completed indices, identity
        // gate, path-credential canonicalization.
        CHECK(Contains(downloads, @"download.pauseRequested = YES") &&
              ContainsLiteral(downloadsLiteral, @"Staged download parked paused") &&
              ContainsLiteral(downloadsLiteral, @"pause parks staged file") &&
              !ContainsLiteral(downloadsLiteral, @"pause ignored during verification") &&
              !ContainsLiteral(downloadsLiteral, @"cancel ignored during verification"),
              "pause parks staged, cancel intercepts verify");
        CHECK(ContainsLiteral(downloadsLiteral, @"Download cancel intercepts verification") &&
              Ordered(Slice(downloads,
                          @"- (void)verifyStagedDownload:(LCUpdaterAppDownload *)download {",
                          @"storeStagedResumeStateForDownload:download"),
                      @"if (download.cancelRequested) {",
                      @"if (download.pauseRequested || download.pausing)"),
              "verify checks cancel before pause park");
        CHECK(Contains(downloads, @"LCUpdaterRangeCompletedChunkIndices(") &&
              Contains(downloads, @"LCUpdaterRangeStrictInteger("),
              "restore multi strict integers");
        CHECK(Contains(downloads, @"LCUpdaterActualIdentityMatchesDeclared(") &&
              ContainsLiteral(downloadsLiteral, @"Download identity unreadable") &&
              !ContainsLiteral(downloadsLiteral, @"deleting archive and trying fallback"),
              "commit/reuse readable-identity gate, mismatch warns at confirm");
        NSString *provenance =
            ReadSource(@"LCUpdaterArchiveProvenance.m");
        NSString *provenanceLiteral =
            ReadSourceLiteral(@"LCUpdaterArchiveProvenance.m");
        CHECK(Contains(provenance, @"LCUpdaterRedactCanonicalPath") &&
              ContainsLiteral(provenanceLiteral, @"__lc_path_sha256=") &&
              ContainsLiteral(downloadsLiteral, @"__lc_path_sha256="),
              "canonical path credential redaction wired");
        // MAJOR perf/safety batch contracts.
        CHECK(Contains(urlPolicy, @"3 * NSEC_PER_SEC") &&
              Contains(urlPolicy, @"LCUpdaterURLHostResolvesOnlyPublicUncached"),
              "DNS check timed and cached");
        CHECK(ContainsLiteral(downloadsLiteral,
                  @"Download resume DNS check failed, parked paused") &&
              ContainsLiteral(downloadsLiteral, @"parked paused"),
              "resume DNS check not skipped");
        CHECK(Contains(downloads, @"config.URLCache = nil") &&
              Contains(downloads, @"config.HTTPCookieStorage = nil") &&
              Contains(downloads, @"timeoutIntervalForResource"),
              "session cache/cookie/timeout pinned");
        CHECK(Contains(downloads, @"multiCompletedChunks.count % 4 == 0"),
              "chunk journal throttled");
        CHECK(Contains(store, @"cachedIndexEntries") &&
              ContainsLiteral(storeLiteral, @"archive index cap: dropped") &&
              ContainsLiteral(storeLiteral, @"commit rolled back"),
              "index cache, cap log, commit rollback");
        CHECK(Contains(prune, @"removeArchiveIndexForFileNames:deletedIndexNames") &&
              Contains(prune, @"markersByBundle") &&
              Contains(prune, @"duplicateCleanGeneration"),
              "prune batch index, marker index, duplicate cancel");
        CHECK(Contains(archivePolicy, @"foundInfoPlist && foundExecutable") &&
              Contains(archivePolicy, @"entries > 262144") &&
              Contains(archivePolicy, @"newestPerGroup"),
              "IPA structure, entry cap, retention semantics");
        CHECK(Contains(ReadSource(@"LCUpdaterDeb.m"), @"isize"),
              "deb gunzip ISIZE preallocation");

        // Batch 1 (2026-12-27): synchronous download limits,
        // same-origin DNS exemption, confirm-pin recheck.
        NSString *dataDelegate = Slice(downloads,
            @"didReceiveData:(NSData *)data",
            @"- (void)drainMultiWritesOnQueue");
        CHECK(Contains(dataDelegate,
                  @"_queuedMultiDataBytes += (int64_t)data.length") &&
              Ordered(dataDelegate,
                  @"_queuedMultiDataBytes +=",
                  @"dispatch_async(_queue") &&
              Contains(dataDelegate, @"queuedHardCap") &&
              Contains(dataDelegate, @"[dataTask cancel]") &&
              Contains(dataDelegate,
                  @"dispatch_sync(_queue, ^{});"),
              "range data queued bytes capped synchronously");
        NSString *writeDelegate = Slice(downloads,
            @"didWriteData:(int64_t)bytesWritten",
            @"didFinishDownloadingToURL:(NSURL *)location");
        if (!writeDelegate.length) {
            writeDelegate = Slice(downloads,
                @"didWriteData:(int64_t)bytesWritten",
                @"didFinishDownloadingToURL");
        }
        CHECK(Contains(writeDelegate, @"syncOverLimit") &&
              Contains(writeDelegate, @"syncSpaceExceeded") &&
              Ordered(writeDelegate, @"syncOverLimit",
                      @"dispatch_async(_queue, ^{\n        LCUpdaterAppDownload *download") &&
              !Contains(writeDelegate,
                  @"download.expectedSize.longLongValue <= 0"),
              "single download limits sync, space gate rechecks declared");
        CHECK(Contains(downloads,
                  @"LCUpdaterURLsShareOrigin(effective,") &&
              !Contains(downloads,
                  @"![downloadHost isEqualToString:sourceHost]"),
              "first-hop DNS exemption is same-origin");
        CHECK(Contains(prune,
                  @"confirmPinActiveForPathKeyLocked") &&
              ContainsLiteral(pruneLiteral, @"Keep-0 archive kept (confirm pin)") &&
              ContainsLiteral(pruneLiteral, @"Archive kept (confirm pin)") &&
              Contains(prune,
                  @"DeferringOrphanSweep") &&
              Contains(prune,
                  @"LCUpdaterCleanupQuarantineOrphans("),
              "prune rechecks confirm pin before delete");

        // Route-A part2 batch contracts.
        CHECK(Contains(downloads, @"abortChecker:^BOOL") &&
              Contains(downloads,
                  @"LCUpdaterArchiveStoreErrorCancelled") &&
              !Contains(downloads,
                  @"LCUpdaterRemoveContainedRegularFile(dest, archiveDir, nil)"),
              "cancel during commit never deletes destination");
        CHECK(Contains(downloads,
                  @"precomposedStringWithCanonicalMapping") &&
              Contains(downloads,
                  @"LCUpdaterArchiveFileNameKey(name)"),
              "archive path/index keys fold case and NFC/NFD");
        CHECK(Contains(downloads,
                  @"archiveRefreshPendingCompletions") &&
              Contains(downloads, @"[_archiveRefreshPendingCompletions addObject:completion];"),
              "archive refresh completion is fresh, not stale cache");
        CHECK(Contains(downloads, @"exemptSnapshot") &&
              Contains(downloads,
                  @"confirmPinActiveForPathKeyLocked:path"),
              "reconcile exempt snapshot with live pin recheck");
        CHECK(Contains(downloads, @"recoverAllCommitBackups") &&
              Contains(downloads,
                  @"storeStagedResumeStateForDownload") &&
              Contains(downloads, @"![journaled containsObject: LCUpdaterArchiveFileNameKey(name)]"),
              "commit-backup sweep and staged park journal");
        CHECK(Contains(downloads,
                  @"task.currentRequest.URL") &&
              Contains(downloads,
                  @"LCUpdaterRangeContentEncodingIsIdentity"),
              "resume blob host and chunk encoding checked");

        NSString *deb = ReadSource(@"LCUpdaterDeb.m");
        NSString *debLiteral = ReadSourceLiteral(@"LCUpdaterDeb.m");
        CHECK(Contains(deb, @"LCDebIdentityFromMembers") &&
              ContainsLiteral(debLiteral, @"debian-binary") &&
              ContainsLiteral(debLiteral, @"iphoneos-arm64"),
              "deb identity proven before extraction");

    }
    return failures ? 1 : 0;
}
