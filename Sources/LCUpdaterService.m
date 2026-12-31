// LCAppUpdater — installed apps, JSON / GitHub sources, and install trigger.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterService.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterAutoCheckPolicy.h"
#import "LCUpdaterBatchPolicy.h"
#import "LCUpdaterBrowsePolicy.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterFollowPolicy.h"
#import "LCUpdaterHostAppsPolicy.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterNotifications.h"
#import "LCUpdaterPreferenceStorage.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterReleaseAliasPolicy.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterSnapshotSignature.h"
#import "LCUpdaterSourceDecode.h"
#import "LCUpdaterTargetAdapter.h"
#import "LCUpdaterTokenStore.h"
#import "LCUpdaterUnlockPolicy.h"
#import "LCUpdaterVersionOrder.h"
#import <UIKit/UIKit.h>
#import <errno.h>
#import <objc/message.h>
#import <objc/runtime.h>

NSString * const LCUpdaterSnapshotDidRefreshNotification =
    @"LCUpdaterSnapshotDidRefresh";

/// Refresh strength, weakest first: a stronger request arriving while a
/// weaker build runs schedules one more build at the stronger mode.
typedef NS_ENUM(NSInteger, LCUpdaterRefreshMode) {
    LCUpdaterRefreshModeCacheOnly = 0,
    LCUpdaterRefreshModeIfNeeded = 1,
    LCUpdaterRefreshModeForced = 2,
};

@interface LCUpdaterService ()
@property (atomic, strong, nullable, readwrite) LCUpdaterSnapshot *latestSnapshot;
@property (atomic, assign, readwrite) BOOL refreshInFlight;

// Declared here because the cache fast path (defined near the top) uses
// helpers that are defined further down the file.
- (NSArray<LCSourceApp *> *)appsFromCachedJSONSourceData:(NSData *)data
                                                     url:(NSURL *)url
                                                  status:(LCSourceStatus *)status;
- (NSArray<LCSourceApp *> *)appsFromCachedJSONSourceData:(NSData *)data
                                                     url:(NSURL *)url
                                                 baseURL:(NSURL *)baseURL
                                                  status:(LCSourceStatus *)status;
- (NSURL *)persistedRedirectBaseForCacheURL:(NSURL *)cacheURL
                            configuredURL:(NSURL *)configuredURL;
- (void)removeCacheAndRedirectBaseAtURL:(NSURL *)cacheURL;
- (NSURL *)redirectBaseSidecarURLForCacheURL:(NSURL *)cacheURL;
- (void)persistRedirectBase:(NSURL *)base
              forCacheURL:(NSURL *)cacheURL
                    stamp:(NSDate * _Nullable)stamp;
- (void)prepareStatus:(LCSourceStatus *)status forGitHubRepo:(LCGitHubRepo *)repo;
- (NSDictionary<NSString *, NSString *> *)conditionalHeadersForURL:(NSURL *)url;
- (void)storeValidatorsFromResponse:(NSHTTPURLResponse *)response forURL:(NSURL *)url;
- (NSArray<LCSourceApp *> *)loadJSONSource:(NSURL *)url
                                   status:(LCSourceStatus *)status
                               forcedUDID:(NSString *)forcedUDID
                                 deadline:(NSDate * _Nullable)deadline
                               fetchStart:(NSDate * _Nullable)fetchStart;
- (NSArray<LCSourceApp *> *)loadGitHubRepo:(LCGitHubRepo *)repo
                                  installed:(NSArray<LCInstalledApp *> *)installed
                                    status:(LCSourceStatus *)status
                                  deadline:(NSDate * _Nullable)deadline
                                fetchStart:(NSDate * _Nullable)fetchStart;
- (NSArray<LCSourceApp *> *)applyGitHubReleases:(NSArray *)releases
                                           repo:(LCGitHubRepo *)repo
                                      installed:(NSArray<LCInstalledApp *> *)installed
                                         status:(LCSourceStatus *)status
                                       deadline:(NSDate * _Nullable)deadline
                                     fetchStart:(NSDate * _Nullable)fetchStart
                                        partial:(BOOL * _Nullable)partial;
- (NSArray<LCSourceApp *> *)appsFromSourceJSON:(NSDictionary *)json
                                      baseURL:(NSURL *)baseURL
                                  identityURL:(NSURL *)identityURL
                                       status:(LCSourceStatus *)status
                                     deadline:(NSDate * _Nullable)deadline
                                      partial:(BOOL * _Nullable)partial;
- (NSArray<LCSourceApp *> *)applyGitHubReleases:(NSArray *)releases
                                           repo:(LCGitHubRepo *)repo
                                      installed:(NSArray<LCInstalledApp *> *)installed
                                         status:(LCSourceStatus *)status
                                       deadline:(NSDate * _Nullable)deadline
                                     fetchStart:(NSDate * _Nullable)fetchStart;
- (NSArray<LCSourceApp *> *)appsFromSourceJSON:(NSDictionary *)json
                                      baseURL:(NSURL *)baseURL
                                  identityURL:(NSURL *)identityURL
                                       status:(LCSourceStatus *)status
                                     deadline:(NSDate * _Nullable)deadline;
/// Bounded wait for one shared fetch slot (single-source /
/// unlock loads): NO when the deadline passes first, in
/// which case no slot was acquired and nothing is released.
- (BOOL)acquireFetchSlotUntilDeadline:(NSDate *)deadline;
- (void)releaseFetchSlot;
- (LCUpdaterSnapshot *)buildSnapshotForced:(BOOL)forced
    progress:(void (^ _Nullable)(LCUpdaterSnapshot *partial))progress;
- (LCUpdaterSnapshot *)buildCacheOnlySnapshot;
- (void)noteInstalledReleaseAliasChanged;
- (void)refreshWithMode:(LCUpdaterRefreshMode)mode
             completion:(void (^)(LCUpdaterSnapshot *snapshot))completion;
- (void)runBuildMode:(LCUpdaterRefreshMode)mode;
- (NSURL *)cacheFileURLForJSONSource:(NSURL *)url;
- (NSURL *)cacheFileURLForJSONSource:(NSURL *)url unlocked:(BOOL)unlocked;
- (NSURL *)cacheFileURLForJSONSource:(NSURL *)url
                       unlockedUDID:(NSString *)udid;
- (BOOL)jsonSourceFetchIsUnlocked:(NSURL *)url;
- (NSURL *)cacheFileURLForGitHubRepo:(LCGitHubRepo *)repo;
- (NSString *)healthKeyForJSONURL:(NSURL *)url;
- (NSString *)healthKeyForStatus:(LCSourceStatus *)status;
- (void)migrateJSONSourceArtifactsFromURL:(NSURL *)droppedURL
                                    toURL:(NSURL *)survivorURL;
- (void)removeHealthEntryForKey:(NSString *)key;
/// Still-configured / deletion-tombstone gates for fetch
/// side effects (cache write, health, tweak marker): see
/// the definitions near unlockAuthorizationStillConfigured.
- (BOOL)jsonSourceStillConfigured:(NSURL *)url;
- (BOOL)gitHubRepoStillConfigured:(NSString *)fullName;
- (BOOL)sourceStillConfiguredForStatus:(LCSourceStatus *)status;
- (BOOL)deletionTombstoneBlocksStatus:(LCSourceStatus *)status
                           fetchStart:(NSDate * _Nullable)fetchStart;
- (void)noteSourceDeletionTombstoneForKey:(NSString * _Nullable)key;
- (NSDate * _Nullable)honestRefreshedAtForStatuses:
    (NSArray<LCSourceStatus *> *)statuses;
- (void)runSingleSourceRefreshWithStatus:(LCSourceStatus *)status
                             completions:(NSArray *)completions
                           coalescingKey:(NSString * _Nullable)key;
- (void)refreshAllSettledAttemptsLeft:(NSUInteger)attemptsLeft
                            startedAt:(NSDate *)startedAt
                           completion:(void (^)(LCUpdaterSnapshot *snapshot))completion;
- (BOOL)gitHubSuccessRecordedSince:(NSDate * _Nullable)fetchStart;
- (void)checkReleasesForCandidates:
    (NSArray<LCUpdaterGitHubCandidate *> *)candidates;
@end

static NSString * const kUserAgent = @"LCAppUpdater/1.0 (LiveContainer; iOS)";
/// Some encrypted-source servers answer unrecognized clients with an
/// appstore_v2 rejection token instead of the source. They serve the
/// plaintext (or appstore XOR) payload to esign-ecosystem clients, so
/// a rejected JSON-source fetch is retried once with this UA. Normal
/// sources keep the LCAppUpdater UA; GitHub/API fetches never use it.
static NSString * const kEncryptedSourceUserAgent = @"esign/LCSign/CFNetwork";
static const NSTimeInterval kRequestTimeout = 12.0;
/// One fetch wave's deadline (full build, single-source and
/// unlock loads alike) and the service-wide concurrent-fetch
/// cap the bounded dispatcher and slot waits share.
static const NSTimeInterval kSourceFetchDeadlineInterval = 45.0;
static const NSUInteger kSourceFetchConcurrencyCap = 6; // 64MB fetch cap x6 = 384MB worst-case buffers (was 12 = 768MB; review 2026-12-26)

NSString * const LCUpdaterSourceRefreshIntervalDefaultsKey = @"LCAppUpdaterSourceRefreshInterval";

/// 1.5.16 (item 9): the source-cache TTL is a Settings choice, not a
/// constant any more. 900 / 3600 / 28800 seconds, or 0 for "always
/// refresh" (a TTL of 0 is never fresh, so every check re-fetches). The
/// cache file is shared with LiveContainer's own Sources page (same
/// directory, same file name), so a refresh done on either side counts
/// for both.
NSTimeInterval LCUpdaterSourceCacheTTL(void) {
    NSNumber *stored = LCUpdaterTypedNumber(
        [[NSUserDefaults standardUserDefaults]
            objectForKey:LCUpdaterSourceRefreshIntervalDefaultsKey]);
    if (stored) {
        NSTimeInterval value = [stored doubleValue];
        if (value == 0 || value == 900 || value == 1800 || value == 3600 ||
            value == 10800 || value == 28800) {
            return value;
        }
    }
    return 15 * 60;
}

/// Redirect guard for the shared service session (GitHub search,
/// release checks, token check, GitHub sources, JSON sources): the
/// Authorization header only ever travels to https://api.github.com.
/// NSURLSession's default redirect handling cannot be relied on to
/// strip it cross-host, so — same rule as the self-update and
/// download sessions — keep the original header only when the
/// redirect target is the GitHub API, strip it otherwise. A request
/// that started without Authorization never gains one here.
/// Hard cap for any service fetch body (JSON sources, GitHub
/// API, search). A hostile/broken source must not be able to
/// OOM the host process with a multi-GB "JSON" response.
static const NSUInteger kServiceFetchMaxBytes = 64 * 1024 * 1024;

/// Bounded JSON parse for source payloads. The 64MB byte cap
/// alone does not bound the object graph: 64MB of minimal
/// entries ({"a":0} ~9B) is millions of Foundation objects,
/// and 6 fetch slots parsing at once multiplies the peak.
/// Pre-scan (outside strings) counts containers/separators/
/// depth and rejects past caps before NSJSONSerialization
/// allocates anything; complex payloads additionally parse
/// at most 2-at-a-time, waiting no longer than the caller's
/// deadline.
///
/// Cap calibration: the caps must not reject a legitimate
/// source inside the design bounds (64MB fetch cap, 20k
/// accepted apps, 200 versions/app in conversion). A typical
/// AltStore app with 10 versions carries ~140 separators /
/// ~3KB, so a full 64MB legitimate payload reaches roughly
/// 3M separators and ~250k containers; aggregated sources
/// with long version histories run denser per byte but stay
/// in the same order. The caps below sit several times
/// above that reachable legitimate range and only cut off
/// pathological density (minimal-entry floods) whose object
/// graph would dwarf anything conversion can retain; peak
/// memory for merely-large payloads is controlled by the
/// complexity gate, not by rejecting them. Depth 256 is far
/// above any legitimate source (<10).
static id LCParseJSONDataBounded(NSData *data, NSDate *deadline,
                                 NSError **outError) {
    if (!data.length) {
        return nil;
    }
    const unsigned char *bytes = data.bytes;
    NSUInteger containers = 0, separators = 0;
    NSInteger depth = 0, maxDepth = 0;
    BOOL inString = NO, escaped = NO;
    for (NSUInteger i = 0; i < data.length; i++) {
        unsigned char c = bytes[i];
        if (inString) {
            if (escaped) {
                escaped = NO;
            } else if (c == '\\') {
                escaped = YES;
            } else if (c == '"') {
                inString = NO;
            }
            continue;
        }
        switch (c) {
            case '"': inString = YES; break;
            case '{': case '[':
                containers++;
                if (++depth > maxDepth) maxDepth = depth;
                break;
            case '}': case ']': depth--; break;
            case ',': case ':': separators++; break;
            default: break;
        }
        if (containers > 4000000 || separators > 12000000 ||
            maxDepth > 256) {
            if (outError) {
                *outError = LCUpdaterStructuredError(
                    @"LCAppUpdater", 7,
                    @"Source payload is too complex to parse safely.",
                    nil);
            }
            return nil;
        }
    }
    // Gate on complexity, not bytes alone: a dense payload
    // under any byte threshold ({"a":0} entries at ~9B, or
    // [0,0,...] at ~2B per element) builds as large an
    // object graph as a multi-MB sparse one, and 6 fetch
    // slots must not build 6 such graphs at once. Either
    // signal puts the parse in the 2-slot lane.
    BOOL gated = data.length > 1024 * 1024 ||
        containers > 50000 || separators > 150000;
    static dispatch_semaphore_t parseSlots;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        parseSlots = dispatch_semaphore_create(2);
    });
    if (gated) {
        NSTimeInterval wait = deadline
            ? deadline.timeIntervalSinceNow : 60;
        if (wait <= 0 ||
            dispatch_semaphore_wait(parseSlots,
                dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)(wait * NSEC_PER_SEC))) != 0) {
            if (outError) {
                *outError = LCUpdaterStructuredError(
                    @"LCAppUpdater", 8,
                    @"Source refresh timed out", nil);
            }
            return nil;
        }
    }
    id json = [NSJSONSerialization JSONObjectWithData:data
                                              options:0
                                                error:outError];
    if (gated) {
        dispatch_semaphore_signal(parseSlots);
    }
    return json;
}


/// Cache files live in shared storage; never read an unbounded
/// one into memory. Oversized cache = cache miss.
static NSData *LCReadCacheDataCapped(NSURL *url) {
    if (!url) {
        return nil;
    }
    NSNumber *size = nil;
    [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    if (size && size.unsignedLongLongValue > kServiceFetchMaxBytes) {
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfURL:url];
    return data.length <= kServiceFetchMaxBytes ? data : nil;
}

@interface LCUpdaterServiceRedirector : NSObject <NSURLSessionDataDelegate>
/// Register a capped-fetch completion for a task created with
/// dataTaskWithRequest: (no completion handler). The block
/// fires exactly once, on the session delegate queue.
- (void)trackTask:(NSURLSessionDataTask *)task
       completion:(void (^)(NSData * _Nullable, NSURLResponse * _Nullable, NSError * _Nullable))completion;
@end

@implementation LCUpdaterServiceRedirector {
    NSMutableDictionary<NSNumber *, NSMutableData *> *_buffers;
    NSMutableDictionary<NSNumber *, id> *_completions;
    NSMutableDictionary<NSNumber *, NSURLResponse *> *_responses;
    NSLock *_lock;
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _buffers = [NSMutableDictionary dictionary];
        _completions = [NSMutableDictionary dictionary];
        _responses = [NSMutableDictionary dictionary];
        _lock = [[NSLock alloc] init];
    }
    return self;
}
- (void)trackTask:(NSURLSessionDataTask *)task
       completion:(void (^)(NSData * _Nullable, NSURLResponse * _Nullable, NSError * _Nullable))completion {
    [_lock lock];
    _buffers[@(task.taskIdentifier)] = [NSMutableData data];
    _completions[@(task.taskIdentifier)] = [completion copy];
    [_lock unlock];
}
- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    [_lock lock];
    BOOL tracked = _completions[@(dataTask.taskIdentifier)] != nil;
    if (tracked) {
        _responses[@(dataTask.taskIdentifier)] = response;
    }
    [_lock unlock];
    BOOL tooBig = response.expectedContentLength > (int64_t)kServiceFetchMaxBytes;
    completionHandler(tracked && tooBig
        ? NSURLSessionResponseCancel : NSURLSessionResponseAllow);
}
- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    [_lock lock];
    NSMutableData *buffer = _buffers[@(dataTask.taskIdentifier)];
    BOOL overflow = buffer && buffer.length + data.length > kServiceFetchMaxBytes;
    if (buffer && !overflow) {
        [buffer appendData:data];
    }
    [_lock unlock];
    if (overflow) {
        [dataTask cancel];
    }
}
- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    [_lock lock];
    NSNumber *key = @(task.taskIdentifier);
    void (^completion)(NSData *, NSURLResponse *, NSError *) = _completions[key];
    NSMutableData *buffer = _buffers[key];
    NSURLResponse *response = _responses[key] ?: task.response;
    [_completions removeObjectForKey:key];
    [_buffers removeObjectForKey:key];
    [_responses removeObjectForKey:key];
    [_lock unlock];
    if (completion) {
        completion(error ? nil : buffer, response, error);
    }
}
- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    BOOL unlockOK = LCUpdaterUnlockRedirectIsAllowed(
        task.originalRequest.URL, request.URL);
    BOOL hopOK = LCUpdaterHTTPRedirectAllowed(
        response.URL ?: task.originalRequest.URL, request.URL);
    BOOL dnsOK = LCUpdaterURLHostResolvesOnlyPublic(request.URL);
    BOOL limitOK = LCUpdaterRedirectHopWithinLimit(task);
    LCLogDebug(@"Redirect %ld %@ -> %@ unlock=%d hop=%d dns=%d limit=%d",
                 (long)response.statusCode,
                 response.URL.host ?: @"?",
                 request.URL.host ?: @"?",
                 unlockOK, hopOK, dnsOK, limitOK);
    if (!unlockOK || !hopOK || !dnsOK || !limitOK) {
        // UDID/code must not follow a downgrade or (for redeem) a
        // cross-host redirect to an undisclosed host; and no
        // source fetch may be bounced at a private / loopback
        // target, downgraded https -> http, or rebound onto a
        // public name resolving into the LAN (SSRF).
        completionHandler(nil);
        return;
    }
    NSMutableURLRequest *next = [request mutableCopy];
    BOOL api = [next.URL.scheme.lowercaseString isEqualToString:@"https"] &&
               [next.URL.host.lowercaseString isEqualToString:@"api.github.com"] &&
               (!next.URL.port || next.URL.port.integerValue == 443);
    NSString *authorization =
        [task.originalRequest valueForHTTPHeaderField:@"Authorization"];
    if (api && authorization.length) {
        [next setValue:authorization forHTTPHeaderField:@"Authorization"];
    } else {
        [next setValue:nil forHTTPHeaderField:@"Authorization"];
    }
    completionHandler(next);
}
@end

@implementation LCUpdaterService {
    NSURLSession *_session;
    LCUpdaterServiceRedirector *_redirector;
    NSObject *_persistLock;
    dispatch_queue_t _refreshStateQueue;
    BOOL _refreshing;
    LCUpdaterRefreshMode _refreshingMode;
    // Bumped whenever user state a snapshot is classified from
    // changes (source add/remove/enable/disable, GitHub repo
    // save, app binding save/remove, ignore/restore, unlock,
    // follow/unfollow, installed release alias record/clear).
    // A build that started before the bump must not be published
    // or joined as if it reflected the new state.
    NSUInteger _stateGeneration;
    // Bumped on every app-bindings store write (all of them
    // go through this service: save/auto-save/remove/restore
    // and the sanitizer writeback). The follow binding-pairs
    // cache fingerprints on it instead of re-sanitizing the
    // whole store and hashing its description on every call.
    NSUInteger _appBindingsGeneration;
    // Bumped on every latestSnapshot assignment (full,
    // single-source, disk-cache), under _persistLock. A
    // full build captures it with the base snapshot; if a
    // single-source merge publishes during the build, the
    // sequence moves and the full build must rebuild
    // instead of overwriting the newer merge.
    NSUInteger _publishSequence;
    NSUInteger _refreshingGeneration;
    // Consecutive stale-rebuilds in the current refresh chain;
    // capped so continuous state changes cannot starve waiters.
    NSUInteger _staleRebuilds;
    LCUpdaterRefreshMode _pendingMode;
    BOOL _hasPendingMode;
    NSMutableArray *_refreshWaiters;
    // Service-wide cap on concurrent source fetches (see
    // buildSnapshotForced): shared across builds so late
    // finishers from a timed-out build still count against
    // the cap instead of the next build minting a fresh six.
    dispatch_semaphore_t _fetchSlots;
    // Name/token index for suggestedBundleIdentifierForRepo,
    // keyed by the installed array's identity (weak: never
    // retains a snapshot). Every unbound repo in a build
    // shares the one installed array; without this each repo
    // re-tokenized all 8000 apps. Guarded by @synchronized.
    __weak NSArray<LCInstalledApp *> *_suggestedIndexInstalled;
    NSArray<NSDictionary *> *_suggestedIndexEntries;
    // Authorization keys with a redeem/recovery in flight:
    // one at a time per source, held to completion, so a
    // cancelled waiting card cannot leave work running that a
    // second redeem races (consuming a second code).
    NSMutableSet<NSString *> *_unlockInFlightKeys;
    // Source identity key (health key) -> deletion time.
    // A fetch that started before its source was deleted
    // must not resurrect the source's cache/health/marker
    // when it lands, even inside its deadline and even if
    // the source was re-added meanwhile (the still-
    // configured check alone passes again after a re-add).
    // In-memory only: a fetch cannot outlive the process.
    // Guarded by _persistLock; pruned on insert.
    NSMutableDictionary<NSString *, NSDate *>
        *_sourceDeletionTombstones;
    // Single-source refresh coalescing: source identity
    // key -> completion blocks waiting on the one load
    // already in flight for that source. Concurrent
    // callers join instead of each spending a fetch slot
    // (and racing the same cache/health writes).
    // Guarded by _persistLock.
    NSMutableDictionary<NSString *, NSMutableArray *>
        *_singleSourceRefreshWaiters;
}

+ (instancetype)sharedService {
    static LCUpdaterService *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterService alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        // Ephemeral: cookie/credential storage is in-memory
        // only and URLCache is dropped entirely, so token-
        // check/search/private-repo responses never land on
        // disk or get stale-served (review 2026-12-26). The
        // cookie storage itself stays: nil-ing it broke
        // sources that set a session cookie on a redirect
        // hop, for no privacy gain (ephemeral is already
        // process-lifetime, host-scoped, never persisted).
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.URLCache = nil;
        config.timeoutIntervalForRequest = kRequestTimeout;
        config.timeoutIntervalForResource = 60.0;
        config.HTTPAdditionalHeaders = @{@"User-Agent": kUserAgent};
        _redirector = [[LCUpdaterServiceRedirector alloc] init];
        _session = [NSURLSession sessionWithConfiguration:config
                                                 delegate:_redirector
                                            delegateQueue:nil];
        _persistLock = [[NSObject alloc] init];
        // A recorded/cleared release alias (#32) changes snapshot
        // classification. Bump the generation synchronously on
        // the recording thread, before any observer's refresh
        // can join a pre-alias build: that build then counts as
        // stale, is never published, and a rebuild is scheduled
        // instead of merging the alias refresh into it.
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(noteInstalledReleaseAliasChanged)
                name:LCUpdaterInstalledReleaseAliasDidChangeNotification
              object:nil];
        _refreshStateQueue = dispatch_queue_create("com.lcappupdater.refresh", DISPATCH_QUEUE_SERIAL);
        _refreshWaiters = [NSMutableArray array];
        _fetchSlots = dispatch_semaphore_create(
            (long)kSourceFetchConcurrencyCap);
        _unlockInFlightKeys = [NSMutableSet set];
        _sourceDeletionTombstones = [NSMutableDictionary dictionary];
        _singleSourceRefreshWaiters =
            [NSMutableDictionary dictionary];
    }
    return self;
}

// C-09: singleton in practice, but pair the observer
// registration above so teardown stays correct if the
// service is ever recreated (tests, host reload).
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

/// Single-source / unlock loads take one of the same shared
/// fetch slots a full build's dispatcher uses, so they can
/// neither add unbounded concurrent fetches on top of a
/// build nor race the same source's build fetch without
/// bound. The wait is deadline-bounded: a load queued
/// behind zombie fetches past its deadline gives up instead
/// of running late and overwriting fresher state.
- (BOOL)acquireFetchSlotUntilDeadline:(NSDate *)deadline {
    NSTimeInterval wait = deadline.timeIntervalSinceNow;
    if (wait <= 0) {
        return NO;
    }
    return dispatch_semaphore_wait(_fetchSlots,
        dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(wait * NSEC_PER_SEC))) == 0;
}
- (void)releaseFetchSlot {
    dispatch_semaphore_signal(_fetchSlots);
}

#pragma mark - Icons

/// Installed icons resolve to file paths at scan time and
/// decode lazily on first display (LCInstalledApp.icon,
/// shared capped NSCache): decoding every app's icon during
/// the scan pinned hundreds of MB in the snapshot at
/// 8000-app scale.
/// One URL path component, percent-encoded.
/// URLPathAllowed alone leaves "/" intact, so a crafted
/// owner "x/y" would splice an extra segment into a
/// token-bearing api.github.com path; an all-dots
/// component ("." / "..") would be normalized away by
/// URL resolution, so its dots are encoded too.
static NSString *LCUpdaterEncodedPathComponent(NSString *value) {
    NSString *text = value ?: @"";
    if ([text isEqualToString:@"."] ||
        [text isEqualToString:@".."]) {
        return [text stringByReplacingOccurrencesOfString:@"."
                                               withString:@"%2E"];
    }
    NSMutableCharacterSet *allowed =
        [[NSCharacterSet URLPathAllowedCharacterSet] mutableCopy];
    [allowed removeCharactersInString:@"/"];
    return [text stringByAddingPercentEncodingWithAllowedCharacters:allowed];
}

/// Truncate without splitting a composed character
/// sequence (a lone surrogate half breaks plist/defaults
/// serialization and renders as replacement glyphs).
static NSString *LCUpdaterTruncatedString(NSString *value,
                                          NSUInteger maxLength) {
    if (value.length <= maxLength) {
        return value;
    }
    // rangeOfComposedCharacterSequencesForRange: EXPANDS to
    // whole sequences, so a cap landing inside a grapheme
    // returned MORE than maxLength (a 128-char version cap
    // could retain an unbounded combining sequence). Drop
    // the boundary sequence whole instead: the result is
    // always <= maxLength and never splits a sequence.
    NSUInteger end = maxLength;
    while (end > 0) {
        NSRange sequence = [value
            rangeOfComposedCharacterSequenceAtIndex:end - 1];
        if (NSMaxRange(sequence) <= maxLength) {
            break;
        }
        end = sequence.location;
    }
    return [value substringToIndex:end];
}

/// Size-capped plist-dictionary reader. Bundle/container
/// plists are attacker-/corruption-controlled files on the
/// scan and uninstall paths; dictionaryWithContentsOfFile:
/// read them unbounded. The state distinguishes a missing
/// plist (no recorded identity) from a present but
/// unreadable / malformed / over-limit one (identity
/// unknown) — uninstall ownership treats only the former
/// as "no reference" and fails closed on the latter.
typedef NS_ENUM(NSInteger, LCPlistReadState) {
    LCPlistReadStateMissing = 0,
    LCPlistReadStateOK,
    LCPlistReadStateUnreadable,
};
static const unsigned long long kLCPlistMaxBytes =
    4ULL * 1024 * 1024;
static NSDictionary *LCReadPlistDictionaryCapped(
        NSString *path, LCPlistReadState *state) {
    if (state) {
        *state = LCPlistReadStateMissing;
    }
    if (!path.length) {
        return nil;
    }
    // Only ENOENT is "missing": fileExistsAtPath: also
    // returns NO for EACCES/ELOOP/EIO, and classifying
    // those as missing failed ownership checks open.
    NSError *statError = nil;
    NSDictionary *attributes = [[NSFileManager defaultManager]
        attributesOfItemAtPath:path error:&statError];
    if (!attributes) {
        BOOL missing =
            (statError.domain == NSCocoaErrorDomain &&
             statError.code == NSFileReadNoSuchFileError) ||
            (statError.domain == NSPOSIXErrorDomain &&
             statError.code == ENOENT);
        if (state && !missing) {
            *state = LCPlistReadStateUnreadable;
        }
        return nil;
    }
    if (state) {
        *state = LCPlistReadStateUnreadable;
    }
    // Bounded handle read, not size-check-then-read:
    // attributesOfItemAtPath: is lstat, so a symlink to a
    // huge file reports the link length and the old
    // dataWithContentsOfFile: then read it whole before
    // the post-read cap check. Reading at most cap+1
    // bytes bounds memory whatever the path resolves to.
    NSFileHandle *handle =
        [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) {
        return nil;
    }
    NSData *data = nil;
    @try {
        data = [handle readDataOfLength:
                    (NSUInteger)kLCPlistMaxBytes + 1];
    } @catch (__unused NSException *exception) {
        data = nil;
    }
    [handle closeFile];
    if (!data || data.length > kLCPlistMaxBytes) {
        return nil;
    }
    id plist = [NSPropertyListSerialization
        propertyListWithData:data
                     options:NSPropertyListImmutable
                      format:NULL
                       error:nil];
    if (![plist isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    if (state) {
        *state = LCPlistReadStateOK;
    }
    return plist;
}

/// Descending total order for source versions, shared by
/// the JSON versions sort and the aggregate allVersions
/// sort. LCCompareVersions alone is not transitive across
/// build classes: a numeric-zero build ties a non-numeric
/// build (both parse to 0), two non-numeric builds compare
/// canonically, and a raw-spelling tie-break then closes a
/// 3-cycle (builds "0" / "a" / ".z"). The build-class rank
/// (empty < numeric < non-numeric) is a per-element key
/// applied only where LCCompareVersions already tied —
/// which, for a numeric build, means its value is 0 — so
/// numeric magnitude still decides every pair it decided
/// before, and the remaining order is a strict weak order.
static NSComparisonResult LCCompareSourceVersionsDescending(
        LCSourceVersion *a, LCSourceVersion *b) {
    NSDate *da = a.releaseDate ?: [NSDate distantPast];
    NSDate *db = b.releaseDate ?: [NSDate distantPast];
    NSComparisonResult date = [db compare:da];
    if (date != NSOrderedSame) {
        return date;
    }
    NSComparisonResult bundle =
        LCCompareVersions(b.version, b.buildVersion,
                          a.version, a.buildVersion);
    if (bundle != NSOrderedSame) {
        return bundle;
    }
    NSComparisonResult absolute =
        LCCompareVersions(b.absoluteVersion, nil,
                          a.absoluteVersion, nil);
    if (absolute != NSOrderedSame) {
        return absolute;
    }
    NSInteger (^buildClass)(NSString *) =
        ^NSInteger(NSString *build) {
            NSString *trimmed = [build
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet
                        whitespaceAndNewlineCharacterSet]];
            if (!trimmed.length) {
                return 0;
            }
            return LCUpdaterVersionIsNumeric(trimmed) ? 1 : 2;
        };
    NSInteger classA = buildClass(a.buildVersion);
    NSInteger classB = buildClass(b.buildVersion);
    if (classA != classB) {
        // Higher class is newer; newest sorts first.
        return classB > classA ? NSOrderedDescending
                                : NSOrderedAscending;
    }
    NSComparisonResult byVersion =
        [b.version ?: @"" compare:a.version ?: @""];
    if (byVersion != NSOrderedSame) {
        return byVersion;
    }
    NSComparisonResult byBuild =
        [b.buildVersion ?: @"" compare:a.buildVersion ?: @""];
    if (byBuild != NSOrderedSame) {
        return byBuild;
    }
    NSComparisonResult byAbsolute =
        [b.absoluteVersion ?: @""
            compare:a.absoluteVersion ?: @""];
    if (byAbsolute != NSOrderedSame) {
        return byAbsolute;
    }
    return [b.downloadURL.absoluteString ?: @""
        compare:a.downloadURL.absoluteString ?: @""];
}

/// The highest version in a list, for latestVersion:
/// versions are ordered newest-release-first (date, or
/// GitHub API order), so firstObject is a later hotfix
/// of an older line (1.9.1 after 2.0) as often as the
/// newest version. latestVersion drives display and
/// notification identity, so it must be the version
/// maximum: numeric versions beat tags, then version/
/// build, then release date, then list order.
static LCSourceVersion *LCUpdaterLatestSourceVersion(
    NSArray<LCSourceVersion *> *versions) {
    LCSourceVersion *best = nil;
    for (LCSourceVersion *candidate in versions ?: @[]) {
        if (!best) {
            best = candidate;
            continue;
        }
        BOOL candidateNumeric =
            LCUpdaterVersionIsNumeric(candidate.version);
        BOOL bestNumeric =
            LCUpdaterVersionIsNumeric(best.version);
        if (candidateNumeric != bestNumeric) {
            if (candidateNumeric) {
                best = candidate;
            }
            continue;
        }
        if (candidateNumeric) {
            NSComparisonResult order = LCCompareVersions(
                candidate.version, candidate.buildVersion,
                best.version, best.buildVersion);
            if (order == NSOrderedDescending) {
                best = candidate;
                continue;
            }
            if (order == NSOrderedAscending) {
                continue;
            }
        }
        NSDate *candidateDate =
            candidate.releaseDate ?: [NSDate distantPast];
        NSDate *bestDate =
            best.releaseDate ?: [NSDate distantPast];
        if ([candidateDate compare:bestDate] ==
            NSOrderedDescending) {
            best = candidate;
        }
    }
    return best;
}

static NSArray<NSString *> *LCIconPathsFromInfo(NSString *bundlePath, NSDictionary *info) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    // Deduped, order-preserving: a plist repeating one name
    // must not burn the whole candidate budget on it.
    void (^addCandidate)(NSString *) = ^(NSString *name) {
        // Invalid names are rejected HERE, before the cap:
        // filtering only at probe time let 29 slash/dotdot
        // names burn the whole declared budget and squeeze
        // out every valid declared icon.
        if (name.length &&
            ![name containsString:@"/"] &&
            ![name containsString:@".."] &&
            ![seen containsObject:name]) {
            [seen addObject:name];
            [candidates addObject:name];
        }
    };
    NSDictionary *icons = LCSafeDictionary(info[@"CFBundleIcons"]);
    NSDictionary *primary = LCSafeDictionary(icons[@"CFBundlePrimaryIcon"]);
    for (id file in LCSafeArray(primary[@"CFBundleIconFiles"]) ?: @[]) {
        addCandidate(LCSafeString(file));
    }
    for (id file in LCSafeArray(info[@"CFBundleIconFiles"]) ?: @[]) {
        addCandidate(LCSafeString(file));
    }
    addCandidate(LCSafeString(info[@"CFBundleIconFile"]));
    // A crafted Info.plist listing 100k icon names would
    // otherwise cost 5 fileExists probes each on every
    // installed-app scan. Real bundles declare a handful.
    // Cap the DECLARED names first, reserving room for the
    // conventional defaults below: truncating the combined
    // list let 32 junk declared names squeeze AppIcon out
    // entirely, leaving a bundle with a perfectly good
    // default icon showing the placeholder.
    NSArray<NSString *> *defaults =
        @[@"AppIcon60x60", @"AppIcon", @"Icon"];
    NSUInteger declaredCap = 32 - defaults.count;
    if (candidates.count > declaredCap) {
        [candidates removeObjectsInRange:
            NSMakeRange(declaredCap,
                        candidates.count - declaredCap)];
    }
    for (NSString *name in defaults) {
        // Not addCandidate: `seen` still holds declared
        // names the cap just truncated away, and a default
        // among them must come back in its reserved slot.
        if (![candidates containsObject:name]) {
            [candidates addObject:name];
        }
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSArray<NSString *> *suffixes = @[@"@2x.png", @"@3x.png", @".png", @"@2x~iphone.png", @""];
    for (NSString *name in candidates) {
        // Plist-controlled names must stay inside the bundle
        // (addCandidate already filtered declared names; the
        // conventional defaults are clean by construction).
        if ([name containsString:@"/"] ||
            [name containsString:@".."]) {
            continue;
        }
        // A name already carrying .png (any case) probes
        // exactly one file: appending no suffix for every
        // entry re-probed (and re-decoded a corrupt file)
        // five times, and "Icon.PNG" never matched the
        // lowercase extension test, so it probed
        // Icon.PNG@2x.png … before the bare name last.
        BOOL hasPNGExtension =
            [name.pathExtension.lowercaseString
                isEqualToString:@"png"];
        NSMutableSet<NSString *> *probed =
            [NSMutableSet set];
        for (NSString *suffix in suffixes) {
            NSString *fileName = name;
            if (suffix.length && !hasPNGExtension) {
                fileName = [name stringByAppendingString:suffix];
            }
            if ([probed containsObject:fileName]) {
                continue;
            }
            [probed addObject:fileName];
            NSString *path = [bundlePath stringByAppendingPathComponent:fileName];
            if ([fm fileExistsAtPath:path] &&
                ![paths containsObject:path]) {
                [paths addObject:path];
            }
            if (hasPNGExtension) {
                break;
            }
        }
        // Retain only the first few existing candidates:
        // they are preference-ordered fallthrough for a
        // corrupt decode, and probing/retaining all ~160
        // per app on every scan bought nothing past a
        // handful of fallbacks.
        if (paths.count >= 8) {
            break;
        }
    }
    return paths;
}

/// Existing icon files in display preference order (trait
/// variant first, then declared/default names). Existence
/// only — decoding is lazy in the model, and a corrupt
/// first candidate falls through to the next at decode time
/// exactly as the old eager loader fell through here.
static NSArray<NSString *> *LCAppIconFilePaths(
        NSString *bundlePath, NSDictionary *info) {
    BOOL dark = NO;
    dark = UITraitCollection.currentTraitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *name in @[dark ? @"LCAppIconDark.png" : @"LCAppIconLight.png",
                             dark ? @"LCAppIconLight.png" : @"LCAppIconDark.png"]) {
        NSString *path = [bundlePath stringByAppendingPathComponent:name];
        if ([fm fileExistsAtPath:path]) {
            [paths addObject:path];
        }
    }
    for (NSString *path in LCIconPathsFromInfo(bundlePath, info)) {
        if (paths.count >= 8) {
            break;
        }
        if (![paths containsObject:path]) {
            [paths addObject:path];
        }
    }
    return paths;
}


/// Index keys mirroring LCUpdaterHostAppsPolicy's path/name
/// normalization, so candidate lookup below finds exactly the
/// apps the strict matcher could accept (it still verifies
/// each candidate, in list order, before claiming a match).
static NSString *LCHostIndexPathKey(NSString *path) {
    NSString *standard = path.stringByStandardizingPath;
    if ([standard hasPrefix:@"/private/var/"] ||
        [standard hasPrefix:@"/private/tmp/"]) {
        standard = [standard substringFromIndex:@"/private".length];
    }
    return [[standard precomposedStringWithCanonicalMapping]
        lowercaseString] ?: @"";
}
static NSString *LCHostIndexNameKey(NSString *name) {
    return [[name precomposedStringWithCanonicalMapping]
        lowercaseString] ?: @"";
}

/// Host app-list consumption (migration doc PR3): annotate the
/// filesystem scan with LCUITweakHelper apps/hiddenApps records
/// (hidden state), and supplement apps the scan missed (e.g.
/// dot-prefixed folders) when the host gives an absolute .app
/// path that is a direct child of an Applications root. Any
/// shape surprise leaves the scan untouched.
static void LCApplyHostAppRecords(NSMutableArray<LCInstalledApp *> *list,
                                  NSMutableSet<NSString *> *seen,
                                  NSArray<NSDictionary *> *roots) {
    Class helper = objc_getClass("LCUITweakHelper");
    if (!helper) {
        return;
    }
    NSMutableArray<LCUpdaterHostAppRecord *> *records =
        [NSMutableArray array];
    NSMutableDictionary *stats = [NSMutableDictionary dictionary];
    for (NSString *name in @[@"apps", @"hiddenApps"]) {
        SEL sel = NSSelectorFromString(name);
        if (![helper respondsToSelector:sel]) {
            continue;
        }
        id value = nil;
        @try {
            value = ((id (*)(id, SEL))objc_msgSend)(helper, sel);
        } @catch (__unused NSException *exception) {
            value = nil;
        }
        NSMutableDictionary *one = [NSMutableDictionary dictionary];
        [records addObjectsFromArray:
            LCUpdaterHostAppRecordsFromValue(
                value, [name isEqualToString:@"hiddenApps"], one)];
        stats[name] = one;
    }
    if (!records.count) {
        return;
    }
    // Log shape once per distinct signature, not per scan.
    static NSString *lastSignature = nil;
    NSString *signature = [NSString stringWithFormat:@"%@",
        stats];
    @synchronized ([LCUpdaterService class]) {
        if (![signature isEqualToString:lastSignature]) {
            lastSignature = [signature copy];
            LCLogDebug(@"Host apps consumed: records=%lu stats=%@",
                         (unsigned long)records.count, stats);
        }
    }
    // Indexes over the scan, built once: the old per-record
    // linear scan was O(records x installed) with two path
    // standardizations per pair (4000 records x 8000 apps).
    // Candidates come from the index; the strict matcher
    // still verifies them in original list order, so match
    // choice (first strict match) is unchanged.
    NSMutableDictionary<NSString *, NSNumber *> *bundleCounts =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, LCInstalledApp *> *firstByBundle =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *>
        *indexesByPath = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *>
        *indexesByFolder = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *>
        *indexesByBareFolder = [NSMutableDictionary dictionary];
    NSMutableArray<NSNumber *> *pathlessIndexes =
        [NSMutableArray array];
    void (^indexApp)(LCInstalledApp *, NSUInteger) =
        ^(LCInstalledApp *app, NSUInteger index) {
            if (app.bundlePath.length) {
                NSString *key = LCHostIndexPathKey(app.bundlePath);
                NSMutableArray *bucket = indexesByPath[key];
                if (!bucket) {
                    bucket = [NSMutableArray array];
                    indexesByPath[key] = bucket;
                }
                [bucket addObject:@(index)];
            } else {
                [pathlessIndexes addObject:@(index)];
            }
            if (app.folderName.length) {
                NSString *folderKey =
                    LCHostIndexNameKey(app.folderName);
                NSMutableArray *bucket = indexesByFolder[folderKey];
                if (!bucket) {
                    bucket = [NSMutableArray array];
                    indexesByFolder[folderKey] = bucket;
                }
                [bucket addObject:@(index)];
                NSString *bareKey = LCHostIndexNameKey(
                    app.folderName.stringByDeletingPathExtension);
                bucket = indexesByBareFolder[bareKey];
                if (!bucket) {
                    bucket = [NSMutableArray array];
                    indexesByBareFolder[bareKey] = bucket;
                }
                [bucket addObject:@(index)];
            }
        };
    for (NSUInteger i = 0; i < list.count; i++) {
        LCInstalledApp *app = list[i];
        bundleCounts[app.bundleIdentifier] =
            @([bundleCounts[app.bundleIdentifier] integerValue] + 1);
        if (!firstByBundle[app.bundleIdentifier]) {
            firstByBundle[app.bundleIdentifier] = app;
        }
        indexApp(app, i);
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (LCUpdaterHostAppRecord *record in records) {
        LCInstalledApp *match = nil;
        NSMutableSet<NSNumber *> *candidateIndexes =
            [NSMutableSet set];
        if (record.bundlePath.length) {
            // Equal-path candidates plus pathless apps. This
            // is not the whole candidate set: the container
            // buckets below are merged unconditionally, not
            // only for pathless records, so no app the strict
            // matcher could accept (pathless installed app
            // matched by containerFolder, spelling variants
            // the path key folds differently) is missing from
            // the candidate set merely because the record
            // also carries a bundlePath. The matcher verifies
            // each candidate (including its known-but-
            // different-path clone veto), so extra candidates
            // cost time only.
            [candidateIndexes addObjectsFromArray:
                indexesByPath[LCHostIndexPathKey(record.bundlePath)]
                    ?: @[]];
            [candidateIndexes addObjectsFromArray:pathlessIndexes];
        }
        if (record.containerFolder.length) {
            NSString *containerKey = LCHostIndexNameKey(
                record.containerFolder.lastPathComponent);
            [candidateIndexes addObjectsFromArray:
                indexesByFolder[containerKey] ?: @[]];
            [candidateIndexes addObjectsFromArray:
                indexesByBareFolder[containerKey] ?: @[]];
        }
        NSArray<NSNumber *> *ordered = [candidateIndexes.allObjects
            sortedArrayUsingSelector:@selector(compare:)];
        for (NSNumber *index in ordered) {
            LCInstalledApp *app = list[index.unsignedIntegerValue];
            if (LCUpdaterHostRecordMatchesInstalled(
                    record, app.bundleIdentifier, app.folderName,
                    app.bundlePath)) {
                match = app;
                break;
            }
        }
        if (!match && record.bundleIdentifier.length &&
            [bundleCounts[record.bundleIdentifier] integerValue] == 1) {
            match = firstByBundle[record.bundleIdentifier];
        }
        if (match) {
            if (record.hidden || record.hasHiddenValue) {
                match.isHidden = record.hidden;
            }
            continue;
        }
        // Supplement: only an absolute .app path directly under
        // a known Applications root, not already scanned.
        NSString *path = record.bundlePath;
        if (!path.length || ![path hasSuffix:@".app"]) {
            continue;
        }
        NSString *canonical =
            path.stringByStandardizingPath
                .stringByResolvingSymlinksInPath;
        if ([seen containsObject:canonical]) {
            continue;
        }
        BOOL shared = NO;
        BOOL underRoot = NO;
        for (NSDictionary *rootInfo in roots) {
            NSString *root = rootInfo[@"path"];
            if ([path.stringByDeletingLastPathComponent
                    isEqualToString:root] ||
                [canonical.stringByDeletingLastPathComponent
                    isEqualToString:
                        root.stringByStandardizingPath
                            .stringByResolvingSymlinksInPath]) {
                underRoot = YES;
                shared = [rootInfo[@"shared"] boolValue];
                break;
            }
        }
        BOOL isDir = NO;
        if (!underRoot ||
            ![fm fileExistsAtPath:path isDirectory:&isDir] || !isDir) {
            continue;
        }
        NSDictionary *info = LCReadPlistDictionaryCapped(
            [path stringByAppendingPathComponent:@"Info.plist"],
            NULL);
        if (!LCSafeDictionary(info)) {
            continue;
        }
        NSString *bundle = record.bundleIdentifier.length
            ? record.bundleIdentifier
            : LCSafeString(info[@"CFBundleIdentifier"]);
        if (!bundle.length) {
            continue;
        }
        LCInstalledApp *app = [[LCInstalledApp alloc] init];
        app.displayName = record.displayName.length
            ? record.displayName
            : (LCSafeString(info[@"CFBundleDisplayName"]).length
                ? LCSafeString(info[@"CFBundleDisplayName"])
                : path.lastPathComponent
                      .stringByDeletingPathExtension);
        app.bundleIdentifier = bundle;
        app.version = record.version.length
            ? record.version
            : (LCSafeString(info[@"CFBundleShortVersionString"])
                   .length
                ? LCSafeString(info[@"CFBundleShortVersionString"])
                : @"Unknown");
        app.buildVersion = LCSafeString(info[@"CFBundleVersion"]);
        app.folderName = path.lastPathComponent;
        app.bundlePath = path;
        app.isShared = shared;
        app.isHidden = record.hidden;
        app.iconFilePaths = LCAppIconFilePaths(path, info);
        [seen addObject:canonical];
        [list addObject:app];
        // Later records scan the enlarged list; index the
        // supplement too (bundleCounts/firstByBundle keep
        // their pre-loop semantics for the fallback).
        indexApp(app, list.count - 1);
        LCLogDebug(@"Host apps supplemented: %@ (%@)",
                     app.displayName, app.bundleIdentifier);
    }
}

#pragma mark - Installed apps


- (NSArray<LCInstalledApp *> *)scanInstalledApps {
    NSMutableArray<LCInstalledApp *> *list = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSString *home = LCUpdaterHomePath();
    NSMutableArray<NSDictionary *> *roots = [NSMutableArray array];
    [roots addObject:@{@"path": [home stringByAppendingPathComponent:@"Documents/Applications"], @"shared": @NO}];
    NSString *group = LCUpdaterAppGroupPath();
    if (group.length) {
        NSString *shared = [[group stringByAppendingPathComponent:@"LiveContainer"] stringByAppendingPathComponent:@"Applications"];
        [roots addObject:@{@"path": shared, @"shared": @YES}];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSDictionary *rootInfo in roots) {
        NSString *root = LCSafeString(rootInfo[@"path"]);
        BOOL shared = [rootInfo[@"shared"] boolValue];
        NSArray *entries = [fm contentsOfDirectoryAtPath:root error:nil];
        if (![entries isKindOfClass:[NSArray class]]) {
            continue;
        }
        for (NSString *entry in entries) {
            if (![entry isKindOfClass:[NSString class]] || ![entry hasSuffix:@".app"]) {
                continue;
            }
            if ([entry hasPrefix:@"."] || [entry containsString:@"/"]) {
                continue;
            }
            NSString *folder = [root stringByAppendingPathComponent:entry];
            NSString *canonical = folder.stringByStandardizingPath.stringByResolvingSymlinksInPath;
            if ([seen containsObject:canonical]) {
                continue;
            }
            NSDictionary *info = LCReadPlistDictionaryCapped(
                [folder stringByAppendingPathComponent:@"Info.plist"], NULL);
            NSDictionary *lc = LCReadPlistDictionaryCapped(
                [folder stringByAppendingPathComponent:@"LCAppInfo.plist"], NULL);
            if (!LCSafeDictionary(info)) {
                continue;
            }
            [seen addObject:canonical];
            NSDictionary *lcInfo = LCSafeDictionary(lc) ?: @{};
            NSString *bundle = nil;
            if (LCSafeBool(lcInfo[@"doUseLCBundleId"], NO)) {
                bundle = LCSafeString(lcInfo[@"LCOrignalBundleIdentifier"]);
            }
            if (bundle.length == 0) {
                bundle = LCSafeString(info[@"CFBundleIdentifier"]);
            }
            if (bundle.length == 0) {
                continue;
            }
            NSString *version = LCSafeString(info[@"CFBundleShortVersionString"]);
            if (version.length == 0) {
                version = LCSafeString(info[@"CFBundleVersion"]);
            }
            if (version.length == 0) {
                version = @"Unknown";
            }
            NSString *name = LCSafeString(info[@"CFBundleDisplayName"]);
            if (name.length == 0) {
                name = LCSafeString(info[@"CFBundleName"]);
            }
            if (name.length == 0) {
                name = entry.stringByDeletingPathExtension;
            }
            LCInstalledApp *app = [[LCInstalledApp alloc] init];
            app.displayName = name;
            app.bundleIdentifier = bundle ?: @"";
            app.version = version;
            app.buildVersion = LCSafeString(info[@"CFBundleVersion"]);
            app.folderName = entry;
            app.bundlePath = folder;
            app.remark = LCSafeString(lcInfo[@"remark"]);
            app.isShared = shared;
            app.isHidden = LCSafeBool(lcInfo[@"isHidden"], NO);
            app.isLocked = LCSafeBool(lcInfo[@"isLocked"], NO);
            app.iconFilePaths = LCAppIconFilePaths(folder, info);
            [list addObject:app];
        }
    }
    LCApplyHostAppRecords(list, seen, roots);
    [list sortUsingComparator:^NSComparisonResult(LCInstalledApp *a, LCInstalledApp *b) {
        NSComparisonResult r = [a.displayName localizedStandardCompare:b.displayName];
        if (r != NSOrderedSame) {
            return r;
        }
        return [a.folderName compare:b.folderName];
    }];
    return list;
}

/// YES when `path` resolves to a direct child of one of
/// `roots` (symlinks resolved on both sides). Last gate before
/// any recursive delete in uninstall. Defined below.
static BOOL LCPathIsDirectChildOfRoots(NSString *path,
                                       NSArray<NSString *> *roots);

/// The Applications root for one side (shared = App Group,
/// private = home), or nil when the App Group is unavailable.
- (NSString *)applicationsRootForShared:(BOOL)shared {
    if (!shared) {
        return [LCUpdaterHomePath()
            stringByAppendingPathComponent:@"Documents/Applications"];
    }
    NSString *group = LCUpdaterAppGroupPath();
    if (!group.length) {
        return nil;
    }
    return [[group stringByAppendingPathComponent:@"LiveContainer"]
        stringByAppendingPathComponent:@"Applications"];
}

/// The data-container root matching applicationsRootForShared:.
- (NSString *)dataContainerRootForShared:(BOOL)shared {
    if (!shared) {
        return [LCUpdaterHomePath()
            stringByAppendingPathComponent:
                @"Documents/Data/Application"];
    }
    NSString *group = LCUpdaterAppGroupPath();
    if (!group.length) {
        return nil;
    }
    return [[group stringByAppendingPathComponent:@"LiveContainer"]
        stringByAppendingPathComponent:@"Data/Application"];
}

/// Which side an app lives on, from its bundle location
/// when that is decisive (a stale isShared flag must not
/// send the container search into the other root, where a
/// same-UUID folder belongs to a different namespace),
/// else the scanned flag.
- (BOOL)appIsShared:(LCInstalledApp *)app {
    NSString *sharedRoot = [self applicationsRootForShared:YES];
    NSString *homeRoot = [self applicationsRootForShared:NO];
    BOOL inShared = sharedRoot.length &&
        LCPathIsDirectChildOfRoots(app.bundlePath, @[sharedRoot]);
    BOOL inHome = homeRoot.length &&
        LCPathIsDirectChildOfRoots(app.bundlePath, @[homeRoot]);
    if (inShared != inHome) {
        return inShared;
    }
    return app.isShared;
}

/// Three-state clone-reference verdict. Unknown is NOT
/// "unreferenced": an enumeration failure, a present but
/// unreadable/over-limit LCAppInfo.plist, or a hidden .app
/// whose identity cannot be read means another copy MAY
/// reference the container, and a destructive caller must
/// fail closed (ambiguous/retained) instead of deleting
/// on a fail-open NO.
typedef NS_ENUM(NSInteger, LCCloneReferenceState) {
    LCCloneReferenceStateUnreferenced = 0,
    LCCloneReferenceStateReferenced,
    LCCloneReferenceStateUnknown,
};

/// Whether another installed bundle in the same
/// Applications root records `dataUUID` as its LCDataUUID
/// (a copied/cloned .app folder): the container is shared
/// with that copy and deleting it here would wipe the
/// other copy's data too. Hidden .app folders count —
/// skipping dot-prefixed entries let a hidden clone's
/// reference go unseen. When `bundleIdentifier` is given
/// (the no-UUID path), another same-bundle bundle with no
/// recorded LCDataUUID of its own is also Unknown: the
/// single bundle-matched container may be that clone's,
/// and nothing distinguishes the two copies. A same-bundle
/// clone recording a DIFFERENT UUID is provably not the
/// owner of this container and does not block.
- (LCCloneReferenceState)cloneReferenceStateForDataUUID:
        (NSString *)dataUUID
    bundleIdentifier:(NSString *)bundleIdentifier
                inRoot:(NSString *)applicationsRoot
    excludingBundlePath:(NSString *)bundlePath {
    if (!applicationsRoot.length) {
        return LCCloneReferenceStateUnknown;
    }
    NSString *selfCanonical = bundlePath.length
        ? bundlePath.stringByStandardizingPath
              .stringByResolvingSymlinksInPath
        : nil;
    NSString *wantedBundle = [LCSafeString(bundleIdentifier)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *enumError = nil;
    NSArray *entries = [fm
        contentsOfDirectoryAtPath:applicationsRoot
                            error:&enumError];
    if (![entries isKindOfClass:[NSArray class]]) {
        // The app's own bundle supposedly lives here; a
        // root we cannot enumerate proves nothing about
        // other clones.
        return LCCloneReferenceStateUnknown;
    }
    BOOL unknown = NO;
    for (NSString *entry in entries) {
        if (![entry isKindOfClass:[NSString class]] ||
            [entry containsString:@"/"] ||
            ![entry.pathExtension.lowercaseString
                isEqualToString:@"app"]) {
            continue;
        }
        NSString *folder =
            [applicationsRoot stringByAppendingPathComponent:entry];
        NSString *canonical = folder.stringByStandardizingPath
                                  .stringByResolvingSymlinksInPath;
        if (selfCanonical.length &&
            [canonical isEqualToString:selfCanonical]) {
            continue;
        }
        LCPlistReadState lcState = LCPlistReadStateMissing;
        NSDictionary *lc = LCReadPlistDictionaryCapped(
            [folder stringByAppendingPathComponent:
                        @"LCAppInfo.plist"],
            &lcState);
        if (lcState == LCPlistReadStateUnreadable) {
            unknown = YES;
            continue;
        }
        NSString *otherUUID = [LCSafeString(
            LCSafeDictionary(lc)[@"LCDataUUID"])
            stringByTrimmingCharactersInSet:
                [NSCharacterSet
                    whitespaceAndNewlineCharacterSet]];
        if (dataUUID.length && otherUUID.length &&
            [otherUUID caseInsensitiveCompare:dataUUID] ==
                NSOrderedSame) {
            return LCCloneReferenceStateReferenced;
        }
        if (wantedBundle.length && !otherUUID.length) {
            // Same-bundle clone check (no-UUID path only):
            // identity from LCAppInfo's original-bundle
            // override when set, else Info.plist, mirroring
            // scanInstalledApps.
            NSString *otherBundle = nil;
            if (LCSafeBool(LCSafeDictionary(lc)
                               [@"doUseLCBundleId"], NO)) {
                otherBundle = LCSafeString(
                    LCSafeDictionary(lc)
                        [@"LCOrignalBundleIdentifier"]);
            }
            if (!otherBundle.length) {
                LCPlistReadState infoState =
                    LCPlistReadStateMissing;
                NSDictionary *info =
                    LCReadPlistDictionaryCapped(
                        [folder stringByAppendingPathComponent:
                                    @"Info.plist"],
                        &infoState);
                if (infoState ==
                        LCPlistReadStateUnreadable) {
                    unknown = YES;
                    continue;
                }
                otherBundle = LCSafeString(
                    LCSafeDictionary(info)
                        [@"CFBundleIdentifier"]);
            }
            otherBundle = [LCSafeString(otherBundle)
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet
                        whitespaceAndNewlineCharacterSet]];
            if (otherBundle.length &&
                [otherBundle caseInsensitiveCompare:
                                 wantedBundle] ==
                    NSOrderedSame) {
                unknown = YES;
            }
        }
    }
    return unknown ? LCCloneReferenceStateUnknown
                   : LCCloneReferenceStateUnreferenced;
}

- (NSArray<NSString *> *)dataContainerPathsForApp:(LCInstalledApp *)app {
    return [self dataContainerPathsForApp:app resolution:NULL];
}

- (NSArray<NSString *> *)dataContainerPathsForApp:(LCInstalledApp *)app
    resolution:(LCUpdaterDataContainerResolution *)resolution {
    if (resolution) {
        *resolution = LCUpdaterDataContainerResolutionNone;
    }
    void (^markAmbiguous)(void) = ^{
        if (resolution) {
            *resolution =
                LCUpdaterDataContainerResolutionAmbiguousRetained;
        }
    };
    NSString *wantedBundle = [LCSafeString(app.bundleIdentifier)
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!wantedBundle.length) {
        return @[];
    }
    if (!app.bundlePath.length) {
        // No bundle to read LCDataUUID from: ownership is
        // unknown, not "no UUID" — bundle-ID matching here
        // could delete a clone's container.
        markAmbiguous();
        return @[];
    }
    // One root only: the app's own side. Searching both
    // roots deleted a same-UUID container from the other
    // namespace (shared vs private) along with this app's.
    BOOL shared = [self appIsShared:app];
    NSString *root = [self dataContainerRootForShared:shared];
    NSString *applicationsRoot =
        [self applicationsRootForShared:shared];
    if (!root.length || !applicationsRoot.length) {
        // Shared app but no App Group path: its data may
        // exist where we cannot look — retained, not "none".
        markAmbiguous();
        return @[];
    }
    // The app's own data UUID, from LCAppInfo.plist in the
    // .app folder. A present but unreadable/over-limit
    // plist means the UUID is UNKNOWN, not absent: falling
    // through to bundle-ID matching could delete a clone's
    // container, so fail closed as ambiguous.
    LCPlistReadState ownState = LCPlistReadStateMissing;
    NSDictionary *lc = LCReadPlistDictionaryCapped(
        [app.bundlePath stringByAppendingPathComponent:
                            @"LCAppInfo.plist"],
        &ownState);
    if (ownState == LCPlistReadStateUnreadable) {
        markAmbiguous();
        return @[];
    }
    NSString *dataUUID = [LCSafeString(LCSafeDictionary(lc)[@"LCDataUUID"])
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *enumError = nil;
    NSArray *entries = [fm contentsOfDirectoryAtPath:root
                                               error:&enumError];
    if (![entries isKindOfClass:[NSArray class]]) {
        // A data root that does not exist yet is genuinely
        // "no data"; a root that exists but cannot be
        // enumerated is unknown, never None.
        if ([fm fileExistsAtPath:root]) {
            markAmbiguous();
        }
        return @[];
    }
    NSMutableArray<NSString *> *folders = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *seen =
        [NSMutableDictionary dictionary];
    for (NSString *entry in entries) {
        // Hidden container folders count too: a dot-prefixed
        // folder claiming this bundle is still candidate
        // data whose ownership must be resolved.
        if (![entry isKindOfClass:[NSString class]] ||
            [entry containsString:@"/"]) {
            continue;
        }
        NSString *folder =
            [root stringByAppendingPathComponent:entry];
        NSString *canonical = folder.stringByStandardizingPath
                                  .stringByResolvingSymlinksInPath;
        NSNumber *existing = seen[canonical];
        if (existing) {
            // Symlink alias of an already-seen folder: keep
            // one entry, but prefer the spelling that IS
            // the data UUID — keeping whichever came first
            // in directory order hid the real <UUID> folder
            // behind an alias and missed the UUID match.
            NSString *kept = folders[existing.unsignedIntegerValue];
            if (dataUUID.length &&
                [entry caseInsensitiveCompare:dataUUID] ==
                    NSOrderedSame &&
                [kept.lastPathComponent
                    caseInsensitiveCompare:dataUUID] !=
                    NSOrderedSame) {
                folders[existing.unsignedIntegerValue] = folder;
            }
            continue;
        }
        seen[canonical] = @(folders.count);
        [folders addObject:folder];
    }
    // Containers in this root whose LCContainerInfo.plist
    // claims this bundle ID (trimmed, case-insensitive —
    // bundle IDs are case-insensitive identities, and a
    // padded/case-variant appIdentifier is the same claim,
    // not a different app). A present but unreadable/
    // over-limit container plist is an unknown candidate:
    // it may claim this bundle, so "no matches" beside one
    // is ambiguous, not None.
    __block BOOL unknownContainer = NO;
    NSArray<NSString *> *(^bundleMatches)(void) = ^{
        NSMutableArray<NSString *> *matches =
            [NSMutableArray array];
        for (NSString *folder in folders) {
            LCPlistReadState state = LCPlistReadStateMissing;
            NSDictionary *container =
                LCReadPlistDictionaryCapped(
                    [folder stringByAppendingPathComponent:
                                @"LCContainerInfo.plist"],
                    &state);
            if (state == LCPlistReadStateUnreadable) {
                unknownContainer = YES;
                continue;
            }
            NSString *appIdentifier = [LCSafeString(
                LCSafeDictionary(container)[@"appIdentifier"])
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet
                        whitespaceAndNewlineCharacterSet]];
            if (appIdentifier.length &&
                [appIdentifier caseInsensitiveCompare:
                                   wantedBundle] ==
                    NSOrderedSame) {
                [matches addObject:folder];
            }
        }
        return matches;
    };
    if (dataUUID.length) {
        // Known UUID: match ONLY that container. Falling
        // through to bundle-ID matching deleted every
        // same-bundle clone's data (global review
        // 2026-12-26). Case-insensitive: a UUID folder
        // spelled in the other case is the same container,
        // and a case-sensitive miss silently kept the data
        // while the completion claimed it was deleted.
        NSMutableArray<NSString *> *uuidMatches =
            [NSMutableArray array];
        for (NSString *folder in folders) {
            if ([folder.lastPathComponent
                    caseInsensitiveCompare:dataUUID] ==
                NSOrderedSame) {
                [uuidMatches addObject:folder];
            }
        }
        if (uuidMatches.count > 1) {
            // Two folders differing only by UUID case:
            // which one LC actually uses is unknowable.
            markAmbiguous();
            return @[];
        }
        if (uuidMatches.count == 1) {
            NSString *folder = uuidMatches.firstObject;
            // The folder name alone is not ownership: a
            // container whose LCContainerInfo.plist names a
            // different bundle belongs to that app, whatever
            // this bundle's LCDataUUID claims. (A missing
            // appIdentifier does not veto: LCDataUUID in
            // this bundle, in its own root, unreferenced by
            // any other bundle is ownership enough, and
            // older containers may lack the plist. A present
            // but unreadable plist DOES veto: its claim is
            // unknown.)
            LCPlistReadState state = LCPlistReadStateMissing;
            NSDictionary *container =
                LCReadPlistDictionaryCapped(
                    [folder stringByAppendingPathComponent:
                                @"LCContainerInfo.plist"],
                    &state);
            if (state == LCPlistReadStateUnreadable) {
                markAmbiguous();
                return @[];
            }
            NSString *appIdentifier = [LCSafeString(
                LCSafeDictionary(container)[@"appIdentifier"])
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet
                        whitespaceAndNewlineCharacterSet]];
            if (appIdentifier.length &&
                [appIdentifier caseInsensitiveCompare:
                                   wantedBundle] !=
                    NSOrderedSame) {
                markAmbiguous();
                return @[];
            }
            if ([self cloneReferenceStateForDataUUID:dataUUID
                                    bundleIdentifier:nil
                                              inRoot:applicationsRoot
                                  excludingBundlePath:
                                      app.bundlePath] !=
                LCCloneReferenceStateUnreferenced) {
                markAmbiguous();
                return @[];
            }
            if (resolution) {
                *resolution =
                    LCUpdaterDataContainerResolutionFound;
            }
            return @[folder];
        }
        // UUID folder absent. A same-bundle container under
        // another UUID may be this app's regenerated data
        // or another clone's — either way it stays, and
        // the caller must not claim the data was deleted.
        // The one provable exception: the only match is
        // referenced by another bundle, so it is that
        // copy's data and this app truly has none here.
        // Unknown (unreadable clone plist, enumeration
        // failure, unknown container) is not that proof.
        NSArray<NSString *> *matches = bundleMatches();
        if (matches.count == 1 && !unknownContainer &&
            [self cloneReferenceStateForDataUUID:
                      matches.firstObject.lastPathComponent
                                bundleIdentifier:nil
                                          inRoot:applicationsRoot
                              excludingBundlePath:
                                  app.bundlePath] ==
                LCCloneReferenceStateReferenced) {
            return @[];
        }
        if (matches.count || unknownContainer) {
            markAmbiguous();
        }
        return @[];
    }
    // No UUID to disambiguate clones: bundle-ID matching
    // is only safe when exactly one container claims the
    // bundle, no other installed bundle references that
    // container's UUID, and no other same-bundle bundle
    // without a recorded UUID could own it instead. With
    // several, deleting all of them destroys other clones'
    // data; deleting none keeps this app's data, which the
    // user can still remove by hand — the safe side for a
    // destructive operation, reported as retained instead
    // of deleted.
    NSArray<NSString *> *matches = bundleMatches();
    if (matches.count != 1) {
        if (matches.count > 1 || unknownContainer) {
            markAmbiguous();
        }
        return @[];
    }
    if (unknownContainer ||
        [self cloneReferenceStateForDataUUID:
                  matches.firstObject.lastPathComponent
                            bundleIdentifier:wantedBundle
                                      inRoot:applicationsRoot
                          excludingBundlePath:
                              app.bundlePath] !=
            LCCloneReferenceStateUnreferenced) {
        markAmbiguous();
        return @[];
    }
    if (resolution) {
        *resolution = LCUpdaterDataContainerResolutionFound;
    }
    return matches;
}

/// YES when `path` resolves to a direct child of one of
/// `roots` (symlinks resolved on both sides). Last gate before
/// any recursive delete in uninstall.
static BOOL LCPathIsDirectChildOfRoots(NSString *path,
                                       NSArray<NSString *> *roots) {
    if (!path.length) {
        return NO;
    }
    NSString *resolved =
        path.stringByStandardizingPath.stringByResolvingSymlinksInPath;
    for (NSString *root in roots) {
        NSString *resolvedRoot =
            root.stringByStandardizingPath.stringByResolvingSymlinksInPath;
        if ([resolved hasPrefix:[resolvedRoot stringByAppendingString:@"/"]] &&
            ![resolved.lastPathComponent containsString:@"/"]) {
            NSString *rest = [resolved substringFromIndex:resolvedRoot.length + 1];
            if (![rest containsString:@"/"]) {
                return YES;
            }
        }
    }
    return NO;
}

- (void)uninstallInstalledApp:(LCInstalledApp *)app deleteData:(BOOL)deleteData completion:(void (^)(BOOL success, NSString *message))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        // Capture data containers BEFORE deleting the bundle:
        // dataContainerPathsForApp: reads LCDataUUID from the
        // bundle's LCAppInfo.plist, which is gone afterwards.
        // The resolution distinguishes "no data" from
        // "candidate data retained as ambiguous/shared":
        // both return no paths, but only the first may be
        // reported as data deleted.
        LCUpdaterDataContainerResolution dataResolution =
            LCUpdaterDataContainerResolutionNone;
        NSArray<NSString *> *dataPaths = deleteData
            ? [self dataContainerPathsForApp:app
                                  resolution:&dataResolution]
            : @[];
        NSString *dataRoot = [self dataContainerRootForShared:
            [self appIsShared:app]];
        NSMutableArray<NSString *> *appRoots = [NSMutableArray array];
        [appRoots addObject:[LCUpdaterHomePath()
            stringByAppendingPathComponent:@"Documents/Applications"]];
        NSString *group = LCUpdaterAppGroupPath();
        if (group.length) {
            [appRoots addObject:[[group stringByAppendingPathComponent:@"LiveContainer"]
                stringByAppendingPathComponent:@"Applications"]];
        }
        if (![app.bundlePath.pathExtension.lowercaseString isEqualToString:@"app"] ||
            !LCPathIsDirectChildOfRoots(app.bundlePath, appRoots)) {
            LCLogWarn(@"Uninstall refused, bundle outside Applications roots: %@",
                         app.bundlePath ?: @"");
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, LCLocalized(@"Could not delete the app files."));
            });
            return;
        }
        NSError *error = nil;
        if (![fm removeItemAtPath:app.bundlePath error:&error]) {
            NSString *message = LCUpdaterLocalizedErrorMessage(error) ?: LCLocalized(@"Could not delete the app files.");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, message); });
            return;
        }
        NSMutableArray<NSString *> *failed = [NSMutableArray array];
        if (deleteData) {
            for (NSString *path in dataPaths) {
                // Own root only, matching the resolution
                // above: a path in the other namespace is
                // never this app's to delete.
                if (!dataRoot.length ||
                    !LCPathIsDirectChildOfRoots(path,
                                                @[dataRoot])) {
                    [failed addObject:path.lastPathComponent];
                    continue;
                }
                NSError *dataError = nil;
                if (![fm removeItemAtPath:path error:&dataError]) {
                    [failed addObject:path.lastPathComponent];
                }
            }
        }
        // Refresh the snapshot so the list no longer shows the app; LC's
        // own app list still refreshes on next open.
        [self refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
            (void)snapshot;
        }];
        NSString *message;
        if (failed.count) {
            message = LCLocalizedFormat(@"App uninstalled, but these data folders could not be deleted: %@. Keychain leftovers cannot be removed from the plugin.", [failed componentsJoinedByString:LCLocalized(@", ")]);
            dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, message); });
            return;
        }
        if (deleteData &&
            dataResolution ==
                LCUpdaterDataContainerResolutionAmbiguousRetained) {
            // Privacy data is still on disk: say so instead
            // of the old false "App and data uninstalled".
            message = LCLocalized(@"App uninstalled, but app data was kept because it could not be verified as belonging to this copy alone. Keychain leftovers cannot be removed from the plugin; LiveContainer's app list refreshes on next open.");
            dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, message); });
            return;
        }
        message = deleteData
            ? LCLocalized(@"App and data uninstalled. Keychain leftovers cannot be removed from the plugin; LiveContainer's app list refreshes on next open.")
            : LCLocalized(@"App uninstalled, data kept. LiveContainer's app list refreshes on next open.");
        dispatch_async(dispatch_get_main_queue(), ^{ completion(YES, message); });
    });
}

#pragma mark - Persistence

- (NSUserDefaults *)defaults {
    return [NSUserDefaults standardUserDefaults];
}

static NSString * const kDisabledSourcesKey = @"LCAppUpdaterDisabledSources";
/// GitHub repos whose fetched Releases carried tweak assets.
/// Persisted so a disabled (never fetched) source keeps its
/// Import-as-Tweak marker instead of losing the rescue row.
static NSString * const kTweakAssetReposKey = @"LCAppUpdaterTweakAssetRepos";
/// Per-repo epoch of the last accepted marker write, so a
/// fetch that started before a newer fetch recorded its
/// marker cannot overwrite it when it finishes late.
static NSString * const kTweakAssetRepoStampsKey =
    @"LCAppUpdaterTweakAssetRepoStamps";
/// The device UDID and the pending (not-yet-proven) UDID
/// live in the Keychain (LCUpdaterTokenStore), never in
/// plaintext UserDefaults. The pending value is kept only
/// to prefill the dialog and is never sent anywhere:
/// authorized sources fetch with the stored UDID, so a
/// failed attempt with a different UDID cannot leak it to
/// them or re-lock them.
static NSString * const kUnlockedSourcesKey = @"LCAppUpdaterUnlockedSources";

/// Persisted-store write caps. Sanitizers cap what a
/// restore/corrupted store can read back at 1000 entries;
/// the add-one write paths below start from that capped
/// read, so without a cap here they persist 1001 and the
/// just-added entry (the user's own action) is the one
/// the next capped read drops when it sorts last. Trim
/// deterministically (sorted keys), always keeping the
/// key just written.
static void LCUpdaterTrimStoreToCap(
    NSMutableDictionary *store, NSUInteger cap,
    NSString *keepKey) {
    if (store.count <= cap) {
        return;
    }
    NSArray<NSString *> *ranked =
        [store.allKeys sortedArrayUsingSelector:
            @selector(compare:)];
    NSUInteger excess = store.count - cap;
    for (NSString *key in ranked) {
        if (excess == 0) {
            break;
        }
        if ([key isEqualToString:keepKey ?: @""]) {
            continue;
        }
        [store removeObjectForKey:key];
        excess--;
    }
}

/// Key-set stores (disabled sources, tweak-asset repos):
/// same cap rule, array form. 2000 matches the config-
/// backup per-collection restore cap.
static NSArray<NSString *> *LCUpdaterCappedKeyArray(
    NSSet<NSString *> *keys, NSString *keepKey) {
    NSArray<NSString *> *sorted =
        [keys.allObjects sortedArrayUsingSelector:
            @selector(compare:)];
    if (sorted.count <= 2000) {
        return sorted;
    }
    NSMutableArray<NSString *> *kept =
        [[sorted subarrayWithRange:NSMakeRange(0, 2000)]
            mutableCopy];
    // keepKey names the key just written; on a removal the key is
    // deliberately absent from the set, and forcing it into the
    // capped array would resurrect the entry just removed
    // (re-disabling a source the user just enabled at the cap).
    if (keepKey.length && [keys containsObject:keepKey] &&
        ![kept containsObject:keepKey]) {
        kept[kept.count - 1] = keepKey;
    }
    return kept;
}

- (NSString *)disabledKeyForJSONURL:(NSURL *)url {
    NSString *key = LCUpdaterCanonicalJSONSourceKey(url.absoluteString);
    return key.length ? key : (url.absoluteString.length
        ? [@"raw:" stringByAppendingString:url.absoluteString] : nil);
}
- (NSString *)disabledKeyForGitHubFullName:(NSString *)fullName {
    return LCUpdaterGitHubSourceKey(fullName);
}
- (NSSet<NSString *> *)disabledSourceKeys {
    NSArray *stored = LCSafeArray([[self defaults] arrayForKey:kDisabledSourcesKey]);
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (id item in stored ?: @[]) {
        NSString *key = LCSafeString(item);
        if (key.length) { [keys addObject:key]; }
    }
    return keys;
}
- (BOOL)isJSONSourceEnabled:(NSURL *)url {
    NSString *key = [self disabledKeyForJSONURL:url];
    return !key.length || ![[self disabledSourceKeys] containsObject:key];
}
- (BOOL)isGitHubSourceEnabled:(NSString *)fullName {
    NSString *key = [self disabledKeyForGitHubFullName:fullName];
    return !key.length || ![[self disabledSourceKeys] containsObject:key];
}
- (BOOL)isSourceEnabled:(LCSourceStatus *)status {
    if (!status) { return YES; }
    return status.isGitHub
        ? [self isGitHubSourceEnabled:status.gitHubFullName]
        : [self isJSONSourceEnabled:status.url];
}
- (void)bumpStateGeneration {
    @synchronized (_persistLock) {
        _stateGeneration++;
    }
}
/// Assign + sequence bump as one locked step; every
/// latestSnapshot write goes through here so a full build
/// can tell that a newer snapshot landed while it ran.
/// Callers that must check-then-assign hold _persistLock
/// across both (@synchronized recurses).
/// Publication is the SOLE broadcast of
/// LCUpdaterSnapshotDidRefreshNotification (main queue):
/// several publish paths have no UI completion to post
/// from — a config restore's refresh, a stale rebuild's
/// result, a single-source merge — and without this the
/// Sources spinner spun forever and Browse/badge stayed
/// on the pre-publish snapshot. Completions must not
/// re-post what they are handed: an early-released waiter
/// or a cache-first paint can hold a snapshot that is not
/// (or no longer) the published one, and re-posting it
/// defeated the superseded-skip below and regressed every
/// page. A publish superseded before its broadcast runs
/// is skipped: the newer publish queued its own
/// broadcast, and applying the stale one after it would
/// regress every page.
- (void)publishSnapshot:(LCUpdaterSnapshot *)snapshot {
    @synchronized (_persistLock) {
        self.latestSnapshot = snapshot;
        _publishSequence++;
    }
    if (!snapshot) { return; }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!LCUpdaterSnapshotIsPublished(
                snapshot, self.latestSnapshot)) {
            return;
        }
        [[NSNotificationCenter defaultCenter]
            postNotificationName:
                LCUpdaterSnapshotDidRefreshNotification
                          object:snapshot];
    });
}
- (NSUInteger)stateGeneration {
    @synchronized (_persistLock) {
        return _stateGeneration;
    }
}
- (void)noteInstalledReleaseAliasChanged {
    [self bumpStateGeneration];
}
- (NSUInteger)noteRestoredConfiguration {
    [self bumpStateGeneration];
    return [self stateGeneration];
}
- (void)setSourceEnabled:(BOOL)enabled forStatus:(LCSourceStatus *)status {
    NSString *key = status.isGitHub
        ? [self disabledKeyForGitHubFullName:status.gitHubFullName]
        : [self disabledKeyForJSONURL:status.url];
    if (!key.length) { return; }
    @synchronized (_persistLock) {
        NSMutableSet<NSString *> *keys = [[self disabledSourceKeys] mutableCopy];
        if (enabled) { [keys removeObject:key]; } else { [keys addObject:key]; }
        [[self defaults] setObject:LCUpdaterCappedKeyArray(keys, key)
                            forKey:kDisabledSourcesKey];
    }
    status.enabled = enabled;
    [self bumpStateGeneration];
}
- (void)clearDisabledKey:(NSString *)key {
    if (!key.length) { return; }
    @synchronized (_persistLock) {
        NSMutableSet<NSString *> *keys = [[self disabledSourceKeys] mutableCopy];
        if ([keys containsObject:key]) {
            [keys removeObject:key];
            [[self defaults] setObject:LCUpdaterCappedKeyArray(keys, nil) forKey:kDisabledSourcesKey];
        }
    }
}
/// Persisted tweak-asset marker for a GitHub repo (see
/// kTweakAssetReposKey). Written on every successful Releases
/// apply; read when a status is prepared without a fetch
/// (disabled source, disk-cache snapshot).
- (BOOL)storedHasTweakAssetsForGitHubFullName:(NSString *)fullName {
    NSString *key = LCUpdaterGitHubSourceKey(fullName);
    if (!key.length) { return NO; }
    NSArray *stored = LCSafeArray([[self defaults] arrayForKey:kTweakAssetReposKey]);
    for (id item in stored ?: @[]) {
        if ([LCSafeString(item) isEqualToString:key]) { return YES; }
    }
    return NO;
}
- (void)storeHasTweakAssets:(BOOL)hasTweak
      forGitHubFullName:(NSString *)fullName {
    [self storeHasTweakAssets:hasTweak
           forGitHubFullName:fullName fetchStart:nil];
}
/// fetchStart: when the fetch that observed this marker
/// started (cache mtime for a disk-cache apply). A marker
/// stamped by a fetch that started later wins: this
/// older-start fetch finishing late must not overwrite it,
/// even inside its deadline. Nil fetchStart is an
/// unconditional writer (source removal) and stamps now,
/// so an in-flight fetch cannot resurrect the marker.
- (void)storeHasTweakAssets:(BOOL)hasTweak
      forGitHubFullName:(NSString *)fullName
             fetchStart:(NSDate * _Nullable)fetchStart {
    NSString *key = LCUpdaterGitHubSourceKey(fullName);
    if (!key.length) { return; }
    @synchronized (_persistLock) {
        // A fetch that started before this repo was deleted
        // (or whose repo is no longer configured) must not
        // resurrect the marker removal cleared — checked
        // here, under the lock, not by a racy pre-check at
        // the callsite. Nil fetchStart is the unconditional
        // writer (removal itself) and always passes.
        if (fetchStart &&
            (![self gitHubRepoStillConfigured:fullName] ||
             LCUpdaterDeletionTombstoneBlocks(
                 _sourceDeletionTombstones[key], fetchStart))) {
            return;
        }
        NSMutableDictionary *stamps = [LCSafeDictionary(
            [[self defaults]
                dictionaryForKey:kTweakAssetRepoStampsKey])
            mutableCopy] ?: [NSMutableDictionary dictionary];
        NSTimeInterval storedStamp =
            LCSafeNumber(stamps[key]).doubleValue;
        if (!LCUpdaterStampWriteAllowed(storedStamp,
                                        fetchStart)) {
            return;
        }
        // Stamp every accepted write with the FETCH START,
        // not completion time: a completion-time stamp
        // blocked a newer-start fetch that finished after
        // an older-start one (its start predated the stamp),
        // and re-applying a cached payload advanced the
        // stamp to now on every paint. Nil fetchStart (the
        // unconditional removal writer) stamps now.
        stamps[key] = @((fetchStart ?: [NSDate date])
                            .timeIntervalSince1970);
        if (stamps.count > 1000) {
            NSArray<NSString *> *ranked =
                [stamps.allKeys sortedArrayUsingComparator:
                    ^NSComparisonResult(NSString *a,
                                        NSString *b) {
                        if ([a isEqualToString:key]) {
                            return NSOrderedAscending;
                        }
                        if ([b isEqualToString:key]) {
                            return NSOrderedDescending;
                        }
                        NSTimeInterval timeA =
                            LCSafeNumber(stamps[a]).doubleValue;
                        NSTimeInterval timeB =
                            LCSafeNumber(stamps[b]).doubleValue;
                        if (timeA != timeB) {
                            return timeA > timeB
                                ? NSOrderedAscending
                                : NSOrderedDescending;
                        }
                        return [a compare:b];
                    }];
            for (NSString *stale in
                 [ranked subarrayWithRange:
                     NSMakeRange(1000, ranked.count - 1000)]) {
                [stamps removeObjectForKey:stale];
            }
        }
        [[self defaults] setObject:stamps
                            forKey:kTweakAssetRepoStampsKey];
        NSMutableSet<NSString *> *keys = [NSMutableSet set];
        NSArray *stored = LCSafeArray([[self defaults] arrayForKey:kTweakAssetReposKey]);
        for (id item in stored ?: @[]) {
            NSString *value = LCSafeString(item);
            if (value.length) { [keys addObject:value]; }
        }
        BOOL changed = hasTweak ? ![keys containsObject:key]
                                : [keys containsObject:key];
        if (!changed) { return; }
        if (hasTweak) { [keys addObject:key]; }
        else { [keys removeObject:key]; }
        [[self defaults] setObject:LCUpdaterCappedKeyArray(keys, key)
                            forKey:kTweakAssetReposKey];
    }
}

/// Placeholder status for a disabled source: listed (so detail can
/// re-enable it) but never fetched and carrying no apps.
- (LCSourceStatus *)disabledStatusForJSONURL:(NSURL *)url {
    LCSourceStatus *status = [[LCSourceStatus alloc] init];
    status.url = url;
    status.name = url.host.length ? url.host : LCLocalized(@"JSON Source");
    status.isGitHub = NO;
    status.enabled = NO;
    status.apps = @[];
    [self applyStoredHealthToStatus:status];
    // A disabled source is not failing: stored health timestamps
    // stay for the detail page, but the inherited failure message
    // must not pin a permanent warning banner / failed detail with
    // a Retry loop on a source the user turned off.
    status.errorMessage = nil;
    status.error = nil;
    status.errorMessageKey = nil;
    status.errorMessageArguments = nil;
    status.usedCache = NO;
    status.payloadSuccessfullyFetched = NO;
    return status;
}
- (LCSourceStatus *)disabledStatusForGitHubRepo:(LCGitHubRepo *)repo {
    LCSourceStatus *status = [[LCSourceStatus alloc] init];
    [self prepareStatus:status forGitHubRepo:repo];
    status.enabled = NO;
    status.apps = @[];
    [self applyStoredHealthToStatus:status];
    status.errorMessage = nil;
    status.error = nil;
    status.errorMessageKey = nil;
    status.errorMessageArguments = nil;
    status.usedCache = NO;
    status.payloadSuccessfullyFetched = NO;
    return status;
}

- (NSString *)deviceUDID {
    // C7: every value leaving here is sent (?udid=) and used
    // as cache identity, so it must pass UDIDIsValid first —
    // the probe below previously returned any >=20-char
    // string (whitespace / non-hex / wrong length included),
    // bypassing the redeem/recovery gate. Trim, validate,
    // and keep probing past an invalid candidate.
    NSCharacterSet *space =
        [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *stored = [LCSafeString(LCUpdaterDeviceUDIDRead())
        stringByTrimmingCharactersInSet:space];
    if (LCUpdaterUDIDIsValid(stored)) { return stored; }
    // LiveContainer may already know the UDID (signing/JIT setup);
    // read-only probe of its defaults, never written back.
    for (NSString *key in @[@"LCUDID", @"UDID", @"DeviceUDID", @"deviceUDID"]) {
        NSString *value = [LCSafeString([[self defaults] stringForKey:key])
            stringByTrimmingCharactersInSet:space];
        if (LCUpdaterUDIDIsValid(value)) { return value; }
    }
    return nil;
}
/// UDID to prefill the Unlock dialog: the last submitted one
/// when it has not been promoted yet, else the stored device
/// UDID. Prefill only — fetches never carry the pending value.
- (NSString *)unlockDialogUDID {
    NSString *pending =
        LCSafeString(LCUpdaterPendingDeviceUDIDRead());
    return pending.length ? pending : [self deviceUDID];
}
/// Stored unlock authorizations. Only exact keys
/// (LCUpdaterUnlockAuthorizationKey, "unlock:v1:…") authorize
/// sending the UDID; legacy canonical marks from before exact
/// scoping are ignored here and pruned on the next write — a
/// canonical key collapses http/https/www/proxy spellings, so it
/// cannot prove which exact URL the user redeemed for.
- (NSSet<NSString *> *)unlockedSourceKeys {
    NSArray *stored = LCSafeArray([[self defaults] arrayForKey:kUnlockedSourcesKey]);
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (id item in stored ?: @[]) {
        NSString *key = LCSafeString(item);
        if ([key hasPrefix:@"unlock:v1:"]) { [keys addObject:key]; }
    }
    return keys;
}
- (BOOL)isUnlockedJSONSource:(NSURL *)url {
    // Http-configured sources authorize via their https variant:
    // the key stored at redeem time is that variant's exact key.
    NSString *key = LCUpdaterUnlockAuthorizationKeyForSourceURL(url);
    return key.length &&
        [[self unlockedSourceKeys] containsObject:key];
}
/// YES only when a fetch of this source will actually carry
/// the UDID: authorized AND a UDID is known. Authorization
/// alone (UDID cleared/never stored) fetches the locked
/// payload, so cache choice and unlockedFetch must key on
/// this, never on authorization alone — otherwise the locked
/// payload lands in the unlocked cache labeled post-unlock.
- (BOOL)jsonSourceFetchIsUnlocked:(NSURL *)url {
    return [self fetchUDIDForJSONSource:url].length > 0;
}

/// The UDID a fetch of this source will carry, captured once:
/// the stored device UDID when this exact source is authorized,
/// else nil. Callers capture this before fetching and pass it
/// to the cache choice, so a UDID change mid-fetch can never
/// file the old UDID's payload under the new UDID's cache (or
/// label it as the new UDID's unlocked fetch).
- (NSString *)fetchUDIDForJSONSource:(NSURL *)url {
    NSString *udid = [self deviceUDID];
    return udid.length && [self isUnlockedJSONSource:url]
        ? udid : nil;
}

/// Whether a previous/cached status may stand in for a fetch
/// of this source as it would run now (see
/// LCUpdaterCachedStatusUsableForFetch).
- (BOOL)cachedStatus:(LCSourceStatus *)status
    usableForJSONSource:(NSURL *)url {
    NSString *fetchUDID = [self fetchUDIDForJSONSource:url];
    return LCUpdaterCachedStatusUsableForFetch(
        status.unlockedFetch, status.unlockedUDIDHash,
        fetchUDID.length > 0,
        fetchUDID.length ? LCSHA256Hex(fetchUDID) : nil);
}
/// Drop the unlock authorization for these exact URLs (source
/// removal / duplicate-merge drop), so re-adding the same URL
/// later does not silently inherit UDID sending. Legacy canonical
/// marks are pruned at the same time.
- (void)clearUnlockAuthorizationsForURLs:(NSArray<NSURL *> *)urls {
    NSMutableSet<NSString *> *drop = [NSMutableSet set];
    for (NSURL *url in urls) {
        NSString *key = LCUpdaterUnlockAuthorizationKeyForSourceURL(url);
        if (key.length) { [drop addObject:key]; }
    }
    @synchronized (_persistLock) {
        NSMutableSet<NSString *> *keys =
            [[self unlockedSourceKeys] mutableCopy];
        NSUInteger before = keys.count;
        [keys minusSet:drop];
        NSArray *stored = LCSafeArray(
            [[self defaults] arrayForKey:kUnlockedSourcesKey]);
        if (keys.count != before || stored.count != keys.count) {
            if (keys.count) {
                [[self defaults]
                    setObject:LCUpdaterCappedKeyArray(keys, nil)
                       forKey:kUnlockedSourcesKey];
            } else {
                [[self defaults] removeObjectForKey:kUnlockedSourcesKey];
            }
        }
    }
}
/// Source URL as fetched with the captured fetch UDID: a source
/// the user unlocked at exactly this configured URL gets ?udid=
/// (that is what makes the server fill in downloadURLs); every
/// other source is fetched as configured, except an embedded
/// ?udid=/?code= never travels over http in cleartext.
- (NSURL *)fetchURLForJSONSource:(NSURL *)url
                            udid:(NSString *)udid {
    if (!udid.length) {
        // Not an authorized unlock fetch: the configured URL,
        // except an embedded ?udid=/?code= never travels over
        // http in cleartext (https upgrade, else stripped).
        return LCUpdaterSafeFetchURLForConfiguredSourceURL(url);
    }
    // Https variant + ?udid=: an http-configured unlocked source
    // is fetched over https, never with the UDID in clear. No
    // safe unlock fetch means the safe configured URL, never
    // the verbatim http URL with its embedded items.
    return LCUpdaterUnlockFetchURL(url, udid)
        ?: LCUpdaterSafeFetchURLForConfiguredSourceURL(url);
}
/// One redeem/recovery at a time per authorization key, held
/// to completion: cancelling the waiting card leaves the work
/// running, and without this a second redeem could consume a
/// second code (or race the first one's persist). The second
/// attempt is refused immediately, never queued.
- (BOOL)beginUnlockForAuthorizationKey:(NSString *)key {
    if (!key.length) {
        return NO;
    }
    @synchronized (_persistLock) {
        if ([_unlockInFlightKeys containsObject:key]) {
            return NO;
        }
        [_unlockInFlightKeys addObject:key];
        return YES;
    }
}

- (void)endUnlockForAuthorizationKey:(NSString *)key {
    @synchronized (_persistLock) {
        [_unlockInFlightKeys removeObject:key ?: @""];
    }
}

/// Unlock preflight/recovery load, slot- and deadline-bound
/// like every other source fetch: it used to run with a nil
/// deadline outside the shared fetch cap, so a slow unlock
/// fetch finishing after a newer build recorded health for
/// the same source overwrote that health as a zombie. On
/// slot-wait timeout the loader is still called with the
/// passed deadline, which returns the timeout status
/// without fetching (fetchable NO: redeem refuses with the
/// code untouched, recovery reports not recovered).
- (NSArray<LCSourceApp *> *)loadUnlockSource:(NSURL *)url
                                     status:(LCSourceStatus *)status
                                 forcedUDID:(NSString *)forcedUDID {
    NSDate *fetchStart = [NSDate date];
    NSDate *deadline = [fetchStart
        dateByAddingTimeInterval:kSourceFetchDeadlineInterval];
    BOOL slotAcquired =
        [self acquireFetchSlotUntilDeadline:deadline];
    NSArray<LCSourceApp *> *apps =
        [self loadJSONSource:url status:status
                  forcedUDID:forcedUDID
                    deadline:deadline fetchStart:fetchStart];
    if (slotAcquired) {
        [self releaseFetchSlot];
    }
    return apps;
}

/// Whether this exact JSON source spelling is still in
/// the stored source list. Exact, not canonical: after a
/// duplicate-merge migration the dropped spelling is no
/// longer configured, and an in-flight fetch for it must
/// not rewrite its (removed) cache file as an orphan a
/// later re-add of that spelling would serve. Reads the
/// stored list directly, never jsonSourceURLs (its merge
/// writeback/migration must not run inside a fetch's
/// persist gate). Caller holds _persistLock, making the
/// check atomic against the removal persist (same lock):
/// a fetch write either lands wholly before the removal
/// (which then clears cache/health) or sees the source
/// gone and stands down.
- (BOOL)jsonSourceStillConfigured:(NSURL *)url {
    if (!url.absoluteString.length) {
        return NO;
    }
    NSArray *stored = LCSafeArray([[self defaults]
        arrayForKey:LCUpdaterJSONSourceDefaultsKey]);
    for (id item in stored ?: @[]) {
        NSString *text = [LCSafeString(item)
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        // Compare parsed forms: a stored spelling written
        // by LiveContainer may not be NSURL-normalized,
        // while the fetch URL always is.
        NSURL *storedURL = text.length
            ? LCSafeURL(text, nil) : nil;
        if ([storedURL.absoluteString
                isEqualToString:url.absoluteString]) {
            return YES;
        }
        // Canonical variants are the same source everywhere
        // else (dedupe, delete, health keys): a stored
        // respelling written by LiveContainer while this
        // fetch ran must not read as "deleted" and block
        // its cache/health writes.
        NSString *storedKey = storedURL
            ? LCUpdaterCanonicalJSONSourceKey(
                  storedURL.absoluteString) : nil;
        NSString *key =
            LCUpdaterCanonicalJSONSourceKey(url.absoluteString);
        if (storedKey.length && key.length &&
            [storedKey isEqualToString:key]) {
            return YES;
        }
    }
    return NO;
}

/// GitHub counterpart: repo identity is the full name,
/// case-insensitive everywhere. Stored entries read
/// directly (no merge writeback inside a persist gate).
/// Caller holds _persistLock (see above).
- (BOOL)gitHubRepoStillConfigured:(NSString *)fullName {
    if (!fullName.length) {
        return NO;
    }
    NSArray *stored = LCSafeArray([[self defaults]
        arrayForKey:LCUpdaterGitHubReposDefaultsKey]);
    for (id item in stored ?: @[]) {
        LCGitHubRepo *repo = [LCGitHubRepo fromDictionary:item];
        if (repo &&
            [repo.fullName caseInsensitiveCompare:fullName] ==
                NSOrderedSame) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)sourceStillConfiguredForStatus:(LCSourceStatus *)status {
    if (!status) {
        return NO;
    }
    return status.isGitHub
        ? [self gitHubRepoStillConfigured:status.gitHubFullName]
        : [self jsonSourceStillConfigured:status.url];
}

/// Record a deletion tombstone (see the ivar). Called at
/// the START of source removal, before the list persist
/// and artifact clearing: a fetch write landing before
/// the tombstone is cleared by the removal that follows;
/// one landing after is blocked by the tombstone (its
/// fetch started earlier) or by the still-configured
/// check (it started after the persist). Pruned to the
/// last hour / 1000 entries on insert — a fetch (75 s
/// deadline, bounded request timeouts) cannot still be
/// landing an hour later, and the re-added source's own
/// fetches start after the tombstone either way.
- (void)noteSourceDeletionTombstoneForKey:(NSString *)key {
    if (!key.length) {
        return;
    }
    @synchronized (_persistLock) {
        NSDate *now = [NSDate date];
        _sourceDeletionTombstones[key] = now;
        NSDate *cutoff = [now dateByAddingTimeInterval:-3600];
        for (NSString *stale in
             [_sourceDeletionTombstones.allKeys copy]) {
            if ([_sourceDeletionTombstones[stale]
                    compare:cutoff] == NSOrderedAscending) {
                [_sourceDeletionTombstones
                    removeObjectForKey:stale];
            }
        }
        while (_sourceDeletionTombstones.count > 1000) {
            NSString *oldestKey = nil;
            NSDate *oldest = nil;
            for (NSString *candidate in
                 _sourceDeletionTombstones) {
                NSDate *date =
                    _sourceDeletionTombstones[candidate];
                if (!oldest ||
                    [date compare:oldest] ==
                        NSOrderedAscending) {
                    oldest = date;
                    oldestKey = candidate;
                }
            }
            if (!oldestKey) {
                break;
            }
            [_sourceDeletionTombstones
                removeObjectForKey:oldestKey];
        }
    }
}

/// Caller holds _persistLock.
- (BOOL)deletionTombstoneBlocksStatus:(LCSourceStatus *)status
                           fetchStart:(NSDate *)fetchStart {
    NSString *key = [self healthKeyForStatus:status];
    if (!key.length) {
        return NO;
    }
    return LCUpdaterDeletionTombstoneBlocks(
        _sourceDeletionTombstones[key], fetchStart);
}

/// Snapshot refreshedAt, honestly: the newest
/// lastSuccessAt among sources whose payload was
/// successfully fetched, nil when none was. Assembly
/// time / cache mtimes / failure times never pose as a
/// refresh.
- (NSDate *)honestRefreshedAtForStatuses:
    (NSArray<LCSourceStatus *> *)statuses {
    NSMutableArray<NSDictionary *> *facts =
        [NSMutableArray arrayWithCapacity:statuses.count];
    for (LCSourceStatus *status in statuses ?: @[]) {
        NSMutableDictionary *fact = [NSMutableDictionary
            dictionaryWithObject:
                @(status.payloadSuccessfullyFetched)
                          forKey:@"fetched"];
        if (status.lastSuccessAt) {
            fact[@"lastSuccessAt"] = status.lastSuccessAt;
        }
        [facts addObject:fact];
    }
    return LCUpdaterRefreshedAtFromFetchFacts(facts);
}

/// Whether a source this authorization would actually unlock
/// is still configured: a stored entry whose authorization
/// key (https variant, exact) equals `key`. Checked at
/// persist time so removing the source during a redeem does
/// not resurrect its authorization (re-adding it later must
/// not silently resume UDID sending). Caller holds
/// _persistLock, making check-and-write atomic against the
/// removal write (which takes the same lock, and whose
/// authorization clear runs after it either way).
- (BOOL)unlockAuthorizationStillConfigured:(NSString *)key {
    if (!key.length) {
        return NO;
    }
    NSArray *stored = LCSafeArray([[self defaults]
        arrayForKey:LCUpdaterJSONSourceDefaultsKey]);
    for (id item in stored ?: @[]) {
        NSString *text = [LCSafeString(item)
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSURL *url = text.length ? LCSafeURL(text, nil) : nil;
        NSString *storedKey =
            LCUpdaterUnlockAuthorizationKeyForSourceURL(url);
        if (storedKey.length &&
            [storedKey isEqualToString:key]) {
            return YES;
        }
    }
    return NO;
}

/// Still-configured AND still-enabled gate for the fetched
/// unlock payload's seed-pending observation. Passed to
/// LCUpdaterClearSeedPendingFollowsForFetchedUnlockStatus as
/// a block it evaluates on the main queue immediately
/// before mutating the pending store, so a removal/disable
/// landing while the preflight fetch ran — or while the
/// clear waited for the main queue — is honored. The
/// _persistLock is taken only for this read, never held
/// across the clear's dispatch_sync to the main queue.
- (BOOL)unlockGateStillPassesForAuthorizationKey:(NSString *)key
                                       sourceURL:(NSURL *)sourceURL {
    @synchronized (_persistLock) {
        return [self unlockAuthorizationStillConfigured:key] &&
            [self isJSONSourceEnabled:sourceURL];
    }
}

/// Keep the entered UDID as soon as the user submits Unlock
/// (redeem or blank-code recovery, after validation),
/// regardless of the outcome: a failed redeem / unconfirmed
/// recovery must not lose it, or the dialog comes back empty
/// and the user retypes it every attempt. Where it is kept
/// depends on what a failure would break: with no authorized
/// source yet, nothing fetches with the stored UDID, so it is
/// stored directly. Once any source is authorized, a different
/// UDID is kept pending (prefill only) until a redeem/recovery
/// actually succeeds — storing it at once would send the
/// unproven value to every authorized source on its next
/// refresh, beyond the hosts the dialog disclosed, and a
/// mistyped UDID would re-lock them all. Promotion happens in
/// persistUnlockAuthorizationForSourceURL:udid:. Only ever
/// called on submit, never on typing or cancel.
- (void)storeSubmittedUDID:(NSString *)udid
            forSourceURL:(NSURL *)sourceURL {
    NSString *trimmedUDID = [udid stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!LCUpdaterUDIDIsValid(trimmedUDID)) {
        return;
    }
    // Decision and write under one lock: a concurrent unlock
    // succeeding between the authorized-source check and the
    // direct store would otherwise let this unproven UDID
    // overwrite the proven one and reach the newly authorized
    // source. @synchronized is recursive, so the nested
    // stores below are safe.
    @synchronized (_persistLock) {
        NSString *current = [self deviceUDID];
        if (current.length &&
            [current caseInsensitiveCompare:trimmedUDID] ==
                NSOrderedSame) {
            // Submitting the stored UDID supersedes any stale
            // pending value from an earlier failed attempt.
            LCUpdaterPendingDeviceUDIDWrite(nil);
            return;
        }
        if ([self unlockedSourceKeys].count == 0) {
            [self storeDeviceUDID:trimmedUDID
                   forSourceURL:sourceURL];
            return;
        }
        LCUpdaterPendingDeviceUDIDWrite(trimmedUDID);
    }
}

/// Promote a UDID to the stored device UDID (success path, or
/// submit when nothing is authorized yet). A UDID change drops
/// the old UDID's unlocked caches and unlabels snapshot
/// statuses, since authorized sources fetch with the stored
/// UDID from this moment.
- (void)storeDeviceUDID:(NSString *)udid
         forSourceURL:(NSURL *)sourceURL {
    NSString *trimmedUDID = [udid stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!LCUpdaterUDIDIsValid(trimmedUDID)) {
        return;
    }
    // Promotion supersedes any pending value, matching or
    // not: a stale pending UDID must not keep prefilling the
    // dialog after a different UDID proved itself.
    @synchronized (_persistLock) {
        LCUpdaterPendingDeviceUDIDWrite(nil);
    }
    NSString *previousUDID = [self deviceUDID];
    BOOL udidChanged = previousUDID.length &&
        [previousUDID caseInsensitiveCompare:trimmedUDID] !=
            NSOrderedSame;
    if (udidChanged) {
        // Unlocked payloads are per-UDID: drop every configured
        // source's unlocked cache under the old UDID and stop
        // labeling current statuses as unlocked fetches, or the
        // previous UDID's downloadURLs keep being served.
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        NSMutableArray<NSURL *> *urls =
            [[self jsonSourceURLs] mutableCopy];
        if (sourceURL) {
            [urls addObject:sourceURL];
        }
        for (NSURL *url in urls) {
            if (!url.absoluteString.length ||
                [seen containsObject:url.absoluteString]) {
                continue;
            }
            [seen addObject:url.absoluteString];
            NSURL *cache = [self cacheFileURLForJSONSource:url
                                              unlockedUDID:previousUDID];
            [self removeCacheAndRedirectBaseAtURL:cache];
        }
        @synchronized (_persistLock) {
            for (LCSourceStatus *status in
                 self.latestSnapshot.jsonStatuses ?: @[]) {
                status.unlockedFetch = NO;
                status.unlockedUDIDHash = nil;
            }
        }
    }
    NSString *storedUDID =
        LCSafeString(LCUpdaterDeviceUDIDRead());
    if (![storedUDID isEqualToString:trimmedUDID]) {
        @synchronized (_persistLock) {
            LCUpdaterDeviceUDIDWrite(trimmedUDID);
        }
        if (udidChanged) {
            // Authorized fetches now carry a different UDID:
            // in-flight snapshot work classified under the
            // old one must not publish over this change.
            [self bumpStateGeneration];
        }
    }
}

/// Persist UDID + exact authorization for a configured source
/// URL (https variant when configured over http) and drop the
/// locked disk cache. Shared by redeem and UDID-only recovery.
/// Returns NO, writing no authorization and promoting no
/// UDID, when the source is no longer configured (removed
/// while the redeem/recovery ran).
- (BOOL)persistUnlockAuthorizationForSourceURL:(NSURL *)sourceURL
                                          udid:(NSString *)udid {
    NSString *key =
        LCUpdaterUnlockAuthorizationKeyForSourceURL(sourceURL);
    NSString *trimmedUDID = [udid stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    @synchronized (_persistLock) {
        // Authoritative re-check, atomic with promotion and
        // the authorization write: a source removed while the
        // redeem/recovery ran wins, and its UDID is not
        // promoted over the one other authorized sources use.
        if (![self unlockAuthorizationStillConfigured:key]) {
            return NO;
        }
        // Promotion: a pending UDID becomes the stored device
        // UDID only now that the unlock succeeded for a still-
        // configured source. Idempotent when the submit-time
        // store already promoted it. (@synchronized recurses.)
        [self storeDeviceUDID:trimmedUDID forSourceURL:sourceURL];
        if (trimmedUDID.length) {
            LCUpdaterDeviceUDIDWrite(trimmedUDID);
        }
        NSMutableSet<NSString *> *keys =
            [[self unlockedSourceKeys] mutableCopy];
        if (key.length) {
            [keys addObject:key];
        }
        if (keys.count) {
            [[self defaults]
                setObject:LCUpdaterCappedKeyArray(keys, key)
                   forKey:kUnlockedSourcesKey];
        } else {
            [[self defaults] removeObjectForKey:kUnlockedSourcesKey];
        }
    }
    // The pre-unlock disk cache must never be served as the
    // post-unlock refresh result: unlocked fetches use a
    // separate cache file, and the locked one is dropped.
    NSURL *lockedCache =
        [self cacheFileURLForJSONSource:sourceURL unlocked:NO];
    [self removeCacheAndRedirectBaseAtURL:lockedCache];
    [self bumpStateGeneration];
    return YES;
}

/// Recovery verdict for one fetched payload (shared by the
/// blank-code recovery and the redeem preflight, which is
/// the same fetch): the target app downloadable is the
/// proof. Identity is resolved over the whole payload by
/// LCUpdaterUnlockRecoveryShouldMarkForAppFacts, with the
/// tapped target's locked-undownloadable pre-state (the only
/// state Unlock is offered in) so a server that drops the
/// lock flag on unlock still proves recovery for a
/// blank-bundle listing — an exact bundle-ID listing
/// outranks same-named neighbours, so a
/// downloadable name collision beside the still-locked
/// target never proves recovery (and never gates the
/// redeem). The out params report the payload facts the
/// preflight's is-this-source gate needs (target present /
/// any locked-flagged app present), from the same pass.
- (BOOL)unlockRecoveryShouldMarkForApps:(NSArray<LCSourceApp *> *)apps
                       bundleIdentifier:(NSString *)bundleIdentifier
                                appName:(NSString *)appName
         targetWasLockedUndownloadable:(BOOL)targetWasLockedUndownloadable
                          targetPresent:(BOOL *)outTargetPresent
                       anyLockedPresent:(BOOL *)outAnyLockedPresent {
    NSMutableArray<NSDictionary *> *facts =
        [NSMutableArray arrayWithCapacity:apps.count];
    for (LCSourceApp *app in apps ?: @[]) {
        BOOL downloadable = NO;
        for (LCSourceVersion *version in app.versions ?: @[]) {
            // A rejected download URL is present but
            // unusable; counting it would mark the source
            // unlocked on a payload that cannot download.
            if (!version.downloadRejected &&
                LCUpdaterEvaluateArchiveDownloadURL(
                    version.downloadURL,
                    version.sourceURL ?: app.sourceURL,
                    app.isGitHub).allowed) {
                downloadable = YES;
                break;
            }
        }
        NSMutableDictionary *fact = [NSMutableDictionary
            dictionaryWithDictionary:@{
                @"locked": @(app.locked),
                @"downloadable": @(downloadable),
            }];
        if (app.bundleIdentifier) {
            fact[@"bundleIdentifier"] = app.bundleIdentifier;
        }
        if (app.name) {
            fact[@"name"] = app.name;
        }
        [facts addObject:fact];
    }
    return LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
        facts, bundleIdentifier, appName,
        targetWasLockedUndownloadable,
        outTargetPresent, outAnyLockedPresent);
}

- (void)redeemUnlockCode:(NSString *)code
                    udid:(NSString *)udid
               unlockURL:(NSURL *)unlockURL
               sourceURL:(NSURL *)sourceURL
        bundleIdentifier:(NSString *)bundleIdentifier
                 appName:(NSString *)appName
targetWasLockedUndownloadable:(BOOL)targetWasLockedUndownloadable
              completion:(void (^)(BOOL, NSString * _Nullable))completion {
    void (^done)(BOOL, NSString *) = ^(BOOL success, NSString *message) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(success, message);
            });
        }
    };
    if (!LCUpdaterURLIsHTTPS(unlockURL) ||
        !LCUpdaterIconURLAllowed(unlockURL)) {
        // Source-controlled unlockURL: https + public host
        // only, never LAN/loopback (review 2026-12-26).
        done(NO, LCLocalized(@"Unlock requires an HTTPS address."));
        return;
    }
    NSString *authorizationKey =
        LCUpdaterUnlockAuthorizationKeyForSourceURL(sourceURL);
    if (!authorizationKey) {
        // No authorization could be persisted for this source
        // (userinfo / non-http(s) configured URL): refuse BEFORE
        // redeeming, or the code is consumed server-side while
        // the source stays locked and a retry only reports the
        // code as already used.
        done(NO, LCLocalized(@"Unlock requires an HTTPS address."));
        return;
    }
    if (!LCUpdaterUDIDIsValid(udid)) {
        // Refuse before anything is stored or sent: redeeming
        // would bind the code to a mistyped UDID.
        done(NO, LCLocalized(
            @"That UDID does not look valid. Check it and try again."));
        return;
    }
    NSURL *redeemURL = LCUpdaterUnlockRedeemURL(unlockURL, udid, code);
    if (!redeemURL) {
        done(NO, LCLocalized(@"Enter the UDID and unlock code."));
        return;
    }
    if (![self beginUnlockForAuthorizationKey:authorizationKey]) {
        done(NO, LCLocalized(
            @"An unlock for this source is already in progress."));
        return;
    }
    NSString *trimmedUDID = [udid stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // Submitted and validated: keep the UDID whatever the
    // preflight/redeem outcome (see storeSubmittedUDID:).
    [self storeSubmittedUDID:trimmedUDID forSourceURL:sourceURL];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Released before the completion runs, so a follow-up
        // attempt from the completion handler is not refused
        // by its own predecessor.
        void (^finish)(BOOL, NSString *) =
            ^(BOOL success, NSString *message) {
            [self endUnlockForAuthorizationKey:authorizationKey];
            done(success, message);
        };
        // Preflight EVERY scheme before spending the code.
        // The preflight is the blank-code recovery fetch
        // (https variant + ?udid=, the exact fetch
        // authorization will use):
        // - Already authorized for the entered UDID recovers
        //   without the code. Gating this on http left https
        //   sources redeeming a second code when the user
        //   re-entered one after a successful redeem whose
        //   refresh was cancelled / never landed (the app
        //   still showed locked, so Unlock was offered
        //   again), and when the local authorization was
        //   lost but the server still honors the UDID.
        // - A fetch that fails, or a payload that is not
        //   actually this source, refuses with the code
        //   untouched: redeeming first could consume it for
        //   a dead https variant (http-configured source) or
        //   a refresh payload that will never show the
        //   unlocked app. "Fetchable" alone is not enough —
        //   {}, apps: [] and error objects parse as a
        //   successful fetch with zero apps, so the payload
        //   must also pass the is-this-source gate
        //   (non-empty, target or a locked app present).
        // - Fetchable, this source, still locked proceeds:
        //   including a locally-authorized source the server
        //   no longer honors, where a fresh code must work.
        {
            LCSourceStatus *preflightStatus =
                [[LCSourceStatus alloc] init];
            NSArray<LCSourceApp *> *preflightApps =
                [self loadUnlockSource:sourceURL
                                status:preflightStatus
                            forcedUDID:trimmedUDID];
            BOOL fetchable =
                preflightStatus.payloadSuccessfullyFetched &&
                !preflightStatus.usedCache &&
                !preflightStatus.errorMessage.length;
            BOOL targetPresent = NO;
            BOOL anyLockedPresent = NO;
            BOOL shouldMark = fetchable &&
                [self unlockRecoveryShouldMarkForApps:preflightApps
                                     bundleIdentifier:bundleIdentifier
                                              appName:appName
                       targetWasLockedUndownloadable:
                           targetWasLockedUndownloadable
                                        targetPresent:&targetPresent
                                     anyLockedPresent:&anyLockedPresent];
            BOOL payloadIsSource = fetchable &&
                LCUpdaterUnlockPreflightPayloadIsSource(
                    preflightApps.count, targetPresent,
                    anyLockedPresent);
            LCUpdaterUnlockPreflightDecision decision =
                LCUpdaterUnlockPreflightDecide(
                    fetchable, payloadIsSource, shouldMark);
            if (decision !=
                    LCUpdaterUnlockPreflightRefuseCodeUntouched) {
                // The preflight is a successfully fetched
                // seed-pending observation, not a throwaway
                // probe: every seed-pending followed app it
                // lists still locked (no downloadable version
                // anywhere) clears pending without a baseline
                // NOW — persisted synchronously, before the
                // redeem below and before any post-unlock
                // refresh — or that refresh seeds the unlocked
                // version as the baseline and the unlock never
                // alerts. A kill or a failed redeem after this
                // point keeps the clear. A refused preflight
                // (payload not proven to be this source)
                // observes nothing, and the still-configured/
                // enabled gate is evaluated inside the clear
                // on the main queue, immediately before it
                // mutates — checking it here, on this
                // background queue, would miss a removal/
                // disable landing before the clear runs.
                LCUpdaterClearSeedPendingFollowsForFetchedUnlockStatus(
                    preflightStatus, ^BOOL {
                        return [self
                            unlockGateStillPassesForAuthorizationKey:
                                authorizationKey
                                                           sourceURL:
                                                               sourceURL];
                    });
            }
            if (decision ==
                    LCUpdaterUnlockPreflightRefuseCodeUntouched) {
                finish(NO, LCLocalized(
                    @"This source could not be verified, so your unlock code was not used. Try again later."));
                return;
            }
            if (decision ==
                    LCUpdaterUnlockPreflightRecoveredWithoutCode) {
                BOOL persisted =
                    [self persistUnlockAuthorizationForSourceURL:sourceURL
                                                            udid:trimmedUDID];
                if (persisted) {
                    LCLogDebug(
                        @"Source unlock recovered for UDID (source %@)",
                        LCUpdaterDiagnosticSourceOrigin(sourceURL));
                    finish(YES, nil);
                } else {
                    finish(NO, LCLocalized(
                        @"The source was removed, so the unlock was not applied. Re-add the source and leave the code blank to check without using a code."));
                }
                return;
            }
        }
        NSHTTPURLResponse *response = nil;
        NSError *error = nil;
        NSData *data = [self fetchURL:redeemURL
                              headers:@{@"User-Agent": kEncryptedSourceUserAgent}
                        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                             response:&response error:&error];
        NSString *message = nil;
        BOOL success = LCUpdaterParseUnlockResponseWithStatus(
            data, response ? response.statusCode : 0, &message);
        if (!success && !message.length) {
            message = LCUpdaterLocalizedErrorMessage(error).length
                ? LCUpdaterLocalizedErrorMessage(error)
                : LCLocalized(@"Unlock failed. Check the code and try again.");
        }
        if (success) {
            BOOL persisted =
                [self persistUnlockAuthorizationForSourceURL:sourceURL
                                                        udid:trimmedUDID];
            if (persisted) {
                LCLogDebug(@"Source unlocked for UDID (source %@)",
                             LCUpdaterDiagnosticSourceOrigin(sourceURL));
            } else {
                // Removed mid-redeem: the code is spent
                // server-side, but no authorization is
                // resurrected for a source that is gone; the
                // blank-code check recovers after re-adding.
                success = NO;
                message = LCLocalized(
                    @"The source was removed, so the unlock was not applied. Re-add the source and leave the code blank to check without using a code.");
            }
        }
        finish(success, message);
    });
}

- (void)recoverUnlockForSourceURL:(NSURL *)sourceURL
                             udid:(NSString *)udid
                 bundleIdentifier:(NSString *)bundleIdentifier
                          appName:(NSString *)appName
   targetWasLockedUndownloadable:(BOOL)targetWasLockedUndownloadable
                       completion:(void (^)(BOOL recovered))completion {
    void (^done)(BOOL) = ^(BOOL recovered) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(recovered);
            });
        }
    };
    NSString *trimmedUDID = [udid stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *authorizationKey =
        LCUpdaterUnlockAuthorizationKeyForSourceURL(sourceURL);
    if (!sourceURL || !LCUpdaterUDIDIsValid(trimmedUDID) ||
        !authorizationKey) {
        done(NO);
        return;
    }
    if (![self beginUnlockForAuthorizationKey:authorizationKey]) {
        done(NO);
        return;
    }
    // Submitted and validated: keep the UDID even when this
    // check cannot confirm the unlock (see storeSubmittedUDID:).
    [self storeSubmittedUDID:trimmedUDID forSourceURL:sourceURL];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCSourceStatus *status = [[LCSourceStatus alloc] init];
        NSArray<LCSourceApp *> *apps =
            [self loadUnlockSource:sourceURL
                            status:status
                        forcedUDID:trimmedUDID];
        BOOL fetchable = status.payloadSuccessfullyFetched &&
            !status.usedCache && !status.errorMessage.length;
        BOOL targetPresent = NO;
        BOOL anyLockedPresent = NO;
        BOOL recovered = fetchable &&
            [self unlockRecoveryShouldMarkForApps:apps
                                 bundleIdentifier:bundleIdentifier
                                          appName:appName
                   targetWasLockedUndownloadable:
                       targetWasLockedUndownloadable
                                    targetPresent:&targetPresent
                                 anyLockedPresent:&anyLockedPresent];
        if (fetchable &&
            LCUpdaterUnlockPreflightPayloadIsSource(
                apps.count, targetPresent, anyLockedPresent)) {
            // Same fetched seed-pending observation as the
            // redeem preflight, generally: a still-locked
            // recovery payload clears pending (no baseline,
            // persisted synchronously) for every seed-pending
            // followed app it lists locked, before the
            // authorization persist / post-unlock refresh —
            // so a later redeem, or this recovery succeeding
            // for another app in the source, alerts instead
            // of seeding the unlocked version as the floor.
            // An empty/unrelated payload is not proven to be
            // this source and observes nothing; the
            // still-configured/enabled gate is evaluated
            // inside the clear on the main queue (see the
            // preflight), not here.
            LCUpdaterClearSeedPendingFollowsForFetchedUnlockStatus(
                status, ^BOOL {
                    return [self
                        unlockGateStillPassesForAuthorizationKey:
                            authorizationKey
                                                       sourceURL:
                                                           sourceURL];
                });
        }
        if (recovered) {
            recovered =
                [self persistUnlockAuthorizationForSourceURL:sourceURL
                                                        udid:trimmedUDID];
            if (recovered) {
                LCLogDebug(
                    @"Source unlock recovered for UDID (source %@)",
                    LCUpdaterDiagnosticSourceOrigin(sourceURL));
            }
        }
        [self endUnlockForAuthorizationKey:authorizationKey];
        done(recovered);
    });
}

- (NSArray<NSURL *> *)jsonSourceURLs {
    NSArray *merged = nil;
    // Hold the persist lock across read-merge-write: reading the
    // stored list outside the lock and writing the merged list
    // inside it could resurrect a source another writer removed
    // (or drop one it added) between the read and the write.
    @synchronized (_persistLock) {
        NSArray *stored = LCSafeArray([[self defaults]
            arrayForKey:LCUpdaterJSONSourceDefaultsKey]);
        BOOL changed = NO;
        merged = LCUpdaterMergedJSONSourceEntries(stored, &changed);
        if (changed) {
            // Merge existing duplicates on load and write the
            // cleaned list back, so the duplicate does not
            // reappear next launch (or in LiveContainer's own
            // Sources page, which shares this defaults key).
            // Unknown entries survive verbatim. Cache/health
            // recorded under a dropped spelling migrate to the
            // survivor (and the dropped cache is removed, so a
            // later delete/re-add cannot resurrect it).
            NSMutableDictionary<NSString *, NSURL *> *survivorByKey =
                [NSMutableDictionary dictionary];
            for (id item in merged) {
                NSURL *url = LCSafeURL(LCSafeString(item), nil);
                NSString *key = url
                    ? LCUpdaterCanonicalJSONSourceKey(url.absoluteString)
                    : nil;
                if (key.length && !survivorByKey[key]) {
                    survivorByKey[key] = url;
                }
            }
            for (id item in stored ?: @[]) {
                NSURL *url = LCSafeURL(LCSafeString(item), nil);
                NSString *key = url
                    ? LCUpdaterCanonicalJSONSourceKey(url.absoluteString)
                    : nil;
                NSURL *survivor = key.length ? survivorByKey[key] : nil;
                if (survivor &&
                    ![url.absoluteString
                        isEqualToString:survivor.absoluteString]) {
                    [self migrateJSONSourceArtifactsFromURL:url
                                                      toURL:survivor];
                }
            }
            [[self defaults] setObject:merged
                                forKey:LCUpdaterJSONSourceDefaultsKey];
        }
    }
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (id item in merged) {
        NSURL *url = LCSafeURL(LCSafeString(item), nil);
        if (url) {
            [urls addObject:url];
        }
    }
    return urls;
}

- (void)persistJSONSourceURLs:(NSArray<NSURL *> *)urls {
    @synchronized (_persistLock) {
        // Dedupe at the write choke point too, and preserve stored
        // entries this plugin does not understand (the defaults key
        // is shared with LiveContainer) instead of rewriting the
        // list from parsed URLs alone.
        NSMutableSet<NSString *> *desired = [NSMutableSet set];
        NSMutableArray<NSString *> *strings = [NSMutableArray array];
        for (NSURL *url in urls) {
            if (![url isKindOfClass:[NSURL class]] ||
                url.absoluteString.length == 0) {
                continue;
            }
            NSString *key = LCUpdaterCanonicalJSONSourceKey(url.absoluteString)
                ?: [@"raw:" stringByAppendingString:url.absoluteString];
            if ([desired containsObject:key]) {
                continue;
            }
            [desired addObject:key];
            [strings addObject:url.absoluteString];
        }
        NSArray *stored = LCSafeArray([[self defaults]
            arrayForKey:LCUpdaterJSONSourceDefaultsKey]);
        NSMutableArray *next = [NSMutableArray array];
        NSMutableSet<NSString *> *written = [NSMutableSet set];
        for (id item in LCUpdaterMergedJSONSourceEntries(stored, NULL)) {
            NSString *key = nil;
            if ([item isKindOfClass:[NSString class]]) {
                NSString *text = [(NSString *)item
                    stringByTrimmingCharactersInSet:
                        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
                key = LCUpdaterCanonicalJSONSourceKey(text)
                    ?: (text.length
                        ? [@"raw:" stringByAppendingString:text] : nil);
            }
            if (!key.length) {
                [next addObject:item]; // unknown entry: preserve
                continue;
            }
            if ([desired containsObject:key] &&
                ![written containsObject:key]) {
                [written addObject:key];
                [next addObject:item];
            }
        }
        for (NSString *string in strings) {
            NSString *key = LCUpdaterCanonicalJSONSourceKey(string)
                ?: [@"raw:" stringByAppendingString:string];
            if (![written containsObject:key]) {
                [written addObject:key];
                [next addObject:string];
            }
        }
        [[self defaults] setObject:next forKey:LCUpdaterJSONSourceDefaultsKey];
    }
}

- (NSArray<LCGitHubRepo *> *)gitHubRepos {
    NSArray *merged = nil;
    // Same read-merge-write lock discipline as jsonSourceURLs:
    // never write back a merge computed from a stale read.
    @synchronized (_persistLock) {
        NSArray *stored = LCSafeArray([[self defaults]
            arrayForKey:LCUpdaterGitHubReposDefaultsKey]);
        BOOL changed = NO;
        merged = LCUpdaterMergedGitHubRepoEntries(stored, &changed);
        if (changed) {
            [[self defaults] setObject:merged
                                forKey:LCUpdaterGitHubReposDefaultsKey];
        }
    }
    NSMutableArray<LCGitHubRepo *> *repos = [NSMutableArray array];
    for (id item in merged) {
        LCGitHubRepo *repo = [LCGitHubRepo fromDictionary:item];
        if (repo) {
            [repos addObject:repo];
        }
    }
    return repos;
}

- (void)persistGitHubRepos:(NSArray<LCGitHubRepo *> *)repos {
    @synchronized (_persistLock) {
        NSMutableArray *list = [NSMutableArray array];
        for (LCGitHubRepo *repo in repos) {
            if ([repo isKindOfClass:[LCGitHubRepo class]]) {
                [list addObject:[repo dictionaryValue]];
            }
        }
        // Dedupe at the write choke point; preserve stored entries
        // that do not parse as repos instead of dropping them.
        NSArray *stored = LCSafeArray([[self defaults]
            arrayForKey:LCUpdaterGitHubReposDefaultsKey]);
        NSMutableArray *next =
            [LCUpdaterMergedGitHubRepoEntries(list, NULL) mutableCopy];
        for (id item in LCUpdaterMergedGitHubRepoEntries(stored, NULL)) {
            if (![LCGitHubRepo fromDictionary:item]) {
                [next addObject:item];
            }
        }
        [[self defaults] setObject:next forKey:LCUpdaterGitHubReposDefaultsKey];
    }
}

// Keychain-backed (LCUpdaterTokenStore): a legacy UserDefaults token
// migrates on first read, and UserDefaults remains the fallback when
// the host keychain is unavailable.
- (NSString *)gitHubToken {
    return LCUpdaterGitHubTokenRead();
}

- (NSInteger)setGitHubToken:(NSString *)token allowPlaintext:(BOOL)allowPlaintext {
    return LCUpdaterGitHubTokenWrite(LCSafeString(token), allowPlaintext);
}

- (NSString *)gitHubAccount {
    NSString *account = LCSafeString([[self defaults] stringForKey:LCUpdaterGitHubAccountDefaultsKey]);
    account = [account stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return account.length ? account : nil;
}

- (void)setGitHubAccount:(NSString *)account {
    NSString *trimmed = [LCSafeString(account) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) {
        [[self defaults] removeObjectForKey:LCUpdaterGitHubAccountDefaultsKey];
    } else {
        [[self defaults] setObject:trimmed forKey:LCUpdaterGitHubAccountDefaultsKey];
    }
}

+ (BOOL)inputLooksLikeGitHubRepo:(NSString *)input {
    NSString *owner = nil;
    NSString *repo = nil;
    return [LCGitHubRepo parseInput:input owner:&owner repo:&repo];
}

- (NSError *)errorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:@"LCAppUpdater" code:code userInfo:@{NSLocalizedDescriptionKey: message ?: LCLocalized(@"Unknown Error")}];
}
/// Structured variant: key + arguments re-render after a UI
/// language switch (see LCUpdaterStructuredError).
- (NSError *)errorWithCode:(NSInteger)code
                messageKey:(NSString *)messageKey
                 arguments:(nullable NSArray *)arguments {
    return LCUpdaterStructuredError(@"LCAppUpdater", code,
                                    messageKey, arguments);
}

- (NSError *)addJSONSourceURLString:(NSString *)raw {
    @synchronized (_persistLock) {
    NSString *text = [LCSafeString(raw) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (text.length == 0) {
        return [self errorWithCode:1 message:LCLocalized(@"Enter a source URL.")];
    }
    if ([text hasPrefix:@"/"]) {
        text = [NSURL fileURLWithPath:text].absoluteString;
    }
    NSURL *url = LCSafeURL(text, nil);
    if (!url && ![text containsString:@"://"]) {
        url = LCSafeURL([@"https://" stringByAppendingString:text], nil);
    }
    NSString *scheme = url.scheme.lowercaseString;
    if (url && ![text containsString:@"://"] &&
        ![scheme isEqualToString:@"http"] &&
        ![scheme isEqualToString:@"https"] &&
        ![scheme isEqualToString:@"file"]) {
        // Bare "host:port/path" parses with the host as a
        // bogus scheme ("192.168.1.5:8080/apps.json" ->
        // scheme "192.168.1.5"). The scheme whitelist would
        // reject it outright; retry as https like the
        // scheme-less form above. An explicit "scheme://"
        // never retries, so "ftp://…" stays rejected.
        NSURL *retry = LCSafeURL(
            [@"https://" stringByAppendingString:text], nil);
        if (retry.host.length) {
            url = retry;
            scheme = @"https";
        }
    }
    if (!url ||
        (![scheme isEqualToString:@"http"] &&
         ![scheme isEqualToString:@"https"] &&
         ![scheme isEqualToString:@"file"]) ||
        (([scheme isEqualToString:@"http"] ||
          [scheme isEqualToString:@"https"]) &&
         !url.host.length) ||
        ([scheme isEqualToString:@"file"] && !url.path.length)) {
        return [self errorWithCode:2 message:LCLocalized(@"That is not a valid URL.")];
    }
    NSArray<NSURL *> *existing = [self jsonSourceURLs];
    // Duplicate before cap, matching the batch path: at the
    // limit, re-adding an existing source is a duplicate,
    // not a limit error.
    NSString *key = LCUpdaterCanonicalJSONSourceKey(url.absoluteString);
    for (NSURL *item in existing) {
        BOOL duplicate = key.length
            ? [key isEqualToString:
                LCUpdaterCanonicalJSONSourceKey(item.absoluteString) ?: @""]
            : [item.absoluteString isEqualToString:url.absoluteString];
        if (duplicate) {
            return [self errorWithCode:3 message:LCLocalized(@"This JSON source has already been added.")];
        }
    }
    if (existing.count >= LCUpdaterSourceListMaxEntries) {
        return [self errorWithCode:6 message:LCLocalized(@"Source limit reached. Remove a source before adding another.")];
    }
    NSMutableArray<NSURL *> *next = [existing mutableCopy];
    [next addObject:url];
    [self persistJSONSourceURLs:next];
    // Bump like toggle/ignore/follow: a forced refresh already
    // in flight was built without this source and must not
    // publish over (lose) the addition. Duplicate/error
    // returns above mutate nothing and do not bump. Callers
    // that add in a batch then refresh once simply bump
    // several times first — generation is equality-compared
    // only, so that is harmless.
    [self bumpStateGeneration];
    return nil;
    }
}

- (void)removeJSONSourceURL:(NSURL *)url {
    @synchronized (_persistLock) {
    if (!url) {
        return;
    }
    NSString *key = LCUpdaterCanonicalJSONSourceKey(url.absoluteString);
    // Collect every stored spelling of this source before the
    // merge in jsonSourceURLs collapses them, so delete clears
    // the cache/health of all known canonical variants, not just
    // the survivor's.
    NSMutableArray<NSURL *> *variants = [NSMutableArray arrayWithObject:url];
    NSArray *stored = LCSafeArray([[self defaults]
        arrayForKey:LCUpdaterJSONSourceDefaultsKey]);
    for (id item in stored ?: @[]) {
        NSURL *candidate = LCSafeURL(LCSafeString(item), nil);
        if (!candidate) {
            continue;
        }
        BOOL match = key.length
            ? [key isEqualToString:
                LCUpdaterCanonicalJSONSourceKey(candidate.absoluteString)
                    ?: @""]
            : [candidate.absoluteString isEqualToString:url.absoluteString];
        if (match) {
            [variants addObject:candidate];
        }
    }
    NSMutableArray<NSURL *> *next = [NSMutableArray array];
    for (NSURL *item in [self jsonSourceURLs]) {
        BOOL match = key.length
            ? [key isEqualToString:
                LCUpdaterCanonicalJSONSourceKey(item.absoluteString) ?: @""]
            : [item.absoluteString isEqualToString:url.absoluteString];
        if (match) {
            [variants addObject:item];
        } else {
            [next addObject:item];
        }
    }
    // Tombstone before the persist/clearing below: an
    // in-flight fetch for this source (any spelling)
    // landing from here on is blocked from rewriting the
    // cache/health this removal clears, even inside its
    // deadline and even if the source is re-added before
    // it lands.
    for (NSURL *item in variants) {
        [self noteSourceDeletionTombstoneForKey:
            [self healthKeyForJSONURL:item]];
    }
    [self persistJSONSourceURLs:next];
    [self clearDisabledKey:[self disabledKeyForJSONURL:url]];
    // Removal also revokes the unlock authorization for every
    // spelling variant: re-adding the source must not silently
    // resume sending the UDID.
    [self clearUnlockAuthorizationsForURLs:variants];
    NSMutableSet<NSString *> *cleared = [NSMutableSet set];
    for (NSURL *item in variants) {
        if ([cleared containsObject:item.absoluteString]) {
            continue;
        }
        [cleared addObject:item.absoluteString];
        for (NSNumber *unlocked in @[@NO, @YES]) {
            NSURL *cache = [self cacheFileURLForJSONSource:item
                                                   unlocked:unlocked.boolValue];
            [self removeCacheAndRedirectBaseAtURL:cache];
        }
        [self removeHealthEntryForKey:[self healthKeyForJSONURL:item]];
    }
    // Bump even if the URL was already absent: disabled /
    // unlock / cache state for it was still cleared above,
    // and an in-flight forced refresh built with this source
    // must not resurrect it by publishing.
    [self bumpStateGeneration];
    }
}

- (NSError *)addGitHubRepoFromInput:(NSString *)input {
    @synchronized (_persistLock) {
    NSString *owner = nil;
    NSString *repoName = nil;
    if (![LCGitHubRepo parseInput:input owner:&owner repo:&repoName]) {
        return [self errorWithCode:4 message:LCLocalized(@"Could not recognize a GitHub repository. Use https://github.com/owner/repo or owner/repo.")];
    }
    NSArray<LCGitHubRepo *> *existingRepos = [self gitHubRepos];
    // Duplicate before cap, as in addJSONSourceURLString:.
    for (LCGitHubRepo *existing in existingRepos) {
        if ([existing.owner.lowercaseString isEqualToString:owner.lowercaseString] &&
            [existing.repo.lowercaseString isEqualToString:repoName.lowercaseString]) {
            return [self errorWithCode:5 message:LCLocalized(@"This GitHub repository has already been added.")];
        }
    }
    if (existingRepos.count >= LCUpdaterSourceListMaxEntries) {
        return [self errorWithCode:6 message:LCLocalized(@"Source limit reached. Remove a source before adding another.")];
    }
    LCGitHubRepo *repo = [[LCGitHubRepo alloc] init];
    repo.owner = owner;
    repo.repo = repoName;
    NSMutableArray<LCGitHubRepo *> *next = [existingRepos mutableCopy];
    [next addObject:repo];
    [self persistGitHubRepos:next];
    // See addJSONSourceURLString: an in-flight build without
    // this repo must not publish over the addition.
    [self bumpStateGeneration];
    return nil;
    }
}

- (NSDictionary<NSString *, NSNumber *> *)addSourceEntries:
        (NSArray<NSDictionary *> *)entries {
    NSUInteger added = 0, duplicates = 0, invalid = 0, truncated = 0;
    NSUInteger jsonAdded = 0, repoAdded = 0;
    @synchronized (_persistLock) {
        NSMutableArray<NSURL *> *jsonNext = nil;
        NSMutableSet<NSString *> *jsonKeys = nil;
        NSMutableArray<LCGitHubRepo *> *repoNext = nil;
        NSMutableSet<NSString *> *repoKeys = nil;
        for (id item in entries ?: @[]) {
            if (![item isKindOfClass:[NSDictionary class]]) {
                invalid++;
                continue;
            }
            NSDictionary *entry = item;
            // Revalidate: callers pass parser output, but the
            // batch path must not trust kind/value blindly.
            NSDictionary *valid = LCUpdaterSourceEntryFromString(
                LCSafeString(entry[LCUpdaterSourceEntryValueKey]));
            if (!valid ||
                ![valid[LCUpdaterSourceEntryKindKey] isEqualToString:
                    LCSafeString(entry[LCUpdaterSourceEntryKindKey])]) {
                invalid++;
                continue;
            }
            NSString *value = valid[LCUpdaterSourceEntryValueKey];
            if ([valid[LCUpdaterSourceEntryKindKey]
                    isEqualToString:LCUpdaterSourceEntryKindGitHub]) {
                if (!repoNext) {
                    repoNext = [[self gitHubRepos] mutableCopy];
                    repoKeys = [NSMutableSet set];
                    for (LCGitHubRepo *repo in repoNext) {
                        [repoKeys addObject:
                            repo.fullName.lowercaseString];
                    }
                }
                NSString *owner = nil, *repoName = nil;
                if (![LCGitHubRepo parseInput:value
                                        owner:&owner repo:&repoName]) {
                    invalid++;
                    continue;
                }
                NSString *key = [NSString stringWithFormat:@"%@/%@",
                    owner.lowercaseString, repoName.lowercaseString];
                if ([repoKeys containsObject:key]) {
                    duplicates++;
                    continue;
                }
                if (repoNext.count >=
                        LCUpdaterSourceListMaxEntries) {
                    truncated++;
                    continue;
                }
                LCGitHubRepo *repo = [[LCGitHubRepo alloc] init];
                repo.owner = owner;
                repo.repo = repoName;
                [repoNext addObject:repo];
                [repoKeys addObject:key];
                added++;
                repoAdded++;
            } else {
                if (!jsonNext) {
                    jsonNext = [[self jsonSourceURLs] mutableCopy];
                    NSMutableArray<NSString *> *strings =
                        [NSMutableArray array];
                    for (NSURL *url in jsonNext) {
                        [strings addObject:url.absoluteString];
                    }
                    jsonKeys = [LCUpdaterExistingJSONSourceKeys(strings)
                        mutableCopy];
                }
                NSString *key =
                    LCUpdaterCanonicalJSONSourceKey(value) ?:
                    [@"raw:" stringByAppendingString:value];
                if ([jsonKeys containsObject:key]) {
                    duplicates++;
                    continue;
                }
                NSURL *url = LCSafeURL(value, nil);
                if (!url) {
                    invalid++;
                    continue;
                }
                if (jsonNext.count >=
                        LCUpdaterSourceListMaxEntries) {
                    truncated++;
                    continue;
                }
                [jsonNext addObject:url];
                [jsonKeys addObject:key];
                added++;
                jsonAdded++;
            }
        }
        if (jsonNext && jsonAdded) {
            [self persistJSONSourceURLs:jsonNext];
        }
        if (repoNext && repoAdded) {
            [self persistGitHubRepos:repoNext];
        }
        if (added) {
            [self bumpStateGeneration];
        }
    }
    return @{@"added": @(added), @"duplicates": @(duplicates),
             @"invalid": @(invalid), @"truncated": @(truncated)};
}

/// Unified-import detection: exactly one Releases request, on a
/// background queue, classifying .ipa vs .dylib/.deb assets.
/// The shared newest-100 window (LCUpdaterRepoImportWindowReleases)
/// matches the Tweaks entry, loadGitHubRepo, and the
/// search-binding check, so "no .ipa" here means the same thing
/// it means after adding — and only ever about recent Releases. Any failure (offline, rate limit, private repo,
/// malformed payload) reports an error and no assets; the caller
/// falls back to its previous behaviour instead of blocking the
/// import on a detection it could not make.
- (void)checkGitHubRepoAssets:(NSString *)repoFullName
                   completion:(void (^)(LCUpdaterRepoAssetOptions,
                                        NSError *))completion {
    void (^done)(LCUpdaterRepoAssetOptions, NSError *) =
        ^(LCUpdaterRepoAssetOptions assets, NSError *error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) {
                    completion(assets, error);
                }
            });
        };
    NSString *owner = nil;
    NSString *repoName = nil;
    if (![LCGitHubRepo parseInput:repoFullName owner:&owner repo:&repoName]) {
        done(LCUpdaterRepoAssetNone,
             [self errorWithCode:4 message:LCLocalized(@"Could not recognize a GitHub repository. Use https://github.com/owner/repo or owner/repo.")]);
        return;
    }
    if ([LCUpdaterSelfUpdate isGitHubRateLimited]) {
        // Paused after a rate limit: do not spend a request.
        done(LCUpdaterRepoAssetNone,
             [self errorWithCode:429 message:[LCUpdaterSelfUpdate gitHubRateLimitMessage]]);
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDate *fetchStart = [NSDate date];
        NSString *path = [NSString stringWithFormat:
            @"https://api.github.com/repos/%@/%@/releases?per_page=%lu",
            LCUpdaterEncodedPathComponent(owner),
            LCUpdaterEncodedPathComponent(repoName),
            (unsigned long)LCUpdaterRepoImportWindowReleases];
        NSHTTPURLResponse *response = nil;
        NSError *fetchError = nil;
        NSData *data = [self fetchURL:[NSURL URLWithString:path]
                              headers:[self gitHubAPIHeaders]
                             response:&response
                                error:&fetchError];
        if (response.statusCode >= 400 || !data.length) {
            if ((response.statusCode == 429 ||
                 (response.statusCode == 403 &&
                  [LCUpdaterSelfUpdate responseIndicatesGitHubRateLimit:response
                                                                   data:data])) &&
                ![self gitHubSuccessRecordedSince:fetchStart]) {
                // Like loadGitHubRepo: a slow detection
                // landing after a newer GitHub success must
                // not pause every check for 15 minutes.
                [LCUpdaterSelfUpdate noteGitHubRateLimited];
            }
            NSString *message = nil;
            if (response.statusCode == 404) {
                message = LCLocalized(@"Repository not found, or its Releases are not public.");
            } else if (response.statusCode == 401) {
                message = LCLocalized(@"The GitHub token is invalid. Re-enter it in Settings.");
            } else if (response.statusCode == 403 || response.statusCode == 429) {
                message = [self gitHubToken].length
                    ? LCLocalized(@"GitHub API request was denied. Check the token permissions.")
                    : LCLocalized(@"GitHub API rate limit reached (60 requests/hour without a token). Add a token in Settings > GitHub Access.");
            }
            done(LCUpdaterRepoAssetNone,
                 message.length
                     ? [self errorWithCode:response.statusCode message:message]
                     : (fetchError ?: [self errorWithCode:response.statusCode
                                                  message:LCLocalized(@"Unable to fetch GitHub Releases.")]));
            return;
        }
        NSArray *releases = LCSafeArray(
            LCParseJSONDataBounded(data, nil, nil));
        if (releases) {
            [self noteGitHubSuccessCompletion];
        }
        if (!releases) {
            done(LCUpdaterRepoAssetNone,
                 [self errorWithCode:4 message:LCLocalized(@"Unable to parse GitHub Releases.")]);
            return;
        }
        done(LCUpdaterRepoAssetsInReleases(releases), nil);
    });
}

- (void)removeGitHubRepo:(LCGitHubRepo *)repo {
    @synchronized (_persistLock) {
    if (!repo) {
        return;
    }
    NSMutableArray<LCGitHubRepo *> *next = [NSMutableArray array];
    NSMutableArray<LCGitHubRepo *> *removed =
        [NSMutableArray arrayWithObject:repo];
    for (LCGitHubRepo *item in [self gitHubRepos]) {
        if ([item.fullName.lowercaseString
                isEqualToString:repo.fullName.lowercaseString]) {
            [removed addObject:item];
        } else {
            [next addObject:item];
        }
    }
    // Tombstone first, like JSON removal: an in-flight
    // fetch landing from here on must not resurrect the
    // cache/health/marker cleared below.
    for (LCGitHubRepo *item in removed) {
        [self noteSourceDeletionTombstoneForKey:
            LCUpdaterGitHubSourceKey(item.fullName)];
    }
    [self persistGitHubRepos:next];
    [self clearDisabledKey:[self disabledKeyForGitHubFullName:repo.fullName]];
    [self storeHasTweakAssets:NO forGitHubFullName:repo.fullName];
    // Delete clears the repo's release cache and health entry,
    // like JSON source delete, so re-adding cannot resurrect
    // stale releases/health.
    NSMutableSet<NSString *> *cleared = [NSMutableSet set];
    for (LCGitHubRepo *item in removed) {
        NSString *fullName = item.fullName.lowercaseString;
        if ([cleared containsObject:fullName]) {
            continue;
        }
        [cleared addObject:fullName];
        NSURL *cache = [self cacheFileURLForGitHubRepo:item];
        [self removeCacheAndRedirectBaseAtURL:cache];
        [self removeHealthEntryForKey:
            LCUpdaterGitHubSourceKey(item.fullName)];
    }
    // See removeJSONSourceURL: an in-flight build with this
    // repo must not resurrect it by publishing.
    [self bumpStateGeneration];
    }
}

- (void)saveGitHubRepo:(LCGitHubRepo *)repo {
    @synchronized (_persistLock) {
    if (!repo) {
        return;
    }
    // Same component rules fromDictionary enforces on
    // reload: persisting a repo the loader would reject
    // (crafted owner/repo splicing the api.github.com
    // path) would make it vanish on next launch while
    // its dictionary entry is preserved as an undeletable
    // ghost. Refuse the save instead.
    if (![LCGitHubRepo fromDictionary:repo.dictionaryValue]) {
        return;
    }
    NSMutableArray<LCGitHubRepo *> *next = [[self gitHubRepos] mutableCopy];
    BOOL found = NO;
    for (NSUInteger i = 0; i < next.count; i++) {
        if ([next[i].fullName.lowercaseString isEqualToString:repo.fullName.lowercaseString]) {
            next[i] = repo;
            found = YES;
            break;
        }
    }
    if (!found) {
        [next addObject:repo];
    }
    [self persistGitHubRepos:next];
    // A save can change the repo's linked bundle ID /
    // display name (or add the repo outright): classification
    // state, so bump like the other source mutations. The
    // link-picker caller does not refresh afterwards; the
    // bump at least forces any in-flight build to rebuild
    // instead of publishing the pre-save binding.
    [self bumpStateGeneration];
    }
}

#pragma mark - Ignored apps

- (NSDictionary<NSString *, NSDictionary *> *)ignoredApps {
    @synchronized (_persistLock) {
        NSUserDefaults *defaults = [self defaults];
        NSDictionary *current = LCSafeDictionary(
            [defaults dictionaryForKey:LCUpdaterIgnoredAppsDefaultsKey]);
        id legacyObject =
            [defaults objectForKey:LCUpdaterLegacyIgnoredVersionsDefaultsKey];
        NSDictionary *merged = LCUpdaterMergedIgnoredApps(
            current, LCSafeDictionary(legacyObject));
        if (legacyObject) {
            // One-time migration (also covers a restored old
            // backup): per-version records become whole-app
            // ignores and the legacy key goes away.
            if (merged.count) {
                [defaults setObject:merged
                             forKey:LCUpdaterIgnoredAppsDefaultsKey];
            } else {
                [defaults removeObjectForKey:LCUpdaterIgnoredAppsDefaultsKey];
            }
            [defaults removeObjectForKey:
                LCUpdaterLegacyIgnoredVersionsDefaultsKey];
        }
        return merged;
    }
}

- (nullable NSDictionary *)ignoredEntryForBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCTrimmedBundleIdentifier(LCSafeString(bundleIdentifier)).lowercaseString;
    return key.length ? [self ignoredApps][key] : nil;
}

- (void)ignoreAppName:(NSString *)appName
    forBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCTrimmedBundleIdentifier(LCSafeString(bundleIdentifier)).lowercaseString;
    if (!key.length) {
        return;
    }
    @synchronized (_persistLock) {
        NSMutableDictionary *all = [[self ignoredApps] mutableCopy];
        NSString *name = [LCSafeString(appName)
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        all[key] = name.length ? @{@"appName": name} : @{};
        LCUpdaterTrimStoreToCap(all, 1000, key);
        [[self defaults] setObject:all
                            forKey:LCUpdaterIgnoredAppsDefaultsKey];
    }
    [self bumpStateGeneration];
}

- (void)removeIgnoredAppForBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCTrimmedBundleIdentifier(LCSafeString(bundleIdentifier)).lowercaseString;
    if (!key.length) {
        return;
    }
    @synchronized (_persistLock) {
        NSMutableDictionary *all = [[self ignoredApps] mutableCopy];
        if (!all[key]) {
            return;
        }
        [all removeObjectForKey:key];
        if (all.count) {
            [[self defaults] setObject:all
                                forKey:LCUpdaterIgnoredAppsDefaultsKey];
        } else {
            [[self defaults] removeObjectForKey:LCUpdaterIgnoredAppsDefaultsKey];
        }
    }
    [self bumpStateGeneration];
}

- (void)removeAllIgnoredApps {
    @synchronized (_persistLock) {
        [[self defaults] removeObjectForKey:LCUpdaterIgnoredAppsDefaultsKey];
        [[self defaults] removeObjectForKey:
            LCUpdaterLegacyIgnoredVersionsDefaultsKey];
    }
    [self bumpStateGeneration];
}

/// Drop seed-pending entries for unfollowed identities: the
/// pending seed belongs to the follow, and leaving it behind
/// would swallow a later re-follow's first source version as
/// its baseline instead of alerting.
static void LCUpdaterClearSeedPendingForBundleIdentifiers(
    NSUserDefaults *defaults, NSArray<NSString *> *bundleIdentifiers) {
    id stored = [defaults objectForKey:
        LCUpdaterFollowBaselineSeedPendingDefaultsKey];
    if (![stored isKindOfClass:[NSArray class]]) {
        if (stored) {
            [defaults removeObjectForKey:
                LCUpdaterFollowBaselineSeedPendingDefaultsKey];
        }
        return;
    }
    NSArray<NSString *> *remaining =
        LCUpdaterFollowSeedPendingKeysRemovingBundleKeys(
            (NSArray *)stored, bundleIdentifiers);
    if (remaining.count) {
        [defaults setObject:remaining forKey:
            LCUpdaterFollowBaselineSeedPendingDefaultsKey];
    } else {
        [defaults removeObjectForKey:
            LCUpdaterFollowBaselineSeedPendingDefaultsKey];
    }
}

#pragma mark - Followed apps

- (NSDictionary<NSString *, NSDictionary *> *)followedApps {
    @synchronized (_persistLock) {
        id stored = [[self defaults] objectForKey:
            LCUpdaterFollowedAppsDefaultsKey];
        NSDictionary *sanitized =
            LCUpdaterSanitizedFollowedApps(stored);
        if (stored && ![sanitized isEqual:stored]) {
            // Write the sanitized store back once: a crafted
            // import's oversized fields otherwise stay in
            // defaults and are re-parsed on every read, even
            // though no read ever returns them.
            if (sanitized.count) {
                [[self defaults] setObject:sanitized
                                    forKey:LCUpdaterFollowedAppsDefaultsKey];
            } else {
                [[self defaults] removeObjectForKey:
                    LCUpdaterFollowedAppsDefaultsKey];
            }
        }
        return sanitized;
    }
}

- (nullable NSDictionary *)followedEntryForBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    return key.length ? [self followedApps][key] : nil;
}

/// GitHub repos whose source app currently lists one of these
/// bundle keys. A repo with no linked bundle ID only suggests
/// one from the installed apps; recording the repo on the
/// follow entry is what keeps the follow alive after the app
/// is uninstalled and the suggestion (and bundle ID) vanishes.
- (NSArray<NSString *> *)followSourceReposForBundleKeys:
        (NSArray<NSString *> *)bundleKeys
    inSnapshot:(LCUpdaterSnapshot *)snapshot {
    NSMutableSet<NSString *> *wanted = [NSMutableSet set];
    for (NSString *bundleKey in bundleKeys ?: @[]) {
        NSString *key = LCUpdaterFollowBundleKey(bundleKey);
        if (key) {
            [wanted addObject:key];
        }
    }
    NSMutableArray<NSString *> *repos = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        if (!app.isGitHub || !app.gitHubFullName.length) {
            continue;
        }
        NSString *key =
            LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (!key || ![wanted containsObject:key]) {
            continue;
        }
        NSString *folded = app.gitHubFullName.lowercaseString;
        if (![seen containsObject:folded]) {
            [seen addObject:folded];
            [repos addObject:app.gitHubFullName];
        }
    }
    return repos;
}

- (void)followAppName:(NSString *)appName
    forBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    if (!key.length) {
        return;
    }
    // Capture the repo identities listing this bundle now,
    // while the bundle ID is observable; union with any
    // already recorded so re-following never loses one.
    NSArray<NSString *> *observedRepos =
        [self followSourceReposForBundleKeys:@[key]
                                  inSnapshot:self.latestSnapshot];
    @synchronized (_persistLock) {
        NSMutableDictionary *all = [[self followedApps] mutableCopy];
        NSString *name = [LCSafeString(appName)
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        // Re-following keeps a stored name when the new one is
        // empty; the priority dedupe store is deliberately not
        // touched, so unfollow/refollow of the same version does
        // not re-notify.
        if (!name.length) {
            name = all[key][@"appName"];
        }
        NSMutableDictionary *entry =
            [NSMutableDictionary dictionary];
        if (name.length) {
            entry[@"appName"] = name;
        }
        NSArray<NSString *> *repos =
            [(all[key][@"sourceRepos"] ?: @[])
                arrayByAddingObjectsFromArray:observedRepos];
        if (repos.count) {
            entry[@"sourceRepos"] = repos;
        }
        // Through the sanitizer, so what is stored is exactly
        // what a later read returns (dedupe/cap included).
        all[key] = LCUpdaterSanitizedFollowedApps(
            @{key: entry})[key] ?: @{};
        LCUpdaterTrimStoreToCap(all, 1000, key);
        [[self defaults] setObject:all
                            forKey:LCUpdaterFollowedAppsDefaultsKey];
    }
    [self bumpStateGeneration];
}

/// Backfill recorded repo identities for existing follows from
/// a snapshot where their bundle ID is still observable (the
/// repo may have been added, or started suggesting this
/// bundle, after the follow was recorded). Writes only when
/// an identity is actually added; never resurrects an
/// unfollowed app.
- (void)recordFollowedSourceIdentitiesFromSnapshot:
    (LCUpdaterSnapshot *)snapshot {
    if (!snapshot) {
        return;
    }
    NSDictionary<NSString *, NSDictionary *> *followed =
        [self followedApps];
    if (!followed.count) {
        return;
    }
    // One binding-pairs resolution and ONE library scan for
    // every follow: the per-follow rescan was O(follows x
    // library) with a trim/lowercase allocation per library
    // entry per follow (50 follows x 8000 apps a round).
    // Reverse-map each equivalent bundle key to the follows
    // it can feed, then walk the library once, preserving
    // library order (and first spelling) per follow exactly
    // as the per-follow scan did.
    NSArray<NSArray<NSString *> *> *bindingPairs =
        [self followBindingPairsForSnapshot:snapshot];
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *>
        *followsByEquivalentKey = [NSMutableDictionary dictionary];
    for (NSString *key in followed) {
        for (NSString *equivalent in
             LCUpdaterFollowEquivalentBundleKeys(key,
                                                bindingPairs)) {
            NSMutableArray<NSString *> *keys =
                followsByEquivalentKey[equivalent];
            if (!keys) {
                keys = [NSMutableArray array];
                followsByEquivalentKey[equivalent] = keys;
            }
            [keys addObject:key];
        }
    }
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *>
        *observedRepos = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *>
        *observedSeen = [NSMutableDictionary dictionary];
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        if (!app.isGitHub || !app.gitHubFullName.length) {
            continue;
        }
        NSString *key =
            LCUpdaterFollowBundleKey(app.bundleIdentifier);
        NSArray<NSString *> *followKeys =
            key ? followsByEquivalentKey[key] : nil;
        if (!followKeys.count) {
            continue;
        }
        NSString *folded = app.gitHubFullName.lowercaseString;
        for (NSString *followKey in followKeys) {
            NSMutableSet<NSString *> *seen =
                observedSeen[followKey];
            if (!seen) {
                seen = [NSMutableSet set];
                observedSeen[followKey] = seen;
                observedRepos[followKey] =
                    [NSMutableArray array];
            }
            if (![seen containsObject:folded]) {
                [seen addObject:folded];
                [observedRepos[followKey]
                    addObject:app.gitHubFullName];
            }
        }
    }
    NSDictionary<NSString *, NSArray<NSString *> *> *observed =
        observedRepos;
    if (!observed.count) {
        return;
    }
    @synchronized (_persistLock) {
        NSMutableDictionary *all = [[self followedApps] mutableCopy];
        BOOL changed = NO;
        for (NSString *key in observed) {
            NSDictionary *entry = all[key];
            if (!entry) {
                continue; // unfollowed meanwhile
            }
            NSArray<NSString *> *unionRepos =
                [(entry[@"sourceRepos"] ?: @[])
                    arrayByAddingObjectsFromArray:observed[key]];
            NSMutableDictionary *merged =
                [entry mutableCopy];
            merged[@"sourceRepos"] = unionRepos;
            NSDictionary *clean = LCUpdaterSanitizedFollowedApps(
                @{key: merged})[key];
            if (clean && ![clean isEqualToDictionary:entry]) {
                all[key] = clean;
                changed = YES;
            }
        }
        if (changed) {
            [[self defaults] setObject:all
                                forKey:LCUpdaterFollowedAppsDefaultsKey];
        }
    }
}

- (void)removeFollowedAppsForBundleIdentifiers:
    (NSArray<NSString *> *)bundleIdentifiers {
    if (!bundleIdentifiers.count) {
        return;
    }
    @synchronized (_persistLock) {
        // Pending seeds go with the follows — even when none
        // of these identities is currently followed, a residue
        // entry must not survive to swallow a re-follow.
        LCUpdaterClearSeedPendingForBundleIdentifiers(
            [self defaults], bundleIdentifiers);
        NSDictionary *all = [self followedApps];
        NSDictionary *remaining =
            LCUpdaterFollowedAppsRemovingBundleKeys(
                all, bundleIdentifiers);
        if (remaining.count != all.count) {
            if (remaining.count) {
                [[self defaults] setObject:remaining
                                    forKey:LCUpdaterFollowedAppsDefaultsKey];
            } else {
                [[self defaults] removeObjectForKey:
                    LCUpdaterFollowedAppsDefaultsKey];
            }
        }
        // No early return when none of these identities is
        // currently followed: a residue baseline (like the
        // seed-pending entry above) must still be cleared,
        // or a later re-follow inherits the stale floor and
        // versions published while unfollowed never alert.
        // The follow baselines go with the follows, under every
        // equivalent identity: re-following a not-installed app
        // later baselines at the then-current version instead of
        // alerting for versions published while it was
        // unfollowed. The priority dedupe store stays, so the
        // same version never re-notifies.
        NSDictionary *baselines =
            LCUpdaterFollowBaselinesRemovingBundleKeys(
                LCUpdaterSanitizedFollowBaselines(
                    [[self defaults] objectForKey:
                        LCUpdaterFollowBaselinesDefaultsKey]),
                bundleIdentifiers);
        if (baselines.count) {
            [[self defaults] setObject:baselines
                                forKey:
                    LCUpdaterFollowBaselinesDefaultsKey];
        } else {
            [[self defaults] removeObjectForKey:
                LCUpdaterFollowBaselinesDefaultsKey];
        }
    }
    [self bumpStateGeneration];
}

- (void)removeAllFollowedApps {
    @synchronized (_persistLock) {
        [[self defaults] removeObjectForKey:
            LCUpdaterFollowedAppsDefaultsKey];
        [[self defaults] removeObjectForKey:
            LCUpdaterFollowBaselinesDefaultsKey];
        [[self defaults] removeObjectForKey:
            LCUpdaterFollowBaselineSeedPendingDefaultsKey];
    }
    [self bumpStateGeneration];
}

#pragma mark - Source health

/// Persisted per-source last success/failure, keyed by canonical
/// source key. Transient health state: deliberately excluded from
/// config backup.
static NSString * const kSourceHealthDefaultsKey =
    @"LCAppUpdaterSourceHealth";

- (NSString *)healthKeyForStatus:(LCSourceStatus *)status {
    if (status.isGitHub) {
        return LCUpdaterGitHubSourceKey(status.gitHubFullName);
    }
    return [self healthKeyForJSONURL:status.url];
}

- (NSString *)healthKeyForJSONURL:(NSURL *)url {
    return LCUpdaterCanonicalArchiveURLString(url);
}

- (void)removeHealthEntryForKey:(NSString *)key {
    if (!key.length) {
        return;
    }
    @synchronized (_persistLock) {
        NSMutableDictionary *all = [LCSafeDictionary(
            [[self defaults] dictionaryForKey:kSourceHealthDefaultsKey])
            mutableCopy];
        if (!all[key]) {
            return;
        }
        [all removeObjectForKey:key];
        [[self defaults] setObject:all forKey:kSourceHealthDefaultsKey];
    }
}

/// Move cache/health recorded under a dropped duplicate spelling
/// to the merge survivor. The cache copies only when the survivor
/// has none (mtime preserved, so freshness is unchanged); the
/// dropped cache file is then removed either way, and health
/// merges field-wise keeping the latest timestamps.
- (void)migrateJSONSourceArtifactsFromURL:(NSURL *)droppedURL
                                    toURL:(NSURL *)survivorURL {
    if (!droppedURL || !survivorURL ||
        [droppedURL.absoluteString
            isEqualToString:survivorURL.absoluteString]) {
        return;
    }
    // The dropped spelling is no longer configured, so its exact
    // unlock authorization goes with it; the survivor spelling was
    // never redeemed for and must not inherit UDID sending.
    // Exception: http/https spellings share one https-variant
    // authorization key — clearing the dropped http spelling
    // would revoke the survivor's own authorization.
    NSString *droppedAuthKey =
        LCUpdaterUnlockAuthorizationKeyForSourceURL(droppedURL);
    NSString *survivorAuthKey =
        LCUpdaterUnlockAuthorizationKeyForSourceURL(survivorURL);
    if (!droppedAuthKey.length ||
        ![droppedAuthKey isEqualToString:survivorAuthKey ?: @""]) {
        [self clearUnlockAuthorizationsForURLs:@[droppedURL]];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *droppedCache = [self cacheFileURLForJSONSource:droppedURL unlocked:NO];
    NSURL *survivorCache = [self cacheFileURLForJSONSource:survivorURL unlocked:NO];
    NSURL *droppedUnlockedCache =
        [self cacheFileURLForJSONSource:droppedURL unlocked:YES];
    [self removeCacheAndRedirectBaseAtURL:droppedUnlockedCache];
    if (droppedCache && survivorCache &&
        ![droppedCache.path isEqualToString:survivorCache.path] &&
        [fm fileExistsAtPath:droppedCache.path]) {
        if (![fm fileExistsAtPath:survivorCache.path]) {
            NSDictionary *attributes =
                [fm attributesOfItemAtPath:droppedCache.path error:nil];
            if ([fm copyItemAtURL:droppedCache
                            toURL:survivorCache
                            error:nil]) {
                // The redirect base describes the copied
                // payload; it migrates with it (only when
                // the survivor has no base of its own).
                NSURL *droppedBase =
                    [self redirectBaseSidecarURLForCacheURL:
                        droppedCache];
                NSURL *survivorBase =
                    [self redirectBaseSidecarURLForCacheURL:
                        survivorCache];
                if (droppedBase && survivorBase &&
                    [fm fileExistsAtPath:droppedBase.path] &&
                    ![fm fileExistsAtPath:survivorBase.path]) {
                    [fm copyItemAtURL:droppedBase
                                toURL:survivorBase error:nil];
                }
                NSDate *modified =
                    LCSafeDate(attributes[NSFileModificationDate]);
                if (modified) {
                    [fm setAttributes:@{NSFileModificationDate: modified}
                         ofItemAtPath:survivorCache.path
                                error:nil];
                }
            }
        }
        [self removeCacheAndRedirectBaseAtURL:droppedCache];
    }
    NSString *droppedKey = [self healthKeyForJSONURL:droppedURL];
    NSString *survivorKey = [self healthKeyForJSONURL:survivorURL];
    if (!droppedKey.length || !survivorKey.length ||
        [droppedKey isEqualToString:survivorKey]) {
        return;
    }
    @synchronized (_persistLock) {
        NSMutableDictionary *all = [LCSafeDictionary(
            [[self defaults] dictionaryForKey:kSourceHealthDefaultsKey])
            mutableCopy] ?: [NSMutableDictionary dictionary];
        NSDictionary *dropped = LCSafeDictionary(all[droppedKey]);
        if (!dropped) {
            return;
        }
        NSMutableDictionary *survivor =
            [LCSafeDictionary(all[survivorKey]) mutableCopy] ?:
            [NSMutableDictionary dictionary];
        for (NSString *field in @[@"lastSuccess", @"lastFailure"]) {
            NSNumber *offered = LCSafeNumber(dropped[field]);
            NSNumber *kept = LCSafeNumber(survivor[field]);
            if (offered && (!kept ||
                offered.doubleValue > kept.doubleValue)) {
                survivor[field] = offered;
                if ([field isEqualToString:@"lastFailure"]) {
                    NSString *lastError = LCSafeString(dropped[@"lastError"]);
                    if (lastError.length) {
                        survivor[@"lastError"] = lastError;
                        NSString *tag =
                            LCSafeString(dropped[@"lastErrorLanguage"]);
                        if (tag.length) {
                            survivor[@"lastErrorLanguage"] = tag;
                        } else {
                            [survivor removeObjectForKey:
                                @"lastErrorLanguage"];
                        }
                    }
                }
            }
        }
        if (!survivor[@"lastError"] &&
            LCSafeString(dropped[@"lastError"]).length) {
            survivor[@"lastError"] = dropped[@"lastError"];
            NSString *tag = LCSafeString(dropped[@"lastErrorLanguage"]);
            if (tag.length) {
                survivor[@"lastErrorLanguage"] = tag;
            }
        }
        all[survivorKey] = survivor;
        [all removeObjectForKey:droppedKey];
        [[self defaults] setObject:all forKey:kSourceHealthDefaultsKey];
    }
}

- (void)applyStoredHealthToStatus:(LCSourceStatus *)status {
    NSString *key = [self healthKeyForStatus:status];
    if (!key.length) {
        return;
    }
    NSDictionary *all = LCSafeDictionary(
        [[self defaults] dictionaryForKey:kSourceHealthDefaultsKey]);
    NSDictionary *entry = LCSafeDictionary(all[key]);
    NSNumber *success = LCSafeNumber(entry[@"lastSuccess"]);
    NSNumber *failure = LCSafeNumber(entry[@"lastFailure"]);
    if (success) {
        NSDate *date = [NSDate dateWithTimeIntervalSince1970:success.doubleValue];
        if (!status.lastSuccessAt ||
            [date compare:status.lastSuccessAt] == NSOrderedDescending) {
            status.lastSuccessAt = date;
        }
    }
    if (failure) {
        NSDate *date = [NSDate dateWithTimeIntervalSince1970:failure.doubleValue];
        if (!status.lastFailureAt ||
            [date compare:status.lastFailureAt] == NSOrderedDescending) {
            status.lastFailureAt = date;
        }
    }
    // A stored failure newer than the last success is the current
    // health state, not just a timestamp: without this the disk-cache
    // snapshot (no error of its own) would display "Normal" above a
    // Last Failure time later than Last Success.
    if (status.lastFailureAt && !status.errorMessage.length &&
        (!status.lastSuccessAt ||
         [status.lastFailureAt compare:status.lastSuccessAt] ==
             NSOrderedDescending)) {
        NSString *lastError = LCSafeString(entry[@"lastError"]);
        if (lastError.length) {
            // Stored text was localized when recorded; after a
            // language switch (or from a build that stored
            // device-language text) it would mix languages, so only
            // restore it when its language tag matches the UI.
            NSString *tag = LCSafeString(entry[@"lastErrorLanguage"]);
            BOOL matches = [tag isEqualToString:
                LCUpdaterUsesEnglish() ? @"en" : @"zh"];
            status.errorMessage = matches
                ? lastError
                : LCLocalized(@"This source failed to load");
            if (status.apps.count > 0) {
                status.usedCache = YES;
                status.payloadSuccessfullyFetched = NO;
            }
        }
    }
}

/// Set a status error in structured form (see LCSourceStatus.error)
/// and render errorMessage in the current language.
- (void)setErrorForStatus:(LCSourceStatus *)status
                    error:(nullable NSError *)error
               messageKey:(nullable NSString *)messageKey {
    [self setErrorForStatus:status error:error messageKey:messageKey
                  arguments:nil];
}
- (void)setErrorForStatus:(LCSourceStatus *)status
                    error:(nullable NSError *)error
               messageKey:(nullable NSString *)messageKey
                arguments:(nullable NSArray *)arguments {
    status.error = error;
    status.errorMessageKey = messageKey;
    status.errorMessageArguments = arguments;
    status.errorMessage = [self renderedErrorMessageForStatus:status
                                                 relocalizing:NO];
}
- (nullable NSString *)renderedErrorMessageForStatus:(LCSourceStatus *)status
                                        relocalizing:(BOOL)relocalizing {
    // Structured own errors and foreign (system/network) errors
    // both re-render in the current language, so the detail is
    // never dropped on a switch. Only an unstructured own error
    // (description frozen at creation, no structured form) is
    // dropped while relocalizing, keeping the key's message; the
    // initial render keeps it.
    NSString *detail = nil;
    BOOL structured = [status.error.userInfo[
        LCUpdaterErrorMessageKeyUserInfoKey] isKindOfClass:[NSString class]];
    if (status.error &&
        !(relocalizing && !structured &&
          [status.error.domain hasPrefix:@"LCAppUpdater"])) {
        detail = LCUpdaterLocalizedErrorMessage(status.error);
    }
    NSString *key = status.errorMessageKey;
    if (key.length && [key containsString:@"%@"] &&
        !status.errorMessageArguments.count) {
        // The %@-for-error form ("Using cache. %@"): the detail is
        // the argument, re-rendered above in the current language.
        return detail.length
            ? LCLocalizedFormat(key, detail)
            : LCLocalized(@"Using cache.");
    }
    if (key.length && status.errorMessageArguments.count) {
        return LCUpdaterRenderLocalizedMessageKey(
            key, status.errorMessageArguments);
    }
    if (detail.length) {
        return detail;
    }
    if (key.length) {
        return LCLocalized(key);
    }
    return status.errorMessage.length
        ? LCLocalized(@"This source failed to load") : nil;
}
- (void)relocalizeSnapshotErrorMessages {
    LCUpdaterSnapshot *snapshot = self.latestSnapshot;
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        if (status.errorMessage.length) {
            status.errorMessage =
                [self renderedErrorMessageForStatus:status
                                       relocalizing:YES];
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        if (status.errorMessage.length) {
            status.errorMessage =
                [self renderedErrorMessageForStatus:status
                                       relocalizing:YES];
        }
    }
}
/// Completion stamp of the most recent GitHub API success
/// observed by this process (candidate release checks,
/// search, repo-asset detection, source loads). Health
/// stamps record fetch START and candidate/search checks
/// record no health at all, so a slow candidate 403
/// landing after an overlapping sibling succeeded still
/// paused every core check: the sibling's success was
/// invisible to gitHubSuccessRecordedSince:. Completion
/// time is the right stamp — a success that COMPLETED
/// after the failing fetch started proves the API was
/// answering inside its window.
static NSTimeInterval LCLastGitHubSuccessCompletion;
- (void)noteGitHubSuccessCompletion {
    @synchronized ([LCUpdaterService class]) {
        LCLastGitHubSuccessCompletion =
            [NSDate date].timeIntervalSince1970;
    }
}

/// Whether any GitHub success completed after `fetchStart`,
/// or any GitHub source recorded a health success from a
/// fetch that started after it (the stamp field; legacy
/// entries fall back to lastSuccess). Used to suppress a
/// stale rate-limit pause.
- (BOOL)gitHubSuccessRecordedSince:(NSDate * _Nullable)fetchStart {
    if (!fetchStart) {
        return NO;
    }
    @synchronized ([LCUpdaterService class]) {
        if (LCLastGitHubSuccessCompletion >
            fetchStart.timeIntervalSince1970) {
            return YES;
        }
    }
    NSDictionary *all = LCSafeDictionary(
        [[self defaults] dictionaryForKey:kSourceHealthDefaultsKey]);
    for (NSString *key in all) {
        // GitHub health keys only: a JSON source succeeding
        // says nothing about the GitHub API limit.
        if (![key hasPrefix:@"gh:"]) {
            continue;
        }
        NSDictionary *entry = LCSafeDictionary(all[key]);
        NSTimeInterval stamp =
            LCSafeNumber(entry[@"stamp"]).doubleValue;
        NSTimeInterval success =
            LCSafeNumber(entry[@"lastSuccess"]).doubleValue;
        NSTimeInterval failure =
            LCSafeNumber(entry[@"lastFailure"]).doubleValue;
        NSTimeInterval recordedStart =
            stamp > 0 ? stamp : success;
        if (success > 0 && success >= failure &&
            recordedStart >
                fetchStart.timeIntervalSince1970) {
            return YES;
        }
    }
    return NO;
}
- (BOOL)singleSourceRefreshInFlight {
    @synchronized (_persistLock) {
        return _singleSourceRefreshWaiters.count > 0;
    }
}
- (void)recordHealthForStatus:(LCSourceStatus *)status
                      success:(BOOL)success
                         date:(NSDate *)date
                   fetchStart:(NSDate * _Nullable)fetchStart {
    NSString *key = [self healthKeyForStatus:status];
    if (!key.length || !date) {
        return;
    }
    @synchronized (_persistLock) {
        // Deleted-source resurrection guard, atomic with
        // the write: a fetch that started before its
        // source was deleted (tombstone) or whose source
        // is no longer configured records no health, even
        // inside its deadline — removal already cleared
        // the entry, and re-adding the source must not
        // inherit this fetch's outcome. (Every loader
        // passes fetchStart; a nil-start record for a
        // configured source with no tombstone still lands.)
        if (![self sourceStillConfiguredForStatus:status] ||
            [self deletionTombstoneBlocksStatus:status
                                     fetchStart:fetchStart]) {
            return;
        }
        NSMutableDictionary *all = [LCSafeDictionary(
            [[self defaults] dictionaryForKey:kSourceHealthDefaultsKey])
            mutableCopy] ?: [NSMutableDictionary dictionary];
        NSMutableDictionary *entry =
            [LCSafeDictionary(all[key]) mutableCopy] ?:
            [NSMutableDictionary dictionary];
        // Stamp guard, checked under the lock with the
        // write: a health stamp newer than this fetch's
        // start belongs to a newer fetch, and this
        // older-start fetch finishing late (deadline or
        // not) must not overwrite it or its error text.
        // Compare fetch-start stamps: entry[@"stamp"] is the
        // start of the fetch that last recorded health.
        // Legacy entries have no stamp field; their
        // success/failure times are the fallback. Persisting
        // completion times as the guard stamp blocked a
        // newer-start fetch finishing after an older-start
        // one.
        NSTimeInterval storedStamp =
            LCSafeNumber(entry[@"stamp"]).doubleValue;
        if (storedStamp <= 0) {
            storedStamp = MAX(
                LCSafeNumber(entry[@"lastSuccess"]).doubleValue,
                LCSafeNumber(entry[@"lastFailure"]).doubleValue);
        }
        if (!LCUpdaterStampWriteAllowed(storedStamp,
                                        fetchStart)) {
            // Blocked: a newer fetch already recorded health.
            // Never flip this status against that verdict: a
            // blocked success must not restore the stored
            // failure as its error, and a blocked failure
            // must not error over a stored newer success.
            NSTimeInterval storedSuccess =
                LCSafeNumber(entry[@"lastSuccess"]).doubleValue;
            NSTimeInterval storedFailure =
                LCSafeNumber(entry[@"lastFailure"]).doubleValue;
            if (success) {
                status.errorMessage = nil;
                status.error = nil;
                status.lastSuccessAt = date;
            } else if (storedSuccess >= storedFailure &&
                       storedSuccess > 0) {
                status.errorMessage = nil;
                status.error = nil;
                status.lastSuccessAt =
                    [NSDate dateWithTimeIntervalSince1970:
                                storedSuccess];
            } else {
                [self applyStoredHealthToStatus:status];
            }
            return;
        }
        entry[@"stamp"] = @((fetchStart ?: date)
                                .timeIntervalSince1970);
        if (success) {
            status.lastSuccessAt = date;
        } else {
            status.lastFailureAt = date;
        }
        entry[success ? @"lastSuccess" : @"lastFailure"] =
            @(date.timeIntervalSince1970);
        if (!success && status.errorMessage.length) {
            // Cap the persisted text: a server-supplied error
            // body must not bloat defaults via the health store.
            // Composed-sequence-safe truncation: a plain
            // substringToIndex:500 can split a surrogate
            // pair and persist a lone half.
            entry[@"lastError"] =
                LCUpdaterTruncatedString(status.errorMessage, 500);
            entry[@"lastErrorLanguage"] =
                LCUpdaterUsesEnglish() ? @"en" : @"zh";
        }
        all[key] = entry;
        if (all.count > 1000) {
            // Write cap: health is per-source transient
            // state; a corrupted/restored store must not
            // grow it without bound. Keep the 1000 most
            // recently active (max of success/failure),
            // never the entry just recorded. One sort.
            NSArray<NSString *> *ranked =
                [all.allKeys sortedArrayUsingComparator:
                    ^NSComparisonResult(NSString *a, NSString *b) {
                        if ([a isEqualToString:key]) {
                            return NSOrderedAscending;
                        }
                        if ([b isEqualToString:key]) {
                            return NSOrderedDescending;
                        }
                        NSDictionary *entryA =
                            LCSafeDictionary(all[a]);
                        NSDictionary *entryB =
                            LCSafeDictionary(all[b]);
                        NSTimeInterval timeA = MAX(
                            LCSafeNumber(entryA[@"lastSuccess"])
                                .doubleValue,
                            LCSafeNumber(entryA[@"lastFailure"])
                                .doubleValue);
                        NSTimeInterval timeB = MAX(
                            LCSafeNumber(entryB[@"lastSuccess"])
                                .doubleValue,
                            LCSafeNumber(entryB[@"lastFailure"])
                                .doubleValue);
                        if (timeA != timeB) {
                            return timeA > timeB
                                ? NSOrderedAscending
                                : NSOrderedDescending;
                        }
                        return [a compare:b];
                    }];
            for (NSString *stale in
                 [ranked subarrayWithRange:
                     NSMakeRange(1000, ranked.count - 1000)]) {
                [all removeObjectForKey:stale];
            }
        }
        [[self defaults] setObject:all forKey:kSourceHealthDefaultsKey];
    }
    [self applyStoredHealthToStatus:status];
}

/// Health recording gated on the fetch deadline and start.
/// A fetch that finishes after its deadline is a zombie:
/// its failure (or success) stamp landing now could
/// overwrite a newer fetch's fresher health for the same
/// source. Inside the deadline the stamp guard in the
/// core method still blocks an older-start fetch (e.g. a
/// slow single-source load racing a full build) from
/// overwriting health a newer fetch already recorded.
/// Every loader health record goes through here; all
/// loaders now carry a deadline + fetchStart, including
/// single-source and unlock loads.
- (void)recordHealthForStatus:(LCSourceStatus *)status
                      success:(BOOL)success
                         date:(NSDate *)date
         unlessDeadlinePassed:(NSDate * _Nullable)deadline
                   fetchStart:(NSDate * _Nullable)fetchStart {
    if (deadline && deadline.timeIntervalSinceNow <= 0) {
        return;
    }
    [self recordHealthForStatus:status success:success
                           date:date fetchStart:fetchStart];
}

#pragma mark - Manual app bindings (1.5.1)

/// Load every stored binding through the credential sanitizer and write
/// the migrated dictionary back when anything changed. Bindings persisted
/// before redaction existed can carry credential-bearing source URLs;
/// sanitizing only the binding being saved would leave the rest in
/// plaintext until each happened to be re-saved. The read-modify-write
/// runs under _persistLock (recursive, so binding mutations below can
/// hold it across their whole check-and-write): unlocked, a sanitized
/// writeback racing a save/remove resurrected the pre-save dictionary.
- (void)noteAppBindingsChanged {
    @synchronized (_persistLock) {
        _appBindingsGeneration++;
    }
}
- (NSUInteger)appBindingsGeneration {
    @synchronized (_persistLock) {
        return _appBindingsGeneration;
    }
}
- (NSDictionary *)sanitizedStoredAppBindings {
    @synchronized (_persistLock) {
        NSDictionary *stored = LCSafeDictionary(
            [[self defaults] dictionaryForKey:LCUpdaterAppBindingsDefaultsKey]);
        NSDictionary *sanitized = LCUpdaterSanitizedAppBindings(stored);
        if (stored && ![sanitized isEqualToDictionary:stored]) {
            [[self defaults] setObject:sanitized
                                forKey:LCUpdaterAppBindingsDefaultsKey];
            [self noteAppBindingsChanged];
        }
        return sanitized;
    }
}

- (nullable NSDictionary *)appBindingForBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCTrimmedBundleIdentifier(LCSafeString(bundleIdentifier)).lowercaseString;
    if (key.length == 0) {
        return nil;
    }
    NSDictionary *all = [self sanitizedStoredAppBindings];
    return LCSafeDictionary(all[key]);
}

- (NSDictionary<NSString *, NSDictionary *> *)appBindingsSnapshot {
    return [self sanitizedStoredAppBindings] ?: @{};
}

- (void)saveAppBinding:(NSDictionary *)binding forBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCTrimmedBundleIdentifier(LCSafeString(bundleIdentifier)).lowercaseString;
    NSMutableDictionary *manual =
        [LCUpdaterSanitizedAppBinding(binding) mutableCopy];
    // Explicit Link is manual by definition: an auto marker
    // riding in (restore/import) must not make it repointable.
    [manual removeObjectForKey:@"auto"];
    [manual removeObjectForKey:@"boundAt"];
    if (key.length == 0 || !manual) {
        return;
    }
    // Whole read-modify-write under _persistLock, tombstone
    // clear included, so a concurrent auto-bind/remove/restore
    // cannot interleave and resurrect or drop this binding.
    // Lock order is _persistLock -> alias lock; the alias
    // change notification posts after the alias lock drops,
    // and its observer's generation bump re-enters
    // _persistLock recursively (@synchronized), preserving
    // the synchronous bump timing.
    @synchronized (_persistLock) {
        NSMutableDictionary *all = [[self sanitizedStoredAppBindings] mutableCopy];
        all[key] = manual;
        // Through the sanitizer so the write cap applies
        // to this write too (manual-first eviction keeps
        // the link just made).
        [[self defaults]
            setObject:LCUpdaterSanitizedAppBindings(all)
               forKey:LCUpdaterAppBindingsDefaultsKey];
        [self noteAppBindingsChanged];
        // Explicit Link ends the unlink tombstone for the linked
        // source only: clearing the whole bundle revived every
        // other source the user had unlinked.
        NSString *linkedSource = LCUpdaterBindingSourceKey(manual);
        if (linkedSource.length) {
            LCUpdaterClearInstalledReleaseAliasUnlink(key, linkedSource);
        }
        // Bindings drive match classification: an in-flight
        // build classified without this binding must not publish
        // over it. Batch auto-link bumps per link, then refreshes
        // once — harmless, generation is equality-only.
        [self bumpStateGeneration];
    }
}

- (BOOL)saveAutoAppBinding:(NSDictionary *)binding forBundleIdentifier:(NSString *)bundleIdentifier {
    return [self saveAutoAppBinding:binding
                forBundleIdentifier:bundleIdentifier
                            boundAt:0];
}
- (BOOL)saveAutoAppBinding:(NSDictionary *)binding
       forBundleIdentifier:(NSString *)bundleIdentifier
                   boundAt:(NSTimeInterval)boundAt {
    NSString *key = LCTrimmedBundleIdentifier(LCSafeString(bundleIdentifier)).lowercaseString;
    NSMutableDictionary *autoBinding =
        [LCUpdaterSanitizedAppBinding(binding) mutableCopy];
    if (key.length == 0 || !autoBinding) {
        return NO;
    }
    autoBinding[@"auto"] = @YES;
    // Check-and-write under _persistLock: the manual-binding
    // and tombstone checks must describe the same stored
    // state the write replaces, or a manual Link / unlink
    // landing between check and write was overwritten by
    // this auto binding. (Lock order _persistLock -> alias
    // lock, as in saveAppBinding:.)
    @synchronized (_persistLock) {
        NSDictionary *existing =
            [self appBindingForBundleIdentifier:key];
        if (existing && !LCUpdaterBindingIsAuto(existing)) {
            return NO; // manual binding is never repointed
        }
        NSString *sourceKey = LCUpdaterBindingSourceKey(autoBinding);
        if (!sourceKey.length ||
            LCUpdaterInstalledReleaseAliasUnlinkBlocks(key, sourceKey)) {
            return NO;
        }
        // Same source already bound: no rewrite. Restamping
        // boundAt on every reconcile/self-heal pass would report
        // a change (and post a refresh) forever.
        if (existing &&
            [LCUpdaterBindingSourceKey(existing)
                isEqualToString:sourceKey]) {
            NSString *existingName = LCSafeString(existing[@"appName"]);
            NSString *newName = LCSafeString(autoBinding[@"appName"]);
            if (!newName.length || !existingName.length ||
                [existingName caseInsensitiveCompare:newName] ==
                    NSOrderedSame) {
                return NO;
            }
        }
        autoBinding[@"boundAt"] = @(boundAt > 0 ? boundAt
            : [NSDate date].timeIntervalSince1970);
        NSMutableDictionary *all = [[self sanitizedStoredAppBindings] mutableCopy];
        all[key] = autoBinding;
        [[self defaults]
            setObject:LCUpdaterSanitizedAppBindings(all)
               forKey:LCUpdaterAppBindingsDefaultsKey];
        [self noteAppBindingsChanged];
        [self bumpStateGeneration];
        return YES;
    }
}

/// Source key a stored binding points at, for unlink
/// tombstoning (gh:owner/repo or the canonical JSON URL).
static NSString *LCUpdaterSourceKeyForBinding(NSDictionary *binding) {
    if (![binding isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    if ([binding[@"kind"] isEqualToString:@"github"]) {
        NSString *repo = LCSafeString(binding[@"repo"]);
        return repo.length
            ? [@"gh:" stringByAppendingString:repo.lowercaseString]
            : nil;
    }
    if ([binding[@"kind"] isEqualToString:@"json"]) {
        return LCUpdaterNormalizedSourceKey(
            LCSafeString(binding[@"url"]));
    }
    return nil;
}

- (void)removeAppBindingForBundleIdentifier:(NSString *)bundleIdentifier {
    NSString *key = LCTrimmedBundleIdentifier(LCSafeString(bundleIdentifier)).lowercaseString;
    if (key.length == 0) {
        return;
    }
    // Tombstone + delete under _persistLock as one step: an
    // auto-bind racing the removal either lands first (and
    // is tombstoned/deleted here) or after (and sees the
    // tombstone), never between the two. The tombstone
    // notification's observer bump re-enters _persistLock
    // recursively, as in saveAppBinding:.
    @synchronized (_persistLock) {
        NSDictionary *stored = [self sanitizedStoredAppBindings];
        NSDictionary *existing = LCSafeDictionary(stored[key]);
        // Tombstone before deleting: alias reverse-matching must
        // not revive the link the moment the binding goes, and
        // auto-rebinding stays blocked until an explicit Link.
        // Tombstone EVERY alias source for the bundle, not just
        // the most recent: blocking only the newest let an older
        // alias source revive the link immediately.
        NSString *boundSource = LCUpdaterSourceKeyForBinding(existing);
        NSMutableSet<NSString *> *tombstoneSources =
            [NSMutableSet setWithArray:
                LCUpdaterInstalledReleaseAliasSourceKeys(key)];
        if (boundSource.length) {
            [tombstoneSources addObject:boundSource];
        }
        for (NSString *source in tombstoneSources) {
            LCUpdaterRecordInstalledReleaseAliasUnlink(key, source);
        }
        if (!existing) {
            if (tombstoneSources.count) {
                [self bumpStateGeneration];
            }
            return;
        }
        NSMutableDictionary *all = [stored mutableCopy];
        [all removeObjectForKey:key];
        [[self defaults] setObject:all forKey:LCUpdaterAppBindingsDefaultsKey];
        [self noteAppBindingsChanged];
        // See saveAppBinding: an in-flight build still matching
        // through this binding must not publish over its removal.
        [self bumpStateGeneration];
    }
}

/// Config-restore entry point: replace the whole bindings
/// store under _persistLock (sanitized here as well as by the
/// caller), instead of the restore path writing defaults
/// directly and racing a concurrent save/remove. No state
/// generation bump: restore owns the deferred-evaluation /
/// bump timing for the whole configuration. (The bindings
/// generation still moves, so cached binding pairs cannot
/// outlive the restore.)
- (void)restoreAppBindings:(nullable NSDictionary *)bindings {
    // nil = the backup's absent-key sentinel: remove the
    // store under the same lock instead of writing an
    // empty dictionary the merge semantics would keep.
    NSDictionary *sanitized = bindings
        ? LCUpdaterSanitizedAppBindings(
              [bindings isKindOfClass:[NSDictionary class]]
                  ? bindings : nil)
        : nil;
    @synchronized (_persistLock) {
        if (sanitized) {
            [[self defaults] setObject:sanitized
                                forKey:LCUpdaterAppBindingsDefaultsKey];
        } else {
            [[self defaults]
                removeObjectForKey:LCUpdaterAppBindingsDefaultsKey];
        }
        [self noteAppBindingsChanged];
    }
}

- (nullable LCSourceApp *)boundSourceAppForInstalledApp:(LCInstalledApp *)app
                                              inLibrary:(NSArray<LCSourceApp *> *)library {
    if (!app.bundleIdentifier.length) {
        return nil;
    }
    return [self boundSourceAppForInstalledApp:app
                                     inLibrary:library
                                   withBinding:[self appBindingForBundleIdentifier:app.bundleIdentifier]];
}

- (nullable LCSourceApp *)boundSourceAppForInstalledApp:(LCInstalledApp *)app
                                              inLibrary:(NSArray<LCSourceApp *> *)library
                                            withBinding:(nullable NSDictionary *)binding {
    if (!app.bundleIdentifier.length || !binding) {
        return nil;
    }
    NSString *boundAppName = [binding[@"appName"]
        isKindOfClass:[NSString class]] ? binding[@"appName"] : @"";
    for (LCSourceApp *sourceApp in library) {
        // An empty-name JSON binding (declared-bundle match
        // at bind time) must not claim the source's first
        // listing: only a listing declaring the installed
        // bundle matches it.
        if ([binding[@"kind"] isEqualToString:@"json"] &&
            boundAppName.length == 0 &&
            !(LCTrimmedBundleIdentifier(sourceApp.bundleIdentifier)
                  .length &&
              [LCTrimmedBundleIdentifier(sourceApp.bundleIdentifier)
                  caseInsensitiveCompare:
                      LCTrimmedBundleIdentifier(
                          app.bundleIdentifier)] ==
                  NSOrderedSame)) {
            continue;
        }
        if (LCUpdaterBindingMatchesSource(binding, sourceApp.isGitHub,
                                          sourceApp.gitHubFullName,
                                          sourceApp.sourceURL,
                                          sourceApp.name)) {
            return sourceApp;
        }
    }
    // A binding recorded against a duplicate spelling of a source
    // (http vs https, raw vs proxy, …) must keep matching after
    // the duplicates merge into the surviving spelling. The stored
    // binding URL is sanitized (query/userinfo replaced by
    // __lc_*_sha256 markers), so canonicalize the candidate's
    // sanitized form too — comparing the marker form against the
    // raw tokenized URL could never match. First pass keeps the
    // marker (token identity); second pass strips it from both
    // sides, which is what lets a tokenized proxy spelling match
    // its direct survivor (the marker sits in the proxy's outer
    // query, where canonicalization rightly refuses to unwrap).
    // A candidate whose bundle ID is the bound app needs no name
    // equality (the source may list it under another display name).
    if ([binding[@"kind"] isEqualToString:@"json"] &&
        [binding[@"url"] isKindOfClass:[NSString class]]) {
        NSString *(^stripQueryMarker)(NSString *) =
            ^NSString *(NSString *text) {
                NSRange marker =
                    [text rangeOfString:@"?__lc_query_sha256="];
                return marker.location == NSNotFound
                    ? text : [text substringToIndex:marker.location];
            };
        NSString *boundName = [binding[@"appName"]
            isKindOfClass:[NSString class]] ? binding[@"appName"] : @"";
        NSString *boundBundle =
            LCTrimmedBundleIdentifier(app.bundleIdentifier).lowercaseString;
        for (NSUInteger pass = 0; pass < 2; pass++) {
            NSString *boundURL = pass == 0
                ? binding[@"url"] : stripQueryMarker(binding[@"url"]);
            NSString *boundKey = LCUpdaterCanonicalJSONSourceKey(boundURL);
            if (!boundKey.length) {
                continue;
            }
            for (LCSourceApp *sourceApp in library) {
                if (sourceApp.isGitHub) {
                    continue;
                }
                NSString *sanitized =
                    LCUpdaterCanonicalArchiveURLString(sourceApp.sourceURL);
                if (pass == 1) {
                    sanitized = stripQueryMarker(sanitized ?: @"");
                }
                if (![boundKey isEqualToString:
                        LCUpdaterCanonicalJSONSourceKey(sanitized) ?: @""]) {
                    continue;
                }
                BOOL bundleMatches = boundBundle.length &&
                    [LCTrimmedBundleIdentifier(sourceApp.bundleIdentifier)
                        .lowercaseString isEqualToString:boundBundle];
                if (bundleMatches ||
                    (boundName.length > 0 && sourceApp.name.length &&
                     [sourceApp.name caseInsensitiveCompare:boundName] ==
                         NSOrderedSame)) {
                    return sourceApp;
                }
            }
        }
    }
    return nil;
}

static NSString *LCStripQueryMarker(NSString *text) {
    NSRange marker =
        [text rangeOfString:@"?__lc_query_sha256="];
    return marker.location == NSNotFound
        ? text : [text substringToIndex:marker.location];
}

/// Indexes for bound-source resolution over one library:
/// GitHub source key -> first listing, canonical JSON URL
/// -> listings, and canonical JSON source key (marker kept
/// / stripped) -> listings, every bucket in library order.
/// Bound resolution was a full library scan per installed
/// app (canonicalizing every listing's URL each time), so
/// every fill — including 0.7 s progressive partials — was
/// O(installed x library) whenever bindings existed.
- (NSDictionary *)boundSourceIndexForLibrary:
        (NSArray<LCSourceApp *> *)library {
    NSMutableDictionary<NSString *, LCSourceApp *> *github =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *,
                        NSMutableArray<LCSourceApp *> *>
        *jsonByCanonical = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *,
                        NSMutableArray<LCSourceApp *> *>
        *jsonByJSONKey = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *,
                        NSMutableArray<LCSourceApp *> *>
        *jsonByStrippedJSONKey =
            [NSMutableDictionary dictionary];
    void (^add)(NSMutableDictionary *, NSString *,
                LCSourceApp *) =
        ^(NSMutableDictionary *index, NSString *key,
          LCSourceApp *app) {
            if (!key.length) {
                return;
            }
            if (!index[key]) {
                index[key] = [NSMutableArray array];
            }
            [index[key] addObject:app];
        };
    for (LCSourceApp *sourceApp in library) {
        if (sourceApp.isGitHub) {
            NSString *key = LCUpdaterGitHubSourceKey(
                sourceApp.gitHubFullName);
            if (key.length && !github[key]) {
                github[key] = sourceApp;
            }
            continue;
        }
        NSString *canonical =
            LCUpdaterCanonicalArchiveURLString(
                sourceApp.sourceURL);
        add(jsonByCanonical, canonical, sourceApp);
        add(jsonByJSONKey,
            LCUpdaterCanonicalJSONSourceKey(canonical),
            sourceApp);
        add(jsonByStrippedJSONKey,
            LCUpdaterCanonicalJSONSourceKey(
                LCStripQueryMarker(canonical ?: @"")),
            sourceApp);
    }
    return @{@"github": github,
             @"jsonByCanonical": jsonByCanonical,
             @"jsonByJSONKey": jsonByJSONKey,
             @"jsonByStrippedJSONKey":
                 jsonByStrippedJSONKey};
}

/// Indexed twin of boundSourceAppForInstalledApp:inLibrary:
/// withBinding: — identical verdicts (same predicates,
/// buckets preserve library order, first match wins), but
/// only the binding's own bucket is scanned. The linear
/// variant stays for one-off callers.
- (nullable LCSourceApp *)boundSourceAppForInstalledApp:
        (LCInstalledApp *)app
    withBinding:(nullable NSDictionary *)binding
          index:(NSDictionary *)index {
    if (!app.bundleIdentifier.length || !binding) {
        return nil;
    }
    NSString *boundAppName = [binding[@"appName"]
        isKindOfClass:[NSString class]] ? binding[@"appName"] : @"";
    if ([binding[@"kind"] isEqualToString:@"github"]) {
        NSString *boundKey = [binding[@"repo"]
            isKindOfClass:[NSString class]]
            ? LCUpdaterGitHubSourceKey(binding[@"repo"]) : nil;
        LCSourceApp *candidate =
            boundKey.length ? index[@"github"][boundKey] : nil;
        return candidate &&
                LCUpdaterBindingMatchesSource(
                    binding, candidate.isGitHub,
                    candidate.gitHubFullName,
                    candidate.sourceURL, candidate.name)
            ? candidate : nil;
    }
    if (![binding[@"kind"] isEqualToString:@"json"] ||
        ![binding[@"url"] isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *boundCanonical =
        LCUpdaterCanonicalArchiveURLStringFromString(
            binding[@"url"]);
    for (LCSourceApp *sourceApp in
         index[@"jsonByCanonical"][boundCanonical ?: @""] ?: @[]) {
        if (boundAppName.length == 0 &&
            !(LCTrimmedBundleIdentifier(sourceApp.bundleIdentifier)
                  .length &&
              [LCTrimmedBundleIdentifier(sourceApp.bundleIdentifier)
                  caseInsensitiveCompare:
                      LCTrimmedBundleIdentifier(
                          app.bundleIdentifier)] ==
                  NSOrderedSame)) {
            continue;
        }
        if (LCUpdaterBindingMatchesSource(binding, sourceApp.isGitHub,
                                          sourceApp.gitHubFullName,
                                          sourceApp.sourceURL,
                                          sourceApp.name)) {
            return sourceApp;
        }
    }
    // Duplicate-spelling passes, as in the linear variant.
    NSString *boundBundle =
        LCTrimmedBundleIdentifier(app.bundleIdentifier).lowercaseString;
    for (NSUInteger pass = 0; pass < 2; pass++) {
        NSString *boundURL = pass == 0
            ? binding[@"url"] : LCStripQueryMarker(binding[@"url"]);
        NSString *boundKey = LCUpdaterCanonicalJSONSourceKey(boundURL);
        if (!boundKey.length) {
            continue;
        }
        NSDictionary *bucketIndex = pass == 0
            ? index[@"jsonByJSONKey"]
            : index[@"jsonByStrippedJSONKey"];
        for (LCSourceApp *sourceApp in
             bucketIndex[boundKey] ?: @[]) {
            BOOL bundleMatches = boundBundle.length &&
                [LCTrimmedBundleIdentifier(sourceApp.bundleIdentifier)
                    .lowercaseString isEqualToString:boundBundle];
            if (bundleMatches ||
                (boundAppName.length > 0 && sourceApp.name.length &&
                 [sourceApp.name caseInsensitiveCompare:boundAppName] ==
                     NSOrderedSame)) {
                return sourceApp;
            }
        }
    }
    return nil;
}

- (NSArray<NSArray<NSString *> *> *)followBindingPairsForSnapshot:
    (nullable LCUpdaterSnapshot *)snapshot {
    if (!snapshot) {
        return @[];
    }
    // Cache per snapshot: notification evaluation called this
    // once per follow on the main queue, rebuilding the full
    // bound-source index (8879 canonicalizations) every time.
    // Validated by generation/counts/signature + the bindings
    // generation (bindings can change without a new snapshot;
    // every bindings write goes through this service and bumps
    // it). Fingerprinting on the generation keeps a cache hit
    // from re-sanitizing the whole bindings store and hashing
    // its description just to prove nothing changed.
    NSString *(^fingerprint)(void) = ^NSString * {
        return [NSString stringWithFormat:
            @"%lu|%lu|%lu|%@|%lu",
            (unsigned long)snapshot.stateGeneration,
            (unsigned long)snapshot.library.count,
            (unsigned long)snapshot.installedApps.count,
            snapshot.displaySignature ?: @"",
            (unsigned long)[self appBindingsGeneration]];
    };
    NSString *pairsFingerprint = fingerprint();
    static const char kPairsKey;
    NSDictionary *cachedPairs =
        objc_getAssociatedObject(snapshot, &kPairsKey);
    if ([cachedPairs[@"fingerprint"]
            isEqualToString:pairsFingerprint]) {
        return cachedPairs[@"pairs"] ?: @[];
    }
    NSDictionary *bindingsForCache =
        [self sanitizedStoredAppBindings];
    // The sanitizer writeback may have bumped the bindings
    // generation; fingerprint the state actually resolved
    // below so the next call hits instead of missing once.
    pairsFingerprint = fingerprint();
    NSArray<LCSourceApp *> *library = snapshot.library ?: @[];
    // Resolve every stored binding, not only bound matches:
    // after X is uninstalled no match remains, but its
    // binding to source bundle Y must still make the
    // equivalence symmetric from Y's side. The pure policy
    // canonicalizes/dedupes and drops a pair whose installed
    // key is installed AND bundle-listed (binding ignored
    // for matching then), keeping uninstalled pairs.
    NSMutableArray<NSArray<NSString *> *> *resolved =
        [NSMutableArray array];
    NSDictionary *boundIndex =
        [self boundSourceIndexForLibrary:library];
    NSDictionary *bindings = bindingsForCache;
    NSArray<NSString *> *bindingKeys =
        [bindings.allKeys sortedArrayUsingSelector:
            @selector(compare:)];
    for (NSString *bindingKey in bindingKeys) {
        LCInstalledApp *probe = [[LCInstalledApp alloc] init];
        probe.bundleIdentifier = bindingKey;
        // Pass the already-sanitized snapshot binding in:
        // the two-argument variant re-reads/re-sanitizes
        // the whole store for every binding key.
        LCSourceApp *bound =
            [self boundSourceAppForInstalledApp:probe
                                    withBinding:
                                        LCSafeDictionary(
                                            bindings[bindingKey])
                                          index:boundIndex];
        if (bound) {
            [resolved addObject:
                @[bindingKey, bound.bundleIdentifier ?: @""]];
        }
    }
    NSMutableArray<NSString *> *installedKeys =
        [NSMutableArray array];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        if (app.bundleIdentifier.length) {
            [installedKeys addObject:app.bundleIdentifier];
        }
    }
    NSMutableArray<NSString *> *libraryKeys =
        [NSMutableArray array];
    for (LCSourceApp *app in library) {
        if (app.bundleIdentifier.length) {
            [libraryKeys addObject:app.bundleIdentifier];
        }
    }
    NSArray<NSArray<NSString *> *> *pairs =
        LCUpdaterFollowBindingPairs(resolved, installedKeys,
                                    libraryKeys);
    objc_setAssociatedObject(snapshot, &kPairsKey,
        @{@"fingerprint": pairsFingerprint,
          @"pairs": pairs ?: @[]},
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return pairs;
}

- (NSArray<NSString *> *)followEquivalentBundleKeysForBundleIdentifier:
    (nullable NSString *)bundleIdentifier
    inSnapshot:(nullable LCUpdaterSnapshot *)snapshot {
    return LCUpdaterFollowEquivalentBundleKeys(
        bundleIdentifier,
        [self followBindingPairsForSnapshot:snapshot]);
}

#pragma mark - Caches

- (NSURL *)jsonCacheDirectory {
    NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    if (!caches) {
        return nil;
    }
    NSURL *dir = [caches URLByAppendingPathComponent:LCUpdaterJSONCacheDirectoryName isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

- (NSURL *)cacheFileURLForJSONSource:(NSURL *)url
                       unlockedUDID:(NSString *)udid {
    if (!url.absoluteString.length) {
        return nil;
    }
    NSURL *dir = [self jsonCacheDirectory];
    if (!dir) {
        return nil;
    }
    // Locked and unlocked payloads are different documents for the
    // same configured URL (downloadURLs appear only with ?udid=),
    // so they cache under different keys: a pre-unlock cache can
    // never be read back as a post-unlock result, and vice versa.
    // The unlocked key also carries a hash of the UDID the
    // payload was fetched for, so a UDID change can never serve
    // the previous UDID's unlocked payload. The locked name is
    // the long-standing shared one (LiveContainer's Sources
    // page uses the same file).
    NSString *identity = udid.length
        ? [NSString stringWithFormat:@"%@|lc-unlocked|%@",
              url.absoluteString, LCSHA256Hex(udid)]
        : url.absoluteString;
    NSString *name = [NSString stringWithFormat:@"%@.json", LCSHA256Hex(identity)];
    return [dir URLByAppendingPathComponent:name];
}
- (NSURL *)cacheFileURLForJSONSource:(NSURL *)url unlocked:(BOOL)unlocked {
    // Unlocked variant only with a known UDID: without one
    // there is no unlocked payload to read or write, and
    // returning the locked file here would mislabel it. The
    // UDID is captured once, here, never re-read by a caller
    // after a fetch.
    NSString *udid = unlocked ? [self deviceUDID] : nil;
    if (unlocked && !udid.length) {
        return nil;
    }
    return [self cacheFileURLForJSONSource:url unlockedUDID:udid];
}
- (NSURL *)cacheFileURLForJSONSource:(NSURL *)url {
    // Cache choice follows the actual fetch: authorized but
    // no UDID fetches (and caches) the locked payload. The
    // fetch UDID is captured once for the choice.
    return [self cacheFileURLForJSONSource:url
                              unlockedUDID:
                                  [self fetchUDIDForJSONSource:url]];
}

/// Redirect base persisted beside a source cache file
/// (<hash>.json.base): the final response URL after
/// redirects, credential-stripped by
/// LCUpdaterSourceRedirectBaseURL, so relative
/// icon/download/unlock URLs in the CACHED payload
/// resolve under the moved location exactly as they did
/// on the fetch that cached it. Without it, a cache-only
/// rebuild resolved them against the configured URL and
/// every relative download pointed at the pre-move path.
/// The sidecar is keyed by the cache file (locked and
/// unlocked variants keep separate bases) and dies with
/// it (removeCacheAndRedirectBaseAtURL:).
- (NSURL *)redirectBaseSidecarURLForCacheURL:(NSURL *)cacheURL {
    return cacheURL.path.length
        ? [NSURL fileURLWithPath:
              [cacheURL.path stringByAppendingString:@".base"]]
        : nil;
}

- (NSURL *)persistedRedirectBaseForCacheURL:(NSURL *)cacheURL
                            configuredURL:(NSURL *)configuredURL {
    NSURL *sidecar =
        [self redirectBaseSidecarURLForCacheURL:cacheURL];
    NSNumber *size = nil;
    [sidecar getResourceValue:&size
                       forKey:NSURLFileSizeKey error:nil];
    NSString *stored = nil;
    if (sidecar && size &&
        size.unsignedLongLongValue <= 4096) {
        stored = [NSString
            stringWithContentsOfURL:sidecar
                           encoding:NSUTF8StringEncoding
                              error:nil];
    }
    // Sidecar format "<base>\n<cache stamp>": cache and
    // sidecar are two files, so the pair is not atomic —
    // a crash between the writes (or a failed sidecar
    // write) left the previous fetch's base beside the
    // new payload, resolving its relative URLs under the
    // wrong location. The stamp is the cache mtime the
    // writer persisted (fetch start); a mismatch means
    // the sidecar belongs to another payload and is
    // ignored. Legacy stamp-less sidecars still read.
    NSString *baseText = nil;
    if (stored.length) {
        NSArray<NSString *> *lines = [stored
            componentsSeparatedByString:@"\n"];
        baseText = [lines.firstObject
            stringByTrimmingCharactersInSet:
                [NSCharacterSet
                    whitespaceAndNewlineCharacterSet]];
        if (lines.count > 1) {
            double stamp = [lines[1] doubleValue];
            NSDictionary *attributes =
                [[NSFileManager defaultManager]
                    attributesOfItemAtPath:cacheURL.path
                                     error:nil];
            NSDate *mtime =
                attributes[NSFileModificationDate];
            if (!(stamp > 0) || !mtime ||
                fabs(mtime.timeIntervalSince1970 - stamp) > 1.0) {
                baseText = nil;
            }
        }
    }
    NSURL *parsed = baseText.length
        ? [NSURL URLWithString:baseText] : nil;
    // Re-run the strip/validate policy on the stored
    // value: a planted or corrupted sidecar can at most
    // name an http/https/file resolution base, never
    // carry credentials into resolved URLs.
    return LCUpdaterSourceRedirectBaseURL(parsed,
                                          configuredURL);
}

- (void)persistRedirectBase:(NSURL *)base
              forCacheURL:(NSURL *)cacheURL
                    stamp:(NSDate *)stamp {
    NSURL *sidecar =
        [self redirectBaseSidecarURLForCacheURL:cacheURL];
    if (!sidecar) {
        return;
    }
    if (!base.absoluteString.length) {
        [[NSFileManager defaultManager] removeItemAtURL:sidecar
                                                  error:nil];
        return;
    }
    NSString *text = stamp
        ? [NSString stringWithFormat:@"%@\n%.6f",
              base.absoluteString,
              stamp.timeIntervalSince1970]
        : base.absoluteString;
    [[text dataUsingEncoding:NSUTF8StringEncoding]
        writeToURL:sidecar atomically:YES];
}

- (void)removeCacheAndRedirectBaseAtURL:(NSURL *)cacheURL {
    if (!cacheURL) {
        return;
    }
    // Under _persistLock, serialized against the zombie
    // cache write's check-and-write: a fetch finishing
    // after its deadline either writes before the delete
    // (and is deleted) or sees the missing file and
    // stands down — never resurrects a deleted cache.
    @synchronized (_persistLock) {
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm removeItemAtURL:cacheURL error:nil];
        NSURL *sidecar =
            [self redirectBaseSidecarURLForCacheURL:cacheURL];
        if (sidecar) {
            [fm removeItemAtURL:sidecar error:nil];
        }
    }
}

- (NSURL *)gitHubCacheDirectory {
    NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    if (!caches) {
        return nil;
    }
    NSURL *dir = [[caches URLByAppendingPathComponent:@"LCAppUpdater" isDirectory:YES] URLByAppendingPathComponent:@"github" isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

- (NSURL *)cacheFileURLForGitHubRepo:(LCGitHubRepo *)repo {
    NSURL *dir = [self gitHubCacheDirectory];
    if (!dir) {
        return nil;
    }
    NSString *name = [NSString stringWithFormat:@"%@.json", LCSHA256Hex(repo.fullName.lowercaseString)];
    return [dir URLByAppendingPathComponent:name];
}

#pragma mark - Cached snapshot (1.5.16)

/// Modification date of a cache file: the time this source was last
/// successfully fetched by either LiveContainer or this plugin.
/// A future mtime (clock skew, restored backup) clamps to now:
/// unclamped it stayed "fresh" until mtime+TTL — even at TTL 0,
/// where a negative age passed the freshness test — and showed
/// a future last-success time. Clamped, not discarded: the
/// cache still counts as just-fetched.
- (NSDate *)modificationDateOfFileAtURL:(NSURL *)url {
    if (!url.path.length) {
        return nil;
    }
    // Read + future-mtime reset under _persistLock,
    // serialized against cache writes/deletes (which hold
    // the same lock; @synchronized recurses for the
    // writeSourceCacheData: caller). Unlocked, the reset
    // could land on a cache file a concurrent fetch had
    // just rewritten, stamping the fresh payload
    // distantPast and forcing a needless refetch cycle.
    @synchronized (_persistLock) {
        NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:nil];
        NSDate *date = LCSafeDate(attributes[NSFileModificationDate]);
        NSDate *now = [NSDate date];
        if (date && [date timeIntervalSinceDate:now] > 300) {
            // Future mtime (skew/restore): reset the file
            // itself, not just the read value — clamping to
            // now made the cache permanently fresh AND
            // blocked every rewrite (mtime > fetchStart)
            // until real time caught up.
            NSDate *past = [NSDate distantPast];
            [[NSFileManager defaultManager]
                setAttributes:@{NSFileModificationDate: past}
                 ofItemAtPath:url.path error:nil];
            return past;
        }
        return date && [date compare:now] == NSOrderedDescending
            ? now : date;
    }
}

/// Parses one source's cache file without the network. Returns nil when the
/// file is missing or unusable, so the caller falls back to fetching.
- (LCSourceStatus *)cachedStatusForJSONSource:(NSURL *)url {
    // Capture the fetch UDID once: cache file, unlockedFetch
    // and its hash all describe that one UDID.
    NSString *fetchUDID = [self fetchUDIDForJSONSource:url];
    NSURL *cacheURL = [self cacheFileURLForJSONSource:url
                                         unlockedUDID:fetchUDID];
    if (!cacheURL) {
        return nil;
    }
    NSData *data = LCReadCacheDataCapped(cacheURL);
    if (!data.length) {
        return nil;
    }
    LCSourceStatus *status = [[LCSourceStatus alloc] init];
    NSURL *cachedBase =
        [self persistedRedirectBaseForCacheURL:cacheURL
                               configuredURL:url];
    if (![self appsFromCachedJSONSourceData:data url:url
                                    baseURL:cachedBase
                                     status:status].count) {
        // An empty cached payload ({} / {"apps":[]} / error
        // object, e.g. cached before zero apps counted as a
        // failure) must not pin an empty source for the TTL:
        // let the network retry, like the GitHub cache path.
        return nil;
    }
    status.usedCache = NO;
    // Disk-cache payload, however fresh: usedCache stays NO
    // for a plain cache read, so provenance needs its own
    // flag — seed-pending baselines must not seed from this.
    status.payloadSuccessfullyFetched = NO;
    // The cache file read above is the unlocked variant exactly
    // when a fetch would carry the UDID (authorized + UDID
    // known), so only then is the payload post-unlock, keyed
    // to the captured UDID.
    status.unlockedFetch = fetchUDID.length > 0;
    status.unlockedUDIDHash = fetchUDID.length
        ? LCSHA256Hex(fetchUDID) : nil;
    // No mtime means the success time is unknown, not "now": leave
    // both nil (stored health below may still supply a real time)
    // so the row shows "never" instead of a fabricated fresh success.
    status.lastRefresh = [self modificationDateOfFileAtURL:cacheURL];
    status.lastSuccessAt = status.lastRefresh;
    [self applyStoredHealthToStatus:status];
    return status;
}

- (LCSourceStatus *)cachedStatusForGitHubRepo:(LCGitHubRepo *)repo
                                    installed:(NSArray<LCInstalledApp *> *)installed {
    NSURL *cacheURL = [self cacheFileURLForGitHubRepo:repo];
    if (!cacheURL) {
        return nil;
    }
    NSData *data = LCReadCacheDataCapped(cacheURL);
    if (!data.length) {
        return nil;
    }
    NSArray *releases = LCSafeArray(LCParseJSONDataBounded(data, nil, nil));
    if (!releases) {
        return nil;
    }
    LCSourceStatus *status = [[LCSourceStatus alloc] init];
    [self prepareStatus:status forGitHubRepo:repo];
    // The cache mtime is this payload's fetch start for
    // marker stamping: applying an old cache must not
    // overwrite a marker a newer fetch recorded.
    NSDate *cacheDate =
        [self modificationDateOfFileAtURL:cacheURL];
    if ([self applyGitHubReleases:releases repo:repo
                        installed:installed status:status
                         deadline:nil
                       fetchStart:cacheDate ?: [NSDate distantPast]].count == 0) {
        // The cached payload has no installable .ipa; let the network retry
        // instead of pinning an empty source for the whole TTL window.
        return nil;
    }
    status.usedCache = NO;
    status.payloadSuccessfullyFetched = NO;
    // No mtime means the success time is unknown, not "now": leave
    // both nil (stored health below may still supply a real time)
    // so the row shows "never" instead of a fabricated fresh success.
    status.lastRefresh = cacheDate;
    status.lastSuccessAt = status.lastRefresh;
    [self applyStoredHealthToStatus:status];
    return status;
}

- (BOOL)cacheIsFresh:(NSURL *)cacheURL {
    NSDate *date = [self modificationDateOfFileAtURL:cacheURL];
    // Age clamps at 0 (future mtime counts as now, above), so
    // TTL 0 is never fresh however the clock is skewed.
    NSTimeInterval age = date
        ? MAX(0, [[NSDate date] timeIntervalSinceDate:date]) : 0;
    return date && age < LCUpdaterSourceCacheTTL();
}

/// Write a fetched payload to its disk cache, with the
/// fetch-start rule: the write lands only when the cache
/// on disk predates this fetch's start (mtime <
/// fetchStart), deadline or not — a cache written at or
/// after this fetch started belongs to a newer fetch, and
/// a slow single-source/unlock load finishing inside its
/// own deadline must not overwrite it with older-start
/// data. A success that lands after its deadline may
/// still write under the same rule — tail sources
/// otherwise starve forever (75 s deadline + bounded
/// dispatch: the same sources start last every build,
/// finish late, and their success was dropped, so the
/// next build repeated the cycle with an ever-older
/// cache) — but only over a cache file that still exists:
/// a missing file (source removed / cache cleared while
/// the fetch ran) is never resurrected by the zombie.
/// Check and write hold _persistLock, as does cache
/// deletion (removeCacheAndRedirectBaseAtURL:), so
/// delete-vs-zombie is serialized either way. Every
/// loader cache write goes through here, so a fetch
/// racing a newer fetch's write either sees its mtime
/// and stands down or writes first and is overwritten by
/// it. Health/marker side effects stay deadline- and
/// stamp-gated elsewhere: the cache mtime alone carries
/// the freshness the next build reads.
- (BOOL)writeSourceCacheData:(NSData *)data
                       toURL:(NSURL *)cacheURL
                    deadline:(NSDate * _Nullable)deadline
                  fetchStart:(NSDate * _Nullable)fetchStart
                redirectBase:(NSURL * _Nullable)redirectBase
                   forStatus:(LCSourceStatus *)status {
    if (!data.length || !cacheURL) {
        return NO;
    }
    @synchronized (_persistLock) {
        // Deleted-source resurrection guard, atomic with
        // the write (see recordHealthForStatus:): the
        // missing-file zombie rule below only covered
        // post-deadline writes; an in-deadline fetch
        // landing after deletion rewrote the cache (and
        // its redirect sidecar) removal had just cleared.
        if (![self sourceStillConfiguredForStatus:status] ||
            [self deletionTombstoneBlocksStatus:status
                                     fetchStart:fetchStart]) {
            return NO;
        }
        BOOL deadlinePassed = deadline &&
            deadline.timeIntervalSinceNow <= 0;
        NSDate *mtime =
            [self modificationDateOfFileAtURL:cacheURL];
        if (!LCUpdaterCacheWriteAllowed(mtime,
                fetchStart ?: deadline, deadlinePassed)) {
            return NO;
        }
        if (![data writeToURL:cacheURL atomically:YES]) {
            return NO;
        }
        if (fetchStart) {
            // Persist the fetch START as the cache mtime, the
            // stamp every later guard compares against: a
            // completion-time mtime blocked a newer-start
            // fetch finishing after an older-start one, and
            // cached-marker applies advanced from it. Age/TTL
            // reads stay conservative (start <= completion).
            [[NSFileManager defaultManager]
                setAttributes:@{NSFileModificationDate: fetchStart}
                 ofItemAtPath:cacheURL.path
                        error:nil];
        }
        // Always persist (nil removes): a nil base must
        // not leave the previous fetch's sidecar paired
        // with this payload.
        [self persistRedirectBase:redirectBase
                    forCacheURL:cacheURL
                          stamp:fetchStart ?:
                              [self modificationDateOfFileAtURL:
                                  cacheURL]];
        return YES;
    }
}

/// Cache write + validator store as one locked step.
/// Separately locked, two concurrent fetches of the same
/// source could interleave A-cache, B-cache, B-validator,
/// A-validator, leaving A's stale validator paired with
/// B's cache bytes — a later 304 would then certify the
/// wrong payload. The validator is stored only when the
/// write landed and the response is the 200 that produced
/// these exact bytes (validatorURL nil skips storing,
/// e.g. after a ysign refetch replaced the bytes).
- (BOOL)writeSourceCacheData:(NSData *)data
                       toURL:(NSURL *)cacheURL
                    deadline:(NSDate * _Nullable)deadline
                  fetchStart:(NSDate * _Nullable)fetchStart
                redirectBase:(NSURL * _Nullable)redirectBase
                   forStatus:(LCSourceStatus *)status
           validatorResponse:(NSHTTPURLResponse * _Nullable)response
                validatorURL:(NSURL * _Nullable)validatorURL {
    @synchronized (_persistLock) {
        BOOL written = [self writeSourceCacheData:data
                                            toURL:cacheURL
                                         deadline:deadline
                                       fetchStart:fetchStart
                                     redirectBase:redirectBase
                                        forStatus:status];
        if (written && response.statusCode == 200 &&
            validatorURL) {
            [self storeValidatorsFromResponse:response
                                       forURL:validatorURL];
        }
        return written;
    }
}

/// Builds a snapshot purely from the caches already on disk — no network.
/// Used for the first paint after a relaunch and when the persisted
/// snapshot is gone. Returns nil when nothing usable is cached yet.
- (LCUpdaterSnapshot *)snapshotFromDiskCaches {
    NSUInteger generation = [self stateGeneration];
    NSArray<LCInstalledApp *> *installed = [self scanInstalledApps];
    NSMutableArray<LCSourceStatus *> *jsonStatuses = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *gitHubStatuses = [NSMutableArray array];
    NSMutableArray<LCSourceApp *> *library = [NSMutableArray array];
    NSDate *latest = nil;
    for (NSURL *url in [self jsonSourceURLs]) {
        if (![self isJSONSourceEnabled:url]) {
            [jsonStatuses addObject:[self disabledStatusForJSONURL:url]];
            continue;
        }
        LCSourceStatus *status = [self cachedStatusForJSONSource:url];
        if (!status || ![self cachedStatus:status
                      usableForJSONSource:url]) {
            continue;
        }
        [jsonStatuses addObject:status];
        [library addObjectsFromArray:status.apps];
        if (!latest || [status.lastRefresh compare:latest] == NSOrderedDescending) {
            latest = status.lastRefresh;
        }
    }
    for (LCGitHubRepo *repo in [self gitHubRepos]) {
        if (![self isGitHubSourceEnabled:repo.fullName]) {
            [gitHubStatuses addObject:[self disabledStatusForGitHubRepo:repo]];
            continue;
        }
        LCSourceStatus *status = [self cachedStatusForGitHubRepo:repo installed:installed];
        if (!status) {
            continue;
        }
        [gitHubStatuses addObject:status];
        [library addObjectsFromArray:status.apps];
        if (!latest || [status.lastRefresh compare:latest] == NSOrderedDescending) {
            latest = status.lastRefresh;
        }
    }
    if (jsonStatuses.count == 0 && gitHubStatuses.count == 0) {
        return nil;
    }
    [jsonStatuses sortUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    [gitHubStatuses sortUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    [library sortUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    LCUpdaterSnapshot *snapshot = [[LCUpdaterSnapshot alloc] init];
    snapshot.installedApps = installed;
    snapshot.library = library;
    snapshot.jsonStatuses = jsonStatuses;
    snapshot.gitHubStatuses = gitHubStatuses;
    // Cache mtimes only: no cache time known means nil
    // ("not refreshed yet"), never a fabricated now that
    // would read as fresh for a whole TTL.
    snapshot.refreshedAt = latest;
    snapshot.stateGeneration = generation;
    [self fillMatchesForSnapshot:snapshot installed:installed library:library];
    // Seal off-main (disk-cache build queue) before publish.
    LCUpdaterSealSnapshotDisplaySignature(snapshot);
    return snapshot;
}

/// Installs the disk-cache snapshot if nothing has been loaded yet. Runs off
/// the main thread; a network refresh that lands first wins.
///
/// The publish decision runs on _refreshStateQueue, serialized
/// with refreshWithMode/runBuildMode: publishing while a build
/// is running moved _publishSequence under it, so canPublish
/// failed and the whole (possibly 75 s) build was discarded
/// and rebuilt. While a refresh runs, the disk snapshot is
/// only handed to the completion for cache-first paint, never
/// published. A snapshot classified before a state change
/// (toggle/add/remove during the disk scan) is neither
/// published nor painted; the completion then gets the
/// published snapshot only (nil when none — callers handle it).
- (void)loadCachedSnapshotWithCompletion:(void (^)(LCUpdaterSnapshot * _Nullable snapshot))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        LCUpdaterSnapshot *snapshot = [self snapshotFromDiskCaches];
        dispatch_async(self->_refreshStateQueue, ^{
            BOOL generationCurrent = snapshot &&
                snapshot.stateGeneration == [self stateGeneration];
            LCUpdaterSnapshot *result = nil;
            @synchronized (self->_persistLock) {
                if (generationCurrent && !self->_refreshing &&
                    !self->_hasPendingMode && !self.latestSnapshot) {
                    [self publishSnapshot:snapshot];
                }
                result = self.latestSnapshot ?:
                    (generationCurrent ? snapshot : nil);
            }
            if (completion) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(result);
                });
            }
        });
    });
}

#pragma mark - Networking

- (NSData *)sendRequest:(NSURLRequest *)request returningResponse:(NSHTTPURLResponse **)outResponse error:(NSError **)outError {
    __block NSData *data = nil;
    __block NSURLResponse *response = nil;
    __block NSError *error = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request];
    [_redirector trackTask:task completion:^(NSData *d, NSURLResponse *r, NSError *e) {
        data = d;
        response = r;
        error = e;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kRequestTimeout + 10) * NSEC_PER_SEC))) != 0) {
        // Timed out: cancel and wait for the completion handler
        // before reading the __block results. Returning here would
        // race the handler's writes (and leave the request running
        // against the rate limit); a cancelled task always calls
        // its handler.
        [task cancel];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    }
    if (outResponse && [response isKindOfClass:[NSHTTPURLResponse class]]) {
        *outResponse = (NSHTTPURLResponse *)response;
    } else if (outResponse) {
        *outResponse = nil;
    }
    if (error && outError) {
        *outError = error;
    }
    return data;
}

- (NSData *)fetchURL:(NSURL *)url headers:(NSDictionary<NSString *, NSString *> *)headers response:(NSHTTPURLResponse **)response error:(NSError **)error {
    return [self fetchURL:url headers:headers
              cachePolicy:NSURLRequestUseProtocolCachePolicy
                 response:response error:error];
}

- (NSData *)fetchURL:(NSURL *)url headers:(NSDictionary<NSString *, NSString *> *)headers cachePolicy:(NSURLRequestCachePolicy)cachePolicy response:(NSHTTPURLResponse **)response error:(NSError **)error {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.cachePolicy = cachePolicy;
    request.timeoutInterval = kRequestTimeout;
    [request setValue:kUserAgent forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    // Token rule, enforced at the choke point: Authorization only
    // ever goes to https://api.github.com, whatever a caller built.
    // (Redirects are guarded by LCUpdaterServiceRedirector.)
    BOOL gitHubAPI = [url.scheme.lowercaseString isEqualToString:@"https"] &&
                     [url.host.lowercaseString isEqualToString:@"api.github.com"] &&
                     (!url.port || url.port.integerValue == 443);
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, __unused BOOL *stop) {
        if (!gitHubAPI &&
            [key caseInsensitiveCompare:@"Authorization"] == NSOrderedSame) {
            return;
        }
        if (LCSafeString(key).length && LCSafeString(value).length) {
            [request setValue:value forHTTPHeaderField:key];
        }
    }];
    return [self sendRequest:request returningResponse:response error:error];
}

/// JSON-source fetch with one compatibility retry: an appstore_v2
/// rejection means the server did not recognize this client, so the
/// same URL is fetched again with the esign/LCSign UA those servers
/// accept. The retry bypasses the local cache
/// (ReloadIgnoringLocalCacheData): the rejection response is
/// cacheable and URLCache does not vary on User-Agent, so a plain
/// retry could be served the cached rejection without ever reaching
/// the server under the compatible UA. The retry response replaces
/// the rejection wholesale (status and error included); if it also
/// rejects, decode reports the rejection as before.
- (NSData *)fetchJSONSourceURL:(NSURL *)url response:(NSHTTPURLResponse **)response error:(NSError **)error {
    return [self fetchJSONSourceURL:url
                        cachePolicy:NSURLRequestUseProtocolCachePolicy
                           response:response error:error];
}
- (NSData *)fetchJSONSourceURL:(NSURL *)url
                   cachePolicy:(NSURLRequestCachePolicy)cachePolicy
                      response:(NSHTTPURLResponse **)response
                         error:(NSError **)error {
    return [self fetchJSONSourceURL:url cachePolicy:cachePolicy
                           deadline:nil response:response error:error];
}
- (NSData *)fetchJSONSourceURL:(NSURL *)url
                   cachePolicy:(NSURLRequestCachePolicy)cachePolicy
                      deadline:(NSDate * _Nullable)deadline
                      response:(NSHTTPURLResponse **)response
                         error:(NSError **)error {
    return [self fetchJSONSourceURL:url cachePolicy:cachePolicy
                           deadline:deadline extraHeaders:nil
                           response:response error:error];
}
- (NSData *)fetchJSONSourceURL:(NSURL *)url
                   cachePolicy:(NSURLRequestCachePolicy)cachePolicy
                      deadline:(NSDate * _Nullable)deadline
                  extraHeaders:(NSDictionary *)extraHeaders
                      response:(NSHTTPURLResponse **)response
                         error:(NSError **)error {
    NSData *data = [self fetchURL:url headers:extraHeaders
                      cachePolicy:cachePolicy
                         response:response error:error];
    if (!LCUpdaterSourceDataIsAppstoreV2Rejection(data)) {
        return data;
    }
    if (deadline && deadline.timeIntervalSinceNow <= 0) {
        // Build already timed out: the compatibility retry is
        // another full request holding a fetch slot ahead of
        // the next build. Report the timeout, not the
        // rejection, so the status reads as degraded-timeout.
        if (response) *response = nil;
        if (error) {
            *error = [self errorWithCode:3
                             messageKey:@"Source refresh timed out"
                              arguments:nil];
        }
        return nil;
    }
    LCLogWarn(@"JSON source rejected this client; retrying with compatible UA: %@",
                 LCUpdaterDiagnosticSourceOrigin(url));
    NSHTTPURLResponse *retryResponse = nil;
    NSError *retryError = nil;
    NSData *retryData = [self fetchURL:url
                               headers:@{@"User-Agent": kEncryptedSourceUserAgent}
                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                              response:&retryResponse
                                 error:&retryError];
    if (response) *response = retryResponse;
    if (error) *error = retryError;
    return retryData;
}

#pragma mark - JSON source parsing

- (NSArray<LCSourceVersion *> *)versionsFromAppResponse:(NSDictionary *)response baseURL:(NSURL *)baseURL sourceName:(NSString *)sourceName sourceURL:(NSURL *)sourceURL declaredBundleIdentifier:(NSString *)declaredBundleIdentifier {
    NSMutableArray<LCSourceVersion *> *versions = [NSMutableArray array];
    NSArray *raw = LCSafeArray(response[@"versions"]);
    NSUInteger rawSeen = 0;
    for (id item in raw ?: @[]) {
        // Hostile-source cap on ACCEPTED versions: counting
        // raw entries let 200 junk entries hide every real
        // version behind them. A generous raw bound still
        // caps the junk scan itself.
        if (versions.count >= 200 || ++rawSeen > 5000) { break; }
        NSDictionary *dict = LCSafeDictionary(item);
        if (!dict) {
            continue;
        }
        // `version` is the bundle version an installed app reports;
        // `absoluteVersion` is display identity only (a tweak version
        // like Emnity 2.2.6 on Discord 177.1, or version.build like
        // Paperback 0.8.11.2). Putting absoluteVersion in entry.version
        // breaks installed comparison both ways: 177.1 installed vs
        // 2.2.6 latest never updates, 0.8.11 (2) installed vs 0.8.11.2
        // latest updates forever. It only stands in when the source
        // omits `version` entirely.
        NSString *absoluteVersion = [LCSafeString(dict[@"absoluteVersion"])
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *version = [LCSafeString(dict[@"version"])
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (version.length == 0) {
            version = absoluteVersion;
        }
        if (version.length == 0) {
            continue;
        }
        LCUpdaterDownloadURLPolicyResult *downloadPolicy =
            LCUpdaterEvaluateRawArchiveDownloadURL(dict[@"downloadURL"], baseURL, NO);
        NSURL *download = downloadPolicy.resolvedURL;
        LCSourceVersion *entry = [[LCSourceVersion alloc] init];
        entry.version = LCUpdaterTruncatedString(version, 128);
        entry.absoluteVersion = absoluteVersion.length
            ? LCUpdaterTruncatedString(absoluteVersion, 128) : nil;
        entry.buildVersion = LCUpdaterTruncatedString(
            LCSafeString(dict[@"buildVersion"]), 64);
        entry.releaseDate = LCSafeDate(dict[@"date"]);
        entry.localizedDescription = LCUpdaterTruncatedString(
            LCSafeString(dict[@"localizedDescription"]), 65536);
        entry.downloadURL = download;
        entry.downloadRejected = downloadPolicy.decision != LCUpdaterDownloadURLDecisionMissing &&
                                 !downloadPolicy.allowed;
        entry.size = LCUpdaterDeclaredSizeFromDictionary(dict);
        entry.displaySize =
            LCUpdaterDisplayDeclaredSizeFromDictionary(dict);
        entry.sourceName = sourceName;
        entry.sourceKey = LCUpdaterCanonicalArchiveURLString(sourceURL) ?: @"";
        entry.sourceURL = sourceURL;
        entry.isGitHub = NO;
        entry.declaredBundleIdentifier =
            declaredBundleIdentifier.length
                ? declaredBundleIdentifier : nil;
        [versions addObject:entry];
    }
    if (versions.count == 0) {
        // Legacy app-level shape mirrors the versions[] fields,
        // absoluteVersion/buildVersion included (SideStore Community).
        NSString *absoluteVersion = [LCSafeString(response[@"absoluteVersion"])
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *version = [LCSafeString(response[@"version"])
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (version.length == 0) {
            version = absoluteVersion;
        }
        if (version.length) {
            LCUpdaterDownloadURLPolicyResult *downloadPolicy =
                LCUpdaterEvaluateRawArchiveDownloadURL(response[@"downloadURL"], baseURL, NO);
            NSURL *download = downloadPolicy.resolvedURL;
            LCSourceVersion *entry = [[LCSourceVersion alloc] init];
            entry.version = LCUpdaterTruncatedString(version, 128);
            entry.absoluteVersion = absoluteVersion.length
                ? LCUpdaterTruncatedString(absoluteVersion, 128) : nil;
            entry.buildVersion = LCUpdaterTruncatedString(
                LCSafeString(response[@"buildVersion"]), 64);
            entry.releaseDate = LCSafeDate(response[@"versionDate"]);
            NSString *desc = LCSafeString(response[@"versionDescription"]);
            if (desc.length == 0) {
                desc = LCSafeString(response[@"localizedDescription"]);
            }
            entry.localizedDescription =
                LCUpdaterTruncatedString(desc, 65536);
            entry.size = LCUpdaterDeclaredSizeFromDictionary(response);
            entry.displaySize =
                LCUpdaterDisplayDeclaredSizeFromDictionary(response);
            entry.downloadURL = download;
            entry.downloadRejected = downloadPolicy.decision != LCUpdaterDownloadURLDecisionMissing &&
                                     !downloadPolicy.allowed;
            entry.sourceName = sourceName;
            entry.sourceKey = LCUpdaterCanonicalArchiveURLString(sourceURL) ?: @"";
            entry.sourceURL = sourceURL;
            entry.isGitHub = NO;
            entry.declaredBundleIdentifier =
                declaredBundleIdentifier.length
                    ? declaredBundleIdentifier : nil;
            [versions addObject:entry];
        }
    }
    [versions sortUsingComparator:^NSComparisonResult(LCSourceVersion *a, LCSourceVersion *b) {
        return LCCompareSourceVersionsDescending(a, b);
    }];
    // Some sources declare the size only at app level (size /
    // fileSize / downloadSize beside `versions`). It may describe
    // a different variant than the sorted latest version, so it
    // is display-only and fills in the latest version's label
    // only — never older rows, and never the expected size the
    // download is verified against.
    LCSourceVersion *latest =
        LCUpdaterLatestSourceVersion(versions);
    if (latest && !latest.size && !latest.displaySize) {
        latest.displaySize =
            LCUpdaterDisplayDeclaredSizeFromDictionary(response);
    }
    return versions;
}

/// baseURL resolves relative icon/download URLs (after a ysign refetch
/// that is the unsigned URL that actually served the bytes);
/// identityURL is the configured source URL and is what app/version
/// sourceURL + sourceKey must carry, so a signed source keeps one
/// identity whether it was fetched directly, refetched, or cached.
/// partial (out, nullable): YES when the deadline cut conversion
/// short — the returned list is then a prefix, not the source,
/// and the caller must treat it as a timeout, never publish it
/// as a complete result. Cap truncation (accepted/raw bounds)
/// is a design bound and does not set partial.
- (NSArray<LCSourceApp *> *)appsFromSourceJSON:(NSDictionary *)json baseURL:(NSURL *)baseURL identityURL:(NSURL *)identityURL status:(LCSourceStatus *)status deadline:(NSDate * _Nullable)deadline partial:(BOOL * _Nullable)partial {
    if (partial) { *partial = NO; }
    NSString *name = LCUpdaterTruncatedString(
        LCSafeString(json[@"name"]), 512);
    if (name.length == 0) {
        name = baseURL.host.length ? baseURL.host : LCLocalized(@"Unnamed Source");
    }
    status.name = name;
    // Source-level icon for the Manage row tile (AltStore
    // top-level iconURL; some sources spell it sourceIcon).
    status.iconURL = LCSafeURL(json[@"iconURL"], baseURL)
        ?: LCSafeURL(json[@"sourceIcon"], baseURL)
        ?: LCSafeURL(json[@"sourceicon"], baseURL);
    // A relative unlockURL/payURL resolves against the https
    // variant of the source URL: resolved against an
    // http-configured source it would inherit http and the
    // unlock flow would refuse its own address. An absolute
    // http unlockURL stays http (and refused) — only the
    // relative form, which names no scheme of its own, takes
    // the upgraded base.
    NSURL *unlockBaseURL =
        LCUpdaterUnlockHTTPSVariantURL(baseURL) ?: baseURL;
    NSURL *unlockURL = LCSafeURL(json[@"unlockURL"], unlockBaseURL);
    NSURL *payURL = LCSafeURL(json[@"payURL"], unlockBaseURL)
        ?: LCSafeURL(json[@"buyUrl"], unlockBaseURL);
    status.unlockURL = unlockURL;
    status.payURL = payURL;
    NSMutableArray<LCSourceApp *> *apps = [NSMutableArray array];
    NSArray *rawApps = LCSafeArray(json[@"apps"]);
    NSUInteger rawSeen = 0;
    for (id item in rawApps ?: @[]) {
        // Hostile-source cap on ACCEPTED apps, as with
        // versions: raw counting let junk entries hide
        // every real app behind them. Raw scan and the
        // conversion itself are bounded too: past the raw
        // bound or the build deadline, stop instead of
        // holding the fetch slot converting junk.
        if (apps.count >= 20000 || ++rawSeen > 100000) { break; }
        if ((rawSeen & 1023) == 0 && deadline &&
            deadline.timeIntervalSinceNow <= 0) {
            if (partial) { *partial = YES; }
            break;
        }
        NSDictionary *dict = LCSafeDictionary(item);
        if (!dict) {
            continue;
        }
        NSString *appName = LCSafeString(dict[@"name"]);
        NSString *bundle = LCSafeString(dict[@"bundleIdentifier"]);
        if (appName.length == 0) {
            continue;
        }
        NSArray<LCSourceVersion *> *versions = [self versionsFromAppResponse:dict baseURL:baseURL sourceName:name sourceURL:identityURL declaredBundleIdentifier:bundle];
        if (versions.count == 0) {
            continue;
        }
        LCSourceApp *app = [[LCSourceApp alloc] init];
        app.name = LCUpdaterTruncatedString(appName, 512);
        app.bundleIdentifier = LCUpdaterTruncatedString(
            bundle, 256) ?: @"";
        app.developerName = LCUpdaterTruncatedString(
            LCSafeString(dict[@"developerName"]), 256);
        app.subtitle = LCUpdaterTruncatedString(
            LCSafeString(dict[@"subtitle"]), 512);
        app.appDescription = LCUpdaterTruncatedString(
            LCSafeString(dict[@"localizedDescription"]), 65536);
        app.iconURL = LCSafeURL(dict[@"iconURL"], baseURL) ?: LCSafeURL(dict[@"sourceicon"], baseURL) ?: LCSafeURL(dict[@"sourceIcon"], baseURL);
        app.versions = versions;
        app.latestVersion =
            LCUpdaterLatestSourceVersion(versions);
        app.sourceName = name;
        app.sourceURL = identityURL;
        app.isGitHub = NO;
        app.locked = LCUpdaterSourceAppIsLocked(dict);
        app.unlockURL = unlockURL;
        // Per-app payURL resolves against the https variant
        // like the top-level one: against an http baseURL a
        // relative payURL inherited http and shadowed the
        // top-level https payURL, so Buy was refused.
        app.payURL = LCSafeURL(dict[@"payURL"], unlockBaseURL)
            ?: payURL;
        [apps addObject:app];
    }
    status.appCount = apps.count;
    status.apps = apps;
    return apps;
}

/// Deadline-free convenience (cache-only reads): conversion
/// runs to the caps, so the result is never deadline-partial.
- (NSArray<LCSourceApp *> *)appsFromSourceJSON:(NSDictionary *)json baseURL:(NSURL *)baseURL identityURL:(NSURL *)identityURL status:(LCSourceStatus *)status deadline:(NSDate * _Nullable)deadline {
    return [self appsFromSourceJSON:json baseURL:baseURL
                        identityURL:identityURL status:status
                           deadline:deadline partial:NULL];
}

/// Decodes cached source bytes for use as a fallback. Returns the
/// plaintext/decrypted bytes, or nil when the cache is not usable:
/// a decode error, or a ysign wrapper (a cached wrapper cannot be
/// re-fetched from cache and must never be parsed as an empty source).
- (NSData *)decodedCachedSourceData:(NSData *)cached url:(NSURL *)url {
    if (!cached.length) {
        return nil;
    }
    NSData *decoded = nil;
    LCUpdaterSourceDecodeResult result =
        LCUpdaterDecodeSourceData(cached, url, LCUpdaterBundledKeystream(),
                                  &decoded, nil, nil, nil);
    if (result != LCUpdaterSourceDecodePlaintext &&
        result != LCUpdaterSourceDecodeDecrypted) {
        return nil;
    }
    return decoded.length ? decoded : cached;
}

/// forcedUDID: UDID-only unlock recovery check. The fetch carries
/// ?udid= (https variant) without a stored authorization, and
/// neither reads nor writes either disk cache — a still-locked
/// payload must not poison the unlocked cache, and a cached
/// payload must not fake a recovery verdict.
/// deadline/fetchStart: this fetch's deadline and start
/// (full-build job, single-source and unlock loads alike,
/// all slot-bound); fetchStart drives the cache-write and
/// health stamp rules (see writeSourceCacheData:).
/// Checked before the initial fetch and before every ysign
/// refetch: a load that keeps fetching after its build timed
/// out holds a shared fetch slot for up to ~8 more requests
/// (initial + UA retry, then refetch + retry per wrapper
/// attempt), starving the next build into timeout fallback.
/// Every health record below is deadline-gated: a zombie
/// failure stamp must not overwrite a newer build's health.
#pragma mark - Conditional requests (ETag / Last-Modified)

/// Validators keyed by SHA-256 of the fetch URL (URLs may
/// carry UDID/token query values — never persisted raw).
- (NSString *)validatorKeyForURL:(NSURL *)url {
    return url.absoluteString.length
        ? LCSHA256Hex(url.absoluteString) : nil;
}
- (NSDictionary<NSString *, NSString *> *)conditionalHeadersForURL:(NSURL *)url {
    NSString *key = [self validatorKeyForURL:url];
    if (!key) { return nil; }
    NSDictionary *all = [[self defaults]
        dictionaryForKey:@"LCAppUpdaterSourceValidators"];
    NSDictionary *entry = [all[key] isKindOfClass:[NSDictionary class]]
        ? all[key] : nil;
    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    // Same caps as the store side: a legacy/synced entry
    // written before the caps (or crafted) must not put an
    // unbounded or control-character value into a request
    // header.
    NSString *etag = LCSafeString(entry[@"etag"]);
    if (etag.length && etag.length <= 512 &&
        [etag rangeOfCharacterFromSet:
            [NSCharacterSet controlCharacterSet]].location ==
            NSNotFound) {
        headers[@"If-None-Match"] = etag;
    }
    NSString *modified = LCSafeString(entry[@"lastModified"]);
    if (modified.length && modified.length <= 128 &&
        [modified rangeOfCharacterFromSet:
            [NSCharacterSet controlCharacterSet]].location ==
            NSNotFound) {
        headers[@"If-Modified-Since"] = modified;
    }
    return headers.count ? headers : nil;
}
- (void)storeValidatorsFromResponse:(NSHTTPURLResponse *)response
                             forURL:(NSURL *)url {
    if (!response || response.statusCode != 200) { return; }
    NSString *key = [self validatorKeyForURL:url];
    if (!key) { return; }
    // Header field names are case-insensitive and servers
    // (HTTP/2 especially) may send any casing; matching
    // only "ETag"/"Etag" silently lost the validator.
    NSString *etag = nil;
    NSString *modified = nil;
    for (NSString *field in response.allHeaderFields) {
        if (!etag &&
            [field caseInsensitiveCompare:@"ETag"] ==
                NSOrderedSame) {
            etag = LCSafeString(response.allHeaderFields[field]);
        } else if (!modified &&
                   [field caseInsensitiveCompare:@"Last-Modified"] ==
                       NSOrderedSame) {
            modified =
                LCSafeString(response.allHeaderFields[field]);
        }
    }
    if (etag.length > 512 ||
        [etag rangeOfCharacterFromSet:
            [NSCharacterSet controlCharacterSet]].location !=
            NSNotFound) {
        etag = nil;
    }
    if (modified.length > 128 ||
        [modified rangeOfCharacterFromSet:
            [NSCharacterSet controlCharacterSet]].location !=
            NSNotFound) {
        modified = nil;
    }
    @synchronized (_persistLock) {
        NSMutableDictionary *all = [[[self defaults]
            dictionaryForKey:@"LCAppUpdaterSourceValidators"]
            mutableCopy] ?: [NSMutableDictionary dictionary];
        if (etag.length || modified.length) {
            NSMutableDictionary *entry = [NSMutableDictionary dictionary];
            if (etag.length) { entry[@"etag"] = etag; }
            if (modified.length) { entry[@"lastModified"] = modified; }
            all[key] = entry;
            // Cap growth: validators for removed sources.
            // Single pass — the previous loop rebuilt
            // allKeys per eviction, O(n^2) under the lock
            // if a synced defaults dict arrived oversized.
            // The just-stored key is never the victim.
            if (all.count > 200) {
                NSUInteger excess = all.count - 200;
                for (NSString *candidate in [all.allKeys copy]) {
                    if (excess == 0) { break; }
                    if (![candidate isEqualToString:key]) {
                        [all removeObjectForKey:candidate];
                        excess--;
                    }
                }
            }
        } else {
            [all removeObjectForKey:key];
        }
        [[self defaults] setObject:all
                            forKey:@"LCAppUpdaterSourceValidators"];
    }
}

- (NSArray<LCSourceApp *> *)loadJSONSource:(NSURL *)url
                                   status:(LCSourceStatus *)status
                               forcedUDID:(NSString *)forcedUDID
                                 deadline:(NSDate * _Nullable)deadline
                               fetchStart:(NSDate * _Nullable)fetchStart {
    status.url = url;
    status.name = url.host.length ? url.host : LCLocalized(@"JSON Source");
    status.isGitHub = NO;
    status.apps = @[];
    status.payloadSuccessfullyFetched = NO;
    NSHTTPURLResponse *response = nil;
    NSError *error = nil;
    // Capture the fetch UDID once, before fetching: the fetch
    // URL, the cache file and the status hash all describe
    // that one UDID. Re-reading the current device UDID after
    // the fetch filed the old UDID's payload under the new
    // UDID's cache when the UDID changed mid-fetch.
    NSString *fetchUDID = forcedUDID.length
        ? forcedUDID : [self fetchUDIDForJSONSource:url];
    BOOL unlocked = fetchUDID.length > 0;
    // Source-payload fetches always bypass URLCache
    // (LCUpdaterSourcePayloadCachePolicy): provenance
    // (payloadSuccessfullyFetched) claims a network fetch,
    // and a URLCache-served response could be older than
    // the version current at follow/restore time, which
    // baseline seeding must never floor from. This also
    // covers the unlocked ?udid= fetch (the pre-unlock
    // response must not pose as the post-unlock result) and
    // the ysign refetch below, which reuses this policy.
    NSURLRequestCachePolicy cachePolicy =
        LCUpdaterSourcePayloadCachePolicy();
    NSURL *fetchURL = [self fetchURLForJSONSource:url
                                             udid:fetchUDID];
    NSURL *earlyCacheURL = forcedUDID.length
        ? nil : [self cacheFileURLForJSONSource:url
                                   unlockedUDID:fetchUDID];
    NSDictionary *condHeaders =
        (earlyCacheURL &&
         [[NSFileManager defaultManager]
             fileExistsAtPath:earlyCacheURL.path])
            ? [self conditionalHeadersForURL:fetchURL] : nil;
    NSData *data = nil;
    if (deadline && deadline.timeIntervalSinceNow <= 0) {
        error = [self errorWithCode:3
                        messageKey:@"Source refresh timed out"
                         arguments:nil];
    } else {
        data = [self fetchJSONSourceURL:fetchURL
                            cachePolicy:cachePolicy
                               deadline:deadline
                           extraHeaders:condHeaders
                               response:&response error:&error];
    }
    BOOL fromCache = NO;
    // Cache variant from the captured fetch UDID, never from
    // authorization alone or a post-fetch UDID re-read.
    NSURL *cacheURL = forcedUDID.length
        ? nil : [self cacheFileURLForJSONSource:url
                                   unlockedUDID:fetchUDID];
    BOOL validated304 = NO;
    if (response && response.statusCode == 304) {
        NSData *cached = cacheURL ? LCReadCacheDataCapped(cacheURL) : nil;
        if (cached.length) {
            data = cached;
            validated304 = YES;
            error = nil;
        } else {
            error = [self errorWithCode:304
                             messageKey:@"HTTP %ld"
                              arguments:@[@304]];
            data = nil;
        }
    }
    // Validators are stored only after the payload parses
    // AND its cache write lands (below): storing on 200
    // pointed the validator at a bad payload while the
    // cache kept the old one, and the next 304 then
    // certified the stale cache as validated success.
    if (response && response.statusCode >= 400) {
        error = [self errorWithCode:response.statusCode
                         messageKey:@"HTTP %ld"
                          arguments:@[@(response.statusCode)]];
        data = nil;
    }
    if (!data.length || error) {
        NSData *cached = cacheURL ? LCReadCacheDataCapped(cacheURL) : nil;
        if (cached.length) {
            data = cached;
            fromCache = YES;
        } else {
            [self setErrorForStatus:status error:error
                         messageKey:@"Unable to download the source."];
            LCLogError(@"JSON source failed: %@", LCUpdaterDiagnosticSourceOrigin(url));
            [self recordHealthForStatus:status success:NO date:[NSDate date]
                         unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
            return @[];
        }
    }
    // Encrypted / wrapped sources: decode (or ysign refetch) before parse.
    // currentURL tracks refetches so a second wrapper is stripped
    // against the URL that actually produced the bytes, and relative
    // download URLs resolve against it. rawDataForCache keeps the
    // pre-decode bytes: decrypted plaintext is never written to cache.
    // baseURL is separate from currentURL (decode keeps
    // the configured/refetch URL, query included, for
    // ysign stripping). The initial base is the final
    // response URL after
    // redirects (credential-stripped): a moved source's
    // relative paths live under the new location, not the
    // configured one. Cache-served bytes use the base
    // persisted beside the cache instead. Identity stays
    // the configured URL either way.
    NSURL *currentURL = url;
    NSURL *baseURL = fromCache
        ? [self persistedRedirectBaseForCacheURL:cacheURL
                                  configuredURL:url]
        : LCUpdaterSourceRedirectBaseURL(response.URL, url);
    if (!baseURL) {
        baseURL = url;
    }
    NSData *rawDataForCache = nil;
    // Structured, so the message (and a "Using cache. %@" detail
    // built from it) re-renders after a language switch.
    NSError *decodeFailure = nil;
    BOOL decodedOK = NO;
    // YES once a ysign refetch replaced the fetched bytes:
    // the initial response's validator then describes the
    // wrapper, not the cached refetch payload, and must
    // not be stored against it.
    BOOL refetched = NO;
    for (int attempt = 0; attempt < 3 && data.length; attempt++) {
        NSData *decoded = nil; NSURL *refetch = nil; NSString *decodeError = nil;
        NSArray *decodeErrorArguments = nil;
        LCUpdaterSourceDecodeResult result = LCUpdaterDecodeSourceData(data, currentURL, LCUpdaterBundledKeystream(), &decoded, &refetch, &decodeError, &decodeErrorArguments);
        if (result == LCUpdaterSourceDecodeYSignRefetch) {
            if (fromCache || !refetch) {
                // A cached wrapper is not usable: there is nothing to
                // re-fetch from cache, and parsing it would report an
                // empty source as a success. When the cache was reached
                // because the network fetch failed, that failure is the
                // real cause — report it, not the wrapper.
                decodeFailure = (fromCache && error)
                    ? error
                    : [self errorWithCode:3
                               messageKey:@"This wrapped source could not be re-fetched without its signature."
                                arguments:nil];
                break;
            }
            // The refetch URL is derived from the configured
            // URL, so it lost both the https upgrade and the
            // ?udid= the initial unlocked fetch carried.
            // Rebuild it as an unlock fetch (https variant +
            // ?udid=): refetching an http-configured source
            // over http without the UDID returned the locked
            // payload, which then poisoned the unlocked cache.
            // When no safe unlock fetch exists, fail instead of
            // fetching locked bytes into the unlocked cache.
            // Identity stays the configured URL either way.
            NSURL *refetchURL = refetch;
            if (unlocked) {
                refetchURL = LCUpdaterUnlockFetchURL(
                    refetch, fetchUDID);
                if (!refetchURL) {
                    decodeFailure = [self errorWithCode:3
                        messageKey:@"This wrapped source could not be re-fetched without its signature."
                         arguments:nil];
                    break;
                }
            } else {
                // The refetch derives from the configured URL:
                // an embedded ?udid=/?code= in it must not go
                // over http in cleartext either.
                refetchURL =
                    LCUpdaterSafeFetchURLForConfiguredSourceURL(
                        refetch);
            }
            if (deadline && deadline.timeIntervalSinceNow <= 0) {
                decodeFailure = [self errorWithCode:3
                    messageKey:@"Source refresh timed out"
                     arguments:nil];
                break;
            }
            NSHTTPURLResponse *reResponse = nil; NSError *reError = nil;
            NSData *reData = [self fetchJSONSourceURL:refetchURL
                                          cachePolicy:cachePolicy
                                             deadline:deadline
                                             response:&reResponse error:&reError];
            if (!reData.length || reError || reResponse.statusCode >= 400) {
                NSError *detail = reError
                    ?: (reResponse.statusCode >= 400
                        ? [self errorWithCode:reResponse.statusCode
                                   messageKey:@"HTTP %ld"
                                    arguments:@[@(reResponse.statusCode)]]
                        : [self errorWithCode:3
                                   messageKey:@"Empty response."
                                    arguments:nil]);
                decodeFailure = [self errorWithCode:3
                    messageKey:@"Could not re-fetch this wrapped source without its signature. %@"
                     arguments:@[detail]];
                break;
            }
            data = reData;
            refetched = YES;
            currentURL = refetchURL;
            baseURL = LCUpdaterSourceRedirectBaseURL(
                reResponse.URL, refetchURL) ?: refetchURL;
            continue;
        }
        if (result == LCUpdaterSourceDecodeError) {
            // decodeError is an English localization key.
            decodeFailure = [self errorWithCode:3
                messageKey:decodeError.length ? decodeError
                                              : @"Unable to decode this source."
                 arguments:decodeError.length ? decodeErrorArguments : nil];
            break;
        }
        rawDataForCache = (fromCache || validated304) ? nil : data;
        if (decoded.length) data = decoded;
        decodedOK = YES;
        break;
    }
    if (!decodedOK) {
        if (!decodeFailure) {
            // Still wrapped after every attempt (or empty): an error,
            // never an empty success, and never written to cache.
            decodeFailure = [self errorWithCode:3
                messageKey:@"This source is still wrapped after re-fetching without its signature."
                 arguments:nil];
        }
        // Decode/refetch failure falls back to the cache, decoded the
        // same way; an unusable cache (wrapper/error) does not count.
        NSData *cachedDecoded = fromCache ? nil
            : [self decodedCachedSourceData:(cacheURL ? LCReadCacheDataCapped(cacheURL) : nil)
                                        url:url];
        NSDictionary *cachedDict = cachedDecoded.length
            ? LCSafeDictionary(LCParseJSONDataBounded(cachedDecoded, deadline, nil))
            : nil;
        if (cachedDict) {
            data = cachedDecoded;
            fromCache = YES;
            baseURL = [self persistedRedirectBaseForCacheURL:
                           cacheURL configuredURL:url] ?: url;
            rawDataForCache = nil;
            error = decodeFailure;
        } else {
            [self setErrorForStatus:status error:decodeFailure
                         messageKey:nil];
            LCLogError(@"JSON source decode failed: %@", LCUpdaterDiagnosticSourceOrigin(url));
            [self recordHealthForStatus:status success:NO date:[NSDate date]
                         unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
            return @[];
        }
    }
    // Parse into a separate error so a successful parse cannot clear
    // the network/decode error the cache-fallback message relies on.
    NSError *parseError = nil;
    id json = LCParseJSONDataBounded(data, deadline, &parseError);
    NSDictionary *dict = LCSafeDictionary(json);
    if (!dict) {
        if (!fromCache) {
            // Don't clobber a good cache with a malformed download; try
            // the cache, decoded (it may hold an encrypted wrapper).
            NSData *cachedDecoded = [self decodedCachedSourceData:(cacheURL ? LCReadCacheDataCapped(cacheURL) : nil)
                                                               url:url];
            if (cachedDecoded.length) {
                json = LCParseJSONDataBounded(cachedDecoded, deadline, nil);
                dict = LCSafeDictionary(json);
                if (dict) {
                    fromCache = YES;
                    baseURL = [self
                        persistedRedirectBaseForCacheURL:cacheURL
                                         configuredURL:url]
                        ?: url;
                    rawDataForCache = nil;
                    // Surface the bounded-parse reason (too
                    // complex / parse-slot timeout) instead of
                    // flattening every failure into "not valid
                    // JSON"; only our structured errors pass
                    // through, raw parser errors stay hidden.
                    error = [parseError.domain
                                isEqualToString:@"LCAppUpdater"]
                        ? parseError
                        : [self errorWithCode:4
                                   messageKey:@"The source is not valid AltStore JSON."
                                    arguments:nil];
                }
            }
        }
        if (!dict) {
            BOOL boundedReason = [parseError.domain
                isEqualToString:@"LCAppUpdater"];
            NSError *shownError = (fromCache && error) ? error
                : boundedReason ? parseError : nil;
            [self setErrorForStatus:status
                              error:shownError
                         messageKey:shownError ? nil
                             : @"The source is not valid AltStore JSON."];
            LCLogError(@"JSON source parse failed: %@", LCUpdaterDiagnosticSourceOrigin(url));
            [self recordHealthForStatus:status success:NO date:[NSDate date]
                         unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
            return @[];
        }
    }
    // Parse BEFORE caching or recording success: {}, {"apps":[]}
    // and error objects are valid JSON with zero apps, and
    // caching one pinned an empty source for the whole TTL
    // while health claimed a successful fetch. Zero apps is a
    // failure, exactly like a malformed payload.
    BOOL conversionPartial = NO;
    NSArray<LCSourceApp *> *apps =
        [self appsFromSourceJSON:dict baseURL:baseURL
                     identityURL:url status:status deadline:deadline
                         partial:&conversionPartial];
    if (apps.count == 0) {
        // A deadline-cut conversion that reached no app is a
        // timeout, not an empty source.
        NSError *emptyError = conversionPartial
            ? [self errorWithCode:3
                       messageKey:@"Source refresh timed out"
                        arguments:nil]
            : [self errorWithCode:4
                       messageKey:@"This source returned no apps."
                        arguments:nil];
        if (!fromCache) {
            // Fall back to the previous cache, decoded the same
            // way; only a cache that itself yields apps counts.
            NSData *cachedDecoded = [self decodedCachedSourceData:
                (cacheURL ? LCReadCacheDataCapped(cacheURL) : nil)
                url:url];
            NSDictionary *cachedDict = cachedDecoded.length
                ? LCSafeDictionary(LCParseJSONDataBounded(cachedDecoded, deadline, nil))
                : nil;
            BOOL cachedPartial = NO;
            NSArray<LCSourceApp *> *cachedApps = cachedDict
                ? [self appsFromSourceJSON:cachedDict
                                   baseURL:[self
                                       persistedRedirectBaseForCacheURL:
                                           cacheURL
                                       configuredURL:url] ?: url
                               identityURL:url status:status deadline:deadline
                                   partial:&cachedPartial]
                : @[];
            // Only a complete cached conversion counts: a
            // deadline-cut prefix published as the cache
            // fallback is a transient shrink, not the source.
            if (cachedApps.count && !cachedPartial) {
                fromCache = YES;
                rawDataForCache = nil;
                error = emptyError;
                apps = cachedApps;
                conversionPartial = NO;
            }
        }
        if (!fromCache || apps.count == 0) {
            // No usable cache (or the cache itself is the empty
            // payload): fail without writing cache, without a
            // success health record, and without claiming a
            // fetched payload. From-cache keeps the original
            // network/decode/parse error as the explanation.
            status.usedCache = fromCache;
            status.payloadSuccessfullyFetched = NO;
            status.unlockedFetch = unlocked;
            status.unlockedUDIDHash = unlocked
                ? LCSHA256Hex(fetchUDID) : nil;
            status.lastRefresh = [NSDate date];
            status.apps = @[];
            status.appCount = 0;
            [self setErrorForStatus:status
                              error:(fromCache && error) ? error
                                                        : emptyError
                         messageKey:nil];
            LCLogDebug(@"JSON source returned no apps: %@",
                         LCUpdaterDiagnosticSourceOrigin(url));
            [self recordHealthForStatus:status success:NO
                                   date:[NSDate date]
                   unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
            if (fromCache) {
                status.lastSuccessAt =
                    [self modificationDateOfFileAtURL:cacheURL]
                        ?: status.lastSuccessAt;
                [self applyStoredHealthToStatus:status];
            }
            return @[];
        }
    }
    if (conversionPartial && fromCache) {
        // The cache conversion itself was cut by the deadline:
        // publishing the prefix as a complete cached source
        // shrinks the library/badge transiently. Report the
        // timeout instead; the build-level fallback fills
        // from the previous snapshot. (A partial network
        // conversion falls into the zombie guard below,
        // whose cache fallback must likewise be complete.)
        status.usedCache = YES;
        status.payloadSuccessfullyFetched = NO;
        status.unlockedFetch = unlocked;
        status.unlockedUDIDHash = unlocked
            ? LCSHA256Hex(fetchUDID) : nil;
        status.lastRefresh = [NSDate date];
        status.apps = @[];
        status.appCount = 0;
        [self setErrorForStatus:status
                          error:[self errorWithCode:3
                                         messageKey:@"Source refresh timed out"
                                          arguments:nil]
                     messageKey:nil];
        LCLogDebug(@"JSON source cache conversion cut by "
                     @"the build deadline; dropped: %@",
                     LCUpdaterDiagnosticSourceOrigin(url));
        status.lastSuccessAt =
            [self modificationDateOfFileAtURL:cacheURL]
                ?: status.lastSuccessAt;
        [self applyStoredHealthToStatus:status];
        return @[];
    }
    // Zombie guard: the deadline checks above gate starting
    // fetches, not their side effects. A fetch that started
    // before the deadline can return long after this build
    // published its timeout fallback (and after a newer build
    // already wrote fresher cache/health); recording health
    // success now would overwrite that newer state and
    // certify stale data as fresh. The status is still
    // reported exactly like the pre-fetch timeout — cache
    // fallback when usable, timeout error otherwise — with
    // no health record. The one side effect a zombie keeps
    // is the conditional cache write: dropping it entirely
    // starved tail sources forever (same FIFO order every
    // build, success always late, cache never refreshed),
    // so the payload lands in cache when the cache on disk
    // predates this fetch's start and cannot be a newer
    // fetch's fresher write (writeSourceCacheData:). The
    // fallback read below then serves that just-written
    // cache.
    BOOL deadlineDropped = NO;
    if (!fromCache && deadline &&
        deadline.timeIntervalSinceNow <= 0) {
        [self writeSourceCacheData:rawDataForCache
                             toURL:cacheURL
                          deadline:deadline
                        fetchStart:fetchStart
                      redirectBase:baseURL
                         forStatus:status
                 validatorResponse:response
                      validatorURL:refetched ? nil : fetchURL];
        NSError *timeoutError = [self errorWithCode:3
            messageKey:@"Source refresh timed out"
             arguments:nil];
        NSData *cachedDecoded = [self decodedCachedSourceData:
            (cacheURL ? LCReadCacheDataCapped(cacheURL) : nil)
            url:url];
        NSDictionary *cachedDict = cachedDecoded.length
            ? LCSafeDictionary(LCParseJSONDataBounded(cachedDecoded, deadline, nil))
            : nil;
        BOOL cachedPartial = NO;
        NSArray<LCSourceApp *> *cachedApps = cachedDict
            ? [self appsFromSourceJSON:cachedDict
                               baseURL:[self
                                   persistedRedirectBaseForCacheURL:
                                       cacheURL
                                   configuredURL:url] ?: url
                           identityURL:url status:status deadline:deadline
                               partial:&cachedPartial]
            : @[];
        if (cachedApps.count && !cachedPartial) {
            fromCache = YES;
            rawDataForCache = nil;
            error = timeoutError;
            apps = cachedApps;
            deadlineDropped = YES;
        } else {
            status.usedCache = NO;
            status.payloadSuccessfullyFetched = NO;
            status.unlockedFetch = unlocked;
            status.unlockedUDIDHash = unlocked
                ? LCSHA256Hex(fetchUDID) : nil;
            status.name = url.host.length ? url.host
                : LCLocalized(@"JSON Source");
            status.lastRefresh = [NSDate date];
            status.apps = @[];
            status.appCount = 0;
            [self setErrorForStatus:status error:timeoutError
                         messageKey:nil];
            LCLogInfo(@"JSON source fetch finished after "
                         @"the build deadline; dropped: %@",
                         LCUpdaterDiagnosticSourceOrigin(url));
            return @[];
        }
    }
    if (!fromCache && cacheURL && rawDataForCache.length) {
        // Cache the bytes as fetched (encrypted wrapper included), so
        // the next load decodes again; plaintext never lands on disk.
        // The redirect base persists beside it so cache-only
        // rebuilds resolve relative URLs under the same
        // (possibly moved) location this fetch landed on.
        // Through the helper so the write is atomic against
        // a previous build's zombie write for this cache.
        [self writeSourceCacheData:rawDataForCache
                             toURL:cacheURL
                          deadline:deadline
                        fetchStart:fetchStart
                      redirectBase:baseURL
                         forStatus:status
                 validatorResponse:response
                      validatorURL:refetched ? nil : fetchURL];
    }
    status.usedCache = validated304 ? NO : fromCache;
    status.payloadSuccessfullyFetched = validated304 || !fromCache;
    // `unlocked` requires the captured fetch UDID (or the
    // forced recovery UDID), and the cache file above was
    // chosen by that same UDID, so both paths are genuinely
    // post-unlock payloads for that UDID — recorded by hash so
    // reuse after a UDID change is refused.
    status.unlockedFetch = unlocked;
    status.unlockedUDIDHash = unlocked
        ? LCSHA256Hex(fetchUDID) : nil;
    status.lastRefresh = [NSDate date];
    if (validated304) {
        status.lastSuccessAt = status.lastRefresh;
        [self recordHealthForStatus:status success:YES
                               date:status.lastRefresh
               unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
    } else if (fromCache) {
        if (error) {
            // error already says why (network, decode, parse, or
            // an empty fetched payload); prefixing a guessed
            // cause duplicated or mislabelled it.
            [self setErrorForStatus:status error:error
                         messageKey:@"Using cache. %@"];
            if (!deadlineDropped) {
                // A dropped zombie records no health at all:
                // even a failure stamp now could overwrite a
                // newer build's success.
                [self recordHealthForStatus:status success:NO date:[NSDate date]
                         unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
            }
        }
        status.lastSuccessAt =
            [self modificationDateOfFileAtURL:cacheURL] ?: status.lastSuccessAt;
        [self applyStoredHealthToStatus:status];
    } else {
        [self recordHealthForStatus:status success:YES
                               date:status.lastRefresh
               unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
    }
    return apps;
}

/// Parses cached source bytes without touching the network (1.5.16).
/// Returns nil when the bytes are not a usable AltStore JSON source. The
/// caller decides `lastRefresh` from the cache file's modification date.
- (NSArray<LCSourceApp *> *)appsFromCachedJSONSourceData:(NSData *)data
                                                     url:(NSURL *)url
                                                  status:(LCSourceStatus *)status {
    return [self appsFromCachedJSONSourceData:data url:url
                                      baseURL:url status:status];
}

- (NSArray<LCSourceApp *> *)appsFromCachedJSONSourceData:(NSData *)data
                                                     url:(NSURL *)url
                                                 baseURL:(NSURL *)baseURL
                                                  status:(LCSourceStatus *)status {
    if (!data.length) {
        return nil;
    }
    // Only plaintext/decrypted cache bytes are usable; a cached ysign
    // wrapper or a decode error is not an (empty) source.
    data = [self decodedCachedSourceData:data url:url];
    if (!data.length) {
        return nil;
    }
    id json = LCParseJSONDataBounded(data, nil, nil);
    NSDictionary *dict = LCSafeDictionary(json);
    if (!dict) {
        return nil;
    }
    status.url = url;
    status.isGitHub = NO;
    if (!status.name.length) {
        status.name = url.host.length ? url.host : LCLocalized(@"JSON Source");
    }
    return [self appsFromSourceJSON:dict
                            baseURL:baseURL ?: url
                        identityURL:url status:status deadline:nil];
}

#pragma mark - GitHub

- (void)prepareStatus:(LCSourceStatus *)status forGitHubRepo:(LCGitHubRepo *)repo {
    status.url = repo.pageURL;
    status.name = repo.displayName.length ? repo.displayName : repo.fullName;
    status.isGitHub = YES;
    status.gitHubFullName = repo.fullName;
    // Owner avatar as the Manage row tile icon.
    NSString *owner = LCUpdaterEncodedPathComponent(repo.owner);
    status.iconURL = owner.length
        ? [NSURL URLWithString:[NSString stringWithFormat:
              @"https://github.com/%@.png?size=96", owner]]
        : nil;
    status.boundBundleIdentifier = repo.bundleIdentifier;
    // Seed from the persisted marker: a disabled source is never
    // fetched, and a failed fetch must not erase a known marker.
    // A successful apply overwrites (and re-persists) it below.
    status.hasTweakReleaseAssets =
        [self storedHasTweakAssetsForGitHubFullName:repo.fullName];
    status.apps = @[];
    status.payloadSuccessfullyFetched = NO;
}

/// deadline/fetchStart: this fetch's deadline and start
/// (full-build job and single-source loads alike, both
/// slot-bound); fetchStart drives the cache-write,
/// health and marker stamp rules. Checked
/// before the fetch and again immediately before the
/// cache write / health record: a fetch that only
/// acquired its slot near the deadline can return long
/// after the build published its fallback, and its late
/// success must not overwrite a newer build's cache or
/// certify stale data as fresh (see the zombie guard
/// below). Every health record and the rate-limit note
/// below are deadline-gated for the same reason.
- (NSArray<LCSourceApp *> *)loadGitHubRepo:(LCGitHubRepo *)repo
                                  installed:(NSArray<LCInstalledApp *> *)installed
                                    status:(LCSourceStatus *)status
                                  deadline:(NSDate * _Nullable)deadline
                                fetchStart:(NSDate * _Nullable)fetchStart {
    [self prepareStatus:status forGitHubRepo:repo];
    // Repo description (app About) is not in the releases
    // payload: fetch repo metadata once, persist on the
    // repo record, reuse after. GitHub-source apps showed
    // No description forever without this.
    if (!repo.repoDescription.length &&
        ![LCUpdaterSelfUpdate isGitHubRateLimited] &&
        !(deadline && deadline.timeIntervalSinceNow <= 0)) {
        NSURL *metaURL = [NSURL URLWithString:
            [NSString stringWithFormat:
                @"https://api.github.com/repos/%@/%@",
                LCUpdaterEncodedPathComponent(repo.owner),
                LCUpdaterEncodedPathComponent(repo.repo)]];
        NSHTTPURLResponse *metaResponse = nil;
        NSData *metaData = metaURL
            ? [self fetchURL:metaURL
                     headers:[self gitHubAPIHeaders]
                    response:&metaResponse error:NULL]
            : nil;
        if (metaResponse.statusCode == 200 &&
            metaData.length) {
            NSDictionary *meta = LCSafeDictionary(
                LCParseJSONDataBounded(metaData, nil, nil));
            NSString *desc = LCUpdaterTruncatedString(
                LCSafeString(meta[@"description"]), 4096);
            if (desc.length) {
                repo.repoDescription = desc;
                NSMutableArray<LCGitHubRepo *> *next =
                    [[self gitHubRepos] mutableCopy];
                for (NSUInteger i = 0; i < next.count; i++) {
                    if ([next[i].fullName.lowercaseString
                            isEqualToString:
                                repo.fullName.lowercaseString]) {
                        next[i] = repo;
                        break;
                    }
                }
                [self persistGitHubRepos:next];
            }
        }
    }
    // The shared newest-100 window, identical to import
    // detection and the search-binding check (see
    // LCUpdaterService.h): a narrower load window made a repo
    // whose only .ipa sits in releases 31-100 pass detection
    // and then report "no .ipa" once added.
    NSURL *api = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.github.com/repos/%@/%@/releases?per_page=%lu",
                                       LCUpdaterEncodedPathComponent(repo.owner),
                                       LCUpdaterEncodedPathComponent(repo.repo),
                                       (unsigned long)LCUpdaterRepoImportWindowReleases]];
    NSMutableDictionary *headers = [@{
        @"Accept": @"application/vnd.github+json",
        @"X-GitHub-Api-Version": @"2022-11-28"
    } mutableCopy];
    NSString *token = [self gitHubToken];
    if (token.length) {
        headers[@"Authorization"] = [NSString stringWithFormat:@"Bearer %@", token];
    }
    NSURL *ghCacheURL = [self cacheFileURLForGitHubRepo:repo];
    if (api && ghCacheURL &&
        [[NSFileManager defaultManager] fileExistsAtPath:ghCacheURL.path]) {
        [headers addEntriesFromDictionary:
            [self conditionalHeadersForURL:api] ?: @{}];
    }
    NSHTTPURLResponse *response = nil;
    NSError *error = nil;
    NSData *data = nil;
    if (deadline && deadline.timeIntervalSinceNow <= 0) {
        error = [self errorWithCode:3
                        messageKey:@"Source refresh timed out"
                         arguments:nil];
    } else if ([LCUpdaterSelfUpdate isGitHubRateLimited]) {
        // 1.5.16: paused after a rate limit — do not spend a request. The
        // cache fallback below still applies, so a cached source keeps
        // working while the API is paused.
        error = [LCUpdaterSelfUpdate gitHubRateLimitError];
    } else {
        // Source payload: bypass URLCache like the JSON
        // fetch, so payloadSuccessfullyFetched is a network
        // fact baseline seeding can trust, never URLCache
        // bytes posing as a successful fetch.
        data = api ? [self fetchURL:api headers:headers
                        cachePolicy:LCUpdaterSourcePayloadCachePolicy()
                           response:&response error:&error] : nil;
    }
    BOOL fromCache = NO;
    BOOL validated304 = NO;
    NSURL *cacheURL = [self cacheFileURLForGitHubRepo:repo];
    if (response.statusCode == 304) {
        NSData *cached = cacheURL ? LCReadCacheDataCapped(cacheURL) : nil;
        if (cached.length) {
            data = cached;
            validated304 = YES;
            error = nil;
        }
    }
    // Validator stored after parse+cache write below, as
    // in the JSON path.
    if (response.statusCode >= 400) {
        NSString *messageKey = @"GitHub HTTP %ld";
        NSArray *messageArguments = @[@(response.statusCode)];
        if (response.statusCode == 404) {
            messageKey = @"Repository not found, or its Releases are not public.";
            messageArguments = nil;
        } else if (response.statusCode == 401) {
            messageKey = @"The GitHub token is invalid. Re-enter it in Settings.";
            messageArguments = nil;
        } else if (response.statusCode == 403) {
            messageKey = token.length ? @"GitHub API request was denied. Check the token permissions." : @"GitHub API rate limit reached (60 requests/hour without a token). Add a token in Settings > GitHub Access.";
            messageArguments = nil;
        }
        // 1.5.16 review: a 403 counts as rate limiting when it carries a
        // Retry-After header OR the API's "rate limit exceeded" message.
        // GitHub's main unauthenticated limit (60/hour) usually has no
        // Retry-After header, so checking the header alone missed the
        // most common trigger. A plain 403 is usually a private repo or
        // a bad token and must not pause every check.
        BOOL rateLimited = response.statusCode == 429 ||
            (response.statusCode == 403 &&
             [LCUpdaterSelfUpdate responseIndicatesGitHubRateLimit:response data:data]);
        if (rateLimited &&
            !(deadline && deadline.timeIntervalSinceNow <= 0) &&
            ![self gitHubSuccessRecordedSince:fetchStart]) {
            // A zombie's late 403/429 must not pause GitHub
            // checks now: a newer build may already have
            // succeeded against the API since. Deadline alone
            // was not enough — an in-deadline older-start
            // fetch landing after a newer success still
            // paused everything for 15 minutes.
            [LCUpdaterSelfUpdate noteGitHubRateLimited];
        }
        error = [self errorWithCode:response.statusCode
                         messageKey:messageKey
                          arguments:messageArguments];
        data = nil;
    }
    if (!data.length || error) {
        NSData *cached = cacheURL ? LCReadCacheDataCapped(cacheURL) : nil;
        if (cached.length) {
            data = cached;
            fromCache = YES;
        } else {
            [self setErrorForStatus:status error:error
                         messageKey:@"Unable to fetch GitHub Releases."];
            LCLogError(@"GitHub source failed: %@ (%@)", repo.fullName, status.errorMessage);
            [self recordHealthForStatus:status success:NO date:[NSDate date]
                         unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
            return @[];
        }
    }
    id json = LCParseJSONDataBounded(data, deadline, nil);
    NSArray *releases = LCSafeArray(json);
    if (!releases && !fromCache) {
        // An error object / malformed payload must not clobber
        // a good cache: fall back to it, like the JSON path.
        NSData *cached = cacheURL ? LCReadCacheDataCapped(cacheURL) : nil;
        NSArray *cachedReleases = cached.length
            ? LCSafeArray(LCParseJSONDataBounded(cached, deadline, nil))
            : nil;
        if (cachedReleases) {
            releases = cachedReleases;
            fromCache = YES;
            error = [self errorWithCode:4
                messageKey:@"Unable to parse GitHub Releases."
                 arguments:nil];
        }
    }
    if (!releases) {
        status.usedCache = fromCache;
        status.payloadSuccessfullyFetched = NO;
        status.lastRefresh = [NSDate date];
        [self setErrorForStatus:status
                          error:(fromCache && error) ? error : nil
                     messageKey:(fromCache && error)
                         ? nil : @"Unable to parse GitHub Releases."];
        [self recordHealthForStatus:status success:NO date:[NSDate date]
                         unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
        return @[];
    }
    // Apply BEFORE caching or recording success: an empty
    // Releases list (or one with no installable .ipa) cached
    // here pinned an empty source for the whole TTL while
    // health claimed a successful fetch. Zero apps is a
    // failure, with the previous cache as fallback.
    // Marker stamping keys off when this payload's fetch
    // started: the network fetch, or the cache file's
    // mtime when the payload came from disk.
    NSDate *payloadStart = fromCache
        ? ([self modificationDateOfFileAtURL:cacheURL] ?:
           [NSDate distantPast])
        : fetchStart;
    BOOL conversionPartial = NO;
    NSArray<LCSourceApp *> *apps =
        [self applyGitHubReleases:releases repo:repo
                        installed:installed status:status
                         deadline:deadline
                       fetchStart:payloadStart
                          partial:&conversionPartial];
    if (apps.count == 0) {
        NSString *detailKey = conversionPartial
            ? @"Source refresh timed out"
            : status.errorMessageKey.length
            ? status.errorMessageKey
            : @"This repository's recent Releases contain no .ipa files.";
        BOOL networkTweakAssets = status.hasTweakReleaseAssets;
        if (!fromCache) {
            NSData *cached = cacheURL
                ? LCReadCacheDataCapped(cacheURL) : nil;
            NSArray *cachedReleases = cached.length
                ? LCSafeArray(LCParseJSONDataBounded(cached, deadline, nil))
                : nil;
            if (cachedReleases) {
                status.error = nil;
                status.errorMessage = nil;
                status.errorMessageKey = nil;
                status.errorMessageArguments = nil;
                BOOL cachedPartial = NO;
                NSArray<LCSourceApp *> *cachedApps =
                    [self applyGitHubReleases:cachedReleases
                                         repo:repo
                                    installed:installed
                                       status:status
                                     deadline:deadline
                                   fetchStart:([self
                                       modificationDateOfFileAtURL:
                                           cacheURL] ?:
                                       [NSDate distantPast])
                                      partial:&cachedPartial];
                if (cachedApps.count && !cachedPartial) {
                    fromCache = YES;
                    error = [self errorWithCode:4
                                     messageKey:detailKey
                                      arguments:nil];
                    apps = cachedApps;
                    conversionPartial = NO;
                }
            }
            // The network payload is the fresher word on
            // tweak assets (its error detail may offer
            // Import as Tweak): keep that marker over the
            // cached apply's older one, whether the cached
            // fallback yielded apps or not.
            if (networkTweakAssets &&
                !status.hasTweakReleaseAssets &&
                !(deadline &&
                  deadline.timeIntervalSinceNow <= 0)) {
                // Post-deadline zombie: its marker must not
                // overwrite a newer build's persisted marker.
                status.hasTweakReleaseAssets = YES;
                // Still-configured + tombstone gate lives
                // inside the store, under _persistLock.
                [self storeHasTweakAssets:YES
                    forGitHubFullName:repo.fullName
                           fetchStart:fetchStart];
            }
        }
        if (!fromCache || apps.count == 0) {
            status.usedCache = fromCache;
            status.payloadSuccessfullyFetched = NO;
            status.lastRefresh = [NSDate date];
            status.apps = @[];
            status.appCount = 0;
            if (fromCache && error) {
                [self setErrorForStatus:status error:error
                             messageKey:nil];
            } else {
                [self setErrorForStatus:status error:nil
                             messageKey:detailKey];
            }
            LCLogDebug(@"GitHub source returned no apps: %@ (%@)",
                         repo.fullName, status.errorMessage);
            [self recordHealthForStatus:status success:NO
                                   date:[NSDate date]
                   unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
            if (fromCache) {
                status.lastSuccessAt =
                    [self modificationDateOfFileAtURL:cacheURL]
                        ?: status.lastSuccessAt;
                [self applyStoredHealthToStatus:status];
            }
            return @[];
        }
    }
    if (conversionPartial && fromCache) {
        // Cache conversion cut by the deadline: the version
        // prefix must not publish as the complete cached
        // source. Report the timeout; build-level fallback
        // fills from the previous snapshot. A partial network
        // conversion falls into the zombie guard below.
        status.usedCache = YES;
        status.payloadSuccessfullyFetched = NO;
        status.lastRefresh = [NSDate date];
        status.apps = @[];
        status.appCount = 0;
        [self setErrorForStatus:status
                          error:[self errorWithCode:3
                                         messageKey:@"Source refresh timed out"
                                          arguments:nil]
                     messageKey:nil];
        LCLogDebug(@"GitHub source cache conversion cut by "
                     @"the build deadline; dropped: %@",
                     repo.fullName);
        status.lastSuccessAt =
            [self modificationDateOfFileAtURL:cacheURL]
                ?: status.lastSuccessAt;
        [self applyStoredHealthToStatus:status];
        return @[];
    }
    // Zombie guard, mirroring the JSON path: re-check the
    // deadline immediately before the cache write. A
    // post-deadline success records no health and persists
    // no tweak marker (the deadline passed into
    // applyGitHubReleases: above), and is reported like
    // the pre-fetch timeout: cache fallback when usable,
    // timeout error otherwise. Its one kept side effect
    // is the conditional cache write (cache predating
    // this fetch's start only), so a tail repo that
    // always finishes late still refreshes its cache
    // instead of starving.
    BOOL deadlineDropped = NO;
    if (!fromCache && deadline &&
        deadline.timeIntervalSinceNow <= 0) {
        [self writeSourceCacheData:data
                             toURL:cacheURL
                          deadline:deadline
                        fetchStart:fetchStart
                      redirectBase:nil
                         forStatus:status
                 validatorResponse:response
                      validatorURL:api];
        NSError *timeoutError = [self errorWithCode:3
            messageKey:@"Source refresh timed out"
             arguments:nil];
        NSData *cached = cacheURL
            ? LCReadCacheDataCapped(cacheURL) : nil;
        NSArray *cachedReleases = cached.length
            ? LCSafeArray(LCParseJSONDataBounded(cached, deadline, nil))
            : nil;
        NSArray<LCSourceApp *> *cachedApps = @[];
        BOOL cachedPartial = NO;
        if (cachedReleases) {
            status.error = nil;
            status.errorMessage = nil;
            status.errorMessageKey = nil;
            status.errorMessageArguments = nil;
            cachedApps =
                [self applyGitHubReleases:cachedReleases
                                     repo:repo
                                installed:installed
                                   status:status
                                 deadline:deadline
                               fetchStart:([self
                                   modificationDateOfFileAtURL:
                                       cacheURL] ?:
                                   [NSDate distantPast])
                                  partial:&cachedPartial];
        }
        if (cachedApps.count && !cachedPartial) {
            fromCache = YES;
            error = timeoutError;
            apps = cachedApps;
            deadlineDropped = YES;
        } else {
            status.usedCache = NO;
            status.payloadSuccessfullyFetched = NO;
            status.lastRefresh = [NSDate date];
            status.apps = @[];
            status.appCount = 0;
            [self setErrorForStatus:status error:timeoutError
                         messageKey:nil];
            LCLogInfo(@"GitHub source fetch finished after "
                         @"the build deadline; dropped: %@",
                         repo.fullName);
            return @[];
        }
    }
    if (!fromCache && !validated304 && cacheURL && data.length) {
        [self writeSourceCacheData:data
                             toURL:cacheURL
                          deadline:deadline
                        fetchStart:fetchStart
                      redirectBase:nil
                         forStatus:status
                 validatorResponse:response
                      validatorURL:api];
    }
    status.usedCache = validated304 ? NO : fromCache;
    status.payloadSuccessfullyFetched = validated304 || !fromCache;
    status.lastRefresh = [NSDate date];
    if (validated304) {
        status.lastSuccessAt = status.lastRefresh;
        [self noteGitHubSuccessCompletion];
        [self recordHealthForStatus:status success:YES
                               date:status.lastRefresh
               unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
    } else if (fromCache) {
        if (error) {
            [self setErrorForStatus:status error:error
                         messageKey:@"Using cache. %@"];
            if (!deadlineDropped) {
                // A dropped zombie records no health at all:
                // even a failure stamp now could overwrite a
                // newer build's success.
                [self recordHealthForStatus:status success:NO date:[NSDate date]
                         unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
            }
        }
        status.lastSuccessAt =
            [self modificationDateOfFileAtURL:cacheURL] ?: status.lastSuccessAt;
        [self applyStoredHealthToStatus:status];
    } else {
        [self noteGitHubSuccessCompletion];
        [self recordHealthForStatus:status success:YES
                               date:status.lastRefresh
               unlessDeadlinePassed:deadline
                         fetchStart:fetchStart];
    }
    return apps;
}

/// Turns a raw `releases` array into the single source app for this repo.
/// Shared by the network path and the disk-cache fast path (1.5.16).
/// deadline: when the owning fetch already timed out, the
/// tweak-asset marker is still computed on the (unpublished)
/// status but never persisted — a zombie apply must not
/// overwrite a newer fetch's marker, and the cached-fallback
/// apply after a dropped zombie must not resurrect the
/// older cached marker over it either. fetchStart (cache
/// mtime for a disk payload) stamp-gates the persist the
/// same way inside the deadline. partial (out, nullable):
/// YES when the deadline cut conversion short — the version
/// list is then a prefix and the caller must treat it as a
/// timeout, never publish it as complete. Cap truncation
/// does not set partial.
- (NSArray<LCSourceApp *> *)applyGitHubReleases:(NSArray *)releases
                                           repo:(LCGitHubRepo *)repo
                                      installed:(NSArray<LCInstalledApp *> *)installed
                                         status:(LCSourceStatus *)status
                                       deadline:(NSDate * _Nullable)deadline
                                     fetchStart:(NSDate * _Nullable)fetchStart
                                        partial:(BOOL * _Nullable)partial {
    if (partial) { *partial = NO; }
    NSMutableArray<LCSourceVersion *> *versions = [NSMutableArray array];
    // Hostile/corrupt-payload caps, mirroring the JSON
    // source path (200 accepted versions, truncated
    // fields): the fetch window is the shared newest-100
    // window, but a cached or proxied payload is not
    // bound by that, and every retained release/asset
    // version is copied into snapshots and signatures.
    // Caps count ACCEPTED entries so junk cannot hide real
    // releases behind it; scanning itself is linear in an
    // already size-capped payload.
    NSUInteger acceptedReleases = 0;
    NSUInteger rawReleases = 0;
    for (id item in releases) {
        if (acceptedReleases >= 100 ||
            versions.count >= 200 ||
            ++rawReleases > 1000) {
            break;
        }
        if ((rawReleases & 255) == 0 && deadline &&
            deadline.timeIntervalSinceNow <= 0) {
            if (partial) { *partial = YES; }
            break;
        }
        NSDictionary *release = LCSafeDictionary(item);
        if (!release) {
            continue;
        }
        if (LCSafeBool(release[@"draft"], release[@"draft"] != nil)) {
            continue;
        }
        BOOL prerelease = LCSafeBool(release[@"prerelease"],
                                     release[@"prerelease"] != nil);
        NSString *tag = LCSafeString(release[@"tag_name"]);
        if (tag.length == 0) {
            tag = LCSafeString(release[@"name"]);
        }
        if (tag.length == 0) {
            continue;
        }
        NSString *body = LCUpdaterTruncatedString(
            LCSafeString(release[@"body"]), 65536);
        tag = LCUpdaterTruncatedString(tag, 128);
        if (!tag.length) {
            // One composed sequence longer than the cap
            // truncates to empty; an empty version entry
            // would sort/match as a real release.
            continue;
        }
        NSDate *date = LCSafeDate(release[@"published_at"]);
        NSMutableArray<NSDictionary *> *ipas = [NSMutableArray array];
        NSUInteger rawAssets = 0;
        for (id assetObj in LCSafeArray(release[@"assets"]) ?: @[]) {
            if (ipas.count >= 50 || ++rawAssets > 500) {
                break;
            }
            NSDictionary *asset = LCSafeDictionary(assetObj);
            if (!asset) {
                continue;
            }
            NSString *assetName = LCSafeString(asset[@"name"]);
            NSString *lower = assetName.lowercaseString;
            if (![lower hasSuffix:@".ipa"] && ![lower hasSuffix:@".tipa"]) {
                continue;
            }
            LCUpdaterDownloadURLPolicyResult *downloadPolicy =
                LCUpdaterEvaluateRawArchiveDownloadURL(asset[@"browser_download_url"], repo.pageURL, YES);
            NSURL *download = downloadPolicy.resolvedURL;
            BOOL downloadRejected = downloadPolicy.decision != LCUpdaterDownloadURLDecisionMissing &&
                                    !downloadPolicy.allowed;
            // 1.5.17: keep the asset digest so the app download can be
            // verified by SHA-256, like the tweak self-update already is.
            // Digest is only retained as a validated
            // SHA-256 hex string (normalized lowercase):
            // an arbitrary-length/garbage digest retained
            // verbatim could never verify, and comparing
            // against it would fail every download of an
            // otherwise good asset instead of skipping
            // verification like a missing digest.
            NSString *digest = LCSafeString(asset[@"digest"]);
            NSString *sha = nil;
            if ([digest hasPrefix:@"sha256:"]) {
                NSString *hex = [[digest
                    substringFromIndex:@"sha256:".length]
                    lowercaseString];
                BOOL valid = hex.length == 64;
                for (NSUInteger i = 0; valid && i < hex.length; i++) {
                    unichar c = [hex characterAtIndex:i];
                    valid = (c >= '0' && c <= '9') ||
                            (c >= 'a' && c <= 'f');
                }
                if (valid) {
                    sha = hex;
                }
            }
            NSMutableDictionary *ipa = [@{@"name":
                LCUpdaterTruncatedString(assetName, 512),
                                          @"size": LCSafeNumber(asset[@"size"]) ?: [NSNull null],
                                          @"sha256": sha ?: [NSNull null],
                                          @"rejected": @(downloadRejected)} mutableCopy];
            if (download) {
                ipa[@"url"] = download;
            }
            // Private-repo fetch target: the API asset endpoint
            // (validated to name this repo) is the only URL that
            // serves the bytes with the saved token; the
            // browser_download_url above 404s unauthenticated.
            NSURL *apiAsset = LCUpdaterGitHubAPIReleaseAssetURL(
                asset[@"url"], repo.fullName);
            if (apiAsset) {
                ipa[@"apiAssetURL"] = apiAsset;
            }
            [ipas addObject:ipa];
        }
        if (ipas.count == 0) {
            continue;
        }
        acceptedReleases++;
        BOOL multiple = ipas.count > 1;
        for (NSDictionary *ipa in ipas) {
            if (versions.count >= 200) {
                break;
            }
            LCSourceVersion *entry = [[LCSourceVersion alloc] init];
            entry.version = tag;
            entry.releaseDate = date;
            entry.localizedDescription = body;
            entry.downloadURL = ipa[@"url"];
            entry.apiAssetURL = ipa[@"apiAssetURL"];
            entry.downloadRejected = [ipa[@"rejected"] boolValue];
            entry.size = LCUpdaterNormalizedDeclaredSize(ipa[@"size"]);
            entry.assetSHA256 = LCSafeString(ipa[@"sha256"]);
            entry.sourceName = status.name;
            entry.sourceKey = LCUpdaterGitHubSourceKey(repo.fullName) ?: @"";
            entry.sourceURL = repo.pageURL;
            entry.isGitHub = YES;
            entry.declaredBundleIdentifier =
                repo.bundleIdentifier.length
                    ? repo.bundleIdentifier : nil;
            entry.prerelease = prerelease;
            if (multiple) {
                entry.assetName = LCSafeString(ipa[@"name"]);
            }
            [versions addObject:entry];
        }
    }
    // Unified import (Issue #30): remember tweak assets so the
    // UI can offer Import as Tweak when there is no .ipa,
    // instead of leaving the error below as a dead end. Set on
    // every apply (network and disk-cache paths share this), so
    // a repo that gains/loses tweak assets follows its latest
    // fetched Releases.
    status.hasTweakReleaseAssets =
        (LCUpdaterRepoAssetsInReleases(
             releases.count > 100
                 ? [releases subarrayWithRange:
                       NSMakeRange(0, 100)]
                 : releases) &
         LCUpdaterRepoAssetTweak) != 0;
    // A fetch that was in flight while the user removed
    // this repo must not resurrect its marker (removal
    // cleared it): the store's still-configured +
    // tombstone gate, under _persistLock, decides.
    if (!(deadline && deadline.timeIntervalSinceNow <= 0)) {
        [self storeHasTweakAssets:status.hasTweakReleaseAssets
             forGitHubFullName:repo.fullName
                    fetchStart:fetchStart];
    }
    if (versions.count == 0) {
        if (!status.errorMessage.length) {
            [self setErrorForStatus:status error:nil
                         messageKey:status.hasTweakReleaseAssets
                ? @"This repository has tweak files but no .ipa in its recent releases. Import it as a tweak instead."
                : @"This repository's recent Releases contain no .ipa files."];
        }
        status.appCount = 0;
        return @[];
    }
    LCSourceApp *app = [[LCSourceApp alloc] init];
    app.name = repo.displayName.length ? repo.displayName : repo.repo;
    NSString *bound = LCSafeString(repo.bundleIdentifier);
    if (bound.length == 0) {
        bound = [self suggestedBundleIdentifierForRepo:repo installed:installed];
    }
    app.bundleIdentifier = bound;
    app.developerName = repo.owner;
    app.appDescription = repo.repoDescription;
    app.versions = versions;
    app.latestVersion =
            LCUpdaterLatestSourceVersion(versions);
    app.sourceName = [NSString stringWithFormat:@"GitHub · %@", repo.fullName];
    app.sourceURL = repo.pageURL;
    app.isGitHub = YES;
    app.gitHubFullName = repo.fullName;
    status.appCount = 1;
    status.apps = @[app];
    return status.apps;
}

/// Deadline-free convenience (disk-cache fast path).
- (NSArray<LCSourceApp *> *)applyGitHubReleases:(NSArray *)releases
                                           repo:(LCGitHubRepo *)repo
                                      installed:(NSArray<LCInstalledApp *> *)installed
                                         status:(LCSourceStatus *)status
                                       deadline:(NSDate * _Nullable)deadline
                                     fetchStart:(NSDate * _Nullable)fetchStart {
    return [self applyGitHubReleases:releases repo:repo
                           installed:installed status:status
                            deadline:deadline fetchStart:fetchStart
                             partial:NULL];
}

- (NSString *)normalizedName:(NSString *)name {
    NSString *text = LCSafeString(name).lowercaseString;
    if (text.length == 0) {
        return @"";
    }
    NSCharacterSet *keep = [NSCharacterSet alphanumericCharacterSet];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ([keep characterIsMember:c]) {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

/// Word tokens of a display/repo name, lowercased: split on
/// non-alphanumerics and camelCase transitions, so
/// "FooBar Pro" -> [foo, bar, pro]. Fuzzy binding judges
/// containment on these boundaries, never raw substrings:
/// repo "app" must not bind "Apple", repo "foo" must not
/// bind "Foobar" as one word — but "Foo Bar" may bind
/// "FooBar Pro".
- (NSArray<NSString *> *)nameTokens:(NSString *)name {
    NSString *text = LCSafeString(name);
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    NSMutableString *current = [NSMutableString string];
    NSCharacterSet *keep = [NSCharacterSet alphanumericCharacterSet];
    NSCharacterSet *upper = [NSCharacterSet uppercaseLetterCharacterSet];
    NSCharacterSet *lower = [NSCharacterSet lowercaseLetterCharacterSet];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (![keep characterIsMember:c]) {
            if (current.length) {
                [tokens addObject:current.lowercaseString];
                [current setString:@""];
            }
            continue;
        }
        if (current.length && [upper characterIsMember:c]) {
            unichar prev = [text characterAtIndex:i - 1];
            BOOL nextLower = i + 1 < text.length &&
                [lower characterIsMember:
                    [text characterAtIndex:i + 1]];
            // foo|Bar and FOO|Bar boundaries.
            if ([lower characterIsMember:prev] ||
                ([upper characterIsMember:prev] && nextLower)) {
                [tokens addObject:current.lowercaseString];
                [current setString:@""];
            }
        }
        [current appendFormat:@"%C", c];
    }
    if (current.length) {
        [tokens addObject:current.lowercaseString];
    }
    return tokens;
}

/// YES when `needle` tokens occur as a contiguous run in
/// `haystack` tokens (whole words only).
- (BOOL)tokens:(NSArray<NSString *> *)haystack
    containRun:(NSArray<NSString *> *)needle {
    if (needle.count == 0 || needle.count > haystack.count) {
        return NO;
    }
    for (NSUInteger start = 0;
         start + needle.count <= haystack.count; start++) {
        BOOL match = YES;
        for (NSUInteger i = 0; i < needle.count; i++) {
            if (![haystack[start + i] isEqualToString:needle[i]]) {
                match = NO;
                break;
            }
        }
        if (match) {
            return YES;
        }
    }
    return NO;
}

- (NSArray<NSDictionary *> *)suggestedNameEntriesForInstalled:
        (NSArray<LCInstalledApp *> *)installed {
    @synchronized (self) {
        // Identity alone is not enough: a mutable array
        // appended to in place keeps its identity while the
        // index misses the new apps. Count plus first/last
        // identity catches appends/removals/replacements at
        // the ends; an in-place rename of a middle app can
        // still serve stale tokens until the next snapshot
        // array arrives (display names do not mutate in
        // practice — scans rebuild the models).
        if (_suggestedIndexInstalled == installed &&
            _suggestedIndexEntries &&
            _suggestedIndexEntries.count == installed.count &&
            (installed.count == 0 ||
             (_suggestedIndexEntries.firstObject[@"app"] ==
                  installed.firstObject &&
              _suggestedIndexEntries.lastObject[@"app"] ==
                  installed.lastObject))) {
            return _suggestedIndexEntries;
        }
        if (installed.count == 0) {
            // Release the retained snapshot apps promptly
            // instead of holding them until a non-empty
            // build happens to ask.
            _suggestedIndexInstalled = installed;
            _suggestedIndexEntries = @[];
            return _suggestedIndexEntries;
        }
        NSMutableArray<NSDictionary *> *entries =
            [NSMutableArray arrayWithCapacity:installed.count];
        for (LCInstalledApp *app in installed) {
            NSString *lastComponent = [[app.bundleIdentifier
                componentsSeparatedByString:@"."] lastObject];
            [entries addObject:@{
                @"app": app,
                @"name": [self normalizedName:app.displayName],
                @"last": [self normalizedName:lastComponent],
                @"nameTokens": [self nameTokens:app.displayName],
                @"lastTokens": [self nameTokens:lastComponent],
            }];
        }
        _suggestedIndexInstalled = installed;
        _suggestedIndexEntries = [entries copy];
        return _suggestedIndexEntries;
    }
}

- (NSString *)suggestedBundleIdentifierForRepo:(LCGitHubRepo *)repo installed:(NSArray<LCInstalledApp *> *)installed {
    NSString *targetName =
        repo.displayName.length ? repo.displayName : repo.repo;
    NSString *target = [self normalizedName:targetName];
    if (target.length == 0) {
        return nil;
    }
    NSArray<NSString *> *targetTokens = [self nameTokens:targetName];
    LCInstalledApp *exact = nil;
    NSMutableArray<LCInstalledApp *> *fuzzy = [NSMutableArray array];
    for (NSDictionary *entry in
             [self suggestedNameEntriesForInstalled:installed]) {
        LCInstalledApp *app = entry[@"app"];
        NSString *name = entry[@"name"];
        NSString *last = entry[@"last"];
        if ([name isEqualToString:target] || [last isEqualToString:target]) {
            if (exact && ![exact.bundleIdentifier.lowercaseString isEqualToString:app.bundleIdentifier.lowercaseString]) {
                // Ambiguous exact matches.
                return nil;
            }
            exact = app;
            continue;
        }
        // Fuzzy: minimum length on BOTH sides and whole-word
        // containment. A short repo name ("app", "ios", "x")
        // is a substring of half the installed list; binding
        // it to the sole fuzzy hit attached updates to the
        // wrong app. Exact matches above stay allowed at
        // any length.
        if (target.length < 4) {
            continue;
        }
        NSArray<NSString *> *nameTokens = entry[@"nameTokens"];
        NSArray<NSString *> *lastTokens = entry[@"lastTokens"];
        BOOL nameHit = name.length >= 4 &&
            ([self tokens:nameTokens containRun:targetTokens] ||
             [self tokens:targetTokens containRun:nameTokens]);
        BOOL lastHit = last.length >= 4 &&
            ([self tokens:lastTokens containRun:targetTokens] ||
             [self tokens:targetTokens containRun:lastTokens]);
        if (nameHit || lastHit) {
            [fuzzy addObject:app];
        }
    }
    if (exact) {
        return exact.bundleIdentifier;
    }
    NSMutableSet *ids = [NSMutableSet set];
    for (LCInstalledApp *app in fuzzy) {
        [ids addObject:app.bundleIdentifier.lowercaseString];
    }
    if (ids.count == 1) {
        return fuzzy.firstObject.bundleIdentifier;
    }
    return nil;
}

#pragma mark - Matching

- (void)refreshAllWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    // A forced (manual / source-change) refresh is a real check, so
    // the next automatic one is a full auto-check interval later.
    LCUpdaterAutoCheckMarkChecked(LCUpdaterAutoCheckLegApps);
    [self refreshWithMode:LCUpdaterRefreshModeForced completion:completion];
}

- (void)refreshAllSettledWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    [self refreshAllSettledAttemptsLeft:3
                              startedAt:[NSDate date]
                             completion:completion];
}

- (void)refreshAllSettledAttemptsLeft:(NSUInteger)attemptsLeft
                            startedAt:(NSDate *)startedAt
                           completion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    __weak typeof(self) weakSelf = self;
    [self refreshAllWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterService *service = weakSelf;
        if (!service) {
            if (completion) { completion(snapshot); }
            return;
        }
        LCUpdaterSnapshot *latest = service.latestSnapshot;
        BOOL settled = LCUpdaterRefreshResultSettled(
            snapshot != nil && snapshot == latest,
            service.refreshInFlight,
            snapshot.stateGeneration,
            [service stateGeneration]);
        NSTimeInterval elapsed =
            [[NSDate date] timeIntervalSinceDate:startedAt];
        if (!LCUpdaterRefreshSettledShouldRejoin(
                settled, attemptsLeft, elapsed)) {
            if (!settled) {
                LCLogWarn(@"Settled refresh fallback after "
                          @"%.0fs (attemptsLeft=%lu, "
                          @"refreshInFlight=%d)",
                          elapsed, (unsigned long)attemptsLeft,
                          service.refreshInFlight);
            }
            if (completion) { completion(latest ?: snapshot); }
            return;
        }
        LCLogInfo(@"Settled refresh rejoin after %.0fs "
                  @"(attemptsLeft=%lu, refreshInFlight=%d)",
                  elapsed, (unsigned long)attemptsLeft,
                  service.refreshInFlight);
        // Early-released base (or a publish a state change
        // already moved past): re-join instead of handing
        // the caller stale data to plan/spin down from.
        // Bounded so continuous state changes cannot hold
        // the caller forever; the fallback above then
        // delivers the freshest published snapshot.
        [service refreshAllSettledAttemptsLeft:attemptsLeft - 1
                                     startedAt:startedAt
                                    completion:completion];
    }];
}

- (void)refreshAllIfNeededWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    [self refreshWithMode:LCUpdaterRefreshModeIfNeeded completion:completion];
}

- (void)refreshCacheOnlyWithCompletion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    [self refreshWithMode:LCUpdaterRefreshModeCacheOnly completion:completion];
}

/// Single entry point for all policies. A stronger request that arrives
/// while a weaker build is running schedules one more build instead of
/// handing the caller the weaker result; a weaker request simply joins
/// the waiters of the build already running. A state change (toggle /
/// ignore / unlock) during a build likewise schedules a rebuild: the
/// running build was classified from the old state.
- (void)refreshWithMode:(LCUpdaterRefreshMode)mode
             completion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    dispatch_async(_refreshStateQueue, ^{
        if (completion) {
            // Record the state generation at arrival: a waiter
            // that arrived after a state change (toggle /
            // ignore / unlock) must not be early-released by
            // a build classified from before that change,
            // however strong that build's mode is.
            [self->_refreshWaiters addObject:@{
                @"mode": @(mode),
                @"generation": @([self stateGeneration]),
                @"block": [completion copy],
            }];
        }
        if (self->_refreshing) {
            // A stronger request schedules a rebuild; so does any
            // request arriving after a state change (toggle /
            // ignore / unlock) the running build predates — joining
            // that build would hand back a snapshot classified from
            // the old disabled/ignored sets. The pending rebuild
            // runs at least as strong as the build it replaces.
            BOOL stale = [self stateGeneration] !=
                self->_refreshingGeneration;
            LCUpdaterRefreshMode needed = stale
                ? MAX(mode, self->_refreshingMode) : mode;
            if ((stale || mode > self->_refreshingMode) &&
                (!self->_hasPendingMode || needed > self->_pendingMode)) {
                self->_pendingMode = needed;
                self->_hasPendingMode = YES;
            }
            return;
        }
        self->_refreshing = YES;
        self.refreshInFlight = YES;
        self->_refreshingMode = mode;
        self->_refreshingGeneration = [self stateGeneration];
        self->_hasPendingMode = NO;
        [self runBuildMode:mode];
    });
}

- (void)runBuildMode:(LCUpdaterRefreshMode)mode {
    // Called on _refreshStateQueue; capture the generation
    // this build is classified from, plus the published
    // base identity + publish sequence it started from.
    NSUInteger generation = _refreshingGeneration;
    __block LCUpdaterSnapshot *baseSnapshot = nil;
    __block NSUInteger baseSequence = 0;
    @synchronized (_persistLock) {
        baseSnapshot = self.latestSnapshot;
        baseSequence = _publishSequence;
    }
    __block LCUpdaterSnapshot *ownPartial = nil;
    __block NSDate *lastPartialAt = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        void (^progress)(LCUpdaterSnapshot *) =
            ^(LCUpdaterSnapshot *partial) {
            // Throttle/coalesce: at most one partial per 2s
            // (700ms partials reloaded every page ~1.4x/sec
            // through a refresh, eating scroll frames; the
            // first partial still lands immediately and the
            // final publish is never throttled). A partial
            // whose display signature matches the snapshot
            // already showing is skipped outright — pages
            // would dedupe it after paying the broadcast.
            NSDate *now = [NSDate date];
            @synchronized (self->_persistLock) {
                if (lastPartialAt &&
                    [now timeIntervalSinceDate:lastPartialAt] < 2.0) {
                    return;
                }
                if (generation != self->_stateGeneration) { return; }
                if (self.latestSnapshot != baseSnapshot &&
                    self.latestSnapshot != ownPartial) { return; }
                NSString *showingSignature =
                    (ownPartial ?: baseSnapshot).displaySignature;
                if (partial.displaySignature.length &&
                    [partial.displaySignature
                        isEqualToString:showingSignature]) {
                    return;
                }
                lastPartialAt = now;
                ownPartial = partial;
                [self publishSnapshot:partial];
            }
        };
        NSDate *buildStartedAt = [NSDate date];
        LCUpdaterSnapshot *snapshot = mode == LCUpdaterRefreshModeCacheOnly
            ? [self buildCacheOnlySnapshot]
            : [self buildSnapshotForced:mode == LCUpdaterRefreshModeForced
                               progress:progress];
        LCLogInfo(@"Refresh build mode=%ld took %.1fs "
                  @"(json=%lu github=%lu library=%lu)",
                  (long)mode,
                  [[NSDate date]
                      timeIntervalSinceDate:buildStartedAt],
                  (unsigned long)snapshot.jsonStatuses.count,
                  (unsigned long)snapshot.gitHubStatuses.count,
                  (unsigned long)snapshot.library.count);
        // Publish atomically on the main queue under
        // _persistLock, exactly like the single-source
        // merge: check + assign as one step. Checking the
        // generation on the refresh queue and assigning
        // later on main left a window where a single-source
        // merge (or a restore's refresh) published a newer
        // snapshot and this build then overwrote it with
        // per-source data fetched before that merge.
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL canPublish = NO;
            BOOL newerPublished = NO;
            LCUpdaterSnapshot *latestAtCheck = nil;
            @synchronized (self->_persistLock) {
                BOOL ownLatest = self.latestSnapshot == baseSnapshot ||
                    (ownPartial && self.latestSnapshot == ownPartial);
                canPublish = LCUpdaterFullRefreshCanPublish(
                    ownLatest,
                    ownLatest ? self->_publishSequence : baseSequence,
                    self->_publishSequence,
                    generation, self->_stateGeneration);
                newerPublished = !ownLatest;
                latestAtCheck = self.latestSnapshot;
                if (canPublish) {
                    [self publishSnapshot:snapshot];
                }
            }
            if (canPublish &&
                mode != LCUpdaterRefreshModeCacheOnly) {
                // Seed pending follow baselines from the
                // fetched snapshot at publication: manual /
                // single-source / post-unlock refreshes do
                // not evaluate, and a later cache-only
                // foreground rebuild would overwrite this
                // snapshot's fetched provenance before any
                // evaluation could seed from it.
                LCUpdaterSeedPendingFollowBaselinesFromSnapshot(
                    snapshot);
            }
            // What waiters receive if this build ends the
            // refresh (published, or the stale-rebuild cap
            // below). A build discarded only because the
            // state generation moved (toggle / ignore /
            // unlock during the build) still holds the
            // freshest fetched data, while latestSnapshot
            // may predate that change — or be nil on cold
            // start, which completions must never receive
            // (nonnull; a nil apply wipes Browse and drops
            // the Sources spinner completion). So the
            // discarded build itself is the fallback, unless
            // a snapshot classified from at least this
            // build's generation published over the base
            // while building, which wins instead (an older-
            // generation publish is staler than this build).
            __block LCUpdaterSnapshot *published = canPublish
                ? snapshot
                : (newerPublished && latestAtCheck &&
                   latestAtCheck.stateGeneration >= generation
                       ? latestAtCheck : snapshot);
            // Early release (stale-rebuild branch below)
            // hands satisfied waiters the published base —
            // latestAtCheck, whether that is still the base
            // this build started from or a newer publish —
            // never the discarded pre-change build: applying
            // or badging the discarded snapshot regressed
            // pages to its stale classification and stopped
            // spinners on data the rebuild was about to
            // replace. The rebuild's publish broadcast
            // corrects every page. Cold start with nothing
            // published yet is the one exception: completions
            // are nonnull, so the discarded build is handed
            // over for spinner/flag clearing only, and
            // guarded apply/badge (snapshot == latest)
            // refuse to show it.
            LCUpdaterSnapshot *earlyRelease =
                latestAtCheck ?: snapshot;
            dispatch_async(self->_refreshStateQueue, ^{
                if (!canPublish && self->_staleRebuilds < 3) {
                    // State changed while building, or a
                    // newer snapshot published over the base:
                    // do not publish this stale build;
                    // rebuild at least as strong instead.
                    // Capped so continuous changes cannot
                    // starve waiters — at the cap the waiters
                    // get `published` above: a newer snapshot
                    // that landed during the build if there is
                    // one, otherwise this last discarded
                    // build, never a stale-or-nil
                    // latestSnapshot.
                    // Release waiters this build already
                    // satisfies (mode and generation, the same
                    // predicate as the normal release below)
                    // with `earlyRelease` (the published base,
                    // never the discarded build) instead of
                    // holding them through every rebuild: three stale
                    // rebuilds held even satisfied callers for
                    // ~300 s, spinners included. Only
                    // unsatisfied waiters stay held for the
                    // rebuild. Removal happens here on the
                    // refresh queue — the only queue that
                    // mutates _refreshWaiters — before the
                    // main-queue dispatch, so each completion
                    // still fires exactly once.
                    self->_staleRebuilds++;
                    NSMutableArray *ready = [NSMutableArray array];
                    NSMutableArray *held = [NSMutableArray array];
                    for (NSDictionary *waiter in self->_refreshWaiters) {
                        if ([waiter[@"mode"] integerValue] <= mode &&
                            [waiter[@"generation"] unsignedIntegerValue] <=
                                generation) {
                            [ready addObject:waiter[@"block"]];
                        } else { [held addObject:waiter]; }
                    }
                    [self->_refreshWaiters setArray:held];
                    if (ready.count) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            for (void (^block)(LCUpdaterSnapshot *) in ready) {
                                block(earlyRelease);
                            }
                        });
                    }
                    LCUpdaterRefreshMode pending =
                        self->_hasPendingMode
                            ? MAX(self->_pendingMode, mode)
                            : mode;
                    // The rebuild must satisfy every held
                    // waiter, not just the pending mode a
                    // stronger arrival scheduled.
                    for (NSDictionary *waiter in held) {
                        pending = (LCUpdaterRefreshMode)MAX(
                            pending,
                            [waiter[@"mode"] integerValue]);
                    }
                    self->_hasPendingMode = NO;
                    self->_refreshing = YES;
                    self.refreshInFlight = YES;
                    self->_refreshingMode = pending;
                    self->_refreshingGeneration =
                        [self stateGeneration];
                    [self runBuildMode:pending];
                    return;
                }
                self->_staleRebuilds = 0;
                if (!canPublish && published == snapshot) {
                    // Cap hit with the discarded build as
                    // fallback: publish it only when the
                    // published snapshot is still the base
                    // this build started from, so
                    // latestSnapshot matches what waiters
                    // receive (and is non-nil after a cold
                    // start). Its generation stamp still
                    // predates the state change, so guarded
                    // merges keep rejecting it as a base. If
                    // anything else published over the base
                    // meanwhile — a single-source merge, a
                    // restore's refresh, even one stamped
                    // with an older generation — that
                    // snapshot wins and is handed out
                    // instead: overwriting it with this
                    // discarded build would resurrect
                    // pre-merge source data. No baseline
                    // seeding: classification may predate
                    // the toggle/ignore that discarded it.
                    @synchronized (self->_persistLock) {
                        if (self.latestSnapshot == baseSnapshot ||
                            (ownPartial &&
                             self.latestSnapshot == ownPartial)) {
                            [self publishSnapshot:snapshot];
                        } else {
                            published = self.latestSnapshot;
                        }
                    }
                }
                // Release waiters this build satisfies even if a
                // stronger pending rebuild follows; holding them
                // let repeated stronger requests starve the
                // original caller (pull-to-refresh spinner).
                // Satisfies means mode AND generation: a waiter
                // that arrived after a state change this build
                // predates (waiter generation > build
                // generation) is held for the pending rebuild
                // its arrival scheduled, not handed this
                // build's pre-change snapshot — except at the
                // stale-rebuild cap with no pending rebuild,
                // where the defensive release below hands it
                // the fallback rather than stranding it.
                NSMutableArray *ready = [NSMutableArray array];
                NSMutableArray *held = [NSMutableArray array];
                for (NSDictionary *waiter in self->_refreshWaiters) {
                    if ([waiter[@"mode"] integerValue] <= mode &&
                        [waiter[@"generation"] unsignedIntegerValue] <=
                            generation) {
                        [ready addObject:waiter[@"block"]];
                    } else { [held addObject:waiter]; }
                }
                [self->_refreshWaiters setArray:held];
                if (ready.count) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        for (void (^block)(LCUpdaterSnapshot *) in ready) {
                            block(published);
                        }
                    });
                }
                self->_refreshing = NO;
                self.refreshInFlight = self->_hasPendingMode;
                if (self->_hasPendingMode) {
                    LCUpdaterRefreshMode pending =
                        self->_pendingMode;
                    self->_hasPendingMode = NO;
                    self->_refreshing = YES;
                    self.refreshInFlight = YES;
                    self->_refreshingMode = pending;
                    self->_refreshingGeneration =
                        [self stateGeneration];
                    [self runBuildMode:pending];
                    return;
                }
                // Defensive: never strand a held completion.
                // With no pending rebuild there is nothing
                // fresher coming (held here means the stale-
                // rebuild cap was hit), so release with
                // `published` — the newer snapshot that
                // landed during the build, or the last
                // discarded build as fallback; never nil
                // and never a pre-change latestSnapshot.
                NSMutableArray *waiters = [NSMutableArray array];
                for (NSDictionary *waiter in self->_refreshWaiters) {
                    [waiters addObject:waiter[@"block"]];
                }
                [self->_refreshWaiters removeAllObjects];
                if (waiters.count) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        for (void (^block)(LCUpdaterSnapshot *) in waiters) {
                            block(published);
                        }
                    });
                }
            });
        });
    });
}

/// Cache-only snapshot: installed apps are rescanned (that is what an
/// install changes), source data comes from the on-disk caches or, when
/// a cache file is missing/unusable, the previous snapshot's status —
/// retained even if it carries an error. No network, whatever the TTL
/// (TTL=0 included) and however stale the cache is.
- (LCUpdaterSnapshot *)buildCacheOnlySnapshot {
    NSUInteger generation = [self stateGeneration];
    NSArray<LCInstalledApp *> *installed = [self scanInstalledApps];
    NSDictionary<NSString *, LCSourceStatus *> *previous =
        [self statusMapForSnapshot:self.latestSnapshot];
    NSMutableArray<LCSourceApp *> *library = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *jsonStatuses = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *gitHubStatuses = [NSMutableArray array];
    for (NSURL *url in [self jsonSourceURLs]) {
        if (![self isJSONSourceEnabled:url]) {
            [jsonStatuses addObject:[self disabledStatusForJSONURL:url]];
            continue;
        }
        LCSourceStatus *status = [self cachedStatusForJSONSource:url];
        if (status && ![self cachedStatus:status
                      usableForJSONSource:url]) {
            status = nil;
        }
        // Previous-status candidate, guarded like the full
        // build: a status fetched under the old UDID (or
        // before redeem, or after authorization removal)
        // must never be resurrected as the current result
        // just because the disk cache missed.
        LCSourceStatus *prior =
            previous[LCUpdaterCanonicalArchiveURLString(url)
                         ?: @""];
        if (prior && ![self cachedStatus:prior
                    usableForJSONSource:url]) {
            prior = nil;
        }
        // Prefer the previous status when it is newer than
        // the disk cache (its lastRefresh vs the cache
        // mtime): the disk read used to win unconditionally
        // whenever a cache file existed, regressing a
        // fresher in-memory success/failure to older disk
        // data on every cache-only rebuild.
        BOOL statusIsFresh = status != nil;
        if (prior &&
            (!status ||
             LCUpdaterCacheOnlyPrefersPrevious(
                 prior.lastRefresh, status.lastRefresh))) {
            status = prior;
            statusIsFresh = NO;
        }
        if (!status) {
            // Neither disk cache nor previous snapshot has
            // this enabled source: list a placeholder
            // instead of dropping it (a dropped source
            // vanished from Sources/Browse counts and read
            // as "not configured"). Stored health still
            // shows; lastRefresh stays nil so the next
            // content load retries instead of treating the
            // placeholder as loaded.
            status = [[LCSourceStatus alloc] init];
            status.url = url;
            status.name = url.host.length ? url.host
                : LCLocalized(@"JSON Source");
            status.isGitHub = NO;
            status.apps = @[];
            status.appCount = 0;
            status.usedCache = NO;
            status.payloadSuccessfullyFetched = NO;
            [self applyStoredHealthToStatus:status];
            statusIsFresh = YES;
        }
        // A status built fresh from the disk cache (or the
        // placeholder) is not shared with any published
        // snapshot: reuse it as-is instead of shallow-
        // copying every status on every cache-only
        // rebuild. Only the previous-snapshot fallback
        // needs the copy, so the published snapshot never
        // changes under the UI.
        if (!statusIsFresh) {
            status = [status shallowCopy];
        }
        status.enabled = YES;
        [jsonStatuses addObject:status];
        [library addObjectsFromArray:status.apps];
    }
    for (LCGitHubRepo *repo in [self gitHubRepos]) {
        if (![self isGitHubSourceEnabled:repo.fullName]) {
            [gitHubStatuses addObject:[self disabledStatusForGitHubRepo:repo]];
            continue;
        }
        LCSourceStatus *status = [self cachedStatusForGitHubRepo:repo installed:installed];
        LCSourceStatus *prior =
            previous[LCUpdaterGitHubSourceKey(repo.fullName) ?: @""];
        // Newer previous status beats older disk cache,
        // like the JSON path above.
        BOOL statusIsFresh = status != nil;
        if (prior &&
            (!status ||
             LCUpdaterCacheOnlyPrefersPrevious(
                 prior.lastRefresh, status.lastRefresh))) {
            status = prior;
            statusIsFresh = NO;
        }
        if (!status) {
            // Placeholder, like the JSON path: an enabled
            // repo with no cache and no previous status is
            // listed, not dropped.
            status = [[LCSourceStatus alloc] init];
            [self prepareStatus:status forGitHubRepo:repo];
            status.apps = @[];
            status.appCount = 0;
            status.usedCache = NO;
            status.payloadSuccessfullyFetched = NO;
            [self applyStoredHealthToStatus:status];
            statusIsFresh = YES;
        }
        if (!statusIsFresh) {
            status = [status shallowCopy];
        }
        status.enabled = YES;
        [gitHubStatuses addObject:status];
        [library addObjectsFromArray:status.apps];
    }
    [jsonStatuses sortUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    [gitHubStatuses sortUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    [library sortUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    LCUpdaterSnapshot *snapshot = [[LCUpdaterSnapshot alloc] init];
    snapshot.installedApps = installed;
    snapshot.library = library;
    snapshot.jsonStatuses = jsonStatuses;
    snapshot.gitHubStatuses = gitHubStatuses;
    // Source data did not refresh: refreshedAt is the
    // newest cache time behind this snapshot (status
    // lastRefresh is the cache mtime for disk reads, the
    // fetch time for a previous-status fallback), never
    // now — a fabricated now read as fresh for a whole
    // TTL and hid partial failures from Browse's retry.
    // No dated status means nil, not a claimed refresh.
    NSDate *latestCache = nil;
    for (LCSourceStatus *status in
         [jsonStatuses arrayByAddingObjectsFromArray:gitHubStatuses]) {
        if (status.enabled && status.lastRefresh &&
            (!latestCache ||
             [status.lastRefresh compare:latestCache] ==
                 NSOrderedDescending)) {
            latestCache = status.lastRefresh;
        }
    }
    snapshot.refreshedAt = latestCache;
    snapshot.stateGeneration = generation;
    [self fillMatchesForSnapshot:snapshot installed:installed library:library];
    // Seal on the build queue (cache-only), before publish.
    LCUpdaterSealSnapshotDisplaySignature(snapshot);
    return snapshot;
}


#pragma mark - Matching (shared by full + single-source refresh)

- (void)fillMatchesForSnapshot:(LCUpdaterSnapshot *)snapshot
                        installed:(NSArray<LCInstalledApp *> *)installed
                          library:(NSArray<LCSourceApp *> *)library {
    NSMutableArray<LCAppUpdateMatch *> *updates = [NSMutableArray array];
    NSMutableArray<LCAppUpdateMatch *> *upToDate = [NSMutableArray array];
    NSMutableArray<LCInstalledApp *> *unmatched = [NSMutableArray array];
    // Indexes: bundleID (lowercase) -> listings, target
    // source key -> first listing / all JSON listings.
    // Order preserved (library order) so results identical
    // to the previous linear scans.
    NSMutableDictionary<NSString *, NSMutableArray<LCSourceApp *> *>
        *byBundle = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, LCSourceApp *> *firstBySourceKey =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<LCSourceApp *> *>
        *jsonBySourceKey = [NSMutableDictionary dictionary];
    for (LCSourceApp *sourceApp in library) {
        if (sourceApp.bundleIdentifier.length) {
            NSString *k = sourceApp.bundleIdentifier.lowercaseString;
            if (!byBundle[k]) { byBundle[k] = [NSMutableArray array]; }
            [byBundle[k] addObject:sourceApp];
        }
        NSString *sk = LCUpdaterTargetSourceKeyForSourceApp(sourceApp);
        if (sk.length) {
            if (!firstBySourceKey[sk]) { firstBySourceKey[sk] = sourceApp; }
            if (!sourceApp.isGitHub) {
                if (!jsonBySourceKey[sk]) {
                    jsonBySourceKey[sk] = [NSMutableArray array];
                }
                [jsonBySourceKey[sk] addObject:sourceApp];
            }
        }
    }

    // Bindings + ignored stores, sanitized ONCE for the
    // whole fill: appBindingForBundleIdentifier: and
    // ignoredEntryForBundleIdentifier: each re-sanitize
    // (and possibly rewrite) the entire store per call,
    // so per-app calls made every fill — including every
    // 0.7 s progressive partial publish — O(installed x
    // store). One snapshot is also self-consistent: a
    // binding/ignore change mid-fill bumps the state
    // generation and discards this build anyway, instead
    // of applying to only the apps after the change.
    NSDictionary<NSString *, NSDictionary *> *bindings =
        [self appBindingsSnapshot];
    NSDictionary<NSString *, NSDictionary *> *ignoredApps =
        [self ignoredApps];
    // Library-order index map, built lazily once: building
    // it inside the installed loop made alias evidence
    // O(installed x library) when many apps carry aliases.
    NSMutableDictionary<NSValue *, NSNumber *> *libraryIndex = nil;
    // Per-fill caches, all bounded by the installed set
    // (evidence by an explicit cap): alias lookups re-read
    // and re-scan the alias store per call, bound
    // resolution scanned the library, and exact-asset
    // candidate construction re-canonicalized every
    // version URL — each repeated for every clone sharing
    // a bundle ID and on every progressive partial fill.
    // One fill is one consistent snapshot (a mid-fill
    // binding/alias change bumps the generation and
    // discards the build), so caching within it cannot
    // change verdicts.
    NSDictionary *boundIndex = nil;
    NSMutableDictionary<NSString *, id> *boundCache =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableDictionary *>
        *aliasCache = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSArray *> *evidenceCache =
        [NSMutableDictionary dictionary];
    for (LCInstalledApp *app in installed) {
        NSMutableArray<LCSourceApp *> *matches = [NSMutableArray array];
        // Attribution priority (#32): a manual binding wins;
        // otherwise the freshest proven origin (auto binding
        // vs release alias, by boundAt/recordedAt) wins; a
        // plain bundle-ID declaration is weakest — a fork
        // declaring the correct bundle must not override the
        // source the installed app provably came from, and a
        // stale auto binding must not override a newer alias.
        // Bundle-ID matches (merged across sources) apply only
        // when no binding/alias attribution resolves.
        BOOL boundDerived = NO;
        NSString *bundleKey = LCTrimmedBundleIdentifier(
            LCSafeString(app.bundleIdentifier)).lowercaseString;
        NSDictionary *binding = bundleKey.length
            ? LCSafeDictionary(bindings[bundleKey]) : nil;
        BOOL manualBinding = binding &&
            !LCUpdaterBindingIsAuto(binding);
        // Alias evidence: most-recent GitHub alias, plus the
        // freshest JSON listing whose exact asset was
        // proven-installed (a JSON source key alone is shared
        // by every listing and never reverse-matches).
        NSMutableDictionary *aliasEntry = aliasCache[bundleKey];
        if (!aliasEntry) {
            NSTimeInterval recordedAt = 0;
            NSString *mostRecent =
                LCUpdaterInstalledReleaseAliasMostRecentSourceKeyWithRecordedAt(
                    app.bundleIdentifier, &recordedAt);
            aliasEntry = [@{
                @"mostRecent": mostRecent ?: [NSNull null],
                @"recordedAt": @(recordedAt),
            } mutableCopy];
            if (bundleKey.length) {
                aliasCache[bundleKey] = aliasEntry;
            }
        }
        NSTimeInterval aliasRecordedAt =
            [aliasEntry[@"recordedAt"] doubleValue];
        NSString *aliasSourceKey =
            [aliasEntry[@"mostRecent"] isKindOfClass:
                 [NSString class]]
                ? aliasEntry[@"mostRecent"] : nil;
        LCSourceApp *aliasApp = nil;
        if (aliasSourceKey.length) {
            aliasApp = firstBySourceKey[aliasSourceKey];
        }
        if (!manualBinding) {
            NSArray<NSString *> *aliasSourceKeys =
                aliasEntry[@"sourceKeys"];
            if (!aliasSourceKeys) {
                aliasSourceKeys =
                    LCUpdaterInstalledReleaseAliasSourceKeys(
                        app.bundleIdentifier) ?: @[];
                aliasEntry[@"sourceKeys"] = aliasSourceKeys;
            }
            NSMutableSet<NSString *> *jsonAliasSources =
                [NSMutableSet set];
            for (NSString *source in aliasSourceKeys) {
                if (![source hasPrefix:@"gh:"]) {
                    [jsonAliasSources addObject:source];
                }
            }
            if (jsonAliasSources.count) {
                // One exact-asset evidence scan over every
                // JSON listing/version: ranking (recordedAt,
                // then source key) is policy, shared with the
                // detail page, so a fresher JSON alias beats
                // an older GitHub alias and vice versa, and
                // the exact proven listing wins over another
                // listing sharing the source.
                NSString *evidenceKey =
                    [[jsonAliasSources.allObjects
                        sortedArrayUsingSelector:
                            @selector(compare:)]
                        componentsJoinedByString:@"\n"];
                NSArray *cachedEvidence =
                    evidenceCache[evidenceKey];
                NSMutableArray<NSDictionary *> *candidates =
                    cachedEvidence
                        ? cachedEvidence[0]
                        : [NSMutableArray array];
                NSMutableArray<LCSourceApp *> *candidateApps =
                    cachedEvidence
                        ? cachedEvidence[1]
                        : [NSMutableArray array];
                NSMutableArray<LCSourceApp *> *jsonCandidates =
                    [NSMutableArray array];
                if (!cachedEvidence) {
                for (NSString *k in jsonAliasSources) {
                    [jsonCandidates addObjectsFromArray:
                        jsonBySourceKey[k] ?: @[]];
                }
                // Restore library order for identical ranking.
                // Index map first: indexOfObject inside the
                // comparator was O(C log C x L).
                if (!libraryIndex) {
                    libraryIndex = [NSMutableDictionary dictionary];
                    [library enumerateObjectsUsingBlock:
                        ^(LCSourceApp *entry, NSUInteger idx,
                          __unused BOOL *stop) {
                        libraryIndex[[NSValue valueWithPointer:
                            (__bridge void *)entry]] = @(idx);
                    }];
                }
                [jsonCandidates sortUsingComparator:
                    ^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
                        NSUInteger ia = [libraryIndex[
                            [NSValue valueWithPointer:
                                (__bridge void *)a]]
                            unsignedIntegerValue];
                        NSUInteger ib = [libraryIndex[
                            [NSValue valueWithPointer:
                                (__bridge void *)b]]
                            unsignedIntegerValue];
                        return ia < ib ? NSOrderedAscending
                            : ia > ib ? NSOrderedDescending
                                      : NSOrderedSame;
                    }];
                for (LCSourceApp *sourceApp in jsonCandidates) {
                    NSString *sourceKey =
                        LCUpdaterTargetSourceKeyForSourceApp(sourceApp);
                    for (LCSourceVersion *version in
                         sourceApp.versions ?: @[]) {
                        if (!version.downloadURL) continue;
                        LCUpdaterDownloadURLPolicyResult *policy =
                            LCUpdaterEvaluateArchiveDownloadURL(
                                version.downloadURL,
                                version.sourceURL ?:
                                    sourceApp.sourceURL,
                                sourceApp.isGitHub);
                        NSString *assetKey =
                            LCUpdaterCanonicalArchiveURLString(
                                policy.resolvedURL ?:
                                    version.downloadURL);
                        if (!assetKey.length ||
                            !version.version.length) {
                            continue;
                        }
                        [candidates addObject:@{
                            @"sourceKey": sourceKey,
                            @"declaredVersion": version.version,
                            @"declaredBuild":
                                version.buildVersion ?: @"",
                            @"assetKey": assetKey,
                        }];
                        [candidateApps addObject:sourceApp];
                    }
                }
                if (evidenceCache.count < 256) {
                    evidenceCache[evidenceKey] =
                        @[candidates, candidateApps];
                }
                }
                NSDictionary *evidence =
                    LCUpdaterInstalledReleaseAliasExactAssetEvidence(
                        app.bundleIdentifier, candidates);
                if (evidence) {
                    NSTimeInterval at =
                        [evidence[@"recordedAt"] doubleValue];
                    NSString *sourceKey = evidence[@"sourceKey"];
                    BOOL wins = !aliasApp || at > aliasRecordedAt ||
                        (at == aliasRecordedAt &&
                         [sourceKey compare:aliasSourceKey] ==
                             NSOrderedAscending);
                    if (wins) {
                        aliasApp = candidateApps[
                            [evidence[@"index"]
                                unsignedIntegerValue]];
                        aliasSourceKey = sourceKey;
                        aliasRecordedAt = at;
                    }
                }
            }
        }
        BOOL preferAlias = aliasApp &&
            LCUpdaterAttributionPrefersAlias(
                binding, aliasSourceKey, aliasRecordedAt);
        if (binding && !preferAlias) {
            // Indexed + cached per bundle key (the binding
            // itself comes from the per-fill snapshot, so
            // the bundle key identifies it within the fill).
            id cachedBound = boundCache[bundleKey];
            LCSourceApp *bound = nil;
            if (cachedBound) {
                bound = [cachedBound isKindOfClass:
                             [LCSourceApp class]]
                    ? cachedBound : nil;
            } else {
                if (!boundIndex) {
                    boundIndex = [self
                        boundSourceIndexForLibrary:library];
                }
                bound = [self
                    boundSourceAppForInstalledApp:app
                                      withBinding:binding
                                            index:boundIndex];
                if (bundleKey.length &&
                    boundCache.count < 2048) {
                    boundCache[bundleKey] =
                        bound ?: [NSNull null];
                }
            }
            if (bound) {
                [matches addObject:bound];
                boundDerived = YES;
            }
        }
        if (matches.count == 0 && aliasApp &&
            (preferAlias || !binding ||
             LCUpdaterBindingIsAuto(binding))) {
            // Auto binding whose source is gone falls back to
            // alias evidence; a manual binding to a gone
            // source falls back to bundle-ID only.
            [matches addObject:aliasApp];
            boundDerived = YES;
        }
        if (matches.count == 0 && app.bundleIdentifier.length) {
            [matches addObjectsFromArray:
                byBundle[app.bundleIdentifier.lowercaseString] ?: @[]];
        }
        if (matches.count == 0 && manualBinding) {
            // Bound but no installable listing: the bound repo
            // has no .ipa/.tipa in its Releases (applyGitHub-
            // Releases yields zero apps, so it never enters the
            // library) or the bound JSON source is gone. That
            // is NOT unmatched — synthesize a version-less
            // bound match so list/detail/Manage all show
            // Linked + No installable version instead of
            // No matching source, and the app leaves the
            // Unmatched filter. Auto bindings stay unmatched
            // (stale attribution, alias/bundle fallback above).
            LCSourceApp *placeholder = [[LCSourceApp alloc] init];
            NSString *repo = LCSafeString(binding[@"repo"]);
            BOOL github = [binding[@"kind"] isEqualToString:@"github"];
            placeholder.name = LCSafeString(binding[@"appName"]).length
                ? binding[@"appName"] : app.displayName;
            placeholder.bundleIdentifier = app.bundleIdentifier;
            placeholder.versions = @[];
            placeholder.isGitHub = github;
            placeholder.gitHubFullName = github ? repo : nil;
            placeholder.sourceName =
                LCSafeString(binding[@"sourceName"]).length
                    ? binding[@"sourceName"]
                    : (github
                        ? [NSString stringWithFormat:@"GitHub · %@", repo]
                        : LCSafeString(binding[@"url"]));
            placeholder.sourceURL = github && repo.length
                ? [NSURL URLWithString:
                      [@"https://github.com/"
                          stringByAppendingString:repo]]
                : [NSURL URLWithString:
                      LCSafeString(binding[@"url"]) ?: @""];
            [matches addObject:placeholder];
            boundDerived = YES;
        }
        if (matches.count == 0) {
            [unmatched addObject:app];
            continue;
        }
        NSMutableArray<LCSourceVersion *> *allVersions = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        for (LCSourceApp *sourceApp in matches) {
            for (LCSourceVersion *version in sourceApp.versions) {
                NSString *key = [NSString stringWithFormat:@"%@|%@|%@|%@",
                                 version.version ?: @"",
                                 version.buildVersion ?: @"",
                                 LCUpdaterCanonicalArchiveURLString(version.downloadURL) ?: @"",
                                 LCUpdaterCanonicalArchiveURLString(sourceApp.sourceURL) ?: @""];
                if ([seen containsObject:key]) {
                    continue;
                }
                [seen addObject:key];
                [allVersions addObject:version];
            }
        }
        [allVersions sortUsingComparator:^NSComparisonResult(LCSourceVersion *a, LCSourceVersion *b) {
            return LCCompareSourceVersionsDescending(a, b);
        }];
        NSMutableArray<LCUpdaterTargetSource *> *targetSources = [NSMutableArray array];
        for (LCSourceApp *sourceApp in matches) {
            [targetSources addObject:LCUpdaterTargetSourceFromSourceApp(sourceApp)];
        }
        LCUpdaterTargetResolution *resolution =
            LCUpdaterResolveAggregateTargetForInstalledBundle(targetSources, app.bundleIdentifier, app.version, app.buildVersion);
        LCSourceVersion *bestLatest =
            [resolution.targetCandidate.originalVersion isKindOfClass:[LCSourceVersion class]]
            ? (LCSourceVersion *)resolution.targetCandidate.originalVersion
            : allVersions.firstObject;
        LCUpdaterAggregateDisplay *metadata =
            LCUpdaterSynthesizeAggregateDisplay(resolution, app.displayName, app.bundleIdentifier);
        LCSourceApp *display = [[LCSourceApp alloc] init];
        display.name = metadata.name;
        display.bundleIdentifier = metadata.bundleIdentifier;
        display.developerName = metadata.developerName;
        display.iconURL = metadata.iconURL;
        display.subtitle = metadata.subtitle;
        display.appDescription = metadata.appDescription;
        display.versions = allVersions;
        display.latestVersion = bestLatest;
        display.sourceName = metadata.sourceName;
        display.sourceURL = metadata.sourceURL;
        display.isGitHub = metadata.isGitHub;
        display.gitHubFullName = metadata.gitHubFullName;
        // Preserve the locked-source identity through aggregate
        // synthesis: when no matched source offers a download and
        // one is locked (paid), the display app and the match must
        // still know which real source to unlock, or the installed
        // detail page has no Unlock path at all. Prefer the
        // resolution's target source, else the first locked match
        // with no downloadable version.
        LCSourceApp *lockedApp = nil;
        if (!resolution.hasAllowedDownload) {
            id targetOriginal = resolution.targetSource.originalSource;
            NSMutableArray<LCSourceApp *> *ordered =
                [NSMutableArray array];
            if ([targetOriginal isKindOfClass:[LCSourceApp class]]) {
                [ordered addObject:targetOriginal];
            }
            [ordered addObjectsFromArray:matches];
            for (LCSourceApp *candidate in ordered) {
                if (!candidate.locked) {
                    continue;
                }
                BOOL downloadable = NO;
                for (LCSourceVersion *version in candidate.versions) {
                    if (version.downloadURL &&
                        !version.downloadRejected) {
                        downloadable = YES;
                        break;
                    }
                }
                if (!downloadable) { lockedApp = candidate; break; }
            }
        }
        if (lockedApp) {
            display.locked = YES;
            display.unlockURL = lockedApp.unlockURL;
            display.payURL = lockedApp.payURL;
        }

        LCAppUpdateMatch *match = [[LCAppUpdateMatch alloc] init];
        match.lockedSourceApp = lockedApp;
        match.installed = app;
        match.sourceApp = display;
        match.allVersions = allVersions;
        match.bound = boundDerived;
        match.targetResolution = resolution;
        match.hasUpdate = resolution.hasUpdate;
        // Per-app ignore: any version, however new, stays ignored
        // until the user restores the app. Snapshot lookup,
        // not ignoredEntryForBundleIdentifier: per match.
        match.ignored = bundleKey.length &&
            ignoredApps[bundleKey] != nil;
        if (resolution.hasUpdate) {
            [updates addObject:match];
        } else {
            [upToDate addObject:match];
        }
    }
    snapshot.updates = updates;
    snapshot.upToDate = upToDate;
    snapshot.unmatchedApps = unmatched;
    // Badge/Updates-filter count excludes ignored targets; the
    // matches themselves stay in `updates` for All/detail.
    NSUInteger visibleUpdates = 0;
    for (LCAppUpdateMatch *match in updates) {
        if (!match.ignored) {
            visibleUpdates++;
        }
    }
    snapshot.updateCount = visibleUpdates;
}

- (BOOL)statusIsFresh:(LCSourceStatus *)status {
    if (!status || status.errorMessage.length || !status.lastRefresh) {
        return NO;
    }
    // Future lastRefresh (future cache mtime / clock skew)
    // clamps to age 0: fresh for one TTL from now, never
    // fresh at TTL 0 on a negative age.
    NSTimeInterval age = MAX(0,
        [[NSDate date] timeIntervalSinceDate:status.lastRefresh]);
    return age < LCUpdaterSourceCacheTTL();
}

/// Previous statuses keyed by source identity, so an unchanged source can be
/// reused instead of re-fetched.
- (NSDictionary<NSString *, LCSourceStatus *> *)statusMapForSnapshot:(LCUpdaterSnapshot *)snapshot {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    for (LCSourceStatus *status in snapshot.jsonStatuses) {
        NSString *key = LCUpdaterCanonicalArchiveURLString(status.url);
        if (key.length) {
            map[key] = status;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses) {
        NSString *key = LCUpdaterGitHubSourceKey(status.gitHubFullName);
        if (key.length) {
            map[key] = status;
        }
    }
    return map;
}

/// Degraded copy of a previous/cached status standing in for
/// a fetch that timed out: apps kept, but provenance must not
/// claim this build fetched anything — payloadSuccessfullyFetched
/// NO (follow baselines must not seed from it), usedCache YES,
/// and the timeout as the structured error, replacing whatever
/// error (or clean bill) the status carried before. The
/// published snapshot's status is never mutated: shallow copy.
- (LCSourceStatus *)timeoutFallbackStatusFromStatus:(LCSourceStatus *)status {
    LCSourceStatus *fallback = [status shallowCopy];
    fallback.enabled = YES;
    fallback.apps = status.apps ?: @[];
    fallback.appCount = fallback.apps.count;
    fallback.usedCache = YES;
    fallback.payloadSuccessfullyFetched = NO;
    [self setErrorForStatus:fallback
                      error:nil
                 messageKey:@"Source refresh timed out"];
    return fallback;
}

/// `forced` = the user asked for a refresh: every source is re-fetched.
/// Otherwise a source younger than the Settings TTL is taken from the
/// previous snapshot, then from its (shared) cache file, and only then
/// fetched. 1.5.16.
- (LCUpdaterSnapshot *)buildSnapshotForced:(BOOL)forced
    progress:(void (^ _Nullable)(LCUpdaterSnapshot *partial))progress {
    NSUInteger generation = [self stateGeneration];
    NSArray<LCInstalledApp *> *installed = [self scanInstalledApps];
    NSArray<NSURL *> *jsonURLs = [self jsonSourceURLs];
    NSArray<LCGitHubRepo *> *repos = [self gitHubRepos];
    NSDictionary<NSString *, LCSourceStatus *> *previous = [self statusMapForSnapshot:self.latestSnapshot];

    NSMutableArray<LCSourceApp *> *library = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *jsonStatuses = [NSMutableArray array];
    NSMutableArray<LCSourceStatus *> *gitHubStatuses = [NSMutableArray array];
    NSObject *lock = [[NSObject alloc] init];
    // Progressive publish: completed sources fresh, pending
    // sources keep previous data (never dropped).
    __block NSDate *lastEmitAt = nil;
    void (^emitPartial)(void) = ^{
        if (!progress) { return; }
        @synchronized (lock) {
            NSDate *now = [NSDate date];
            if (lastEmitAt &&
                [now timeIntervalSinceDate:lastEmitAt] < 2.0) {
                return;
            }
            lastEmitAt = now;
        }
        NSMutableArray *js, *gs, *lib;
        @synchronized (lock) {
            js = [jsonStatuses mutableCopy];
            gs = [gitHubStatuses mutableCopy];
            lib = [library mutableCopy];
        }
        NSMutableSet *present = [NSMutableSet set];
        for (LCSourceStatus *s in js) {
            NSString *k = LCUpdaterCanonicalArchiveURLString(s.url);
            if (k.length) { [present addObject:k]; }
        }
        for (NSURL *url in jsonURLs) {
            if (![self isJSONSourceEnabled:url]) { continue; }
            NSString *k = LCUpdaterCanonicalArchiveURLString(url) ?: @"";
            if ([present containsObject:k]) { continue; }
            LCSourceStatus *prev = previous[k];
            if (prev) {
                [js addObject:prev];
                [lib addObjectsFromArray:prev.apps ?: @[]];
            }
        }
        [present removeAllObjects];
        for (LCSourceStatus *s in gs) {
            NSString *k = LCUpdaterGitHubSourceKey(s.gitHubFullName);
            if (k.length) { [present addObject:k]; }
        }
        for (LCGitHubRepo *repo in repos) {
            if (![self isGitHubSourceEnabled:repo.fullName]) { continue; }
            NSString *k = LCUpdaterGitHubSourceKey(repo.fullName) ?: @"";
            if ([present containsObject:k]) { continue; }
            LCSourceStatus *prev = previous[k];
            if (prev) {
                [gs addObject:prev];
                [lib addObjectsFromArray:prev.apps ?: @[]];
            }
        }
        NSComparator byName = ^NSComparisonResult(id a, id b) {
            return [[a name] localizedStandardCompare:[b name]];
        };
        [js sortUsingComparator:byName];
        [gs sortUsingComparator:byName];
        [lib sortUsingComparator:byName];
        LCUpdaterSnapshot *partial = [[LCUpdaterSnapshot alloc] init];
        partial.installedApps = installed;
        partial.library = lib;
        partial.jsonStatuses = js;
        partial.gitHubStatuses = gs;
        partial.refreshedAt = [self honestRefreshedAtForStatuses:
            [js arrayByAddingObjectsFromArray:gs]];
        partial.stateGeneration = generation;
        [self fillMatchesForSnapshot:partial
                           installed:installed library:lib];
        // Seal each progressive partial before handing it
        // to progress (which publishes): the main thread
        // dedupes by the seal instead of rehashing.
        LCUpdaterSealSnapshotDisplaySignature(partial);
        progress(partial);
    };

    dispatch_group_t group = dispatch_group_create();
    // Cap concurrent source fetches: each blocks a thread on a
    // semaphore inside sendRequest, so unbounded sources mean
    // unbounded threads. The semaphore is service-shared, not
    // per-build: a build that hits the bounded wait below
    // leaves late finishers still fetching, and a per-build
    // semaphore let the next build add six more on top of
    // them, compounding across repeated timeouts. No fetch
    // path re-acquires a slot while holding one (loads never
    // start a build), so sharing cannot self-deadlock.
    dispatch_semaphore_t fetchSlots = _fetchSlots;
    // The fetch deadline starts when collection finishes
    // (below), not here: collecting jobs parses every fresh
    // cache serially, and starting the 75 s clock before
    // that let a many-source build spend its fetch window
    // on cache parsing and time out sources that never got
    // dispatched. Job blocks read the deadline through this
    // __block capture; it is assigned once, before dispatch.
    __block NSDate *fetchDeadline = nil;
    // Fetch jobs are collected, not enqueued in configured
    // order: with a 6-slot cap and a 75 s deadline, tail
    // sources started last every build, timed out queued,
    // and repeated the cycle forever (GitHub sources, all
    // enqueued after every JSON source, starved first).
    // Jobs enqueue oldest-lastRefresh first within each
    // kind — a source that timed out keeps its old
    // lastRefresh, so it goes first next build — and the
    // two kinds interleave, so neither kind monopolizes
    // the early slots.
    NSMutableArray<NSDictionary *> *jsonJobs =
        [NSMutableArray array];
    NSMutableArray<NSDictionary *> *gitHubJobs =
        [NSMutableArray array];

    for (NSURL *url in jsonURLs) {
        if (![self isJSONSourceEnabled:url]) {
            // Disabled: listed for re-enabling, never fetched, no
            // apps in browse/matching/badge.
            [jsonStatuses addObject:[self disabledStatusForJSONURL:url]];
            continue;
        }
        if (!forced) {
            LCSourceStatus *cached = previous[LCUpdaterCanonicalArchiveURLString(url) ?: @""];
            if (cached && ![self cachedStatus:cached
                          usableForJSONSource:url]) {
                // Unlock state changed since that status was
                // fetched — redeemed (locked payload must not
                // pose as post-unlock), UDID changed (old UDID's
                // payload must not resurrect), or authorization
                // removed — however fresh it is, it is not
                // reusable for the fetch as it would run now.
                cached = nil;
            }
            if (cached &&
                !LCUpdaterCachedStatusReusableForIfNeeded(
                    cached.errorMessage.length > 0,
                    cached.usedCache, cached.lastFailureAt,
                    cached.lastSuccessAt)) {
                // Error / cache-fallback / failure-newer-
                // than-success: due a retry now. Reusing it
                // (its failure-time lastRefresh is inside
                // the TTL) defeated the stale retry until
                // the TTL expired.
                cached = nil;
            }
            if (![self statusIsFresh:cached]) {
                NSURL *cacheURL = [self cacheFileURLForJSONSource:url];
                cached = [self cacheIsFresh:cacheURL] ? [self cachedStatusForJSONSource:url] : nil;
                if (cached && ![self cachedStatus:cached
                              usableForJSONSource:url]) {
                    cached = nil;
                }
                if (cached &&
                    !LCUpdaterCachedStatusReusableForIfNeeded(
                        cached.errorMessage.length > 0,
                        cached.usedCache, cached.lastFailureAt,
                        cached.lastSuccessAt)) {
                    // Fresh cache file, but stored health
                    // says the last attempt failed after the
                    // cache was written: fetch (the loader
                    // still falls back to this cache).
                    cached = nil;
                }
            }
            if (cached) {
                @synchronized (lock) {
                    [jsonStatuses addObject:cached];
                    [library addObjectsFromArray:cached.apps];
                }
                continue;
            }
        }
        NSDate *jsonJobDate =
            previous[LCUpdaterCanonicalArchiveURLString(url) ?: @""]
                .lastRefresh ?:
            [self modificationDateOfFileAtURL:
                [self cacheFileURLForJSONSource:url]] ?:
            [NSDate distantPast];
        // The dispatcher owns the fetch slot and passes
        // this job's actual start time: fetchStart is when
        // the fetch began, not when the build collected it,
        // so the cache/health stamp rules compare against
        // the right instant for a job dispatched late.
        void (^jsonJob)(NSDate *) = ^(NSDate *fetchStart) {
            LCSourceStatus *status = [[LCSourceStatus alloc] init];
            NSArray<LCSourceApp *> *apps = [self loadJSONSource:url
                                                         status:status
                                                     forcedUDID:nil
                                                       deadline:fetchDeadline
                                                     fetchStart:fetchStart];
            @synchronized (lock) {
                [jsonStatuses addObject:status];
                [library addObjectsFromArray:apps];
            }
            emitPartial();
        };
        [jsonJobs addObject:@{
            @"date": jsonJobDate, @"block": jsonJob,
        }];
    }
    for (LCGitHubRepo *repo in repos) {
        if (![self isGitHubSourceEnabled:repo.fullName]) {
            [gitHubStatuses addObject:[self disabledStatusForGitHubRepo:repo]];
            continue;
        }
        if (!forced) {
            NSString *key = LCUpdaterGitHubSourceKey(repo.fullName) ?: @"";
            LCSourceStatus *cached = previous[key];
            if (cached &&
                !LCUpdaterCachedStatusReusableForIfNeeded(
                    cached.errorMessage.length > 0,
                    cached.usedCache, cached.lastFailureAt,
                    cached.lastSuccessAt)) {
                // Due a retry now, like the JSON path.
                cached = nil;
            }
            if (![self statusIsFresh:cached]) {
                NSURL *cacheURL = [self cacheFileURLForGitHubRepo:repo];
                cached = [self cacheIsFresh:cacheURL] ? [self cachedStatusForGitHubRepo:repo installed:installed] : nil;
                if (cached &&
                    !LCUpdaterCachedStatusReusableForIfNeeded(
                        cached.errorMessage.length > 0,
                        cached.usedCache, cached.lastFailureAt,
                        cached.lastSuccessAt)) {
                    cached = nil;
                }
            }
            if (cached) {
                @synchronized (lock) {
                    [gitHubStatuses addObject:cached];
                    [library addObjectsFromArray:cached.apps];
                }
                continue;
            }
        }
        NSDate *gitHubJobDate =
            previous[LCUpdaterGitHubSourceKey(repo.fullName) ?: @""]
                .lastRefresh ?:
            [self modificationDateOfFileAtURL:
                [self cacheFileURLForGitHubRepo:repo]] ?:
            [NSDate distantPast];
        void (^gitHubJob)(NSDate *) = ^(NSDate *fetchStart) {
            LCSourceStatus *status = [[LCSourceStatus alloc] init];
            NSArray<LCSourceApp *> *apps = [self loadGitHubRepo:repo
                                                      installed:installed
                                                         status:status
                                                       deadline:fetchDeadline
                                                     fetchStart:fetchStart];
            @synchronized (lock) {
                [gitHubStatuses addObject:status];
                [library addObjectsFromArray:apps];
            }
            emitPartial();
        };
        [gitHubJobs addObject:@{
            @"date": gitHubJobDate, @"block": gitHubJob,
        }];
    }
    NSComparator oldestFirst =
        ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [a[@"date"] compare:b[@"date"]];
        };
    [jsonJobs sortUsingComparator:oldestFirst];
    [gitHubJobs sortUsingComparator:oldestFirst];
    NSMutableArray *jobs = [NSMutableArray array];
    for (NSUInteger i = 0;
         i < MAX(jsonJobs.count, gitHubJobs.count); i++) {
        if (i < jsonJobs.count) {
            [jobs addObject:jsonJobs[i][@"block"]];
        }
        if (i < gitHubJobs.count) {
            [jobs addObject:gitHubJobs[i][@"block"]];
        }
    }
    // Collection done: the 75 s fetch window starts now,
    // at first dispatch, not before the serial fresh-cache
    // parse above.
    fetchDeadline = [[NSDate date]
        dateByAddingTimeInterval:kSourceFetchDeadlineInterval];
    // Bounded dispatcher: at most cap jobs in flight,
    // refilled as each finishes. Queued jobs stay in this
    // array — they are NOT enqueued on the global queue
    // blocking on the fetch semaphore, which parked one
    // global-queue thread per configured source and let a
    // dead build's queued jobs sit ahead of the next
    // build's fetches. The dispatcher itself acquires each
    // shared slot (try-wait, never blocking): when zombie
    // or single-source fetches hold every slot it retries
    // on a timer until the deadline, then drops the rest
    // of the queue instead of running it late. The group
    // is entered for every job up front so the bounded
    // wait below cannot return early while jobs are still
    // queued behind held slots; dropped jobs leave it.
    for (NSUInteger i = 0; i < jobs.count; i++) {
        dispatch_group_enter(group);
    }
    dispatch_queue_t dispatcher = dispatch_queue_create(
        "com.lcappupdater.fetch-dispatch", DISPATCH_QUEUE_SERIAL);
    __block NSUInteger nextJob = 0;
    __block NSUInteger inFlight = 0;
    __block BOOL retryScheduled = NO;
    __block void (^refill)(void) = nil;
    refill = ^{
        if (fetchDeadline.timeIntervalSinceNow <= 0) {
            while (nextJob < jobs.count) {
                nextJob++;
                dispatch_group_leave(group);
            }
            if (inFlight == 0) {
                refill = nil;
            }
            return;
        }
        NSUInteger want = LCUpdaterFetchDispatchCount(
            jobs.count - nextJob, inFlight,
            kSourceFetchConcurrencyCap);
        while (want > 0) {
            if (dispatch_semaphore_wait(fetchSlots,
                    DISPATCH_TIME_NOW) != 0) {
                break;
            }
            void (^job)(NSDate *) = jobs[nextJob++];
            inFlight++;
            want--;
            dispatch_async(dispatch_get_global_queue(
                QOS_CLASS_USER_INITIATED, 0), ^{
                job([NSDate date]);
                dispatch_semaphore_signal(fetchSlots);
                dispatch_group_leave(group);
                dispatch_async(dispatcher, ^{
                    inFlight--;
                    if (refill) {
                        refill();
                    }
                });
            });
        }
        if (nextJob < jobs.count &&
            inFlight < kSourceFetchConcurrencyCap &&
            !retryScheduled) {
            // Slots are held outside this build (zombies,
            // single-source/unlock): poll for a free slot
            // instead of parking a thread on the semaphore.
            retryScheduled = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                (int64_t)(0.25 * NSEC_PER_SEC)), dispatcher, ^{
                retryScheduled = NO;
                if (refill) {
                    refill();
                }
            });
        }
        if (nextJob >= jobs.count && inFlight == 0) {
            refill = nil;
        }
    };
    dispatch_async(dispatcher, ^{
        if (refill) {
            refill();
        }
    });
    // Bounded wait: 75 s covers two request-timeout waves at
    // the 6-fetch cap; 180 s read as a stuck spinner. Missing
    // sources are filled from previous/cache or an explicit
    // timeout status, never dropped (that left Sources on
    // All (0) / "Sources are empty" despite configured
    // sources). Late finishers append to pre-copy arrays.
    NSTimeInterval remaining =
        fetchDeadline.timeIntervalSinceNow;
    dispatch_group_wait(group,
        dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(MAX(remaining, 0) * NSEC_PER_SEC)));
    @synchronized (lock) {
        jsonStatuses = [jsonStatuses mutableCopy];
        gitHubStatuses = [gitHubStatuses mutableCopy];
        library = [library mutableCopy];
    }
    {
        NSMutableSet<NSString *> *present = [NSMutableSet set];
        for (LCSourceStatus *status in jsonStatuses) {
            NSString *key = LCUpdaterCanonicalArchiveURLString(status.url);
            if (key.length) { [present addObject:key]; }
        }
        for (NSURL *url in jsonURLs) {
            if (![self isJSONSourceEnabled:url]) { continue; }
            NSString *key = LCUpdaterCanonicalArchiveURLString(url) ?: @"";
            if ([present containsObject:key]) { continue; }
            // An empty or disabled previous status is a
            // placeholder, not data: it must fall through to
            // the disk cache instead of posing as this
            // source's (empty, error-free) result while a
            // usable cache sits on disk. Only a previous
            // status actually carrying apps is a candidate,
            // and a disabled one only after the cache misses.
            LCSourceStatus *previousStatus = previous[key];
            if (previousStatus &&
                ![self cachedStatus:previousStatus usableForJSONSource:url]) {
                previousStatus = nil;
            }
            LCSourceStatus *fallback =
                (previousStatus.enabled && previousStatus.apps.count)
                    ? previousStatus : nil;
            if (!fallback) {
                fallback = [self cachedStatusForJSONSource:url];
                if (fallback && ![self cachedStatus:fallback usableForJSONSource:url]) { fallback = nil; }
            }
            if (!fallback && previousStatus.apps.count) {
                fallback = previousStatus;
            }
            if (fallback) {
                fallback = [self timeoutFallbackStatusFromStatus:fallback];
                [jsonStatuses addObject:fallback];
                [library addObjectsFromArray:fallback.apps];
            } else {
                LCSourceStatus *status = [[LCSourceStatus alloc] init];
                status.url = url;
                status.name = url.host.length ? url.host : LCLocalized(@"JSON Source");
                status.isGitHub = NO;
                status.enabled = YES;
                status.apps = @[];
                status.appCount = 0;
                status.usedCache = NO;
                status.payloadSuccessfullyFetched = NO;
                [self setErrorForStatus:status
                                  error:nil
                             messageKey:@"Source refresh timed out"];
                [jsonStatuses addObject:status];
            }
        }
        [present removeAllObjects];
        for (LCSourceStatus *status in gitHubStatuses) {
            NSString *key = LCUpdaterGitHubSourceKey(status.gitHubFullName);
            if (key.length) { [present addObject:key]; }
        }
        for (LCGitHubRepo *repo in repos) {
            if (![self isGitHubSourceEnabled:repo.fullName]) { continue; }
            NSString *key = LCUpdaterGitHubSourceKey(repo.fullName) ?: @"";
            if ([present containsObject:key]) { continue; }
            // Same placeholder rule as JSON above: an empty
            // or disabled previous status falls through to
            // the disk cache; a disabled status carrying apps
            // is only the last resort after a cache miss.
            LCSourceStatus *previousStatus = previous[key];
            LCSourceStatus *fallback =
                (previousStatus.enabled && previousStatus.apps.count)
                    ? previousStatus : nil;
            if (!fallback) {
                fallback = [self cachedStatusForGitHubRepo:repo
                                                 installed:installed];
            }
            if (!fallback && previousStatus.apps.count) {
                fallback = previousStatus;
            }
            if (fallback) {
                fallback = [self timeoutFallbackStatusFromStatus:fallback];
                [gitHubStatuses addObject:fallback];
                [library addObjectsFromArray:fallback.apps];
            } else {
                LCSourceStatus *status = [[LCSourceStatus alloc] init];
                [self prepareStatus:status forGitHubRepo:repo];
                status.enabled = YES;
                status.apps = @[];
                status.appCount = 0;
                status.usedCache = NO;
                status.payloadSuccessfullyFetched = NO;
                [self setErrorForStatus:status
                                  error:nil
                             messageKey:@"Source refresh timed out"];
                [gitHubStatuses addObject:status];
            }
        }
    }

    [jsonStatuses sortUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    [gitHubStatuses sortUsingComparator:^NSComparisonResult(LCSourceStatus *a, LCSourceStatus *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    [library sortUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
        return [a.name localizedStandardCompare:b.name];
    }];

    // "Last refreshed" is the newest lastSuccessAt among
    // sources whose payload was successfully fetched —
    // not assembly time, not a cache mtime, not a failure
    // time, and nil (never a fabricated now) when no
    // source in this snapshot was actually fetched.
    LCUpdaterSnapshot *snapshot = [[LCUpdaterSnapshot alloc] init];
    snapshot.installedApps = installed;
    snapshot.library = library;
    snapshot.jsonStatuses = jsonStatuses;
    snapshot.gitHubStatuses = gitHubStatuses;
    snapshot.refreshedAt = [self honestRefreshedAtForStatuses:
        [jsonStatuses arrayByAddingObjectsFromArray:
            gitHubStatuses]];
    snapshot.stateGeneration = generation;
    [self fillMatchesForSnapshot:snapshot installed:installed library:library];
    // Seal the full-build final on the build queue.
    LCUpdaterSealSnapshotDisplaySignature(snapshot);
    return snapshot;
}


#pragma mark - Single-source refresh / preview / token check

- (BOOL)status:(LCSourceStatus *)a matchesStatus:(LCSourceStatus *)b {
    if (!a || !b) { return NO; }
    if (a.isGitHub || b.isGitHub) {
        return a.isGitHub == b.isGitHub &&
            [a.gitHubFullName caseInsensitiveCompare:b.gitHubFullName ?: @""] == NSOrderedSame;
    }
    NSString *aKey = LCUpdaterCanonicalJSONSourceKey(a.url.absoluteString);
    NSString *bKey = LCUpdaterCanonicalJSONSourceKey(b.url.absoluteString);
    if (aKey.length && bKey.length) {
        return [aKey isEqualToString:bKey];
    }
    return [a.url.absoluteString isEqualToString:b.url.absoluteString ?: @""];
}

- (void)refreshSingleSourceWithStatus:(LCSourceStatus *)status
                           completion:(void (^)(LCUpdaterSnapshot *snapshot))completion {
    if (!status) {
        [self refreshAllWithCompletion:completion];
        return;
    }
    // Coalesce per source: concurrent callers for the
    // same source (Retry taps, detail + list, post-unlock
    // + manual) share the one load already in flight
    // instead of each spending a fetch slot and racing
    // the same cache/health writes. Joiners' completions
    // all fire with the shared result; the entry is
    // drained by finish() before any completion runs, so
    // a completion that re-requests the same source
    // starts a fresh load instead of joining a dead one.
    NSString *key = nil;
    if (status.isGitHub) {
        if (status.gitHubFullName.length) {
            key = [@"github:" stringByAppendingString:
                status.gitHubFullName.lowercaseString];
        }
    } else {
        NSString *identity =
            LCUpdaterCanonicalJSONSourceKey(
                status.url.absoluteString) ?:
            status.url.absoluteString;
        if (identity.length) {
            key = [@"json:" stringByAppendingString:identity];
        }
    }
    NSMutableArray *waiters = nil;
    if (key) {
        @synchronized (_persistLock) {
            waiters = _singleSourceRefreshWaiters[key];
            if (waiters) {
                if (completion) {
                    [waiters addObject:[completion copy]];
                }
                return;
            }
            waiters = [NSMutableArray array];
            if (completion) {
                [waiters addObject:[completion copy]];
            }
            _singleSourceRefreshWaiters[key] = waiters;
        }
    }
    [self runSingleSourceRefreshWithStatus:status
                               completions:waiters ?:
            (completion ? @[[completion copy]] : @[])
                             coalescingKey:key];
}

- (void)runSingleSourceRefreshWithStatus:(LCSourceStatus *)status
                             completions:(NSArray *)completions
                           coalescingKey:(NSString *)key {
    __block BOOL finished = NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Drain the coalescing entry and fan the result
        // out to every joined caller, exactly once.
        // Runs on the main queue on both paths (publish
        // below, refreshAll completion), like the single
        // completion it replaces.
        void (^finish)(LCUpdaterSnapshot *) =
            ^(LCUpdaterSnapshot *snapshot) {
            NSArray *waiters = nil;
            @synchronized (self->_persistLock) {
                if (finished) {
                    return;
                }
                finished = YES;
                if (key) {
                    waiters = [self->_singleSourceRefreshWaiters[key]
                        copy];
                    [self->_singleSourceRefreshWaiters
                        removeObjectForKey:key];
                }
            }
            for (void (^block)(LCUpdaterSnapshot *) in
                 waiters ?: completions) {
                block(snapshot);
            }
        };
        // Full-refresh fallback: the coalescing entry
        // stays registered until the full refresh lands,
        // so callers arriving meanwhile join and share
        // its (forced, includes this source) result
        // instead of starting a competing single load.
        void (^fallbackToFullRefresh)(void) = ^{
            // Settled: an early-released base would finish
            // the retry (spinner down, Retry re-enabled)
            // while the rebuild that actually re-fetches
            // this source is still running.
            [self refreshAllSettledWithCompletion:
                ^(LCUpdaterSnapshot *snapshot) {
                    finish(snapshot);
                }];
        };
        LCUpdaterSnapshot *base = self.latestSnapshot;
        NSUInteger generationAtCapture = [self stateGeneration];
        if (!base) {
            // Nothing to merge into yet: a full refresh is the honest fallback.
            fallbackToFullRefresh();
            return;
        }
        // The merge below is only valid while `base` is still
        // the published snapshot and the base's own generation
        // stamp, the capture generation and the current
        // generation all agree. A restore (or any
        // toggle/ignore/unlock) landing before capture may
        // leave a stale base still published (no newer
        // snapshot yet), and one landing during the load
        // publishes a newer snapshot; merging into the
        // captured base either way would resurrect the
        // pre-change snapshot. Checked immediately (fail
        // fast, before spending the load), before merging
        // (the merge mutates shared status objects) and again
        // before publishing; any failure falls back to a
        // full refresh, which rebuilds from current state.
        BOOL (^mergeCanPublish)(void) = ^BOOL {
            return LCUpdaterSingleSourceMergeCanPublish(
                self.latestSnapshot == base,
                base.stateGeneration,
                generationAtCapture, [self stateGeneration]);
        };
        if (!mergeCanPublish()) {
            fallbackToFullRefresh();
            return;
        }
        NSArray<LCInstalledApp *> *installed = base.installedApps.count ? base.installedApps : [self scanInstalledApps];
        LCSourceStatus *fresh = [[LCSourceStatus alloc] init];
        NSArray<LCSourceApp *> *apps = @[];
        // Slot- and deadline-bound like a build job: this
        // load used to run with a nil deadline outside the
        // shared fetch cap, so a slow retry finishing after
        // a newer build fetched the same source overwrote
        // its cache/health/marker as a zombie, and repeated
        // retries queued unbounded fetches. fetchStart is
        // stamped before the slot wait so the stamp rules
        // also cover state recorded while queued.
        NSDate *fetchStart = [NSDate date];
        NSDate *fetchDeadline = [fetchStart
            dateByAddingTimeInterval:kSourceFetchDeadlineInterval];
        BOOL slotAcquired = NO;
        if (![self isSourceEnabled:status]) {
            fresh = status.isGitHub
                ? [self disabledStatusForGitHubRepo:
                      [[LCGitHubRepo alloc] init]]
                : [self disabledStatusForJSONURL:status.url];
            // Preserve the tile icon the disabled placeholder
            // cannot know (JSON source icon / GitHub avatar):
            // replacing the status dropped it until the next
            // enabled fetch.
            fresh.iconURL = status.iconURL;
            if (status.isGitHub) {
                // Preserve identity the placeholder repo cannot know.
                fresh.name = status.name;
                fresh.url = status.url;
                fresh.gitHubFullName = status.gitHubFullName;
                fresh.boundBundleIdentifier = status.boundBundleIdentifier;
                fresh.hasTweakReleaseAssets =
                    [self storedHasTweakAssetsForGitHubFullName:
                        status.gitHubFullName];
                // Health only resolves once gitHubFullName
                // is set: disabledStatusForGitHubRepo: ran
                // applyStoredHealthToStatus: against the
                // placeholder repo's empty health key, so
                // stored success/failure times were lost.
                // Re-apply, then re-clear the failure state
                // a disabled source must not carry.
                [self applyStoredHealthToStatus:fresh];
                fresh.errorMessage = nil;
                fresh.error = nil;
                fresh.errorMessageKey = nil;
                fresh.errorMessageArguments = nil;
                fresh.usedCache = NO;
                fresh.payloadSuccessfullyFetched = NO;
            }
        } else if (status.isGitHub) {
            LCGitHubRepo *repo = nil;
            for (LCGitHubRepo *item in [self gitHubRepos]) {
                if ([item.fullName caseInsensitiveCompare:status.gitHubFullName ?: @""] == NSOrderedSame) { repo = item; break; }
            }
            if (!repo) { fallbackToFullRefresh(); return; }
            slotAcquired =
                [self acquireFetchSlotUntilDeadline:fetchDeadline];
            if (!slotAcquired) {
                // Queued behind zombies past the deadline:
                // a full refresh (bounded dispatcher) is the
                // honest fallback, never a late zombie load.
                fallbackToFullRefresh();
                return;
            }
            apps = [self loadGitHubRepo:repo installed:installed
                                 status:fresh
                               deadline:fetchDeadline
                             fetchStart:fetchStart];
        } else if (status.url) {
            slotAcquired =
                [self acquireFetchSlotUntilDeadline:fetchDeadline];
            if (!slotAcquired) {
                fallbackToFullRefresh();
                return;
            }
            apps = [self loadJSONSource:status.url status:fresh
                             forcedUDID:nil
                               deadline:fetchDeadline
                             fetchStart:fetchStart];
        } else {
            fallbackToFullRefresh();
            return;
        }
        if (slotAcquired) {
            [self releaseFetchSlot];
        }
        (void)apps;
        if (!status.isGitHub && status.url &&
            ![self cachedStatus:fresh usableForJSONSource:status.url]) {
            // UDID/authorization changed while loading: the
            // fresh status is the old UDID's payload and must
            // not merge into the published snapshot.
            fallbackToFullRefresh();
            return;
        }
        if (!mergeCanPublish()) {
            fallbackToFullRefresh();
            return;
        }
        // Merge the freshly loaded status into a copy of the latest snapshot.
        NSMutableArray<LCSourceStatus *> *json = [base.jsonStatuses mutableCopy] ?: [NSMutableArray array];
        NSMutableArray<LCSourceStatus *> *github = [base.gitHubStatuses mutableCopy] ?: [NSMutableArray array];
        BOOL replaced = NO;
        for (NSUInteger i = 0; i < json.count; i++) {
            if ([self status:json[i] matchesStatus:status]) { json[i] = fresh; replaced = YES; break; }
        }
        if (!replaced) {
            for (NSUInteger i = 0; i < github.count; i++) {
                if ([self status:github[i] matchesStatus:status]) { github[i] = fresh; replaced = YES; break; }
            }
        }
        if (!replaced) { fallbackToFullRefresh(); return; }
        // The loops below mutate enabled/error on every status;
        // copy them first so the published base snapshot never
        // changes under the UI (fresh is already ours).
        for (NSUInteger i = 0; i < json.count; i++) {
            if (json[i] != fresh) { json[i] = [json[i] shallowCopy]; }
        }
        for (NSUInteger i = 0; i < github.count; i++) {
            if (github[i] != fresh) { github[i] = [github[i] shallowCopy]; }
        }
        NSMutableArray<LCSourceApp *> *library = [NSMutableArray array];
        for (LCSourceStatus *s in json) {
            if ([self isSourceEnabled:s]) {
                s.enabled = YES;
                [library addObjectsFromArray:s.apps ?: @[]];
            } else {
                s.enabled = NO;
                // Match disabledStatusForJSONURL: a disabled
                // source carries no apps. Leaving the base
                // snapshot's apps/appCount on the status
                // kept its count (and listings) visible in
                // Sources even though the library excluded
                // them.
                s.apps = @[];
                s.appCount = 0;
                s.errorMessage = nil;
                s.error = nil;
                s.errorMessageKey = nil;
                s.errorMessageArguments = nil;
                s.usedCache = NO;
                s.payloadSuccessfullyFetched = NO;
            }
        }
        for (LCSourceStatus *s in github) {
            if ([self isSourceEnabled:s]) {
                s.enabled = YES;
                [library addObjectsFromArray:s.apps ?: @[]];
            } else {
                s.enabled = NO;
                s.apps = @[];
                s.appCount = 0;
                s.errorMessage = nil;
                s.error = nil;
                s.errorMessageKey = nil;
                s.errorMessageArguments = nil;
                s.usedCache = NO;
                s.payloadSuccessfullyFetched = NO;
            }
        }
        [library sortUsingComparator:^NSComparisonResult(LCSourceApp *a, LCSourceApp *b) {
            return [a.name localizedStandardCompare:b.name];
        }];
        LCUpdaterSnapshot *snapshot = [[LCUpdaterSnapshot alloc] init];
        snapshot.installedApps = installed;
        snapshot.library = library;
        snapshot.jsonStatuses = json;
        snapshot.gitHubStatuses = github;
        // Same honesty rule as a full build: newest
        // lastSuccessAt among payloadSuccessfullyFetched
        // statuses (this reload, or an earlier fetch the
        // base still carries), nil when none — a failed
        // reload must not stamp the snapshot refreshed now.
        snapshot.refreshedAt =
            [self honestRefreshedAtForStatuses:
                [json arrayByAddingObjectsFromArray:github]];
        // A merge into the base snapshot is only as fresh as
        // the base for every other source: keep its stamp so
        // a pre-restore base cannot pose as post-restore.
        snapshot.stateGeneration = base.stateGeneration;
        [self fillMatchesForSnapshot:snapshot installed:installed library:library];
        // Seal on this background queue, before the main-
        // queue publish below — never on main.
        LCUpdaterSealSnapshotDisplaySignature(snapshot);
        // Final check + assign must be atomic against a
        // config restore (and every other generation bump).
        // Checking here on this background queue and assigning
        // afterwards left a window: restore bumps the
        // generation on the main queue, its refresh publishes
        // the post-restore snapshot and clears the deferred-
        // evaluation gate, and only then did this stale merge
        // assign over it — resurrecting the pre-restore
        // snapshot, delivering it to the completion, and
        // seeding/evaluating from it with the gate already
        // cleared. So publish on the main queue (restore runs
        // there: this block either runs wholly before it, and
        // the restore's refresh supersedes the merge, or
        // wholly after it, and the generation recheck below
        // fails), holding _persistLock across check + assign
        // so a generation bump from any thread is likewise
        // serialized against the pair (bumpStateGeneration
        // takes the same lock; @synchronized is recursive for
        // the stateGeneration read inside mergeCanPublish).
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL canPublish = NO;
            @synchronized (self->_persistLock) {
                canPublish = mergeCanPublish();
                if (canPublish) {
                    [self publishSnapshot:snapshot];
                }
            }
            if (!canPublish) {
                // A newer snapshot (or a state change) landed
                // while merging: do not publish over it, do
                // not seed from it, and do not deliver it —
                // the completion gets the full refresh's
                // current-state snapshot instead.
                fallbackToFullRefresh();
                return;
            }
            // Same publication seeding as a full refresh: the
            // post-unlock refresh lands here, and it must seed
            // pending baselines from the fetched payload even
            // though it never evaluates.
            LCUpdaterSeedPendingFollowBaselinesFromSnapshot(snapshot);
            finish(snapshot);
        });
    });
}

- (void)checkGitHubTokenWithCompletion:(void (^)(BOOL valid, NSString * _Nullable login, NSInteger remaining, NSInteger limit, NSDate * _Nullable resetDate, NSError * _Nullable error))completion {
    void (^done)(BOOL, NSString *, NSInteger, NSInteger, NSDate *, NSError *) = ^(BOOL valid, NSString *login, NSInteger remaining, NSInteger limit, NSDate *reset, NSError *error) {
        if (completion) { dispatch_async(dispatch_get_main_queue(), ^{ completion(valid, login, remaining, limit, reset, error); }); }
    };
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *token = [self gitHubToken];
        NSMutableDictionary *headers = [@{@"Accept": @"application/vnd.github+json", @"X-GitHub-Api-Version": @"2022-11-28"} mutableCopy];
        if (token.length) { headers[@"Authorization"] = [NSString stringWithFormat:@"Bearer %@", token]; }
        // /rate_limit works with and without a token and reports the real quota.
        NSHTTPURLResponse *rateResponse = nil; NSError *rateError = nil;
        NSData *rateData = [self fetchURL:[NSURL URLWithString:@"https://api.github.com/rate_limit"]
                                   headers:headers response:&rateResponse error:&rateError];
        NSInteger remaining = -1, limit = -1; NSDate *reset = nil;
        BOOL rateParsed = NO;
        if (rateData.length && rateResponse.statusCode == 200) {
            NSDictionary *rate = LCSafeDictionary(LCSafeDictionary(LCParseJSONDataBounded(rateData, nil, nil))[@"rate"]);
            // A 200 without a rate object is not GitHub
            // answering (captive portal / proxy error page
            // with a 200): it must not report valid below.
            rateParsed = rate != nil &&
                LCSafeNumber(rate[@"remaining"]) != nil &&
                LCSafeNumber(rate[@"limit"]) != nil;
            if (rate[@"remaining"]) {
                remaining = MAX(0, [LCSafeNumber(rate[@"remaining"]) integerValue]);
            }
            if (rate[@"limit"]) {
                limit = MAX(0, [LCSafeNumber(rate[@"limit"]) integerValue]);
            }
            NSTimeInterval resetEpoch = [LCSafeNumber(rate[@"reset"]) doubleValue];
            if (resetEpoch > 0) { reset = [NSDate dateWithTimeIntervalSince1970:resetEpoch]; }
        }
        if (rateResponse.statusCode == 401) {
            done(NO, nil, remaining, limit, reset,
                 [self errorWithCode:401 message:LCLocalized(@"The GitHub token is invalid. Re-enter it in Settings.")]);
            return;
        }
        if (rateError || !rateData.length || !rateParsed ||
            rateResponse.statusCode != 200) {
            // 403/429/500 must not report valid (review).
            done(NO, nil, remaining, limit, reset,
                 rateError ?: [self errorWithCode:rateResponse.statusCode
                     message:LCLocalized(@"Unable to fetch GitHub Releases.")]);
            return;
        }
        if (!token.length) {
            // No token: the quota itself is the answer; there is no login to show.
            done(YES, nil, remaining, limit, reset, nil);
            return;
        }
        NSHTTPURLResponse *userResponse = nil; NSError *userError = nil;
        NSData *userData = [self fetchURL:[NSURL URLWithString:@"https://api.github.com/user"]
                                  headers:headers response:&userResponse error:&userError];
        if (userResponse.statusCode == 401) {
            done(NO, nil, remaining, limit, reset,
                 [self errorWithCode:401 message:LCLocalized(@"The GitHub token is invalid. Re-enter it in Settings.")]);
            return;
        }
        NSString *login = LCSafeString(LCSafeDictionary(LCParseJSONDataBounded(userData ?: [NSData data], nil, nil))[@"login"]);
        NSError *userFailure = userError;
        if (!userFailure &&
            (userResponse.statusCode != 200 || !login.length)) {
            // 200 without a login is not a verified token.
            userFailure = [self errorWithCode:userResponse.statusCode
                message:LCLocalized(@"Unable to fetch GitHub Releases.")];
        }
        done(userResponse.statusCode == 200 && login.length > 0,
             login, remaining, limit, reset, userFailure);
    });
}

#pragma mark - GitHub-wide candidate search

/// Headers for api.github.com calls in the search flow: the stored
/// token rides along when present (search quota is 10/min without
/// one, 30/min with), and only ever to api.github.com — every URL
/// built here is on that host by construction.
- (NSDictionary<NSString *, NSString *> *)gitHubAPIHeaders {
    NSMutableDictionary *headers = [@{
        @"Accept": @"application/vnd.github+json",
        @"X-GitHub-Api-Version": @"2022-11-28"
    } mutableCopy];
    NSString *token = [self gitHubToken];
    if (token.length) {
        headers[@"Authorization"] = [NSString stringWithFormat:@"Bearer %@", token];
    }
    return headers;
}

/// One repository-search query. Returns parsed candidates, or nil
/// with `error` set. A 422 (GitHub rejecting the query itself) is
/// reported as an empty result, not a failure — the other query may
/// still find the repo.
- (NSArray<LCUpdaterGitHubCandidate *> *)gitHubSearchCandidatesForQuery:(NSString *)query
                                                             matchedVia:(LCUpdaterGitHubMatchVia)matchedVia
                                                                  error:(NSError **)error {
    NSURL *url = LCUpdaterGitHubSearchURL(query);
    if (!url) {
        return @[];
    }
    NSHTTPURLResponse *response = nil;
    NSError *fetchError = nil;
    NSData *data = [self fetchURL:url
                          headers:[self gitHubAPIHeaders]
                         response:&response
                            error:&fetchError];
    if (response.statusCode == 422) {
        return @[];
    }
    if (response.statusCode >= 400 || !data.length) {
        if (error) {
            *error = [self gitHubSearchErrorForResponse:response
                                                   data:data
                                             fetchError:fetchError];
        }
        return nil;
    }
    NSDictionary *json = LCSafeDictionary(
        LCParseJSONDataBounded(data, nil, nil));
    if (json) {
        [self noteGitHubSuccessCompletion];
    }
    NSMutableArray<LCUpdaterGitHubCandidate *> *candidates = [NSMutableArray array];
    for (id item in LCSafeArray(json[@"items"]) ?: @[]) {
        LCUpdaterGitHubCandidate *candidate =
            LCUpdaterGitHubCandidateFromSearchItem(item, matchedVia);
        if (candidate) {
            [candidates addObject:candidate];
        }
    }
    return candidates;
}

- (NSError *)gitHubSearchErrorForResponse:(NSHTTPURLResponse *)response
                                     data:(NSData *)data
                               fetchError:(NSError *)fetchError {
    NSInteger status = response.statusCode;
    BOOL rateLimited = status == 429 ||
        (status == 403 &&
         [LCUpdaterSelfUpdate responseIndicatesGitHubRateLimit:response data:data]);
    if (rateLimited) {
        // Search has its own small quota: a search limit
        // must not note the core pause, which would block
        // every Releases/self-update check for 15 minutes
        // over a search-only limit.
        if (LCUpdaterGitHubRateLimitPausesCoreChecks(YES)) {
            [LCUpdaterSelfUpdate noteGitHubRateLimited];
        }
        // The message must not promise a one-minute wait.
        return [self errorWithCode:429
                           message:LCLocalized(@"GitHub search rate limit reached. Try again later, or add a token in Settings > GitHub Access to raise the limit.")];
    }
    if (status == 401) {
        return [self errorWithCode:401
                           message:LCLocalized(@"The GitHub token is invalid. Re-enter it in Settings.")];
    }
    if (status >= 400) {
        return [self errorWithCode:status
                           message:[NSString stringWithFormat:@"GitHub HTTP %ld", (long)status]];
    }
    if ([fetchError.domain isEqualToString:NSURLErrorDomain] &&
        fetchError.code == NSURLErrorCancelled) {
        // Our own timeout-cancel in sendRequest, not a user cancel:
        // don't surface a bare "cancelled" to the user.
        fetchError = nil;
    }
    return fetchError ?: [self errorWithCode:0
                                     message:LCLocalized(@"GitHub search failed. Check the network and try again.")];
}

- (void)searchGitHubCandidatesForAppName:(NSString *)appName
                        bundleIdentifier:(NSString *)bundleIdentifier
                              completion:(void (^)(NSArray<LCUpdaterGitHubCandidate *> *, NSError *))completion {
    void (^done)(NSArray<LCUpdaterGitHubCandidate *> *, NSError *) =
        ^(NSArray<LCUpdaterGitHubCandidate *> *candidates, NSError *error) {
            if (completion) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(candidates ?: @[], error);
                });
            }
        };
    NSString *bundleQuery = LCUpdaterGitHubBundleIdentifierQuery(bundleIdentifier);
    NSString *nameQuery = LCUpdaterGitHubAppNameQuery(appName);
    if (!bundleQuery && !nameQuery) {
        done(@[], nil);
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if ([LCUpdaterSelfUpdate isGitHubRateLimited]) {
            done(@[], [self errorWithCode:429
                                  message:[LCUpdaterSelfUpdate gitHubRateLimitMessage]]);
            return;
        }
        // Bundle ID first (the precise signal), then app name.
        NSMutableArray<LCUpdaterGitHubCandidate *> *found = [NSMutableArray array];
        NSError *firstError = nil;
        BOOL searched = NO;
        if (bundleQuery) {
            NSError *error = nil;
            NSArray *results = [self gitHubSearchCandidatesForQuery:bundleQuery
                                                          matchedVia:LCUpdaterGitHubMatchViaBundleIdentifier
                                                               error:&error];
            if (results) {
                searched = YES;
                [found addObjectsFromArray:results];
            } else {
                firstError = firstError ?: error;
            }
        }
        // A rate limit (or a rejected token) on the first query will
        // not heal by spending a second request — stop here. The
        // error is then reported instead of an empty result.
        if (nameQuery && firstError.code != 429 && firstError.code != 401) {
            NSError *error = nil;
            NSArray *results = [self gitHubSearchCandidatesForQuery:nameQuery
                                                          matchedVia:LCUpdaterGitHubMatchViaAppName
                                                               error:&error];
            if (results) {
                searched = YES;
                [found addObjectsFromArray:results];
            } else {
                firstError = firstError ?: error;
            }
        }
        if (!searched) {
            done(@[], firstError);
            return;
        }
        NSArray<LCUpdaterGitHubCandidate *> *merged =
            LCUpdaterMergeGitHubCandidates(found);
        NSMutableSet<NSString *> *added = [NSMutableSet set];
        for (LCGitHubRepo *repo in [self gitHubRepos]) {
            [added addObject:repo.fullName.lowercaseString];
        }
        for (LCUpdaterGitHubCandidate *candidate in merged) {
            candidate.alreadyAdded =
                [added containsObject:candidate.fullName.lowercaseString];
        }
        NSDate *now = [NSDate date];
        // Pre-rank without release data, then spend release checks
        // only on the plausible winners (bounded request count).
        NSArray<LCUpdaterGitHubCandidate *> *shortlist =
            LCUpdaterRankGitHubCandidates(merged, appName, bundleIdentifier,
                                          now, 0, 10);
        // Shared bounded check: the detection window matches
        // loadGitHubRepo, so the search verdict cannot
        // contradict what binding (or unified import) would
        // find; a failed check leaves releasesChecked=NO
        // (unknown, scored neutrally, never "no IPA").
        [self checkReleasesForCandidates:shortlist];
        NSArray<LCUpdaterGitHubCandidate *> *ranked =
            LCUpdaterRankGitHubCandidates(shortlist, appName, bundleIdentifier,
                                          now, 10, 10);
        LCLogDebug(@"GitHub search for %@ (%@): %lu candidates",
                     appName ?: @"", bundleIdentifier ?: @"",
                     (unsigned long)ranked.count);
        done(ranked, nil);
    });
}

/// Bounded Releases check (4 concurrent) recording IPA/tweak
/// assets on each candidate. Synchronous; call off-main.
/// A failed check leaves releasesChecked=NO (unknown).
/// Each check also takes a shared service fetch slot:
/// without it, a search during a refresh stacked 4 more
/// 64MB-capped fetches on top of the build's cap-6,
/// defeating the concurrency bound's memory rationale.
/// The slot wait is deadline-bounded; a check that cannot
/// get a slot in time is skipped (unknown), never queued
/// forever behind a zombie build.
- (void)checkReleasesForCandidates:
    (NSArray<LCUpdaterGitHubCandidate *> *)candidates {
    dispatch_semaphore_t slots = dispatch_semaphore_create(4);
    dispatch_group_t group = dispatch_group_create();
    NSDate *slotDeadline = [[NSDate date]
        dateByAddingTimeInterval:kSourceFetchDeadlineInterval];
    for (LCUpdaterGitHubCandidate *candidate in candidates) {
        dispatch_group_async(group,
            dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
            if ([LCUpdaterSelfUpdate isGitHubRateLimited] ||
                ![self acquireFetchSlotUntilDeadline:slotDeadline]) {
                dispatch_semaphore_signal(slots);
                return;
            }
            NSString *path = [NSString stringWithFormat:
                @"https://api.github.com/repos/%@/%@/releases?per_page=%lu",
                LCUpdaterEncodedPathComponent(candidate.owner),
                LCUpdaterEncodedPathComponent(candidate.repo),
                (unsigned long)LCUpdaterRepoImportWindowReleases];
            NSHTTPURLResponse *response = nil;
            NSError *fetchError = nil;
            // Stamped at fetch start, not queue entry: a
            // success recorded while this check waited for
            // a slot says nothing about a limit hit after
            // it, but a slow check landing after a newer
            // GitHub success must not pause every core
            // check for 15 minutes (same guard as
            // loadGitHubRepo / repo-asset detection).
            NSDate *fetchStart = [NSDate date];
            NSData *data = [self fetchURL:[NSURL URLWithString:path]
                                  headers:[self gitHubAPIHeaders]
                                 response:&response
                                    error:&fetchError];
            if (response.statusCode == 200 && data.length) {
                NSArray *releases = LCSafeArray(
                    LCParseJSONDataBounded(data, nil, nil));
                if (releases) {
                    [self noteGitHubSuccessCompletion];
                    LCUpdaterApplyGitHubReleasesToCandidate(
                        candidate, releases);
                }
            } else if ((response.statusCode == 429 ||
                        (response.statusCode == 403 &&
                         [LCUpdaterSelfUpdate
                             responseIndicatesGitHubRateLimit:response
                                                         data:data])) &&
                       ![self gitHubSuccessRecordedSince:fetchStart]) {
                [LCUpdaterSelfUpdate noteGitHubRateLimited];
            }
            [self releaseFetchSlot];
            dispatch_semaphore_signal(slots);
        });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
}

- (void)searchGitHubTweakCandidatesForInput:(NSString *)input
                                 completion:(void (^)(
    NSArray<LCUpdaterGitHubCandidate *> *, NSError *))completion {
    void (^done)(NSArray<LCUpdaterGitHubCandidate *> *, NSError *) =
        ^(NSArray<LCUpdaterGitHubCandidate *> *candidates,
          NSError *error) {
            if (completion) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(candidates ?: @[], error);
                });
            }
        };
    NSString *exact = LCUpdaterGitHubExactRepoFromInput(input);
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if ([LCUpdaterSelfUpdate isGitHubRateLimited]) {
            done(@[], [self errorWithCode:429
                message:[LCUpdaterSelfUpdate
                    gitHubRateLimitMessage]]);
            return;
        }
        NSDate *now = [NSDate date];
        if (exact) {
            NSArray<NSString *> *parts =
                [exact componentsSeparatedByString:@"/"];
            NSString *path = [NSString stringWithFormat:
                @"https://api.github.com/repos/%@/%@",
                LCUpdaterEncodedPathComponent(parts[0]),
                LCUpdaterEncodedPathComponent(parts[1])];
            NSHTTPURLResponse *response = nil;
            NSError *fetchError = nil;
            NSData *data = [self fetchURL:[NSURL URLWithString:path]
                                  headers:[self gitHubAPIHeaders]
                                 response:&response
                                    error:&fetchError];
            if (response.statusCode == 404) {
                done(@[], nil);
                return;
            }
            if (response.statusCode >= 400 || !data.length) {
                done(@[], [self gitHubSearchErrorForResponse:response
                                                         data:data
                                                   fetchError:fetchError]);
                return;
            }
            id json = LCParseJSONDataBounded(data, nil, nil);
            LCUpdaterGitHubCandidate *candidate =
                LCUpdaterGitHubCandidateFromSearchItem(
                    json, LCUpdaterGitHubMatchViaExactRepo);
            if (!candidate) {
                done(@[], nil);
                return;
            }
            [self checkReleasesForCandidates:@[candidate]];
            done(LCUpdaterRankGitHubTweakCandidates(
                     @[candidate], nil, now, 1),
                 nil);
            return;
        }
        NSArray<NSString *> *queries =
            LCUpdaterGitHubTweakQueries(input);
        NSMutableArray<LCUpdaterGitHubCandidate *> *found =
            [NSMutableArray array];
        NSError *firstError = nil;
        BOOL searched = NO;
        for (NSUInteger i = 0; i < queries.count; i++) {
            if (firstError.code == 429 || firstError.code == 401) {
                break;
            }
            NSError *error = nil;
            NSArray *results = [self
                gitHubSearchCandidatesForQuery:queries[i]
                                    matchedVia:i == 0
                                        ? LCUpdaterGitHubMatchViaTopic
                                        : LCUpdaterGitHubMatchViaAppName
                                         error:&error];
            if (results) {
                searched = YES;
                [found addObjectsFromArray:results];
            } else {
                firstError = firstError ?: error;
            }
        }
        if (!searched) {
            done(@[], firstError);
            return;
        }
        NSArray<LCUpdaterGitHubCandidate *> *merged =
            LCUpdaterMergeGitHubCandidates(found);
        NSArray<LCUpdaterGitHubCandidate *> *shortlist =
            LCUpdaterRankGitHubTweakCandidates(merged, input, now, 10);
        [self checkReleasesForCandidates:shortlist];
        NSArray<LCUpdaterGitHubCandidate *> *ranked =
            LCUpdaterRankGitHubTweakCandidates(shortlist, input,
                                               now, 10);
        LCLogDebug(@"GitHub tweak search: %lu candidates",
                     (unsigned long)ranked.count);
        done(ranked, nil);
    });
}

- (void)triggerInstallOfURL:(NSURL *)downloadURL preferURLScheme:(BOOL)preferURLScheme {
    if (![downloadURL isKindOfClass:[NSURL class]]) {
        return;
    }
    void (^postNotification)(void) = ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:LCUpdaterInstallNotificationName
                                                            object:@{@"url": downloadURL}
                                                          userInfo:nil];
    };
    void (^openScheme)(void) = ^{
        NSURLComponents *components = [[NSURLComponents alloc] init];
        components.scheme = LCUpdaterHostURLScheme();
        components.host = @"install";
        components.queryItems = @[
            [NSURLQueryItem queryItemWithName:@"url" value:downloadURL.absoluteString]
        ];
        NSURL *openURL = components.URL;
        if (!openURL) {
            postNotification();
            return;
        }
        [[UIApplication sharedApplication] openURL:openURL options:@{} completionHandler:^(BOOL success) {
            if (!success) {
                postNotification();
            }
        }];
    };
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self triggerInstallOfURL:downloadURL preferURLScheme:preferURLScheme];
        });
        return;
    }
    if (preferURLScheme) {
        openScheme();
    } else {
        postNotification();
    }
}

@end
