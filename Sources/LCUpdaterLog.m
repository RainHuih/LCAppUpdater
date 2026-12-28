// LCAppUpdater — lightweight diagnostics log (1.5.16, Livebox idea).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterLog.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterService.h"
#import "LCUpdaterLogPolicy.h"
#import "LCUpdaterTokenStore.h"
#import "LCUpdaterTranslation.h"
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>
#import <stdatomic.h>

static const NSUInteger LCUpdaterLogMaxBytes = 256 * 1024;

/// The one serial queue every log file access runs on:
/// appends, contents reads, and clears are ordered against
/// each other, so a clear cannot be undone by a queued append
/// resurrecting cleared lines, and an export cannot miss
/// lines still queued for writing.
static dispatch_queue_t LCUpdaterLogQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.lcappupdater.log",
                                      DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

NSURL *LCUpdaterLogFileURL(void) {
    // The header promises nonnull: fall back through the
    // temporary directory to /tmp rather than return nil
    // when Caches is unavailable.
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *dir = caches.firstObject;
    if (!dir.length) {
        dir = NSTemporaryDirectory();
    }
    if (!dir.length) {
        dir = @"/tmp";
    }
    return [[NSURL fileURLWithPath:dir] URLByAppendingPathComponent:@"LCAppUpdater.log"];
}

/// Exact secrets for write-time redaction: every stored
/// GitHub token copy, every translation key, and both
/// UDIDs (pending included). Previously only the current
/// GitHub token was known here, so the other exact values
/// survived in the raw log file until export-time
/// scrubbing. Collected on the log queue only and cached
/// for 30 seconds: the translation-key collection reads
/// five Keychain items, which must not run per log line,
/// and a UDID read that logs its own failure must not
/// re-enter collection for its own line. Stored-secret
/// writes invalidate the cache via
/// LCUpdaterLogInvalidateExactSecrets (generation counter),
/// so a rotated arbitrary-shape key — no generic shape to
/// cover it — enters write-time redaction immediately
/// instead of after the 30-second window; the export scrub
/// always uses a fresh collection.
static _Atomic unsigned long long LCLogSecretsGeneration;

void LCUpdaterLogInvalidateExactSecrets(void) {
    atomic_fetch_add_explicit(&LCLogSecretsGeneration, 1,
                              memory_order_relaxed);
}

static NSArray<NSString *> *LCUpdaterLogExactSecrets(void) {
    static NSArray<NSString *> *cached;
    static NSDate *cachedAt;
    static unsigned long long cachedGeneration;
    unsigned long long generation = atomic_load_explicit(
        &LCLogSecretsGeneration, memory_order_relaxed);
    NSDate *now = [NSDate date];
    if (cached && cachedAt &&
        generation == cachedGeneration &&
        [now timeIntervalSinceDate:cachedAt] < 30) {
        return cached;
    }
    NSMutableSet<NSString *> *secrets = [NSMutableSet set];
    [secrets addObjectsFromArray:
        LCUpdaterGitHubTokenAllStoredCopies() ?: @[]];
    [secrets addObjectsFromArray:
        LCUpdaterTranslationAllStoredAPIKeys() ?: @[]];
    [secrets addObjectsFromArray:
        LCUpdaterDeviceUDIDAllStoredCopies() ?: @[]];
    cached = [secrets allObjects];
    cachedAt = now;
    // Generation read before collection: a write landing
    // mid-collection bumps it past cachedGeneration, so the
    // next line recollects instead of trusting this snapshot.
    cachedGeneration = generation;
    return cached;
}

static NSString *LCUpdaterLogRedacted(NSString *line) {
    return LCUpdaterLogRedactedLineWithSecrets(
        line, LCUpdaterLogExactSecrets(),
        LCUpdaterHomePath());
}

/// One log line capped at the file cap: a single line longer
/// than the whole budget is truncated (at a UTF-8 boundary,
/// with a marker) instead of blowing past the cap the
/// trimming policy enforces for everything else.
static NSData *LCUpdaterLogLineData(NSString *line) {
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding]
        ?: [NSData data];
    if (data.length <= LCUpdaterLogMaxBytes) {
        return data;
    }
    static NSString * const marker = @"…[truncated]\n";
    NSUInteger markerBytes =
        [marker lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    NSUInteger budget = LCUpdaterLogMaxBytes - markerBytes;
    NSData *cut = [data subdataWithRange:NSMakeRange(0, budget)];
    // Back off a split multi-byte sequence (at most 3 bytes).
    while (cut.length &&
           ![[NSString alloc] initWithData:cut
                                  encoding:NSUTF8StringEncoding]) {
        cut = [cut subdataWithRange:
            NSMakeRange(0, cut.length - 1)];
    }
    NSMutableData *result = [NSMutableData dataWithData:cut];
    [result appendData:[marker dataUsingEncoding:NSUTF8StringEncoding]];
    return result;
}

/// Cached append handle + tracked size. Log queue only:
/// every access below runs there, so no locking. Closed
/// before trim-rewrite and clear (both replace/remove the
/// file; writing through a stale handle would land in an
/// unlinked inode), reopened lazily on the next append.
static NSFileHandle *LCUpdaterLogHandle;
static unsigned long long LCUpdaterLogHandleSize;
static void LCUpdaterLogCloseHandle(void) {
    [LCUpdaterLogHandle closeFile];
    LCUpdaterLogHandle = nil;
    LCUpdaterLogHandleSize = 0;
}

/// Whether the cached handle still names the file at
/// `path`: Caches reclaimed by the system or the file
/// deleted/replaced externally leaves the handle writing
/// into an unlinked inode — appends succeed, the export
/// (opened by path) reads empty, and nothing self-heals
/// until the 256KB trim. lstat (not stat): a symlink
/// swapped in at the path must not match either.
static BOOL LCUpdaterLogHandleMatchesPath(NSString *path) {
    if (!LCUpdaterLogHandle) {
        return NO;
    }
    struct stat handleInfo;
    struct stat pathInfo;
    if (fstat(LCUpdaterLogHandle.fileDescriptor,
              &handleInfo) != 0 ||
        lstat(path.fileSystemRepresentation, &pathInfo) != 0) {
        return NO;
    }
    return S_ISREG(handleInfo.st_mode) &&
        S_ISREG(pathInfo.st_mode) &&
        handleInfo.st_nlink > 0 &&
        handleInfo.st_dev == pathInfo.st_dev &&
        handleInfo.st_ino == pathInfo.st_ino;
}

/// Open the log file no-follow: a planted symlink at the
/// log path must never redirect appends (or the export
/// read) onto another file. A symlink leaf is unlinked
/// and recreated as a real 0600 file; anything else
/// non-regular fails closed (nil handle, line dropped).
static NSFileHandle *LCUpdaterLogOpenHandle(NSString *path,
                                            BOOL append) {
    for (int attempt = 0; attempt < 2; attempt++) {
        int fd = open(path.fileSystemRepresentation,
                      (append ? O_WRONLY | O_APPEND : O_RDONLY) |
                          O_CREAT | O_NOFOLLOW | O_CLOEXEC,
                      0600);
        if (fd >= 0) {
            struct stat info;
            if (fstat(fd, &info) == 0 &&
                S_ISREG(info.st_mode)) {
                return [[NSFileHandle alloc]
                    initWithFileDescriptor:fd
                           closeOnDealloc:YES];
            }
            close(fd);
            return nil;
        }
        struct stat info;
        if (attempt == 0 &&
            lstat(path.fileSystemRepresentation, &info) == 0 &&
            S_ISLNK(info.st_mode)) {
            unlink(path.fileSystemRepresentation);
            continue;
        }
        return nil;
    }
    return nil;
}

static NSData *LCUpdaterLogReadData(NSString *path) {
    NSFileHandle *handle = LCUpdaterLogOpenHandle(path, NO);
    if (!handle) {
        return nil;
    }
    NSData *data = nil;
    @try {
        // Cap the read at the file budget (tail): a log
        // grown past the cap by another writer must not
        // be loaded whole into memory on export/trim.
        unsigned long long size = [handle seekToEndOfFile];
        unsigned long long start =
            size > LCUpdaterLogMaxBytes
                ? size - LCUpdaterLogMaxBytes : 0;
        [handle seekToFileOffset:start];
        data = [handle readDataOfLength:
            (NSUInteger)(size - start)];
    } @catch (__unused NSException *exception) {
        data = nil;
    }
    [handle closeFile];
    return data;
}

/// Pending-line ceiling: dense logging from many threads
/// must not backlog the serial queue (and every retained
/// message) without bound. Excess lines drop; the log is
/// diagnostics, not an audit trail.
static _Atomic NSUInteger LCUpdaterLogPending;
static const NSUInteger LCUpdaterLogMaxPending = 1024;

void LCUpdaterLog(NSString *format, ...) {
    if (!format.length) {
        return;
    }
    if (atomic_fetch_add(&LCUpdaterLogPending, 1) >=
        LCUpdaterLogMaxPending) {
        atomic_fetch_sub(&LCUpdaterLogPending, 1);
        return;
    }
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    // Serialized: two threads appending at once must not interleave lines,
    // and the timestamp formatting happens here too — NSDateFormatter is
    // not thread-safe, so it must not be shared across callers.
    dispatch_async(LCUpdaterLogQueue(), ^{
        atomic_fetch_sub(&LCUpdaterLogPending, 1);
        static NSDateFormatter *formatter;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            formatter = [[NSDateFormatter alloc] init];
            formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        });
        NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [formatter stringFromDate:[NSDate date]], LCUpdaterLogRedacted(message)];
        NSData *lineData = LCUpdaterLogLineData(line);
        NSURL *url = LCUpdaterLogFileURL();
        // Append-only fast path: the old shape read the whole
        // (up to 256KB) file and atomically rewrote it for
        // every line, so dense logging backlogged the log
        // queue and any synchronous contents read behind it.
        // Only a line that would cross the cap pays the
        // read+trim+rewrite.
        if (LCUpdaterLogHandle &&
            !LCUpdaterLogHandleMatchesPath(url.path)) {
            LCUpdaterLogCloseHandle();
        }
        if (!LCUpdaterLogHandle) {
            LCUpdaterLogHandle =
                LCUpdaterLogOpenHandle(url.path, YES);
            LCUpdaterLogHandleSize = 0;
            if (LCUpdaterLogHandle) {
                @try {
                    LCUpdaterLogHandleSize =
                        [LCUpdaterLogHandle seekToEndOfFile];
                } @catch (__unused NSException *exception) {
                    LCUpdaterLogHandleSize = LCUpdaterLogMaxBytes;
                }
            }
        }
        if (LCUpdaterLogHandle) {
            // Re-read the real size: the tracked size goes
            // stale if another writer grew the file, and
            // appends would sail past the cap.
            @try {
                LCUpdaterLogHandleSize =
                    [LCUpdaterLogHandle seekToEndOfFile];
            } @catch (__unused NSException *exception) {
                LCUpdaterLogHandleSize = LCUpdaterLogMaxBytes;
            }
        }
        if (LCUpdaterLogHandle &&
            LCUpdaterLogHandleSize + lineData.length <=
                LCUpdaterLogMaxBytes) {
            @try {
                [LCUpdaterLogHandle writeData:lineData];
                LCUpdaterLogHandleSize += lineData.length;
                return;
            } @catch (__unused NSException *exception) {
                // Fall through to the rewrite path.
            }
        }
        LCUpdaterLogCloseHandle();
        NSData *existing = LCUpdaterLogDataAfterTrimming(
            LCUpdaterLogReadData(url.path),
            lineData.length,
            LCUpdaterLogMaxBytes);
        NSMutableData *combined = [NSMutableData dataWithData:existing ?: [NSData data]];
        [combined appendData:lineData];
        // Rewrite through the no-follow fd (truncate +
        // write), never an atomic path write that a
        // swapped symlink could redirect.
        NSFileHandle *rewrite =
            LCUpdaterLogOpenHandle(url.path, YES);
        if (rewrite) {
            @try {
                [rewrite truncateFileAtOffset:0];
                [rewrite writeData:combined];
            } @catch (__unused NSException *exception) {
            }
            [rewrite closeFile];
        }
    });
}

NSString *LCUpdaterLogContents(void) {
    // On the log queue: waits for queued appends, so an
    // export includes every line logged before the call.
    __block NSString *contents = @"";
    dispatch_sync(LCUpdaterLogQueue(), ^{
        NSData *data =
            LCUpdaterLogReadData(LCUpdaterLogFileURL().path);
        if (!data.length) {
            return;
        }
        // Lossy fallback: a non-UTF-8 file (corruption,
        // another writer) exports as Latin-1 instead of
        // reading as empty.
        contents = [[NSString alloc] initWithData:data
                                         encoding:NSUTF8StringEncoding]
            ?: [[NSString alloc] initWithData:data
                                     encoding:NSISOLatin1StringEncoding]
            ?: @"";
    });
    return contents;
}

void LCUpdaterLogClear(void) {
    // On the log queue: appends queued before the clear are
    // removed with the file; appends after it start a fresh
    // log. Off-queue removal let a queued append rewrite the
    // cleared lines back.
    dispatch_sync(LCUpdaterLogQueue(), ^{
        LCUpdaterLogCloseHandle();
        [[NSFileManager defaultManager]
            removeItemAtURL:LCUpdaterLogFileURL() error:nil];
    });
}

void LCUpdaterLogContentsAsync(
    void (^completion)(NSString *contents)) {
    if (!completion) {
        return;
    }
    dispatch_async(LCUpdaterLogQueue(), ^{
        NSData *data =
            LCUpdaterLogReadData(LCUpdaterLogFileURL().path);
        NSString *contents = @"";
        if (data.length) {
            contents = [[NSString alloc] initWithData:data
                encoding:NSUTF8StringEncoding]
                ?: [[NSString alloc] initWithData:data
                    encoding:NSISOLatin1StringEncoding]
                ?: @"";
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(contents);
        });
    });
}

void LCUpdaterLogClearAsync(void (^ _Nullable completion)(void)) {
    dispatch_async(LCUpdaterLogQueue(), ^{
        LCUpdaterLogCloseHandle();
        [[NSFileManager defaultManager]
            removeItemAtURL:LCUpdaterLogFileURL() error:nil];
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
    });
}
