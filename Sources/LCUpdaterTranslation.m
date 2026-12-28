// LCAppUpdater — release-notes translation (user-supplied API key).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTranslation.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#import <stdlib.h>
#import <math.h>

static NSString * const kKeychainService = @"LCAppUpdater";
static NSString * const kKeychainAccount = @"TranslationAPIKey";
static NSString * const kFallbackKey = @"LCAppUpdaterTranslationAPIKey";
// Stored custom base URL only. Preset providers ignore it; it is
// never written when a preset is selected (see SetBaseURL).
static NSString * const kBaseURLKey = @"LCAppUpdaterTranslationBaseURL";
// Per-provider model: LCAppUpdaterTranslationModel.<provider>.
// The legacy single LCAppUpdaterTranslationModel key is not read.
static NSString * const kModelKeyPrefix = @"LCAppUpdaterTranslationModel.";
// Per-provider bound origin (scheme/host/port/path) for the saved
// key: LCAppUpdaterTranslationKeyHost.<provider>. This key must
// stay OUT of any config-backup whitelist: restoring a backup must
// not be able to rebind a stored key to a restored base URL.
static NSString * const kKeyHostKeyPrefix = @"LCAppUpdaterTranslationKeyHost.";
// Per-provider authoritative key store ("keychain" / "fallback"):
// LCAppUpdaterTranslationKeyStore.<provider>. Also never backed up.
static NSString * const kKeyStoreKeyPrefix = @"LCAppUpdaterTranslationKeyStore.";
static NSString * const kProviderKey = @"LCAppUpdaterTranslationProvider";
// Master switch, default OFF (absent key reads NO).
static NSString * const kEnabledKey = @"LCAppUpdaterTranslationEnabled";
static NSString * const kOpenAIBaseURL = @"https://api.openai.com/v1";
static const NSUInteger kCacheLimit = 200;
// Cache byte bounds, on top of the entry count: entries are
// source/provider-controlled text, so count alone let 200 huge
// entries (or one tampered file) be parsed and rewritten whole
// under the cache lock on the caller's thread. One entry over
// kCacheMaxEntryBytes is never stored; FIFO eviction also
// trims to kCacheMaxBytes total (key + value UTF-8); a cache
// file over kCacheMaxFileBytes is refused before parsing and
// overwritten by the next store. 2 MiB holds ~200 typical
// notes translations with room to spare.
static const NSUInteger kCacheMaxBytes = 2 * 1024 * 1024;
static const NSUInteger kCacheMaxEntryBytes = 256 * 1024;
static const NSUInteger kCacheMaxFileBytes = 4 * 1024 * 1024;
// Total input bound per translate call (auto and manual share
// this entry point, so they share the cap). Chunking alone
// left the request count unbounded: 400 KB of source notes
// auto-translated into ~100 billed requests. 64,000 chars is
// ~16 chunks at the 4,000-char chunk size — far beyond real
// release notes, manual full-notes included. Adjacent small
// chunks are merged back up to the chunk size before the cap
// below is applied, and the cap itself is the arithmetic
// worst case inside the character limit (boundary spacing
// can make chunks as small as ~1/3 of the 4,000-char window,
// so 64,000 characters can legitimately need 48 chunks):
// text within the character limit is never rejected for
// chunk count alone. Cache hits are served before the cap:
// they bill nothing.
static const NSUInteger kMaxTranslationCharacters = 64000;
static const NSUInteger kMaxTranslationChunks = 48;
// Hard cap on a translation/models response body, enforced while
// streaming (see LCCappedRequestDelegate), not after the whole
// body has been buffered: a hostile/broken gateway must not be
// able to OOM the host process with an unbounded response.
// 512 KiB: a faithful chunk translation is <=32,768 chars and a
// model list <=1,000 short ids, so this is generous headroom;
// at 4 concurrent requests the old 4 MiB cap retained 16 MiB+
// of bodies (plus joined-part copies) on a Gemini overview.
static const NSUInteger kMaxResponseBytes = 512 * 1024;
// Global cap on concurrent chat-completions requests. Every
// version row / description / full-notes page auto-translates
// independently; without this a page of rows fired one request
// per row at once (unbounded sockets, memory, and billed calls
// in flight). Excess chunk requests queue FIFO (see
// LCAcquireTranslationSlot); cache hits never queue.
static const NSUInteger kMaxConcurrentTranslationRequests = 4;
/// Pending-queue bound for the gate below: auto-translate
/// enqueues per visible row and stale requests are never
/// cancelled, so an unbounded FIFO only defers a request
/// storm and starves manual translation behind it.
static const NSUInteger kMaxPendingTranslationRequests = 24;
// Distinct top-level translations in flight. The request gate
// alone allowed 4 active + 24 pending chunk requests belonging
// to up to 28 different texts, each fanning out to ~40 billed
// requests (chunks + split retries) as slots freed — over a
// thousand billed calls from one page. Twelve distinct texts
// still covers a screen of rows plus description/full-notes;
// identical texts coalesce onto one entry (below) and cache
// hits never occupy a slot.
static const NSUInteger kMaxInFlightTopLevelTranslations = 12;
// Waiters on the one-time disk-cache load: each retains its
// text + completion, and this queue sat before every other
// bound (coalesce/top-level/gate), so a first-launch burst
// retained without limit. Same bound as coalesced waiters;
// excess fails queue-full like the other caps (auto rows
// retry on their stamp, manual can re-tap).
static const NSUInteger kMaxCacheLoadWaiters = 64;
// Translated-output bounds. The 512 KiB streamed body cap is
// per response; 48 chunks could still aggregate ~24 MiB of
// retained/rendered text. A faithful translation of a
// 4,000-char chunk is far under 32,768 chars, and 262,144
// total is 4x the 64,000-char input cap. Over either bound
// the result is an invalid response: never presented, never
// cached.
static const NSUInteger kMaxTranslatedCharactersPerResponse = 32768;
static const NSUInteger kMaxTranslatedCharactersTotal = 262144;
// Extra split-retry requests allowed per top-level text, across
// all chunks and split levels (see LCUpdaterTranslationSplitBudget).
static const NSUInteger kSplitExtraRequestBudget = 8;
// Account/rate-limit circuit breaker + failure-alert
// coalescing. An exhausted balance / bad key (or a rate
// limit) fails identically for every row: without this,
// manual translation of a page of rows fired one billed
// request and one alert per row (HTTP 402 storm). The
// breaker is keyed by a config fingerprint (provider/base/
// model/key hash — the key itself is never stored), so
// changing any of them retries immediately; otherwise
// requests fail fast for the cooldown (account errors
// 5 minutes, rate limits 60 seconds). Alert coalescing is
// keyed by normalized failure class + fingerprint in a
// small timestamped dictionary, so alternating errors
// (A-B-A) do not re-alert and volatile detail (request
// ids, amounts) does not defeat coalescing. A chunk
// success must NOT clear it: one row succeeding while
// others keep failing would re-arm the alert for every
// subsequent failure (alert storm through the success
// path). Entries expire with their window, and a config
// change clears the state, so a fixed-then-recurring
// failure alerts again after the window or a config fix.
static const NSTimeInterval kAccountErrorCooldown = 300;
static const NSTimeInterval kRateLimitCooldown = 60;
static const NSTimeInterval kFailureAlertWindow = 60;
static const NSUInteger kMaxRecentFailureAlerts = 32;
// Provider-controlled text bounds. An API error message is
// classified, stored in the breaker, normalized into the
// alert key, and displayed; a hostile/broken gateway
// returning megabytes of "error" text must not ride
// through all four. 512 characters keeps the actionable
// head (status phrases sit at the front) and bounds every
// downstream copy. Model lists are likewise capped: at
// most 1,000 ids retained, ids over 256 characters
// skipped (no real model id is anywhere near that).
static const NSUInteger kMaxProviderErrorCharacters = 512;
static const NSUInteger kMaxModelCount = 1000;
static const NSUInteger kMaxModelIDCharacters = 256;
static NSLock *LCTranslationFailureLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; });
    return lock;
}
/// Breaker entries by config fingerprint, bounded: a single
/// slot let alternating fingerprints (two providers / a key
/// rotation flapping) overwrite each other's open breaker, so
/// requests resumed against a dead account. At most 8 entries;
/// expired entries evict first, then the soonest to expire.
static NSMutableDictionary<NSString *, NSDictionary *>
    *LCAccountBreakers;
static const NSUInteger kMaxAccountBreakers = 8;
static NSMutableDictionary<NSString *, NSDate *>
    *LCRecentFailureAlerts;
/// Consecutive queue-full auto-retry armings (guarded by
/// LCTranslationFailureLock): drives the queue-full
/// backoff below. Reset by a chunk success, a config
/// change, or 120 seconds without a queue-full arming.
static NSUInteger LCQueueFullStreak;
static NSDate *LCQueueFullStreakAt;

// Config epoch + in-flight request registry. Every effective
// config change through the setters (disable, key delete/
// rotate, provider/base/model switch) bumps the epoch and
// cancels registered requests whose captured config no longer
// matches; queued/sequential chunks re-check enabled + epoch +
// fingerprint before starting. Direct defaults writes (config
// backup restore) bump nothing, but the fingerprint re-check
// still aborts queued work and discards in-flight results.
// The cache epoch is separate: ClearCache bumps it so a result
// captured before the clear cannot write back afterwards.
static NSLock *LCConfigLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; });
    return lock;
}
/// Serializes config capture against config mutation:
/// provider/base setters and the API-key write hold it
/// across capture+commit, and the key-read snapshot holds
/// it across its defaults reads, so a snapshot can never
/// mix provider A's bound origin with provider B's
/// effective origin (the non-atomic capture that let a
/// key be memoized/returned under the wrong provider).
/// Recursive: setters/write trigger LCConfigDidChange,
/// whose cancellation checks re-enter the key read on the
/// same thread. Direct defaults writes (backup restore)
/// bypass it; the snapshot's consistency re-read and the
/// write's provider/origin recheck cover those.
static NSRecursiveLock *LCConfigCaptureLock(void) {
    static NSRecursiveLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [[NSRecursiveLock alloc] init];
    });
    return lock;
}
static uint64_t LCConfigEpoch;
static uint64_t LCCacheEpoch;
static NSUInteger LCConfigBatchDepth;
static BOOL LCConfigBatchDirty;
static NSString *LCConfigBatchStartFingerprint;
static NSString *LCConfigBatchStartFetchFingerprint;
/// Bumped when the outermost batch begins and ends: a start
/// that checked "no batch" and then captured config can
/// atomically re-check that no batch intervened before it
/// actually sends (defer/start TOCTOU).
static uint64_t LCConfigBatchGeneration;
/// Registered in-flight requests: token + validity + cancel.
/// Guarded by LCConfigLock; validity/cancel run outside it.
static NSMutableArray<NSDictionary *> *LCActiveRequests;
/// Starts deferred because a config batch is in progress:
/// no NEW request (translation chunk, model-list fetch, or
/// a queued chunk whose gate slot freed) may start while
/// the effective config is transient mid-batch. Each block
/// re-validates its captured config when the outermost
/// batch ends (after the epoch decision), so work captured
/// under a config the batch replaced fails config-changed
/// instead of billing it, and work the batch left unchanged
/// proceeds. Guarded by LCConfigLock; blocks run outside it.
static NSMutableArray<void (^)(void)> *LCDeferredConfigStarts;
static const NSUInteger kMaxDeferredConfigStarts = 256;
static void LCInvalidateAPIKeyMemo(void);

static NSString *LCCurrentConfigFingerprint(void);
static NSString *LCNormalizedModelID(NSString *model);
BOOL LCUpdaterTranslationOutputWithinLimit(NSUInteger current,
                                           NSUInteger adding,
                                           NSUInteger limit);
static NSString *LCCurrentFetchFingerprint(void);
static NSString *LCEffectiveOrigin(void);
static uint64_t LCCurrentConfigEpoch(void) {
    [LCConfigLock() lock];
    uint64_t epoch = LCConfigEpoch;
    [LCConfigLock() unlock];
    return epoch;
}
static uint64_t LCCurrentCacheEpoch(void) {
    [LCConfigLock() lock];
    uint64_t epoch = LCCacheEpoch;
    [LCConfigLock() unlock];
    return epoch;
}
/// Defer `start` until the outermost config batch ends.
/// Returns 0 when no batch is in progress (caller starts
/// now), 1 when deferred (the block runs after the batch,
/// and must re-validate before sending), 2 when the
/// deferred queue is full (caller fails config-changed;
/// the auto-retry stamp recovers the row later).
static NSInteger LCDeferStartIfInConfigBatch(void (^start)(void)) {
    [LCConfigLock() lock];
    if (LCConfigBatchDepth == 0) {
        [LCConfigLock() unlock];
        return 0;
    }
    if (LCDeferredConfigStarts.count >= kMaxDeferredConfigStarts) {
        [LCConfigLock() unlock];
        return 2;
    }
    if (!LCDeferredConfigStarts) {
        LCDeferredConfigStarts = [NSMutableArray array];
    }
    [LCDeferredConfigStarts addObject:[start copy]];
    [LCConfigLock() unlock];
    return 1;
}
static uint64_t LCCurrentBatchGeneration(void) {
    [LCConfigLock() lock];
    uint64_t generation = LCConfigBatchGeneration;
    [LCConfigLock() unlock];
    return generation;
}
/// Atomically claim a start outside any batch: NO when a
/// batch is in progress now or one began+ended since
/// `generation` was captured (the config captured in between
/// may be transient). Caller defers/re-enters on NO.
static BOOL LCClaimStartOutsideBatch(uint64_t generation) {
    [LCConfigLock() lock];
    BOOL claimed = LCConfigBatchDepth == 0 &&
        generation == LCConfigBatchGeneration;
    [LCConfigLock() unlock];
    return claimed;
}
/// Whether work captured under (epoch, fingerprint) may still
/// start/complete. Inside a config batch the verdict is
/// deferred: the batch end bumps the epoch iff the effective
/// config actually changed, and the captured endpoint/key are
/// explicit, so nothing bills a transient batch config.
static BOOL LCConfigStillValid(uint64_t epoch,
                               NSString *fingerprint) {
    if (!LCUpdaterTranslationEnabled()) {
        return NO;
    }
    [LCConfigLock() lock];
    BOOL epochMatches = epoch == LCConfigEpoch;
    BOOL inBatch = LCConfigBatchDepth > 0;
    NSString *batchStart = LCConfigBatchStartFingerprint;
    [LCConfigLock() unlock];
    if (!epochMatches) {
        return NO;
    }
    if (inBatch) {
        // Not unconditional: only work captured under the
        // config the batch STARTED from may ride through it.
        // Work captured under a transient mid-batch config
        // (or an older one) is invalid now, not at batch end.
        return [fingerprint isEqualToString:batchStart ?: @""];
    }
    if (![fingerprint isEqualToString:
             LCCurrentConfigFingerprint()]) {
        return NO;
    }
    // Re-check the epoch after the (lock-free) fingerprint
    // read: a change-and-change-back in between still aborts.
    return epoch == LCCurrentConfigEpoch();
}
/// Register an in-flight request for config-change
/// cancellation. Returns an opaque token for unregistering.
/// A request already invalid at registration is cancelled
/// immediately (config changed between start and register).
static id LCRegisterActiveRequest(BOOL (^valid)(void),
                                  void (^cancel)(void)) {
    id token = [NSObject new];
    [LCConfigLock() lock];
    if (!LCActiveRequests) {
        LCActiveRequests = [NSMutableArray array];
    }
    [LCActiveRequests addObject:@{
        @"token": token,
        @"valid": [valid copy],
        @"cancel": [cancel copy],
    }];
    [LCConfigLock() unlock];
    if (!valid()) {
        cancel();
    }
    return token;
}
static void LCUnregisterActiveRequest(id token) {
    [LCConfigLock() lock];
    for (NSUInteger i = 0; i < LCActiveRequests.count; i++) {
        if (LCActiveRequests[i][@"token"] == token) {
            [LCActiveRequests removeObjectAtIndex:i];
            break;
        }
    }
    [LCConfigLock() unlock];
}
/// Effective config changed through a setter: bump the epoch,
/// clear alert coalescing, cancel now-invalid requests.
/// Inside a batch, only mark dirty; the outermost End decides
/// by comparing fingerprints.
static void LCConfigDidChange(void) {
    // Any effective-config change (including one still
    // inside a batch, before the epoch decision) drops the
    // memoized API key: the next read re-reads the Keychain
    // under the new provider/origin/store identity.
    LCInvalidateAPIKeyMemo();
    [LCConfigLock() lock];
    if (LCConfigBatchDepth > 0) {
        LCConfigBatchDirty = YES;
        [LCConfigLock() unlock];
        return;
    }
    LCConfigEpoch++;
    NSArray<NSDictionary *> *entries = [LCActiveRequests copy];
    [LCConfigLock() unlock];
    LCUpdaterTranslationClearFailureAlertState();
    for (NSDictionary *entry in entries) {
        BOOL (^valid)(void) = entry[@"valid"];
        void (^cancel)(void) = entry[@"cancel"];
        if (!valid()) {
            cancel();
        }
    }
}
void LCUpdaterTranslationBeginConfigBatch(void) {
    NSString *fingerprint = LCCurrentConfigFingerprint();
    NSString *fetchFingerprint = LCCurrentFetchFingerprint();
    [LCConfigLock() lock];
    if (LCConfigBatchDepth == 0) {
        LCConfigBatchStartFingerprint = fingerprint;
        LCConfigBatchStartFetchFingerprint = fetchFingerprint;
        LCConfigBatchDirty = NO;
        LCConfigBatchGeneration++;
    }
    LCConfigBatchDepth++;
    [LCConfigLock() unlock];
}
void LCUpdaterTranslationEndConfigBatch(void) {
    [LCConfigLock() lock];
    if (LCConfigBatchDepth == 0) {
        [LCConfigLock() unlock];
        return;
    }
    LCConfigBatchDepth--;
    if (LCConfigBatchDepth > 0) {
        [LCConfigLock() unlock];
        return;
    }
    NSString *start = LCConfigBatchStartFingerprint;
    LCConfigBatchDirty = NO;
    LCConfigBatchStartFingerprint = nil;
    LCConfigBatchStartFetchFingerprint = nil;
    LCConfigBatchGeneration++;
    [LCConfigLock() unlock];
    // A collect that restored the original provider (or an
    // apply that rewrote identical values) changed nothing
    // effective: no epoch bump, no cancellation, alert
    // coalescing untouched. The fingerprint compare is the
    // gate, NOT the dirty flag: direct defaults writes inside
    // the batch (model/base written without a setter, e.g.
    // sync apply) never set dirty, and gating on it left the
    // epoch unbumped under a changed effective config.
    if (![start isEqualToString:LCCurrentConfigFingerprint()]) {
        LCConfigDidChange();
    }
    // Batch settled (epoch bumped iff the config actually
    // changed): run deferred starts outside the lock. Each
    // re-validates before sending. A start that itself
    // opens a new batch re-defers into the queue and is
    // drained by that batch's end, not here.
    for (;;) {
        [LCConfigLock() lock];
        if (LCConfigBatchDepth > 0 ||
            !LCDeferredConfigStarts.count) {
            [LCConfigLock() unlock];
            break;
        }
        NSArray<void (^)(void)> *starts =
            [LCDeferredConfigStarts copy];
        [LCDeferredConfigStarts removeAllObjects];
        [LCConfigLock() unlock];
        for (void (^deferredStart)(void) in starts) {
            deferredStart();
        }
    }
}

/// HTTP status from a leading "HTTP <code>" failure prefix,
/// or 0 when the message carries none (200 error bodies,
/// localized network errors). The code must be a whole
/// token: "HTTP 4010" is not a 401.
static NSInteger LCFailureHTTPStatus(NSString *errorMessage) {
    if (![errorMessage hasPrefix:@"HTTP "]) {
        return 0;
    }
    NSString *rest = [errorMessage substringFromIndex:5];
    NSUInteger digits = 0;
    while (digits < rest.length) {
        unichar c = [rest characterAtIndex:digits];
        if (c < '0' || c > '9') {
            break;
        }
        digits++;
    }
    if (digits != 3) {
        return 0;
    }
    return [rest substringToIndex:3].integerValue;
}

/// Content verdicts: this row's text was refused or too
/// long. Per-text, never per-config — they must be judged
/// before parameter-shape wording, because gateways phrase
/// them with shape vocabulary ("HTTP 400: invalid argument:
/// input too long for context length", "max_tokens …
/// maximum context length exceeded") and classifying those
/// permanent silenced every other row for the cooldown.
/// True account needles (quota, invalid key, balance) still
/// win: they are checked before this in Classify.
static BOOL LCIsContentFailureText(NSString *lower) {
    for (NSString *needle in @[
             @"content_filter", @"content filter",
             @"content policy", @"content_policy",
             @"moderation", @"refusal",
             @"input too long", @"prompt too long",
             @"input length", @"context length",
             @"context window", @"maximum context",
             @"too many tokens", @"request too large",
             @"payload too large"]) {
        if ([lower containsString:needle]) {
            return YES;
        }
    }
    return NO;
}

LCUpdaterTranslationFailureClass
LCUpdaterTranslationFailureClassify(NSString *errorMessage) {
    if (!errorMessage.length) {
        return LCUpdaterTranslationFailureClassNone;
    }
    NSInteger status = LCFailureHTTPStatus(errorMessage);
    // 401/402 are account errors whatever the detail says.
    // 403 is not: a plain forbidden (WAF, load balancer,
    // geo block) must not trip the breaker, so it needs
    // account wording below. 429 is a rate limit unless
    // the body says the quota/balance is actually gone
    // (OpenAI reports insufficient_quota as 429), which
    // the account phrases below catch first.
    if (status == 401 || status == 402) {
        return LCUpdaterTranslationFailureClassAccount;
    }
    // 404/405 are permanent config errors for this
    // endpoint (wrong base path / method not allowed on
    // it): every row fails identically, and the parameter
    // downgrade only runs on 400/422, so no downgrade path
    // is lost by tripping here. Bare NOT_FOUND /
    // does-not-exist wording on a 404 trips for the same
    // reason; the same wording in a 200 body (no status)
    // still needs the model context below.
    if (status == 404 || status == 405) {
        return LCUpdaterTranslationFailureClassAccount;
    }
    // Phrase needles only. Bare "balance" matched "load
    // balancer", bare "insufficient" matched "insufficient
    // capacity", bare "billing"/"quota" matched unrelated
    // service errors — each false positive silenced
    // translation for the whole cooldown.
    NSString *lower = errorMessage.lowercaseString;
    for (NSString *needle in @[
             @"insufficient balance", @"insufficient_quota",
             @"insufficient quota", @"insufficient funds",
             @"insufficient credit", @"insufficient credits",
             @"quota exceeded", @"quota_exceeded",
             @"exceeded your current quota", @"quota exhausted",
             @"out of quota", @"out of credit", @"out of credits",
             @"no credits", @"credits exhausted",
             @"credit exhausted", @"payment required",
             @"invalid api key", @"invalid_api_key",
             @"invalid api-key", @"incorrect api key",
             @"incorrect_api_key", @"api key is invalid",
             // Gemini (custom endpoint): HTTP 400 "API key not
             // valid. Please pass a valid API key." with
             // status API_KEY_INVALID — neither matched the
             // needles above, so every row retried the dead
             // key instead of tripping the breaker (#38).
             @"api key not valid", @"api_key_invalid",
             @"api key invalid", @"invalid authentication",
             // Anthropic: "Your credit balance is too low to
             // access the Anthropic API." — no needle above
             // matched, so a dead balance re-failed per row.
             @"balance is too low",
             // Google 403 status PERMISSION_DENIED (key lacks
             // access to the model/API): permanent for this
             // config, unlike a bare WAF/geo 403, which still
             // carries no account wording and does not trip.
             @"permission_denied",
             @"unauthorized", @"account_deactivated",
             @"deactivated account", @"account suspended",
             @"account has been suspended", @"suspended account",
             @"api key expired", @"expired api key",
             @"key expired", @"token expired",
             @"subscription expired", @"account expired",
             @"余额不足", @"余额已用完", @"余额耗尽",
             @"额度不足", @"额度已用完", @"额度耗尽",
             @"欠费", @"请充值"]) {
        if ([lower containsString:needle]) {
            return LCUpdaterTranslationFailureClassAccount;
        }
    }
    // Content verdicts outrank shape wording (see
    // LCIsContentFailureText): a context-length 400 that
    // also says "invalid argument" / names max_tokens is
    // this row's text being too long, not a broken config.
    // Model-not-found phrasing is exempt — it is a config
    // verdict even when the gateway mentions context.
    if (LCIsContentFailureText(lower) &&
        ![lower containsString:@"model not found"] &&
        ![lower containsString:@"model_not_found"] &&
        ![lower containsString:@"is not found for api version"]) {
        return LCUpdaterTranslationFailureClassNone;
    }
    // Permanent config errors (wrong model id / invalid
    // argument / bad auth key form) will fail identically
    // for every row: trip the breaker so overview
    // auto-translate fails fast once instead of storming
    // one request per row (#38).
    // Bare @"not_found" / @"invalid_argument" are NOT
    // needles: Google reports an unknown request field as
    // INVALID_ARGUMENT / NOT_FOUND, which the bounded
    // parameter downgrade can fix — tripping the breaker on
    // the bare status silenced translation for the cooldown
    // instead of retrying without the field (#38).
    for (NSString *needle in @[
             @"model not found", @"model_not_found",
             // Gemini: "models/gemini-x is not found for API
             // version v1beta, or is not supported for
             // generateContent" — only "not found", which
             // the model-not-found needle missed. The full
             // phrase stays specific; bare not_found remains
             // a non-needle per the downgrade note above.
             @"is not found for api version",
             @"invalid argument", @"invalid auth key",
             @"invalid_auth_key", @"model is not supported",
             @"unsupported model",
             // Parameter-shape rejections: the chunk path
             // downgrades BEFORE consulting the breaker, so
             // classifying these permanent only takes effect
             // once the downgrade is exhausted or impossible
             // — exactly when every later row would otherwise
             // re-pay the full negotiation. It also gives
             // the stored breaker message the account
             // auto-retry delay/cap instead of none.
             @"unsupported parameter", @"unsupported_parameter",
             @"unknown parameter", @"unrecognized parameter",
             @"unexpected parameter", @"unknown field",
             @"unrecognized field", @"unexpected field",
             @"unknown name", @"cannot find field",
             @"invalid parameter", @"request shape"]) {
        if ([lower containsString:needle]) {
            return LCUpdaterTranslationFailureClassAccount;
        }
    }
    // A named request parameter plus shape wording
    // ("max_tokens is too large", "'temperature' is not
    // supported", "reasoning_effort is not allowed"):
    // parameter-shape rejection, classified permanent for
    // the same reason as the needles above — the chunk
    // path downgrades first, so this only bites once
    // negotiation is exhausted, and it gives the stored
    // breaker message the account auto-retry delay/alert
    // window instead of none. A bare parameter name in
    // prose (no shape wording) does not trip.
    BOOL namesParameter =
        [lower containsString:@"max_tokens"] ||
        [lower containsString:@"max_completion_tokens"] ||
        [lower containsString:@"temperature"] ||
        [lower containsString:@"reasoning_effort"];
    if (namesParameter) {
        for (NSString *needle in @[
                 @"unsupported", @"not supported",
                 @"does not support", @"unknown",
                 @"unrecognized", @"unexpected", @"invalid",
                 @"too large", @"too high", @"greater than",
                 @"exceed", @"maximum", @"at most",
                 @"not allowed", @"upper bound"]) {
            if ([lower containsString:needle]) {
                return LCUpdaterTranslationFailureClassAccount;
            }
        }
    }
    // OpenAI: HTTP 404 "The model `x` does not exist or you
    // do not have access to it." Bare "does not exist" is
    // too broad (any missing resource), so it needs the
    // model context: a 404 naming a model, or the exact
    // "the model … does not exist" phrasing a 200 error
    // body carries without an HTTP status prefix.
    if ([lower containsString:@"does not exist"] &&
        ((status == 404 &&
          [lower containsString:@"model"]) ||
         [lower containsString:@"the model"])) {
        return LCUpdaterTranslationFailureClassAccount;
    }
    if (status == 429) {
        return LCUpdaterTranslationFailureClassRateLimit;
    }
    for (NSString *needle in @[
             @"rate_limit_error", @"rate limit", @"rate_limit",
             @"resource_exhausted", @"too many requests",
             @"请求过于频繁",
             @"请求频繁", @"触发限流", @"限流"]) {
        if ([lower containsString:needle]) {
            return LCUpdaterTranslationFailureClassRateLimit;
        }
    }
    return LCUpdaterTranslationFailureClassNone;
}

BOOL LCUpdaterTranslationFailureIsAccountError(
        NSString *errorMessage) {
    return LCUpdaterTranslationFailureClassify(errorMessage) ==
        LCUpdaterTranslationFailureClassAccount;
}

/// Whether this failure should trip the breaker, given
/// whether a parameter downgrade was already attempted
/// for the chunk. Classified failures always trip. A
/// 422 still failing after a downgrade attempt is a
/// proven permanent config error (422 is a validation
/// verdict on the request shape), and a 400/200-body
/// failure trips only with parameter-shape wording:
/// the old any-wording rule let a content-type 400
/// (content filter, input too long) that happened to
/// land after a downgrade silence every row for the
/// cooldown, though other rows' content would succeed.
/// Content outcomes (filter/safety/refusal, input or
/// context length, truncation/empty/invalid-response)
/// never trip, whatever the status.
BOOL LCUpdaterTranslationFailureShouldTripBreaker(
        NSString *errorMessage, BOOL downgradeAttempted) {
    if (!errorMessage.length) {
        return NO;
    }
    // Content first: shape wording inside a content verdict
    // ("invalid argument: input too long…") must not trip,
    // whatever Classify or the token branch below would say.
    // True account needles still trip via Classify, so only
    // skip when Classify agrees it is not an account error.
    if (LCIsContentFailureText(errorMessage.lowercaseString) &&
        LCUpdaterTranslationFailureClassify(errorMessage) !=
            LCUpdaterTranslationFailureClassAccount) {
        return NO;
    }
    if (LCUpdaterTranslationFailureClassify(errorMessage) !=
        LCUpdaterTranslationFailureClassNone) {
        return YES;
    }
    NSInteger status = LCFailureHTTPStatus(errorMessage);
    if (!downgradeAttempted) {
        // Token value already at the floor the downgrade
        // will not go below: no downgrade was possible,
        // but the rejection is still proven permanent.
        NSString *lower = errorMessage.lowercaseString;
        BOOL tokenTooLarge =
            ([lower containsString:@"max_tokens"] ||
             [lower containsString:@"max_completion_tokens"]) &&
            ([lower containsString:@"too large"] ||
             [lower containsString:@"greater than"] ||
             [lower containsString:@"exceed"] ||
             [lower containsString:@"maximum"] ||
             [lower containsString:@"at most"]);
        return tokenTooLarge &&
            (status == 0 || status == 400 || status == 422);
    }
    if (status != 0 && status != 400 && status != 422) {
        return NO;
    }
    if ([errorMessage isEqualToString:
             @"Translation truncated (output limit reached)"] ||
        [errorMessage isEqualToString:
             LCLocalized(@"Empty translation")] ||
        [errorMessage isEqualToString:
             LCLocalized(@"Invalid response")]) {
        return NO;
    }
    NSString *lower = errorMessage.lowercaseString;
    // Content verdicts are per-text, not per-config: this
    // row's content being refused or too long says
    // nothing about the next row.
    for (NSString *needle in @[
             @"content_filter", @"content filter",
             @"content policy", @"content_policy",
             @"safety", @"moderation", @"refusal",
             @"refused", @"harmful", @"input too long",
             @"prompt too long", @"input length",
             @"context length", @"context window",
             @"maximum context", @"too many tokens",
             @"request too large", @"payload too large"]) {
        if ([lower containsString:needle]) {
            return NO;
        }
    }
    if (status == 422) {
        return YES;
    }
    // 400 / 200 error body: only parameter-shape wording
    // proves the config, not the content, is the problem.
    for (NSString *needle in @[
             @"parameter", @"max_tokens",
             @"max_completion_tokens", @"temperature",
             @"reasoning_effort", @"unknown field",
             @"unrecognized field", @"unexpected field",
             @"extra fields", @"additional properties",
             @"request shape", @"invalid argument",
             @"unsupported", @"not supported",
             @"does not support"]) {
        if ([lower containsString:needle]) {
            return YES;
        }
    }
    return NO;
}

/// Retry-After header value as a delay in seconds: a
/// non-negative integer, or an HTTP-date relative to
/// `now`. 0 when absent/unparseable/past; clamped to one
/// hour so a hostile/broken gateway cannot silence
/// translation for a day. The breaker cooldown and the
/// auto-retry delay both honour it (see the marker the
/// chunk path appends to the failure message).
NSTimeInterval LCUpdaterTranslationRetryAfterDelay(
        NSString *headerValue, NSDate *now) {
    NSString *value = [headerValue
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!value.length) {
        return 0;
    }
    NSScanner *scanner = [NSScanner scannerWithString:value];
    double seconds = 0;
    if ([scanner scanDouble:&seconds] && scanner.isAtEnd) {
        if (seconds <= 0) {
            return 0;
        }
        return MIN((NSTimeInterval)seconds, 3600);
    }
    // Created per call: NSDateFormatter is not
    // thread-safe and chunk completions run concurrently;
    // a 429 with an HTTP-date is rare enough to pay it.
    // All three HTTP-date forms (IMF-fixdate, RFC 850,
    // asctime): gateways in the wild emit each.
    NSDate *date = nil;
    for (NSString *format in @[
             @"EEE, dd MMM yyyy HH:mm:ss zzz",
             @"EEEE, dd-MMM-yy HH:mm:ss zzz",
             @"EEE MMM d HH:mm:ss yyyy",
         ]) {
        NSDateFormatter *formatter =
            [[NSDateFormatter alloc] init];
        formatter.locale = [NSLocale
            localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.timeZone =
            [NSTimeZone timeZoneWithAbbreviation:@"GMT"];
        formatter.dateFormat = format;
        date = [formatter dateFromString:value];
        if (date) {
            break;
        }
    }
    if (!date) {
        return 0;
    }
    NSTimeInterval delay =
        [date timeIntervalSinceDate:now ?: [NSDate date]];
    if (delay <= 0) {
        return 0;
    }
    return MIN(delay, 3600);
}

/// "(Retry-After: Ns)" marker value in a failure message,
/// or -1 when absent. The chunk path appends it when the provider
/// sent the header, so the stored breaker message and
/// the UI auto-retry delay (which only see the message)
/// wait the provider's interval instead of the fixed
/// 60 seconds. Clamped like the header parse: provider
/// text spoofing the marker can only delay its own
/// auto-retry, bounded.
static NSTimeInterval LCRetryAfterMarkerDelay(
        NSString *errorMessage) {
    NSRange marker = [errorMessage
        rangeOfString:@"(Retry-After: "
              options:NSBackwardsSearch];
    if (marker.location == NSNotFound) {
        return -1;
    }
    NSString *rest = [errorMessage
        substringFromIndex:marker.location + marker.length];
    NSScanner *scanner = [NSScanner scannerWithString:rest];
    double seconds = 0;
    if (![scanner scanDouble:&seconds] || seconds < 0) {
        return -1;
    }
    return MIN((NSTimeInterval)seconds, 3600);
}

/// Normalized alert fingerprint: lowercase, volatile detail
/// (request/trace ids, UUIDs, long hex/alphanumeric tokens,
/// numbers such as balances and retry delays) removed, so
/// the same failure with a fresh request id coalesces.
/// The HTTP status is kept for unclassified errors, where
/// it is the main distinguishing detail.
static NSString *LCFailureAlertKey(NSString *errorMessage) {
    LCUpdaterTranslationFailureClass failureClass =
        LCUpdaterTranslationFailureClassify(errorMessage);
    NSString *normalized = errorMessage.lowercaseString;
    NSArray<NSString *> *patterns = @[
        @"(request|trace|correlation)[_-]?id\\s*[:=]?\\s*\\S+",
        @"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}",
        @"\\b[0-9a-f]{12,}\\b",
        @"\\b(?=[a-z0-9]*[0-9])[a-z0-9]{12,}\\b",
        @"[0-9]+(\\.[0-9]+)?",
        @"\\s+",
    ];
    NSArray<NSString *> *replacements =
        @[@"id", @"#", @"#", @"#", @"#", @" "];
    for (NSUInteger i = 0; i < patterns.count; i++) {
        NSRegularExpression *regex = [NSRegularExpression
            regularExpressionWithPattern:patterns[i]
                                 options:0 error:nil];
        normalized = [regex
            stringByReplacingMatchesInString:normalized
                                     options:0
                                       range:NSMakeRange(0, normalized.length)
                                withTemplate:replacements[i]];
    }
    normalized = [normalized stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSInteger status = LCFailureHTTPStatus(errorMessage);
    NSString *className =
        failureClass == LCUpdaterTranslationFailureClassAccount
            ? @"account"
            : (failureClass ==
                       LCUpdaterTranslationFailureClassRateLimit
                   ? @"rate-limit"
                   : [NSString stringWithFormat:@"other-%ld",
                                                (long)status]);
    // Config fingerprint (provider/base/model/key hash, the
    // same material the breaker keys on): a config change
    // through the setters already clears the state, but a
    // backup restore writes the defaults directly without
    // clearing, and a failure under the new config must not
    // stay suppressed by an alert consumed under the old.
    NSString *fingerprint = LCCurrentConfigFingerprint();
    return [NSString stringWithFormat:@"%@|%@|%@",
                                      className, fingerprint,
                                      normalized];
}

BOOL LCUpdaterTranslationConsumeFailureAlert(
        NSString *errorMessage, NSDate **token) {
    if (token) { *token = nil; }
    if (!errorMessage.length) {
        return NO;
    }
    LCUpdaterTranslationFailureClass failureClass =
        LCUpdaterTranslationFailureClassify(errorMessage);
    NSTimeInterval window =
        failureClass == LCUpdaterTranslationFailureClassAccount
            ? kAccountErrorCooldown
            : (failureClass ==
                       LCUpdaterTranslationFailureClassRateLimit
                   ? kRateLimitCooldown
                   : kFailureAlertWindow);
    NSString *key = LCFailureAlertKey(errorMessage);
    NSDate *now = [NSDate date];
    [LCTranslationFailureLock() lock];
    if (!LCRecentFailureAlerts) {
        LCRecentFailureAlerts = [NSMutableDictionary dictionary];
    }
    // Prune entries older than the longest window; they can
    // never suppress an alert again.
    NSMutableArray<NSString *> *expired = [NSMutableArray array];
    for (NSString *storedKey in LCRecentFailureAlerts) {
        if ([now timeIntervalSinceDate:
                LCRecentFailureAlerts[storedKey]] >=
            kAccountErrorCooldown) {
            [expired addObject:storedKey];
        }
    }
    [LCRecentFailureAlerts removeObjectsForKeys:expired];
    NSDate *lastAlertAt = LCRecentFailureAlerts[key];
    BOOL present = !lastAlertAt ||
        [now timeIntervalSinceDate:lastAlertAt] >= window;
    if (present) {
        LCRecentFailureAlerts[key] = now;
        // Bound the dictionary: drop oldest first.
        while (LCRecentFailureAlerts.count >
               kMaxRecentFailureAlerts) {
            NSString *oldestKey = nil;
            NSDate *oldestDate = nil;
            for (NSString *storedKey in LCRecentFailureAlerts) {
                NSDate *date = LCRecentFailureAlerts[storedKey];
                if (!oldestDate ||
                    [date compare:oldestDate] ==
                        NSOrderedAscending) {
                    oldestKey = storedKey;
                    oldestDate = date;
                }
            }
            if (!oldestKey) {
                break;
            }
            [LCRecentFailureAlerts removeObjectForKey:oldestKey];
        }
    }
    if (present && token) { *token = now; }
    [LCTranslationFailureLock() unlock];
    return present;
}

void LCUpdaterTranslationClearFailureAlertState(void) {
    [LCTranslationFailureLock() lock];
    [LCRecentFailureAlerts removeAllObjects];
    LCQueueFullStreak = 0;
    LCQueueFullStreakAt = nil;
    [LCTranslationFailureLock() unlock];
}

void LCUpdaterTranslationReleaseFailureAlert(
        NSString *errorMessage, NSDate *token) {
    if (!errorMessage.length || !token) {
        return;
    }
    // Roll back one consumed alert (the presentation was
    // dropped before it ever showed): only this failure's
    // key, and only while the stored entry is still the
    // one the token came from. A stale rollback — entry
    // expired/cleared and a newer failure consumed a fresh
    // entry meanwhile — must not delete the newer entry
    // and re-arm the alert for rows still failing.
    NSString *key = LCFailureAlertKey(errorMessage);
    [LCTranslationFailureLock() lock];
    if ([LCRecentFailureAlerts[key] isEqualToDate:token]) {
        [LCRecentFailureAlerts removeObjectForKey:key];
    }
    [LCTranslationFailureLock() unlock];
}

static BOOL LCIsQueueFullFailure(NSString *errorMessage);

BOOL LCUpdaterTranslationFailureAllowsAutoRetry(
        NSString *errorMessage) {
    if (!errorMessage.length) {
        return NO;
    }
    if (LCUpdaterTranslationFailureClassify(errorMessage) !=
        LCUpdaterTranslationFailureClassNone) {
        return YES;
    }
    // Queue-full is a local gate rejection, not a provider
    // verdict. Match the English key, the current localized
    // rendering, and the Chinese rendering, so a language
    // switch mid-flight does not lose the retry.
    // Config changed mid-flight: the row may re-auto under
    // the new config (the delay below keeps a settings
    // flurry from looping it).
    if ([errorMessage isEqualToString:
             @"Translation configuration changed"] ||
        [errorMessage isEqualToString:LCLocalized(
            @"Translation configuration changed")] ||
        [errorMessage isEqualToString:@"翻译配置已变更"]) {
        return YES;
    }
    return LCIsQueueFullFailure(errorMessage);
}

static BOOL LCIsQueueFullFailure(NSString *errorMessage) {
    return [errorMessage isEqualToString:
                @"Translation queue is full, try again later"] ||
        [errorMessage isEqualToString:LCLocalized(
            @"Translation queue is full, try again later")] ||
        [errorMessage isEqualToString:@"翻译队列已满，请稍后重试"];
}

/// Queue-full re-auto delay for the Nth consecutive
/// queue-full arming (0-based): 5s doubling to a 60s cap.
/// Queue-full/config-changed armings are deliberately not
/// count-capped (a long queue legitimately drains over
/// minutes, and burning the row would lose its
/// translation), but a fixed 5s wakeup per row against a
/// black-holed gateway was unbounded main-thread churn;
/// backoff bounds the rate without burning rows, and
/// staggers a page of queued rows instead of waking them
/// in lockstep.
NSTimeInterval LCUpdaterTranslationQueueFullAutoRetryDelay(
        NSUInteger consecutiveQueueFull) {
    NSTimeInterval delay = 5;
    for (NSUInteger i = 0;
         i < consecutiveQueueFull && delay < 60; i++) {
        delay = MIN(delay * 2, 60);
    }
    return delay;
}

NSTimeInterval LCUpdaterTranslationAutoRetryDelay(
        NSString *errorMessage) {
    if (!LCUpdaterTranslationFailureAllowsAutoRetry(errorMessage)) {
        return 0;
    }
    // Queue-full drains in seconds (config-changed likewise:
    // re-auto under the new config). A breaker-class failure
    // must wait out the FULL cooldown for its class: the old
    // flat 30s fired inside the 300s account / 60s rate-limit
    // cooldown, the wakeup re-auto failed fast against the
    // still-open breaker, and that rejection re-armed another
    // 30s wakeup — a reload loop for the whole cooldown
    // (#38). +1s so the wakeup lands after expiry, not on it.
    // A manual retry / config fix is not gated by this stamp.
    switch (LCUpdaterTranslationFailureClassify(errorMessage)) {
        case LCUpdaterTranslationFailureClassAccount:
            return kAccountErrorCooldown + 1;
        case LCUpdaterTranslationFailureClassRateLimit: {
            // Provider Retry-After (marker in the message)
            // replaces the fixed cooldown, shorter or
            // longer: waking at 61s against a 1-hour
            // Retry-After only burned the auto-retry cap
            // on fail-fast breaker rejections.
            NSTimeInterval retryAfter =
                LCRetryAfterMarkerDelay(errorMessage);
            return (retryAfter >= 0 ? retryAfter
                                    : kRateLimitCooldown) + 1;
        }
        case LCUpdaterTranslationFailureClassNone:
        default:
            break;
    }
    if (LCIsQueueFullFailure(errorMessage)) {
        NSDate *now = [NSDate date];
        [LCTranslationFailureLock() lock];
        if (!LCQueueFullStreakAt ||
            [now timeIntervalSinceDate:LCQueueFullStreakAt] >
                120) {
            LCQueueFullStreak = 0;
        }
        NSTimeInterval delay =
            LCUpdaterTranslationQueueFullAutoRetryDelay(
                LCQueueFullStreak);
        LCQueueFullStreak++;
        LCQueueFullStreakAt = now;
        [LCTranslationFailureLock() unlock];
        return delay;
    }
    // Config-changed: re-auto promptly under the new
    // config; the loop risk there is user-driven.
    return 5;
}

NSUInteger LCUpdaterTranslationMaxBreakerAutoRetries(void) {
    return 2;
}

BOOL LCUpdaterTranslationAutoRetryCapAllows(
        NSString *errorMessage,
        NSUInteger breakerRetriesUsed) {
    if (!LCUpdaterTranslationFailureAllowsAutoRetry(
            errorMessage)) {
        return NO;
    }
    if (LCUpdaterTranslationFailureClassify(errorMessage) ==
        LCUpdaterTranslationFailureClassNone) {
        // Queue-full / config-changed: a local gate or a
        // config the user just fixed, never a breaker
        // verdict — re-auto stays possible at any count.
        return YES;
    }
    return breakerRetriesUsed <
        LCUpdaterTranslationMaxBreakerAutoRetries();
}

NSString *LCUpdaterTranslationAutoRetryKey(
        NSString *configFingerprint, NSString *text) {
    // Cache-key hashing (length-prefixed, UTF-16LE) with a
    // domain tag in the origin field: distinct texts and
    // fingerprints never collide, and the key carries no
    // source text.
    return LCUpdaterTranslationCacheKey(
        text ?: @"", configFingerprint ?: @"",
        @"auto-retry", nil, nil);
}

/// Stored breaker message when the breaker is open for this
/// config fingerprint, else nil (expired breakers clear).
static NSString *LCAccountBreakerMessageFor(NSString *fingerprint) {
    if (!fingerprint) {
        return nil;
    }
    [LCTranslationFailureLock() lock];
    NSString *message = nil;
    NSDictionary *entry = LCAccountBreakers[fingerprint];
    NSDate *until = entry[@"until"];
    if (entry && until &&
        [[NSDate date] compare:until] == NSOrderedAscending) {
        message = entry[@"message"];
    } else if (entry) {
        [LCAccountBreakers removeObjectForKey:fingerprint];
    }
    [LCTranslationFailureLock() unlock];
    return message;
}

static void LCTripAccountBreaker(NSString *fingerprint,
                                 NSString *message,
                                 NSTimeInterval retryAfter) {
    if (!fingerprint || !message.length) {
        return;
    }
    LCUpdaterTranslationFailureClass failureClass =
        LCUpdaterTranslationFailureClassify(message);
    NSTimeInterval cooldown =
        failureClass == LCUpdaterTranslationFailureClassRateLimit
            ? (retryAfter >= 0
                   ? MIN(retryAfter, 3600)
                   : kRateLimitCooldown)
            : kAccountErrorCooldown;
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:cooldown];
    [LCTranslationFailureLock() lock];
    if (!LCAccountBreakers) {
        LCAccountBreakers = [NSMutableDictionary dictionary];
    }
    NSDictionary *existing = LCAccountBreakers[fingerprint];
    NSDate *existingUntil = existing[@"until"];
    BOOL sameOpenBreaker = existing && existingUntil &&
        [[NSDate date] compare:existingUntil] ==
            NSOrderedAscending;
    if (sameOpenBreaker) {
        // Extend only, never downgrade: a rate-limit trip
        // landing inside an open account breaker must not
        // replace the 5-minute account cooldown (and its
        // message) with a 60-second one, or requests resume
        // against a dead account after a minute. An account
        // trip inside a rate-limit breaker upgrades both.
        NSDate *mergedUntil =
            [until compare:existingUntil] == NSOrderedDescending
                ? until : existingUntil;
        BOOL existingIsAccount =
            LCUpdaterTranslationFailureClassify(
                existing[@"message"]) ==
            LCUpdaterTranslationFailureClassAccount;
        NSString *mergedMessage =
            (!existingIsAccount ||
             failureClass ==
                 LCUpdaterTranslationFailureClassAccount)
                ? message : existing[@"message"];
        LCAccountBreakers[fingerprint] = @{
            @"message": [mergedMessage copy],
            @"until": mergedUntil,
            // Latest trip wins for the success-clear gate: an
            // in-flight chunk that started before this trip
            // must not clear the verdict it predates.
            @"trippedAt": [NSDate date],
        };
    } else {
        // Bound the dict: expired first, then soonest expiry.
        NSDate *now = [NSDate date];
        for (NSString *key in [LCAccountBreakers.allKeys copy]) {
            NSDate *entryUntil = LCAccountBreakers[key][@"until"];
            if (!entryUntil ||
                [now compare:entryUntil] != NSOrderedAscending) {
                [LCAccountBreakers removeObjectForKey:key];
            }
        }
        while (LCAccountBreakers.count >= kMaxAccountBreakers) {
            NSString *soonestKey = nil;
            NSDate *soonestUntil = nil;
            for (NSString *key in LCAccountBreakers) {
                NSDate *entryUntil =
                    LCAccountBreakers[key][@"until"];
                if (!soonestUntil ||
                    [entryUntil compare:soonestUntil] ==
                        NSOrderedAscending) {
                    soonestKey = key;
                    soonestUntil = entryUntil;
                }
            }
            if (!soonestKey) {
                break;
            }
            [LCAccountBreakers removeObjectForKey:soonestKey];
        }
        LCAccountBreakers[fingerprint] = @{
            @"message": [message copy],
            @"until": until,
            @"trippedAt": [NSDate date],
        };
    }
    [LCTranslationFailureLock() unlock];
}

BOOL LCUpdaterTranslationBreakerSuccessClears(
        NSDate *trippedAt, NSDate *chunkStartedAt) {
    if (!trippedAt) {
        return YES;
    }
    return chunkStartedAt &&
        [trippedAt compare:chunkStartedAt] !=
            NSOrderedDescending;
}

/// Clear the breaker after a chunk success — but only when
/// the open breaker tripped at or before that chunk started.
/// A success from a chunk already in flight when a concurrent
/// chunk tripped the breaker is stale evidence: clearing on
/// it re-armed requests against the dead account/rate limit
/// the newer failure had just proven.
static void LCClearAccountBreaker(NSString *fingerprint,
                                  NSDate *chunkStartedAt) {
    if (!fingerprint) {
        return;
    }
    [LCTranslationFailureLock() lock];
    // A success proves the queue is draining.
    LCQueueFullStreak = 0;
    LCQueueFullStreakAt = nil;
    NSDate *trippedAt =
        LCAccountBreakers[fingerprint][@"trippedAt"];
    if (LCUpdaterTranslationBreakerSuccessClears(
            trippedAt, chunkStartedAt)) {
        [LCAccountBreakers removeObjectForKey:fingerprint];
    }
    [LCTranslationFailureLock() unlock];
}

static NSString *LCTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

/// Replace unpaired surrogates with U+FFFD. Release notes
/// from a source feed can carry a lone surrogate (broken
/// JSON escape, truncated UTF-16): such a string has no
/// UTF-8 encoding, so JSON serialization of the request
/// body fails (nil HTTPBody) and the cache-key material
/// hashed empty. Valid surrogate pairs pass through
/// untouched; well-formed text is returned as-is.
static NSString *LCSanitizedText(NSString *text) {
    if (!text.length) {
        return text;
    }
    NSUInteger length = text.length;
    unichar *units = malloc(length * sizeof(unichar));
    if (!units) {
        return text;
    }
    [text getCharacters:units range:NSMakeRange(0, length)];
    BOOL changed = NO;
    for (NSUInteger i = 0; i < length; i++) {
        unichar c = units[i];
        if (c >= 0xD800 && c <= 0xDBFF) {
            if (i + 1 < length &&
                units[i + 1] >= 0xDC00 && units[i + 1] <= 0xDFFF) {
                i++; // valid pair
            } else {
                units[i] = 0xFFFD;
                changed = YES;
            }
        } else if (c >= 0xDC00 && c <= 0xDFFF) {
            units[i] = 0xFFFD;
            changed = YES;
        }
    }
    NSString *result = changed
        ? [NSString stringWithCharacters:units length:length]
        : text;
    free(units);
    return result;
}

BOOL LCUpdaterTranslationEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kEnabledKey];
}

void LCUpdaterSetTranslationEnabled(BOOL enabled) {
    BOOL wasEnabled = LCUpdaterTranslationEnabled();
    [[NSUserDefaults standardUserDefaults] setBool:enabled
                                            forKey:kEnabledKey];
    if (enabled != wasEnabled) {
        // Disabling aborts queued/sequential chunks and
        // cancels in-flight requests (validity requires
        // enabled); re-enabling does not resurrect them.
        LCConfigDidChange();
    }
}

#pragma mark - Providers

/// Provider table: id -> base URL / default model / display
/// name key. UI order is LCUpdaterTranslationProviders().
/// Adding a preset is one row here plus its storage keys.
static NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *
LCProviderTable(void) {
    static NSDictionary *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = @{
            @"deepseek": @{@"base": @"https://api.deepseek.com",
                           @"model": @"deepseek-chat",
                           @"name": @"DeepSeek"},
            @"openai": @{@"base": kOpenAIBaseURL,
                         @"model": @"gpt-4o-mini",
                         @"name": @"OpenAI"},
            @"qwen": @{@"base": @"https://dashscope.aliyuncs.com/compatible-mode/v1",
                       @"model": @"qwen-turbo",
                       @"name": @"Qwen"},
            @"custom": @{@"name": @"Custom"},
        };
    });
    return table;
}

NSArray<NSString *> *LCUpdaterTranslationProviders(void) {
    return @[@"deepseek", @"openai", @"qwen", @"custom"];
}

NSString *LCUpdaterTranslationProviderDisplayNameKey(NSString *provider) {
    return LCProviderTable()[provider ?: @""][@"name"] ?: @"Custom";
}

static BOOL LCIsPresetProvider(NSString *provider) {
    return LCProviderTable()[provider ?: @""][@"base"] != nil;
}

/// Validate a provider value from defaults/UI: known values pass
/// (lowercased), anything else becomes custom — never a preset
/// whose host a restored config could pair with a foreign key.
static NSString *LCValidatedProvider(NSString *provider) {
    NSString *normalized = LCTrimmed(provider).lowercaseString;
    if (LCIsPresetProvider(normalized) ||
        [normalized isEqualToString:@"custom"]) {
        return normalized;
    }
    return @"custom";
}

NSString *LCUpdaterTranslationProviderBaseURL(NSString *provider) {
    return LCProviderTable()[provider ?: @""][@"base"];
}

static NSString *LCDefaultModelForProvider(NSString *provider) {
    return LCProviderTable()[provider ?: @""][@"model"];
}

#pragma mark - Base URL validation

/// Parse and validate a base URL string: http/https, a host, and
/// no userinfo, query, or fragment (credentials or parameters in
/// the base would leak/redirect the Authorization header).
static NSURL *LCValidatedBaseURL(NSString *baseURL) {
    NSString *base = LCTrimmed(baseURL);
    if (!base ||
        [base rangeOfCharacterFromSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        return nil;
    }
    NSURL *url = [NSURL URLWithString:base];
    NSString *scheme = url.scheme.lowercaseString;
    BOOL loopback = [url.host.lowercaseString isEqualToString:@"localhost"] || [url.host isEqualToString:@"127.0.0.1"] || [url.host isEqualToString:@"::1"];
    if (!url || !([scheme isEqualToString:@"https"] || ([scheme isEqualToString:@"http"] && loopback)) ||
        !url.host.length || url.user.length || url.password.length ||
        url.query.length || url.fragment.length) {
        return nil;
    }
    return url;
}

static NSString *LCStripTrailingSlashes(NSString *value) {
    while ([value hasSuffix:@"/"]) {
        value = [value substringToIndex:value.length - 1];
    }
    return value;
}

/// Base-URL equality ignoring trailing slashes and scheme/host
/// case (path stays case-sensitive).
static BOOL LCBaseURLsEqual(NSString *a, NSString *b) {
    NSURL *urlA = LCValidatedBaseURL(a);
    NSURL *urlB = LCValidatedBaseURL(b);
    if (!urlA || !urlB) {
        return NO;
    }
    return [urlA.scheme.lowercaseString isEqualToString:urlB.scheme.lowercaseString] &&
           [urlA.host.lowercaseString isEqualToString:urlB.host.lowercaseString] &&
           ((urlA.port == nil && urlB.port == nil) ||
            [urlA.port isEqual:urlB.port]) &&
           [LCStripTrailingSlashes(urlA.path ?: @"")
               isEqualToString:LCStripTrailingSlashes(urlB.path ?: @"")];
}

NSString *LCUpdaterTranslationOriginForBaseURL(NSString *baseURL) {
    NSURL *url = LCValidatedBaseURL(baseURL);
    if (!url) {
        return nil;
    }
    NSString *scheme = url.scheme.lowercaseString;
    NSNumber *port = url.port ?:
        ([scheme isEqualToString:@"https"] ? @443 : @80);
    // percentEncodedPath keeps %2F distinct from a real separator,
    // so an encoded path cannot alias the bound plain path.
    NSString *path = LCStripTrailingSlashes(
        [NSURLComponents componentsWithURL:url
                 resolvingAgainstBaseURL:NO].percentEncodedPath ?: @"");
    return [NSString stringWithFormat:@"%@://%@:%@%@",
        scheme, url.host.lowercaseString, port, path];
}

NSString *LCUpdaterTranslationAuthoritativeKeyStore(NSString *marker,
                                                    BOOL fallbackPresent) {
    if ([marker isEqualToString:@"keychain"] ||
        [marker isEqualToString:@"fallback"]) {
        return marker;
    }
    // No marker: a fallback copy only exists when the last write
    // failed to reach the Keychain, so it is newer than any
    // Keychain item left behind by an earlier save.
    return fallbackPresent ? @"fallback" : @"keychain";
}

/// Provider derivation from already-read stored values, so
/// a config snapshot derives provider + base from ONE pair
/// of defaults reads instead of re-reading each in turn.
static NSString *LCProviderFromStoredValues(NSString *saved,
                                            NSString *storedBase) {
    if (saved) {
        return LCValidatedProvider(saved);
    }
    // Nothing stored (pre-provider build or fresh install): derive
    // from a stored base if there is one, else default to openai.
    if (!storedBase) {
        return @"openai";
    }
    for (NSString *provider in @[@"openai", @"deepseek", @"qwen"]) {
        if (LCBaseURLsEqual(storedBase,
                            LCUpdaterTranslationProviderBaseURL(provider))) {
            return provider;
        }
    }
    return @"custom";
}

NSString *LCUpdaterTranslationProvider(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    return LCProviderFromStoredValues(
        LCTrimmed([defaults stringForKey:kProviderKey]),
        LCTrimmed([defaults stringForKey:kBaseURLKey]));
}

/// Effective base URL for an already-derived provider and
/// already-read stored base (snapshot twin of
/// LCUpdaterTranslationBaseURL).
static NSString *LCBaseURLForProvider(NSString *provider,
                                      NSString *storedBase) {
    NSString *preset = LCUpdaterTranslationProviderBaseURL(provider);
    if (preset) {
        return preset; // stored base is ignored for presets
    }
    // Custom: only the explicitly stored base, and only if valid.
    // Empty/invalid means no endpoint — never another host.
    return LCValidatedBaseURL(storedBase) ? storedBase : nil;
}

void LCUpdaterTranslationSetProvider(NSString *provider) {
    // Only the selection changes. The stored custom base is left
    // untouched: presets ignore it, and switching back to custom
    // restores the user's own custom endpoint (whose key is bound
    // to that host, so nothing leaks in either direction).
    NSString *validated = LCValidatedProvider(provider);
    [LCConfigCaptureLock() lock];
    BOOL changed =
        ![validated isEqualToString:LCUpdaterTranslationProvider()];
    [[NSUserDefaults standardUserDefaults]
        setObject:validated forKey:kProviderKey];
    if (changed) {
        LCConfigDidChange();
    }
    [LCConfigCaptureLock() unlock];
}

NSString *LCUpdaterTranslationBaseURL(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *storedBase =
        LCTrimmed([defaults stringForKey:kBaseURLKey]);
    NSString *provider = LCProviderFromStoredValues(
        LCTrimmed([defaults stringForKey:kProviderKey]),
        storedBase);
    return LCBaseURLForProvider(provider, storedBase);
}

static BOOL LCSetBaseURLLocked(NSString *url) {
    url = LCTrimmed(url);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *preset = LCUpdaterTranslationProviderBaseURL(provider);
    NSString *beforeOrigin = LCEffectiveOrigin();
    if (!url) {
        if (!preset) {
            [defaults removeObjectForKey:kBaseURLKey]; // clear custom
            if (beforeOrigin.length) {
                LCConfigDidChange();
            }
        }
        // Empty while preset: no-op, stay on the preset and keep
        // any stored custom base for a later switch to custom.
        return YES;
    }
    if (!LCValidatedBaseURL(url)) {
        // Invalid (userinfo/query/fragment/non-https/...):
        // store nothing and report failure so the caller can
        // alert and abort any key/model flow instead of
        // silently keeping the old endpoint.
        return NO;
    }
    if (preset && LCBaseURLsEqual(url, preset)) {
        return YES; // re-entering the preset base: no-op, stay preset
    }
    if (preset) {
        // A non-preset URL entered while a preset is selected is a
        // custom endpoint. The preset's key remains bound to the
        // preset host and will not be sent to this host.
        [defaults setObject:@"custom" forKey:kProviderKey];
    }
    [defaults setObject:url forKey:kBaseURLKey];
    // Bump only on an effective origin change: re-entering the
    // same endpoint with a trailing slash / explicit default
    // port must not abort in-flight work.
    NSString *afterOrigin = LCEffectiveOrigin();
    if (![beforeOrigin ?: @"" isEqualToString:afterOrigin ?: @""]) {
        LCConfigDidChange();
    }
    return YES;
}

BOOL LCUpdaterTranslationSetBaseURL(NSString *url) {
    [LCConfigCaptureLock() lock];
    BOOL result = LCSetBaseURLLocked(url);
    [LCConfigCaptureLock() unlock];
    return result;
}

NSURL *LCUpdaterTranslationEndpoint(NSString *baseURL) {
    if (!LCValidatedBaseURL(baseURL)) {
        return nil;
    }
    NSString *base = LCStripTrailingSlashes(LCTrimmed(baseURL));
    if (![base hasSuffix:@"/chat/completions"]) {
        base = [base stringByAppendingString:@"/chat/completions"];
    }
    return LCValidatedBaseURL(base);
}

#pragma mark - Model (per provider)

NSString *LCUpdaterTranslationModel(void) {
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *saved = LCTrimmed([[NSUserDefaults standardUserDefaults]
        stringForKey:[kModelKeyPrefix stringByAppendingString:provider]]);
    // Normalize on READ too: a value stored before the
    // picker normalization (or restored from a backup /
    // sync payload) as models/gemini-… must read back as the
    // same bare id the request body, cache key and config
    // fingerprint use, or the same model splits into two
    // configs (#38).
    NSString *normalized = saved
        ? LCNormalizedModelID(saved) : nil;
    return normalized.length ? normalized
        : LCDefaultModelForProvider(provider);
}

void LCUpdaterTranslationSetModel(NSString *model) {
    // Capture lock like the provider/base setters: the
    // before/key/after reads below must all name the same
    // provider, or a concurrent provider switch writes the
    // model under one provider while comparing against
    // another's.
    [LCConfigCaptureLock() lock];
    // Normalize on STORAGE: models/gemini-… is stored as the
    // bare id, so every later read/cache/fingerprint agrees.
    model = LCTrimmed(model);
    if (model) {
        model = LCNormalizedModelID(model);
        if (!model.length) {
            model = nil;
        }
    }
    NSString *before = LCUpdaterTranslationModel();
    NSString *key = [kModelKeyPrefix stringByAppendingString:
        LCUpdaterTranslationProvider()];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (model) {
        [defaults setObject:model forKey:key];
    } else {
        [defaults removeObjectForKey:key];
    }
    if (![before ?: @"" isEqualToString:
             LCUpdaterTranslationModel() ?: @""]) {
        LCConfigDidChange();
    }
    [LCConfigCaptureLock() unlock];
}

#pragma mark - API key (origin-bound)

static NSString *LCKeychainAccountForProvider(NSString *provider) {
    return [NSString stringWithFormat:@"%@.%@", kKeychainAccount, provider];
}

static NSString *LCFallbackKeyForProvider(NSString *provider) {
    return [NSString stringWithFormat:@"%@.%@", kFallbackKey, provider];
}

static NSString *LCKeyHostKeyForProvider(NSString *provider) {
    return [NSString stringWithFormat:@"%@%@", kKeyHostKeyPrefix, provider];
}

static NSString *LCKeyStoreKeyForProvider(NSString *provider) {
    return [NSString stringWithFormat:@"%@%@", kKeyStoreKeyPrefix, provider];
}

static NSMutableDictionary *LCKeychainQueryForAccount(NSString *account) {
    return [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: account,
    } mutableCopy];
}

/// Origin of the current effective base URL, or nil when there is
/// no effective endpoint.
static NSString *LCEffectiveOrigin(void) {
    return LCUpdaterTranslationOriginForBaseURL(
        LCUpdaterTranslationBaseURL());
}

/// Memoized API-key read (#38): cell configuration, the
/// description auto-translate check, and every config
/// fingerprint used to hit the Keychain per row. The read
/// is cached per config epoch + batch generation +
/// identity (provider, effective origin, bound origin,
/// authoritative store, fallback-copy hash), so a direct
/// defaults write that changes any of those (config-backup
/// restore) misses the memo even though it bumps no epoch,
/// and a config batch that began+ended (transient provider/
/// base pairing inside it) cannot leave a memo entry
/// captured mid-batch serving afterwards. Every setter-
/// driven change invalidates via LCConfigDidChange, and
/// key writes invalidate explicitly; a generation counter
/// keeps a read that raced an invalidation from re-storing
/// the stale key afterwards. A Keychain item changed
/// outside this process under an unchanged identity is
/// picked up at the next epoch/identity change.
static NSLock *LCAPIKeyMemoLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; });
    return lock;
}
static NSString *LCAPIKeyMemoIdentity;
static NSString *LCAPIKeyMemoKey;
static uint64_t LCAPIKeyMemoEpoch;
static uint64_t LCAPIKeyMemoBatchGeneration;
static uint64_t LCAPIKeyMemoGeneration;
static BOOL LCAPIKeyMemoValid;
static void LCInvalidateAPIKeyMemo(void) {
    // Every key write/clear invalidates the memo; the log's
    // exact-secret cache must follow, or a rotated key is
    // absent from write-time log redaction for 30 seconds.
    LCUpdaterLogInvalidateExactSecrets();
    [LCAPIKeyMemoLock() lock];
    LCAPIKeyMemoValid = NO;
    LCAPIKeyMemoIdentity = nil;
    LCAPIKeyMemoKey = nil;
    LCAPIKeyMemoGeneration++;
    [LCAPIKeyMemoLock() unlock];
}

/// One atomic config snapshot for a key read: provider,
/// effective origin, bound origin, fallback copy and
/// authoritative store all derive from a single capture
/// under LCConfigCaptureLock (setters and the key write
/// hold the same lock across capture+commit), with a
/// consistency re-read that retries when a direct
/// defaults write (backup restore, which bypasses the
/// lock) moved provider/base/binding mid-capture. The
/// uncached read is parameterized by this snapshot and
/// re-reads NOTHING, so the key it returns belongs to
/// the snapshot's provider/origin even if the config
/// flips A->B->A during the Keychain read — the old
/// identity-then-reread shape could return (and memoize)
/// B's key under A's identity in exactly that window.
/// Nil when the config keeps flapping through the retries.
static NSDictionary *LCAPIKeyConfigSnapshot(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [LCConfigCaptureLock() lock];
    NSDictionary *snapshot = nil;
    for (NSUInteger attempt = 0; attempt < 3 && !snapshot;
         attempt++) {
        uint64_t epoch = LCCurrentConfigEpoch();
        uint64_t batchGeneration = LCCurrentBatchGeneration();
        NSString *savedProvider =
            LCTrimmed([defaults stringForKey:kProviderKey]);
        NSString *storedBase =
            LCTrimmed([defaults stringForKey:kBaseURLKey]);
        NSString *provider = LCProviderFromStoredValues(
            savedProvider, storedBase);
        NSString *effectiveOrigin =
            LCUpdaterTranslationOriginForBaseURL(
                LCBaseURLForProvider(provider, storedBase));
        NSString *boundOrigin = LCTrimmed([defaults
            stringForKey:LCKeyHostKeyForProvider(provider)]);
        NSString *fallback = LCTrimmed([defaults
            stringForKey:LCFallbackKeyForProvider(provider)]);
        NSString *storeMarker = LCTrimmed([defaults
            stringForKey:LCKeyStoreKeyForProvider(provider)]);
        NSString *store =
            LCUpdaterTranslationAuthoritativeKeyStore(
                storeMarker, fallback != nil);
        // Consistency re-read: every input must still hold
        // the captured value, and no batch/epoch boundary
        // may have intervened.
        BOOL consistent =
            epoch == LCCurrentConfigEpoch() &&
            batchGeneration == LCCurrentBatchGeneration() &&
            [savedProvider ?: @"" isEqualToString:
                LCTrimmed([defaults stringForKey:kProviderKey])
                    ?: @""] &&
            [storedBase ?: @"" isEqualToString:
                LCTrimmed([defaults stringForKey:kBaseURLKey])
                    ?: @""] &&
            [boundOrigin ?: @"" isEqualToString:
                LCTrimmed([defaults stringForKey:
                    LCKeyHostKeyForProvider(provider)]) ?: @""] &&
            [fallback ?: @"" isEqualToString:
                LCTrimmed([defaults stringForKey:
                    LCFallbackKeyForProvider(provider)])
                    ?: @""] &&
            [storeMarker ?: @"" isEqualToString:
                LCTrimmed([defaults stringForKey:
                    LCKeyStoreKeyForProvider(provider)])
                    ?: @""];
        if (!consistent) {
            continue;
        }
        NSString *identity = [NSString stringWithFormat:
            @"%@|%@|%@|%@|%@|%llu|%llu", provider ?: @"",
            effectiveOrigin ?: @"", boundOrigin ?: @"",
            store ?: @"",
            fallback ? LCUpdaterTranslationCacheKey(
                fallback, provider, effectiveOrigin,
                @"memo", @"")
                     : @"",
            (unsigned long long)epoch,
            (unsigned long long)batchGeneration];
        NSMutableDictionary *captured =
            [NSMutableDictionary dictionary];
        captured[@"provider"] = provider ?: @"";
        captured[@"identity"] = identity;
        captured[@"epoch"] = @(epoch);
        captured[@"batchGeneration"] = @(batchGeneration);
        captured[@"store"] = store ?: @"";
        if (effectiveOrigin) {
            captured[@"effectiveOrigin"] = effectiveOrigin;
        }
        if (boundOrigin) {
            captured[@"boundOrigin"] = boundOrigin;
        }
        if (fallback) {
            captured[@"fallback"] = fallback;
        }
        snapshot = captured;
    }
    [LCConfigCaptureLock() unlock];
    return snapshot;
}

BOOL LCUpdaterTranslationKeychainReadIsRetryable(NSInteger status) {
    return status != errSecSuccess &&
           status != errSecItemNotFound;
}

/// B2-M2: a consented plaintext fallback is not permanent.
/// On read, retry the Keychain write; on success flip the
/// marker to keychain and delete the plaintext copy, so it
/// stops riding UserDefaults/backups. The snapshot value
/// is re-verified under the capture lock before AND after
/// the Keychain write (a rotation / direct defaults write
/// in between must not have its newer fallback deleted or
/// its marker flipped); on any mismatch or write failure
/// the fallback stays authoritative and the next memo-miss
/// read retries. Returns YES only when the plaintext copy
/// is gone.
static BOOL LCAttemptFallbackKeyMigration(NSDictionary *snapshot,
                                          NSString *fallback) {
    if (!fallback.length) {
        return NO;
    }
    NSString *provider = snapshot[@"provider"];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [LCConfigCaptureLock() lock];
    BOOL (^stillFallback)(void) = ^BOOL {
        NSString *current = LCTrimmed([defaults
            stringForKey:LCFallbackKeyForProvider(provider)]);
        NSString *marker = LCTrimmed([defaults
            stringForKey:LCKeyStoreKeyForProvider(provider)]);
        NSString *bound = LCTrimmed([defaults
            stringForKey:LCKeyHostKeyForProvider(provider)]);
        return [current isEqualToString:fallback] &&
            [LCUpdaterTranslationAuthoritativeKeyStore(
                marker, current != nil)
                isEqualToString:@"fallback"] &&
            [bound ?: @"" isEqualToString:
                snapshot[@"boundOrigin"] ?: @""];
    };
    if (!stillFallback()) {
        [LCConfigCaptureLock() unlock];
        return NO;
    }
    NSMutableDictionary *query = LCKeychainQueryForAccount(
        LCKeychainAccountForProvider(provider));
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData:
            [fallback dataUsingEncoding:NSUTF8StringEncoding],
        (__bridge id)kSecAttrAccessible:
            (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
                                    (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (status != errSecSuccess || !stillFallback()) {
        // Write still failing (or the config moved): the
        // fallback copy remains authoritative; a Keychain
        // item written for a moved config stays hidden
        // behind the fallback marker / origin gate.
        [LCConfigCaptureLock() unlock];
        return NO;
    }
    // Write success is not read success: an item can land
    // in the Keychain yet read back as another value or
    // not at all (accessibility class the host cannot
    // read, duplicate items, locked keychain). Deleting
    // the plaintext copy on write status alone lost the
    // key in exactly that state (CI #1080: fallback
    // rotation read fine, post-batch read came back
    // wrong). Verify the readback is this fallback value
    // before flipping the marker; on any mismatch the
    // fallback stays authoritative and migration retries
    // on the next memo-miss read.
    {
        NSMutableDictionary *readQuery = [query mutableCopy];
        readQuery[(__bridge id)kSecReturnData] = @YES;
        readQuery[(__bridge id)kSecMatchLimit] =
            (__bridge id)kSecMatchLimitOne;
        CFTypeRef result = NULL;
        OSStatus readStatus = SecItemCopyMatching(
            (__bridge CFDictionaryRef)readQuery, &result);
        NSString *readback = nil;
        if (readStatus == errSecSuccess && result) {
            NSData *data = CFBridgingRelease(result);
            readback = LCTrimmed([[NSString alloc]
                initWithData:data
                    encoding:NSUTF8StringEncoding]);
        } else if (result) {
            CFRelease(result);
        }
        if (![readback isEqualToString:fallback] ||
            !stillFallback()) {
            LCUpdaterLog(
                @"Translation key migration readback mismatch "
                @"(status %d); fallback stays authoritative",
                (int)readStatus);
            [LCConfigCaptureLock() unlock];
            return NO;
        }
    }
    [defaults setObject:@"keychain"
                 forKey:LCKeyStoreKeyForProvider(provider)];
    [defaults removeObjectForKey:LCFallbackKeyForProvider(provider)];
    LCInvalidateAPIKeyMemo();
    [LCConfigCaptureLock() unlock];
    LCUpdaterLog(@"Translation key migrated UserDefaults -> Keychain");
    return YES;
}

static NSString *LCUpdaterTranslationAPIKeyReadUncached(
    NSDictionary *snapshot, BOOL *outRetryable);
NSString *LCUpdaterTranslationAPIKeyRead(void) {
    for (NSUInteger attempt = 0; attempt < 3; attempt++) {
        NSDictionary *snapshot = LCAPIKeyConfigSnapshot();
        if (!snapshot) {
            continue;
        }
        NSString *identity = snapshot[@"identity"];
        uint64_t epoch =
            [snapshot[@"epoch"] unsignedLongLongValue];
        uint64_t batchGeneration =
            [snapshot[@"batchGeneration"]
                unsignedLongLongValue];
        uint64_t generation;
        [LCAPIKeyMemoLock() lock];
        generation = LCAPIKeyMemoGeneration;
        if (LCAPIKeyMemoValid && LCAPIKeyMemoEpoch == epoch &&
            LCAPIKeyMemoBatchGeneration == batchGeneration &&
            [LCAPIKeyMemoIdentity isEqualToString:identity]) {
            NSString *memoized = LCAPIKeyMemoKey;
            [LCAPIKeyMemoLock() unlock];
            return memoized;
        }
        [LCAPIKeyMemoLock() unlock];
        BOOL retryable = NO;
        NSString *key = LCUpdaterTranslationAPIKeyReadUncached(
            snapshot, &retryable);
        // Freshness re-check: the key provably belongs to
        // the snapshot (parameterized read), but returning
        // it after the config moved on would pair it with
        // the new provider/origin in the caller. Retry
        // under the new snapshot instead; never return a
        // key for a config that is no longer current.
        NSDictionary *now = LCAPIKeyConfigSnapshot();
        if (!now ||
            ![identity isEqualToString:now[@"identity"]]) {
            continue;
        }
        [LCAPIKeyMemoLock() lock];
        // B2-M1: a transient Keychain failure reads as nil
        // but must not memoize — identity/epoch do not
        // change on unlock, so a memoized nil reported
        // "no key" until a config change or restart.
        if (!retryable && LCAPIKeyMemoGeneration == generation) {
            LCAPIKeyMemoIdentity = identity;
            LCAPIKeyMemoKey = key;
            LCAPIKeyMemoEpoch = epoch;
            LCAPIKeyMemoBatchGeneration = batchGeneration;
            LCAPIKeyMemoValid = YES;
        }
        [LCAPIKeyMemoLock() unlock];
        return key;
    }
    return nil; // config flapping: no key is the safe answer
}
static NSString *LCUpdaterTranslationAPIKeyReadUncached(
        NSDictionary *snapshot, BOOL *outRetryable) {
    if (outRetryable) {
        *outRetryable = NO;
    }
    NSString *provider = snapshot[@"provider"];
    // Origin gate first: a key is usable only for the exact
    // scheme/host/port/path it was entered for. No binding
    // (legacy host-only/unbound key) or a different current origin
    // (provider/base changed, backup restored with a downgraded
    // scheme, moved port or new path on the same host) means no
    // key — the user re-enters it for this origin. Every
    // input comes from the snapshot; nothing is re-read.
    NSString *effectiveOrigin = snapshot[@"effectiveOrigin"];
    NSString *boundOrigin = snapshot[@"boundOrigin"];
    if (!effectiveOrigin.length || !boundOrigin.length ||
        ![boundOrigin isEqualToString:effectiveOrigin]) {
        return nil;
    }
    NSString *fallback = snapshot[@"fallback"];
    if ([snapshot[@"store"] isEqualToString:@"fallback"]) {
        // The last save could not reach the Keychain; the fallback
        // copy is the current key and any Keychain item is stale.
        // B2-M2: opportunistically migrate it back — consent
        // covered the downgrade at save time, not plaintext
        // residence forever. The returned key is the same
        // either way; a successful migration changes the
        // identity, so the caller's freshness re-check
        // re-reads from the Keychain and memoizes that.
        LCAttemptFallbackKeyMigration(snapshot, fallback);
        return fallback;
    }
    NSMutableDictionary *query = LCKeychainQueryForAccount(
        LCKeychainAccountForProvider(provider));
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query,
                                          &result);
    if (status == errSecSuccess && result) {
        NSData *data = CFBridgingRelease(result);
        NSString *key = LCTrimmed([[NSString alloc] initWithData:data
                                                        encoding:NSUTF8StringEncoding]);
        if (key) {
            return key;
        }
    } else if (result) {
        CFRelease(result);
    }
    if (LCUpdaterTranslationKeychainReadIsRetryable(status)) {
        LCUpdaterLog(@"Translation key Keychain read failed: %d", (int)status);
        if (outRetryable) {
            *outRetryable = YES;
        }
    } else if (status == errSecSuccess && outRetryable) {
        // Item exists but held no usable key (empty/corrupt):
        // not a definitive "no key" either — do not memoize
        // the nil over a later repair/rotation.
        *outRetryable = YES;
    }
    // Keychain is authoritative but unreadable/empty right now.
    // A fallback copy here would be stale (a successful Keychain
    // save removes it; the marker says it is not current), so it
    // must not shadow the Keychain key. Legacy single-account
    // storage is likewise never read: no provider/origin binding.
    return nil;
}

/// Fingerprint of the effective config right now: provider,
/// normalized origin, model, key (hash only) and enabled.
/// Any change is a new fingerprint; queued/sequential chunks
/// captured under the old one abort instead of billing it.
static NSString *LCCurrentConfigFingerprint(void) {
    return LCUpdaterTranslationCacheKey(
        LCUpdaterTranslationAPIKeyRead() ?: @"",
        LCUpdaterTranslationProvider(),
        LCEffectiveOrigin(),
        LCUpdaterTranslationModel(),
        LCUpdaterTranslationEnabled() ? @"enabled" : @"disabled");
}

/// Fingerprint for the model-list fetch: provider/origin/key
/// only. Model and enabled changes must not cancel a fetch
/// the user started to configure those very settings.
static NSString *LCCurrentFetchFingerprint(void) {
    return LCUpdaterTranslationCacheKey(
        LCUpdaterTranslationAPIKeyRead() ?: @"",
        LCUpdaterTranslationProvider(),
        LCEffectiveOrigin(), @"models", @"fetch");
}

uint64_t LCUpdaterTranslationConfigEpoch(void) {
    return LCCurrentConfigEpoch();
}

NSString *LCUpdaterTranslationConfigFingerprint(void) {
    return LCCurrentConfigFingerprint();
}

/// Whether a Keychain item exists for an account, without
/// reading the secret itself.
static BOOL LCKeychainItemExists(NSString *account) {
    NSMutableDictionary *query = LCKeychainQueryForAccount(account);
    query[(__bridge id)kSecReturnAttributes] = @YES;
    query[(__bridge id)kSecMatchLimit] =
        (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching(
        (__bridge CFDictionaryRef)query, &result);
    if (result) {
        CFRelease(result);
    }
    return status == errSecSuccess;
}

LCUpdaterTranslationStoredKeyState
LCUpdaterTranslationAPIKeyStoredState(void) {
    NSString *provider = LCUpdaterTranslationProvider();
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // Read first: an origin-matching fallback read migrates
    // the plaintext copy into the Keychain (B2-M2), and the
    // state must reflect the post-migration disk, not the
    // copy that was there a moment ago.
    BOOL usable = LCUpdaterTranslationAPIKeyRead().length > 0;
    // Any plaintext copy counts, authoritative or stale/legacy:
    // it is on disk in the clear and must stay visible (and
    // clearable) instead of hiding behind a Keychain key.
    BOOL plaintext =
        LCTrimmed([defaults stringForKey:
            LCFallbackKeyForProvider(provider)]).length > 0 ||
        LCTrimmed([defaults stringForKey:kFallbackKey]).length > 0;
    if (plaintext) {
        return usable
            ? LCUpdaterTranslationStoredKeyStateUsablePlaintext
            : LCUpdaterTranslationStoredKeyStateOtherOriginPlaintext;
    }
    if (usable ||
        LCKeychainItemExists(
            LCKeychainAccountForProvider(provider)) ||
        LCKeychainItemExists(kKeychainAccount)) {
        return usable
            ? LCUpdaterTranslationStoredKeyStateUsable
            : LCUpdaterTranslationStoredKeyStateOtherOrigin;
    }
    return LCUpdaterTranslationStoredKeyStateNone;
}

BOOL LCUpdaterTranslationAPIKeyHasStored(void) {
    return LCUpdaterTranslationAPIKeyStoredState() !=
        LCUpdaterTranslationStoredKeyStateNone;
}

NSDictionary *LCUpdaterTranslationSyncSnapshot(void) {
    NSUserDefaults *defaults =
        [NSUserDefaults standardUserDefaults];
    for (NSUInteger attempt = 0; attempt < 3; attempt++) {
        // Atomic defaults capture under the capture lock
        // (setters/key-write hold it across commit).
        [LCConfigCaptureLock() lock];
        BOOL enabled = [defaults boolForKey:kEnabledKey];
        NSString *savedProvider =
            LCTrimmed([defaults stringForKey:kProviderKey]);
        NSString *storedBaseRaw =
            [defaults stringForKey:kBaseURLKey];
        NSString *storedBase = LCTrimmed(storedBaseRaw);
        NSString *provider = LCProviderFromStoredValues(
            savedProvider, storedBase);
        NSMutableDictionary<NSString *, NSDictionary *> *captured =
            [NSMutableDictionary dictionary];
        for (NSString *candidate in
             LCUpdaterTranslationProviders()) {
            NSMutableDictionary *entry =
                [NSMutableDictionary dictionary];
            NSString *boundOrigin = LCTrimmed([defaults
                stringForKey:LCKeyHostKeyForProvider(candidate)]);
            NSString *fallback = LCTrimmed([defaults
                stringForKey:LCFallbackKeyForProvider(candidate)]);
            NSString *storeMarker = LCTrimmed([defaults
                stringForKey:LCKeyStoreKeyForProvider(candidate)]);
            NSString *model = [defaults stringForKey:
                [kModelKeyPrefix
                    stringByAppendingString:candidate]];
            NSString *effectiveOrigin =
                LCUpdaterTranslationOriginForBaseURL(
                    LCBaseURLForProvider(candidate, storedBase));
            entry[@"provider"] = candidate;
            if (storeMarker) {
                entry[@"storeMarker"] = storeMarker;
            }
            entry[@"store"] =
                LCUpdaterTranslationAuthoritativeKeyStore(
                    storeMarker, fallback != nil) ?: @"";
            if (effectiveOrigin) {
                entry[@"effectiveOrigin"] = effectiveOrigin;
            }
            if (boundOrigin) {
                entry[@"boundOrigin"] = boundOrigin;
            }
            if (fallback) {
                entry[@"fallback"] = fallback;
            }
            if (model.length) {
                entry[@"model"] = model;
            }
            captured[candidate] = entry;
        }
        [LCConfigCaptureLock() unlock];

        // Keychain reads against the capture, lock-free.
        NSMutableDictionary *providers =
            [NSMutableDictionary dictionary];
        // Legacy single-account storage is deliberately not
        // counted here: it has no provider/origin binding, so
        // it is not any provider's stored key. Counting it for
        // every provider made the snapshot permanently
        // incomplete (nothing uploaded, nothing applied) on
        // any install carrying a legacy item. It stays visible
        // via StoredState and is cleaned by key writes/clears.
        // A selected provider this build does not know is
        // incomplete instead: collecting it as "custom" would
        // push a degraded blob over the future provider.
        BOOL incomplete = savedProvider.length > 0 &&
            ![LCUpdaterTranslationProviders()
                containsObject:savedProvider.lowercaseString];
        for (NSString *candidate in
             LCUpdaterTranslationProviders()) {
            NSDictionary *entry = captured[candidate];
            // ONE authoritative read per provider, deriving
            // apiKey, storedKeyHash and hasStored from it:
            // the old shape read the Keychain twice (usable
            // key, then hash) plus an existence probe, so a
            // same-origin rotation landing between the reads
            // produced a mixed snapshot (old apiKey, new
            // hash, incomplete=NO) that sync could apply
            // back over the rotation.
            BOOL fallbackStore =
                [entry[@"store"] isEqualToString:@"fallback"];
            NSString *storedKey = nil;
            OSStatus keychainStatus = errSecItemNotFound;
            if (fallbackStore) {
                storedKey = entry[@"fallback"];
            } else {
                NSMutableDictionary *query =
                    LCKeychainQueryForAccount(
                        LCKeychainAccountForProvider(candidate));
                query[(__bridge id)kSecReturnData] = @YES;
                query[(__bridge id)kSecMatchLimit] =
                    (__bridge id)kSecMatchLimitOne;
                CFTypeRef result = NULL;
                keychainStatus = SecItemCopyMatching(
                    (__bridge CFDictionaryRef)query, &result);
                if (keychainStatus == errSecSuccess && result) {
                    NSData *data = CFBridgingRelease(result);
                    storedKey = [data isKindOfClass:[NSData class]]
                        ? LCTrimmed([[NSString alloc]
                              initWithData:data
                                  encoding:NSUTF8StringEncoding])
                        : nil;
                } else if (result) {
                    CFRelease(result);
                }
            }
            NSString *effectiveOrigin = entry[@"effectiveOrigin"];
            NSString *boundOrigin = entry[@"boundOrigin"];
            BOOL originMatches = effectiveOrigin.length &&
                boundOrigin.length &&
                [boundOrigin isEqualToString:effectiveOrigin];
            if (fallbackStore && originMatches &&
                storedKey.length) {
                // B2-M2 opportunistic migration, as the
                // uncached read did: a successful flip moves
                // the defaults marker/fallback, so the
                // consistency re-read below retries against
                // the Keychain store.
                LCAttemptFallbackKeyMigration(entry, storedKey);
            }
            NSString *apiKey = originMatches && storedKey.length
                ? storedKey : nil;
            BOOL hasStored = storedKey.length > 0 ||
                entry[@"fallback"] != nil ||
                (!fallbackStore &&
                 keychainStatus != errSecItemNotFound) ||
                (fallbackStore && !entry[@"fallback"] &&
                 LCKeychainItemExists(
                     LCKeychainAccountForProvider(candidate)));
            if (!apiKey.length && hasStored) {
                incomplete = YES;
            }
            NSMutableDictionary *providerEntry =
                [NSMutableDictionary dictionary];
            if (apiKey.length) {
                providerEntry[@"apiKey"] = apiKey;
            }
            // Hash of the authoritative stored key, origin
            // gate aside: while a key is unreadable (bound to
            // another origin) sync's incomplete baseline can
            // only see hasStored, so a rotation entered in
            // that state read as "untouched" and the cloud
            // copy's old key overwrote the new one on apply.
            // The hash distinguishes rotation (hash changes)
            // from origin recovery of the same key (hash
            // unchanged) without exposing the key.
            if (storedKey.length) {
                providerEntry[@"storedKeyHash"] =
                    LCUpdaterTranslationCacheKey(
                        storedKey, candidate, @"sync-stored-key",
                        @"", @"");
            }
            if (entry[@"model"]) {
                providerEntry[@"model"] = entry[@"model"];
            }
            providerEntry[@"hasStored"] = @(hasStored);
            providers[candidate] = providerEntry;
        }

        // Consistency re-read: a defaults edit during the
        // Keychain reads retries instead of mixing states.
        [LCConfigCaptureLock() lock];
        BOOL consistent =
            enabled == [defaults boolForKey:kEnabledKey] &&
            [savedProvider ?: @"" isEqualToString:
                LCTrimmed([defaults stringForKey:kProviderKey])
                    ?: @""] &&
            [storedBaseRaw ?: @"" isEqualToString:
                [defaults stringForKey:kBaseURLKey] ?: @""];
        if (consistent) {
            for (NSString *candidate in
                 LCUpdaterTranslationProviders()) {
                NSDictionary *entry = captured[candidate];
                NSString *boundOrigin = LCTrimmed([defaults
                    stringForKey:
                        LCKeyHostKeyForProvider(candidate)]);
                NSString *fallback = LCTrimmed([defaults
                    stringForKey:
                        LCFallbackKeyForProvider(candidate)]);
                NSString *model = [defaults stringForKey:
                    [kModelKeyPrefix
                        stringByAppendingString:candidate]];
                NSString *storeMarker = LCTrimmed([defaults
                    stringForKey:
                        LCKeyStoreKeyForProvider(candidate)]);
                if (![entry[@"boundOrigin"] ?: @""
                        isEqualToString:boundOrigin ?: @""] ||
                    ![entry[@"fallback"] ?: @""
                        isEqualToString:fallback ?: @""] ||
                    ![entry[@"storeMarker"] ?: @""
                        isEqualToString:storeMarker ?: @""] ||
                    ![entry[@"model"] ?: @""
                        isEqualToString:model ?: @""]) {
                    consistent = NO;
                    break;
                }
            }
        }
        [LCConfigCaptureLock() unlock];
        if (!consistent) {
            continue;
        }
        NSMutableDictionary *snapshot =
            [NSMutableDictionary dictionary];
        snapshot[@"enabled"] = @(enabled);
        snapshot[@"provider"] = provider ?: @"openai";
        if (storedBaseRaw.length) {
            snapshot[@"baseURL"] = storedBaseRaw;
        }
        snapshot[@"providers"] = providers;
        snapshot[@"incomplete"] = @(incomplete);
        return snapshot;
    }
    // Config kept flapping: report incomplete so sync
    // defers the layer instead of pushing a mixed state.
    return @{
        @"enabled": @NO,
        @"provider": @"openai",
        @"providers": @{},
        @"incomplete": @YES,
    };
}

/// Remove legacy single-account storage from BOTH stores.
/// Every successful key write/clear runs this: a legacy copy
/// left behind is an invisible plaintext/Keychain secret the
/// user believes they replaced or deleted. Returns NO when
/// the Keychain delete failed (item-not-found is success:
/// already gone), so a clear can report the failure instead
/// of claiming the key is deleted.
static BOOL LCCleanLegacyKeyStores(NSUserDefaults *defaults) {
    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)
        LCKeychainQueryForAccount(kKeychainAccount));
    [defaults removeObjectForKey:kFallbackKey];
    if (status != errSecSuccess &&
        status != errSecItemNotFound) {
        LCUpdaterLog(@"Translation legacy key Keychain delete "
                     @"failed: %d", (int)status);
        return NO;
    }
    return YES;
}

NSArray<NSString *> *LCUpdaterTranslationAllStoredAPIKeys(void) {
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableArray<NSString *> *accounts =
        [NSMutableArray arrayWithObject:kKeychainAccount];
    NSMutableArray<NSString *> *fallbackKeys =
        [NSMutableArray arrayWithObject:kFallbackKey];
    for (NSString *provider in @[@"openai", @"deepseek", @"qwen",
                                 @"custom"]) {
        [accounts addObject:LCKeychainAccountForProvider(provider)];
        [fallbackKeys addObject:LCFallbackKeyForProvider(provider)];
    }
    for (NSString *account in accounts) {
        NSMutableDictionary *query =
            LCKeychainQueryForAccount(account);
        query[(__bridge id)kSecReturnData] = @YES;
        query[(__bridge id)kSecMatchLimit] =
            (__bridge id)kSecMatchLimitOne;
        CFTypeRef result = NULL;
        OSStatus status = SecItemCopyMatching(
            (__bridge CFDictionaryRef)query, &result);
        if (status == errSecSuccess && result) {
            NSData *data = CFBridgingRelease(result);
            NSString *key = LCTrimmed([[NSString alloc]
                initWithData:data encoding:NSUTF8StringEncoding]);
            if (key.length) {
                [keys addObject:key];
            }
        } else if (result) {
            CFRelease(result);
        }
    }
    for (NSString *fallbackKey in fallbackKeys) {
        NSString *key = LCTrimmed([defaults stringForKey:fallbackKey]);
        if (key.length) {
            [keys addObject:key];
        }
    }
    return [keys allObjects];
}

BOOL LCUpdaterTranslationAPIKeyStoredInFallback(void) {
    // Any plaintext copy for this provider (authoritative,
    // stale, or legacy), whatever origin it is bound to.
    LCUpdaterTranslationStoredKeyState state =
        LCUpdaterTranslationAPIKeyStoredState();
    return state ==
               LCUpdaterTranslationStoredKeyStateUsablePlaintext ||
           state ==
               LCUpdaterTranslationStoredKeyStateOtherOriginPlaintext;
}

static LCUpdaterTranslationKeyWriteResult
LCAPIKeyWriteLocked(NSString *key, BOOL allowPlaintext) {
    key = LCTrimmed(key);
    // Capture provider + origin once, under
    // LCConfigCaptureLock (the public wrapper holds it
    // across the whole capture+commit, and the provider/
    // base setters take the same lock, so neither can move
    // mid-write). stillCurrent rechecks before each commit
    // for direct defaults writes, which bypass the lock:
    // committing a binding captured for provider A after a
    // restore switched to B would resurrect A's key under
    // a config the user no longer has selected.
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *capturedOrigin = LCEffectiveOrigin();
    BOOL (^stillCurrent)(void) = ^BOOL {
        return [provider isEqualToString:
                    LCUpdaterTranslationProvider()] &&
            [capturedOrigin ?: @"" isEqualToString:
                LCEffectiveOrigin() ?: @""];
    };
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *fallbackKey = LCFallbackKeyForProvider(provider);
    NSString *keyHostKey = LCKeyHostKeyForProvider(provider);
    NSString *keyStoreKey = LCKeyStoreKeyForProvider(provider);
    if (!key) {
        if (!stillCurrent()) {
            return LCUpdaterTranslationKeyWriteFailed;
        }
        BOOL hadStored = LCUpdaterTranslationAPIKeyHasStored() ||
            LCTrimmed([defaults stringForKey:keyHostKey]).length > 0;
        OSStatus deleteStatus = SecItemDelete(
            (__bridge CFDictionaryRef)LCKeychainQueryForAccount(
                LCKeychainAccountForProvider(provider)));
        BOOL deleted = deleteStatus == errSecSuccess ||
            deleteStatus == errSecItemNotFound;
        if (!deleted) {
            LCUpdaterLog(@"Translation key Keychain delete failed: %d",
                         (int)deleteStatus);
        }
        // Legacy single-account cleanup, both stores. Its
        // failure counts too: a surviving legacy item is
        // still a stored secret the user asked to clear.
        deleted = LCCleanLegacyKeyStores(defaults) && deleted;
        // Defaults go regardless: with the origin binding
        // and store marker removed, a surviving Keychain
        // item is unreadable here and reads as
        // stored-but-unusable (visible, clearable) instead
        // of silently staying usable after a "clear".
        [defaults removeObjectForKey:fallbackKey];
        [defaults removeObjectForKey:keyHostKey];
        [defaults removeObjectForKey:keyStoreKey];
        LCInvalidateAPIKeyMemo();
        if (hadStored) {
            // Deleting the key aborts work captured under it.
            LCConfigDidChange();
        }
        // Propagate the failure: only logging it reported
        // a cleared key while the secret remained.
        return deleted
            ? LCUpdaterTranslationKeyWriteKeychain
            : LCUpdaterTranslationKeyWriteFailed;
    }
    NSString *previousKey = LCUpdaterTranslationAPIKeyRead();
    // Bind to the captured origin. With no effective
    // base (custom, none set) the key is stored unbound and stays
    // unreadable until re-entered after a base exists — binding
    // lazily on first read would let a restored base claim it.
    NSString *effectiveOrigin = capturedOrigin;
    NSMutableDictionary *query = LCKeychainQueryForAccount(
        LCKeychainAccountForProvider(provider));
    // Raw previous item, for rollback if the config moves
    // mid-write: previousKey is the READABLE key (nil for
    // an other-origin item, the fallback copy when the
    // fallback store is authoritative), and rolling back
    // to it would delete an other-origin item or persist
    // the fallback copy into the Keychain.
    NSData *previousItemData = nil;
    BOOL previousItemKnown = NO;
    {
        NSMutableDictionary *readQuery = [query mutableCopy];
        readQuery[(__bridge id)kSecReturnData] = @YES;
        readQuery[(__bridge id)kSecMatchLimit] =
            (__bridge id)kSecMatchLimitOne;
        CFTypeRef result = NULL;
        OSStatus readStatus = SecItemCopyMatching(
            (__bridge CFDictionaryRef)readQuery, &result);
        if (readStatus == errSecSuccess && result) {
            previousItemData = CFBridgingRelease(result);
            previousItemKnown = YES;
        } else {
            if (result) {
                CFRelease(result);
            }
            previousItemKnown =
                readStatus == errSecItemNotFound;
        }
    }
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: [key dataUsingEncoding:NSUTF8StringEncoding],
        (__bridge id)kSecAttrAccessible:
            (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query,
                                    (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = [query mutableCopy];
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (status == errSecSuccess) {
        if (!stillCurrent()) {
            // Config moved under the write (direct defaults
            // write): roll the item back to the previous
            // readable key, or remove it, and commit
            // nothing — no binding/marker for a provider/
            // origin that is no longer current.
            if (previousItemKnown && previousItemData) {
                NSDictionary *rollback = @{
                    (__bridge id)kSecValueData:
                        previousItemData,
                };
                SecItemUpdate((__bridge CFDictionaryRef)query,
                              (__bridge CFDictionaryRef)rollback);
            } else {
                // No previous item (or it was unreadable):
                // removing the just-written item is the
                // fail-closed side — the new key must not
                // become readable under a moved config.
                SecItemDelete((__bridge CFDictionaryRef)query);
            }
            LCInvalidateAPIKeyMemo();
            return LCUpdaterTranslationKeyWriteFailed;
        }
        if (effectiveOrigin.length) {
            [defaults setObject:effectiveOrigin forKey:keyHostKey];
        } else {
            [defaults removeObjectForKey:keyHostKey];
        }
        [defaults setObject:@"keychain" forKey:keyStoreKey];
        [defaults removeObjectForKey:fallbackKey];
        // A legacy item that could not be deleted is a
        // surviving stale secret: the new key IS saved and
        // authoritative, but the result must say so
        // distinctly instead of reading as a clean write.
        BOOL legacyClean = LCCleanLegacyKeyStores(defaults);
        LCInvalidateAPIKeyMemo();
        if (![key isEqualToString:previousKey ?: @""]) {
            // Rotating (or first binding) the key aborts work
            // captured under the old one; rewriting the same
            // key (cloud-sync apply) does not.
            LCConfigDidChange();
        }
        return legacyClean
            ? LCUpdaterTranslationKeyWriteKeychain
            : LCUpdaterTranslationKeyWriteStaleKeychainItem;
    }
    if (!allowPlaintext) {
        // Consent gate: touch nothing — binding, marker, old
        // Keychain item and old fallback all stay as they were,
        // so declining cannot rebind the old key to a new host.
        return stillCurrent()
            ? LCUpdaterTranslationKeyWriteNeedsPlaintextConsent
            : LCUpdaterTranslationKeyWriteFailed;
    }
    if (!stillCurrent()) {
        return LCUpdaterTranslationKeyWriteFailed;
    }
    // Consented plaintext fallback, authoritative: delete the
    // old Keychain item so it cannot shadow the new key, and
    // record the store in case the delete also fails. The
    // delete result is surfaced distinctly: a surviving
    // old item is a stale secret the marker merely hides.
    OSStatus deleteStatus =
        SecItemDelete((__bridge CFDictionaryRef)query);
    BOOL staleItem = deleteStatus != errSecSuccess &&
        deleteStatus != errSecItemNotFound;
    if (staleItem) {
        LCUpdaterLog(@"Translation key Keychain delete failed: %d",
                     (int)deleteStatus);
    }
    if (effectiveOrigin.length) {
        [defaults setObject:effectiveOrigin forKey:keyHostKey];
    } else {
        [defaults removeObjectForKey:keyHostKey];
    }
    [defaults setObject:key forKey:fallbackKey];
    [defaults setObject:@"fallback" forKey:keyStoreKey];
    staleItem = !LCCleanLegacyKeyStores(defaults) || staleItem;
    LCInvalidateAPIKeyMemo();
    if (![key isEqualToString:previousKey ?: @""]) {
        LCConfigDidChange();
    }
    NSLog(@"LCAppUpdater: Translation API key: Keychain write failed (OSStatus %d); saved to UserDefaults fallback with consent", (int)status);
    return staleItem
        ? LCUpdaterTranslationKeyWriteStaleKeychainItem
        : LCUpdaterTranslationKeyWritePlaintextConsented;
}

LCUpdaterTranslationKeyWriteResult
LCUpdaterTranslationAPIKeyWrite(NSString *key, BOOL allowPlaintext) {
    // Serialize capture+commit against provider/base
    // setters and config snapshots (see LCAPIKeyWriteLocked
    // for the direct-write recheck).
    [LCConfigCaptureLock() lock];
    LCUpdaterTranslationKeyWriteResult result =
        LCAPIKeyWriteLocked(key, allowPlaintext);
    [LCConfigCaptureLock() unlock];
    return result;
}

#pragma mark - Redirect-safe, size-capped requests

BOOL LCUpdaterTranslationIsRedirectStatus(NSInteger status) {
    return status >= 300 && status < 400;
}

NSURLSessionConfiguration *
LCUpdaterTranslationSessionConfiguration(void) {
    // Ephemeral, never the default session: the default
    // configuration shares the process URLCache and cookie
    // jar, and these requests carry the user's API key
    // (Authorization) plus their source text — neither a
    // cached response nor stored/replayed cookies may
    // outlive the one-shot request.
    NSURLSessionConfiguration *configuration =
        [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.URLCache = nil;
    configuration.requestCachePolicy =
        NSURLRequestReloadIgnoringLocalCacheData;
    configuration.HTTPCookieStorage = nil;
    configuration.HTTPCookieAcceptPolicy =
        NSHTTPCookieAcceptPolicyNever;
    configuration.HTTPShouldSetCookies = NO;
    return configuration;
}

/// One-shot request delegate: redirect refusal + streaming
/// size cap. Redirects are never followed — not even
/// same-host: the configured endpoint answering 3xx is a
/// configuration error, and following it would replay the
/// Authorization header and the source-text body to whatever
/// host/path the redirect names (a manually set Authorization
/// header is otherwise replayed by URLSession). The 3xx
/// completes as (nil data, response, nil error) and callers
/// report it as a config error without tripping the breaker
/// or caching anything. Enforces kMaxResponseBytes while the
/// body streams in — a declared Content-Length over the cap
/// is refused up front, and accumulation past the cap cancels
/// the task and drops the buffer, so an unbounded body is
/// never fully buffered in memory. An over-cap body likewise
/// completes as (nil data, response, nil error). All
/// callbacks run on the session's serial delegate queue;
/// cancel may arrive from any queue and only touches the
/// task (thread-safe) plus a flag the finish path reads.
@interface LCCappedRequestDelegate : NSObject <NSURLSessionDataDelegate>
- (instancetype)initWithCompletion:
    (void (^)(NSData * _Nullable, NSURLResponse * _Nullable,
              NSError * _Nullable))completion;
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSURLSessionDataTask *task;
/// Cancel the in-flight request (config changed). The
/// completion still runs exactly once, with a cancelled
/// error the caller maps to the config-changed message.
- (void)cancel;
/// Resume the task, unless cancel already landed during
/// registration — then finish cancelled without ever sending.
- (void)start;
- (void)finishWithError:(NSError *)error;
@end

@implementation LCCappedRequestDelegate {
    NSMutableData *_data;
    NSURLResponse *_response;
    void (^_completion)(NSData *, NSURLResponse *, NSError *);
    BOOL _tooLarge;
    BOOL _redirected;
    BOOL _finished;
    BOOL _cancelRequested;
}

- (void)cancel {
    @synchronized (self) {
        _cancelRequested = YES;
    }
    [_task cancel];
}

- (void)start {
    BOOL cancelled;
    @synchronized (self) {
        cancelled = _cancelRequested;
    }
    if (cancelled) {
        [self finishWithError:[NSError
            errorWithDomain:NSURLErrorDomain
                       code:NSURLErrorCancelled userInfo:nil]];
        return;
    }
    [_task resume];
}

- (instancetype)initWithCompletion:
        (void (^)(NSData *, NSURLResponse *, NSError *))completion {
    self = [super init];
    if (self) {
        _data = [NSMutableData data];
        _completion = [completion copy];
    }
    return self;
}

/// Terminal callback, exactly once. finish can race itself:
/// start's cancelled-before-send path runs on the caller's
/// queue while didCompleteWithError runs on the session's
/// delegate queue, and a config-change cancel can land
/// between them. The finished flag and every captured
/// field swap atomically under @synchronized; session
/// invalidation and the completion run OUTSIDE the lock
/// (the completion unregisters, releases gate slots, and
/// may start the next chunk — none of that may serialize
/// on, or re-enter, this delegate). Invalidating the
/// session breaks the session<->delegate retain cycle.
- (void)finishWithError:(NSError *)error {
    void (^completion)(NSData *, NSURLResponse *, NSError *);
    NSURLSession *session;
    NSData *data;
    NSURLResponse *response;
    BOOL noBody;
    @synchronized (self) {
        if (_finished) {
            return;
        }
        _finished = YES;
        completion = _completion;
        _completion = nil;
        session = _session;
        _session = nil;
        // Over-cap / refused redirect: no data (buffer
        // already dropped or never read), no error — the
        // response alone drives the caller's failure
        // message.
        noBody = _tooLarge || _redirected;
        data = noBody ? nil : _data;
        response = _response;
        _data = nil;
        _response = nil;
    }
    // invalidateAndCancel, not finishTasksAndInvalidate: a
    // task cancelled before start (config change, deferred
    // queue full) was never resumed, so finish-tasks would
    // wait forever and leak session+delegate+request
    // (Authorization header and body included). On the
    // normal paths the task has already completed, so
    // cancelling is a no-op there.
    [session invalidateAndCancel];
    if (completion) {
        completion(data, response, noBody ? nil : error);
    }
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    _response = response;
    [_data setLength:0];
    if ([response isKindOfClass:[NSHTTPURLResponse class]] &&
        LCUpdaterTranslationIsRedirectStatus(
            ((NSHTTPURLResponse *)response).statusCode)) {
        // Refused redirect (willPerformHTTPRedirection already
        // declined to follow): do not buffer its body either.
        _redirected = YES;
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    long long expected = response.expectedContentLength;
    if (expected > (long long)kMaxResponseBytes) {
        _tooLarge = YES;
        [_data setLength:0];
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    if (expected > 0) {
        _data = [NSMutableData dataWithCapacity:(NSUInteger)expected];
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    if (_tooLarge) {
        return;
    }
    // Check before appending: the buffer never exceeds the cap,
    // however large a single delivered chunk is.
    if (data.length > kMaxResponseBytes - _data.length) {
        _tooLarge = YES;
        [_data setLength:0]; // free what accumulated, now
        [dataTask cancel];
        return;
    }
    [_data appendData:data];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
    // Cancellation we caused for size is not a network error;
    // finishWithError maps _tooLarge to (nil, response, nil).
    [self finishWithError:error];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
              newRequest:(NSURLRequest *)request
       completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    // Refuse every redirect, same-host included: the key and
    // the request body go only to the exact endpoint the user
    // configured. Passing nil completes the task with the 3xx
    // response itself, which callers report as a config error
    // (no breaker trip, nothing cached).
    completionHandler(nil);
}

@end

/// Run one request on a one-shot capped/guarded session.
/// Completion runs on the session's serial delegate queue,
/// exactly once, with at most kMaxResponseBytes of data.
/// When `valid` is given the request registers for
/// config-change cancellation: a setter that invalidates it
/// cancels the task, and registration itself cancels at once
/// if the config already changed. Unregistered before the
/// completion runs, so a config change triggered by the
/// completion cannot cancel finished work.
static void LCPerformCappedRequest(
        NSURLRequest *request,
        BOOL (^valid)(void),
        void (^completion)(NSData * _Nullable,
                           NSURLResponse * _Nullable,
                           NSError * _Nullable)) {
    // Token is written by `begin` (caller's queue, or the
    // config-batch queue when deferred) and read/cleared by
    // the delegate completion on the session queue: guard
    // the swap, unregister outside the lock.
    NSLock *tokenLock = [[NSLock alloc] init];
    __block id token = nil;
    LCCappedRequestDelegate *delegate =
        [[LCCappedRequestDelegate alloc] initWithCompletion:
            ^(NSData *data, NSURLResponse *response,
              NSError *error) {
            [tokenLock lock];
            id registered = token;
            token = nil;
            [tokenLock unlock];
            if (registered) {
                LCUnregisterActiveRequest(registered);
            }
            completion(data, response, error);
        }];
    NSURLSessionConfiguration *configuration =
        LCUpdaterTranslationSessionConfiguration();
    // Resource (not just idle) bound: a slow-drip response
    // must not hold a gate slot indefinitely.
    configuration.timeoutIntervalForResource = 180;
    NSURLSession *session = [NSURLSession
        sessionWithConfiguration:configuration
                        delegate:delegate
                   delegateQueue:nil];
    delegate.session = session;
    delegate.task = [session dataTaskWithRequest:request];
    // Register before starting so the completion can never
    // run (and unregister) before the token exists; a cancel
    // landing in between makes start finish without sending.
    // A config batch that began after the caller captured
    // its config defers registration + start until the
    // batch ends: no new request starts against a transient
    // mid-batch config, and registration then re-validates
    // (an invalidated request cancels without sending).
    void (^begin)(void) = ^{
        if (valid) {
            id registered = LCRegisterActiveRequest(valid, ^{
                [delegate cancel];
            });
            [tokenLock lock];
            token = registered;
            [tokenLock unlock];
        }
        [delegate start];
    };
    NSInteger deferral = LCDeferStartIfInConfigBatch(begin);
    if (deferral == 0) {
        begin();
    } else if (deferral == 2) {
        // Deferred queue full: finish cancelled without
        // sending; callers map it via their validity check
        // to the config-changed failure.
        [delegate finishWithError:[NSError
            errorWithDomain:NSURLErrorDomain
                       code:NSURLErrorCancelled userInfo:nil]];
    }
}

/// User-presentable config error for a refused redirect.
/// Deliberately contains no account/rate-limit wording, so
/// classification never trips the breaker for it.
static NSString *LCRedirectFailureMessage(NSInteger status) {
    return [NSString stringWithFormat:
        LCLocalized(@"Translation endpoint redirected (HTTP %ld); check the API base URL"),
        (long)status];
}

#pragma mark - Concurrent translation request cap

/// FIFO gate for chat-completions requests: at most
/// kMaxConcurrentTranslationRequests in flight globally, the
/// rest queue in arrival order. Deliberately asynchronous (no
/// semaphore wait): callers run on the main queue, and blocking
/// it until a slot frees would freeze the UI for up to the
/// request timeout. State lives only on the serial gate queue.
/// A queued request's timeout starts when it actually starts,
/// not while it waits. The models fetch is not gated: it is a
/// single user-initiated request and must not queue behind a
/// page of auto-translating rows (its body is still capped).
static dispatch_queue_t LCTranslationGateQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create(
            "LCAppUpdater.TranslationGate", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

/// Gate state; touched only on LCTranslationGateQueue.
static NSUInteger LCActiveTranslationRequests;
static NSMutableArray<void (^)(void)> *LCPendingTranslationStarts;

static void LCAcquireTranslationSlot(void (^start)(void),
                                     void (^reject)(void)) {
    dispatch_async(LCTranslationGateQueue(), ^{
        if (LCActiveTranslationRequests <
                kMaxConcurrentTranslationRequests) {
            LCActiveTranslationRequests++;
            start();
            return;
        }
        if (LCPendingTranslationStarts.count >=
                kMaxPendingTranslationRequests) {
            // Queue full: fail fast instead of queueing
            // behind stale auto-translate requests. Auto
            // failures are silent; manual ones can retry.
            reject();
            return;
        }
        if (!LCPendingTranslationStarts) {
            LCPendingTranslationStarts = [NSMutableArray array];
        }
        [LCPendingTranslationStarts addObject:[start copy]];
    });
}

/// Release one slot and start queued requests while slots are
/// free. Callers release before running their completion, so a
/// split-retry half re-queues fairly behind earlier arrivals
/// instead of holding its parent's slot (no self-deadlock: a
/// chunk never waits on a request that needs its own slot).
static void LCReleaseTranslationSlot(void) {
    dispatch_async(LCTranslationGateQueue(), ^{
        if (LCActiveTranslationRequests > 0) {
            LCActiveTranslationRequests--;
        }
        while (LCActiveTranslationRequests <
                   kMaxConcurrentTranslationRequests &&
               LCPendingTranslationStarts.count) {
            void (^next)(void) = LCPendingTranslationStarts.firstObject;
            [LCPendingTranslationStarts removeObjectAtIndex:0];
            LCActiveTranslationRequests++;
            next();
        }
    });
}

/// HTTP status, or -1 when the response is not an HTTP response
/// (never cast blindly: a non-HTTP response has no statusCode).
static NSInteger LCHTTPStatus(NSURLResponse *response) {
    return [response isKindOfClass:[NSHTTPURLResponse class]]
        ? ((NSHTTPURLResponse *)response).statusCode : -1;
}

static BOOL LCIsHTTPSuccess(NSInteger status) {
    return status >= 200 && status < 300;
}

/// Provider Retry-After delay from a response, -1 when
/// absent/unparseable. An explicit "0" (or fractional
/// short delay) is a real instruction to retry now, not
/// an absent header: returning 0 for both made the
/// breaker impose its fixed 60s anyway. Header-name
/// lookup is case-insensitive (allHeaderFields
/// canonicalization varies by gateway/proxy).
static NSTimeInterval LCRetryAfterFromResponse(
        NSURLResponse *response) {
    if (![response isKindOfClass:[NSHTTPURLResponse class]]) {
        return -1;
    }
    NSDictionary *headers =
        ((NSHTTPURLResponse *)response).allHeaderFields;
    for (id key in headers) {
        if ([key isKindOfClass:[NSString class]] &&
            [(NSString *)key caseInsensitiveCompare:
                @"Retry-After"] == NSOrderedSame &&
            [headers[key] isKindOfClass:[NSString class]]) {
            NSTimeInterval delay =
                LCUpdaterTranslationRetryAfterDelay(
                    headers[key], [NSDate date]);
            if (delay > 0) {
                return delay;
            }
            NSString *value = [headers[key]
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet
                        whitespaceAndNewlineCharacterSet]];
            NSScanner *scanner =
                [NSScanner scannerWithString:value ?: @""];
            double numeric = 0;
            return ([scanner scanDouble:&numeric] &&
                    scanner.isAtEnd && numeric >= 0)
                ? 0
                : -1;
        }
    }
    return -1;
}

#pragma mark - Response parsing

static id LCParseJSON(NSData *data) {
    return data.length
        ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
        : nil;
}

/// Provider error detail bounded to kMaxProviderErrorCharacters
/// (ellipsis included), cut on a composed-character boundary
/// so a surrogate pair / grapheme is never split. Applied at
/// parse time, before classification, breaker storage, alert
/// coalescing, and display all copy the text.
static NSString *LCTruncatedText(NSString *detail,
                                 NSUInteger limit) {
    if (detail.length <= limit) {
        return detail;
    }
    NSUInteger cut = limit - 1;
    // The composed sequence containing the cut index: if it
    // starts before the cut it straddles it, so the prefix
    // ends where that sequence begins (dropped whole, never
    // split); if it starts exactly at the cut, the prefix
    // is the full cut.
    NSRange sequence =
        [detail rangeOfComposedCharacterSequenceAtIndex:cut];
    NSUInteger prefix = sequence.location < cut
        ? sequence.location : cut;
    return [[detail substringToIndex:prefix]
        stringByAppendingString:@"…"];
}

static NSString *LCTruncatedProviderError(NSString *detail) {
    return LCTruncatedText(detail, kMaxProviderErrorCharacters);
}

/// Every spelling of an exact secret a provider/gateway
/// error echo could carry: verbatim, JSON-escaped,
/// \u-escaped (non-ASCII style and full, either hex
/// case), percent-encoded (unreserved-allowed and
/// alphanumeric-only and every-byte, either hex case),
/// base64 (standard/URL-safe, padded or not, folded),
/// and hex. Mirrors the diagnostics spellings; the two
/// modules cannot share code without a link dependency
/// the host tests do not carry.
static NSArray<NSString *> *LCProviderSecretSpellings(
        NSString *secret) {
    NSMutableSet<NSString *> *spellings = [NSMutableSet set];
    [spellings addObject:secret];
    NSData *json = [NSJSONSerialization
        dataWithJSONObject:@[secret] options:0 error:nil];
    if (json) {
        NSString *encoded = [[NSString alloc] initWithData:json
            encoding:NSUTF8StringEncoding];
        if (encoded.length > 4) {
            NSString *body = [encoded substringWithRange:
                NSMakeRange(2, encoded.length - 4)];
            [spellings addObject:body];
            [spellings addObject:
                [body stringByReplacingOccurrencesOfString:@"/"
                                                withString:@"\\/"]];
        }
    }
    NSMutableString *unicode = [NSMutableString string];
    NSMutableString *unicodeFull = [NSMutableString string];
    NSMutableString *unicodeFullUpper = [NSMutableString string];
    for (NSUInteger i = 0; i < secret.length; i++) {
        unichar c = [secret characterAtIndex:i];
        if (c < 0x20 || c > 0x7E || c == '"' || c == '\\') {
            [unicode appendFormat:@"\\u%04x", c];
        } else {
            [unicode appendFormat:@"%C", c];
        }
        [unicodeFull appendFormat:@"\\u%04x", c];
        [unicodeFullUpper appendFormat:@"\\u%04X", c];
    }
    [spellings addObject:unicode];
    [spellings addObject:unicodeFull];
    [spellings addObject:unicodeFullUpper];
    for (NSCharacterSet *allowed in @[
             [NSCharacterSet characterSetWithCharactersInString:
                 @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
                 @"abcdefghijklmnopqrstuvwxyz0123456789-._~"],
             [NSCharacterSet alphanumericCharacterSet]]) {
        NSString *percent = [secret
            stringByAddingPercentEncodingWithAllowedCharacters:
                allowed];
        if (!percent.length) {
            continue;
        }
        [spellings addObject:percent];
        NSMutableString *percentLower =
            [NSMutableString stringWithCapacity:percent.length];
        for (NSUInteger i = 0; i < percent.length; i++) {
            unichar c = [percent characterAtIndex:i];
            if (c == '%' && i + 2 < percent.length) {
                [percentLower appendFormat:@"%%%@",
                    [[percent substringWithRange:
                        NSMakeRange(i + 1, 2)] lowercaseString]];
                i += 2;
            } else {
                [percentLower appendFormat:@"%C", c];
            }
        }
        [spellings addObject:percentLower];
    }
    NSData *utf8 = [secret dataUsingEncoding:NSUTF8StringEncoding];
    if (utf8.length) {
        const unsigned char *bytes = utf8.bytes;
        NSMutableString *percentAll = [NSMutableString string];
        NSMutableString *percentAllLower = [NSMutableString string];
        NSMutableString *hexLower = [NSMutableString string];
        NSMutableString *hexUpper = [NSMutableString string];
        for (NSUInteger i = 0; i < utf8.length; i++) {
            [percentAll appendFormat:@"%%%02X", bytes[i]];
            [percentAllLower appendFormat:@"%%%02x", bytes[i]];
            [hexLower appendFormat:@"%02x", bytes[i]];
            [hexUpper appendFormat:@"%02X", bytes[i]];
        }
        [spellings addObject:percentAll];
        [spellings addObject:percentAllLower];
        if (secret.length >= 8) {
            [spellings addObject:hexLower];
            [spellings addObject:hexUpper];
        }
        NSString *base64 = [utf8 base64EncodedStringWithOptions:0];
        if (base64.length) {
            NSString *urlSafe = [[base64
                stringByReplacingOccurrencesOfString:@"+"
                                          withString:@"-"]
                stringByReplacingOccurrencesOfString:@"/"
                                          withString:@"_"];
            NSMutableArray<NSString *> *candidates =
                [NSMutableArray array];
            for (NSString *candidate in @[base64, urlSafe]) {
                [candidates addObject:candidate];
                NSUInteger end = candidate.length;
                while (end > 0 &&
                       [candidate characterAtIndex:end - 1] == '=') {
                    end--;
                }
                if (end >= 4 && end < candidate.length) {
                    [candidates addObject:
                        [candidate substringToIndex:end]];
                }
            }
            for (NSString *candidate in candidates) {
                [spellings addObject:candidate];
                for (NSNumber *width in @[@64, @76]) {
                    if (candidate.length <=
                            width.unsignedIntegerValue) {
                        continue;
                    }
                    for (NSString *newline in @[@"\n", @"\r\n"]) {
                        NSMutableString *folded =
                            [NSMutableString string];
                        NSUInteger offset = 0;
                        while (offset < candidate.length) {
                            NSUInteger chunk = MIN(
                                width.unsignedIntegerValue,
                                candidate.length - offset);
                            if (offset) {
                                [folded appendString:newline];
                            }
                            [folded appendString:
                                [candidate substringWithRange:
                                    NSMakeRange(offset, chunk)]];
                            offset += chunk;
                        }
                        [spellings addObject:folded];
                    }
                }
            }
        }
    }
    // Longest first: an unpadded base64 spelling is a
    // prefix of the padded one, and replacing it first
    // would leave the padding behind ("k=***=="). Set
    // order is unspecified, so sort explicitly.
    return [[spellings allObjects]
        sortedArrayUsingComparator:^NSComparisonResult(
            NSString *a, NSString *b) {
            if (a.length != b.length) {
                return a.length > b.length
                           ? NSOrderedAscending
                           : NSOrderedDescending;
            }
            return [a compare:b];
        }];
}

static BOOL LCDataContainsSecret(NSData *data,
                                 NSArray<NSString *> *secrets) {
    if (!data.length) {
        return NO;
    }
    for (id secret in secrets ?: @[]) {
        if (![secret isKindOfClass:[NSString class]] ||
            [(NSString *)secret length] < 4) {
            continue;
        }
        NSData *needle = [(NSString *)secret
            dataUsingEncoding:NSUTF8StringEncoding];
        if (needle.length &&
            [data rangeOfData:needle options:0
                        range:NSMakeRange(0, data.length)]
                    .location != NSNotFound) {
            return YES;
        }
    }
    return NO;
}

/// One token judged by its decoded form: partial
/// percent-encoding, partial \u escapes, and
/// base64/hex embedding at any offset have no enumerable
/// spelling, but decoding the token and searching for
/// the exact secret catches all of them.
static BOOL LCTokenDecodesToSecret(
        NSString *token, NSArray<NSString *> *secrets) {
    // Fast path for ordinary prose tokens (the common case
    // in a long translation): no percent/\u encoding to
    // undo and too short to be an encoded blob. A plain
    // exact secret was already removed by the spelling
    // pass before this token pass runs.
    BOOL encodedForm = [token containsString:@"%"] ||
        [token containsString:@"\\u"] ||
        [token containsString:@"\\U"];
    if (!encodedForm && token.length < 16) {
        return NO;
    }
    NSString *decoded = token;
    for (NSUInteger round = 0; round < 4; round++) {
        NSString *next =
            [decoded stringByRemovingPercentEncoding];
        if (!next || [next isEqualToString:decoded]) {
            break;
        }
        decoded = next;
    }
    if ([decoded containsString:@"\\u"] ||
        [decoded containsString:@"\\U"]) {
        NSMutableString *unescaped =
            [NSMutableString stringWithCapacity:decoded.length];
        NSUInteger i = 0;
        while (i < decoded.length) {
            unichar c = [decoded characterAtIndex:i];
            if (c == '\\' && i + 5 < decoded.length &&
                ([decoded characterAtIndex:i + 1] == 'u' ||
                 [decoded characterAtIndex:i + 1] == 'U')) {
                NSString *hex = [decoded substringWithRange:
                    NSMakeRange(i + 2, 4)];
                NSScanner *scanner =
                    [NSScanner scannerWithString:hex];
                unsigned int value = 0;
                if ([scanner scanHexInt:&value] &&
                    scanner.isAtEnd) {
                    [unescaped appendFormat:@"%C",
                        (unichar)value];
                    i += 6;
                    continue;
                }
            }
            [unescaped appendFormat:@"%C", c];
            i++;
        }
        decoded = unescaped;
    }
    for (id secret in secrets ?: @[]) {
        if ([secret isKindOfClass:[NSString class]] &&
            [(NSString *)secret length] >= 4 &&
            [decoded containsString:secret]) {
            return YES;
        }
    }
    if (token.length < 16 || token.length > 16384) {
        return NO;
    }
    // Candidate spellings to decode: the token itself, its
    // maximal encoded-alphabet runs (trailing punctuation
    // and separators like ':'/',' fall away), and the
    // suffix after a short name prefix glued on with
    // '='/'-'/'_' ("k=<base64>", "token-<hex>"): the
    // whole-token decode fails on the mid-string '=',
    // which is exactly how a gateway echoes a key back.
    // A candidate only counts when its decoding actually
    // contains a known secret, so extra candidates cannot
    // scrub prose. Prefix length is bounded (a name, not
    // half the blob), keeping the candidate count small.
    NSMutableArray<NSString *> *candidates =
        [NSMutableArray arrayWithObject:token];
    NSCharacterSet *encodedChars = [NSCharacterSet
        characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZ"
            @"abcdefghijklmnopqrstuvwxyz0123456789+/=_-"];
    for (NSString *run in [token
             componentsSeparatedByCharactersInSet:
                 [encodedChars invertedSet]]) {
        if (run.length >= 16 && ![candidates containsObject:run]) {
            [candidates addObject:run];
        }
    }
    for (NSString *base in [candidates copy]) {
        NSUInteger scan = MIN(base.length, (NSUInteger)33);
        for (NSUInteger i = 1; i < scan; i++) {
            unichar c = [base characterAtIndex:i];
            if (c != '=' && c != '-' && c != '_') {
                continue;
            }
            NSString *suffix =
                [base substringFromIndex:i + 1];
            if (suffix.length >= 16 &&
                ![candidates containsObject:suffix]) {
                [candidates addObject:suffix];
            }
        }
    }
    static NSRegularExpression *hexRegex;
    static dispatch_once_t hexOnce;
    dispatch_once(&hexOnce, ^{
        hexRegex = [NSRegularExpression
            regularExpressionWithPattern:@"^[0-9A-Fa-f]+$"
                                 options:0 error:nil];
    });
    static NSRegularExpression *base64Regex;
    static dispatch_once_t base64Once;
    dispatch_once(&base64Once, ^{
        base64Regex = [NSRegularExpression
            regularExpressionWithPattern:
                @"^[A-Za-z0-9+/=_-]+$" options:0 error:nil];
    });
    for (NSString *candidate in candidates) {
        if (candidate.length < 16 ||
            candidate.length > 16384) {
            continue;
        }
        // Hex candidate.
        if (candidate.length % 2 == 0 && hexRegex &&
            [hexRegex firstMatchInString:candidate options:0
                range:NSMakeRange(0, candidate.length)]) {
            NSMutableData *bytes = [NSMutableData
                dataWithCapacity:candidate.length / 2];
            BOOL valid = YES;
            for (NSUInteger i = 0;
                 i + 1 < candidate.length; i += 2) {
                NSScanner *scanner = [NSScanner
                    scannerWithString:[candidate
                        substringWithRange:NSMakeRange(i, 2)]];
                unsigned int value = 0;
                if (![scanner scanHexInt:&value] ||
                    !scanner.isAtEnd) {
                    valid = NO;
                    break;
                }
                unsigned char byte = (unsigned char)value;
                [bytes appendBytes:&byte length:1];
            }
            if (valid && LCDataContainsSecret(bytes, secrets)) {
                return YES;
            }
        }
        // Base64 candidate (standard or URL-safe, padded
        // or not).
        if (base64Regex &&
            [base64Regex firstMatchInString:candidate options:0
                range:NSMakeRange(0, candidate.length)]) {
            NSString *standard = [[candidate
                stringByReplacingOccurrencesOfString:@"-"
                                          withString:@"+"]
                stringByReplacingOccurrencesOfString:@"_"
                                          withString:@"/"];
            NSUInteger remainder = standard.length % 4;
            if (remainder != 1) {
                if (remainder) {
                    standard = [standard
                        stringByPaddingToLength:
                            standard.length + (4 - remainder)
                        withString:@"=" startingAtIndex:0];
                }
                NSData *data = [[NSData alloc]
                    initWithBase64EncodedString:standard
                                        options:0];
                if (LCDataContainsSecret(data, secrets)) {
                    return YES;
                }
            }
        }
    }
    return NO;
}

static NSString *LCScrubbedTextWithSpellings(
    NSString *text, NSArray<NSString *> *spellings,
    NSArray<NSString *> *usable);

/// Usable secrets + their spellings, generated once per
/// scrub batch (error detail + 3 metadata fields, model
/// ids): spelling generation is the expensive part.
static void LCUsableSecretsAndSpellings(
        NSArray<NSString *> *secrets,
        NSArray<NSString *> **usableOut,
        NSArray<NSString *> **spellingsOut) {
    NSMutableArray<NSString *> *usable = [NSMutableArray array];
    for (id secret in secrets ?: @[]) {
        if ([secret isKindOfClass:[NSString class]] &&
            [(NSString *)secret length] >= 4) {
            [usable addObject:secret];
        }
    }
    NSMutableArray<NSString *> *spellings =
        [NSMutableArray array];
    for (NSString *secret in usable) {
        [spellings addObjectsFromArray:
            LCProviderSecretSpellings(secret)];
    }
    // Global length-descending order, not per-secret: with
    // prefix-related secrets ("abcd1234" and
    // "abcd1234wxyz9876") replacing the short one's spelling
    // first left the long secret's tail in the text. The
    // per-secret sort inside LCProviderSecretSpellings only
    // orders one secret's own spellings.
    [spellings sortUsingComparator:^NSComparisonResult(
                   NSString *a, NSString *b) {
        if (a.length != b.length) {
            return a.length > b.length ? NSOrderedAscending
                                       : NSOrderedDescending;
        }
        return [a compare:b];
    }];
    *usableOut = usable;
    *spellingsOut = spellings;
}

NSString *LCUpdaterTranslationScrubbedProviderErrorText(
        NSString *text, NSArray<NSString *> *secrets) {
    if (!text.length) {
        return text ?: @"";
    }
    NSArray<NSString *> *usable = nil;
    NSArray<NSString *> *spellings = nil;
    LCUsableSecretsAndSpellings(secrets, &usable,
                                &spellings);
    if (!usable.count) {
        return text;
    }
    return LCScrubbedTextWithSpellings(text, spellings,
                                       usable);
}

/// Scrub with precomputed spellings (ParseModels checks
/// up to 1,000 ids against the same secrets; regenerating
/// spellings per id would dominate the fetch).
static NSString *LCScrubbedTextWithSpellings(
        NSString *text, NSArray<NSString *> *spellings,
        NSArray<NSString *> *usable) {
    NSString *result = text;
    for (NSString *spelling in spellings) {
        if (spelling.length >= 4) {
            result = [result
                stringByReplacingOccurrencesOfString:spelling
                                          withString:@"***"];
        }
    }
    // Token decode pass for the partial/offset forms no
    // spelling enumeration covers.
    static NSRegularExpression *tokenRegex;
    static dispatch_once_t tokenOnce;
    dispatch_once(&tokenOnce, ^{
        tokenRegex = [NSRegularExpression
            regularExpressionWithPattern:@"[^\\s<>\"']+"
                                 options:0 error:nil];
    });
    if (tokenRegex) {
        NSMutableString *scrubbed = [NSMutableString string];
        NSUInteger cursor = 0;
        for (NSTextCheckingResult *match in
                 [tokenRegex matchesInString:result options:0
                    range:NSMakeRange(0, result.length)]) {
            NSRange range = match.range;
            if (range.location < cursor) {
                continue;
            }
            NSString *token = [result substringWithRange:range];
            if (!LCTokenDecodesToSecret(token, usable)) {
                continue;
            }
            [scrubbed appendString:[result substringWithRange:
                NSMakeRange(cursor, range.location - cursor)]];
            [scrubbed appendString:@"***"];
            cursor = range.location + range.length;
        }
        [scrubbed appendString:
            [result substringFromIndex:cursor]];
        result = scrubbed;
    }
    return result;
}

/// One provider error metadata field (code/status/type) as
/// bounded text, or nil. Strings and numbers only (Gemini
/// sends a numeric code plus a string status; OpenAI sends
/// string code/type); nested/array values are not detail.
static NSString *LCProviderErrorField(
        id value, NSArray<NSString *> *spellings,
        NSArray<NSString *> *usable) {
    if ([value isKindOfClass:[NSString class]]) {
        NSString *trimmed = LCTrimmed(value);
        if (!trimmed) {
            return nil;
        }
        // B2-m4: scrub before the 128-char cut, or a key
        // straddling it leaks its prefix.
        return LCTruncatedText(
            usable.count
                ? LCScrubbedTextWithSpellings(trimmed,
                                              spellings,
                                              usable)
                : trimmed,
            128);
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return ((NSNumber *)value).stringValue;
    }
    return nil;
}

/// API error message from a parsed body, or nil when the body has
/// no error field. Handles {"error":{"message":...}} and
/// {"error":"..."}; other shapes are a generic API error.
/// The provider's code/status/type fields ride along in the
/// detail ("message (code: …; status: …; type: …)"): they are
/// often the only machine-readable account/rate-limit signal
/// (insufficient_quota, invalid_api_key, API_KEY_INVALID,
/// rate_limit_error) when the human message is generic, and
/// breaker classification, alert coalescing, and display all
/// consume this one string. Fields missing from the error
/// object fall back to top-level code/status/type. The whole
/// detail stays within the 512-character bound with the
/// metadata preserved: the message is truncated to fit it,
/// never the other way round.
/// Google APIs wrap errors in a top-level ARRAY
/// ([{"error": {...}}]) where OpenAI-compatible gateways
/// return the object directly. Unwrap the first dictionary
/// element so its error detail (message + code/status/type)
/// reaches classification/display instead of a generic
/// "Invalid response" that neither downgrades nor trips
/// the breaker correctly (#38). Non-error arrays unwrap to
/// nil: they are not a translation/model-list body either.
static NSDictionary *LCUnwrappedErrorDictionary(id parsed) {
    if ([parsed isKindOfClass:[NSDictionary class]]) {
        return parsed;
    }
    if ([parsed isKindOfClass:[NSArray class]]) {
        for (id element in (NSArray *)parsed) {
            if ([element isKindOfClass:[NSDictionary class]] &&
                ((NSDictionary *)element)[@"error"]) {
                return element;
            }
        }
    }
    return nil;
}

static NSString *LCAPIErrorMessage(NSDictionary *parsed) {
    id error = parsed[@"error"];
    if (!error || [error isKindOfClass:[NSNull class]]) {
        return nil;
    }
    NSString *detail = nil;
    NSDictionary *fields = nil;
    if ([error isKindOfClass:[NSDictionary class]]) {
        detail = LCTrimmed(error[@"message"]);
        fields = error;
    } else if ([error isKindOfClass:[NSString class]]) {
        detail = LCTrimmed(error);
    } else {
        return LCLocalized(@"API error");
    }
    // B2-m4: a provider/gateway error echoing the user's
    // own key verbatim must not carry it into UI alerts,
    // breaker storage, or alert coalescing keys. Scrub
    // every stored key (all providers + legacy) from the
    // detail and metadata before any truncation.
    NSArray<NSString *> *ownKeys =
        LCUpdaterTranslationAllStoredAPIKeys();
    NSArray<NSString *> *usable = nil;
    NSArray<NSString *> *spellings = nil;
    LCUsableSecretsAndSpellings(ownKeys, &usable,
                                &spellings);
    if (detail && usable.count) {
        detail = LCScrubbedTextWithSpellings(detail,
                                             spellings,
                                             usable);
    }
    NSMutableArray<NSString *> *meta = [NSMutableArray array];
    for (NSString *key in @[@"code", @"status", @"type"]) {
        NSString *value = LCProviderErrorField(
            fields[key], spellings, usable) ?:
            LCProviderErrorField(parsed[key], spellings,
                                 usable);
        // A field repeating the message adds nothing.
        if (value.length && ![value isEqualToString:detail]) {
            [meta addObject:[NSString stringWithFormat:
                @"%@: %@", key, value]];
        }
    }
    if (!meta.count) {
        return detail ? LCTruncatedProviderError(detail)
                      : LCLocalized(@"API error");
    }
    NSString *suffix = [NSString stringWithFormat:@"(%@)",
        [meta componentsJoinedByString:@"; "]];
    if (!detail.length) {
        return LCTruncatedProviderError(suffix);
    }
    NSUInteger budget = kMaxProviderErrorCharacters >
            suffix.length + 1
        ? kMaxProviderErrorCharacters - suffix.length - 1
        : 0;
    NSString *head = budget
        ? LCTruncatedText(detail, budget) : @"";
    return head.length
        ? [NSString stringWithFormat:@"%@ %@", head, suffix]
        : LCTruncatedProviderError(suffix);
}

/// A content part carries translation text only when its type
/// is absent (some gateways omit it) or explicitly text /
/// output_text. Any other type (refusal, image, reasoning, a
/// non-string) must never be presented as the translation.
static BOOL LCContentPartIsText(NSDictionary *part) {
    id type = part[@"type"];
    return !type || [type isEqual:@"text"] ||
           [type isEqual:@"output_text"];
}

/// Text from a message/delta `content` value: a string, an array
/// of content parts (text parts joined in order), or a single
/// content-part object. Returns nil with *invalid NO for merely
/// empty content (absent/null/empty/whitespace, no text parts,
/// an empty text part) — the caller may then fall back to the
/// delta — and nil with *invalid YES for malformed content (a
/// number, a single part of a non-text type), which no fallback
/// may mask.
static NSString *LCTextFromContent(id content, BOOL *invalid) {
    *invalid = NO;
    if (!content || [content isKindOfClass:[NSNull class]]) {
        return nil;
    }
    if ([content isKindOfClass:[NSString class]]) {
        // Length before the trim copy: an over-cap string is
        // invalid, never materialized again downstream.
        if (((NSString *)content).length >
            kMaxTranslatedCharactersPerResponse) {
            *invalid = YES;
            return nil;
        }
        return LCTrimmed(content);
    }
    if ([content isKindOfClass:[NSArray class]]) {
        NSMutableString *joined = [NSMutableString string];
        for (id part in (NSArray *)content) {
            if (![part isKindOfClass:[NSDictionary class]] ||
                !LCContentPartIsText(part)) {
                continue;
            }
            if ([part[@"text"] isKindOfClass:[NSString class]]) {
                NSString *piece = part[@"text"];
                // Incremental cap: joining first and checking
                // after retained the whole unbounded join
                // (x4 concurrent) before any bound applied.
                if (!LCUpdaterTranslationOutputWithinLimit(
                        joined.length, piece.length,
                        kMaxTranslatedCharactersPerResponse)) {
                    *invalid = YES;
                    return nil;
                }
                [joined appendString:piece];
            }
        }
        return LCTrimmed(joined);
    }
    if ([content isKindOfClass:[NSDictionary class]]) {
        // Single content-part object instead of an array: same
        // type rule as array parts (a refusal/reasoning object
        // is not a translation).
        if (!LCContentPartIsText(content)) {
            *invalid = YES;
            return nil;
        }
        id piece = content[@"text"];
        if ([piece isKindOfClass:[NSString class]] &&
            [(NSString *)piece length] >
                kMaxTranslatedCharactersPerResponse) {
            *invalid = YES;
            return nil;
        }
        return LCTrimmed(piece);
    }
    *invalid = YES;
    return nil;
}

NSString *LCUpdaterTranslationParseResponse(NSData *data,
                                            NSString **errorMessage) {
    // A translation is bounded by max_tokens; an unbounded body
    // (proxy error page, thought-signature payload) must not be
    // parsed into memory on the completion queue. (The download
    // itself is already capped while streaming; this keeps the
    // parser safe for any caller-supplied body.)
    if (data.length > kMaxResponseBytes) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"Invalid response");
        }
        return nil;
    }
    id parsed = LCParseJSON(data);
    NSDictionary *errorDictionary =
        LCUnwrappedErrorDictionary(parsed);
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        if (errorMessage) {
            *errorMessage = errorDictionary
                ? LCAPIErrorMessage(errorDictionary)
                : LCLocalized(@"Invalid response");
        }
        return nil;
    }
    NSString *apiError = LCAPIErrorMessage(parsed);
    if (apiError) {
        if (errorMessage) {
            *errorMessage = apiError;
        }
        return nil;
    }
    id choices = parsed[@"choices"];
    if (![choices isKindOfClass:[NSArray class]]) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"Invalid response");
        }
        return nil;
    }
    if (!((NSArray *)choices).count) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"Empty translation");
        }
        return nil;
    }
    id first = ((NSArray *)choices).firstObject;
    if (![first isKindOfClass:[NSDictionary class]]) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"Invalid response");
        }
        return nil;
    }
    // Only a known-normal finish may present/cache content.
    // Truncated output (length/max_tokens) is the split-retry
    // signal; any other non-normal reason (content_filter,
    // SAFETY, refusal, tool_calls, an unknown value, or a
    // non-string) may carry partial content and must never be
    // presented or cached as a complete translation. Absent,
    // null, or empty means the gateway did not report one.
    id finishReason = first[@"finish_reason"];
    NSString *reason = [finishReason isKindOfClass:[NSString class]]
        ? LCTrimmed(finishReason).lowercaseString : nil;
    if (finishReason && ![finishReason isKindOfClass:[NSNull class]] &&
        reason) {
        static NSSet<NSString *> *normalReasons;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            normalReasons = [NSSet setWithArray:@[
                @"stop", @"end_turn", @"stop_sequence", @"eos",
                @"complete", @"completed", @"done", @"finish",
                @"finished",
            ]];
        });
        if ([reason isEqualToString:@"length"] ||
            [reason isEqualToString:@"max_tokens"]) {
            if (errorMessage) {
                // English key, not localized text: the caller
                // matches it to drive split-and-retry, which must
                // work in any UI language. Localized at
                // presentation time.
                *errorMessage =
                    @"Translation truncated (output limit reached)";
            }
            return nil;
        }
        if (![normalReasons containsObject:reason]) {
            if (errorMessage) {
                *errorMessage = LCLocalized(@"Invalid response");
            }
            return nil;
        }
    } else if (finishReason &&
               ![finishReason isKindOfClass:[NSNull class]] &&
               ![finishReason isKindOfClass:[NSString class]]) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"Invalid response");
        }
        return nil;
    }
    // Some OpenAI-compatible gateways (Gemini included) answer
    // with a delta-shaped choice even non-streaming, and some
    // send an empty message alongside a populated delta. Fall
    // back to the delta whenever the message yields no text —
    // but never when the message content is malformed, which a
    // delta must not mask.
    id message = first[@"message"];
    NSString *text = nil;
    BOOL invalid = NO;
    if ([message isKindOfClass:[NSDictionary class]]) {
        text = LCTextFromContent(message[@"content"], &invalid);
    }
    if (!text && !invalid) {
        id delta = first[@"delta"];
        if ([delta isKindOfClass:[NSDictionary class]]) {
            text = LCTextFromContent(delta[@"content"], &invalid);
        } else if (delta && ![delta isKindOfClass:[NSNull class]]) {
            invalid = YES; // malformed delta, empty message
        } else if (![message isKindOfClass:[NSDictionary class]]) {
            // No usable message and no delta (message absent,
            // null, or a non-object): malformed, not empty. An
            // empty message object with no delta is merely an
            // empty translation, handled below.
            invalid = YES;
        }
    }
    if (invalid) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"Invalid response");
        }
        return nil;
    }
    if (text.length > kMaxTranslatedCharactersPerResponse) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"Invalid response");
        }
        return nil;
    }
    if (text) {
        // A gateway echoing the user's key as (part of)
        // the translation must not carry it into the UI
        // or the plaintext translation cache.
        text = LCUpdaterTranslationScrubbedProviderErrorText(
            text, LCUpdaterTranslationAllStoredAPIKeys());
    }
    if (!text && errorMessage) {
        *errorMessage = LCLocalized(@"Empty translation");
    }
    return text;
}

static NSString *LCNormalizedModelID(NSString *model);

NSArray<NSString *> *LCUpdaterTranslationParseModels(NSData *data,
                                                     NSString **errorMessage) {
    // Same bound as the translation response: a model list is
    // small; an unbounded body (proxy error page, hostile
    // gateway) must not be parsed into memory.
    if (data.length > kMaxResponseBytes) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"Invalid response");
        }
        return nil;
    }
    id parsed = LCParseJSON(data);
    NSDictionary *errorDictionary =
        LCUnwrappedErrorDictionary(parsed);
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        if (errorMessage) {
            *errorMessage = errorDictionary
                ? LCAPIErrorMessage(errorDictionary)
                : LCLocalized(@"Invalid response");
        }
        return nil;
    }
    NSString *apiError = LCAPIErrorMessage(parsed);
    if (apiError) {
        if (errorMessage) {
            *errorMessage = apiError;
        }
        return nil;
    }
    id entries = parsed[@"data"];
    if (![entries isKindOfClass:[NSArray class]]) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"Invalid response");
        }
        return nil;
    }
    // Bounded retention: at most kMaxModelCount ids, each at
    // most kMaxModelIDCharacters, deduped through a set (the
    // old containsObject: scan was O(n^2) on a gateway
    // returning tens of thousands of entries). The body is
    // already byte-capped; this bounds what is kept, sorted,
    // and handed to the model picker.
    NSMutableArray<NSString *> *models = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSArray<NSString *> *ownKeys =
        LCUpdaterTranslationAllStoredAPIKeys();
    NSMutableArray<NSString *> *ownSpellings =
        [NSMutableArray array];
    for (NSString *secret in ownKeys) {
        if (secret.length >= 4) {
            [ownSpellings addObjectsFromArray:
                LCProviderSecretSpellings(secret)];
        }
    }
    for (id entry in (NSArray *)entries) {
        if (models.count >= kMaxModelCount) {
            break;
        }
        if (![entry isKindOfClass:[NSDictionary class]]) {
            continue;
        }
        NSString *modelId = LCNormalizedModelID(LCTrimmed(entry[@"id"]));
        // A gateway echoing the user's key as a model id:
        // drop it, or selecting it would persist the key
        // as the model value (defaults + config backup).
        if (modelId.length && ownSpellings.count &&
            ![LCScrubbedTextWithSpellings(modelId, ownSpellings,
                                          ownKeys)
                isEqualToString:modelId]) {
            continue;
        }
        if (modelId.length &&
            modelId.length <= kMaxModelIDCharacters &&
            ![seen containsObject:modelId]) {
            [seen addObject:modelId];
            [models addObject:modelId];
        }
    }
    if (!models.count) {
        if (errorMessage) {
            *errorMessage = LCLocalized(@"No models returned");
        }
        return nil;
    }
    [models sortUsingSelector:@selector(localizedStandardCompare:)];
    return models;
}

/// User-presentable failure for a non-2xx / unparseable response,
/// preferring the API's own error text when present.
static NSString *LCFailureMessage(NSInteger status, NSString *detail) {
    // Generic parse failures add nothing next to the status; only
    // the API's own error text is worth appending.
    if ([detail isEqualToString:LCLocalized(@"Invalid response")] ||
        [detail isEqualToString:LCLocalized(@"Empty translation")] ||
        [detail isEqualToString:LCLocalized(@"No models returned")]) {
        detail = nil;
    }
    if (status < 0) {
        return detail.length ? detail : LCLocalized(@"Invalid response");
    }
    return [NSString stringWithFormat:@"HTTP %ld%@",
        (long)status,
        detail.length ? [NSString stringWithFormat:@": %@", detail] : @""];
}

static void LCFetchModelsAttempt(
        void (^completion)(NSArray<NSString *> *, NSString *),
        NSUInteger attempt) {
    // No new request starts mid-batch, and the base/key are
    // captured only once the batch settles: capturing a
    // transient mid-batch provider/base/key pairing is
    // exactly what the batch exists to prevent.
    uint64_t batchGeneration = LCCurrentBatchGeneration();
    NSInteger deferral = LCDeferStartIfInConfigBatch(^{
        LCFetchModelsAttempt(completion, attempt + 1);
    });
    if (deferral == 1) {
        return;
    }
    if (deferral == 2) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(nil, LCLocalized(
                    @"Translation configuration changed"));
            }
        });
        return;
    }
    void (^finish)(NSArray<NSString *> *, NSString *) =
        ^(NSArray<NSString *> *models, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(models, error);
            }
        });
    };
    // Capture base/key now (the key read is gated on this base's
    // host): a settings change mid-flight must not pair this key
    // with a different host.
    // Provider/base/key reads are not atomic: a provider
    // switch between them paired the new key with the old
    // base (key leak to the old endpoint). A before/after
    // fingerprint compare alone still misses switch-and-
    // switch-back (ABA), so the fingerprint is built from
    // the CAPTURED provider/origin/key — exactly like the
    // translate path — and must equal the current one: an
    // ABA capture mixes fields from both configs and can
    // never equal either. Restarts are bounded: a config
    // flapping continuously must fail, not recurse forever.
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *base = LCUpdaterTranslationBaseURL();
    if (!base) {
        finish(nil, LCLocalized(@"No API base URL configured"));
        return;
    }
    NSString *apiKey = LCUpdaterTranslationAPIKeyRead();
    if (!apiKey) {
        finish(nil, LCLocalized(@"No API key configured"));
        return;
    }
    NSString *fetchFingerprint = LCUpdaterTranslationCacheKey(
        apiKey, provider,
        LCUpdaterTranslationOriginForBaseURL(base),
        @"models", @"fetch");
    if (![fetchFingerprint isEqualToString:
              LCCurrentFetchFingerprint()]) {
        if (attempt >= 8) {
            finish(nil, LCLocalized(
                @"Translation configuration changed"));
            return;
        }
        LCFetchModelsAttempt(completion, attempt + 1);
        return;
    }
    // Provider/base/key captured: rotating/deleting the key or
    // switching provider/base mid-flight cancels the fetch and
    // discards its result, so a model list from the old
    // endpoint is never offered under the new config.
    BOOL (^stillValid)(void) = ^BOOL {
        [LCConfigLock() lock];
        BOOL inBatch = LCConfigBatchDepth > 0;
        NSString *batchStart = LCConfigBatchStartFetchFingerprint;
        [LCConfigLock() unlock];
        if (inBatch) {
            // Only a fetch captured under the batch-start
            // config rides through; a transient capture dies.
            return [fetchFingerprint isEqualToString:
                        batchStart ?: @""];
        }
        return [fetchFingerprint isEqualToString:
                    LCCurrentFetchFingerprint()];
    };
    NSString *modelsBase = LCStripTrailingSlashes(base);
    if ([modelsBase hasSuffix:@"/chat/completions"]) {
        modelsBase = [modelsBase substringToIndex:
            modelsBase.length - @"/chat/completions".length];
    }
    NSURL *url = LCValidatedBaseURL(
        [modelsBase stringByAppendingString:@"/models"]);
    if (!url) {
        finish(nil, LCLocalized(@"Invalid API base URL"));
        return;
    }
    // Atomic depth/generation recheck at the actual start: a
    // batch that began (or began+ended) while capturing above
    // means the captured pairing may be transient; re-enter
    // through the defer gate instead of sending.
    if (!LCClaimStartOutsideBatch(batchGeneration)) {
        if (attempt >= 8) {
            finish(nil, LCLocalized(
                @"Translation configuration changed"));
            return;
        }
        LCFetchModelsAttempt(completion, attempt + 1);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 30;
    [request setValue:[@"Bearer " stringByAppendingString:apiKey]
        forHTTPHeaderField:@"Authorization"];
    // Streamed under the response cap: an over-cap body arrives as
    // nil data + response, so the parse below reports Invalid
    // response / the HTTP status without ever buffering it all.
    // Redirects are refused like translation requests: the key
    // is never replayed to another host/path.
    LCPerformCappedRequest(request, stillValid,
        ^(NSData *data, NSURLResponse *response,
          NSError *networkError) {
        if (!stillValid()) {
            finish(nil, LCLocalized(
                @"Translation configuration changed"));
            return;
        }
        if (networkError) {
            finish(nil, LCUpdaterLocalizedErrorMessage(networkError));
            return;
        }
        NSInteger status = LCHTTPStatus(response);
        if (LCUpdaterTranslationIsRedirectStatus(status)) {
            finish(nil, LCRedirectFailureMessage(status));
            return;
        }
        NSString *parseError = nil;
        NSArray<NSString *> *models =
            LCUpdaterTranslationParseModels(data, &parseError);
        if (!LCIsHTTPSuccess(status)) {
            finish(nil, LCFailureMessage(status, parseError));
            return;
        }
        if (!models) {
            finish(nil, parseError ?: LCLocalized(@"Invalid response"));
            return;
        }
        finish(models, nil);
    });
}

void LCUpdaterTranslationFetchModels(
        void (^completion)(NSArray<NSString *> *, NSString *)) {
    LCFetchModelsAttempt(completion, 0);
}

#pragma mark - Cache

NSString *LCUpdaterTranslationCacheKey(NSString *text, NSString *provider,
                                       NSString *origin,
                                       NSString *model,
                                       NSString *targetLanguage) {
    // Length-prefixed fields: a newline join let a crafted
    // model name collide across field boundaries and serve
    // another provider/model's cached translation. The
    // normalized origin is a field of its own: the same model
    // name on two custom endpoints must not serve each
    // other's cached translations. Existing cache entries
    // (pre-origin material) simply miss once under the new key.
    // Hash UTF-16LE code units, built by hand: a field
    // carrying a lone surrogate has no UTF-8 encoding, so
    // the old material data was nil and every such text
    // hashed the empty string — distinct notes collided
    // on one cache key (and one config fingerprint).
    // UTF-16LE preserves every code unit exactly, so the
    // key is never nil-material and lone-surrogate texts
    // stay distinct. (Keys change vs the UTF-8 material:
    // existing cache entries miss once.)
    NSMutableData *data = [NSMutableData data];
    // Model normalized here too: the cache key and every
    // config fingerprint built from it must treat
    // models/gemini-… and gemini-… as one config, however
    // the caller captured the id (#38).
    for (NSString *field in @[provider ?: @"", origin ?: @"",
                              LCNormalizedModelID(model) ?: @"",
                              targetLanguage ?: @"", text ?: @""]) {
        NSString *prefix = [NSString stringWithFormat:@"%lu:",
            (unsigned long)field.length];
        [data appendData:[prefix
            dataUsingEncoding:NSASCIIStringEncoding]];
        NSUInteger length = field.length;
        if (!length) {
            continue;
        }
        unichar *units = malloc(length * sizeof(unichar));
        if (!units) {
            continue;
        }
        [field getCharacters:units range:NSMakeRange(0, length)];
        for (NSUInteger i = 0; i < length; i++) {
            unsigned char bytes[2] = {
                (unsigned char)(units[i] & 0xFF),
                (unsigned char)(units[i] >> 8),
            };
            [data appendBytes:bytes length:2];
        }
        free(units);
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static NSURL *LCCacheFileURL(void) {
    NSURL *caches = [[NSFileManager defaultManager]
        URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    // v2: provider-scoped keys; pre-v2 entries (which could hold
    // truncated output cached as complete) are never read again.
    return [caches URLByAppendingPathComponent:
        @"LCAppUpdaterTranslationCache.v2.json"];
}

static NSLock *LCTranslationCacheLock(void) { static NSLock *lock; static dispatch_once_t once; dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; }); return lock; }
static NSUInteger LCCacheEntryBytes(NSString *key, NSString *value) {
    return [key lengthOfBytesUsingEncoding:NSUTF8StringEncoding] +
        [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
}

void LCUpdaterTranslationCacheEvictFIFOBytes(
    NSMutableDictionary<NSString *, NSString *> *cache,
    NSMutableArray<NSString *> *order,
    NSUInteger limit, NSUInteger byteLimit) {
    // Normalize order: keep known keys once, append unknown
    // cache keys sorted so legacy files evict deterministically.
    NSMutableArray<NSString *> *normalized = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id key in order ?: @[]) {
        if ([key isKindOfClass:[NSString class]] && cache[key] &&
            ![seen containsObject:key]) {
            [seen addObject:key];
            [normalized addObject:key];
        }
    }
    for (NSString *key in [cache.allKeys
             sortedArrayUsingSelector:@selector(compare:)]) {
        if (![seen containsObject:key]) {
            [normalized addObject:key];
        }
    }
    NSUInteger totalBytes = 0;
    for (NSString *key in normalized) {
        totalBytes += LCCacheEntryBytes(key, cache[key]);
    }
    while (normalized.count &&
           (cache.count > limit || totalBytes > byteLimit)) {
        NSString *oldest = normalized.firstObject;
        totalBytes -= LCCacheEntryBytes(oldest, cache[oldest]);
        [normalized removeObjectAtIndex:0];
        [cache removeObjectForKey:oldest];
    }
    [order removeAllObjects];
    [order addObjectsFromArray:normalized];
}

void LCUpdaterTranslationCacheEvictFIFO(
    NSMutableDictionary<NSString *, NSString *> *cache,
    NSMutableArray<NSString *> *order,
    NSUInteger limit) {
    LCUpdaterTranslationCacheEvictFIFOBytes(cache, order, limit,
                                            NSUIntegerMax);
}

/// Cache file: {"entries": {...}, "order": [oldest...]}.
/// Legacy plain-dictionary files load as entries with sorted-key
/// order and are rewritten in the new shape on next store.
static NSMutableDictionary<NSString *, NSString *> *LCLoadCacheFromDisk(
    NSMutableArray<NSString *> **outOrder) {
    // Runs on the cache IO queue, never under the cache lock
    // and never on the main thread: first-parse of a 2 MiB
    // JSON file on main was transition jank (#38). Refuse an
    // oversized file before reading/parsing it. Treated as
    // empty; the next store overwrites it.
    NSURL *cacheURL = LCCacheFileURL();
    NSDictionary *attributes = cacheURL.path
        ? [[NSFileManager defaultManager]
              attributesOfItemAtPath:cacheURL.path error:nil]
        : nil;
    NSData *data = attributes.fileSize > kCacheMaxFileBytes
        ? nil
        : [NSData dataWithContentsOfURL:cacheURL];
    id parsed = data ? [NSJSONSerialization JSONObjectWithData:data
                                                        options:0 error:nil] : nil;
    NSMutableDictionary<NSString *, NSString *> *cache =
        [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *order = [NSMutableArray array];
    if ([parsed isKindOfClass:[NSDictionary class]]) {
        NSDictionary *root = (NSDictionary *)parsed;
        NSDictionary *entries =
            [root[@"entries"] isKindOfClass:[NSDictionary class]] &&
            [root[@"order"] isKindOfClass:[NSArray class]]
                ? root[@"entries"] : root;
        // Keep string->string entries only; anything else in the
        // file (corruption, tampering) is dropped, never trusted.
        // A file claiming far more entries than the cache limit
        // is tampered (we never write >kCacheLimit): discard it
        // whole instead of keeping an arbitrary dictionary-order
        // subset that eviction then treats as authoritative.
        // Keys must be our own shape (64 lowercase hex): an
        // arbitrary key string would otherwise persist and be
        // rewritten forever.
        if (entries.count <= 5000) {
            NSCharacterSet *nonHex = [[NSCharacterSet
                characterSetWithCharactersInString:
                    @"0123456789abcdef"] invertedSet];
            for (id key in entries) {
                id value = entries[key];
                if ([key isKindOfClass:[NSString class]] &&
                    [(NSString *)key length] == 64 &&
                    [(NSString *)key
                        rangeOfCharacterFromSet:nonHex].location ==
                        NSNotFound &&
                    [value isKindOfClass:[NSString class]] &&
                    LCCacheEntryBytes(key, value) <=
                        kCacheMaxEntryBytes) {
                    cache[key] = value;
                }
            }
        }
        NSMutableSet<NSString *> *orderSeen = [NSMutableSet set];
        if (entries != root) {
            NSUInteger orderScanned = 0;
            for (id key in (NSArray *)root[@"order"]) {
                if (++orderScanned > 5000) {
                    break; // tampered order: bound the scan
                }
                if ([key isKindOfClass:[NSString class]] && cache[key] &&
                    ![orderSeen containsObject:key]) {
                    [orderSeen addObject:key];
                    [order addObject:key];
                }
            }
        }
        for (NSString *key in [cache.allKeys
                 sortedArrayUsingSelector:@selector(compare:)]) {
            if (![orderSeen containsObject:key]) {
                [order addObject:key];
            }
        }
    }
    // A tampered/oversized cache file must not load without
    // bound: evict to the same count + byte limits stores
    // enforce.
    LCUpdaterTranslationCacheEvictFIFOBytes(cache, order,
                                            kCacheLimit,
                                            kCacheMaxBytes);
    if (outOrder) {
        *outOrder = order;
    }
    return cache;
}

/// In-memory mirror of the cache file, loaded once per launch
/// off-main (guarded by LCTranslationCacheLock). Queries used
/// to re-read and re-parse the whole JSON file every time;
/// the first parse then happened on the main thread under
/// the lock. Now the load runs on a serial IO queue and
/// installs under the lock only if no clear intervened
/// (cache epoch unchanged); saves serialize+write on the
/// same queue from a snapshot taken under the lock, so file
/// IO never holds the lock and write order matches mutation
/// order (a clear's delete queues after earlier saves).
static NSMutableDictionary<NSString *, NSString *> *LCCacheEntries;
static NSMutableArray<NSString *> *LCCacheOrder;
static BOOL LCCacheLoaded;
static BOOL LCCacheLoading;
static NSMutableArray<void (^)(void)> *LCCacheLoadWaiters;
static dispatch_queue_t LCCacheIOQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create(
            "LCAppUpdater.TranslationCacheIO",
            DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}
static NSMutableDictionary<NSString *, NSString *> *LCInMemoryCacheLocked(
    NSMutableArray<NSString *> **outOrder) {
    if (!LCCacheEntries) {
        LCCacheEntries = [NSMutableDictionary dictionary];
        LCCacheOrder = [NSMutableArray array];
    }
    if (outOrder) {
        *outOrder = LCCacheOrder;
    }
    return LCCacheEntries;
}
static BOOL LCCacheIsLoaded(void) {
    [LCTranslationCacheLock() lock];
    BOOL loaded = LCCacheLoaded;
    [LCTranslationCacheLock() unlock];
    return loaded;
}
/// Ensure the disk cache is loaded (off-main), then run
/// `completion` on the main queue. Concurrent callers share
/// one load. A clear during the load wins: the loaded
/// entries are discarded, never resurrected. Waiters are
/// bounded (kMaxCacheLoadWaiters): past the cap `reject`
/// runs on the main queue instead of queueing.
static void LCEnsureCacheLoaded(void (^completion)(void),
                                void (^reject)(void)) {
    [LCTranslationCacheLock() lock];
    if (LCCacheLoaded) {
        [LCTranslationCacheLock() unlock];
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
        return;
    }
    if (!LCCacheLoadWaiters) {
        LCCacheLoadWaiters = [NSMutableArray array];
    }
    if (completion &&
        LCCacheLoadWaiters.count >= kMaxCacheLoadWaiters) {
        [LCTranslationCacheLock() unlock];
        if (reject) {
            dispatch_async(dispatch_get_main_queue(), reject);
        }
        return;
    }
    if (completion) {
        [LCCacheLoadWaiters addObject:[completion copy]];
    }
    if (LCCacheLoading) {
        [LCTranslationCacheLock() unlock];
        return;
    }
    LCCacheLoading = YES;
    uint64_t epoch = LCCurrentCacheEpoch();
    [LCTranslationCacheLock() unlock];
    dispatch_async(LCCacheIOQueue(), ^{
        NSMutableArray<NSString *> *loadedOrder = nil;
        NSMutableDictionary<NSString *, NSString *> *loaded =
            LCLoadCacheFromDisk(&loadedOrder);
        [LCTranslationCacheLock() lock];
        if (!LCCacheLoaded && epoch == LCCurrentCacheEpoch()) {
            LCCacheEntries = loaded;
            LCCacheOrder = loadedOrder ?: [NSMutableArray array];
            LCCacheLoaded = YES;
        }
        LCCacheLoading = NO;
        NSArray<void (^)(void)> *waiters =
            [LCCacheLoadWaiters copy];
        [LCCacheLoadWaiters removeAllObjects];
        [LCTranslationCacheLock() unlock];
        for (void (^waiter)(void) in waiters ?: @[]) {
            dispatch_async(dispatch_get_main_queue(), waiter);
        }
    });
}
/// Snapshot under the lock (caller holds it), serialize and
/// write outside it on the IO queue.
static void LCSaveCacheLocked(void) {
    NSDictionary *snapshot = [LCCacheEntries copy] ?: @{};
    NSArray *orderSnapshot = [LCCacheOrder copy] ?: @[];
    dispatch_async(LCCacheIOQueue(), ^{
        NSData *data = [NSJSONSerialization
            dataWithJSONObject:@{@"entries": snapshot,
                                 @"order": orderSnapshot}
                       options:0 error:nil];
        // Byte eviction keeps this well under the load cap;
        // never write a file the loader would refuse.
        if (data.length && data.length <= kCacheMaxFileBytes) {
            [data writeToURL:LCCacheFileURL() atomically:YES];
        }
    });
}

void LCUpdaterTranslationClearCache(void) {
    [LCTranslationCacheLock() lock];
    // Bump the cache epoch under the cache lock, before
    // clearing: a store either lands before this clear (and
    // is cleared with everything else) or sees the new epoch
    // and does not write back into the cleared cache.
    [LCConfigLock() lock];
    LCCacheEpoch++;
    [LCConfigLock() unlock];
    // Clearing never triggers the disk load: empty in-memory
    // state is authoritative now, and an in-flight load
    // discards its entries on the epoch check.
    [LCInMemoryCacheLocked(nil) removeAllObjects];
    [LCCacheOrder removeAllObjects];
    LCCacheLoaded = YES;
    // Delete on the IO queue, after any save already queued:
    // a queued older save must not recreate the file after
    // the clear. Enqueued under the lock so ordering matches
    // mutation order.
    dispatch_async(LCCacheIOQueue(), ^{
        NSFileManager *files = [NSFileManager defaultManager];
        [files removeItemAtURL:LCCacheFileURL() error:nil];
        // Also drop the unreachable pre-v2 cache file.
        NSURL *caches = [files URLsForDirectory:NSCachesDirectory
                                      inDomains:NSUserDomainMask]
                            .firstObject;
        [files removeItemAtURL:[caches URLByAppendingPathComponent:
            @"LCAppUpdaterTranslationCache.json"] error:nil];
    });
    [LCTranslationCacheLock() unlock];
}

static void LCStoreTranslation(NSString *text, NSString *targetLanguage,
                               NSString *provider, NSString *origin,
                               NSString *model, NSString *translated,
                               uint64_t cacheEpoch, uint64_t configEpoch,
                               NSString *configFingerprint) {
    // Oversized results are delivered but never cached: one
    // entry must not evict the whole cache or bloat every
    // whole-file rewrite.
    if ([translated lengthOfBytesUsingEncoding:
            NSUTF8StringEncoding] > kCacheMaxEntryBytes) {
        return;
    }
    // Config changed (or translation disabled) while this
    // result was in flight: never cache it under either
    // config. Checked again under the cache lock via the
    // cache epoch for the clear race.
    if (!LCConfigStillValid(configEpoch, configFingerprint)) {
        return;
    }
    // Hash before the lock; only the mutation holds it.
    NSString *key = LCUpdaterTranslationCacheKey(
        text, provider, origin, model, targetLanguage);
    [LCTranslationCacheLock() lock];
    if (cacheEpoch != LCCurrentCacheEpoch() || !LCCacheLoaded) {
        // Cache was cleared mid-flight (no writeback), or the
        // disk load has not landed yet (storing now would
        // overwrite entries still on disk with a one-entry
        // file): deliver without caching.
        [LCTranslationCacheLock() unlock];
        if (!LCCacheIsLoaded()) {
            LCEnsureCacheLoaded(nil, nil);
        }
        return;
    }
    NSMutableArray<NSString *> *order = nil;
    NSMutableDictionary *cache = LCInMemoryCacheLocked(&order);
    // Re-storing refreshes FIFO position (newest).
    [order removeObject:key];
    [order addObject:key];
    cache[key] = translated;
    LCUpdaterTranslationCacheEvictFIFOBytes(cache, order,
                                            kCacheLimit,
                                            kCacheMaxBytes);
    LCSaveCacheLocked();
    [LCTranslationCacheLock() unlock];
}

#pragma mark - Translate

BOOL LCUpdaterTranslationTextWithinLimit(NSString *text) {
    return text.length <= kMaxTranslationCharacters;
}

BOOL LCUpdaterTranslationOutputWithinLimit(NSUInteger current,
                                           NSUInteger adding,
                                           NSUInteger limit) {
    return current <= limit && adding <= limit - current;
}

BOOL LCUpdaterTextNeedsTranslation(NSString *text,
                                   NSString *targetLanguage) {
    // Sample at most 4096 characters (#38): this runs in
    // cell configuration / header sync over source-controlled
    // notes and descriptions, and scanning an unbounded
    // string per row was main-thread churn during
    // transitions. The dominant script of the head decides;
    // release notes do not change language 4k in.
    NSUInteger sampleLength = MIN(text.length, (NSUInteger)4096);
    NSUInteger cjk = 0, latin = 0;
    for (NSUInteger i = 0; i < sampleLength; i++) {
        unichar c = [text characterAtIndex:i];
        if ((c >= 0x4E00 && c <= 0x9FFF) || (c >= 0x3400 && c <= 0x4DBF) ||
            (c >= 0x3040 && c <= 0x30FF) || (c >= 0xAC00 && c <= 0xD7AF)) {
            cjk++;
        } else if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) {
            latin++;
        }
    }
    if (cjk + latin < 8) {
        return NO;
    }
    BOOL targetChinese = [targetLanguage.lowercaseString
        containsString:@"chinese"];
    // Dominant script already matches the target: nothing to do
    // (e.g. English notes in an English UI must not "translate"
    // into identical English).
    return targetChinese ? (latin > cjk) : (cjk > latin);
}

NSArray<NSString *> *LCUpdaterTranslationChunks(NSString *text,
                                                NSUInteger maxLength) {
    // Sanitize first: a lone surrogate in the source must
    // never reach a chunk (JSON body) unsanitized.
    text = LCSanitizedText(text);
    if (!text.length) {
        return @[];
    }
    if (maxLength < 200) {
        maxLength = 200;
    }
    NSMutableArray<NSString *> *chunks = [NSMutableArray array];
    NSString *rest = text;
    while (rest.length > maxLength) {
        NSRange window = NSMakeRange(0, maxLength);
        NSRange cut = [rest rangeOfString:@"\n\n"
                                  options:NSBackwardsSearch range:window];
        if (cut.location == NSNotFound || cut.location < maxLength / 3) {
            cut = [rest rangeOfString:@"\n"
                              options:NSBackwardsSearch range:window];
        }
        if (cut.location == NSNotFound || cut.location < maxLength / 3) {
            cut = [rest rangeOfString:@" "
                              options:NSBackwardsSearch range:window];
        }
        NSUInteger end = (cut.location == NSNotFound ||
                          cut.location < maxLength / 3)
            ? maxLength : cut.location;
        // Never split a surrogate pair.
        if (end > 0 && end < rest.length) {
            unichar c = [rest characterAtIndex:end - 1];
            if (c >= 0xD800 && c <= 0xDBFF) {
                end--;
            }
        }
        NSString *chunk = [[rest substringToIndex:end]
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (chunk.length) {
            [chunks addObject:chunk];
        }
        rest = [[rest substringFromIndex:end]
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    if (rest.length) {
        [chunks addObject:rest];
    }
    return chunks;
}

NSArray<NSString *> *LCUpdaterTranslationMergeSmallChunks(
        NSArray<NSString *> *chunks, NSUInteger maxLength) {
    if (chunks.count < 2 || maxLength < 200) {
        return chunks ?: @[];
    }
    NSMutableArray<NSString *> *merged = [NSMutableArray array];
    for (NSString *chunk in chunks) {
        NSString *last = merged.lastObject;
        // +2 for the blank-line separator, matching how
        // translated parts are joined.
        if (last.length && chunk.length &&
            last.length + 2 + chunk.length <= maxLength) {
            merged[merged.count - 1] =
                [last stringByAppendingFormat:@"\n\n%@", chunk];
        } else if (chunk.length) {
            [merged addObject:chunk];
        }
    }
    return merged;
}

NSMutableArray<NSNumber *> *LCUpdaterTranslationSplitBudget(
        NSUInteger extraRequests) {
    return [NSMutableArray arrayWithObject:@(extraRequests)];
}

BOOL LCUpdaterTranslationConsumeSplitBudget(
        NSMutableArray<NSNumber *> *budget, NSUInteger requests) {
    @synchronized (budget) {
        if (!budget.count) {
            return NO;
        }
        NSUInteger remaining = budget.firstObject.unsignedIntegerValue;
        if (requests > remaining) {
            return NO;
        }
        budget[0] = @(remaining - requests);
        return YES;
    }
}

/// OpenAI reasoning families (o1/o3/o4, gpt-5): reject a
/// custom temperature and require max_completion_tokens
/// instead of max_tokens. Any "/"-separated segment of
/// the id may carry the family prefix, mirroring the
/// Gemini test below: custom gateways list the same
/// models bare ("o3-mini") or prefixed
/// ("openai/gpt-5"), and restricting the reasoning shape
/// to the OpenAI preset left those on temperature 0 +
/// max_tokens 4096, where reasoning tokens ate the
/// budget into split-retries. A same-named non-reasoning
/// model on a custom gateway rejects the shape and the
/// bounded downgrade strips/swaps it (remembered per
/// config), so widening is safe. The id is sent verbatim.
static BOOL LCIsOpenAIReasoningModel(NSString *model) {
    for (NSString *segment in
             [LCTrimmed(model).lowercaseString
                 componentsSeparatedByString:@"/"]) {
        for (NSString *prefix in @[@"o1", @"o3", @"o4",
                                    @"gpt-5"]) {
            if ([segment isEqualToString:prefix] ||
                [segment hasPrefix:
                    [prefix stringByAppendingString:@"-"]] ||
                [segment hasPrefix:
                    [prefix stringByAppendingString:@"."]]) {
                return YES;
            }
        }
    }
    return NO;
}

static NSString *LCNormalizedModelID(NSString *model) {
    NSString *trimmed = LCTrimmed(model) ?: @"";
    // Google's OpenAI-compat /models list returns ids like
    // "models/gemini-3.5-flash-lite"; chat completions docs
    // use the bare name, and the Gemini budget branch below
    // keys on the bare prefix. The picker stored the prefixed
    // form verbatim, so beta.4's Gemini fix never applied to
    // models picked in-app (#38). Normalize only this form.
    if ([trimmed.lowercaseString hasPrefix:@"models/gemini"]) {
        NSString *bare = [trimmed substringFromIndex:7];
        // "Models/Gemini-…" kept its capital G: a
        // case-sensitive gateway 404s the id Google itself
        // lists lowercase. Lowercase only the gemini segment
        // (the first 6 chars, known to match case-insensitively);
        // the rest of the id is sent verbatim.
        return [@"gemini" stringByAppendingString:
            [bare substringFromIndex:6]];
    }
    return trimmed;
}

/// Gemini family test for the thinking budget: any
/// "/"-separated segment of the id starting with "gemini"
/// (case-insensitive), so gateway-prefixed forms
/// ("google/gemini-2.5-flash" on OpenRouter,
/// "publishers/google/models/gemini-…" on Vertex) get the
/// budget too. The id itself is still sent verbatim — only
/// the budget decision widens; stripping a gateway prefix
/// would send a model id the gateway does not know, which
/// is how beta.4's bare-prefix test let thinking eat the
/// ordinary budget on those gateways (#38).
static BOOL LCIsGeminiModel(NSString *model) {
    for (NSString *segment in
         [LCNormalizedModelID(model)
             componentsSeparatedByString:@"/"]) {
        if ([segment.lowercaseString hasPrefix:@"gemini"]) {
            return YES;
        }
    }
    return NO;
}

NSDictionary *LCUpdaterTranslationRequestBody(
        NSString *provider, NSString *model,
        NSString *targetLanguage, NSString *chunk) {
    // Provider no longer gates the parameter shape (see
    // LCIsOpenAIReasoningModel); kept in the signature
    // for callers/tests that capture it.
    (void)provider;
    NSMutableDictionary *body = [@{
        @"model": LCSanitizedText(LCNormalizedModelID(model)) ?: @"",
        @"messages": @[
            @{@"role": @"system",
              @"content": [NSString stringWithFormat:
                  @"Translate the user's release notes into %@ completely. "
                  @"Translate every sentence; do not omit, summarize, or "
                  @"truncate anything. Preserve Markdown formatting "
                  @"exactly (headings, lists, links, code blocks), "
                  @"version numbers and URLs. Output only the translation.",
                  LCSanitizedText(targetLanguage)
                      ?: @"Simplified Chinese"]},
            @{@"role": @"user",
              @"content": LCSanitizedText(chunk) ?: @""},
        ],
    } mutableCopy];
    // Generous output budget per chunk; chunks are capped at
    // ~4000 source characters so this never truncates a
    // faithful translation on mainstream providers.
    if (LCIsOpenAIReasoningModel(model)) {
        // Reasoning models: no temperature (only the default
        // is accepted), max_completion_tokens not max_tokens.
        // Reasoning tokens count against that budget (same
        // as Gemini below): low effort plus a doubled budget
        // keeps one request per chunk instead of truncating
        // into billed split-retries. A model/gateway that
        // rejects reasoning_effort downgrades by stripping
        // it (remembered per config below).
        body[@"reasoning_effort"] = @"low";
        body[@"max_completion_tokens"] = @8192;
    } else if (LCIsGeminiModel(model)) {
        // Gemini thinking counts against max_tokens: at the
        // ordinary 4096 budget a reasoning-heavy chunk reports
        // finish_reason=length and split-retries (billed) until
        // the budget runs out (#38). Low reasoning effort plus
        // a doubled budget keeps one request per chunk; a
        // gateway that rejects reasoning_effort downgrades by
        // stripping it (remembered per config below).
        body[@"temperature"] = @0;
        body[@"reasoning_effort"] = @"low";
        body[@"max_tokens"] = @8192;
    } else {
        body[@"temperature"] = @0;
        body[@"max_tokens"] = @4096;
    }
    return body;
}

NSUInteger LCUpdaterTranslationDowngradeBudget(void) {
    return 3;
}

NSDictionary *LCUpdaterTranslationDowngradedBody(
        NSString *errorMessage, NSDictionary *body) {
    if (!errorMessage.length || !body.count) {
        return nil;
    }
    NSString *lower = errorMessage.lowercaseString;
    // A field the body actually carries, named in the error:
    // the gate for the broad "invalid" phrasing below.
    BOOL namesBodyField =
        (body[@"max_tokens"] &&
         [lower containsString:@"max_tokens"]) ||
        (body[@"max_completion_tokens"] &&
         [lower containsString:@"max_completion_tokens"]) ||
        (body[@"temperature"] &&
         [lower containsString:@"temperature"]) ||
        (body[@"reasoning_effort"] &&
         [lower containsString:@"reasoning_effort"]);
    // Value-too-large is a different rejection from
    // unsupported-name: the parameter is accepted, its
    // value exceeds the model/gateway output cap. The
    // old downgrade only swapped the name at the same
    // value, so max_tokens <-> max_completion_tokens
    // ping-ponged until the budget burned. Detect it
    // here so it also passes the gate below (its wording
    // often carries no unsupported/invalid phrase).
    NSString *tokenKey = body[@"max_tokens"]
        ? @"max_tokens"
        : (body[@"max_completion_tokens"]
               ? @"max_completion_tokens" : nil);
    // "max_tokens … maximum context length exceeded" is the
    // input not fitting, not the output cap: halving
    // max_tokens burns the downgrade budget on a content
    // problem. Context/input/prompt wording therefore
    // vetoes the too-large reading — unless the error also
    // carries an explicit output cap ("maximum context 512,
    // maximum allowed 384"), which the cap scan below
    // already distinguishes from the context number.
    BOOL contextWording =
        [lower containsString:@"context"] ||
        [lower containsString:@"input"] ||
        [lower containsString:@"prompt"];
    BOOL explicitOutputCap = NO;
    if (contextWording && tokenKey &&
        [body[tokenKey] isKindOfClass:[NSNumber class]]) {
        NSInteger current =
            ((NSNumber *)body[tokenKey]).integerValue;
        for (NSString *pattern in @[
                 @"(?:maximum|max value|at most|less than or equal to|<=|upper bound|limit)[^0-9.;]{0,24}([0-9]{2,6})(?![0-9])",
                 @"([0-9]{2,6}) or less"]) {
            NSRegularExpression *regex = [NSRegularExpression
                regularExpressionWithPattern:pattern
                                     options:
                                         NSRegularExpressionCaseInsensitive
                                       error:nil];
            for (NSTextCheckingResult *match in [regex
                     matchesInString:lower options:0
                               range:NSMakeRange(
                                         0, lower.length)]) {
                if (match.numberOfRanges <= 1) {
                    continue;
                }
                NSString *between = [lower substringWithRange:
                    NSMakeRange(match.range.location,
                                [match rangeAtIndex:1].location -
                                    match.range.location)];
                if ([between containsString:@"context"] ||
                    [between containsString:@"input"] ||
                    [between containsString:@"prompt"]) {
                    continue;
                }
                NSInteger candidate = [lower
                    substringWithRange:[match rangeAtIndex:1]]
                    .integerValue;
                if (candidate >= 128 && candidate < current) {
                    explicitOutputCap = YES;
                    break;
                }
            }
            if (explicitOutputCap) {
                break;
            }
        }
    }
    BOOL tokenValueTooLarge = tokenKey &&
        [lower containsString:tokenKey] &&
        (!contextWording || explicitOutputCap) &&
        ([lower containsString:@"too large"] ||
         [lower containsString:@"too high"] ||
         [lower containsString:@"greater than"] ||
         [lower containsString:@"exceeds"] ||
         [lower containsString:@"exceed"] ||
         [lower containsString:@"maximum"] ||
         [lower containsString:@"at most"] ||
         [lower containsString:@"less than or equal"] ||
         [lower containsString:@"upper bound"] ||
         [lower containsString:@"over the limit"] ||
         [lower containsString:@"must be <="]);
    BOOL unsupported =
        [lower containsString:@"unsupported"] ||
        [lower containsString:@"not supported"] ||
        [lower containsString:@"does not support"] ||
        [lower containsString:@"unrecognized parameter"] ||
        [lower containsString:@"unknown parameter"] ||
        [lower containsString:@"unrecognized field"] ||
        [lower containsString:@"unknown field"] ||
        [lower containsString:@"unexpected parameter"] ||
        [lower containsString:@"unexpected field"] ||
        [lower containsString:@"extra fields"] ||
        [lower containsString:@"additional properties"] ||
        // Google: Unknown name "reasoning_effort": Cannot
        // find field. — neither phrase above matched, so the
        // Gemini body re-failed per row instead of stripping
        // the field once (#38).
        [lower containsString:@"unknown name"] ||
        [lower containsString:@"cannot find field"] ||
        // "Invalid parameter: 'reasoning_effort'" / "'temperature'
        // is invalid" / "Invalid argument: max_tokens …": no
        // unsupported/unknown wording, so these re-failed per
        // row (and "invalid argument" classified as a permanent
        // config error, tripping the breaker). "invalid" alone
        // is too broad (invalid api key/model); it only counts
        // when the error names a field this body carries, and
        // the strip/swap below still requires that same field.
        ([lower containsString:@"invalid"] && namesBodyField) ||
        tokenValueTooLarge;
    if (!unsupported) {
        return nil;
    }
    NSMutableDictionary *downgraded = [body mutableCopy];
    BOOL changed = NO;
    if (tokenValueTooLarge &&
        [body[tokenKey] isKindOfClass:[NSNumber class]]) {
        NSInteger current =
            ((NSNumber *)body[tokenKey]).integerValue;
        NSInteger reduced = 0;
        // Explicit cap in the error ("maximum allowed is
        // 2048", "at most 2048", "<= 2048", "2048 or
        // less") wins over halving; only a plausible cap
        // below the current value counts, so model-name
        // digits elsewhere in the text cannot shrink the
        // budget to nothing.
        for (NSString *pattern in @[
                 @"(?:maximum|max value|at most|less than or equal to|<=|upper bound|limit)[^0-9.;]{0,24}([0-9]{2,6})(?![0-9])",
                 @"([0-9]{2,6}) or less"]) {
            NSRegularExpression *regex = [NSRegularExpression
                regularExpressionWithPattern:pattern
                                     options:
                                         NSRegularExpressionCaseInsensitive
                                       error:nil];
            // Scan every match, not just the first: an
            // earlier unrelated number ("maximum context
            // 512, maximum allowed 384") must not shadow
            // the real cap, and a match whose intervening
            // words name the input/context/prompt is not
            // an output cap at all.
            for (NSTextCheckingResult *match in [regex
                     matchesInString:lower options:0
                               range:NSMakeRange(
                                         0, lower.length)]) {
                if (match.numberOfRanges <= 1) {
                    continue;
                }
                NSString *between = [lower substringWithRange:
                    NSMakeRange(match.range.location,
                                [match rangeAtIndex:1].location -
                                    match.range.location)];
                if ([between containsString:@"context"] ||
                    [between containsString:@"input"] ||
                    [between containsString:@"prompt"]) {
                    continue;
                }
                NSInteger candidate = [lower
                    substringWithRange:[match rangeAtIndex:1]]
                    .integerValue;
                if (candidate >= 128 && candidate < current) {
                    reduced = candidate;
                    break;
                }
            }
            if (reduced) {
                break;
            }
        }
        if (!reduced && current > 256) {
            // Floor 256, as documented: halving 300 to
            // 150 truncated faithful translations into
            // split-retries for no benefit.
            reduced = MAX(current / 2, 256);
        }
        if (reduced && reduced < current) {
            // Keep the parameter name: it was accepted,
            // only the value was rejected.
            downgraded[tokenKey] = @(reduced);
            changed = YES;
        }
    }
    // Token parameter first: OpenAI's max_tokens rejection
    // names both parameters ("Use 'max_completion_tokens'
    // instead"), so the parameter the body actually carries
    // decides the swap direction.
    if (!tokenValueTooLarge && body[@"max_tokens"] &&
        [lower containsString:@"max_tokens"]) {
        downgraded[@"max_completion_tokens"] = body[@"max_tokens"];
        [downgraded removeObjectForKey:@"max_tokens"];
        changed = YES;
    } else if (!tokenValueTooLarge &&
               body[@"max_completion_tokens"] &&
               [lower containsString:@"max_completion_tokens"]) {
        // No "and max_tokens unnamed" guard: the rejection
        // that names BOTH ("max_completion_tokens is not
        // supported, use max_tokens instead") is exactly
        // the swap-back signal, mirroring the max_tokens
        // branch above. The carried parameter decides the
        // direction; the retry budget bounds a gateway
        // that rejects both shapes in turn.
        downgraded[@"max_tokens"] = body[@"max_completion_tokens"];
        [downgraded removeObjectForKey:@"max_completion_tokens"];
        changed = YES;
    }
    if (body[@"temperature"] &&
        [lower containsString:@"temperature"]) {
        [downgraded removeObjectForKey:@"temperature"];
        changed = YES;
    }
    if (body[@"reasoning_effort"] &&
        [lower containsString:@"reasoning_effort"]) {
        [downgraded removeObjectForKey:@"reasoning_effort"];
        changed = YES;
    }
    return changed ? downgraded : nil;
}

/// Negotiated parameter shape by config fingerprint: once a
/// downgraded shape (max_tokens/temperature/reasoning_effort
/// stripped or swapped) has carried a successful request
/// for this config, every later chunk starts from it instead
/// of re-paying a rejected request per chunk to rediscover
/// it. A downgrade that never succeeds is never remembered.
/// Bounded like the breaker dict.
static NSMutableDictionary<NSString *, NSDictionary *>
    *LCDowngradeShapes;
static NSLock *LCDowngradeShapeLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; });
    return lock;
}
static void LCRememberDowngradeShape(NSString *fingerprint,
                                     NSDictionary *body) {
    if (!fingerprint || !body) {
        return;
    }
    NSMutableDictionary *shape = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"temperature", @"max_tokens",
                             @"max_completion_tokens",
                             @"reasoning_effort"]) {
        if (body[key]) {
            shape[key] = body[key];
        }
    }
    [LCDowngradeShapeLock() lock];
    if (!LCDowngradeShapes) {
        LCDowngradeShapes = [NSMutableDictionary dictionary];
    }
    if (!LCDowngradeShapes[fingerprint] &&
        LCDowngradeShapes.count >= 8) {
        [LCDowngradeShapes
            removeObjectForKey:LCDowngradeShapes.allKeys.firstObject];
    }
    LCDowngradeShapes[fingerprint] = shape;
    [LCDowngradeShapeLock() unlock];
}
static NSDictionary *LCApplyDowngradeShape(NSString *fingerprint,
                                           NSDictionary *template) {
    if (!fingerprint || !template) {
        return template;
    }
    [LCDowngradeShapeLock() lock];
    NSDictionary *shape = LCDowngradeShapes[fingerprint];
    [LCDowngradeShapeLock() unlock];
    if (!shape) {
        return template;
    }
    NSMutableDictionary *body = [template mutableCopy];
    for (NSString *key in @[@"temperature", @"max_tokens",
                             @"max_completion_tokens",
                             @"reasoning_effort"]) {
        if (shape[key]) {
            body[key] = shape[key];
        } else {
            [body removeObjectForKey:key];
        }
    }
    return body;
}

/// Body template with the user message replaced by `chunk`
/// (split halves and downgrade retries keep the parameter
/// shape that already worked / was just negotiated).
static NSDictionary *LCBodyWithChunk(NSDictionary *template,
                                     NSString *chunk) {
    NSMutableDictionary *body = [template mutableCopy];
    NSMutableArray *messages = [body[@"messages"] mutableCopy];
    if (messages.count > 1 &&
        [messages[1] isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *user = [messages[1] mutableCopy];
        user[@"content"] = LCSanitizedText(chunk) ?: @"";
        messages[1] = user;
        body[@"messages"] = messages;
    }
    return body;
}

/// Sequential chunk stepper (#38 crash root cause). The
/// previous __block stepper (index/parts/finished + a
/// self-referential `next` block) had no synchronization,
/// yet chunk completions arrive on different sessions'
/// delegate queues: one queue could run the step block
/// while another nilled `next` to break the cycle, freeing
/// the block mid-invoke — its captures then read as nil
/// (EXC_BAD_ACCESS at finishAll in beta.5). This object
/// owns the state under a lock, copies the block/data to
/// invoke while locked, and runs launch/finish outside the
/// lock. It retains itself from start until the finish
/// decision; every entry point also holds a strong local,
/// so clearing the self-reference at finish can never free
/// an executing method. Finish is exactly-once: the
/// finished flag flips under the lock before any callback.
/// The part validator runs under the lock and must be a
/// pure bound check (no re-entry into the stepper).
@interface LCSequentialTranslationStepper : NSObject
- (instancetype)initWithItems:(NSArray<NSString *> *)items
    partValidator:(NSString * _Nullable (^ _Nullable)(
        NSString *part, NSUInteger totalCharacters))partValidator
    launch:(void (^)(NSString *item,
        void (^done)(NSString * _Nullable part,
                     NSString * _Nullable error)))launch
    finish:(void (^)(NSString * _Nullable joined,
                     NSString * _Nullable error))finish;
- (void)start;
@end

@implementation LCSequentialTranslationStepper {
    NSLock *_lock;
    NSArray<NSString *> *_items;
    NSMutableArray<NSString *> *_parts;
    NSUInteger _index;
    NSUInteger _totalCharacters;
    BOOL _started;
    BOOL _finished;
    NSString * (^_partValidator)(NSString *, NSUInteger);
    void (^_launch)(NSString *,
        void (^)(NSString *, NSString *));
    void (^_finish)(NSString *, NSString *);
    LCSequentialTranslationStepper *_selfRef;
}

- (instancetype)initWithItems:(NSArray<NSString *> *)items
    partValidator:(NSString * _Nullable (^ _Nullable)(
        NSString *part, NSUInteger totalCharacters))partValidator
    launch:(void (^)(NSString *item,
        void (^done)(NSString * _Nullable part,
                     NSString * _Nullable error)))launch
    finish:(void (^)(NSString * _Nullable joined,
                     NSString * _Nullable error))finish {
    self = [super init];
    if (self) {
        _lock = [[NSLock alloc] init];
        _items = [items copy] ?: @[];
        _parts = [NSMutableArray array];
        _partValidator = [partValidator copy];
        _launch = [launch copy];
        _finish = [finish copy];
    }
    return self;
}

/// Locked: claim the next item, or finish with the joined
/// parts. Returns YES when the caller must act outside the
/// lock (launch *outItem, or invoke *outFinish with
/// *outJoined/*outError).
- (BOOL)claimNextLocked:(NSString **)outItem
                 finish:(void (^ *)(NSString *, NSString *))outFinish
                 joined:(NSString **)outJoined
                  error:(NSString **)outError {
    if (_index < _items.count) {
        *outItem = _items[_index++];
        return YES;
    }
    _finished = YES;
    *outJoined = [_parts componentsJoinedByString:@"\n\n"];
    *outFinish = _finish;
    [self clearLocked];
    return YES;
}

/// Locked: drop the self-reference and callbacks at the
/// finish decision. Executing methods hold a strong local,
/// so this never frees live code.
- (void)clearLocked {
    _selfRef = nil;
    _launch = nil;
    _partValidator = nil;
    _finish = nil;
}

- (void)start {
    LCSequentialTranslationStepper *strongSelf = self;
    NSString *item = nil;
    NSString *joined = nil;
    NSString *error = nil;
    void (^finish)(NSString *, NSString *) = nil;
    void (^launch)(NSString *,
        void (^)(NSString *, NSString *)) = nil;
    [_lock lock];
    if (_started || _finished) {
        [_lock unlock];
        return;
    }
    _started = YES;
    _selfRef = self;
    launch = _launch;
    [self claimNextLocked:&item finish:&finish
                   joined:&joined error:&error];
    [_lock unlock];
    if (item) {
        launch(item, ^(NSString *part, NSString *partError) {
            [strongSelf completeWithPart:part error:partError];
        });
    } else if (finish) {
        finish(joined, error);
    }
}

- (void)completeWithPart:(NSString *)part
                   error:(NSString *)error {
    LCSequentialTranslationStepper *strongSelf = self;
    NSString *item = nil;
    NSString *joined = nil;
    NSString *finishError = nil;
    void (^finish)(NSString *, NSString *) = nil;
    void (^launch)(NSString *,
        void (^)(NSString *, NSString *)) = nil;
    [_lock lock];
    if (_finished) {
        [_lock unlock];
        return;
    }
    if (!part) {
        _finished = YES;
        finishError = error;
        finish = _finish;
        [self clearLocked];
        [_lock unlock];
        if (finish) {
            finish(nil, finishError);
        }
        return;
    }
    NSString *validationError = _partValidator
        ? _partValidator(part, _totalCharacters) : nil;
    if (validationError) {
        _finished = YES;
        finish = _finish;
        [self clearLocked];
        [_lock unlock];
        if (finish) {
            finish(nil, validationError);
        }
        return;
    }
    _totalCharacters += part.length + 2;
    [_parts addObject:part];
    launch = _launch;
    [self claimNextLocked:&item finish:&finish
                   joined:&joined error:&finishError];
    [_lock unlock];
    if (item) {
        launch(item, ^(NSString *nextPart, NSString *nextError) {
            [strongSelf completeWithPart:nextPart
                                   error:nextError];
        });
    } else if (finish) {
        finish(joined, finishError);
    }
}

@end

/// One chat-completions request for a single chunk. A truncated
/// (finish_reason=length) chunk is split in half and retried, so
/// a long changelog is translated completely instead of failing
/// or silently dropping its tail. Retries draw on the shared
/// per-text split budget, not just the per-chunk split depth.
/// `pendingDowngradeShape` is a downgraded body negotiated by
/// an earlier attempt of this chunk that has not succeeded
/// yet: it is remembered for the config only when a request
/// carrying it actually succeeds (see the success path), so
/// a spurious downgrade trigger — an error body echoing the
/// request, a one-off gateway glitch — cannot strip e.g.
/// reasoning_effort from every later chunk until restart.
static void LCTranslateChunk(NSString *chunk, NSURL *endpoint,
                             NSString *apiKey, NSString *model,
                             NSString *configFingerprint,
                             uint64_t configEpoch,
                             NSString *targetLanguage,
                             NSDictionary *bodyTemplate,
                             NSUInteger downgradesRemaining,
                             NSUInteger splitsRemaining,
                             NSMutableArray<NSNumber *> *splitBudget,
                             NSDictionary *pendingDowngradeShape,
                             void (^completion)(NSString *, NSString *)) {
    // Config epoch gate, checked before every chunk (first,
    // sequential, split half, downgrade retry): disabling
    // translation or switching provider/base/model/key since
    // capture aborts here, before any slot or request.
    BOOL (^stillValid)(void) = ^BOOL {
        return LCConfigStillValid(configEpoch, configFingerprint);
    };
    if (!stillValid()) {
        completion(nil, LCLocalized(
            @"Translation configuration changed"));
        return;
    }
    // Sequential / split-half / downgrade-retry chunks are
    // new request starts: while a config batch is in
    // progress they wait for it to settle, then re-validate
    // the captured epoch/fingerprint above (a batch that
    // changed the config fails them config-changed instead
    // of billing the old config; an unchanged batch lets
    // them proceed).
    uint64_t batchGeneration = LCCurrentBatchGeneration();
    NSInteger deferral = LCDeferStartIfInConfigBatch(^{
        LCTranslateChunk(chunk, endpoint, apiKey, model,
                         configFingerprint, configEpoch,
                         targetLanguage, bodyTemplate,
                         downgradesRemaining, splitsRemaining,
                         splitBudget, pendingDowngradeShape,
                         completion);
    });
    if (deferral == 1) {
        return;
    }
    if (deferral == 2) {
        completion(nil, LCLocalized(
            @"Translation configuration changed"));
        return;
    }
    // Breaker already open (an earlier/concurrent row hit an
    // account error): fail fast, no slot, no request.
    NSString *breakerMessage =
        LCAccountBreakerMessageFor(configFingerprint);
    if (breakerMessage) {
        completion(nil, breakerMessage);
        return;
    }
    // Global concurrency cap + streamed 512 KiB body cap. The
    // slot is released before completion runs, so sequential
    // chunks and split-retry halves acquire a fresh slot (queued
    // FIFO behind earlier arrivals) instead of holding this one.
    LCAcquireTranslationSlot(^{
    // A batch that began while this chunk queued in the
    // gate: starting now would send against a transient
    // config. Release the slot and re-enter after the
    // batch settles (entry re-validates + re-acquires).
    NSInteger gateDeferral = LCDeferStartIfInConfigBatch(^{
        LCTranslateChunk(chunk, endpoint, apiKey, model,
                         configFingerprint, configEpoch,
                         targetLanguage, bodyTemplate,
                         downgradesRemaining, splitsRemaining,
                         splitBudget, pendingDowngradeShape,
                         completion);
    });
    if (gateDeferral != 0) {
        LCReleaseTranslationSlot();
        if (gateDeferral == 2) {
            completion(nil, LCLocalized(
                @"Translation configuration changed"));
        }
        return;
    }
    // Atomic depth/generation recheck at the actual start: a
    // batch that began+ended since entry (config may have
    // been replaced and restored) re-enters through the gate
    // instead of sending on the stale capture.
    if (!LCClaimStartOutsideBatch(batchGeneration)) {
        LCReleaseTranslationSlot();
        LCTranslateChunk(chunk, endpoint, apiKey, model,
                         configFingerprint, configEpoch,
                         targetLanguage, bodyTemplate,
                         downgradesRemaining, splitsRemaining,
                         splitBudget, pendingDowngradeShape,
                         completion);
        return;
    }
    // Re-check after queueing: the config may have changed
    // (disable/switch/rotate) while this chunk waited — a
    // queued chunk must never bill the old config — and a
    // concurrent row may have tripped the breaker.
    if (!stillValid()) {
        LCReleaseTranslationSlot();
        completion(nil, LCLocalized(
            @"Translation configuration changed"));
        return;
    }
    NSString *queuedBreaker =
        LCAccountBreakerMessageFor(configFingerprint);
    if (queuedBreaker) {
        LCReleaseTranslationSlot();
        completion(nil, queuedBreaker);
        return;
    }
    // Body/request built at the actual start, not at entry:
    // a chunk that queued in the gate must pick up a
    // downgrade shape another row proved (and remembered
    // before freeing its slot) while it waited, instead of
    // re-paying the rejected shape it was queued with.
    NSDictionary *body = LCBodyWithChunk(
        LCApplyDowngradeShape(configFingerprint, bodyTemplate),
        chunk);
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:endpoint];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 120;
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:[@"Bearer " stringByAppendingString:apiKey]
        forHTTPHeaderField:@"Authorization"];
    request.HTTPBody = [NSJSONSerialization dataWithJSONObject:body
                                                       options:0 error:nil];
    if (!request.HTTPBody.length) {
        // Serialization failed (e.g. a field still carrying
        // an unencodable character): fail invalid instead
        // of sending an empty POST the provider would bill
        // or reject as a malformed request. No breaker trip.
        LCReleaseTranslationSlot();
        completion(nil, LCLocalized(@"Invalid response"));
        return;
    }
    // Chunk start for the breaker success-clear gate: only a
    // breaker that tripped at or before this moment may be
    // cleared by this chunk's success.
    NSDate *chunkStartedAt = [NSDate date];
    LCPerformCappedRequest(request, stillValid,
        ^(NSData *data, NSURLResponse *response,
          NSError *networkError) {
        // Outcome first, slot second, completion last: the
        // breaker trip/clear for this result must land
        // before the slot frees, or a queued chunk (or a
        // completion-triggered retry) can start against
        // the pre-outcome breaker state and fire a request
        // the breaker was about to suppress — or fail fast
        // against a breaker this success was about to
        // clear. releaseOnce makes the exactly-once
        // release explicit on every path below, including
        // the split-retry path (which releases before its
        // halves queue for fresh slots).
        // Locked check-then-set: releaseOnce is reached
        // only from this completion today, but the gate
        // slot accounting must never depend on that staying
        // single-queue (a double release frees another
        // chunk's slot).
        NSLock *slotReleasedLock = [[NSLock alloc] init];
        __block BOOL slotReleased = NO;
        void (^releaseOnce)(void) = ^{
            [slotReleasedLock lock];
            BOOL shouldRelease = !slotReleased;
            slotReleased = YES;
            [slotReleasedLock unlock];
            if (shouldRelease) {
                LCReleaseTranslationSlot();
            }
        };
        if (!stillValid()) {
            // Config changed mid-flight (the request may have
            // been cancelled by the registry, or raced it):
            // discard the outcome — no breaker trip/clear, no
            // result, nothing cached by the caller.
            releaseOnce();
            completion(nil, LCLocalized(
                @"Translation configuration changed"));
            return;
        }
        if (networkError) {
            NSString *failure =
                LCUpdaterLocalizedErrorMessage(networkError);
            releaseOnce();
            completion(nil, failure);
            return;
        }
        NSInteger status = LCHTTPStatus(response);
        if (LCUpdaterTranslationIsRedirectStatus(status)) {
            // Refused redirect: configuration error only. The
            // body was never followed or buffered, the key and
            // source text never left the configured endpoint,
            // and the breaker must not trip on whatever the
            // redirect response claimed.
            releaseOnce();
            completion(nil, LCRedirectFailureMessage(status));
            return;
        }
        NSString *parseError = nil;
        NSString *translated = LCUpdaterTranslationParseResponse(data, &parseError);
        if (!LCIsHTTPSuccess(status)) {
            // Downgrade BEFORE the breaker on 400/422 (#38):
            // a parameter-shape rejection (Google unknown
            // field, unsupported temperature/…) can carry
            // wording the classifier reads as a permanent
            // config error, and classifying first tripped the
            // breaker instead of stripping the field and
            // retrying once. The downgrade itself is narrow
            // (unsupported/unknown-field phrase + a parameter
            // the body actually carries), so a genuine
            // account verdict on 400/422 still falls through
            // to the breaker below; other statuses (401/402/
            // 403/429) never downgrade.
            NSString *failure = LCFailureMessage(status, parseError);
            BOOL accountOrRate =
                LCUpdaterTranslationFailureClassify(failure) !=
                LCUpdaterTranslationFailureClassNone;
            NSDictionary *downgraded = nil;
            if (downgradesRemaining &&
                (status == 400 || status == 422)) {
                downgraded = LCUpdaterTranslationDowngradedBody(
                    parseError, body);
            }
            if (!downgraded && downgradesRemaining &&
                (status == 400 || status == 422) && data.length) {
                // The code/param may sit outside the truncated
                // message; scan the (capped) error body once.
                NSString *raw = [[NSString alloc]
                    initWithData:data encoding:NSUTF8StringEncoding];
                downgraded = LCUpdaterTranslationDowngradedBody(
                    raw, body);
            }
            if (downgraded) {
                // Not remembered yet: the shape is proven
                // only when the retry succeeds (pending shape
                // threaded through; success path remembers).
                releaseOnce();
                LCTranslateChunk(chunk, endpoint, apiKey, model,
                                 configFingerprint, configEpoch,
                                 targetLanguage, downgraded,
                                 downgradesRemaining - 1,
                                 splitsRemaining, splitBudget,
                                 downgraded, completion);
                return;
            }
            // Trip on classified failures, and on any
            // 400/422 still failing after a downgrade
            // attempt (proven permanent for this config,
            // whatever the wording): otherwise every row
            // re-pays the negotiation. Retry-After rides
            // in the message so breaker cooldown and the
            // UI auto-retry delay honour the provider.
            BOOL downgradeAttempted =
                pendingDowngradeShape != nil ||
                downgradesRemaining <
                    LCUpdaterTranslationDowngradeBudget();
            NSTimeInterval retryAfter =
                LCRetryAfterFromResponse(response);
            if (retryAfter >= 0 &&
                LCUpdaterTranslationFailureClassify(failure) ==
                    LCUpdaterTranslationFailureClassRateLimit) {
                failure = [failure stringByAppendingFormat:
                    @" (Retry-After: %gs)", retryAfter];
            }
            if (accountOrRate ||
                LCUpdaterTranslationFailureShouldTripBreaker(
                    failure, downgradeAttempted)) {
                LCTripAccountBreaker(configFingerprint, failure,
                                     retryAfter);
            }
            releaseOnce();
            completion(nil, failure);
            return;
        }
        if (!translated) {
            // Same bounded downgrade for a gateway reporting
            // unsupported_parameter in a 200 error body, and
            // BEFORE the breaker exactly like the 400/422 path
            // above: a parameter-shape rejection can carry
            // wording the classifier reads as a permanent
            // config error ("invalid argument: reasoning_effort"),
            // and classifying first tripped the breaker instead
            // of stripping the field and retrying once (#38).
            // The downgrade is narrow (rejection phrase + a
            // parameter the body carries), so a genuine
            // account verdict in a 200 body still falls
            // through to the breaker below.
            NSDictionary *downgraded = downgradesRemaining
                ? LCUpdaterTranslationDowngradedBody(
                      parseError, body)
                : nil;
            if (!downgraded && downgradesRemaining && data.length) {
                // The code/param may sit outside the truncated
                // message; scan the (capped) error body once,
                // mirroring the 400/422 path.
                NSString *raw = [[NSString alloc]
                    initWithData:data encoding:NSUTF8StringEncoding];
                downgraded = LCUpdaterTranslationDowngradedBody(
                    raw, body);
            }
            if (downgraded) {
                // Not remembered yet: the shape is proven
                // only when the retry succeeds (pending shape
                // threaded through; success path remembers).
                releaseOnce();
                LCTranslateChunk(chunk, endpoint, apiKey, model,
                                 configFingerprint, configEpoch,
                                 targetLanguage, downgraded,
                                 downgradesRemaining - 1,
                                 splitsRemaining, splitBudget,
                                 downgraded, completion);
                return;
            }
            // Account/rate-limit wording reported in a 200
            // error body trips the breaker too, as does a
            // body still failing after a downgrade attempt;
            // truncation never matches either.
            BOOL downgradeAttempted =
                pendingDowngradeShape != nil ||
                downgradesRemaining <
                    LCUpdaterTranslationDowngradeBudget();
            NSTimeInterval retryAfter =
                LCRetryAfterFromResponse(response);
            NSString *failureMessage = parseError;
            if (retryAfter >= 0 &&
                LCUpdaterTranslationFailureClassify(parseError) ==
                    LCUpdaterTranslationFailureClassRateLimit) {
                failureMessage = [parseError
                    stringByAppendingFormat:
                        @" (Retry-After: %gs)", retryAfter];
            }
            if (LCUpdaterTranslationFailureShouldTripBreaker(
                    failureMessage, downgradeAttempted)) {
                LCTripAccountBreaker(configFingerprint,
                                     failureMessage, retryAfter);
            }
            BOOL truncated = [parseError isEqualToString:
                @"Translation truncated (output limit reached)"];
            // Bounded split budget: thinking models (Gemini)
            // count reasoning against max_tokens and can report
            // truncation repeatedly; unbounded halving turned one
            // overview page into dozens of requests (#38). Depth
            // alone still allowed ~7 requests per chunk, so the
            // shared budget caps extra requests for the whole
            // top-level text; halves are spent all-or-nothing.
            if (truncated && chunk.length > 800 && splitsRemaining > 0) {
                NSArray<NSString *> *halves =
                    LCUpdaterTranslationChunks(chunk, chunk.length / 2 + 1);
                if (halves.count > 1 &&
                    LCUpdaterTranslationConsumeSplitBudget(
                        splitBudget, halves.count)) {
                    LCSequentialTranslationStepper *stepper =
                        [[LCSequentialTranslationStepper alloc]
                            initWithItems:halves
                            partValidator:nil
                            launch:^(NSString *half,
                                void (^done)(NSString *,
                                             NSString *)) {
                                LCTranslateChunk(half, endpoint,
                                    apiKey, model,
                                    configFingerprint, configEpoch,
                                    targetLanguage, body,
                                    downgradesRemaining,
                                    splitsRemaining - 1,
                                    splitBudget,
                                    pendingDowngradeShape, done);
                            }
                            finish:^(NSString *joined,
                                     NSString *error) {
                                if (!joined) {
                                    completion(nil, error);
                                    return;
                                }
                                if (!LCUpdaterTranslationOutputWithinLimit(
                                        0, joined.length,
                                        kMaxTranslatedCharactersTotal)) {
                                    completion(nil, LCLocalized(
                                        @"Invalid response"));
                                    return;
                                }
                                completion(joined, nil);
                            }];
                    // Halves queue for fresh slots; this
                    // chunk's slot must be free first, and
                    // the joined completion runs after it.
                    releaseOnce();
                    [stepper start];
                    return;
                }
            }
            NSString *failure = truncated
                ? LCLocalized(parseError)
                : (failureMessage ?:
                       LCLocalized(@"Empty translation"));
            releaseOnce();
            completion(nil, failure);
            return;
        }
        // Success proves the config works again: clear the
        // breaker before releasing the slot, so queued work
        // does not fail fast against a stale verdict. The
        // alert coalescing state is deliberately NOT cleared
        // here: this is one chunk of one row, and clearing on
        // every chunk success re-armed the failure alert for
        // the rows still failing (success/failure interleave
        // = one alert per failure). Coalescing entries expire
        // with their window; a config change clears them.
        LCClearAccountBreaker(configFingerprint,
                              chunkStartedAt);
        // A downgraded shape that just carried a successful
        // request is proven: remember it so later chunks
        // start from it. Remembered before the slot frees,
        // like the breaker clear, so queued work picks it up.
        // Remember the body actually sent, not the pending
        // template: while this retry queued, another row may
        // have proven and remembered a newer shape that
        // LCApplyDowngradeShape layered over the pending one,
        // and writing the stale pending shape back would
        // clobber that proven shape.
        if (pendingDowngradeShape) {
            LCRememberDowngradeShape(configFingerprint, body);
        }
        releaseOnce();
        completion(translated, nil);
    });
    }, ^{
        completion(nil, LCLocalized(@"Translation queue is full, try again later"));
    });
}

/// In-flight top-level translations by cache key + config
/// fingerprint, each with
/// the finish blocks waiting on it. Identical concurrent
/// requests (snapshot refresh re-triggering auto-translate,
/// leave/re-enter, description/subtitle/full-notes carrying
/// the same text) coalesce onto one billed translation
/// instead of each paying for its own. Guarded by its lock;
/// entries are removed before fan-out so a waiter that
/// re-enters from its completion starts fresh (or hits the
/// cache the leader just stored).
static NSLock *LCInFlightTranslationsLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; });
    return lock;
}
static NSMutableDictionary<NSString *,
    NSMutableArray<void (^)(NSString *, NSString *)> *>
    *LCInFlightTranslations;

void LCUpdaterTranslateText(NSString *text, NSString *targetLanguage,
                            void (^completion)(NSString *, NSString *)) {
    // Same batch gate as FetchModels: capture provider/
    // base/model/key/epochs only after the batch settles,
    // never start (or cache/coalesce) under a transient
    // mid-batch config. Deferred work re-enters here and
    // captures the settled config; queue-full fails
    // config-changed, which the auto-retry stamp recovers.
    NSInteger deferral = LCDeferStartIfInConfigBatch(^{
        LCUpdaterTranslateText(text, targetLanguage, completion);
    });
    if (deferral == 1) {
        return;
    }
    if (deferral == 2) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(nil, LCLocalized(
                    @"Translation configuration changed"));
            }
        });
        return;
    }
    void (^finish)(NSString *, NSString *) = ^(NSString *translated,
                                               NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(translated, error);
            }
        });
    };
    if (!LCUpdaterTranslationEnabled()) {
        // Central gate: no caller (auto or manual, present or
        // future) reaches the cache or the network while off.
        finish(nil, LCLocalized(@"Translation is off"));
        return;
    }
    if (!text.length) {
        finish(nil, LCLocalized(@"Nothing to translate"));
        return;
    }
    // Length before the cache-load queue too: a waiter
    // retains its text, so an over-limit input must never
    // enqueue (the check below stays as the backstop for
    // the loaded path). Nothing over the limit was ever
    // stored, so no cache hit is lost.
    if (!LCUpdaterTranslationTextWithinLimit(text)) {
        finish(nil, [NSString stringWithFormat:
            LCLocalized(@"Text is too long to translate (%lu character limit)"),
            (unsigned long)kMaxTranslationCharacters]);
        return;
    }
    if (!LCCacheIsLoaded()) {
        // First translation this launch: load the cache file
        // off-main, then re-enter (config captured after the
        // load, cache hit still served, nothing billed).
        LCEnsureCacheLoaded(^{
            LCUpdaterTranslateText(text, targetLanguage, completion);
        }, ^{
            finish(nil, LCLocalized(
                @"Translation queue is full, try again later"));
        });
        return;
    }
    // Capture provider/base/model and both epochs now: a
    // settings change mid-flight aborts queued/sequential
    // chunks and cancels/discards in-flight work (epoch +
    // fingerprint checks in LCTranslateChunk), and a cache
    // clear mid-flight blocks the writeback (cache epoch).
    uint64_t configEpoch = LCCurrentConfigEpoch();
    uint64_t cacheEpoch = LCCurrentCacheEpoch();
    NSString *provider = LCUpdaterTranslationProvider();
    NSString *base = LCUpdaterTranslationBaseURL();
    NSString *origin = LCUpdaterTranslationOriginForBaseURL(base);
    NSString *model = LCUpdaterTranslationModel();
    if (!model) {
        finish(nil, LCLocalized(@"No model configured"));
        return;
    }
    // Length before hash/scan: hashing an unbounded text for
    // a cache key (then scanning it for chunks) was work an
    // over-limit input never needed. Nothing over the limit
    // was ever stored, so no cache hit is lost by checking
    // first.
    if (!LCUpdaterTranslationTextWithinLimit(text)) {
        finish(nil, [NSString stringWithFormat:
            LCLocalized(@"Text is too long to translate (%lu character limit)"),
            (unsigned long)kMaxTranslationCharacters]);
        return;
    }
    // Hash outside the cache lock; only the dictionary probe
    // holds it.
    NSString *cacheKey = LCUpdaterTranslationCacheKey(
        text, provider, origin, model, targetLanguage);
    [LCTranslationCacheLock() lock];
    // In-memory mirror, like stores: re-reading/re-parsing the
    // whole cache file on every lookup defeated it, and a
    // failed file write made a just-stored entry unfindable.
    // Origin-scoped: the same model name on another custom
    // endpoint misses instead of serving its translation.
    NSString *cached = LCTrimmed(LCInMemoryCacheLocked(nil)[cacheKey]);
    [LCTranslationCacheLock() unlock];
    if (cached) {
        finish(cached, nil);
        return;
    }
    if (!base) {
        finish(nil, LCLocalized(@"No API base URL configured"));
        return;
    }
    NSString *apiKey = LCUpdaterTranslationAPIKeyRead();
    if (!apiKey) {
        finish(nil, LCLocalized(@"No API key configured"));
        return;
    }
    NSURL *endpoint = LCUpdaterTranslationEndpoint(base);
    if (!endpoint) {
        finish(nil, LCLocalized(@"Invalid API base URL"));
        return;
    }
    // Config fingerprint for the breaker and the epoch gate:
    // any provider/origin/model/key/enabled change is a new
    // fingerprint and retries at once; the key enters only as
    // its hash. Matches LCCurrentConfigFingerprint while the
    // captured config is still the effective one.
    NSString *configFingerprint = LCUpdaterTranslationCacheKey(
        apiKey, provider, origin, model, @"enabled");
    NSString *breakerMessage =
        LCAccountBreakerMessageFor(configFingerprint);
    if (breakerMessage) {
        // Fail fast: no request, no in-flight slot. The UI
        // coalesces the alert to once per cooldown.
        finish(nil, breakerMessage);
        return;
    }
    NSArray<NSString *> *chunks =
        LCUpdaterTranslationMergeSmallChunks(
            LCUpdaterTranslationChunks(text, 4000), 4000);
    if (chunks.count > kMaxTranslationChunks) {
        // Unreachable within the character cap (48 is its
        // arithmetic worst case, and merging only lowers
        // the count); kept as a backstop with a message
        // that names the actual bound instead of blaming
        // the character limit the text already passed.
        finish(nil, LCLocalized(
            @"Text is too long to translate (too many sections)"));
        return;
    }
    // Coalesce identical in-flight requests and bound distinct
    // top-level translations. Registration is after cache +
    // config validation, so cache hits and config errors never
    // occupy a slot; a coalesced waiter shares the leader's
    // result exactly once via finishAll below. The key is
    // cacheKey + config fingerprint: cacheKey alone excludes
    // the key, so the same text under a rotated key would
    // have coalesced onto a leader still billing the old
    // config (and inherited its breaker verdict) instead of
    // starting fresh.
    // Epoch in the key: a config change-and-change-back
    // restores the fingerprint but bumps the epoch, and a
    // waiter captured after it must not inherit the doomed
    // pre-change leader's config-changed failure.
    NSString *inFlightKey = [NSString stringWithFormat:@"%@|%@|%llu",
        cacheKey, configFingerprint,
        (unsigned long long)configEpoch];
    [LCInFlightTranslationsLock() lock];
    if (!LCInFlightTranslations) {
        LCInFlightTranslations = [NSMutableDictionary dictionary];
    }
    NSMutableArray<void (^)(NSString *, NSString *)> *waiters =
        LCInFlightTranslations[inFlightKey];
    if (waiters) {
        if (waiters.count >= 64) {
            // Identical-text waiters are unbounded otherwise:
            // a caller loop could retain finish blocks (and
            // their captures) without limit behind one leader.
            [LCInFlightTranslationsLock() unlock];
            finish(nil, LCLocalized(
                @"Translation queue is full, try again later"));
            return;
        }
        [waiters addObject:[finish copy]];
        [LCInFlightTranslationsLock() unlock];
        return;
    }
    if (LCInFlightTranslations.count >=
            kMaxInFlightTopLevelTranslations) {
        [LCInFlightTranslationsLock() unlock];
        // Same fail-fast as a full request queue: auto
        // failures are silent, manual ones can retry.
        finish(nil, LCLocalized(
            @"Translation queue is full, try again later"));
        return;
    }
    LCInFlightTranslations[inFlightKey] =
        [NSMutableArray arrayWithObject:[finish copy]];
    [LCInFlightTranslationsLock() unlock];
    // Exactly-once under a lock: finishAll can be reached
    // from different sessions' delegate queues, and the
    // old unsynchronized check-then-set could fan out twice.
    NSLock *finishedAllLock = [[NSLock alloc] init];
    __block BOOL finishedAll = NO;
    void (^finishAll)(NSString *, NSString *) =
        ^(NSString *translated, NSString *error) {
        [finishedAllLock lock];
        if (finishedAll) {
            [finishedAllLock unlock];
            return;
        }
        finishedAll = YES;
        [finishedAllLock unlock];
        [LCInFlightTranslationsLock() lock];
        NSMutableArray<void (^)(NSString *, NSString *)> *all =
            LCInFlightTranslations[inFlightKey];
        [LCInFlightTranslations removeObjectForKey:inFlightKey];
        [LCInFlightTranslationsLock() unlock];
        for (void (^waiter)(NSString *, NSString *) in all ?: @[]) {
            waiter(translated, error);
        }
    };
    // One budget for the whole text: chunks run sequentially in
    // order, so consumption (and the joined result) stays ordered.
    NSMutableArray<NSNumber *> *splitBudget =
        LCUpdaterTranslationSplitBudget(kSplitExtraRequestBudget);
    LCSequentialTranslationStepper *stepper =
        [[LCSequentialTranslationStepper alloc]
            initWithItems:chunks
            partValidator:^NSString *(NSString *part,
                                      NSUInteger totalCharacters) {
                // Aggregate bound checked per part, so
                // retained parts never grow past the cap
                // plus one part.
                return LCUpdaterTranslationOutputWithinLimit(
                        totalCharacters, part.length + 2,
                        kMaxTranslatedCharactersTotal)
                    ? nil : LCLocalized(@"Invalid response");
            }
            launch:^(NSString *chunk,
                     void (^done)(NSString *, NSString *)) {
                LCTranslateChunk(chunk, endpoint, apiKey, model,
                                 configFingerprint, configEpoch,
                                 targetLanguage,
                                 LCUpdaterTranslationRequestBody(
                                     provider, model,
                                     targetLanguage, @""),
                                 LCUpdaterTranslationDowngradeBudget(),
                                 2, splitBudget, nil, done);
            }
            finish:^(NSString *translated, NSString *error) {
                if (!translated) {
                    finishAll(nil, error);
                    return;
                }
                if (!translated.length) {
                    finishAll(nil,
                        LCLocalized(@"Empty translation"));
                    return;
                }
                // Store before fan-out: a waiter re-entering
                // from its completion hits the cache instead
                // of paying for the same translation again.
                // The store itself re-checks both epochs, so
                // a config change or cache clear racing this
                // completion cannot write back under either
                // config / into a cleared cache.
                LCStoreTranslation(text, targetLanguage,
                                   provider, origin, model,
                                   translated, cacheEpoch,
                                   configEpoch,
                                   configFingerprint);
                finishAll(translated, nil);
            }];
    [stepper start];
}
