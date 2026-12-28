// LCAppUpdater — release-notes translation (user-supplied API key).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Scheme: the user brings their own OpenAI-compatible API key. The
// key lives in the Keychain (service "LCAppUpdater", account
// "TranslationAPIKey.<provider>", AfterFirstUnlockThisDeviceOnly;
// UserDefaults fallback only when the Keychain is unavailable in
// the host process, same as the GitHub token).
//
// Host binding (the key must never reach a host the user did not
// enter it for):
//   * Preset providers (openai/deepseek/qwen) ALWAYS use their
//     preset base URL. Any stored base URL is ignored while a
//     preset is selected, so a config-backup restore (which writes
//     provider/base/model defaults directly) cannot redirect a
//     preset provider's key.
//   * The custom provider uses only the explicitly stored custom
//     base URL. An empty custom base means NO endpoint (nil) —
//     there is never a fallback to api.openai.com.
//   * When a key is written, the effective base ORIGIN at that
//     moment — scheme, host, port and path, normalized — is
//     recorded per provider in UserDefaults
//     (LCAppUpdaterTranslationKeyHost.<provider> — deliberately
//     NOT part of any config-backup whitelist). A key is only
//     returned while the current effective origin still matches
//     the bound origin exactly. Host alone is not enough: a
//     config-backup restore (or a manual edit) that keeps the
//     host but downgrades https->http, moves the port, or points
//     the path elsewhere must not receive the key. Missing/
//     mismatched binding (including a legacy host-only binding)
//     reads as "no key"; the user re-enters the key for the new
//     origin. A key entered before any custom base URL is set
//     stays unusable until re-entered after the base URL exists.
//   * Which store holds the current key is tracked explicitly
//     (LCAppUpdaterTranslationKeyStore.<provider>, also never in
//     a backup): a Keychain write failure falls back to
//     UserDefaults AND marks the fallback authoritative, deleting
//     the old Keychain item, so the stale Keychain copy can never
//     shadow the newer fallback key on read.
//   * Redirects are refused outright: a 3xx from the configured
//     endpoint is a configuration error, never followed, so the
//     key and the source text can never be replayed to another
//     host or path (and a redirect body is never cached).
//
// Models are per provider (LCAppUpdaterTranslationModel.<provider>;
// defaults gpt-4o-mini / deepseek-chat / qwen-turbo; custom has no
// default). Translations are cached on disk keyed by
// SHA-256(provider + normalized origin + model + target language
// + source text), so re-opening the same notes never re-bills the
// user's key, and the same model name on a different endpoint
// never serves another endpoint's cached translation. Truncated
// (finish_reason=length) output is an error and is never cached.
//
// Config epoch: disabling translation, deleting/rotating the
// key, or switching provider/base/model bumps an epoch and
// cancels in-flight requests whose captured config no longer
// matches; queued and sequential chunks re-check enabled +
// epoch + config fingerprint before starting, so they never
// bill the old config. Clearing the cache bumps a separate
// cache epoch so an in-flight result cannot write back into a
// just-cleared cache.

#import <Foundation/Foundation.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

/// Master switch for the whole translation feature. Default OFF:
/// a fresh install, and an existing user who never turned it on,
/// get no auto-translation and no Translate entry points, even
/// with a provider/key already configured (the key is retained
/// untouched and works again once this is turned on).
BOOL LCUpdaterTranslationEnabled(void);
void LCUpdaterSetTranslationEnabled(BOOL enabled);

/// Saved API key for the current provider (trimmed), or nil when
/// none is saved OR the key's bound origin does not match the
/// current effective base origin (see origin binding above).
NSString * _Nullable LCUpdaterTranslationAPIKeyRead(void);
/// Save a key for the current provider, binding it to the current
/// effective base origin (nil/empty clears the key, its origin
/// binding, its store marker, and any legacy storage). A key saved
/// while there is no effective base URL (custom provider with no
/// base) is stored unbound and reads back as nil until re-entered
/// once a base URL exists.
typedef NS_ENUM(NSInteger, LCUpdaterTranslationKeyWriteResult) {
    LCUpdaterTranslationKeyWriteKeychain = 0, // includes clear
    LCUpdaterTranslationKeyWritePlaintextConsented,
    LCUpdaterTranslationKeyWriteNeedsPlaintextConsent,
    /// A clear whose Keychain delete failed (other than
    /// item-not-found): the defaults binding/marker/fallback
    /// are still removed, so the surviving item reads as
    /// stored-but-unusable and stays visible/clearable,
    /// but the key was NOT proven deleted and callers must
    /// not report it cleared.
    LCUpdaterTranslationKeyWriteFailed,
    /// The new key WAS saved and is authoritative
    /// (Keychain, or consented plaintext fallback), but a
    /// stale Keychain item — the old provider item on the
    /// fallback path, or legacy single-account storage —
    /// could not be deleted (SecItemDelete failed other
    /// than item-not-found). The store marker hides it
    /// from reads, but a secret the user replaced still
    /// exists and callers must not report a clean write.
    LCUpdaterTranslationKeyWriteStaleKeychainItem,
};
/// Plaintext fallback requires explicit consent, same gate as
/// the GitHub token: with allowPlaintext NO and a Keychain
/// failure, nothing is stored or rebound and the result is
/// NeedsPlaintextConsent.
LCUpdaterTranslationKeyWriteResult
LCUpdaterTranslationAPIKeyWrite(NSString * _Nullable key,
                               BOOL allowPlaintext);

/// YES when any plaintext UserDefaults copy of the current
/// provider's key exists (authoritative fallback, stale, or
/// legacy), whatever origin it is bound to. Surfaced in
/// settings, never silent.
BOOL LCUpdaterTranslationAPIKeyStoredInFallback(void);

/// Whether a key is stored for the current provider at all,
/// including one LCUpdaterTranslationAPIKeyRead cannot return
/// because it is bound to a different origin (or is legacy
/// unbound storage). Settings uses this so a stored-but-
/// unusable key is visible and explicitly clearable instead of
/// looking "Not configured" while still on disk.
typedef NS_ENUM(NSInteger, LCUpdaterTranslationStoredKeyState) {
    LCUpdaterTranslationStoredKeyStateNone = 0,
    /// Stored and readable for the current origin (Keychain).
    LCUpdaterTranslationStoredKeyStateUsable,
    /// Stored and readable, but in plaintext UserDefaults.
    LCUpdaterTranslationStoredKeyStateUsablePlaintext,
    /// Stored but bound to another origin / unbound legacy:
    /// unreadable here, never sent, still clearable.
    LCUpdaterTranslationStoredKeyStateOtherOrigin,
    LCUpdaterTranslationStoredKeyStateOtherOriginPlaintext,
};
LCUpdaterTranslationStoredKeyState
LCUpdaterTranslationAPIKeyStoredState(void);
BOOL LCUpdaterTranslationAPIKeyHasStored(void);

/// Whole-layer snapshot for cloud-sync collect, readable
/// from any queue WITHOUT switching the selected provider
/// (the old collect switched providers on the main queue,
/// freezing it for 4 Keychain reads + defaults writes).
/// Defaults are captured atomically under the config
/// capture lock, Keychain reads run lock-free against that
/// capture, and a defaults change mid-read retries (then
/// reports incomplete). Shape:
/// @{enabled, provider, baseURL?, incomplete,
///   providers: {provider: {apiKey?, model?, hasStored,
///                           storedKeyHash?}}}
/// apiKey follows the same origin gate as
/// LCUpdaterTranslationAPIKeyRead for that provider;
/// hasStored is per-provider storage only (legacy
/// single-account storage has no provider binding and does
/// not count for any provider, or the snapshot would be
/// permanently incomplete); incomplete mirrors the sync
/// collect rule (a stored but unreadable key, or a selected
/// provider this build does not know). storedKeyHash hashes
/// the authoritative stored key regardless of its origin
/// binding (hash only, never the key), so sync can tell a
/// key rotation made while the layer was unreadable from a
/// mere origin recovery of the same key. Model/baseURL are the raw stored
/// strings, exactly as sync collect read them.
NSDictionary *LCUpdaterTranslationSyncSnapshot(void);

/// Every stored translation key: all four providers, Keychain and
/// UserDefaults fallback copies, plus legacy single-account
/// storage. For diagnostics exact-secret removal only; origin
/// binding is ignored here (a stale/unbound key must still never
/// appear in an export). Never rendered.
NSArray<NSString *> *LCUpdaterTranslationAllStoredAPIKeys(void);

/// Effective OpenAI-compatible base URL: the preset URL for
/// preset providers (stored base ignored), the explicitly stored
/// custom base for the custom provider, or nil when the custom
/// provider has no (valid) base configured. Never falls back to
/// another provider's host.
NSString * _Nullable LCUpdaterTranslationBaseURL(void);
/// Set the base URL. Behaviour:
///   * Empty while a preset is selected: no-op (stays on the
///     preset; any stored custom base is preserved untouched).
///   * Empty while custom is selected: clears the custom base.
///   * A URL equal to the current preset's base while that preset
///     is selected: no-op (stays on the preset, stored custom
///     base preserved).
///   * Any other valid URL while a preset is selected: switches
///     the provider to custom and stores the URL as the custom
///     base (the preset's key stays bound to the preset host and
///     is not sent to the new host).
///   * While custom is selected: stores the URL as the custom
///     base, even if it equals some preset's base.
///   * Invalid URLs (non-http(s), no host, userinfo, query, or
///     fragment) are rejected: no-op, nothing is stored.
/// Returns YES when the value was accepted (including the
/// preset no-ops and clearing the custom base), NO when it was
/// rejected as invalid — callers must not continue a key/model
/// flow on NO, and must still validate the effective base
/// (an accepted clear leaves no effective base).
BOOL LCUpdaterTranslationSetBaseURL(NSString * _Nullable url);

/// Model for the current provider: the per-provider saved model,
/// else the provider default (openai gpt-4o-mini, deepseek
/// deepseek-chat, qwen qwen-turbo), else nil (custom with no
/// model chosen — translation then fails until one is set).
NSString * _Nullable LCUpdaterTranslationModel(void);
/// Save a model for the current provider only (nil/empty clears
/// the saved value, reverting to the provider default / nil).
void LCUpdaterTranslationSetModel(NSString * _Nullable model);

/// Provider presets: @"openai" / @"deepseek" / @"qwen" / @"custom".
/// Unknown stored values (e.g. from a config-backup restore) read
/// as @"custom"; with nothing stored, a stored base matching a
/// preset derives that preset, any other stored base derives
/// custom, and no stored base defaults to openai. Selecting a
/// provider never rewrites the stored custom base URL; the API
/// key and model are stored per provider so switching providers
/// does not clobber them.
/// All provider ids in UI order (single source of truth:
/// preset base URLs, default models and display names derive
/// from the same table in the implementation).
NSArray<NSString *> *LCUpdaterTranslationProviders(void);
/// Display-name localization key for a provider id.
NSString *LCUpdaterTranslationProviderDisplayNameKey(NSString * _Nullable provider);
NSString *LCUpdaterTranslationProvider(void);
void LCUpdaterTranslationSetProvider(NSString * _Nullable provider);
/// Preset base URL for a provider, or nil for custom/unknown.
NSString * _Nullable LCUpdaterTranslationProviderBaseURL(NSString * _Nullable provider);

/// Batch a multi-step config rewrite (cloud-sync collect/apply
/// switches providers and rewrites keys/models): config-epoch
/// bumps and in-flight cancellation are deferred to the
/// outermost End, and happen only when the effective config
/// fingerprint actually differs from the batch start — a
/// collect that restores the original provider never cancels
/// translations, an apply that changes the config cancels
/// work captured under the old one at the end. Balanced
/// calls, main queue. Captured endpoint/key are explicit, so
/// nothing bills a transient batch config; the epoch verdict
/// for work completing inside the batch is deferred to End.
void LCUpdaterTranslationBeginConfigBatch(void);
void LCUpdaterTranslationEndConfigBatch(void);

/// Current config epoch (bumped by every effective config
/// change through a setter / batch end) and fingerprint of
/// the effective config (provider / normalized origin /
/// model / key hash / enabled; a direct defaults restore
/// changes the fingerprint without bumping the epoch).
/// UI pages capture both and clear their attempted / retry /
/// displayed-translation state when either moves, then
/// re-auto under the new config instead of keeping the old
/// config's translations and burned attempts. The
/// fingerprint is a SHA-256 hex digest; never log it next
/// to a key.
uint64_t LCUpdaterTranslationConfigEpoch(void);
NSString *LCUpdaterTranslationConfigFingerprint(void);

/// Fetch model ids from GET {base}/models with the saved key.
/// Provider/base/key are captured when the call starts. Completion
/// on the main queue; ids sorted, error user-presentable. Fails
/// without a request when there is no effective base URL or no
/// origin-bound key. The response body is capped at 512 KiB while
/// streaming (declared length refused up front, accumulation
/// past the cap cancels), never buffered unbounded.
void LCUpdaterTranslationFetchModels(
    void (^completion)(NSArray<NSString *> * _Nullable models,
                       NSString * _Nullable errorMessage));

/// Normalized origin a key binds to for a base URL:
/// "scheme://host:port/path" (scheme/host lowercased, default port
/// filled in, trailing slashes stripped), or nil when the base URL
/// is invalid. Two bases share an origin only when scheme, host,
/// port AND path all match.
NSString * _Nullable LCUpdaterTranslationOriginForBaseURL(
    NSString * _Nullable baseURL);

/// Which store a key read must use, given the persisted store
/// marker (@"keychain" / @"fallback" / anything else) and whether
/// a fallback copy exists. An explicit marker wins. With no marker
/// (pre-marker build) a present fallback copy is the newer key —
/// it was only ever written when a Keychain write failed, and a
/// successful Keychain write removed it — so it wins over a stale
/// Keychain item; otherwise the Keychain is authoritative.
NSString *LCUpdaterTranslationAuthoritativeKeyStore(
    NSString * _Nullable marker, BOOL fallbackPresent);

/// Whether a Keychain read status is transient (locked
/// device, entitlement, …) rather than a definitive
/// "no item": errSecSuccess and errSecItemNotFound are
/// definitive, everything else is retryable. A retryable
/// nil must never be memoized as "no key" (B2-M1) — the
/// next read retries, so unlocking recovers without a
/// config change or restart. Status is OSStatus passed
/// as NSInteger so this header needs no Security import.
BOOL LCUpdaterTranslationKeychainReadIsRetryable(NSInteger status);

/// Provider error text with every one of `secrets` (the
/// user's own stored API keys) replaced by "***": exact,
/// JSON/\u-escaped, percent-encoded (either hex case,
/// partial forms judged decoded), base64 (standard and
/// URL-safe, padded or not, folded, embedded at any
/// offset judged decoded) and hex spellings; secrets
/// shorter than 4 characters ignored. Applied before
/// truncation, so a key straddling the length cap cannot
/// leak its prefix (a gateway echoing the key in its
/// error message must not reach UI/breaker/alert
/// storage). Also applied to translated text and model
/// ids, which a gateway could likewise echo the key into.
NSString *LCUpdaterTranslationScrubbedProviderErrorText(
    NSString * _Nullable text,
    NSArray<NSString *> * _Nullable secrets);

/// Normalized chat-completions endpoint for a base URL (adds
/// /chat/completions unless already present; nil when invalid:
/// non-http(s), no host, or userinfo/query/fragment present).
NSURL * _Nullable LCUpdaterTranslationEndpoint(NSString * _Nullable baseURL);

/// Cache key for a translation (stable across launches; includes
/// the provider and the normalized origin — see
/// LCUpdaterTranslationOriginForBaseURL — so identical model
/// names on different providers or different custom endpoints
/// do not collide. Entries stored under the pre-origin key
/// simply miss once).
NSString *LCUpdaterTranslationCacheKey(NSString *text,
                                       NSString * _Nullable provider,
                                       NSString * _Nullable origin,
                                       NSString * _Nullable model,
                                       NSString * _Nullable targetLanguage);

/// Whether an HTTP status is a redirect. Translation and
/// model-list requests refuse redirects (see the host-binding
/// notes): a 3xx is a configuration error, never followed and
/// never a circuit-breaker trip.
BOOL LCUpdaterTranslationIsRedirectStatus(NSInteger status);

/// Session configuration for every translation request
/// (chat completions and the model list): ephemeral, with
/// no URL cache and no cookie storage/acceptance. These
/// requests carry the user's API key in Authorization and
/// their source text in the body; the default session's
/// shared cache/cookie jar must never retain either, nor
/// replay cookies to the configured endpoint.
NSURLSessionConfiguration *LCUpdaterTranslationSessionConfiguration(void);

/// Chat-completions request body for one chunk. OpenAI
/// reasoning models (o-series, gpt-5 family, any provider:
/// any "/"-separated segment of the id carrying the family
/// prefix, so custom-gateway "o3-mini" and "openai/gpt-5"
/// count; the id is sent verbatim) reject a custom
/// temperature and require max_completion_tokens, so those
/// get neither temperature nor max_tokens, plus
/// reasoning_effort "low" and a doubled budget. A
/// same-named non-reasoning model rejects that shape and
/// the bounded downgrade negotiates it down. Gemini
/// models (any
/// "/"-separated segment of the model id starting with
/// "gemini", any provider/gateway; the id is sent verbatim
/// apart from the models/gemini normalization) count thinking
/// against the output budget, so they get reasoning_effort
/// "low" plus a doubled max_tokens instead of truncating (and
/// split-retrying) on reasoning alone. Every other
/// provider/model keeps temperature 0 + max_tokens unchanged.
NSDictionary *LCUpdaterTranslationRequestBody(
    NSString * _Nullable provider, NSString *model,
    NSString * _Nullable targetLanguage, NSString *chunk);

/// Bounded downgrade for a gateway that rejects a request
/// parameter (unsupported_parameter): given the provider error
/// text and the body that was sent, returns a copy with the
/// offending parameter removed/swapped (temperature and
/// reasoning_effort dropped; max_tokens <->
/// max_completion_tokens), or — when the token parameter's
/// value exceeds the model/gateway output cap — with the
/// value reduced (explicit cap parsed from the error when
/// present, otherwise halved, floor 256) under the same
/// name. Nil when the error names no parameter this body
/// carries. Callers retry
/// at most LCUpdaterTranslationDowngradeBudget() times and
/// only with a changed body, so a gateway cannot loop the
/// client into unbounded requests.
NSDictionary * _Nullable LCUpdaterTranslationDowngradedBody(
    NSString * _Nullable errorMessage, NSDictionary *body);

/// Downgrade retries allowed per chunk: 3, one per parameter
/// a body can carry (temperature, reasoning_effort, and the
/// max_tokens / max_completion_tokens swap). A gateway that
/// rejects them one at a time needs all three; the old
/// budget of 2 left the third rejection to trip the breaker
/// on a request shape that would have worked.
NSUInteger LCUpdaterTranslationDowngradeBudget(void);

/// Extract translated text from a chat-completions response body;
/// nil + error message when the body is over 512 KiB, an API error,
/// malformed, empty, truncated (finish_reason=length/max_tokens),
/// or finished for any other non-normal reason (content_filter,
/// SAFETY, refusal, unknown values — partial content is never
/// returned as a complete translation). Absent/null/empty
/// finish_reason and known-normal values (stop/STOP, end_turn,
/// stop_sequence, eos, …) are accepted. Content may be a string,
/// an array of text parts (joined), or a single content-part
/// object; a part counts as text only when its type is absent,
/// "text", or "output_text" (a refusal/reasoning part is never
/// the translation). An empty/absent message falls back to a
/// populated delta; malformed message content does not.
NSString * _Nullable LCUpdaterTranslationParseResponse(NSData * _Nullable data,
                                                       NSString * _Nullable * _Nullable errorMessage);

/// Extract sorted model ids from a GET /models response body;
/// nil + error message when the body is over 512 KiB, an API error,
/// or malformed (data must be an array; entries without a string
/// id are skipped, and a body yielding no ids is an error).
/// Retention is bounded: at most 1,000 ids, ids over 256
/// characters skipped, duplicates removed. API error detail
/// (here and in ParseResponse) carries the provider's
/// code/status/type fields alongside the message (they are
/// often the only machine-readable account/rate-limit signal,
/// e.g. insufficient_quota or API_KEY_INVALID) and is
/// truncated to 512 characters — metadata preserved — before
/// it is classified, stored, or displayed.
NSArray<NSString *> * _Nullable LCUpdaterTranslationParseModels(NSData * _Nullable data,
                                                                NSString * _Nullable * _Nullable errorMessage);

/// B08 FIFO eviction for the translation cache: `order` is
/// insertion order (oldest first); entries beyond `limit` are
/// evicted oldest-first, never by dictionary enumeration order.
/// Keys in `order` missing from `cache` are dropped; cache keys
/// missing from `order` are appended (sorted) before evicting.
void LCUpdaterTranslationCacheEvictFIFO(
    NSMutableDictionary<NSString *, NSString *> *cache,
    NSMutableArray<NSString *> *order,
    NSUInteger limit);

/// As above, additionally evicting oldest-first until the
/// total key + value UTF-8 size fits `byteLimit` (a single
/// entry over the byte limit is evicted too).
void LCUpdaterTranslationCacheEvictFIFOBytes(
    NSMutableDictionary<NSString *, NSString *> *cache,
    NSMutableArray<NSString *> *order,
    NSUInteger limit, NSUInteger byteLimit);

/// Drop every cached translation.
void LCUpdaterTranslationClearCache(void);

/// Whether text's dominant script differs from the target
/// language (CJK vs Latin heuristic), so auto-translation only
/// fires when it would actually change the language. Short or
/// script-neutral text (versions, URLs) returns NO.
BOOL LCUpdaterTextNeedsTranslation(NSString *text,
                                   NSString * _Nullable targetLanguage);

/// Split text into translation chunks of at most maxLength
/// characters, preferring paragraph/line/space boundaries so no
/// chunk is cut mid-sentence when avoidable. Joining the chunks
/// with a blank line reproduces the content (modulo boundary
/// whitespace).
NSArray<NSString *> *LCUpdaterTranslationChunks(NSString *text,
                                                NSUInteger maxLength);

/// Merge adjacent chunks while the joined length (blank-line
/// separator included) stays within maxLength. Boundary
/// spacing can split a text inside the 64,000-character
/// limit into many ~1,400-character chunks; merging them
/// back up keeps the request count (and the chunk cap)
/// from rejecting text the character limit already passed.
/// Chunk order and content are preserved.
NSArray<NSString *> *LCUpdaterTranslationMergeSmallChunks(
    NSArray<NSString *> *chunks, NSUInteger maxLength);

/// Shared split-retry budget for ONE top-level translation: at
/// most `extraRequests` additional requests across every chunk
/// and every split level combined (depth alone let each chunk
/// branch into up to 7 requests). Create one per
/// LCUpdaterTranslateText call and pass it down; consumption is
/// in chunk order, so earlier chunks keep priority and result
/// order is unchanged.
NSMutableArray<NSNumber *> *LCUpdaterTranslationSplitBudget(
    NSUInteger extraRequests);
/// Spend `requests` from the budget. Returns NO and spends
/// nothing when fewer than `requests` remain.
BOOL LCUpdaterTranslationConsumeSplitBudget(
    NSMutableArray<NSNumber *> *budget, NSUInteger requests);

/// Whether text is within the per-call input bound
/// (64,000 characters; auto and manual share it). Longer
/// text is rejected by LCUpdaterTranslateText after a cache
/// miss instead of fanning out into unbounded billed chunk
/// requests; a cached translation is still served.
BOOL LCUpdaterTranslationTextWithinLimit(NSString * _Nullable text);

/// Whether adding `adding` translated characters to `current`
/// stays within `limit` (overflow-safe). Per-response output
/// is capped at 32,768 characters in the parser and the
/// joined top-level result at 262,144; over either bound the
/// translation is an invalid response, never presented or
/// cached.
BOOL LCUpdaterTranslationOutputWithinLimit(NSUInteger current,
                                           NSUInteger adding,
                                           NSUInteger limit);

/// Translate text (cache first). Provider/base/key/model are
/// captured when the call starts; a config change mid-flight
/// (disable, key delete/rotate, provider/base/model switch)
/// aborts queued/sequential chunks, cancels the in-flight
/// request where possible, and discards its result instead of
/// caching it under either config.
/// Completion on the main queue. Errors are user-presentable
/// messages (no base URL / model / key configured, HTTP status,
/// API error text, truncated output); the key is never logged.
/// At most 4 chat-completions requests run concurrently across
/// all callers; excess chunk requests queue FIFO (cache hits
/// never queue), each response body is capped at 512 KiB while
/// streaming, at most 12 distinct top-level translations are
/// in flight (identical concurrent requests coalesce onto
/// one), and translated output is character-capped per
/// response and in total.
/// Failure classes that trip the circuit breaker in
/// LCUpdaterTranslateText: repeat requests for the same
/// provider/base/model/key fail fast with the same message,
/// without a network request, until the config changes
/// (different fingerprint) or the cooldown passes.
typedef NS_ENUM(NSInteger, LCUpdaterTranslationFailureClass) {
    /// Ordinary failure: no breaker.
    LCUpdaterTranslationFailureClassNone = 0,
    /// Account/config error (bad key, exhausted balance /
    /// quota, suspended/expired account, wrong base path):
    /// 5-minute cooldown. HTTP 401/402/404/405 always (the
    /// parameter downgrade only runs on 400/422, so a 404
    /// has no downgrade path to protect); HTTP 403 only
    /// with account wording (a plain forbidden must not
    /// trip it); 200 error bodies by auth/payment phrases,
    /// including parameter-shape rejections (the chunk
    /// path downgrades before consulting the breaker, so
    /// those only trip once negotiation is exhausted).
    /// Phrase needles
    /// only — bare "balance" ("load balancer"),
    /// "insufficient" ("insufficient capacity") and
    /// "billing"/"quota" never match.
    LCUpdaterTranslationFailureClassAccount,
    /// Rate limit (HTTP 429 or rate-limit wording, unless
    /// the body says the quota/balance is actually gone):
    /// 60-second cooldown.
    LCUpdaterTranslationFailureClassRateLimit,
};
LCUpdaterTranslationFailureClass
LCUpdaterTranslationFailureClassify(
    NSString * _Nullable errorMessage);

/// Whether a successful chunk may clear an open breaker: only
/// when the breaker tripped at or before the chunk started
/// (or never tripped). A chunk that started before a
/// concurrent chunk tripped the breaker proves nothing about
/// the newer verdict and must not clear it.
BOOL LCUpdaterTranslationBreakerSuccessClears(
    NSDate * _Nullable trippedAt,
    NSDate * _Nullable chunkStartedAt);

/// Whether a failure is an account error (see above).
BOOL LCUpdaterTranslationFailureIsAccountError(
    NSString * _Nullable errorMessage);

/// Whether a chunk failure should trip the breaker, given
/// whether a parameter downgrade was already attempted
/// for the chunk: classified failures always; a 422
/// still failing after a downgrade attempt, and a
/// 400/200-body failure with parameter-shape wording,
/// are proven permanent config errors, as is a
/// token-value-too-large rejection at the downgrade
/// floor. Content outcomes (content filter/safety/
/// refusal, input/context length, truncation/empty/
/// invalid) never trip: a content-type 400 landing
/// after a downgrade must not silence every other row.
BOOL LCUpdaterTranslationFailureShouldTripBreaker(
    NSString * _Nullable errorMessage,
    BOOL downgradeAttempted);

/// Retry-After header value as a delay in seconds
/// (integer or HTTP-date relative to `now`; 0 when
/// absent/unparseable/past, clamped to one hour). The
/// breaker cooldown and auto-retry delay honour it via
/// a "(Retry-After: Ns)" marker in the failure message.
NSTimeInterval LCUpdaterTranslationRetryAfterDelay(
    NSString * _Nullable headerValue,
    NSDate * _Nullable now);

/// Queue-full re-auto delay for the Nth consecutive
/// queue-full arming (0-based): 5 s doubling to a 60 s
/// cap, so a long-full queue backs off instead of waking
/// every row every 5 seconds, without count-capping
/// (burning) rows that would translate once it drains.
NSTimeInterval LCUpdaterTranslationQueueFullAutoRetryDelay(
    NSUInteger consecutiveQueueFull);

/// Alert coalescing for manual translation failures: returns
/// YES once per normalized failure class + fingerprint
/// (account: once per 5-minute cooldown; rate-limit and
/// other errors: once per minute), NO for repeats inside
/// the window. Volatile detail (request ids, amounts) is
/// normalized out, and alternating errors (A-B-A) do not
/// re-alert. Manual multi-row failures (every row hitting
/// the same HTTP 402) therefore present a single alert
/// instead of one per row. Call only when about to present;
/// auto-translate failures never call this and stay silent.
/// On YES, `token` (when non-NULL) receives the consumed
/// entry's timestamp: pass it to
/// LCUpdaterTranslationReleaseFailureAlert to roll back
/// exactly this entry. On NO it is set to nil.
BOOL LCUpdaterTranslationConsumeFailureAlert(
    NSString * _Nullable errorMessage,
    NSDate * _Nullable * _Nullable token);

/// Clear alert coalescing state. Called on config change
/// (provider/base/model/key/enabled) only — never on chunk
/// success, which would re-arm the alert for rows still
/// failing. Entries otherwise expire with their window, so
/// a failure that was fixed and later recurs alerts again
/// instead of staying suppressed.
void LCUpdaterTranslationClearFailureAlertState(void);

/// Roll back one consumed failure alert whose presentation
/// was dropped before it showed (e.g. the host stopped being
/// the visible top page while queued): removes the entry
/// only when it is still the one `token` came from, so a
/// stale rollback (the entry expired, was cleared, and a
/// newer failure consumed a fresh one meanwhile) cannot
/// delete the newer entry and re-arm the alert. Other
/// failures stay coalesced. A nil token removes nothing.
void LCUpdaterTranslationReleaseFailureAlert(
    NSString * _Nullable errorMessage,
    NSDate * _Nullable token);

/// Whether an auto-translate failure was a transient gate
/// rejection — queue full or an open account/rate-limit
/// breaker — rather than a verdict on the text/config.
/// Auto callers clear their attempted flag for these (with
/// the delay below) so re-auto stays possible once the
/// queue drains, the config is fixed, or the cooldown
/// passes, instead of the row staying untranslated until
/// the page is rebuilt.
BOOL LCUpdaterTranslationFailureAllowsAutoRetry(
    NSString * _Nullable errorMessage);
/// Minimum delay before re-auto after such a failure
/// (config-changed 5 s; queue full backing off 5 s -> 60 s
/// over consecutive armings, reset by a success or config
/// change; breaker the full cooldown + 1 s, honouring a
/// provider Retry-After marker in the message; 0 when not
/// retryable). Guards the immediate row-reload
/// reconfiguration from looping on a fail-fast rejection.
NSTimeInterval LCUpdaterTranslationAutoRetryDelay(
    NSString * _Nullable errorMessage);

/// Breaker-class auto-retries allowed per config
/// fingerprint + text (2): after the initial attempt, a
/// row/description may re-auto at most twice more against
/// an account/rate-limit breaker. Without the cap every
/// cooldown expiry re-autoed, failed fast, and re-armed
/// another wakeup forever on a static page. Queue-full and
/// config-changed rejections are not breaker verdicts and
/// do not count. Callers reset the count on success; a
/// fingerprint change is a new key (and clears the state),
/// so fixing the config always earns a fresh budget.
/// Manual taps are never gated by the cap.
NSUInteger LCUpdaterTranslationMaxBreakerAutoRetries(void);
/// Whether one more auto-retry may be armed for this
/// failure given how many breaker retries were already
/// armed for the same fingerprint + text. NO for ordinary
/// (non-retryable) failures and once the breaker cap is
/// used up; YES for queue-full / config-changed at any
/// count.
BOOL LCUpdaterTranslationAutoRetryCapAllows(
    NSString * _Nullable errorMessage,
    NSUInteger breakerRetriesUsed);
/// Stable identity for one auto-retry budget: SHA-256 over
/// the config fingerprint + source text, so the same row
/// text under a fixed config (new fingerprint) or edited
/// text under the same config starts a fresh count, while
/// row-index reuse with different notes never inherits
/// another text's spent retries.
NSString *LCUpdaterTranslationAutoRetryKey(
    NSString * _Nullable configFingerprint,
    NSString * _Nullable text);

void LCUpdaterTranslateText(NSString *text, NSString * _Nullable targetLanguage,
                            void (^completion)(NSString * _Nullable translated,
                                               NSString * _Nullable errorMessage));

NS_ASSUME_NONNULL_END
