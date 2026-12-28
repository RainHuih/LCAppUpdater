// LCAppUpdater — cloud sync engine over a private GitHub Gist (#35).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Design notes:
//  * One serial queue runs every operation (network, PBKDF2,
//    collect/merge/apply), so syncs never overlap and the cached
//    key / pending-merge state needs no further locking. Public
//    completions always run on the main queue.
//  * Every push is pull-merge-apply-push: a layer this device
//    excludes (translation / UI prefs) is never applied here,
//    and the remote entries ride through the merge untouched —
//    with one exception: turning translation off purges the
//    layer from the cloud copy (see kSyncGistTranslationPurgeKey).
//    The purge is a rotation, not a tombstone PATCH: the merged
//    non-translation entries go to a NEW private Gist and the
//    old Gist plus duplicates are deleted, because a PATCH
//    would leave the pre-purge envelope — API keys included —
//    in the old Gist's revision history, decryptable with the
//    (unchanged) sync password forever.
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
//  * Password change/reset never PATCH the old Gist: the new
//    envelope goes to a fresh private Gist, is read back and
//    verified, its id persisted, and only then are the old Gist
//    and duplicates deleted. PATCHing would leave the old
//    ciphertext in the Gist's revision history, decryptable
//    with the old password forever.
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
static const NSTimeInterval kSyncGistRequestTimeout = 25;
static const NSUInteger kSyncGistMaxResponseLength = 4 * 1024 * 1024;
/// The Gist API truncates file content above 1 MB on read and
/// offers only a raw_url outside api.github.com, which this
/// engine never calls. Refuse to write an envelope it could not
/// read back.
static const NSUInteger kSyncGistMaxEnvelopeLength = 1000000;
static const NSTimeInterval kSyncGistForegroundPullInterval = 5 * 60;
/// A pending first-enable merge (and its key material) expires
/// this long after enable prepared it, confirmed or not.
static const NSTimeInterval kSyncGistPendingEnableExpiry = 15 * 60;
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
/// Set when translation sync is turned off: the next sync
/// round rotates the cloud copy to a new private Gist without
/// the translation layer and deletes the old Gist (plus
/// duplicates), so API keys are removed from the cloud copy
/// including its revision history, not merely stopped
/// (Hui 2026-12-26). Cleared after the purged copy is
/// verified in place, or if the layer is turned back on
/// first. A failed old-copy deletion is tracked by the
/// pending-cleanup marker, not by keeping this set (that
/// would re-rotate on every round).
static NSString *const kSyncGistTranslationPurgeKey =
    @"LCAppUpdaterSyncTranslationPurgePending";
/// Stamp of the last translation purge that landed. Kept
/// after the pending marker clears so collect keeps
/// emitting the purge tombstone: without it, replaying a
/// pre-purge envelope (gist revision / backup written back
/// by a token holder) resurrected the purged keys, the
/// live entry winning unopposed once the layer was
/// excluded and no tombstone was emitted anymore. Cleared
/// when a live translation entry stamped after it lands
/// (keys legitimately re-added), or with the rest of the
/// sync state on a proven delete.
static NSString *const kSyncGistTranslationPurgedAtKey =
    @"LCAppUpdaterSyncTranslationPurgedAt";
/// Quarantined local entries {entryKey: valueHash}: an
/// unchanged quarantined entry must not read as a genuine
/// edit every round (infinite auto-sync loop).
static NSString *const kSyncGistQuarantineKey =
    @"LCAppUpdaterSyncQuarantinedEntries";
static NSString *const kSyncGistDeviceIdKey = @"LCAppUpdaterSyncDeviceId";
static NSString *const kSyncGistMetaKey = @"LCAppUpdaterSyncMeta";
/// Per-kind hash snapshot captured synchronously when a layer is
/// toggled off: { kind: { entryKey: hash } }. Hashes only, like
/// the meta store. Consumed by captureExcludedLayerBaseline.
static NSString *const kSyncGistExcludedSnapshotKey =
    @"LCAppUpdaterSyncExcludedBaselineSnapshot";
static NSString *const kSyncGistClockWarnedKey =
    @"LCAppUpdaterSyncClockWarnedAt";
static NSString *const kSyncGistConflictWarnedKey =
    @"LCAppUpdaterSyncConflictWarnedAt";
static NSString *const kSyncGistPendingWarningKey =
    @"LCAppUpdaterSyncPendingWarning";
/// Gist ids of rotated-to copies whose predecessor copies have
/// not yet been confirmed deleted, stored as an array (the
/// legacy single NSString migrates on read). A set, not a
/// slot: a later rotation appends its id instead of
/// overwriting a stranded earlier marker, and an id leaves
/// only when its cleanup is proven (its duplicate deletion
/// completed, or the copy itself was actually deleted).
/// Written before the new id is persisted,
/// so a crash, a readback verify failure, or a failed deletion
/// during password rotation cannot silently leave an old copy
/// decryptable with the old password: the next successful sync
/// retries the cleanup and the old-copy warning stays pinned
/// until it lands. Only acted on for the id matching the
/// stored Gist id (a rotation that died before persisting its
/// id must not delete the still-current copy); a mismatched
/// marker is stranded, not dropped — the warning stays pinned (see
/// lastErrorText / resolveWarning) until this device re-adopts
/// the marker copy and the cleanup lands, or every copy is
/// deleted. Account switches and crash windows must not
/// silently strand an old-password copy.
static NSString *const kSyncGistPendingCleanupKey =
    @"LCAppUpdaterSyncPendingCleanupGistId";
/// Subset of the pending-cleanup ids whose cleanup is a
/// translation purge rotation rather than a password
/// rotation, so the pinned warning names what the stranded
/// old copy may still contain (removed API keys, under the
/// current password) instead of claiming an old password.
static NSString *const kSyncGistPendingCleanupPurgeIdsKey =
    @"LCAppUpdaterSyncPendingCleanupPurgeGistIds";
/// Per-marker cleanup proof state:
/// {markerId: {expected: [old/duplicate ids that must be
/// proven gone], deletable: [ids already merged into the
/// keep copy, so a retry may delete them without decrypting
/// them again], purgeAt: toggle stamp, purgeValid: @YES
/// while the marker copy is still proven purged}}.
/// A marker without info is legacy: its old copies are
/// unknown, so cleanup can only prove what it lists/merges
/// now and must not claim more.
static NSString *const kSyncGistPendingCleanupInfoKey =
    @"LCAppUpdaterSyncPendingCleanupInfo";
/// Sync Gist ids this device has seen in its own account's
/// listing in a cleanup/duplicate context. A known id that
/// later disappears from the listing (file added,
/// description changed) is unproven, not complete.
static NSString *const kSyncGistKnownGistIdsKey =
    @"LCAppUpdaterSyncKnownGistIds";
/// GitHub account id (numeric) this device's sync copy
/// belongs to, recorded when the copy is established.
/// A token switched to another account is then detected
/// instead of silently adopting/creating/deleting there.
static NSString *const kSyncGistAccountIdKey =
    @"LCAppUpdaterSyncAccountId";
/// Set once a sync round has established local meta (or a
/// legitimately empty configuration synced cleanly), so an
/// empty meta store is never misread as "never synced".
static NSString *const kSyncGistMetaEstablishedKey =
    @"LCAppUpdaterSyncMetaEstablished";
/// Last duplicate-copy listing (throttled discovery while a
/// stored Gist id exists; see checkForDuplicateGists...).
static NSString *const kSyncGistDuplicateCheckKey =
    @"LCAppUpdaterSyncDuplicateCheckAt";
static const NSTimeInterval kSyncGistDuplicateCheckInterval =
    24 * 60 * 60;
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
/// Per-provider translation key storage, for the provider-
/// bound fingerprint hashes. Must match LCUpdaterTranslation:
/// Keychain account "TranslationAPIKey.<provider>" under the
/// LCAppUpdater service, plaintext fallback defaults key
/// "LCAppUpdaterTranslationAPIKey.<provider>", plus the
/// legacy single-account pair without the provider suffix.
static NSString *const kSyncGistTranslationKeychainAccountPrefix =
    @"TranslationAPIKey.";
static NSString *const kSyncGistTranslationFallbackKeyPrefix =
    @"LCAppUpdaterTranslationAPIKey.";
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
static NSString *const kSyncGistMsgPublicGist =
    @"The cloud copy is in a public Gist. Cloud Sync only uses a private Gist; delete the public copy or reset Cloud Sync.";
static NSString *const kSyncGistMsgDuplicateGists =
    @"Multiple cloud sync copies were found. The most recently updated private copy is used.";
static NSString *const kSyncGistMsgPublicDuplicateGists =
    @"A public cloud sync copy was found. It was not used and has not been deleted; the most recently updated private copy is used. Delete the public LCAppUpdater sync Gist in GitHub, or change the sync password, reset, or delete the cloud copy to remove it.";
static NSString *const kSyncGistMsgKeyMemoryOnly =
    @"The sync key could not be saved in the Keychain. It is kept in memory only, so you will need your password after restarting the app.";
static NSString *const kSyncGistMsgKeyForgetFailed =
    @"Cloud Sync is off, but the saved sync key could not be removed from the Keychain.";
static NSString *const kSyncGistMsgCloudNotFound =
    @"The cloud copy was not found for this GitHub account. Check the token account, then enable Cloud Sync again to create a new copy.";
static NSString *const kSyncGistMsgEditedDuringSync =
    @"Settings changed during sync and will be pushed on the next sync.";
static NSString *const kSyncGistMsgConflictLoss =
    @"Some changes on this device were overwritten by newer changes from another device during sync.";
static NSString *const kSyncGistMsgVerifyFailed =
    @"The cloud copy could not be verified after pushing. Cloud Sync will check again on the next sync.";
static NSString *const kSyncGistMsgOldCopyRemains =
    @"The new cloud copy is in use, but an older cloud copy could not be deleted and may still open with the old password. Delete the older LCAppUpdater sync Gist in GitHub, or change the password again.";
static NSString *const kSyncGistMsgPurgeOldCopyRemains =
    @"The purged cloud copy is in use, but an older cloud copy could not be deleted and may still contain the translation API keys you removed. Delete the older LCAppUpdater sync Gist in GitHub; Cloud Sync will keep retrying the deletion.";
static NSString *const kSyncGistMsgDuplicateUnmerged =
    @"Multiple cloud sync copies were found, but one could not be merged or deleted. It was left in place so its data is not lost; delete the other LCAppUpdater sync Gists in GitHub manually if they are not needed.";
static NSString *const kSyncGistMsgDuplicateGistsKeptCurrent =
    @"Multiple cloud sync copies were found. This device keeps using its current copy and has not deleted the others, which may include a public copy. Enable Cloud Sync again with your sync password to merge them, delete the other LCAppUpdater sync Gists in GitHub, or change the sync password, reset, or delete the cloud copy to remove them.";
// Format keys: the engine appends "\n" + detail (kind/id or the
// largest kinds); the UI localizes the format and substitutes.
static NSString *const kSyncGistMsgRemoteDroppedFormat =
    @"The cloud copy contains sync entries this version cannot read (%@). Cloud Sync stopped so they are not deleted.";
static NSString *const kSyncGistMsgLocalDroppedOverlapFormat =
    @"A local sync entry cannot be synced (%@) and also exists in the cloud copy. Cloud Sync stopped so neither copy is overwritten.";
static NSString *const kSyncGistMsgLocalQuarantinedFormat =
    @"A local sync entry cannot be synced and was left out (%@). It stays on this device only.";
static NSString *const kSyncGistMsgTooManyEntries =
    @"The sync data has too many entries. Cloud Sync stopped so entries are not deleted.";
static NSString *const kSyncGistMsgTooLargeFormat =
    @"The sync data is too large. Largest: %@. Remove some synced items and try again.";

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

/// Deep copy with NSNull members removed. The sanitizer
/// already strips nulls from synced entries; this is the
/// apply-side belt for values that reach defaults without
/// passing it (grafted future fields): NSNull is not a
/// property-list type and NSUserDefaults throws on it.
static id LCValueByStrippingNulls(id value) {
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        for (id key in (NSDictionary *)value) {
            id clean = LCValueByStrippingNulls(value[key]);
            if (clean) {
                result[key] = clean;
            }
        }
        return [result copy];
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *result = [NSMutableArray array];
        for (id element in (NSArray *)value) {
            id clean = LCValueByStrippingNulls(element);
            if (clean) {
                [result addObject:clean];
            }
        }
        return [result copy];
    }
    return [value isKindOfClass:[NSNull class]] ? nil : value;
}

/// The identity collect/apply/meta agree on for tweak paths
/// and bundle ids: trimmed and lowercased, matching the
/// sanitizer's trim + lowercase binding. Collecting the
/// untrimmed spelling made one store item two identities
/// (collect/meta vs sanitized merge), duplicating registry
/// entries and restamping every round.
static NSString *LCTrimmedLowercaseID(NSString *entryID) {
    return [entryID
               stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        .lowercaseString;
}

/// Tweak sync identity: trimmed/lowercased with the
/// ".disabled" file-state suffix stripped, matching the
/// sanitizer's canonicalization. Collect/meta/apply must
/// all derive this spelling or one binding is two ids
/// (enabled vs disabled) fighting in the registry.
static NSString *LCTweakSyncID(NSString *path) {
    NSString *lower = LCTrimmedLowercaseID(path ?: @"");
    if ([lower hasSuffix:@".disabled"]) {
        lower = [lower substringToIndex:
                     lower.length - @".disabled".length];
    }
    return lower;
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
/// X-OAuth-Scopes response header (classic PATs only; fine-grained
/// tokens omit it, in which case this stays nil).
@property (nonatomic, copy, nullable) NSString *oauthScopes;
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
                   [url.host.lowercaseString isEqualToString:@"api.github.com"] &&
                   (!url.port || url.port.integerValue == 443) &&
                   !url.user.length && !url.password.length;
    if (!allowed) {
        completionHandler(nil);
        return;
    }
    // Even a same-host redirect gets a copy without Authorization:
    // the token is re-added only by requestWithMethod: for the
    // original api.github.com URL, never carried across a redirect
    // the server chose. (GitHub's API redirects are same-host and
    // unauthenticated-safe for the Gist endpoints used here; a
    // 401/403 answer is mapped to a token message, not retried
    // with the credential attached to a server-chosen URL.)
    NSMutableURLRequest *stripped = [request mutableCopy];
    [stripped setValue:nil forHTTPHeaderField:@"Authorization"];
    completionHandler(stripped);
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
@property (nonatomic, assign) BOOL isPublic;
@end

@implementation LCSyncRemote
@end

#pragma mark - Engine

@interface LCUpdaterGistSync ()
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSObject *stateLock;
@property (nonatomic, assign) BOOL started;
@property (nonatomic, assign) BOOL autoSyncScheduled;
@property (nonatomic, assign) NSUInteger autoSyncFailures;
@property (nonatomic, strong, nullable) dispatch_block_t debounceBlock;
// Layer set pinned for the operation currently running on the
// serial queue (see runPinnedOperation:). Guarded by stateLock:
// apply/collect read it from the main queue while the sync
// queue waits in performOnMainQueueSync.
@property (nonatomic, strong, nullable) NSSet<NSString *> *pinnedIncludedKinds;
@property (nonatomic, assign) NSUInteger includedKindsPinDepth;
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
@property (nonatomic, assign) BOOL pendingDeferChanged;
@property (nonatomic, assign) BOOL pendingCreateNew;
@property (nonatomic, strong, nullable) NSDate *pendingDate;
// Duplicate copies merged into the pending enable merge:
// the merged remote entries (main + duplicates), which
// duplicate ids merged cleanly (deletable after confirm
// pushes), every candidate id seen, and each merged
// duplicate's envelope fingerprint at merge time. Confirm
// re-verifies the fingerprint before deleting: a duplicate
// another device pushed to meanwhile is left in place
// instead of deleting entries this merge never saw. The
// password itself is never retained.
@property (nonatomic, strong, nullable)
    NSArray<NSDictionary *> *pendingDuplicateRemoteEntries;
@property (nonatomic, strong, nullable)
    NSSet<NSString *> *pendingDuplicateAllowedIds;
@property (nonatomic, strong, nullable)
    NSSet<NSString *> *pendingDuplicateExpectedIds;
@property (nonatomic, strong, nullable)
    NSDictionary<NSString *, NSString *>
        *pendingDuplicateFingerprints;
@property (nonatomic, assign) BOOL keyMemoryOnly;
@property (nonatomic, assign) BOOL duplicateGistsFound;
@property (nonatomic, assign) BOOL publicGistsFound;
// Duplicate discovery while a stored id exists keeps using
// the stored copy, so the warning must not claim the most
// recently updated copy is used.
@property (nonatomic, assign) BOOL duplicateKeptCurrentFound;
// Bumped synchronously when the user turns sync off, so an
// operation captured before the toggle aborts before its
// next push instead of landing after the switch went off.
// Guarded by stateLock; activeGeneration is serial-queue only.
@property (nonatomic, assign) NSUInteger disableGeneration;
@property (nonatomic, assign) NSUInteger activeGeneration;
@property (nonatomic, strong, nullable) dispatch_block_t recheckBlock;
@property (nonatomic, copy, nullable) NSString *cachedDeviceId;
// Duplicate copies merged by the current operation, for the
// pending-cleanup retry that follows it (serial queue only).
@property (nonatomic, strong, nullable)
    NSMutableSet<NSString *> *duplicateAllowedIds;
@property (nonatomic, strong, nullable)
    NSMutableSet<NSString *> *duplicateExpectedIds;
// GitHub account id verified for the current operation.
@property (nonatomic, strong, nullable) NSNumber *verifiedAccountId;
- (NSMutableDictionary<NSString *, NSDictionary *> *)
    collectRawValuesWithIncompleteKinds:
        (NSMutableSet<NSString *> *_Nullable)incompleteKinds
                 includeExcludedLayers:(BOOL)includeExcludedLayers;
- (NSMutableDictionary<NSString *, NSDictionary *> *)
    collectRawValuesWithIncompleteKinds:
        (NSMutableSet<NSString *> *_Nullable)incompleteKinds
                       unreadableKeys:
                           (NSMutableSet<NSString *> *_Nullable)unreadableKeys
                      unreadableKinds:
                          (NSMutableSet<NSString *> *_Nullable)unreadableKinds
                 includeExcludedLayers:(BOOL)includeExcludedLayers;
- (NSMutableDictionary<NSString *, NSDictionary *> *)loadMeta;
- (void)captureExcludedLayerBaseline;
- (NSArray<NSString *> *)pendingCleanupGistIds;
- (NSString *_Nullable)pendingCleanupWarningMessage;
- (BOOL)hasSyncedBefore;
- (NSArray<NSString *> *)translationKeyHashes;
- (void)invalidatePurgeMarkers;
- (void)invalidatePurgeMarkerForGistId:(NSString *_Nullable)gistId;
- (BOOL)purgeCopyStillPurgedForGistId:(NSString *_Nullable)gistId
                         liveStamp:(long long)liveStamp;
- (NSArray<NSString *> *)knownSyncGistIds;
- (void)recordKnownSyncGistIds:(NSArray<NSString *> *)gistIds;
- (void)removeKnownSyncGistIds:(NSSet<NSString *> *)gistIds;
- (NSDictionary *)pendingCleanupInfo;
- (void)storePendingCleanupInfo:(NSDictionary *)info;
- (NSDictionary *_Nullable)pendingCleanupInfoForMarker:(NSString *)markerId;
- (void)addPendingCleanupGistId:(NSString *)gistId
                          purge:(BOOL)purge
                        purgeAt:(long long)purgeAt
                    expectedIds:(NSSet<NSString *> *_Nullable)expectedIds
                   deletableIds:(NSSet<NSString *> *_Nullable)deletableIds;
- (NSNumber *_Nullable)fetchAccountIdWithToken:(NSString *)token;
- (LCUpdaterGistSyncAccountProvenance)accountProvenanceWithToken:
    (NSString *)token;
- (BOOL)fetchGist:(NSString *)gistId
            token:(NSString *)token
             etag:(NSString *_Nullable)etag
      allowPublic:(BOOL)allowPublic
           remote:(LCSyncRemote *_Nullable *_Nullable)remote
          message:(NSString *_Nullable *_Nullable)message;
- (NSString *_Nullable)deleteDuplicateGistsExcept:(NSString *)keepGistId
                                            token:(NSString *)token
                                   warningMessage:(NSString *)warningMessage
                                      expectedIds:
                                          (NSSet<NSString *> *_Nullable)expectedIds
                                       allowedIds:
                                           (NSSet<NSString *> *_Nullable)allowedIds
                                       deletedIds:
                                           (NSSet<NSString *> *_Nullable *_Nullable)
                                               deletedIds;
- (NSArray<NSDictionary *> *)entriesByPreservingFutureFieldsInMerged:
                                  (NSArray<NSDictionary *> *)merged
                                                         fromRemote:
                                                             (NSArray<NSDictionary *> *_Nullable)
                                                                 remoteEntries;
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
    // Type-guarded: a junk-typed defaults value (array/dict)
    // must not crash on boolValue; it reads as the default.
    return LCUpdaterSyncSafeBoolValue(stored, YES);
}

- (void)setIncludeTranslation:(BOOL)includeTranslation {
    [self setLayerIncluded:includeTranslation
               defaultsKey:kSyncGistIncludeTranslationKey
                      kind:LCUpdaterSyncKindTranslation];
}

- (BOOL)includeUIPrefs {
    return [[self defaults] boolForKey:kSyncGistIncludeUIPrefsKey];
}

- (void)setIncludeUIPrefs:(BOOL)includeUIPrefs {
    [self setLayerIncluded:includeUIPrefs
               defaultsKey:kSyncGistIncludeUIPrefsKey
                      kind:LCUpdaterSyncKindUIPrefs];
}

/// Toggle one sync layer. Turning it off captures the layer's
/// local baseline synchronously, before the flag flips: a
/// per-kind hash snapshot is persisted and its application to
/// the meta store is enqueued on the serial queue. Without the
/// snapshot, baseline capture waited for the next sync round,
/// so an edit (or a toggle back on) in between was mistaken for
/// the exclusion-time state and could overwrite another device.
/// The snapshot is hashes only. When the layer cannot be read
/// faithfully right now no snapshot is taken and the next sync
/// captures from the then-current state, as before.
- (void)setLayerIncluded:(BOOL)included
             defaultsKey:(NSString *)defaultsKey
                    kind:(NSString *)kind {
    BOOL wasIncluded = [kind isEqualToString:LCUpdaterSyncKindTranslation]
                           ? self.includeTranslation
                           : self.includeUIPrefs;
    BOOL snapshotStored = NO;
    if (wasIncluded && !included &&
        (self.enabled || [self loadMeta].count > 0 ||
         [[self defaults] boolForKey:kSyncGistMetaEstablishedKey])) {
        NSMutableSet<NSString *> *incomplete = [NSMutableSet set];
        NSDictionary *values =
            [self collectRawValuesWithIncompleteKinds:incomplete
                               includeExcludedLayers:YES];
        if ([incomplete containsObject:kind]) {
            LCUpdaterLog(@"Cloud Sync layer %@ toggled off while "
                         @"unreadable; baseline capture deferred",
                         kind);
        } else {
            NSMutableDictionary *hashes = [NSMutableDictionary dictionary];
            for (NSString *key in values) {
                NSDictionary *raw = values[key];
                if (![raw[@"kind"] isEqualToString:kind]) {
                    continue;
                }
                NSString *hash = LCValueHash(raw[@"value"]);
                if (hash.length) {
                    hashes[key] = hash;
                }
            }
            // Singleton layer absent at toggle-off: record the
            // absence itself (lh = "") as the baseline. Without
            // it, a value created while excluded had no baseline
            // record, so the first capture during exclusion
            // adopted the created value as the epoch-1 baseline
            // and re-enabling deferred it silently to another
            // device's entry — no genuine edit, no conflict
            // warning. With the absence baseline, creation while
            // excluded reads as an edit (lh "" != hash).
            NSString *singletonKey = LCEntryKey(kind, kind);
            if (!hashes[singletonKey]) {
                hashes[singletonKey] = @"";
            }
            NSMutableDictionary *snapshots = [LCSyncSafeDictionary(
                [[self defaults]
                    dictionaryForKey:kSyncGistExcludedSnapshotKey])
                mutableCopy] ?: [NSMutableDictionary dictionary];
            snapshots[kind] = hashes;
            [self setDefaultsObject:snapshots
                             forKey:kSyncGistExcludedSnapshotKey];
            snapshotStored = YES;
        }
    }
    [[self defaults] setBool:included forKey:defaultsKey];
    if ([kind isEqualToString:LCUpdaterSyncKindTranslation]) {
        if (wasIncluded && !included) {
            // Recorded even before the first enable (no gistId
            // yet): joining an existing cloud copy afterwards
            // must still purge its translation entries, as the
            // toggle-off alert promises. A purge recorded with
            // no copy to purge is cleared by the first round
            // that lands without live translation entries.
            // Fixed toggle-time stamp: re-stamping now on
            // every collect could delete keys another
            // device re-added after the purge.
            [[self defaults] setObject:@((long long)
                [[NSDate date] timeIntervalSince1970])
                              forKey:kSyncGistTranslationPurgeKey];
            if (self.enabled) {
                [self scheduleAutoSync];
            }
        } else if (included) {
            [[self defaults] removeObjectForKey:
                                 kSyncGistTranslationPurgeKey];
            if (!wasIncluded) {
                // Re-opening translation re-uploads the keys
                // into the purge-rotation copy, so its
                // revision history holds them again: any
                // purge marker naming it no longer proves a
                // purged copy, and the next purge must
                // rotate instead of tombstone-PATCHing it.
                // The pending-cleanup marker itself (and its
                // warning) stays until the old copies are
                // proven deleted.
                [self invalidatePurgeMarkers];
            }
            // Re-enabling after this device's own purge: the
            // meta record is an excluded tombstone (x/del, this
            // device) and collect would defer the untouched
            // local keys to it forever, so the layer could
            // never sync again until edited. Drop the exclusion
            // baseline (serial order, after any toggle-off
            // capture) so collect resurrects the local state
            // as a genuine edit. A tombstone from another
            // device keeps deferring: re-enabling here does
            // not resurrect keys another device deleted.
            __weak typeof(self) weakSelf = self;
            if (!wasIncluded) {
                [self enqueueOperation:^{
                    LCUpdaterGistSync *strongSelf = weakSelf;
                    if (!strongSelf) {
                        return;
                    }
                    NSMutableDictionary *meta = [strongSelf loadMeta];
                    NSString *key = LCEntryKey(
                        LCUpdaterSyncKindTranslation, @"translation");
                    NSMutableDictionary *record =
                        [meta[key] mutableCopy];
                    if ([record[@"del"] boolValue] &&
                        [record[@"x"] boolValue] &&
                        [record[@"d"] isEqualToString:
                            [strongSelf deviceId]]) {
                        [record removeObjectForKey:@"x"];
                        [record removeObjectForKey:@"e"];
                        [record removeObjectForKey:@"lh"];
                        meta[key] = record;
                        [strongSelf saveMeta:meta];
                    }
                }];
            }
        }
    }
    if (snapshotStored) {
        // Apply the snapshot to meta in serial order with sync
        // operations. If the app dies first, the persisted
        // snapshot is consumed by the next sync instead. This
        // also covers toggling straight back on: the baseline
        // still lands, so edits made while excluded defer
        // correctly instead of stamping "now".
        __weak typeof(self) weakSelf = self;
        [self enqueueOperation:^{
            [weakSelf captureExcludedLayerBaseline];
        }];
    }
}

- (NSDate *_Nullable)lastSyncDate {
    double stored = [[self defaults] doubleForKey:kSyncGistLastSyncKey];
    return stored > 0 ? [NSDate dateWithTimeIntervalSince1970:stored] : nil;
}

- (NSString *_Nullable)lastErrorText {
    // A recorded pending cleanup pins the old-copy warning
    // above whatever transient error was recorded last (e.g.
    // CloudNotFound after an account switch): the stranded
    // old-password copy is the fact that must not be washed
    // away. The transient failure still reaches the user via
    // the operation's completion message.
    NSString *cleanupWarning = [self pendingCleanupWarningMessage];
    if (cleanupWarning) {
        return cleanupWarning;
    }
    NSString *stored = [[self defaults] stringForKey:kSyncGistLastErrorKey];
    return stored.length ? stored : nil;
}

- (NSString *_Nullable)gistId {
    NSString *stored = [[self defaults] stringForKey:kSyncGistGistIdKey];
    return LCIsValidGistId(stored) ? stored : nil;
}

/// Any surviving evidence this device synced before. An empty
/// meta store alone is not that evidence's absence: meta is
/// legitimately empty for an empty configuration and can be
/// lost independently, and misreading either as a first join
/// defers genuine edits to epoch 1 and skips the
/// account-change confirmation when creating a copy.
- (BOOL)hasSyncedBefore {
    return LCUpdaterGistSyncHasSyncedBefore(
        self.gistId.length > 0, [self loadMeta].count,
        self.lastSyncDate != nil,
        [[self defaults] boolForKey:kSyncGistMetaEstablishedKey]);
}

- (NSUInteger)currentDisableGeneration {
    @synchronized (_stateLock) {
        return _disableGeneration;
    }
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
    // Baseline for the debounce gate, computed off the
    // caller's (main) queue: canonical JSON over every
    // collectable store + Keychain key hashes is a cold-
    // start frame. A defaults change landing before the
    // baseline compares against nil and schedules a sync —
    // one extra round, never a lost edit.
    __weak typeof(self) weakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf setLastFingerprintLocked:
            [strongSelf configurationFingerprint]];
        [strongSelf pullIfStale];
    });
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

- (NSString *_Nullable)lastFingerprintLocked {
    @synchronized (_stateLock) {
        return _lastFingerprint;
    }
}

- (void)setLastFingerprintLocked:(NSString *_Nullable)fingerprint {
    @synchronized (_stateLock) {
        _lastFingerprint = fingerprint;
    }
}

- (void)userDefaultsDidChange {
    if (!self.enabled) {
        return;
    }
    if ([self ownWriteInProgressOrRecent]) {
        // A user edit can land inside the own-write suppression
        // window; dropping the notification would lose it until
        // the next foreground sync. Recheck once the window ends
        // instead of dropping it.
        [self scheduleDefaultsRecheck];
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
            if ([fingerprint isEqualToString:
                                 [strongSelf lastFingerprintLocked]]) {
                return;
            }
            // Advance the baseline at schedule time, not after
            // the sync: an edit during the sync then differs
            // from the baseline and schedules its own push.
            [strongSelf setLastFingerprintLocked:fingerprint];
            [strongSelf scheduleAutoSync];
        });
        _debounceBlock = block;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(kSyncGistDefaultsDebounceInterval *
                                           NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), block);
}

/// Post-suppression recheck: fingerprint first, then a genuine
/// local-edit check against meta (an edit applied over during the
/// suppression window changes neither the fingerprint baseline
/// nor the notification stream, but it does differ from meta).
- (void)scheduleDefaultsRecheck {
    dispatch_block_t block;
    @synchronized (_stateLock) {
        if (_recheckBlock) {
            return;
        }
        __weak typeof(self) weakSelf = self;
        block = dispatch_block_create(0, ^{
            LCUpdaterGistSync *strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            @synchronized (strongSelf->_stateLock) {
                strongSelf->_recheckBlock = nil;
            }
            if (!strongSelf.enabled) {
                return;
            }
            NSString *fingerprint = [strongSelf configurationFingerprint];
            if (![fingerprint isEqualToString:
                                  [strongSelf lastFingerprintLocked]]) {
                [strongSelf setLastFingerprintLocked:fingerprint];
                [strongSelf scheduleAutoSync];
                return;
            }
            [strongSelf enqueueOperation:^{
                if (!strongSelf.enabled) {
                    return;
                }
                BOOL genuineDirty = NO;
                [strongSelf collectLocalEntriesDeferUnseen:NO
                                               deferChanged:NO
                                                      dirty:NULL
                                               genuineDirty:&genuineDirty
                                            genuineKeys:nil
                                            incompleteKinds:nil];
                if (genuineDirty) {
                    [strongSelf scheduleAutoSync];
                }
            }];
        });
        _recheckBlock = block;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), block);
}

/// Coalesced automatic sync: at most one queued behind a running
/// operation, so a burst of edits costs one extra pull-merge.
- (void)scheduleAutoSync {
    NSUInteger generation;
    @synchronized (_stateLock) {
        if (_autoSyncScheduled) {
            return;
        }
        _autoSyncScheduled = YES;
        generation = _disableGeneration;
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
        if (LCUpdaterGistSyncOperationSuperseded(
                generation, [strongSelf currentDisableGeneration])) {
            // Sync was turned off after this round was
            // scheduled; the queued disable owns the state now.
            strongSelf->_autoSyncFailures = 0;
            return;
        }
        strongSelf->_activeGeneration = generation;
        if (!strongSelf.enabled) {
            strongSelf->_autoSyncFailures = 0;
            return;
        }
        // Same layer pin as enqueueOperation: (this dispatch
        // bypasses it): one round, one includedKinds.
        [strongSelf runPinnedOperation:^{
            NSString *message = nil;
            BOOL success = [strongSelf performSyncWithMessage:&message];
            if (!success) {
                LCUpdaterLog(@"Cloud Sync auto-sync failed: %@",
                             message ?: kSyncGistMsgGeneric);
                // Backoff retry: fingerprint baseline already
                // advanced, so without this an offline edit
                // waits for the next foreground/edit. Transient
                // failures only: a wrong password, missing token
                // or fail-closed dropped entry will not heal in
                // 60s, and retrying it just burns PBKDF2/network.
                BOOL transient =
                    !message.length ||
                    [message isEqualToString:kSyncGistMsgNetwork] ||
                    [message isEqualToString:kSyncGistMsgRateLimited] ||
                    [message isEqualToString:kSyncGistMsgGeneric];
                NSUInteger failures = transient
                    ? ++strongSelf->_autoSyncFailures : 0;
                if (transient && failures <= 3) {
                    NSTimeInterval delay =
                        failures == 1 ? 60 : failures == 2 ? 300 : 900;
                    dispatch_after(
                        dispatch_time(DISPATCH_TIME_NOW,
                                      (int64_t)(delay * NSEC_PER_SEC)),
                        dispatch_get_global_queue(
                            QOS_CLASS_UTILITY, 0), ^{
                            [strongSelf scheduleAutoSync];
                        });
                }
            } else {
                strongSelf->_autoSyncFailures = 0;
            }
        }];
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

/// Run one serial-queue operation with the layer set pinned at
/// its start. Every queue entry point funnels through here
/// (enqueueOperation: and the auto-sync dispatch), so collect /
/// apply / saveMeta / capture inside one operation all see the
/// same includedKinds ceiling even if the user toggles a layer
/// while the network round-trip runs: enabling waits for the
/// next operation, disabling drops the layer immediately (see
/// includedKinds), and the baseline capture records either. Depth-counted so a pinned operation that
/// synchronously runs another pinned section keeps the outer
/// pin. Serial queue only.
- (void)runPinnedOperation:(void (^)(void))operation {
    @synchronized (_stateLock) {
        if (_includedKindsPinDepth == 0) {
            _pinnedIncludedKinds = [self currentIncludedKinds];
        }
        _includedKindsPinDepth++;
    }
    @try {
        operation();
    } @finally {
        @synchronized (_stateLock) {
            if (_includedKindsPinDepth > 0) {
                _includedKindsPinDepth--;
            }
            if (_includedKindsPinDepth == 0) {
                _pinnedIncludedKinds = nil;
            }
        }
    }
}

- (void)enqueueOperation:(void (^)(void))operation {
    // Capture the disable generation at call time, not when
    // the block runs: an operation queued before the user
    // turned sync off must abort before pushing even though
    // it runs (serially) before the disable itself.
    NSUInteger generation = [self currentDisableGeneration];
    __weak typeof(self) weakSelf = self;
    dispatch_async(_queue, ^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        NSUInteger previous = strongSelf->_activeGeneration;
        strongSelf->_activeGeneration = generation;
        [strongSelf runPinnedOperation:operation];
        strongSelf->_activeGeneration = previous;
    });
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

/// Drop any pending first-enable merge and its key material.
/// Serial queue only.
- (void)clearPendingEnable {
    _pendingEntries = nil;
    _pendingKeyData = nil;
    _pendingKeySalt = nil;
    _pendingKeyIterations = 0;
    _pendingGistId = nil;
    _pendingETag = nil;
    _pendingClockClamped = NO;
    _pendingDeferUnseen = NO;
    _pendingDeferChanged = NO;
    _pendingCreateNew = NO;
    _pendingDate = nil;
    _pendingDuplicateRemoteEntries = nil;
    _pendingDuplicateAllowedIds = nil;
    _pendingDuplicateExpectedIds = nil;
    _pendingDuplicateFingerprints = nil;
}

/// Arm the pending-merge expiry timer. Expiry was previously
/// only checked when confirm was tapped, so an abandoned
/// confirmation retained the derived key material in memory
/// indefinitely, contradicting the header contract. The
/// timer runs on the serial queue (pending state is
/// serial-queue only) and captures the pending date, so a
/// timer armed for an earlier pending merge cannot clear a
/// newer one. Serial queue only.
- (void)schedulePendingEnableExpiry {
    NSDate *pendingDate = _pendingDate;
    if (!pendingDate) {
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW,
                      (int64_t)(kSyncGistPendingEnableExpiry *
                                NSEC_PER_SEC)),
        _queue, ^{
            LCUpdaterGistSync *strongSelf = weakSelf;
            if (!strongSelf ||
                ![strongSelf->_pendingDate
                    isEqualToDate:pendingDate]) {
                return;
            }
            [strongSelf clearPendingEnable];
        });
}

- (void)cancelPendingEnable {
    __weak typeof(self) weakSelf = self;
    [self enqueueOperation:^{
        [weakSelf clearPendingEnable];
    }];
}

#pragma mark Device identity

/// Random per-install UUID, stored in defaults. It is a merge
/// tie-breaker only — never a hardware identifier.
- (NSString *)deviceId {
    // Atomic read/generate/write: collect, apply and meta
    // run on different queues, and two threads minting
    // different ids in one operation would split the merge
    // tie-breaker (and the meta device) for one install.
    @synchronized (_stateLock) {
        if (_cachedDeviceId.length) {
            return _cachedDeviceId;
        }
        NSString *stored =
            [[self defaults] stringForKey:kSyncGistDeviceIdKey];
        if (stored.length &&
            stored.length <= LCUpdaterSyncMaxDeviceIDLength &&
            [stored rangeOfCharacterFromSet:
                        [NSCharacterSet controlCharacterSet]].location ==
                NSNotFound) {
            _cachedDeviceId = stored;
            return stored;
        }
        NSString *generated =
            [NSUUID UUID].UUIDString.lowercaseString;
        _cachedDeviceId = generated;
        [self setDefaultsObject:generated
                         forKey:kSyncGistDeviceIdKey];
        return generated;
    }
}

- (NSString *)shortDeviceId {
    // Read-only: displaying the label must not mint an id on a
    // device that never enabled sync.
    NSString *stored = [[self defaults] stringForKey:kSyncGistDeviceIdKey];
    NSMutableString *compact = [NSMutableString string];
    for (NSUInteger i = 0; i < stored.length && compact.length < 6; i++) {
        unichar c = [stored characterAtIndex:i];
        if ((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') ||
            (c >= 'A' && c <= 'Z')) {
            [compact appendFormat:@"%C", c];
        }
    }
    return compact;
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
    // Latch only on a definitive answer (found / not found /
    // malformed-and-deleted). A transient failure such as
    // errSecInteractionNotAllowed before first unlock must retry
    // on the next sync instead of latching "no key" for the
    // whole process.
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
        if (status == errSecItemNotFound) {
            _keyCacheLoaded = YES;
        } else {
            LCUpdaterLog(@"Cloud Sync keychain read failed (%d); "
                         @"will retry on next sync",
                         (int)status);
        }
        return;
    }
    _keyCacheLoaded = YES;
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
        // Delete the malformed item so it cannot shadow a later
        // adopt (update would keep failing against it).
        LCUpdaterLog(@"Cloud Sync cached key is malformed; deleting it");
        SecItemDelete((__bridge CFDictionaryRef)[self keychainQuery]);
    }
}

/// Adopt key material as the cache. A Keychain write failure
/// keeps it memory-only for this process — never plaintext
/// defaults — so the next launch simply asks for the password.
/// Returns YES when the key was persisted to the Keychain.
- (BOOL)adoptKeyData:(NSData *)keyData
                salt:(NSData *)salt
          iterations:(NSUInteger)iterations {
    // Defense in depth: never adopt (or build the stored
    // dictionary from) missing/short key material — a nil key
    // or salt would crash the dictionary literal below and
    // clobber a good cached key. Lengths match the cache-load
    // validation; a rejected adopt leaves the cache untouched.
    if (keyData.length != 64 || salt.length != 16 || !iterations) {
        LCUpdaterLog(@"Cloud Sync refusing to adopt invalid key "
                     @"material (key %lu bytes, salt %lu bytes, "
                     @"iterations %lu)",
                     (unsigned long)keyData.length,
                     (unsigned long)salt.length,
                     (unsigned long)iterations);
        return NO;
    }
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
        _keyMemoryOnly = YES;
        return NO;
    }
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData : data,
        (__bridge id)kSecAttrAccessible :
            (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate(
        (__bridge CFDictionaryRef)[self keychainQuery],
        (__bridge CFDictionaryRef)attributes);
    if (status != errSecSuccess) {
        // A stale item (different accessibility, corrupted data)
        // can make update/add fail forever; delete it and add
        // fresh before giving up to memory-only.
        SecItemDelete((__bridge CFDictionaryRef)[self keychainQuery]);
        NSMutableDictionary *item = [self keychainQuery];
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    _keyMemoryOnly = status != errSecSuccess;
    if (_keyMemoryOnly) {
        LCUpdaterLog(@"Cloud Sync keychain write failed (%d); "
                     @"key kept in memory only",
                     (int)status);
    }
    return !_keyMemoryOnly;
}

/// Warning to surface after an operation that adopted a key, or
/// nil when the key persisted (or no key was adopted).
- (NSString *_Nullable)keyMemoryOnlyWarning {
    return _keyMemoryOnly ? kSyncGistMsgKeyMemoryOnly : nil;
}

/// Returns YES when no cached key remains in the Keychain.
- (BOOL)forgetCachedKey {
    _keyData = nil;
    _keySalt = nil;
    _keyIterations = 0;
    _keyCacheLoaded = YES;
    _keyMemoryOnly = NO;
    OSStatus status =
        SecItemDelete((__bridge CFDictionaryRef)[self keychainQuery]);
    if (status != errSecSuccess && status != errSecItemNotFound) {
        LCUpdaterLog(@"Cloud Sync keychain delete failed (%d)", (int)status);
        return NO;
    }
    return YES;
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
/// lh?: local value hash when the layer was first excluded
/// ("" when absent then), e?: @YES (local layer edited while
/// excluded), i?: @YES (layer included but unreadable last sync),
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
        // Normalize identities written before collect/sanitizer
        // agreed on trim+lowercase (and ".disabled" stripping
        // for tweaks): an old " Foo.dylib " meta key otherwise
        // tombstoned the live trimmed entry same-second and
        // deleted it. Collisions merge below, newer stamp wins.
        if ([kind isEqualToString:LCUpdaterSyncKindTweakSource]) {
            entryID = LCTweakSyncID(entryID);
        } else if ([kind isEqualToString:LCUpdaterSyncKindBinding] ||
                   [kind isEqualToString:LCUpdaterSyncKindFollow] ||
                   [kind isEqualToString:LCUpdaterSyncKindIgnored] ||
                   [kind isEqualToString:LCUpdaterSyncKindRepo]) {
            entryID = LCTrimmedLowercaseID(entryID);
        }
        if (![kinds containsObject:kind] || !entryID.length ||
            entryID.length > LCUpdaterSyncMaxEntryIDLength ||
            [entryID rangeOfCharacterFromSet:
                         [NSCharacterSet controlCharacterSet]]
                    .location != NSNotFound) {
            // A control character (newline included) in the id
            // can never round-trip through collect/sanitize;
            // keeping the record would tombstone a phantom
            // entry every round.
            continue;
        }
        NSNumber *updatedAt =
            [record[@"t"] isKindOfClass:[NSNumber class]] ? record[@"t"] : nil;
        NSString *device = LCSyncSafeString(record[@"d"]);
        if (!updatedAt || LCIsBoolNumber(updatedAt) || !device.length) {
            continue;
        }
        NSMutableDictionary *clean = [NSMutableDictionary dictionary];
        // Clamp to the sanitizer's stamp range: a tampered or
        // migrated defaults value near LLONG_MAX overflowed
        // collect's t + 1 into a negative stamp the sanitizer
        // then dropped every round, and a negative t did the
        // same without overflowing. The record (hash/device)
        // is kept; only the stamp is bounded.
        clean[@"t"] = @(MIN(MAX(updatedAt.longLongValue, 0LL),
                             4102444800LL)); // 2100-01-01 UTC
        clean[@"d"] = device;
        NSString *hash = LCSyncSafeString(record[@"h"]);
        if (hash.length) {
            clean[@"h"] = hash;
        }
        if (LCUpdaterSyncSafeBoolValue(record[@"del"], NO)) {
            clean[@"del"] = @YES;
        }
        if (LCUpdaterSyncSafeBoolValue(record[@"x"], NO)) {
            clean[@"x"] = @YES;
        }
        if (LCUpdaterSyncSafeBoolValue(record[@"i"], NO)) {
            clean[@"i"] = @YES;
        }
        if (LCUpdaterSyncSafeBoolValue(record[@"a"], NO)) {
            clean[@"a"] = @YES;
        }
        if (LCUpdaterSyncSafeBoolValue(record[@"e"], NO)) {
            clean[@"e"] = @YES;
        }
        NSString *localHash = LCSyncSafeString(record[@"lh"]);
        if (localHash) {
            clean[@"lh"] = localHash;
        }
        // mh: hash of the merged value an `a` record could not
        // reproduce, so an unchanged mismatch warns once, not
        // every round. lhv: incomplete-baseline format version.
        NSString *mergedHash = LCSyncSafeString(record[@"mh"]);
        if (mergedHash.length) {
            clean[@"mh"] = mergedHash;
        }
        NSNumber *baselineVersion =
            [record[@"lhv"] isKindOfClass:[NSNumber class]]
                ? record[@"lhv"]
                : nil;
        if (baselineVersion && !LCIsBoolNumber(baselineVersion)) {
            clean[@"lhv"] = @((long long)baselineVersion.longLongValue);
        }
        NSString *metaKey = LCEntryKey(kind, entryID);
        NSDictionary *existing = meta[metaKey];
        if (!existing ||
            [clean[@"t"] longLongValue] >
                [existing[@"t"] longLongValue] ||
            ([clean[@"t"] longLongValue] ==
                 [existing[@"t"] longLongValue] &&
             [clean[@"del"] boolValue] &&
             ![existing[@"del"] boolValue])) {
            meta[metaKey] = clean;
        }
    }
    return meta;
}

- (void)saveMeta:(NSDictionary *)meta {
    [self setDefaultsObject:meta.count ? meta : nil forKey:kSyncGistMetaKey];
    // Even an empty meta store is established state once a
    // round has written it; without this marker the next
    // round misreads it as a first join.
    [self setDefaultsObject:@YES forKey:kSyncGistMetaEstablishedKey];
}

#pragma mark Collect

/// Raw live values by entry key: {kind, id, value}. Only included
/// layers are collected. `incompleteKinds` reports layers whose
/// local state could not be read faithfully (a translation key
/// bound to a previous origin): those kinds are left out of the
/// merge entirely so the cloud copy survives untouched.
- (NSMutableDictionary<NSString *, NSDictionary *> *)
    collectRawValuesWithIncompleteKinds:
        (NSMutableSet<NSString *> *_Nullable)incompleteKinds
                 includeExcludedLayers:(BOOL)includeExcludedLayers {
    return [self collectRawValuesWithIncompleteKinds:incompleteKinds
                                      unreadableKeys:nil
                                     unreadableKinds:nil
                              includeExcludedLayers:includeExcludedLayers];
}

/// As above, additionally reporting local entries this build
/// cannot read faithfully: `unreadableKeys` for entries whose
/// identity is known (a future tweak kind, a non-dictionary
/// binding value, a non-JSON value), `unreadableKinds` for
/// store items whose identity cannot even be derived (a
/// non-string source, a repo without owner/repo). Callers
/// must not read their absence from the collected values as
/// a user deletion: collect's vanished loop skips them
/// instead of tombstoning, and apply preserves the local
/// item instead of overwriting/deleting it. Silently
/// skipping them here turned a downgrade (newer format on
/// disk, older build syncing) into a deletion pushed to
/// every device.
- (NSMutableDictionary<NSString *, NSDictionary *> *)
    collectRawValuesWithIncompleteKinds:
        (NSMutableSet<NSString *> *_Nullable)incompleteKinds
                       unreadableKeys:
                           (NSMutableSet<NSString *> *_Nullable)unreadableKeys
                      unreadableKinds:
                          (NSMutableSet<NSString *> *_Nullable)unreadableKinds
                 includeExcludedLayers:(BOOL)includeExcludedLayers {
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
                if (entryID.length) {
                    [unreadableKeys addObject:LCEntryKey(kind, entryID)];
                } else {
                    [unreadableKinds addObject:kind];
                }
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

    // Quarantined entries (unchanged invalid local values)
    // stay out of the order lists: naming a quarantined id
    // in the synced order ping-pongs with devices that drop
    // the absent entry from their recollected order and push
    // it back without the id, while this device's preserved
    // local item appends it again every round.
    NSDictionary *quarantine = LCSyncSafeDictionary(
        [[self defaults] dictionaryForKey:kSyncGistQuarantineKey]);
    // JSON sources (LCAltStoreSourceURLs), in configured order.
    NSMutableArray<NSString *> *jsonOrder = [NSMutableArray array];
    NSMutableSet<NSString *> *jsonOrderSeen = [NSMutableSet set];
    for (id item in LCSyncSafeArray(
             [defaults arrayForKey:LCUpdaterJSONSourceDefaultsKey]) ?: @[]) {
        NSString *url = LCSyncSafeString(item);
        if (!url.length) {
            if (item && ![item isKindOfClass:[NSString class]]) {
                // A future source format this build cannot
                // derive an id from: not a deletion.
                [unreadableKinds addObject:LCUpdaterSyncKindSource];
            }
            continue;
        }
        NSString *canonical = LCUpdaterCanonicalJSONSourceKey(url);
        NSString *entryID =
            LCSHA256Hex(canonical ?: [@"raw:" stringByAppendingString:url]);
        NSString *key = LCEntryKey(LCUpdaterSyncKindSource, entryID);
        BOOL quarantined =
            [LCSyncSafeString(quarantine[key])
                isEqualToString:LCValueHash(@{@"url" : url}) ?: @""];
        if (!values[key]) {
            if (!quarantined && ![jsonOrderSeen containsObject:entryID]) {
                [jsonOrder addObject:entryID];
                [jsonOrderSeen addObject:entryID];
            }
        } else if (LCUpdaterSyncHTTPSURLReplacesHTTP(
                       LCSyncSafeDictionary(
                           values[key][@"value"])[@"url"],
                       url)) {
            // Duplicate spellings of one source share the
            // canonical id; the survivor rank (direct https >
            // proxy https > direct http > proxy http) decides
            // in place, so first-wins in add() never syncs the
            // weaker transport just because it was stored
            // first (order position unchanged).
            values[key] = @{
                @"kind" : LCUpdaterSyncKindSource,
                @"id" : entryID,
                @"value" : @{@"url" : url},
            };
            if (quarantined) {
                [jsonOrder removeObject:entryID];
                [jsonOrderSeen removeObject:entryID];
            } else if (![jsonOrderSeen containsObject:entryID]) {
                [jsonOrder addObject:entryID];
                [jsonOrderSeen addObject:entryID];
            }
            continue;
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
            if (item) {
                [unreadableKinds addObject:LCUpdaterSyncKindRepo];
            }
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
        NSString *repoKey = LCEntryKey(LCUpdaterSyncKindRepo, entryID);
        BOOL quarantined =
            [LCSyncSafeString(quarantine[repoKey])
                isEqualToString:LCValueHash(value) ?: @""];
        if (!values[repoKey] && !quarantined &&
            ![repoOrder containsObject:entryID]) {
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
    // Sorted keys: dictionary iteration order is unspecified,
    // and case-variant duplicate ids must bind to the same
    // surviving value on every collect instead of flipping
    // with hash order.
    // Pre-scan enabled spellings: add() is first-wins and
    // sorted order can put "Foo.dylib.disabled" before
    // "foo.dylib", so twin preference cannot be decided
    // in-loop.
    NSMutableSet<NSString *> *enabledTweakIDs = [NSMutableSet set];
    for (NSString *path in tweakSources) {
        if (![LCTrimmedLowercaseID(path) hasSuffix:@".disabled"]) {
            [enabledTweakIDs addObject:LCTweakSyncID(path)];
        }
    }
    for (NSString *path in
         [tweakSources.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSDictionary *source = LCSyncSafeDictionary(tweakSources[path]);
        NSString *kind = LCSyncSafeString(source[@"kind"]);
        if (!source ||
            ![@[ @"github", @"direct", @"deb" ] containsObject:kind ?: @""]) {
            [unreadableKeys
                addObject:LCEntryKey(LCUpdaterSyncKindTweakSource,
                                     LCTweakSyncID(path))];
            continue;
        }
        // Enabled/disabled twin keys are one sync identity;
        // the enabled spelling's binding wins deterministically
        // instead of sorted-order overwrite. A lone disabled
        // binding still collects (apply preserves its local
        // spelling).
        if ([LCTrimmedLowercaseID(path) hasSuffix:@".disabled"] &&
            [enabledTweakIDs containsObject:LCTweakSyncID(path)]) {
            continue;
        }
        NSMutableDictionary *value = [NSMutableDictionary dictionary];
        for (NSString *field in source) {
            if (![installedFields containsObject:field]) {
                value[field] = source[field];
            }
        }
        // Follow/Ignore are mutually exclusive; a legacy
        // both-true store must not propagate (follow wins).
        if ([value[@"followed"] isKindOfClass:[NSNumber class]] &&
            [value[@"followed"] boolValue]) {
            [value removeObjectForKey:@"ignored"];
        }
        // Trimmed lowercase id: the registry binds paths
        // case-insensitively, and the sanitizer trims and
        // lowercases tweak ids, so collect/meta/apply must
        // agree on the one identity instead of tombstoning a
        // case/space variant.
        add(LCUpdaterSyncKindTweakSource,
            LCTweakSyncID(path), value);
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
        for (NSString *bundleID in
             [store.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSDictionary *value = LCSyncSafeDictionary(store[bundleID]);
            if (value) {
                add(kind, LCTrimmedLowercaseID(bundleID), value);
            } else if (store[bundleID]) {
                [unreadableKeys
                    addObject:LCEntryKey(kind,
                                         LCTrimmedLowercaseID(bundleID))];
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
        } else if (item && ![item isKindOfClass:[NSString class]]) {
            [unreadableKinds
                addObject:LCUpdaterSyncKindDisabledSources];
        }
    }

    // Source array order (the per-item entries carry no order).
    if (jsonOrder.count || repoOrder.count) {
        add(LCUpdaterSyncKindOrder, @"order",
            @{@"json" : jsonOrder, @"repos" : repoOrder});
    }

    // Layer membership goes through includedKinds (pinned
    // ceiling intersected with the live flags), so collect,
    // apply and saveMeta always agree: a mid-operation enable
    // waits for the next round, a disable excludes at once.
    NSSet *collectIncluded = [self includedKinds];
    if ([collectIncluded containsObject:LCUpdaterSyncKindTranslation] ||
        includeExcludedLayers) {
        NSDictionary *translation =
            [self collectTranslationWithIncompleteKinds:incompleteKinds];
        if (translation) {
            add(LCUpdaterSyncKindTranslation, @"translation", translation);
        }
    }

    if ([collectIncluded containsObject:LCUpdaterSyncKindUIPrefs] ||
        includeExcludedLayers) {
        // A stored enum this build does not know (future
        // device, then downgrade) must not normalize to the
        // default and push over the future choice: the layer
        // is incomplete here, so the cloud copy rides
        // through untouched until the user picks a known
        // value in this build or upgrades.
        NSDictionary *rawPrefs = @{
            @"entryMode" : [defaults
                stringForKey:LCUpdaterEntryModeDefaultsKey] ?: @"",
            @"browseLayout" : [defaults
                stringForKey:LCUpdaterBrowseLayoutDefaultsKey] ?: @"",
            @"browseSort" : [defaults
                stringForKey:LCUpdaterBrowseSortDefaultsKey] ?: @"",
        };
        if (LCUpdaterSyncUIPrefsValueHasUnknownEnum(rawPrefs)) {
            [incompleteKinds addObject:LCUpdaterSyncKindUIPrefs];
        } else {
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
    // Off-main snapshot: no provider switching, no main-queue
    // hop (the old collect froze main for 4 Keychain reads
    // plus defaults writes, twice per sync round). A stored
    // but unreadable key makes the layer incomplete, exactly
    // as the per-provider stored-state check did.
    NSDictionary *snapshot = LCUpdaterTranslationSyncSnapshot();
    if ([snapshot[@"incomplete"] boolValue]) {
        [incompleteKinds addObject:LCUpdaterSyncKindTranslation];
        return nil;
    }
    NSMutableDictionary *providers = [NSMutableDictionary dictionary];
    NSDictionary *snapshotProviders =
        LCSyncSafeDictionary(snapshot[@"providers"]) ?: @{};
    for (NSString *provider in LCUpdaterTranslationProviders()) {
        NSDictionary *entry =
            LCSyncSafeDictionary(snapshotProviders[provider]);
        NSMutableDictionary *clean = [NSMutableDictionary dictionary];
        NSString *apiKey = LCSyncSafeString(entry[@"apiKey"]);
        if (apiKey.length) {
            clean[@"apiKey"] = apiKey;
        }
        NSString *model = LCSyncSafeString(entry[@"model"]);
        if (model.length) {
            clean[@"model"] = model;
        }
        if (clean.count) {
            providers[provider] = clean;
        }
    }
    BOOL enabled = [snapshot[@"enabled"] boolValue];
    NSString *originalProvider =
        LCSyncSafeString(snapshot[@"provider"]) ?: @"openai";
    NSString *baseURL = LCSyncSafeString(snapshot[@"baseURL"]);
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

/// Hash of the locally readable translation state, for the
/// incomplete-layer baseline (meta `lh` on an `i` record). The
/// full collected value cannot serve: while a key is unreadable
/// collect returns nil, and once it is readable again the value
/// includes the key itself. This partial state — enabled,
/// provider, base URL, per-provider model, whether a key is
/// stored, and (v2) the hash of the authoritative stored key —
/// is readable in both states and unchanged by the origin
/// recovering (same key, same hash, so OtherOrigin -> Usable
/// does not look like an edit). Replacing the key while it is
/// unreadable DOES change the v2 hash: that is a genuine
/// rotation, and collapsing it to mere presence (v1) made
/// collect defer to the cloud copy, whose old key then
/// overwrote the new one on apply. v1 baselines already in
/// meta keep the v1 hash so an upgrade alone cannot
/// reclassify an untouched stale key as an edit.
- (NSString *_Nullable)translationIncompleteBaselineHashForVersion:
    (NSUInteger)version {
    NSDictionary *snapshot = LCUpdaterTranslationSyncSnapshot();
    NSMutableDictionary *providers = [NSMutableDictionary dictionary];
    NSDictionary *snapshotProviders =
        LCSyncSafeDictionary(snapshot[@"providers"]) ?: @{};
    for (NSString *provider in LCUpdaterTranslationProviders()) {
        NSDictionary *entry =
            LCSyncSafeDictionary(snapshotProviders[provider]);
        NSMutableDictionary *clean = [NSMutableDictionary dictionary];
        NSString *model = LCSyncSafeString(entry[@"model"]);
        if (model.length) {
            clean[@"model"] = model;
        }
        if ([entry[@"hasStored"] boolValue]) {
            clean[@"hasKey"] = @YES;
            if (version >= 2) {
                clean[@"keyHash"] =
                    LCSyncSafeString(entry[@"storedKeyHash"]) ?:
                    @"unreadable";
            }
        }
        if (clean.count) {
            providers[provider] = clean;
        }
    }
    NSMutableDictionary *state = [NSMutableDictionary dictionary];
    state[@"enabled"] = @([snapshot[@"enabled"] boolValue]);
    state[@"provider"] =
        LCSyncSafeString(snapshot[@"provider"]) ?: @"openai";
    NSString *baseURL = LCSyncSafeString(snapshot[@"baseURL"]);
    if (baseURL.length) {
        state[@"baseURL"] = baseURL;
    }
    state[@"providers"] = providers;
    return LCValueHash(state);
}

/// Stamp collected values against the meta store, producing local
/// merge entries (live + tombstones). `deferUnseen` stamps entries
/// with no meta record at epoch 1 (first join of an existing
/// cloud copy). `deferChanged` is for re-enabling after a disabled
/// period with meta retained: an entry edited while sync was off
/// is stamped just after its last synced stamp, so it wins over
/// an unchanged cloud copy but loses to any edit another device
/// made in the meantime, instead of being re-stamped "now" and
/// clobbering that device. `dirty` reports whether anything
/// changed since the last sync, which gates the ETag fast path;
/// `genuineDirty` reports only real local edits/deletions (not
/// excluded/incomplete/apply-mismatch deferrals).
- (NSArray<NSDictionary *> *)collectLocalEntriesDeferUnseen:(BOOL)deferUnseen
                                               deferChanged:(BOOL)deferChanged
                                                      dirty:(BOOL *_Nullable)dirty
                                               genuineDirty:(BOOL *_Nullable)genuineDirty
                                                genuineKeys:
                                                    (NSMutableSet<NSString *> *_Nullable)
                                                        genuineKeys
                                            incompleteKinds:
                                                (NSMutableSet<NSString *> *_Nullable)
                                                    incompleteKinds
                                              unreadableKeys:
                                                  (NSSet<NSString *> *_Nullable *_Nullable)
                                                      unreadableKeysOut
                                             unreadableKinds:
                                                 (NSSet<NSString *> *_Nullable *_Nullable)
                                                     unreadableKindsOut {
    NSMutableSet *incomplete = incompleteKinds ?: [NSMutableSet set];
    NSMutableSet<NSString *> *unreadableKeys = [NSMutableSet set];
    NSMutableSet<NSString *> *unreadableKinds = [NSMutableSet set];
    NSMutableDictionary *values = [self
        collectRawValuesWithIncompleteKinds:incomplete
                             unreadableKeys:unreadableKeys
                            unreadableKinds:unreadableKinds
                     includeExcludedLayers:NO];
    // An unreadable source/repo is missing from the collected
    // order lists through no user action; collecting the
    // stripped order would push its id out of the synced
    // order (and ping-pong with devices that append it
    // back). Omit the order entry entirely this round: the
    // remote order rides through the merge, and the vanished
    // loop below skips the order record for the same reason.
    BOOL hasUnreadableOrderedIdentity =
        [unreadableKinds containsObject:LCUpdaterSyncKindSource] ||
        [unreadableKinds containsObject:LCUpdaterSyncKindRepo];
    if (!hasUnreadableOrderedIdentity) {
        for (NSString *key in unreadableKeys) {
            if ([key hasPrefix:[LCUpdaterSyncKindSource
                                    stringByAppendingString:@"\n"]] ||
                [key hasPrefix:[LCUpdaterSyncKindRepo
                                    stringByAppendingString:@"\n"]]) {
                hasUnreadableOrderedIdentity = YES;
                break;
            }
        }
    }
    if (hasUnreadableOrderedIdentity) {
        [values removeObjectForKey:LCEntryKey(LCUpdaterSyncKindOrder,
                                              @"order")];
    }
    NSDictionary *meta = [self loadMeta];
    NSString *device = [self deviceId];
    long long now = (long long)[[NSDate date] timeIntervalSince1970];
    NSMutableArray *entries = [NSMutableArray array];
    BOOL changed = NO;
    BOOL genuineChanged = NO;
    NSSet *includedKinds = [self includedKinds];
    // Read once: dictionaryForKey copies the whole store, and
    // collect runs over every local entry (thousands of apps).
    NSDictionary *quarantine = LCSyncSafeDictionary(
        [[self defaults] dictionaryForKey:kSyncGistQuarantineKey]);
    // A quarantined source/repo is stripped from the
    // collected order lists (collectRawValues), so the local
    // order value can differ from a merged order that names
    // the id (valid on another device) by that id alone.
    // Carrying the stripped order at the meta stamp would
    // tie-break against the merged order and push the id
    // out, then the other device appends its live entry and
    // pushes it back: ping-pong. An unchanged order defers
    // to the merged order instead (epoch 1, not dirty, like
    // the quarantined entry itself); a genuine reorder
    // changes the hash and still stamps now below.
    BOOL hasQuarantinedIdentity = NO;
    for (NSString *key in values) {
        NSDictionary *raw = values[key];
        if (([raw[@"kind"] isEqualToString:LCUpdaterSyncKindSource] ||
             [raw[@"kind"] isEqualToString:LCUpdaterSyncKindRepo]) &&
            [LCSyncSafeString(quarantine[key])
                isEqualToString:LCValueHash(raw[@"value"]) ?: @""]) {
            hasQuarantinedIdentity = YES;
            break;
        }
    }

    for (NSString *key in values) {
        NSDictionary *raw = values[key];
        NSDictionary *record = meta[key];
        NSString *hash = LCValueHash(raw[@"value"]);
        long long updatedAt;
        NSString *entryDevice = device;
        BOOL genuineEdit = NO;
        if (hasQuarantinedIdentity &&
            [raw[@"kind"] isEqualToString:LCUpdaterSyncKindOrder] &&
            record && ![record[@"del"] boolValue] &&
            [record[@"h"] isEqualToString:hash ?: @""] &&
            ![record[@"a"] boolValue]) {
            updatedAt = 1;
        } else if (record && ![record[@"del"] boolValue] &&
            [record[@"h"] isEqualToString:hash ?: @""] &&
            ![record[@"a"] boolValue]) {
            updatedAt = LCUpdaterSyncCappedCollectStamp(
                [record[@"t"] longLongValue], now);
            entryDevice = record[@"d"];
        } else if (record && [record[@"x"] boolValue]) {
            // Layer was excluded while the cloud copy moved on.
            // An untouched local layer (hash still the one captured
            // when exclusion began) defers to the cloud state; a
            // layer the user actually edited while it was excluded
            // stamps just past the last synced state, so it wins
            // over an unchanged cloud copy but still loses to an
            // intervening cloud edit instead of being reverted.
            NSString *localHash = LCSyncSafeString(record[@"lh"]);
            BOOL editedWhileExcluded = [record[@"e"] boolValue] ||
                (localHash && ![localHash isEqualToString:hash ?: @""]);
            if (editedWhileExcluded) {
                updatedAt =
                    LCUpdaterSyncCollectStamp(record, YES, now);
                changed = YES;
                genuineChanged = YES;
                genuineEdit = YES;
            } else {
                updatedAt = 1;
            }
        } else if (record && [record[@"i"] boolValue]) {
            // Layer was unreadable at the last sync and the cloud
            // state was carried in meta. If the readable local
            // state still matches the baseline captured while it
            // was unreadable, nothing was edited here: defer to
            // the carried cloud state (epoch 1), so a stale local
            // value cannot roll back another device's update and
            // a carried tombstone stays deleted. A changed
            // baseline is a genuine edit made while unreadable;
            // stamp just past the carried state so it wins over
            // an unchanged cloud copy but loses to an intervening
            // cloud edit. Records written before the baseline
            // existed have no `lh` and keep the old behavior.
            NSString *baseline = LCSyncSafeString(record[@"lh"]);
            NSUInteger baselineVersion =
                [record[@"lhv"] unsignedIntegerValue] ?: 1;
            BOOL untouched = baseline.length &&
                [raw[@"kind"]
                    isEqualToString:LCUpdaterSyncKindTranslation] &&
                [baseline isEqualToString:
                              [self
                                  translationIncompleteBaselineHashForVersion:
                                      baselineVersion]
                                  ?: @""];
            if (untouched) {
                updatedAt = 1;
            } else {
                updatedAt =
                    LCUpdaterSyncCollectStamp(record, YES, now);
                changed = YES;
                genuineChanged = YES;
                genuineEdit = YES;
            }
        } else if (record && [record[@"a"] boolValue] &&
                   [record[@"h"] isEqualToString:hash ?: @""]) {
            // Apply could not reproduce the merged value and it
            // has not changed since; keep deferring to remote.
            // Not dirty: nothing local to push, and forcing a
            // full pull every round looped the mismatch warning
            // (a changed remote breaks the ETag on its own).
            updatedAt = 1;
        } else if ((!record || [record[@"del"] boolValue]) &&
                   [LCSyncSafeString(quarantine[key])
                       isEqualToString:hash ?: @""]) {
            // Quarantined and unchanged: defer, not genuine,
            // not dirty — breaks the auto-sync loop. A del
            // record counts too: an invalid entry resurrected
            // after a synced deletion otherwise stamps "now"
            // every round and the loop survives. A live record
            // does not: that entry was synced before, so the
            // overlap check must fail closed instead.
            updatedAt = 1;
        } else if (!record && deferUnseen) {
            updatedAt = 1;
            changed = YES;
            // First-join local state losing to the cloud copy
            // is a conflict loss worth warning about, like an
            // edit made while sync was off; without this the
            // overwrite was silent.
            genuineEdit = YES;
        } else if (record && deferChanged) {
            // Edited while sync was off (hash differs from meta,
            // or resurrected after a synced deletion — del+live
            // included): stamp just past the last synced state,
            // not now. Excluding del records here stamped a
            // resurrection "now" and clobbered any edit another
            // device made while sync was off here.
            updatedAt = LCUpdaterSyncCollectStamp(record, YES, now);
            changed = YES;
            genuineChanged = YES;
            genuineEdit = YES;
        } else {
            // An edit must beat the last synced stamp even
            // when that stamp was clock-clamped into the
            // future (helper applies the same rule).
            updatedAt = LCUpdaterSyncCollectStamp(record, NO, now);
            changed = YES;
            genuineChanged = YES;
            genuineEdit = YES;
        }
        if (genuineEdit && genuineKeys) {
            [genuineKeys addObject:key];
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
        // Present locally but unreadable by this build (future
        // format after a downgrade, a corrupted store cell):
        // its absence from `values` is not a user deletion.
        // Tombstoning it pushed the deletion to every device;
        // skip it so the cloud entry rides through the merge
        // and apply preserves the local item.
        if ([unreadableKeys containsObject:key] ||
            [unreadableKinds containsObject:kind] ||
            (hasUnreadableOrderedIdentity &&
             [kind isEqualToString:LCUpdaterSyncKindOrder])) {
            continue;
        }
        long long updatedAt;
        NSString *entryDevice;
        BOOL genuineEdit = NO;
        if ([record[@"del"] boolValue]) {
            updatedAt = LCUpdaterSyncCappedCollectStamp(
                [record[@"t"] longLongValue], now);
            entryDevice = record[@"d"];
        } else if ([record[@"a"] boolValue] &&
                   !LCSyncSafeString(record[@"h"]).length) {
            // Apply could not reproduce this entry at all (the
            // recollected hash was empty), so its local absence
            // is not a user deletion; tombstoning it would delete
            // the cloud entry this device merely failed to apply.
            continue;
        } else if ([record[@"x"] boolValue] &&
                   ![record[@"e"] boolValue] &&
                   !LCSyncSafeString(record[@"lh"]).length) {
            // Never applied here and never present locally while
            // excluded, so its absence is not a deletion; the
            // remote entry rides through the merge. A layer that
            // was present (or edited) while excluded and is now
            // absent was cleared by the user: tombstone below,
            // stamped just past the carried state.
            continue;
        } else if ([record[@"x"] boolValue] ||
                   [record[@"i"] boolValue] ||
                   [record[@"a"] boolValue]) {
            // Cleared while excluded/unreadable/degraded: same
            // just-past-carried-state stamp as an edit, so the
            // clear wins over an unchanged cloud copy but loses
            // to an intervening cloud edit.
            updatedAt =
                LCUpdaterSyncCollectStamp(record, YES, now);
            entryDevice = device;
            changed = YES;
            genuineChanged = YES;
            genuineEdit = YES;
        } else if (deferChanged) {
            // Deleted while sync was off: same deferral as edits.
            updatedAt = LCUpdaterSyncCollectStamp(record, YES, now);
            entryDevice = device;
            changed = YES;
            genuineChanged = YES;
            genuineEdit = YES;
        } else {
            updatedAt = LCUpdaterSyncCollectStamp(record, NO, now);
            entryDevice = device;
            changed = YES;
            genuineChanged = YES;
            genuineEdit = YES;
        }
        if (genuineEdit && genuineKeys) {
            [genuineKeys addObject:key];
        }
        [entries addObject:@{
            @"kind" : kind,
            @"id" : entryID,
            @"updatedAt" : @(updatedAt),
            @"deviceId" : entryDevice,
            @"deleted" : @YES,
        }];
    }
    // Translation purge: turning the layer off must also
    // remove the keys already in the cloud copy. Emit a
    // tombstone even though the kind is excluded; apply
    // leaves excluded kinds untouched locally, so this
    // device keeps its keys while the cloud copy loses
    // them. Another device still including translation
    // keeps its local keys too (tombstone apply is
    // cloud-only) and defers to the tombstone until its
    // translation settings are edited, which re-uploads.
    if (![includedKinds containsObject:
              LCUpdaterSyncKindTranslation] &&
        [[self defaults] objectForKey:
                             kSyncGistTranslationPurgeKey]) {
        id purgeStamp = [[self defaults]
            objectForKey:kSyncGistTranslationPurgeKey];
        // Capped like every other collect stamp: the stored
        // toggle stamp bypassed the cap, so a far-ahead clock
        // at toggle-off emitted a far-future tombstone that
        // kept deleting keys re-added at real times.
        long long purgeAt = LCUpdaterSyncPurgeStamp(
            [purgeStamp isKindOfClass:[NSNumber class]] &&
                    [purgeStamp longLongValue] > 1
                ? [purgeStamp longLongValue]
                : now,
            now);
        [entries addObject:@{
            @"kind" : LCUpdaterSyncKindTranslation,
            @"id" : @"translation",
            @"updatedAt" : @(purgeAt),
            @"deviceId" : device,
            @"deleted" : @YES,
        }];
        changed = YES;
        genuineChanged = YES;
        if (genuineKeys) {
            [genuineKeys addObject:LCEntryKey(
                LCUpdaterSyncKindTranslation, @"translation")];
        }
    } else {
        // Anti-rollback: a purge that already landed keeps
        // emitting its tombstone (not dirty/genuine — the
        // cloud copy normally already holds it, and a
        // replayed pre-purge envelope changes the ETag, so
        // the fast path cannot skip past it). A local live
        // entry stamped after the purge is a legitimate
        // re-add and supersedes it; an untouched deferred
        // entry (epoch 1 / just past the carried state at or
        // before the purge stamp) does not.
        id purgedAtStored = [[self defaults]
            objectForKey:kSyncGistTranslationPurgedAtKey];
        long long purgedAt =
            [purgedAtStored isKindOfClass:[NSNumber class]]
                ? LCUpdaterSyncPurgeStamp(
                      [purgedAtStored longLongValue], now)
                : 0;
        if (purgedAt > 1) {
            BOOL superseded = NO;
            for (NSDictionary *entry in entries) {
                if ([entry[@"kind"]
                        isEqualToString:LCUpdaterSyncKindTranslation] &&
                    ![entry[@"deleted"] boolValue] &&
                    [entry[@"updatedAt"] longLongValue] > purgedAt) {
                    superseded = YES;
                    break;
                }
            }
            if (!superseded) {
                [entries addObject:@{
                    @"kind" : LCUpdaterSyncKindTranslation,
                    @"id" : @"translation",
                    @"updatedAt" : @(purgedAt),
                    @"deviceId" : device,
                    @"deleted" : @YES,
                }];
            }
        }
    }
    if (dirty) {
        *dirty = changed;
    }
    if (genuineDirty) {
        *genuineDirty = genuineChanged;
    }
    // Baseline unreadable state for prepareFinal: an entry
    // unreadable at the baseline collect and readable at
    // the fresh collect is pre-existing local state, not a
    // round-trip creation, and must not restamp over the
    // cloud copy. Kept separate from incompleteKinds:
    // folding it in would skip the whole kind on
    // apply/saveMeta.
    if (unreadableKeysOut) {
        *unreadableKeysOut = [unreadableKeys copy];
    }
    if (unreadableKindsOut) {
        *unreadableKindsOut = [unreadableKinds copy];
    }
    return entries;
}

- (NSArray<NSDictionary *> *)collectLocalEntriesDeferUnseen:(BOOL)deferUnseen
                                               deferChanged:(BOOL)deferChanged
                                                      dirty:(BOOL *_Nullable)dirty
                                               genuineDirty:(BOOL *_Nullable)genuineDirty
                                                genuineKeys:
                                                    (NSMutableSet<NSString *> *_Nullable)
                                                        genuineKeys
                                            incompleteKinds:
                                                (NSMutableSet<NSString *> *_Nullable)
                                                    incompleteKinds {
    return [self collectLocalEntriesDeferUnseen:deferUnseen
                                   deferChanged:deferChanged
                                          dirty:dirty
                                   genuineDirty:genuineDirty
                                    genuineKeys:genuineKeys
                                incompleteKinds:incompleteKinds
                                 unreadableKeys:NULL
                                unreadableKinds:NULL];
}

/// The layer set for the operation in flight. The pin taken
/// when the operation started (runPinnedOperation:) is a
/// ceiling, not a freeze: a layer enabled mid-operation stays
/// out until the next operation (collect/apply/saveMeta rules
/// cannot diverge), but a layer DISABLED mid-operation drops
/// out immediately — intersecting with the live flags — so an
/// edit made after the toggle-off (e.g. rotating the API key
/// the user just excluded from sync) is never collected,
/// applied over, or pushed by the in-flight round. saveMeta
/// sees the layer as excluded and latches the edit against
/// the toggle-off snapshot baseline as usual. Outside an
/// operation, the current flag state.
- (NSSet<NSString *> *)includedKinds {
    NSSet *pinned = nil;
    @synchronized (_stateLock) {
        pinned = _pinnedIncludedKinds;
    }
    NSSet *current = [self currentIncludedKinds];
    if (!pinned) {
        return current;
    }
    NSMutableSet *included = [pinned mutableCopy];
    [included intersectSet:current];
    return included;
}

- (NSSet<NSString *> *)currentIncludedKinds {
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
/// debounce gate. Includes origin/store markers and a SHA-256
/// hash of each stored translation API key (never the key
/// itself), so entering, clearing or rotating a key triggers a
/// sync.
/// Raw collectable defaults values, for change detection
/// without canonicalizing/hashing (deep isEqual on the
/// captured copy is far cheaper than a fingerprint).
- (NSDictionary *)collectableDefaultsSnapshotCanonical:(BOOL)canonicalOnly {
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
        if (value &&
            (!canonicalOnly ||
             LCCanonicalJSONString(@{@"v" : value}))) {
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
    // Provider-bound hashes of the stored translation API
    // keys (never the keys). A same-origin key rotation
    // changes no defaults marker, so without this the
    // applyAndSaveMeta before/after re-verify could not see a
    // rotation landing during the round-trip and apply would
    // overwrite the new key with the merged old one, meta
    // certifying the loss. With it, the re-verify fails, the
    // prepare phase recollects, and the rotated key restamps
    // as the genuine edit it is.
    snapshot[@"LCAppUpdaterSyncTranslationKeyHashes"] =
        [self translationKeyHashes];
    return snapshot;
}

- (NSArray<NSString *> *)translationKeyHashes {
    NSUserDefaults *defaults = [self defaults];
    // Each hash is bound to its provider: an unbound sorted
    // set cannot see two providers swapping keys, or a key
    // moving between providers. Read the per-provider stores
    // directly instead of switching the selected provider,
    // which writes defaults and would retrigger the debounce
    // fingerprint on a loop.
    NSMutableArray<NSString *> *keyHashes = [NSMutableArray array];
    NSMutableArray<NSArray<NSString *> *> *keyStores =
        [NSMutableArray array];
    for (NSString *provider in LCUpdaterTranslationProviders()) {
        [keyStores addObject:@[
            provider,
            [kSyncGistTranslationKeychainAccountPrefix
                stringByAppendingString:provider],
            [kSyncGistTranslationFallbackKeyPrefix
                stringByAppendingString:provider],
        ]];
    }
    [keyStores addObject:@[
        @"legacy", @"TranslationAPIKey",
        @"LCAppUpdaterTranslationAPIKey",
    ]];
    for (NSArray<NSString *> *store in keyStores) {
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        NSMutableArray<NSString *> *storedKeys = [NSMutableArray array];
        NSString *fallback = [defaults stringForKey:store[2]];
        if (fallback.length) {
            [storedKeys addObject:fallback];
        }
        NSDictionary *query = @{
            (__bridge id)kSecClass :
                (__bridge id)kSecClassGenericPassword,
            (__bridge id)kSecAttrService : kSyncGistKeychainService,
            (__bridge id)kSecAttrAccount : store[1],
            (__bridge id)kSecReturnData : @YES,
            (__bridge id)kSecMatchLimit :
                (__bridge id)kSecMatchLimitOne,
        };
        CFTypeRef result = NULL;
        OSStatus status =
            SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (status == errSecSuccess && result) {
            NSData *data = CFBridgingRelease(result);
            NSString *key = [data isKindOfClass:[NSData class]]
                ? [[NSString alloc] initWithData:data
                                        encoding:NSUTF8StringEncoding]
                : nil;
            if (key.length) {
                [storedKeys addObject:key];
            }
        } else if (result) {
            CFRelease(result);
        }
        for (NSString *storedKey in storedKeys) {
            NSString *trimmed = [storedKey
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (trimmed.length && ![seen containsObject:trimmed]) {
                [seen addObject:trimmed];
                [keyHashes addObject:LCSHA256Hex([NSString
                    stringWithFormat:@"%@\n%@", store[0], trimmed])];
            }
        }
    }
    [keyHashes sortUsingSelector:@selector(compare:)];
    return keyHashes;
}

- (NSString *)configurationFingerprint {
    NSMutableDictionary *snapshot =
        [[self collectableDefaultsSnapshotCanonical:YES] mutableCopy];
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

    // Local items this build cannot read (future format,
    // corrupted cell) are preserved exactly: a merged live
    // entry must not overwrite them and a tombstone must not
    // delete data apply does not understand. The post-apply
    // verification flags the mismatch and collect defers.
    NSMutableSet<NSString *> *unreadableKeys = [NSMutableSet set];
    NSMutableSet<NSString *> *unreadableKinds = [NSMutableSet set];
    NSString *beforeHash = LCValueHash([self
        collectRawValuesWithIncompleteKinds:nil
                             unreadableKeys:unreadableKeys
                            unreadableKinds:unreadableKinds
                     includeExcludedLayers:NO]) ?: @"";
    [self beginOwnWrite];

    // JSON sources. A live entry only covers the local item
    // with its key when it actually produces a usable value:
    // a narrowed/malformed entry (url missing) must not delete
    // the local source by merely naming its key.
    {
        NSMutableArray *urls = [NSMutableArray array];
        NSMutableSet<NSString *> *coveredKeys = [NSMutableSet set];
        for (NSDictionary *entry in ordered(LCUpdaterSyncKindSource, @"json")) {
            NSString *url = LCSyncSafeString(
                LCSyncSafeDictionary(entry[@"value"])[@"url"]);
            if (url.length) {
                [urls addObject:url];
                [coveredKeys addObject:LCEntryKey(entry[@"kind"],
                                                  entry[@"id"])];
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
            if (LCUpdaterGistSyncApplyPreservesLocal(
                    [coveredKeys containsObject:key],
                    [tombstoneKeys containsObject:key])) {
                [urls addObject:url];
            }
        }
        NSArray *merged = LCUpdaterMergedJSONSourceEntries(urls, NULL);
        [self setDefaultsObject:merged.count ? merged : nil
                         forKey:LCUpdaterJSONSourceDefaultsKey];
    }

    // GitHub repos (same covered-key rule as sources).
    {
        NSMutableArray *repos = [NSMutableArray array];
        NSMutableSet<NSString *> *coveredKeys = [NSMutableSet set];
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
            [coveredKeys addObject:LCEntryKey(entry[@"kind"],
                                              entry[@"id"])];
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
            if (!key ||
                LCUpdaterGistSyncApplyPreservesLocal(
                    [coveredKeys containsObject:key],
                    [tombstoneKeys containsObject:key])) {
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
        // Case-insensitive indexes: per-entry linear scans
        // over current/syncedPaths were O(n^2) at 10000 entries
        // on the main queue.
        NSMutableDictionary<NSString *, NSDictionary *>
            *currentByLower = [NSMutableDictionary dictionary];
        NSMutableSet<NSString *> *localDisabledIDs =
            [NSMutableSet set];
        NSMutableSet<NSString *> *localEnabledIDs =
            [NSMutableSet set];
        for (NSString *candidate in current) {
            NSString *lower = LCTweakSyncID(candidate);
            if ([LCTrimmedLowercaseID(candidate)
                    hasSuffix:@".disabled"]) {
                [localDisabledIDs addObject:lower];
            } else {
                [localEnabledIDs addObject:lower];
            }
            if (!currentByLower[lower]) {
                currentByLower[lower] =
                    LCSyncSafeDictionary(current[candidate])
                        ?: @{};
            }
        }
        NSMutableSet<NSString *> *syncedLower =
            [NSMutableSet set];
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
            if ([unreadableKeys
                    containsObject:LCEntryKey(
                                       LCUpdaterSyncKindTweakSource,
                                       LCTweakSyncID(path))]) {
                continue; // preserve the unreadable local source
            }
            NSMutableDictionary *source =
                [LCValueByStrippingNulls(value) mutableCopy];
            if ([source[@"followed"] isKindOfClass:[NSNumber class]] &&
                [source[@"followed"] boolValue]) {
                [source removeObjectForKey:@"ignored"];
            }
            NSDictionary *local = LCSyncSafeDictionary(current[path]);
            if (!local) {
                local = currentByLower[LCTweakSyncID(path)];
                if (local.count == 0) {
                    local = nil;
                }
            }
            // Installed baseline belongs to the identity it
            // was recorded against: a cloud rebind (repo/url/
            // asset changed) must not inherit the old
            // source's version/SHA/HEAD state, or the next
            // check reads the new source as up to date.
            BOOL sameIdentity = local &&
                [LCSyncSafeString(local[@"kind"]) ?: @""
                    isEqualToString:kind] &&
                [(LCSyncSafeString(local[@"repo"]) ?: @"")
                        .lowercaseString
                    isEqualToString:
                        (LCSyncSafeString(source[@"repo"]) ?: @"")
                            .lowercaseString] &&
                [LCSyncSafeString(local[@"url"]) ?: @""
                    isEqualToString:
                        LCSyncSafeString(source[@"url"]) ?: @""] &&
                [LCSyncSafeString(local[@"assetName"]) ?: @""
                    isEqualToString:
                        LCSyncSafeString(source[@"assetName"]) ?: @""];
            for (NSString *field in @[
                     @"installedVersion", @"installedSHA256", @"headETag",
                     @"headLastModified", @"headContentLength",
                 ]) {
                if (sameIdentity && local[field]) {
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
            // Preserve a lone local ".disabled" registry
            // spelling: the synced id is state-free, but the
            // local lookup keys on the file's actual spelling
            // (enabled/disabled conflict keys stay distinct),
            // so writing the enabled spelling would orphan
            // the binding until the tweak is re-enabled.
            NSString *resultPath = path;
            if ([localDisabledIDs containsObject:
                     LCTweakSyncID(path)] &&
                ![localEnabledIDs containsObject:
                      LCTweakSyncID(path)]) {
                resultPath = [path stringByAppendingString:
                                  @".disabled"];
            }
            result[resultPath] = source;
            [syncedPaths addObject:path];
            [syncedLower addObject:LCTweakSyncID(path)];
        }
        for (NSString *path in current) {
            // Tombstone ids are lowercase (collect/sanitizer);
            // looking up the local path's original case missed
            // the tombstone and preserved (resurrected) an
            // unlinked binding whose file name has capitals.
            NSString *key = LCEntryKey(LCUpdaterSyncKindTweakSource,
                                       LCTweakSyncID(path));
            BOOL synced = [syncedPaths containsObject:path] ||
                [syncedLower containsObject:LCTweakSyncID(path)];
            // A live entry with an unusable kind was skipped
            // above and never entered syncedPaths; it must not
            // delete the local source by naming its key. An
            // unreadable local source survives even a
            // tombstone: apply does not delete what it cannot
            // read.
            if ([unreadableKeys containsObject:key] ||
                LCUpdaterGistSyncApplyPreservesLocal(
                    synced, [tombstoneKeys containsObject:key])) {
                result[path] = current[path];
            }
        }
        // Local installed state (installedVersion/SHA/HEAD fields
        // above, and the separate LCAppUpdaterInstalledRelease-
        // Aliases / ReleaseAliasUnlinked stores) is never
        // collected and never written by apply.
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
                if (value &&
                    ![unreadableKeys
                        containsObject:LCEntryKey(
                                           kind,
                                           LCTrimmedLowercaseID(
                                               entry[@"id"]))]) {
                    result[entry[@"id"]] =
                        LCValueByStrippingNulls(value);
                    [syncedIDs addObject:entry[@"id"]];
                }
            }
            NSDictionary *current =
                LCSyncSafeDictionary([defaults dictionaryForKey:stores[kind]]);
            for (NSString *bundleID in current) {
                NSString *lower = LCTrimmedLowercaseID(bundleID);
                NSString *key = LCEntryKey(kind, lower);
                // syncedIDs only holds entries whose value
                // was a usable dictionary; a narrowed entry
                // naming this id preserves the local item.
                // An unreadable local item survives even a
                // tombstone.
                if ([unreadableKeys containsObject:key] ||
                    LCUpdaterGistSyncApplyPreservesLocal(
                        [syncedIDs containsObject:lower],
                        [tombstoneKeys containsObject:key])) {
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
        NSMutableSet<NSString *> *keySet = [NSMutableSet set];
        for (NSDictionary *entry in
             liveByKind[LCUpdaterSyncKindDisabledSources] ?: @[]) {
            NSString *disabledKey = LCSyncSafeString(
                LCSyncSafeDictionary(entry[@"value"])[@"key"]);
            if (disabledKey.length &&
                ![keySet containsObject:disabledKey]) {
                [keySet addObject:disabledKey];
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
            // keySet only holds usable entry values; a live
            // entry whose value key is missing/different does
            // not delete the local disabled key it names.
            if (LCUpdaterGistSyncApplyPreservesLocal(
                    [keySet containsObject:disabledKey],
                    [tombstoneKeys containsObject:key])) {
                [keySet addObject:disabledKey];
                [result addObject:disabledKey];
            }
        }
        [self setDefaultsObject:result.count ? result : nil
                         forKey:kSyncGistDisabledSourcesKey];
    }

    if ([included containsObject:LCUpdaterSyncKindTranslation] &&
        ![incompleteKinds containsObject:LCUpdaterSyncKindTranslation] &&
        liveByKind[LCUpdaterSyncKindTranslation].count) {
        // A translation tombstone is cloud-only: it removes the
        // keys from the cloud copy (purge on toggle-off, or a
        // clear on another device) but never deletes this
        // device's local keys. saveMeta marks the record
        // excluded-with-baseline, so the untouched local state
        // defers to the tombstone instead of re-uploading it,
        // while a later local edit stamps past it and syncs.
        [self applyTranslationEntries:
                  liveByKind[LCUpdaterSyncKindTranslation]
                        tombstoned:NO];
    }
    if ([included containsObject:LCUpdaterSyncKindUIPrefs] &&
        ![incompleteKinds containsObject:LCUpdaterSyncKindUIPrefs]) {
        [self applyUIPrefsEntries:liveByKind[LCUpdaterSyncKindUIPrefs] ?: @[]
                       tombstoned:[tombstoneKeys containsObject:
                                       LCEntryKey(LCUpdaterSyncKindUIPrefs,
                                                  @"uiPrefs")]];
    }

    [self endOwnWrite];
    NSString *afterHash = LCValueHash([self
        collectRawValuesWithIncompleteKinds:nil
                     includeExcludedLayers:NO]) ?: @"";
    BOOL changed = ![beforeHash isEqualToString:afterHash];
    if (changed) {
        [[LCUpdaterService sharedService] noteRestoredConfiguration];
        // Apply runs on the sync queue; observers (Settings)
        // touch UIKit. Post on the main queue.
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter]
                postNotificationName:
                    kSyncGistSourcesDidChangeNotification
                              object:nil];
        });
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
    // Batch the whole-layer rewrite: in-flight work captured
    // under the old config is cancelled once at the end, and
    // only if the effective config actually changed.
    LCUpdaterTranslationBeginConfigBatch();
    [self applyTranslationEntriesBatchedOnMainQueue:entries
                                         tombstoned:tombstoned];
    LCUpdaterTranslationEndConfigBatch();
}

- (void)applyTranslationEntriesBatchedOnMainQueue:
        (NSArray<NSDictionary *> *)entries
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
    if (value &&
        LCUpdaterSyncTranslationValueHasUnknownProvider(
            value, LCUpdaterTranslationProviders())) {
        // Future provider (selected or in `providers`):
        // applying as a known provider would clear the known
        // providers' keys/models, and the next collect would
        // push that degraded blob over the future provider's
        // key/model. Keep the whole local layer; post-apply
        // verification flags the mismatch and collect defers
        // to the cloud copy instead of degrading it.
        LCUpdaterLog(@"Cloud Sync translation provider unknown; "
                     @"layer skipped, local keys preserved");
        return;
    }
    if (![LCUpdaterTranslationProviders() containsObject:provider ?: @""]) {
        provider = @"openai";
    }
    NSString *baseURL = LCSyncSafeString(value[@"baseURL"]);
    if (baseURL.length &&
        !LCUpdaterTranslationOriginForBaseURL(baseURL)) {
        // Invalid cloud base URL (userinfo/query/non-https/
        // garbage): skip the whole translation layer and keep
        // the local base + key binding untouched. Writing it
        // raw left no effective origin, so the key writes
        // below stored keys unbound (keyHost removed) and
        // silently unbound a working local key. Post-apply
        // verification flags the mismatch and defers to
        // remote instead of pushing the degraded copy back.
        LCUpdaterLog(@"Cloud Sync translation base URL invalid; "
                     @"layer skipped, local key preserved");
        return;
    }
    NSDictionary *providers = LCSyncSafeDictionary(value[@"providers"]);
    if (value && value[@"providers"] && !providers) {
        // Narrowed/malformed blob: clearing every provider's
        // key and model on unreadable data would delete local
        // keys apply cannot represent. Keep the layer; the
        // post-apply verification flags the mismatch. Checked
        // BEFORE any write: the base URL used to be written
        // first, so a malformed blob still partially applied
        // (new base, old keys bound to the old origin).
        LCUpdaterLog(@"Cloud Sync translation providers invalid; "
                     @"layer skipped, local keys preserved");
        return;
    }
    // Validate every known provider entry before writing
    // anything: a malformed entry midway used to leave the
    // earlier providers cleared/rewritten and the rest
    // untouched (partial apply), with meta certifying the
    // mixture as an apply mismatch. An absent entry, or a
    // dictionary without apiKey/model, is still a genuine
    // clear; unknown extra fields ride through untouched.
    for (NSString *candidate in LCUpdaterTranslationProviders()) {
        id rawEntry = providers[candidate];
        if (!rawEntry) {
            continue;
        }
        NSDictionary *entry = LCSyncSafeDictionary(rawEntry);
        if (!entry ||
            (entry[@"apiKey"] &&
             !LCSyncSafeString(entry[@"apiKey"])) ||
            (entry[@"model"] &&
             !LCSyncSafeString(entry[@"model"]))) {
            LCUpdaterLog(@"Cloud Sync translation provider entry "
                         @"invalid; layer skipped, local keys "
                         @"preserved");
            return;
        }
    }
    [self setDefaultsObject:baseURL.length ? baseURL : nil
                     forKey:kSyncGistTranslationBaseURLKey];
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
    // Validate field types before writing any field: a
    // malformed field midway used to leave earlier fields
    // applied and later ones preserved (partial apply).
    // Unknown enum spellings are not malformed: they are
    // preserved per-field below, as before.
    for (NSString *field in @[
             @"language", @"entryMode", @"browseLayout",
             @"browseSort", @"sourceDetailSort",
         ]) {
        if (value[field] && !LCSyncSafeString(value[field])) {
            LCUpdaterLog(@"Cloud Sync UI prefs field invalid; "
                         @"layer skipped, local prefs preserved");
            return;
        }
    }
    if (value[@"archiveKeep"] &&
        (![value[@"archiveKeep"] isKindOfClass:[NSNumber class]] ||
         LCIsBoolNumber(value[@"archiveKeep"]))) {
        LCUpdaterLog(@"Cloud Sync UI prefs field invalid; "
                     @"layer skipped, local prefs preserved");
        return;
    }
    // A field the entry does not carry returns to its
    // default; a field present with an unusable type is a
    // narrowed/malformed value and keeps the local setting
    // instead of deleting it.
    if (!value[@"language"] ||
        LCSyncSafeString(value[@"language"])) {
        NSString *language = LCSyncSafeString(value[@"language"]);
        // An over-long language is a future spelling this
        // build cannot reproduce: preserve the local field
        // (like an unknown enum) instead of clearing it, or
        // the next local prefs edit pushed the deletion back
        // over the future value. A known-length value, or an
        // absent field against a known-length local value,
        // still applies/clears normally.
        NSString *localLanguage =
            [[self defaults] stringForKey:LCUpdaterLanguageDefaultsKey];
        if (language.length && language.length <= 32) {
            [self setDefaultsObject:language
                             forKey:LCUpdaterLanguageDefaultsKey];
        } else if (!language && localLanguage.length <= 32) {
            [self setDefaultsObject:nil
                             forKey:LCUpdaterLanguageDefaultsKey];
        }
    }
    if ((!value[@"entryMode"] ||
         LCSyncSafeString(value[@"entryMode"])) &&
        !LCUpdaterSyncUIPrefsValueHasUnknownEnum(
            @{@"entryMode" : value[@"entryMode"] ?: @""})) {
        NSString *entryMode = LCSyncSafeString(value[@"entryMode"]);
        if (entryMode.length) {
            LCUpdaterEntryModeSet(
                LCUpdaterEntryModeFromStoredValue(entryMode));
        } else {
            [self setDefaultsObject:nil
                             forKey:LCUpdaterEntryModeDefaultsKey];
        }
    }
    if ((!value[@"browseLayout"] ||
         LCSyncSafeString(value[@"browseLayout"])) &&
        !LCUpdaterSyncUIPrefsValueHasUnknownEnum(
            @{@"browseLayout" : value[@"browseLayout"] ?: @""})) {
        NSString *layout = LCSyncSafeString(value[@"browseLayout"]);
        [self setDefaultsObject:layout.length
                                    ? LCUpdaterBrowseLayoutStoredValue(
                                          LCUpdaterBrowseLayoutFromStoredValue(
                                              layout))
                                    : nil
                         forKey:LCUpdaterBrowseLayoutDefaultsKey];
    }
    if ((!value[@"browseSort"] ||
         LCSyncSafeString(value[@"browseSort"])) &&
        !LCUpdaterSyncUIPrefsValueHasUnknownEnum(
            @{@"browseSort" : value[@"browseSort"] ?: @""})) {
        NSString *sort = LCSyncSafeString(value[@"browseSort"]);
        [self setDefaultsObject:sort.length
                                    ? LCUpdaterBrowseSortStoredValue(
                                          LCUpdaterBrowseSortFromStoredValue(sort))
                                    : nil
                         forKey:LCUpdaterBrowseSortDefaultsKey];
    }
    if (!value[@"sourceDetailSort"] ||
        LCSyncSafeString(value[@"sourceDetailSort"])) {
        NSString *detailSort =
            LCSyncSafeString(value[@"sourceDetailSort"]);
        NSString *localDetailSort =
            [[self defaults] stringForKey:kSyncGistSourceDetailSortKey];
        if (detailSort.length && detailSort.length <= 64) {
            [self setDefaultsObject:detailSort
                             forKey:kSyncGistSourceDetailSortKey];
        } else if (!detailSort && localDetailSort.length <= 64) {
            [self setDefaultsObject:nil
                             forKey:kSyncGistSourceDetailSortKey];
        }
    }
    id archiveKeep = value[@"archiveKeep"];
    if ([archiveKeep isKindOfClass:[NSNumber class]] &&
        !LCIsBoolNumber(archiveKeep)) {
        [self setDefaultsObject:@(LCUpdaterNormalizeAppArchiveKeepCount(
                                       archiveKeep))
                         forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
    } else if (!archiveKeep) {
        [self setDefaultsObject:nil
                         forKey:LCUpdaterAppArchiveKeepCountDefaultsKey];
    }
}

/// Graft future singleton fields from `remoteEntries` onto the
/// merged winners: unknown top-level fields, unknown
/// translation providers, and unknown per-provider fields
/// ride through a local edit of the blob instead of being
/// dropped by this build's collect reconstruction and pushed
/// away. The selected provider / known enum values are NOT
/// grafted: a newer local choice legitimately wins those
/// under last-writer-wins; apply-side skipping is what stops
/// an older build degrading a newer remote choice.
- (NSArray<NSDictionary *> *)entriesByPreservingFutureFieldsInMerged:
                                  (NSArray<NSDictionary *> *)merged
                                                         fromRemote:
                                                             (NSArray<NSDictionary *> *)
                                                                 remoteEntries {
    if (!merged.count || !remoteEntries.count) {
        return merged;
    }
    NSMutableDictionary<NSString *, NSDictionary *> *remoteByKey =
        [NSMutableDictionary dictionary];
    for (NSDictionary *entry in remoteEntries) {
        if (![entry[@"deleted"] boolValue]) {
            remoteByKey[LCEntryKey(entry[@"kind"], entry[@"id"])] =
                entry;
        }
    }
    NSMutableArray<NSDictionary *> *result =
        [NSMutableArray arrayWithCapacity:merged.count];
    for (NSDictionary *entry in merged) {
        NSString *kind = entry[@"kind"];
        NSDictionary *remote =
            remoteByKey[LCEntryKey(kind, entry[@"id"])];
        NSDictionary *value = LCSyncSafeDictionary(entry[@"value"]);
        NSDictionary *remoteValue =
            LCSyncSafeDictionary(remote[@"value"]);
        if ([entry[@"deleted"] boolValue] || !value || !remoteValue ||
            (![kind isEqualToString:LCUpdaterSyncKindTranslation] &&
             ![kind isEqualToString:LCUpdaterSyncKindUIPrefs] &&
             ![kind isEqualToString:LCUpdaterSyncKindOrder])) {
            [result addObject:entry];
            continue;
        }
        NSSet<NSString *> *knownKeys =
            [kind isEqualToString:LCUpdaterSyncKindTranslation]
                ? [NSSet setWithArray:@[
                      @"enabled", @"provider", @"baseURL",
                      @"providers",
                  ]]
                : ([kind isEqualToString:LCUpdaterSyncKindOrder]
                       ? [NSSet setWithArray:@[ @"json", @"repos" ]]
                       : [NSSet setWithArray:@[
                             @"language", @"entryMode",
                             @"browseLayout", @"browseSort",
                             @"sourceDetailSort", @"archiveKeep",
                         ]]);
        NSMutableDictionary *grafted =
            [LCUpdaterSyncValueByPreservingUnknownFields(
                value, remoteValue, knownKeys) mutableCopy];
        if ([kind isEqualToString:LCUpdaterSyncKindUIPrefs]) {
            // Over-long language/detail-sort are future
            // spellings collect cannot reproduce; when the
            // merged blob lacks the field (untouched here),
            // graft the remote future value through the push
            // instead of letting a local edit of another
            // field delete it. A known-length local choice
            // present in the blob still wins.
            for (NSString *field in @[ @"language",
                                       @"sourceDetailSort" ]) {
                NSUInteger limit =
                    [field isEqualToString:@"language"] ? 32 : 64;
                NSString *remoteField =
                    LCSyncSafeString(remoteValue[field]);
                if (!grafted[field] && remoteField.length > limit) {
                    grafted[field] = remoteField;
                }
            }
        }
        if ([kind isEqualToString:LCUpdaterSyncKindTranslation]) {
            NSDictionary *providers =
                LCSyncSafeDictionary(grafted[@"providers"]);
            NSDictionary *remoteProviders =
                LCSyncSafeDictionary(remoteValue[@"providers"]);
            if (remoteProviders) {
                NSMutableDictionary *mergedProviders =
                    [NSMutableDictionary dictionary];
                if (providers) {
                    [mergedProviders addEntriesFromDictionary:providers];
                }
                for (NSString *provider in remoteProviders) {
                    NSDictionary *remoteEntry =
                        LCSyncSafeDictionary(remoteProviders[provider]);
                    if (!remoteEntry) {
                        continue;
                    }
                    if (!mergedProviders[provider]) {
                        // Unknown provider (or a known one this
                        // device cleared): preserve the whole
                        // entry only for unknown providers; a
                        // cleared known provider stays cleared.
                        if (![LCUpdaterTranslationProviders()
                                containsObject:provider]) {
                            mergedProviders[provider] = remoteEntry;
                        }
                        continue;
                    }
                    mergedProviders[provider] =
                        LCUpdaterSyncValueByPreservingUnknownFields(
                            LCSyncSafeDictionary(
                                mergedProviders[provider]),
                            remoteEntry,
                            [NSSet setWithArray:@[ @"apiKey", @"model" ]]);
                }
                grafted[@"providers"] = [mergedProviders copy];
            }
        }
        if ([LCCanonicalJSONString(grafted)
                isEqualToString:LCCanonicalJSONString(value) ?: @""]) {
            [result addObject:entry];
        } else {
            NSMutableDictionary *copy = [entry mutableCopy];
            copy[@"value"] = [grafted copy];
            [result addObject:[copy copy]];
        }
    }
    return [result copy];
}

/// Capture the excluded-layer baseline (x/lh/e) for layers this
/// device currently excludes. saveMetaFromMergedEntries: only
/// runs on a full pull-merge-apply round: a layer toggled off
/// while the cloud copy is unchanged takes the ETag 304 fast
/// path, which never reaches it, so no baseline was recorded.
/// Re-enabling the layer later then treated a value edited
/// while excluded as a fresh "now" edit and overwrote whatever
/// another device had pushed in the meantime. Capturing at the
/// start of every sync (304 included) pins the local hash the
/// exclusion began with: untouched layers defer to the cloud,
/// edits made while excluded stamp just past the last synced
/// state. A local-only excluded entry (absent from the cloud
/// copy, so it never appears in merged entries) gets an epoch-1
/// baseline record for the same reason. A toggle-off snapshot
/// (setLayerIncluded:) is preferred over the current values and
/// is applied even if the layer was toggled back on meanwhile.
/// Serial queue only; callers gate on meta being non-empty so a
/// wiped/first-join state is never certified by the 304 path.
- (void)captureExcludedLayerBaseline {
    NSSet *included = [self includedKinds];
    NSDictionary *snapshots = LCSyncSafeDictionary(
        [[self defaults] dictionaryForKey:kSyncGistExcludedSnapshotKey]);
    BOOL hasSnapshot = snapshots.count > 0;
    if (!hasSnapshot &&
        [included containsObject:LCUpdaterSyncKindTranslation] &&
        [included containsObject:LCUpdaterSyncKindUIPrefs]) {
        return;
    }
    NSMutableDictionary *meta = [self loadMeta];
    if (meta.count == 0 &&
        ![[self defaults] boolForKey:kSyncGistMetaEstablishedKey]) {
        // First join / wiped state: never certify a baseline
        // before a merge establishes meta. The snapshot stays
        // persisted and is consumed once meta exists. An
        // established-but-empty meta (empty configuration) is
        // not a first join and captures normally.
        return;
    }
    NSMutableSet *incomplete = [NSMutableSet set];
    NSDictionary *values =
        [self collectRawValuesWithIncompleteKinds:incomplete
                           includeExcludedLayers:YES];
    BOOL changed = NO;
    NSMutableSet<NSString *> *consumedSnapshots = [NSMutableSet set];
    for (NSString *key in meta.allKeys) {
        NSRange separator = [key rangeOfString:@"\n"];
        if (separator.location == NSNotFound) {
            continue;
        }
        NSString *kind = [key substringToIndex:separator.location];
        NSDictionary *snapshot = LCSyncSafeDictionary(snapshots[kind]);
        BOOL excluded = ![included containsObject:kind];
        if ((!excluded && !snapshot) ||
            [incomplete containsObject:kind]) {
            continue;
        }
        NSDictionary *record = meta[key];
        NSDictionary *raw = values[key];
        NSString *currentHash =
            raw ? (LCValueHash(raw[@"value"]) ?: @"") : @"";
        // The toggle-off snapshot is the exclusion-time state;
        // the current value may already carry an edit made while
        // excluded. Without a snapshot, capture from current.
        NSString *localHash = snapshot
                                  ? (LCSyncSafeString(snapshot[key]) ?: @"")
                                  : currentHash;
        if ([record[@"x"] boolValue] && !snapshot) {
            continue; // baseline already captured
        }
        if ([record[@"x"] boolValue] && snapshot &&
            [LCSyncSafeString(record[@"lh"]) isEqualToString:localHash] &&
            ([record[@"e"] boolValue] ||
             [currentHash isEqualToString:localHash])) {
            // Snapshot already reflected in meta (for example
            // saveMetaFromMergedEntries: consumed it first).
            [consumedSnapshots addObject:kind];
            continue;
        }
        NSMutableDictionary *updated = [record mutableCopy];
        updated[@"x"] = @YES;
        updated[@"lh"] = localHash;
        // A local value that already differs from the last
        // synced hash (edited/cleared/resurrected before this
        // capture), or from the toggle-off snapshot (edited
        // while excluded), is an edit the exclusion must not
        // swallow: latch it so re-enabling stamps just past the
        // carried state instead of deferring to the cloud copy.
        BOOL differs = [record[@"del"] boolValue]
            ? localHash.length > 0
            : ![localHash isEqualToString:record[@"h"] ?: @""];
        if (differs || ![currentHash isEqualToString:localHash]) {
            updated[@"e"] = @YES;
        }
        meta[key] = updated;
        changed = YES;
        if (snapshot) {
            [consumedSnapshots addObject:kind];
        }
    }
    // Local-only entries: from the snapshot when one exists (the
    // entry may have been edited or deleted since the toggle),
    // otherwise from the current excluded values.
    NSMutableDictionary<NSString *, NSString *> *localOnlyHashes =
        [NSMutableDictionary dictionary];
    for (NSString *kind in snapshots) {
        NSDictionary *snapshot = LCSyncSafeDictionary(snapshots[kind]);
        if (!snapshot || [incomplete containsObject:kind]) {
            continue;
        }
        for (NSString *key in snapshot) {
            // An empty hash is the singleton absence baseline
            // (setLayerIncluded:): keep it, so the record below
            // carries lh = "" and a value created while excluded
            // latches as an edit instead of becoming the baseline.
            NSString *hash = LCSyncSafeString(snapshot[key]);
            if (hash) {
                localOnlyHashes[key] = hash;
            }
        }
        [consumedSnapshots addObject:kind];
    }
    for (NSString *key in values) {
        NSDictionary *raw = values[key];
        NSString *kind = raw[@"kind"];
        if ([included containsObject:kind] ||
            [incomplete containsObject:kind] ||
            LCSyncSafeDictionary(snapshots[kind])) {
            continue;
        }
        NSString *hash = LCValueHash(raw[@"value"]);
        if (hash.length) {
            localOnlyHashes[key] = hash;
        }
    }
    for (NSString *key in localOnlyHashes) {
        if (meta[key]) {
            continue;
        }
        NSString *hash = localOnlyHashes[key];
        NSDictionary *raw = values[key];
        NSString *currentHash =
            raw ? (LCValueHash(raw[@"value"]) ?: @"") : @"";
        NSMutableDictionary *record = [@{
            @"t" : @1,
            @"d" : [self deviceId],
            @"h" : hash,
            @"x" : @YES,
            @"lh" : hash,
        } mutableCopy];
        if (![currentHash isEqualToString:hash]) {
            record[@"e"] = @YES;
        }
        meta[key] = record;
        changed = YES;
    }
    if (changed) {
        [self saveMeta:meta];
    }
    if (consumedSnapshots.count) {
        NSMutableDictionary *remaining = [snapshots mutableCopy];
        for (NSString *kind in consumedSnapshots) {
            if (![incomplete containsObject:kind]) {
                [remaining removeObjectForKey:kind];
            }
        }
        [self setDefaultsObject:remaining.count ? remaining : nil
                         forKey:kSyncGistExcludedSnapshotKey];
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
    NSDictionary *previousMeta = [self loadMeta];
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
        if (![included containsObject:entry[@"kind"]] ||
            ([entry[@"kind"]
                 isEqualToString:LCUpdaterSyncKindTranslation] &&
             [entry[@"deleted"] boolValue] &&
             ![incompleteKinds containsObject:entry[@"kind"]])) {
            // Excluded layer, or a translation tombstone kept
            // cloud-only by apply: either way the local value
            // survives and needs the x/lh baseline below so
            // collect defers it instead of resurrecting it.
            record[@"x"] = @YES;
        } else if ([incompleteKinds containsObject:entry[@"kind"]]) {
            record[@"i"] = @YES;
            if ([entry[@"kind"]
                    isEqualToString:LCUpdaterSyncKindTranslation]) {
                // Baseline of the readable local state, so the
                // next collect can tell an untouched stale value
                // (defer to the carried cloud state) from an
                // edit made while unreadable. Keep the baseline
                // captured when the layer first went unreadable:
                // re-baselining every round would absorb edits
                // made while incomplete, as with the excluded
                // layer's `lh`.
                NSString *key = LCEntryKey(entry[@"kind"], entry[@"id"]);
                NSDictionary *previous = previousMeta[key];
                NSString *previousBaseline =
                    [previous[@"i"] boolValue]
                        ? LCSyncSafeString(previous[@"lh"])
                        : nil;
                if (previousBaseline.length) {
                    record[@"lh"] = previousBaseline;
                    record[@"lhv"] =
                        @([previous[@"lhv"] unsignedIntegerValue] ?: 1);
                } else {
                    NSString *baseline = [self
                        translationIncompleteBaselineHashForVersion:2];
                    if (baseline.length) {
                        record[@"lh"] = baseline;
                        record[@"lhv"] = @2;
                    }
                }
            }
        }
        meta[LCEntryKey(entry[@"kind"], entry[@"id"])] = record;
    }
    NSDictionary *snapshots = LCSyncSafeDictionary(
        [[self defaults] dictionaryForKey:kSyncGistExcludedSnapshotKey]);
    // Recollect excluded layers whenever one is excluded, not
    // only when merged entries carry it: a local-only excluded
    // entry is absent from `entries`, and rebuilding meta from
    // entries alone would drop its baseline (see
    // captureExcludedLayerBaseline).
    BOOL hasExcluded =
        ![included containsObject:LCUpdaterSyncKindTranslation] ||
        ![included containsObject:LCUpdaterSyncKindUIPrefs];
    for (NSDictionary *entry in entries) {
        if (![included containsObject:entry[@"kind"]]) {
            hasExcluded = YES;
            break;
        }
    }
    NSMutableSet *recollectIncomplete =
        [incompleteKinds mutableCopy] ?: [NSMutableSet set];
    NSDictionary *recollected = [self
        collectRawValuesWithIncompleteKinds:recollectIncomplete
                     includeExcludedLayers:hasExcluded];
    for (NSDictionary *entry in entries) {
        NSString *key = LCEntryKey(entry[@"kind"], entry[@"id"]);
        NSMutableDictionary *record = meta[key];
        if (![record[@"x"] boolValue]) {
            continue;
        }
        NSDictionary *raw = recollected[key];
        NSString *localHash =
            raw ? (LCValueHash(raw[@"value"]) ?: @"") : @"";
        NSDictionary *previous = previousMeta[key];
        NSString *previousLocalHash = LCSyncSafeString(previous[@"lh"]);
        NSDictionary *snapshot =
            LCSyncSafeDictionary(snapshots[entry[@"kind"]]);
        NSString *snapshotHash =
            snapshot ? (LCSyncSafeString(snapshot[key]) ?: @"") : nil;
        if ([previous[@"x"] boolValue] && previousLocalHash &&
            !snapshot) {
            // Keep the hash captured when exclusion began; latch
            // any later local change as an edit made while
            // excluded instead of silently re-baselining it.
            record[@"lh"] = previousLocalHash;
            if ([previous[@"e"] boolValue] ||
                ![previousLocalHash isEqualToString:localHash]) {
                record[@"e"] = @YES;
            }
        } else if (snapshotHash) {
            // Toggle-off snapshot wins over both the previous
            // baseline and the current value: it is the state
            // exclusion began with, even if this merge ran
            // before the snapshot's queue operation.
            record[@"lh"] = snapshotHash;
            if ([previous[@"e"] boolValue] ||
                ![snapshotHash isEqualToString:localHash]) {
                record[@"e"] = @YES;
            }
        } else {
            record[@"lh"] = localHash;
        }
    }
    // Local-only excluded entries: keep an epoch-1 baseline
    // record so re-enabling the layer defers an untouched local
    // value to the cloud instead of stamping it "now" over
    // another device's entry. A previous baseline (real stamp)
    // is carried over untouched.
    for (NSString *key in recollected) {
        NSDictionary *raw = recollected[key];
        NSString *kind = raw[@"kind"];
        if ([included containsObject:kind] ||
            [recollectIncomplete containsObject:kind] || meta[key]) {
            continue;
        }
        NSDictionary *previous = previousMeta[key];
        NSDictionary *snapshot = LCSyncSafeDictionary(snapshots[kind]);
        if ([previous[@"x"] boolValue] && !snapshot) {
            meta[key] = previous;
            continue;
        }
        if ([previous[@"x"] boolValue] && snapshot) {
            // Keep the real stamp; only the baseline moves to
            // the toggle-off snapshot.
            NSMutableDictionary *carried = [previous mutableCopy];
            NSString *snapshotHash = LCSyncSafeString(snapshot[key]);
            NSString *currentHash = LCValueHash(raw[@"value"]) ?: @"";
            carried[@"lh"] = snapshotHash ?: @"";
            if (![snapshotHash isEqualToString:currentHash]) {
                carried[@"e"] = @YES;
            }
            meta[key] = carried;
            continue;
        }
        NSString *currentHash = LCValueHash(raw[@"value"]);
        // Snapshot present but key absent from it: the entry was
        // created while excluded (or is the singleton absence
        // baseline, lh = ""). Either way the baseline is the
        // absence, not the created value — adopting the created
        // value here swallowed it as epoch-1 with no edit latch.
        NSString *hash = snapshot
                             ? (LCSyncSafeString(snapshot[key]) ?: @"")
                             : currentHash;
        if (!hash.length && !snapshot) {
            continue;
        }
        NSMutableDictionary *record = [@{
            @"t" : @1,
            @"d" : [self deviceId],
            @"h" : hash,
            @"x" : @YES,
            @"lh" : hash,
        } mutableCopy];
        if ([previous[@"e"] boolValue] ||
            ![hash isEqualToString:currentHash ?: @""]) {
            record[@"e"] = @YES;
        }
        meta[key] = record;
    }
    // Snapshot entries deleted locally since the toggle: keep
    // their baseline (with the edit latched) instead of dropping
    // the record, which would lose the deletion on re-enable.
    for (NSString *kind in snapshots) {
        NSDictionary *snapshot = LCSyncSafeDictionary(snapshots[kind]);
        if (!snapshot || [included containsObject:kind] ||
            [recollectIncomplete containsObject:kind]) {
            continue;
        }
        for (NSString *key in snapshot) {
            NSString *hash = LCSyncSafeString(snapshot[key]);
            if (!hash || meta[key] || recollected[key]) {
                continue;
            }
            NSDictionary *previous = previousMeta[key];
            NSMutableDictionary *record = previous
                                              ? [previous mutableCopy]
                                              : [NSMutableDictionary
                                                    dictionary];
            if (!previous) {
                record[@"t"] = @1;
                record[@"d"] = [self deviceId];
                record[@"h"] = hash;
            }
            record[@"x"] = @YES;
            record[@"lh"] = hash;
            // Empty hash is the singleton absence baseline and
            // the entry is still absent: no edit yet. Dropping
            // the record here would lose the baseline in the
            // meta rebuild, and a later creation while excluded
            // would be adopted as its own baseline again.
            if (hash.length) {
                record[@"e"] = @YES;
            }
            meta[key] = record;
        }
    }
    // Incomplete singleton layer with no merged entry (the
    // cloud copy holds none yet): rebuilding meta from entries
    // alone dropped its baseline, so once the layer read
    // faithfully again the untouched stale local value had no
    // record and collect stamped it "now" as a genuine edit
    // over another device's intervening entry. Carry the
    // previous record (or an epoch-1 baseline, as for a
    // local-only excluded layer) flagged `i`, with the
    // incomplete baseline captured now if none exists yet.
    {
        NSMutableSet<NSString *> *incompleteSingletons =
            [NSMutableSet set];
        [incompleteSingletons unionSet:incompleteKinds ?: [NSSet set]];
        [incompleteSingletons unionSet:recollectIncomplete];
        for (NSString *kind in incompleteSingletons) {
            if (![included containsObject:kind] ||
                (![kind isEqualToString:
                       LCUpdaterSyncKindTranslation] &&
                 ![kind isEqualToString:LCUpdaterSyncKindUIPrefs])) {
                continue;
            }
            NSString *key = LCEntryKey(kind, kind);
            if (meta[key]) {
                continue;
            }
            NSDictionary *previous = previousMeta[key];
            NSMutableDictionary *record =
                previous ? [previous mutableCopy]
                         : [NSMutableDictionary dictionary];
            if (!previous) {
                record[@"t"] = @1;
                record[@"d"] = [self deviceId];
            }
            // The x/lh exclusion baseline hashes the full
            // value; an `i` record's lh is the partial
            // incomplete baseline. Carrying x (or its lh)
            // across would make collect compare unlike hashes
            // and read an untouched value as edited.
            BOOL hadIncompleteBaseline =
                [previous[@"i"] boolValue] &&
                LCSyncSafeString(previous[@"lh"]).length;
            [record removeObjectForKey:@"x"];
            [record removeObjectForKey:@"e"];
            record[@"i"] = @YES;
            if ([kind isEqualToString:
                      LCUpdaterSyncKindTranslation] &&
                !hadIncompleteBaseline) {
                NSString *baseline = [self
                    translationIncompleteBaselineHashForVersion:2];
                if (baseline.length) {
                    record[@"lh"] = baseline;
                    record[@"lhv"] = @2;
                } else {
                    [record removeObjectForKey:@"lh"];
                    [record removeObjectForKey:@"lhv"];
                }
            } else if (!hadIncompleteBaseline) {
                [record removeObjectForKey:@"lh"];
                [record removeObjectForKey:@"lhv"];
            }
            meta[key] = record;
        }
    }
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
        if ([recollectIncomplete containsObject:kind] &&
            ![record[@"x"] boolValue]) {
            // The layer became unreadable between collect and
            // the post-apply recollect: that is an incomplete
            // carry (i/lh), not an apply mismatch. Flagging
            // `a` warned once and deferred under the wrong
            // rule until the next round rebuilt the record.
            record[@"i"] = @YES;
            if ([kind isEqualToString:
                      LCUpdaterSyncKindTranslation]) {
                NSDictionary *previous = previousMeta[key];
                NSString *previousBaseline =
                    [previous[@"i"] boolValue]
                        ? LCSyncSafeString(previous[@"lh"])
                        : nil;
                if (previousBaseline.length) {
                    record[@"lh"] = previousBaseline;
                    record[@"lhv"] =
                        @([previous[@"lhv"] unsignedIntegerValue] ?: 1);
                } else {
                    NSString *baseline = [self
                        translationIncompleteBaselineHashForVersion:2];
                    if (baseline.length) {
                        record[@"lh"] = baseline;
                        record[@"lhv"] = @2;
                    }
                }
            }
            continue;
        }
        if ([entry[@"deleted"] boolValue]) {
            if (raw &&
                !([kind isEqualToString:
                       LCUpdaterSyncKindTranslation] &&
                  [record[@"x"] boolValue])) {
                // Translation tombstones keep the local keys by
                // design (cloud-only delete); the x/lh baseline
                // above already records that state, so it is
                // not an apply mismatch to warn about.
                NSString *rawHash =
                    LCValueHash(raw[@"value"]) ?: @"";
                NSDictionary *previous = previousMeta[key];
                record[@"a"] = @YES;
                record[@"h"] = rawHash;
                // Same tombstone, same surviving local value:
                // already warned; do not re-warn every round.
                if (!([previous[@"a"] boolValue] &&
                      [previous[@"del"] boolValue] &&
                      [previous[@"h"] isEqualToString:rawHash])) {
                    mismatch = YES;
                }
            }
            continue;
        }
        NSString *recollectedHash =
            raw ? LCValueHash(raw[@"value"]) : nil;
        if (![recollectedHash isEqualToString:record[@"h"] ?: @""]) {
            // Future fields grafted onto the merged singleton
            // cannot be reproduced by this build's collect, so
            // the recollected hash never equals the merged
            // hash: without this projection every round
            // flagged `a`, deferred at epoch 1, re-applied the
            // grafted blob and warned again forever. Equal
            // modulo future fields is a clean apply: record
            // the recollected hash at the merged stamp (the
            // graft re-adds the future fields on the next
            // merge, so they still ride through pushes).
            if (raw &&
                ([kind isEqualToString:
                           LCUpdaterSyncKindTranslation] ||
                 [kind isEqualToString:LCUpdaterSyncKindUIPrefs] ||
                 [kind isEqualToString:LCUpdaterSyncKindOrder])) {
                // Order's known fields are json/repos; the
                // payload projection helper only knows the
                // translation/uiPrefs shapes, so project order
                // here. Without this the recollected order
                // (future fields unrepresentable locally) read
                // as convergent at stamp + 1 and the converge
                // push dropped the future fields grafting had
                // just preserved.
                NSDictionary *projection = nil;
                if ([kind isEqualToString:LCUpdaterSyncKindOrder]) {
                    NSDictionary *mergedValue =
                        LCSyncSafeDictionary(entry[@"value"]);
                    NSMutableDictionary *known =
                        [NSMutableDictionary dictionary];
                    for (NSString *field in @[ @"json", @"repos" ]) {
                        if (mergedValue[field]) {
                            known[field] = mergedValue[field];
                        }
                    }
                    projection = [known copy];
                } else {
                    projection = LCUpdaterSyncKnownFieldsValue(
                        kind, LCSyncSafeDictionary(entry[@"value"]),
                        [kind isEqualToString:
                                  LCUpdaterSyncKindTranslation]
                            ? LCUpdaterTranslationProviders()
                            : nil);
                }
                if ([LCValueHash(projection)
                        isEqualToString:recollectedHash ?: @""]) {
                    record[@"h"] = recollectedHash ?: @"";
                    continue;
                }
            }
            // Compare orders modulo quarantined ids: collect
            // strips them locally, so a merged order naming a
            // quarantined id (valid elsewhere) recollected
            // without it is the same order, not a new one to
            // converge-push at stamp+1 every round.
            NSDictionary *mergedOrderValue =
                LCSyncSafeDictionary(entry[@"value"]);
            NSDictionary *recollectedOrderValue =
                LCSyncSafeDictionary(raw[@"value"]);
            BOOL orderOnlyQuarantinedDiffers = NO;
            BOOL orderConverges = NO;
            if ([kind isEqualToString:LCUpdaterSyncKindOrder] && raw) {
                NSDictionary *quarantine = LCSyncSafeDictionary(
                    [[self defaults]
                        dictionaryForKey:kSyncGistQuarantineKey]);
                NSMutableSet<NSString *> *jsonIDs = [NSMutableSet set];
                NSMutableSet<NSString *> *repoIDs = [NSMutableSet set];
                for (NSString *quarantineKey in quarantine) {
                    NSRange separator =
                        [quarantineKey rangeOfString:@"\n"];
                    if (separator.location == NSNotFound) {
                        continue;
                    }
                    NSString *quarantineKind = [quarantineKey
                        substringToIndex:separator.location];
                    NSString *quarantineID = [quarantineKey
                        substringFromIndex:separator.location + 1];
                    if ([quarantineKind
                            isEqualToString:LCUpdaterSyncKindSource]) {
                        [jsonIDs addObject:quarantineID];
                    } else if ([quarantineKind
                                   isEqualToString:
                                       LCUpdaterSyncKindRepo]) {
                        [repoIDs addObject:quarantineID];
                    }
                }
                NSDictionary *strippedMerged =
                    LCUpdaterSyncOrderValueRemovingIDs(
                        mergedOrderValue, jsonIDs, repoIDs);
                NSDictionary *strippedRecollected =
                    LCUpdaterSyncOrderValueRemovingIDs(
                        recollectedOrderValue, jsonIDs, repoIDs);
                orderOnlyQuarantinedDiffers =
                    [LCCanonicalJSONString(strippedMerged)
                        isEqualToString:
                            LCCanonicalJSONString(strippedRecollected)
                                ?: @""];
                orderConverges = LCUpdaterSyncOrderRecollectConverges(
                    strippedMerged, strippedRecollected);
            }
            if (orderOnlyQuarantinedDiffers) {
                // Record the recollected (stripped) hash at
                // the merged stamp/device, no +1 bump: collect
                // then defers the unchanged order to the
                // merged order instead of pushing the
                // quarantined id out and back.
                record[@"h"] = recollectedHash ?: @"";
                continue;
            }
            if ([kind isEqualToString:LCUpdaterSyncKindOrder] &&
                (!raw || orderConverges)) {
                // Apply legitimately produces a different
                // order than the merged one: ids naming
                // tombstoned/absent entries drop out, preserved
                // local items append (recollected subset /
                // superset), and with both lists empty the
                // order entry vanishes entirely. That is the
                // local truth, not a degraded copy: flagging
                // it `a` deferred collect to the cloud order
                // every round, so apply re-dropped the same
                // ids and the apply warning looped forever.
                // Record the recollected hash stamped just
                // past the merged order instead; the
                // after-apply recollect in applyAndSaveMeta
                // then beats `final` and the converge loop
                // pushes the recollected order (or its
                // tombstone when raw is nil).
                record[@"h"] = recollectedHash ?: @"";
                record[@"t"] = @(LCUpdaterSyncCappedCollectStamp(
                    [entry[@"updatedAt"] longLongValue] + 1,
                    (long long)[[NSDate date]
                        timeIntervalSince1970]));
                record[@"d"] = [self deviceId];
                continue;
            }
            NSString *mergedHash = record[@"h"] ?: @"";
            NSDictionary *previous = previousMeta[key];
            record[@"a"] = @YES;
            record[@"h"] = recollectedHash ?: @"";
            record[@"mh"] = mergedHash;
            // Identical merged value, identical recollected
            // value: the mismatch was already warned about.
            // Re-warning every round pinned the status row to
            // a state the user cannot act on from here.
            if (!([previous[@"a"] boolValue] &&
                  [previous[@"h"]
                      isEqualToString:recollectedHash ?: @""] &&
                  [previous[@"mh"] isEqualToString:mergedHash])) {
                mismatch = YES;
            }
        }
    }
    [self saveMeta:meta];
    return mismatch;
}

/// Merge freshly collected local entries over `merged` (the user
/// may have edited while the network round-trip ran), apply the
/// result and persist meta. Returns the final entries. When they
/// differ from `merged` they have NOT been pushed yet; the caller
/// (pushApplyConverge...) must push them or clear the ETag, never
/// persist meta/ETag as if `final` were already in the cloud.
- (NSArray<NSDictionary *> *)applyAndSaveMeta:(NSArray<NSDictionary *> *)merged
                                deferUnseen:(BOOL)deferUnseen
                               deferChanged:(BOOL)deferChanged
                            baselineEntries:
                                (NSArray<NSDictionary *> *_Nullable)baselineEntries
                     baselineIncompleteKinds:
                         (NSSet<NSString *> *_Nullable)baselineIncompleteKinds
                      baselineUnreadableKeys:
                          (NSSet<NSString *> *_Nullable)baselineUnreadableKeys
                     baselineUnreadableKinds:
                         (NSSet<NSString *> *_Nullable)baselineUnreadableKinds
                              incompleteKinds:(NSSet<NSString *> *)incompleteKinds
                                     mismatch:(BOOL *_Nullable)mismatch {
    // Split-phase: the heavy fresh collect + restamp compare
    // + merge and the after-apply recollect run here on the
    // sync queue; only the whole-store apply writes +
    // saveMeta run on the main queue. The old all-main unit
    // existed so a main-queue user edit could not land
    // between collect and apply and be overwritten unseen —
    // preserved by capturing the collectable defaults before
    // the collect and re-verifying them unchanged on the
    // main queue immediately before applying; a change
    // retries the prepare phase (bounded, then the old
    // all-main unit). The snapshot carries provider-bound
    // translation key hashes, so a same-origin key rotation
    // during the round-trip is seen by the re-verify too and
    // recollects as a genuine edit instead of being
    // overwritten by apply with the merged old key.
    for (NSUInteger attempt = 0; attempt < 3; attempt++) {
        NSDictionary *before =
            [self collectableDefaultsSnapshotCanonical:NO];
        NSMutableSet *incomplete =
            [incompleteKinds mutableCopy] ?: [NSMutableSet set];
        NSArray *final = [self
            prepareFinalEntriesFromMerged:merged
                              deferUnseen:deferUnseen
                             deferChanged:deferChanged
                          baselineEntries:baselineEntries
                   baselineIncompleteKinds:baselineIncompleteKinds
                    baselineUnreadableKeys:baselineUnreadableKeys
                   baselineUnreadableKinds:baselineUnreadableKinds
                          incompleteKinds:incomplete];
        __block BOOL applied = NO;
        __block BOOL mismatched = NO;
        [self performOnMainQueueSync:^{
            if (![[self collectableDefaultsSnapshotCanonical:NO]
                    isEqual:before]) {
                return;
            }
            [self applyMergedEntries:final
                     incompleteKinds:incomplete];
            mismatched = [self
                saveMetaFromMergedEntries:final
                          incompleteKinds:incomplete];
            applied = YES;
        }];
        if (!applied) {
            continue;
        }
        if (mismatch) {
            *mismatch = mismatched;
        }
        return [self afterApplyRecollectFinalEntries:final
                                     incompleteKinds:incomplete];
    }
    __block NSArray<NSDictionary *> *final = nil;
    __block BOOL mismatched = NO;
    [self performOnMainQueueSync:^{
        final = [self applyAndSaveMetaOnMainQueue:merged
                                      deferUnseen:deferUnseen
                                     deferChanged:deferChanged
                                  baselineEntries:baselineEntries
                           baselineIncompleteKinds:baselineIncompleteKinds
                            baselineUnreadableKeys:baselineUnreadableKeys
                           baselineUnreadableKinds:baselineUnreadableKinds
                                  incompleteKinds:incompleteKinds
                                         mismatch:&mismatched];
    }];
    if (mismatch) {
        *mismatch = mismatched;
    }
    return final;
}

- (NSArray<NSDictionary *> *)applyAndSaveMeta:(NSArray<NSDictionary *> *)merged
                                deferUnseen:(BOOL)deferUnseen
                               deferChanged:(BOOL)deferChanged
                            baselineEntries:
                                (NSArray<NSDictionary *> *_Nullable)baselineEntries
                     baselineIncompleteKinds:
                         (NSSet<NSString *> *_Nullable)baselineIncompleteKinds
                              incompleteKinds:(NSSet<NSString *> *)incompleteKinds
                                     mismatch:(BOOL *_Nullable)mismatch {
    return [self applyAndSaveMeta:merged
                     deferUnseen:deferUnseen
                    deferChanged:deferChanged
                 baselineEntries:baselineEntries
          baselineIncompleteKinds:baselineIncompleteKinds
           baselineUnreadableKeys:nil
          baselineUnreadableKinds:nil
                   incompleteKinds:incompleteKinds
                          mismatch:mismatch];
}

/// Fresh collect + restamp + merge. Any queue (collect is
/// defaults/Keychain reads; translation via snapshot).
- (NSArray<NSDictionary *> *)
    prepareFinalEntriesFromMerged:(NSArray<NSDictionary *> *)merged
                      deferUnseen:(BOOL)deferUnseen
                     deferChanged:(BOOL)deferChanged
                  baselineEntries:
                      (NSArray<NSDictionary *> *_Nullable)baselineEntries
           baselineIncompleteKinds:
               (NSSet<NSString *> *_Nullable)baselineIncompleteKinds
            baselineUnreadableKeys:
                (NSSet<NSString *> *_Nullable)baselineUnreadableKeys
           baselineUnreadableKinds:
               (NSSet<NSString *> *_Nullable)baselineUnreadableKinds
                  incompleteKinds:(NSMutableSet *)incomplete {
    NSArray *fresh = [self collectLocalEntriesDeferUnseen:deferUnseen
                                             deferChanged:deferChanged
                                                    dirty:NULL
                                             genuineDirty:NULL
                                          genuineKeys:nil
                                          incompleteKinds:incomplete];
    // An entry edited during the round-trip differs from the
    // merged snapshot AND from the baseline collect that fed
    // the merge; deferral stamps (epoch 1 / last-synced+1) are
    // for pre-existing local state, not for an edit the user
    // just made, so re-stamp those. A fresh entry identical to
    // the baseline that differs from the snapshot is the
    // pre-existing local value that already lost the initial
    // merge: restamping it crowned the loser and pushed the
    // stale value (or its tombstone) back over the cloud edit
    // that had just won.
    NSMutableDictionary<NSString *, NSDictionary *> *mergedByKey =
        [NSMutableDictionary dictionary];
    for (NSDictionary *entry in merged) {
        mergedByKey[LCEntryKey(entry[@"kind"], entry[@"id"])] = entry;
    }
    NSMutableDictionary<NSString *, NSDictionary *> *baselineByKey =
        [NSMutableDictionary dictionary];
    for (NSDictionary *entry in baselineEntries ?: @[]) {
        baselineByKey[LCEntryKey(entry[@"kind"], entry[@"id"])] = entry;
    }
    long long now = (long long)[[NSDate date] timeIntervalSince1970];
    // Pre-apply meta (= baseline meta) for the kind-coarse
    // restamp judgement below; loaded once, not per entry.
    NSDictionary *baselineMeta =
        (baselineIncompleteKinds.count ||
         baselineUnreadableKinds.count)
            ? [self loadMeta] : @{};
    NSMutableArray *adjusted = [NSMutableArray arrayWithCapacity:fresh.count];
    for (NSDictionary *entry in fresh) {
        NSString *key = LCEntryKey(entry[@"kind"], entry[@"id"]);
        NSDictionary *snapshot = mergedByKey[key];
        NSDictionary *baseline = baselineByKey[key];
        BOOL differs = !snapshot ||
            [entry[@"deleted"] boolValue] !=
                [snapshot[@"deleted"] boolValue] ||
            (![entry[@"deleted"] boolValue] &&
             ![LCCanonicalJSONString(entry[@"value"])
                 isEqualToString:LCCanonicalJSONString(snapshot[@"value"])]);
        BOOL changedFromBaseline;
        if (!baselineEntries) {
            // No baseline recorded: keep the old behavior
            // rather than dropping a during-round-trip edit.
            changedFromBaseline = YES;
        } else if (baseline) {
            changedFromBaseline =
                [entry[@"deleted"] boolValue] !=
                    [baseline[@"deleted"] boolValue] ||
                (![entry[@"deleted"] boolValue] &&
                 ![LCCanonicalJSONString(entry[@"value"])
                     isEqualToString:
                         LCCanonicalJSONString(baseline[@"value"])]);
        } else {
            // Absent from the baseline: created during the
            // round-trip, unless it was unreadable at the
            // baseline collect (incomplete kind, or a
            // per-entry/per-kind unreadable store cell for
            // tweak/binding/follow/ignored) and is merely
            // readable now — that pre-existing value must
            // still lose to the cloud copy it never merged
            // against, not restamp to now over it.
            // Kind-level unreadable/incomplete is coarse: it
            // says SOME item of the kind could not be read,
            // not that this one pre-existed. An entry whose
            // key is absent from meta was never synced, so
            // absent-from-baseline means created during the
            // round-trip and it may restamp; a key already in
            // meta is the pre-existing (possibly the
            // unreadable) item becoming readable and must
            // still defer. Per-key unreadable always defers.
            BOOL kindCoarse =
                [baselineIncompleteKinds
                    containsObject:entry[@"kind"]] ||
                [baselineUnreadableKinds
                    containsObject:entry[@"kind"]];
            changedFromBaseline =
                ![baselineUnreadableKeys containsObject:key] &&
                (!kindCoarse || !baselineMeta[key]);
        }
        // No snapshot at all means the entry is new since the
        // merge (created during the round-trip): it must
        // re-stamp too. Comparing its epoch-1 deferral stamp
        // against a missing snapshot's 0 never fired, so the
        // new entry pushed stamped epoch 1 and lost to any
        // later tombstone/edit from another device.
        if (LCUpdaterSyncFreshEntryNeedsRestamp(
                differs, snapshot != nil,
                deferUnseen || deferChanged, changedFromBaseline,
                [entry[@"updatedAt"] longLongValue],
                [snapshot[@"updatedAt"] longLongValue])) {
            NSMutableDictionary *restamped = [entry mutableCopy];
            restamped[@"updatedAt"] =
                @(LCUpdaterSyncCappedCollectStamp(
                    MAX(now,
                        [snapshot[@"updatedAt"] longLongValue] + 1),
                    now));
            restamped[@"deviceId"] = [self deviceId];
            [adjusted addObject:restamped];
        } else {
            [adjusted addObject:entry];
        }
    }
    LCUpdaterSyncMergeResult *result =
        LCUpdaterSyncMergeEntries(adjusted, merged, [NSDate date]);
    return [self entriesByPreservingFutureFieldsInMerged:result.entries
                                              fromRemote:merged];
}

- (NSArray<NSDictionary *> *)
    afterApplyRecollectFinalEntries:(NSArray *)final
                    incompleteKinds:(NSMutableSet *)incomplete {
    // An edit that landed during apply itself: recollect and, if
    // it beats `final`, return it unpushed so the converge loop
    // pushes and re-applies it instead of meta certifying it.
    NSArray *after = [self collectLocalEntriesDeferUnseen:NO
                                             deferChanged:NO
                                                    dirty:NULL
                                             genuineDirty:NULL
                                          genuineKeys:nil
                                          incompleteKinds:incomplete];
    LCUpdaterSyncMergeResult *afterMerge =
        LCUpdaterSyncMergeEntries(after, final, [NSDate date]);
    NSArray<NSDictionary *> *afterEntries =
        [self entriesByPreservingFutureFieldsInMerged:afterMerge.entries
                                           fromRemote:final];
    if (![LCCanonicalJSONString(afterEntries)
            isEqualToString:LCCanonicalJSONString(final) ?: @""]) {
        return afterEntries;
    }
    return final;
}

- (NSArray<NSDictionary *> *)
    applyAndSaveMetaOnMainQueue:(NSArray<NSDictionary *> *)merged
                    deferUnseen:(BOOL)deferUnseen
                   deferChanged:(BOOL)deferChanged
                baselineEntries:
                    (NSArray<NSDictionary *> *_Nullable)baselineEntries
         baselineIncompleteKinds:
             (NSSet<NSString *> *_Nullable)baselineIncompleteKinds
          baselineUnreadableKeys:
              (NSSet<NSString *> *_Nullable)baselineUnreadableKeys
         baselineUnreadableKinds:
             (NSSet<NSString *> *_Nullable)baselineUnreadableKinds
                incompleteKinds:(NSSet<NSString *> *)incompleteKinds
                       mismatch:(BOOL *_Nullable)mismatch {
    NSMutableSet *incomplete =
        [incompleteKinds mutableCopy] ?: [NSMutableSet set];
    NSArray *final = [self
        prepareFinalEntriesFromMerged:merged
                          deferUnseen:deferUnseen
                         deferChanged:deferChanged
                      baselineEntries:baselineEntries
               baselineIncompleteKinds:baselineIncompleteKinds
                baselineUnreadableKeys:baselineUnreadableKeys
               baselineUnreadableKinds:baselineUnreadableKinds
                      incompleteKinds:incomplete];
    [self applyMergedEntries:final incompleteKinds:incomplete];
    BOOL mismatched =
        [self saveMetaFromMergedEntries:final incompleteKinds:incomplete];
    if (mismatch) {
        *mismatch = mismatched;
    }
    return [self afterApplyRecollectFinalEntries:final
                                 incompleteKinds:incomplete];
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
    // A transport error (connection dropped mid-body) or an
    // oversized cancelled body voids the response: status
    // reads 0 even when headers carried a 200, so callers
    // checking status == 200 never parse a truncated body as
    // a complete copy. delegate.error was previously unread.
    result.status = LCUpdaterSyncHTTPStatusForDelegate(
        delegate.response.statusCode, delegate.error != nil,
        delegate.tooLarge);
    result.etag = [delegate.response valueForHTTPHeaderField:@"ETag"];
    result.linkHeader = [delegate.response valueForHTTPHeaderField:@"Link"];
    result.oauthScopes =
        [delegate.response valueForHTTPHeaderField:@"X-OAuth-Scopes"];
    if (delegate.tooLarge) {
        result.messageKey = kSyncGistMsgTooLarge;
        return result;
    }
    if (delegate.error) {
        result.messageKey = kSyncGistMsgNetwork;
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
    // Classic PATs report X-OAuth-Scopes on every response; when
    // the header is present and lacks "gist", fail with the
    // permission message immediately instead of misreading a
    // 200/404 from an endpoint the token cannot really use.
    // Fine-grained tokens omit the header: fall through to the
    // existing 403/404 mapping in messageForResult:.
    if (result.oauthScopes) {
        BOOL hasGistScope = NO;
        for (NSString *scope in
             [result.oauthScopes componentsSeparatedByString:@","]) {
            if ([[scope stringByTrimmingCharactersInSet:
                            [NSCharacterSet whitespaceCharacterSet]]
                    isEqualToString:@"gist"]) {
                hasGistScope = YES;
            }
        }
        if (!hasGistScope && !result.messageKey) {
            result.status = 403;
            result.messageKey = kSyncGistMsgGistPermission;
        }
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

#pragma mark Known copies / account provenance

- (NSArray<NSString *> *)knownSyncGistIds {
    NSArray<NSString *> *ids =
        LCUpdaterSyncPendingCleanupIdsFromStoredValue(
            [[self defaults] objectForKey:kSyncGistKnownGistIdsKey]);
    NSMutableArray<NSString *> *valid = [NSMutableArray array];
    for (NSString *gistId in ids) {
        if (LCIsValidGistId(gistId)) {
            [valid addObject:gistId];
        }
    }
    return [valid copy];
}

- (void)recordKnownSyncGistIds:(NSArray<NSString *> *)gistIds {
    NSMutableArray<NSString *> *known =
        [[self knownSyncGistIds] mutableCopy];
    for (NSString *gistId in gistIds ?: @[]) {
        if (LCIsValidGistId(gistId) &&
            ![known containsObject:gistId]) {
            [known addObject:gistId];
        }
    }
    // Bound the record; dropping the oldest ids only weakens
    // the unproven-cleanup warning, never deletes anything.
    while (known.count > 200) {
        [known removeObjectAtIndex:0];
    }
    [self setDefaultsObject:known.count ? [known copy] : nil
                     forKey:kSyncGistKnownGistIdsKey];
}

- (void)removeKnownSyncGistIds:(NSSet<NSString *> *)gistIds {
    if (!gistIds.count) {
        return;
    }
    NSArray<NSString *> *remaining =
        LCUpdaterSyncPendingCleanupIdsByRemovingIds(
            [self knownSyncGistIds], gistIds);
    [self setDefaultsObject:remaining.count ? remaining : nil
                     forKey:kSyncGistKnownGistIdsKey];
}

- (NSNumber *_Nullable)storedAccountId {
    NSNumber *stored =
        [[self defaults] objectForKey:kSyncGistAccountIdKey];
    return [stored isKindOfClass:[NSNumber class]] &&
                   !LCIsBoolNumber(stored) &&
                   stored.longLongValue > 0
               ? stored
               : nil;
}

/// The token's GitHub account id, or nil when it cannot be
/// proven (network, scope, malformed response). Unknown is
/// never treated as "same account" by destructive paths.
- (NSNumber *_Nullable)fetchAccountIdWithToken:(NSString *)token {
    LCSyncHTTPResult *result = [self
        performRequest:[self requestWithMethod:@"GET"
                                          path:@"/user"
                                         token:token
                                          body:nil
                                          etag:nil]];
    if (result.status != 200) {
        return nil;
    }
    NSDictionary *user =
        LCSyncSafeDictionary([self jsonObjectFromResult:result]);
    NSNumber *accountId =
        [user[@"id"] isKindOfClass:[NSNumber class]] ? user[@"id"]
                                                     : nil;
    if (!accountId || LCIsBoolNumber(accountId) ||
        accountId.longLongValue <= 0 ||
        !LCSyncSafeString(user[@"login"]).length) {
        return nil;
    }
    _verifiedAccountId = accountId;
    return accountId;
}

- (LCUpdaterGistSyncAccountProvenance)accountProvenanceWithToken:
    (NSString *)token {
    NSNumber *stored = [self storedAccountId];
    NSNumber *current = [self fetchAccountIdWithToken:token];
    return LCUpdaterGistSyncAccountProvenanceFor(
        stored.longLongValue, current.longLongValue);
}

/// Record the token's account as the sync account after an
/// operation that adopts/creates the copy in that account
/// (enable, confirm, rotation). When the account cannot be
/// proven, clear the stored id instead of retaining it: after
/// an account switch the retained old id made every later
/// sync fail CloudNotFound at the account gate, with enable
/// also refused while enabled. A cleared id is re-recorded
/// opportunistically by the next sync against the stored
/// Gist id, which cannot resolve in another account.
- (void)recordCurrentAccountIdWithToken:(NSString *)token {
    NSNumber *accountId = [self fetchAccountIdWithToken:token];
    // Persist immediately, not only via persistEnabled: the
    // duplicate cleanup that follows an account-switch
    // confirm/rotation checks provenance against the stored
    // id, and the old value blocked it as a different account.
    [self setDefaultsObject:accountId forKey:kSyncGistAccountIdKey];
}

/// List every sync-copy candidate in the account: private and
/// public Gists carrying exactly the sync file and the exact
/// sync description.
/// Public copies are listed only so password change / reset /
/// delete can merge and remove them; they are never adopted
/// or written. *truncated is YES when the page cap was hit
/// with a full last page, so absence (or a complete
/// duplicate list) cannot be proven from the result.
/// `recordKnown` records the listed ids as known copies of
/// this lineage (cleanup/duplicate contexts only: listing
/// another account during a cancelled enable must not
/// contaminate the known set).
- (BOOL)listSyncGistCandidatesWithToken:(NSString *)token
                             candidates:
                                 (NSArray<NSDictionary *> *_Nullable *_Nullable)
                                     candidates
                              truncated:(BOOL *_Nullable)truncated
                            recordKnown:(BOOL)recordKnown
                                message:
                                    (NSString *_Nullable *_Nullable)message {
    NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
    BOOL hitCap = NO;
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
            NSString *candidate = LCSyncSafeString(gist[@"id"]);
            // Exact identity: substring match deleted user
            // backups/forks carrying extra files.
            if (LCIsValidGistId(candidate) &&
                LCUpdaterGistSyncGistIdentityMatches(
                    gist, candidate, kSyncGistGistDescription,
                    kSyncGistGistFileName, YES)) {
                [found addObject:@{
                    @"id" : candidate,
                    @"updated" : LCSyncSafeString(gist[@"updated_at"]) ?: @"",
                    @"public" : @([gist[@"public"] boolValue]),
                }];
            }
        }
        if (gists.count < 100) {
            break;
        }
        if (page == kSyncGistMaxGistListPages) {
            hitCap = YES;
        }
    }
    if (recordKnown) {
        NSMutableArray<NSString *> *ids = [NSMutableArray array];
        for (NSDictionary *candidate in found) {
            [ids addObject:candidate[@"id"]];
        }
        [self recordKnownSyncGistIds:ids];
    }
    if (candidates) {
        *candidates = found;
    }
    if (truncated) {
        *truncated = hitCap;
    }
    return YES;
}

- (BOOL)listSyncGistCandidatesWithToken:(NSString *)token
                             candidates:
                                 (NSArray<NSDictionary *> *_Nullable *_Nullable)
                                     candidates
                              truncated:(BOOL *_Nullable)truncated
                                message:
                                    (NSString *_Nullable *_Nullable)message {
    return [self listSyncGistCandidatesWithToken:token
                                      candidates:candidates
                                       truncated:truncated
                                     recordKnown:NO
                                         message:message];
}

/// Find the sync Gist by listing the account's Gists. Returns YES
/// with *gistId nil when none exists yet. Only private Gists
/// count. Duplicates (two devices created one each before either
/// stored the id) resolve deterministically to the most recently
/// updated, ties by smallest id, and set duplicateGistsFound so
/// the caller can warn; the loser is left untouched until a
/// password change, reset, purge or delete merges and removes
/// it. A public copy also sets the warning. When the list is
/// truncated and no private copy was seen, absence is
/// unproven: fail instead of letting the caller create yet
/// another copy.
- (BOOL)findGistIdWithToken:(NSString *)token
                     gistId:(NSString *_Nullable *_Nullable)gistId
                    message:(NSString *_Nullable *_Nullable)message {
    NSArray<NSDictionary *> *candidates = nil;
    BOOL truncated = NO;
    if (![self listSyncGistCandidatesWithToken:token
                                    candidates:&candidates
                                     truncated:&truncated
                                       message:message]) {
        return NO;
    }
    NSString *bestId = nil;
    NSString *bestUpdated = nil;
    NSUInteger privateCount = 0;
    BOOL publicFound = NO;
    for (NSDictionary *candidate in candidates) {
        if ([candidate[@"public"] boolValue]) {
            publicFound = YES;
            continue;
        }
        privateCount++;
        NSString *candidateId = candidate[@"id"];
        NSString *updated = candidate[@"updated"];
        NSComparisonResult order = [updated compare:bestUpdated ?: @""];
        if (!bestId || order == NSOrderedDescending ||
            (order == NSOrderedSame &&
             [candidateId compare:bestId] == NSOrderedAscending)) {
            bestId = candidateId;
            bestUpdated = updated;
        }
    }
    // Live state, not a latch: a public/duplicate copy the
    // user deleted by hand must stop warning on the next
    // listing instead of staying latched until some other
    // path happens to clear it.
    _duplicateGistsFound =
        privateCount > 1 || publicFound || (truncated && bestId);
    _duplicateKeptCurrentFound = NO;
    // A public copy is never adopted or deleted by a
    // normal sync round; the warning must say so instead
    // of the generic duplicate message, which reads as
    // if every copy found were private and handled.
    _publicGistsFound = publicFound;
    if (_duplicateGistsFound) {
        LCUpdaterLog(@"Cloud Sync found %lu private and %@ public sync "
                     @"Gists%@; using the most recently updated private copy",
                     (unsigned long)privateCount,
                     publicFound ? @"a" : @"no",
                     truncated ? @" (list truncated)" : @"");
    }
    if (!bestId && truncated) {
        if (message) {
            *message = kSyncGistMsgGeneric;
        }
        return NO;
    }
    if (gistId) {
        *gistId = bestId;
    }
    return YES;
}

/// Probe one Gist's identity without reading its envelope:
/// 200 = exact sync identity (public only when
/// `allowPublic`), 404 = not visible to this token, anything
/// else = unproven. A public Gist fetched by id proves
/// nothing about ownership, so public identity counts only
/// with listing proof (`allowPublic` from a candidate list
/// of this account).
- (NSInteger)probeGistIdentity:(NSString *)gistId
                         token:(NSString *)token
                   allowPublic:(BOOL)allowPublic {
    NSString *path = [@"/gists/" stringByAppendingString:gistId];
    LCSyncHTTPResult *probe = [self
        performRequest:[self requestWithMethod:@"GET"
                                          path:path
                                         token:token
                                          body:nil
                                          etag:nil]];
    if (probe.status == 404) {
        return 404;
    }
    if (probe.status != 200) {
        return probe.status ?: 0;
    }
    NSDictionary *gist =
        LCSyncSafeDictionary([self jsonObjectFromResult:probe]);
    return LCUpdaterGistSyncGistIdentityMatches(
               gist, gistId, kSyncGistGistDescription,
               kSyncGistGistFileName, allowPublic)
               ? 200
               : 422;
}

/// Delete one Gist only after proving it is a sync copy:
/// exact id/description/file set on a fresh probe, private
/// (or public with listing proof from this account). A
/// stored id reused for an ordinary private Gist, a sync
/// Gist with a file added or description changed, and a
/// public copy owned by another account are all left
/// untouched. A 404 is proven gone only with listing proof
/// (the id was in this account's own listing); without it,
/// 404 cannot distinguish deleted from wrong account.
- (BOOL)deleteVerifiedGistId:(NSString *)gistId
                     token:(NSString *)token
               listedProof:(BOOL)listedProof
                   message:(NSString *_Nullable *_Nullable)message {
    NSInteger probe = [self probeGistIdentity:gistId
                                        token:token
                                  allowPublic:listedProof];
    if (probe == 404) {
        if (listedProof) {
            return YES;
        }
        if (message) {
            *message = kSyncGistMsgCloudNotFound;
        }
        return NO;
    }
    if (probe != 200) {
        if (message) {
            *message = probe == 422 ? kSyncGistMsgRemoteInvalid
                                    : kSyncGistMsgGistPermission;
        }
        return NO;
    }
    NSString *path = [@"/gists/" stringByAppendingString:gistId];
    LCSyncHTTPResult *result = [self
        performRequest:[self requestWithMethod:@"DELETE"
                                          path:path
                                         token:token
                                          body:nil
                                          etag:nil]];
    if (result.status == 204) {
        return YES;
    }
    if (message) {
        // It existed with exact identity at probe time, so a
        // 404 here is a permission/account problem, not
        // "already gone".
        *message = result.status == 404
                       ? kSyncGistMsgGistPermission
                       : [self messageForResult:result write:YES];
    }
    return NO;
}

/// Remove sync copies except `keepGistId`, but only copies
/// in `allowedIds`: duplicates the caller already merged
/// into the keep copy, or recorded as merged by the
/// rotation that created the keep copy. An unmerged
/// duplicate (including a manual backup with the same
/// description that this build cannot decrypt/merge) is
/// left in place and cleanup reports incomplete instead of
/// deleting its unique entries. `expectedIds` plus every
/// known copy id must be proven gone: a known id missing
/// from the listing (file added, description changed,
/// another account) is probed, and anything but a proven
/// deletion / proven-gone keeps cleanup incomplete and the
/// marker/warning pinned. The keep copy itself must be
/// listed in this account for cleanup to complete.
- (NSString *_Nullable)deleteDuplicateGistsExcept:(NSString *)keepGistId
                                            token:(NSString *)token
                                   warningMessage:(NSString *)warningMessage
                                      expectedIds:
                                          (NSSet<NSString *> *)expectedIds
                                       allowedIds:
                                           (NSSet<NSString *> *)allowedIds
                                       deletedIds:
                                           (NSSet<NSString *> *_Nullable *_Nullable)
                                               deletedIds {
    if (deletedIds) {
        *deletedIds = nil;
    }
    LCUpdaterGistSyncAccountProvenance provenance =
        [self accountProvenanceWithToken:token];
    if (provenance == LCUpdaterGistSyncAccountDifferent) {
        LCUpdaterLog(@"Cloud Sync duplicate cleanup: token account "
                     @"differs from the sync account; nothing deleted");
        _duplicateGistsFound = YES;
        return warningMessage;
    }
    NSArray<NSDictionary *> *candidates = nil;
    BOOL truncated = NO;
    NSString *failure = nil;
    if (![self listSyncGistCandidatesWithToken:token
                                    candidates:&candidates
                                     truncated:&truncated
                                   recordKnown:YES
                                       message:&failure]) {
        LCUpdaterLog(@"Cloud Sync duplicate cleanup could not list "
                     @"Gists: %@",
                     failure ?: kSyncGistMsgGeneric);
        return warningMessage;
    }
    NSMutableSet<NSString *> *candidateIds = [NSMutableSet set];
    for (NSDictionary *candidate in candidates) {
        [candidateIds addObject:candidate[@"id"]];
    }
    BOOL keepListed = [candidateIds containsObject:keepGistId ?: @""];
    NSMutableSet<NSString *> *expected = [NSMutableSet set];
    [expected unionSet:expectedIds ?: [NSSet set]];
    [expected addObjectsFromArray:[self knownSyncGistIds]];
    [expected removeObject:keepGistId ?: @""];
    NSSet<NSString *> *allowed = allowedIds ?: [NSSet set];
    NSMutableSet<NSString *> *deleted = [NSMutableSet set];
    NSUInteger unmerged = 0;
    NSUInteger failedDeletes = 0;
    for (NSString *candidateId in
         LCUpdaterSyncGistIdsToDeleteAfterRotation(candidates,
                                                   keepGistId)) {
        if (![allowed containsObject:candidateId]) {
            unmerged++;
            LCUpdaterLog(@"Cloud Sync duplicate Gist left in place: "
                         @"not merged into the current copy");
            continue;
        }
        if ([self deleteVerifiedGistId:candidateId
                                 token:token
                           listedProof:YES
                               message:&failure]) {
            [deleted addObject:candidateId];
        } else {
            failedDeletes++;
            LCUpdaterLog(@"Cloud Sync duplicate Gist delete failed: %@",
                         failure ?: kSyncGistMsgGeneric);
        }
    }
    // Known/expected copies the listing did not show: the
    // old envelope may still sit in their revision history
    // under a changed description or an added file. Probe
    // each; only a proven deletion or a 404 with the keep
    // copy listed in this account (same lineage, recorded
    // expected id) proves it gone.
    NSUInteger unproven = 0;
    for (NSString *expectedId in expected) {
        if ([candidateIds containsObject:expectedId] ||
            [deleted containsObject:expectedId]) {
            continue;
        }
        if (!LCIsValidGistId(expectedId)) {
            unproven++;
            continue;
        }
        NSInteger probe = [self probeGistIdentity:expectedId
                                            token:token
                                      allowPublic:NO];
        if (probe == 404 &&
            LCUpdaterGistSyncProbe404ProvesGone(
                provenance == LCUpdaterGistSyncAccountSame,
                keepListed ? 1 : 0, truncated, YES,
                [self storedAccountId] != nil)) {
            [deleted addObject:expectedId];
        } else if (probe == 200 &&
                   [allowed containsObject:expectedId] &&
                   [self deleteVerifiedGistId:expectedId
                                        token:token
                                  listedProof:NO
                                      message:&failure]) {
            [deleted addObject:expectedId];
        } else {
            unproven++;
            LCUpdaterLog(@"Cloud Sync known old copy not proven "
                         @"deleted (probe %ld); cleanup incomplete",
                         (long)probe);
        }
    }
    [self removeKnownSyncGistIds:deleted];
    if (deletedIds) {
        *deletedIds = [deleted copy];
    }
    if (LCUpdaterGistSyncCleanupComplete(truncated, keepListed,
                                         unproven, unmerged,
                                         failedDeletes)) {
        _duplicateGistsFound = NO;
        _publicGistsFound = NO;
        _duplicateKeptCurrentFound = NO;
        return nil;
    }
    _duplicateGistsFound = YES;
    return unmerged ? kSyncGistMsgDuplicateUnmerged
                    : warningMessage;
}

/// Fetch one Gist, optionally conditional on the stored ETag.
/// 404 is reported as notFound, not an error: the copy may have
/// been deleted on another device or the token may now belong
/// to a different account. The response identity is verified
/// exactly (id, description, sole sync file, private unless
/// `allowPublic` for merge-before-delete): a stored id
/// pointing at an ordinary Gist, or a sync Gist with a file
/// added / description changed, is never read as the copy.
- (BOOL)fetchGist:(NSString *)gistId
            token:(NSString *)token
             etag:(NSString *_Nullable)etag
      allowPublic:(BOOL)allowPublic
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
    if (!LCUpdaterGistSyncGistIdentityMatches(
            gist, gistId, kSyncGistGistDescription,
            kSyncGistGistFileName, allowPublic)) {
        if (message) {
            BOOL publicExact = LCUpdaterGistSyncGistIdentityMatches(
                gist, gistId, kSyncGistGistDescription,
                kSyncGistGistFileName, YES);
            *message = publicExact ? kSyncGistMsgPublicGist
                                   : kSyncGistMsgRemoteInvalid;
        }
        return NO;
    }
    NSDictionary *file =
        LCSyncSafeDictionary(LCSyncSafeDictionary(gist[@"files"])[kSyncGistGistFileName]);
    if (!file) {
        if (message) {
            *message = kSyncGistMsgRemoteInvalid;
        }
        return NO;
    }
    // Type-guarded: a junk-typed truncated field (array /
    // dictionary from a hostile or corrupted response) must
    // not crash on boolValue; anything present that is not a
    // readable false fails closed as truncated.
    if (LCUpdaterSyncSafeBoolValue(file[@"truncated"],
                                   file[@"truncated"] != nil)) {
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
    fetched.isPublic = [gist[@"public"] boolValue];
    if (remote) {
        *remote = fetched;
    }
    return YES;
}

- (BOOL)fetchGist:(NSString *)gistId
            token:(NSString *)token
             etag:(NSString *_Nullable)etag
           remote:(LCSyncRemote *_Nullable *_Nullable)remote
          message:(NSString *_Nullable *_Nullable)message {
    return [self fetchGist:gistId
                     token:token
                      etag:etag
               allowPublic:NO
                    remote:remote
                   message:message];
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
/// envelope. Outputs the resulting id and ETag. The response
/// identity is verified exactly: a PATCH answer naming a
/// different id, a changed description/file set, or a public
/// copy is never certified as the sync copy.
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
        // Deleted elsewhere, or the token now belongs to another
        // account. Never silently create a fresh copy in whatever
        // account the token points at; the user re-enables (with
        // confirmation) or resets explicitly.
        if (message) {
            *message = kSyncGistMsgCloudNotFound;
        }
        return NO;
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
    if (!LCIsValidGistId(resultId) ||
        (!creating && ![resultId isEqualToString:gistId]) ||
        !LCUpdaterGistSyncGistIdentityMatches(
            gist, resultId, kSyncGistGistDescription,
            kSyncGistGistFileName, NO)) {
        // The write may have landed under the reported id;
        // surface it so rotation can track the orphan instead
        // of certifying an unverified identity.
        if (outGistId && LCIsValidGistId(resultId)) {
            *outGistId = resultId;
        }
        if (message) {
            BOOL publicExact = LCUpdaterGistSyncGistIdentityMatches(
                gist, resultId ?: @"", kSyncGistGistDescription,
                kSyncGistGistFileName, YES);
            *message = publicExact ? kSyncGistMsgPublicGist
                                   : kSyncGistMsgRemoteInvalid;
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

/// Delete the stored copy by id, identity-verified. A 404
/// probe is NOT success: it cannot distinguish "already
/// gone" from "wrong account / missing scope", and a public
/// copy fetched by id proves nothing about ownership.
- (BOOL)deleteGist:(NSString *)gistId
                      token:(NSString *)token
                    message:(NSString *_Nullable *_Nullable)message {
    return [self deleteVerifiedGistId:gistId
                                token:token
                          listedProof:NO
                              message:message];
}

#pragma mark Envelope encode / decode

/// Too-large message naming the largest entry kinds, so the
/// user can tell what to trim instead of guessing. Detail rides
/// after a newline for the UI's format localization.
- (NSString *)tooLargeMessageForEntries:(NSArray<NSDictionary *> *)entries {
    NSDictionary *report = LCUpdaterSyncEntrySizeReport(
        entries, LCUpdaterSyncEnvelopePlaintextBudget);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSDictionary *row in report[@"largestKinds"]) {
        NSUInteger kb =
            MAX((NSUInteger)1,
                ([row[@"bytes"] unsignedIntegerValue] + 512) / 1024);
        [parts addObject:[NSString stringWithFormat:@"%@ %lu KB (%lu)",
                                                    row[@"kind"],
                                                    (unsigned long)kb,
                                                    (unsigned long)
                                                        [row[@"count"]
                                                            unsignedIntegerValue]]];
    }
    LCUpdaterLog(@"Cloud Sync envelope over budget: %lu bytes, "
                 @"largest kinds %@",
                 (unsigned long)[report[@"totalBytes"]
                                     unsignedIntegerValue],
                 [parts componentsJoinedByString:@", "]);
    return [NSString stringWithFormat:@"%@\n%@",
                                      kSyncGistMsgTooLargeFormat,
                                      [parts componentsJoinedByString:@", "]];
}

/// Encrypt merged entries under key material into an envelope.
/// Entries are budgeted before encryption: the Gist file must
/// stay under the API's 1 MB read truncation, and base64
/// ciphertext expands plaintext by 4/3 (see
/// LCUpdaterSyncEnvelopePlaintextBudget). No compression: an
/// older build must still read the same cloud copy.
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
        // Fail-closed with a diagnosable trace: count only,
        // never entry values (the payload builder dropped
        // an entry an upstream contract said could not
        // exist; without this the sync just fails generic
        // forever with nothing to inspect).
        LCUpdaterLog(@"Cloud Sync envelope build failed: "
                     @"payload %@, %lu entries",
                     payload ? @"unserializable" : @"rejected",
                     (unsigned long)entries.count);
        if (message) {
            *message = kSyncGistMsgGeneric;
        }
        return nil;
    }
    NSDictionary *sizeReport = LCUpdaterSyncEntrySizeReport(
        entries, LCUpdaterSyncEnvelopePlaintextBudget);
    if ([sizeReport[@"overBudget"] boolValue] ||
        plaintext.length > LCUpdaterSyncEnvelopePlaintextBudget) {
        if (message) {
            *message = [self tooLargeMessageForEntries:entries];
        }
        return nil;
    }
    NSError *error = nil;
    // Envelope device is plaintext metadata visible to GitHub:
    // keep it generic, never the stable device UUID (that stays
    // inside the encrypted payload as the merge tie-breaker).
    NSString *deviceName =
        [UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad
            ? @"iPad"
            : @"iPhone";
    NSDictionary *envelope = LCUpdaterSyncEncryptDataWithKeyData(
        plaintext, keyData, salt, iterations, deviceName, [NSDate date],
        &error);
    if (!envelope) {
        if (message) {
            *message = error.code == LCUpdaterSyncCryptoErrorPayloadTooLarge
                           ? [self tooLargeMessageForEntries:entries]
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
    // Freeze clock-clamped stamps at the first-seen bound
    // recorded in meta, so a skewed peer's far-future entry
    // does not re-clamp to a moving now+1h bound each round
    // and suppress local edits indefinitely (the clamped
    // stamp is never pushed back when the merge equals the
    // parsed remote, so the cloud original stays skewed).
    return parsed.clockClamped
               ? LCUpdaterSyncResultByFreezingClampedStamps(
                     parsed, [self loadMeta])
               : parsed;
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

/// Parse an envelope with a typed password, trying the
/// normalized derivation first and the exact spelling second
/// (envelopes written before Unicode normalization under a
/// decomposed password). Outputs the key material that
/// opened it, so the caller adopts/pushes with the same key.
- (LCUpdaterSyncMergeResult *_Nullable)parseEnvelope:(NSDictionary *)envelope
                                        withPassword:(NSString *)password
                                                salt:(NSData *)salt
                                          iterations:(NSUInteger)iterations
                                             keyData:(NSData *_Nullable *_Nullable)keyData
                                             message:(NSString *_Nullable *_Nullable)message {
    NSData *derived = LCUpdaterSyncDeriveKeyData(
        password ?: @"", salt, iterations, NULL);
    LCUpdaterSyncMergeResult *parsed =
        derived ? [self parseEnvelope:envelope
                              keyData:derived
                                 salt:salt
                           iterations:iterations
                              message:message]
                : nil;
    if (!parsed &&
        ![LCUpdaterSyncNormalizedPassword(password ?: @"")
            isEqualToString:password ?: @""]) {
        NSData *exact = LCUpdaterSyncDeriveKeyDataExact(
            password ?: @"", salt, iterations, NULL);
        if (exact) {
            parsed = [self parseEnvelope:envelope
                                 keyData:exact
                                    salt:salt
                              iterations:iterations
                                 message:message];
            if (parsed) {
                derived = exact;
            }
        }
    }
    if (parsed && keyData) {
        *keyData = derived;
    }
    return parsed;
}

/// Merge every duplicate copy (except `keepGistId`) into
/// `baseEntries` before any of them is deleted. A duplicate
/// that cannot be fetched with exact identity, decrypted
/// with `keyData` (or, when a typed `password` is available,
/// with a key derived under that copy's own salt — an
/// independently created duplicate shares the password but
/// not the salt, so the cached key alone can never open
/// it), or merged without dropping entries is
/// recorded in `expectedIds` but NOT in `allowedIds`, so
/// cleanup leaves it in place and reports incomplete
/// instead of deleting its unique entries — a manual backup
/// with the same description included. Public duplicates
/// are fetched for merge only (never adopted/written), so a
/// public old-password copy can still be merged and then
/// deleted by the listed cleanup. Returns the merged
/// entries (baseEntries unchanged when listing fails or no
/// duplicate merges). `recordKnown` is NO when the listing
/// may be another account's and the user has not confirmed
/// adopting it (enable before confirmation, reset that will
/// not delete listed copies): recording those ids as known
/// copies of this lineage made later cleanup probe them in
/// the sync account and report incomplete forever. The
/// post-converge duplicate deletion records them then.
- (NSArray<NSDictionary *> *)entriesByMergingDuplicatesExcept:
                                  (NSString *_Nullable)keepGistId
                                                        token:(NSString *)token
                                                      password:(NSString *_Nullable)password
                                                      keyData:(NSData *_Nullable)keyData
                                                         salt:(NSData *_Nullable)salt
                                                   iterations:(NSUInteger)iterations
                                                  baseEntries:
                                                      (NSArray<NSDictionary *> *)baseEntries
                                                   allowedIds:
                                                       (NSMutableSet<NSString *> *)allowedIds
                                                  expectedIds:
                                                      (NSMutableSet<NSString *> *)expectedIds
                                                  fingerprints:
                                                      (NSMutableDictionary<NSString *, NSString *> *_Nullable)fingerprints
                                                  recordKnown:
                                                      (BOOL)recordKnown {
    NSArray<NSDictionary *> *candidates = nil;
    BOOL truncated = NO;
    NSString *failure = nil;
    if (![self listSyncGistCandidatesWithToken:token
                                    candidates:&candidates
                                     truncated:&truncated
                                   recordKnown:recordKnown
                                       message:&failure]) {
        LCUpdaterLog(@"Cloud Sync duplicate merge could not list "
                     @"Gists: %@",
                     failure ?: kSyncGistMsgGeneric);
        if (recordKnown) {
            [expectedIds addObjectsFromArray:[self knownSyncGistIds]];
            [expectedIds removeObject:keepGistId ?: @""];
        }
        return baseEntries;
    }
    NSArray<NSDictionary *> *merged = baseEntries;
    NSUInteger passwordDerivations = 0;
    for (NSDictionary *candidate in candidates) {
        NSString *candidateId = candidate[@"id"];
        if ([candidateId isEqualToString:keepGistId ?: @""]) {
            continue;
        }
        [expectedIds addObject:candidateId];
        if ((!keyData || !salt || !iterations) && !password.length) {
            continue; // Unmergeable here: never deleted.
        }
        LCSyncRemote *remote = nil;
        NSString *fetchFailure = nil;
        if (![self fetchGist:candidateId
                       token:token
                        etag:nil
                 allowPublic:YES
                      remote:&remote
                     message:&fetchFailure] ||
            remote.notFound) {
            LCUpdaterLog(@"Cloud Sync duplicate copy not merged "
                         @"(fetch %@); left in place",
                         fetchFailure ?: @"not found");
            continue;
        }
        LCUpdaterSyncMergeResult *parsed = nil;
        if (keyData && salt && iterations) {
            parsed = [self parseEnvelope:remote.envelope
                                 keyData:keyData
                                    salt:salt
                              iterations:iterations
                                 message:&fetchFailure];
        }
        if (!parsed && password.length &&
            passwordDerivations < 16) {
            // Different salt (independent duplicate) or a
            // copy re-keyed under the same password: derive
            // under this envelope's own salt. Capped: each
            // derivation is a full PBKDF2, and a pile of
            // manual backups must not hang enable; copies
            // past the cap stay unmerged and undeleted.
            NSData *candidateSalt = nil;
            NSUInteger candidateIterations = 0;
            if ([self envelope:remote.envelope
                          salt:&candidateSalt
                    iterations:&candidateIterations]) {
                passwordDerivations++;
                parsed = [self parseEnvelope:remote.envelope
                                withPassword:password
                                        salt:candidateSalt
                                  iterations:candidateIterations
                                     keyData:nil
                                     message:&fetchFailure];
            }
        }
        if (!parsed || parsed.droppedRemoteEntryCount ||
            parsed.droppedOverCapEntryCount) {
            LCUpdaterLog(@"Cloud Sync duplicate copy not merged "
                         @"(unreadable entries); left in place");
            continue;
        }
        LCUpdaterSyncMergeResult *combined =
            LCUpdaterSyncMergeEntries(merged, parsed.entries,
                                      [NSDate date]);
        if (combined.droppedEntryCount) {
            LCUpdaterLog(@"Cloud Sync duplicate copy not merged "
                         @"(merge would drop entries); left in place");
            continue;
        }
        merged = [self entriesByPreservingFutureFieldsInMerged:
                           combined.entries
                                                    fromRemote:
                                                        parsed.entries];
        [allowedIds addObject:candidateId];
        if (fingerprints) {
            fingerprints[candidateId] =
                LCSHA256Hex(LCCanonicalJSONString(remote.envelope)
                                ?: @"");
        }
    }
    return merged;
}

/// As above without a typed password: only duplicates the
/// cached key opens (same salt) merge; independently created
/// duplicates stay unmerged and undeleted until the user
/// enables again or changes the password.
- (NSArray<NSDictionary *> *)entriesByMergingDuplicatesExcept:
                                  (NSString *_Nullable)keepGistId
token:(NSString *)token
                                                      keyData:(NSData *_Nullable)keyData
                                                         salt:(NSData *_Nullable)salt
                                                   iterations:(NSUInteger)iterations
                                                  baseEntries:
                                                      (NSArray<NSDictionary *> *)baseEntries
                                                   allowedIds:
                                                       (NSMutableSet<NSString *> *)allowedIds
                                                  expectedIds:
                                                      (NSMutableSet<NSString *> *)expectedIds
                                                  recordKnown:
                                                      (BOOL)recordKnown {
    return [self entriesByMergingDuplicatesExcept:keepGistId
token:token
                                         password:nil
                                          keyData:keyData
                                             salt:salt
                                       iterations:iterations
                                      baseEntries:baseEntries
                                       allowedIds:allowedIds
                                      expectedIds:expectedIds
                                     fingerprints:nil
                                      recordKnown:recordKnown];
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
             pushed:(BOOL *_Nullable)pushed
            message:(NSString *_Nullable *_Nullable)message {
    if (pushed) {
        *pushed = NO;
    }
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
    BOOL ok = [self pushEnvelope:envelope
                        token:token
                       gistId:gistId
                    outGistId:outGistId
                      outETag:outETag
                      message:message];
    if (ok && pushed) {
        *pushed = YES;
    }
    return ok;
}


/// Clock-clamp warning, throttled to once per day: clamping
/// still happens on every sync, but a permanently skewed other
/// device must not pin the status row to "Failed" forever. The
/// throttle is consumed only when the warning is shown or
/// queued as the pending warning (see resolveWarning...), never
/// by a higher-priority warning that hides it.
- (BOOL)clockClampWarningDue:(BOOL)clamped {
    if (!clamped) {
        return NO;
    }
    double last = [[self defaults] doubleForKey:kSyncGistClockWarnedKey];
    double now = [[NSDate date] timeIntervalSince1970];
    // A future stamp (clock moved back after it was written,
    // or tampered) must not suppress the warning until that
    // future moment + 1 day; same rule as duplicate check.
    return !(last > 0 && last <= now &&
             now - last < 24 * 60 * 60);
}

/// Conflict-loss warning, throttled to once per day like the
/// clock warning: the loss itself is logged every time, but a
/// device pair editing the same items daily must not pin the
/// status row to "Failed" forever.
- (BOOL)conflictLossWarningDue:(NSUInteger)losses {
    if (!losses) {
        return NO;
    }
    LCUpdaterLog(@"Cloud Sync conflict: %lu local change(s) overwritten",
                 (unsigned long)losses);
    double last = [[self defaults] doubleForKey:kSyncGistConflictWarnedKey];
    double now = [[NSDate date] timeIntervalSince1970];
    return !(last > 0 && last <= now &&
             now - last < 24 * 60 * 60);
}

- (void)consumeWarningThrottleFor:(NSString *)warning {
    double now = [[NSDate date] timeIntervalSince1970];
    if ([warning isEqualToString:kSyncGistMsgClockClamp]) {
        [self setDefaultsObject:@(now) forKey:kSyncGistClockWarnedKey];
    } else if ([warning isEqualToString:kSyncGistMsgConflictLoss]) {
        [self setDefaultsObject:@(now) forKey:kSyncGistConflictWarnedKey];
    }
}

/// Pick the one warning a completion can carry, without losing
/// the rest. Priority: memory-only key, duplicate Gists, then
/// converge / conflict-loss / clock-clamp / apply-mismatch, then
/// a warning queued by an earlier sync. A candidate hidden by a
/// higher-priority warning is stored as the pending warning and
/// shown by the next successful operation instead of being
/// dropped (a conflict loss, once meta moves on, never recurs
/// to warn about). Throttles are consumed for a candidate only
/// when it is shown or queued. A duplicate-Gist warning hidden
/// by the memory-only warning stays latched for the next round.
/// Rotated-to Gist ids whose old copies still need deleting.
/// See kSyncGistPendingCleanupKey. The legacy single-NSString
/// value migrates to a one-element set on read and is rewritten
/// as an array on the next mutation.
- (NSArray<NSString *> *)pendingCleanupGistIds {
    NSArray<NSString *> *ids =
        LCUpdaterSyncPendingCleanupIdsFromStoredValue(
            [[self defaults] objectForKey:kSyncGistPendingCleanupKey]);
    NSMutableArray<NSString *> *valid = [NSMutableArray array];
    for (NSString *gistId in ids) {
        if (LCIsValidGistId(gistId)) {
            [valid addObject:gistId];
        }
    }
    return [valid copy];
}

- (void)storePendingCleanupGistIds:(NSArray<NSString *> *)gistIds {
    [self setDefaultsObject:gistIds.count ? gistIds : nil
                     forKey:kSyncGistPendingCleanupKey];
}

- (NSArray<NSString *> *)pendingCleanupPurgeGistIds {
    NSArray<NSString *> *ids =
        LCUpdaterSyncPendingCleanupIdsFromStoredValue(
            [[self defaults]
                objectForKey:kSyncGistPendingCleanupPurgeIdsKey]);
    NSMutableArray<NSString *> *valid = [NSMutableArray array];
    for (NSString *gistId in ids) {
        if (LCIsValidGistId(gistId)) {
            [valid addObject:gistId];
        }
    }
    return [valid copy];
}

/// The pinned warning for the recorded cleanup markers, or
/// nil when none is recorded. A purge marker names the
/// removed translation keys; a password-rotation marker
/// names the old password. Reporting either for the other
/// would send the user chasing the wrong remedy.
- (NSString *_Nullable)pendingCleanupWarningMessage {
    NSArray<NSString *> *pendingIds = [self pendingCleanupGistIds];
    if (!LCUpdaterSyncPendingCleanupShouldWarnIds(pendingIds)) {
        return nil;
    }
    NSSet<NSString *> *purgeIds =
        [NSSet setWithArray:[self pendingCleanupPurgeGistIds]];
    for (NSString *gistId in pendingIds) {
        if ([purgeIds containsObject:gistId]) {
            return kSyncGistMsgPurgeOldCopyRemains;
        }
    }
    return kSyncGistMsgOldCopyRemains;
}

/// Per-marker cleanup proof state (see
/// kSyncGistPendingCleanupInfoKey). Legacy markers have no
/// info: expected/deletable are empty and a purge marker is
/// not proven still-purged, so the next purge rotates.
- (NSDictionary *)pendingCleanupInfo {
    return LCSyncSafeDictionary(
               [[self defaults]
                   dictionaryForKey:kSyncGistPendingCleanupInfoKey])
               ?: @{};
}

- (void)storePendingCleanupInfo:(NSDictionary *)info {
    [self setDefaultsObject:info.count ? info : nil
                     forKey:kSyncGistPendingCleanupInfoKey];
}

- (NSDictionary *_Nullable)pendingCleanupInfoForMarker:(NSString *)markerId {
    return LCSyncSafeDictionary([self pendingCleanupInfo][markerId]);
}

- (NSSet<NSString *> *)pendingCleanupIdsForMarker:(NSString *)markerId
                                              key:(NSString *)key {
    NSDictionary *info = [self pendingCleanupInfoForMarker:markerId];
    NSArray<NSString *> *ids =
        LCUpdaterSyncPendingCleanupIdsFromStoredValue(info[key]);
    NSMutableSet<NSString *> *valid = [NSMutableSet set];
    for (NSString *gistId in ids) {
        if (LCIsValidGistId(gistId)) {
            [valid addObject:gistId];
        }
    }
    return [valid copy];
}

/// Record a rotation owing cleanup. Appends: a stranded marker
/// from an earlier rotation/account must survive this one.
/// `purge` marks the cleanup as a translation purge so its
/// warning stays accurate while it is stranded; `purgeAt`
/// binds the marker to that purge generation, and
/// expected/deletable record which old copies must be
/// proven gone and which were already merged into the keep
/// copy (a retry may delete those without decrypting them
/// under a since-changed password).
- (void)addPendingCleanupGistId:(NSString *)gistId
                          purge:(BOOL)purge
                        purgeAt:(long long)purgeAt
                    expectedIds:(NSSet<NSString *> *)expectedIds
                   deletableIds:(NSSet<NSString *> *)deletableIds {
    if (!LCIsValidGistId(gistId)) {
        return;
    }
    [self storePendingCleanupGistIds:
              LCUpdaterSyncPendingCleanupIdsByAddingId(
                  [self pendingCleanupGistIds], gistId)];
    if (purge) {
        [self setDefaultsObject:
                  LCUpdaterSyncPendingCleanupIdsByAddingId(
                      [self pendingCleanupPurgeGistIds], gistId)
                         forKey:kSyncGistPendingCleanupPurgeIdsKey];
    }
    NSMutableDictionary *info =
        [[self pendingCleanupInfo] mutableCopy];
    NSMutableDictionary *record =
        [LCSyncSafeDictionary(info[gistId]) mutableCopy]
            ?: [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *expected =
        [[self pendingCleanupIdsForMarker:gistId
                                      key:@"expected"] mutableCopy];
    [expected unionSet:expectedIds ?: [NSSet set]];
    [expected removeObject:gistId];
    NSMutableSet<NSString *> *deletable =
        [[self pendingCleanupIdsForMarker:gistId
                                      key:@"deletable"] mutableCopy];
    [deletable unionSet:deletableIds ?: [NSSet set]];
    [deletable removeObject:gistId];
    record[@"expected"] = [expected allObjects];
    record[@"deletable"] = [deletable allObjects];
    if (purge) {
        record[@"purgeAt"] = @(purgeAt);
        record[@"purgeValid"] = @YES;
    }
    info[gistId] = [record copy];
    [self storePendingCleanupInfo:[info copy]];
    NSMutableArray<NSString *> *known = [NSMutableArray array];
    [known addObject:gistId];
    [known addObjectsFromArray:[expected allObjects]];
    [self recordKnownSyncGistIds:known];
}

- (void)addPendingCleanupGistId:(NSString *)gistId purge:(BOOL)purge {
    [self addPendingCleanupGistId:gistId
                            purge:purge
                          purgeAt:0
                      expectedIds:nil
                     deletableIds:nil];
}

- (void)addPendingCleanupGistId:(NSString *)gistId {
    [self addPendingCleanupGistId:gistId purge:NO];
}

/// Invalidate every purge marker's still-purged proof
/// (translation re-opened: keys will be re-uploaded into
/// the marker copy). Markers, expected/deletable state and
/// warnings stay; only the next purge's tombstone-only
/// shortcut is revoked, so it rotates again.
- (void)invalidatePurgeMarkers {
    NSMutableDictionary *info =
        [[self pendingCleanupInfo] mutableCopy];
    BOOL changed = NO;
    for (NSString *markerId in info.allKeys) {
        NSMutableDictionary *record =
            [LCSyncSafeDictionary(info[markerId]) mutableCopy];
        if (record && [record[@"purgeValid"] boolValue]) {
            record[@"purgeValid"] = @NO;
            info[markerId] = [record copy];
            changed = YES;
        }
    }
    if (changed) {
        [self storePendingCleanupInfo:[info copy]];
    }
}

- (void)invalidatePurgeMarkerForGistId:(NSString *)gistId {
    if (!gistId.length) {
        return;
    }
    NSMutableDictionary *info =
        [[self pendingCleanupInfo] mutableCopy];
    NSMutableDictionary *record =
        [LCSyncSafeDictionary(info[gistId]) mutableCopy];
    if (record && [record[@"purgeValid"] boolValue]) {
        record[@"purgeValid"] = @NO;
        info[gistId] = [record copy];
        [self storePendingCleanupInfo:[info copy]];
    }
}

/// YES only while the marker copy is still proven purged
/// for a purge at/after its generation: valid marker, and
/// no live translation entry stamped after the marker's
/// purge (a re-upload from any device puts keys back into
/// its revision history).
- (BOOL)purgeCopyStillPurgedForGistId:(NSString *)gistId
                         liveStamp:(long long)liveStamp {
    NSDictionary *info = [self pendingCleanupInfoForMarker:gistId];
    return LCUpdaterGistSyncPurgeCopyStillPurged(
        [info[@"purgeValid"] boolValue],
        [info[@"purgeAt"] longLongValue], liveStamp);
}

/// Drop exactly the ids whose cleanup is proven; stranded ids
/// stay recorded and keep warning. Proven old-copy ids also
/// leave every marker's expected/deletable state.
- (void)removePendingCleanupGistIds:(NSSet<NSString *> *)provenIds {
    if (!provenIds.count) {
        return;
    }
    [self storePendingCleanupGistIds:
              LCUpdaterSyncPendingCleanupIdsByRemovingIds(
                  [self pendingCleanupGistIds], provenIds)];
    NSArray<NSString *> *purgeIds =
        LCUpdaterSyncPendingCleanupIdsByRemovingIds(
            [self pendingCleanupPurgeGistIds], provenIds);
    [self setDefaultsObject:purgeIds.count ? purgeIds : nil
                     forKey:kSyncGistPendingCleanupPurgeIdsKey];
    NSMutableDictionary *info =
        [[self pendingCleanupInfo] mutableCopy];
    for (NSString *markerId in info.allKeys) {
        if ([provenIds containsObject:markerId]) {
            [info removeObjectForKey:markerId];
            continue;
        }
        NSMutableDictionary *record =
            [LCSyncSafeDictionary(info[markerId]) mutableCopy];
        if (!record) {
            continue;
        }
        for (NSString *key in @[ @"expected", @"deletable" ]) {
            NSArray<NSString *> *remaining =
                LCUpdaterSyncPendingCleanupIdsByRemovingIds(
                    LCUpdaterSyncPendingCleanupIdsFromStoredValue(
                        record[key]),
                    provenIds);
            record[key] = remaining;
        }
        info[markerId] = [record copy];
    }
    [self storePendingCleanupInfo:[info copy]];
    [self removeKnownSyncGistIds:provenIds];
}

/// Retry deleting pre-rotation copies when a pending cleanup
/// is recorded for the current copy. Callers run this only
/// after a sync round has verified the current copy and
/// merged duplicates into it (perform/enable/confirm
/// pre-merge; recorded deletable ids from the rotation may
/// be deleted without re-decrypting them): after a readback
/// verify failure the old copy is the only verified one and
/// must not be deleted on unverified evidence. Returns nil
/// when no cleanup is owed for the current copy or it
/// completed (that id leaves the marker set; stranded ids
/// from other rotations/accounts remain and resolveWarning
/// re-derives the warning for them), else the warning.
/// Serial queue only.
- (NSString *_Nullable)retryPendingCleanupWithToken:(NSString *)token
                                      verifyFailed:(BOOL)verifyFailed {
    return [self retryPendingCleanupWithToken:token
                                 verifyFailed:verifyFailed
                                currentGistId:self.gistId];
}

/// As above, against the copy the caller just verified and is
/// about to persist (enable/confirm adopt a copy before the
/// stored id moves): if that copy is the marker copy, the
/// stranded cleanup becomes actionable right away instead of
/// waiting for the next sync round.
- (NSString *_Nullable)retryPendingCleanupWithToken:(NSString *)token
                                      verifyFailed:(BOOL)verifyFailed
                                     currentGistId:
                                         (NSString *_Nullable)currentGistId {
    NSArray<NSString *> *pendingIds = [self pendingCleanupGistIds];
    // Pure decision (host-tested): the current copy must be in
    // the marker set, and a verify-failed round never deletes
    // the old one.
    if (!LCUpdaterSyncPendingCleanupShouldRetryIds(
            pendingIds, currentGistId, verifyFailed)) {
        return nil;
    }
    // Capture before deletion mutates the marker set.
    NSString *warningMessage =
        [self pendingCleanupWarningMessage] ?:
        kSyncGistMsgOldCopyRemains;
    NSMutableSet<NSString *> *expected =
        [[self pendingCleanupIdsForMarker:currentGistId
                                      key:@"expected"] mutableCopy];
    [expected unionSet:_duplicateExpectedIds ?: [NSSet set]];
    NSMutableSet<NSString *> *allowed =
        [[self pendingCleanupIdsForMarker:currentGistId
                                      key:@"deletable"] mutableCopy];
    [allowed unionSet:_duplicateAllowedIds ?: [NSSet set]];
    NSSet<NSString *> *deletedIds = nil;
    NSString *warning =
        [self deleteDuplicateGistsExcept:currentGistId
                                   token:token
                          warningMessage:warningMessage
                             expectedIds:expected
                              allowedIds:allowed
                              deletedIds:&deletedIds];
    // Copies actually deleted are proven gone even when the
    // cleanup as a whole is incomplete; the current copy's id
    // leaves the set only when its duplicate deletion
    // completed. Stranded ids in another account are in
    // neither set and stay recorded.
    NSMutableSet<NSString *> *provenIds = deletedIds
        ? [NSMutableSet setWithSet:deletedIds]
        : [NSMutableSet set];
    if (!warning) {
        [provenIds addObject:currentGistId];
    }
    [self removePendingCleanupGistIds:provenIds];
    if (!warning) {
        return nil;
    }
    // The old-copy warning carries the duplicate state; do not
    // let resolveWarning substitute the generic duplicate
    // message for it.
    _duplicateGistsFound = NO;
    _publicGistsFound = NO;
    _duplicateKeptCurrentFound = NO;
    return warning;
}

/// Delete duplicate copies an enable/confirm merge just
/// folded into the keep copy (independently created copies
/// included, merged under the typed password). Only allowed
/// (merged) ids are deleted; an unmerged duplicate stays
/// and warns. A verify-failed converge deletes nothing: the
/// merged entries are not proven to be in the keep copy.
/// Serial queue only.
- (NSString *_Nullable)deleteMergedDuplicatesExcept:
                          (NSString *_Nullable)keepGistId
token:(NSString *)token
                                       expectedIds:
                                           (NSSet<NSString *> *_Nullable)
                                               expectedIds
                                        allowedIds:
                                            (NSSet<NSString *> *_Nullable)
                                                allowedIds
                                      verifyFailed:(BOOL)verifyFailed {
    if (verifyFailed || !expectedIds.count || !keepGistId.length) {
        return nil;
    }
    NSSet<NSString *> *deletedIds = nil;
    NSString *warning =
        [self deleteDuplicateGistsExcept:keepGistId
token:token
                          warningMessage:kSyncGistMsgDuplicateUnmerged
                             expectedIds:expectedIds
                              allowedIds:allowedIds
                              deletedIds:&deletedIds];
    if (deletedIds.count) {
        [self removePendingCleanupGistIds:deletedIds];
    }
    if (warning) {
        _duplicateGistsFound = NO;
        _publicGistsFound = NO;
        _duplicateKeptCurrentFound = NO;
    }
    return warning;
}

/// Throttled duplicate-copy discovery for rounds that use a
/// stored Gist id and therefore never list the account:
/// duplicates (or a public copy) created by another device
/// otherwise stay undiscovered forever, diverging silently
/// or keeping removed keys reachable. Discovery only warns;
/// the stored copy keeps being used (adopting a different
/// copy silently is the account-switch hazard), and the
/// warning says so. Serial queue only.
- (void)checkForDuplicateGistsWithToken:(NSString *)token {
    double now = [[NSDate date] timeIntervalSince1970];
    double last = [[self defaults]
        doubleForKey:kSyncGistDuplicateCheckKey];
    if (!LCUpdaterGistSyncDuplicateCheckDue(
            last, now, kSyncGistDuplicateCheckInterval)) {
        return;
    }
    NSArray<NSDictionary *> *candidates = nil;
    BOOL truncated = NO;
    NSString *failure = nil;
    if (![self listSyncGistCandidatesWithToken:token
                                    candidates:&candidates
                                     truncated:&truncated
                                   recordKnown:self.gistId.length > 0
                                       message:&failure]) {
        LCUpdaterLog(@"Cloud Sync duplicate check could not list "
                     @"Gists: %@",
                     failure ?: kSyncGistMsgGeneric);
        return; // Retry next round; do not stamp the throttle.
    }
    [self setDefaultsObject:@(now)
                     forKey:kSyncGistDuplicateCheckKey];
    NSUInteger privateCount = 0;
    BOOL publicFound = NO;
    for (NSDictionary *candidate in candidates) {
        if ([candidate[@"public"] boolValue]) {
            publicFound = YES;
        } else {
            privateCount++;
        }
    }
    // A truncated listing alone proves nothing about
    // duplicates (the account may simply hold many Gists):
    // flagging it warned users with one copy to delete
    // duplicates that do not exist. The throttle stamp
    // above still stands, so the listing is not repeated
    // every round just to re-learn it was truncated.
    if (privateCount > 1 || publicFound) {
        _duplicateGistsFound = YES;
        _publicGistsFound = publicFound;
        _duplicateKeptCurrentFound = self.gistId.length > 0;
        LCUpdaterLog(@"Cloud Sync duplicate check found %lu private "
                     @"and %@ public sync Gists%@; keeping the "
                     @"stored copy",
                     (unsigned long)privateCount,
                     publicFound ? @"a" : @"no",
                     truncated ? @" (list truncated)" : @"");
    }
}

- (NSString *_Nullable)resolveWarningWithConvergeWarning:
                            (NSString *_Nullable)convergeWarning
                                           conflictLosses:
                                               (NSUInteger)conflictLosses
                                             clockClamped:(BOOL)clockClamped
                                                 mismatch:(BOOL)mismatch {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (convergeWarning) {
        [candidates addObject:convergeWarning];
    }
    // A pending rotation cleanup re-derives its warning on
    // every round until the old copies are actually deleted,
    // so a later clean sync cannot wash it away.
    NSArray<NSString *> *pendingCleanupIds =
        [self pendingCleanupGistIds];
    // Any recorded marker pins the warning, actionable or
    // stranded (account switch / crash window / orphan): the
    // old copy is still out there either way, and a clean
    // round in another account must not wash the warning away.
    NSString *cleanupWarning = [self pendingCleanupWarningMessage];
    if (cleanupWarning &&
        ![candidates containsObject:cleanupWarning]) {
        [candidates addObject:cleanupWarning];
    }
    (void)pendingCleanupIds;
    if ([self conflictLossWarningDue:conflictLosses]) {
        [candidates addObject:kSyncGistMsgConflictLoss];
    }
    if ([self clockClampWarningDue:clockClamped]) {
        [candidates addObject:kSyncGistMsgClockClamp];
    }
    if (mismatch) {
        [candidates addObject:kSyncGistMsgApplyWarning];
    }
    NSString *pending =
        [[self defaults] stringForKey:kSyncGistPendingWarningKey];
    if (![@[ kSyncGistMsgConflictLoss, kSyncGistMsgClockClamp ]
            containsObject:pending ?: @""]) {
        pending = nil;
    }
    NSString *shown = nil;
    NSString *keyWarning = [self keyMemoryOnlyWarning];
    if (keyWarning) {
        shown = keyWarning;
    } else if (_duplicateGistsFound) {
        _duplicateGistsFound = NO;
        shown = _duplicateKeptCurrentFound
                    ? kSyncGistMsgDuplicateGistsKeptCurrent
                    : (_publicGistsFound
                           ? kSyncGistMsgPublicDuplicateGists
                           : kSyncGistMsgDuplicateGists);
        _publicGistsFound = NO;
        _duplicateKeptCurrentFound = NO;
    } else if (candidates.count) {
        shown = candidates.firstObject;
        [candidates removeObjectAtIndex:0];
    } else if (pending.length) {
        shown = pending;
        pending = nil;
    }
    // Queue a hidden conflict/clock candidate: those events do
    // not recur once meta/throttle move on. Converge and
    // apply-mismatch warnings describe current state and are
    // re-derived by the next sync, so queuing them would show a
    // stale message after they resolve. An older pending warning
    // displaced here was superseded by a newer event.
    NSString *queued = pending;
    for (NSString *candidate in candidates) {
        if ([candidate isEqualToString:kSyncGistMsgConflictLoss] ||
            [candidate isEqualToString:kSyncGistMsgClockClamp]) {
            queued = candidate;
            break;
        }
    }
    if (queued && ![queued isEqualToString:shown]) {
        [self consumeWarningThrottleFor:queued];
        [self setDefaultsObject:queued forKey:kSyncGistPendingWarningKey];
    } else {
        [self setDefaultsObject:nil forKey:kSyncGistPendingWarningKey];
    }
    if (shown) {
        [self consumeWarningThrottleFor:shown];
    }
    return shown;
}

- (void)clearStoredETag {
    [self setDefaultsObject:nil forKey:kSyncGistETagKey];
}

/// Decide what dropped entries mean for one merge. Returns a
/// failure message when the round must stop, or nil to proceed
/// (setting *quarantineWarning when local entries were left
/// out). Rules:
///  * Remote dropped: fail closed. Pushing the merge would
///    delete entries this build cannot represent from the cloud.
///  * Over the entry cap: fail closed for the same reason.
///  * Local dropped only: quarantine them (the merge already
///    excludes them; apply preserves unknown local items) and
///    proceed with a warning naming kind/id — unless the same
///    kind/id exists in the remote copy or as a live meta
///    record, where proceeding would let apply overwrite the
///    local entry or meta certify the remote one over it. That
///    overlap fails closed with a local message, not a
///    misleading "cloud copy invalid".
/// `parsed` is the remote parse result (may be nil); `merged`
/// is the local+remote merge; `remoteEntries` the parsed remote
/// entries for the overlap check (may be nil).
- (NSString *_Nullable)droppedFailureForParsed:
                           (LCUpdaterSyncMergeResult *_Nullable)parsed
                                        merged:
                                            (LCUpdaterSyncMergeResult *)merged
                                 remoteEntries:
                                     (NSArray<NSDictionary *> *_Nullable)
                                         remoteEntries
                             quarantineWarning:
                                 (NSString *_Nullable *_Nullable)warning {
    if (warning) {
        *warning = nil;
    }
    NSUInteger remoteDropped = parsed.droppedRemoteEntryCount +
                               merged.droppedRemoteEntryCount;
    NSUInteger localDropped = merged.droppedLocalEntryCount;
    // Overlap inputs are only consulted for dropped local
    // entries; skip building them on the clean/remote paths.
    NSMutableSet<NSString *> *remoteKeys = nil;
    NSMutableSet<NSString *> *metaLiveKeys = nil;
    if (localDropped) {
        remoteKeys = [NSMutableSet set];
        for (NSDictionary *entry in remoteEntries ?: @[]) {
            [remoteKeys addObject:LCEntryKey(entry[@"kind"], entry[@"id"])];
        }
        metaLiveKeys = [NSMutableSet set];
        NSDictionary *meta = [self loadMeta];
        for (NSString *key in meta) {
            if (![meta[key][@"del"] boolValue]) {
                [metaLiveKeys addObject:key];
            }
        }
    }
    // The decision itself is a pure function
    // (LCUpdaterSyncDroppedDecisionForCounts) so the
    // fail-closed rules are host-tested; this method only maps
    // it to logs and user-facing messages.
    LCUpdaterSyncDroppedDecision decision =
        LCUpdaterSyncDroppedDecisionForCounts(
            remoteDropped,
            parsed.droppedOverCapEntryCount +
                merged.droppedOverCapEntryCount,
            localDropped, merged.droppedLocalUnreadableCount,
            merged.droppedLocalKeys, remoteKeys, metaLiveKeys);
    if (decision == LCUpdaterSyncDroppedFailRemote) {
        NSString *descriptor =
            parsed.droppedRemoteDescriptors.firstObject ?:
            merged.droppedRemoteDescriptors.firstObject ?: @"unknown";
        LCUpdaterLog(@"Cloud Sync refusing to push: %lu remote "
                     @"entr%@ dropped by sanitization (%@)",
                     (unsigned long)remoteDropped,
                     remoteDropped == 1 ? @"y" : @"ies", descriptor);
        return [NSString stringWithFormat:@"%@\n%@",
                                          kSyncGistMsgRemoteDroppedFormat,
                                          descriptor];
    }
    if (decision == LCUpdaterSyncDroppedFailOverCap) {
        LCUpdaterLog(@"Cloud Sync refusing to push: merged entries "
                     @"over the %lu entry cap",
                     (unsigned long)LCUpdaterSyncMaxEntries);
        return kSyncGistMsgTooManyEntries;
    }
    if (decision == LCUpdaterSyncDroppedProceed) {
        return nil;
    }
    NSString *descriptor =
        merged.droppedLocalDescriptors.firstObject ?: @"unknown";
    if (decision == LCUpdaterSyncDroppedFailLocalOverlap) {
        LCUpdaterLog(@"Cloud Sync refusing to push: %lu local "
                     @"entr%@ dropped by sanitization with cloud "
                     @"overlap (%@)",
                     (unsigned long)localDropped,
                     localDropped == 1 ? @"y" : @"ies", descriptor);
        return [NSString
            stringWithFormat:@"%@\n%@",
                             kSyncGistMsgLocalDroppedOverlapFormat,
                             descriptor];
    }
    LCUpdaterLog(@"Cloud Sync quarantining %lu local entr%@ "
                 @"dropped by sanitization (%@)",
                 (unsigned long)localDropped,
                 localDropped == 1 ? @"y" : @"ies", descriptor);
    // Persist quarantine hashes so collect stops treating
    // these as fresh genuine edits every round.
    {
        NSMutableSet *incomplete = [NSMutableSet set];
        NSDictionary *values = [self
            collectRawValuesWithIncompleteKinds:incomplete
                         includeExcludedLayers:YES];
        NSDictionary *stored = LCSyncSafeDictionary(
            [[self defaults] dictionaryForKey:kSyncGistQuarantineKey]);
        NSMutableDictionary *quarantine = [NSMutableDictionary dictionary];
        // Prune: an entry deleted locally, or edited to a new
        // value, must not stay quarantined — re-adding the same
        // value later would defer silently with no warning.
        // Entries of an unreadable layer keep their record:
        // absence here proves nothing about them.
        for (NSString *key in stored) {
            NSString *kind = [key componentsSeparatedByString:@"\n"]
                .firstObject;
            NSDictionary *raw = values[key];
            NSString *storedHash = LCSyncSafeString(stored[key]);
            if (storedHash &&
                ([incomplete containsObject:kind] ||
                 (raw && [storedHash isEqualToString:
                             LCValueHash(raw[@"value"]) ?: @""]))) {
                quarantine[key] = storedHash;
            }
        }
        for (NSString *key in merged.droppedLocalKeys ?: @[]) {
            // Hash the original dropped value captured at
            // merge time, never a recollect: the entry may
            // have been edited during the round-trip, and
            // quarantining the recollected value would defer
            // that edit (valid or not) silently at epoch 1.
            // The canonical JSON is {"v": value}, exactly
            // what LCValueHash hashes, so the stored hash
            // matches collect's hash of the unchanged entry.
            // No captured original (non-JSON / oversized):
            // leave it unquarantined so it warns again
            // instead of deferring an unproven value.
            NSString *canonical =
                merged.droppedLocalValueCanonicalJSONs[key];
            NSString *hash =
                canonical.length ? LCSHA256Hex(canonical) : nil;
            if (hash.length) {
                quarantine[key] = hash;
            }
        }
        [self setDefaultsObject:quarantine.count ? quarantine : nil
                         forKey:kSyncGistQuarantineKey];
    }
    if (warning) {
        *warning = [NSString
            stringWithFormat:@"%@\n%@",
                             kSyncGistMsgLocalQuarantinedFormat,
                             descriptor];
    }
    return nil;
}

/// Clear a pending translation purge only when the pushed
/// entries prove it landed: the translation entry is absent or
/// a tombstone, or a live entry stamped after the toggle (the
/// keys were re-added after the purge was requested, which the
/// fixed toggle-time stamp deliberately does not delete). A
/// live entry stamped at/before the toggle means this round
/// collected before the toggle and pushed the keys back; the
/// purge stays pending for the queued follow-up round instead
/// of being cleared by an unconditional success path.
- (void)clearTranslationPurgeIfLandedInEntries:
    (NSArray<NSDictionary *> *)entries {
    id stored = [[self defaults]
        objectForKey:kSyncGistTranslationPurgeKey];
    if (!stored) {
        // No pending purge: a landed purge's anti-rollback
        // stamp clears once a live entry stamped after it
        // has landed (keys legitimately re-added).
        id purgedAtStored = [[self defaults]
            objectForKey:kSyncGistTranslationPurgedAtKey];
        long long purgedAt =
            [purgedAtStored isKindOfClass:[NSNumber class]]
                ? [purgedAtStored longLongValue]
                : 0;
        if (purgedAt > 1) {
            for (NSDictionary *entry in entries) {
                if ([entry[@"kind"]
                        isEqualToString:LCUpdaterSyncKindTranslation] &&
                    ![entry[@"deleted"] boolValue] &&
                    [entry[@"updatedAt"] longLongValue] > purgedAt) {
                    [self setDefaultsObject:nil
                                     forKey:
                                         kSyncGistTranslationPurgedAtKey];
                    break;
                }
            }
        }
        return;
    }
    // Compare against the capped stamp collect actually
    // emits: with a far-future stored stamp, a live entry
    // re-added after the capped tombstone still stamped
    // at/before the raw toggle value, so the purge never
    // read as landed and re-emitted every round.
    long long purgeAt = LCUpdaterSyncPurgeStamp(
        [stored isKindOfClass:[NSNumber class]]
            ? [stored longLongValue]
            : 0,
        (long long)[[NSDate date] timeIntervalSince1970]);
    for (NSDictionary *entry in entries) {
        if (![entry[@"kind"]
                isEqualToString:LCUpdaterSyncKindTranslation]) {
            continue;
        }
        // Same-second tie: the recorded purge tombstone wins
        // the merge tie, so a live entry stamped purgeAt in
        // the pushed merge collected before the toggle. It
        // keeps the purge pending while excluded, but once
        // the layer is re-included that live entry is the
        // re-inclusion and clears the purge instead of
        // leaving it pending forever (pure decision in
        // LCUpdaterSyncPurgeLanded, host-tested).
        if (!LCUpdaterSyncPurgeLanded(
                [[self currentIncludedKinds]
                    containsObject:LCUpdaterSyncKindTranslation],
                YES, [entry[@"deleted"] boolValue],
                [entry[@"updatedAt"] longLongValue], purgeAt)) {
            return; // purge has not landed yet
        }
        break;
    }
    [self setDefaultsObject:nil
                     forKey:kSyncGistTranslationPurgeKey];
    // Remember the landed purge stamp for anti-rollback
    // (collect keeps emitting its tombstone), unless a live
    // entry stamped after it already superseded the purge.
    BOOL superseded = NO;
    for (NSDictionary *entry in entries) {
        if ([entry[@"kind"]
                isEqualToString:LCUpdaterSyncKindTranslation] &&
            ![entry[@"deleted"] boolValue] &&
            [entry[@"updatedAt"] longLongValue] > purgeAt) {
            superseded = YES;
            break;
        }
    }
    [self setDefaultsObject:superseded || purgeAt <= 1 ? nil : @(purgeAt)
                     forKey:kSyncGistTranslationPurgedAtKey];
}

/// Entries with the translation layer purged: any live
/// translation entry stamped at/before the toggle is replaced
/// by the purge tombstone (an existing newer tombstone is
/// kept, an absent entry gains the tombstone so other devices
/// defer their local keys instead of re-uploading them). A
/// live entry stamped after the toggle is never touched here;
/// the caller treats that as the purge being superseded.
- (NSArray<NSDictionary *> *)entriesByApplyingTranslationPurge:
                                  (NSArray<NSDictionary *> *)entries
                                                       purgeAt:
                                                           (long long)purgeAt {
    NSMutableArray<NSDictionary *> *result =
        [NSMutableArray arrayWithCapacity:entries.count + 1];
    BOOL placed = NO;
    for (NSDictionary *entry in entries) {
        if (![entry[@"kind"]
                isEqualToString:LCUpdaterSyncKindTranslation]) {
            [result addObject:entry];
            continue;
        }
        if ([entry[@"deleted"] boolValue] &&
            [entry[@"updatedAt"] longLongValue] >= purgeAt) {
            [result addObject:entry];
        } else if (!placed) {
            [result addObject:@{
                @"kind" : LCUpdaterSyncKindTranslation,
                @"id" : @"translation",
                @"updatedAt" : @(purgeAt),
                @"deviceId" : [self deviceId],
                @"deleted" : @YES,
            }];
        }
        placed = YES;
    }
    if (!placed) {
        [result addObject:@{
            @"kind" : LCUpdaterSyncKindTranslation,
            @"id" : @"translation",
            @"updatedAt" : @(purgeAt),
            @"deviceId" : [self deviceId],
            @"deleted" : @YES,
        }];
    }
    return result;
}

/// Push `merged`, apply it, and if the user edited during the
/// round-trip (final != pushed), re-fetch, re-merge and push
/// again, up to three rounds. This is the single exit path for
/// every operation that pushes, so meta/ETag are never persisted
/// certifying entries that never reached the cloud: if the
/// rounds run out, *outETag is nil (persisting clears the stored
/// ETag, so the next sync cannot 304 past the unpushed edit), a
/// follow-up sync is scheduled, and *warning says so.
/// `remoteEntries`/`gistId`/`etag` describe the copy `merged`
/// was merged against (nil remoteEntries + force for creation).
/// A failure after apply has saved meta likewise clears the
/// stored ETag directly: meta then matches the local edit, so
/// collect no longer reports dirty, and a surviving ETag for the
/// unchanged remote copy would let the next sync 304 past an
/// edit that never reached the cloud. A pending translation
/// purge is also enforced here, the single push exit: the
/// merged snapshot may predate the toggle-off, so pre-toggle
/// live translation entries are tombstoned before pushing,
/// and an existing Gist is rotated (new private Gist, old
/// plus duplicates deleted after verification) instead of
/// PATCHed, whose revision history would keep the removed
/// API keys decryptable. Turning sync off mid-round likewise
/// aborts before the next push (disable generation).
- (BOOL)pushApplyConverge:(NSArray<NSDictionary *> *)merged
            remoteEntries:(NSArray<NSDictionary *> *_Nullable)remoteEntries
                    force:(BOOL)force
                     token:token
                   gistId:(NSString *_Nullable)gistId
                     etag:(NSString *_Nullable)etag
                  keyData:(NSData *)keyData
                     salt:(NSData *)salt
               iterations:(NSUInteger)iterations
              deferUnseen:(BOOL)deferUnseen
             deferChanged:(BOOL)deferChanged
          baselineEntries:(NSArray<NSDictionary *> *_Nullable)baselineEntries
   baselineUnreadableKeys:(NSSet<NSString *> *_Nullable)baselineUnreadableKeys
  baselineUnreadableKinds:(NSSet<NSString *> *_Nullable)baselineUnreadableKinds
          incompleteKinds:(NSMutableSet<NSString *> *)incomplete
               outGistId:(NSString *_Nullable *_Nullable)outGistId
                 outETag:(NSString *_Nullable *_Nullable)outETag
                 mismatch:(BOOL *_Nullable)mismatch
             clockClamped:(BOOL *_Nullable)clockClamped
              genuineKeys:(NSSet<NSString *> *_Nullable)genuineKeys
           conflictLosses:(NSUInteger *_Nullable)conflictLosses
                  warning:(NSString *_Nullable *_Nullable)warning
                  message:(NSString *_Nullable *_Nullable)message {
    NSArray<NSDictionary *> *currentMerged = merged;
    NSArray<NSDictionary *> *currentRemote = remoteEntries;
    // The initial collect that fed `merged`, plus the kinds
    // unreadable at that collect: prepareFinal compares the
    // fresh collect against this baseline to tell an edit
    // made during the round-trip from a pre-existing local
    // value that already lost the initial merge.
    NSArray<NSDictionary *> *currentBaseline = baselineEntries;
    NSSet<NSString *> *baselineIncomplete =
        [incomplete copy] ?: [NSSet set];
    NSSet<NSString *> *currentBaselineUnreadableKeys =
        baselineUnreadableKeys;
    NSSet<NSString *> *currentBaselineUnreadableKinds =
        baselineUnreadableKinds;
    NSString *currentGistId = gistId;
    NSString *currentETag = etag;
    BOOL currentForce = force;
    BOOL mismatched = NO;
    BOOL appliedOnce = NO;
    NSString *quarantineWarning = nil;
    NSString *purgeCleanupWarning = nil;
    BOOL purgeRotationStarted = NO;
    BOOL purgeMarkerRecorded = NO;
    BOOL purgeCleanupAttempted = NO;
    NSString *purgeNewGistId = nil;
    NSString *purgeOldGistId = nil;
    long long purgeAtRecorded = 0;
    BOOL purgeDuplicatesMerged = NO;
    NSMutableSet<NSString *> *purgeAllowedIds = [NSMutableSet set];
    NSMutableSet<NSString *> *purgeExpectedIds = [NSMutableSet set];
    for (NSUInteger round = 0; round < 3; round++) {
        if (LCUpdaterGistSyncOperationSuperseded(
                _activeGeneration,
                [self currentDisableGeneration])) {
            // The user turned sync off while this round was
            // in flight; do not push (or push again) after
            // the switch went off. The queued disable owns
            // the state; meta/ETag are not certified here.
            if (appliedOnce) {
                [self clearStoredETag];
            }
            if (outGistId && currentGistId.length) {
                *outGistId = currentGistId;
            }
            if (message) {
                *message = kSyncGistMsgNotEnabled;
            }
            return NO;
        }
        // A live translation entry about to be pushed into a
        // purge-rotation copy puts keys back into its
        // revision history: revoke that copy's still-purged
        // proof before the push, so a later purge rotates
        // again instead of tombstone-PATCHing it. (A
        // pre-toggle live entry while still excluded is
        // tombstoned by the purge enforcement below and
        // never lands, so it does not invalidate.)
        if (currentGistId.length) {
            for (NSDictionary *entry in currentMerged) {
                if ([entry[@"kind"] isEqualToString:
                        LCUpdaterSyncKindTranslation] &&
                    ![entry[@"deleted"] boolValue] &&
                    ([[self currentIncludedKinds]
                         containsObject:
                             LCUpdaterSyncKindTranslation] ||
                     ![self purgeCopyStillPurgedForGistId:currentGistId
                                                liveStamp:
                                                    [entry[@"updatedAt"]
                                                        longLongValue]])) {
                    [self invalidatePurgeMarkerForGistId:currentGistId];
                    break;
                }
            }
        }
        // Translation purge enforcement (see the method doc):
        // re-checked every round, so a toggle-off landing
        // mid-round also blocks the in-flight push from
        // writing the keys back into the old Gist.
        {
            id purgeStored = [[self defaults]
                objectForKey:kSyncGistTranslationPurgeKey];
            if (purgeStored) {
                long long now =
                    (long long)[[NSDate date] timeIntervalSince1970];
                long long purgeAt = LCUpdaterSyncPurgeStamp(
                    [purgeStored isKindOfClass:[NSNumber class]] &&
                            [purgeStored longLongValue] > 1
                        ? [purgeStored longLongValue]
                        : now,
                    now);
                BOOL hasLive = NO;
                long long liveStamp = 0;
                for (NSDictionary *entry in currentMerged) {
                    if ([entry[@"kind"] isEqualToString:
                            LCUpdaterSyncKindTranslation] &&
                        ![entry[@"deleted"] boolValue]) {
                        hasLive = YES;
                        liveStamp =
                            [entry[@"updatedAt"] longLongValue];
                    }
                }
                BOOL alreadyPurgedCopy =
                    currentGistId.length &&
                    [self purgeCopyStillPurgedForGistId:currentGistId
                                              liveStamp:liveStamp];
                LCUpdaterGistSyncPurgeAction action =
                    LCUpdaterGistSyncPurgeActionFor(
                        YES,
                        [[self currentIncludedKinds] containsObject:
                            LCUpdaterSyncKindTranslation],
                        hasLive, liveStamp, purgeAt,
                        currentGistId.length > 0 &&
                            !purgeRotationStarted,
                        alreadyPurgedCopy);
                if (action ==
                        LCUpdaterGistSyncPurgeTombstoneOnly ||
                    action ==
                        LCUpdaterGistSyncPurgeRotateToNewGist) {
                    currentMerged =
                        [self entriesByApplyingTranslationPurge:
                                  currentMerged
                                                        purgeAt:purgeAt];
                }
                if (action ==
                    LCUpdaterGistSyncPurgeRotateToNewGist) {
                    // Merge duplicates into the purged entries
                    // before any of them is deleted: a loser
                    // copy's unique entries must survive, and
                    // an unmergeable duplicate is left in
                    // place with cleanup incomplete. The purge
                    // tombstone is already applied above, so a
                    // duplicate's pre-toggle keys lose to it
                    // while keys re-added after the toggle win
                    // and supersede the purge.
                    purgeOldGistId = currentGistId;
                    purgeAtRecorded = purgeAt;
                    if (!purgeDuplicatesMerged) {
                        purgeDuplicatesMerged = YES;
                        [purgeExpectedIds addObject:purgeOldGistId];
                        [purgeAllowedIds addObject:purgeOldGistId];
                        currentMerged =
                            [self entriesByMergingDuplicatesExcept:
                                      purgeOldGistId
                                                            token:token
                                                          keyData:keyData
                                                             salt:salt
                                                       iterations:iterations
                                                      baseEntries:
                                                          currentMerged
                                                       allowedIds:
                                                           purgeAllowedIds
                                                      expectedIds:
                                                          purgeExpectedIds
                                                      recordKnown:YES];
                    }
                    BOOL supersededByDuplicate = NO;
                    for (NSDictionary *entry in currentMerged) {
                        if ([entry[@"kind"] isEqualToString:
                                LCUpdaterSyncKindTranslation] &&
                            ![entry[@"deleted"] boolValue] &&
                            [entry[@"updatedAt"] longLongValue] >
                                purgeAt) {
                            supersededByDuplicate = YES;
                        }
                    }
                    if (!supersededByDuplicate) {
                        // Never PATCH the old Gist: its revision
                        // history holds the pre-purge envelope.
                        // Create the purged copy fresh; the old
                        // Gist and merged duplicates are deleted
                        // below, after the new copy verifies. On
                        // failure the stored id still points at
                        // the old copy and the purge stays
                        // pending, so the next round retries the
                        // rotation instead of settling for a
                        // tombstone PATCH.
                        purgeRotationStarted = YES;
                        currentGistId = nil;
                        currentRemote = nil;
                        currentETag = nil;
                        currentForce = YES;
                    }
                }
            }
        }
        NSString *pushedGistId = nil;
        NSString *pushedETag = currentETag;
        BOOL didPush = NO;
        if (![self pushEntries:currentMerged
                 remoteEntries:currentRemote
                         force:currentForce
                         token:token
                        gistId:currentGistId
                       keyData:keyData
                          salt:salt
                    iterations:iterations
                     outGistId:&pushedGistId
                       outETag:&pushedETag
                        pushed:&didPush
                       message:message]) {
            if (appliedOnce) {
                [self clearStoredETag];
            }
            // Report the copy this round created/used so
            // rotation can track it as a pending cleanup
            // instead of leaving an untracked orphan.
            if (outGistId &&
                (pushedGistId.length || currentGistId.length)) {
                *outGistId = pushedGistId ?: currentGistId;
            }
            return NO;
        }
        currentGistId = pushedGistId ?: currentGistId;
        currentETag = pushedETag;
        if (purgeRotationStarted && !purgeMarkerRecorded &&
            currentGistId.length) {
            // Record the cleanup marker, then point the stored
            // id at the purged copy, before anything is
            // deleted: a crash from here leaves this device on
            // the purged copy with the old-copy warning pinned
            // and the deletion retried by the next verified
            // round, never pointing at a deleted old Gist or
            // silently forgetting the keys in its history.
            // Only the id/ETag move here; the caller's persist
            // still owns the enabled flag and last-sync state.
            purgeMarkerRecorded = YES;
            purgeNewGistId = currentGistId;
            [self addPendingCleanupGistId:purgeNewGistId
                                    purge:YES
                                  purgeAt:purgeAtRecorded
                              expectedIds:purgeExpectedIds
                             deletableIds:purgeAllowedIds];
            [self setDefaultsObject:purgeNewGistId
                             forKey:kSyncGistGistIdKey];
            [self setDefaultsObject:currentETag
                             forKey:kSyncGistETagKey];
        }
        NSArray<NSDictionary *> *final =
            [self applyAndSaveMeta:currentMerged
                       deferUnseen:deferUnseen
                      deferChanged:deferChanged
                   baselineEntries:currentBaseline
            baselineIncompleteKinds:baselineIncomplete
             baselineUnreadableKeys:currentBaselineUnreadableKeys
            baselineUnreadableKinds:currentBaselineUnreadableKinds
                   incompleteKinds:incomplete
                          mismatch:&mismatched];
        appliedOnce = YES;
        // Read back what we just pushed: Gist PATCH is
        // unconditional, so another device pushing in the
        // fetch-PATCH window silently overwrites our copy.
        // A mismatch re-enters the converge loop (bounded by
        // the same three rounds) instead of certifying the
        // overwritten state via meta/ETag.
        BOOL overwritten = NO;
        BOOL verifyFailed = NO;
        NSArray<NSDictionary *> *overwrittenRemote = nil;
        LCUpdaterSyncMergeResult *overwrittenParsed = nil;
        NSString *overwrittenETag = nil;
        if (didPush && currentGistId.length) {
            LCSyncRemote *readback = nil;
            NSString *readbackFailure = nil;
            if (![self fetchGist:currentGistId
                             token:token
                            etag:nil
                          remote:&readback
                         message:&readbackFailure] ||
                readback.notFound) {
                verifyFailed = YES;
            } else {
                LCUpdaterSyncMergeResult *parsed =
                    [self parseEnvelope:readback.envelope
                                keyData:keyData
                                   salt:salt
                             iterations:iterations
                                message:&readbackFailure];
                if (!parsed) {
                    // Includes a concurrent password change:
                    // our push landed but cannot be verified
                    // under this key. Surface it and let the
                    // next sync re-check from scratch.
                    verifyFailed = YES;
                } else if (parsed.droppedRemoteEntryCount ||
                           parsed.droppedOverCapEntryCount) {
                    // A concurrent copy this build cannot fully
                    // read: the sanitized entries may still
                    // equal ours, but adopting its ETag would
                    // certify entries never parsed and 304 past
                    // them forever. Verify-failed clears the
                    // ETag, so the next round full-fetches and
                    // fails closed on the dropped entries, as
                    // the initial fetch and converge remerge do.
                    verifyFailed = YES;
                    readbackFailure = kSyncGistMsgRemoteInvalid;
                    if (clockClamped && parsed.clockClamped) {
                        *clockClamped = YES;
                    }
                } else {
                    if (clockClamped && parsed.clockClamped) {
                        *clockClamped = YES;
                    }
                    // Compare with the parse's exact clamp bound
                    // applied to both sides: a future stamp this
                    // device pushed reads back clamped, which is
                    // not an overwrite, but a concurrent copy
                    // whose entries are likewise clock-clamped
                    // still differs in value/deleted/device and
                    // must re-enter the loop, never be certified.
                    if (!LCUpdaterSyncEntriesEqualWithClockClampLimit(
                            parsed.entries, currentMerged,
                            parsed.clockClampLimit)) {
                        overwritten = YES;
                        overwrittenRemote = parsed.entries;
                        overwrittenParsed = parsed;
                        overwrittenETag = readback.etag;
                    } else if (readback.etag) {
                        currentETag = readback.etag;
                    }
                }
            }
            if (verifyFailed) {
                LCUpdaterLog(@"Cloud Sync readback verify failed: %@",
                             readbackFailure ?: @"not found");
            }
        }
        if (LCUpdaterGistSyncOperationSuperseded(
                _activeGeneration,
                [self currentDisableGeneration])) {
            // Sync was turned off during the push/apply/
            // readback: do not delete old copies, clear the
            // purge, or certify meta/ETag after the switch
            // went off. The queued disable owns the state;
            // a created copy is reported for orphan tracking.
            [self clearStoredETag];
            if (outGistId && currentGistId.length) {
                *outGistId = currentGistId;
            }
            if (message) {
                *message = kSyncGistMsgNotEnabled;
            }
            return NO;
        }
        if (purgeRotationStarted && purgeMarkerRecorded &&
            !purgeCleanupAttempted && didPush && !verifyFailed &&
            !overwritten) {
            // The purged copy verified by readback: now delete
            // the old Gist and every duplicate, whose revision
            // histories still hold the removed keys. A failure
            // is a warning, not a round failure — the purged
            // copy is already in use — and the marker keeps
            // the warning pinned and the deletion retrying.
            // Verify-failed/overwritten rounds skip this: the
            // old copy stays until a round verifies the new
            // one (the caller's pending-cleanup retry).
            purgeCleanupAttempted = YES;
            NSSet<NSString *> *deletedIds = nil;
            purgeCleanupWarning =
                [self deleteDuplicateGistsExcept:purgeNewGistId
                                           token:token
                                  warningMessage:
                                      kSyncGistMsgPurgeOldCopyRemains
                                     expectedIds:purgeExpectedIds
                                      allowedIds:purgeAllowedIds
                                      deletedIds:&deletedIds];
            NSMutableSet<NSString *> *provenIds = deletedIds
                ? [NSMutableSet setWithSet:deletedIds]
                : [NSMutableSet set];
            if (!purgeCleanupWarning) {
                [provenIds addObject:purgeNewGistId];
            } else {
                _duplicateGistsFound = NO;
                _publicGistsFound = NO;
                _duplicateKeptCurrentFound = NO;
            }
            [self removePendingCleanupGistIds:provenIds];
        }
        BOOL settled = [LCCanonicalJSONString(final)
            isEqualToString:LCCanonicalJSONString(currentMerged) ?: @""];
        if (settled && !overwritten) {
            if (!verifyFailed) {
                [self clearTranslationPurgeIfLandedInEntries:
                          currentMerged];
            }
            if (outGistId) {
                *outGistId = currentGistId;
            }
            if (outETag) {
                *outETag = verifyFailed ? nil : currentETag;
            }
            if (mismatch) {
                *mismatch = mismatched;
            }
            if (verifyFailed) {
                if (warning) {
                    *warning = kSyncGistMsgVerifyFailed;
                }
                [self scheduleAutoSync];
            } else if (purgeCleanupWarning && warning) {
                *warning = purgeCleanupWarning;
            } else if (quarantineWarning && warning) {
                *warning = quarantineWarning;
            }
            return YES;
        }
        if (round == 2) {
            // Still editing: leave meta as saved (the edit is in
            // it with its stamp) but clear the ETag so the next
            // sync re-fetches and pushes it instead of 304ing.
            if (outGistId) {
                *outGistId = currentGistId;
            }
            if (outETag) {
                *outETag = nil;
            }
            if (mismatch) {
                *mismatch = mismatched;
            }
            if (warning) {
                *warning = verifyFailed
                               ? kSyncGistMsgVerifyFailed
                               : (purgeCleanupWarning ?:
                                  (quarantineWarning ?:
                                   kSyncGistMsgEditedDuringSync));
            }
            [self scheduleAutoSync];
            return YES;
        }
        // Edited during the round-trip (or overwritten by
        // another device, detected by readback): re-merge
        // before pushing again, so a concurrent remote edit is
        // merged rather than overwritten by the stale snapshot.
        if (overwritten) {
            NSMutableSet<NSString *> *freshIncomplete = [NSMutableSet set];
            NSMutableSet<NSString *> *freshGenuine = [NSMutableSet set];
            NSSet<NSString *> *freshUnreadableKeys = nil;
            NSSet<NSString *> *freshUnreadableKinds = nil;
            NSArray<NSDictionary *> *local =
                [self collectLocalEntriesDeferUnseen:NO
                                        deferChanged:NO
                                               dirty:NULL
                                        genuineDirty:NULL
                                         genuineKeys:freshGenuine
                                     incompleteKinds:freshIncomplete
                                      unreadableKeys:&freshUnreadableKeys
                                     unreadableKinds:&freshUnreadableKinds];
            [incomplete setSet:freshIncomplete];
            LCUpdaterSyncMergeResult *remerged = LCUpdaterSyncMergeEntries(
                local, overwrittenRemote, [NSDate date]);
            // Pass the readback parse: entries this build dropped
            // while sanitizing the concurrent copy are absent
            // from overwrittenRemote, so checking the remerge
            // alone would push their deletion.
            NSString *droppedFailure = [self
                droppedFailureForParsed:overwrittenParsed
                                 merged:remerged
                          remoteEntries:overwrittenRemote
                      quarantineWarning:&quarantineWarning];
            if (droppedFailure) {
                [self clearStoredETag];
                if (message) {
                    *message = droppedFailure;
                }
                // Report the copy this round created/used so
                // rotation can track it as a pending cleanup
                // instead of leaving an untracked orphan.
                if (outGistId && currentGistId.length) {
                    *outGistId = currentGistId;
                }
                return NO;
            }
            if (clockClamped && remerged.clockClamped) {
                *clockClamped = YES;
            }
            if (conflictLosses) {
                NSMutableSet<NSString *> *keys =
                    [NSMutableSet setWithSet:genuineKeys ?: [NSSet set]];
                [keys unionSet:freshGenuine];
                *conflictLosses += LCUpdaterSyncConflictLossCount(
                    local, remerged.entries, keys);
            }
            currentMerged =
                [self entriesByPreservingFutureFieldsInMerged:
                          remerged.entries
                                                   fromRemote:
                                                       overwrittenRemote];
            currentBaseline = local;
            baselineIncomplete = [freshIncomplete copy];
            currentBaselineUnreadableKeys = freshUnreadableKeys;
            currentBaselineUnreadableKinds = freshUnreadableKinds;
            currentRemote = overwrittenRemote;
            currentETag = overwrittenETag;
            currentForce = NO;
            deferUnseen = NO;
            deferChanged = NO;
            continue;
        }
        LCSyncRemote *remote = nil;
        NSString *failure = nil;
        if (![self fetchGist:currentGistId
                       token:token
                        etag:nil
                      remote:&remote
                     message:&failure]) {
            [self clearStoredETag];
            if (message) {
                *message = failure ?: kSyncGistMsgGeneric;
            }
            // Report the copy this round created/used so
            // rotation can track it as a pending cleanup
            // instead of leaving an untracked orphan.
            if (outGistId && currentGistId.length) {
                *outGistId = currentGistId;
            }
            return NO;
        }
        NSArray<NSDictionary *> *freshRemote = @[];
        LCUpdaterSyncMergeResult *freshParsed = nil;
        BOOL freshForce = NO;
        if (remote.notFound) {
            if (currentGistId.length) {
                // A known gist deleted mid-converge (or the
                // token now points at another account): fail
                // CloudNotFound. Silently recreating here
                // would fork the cloud copy into whatever
                // account the token reaches; re-enable/reset
                // is the explicit path.
                [self clearStoredETag];
                if (message) {
                    *message = kSyncGistMsgCloudNotFound;
                }
                // Report the copy this round created/used so
                // rotation can track it as a pending cleanup
                // instead of leaving an untracked orphan.
                if (outGistId && currentGistId.length) {
                    *outGistId = currentGistId;
                }
                return NO;
            }
            currentGistId = nil;
            currentETag = nil;
            freshForce = YES;
        } else {
            LCUpdaterSyncMergeResult *parsed =
                [self parseEnvelope:remote.envelope
                            keyData:keyData
                               salt:salt
                         iterations:iterations
                            message:&failure];
            if (!parsed) {
                [self clearStoredETag];
                if (message) {
                    *message = failure ?: kSyncGistMsgWrongPassword;
                }
                // Report the copy this round created/used so
                // rotation can track it as a pending cleanup
                // instead of leaving an untracked orphan.
                if (outGistId && currentGistId.length) {
                    *outGistId = currentGistId;
                }
                return NO;
            }
            freshRemote = parsed.entries;
            freshParsed = parsed;
            if (clockClamped && parsed.clockClamped) {
                *clockClamped = YES;
            }
            currentETag = remote.etag;
        }
        NSMutableSet<NSString *> *freshIncomplete = [NSMutableSet set];
        NSMutableSet<NSString *> *freshGenuine = [NSMutableSet set];
        NSSet<NSString *> *freshUnreadableKeys = nil;
        NSSet<NSString *> *freshUnreadableKinds = nil;
        NSArray<NSDictionary *> *local =
            [self collectLocalEntriesDeferUnseen:NO
                                    deferChanged:NO
                                           dirty:NULL
                                    genuineDirty:NULL
                                 genuineKeys:freshGenuine
                                 incompleteKinds:freshIncomplete
                                  unreadableKeys:&freshUnreadableKeys
                                 unreadableKinds:&freshUnreadableKinds];
        [incomplete setSet:freshIncomplete];
        LCUpdaterSyncMergeResult *remerged =
            LCUpdaterSyncMergeEntries(local, freshRemote, [NSDate date]);
        // Same dropped-entry check as the readback path: the
        // remerge only sees sanitized entries.
        NSString *droppedFailure = [self
            droppedFailureForParsed:freshParsed
                             merged:remerged
                      remoteEntries:freshRemote
                  quarantineWarning:&quarantineWarning];
        if (droppedFailure) {
            [self clearStoredETag];
            if (message) {
                *message = droppedFailure;
            }
            // Report the copy this round created/used so
            // rotation can track it as a pending cleanup
            // instead of leaving an untracked orphan.
            if (outGistId && currentGistId.length) {
                *outGistId = currentGistId;
            }
            return NO;
        }
        if (clockClamped && remerged.clockClamped) {
            *clockClamped = YES;
        }
        if (conflictLosses && freshGenuine.count) {
            *conflictLosses += LCUpdaterSyncConflictLossCount(
                local, remerged.entries, freshGenuine);
        }
        currentMerged =
            [self entriesByPreservingFutureFieldsInMerged:
                      remerged.entries
                                               fromRemote:freshRemote];
        currentBaseline = local;
        baselineIncomplete = [freshIncomplete copy];
        currentBaselineUnreadableKeys = freshUnreadableKeys;
        currentBaselineUnreadableKinds = freshUnreadableKinds;
        currentRemote = remote.notFound ? nil : freshRemote;
        currentForce = freshForce;
        // Meta now exists and reflects `final`; deferral stamps
        // no longer apply to later rounds.
        deferUnseen = NO;
        deferChanged = NO;
    }
    return NO; // Unreachable: round 2 returns.
}

- (BOOL)pushApplyConverge:(NSArray<NSDictionary *> *)merged
            remoteEntries:(NSArray<NSDictionary *> *_Nullable)remoteEntries
                    force:(BOOL)force
                     token:token
                   gistId:(NSString *_Nullable)gistId
                     etag:(NSString *_Nullable)etag
                  keyData:(NSData *)keyData
                     salt:(NSData *)salt
               iterations:(NSUInteger)iterations
              deferUnseen:(BOOL)deferUnseen
             deferChanged:(BOOL)deferChanged
          baselineEntries:(NSArray<NSDictionary *> *_Nullable)baselineEntries
          incompleteKinds:(NSMutableSet<NSString *> *)incomplete
               outGistId:(NSString *_Nullable *_Nullable)outGistId
                 outETag:(NSString *_Nullable *_Nullable)outETag
                 mismatch:(BOOL *_Nullable)mismatch
             clockClamped:(BOOL *_Nullable)clockClamped
              genuineKeys:(NSSet<NSString *> *_Nullable)genuineKeys
           conflictLosses:(NSUInteger *_Nullable)conflictLosses
                  warning:(NSString *_Nullable *_Nullable)warning
                  message:(NSString *_Nullable *_Nullable)message {
    return [self pushApplyConverge:merged
                     remoteEntries:remoteEntries
                             force:force
                             token:token
                            gistId:gistId
                              etag:etag
                           keyData:keyData
                              salt:salt
                        iterations:iterations
                       deferUnseen:deferUnseen
                      deferChanged:deferChanged
                   baselineEntries:baselineEntries
            baselineUnreadableKeys:nil
           baselineUnreadableKinds:nil
                   incompleteKinds:incomplete
                        outGistId:outGistId
                          outETag:outETag
                          mismatch:mismatch
                      clockClamped:clockClamped
                       genuineKeys:genuineKeys
                    conflictLosses:conflictLosses
                           warning:warning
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
    if (_verifiedAccountId) {
        [[self defaults] setObject:_verifiedAccountId
                            forKey:kSyncGistAccountIdKey];
    }
    if (gistId) {
        [self recordKnownSyncGistIds:@[ gistId ]];
    }
    if (markSynced) {
        [[self defaults] setDouble:[[NSDate date] timeIntervalSince1970]
                            forKey:kSyncGistLastSyncKey];
        [[self defaults] setBool:YES
                          forKey:kSyncGistMetaEstablishedKey];
    }
    [self endOwnWrite];
    // Deliberately do not advance the fingerprint baseline here:
    // an edit that landed during the round-trip is already in the
    // fingerprint, and baselining it would hide it from the
    // debounce/recheck that must push it. The next debounce or
    // recheck schedules one extra (usually 304) sync instead.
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
    _verifiedAccountId = nil;
    _duplicateAllowedIds = [NSMutableSet set];
    _duplicateExpectedIds = [NSMutableSet set];
    if (!self.gistId && [self hasSyncedBefore]) {
        // Enabled but the stored id is lost: listing whatever
        // account the token now points at and adopting (or
        // creating) its copy silently is the account-switch
        // hazard. Re-enabling is the confirmed path.
        if (message) {
            *message = kSyncGistMsgCloudNotFound;
        }
        [self recordFailure:kSyncGistMsgCloudNotFound];
        return NO;
    }
    if ([self storedAccountId] &&
        [self accountProvenanceWithToken:token] ==
            LCUpdaterGistSyncAccountDifferent) {
        if (message) {
            *message = kSyncGistMsgCloudNotFound;
        }
        [self recordFailure:kSyncGistMsgCloudNotFound];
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
    // Pin the excluded-layer baseline before the ETag decision:
    // a 304 round never reaches saveMetaFromMergedEntries:, so
    // without this a layer toggled off against an unchanged
    // cloud copy keeps no baseline and a later re-enable can
    // overwrite another device (captureExcludedLayerBaseline).
    if ([self loadMeta].count > 0 ||
        [[self defaults] boolForKey:kSyncGistMetaEstablishedKey]) {
        [self captureExcludedLayerBaseline];
    }
    NSString *storedETag = [[self defaults] stringForKey:kSyncGistETagKey];
    BOOL metaEmpty = [self loadMeta].count == 0;
    // Empty meta is not a first join when this device synced
    // before (empty configuration, or meta lost): deferring
    // unseen entries to epoch 1 then would silently lose
    // genuine local edits to the cloud copy.
    BOOL deferUnseenJoin = LCUpdaterGistSyncDeferUnseenForJoin(
        metaEmpty ? 0 : 1, [self hasSyncedBefore]);

    // With meta present, collect first: a clean local state can
    // take the ETag fast path and skip decrypt/merge entirely.
    NSArray *localEntries = nil;
    NSMutableSet *incomplete = [NSMutableSet set];
    NSMutableSet<NSString *> *genuineKeys = [NSMutableSet set];
    NSSet<NSString *> *baselineUnreadableKeys = nil;
    NSSet<NSString *> *baselineUnreadableKinds = nil;
    BOOL dirty = YES;
    if (!metaEmpty) {
        localEntries = [self collectLocalEntriesDeferUnseen:NO
                                                      deferChanged:NO
                                                      dirty:&dirty
                                                      genuineDirty:NULL
                                            genuineKeys:genuineKeys
                                            incompleteKinds:incomplete
                                             unreadableKeys:&baselineUnreadableKeys
                                            unreadableKinds:&baselineUnreadableKinds];
    }
    LCSyncRemote *remote = nil;
    NSString *failure = nil;
    // A pending rotation cleanup forces a full fetch too:
    // duplicates must be merged into the current copy before
    // the cleanup retry may delete them, and a 304 round
    // never merges anything.
    BOOL pendingCleanupActionable =
        self.gistId &&
        [[self pendingCleanupGistIds] containsObject:self.gistId];
    // An incomplete collect forces a full fetch: the 304 fast
    // path would certify a state this device never merged (the
    // unreadable layer's cloud state was never applied or
    // carried), and every later round could 304 past it.
    if (![self fetchRemoteWithToken:token
                               etag:(LCUpdaterSyncETagFastPathAllowed(
                                         metaEmpty, dirty,
                                         incomplete.count) &&
                                     !pendingCleanupActionable)
                                        ? storedETag
                                        : nil
                             remote:&remote
                            message:&failure]) {
        if (message) {
            *message = failure;
        }
        [self recordFailure:failure ?: kSyncGistMsgGeneric];
        return NO;
    }
    if (remote.notFound && self.gistId) {
        // The copy this device synced with is gone from this
        // account (deleted, or the token switched accounts).
        // Do not silently create a new copy in whatever account
        // the token now points at.
        if (message) {
            *message = kSyncGistMsgCloudNotFound;
        }
        [self recordFailure:kSyncGistMsgCloudNotFound];
        return NO;
    }
    if (remote.notFound && [self hasSyncedBefore]) {
        // Never silently create a fresh copy in whatever
        // account the token points at after syncing before.
        if (message) {
            *message = kSyncGistMsgCloudNotFound;
        }
        [self recordFailure:kSyncGistMsgCloudNotFound];
        return NO;
    }
    if (self.gistId && !remote.notFound &&
        ![remote.gistId isEqualToString:self.gistId]) {
        // The stored copy is gone and the search found a
        // different one: the token may have switched accounts
        // (or the copy was recreated). Adopting it silently
        // would merge this device into another account's copy;
        // re-enabling is the confirmed path, as in enable.
        if (message) {
            *message = kSyncGistMsgCloudNotFound;
        }
        [self recordFailure:kSyncGistMsgCloudNotFound];
        return NO;
    }
    if (remote.notModified) {
        // 304 against the persisted ETag verifies the current
        // copy, so a pending rotation cleanup may proceed.
        NSString *cleanupWarning =
            [self retryPendingCleanupWithToken:token verifyFailed:NO];
        [self checkForDuplicateGistsWithToken:token];
        NSString *warning =
            [self resolveWarningWithConvergeWarning:cleanupWarning
                                     conflictLosses:0
                                       clockClamped:NO
                                           mismatch:NO];
        [self persistEnabled:YES
                      gistId:remote.gistId
                        etag:remote.etag
                   lastError:warning
                 markSynced:YES];
        _autoSyncFailures = 0;
        if (message) {
            *message = warning;
        }
        return YES;
    }

    NSArray *remoteEntries = @[];
    // The keep copy's actual entries, before duplicates are
    // folded in. pushApplyConverge compares merged against
    // this to decide whether to push: passing the
    // duplicate-merged entries let a round skip the push
    // (merged already equalled them) and then delete the
    // duplicates, leaving the keep copy missing their unique
    // entries under an ETag that 304-masked the gap forever.
    NSArray *primaryEntries = @[];
    BOOL clockClamped = NO;
    LCUpdaterSyncMergeResult *parsed = nil;
    if (!remote.notFound) {
        parsed = [self parseEnvelope:remote.envelope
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
        primaryEntries = parsed.entries;
        clockClamped = parsed.clockClamped;
        if (pendingCleanupActionable) {
            remoteEntries =
                [self entriesByMergingDuplicatesExcept:remote.gistId
                                                 token:token
                                               keyData:_keyData
                                                  salt:_keySalt
                                            iterations:_keyIterations
                                           baseEntries:remoteEntries
                                            allowedIds:
                                                _duplicateAllowedIds
                                           expectedIds:
                                               _duplicateExpectedIds
                                           recordKnown:YES];
        }
        if (![self storedAccountId]) {
            // Opportunistically record the account this
            // verified private copy belongs to; failure to
            // prove it does not block a normal sync.
            [self fetchAccountIdWithToken:token];
        }
    }
    if (!localEntries) {
        localEntries =
            [self collectLocalEntriesDeferUnseen:deferUnseenJoin &&
                                                 !remote.notFound
                                           deferChanged:NO
                                           dirty:NULL
                                           genuineDirty:NULL
                                 genuineKeys:genuineKeys
                                 incompleteKinds:incomplete
                                  unreadableKeys:&baselineUnreadableKeys
                                 unreadableKinds:&baselineUnreadableKinds];
    }
    LCUpdaterSyncMergeResult *merged =
        LCUpdaterSyncMergeEntries(localEntries, remoteEntries, [NSDate date]);
    clockClamped = clockClamped || merged.clockClamped;
    NSString *quarantineWarning = nil;
    NSString *droppedFailure = [self droppedFailureForParsed:parsed
                                                       merged:merged
                                                remoteEntries:remoteEntries
                                            quarantineWarning:
                                                &quarantineWarning];
    if (droppedFailure) {
        if (message) {
            *message = droppedFailure;
        }
        [self recordFailure:droppedFailure];
        return NO;
    }
    NSUInteger conflictLosses = LCUpdaterSyncConflictLossCount(
        localEntries, merged.entries, genuineKeys);
    NSArray<NSDictionary *> *mergedEntries =
        [self entriesByPreservingFutureFieldsInMerged:merged.entries
                                           fromRemote:remoteEntries];

    NSString *outGistId = nil;
    NSString *outETag = remote.etag;
    BOOL mismatch = NO;
    NSString *convergeWarning = nil;
    if (![self pushApplyConverge:mergedEntries
                   remoteEntries:remote.notFound ? nil : primaryEntries
                           force:remote.notFound
                           token:token
                          gistId:remote.notFound ? nil : remote.gistId
                            etag:remote.etag
                         keyData:_keyData
                            salt:_keySalt
                      iterations:_keyIterations
                     deferUnseen:deferUnseenJoin && !remote.notFound
                    deferChanged:NO
                 baselineEntries:localEntries
          baselineUnreadableKeys:baselineUnreadableKeys
         baselineUnreadableKinds:baselineUnreadableKinds
                 incompleteKinds:incomplete
                      outGistId:&outGistId
                        outETag:&outETag
                        mismatch:&mismatch
                    clockClamped:&clockClamped
                     genuineKeys:genuineKeys
                  conflictLosses:&conflictLosses
                         warning:&convergeWarning
                         message:&failure]) {
        if (message) {
            *message = failure;
        }
        [self recordFailure:failure ?: kSyncGistMsgGeneric];
        return NO;
    }
    // The round fetched, parsed and converged on the current
    // copy, so a pending rotation cleanup may proceed. A
    // verify-failed converge warning means the copy is still
    // unverified: keep the old copy and the marker.
    NSString *cleanupWarning = [self
        retryPendingCleanupWithToken:token
                        verifyFailed:[convergeWarning
                                         isEqualToString:
                                             kSyncGistMsgVerifyFailed]];
    [self checkForDuplicateGistsWithToken:token];
    NSString *warning = [self
        resolveWarningWithConvergeWarning:cleanupWarning ?:
                                           (convergeWarning ?:
                                            quarantineWarning)
                           conflictLosses:conflictLosses
                             clockClamped:clockClamped
                                 mismatch:mismatch];
    [self persistEnabled:YES
                  gistId:outGistId ?: remote.gistId
                    etag:outETag
               lastError:warning
             markSynced:YES];
    _autoSyncFailures = 0;
    if (message) {
        *message = warning;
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
        // A new enable supersedes any pending merge (and its
        // retained key) from an earlier, unconfirmed attempt.
        [strongSelf clearPendingEnable];
        strongSelf->_verifiedAccountId = nil;
        strongSelf->_duplicateAllowedIds = [NSMutableSet set];
        strongSelf->_duplicateExpectedIds = [NSMutableSet set];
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
            // No remote copy to lose to in the initial merge, but
            // an edit landing during the converge round-trip can
            // still be overwritten by the re-merge; genuine keys
            // feed that conflict-loss count, as in performSync.
            NSMutableSet<NSString *> *genuineKeys = [NSMutableSet set];
            NSSet<NSString *> *baselineUnreadableKeys = nil;
            NSSet<NSString *> *baselineUnreadableKinds = nil;
            NSArray *local =
                [strongSelf collectLocalEntriesDeferUnseen:NO
                                              deferChanged:NO
                                                     dirty:NULL
                                              genuineDirty:NULL
                                           genuineKeys:genuineKeys
                                           incompleteKinds:incomplete
                                            unreadableKeys:&baselineUnreadableKeys
                                           unreadableKinds:&baselineUnreadableKinds];
            LCUpdaterSyncMergeResult *merged = LCUpdaterSyncMergeEntries(
                local, @[], [NSDate date]);
            NSString *quarantineWarning = nil;
            NSString *droppedFailure = [strongSelf
                droppedFailureForParsed:nil
                                 merged:merged
                          remoteEntries:@[]
                      quarantineWarning:&quarantineWarning];
            if (droppedFailure) {
                finish(NO, NO, nil, droppedFailure);
                return;
            }
            if ([strongSelf hasSyncedBefore]) {
                // This device synced before but no copy exists in
                // this account: the token may have switched
                // accounts. Never silently create a copy in the
                // new account; confirm first.
                strongSelf->_pendingEntries = merged.entries;
                strongSelf->_pendingKeyData = keyData;
                strongSelf->_pendingKeySalt = salt;
                strongSelf->_pendingKeyIterations =
                    LCUpdaterSyncDefaultPBKDF2Iterations;
                strongSelf->_pendingGistId = nil;
                strongSelf->_pendingETag = nil;
                strongSelf->_pendingClockClamped = NO;
                strongSelf->_pendingDeferUnseen = NO;
                strongSelf->_pendingDeferChanged = NO;
                strongSelf->_pendingCreateNew = YES;
                strongSelf->_pendingDate = [NSDate date];
                [strongSelf schedulePendingEnableExpiry];
                finish(YES, YES,
                       @{
                           @"local" : @(LCLiveEntryCount(local)),
                           @"remote" : @0,
                           @"merged" : @(LCLiveEntryCount(merged.entries)),
                           @"createNew" : @YES,
                           @"accountChanged" : @YES,
                       },
                       nil);
                return;
            }
            NSUInteger conflictLosses = LCUpdaterSyncConflictLossCount(
                local, merged.entries, genuineKeys);
            NSString *outGistId = nil;
            NSString *outETag = nil;
            BOOL mismatch = NO;
            NSString *convergeWarning = nil;
            if (![strongSelf pushApplyConverge:merged.entries
                                 remoteEntries:nil
                                         force:YES
                                         token:token
                                        gistId:nil
                                          etag:nil
                                       keyData:keyData
                                          salt:salt
                                    iterations:
                                        LCUpdaterSyncDefaultPBKDF2Iterations
                                   deferUnseen:NO
                                  deferChanged:NO
                               baselineEntries:local
                        baselineUnreadableKeys:baselineUnreadableKeys
                       baselineUnreadableKinds:baselineUnreadableKinds
                               incompleteKinds:incomplete
                                    outGistId:&outGistId
                                      outETag:&outETag
                                      mismatch:&mismatch
                                  clockClamped:NULL
                                       genuineKeys:genuineKeys
                                       conflictLosses:&conflictLosses
                                       warning:&convergeWarning
                                       message:&failure]) {
                finish(NO, NO, nil, failure ?: kSyncGistMsgGeneric);
                return;
            }
            [strongSelf adoptKeyData:keyData
                                salt:salt
                          iterations:LCUpdaterSyncDefaultPBKDF2Iterations];
            [strongSelf recordCurrentAccountIdWithToken:token];
            // Adopting a copy can make a stranded rotation
            // cleanup actionable (or strand it in this account):
            // retry now, and resolveWarning pins the warning
            // while any marker remains.
            NSString *cleanupWarning = [strongSelf
                retryPendingCleanupWithToken:token
                                verifyFailed:[convergeWarning
                                                 isEqualToString:
                                                     kSyncGistMsgVerifyFailed]
                               currentGistId:outGistId];
            NSString *warning = [strongSelf
                resolveWarningWithConvergeWarning:cleanupWarning ?:
                                                   (convergeWarning ?:
                                                    quarantineWarning)
                                   conflictLosses:conflictLosses
                                     clockClamped:NO
                                         mismatch:mismatch];
            [strongSelf persistEnabled:YES
                                gistId:outGistId
                                  etag:outETag
                             lastError:warning
                           markSynced:YES];
            finish(YES, NO, nil, warning);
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
        NSData *keyData = nil;
        LCUpdaterSyncMergeResult *parsed =
            [strongSelf parseEnvelope:remote.envelope
                         withPassword:password
                                 salt:salt
                           iterations:iterations
                              keyData:&keyData
                              message:&failure];
        if (!parsed) {
            finish(NO, NO, nil, failure ?: kSyncGistMsgWrongPassword);
            return;
        }
        BOOL metaEmpty = [strongSelf loadMeta].count == 0;
        BOOL alreadyEnabledHere = strongSelf.enabled &&
            [strongSelf.gistId isEqualToString:remote.gistId] &&
            [strongSelf hasSyncedBefore];
        // Re-enabling with retained meta: edits made while sync
        // was off defer to intervening cloud edits instead of
        // being re-stamped newest. Already-enabled re-sync is a
        // normal sync, so no deferral there — including when
        // meta is legitimately empty, which must not demote a
        // plain re-sync into a first-join confirmation.
        BOOL deferChanged = !metaEmpty && !strongSelf.enabled;
        // Empty meta after syncing before is not a first join:
        // deferring unseen local edits to epoch 1 would lose
        // them to the cloud copy with no conflict-loss warning.
        BOOL deferUnseen = LCUpdaterGistSyncDeferUnseenForJoin(
            metaEmpty ? 0 : 1, [strongSelf hasSyncedBefore]);
        BOOL accountDifferent =
            [strongSelf storedAccountId] &&
            [strongSelf accountProvenanceWithToken:token] ==
                LCUpdaterGistSyncAccountDifferent;
        if (accountDifferent && alreadyEnabledHere) {
            finish(NO, NO, nil, kSyncGistMsgCloudNotFound);
            return;
        }
        NSArray<NSDictionary *> *remoteEntries = parsed.entries;
        // Keep-copy entries before duplicates fold in; see
        // performSync (merged == duplicate-merged must still
        // push into the keep copy before duplicates delete).
        NSArray<NSDictionary *> *primaryEntries = parsed.entries;
        NSMutableDictionary<NSString *, NSString *>
            *duplicateFingerprints = [NSMutableDictionary dictionary];
        {
            // Merge duplicates on every password enable, not
            // only under a pending cleanup: independently
            // created duplicates share the password but not
            // the salt, so this typed-password moment is the
            // only one that can open and fold them in. The
            // cleanup retry / duplicate deletion after a
            // successful converge then removes the merged
            // copies instead of leaving them diverging.
            remoteEntries =
                [strongSelf entriesByMergingDuplicatesExcept:remote.gistId
                                                       token:token
                                                     password:password
                                                     keyData:keyData
                                                        salt:salt
                                                  iterations:iterations
                                                 baseEntries:remoteEntries
                                                  allowedIds:strongSelf
                                                                 ->_duplicateAllowedIds
                                                 expectedIds:strongSelf
                                                                 ->_duplicateExpectedIds
                                                fingerprints:
                                                    duplicateFingerprints
                                                 recordKnown:NO];
        }
        NSMutableSet *incomplete = [NSMutableSet set];
        // Genuine keys feed the conflict-loss warning on the
        // already-enabled re-sync path below, as in performSync:
        // a local edit overwritten by the cloud copy must not be
        // silent just because it arrived via enable.
        NSMutableSet<NSString *> *genuineKeys = [NSMutableSet set];
        NSSet<NSString *> *baselineUnreadableKeys = nil;
        NSSet<NSString *> *baselineUnreadableKinds = nil;
        NSArray *local =
            [strongSelf collectLocalEntriesDeferUnseen:deferUnseen
                                                 deferChanged:deferChanged
                                                 dirty:NULL
                                                 genuineDirty:NULL
                                       genuineKeys:genuineKeys
                                       incompleteKinds:incomplete
                                        unreadableKeys:&baselineUnreadableKeys
                                       unreadableKinds:&baselineUnreadableKinds];
        LCUpdaterSyncMergeResult *merged = LCUpdaterSyncMergeEntries(
            local, remoteEntries, [NSDate date]);
        NSString *quarantineWarning = nil;
        NSString *droppedFailure = [strongSelf
            droppedFailureForParsed:parsed
                             merged:merged
                      remoteEntries:remoteEntries
                  quarantineWarning:&quarantineWarning];
        if (droppedFailure) {
            finish(NO, NO, nil, droppedFailure);
            return;
        }
        BOOL clockClamped = parsed.clockClamped || merged.clockClamped;
        NSArray<NSDictionary *> *mergedEntries =
            [strongSelf entriesByPreservingFutureFieldsInMerged:
                            merged.entries
                                                     fromRemote:
                                                         remoteEntries];
        if (!alreadyEnabledHere) {
            strongSelf->_pendingEntries = mergedEntries;
            strongSelf->_pendingKeyData = keyData;
            strongSelf->_pendingKeySalt = salt;
            strongSelf->_pendingKeyIterations = iterations;
            strongSelf->_pendingGistId = remote.gistId;
            strongSelf->_pendingETag = remote.etag;
            strongSelf->_pendingClockClamped = clockClamped;
            strongSelf->_pendingDeferUnseen = deferUnseen;
            strongSelf->_pendingDeferChanged = deferChanged;
            strongSelf->_pendingCreateNew = NO;
            strongSelf->_pendingDate = [NSDate date];
            strongSelf->_pendingDuplicateRemoteEntries =
                remoteEntries;
            strongSelf->_pendingDuplicateAllowedIds =
                [strongSelf->_duplicateAllowedIds copy];
            strongSelf->_pendingDuplicateExpectedIds =
                [strongSelf->_duplicateExpectedIds copy];
            strongSelf->_pendingDuplicateFingerprints =
                [duplicateFingerprints copy];
            [strongSelf schedulePendingEnableExpiry];
            NSMutableDictionary *counts = [@{
                @"local" : @(LCLiveEntryCount(local)),
                @"remote" : @(LCLiveEntryCount(remoteEntries)),
                @"merged" : @(LCLiveEntryCount(merged.entries)),
            } mutableCopy];
            if (accountDifferent ||
                (strongSelf.gistId &&
                 ![strongSelf.gistId isEqualToString:remote.gistId]) ||
                (!strongSelf.gistId &&
                 [strongSelf hasSyncedBefore])) {
                counts[@"accountChanged"] = @YES;
            }
            if (strongSelf->_duplicateGistsFound ||
                strongSelf->_duplicateExpectedIds.count) {
                counts[@"duplicateGists"] = @YES;
            }
            finish(YES, YES, counts, nil);
            return;
        }
        NSUInteger conflictLosses = LCUpdaterSyncConflictLossCount(
            local, merged.entries, genuineKeys);
        NSString *outGistId = nil;
        NSString *outETag = remote.etag;
        BOOL mismatch = NO;
        NSString *convergeWarning = nil;
        if (![strongSelf pushApplyConverge:mergedEntries
                             remoteEntries:primaryEntries
                                     force:NO
                                     token:token
                                    gistId:remote.gistId
                                      etag:remote.etag
                                   keyData:keyData
                                      salt:salt
                                iterations:iterations
                               deferUnseen:NO
                              deferChanged:NO
                           baselineEntries:local
                    baselineUnreadableKeys:baselineUnreadableKeys
                   baselineUnreadableKinds:baselineUnreadableKinds
                           incompleteKinds:incomplete
                                outGistId:&outGistId
                                  outETag:&outETag
                                  mismatch:&mismatch
                              clockClamped:&clockClamped
                                   genuineKeys:genuineKeys
                                   conflictLosses:&conflictLosses
                                   warning:&convergeWarning
                                   message:&failure]) {
            finish(NO, NO, nil, failure ?: kSyncGistMsgGeneric);
            return;
        }
        [strongSelf adoptKeyData:keyData salt:salt iterations:iterations];
        [strongSelf recordCurrentAccountIdWithToken:token];
        NSString *cleanupWarning = [strongSelf
            retryPendingCleanupWithToken:token
                            verifyFailed:[convergeWarning
                                             isEqualToString:
                                                 kSyncGistMsgVerifyFailed]
                           currentGistId:outGistId ?: remote.gistId];
        if (!cleanupWarning) {
            cleanupWarning = [strongSelf
                deleteMergedDuplicatesExcept:outGistId
                                              ?: remote.gistId
token:token
                                 expectedIds:strongSelf
                                                 ->_duplicateExpectedIds
                                  allowedIds:strongSelf
                                                 ->_duplicateAllowedIds
                                verifyFailed:[convergeWarning
                                                 isEqualToString:
                                                     kSyncGistMsgVerifyFailed]];
        }
        NSString *warning = [strongSelf
            resolveWarningWithConvergeWarning:cleanupWarning ?:
                                               (convergeWarning ?:
                                                quarantineWarning)
                               conflictLosses:conflictLosses
                                 clockClamped:clockClamped
                                     mismatch:mismatch];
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
        if (!strongSelf->_pendingEntries || !strongSelf->_pendingKeyData ||
            !strongSelf->_pendingDate ||
            [[NSDate date] timeIntervalSinceDate:strongSelf->_pendingDate] >
                kSyncGistPendingEnableExpiry) {
            // Pending key material is not retained indefinitely:
            // an unconfirmed merge expires and must be enabled
            // again with the password.
            [strongSelf clearPendingEnable];
            [strongSelf finish:completion success:NO message:kSyncGistMsgNoPending];
            return;
        }
        NSString *failure = nil;
        NSString *token = [strongSelf tokenOrMessage:&failure];
        if (!token) {
            [strongSelf finish:completion success:NO message:failure];
            return;
        }
        strongSelf->_verifiedAccountId = nil;
        strongSelf->_duplicateAllowedIds = [NSMutableSet set];
        strongSelf->_duplicateExpectedIds = [NSMutableSet set];
        // Re-fetch and re-merge before pushing: the pending
        // snapshot may be hours old, and force-pushing it would
        // overwrite whatever another device synced meanwhile.
        // The counts the user confirmed may shift slightly; the
        // merge itself is what they approved.
        LCSyncRemote *remote = nil;
        if (strongSelf->_pendingCreateNew) {
            if (![strongSelf fetchRemoteWithToken:token
                                             etag:nil
                                           remote:&remote
                                          message:&failure]) {
                [strongSelf finish:completion
                           success:NO
                           message:failure ?: kSyncGistMsgGeneric];
                return;
            }
            if (!remote.notFound) {
                // A copy appeared since enable; it was not made
                // under the pending password. Start over so the
                // user joins it (or resets) explicitly.
                [strongSelf finish:completion
                           success:NO
                           message:kSyncGistMsgWrongPassword];
                return;
            }
        } else {
            if (![strongSelf fetchGist:strongSelf->_pendingGistId
                                 token:token
                                  etag:nil
                                remote:&remote
                               message:&failure]) {
                [strongSelf finish:completion
                           success:NO
                           message:failure ?: kSyncGistMsgGeneric];
                return;
            }
            if (remote.notFound) {
                [strongSelf finish:completion
                           success:NO
                           message:kSyncGistMsgCloudNotFound];
                return;
            }
        }
        NSArray *remoteEntries = @[];
        // Fresh keep-copy entries before pending duplicates
        // fold in; see performSync.
        NSArray *primaryEntries = @[];
        BOOL clockClamped = strongSelf->_pendingClockClamped;
        LCUpdaterSyncMergeResult *parsed = nil;
        if (!remote.notFound) {
            parsed = [strongSelf parseEnvelope:remote.envelope
                                       keyData:strongSelf->_pendingKeyData
                                          salt:strongSelf->_pendingKeySalt
                                    iterations:strongSelf
                                                   ->_pendingKeyIterations
                                       message:&failure];
            if (!parsed) {
                // Password changed/reset elsewhere while the
                // confirmation sat open.
                [strongSelf finish:completion
                           success:NO
                           message:failure ?: kSyncGistMsgWrongPassword];
                return;
            }
            remoteEntries = parsed.entries;
            primaryEntries = parsed.entries;
            clockClamped = clockClamped || parsed.clockClamped;
            if (strongSelf->_pendingDuplicateRemoteEntries.count) {
                // Duplicates merged at enable under the typed
                // password (different salt included): fold
                // their entries over the fresh main copy.
                // Re-merging only the main copy here dropped
                // every duplicate entry the user just
                // confirmed merging.
                LCUpdaterSyncMergeResult *withDuplicates =
                    LCUpdaterSyncMergeEntries(
                        parsed.entries,
                        strongSelf->_pendingDuplicateRemoteEntries,
                        [NSDate date]);
                remoteEntries = [strongSelf
                    entriesByPreservingFutureFieldsInMerged:
                        withDuplicates.entries
                                                 fromRemote:
                                                     strongSelf
                                                         ->_pendingDuplicateRemoteEntries];
                clockClamped =
                    clockClamped || withDuplicates.clockClamped;
                [strongSelf->_duplicateExpectedIds
                    unionSet:strongSelf
                                 ->_pendingDuplicateExpectedIds
                             ?: [NSSet set]];
                // A merged duplicate is deletable only if its
                // envelope is byte-identical to merge time:
                // another device pushing to it meanwhile
                // means entries this merge never saw, so it
                // stays (and warns) instead of being deleted.
                for (NSString *duplicateId in
                     strongSelf->_pendingDuplicateAllowedIds
                         ?: [NSSet set]) {
                    LCSyncRemote *duplicate = nil;
                    NSString *expectedFingerprint = strongSelf
                        ->_pendingDuplicateFingerprints[duplicateId];
                    if (expectedFingerprint.length &&
                        [strongSelf fetchGist:duplicateId
token:token
                                         etag:nil
                                  allowPublic:YES
                                       remote:&duplicate
                                      message:NULL] &&
                        !duplicate.notFound &&
                        [LCSHA256Hex(LCCanonicalJSONString(
                                         duplicate.envelope)
                                     ?: @"")
                            isEqualToString:expectedFingerprint]) {
                        [strongSelf->_duplicateAllowedIds
                            addObject:duplicateId];
                    }
                }
            } else if ([[strongSelf pendingCleanupGistIds]
                           containsObject:remote.gistId]) {
                remoteEntries = [strongSelf
                    entriesByMergingDuplicatesExcept:remote.gistId
token:token
                                             keyData:strongSelf
                                                         ->_pendingKeyData
                                                salt:strongSelf
                                                         ->_pendingKeySalt
                                          iterations:strongSelf
                                                         ->_pendingKeyIterations
                                         baseEntries:remoteEntries
                                          allowedIds:strongSelf
                                                         ->_duplicateAllowedIds
                                         expectedIds:strongSelf
                                                         ->_duplicateExpectedIds
                                         recordKnown:YES];
            }
        }
        NSMutableSet *incomplete = [NSMutableSet set];
        // Genuine keys feed the conflict-loss warning below, as
        // in performSync: an edit made while the confirmation
        // sat open (or while sync was off) that the cloud copy
        // overwrites must not be silent.
        NSMutableSet<NSString *> *genuineKeys = [NSMutableSet set];
        NSSet<NSString *> *baselineUnreadableKeys = nil;
        NSSet<NSString *> *baselineUnreadableKinds = nil;
        NSArray *local = [strongSelf
            collectLocalEntriesDeferUnseen:strongSelf->_pendingDeferUnseen
                              deferChanged:strongSelf->_pendingDeferChanged
                                     dirty:NULL
                              genuineDirty:NULL
                           genuineKeys:genuineKeys
                           incompleteKinds:incomplete
                            unreadableKeys:&baselineUnreadableKeys
                           unreadableKinds:&baselineUnreadableKinds];
        LCUpdaterSyncMergeResult *merged = LCUpdaterSyncMergeEntries(
            local, remoteEntries, [NSDate date]);
        clockClamped = clockClamped || merged.clockClamped;
        NSString *quarantineWarning = nil;
        NSString *droppedFailure = [strongSelf
            droppedFailureForParsed:parsed
                             merged:merged
                      remoteEntries:remoteEntries
                  quarantineWarning:&quarantineWarning];
        if (droppedFailure) {
            [strongSelf clearPendingEnable];
            [strongSelf finish:completion
                       success:NO
                       message:droppedFailure];
            return;
        }
        NSUInteger conflictLosses = LCUpdaterSyncConflictLossCount(
            local, merged.entries, genuineKeys);
        NSArray<NSDictionary *> *mergedEntries =
            [strongSelf entriesByPreservingFutureFieldsInMerged:
                            merged.entries
                                                     fromRemote:
                                                         remoteEntries];
        NSString *outGistId = nil;
        NSString *outETag = remote.etag;
        BOOL mismatch = NO;
        NSString *convergeWarning = nil;
        if (![strongSelf pushApplyConverge:mergedEntries
                             remoteEntries:remote.notFound ? nil
                                                           : primaryEntries
                                     force:remote.notFound
                                     token:token
                                    gistId:remote.notFound ? nil
                                                           : remote.gistId
                                      etag:remote.etag
                                   keyData:strongSelf->_pendingKeyData
                                      salt:strongSelf->_pendingKeySalt
                                iterations:strongSelf->_pendingKeyIterations
                               deferUnseen:strongSelf->_pendingDeferUnseen
                              deferChanged:strongSelf->_pendingDeferChanged
                           baselineEntries:local
                    baselineUnreadableKeys:baselineUnreadableKeys
                   baselineUnreadableKinds:baselineUnreadableKinds
                           incompleteKinds:incomplete
                                outGistId:&outGistId
                                  outETag:&outETag
                                  mismatch:&mismatch
                              clockClamped:&clockClamped
                                   genuineKeys:genuineKeys
                                   conflictLosses:&conflictLosses
                                   warning:&convergeWarning
                                   message:&failure]) {
            [strongSelf finish:completion
                       success:NO
                       message:failure ?: kSyncGistMsgGeneric];
            return;
        }
        // Adopt the pending key now that the merge landed:
        // without this the device is enabled but holds no key,
        // so every later sync fails until the password is
        // re-entered. Before warning resolution so a Keychain
        // write failure surfaces as the memory-only warning,
        // and before the pending fields are cleared below.
        [strongSelf adoptKeyData:strongSelf->_pendingKeyData
                            salt:strongSelf->_pendingKeySalt
                      iterations:strongSelf->_pendingKeyIterations];
        [strongSelf recordCurrentAccountIdWithToken:token];
        // Confirming into another account must not silently
        // strand a pending cleanup from the old account: retry
        // if the adopted copy is the marker copy, otherwise
        // resolveWarning keeps the old-copy warning pinned.
        NSString *cleanupWarning = [strongSelf
            retryPendingCleanupWithToken:token
                            verifyFailed:[convergeWarning
                                             isEqualToString:
                                                 kSyncGistMsgVerifyFailed]
                           currentGistId:outGistId ?: remote.gistId];
        if (!cleanupWarning) {
            cleanupWarning = [strongSelf
                deleteMergedDuplicatesExcept:outGistId
                                              ?: remote.gistId
token:token
                                 expectedIds:strongSelf
                                                 ->_duplicateExpectedIds
                                  allowedIds:strongSelf
                                                 ->_duplicateAllowedIds
                                verifyFailed:[convergeWarning
                                                 isEqualToString:
                                                     kSyncGistMsgVerifyFailed]];
        }
        NSString *warning = [strongSelf
            resolveWarningWithConvergeWarning:cleanupWarning ?:
                                               (convergeWarning ?:
                                                quarantineWarning)
                               conflictLosses:conflictLosses
                                 clockClamped:clockClamped
                                     mismatch:mismatch];
        [strongSelf persistEnabled:YES
                            gistId:outGistId ?: remote.gistId
                              etag:outETag
                         lastError:warning
                       markSynced:YES];
        [strongSelf clearPendingEnable];
        [strongSelf finish:completion success:YES message:warning];
    }];
}

#pragma mark Change / reset / disable

/// Password rotation core shared by change and reset: write the
/// merged entries under the new key to a NEW private Gist
/// (pushApplyConverge readback-verifies the push), adopt the new
/// key and persist the new Gist id, and only then delete the old
/// Gist and every duplicate. The old Gist is never PATCHed, so
/// its revision history cannot keep the old ciphertext
/// decryptable with the old password. If readback verification
/// failed, the old copy is deliberately left in place and the
/// old-copy-remains warning says so. A deletion failure is a
/// warning, not a failure: the new copy is already in use.
/// `deleteDuplicates` is NO when the old copy could not be
/// proven to live in the token's current account (reset after
/// an account switch): deleting every listed copy then would
/// remove another lineage's copy in this account while the
/// real old copy survives in the old account, so nothing is
/// deleted, no cleanup marker is recorded (a marker naming
/// the new copy would retry that wrong deletion next round),
/// and the old-copy warning is reported once.
/// Serial queue only.
- (BOOL)rotateToNewGistWithEntries:(NSArray<NSDictionary *> *)entries
token:token
                           keyData:(NSData *)keyData
                              salt:(NSData *)salt
                        iterations:(NSUInteger)iterations
                       deferUnseen:(BOOL)deferUnseen
                   baselineEntries:
                       (NSArray<NSDictionary *> *_Nullable)baselineEntries
            baselineUnreadableKeys:
                (NSSet<NSString *> *_Nullable)baselineUnreadableKeys
           baselineUnreadableKinds:
               (NSSet<NSString *> *_Nullable)baselineUnreadableKinds
                   incompleteKinds:(NSMutableSet<NSString *> *)incomplete
                      clockClamped:(BOOL *_Nullable)clockClamped
                       genuineKeys:(NSSet<NSString *> *_Nullable)genuineKeys
                    conflictLosses:(NSUInteger)initialConflictLosses
                 quarantineWarning:(NSString *_Nullable)quarantineWarning
                  deleteDuplicates:(BOOL)deleteDuplicates
                       expectedIds:(NSSet<NSString *> *_Nullable)expectedIds
                        allowedIds:(NSSet<NSString *> *_Nullable)allowedIds
                           warning:(NSString *_Nullable *_Nullable)warning
                           message:(NSString *_Nullable *_Nullable)message {
    NSString *outGistId = nil;
    NSString *outETag = nil;
    BOOL mismatch = NO;
    NSString *convergeWarning = nil;
    NSString *failure = nil;
    // Caller counted losses from its initial merge; the converge
    // re-merge (edit during round-trip / concurrent overwrite)
    // accumulates onto the same total so neither is silent.
    NSUInteger conflictLosses = initialConflictLosses;
    if (![self pushApplyConverge:entries
                   remoteEntries:nil
                           force:YES
token:token
                          gistId:nil
                            etag:nil
                         keyData:keyData
                            salt:salt
                      iterations:iterations
                     deferUnseen:deferUnseen
                    deferChanged:NO
                 baselineEntries:baselineEntries
          baselineUnreadableKeys:baselineUnreadableKeys
         baselineUnreadableKinds:baselineUnreadableKinds
                 incompleteKinds:incomplete
                      outGistId:&outGistId
                        outETag:&outETag
                        mismatch:&mismatch
                    clockClamped:clockClamped
                     genuineKeys:genuineKeys
                  conflictLosses:&conflictLosses
                         warning:&convergeWarning
                         message:&failure] ||
        !outGistId.length) {
        // The old copy still opens with the old password. If
        // creation landed before the failure, the new copy is
        // an orphan under the new password: record it as the
        // pending-cleanup marker so it is tracked (warning
        // pinned, stranded until adopted) instead of silently
        // accumulating. Cached key and stored Gist id are left
        // as they were; the marker names a copy this device
        // does not point at, so nothing deletes on it here.
        // Appended to the marker set: an earlier stranded
        // marker must not be overwritten by this orphan.
        if (outGistId.length &&
            ![outGistId isEqualToString:self.gistId ?: @""]) {
            // When listed copies were not proven this
            // lineage's (deleteDuplicates NO), recording them
            // as expected/deletable would contaminate the
            // known set with another account's ids and retry
            // deleting them; track only the orphan itself.
            [self addPendingCleanupGistId:outGistId
                                    purge:NO
                                  purgeAt:0
                              expectedIds:deleteDuplicates
                                              ? expectedIds
                                              : nil
                             deletableIds:deleteDuplicates
                                              ? allowedIds
                                              : nil];
            LCUpdaterLog(@"Cloud Sync rotation failed after "
                         @"creating a new copy; tracked as "
                         @"pending cleanup");
        }
        if (message) {
            *message = failure ?: kSyncGistMsgGeneric;
        }
        return NO;
    }
    [self adoptKeyData:keyData salt:salt iterations:iterations];
    // The new copy lives in the token's current account:
    // record that account (or clear a stale stored id when it
    // cannot be proven) before persistEnabled writes state,
    // or a reset after an account switch kept the old
    // accountId and every later sync failed CloudNotFound.
    if (!_verifiedAccountId) {
        [self recordCurrentAccountIdWithToken:token];
    }
    // Record the pending cleanup before persisting the new id,
    // and persist the new id before deleting anything: a crash
    // from here on must leave this device pointing at the new
    // copy, never at a deleted old one, and must not lose track
    // of the old copies still to delete. The new id is
    // appended to the marker set (an earlier stranded marker
    // survives this rotation) and only acted on once it
    // matches the stored id, so a crash between the two
    // writes cannot delete the current copy.
    if (deleteDuplicates) {
        [self addPendingCleanupGistId:outGistId
                                purge:NO
                              purgeAt:0
                          expectedIds:expectedIds
                         deletableIds:allowedIds];
    }
    [self persistEnabled:YES
                  gistId:outGistId
                    etag:outETag
               lastError:convergeWarning
             markSynced:YES];
    NSString *cleanupWarning = nil;
    if (!deleteDuplicates) {
        LCUpdaterLog(@"Cloud Sync rotation: old copy not proven "
                     @"in this account; listed copies left "
                     @"untouched");
        cleanupWarning = kSyncGistMsgOldCopyRemains;
    } else if (!LCUpdaterSyncPendingCleanupShouldRetry(
            outGistId, outGistId,
            [convergeWarning isEqualToString:kSyncGistMsgVerifyFailed])) {
        // The new copy could not be verified by readback; do not
        // delete the only verified copy on that evidence. The
        // pending-cleanup marker stays: the next sync that
        // verifies the new copy retries the deletion.
        LCUpdaterLog(@"Cloud Sync rotation: new Gist unverified, "
                     @"old copy left in place");
        cleanupWarning = kSyncGistMsgOldCopyRemains;
    } else {
        NSSet<NSString *> *deletedIds = nil;
        cleanupWarning =
            [self deleteDuplicateGistsExcept:outGistId
                                       token:token
                              warningMessage:
                                  kSyncGistMsgOldCopyRemains
                               expectedIds:expectedIds
                                allowedIds:allowedIds
                                deletedIds:&deletedIds];
        // Only proven ids leave the marker set: copies actually
        // deleted, plus this rotation's id when its duplicate
        // deletion completed. A stranded marker from another
        // account survives and resolveWarning keeps warning.
        NSMutableSet<NSString *> *provenIds = deletedIds
            ? [NSMutableSet setWithSet:deletedIds]
            : [NSMutableSet set];
        if (!cleanupWarning) {
            [provenIds addObject:outGistId];
        }
        [self removePendingCleanupGistIds:provenIds];
    }
    if (cleanupWarning) {
        // The old-copy warning carries the duplicate state;
        // do not let resolveWarning substitute the generic
        // duplicate message for it.
        _duplicateGistsFound = NO;
        _publicGistsFound = NO;
        _duplicateKeptCurrentFound = NO;
    }
    NSString *resolved = [self
        resolveWarningWithConvergeWarning:cleanupWarning ?:
                                           (convergeWarning ?:
                                            quarantineWarning)
                           conflictLosses:conflictLosses
                             clockClamped:clockClamped ? *clockClamped
                                                        : NO
                                 mismatch:mismatch];
    [self persistEnabled:YES
                  gistId:outGistId
                    etag:outETag
               lastError:resolved
             markSynced:YES];
    if (warning) {
        *warning = resolved;
    }
    return YES;
}

- (void)changePassword:(NSString *)oldPassword
           newPassword:(NSString *)newPassword
            completion:(LCSyncCompletion)completion {
    __weak typeof(self) weakSelf = self;
    [self enqueueOperation:^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf clearPendingEnable];
        strongSelf->_verifiedAccountId = nil;
        strongSelf->_duplicateAllowedIds = [NSMutableSet set];
        strongSelf->_duplicateExpectedIds = [NSMutableSet set];
        if (!strongSelf.enabled) {
            [strongSelf finish:completion success:NO message:kSyncGistMsgNotEnabled];
            return;
        }
        if (!strongSelf.gistId && [strongSelf hasSyncedBefore]) {
            [strongSelf finish:completion
                       success:NO
                       message:kSyncGistMsgCloudNotFound];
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
        if (!strongSelf.gistId ||
            ![remote.gistId isEqualToString:strongSelf.gistId] ||
            ([strongSelf storedAccountId] &&
             [strongSelf accountProvenanceWithToken:token] ==
                 LCUpdaterGistSyncAccountDifferent)) {
            // A different copy/account than this device synced
            // with: the token may have switched accounts.
            // Re-encrypting it under a new password is not this
            // device's call; re-enable (confirmed) or reset.
            [strongSelf finish:completion
                       success:NO
                       message:kSyncGistMsgCloudNotFound];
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
        NSData *oldKey = nil;
        LCUpdaterSyncMergeResult *parsed =
            [strongSelf parseEnvelope:remote.envelope
                         withPassword:oldPassword ?: @""
                                 salt:oldSalt
                           iterations:oldIterations
                              keyData:&oldKey
                              message:&failure];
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
        // Empty meta after syncing before is not a first join
        // (see enable): local edits must not be demoted to
        // epoch 1 and lost to the cloud copy silently.
        BOOL deferUnseen = LCUpdaterGistSyncDeferUnseenForJoin(
            metaEmpty ? 0 : 1, [strongSelf hasSyncedBefore]);
        // Merge duplicates under the old password before rotation
        // deletes any of them; unmergeable duplicates stay.
        NSMutableSet<NSString *> *expectedIds = [NSMutableSet set];
        NSMutableSet<NSString *> *allowedIds = [NSMutableSet set];
        [expectedIds addObject:remote.gistId];
        [allowedIds addObject:remote.gistId];
        NSArray<NSDictionary *> *remoteEntries =
            [strongSelf entriesByMergingDuplicatesExcept:remote.gistId
                                                   token:token
                                                 password:oldPassword
                                                 keyData:oldKey
                                                    salt:oldSalt
                                              iterations:oldIterations
                                             baseEntries:parsed.entries
                                              allowedIds:allowedIds
                                             expectedIds:expectedIds
                                            fingerprints:nil
                                             recordKnown:YES];
        NSMutableSet *incomplete = [NSMutableSet set];
        // Genuine keys feed the conflict-loss warning, as in
        // performSync: rotating the password must not silently
        // overwrite a local edit the cloud copy beats.
        NSMutableSet<NSString *> *genuineKeys = [NSMutableSet set];
        NSSet<NSString *> *baselineUnreadableKeys = nil;
        NSSet<NSString *> *baselineUnreadableKinds = nil;
        NSArray *local =
            [strongSelf collectLocalEntriesDeferUnseen:deferUnseen
                                                 deferChanged:NO
                                                 dirty:NULL
                                                 genuineDirty:NULL
                                       genuineKeys:genuineKeys
                                       incompleteKinds:incomplete
                                        unreadableKeys:&baselineUnreadableKeys
                                       unreadableKinds:&baselineUnreadableKinds];
        LCUpdaterSyncMergeResult *merged = LCUpdaterSyncMergeEntries(
            local, remoteEntries, [NSDate date]);
        NSString *quarantineWarning = nil;
        NSString *droppedFailure = [strongSelf
            droppedFailureForParsed:parsed
                             merged:merged
                      remoteEntries:remoteEntries
                  quarantineWarning:&quarantineWarning];
        if (droppedFailure) {
            [strongSelf finish:completion
                       success:NO
                       message:droppedFailure];
            return;
        }
        BOOL clockClamped = parsed.clockClamped || merged.clockClamped;
        NSUInteger conflictLosses = LCUpdaterSyncConflictLossCount(
            local, merged.entries, genuineKeys);
        NSArray<NSDictionary *> *mergedEntries =
            [strongSelf entriesByPreservingFutureFieldsInMerged:
                            merged.entries
                                                     fromRemote:
                                                         remoteEntries];
        NSString *warning = nil;
        if (![strongSelf
                rotateToNewGistWithEntries:mergedEntries
token:token
                                   keyData:newKey
                                      salt:newSalt
                                iterations:
                                    LCUpdaterSyncDefaultPBKDF2Iterations
                               deferUnseen:deferUnseen
                           baselineEntries:local
                    baselineUnreadableKeys:baselineUnreadableKeys
                   baselineUnreadableKinds:baselineUnreadableKinds
                           incompleteKinds:incomplete
                              clockClamped:&clockClamped
                               genuineKeys:genuineKeys
                            conflictLosses:conflictLosses
                         quarantineWarning:quarantineWarning
                          deleteDuplicates:YES
                               expectedIds:expectedIds
                                allowedIds:allowedIds
                                   warning:&warning
                                   message:&failure]) {
            [strongSelf finish:completion
                       success:NO
                       message:failure ?: kSyncGistMsgGeneric];
            return;
        }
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
        [strongSelf clearPendingEnable];
        strongSelf->_verifiedAccountId = nil;
        strongSelf->_duplicateAllowedIds = [NSMutableSet set];
        strongSelf->_duplicateExpectedIds = [NSMutableSet set];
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
        // Locate the existing Gist only to read it: the reset
        // writes a NEW private Gist and deletes the old one
        // (rotateToNewGistWithEntries:), so the old ciphertext
        // does not survive in revision history. Its contents are
        // decrypted only with the cached key, when available, and
        // merged in full so cloud-only entries are not lost when
        // the old copy is deleted; without the key those layers
        // are wiped, which the reset warning lists. Other
        // devices find the new copy by search and must enable
        // again with the new password.
        NSString *storedGistId = strongSelf.gistId;
        NSString *gistId = storedGistId;
        // Deleting listed copies after the reset is only safe
        // when the old copy is proven to live in this account:
        // it appears in this account's candidate listing, or it
        // is a private exact-identity copy and the account is
        // not proven different. A public copy fetching fine
        // proves nothing (anyone can read it), and a stored id
        // gone/unreachable here may belong to the previous
        // account while listed copies are another lineage.
        BOOL deleteDuplicates = YES;
        NSMutableSet<NSString *> *expectedIds = [NSMutableSet set];
        NSMutableSet<NSString *> *allowedIds = [NSMutableSet set];
        if (!gistId) {
            if ([strongSelf hasSyncedBefore]) {
                // Synced before but the id is lost: the old copy
                // may live in another account. Create fresh here
                // (explicit reset), delete nothing listed.
                deleteDuplicates = NO;
            }
            if (![strongSelf findGistIdWithToken:token
                                          gistId:&gistId
                                         message:&failure]) {
                [strongSelf finish:completion
                           success:NO
                           message:failure ?: kSyncGistMsgGeneric];
                return;
            }
        }
        NSArray *carryOver = @[];
        LCUpdaterSyncMergeResult *carryParsed = nil;
        NSMutableSet *incomplete = [NSMutableSet set];
        BOOL storedListed = NO;
        if (storedGistId) {
            NSArray<NSDictionary *> *candidates = nil;
            BOOL truncated = NO;
            if ([strongSelf listSyncGistCandidatesWithToken:token
                                                 candidates:&candidates
                                                  truncated:&truncated
                                                    message:NULL]) {
                for (NSDictionary *candidate in candidates) {
                    if ([candidate[@"id"]
                            isEqualToString:storedGistId]) {
                        storedListed = YES;
                    }
                }
            }
        }
        if (gistId) {
            LCSyncRemote *remote = nil;
            NSString *fetchFailure = nil;
            // allowPublic only to READ a stored copy that was
            // made public (carry-over); never write to it, and
            // readability alone never authorizes deletion.
            if ([strongSelf fetchGist:gistId
                                token:token
                                 etag:nil
                          allowPublic:YES
                               remote:&remote
                              message:&fetchFailure]) {
                if (remote.notFound) {
                    if (storedGistId) {
                        deleteDuplicates = NO;
                    }
                    gistId = nil; // Explicit reset: create fresh.
                } else {
                    BOOL provenInAccount =
                        storedListed ||
                        (!remote.isPublic &&
                         (![strongSelf storedAccountId] ||
                          [strongSelf accountProvenanceWithToken:token] !=
                              LCUpdaterGistSyncAccountDifferent));
                    if (storedGistId && !provenInAccount) {
                        deleteDuplicates = NO;
                    }
                    if (deleteDuplicates) {
                        [expectedIds addObject:gistId];
                        [allowedIds addObject:gistId];
                    }
                    [strongSelf loadKeyCacheIfNeeded];
                    if (strongSelf->_keyData) {
                        LCUpdaterSyncMergeResult *parsed = [strongSelf
                            parseEnvelope:remote.envelope
                                  keyData:strongSelf->_keyData
                                     salt:strongSelf->_keySalt
                               iterations:strongSelf->_keyIterations
                                  message:NULL];
                        if (parsed) {
                            carryParsed = parsed;
                            carryOver = parsed.entries;
                        }
                    }
                }
            } else if ([fetchFailure
                           isEqualToString:kSyncGistMsgGistPermission] ||
                       [fetchFailure
                           isEqualToString:kSyncGistMsgCloudNotFound] ||
                       [fetchFailure
                           isEqualToString:kSyncGistMsgRemoteInvalid]) {
                // Stored id belongs to another account, or is no
                // longer a sync copy (renamed/extra file): reset
                // creates a copy in the current account, but must
                // not delete this account's existing copies or
                // claim the old one is gone.
                gistId = nil;
                deleteDuplicates = NO;
            } else {
                [strongSelf finish:completion
                           success:NO
                           message:fetchFailure ?: kSyncGistMsgGeneric];
                return;
            }
        }
        // Merge duplicates under the cached key before rotation
        // deletes any of them; unmergeable duplicates (manual
        // backups, other passwords) are left in place and keep
        // cleanup incomplete instead of being silently deleted.
        [strongSelf loadKeyCacheIfNeeded];
        carryOver = [strongSelf
            entriesByMergingDuplicatesExcept:gistId ?: @""
                                       token:token
                                     keyData:strongSelf->_keyData
                                        salt:strongSelf->_keySalt
                                  iterations:strongSelf->_keyIterations
                                 baseEntries:carryOver
                                  allowedIds:allowedIds
                                 expectedIds:expectedIds
                                 recordKnown:deleteDuplicates];
        NSData *salt = [strongSelf randomSalt];
        NSData *keyData = salt
            ? LCUpdaterSyncDeriveKeyData(
                  password, salt, LCUpdaterSyncDefaultPBKDF2Iterations, NULL)
            : nil;
        if (!keyData) {
            [strongSelf finish:completion success:NO message:kSyncGistMsgGeneric];
            return;
        }
        NSMutableSet<NSString *> *genuineKeys = [NSMutableSet set];
        NSSet<NSString *> *baselineUnreadableKeys = nil;
        NSSet<NSString *> *baselineUnreadableKinds = nil;
        NSArray *local =
            [strongSelf collectLocalEntriesDeferUnseen:NO
                                          deferChanged:NO
                                                 dirty:NULL
                                          genuineDirty:NULL
                                       genuineKeys:genuineKeys
                                       incompleteKinds:incomplete
                                        unreadableKeys:&baselineUnreadableKeys
                                       unreadableKinds:&baselineUnreadableKinds];
        LCUpdaterSyncMergeResult *merged =
            LCUpdaterSyncMergeEntries(local, carryOver, [NSDate date]);
        NSString *quarantineWarning = nil;
        // Entries dropped while sanitizing the old copy are in
        // neither carryOver nor the merge, and reset deletes
        // the old Gist: fail closed and keep it instead.
        NSString *droppedFailure = [strongSelf
            droppedFailureForParsed:carryParsed
                             merged:merged
                      remoteEntries:carryOver
                  quarantineWarning:&quarantineWarning];
        if (droppedFailure) {
            [strongSelf finish:completion
                       success:NO
                       message:droppedFailure];
            return;
        }
        NSUInteger conflictLosses = LCUpdaterSyncConflictLossCount(
            local, merged.entries, genuineKeys);
        NSArray<NSDictionary *> *mergedEntries =
            [strongSelf entriesByPreservingFutureFieldsInMerged:
                            merged.entries
                                                     fromRemote:carryOver];
        NSString *warning = nil;
        if (![strongSelf
                rotateToNewGistWithEntries:mergedEntries
                                     token:token
                                   keyData:keyData
                                      salt:salt
                                iterations:
                                    LCUpdaterSyncDefaultPBKDF2Iterations
                               deferUnseen:NO
                           baselineEntries:local
                    baselineUnreadableKeys:baselineUnreadableKeys
                   baselineUnreadableKinds:baselineUnreadableKinds
                           incompleteKinds:incomplete
                              clockClamped:NULL
                               genuineKeys:genuineKeys
                            conflictLosses:conflictLosses
                         quarantineWarning:quarantineWarning
                          deleteDuplicates:deleteDuplicates
                               expectedIds:expectedIds
                                allowedIds:allowedIds
                                   warning:&warning
                                   message:&failure]) {
            [strongSelf finish:completion
                       success:NO
                       message:failure ?: kSyncGistMsgGeneric];
            return;
        }
        [strongSelf finish:completion success:YES message:warning];
    }];
}

- (void)disableDeletingRemote:(BOOL)deleteRemote
                   completion:(LCSyncCompletion)completion {
    // Bump synchronously, before queueing behind any
    // in-flight round: that round captured the old generation
    // and aborts before its next push instead of landing
    // after the user turned sync off. This operation itself
    // captures the new generation in enqueueOperation:.
    @synchronized (_stateLock) {
        _disableGeneration++;
        if (_debounceBlock) {
            dispatch_block_cancel(_debounceBlock);
            _debounceBlock = nil;
        }
    }
    // Turn sync off synchronously too: a queued enable/change
    // captured before this call must not persist enabled=YES
    // after the switch went off (pushApplyConverge also
    // re-checks the generation after its round-trip).
    [self beginOwnWrite];
    [[self defaults] setBool:NO forKey:kSyncGistEnabledKey];
    [self endOwnWrite];
    __weak typeof(self) weakSelf = self;
    [self enqueueOperation:^{
        LCUpdaterGistSync *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        strongSelf->_verifiedAccountId = nil;
        BOOL success = YES;
        NSString *message = nil;
        BOOL deleted = NO;
        // Copies proven gone by this delete: candidate-list
        // deletes that landed (204/404) and a probe-proven
        // stored id. Only these may leave the pending-cleanup
        // marker set; a marker stranded in another account is
        // not proven by cleaning this one.
        NSMutableSet<NSString *> *provenDeletedIds = [NSMutableSet set];
        if (deleteRemote) {
            // Delete this lineage's sync copies in the account,
            // duplicates and public copies included — but only
            // copies proven to be this lineage: the stored id,
            // ids recorded deletable by a merged cleanup, or a
            // candidate that decrypts with the cached key. A
            // manual same-description backup under another
            // password is left in place and the delete reports
            // incomplete instead of claiming the cloud is gone.
            // Every known id (stored, markers, marker-expected,
            // known set, candidates) must be proven deleted or
            // gone from this account before completion clears
            // any state; a copy renamed / given an extra file
            // is unproven, never silently complete.
            NSString *failure = nil;
            NSString *token = [strongSelf tokenOrMessage:&failure];
            NSString *gistId = strongSelf.gistId;
            // Never enabled here and nothing recorded: there
            // is no copy of this device's to delete, token or
            // not. Reporting DeleteFailed for a no-op left
            // the state unclearable.
            BOOL nothingToDelete =
                !gistId && ![strongSelf hasSyncedBefore] &&
                ![strongSelf pendingCleanupGistIds].count &&
                ![strongSelf knownSyncGistIds].count;
            BOOL complete = token != nil || nothingToDelete;
            if (!gistId && [strongSelf hasSyncedBefore]) {
                complete = NO;
            }
            BOOL accountSame = NO;
            if (token && [strongSelf storedAccountId]) {
                LCUpdaterGistSyncAccountProvenance provenance =
                    [strongSelf accountProvenanceWithToken:token];
                accountSame =
                    provenance == LCUpdaterGistSyncAccountSame;
                if (provenance ==
                    LCUpdaterGistSyncAccountDifferent) {
                    complete = NO;
                    token = nil; // Delete nothing in another account.
                }
            }
            NSArray<NSDictionary *> *candidates = nil;
            BOOL truncated = NO;
            BOOL listingSucceeded = NO;
            // recordKnown NO until the listing is proven this
            // lineage's account below: with no stored account
            // id, a token switched to another account listed
            // that account's copies into the known set, and
            // later cleanup in the sync account probed them
            // as unproven forever.
            if (token &&
                ![strongSelf listSyncGistCandidatesWithToken:token
                                                  candidates:&candidates
                                                   truncated:&truncated
                                                 recordKnown:NO
                                                     message:&failure]) {
                complete = NO;
                candidates = nil;
            } else if (token) {
                listingSucceeded = YES;
            }
            if (truncated) {
                complete = NO;
            }
            NSMutableSet<NSString *> *candidateIds = [NSMutableSet set];
            for (NSDictionary *candidate in candidates ?: @[]) {
                [candidateIds addObject:candidate[@"id"]];
            }
            BOOL storedListed =
                gistId && [candidateIds containsObject:gistId];
            if (accountSame || storedListed) {
                [strongSelf
                    recordKnownSyncGistIds:[candidateIds allObjects]];
            }
            // Expected = everything this device knows may hold
            // its envelope; allowed = proven this lineage.
            NSMutableSet<NSString *> *expectedIds = [NSMutableSet set];
            NSMutableSet<NSString *> *allowedIds = [NSMutableSet set];
            if (gistId) {
                [expectedIds addObject:gistId];
                [allowedIds addObject:gistId];
            }
            [expectedIds addObjectsFromArray:[strongSelf pendingCleanupGistIds]];
            [expectedIds addObjectsFromArray:[strongSelf knownSyncGistIds]];
            [expectedIds unionSet:candidateIds];
            for (NSString *marker in [strongSelf pendingCleanupGistIds]) {
                [expectedIds unionSet:
                    [strongSelf pendingCleanupIdsForMarker:marker
                                                       key:@"expected"]];
                [allowedIds unionSet:
                    [strongSelf pendingCleanupIdsForMarker:marker
                                                       key:@"deletable"]];
            }
            // Stored copy not listed: probe identity before
            // deleting listed copies. A private exact copy is
            // proven gone by deleting it; a 404 with other
            // candidates listed proves it is not in this
            // account (but then listed copies may be another
            // lineage and stay untouched, incomplete).
            BOOL storedProvenGone = NO;
            if (token && gistId && !storedListed) {
                NSInteger probe =
                    [strongSelf probeGistIdentity:gistId
                                            token:token
                                      allowPublic:NO];
                if (probe == 200) {
                    if ([strongSelf deleteVerifiedGistId:gistId
                                                   token:token
                                             listedProof:NO
                                                 message:&failure]) {
                        [provenDeletedIds addObject:gistId];
                        storedProvenGone = YES;
                    } else {
                        complete = NO;
                    }
                } else if (probe == 404 &&
                           LCUpdaterGistSyncProbe404ProvesGone(
                               accountSame, candidateIds.count,
                               truncated, listingSucceeded,
                               [strongSelf storedAccountId] != nil)) {
                    storedProvenGone = YES;
                    [provenDeletedIds addObject:gistId];
                } else {
                    complete = NO;
                }
            }
            BOOL mayDeleteListed =
                LCUpdaterGistSyncMayDeleteListedCopies(
                    gistId.length > 0, storedListed,
                    storedProvenGone,
                    [strongSelf hasSyncedBefore]);
            if (!mayDeleteListed && candidateIds.count) {
                complete = NO;
                LCUpdaterLog(@"Cloud Sync delete: stored copy not "
                             @"proven in this account; listed "
                             @"copies left untouched");
            }
            [strongSelf loadKeyCacheIfNeeded];
            for (NSDictionary *candidate in
                     (token && mayDeleteListed) ? (candidates ?: @[])
                                                : @[]) {
                NSString *candidateId = candidate[@"id"];
                if (![allowedIds containsObject:candidateId]) {
                    // Decrypt proof with the cached key.
                    LCSyncRemote *remote = nil;
                    if (strongSelf->_keyData &&
                        [strongSelf fetchGist:candidateId
                                        token:token
                                         etag:nil
                                  allowPublic:YES
                                       remote:&remote
                                      message:NULL] &&
                        !remote.notFound) {
                        NSData *salt = nil;
                        NSUInteger iterations = 0;
                        if ([strongSelf envelope:remote.envelope
                                            salt:&salt
                                      iterations:&iterations] &&
                            [strongSelf parseEnvelope:remote.envelope
                                              keyData:strongSelf->_keyData
                                                 salt:salt
                                           iterations:iterations
                                              message:NULL]) {
                            [allowedIds addObject:candidateId];
                        }
                    }
                }
                if (![allowedIds containsObject:candidateId]) {
                    complete = NO;
                    continue;
                }
                if ([strongSelf deleteVerifiedGistId:candidateId
                                               token:token
                                         listedProof:YES
                                             message:&failure]) {
                    [provenDeletedIds addObject:candidateId];
                } else {
                    complete = NO;
                }
            }
            // Known ids neither listed nor already proven must
            // be proven gone from this account, or completion
            // would falsely clear their markers.
            if (token) {
                for (NSString *expectedId in expectedIds) {
                    if ([provenDeletedIds containsObject:expectedId] ||
                        [candidateIds containsObject:expectedId]) {
                        if (![provenDeletedIds
                                containsObject:expectedId]) {
                            complete = NO;
                        }
                        continue;
                    }
                    NSInteger probe =
                        [strongSelf probeGistIdentity:expectedId
                                                token:token
                                          allowPublic:NO];
                    if (probe == 404 &&
                        LCUpdaterGistSyncProbe404ProvesGone(
                            accountSame, candidateIds.count,
                            truncated, listingSucceeded,
                            [strongSelf storedAccountId] != nil)) {
                        [provenDeletedIds addObject:expectedId];
                    } else if (probe == 200 &&
                               [allowedIds containsObject:expectedId] &&
                               mayDeleteListed &&
                               [strongSelf
                                   deleteVerifiedGistId:expectedId
                                                  token:token
                                            listedProof:NO
                                                message:&failure]) {
                        [provenDeletedIds addObject:expectedId];
                    } else {
                        complete = NO;
                    }
                }
            } else if (expectedIds.count) {
                complete = NO;
            }
            deleted = complete;
            if (!deleted) {
                success = NO;
                message = kSyncGistMsgDeleteFailed;
                LCUpdaterLog(@"Cloud Sync gist delete incomplete: %@",
                             failure ?: kSyncGistMsgGeneric);
            } else {
                strongSelf->_duplicateGistsFound = NO;
                strongSelf->_publicGistsFound = NO;
                strongSelf->_duplicateKeptCurrentFound = NO;
            }
        }
        // Sync stops on this device either way; a failed delete
        // keeps the gist id so calling again retries it.
        [strongSelf beginOwnWrite];
        [[strongSelf defaults] setBool:NO forKey:kSyncGistEnabledKey];
        if (deleted) {
            [[strongSelf defaults] removeObjectForKey:kSyncGistGistIdKey];
            [[strongSelf defaults] removeObjectForKey:kSyncGistETagKey];
            // Cloud copy is gone, so retained meta would only
            // trigger a spurious account-change confirmation on
            // the next enable. Keeping the copy keeps meta, which
            // is what makes disabled-period edits defer.
            [[strongSelf defaults] removeObjectForKey:kSyncGistMetaKey];
            // The copy is proven gone, so the synced-before
            // evidence goes too: keeping lastSync/established
            // would force a spurious account-change
            // confirmation on the next enable's create.
            [[strongSelf defaults]
                removeObjectForKey:kSyncGistMetaEstablishedKey];
            [[strongSelf defaults]
                removeObjectForKey:kSyncGistLastSyncKey];
            [[strongSelf defaults]
                removeObjectForKey:kSyncGistExcludedSnapshotKey];
            // The copy the purge/quarantine referred to is
            // gone; carrying them into the next enable would
            // tombstone a fresh copy or silently defer an
            // entry in a new account with no warning.
            [[strongSelf defaults]
                removeObjectForKey:kSyncGistTranslationPurgeKey];
            [[strongSelf defaults]
                removeObjectForKey:kSyncGistTranslationPurgedAtKey];
            [[strongSelf defaults]
                removeObjectForKey:kSyncGistQuarantineKey];
            strongSelf->_autoSyncFailures = 0;
            // Every copy in THIS account is gone. Only marker
            // ids proven deleted here leave the set; a marker
            // stranded in another account stays recorded and
            // keeps warning below instead of being falsely
            // cleared by this account's cleanup.
            [strongSelf removePendingCleanupGistIds:provenDeletedIds];
            [[strongSelf defaults]
                removeObjectForKey:kSyncGistAccountIdKey];
            [[strongSelf defaults]
                removeObjectForKey:kSyncGistKnownGistIdsKey];
        }
        if (!message) {
            // Disabling (with or without deleting this account's
            // copies) must not wash away a pending rotation
            // cleanup that was not proven done: an old copy is
            // still out there, and the warning names what it
            // may still contain (old password vs removed keys).
            message = [strongSelf pendingCleanupWarningMessage];
        }
        if (message) {
            [[strongSelf defaults] setObject:message forKey:kSyncGistLastErrorKey];
        } else {
            [[strongSelf defaults] removeObjectForKey:kSyncGistLastErrorKey];
        }
        [strongSelf endOwnWrite];
        // A failed cloud delete keeps the cached key: the
        // retry proves duplicate copies are this lineage by
        // decrypting them, and forgetting the key here made
        // every retry report incomplete forever. The key is
        // forgotten only when sync is turned off keeping the
        // copy, or the delete actually completed.
        if ((!deleteRemote || deleted) &&
            ![strongSelf forgetCachedKey] && success) {
            // Sync is off, but a stale key remains in the
            // Keychain; say so instead of reporting clean success.
            success = NO;
            message = kSyncGistMsgKeyForgetFailed;
            [strongSelf setDefaultsObject:message
                                   forKey:kSyncGistLastErrorKey];
        }
        [strongSelf clearPendingEnable];
        @synchronized (strongSelf->_stateLock) {
            if (strongSelf->_debounceBlock) {
                dispatch_block_cancel(strongSelf->_debounceBlock);
                strongSelf->_debounceBlock = nil;
            }
        }
        [strongSelf setLastFingerprintLocked:
                        [strongSelf configurationFingerprint]];
        [strongSelf finish:completion success:success message:message];
    }];
}

@end
