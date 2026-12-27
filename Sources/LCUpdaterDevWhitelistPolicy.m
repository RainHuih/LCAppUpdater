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

NSSet<NSString *> *LCUpdaterDevWhitelistUsers(void) {
    NSSet<NSString *> *cached = LCUpdaterDevWhitelistCachedUsers();
    NSString *urlString = LCUpdaterDevWhitelistURLString;
    if (urlString.length == 0) return cached;
    NSURL *url = [NSURL URLWithString:urlString];
    // Only ever fetch the gist raw host over https; a typo'd
    // constant must not turn into an arbitrary fetch.
    if (![url.scheme isEqualToString:@"https"] ||
        ![url.host isEqualToString:@"gist.githubusercontent.com"]) {
        return cached;
    }
    NSDate *now = [NSDate date];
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
    __block NSData *data = nil;
    __block NSInteger status = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithRequest:request
          completionHandler:^(NSData *body, NSURLResponse *response,
                              NSError *error) {
              if (!error) {
                  data = body;
                  if ([response isKindOfClass:
                           [NSHTTPURLResponse class]]) {
                      status = [(NSHTTPURLResponse *)response
                          statusCode];
                  }
              }
              dispatch_semaphore_signal(done);
          }];
    [task resume];
    if (dispatch_semaphore_wait(
            done, dispatch_time(DISPATCH_TIME_NOW,
                                (int64_t)(6 * NSEC_PER_SEC))) != 0) {
        [task cancel];
        return cached;
    }
    if (status != 200) return cached;
    NSSet<NSString *> *users =
        LCUpdaterDevWhitelistUsersFromData(data);
    if (!users) return cached;
    [defaults setObject:users.allObjects
                 forKey:kWhitelistCacheUsersKey];
    [defaults setObject:[NSDate date] forKey:kWhitelistCacheDateKey];
    return users;
}
