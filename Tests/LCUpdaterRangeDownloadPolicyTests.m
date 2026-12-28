// LCAppUpdater — multi-threaded Range download policy tests.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterRangeDownloadPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { failures++; fprintf(stderr, "FAIL: %s\n", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
        const int64_t MB = 1024 * 1024;

        // Toggle resolution: default ON, explicit values honoured.
        CHECK(LCUpdaterMultiThreadEnabledFromStoredValue(nil),
              "toggle missing = on");
        CHECK(LCUpdaterMultiThreadEnabledFromStoredValue(@"yes"),
              "toggle wrong type = on");
        CHECK(!LCUpdaterMultiThreadEnabledFromStoredValue(@NO),
              "toggle off honoured");
        CHECK(LCUpdaterMultiThreadEnabledFromStoredValue(@YES),
              "toggle on honoured");

        // Probe gate: toggle + declared size at/above threshold.
        CHECK(!LCUpdaterRangeDownloadShouldProbe(NO, 500 * MB),
              "no probe when off");
        CHECK(!LCUpdaterRangeDownloadShouldProbe(YES, 0),
              "no probe unknown size");
        CHECK(!LCUpdaterRangeDownloadShouldProbe(
                  YES, LCUpdaterRangeDownloadMinBytes - 1),
              "no probe below threshold");
        CHECK(LCUpdaterRangeDownloadShouldProbe(
                  YES, LCUpdaterRangeDownloadMinBytes),
              "probe at threshold");

        // Plan: exact coverage, fixed chunks, short tail.
        CHECK(LCUpdaterRangeDownloadPlan(0).count == 0, "plan empty 0");
        CHECK(LCUpdaterRangeDownloadPlan(
                  LCUpdaterRangeDownloadMinBytes - 1).count == 0,
              "plan empty small");
        NSArray<LCUpdaterRangeChunk *> *plan =
            LCUpdaterRangeDownloadPlan(171 * MB + 12345);
        int64_t covered = 0;
        BOOL contiguous = plan.count > 0;
        for (LCUpdaterRangeChunk *chunk in plan) {
            if (chunk.offset != covered || chunk.length <= 0 ||
                chunk.length > LCUpdaterRangeDownloadChunkBytes) {
                contiguous = NO;
            }
            covered += chunk.length;
        }
        CHECK(contiguous && covered == 171 * MB + 12345,
              "plan covers total contiguously");
        CHECK([plan.firstObject.rangeHeaderValue
                  isEqualToString:@"bytes=0-8388607"],
              "first chunk header");
        NSArray<LCUpdaterRangeChunk *> *exact =
            LCUpdaterRangeDownloadPlan(16 * MB);
        CHECK(exact.count == 2 &&
              exact.lastObject.offset + exact.lastObject.length == 16 * MB,
              "plan exact multiple");

        // Header lookup: casing preserved by the server
        // must not matter for probe/chunk headers.
        NSDictionary *mixedHeaders = @{
            @"Content-range": @"bytes 0-0/33554432",
            @"ETAG": @"\"abc\"",
            @"Last-modified": @"Wed, 24 Dec 2026 00:00:00 GMT",
        };
        CHECK([LCUpdaterRangeHeaderValue(
                   mixedHeaders, @"Content-Range")
                  isEqualToString:@"bytes 0-0/33554432"],
              "header content-range mixed case");
        CHECK([LCUpdaterRangeHeaderValue(mixedHeaders, @"ETag")
                  isEqualToString:@"\"abc\""],
              "header etag upper case");
        CHECK([LCUpdaterRangeHeaderValue(
                   mixedHeaders, @"Last-Modified")
                  isEqualToString:
                      @"Wed, 24 Dec 2026 00:00:00 GMT"],
              "header last-modified mixed case");
        CHECK([LCUpdaterRangeHeaderValue(
                   @{@"content-range": @"bytes 0-0/1"},
                   @"Content-Range")
                  isEqualToString:@"bytes 0-0/1"],
              "header lowercase spelling");
        // Exact-case key wins over a duplicate spelling;
        // without one, sorted-key order is deterministic
        // ("ETAG" sorts before "etag").
        CHECK([LCUpdaterRangeHeaderValue(
                   (@{@"ETag": @"exact", @"etag": @"lower"}),
                   @"ETag") isEqualToString:@"exact"],
              "header exact case wins");
        CHECK([LCUpdaterRangeHeaderValue(
                   (@{@"etag": @"lower", @"ETAG": @"upper"}),
                   @"ETag") isEqualToString:@"upper"],
              "header duplicate spellings deterministic");
        CHECK(LCUpdaterRangeHeaderValue(nil, @"ETag") == nil,
              "header nil dictionary");
        CHECK(LCUpdaterRangeHeaderValue(mixedHeaders, nil) == nil,
              "header nil name");
        CHECK(LCUpdaterRangeHeaderValue(mixedHeaders, @"") == nil,
              "header empty name");
        CHECK(LCUpdaterRangeHeaderValue(
                  mixedHeaders, @"X-Missing") == nil,
              "header missing");
        CHECK(LCUpdaterRangeHeaderValue(
                  @{@"ETag": @42}, @"ETag") == nil,
              "header non-string value ignored");
        CHECK([LCUpdaterRangeHeaderValue(
                   (@{@"ETag": @42, @"etag": @"fallback"}),
                   @"ETag") isEqualToString:@"fallback"],
              "header non-string exact falls through");

        // Content-Range parsing.
        int64_t s = -1, e = -1, t = -1;
        CHECK(LCUpdaterParseContentRange(@"bytes 0-0/179306496",
                                         &s, &e, &t) &&
              s == 0 && e == 0 && t == 179306496, "parse probe range");
        CHECK(LCUpdaterParseContentRange(@"bytes 8388608-16777215/*",
                                         &s, &e, &t) && t == -1,
              "parse star total");
        CHECK(!LCUpdaterParseContentRange(nil, &s, &e, &t),
              "parse nil rejected");
        CHECK(!LCUpdaterParseContentRange(@"bytes */100", &s, &e, &t),
              "parse unsatisfiable rejected");
        CHECK(!LCUpdaterParseContentRange(@"bytes 5-4/100", &s, &e, &t),
              "parse inverted rejected");
        CHECK(!LCUpdaterParseContentRange(@"bytes 0-100/100", &s, &e, &t),
              "parse end past total rejected");
        CHECK(!LCUpdaterParseContentRange(@"items 0-0/100", &s, &e, &t),
              "parse wrong unit rejected");
        CHECK(!LCUpdaterParseContentRange(@"bytes 0-0/99999999999999999999",
                                          &s, &e, &t),
              "parse overflow rejected");
        CHECK(!LCUpdaterParseContentRange(@"bytes -1-0/100", &s, &e, &t),
              "parse negative rejected");

        // Probe decisions.
        int64_t total = 0;
        CHECK(LCUpdaterRangeProbeDecide(
                  206, @"bytes 0-0/179306496", &total) ==
                  LCUpdaterRangeProbeUseRanges && total == 179306496,
              "probe 206 uses ranges");
        CHECK(LCUpdaterRangeProbeDecide(200, nil, &total) ==
                  LCUpdaterRangeProbeUseSingle,
              "probe 200 single");
        CHECK(LCUpdaterRangeProbeDecide(403, nil, &total) ==
                  LCUpdaterRangeProbeUseSingle,
              "probe 403 single");
        CHECK(LCUpdaterRangeProbeDecide(206, @"bytes 0-0/1024", &total) ==
                  LCUpdaterRangeProbeUseSingle,
              "probe small total single");
        CHECK(LCUpdaterRangeProbeDecide(206, @"bytes 0-99/179306496",
                                        &total) ==
                  LCUpdaterRangeProbeUseSingle,
              "probe wrong range single");
        CHECK(LCUpdaterRangeProbeDecide(206, nil, &total) ==
                  LCUpdaterRangeProbeUseSingle,
              "probe missing header single");
        CHECK(LCUpdaterRangeProbeDecide(206, @"bytes 0-0/*", &total) ==
                  LCUpdaterRangeProbeUseSingle,
              "probe star total single");

        // Chunk response validation.
        LCUpdaterRangeChunk *chunk =
            [LCUpdaterRangeChunk chunkWithOffset:8 * MB length:8 * MB];
        CHECK(LCUpdaterRangeChunkResponseValid(
                  206, @"bytes 8388608-16777215/33554432", chunk, 32 * MB),
              "chunk response exact");
        CHECK(!LCUpdaterRangeChunkResponseValid(
                  200, nil, chunk, 32 * MB),
              "chunk 200 invalid");
        CHECK(!LCUpdaterRangeChunkResponseValid(
                  206, @"bytes 0-8388607/33554432", chunk, 32 * MB),
              "chunk wrong offset invalid");
        CHECK(!LCUpdaterRangeChunkResponseValid(
                  206, @"bytes 8388608-16777215/99999999", chunk, 32 * MB),
              "chunk wrong total invalid");
        CHECK(!LCUpdaterRangeChunkResponseValid(
                  206, @"bytes 8388608-16777215/*", chunk, 32 * MB),
              "chunk star total invalid");

        // Content-Encoding: only identity (or absent) lets
        // chunk bytes land at offsets.
        CHECK(LCUpdaterRangeContentEncodingIsIdentity(nil) &&
              LCUpdaterRangeContentEncodingIsIdentity(@"") &&
              LCUpdaterRangeContentEncodingIsIdentity(@"identity") &&
              LCUpdaterRangeContentEncodingIsIdentity(
                  @" Identity , identity "),
              "content-encoding identity accepted");
        CHECK(!LCUpdaterRangeContentEncodingIsIdentity(@"gzip") &&
              !LCUpdaterRangeContentEncodingIsIdentity(
                  @"identity, gzip") &&
              !LCUpdaterRangeContentEncodingIsIdentity(@"br") &&
              !LCUpdaterRangeContentEncodingIsIdentity(@",") &&
              !LCUpdaterRangeContentEncodingIsIdentity(@" , "),
              "content-encoding non-identity rejected");

        // Validator matching: chunks must provably be the
        // version the probe measured, or ranges never splice.
        CHECK(LCUpdaterRangeValidatorsMatch(
                  @"\"abc\"", nil, @"\"abc\"", nil),
              "validator etag match");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  @"\"abc\"", nil, @"\"xyz\"", nil),
              "validator etag mismatch rejected");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  @"\"abc\"", nil, nil, nil),
              "validator chunk etag missing rejected");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  nil, @"Wed, 24 Dec 2026 00:00:00 GMT", nil,
                  @"Wed, 24 Dec 2026 00:00:00 GMT"),
              "validator last-modified alone never matches");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  nil, @"Wed, 24 Dec 2026 00:00:00 GMT", nil,
                  @"Wed, 24 Dec 2026 01:00:00 GMT"),
              "validator last-modified mismatch rejected");
        CHECK(!LCUpdaterRangeValidatorsMatch(nil, nil, nil, nil),
              "validator none on either side rejected");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  @"", @"", @"", @""),
              "validator empty strings rejected");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  @"\"abc\"", @"Wed, 24 Dec 2026 00:00:00 GMT",
                  @"\"xyz\"", @"Wed, 24 Dec 2026 00:00:00 GMT"),
              "validator etag wins over last-modified");

        // Weak ETag: semantic equivalence only, never proof of
        // byte identity, so it cannot be the sole validator.
        CHECK(LCUpdaterRangeETagIsWeak(@"W/\"abc\""),
              "weak etag detected");
        CHECK(LCUpdaterRangeETagIsWeak(@" W/\"abc\" "),
              "weak etag with spaces detected");
        CHECK(!LCUpdaterRangeETagIsWeak(@"\"abc\""),
              "strong etag not weak");
        CHECK(!LCUpdaterRangeETagIsWeak(nil),
              "missing etag not weak");
        CHECK(LCUpdaterRangeUsableETag(@"W/\"abc\"") == nil,
              "weak etag unusable alone");
        CHECK([LCUpdaterRangeUsableETag(@"\"abc\"")
                  isEqualToString:@"\"abc\""],
              "strong etag usable as-is");
        CHECK(LCUpdaterRangeUsableETag(@"") == nil &&
              LCUpdaterRangeUsableETag(nil) == nil,
              "empty/missing etag unusable");
        // Weak-only probe: even an identical weak chunk tag
        // never matches — caller must go single-connection.
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  @"W/\"abc\"", nil, @"W/\"abc\"", nil),
              "validator weak etag alone never matches");
        // Weak ETag + Last-Modified: still no strong
        // validator, never matches.
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  @"W/\"abc\"", @"Wed, 24 Dec 2026 00:00:00 GMT",
                  @"W/\"xyz\"", @"Wed, 24 Dec 2026 00:00:00 GMT"),
              "validator weak etag plus last-modified never matches");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  @"W/\"abc\"", @"Wed, 24 Dec 2026 00:00:00 GMT",
                  @"W/\"abc\"", @"Wed, 24 Dec 2026 01:00:00 GMT"),
              "validator weak etag last-modified mismatch rejected");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  @"W/\"abc\"", @"Wed, 24 Dec 2026 00:00:00 GMT",
                  @"W/\"abc\"", nil),
              "validator weak etag chunk last-modified missing rejected");

        // Chunk failure decisions.
        CHECK(LCUpdaterRangeChunkFailureDecide(200, NO, 1) ==
                  LCUpdaterRangeChunkFallBackToSingle,
              "chunk 200 falls back single");
        CHECK(LCUpdaterRangeChunkFailureDecide(416, NO, 1) ==
                  LCUpdaterRangeChunkFallBackToSingle,
              "chunk 416 falls back single");
        CHECK(LCUpdaterRangeChunkFailureDecide(403, NO, 1) ==
                  LCUpdaterRangeChunkFallBackToSingle,
              "chunk 403 falls back single");
        CHECK(LCUpdaterRangeChunkFailureDecide(206, NO, 1) ==
                  LCUpdaterRangeChunkFallBackToSingle,
              "chunk mismatched 206 falls back single");
        CHECK(LCUpdaterRangeChunkFailureDecide(503, NO, 1) ==
                  LCUpdaterRangeChunkRetry,
              "chunk 503 retries");
        CHECK(LCUpdaterRangeChunkFailureDecide(0, NO, 1) ==
                  LCUpdaterRangeChunkRetry,
              "chunk network retries");
        CHECK(LCUpdaterRangeChunkFailureDecide(
                  0, NO, LCUpdaterRangeDownloadMaxChunkRetries + 1) ==
                  LCUpdaterRangeChunkFallBackToSingle,
              "chunk retries exhausted falls back");
        CHECK(LCUpdaterRangeChunkFailureDecide(
                  503, NO, LCUpdaterRangeDownloadMaxChunkRetries + 1) ==
                  LCUpdaterRangeChunkFallBackToSingle,
              "chunk 503 exhausted falls back");

        CHECK(LCUpdaterRangeChunkFailureDecide(206, YES, 1) ==
                  LCUpdaterRangeChunkRetry,
              "truncated chunk retries");
        CHECK(LCUpdaterRangeChunkFailureDecide(
                  206, YES, LCUpdaterRangeDownloadMaxChunkRetries + 1) ==
                  LCUpdaterRangeChunkFallBackToSingle,
              "truncated chunk exhausted falls back");

        // Probe total above the plan ceiling decides single,
        // so decision and (empty) plan cannot disagree.
        CHECK(LCUpdaterRangeProbeDecide(
                  206, @"bytes 0-0/9999999999", &total) ==
                  LCUpdaterRangeProbeUseSingle && total == 0,
              "probe over-ceiling total single");
        CHECK(!LCUpdaterParseContentRange((NSString *)@42, &s, &e, &t),
              "parse non-string rejected");
        // Padded validators trim before storing/comparing.
        CHECK([LCUpdaterRangeUsableETag(@"  \"abc\" ")
                  isEqualToString:@"\"abc\""],
              "usable etag trimmed");
        CHECK(LCUpdaterRangeValidatorsMatch(
                  @" \"abc\" ", nil, @"\"abc\"", nil),
              "validator padded etag matches");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  nil, @" Wed, 24 Dec 2026 00:00:00 GMT ", nil,
                  @"Wed, 24 Dec 2026 00:00:00 GMT"),
              "validator padded last-modified alone rejected");
        CHECK(!LCUpdaterRangeValidatorsMatch(
                  nil, (NSString *)@42, nil, (NSString *)@42),
              "validator non-string last-modified rejected");
        // Crafted chunk geometry cannot overflow the
        // end-offset computation into a false valid.
        LCUpdaterRangeChunk *hugeChunk =
            [LCUpdaterRangeChunk chunkWithOffset:INT64_MAX - 1
                                          length:INT64_MAX];
        CHECK(!LCUpdaterRangeChunkResponseValid(
                  206, @"bytes 0-0/33554432", hugeChunk, 32 * MB),
              "chunk crafted geometry invalid");

        // Persisted completed indices: strict integers only.
        // 2.5 / "2.5" / -0.5 truncating into 2 / 0 would count
        // a zero-filled chunk complete and finish with a hole.
        NSSet<NSNumber *> *done =
            LCUpdaterRangeCompletedChunkIndices(@[@0, @2], 4);
        CHECK(done.count == 2 && [done containsObject:@2],
              "completed indices valid");
        CHECK(LCUpdaterRangeCompletedChunkIndices(@[], 4).count == 0,
              "completed indices empty valid");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(@[@2.5], 4),
              "completed 2.5 rejected");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(@[@"2.5"], 4),
              "completed string rejected");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(@[@"2"], 4),
              "completed numeric string rejected");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(@[@-0.5], 4),
              "completed -0.5 rejected");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(@[@-1], 4),
              "completed negative rejected");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(@[@4], 4),
              "completed out of range rejected");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(@[@1, @1.0], 4),
              "completed duplicate rejected");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(@[@YES], 4),
              "completed bool rejected");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(@[@0, @1, @2, @3, @0], 4),
              "completed over-count rejected");
        CHECK(!LCUpdaterRangeCompletedChunkIndices(nil, 4) &&
              !LCUpdaterRangeCompletedChunkIndices(@[@0], 0),
              "completed nil/zero-plan rejected");
        int64_t strict = 7;
        CHECK(LCUpdaterRangeStrictInteger(@8388608, &strict) &&
              strict == 8388608 &&
              !LCUpdaterRangeStrictInteger(@8388608.5, &strict) &&
              strict == 8388608,
              "strict integer integral only, out untouched on fail");

        if (failures) {
            NSLog(@"%d range download policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"range download policy tests passed");
        return 0;
    }
}
