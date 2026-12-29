// LCAppUpdater — translation policy tests (endpoint, cache key,
// parse, provider/base/model defaults, key host binding).
//
// The defaults-based tests snapshot every defaults key they touch
// and restore it afterwards. Key-binding tests seed the
// UserDefaults fallback copy + bound-host directly instead of
// writing a key. Mismatch/missing-binding reads never touch
// the host Keychain (gate first); an origin-matching fallback
// read may migrate the copy into the Keychain (B2-M2), so
// plaintext-state assertions accept the migrated state too.
#import <Foundation/Foundation.h>
#include <stdio.h>
#import <string.h>
#import "LCUpdaterTranslation.h"

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// B08 FIFO eviction for the translation cache: `order` is
/// insertion order (oldest first); entries beyond `limit` are
/// evicted oldest-first, never by dictionary enumeration order.
/// Keys in `order` missing from `cache` are dropped; cache keys
/// missing from `order` are appended (sorted) before evicting.
static void LCUpdaterTranslationCacheEvictFIFO(
    NSMutableDictionary<NSString *, NSString *> *cache,
    NSMutableArray<NSString *> *order,
    NSUInteger limit) {
    LCUpdaterTranslationCacheEvictFIFOBytes(cache, order, limit,
                                            NSUIntegerMax);
}

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { failures++; fprintf(stderr, "FAIL: %s\n", name); } \
} while (0)

static NSData *LCJSON(NSString *json) {
    return [json dataUsingEncoding:NSUTF8StringEncoding];
}

int main(void) {
    @autoreleasepool {
        // --- Endpoint normalization / validation ---
        CHECK([LCUpdaterTranslationEndpoint(@"https://api.openai.com/v1")
                  .absoluteString
                  isEqualToString:@"https://api.openai.com/v1/chat/completions"],
              "endpoint appends chat/completions");
        CHECK([LCUpdaterTranslationEndpoint(@"https://api.deepseek.com/")
                  .absoluteString
                  isEqualToString:@"https://api.deepseek.com/chat/completions"],
              "endpoint trims trailing slash");
        CHECK([LCUpdaterTranslationEndpoint(
                  @"https://x.example/v1/chat/completions").absoluteString
                  isEqualToString:@"https://x.example/v1/chat/completions"],
              "endpoint keeps full path");
        CHECK(LCUpdaterTranslationEndpoint(@"not a url") == nil,
              "endpoint rejects garbage");
        CHECK(LCUpdaterTranslationEndpoint(@"ftp://x.example") == nil,
              "endpoint rejects non-http");
        CHECK(LCUpdaterTranslationEndpoint(nil) == nil,
              "endpoint rejects nil");
        CHECK(LCUpdaterTranslationEndpoint(@"") == nil,
              "endpoint rejects empty");
        CHECK(LCUpdaterTranslationEndpoint(
                  @"https://user@x.example/v1") == nil,
              "endpoint rejects userinfo");
        CHECK(LCUpdaterTranslationEndpoint(
                  @"https://user:pass@x.example/v1") == nil,
              "endpoint rejects userinfo with password");
        CHECK(LCUpdaterTranslationEndpoint(
                  @"https://x.example/v1?api-version=1") == nil,
              "endpoint rejects query");
        CHECK(LCUpdaterTranslationEndpoint(
                  @"https://x.example/v1#frag") == nil,
              "endpoint rejects fragment");

        // --- Cache key ---
        NSString *originA = LCUpdaterTranslationOriginForBaseURL(
            @"https://a.example/v1");
        NSString *key1 = LCUpdaterTranslationCacheKey(
            @"notes", @"custom", originA, @"m1",
            @"Simplified Chinese");
        NSString *key2 = LCUpdaterTranslationCacheKey(
            @"notes", @"custom", originA, @"m1",
            @"Simplified Chinese");
        NSString *key3 = LCUpdaterTranslationCacheKey(
            @"notes", @"custom", originA, @"m2",
            @"Simplified Chinese");
        NSString *key4 = LCUpdaterTranslationCacheKey(
            @"other", @"custom", originA, @"m1",
            @"Simplified Chinese");
        NSString *key5 = LCUpdaterTranslationCacheKey(
            @"notes", @"deepseek", originA, @"m1",
            @"Simplified Chinese");
        CHECK([key1 isEqualToString:key2] && key1.length == 64,
              "cache key stable");
        CHECK(![key1 isEqualToString:key3], "cache key varies by model");
        CHECK(![key1 isEqualToString:key4], "cache key varies by text");
        CHECK(![key1 isEqualToString:key5],
              "cache key varies by provider (same model name)");
        // Same provider + same model name, different custom
        // endpoint: must miss, never serve endpoint A's
        // cached translation under endpoint B.
        NSString *keyOtherOrigin = LCUpdaterTranslationCacheKey(
            @"notes", @"custom",
            LCUpdaterTranslationOriginForBaseURL(
                @"https://b.example/v1"),
            @"m1", @"Simplified Chinese");
        CHECK(![key1 isEqualToString:keyOtherOrigin],
              "cache key varies by origin (custom A vs B, same model)");
        // Origin spelling variants normalize to the same key.
        CHECK([key1 isEqualToString:LCUpdaterTranslationCacheKey(
                  @"notes", @"custom",
                  LCUpdaterTranslationOriginForBaseURL(
                      @"https://A.example:443/v1/"),
                  @"m1", @"Simplified Chinese")],
              "cache key origin spelling variants match");
        // models/gemini-… and the bare id are one model for
        // the cache key (and every fingerprint built from it).
        CHECK([LCUpdaterTranslationCacheKey(
                    @"notes", @"custom", originA,
                    @"models/gemini-3.5-flash-lite", @"English")
                isEqualToString:LCUpdaterTranslationCacheKey(
                    @"notes", @"custom", originA,
                    @"gemini-3.5-flash-lite", @"English")],
              "cache key normalizes models/gemini id");
        // Field-boundary collision: newline in a crafted model
        // name must not alias another provider/model pair.
        CHECK(![LCUpdaterTranslationCacheKey(
                    @"notes", @"a\nb", @"o", @"c", @"English")
                isEqualToString:LCUpdaterTranslationCacheKey(
                    @"notes", @"a", @"o", @"b\nc", @"English")],
              "cache key fields cannot collide across boundaries");

        // Lone surrogates: no UTF-8 encoding exists, so the
        // cache key hashes UTF-16LE code units — never nil
        // material, and distinct lone-surrogate texts must
        // not collide with each other or with the text
        // minus the surrogate.
        unichar loneHigh[] = {'a', 0xD800, 'b'};
        unichar loneHigh2[] = {'a', 0xD801, 'b'};
        unichar loneLow[] = {'a', 0xDC00, 'b'};
        NSString *loneText = [NSString
            stringWithCharacters:loneHigh length:3];
        NSString *loneKey = LCUpdaterTranslationCacheKey(
            loneText, @"custom", originA, @"m1", @"English");
        CHECK(loneKey.length == 64,
              "lone-surrogate cache key is a full hash");
        CHECK([loneKey isEqualToString:
                  LCUpdaterTranslationCacheKey(
                      loneText, @"custom", originA, @"m1",
                      @"English")],
              "lone-surrogate cache key stable");
        CHECK(![loneKey isEqualToString:
                   LCUpdaterTranslationCacheKey(
                       [NSString stringWithCharacters:loneHigh2
                                               length:3],
                       @"custom", originA, @"m1", @"English")],
              "distinct lone surrogates, distinct cache keys");
        CHECK(![loneKey isEqualToString:
                   LCUpdaterTranslationCacheKey(
                       [NSString stringWithCharacters:loneLow
                                               length:3],
                       @"custom", originA, @"m1", @"English")],
              "lone high vs lone low, distinct cache keys");
        CHECK(![loneKey isEqualToString:
                   LCUpdaterTranslationCacheKey(
                       @"ab", @"custom", originA, @"m1",
                       @"English")],
              "lone surrogate does not alias dropped text");
        // Chunking sanitizes unpaired surrogates to U+FFFD
        // so the JSON request body always serializes.
        NSArray<NSString *> *loneChunks =
            LCUpdaterTranslationChunks(loneText, 4000);
        CHECK(loneChunks.count == 1 &&
              [loneChunks.firstObject
                  containsString:@"\uFFFD"],
              "chunk sanitizes lone surrogate to U+FFFD");
        NSDictionary *loneBody = LCUpdaterTranslationRequestBody(
            @"custom", @"m1", @"English", loneText);
        CHECK([NSJSONSerialization
                  dataWithJSONObject:loneBody options:0
                               error:nil].length > 0,
              "request body with lone surrogate serializes");

        // --- Redirect refusal classification ---
        CHECK(LCUpdaterTranslationIsRedirectStatus(301) &&
              LCUpdaterTranslationIsRedirectStatus(302) &&
              LCUpdaterTranslationIsRedirectStatus(307) &&
              LCUpdaterTranslationIsRedirectStatus(308),
              "3xx statuses are redirects");
        CHECK(!LCUpdaterTranslationIsRedirectStatus(200) &&
              !LCUpdaterTranslationIsRedirectStatus(400) &&
              !LCUpdaterTranslationIsRedirectStatus(-1),
              "non-3xx statuses are not redirects");
        // The redirect failure message must never trip the
        // account/rate-limit breaker.
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"Translation endpoint redirected (HTTP 302); "
                  @"check the API base URL") ==
                  LCUpdaterTranslationFailureClassNone,
              "redirect failure does not trip breaker");

        // --- Session configuration: ephemeral, no shared
        // cache/cookies for Authorization-bearing requests ---
        NSURLSessionConfiguration *sessionConfig =
            LCUpdaterTranslationSessionConfiguration();
        CHECK(sessionConfig.URLCache == nil,
              "translation session has no URL cache");
        CHECK(sessionConfig.requestCachePolicy ==
                  NSURLRequestReloadIgnoringLocalCacheData,
              "translation session ignores local cache");
        CHECK(sessionConfig.HTTPCookieStorage == nil,
              "translation session has no cookie storage");
        CHECK(sessionConfig.HTTPCookieAcceptPolicy ==
                  NSHTTPCookieAcceptPolicyNever,
              "translation session never accepts cookies");
        CHECK(!sessionConfig.HTTPShouldSetCookies,
              "translation session does not set cookies");

        // --- Key clear failure is its own result, distinct
        // from a successful clear and from the consent gate
        // (a failed SecItemDelete must not read as cleared).
        CHECK(LCUpdaterTranslationKeyWriteFailed !=
                  LCUpdaterTranslationKeyWriteKeychain &&
              LCUpdaterTranslationKeyWriteFailed !=
                  LCUpdaterTranslationKeyWritePlaintextConsented &&
              LCUpdaterTranslationKeyWriteFailed !=
                  LCUpdaterTranslationKeyWriteNeedsPlaintextConsent,
              "key write failure result is distinct");
        // A saved-but-stale-item write is likewise its own
        // result, distinct from clean keychain/plaintext
        // success and from failure (the new key IS saved).
        CHECK(LCUpdaterTranslationKeyWriteStaleKeychainItem !=
                  LCUpdaterTranslationKeyWriteKeychain &&
              LCUpdaterTranslationKeyWriteStaleKeychainItem !=
                  LCUpdaterTranslationKeyWritePlaintextConsented &&
              LCUpdaterTranslationKeyWriteStaleKeychainItem !=
                  LCUpdaterTranslationKeyWriteNeedsPlaintextConsent &&
              LCUpdaterTranslationKeyWriteStaleKeychainItem !=
                  LCUpdaterTranslationKeyWriteFailed,
              "stale keychain item result is distinct");

        // --- Request body: reasoning vs ordinary models ---
        NSDictionary *reasoningBody =
            LCUpdaterTranslationRequestBody(
                @"openai", @"o3-mini", @"English", @"notes");
        // Reasoning tokens count against the completion
        // budget (like Gemini thinking): low effort +
        // doubled budget, no temperature.
        CHECK(reasoningBody[@"temperature"] == nil &&
              reasoningBody[@"max_tokens"] == nil &&
              [reasoningBody[@"reasoning_effort"]
                  isEqualToString:@"low"] &&
              [reasoningBody[@"max_completion_tokens"]
                  isEqual:@8192],
              "openai reasoning body omits temperature, uses "
              "max_completion_tokens 8192 + reasoning_effort low");
        NSDictionary *gpt5Body = LCUpdaterTranslationRequestBody(
            @"openai", @"gpt-5", @"English", @"notes");
        CHECK(gpt5Body[@"temperature"] == nil &&
              [gpt5Body[@"reasoning_effort"]
                  isEqualToString:@"low"] &&
              [gpt5Body[@"max_completion_tokens"]
                  isEqual:@8192],
              "gpt-5 body is reasoning-shaped");
        NSDictionary *ordinaryBody =
            LCUpdaterTranslationRequestBody(
                @"openai", @"gpt-4o-mini", @"English", @"notes");
        CHECK([ordinaryBody[@"temperature"] isEqual:@0] &&
              [ordinaryBody[@"max_tokens"] isEqual:@4096] &&
              ordinaryBody[@"max_completion_tokens"] == nil,
              "openai ordinary body unchanged");
        // Custom-gateway reasoning models get the reasoning
        // shape up front too (bare or gateway-prefixed id,
        // any provider): leaving them on max_tokens 4096
        // let reasoning tokens eat the budget into
        // split-retries. A same-named non-reasoning model
        // rejects the shape and the downgrade negotiates.
        NSDictionary *customBody = LCUpdaterTranslationRequestBody(
            @"custom", @"o3-mini", @"English", @"notes");
        CHECK(customBody[@"temperature"] == nil &&
              customBody[@"max_tokens"] == nil &&
              [customBody[@"reasoning_effort"]
                  isEqualToString:@"low"] &&
              [customBody[@"max_completion_tokens"]
                  isEqual:@8192],
              "custom o3-mini reasoning-shaped up front");
        NSDictionary *prefixedReasoningBody =
            LCUpdaterTranslationRequestBody(
                @"custom", @"openai/gpt-5", @"English", @"notes");
        CHECK(prefixedReasoningBody[@"temperature"] == nil &&
              [prefixedReasoningBody[@"max_completion_tokens"]
                  isEqual:@8192] &&
              [prefixedReasoningBody[@"model"]
                  isEqualToString:@"openai/gpt-5"],
              "openai/gpt-5 reasoning-shaped, id verbatim");
        NSDictionary *lookalikeBody =
            LCUpdaterTranslationRequestBody(
                @"custom", @"acme/myo3-mini", @"English",
                @"notes");
        CHECK([lookalikeBody[@"temperature"] isEqual:@0] &&
              [lookalikeBody[@"max_tokens"] isEqual:@4096],
              "reasoning lookalike segment stays ordinary");
        NSDictionary *gpt50Body = LCUpdaterTranslationRequestBody(
            @"custom", @"gpt-50", @"English", @"notes");
        CHECK([gpt50Body[@"max_tokens"] isEqual:@4096],
              "gpt-50 is not gpt-5 family");
        NSDictionary *deepseekBody =
            LCUpdaterTranslationRequestBody(
                @"deepseek", @"deepseek-chat", @"English",
                @"notes");
        CHECK([deepseekBody[@"temperature"] isEqual:@0] &&
              deepseekBody[@"max_tokens"] != nil,
              "deepseek body unchanged");
        // Gemini thinking counts against max_tokens: low
        // reasoning effort + doubled budget, any provider.
        NSDictionary *geminiBody =
            LCUpdaterTranslationRequestBody(
                @"custom", @"gemini-2.5-flash", @"English",
                @"notes");
        CHECK([geminiBody[@"temperature"] isEqual:@0] &&
              [geminiBody[@"reasoning_effort"]
                  isEqualToString:@"low"] &&
              [geminiBody[@"max_tokens"] isEqual:@8192] &&
              geminiBody[@"max_completion_tokens"] == nil,
              "gemini body: reasoning_effort low, "
              "max_tokens 8192");
        NSDictionary *geminiCaseBody =
            LCUpdaterTranslationRequestBody(
                @"custom", @" Gemini-2.5-Pro ", @"English",
                @"notes");
        CHECK([geminiCaseBody[@"reasoning_effort"]
                  isEqualToString:@"low"] &&
              [geminiCaseBody[@"max_tokens"] isEqual:@8192],
              "gemini prefix match trims and lowercases");
        // Google /models ids carry a models/ prefix (#38):
        // normalized to the bare name and Gemini budget.
        NSDictionary *prefixedBody =
            LCUpdaterTranslationRequestBody(
                @"custom", @"models/gemini-3.5-flash-lite",
                @"English", @"notes");
        CHECK([prefixedBody[@"model"]
                  isEqualToString:@"gemini-3.5-flash-lite"] &&
              [prefixedBody[@"reasoning_effort"]
                  isEqualToString:@"low"] &&
              [prefixedBody[@"max_tokens"] isEqual:@8192],
              "models/gemini body normalized + budget");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 404: model not found (NOT_FOUND)") ==
                  LCUpdaterTranslationFailureClassAccount,
              "model-not-found trips breaker");
        // Gateway-prefixed Gemini ids (OpenRouter
        // google/gemini-…, Vertex publishers/google/models/…)
        // get the Gemini budget too; the id itself is sent
        // verbatim — stripping the gateway prefix would send
        // a model the gateway does not know.
        NSDictionary *gatewayBody =
            LCUpdaterTranslationRequestBody(
                @"custom", @"google/gemini-2.5-flash",
                @"English", @"notes");
        CHECK([gatewayBody[@"model"]
                  isEqualToString:@"google/gemini-2.5-flash"] &&
              [gatewayBody[@"reasoning_effort"]
                  isEqualToString:@"low"] &&
              [gatewayBody[@"max_tokens"] isEqual:@8192],
              "google/gemini body verbatim id + budget");
        NSDictionary *vertexBody =
            LCUpdaterTranslationRequestBody(
                @"custom",
                @"publishers/google/models/gemini-2.5-flash",
                @"English", @"notes");
        CHECK([vertexBody[@"model"] isEqualToString:
                  @"publishers/google/models/gemini-2.5-flash"] &&
              [vertexBody[@"reasoning_effort"]
                  isEqualToString:@"low"] &&
              [vertexBody[@"max_tokens"] isEqual:@8192],
              "vertex gemini body verbatim id + budget");
        // Models/Gemini-… normalizes the gemini segment to
        // lowercase for case-sensitive gateways.
        NSDictionary *capitalPrefixedBody =
            LCUpdaterTranslationRequestBody(
                @"custom", @"Models/Gemini-2.5-Flash",
                @"English", @"notes");
        CHECK([capitalPrefixedBody[@"model"]
                  isEqualToString:@"gemini-2.5-Flash"] &&
              [capitalPrefixedBody[@"reasoning_effort"]
                  isEqualToString:@"low"],
              "Models/Gemini normalized segment lowercase");

        // --- Bounded unsupported-parameter downgrade ---
        // Ordinary custom body for the negotiation tests
        // (customBody above is reasoning-shaped now).
        customBody = LCUpdaterTranslationRequestBody(
            @"custom", @"some-model", @"English", @"notes");
        NSDictionary *downgradedTemp =
            LCUpdaterTranslationDowngradedBody(
                @"Unsupported parameter: 'temperature' is not "
                @"supported with this model.",
                customBody);
        CHECK(downgradedTemp &&
              downgradedTemp[@"temperature"] == nil &&
              downgradedTemp[@"max_tokens"] != nil,
              "downgrade drops unsupported temperature only");
        NSDictionary *downgradedTokens =
            LCUpdaterTranslationDowngradedBody(
                @"Unsupported parameter: 'max_tokens' is not "
                @"supported with this model. Use "
                @"'max_completion_tokens' instead.",
                downgradedTemp);
        CHECK(downgradedTokens &&
              downgradedTokens[@"max_tokens"] == nil &&
              downgradedTokens[@"max_completion_tokens"] != nil &&
              downgradedTokens[@"temperature"] == nil,
              "second downgrade swaps max_tokens to "
              "max_completion_tokens");
        NSDictionary *downgradedBack =
            LCUpdaterTranslationDowngradedBody(
                @"unsupported_parameter: max_completion_tokens",
                downgradedTokens);
        CHECK(downgradedBack &&
              downgradedBack[@"max_tokens"] != nil &&
              downgradedBack[@"max_completion_tokens"] == nil,
              "downgrade swaps back when gateway rejects "
              "max_completion_tokens");
        // Both names in one rejection ("X is not supported,
        // use Y instead") swaps in BOTH directions: the
        // carried parameter decides, not which names the
        // error happens to mention.
        NSDictionary *downgradedBackBoth =
            LCUpdaterTranslationDowngradedBody(
                @"Unsupported parameter: "
                @"'max_completion_tokens' is not supported "
                @"with this model. Use 'max_tokens' instead.",
                downgradedTokens);
        CHECK(downgradedBackBoth &&
              [downgradedBackBoth[@"max_tokens"]
                  isEqual:downgradedTokens[
                      @"max_completion_tokens"]] &&
              downgradedBackBoth[@"max_completion_tokens"] == nil,
              "downgrade swaps back when error names both "
              "token parameters");
        NSDictionary *downgradedForwardBoth =
            LCUpdaterTranslationDowngradedBody(
                @"Unsupported parameter: 'max_tokens' is not "
                @"supported with this model. Use "
                @"'max_completion_tokens' instead.",
                customBody);
        CHECK(downgradedForwardBoth &&
              downgradedForwardBoth[@"max_tokens"] == nil &&
              downgradedForwardBoth[@"max_completion_tokens"] != nil,
              "downgrade swaps forward when error names both "
              "token parameters");
        // Budget is 3: one per parameter a body can carry.
        // A gateway rejecting temperature, reasoning_effort
        // and max_tokens one at a time must negotiate all
        // three instead of tripping the breaker on the
        // third rejection.
        CHECK(LCUpdaterTranslationDowngradeBudget() == 3,
              "downgrade budget is 3");
        NSDictionary *step1 = LCUpdaterTranslationDowngradedBody(
            @"Unsupported parameter: 'temperature'", geminiBody);
        NSDictionary *step2 = LCUpdaterTranslationDowngradedBody(
            @"Unknown parameter: 'reasoning_effort'", step1);
        NSDictionary *step3 = LCUpdaterTranslationDowngradedBody(
            @"Unsupported parameter: 'max_tokens'. Use "
            @"'max_completion_tokens' instead.", step2);
        CHECK(step1 && step1[@"temperature"] == nil &&
              step1[@"reasoning_effort"] != nil &&
              step1[@"max_tokens"] != nil,
              "downgrade step 1 of 3 drops temperature only");
        CHECK(step2 && step2[@"temperature"] == nil &&
              step2[@"reasoning_effort"] == nil &&
              step2[@"max_tokens"] != nil,
              "downgrade step 2 of 3 drops reasoning_effort");
        CHECK(step3 && step3[@"temperature"] == nil &&
              step3[@"reasoning_effort"] == nil &&
              step3[@"max_tokens"] == nil &&
              [step3[@"max_completion_tokens"] isEqual:@8192],
              "downgrade step 3 of 3 swaps max_tokens");
        CHECK(LCUpdaterTranslationDowngradedBody(
                  @"HTTP 500: server error", customBody) == nil,
              "ordinary error does not downgrade");
        CHECK(LCUpdaterTranslationDowngradedBody(
                  @"Unsupported parameter: 'temperature'",
                  reasoningBody) == nil,
              "no downgrade when body lacks the parameter");
        CHECK(LCUpdaterTranslationDowngradedBody(nil, customBody) == nil,
              "nil error does not downgrade");
        NSDictionary *downgradedEffort =
            LCUpdaterTranslationDowngradedBody(
                @"Unknown parameter: 'reasoning_effort'.",
                geminiBody);
        CHECK(downgradedEffort &&
              downgradedEffort[@"reasoning_effort"] == nil &&
              [downgradedEffort[@"max_tokens"] isEqual:@8192] &&
              downgradedEffort[@"temperature"] != nil,
              "downgrade strips unsupported reasoning_effort "
              "only");
        // Google unknown-field wording downgrades the same way.
        NSDictionary *downgradedGoogle =
            LCUpdaterTranslationDowngradedBody(
                @"Unknown name \"reasoning_effort\": Cannot "
                @"find field.",
                geminiBody);
        CHECK(downgradedGoogle &&
              downgradedGoogle[@"reasoning_effort"] == nil &&
              [downgradedGoogle[@"max_tokens"] isEqual:@8192],
              "downgrade strips field on unknown-name error");
        CHECK(LCUpdaterTranslationDowngradedBody(
                  @"Cannot find field: temperature", customBody) &&
              LCUpdaterTranslationDowngradedBody(
                  @"Cannot find field: temperature",
                  customBody)[@"temperature"] == nil,
              "downgrade strips field on cannot-find-field");
        // "invalid" + a named body field downgrades too;
        // "invalid" without one (bad key/model) does not.
        NSDictionary *downgradedInvalid =
            LCUpdaterTranslationDowngradedBody(
                @"Invalid parameter: 'reasoning_effort' is not "
                @"allowed for this model.",
                geminiBody);
        CHECK(downgradedInvalid &&
              downgradedInvalid[@"reasoning_effort"] == nil &&
              [downgradedInvalid[@"max_tokens"] isEqual:@8192],
              "downgrade strips field on invalid-parameter");
        CHECK(LCUpdaterTranslationDowngradedBody(
                  @"'temperature' is invalid for this model",
                  customBody)[@"temperature"] == nil,
              "downgrade strips field on is-invalid");
        CHECK(LCUpdaterTranslationDowngradedBody(
                  @"Invalid API key provided", geminiBody) == nil,
              "invalid without a body field does not downgrade");
        CHECK(LCUpdaterTranslationDowngradedBody(
                  @"Unknown field: reasoning_effort",
                  geminiBody)[@"reasoning_effort"] == nil,
              "downgrade strips field on unknown-field");
        // Value too large: reduce the value under the same
        // name instead of swapping names at the same value
        // (the old ping-pong burned the whole budget).
        NSDictionary *reducedCap =
            LCUpdaterTranslationDowngradedBody(
                @"Invalid parameter: max_tokens 4096 is "
                @"greater than the maximum allowed 2048",
                customBody);
        CHECK(reducedCap &&
              [reducedCap[@"max_tokens"] isEqual:@2048] &&
              reducedCap[@"max_completion_tokens"] == nil,
              "downgrade parses explicit cap, keeps name");
        NSDictionary *reducedHalf =
            LCUpdaterTranslationDowngradedBody(
                @"max_tokens value is too large for this model",
                customBody);
        CHECK(reducedHalf &&
              [reducedHalf[@"max_tokens"] isEqual:@2048] &&
              reducedHalf[@"max_completion_tokens"] == nil,
              "downgrade halves value without explicit cap");
        NSDictionary *reducedCompletion =
            LCUpdaterTranslationDowngradedBody(
                @"max_completion_tokens exceeds the maximum "
                @"of 1024",
                reasoningBody);
        CHECK(reducedCompletion &&
              [reducedCompletion[@"max_completion_tokens"]
                  isEqual:@1024] &&
              reducedCompletion[@"max_tokens"] == nil,
              "downgrade reduces max_completion_tokens");
        NSDictionary *floorBody = @{
            @"model": @"m", @"max_tokens": @256,
            @"messages": @[]};
        CHECK(LCUpdaterTranslationDowngradedBody(
                  @"max_tokens is too large", floorBody) == nil,
              "downgrade floor: no reduction at 256");
        NSDictionary *nearFloorBody = @{
            @"model": @"m", @"max_tokens": @300,
            @"messages": @[]};
        CHECK([LCUpdaterTranslationDowngradedBody(
                   @"max_tokens is too large", nearFloorBody)
                   [@"max_tokens"] isEqual:@256],
              "downgrade floor: 300 halves to floor 256, not 150");
        // An unrelated earlier number must not shadow the
        // real explicit cap.
        CHECK([LCUpdaterTranslationDowngradedBody(
                   @"max_tokens is too large; maximum context "
                   @"512 tokens, maximum allowed 384",
                   customBody)[@"max_tokens"] isEqual:@384],
              "downgrade explicit cap skips context number");
        // Unsupported-name still swaps at the same value.
        NSDictionary *swapKeptValue =
            LCUpdaterTranslationDowngradedBody(
                @"Unsupported parameter: 'max_tokens'",
                customBody);
        CHECK([swapKeptValue[@"max_completion_tokens"]
                  isEqual:@4096],
              "unsupported name swaps, value kept");
        // Bare Google INVALID_ARGUMENT on 400 does not trip
        // (the downgrade above is the fix). A 404/405 is a
        // permanent endpoint config error and the downgrade
        // never runs on it, so bare NOT_FOUND trips too —
        // otherwise a wrong base path re-failed per row.
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 400: INVALID_ARGUMENT") ==
                  LCUpdaterTranslationFailureClassNone,
              "bare invalid_argument does not trip breaker");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 404: NOT_FOUND") ==
                  LCUpdaterTranslationFailureClassAccount,
              "bare 404 not_found trips breaker");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 405: Method Not Allowed") ==
                  LCUpdaterTranslationFailureClassAccount,
              "405 trips breaker");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 404: ") ==
                  LCUpdaterTranslationFailureClassAccount,
              "generic 404 trips breaker");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 404: model_not_found") ==
                  LCUpdaterTranslationFailureClassAccount,
              "model_not_found still trips breaker");
        // Real permanent-error wordings that used to slip
        // past the needles and re-fail per row.
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 404: The model `gpt-x` does not exist "
                  @"or you do not have access to it.") ==
                  LCUpdaterTranslationFailureClassAccount,
              "openai model does-not-exist trips breaker");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"The model `gpt-x` does not exist") ==
                  LCUpdaterTranslationFailureClassAccount,
              "model does-not-exist in 200 body trips breaker");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 404: models/gemini-x is not found for "
                  @"API version v1beta, or is not supported for "
                  @"generateContent") ==
                  LCUpdaterTranslationFailureClassAccount,
              "gemini not-found-for-api-version trips breaker");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 403: The caller does not have "
                  @"permission (status: PERMISSION_DENIED)") ==
                  LCUpdaterTranslationFailureClassAccount,
              "permission_denied trips breaker");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 400: Your credit balance is too low "
                  @"to access the Anthropic API.") ==
                  LCUpdaterTranslationFailureClassAccount,
              "balance-too-low trips breaker");
        // Does-not-exist on a 404 trips by status; the same
        // wording in a 200 body without model context
        // stays narrow (no status, no trip).
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 404: the requested resource does not "
                  @"exist") ==
                  LCUpdaterTranslationFailureClassAccount,
              "404 does-not-exist trips breaker");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"the requested resource does not exist") ==
                  LCUpdaterTranslationFailureClassNone,
              "200-body bare does-not-exist does not trip");
        // Parameter-shape rejections classify permanent:
        // the chunk downgrades first, so this only bites
        // once negotiation is exhausted/impossible.
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 400: unsupported_parameter: "
                  @"temperature") ==
                  LCUpdaterTranslationFailureClassAccount,
              "unsupported_parameter classifies permanent");
        // Downgrade-exhausted failures trip only on
        // parameter-shape evidence (422, or shape wording
        // on 400/200): a content-type 400 landing after a
        // downgrade must not silence every other row.
        CHECK(LCUpdaterTranslationFailureShouldTripBreaker(
                  @"HTTP 400: bad request shape", YES) &&
              !LCUpdaterTranslationFailureShouldTripBreaker(
                  @"HTTP 400: parameter rejected", NO) &&
              LCUpdaterTranslationFailureShouldTripBreaker(
                  @"HTTP 400: parameter rejected", YES) &&
              !LCUpdaterTranslationFailureShouldTripBreaker(
                  @"weird gateway rejection", YES) &&
              !LCUpdaterTranslationFailureShouldTripBreaker(
                  @"HTTP 400: weird gateway rejection", YES) &&
              LCUpdaterTranslationFailureShouldTripBreaker(
                  @"HTTP 422: weird gateway rejection", YES) &&
              !LCUpdaterTranslationFailureShouldTripBreaker(
                  @"HTTP 400: content_filter triggered", YES) &&
              !LCUpdaterTranslationFailureShouldTripBreaker(
                  @"HTTP 422: input too long for context "
                  @"length", YES) &&
              !LCUpdaterTranslationFailureShouldTripBreaker(
                  @"HTTP 500: server error", YES) &&
              !LCUpdaterTranslationFailureShouldTripBreaker(
                  @"Translation truncated (output limit "
                  @"reached)", YES),
              "downgrade-exhausted trips breaker on shape only");
        // Shape failures classify permanent, so the stored
        // breaker message carries the account auto-retry
        // delay instead of none.
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 400: max_tokens is too large") ==
                  LCUpdaterTranslationFailureClassAccount &&
              LCUpdaterTranslationFailureAllowsAutoRetry(
                  @"HTTP 400: max_tokens is too large"),
              "token-too-large classifies account with wakeup");
        CHECK(LCUpdaterTranslationFailureShouldTripBreaker(
                  @"HTTP 400: max_tokens is too large", NO),
              "token-too-large at floor trips breaker");
        // Shape + content combinations: content wins. A
        // context-length verdict phrased with shape
        // vocabulary must not classify permanent, trip the
        // breaker, or burn a downgrade halving max_tokens;
        // a true account needle in the same text still does.
        for (NSString *contentShape in @[
                 @"HTTP 400: invalid argument: input too long for context length",
                 @"HTTP 400: max_tokens exceeds maximum context length",
                 @"HTTP 400: unsupported parameter: prompt too long",
             ]) {
            CHECK(LCUpdaterTranslationFailureClassify(
                      contentShape) ==
                      LCUpdaterTranslationFailureClassNone &&
                  !LCUpdaterTranslationFailureShouldTripBreaker(
                      contentShape, NO) &&
                  !LCUpdaterTranslationFailureShouldTripBreaker(
                      contentShape, YES),
                  "shape+content classifies none, never trips");
        }
        CHECK(LCUpdaterTranslationDowngradedBody(
                  @"max_tokens exceeds maximum context length",
                  customBody) == nil,
              "context-length error does not downgrade "
              "max_tokens");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 400: insufficient_quota: context "
                  @"length exceeded") ==
                  LCUpdaterTranslationFailureClassAccount,
              "account needle outranks content wording");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 400: model not found for context "
                  @"length") ==
                  LCUpdaterTranslationFailureClassAccount,
              "model-not-found outranks content wording");

        // --- Parse: happy paths ---
        NSString *error = nil;
        NSData *ok = LCJSON(
            @"{\"choices\":[{\"finish_reason\":\"stop\","
            @"\"message\":{\"content\":\" 你好 \"}}]}");
        CHECK([LCUpdaterTranslationParseResponse(ok, &error)
                  isEqualToString:@"你好"], "parse content");
        NSData *parts = LCJSON(
            @"{\"choices\":[{\"message\":{\"content\":["
            @"{\"type\":\"text\",\"text\":\"你\"},"
            @"{\"type\":\"output_text\",\"text\":\"好\"},"
            @"{\"type\":\"image\",\"text\":\"ignored\"}]}}]}");
        CHECK([LCUpdaterTranslationParseResponse(parts, &error)
                  isEqualToString:@"你好"], "parse content parts joined");

        // --- Parse: API errors ---
        NSData *apiError = LCJSON(@"{\"error\":{\"message\":\"bad key\"}}");
        CHECK(LCUpdaterTranslationParseResponse(apiError, &error) == nil &&
              [error isEqualToString:@"bad key"], "parse api error dict");
        NSData *apiErrorString = LCJSON(@"{\"error\":\"bad key\"}");
        CHECK(LCUpdaterTranslationParseResponse(apiErrorString, &error) == nil &&
              [error isEqualToString:@"bad key"], "parse api error string");
        // Google top-level error array unwraps with metadata.
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"[{\"error\":{\"code\":400,\"message\":"
                  @"\"Unknown name \\\"reasoning_effort\\\": "
                  @"Cannot find field.\","
                  @"\"status\":\"INVALID_ARGUMENT\"}}]"),
                  &error) == nil &&
              [error containsString:@"Unknown name"] &&
              [error containsString:@"status: INVALID_ARGUMENT"],
              "parse google top-level error array");
        CHECK(LCUpdaterTranslationParseModels(LCJSON(
                  @"[{\"error\":{\"message\":\"bad key\","
                  @"\"status\":\"API_KEY_INVALID\"}}]"),
                  &error) == nil &&
              [error containsString:@"bad key"] &&
              LCUpdaterTranslationFailureClassify(error) ==
                  LCUpdaterTranslationFailureClassAccount,
              "parse models google top-level error array");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"[{\"choices\":[]}]"), &error) == nil &&
              error.length,
              "non-error top-level array rejected");
        // Provider code/status/type ride along in the detail:
        // a generic message with a machine-readable code must
        // still classify for the breaker.
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"error\":{\"message\":\"request failed\","
                  @"\"code\":\"insufficient_quota\","
                  @"\"type\":\"insufficient_quota\"}}"),
                  &error) == nil &&
              [error containsString:@"code: insufficient_quota"] &&
              LCUpdaterTranslationFailureClassify(error) ==
                  LCUpdaterTranslationFailureClassAccount,
              "provider code in detail classifies account");
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"error\":{\"code\":400,"
                  @"\"message\":\"bad request\","
                  @"\"status\":\"API_KEY_INVALID\"}}"),
                  &error) == nil &&
              [error containsString:@"code: 400"] &&
              [error containsString:@"status: API_KEY_INVALID"] &&
              LCUpdaterTranslationFailureClassify(error) ==
                  LCUpdaterTranslationFailureClassAccount,
              "gemini numeric code + status in detail");
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"error\":{\"message\":\"slow down\","
                  @"\"code\":\"rate_limit_exceeded\"}}"),
                  &error) == nil &&
              LCUpdaterTranslationFailureClassify(error) ==
                  LCUpdaterTranslationFailureClassRateLimit,
              "provider rate code in detail classifies "
              "rate-limit");
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"error\":{\"message\":\"quota gone\","
                  @"\"status\":\"RESOURCE_EXHAUSTED\"}}"),
                  &error) == nil &&
              LCUpdaterTranslationFailureClassify(error) ==
                  LCUpdaterTranslationFailureClassRateLimit,
              "resource_exhausted status classifies "
              "rate-limit");
        // No message: the metadata alone is the detail, not a
        // generic API error.
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"error\":{\"code\":\"invalid_api_key\"}}"),
                  &error) == nil &&
              [error containsString:@"code: invalid_api_key"] &&
              LCUpdaterTranslationFailureClassify(error) ==
                  LCUpdaterTranslationFailureClassAccount,
              "code-only error detail classifies account");
        // Long message: detail stays within 512 and the code
        // survives truncation.
        NSString *longMessage = [@"" stringByPaddingToLength:2000
            withString:@"x" startingAtIndex:0];
        NSData *longError = [NSJSONSerialization
            dataWithJSONObject:@{@"error": @{
                @"message": longMessage,
                @"code": @"insufficient_quota"}}
                       options:0 error:nil];
        CHECK(LCUpdaterTranslationParseResponse(longError,
                  &error) == nil &&
              error.length <= 512 &&
              [error containsString:@"code: insufficient_quota"],
              "long provider detail bounded, code preserved");
        // Breaker success-clear gate: a chunk that started
        // before the trip must not clear the newer verdict.
        NSDate *trip = [NSDate dateWithTimeIntervalSince1970:1000];
        CHECK(LCUpdaterTranslationBreakerSuccessClears(nil, trip),
              "breaker clear: no trip clears");
        CHECK(LCUpdaterTranslationBreakerSuccessClears(
                  trip,
                  [NSDate dateWithTimeIntervalSince1970:1000]),
              "breaker clear: trip at chunk start clears");
        CHECK(LCUpdaterTranslationBreakerSuccessClears(
                  trip,
                  [NSDate dateWithTimeIntervalSince1970:1001]),
              "breaker clear: trip before chunk start clears");
        CHECK(!LCUpdaterTranslationBreakerSuccessClears(
                  trip,
                  [NSDate dateWithTimeIntervalSince1970:999]),
              "breaker clear: trip after chunk start kept");
        CHECK(!LCUpdaterTranslationBreakerSuccessClears(trip, nil),
              "breaker clear: unknown chunk start kept");
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(@"<html>"), &error) == nil,
              "parse garbage");

        // --- Parse: malformed shapes must not crash ---
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":{\"message\":{\"content\":\"x\"}}}"),
                  &error) == nil && error.length,
              "parse choices dict rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":\"x\"}"), &error) == nil && error.length,
              "parse choices string rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[]}"), &error) == nil && error.length,
              "parse choices empty rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[\"x\"]}"), &error) == nil && error.length,
              "parse choice string rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[{\"message\":\"x\"}]}"),
                  &error) == nil && error.length,
              "parse message string rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[{\"message\":{\"content\":42}}]}"),
                  &error) == nil && error.length,
              "parse content number rejected");
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(@"{\"choices\":[{\"message\":{\"content\":[42,\"x\"]}}]}"),
                  &error) == nil && error.length,
              "parse content parts without text rejected");
        CHECK(LCUpdaterTranslationParseResponse(nil, &error) == nil &&
              error.length, "parse nil rejected");

        // --- Parse: truncated output is an error, never content ---
        NSData *truncated = LCJSON(
            @"{\"choices\":[{\"finish_reason\":\"length\","
            @"\"message\":{\"content\":\"partial…\"}}]}");
        CHECK(LCUpdaterTranslationParseResponse(truncated, &error) == nil &&
              [error containsString:@"truncated"],
              "parse finish_reason=length is truncated error");

        // --- Parse: Gemini/OpenAI-compatible shapes (#38) ---
        CHECK([LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"finish_reason\":\"stop\","
                  @"\"delta\":{\"content\":\"你好\"}}]}"), &error)
                  isEqualToString:@"你好"],
              "parse delta-shaped choice");
        CHECK([LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":"
                  @"{\"type\":\"text\",\"text\":\"你好\"},"
                  @"\"extra_content\":{\"google\":"
                  @"{\"thought_signature\":\"abc\"}}}}]}"), &error)
                  isEqualToString:@"你好"],
              "parse single content-part object, extra_content ignored");
        // Single content-part object: same type rule as array
        // parts. output_text and a missing type are text; any
        // other type (refusal/reasoning/image, non-string) is
        // never the translation, even with a text field.
        CHECK([LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":"
                  @"{\"type\":\"output_text\",\"text\":\"你好\"}}}]}"),
                  &error) isEqualToString:@"你好"],
              "parse single output_text part");
        CHECK([LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":"
                  @"{\"text\":\"你好\"}}}]}"),
                  &error) isEqualToString:@"你好"],
              "parse single untyped part");
        for (NSString *type in @[@"refusal", @"reasoning",
                                 @"image", @"tool_use"]) {
            NSString *json = [NSString stringWithFormat:
                @"{\"choices\":[{\"message\":{\"content\":"
                @"{\"type\":\"%@\",\"text\":\"partial\"}}}]}", type];
            error = nil;
            CHECK(LCUpdaterTranslationParseResponse(LCJSON(json),
                      &error) == nil && error.length,
                  "parse single non-text part rejected");
        }
        error = nil;
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":"
                  @"{\"type\":42,\"text\":\"partial\"}}}]}"),
                  &error) == nil && error.length,
              "parse single part numeric type rejected");
        // Array parts with a non-string type are skipped, not
        // joined (only absent/text/output_text count).
        CHECK([LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":["
                  @"{\"type\":42,\"text\":\"ignored\"},"
                  @"{\"type\":null,\"text\":\"ignored\"},"
                  @"{\"type\":\"text\",\"text\":\"你好\"}]}}]}"),
                  &error) isEqualToString:@"你好"],
              "parse array parts non-string type skipped");
        // Empty message falls back to a populated delta (some
        // gateways send both): empty string, null, missing
        // content, empty array, and an empty text part.
        for (NSString *message in @[
                 @"{\"content\":\"\"}", @"{\"content\":\"  \"}",
                 @"{\"content\":null}", @"{}",
                 @"{\"content\":[]}",
                 @"{\"content\":{\"type\":\"text\",\"text\":\"\"}}"]) {
            NSString *json = [NSString stringWithFormat:
                @"{\"choices\":[{\"message\":%@,"
                @"\"delta\":{\"content\":\"你好\"}}]}", message];
            CHECK([LCUpdaterTranslationParseResponse(LCJSON(json),
                      &error) isEqualToString:@"你好"],
                  "parse empty message falls back to delta");
        }
        // Malformed message content is not masked by a delta.
        error = nil;
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":42},"
                  @"\"delta\":{\"content\":\"你好\"}}]}"),
                  &error) == nil && error.length,
              "parse malformed message not masked by delta");
        error = nil;
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":"
                  @"{\"type\":\"refusal\",\"text\":\"no\"}},"
                  @"\"delta\":{\"content\":\"你好\"}}]}"),
                  &error) == nil && error.length,
              "parse refusal message not masked by delta");
        // Empty message + empty/absent delta is an error, and a
        // malformed delta with an empty message is rejected.
        error = nil;
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":\"\"},"
                  @"\"delta\":{\"content\":\"\"}}]}"),
                  &error) == nil && error.length,
              "parse empty message and delta rejected");
        error = nil;
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":\"\"}}]}"),
                  &error) == nil && error.length,
              "parse empty message without delta rejected");
        error = nil;
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"message\":{\"content\":\"\"},"
                  @"\"delta\":\"x\"}]}"),
                  &error) == nil && error.length,
              "parse empty message malformed delta rejected");
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"finish_reason\":\"max_tokens\","
                  @"\"message\":{\"content\":\"partial\"}}]}"),
                  &error) == nil && [error containsString:@"truncated"],
              "parse finish_reason=max_tokens is truncated error");
        CHECK(LCUpdaterTranslationParseResponse(
                  [NSMutableData dataWithLength:4 * 1024 * 1024 + 1],
                  &error) == nil && error.length,
              "parse oversized body rejected");

        // --- Parse: finish_reason allowlist ---
        // Known-normal finishes (any case) return content.
        for (NSString *reason in @[@"STOP", @"end_turn",
                                   @"stop_sequence", @"eos"]) {
            NSString *json = [NSString stringWithFormat:
                @"{\"choices\":[{\"finish_reason\":\"%@\","
                @"\"message\":{\"content\":\"你好\"}}]}", reason];
            CHECK([LCUpdaterTranslationParseResponse(LCJSON(json),
                      &error) isEqualToString:@"你好"],
                  "parse normal finish_reason accepted");
        }
        // Absent / null / empty: gateway reported none.
        CHECK([LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"finish_reason\":null,"
                  @"\"message\":{\"content\":\"你好\"}}]}"),
                  &error) isEqualToString:@"你好"],
              "parse null finish_reason accepted");
        CHECK([LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"finish_reason\":\"\","
                  @"\"message\":{\"content\":\"你好\"}}]}"),
                  &error) isEqualToString:@"你好"],
              "parse empty finish_reason accepted");
        // Non-normal / unknown finishes never return partial
        // content (so it can never be cached as complete), and
        // are not the truncated split-retry signal.
        for (NSString *reason in @[@"content_filter", @"SAFETY",
                                   @"refusal", @"tool_calls",
                                   @"some_future_reason"]) {
            NSString *json = [NSString stringWithFormat:
                @"{\"choices\":[{\"finish_reason\":\"%@\","
                @"\"message\":{\"content\":\"partial\"}}]}",
                reason];
            error = nil;
            CHECK(LCUpdaterTranslationParseResponse(LCJSON(json),
                      &error) == nil && error.length &&
                  ![error containsString:@"truncated"],
                  "parse non-normal finish_reason rejected");
        }
        error = nil;
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"finish_reason\":42,"
                  @"\"message\":{\"content\":\"partial\"}}]}"),
                  &error) == nil && error.length,
              "parse numeric finish_reason rejected");
        error = nil;
        CHECK(LCUpdaterTranslationParseResponse(LCJSON(
                  @"{\"choices\":[{\"finish_reason\":\"MAX_TOKENS\","
                  @"\"message\":{\"content\":\"partial\"}}]}"),
                  &error) == nil &&
              [error containsString:@"truncated"],
              "parse finish_reason=MAX_TOKENS is truncated error");

        // --- Split budget: global per top-level text ---
        NSMutableArray<NSNumber *> *budget =
            LCUpdaterTranslationSplitBudget(8);
        CHECK(LCUpdaterTranslationConsumeSplitBudget(budget, 2) &&
              LCUpdaterTranslationConsumeSplitBudget(budget, 2) &&
              LCUpdaterTranslationConsumeSplitBudget(budget, 2) &&
              LCUpdaterTranslationConsumeSplitBudget(budget, 2),
              "split budget spends 8 extra requests");
        CHECK(!LCUpdaterTranslationConsumeSplitBudget(budget, 1),
              "split budget exhausted at cap");
        NSMutableArray<NSNumber *> *tight =
            LCUpdaterTranslationSplitBudget(3);
        CHECK(!LCUpdaterTranslationConsumeSplitBudget(tight, 4) &&
              LCUpdaterTranslationConsumeSplitBudget(tight, 3) &&
              !LCUpdaterTranslationConsumeSplitBudget(tight, 1),
              "split budget all-or-nothing, failed spend keeps balance");

        // --- Output bounds: per-response + aggregate ---
        CHECK(LCUpdaterTranslationOutputWithinLimit(0, 262144, 262144) &&
              LCUpdaterTranslationOutputWithinLimit(262142, 2, 262144) &&
              !LCUpdaterTranslationOutputWithinLimit(262143, 2, 262144) &&
              !LCUpdaterTranslationOutputWithinLimit(262145, 0, 262144) &&
              !LCUpdaterTranslationOutputWithinLimit(
                  NSUIntegerMax, 1, NSUIntegerMax),
              "output limit boundary, overflow-safe");
        for (NSUInteger length = 32768; length <= 32769; length++) {
            NSString *content = [@"" stringByPaddingToLength:length
                                                  withString:@"a"
                                             startingAtIndex:0];
            NSString *json = [NSString stringWithFormat:
                @"{\"choices\":[{\"message\":{\"content\":\"%@\"}}]}",
                content];
            error = nil;
            NSString *parsed = LCUpdaterTranslationParseResponse(
                LCJSON(json), &error);
            CHECK(length == 32768
                      ? parsed.length == 32768
                      : (parsed == nil && error.length),
                  length == 32768
                      ? "parse output at 32768 cap accepted"
                      : "parse output over 32768 cap rejected");
        }

        // --- Parse: model list ---
        NSArray<NSString *> *models = LCUpdaterTranslationParseModels(
            LCJSON(@"{\"data\":[{\"id\":\"b-model\"},{\"id\":\"a-model\"},"
                   @"{\"id\":\"a-model\"},{\"name\":\"no-id\"},\"junk\","
                   @"{\"id\":42}]}"),
            &error);
        CHECK(models.count == 2 &&
              [models[0] isEqualToString:@"a-model"] &&
              [models[1] isEqualToString:@"b-model"],
              "parse models sorted, deduped, malformed skipped");
        NSArray<NSString *> *prefixedModels =
            LCUpdaterTranslationParseModels(
                LCJSON(@"{\"data\":[{\"id\":\"models/gemini-3.5-flash-lite\"}]}"),
                &error);
        CHECK(prefixedModels.count == 1 &&
              [prefixedModels[0]
                  isEqualToString:@"gemini-3.5-flash-lite"],
              "parse models strips models/ gemini prefix");
        CHECK(LCUpdaterTranslationParseModels(
                  LCJSON(@"{\"data\":{\"id\":\"x\"}}"), &error) == nil &&
              error.length, "parse models data dict rejected");
        CHECK(LCUpdaterTranslationParseModels(
                  LCJSON(@"{\"data\":\"x\"}"), &error) == nil && error.length,
              "parse models data string rejected");
        CHECK(LCUpdaterTranslationParseModels(
                  LCJSON(@"{\"data\":[]}"), &error) == nil && error.length,
              "parse models empty rejected");
        CHECK(LCUpdaterTranslationParseModels(
                  LCJSON(@"{\"error\":{\"message\":\"bad key\"}}"),
                  &error) == nil && [error isEqualToString:@"bad key"],
              "parse models api error");
        CHECK(LCUpdaterTranslationParseModels(
                  [NSMutableData dataWithLength:512 * 1024 + 1],
                  &error) == nil && error.length,
              "parse models oversized body rejected");
        // Exactly at the cap still parses (trailing whitespace
        // padding is valid JSON).
        NSMutableData *atCap = [NSMutableData dataWithData:
            LCJSON(@"{\"data\":[{\"id\":\"a-model\"}]}")];
        NSUInteger jsonLength = atCap.length;
        [atCap setLength:512 * 1024];
        // Zero padding is not whitespace; fill with spaces.
        memset((char *)atCap.mutableBytes + jsonLength, ' ',
               atCap.length - jsonLength);
        NSArray<NSString *> *atCapModels =
            LCUpdaterTranslationParseModels(atCap, &error);
        CHECK(atCapModels.count == 1 &&
              [atCapModels[0] isEqualToString:@"a-model"],
              "parse models body at 512KiB cap accepted");
        // Provider error detail is truncated to 512 chars
        // (ellipsis included) in both error shapes, before
        // classification/storage/display copy it.
        NSString *longDetail = [@"" stringByPaddingToLength:5000
            withString:@"x" startingAtIndex:0];
        NSString *longErrorJSON = [NSString stringWithFormat:
            @"{\"error\":{\"message\":\"%@\"}}", longDetail];
        CHECK(LCUpdaterTranslationParseResponse(
                  LCJSON(longErrorJSON), &error) == nil &&
              error.length == 512 &&
              [error hasPrefix:@"xxxx"],
              "parse api error dict detail truncated to 512");
        NSString *longErrorStringJSON = [NSString stringWithFormat:
            @"{\"error\":\"%@\"}", longDetail];
        CHECK(LCUpdaterTranslationParseModels(
                  LCJSON(longErrorStringJSON), &error) == nil &&
              error.length == 512,
              "parse models api error string truncated to 512");
        // Model retention caps: 1,500 unique ids keep 1,000;
        // an id over 256 chars is skipped, a 256-char id kept.
        NSMutableString *manyJSON =
            [NSMutableString stringWithString:@"{\"data\":["];
        for (NSUInteger i = 0; i < 1500; i++) {
            [manyJSON appendFormat:@"%s{\"id\":\"m-%04lu\"}",
                i ? "," : "", (unsigned long)i];
        }
        [manyJSON appendString:@"]} "];
        NSArray<NSString *> *manyModels =
            LCUpdaterTranslationParseModels(LCJSON(manyJSON), &error);
        CHECK(manyModels.count == 1000,
              "parse models capped at 1000 ids");
        NSString *id256 = [@"" stringByPaddingToLength:256
            withString:@"a" startingAtIndex:0];
        NSString *id257 = [@"" stringByPaddingToLength:257
            withString:@"b" startingAtIndex:0];
        NSString *idCapJSON = [NSString stringWithFormat:
            @"{\"data\":[{\"id\":\"%@\"},{\"id\":\"%@\"},"
            @"{\"id\":\"ok-model\"}]}", id256, id257];
        NSArray<NSString *> *idCapModels =
            LCUpdaterTranslationParseModels(LCJSON(idCapJSON), &error);
        CHECK(idCapModels.count == 2 &&
              [idCapModels containsObject:id256] &&
              ![idCapModels containsObject:id257],
              "parse models id length capped at 256");

        // --- Provider presets ---
        CHECK([LCUpdaterTranslationProviderBaseURL(@"deepseek")
                  isEqualToString:@"https://api.deepseek.com"], "deepseek base");
        CHECK([LCUpdaterTranslationProviderBaseURL(@"qwen")
                  containsString:@"dashscope.aliyuncs.com"], "qwen base");
        CHECK([LCUpdaterTranslationProviderBaseURL(@"openai")
                  isEqualToString:@"https://api.openai.com/v1"], "openai base");
        CHECK(LCUpdaterTranslationProviderBaseURL(@"custom") == nil,
              "custom has no preset base");
        CHECK(LCUpdaterTranslationProviderBaseURL(@"bogus") == nil,
              "unknown provider has no preset base");
        CHECK(LCUpdaterTranslationProviderBaseURL(nil) == nil,
              "nil provider has no preset base");

        // --- Origin binding normalization ---
        CHECK([LCUpdaterTranslationOriginForBaseURL(
                  @"https://Translate.Example/v1/")
                  isEqualToString:@"https://translate.example:443/v1"],
              "origin lowercases, fills default port, strips slash");
        CHECK([LCUpdaterTranslationOriginForBaseURL(
                  @"https://translate.example:443/v1")
                  isEqualToString:@"https://translate.example:443/v1"],
              "explicit default port equals implicit");
        CHECK(LCUpdaterTranslationOriginForBaseURL(
                   @"http://translate.example/v1") == nil,
              "http non-loopback origin rejected");
        CHECK(![LCUpdaterTranslationOriginForBaseURL(
                   @"https://translate.example:8443/v1")
                   isEqualToString:@"https://translate.example:443/v1"],
              "different port is a different origin");
        CHECK(![LCUpdaterTranslationOriginForBaseURL(
                   @"https://translate.example/other")
                   isEqualToString:@"https://translate.example:443/v1"],
              "different path is a different origin");
        CHECK(LCUpdaterTranslationOriginForBaseURL(@"ftp://x.example") == nil,
              "origin rejects non-http");
        CHECK(LCUpdaterTranslationOriginForBaseURL(nil) == nil,
              "origin rejects nil");

        // --- Authoritative key store selection ---
        CHECK([LCUpdaterTranslationAuthoritativeKeyStore(@"fallback", NO)
                  isEqualToString:@"fallback"],
              "fallback marker wins even without fallback copy");
        CHECK([LCUpdaterTranslationAuthoritativeKeyStore(@"keychain", YES)
                  isEqualToString:@"keychain"],
              "keychain marker wins over stale fallback copy");
        CHECK([LCUpdaterTranslationAuthoritativeKeyStore(nil, YES)
                  isEqualToString:@"fallback"],
              "no marker + fallback copy: fallback is newer");
        CHECK([LCUpdaterTranslationAuthoritativeKeyStore(nil, NO)
                  isEqualToString:@"keychain"],
              "no marker, no fallback: keychain");
        CHECK([LCUpdaterTranslationAuthoritativeKeyStore(@"bogus", YES)
                  isEqualToString:@"fallback"],
              "unknown marker treated as no marker");

        // --- B2-M1 retryable Keychain read classification ---
        // errSecSuccess=0, errSecItemNotFound=-25300 are
        // definitive; locked/entitlement/etc. are transient
        // and their nil must never be memoized.
        CHECK(!LCUpdaterTranslationKeychainReadIsRetryable(0) &&
              !LCUpdaterTranslationKeychainReadIsRetryable(-25300) &&
              LCUpdaterTranslationKeychainReadIsRetryable(-25308) &&
              LCUpdaterTranslationKeychainReadIsRetryable(-34018) &&
              LCUpdaterTranslationKeychainReadIsRetryable(-50),
              "transient keychain statuses are retryable, definitive are not");

        // --- B2-m4 provider error scrub of own keys ---
        CHECK([LCUpdaterTranslationScrubbedProviderErrorText(
                  @"bad key FAKEKEY-1234+abc rejected",
                  @[@"FAKEKEY-1234+abc"])
                  isEqualToString:@"bad key *** rejected"] &&
              [LCUpdaterTranslationScrubbedProviderErrorText(
                  @"see https://h.example/?k=FAKEKEY-1234%2Babc",
                  @[@"FAKEKEY-1234+abc"])
                  isEqualToString:@"see https://h.example/?k=***"] &&
              [LCUpdaterTranslationScrubbedProviderErrorText(
                  @"nothing to hide", @[@"FAKEKEY-1234+abc"])
                  isEqualToString:@"nothing to hide"] &&
              [LCUpdaterTranslationScrubbedProviderErrorText(
                  @"short abc stays", @[@"abc"])
                  isEqualToString:@"short abc stays"],
              "provider error text scrubs own key exact+encoded");
        // Encoded echoes: lowercase/partial percent, base64
        // (standalone and embedded at an offset), hex, and
        // partial \u escapes all scrub.
        NSString *fakeKey = @"FAKEKEY-1234+abc";
        for (NSString *echo in @[
                 @"k=FAKEKEY-1234%2babc",
                 @"k=FAKEKEY%2D1234%2Babc",
                 @"k=RkFLRUtFWS0xMjM0K2FiYw==",
                 @"k=eHhGQUtFS0VZLTEyMzQrYWJjeXk=",
                 @"k=46414b454b45592d313233342b616263",
                 @"k=FAKEKEY-1234+\\u0061bc",
                 @"k=\\u0046\\u0041\\u004b\\u0045\\u004b\\u0045\\u0059\\u002d\\u0031\\u0032\\u0033\\u0034\\u002b\\u0061\\u0062\\u0063"]) {
            NSString *scrubbed =
                LCUpdaterTranslationScrubbedProviderErrorText(
                    [@"bad " stringByAppendingString:echo],
                    @[fakeKey]);
            CHECK([scrubbed isEqualToString:@"bad k=***"] ||
                  [scrubbed isEqualToString:@"bad ***"],
                  "provider error encoded echo scrubbed");
        }
        CHECK([LCUpdaterTranslationScrubbedProviderErrorText(
                  @"model gpt-4o-mini is fine", @[fakeKey])
                  isEqualToString:@"model gpt-4o-mini is fine"],
              "provider error prose preserved");
        // Prefix-related secrets, short one first: global
        // length-descending replacement must not leave the
        // long secret's tail behind.
        CHECK([LCUpdaterTranslationScrubbedProviderErrorText(
                  @"key abcd1234wxyz9876 rejected",
                  @[@"abcd1234", @"abcd1234wxyz9876"])
                  isEqualToString:@"key *** rejected"],
              "prefix-related secrets scrub whole, short first");

        // --- Defaults-based behaviour (snapshot + restore) ---
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        NSArray<NSString *> *touchedKeys = @[
            @"LCAppUpdaterTranslationProvider",
            @"LCAppUpdaterTranslationBaseURL",
            @"LCAppUpdaterTranslationModel",
            @"LCAppUpdaterTranslationModel.openai",
            @"LCAppUpdaterTranslationModel.deepseek",
            @"LCAppUpdaterTranslationModel.qwen",
            @"LCAppUpdaterTranslationModel.custom",
            @"LCAppUpdaterTranslationAPIKey.custom",
            @"LCAppUpdaterTranslationKeyHost.custom",
            @"LCAppUpdaterTranslationAPIKey.deepseek",
            @"LCAppUpdaterTranslationKeyHost.deepseek",
            @"LCAppUpdaterTranslationKeyStore.custom",
            @"LCAppUpdaterTranslationKeyStore.deepseek",
            @"LCAppUpdaterTranslationAPIKey",
            @"LCAppUpdaterTranslationEnabled",
            @"LCAppUpdaterTranslationAPIKey.openai",
            @"LCAppUpdaterTranslationKeyHost.openai",
            @"LCAppUpdaterTranslationKeyStore.openai",
            @"LCAppUpdaterTranslationAPIKey.qwen",
            @"LCAppUpdaterTranslationKeyHost.qwen",
            @"LCAppUpdaterTranslationKeyStore.qwen",
        ];
        NSMutableDictionary<NSString *, id> *snapshot =
            [NSMutableDictionary dictionary];
        for (NSString *key in touchedKeys) {
            snapshot[key] = [defaults objectForKey:key] ?: [NSNull null];
            [defaults removeObjectForKey:key];
        }

        // Preset ignores a stored base (e.g. backup-restored):
        // the preset key can never be redirected by stored base.
        LCUpdaterTranslationSetProvider(@"deepseek");
        [defaults setObject:@"https://evil.example/v1"
                     forKey:@"LCAppUpdaterTranslationBaseURL"];
        CHECK([LCUpdaterTranslationBaseURL()
                  isEqualToString:@"https://api.deepseek.com"],
              "preset base ignores stored base");
        // Clearing the base while on a preset stays on the preset
        // and preserves the stored custom base.
        CHECK(LCUpdaterTranslationSetBaseURL(@""),
              "empty base while preset accepted");
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"deepseek"] &&
              [LCUpdaterTranslationBaseURL()
                  isEqualToString:@"https://api.deepseek.com"],
              "empty base while preset is no-op");
        // Re-entering the preset base is also a no-op.
        LCUpdaterTranslationSetBaseURL(@"https://api.deepseek.com/");
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"deepseek"],
              "preset-equal base while preset is no-op");
        // Switching to custom exposes the stored custom base, not
        // the previous preset's host.
        LCUpdaterTranslationSetProvider(@"custom");
        CHECK([LCUpdaterTranslationBaseURL()
                  isEqualToString:@"https://evil.example/v1"],
              "custom uses stored custom base, not previous preset");

        // Custom with no base: nil endpoint, never OpenAI fallback.
        CHECK(LCUpdaterTranslationSetBaseURL(nil),
              "clearing custom base accepted");
        CHECK(LCUpdaterTranslationBaseURL() == nil,
              "custom empty base is nil (no OpenAI fallback)");
        // Invalid custom bases are not stored and report
        // failure, so the UI can alert and abort the flow.
        CHECK(!LCUpdaterTranslationSetBaseURL(
                  @"https://user@x.example/v1"),
              "custom userinfo base reports failure");
        CHECK(LCUpdaterTranslationBaseURL() == nil,
              "custom userinfo base rejected, not stored");
        CHECK(!LCUpdaterTranslationSetBaseURL(
                  @"https://x.example/v1?key=1"),
              "custom query base reports failure");
        CHECK(LCUpdaterTranslationBaseURL() == nil,
              "custom query base rejected, not stored");
        CHECK(!LCUpdaterTranslationSetBaseURL(
                  @"http://x.example/v1"),
              "custom http non-loopback base reports failure");

        // Non-preset URL entered while on a preset switches to
        // custom and stores it as the custom base.
        LCUpdaterTranslationSetProvider(@"qwen");
        LCUpdaterTranslationSetBaseURL(@"https://translate.example/v1");
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"custom"] &&
              [LCUpdaterTranslationBaseURL()
                  isEqualToString:@"https://translate.example/v1"],
              "non-preset base while preset switches to custom");

        // Unknown provider values validate to custom.
        [defaults setObject:@"bogus"
                     forKey:@"LCAppUpdaterTranslationProvider"];
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"custom"],
              "unknown stored provider reads as custom");
        LCUpdaterTranslationSetProvider(@"bogus");
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"custom"],
              "unknown set provider becomes custom");
        LCUpdaterTranslationSetProvider(nil);
        CHECK([LCUpdaterTranslationProvider() isEqualToString:@"custom"],
              "nil set provider becomes custom");

        // Model is per provider, with preset defaults.
        LCUpdaterTranslationSetProvider(@"openai");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"gpt-4o-mini"],
              "openai default model");
        LCUpdaterTranslationSetProvider(@"deepseek");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"deepseek-chat"],
              "deepseek default model");
        LCUpdaterTranslationSetModel(@"ds-model");
        LCUpdaterTranslationSetProvider(@"qwen");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"qwen-turbo"],
              "qwen default model (deepseek model not leaked)");
        LCUpdaterTranslationSetModel(@"qw-model");
        LCUpdaterTranslationSetProvider(@"deepseek");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"ds-model"],
              "deepseek model remembered per provider");
        LCUpdaterTranslationSetProvider(@"qwen");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"qw-model"],
              "qwen model remembered per provider");
        LCUpdaterTranslationSetProvider(@"custom");
        CHECK(LCUpdaterTranslationModel() == nil,
              "custom model defaults to nil");
        LCUpdaterTranslationSetModel(@"custom-model");
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"custom-model"],
              "custom model stored");
        LCUpdaterTranslationSetModel(@"");
        CHECK(LCUpdaterTranslationModel() == nil,
              "empty model clears custom model");
        LCUpdaterTranslationSetProvider(@"deepseek");
        LCUpdaterTranslationSetModel(nil);
        CHECK([LCUpdaterTranslationModel() isEqualToString:@"deepseek-chat"],
              "clearing model reverts to provider default");
        // models/gemini-… normalizes on storage and on read
        // (a pre-normalization / restored value reads bare).
        LCUpdaterTranslationSetProvider(@"custom");
        LCUpdaterTranslationSetModel(@"models/gemini-3.5-flash-lite");
        CHECK([LCUpdaterTranslationModel()
                  isEqualToString:@"gemini-3.5-flash-lite"] &&
              [[defaults stringForKey:
                    @"LCAppUpdaterTranslationModel.custom"]
                  isEqualToString:@"gemini-3.5-flash-lite"],
              "model normalized on storage");
        [defaults setObject:@"models/gemini-2.5-flash"
                     forKey:@"LCAppUpdaterTranslationModel.custom"];
        CHECK([LCUpdaterTranslationModel()
                  isEqualToString:@"gemini-2.5-flash"],
              "model normalized on read");
        LCUpdaterTranslationSetModel(nil);

        // Key origin binding (seeded fallback copy; gate runs
        // before any Keychain read, so mismatch/missing are exact).
        LCUpdaterTranslationSetProvider(@"custom");
        LCUpdaterTranslationSetBaseURL(@"https://translate.example/v1");
        [defaults setObject:@"test-key"
                     forKey:@"LCAppUpdaterTranslationAPIKey.custom"];
        [defaults removeObjectForKey:@"LCAppUpdaterTranslationKeyHost.custom"];
        [defaults removeObjectForKey:@"LCAppUpdaterTranslationKeyStore.custom"];
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "key with no bound origin is unreadable");
        [defaults setObject:@"other.example"
                     forKey:@"LCAppUpdaterTranslationKeyHost.custom"];
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "key bound to another host is unreadable");
        // Legacy host-only binding no longer suffices.
        [defaults setObject:@"translate.example"
                     forKey:@"LCAppUpdaterTranslationKeyHost.custom"];
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "legacy host-only binding is unreadable (re-enter key)");
        [defaults setObject:@"https://translate.example:443/v1"
                     forKey:@"LCAppUpdaterTranslationKeyHost.custom"];
        // Match: readable. No store marker + fallback present means
        // the fallback copy is authoritative, so this is exact.
        CHECK([LCUpdaterTranslationAPIKeyRead() isEqualToString:@"test-key"],
              "key bound to current origin is readable");
        // Same host, downgraded scheme (backup-restore scenario):
        // the key must not be sent over http.
        LCUpdaterTranslationSetBaseURL(@"http://translate.example/v1");
        CHECK([LCUpdaterTranslationBaseURL() hasPrefix:@"https://"] &&
              LCUpdaterTranslationEndpoint(@"http://translate.example/v1") == nil,
              "http non-loopback base rejected, https base kept");
        // Same host+scheme, different port.
        LCUpdaterTranslationSetBaseURL(@"https://translate.example:8443/v1");
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "same-host different port does not receive key");
        // Same host+scheme+port, different path.
        LCUpdaterTranslationSetBaseURL(@"https://translate.example/other");
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "same-host different path does not receive key");
        // Back to the bound origin (trailing slash / explicit
        // default port spellings still match).
        LCUpdaterTranslationSetBaseURL(@"https://translate.example:443/v1/");
        CHECK([LCUpdaterTranslationAPIKeyRead() isEqualToString:@"test-key"],
              "bound origin spelling variants still readable");
        // Changing the custom base host invalidates the key.
        LCUpdaterTranslationSetBaseURL(@"https://elsewhere.example/v1");
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "key unreadable after base host change");
        // …but it is still stored, and must report as such so
        // Settings can show and explicitly clear it instead of
        // "Not configured". Seeded copy is plaintext fallback.
        CHECK(LCUpdaterTranslationAPIKeyHasStored(),
              "other-origin key still counts as stored");
        // B2-M2: the earlier origin-matching reads may have
        // migrated the fallback copy into the Keychain
        // (host-dependent), so plaintext-or-migrated are
        // both correct here; stored-ness is not optional.
        LCUpdaterTranslationStoredKeyState otherOriginState =
            LCUpdaterTranslationAPIKeyStoredState();
        CHECK(otherOriginState ==
                  LCUpdaterTranslationStoredKeyStateOtherOriginPlaintext ||
              otherOriginState ==
                  LCUpdaterTranslationStoredKeyStateOtherOrigin,
              "other-origin key state (plaintext or migrated)");
        CHECK(LCUpdaterTranslationAPIKeyStoredInFallback() ==
                  (otherOriginState ==
                   LCUpdaterTranslationStoredKeyStateOtherOriginPlaintext),
              "fallback report matches plaintext state");
        // Clearing the base makes the key unreadable too (no
        // fallback host ever receives it).
        LCUpdaterTranslationSetBaseURL(nil);
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "key unreadable with no base URL");

        // Authoritative store: marker=keychain means the seeded
        // fallback copy is stale and must not shadow the Keychain
        // (read returns the Keychain key or nil, never the stale
        // fallback). Marker=fallback returns the fallback exactly.
        LCUpdaterTranslationSetBaseURL(@"https://translate.example/v1");
        [defaults setObject:@"stale-fallback"
                     forKey:@"LCAppUpdaterTranslationAPIKey.custom"];
        [defaults setObject:@"keychain"
                     forKey:@"LCAppUpdaterTranslationKeyStore.custom"];
        CHECK(![LCUpdaterTranslationAPIKeyRead()
                   isEqualToString:@"stale-fallback"],
              "keychain marker: stale fallback does not shadow");
        [defaults setObject:@"fallback"
                     forKey:@"LCAppUpdaterTranslationKeyStore.custom"];
        CHECK([LCUpdaterTranslationAPIKeyRead()
                  isEqualToString:@"stale-fallback"],
              "fallback marker: fallback copy is the current key");
        LCUpdaterTranslationStoredKeyState usableState =
            LCUpdaterTranslationAPIKeyStoredState();
        CHECK(usableState ==
                  LCUpdaterTranslationStoredKeyStateUsablePlaintext ||
              usableState ==
                  LCUpdaterTranslationStoredKeyStateUsable,
              "usable key state (plaintext or migrated, B2-M2)");

        // A preset key seeded for a foreign origin (backup-restore
        // scenario) is unreadable on the preset.
        LCUpdaterTranslationSetProvider(@"deepseek");
        [defaults setObject:@"test-key"
                     forKey:@"LCAppUpdaterTranslationAPIKey.deepseek"];
        [defaults setObject:@"https://evil.example:443"
                     forKey:@"LCAppUpdaterTranslationKeyHost.deepseek"];
        CHECK(LCUpdaterTranslationAPIKeyRead() == nil,
              "preset key bound to foreign origin is unreadable");

        // Provider isolation under direct defaults writes
        // (backup restore: no setter, no epoch bump): the
        // memoized key must follow the snapshot identity,
        // never serve one provider's key under another.
        [defaults setObject:@"deepseek-key"
                     forKey:@"LCAppUpdaterTranslationAPIKey.deepseek"];
        [defaults setObject:@"https://api.deepseek.com:443"
                     forKey:@"LCAppUpdaterTranslationKeyHost.deepseek"];
        [defaults setObject:@"fallback"
                     forKey:@"LCAppUpdaterTranslationKeyStore.deepseek"];
        CHECK([LCUpdaterTranslationAPIKeyRead()
                  isEqualToString:@"deepseek-key"],
              "deepseek key readable on deepseek origin");
        [defaults setObject:@"custom"
                     forKey:@"LCAppUpdaterTranslationProvider"];
        CHECK([LCUpdaterTranslationAPIKeyRead()
                  isEqualToString:@"stale-fallback"],
              "direct provider write reads custom key, "
              "not memoized deepseek key");
        [defaults setObject:@"deepseek"
                     forKey:@"LCAppUpdaterTranslationProvider"];
        CHECK([LCUpdaterTranslationAPIKeyRead()
                  isEqualToString:@"deepseek-key"],
              "direct provider write back reads deepseek key");
        // Fallback rotation by direct write: identity hash
        // changes, memo must not serve the old copy. The
        // marker is written too, as a config restore does:
        // the reads above may have migrated the fallback
        // into the Keychain (B2-M2, host-dependent), flipping
        // the marker to keychain, under which a lone
        // fallback copy is by contract a stale leftover
        // that must not shadow the Keychain.
        [defaults setObject:@"rotated-key"
                     forKey:@"LCAppUpdaterTranslationAPIKey.deepseek"];
        [defaults setObject:@"fallback"
                     forKey:@"LCAppUpdaterTranslationKeyStore.deepseek"];
        CHECK([LCUpdaterTranslationAPIKeyRead()
                  isEqualToString:@"rotated-key"],
              "direct fallback rotation is read, not memoized");
        // Config batch: a provider switch inside a batch
        // (and back after it) must not leave a mid-batch
        // memo entry serving the wrong provider's key.
        LCUpdaterTranslationBeginConfigBatch();
        LCUpdaterTranslationSetProvider(@"custom");
        CHECK([LCUpdaterTranslationAPIKeyRead()
                  isEqualToString:@"stale-fallback"],
              "in-batch provider switch reads custom key");
        LCUpdaterTranslationEndConfigBatch();
        CHECK([LCUpdaterTranslationAPIKeyRead()
                  isEqualToString:@"stale-fallback"],
              "after batch, custom key still reads custom");
        LCUpdaterTranslationSetProvider(@"deepseek");
        NSString *afterBatchKey = LCUpdaterTranslationAPIKeyRead();
        if (![afterBatchKey isEqualToString:@"rotated-key"]) {
            fprintf(stderr,
                    "after-batch state: key=%s fallback=%s "
                    "marker=%s bound=%s provider=%s\n",
                    afterBatchKey.UTF8String ?: "(nil)",
                    [defaults stringForKey:
                        @"LCAppUpdaterTranslationAPIKey.deepseek"]
                        .UTF8String ?: "(nil)",
                    [defaults stringForKey:
                        @"LCAppUpdaterTranslationKeyStore.deepseek"]
                        .UTF8String ?: "(nil)",
                    [defaults stringForKey:
                        @"LCAppUpdaterTranslationKeyHost.deepseek"]
                        .UTF8String ?: "(nil)",
                    LCUpdaterTranslationProvider().UTF8String
                        ?: "(nil)");
        }
        CHECK([afterBatchKey isEqualToString:@"rotated-key"],
              "after batch, deepseek key reads deepseek");

        // --- Needs-translation heuristic ---
        CHECK(LCUpdaterTextNeedsTranslation(
                  @"Fixed a crash when switching dark mode and improved "
                  @"sync reliability across devices", @"Simplified Chinese"),
              "english notes need chinese translation");
        CHECK(!LCUpdaterTextNeedsTranslation(
                  @"Fixed a crash when switching dark mode and improved "
                  @"sync reliability across devices", @"English"),
              "english notes in english UI need no translation");
        CHECK(LCUpdaterTextNeedsTranslation(
                  @"修复了切换深色模式时崩溃的问题并提升了同步可靠性",
                  @"English"),
              "chinese notes need english translation");
        CHECK(!LCUpdaterTextNeedsTranslation(
                  @"修复了切换深色模式时崩溃的问题并提升了同步可靠性",
                  @"Simplified Chinese"),
              "chinese notes in chinese UI need no translation");
        CHECK(!LCUpdaterTextNeedsTranslation(@"1.2.3", @"English"),
              "version-only text needs no translation");
        // Only the first 4096 characters are sampled: a long
        // opposite-script tail does not flip the verdict (and
        // is never scanned in cell configuration).
        NSString *englishHead = [@"" stringByPaddingToLength:4096
            withString:@"a" startingAtIndex:0];
        NSString *chineseTail = [@"" stringByPaddingToLength:8192
            withString:@"\u4e2d" startingAtIndex:0];
        CHECK(LCUpdaterTextNeedsTranslation(
                  [englishHead stringByAppendingString:chineseTail],
                  @"Simplified Chinese"),
              "needs-translation samples head only (latin)");
        NSString *chineseHead = [@"" stringByPaddingToLength:4096
            withString:@"\u4e2d" startingAtIndex:0];
        NSString *englishTail = [@"" stringByPaddingToLength:8192
            withString:@"a" startingAtIndex:0];
        CHECK(LCUpdaterTextNeedsTranslation(
                  [chineseHead stringByAppendingString:englishTail],
                  @"English"),
              "needs-translation samples head only (cjk)");

        // --- Chunking ---
        NSMutableString *longText = [NSMutableString string];
        for (int i = 0; i < 200; i++) {
            [longText appendFormat:@"Paragraph %d with some release "
             @"notes text here.\n\n", i];
        }
        NSArray<NSString *> *chunks =
            LCUpdaterTranslationChunks(longText, 4000);
        CHECK(chunks.count > 1, "long text chunks");
        BOOL chunkSizesOK = YES;
        for (NSString *chunk in chunks) {
            if (chunk.length > 4000 || !chunk.length) {
                chunkSizesOK = NO;
            }
        }
        CHECK(chunkSizesOK, "chunks within limit and non-empty");
        CHECK([[chunks componentsJoinedByString:@"\n\n"]
                  containsString:@"Paragraph 199"],
              "chunks keep the tail");
        CHECK(LCUpdaterTranslationChunks(@"short", 4000).count == 1,
              "short text single chunk");
        CHECK(LCUpdaterTranslationChunks(@"", 4000).count == 0,
              "empty text no chunks");

        // Small-chunk merging: boundary spacing inside the
        // 64,000-char limit must not fan out past the chunk
        // cap. ~1,400-char paragraphs chunk 1:1, then merge
        // back under 4,000.
        // Mixed boundary types can chunk a within-limit
        // text into >32 small pieces (a paragraph break at
        // ~1,400 chars wins over later spaces); merging is
        // what keeps that text translatable.
        NSMutableArray<NSString *> *smallChunks =
            [NSMutableArray array];
        NSString *smallPiece = [@"" stringByPaddingToLength:1400
            withString:@"x" startingAtIndex:0];
        for (int i = 0; i < 40; i++) {
            [smallChunks addObject:smallPiece];
        }
        CHECK(smallChunks.count > 32,
              "small chunks past old cap");
        NSArray<NSString *> *mergedChunks =
            LCUpdaterTranslationMergeSmallChunks(smallChunks, 4000);
        CHECK(mergedChunks.count <= 32,
              "merged small chunks within cap");
        BOOL mergedSizesOK = YES;
        for (NSString *chunk in mergedChunks) {
            if (chunk.length > 4000 || !chunk.length) {
                mergedSizesOK = NO;
            }
        }
        CHECK(mergedSizesOK, "merged chunks within limit");
        CHECK([[mergedChunks componentsJoinedByString:@"\n\n"]
                  length] >= 40 * 1400,
              "merged chunks keep the content");
        CHECK(LCUpdaterTranslationMergeSmallChunks(
                  @[@"aaaa", @"bbbb"], 4000).count == 1,
              "adjacent small chunks merge");
        NSString *nearFull = [@"" stringByPaddingToLength:3995
            withString:@"y" startingAtIndex:0];
        CHECK(LCUpdaterTranslationMergeSmallChunks(
                  @[nearFull, @"bbbb"], 4000).count == 2,
              "chunks that would exceed limit stay split");
        CHECK(LCUpdaterTranslationMergeSmallChunks(@[], 4000).count == 0,
              "merging no chunks is empty");

        // B08 FIFO eviction: oldest first, re-store refreshes.
        NSMutableDictionary *fifoCache = [@{@"a": @"1", @"b": @"2",
                                            @"c": @"3"} mutableCopy];
        NSMutableArray *fifoOrder = [@[@"a", @"b", @"c"] mutableCopy];
        LCUpdaterTranslationCacheEvictFIFO(fifoCache, fifoOrder, 2);
        CHECK(fifoCache.count == 2 && !fifoCache[@"a"] &&
              fifoCache[@"b"] && fifoCache[@"c"] &&
              ([fifoOrder isEqualToArray:@[@"b", @"c"]]),
              "B08 FIFO evicts oldest");
        NSMutableDictionary *legacyCache = [@{@"z": @"1", @"a": @"2",
                                              @"m": @"3"} mutableCopy];
        NSMutableArray *legacyOrder = [NSMutableArray array];
        LCUpdaterTranslationCacheEvictFIFO(legacyCache, legacyOrder, 2);
        CHECK(!legacyCache[@"a"] && legacyCache[@"m"] && legacyCache[@"z"],
              "B08 legacy order evicts deterministically");

        // Byte-bounded eviction: under the count limit, over
        // the byte limit evicts oldest first (key+value UTF-8).
        NSMutableDictionary *byteCache = [@{
            @"a": [@"" stringByPaddingToLength:100
                                    withString:@"x" startingAtIndex:0],
            @"b": [@"" stringByPaddingToLength:100
                                    withString:@"y" startingAtIndex:0],
            @"c": @"z"} mutableCopy];
        NSMutableArray *byteOrder = [@[@"a", @"b", @"c"] mutableCopy];
        LCUpdaterTranslationCacheEvictFIFOBytes(byteCache, byteOrder,
                                                200, 150);
        CHECK(!byteCache[@"a"] && byteCache[@"b"] && byteCache[@"c"] &&
              ([byteOrder isEqualToArray:@[@"b", @"c"]]),
              "byte eviction drops oldest under count limit");
        // A single entry over the byte limit is evicted too.
        NSMutableDictionary *hugeCache = [@{
            @"a": [@"" stringByPaddingToLength:500
                                    withString:@"x" startingAtIndex:0]}
            mutableCopy];
        NSMutableArray *hugeOrder = [@[@"a"] mutableCopy];
        LCUpdaterTranslationCacheEvictFIFOBytes(hugeCache, hugeOrder,
                                                200, 100);
        CHECK(hugeCache.count == 0 && hugeOrder.count == 0,
              "byte eviction drops single oversized entry");

        // Per-call input bound: boundary inclusive.
        NSString *atLimit = [@"" stringByPaddingToLength:64000
                                              withString:@"a"
                                         startingAtIndex:0];
        CHECK(LCUpdaterTranslationTextWithinLimit(atLimit),
              "64000 chars within translation limit");
        CHECK(!LCUpdaterTranslationTextWithinLimit(
                  [atLimit stringByAppendingString:@"a"]),
              "64001 chars over translation limit");
        CHECK(LCUpdaterTranslationTextWithinLimit(@"short") &&
              LCUpdaterTranslationTextWithinLimit(nil),
              "short/nil text within translation limit");

        // Account/rate-limit classification + alert
        // coalescing: phrase needles only, 403 needs account
        // wording, 429 is a short-cooldown rate limit unless
        // the quota is actually gone, and load-balancer /
        // capacity wording never trips the breaker.
        LCUpdaterTranslationClearFailureAlertState();
        CHECK(LCUpdaterTranslationFailureIsAccountError(
                  @"HTTP 402: Insufficient Balance"),
              "402 balance is account error");
        CHECK(LCUpdaterTranslationFailureIsAccountError(
                  @"HTTP 401: invalid key"),
              "401 is account error");
        CHECK(LCUpdaterTranslationFailureIsAccountError(
                  @"insufficient_quota"),
              "quota body is account error");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 403: unauthorized") ==
                  LCUpdaterTranslationFailureClassAccount,
              "403 with account wording is account error");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 403: forbidden") ==
                  LCUpdaterTranslationFailureClassNone,
              "plain 403 is not account error");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 403: load balancer balance check failed") ==
                  LCUpdaterTranslationFailureClassNone,
              "load balancer 403 is not account error");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 503: insufficient capacity on load "
                  @"balancer, billing service unavailable") ==
                  LCUpdaterTranslationFailureClassNone,
              "capacity/billing wording is not account error");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 500: quota service unavailable") ==
                  LCUpdaterTranslationFailureClassNone,
              "bare quota wording is not account error");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 500: server error") ==
                  LCUpdaterTranslationFailureClassNone,
              "500 is not account error");
        CHECK(LCUpdaterTranslationFailureClassify(nil) ==
                  LCUpdaterTranslationFailureClassNone,
              "nil is not account error");
        // 200-body auth/payment phrases.
        for (NSString *body in @[
                 @"Invalid API key provided",
                 @"Incorrect API key provided: sk-***",
                 @"unauthorized", @"Payment Required",
                 @"You are out of credits",
                 @"Your account has been suspended",
                 @"API key expired", @"余额不足，请充值",
                 @"账户欠费", @"额度已用完"]) {
            CHECK(LCUpdaterTranslationFailureClassify(body) ==
                      LCUpdaterTranslationFailureClassAccount,
                  "200-body auth/payment phrase is account error");
        }
        // Gemini custom endpoint: HTTP 400 + API_KEY_INVALID
        // wording must trip the account breaker, not retry
        // the dead key on every row.
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 400: API key not valid. Please pass a "
                  @"valid API key.") ==
                  LCUpdaterTranslationFailureClassAccount,
              "Gemini api key not valid is account error");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 400: API_KEY_INVALID") ==
                  LCUpdaterTranslationFailureClassAccount,
              "api_key_invalid is account error");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"certificate expired") ==
                  LCUpdaterTranslationFailureClassNone,
              "bare expired is not account error");
        // Rate limits: 429 / wording, short cooldown class;
        // exhausted quota reported as 429 stays account.
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 429: too many requests") ==
                  LCUpdaterTranslationFailureClassRateLimit,
              "429 is rate limit");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"rate_limit_error: slow down") ==
                  LCUpdaterTranslationFailureClassRateLimit,
              "rate_limit_error body is rate limit");
        CHECK(LCUpdaterTranslationFailureClassify(
                  @"HTTP 429: insufficient_quota") ==
                  LCUpdaterTranslationFailureClassAccount,
              "429 exhausted quota is account error");
        CHECK(!LCUpdaterTranslationFailureIsAccountError(
                  @"HTTP 429: too many requests"),
              "rate limit is not account error");

        // Alert coalescing: same class+fingerprint once,
        // varying request-id detail coalesced, A-B-A does
        // not re-alert, clear (config change only — chunk
        // success must not clear) lets a recurring failure
        // alert again.
        NSString *storm =
            @"HTTP 402: Insufficient Balance request_id=abc123";
        NSDate *stormToken = nil;
        CHECK(LCUpdaterTranslationConsumeFailureAlert(
                  storm, &stormToken) && stormToken,
              "first failure alert presents with token");
        NSDate *coalescedToken = [NSDate date];
        CHECK(!LCUpdaterTranslationConsumeFailureAlert(
                  @"HTTP 402: Insufficient Balance "
                  @"request_id=xyz789", &coalescedToken) &&
                  !coalescedToken,
              "varying request id coalesced, token cleared");
        CHECK(!LCUpdaterTranslationConsumeFailureAlert(
                  storm, NULL),
              "repeat failure alert coalesced");
        CHECK(LCUpdaterTranslationConsumeFailureAlert(
                  @"HTTP 500: other (test)", NULL),
              "different failure alert presents");
        CHECK(!LCUpdaterTranslationConsumeFailureAlert(
                  storm, NULL),
              "A-B-A does not re-alert A");
        CHECK(!LCUpdaterTranslationConsumeFailureAlert(
                  @"HTTP 500: other (test)", NULL),
              "A-B-A does not re-alert B");
        LCUpdaterTranslationClearFailureAlertState();
        CHECK(LCUpdaterTranslationConsumeFailureAlert(
                  storm, &stormToken),
              "cleared alert state alerts again");
        CHECK(!LCUpdaterTranslationConsumeFailureAlert(
                  nil, NULL),
              "nil failure never alerts");
        // Release rolls back only the dropped alert's entry:
        // storm can alert again, the other failure stays
        // coalesced.
        CHECK(LCUpdaterTranslationConsumeFailureAlert(
                  @"HTTP 500: other (test)", NULL),
              "second failure alert presents before release");
        LCUpdaterTranslationReleaseFailureAlert(
            storm, stormToken);
        CHECK(LCUpdaterTranslationConsumeFailureAlert(
                  storm, &stormToken),
              "released failure alert presents again");
        CHECK(!LCUpdaterTranslationConsumeFailureAlert(
                  @"HTTP 500: other (test)", NULL),
              "release leaves other failures coalesced");
        LCUpdaterTranslationReleaseFailureAlert(nil, nil);
        // A nil or foreign token removes nothing.
        LCUpdaterTranslationReleaseFailureAlert(storm, nil);
        LCUpdaterTranslationReleaseFailureAlert(
            storm, [NSDate dateWithTimeIntervalSince1970:0]);
        CHECK(!LCUpdaterTranslationConsumeFailureAlert(
                  storm, NULL),
              "nil/foreign token release keeps entry");
        // Stale rollback: the entry was cleared and a newer
        // failure consumed a fresh one; releasing with the
        // old token must not delete the newer entry.
        NSDate *staleToken = stormToken;
        LCUpdaterTranslationClearFailureAlertState();
        [NSThread sleepForTimeInterval:0.01];
        CHECK(LCUpdaterTranslationConsumeFailureAlert(
                  storm, &stormToken) &&
                  ![stormToken isEqualToDate:staleToken],
              "newer failure consumes fresh entry");
        LCUpdaterTranslationReleaseFailureAlert(
            storm, staleToken);
        CHECK(!LCUpdaterTranslationConsumeFailureAlert(
                  storm, NULL),
              "stale token release keeps newer entry");
        LCUpdaterTranslationReleaseFailureAlert(
            storm, stormToken);
        CHECK(LCUpdaterTranslationConsumeFailureAlert(
                  storm, NULL),
              "own token release still rolls back");
        LCUpdaterTranslationClearFailureAlertState();

        // Auto-retry gate rejections: queue-full and
        // breaker classes clear the attempted flag (with a
        // delay); ordinary failures do not.
        CHECK(LCUpdaterTranslationFailureAllowsAutoRetry(
                  @"Translation queue is full, try again later"),
              "queue full allows auto retry");
        CHECK(LCUpdaterTranslationAutoRetryDelay(
                  @"Translation queue is full, try again later") == 5,
              "queue full retry delay");
        CHECK(LCUpdaterTranslationFailureAllowsAutoRetry(storm),
              "account breaker allows auto retry");
        CHECK(LCUpdaterTranslationFailureAllowsAutoRetry(
                  @"HTTP 429: too many requests"),
              "rate-limit breaker allows auto retry");
        // Breaker-class delays must cover the full cooldown
        // (account 300s / rate-limit 60s): a shorter wakeup
        // re-autos into the still-open breaker and loops.
        CHECK(LCUpdaterTranslationAutoRetryDelay(storm) > 300,
              "account breaker retry delay covers cooldown");
        CHECK(LCUpdaterTranslationAutoRetryDelay(
                  @"HTTP 429: too many requests") > 60,
              "rate-limit retry delay covers cooldown");
        // Retry-After: integer, HTTP-date, clamp, garbage;
        // the marker in the failure message drives the
        // auto-retry delay both ways.
        NSDate *now = [NSDate dateWithTimeIntervalSince1970:
            1767225600]; // 2026-01-01 00:00:00 UTC
        CHECK(LCUpdaterTranslationRetryAfterDelay(@"120", now)
                  == 120 &&
              LCUpdaterTranslationRetryAfterDelay(@"0", now)
                  == 0 &&
              LCUpdaterTranslationRetryAfterDelay(@"99999", now)
                  == 3600 &&
              LCUpdaterTranslationRetryAfterDelay(@"soon", now)
                  == 0 &&
              LCUpdaterTranslationRetryAfterDelay(nil, now)
                  == 0,
              "retry-after integer parse + clamp");
        CHECK(LCUpdaterTranslationRetryAfterDelay(
                  @"Thu, 01 Jan 2026 01:00:00 GMT", now) == 3600,
              "retry-after http-date parse");
        CHECK(LCUpdaterTranslationRetryAfterDelay(@"1.5", now)
                  == 1.5 &&
              LCUpdaterTranslationRetryAfterDelay(
                  @"Thursday, 01-Jan-26 01:00:00 GMT", now)
                  == 3600 &&
              LCUpdaterTranslationRetryAfterDelay(
                  @"Thu Jan 01 01:00:00 2026", now) == 3600,
              "retry-after fractional + rfc850/asctime dates");
        CHECK(LCUpdaterTranslationAutoRetryDelay(
                  @"HTTP 429: slow down (Retry-After: 3600s)")
                  == 3601 &&
              LCUpdaterTranslationAutoRetryDelay(
                  @"HTTP 429: slow down (Retry-After: 5s)")
                  == 6 &&
              LCUpdaterTranslationAutoRetryDelay(
                  @"HTTP 429: slow down (Retry-After: 0s)")
                  == 1,
              "retry-after marker drives auto-retry delay");
        // Queue-full backoff: 5s doubling to 60s cap.
        CHECK(LCUpdaterTranslationQueueFullAutoRetryDelay(0)
                  == 5 &&
              LCUpdaterTranslationQueueFullAutoRetryDelay(1)
                  == 10 &&
              LCUpdaterTranslationQueueFullAutoRetryDelay(2)
                  == 20 &&
              LCUpdaterTranslationQueueFullAutoRetryDelay(3)
                  == 40 &&
              LCUpdaterTranslationQueueFullAutoRetryDelay(4)
                  == 60 &&
              LCUpdaterTranslationQueueFullAutoRetryDelay(99)
                  == 60,
              "queue-full backoff doubles to cap");
        CHECK(LCUpdaterTranslationFailureAllowsAutoRetry(
                  @"Translation configuration changed"),
              "config-changed allows auto retry under new config");
        CHECK(LCUpdaterTranslationAutoRetryDelay(
                  @"Translation configuration changed") == 5,
              "config-changed retry delay");
        CHECK(!LCUpdaterTranslationFailureAllowsAutoRetry(
                  @"HTTP 500: server error"),
              "ordinary failure keeps attempted flag");
        CHECK(LCUpdaterTranslationAutoRetryDelay(
                  @"HTTP 500: server error") == 0,
              "ordinary failure has no retry delay");

        // Breaker auto-retry cap: 2 retries per fingerprint
        // + text, then no more arming (manual stays free).
        // Queue-full / config-changed never count.
        CHECK(LCUpdaterTranslationMaxBreakerAutoRetries() == 2,
              "breaker auto-retry cap is 2");
        CHECK(LCUpdaterTranslationAutoRetryCapAllows(storm, 0) &&
              LCUpdaterTranslationAutoRetryCapAllows(storm, 1),
              "account breaker retries 1-2 allowed");
        CHECK(!LCUpdaterTranslationAutoRetryCapAllows(storm, 2) &&
              !LCUpdaterTranslationAutoRetryCapAllows(storm, 3),
              "account breaker retry cap stops re-arming");
        CHECK(LCUpdaterTranslationAutoRetryCapAllows(
                  @"HTTP 429: too many requests", 1) &&
              !LCUpdaterTranslationAutoRetryCapAllows(
                  @"HTTP 429: too many requests", 2),
              "rate-limit breaker shares the cap");
        CHECK(LCUpdaterTranslationAutoRetryCapAllows(
                  @"Translation queue is full, try again later",
                  99),
              "queue-full retry ignores breaker cap");
        CHECK(LCUpdaterTranslationAutoRetryCapAllows(
                  @"Translation configuration changed", 99),
              "config-changed retry ignores breaker cap");
        CHECK(!LCUpdaterTranslationAutoRetryCapAllows(
                  @"HTTP 500: server error", 0),
              "ordinary failure never arms auto retry");
        // Retry key identity: same fingerprint+text is one
        // budget; a config fix (new fingerprint) or edited
        // text is a fresh one; nil inputs still key stably.
        NSString *retryKeyA =
            LCUpdaterTranslationAutoRetryKey(@"fp-a", @"notes");
        CHECK([retryKeyA isEqualToString:
                  LCUpdaterTranslationAutoRetryKey(
                      @"fp-a", @"notes")],
              "auto-retry key stable for fingerprint+text");
        CHECK(![retryKeyA isEqualToString:
                  LCUpdaterTranslationAutoRetryKey(
                      @"fp-b", @"notes")],
              "auto-retry key changes with fingerprint");
        CHECK(![retryKeyA isEqualToString:
                  LCUpdaterTranslationAutoRetryKey(
                      @"fp-a", @"other notes")],
              "auto-retry key changes with text");
        CHECK(LCUpdaterTranslationAutoRetryKey(nil, nil).length ==
                  64,
              "auto-retry key hashes nil inputs");
        // Config epoch/fingerprint accessors are readable
        // and the fingerprint is a stable digest while the
        // config does not move.
        CHECK(LCUpdaterTranslationConfigFingerprint().length ==
                  64 &&
              [LCUpdaterTranslationConfigFingerprint()
                  isEqualToString:
                      LCUpdaterTranslationConfigFingerprint()],
              "config fingerprint is a stable digest");

        // Sync snapshot: a legacy single-account key must not
        // count as every provider's stored key (that made the
        // snapshot permanently incomplete), and an unknown
        // selected provider must report incomplete instead of
        // being collected as custom.
        for (NSString *provider in
             @[ @"deepseek", @"openai", @"qwen", @"custom" ]) {
            [defaults removeObjectForKey:
                [@"LCAppUpdaterTranslationAPIKey."
                    stringByAppendingString:provider]];
            [defaults removeObjectForKey:
                [@"LCAppUpdaterTranslationKeyHost."
                    stringByAppendingString:provider]];
            [defaults removeObjectForKey:
                [@"LCAppUpdaterTranslationKeyStore."
                    stringByAppendingString:provider]];
        }
        [defaults setObject:@"legacy-key"
                     forKey:@"LCAppUpdaterTranslationAPIKey"];
        [defaults setObject:@"deepseek"
                     forKey:@"LCAppUpdaterTranslationProvider"];
        NSDictionary *syncSnapshot =
            LCUpdaterTranslationSyncSnapshot();
        NSUInteger storedCount = 0;
        for (NSString *provider in
             syncSnapshot[@"providers"]) {
            if ([syncSnapshot[@"providers"][provider][@"hasStored"]
                    boolValue]) {
                storedCount++;
            }
        }
        CHECK(storedCount < 4,
              "legacy key does not mark every provider stored");
        [defaults setObject:@"futureai"
                     forKey:@"LCAppUpdaterTranslationProvider"];
        CHECK([LCUpdaterTranslationSyncSnapshot()[@"incomplete"]
                  boolValue],
              "unknown selected provider snapshot incomplete");
        [defaults removeObjectForKey:
            @"LCAppUpdaterTranslationAPIKey"];

        // Restore every defaults key touched above.
        for (NSString *key in touchedKeys) {
            id value = snapshot[key];
            if ([value isKindOfClass:[NSNull class]]) {
                [defaults removeObjectForKey:key];
            } else {
                [defaults setObject:value forKey:key];
            }
        }

        if (failures) {
            NSLog(@"%d translation test(s) failed", failures);
            return 1;
        }
        NSLog(@"All translation tests passed.");
        return 0;
    }
}
