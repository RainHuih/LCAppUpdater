// LCAppUpdater — self-update of the host dylib from GitHub Releases.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterSelfUpdatePolicy.h"
#import "LCUpdaterAutoCheckPolicy.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterMachO.h"
#import "LCUpdaterFileHashPolicy.h"
#import "LCUpdaterUIAddOnsPolicy.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterReleaseSelection.h"
#import "LCUpdaterService.h"
#import "LCUpdaterStoragePolicy.h"
#import "LCUpdaterTweaks.h"
#import "LCUpdaterVersionOrder.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <mach-o/loader.h>
#import <stdio.h>
#import <string.h>
#import <sys/stat.h>
#import <time.h>
#import <unistd.h>

NSString * const LCUpdaterSelfUpdateDefaultRepo = @"RainHuih/LCAppUpdater";
NSString * const LCUpdaterSelfUpdateDidChangeNotification = @"LCUpdaterSelfUpdateDidChange";
NSString * const LCUpdaterBetaChannelDefaultsKey = @"LCAppUpdaterBetaChannel";
NSString * const LCUpdaterDevChannelDefaultsKey = @"LCAppUpdaterDevChannel";
static NSString * const LCUpdaterDevRepo = @"RainHuih/LCAppUpdater-dev";

BOOL LCUpdaterBetaChannelEnabled(void) {
    return [[NSUserDefaults standardUserDefaults]
        boolForKey:LCUpdaterBetaChannelDefaultsKey];
}

BOOL LCUpdaterDevChannelEnabled(void) {
    return [[NSUserDefaults standardUserDefaults]
        boolForKey:LCUpdaterDevChannelDefaultsKey];
}

NSInteger LCUpdaterSelfUpdateChannel(void) {
    if (LCUpdaterDevChannelEnabled()) return 2;
    if (LCUpdaterBetaChannelEnabled()) return 1;
    return 0;
}

typedef id (*LCIdImp)(id, SEL);
typedef id (*LCSignFilesImp)(id, SEL, NSArray *, void (^)(BOOL, NSError *));
typedef BOOL (*LCLaunchClassicImp)(id, SEL, BOOL);

/// Mach-O dylib ceiling LCUpdaterDataIsMachODylib enforces
/// (kMaxDylibBytes there). A declared asset size above it
/// can never validate, so it must not raise the streaming
/// download ceiling above it either.
static const int64_t LCUpdaterMaxMachODylibBytes =
    32LL * 1024 * 1024;
static const NSUInteger LCUpdaterReleasePageSize = 100;
static const NSUInteger LCUpdaterReleaseMaxPages = 5;
static const NSTimeInterval LCUpdaterReleasePageCacheTTL = 60;
// Parsed object graphs, not raw bytes: 40 pages of 100
// releases each was hundreds of MB resident. A bulk
// check reuses one repo's pages (max 5) across tweaks
// within the 60 s TTL; 8 pages / 400 releases covers
// that with headroom and bounds the graph.
static const NSUInteger LCUpdaterReleasePageCacheLimit = 8;
static const NSUInteger LCUpdaterReleasePageCacheItemLimit = 400;
/// 1.5.16: how long GitHub checks stay paused after a rate limit.
static const NSTimeInterval LCUpdaterGitHubRateLimitBackoff = 15 * 60;
static NSString * const LCUpdaterGitHubRateLimitedUntilKey = @"LCAppUpdaterGitHubRateLimitedUntil";
/// Last finished plugin check (succeeded + offer fields), persisted
/// so an interval-skip after relaunch restores the result instead
/// of reporting "never checked" forever — without it an empty
/// update set could never be authoritative and the notification
/// dedupe fingerprint never cleared.
static NSString * const kLastPluginCheckResultKey =
    @"LCAppUpdaterLastPluginCheckResult";

typedef void (^LCUpdaterReleasePageCompletion)(NSArray<NSDictionary *> * _Nullable releases,
                                               NSError * _Nullable error);

@implementation LCUpdaterSelfUpdateInfo
@end

@interface LCUpdaterAuthRedirector : NSObject <NSURLSessionTaskDelegate>
@property (nonatomic, copy) NSString *token;
@end

@implementation LCUpdaterAuthRedirector
- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
willPerformHTTPRedirection:(__unused NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    // Source-controlled asset URLs must not bounce the
    // device at the LAN, downgrade https -> http (the
    // shared policy refuses every downgrade, same-host
    // included), or land on a public name resolving into
    // the LAN (DNS rebinding).
    // Origin confinement against the ORIGINAL request on
    // top of the shared hop policy + DNS check: an http
    // (local) source cannot redirect cross-host to swap
    // the payload, and an api.github.com request cannot
    // land off GitHub's asset hosts. The DNS check alone
    // is TOCTOU (NSURLSession re-resolves at connect);
    // https hops stay bound by the TLS hostname, http
    // hops by the same-host rule.
    BOOL originOK = LCUpdaterSelfRedirectOriginAllowed(
        task.originalRequest.URL, request.URL);
    BOOL hopOK = LCUpdaterHTTPRedirectAllowed(
        response.URL ?: task.originalRequest.URL, request.URL);
    BOOL dnsOK = LCUpdaterURLHostResolvesOnlyPublic(request.URL);
    BOOL limitOK = LCUpdaterRedirectHopWithinLimit(task);
    // Host + status only: the signed asset URL query is a
    // credential and never reaches the log.
    LCUpdaterLog(@"Redirect %ld %@ -> %@ origin=%d hop=%d dns=%d limit=%d",
                 (long)response.statusCode,
                 response.URL.host ?: @"?",
                 request.URL.host ?: @"?",
                 originOK, hopOK, dnsOK, limitOK);
    if (!originOK || !hopOK || !dnsOK || !limitOK) {
        completionHandler(nil);
        return;
    }
    NSMutableURLRequest *next = [request mutableCopy];
    // Same rule as the initial request (1.5.0): the token only ever goes
    // to https://api.github.com. Checking the host alone would attach it
    // to a cleartext http://api.github.com redirect.
    // Token only when the ORIGINAL request was already
    // api.github.com: a source URL redirecting INTO the
    // API must not spend the user's token there.
    BOOL originalAPI =
        [task.originalRequest.URL.scheme.lowercaseString
            isEqualToString:@"https"] &&
        [task.originalRequest.URL.host.lowercaseString
            isEqualToString:@"api.github.com"];
    BOOL api = originalAPI &&
               [next.URL.scheme.lowercaseString isEqualToString:@"https"] &&
               [next.URL.host.lowercaseString isEqualToString:@"api.github.com"] &&
               (!next.URL.port || next.URL.port.integerValue == 443);
    if (api && self.token.length) {
        [next setValue:[NSString stringWithFormat:@"Bearer %@", self.token] forHTTPHeaderField:@"Authorization"];
        // Only an asset download (octet-stream from the start)
        // keeps that Accept across the hop; a JSON request
        // redirected within the API must not suddenly ask for
        // a binary body.
        if ([[task.originalRequest valueForHTTPHeaderField:@"Accept"]
                isEqualToString:@"application/octet-stream"]) {
            [next setValue:@"application/octet-stream" forHTTPHeaderField:@"Accept"];
        }
    } else {
        [next setValue:nil forHTTPHeaderField:@"Authorization"];
    }
    completionHandler(next);
}
@end

// Download delegate for the self-update install (1.5.7): the install
// used to be a data task with a completion handler, which reports no
// progress until the whole file arrives — the updating alert
// sat on one static line. A download task reports incremental progress;
// this delegate forwards it (main queue) and hands the finished data
// back. Redirects go through a per-request auth redirector, so
// the token rule (only to https://api.github.com) is identical.
@interface LCUpdaterInstallDownloadDelegate : NSObject <NSURLSessionDownloadDelegate>
@property (nonatomic, strong) LCUpdaterAuthRedirector *redirector;
@property (nonatomic, copy) void (^progress)(int64_t received, int64_t expected);
@property (nonatomic, copy) void (^completion)(NSURL *fileURL, NSHTTPURLResponse *response, NSError *error, BOOL capExceeded);
@property (nonatomic, strong) NSURL *downloadedFileURL;
@property (nonatomic, strong) NSError *moveError;
/// Hard download ceiling (declared asset size, or the Mach-O
/// cap when undeclared): a server sending more is cancelled
/// mid-stream instead of filling the disk until the
/// post-download size check. 0 = no ceiling.
@property (nonatomic) int64_t maxBytes;
@property (nonatomic) BOOL capExceeded;
@end
@implementation LCUpdaterInstallDownloadDelegate
- (void)URLSession:(__unused NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(__unused int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    if (self.maxBytes > 0 && totalBytesWritten > self.maxBytes) {
        self.capExceeded = YES;
        [downloadTask cancel];
        return;
    }
    if (self.progress) {
        void (^block)(int64_t, int64_t) = self.progress;
        dispatch_async(dispatch_get_main_queue(), ^{
            block(totalBytesWritten, totalBytesExpectedToWrite);
        });
    }
}
- (void)URLSession:(__unused NSURLSession *)session
      downloadTask:(__unused NSURLSessionDownloadTask *)downloadTask
didFinishDownloadingToURL:(NSURL *)location {
    // Move (never read) the finished download: the temp location is
    // deleted when this callback returns, and loading a multi-MB
    // dylib into RAM just to hash/write it back is wasteful.
    NSString *name = [NSString stringWithFormat:@"LCAppUpdater-selfupdate-%@.dylib",
                      NSUUID.UUID.UUIDString];
    NSURL *dest = [NSURL fileURLWithPath:
        [NSTemporaryDirectory() stringByAppendingPathComponent:name]];
    NSError *error = nil;
    if ([[NSFileManager defaultManager] moveItemAtURL:location
                                                toURL:dest
                                                error:&error]) {
        self.downloadedFileURL = dest;
    } else {
        self.moveError = error;
    }
}
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    if (self.redirector) {
        [self.redirector URLSession:session task:task willPerformHTTPRedirection:response newRequest:request completionHandler:completionHandler];
    } else {
        completionHandler(request);
    }
}
- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    NSHTTPURLResponse *http = [task.response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)task.response : nil;
    if (self.completion) {
        self.completion(self.downloadedFileURL, http,
                        error ?: self.moveError, self.capExceeded);
    }
}
@end

/// Sanity gate for the initial download/HEAD URL. The initial
/// URL is source-configured, and a LAN tweak server is a
/// supported source, so a non-public host alone is not refused
/// here (provenance is not available at this layer); where the
/// server sends the request next is judged hop by hop by the
/// redirector above. What is refused: non-http(s) schemes, a
/// missing host, and any URL claiming a GitHub host that is
/// not a proper https GitHub asset URL (cleartext, userinfo,
/// non-443 port, lookalike suffix) — payload-controlled asset
/// URLs must not downgrade or point at the LAN under a GitHub
/// name.
static BOOL LCUpdaterInitialDownloadURLAllowed(NSURL *url) {
    if (![url isKindOfClass:[NSURL class]]) {
        return NO;
    }
    NSString *scheme = url.scheme.lowercaseString;
    NSString *host = url.host.lowercaseString;
    // A trailing dot is the same host to DNS ("github.com."
    // resolves as github.com) but matched none of the GitHub
    // names below, so a cleartext/userinfo/non-443 GitHub URL
    // slipped through as a generic source URL. Strip it
    // before judging, as LCUpdaterGitHubAssetURLAllowed's
    // host normalization does.
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    if (!host.length ||
        (![scheme isEqualToString:@"http"] &&
         ![scheme isEqualToString:@"https"])) {
        return NO;
    }
    // Embedded credentials are refused for every host,
    // not just GitHub names: NSURLSession would otherwise
    // send them as Basic auth to whatever the source
    // configured, and no supported source needs them.
    if (url.user.length || url.password.length) {
        return NO;
    }
    if ([host isEqualToString:@"github.com"] ||
        [host isEqualToString:@"api.github.com"] ||
        [host isEqualToString:@"codeload.github.com"] ||
        [host hasSuffix:@".githubusercontent.com"] ||
        [host hasSuffix:@".github.com"]) {
        return LCUpdaterGitHubAssetURLAllowed(url);
    }
    return YES;
}

/// Capped in-memory download for tweak assets (.dylib/.deb):
/// the old data-task completion handler accumulated the whole
/// body with no ceiling, so the .deb member cap (256 MB) only
/// applied after a hostile asset was already fully in RAM.
/// Accumulate incrementally and cancel past the ceiling:
/// 256 MB data member + ar/control overhead slack.
static const int64_t LCUpdaterAssetDownloadMaxBytes =
    272LL * 1024 * 1024;
@interface LCUpdaterCappedDataDelegate : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, strong) LCUpdaterAuthRedirector *redirector;
@property (nonatomic, strong) NSMutableData *data;
@property (nonatomic) BOOL capExceeded;
/// Streaming ceiling; 0 = LCUpdaterAssetDownloadMaxBytes.
@property (nonatomic) int64_t maxBytes;
@property (nonatomic, strong) NSHTTPURLResponse *lastResponse;
@property (nonatomic, copy) void (^completion)(NSData *data, NSInteger status, NSError *error);
@end
@implementation LCUpdaterCappedDataDelegate
- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        self.lastResponse = (NSHTTPURLResponse *)response;
    }
    int64_t cap = self.maxBytes > 0 ? self.maxBytes
                                    : LCUpdaterAssetDownloadMaxBytes;
    if (response.expectedContentLength > cap) {
        self.capExceeded = YES;
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    // Reserve the declared size up front (still empty at
    // response time): NSMutableData growth otherwise
    // doubles through the 272 MB ceiling, transiently
    // holding old+new buffers at each step.
    if (self.data.length == 0 &&
        response.expectedContentLength > 0) {
        // Capped reserve: a hostile server declaring the
        // full 272 MB ceiling must not make us preallocate
        // it for a body that never arrives.
        self.data = [NSMutableData dataWithCapacity:
            (NSUInteger)MIN(response.expectedContentLength,
                            32LL * 1024 * 1024)];
    }
    (void)dataTask;
    completionHandler(NSURLSessionResponseAllow);
}
- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    int64_t cap = self.maxBytes > 0 ? self.maxBytes
                                    : LCUpdaterAssetDownloadMaxBytes;
    if ((int64_t)self.data.length + (int64_t)data.length > cap) {
        self.capExceeded = YES;
        [dataTask cancel];
        return;
    }
    [self.data appendData:data];
}
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    if (self.redirector) {
        [self.redirector URLSession:session task:task willPerformHTTPRedirection:response newRequest:request completionHandler:completionHandler];
    } else {
        completionHandler(request);
    }
}
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    // One-shot session: invalidate on every terminal path
    // (success, failure, cap cancel) so the session ->
    // delegate -> completion retain cycle always breaks.
    [session finishTasksAndInvalidate];
    NSHTTPURLResponse *http = [task.response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)task.response : nil;
    if (!self.completion) { return; }
    if (self.capExceeded) {
        self.completion(nil, http.statusCode,
            LCUpdaterStructuredError(@"LCAppUpdater.SelfUpdate", 1,
                @"The download size does not match the source metadata.",
                nil));
        return;
    }
    // Hand the accumulated buffer over without copying:
    // a 272 MB .deb otherwise peaks at twice its size
    // while the delegate still holds the original. The
    // delegate never touches it again (one-shot session,
    // invalidated above); receivers treat it as NSData.
    NSData *result = self.data;
    self.data = nil;
    self.completion(result, http.statusCode, error);
}
@end


static NSError *LCUpdateError(NSString *message) {
    return [NSError errorWithDomain:@"LCAppUpdater.SelfUpdate" code:1 userInfo:@{NSLocalizedDescriptionKey: message ?: LCLocalized(@"Update Failed")}];
}

/// YES when a GitHub API response says "rate limit": a Retry-After header,
/// or "rate limit" in the API's error message. A bare 403 does not count —
/// it is usually a private repo or a bad token.
static BOOL LCUpdaterResponseIndicatesRateLimit(NSHTTPURLResponse *http, id json) {
    for (NSString *key in http.allHeaderFields) {
        if ([key caseInsensitiveCompare:@"Retry-After"] == NSOrderedSame) {
            return YES;
        }
    }
    NSString *message = LCSafeString(LCSafeDictionary(json)[@"message"]);
    return message.length && [message.lowercaseString rangeOfString:@"rate limit"].location != NSNotFound;
}

/// Durability barrier (F_FULLFSYNC where offered) for the
/// staged replacement and its directory: rename without it
/// can resurrect the old dylib — or a zero-length new one —
/// after power loss, with signing already reported done.
static BOOL LCUpdaterSelfUpdateSyncPath(NSString *path,
                                        BOOL isDirectory) {
    // Files open O_RDWR (Darwin F_FULLFSYNC wants a writable
    // descriptor); directories open O_RDONLY|O_DIRECTORY.
    // The result is the caller's to enforce: every publish
    // path below aborts/restores on NO instead of treating
    // durability as best-effort.
    int fd = open(path.fileSystemRepresentation,
                  (isDirectory ? (O_RDONLY | O_DIRECTORY) : O_RDWR) |
                      O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        LCUpdaterLog(@"Replace sync open failed: %@ errno %d",
                     path.lastPathComponent, errno);
        return NO;
    }
    BOOL ok = NO;
#if defined(F_FULLFSYNC)
    ok = fcntl(fd, F_FULLFSYNC) == 0;
#endif
    if (!ok) {
        ok = fsync(fd) == 0;
    }
    if (!ok) {
        LCUpdaterLog(@"Replace sync failed: %@ errno %d",
                     path.lastPathComponent, errno);
    }
    close(fd);
    return ok;
}

/// Rpath patch for a staged replacement, mirroring the
/// import path in LCUpdaterTweaks.m. Applied BEFORE
/// Mach-O re-validation and the atomic rename. Failure
/// is NOT best-effort: a dylib published without the two
/// rpaths loads without its sibling dependencies, and
/// the old post-sign check vacuously passed exactly when
/// the patch had not landed. The caller aborts the
/// replace (old file untouched) on NO; a fat file may
/// have one slice already patched, which is another
/// reason not to publish it half-patched.
static BOOL LCUpdaterTryPatchRPath(NSString *path) {
    // Own 8-aligned insertion (LCUpdaterMachO.m): the host
    // LCPatchAddRPath writes 44/28-byte LC_RPATH commands
    // that our validator rejected, failing self-update
    // rpath-verify on device 2026-12-27.
    BOOL patched = LCUpdaterPatchRPathsAtPath(path);
    if (!patched) {
        LCUpdaterLog(@"rpath patch failed for %@: no header pad or not Mach-O; replace aborted",
                     path.lastPathComponent);
    }
    return patched;
}

/// Post-signing provenance: every arm64 slice's LC_UUID
/// (LCUpdaterMachOArm64SliceInfos, fat order) must be
/// present on both sides and match the staged slice's.
/// A fat file judged by its head bytes alone rejected
/// every fat dylib; a UUID alone is copyable, so this
/// pairs with the content binding below, never replaces
/// it. Non-arm64 slices carry no provenance requirement
/// here — their binding is the content comparison.
static BOOL LCUpdaterSignedProvenanceOK(NSData *staged,
                                        NSData *signedData) {
    LCUpdaterMachOSliceInfo stagedInfos[64];
    LCUpdaterMachOSliceInfo signedInfos[64];
    NSUInteger stagedCount = LCUpdaterMachOArm64SliceInfos(
        staged, stagedInfos, 64);
    NSUInteger signedCount = LCUpdaterMachOArm64SliceInfos(
        signedData, signedInfos, 64);
    if (stagedCount == 0 || stagedCount != signedCount) {
        return NO;
    }
    for (NSUInteger i = 0; i < stagedCount; i++) {
        if ((stagedInfos[i].cpusubtype & 0x00ffffffu) !=
                (signedInfos[i].cpusubtype & 0x00ffffffu) ||
            !stagedInfos[i].hasUUID ||
            !signedInfos[i].hasUUID ||
            memcmp(stagedInfos[i].uuid, signedInfos[i].uuid,
                   16) != 0) {
            return NO;
        }
    }
    return YES;
}

/// Both exact rpaths the patcher inserts, in every arm64
/// slice, staged and signed (LCUpdaterMachOArm64SliceRPaths,
/// strings bounded by their command size). A substring
/// lookalike does not count, and a slice missing either
/// rpath — the patch never landed — fails instead of
/// passing vacuously.
static BOOL LCUpdaterExactRPathsOK(NSData *staged,
                                   NSData *signedData) {
    NSArray<NSArray<NSString *> *> *stagedRPaths =
        LCUpdaterMachOArm64SliceRPaths(staged);
    NSArray<NSArray<NSString *> *> *signedRPaths =
        LCUpdaterMachOArm64SliceRPaths(signedData);
    if (!stagedRPaths.count ||
        stagedRPaths.count != signedRPaths.count) {
        return NO;
    }
    for (NSUInteger i = 0; i < stagedRPaths.count; i++) {
        for (NSArray<NSString *> *rpaths in
             @[stagedRPaths[i], signedRPaths[i]]) {
            if (![rpaths containsObject:
                     @"@executable_path/../../Tweaks"] ||
                ![rpaths containsObject:@"@loader_path"]) {
                return NO;
            }
        }
    }
    return YES;
}

/// Atomically write already-validated bytes to
/// `destination`: temp file in the destination directory
/// (opened O_NOFOLLOW and pinned by fd, so a symlinked
/// UIAddOns directory never receives the copy outside
/// the Tweaks root), fsync, rename over the destination,
/// fsync the directory. An existing destination must be
/// a regular file, re-checked before the rename so a
/// raced-in symlink is never replaced through. Writing
/// the validated in-memory bytes — never copying from
/// the destination path — is what binds the sibling
/// mirror: a destination swapped after validation
/// cannot leak its bytes into the sibling copy that an
/// LC downgrade would load.
static BOOL LCUpdaterAtomicWriteData(NSData *data,
                                     NSString *destination,
                                     mode_t mode) {
    if (!data.length || !destination.length) {
        return NO;
    }
    NSString *dir =
        destination.stringByDeletingLastPathComponent;
    NSString *leaf = destination.lastPathComponent;
    if (!dir.length || !leaf.length ||
        [leaf isEqualToString:@"."] ||
        [leaf isEqualToString:@".."]) {
        return NO;
    }
    int dirFd = open(dir.fileSystemRepresentation,
                     O_RDONLY | O_DIRECTORY | O_NOFOLLOW |
                         O_CLOEXEC);
    if (dirFd < 0) {
        return NO;
    }
    struct stat destinationInfo;
    memset(&destinationInfo, 0, sizeof(destinationInfo));
    if (fstatat(dirFd, leaf.fileSystemRepresentation,
                &destinationInfo, AT_SYMLINK_NOFOLLOW) == 0 &&
        !S_ISREG(destinationInfo.st_mode)) {
        close(dirFd);
        return NO;
    }
    NSString *temp = [NSString stringWithFormat:@".%@.%@.tmp",
        leaf, NSUUID.UUID.UUIDString];
    int tempFd = openat(dirFd, temp.fileSystemRepresentation,
                        O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW |
                            O_CLOEXEC,
                        0644);
    if (tempFd < 0) {
        close(dirFd);
        return NO;
    }
    BOOL ok = YES;
    const unsigned char *bytes = data.bytes;
    NSUInteger written = 0;
    while (ok && written < data.length) {
        ssize_t count = write(tempFd, bytes + written,
                              data.length - written);
        if (count < 0 && errno == EINTR) {
            continue;
        }
        if (count <= 0) {
            ok = NO;
            break;
        }
        written += (NSUInteger)count;
    }
    if (ok) {
        // Preserve the validated file's mode (executable
        // bit on a dylib copy) before publishing.
        fchmod(tempFd, (mode_t)(mode & 0777));
#if defined(F_FULLFSYNC)
        ok = fcntl(tempFd, F_FULLFSYNC) == 0 || fsync(tempFd) == 0;
#else
        ok = fsync(tempFd) == 0;
#endif
    }
    if (close(tempFd) != 0) {
        ok = NO;
    }
    if (ok) {
        struct stat racedInfo;
        memset(&racedInfo, 0, sizeof(racedInfo));
        if (fstatat(dirFd, leaf.fileSystemRepresentation,
                    &racedInfo, AT_SYMLINK_NOFOLLOW) == 0 &&
            !S_ISREG(racedInfo.st_mode)) {
            ok = NO;
        }
    }
    if (ok) {
        ok = renameat(dirFd, temp.fileSystemRepresentation,
                      dirFd, leaf.fileSystemRepresentation) == 0;
    }
    if (ok) {
        // The rename is only durable once the directory
        // is; reporting success without it lets a power
        // loss roll the sibling back to the stale copy.
#if defined(F_FULLFSYNC)
        ok = fcntl(dirFd, F_FULLFSYNC) == 0 || fsync(dirFd) == 0;
#else
        ok = fsync(dirFd) == 0;
#endif
    } else {
        unlinkat(dirFd, temp.fileSystemRepresentation, 0);
    }
    close(dirFd);
    return ok;
}

static NSString *LCNormalizeRepo(NSString *input) {
    // Strict character validation lives in the policy
    // layer (host-tested): the old "$"-anchored regex let
    // a trailing newline through into a nil URL.
    return LCUpdaterNormalizedRepoFullName(input);
}

/// The real host Tweaks roots, in preference order. Every
/// self-copy location decision (installed path, sibling
/// mirror) derives from these — never from the
/// destination's parent, which invents a fake root for a
/// global/ or per-app-folder copy.
static NSArray<NSString *> *LCUpdaterSelfUpdateTweaksRoots(void) {
    NSMutableArray<NSString *> *roots = [NSMutableArray arrayWithObject:
        [LCUpdaterHomePath() stringByAppendingPathComponent:
            @"Documents/Tweaks"]];
    NSString *group = LCUpdaterAppGroupPath();
    if (group.length) {
        [roots addObject:[group stringByAppendingPathComponent:
            @"LiveContainer/Tweaks"]];
    }
    return roots;
}

/// The real Tweaks root `destination` directly belongs to
/// (root copy or root/UIAddOns copy), or nil when it sits
/// anywhere else (global/, a per-app folder, outside).
/// Compared on standardized and symlink-resolved
/// spellings so /var vs /private/var both bind; the
/// caller still runs the no-symlink-components check
/// before writing through the result.
static NSString *LCUpdaterSelfUpdateRootForDestination(
        NSString *destination) {
    NSString *parent =
        destination.stringByDeletingLastPathComponent;
    for (NSString *root in LCUpdaterSelfUpdateTweaksRoots()) {
        NSString *addOns = [root stringByAppendingPathComponent:
            @"UIAddOns"];
        for (NSString *dir in @[root, addOns]) {
            if ([parent.stringByStandardizingPath.lowercaseString
                    isEqualToString:
                        dir.stringByStandardizingPath
                            .lowercaseString] ||
                [parent.stringByResolvingSymlinksInPath
                        .lowercaseString
                    isEqualToString:
                        dir.stringByResolvingSymlinksInPath
                            .lowercaseString]) {
                return root;
            }
        }
    }
    return nil;
}

/// A .rollback/.tmp copy older than this cannot belong to a
/// live replace/sign (signing is bounded well below it), so
/// it is crash residue and safe to sweep.
static const NSTimeInterval LCUpdaterRollbackStaleAge = 60 * 60;
/// A .signing-quarantine file is different: it exists exactly
/// because the signer may still be alive past the hard cap,
/// holding that inode. Deleting it early unlinks the inode
/// under the signer and leaves it free to reopen the restored
/// destination by path. Only after a full day — far past any
/// plausible signing attempt, and past the late-signer
/// registry expiry below — is it residue from a signer that
/// never called back.
static const NSTimeInterval LCUpdaterQuarantineStaleAge = 24 * 60 * 60;

/// Destinations whose signer outlived the hard cap in this
/// process, mapped to when the cap fired. The cap releases
/// the install claim (holding it forever would block the
/// tweak for the life of the process), but a signer that
/// reopens the destination by path instead of holding the
/// quarantined inode could then write over the restored old
/// file or the next install's new file. Quarantine cannot
/// stop a path reopen; refusing the next replace of the same
/// destination until the late callback arrives (or the entry
/// expires with the quarantine stale age, by which time the
/// signer is presumed dead) narrows the race to writers
/// outside this replace path. In-memory only: a process
/// restart also ends the signer attempt it was guarding.
static NSMutableDictionary<NSString *, NSDate *> *
LCUpdaterLateSignerDestinations(void) {
    static NSMutableDictionary<NSString *, NSDate *> *destinations;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        destinations = [NSMutableDictionary dictionary];
    });
    return destinations;
}

static void LCUpdaterNoteLateSignerForDestination(NSString *destination) {
    if (!destination.length) {
        return;
    }
    NSMutableDictionary<NSString *, NSDate *> *destinations =
        LCUpdaterLateSignerDestinations();
    @synchronized (destinations) {
        destinations[destination] = [NSDate date];
    }
    LCUpdaterLog(@"Signing hard cap: %@ quarantined, late signer "
                 @"may still write; next replace blocked until "
                 @"its callback or 24h expiry",
                 destination.lastPathComponent);
}

static void LCUpdaterClearLateSignerForDestination(NSString *destination) {
    if (!destination.length) {
        return;
    }
    NSMutableDictionary<NSString *, NSDate *> *destinations =
        LCUpdaterLateSignerDestinations();
    @synchronized (destinations) {
        [destinations removeObjectForKey:destination];
    }
}

/// YES while a hard-capped signer for `destination` may still
/// call back (entry younger than the quarantine stale age).
/// Expired entries are dropped: the signer is presumed dead
/// and its quarantine file becomes sweepable residue.
static BOOL LCUpdaterLateSignerMayStillWrite(NSString *destination) {
    if (!destination.length) {
        return NO;
    }
    NSMutableDictionary<NSString *, NSDate *> *destinations =
        LCUpdaterLateSignerDestinations();
    @synchronized (destinations) {
        NSDate *noted = destinations[destination];
        if (!noted) {
            return NO;
        }
        if ([[NSDate date] timeIntervalSinceDate:noted] <
            LCUpdaterQuarantineStaleAge) {
            return YES;
        }
        [destinations removeObjectForKey:destination];
        return NO;
    }
}

/// YES when `path` is a stale `<destination>.<UUID><suffix>`
/// regular file whose destination still exists. Name+age
/// alone used to delete the only surviving copy when the
/// destination was gone (crash between rename steps, or a
/// user file that merely matched the pattern): a missing
/// destination keeps its residue. Also requires a
/// single-link, own-uid, non-empty file. Quarantine files
/// additionally require both mtime and ctime past the stale
/// age (ctime moves on the quarantine rename, so a signer
/// that wrote recently or a fresh isolation is never swept)
/// and no live late-signer registry entry for the
/// destination. On YES, *infoOut carries the identity the
/// caller must recheck at unlink.
static BOOL LCUpdaterIsStaleReplaceResidueFile(NSString *path,
                                               NSString *suffix,
                                               NSTimeInterval staleAge,
                                               struct stat *infoOut) {
    NSString *name = path.lastPathComponent;
    if (![name hasSuffix:suffix]) {
        return NO;
    }
    NSString *stem = [name substringToIndex:
        name.length - suffix.length];
    NSRange dot = [stem rangeOfString:@"." options:NSBackwardsSearch];
    if (dot.location == NSNotFound || dot.location == 0) {
        return NO;
    }
    NSString *uuidPart = [stem substringFromIndex:dot.location + 1];
    if (![[NSUUID alloc] initWithUUIDString:uuidPart]) {
        return NO;
    }
    NSString *destination = [[path stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:
            [stem substringToIndex:dot.location]];
    struct stat destinationInfo;
    memset(&destinationInfo, 0, sizeof(destinationInfo));
    if (lstat(destination.fileSystemRepresentation,
              &destinationInfo) != 0 ||
        !S_ISREG(destinationInfo.st_mode)) {
        return NO;
    }
    struct stat info;
    memset(&info, 0, sizeof(info));
    time_t now = time(NULL);
    if (lstat(path.fileSystemRepresentation, &info) != 0 ||
        !S_ISREG(info.st_mode) || info.st_nlink != 1 ||
        info.st_uid != getuid() || info.st_size <= 0 ||
        (destinationInfo.st_dev == info.st_dev &&
         destinationInfo.st_ino == info.st_ino) ||
        (NSTimeInterval)(now - info.st_mtime) < staleAge ||
        (NSTimeInterval)(now - info.st_ctime) < staleAge) {
        return NO;
    }
    if ([suffix isEqualToString:@".signing-quarantine"] &&
        LCUpdaterLateSignerMayStillWrite(destination)) {
        return NO;
    }
    if (infoOut) {
        *infoOut = info;
    }
    return YES;
}

/// Sweep one stale residue file: delete it, never restore
/// it. Restoring when the destination was missing
/// resurrected tweaks the user had deliberately deleted (the
/// rollback outlived the tweak by an hour and then brought
/// it back); a missing destination is indistinguishable from
/// a deleted one, so the sweep must not recreate it. Crash
/// recovery for a live replace is the sign-failure restore
/// in replaceAndSignData, which still has its claim and
/// backup — not this sweep. Fresh residue — a replace/sign
/// possibly still in flight in another process — is never
/// touched (see the age checks above).
static void LCUpdaterSweepStaleReplaceResidueAtPath(NSString *path) {
    NSString *suffix = nil;
    NSTimeInterval staleAge = LCUpdaterRollbackStaleAge;
    if ([path hasSuffix:@".signing-quarantine"]) {
        suffix = @".signing-quarantine";
        staleAge = LCUpdaterQuarantineStaleAge;
    } else if ([path hasSuffix:@".rollback"]) {
        suffix = @".rollback";
    } else if ([path hasSuffix:@".tmp"]) {
        suffix = @".tmp";
    } else {
        return;
    }
    struct stat info;
    memset(&info, 0, sizeof(info));
    if (!LCUpdaterIsStaleReplaceResidueFile(path, suffix,
                                            staleAge, &info)) {
        return;
    }
    // Unlink only the inode just judged stale, through a
    // pinned parent dirfd: re-lstat by path then unlink by
    // path left a window where a swap (or a destination
    // deleted in between, making this residue the only
    // copy) was deleted by name. fstatat + unlinkat on the
    // same dirfd, with the destination's existence
    // rechecked at unlink time, closes both.
    NSString *parent = path.stringByDeletingLastPathComponent;
    NSString *name = path.lastPathComponent;
    NSString *stem = [name substringToIndex:name.length - suffix.length];
    NSRange dot = [stem rangeOfString:@"." options:NSBackwardsSearch];
    NSString *destinationName = dot.location == NSNotFound
        ? nil : [stem substringToIndex:dot.location];
    int dirFd = open(parent.fileSystemRepresentation,
                     O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dirFd < 0) {
        return;
    }
    struct stat now;
    memset(&now, 0, sizeof(now));
    struct stat destinationNow;
    memset(&destinationNow, 0, sizeof(destinationNow));
    BOOL stillStale =
        destinationName.length &&
        fstatat(dirFd, name.fileSystemRepresentation, &now,
                AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(now.st_mode) && now.st_dev == info.st_dev &&
        now.st_ino == info.st_ino && now.st_nlink == 1 &&
        now.st_mtime == info.st_mtime &&
        now.st_ctime == info.st_ctime &&
        now.st_size == info.st_size &&
        fstatat(dirFd, destinationName.fileSystemRepresentation,
                &destinationNow, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(destinationNow.st_mode) &&
        !(destinationNow.st_dev == now.st_dev &&
          destinationNow.st_ino == now.st_ino);
    if (stillStale &&
        unlinkat(dirFd, name.fileSystemRepresentation, 0) == 0) {
        LCUpdaterLog(@"Swept stale replace residue: %@", name);
    }
    close(dirFd);
}

static BOOL LCUpdaterIsReplaceResidueName(NSString *name) {
    return [name hasSuffix:@".rollback"] ||
        [name hasSuffix:@".tmp"] ||
        [name hasSuffix:@".signing-quarantine"];
}

static void LCUpdaterSweepStaleRollbacksInDirectory(NSString *directory,
                                                    BOOL recursive) {
    if (!directory.length) {
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (recursive) {
        NSDirectoryEnumerator<NSString *> *walk =
            [fm enumeratorAtPath:directory];
        for (NSString *relative in walk) {
            // Never descend through a symlinked directory:
            // residue outside the Tweaks root is not ours
            // to sweep, however stale it looks.
            NSString *full = [directory
                stringByAppendingPathComponent:relative];
            struct stat entryInfo;
            if (lstat(full.fileSystemRepresentation,
                      &entryInfo) == 0 &&
                S_ISLNK(entryInfo.st_mode)) {
                [walk skipDescendants];
                continue;
            }
            if (LCUpdaterIsReplaceResidueName(relative)) {
                [candidates addObject:
                    [directory stringByAppendingPathComponent:relative]];
            }
        }
    } else {
        for (NSString *name in
             [fm contentsOfDirectoryAtPath:directory error:nil]) {
            if (LCUpdaterIsReplaceResidueName(name)) {
                [candidates addObject:
                    [directory stringByAppendingPathComponent:name]];
            }
        }
    }
    // Sweep after enumerating: restoring/deleting mid-walk
    // would mutate the directory being enumerated.
    for (NSString *path in candidates) {
        LCUpdaterSweepStaleReplaceResidueAtPath(path);
    }
}

/// Sweep stale residue belonging to one destination (its
/// directory may sit outside the Tweaks roots the startup
/// sweep walks). Called under the caller's install claim for
/// this destination; a quarantine with a live late-signer
/// registry entry is still kept (see the predicate).
static void LCUpdaterSweepStaleRollbacksForDestination(
        NSString *destination) {
    NSString *directory = destination.stringByDeletingLastPathComponent;
    NSString *prefix = [destination.lastPathComponent
        stringByAppendingString:@"."];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *name in
         [fm contentsOfDirectoryAtPath:directory error:nil]) {
        if ([name hasPrefix:prefix] &&
            LCUpdaterIsReplaceResidueName(name)) {
            LCUpdaterSweepStaleReplaceResidueAtPath(
                [directory stringByAppendingPathComponent:name]);
        }
    }
}

@interface LCUpdaterSelfUpdate ()
- (void)fetchReleasesForRepo:(NSString *)repo
                    decision:(BOOL (^ _Nullable)(NSArray<NSDictionary *> *releases))decision
                  completion:(void (^)(NSArray<NSDictionary *> * _Nullable releases, NSError * _Nullable error))completion;
- (void)fetchReleasePageForRepo:(NSString *)repo
                           page:(NSUInteger)page
                    accumulated:(NSMutableArray<NSDictionary *> *)accumulated
                       decision:(BOOL (^ _Nullable)(NSArray<NSDictionary *> *releases))decision
                     completion:(void (^)(NSArray<NSDictionary *> * _Nullable releases, NSError * _Nullable error))completion;
- (void)loadReleasePageForRepo:(NSString *)repo
                          page:(NSUInteger)page
                    completion:(LCUpdaterReleasePageCompletion)completion;
- (LCUpdaterSelfUpdateInfo *)infoFromSelection:(LCUpdaterReleaseSelection *)selection
                              installedVersion:(NSString *)installedVersion;
@end

@implementation LCUpdaterSelfUpdate {
    dispatch_queue_t _queue;
    NSMutableArray *_pending;
    BOOL _checking;
    // Channel the cached _latestInfo was fetched under. An offer from
    // the other channel must never be shown or installed.
    NSInteger _latestInfoChannel;
    BOOL _lastCheckSucceeded;
    NSInteger _lastCheckChannel;
    // Explicit: the custom latestInfo getter stops ivar synthesis.
    LCUpdaterSelfUpdateInfo *_latestInfo;
    // 1.5.7: the download session for an in-flight self-update install,
    // kept until the download finishes (the delegate reports progress).
    NSURLSession *_installSession;
    // Release pagination is shared by every tweak in a bulk check. Cache
    // raw pages (not the selected asset) so callers with different asset
    // names or pagination stop rules still make their own decisions.
    NSMutableDictionary<NSString *, NSDictionary *> *_releasePageCache;
    NSMutableDictionary<NSString *, NSMutableArray<LCUpdaterReleasePageCompletion> *> *_releasePageWaiters;
    // Beta.9 anti-spam: last network attempt (reference-date
    // seconds, 0 = never) for the in-memory check floor, and
    // the last logged result signature/time so an unchanged
    // result does not re-log every check. Queue-confined.
    NSTimeInterval _lastCheckAttemptTime;
    NSString *_lastCheckLogSignature;
    NSTimeInterval _lastCheckLogTime;
    NSTimeInterval _lastCachedNotifyTime;
    NSLock *_stateLock; // A02: guards _latestInfo/_lastCheck* publication
    // Destinations with a replace/sign in flight (guarded by
    // _stateLock): two installs racing one file interleave
    // backup/rename/rollback and can restore stale bytes over
    // the newer install or sign a half-replaced file.
    NSMutableDictionary<NSString *, NSString *> *_installDestinations;
}

+ (instancetype)sharedUpdater {
    static LCUpdaterSelfUpdate *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterSelfUpdate alloc] init];
    });
    return instance;
}

+ (BOOL)isGitHubRateLimited {
    NSDate *until = [self gitHubRateLimitedUntil];
    return until && [[NSDate date] compare:until] == NSOrderedAscending;
}

+ (nullable NSDate *)gitHubRateLimitedUntil {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:LCUpdaterGitHubRateLimitedUntilKey];
    if (![stored isKindOfClass:[NSDate class]]) {
        return nil;
    }
    // Clamp: a far-future stored date (tamper/clock change)
    // must not pause checks forever. Persist the clamped value:
    // returning now+backoff without storing it recomputes the
    // cap from the current time on every read, so the pause
    // would never expire.
    NSDate *cap = [NSDate dateWithTimeIntervalSinceNow:
                       LCUpdaterGitHubRateLimitBackoff];
    if ([(NSDate *)stored compare:cap] == NSOrderedDescending) {
        [[NSUserDefaults standardUserDefaults] setObject:cap
            forKey:LCUpdaterGitHubRateLimitedUntilKey];
        return cap;
    }
    return stored;
}

+ (void)noteGitHubRateLimited {
    [[NSUserDefaults standardUserDefaults] setObject:[NSDate dateWithTimeIntervalSinceNow:LCUpdaterGitHubRateLimitBackoff]
                                              forKey:LCUpdaterGitHubRateLimitedUntilKey];
    LCUpdaterLog(@"GitHub rate limit noted; GitHub checks paused 15 min");
}

+ (NSInteger)gitHubRateLimitMinutes {
    NSDate *until = [self gitHubRateLimitedUntil];
    if (!until) {
        return 15;
    }
    return MAX(1, (NSInteger)ceil([until timeIntervalSinceNow] / 60.0));
}
+ (NSString *)gitHubRateLimitMessage {
    return LCLocalizedFormat(@"GitHub API rate-limited. Minutes until retry: %ld.", (long)[self gitHubRateLimitMinutes]);
}
+ (NSError *)gitHubRateLimitError {
    return LCUpdaterStructuredError(
        @"LCAppUpdater.SelfUpdate", 429,
        @"GitHub API rate-limited. Minutes until retry: %ld.",
        @[@([self gitHubRateLimitMinutes])]);
}

+ (BOOL)responseIndicatesGitHubRateLimit:(NSHTTPURLResponse *)response data:(NSData *)data {
    id json = nil;
    if (data.length) {
        json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    }
    return LCUpdaterResponseIndicatesRateLimit(response, json);
}

- (void)restorePersistedCheckResult {
    NSDictionary *stored = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:kLastPluginCheckResultKey];
    if (!LCSafeBool(stored[@"succeeded"], NO)) {
        return;
    }
    _lastCheckSucceeded = YES;
    _lastCheckChannel = [stored[@"channel"] isKindOfClass:[NSNumber class]]
        ? [stored[@"channel"] integerValue]
        : (LCSafeBool(stored[@"betaChannel"], LCUpdaterBetaChannelEnabled()) ? 1 : 0);
    NSString *version = [stored[@"version"] isKindOfClass:[NSString class]]
        ? stored[@"version"] : nil;
    if (!version.length) {
        return;
    }
    LCUpdaterSelfUpdateInfo *info = [[LCUpdaterSelfUpdateInfo alloc] init];
    info.version = version;
    info.tagName = [stored[@"tagName"] isKindOfClass:[NSString class]]
        ? stored[@"tagName"] : version;
    info.notes = [stored[@"notes"] isKindOfClass:[NSString class]]
        ? stored[@"notes"] : nil;
    NSString *browser = [stored[@"browserDownloadURL"]
        isKindOfClass:[NSString class]] ? stored[@"browserDownloadURL"] : nil;
    NSString *api = [stored[@"apiAssetURL"] isKindOfClass:[NSString class]]
        ? stored[@"apiAssetURL"] : nil;
    info.browserDownloadURL = browser.length
        ? [NSURL URLWithString:browser] : nil;
    info.apiAssetURL = api.length ? [NSURL URLWithString:api] : nil;
    info.size = [stored[@"size"] isKindOfClass:[NSNumber class]]
        ? stored[@"size"] : nil;
    // Malformed stored flag reads as prerelease (safe side).
    info.isPrerelease =
        LCSafeBool(stored[@"isPrerelease"], stored[@"isPrerelease"] != nil);
    info.assetSHA256 = [stored[@"assetSHA256"]
        isKindOfClass:[NSString class]] ? stored[@"assetSHA256"] : nil;
    // A persisted offer is not trusted input: drop download URLs
    // that are not https GitHub hosts and digests that are not
    // well-formed, so a corrupted/tampered defaults entry cannot
    // point the installer at an arbitrary URL.
    for (NSURL *candidate in @[info.browserDownloadURL ?: [NSURL new],
                               info.apiAssetURL ?: [NSURL new]]) {
        NSString *host = candidate.host.lowercaseString;
        BOOL ok = [candidate.scheme.lowercaseString isEqualToString:@"https"] &&
            ([host isEqualToString:@"github.com"] ||
             [host isEqualToString:@"api.github.com"] ||
             [host hasSuffix:@".githubusercontent.com"]);
        if (!ok && candidate == info.browserDownloadURL) {
            info.browserDownloadURL = nil;
        }
        if (!ok && candidate == info.apiAssetURL) {
            info.apiAssetURL = nil;
        }
    }
    if (info.assetSHA256.length != 64 ||
        [info.assetSHA256 rangeOfCharacterFromSet:
            [[NSCharacterSet characterSetWithCharactersInString:
                @"0123456789abcdefABCDEF"] invertedSet]].location != NSNotFound) {
        info.assetSHA256 = nil;
    }
    // Recompute against the now-installed version: the plugin may
    // have been updated since the result was persisted.
    info.isNewer = LCUpdaterSelfUpdateVersionIsNewer(self.installedVersion,
                                              version);
    _latestInfo = info;
    _latestInfoChannel = _lastCheckChannel;
}

- (void)persistCheckResultWithInfo:(LCUpdaterSelfUpdateInfo *)info
                         succeeded:(BOOL)succeeded
                      channel:(NSInteger)channel {
    NSMutableDictionary *stored = [NSMutableDictionary dictionary];
    stored[@"succeeded"] = @(succeeded);
    stored[@"channel"] = @(channel);
    if (succeeded && info.version.length) {
        stored[@"version"] = info.version;
        if (info.tagName.length) { stored[@"tagName"] = info.tagName; }
        if (info.notes.length) { stored[@"notes"] = info.notes; }
        if (info.browserDownloadURL.absoluteString.length) {
            stored[@"browserDownloadURL"] =
                info.browserDownloadURL.absoluteString;
        }
        if (info.apiAssetURL.absoluteString.length) {
            stored[@"apiAssetURL"] = info.apiAssetURL.absoluteString;
        }
        if (info.size) { stored[@"size"] = info.size; }
        stored[@"isPrerelease"] = @(info.isPrerelease);
        if (info.assetSHA256.length) {
            stored[@"assetSHA256"] = info.assetSHA256;
        }
    }
    [[NSUserDefaults standardUserDefaults] setObject:stored
                                              forKey:kLastPluginCheckResultKey];
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.lcappupdater.selfupdate", DISPATCH_QUEUE_SERIAL);
        _pending = [NSMutableArray array];
        _releasePageCache = [NSMutableDictionary dictionary];
        _releasePageWaiters = [NSMutableDictionary dictionary];
        _stateLock = [[NSLock alloc] init];
        _installDestinations = [NSMutableDictionary dictionary];
        [self restorePersistedCheckResult];
        // Crash residue: a replace/sign killed mid-flight
        // leaves a .<UUID>.rollback beside the tweak. Sweep
        // the Tweaks roots off the launch path; only stale
        // files are touched, and they are deleted, never
        // restored (a missing destination may be a tweak the
        // user deleted on purpose).
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_UTILITY, 0), ^{
            LCUpdaterSweepStaleRollbacksInDirectory(
                [LCUpdaterHomePath() stringByAppendingPathComponent:
                    @"Documents/Tweaks"], YES);
            NSString *group = LCUpdaterAppGroupPath();
            if (group.length) {
                LCUpdaterSweepStaleRollbacksInDirectory(
                    [group stringByAppendingPathComponent:
                        @"LiveContainer/Tweaks"], YES);
            }
        });
    }
    return self;
}

- (NSString *)installedVersion {
    return LCUpdaterVersion;
}

- (BOOL)updateCheckInFlight {
    [_stateLock lock]; BOOL v = _checking; [_stateLock unlock]; return v;
}

- (BOOL)lastUpdateCheckSucceeded {
    [_stateLock lock];
    BOOL ok = _lastCheckSucceeded &&
        _lastCheckChannel == LCUpdaterSelfUpdateChannel();
    [_stateLock unlock];
    return ok;
}

- (LCUpdaterSelfUpdateInfo *)latestInfo {
    [_stateLock lock];
    LCUpdaterSelfUpdateInfo *info = _latestInfo;
    BOOL actionable = LCUpdaterOfferIsActionable(info != nil, _latestInfoChannel,
                                     LCUpdaterSelfUpdateChannel(),
                                     _lastCheckSucceeded);
    [_stateLock unlock];
    return actionable ? info : nil;
}

/// 1.5.1 product decision: the self-update repo is FIXED to the default
/// RainHuih/LCAppUpdater and is not changeable in the UI. The getter
/// always returns the default, so a stale custom value saved by an
/// earlier build can never switch the repo; there is no setter and
/// no defaults key. (LCNormalizeRepo is still used by
/// fetchLatestReleaseForRepo: for per-tweak update sources.)
- (NSString *)repositoryFullName {
    return LCUpdaterSelfUpdateDefaultRepo;
}

- (NSString *)installedDylibPath {
    NSString *loaded = nil;
    Dl_info info;
    if (dladdr((const void *)LCUpdaterDataIsMachODylib, &info) && info.dli_fname) {
        loaded = [NSString stringWithUTF8String:info.dli_fname];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *roots = LCUpdaterSelfUpdateTweaksRoots();
    // Strict identity: the loaded image counts only when
    // it is the plugin's own file name (exact, or the
    // importer's "LCAppUpdater (1).dylib") sitting under
    // a host Tweaks root as a regular file. Any path
    // merely containing a /tweaks/ segment — a guest
    // app's container copy — and any LCAppUpdater-prefix
    // name (LCAppUpdaterEvil.dylib) is not the target.
    // The loaded copy still wins over an exact-name
    // candidate: a stale LCAppUpdater.dylib beside the
    // renamed loaded copy must not receive the update
    // while the running copy stays old.
    if (loaded.length &&
        LCUpdaterSelfUpdateDylibNameAllowed(
            loaded.lastPathComponent)) {
        for (NSString *root in roots) {
            // /var vs /private/var spellings of the same
            // container must both match — but a symlinked
            // intermediate directory must not: lexical
            // containment plus a regular leaf used to accept
            // Tweaks/UIAddOns -> guest-container, writing
            // the update outside the root. Require the
            // resolved path to stay under the resolved root
            // AND every component from the root down to be
            // a real directory (checked on whichever
            // spelling lexically contains the loaded path).
            NSString *lexicalRoot = nil;
            if (LCUpdaterSelfUpdatePathIsUnderRoot(loaded, root)) {
                lexicalRoot = root;
            } else if (LCUpdaterSelfUpdatePathIsUnderRoot(
                           loaded,
                           root.stringByResolvingSymlinksInPath)) {
                lexicalRoot = root.stringByResolvingSymlinksInPath;
            }
            if (!lexicalRoot ||
                !LCUpdaterSelfUpdatePathIsUnderRoot(
                    loaded.stringByResolvingSymlinksInPath,
                    root.stringByResolvingSymlinksInPath) ||
                !LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                    loaded, lexicalRoot)) {
                continue;
            }
            struct stat loadedStat;
            if (lstat(loaded.fileSystemRepresentation,
                      &loadedStat) == 0 &&
                S_ISREG(loadedStat.st_mode)) {
                return loaded;
            }
        }
    }
    // UIAddOns exact copy before the legacy root copy:
    // new LC loads UIAddOns only, so with both present
    // (and the loaded-image check above not pinning a
    // renamed copy) the update must land on the copy
    // that will actually load; sibling sync then mirrors
    // it back to the root copy. Symlinks never count.
    for (NSString *root in roots) {
        NSString *addOns = LCUpdaterUIAddOnsTargetPath(root);
        struct stat addOnsStat;
        if (addOns.length &&
            LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                addOns, root) &&
            lstat(addOns.fileSystemRepresentation,
                  &addOnsStat) == 0 &&
            S_ISREG(addOnsStat.st_mode)) {
            return addOns;
        }
    }
    for (NSString *root in roots) {
        NSString *exact = [root stringByAppendingPathComponent:
            @"LCAppUpdater.dylib"];
        struct stat exactStat;
        if (LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                exact, root) &&
            lstat(exact.fileSystemRepresentation, &exactStat) == 0 &&
            S_ISREG(exactStat.st_mode)) {
            return exact;
        }
    }
    // Imported into a Tweaks subfolder or renamed with the
    // duplicate suffix: search both roots recursively,
    // exact name first, then the "(N)" variant in sorted
    // order (enumerator order is arbitrary; the first
    // prefix hit used to win by luck). Symlinks never
    // count: the update must land on a real file inside
    // the root, not through a link to a guest copy.
    NSMutableArray<NSString *> *variants = [NSMutableArray array];
    for (NSString *root in roots) {
        NSDirectoryEnumerator<NSString *> *walk =
            [fm enumeratorAtPath:root];
        for (NSString *relative in walk) {
            NSString *path = [root
                stringByAppendingPathComponent:relative];
            // Do not descend into (or accept candidates
            // under) a symlinked directory.
            struct stat entryStat;
            if (lstat(path.fileSystemRepresentation,
                      &entryStat) == 0 &&
                S_ISLNK(entryStat.st_mode)) {
                [walk skipDescendants];
                continue;
            }
            NSString *name = relative.lastPathComponent;
            if (!LCUpdaterSelfUpdateDylibNameAllowed(name)) {
                continue;
            }
            struct stat candidateStat;
            if (!LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                    path, root) ||
                lstat(path.fileSystemRepresentation,
                      &candidateStat) != 0 ||
                !S_ISREG(candidateStat.st_mode)) {
                continue;
            }
            if ([name isEqualToString:@"LCAppUpdater.dylib"]) {
                return path;
            }
            [variants addObject:path];
        }
    }
    [variants sortUsingSelector:@selector(compare:)];
    return variants.firstObject;
}

/// One redirector per request, carrying a token snapshot: a
/// shared mutable redirector let a concurrent request (or a
/// token edit mid-flight) swap the credential another
/// request's redirect would spend.
- (LCUpdaterAuthRedirector *)authRedirectorWithToken:
        (NSString **)outToken {
    NSString *token = [[LCUpdaterService sharedService] gitHubToken];
    LCUpdaterAuthRedirector *redirector =
        [[LCUpdaterAuthRedirector alloc] init];
    redirector.token = token;
    if (outToken) {
        *outToken = token;
    }
    return redirector;
}

- (NSMutableURLRequest *)requestForURL:(NSURL *)url
                                accept:(NSString *)accept
                                 token:(NSString *)token {
    if (![url isKindOfClass:[NSURL class]]) {
        // requestWithURL:nil throws; a malformed repo/URL
        // upstream must degrade to an error, not a crash.
        return nil;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    [request setValue:accept.length ? accept : @"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [request setValue:@"2022-11-28" forHTTPHeaderField:@"X-GitHub-Api-Version"];
    // The saved GitHub token is only ever sent to api.github.com. Direct
    // and .deb downloads go to arbitrary hosts; attaching the token there
    // would leak it to whoever controls the URL. (The redirect delegate
    // already strips it when leaving api.github.com; this covers the
    // initial request itself.)
    BOOL isGitHubAPI = [url.scheme.lowercaseString isEqualToString:@"https"] &&
                       [url.host.lowercaseString isEqualToString:@"api.github.com"] &&
                       (!url.port || url.port.integerValue == 443);
    if (isGitHubAPI && token.length) {
        [request setValue:[NSString stringWithFormat:@"Bearer %@", token] forHTTPHeaderField:@"Authorization"];
    }
    return request;
}

- (NSString *)messageForStatus:(NSInteger)status tokenPresent:(BOOL)tokenPresent {
    if (status == 401 || status == 403) {
        return tokenPresent ? LCLocalized(@"The GitHub token is invalid or lacks permission. Use a token with Contents: Read access in Settings.") : LCLocalized(@"The repository may be private. Add a GitHub token in Settings.");
    }
    if (status == 404) {
        return LCLocalized(@"No LCAppUpdater update was found. The repository may be private, or the token may not have access. Check the token in Settings > GitHub Access.");
    }
    if (status == 429) {
        return LCLocalized(@"GitHub API rate limit reached. Try again later or add a token.");
    }
    return LCLocalizedFormat(@"Update check failed (HTTP %ld).", (long)status);
}

// .dylib assets of one Release JSON, in API order. Shared by the asset
// picker, the asset resolver and the ambiguity error (1.5.11).
static NSArray<NSDictionary *> *LCUpdaterDylibAssetsInReleaseJSON(NSDictionary *json) {
    NSMutableArray<NSDictionary *> *dylibs = [NSMutableArray array];
    for (NSDictionary *asset in LCSafeArray(json[@"assets"])) {
        if (!LCSafeDictionary(asset)) {
            continue;
        }
        if ([LCSafeString(asset[@"name"]).lowercaseString hasSuffix:@".dylib"]) {
            [dylibs addObject:asset];
        }
    }
    return dylibs;
}

- (LCUpdaterSelfUpdateInfo *)infoFromReleaseJSON:(NSDictionary *)json
                                       assetName:(NSString *)assetName
                              preferredAssetName:(NSString *)preferredAssetName
                                installedVersion:(NSString *)installedVersion {
    if (!LCSafeDictionary(json)) {
        return nil;
    }
    NSString *tag = LCSafeString(json[@"tag_name"]);
    if (tag.length == 0) {
        return nil;
    }
    NSArray<NSDictionary *> *dylibs = LCUpdaterDylibAssetsInReleaseJSON(json);
    // 1.5.11: one repo can hold several tweaks in one Release, so the
    // asset must be resolved in a fixed order — never silently take the
    // first .dylib, which could install the wrong tweak over this one.
    NSDictionary *chosen = nil;
    // 1. Explicit asset name from the update source.
    if (assetName.length) {
        for (NSDictionary *asset in dylibs) {
            if ([LCSafeString(asset[@"name"]) isEqualToString:assetName]) {
                chosen = asset;
                break;
            }
        }
    }
    // 2. The asset named after this tweak's own file (e.g. a repo holding
    // Foo.dylib and Bar.dylib, bound to the installed Foo.dylib).
    if (!chosen && preferredAssetName.length) {
        for (NSDictionary *asset in dylibs) {
            if ([LCSafeString(asset[@"name"]).lowercaseString isEqualToString:preferredAssetName.lowercaseString]) {
                chosen = asset;
                break;
            }
        }
    }
    // 3. The Release holds a single .dylib.
    if (!chosen && dylibs.count == 1) {
        chosen = dylibs.firstObject;
    }
    // 4. Self-update only (preferredAssetName is nil there): the plugin's
    // own dylib, preserving the old behaviour for multi-asset repos.
    if (!chosen && !preferredAssetName.length) {
        for (NSDictionary *asset in dylibs) {
            if ([LCSafeString(asset[@"name"]) isEqualToString:@"LCAppUpdater.dylib"]) {
                chosen = asset;
                break;
            }
        }
    }
    if (!chosen) {
        // No .dylib at all, or several with nothing to disambiguate them.
        return nil;
    }
    LCUpdaterSelfUpdateInfo *info = [[LCUpdaterSelfUpdateInfo alloc] init];
    info.tagName = tag;
    info.version = LCUpdaterSelfUpdateVersionFromTag(tag);
    info.notes = LCSafeString(json[@"body"]);
    info.browserDownloadURL = LCSafeURL(chosen[@"browser_download_url"], nil);
    info.apiAssetURL = LCSafeURL(chosen[@"url"], nil);
    info.size = LCSafeNumber(chosen[@"size"]);
    // GitHub serves a sha256 digest per release asset. The Tweaks check
    // compares it with the recorded payload SHA, so a re-tagged identical
    // asset (common when one repo holds several tweaks) is not reported
    // as an update. Absent on older uploads — then nil, version-only.
    info.assetSHA256 = LCUpdaterAssetSHA256FromDigest(chosen[@"digest"]);
    // An empty installed version means "unknown": the latest Release counts
    // as available and the UI says so instead of claiming an upgrade.
    info.isNewer = LCUpdaterSelfUpdateVersionIsNewer(installedVersion,
                                              info.version);
    info.isPrerelease =
        LCSafeBool(json[@"prerelease"], json[@"prerelease"] != nil);
    return info;
}

/// Log a check result at most once per distinct outcome per
/// 10 minutes: beta.8 diagnostics repeated the same
/// "Plugin update check" line about every second.
- (void)logCheckResult:(NSString *)line signature:(NSString *)signature {
    dispatch_async(_queue, ^{
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if ([signature isEqualToString:self->_lastCheckLogSignature] &&
            now - self->_lastCheckLogTime < 600.0) {
            return;
        }
        self->_lastCheckLogSignature = [signature copy];
        self->_lastCheckLogTime = now;
        LCUpdaterLog(@"%@", line);
    });
}

- (void)checkForUpdateForced:(BOOL)force
                  completion:(void (^)(LCUpdaterSelfUpdateInfo *, NSError *))completion {
    [self checkForUpdateForced:force
                    completion:completion
                  channelRerun:NO];
}

- (void)checkForUpdateForced:(BOOL)force
                  completion:(void (^)(LCUpdaterSelfUpdateInfo *, NSError *))completion
                channelRerun:(BOOL)channelRerun {
    dispatch_async(_queue, ^{
        if (completion) {
            [self->_pending addObject:[completion copy]];
        }
        [self->_stateLock lock];
        BOOL alreadyChecking = self->_checking;
        [self->_stateLock unlock];
        if (alreadyChecking) {
            return;
        }
        // In-memory attempt floor (see
        // LCUpdaterSelfUpdateCheckShouldStart): no trigger
        // path may network-check back-to-back, forced or not.
        // Throttled callers get the cached offer, no log, no
        // notification storm.
        NSTimeInterval attemptNow =
            [NSDate timeIntervalSinceReferenceDate];
        NSTimeInterval sinceAttempt = self->_lastCheckAttemptTime > 0
            ? attemptNow - self->_lastCheckAttemptTime : -1;
        // A channel switch since the last finished check must
        // not take the floor path: it drains every waiter
        // with the cached offer, which latestInfo already
        // withholds as belonging to the old channel, so
        // waiters got (nil, nil) — "no update, no error" —
        // and no check under the new channel ever ran. Treat
        // it like the mid-check channel re-run (one bounded
        // check; its attempt stamp re-arms the floor), but
        // only when a waiter would actually be drained.
        BOOL channelSwitched = self->_pending.count > 0 &&
            self->_lastCheckAttemptTime > 0 &&
            self->_lastCheckChannel != LCUpdaterSelfUpdateChannel();
        if (!LCUpdaterSelfUpdateCheckShouldStart(
                force, completion != nil,
                channelRerun || channelSwitched, sinceAttempt)) {
            LCUpdaterSelfUpdateInfo *cached = self.latestInfo;
            NSArray *blocks = [self->_pending copy];
            [self->_pending removeAllObjects];
            dispatch_async(dispatch_get_main_queue(), ^{
                for (void (^block)(LCUpdaterSelfUpdateInfo *, NSError *) in blocks) {
                    block(cached, nil);
                }
            });
            return;
        }
        // Automatic checks obey the Settings auto-check interval
        // (persisted across launches; manual = never). The leg is
        // stamped below on every network attempt, forced or not.
        if (!force && !LCUpdaterAutoCheckDueForLeg(LCUpdaterAutoCheckLegSelfUpdate)) {
            LCUpdaterSelfUpdateInfo *cached = self.latestInfo;
            NSArray *blocks = [self->_pending copy];
            [self->_pending removeAllObjects];
            // Re-notifying the same cached offer on every
            // automatic call is badge churn, not news: at most
            // once per 10 minutes (a finished check always
            // notifies immediately in finishCheck).
            BOOL notifyCached = cached.isNewer &&
                attemptNow - self->_lastCachedNotifyTime >= 600.0;
            if (notifyCached) {
                self->_lastCachedNotifyTime = attemptNow;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (notifyCached) {
                    [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSelfUpdateDidChangeNotification object:cached];
                }
                for (void (^block)(LCUpdaterSelfUpdateInfo *, NSError *) in blocks) {
                    block(cached, nil);
                }
            });
            return;
        }
        if ([LCUpdaterSelfUpdate isGitHubRateLimited]) {
            // Do not spend a request while the API is paused: answer every
            // waiter with the backoff message instead of hitting GitHub.
            NSArray *blocks = [self->_pending copy];
            [self->_pending removeAllObjects];
            dispatch_async(dispatch_get_main_queue(), ^{
                NSError *rateError = LCUpdateError([LCUpdaterSelfUpdate gitHubRateLimitMessage]);
                for (void (^block)(LCUpdaterSelfUpdateInfo *, NSError *) in blocks) {
                    block(nil, rateError);
                }
            });
            return;
        }
        [self->_stateLock lock];
        self->_checking = YES;
        [self->_stateLock unlock];
        self->_lastCheckAttemptTime =
            [NSDate timeIntervalSinceReferenceDate];
        LCUpdaterAutoCheckMarkChecked(LCUpdaterAutoCheckLegSelfUpdate);
        NSInteger channelAtStart = LCUpdaterSelfUpdateChannel();
        NSString *repo = channelAtStart == 2 ? LCUpdaterDevRepo : self.repositoryFullName;
        if (channelAtStart != 0) {
            // Beta channel: newest by version across stable +
            // prerelease. /releases/latest never returns prereleases.
            // Paginate (100/page, max 5) so a newer beta beyond the
            // first page is never missed.
            [self fetchAllReleasesForRepo:repo page:1 accumulated:[NSMutableArray array]
                               completion:^(id list, NSInteger listStatus, NSError *listError) {
                BOOL token = [[LCUpdaterService sharedService] gitHubToken].length > 0;
                LCUpdaterSelfUpdateInfo *info = nil;
                NSError *err = nil;
                if (listStatus >= 400 || ![list isKindOfClass:[NSArray class]]) {
                    err = listError ?: LCUpdateError([self messageForStatus:listStatus tokenPresent:token]);
                } else {
                    LCUpdaterReleaseSelection *selection =
                        LCUpdaterSelectNewestRelease((NSArray *)list,
                                                     @"LCAppUpdater.dylib", YES);
                    info = selection
                        ? [self infoFromSelection:selection
                                 installedVersion:self.installedVersion] : nil;
                    if (!info) {
                        err = LCUpdateError(LCLocalized(@"The latest version is missing LCAppUpdater.dylib, so it can't be installed right now. Please try again later."));
                    }
                }
                if (info) {
                    [self logCheckResult:[NSString stringWithFormat:
                        @"Plugin update check (beta): %@ (installed %@)",
                        info.isNewer ? [NSString stringWithFormat:@"newer version %@", info.version] : @"up to date",
                        self.installedVersion]
                        signature:[NSString stringWithFormat:@"beta|%@|%d",
                                   info.version, info.isNewer]];
                } else if (err) {
                    [self logCheckResult:[NSString stringWithFormat:
                        @"Plugin update check (beta) failed: %@",
                        LCUpdaterLocalizedErrorMessage(err)]
                        signature:[NSString stringWithFormat:@"beta-err|%@",
                                   LCUpdaterLocalizedErrorMessage(err)]];
                }
                [self finishCheckWithInfo:info error:err channelAtStart:channelAtStart];
            }];
            return;
        }
        NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases/latest", repo]];
        [self fetchJSON:url completion:^(id json, NSInteger status, NSError *error) {
            void (^finish)(LCUpdaterSelfUpdateInfo *, NSError *) = ^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
                if (info) {
                    [self logCheckResult:[NSString stringWithFormat:
                        @"Plugin update check: %@ (installed %@)",
                        info.isNewer ? [NSString stringWithFormat:@"newer version %@", info.version] : @"up to date",
                        self.installedVersion]
                        signature:[NSString stringWithFormat:@"stable|%@|%d",
                                   info.version, info.isNewer]];
                } else if (err) {
                    [self logCheckResult:[NSString stringWithFormat:
                        @"Plugin update check failed: %@",
                        LCUpdaterLocalizedErrorMessage(err)]
                        signature:[NSString stringWithFormat:@"stable-err|%@",
                                   LCUpdaterLocalizedErrorMessage(err)]];
                }
                [self finishCheckWithInfo:info error:err channelAtStart:channelAtStart];
            };
            BOOL token = [[LCUpdaterService sharedService] gitHubToken].length > 0;
            if (error && !json) {
                finish(nil, error);
                return;
            }
            if (status == 404) {
                NSURL *listURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/releases?per_page=8", repo]];
                [self fetchJSON:listURL completion:^(id list, NSInteger listStatus, NSError *listError) {
                    if (listStatus >= 400 || ![list isKindOfClass:[NSArray class]]) {
                        finish(nil, listError ?: LCUpdateError([self messageForStatus:listStatus ?: status tokenPresent:token]));
                        return;
                    }
                    LCUpdaterSelfUpdateInfo *found = nil;
                    for (id rawItem in (NSArray *)list) {
                        // A non-dictionary element must not be
                        // subscripted (unrecognized selector).
                        NSDictionary *item = LCSafeDictionary(rawItem);
                        if (!item) {
                            continue;
                        }
                        if (LCSafeBool(item[@"draft"], item[@"draft"] != nil)) {
                            continue;
                        }
                        if (LCSafeBool(item[@"prerelease"], item[@"prerelease"] != nil)) {
                            continue;
                        }
                        found = [self infoFromReleaseJSON:item assetName:nil preferredAssetName:nil installedVersion:self.installedVersion];
                        if (found) {
                            break;
                        }
                    }
                    if (!found) {
                        finish(nil, LCUpdateError([self messageForStatus:listStatus ?: status tokenPresent:token]));
                        return;
                    }
                    finish(found, nil);
                }];
                return;
            }
            if (status >= 400 || !LCSafeDictionary(json)) {
                finish(nil, LCUpdateError([self messageForStatus:status tokenPresent:token]));
                return;
            }
            LCUpdaterSelfUpdateInfo *info = [self infoFromReleaseJSON:json assetName:nil preferredAssetName:nil installedVersion:self.installedVersion];
            if (!info) {
                finish(nil, LCUpdateError(LCLocalized(@"The latest version is missing LCAppUpdater.dylib, so it can't be installed right now. Please try again later.")));
                return;
            }
            finish(info, nil);
        }];
    });
}

/// Single exit for a self-update check. If the beta channel changed
/// while the check was in flight, the result belongs to the old
/// channel: discard it and re-run once under the new channel, keeping
/// every waiter. A failed check also clears a cached offer fetched
/// under a different channel so it cannot stay installable.
- (void)finishCheckWithInfo:(LCUpdaterSelfUpdateInfo *)info
                      error:(NSError *)err
            channelAtStart:(NSInteger)channelAtStart {
    dispatch_async(_queue, ^{
        [self->_stateLock lock];
        self->_checking = NO;
        if (channelAtStart != LCUpdaterSelfUpdateChannel()) {
            if (self->_latestInfo &&
                self->_latestInfoChannel != LCUpdaterSelfUpdateChannel()) {
                self->_latestInfo = nil;
            }
            // The cached offer may just have been cleared; notify
            // now so badge/banner drop it instead of waiting for
            // the re-run under the new channel to finish.
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSelfUpdateDidChangeNotification object:nil];
            });
            [self->_stateLock unlock];
            [self checkForUpdateForced:YES
                            completion:nil
                          channelRerun:YES];
            return;
        }
        if (info) {
            self->_latestInfo = info;
            self->_latestInfoChannel = channelAtStart;
            self->_lastCheckSucceeded = YES;
            self->_lastCheckChannel = channelAtStart;
            [self persistCheckResultWithInfo:info succeeded:YES
                                 channel:channelAtStart];
        } else {
            // Any failed refresh invalidates the cached offer, even
            // on the same channel: it was not revalidated.
            self->_latestInfo = nil;
            self->_lastCheckSucceeded = NO;
            self->_lastCheckChannel = channelAtStart;
            [self persistCheckResultWithInfo:nil succeeded:NO
                                 channel:channelAtStart];
            // The leg was stamped at attempt time; backdate it so a
            // transient failure (offline at launch) retries after a
            // short delay instead of suppressing automatic checks
            // for the full Settings interval.
            LCUpdaterAutoCheckMarkFailed(LCUpdaterAutoCheckLegSelfUpdate);
            if (err) {
                LCUpdaterLog(@"Plugin update check failed: %@",
                             err.localizedDescription);
            }
        }
        [self->_stateLock unlock];
        NSArray *blocks = [self->_pending copy];
        [self->_pending removeAllObjects];
        dispatch_async(dispatch_get_main_queue(), ^{
            // Always notify, success or failure: a failed check
            // clears the cached offer above, and observers (badge,
            // banner, Settings header) must drop the stale +1 /
            // update row instead of showing it until the next
            // successful check.
            [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterSelfUpdateDidChangeNotification object:info];

            for (void (^block)(LCUpdaterSelfUpdateInfo *, NSError *) in blocks) {
                block(info, err);
            }
        });
    });
}

- (void)fetchAllReleasesForRepo:(NSString *)repo
                           page:(NSInteger)page
                    accumulated:(NSMutableArray *)accumulated
                     completion:(void (^)(id, NSInteger, NSError *))completion {
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
        @"https://api.github.com/repos/%@/releases?per_page=100&page=%ld",
        repo, (long)page]];
    [self fetchJSON:url completion:^(id list, NSInteger status, NSError *error) {
        // Fail-closed: a partial scan must never look complete.
        LCUpdaterPageAction action = LCUpdaterReleasePageAction(
            status, [list isKindOfClass:[NSArray class]],
            [list isKindOfClass:[NSArray class]] ? ((NSArray *)list).count : 0,
            page, 5);
        if (action == LCUpdaterPageActionFail) {
            completion(list, status, error);
            return;
        }
        [accumulated addObjectsFromArray:(NSArray *)list];
        if (action == LCUpdaterPageActionContinue) {
            [self fetchAllReleasesForRepo:repo page:page + 1
                              accumulated:accumulated completion:completion];
            return;
        }
        completion([accumulated copy], status, nil);
    }];
}

- (void)fetchJSON:(NSURL *)url completion:(void (^)(id json, NSInteger status, NSError *error))completion {
    if (![url isKindOfClass:[NSURL class]]) {
        if (completion) {
            completion(nil, 0, LCUpdateError(
                LCLocalized(@"That is not a valid URL.")));
        }
        return;
    }
    NSString *token = nil;
    LCUpdaterAuthRedirector *redirector =
        [self authRedirectorWithToken:&token];
    NSURLRequest *request = [self requestForURL:url
                                         accept:@"application/vnd.github+json"
                                          token:token];
    // Capped streaming like tweak assets: a release page is a
    // few MB at most; an unbounded completion-handler body
    // could OOM the host on a hostile/broken response.
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 30;
    // Idle timeout alone lets a slow-drip body hold the check
    // (and its waiters) open indefinitely under the 32 MB cap.
    config.timeoutIntervalForResource = 120;
    config.HTTPAdditionalHeaders = @{@"User-Agent": [NSString stringWithFormat:@"LCAppUpdater/%@ (LiveContainer; iOS)", LCUpdaterVersion]};
    LCUpdaterCappedDataDelegate *delegate =
        [[LCUpdaterCappedDataDelegate alloc] init];
    delegate.redirector = redirector;
    delegate.data = [NSMutableData data];
    delegate.maxBytes = 32LL * 1024 * 1024;
    __weak LCUpdaterCappedDataDelegate *weakDelegate = delegate;
    delegate.completion = ^(NSData *data, NSInteger status, NSError *error) {
        if (error) {
            completion(nil, status, error);
            return;
        }
        id json = nil;
        if (data.length) {
            json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        }
        // 1.5.16: a 429 is always a rate limit; a 403 only when the
        // response says so (Retry-After header or "rate limit" in the API
        // message) — a plain 403 is usually a private repo or a bad token,
        // which must not pause every check.
        if (status == 429 || (status == 403 && LCUpdaterResponseIndicatesRateLimit(weakDelegate.lastResponse, json))) {
            [LCUpdaterSelfUpdate noteGitHubRateLimited];
        }
        completion(json, status, nil);
    };
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
    [task resume];
}

- (void)downloadDataFromURL:(NSURL *)url
                     accept:(NSString *)accept
                 completion:(void (^)(NSData *, NSInteger, NSError *))completion {
    if (!LCUpdaterInitialDownloadURLAllowed(url)) {
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_DEFAULT, 0), ^{
            if (completion) {
                completion(nil, 0, LCUpdateError(
                    LCLocalized(@"That is not a valid URL.")));
            }
        });
        return;
    }
    NSString *token = nil;
    LCUpdaterAuthRedirector *redirector =
        [self authRedirectorWithToken:&token];
    NSURLRequest *request = [self requestForURL:url
                                         accept:accept
                                          token:token];
    // One-shot capped session: tweak assets are bounded while
    // streaming, not after the whole body lands in RAM. The
    // delegate invalidates the session on completion.
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 30;
    // The 30 s idle timeout alone lets a slow-drip body hold
    // the download (and up to the 272 MB cap in RAM) open
    // indefinitely; bound the whole resource like fetchJSON
    // and the self-update install do.
    config.timeoutIntervalForResource = 600;
    config.HTTPAdditionalHeaders = @{@"User-Agent": [NSString stringWithFormat:@"LCAppUpdater/%@ (LiveContainer; iOS)", LCUpdaterVersion]};
    LCUpdaterCappedDataDelegate *delegate =
        [[LCUpdaterCappedDataDelegate alloc] init];
    delegate.redirector = redirector;
    delegate.data = [NSMutableData data];
    delegate.completion = completion;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
    [task resume];
}

- (void)headRequestForURL:(NSURL *)url
               completion:(void (^)(NSHTTPURLResponse *, NSError *))completion {
    if (!LCUpdaterInitialDownloadURLAllowed(url)) {
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_DEFAULT, 0), ^{
            if (completion) {
                completion(nil, LCUpdateError(
                    LCLocalized(@"That is not a valid URL.")));
            }
        });
        return;
    }
    // requestForURL builds a GET; a HEAD is the same request with the
    // method swapped (same User-Agent, same token rule — the token is only
    // ever attached for api.github.com, never for arbitrary hosts).
    // One-shot session with its own redirector/token snapshot,
    // invalidated when the task finishes.
    NSString *token = nil;
    LCUpdaterAuthRedirector *redirector =
        [self authRedirectorWithToken:&token];
    NSMutableURLRequest *request = [self requestForURL:url
                                                accept:@"*/*"
                                                 token:token];
    request.HTTPMethod = @"HEAD";
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 30;
    config.timeoutIntervalForResource = 120;
    config.HTTPAdditionalHeaders = @{@"User-Agent": [NSString stringWithFormat:@"LCAppUpdater/%@ (LiveContainer; iOS)", LCUpdaterVersion]};
    __block NSURLSession *session = [NSURLSession
        sessionWithConfiguration:config
                        delegate:redirector
                   delegateQueue:nil];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        [session finishTasksAndInvalidate];
        (void)data; // a HEAD has no body by definition
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        if (completion) {
            completion(http, error);
        }
    }];
    [task resume];
}

- (LCUpdaterSelfUpdateInfo *)infoFromSelection:(LCUpdaterReleaseSelection *)selection
                              installedVersion:(NSString *)installedVersion {
    NSDictionary *release = selection.releaseJSON;
    NSDictionary *asset = selection.asset;
    NSString *tag = LCSafeString(release[@"tag_name"]);
    if (tag.length == 0) {
        return nil;
    }
    LCUpdaterSelfUpdateInfo *info = [[LCUpdaterSelfUpdateInfo alloc] init];
    info.tagName = tag;
    info.version = LCUpdaterSelfUpdateVersionFromTag(tag);
    info.notes = LCSafeString(release[@"body"]);
    info.browserDownloadURL = LCSafeURL(asset[@"browser_download_url"], nil);
    info.apiAssetURL = LCSafeURL(asset[@"url"], nil);
    info.size = LCSafeNumber(asset[@"size"]);
    info.assetSHA256 = LCUpdaterAssetSHA256FromDigest(asset[@"digest"]);
    info.isNewer = LCUpdaterSelfUpdateVersionIsNewer(installedVersion,
                                              info.version);
    info.isPrerelease = selection.isPrerelease;
    return info;
}

- (void)fetchReleasesForRepo:(NSString *)repo
                    decision:(BOOL (^)(NSArray<NSDictionary *> *))decision
                  completion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
    NSMutableArray<NSDictionary *> *accumulated = [NSMutableArray array];
    [self fetchReleasePageForRepo:repo
                             page:1
                      accumulated:accumulated
                         decision:decision
                       completion:completion];
}

- (void)fetchReleasePageForRepo:(NSString *)repo
                           page:(NSUInteger)page
                    accumulated:(NSMutableArray<NSDictionary *> *)accumulated
                       decision:(BOOL (^)(NSArray<NSDictionary *> *))decision
                     completion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
    if (page > LCUpdaterReleaseMaxPages) {
        completion([accumulated copy], nil);
        return;
    }
    __weak typeof(self) weakSelf = self;
    [self loadReleasePageForRepo:repo page:page completion:^(NSArray<NSDictionary *> *items, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            completion(nil, LCUpdateError(LCLocalized(@"Update Failed")));
            return;
        }
        if (error) {
            completion(nil, error);
            return;
        }
        [accumulated addObjectsFromArray:items ?: @[]];
        NSArray<NSDictionary *> *snapshot = [accumulated copy];
        // A short PAGE means the history is exhausted. (The
        // accumulated count is never short after a full first
        // page, so testing it paged to the cap every time.)
        BOOL finished = (items ?: @[]).count < LCUpdaterReleasePageSize ||
                        page >= LCUpdaterReleaseMaxPages ||
                        (decision && decision(snapshot));
        if (finished) {
            completion(snapshot, nil);
            return;
        }
        [strongSelf fetchReleasePageForRepo:repo
                                       page:page + 1
                                accumulated:accumulated
                                   decision:decision
                                 completion:completion];
    }];
}

- (NSString *)releasePageCacheKeyForRepo:(NSString *)repo page:(NSUInteger)page {
    NSString *token = [[LCUpdaterService sharedService] gitHubToken] ?: @"";
    NSString *auth = token.length ? LCSHA256Hex(token) : @"anonymous";
    return [NSString stringWithFormat:@"%@|%lu|%@",
            repo.lowercaseString, (unsigned long)page, auth];
}

/// Caller must hold @synchronized(self): the only call site
/// (release-page fetch completion) does. Not self-locking —
/// @synchronized is recursive in ObjC, but the contract stays
/// explicit so a future unlocked caller is a review catch.
- (void)pruneReleasePageCacheLocked {
    NSUInteger totalItems = 0;
    for (NSString *key in _releasePageCache) {
        NSArray *items = _releasePageCache[key][@"items"];
        if ([items isKindOfClass:[NSArray class]]) {
            totalItems += items.count;
        }
    }
    if (_releasePageCache.count <= LCUpdaterReleasePageCacheLimit &&
        totalItems <= LCUpdaterReleasePageCacheItemLimit) {
        return;
    }
    NSDate *now = [NSDate date];
    NSMutableArray<NSString *> *remove = [NSMutableArray array];
    for (NSString *key in _releasePageCache) {
        NSDate *stored = _releasePageCache[key][@"date"];
        if (![stored isKindOfClass:[NSDate class]] ||
            [now timeIntervalSinceDate:stored] > LCUpdaterReleasePageCacheTTL) {
            [remove addObject:key];
        }
    }
    [_releasePageCache removeObjectsForKeys:remove];
    // B08: evict oldest-first by store date (FIFO), never by
    // dictionary enumeration order.
    while (_releasePageCache.count > LCUpdaterReleasePageCacheLimit ||
           totalItems > LCUpdaterReleasePageCacheItemLimit) {
        NSString *oldestKey = nil;
        NSDate *oldestDate = nil;
        for (NSString *key in _releasePageCache) {
            NSDate *stored = _releasePageCache[key][@"date"];
            if (![stored isKindOfClass:[NSDate class]]) {
                oldestKey = key;
                break;
            }
            if (!oldestDate || [stored compare:oldestDate] == NSOrderedAscending) {
                oldestDate = stored;
                oldestKey = key;
            }
        }
        if (!oldestKey) {
            break;
        }
        NSArray *evicted = _releasePageCache[oldestKey][@"items"];
        if ([evicted isKindOfClass:[NSArray class]]) {
            totalItems -= MIN(totalItems, evicted.count);
        }
        [_releasePageCache removeObjectForKey:oldestKey];
    }
}

- (void)loadReleasePageForRepo:(NSString *)repo
                          page:(NSUInteger)page
                    completion:(LCUpdaterReleasePageCompletion)completion {
    NSString *key = [self releasePageCacheKeyForRepo:repo page:page];
    NSArray<NSDictionary *> *cached = nil;
    BOOL isLeader = NO;
    @synchronized (self) {
        NSDictionary *entry = _releasePageCache[key];
        NSDate *stored = entry[@"date"];
        NSArray<NSDictionary *> *items = entry[@"items"];
        if ([stored isKindOfClass:[NSDate class]] &&
            [items isKindOfClass:[NSArray class]] &&
            [[NSDate date] timeIntervalSinceDate:stored] <= LCUpdaterReleasePageCacheTTL) {
            cached = items;
        } else if (entry) {
            [_releasePageCache removeObjectForKey:key];
        }
        if (!cached) {
            NSMutableArray<LCUpdaterReleasePageCompletion> *waiters = _releasePageWaiters[key];
            if (!waiters) {
                waiters = [NSMutableArray array];
                _releasePageWaiters[key] = waiters;
                isLeader = YES;
            }
            if (completion) {
                [waiters addObject:[completion copy]];
            }
        }
    }
    if (cached) {
        if (completion) {
            completion(cached, nil);
        }
        return;
    }
    if (!isLeader) {
        return;
    }

    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:
        @"https://api.github.com/repos/%@/releases?per_page=%lu&page=%lu",
        repo, (unsigned long)LCUpdaterReleasePageSize, (unsigned long)page]];
    __weak typeof(self) weakSelf = self;
    [self fetchJSON:url completion:^(id json, NSInteger status, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        NSMutableArray<NSDictionary *> *items = nil;
        NSError *pageError = nil;
        BOOL token = [[LCUpdaterService sharedService] gitHubToken].length > 0;
        if (error && !json) {
            pageError = error;
        } else if (status >= 400 || ![json isKindOfClass:[NSArray class]]) {
            pageError = LCUpdateError([strongSelf messageForStatus:status tokenPresent:token]);
        } else {
            items = [NSMutableArray array];
            for (id item in (NSArray *)json) {
                if ([item isKindOfClass:[NSDictionary class]]) {
                    [items addObject:(NSDictionary *)item];
                }
            }
        }
        NSArray<LCUpdaterReleasePageCompletion> *waiters = nil;
        @synchronized (strongSelf) {
            waiters = [strongSelf->_releasePageWaiters[key] copy];
            [strongSelf->_releasePageWaiters removeObjectForKey:key];
            if (items) {
                strongSelf->_releasePageCache[key] = @{
                    @"date": [NSDate date],
                    @"items": [items copy],
                };
                [strongSelf pruneReleasePageCacheLocked];
            }
        }
        NSArray<NSDictionary *> *result = items ? [items copy] : nil;
        for (LCUpdaterReleasePageCompletion waiter in waiters) {
            waiter(result, pageError);
        }
    }];
}

- (void)fetchLatestReleaseForRepo:(NSString *)repo
                        assetName:(NSString *)assetName
               preferredAssetName:(NSString *)preferredAssetName
                 installedVersion:(NSString *)installedVersion
                       completion:(void (^)(LCUpdaterSelfUpdateInfo *, NSError *))completion {
    NSString *normalized = LCNormalizeRepo(repo);
    void (^finishOnMain)(LCUpdaterSelfUpdateInfo *, NSError *) = ^(LCUpdaterSelfUpdateInfo *info, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(info, err);
            }
        });
    };
    if (!normalized.length) {
        finishOnMain(nil, LCUpdateError(LCLocalized(
            @"No usable .dylib Release was found.")));
        return;
    }
    __weak typeof(self) weakSelf = self;
    // An explicit .deb asset (unified import, Issue #30) selects
    // that .deb by exact name; every other caller keeps the
    // .dylib resolution below, single-asset fallback included.
    BOOL debAsset = [assetName.lowercaseString hasSuffix:@".deb"];
    BOOL (^stopWhenStableMatch)(NSArray<NSDictionary *> *) = ^BOOL(NSArray<NSDictionary *> *releases) {
        // Do not let the single-asset fallback stop pagination: a page may
        // contain only one distinct .dylib while the tweak's preferred name
        // appears in an older Release on a later page.
        LCUpdaterReleaseSelection *selection = debAsset
            ? LCUpdaterSelectReleaseForTweakAsset(releases, assetName)
            : LCUpdaterSelectReleaseForDylib(
                  releases, assetName, preferredAssetName, NO);
        return selection != nil && !selection.isPrerelease;
    };
    if ([LCUpdaterSelfUpdate isGitHubRateLimited]) {
        finishOnMain(nil, LCUpdateError([LCUpdaterSelfUpdate gitHubRateLimitMessage]));
        return;
    }
    [self fetchReleasesForRepo:normalized decision:stopWhenStableMatch completion:^(NSArray<NSDictionary *> *releases, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) {
            finishOnMain(nil, LCUpdateError(LCLocalized(@"Update Failed")));
            return;
        }
        if (error) {
            finishOnMain(nil, error);
            return;
        }
        LCUpdaterReleaseSelection *selection = debAsset
            ? LCUpdaterSelectReleaseForTweakAsset(releases ?: @[], assetName)
            : LCUpdaterSelectReleaseForDylib(
                  releases ?: @[], assetName, preferredAssetName, YES);
        if (!selection) {
            NSArray<NSString *> *names = debAsset
                ? LCUpdaterTweakAssetNamesInReleases(releases ?: @[])
                : LCUpdaterDylibAssetNamesInReleases(releases ?: @[]);
            NSString *message = nil;
            if (names.count == 0) {
                message = debAsset
                    ? LCLocalized(@"No .dylib or .deb file was found in its recent releases.")
                    : LCLocalized(@"No .dylib file was found in its recent releases.");
            } else if (assetName.length) {
                message = LCLocalizedFormat(
                    @"Recent Releases checked: %lu. Asset %@ not found. Check the asset name or repository.",
                    (unsigned long)(LCUpdaterReleasePageSize * LCUpdaterReleaseMaxPages),
                    assetName);
            } else if (preferredAssetName.length) {
                message = LCLocalizedFormat(
                    @"The Release history contains multiple .dylib files and none named “%@”. Specify the asset name in the update source.",
                    preferredAssetName);
            } else {
                message = LCLocalized(@"The Release history contains multiple .dylib files. Specify the asset name in the update source.");
            }
            finishOnMain(nil, LCUpdateError(message));
            return;
        }
        LCUpdaterSelfUpdateInfo *info = [strongSelf infoFromSelection:selection
                                                    installedVersion:installedVersion];
        if (!info) {
            finishOnMain(nil, LCUpdateError(debAsset
                ? LCLocalized(@"No usable tweak Release was found.")
                : LCLocalized(@"No usable .dylib Release was found.")));
            return;
        }
        finishOnMain(info, nil);
    }];
}

- (void)fetchTweakAssetNamesForRepo:(NSString *)repo
                         completion:(void (^)(NSArray<NSString *> *,
                                              LCUpdaterRepoAssetOptions,
                                              NSError *))completion {
    NSString *normalized = LCNormalizeRepo(repo);
    void (^finishOnMain)(NSArray<NSString *> *,
                         LCUpdaterRepoAssetOptions, NSError *) =
        ^(NSArray<NSString *> *names,
          LCUpdaterRepoAssetOptions assets, NSError *err) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) {
                    completion(names, assets, err);
                }
            });
        };
    if (!normalized.length) {
        finishOnMain(nil, LCUpdaterRepoAssetNone,
                     LCUpdateError(LCLocalized(
                         @"No usable tweak Release was found.")));
        return;
    }
    if ([LCUpdaterSelfUpdate isGitHubRateLimited]) {
        finishOnMain(nil, LCUpdaterRepoAssetNone,
                     LCUpdateError([LCUpdaterSelfUpdate gitHubRateLimitMessage]));
        return;
    }
    // Same bounded window as the Add Source entry: stop at the
    // newest 100 Releases, or as soon as both kinds are seen.
    // (Update checks for a bound tweak keep the deeper scan;
    // only import detection/routing is windowed, so ancient
    // assets cannot pollute the verdict or burn quota.)
    BOOL (^stopAtWindow)(NSArray<NSDictionary *> *) =
        ^BOOL(NSArray<NSDictionary *> *releases) {
            return LCUpdaterRepoImportScanShouldStop(
                LCUpdaterRepoAssetsInReleases(releases),
                releases.count,
                MIN(releases.count, LCUpdaterReleasePageSize),
                LCUpdaterReleasePageSize);
        };
    [self fetchReleasesForRepo:normalized decision:stopAtWindow completion:^(NSArray<NSDictionary *> *releases, NSError *error) {
        if (error) {
            finishOnMain(nil, LCUpdaterRepoAssetNone, error);
            return;
        }
        finishOnMain(LCUpdaterTweakAssetNamesInReleases(releases ?: @[]),
                     LCUpdaterRepoAssetsInReleases(releases ?: @[]),
                     nil);
    }];
}

/// Claim `destination` for an install, resolving symlinks
/// exactly once and returning the resolved path (nil when
/// already claimed). Ownership is a per-claim token stored
/// under both the resolved path and the destination's
/// dev+inode identity: a hardlink alias of the same file
/// collides on the inode key even though its path differs,
/// and release removes only entries still carrying this
/// claim's token — a stale/double release can never drop
/// a later install's claim on the same destination.
/// Re-resolving at release time is likewise avoided: the
/// stored keys are released verbatim, so a symlink
/// repointed mid-install cannot leak the claim.
- (NSString *)beginInstallClaimForDestination:(NSString *)destination
                                        token:(NSString **)outToken {
    if (outToken) { *outToken = nil; }
    if (!destination.length) { return nil; }
    // A destination that lexically sits under a real
    // Tweaks root must not reach outside it through a
    // symlinked intermediate directory: resolving first
    // and operating on the target silently wrote the
    // update into whatever the link pointed at. Generic
    // caller-chosen destinations outside the roots keep
    // the resolve-through-target behavior below.
    for (NSString *root in LCUpdaterSelfUpdateTweaksRoots()) {
        NSString *lexicalRoot = nil;
        if (LCUpdaterSelfUpdatePathIsUnderRoot(destination, root)) {
            lexicalRoot = root;
        } else if (LCUpdaterSelfUpdatePathIsUnderRoot(
                       destination,
                       root.stringByResolvingSymlinksInPath)) {
            lexicalRoot = root.stringByResolvingSymlinksInPath;
        }
        if (lexicalRoot &&
            (!LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                 destination, lexicalRoot) ||
             !LCUpdaterSelfUpdatePathIsUnderRoot(
                 destination.stringByResolvingSymlinksInPath,
                 root.stringByResolvingSymlinksInPath))) {
            LCUpdaterLog(@"Install claim refused: %@ reaches "
                         @"outside the Tweaks root through a "
                         @"symlinked directory",
                         destination.lastPathComponent);
            return nil;
        }
    }
    NSString *key = destination.stringByStandardizingPath
        .stringByResolvingSymlinksInPath;
    NSMutableArray<NSString *> *keys =
        [NSMutableArray arrayWithObject:key];
    struct stat info;
    if (stat(key.fileSystemRepresentation, &info) == 0 &&
        S_ISREG(info.st_mode)) {
        [keys addObject:[NSString stringWithFormat:
            @"inode:%llu:%llu",
            (unsigned long long)info.st_dev,
            (unsigned long long)info.st_ino]];
    }
    NSString *token = NSUUID.UUID.UUIDString;
    [_stateLock lock];
    BOOL busy = NO;
    for (NSString *claimKey in keys) {
        if (_installDestinations[claimKey]) {
            busy = YES;
            break;
        }
    }
    if (!busy) {
        for (NSString *claimKey in keys) {
            _installDestinations[claimKey] = token;
        }
    }
    [_stateLock unlock];
    if (busy) { return nil; }
    if (outToken) { *outToken = token; }
    return key;
}
- (void)endInstallClaim:(NSString *)claimKey
                  token:(NSString *)token {
    if (!claimKey.length || !token.length) { return; }
    [_stateLock lock];
    // Only this claim's own entries: path key plus any
    // inode key carrying the same token.
    for (NSString *key in
         _installDestinations.allKeys) {
        if ([_installDestinations[key]
                isEqualToString:token]) {
            [_installDestinations removeObjectForKey:key];
        }
    }
    [_stateLock unlock];
}

- (void)installInfo:(LCUpdaterSelfUpdateInfo *)info
           progress:(void (^)(int64_t, int64_t))progress
         completion:(void (^)(BOOL, NSString *, BOOL))completion {
    [self installInfo:info reinstall:NO
             progress:progress completion:completion];
}

/// Installs exactly the captured offer; latestInfo is never re-read, so
/// a background check replacing the offer cannot change what installs.
/// Reinstall additionally accepts the same version (never older:
/// a dev build ahead of the latest Release must not downgrade).
- (void)installInfo:(LCUpdaterSelfUpdateInfo *)info
          reinstall:(BOOL)reinstall
           progress:(void (^)(int64_t, int64_t))progress
         completion:(void (^)(BOOL, NSString *, BOOL))completion {
    // Snapshot the offer fields up front: info is a
    // mutable object other holders can still reach, and
    // the digest/version/size judged at completion must
    // be the ones judged here, not whatever the object
    // holds after the download.
    LCUpdaterSelfUpdateInfo *snapshot =
        [[LCUpdaterSelfUpdateInfo alloc] init];
    snapshot.version = info.version;
    snapshot.tagName = info.tagName;
    snapshot.notes = info.notes;
    snapshot.browserDownloadURL = info.browserDownloadURL;
    snapshot.apiAssetURL = info.apiAssetURL;
    snapshot.size = info.size;
    snapshot.isNewer = info.isNewer;
    snapshot.isPrerelease = info.isPrerelease;
    snapshot.assetSHA256 = info.assetSHA256;
    __block NSString *installClaim = nil;
    __block NSString *installClaimToken = nil;
    __block BOOL installReleased = NO;
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        // done can fire from the download queue and the main
        // queue; the token-checked release cannot drop a
        // later install's claim even if this fires twice.
        @synchronized (self) {
            if (installClaim && !installReleased) {
                installReleased = YES;
                [self endInstallClaim:installClaim
                               token:installClaimToken];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message, restart);
            }
        });
    };
    if (!LCUpdaterIsHostUI()) {
        done(NO, LCLocalized(@"Update the tweak from LiveContainer's host UI."), NO);
        return;
    }
    BOOL sameVersion = reinstall && snapshot.version.length &&
        !LCUpdaterSelfUpdateVersionIsNewer(self.installedVersion,
                                           snapshot.version) &&
        !LCUpdaterSelfUpdateVersionIsNewer(snapshot.version,
                                           self.installedVersion);
    if ((!snapshot.isNewer && !sameVersion) ||
        (!snapshot.apiAssetURL && !snapshot.browserDownloadURL)) {
        done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
        return;
    }
    NSString *destination = [self installedDylibPath];
    if (destination.length == 0) {
        done(NO, LCLocalized(@"LCAppUpdater.dylib was not found in Documents/Tweaks. Import it once from the Tweaks page first."), NO);
        return;
    }
    installClaim = [self
        beginInstallClaimForDestination:destination
                                 token:&installClaimToken];
    if (!installClaim) {
        done(NO, LCLocalized(@"Another operation is in progress. Please try again later."), NO);
        return;
    }
    // Operate on the resolved file the claim protects, so a
    // symlink repointed mid-install cannot redirect the
    // replace onto a different (unclaimed) target.
    destination = installClaim;
    Class utils = NSClassFromString(@"LCUtils");
    Class shared = NSClassFromString(@"LCSharedUtils");
    SEL signSel = NULL;
    LCUpdaterSigningReadiness readiness = LCUpdaterSigningReadinessForUtils(utils, shared, &signSel);
    if (readiness == LCUpdaterSigningNoAPI) {
        done(NO, LCLocalized(@"This LiveContainer version does not expose a signing API the plugin can use. Please update LiveContainer and try again."), NO);
        return;
    }
    if (readiness != LCUpdaterSigningReady) {
        done(NO, LCLocalized(@"LiveContainer has no usable signing certificate. Configure a certificate and sign the tweak in Tweaks first. The old plugin was not replaced."), NO);
        return;
    }

    // Mandatory integrity check: a self-update replaces executable
    // code, so an offer without a well-formed GitHub asset digest
    // is never installed (previously the check was skipped when
    // the digest was absent).
    if (!LCUpdaterIsSHA256HexString(snapshot.assetSHA256)) {
        done(NO, LCLocalized(@"The GitHub Release does not provide a SHA-256 digest for this update, so it cannot be verified. Replacement was cancelled."), NO);
        return;
    }
    // A declared size above the Mach-O ceiling can never
    // pass validation; refuse before it can raise the
    // streaming cap (a tampered persisted size otherwise
    // set the download ceiling to itself).
    if (snapshot.size.longLongValue > LCUpdaterMaxMachODylibBytes) {
        done(NO, LCLocalized(@"The download size does not match the GitHub Release metadata. Replacement was cancelled."), NO);
        return;
    }
    // A05: known asset size must fit before downloading; the
    // replace step re-checks for backup+temporary copies.
    if (snapshot.size.longLongValue > 0) {
        int64_t freeBytes = LCUpdaterFreeDiskBytesAtPath(
            destination.stringByDeletingLastPathComponent);
        if (!LCUpdaterFreeSpaceAllowsBytes(freeBytes, freeBytes >= 0,
                                           snapshot.size.longLongValue)) {
            done(NO, LCLocalized(@"Not enough free space to install this update."), NO);
            return;
        }
    }
    // Fresh offers get the same URL boundary persisted ones do:
    // https GitHub hosts only, so a tampered/misparsed release
    // payload cannot point the installer (or its token-bearing
    // redirect chain) at an arbitrary or cleartext URL. The
    // mandatory digest above still gates the bytes themselves.
    // Repo binding (review 2026-12-26): digest+host alone
    // let a tampered persisted offer install ANY GitHub
    // asset with its own self-consistent digest. URLs must
    // belong to the fixed repo for the current channel,
    // prerelease only on beta/dev, isNewer recomputed.
    NSInteger channel = LCUpdaterSelfUpdateChannel();
    {
        NSString *expectedRepo = channel == 2
            ? LCUpdaterDevRepo : LCUpdaterSelfUpdateDefaultRepo;
        // The browser URL is required, not optional: it is the
        // only URL that names the release tag and asset, so it
        // binds the offer's version to the bytes. An api-only
        // offer (persisted copy whose browser URL was dropped
        // as invalid) could point at an old release's asset
        // with a self-consistent digest under a newer version
        // label — a silent downgrade. Fail closed; a recheck
        // restores both URLs.
        // Prerelease by tag shape as well as by flag: a
        // beta tag with isPrerelease mislabelled/tampered
        // to NO must not install on the stable channel.
        BOOL effectivePrerelease = snapshot.isPrerelease ||
            LCUpdaterTagLooksLikePrerelease(snapshot.tagName) ||
            LCUpdaterTagLooksLikePrerelease(snapshot.version);
        BOOL bound = (LCUpdaterSelfUpdateVersionIsNewer(
            self.installedVersion, snapshot.version) || sameVersion) &&
            (!effectivePrerelease || channel > 0) &&
            snapshot.browserDownloadURL != nil;
        for (NSURL *candidate in
             @[snapshot.apiAssetURL ?: [NSURL new],
               snapshot.browserDownloadURL ?: [NSURL new]]) {
            if (!candidate.host.length) {
                // A present-but-hostless URL (file://…/repo/…)
                // used to skip the binding loop entirely,
                // letting the dev channel's api URL install
                // an asset the browser URL never bound to
                // the tag. Only a genuinely absent api URL
                // (the placeholder) may skip.
                if (candidate == snapshot.browserDownloadURL ||
                    candidate == snapshot.apiAssetURL) {
                    bound = NO;
                    break;
                }
                continue;
            }
            if (![candidate.scheme.lowercaseString
                    isEqualToString:@"https"] ||
                (candidate.port &&
                 candidate.port.integerValue != 443) ||
                candidate.user.length || candidate.password.length ||
                candidate.query.length || candidate.fragment.length) {
                bound = NO;
                break;
            }
            // Encoded separators/dot-segments must not smuggle
            // the path out of the bound repo after the prefix
            // check (…/download/%2e%2e%2fOtherRepo/…).
            NSURLComponents *candidateComponents =
                [NSURLComponents componentsWithURL:candidate
                            resolvingAgainstBaseURL:NO];
            NSString *encodedPath =
                candidateComponents.percentEncodedPath
                    .lowercaseString ?: @"";
            if ([encodedPath containsString:@"%2f"] ||
                [encodedPath containsString:@"%5c"] ||
                [encodedPath containsString:@"%2e"] ||
                [encodedPath containsString:@"\\"]) {
                bound = NO;
                break;
            }
            NSString *path = candidate.path ?: @"";
            if ([candidate.host.lowercaseString
                    isEqualToString:@"api.github.com"]) {
                NSString *prefix = [NSString stringWithFormat:
                    @"/repos/%@/releases/assets/", expectedRepo];
                NSString *assetID = [path hasPrefix:prefix]
                    ? [path substringFromIndex:prefix.length] : @"";
                bound = bound && assetID.length &&
                    [assetID rangeOfCharacterFromSet:
                        [[NSCharacterSet decimalDigitCharacterSet]
                            invertedSet]].location == NSNotFound;
            } else if ([candidate.host.lowercaseString
                           isEqualToString:@"github.com"]) {
                // /owner/repo/releases/download/<tag>/LCAppUpdater.dylib
                // with the tag matching the offer: repo prefix
                // alone still allowed any older release.
                NSArray<NSString *> *segments =
                    [path componentsSeparatedByString:@"/"];
                NSArray<NSString *> *repoParts =
                    [expectedRepo componentsSeparatedByString:@"/"];
                NSString *tag = segments.count == 7 ? segments[5] : @"";
                bound = bound && segments.count == 7 &&
                    [segments[1] isEqualToString:repoParts[0]] &&
                    [segments[2] isEqualToString:repoParts[1]] &&
                    [segments[3] isEqualToString:@"releases"] &&
                    [segments[4] isEqualToString:@"download"] &&
                    [segments[6] isEqualToString:@"LCAppUpdater.dylib"] &&
                    tag.length &&
                    // The tag alone binds the bytes: its version
                    // must be exactly the offer's version.
                    // Matching snapshot.tagName as an alternative
                    // let a tampered persisted offer pair
                    // version 9.0.0 with tagName v2.0.0 and
                    // install the old asset (self-consistent
                    // digest) as a silent downgrade — both
                    // fields are equally tamperable.
                    [LCUpdaterSelfUpdateVersionFromTag(tag)
                        isEqualToString:snapshot.version ?: @""];
            } else {
                bound = NO;
            }
            if (!bound) { break; }
        }
        if (!bound) {
            done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
            return;
        }
    }
    // Public channels download through the tag-bound browser
    // URL: the api asset URL names no tag, so preferring it
    // would re-open the old-asset swap the binding just closed
    // (api URL of an old asset + browser URL of the new tag).
    // The private dev repo needs the api URL for token auth;
    // there the browser tag check still binds the offer, and
    // the residual api/browser mismatch needs a tampered
    // defaults entry on the owner's own device.
    NSURL *assetURL = channel == 2 && snapshot.apiAssetURL
        ? snapshot.apiAssetURL
        : snapshot.browserDownloadURL;
    {
        NSString *host = assetURL.host.lowercaseString;
        BOOL githubHost = [host isEqualToString:@"github.com"] ||
            [host isEqualToString:@"api.github.com"] ||
            [host hasSuffix:@".githubusercontent.com"];
        if (![assetURL.scheme.lowercaseString isEqualToString:@"https"] ||
            !githubHost ||
            (assetURL.port && assetURL.port.integerValue != 443)) {
            done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
            return;
        }
    }
    NSString *accept = assetURL == snapshot.apiAssetURL
        ? @"application/octet-stream" : @"*/*";
    NSString *installToken = nil;
    LCUpdaterAuthRedirector *installRedirector =
        [self authRedirectorWithToken:&installToken];
    NSURLRequest *request = [self requestForURL:assetURL
                                         accept:accept
                                          token:installToken];
    // 1.5.7: download task (not a data task) so the UI gets real progress.
    // Same ephemeral config and redirect rules, so the token
    // rule is identical. The session is kept in _installSession until the
    // download finishes, then invalidated (which breaks the
    // session -> delegate -> completion-block -> session retain cycle).
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 30;
    config.timeoutIntervalForResource = 300;
    config.HTTPAdditionalHeaders = @{@"User-Agent": [NSString stringWithFormat:@"LCAppUpdater/%@ (LiveContainer; iOS)", LCUpdaterVersion]};
    LCUpdaterInstallDownloadDelegate *delegate = [[LCUpdaterInstallDownloadDelegate alloc] init];
    delegate.redirector = installRedirector;
    delegate.progress = progress;
    // Declared size is exact for GitHub assets (enforced again
    // after download); undeclared falls back to the 32 MB
    // Mach-O ceiling validation would apply anyway. The
    // declared size never raises the ceiling past that cap.
    delegate.maxBytes = snapshot.size.longLongValue > 0
        ? MIN(snapshot.size.longLongValue, LCUpdaterMaxMachODylibBytes)
        : LCUpdaterMaxMachODylibBytes;
    NSURLSession *downloadSession = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];
    [_stateLock lock];
    _installSession = downloadSession;
    [_stateLock unlock];
    __weak typeof(self) weakSelf = self;
    delegate.completion = ^(NSURL *fileURL, NSHTTPURLResponse *http, NSError *error, BOOL capExceeded) {
        [downloadSession finishTasksAndInvalidate];
        LCUpdaterSelfUpdate *strongSelf = weakSelf;
        void (^cleanup)(void) = ^{
            if (fileURL) {
                [[NSFileManager defaultManager] removeItemAtURL:fileURL error:nil];
            }
        };
        if (!strongSelf) {
            cleanup();
            done(NO, LCLocalized(@"Update Failed"), NO);
            return;
        }
        [strongSelf->_stateLock lock];
        if (strongSelf->_installSession == downloadSession) {
            strongSelf->_installSession = nil;
        }
        [strongSelf->_stateLock unlock];
        NSDictionary *attrs = fileURL
            ? [[NSFileManager defaultManager] attributesOfItemAtPath:fileURL.path error:nil]
            : nil;
        int64_t fileSize = [attrs[NSFileSize] longLongValue];
        if (error || http.statusCode >= 400 || !fileURL || fileSize == 0) {
            cleanup();
            if (capExceeded) {
                done(NO, LCLocalized(@"The download size does not match the GitHub Release metadata. Replacement was cancelled."), NO);
                return;
            }
            BOOL token = [[LCUpdaterService sharedService] gitHubToken].length > 0;
            NSString *message = LCUpdaterLocalizedErrorMessage(error) ?: [strongSelf messageForStatus:http.statusCode tokenPresent:token];
            done(NO, message, NO);
            return;
        }
        // Plain read, not memory-mapped: a concurrent
        // truncation of a mapped file SIGBUSes on access.
        // The download is capped at the 32 MB Mach-O
        // ceiling, so the copy is bounded.
        NSData *downloaded = [NSData
            dataWithContentsOfFile:fileURL.path];
        if (!LCUpdaterDataIsMachODylib(downloaded)) {
            cleanup();
            done(NO, LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer."), NO);
            return;
        }
        if (snapshot.size && snapshot.size.longLongValue > 0 && fileSize != snapshot.size.longLongValue) {
            cleanup();
            done(NO, LCLocalized(@"The download size does not match the GitHub Release metadata. Replacement was cancelled."), NO);
            return;
        }
        NSString *payloadSHA = LCSHA256HexOfFileAtPath(fileURL.path);
        if (!payloadSHA ||
            [payloadSHA caseInsensitiveCompare:snapshot.assetSHA256] != NSOrderedSame) {
            cleanup();
            done(NO, LCLocalized(@"The downloaded file does not match the SHA-256 declared by the GitHub Release. Replacement was cancelled."), NO);
            return;
        }
        if (progress) {
            dispatch_async(dispatch_get_main_queue(), ^{
                progress(fileSize, fileSize);
            });
        }
        NSString *installedVersion = snapshot.version;
        NSString *successMessage = LCLocalizedFormat(@"Updated to %@ and signed successfully. Restart LiveContainer to apply.", installedVersion.length ? installedVersion : LCLocalized(@"new version"));
        [strongSelf replaceAndSignFile:fileURL.path expectedSHA256:snapshot.assetSHA256 destination:destination signer:utils signSelector:signSel successMessage:successMessage needsRestart:YES completion:^(BOOL ok, NSString *message, BOOL restart) {
            cleanup();
            if (ok) {
                [strongSelf->_stateLock lock];
                LCUpdaterSelfUpdateInfo *cached = strongSelf->_latestInfo;
                if (cached == info ||
                    ([cached.version isEqualToString:snapshot.version ?: @""] &&
                     [cached.tagName isEqualToString:snapshot.tagName ?: @""])) {
                    strongSelf->_latestInfo = nil;
                }
                [strongSelf->_stateLock unlock];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [[NSNotificationCenter defaultCenter]
                        postNotificationName:LCUpdaterSelfUpdateDidChangeNotification
                        object:nil];
                });
                [[LCUpdaterTweakManager sharedManager] recordPluginSelfUpdateToVersion:installedVersion
                                                                                 sha256:payloadSHA
                                                                            destination:destination];
            }
            done(ok, message, restart);
        }];
    };
    NSURLSessionDownloadTask *task = [downloadSession downloadTaskWithRequest:request];
    [task resume];
}

- (void)installDylibData:(NSData *)data
           toDestination:(NSString *)destination
            versionLabel:(NSString *)version
            needsRestart:(BOOL)needsRestart
              completion:(void (^)(BOOL, NSString *, BOOL))completion {
    __block NSString *installClaim = nil;
    __block NSString *installClaimToken = nil;
    __block BOOL installReleased = YES; // until claim acquired
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        @synchronized (self) {
            if (!installReleased) {
                installReleased = YES;
                [self endInstallClaim:installClaim
                               token:installClaimToken];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message, restart);
            }
        });
    };
    if (!LCUpdaterIsHostUI()) {
        done(NO, LCLocalized(@"Update the tweak from LiveContainer's host UI."), NO);
        return;
    }
    if (destination.length) {
        installClaim = [self
            beginInstallClaimForDestination:destination
                                     token:&installClaimToken];
        if (!installClaim) {
            done(NO, LCLocalized(@"Another operation is in progress. Please try again later."), NO);
            return;
        }
        // Operate on the resolved file the claim protects
        // (see installInfo).
        destination = installClaim;
    }
    installReleased = NO;
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        done(NO, LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer."), NO);
        return;
    }
    if (!destination.length || ![[NSFileManager defaultManager] fileExistsAtPath:destination]) {
        done(NO, LCLocalized(@"The tweak file to replace was not found."), NO);
        return;
    }
    Class utils = NSClassFromString(@"LCUtils");
    Class shared = NSClassFromString(@"LCSharedUtils");
    SEL signSel = NULL;
    LCUpdaterSigningReadiness readiness = LCUpdaterSigningReadinessForUtils(utils, shared, &signSel);
    if (readiness == LCUpdaterSigningNoAPI) {
        done(NO, LCLocalized(@"This LiveContainer version does not expose a signing API the plugin can use. Please update LiveContainer and try again."), NO);
        return;
    }
    if (readiness != LCUpdaterSigningReady) {
        done(NO, LCLocalized(@"LiveContainer has no usable signing certificate. Configure a certificate and sign the tweak in Tweaks first. The old plugin was not replaced."), NO);
        return;
    }
    NSString *label = version.length ? version : LCLocalized(@"new version");
    NSString *successMessage = needsRestart
        ? LCLocalizedFormat(@"Updated to %@ and signed successfully. Restart LiveContainer to apply.", label)
        : LCLocalizedFormat(@"Updated to %@ and signed. Takes effect the next time the app launches.", label);
    [self replaceAndSign:data destination:destination signer:utils signSelector:signSel successMessage:successMessage needsRestart:needsRestart completion:done];
}

- (void)replaceAndSignFile:(NSString *)filePath
           expectedSHA256:(NSString *)expectedSHA256
               destination:(NSString *)destination
                    signer:(Class)utils
              signSelector:(SEL)signSel
            successMessage:(NSString *)successMessage
              needsRestart:(BOOL)needsRestart
                completion:(void (^)(BOOL, NSString *, BOOL))completion {
    [self replaceAndSignData:nil filePath:filePath expectedSHA256:expectedSHA256 destination:destination
                      signer:utils signSelector:signSel
              successMessage:successMessage needsRestart:needsRestart
                  completion:completion];
}

- (void)replaceAndSign:(NSData *)binary
           destination:(NSString *)destination
                signer:(Class)utils
          signSelector:(SEL)signSel
        successMessage:(NSString *)successMessage
          needsRestart:(BOOL)needsRestart
            completion:(void (^)(BOOL, NSString *, BOOL))completion {
    [self replaceAndSignData:binary filePath:nil expectedSHA256:nil destination:destination
                      signer:utils signSelector:signSel
              successMessage:successMessage needsRestart:needsRestart
                  completion:completion];
}

- (void)replaceAndSignData:(NSData *)binary
                  filePath:(NSString *)filePath
           expectedSHA256:(NSString *)expectedSHA256
               destination:(NSString *)destination
                signer:(Class)utils
          signSelector:(SEL)signSel
        successMessage:(NSString *)successMessage
          needsRestart:(BOOL)needsRestart
            completion:(void (^)(BOOL, NSString *, BOOL))completion {
    // A symlinked destination must be replaced through its
    // target: rename() onto the link itself would fork the
    // tweak (link path gets the new file, target keeps the
    // old bytes, and anything loading via the target never
    // updates). A dangling/non-file target fails closed.
    if (destination.length) {
        struct stat linkInfo;
        if (lstat(destination.fileSystemRepresentation, &linkInfo) == 0 &&
            S_ISLNK(linkInfo.st_mode)) {
            NSString *resolved =
                destination.stringByResolvingSymlinksInPath;
            struct stat targetInfo;
            if (!resolved.length ||
                [resolved isEqualToString:destination] ||
                lstat(resolved.fileSystemRepresentation,
                      &targetInfo) != 0 ||
                !S_ISREG(targetInfo.st_mode)) {
                if (completion) {
                    completion(NO, LCLocalized(@"The tweak file to replace was not found."), NO);
                }
                return;
            }
            destination = resolved;
        }
        // Crash residue from an earlier replace of this file
        // (stale only; a live install's rollback is fresh and
        // the destination claim excludes a same-file race).
        LCUpdaterSweepStaleRollbacksForDestination(destination);
        // A signer that outlived the hard cap for this
        // destination may still reopen it by path; starting
        // another replace now would let its late writes land
        // on the new file. Wait for its callback (which
        // clears the entry) or the 24h expiry.
        if (LCUpdaterLateSignerMayStillWrite(destination)) {
            LCUpdaterLog(@"Replace blocked: late signer may "
                         @"still write %@",
                         destination.lastPathComponent);
            if (completion) {
                completion(NO, LCLocalized(@"A previous signing attempt for this tweak has not finished. Restart LiveContainer or try again later."), NO);
            }
            return;
        }
    }
    // Destination identity captured once: the rename below
    // must replace THIS file. A destination swapped for a
    // symlink or a different inode between claim and rename
    // (another writer, a hardlink alias install) aborts the
    // replace instead of forking onto an unclaimed target.
    struct stat destinationIdentity;
    memset(&destinationIdentity, 0,
           sizeof(destinationIdentity));
    BOOL destinationIdentified =
        destination.length &&
        lstat(destination.fileSystemRepresentation,
              &destinationIdentity) == 0 &&
        S_ISREG(destinationIdentity.st_mode);
    // The tweak's backups stay protected from storage cleanup for
    // the whole replace/sign duration, not just backup creation.
    [[LCUpdaterTweakManager sharedManager]
        beginBackupUseForDestination:destination];
    void (^rawCompletion)(BOOL, NSString *, BOOL) = completion;
    __block BOOL backupUseEnded = NO;
    completion = ^(BOOL ok, NSString *message, BOOL restart) {
        if (!backupUseEnded) {
            backupUseEnded = YES;
            [[LCUpdaterTweakManager sharedManager]
                endBackupUseForDestination:destination];
        }
        if (rawCompletion) {
            rawCompletion(ok, message, restart);
        }
    };
    NSFileManager *fm = [NSFileManager defaultManager];
    // A05: replace stages a rollback copy of the current
    // file, a temporary copy of the new payload, and (below)
    // a persistent backup copy of the current file; all three
    // must fit before anything is touched. The persistent
    // backup dedupes when the newest backup already holds the
    // current bytes, so counting it is conservative in that
    // case — the alternative was passing the precheck and
    // then failing the temporary copy with ENOSPC mid-replace.
    {
        NSDictionary *destAttrs =
            [fm attributesOfItemAtPath:destination error:nil];
        int64_t destSize = [destAttrs[NSFileSize] longLongValue];
        int64_t newSize = filePath.length
            ? [[fm attributesOfItemAtPath:filePath error:nil][NSFileSize]
                  longLongValue]
            : (int64_t)binary.length;
        int64_t needed = (destSize >= 0 && newSize >= 0 &&
                          destSize <= (INT64_MAX - newSize) / 2)
            ? 2 * destSize + newSize
            : INT64_MAX;
        int64_t freeBytes = LCUpdaterFreeDiskBytesAtPath(
            destination.stringByDeletingLastPathComponent);
        if (needed > 0 &&
            !LCUpdaterFreeSpaceAllowsBytes(freeBytes, freeBytes >= 0,
                                           needed)) {
            LCUpdaterLog(@"Replace disk precheck failed: %@ free %lld need %lld",
                         destination.lastPathComponent, freeBytes, needed);
            completion(NO, LCLocalized(@"Not enough free space to install this update."), NO);
            return;
        }
    }
    // 1.5.16: keep a persistent backup (last 3 per tweak) before replacing,
    // so a bad update can be rolled back from the Manage page. Best-effort:
    // a backup failure must never block the update — the transient
    // .rollback copy below is the one the atomic replace depends on.
    [[LCUpdaterTweakManager sharedManager] backupDylibAtDestination:destination];
    NSString *backup = [destination stringByAppendingFormat:@".%@.rollback", NSUUID.UUID.UUIDString];
    NSString *temporary = [destination stringByAppendingFormat:@".%@.tmp", NSUUID.UUID.UUIDString];
    // Rollback identity binding: the backup must provably
    // hold the claimed destination's exact bytes, on a
    // recorded inode, before anything publishes. A copy of
    // a swapped destination (or a torn copy) restored on
    // sign failure would install unknown bytes as "old".
    NSString *destinationSHA = destinationIdentified
        ? LCSHA256HexOfFileAtPath(destination) : nil;
    NSError *ioError = nil;
    if (!destinationSHA.length ||
        ![fm copyItemAtPath:destination toPath:backup error:&ioError]) {
        LCUpdaterLog(@"Replace backup copy failed: %@ error %@",
                     destination.lastPathComponent, ioError);
        [fm removeItemAtPath:backup error:nil];
        completion(NO, LCUpdaterLocalizedErrorMessage(ioError) ?: LCLocalized(@"Unable to back up the current tweak. Update cancelled."), NO);
        return;
    }
    // Sync failure aborts before publish: an unsynced
    // rollback can be zero-length after power loss exactly
    // when it is needed.
    struct stat backupIdentity;
    memset(&backupIdentity, 0, sizeof(backupIdentity));
    struct stat destinationAfterCopy;
    memset(&destinationAfterCopy, 0, sizeof(destinationAfterCopy));
    NSString *backupSHA = LCSHA256HexOfFileAtPath(backup);
    BOOL backupBound =
        LCUpdaterSelfUpdateSyncPath(backup, NO) &&
        lstat(backup.fileSystemRepresentation,
              &backupIdentity) == 0 &&
        S_ISREG(backupIdentity.st_mode) &&
        backupIdentity.st_nlink == 1 &&
        backupIdentity.st_size ==
            destinationIdentity.st_size &&
        backupSHA.length &&
        [backupSHA caseInsensitiveCompare:destinationSHA] ==
            NSOrderedSame &&
        lstat(destination.fileSystemRepresentation,
              &destinationAfterCopy) == 0 &&
        destinationAfterCopy.st_dev ==
            destinationIdentity.st_dev &&
        destinationAfterCopy.st_ino ==
            destinationIdentity.st_ino;
    if (!backupBound) {
        LCUpdaterLog(@"Replace backup verify failed: %@", destination.lastPathComponent);
        [fm removeItemAtPath:backup error:nil];
        completion(NO, LCLocalized(@"Unable to back up the current tweak. Update cancelled."), NO);
        return;
    }
    BOOL staged = filePath.length
        ? [fm copyItemAtPath:filePath toPath:temporary error:&ioError]
        : [binary writeToFile:temporary options:NSDataWritingAtomic error:&ioError];
    if (!staged) {
        LCUpdaterLog(@"Replace stage copy failed: %@ error %@",
                     destination.lastPathComponent, ioError);
        [fm removeItemAtPath:backup error:nil];
        [fm removeItemAtPath:temporary error:nil];
        completion(NO, LCUpdaterLocalizedErrorMessage(ioError) ?: LCLocalized(@"Unable to write the temporary file."), NO);
        return;
    }
    // The staged file must carry the destination's mode: a
    // copy inherits the download's mode (usually 0644), which
    // would silently widen a 0600 destination or drop the
    // executable bit of a 0755 one. A chmod failure aborts
    // before publish, with the old file untouched, instead
    // of installing with the wrong permissions.
    struct stat info;
    memset(&info, 0, sizeof(info));
    if (lstat(destination.fileSystemRepresentation, &info) != 0 ||
        chmod(temporary.fileSystemRepresentation,
              info.st_mode & 0777) != 0) {
        LCUpdaterLog(@"Replace staged chmod failed: %@ errno %d",
                     destination.lastPathComponent, errno);
        [fm removeItemAtPath:temporary error:nil];
        [fm removeItemAtPath:backup error:nil];
        completion(NO, LCLocalized(@"Failed to replace the tweak. The old plugin was not overwritten."), NO);
        return;
    }
    // TOCTOU: the payload was verified at its download path,
    // but the copy into `temporary` is what gets renamed.
    // Re-verify the staged bytes themselves — expected
    // SHA-256 for a downloaded file, exact bytes for an
    // in-memory payload — and require a single-link regular
    // file, so a swap or planted hardlink between verify
    // and copy cannot substitute the installed code.
    struct stat temporaryInfo;
    memset(&temporaryInfo, 0, sizeof(temporaryInfo));
    BOOL stagedVerified =
        lstat(temporary.fileSystemRepresentation,
              &temporaryInfo) == 0 &&
        S_ISREG(temporaryInfo.st_mode) &&
        temporaryInfo.st_nlink == 1;
    if (stagedVerified && expectedSHA256.length) {
        NSString *stagedSHA =
            LCSHA256HexOfFileAtPath(temporary);
        stagedVerified = stagedSHA.length &&
            [stagedSHA caseInsensitiveCompare:
                expectedSHA256] == NSOrderedSame;
    } else if (stagedVerified && binary) {
        // Plain read (see installInfo): mapped access
        // SIGBUSes if the file is truncated under us.
        NSData *stagedData = [NSData
            dataWithContentsOfFile:temporary];
        stagedVerified = [stagedData isEqualToData:binary];
    }
    if (!stagedVerified) {
        LCUpdaterLog(@"Replace staged verify failed: %@ nlink %d size %lld shaExpected %@",
                     destination.lastPathComponent,
                     (int)temporaryInfo.st_nlink,
                     (long long)temporaryInfo.st_size,
                     expectedSHA256.length ? @"yes" : @"no");
        [fm removeItemAtPath:temporary error:nil];
        [fm removeItemAtPath:backup error:nil];
        completion(NO, LCLocalized(@"Failed to replace the tweak. The old plugin was not overwritten."), NO);
        return;
    }
    // Same rpath patch the import path applies, before validation + rename.
    // The patch rewrites bytes after the payload SHA check,
    // so recompute from here: same staged inode, still
    // single-link, valid Mach-O, and a post-patch hash that
    // must still match immediately before the rename. A
    // patch that truncated/corrupted (or a swap during it)
    // must not publish on the pre-patch verification.
    BOOL rpathPatched = LCUpdaterTryPatchRPath(temporary);
    struct stat patchedInfo;
    memset(&patchedInfo, 0, sizeof(patchedInfo));
    NSString *patchedSHA = LCSHA256HexOfFileAtPath(temporary);
    BOOL patchedLstat = lstat(
        temporary.fileSystemRepresentation,
        &patchedInfo) == 0;
    // Plain read, retained through signing for the
    // post-sign content comparison: a mapped copy of the
    // staged inode could SIGBUS if truncated in place
    // during the signing window.
    NSData *patchedData = [NSData
        dataWithContentsOfFile:temporary];
    BOOL patchedMachO = LCUpdaterDataIsMachODylib(patchedData);
    BOOL patchedVerified = rpathPatched && patchedSHA.length &&
        patchedLstat &&
        S_ISREG(patchedInfo.st_mode) &&
        patchedInfo.st_nlink == 1 &&
        patchedInfo.st_dev == temporaryInfo.st_dev &&
        patchedInfo.st_ino == temporaryInfo.st_ino &&
        patchedMachO;
    if (!patchedVerified) {
        // Breakdown, not just the stage name: rpath-verify
        // failed on device 2026-12-27 with no numbers to
        // show which sub-check tripped.
        uint32_t ncmds = 0, sizeofcmds = 0;
        if (patchedData.length >= 32) {
            memcpy(&ncmds,
                   (const unsigned char *)patchedData.bytes + 16,
                   4);
            memcpy(&sizeofcmds,
                   (const unsigned char *)patchedData.bytes + 20,
                   4);
        }
        LCUpdaterLog(
            @"Replace rpath-verify detail: patched %d sha %@ lstat %d "
            @"reg %d nlink %d sameInode %d macho %d "
            @"size %lld->%lld dataLen %lu ncmds %u "
            @"sizeofcmds %u mode %o",
            rpathPatched,
            patchedSHA.length ? @"yes" : @"no", patchedLstat,
            patchedLstat && S_ISREG(patchedInfo.st_mode),
            (int)patchedInfo.st_nlink,
            patchedInfo.st_dev == temporaryInfo.st_dev &&
                patchedInfo.st_ino == temporaryInfo.st_ino,
            patchedMachO,
            (long long)temporaryInfo.st_size,
            (long long)patchedInfo.st_size,
            (unsigned long)patchedData.length,
            ncmds, sizeofcmds,
            (unsigned)(patchedInfo.st_mode & 0777));
    }
    // Destination must still be the claimed inode, and the
    // staged file + its directory durable, immediately
    // before the rename that publishes it. Sync failure
    // aborts: publishing unsynced bytes can resurrect a
    // truncated dylib after power loss (rename atomicity
    // does not cover data durability).
    struct stat destinationNow;
    memset(&destinationNow, 0, sizeof(destinationNow));
    BOOL destinationUnchanged = destinationIdentified &&
        lstat(destination.fileSystemRepresentation,
              &destinationNow) == 0 &&
        S_ISREG(destinationNow.st_mode) &&
        destinationNow.st_dev == destinationIdentity.st_dev &&
        destinationNow.st_ino == destinationIdentity.st_ino;
    BOOL stagedSynced = patchedVerified &&
        LCUpdaterSelfUpdateSyncPath(temporary, NO) &&
        LCUpdaterSelfUpdateSyncPath(
            destination.stringByDeletingLastPathComponent, YES);
    // Final identity recheck after the syncs: the exact
    // post-patch bytes on the exact staged inode, and the
    // destination still the claimed inode.
    struct stat temporaryNow;
    memset(&temporaryNow, 0, sizeof(temporaryNow));
    NSString *temporaryNowSHA = stagedSynced
        ? LCSHA256HexOfFileAtPath(temporary) : nil;
    BOOL temporaryUnchanged = stagedSynced &&
        temporaryNowSHA.length &&
        [temporaryNowSHA caseInsensitiveCompare:patchedSHA] ==
            NSOrderedSame &&
        lstat(temporary.fileSystemRepresentation,
              &temporaryNow) == 0 &&
        S_ISREG(temporaryNow.st_mode) &&
        temporaryNow.st_nlink == 1 &&
        temporaryNow.st_dev == patchedInfo.st_dev &&
        temporaryNow.st_ino == patchedInfo.st_ino &&
        temporaryNow.st_size == patchedInfo.st_size;
    memset(&destinationNow, 0, sizeof(destinationNow));
    destinationUnchanged = destinationUnchanged &&
        lstat(destination.fileSystemRepresentation,
              &destinationNow) == 0 &&
        S_ISREG(destinationNow.st_mode) &&
        destinationNow.st_dev == destinationIdentity.st_dev &&
        destinationNow.st_ino == destinationIdentity.st_ino;
    NSString *replaceStage = nil;
    if (!patchedVerified) {
        replaceStage = @"rpath-verify";
    } else if (!stagedSynced) {
        replaceStage = @"sync";
    } else if (!temporaryUnchanged) {
        replaceStage = @"staged-changed";
    } else if (!destinationUnchanged) {
        replaceStage = @"destination-changed";
    } else if (rename(temporary.fileSystemRepresentation, destination.fileSystemRepresentation) != 0) {
        replaceStage = [NSString stringWithFormat:@"rename errno %d", errno];
    }
    if (replaceStage) {
        LCUpdaterLog(@"Replace failed: %@ stage %@ identified %d",
                     destination.lastPathComponent, replaceStage,
                     destinationIdentified);
        [fm removeItemAtPath:temporary error:nil];
        [fm removeItemAtPath:backup error:nil];
        completion(NO, LCLocalized(@"Failed to replace the tweak. The old plugin was not overwritten."), NO);
        return;
    }
    // Published inode is the staged inode; signing and any
    // restore must act on exactly it.
    struct stat publishedInfo;
    memset(&publishedInfo, 0, sizeof(publishedInfo));
    BOOL publishedBound =
        lstat(destination.fileSystemRepresentation,
              &publishedInfo) == 0 &&
        S_ISREG(publishedInfo.st_mode) &&
        publishedInfo.st_dev == patchedInfo.st_dev &&
        publishedInfo.st_ino == patchedInfo.st_ino;
    if (!publishedBound ||
        !LCUpdaterSelfUpdateSyncPath(
            destination.stringByDeletingLastPathComponent, YES)) {
        // Rename landed but is not durable / not the staged
        // inode: restore the bound rollback instead of
        // reporting (or signing) a publish power loss can
        // truncate or revert under a success message.
        LCUpdaterLog(@"Replace publish not durable: %@ bound %d",
                     destination.lastPathComponent,
                     publishedBound);
        struct stat backupNow;
        memset(&backupNow, 0, sizeof(backupNow));
        BOOL restored = publishedBound &&
            lstat(backup.fileSystemRepresentation,
                  &backupNow) == 0 &&
            backupNow.st_dev == backupIdentity.st_dev &&
            backupNow.st_ino == backupIdentity.st_ino &&
            rename(backup.fileSystemRepresentation,
                   destination.fileSystemRepresentation) == 0;
        // The restore syncs are not decoration: if they fail
        // the old file is back at the destination but power
        // loss can still revert to the unsynced new file, and
        // the report must say so instead of claiming the old
        // plugin was never overwritten. Once the rename
        // landed the backup path no longer exists, so it must
        // not be reported as where the backup remains.
        BOOL restoreDurable = restored &&
            LCUpdaterSelfUpdateSyncPath(destination, NO) &&
            LCUpdaterSelfUpdateSyncPath(
                destination.stringByDeletingLastPathComponent,
                YES);
        if (restoreDurable) {
            completion(NO, LCLocalized(@"Failed to replace the tweak. The old plugin was not overwritten."), NO);
        } else if (restored) {
            LCUpdaterLog(@"Replace restore not durable: %@",
                         destination.lastPathComponent);
            completion(NO, LCLocalized(@"Failed to replace the tweak. The old plugin was restored but could not be synced to disk; it may not survive a power loss."), NO);
        } else {
            completion(NO, LCLocalizedFormat(@"Failed to replace the tweak and rollback did not succeed. Backup remains at: %@", backup), NO);
        }
        return;
    }
    LCUpdaterLog(@"Replace succeeded: %@",
                 destination.lastPathComponent);
    // Bind the parent directory before signing: the host
    // signer writes a temp file and renames it over the
    // destination, so the signed file is a new inode under
    // the same name (device 2026-12-27: inodeBound 0 after
    // a successful signing). Post-signing validation
    // therefore resolves the entry through this fd
    // (fstatat/openat O_NOFOLLOW) and judges path+content,
    // not inode identity with the published staged file.
    __block int parentFd = open(
        destination.stringByDeletingLastPathComponent
            .fileSystemRepresentation,
        O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    void (^closeParentFd)(void) = ^{
        if (parentFd >= 0) {
            close(parentFd);
            parentFd = -1;
        }
    };

    // Signing timeouts. The soft bound decides the outcome
    // (failure + restore) but must not act on it while the
    // signer may still be operating on the destination path:
    // restoring over it and releasing the install claim let
    // the late signer write signed new bytes over the
    // restored old file, or race the next install of the
    // same destination. So the soft timeout only marks the
    // attempt timed out; restore and completion (which is
    // what releases the claim and the backup-use hold) are
    // deferred to the signer callback. Signing one dylib
    // takes seconds; three minutes is generous even with a
    // slow certificate check.
    static const NSTimeInterval LCUpdaterSignSoftTimeout = 180;
    // Hard cap for a signer that never calls back: waiting
    // forever would hold the claim (and the rollback copy)
    // for the life of the process. At the cap the
    // destination is isolated — renamed aside so a signer
    // holding that inode open/mapped no longer writes the
    // live path — before the old file is restored onto the
    // destination as a different inode. Well under the
    // one-hour rollback-stale age, so the sweep cannot
    // delete the backup while this wait is live.
    static const NSTimeInterval LCUpdaterSignHardCap = 15 * 60;
    __block BOOL finished = NO;
    __block BOOL timedOut = NO;
    __block NSString *quarantinePath = nil;
    // Restore the bound backup over the destination and
    // complete as a signing failure. Main queue, finished
    // already set. The backup inode + hash are rechecked
    // first: restoring whatever now sits at the backup
    // name would install unknown bytes as the old plugin.
    void (^restoreAndComplete)(NSError *) = ^(NSError *signError) {
        struct stat backupNow;
        memset(&backupNow, 0, sizeof(backupNow));
        NSString *backupNowSHA = LCSHA256HexOfFileAtPath(backup);
        BOOL backupStillBound =
            lstat(backup.fileSystemRepresentation,
                  &backupNow) == 0 &&
            S_ISREG(backupNow.st_mode) &&
            backupNow.st_nlink == 1 &&
            backupNow.st_dev == backupIdentity.st_dev &&
            backupNow.st_ino == backupIdentity.st_ino &&
            backupNow.st_size == backupIdentity.st_size &&
            backupNowSHA.length &&
            [backupNowSHA caseInsensitiveCompare:
                destinationSHA] == NSOrderedSame;
        BOOL restored = backupStillBound &&
            rename(backup.fileSystemRepresentation,
                   destination.fileSystemRepresentation) == 0;
        BOOL durable = restored &&
            LCUpdaterSelfUpdateSyncPath(destination, NO) &&
            LCUpdaterSelfUpdateSyncPath(
                destination.stringByDeletingLastPathComponent,
                YES);
        if (!restored) {
            // The backup rename never landed, so the backup
            // really is still at its path.
            LCUpdaterLog(@"Signing restore failed: %@ backupBound %d",
                         destination.lastPathComponent,
                         backupStillBound);
            completion(NO, LCLocalizedFormat(@"Automatic signing failed and rollback did not succeed. Backup remains at: %@", backup), NO);
            return;
        }
        if (!durable) {
            // Restored but not synced: the old file is at the
            // destination (the backup path no longer exists),
            // yet power loss can revert it. Report that, not
            // a backup location the user will not find.
            LCUpdaterLog(@"Signing restore not durable: %@",
                         destination.lastPathComponent);
            completion(NO, LCLocalized(@"Automatic signing failed. The old plugin was restored but could not be synced to disk; it may not survive a power loss."), NO);
            return;
        }
        [fm removeItemAtPath:backup error:nil];
        completion(NO, LCLocalizedFormat(@"Automatic signing failed. The old plugin was restored. %@", LCUpdaterLocalizedErrorMessage(signError) ?: LCLocalized(@"Check LiveContainer's signing certificate.")), NO);
    };
    void (^signedResult)(BOOL, NSError *) = ^(BOOL success, NSError *signError) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (finished) {
                // Hard-cap path already completed; the signer
                // is done now, so its quarantined inode can
                // finally go (deleting it at the cap left the
                // signer writing an unlinked file and, worse,
                // free to reopen the restored destination) and
                // the next replace of this destination is no
                // longer blocked by the late-signer registry.
                LCUpdaterClearLateSignerForDestination(destination);
                if (quarantinePath.length) {
                    struct stat quarantineInfo;
                    memset(&quarantineInfo, 0,
                           sizeof(quarantineInfo));
                    if (lstat(quarantinePath.fileSystemRepresentation,
                              &quarantineInfo) == 0 &&
                        quarantineInfo.st_dev ==
                            publishedInfo.st_dev &&
                        quarantineInfo.st_ino ==
                            publishedInfo.st_ino) {
                        unlink(quarantinePath.fileSystemRepresentation);
                        if (!LCUpdaterSelfUpdateSyncPath(
                                destination.stringByDeletingLastPathComponent,
                                YES)) {
                            LCUpdaterLog(@"Quarantine cleanup sync "
                                         @"failed: %@",
                                         destination.lastPathComponent);
                        }
                    } else {
                        // Not the quarantined inode (or already
                        // swept): never unlink by name. Whatever
                        // sits there is left for the stale sweep.
                        LCUpdaterLog(@"Late signer callback: "
                                     @"quarantine inode mismatch "
                                     @"for %@, left for sweep",
                                     destination.lastPathComponent);
                    }
                    quarantinePath = nil;
                }
                closeParentFd();
                return;
            }
            finished = YES;
            if (timedOut) {
                // The signer is done touching the path now,
                // so the deferred restore is safe. The
                // timeout outcome stands even if it
                // eventually succeeded.
                closeParentFd();
                restoreAndComplete(LCUpdateError(LCLocalized(
                    @"Signing did not finish in time.")));
                return;
            }
            // The signer replaces the file (temp + rename),
            // so the signed inode differs from the published
            // staged inode by design; requiring identity
            // rejected every successful signing. Bind by
            // path+content instead: the entry must resolve
            // inside the parent directory captured before
            // signing, be a regular single-link file (no
            // symlink/hardlink swap), and the exact inode
            // opened through the parent fd must be a
            // well-formed Mach-O whose signature page
            // hashes match its bytes. The entry is
            // rechecked after validation so a swap during
            // it cannot borrow the verdict.
            NSString *entryName = destination.lastPathComponent;
            struct stat signedInfo;
            memset(&signedInfo, 0, sizeof(signedInfo));
            struct stat pathInfo;
            memset(&pathInfo, 0, sizeof(pathInfo));
            BOOL entryBound = parentFd >= 0 &&
                fstatat(parentFd,
                        entryName.fileSystemRepresentation,
                        &signedInfo, AT_SYMLINK_NOFOLLOW) == 0 &&
                lstat(destination.fileSystemRepresentation,
                      &pathInfo) == 0 &&
                pathInfo.st_dev == signedInfo.st_dev &&
                pathInfo.st_ino == signedInfo.st_ino;
            BOOL regularFile = entryBound &&
                S_ISREG(signedInfo.st_mode);
            int signedFd = regularFile
                ? openat(parentFd,
                         entryName.fileSystemRepresentation,
                         O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                : -1;
            struct stat openedInfo;
            memset(&openedInfo, 0, sizeof(openedInfo));
            BOOL pathBound = signedFd >= 0 &&
                fstat(signedFd, &openedInfo) == 0 &&
                S_ISREG(openedInfo.st_mode) &&
                openedInfo.st_dev == signedInfo.st_dev &&
                openedInfo.st_ino == signedInfo.st_ino &&
                openedInfo.st_size == signedInfo.st_size;
            NSData *onDisk = nil;
            if (pathBound && openedInfo.st_size > 0 &&
                openedInfo.st_size <=
                    (off_t)LCUpdaterMaxMachODylibBytes) {
                NSMutableData *buffer = [NSMutableData
                    dataWithLength:(NSUInteger)openedInfo.st_size];
                unsigned char *bytes = buffer.mutableBytes;
                NSUInteger filled = 0;
                BOOL readOK = YES;
                while (filled < buffer.length) {
                    ssize_t chunk = pread(
                        signedFd, bytes + filled,
                        buffer.length - filled, (off_t)filled);
                    if (chunk <= 0) {
                        readOK = NO;
                        break;
                    }
                    filled += (NSUInteger)chunk;
                }
                onDisk = readOK ? buffer : nil;
            }
            BOOL machoOK = success && pathBound &&
                LCUpdaterDataIsMachODylib(onDisk);
            BOOL signatureOK = machoOK &&
                LCUpdaterFileDescriptorHasValidDylibCodeSignature(
                    signedFd);
            // Provenance + content binding, slice by slice
            // (thin and fat), all from the one Mach-O
            // parser in LCUpdaterMachO: every arm64
            // slice's LC_UUID must match the staged
            // slice's, and the signed bytes up to the
            // signature blob must equal the staged bytes
            // except the changes signing itself makes
            // (added LC_CODE_SIGNATURE, its fields,
            // __LINKEDIT sizes covering the blob). A
            // non-arm64 slice is byte-identical or, when
            // the signer signed it too, bound the same
            // way. UUID alone was copyable by any writer
            // in the signing window; the old rpath scan
            // also read strings unbounded and passed
            // vacuously when the patch had not landed.
            // Now both exact rpaths must be present in
            // every arm64 slice, staged and signed.
            BOOL provenanceOK = machoOK &&
                LCUpdaterSignedProvenanceOK(patchedData, onDisk);
            BOOL contentOK = machoOK &&
                LCUpdaterMachOSignedContentMatchesStaged(
                    patchedData, onDisk);
            BOOL rpathOK = machoOK &&
                LCUpdaterExactRPathsOK(patchedData, onDisk);
            struct stat validatedInfo;
            memset(&validatedInfo, 0, sizeof(validatedInfo));
            // stillBound also re-reads the validated inode:
            // inode+size alone missed an in-place, same-size
            // edit after validation, which sync/mirror/
            // backup-deletion would then have blessed.
            BOOL rereadOK = NO;
            if (signatureOK && onDisk.length) {
                // Streamed chunk comparison: a second
                // full-size buffer beside onDisk and
                // patchedData was a third <=32MB copy at
                // the jetsam peak.
                unsigned char chunkBuffer[65536];
                const unsigned char *onDiskBytes = onDisk.bytes;
                NSUInteger filled = 0;
                rereadOK = YES;
                while (filled < onDisk.length) {
                    NSUInteger want = MIN(
                        sizeof(chunkBuffer),
                        onDisk.length - filled);
                    ssize_t chunk = pread(
                        signedFd, chunkBuffer, want,
                        (off_t)filled);
                    if (chunk < 0 && errno == EINTR) {
                        continue;
                    }
                    if (chunk <= 0 ||
                        memcmp(chunkBuffer,
                               onDiskBytes + filled,
                               (NSUInteger)chunk) != 0) {
                        rereadOK = NO;
                        break;
                    }
                    filled += (NSUInteger)chunk;
                }
            }
            BOOL stillBound = signatureOK && rereadOK &&
                fstatat(parentFd,
                        entryName.fileSystemRepresentation,
                        &validatedInfo, AT_SYMLINK_NOFOLLOW) == 0 &&
                validatedInfo.st_dev == signedInfo.st_dev &&
                validatedInfo.st_ino == signedInfo.st_ino &&
                validatedInfo.st_size == signedInfo.st_size &&
                validatedInfo.st_nlink == 1;
            BOOL accepted = success && stillBound &&
                provenanceOK && contentOK && rpathOK &&
                LCUpdaterSignedFileAcceptable(
                    pathBound, regularFile,
                    (long long)signedInfo.st_nlink,
                    machoOK, signatureOK);
            // Detail for the next failure, whatever layer it
            // is: sizes around signing, inode change, header
            // shape, segment end vs file size (truncation).
            uint32_t detailNcmds = 0;
            uint32_t detailSizeofcmds = 0;
            uint64_t detailSegmentEnd = 0;
            if (onDisk.length >= 32) {
                const unsigned char *header = onDisk.bytes;
                memcpy(&detailNcmds, header + 16, 4);
                memcpy(&detailSizeofcmds, header + 20, 4);
                NSUInteger cmdOffset = 32;
                NSUInteger commandsEnd =
                    32 + detailSizeofcmds;
                for (uint32_t i = 0;
                     i < detailNcmds &&
                     cmdOffset + 8 <= commandsEnd &&
                     cmdOffset + 8 <= onDisk.length;
                     i++) {
                    uint32_t cmd = 0;
                    uint32_t cmdsize = 0;
                    memcpy(&cmd, header + cmdOffset, 4);
                    memcpy(&cmdsize, header + cmdOffset + 4, 4);
                    if (cmdsize < 8 ||
                        cmdOffset + cmdsize > commandsEnd) {
                        break;
                    }
                    if (cmd == 0x19 && cmdsize >= 72 &&
                        cmdOffset + 56 <= onDisk.length) {
                        uint64_t fileoff = 0;
                        uint64_t filesize = 0;
                        memcpy(&fileoff, header + cmdOffset + 40, 8);
                        memcpy(&filesize, header + cmdOffset + 48, 8);
                        if (fileoff + filesize > detailSegmentEnd) {
                            detailSegmentEnd = fileoff + filesize;
                        }
                    }
                    cmdOffset += cmdsize;
                }
            }
            LCUpdaterLog(@"Signing validation: %@ pathBound %d "
                         @"regular %d nlink %lld macho %d "
                         @"signature %d provenance %d content %d rpath %d stillBound %d "
                         @"inodeChanged %d size %lld->%lld "
                         @"ncmds %u sizeofcmds %u segmentEnd %llu",
                         entryName, pathBound, regularFile,
                         (long long)signedInfo.st_nlink, machoOK,
                         signatureOK, provenanceOK, contentOK,
                         rpathOK,
                         stillBound,
                         signedInfo.st_ino != publishedInfo.st_ino,
                         (long long)publishedInfo.st_size,
                         (long long)signedInfo.st_size,
                         detailNcmds, detailSizeofcmds,
                         (unsigned long long)detailSegmentEnd);
            if (signedFd >= 0) {
                close(signedFd);
            }
            BOOL synced = accepted &&
                LCUpdaterSelfUpdateSyncPath(destination, NO) &&
                LCUpdaterSelfUpdateSyncPath(
                    destination.stringByDeletingLastPathComponent,
                    YES);
            if (synced) {
                // Dual-copy sync (#39): the signed destination
                // is authoritative; mirror it to the sibling
                // location (Tweaks root <-> UIAddOns) so a
                // stale copy never loads after a LiveContainer
                // upgrade/downgrade. Copy of the signed file,
                // no second signing pass. A .disabled sibling
                // is the user's off switch: never resurrect.
                // A missing root sibling is not created (new
                // LC loads UIAddOns only); a missing UIAddOns
                // sibling is created (pre-upgrade migration),
                // unless the tombstone says the user deleted
                // it. A failed mirror is a degraded result:
                // the destination updated, but the stale
                // sibling may load after an LC upgrade/
                // downgrade, so the completion message must
                // say so instead of plain success.
                BOOL siblingSyncFailed = NO;
                if ([destination.lastPathComponent
                        isEqualToString:@"LCAppUpdater.dylib"]) {
                    // Real tweaks root, never derived from the
                    // destination's parent: a global/ or
                    // per-app-folder copy has no sibling, and
                    // inventing one reported a sync that never
                    // reached the real UIAddOns copy. That
                    // case is a degraded result with the
                    // warning below, not silent success.
                    NSString *root =
                        LCUpdaterSelfUpdateRootForDestination(
                            destination);
                    // The root in the spelling that lexically
                    // contains the destination (/var vs
                    // /private/var): RootForDestination
                    // accepts both spellings, but the
                    // sibling derivation and the
                    // no-symlink-components check compare
                    // components lexically, so judging a
                    // resolved-spelling destination against
                    // the unresolved root failed every
                    // component and reported a degraded sync
                    // that never happened.
                    NSString *lexicalRoot = nil;
                    if (root.length &&
                        LCUpdaterSelfUpdatePathIsUnderRoot(
                            destination, root)) {
                        lexicalRoot = root;
                    } else if (root.length &&
                               LCUpdaterSelfUpdatePathIsUnderRoot(
                                   destination,
                                   root.stringByResolvingSymlinksInPath)) {
                        lexicalRoot =
                            root.stringByResolvingSymlinksInPath;
                    }
                    NSString *sibling = lexicalRoot.length
                        ? LCUpdaterUIAddOnsSiblingPath(
                              destination, lexicalRoot)
                        : nil;
                    if (!sibling.length) {
                        siblingSyncFailed = YES;
                        LCUpdaterLog(
                            @"Self-update sibling sync FAILED: "
                            @"destination is not in a Tweaks "
                            @"root or its UIAddOns folder; the "
                            @"other copy was not synced");
                    } else if (!LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                                   destination, lexicalRoot) ||
                               // The UIAddOns directory may
                               // legitimately not exist yet
                               // (created below); when it does
                               // exist it must be a real
                               // directory, and the root itself
                               // always must be.
                               ([fm fileExistsAtPath:
                                     sibling
                                         .stringByDeletingLastPathComponent] &&
                                !LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                                    sibling, lexicalRoot)) ||
                               !LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                                   [lexicalRoot
                                       stringByAppendingPathComponent:
                                       @"LCAppUpdater.dylib"],
                                   lexicalRoot)) {
                        // A symlinked UIAddOns (or root)
                        // directory would mirror the signed
                        // copy outside the Tweaks root;
                        // createDirectory through the link
                        // must not run either.
                        siblingSyncFailed = YES;
                        LCUpdaterLog(
                            @"Self-update sibling sync FAILED: "
                            @"symlinked directory below the "
                            @"Tweaks root");
                    } else {
                        NSString *disabled = [sibling
                            stringByAppendingString:@".disabled"];
                        BOOL siblingExists =
                            [fm fileExistsAtPath:sibling];
                        BOOL siblingIsUIAddOns =
                            LCUpdaterPathIsInUIAddOns(
                                sibling, lexicalRoot);
                        if ([fm fileExistsAtPath:disabled]) {
                            LCUpdaterLog(
                                @"Self-update sibling sync "
                                @"skipped: disabled copy");
                        } else if (siblingIsUIAddOns &&
                                   !siblingExists &&
                                   LCUpdaterUIAddOnsTombstoneExists(
                                       lexicalRoot)) {
                            LCUpdaterLog(
                                @"Self-update sibling sync "
                                @"skipped: tombstone (user "
                                @"deleted UIAddOns copy)");
                        } else if (siblingExists ||
                                   siblingIsUIAddOns) {
                            NSError *mkdirError = nil;
                            // Only the UIAddOns directory itself
                            // may be created, directly under
                            // the verified root — never an
                            // intermediate chain.
                            BOOL dirReady = !siblingIsUIAddOns ||
                                [fm fileExistsAtPath:
                                    sibling
                                        .stringByDeletingLastPathComponent] ||
                                [fm createDirectoryAtPath:
                                    sibling
                                        .stringByDeletingLastPathComponent
                                    withIntermediateDirectories:NO
                                                     attributes:nil
                                                          error:&mkdirError];
                            // Write the validated bytes, never
                            // copy from the destination path:
                            // a destination swapped after
                            // validation would otherwise land
                            // in the sibling first and only
                            // be caught by the SHA check
                            // after — with the bad copy
                            // already in place for an LC
                            // downgrade to load.
                            BOOL mirrored = dirReady &&
                                LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                                    sibling, lexicalRoot) &&
                                LCUpdaterAtomicWriteData(
                                    onDisk, sibling,
                                    signedInfo.st_mode);
                            if (mirrored) {
                                // Bind the mirror to the
                                // validated bytes, not to
                                // whatever the destination
                                // path holds by now.
                                NSString *validatedSHA =
                                    LCSHA256HexOfData(onDisk);
                                NSString *siblingSHA =
                                    LCSHA256HexOfFileAtPath(
                                        sibling);
                                mirrored = validatedSHA.length &&
                                    [validatedSHA
                                        isEqualToString:
                                            siblingSHA];
                            }
                            siblingSyncFailed = !mirrored;
                            LCUpdaterLog(
                                @"Self-update sibling sync %@ "
                                @"-> %@%@",
                                mirrored ? @"copied" : @"FAILED",
                                sibling,
                                mkdirError
                                    ? [NSString stringWithFormat:
                                          @" mkdir %@", mkdirError]
                                    : @"");
                        }
                    }
                }
                // Final content recheck immediately before
                // deleting the rollback: if the destination
                // no longer holds the validated signed
                // bytes (swapped/edited during sync or
                // mirror), restore instead of blessing it
                // and dropping the only way back.
                NSString *finalSHA =
                    LCSHA256HexOfFileAtPath(destination);
                NSString *validatedSHA = LCSHA256HexOfData(onDisk);
                if (!finalSHA.length || !validatedSHA.length ||
                    [finalSHA caseInsensitiveCompare:
                        validatedSHA] != NSOrderedSame) {
                    LCUpdaterLog(
                        @"Signing validation: destination "
                        @"changed after validation for %@; "
                        @"restoring rollback",
                        destination.lastPathComponent);
                    closeParentFd();
                    restoreAndComplete(LCUpdateError(LCLocalized(
                        @"Update Failed")));
                    return;
                }
                [fm removeItemAtPath:backup error:nil];
                closeParentFd();
                completion(YES,
                    siblingSyncFailed
                        ? [NSString stringWithFormat:@"%@ %@",
                              successMessage,
                              LCLocalized(@"Warning: the other plugin copy could not be synced and may be stale after a LiveContainer upgrade or downgrade.")]
                        : successMessage,
                    needsRestart);
                return;
            }
            if (success) {
                LCUpdaterLog(@"Signing reported success but "
                             @"validation failed: %@ pathBound %d "
                             @"macho %d signature %d "
                             @"stillBound %d synced %d",
                             destination.lastPathComponent,
                             pathBound, machoOK, signatureOK,
                             stillBound, synced);
            }
            closeParentFd();
            restoreAndComplete(signError);
        });
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(LCUpdaterSignSoftTimeout *
                                           NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (finished || timedOut) {
            return;
        }
        timedOut = YES;
        LCUpdaterLog(@"Signing %@ did not finish in time; "
                     @"waiting for the signer before restoring",
                     destination.lastPathComponent);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(LCUpdaterSignHardCap *
                                           NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (finished) {
            return;
        }
        finished = YES;
        NSString *quarantine = [destination
            stringByAppendingFormat:@".%@.signing-quarantine",
                                    NSUUID.UUID.UUIDString];
        // Isolate only the published inode, and restore only
        // the bound backup inode: at the cap the signer may
        // have swapped either path, and renaming unknown
        // files into/out of the live path is worse than
        // leaving the backup beside it.
        struct stat destinationAtCap;
        memset(&destinationAtCap, 0, sizeof(destinationAtCap));
        struct stat backupAtCap;
        memset(&backupAtCap, 0, sizeof(backupAtCap));
        // The signer may already have renamed its signed
        // temp over the destination (new inode), so the
        // entry is bound through the parent fd, not by
        // published-inode identity; the backup still is.
        BOOL identitiesBound =
            parentFd >= 0 &&
            fstatat(parentFd,
                    destination.lastPathComponent
                        .fileSystemRepresentation,
                    &destinationAtCap, AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISREG(destinationAtCap.st_mode) &&
            destinationAtCap.st_nlink == 1 &&
            lstat(backup.fileSystemRepresentation,
                  &backupAtCap) == 0 &&
            backupAtCap.st_dev == backupIdentity.st_dev &&
            backupAtCap.st_ino == backupIdentity.st_ino;
        if (!identitiesBound ||
            renameat(parentFd,
                     destination.lastPathComponent
                         .fileSystemRepresentation,
                     parentFd,
                     quarantine.lastPathComponent
                         .fileSystemRepresentation) != 0) {
            // Cannot isolate the path the signer may still
            // hold: do not restore over it. The claim is
            // still released by completion, so register the
            // destination first: the next replace must wait
            // for the late callback instead of racing a
            // signer that may reopen this path.
            LCUpdaterNoteLateSignerForDestination(destination);
            closeParentFd();
            completion(NO, LCLocalizedFormat(@"Automatic signing failed and rollback did not succeed. Backup remains at: %@", backup), NO);
            return;
        }
        quarantinePath = quarantine;
        if (renameat(parentFd,
                     backup.lastPathComponent
                         .fileSystemRepresentation,
                     parentFd,
                     destination.lastPathComponent
                         .fileSystemRepresentation) != 0) {
            // Put the isolated file back rather than leave
            // the destination missing.
            renameat(parentFd,
                     quarantine.lastPathComponent
                         .fileSystemRepresentation,
                     parentFd,
                     destination.lastPathComponent
                         .fileSystemRepresentation);
            quarantinePath = nil;
            LCUpdaterNoteLateSignerForDestination(destination);
            closeParentFd();
            completion(NO, LCLocalizedFormat(@"Automatic signing failed and rollback did not succeed. Backup remains at: %@", backup), NO);
            return;
        }
        // Quarantine stays until the signer callback (see
        // signedResult): deleting it now unlinks the inode
        // the signer may still hold, and nothing then
        // distinguishes its late writes. If the callback
        // never comes, the stale sweep reclaims it after
        // 24h. Sync the restore before reporting it; a sync
        // failure means restored-but-not-durable, and the
        // backup path no longer exists to report.
        BOOL durable =
            LCUpdaterSelfUpdateSyncPath(destination, NO) &&
            LCUpdaterSelfUpdateSyncPath(
                destination.stringByDeletingLastPathComponent,
                YES);
        LCUpdaterNoteLateSignerForDestination(destination);
        closeParentFd();
        completion(NO, durable
            ? LCLocalizedFormat(@"Automatic signing failed. The old plugin was restored. %@", LCLocalized(@"Signing did not finish in time."))
            : LCLocalized(@"Automatic signing failed. The old plugin was restored but could not be synced to disk; it may not survive a power loss."), NO);
    });
    if (!utils || !signSel || ![utils respondsToSelector:signSel]) {
        signedResult(NO, LCUpdateError(LCLocalized(@"LiveContainer's signing API is unavailable.")));
        return;
    }
    struct stat preSignInfo;
    memset(&preSignInfo, 0, sizeof(preSignInfo));
    if (lstat(destination.fileSystemRepresentation,
              &preSignInfo) != 0 ||
        preSignInfo.st_dev != publishedInfo.st_dev ||
        preSignInfo.st_ino != publishedInfo.st_ino) {
        // Swapped between publish and signing: never ask the
        // signer to bless a substitute file.
        signedResult(NO, LCUpdateError(LCLocalized(
            @"Failed to replace the tweak. The old plugin was not overwritten.")));
        return;
    }
    @try {
        ((LCSignFilesImp)objc_msgSend)(utils, signSel, @[[NSURL fileURLWithPath:destination]], signedResult);
    } @catch (NSException *exception) {
        LCUpdaterLog(@"signing API raised %@: %@",
                     exception.name, exception.reason);
        signedResult(NO, LCUpdateError(LCLocalized(@"LiveContainer's signing API raised an exception.")));
    }
}

- (BOOL)restartLiveContainer:(NSError **)error {
    if (!LCUpdaterIsHostUI()) {
        if (error) {
            *error = LCUpdateError(LCLocalized(@"The plugin can only restart from LiveContainer's host UI."));
        }
        return NO;
    }
    Class shared = NSClassFromString(@"LCSharedUtils");
    SEL launcher = NSSelectorFromString(@"launchToGuestAppWithClassicMode:");
    if (!shared || ![shared respondsToSelector:launcher]) {
        if (error) {
            *error = LCUpdateError(LCLocalized(@"This LiveContainer version does not provide an automatic restart API. Remove it from the app switcher and open it again."));
        }
        return NO;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // Snapshot first: the keys below steer the next launch,
    // so a launcher that refuses (or raises) must not leave
    // them rewritten for a restart that never happened.
    NSArray<NSString *> *steeringKeys = @[@"selected",
        @"selectedContainer", @"launchAppUrlScheme",
        @"LCOpenSideStore"];
    NSMutableDictionary<NSString *, id> *previous =
        [NSMutableDictionary dictionary];
    for (NSString *key in steeringKeys) {
        id value = [defaults objectForKey:key];
        if (value) {
            previous[key] = value;
        }
    }
    [defaults setObject:@"ui" forKey:@"selected"];
    [defaults removeObjectForKey:@"selectedContainer"];
    [defaults removeObjectForKey:@"launchAppUrlScheme"];
    [defaults setBool:NO forKey:@"LCOpenSideStore"];
    // Flush before the launcher tears this process down:
    // the steering keys above plus every pending write the
    // restart is meant to apply (LCHiddenTabs from the hide
    // switch, LCAppUpdaterLanguage, feature toggles) live
    // in standardUserDefaults, and the relaunch reads them
    // at startup. -synchronize is deprecated but still the
    // only synchronous flush; a NO is logged, not fatal —
    // refusing to restart would strand the user for a
    // signal cfprefsd does not reliably report.
    if (![defaults synchronize]) {
        LCUpdaterLog(@"Restart: defaults synchronize "
                     @"returned NO");
    }
    // Drain the async log queue (Contents waits behind
    // queued appends) and fsync the log file, so the
    // lines explaining this restart survive it.
    LCUpdaterLog(@"Restarting LiveContainer");
    (void)LCUpdaterLogContents();
    NSString *logPath = LCUpdaterLogFileURL().path;
    if (logPath.length &&
        [[NSFileManager defaultManager]
            fileExistsAtPath:logPath]) {
        (void)LCUpdaterSelfUpdateSyncPath(logPath, NO);
    }
    BOOL accepted = NO;
    @try {
        accepted = ((LCLaunchClassicImp)objc_msgSend)(shared, launcher, NO);
    } @catch (NSException *exception) {
        LCUpdaterLog(@"restart launcher raised %@: %@",
                     exception.name, exception.reason);
        accepted = NO;
    }
    if (!accepted) {
        for (NSString *key in steeringKeys) {
            id value = previous[key];
            if (value) {
                [defaults setObject:value forKey:key];
            } else {
                [defaults removeObjectForKey:key];
            }
        }
        // The pre-launch flush already persisted the
        // steering values; persist the restore too, or a
        // later manual relaunch inherits a restart that
        // never happened.
        [defaults synchronize];
    }
    if (!accepted && error) {
        *error = LCUpdateError(LCLocalized(@"Could not start an automatic restart. Close and reopen LiveContainer manually."));
    }
    return accepted;
}

@end
