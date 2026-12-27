// LCAppUpdater — source-contract tests for AppDownloads.
//
// LCUpdaterAppDownloads.m / LCUpdaterAppDownloadsPrune.m import
// UIKit and cannot link into the Foundation-only host tests, so
// the semantic fixes that live only there are pinned as source
// contracts: each check names the invariant and fails if the
// guard/order it depends on is removed or reordered. Behavioral
// coverage of the pure policies stays in their own test files.

#import <Foundation/Foundation.h>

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

/// YES when `first` occurs before `second` in `text`.
static BOOL Ordered(NSString *text, NSString *first, NSString *second) {
    NSRange a = [text rangeOfString:first];
    NSRange b = [text rangeOfString:second];
    return a.location != NSNotFound && b.location != NSNotFound &&
        a.location < b.location;
}

int main(void) {
    @autoreleasepool {
        NSString *downloads = ReadSource(@"LCUpdaterAppDownloads.m");
        NSString *prune = ReadSource(@"LCUpdaterAppDownloadsPrune.m");
        CHECK(downloads.length > 0, "AppDownloads source readable");
        CHECK(prune.length > 0, "AppDownloadsPrune source readable");

        // Credential-URL multi resume trap: Paused/Failed attach
        // adopts the fresh request URL, and the redaction guard
        // keeps the multi partial instead of completing Failed
        // (which deletes partial + resume record).
        CHECK(Contains(downloads, @"existing.remoteURL = request.remoteURL"),
              "attach adopts fresh remoteURL");
        CHECK(Contains(downloads, @"partial kept"),
              "redaction guard keeps multi partial");
        CHECK(Ordered(downloads, @"download.multiPartialPath.length) {\n            // Multi partial",
                      @"[self clearResumeDataForDownload:download];\n        download.resumeFileName = nil;\n        [self completeDownload:download"),
              "multi guard precedes destructive completion");

        // Journal sync: in-flight exemptions and restore
        // cleanup writes flush defaults like the other journals.
        CHECK(Contains(downloads,
                       @"LCAppUpdaterInFlightExemptions\"];\n    }\n    // Same kill-process durability"),
              "in-flight exemptions synchronize");
        CHECK(Contains(downloads,
                       @"setObject:cleaned forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];\n        // Dropped/sanitized records"),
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
        CHECK(!Contains(downloads, @"[name hasSuffix:@\".resume\"]"),
              "orphan sweep not suffix-limited");
        CHECK(Contains(downloads, @"atomic-\n/// write temps"),
              "orphan sweep covers atomic temps");

        // Prune dead code stays removed.
        CHECK(!Contains(prune, @"(void)failed"),
              "other-cache dead failed counter removed");
        CHECK(!Contains(prune, @"#import \"LCUpdaterMachO.h\""),
              "prune unused imports removed");
    }
    return failures ? 1 : 0;
}
