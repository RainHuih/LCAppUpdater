// LCAppUpdater — source decode tests.
// D16: every case builds its own fixture and its own out-params
// (seeded with sentinels), so cases are order-independent and a
// stale out value from a previous case can never mask a failure
// to set/clear one.
#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterSourceDecode.h"

static int fails = 0;
#define CHECK(c) do { if (!(c)) { fprintf(stderr, "FAIL: line %d\n", __LINE__); fails++; } } while (0)

typedef struct {
    LCUpdaterSourceDecodeResult result;
    __unsafe_unretained NSData *out;
    __unsafe_unretained NSURL *refetch;
    __unsafe_unretained NSString *error;
} LCDecodeOutcome;

/// One independent decode: fresh sentinel out-params per call.
static LCDecodeOutcome LCDecode(NSData *data, NSString *url,
                                NSData *keystream) {
    NSData *out = [@"sentinel" dataUsingEncoding:NSUTF8StringEncoding];
    NSURL *refetch = [NSURL URLWithString:@"https://sentinel.invalid/"];
    NSString *error = @"sentinel";
    LCDecodeOutcome outcome;
    outcome.result = LCUpdaterDecodeSourceData(
        data, [NSURL URLWithString:url], keystream,
        &out, &refetch, &error, nil);
    outcome.out = out;
    outcome.refetch = refetch;
    outcome.error = error;
    return outcome;
}

static NSData *LCJSON(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

/// Wrap plaintext XORed with a fixed test keystream (bytes 1..25).
static NSData *LCWrappedWithTestKey(NSData *plain) {
    uint8_t ks[25];
    for (NSUInteger i = 0; i < sizeof(ks); i++) ks[i] = (uint8_t)(i + 1);
    NSMutableData *cipher = [NSMutableData dataWithLength:plain.length];
    const uint8_t *p = plain.bytes;
    uint8_t *c = cipher.mutableBytes;
    for (NSUInteger i = 0; i < plain.length; i++) c[i] = p[i] ^ ks[i];
    return [NSJSONSerialization
        dataWithJSONObject:@{@"appstore":
            [cipher base64EncodedStringWithOptions:0]}
                   options:0 error:nil];
}

static NSData *LCTestKey(NSUInteger length) {
    uint8_t ks[25];
    for (NSUInteger i = 0; i < sizeof(ks); i++) ks[i] = (uint8_t)(i + 1);
    return [NSData dataWithBytes:ks length:length];
}

int main(void) { @autoreleasepool {
    // Plaintext source passes through; out-params cleared/set.
    {
        NSData *plain = LCJSON(@"{\"name\":\"x\",\"apps\":[]}");
        LCDecodeOutcome o = LCDecode(plain, @"https://a/b", nil);
        CHECK(o.result == LCUpdaterSourceDecodePlaintext);
        CHECK([o.out isEqualToData:plain]);
        CHECK(o.refetch == nil && o.error == nil);
    }
    // Encrypted with the test keystream decodes.
    {
        NSData *plain = LCJSON(@"{\"name\":\"x\",\"apps\":[]}");
        LCDecodeOutcome o = LCDecode(LCWrappedWithTestKey(plain),
                                     @"https://a/b", LCTestKey(25));
        CHECK(o.result == LCUpdaterSourceDecodeDecrypted);
        CHECK([o.out isEqualToData:plain]);
        CHECK(o.refetch == nil && o.error == nil);
    }
    // No keystream / too-short keystream are errors, out cleared.
    {
        NSData *plain = LCJSON(@"{\"name\":\"x\",\"apps\":[]}");
        LCDecodeOutcome noKey = LCDecode(LCWrappedWithTestKey(plain),
                                         @"https://a/b", nil);
        CHECK(noKey.result == LCUpdaterSourceDecodeError);
        CHECK(noKey.out == nil && noKey.error.length);
        LCDecodeOutcome shortKey = LCDecode(LCWrappedWithTestKey(plain),
                                            @"https://a/b", LCTestKey(3));
        CHECK(shortKey.result == LCUpdaterSourceDecodeError);
        CHECK(shortKey.out == nil && shortKey.error.length);
    }
    // appstore_v2 string token rejects; rejection probe agrees.
    {
        NSData *v2 = LCJSON(@"{\"appstore_v2\":\"AAAA\"}");
        LCDecodeOutcome o = LCDecode(v2, @"https://a/b", LCTestKey(25));
        CHECK(o.result == LCUpdaterSourceDecodeError);
        CHECK(LCUpdaterSourceDataIsAppstoreV2Rejection(v2));
    }
    // Non-string appstore_v2 is not a rejection token.
    {
        NSData *v2num = LCJSON(
            @"{\"appstore_v2\":123,\"name\":\"x\",\"apps\":[]}");
        LCDecodeOutcome o = LCDecode(v2num, @"https://a/b", nil);
        CHECK(o.result == LCUpdaterSourceDecodePlaintext);
        CHECK(!LCUpdaterSourceDataIsAppstoreV2Rejection(v2num));
        CHECK(!LCUpdaterSourceDataIsAppstoreV2Rejection(
            LCJSON(@"{\"name\":\"x\",\"apps\":[]}")));
        CHECK(!LCUpdaterSourceDataIsAppstoreV2Rejection(nil));
        CHECK(!LCUpdaterSourceDataIsAppstoreV2Rejection([NSData data]));
    }
    // ysign wrapper: refetch URL strips signature, keeps the rest.
    {
        NSData *ys = LCJSON(@"{\"y\":\"1\",\"d\":\"2\",\"s\":\"3\"}");
        LCDecodeOutcome o = LCDecode(
            ys, @"https://a/b?signature=x&keep=1", nil);
        CHECK(o.result == LCUpdaterSourceDecodeYSignRefetch);
        CHECK([o.refetch.absoluteString isEqualToString:@"https://a/b?keep=1"]);
        CHECK(o.out == nil && o.error == nil);
    }
    // Plaintext name/apps wins over y/d/s markers.
    {
        NSData *plainYS = LCJSON(
            @"{\"name\":\"x\",\"apps\":[],\"y\":\"1\",\"s\":\"3\"}");
        LCDecodeOutcome o = LCDecode(
            plainYS, @"https://a/b?signature=x", nil);
        CHECK(o.result == LCUpdaterSourceDecodePlaintext);
    }
    // Lone y marker does not trigger a ysign refetch; a JSON
    // object with no source markers is an error, not an empty
    // plaintext success.
    {
        LCDecodeOutcome o = LCDecode(LCJSON(@"{\"y\":\"1\"}"),
                                     @"https://a/b?signature=x", nil);
        CHECK(o.result == LCUpdaterSourceDecodeError);
        CHECK(o.refetch == nil && o.out == nil && o.error.length);
        LCDecodeOutcome bare = LCDecode(LCJSON(@"{\"foo\":1}"),
                                        @"https://a/b", nil);
        CHECK(bare.result == LCUpdaterSourceDecodeError);
    }
    // Whitespace-only name with no apps is not a source.
    {
        LCDecodeOutcome o = LCDecode(
            LCJSON(@"{\"name\":\"  \"}"), @"https://a/b", nil);
        CHECK(o.result == LCUpdaterSourceDecodeError);
    }
    // Non-string appstore is an error, not plaintext.
    {
        LCDecodeOutcome o = LCDecode(LCJSON(@"{\"appstore\":123}"),
                                     @"https://a/b", LCTestKey(25));
        CHECK(o.result == LCUpdaterSourceDecodeError);
    }
    // Decrypted payload must be a JSON object, not any JSON value.
    {
        LCDecodeOutcome o = LCDecode(
            LCWrappedWithTestKey(LCJSON(@"[1,2,3]")),
            @"https://a/b", LCTestKey(25));
        CHECK(o.result == LCUpdaterSourceDecodeError);
    }
    // Non-JSON (HTML error page) is an error, not plaintext.
    {
        LCDecodeOutcome o = LCDecode(LCJSON(@"<html>404</html>"),
                                     @"https://a/b", nil);
        CHECK(o.result == LCUpdaterSourceDecodeError);
        CHECK(o.out == nil && o.error.length);
    }
    // Built-in keystream: fixed ciphertext fixture (plaintext
    // {"name":"x","apps":[]} XOR the bundled keystream, computed
    // once offline) — NOT re-encrypted with the runtime keystream
    // here, so a changed/corrupted bundled keystream fails.
    {
        NSData *bundled = LCUpdaterBundledKeystream();
        CHECK(bundled.length == 131072);
        NSData *wrap = LCJSON(
            @"{\"appstore\":\"vWkGusTXYzzLBThxhI6fm2t/FtOXuA==\"}");
        LCDecodeOutcome o = LCDecode(wrap, @"https://a/b", bundled);
        CHECK(o.result == LCUpdaterSourceDecodeDecrypted);
        CHECK([o.out isEqualToData:
            LCJSON(@"{\"name\":\"x\",\"apps\":[]}")]);
    }
    if (fails) { fprintf(stderr, "FAIL: %d failure(s)\n", fails); } else { printf("ALL PASS\n"); }
    return fails ? 1 : 0;
}}
