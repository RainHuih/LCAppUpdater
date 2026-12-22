// LCAppUpdater — cloud sync engine over a private GitHub Gist (#35).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Design notes:
//  * One serial queue runs every operation (network, PBKDF2,
//    collect/merge/apply), so syncs never overlap and the cached
//    key / pending-merge state needs no further locking. Public
//    completions always run on the main queue.
//  * Every push is pull-merge-apply-push: a layer this device
//    excludes (translation / UI prefs) is never applied here, but
//    the remote entries ride through the merge and are pushed
//    back untouched, so excluding a layer cannot delete it.
//  * Local change detection uses a meta store in UserDefaults:
//    per entry, the hash of the last synced value plus its
//    updatedAt/deviceId (tombstones included). A changed hash
//    stamps the entry now; a vanished entry becomes a tombstone.
//    The meta store holds hashes only — never values, keys or
//    passwords. The derived key lives in the Keychain (memory
//    only when the Keychain is unavailable), never in defaults.
//  * First join of an existing cloud copy stamps unseen local
//    entries at epoch 1, so the established cloud state wins
//    conflicts while local-only items still union in. Creating a
//    fresh cloud copy stamps now. The user confirms the merge
//    counts before anything is applied either way.
//  * The GitHub token, device UDID and unlock state are never
//    collected. The one credential that syncs is the translation
//    API key, inside the encrypted envelope, when the user keeps
//    includeTranslation on (the default).

#import "LCUpdaterGistSync.h"

#import "LCUpdaterAppDownloads.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterBatchPolicy.h"
#import "LCUpdaterBrowsePolicy.h"
#import "LCUpdaterDisplayPolicy.h"
#import "LCUpdaterEntry.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterService.h"
#import "LCUpdaterSyncCrypto.h"
#import "LCUpdaterSyncPayload.h"
#import "LCUpdaterTokenStore.h"
#import "LCUpdaterTranslation.h"
#import "LCUpdaterTweaks.h"

#import <Security/Security.h>
#import <UIKit/UIKit.h>
#import <string.h>

#pragma mark - Constants

static NSString *const kSyncGistGistFileName = @"lcappupdater-sync.json";
static NSString *const kSyncGistGistDescription = @"LCAppUpdater cloud sync (encrypted)";
static NSString *const kSyncGistGistDescriptionMarker = @"LCAppUpdater cloud sync";
static const NSTimeInterval kSyncGistRequestTimeout = 25;
static const NSUInteger kSyncGistMaxResponseLength = 4 * 1024 * 1024;
/// The Gist API truncates file content above 1 MB on read and
/// offers only a raw_url outside api.github.com, which this
/// engine never calls. Refuse to write an envelope it could not
/// read back.
static const NSUInteger kSyncGistMaxEnvelopeLength = 1000000;
static const NSTimeInterval kSyncGistForegroundPullInterval = 5 * 60;
static const NSTimeInterval kSyncGistDefaultsDebounceInterval = 5;
static const NSUInteger kSyncGistMaxGistListPages = 20;

static NSString *const kSyncGistEnabledKey = @"LCAppUpdaterSyncEnabled";
static NSString *const kSyncGistGistIdKey = @"LCAppUpdaterSyncGistId";
static NSString *const kSyncGistETagKey = @"LCAppUpdaterSyncETag";
static NSString *const kSyncGistLastSyncKey = @"LCAppUpdaterSyncLastSyncAt";
static NSString *const kSyncGistLastErrorKey = @"LCAppUpdaterSyncLastError";
static NSString *const kSyncGistIncludeTranslationKey =
    @"LCAppUpdaterSyncIncludeTranslation";
static NSString *const kSyncGistIncludeUIPrefsKey = @"LCAppUpdaterSyncIncludeUIPrefs";
static NSString *const kSyncGistDeviceIdKey = @"LCAppUpdaterSyncDeviceId";
static NSString *const kSyncGistMetaKey = @"LCAppUpdaterSyncMeta";
static NSString *const kSyncGistDisabledSourcesKey = @"LCAppUpdaterDisabledSources";
static NSString *const kSyncGistSourceDetailSortKey = @"LCAppUpdaterSourceDetailSort";
static NSString *const kSyncGistTranslationBaseURLKey =
    @"LCAppUpdaterTranslationBaseURL";
static NSString *const kSyncGistTranslationModelKeyPrefix =
    @"LCAppUpdaterTranslationModel.";
static NSString *const kSyncGistTranslationKeyHostKeyPrefix =
    @"LCAppUpdaterTranslationKeyHost.";
static NSString *const kSyncGistTranslationKeyStoreKeyPrefix =
    @"LCAppUpdaterTranslationKeyStore.";
/// Must match LCUpdaterSourcesDidChangeNotification in
/// LCUpdaterUI.m; the constant is declared in the UI-internal
/// header, which this engine deliberately does not import.
static NSString *const kSyncGistSourcesDidChangeNotification =
    @"LCUpdaterSourcesDidChange";

static NSString *const kSyncGistKeychainService = @"LCAppUpdater";
static NSString *const kSyncGistKeychainAccount = @"SyncKey";

// English localization keys (see the header's message contract).
static NSString *const kSyncGistMsgNoToken =
    @"A GitHub token is required for Cloud Sync.";
static NSString *const kSyncGistMsgTokenInvalid =
    @"The GitHub token was rejected. Check the token in Settings.";
static NSString *const kSyncGistMsgGistPermission =
    @"The GitHub token cannot access Gists. Give the token the Gist permission and try again.";
static NSString *const kSyncGistMsgRateLimited =
    @"GitHub rate limit reached. Cloud Sync will retry later.";
static NSString *const kSyncGistMsgNetwork =
    @"Cloud Sync could not reach GitHub. Check the connection and try again.";
static NSString *const kSyncGistMsgWrongPassword =
    @"The sync password is wrong, or the cloud copy was changed on another device.";
static NSString *const kSyncGistMsgWeakPassword = @"The sync password is too weak.";
static NSString *const kSyncGistMsgNotEnabled = @"Cloud Sync is off.";
static NSString *const kSyncGistMsgNoPending =
    @"There is no cloud merge waiting for confirmation. Enable Cloud Sync again.";
static NSString *const kSyncGistMsgRemoteInvalid =
    @"The cloud copy is not valid sync data.";
static NSString *const kSyncGistMsgTooLarge = @"The sync data is too large.";
static NSString *const kSyncGistMsgClockClamp =
    @"Another device's clock is far ahead. Its timestamps were limited during sync.";
static NSString *const kSyncGistMsgKeyUnavailable =
    @"The sync key is unavailable on this device. Enable Cloud Sync again with your password.";
static NSString *const kSyncGistMsgApplyWarning =
    @"Some synced settings could not be applied on this device.";
static NSString *const kSyncGistMsgDeleteFailed =
    @"Cloud Sync is off, but the cloud copy could not be deleted.";
static NSString *const kSyncGistMsgGeneric =
    @"Cloud Sync failed. Please try again.";

typedef void (^LCSyncCompletion)(BOOL success, NSString *_Nullable message);
typedef void (^LCSyncEnableCompletion)(BOOL success, BOOL needsConfirmation,
                                       NSDictionary *_Nullable counts,
                                       NSString *_Nullable message);

#pragma mark - Small helpers

static NSString *_Nullable LCSyncSafeString(id _Nullable value) {
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

static NSDictionary *_Nullable LCSyncSafeDictionary(id _Nullable value) {
    return [value isKindOfClass:[NSDictionary class]] ? value : nil;
}

static NSArray *_Nullable LCSyncSafeArray(id _Nullable value) {
    return [value isKindOfClass:[NSArray class]] ? value : nil;
}

static BOOL LCIsBoolNumber(NSNumber *number) {
    return strcmp([number objCType], @encode(BOOL)) == 0 ||
           strcmp([number objCType], "c") == 0;
}

/// Canonical JSON (sorted keys) for hashing and equality checks.
/// nil when the value is not JSON-serializable.
static NSString *_Nullable LCCanonicalJSONString(id _Nullable value) {
    if (!value || ![NSJSONSerialization isValidJSONObject:value]) {
        return nil;
    }
    NSData *data = [NSJSONSerialization
        dataWithJSONObject:value
                   options:NSJSONWritingSortedKeys
                     error:NULL];
    if (!data) {
        return nil;
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSString *_Nullable LCValueHash(id _Nullable value) {
    NSString *json = LCCanonicalJSONString(
        value ? @{@"v" : value} : @{@"v" : [NSNull null]});
    return json.length ? LCSHA256Hex(json) : nil;
}

static NSString *LCEntryKey(NSString *kind, NSString *entryID) {
    return [NSString stringWithFormat:@"%@\n%@", kind, entryID];
}

static BOOL LCIsValidGistId(NSString *_Nullable gistId) {
    if (!gistId.length || gistId.length > 64) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:
            @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_"];
    return [gistId rangeOfCharacterFromSet:[allowed invertedSet]].location ==
           NSNotFound;
}

static NSUInteger LCLiveEntryCount(NSArray<NSDictionary *> *entries) {
    NSUInteger count = 0;
    for (NSDictionary *entry in entries) {
        if (![entry[@"deleted"] boolValue]) {
            count++;
        }
    }
    return count;
}

#pragma mark - HTTP (synchronous, serial-queue only)

@interface LCSyncHTTPResult : NSObject
@property (nonatomic, strong, nullable) NSData *data;
@property (nonatomic, assign) NSInteger status;
@property (nonatomic, copy, nullable) NSString *etag;
@property (nonatomic, copy, nullable) NSString *linkHeader;
/// Localization key when the request itself failed (network,
/// rate limit, oversized response); nil for any HTTP response.
@property (nonatomic, copy, nullable) NSString *messageKey;
@end

@implementation LCSyncHTTPResult
@end

@interface LCSyncHTTPDelegate : NSObject <NSURLSessionDataDelegate>
@property (nonatomic, strong) NSMutableData *body;
@property (nonatomic, strong, nullable) NSHTTPURLResponse *response;
@property (nonatomic, strong, nullable) NSError *error;
@property (nonatomic, assign) BOOL tooLarge;
@property (nonatomic, strong) dispatch_semaphore_t semaphore;
@end

@implementation LCSyncHTTPDelegate

- (instancetype)init {
    self = [super init];
    if (self) {
        _body = [NSMutableData data];
        _semaphore = dispatch_semaphore_create(0);
    }
    return self;
}

- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(__unused NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
        self.response = (NSHTTPURLResponse *)response;
        if (response.expectedContentLength > (long long)kSyncGistMaxResponseLength) {
            self.tooLarge = YES;
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    if (self.body.length + data.length > kSyncGistMaxResponseLength) {
        self.tooLarge = YES;
        [dataTask cancel];
        return;
    }
    [self.body appendData:data];
}

- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
willPerformHTTPRedirection:(__unused NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest *_Nullable))completionHandler {
    // The token only ever goes to https://api.github.com. A
    // redirect anywhere else is refused outright (the task then
    // completes with the redirect response, handled as an error).
    NSURL *url = request.URL;
    BOOL allowed = [url.scheme.lowercaseString isEqualToString:@"https"] &&
                   [url.host.lowercaseString isEqualToString:@"api.github.com"];
    if (!allowed) {
        completionHandler(nil);
        return;
    }
    // Same-host https only (checked above), so the Authorization
    // header the system copied onto the redirect may stay.
    completionHandler(request);
}

- (void)URLSession:(__unused NSURLSession *)session
              task:(__unused NSURLSessionTask *)task
didCompleteWithError:(NSError *_Nullable)error {
    self.error = error;
    dispatch_semaphore_signal(self.semaphore);
}

@end

/// One fetched cloud copy (or its absence).
@interface LCSyncRemote : NSObject
@property (nonatomic, copy, nullable) NSString *gistId;
@property (nonatomic, copy, nullable) NSString *etag;
@property (nonatomic, strong, nullable) NSDictionary *envelope;
@property (nonatomic, assign) BOOL notModified; // ETag 304
@property (nonatomic, assign) BOOL notFound;    // no gist / 404
@end

@implementation LCSyncRemote
@end

#pragma mark - Engine

@interface LCUpdaterGistSync ()
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSObject *stateLock;
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL autoSyncScheduled;
@property (nonatomic, strong, nullable) dispatch_block_t debounceBlock;
@property (nonatomic, assign) NSInteger ownWriteDepth;
@property (nonatomic, strong, nullable) NSDate *lastOwnWriteDate;
@property (nonatomic, copy, nullable) NSString *lastFingerprint;
// Cached key material (serial queue only).
@property (nonatomic, strong, nullable) NSData *keyData;
@property (nonatomic, strong, nullable) NSData *keySalt;
@property (nonatomic, assign) NSUInteger keyIterations;
@property (nonatomic, assign) BOOL keyCacheLoaded;
// Pending first-enable merge (serial queue only, memory only).
@property (nonatomic, strong, nullable) NSArray<NSDictionary *> *pendingEntries;
@property (nonatomic, strong, nullable) NSData *pendingKeyData;
@property (nonatomic, strong, nullable) NSData *pendingKeySalt;
@property (nonatomic, assign) NSUInteger pendingKeyIterations;
@property (nonatomic, copy, nullable) NSString *pendingGistId;
@property (nonatomic, copy, nullable) NSString *pendingETag;
@property (nonatomic, assign) BOOL pendingClockClamped;
@property (nonatomic, assign) BOOL pendingDeferUnseen;
@end

@implementation LCUpdaterGistSync

+ (instancetype)sharedSync {
    static LCUpdaterGistSync *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[LCUpdaterGistSync alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("LCAppUpdater.GistSync",
                                       DISPATCH_QUEUE_SERIAL);
        _stateLock = [[NSObject alloc] init];
    }
    return self;
}

- (NSUserDefaults *)defaults {
    return [NSUserDefaults standardUserDefaults];
}

#pragma mark Properties

- (BOOL)enabled {
    return [[self defaults] boolForKey:kSyncGistEnabledKey];
}

- (BOOL)includeTranslation {
    id stored = [[self defaults] objectForKey:kSyncGistIncludeTranslationKey];
    return stored ? [stored boolValue] : YES;
}

- (void)setIncludeTranslation:(BOOL)includeTranslation {
    [[self defaults] setBool:includeTranslation
                      forKey:kSyncGistIncludeTranslationKey];
}

- (BOOL)includeUIPrefs {
    return [[self defaults] boolForKey:kSyncGistIncludeUIPrefsKey];
}

- (void)setIncludeUIPrefs:(BOOL)includeUIPrefs {
    [[self defaults] setBool:includeUIPrefs forKey:kSyncGistIncludeUIPrefsKey];
}

- (NSDate *_Nullable)lastSyncDate {
    double stored = [[self defaults] doubleForKey:kSyncGistLastSyncKey];
    return stored > 0 ? [NSDate dateWithTimeIntervalSince1970:stored] : nil;
}

- (NSString *_Nullable)lastErrorText {
    NSString *stored = [[self defaults] stringForKey:kSyncGistLastErrorKey];
    return stored.length ? stored : nil;
}

- (NSString *_Nullable)gistId {
    NSString *stored = [[self defaults] stringForKey:kSyncGistGistIdKey];
    return LCIsValidGistId(stored) ? stored : nil;
}

#pragma mark Own-write suppression

/// Defaults writes the engine itself makes (apply, meta, state,
/// provider switching during collect) must not retrigger the
/// debounce. The depth counter covers synchronous delivery; the
/// timestamp covers a notification delivered just after.
- (void)beginOwnWrite {
    @synchronized (_stateLock) {
        _ownWriteDepth++;
    }
}

- (void)endOwnWrite {
    @synchronized (_stateLock) {
        if (_ownWriteDepth > 0) {
            _ownWriteDepth--;
        }
        _lastOwnWriteDate = [NSDate date];
    }
}

- (BOOL)ownWriteInProgressOrRecent {
    @synchronized (_stateLock) {
        if (_ownWriteDepth > 0) {
            return YES;
        }
        return _lastOwnWriteDate &&
               [[NSDate date] timeIntervalSinceDate:_lastOwnWriteDate] < 2;
    }
}

- (void)setDefaultsObject:(id _Nullable)object forKey:(NSString *)key {
    [self beginOwnWrite];
    if (object) {
        [[self defaults] setObject:object forKey:key];
    } else {
        [[self defaults] removeObjectForKey:key];
    }
    [self endOwnWrite];
}

#pragma mark Start / observers

- (void)start {
    @synchronized (_stateLock) {
        if (_started) {
            return;
        }
        _started = YES;
    }
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self
               selector:@selector(applicationWillEnterForeground)
                   name:UIApplicationWillEnterForegroundNotification
                 object:nil];
    [center addObserver:self
               selector:@selector(userDefaultsDidChange)
                   name:NSUserDefaultsDidChangeNotification
                 object:nil];
    // Baseline for the debounce gate; computing it is local only.
    _lastFingerprint = [self configurationFingerprint];
    [self pullIfStale];
}

- (void)applicationWillEnterForeground {
    [self pullIfStale];
}

- (void)pullIfStale {
    if (!self.enabled) {
        return; // Zero network while off.
    }
    NSDate *last = self.lastSyncDate;
    if (last && [[NSDate date] timeIntervalSinceDate:last] <
                    kSyncGistForegroundPullInterval) {
        return;
    }
    [self scheduleAutoSync];
}

- (void)userDefaultsDidChange {
    if (!self.enabled || [self ownWriteInProgressOrRecent]) {
        return;
    }
    dispatch_block_t block;
    @synchronized (_stateLock) {
        if (_debounceBlock) {
            dispatch_block_cancel(_debounceBlock);
        }
        __weak typeof(self) weakSelf = self;
        block = dispatch_block_create(0, ^{
            LCUpdaterGistSync *strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.enabled) {
                return;
            }
            // Any defaults write in the app lands here; only a
            // change to collectable configuration syncs. The
            // fingerprint deliberately excludes the translation
            // API key itself (Keychain), so collect — which
            // switches providers — never runs on a timer loop.
            NSString *fingerprint = [strongSelf configurationFingerprint];
            @synchronized (strongSelf->_stateLock) {
                if ([fingerprint isEqualToString:strongSelf->_lastFingerprint]) {
                    return;
                }
            }
            [strongSelf scheduleAutoSync];
        });
        _debounceBlock = block;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(kSyncGistDefaultsDebounceInterval *
                                           NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), block);
}

/// Coalesced automatic sync: at most one queued behind a running
/// operation, so a burst of edits costs one extra pull-merge.
- (void)scheduleAutoSync {
    @synchronized (_stateLock) {
        if (_autoSyncScheduled) {
            return;
        }
        _autoSyncScheduled = YES;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(_queue, ^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        @synchronized (strongSelf->_stateLock) {
            strongSelf->_autoSyncScheduled = NO;
        }
        if (!strongSelf.enabled) {
            return;
        }
        NSString *message = nil;
        BOOL success = [strongSelf performSyncWithMessage:&message];
        if (success) {
            strongSelf->_lastFingerprint =
                [strongSelf configurationFingerprint];
        } else {
            LCUpdaterLog(@"Cloud Sync auto-sync failed: %@",
                         message ?: kSyncGistMsgGeneric);
        }
    });
}

/// Provider switching for translation collect/apply must not
/// race the settings UI reading the selected provider on the
/// main queue. The main thread never waits on the sync queue,
/// so dispatch_sync from the queue cannot deadlock.
- (void)performOnMainQueueSync:(void (^)(void))block {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
}

- (void)enqueueOperation:(void (^)(void))operation {
    dispatch_async(_queue, operation);
}

- (void)finish:(LCSyncCompletion _Nullable)completion
       success:(BOOL)success
       message:(NSString *_Nullable)message {
    if (!completion) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        completion(success, message);
    });
}

#pragma mark Device identity

/// Random per-install UUID, stored in defaults. It is a merge
/// tie-breaker only — never a hardware identifier.
- (NSString *)deviceId {
    NSString *stored = [[self defaults] stringForKey:kSyncGistDeviceIdKey];
    if (stored.length && stored.length <= LCUpdaterSyncMaxDeviceIDLength &&
        [stored rangeOfCharacterFromSet:
                    [NSCharacterSet controlCharacterSet]].location ==
            NSNotFound) {
        return stored;
    }
    NSString *generated = [NSUUID UUID].UUIDString.lowercaseString;
    [self setDefaultsObject:generated forKey:kSyncGistDeviceIdKey];
    return generated;
}

#pragma mark Key cache (Keychain, memory fallback)

- (NSMutableDictionary *)keychainQuery {
    return [@{
        (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService : kSyncGistKeychainService,
        (__bridge id)kSecAttrAccount : kSyncGistKeychainAccount,
    } mutableCopy];
}

/// Load the cached key once per process. Any Keychain failure
/// leaves the cache empty (the user re-enables with the
/// password); the key is never read from or written to defaults.
- (void)loadKeyCacheIfNeeded {
    if (_keyCacheLoaded) {
        return;
    }
    _keyCacheLoaded = YES;
    NSMutableDictionary *query = [self keychainQuery];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query,
                                          &result);
    if (status != errSecSuccess || !result) {
        if (result) {
            CFRelease(result);
        }
        if (status != errSecItemNotFound) {
            LCUpdaterLog(@"Cloud Sync keychain read failed (%d)", (int)status);
        }
        return;
    }
    NSData *data = CFBridgingRelease(result);
    id json = [data isKindOfClass:[NSData class]]
                  ? [NSJSONSerialization JSONObjectWithData:data
                                                    options:0
                                                      error:NULL]
                  : nil;
    NSDictionary *stored = LCSyncSafeDictionary(json);
    NSData *keyData = [[NSData alloc]
        initWithBase64EncodedString:LCSyncSafeString(stored[@"key"]) ?: @""
                            options:0];
    NSData *salt = [[NSData alloc]
        initWithBase64EncodedString:LCSyncSafeString(stored[@"salt"]) ?: @""
                            options:0];
    NSNumber *iterations = [stored[@"iter"] isKindOfClass:[NSNumber class]]
                               ? stored[@"iter"]
                               : nil;
    if (keyData.length == 64 && salt.length == 16 && iterations &&
        !LCIsBoolNumber(iterations) &&
        iterations.unsignedIntegerValue >=
            LCUpdaterSyncMinPBKDF2Iterations &&
        iterations.unsignedIntegerValue <=
            LCUpdaterSyncMaxPBKDF2Iterations) {
        _keyData = keyData;
        _keySalt = salt;
        _keyIterations = iterations.unsignedIntegerValue;
    } else {
        LCUpdaterLog(@"Cloud Sync cached key is malformed; ignoring it");
    }
}

/// Adopt key material as the cache. A Keychain write failure
/// keeps it memory-only for this process — never plaintext
/// defaults — so the next launch simply asks for the password.
- (void)adoptKeyData:(NSData *)keyData
                salt:(NSData *)salt
          iterations:(NSUInteger)iterations {
    _keyData = keyData;
    _keySalt = salt;
    _keyIterations = iterations;
    _keyCacheLoaded = YES;
    NSDictionary *stored = @{
        @"key" : [keyData base64EncodedStringWithOptions:0],
        @"salt" : [salt base64EncodedStringWithOptions:0],
        @"iter" : @(iterations),
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:stored
                                                   options:0
                                                     error:NULL];
    if (!data) {
        return;
    }
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData : data,
        (__bridge id)kSecAttrAccessible :
            (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate(
        (__bridge CFDictionaryRef)[self keychainQuery],
        (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [self keychainQuery];
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (status != errSecSuccess) {
        LCUpdaterLog(@"Cloud Sync keychain write failed (%d); "
                     @"key kept in memory only",
                     (int)status);
    }
}

- (void)forgetCachedKey {
    _keyData = nil;
    _keySalt = nil;
    _keyIterations = 0;
    _keyCacheLoaded = YES;
    OSStatus status =
        SecItemDelete((__bridge CFDictionaryRef)[self keychainQuery]);
    if (status != errSecSuccess && status != errSecItemNotFound) {
        LCUpdaterLog(@"Cloud Sync keychain delete failed (%d)", (int)status);
    }
}

- (NSData *_Nullable)randomSalt {
    NSMutableData *salt = [NSMutableData dataWithLength:16];
    if (SecRandomCopyBytes(kSecRandomDefault, salt.length,
                           salt.mutableBytes) != errSecSuccess) {
        return nil;
    }
    return salt;
}

#pragma mark Local meta (hash / updatedAt / deviceId / tombstones)

/// key "kind\nid" -> {h: valueHash, t: updatedAt, d: deviceId,
/// del?: @YES, x?: @YES (layer excluded, not applied),
/// i?: @YES (layer included but unreadable last sync),
/// a?: @YES (apply could not reproduce the merged value)}.
- (NSMutableDictionary<NSString *, NSDictionary *> *)loadMeta {
    NSMutableDictionary *meta = [NSMutableDictionary dictionary];
    NSDictionary *stored =
        LCSyncSafeDictionary([[self defaults] dictionaryForKey:kSyncGistMetaKey]);
    NSSet *kinds = LCUpdaterSyncAllowedKinds();
    for (NSString *key in stored) {
        NSDictionary *record = LCSyncSafeDictionary(stored[key]);
        NSRange separator = [key rangeOfString:@"\n"];
        if (!record || separator.location == NSNotFound) {
            continue;
        }
        NSString *kind = [key substringToIndex:separator.location];
        NSString *entryID = [key substringFromIndex:separator.location + 1];
        if (![kinds containsObject:kind] || !entryID.length ||
            entryID.length > LCUpdaterSyncMaxEntryIDLength) {
            continue;
        }
        NSNumber *updatedAt =
            [record[@"t"] isKindOfClass:[NSNumber class]] ? record[@"t"] : nil;
        NSString *device = LCSyncSafeString(record[@"d"]);
        if (!updatedAt || LCIsBoolNumber(updatedAt) || !device.length) {
            continue;
        }
        NSMutableDictionary *clean = [NSMutableDictionary dictionary];
        clean[@"t"] = @((long long)updatedAt.longLongValue);
        clean[@"d"] = device;
        NSString *hash = LCSyncSafeString(record[@"h"]);
        if (hash.length) {
            clean[@"h"] = hash;
        }
        if ([record[@"del"] boolValue]) {
            clean[@"del"] = @YES;
        }
        if ([record[@"x"] boolValue]) {
            clean[@"x"] = @YES;
        }
        if ([record[@"i"] boolValue]) {
            clean[@"i"] = @YES;
        }
        if ([record[@"a"] boolValue]) {
            clean[@"a"] = @YES;
        }
        meta[key] = clean;
    }
    return meta;
}

- (void)saveMeta:(NSDictionary *)meta {
    [self setDefaultsObject:meta.count ? meta : nil forKey:kSyncGistMetaKey];
}

#pragma mark Collect

/// Raw live values by entry key: {kind, id, value}. Only included
/// layers are collected. `incompleteKinds` reports layers whose
/// local state could not be read faithfully (a translation key
/// bound to a previous origin): those kinds are left out of the
/// merge entirely so the cloud copy survives untouched.
- (NSMutableDictionary<NSString *, NSDictionary *> *)collectRawValuesWithIncompleteKinds:
    (NSMutableSet<NSString *> *_Nullable)incompleteKinds {
    NSUserDefaults *defaults = [self defaults];
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    void (^add)(NSString *, NSString *, id) =
        ^(NSString *kind, NSString *entryID, id value) {
            if (!entryID.length ||
                entryID.length > LCUpdaterSyncMaxEntryIDLength || !value ||
                [entryID rangeOfCharacterFromSet:
                             [NSCharacterSet controlCharacterSet]]
                        .location != NSNotFound ||
                !LCCanonicalJSONString(@{@"v" : value})) {
                return;
            }
            NSString *key = LCEntryKey(kind, entryID);
            if (!values[key]) {
                values[key] = @{
                    @"kind" : kind,
                    @"id" : entryID,
                    @"value" : value,
                };
            }
        };

    // JSON sources (LCAltStoreSourceURLs), in configured order.
    NSMutableArray<NSString *> *jsonOrder = [NSMutableArray array];
    for (id item in LCSyncSafeArray(
             [defaults arrayForKey:LCUpdaterJSONSourceDefaultsKey]) ?: @[]) {
        NSString *url = LCSyncSafeString(item);
        if (!url.length) {
            continue;
        }
        NSString *canonical = LCUpdaterCanonicalJSONSourceKey(url);
        NSString *entryID =
            LCSHA256Hex(canonical ?: [@"raw:" stringByAppendingString:url]);
        if (!values[LCEntryKey(LCUpdaterSyncKindSource, entryID)]) {
            [jsonOrder addObject:entryID];
        }
        add(LCUpdaterSyncKindSource, entryID, @{@"url" : url});
    }

    // GitHub repos, in configured order.
    NSMutableArray<NSString *> *repoOrder = [NSMutableArray array];
    for (id item in LCSyncSafeArray(
             [defaults arrayForKey:LCUpdaterGitHubReposDefaultsKey]) ?: @[]) {
        NSDictionary *repo = LCSyncSafeDictionary(item);
        NSString *owner = LCSyncSafeString(repo[@"owner"]);
        NSString *name = LCSyncSafeString(repo[@"repo"]);
        if (!owner.length || !name.length) {
            continue;
        }
        NSMutableDictionary *value = [NSMutableDictionary dictionary];
        value[@"owner"] = owner;
        value[@"repo"] = name;
        NSString *bundle = LCSyncSafeString(repo[@"bundleIdentifier"]);
        if (bundle.length) {
            value[@"bundleIdentifier"] = bundle;
        }
        NSString *display = LCSyncSafeString(repo[@"displayName"]);
        if (display.length) {
            value[@"displayName"] = display;
        }
        NSString *entryID =
            [NSString stringWithFormat:@"%@/%@", owner, name].lowercaseString;
        if (!values[LCEntryKey(LCUpdaterSyncKindRepo, entryID)]) {
            [repoOrder addObject:entryID];
        }
        add(LCUpdaterSyncKindRepo, entryID, value);
    }

    // Tweak sources, minus per-device installed state.
    NSDictionary *tweakSources = LCSyncSafeDictionary(
        [defaults dictionaryForKey:LCUpdaterTweakSourcesDefaultsKey]);
    NSSet *installedFields = [NSSet setWithArray:@[
        @"installedVersion", @"installedSHA256", @"headETag",
        @"headLastModified", @"headContentLength",
    ]];
    for (NSString *path in tweakSources) {
        NSDictionary *source = LCSyncSafeDictionary(tweakSources[path]);
        NSString *kind = LCSyncSafeString(source[@"kind"]);
        if (!source ||
            ![@[ @"github", @"direct", @"deb" ] containsObject:kind ?: @""]) {
            continue;
        }
        NSMutableDictionary *value = [NSMutableDictionary dictionary];
        for (NSString *field in source) {
            if (![installedFields containsObject:field]) {
                value[field] = source[field];
            }
        }
        add(LCUpdaterSyncKindTweakSource, path, value);
    }

    // Bindings / followed / ignored: one entry per bundle ID.
    NSDictionary *stores = @{
        LCUpdaterSyncKindBinding : LCUpdaterAppBindingsDefaultsKey,
        LCUpdaterSyncKindFollow : LCUpdaterFollowedAppsDefaultsKey,
        LCUpdaterSyncKindIgnored : LCUpdaterIgnoredAppsDefaultsKey,
    };
    for (NSString *kind in stores) {
        NSDictionary *store =
            LCSyncSafeDictionary([defaults dictionaryForKey:stores[kind]]);
        for (NSString *bundleID in store) {
            NSDictionary *value = LCSyncSafeDictionary(store[bundleID]);
            if (value) {
                add(kind, bundleID.lowercaseString, value);
            }
        }
    }

    // Disabled sources: one entry per disabled key.
    for (id item in LCSyncSafeArray([defaults arrayForKey:kSyncGistDisabledSourcesKey])
             ?: @[]) {
        NSString *disabledKey = LCSyncSafeString(item);
        if (disabledKey.length) {
            add(LCUpdaterSyncKindDisabledSources, LCSHA256Hex(disabledKey),
                @{@"key" : disabledKey});
        }
    }

    // Source array order (the per-item entries carry no order).
    if (jsonOrder.count || repoOrder.count) {
        add(LCUpdaterSyncKindOrder, @"order",
            @{@"json" : jsonOrder, @"repos" : repoOrder});
    }

    if (self.includeTranslation) {
        NSDictionary *translation =
            [self collectTranslationWithIncompleteKinds:incompleteKinds];
        if (translation) {
            add(LCUpdaterSyncKindTranslation, @"translation", translation);
        }
    }

    if (self.includeUIPrefs) {
        NSMutableDictionary *prefs = [NSMutableDictionary dictionary];
        NSString *language =
            [defaults stringForKey:LCUpdaterLanguageDefaultsKey];
        if (language.length && language.length <= 32) {
            prefs[@"language"] = language;
        }
        NSString *entryMode =
            [defaults stringForKey:LCUpdaterEntryModeDefaultsKey];
        if (entryMode.length) {
            prefs[@"entryMode"] = LCUpdaterEntryModeStoredValue(
                LCUpdaterEntryModeFromStoredValue(entryMode));
        }
        NSString *layout =
            [defaults stringForKey:LCUpdaterBrowseLayoutDefaultsKey];
        if (layout.length) {
            prefs[@"browseLayout"] = LCUpdaterBrowseLayoutStoredValue(
                LCUpdaterBrowseLayoutFromStoredValue(layout));
        }
        NSString *sort = [defaults stringForKey:LCUpdaterBrowseSortDefaultsKey];
        if (sort.length) {
            prefs[@"browseSort"] = LCUpdaterBrowseSortStoredValue(
                LCUpdaterBrowseSortFromStoredValue(sort));
        }
        NSString *detailSort = [defaults stringForKey:kSyncGistSourceDetailSortKey];
        if (detailSort.length && detailSort.length <= 64) {
            prefs[@"sourceDetailSort"] = detailSort;
        }
        id archiveKeep =
            [defaults objectForKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
        if ([archiveKeep isKindOfClass:[NSNumber class]] &&
            !LCIsBoolNumber(archiveKeep)) {
            prefs[@"archiveKeep"] =
                @(LCUpdaterNormalizeAppArchiveKeepCount(archiveKeep));
        }
        if (prefs.count) {
            add(LCUpdaterSyncKindUIPrefs, @"uiPrefs", prefs);
        }
    }
    return values;
}

/// Translation layer. Per-provider API keys are read by switching
/// the selected provider (the only per-provider key API) and the
/// original provider is always restored. Stored models and the
/// stored custom base are read from defaults directly so "unset"
/// stays unset instead of syncing a provider default. Returns nil
/// when nothing is configured, so an unconfigured device never
/// overwrites a configured cloud copy with an empty blob.
- (NSDictionary *_Nullable)collectTranslationWithIncompleteKinds:
    (NSMutableSet<NSString *> *_Nullable)incompleteKinds {
    __block NSDictionary *collected = nil;
    __block BOOL incomplete = NO;
    [self performOnMainQueueSync:^{
        collected = [self collectTranslationOnMainQueue:&incomplete];
    }];
    if (incomplete) {
        [incompleteKinds addObject:LCUpdaterSyncKindTranslation];
        return nil;
    }
    return collected;
}

- (NSDictionary *_Nullable)collectTranslationOnMainQueue:
    (BOOL *_Nullable)incompleteOut {
    NSUserDefaults *defaults = [self defaults];
    NSString *originalProvider = LCUpdaterTranslationProvider();
    NSMutableDictionary *providers = [NSMutableDictionary dictionary];
    BOOL incomplete = NO;
    [self beginOwnWrite];
    for (NSString *provider in LCUpdaterTranslationProviders()) {
        if (![provider isEqualToString:LCUpdaterTranslationProvider()]) {
            LCUpdaterTranslationSetProvider(provider);
        }
        NSString *apiKey = LCUpdaterTranslationAPIKeyRead();
        NSString *keyHost = [defaults
            stringForKey:[kSyncGistTranslationKeyHostKeyPrefix
                             stringByAppendingString:provider]];
        if (!apiKey.length && keyHost.length) {
            // A key exists but is bound to a previous origin and
            // reads as absent. Syncing now would delete the cloud
            // key; leave the whole layer out of this merge.
            incomplete = YES;
        }
        NSMutableDictionary *entry = [NSMutableDictionary dictionary];
        if (apiKey.length) {
            entry[@"apiKey"] = apiKey;
        }
        NSString *model = [defaults
            stringForKey:[kSyncGistTranslationModelKeyPrefix
                             stringByAppendingString:provider]];
        if (model.length) {
            entry[@"model"] = model;
        }
        if (entry.count) {
            providers[provider] = entry;
        }
    }
    if (![originalProvider isEqualToString:LCUpdaterTranslationProvider()]) {
        LCUpdaterTranslationSetProvider(originalProvider);
    }
    [self endOwnWrite];
    if (incompleteOut) {
        *incompleteOut = incomplete;
    }
    if (incomplete) {
        return nil;
    }
    BOOL enabled = LCUpdaterTranslationEnabled();
    NSString *baseURL = [defaults stringForKey:kSyncGistTranslationBaseURLKey];
    BOOL configured = enabled || providers.count || baseURL.length ||
                      ![originalProvider isEqualToString:@"openai"];
    if (!configured) {
        return nil;
    }
    NSMutableDictionary *value = [NSMutableDictionary dictionary];
    value[@"enabled"] = @(enabled);
    value[@"provider"] = originalProvider;
    if (baseURL.length) {
        value[@"baseURL"] = baseURL;
    }
    value[@"providers"] = providers;
    return value;
}

/// Stamp collected values against the meta store, producing local
/// merge entries (live + tombstones). `deferUnseen` stamps entries
/// with no meta record at epoch 1 (first join of an existing
/// cloud copy). `dirty` reports whether anything changed since
/// the last sync, which gates the ETag fast path.
- (NSArray<NSDictionary *> *)collectLocalEntriesDeferUnseen:(BOOL)deferUnseen
                                                      dirty:(BOOL *_Nullable)dirty
                                            incompleteKinds:
                                                (NSMutableSet<NSString *> *_Nullable)
                                                    incompleteKinds {
    NSMutableSet *incomplete = incompleteKinds ?: [NSMutableSet set];
    NSDictionary *values =
        [self collectRawValuesWithIncompleteKinds:incomplete];
    NSDictionary *meta = [self loadMeta];
    NSString *device = [self deviceId];
    long long now = (long long)[[NSDate date] timeIntervalSince1970];
    NSMutableArray *entries = [NSMutableArray array];
    BOOL changed = NO;
    NSSet *includedKinds = [self includedKinds];

    for (NSString *key in values) {
        NSDictionary *raw = values[key];
        NSDictionary *record = meta[key];
        NSString *hash = LCValueHash(raw[@"value"]);
        long long updatedAt;
        NSString *entryDevice = device;
        if (record && ![record[@"del"] boolValue] &&
            [record[@"h"] isEqualToString:hash ?: @""] &&
            ![record[@"a"] boolValue]) {
            updatedAt = [record[@"t"] longLongValue];
            entryDevice = record[@"d"];
        } else if (record && [record[@"x"] boolValue]) {
            // Layer was excluded while the cloud copy moved on;
            // first inclusion defers to the cloud state.
            updatedAt = 1;
            changed = YES;
        } else if (record && [record[@"a"] boolValue] &&
                   [record[@"h"] isEqualToString:hash ?: @""]) {
            // Apply could not reproduce the merged value and it
            // has not changed since; keep deferring to remote.
            updatedAt = 1;
            changed = YES;
        } else if (!record && deferUnseen) {
            updatedAt = 1;
            changed = YES;
        } else {
            updatedAt = now;
            if (record) {
                // An edit must beat the last synced stamp even
                // when that stamp was clock-clamped into the
                // future.
                updatedAt = MAX(updatedAt, [record[@"t"] longLongValue] + 1);
            }
            changed = YES;
        }
        [entries addObject:@{
            @"kind" : raw[@"kind"],
            @"id" : raw[@"id"],
            @"updatedAt" : @(updatedAt),
            @"deviceId" : entryDevice,
            @"value" : raw[@"value"],
        }];
    }

    // Vanished entries of included, readable kinds tombstone.
    for (NSString *key in meta) {
        if (values[key]) {
            continue;
        }
        NSDictionary *record = meta[key];
        NSRange separator = [key rangeOfString:@"\n"];
        NSString *kind = [key substringToIndex:separator.location];
        NSString *entryID = [key substringFromIndex:separator.location + 1];
        if (![includedKinds containsObject:kind] ||
            [incomplete containsObject:kind]) {
            continue;
        }
        long long updatedAt;
        NSString *entryDevice;
        if ([record[@"del"] boolValue]) {
            updatedAt = [record[@"t"] longLongValue];
            entryDevice = record[@"d"];
        } else if ([record[@"x"] boolValue]) {
            // Never applied here, so its absence locally is not a
            // deletion; the remote entry rides through the merge.
            // (An i-flagged absence is a real local clear made
            // after the layer became readable again: tombstone.)
            continue;
        } else {
            updatedAt = MAX(now, [record[@"t"] longLongValue] + 1);
            entryDevice = device;
            changed = YES;
        }
        [entries addObject:@{
            @"kind" : kind,
            @"id" : entryID,
            @"updatedAt" : @(updatedAt),
            @"deviceId" : entryDevice,
            @"deleted" : @YES,
        }];
    }
    if (dirty) {
        *dirty = changed;
    }
    return entries;
}

- (NSSet<NSString *> *)includedKinds {
    NSMutableSet *kinds = [NSMutableSet setWithArray:@[
        LCUpdaterSyncKindSource, LCUpdaterSyncKindRepo,
        LCUpdaterSyncKindTweakSource, LCUpdaterSyncKindBinding,
        LCUpdaterSyncKindFollow, LCUpdaterSyncKindIgnored,
        LCUpdaterSyncKindOrder, LCUpdaterSyncKindDisabledSources,
    ]];
    if (self.includeTranslation) {
        [kinds addObject:LCUpdaterSyncKindTranslation];
    }
    if (self.includeUIPrefs) {
        [kinds addObject:LCUpdaterSyncKindUIPrefs];
    }
    return kinds;
}

/// Hash of everything collectable that lives in defaults, for the
/// debounce gate. Excludes the translation API key itself (see
/// userDefaultsDidChange) but includes its origin/store markers,
/// so entering a key for a new origin or clearing it triggers a
/// sync. Re-entering a different key for the same origin changes
/// no marker and is picked up by the next foreground or manual
/// sync instead.
- (NSString *)configurationFingerprint {
    NSUserDefaults *defaults = [self defaults];
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    NSArray<NSString *> *keys = @[
        LCUpdaterJSONSourceDefaultsKey, LCUpdaterGitHubReposDefaultsKey,
        LCUpdaterTweakSourcesDefaultsKey, LCUpdaterAppBindingsDefaultsKey,
        LCUpdaterFollowedAppsDefaultsKey, LCUpdaterIgnoredAppsDefaultsKey,
        kSyncGistDisabledSourcesKey, kSyncGistIncludeTranslationKey, kSyncGistIncludeUIPrefsKey,
        LCUpdaterLanguageDefaultsKey, LCUpdaterEntryModeDefaultsKey,
        LCUpdaterBrowseLayoutDefaultsKey, LCUpdaterBrowseSortDefaultsKey,
        kSyncGistSourceDetailSortKey, LCUpdaterAppArchiveKeepCountDefaultsKey,
        @"LCAppUpdaterTranslationEnabled",
        @"LCAppUpdaterTranslationProvider", kSyncGistTranslationBaseURLKey,
    ];
    for (NSString *key in keys) {
        id value = [defaults objectForKey:key];
        if (value && LCCanonicalJSONString(@{@"v" : value})) {
            snapshot[key] = value;
        }
    }
    for (NSString *provider in LCUpdaterTranslationProviders()) {
        for (NSString *prefix in @[
                 kSyncGistTranslationModelKeyPrefix, kSyncGistTranslationKeyHostKeyPrefix,
                 kSyncGistTranslationKeyStoreKeyPrefix,
             ]) {
            NSString *key = [prefix stringByAppendingString:provider];
            NSString *value = [defaults stringForKey:key];
            if (value.length) {
                snapshot[key] = value;
            }
        }
    }
    // Tweak installed state changes on every tweak update and is
    // not synced; strip it so installs do not trigger syncs.
    NSDictionary *tweakSources =
        LCSyncSafeDictionary(snapshot[LCUpdaterTweakSourcesDefaultsKey]);
    if (tweakSources) {
        NSMutableDictionary *stripped = [NSMutableDictionary dictionary];
        for (NSString *path in tweakSources) {
            NSDictionary *source = LCSyncSafeDictionary(tweakSources[path]);
            if (!source || !LCCanonicalJSONString(@{@"v" : source})) {
                continue;
            }
            NSMutableDictionary *copy = [source mutableCopy];
            for (NSString *field in @[
                     @"installedVersion", @"installedSHA256", @"headETag",
                     @"headLastModified", @"headContentLength",
                 ]) {
                [copy removeObjectForKey:field];
            }
            stripped[path] = copy;
        }
        snapshot[LCUpdaterTweakSourcesDefaultsKey] = stripped;
    }
    return LCValueHash(snapshot) ?: @"";
}

#pragma mark Apply

/// Write merged entries back into defaults. Excluded and
/// incomplete kinds are left exactly as they are. Local items
/// collect cannot represent (malformed store entries) are
/// preserved unless a merged tombstone deletes them, so sync
/// never destroys data it does not understand. Returns YES when
/// collectable state actually changed (drives refresh).
- (BOOL)applyMergedEntries:(NSArray<NSDictionary *> *)entries
           incompleteKinds:(NSSet<NSString *> *)incompleteKinds {
    NSUserDefaults *defaults = [self defaults];
    NSSet *included = [self includedKinds];
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *liveByKind =
        [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *tombstoneKeys = [NSMutableSet set];
    NSMutableSet<NSString *> *liveKeys = [NSMutableSet set];
    NSDictionary *orderValue = nil;
    for (NSDictionary *entry in entries) {
        NSString *kind = entry[@"kind"];
        if ([entry[@"deleted"] boolValue]) {
            [tombstoneKeys addObject:LCEntryKey(kind, entry[@"id"])];
            continue;
        }
        if ([kind isEqualToString:LCUpdaterSyncKindOrder]) {
            orderValue = LCSyncSafeDictionary(entry[@"value"]);
        }
        [liveKeys addObject:LCEntryKey(kind, entry[@"id"])];
        if (!liveByKind[kind]) {
            liveByKind[kind] = [NSMutableArray array];
        }
        [liveByKind[kind] addObject:entry];
    }
    // Entries arrive sorted by (kind, id); the order entry, when
    // present, re-sequences sources/repos, with any entry it does
    // not name appended in id order.
    NSArray<NSDictionary *> *(^ordered)(NSString *, NSString *) =
        ^NSArray<NSDictionary *> *(NSString *kind, NSString *orderField) {
            NSArray<NSDictionary *> *live = liveByKind[kind] ?: @[];
            NSArray *order = LCSyncSafeArray(orderValue[orderField]);
            if (!order.count) {
                return live;
            }
            NSMutableDictionary<NSString *, NSDictionary *> *byID =
                [NSMutableDictionary dictionary];
            for (NSDictionary *entry in live) {
                byID[entry[@"id"]] = entry;
            }
            NSMutableArray *result = [NSMutableArray array];
            NSMutableSet *placed = [NSMutableSet set];
            for (id item in order) {
                NSString *entryID = LCSyncSafeString(item);
                NSDictionary *entry = entryID ? byID[entryID] : nil;
                if (entry && ![placed containsObject:entryID]) {
                    [result addObject:entry];
                    [placed addObject:entryID];
                }
            }
            for (NSDictionary *entry in live) {
                if (![placed containsObject:entry[@"id"]]) {
                    [result addObject:entry];
                }
            }
            return result;
        };

    NSString *beforeHash = LCValueHash(
        [self collectRawValuesWithIncompleteKinds:nil]) ?: @"";
    [self beginOwnWrite];

    // JSON sources.
    {
        NSMutableArray *urls = [NSMutableArray array];
        for (NSDictionary *entry in ordered(LCUpdaterSyncKindSource, @"json")) {
            NSString *url = LCSyncSafeString(
                LCSyncSafeDictionary(entry[@"value"])[@"url"]);
            if (url.length) {
                [urls addObject:url];
            }
        }
        for (id item in LCSyncSafeArray(
                 [defaults arrayForKey:LCUpdaterJSONSourceDefaultsKey])
                 ?: @[]) {
            NSString *url = LCSyncSafeString(item);
            if (!url.length) {
                [urls addObject:item];
                continue;
            }
            NSString *canonical = LCUpdaterCanonicalJSONSourceKey(url);
            NSString *key = LCEntryKey(
                LCUpdaterSyncKindSource,
                LCSHA256Hex(canonical
                                ?: [@"raw:" stringByAppendingString:url]));
            if (![liveKeys containsObject:key] &&
                ![tombstoneKeys containsObject:key]) {
                [urls addObject:url];
            }
        }
        NSArray *merged = LCUpdaterMergedJSONSourceEntries(urls, NULL);
        [self setDefaultsObject:merged.count ? merged : nil
                         forKey:LCUpdaterJSONSourceDefaultsKey];
    }

    // GitHub repos.
    {
        NSMutableArray *repos = [NSMutableArray array];
        for (NSDictionary *entry in ordered(LCUpdaterSyncKindRepo, @"repos")) {
            NSDictionary *value = LCSyncSafeDictionary(entry[@"value"]);
            NSString *owner = LCSyncSafeString(value[@"owner"]);
            NSString *name = LCSyncSafeString(value[@"repo"]);
            if (!owner.length || !name.length) {
                continue;
            }
            NSMutableDictionary *repo = [NSMutableDictionary dictionary];
            repo[@"owner"] = owner;
            repo[@"repo"] = name;
            NSString *bundle = LCSyncSafeString(value[@"bundleIdentifier"]);
            if (bundle.length) {
                repo[@"bundleIdentifier"] = bundle;
            }
            NSString *display = LCSyncSafeString(value[@"displayName"]);
            if (display.length) {
                repo[@"displayName"] = display;
            }
            [repos addObject:repo];
        }
        for (id item in LCSyncSafeArray(
                 [defaults arrayForKey:LCUpdaterGitHubReposDefaultsKey])
                 ?: @[]) {
            NSDictionary *repo = LCSyncSafeDictionary(item);
            NSString *owner = LCSyncSafeString(repo[@"owner"]);
            NSString *name = LCSyncSafeString(repo[@"repo"]);
            NSString *key = nil;
            if (owner.length && name.length) {
                key = LCEntryKey(
                    LCUpdaterSyncKindRepo,
                    [NSString stringWithFormat:@"%@/%@", owner, name]
                        .lowercaseString);
            }
            if (!key || (![liveKeys containsObject:key] &&
                         ![tombstoneKeys containsObject:key])) {
                [repos addObject:item];
            }
        }
        NSArray *merged = LCUpdaterMergedGitHubRepoEntries(repos, NULL);
        [self setDefaultsObject:merged.count ? merged : nil
                         forKey:LCUpdaterGitHubReposDefaultsKey];
    }

    // Tweak sources: synced identity fields plus this device's
    // installed version/SHA/HEAD baseline for the same path.
    {
        NSDictionary *current = LCSyncSafeDictionary(
            [defaults dictionaryForKey:LCUpdaterTweakSourcesDefaultsKey]);
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        NSMutableSet<NSString *> *syncedPaths = [NSMutableSet set];
        for (NSDictionary *entry in
             liveByKind[LCUpdaterSyncKindTweakSource] ?: @[]) {
            NSDictionary *value = LCSyncSafeDictionary(entry[@"value"]);
            NSString *kind = LCSyncSafeString(value[@"kind"]);
            if (!value ||
                ![@[ @"github", @"direct", @"deb" ]
                    containsObject:kind ?: @""]) {
                continue;
            }
            NSString *path = entry[@"id"];
            NSMutableDictionary *source = [value mutableCopy];
            NSDictionary *local = LCSyncSafeDictionary(current[path]);
            if (!local) {
                for (NSString *candidate in current) {
                    if ([candidate caseInsensitiveCompare:path] ==
                        NSOrderedSame) {
                        local = LCSyncSafeDictionary(current[candidate]);
                        break;
                    }
                }
            }
            for (NSString *field in @[
                     @"installedVersion", @"installedSHA256", @"headETag",
                     @"headLastModified", @"headContentLength",
                 ]) {
                if (local[field]) {
                    source[field] = local[field];
                } else {
                    [source removeObjectForKey:field];
                }
            }
            if (!source[@"installedVersion"]) {
                source[@"installedVersion"] = @"";
            }
            if (!source[@"installedSHA256"]) {
                source[@"installedSHA256"] = @"";
            }
            result[path] = source;
            [syncedPaths addObject:path];
        }
        for (NSString *path in current) {
            NSString *key = LCEntryKey(LCUpdaterSyncKindTweakSource, path);
            if (![syncedPaths containsObject:path] &&
                ![liveKeys containsObject:key] &&
                ![tombstoneKeys containsObject:key]) {
                result[path] = current[path];
            }
        }
        [self setDefaultsObject:result.count ? result : nil
                         forKey:LCUpdaterTweakSourcesDefaultsKey];
    }

    // Bindings go through the service's locked restore; followed
    // and ignored are plain dictionary stores.
    {
        NSDictionary *stores = @{
            LCUpdaterSyncKindBinding : LCUpdaterAppBindingsDefaultsKey,
            LCUpdaterSyncKindFollow : LCUpdaterFollowedAppsDefaultsKey,
            LCUpdaterSyncKindIgnored : LCUpdaterIgnoredAppsDefaultsKey,
        };
        for (NSString *kind in stores) {
            NSMutableDictionary *result = [NSMutableDictionary dictionary];
            NSMutableSet<NSString *> *syncedIDs = [NSMutableSet set];
            for (NSDictionary *entry in liveByKind[kind] ?: @[]) {
                NSDictionary *value = LCSyncSafeDictionary(entry[@"value"]);
                if (value) {
                    result[entry[@"id"]] = value;
                    [syncedIDs addObject:entry[@"id"]];
                }
            }
            NSDictionary *current =
                LCSyncSafeDictionary([defaults dictionaryForKey:stores[kind]]);
            for (NSString *bundleID in current) {
                NSString *lower = bundleID.lowercaseString;
                NSString *key = LCEntryKey(kind, lower);
                if (![syncedIDs containsObject:lower] &&
                    ![liveKeys containsObject:key] &&
                    ![tombstoneKeys containsObject:key]) {
                    result[bundleID] = current[bundleID];
                }
            }
            if ([kind isEqualToString:LCUpdaterSyncKindBinding]) {
                [[LCUpdaterService sharedService]
                    restoreAppBindings:result.count ? result : nil];
            } else {
                [self setDefaultsObject:result.count ? result : nil
                                 forKey:stores[kind]];
            }
        }
    }

    // Disabled sources.
    {
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        for (NSDictionary *entry in
             liveByKind[LCUpdaterSyncKindDisabledSources] ?: @[]) {
            NSString *disabledKey = LCSyncSafeString(
                LCSyncSafeDictionary(entry[@"value"])[@"key"]);
            if (disabledKey.length && ![keys containsObject:disabledKey]) {
                [keys addObject:disabledKey];
            }
        }
        [keys sortUsingSelector:@selector(compare:)];
        NSMutableArray *result = [keys mutableCopy];
        for (id item in LCSyncSafeArray([defaults arrayForKey:kSyncGistDisabledSourcesKey])
                 ?: @[]) {
            NSString *disabledKey = LCSyncSafeString(item);
            if (!disabledKey.length) {
                [result addObject:item];
                continue;
            }
            NSString *key = LCEntryKey(LCUpdaterSyncKindDisabledSources,
                                       LCSHA256Hex(disabledKey));
            if (![liveKeys containsObject:key] &&
                ![tombstoneKeys containsObject:key] &&
                ![result containsObject:disabledKey]) {
                [result addObject:disabledKey];
            }
        }
        [self setDefaultsObject:result.count ? result : nil
                         forKey:kSyncGistDisabledSourcesKey];
    }

    if ([included containsObject:LCUpdaterSyncKindTranslation] &&
        ![incompleteKinds containsObject:LCUpdaterSyncKindTranslation]) {
        [self applyTranslationEntries:
                  liveByKind[LCUpdaterSyncKindTranslation] ?: @[]
                        tombstoned:[tombstoneKeys containsObject:
                                        LCEntryKey(
                                            LCUpdaterSyncKindTranslation,
                                            @"translation")]];
    }
    if ([included containsObject:LCUpdaterSyncKindUIPrefs]) {
        [self applyUIPrefsEntries:liveByKind[LCUpdaterSyncKindUIPrefs] ?: @[]
                       tombstoned:[tombstoneKeys containsObject:
                                       LCEntryKey(LCUpdaterSyncKindUIPrefs,
                                                  @"uiPrefs")]];
    }

    [self endOwnWrite];
    NSString *afterHash = LCValueHash(
        [self collectRawValuesWithIncompleteKinds:nil]) ?: @"";
    BOOL changed = ![beforeHash isEqualToString:afterHash];
    if (changed) {
        [[LCUpdaterService sharedService] noteRestoredConfiguration];
        [[NSNotificationCenter defaultCenter]
            postNotificationName:kSyncGistSourcesDidChangeNotification
                          object:nil];
        [[LCUpdaterService sharedService]
            refreshAllWithCompletion:^(__unused LCUpdaterSnapshot *snapshot){
            }];
    }
    return changed;
}

/// Translation blob apply. The entry is authoritative for the
/// whole layer: providers it does not name have their key and
/// stored model cleared. Key writes bind to the origin in effect
/// for that provider, so provider and base are set first; a
/// Keychain failure without plaintext consent leaves that key
/// unwritten and is caught by the post-apply verification.
- (void)applyTranslationEntries:(NSArray<NSDictionary *> *)entries
                     tombstoned:(BOOL)tombstoned {
    [self performOnMainQueueSync:^{
        [self applyTranslationEntriesOnMainQueue:entries
                                      tombstoned:tombstoned];
    }];
}

- (void)applyTranslationEntriesOnMainQueue:(NSArray<NSDictionary *> *)entries
                                tombstoned:(BOOL)tombstoned {
    NSDictionary *value = nil;
    for (NSDictionary *entry in entries) {
        if ([entry[@"id"] isEqualToString:@"translation"]) {
            value = LCSyncSafeDictionary(entry[@"value"]);
        }
    }
    if (!value && !tombstoned) {
        return; // No cloud translation state; keep local as-is.
    }
    NSString *provider = LCSyncSafeString(value[@"provider"]);
    if (![LCUpdaterTranslationProviders() containsObject:provider ?: @""]) {
        provider = @"openai";
    }
    NSString *baseURL = LCSyncSafeString(value[@"baseURL"]);
    [self setDefaultsObject:baseURL.length ? baseURL : nil
                     forKey:kSyncGistTranslationBaseURLKey];
    NSDictionary *providers = LCSyncSafeDictionary(value[@"providers"]);
    for (NSString *candidate in LCUpdaterTranslationProviders()) {
        if (![candidate isEqualToString:LCUpdaterTranslationProvider()]) {
            LCUpdaterTranslationSetProvider(candidate);
        }
        NSDictionary *entry = LCSyncSafeDictionary(providers[candidate]);
        NSString *model = LCSyncSafeString(entry[@"model"]);
        [self setDefaultsObject:model.length ? model : nil
                         forKey:[kSyncGistTranslationModelKeyPrefix
                                    stringByAppendingString:candidate]];
        NSString *apiKey = LCSyncSafeString(entry[@"apiKey"]);
        LCUpdaterTranslationKeyWriteResult result =
            LCUpdaterTranslationAPIKeyWrite(apiKey.length ? apiKey : nil, NO);
        if (result == LCUpdaterTranslationKeyWriteNeedsPlaintextConsent) {
            LCUpdaterLog(@"Cloud Sync translation key for %@ needs "
                         @"plaintext consent; left unwritten",
                         candidate);
        }
    }
    if (![provider isEqualToString:LCUpdaterTranslationProvider()]) {
        LCUpdaterTranslationSetProvider(provider);
    }
    LCUpdaterSetTranslationEnabled([value[@"enabled"] boolValue]);
}

/// UI prefs blob apply: a field the entry does not carry returns
/// to its default (key removed). A tombstone clears every field.
- (void)applyUIPrefsEntries:(NSArray<NSDictionary *> *)entries
                 tombstoned:(BOOL)tombstoned {
    NSDictionary *value = nil;
    for (NSDictionary *entry in entries) {
        if ([entry[@"id"] isEqualToString:@"uiPrefs"]) {
            value = LCSyncSafeDictionary(entry[@"value"]);
        }
    }
    if (!value && !tombstoned) {
        return;
    }
    NSString *language = LCSyncSafeString(value[@"language"]);
    [self setDefaultsObject:(language.length && language.length <= 32)
                                ? language
                                : nil
                     forKey:LCUpdaterLanguageDefaultsKey];
    NSString *entryMode = LCSyncSafeString(value[@"entryMode"]);
    if (entryMode.length) {
        LCUpdaterEntryModeSet(
            LCUpdaterEntryModeFromStoredValue(entryMode));
    } else {
        [self setDefaultsObject:nil forKey:LCUpdaterEntryModeDefaultsKey];
    }
    NSString *layout = LCSyncSafeString(value[@"browseLayout"]);
    [self setDefaultsObject:layout.length
                                ? LCUpdaterBrowseLayoutStoredValue(
                                      LCUpdaterBrowseLayoutFromStoredValue(
                                          layout))
                                : nil
                     forKey:LCUpdaterBrowseLayoutDefaultsKey];
    NSString *sort = LCSyncSafeString(value[@"browseSort"]);
    [self setDefaultsObject:sort.length
                                ? LCUpdaterBrowseSortStoredValue(
                                      LCUpdaterBrowseSortFromStoredValue(sort))
                                : nil
                     forKey:LCUpdaterBrowseSortDefaultsKey];
    NSString *detailSort = LCSyncSafeString(value[@"sourceDetailSort"]);
    [self setDefaultsObject:(detailSort.length && detailSort.length <= 64)
                                ? detailSort
                                : nil
                     forKey:kSyncGistSourceDetailSortKey];
    id archiveKeep = value[@"archiveKeep"];
    if ([archiveKeep isKindOfClass:[NSNumber class]] &&
        !LCIsBoolNumber(archiveKeep)) {
        [self setDefaultsObject:@(LCUpdaterNormalizeAppArchiveKeepCount(
                                   archiveKeep))
                         forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
    } else {
        [self setDefaultsObject:nil
                         forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
    }
}

/// Build the meta store from merged entries, then verify apply by
/// recollecting: an included entry whose recollected value does
/// not hash to the merged value (sanitizer rewrote it, a key
/// write was refused, ...) is flagged so the next collect defers
/// to remote instead of pushing the degraded local copy back.
/// Returns YES when any entry mismatched.
- (BOOL)saveMetaFromMergedEntries:(NSArray<NSDictionary *> *)entries
                  incompleteKinds:(NSSet<NSString *> *)incompleteKinds {
    NSSet *included = [self includedKinds];
    NSMutableDictionary *meta = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in entries) {
        NSMutableDictionary *record = [NSMutableDictionary dictionary];
        record[@"t"] = entry[@"updatedAt"];
        record[@"d"] = entry[@"deviceId"];
        if ([entry[@"deleted"] boolValue]) {
            record[@"del"] = @YES;
        } else {
            NSString *hash = LCValueHash(entry[@"value"]);
            if (hash) {
                record[@"h"] = hash;
            }
        }
        if (![included containsObject:entry[@"kind"]]) {
            record[@"x"] = @YES;
        } else if ([incompleteKinds containsObject:entry[@"kind"]]) {
            record[@"i"] = @YES;
        }
        meta[LCEntryKey(entry[@"kind"], entry[@"id"])] = record;
    }
    NSDictionary *recollected =
        [self collectRawValuesWithIncompleteKinds:nil];
    BOOL mismatch = NO;
    for (NSDictionary *entry in entries) {
        NSString *kind = entry[@"kind"];
        if (![included containsObject:kind] ||
            [incompleteKinds containsObject:kind]) {
            continue;
        }
        NSString *key = LCEntryKey(kind, entry[@"id"]);
        NSDictionary *raw = recollected[key];
        NSMutableDictionary *record = meta[key];
        if ([entry[@"deleted"] boolValue]) {
            if (raw) {
                record[@"a"] = @YES;
                record[@"h"] = LCValueHash(raw[@"value"]) ?: @"";
                mismatch = YES;
            }
            continue;
        }
        NSString *recollectedHash =
            raw ? LCValueHash(raw[@"value"]) : nil;
        if (![recollectedHash isEqualToString:record[@"h"] ?: @""]) {
            record[@"a"] = @YES;
            record[@"h"] = recollectedHash ?: @"";
            mismatch = YES;
        }
    }
    [self saveMeta:meta];
    return mismatch;
}

/// Merge freshly collected local entries over `merged` (the user
/// may have edited while the network round-trip ran), apply the
/// result and persist meta. Returns the final entries; when they
/// differ from `merged`, the caller schedules another sync so
/// the edits reach the cloud.
- (NSArray<NSDictionary *> *)applyAndSaveMeta:(NSArray<NSDictionary *> *)merged
                                deferUnseen:(BOOL)deferUnseen
                              incompleteKinds:(NSSet<NSString *> *)incompleteKinds
                                     mismatch:(BOOL *_Nullable)mismatch {
    NSMutableSet *incomplete = [incompleteKinds mutableCopy] ?: [NSMutableSet set];
    NSArray *fresh = [self collectLocalEntriesDeferUnseen:deferUnseen
                                                    dirty:NULL
                                          incompleteKinds:incomplete];
    LCUpdaterSyncMergeResult *result =
        LCUpdaterSyncMergeEntries(fresh, merged, [NSDate date]);
    NSArray *final = result.entries;
    [self applyMergedEntries:final incompleteKinds:incomplete];
    BOOL mismatched =
        [self saveMetaFromMergedEntries:final incompleteKinds:incomplete];
    if (mismatch) {
        *mismatch = mismatched;
    }
    return final;
}

#pragma mark GitHub Gist API

- (NSString *_Nullable)tokenOrMessage:(NSString *_Nullable *_Nullable)message {
    NSString *token = LCUpdaterGitHubTokenRead();
    if (!token.length) {
        if (message) {
            *message = kSyncGistMsgNoToken;
        }
        return nil;
    }
    return token;
}

/// Synchronous request on the serial queue. Only api.github.com
/// is ever contacted; the response is capped while streaming.
- (LCSyncHTTPResult *)performRequest:(NSMutableURLRequest *)request {
    LCSyncHTTPResult *result = [[LCSyncHTTPResult alloc] init];
    if ([LCUpdaterSelfUpdate isGitHubRateLimited]) {
        result.messageKey = kSyncGistMsgRateLimited;
        return result;
    }
    NSURLSessionConfiguration *config =
        [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = kSyncGistRequestTimeout;
    config.timeoutIntervalForResource = kSyncGistRequestTimeout;
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    LCSyncHTTPDelegate *delegate = [[LCSyncHTTPDelegate alloc] init];
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config
                                                          delegate:delegate
                                                     delegateQueue:nil];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request];
    [task resume];
    long wait = dispatch_semaphore_wait(
        delegate.semaphore,
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)((kSyncGistRequestTimeout + 10) * NSEC_PER_SEC)));
    if (wait != 0) {
        [task cancel];
        [session invalidateAndCancel];
        result.messageKey = kSyncGistMsgNetwork;
        return result;
    }
    [session finishTasksAndInvalidate];
    result.data = delegate.body;
    result.status = delegate.response.statusCode;
    result.etag = [delegate.response valueForHTTPHeaderField:@"ETag"];
    result.linkHeader = [delegate.response valueForHTTPHeaderField:@"Link"];
    if (delegate.tooLarge) {
        result.messageKey = kSyncGistMsgTooLarge;
        return result;
    }
    if (delegate.response &&
        [LCUpdaterSelfUpdate
            responseIndicatesGitHubRateLimit:delegate.response
                                        data:delegate.body]) {
        [LCUpdaterSelfUpdate noteGitHubRateLimited];
        result.messageKey = kSyncGistMsgRateLimited;
        return result;
    }
    if (!delegate.response) {
        result.messageKey = kSyncGistMsgNetwork;
    }
    return result;
}

- (NSMutableURLRequest *)requestWithMethod:(NSString *)method
                                      path:(NSString *)path
                                     token:(NSString *)token
                                      body:(NSDictionary *_Nullable)body
                                      etag:(NSString *_Nullable)etag {
    NSURL *url = [NSURL
        URLWithString:[@"https://api.github.com" stringByAppendingString:path]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = method;
    request.timeoutInterval = kSyncGistRequestTimeout;
    request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [request setValue:@"application/vnd.github+json"
        forHTTPHeaderField:@"Accept"];
    [request setValue:@"2022-11-28"
        forHTTPHeaderField:@"X-GitHub-Api-Version"];
    [request setValue:[@"Bearer " stringByAppendingString:token]
        forHTTPHeaderField:@"Authorization"];
    [request setValue:@"LCAppUpdater" forHTTPHeaderField:@"User-Agent"];
    if (etag.length) {
        [request setValue:etag forHTTPHeaderField:@"If-None-Match"];
    }
    if (body) {
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body
                                                           options:0
                                                             error:NULL];
        [request setValue:@"application/json"
            forHTTPHeaderField:@"Content-Type"];
    }
    return request;
}

/// Map a failed HTTP result to a message key. `write` selects the
/// Gist-permission message for 403/404, the classic symptom of a
/// token without the Gist scope.
- (NSString *)messageForResult:(LCSyncHTTPResult *)result write:(BOOL)write {
    if (result.messageKey) {
        return result.messageKey;
    }
    if (result.status == 401) {
        return kSyncGistMsgTokenInvalid;
    }
    if (result.status == 403 || (write && result.status == 404)) {
        // Rate-limit responses were already mapped in
        // performRequest via the shared SelfUpdate helpers.
        return kSyncGistMsgGistPermission;
    }
    if (result.status == 429) {
        return kSyncGistMsgRateLimited;
    }
    return kSyncGistMsgGeneric;
}

- (id _Nullable)jsonObjectFromResult:(LCSyncHTTPResult *)result {
    if (!result.data.length) {
        return nil;
    }
    return [NSJSONSerialization JSONObjectWithData:result.data
                                           options:0
                                             error:NULL];
}

/// Find the sync Gist by listing the account's Gists. Returns YES
/// with *gistId nil when none exists yet.
- (BOOL)findGistIdWithToken:(NSString *)token
                     gistId:(NSString *_Nullable *_Nullable)gistId
                    message:(NSString *_Nullable *_Nullable)message {
    for (NSUInteger page = 1; page <= kSyncGistMaxGistListPages; page++) {
        NSString *path = [NSString
            stringWithFormat:@"/gists?per_page=100&page=%lu",
                             (unsigned long)page];
        LCSyncHTTPResult *result = [self
            performRequest:[self requestWithMethod:@"GET"
                                              path:path
                                             token:token
                                              body:nil
                                              etag:nil]];
        if (result.status != 200) {
            if (message) {
                // A token without the Gist scope gets 403/404
                // here, before any write is attempted.
                *message = [self messageForResult:result write:YES];
            }
            return NO;
        }
        NSArray *gists = LCSyncSafeArray([self jsonObjectFromResult:result]);
        if (!gists) {
            if (message) {
                *message = kSyncGistMsgGeneric;
            }
            return NO;
        }
        for (id item in gists) {
            NSDictionary *gist = LCSyncSafeDictionary(item);
            NSDictionary *files = LCSyncSafeDictionary(gist[@"files"]);
            NSString *description = LCSyncSafeString(gist[@"description"]);
            NSString *candidate = LCSyncSafeString(gist[@"id"]);
            if (files[kSyncGistGistFileName] &&
                [description containsString:kSyncGistGistDescriptionMarker] &&
                LCIsValidGistId(candidate)) {
                if (gistId) {
                    *gistId = candidate;
                }
                return YES;
            }
        }
        if (gists.count < 100) {
            break;
        }
    }
    if (gistId) {
        *gistId = nil;
    }
    return YES;
}

/// Fetch one Gist, optionally conditional on the stored ETag.
/// 404 is reported as notFound, not an error: the copy may have
/// been deleted on another device or the token may now belong
/// to a different account.
- (BOOL)fetchGist:(NSString *)gistId
            token:(NSString *)token
             etag:(NSString *_Nullable)etag
           remote:(LCSyncRemote *_Nullable *_Nullable)remote
          message:(NSString *_Nullable *_Nullable)message {
    NSString *path = [@"/gists/" stringByAppendingString:gistId];
    LCSyncHTTPResult *result = [self
        performRequest:[self requestWithMethod:@"GET"
                                          path:path
                                         token:token
                                          body:nil
                                          etag:etag]];
    LCSyncRemote *fetched = [[LCSyncRemote alloc] init];
    fetched.gistId = gistId;
    if (result.status == 304) {
        fetched.notModified = YES;
        fetched.etag = etag;
        if (remote) {
            *remote = fetched;
        }
        return YES;
    }
    if (result.status == 404) {
        fetched.notFound = YES;
        if (remote) {
            *remote = fetched;
        }
        return YES;
    }
    if (result.status != 200) {
        if (message) {
            *message = [self messageForResult:result write:NO];
        }
        return NO;
    }
    NSDictionary *gist = LCSyncSafeDictionary([self jsonObjectFromResult:result]);
    NSDictionary *file =
        LCSyncSafeDictionary(LCSyncSafeDictionary(gist[@"files"])[kSyncGistGistFileName]);
    if (!gist || !file) {
        if (message) {
            *message = kSyncGistMsgRemoteInvalid;
        }
        return NO;
    }
    if ([file[@"truncated"] boolValue]) {
        if (message) {
            *message = kSyncGistMsgTooLarge;
        }
        return NO;
    }
    NSString *content = LCSyncSafeString(file[@"content"]);
    id envelopeJSON = content.length
                          ? [NSJSONSerialization
                                JSONObjectWithData:
                                    [content dataUsingEncoding:
                                                 NSUTF8StringEncoding]
                                           options:0
                                             error:NULL]
                          : nil;
    NSDictionary *envelope = LCSyncSafeDictionary(envelopeJSON);
    if (!envelope ||
        !LCUpdaterSyncValidateEnvelope(envelope, NULL)) {
        if (message) {
            *message = kSyncGistMsgRemoteInvalid;
        }
        return NO;
    }
    fetched.envelope = envelope;
    fetched.etag = result.etag;
    if (remote) {
        *remote = fetched;
    }
    return YES;
}

/// Resolve and fetch the cloud copy: the stored Gist id when
/// known, otherwise a list search. notFound means no copy exists
/// (or the stored id is gone); callers decide whether to create.
- (BOOL)fetchRemoteWithToken:(NSString *)token
                        etag:(NSString *_Nullable)etag
                      remote:(LCSyncRemote *_Nullable *_Nullable)remote
                     message:(NSString *_Nullable *_Nullable)message {
    NSString *gistId = self.gistId;
    if (!gistId) {
        if (![self findGistIdWithToken:token gistId:&gistId message:message]) {
            return NO;
        }
        if (!gistId) {
            LCSyncRemote *missing = [[LCSyncRemote alloc] init];
            missing.notFound = YES;
            if (remote) {
                *remote = missing;
            }
            return YES;
        }
        etag = nil; // ETag belongs to the previously stored gist.
    }
    LCSyncRemote *fetched = nil;
    if (![self fetchGist:gistId
                   token:token
                    etag:etag
                  remote:&fetched
                 message:message]) {
        return NO;
    }
    if (!fetched.notFound) {
        if (remote) {
            *remote = fetched;
        }
        return YES;
    }
    // Stored id is gone: the copy may live under a different id
    // now (account switch, manual recreate). Search once before
    // reporting notFound, which callers treat as "create".
    NSString *foundId = nil;
    if (![self findGistIdWithToken:token gistId:&foundId message:message]) {
        return NO;
    }
    if (!foundId || [foundId isEqualToString:gistId]) {
        if (remote) {
            *remote = fetched;
        }
        return YES;
    }
    return [self fetchGist:foundId
                     token:token
                      etag:nil
                    remote:remote
                   message:message];
}

/// Create (gistId nil) or PATCH the sync Gist with an encrypted
/// envelope. Outputs the resulting id and ETag.
- (BOOL)pushEnvelope:(NSDictionary *)envelope
               token:(NSString *)token
              gistId:(NSString *_Nullable)gistId
           outGistId:(NSString *_Nullable *_Nullable)outGistId
             outETag:(NSString *_Nullable *_Nullable)outETag
             message:(NSString *_Nullable *_Nullable)message {
    NSData *envelopeData = [NSJSONSerialization
        dataWithJSONObject:envelope
                   options:NSJSONWritingSortedKeys
                     error:NULL];
    if (!envelopeData || envelopeData.length > kSyncGistMaxEnvelopeLength) {
        if (message) {
            *message = kSyncGistMsgTooLarge;
        }
        return NO;
    }
    NSString *content = [[NSString alloc] initWithData:envelopeData
                                              encoding:NSUTF8StringEncoding];
    BOOL creating = gistId.length == 0;
    NSMutableDictionary *body = [@{
        @"description" : kSyncGistGistDescription,
        @"files" : @{kSyncGistGistFileName : @{@"content" : content}},
    } mutableCopy];
    if (creating) {
        body[@"public"] = @NO;
    }
    NSString *path = creating
                         ? @"/gists"
                         : [@"/gists/" stringByAppendingString:gistId];
    LCSyncHTTPResult *result = [self
        performRequest:[self requestWithMethod:creating ? @"POST" : @"PATCH"
                                          path:path
                                         token:token
                                          body:body
                                          etag:nil]];
    if (!creating && result.status == 404) {
        // The Gist was deleted elsewhere; recreate it rather
        // than failing every sync with a permission message.
        return [self pushEnvelope:envelope
                            token:token
                           gistId:nil
                        outGistId:outGistId
                          outETag:outETag
                          message:message];
    }
    NSInteger expected = creating ? 201 : 200;
    if (result.status != expected) {
        if (message) {
            *message = [self messageForResult:result write:YES];
        }
        return NO;
    }
    NSDictionary *gist = LCSyncSafeDictionary([self jsonObjectFromResult:result]);
    NSString *resultId = LCSyncSafeString(gist[@"id"]);
    if (!LCIsValidGistId(resultId)) {
        resultId = gistId;
    }
    if (!LCIsValidGistId(resultId)) {
        if (message) {
            *message = kSyncGistMsgGeneric;
        }
        return NO;
    }
    if (outGistId) {
        *outGistId = resultId;
    }
    if (outETag) {
        *outETag = result.etag;
    }
    return YES;
}

- (BOOL)deleteGist:(NSString *)gistId
             token:(NSString *)token
           message:(NSString *_Nullable *_Nullable)message {
    NSString *path = [@"/gists/" stringByAppendingString:gistId];
    LCSyncHTTPResult *result = [self
        performRequest:[self requestWithMethod:@"DELETE"
                                          path:path
                                         token:token
                                          body:nil
                                          etag:nil]];
    if (result.status == 204 || result.status == 404) {
        return YES; // Already gone counts as deleted.
    }
    if (message) {
        *message = [self messageForResult:result write:YES];
    }
    return NO;
}

#pragma mark Envelope encode / decode

/// Encrypt merged entries under key material into an envelope.
- (NSDictionary *_Nullable)envelopeForEntries:(NSArray<NSDictionary *> *)entries
                                      keyData:(NSData *)keyData
                                         salt:(NSData *)salt
                                   iterations:(NSUInteger)iterations
                                      message:(NSString *_Nullable *_Nullable)message {
    NSDictionary *payload = LCUpdaterSyncPayloadDictionary(
        entries, [self deviceId], [NSDate date]);
    NSData *plaintext = payload
                            ? [NSJSONSerialization dataWithJSONObject:payload
                                                              options:0
                                                                error:NULL]
                            : nil;
    if (!plaintext) {
        if (message) {
            *message = kSyncGistMsgGeneric;
        }
        return nil;
    }
    NSError *error = nil;
    NSDictionary *envelope = LCUpdaterSyncEncryptDataWithKeyData(
        plaintext, keyData, salt, iterations, [self deviceId], [NSDate date],
        &error);
    if (!envelope) {
        if (message) {
            *message = error.code == LCUpdaterSyncCryptoErrorPayloadTooLarge
                           ? kSyncGistMsgTooLarge
                           : kSyncGistMsgGeneric;
        }
        return nil;
    }
    return envelope;
}

/// Decrypt and parse a remote envelope with key material.
- (LCUpdaterSyncMergeResult *_Nullable)parseEnvelope:(NSDictionary *)envelope
                                             keyData:(NSData *)keyData
                                                salt:(NSData *)salt
                                          iterations:(NSUInteger)iterations
                                             message:(NSString *_Nullable *_Nullable)message {
    NSError *error = nil;
    NSData *plaintext = LCUpdaterSyncDecryptEnvelopeWithKeyData(
        envelope, keyData, salt, iterations, &error);
    if (!plaintext) {
        if (message) {
            *message =
                error.code == LCUpdaterSyncCryptoErrorAuthenticationFailed
                    ? kSyncGistMsgWrongPassword
                    : kSyncGistMsgRemoteInvalid;
        }
        return nil;
    }
    id json = [NSJSONSerialization JSONObjectWithData:plaintext
                                              options:0
                                                error:NULL];
    NSDictionary *payload = LCSyncSafeDictionary(json);
    LCUpdaterSyncMergeResult *parsed = payload
        ? LCUpdaterSyncParsePayloadDictionary(payload, [NSDate date], NULL)
        : nil;
    if (!parsed) {
        if (message) {
            *message = kSyncGistMsgRemoteInvalid;
        }
        return nil;
    }
    return parsed;
}

/// Salt/iterations an envelope was written under (for deriving
/// key material from a password).
- (BOOL)envelope:(NSDictionary *)envelope
            salt:(NSData *_Nullable *_Nullable)salt
      iterations:(NSUInteger *_Nullable)iterations {
    NSData *decoded = [[NSData alloc]
        initWithBase64EncodedString:LCSyncSafeString(envelope[@"salt"]) ?: @""
                            options:0];
    NSNumber *iter = [envelope[@"iter"] isKindOfClass:[NSNumber class]]
                         ? envelope[@"iter"]
                         : nil;
    if (decoded.length != 16 || !iter || LCIsBoolNumber(iter)) {
        return NO;
    }
    if (salt) {
        *salt = decoded;
    }
    if (iterations) {
        *iterations = iter.unsignedIntegerValue;
    }
    return YES;
}

/// Push merged entries when they differ from the remote entries
/// (or always, when `force` — creation and re-keying). Outputs
/// the gist id / ETag to persist.
- (BOOL)pushEntries:(NSArray<NSDictionary *> *)entries
      remoteEntries:(NSArray<NSDictionary *> *_Nullable)remoteEntries
              force:(BOOL)force
              token:(NSString *)token
             gistId:(NSString *_Nullable)gistId
            keyData:(NSData *)keyData
               salt:(NSData *)salt
         iterations:(NSUInteger)iterations
          outGistId:(NSString *_Nullable *_Nullable)outGistId
            outETag:(NSString *_Nullable *_Nullable)outETag
            message:(NSString *_Nullable *_Nullable)message {
    if (!force && remoteEntries &&
        [LCCanonicalJSONString(entries) isEqualToString:
                                           LCCanonicalJSONString(
                                               remoteEntries) ?: @""]) {
        if (outGistId) {
            *outGistId = gistId;
        }
        return YES;
    }
    NSDictionary *envelope = [self envelopeForEntries:entries
                                              keyData:keyData
                                                 salt:salt
                                           iterations:iterations
                                              message:message];
    if (!envelope) {
        return NO;
    }
    return [self pushEnvelope:envelope
                        token:token
                       gistId:gistId
                    outGistId:outGistId
                      outETag:outETag
                      message:message];
}

#pragma mark Persisted sync state

- (void)persistEnabled:(BOOL)enabled
                gistId:(NSString *_Nullable)gistId
                  etag:(NSString *_Nullable)etag
             lastError:(NSString *_Nullable)lastError
           markSynced:(BOOL)markSynced {
    [self beginOwnWrite];
    [[self defaults] setBool:enabled forKey:kSyncGistEnabledKey];
    if (gistId) {
        [[self defaults] setObject:gistId forKey:kSyncGistGistIdKey];
    }
    if (etag) {
        [[self defaults] setObject:etag forKey:kSyncGistETagKey];
    } else if (gistId) {
        [[self defaults] removeObjectForKey:kSyncGistETagKey];
    }
    if (lastError.length) {
        [[self defaults] setObject:lastError forKey:kSyncGistLastErrorKey];
    } else {
        [[self defaults] removeObjectForKey:kSyncGistLastErrorKey];
    }
    if (markSynced) {
        [[self defaults] setDouble:[[NSDate date] timeIntervalSince1970]
                            forKey:kSyncGistLastSyncKey];
    }
    [self endOwnWrite];
    _lastFingerprint = [self configurationFingerprint];
}

- (void)recordFailure:(NSString *)message {
    [self setDefaultsObject:message forKey:kSyncGistLastErrorKey];
}

#pragma mark Sync flow

/// Pull-merge-apply-push with the cached key. Serial queue only.
- (BOOL)performSyncWithMessage:(NSString *_Nullable *_Nullable)message {
    if (!self.enabled) {
        if (message) {
            *message = kSyncGistMsgNotEnabled;
        }
        return NO;
    }
    NSString *token = [self tokenOrMessage:message];
    if (!token) {
        [self recordFailure:kSyncGistMsgNoToken];
        return NO;
    }
    [self loadKeyCacheIfNeeded];
    if (!_keyData) {
        if (message) {
            *message = kSyncGistMsgKeyUnavailable;
        }
        [self recordFailure:kSyncGistMsgKeyUnavailable];
        return NO;
    }
    NSString *storedETag = [[self defaults] stringForKey:kSyncGistETagKey];
    BOOL metaEmpty = [self loadMeta].count == 0;

    // With meta present, collect first: a clean local state can
    // take the ETag fast path and skip decrypt/merge entirely.
    NSArray *localEntries = nil;
    NSMutableSet *incomplete = [NSMutableSet set];
    BOOL dirty = YES;
    if (!metaEmpty) {
        localEntries = [self collectLocalEntriesDeferUnseen:NO
                                                      dirty:&dirty
                                            incompleteKinds:incomplete];
    }
    LCSyncRemote *remote = nil;
    NSString *failure = nil;
    if (![self fetchRemoteWithToken:token
                               etag:(!metaEmpty && !dirty) ? storedETag : nil
                             remote:&remote
                            message:&failure]) {
        if (message) {
            *message = failure;
        }
        [self recordFailure:failure ?: kSyncGistMsgGeneric];
        return NO;
    }
    if (remote.notModified) {
        [self persistEnabled:YES
                      gistId:remote.gistId
                        etag:remote.etag
                   lastError:nil
                 markSynced:YES];
        return YES;
    }

    NSArray *remoteEntries = @[];
    BOOL clockClamped = NO;
    if (!remote.notFound) {
        LCUpdaterSyncMergeResult *parsed =
            [self parseEnvelope:remote.envelope
                        keyData:_keyData
                           salt:_keySalt
                     iterations:_keyIterations
                        message:&failure];
        if (!parsed) {
            if (message) {
                *message = failure;
            }
            [self recordFailure:failure ?: kSyncGistMsgGeneric];
            return NO;
        }
        remoteEntries = parsed.entries;
        clockClamped = parsed.clockClamped;
    }
    if (!localEntries) {
        localEntries =
            [self collectLocalEntriesDeferUnseen:!remote.notFound
                                           dirty:NULL
                                 incompleteKinds:incomplete];
    }
    LCUpdaterSyncMergeResult *merged =
        LCUpdaterSyncMergeEntries(localEntries, remoteEntries, [NSDate date]);
    clockClamped = clockClamped || merged.clockClamped;

    NSString *outGistId = nil;
    NSString *outETag = remote.etag;
    if (![self pushEntries:merged.entries
             remoteEntries:remote.notFound ? nil : remoteEntries
                     force:remote.notFound
                     token:token
                    gistId:remote.notFound ? nil : remote.gistId
                   keyData:_keyData
                      salt:_keySalt
                iterations:_keyIterations
                 outGistId:&outGistId
                   outETag:&outETag
                   message:&failure]) {
        if (message) {
            *message = failure;
        }
        [self recordFailure:failure ?: kSyncGistMsgGeneric];
        return NO;
    }
    BOOL mismatch = NO;
    NSArray *final = [self applyAndSaveMeta:merged.entries
                              deferUnseen:metaEmpty && !remote.notFound
                            incompleteKinds:incomplete
                                   mismatch:&mismatch];
    NSString *warning = clockClamped ? kSyncGistMsgClockClamp
                                     : (mismatch ? kSyncGistMsgApplyWarning : nil);
    [self persistEnabled:YES
                  gistId:outGistId ?: remote.gistId
                    etag:outETag
               lastError:warning
             markSynced:YES];
    if (message) {
        *message = warning;
    }
    if (![LCCanonicalJSONString(final)
            isEqualToString:LCCanonicalJSONString(merged.entries) ?: @""]) {
        // Edited during the round-trip; push the difference soon.
        [self scheduleAutoSync];
    }
    return YES;
}

- (void)syncNowWithCompletion:(LCSyncCompletion)completion {
    __weak typeof(self) weakSelf = self;
    [self enqueueOperation:^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        NSString *message = nil;
        BOOL success = [strongSelf performSyncWithMessage:&message];
        if (success) {
            strongSelf->_lastFingerprint =
                [strongSelf configurationFingerprint];
        }
        [strongSelf finish:completion success:success message:message];
    }];
}

#pragma mark Enable / confirm

- (void)enableWithPassword:(NSString *)password
                completion:(LCSyncEnableCompletion)completion {
    __weak typeof(self) weakSelf = self;
    [self enqueueOperation:^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        void (^finish)(BOOL, BOOL, NSDictionary *, NSString *) =
            ^(BOOL success, BOOL needsConfirmation, NSDictionary *counts,
              NSString *message) {
                if (!completion) {
                    return;
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(success, needsConfirmation, counts, message);
                });
            };
        if (![password isKindOfClass:[NSString class]] || !password.length) {
            finish(NO, NO, nil, kSyncGistMsgWrongPassword);
            return;
        }
        NSString *failure = nil;
        NSString *token = [strongSelf tokenOrMessage:&failure];
        if (!token) {
            finish(NO, NO, nil, failure);
            return;
        }
        LCSyncRemote *remote = nil;
        if (![strongSelf fetchRemoteWithToken:token
                                         etag:nil
                                       remote:&remote
                                      message:&failure]) {
            finish(NO, NO, nil, failure ?: kSyncGistMsgGeneric);
            return;
        }

        if (remote.notFound) {
            // Creating the cloud copy: the password sets the
            // envelope strength, so it must pass assessment.
            if (!LCUpdaterSyncAssessPassword(password).acceptable) {
                finish(NO, NO, nil, kSyncGistMsgWeakPassword);
                return;
            }
            NSData *salt = [strongSelf randomSalt];
            NSData *keyData = salt
                ? LCUpdaterSyncDeriveKeyData(
                      password, salt, LCUpdaterSyncDefaultPBKDF2Iterations,
                      NULL)
                : nil;
            if (!keyData) {
                finish(NO, NO, nil, kSyncGistMsgGeneric);
                return;
            }
            NSMutableSet *incomplete = [NSMutableSet set];
            NSArray *local =
                [strongSelf collectLocalEntriesDeferUnseen:NO
                                                     dirty:NULL
                                           incompleteKinds:incomplete];
            LCUpdaterSyncMergeResult *merged = LCUpdaterSyncMergeEntries(
                local, @[], [NSDate date]);
            NSString *outGistId = nil;
            NSString *outETag = nil;
            if (![strongSelf pushEntries:merged.entries
                           remoteEntries:nil
                                   force:YES
                                   token:token
                                  gistId:nil
                                 keyData:keyData
                                    salt:salt
                              iterations:LCUpdaterSyncDefaultPBKDF2Iterations
                               outGistId:&outGistId
                                 outETag:&outETag
                                 message:&failure]) {
                finish(NO, NO, nil, failure ?: kSyncGistMsgGeneric);
                return;
            }
            [strongSelf adoptKeyData:keyData
                                salt:salt
                          iterations:LCUpdaterSyncDefaultPBKDF2Iterations];
            BOOL mismatch = NO;
            [strongSelf applyAndSaveMeta:merged.entries
                           deferUnseen:NO
                         incompleteKinds:incomplete
                                mismatch:&mismatch];
            [strongSelf persistEnabled:YES
                                gistId:outGistId
                                  etag:outETag
                             lastError:mismatch ? kSyncGistMsgApplyWarning : nil
                           markSynced:YES];
            finish(YES, NO, nil, mismatch ? kSyncGistMsgApplyWarning : nil);
            return;
        }

        // Existing cloud copy: derive from its salt and verify by
        // decrypting. Nothing is applied until confirmation,
        // unless this device is already enabled against this
        // same Gist (a plain re-sync).
        NSData *salt = nil;
        NSUInteger iterations = 0;
        if (![strongSelf envelope:remote.envelope
                             salt:&salt
                       iterations:&iterations]) {
            finish(NO, NO, nil, kSyncGistMsgRemoteInvalid);
            return;
        }
        NSData *keyData =
            LCUpdaterSyncDeriveKeyData(password, salt, iterations, NULL);
        LCUpdaterSyncMergeResult *parsed =
            keyData ? [strongSelf parseEnvelope:remote.envelope
                                        keyData:keyData
                                           salt:salt
                                     iterations:iterations
                                        message:&failure]
                    : nil;
        if (!parsed) {
            finish(NO, NO, nil, failure ?: kSyncGistMsgWrongPassword);
            return;
        }
        BOOL metaEmpty = [strongSelf loadMeta].count == 0;
        NSMutableSet *incomplete = [NSMutableSet set];
        NSArray *local =
            [strongSelf collectLocalEntriesDeferUnseen:metaEmpty
                                                 dirty:NULL
                                       incompleteKinds:incomplete];
        LCUpdaterSyncMergeResult *merged = LCUpdaterSyncMergeEntries(
            local, parsed.entries, [NSDate date]);
        BOOL clockClamped = parsed.clockClamped || merged.clockClamped;
        BOOL alreadyEnabledHere = strongSelf.enabled &&
            [strongSelf.gistId isEqualToString:remote.gistId] && !metaEmpty;
        if (!alreadyEnabledHere) {
            strongSelf->_pendingEntries = merged.entries;
            strongSelf->_pendingKeyData = keyData;
            strongSelf->_pendingKeySalt = salt;
            strongSelf->_pendingKeyIterations = iterations;
            strongSelf->_pendingGistId = remote.gistId;
            strongSelf->_pendingETag = remote.etag;
            strongSelf->_pendingClockClamped = clockClamped;
            strongSelf->_pendingDeferUnseen = metaEmpty;
            finish(YES, YES,
                   @{
                       @"local" : @(LCLiveEntryCount(local)),
                       @"remote" : @(LCLiveEntryCount(parsed.entries)),
                       @"merged" : @(LCLiveEntryCount(merged.entries)),
                   },
                   nil);
            return;
        }
        [strongSelf adoptKeyData:keyData salt:salt iterations:iterations];
        NSString *outGistId = nil;
        NSString *outETag = remote.etag;
        if (![strongSelf pushEntries:merged.entries
                       remoteEntries:parsed.entries
                               force:NO
                               token:token
                              gistId:remote.gistId
                             keyData:keyData
                                salt:salt
                          iterations:iterations
                           outGistId:&outGistId
                             outETag:&outETag
                             message:&failure]) {
            finish(NO, NO, nil, failure ?: kSyncGistMsgGeneric);
            return;
        }
        BOOL mismatch = NO;
        [strongSelf applyAndSaveMeta:merged.entries
                       deferUnseen:NO
                     incompleteKinds:incomplete
                            mismatch:&mismatch];
        NSString *warning = clockClamped ? kSyncGistMsgClockClamp
                                         : (mismatch ? kSyncGistMsgApplyWarning
                                                     : nil);
        [strongSelf persistEnabled:YES
                            gistId:outGistId ?: remote.gistId
                              etag:outETag
                         lastError:warning
                       markSynced:YES];
        finish(YES, NO, nil, warning);
    }];
}

- (void)confirmPendingEnableWithCompletion:(LCSyncCompletion)completion {
    __weak typeof(self) weakSelf = self;
    [self enqueueOperation:^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!strongSelf->_pendingEntries || !strongSelf->_pendingKeyData) {
            [strongSelf finish:completion success:NO message:kSyncGistMsgNoPending];
            return;
        }
        NSString *failure = nil;
        NSString *token = [strongSelf tokenOrMessage:&failure];
        if (!token) {
            [strongSelf finish:completion success:NO message:failure];
            return;
        }
        NSArray *pending = strongSelf->_pendingEntries;
        // Push first: a failed push leaves local data untouched
        // and the pending merge intact for a retry.
        NSString *outGistId = nil;
        NSString *outETag = strongSelf->_pendingETag;
        if (![strongSelf pushEntries:pending
                       remoteEntries:nil
                               force:YES
                               token:token
                              gistId:strongSelf->_pendingGistId
                             keyData:strongSelf->_pendingKeyData
                                salt:strongSelf->_pendingKeySalt
                          iterations:strongSelf->_pendingKeyIterations
                           outGistId:&outGistId
                             outETag:&outETag
                             message:&failure]) {
            [strongSelf finish:completion
                       success:NO
                       message:failure ?: kSyncGistMsgGeneric];
            return;
        }
        [strongSelf adoptKeyData:strongSelf->_pendingKeyData
                            salt:strongSelf->_pendingKeySalt
                      iterations:strongSelf->_pendingKeyIterations];
        BOOL mismatch = NO;
        NSArray *final =
            [strongSelf applyAndSaveMeta:pending
                           deferUnseen:strongSelf->_pendingDeferUnseen
                         incompleteKinds:[NSMutableSet set]
                                mismatch:&mismatch];
        NSString *warning = strongSelf->_pendingClockClamped
                                ? kSyncGistMsgClockClamp
                                : (mismatch ? kSyncGistMsgApplyWarning : nil);
        [strongSelf persistEnabled:YES
                            gistId:outGistId ?: strongSelf->_pendingGistId
                              etag:outETag
                         lastError:warning
                       markSynced:YES];
        strongSelf->_pendingEntries = nil;
        strongSelf->_pendingKeyData = nil;
        strongSelf->_pendingKeySalt = nil;
        strongSelf->_pendingGistId = nil;
        strongSelf->_pendingETag = nil;
        if (![LCCanonicalJSONString(final)
                isEqualToString:LCCanonicalJSONString(pending) ?: @""]) {
            [strongSelf scheduleAutoSync];
        }
        [strongSelf finish:completion success:YES message:warning];
    }];
}

#pragma mark Change / reset / disable

- (void)changePassword:(NSString *)oldPassword
           newPassword:(NSString *)newPassword
            completion:(LCSyncCompletion)completion {
    __weak typeof(self) weakSelf = self;
    [self enqueueOperation:^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!strongSelf.enabled) {
            [strongSelf finish:completion success:NO message:kSyncGistMsgNotEnabled];
            return;
        }
        if (!LCUpdaterSyncAssessPassword(newPassword).acceptable) {
            [strongSelf finish:completion
                       success:NO
                       message:kSyncGistMsgWeakPassword];
            return;
        }
        NSString *failure = nil;
        NSString *token = [strongSelf tokenOrMessage:&failure];
        if (!token) {
            [strongSelf finish:completion success:NO message:failure];
            return;
        }
        LCSyncRemote *remote = nil;
        if (![strongSelf fetchRemoteWithToken:token
                                         etag:nil
                                       remote:&remote
                                      message:&failure] ||
            remote.notFound) {
            [strongSelf finish:completion
                       success:NO
                       message:failure ?: kSyncGistMsgRemoteInvalid];
            return;
        }
        NSData *oldSalt = nil;
        NSUInteger oldIterations = 0;
        if (![strongSelf envelope:remote.envelope
                             salt:&oldSalt
                       iterations:&oldIterations]) {
            [strongSelf finish:completion
                       success:NO
                       message:kSyncGistMsgRemoteInvalid];
            return;
        }
        NSData *oldKey = LCUpdaterSyncDeriveKeyData(
            oldPassword ?: @"", oldSalt, oldIterations, NULL);
        LCUpdaterSyncMergeResult *parsed =
            oldKey ? [strongSelf parseEnvelope:remote.envelope
                                       keyData:oldKey
                                          salt:oldSalt
                                    iterations:oldIterations
                                       message:&failure]
                   : nil;
        if (!parsed) {
            [strongSelf finish:completion
                       success:NO
                       message:failure ?: kSyncGistMsgWrongPassword];
            return;
        }
        NSData *newSalt = [strongSelf randomSalt];
        NSData *newKey = newSalt
            ? LCUpdaterSyncDeriveKeyData(
                  newPassword, newSalt,
                  LCUpdaterSyncDefaultPBKDF2Iterations, NULL)
            : nil;
        if (!newKey) {
            [strongSelf finish:completion success:NO message:kSyncGistMsgGeneric];
            return;
        }
        BOOL metaEmpty = [strongSelf loadMeta].count == 0;
        NSMutableSet *incomplete = [NSMutableSet set];
        NSArray *local =
            [strongSelf collectLocalEntriesDeferUnseen:metaEmpty
                                                 dirty:NULL
                                       incompleteKinds:incomplete];
        LCUpdaterSyncMergeResult *merged = LCUpdaterSyncMergeEntries(
            local, parsed.entries, [NSDate date]);
        BOOL clockClamped = parsed.clockClamped || merged.clockClamped;
        NSString *outGistId = nil;
        NSString *outETag = nil;
        if (![strongSelf pushEntries:merged.entries
                       remoteEntries:nil
                               force:YES
                               token:token
                              gistId:remote.gistId
                             keyData:newKey
                                salt:newSalt
                          iterations:LCUpdaterSyncDefaultPBKDF2Iterations
                           outGistId:&outGistId
                             outETag:&outETag
                             message:&failure]) {
            // Remote still opens with the old password; the
            // cached key is left exactly as it was.
            [strongSelf finish:completion
                       success:NO
                       message:failure ?: kSyncGistMsgGeneric];
            return;
        }
        [strongSelf adoptKeyData:newKey
                            salt:newSalt
                      iterations:LCUpdaterSyncDefaultPBKDF2Iterations];
        BOOL mismatch = NO;
        [strongSelf applyAndSaveMeta:merged.entries
                       deferUnseen:metaEmpty
                     incompleteKinds:incomplete
                            mismatch:&mismatch];
        NSString *warning = clockClamped ? kSyncGistMsgClockClamp
                                         : (mismatch ? kSyncGistMsgApplyWarning
                                                     : nil);
        [strongSelf persistEnabled:YES
                            gistId:outGistId ?: remote.gistId
                              etag:outETag
                         lastError:warning
                       markSynced:YES];
        [strongSelf finish:completion success:YES message:warning];
    }];
}

- (void)resetWithNewPassword:(NSString *)password
                  completion:(LCSyncCompletion)completion {
    __weak typeof(self) weakSelf = self;
    [self enqueueOperation:^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!LCUpdaterSyncAssessPassword(password).acceptable) {
            [strongSelf finish:completion
                       success:NO
                       message:kSyncGistMsgWeakPassword];
            return;
        }
        NSString *failure = nil;
        NSString *token = [strongSelf tokenOrMessage:&failure];
        if (!token) {
            [strongSelf finish:completion success:NO message:failure];
            return;
        }
        // Locate the existing Gist so the reset PATCHes the same
        // id; its contents are never decrypted.
        NSString *gistId = strongSelf.gistId;
        if (!gistId &&
            ![strongSelf findGistIdWithToken:token
                                      gistId:&gistId
                                     message:&failure]) {
            [strongSelf finish:completion
                       success:NO
                       message:failure ?: kSyncGistMsgGeneric];
            return;
        }
        NSData *salt = [strongSelf randomSalt];
        NSData *keyData = salt
            ? LCUpdaterSyncDeriveKeyData(
                  password, salt, LCUpdaterSyncDefaultPBKDF2Iterations, NULL)
            : nil;
        if (!keyData) {
            [strongSelf finish:completion success:NO message:kSyncGistMsgGeneric];
            return;
        }
        NSMutableSet *incomplete = [NSMutableSet set];
        NSArray *local =
            [strongSelf collectLocalEntriesDeferUnseen:NO
                                                 dirty:NULL
                                       incompleteKinds:incomplete];
        LCUpdaterSyncMergeResult *merged =
            LCUpdaterSyncMergeEntries(local, @[], [NSDate date]);
        NSString *outGistId = nil;
        NSString *outETag = nil;
        if (![strongSelf pushEntries:merged.entries
                       remoteEntries:nil
                               force:YES
                               token:token
                              gistId:gistId
                             keyData:keyData
                                salt:salt
                          iterations:LCUpdaterSyncDefaultPBKDF2Iterations
                           outGistId:&outGistId
                             outETag:&outETag
                             message:&failure]) {
            if (gistId && [failure isEqualToString:kSyncGistMsgGistPermission]) {
                // Stored id may belong to another account now;
                // fall back to creating a fresh Gist once.
                if (![strongSelf pushEntries:merged.entries
                               remoteEntries:nil
                                       force:YES
                                       token:token
                                      gistId:nil
                                     keyData:keyData
                                        salt:salt
                                  iterations:
                                      LCUpdaterSyncDefaultPBKDF2Iterations
                                   outGistId:&outGistId
                                     outETag:&outETag
                                     message:&failure]) {
                    [strongSelf finish:completion
                               success:NO
                               message:failure ?: kSyncGistMsgGeneric];
                    return;
                }
            } else {
                [strongSelf finish:completion
                           success:NO
                           message:failure ?: kSyncGistMsgGeneric];
                return;
            }
        }
        [strongSelf adoptKeyData:keyData
                            salt:salt
                      iterations:LCUpdaterSyncDefaultPBKDF2Iterations];
        BOOL mismatch = NO;
        [strongSelf applyAndSaveMeta:merged.entries
                       deferUnseen:NO
                     incompleteKinds:incomplete
                            mismatch:&mismatch];
        [strongSelf persistEnabled:YES
                            gistId:outGistId
                              etag:outETag
                         lastError:mismatch ? kSyncGistMsgApplyWarning : nil
                       markSynced:YES];
        [strongSelf finish:completion
                   success:YES
                   message:mismatch ? kSyncGistMsgApplyWarning : nil];
    }];
}

- (void)disableDeletingRemote:(BOOL)deleteRemote
                   completion:(LCSyncCompletion)completion {
    __weak typeof(self) weakSelf = self;
    [self enqueueOperation:^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        BOOL success = YES;
        NSString *message = nil;
        BOOL deleted = NO;
        if (deleteRemote) {
            NSString *failure = nil;
            NSString *token = [strongSelf tokenOrMessage:&failure];
            NSString *gistId = strongSelf.gistId;
            BOOL findFailed = NO;
            if (token && !gistId) {
                findFailed = ![strongSelf findGistIdWithToken:token
                                                       gistId:&gistId
                                                      message:&failure];
            }
            if (!token || findFailed) {
                success = NO;
                message = kSyncGistMsgDeleteFailed;
            } else if (!gistId) {
                deleted = YES; // Nothing in the cloud to delete.
            } else if ([strongSelf deleteGist:gistId
                                        token:token
                                      message:&failure]) {
                deleted = YES;
            } else {
                success = NO;
                message = kSyncGistMsgDeleteFailed;
                LCUpdaterLog(@"Cloud Sync gist delete failed: %@",
                             failure ?: kSyncGistMsgGeneric);
            }
        }
        // Sync stops on this device either way; a failed delete
        // keeps the gist id so calling again retries it.
        [strongSelf beginOwnWrite];
        [[strongSelf defaults] setBool:NO forKey:kSyncGistEnabledKey];
        if (deleted) {
            [[strongSelf defaults] removeObjectForKey:kSyncGistGistIdKey];
            [[strongSelf defaults] removeObjectForKey:kSyncGistETagKey];
        }
        if (message) {
            [[strongSelf defaults] setObject:message forKey:kSyncGistLastErrorKey];
        } else {
            [[strongSelf defaults] removeObjectForKey:kSyncGistLastErrorKey];
        }
        [strongSelf endOwnWrite];
        [strongSelf forgetCachedKey];
        strongSelf->_pendingEntries = nil;
        strongSelf->_pendingKeyData = nil;
        strongSelf->_pendingKeySalt = nil;
        strongSelf->_pendingGistId = nil;
        strongSelf->_pendingETag = nil;
        @synchronized (strongSelf->_stateLock) {
            if (strongSelf->_debounceBlock) {
                dispatch_block_cancel(strongSelf->_debounceBlock);
                strongSelf->_debounceBlock = nil;
            }
        }
        strongSelf->_lastFingerprint =
            [strongSelf configurationFingerprint];
        [strongSelf finish:completion success:success message:message];
    }];
}

@end
