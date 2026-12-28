// LCAppUpdater — Dev-channel whitelist policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterDevWhitelistPolicy.h"

// Secret gist whitelist.json {"users":[...]}; unversioned
// raw URL always serves the latest revision, so Hui manages
// the list by editing the gist, no release needed.
NSString * const LCUpdaterDevWhitelistURLString =
    @"https://gist.githubusercontent.com/RainHuih/"
    @"7ae0f1169b753d758353e35cc440cafb/raw/whitelist.json";
NSString * const LCUpdaterDevWhitelistOwner = @"rainhuih";

static NSString * const kWhitelistCacheUsersKey =
    @"LCAppUpdaterDevWhitelistUsers";
static NSString * const kWhitelistCacheDateKey =
    @"LCAppUpdaterDevWhitelistFetchedAt";
static NSString * const kWhitelistAttemptDateKey =
    @"LCAppUpdaterDevWhitelistAttemptAt";
static const NSTimeInterval kWhitelistTTL = 6 * 60 * 60;
static const NSTimeInterval kWhitelistRetryFloor = 15 * 60;
// Hard bound on trusting a cached list when every refetch
// fails: past this, the cache expires to the owner fallback
// so a removed account loses the Dev row within 30 days
// even if the gist is permanently unreachable. Generous on
// purpose — normal revocation lands within one TTL (6h);
// this only caps the pathological never-fetch-again case.
static const NSTimeInterval kWhitelistCacheMaxAge = 30 * 24 * 60 * 60;
static const NSUInteger kWhitelistMaxBytes = 64 * 1024;
static const NSUInteger kWhitelistMaxUsers = 256;

static BOOL LCUpdaterIsValidGitHubLogin(NSString *login) {
    // GitHub logins: 1-39 chars, alphanumerics and single
    // hyphens, never starting/ending with a hyphen.
    if (login.length == 0 || login.length > 39) return NO;
    if ([login hasPrefix:@"-"] || [login hasSuffix:@"-"]) return NO;
    if ([login containsString:@"--"]) return NO;
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyz0123456789-"];
    return [login rangeOfCharacterFromSet:allowed.invertedSet]
               .location == NSNotFound;
}

NSSet<NSString *> *LCUpdaterDevWhitelistUsersFromData(NSData *data) {
    if (!data || data.length == 0 ||
        data.length > kWhitelistMaxBytes) {
        return nil;
    }
    id parsed = [NSJSONSerialization JSONObjectWithData:data
                                                options:0
                                                  error:nil];
    if (![parsed isKindOfClass:[NSDictionary class]]) return nil;
    id users = [(NSDictionary *)parsed objectForKey:@"users"];
    if (![users isKindOfClass:[NSArray class]]) return nil;
    if ([(NSArray *)users count] > kWhitelistMaxUsers) return nil;
    NSMutableSet<NSString *> *result = [NSMutableSet set];
    for (id entry in (NSArray *)users) {
        if (![entry isKindOfClass:[NSString class]]) continue;
        NSString *login = [[(NSString *)entry
            stringByTrimmingCharactersInSet:
                NSCharacterSet.whitespaceAndNewlineCharacterSet]
            lowercaseString];
        if (LCUpdaterIsValidGitHubLogin(login)) {
            [result addObject:login];
        }
    }
    // A non-empty array that yields nothing valid is garbage,
    // not a revoke-all: keep the caller's cache.
    if ([(NSArray *)users count] > 0 && result.count == 0) {
        return nil;
    }
    return [result copy];
}

BOOL LCUpdaterDevWhitelistContains(NSSet<NSString *> *users,
                                   NSString *account) {
    NSString *login = account.lowercaseString;
    if (login.length == 0 || !users) return NO;
    return [users containsObject:login];
}

BOOL LCUpdaterDevWhitelistFetchDue(NSDate *lastSuccess,
                                   NSDate *lastAttempt,
                                   NSDate *now) {
    if (lastAttempt) {
        // A recent attempt that did not produce the current
        // success (failed, or no success yet) throttles
        // retries so a dead gist is not hit on every
        // Settings refresh.
        NSTimeInterval sinceAttempt =
            [now timeIntervalSinceDate:lastAttempt];
        BOOL attemptAfterSuccess =
            !lastSuccess ||
            [lastAttempt compare:lastSuccess] == NSOrderedDescending;
        if (attemptAfterSuccess && sinceAttempt >= 0 &&
            sinceAttempt < kWhitelistRetryFloor) {
            return NO;
        }
    }
    if (!lastSuccess) return YES;
    NSTimeInterval age = [now timeIntervalSinceDate:lastSuccess];
    return age < 0 || age >= kWhitelistTTL;
}

BOOL LCUpdaterDevWhitelistCacheUsable(NSDate *fetchedAt, NSDate *now) {
    if (!fetchedAt) return NO;
    NSTimeInterval age = [now timeIntervalSinceDate:fetchedAt];
    // Future stamps within one TTL are clock skew; further
    // than that the stamp cannot be trusted to bound age.
    return age >= -kWhitelistTTL && age <= kWhitelistCacheMaxAge;
}

BOOL LCUpdaterDevRowVisible(BOOL devChannelEnabled,
                            BOOL hasToken,
                            NSString *account,
                            NSSet<NSString *> *users) {
    if (devChannelEnabled) return YES;
    if (!hasToken || account.length == 0) return NO;
    if (users) return LCUpdaterDevWhitelistContains(users, account);
    return [account.lowercaseString
        isEqualToString:LCUpdaterDevWhitelistOwner];
}

static NSSet<NSString *> *LCUpdaterDevWhitelistCachedUsers(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kWhitelistCacheUsersKey];
    if (![stored isKindOfClass:[NSArray class]]) return nil;
    NSMutableSet<NSString *> *users = [NSMutableSet set];
    for (id entry in (NSArray *)stored) {
        if ([entry isKindOfClass:[NSString class]]) {
            [users addObject:[(NSString *)entry lowercaseString]];
        }
    }
    return [users copy];
}

static NSDate *LCUpdaterDevWhitelistStoredDate(NSString *key) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:key];
    return [stored isKindOfClass:[NSDate class]] ? stored : nil;
}

/// Cached list, but only while still usable; an expired (or
/// unstamped) cache reads as no list, which drops visibility
/// to the hardcoded owner fallback instead of trusting a
/// potentially revoked membership forever.
static NSSet<NSString *> *LCUpdaterDevWhitelistUsableCachedUsers(
    NSDate *now) {
    if (!LCUpdaterDevWhitelistCacheUsable(
            LCUpdaterDevWhitelistStoredDate(kWhitelistCacheDateKey),
            now)) {
        return nil;
    }
    return LCUpdaterDevWhitelistCachedUsers();
}

/// Streaming fetch with a hard size cap: the body is
/// accumulated chunk by chunk and the task is cancelled the
/// moment it exceeds kWhitelistMaxBytes (or declares a
/// larger Content-Length up front), so an oversized gist
/// body never lands in memory whole. Redirects stay on
/// https + the gist raw host, matching the initial-URL
/// check; anything else ends the fetch and the caller keeps
/// its usable cache / owner fallback.
@interface LCUpdaterDevWhitelistFetcher
    : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, readonly) NSMutableData *buffer;
@property (nonatomic, readonly) NSInteger status;
@property (nonatomic, readonly) BOOL failed;
- (instancetype)initWithSemaphore:(dispatch_semaphore_t)done;
@end

@implementation LCUpdaterDevWhitelistFetcher {
    dispatch_semaphore_t _done;
    BOOL _signalled;
}
- (instancetype)initWithSemaphore:(dispatch_semaphore_t)done {
    self = [super init];
    if (self) {
        _done = done;
        _buffer = [NSMutableData data];
    }
    return self;
}
- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(__unused NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))
                       completionHandler {
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        _status = [(NSHTTPURLResponse *)response statusCode];
    }
    BOOL tooBig = response.expectedContentLength >
                  (long long)kWhitelistMaxBytes;
    if (tooBig) _failed = YES;
    completionHandler(tooBig ? NSURLSessionResponseCancel
                             : NSURLSessionResponseAllow);
}
- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    if (_buffer.length + data.length > kWhitelistMaxBytes) {
        _failed = YES;
        [dataTask cancel];
        return;
    }
    [_buffer appendData:data];
}
- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
willPerformHTTPRedirection:(__unused NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))
                       completionHandler {
    NSURL *url = request.URL;
    BOOL allowed =
        [url.scheme.lowercaseString isEqualToString:@"https"] &&
        [url.host.lowercaseString
            isEqualToString:@"gist.githubusercontent.com"];
    if (!allowed) _failed = YES;
    completionHandler(allowed ? request : nil);
}
- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    if (error) _failed = YES;
    if (!_signalled) {
        _signalled = YES;
        dispatch_semaphore_signal(_done);
    }
}
@end

NSSet<NSString *> *LCUpdaterDevWhitelistUsers(void) {
    NSDate *now = [NSDate date];
    // Every fallback below is the usable cache only: an
    // expired cache must not resurrect revoked membership,
    // it drops to nil and the owner fallback takes over.
    NSSet<NSString *> *cached =
        LCUpdaterDevWhitelistUsableCachedUsers(now);
    NSString *urlString = LCUpdaterDevWhitelistURLString;
    if (urlString.length == 0) return cached;
    NSURL *url = [NSURL URLWithString:urlString];
    // Only ever fetch the gist raw host over https; a typo'd
    // constant must not turn into an arbitrary fetch.
    if (![url.scheme isEqualToString:@"https"] ||
        ![url.host isEqualToString:@"gist.githubusercontent.com"]) {
        return cached;
    }
    if (!LCUpdaterDevWhitelistFetchDue(
            LCUpdaterDevWhitelistStoredDate(kWhitelistCacheDateKey),
            LCUpdaterDevWhitelistStoredDate(kWhitelistAttemptDateKey),
            now)) {
        return cached;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:now forKey:kWhitelistAttemptDateKey];

    NSMutableURLRequest *request =
        [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 5;
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    LCUpdaterDevWhitelistFetcher *fetcher =
        [[LCUpdaterDevWhitelistFetcher alloc]
            initWithSemaphore:done];
    NSURLSession *session = [NSURLSession
        sessionWithConfiguration:
            NSURLSessionConfiguration.ephemeralSessionConfiguration
                        delegate:fetcher
                   delegateQueue:nil];
    NSURLSessionDataTask *task =
        [session dataTaskWithRequest:request];
    [task resume];
    BOOL finished = dispatch_semaphore_wait(
                        done, dispatch_time(DISPATCH_TIME_NOW,
                                            (int64_t)(6 * NSEC_PER_SEC))) == 0;
    if (!finished) [task cancel];
    // The session retains its delegate until invalidated;
    // invalidate in every path so neither leaks. On timeout
    // the fetcher may still signal `done` afterwards — the
    // semaphore is retained by the fetcher, nobody waits on
    // it again, and its buffer is simply discarded.
    [session invalidateAndCancel];
    if (!finished || fetcher.failed || fetcher.status != 200) {
        return cached;
    }
    NSSet<NSString *> *users =
        LCUpdaterDevWhitelistUsersFromData(fetcher.buffer);
    if (!users) return cached;
    [defaults setObject:users.allObjects
                 forKey:kWhitelistCacheUsersKey];
    [defaults setObject:[NSDate date] forKey:kWhitelistCacheDateKey];
    return users;
}
