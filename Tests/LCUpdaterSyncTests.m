// LCAppUpdater — host tests for sync crypto and payload merge (#35).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import "LCUpdaterSyncCrypto.h"
#import "LCUpdaterSyncPayload.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { NSLog(@"FAIL: %s", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

static NSString *const kSyncTestPassword = @"Tr7!qmzX9#Lp";
static const long long kSyncTestNow = 1700000000LL;

static NSDictionary *Entry(NSString *kind, NSString *entryID, long long updatedAt,
                           NSString *deviceID, id value) {
    return @{
        @"kind" : kind,
        @"id" : entryID,
        @"updatedAt" : @(updatedAt),
        @"deviceId" : deviceID,
        @"value" : value,
    };
}

static NSDictionary *Tombstone(NSString *kind, NSString *entryID, long long updatedAt,
                               NSString *deviceID) {
    return @{
        @"kind" : kind,
        @"id" : entryID,
        @"updatedAt" : @(updatedAt),
        @"deviceId" : deviceID,
        @"deleted" : @YES,
    };
}

static NSDictionary *FindEntry(NSArray *entries, NSString *kind, NSString *entryID) {
    for (NSDictionary *entry in entries) {
        if ([entry[@"kind"] isEqualToString:kind] &&
            [entry[@"id"] isEqualToString:entryID]) {
            return entry;
        }
    }
    return nil;
}

static NSDictionary *FlippedField(NSDictionary *envelope, NSString *field) {
    NSMutableDictionary *copy = [envelope mutableCopy];
    NSMutableData *data = [[[NSData alloc]
        initWithBase64EncodedString:envelope[field] options:0] mutableCopy];
    ((unsigned char *)data.mutableBytes)[0] ^= 0x01;
    copy[field] = [data base64EncodedStringWithOptions:0];
    return copy;
}

static void TestPasswordStrength(void) {
    LCUpdaterSyncPasswordAssessment *strong =
        LCUpdaterSyncAssessPassword(kSyncTestPassword);
    CHECK(strong.isAcceptable, "12 chars 4 classes acceptable");
    CHECK(strong.issues == LCUpdaterSyncPasswordIssueNone, "strong has no issues");
    CHECK(strong.score >= 50, "acceptable score at least 50");

    CHECK(LCUpdaterSyncAssessPassword(@"Tr7qmzX9Lpkw").isAcceptable,
          "12 chars 3 classes acceptable");
    CHECK(LCUpdaterSyncAssessPassword(@"correct horse battery staple").isAcceptable,
          "16+ passphrase single class acceptable");

    LCUpdaterSyncPasswordAssessment *shortPw = LCUpdaterSyncAssessPassword(@"Tr7!qmzX");
    CHECK(!shortPw.isAcceptable &&
              (shortPw.issues & LCUpdaterSyncPasswordIssueTooShort),
          "short rejected");
    CHECK([shortPw.issueCodes containsObject:@"tooShort"], "short issue code");

    LCUpdaterSyncPasswordAssessment *twoClasses =
        LCUpdaterSyncAssessPassword(@"qmzxtrplw9k7");
    CHECK(!twoClasses.isAcceptable &&
              (twoClasses.issues & LCUpdaterSyncPasswordIssueInsufficientClasses),
          "12 chars 2 classes rejected");

    LCUpdaterSyncPasswordAssessment *digits =
        LCUpdaterSyncAssessPassword(@"7392018465739201");
    CHECK(!digits.isAcceptable &&
              (digits.issues & LCUpdaterSyncPasswordIssuePureDigits),
          "pure digits rejected even at 16");

    CHECK((LCUpdaterSyncAssessPassword(@"Xk9!abcdQmz7").issues &
           LCUpdaterSyncPasswordIssueSequence) != 0,
          "ascending sequence rejected");
    CHECK((LCUpdaterSyncAssessPassword(@"Xk9!9876Qmz7").issues &
           LCUpdaterSyncPasswordIssueSequence) != 0,
          "descending sequence rejected");
    CHECK((LCUpdaterSyncAssessPassword(@"Xk9!qwerQmz7").issues &
           LCUpdaterSyncPasswordIssueSequence) != 0,
          "keyboard sequence rejected");
    CHECK(!LCUpdaterSyncAssessPassword(@"Xk9!abcdQmz7").isAcceptable,
          "sequence password not acceptable");

    CHECK((LCUpdaterSyncAssessPassword(@"Tr7!qqqqX9#Lp").issues &
           LCUpdaterSyncPasswordIssueRepeated) != 0,
          "repeated character run rejected");
    CHECK((LCUpdaterSyncAssessPassword(@"Tr7!qmzXTr7!qmzX").issues &
           LCUpdaterSyncPasswordIssueRepeated) != 0,
          "tiled repeat rejected");

    CHECK((LCUpdaterSyncAssessPassword(@"Password123!").issues &
           LCUpdaterSyncPasswordIssueCommonPassword) != 0,
          "common password with suffix rejected");
    CHECK((LCUpdaterSyncAssessPassword(@"P@ssw0rd123!").issues &
           LCUpdaterSyncPasswordIssueCommonPassword) != 0,
          "leet common password rejected");
    CHECK(!LCUpdaterSyncAssessPassword(@"Password123!").isAcceptable,
          "common password not acceptable");

    LCUpdaterSyncPasswordAssessment *empty = LCUpdaterSyncAssessPassword(nil);
    CHECK(!empty.isAcceptable && empty.score == 0, "nil password rejected");
    CHECK(strong.score > shortPw.score, "strong scores above weak");
    CHECK(shortPw.score <= 49, "rejected score at most 49");
}

static void TestCrypto(void) {
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)kSyncTestNow];
    NSData *plaintext = [@"{\"v\":1,\"entries\":[]}"
        dataUsingEncoding:NSUTF8StringEncoding];
    NSError *error = nil;
    NSDictionary *envelope = LCUpdaterSyncEncryptDataWithIterations(
        plaintext, kSyncTestPassword, @"iPhone", date,
        LCUpdaterSyncMinPBKDF2Iterations, &error);
    CHECK(envelope != nil, "encrypt succeeds");
    CHECK(error == nil, "encrypt no error");

    NSSet *expectedKeys = [NSSet setWithArray:@[
        @"v", @"kdf", @"iter", @"salt", @"iv", @"data", @"mac", @"updatedAt",
        @"device",
    ]];
    CHECK([[NSSet setWithArray:envelope.allKeys] isEqualToSet:expectedKeys],
          "envelope exact keys");
    CHECK([envelope[@"v"] integerValue] == 1, "envelope version");
    CHECK([envelope[@"kdf"] isEqualToString:@"PBKDF2-HMAC-SHA256"], "envelope kdf");
    CHECK([envelope[@"iter"] unsignedIntegerValue] ==
              LCUpdaterSyncMinPBKDF2Iterations,
          "envelope iter");
    CHECK([envelope[@"updatedAt"] longLongValue] == kSyncTestNow, "envelope updatedAt");
    CHECK([envelope[@"device"] isEqualToString:@"iPhone"], "envelope device");
    NSData *salt = [[NSData alloc] initWithBase64EncodedString:envelope[@"salt"]
                                                        options:0];
    NSData *iv = [[NSData alloc] initWithBase64EncodedString:envelope[@"iv"]
                                                      options:0];
    NSData *mac = [[NSData alloc] initWithBase64EncodedString:envelope[@"mac"]
                                                       options:0];
    NSData *data = [[NSData alloc] initWithBase64EncodedString:envelope[@"data"]
                                                        options:0];
    CHECK(salt.length == 16, "salt 16 bytes");
    CHECK(iv.length == 16, "iv 16 bytes");
    CHECK(mac.length == 32, "mac 32 bytes");
    CHECK(data.length > 0 && data.length % 16 == 0, "ciphertext block aligned");
    CHECK(LCUpdaterSyncValidateEnvelope(envelope, NULL), "envelope validates");

    NSData *decrypted = LCUpdaterSyncDecryptEnvelope(envelope, kSyncTestPassword, &error);
    CHECK([decrypted isEqualToData:plaintext], "crypto roundtrip");

    NSDictionary *emptyEnvelope = LCUpdaterSyncEncryptDataWithIterations(
        [NSData data], kSyncTestPassword, @"iPhone", date,
        LCUpdaterSyncMinPBKDF2Iterations, NULL);
    CHECK([LCUpdaterSyncDecryptEnvelope(emptyEnvelope, kSyncTestPassword, NULL)
              isEqualToData:[NSData data]],
          "empty plaintext roundtrip");

    NSDictionary *second = LCUpdaterSyncEncryptDataWithIterations(
        plaintext, kSyncTestPassword, @"iPhone", date,
        LCUpdaterSyncMinPBKDF2Iterations, NULL);
    CHECK(![second[@"salt"] isEqualToString:envelope[@"salt"]],
          "fresh salt per envelope");
    CHECK(![second[@"iv"] isEqualToString:envelope[@"iv"]],
          "fresh iv per envelope");
    CHECK(![second[@"data"] isEqualToString:envelope[@"data"]],
          "ciphertext differs per envelope");

    // Tampering with any authenticated field fails the MAC.
    NSArray *tamperedFields = @[ @"data", @"mac", @"salt", @"iv" ];
    for (NSString *field in tamperedFields) {
        error = nil;
        NSData *result = LCUpdaterSyncDecryptEnvelope(
            FlippedField(envelope, field), kSyncTestPassword, &error);
        CHECK(result == nil &&
                  error.code == LCUpdaterSyncCryptoErrorAuthenticationFailed,
              ([[NSString stringWithFormat:@"tampered %@ rejected", field]
                  UTF8String]));
    }
    NSMutableDictionary *headerTamper = [envelope mutableCopy];
    headerTamper[@"device"] = @"iPad";
    error = nil;
    CHECK(LCUpdaterSyncDecryptEnvelope(headerTamper, kSyncTestPassword, &error) == nil &&
              error.code == LCUpdaterSyncCryptoErrorAuthenticationFailed,
          "tampered device rejected by MAC");
    headerTamper = [envelope mutableCopy];
    headerTamper[@"updatedAt"] = @(kSyncTestNow + 1);
    CHECK(LCUpdaterSyncDecryptEnvelope(headerTamper, kSyncTestPassword, NULL) == nil,
          "tampered updatedAt rejected by MAC");
    headerTamper = [envelope mutableCopy];
    headerTamper[@"iter"] = @(LCUpdaterSyncMinPBKDF2Iterations + 1);
    CHECK(LCUpdaterSyncDecryptEnvelope(headerTamper, kSyncTestPassword, NULL) == nil,
          "tampered iter rejected by MAC");

    error = nil;
    CHECK(LCUpdaterSyncDecryptEnvelope(envelope, @"Qw9#zXk2!mLp8", &error) == nil &&
              error.code == LCUpdaterSyncCryptoErrorAuthenticationFailed,
          "wrong password rejected");

    // Iteration bounds are enforced before derivation, both ways.
    error = nil;
    CHECK(LCUpdaterSyncEncryptDataWithIterations(
              plaintext, kSyncTestPassword, @"iPhone", date,
              LCUpdaterSyncMinPBKDF2Iterations - 1, &error) == nil &&
              error.code == LCUpdaterSyncCryptoErrorInvalidIterations,
          "encrypt iter below min rejected");
    error = nil;
    CHECK(LCUpdaterSyncEncryptDataWithIterations(
              plaintext, kSyncTestPassword, @"iPhone", date,
              LCUpdaterSyncMaxPBKDF2Iterations + 1, &error) == nil &&
              error.code == LCUpdaterSyncCryptoErrorInvalidIterations,
          "encrypt iter above max rejected");
    NSMutableDictionary *iterTamper = [envelope mutableCopy];
    iterTamper[@"iter"] = @(LCUpdaterSyncMinPBKDF2Iterations - 1);
    error = nil;
    CHECK(LCUpdaterSyncDecryptEnvelope(iterTamper, kSyncTestPassword, &error) == nil &&
              error.code == LCUpdaterSyncCryptoErrorInvalidIterations,
          "decrypt iter below min rejected");
    iterTamper[@"iter"] = @(LCUpdaterSyncMaxPBKDF2Iterations + 1);
    error = nil;
    CHECK(LCUpdaterSyncDecryptEnvelope(iterTamper, kSyncTestPassword, &error) == nil &&
              error.code == LCUpdaterSyncCryptoErrorInvalidIterations,
          "decrypt iter above max rejected");

    error = nil;
    CHECK(LCUpdaterSyncEncryptDataWithIterations(
              plaintext, @"Password123!", @"iPhone", date,
              LCUpdaterSyncMinPBKDF2Iterations, &error) == nil &&
              error.code == LCUpdaterSyncCryptoErrorWeakPassword,
          "weak password cannot encrypt");

    NSMutableDictionary *invalid = [envelope mutableCopy];
    invalid[@"extra"] = @1;
    CHECK(!LCUpdaterSyncValidateEnvelope(invalid, NULL),
          "extra envelope key rejected");
    invalid = [envelope mutableCopy];
    [invalid removeObjectForKey:@"mac"];
    CHECK(!LCUpdaterSyncValidateEnvelope(invalid, NULL),
          "missing envelope key rejected");
    invalid = [envelope mutableCopy];
    invalid[@"salt"] = @"!!!not-base64!!!";
    CHECK(!LCUpdaterSyncValidateEnvelope(invalid, NULL),
          "non-canonical base64 rejected");
    invalid = [envelope mutableCopy];
    invalid[@"v"] = @2;
    error = nil;
    CHECK(!LCUpdaterSyncValidateEnvelope(invalid, &error) &&
              error.code == LCUpdaterSyncCryptoErrorUnsupportedVersion,
          "unsupported version rejected");
    invalid = [envelope mutableCopy];
    invalid[@"kdf"] = @"scrypt";
    CHECK(!LCUpdaterSyncValidateEnvelope(invalid, NULL), "wrong kdf rejected");

    NSMutableData *oversized =
        [NSMutableData dataWithLength:LCUpdaterSyncMaxPlaintextLength + 1];
    error = nil;
    CHECK(LCUpdaterSyncEncryptDataWithIterations(
              oversized, kSyncTestPassword, @"iPhone", date,
              LCUpdaterSyncMinPBKDF2Iterations, &error) == nil &&
              error.code == LCUpdaterSyncCryptoErrorPayloadTooLarge,
          "oversized plaintext rejected");

    // Default iteration count (one full-strength derivation).
    NSDictionary *defaultEnvelope =
        LCUpdaterSyncEncryptData(plaintext, kSyncTestPassword, @"iPhone", date, NULL);
    CHECK([defaultEnvelope[@"iter"] unsignedIntegerValue] == 600000,
          "default iter is 600k");
    CHECK(LCUpdaterSyncDefaultPBKDF2Iterations == 600000, "default iter constant");
}

static void TestMerge(void) {
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)kSyncTestNow];
    NSDictionary *localOld = Entry(@"source", @"s1", kSyncTestNow - 200, @"device-a",
                                   @{@"url" : @"https://old.example"});
    NSDictionary *remoteNew = Entry(@"source", @"s1", kSyncTestNow - 100, @"device-b",
                                    @{@"url" : @"https://new.example"});
    LCUpdaterSyncMergeResult *result =
        LCUpdaterSyncMergeEntries(@[ localOld ], @[ remoteNew ], now);
    NSDictionary *winner = FindEntry(result.entries, @"source", @"s1");
    CHECK([winner[@"value"][@"url"] isEqualToString:@"https://new.example"],
          "newer remote wins LWW");
    CHECK(!result.clockClamped && result.droppedEntryCount == 0,
          "clean merge flags");

    result = LCUpdaterSyncMergeEntries(@[ remoteNew ], @[ localOld ], now);
    winner = FindEntry(result.entries, @"source", @"s1");
    CHECK([winner[@"value"][@"url"] isEqualToString:@"https://new.example"],
          "older remote loses LWW");

    // Same timestamp: greater deviceId wins from either side.
    NSDictionary *tieA = Entry(@"follow", @"f1", kSyncTestNow - 100, @"device-a", @YES);
    NSDictionary *tieB = Entry(@"follow", @"f1", kSyncTestNow - 100, @"device-b", @NO);
    result = LCUpdaterSyncMergeEntries(@[ tieA ], @[ tieB ], now);
    CHECK([FindEntry(result.entries, @"follow", @"f1")[@"deviceId"]
              isEqualToString:@"device-b"],
          "tie broken by deviceId");
    result = LCUpdaterSyncMergeEntries(@[ tieB ], @[ tieA ], now);
    CHECK([FindEntry(result.entries, @"follow", @"f1")[@"deviceId"]
              isEqualToString:@"device-b"],
          "tie break converges from either side");

    // Same device, same second, different value: order-independent.
    NSDictionary *sameA = Entry(@"uiPrefs", @"p1", kSyncTestNow - 100, @"device-a",
                                @{@"theme" : @"dark"});
    NSDictionary *sameB = Entry(@"uiPrefs", @"p1", kSyncTestNow - 100, @"device-a",
                                @{@"theme" : @"light"});
    NSArray *forward =
        LCUpdaterSyncMergeEntries(@[ sameA ], @[ sameB ], now).entries;
    NSArray *reverse =
        LCUpdaterSyncMergeEntries(@[ sameB ], @[ sameA ], now).entries;
    CHECK([forward isEqualToArray:reverse],
          "same-device tie converges regardless of order");

    // Tombstones.
    NSDictionary *live = Entry(@"source", @"s2", kSyncTestNow - 200, @"device-a",
                               @{@"url" : @"https://x.example"});
    NSDictionary *deletedNewer =
        Tombstone(@"source", @"s2", kSyncTestNow - 100, @"device-b");
    result = LCUpdaterSyncMergeEntries(@[ live ], @[ deletedNewer ], now);
    winner = FindEntry(result.entries, @"source", @"s2");
    CHECK([winner[@"deleted"] boolValue] && winner[@"value"] == nil,
          "newer tombstone wins and carries no value");

    NSDictionary *deletedOlder =
        Tombstone(@"source", @"s2", kSyncTestNow - 300, @"device-b");
    result = LCUpdaterSyncMergeEntries(@[ live ], @[ deletedOlder ], now);
    winner = FindEntry(result.entries, @"source", @"s2");
    CHECK(winner[@"deleted"] == nil && winner[@"value"] != nil,
          "older tombstone loses to live entry");

    long long day = 24 * 60 * 60;
    NSDictionary *expiredTombstone =
        Tombstone(@"source", @"s3", kSyncTestNow - 91 * day, @"device-b");
    NSDictionary *ancientLive = Entry(@"source", @"s3", kSyncTestNow - 100 * day,
                                      @"device-a", @{@"url" : @"https://y.example"});
    result = LCUpdaterSyncMergeEntries(@[ ancientLive ], @[ expiredTombstone ], now);
    CHECK(result.entries.count == 0 && result.prunedTombstoneCount == 1,
          "expired tombstone pruned without resurrecting older live entry");

    NSDictionary *recentTombstone =
        Tombstone(@"source", @"s4", kSyncTestNow - 89 * day, @"device-b");
    result = LCUpdaterSyncMergeEntries(nil, @[ recentTombstone ], now);
    CHECK(result.entries.count == 1 && result.prunedTombstoneCount == 0,
          "tombstone inside 90 days kept");

    // Clock clamp: remote only.
    NSDictionary *futureRemote = Entry(@"repo", @"r1", kSyncTestNow + 48 * 60 * 60,
                                       @"device-b", @{@"url" : @"https://z.example"});
    result = LCUpdaterSyncMergeEntries(nil, @[ futureRemote ], now);
    winner = FindEntry(result.entries, @"repo", @"r1");
    CHECK(result.clockClamped && result.clampedEntryCount == 1,
          "remote clock clamp flagged");
    CHECK([winner[@"updatedAt"] longLongValue] == kSyncTestNow + 24 * 60 * 60,
          "remote timestamp clamped to now+24h");

    NSDictionary *nearFuture = Entry(@"repo", @"r2", kSyncTestNow + 12 * 60 * 60,
                                     @"device-b", @{@"url" : @"https://z.example"});
    result = LCUpdaterSyncMergeEntries(nil, @[ nearFuture ], now);
    CHECK(!result.clockClamped, "remote inside skew bound not clamped");

    result = LCUpdaterSyncMergeEntries(@[ futureRemote ], nil, now);
    winner = FindEntry(result.entries, @"repo", @"r1");
    CHECK(!result.clockClamped &&
              [winner[@"updatedAt"] longLongValue] == kSyncTestNow + 48 * 60 * 60,
          "local timestamp not clamped");

    // Invalid entries dropped and counted; output sorted by kind/id.
    NSDictionary *invalid = Entry(@"unknownKind", @"x", kSyncTestNow, @"device-a", @1);
    NSDictionary *orderEntry = Entry(@"order", @"o1", kSyncTestNow - 10, @"device-a",
                                     @[ @"s1", @"s2" ]);
    result = LCUpdaterSyncMergeEntries(@[ invalid, orderEntry, localOld ], nil, now);
    CHECK(result.droppedEntryCount == 1 && result.entries.count == 2,
          "invalid entry dropped and counted");
    CHECK([result.entries[0][@"kind"] isEqualToString:@"order"] &&
              [result.entries[1][@"kind"] isEqualToString:@"source"],
          "merged entries sorted by kind then id");
}

static void TestSanitize(void) {
    NSDictionary *dirty = @{
        @"kind" : @"source",
        @"id" : @"s1",
        @"updatedAt" : @(kSyncTestNow - 100),
        @"deviceId" : @"device-a",
        @"token" : @"top-level-secret",
        @"value" : @{
            @"url" : @"https://example.com",
            @"accessToken" : @"secret",
            @"apiKey" : @"secret",
            @"nested" : @{
                @"udid" : @"secret",
                @"unlockCode" : @"secret",
                @"keep" : @"yes",
            },
            @"list" : @[ @{@"github_token" : @"secret", @"name" : @"kept"} ],
        },
    };
    NSDictionary *clean = LCUpdaterSyncSanitizedEntry(dirty);
    CHECK(clean != nil, "dirty entry sanitizes");
    CHECK(clean[@"token"] == nil, "unknown top-level key stripped");
    CHECK(clean[@"value"][@"accessToken"] == nil, "nested token stripped");
    CHECK(clean[@"value"][@"apiKey"] == nil,
          "apiKey stripped outside translation");
    CHECK(clean[@"value"][@"nested"][@"udid"] == nil, "udid stripped");
    CHECK(clean[@"value"][@"nested"][@"unlockCode"] == nil, "unlock stripped");
    CHECK([clean[@"value"][@"nested"][@"keep"] isEqualToString:@"yes"],
          "innocent nested key kept");
    CHECK(clean[@"value"][@"list"][0][@"github_token"] == nil &&
              [clean[@"value"][@"list"][0][@"name"] isEqualToString:@"kept"],
          "token inside array dictionary stripped");
    CHECK([clean[@"value"][@"url"] isEqualToString:@"https://example.com"],
          "innocent value kept");

    NSDictionary *translation = Entry(
        @"translation", @"t1", kSyncTestNow - 100, @"device-a",
        @{@"apiKey" : @"sk-live", @"api_key" : @"sk-live-2",
          @"accessToken" : @"secret", @"provider" : @"example"});
    clean = LCUpdaterSyncSanitizedEntry(translation);
    CHECK([clean[@"value"][@"apiKey"] isEqualToString:@"sk-live"],
          "translation apiKey kept");
    CHECK([clean[@"value"][@"api_key"] isEqualToString:@"sk-live-2"],
          "translation api_key kept");
    CHECK(clean[@"value"][@"accessToken"] == nil,
          "token still stripped inside translation");

    for (NSString *kind in @[
             @"source", @"repo", @"tweakSource", @"binding", @"follow",
             @"ignored", @"order", @"translation", @"uiPrefs",
             @"disabledSources",
         ]) {
        CHECK(LCUpdaterSyncSanitizedEntry(
                  Entry(kind, @"i1", kSyncTestNow, @"device-a", @1)) != nil,
              ([[NSString stringWithFormat:@"kind %@ allowed", kind] UTF8String]));
    }
    CHECK(LCUpdaterSyncSanitizedEntry(
              Entry(@"keychain", @"i1", kSyncTestNow, @"device-a", @1)) == nil,
          "unknown kind rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(nil) == nil, "nil entry rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(@"source", @"", kSyncTestNow, @"device-a",
                                            @1)) == nil,
          "empty id rejected");
    NSString *longID = [@"" stringByPaddingToLength:LCUpdaterSyncMaxEntryIDLength + 1
                                         withString:@"x"
                                    startingAtIndex:0];
    CHECK(LCUpdaterSyncSanitizedEntry(
              Entry(@"source", longID, kSyncTestNow, @"device-a", @1)) == nil,
          "oversized id rejected");

    NSString *longString =
        [@"" stringByPaddingToLength:LCUpdaterSyncMaxStringLength + 1
                          withString:@"x"
                     startingAtIndex:0];
    CHECK(LCUpdaterSyncSanitizedEntry(
              Entry(@"source", @"s1", kSyncTestNow, @"device-a", longString)) == nil,
          "oversized string value rejected");

    NSMutableDictionary *deep = [NSMutableDictionary dictionary];
    NSMutableDictionary *cursor = deep;
    for (NSUInteger i = 0; i < LCUpdaterSyncMaxValueDepth + 4; i++) {
        NSMutableDictionary *next = [NSMutableDictionary dictionary];
        cursor[@"next"] = next;
        cursor = next;
    }
    CHECK(LCUpdaterSyncSanitizedEntry(
              Entry(@"source", @"s1", kSyncTestNow, @"device-a", deep)) == nil,
          "over-deep value rejected");

    CHECK(LCUpdaterSyncSanitizedEntry(
              Entry(@"source", @"s1", kSyncTestNow, @"device-a", [NSDate date])) == nil,
          "non-JSON value rejected");
    NSDictionary *nullValue = LCUpdaterSyncSanitizedEntry(
        Entry(@"uiPrefs", @"p1", kSyncTestNow, @"device-a", [NSNull null]));
    CHECK(nullValue != nil && nullValue[@"value"] == [NSNull null],
          "null value kept");

    NSMutableDictionary *noValue =
        [Entry(@"source", @"s1", kSyncTestNow, @"device-a", @1) mutableCopy];
    [noValue removeObjectForKey:@"value"];
    CHECK(LCUpdaterSyncSanitizedEntry(noValue) == nil,
          "live entry without value rejected");

    NSMutableDictionary *tombstoneWithValue =
        [Tombstone(@"source", @"s1", kSyncTestNow, @"device-a") mutableCopy];
    tombstoneWithValue[@"value"] = @{@"accessToken" : @"secret"};
    clean = LCUpdaterSyncSanitizedEntry(tombstoneWithValue);
    CHECK(clean != nil && clean[@"value"] == nil &&
              [clean[@"deleted"] boolValue],
          "tombstone value dropped");

    NSMutableDictionary *notDeleted =
        [Entry(@"source", @"s1", kSyncTestNow, @"device-a", @1) mutableCopy];
    notDeleted[@"deleted"] = @NO;
    clean = LCUpdaterSyncSanitizedEntry(notDeleted);
    CHECK(clean != nil && clean[@"deleted"] == nil,
          "deleted false normalized away");
}

static void TestPayloadDictionary(void) {
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)kSyncTestNow];
    NSArray *entries = @[
        Entry(@"source", @"s1", kSyncTestNow - 100, @"device-a",
              @{@"url" : @"https://example.com"}),
        Tombstone(@"source", @"s2", kSyncTestNow - 50, @"device-a"),
    ];
    NSDictionary *payload =
        LCUpdaterSyncPayloadDictionary(entries, @"device-a", now);
    CHECK(payload != nil, "payload dictionary built");
    CHECK([payload[@"v"] integerValue] == 1 &&
              [payload[@"deviceId"] isEqualToString:@"device-a"] &&
              [payload[@"updatedAt"] longLongValue] == kSyncTestNow &&
              [payload[@"entries"] count] == 2,
          "payload dictionary fields");
    CHECK([NSJSONSerialization isValidJSONObject:payload],
          "payload is JSON serializable");

    NSError *error = nil;
    LCUpdaterSyncMergeResult *parsed =
        LCUpdaterSyncParsePayloadDictionary(payload, now, &error);
    CHECK(parsed != nil && parsed.entries.count == 2, "payload parses back");
    CHECK(FindEntry(parsed.entries, @"source", @"s1") != nil &&
              FindEntry(parsed.entries, @"source", @"s2") != nil,
          "parsed entries present");

    NSMutableDictionary *badVersion = [payload mutableCopy];
    badVersion[@"v"] = @2;
    error = nil;
    CHECK(LCUpdaterSyncParsePayloadDictionary(badVersion, now, &error) == nil &&
              error.code == LCUpdaterSyncPayloadErrorInvalidPayload,
          "payload bad version rejected");
    CHECK(LCUpdaterSyncParsePayloadDictionary(nil, now, NULL) == nil,
          "nil payload rejected");
    CHECK(LCUpdaterSyncPayloadDictionary(entries, @"", now) == nil,
          "payload empty device rejected");

    NSMutableArray *tooMany = [NSMutableArray array];
    for (NSUInteger i = 0; i <= LCUpdaterSyncMaxEntries; i++) {
        [tooMany addObject:entries[0]];
    }
    NSMutableDictionary *oversized = [payload mutableCopy];
    oversized[@"entries"] = tooMany;
    error = nil;
    CHECK(LCUpdaterSyncParsePayloadDictionary(oversized, now, &error) == nil &&
              error.code == LCUpdaterSyncPayloadErrorTooManyEntries,
          "payload over entry cap rejected");
}

int main(void) {
    @autoreleasepool {
        TestPasswordStrength();
        TestCrypto();
        TestMerge();
        TestSanitize();
        TestPayloadDictionary();
        if (failures) {
            NSLog(@"%d sync test(s) failed", failures);
            return 1;
        }
        NSLog(@"Sync tests passed");
        return 0;
    }
}
