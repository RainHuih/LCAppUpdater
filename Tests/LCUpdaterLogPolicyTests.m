// LCAppUpdater — host tests for log redaction policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterLogPolicy.h"

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// Redact one log line: the exact token (when longer than 5
/// chars), generic credential shapes (Bearer, sk- keys,
/// udid=/code=, UUID and UDID shapes), and the home path.
static NSString *LCUpdaterLogRedactedLine(NSString *line,
                                   NSString *token,
                                   NSString *homePath) {
    return LCUpdaterLogRedactedLineWithSecrets(
        line, token ? @[token] : nil, homePath);
}

static int LCPass(NSString *name) {
    NSLog(@"PASS %@", name);
    return 0;
}
static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}
#define CHECK(cond, name) failures += (cond) ? LCPass(name) : LCFail(name)

int main(void) {
    @autoreleasepool {
        int failures = 0;
        CHECK([LCUpdaterLogRedactedLine(nil, nil, nil) isEqualToString:@""],
              @"nil line empty");
        CHECK([LCUpdaterLogRedactedLine(@"token abcdef123456 end",
                                        @"abcdef123456", nil)
                  isEqualToString:@"token *** end"],
              @"exact token redacted");
        CHECK([LCUpdaterLogRedactedLine(@"x abcde y", @"abcde", nil)
                  isEqualToString:@"x abcde y"],
              @"short token kept");
        CHECK([LCUpdaterLogRedactedLine(@"Bearer xyz123", nil, nil)
                  isEqualToString:@"***"],
              @"bearer redacted");
        CHECK([LCUpdaterLogRedactedLine(@"key sk-12345678 end", nil, nil)
                  isEqualToString:@"key *** end"],
              @"sk key redacted");
        CHECK([LCUpdaterLogRedactedLine(@"key sk-1234567 end", nil, nil)
                  isEqualToString:@"key sk-1234567 end"],
              @"short sk kept");
        CHECK([LCUpdaterLogRedactedLine(@"udid=ABC123&x=1", nil, nil)
                  isEqualToString:@"udid=***&x=1"],
              @"udid param redacted");
        // Widened shapes: JSON fields, Authorization/Cookie
        // headers, URL userinfo, e-mail, bare UDIDs, and a
        // comma inside an assignment value.
        CHECK([LCUpdaterLogRedactedLine(
                  @"{\"token\": \"abc123secret\", \"x\": 1}", nil, nil)
                  isEqualToString:@"{\"token\": \"***\", \"x\": 1}"],
              @"json token redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"{'access_token': 'abc123secret'}", nil, nil)
                  isEqualToString:@"{'access_token': '***'}"],
              @"json single-quoted token redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"Authorization: Token abc123secret", nil, nil)
                  isEqualToString:@"Authorization: ***"],
              @"authorization header redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"Cookie: session=abc123secret; theme=dark", nil, nil)
                  isEqualToString:@"Cookie: ***"],
              @"cookie header redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"fetch https://user:pass123@src.example.com/a.json",
                  nil, nil)
                  isEqualToString:
                      @"fetch https://***@src.example.com/a.json"],
              @"url userinfo redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"mail someone@example.com please", nil, nil)
                  isEqualToString:@"mail *** please"],
              @"email redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"device 0123456789abcdef0123456789abcdef01234567 seen",
                  nil, nil)
                  isEqualToString:@"device *** seen"],
              @"bare legacy udid redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"device 00008110001a2b3c4d5e6f70 seen", nil, nil)
                  isEqualToString:@"device *** seen"],
              @"bare modern udid redacted");
        CHECK([LCUpdaterLogRedactedLine(@"token=abc,def end", nil, nil)
                  isEqualToString:@"token=*** end"],
              @"comma in token value redacted whole");
        CHECK([LCUpdaterLogRedactedLine(
                  @"token: abc123secret end", nil, nil)
                  isEqualToString:@"token: *** end"],
              @"colon assignment redacted");
        // Compound credential names: the core is not at a word
        // boundary inside access_token/accessToken, so the
        // bare-core pattern leaked every one of these.
        CHECK([LCUpdaterLogRedactedLine(
                  @"access_token=leakvalue1 end", nil, nil)
                  isEqualToString:@"access_token=*** end"],
              @"access_token assignment redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"client_secret=leakvalue2 end", nil, nil)
                  isEqualToString:@"client_secret=*** end"],
              @"client_secret assignment redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"auth_token: leakvalue3 end", nil, nil)
                  isEqualToString:@"auth_token: *** end"],
              @"auth_token assignment redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"x_api_key=leakvalue4 end", nil, nil)
                  isEqualToString:@"x_api_key=*** end"],
              @"x_api_key assignment redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"accessToken=leakvalue5 end", nil, nil)
                  isEqualToString:@"accessToken=*** end"],
              @"accessToken assignment redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"x-api-key: leakvalue6 end", nil, nil)
                  isEqualToString:@"x-api-key: *** end"],
              @"x-api-key assignment redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"accessToken=\"leak value7\" end", nil, nil)
                  isEqualToString:@"accessToken=\"***\" end"],
              @"quoted compound assignment redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"decode=DEC123456 barcode=123456 end", nil, nil)
                  isEqualToString:@"decode=DEC123456 barcode=123456 end"],
              @"decode/barcode assignments preserved");
        CHECK([LCUpdaterLogRedactedLine(@"id 00008030-001234567890ABCD end",
                                        nil, nil)
                  isEqualToString:@"id *** end"],
              @"udid shape redacted");
        CHECK([LCUpdaterLogRedactedLine(@"/home/user/file", nil, @"/home/user")
                  isEqualToString:@"~/file"],
              @"home shortened");
        CHECK([LCUpdaterLogRedactedLine(@"version 1.5.25", nil, nil)
                  isEqualToString:@"version 1.5.25"],
              @"plain line untouched");
        // B3-M3 unified table: sig / bare key / signature
        // (X-Amz-Signature) / unlockCode / lowercase bearer.
        CHECK([LCUpdaterLogRedactedLine(@"sig=FAKEVALUE1 end", nil, nil)
                  isEqualToString:@"sig=*** end"] &&
              [LCUpdaterLogRedactedLine(@"key=FAKEVALUE2 end", nil, nil)
                  isEqualToString:@"key=*** end"] &&
              [LCUpdaterLogRedactedLine(
                  @"dl https://h.example/a?X-Amz-Signature=FAKEVALUE3&x=1",
                  nil, nil)
                  isEqualToString:
                      @"dl https://h.example/a?X-Amz-Signature=***&x=1"] &&
              [LCUpdaterLogRedactedLine(
                  @"unlockCode=FAKEVALUE4 end", nil, nil)
                  isEqualToString:@"unlockCode=*** end"] &&
              [LCUpdaterLogRedactedLine(@"bearer FAKEVALUE5 end", nil, nil)
                  isEqualToString:@"*** end"] &&
              [LCUpdaterLogRedactedLine(
                  @"{\"sig\": \"FAKEVALUE6\", \"key\": \"FAKEVALUE7\", "
                  @"\"unlockCode\": \"FAKEVALUE8\"}", nil, nil)
                  isEqualToString:
                      @"{\"sig\": \"***\", \"key\": \"***\", "
                      @"\"unlockCode\": \"***\"}"],
              @"B3-M3 sig/key/signature/unlockCode/bearer redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"signal=keep1 monkey=keep2 keyboard=keep3 author=Jane",
                  nil, nil)
                  isEqualToString:
                      @"signal=keep1 monkey=keep2 keyboard=keep3 author=Jane"],
              @"B3-M3 lookalike assignments preserved");
        // Write-time table aligned with diagnostics:
        // auth/pwd/pass/sid/otp/pin/csrf/bearer= and
        // accessKey/accessKeyId assignments, bare shapes,
        // multi-word passwords, exact secrets list.
        CHECK([LCUpdaterLogRedactedLine(
                  @"GET https://h.example/a?auth=FAKEVALUE1&x=1",
                  nil, nil)
                  isEqualToString:
                      @"GET https://h.example/a?auth=***&x=1"] &&
              [LCUpdaterLogRedactedLine(
                  @"X-Auth: FAKEVALUE2 end", nil, nil)
                  isEqualToString:@"X-Auth: *** end"] &&
              [LCUpdaterLogRedactedLine(
                  @"pwd=FAKEVALUE3 pass=FAKEVALUE4 sid=FAKEVALUE5 "
                  @"otp=123456 pin=4321 csrf=FAKEVALUE6 "
                  @"bearer=FAKEVALUE7 end", nil, nil)
                  isEqualToString:
                      @"pwd=*** pass=*** sid=*** otp=*** "
                      @"pin=*** csrf=*** bearer=*** end"] &&
              [LCUpdaterLogRedactedLine(
                  @"accessKey=FAKEVALUE8 accessKeyId=FAKEVALUE9 "
                  @"end", nil, nil)
                  isEqualToString:
                      @"accessKey=*** accessKeyId=*** end"] &&
              [LCUpdaterLogRedactedLine(
                  @"{\"auth\": \"FAKEVALUE10\", "
                  @"\"accessKey\": \"FAKEVALUE11\"}", nil, nil)
                  isEqualToString:
                      @"{\"auth\": \"***\", "
                      @"\"accessKey\": \"***\"}"],
              @"auth/pwd/pass/sid/otp/pin/csrf/bearer/accessKey "
              @"redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"author=Jane passport=valid signal=keep end",
                  nil, nil)
                  isEqualToString:
                      @"author=Jane passport=valid signal=keep end"],
              @"auth/pass lookalikes preserved");
        CHECK([LCUpdaterLogRedactedLine(
                  @"keys AIzaFAKEFAKEFAKEFAKEFAKE12 "
                  @"gsk_FAKEFAKEFAKE12 hf_FAKEFAKEFAKE12 "
                  @"xai-FAKEFAKEFAKE12 glpat-FAKEFAKEFAKE12 "
                  @"AKIAFAKEFAKEFAKE12 "
                  @"xoxb-FAKEFAKEFAKE12 end", nil, nil)
                  isEqualToString:@"keys *** *** *** *** *** "
                      @"*** *** end"],
              @"bare provider key shapes redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"jwt eyJFAKEFAKE1.eyJFAKEFAKE2.FAKEFAKEFAKE3 "
                  @"end", nil, nil)
                  isEqualToString:@"jwt *** end"] &&
              [LCUpdaterLogRedactedLine(
                  @"bot 123456789:FAKEFAKEFAKEFAKEFAKEFAKEFAKE12 "
                  @"end", nil, nil)
                  isEqualToString:@"bot *** end"],
              @"jwt and telegram shapes redacted");
        CHECK([LCUpdaterLogRedactedLine(
                  @"password: word1 word2 word3", nil, nil)
                  isEqualToString:@"password: ***"] &&
              [LCUpdaterLogRedactedLine(
                  @"password=\"word1 word2\" tail", nil, nil)
                  isEqualToString:@"password=\"***\" tail"],
              @"multi-word password redacted whole");
        CHECK([LCUpdaterLogRedactedLineWithSecrets(
                  @"key FAKEKEY-1234 udid FAKEUDID-5678 end",
                  @[@"FAKEKEY-1234", @"FAKEUDID-5678"], nil)
                  isEqualToString:@"key *** udid *** end"],
              @"exact secrets list redacted at write time");
        // Prefix-related secrets (short first) scrub whole.
        CHECK([LCUpdaterLogRedactedLineWithSecrets(
                  @"key abcd1234wxyz9876 end",
                  @[@"abcd1234", @"abcd1234wxyz9876"],
                  nil)
                  isEqualToString:@"key *** end"],
              @"prefix-related secrets redacted whole");
        // Trimming: fits / exact fit keep everything.
        NSData *log = [@"aaaa\nbbbb\ncccc\ndddd\n"
            dataUsingEncoding:NSUTF8StringEncoding];
        CHECK([LCUpdaterLogDataAfterTrimming(log, 5, 25) isEqualToData:log],
              @"trim exact fit kept");
        CHECK([LCUpdaterLogDataAfterTrimming(log, 4, 25) isEqualToData:log],
              @"trim under limit kept");
        // Over the limit: oldest half dropped at a line boundary.
        CHECK([[NSString alloc] initWithData:
                  LCUpdaterLogDataAfterTrimming(log, 10, 25)
                                     encoding:NSUTF8StringEncoding]
                  .length == 5,
              @"trim over limit drops oldest half");
        CHECK([[[NSString alloc] initWithData:
                  LCUpdaterLogDataAfterTrimming(log, 10, 25)
                                     encoding:NSUTF8StringEncoding]
                  isEqualToString:@"dddd\n"],
              @"trim keeps newest lines");
        // No newline past the midpoint: everything dropped.
        NSData *oneLine = [@"abcdefghij"
            dataUsingEncoding:NSUTF8StringEncoding];
        CHECK(LCUpdaterLogDataAfterTrimming(oneLine, 5, 10).length == 0,
              @"trim single line dropped");
        NSData *earlyNewline = [@"ab\ncdefghij"
            dataUsingEncoding:NSUTF8StringEncoding];
        CHECK(LCUpdaterLogDataAfterTrimming(earlyNewline, 5, 12).length == 0,
              @"trim newline before midpoint dropped");
        // nil existing behaves as empty.
        CHECK(LCUpdaterLogDataAfterTrimming(nil, 5, 25).length == 0,
              @"trim nil existing empty");
        // Incoming line at/over the cap: nothing old survives.
        CHECK(LCUpdaterLogDataAfterTrimming(log, 25, 25).length == 0,
              @"trim incoming at cap drops existing");
        CHECK(LCUpdaterLogDataAfterTrimming(log, 300, 25).length == 0,
              @"trim incoming over cap drops existing");
        // Large incoming: kept + incoming must fit the cap
        // (budget cut, not just oldest-half).
        NSData *budgetKept = LCUpdaterLogDataAfterTrimming(log, 20, 25);
        CHECK(budgetKept.length + 20 <= 25 &&
              [[[NSString alloc] initWithData:budgetKept
                                     encoding:NSUTF8StringEncoding]
                  isEqualToString:@"dddd\n"],
              @"trim large incoming keeps within budget");
        // Non-UTF-8 existing bytes are trimmed by line, not
        // wiped whole.
        const unsigned char raw[] = {
            0xFF, 0xFE, 'a', '\n', 'b', 'b', 'b', 'b', '\n',
            'c', 'c', 'c', 'c', '\n', 'd', 'd', 'd', 'd', '\n'};
        NSData *binary = [NSData dataWithBytes:raw length:sizeof(raw)];
        NSData *binaryKept =
            LCUpdaterLogDataAfterTrimming(binary, 10, 25);
        CHECK(binaryKept.length == 5 &&
              [[[NSString alloc] initWithData:binaryKept
                                     encoding:NSUTF8StringEncoding]
                  isEqualToString:@"dddd\n"],
              @"trim non-utf8 existing keeps newest lines");
        if (failures) {
            NSLog(@"%d failures", failures);
            return 1;
        }
        NSLog(@"all log policy tests passed");
        return 0;
    }
}
