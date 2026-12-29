// LCAppUpdater — host tests for sync crypto and payload merge (#35).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <limits.h>
#include <stdio.h>
#import "LCUpdaterSyncCrypto.h"
#import "LCUpdaterSyncPayload.h"
#import "LCUpdaterGistSync.h"

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// Encrypts `plaintext` into a JSON-compatible envelope dictionary:
///   { v: 1, kdf: "PBKDF2-HMAC-SHA256", iter: 600000,
///     salt: <base64 16 bytes>, iv: <base64 16 bytes>,
///     data: <base64 ciphertext>, mac: <base64 32 bytes>,
///     updatedAt: <epoch seconds>, device: <string> }
/// A fresh random salt and IV are generated per call. 64 bytes are
/// derived with PBKDF2-HMAC-SHA256 and split into independent
/// encryption and MAC keys. The MAC covers every header field
/// (v, kdf, iter, salt, iv, updatedAt, device) and the ciphertext,
/// length-prefixed so field boundaries cannot be shifted.
/// The password must satisfy LCUpdaterSyncAssessPassword.
static NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncEncryptData(
    NSData *plaintext, NSString *password, NSString *device, NSDate *updatedAt,
    NSError *_Nullable *_Nullable error) {
    return LCUpdaterSyncEncryptDataWithIterations(
        plaintext, password, device, updatedAt,
        LCUpdaterSyncDefaultPBKDF2Iterations, error);
}

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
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
    for (NSString *variant in @[
             @"Password2026!", @"P@ssw0rd!2026", @"2026Password!",
             @"Summer2026!", @"!2026Summer", @"Dr@g0n2026#",
         ]) {
        CHECK((LCUpdaterSyncAssessPassword(variant).issues &
               LCUpdaterSyncPasswordIssueCommonPassword) != 0,
              ([[NSString stringWithFormat:@"decorated common %@ rejected",
                                           variant] UTF8String]));
    }
    NSString *tooLong = [@"" stringByPaddingToLength:2000
                                          withString:@"xK9!"
                                     startingAtIndex:0];
    LCUpdaterSyncPasswordAssessment *longPw =
        LCUpdaterSyncAssessPassword(tooLong);
    CHECK(!longPw.isAcceptable &&
              longPw.issues == LCUpdaterSyncPasswordIssueTooLong,
          "over-long password rejected early");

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

    // Key-based API: derive once, encrypt/decrypt with the key.
    NSData *keySalt = [[NSData alloc]
        initWithBase64EncodedString:envelope[@"salt"] options:0];
    NSData *keyData = LCUpdaterSyncDeriveKeyData(
        kSyncTestPassword, keySalt, LCUpdaterSyncMinPBKDF2Iterations, NULL);
    CHECK(keyData.length == 64, "derived key is 64 bytes");
    NSDictionary *keyEnvelope = LCUpdaterSyncEncryptDataWithKeyData(
        plaintext, keyData, keySalt, LCUpdaterSyncMinPBKDF2Iterations,
        @"device", date, NULL);
    CHECK(keyEnvelope != nil, "key encrypt succeeds");
    CHECK([LCUpdaterSyncDecryptEnvelopeWithKeyData(
               keyEnvelope, keyData, keySalt,
               LCUpdaterSyncMinPBKDF2Iterations, NULL)
              isEqualToData:plaintext],
          "key roundtrip");
    CHECK([LCUpdaterSyncDecryptEnvelope(keyEnvelope, kSyncTestPassword, NULL)
              isEqualToData:plaintext],
          "key envelope opens with password");
    NSMutableData *wrongSalt = [keySalt mutableCopy];
    ((unsigned char *)wrongSalt.mutableBytes)[0] ^= 0x01;
    error = nil;
    CHECK(LCUpdaterSyncDecryptEnvelopeWithKeyData(
              keyEnvelope, keyData, wrongSalt,
              LCUpdaterSyncMinPBKDF2Iterations, &error) == nil &&
              error.code ==
                  LCUpdaterSyncCryptoErrorAuthenticationFailed,
          "salt mismatch fails as authentication");
    CHECK(LCUpdaterSyncDeriveKeyData(kSyncTestPassword, wrongSalt,
                                     LCUpdaterSyncMinPBKDF2Iterations - 1,
                                     NULL) == nil,
          "derive rejects iter below min");
    CHECK(LCUpdaterSyncEncryptDataWithKeyData(
              plaintext, [NSData data], keySalt,
              LCUpdaterSyncMinPBKDF2Iterations, @"device", date,
              NULL) == nil,
          "key encrypt rejects short key");

    // Default iteration count (one full-strength derivation).
    NSDictionary *defaultEnvelope =
        LCUpdaterSyncEncryptData(plaintext, kSyncTestPassword, @"iPhone", date, NULL);
    CHECK([defaultEnvelope[@"iter"] unsignedIntegerValue] == 600000,
          "default iter is 600k");
    CHECK(LCUpdaterSyncDefaultPBKDF2Iterations == 600000, "default iter constant");
}

static void TestMerge(void) {
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)kSyncTestNow];
    NSDictionary *localOld = Entry(
        @"source", @"s1", kSyncTestNow - 200, @"device-a",
        @{@"url" : @"https://example.com/feed.json", @"name" : @"old"});
    NSDictionary *remoteNew = Entry(
        @"source", @"s1", kSyncTestNow - 100, @"device-b",
        @{@"url" : @"https://example.com/feed.json", @"name" : @"new"});
    NSString *sourceID = LCUpdaterSyncSanitizedEntry(localOld)[@"id"];
    LCUpdaterSyncMergeResult *result =
        LCUpdaterSyncMergeEntries(@[ localOld ], @[ remoteNew ], now);
    NSDictionary *winner = FindEntry(result.entries, @"source", sourceID);
    CHECK([winner[@"value"][@"name"] isEqualToString:@"new"],
          "newer remote wins LWW");
    CHECK(!result.clockClamped && result.droppedEntryCount == 0,
          "clean merge flags");

    result = LCUpdaterSyncMergeEntries(@[ remoteNew ], @[ localOld ], now);
    winner = FindEntry(result.entries, @"source", sourceID);
    CHECK([winner[@"value"][@"name"] isEqualToString:@"new"],
          "older remote loses LWW");

    // Same timestamp: greater deviceId wins from either side.
    NSDictionary *tieA = Entry(@"follow", @"f1", kSyncTestNow - 100, @"device-a",
                               @{@"name" : @"a"});
    NSDictionary *tieB = Entry(@"follow", @"f1", kSyncTestNow - 100, @"device-b",
                               @{@"name" : @"b"});
    result = LCUpdaterSyncMergeEntries(@[ tieA ], @[ tieB ], now);
    CHECK([FindEntry(result.entries, @"follow", @"f1")[@"deviceId"]
              isEqualToString:@"device-b"],
          "tie broken by deviceId");
    result = LCUpdaterSyncMergeEntries(@[ tieB ], @[ tieA ], now);
    CHECK([FindEntry(result.entries, @"follow", @"f1")[@"deviceId"]
              isEqualToString:@"device-b"],
          "tie break converges from either side");

    // Same device, same second, different value: order-independent.
    NSDictionary *sameA = Entry(@"uiPrefs", @"uiPrefs", kSyncTestNow - 100,
                                @"device-a", @{@"language" : @"en"});
    NSDictionary *sameB = Entry(@"uiPrefs", @"uiPrefs", kSyncTestNow - 100,
                                @"device-a", @{@"language" : @"zh"});
    NSArray *forward =
        LCUpdaterSyncMergeEntries(@[ sameA ], @[ sameB ], now).entries;
    NSArray *reverse =
        LCUpdaterSyncMergeEntries(@[ sameB ], @[ sameA ], now).entries;
    CHECK([forward isEqualToArray:reverse],
          "same-device tie converges regardless of order");

    // Tombstones.
    NSDictionary *live = Entry(@"source", @"s2", kSyncTestNow - 200, @"device-a",
                               @{@"url" : @"https://x.example"});
    NSString *liveID = LCUpdaterSyncSanitizedEntry(live)[@"id"];
    NSDictionary *deletedNewer =
        Tombstone(@"source", liveID, kSyncTestNow - 100, @"device-b");
    result = LCUpdaterSyncMergeEntries(@[ live ], @[ deletedNewer ], now);
    winner = FindEntry(result.entries, @"source", liveID);
    CHECK([winner[@"deleted"] boolValue] && winner[@"value"] == nil,
          "newer tombstone wins and carries no value");

    NSDictionary *deletedOlder =
        Tombstone(@"source", liveID, kSyncTestNow - 300, @"device-b");
    result = LCUpdaterSyncMergeEntries(@[ live ], @[ deletedOlder ], now);
    winner = FindEntry(result.entries, @"source", liveID);
    CHECK(winner[@"deleted"] == nil && winner[@"value"] != nil,
          "older tombstone loses to live entry");

    // Same second: tombstone beats live from either side, even
    // against the greater deviceId.
    NSDictionary *liveTie = Entry(@"source", @"s2", kSyncTestNow - 100,
                                  @"device-z", @{@"url" : @"https://x.example"});
    NSDictionary *deletedTie =
        Tombstone(@"source", liveID, kSyncTestNow - 100, @"device-a");
    result = LCUpdaterSyncMergeEntries(@[ liveTie ], @[ deletedTie ], now);
    CHECK(result.entries.count == 1 &&
              [FindEntry(result.entries, @"source", liveID)[@"deleted"]
                  boolValue],
          "same-second tombstone beats live");
    result = LCUpdaterSyncMergeEntries(@[ deletedTie ], @[ liveTie ], now);
    CHECK(result.entries.count == 1 &&
              [FindEntry(result.entries, @"source", liveID)[@"deleted"]
                  boolValue],
          "same-second tombstone wins from either side");

    // Singleton kinds dedupe to the fixed id.
    NSDictionary *translationA = Entry(
        @"translation", @"other-id", kSyncTestNow - 200, @"device-a",
        @{@"provider" : @"openai", @"providers" : @{}});
    NSDictionary *translationB = Entry(
        @"translation", @"translation", kSyncTestNow - 100, @"device-b",
        @{@"provider" : @"deepseek", @"providers" : @{}});
    result = LCUpdaterSyncMergeEntries(@[ translationA ],
                                       @[ translationB ], now);
    CHECK(result.entries.count == 1 &&
              [result.entries[0][@"id"] isEqualToString:@"translation"] &&
              [result.entries[0][@"value"][@"provider"]
                  isEqualToString:@"deepseek"],
          "singleton translation dedupes to fixed id");

    long long day = 24 * 60 * 60;
    NSDictionary *ancientLive = Entry(@"source", @"s3", kSyncTestNow - 400 * day,
                                      @"device-a", @{@"url" : @"https://y.example"});
    NSDictionary *expiredTombstone = Tombstone(
        @"source", LCUpdaterSyncSanitizedEntry(ancientLive)[@"id"],
        kSyncTestNow - 366 * day, @"device-b");
    result = LCUpdaterSyncMergeEntries(@[ ancientLive ], @[ expiredTombstone ], now);
    CHECK(result.entries.count == 0 && result.prunedTombstoneCount == 1,
          "expired tombstone pruned without resurrecting older live entry");

    NSDictionary *recentTombstone =
        Tombstone(@"source", @"s4", kSyncTestNow - 364 * day, @"device-b");
    result = LCUpdaterSyncMergeEntries(nil, @[ recentTombstone ], now);
    CHECK(result.entries.count == 1 && result.prunedTombstoneCount == 0,
          "tombstone inside 365 days kept");
    CHECK(LCUpdaterSyncTombstoneRetention == 365 * day,
          "tombstone retention pinned at 365 days");

    // Clock clamp: remote only.
    NSDictionary *futureRemote = Entry(@"repo", @"r1", kSyncTestNow + 48 * 60 * 60,
                                       @"device-b",
                                       @{@"owner" : @"z", @"repo" : @"r1"});
    result = LCUpdaterSyncMergeEntries(nil, @[ futureRemote ], now);
    winner = FindEntry(result.entries, @"repo", @"z/r1");
    CHECK(result.clockClamped && result.clampedEntryCount == 1,
          "remote clock clamp flagged");
    CHECK([winner[@"updatedAt"] longLongValue] == kSyncTestNow + 60 * 60,
          "remote timestamp clamped to now+1h");
    CHECK(result.clockClampLimit == kSyncTestNow + 60 * 60,
          "merge result carries exact clamp limit for readback");
    CHECK(LCUpdaterSyncMaxClockSkew == 60 * 60,
          "max clock skew pinned at 1 hour");

    NSDictionary *nearFuture = Entry(@"repo", @"r2", kSyncTestNow + 30 * 60,
                                     @"device-b",
                                     @{@"owner" : @"z", @"repo" : @"r2"});
    result = LCUpdaterSyncMergeEntries(nil, @[ nearFuture ], now);
    CHECK(!result.clockClamped, "remote inside skew bound not clamped");

    result = LCUpdaterSyncMergeEntries(@[ futureRemote ], nil, now);
    winner = FindEntry(result.entries, @"repo", @"z/r1");
    CHECK(!result.clockClamped &&
              [winner[@"updatedAt"] longLongValue] == kSyncTestNow + 48 * 60 * 60,
          "local timestamp not clamped");

    // Invalid entries dropped and counted; output sorted by kind/id.
    NSDictionary *invalid = Entry(@"unknownKind", @"x", kSyncTestNow, @"device-a", @1);
    NSDictionary *orderEntry = Entry(@"order", @"order", kSyncTestNow - 10,
                                     @"device-a", @{@"json" : @[ @"s1", @"s2" ]});
    result = LCUpdaterSyncMergeEntries(@[ invalid, orderEntry, localOld ], nil, now);
    CHECK(result.droppedEntryCount == 1 && result.entries.count == 2,
          "invalid entry dropped and counted");
    CHECK([result.entries[0][@"kind"] isEqualToString:@"order"] &&
              [result.entries[1][@"kind"] isEqualToString:@"source"],
          "merged entries sorted by kind then id");
}

static void TestSanitize(void) {
    NSDictionary *dirty = @{
        @"kind" : @"binding",
        @"id" : @"com.example.app",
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

    NSDictionary *authDirty = Entry(
        @"tweakSource", @"t1", kSyncTestNow - 100, @"device-a",
        @{@"kind" : @"direct", @"url" : @"https://example.com/t.dylib", @"author" : @"kept", @"path" : @"kept",
          @"auth" : @"secret", @"bearer" : @"secret",
          @"sessionId" : @"secret", @"jwt" : @"secret",
          @"accessKey" : @"secret", @"pat" : @"secret",
          @"authToken" : @"secret", @"client_secret" : @"secret"});
    clean = LCUpdaterSyncSanitizedEntry(authDirty);
    CHECK(clean != nil && [clean[@"value"][@"author"] isEqualToString:@"kept"] &&
              [clean[@"value"][@"path"] isEqualToString:@"kept"],
          "author/path not stripped by short fragments");
    for (NSString *field in @[
             @"auth", @"bearer", @"sessionId", @"jwt", @"accessKey",
             @"pat", @"authToken", @"client_secret",
         ]) {
        CHECK(clean[@"value"][field] == nil,
              ([[NSString stringWithFormat:@"%@ stripped", field]
                  UTF8String]));
    }

    NSDictionary *translation = Entry(
        @"translation", @"translation", kSyncTestNow - 100, @"device-a",
        @{@"apiKey" : @"sk-live", @"api_key" : @"sk-live-2",
          @"accessToken" : @"secret", @"provider" : @"example",
          @"providers" : @{@"openai" : @{@"api_key" : @"sk-provider"}}});
    clean = LCUpdaterSyncSanitizedEntry(translation);
    CHECK([clean[@"value"][@"apiKey"] isEqualToString:@"sk-live"],
          "translation apiKey kept");
    CHECK(clean[@"value"][@"api_key"] == nil,
          "translation api_key canonicalized away");
    CHECK([clean[@"value"][@"providers"][@"openai"][@"apiKey"]
              isEqualToString:@"sk-provider"],
          "provider api_key canonicalized to apiKey");
    CHECK(clean[@"value"][@"accessToken"] == nil,
          "token still stripped inside translation");

    NSDictionary *validValues = @{
        @"source" : @{@"url" : @"https://example.com"},
        @"repo" : @{@"owner" : @"o", @"repo" : @"r"},
        @"tweakSource" : @{@"kind" : @"direct",
                           @"url" : @"https://example.com/x.dylib"},
        @"binding" : @{@"name" : @"x"},
        @"follow" : @{@"name" : @"x"},
        @"ignored" : @{@"name" : @"x"},
        @"order" : @{@"json" : @[ @"s1" ]},
        @"translation" : @{@"provider" : @"openai",
                           @"providers" : @{}},
        @"uiPrefs" : @{@"language" : @"en"},
        @"disabledSources" : @{@"key" : @"k"},
    };
    for (NSString *kind in validValues) {
        CHECK(LCUpdaterSyncSanitizedEntry(Entry(
                  kind, @"i1", kSyncTestNow, @"device-a",
                  validValues[kind])) != nil,
              ([[NSString stringWithFormat:@"kind %@ allowed", kind] UTF8String]));
    }
    // Per-kind schema: wrong-typed known fields drop the entry.
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"source", @"s1", kSyncTestNow, @"device-a",
              @{@"url" : @42})) == nil,
          "source with numeric url rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"repo", @"o/r", kSyncTestNow, @"device-a",
              @{@"owner" : @"o"})) == nil,
          "repo without name rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"order", @"order", kSyncTestNow, @"device-a",
              @{@"json" : @[ @1 ]})) == nil,
          "order with non-string ids rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"translation", @"translation", kSyncTestNow, @"device-a",
              @{@"provider" : @"openai",
                @"providers" : @{@"openai" : @{@"apiKey" : @42}}})) == nil,
          "translation with numeric apiKey rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"uiPrefs", @"uiPrefs", kSyncTestNow, @"device-a",
              @{@"archiveKeep" : @"3"})) == nil,
          "uiPrefs with string archiveKeep rejected");
    // Empty / partial singleton blobs are not states: applying
    // one would clear the stored layer. Clearing is tombstone.
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"translation", @"translation", kSyncTestNow,
              @"device-a", @{})) == nil,
          "empty translation blob rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"translation", @"translation", kSyncTestNow,
              @"device-a", @{@"enabled" : @YES})) == nil,
          "partial translation blob rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"uiPrefs", @"uiPrefs", kSyncTestNow, @"device-a",
              @{})) == nil,
          "empty uiPrefs blob rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"order", @"order", kSyncTestNow, @"device-a",
              @{})) == nil,
          "empty order blob rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"order", @"order", kSyncTestNow, @"device-a",
              @{@"json" : @[], @"repos" : @[]})) == nil,
          "all-empty order lists rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"binding", @"com.example.app", kSyncTestNow,
              @"device-a", @{})) == nil,
          "empty binding blob rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"tweakSource", @"t1", kSyncTestNow, @"device-a",
              @{@"kind" : @"github"})) == nil,
          "tweakSource without identity rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"tweakSource", @"t1", kSyncTestNow, @"device-a",
              @{@"kind" : @"github", @"x" : @1})) == nil,
          "tweakSource with junk second field rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"tweakSource", @"t1", kSyncTestNow, @"device-a",
              @{@"kind" : @"github", @"repo" : @"o/r"})) != nil,
          "github tweakSource with repo allowed");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"repo", @"../gists", kSyncTestNow, @"device-a",
              @{@"owner" : @"..", @"repo" : @"gists"})) == nil,
          "repo owner traversal rejected");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"repo", @"o/r", kSyncTestNow, @"device-a",
              @{@"owner" : @"o", @"repo" : @"r/../x"})) == nil,
          "repo name traversal rejected");

    // Tweak identity is a Tweaks-relative path: traversal /
    // absolute / empty-component ids drop, and ".disabled"
    // is file state, not identity — both spellings sanitize
    // to the one canonical id.
    for (NSString *badID in @[
             @"../../x.dylib", @"/abs/x.dylib", @"a//b.dylib",
             @"a/./b.dylib", @".hidden/x.dylib", @"..\\x.dylib",
         ]) {
        CHECK(LCUpdaterSyncSanitizedEntry(Entry(
                  @"tweakSource", badID, kSyncTestNow,
                  @"device-a",
                  @{@"kind" : @"direct",
                    @"url" : @"https://example.com/x.dylib"})) ==
                  nil,
              ([[NSString stringWithFormat:
                    @"unsafe tweak id %@ rejected", badID]
                  UTF8String]));
    }
    CHECK([LCUpdaterSyncSanitizedEntry(Entry(
               @"tweakSource", @"Foo.dylib.disabled",
               kSyncTestNow, @"device-a",
               @{@"kind" : @"direct",
                 @"url" : @"https://example.com/x.dylib"}))[@"id"]
              isEqualToString:@"foo.dylib"],
          "disabled tweak id canonicalizes to enabled spelling");
    CHECK([LCUpdaterSyncSanitizedEntry(Entry(
               @"tweakSource", @"global/Foo.framework",
               kSyncTestNow, @"device-a",
               @{@"kind" : @"github", @"repo" : @"o/r"}))[@"id"]
              isEqualToString:@"global/foo.framework"],
          "folder tweak id kept");

    // Bare-credential prefix table matches the log table:
    // gsk_/hf_/xai-/glpat-/npm_/ASIA under an innocent field
    // name strip like sk-/ghp_ do.
    for (NSString *bare in @[
             @"gsk_0123456789abcdef0123",
             @"hf_0123456789abcdef0123",
             @"xai-0123456789abcdef0123",
             @"glpat-0123456789abcdef0123",
             @"npm_0123456789abcdef0123",
             @"ASIA0123456789ABCDEF",
         ]) {
        NSDictionary *entry = LCUpdaterSyncSanitizedEntry(Entry(
            @"tweakSource", @"t1", kSyncTestNow, @"device-a",
            @{@"kind" : @"direct",
              @"url" : @"https://example.com/x.dylib",
              @"note" : bare}));
        CHECK(entry != nil && entry[@"value"][@"note"] == nil,
              ([[NSString stringWithFormat:
                    @"bare credential %@ stripped", bare]
                  UTF8String]));
    }

    // Config-backup tweak registry sanitizer (export and
    // restore share it): ordinary source URLs pass, a
    // credential-bearing URL drops its entry whole, unknown
    // credential fields strip, unsafe registry paths drop,
    // ".disabled" conflict keys keep their spelling.
    {
        NSUInteger dropped = 0;
        NSDictionary *registry = @{
            @"Foo.dylib" : @{@"kind" : @"direct",
                             @"url" : @"https://example.com/f.dylib"},
            @"Bar.dylib.disabled" : @{
                @"kind" : @"github", @"repo" : @"o/r",
                @"note" : @"gsk_0123456789abcdef0123",
                @"future" : @"kept",
            },
            @"Baz.dylib" : @{
                @"kind" : @"direct",
                @"url" : @"https://example.com/b.dylib?token=abc123",
            },
            @"../evil.dylib" : @{@"kind" : @"direct",
                                 @"url" : @"https://example.com/e.dylib"},
            @"Qux.dylib" : @{@"kind" : @"future-kind",
                             @"url" : @"https://example.com/q.dylib"},
        };
        NSDictionary *cleanRegistry =
            LCUpdaterSanitizedTweakSources(registry, &dropped);
        CHECK([cleanRegistry[@"Foo.dylib"][@"url"]
                  isEqualToString:
                      @"https://example.com/f.dylib"],
              "backup sanitizer keeps ordinary source URL");
        CHECK(cleanRegistry[@"Bar.dylib.disabled"] != nil &&
                  cleanRegistry[@"Bar.dylib.disabled"][@"note"] ==
                      nil &&
                  [cleanRegistry[@"Bar.dylib.disabled"][@"future"]
                      isEqualToString:@"kept"],
              "backup sanitizer strips bare credential, keeps "
              "disabled spelling and innocent fields");
        CHECK(cleanRegistry[@"Baz.dylib"] == nil &&
                  cleanRegistry[@"../evil.dylib"] == nil &&
                  cleanRegistry[@"Qux.dylib"] == nil &&
                  dropped == 3,
              "backup sanitizer drops credential URL, unsafe "
              "path, unknown kind and counts them");
        CHECK(LCUpdaterSanitizedTweakSources(@"junk", NULL)
                  .count == 0,
              "backup sanitizer non-dictionary is empty");
    }

    // URL-embedded credentials fail the entry closed, in any
    // string field: userinfo (any scheme), sensitive query or
    // fragment parameters, percent-encoded parameter names and
    // presigned-URL signatures included.
    for (NSString *url in @[
             @"https://user:pass@example.com/feed.json",
             @"https://token@example.com/feed.json",
             @"ftp://user:pass@example.com/feed.json",
             @"//user:pass@example.com/feed.json",
             @" https://user:pass@example.com/feed.json",
             @"https://example.com/feed.json?access_token=secret",
             @"https://example.com/feed.json?api%6bey=secret",
             @"https://example.com/feed.json?api%256bey=secret",
             @"https://example.com/feed.json#access_token=secret",
             @"https://example.com/feed.json?X-Amz-Signature=secret",
             @"https://example.com/feed.json?key=secret",
             @"https://example.com/feed.json?code=secret",
             @"https://example.com/feed.json?token=secret;page=2",
         ]) {
        CHECK(LCUpdaterSyncSanitizedEntry(Entry(
                  @"source", @"s1", kSyncTestNow, @"device-a",
                  @{@"url" : url})) == nil,
              ([[NSString stringWithFormat:
                    @"credential URL rejected: %@", url] UTF8String]));
    }
    for (NSString *url in @[
             @"https://example.com/feed.json",
             @"https://example.com/feed.json?author=me&page=2",
             @"https://example.com/auth/feed.json",
             @"https://example.com/feed.json?monkey=1",
         ]) {
        CHECK(LCUpdaterSyncSanitizedEntry(Entry(
                  @"source", @"s1", kSyncTestNow, @"device-a",
                  @{@"url" : url})) != nil,
              ([[NSString stringWithFormat:
                    @"innocent URL allowed: %@", url] UTF8String]));
    }
    // The one chosen credential may ride a translation baseURL.
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"translation", @"translation", kSyncTestNow,
              @"device-a",
              @{@"provider" : @"custom", @"providers" : @{},
                @"baseURL" :
                    @"https://api.example.com/v1?apiKey=sk-live"})) != nil,
          "translation baseURL apiKey parameter allowed");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"translation", @"translation", kSyncTestNow,
              @"device-a",
              @{@"provider" : @"custom", @"providers" : @{},
                @"baseURL" :
                    @"https://user:pass@api.example.com/v1"})) == nil,
          "translation baseURL userinfo rejected");

    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"source", @"s1", kSyncTestNow, @"device-a", @1)) == nil,
          "non-dictionary value rejected");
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
    CHECK(LCUpdaterSyncSanitizedEntry(
              Entry(@"uiPrefs", @"uiPrefs", kSyncTestNow, @"device-a",
                    [NSNull null])) == nil,
          "null value rejected by schema");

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

    NSMutableDictionary *notDeleted = [Entry(@"source", @"s1", kSyncTestNow,
                                             @"device-a",
                                             @{@"url" : @"https://example.com"})
        mutableCopy];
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
    CHECK(FindEntry(parsed.entries, @"source",
                    LCUpdaterSyncSanitizedEntry(entries[0])[@"id"]) != nil &&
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


static void TestEntriesEqualAndConflictLoss(void) {
    NSDictionary *a = Entry(@"source", @"s1", kSyncTestNow, @"device-a",
                            @{@"url" : @"https://example.com/a.json"});
    NSDictionary *b = Entry(@"repo", @"o/r", kSyncTestNow, @"device-a",
                            @{@"owner" : @"o", @"repo" : @"r"});
    CHECK(LCUpdaterSyncEntriesEqual(@[ a, b ], @[ b, a ]),
          "entries equal regardless of order");
    NSDictionary *aNewer = Entry(@"source", @"s1", kSyncTestNow + 5,
                                 @"device-b",
                                 @{@"url" : @"https://example.com/a.json"});
    CHECK(!LCUpdaterSyncEntriesEqual(@[ a ], @[ aNewer ]),
          "entries differ on timestamp");
    CHECK(!LCUpdaterSyncEntriesEqual(@[ a ], @[]),
          "entries differ on missing entry");
    CHECK(LCUpdaterSyncEntriesEqual(nil, @[]), "nil equals empty");
    CHECK(!LCUpdaterSyncEntriesEqual(@[ a, a ], @[ a ]),
          "duplicate kind/id on one side is a mismatch");
    NSDictionary *aChanged = Entry(@"source", @"s1", kSyncTestNow,
                                   @"device-a",
                                   @{@"url" : @"https://example.com/c.json"});
    CHECK(!LCUpdaterSyncEntriesEqual(@[ a, aChanged ], @[ aChanged ]),
          "duplicate kind/id with differing values is a mismatch");
    CHECK(!LCUpdaterSyncEntriesEqual(@[ a ], @[ a, a ]),
          "duplicate kind/id on the other side is a mismatch");

    // Readback verification under the clock clamp: a future-stamped
    // entry this device pushed reads back clamped to now + skew.
    // That stamp-only difference is verified, but a concurrent
    // overwrite whose entries are also clock-clamped (different
    // value, deletion, device, or extra entry) must still read as
    // a mismatch instead of being certified.
    long long clampLimit =
        kSyncTestNow + (long long)LCUpdaterSyncMaxClockSkew;
    NSDictionary *future = Entry(@"source", @"s1", clampLimit + 100000,
                                 @"device-a",
                                 @{@"url" : @"https://example.com/a.json"});
    NSDictionary *clamped = Entry(@"source", @"s1", clampLimit,
                                  @"device-a",
                                  @{@"url" : @"https://example.com/a.json"});
    CHECK(!LCUpdaterSyncEntriesEqual(@[ clamped ], @[ future ]),
          "strict equality still sees the clamped stamp");
    CHECK(LCUpdaterSyncEntriesEqualWithClockClampLimit(
              @[ clamped ], @[ future ], clampLimit),
          "clamp-normalized equality accepts own future stamp");
    NSDictionary *overwritten = Entry(
        @"source", @"s1", clampLimit + 200000, @"device-b",
        @{@"url" : @"https://example.com/other.json"});
    CHECK(!LCUpdaterSyncEntriesEqualWithClockClampLimit(
              @[ overwritten ], @[ future ], clampLimit),
          "clamped concurrent overwrite is a mismatch");
    NSDictionary *overwrittenTomb =
        Tombstone(@"source", @"s1", clampLimit + 200000, @"device-b");
    CHECK(!LCUpdaterSyncEntriesEqualWithClockClampLimit(
              @[ overwrittenTomb ], @[ future ], clampLimit),
          "clamped concurrent deletion is a mismatch");
    NSDictionary *extra = Entry(@"repo", @"o/r", clampLimit + 200000,
                                @"device-b",
                                @{@"owner" : @"o", @"repo" : @"r"});
    CHECK(!LCUpdaterSyncEntriesEqualWithClockClampLimit(
              @[ clamped, extra ], @[ future ], clampLimit),
          "clamped extra entry is a mismatch");
    NSDictionary *withinSkew = Entry(@"source", @"s1", clampLimit - 5,
                                     @"device-a",
                                     @{@"url" : @"https://example.com/a.json"});
    CHECK(!LCUpdaterSyncEntriesEqualWithClockClampLimit(
              @[ withinSkew ], @[ clamped ], clampLimit),
          "stamps inside the skew bound still compare exactly");

    // Local edit to s1 lost to a newer remote value; repo edit won;
    // a non-genuine (stale) local entry overwritten by remote is a
    // normal update, not a conflict loss.
    NSDictionary *remoteS1 = Entry(
        @"source", @"s1", kSyncTestNow + 10, @"device-b",
        @{@"url" : @"https://example.com/a.json", @"name" : @"renamed"});
    NSDictionary *stale = Entry(@"follow", @"com.example.app",
                                kSyncTestNow - 100, @"device-a",
                                @{@"name" : @"Old"});
    NSDictionary *remoteStale = Entry(@"follow", @"com.example.app",
                                      kSyncTestNow, @"device-b",
                                      @{@"name" : @"New"});
    NSSet *genuine = [NSSet setWithArray:@[
        [@"source\n" stringByAppendingString:
            LCUpdaterSyncSanitizedEntry(a)[@"id"]],
        @"repo\no/r",
    ]];
    NSUInteger losses = LCUpdaterSyncConflictLossCount(
        @[ a, b, stale ], @[ remoteS1, b, remoteStale ], genuine);
    CHECK(losses == 1, "only genuine local loss counts");
    CHECK(LCUpdaterSyncConflictLossCount(@[ a ], @[ aNewer ], genuine) == 0,
          "same value re-stamped is not a loss");
    NSDictionary *tomb = Tombstone(
        @"source", LCUpdaterSyncSanitizedEntry(a)[@"id"],
        kSyncTestNow + 10, @"device-b");
    CHECK(LCUpdaterSyncConflictLossCount(@[ a ], @[ tomb ], genuine) == 1,
          "genuine edit deleted remotely is a loss");
    CHECK(LCUpdaterSyncConflictLossCount(@[ a ], @[], genuine) == 1,
          "genuine edit vanished is a loss");
    CHECK(LCUpdaterSyncConflictLossCount(@[ a ], @[ remoteS1 ], nil) == 0,
          "no genuine keys means no losses");
}

static void TestCollectStamp(void) {
    NSDictionary *live = @{@"t" : @(kSyncTestNow - 1000),
                           @"d" : @"device-a", @"h" : @"abc"};
    NSDictionary *deleted = @{@"t" : @(kSyncTestNow - 1000),
                              @"d" : @"device-a", @"del" : @YES};
    CHECK(LCUpdaterSyncCollectStamp(live, YES, kSyncTestNow) ==
              kSyncTestNow - 999,
          "deferChanged edit stamps just past last sync");
    // Regression: a resurrected entry (del record, live value)
    // under deferChanged must defer too, not stamp now and
    // clobber another device's intervening edit.
    CHECK(LCUpdaterSyncCollectStamp(deleted, YES, kSyncTestNow) ==
              kSyncTestNow - 999,
          "deferChanged resurrection stamps just past deletion");
    CHECK(LCUpdaterSyncCollectStamp(deleted, NO, kSyncTestNow) ==
              kSyncTestNow,
          "resurrection without deferral stamps now");
    CHECK(LCUpdaterSyncCollectStamp(live, NO, kSyncTestNow) ==
              kSyncTestNow,
          "edit without deferral stamps now");
    NSDictionary *future = @{@"t" : @(kSyncTestNow + 500),
                             @"d" : @"device-a"};
    CHECK(LCUpdaterSyncCollectStamp(future, NO, kSyncTestNow) ==
              kSyncTestNow + 501,
          "edit beats a clock-clamped future stamp");
    CHECK(LCUpdaterSyncCollectStamp(nil, YES, kSyncTestNow) ==
              kSyncTestNow,
          "no record stamps now");
    // Future stamps cap at now + max skew at every collect
    // place: a far-future meta record must not ratchet +1
    // per edit and win every merge forever.
    long long cap = kSyncTestNow +
        (long long)LCUpdaterSyncMaxClockSkew;
    NSDictionary *farFuture =
        @{@"t" : @(cap + 100000), @"d" : @"device-a"};
    CHECK(LCUpdaterSyncCollectStamp(farFuture, NO, kSyncTestNow) ==
              cap,
          "collect stamp caps far-future record (edit)");
    CHECK(LCUpdaterSyncCollectStamp(farFuture, YES, kSyncTestNow) ==
              cap,
          "collect stamp caps far-future record (defer)");
    // Tampered/migrated meta stamps at the extremes: the
    // excluded/incomplete/vanished collect branches stamp via
    // CollectStamp deferral, so t + 1 must neither overflow
    // (LLONG_MAX) nor stay negative.
    NSDictionary *maxStamp = @{@"t" : @(LLONG_MAX),
                               @"d" : @"device-a"};
    CHECK(LCUpdaterSyncCollectStamp(maxStamp, YES, kSyncTestNow) ==
              cap,
          "collect stamp LLONG_MAX record defers to cap");
    NSDictionary *negativeStamp = @{@"t" : @(-5000),
                                    @"d" : @"device-a"};
    CHECK(LCUpdaterSyncCollectStamp(negativeStamp, YES,
                                    kSyncTestNow) == 1,
          "collect stamp negative record defers to epoch 1");
    CHECK(LCUpdaterSyncCollectStamp(negativeStamp, NO,
                                    kSyncTestNow) == kSyncTestNow,
          "collect stamp negative record edit stamps now");
    CHECK(LCUpdaterSyncCappedCollectStamp(cap + 1, kSyncTestNow) ==
              cap &&
          LCUpdaterSyncCappedCollectStamp(cap, kSyncTestNow) ==
              cap &&
          LCUpdaterSyncCappedCollectStamp(kSyncTestNow,
                                          kSyncTestNow) ==
              kSyncTestNow &&
          LCUpdaterSyncCappedCollectStamp(1, kSyncTestNow) == 1,
          "capped collect stamp bounds future, keeps past");
}

static void TestDroppedSplitAndPolicyHelpers(void) {
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)kSyncTestNow];
    // Local invalid (unknown kind) + remote invalid (bad schema):
    // counts and descriptors split by side.
    NSDictionary *localBad = Entry(@"unknownKind", @"x", kSyncTestNow,
                                   @"device-a", @1);
    NSDictionary *localGood = Entry(@"source", @"s1", kSyncTestNow,
                                    @"device-a",
                                    @{@"url" : @"https://example.com/a.json"});
    NSDictionary *remoteBad = Entry(@"source", @"s2", kSyncTestNow,
                                    @"device-b", @1);
    LCUpdaterSyncMergeResult *result =
        LCUpdaterSyncMergeEntries(@[ localBad, localGood ],
                                  @[ remoteBad ], now);
    CHECK(result.droppedEntryCount == 2 &&
              result.droppedLocalEntryCount == 1 &&
              result.droppedRemoteEntryCount == 1 &&
              result.droppedOverCapEntryCount == 0,
          "dropped counts split local/remote");
    CHECK([result.droppedLocalDescriptors
              isEqualToArray:@[ @"unknown/x" ]],
          "dropped local descriptor sanitizes kind");
    CHECK([result.droppedRemoteDescriptors
              isEqualToArray:@[ @"source/s2" ]],
          "dropped remote descriptor names kind/id");
    CHECK([result.droppedLocalKeys
              isEqualToArray:@[ @"unknownKind\nx" ]],
          "dropped local key kept for overlap check");
    CHECK(result.droppedLocalUnreadableCount == 0,
          "readable dropped local is not unreadable");

    // Unreadable local kind/id: descriptor is safe, overlap
    // cannot be proven.
    NSDictionary *unreadable = @{@"kind" : @42, @"id" : @7};
    LCUpdaterSyncMergeResult *unreadableResult =
        LCUpdaterSyncMergeEntries(@[ unreadable ], @[], now);
    CHECK(unreadableResult.droppedLocalEntryCount == 1 &&
              unreadableResult.droppedLocalUnreadableCount == 1 &&
              unreadableResult.droppedLocalKeys.count == 0,
          "unreadable dropped local counted separately");
    CHECK([unreadableResult.droppedLocalDescriptors
              isEqualToArray:@[ @"unknown/(invalid id)" ]],
          "unreadable descriptor is sanitized");

    // Singleton dropped local reports its fixed identity.
    NSDictionary *badTranslation = Entry(
        @"translation", @"other-id", kSyncTestNow, @"device-a", @1);
    LCUpdaterSyncMergeResult *singletonResult =
        LCUpdaterSyncMergeEntries(@[ badTranslation ], @[], now);
    CHECK([singletonResult.droppedLocalKeys
              isEqualToArray:@[ @"translation\ntranslation" ]],
          "dropped singleton key uses fixed id");

    // ETag fast path: incomplete collect forces a full fetch.
    CHECK(LCUpdaterSyncETagFastPathAllowed(NO, NO, 0),
          "etag fast path when clean and complete");
    CHECK(!LCUpdaterSyncETagFastPathAllowed(NO, NO, 1),
          "etag fast path blocked by incomplete collect");
    CHECK(!LCUpdaterSyncETagFastPathAllowed(YES, NO, 0),
          "etag fast path blocked by empty meta");
    CHECK(!LCUpdaterSyncETagFastPathAllowed(NO, YES, 0),
          "etag fast path blocked by dirty local");

    // Enable confirm is required and must match.
    CHECK(LCUpdaterSyncEnableConfirmMatches(@"secret", @"secret"),
          "enable confirm matching accepted");
    CHECK(!LCUpdaterSyncEnableConfirmMatches(@"secret", @""),
          "enable confirm empty rejected");
    CHECK(!LCUpdaterSyncEnableConfirmMatches(@"secret", nil),
          "enable confirm missing rejected");
    CHECK(!LCUpdaterSyncEnableConfirmMatches(@"secret", @"secreT"),
          "enable confirm mismatch rejected");
    CHECK(!LCUpdaterSyncEnableConfirmMatches(@"", @""),
          "enable empty password rejected");

    // Entry size report: largest kinds first, budget flag.
    NSString *big = [@"" stringByPaddingToLength:5000
                                      withString:@"a"
                                 startingAtIndex:0];
    NSArray *entries = @[
        Entry(@"tweakSource", @"t1", kSyncTestNow, @"device-a",
              @{@"kind" : @"direct", @"url" : big}),
        Entry(@"source", @"s1", kSyncTestNow, @"device-a",
              @{@"url" : @"https://example.com/a.json"}),
        Entry(@"source", @"s2", kSyncTestNow, @"device-a",
              @{@"url" : @"https://example.com/b.json"}),
    ];
    NSDictionary *report = LCUpdaterSyncEntrySizeReport(entries, 100000);
    CHECK(![report[@"overBudget"] boolValue] &&
              [report[@"totalBytes"] unsignedIntegerValue] > 5000,
          "size report totals under budget");
    NSArray *largest = report[@"largestKinds"];
    CHECK(largest.count == 2 &&
              [largest[0][@"kind"] isEqualToString:@"tweakSource"] &&
              [largest[1][@"kind"] isEqualToString:@"source"] &&
              [largest[1][@"count"] unsignedIntegerValue] == 2,
          "size report ranks largest kinds with counts");
    NSDictionary *over = LCUpdaterSyncEntrySizeReport(entries, 1000);
    CHECK([over[@"overBudget"] boolValue], "size report flags over budget");
    NSDictionary *empty = LCUpdaterSyncEntrySizeReport(nil, 0);
    CHECK([empty[@"totalBytes"] unsignedIntegerValue] == 0 &&
              ![empty[@"overBudget"] boolValue] &&
              [empty[@"largestKinds"] count] == 0,
          "size report handles no entries");
    CHECK(LCUpdaterSyncEnvelopePlaintextBudget == 720000,
          "envelope plaintext budget pinned");

    // Rotation delete plan: everything except the new copy,
    // deduplicated, malformed candidates ignored.
    NSArray *candidates = @[
        @{@"id" : @"old1", @"public" : @NO},
        @{@"id" : @"new1", @"public" : @NO},
        @{@"id" : @"old1", @"public" : @NO},
        @{@"id" : @"pub1", @"public" : @YES},
        @{@"public" : @NO},
        @"junk",
    ];
    NSArray *expectedAfterRotation = @[ @"old1", @"pub1" ];
    CHECK([LCUpdaterSyncGistIdsToDeleteAfterRotation(candidates, @"new1")
              isEqualToArray:expectedAfterRotation],
          "rotation deletes old and duplicates, keeps new");
    CHECK(LCUpdaterSyncGistIdsToDeleteAfterRotation(nil, @"new1").count == 0,
          "rotation plan handles no candidates");
    NSArray *expectedWithoutKeep = @[ @"old1", @"new1", @"pub1" ];
    CHECK([LCUpdaterSyncGistIdsToDeleteAfterRotation(candidates, nil)
              isEqualToArray:expectedWithoutKeep],
          "rotation plan without keep deletes all candidates");
}

static void TestDroppedDecisionAndPendingCleanup(void) {
    // Converge re-read scenario: the parse dropped a remote
    // entry this build cannot read. Pushing the remerge would
    // delete it from the cloud copy, so the decision must fail
    // closed even when nothing else dropped.
    CHECK(LCUpdaterSyncDroppedDecisionForCounts(1, 0, 0, 0, nil, nil, nil) ==
              LCUpdaterSyncDroppedFailRemote,
          "dropped remote fails closed (converge re-read)");
    CHECK(LCUpdaterSyncDroppedDecisionForCounts(0, 1, 0, 0, nil, nil, nil) ==
              LCUpdaterSyncDroppedFailOverCap,
          "over-cap merge fails closed");
    // Remote/over-cap outrank local quarantine.
    CHECK(LCUpdaterSyncDroppedDecisionForCounts(
              1, 1, 1, 0, @[ @"source\ns1" ], nil, nil) ==
              LCUpdaterSyncDroppedFailRemote,
          "dropped remote outranks over-cap and local");
    CHECK(LCUpdaterSyncDroppedDecisionForCounts(0, 0, 0, 0, nil, nil, nil) ==
              LCUpdaterSyncDroppedProceed,
          "nothing dropped proceeds");
    // Local-only dropped, provably no overlap: quarantine.
    NSSet *remoteKeys = [NSSet setWithObject:@"source\ns2"];
    NSSet *metaLiveKeys = [NSSet setWithObject:@"source\ns3"];
    CHECK(LCUpdaterSyncDroppedDecisionForCounts(
              0, 0, 1, 0, @[ @"source\ns1" ], remoteKeys, metaLiveKeys) ==
              LCUpdaterSyncDroppedQuarantineLocal,
          "local-only dropped quarantines");
    // Overlap with the remote copy or a live meta record fails.
    CHECK(LCUpdaterSyncDroppedDecisionForCounts(
              0, 0, 1, 0, @[ @"source\ns2" ], remoteKeys, metaLiveKeys) ==
              LCUpdaterSyncDroppedFailLocalOverlap,
          "dropped local overlapping remote fails closed");
    CHECK(LCUpdaterSyncDroppedDecisionForCounts(
              0, 0, 1, 0, @[ @"source\ns3" ], remoteKeys, metaLiveKeys) ==
              LCUpdaterSyncDroppedFailLocalOverlap,
          "dropped local overlapping live meta fails closed");
    // Unreadable identity cannot prove non-overlap.
    CHECK(LCUpdaterSyncDroppedDecisionForCounts(0, 0, 1, 1, nil, nil, nil) ==
              LCUpdaterSyncDroppedFailLocalOverlap,
          "unreadable dropped local fails closed");

    // Pending rotation cleanup: only a marker naming the stored
    // copy, after verification, may delete the old copies.
    CHECK(LCUpdaterSyncPendingCleanupShouldRetry(@"new1", @"new1", NO),
          "pending cleanup retries for stored copy");
    CHECK(!LCUpdaterSyncPendingCleanupShouldRetry(@"new1", @"old1", NO),
          "pending cleanup marker mismatch does not act");
    CHECK(!LCUpdaterSyncPendingCleanupShouldRetry(@"new1", nil, NO),
          "pending cleanup without stored copy does not act");
    CHECK(!LCUpdaterSyncPendingCleanupShouldRetry(nil, @"new1", NO),
          "no pending cleanup marker does not act");
    CHECK(!LCUpdaterSyncPendingCleanupShouldRetry(@"", @"", NO),
          "empty pending cleanup marker does not act");
    CHECK(!LCUpdaterSyncPendingCleanupShouldRetry(@"new1", @"new1", YES),
          "verify-failed round never deletes old copy");
    // Stranded marker (account switch / crash between marker
    // and persist / rotation orphan): never deletes, but the
    // old-copy warning stays pinned until cleanup lands.
    CHECK(LCUpdaterSyncPendingCleanupStateFor(@"new1", @"other1", NO) ==
              LCUpdaterSyncPendingCleanupStranded,
          "marker mismatch is stranded, not dropped");
    CHECK(LCUpdaterSyncPendingCleanupStateFor(@"new1", nil, NO) ==
              LCUpdaterSyncPendingCleanupStranded,
          "marker without stored copy is stranded");
    CHECK(LCUpdaterSyncPendingCleanupStateFor(@"new1", @"new1", YES) ==
              LCUpdaterSyncPendingCleanupVerifyBlocked,
          "verify failure blocks cleanup deletion");
    CHECK(LCUpdaterSyncPendingCleanupStateFor(@"new1", @"new1", NO) ==
              LCUpdaterSyncPendingCleanupRetry,
          "matching verified marker retries cleanup");
    CHECK(LCUpdaterSyncPendingCleanupStateFor(nil, @"new1", NO) ==
              LCUpdaterSyncPendingCleanupNone,
          "no marker is no cleanup");
    CHECK(LCUpdaterSyncPendingCleanupShouldWarn(@"new1"),
          "stranded marker still warns");
    CHECK(!LCUpdaterSyncPendingCleanupShouldWarn(nil),
          "no marker does not warn");
    CHECK(!LCUpdaterSyncPendingCleanupShouldWarn(@""),
          "empty marker does not warn");

    // Marker set: a later rotation appends instead of
    // overwriting a stranded earlier marker, so the stranded
    // old-password copy keeps its tracking and warning.
    NSArray *markers = LCUpdaterSyncPendingCleanupIdsByAddingId(
        @[ @"stranded1" ], @"new2");
    NSArray *expectedPair = @[ @"stranded1", @"new2" ];
    CHECK([markers isEqualToArray:expectedPair],
          "rotation appends marker, stranded id survives");
    CHECK([LCUpdaterSyncPendingCleanupIdsByAddingId(markers, @"new2")
              isEqualToArray:expectedPair],
          "re-adding a recorded marker is a no-op");
    CHECK([LCUpdaterSyncPendingCleanupIdsByAddingId(markers, nil)
              isEqualToArray:expectedPair],
          "adding no marker keeps the set");
    // Cleanup success removes only the proven id; the stranded
    // id stays recorded and keeps warning.
    NSArray *remaining = LCUpdaterSyncPendingCleanupIdsByRemovingIds(
        markers, [NSSet setWithObject:@"new2"]);
    CHECK([remaining isEqualToArray:@[ @"stranded1" ]],
          "cleanup removes only the proven marker id");
    CHECK(LCUpdaterSyncPendingCleanupShouldWarnIds(remaining),
          "stranded marker still warns after proven cleanup");
    CHECK(LCUpdaterSyncPendingCleanupIdsByRemovingIds(
              markers, [NSSet setWithArray:expectedPair])
                  .count == 0,
          "all proven markers clear the set");
    CHECK(!LCUpdaterSyncPendingCleanupShouldWarnIds(@[]),
          "empty marker set does not warn");
    CHECK(!LCUpdaterSyncPendingCleanupShouldWarnIds(nil),
          "no marker set does not warn");
    // Disable+delete in the current account proves only the
    // copies actually deleted there (candidate list / probe);
    // a marker stranded in the old account is not cleared.
    NSArray *afterDisableDelete =
        LCUpdaterSyncPendingCleanupIdsByRemovingIds(
            @[ @"oldAccount1", @"current1" ],
            [NSSet setWithObjects:@"current1", @"dup1", nil]);
    CHECK([afterDisableDelete isEqualToArray:@[ @"oldAccount1" ]],
          "disable-delete keeps unproven stranded marker");
    // Legacy single-NSString storage migrates to a one-id set;
    // stored arrays dedupe and drop junk.
    CHECK([LCUpdaterSyncPendingCleanupIdsFromStoredValue(@"legacy1")
              isEqualToArray:@[ @"legacy1" ]],
          "legacy single marker migrates to set");
    NSArray *expectedDeduped = @[ @"a1", @"b1" ];
    CHECK([LCUpdaterSyncPendingCleanupIdsFromStoredValue(
               @[ @"a1", @"", @"a1", @42, @"b1" ])
              isEqualToArray:expectedDeduped],
          "stored marker array dedupes and drops junk");
    CHECK(LCUpdaterSyncPendingCleanupIdsFromStoredValue(nil).count == 0,
          "missing marker value is empty set");
    CHECK(LCUpdaterSyncPendingCleanupIdsFromStoredValue(@42).count == 0,
          "junk marker value is empty set");
    CHECK(LCUpdaterSyncPendingCleanupIdsFromStoredValue(@"").count == 0,
          "empty legacy marker is empty set");
    // Set state: actionable only for the stored copy in the
    // set; stranded-only sets warn but never delete.
    CHECK(LCUpdaterSyncPendingCleanupStateForIds(
              markers, @"new2", NO) ==
              LCUpdaterSyncPendingCleanupRetry,
          "stored copy in marker set retries cleanup");
    CHECK(LCUpdaterSyncPendingCleanupStateForIds(
              markers, @"new2", YES) ==
              LCUpdaterSyncPendingCleanupVerifyBlocked,
          "verify failure blocks set cleanup");
    CHECK(LCUpdaterSyncPendingCleanupStateForIds(
              remaining, @"new2", NO) ==
              LCUpdaterSyncPendingCleanupStranded,
          "stranded-only marker set does not act");
    CHECK(LCUpdaterSyncPendingCleanupStateForIds(@[], @"new2", NO) ==
              LCUpdaterSyncPendingCleanupNone,
          "empty marker set is no cleanup");
    CHECK(LCUpdaterSyncPendingCleanupShouldRetryIds(
              markers, @"stranded1", NO),
          "re-adopting a stranded copy makes cleanup actionable");
    CHECK(!LCUpdaterSyncPendingCleanupShouldRetryIds(
              remaining, nil, NO),
          "stranded set without stored copy does not act");
}

static void TestReviewFixes20261227(void) {
    // Proxy-embedded credentials: every authority is scanned,
    // and percent-decoded parameter values are rescanned.
    for (NSString *url in @[
             @"https://proxy.example/https://user:pass@host.example/feed.json",
             @"https://proxy.example/http://token@host.example/feed.json",
             @"https://example.com/feed.json?next=https%3A%2F%2Fuser%3Apass%40host.example%2Ffeed.json",
             @"https://example.com/feed.json?next=%2F%2Fuser%3Apass%40host.example%2Ffeed.json",
             @"https://example.com/feed.json?next=https://host.example/feed.json%3Ftoken%3Dsecret",
             @"https%3A%2F%2Fuser%3Apass%40host.example%2Ffeed.json",
         ]) {
        CHECK(LCUpdaterSyncSanitizedEntry(Entry(
                  @"source", @"s1", kSyncTestNow, @"device-a",
                  @{@"url" : url})) == nil,
              ([[NSString stringWithFormat:
                    @"embedded credential URL rejected: %@", url]
                  UTF8String]));
    }
    // Innocent proxy / redirect spellings stay allowed: only
    // the credential inside an embedded URL is rejected.
    for (NSString *url in @[
             @"https://proxy.example/https://host.example/feed.json",
             @"https://example.com/feed.json?next=https%3A%2F%2Fhost.example%2Ffeed.json",
             @"https://example.com/feed.json?next=https://host.example/feed.json",
             @"https://example.com/@user/feed.json",
         ]) {
        CHECK(LCUpdaterSyncSanitizedEntry(Entry(
                  @"source", @"s1", kSyncTestNow, @"device-a",
                  @{@"url" : url})) != nil,
              ([[NSString stringWithFormat:
                    @"innocent embedded URL allowed: %@", url]
                  UTF8String]));
    }

    // Sensitive-key value/data/code suffixes strip, without
    // hurting author/path-style innocent names.
    NSDictionary *suffixDirty = Entry(
        @"tweakSource", @"t1", kSyncTestNow, @"device-a",
        @{@"kind" : @"direct",
          @"url" : @"https://example.com/t.dylib",
          @"authValue" : @"secret", @"bearerValue" : @"secret",
          @"sessionData" : @"secret", @"jwtValue" : @"secret",
          @"otpCode" : @"secret", @"pinCode" : @"secret",
          @"author" : @"kept", @"authorValue" : @"kept",
          @"path" : @"kept"});
    NSDictionary *clean = LCUpdaterSyncSanitizedEntry(suffixDirty);
    CHECK(clean != nil, "suffix-sensitive entry sanitizes");
    for (NSString *field in @[
             @"authValue", @"bearerValue", @"sessionData",
             @"jwtValue", @"otpCode", @"pinCode",
         ]) {
        CHECK(clean[@"value"][field] == nil,
              ([[NSString stringWithFormat:@"%@ stripped", field]
                  UTF8String]));
    }
    CHECK([clean[@"value"][@"author"] isEqualToString:@"kept"] &&
              [clean[@"value"][@"authorValue"]
                  isEqualToString:@"kept"] &&
              [clean[@"value"][@"path"] isEqualToString:@"kept"],
          "author/authorValue/path not stripped by suffix rule");

    // GitHub tweakSource repo is one owner/repo string with
    // GitHub's charset; traversal and URL forms are rejected.
    for (NSString *repo in @[
             @"../../gists", @"owner/repo/extra",
             @"https://github.com/owner/repo", @"owner/re po",
             @"../repo", @"owner/..", @"owner", @"/repo",
             @"owner/",
         ]) {
        CHECK(LCUpdaterSyncSanitizedEntry(Entry(
                  @"tweakSource", @"t1", kSyncTestNow, @"device-a",
                  @{@"kind" : @"github", @"repo" : repo})) == nil,
              ([[NSString stringWithFormat:
                    @"tweak repo rejected: %@", repo] UTF8String]));
    }
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"tweakSource", @"t1", kSyncTestNow, @"device-a",
              @{@"kind" : @"github",
                @"repo" : @"RainHuih/LCAppUpdater"})) != nil,
          "tweak repo owner/repo allowed");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"tweakSource", @"t1", kSyncTestNow, @"device-a",
              @{@"kind" : @"github", @"repo" : @"o/my.repo"})) != nil,
          "tweak repo with dot allowed");

    // Purge stamp is capped like every collect stamp.
    long long cap = kSyncTestNow + (long long)LCUpdaterSyncMaxClockSkew;
    CHECK(LCUpdaterSyncPurgeStamp(cap + 100000, kSyncTestNow) == cap,
          "far-future purge stamp capped");
    CHECK(LCUpdaterSyncPurgeStamp(kSyncTestNow - 60, kSyncTestNow) ==
              kSyncTestNow - 60,
          "past purge stamp unchanged");

    // Order recollect convergence: subset, superset and
    // drop+append all converge; reordering common ids does not.
    NSDictionary *mergedOrder =
        @{@"json" : @[ @"s1", @"s2", @"s3" ], @"repos" : @[ @"r1" ]};
    CHECK(LCUpdaterSyncOrderRecollectConverges(
              mergedOrder,
              @{@"json" : @[ @"s1", @"s3" ], @"repos" : @[ @"r1" ]}),
          "order recollected subset converges");
    CHECK(LCUpdaterSyncOrderRecollectConverges(
              mergedOrder,
              @{@"json" : @[ @"s1", @"s2", @"s3", @"s4" ],
                @"repos" : @[ @"r1", @"r2" ]}),
          "order recollected superset converges");
    CHECK(LCUpdaterSyncOrderRecollectConverges(
              mergedOrder,
              @{@"json" : @[ @"s1", @"s3", @"s9" ],
                @"repos" : @[]}),
          "order recollected drop+append converges");
    CHECK(!LCUpdaterSyncOrderRecollectConverges(
              mergedOrder,
              @{@"json" : @[ @"s3", @"s1" ], @"repos" : @[ @"r1" ]}),
          "order recollected reorder does not converge");
    CHECK(!LCUpdaterSyncOrderRecollectConverges(
              mergedOrder, @{@"json" : @[ @1 ]}),
          "order recollected malformed list does not converge");
    CHECK(!LCUpdaterSyncOrderRecollectConverges(nil, mergedOrder),
          "order converge needs both values");

    // Defaults bool guard: only NSNumber/NSString answer.
    CHECK(LCUpdaterSyncSafeBoolValue(@YES, NO), "safe bool NSNumber");
    CHECK(!LCUpdaterSyncSafeBoolValue(@NO, YES),
          "safe bool NSNumber NO beats fallback");
    CHECK(LCUpdaterSyncSafeBoolValue(@"yes", NO),
          "safe bool NSString");
    CHECK(LCUpdaterSyncSafeBoolValue(@[ @YES ], YES),
          "safe bool array falls back");
    CHECK(!LCUpdaterSyncSafeBoolValue(@{@"x" : @YES}, NO),
          "safe bool dictionary falls back");
    CHECK(LCUpdaterSyncSafeBoolValue(nil, YES),
          "safe bool nil falls back");

    // Canonical source survivor: direct https over http.
    CHECK(LCUpdaterSyncHTTPSURLReplacesHTTP(
              @"http://example.com/feed.json",
              @"https://example.com/feed.json"),
          "https spelling replaces http");
    CHECK(!LCUpdaterSyncHTTPSURLReplacesHTTP(
              @"https://example.com/feed.json",
              @"http://example.com/feed.json"),
          "http spelling does not replace https");
    CHECK(LCUpdaterSyncHTTPSURLReplacesHTTP(
              @"http://example.com/feed.json",
              @"https://proxy.example/https://example.com/feed.json"),
          "proxy https replaces direct http (rank)");
    CHECK(LCUpdaterSyncHTTPSURLReplacesHTTP(
              @"http://proxy.example/https://example.com/feed.json",
              @"https://example.com/feed.json"),
          "direct https replaces proxy http");

    // Fresh-entry restamp: a differing entry with no merged
    // snapshot is new since the merge and must re-stamp.
    CHECK(LCUpdaterSyncFreshEntryNeedsRestamp(YES, NO, YES, YES, 1, 0),
          "deferUnseen new entry restamps");
    CHECK(LCUpdaterSyncFreshEntryNeedsRestamp(
              YES, YES, YES, YES, 1, kSyncTestNow),
          "deferring differing entry restamps");
    CHECK(LCUpdaterSyncFreshEntryNeedsRestamp(
              YES, YES, YES, YES, kSyncTestNow + 10, kSyncTestNow),
          "deferChanged stamp past snapshot still restamps");
    CHECK(!LCUpdaterSyncFreshEntryNeedsRestamp(YES, NO, NO, YES, 1, 0),
          "non-deferring new entry keeps stamp");
    CHECK(!LCUpdaterSyncFreshEntryNeedsRestamp(NO, NO, YES, YES, 1, 0),
          "unchanged entry does not restamp");
    // The baseline-identical loser of the initial merge must
    // not restamp over the cloud winner.
    CHECK(!LCUpdaterSyncFreshEntryNeedsRestamp(
              YES, YES, YES, NO, 1, kSyncTestNow),
          "baseline-identical loser does not restamp");

    // HTTP delegate status: error/tooLarge void the response.
    CHECK(LCUpdaterSyncHTTPStatusForDelegate(200, NO, NO) == 200,
          "clean HTTP status kept");
    CHECK(LCUpdaterSyncHTTPStatusForDelegate(200, YES, NO) == 0,
          "transport error voids HTTP 200");
    CHECK(LCUpdaterSyncHTTPStatusForDelegate(200, NO, YES) == 0,
          "oversized body voids HTTP 200");
    CHECK(LCUpdaterSyncHTTPStatusForDelegate(404, NO, NO) == 404,
          "HTTP error status kept without transport error");

    // Quarantine hashes the original dropped value: the merge
    // result carries its canonical JSON, captured before any
    // edit made during the round-trip.
    NSDictionary *invalid = Entry(
        @"source", @"s1", kSyncTestNow, @"device-a",
        @{@"url" : @"https://user:pass@example.com/feed.json"});
    LCUpdaterSyncMergeResult *result = LCUpdaterSyncMergeEntries(
        @[ invalid ], nil,
        [NSDate dateWithTimeIntervalSince1970:kSyncTestNow]);
    NSString *droppedKey = result.droppedLocalKeys.firstObject;
    NSString *canonical =
        result.droppedLocalValueCanonicalJSONs[droppedKey ?: @""];
    CHECK(droppedKey.length == 71 &&
              [droppedKey hasPrefix:@"source\n"],
          "dropped local key recorded for quarantine");
    CHECK(canonical != nil &&
              [canonical rangeOfString:@"user:pass@example.com"]
                      .location != NSNotFound,
          "quarantine canonical JSON is the original dropped value");
}


static void TestReviewFixesRound2(void) {
    // URL credential scan bypasses: single-slash scheme,
    // backslash authorities, escaped-at userinfo, matrix
    // parameters, and fail-closed rescan depth.
    for (NSString *url in @[
             @"https:/user:pass@example.com/feed.json",
             @"https:///user:pass@example.com/feed.json",
             @"https:\\\\user:pass@example.com/feed.json",
             @"https:\\/user:pass@example.com/feed.json",
             @"https:/\\user:pass@example.com/feed.json",
             @"\\\\user:pass@example.com/feed.json",
             @"https://user:pass\\@example.com/feed.json",
             @"https://example.com/feed.json;token=secret",
             @"https://example.com/feed.json;token=secret?page=2",
             @"https://example.com/feed.json;jsessionid=secret",
             @"https://example.com/feed.json;pass=secret",
             @"//example.com/feed.json;token=secret",
         ]) {
        CHECK(LCUpdaterSyncSanitizedEntry(Entry(
                  @"source", @"s1", kSyncTestNow, @"device-a",
                  @{@"url" : url})) == nil,
              ([[NSString stringWithFormat:
                    @"bypass credential URL rejected: %@", url]
                  UTF8String]));
    }
    for (NSString *url in @[
             @"https:/example.com/feed.json",
             @"https://example.com/@user/feed.json",
             @"https://example.com/feed.json;page=2",
             @"https://example.com/feed.json;author=me",
             @"https://example.com/foo\\@bar/feed.json",
         ]) {
        CHECK(LCUpdaterSyncSanitizedEntry(Entry(
                  @"source", @"s1", kSyncTestNow, @"device-a",
                  @{@"url" : url})) != nil,
              ([[NSString stringWithFormat:
                    @"innocent bypass-shaped URL allowed: %@", url]
                  UTF8String]));
    }
    // Percent-encoding nested past the rescan budget fails
    // closed even when the innermost URL is innocent: it is
    // not proven credential-free.
    NSString *deepURL = @"https://example.com/feed.json";
    for (NSUInteger i = 0; i < 6; i++) {
        NSString *encoded = [deepURL
            stringByAddingPercentEncodingWithAllowedCharacters:
                [NSCharacterSet alphanumericCharacterSet]];
        deepURL = [NSString
            stringWithFormat:@"https://example.com/feed.json?next=%@",
                             encoded];
    }
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"source", @"s1", kSyncTestNow, @"device-a",
              @{@"url" : deepURL})) == nil,
          "over-deep encoded URL fails closed");

    // Sensitive keys: pwd/pass/passcode exact, plus
    // values/strings/text/content suffixes, without hurting
    // author/path-style innocent names.
    NSDictionary *dirty = Entry(
        @"tweakSource", @"t1", kSyncTestNow, @"device-a",
        @{@"kind" : @"direct",
          @"url" : @"https://example.com/t.dylib",
          @"pwd" : @"secret", @"pass" : @"secret",
          @"passcode" : @"secret", @"authValues" : @"secret",
          @"authStrings" : @"secret", @"authText" : @"secret",
          @"sessionContent" : @"secret", @"pwdText" : @"secret",
          @"passValues" : @"secret",
          @"passcodeContent" : @"secret",
          @"author" : @"kept", @"authorText" : @"kept",
          @"authorContent" : @"kept", @"path" : @"kept",
          @"pathText" : @"kept", @"passage" : @"kept"});
    NSDictionary *clean = LCUpdaterSyncSanitizedEntry(dirty);
    CHECK(clean != nil, "pwd/pass/passcode entry sanitizes");
    for (NSString *field in @[
             @"pwd", @"pass", @"passcode", @"authValues",
             @"authStrings", @"authText", @"sessionContent",
             @"pwdText", @"passValues", @"passcodeContent",
         ]) {
        CHECK(clean[@"value"][field] == nil,
              ([[NSString stringWithFormat:@"%@ stripped", field]
                  UTF8String]));
    }
    for (NSString *field in @[
             @"author", @"authorText", @"authorContent", @"path",
             @"pathText", @"passage",
         ]) {
        CHECK([clean[@"value"][field] isEqualToString:@"kept"],
              ([[NSString stringWithFormat:@"%@ kept", field]
                  UTF8String]));
    }

    // Purge landed decision, same-second tie included.
    CHECK(LCUpdaterSyncPurgeLanded(NO, NO, NO, 0, kSyncTestNow),
          "purge landed when translation absent");
    CHECK(LCUpdaterSyncPurgeLanded(NO, YES, YES, kSyncTestNow,
                                  kSyncTestNow),
          "purge landed on same-second tombstone");
    CHECK(LCUpdaterSyncPurgeLanded(NO, YES, NO, kSyncTestNow + 1,
                                  kSyncTestNow),
          "purge superseded by later live entry");
    CHECK(!LCUpdaterSyncPurgeLanded(NO, YES, NO, kSyncTestNow,
                                   kSyncTestNow),
          "same-second live entry keeps purge pending excluded");
    CHECK(LCUpdaterSyncPurgeLanded(YES, YES, NO, kSyncTestNow,
                                  kSyncTestNow),
          "same-second live entry clears purge when included");
    CHECK(!LCUpdaterSyncPurgeLanded(YES, YES, NO, kSyncTestNow - 1,
                                   kSyncTestNow),
          "older live entry keeps purge pending");

    // Order convergence cross-field total-set check and
    // quarantined-id removal.
    NSDictionary *mergedOrder =
        @{@"json" : @[ @"s1", @"s2" ], @"repos" : @[ @"r1" ]};
    CHECK(!LCUpdaterSyncOrderRecollectConverges(
              mergedOrder,
              @{@"json" : @[ @"s1" ], @"repos" : @[ @"r1", @"s2" ]}),
          "order id moving json to repos does not converge");
    CHECK(!LCUpdaterSyncOrderRecollectConverges(
              @{@"json" : @[ @"s1" ], @"repos" : @[ @"r1" ]},
              @{@"json" : @[ @"r1" ], @"repos" : @[ @"s1" ]}),
          "order ids swapping fields do not converge");
    CHECK(LCUpdaterSyncOrderRecollectConverges(
              mergedOrder,
              @{@"json" : @[ @"s1", @"s2", @"s9" ],
                @"repos" : @[ @"r1" ]}),
          "order new id in its own field still converges");
    NSDictionary *stripped = LCUpdaterSyncOrderValueRemovingIDs(
        @{@"json" : @[ @"s1", @"q1", @"s2" ],
          @"repos" : @[ @"q2", @"r1" ], @"extra" : @1},
        [NSSet setWithObject:@"q1"], [NSSet setWithObject:@"q2"]);
    NSArray *strippedJSON = @[ @"s1", @"s2" ];
    NSArray *strippedRepos = @[ @"r1" ];
    CHECK([stripped[@"json"] isEqualToArray:strippedJSON] &&
              [stripped[@"repos"] isEqualToArray:strippedRepos] &&
              [stripped[@"extra"] isEqual:@1],
          "order value removing quarantined ids");

    // Survivor rank: direct https > proxy https > direct
    // http > proxy http.
    CHECK(LCUpdaterSyncHTTPSURLReplacesHTTP(
              @"https://proxy.example/https://example.com/feed.json",
              @"https://example.com/feed.json"),
          "direct https replaces proxy https");
    CHECK(!LCUpdaterSyncHTTPSURLReplacesHTTP(
              @"https://example.com/feed.json",
              @"https://proxy.example/https://example.com/feed.json"),
          "proxy https does not replace direct https");
    CHECK(LCUpdaterSyncHTTPSURLReplacesHTTP(
              @"http://proxy.example/https://example.com/feed.json",
              @"http://example.com/feed.json"),
          "direct http replaces proxy http");
    CHECK(!LCUpdaterSyncHTTPSURLReplacesHTTP(
              @"http://example.com/feed.json",
              @"http://proxy.example/https://example.com/feed.json"),
          "proxy http does not replace direct http");
    CHECK(LCUpdaterSyncHTTPSURLReplacesHTTP(
              @"http://proxy.example/https://example.com/feed.json",
              @"https://proxy.example/https://example.com/feed.json"),
          "proxy https replaces proxy http");

    // CollectStamp junk-typed meta guard.
    CHECK(LCUpdaterSyncCollectStamp(@{@"t" : @[ @1 ]}, YES,
                                    kSyncTestNow) == 1,
          "collect stamp array t defers to epoch 1");
    CHECK(LCUpdaterSyncCollectStamp(@{@"t" : @{@"x" : @1}}, NO,
                                    kSyncTestNow) == kSyncTestNow,
          "collect stamp dictionary t stamps now");
    CHECK(LCUpdaterSyncCollectStamp(@{@"t" : @YES}, NO,
                                    kSyncTestNow) == kSyncTestNow,
          "collect stamp bool t stamps now");
    CHECK(LCUpdaterSyncCollectStamp(
              (NSDictionary *)@[ @1 ], YES, kSyncTestNow) ==
              kSyncTestNow,
          "collect stamp non-dictionary record stamps now");

    // Entry id/value identity binding: repo id derives from
    // owner/repo, bundle-id kinds lowercase, so apply ->
    // recollect reproduces the same id instead of churn.
    NSDictionary *repoClean = LCUpdaterSyncSanitizedEntry(Entry(
        @"repo", @"WRONG/ID", kSyncTestNow, @"device-a",
        @{@"owner" : @"Owner", @"repo" : @"Repo"}));
    CHECK([repoClean[@"id"] isEqualToString:@"owner/repo"],
          "repo id bound to owner/repo value");
    NSDictionary *bindingClean = LCUpdaterSyncSanitizedEntry(Entry(
        @"binding", @"Com.Example.App", kSyncTestNow, @"device-a",
        @{@"name" : @"x"}));
    CHECK([bindingClean[@"id"] isEqualToString:@"com.example.app"],
          "binding id lowercased");
    NSDictionary *repoTomb = LCUpdaterSyncSanitizedEntry(
        Tombstone(@"repo", @"Owner/Repo", kSyncTestNow, @"device-a"));
    CHECK([repoTomb[@"id"] isEqualToString:@"owner/repo"],
          "repo tombstone id lowercased");

    // Crypto unpaired-surrogate guard: no crash, rejected.
    unichar surrogateChars[] = {'T', 'r', '7', '!', 0xD800, 'q',
                                'm', 'z', 'X', '9', '#', 'L', 'p'};
    NSString *surrogate = [NSString
        stringWithCharacters:surrogateChars
                      length:sizeof(surrogateChars) / sizeof(unichar)];
    if (surrogate) {
        LCUpdaterSyncPasswordAssessment *assessment =
            LCUpdaterSyncAssessPassword(surrogate);
        CHECK(!assessment.isAcceptable &&
                  (assessment.issues &
                   LCUpdaterSyncPasswordIssueInvalidCharacters),
              "unpaired surrogate password rejected");
        NSError *error = nil;
        NSDictionary *envelope = LCUpdaterSyncEncryptDataWithIterations(
            [@"{}" dataUsingEncoding:NSUTF8StringEncoding],
            kSyncTestPassword, surrogate,
            [NSDate dateWithTimeIntervalSince1970:kSyncTestNow],
            LCUpdaterSyncMinPBKDF2Iterations, &error);
        CHECK(envelope == nil && error != nil,
              "unpaired surrogate device rejected on encrypt");
        NSDictionary *valid = LCUpdaterSyncEncryptDataWithIterations(
            [@"{}" dataUsingEncoding:NSUTF8StringEncoding],
            kSyncTestPassword, @"device-a",
            [NSDate dateWithTimeIntervalSince1970:kSyncTestNow],
            LCUpdaterSyncMinPBKDF2Iterations, NULL);
        NSMutableDictionary *hostile = [valid mutableCopy];
        hostile[@"device"] = surrogate;
        CHECK(!LCUpdaterSyncValidateEnvelope(hostile, NULL),
              "unpaired surrogate device envelope invalid");
        CHECK(LCUpdaterSyncDecryptEnvelope(hostile, kSyncTestPassword,
                                           NULL) == nil,
              "unpaired surrogate device decrypt fails closed");
    }
}


static void TestGistSyncEngineDecisions(void) {
    // Translation purge rotation: an existing Gist is never
    // PATCHed (its revision history would keep the removed
    // API keys decryptable); a fresh create only tombstones;
    // keys re-added after the toggle supersede the purge.
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, NO, YES,
                                          kSyncTestNow - 60,
                                          kSyncTestNow, YES, NO) ==
              LCUpdaterGistSyncPurgeRotateToNewGist,
          "purge with existing gist rotates to new gist");
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, NO, NO, 0,
                                          kSyncTestNow, YES, NO) ==
              LCUpdaterGistSyncPurgeRotateToNewGist,
          "purge rotates even when current envelope is clean (history)");
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, NO, YES,
                                          kSyncTestNow - 60,
                                          kSyncTestNow, NO, NO) ==
              LCUpdaterGistSyncPurgeTombstoneOnly,
          "purge on create only tombstones");
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, NO, YES,
                                          kSyncTestNow + 60,
                                          kSyncTestNow, YES, NO) ==
              LCUpdaterGistSyncPurgeSuperseded,
          "keys re-added after toggle supersede purge");
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, NO, YES,
                                          kSyncTestNow,
                                          kSyncTestNow, YES, NO) ==
              LCUpdaterGistSyncPurgeRotateToNewGist,
          "same-second live entry is pre-toggle and rotates");
    CHECK(LCUpdaterGistSyncPurgeActionFor(NO, NO, YES,
                                          kSyncTestNow - 60,
                                          kSyncTestNow, YES, NO) ==
              LCUpdaterGistSyncPurgeNone,
          "no purge pending does nothing");
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, YES, YES,
                                          kSyncTestNow - 60,
                                          kSyncTestNow, YES, NO) ==
              LCUpdaterGistSyncPurgeNone,
          "re-included layer cancels purge action");
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, NO, NO, 0,
                                          kSyncTestNow, YES, YES) ==
              LCUpdaterGistSyncPurgeTombstoneOnly,
          "already-purged copy does not re-rotate while cleanup retries");

    // Empty meta is not a first join when any synced-before
    // evidence survives.
    CHECK(!LCUpdaterGistSyncHasSyncedBefore(NO, 0, NO, NO),
          "no evidence means never synced");
    CHECK(LCUpdaterGistSyncHasSyncedBefore(YES, 0, NO, NO),
          "gist id is synced-before evidence");
    CHECK(LCUpdaterGistSyncHasSyncedBefore(NO, 0, YES, NO),
          "last sync date is synced-before evidence");
    CHECK(LCUpdaterGistSyncHasSyncedBefore(NO, 0, NO, YES),
          "established empty meta is synced-before evidence");
    CHECK(LCUpdaterGistSyncDeferUnseenForJoin(0, NO),
          "true first join defers unseen");
    CHECK(!LCUpdaterGistSyncDeferUnseenForJoin(0, YES),
          "empty meta after sync does not defer unseen");
    CHECK(!LCUpdaterGistSyncDeferUnseenForJoin(3, NO),
          "non-empty meta does not defer unseen");

    // Duplicate discovery throttle.
    CHECK(LCUpdaterGistSyncDuplicateCheckDue(0, 100000, 86400),
          "duplicate check due when never run");
    CHECK(!LCUpdaterGistSyncDuplicateCheckDue(100000, 100000 + 3600,
                                              86400),
          "duplicate check throttled within interval");
    CHECK(LCUpdaterGistSyncDuplicateCheckDue(100000, 100000 + 86400,
                                             86400),
          "duplicate check due after interval");
    CHECK(LCUpdaterGistSyncDuplicateCheckDue(200000, 100000, 86400),
          "duplicate check due when last stamp is in the future");

    // Account-switch delete guard.
    CHECK(LCUpdaterGistSyncMayDeleteListedCopies(YES, YES, NO, YES),
          "stored copy listed may delete listed copies");
    CHECK(LCUpdaterGistSyncMayDeleteListedCopies(YES, NO, YES, YES),
          "stored copy proven gone may delete listed copies");
    CHECK(!LCUpdaterGistSyncMayDeleteListedCopies(YES, NO, NO, YES),
          "stored copy unproven blocks listed deletion");
    CHECK(!LCUpdaterGistSyncMayDeleteListedCopies(NO, NO, NO, YES),
          "no stored id after sync blocks listed deletion");
    CHECK(LCUpdaterGistSyncMayDeleteListedCopies(NO, NO, NO, NO),
          "never synced may delete listed copies on explicit delete");

    // Apply narrowing preservation.
    CHECK(LCUpdaterGistSyncApplyPreservesLocal(NO, NO),
          "uncovered local item preserved by apply");
    CHECK(!LCUpdaterGistSyncApplyPreservesLocal(YES, NO),
          "covered local item replaced by apply");
    CHECK(!LCUpdaterGistSyncApplyPreservesLocal(NO, YES),
          "tombstoned local item deleted by apply");

    // Disable generation supersedes in-flight operations.
    CHECK(!LCUpdaterGistSyncOperationSuperseded(3, 3),
          "same generation not superseded");
    CHECK(LCUpdaterGistSyncOperationSuperseded(3, 4),
          "disable bump supersedes captured operation");
}


static void TestSyncHardening20261227(void) {
    // Gist identity: exact id/description/sole file/private.
    NSDictionary *gist = @{
        @"id" : @"abc",
        @"description" : @"LCAppUpdater Cloud Sync",
        @"public" : @NO,
        @"files" : @{@"sync.json" : @{@"content" : @"{}"}},
    };
    CHECK(LCUpdaterGistSyncGistIdentityMatches(
              gist, @"abc", @"LCAppUpdater Cloud Sync",
              @"sync.json", NO),
          "exact private gist identity matches");
    NSMutableDictionary *mutated = [gist mutableCopy];
    mutated[@"id"] = @"other";
    CHECK(!LCUpdaterGistSyncGistIdentityMatches(
              mutated, @"abc", @"LCAppUpdater Cloud Sync",
              @"sync.json", NO),
          "id mismatch rejected");
    mutated = [gist mutableCopy];
    mutated[@"description"] = @"renamed";
    CHECK(!LCUpdaterGistSyncGistIdentityMatches(
              mutated, @"abc", @"LCAppUpdater Cloud Sync",
              @"sync.json", NO),
          "description mismatch rejected");
    mutated = [gist mutableCopy];
    mutated[@"files"] = @{
        @"sync.json" : @{@"content" : @"{}"},
        @"extra.txt" : @{@"content" : @"x"},
    };
    CHECK(!LCUpdaterGistSyncGistIdentityMatches(
              mutated, @"abc", @"LCAppUpdater Cloud Sync",
              @"sync.json", NO),
          "extra file rejected");
    mutated = [gist mutableCopy];
    mutated[@"public"] = @YES;
    CHECK(!LCUpdaterGistSyncGistIdentityMatches(
              mutated, @"abc", @"LCAppUpdater Cloud Sync",
              @"sync.json", NO),
          "public rejected without allowPublic");
    CHECK(LCUpdaterGistSyncGistIdentityMatches(
              mutated, @"abc", @"LCAppUpdater Cloud Sync",
              @"sync.json", YES),
          "public exact matches only with allowPublic");

    // Purge marker binds to its purge stamp.
    CHECK(LCUpdaterGistSyncPurgeCopyStillPurged(YES, 100, 100),
          "live stamp at purge stamp still purged");
    CHECK(!LCUpdaterGistSyncPurgeCopyStillPurged(YES, 100, 101),
          "key re-uploaded after purge revokes still-purged");
    CHECK(!LCUpdaterGistSyncPurgeCopyStillPurged(NO, 100, 50),
          "invalidated marker not still purged");
    CHECK(!LCUpdaterGistSyncPurgeCopyStillPurged(YES, 0, 0),
          "legacy marker without purge stamp not still purged");

    // Cleanup completion proof.
    CHECK(LCUpdaterGistSyncCleanupComplete(NO, YES, 0, 0, 0),
          "cleanup complete when all proven");
    CHECK(!LCUpdaterGistSyncCleanupComplete(YES, YES, 0, 0, 0),
          "truncated listing not complete");
    CHECK(!LCUpdaterGistSyncCleanupComplete(NO, NO, 0, 0, 0),
          "keep unlisted not complete");
    CHECK(!LCUpdaterGistSyncCleanupComplete(NO, YES, 1, 0, 0),
          "unproven expected id not complete");
    CHECK(!LCUpdaterGistSyncCleanupComplete(NO, YES, 0, 1, 0),
          "unmerged duplicate not complete");
    CHECK(!LCUpdaterGistSyncCleanupComplete(NO, YES, 0, 0, 1),
          "failed delete not complete");

    // Account provenance.
    CHECK(LCUpdaterGistSyncAccountProvenanceFor(0, 7) ==
              LCUpdaterGistSyncAccountUnknown,
          "unrecorded account unknown");
    CHECK(LCUpdaterGistSyncAccountProvenanceFor(7, 0) ==
              LCUpdaterGistSyncAccountUnknown,
          "unfetched account unknown");
    CHECK(LCUpdaterGistSyncAccountProvenanceFor(7, 7) ==
              LCUpdaterGistSyncAccountSame,
          "same account proven");
    CHECK(LCUpdaterGistSyncAccountProvenanceFor(7, 8) ==
              LCUpdaterGistSyncAccountDifferent,
          "different account proven");

    // Future provider / enum preservation decisions.
    NSArray *known = @[ @"deepseek", @"openai", @"qwen", @"custom" ];
    CHECK(!LCUpdaterSyncTranslationValueHasUnknownProvider(
              @{@"provider" : @"openai",
                @"providers" : @{@"openai" : @{}}},
              known),
          "known provider not unknown");
    CHECK(LCUpdaterSyncTranslationValueHasUnknownProvider(
              @{@"provider" : @"futureai"}, known),
          "unknown selected provider detected");
    CHECK(LCUpdaterSyncTranslationValueHasUnknownProvider(
              @{@"provider" : @"openai",
                @"providers" : @{@"futureai" : @{}}},
              known),
          "unknown providers entry detected");
    CHECK(!LCUpdaterSyncUIPrefsValueHasUnknownEnum(
              @{@"entryMode" : @"nativeTab",
                @"browseLayout" : @"grid3",
                @"browseSort" : @"recent"}),
          "legacy enums known");
    CHECK(LCUpdaterSyncUIPrefsValueHasUnknownEnum(
              @{@"entryMode" : @"hologram"}),
          "future entryMode detected");
    CHECK(LCUpdaterSyncUIPrefsValueHasUnknownEnum(
              @{@"browseLayout" : @"masonry9"}),
          "future browseLayout detected");

    // Future fields graft without resurrecting known fields.
    NSDictionary *grafted = LCUpdaterSyncValueByPreservingUnknownFields(
        @{@"provider" : @"openai"},
        @{@"provider" : @"futureai", @"futureField" : @42},
        [NSSet setWithObject:@"provider"]);
    CHECK([grafted[@"provider"] isEqualToString:@"openai"] &&
              [grafted[@"futureField"] isEqual:@42],
          "future field preserved, known field not overwritten");
    // Order singleton grafts like translation/uiPrefs: known
    // json/repos come from the local winner, unknown future
    // fields ride through from the remote value.
    NSDictionary *orderGrafted =
        LCUpdaterSyncValueByPreservingUnknownFields(
            @{@"json" : @[ @"a" ], @"repos" : @[]},
            @{@"json" : @[ @"b" ],
              @"repos" : @[ @"c" ],
              @"futureOrderField" : @[ @"x" ]},
            [NSSet setWithArray:@[ @"json", @"repos" ]]);
    CHECK([orderGrafted[@"json"] isEqual:@[ @"a" ]] &&
              [orderGrafted[@"repos"] isEqual:@[]] &&
              [orderGrafted[@"futureOrderField"] isEqual:@[ @"x" ]],
          "order future field grafted, known lists not overwritten");

    // Dictionary keys carrying credentials are stripped;
    // innocent keys survive.
    NSDictionary *dirty = @{
        @"kind" : @"binding",
        @"id" : @"com.example.app",
        @"updatedAt" : @(kSyncTestNow - 100),
        @"deviceId" : @"device-a",
        @"value" : @{
            @"author" : @"kept",
            @"path" : @"kept",
            @"https://user:pass@example.com/x" : @"strip",
            @"sk-1234567890abcdefghij" : @"strip",
            @"api%4bey" : @"strip",
        },
    };
    NSDictionary *clean = LCUpdaterSyncSanitizedEntry(dirty);
    CHECK(clean != nil, "key-credential entry sanitizes");
    CHECK([clean[@"value"][@"author"] isEqualToString:@"kept"] &&
              [clean[@"value"][@"path"] isEqualToString:@"kept"],
          "innocent keys kept beside credential keys");
    CHECK([(NSDictionary *)clean[@"value"] count] == 2,
          "credential-carrying keys stripped");

    // Password Unicode normalization: composed and decomposed
    // spellings assess, derive and decrypt identically.
    NSString *composed = @"caf\u00e9 caf\u00e9 caf\u00e9 Tr7!x";
    NSString *decomposed = @"cafe\u0301 cafe\u0301 cafe\u0301 Tr7!x";
    CHECK([LCUpdaterSyncNormalizedPassword(decomposed)
              isEqualToString:composed],
          "decomposed password normalizes to composed");
    CHECK(LCUpdaterSyncAssessPassword(composed).score ==
              LCUpdaterSyncAssessPassword(decomposed).score,
          "assess identical across spellings");
    NSData *salt = [@"0123456789abcdef"
        dataUsingEncoding:NSUTF8StringEncoding];
    NSData *keyComposed = LCUpdaterSyncDeriveKeyData(
        composed, salt, LCUpdaterSyncMinPBKDF2Iterations, NULL);
    NSData *keyDecomposed = LCUpdaterSyncDeriveKeyData(
        decomposed, salt, LCUpdaterSyncMinPBKDF2Iterations, NULL);
    CHECK(keyComposed && [keyComposed isEqualToData:keyDecomposed],
          "derive identical across spellings");
    NSData *keyExact = LCUpdaterSyncDeriveKeyDataExact(
        decomposed, salt, LCUpdaterSyncMinPBKDF2Iterations, NULL);
    CHECK(keyExact && ![keyExact isEqualToData:keyComposed],
          "exact derive differs for legacy envelopes");
    NSData *plain = [@"hello" dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *envelope = LCUpdaterSyncEncryptDataWithIterations(
        plain, composed, @"device-a",
        [NSDate dateWithTimeIntervalSince1970:kSyncTestNow],
        LCUpdaterSyncMinPBKDF2Iterations, NULL);
    CHECK(envelope != nil, "unicode password encrypts");
    NSData *opened = LCUpdaterSyncDecryptEnvelope(
        envelope, decomposed, NULL);
    CHECK([opened isEqualToData:plain],
          "decomposed spelling decrypts composed envelope");
}


static void TestSyncMajorMinor20261227(void) {
    // Entry ids bind to identity: a crafted id cannot squat
    // on another source / repo / disabled source, and case
    // variants of one tweak source are one entry.
    NSDictionary *sourceValue = @{
        @"url" : @"https://example.com/apps.json",
        @"name" : @"Example",
    };
    LCUpdaterSyncMergeResult *sourceMerge =
        LCUpdaterSyncMergeEntries(
            @[Entry(@"source", @"crafted-id", kSyncTestNow,
                    @"dev-a", sourceValue)],
            @[], [NSDate dateWithTimeIntervalSince1970:kSyncTestNow]);
    NSDictionary *sourceEntry =
        FindEntry(sourceMerge.entries, @"source",
                  sourceMerge.entries.firstObject[@"id"]);
    CHECK(sourceEntry &&
              ![sourceEntry[@"id"] isEqualToString:@"crafted-id"] &&
              [sourceEntry[@"id"] length] == 64,
          "source id derived from source identity");

    LCUpdaterSyncMergeResult *repoMerge =
        LCUpdaterSyncMergeEntries(
            @[Entry(@"repo", @"crafted", kSyncTestNow, @"dev-a",
                    @{@"owner" : @"OctoCat", @"repo" : @"Hello"})],
            @[], [NSDate dateWithTimeIntervalSince1970:kSyncTestNow]);
    CHECK(FindEntry(repoMerge.entries, @"repo",
                    @"octocat/hello") != nil,
          "repo id derived from owner/repo");

    LCUpdaterSyncMergeResult *tweakMerge =
        LCUpdaterSyncMergeEntries(
            @[Entry(@"tweakSource", @"Example.COM/Repo", kSyncTestNow,
                    @"dev-a",
                    @{@"kind" : @"direct",
                      @"url" : @"https://example.com/repo"})],
            @[], [NSDate dateWithTimeIntervalSince1970:kSyncTestNow]);
    CHECK(FindEntry(tweakMerge.entries, @"tweakSource",
                    @"example.com/repo") != nil,
          "tweak source id lowercased");

    // Future-field graft projection: what local collect can
    // reproduce from a grafted value, so saveMeta no longer
    // reports a permanent apply mismatch.
    NSDictionary *grafted = @{
        @"enabled" : @YES,
        @"provider" : @"openai",
        @"futureFlag" : @YES,
        @"providers" : @{
            @"openai" : @{@"apiKey" : @"k", @"future" : @"x"},
            @"futureProvider" : @{@"apiKey" : @"k2"},
        },
    };
    NSDictionary *projected = LCUpdaterSyncKnownFieldsValue(
        @"translation", grafted,
        @[@"openai"]);
    CHECK(projected[@"futureFlag"] == nil &&
              projected[@"providers"][@"futureProvider"] == nil &&
              projected[@"providers"][@"openai"][@"future"] == nil &&
              [projected[@"providers"][@"openai"][@"apiKey"]
                  isEqualToString:@"k"],
          "translation projection drops future fields");
    NSDictionary *prefsProjected = LCUpdaterSyncKnownFieldsValue(
        @"uiPrefs",
        @{@"language" : @"", @"futurePref" : @1,
          @"archiveKeep" : @3},
        nil);
    CHECK(prefsProjected[@"language"] == nil &&
              prefsProjected[@"futurePref"] == nil &&
              [prefsProjected[@"archiveKeep"] isEqual:@3],
          "uiPrefs projection drops future and empty fields");

    // Probe-404 proof: manual deletion of every copy is
    // provable in the proven sync account, never on a
    // truncated or failed listing, and not in an unproven
    // account with nothing listed.
    CHECK(LCUpdaterGistSyncProbe404ProvesGone(YES, 0, NO, YES, YES),
          "probe 404 proves gone in proven account");
    CHECK(LCUpdaterGistSyncProbe404ProvesGone(NO, 1, NO, YES, YES),
          "probe 404 proves gone with listed candidates");
    CHECK(!LCUpdaterGistSyncProbe404ProvesGone(NO, 0, NO, YES, YES),
          "probe 404 unproven account empty listing");
    CHECK(LCUpdaterGistSyncProbe404ProvesGone(NO, 0, NO, YES, NO),
          "probe 404 no recorded account empty listing proves gone");
    CHECK(!LCUpdaterGistSyncProbe404ProvesGone(YES, 0, YES, YES, NO),
          "probe 404 truncated listing proves nothing");
    CHECK(!LCUpdaterGistSyncProbe404ProvesGone(YES, 1, NO, NO, NO),
          "probe 404 failed listing proves nothing");
}

static void TestBatch1a20261228(void) {
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)kSyncTestNow];
    long long day = 24 * 60 * 60;

    // NSNull members are stripped, never carried into apply's
    // NSUserDefaults write.
    NSDictionary *clean = LCUpdaterSyncSanitizedEntry(Entry(
        @"tweakSource", @"example.com/repo", kSyncTestNow, @"device-a",
        @{@"kind" : @"direct", @"url" : @"https://example.com/repo",
          @"note" : [NSNull null],
          @"tags" : @[ @"a", [NSNull null], @"b" ]}));
    CHECK((clean != nil && clean[@"value"][@"note"] == nil &&
           [clean[@"value"][@"tags"] isEqualToArray:@[ @"a", @"b" ]]),
          "NSNull members stripped from tweak value");
    CHECK(LCUpdaterSyncSanitizedEntry(Entry(
              @"follow", @"com.example.app", kSyncTestNow, @"device-a",
              @{@"x" : [NSNull null]})) == nil,
          "follow value of only NSNull dropped, not applied");

    // Bare credentials under innocent names are stripped from
    // whole-package stores; the translation apiKey survives.
    clean = LCUpdaterSyncSanitizedEntry(Entry(
        @"binding", @"com.example.app", kSyncTestNow, @"device-a",
        @{@"kind" : @"direct", @"key" : @"ghp_0123456789abcdef",
          @"value" : @"Bearer 0123456789abcdef",
          @"private" : @"0123456789abcdef"}));
    CHECK(clean != nil && clean[@"value"][@"key"] == nil &&
              clean[@"value"][@"value"] == nil &&
              clean[@"value"][@"private"] == nil &&
              [clean[@"value"][@"kind"] isEqualToString:@"direct"],
          "bare credential values stripped under innocent names");
    clean = LCUpdaterSyncSanitizedEntry(Entry(
        @"translation", @"translation", kSyncTestNow, @"device-a",
        @{@"enabled" : @YES, @"provider" : @"openai",
          @"providers" : @{@"openai" : @{
              @"apiKey" : @"sk-0123456789abcdef"}}}));
    CHECK([clean[@"value"][@"providers"][@"openai"][@"apiKey"]
              isEqualToString:@"sk-0123456789abcdef"],
          "translation apiKey exempt from bare credential strip");

    // Dropped local key trims like the sanitizer.
    LCUpdaterSyncMergeResult *result = LCUpdaterSyncMergeEntries(
        @[ Entry(@"follow", @" com.example.app ", kSyncTestNow,
                 @"device-a", @{@"x" : [NSNull null]}) ],
        nil, now);
    CHECK(result.droppedLocalEntryCount == 1 &&
              [result.droppedLocalKeys
                  containsObject:@"follow\ncom.example.app"],
          "dropped local key trimmed to sanitized identity");

    // Parse retains an expired tombstone so it can beat the
    // local live entry in the engine merge, which prunes it.
    NSDictionary *ancientLive = Entry(
        @"source", @"s9", kSyncTestNow - 400 * day, @"device-a",
        @{@"url" : @"https://z.example"});
    NSString *ancientID = LCUpdaterSyncSanitizedEntry(ancientLive)[@"id"];
    NSDictionary *payload = @{
        @"v" : @1, @"deviceId" : @"device-b",
        @"updatedAt" : @(kSyncTestNow),
        @"entries" : @[ Tombstone(@"source", ancientID,
                                  kSyncTestNow - 366 * day, @"device-b") ],
    };
    LCUpdaterSyncMergeResult *parsed =
        LCUpdaterSyncParsePayloadDictionary(payload, now, NULL);
    CHECK(parsed.entries.count == 1 &&
              [parsed.entries[0][@"deleted"] boolValue],
          "parse retains expired tombstone");
    result = LCUpdaterSyncMergeEntries(@[ ancientLive ], parsed.entries, now);
    CHECK(result.entries.count == 0 && result.prunedTombstoneCount == 1,
          "expired tombstone beats local live then prunes");

    // PayloadDictionary fails closed on dropped entries.
    CHECK(LCUpdaterSyncPayloadDictionary(
              @[ Entry(@"unknownKind", @"x", kSyncTestNow, @"device-a", @1) ],
              @"device-a", now) == nil,
          "payload dictionary nil when an entry would drop");

    // Clamped stamp freezes at the first-seen meta bound.
    NSDictionary *future = Entry(@"repo", @"r9", kSyncTestNow + 30 * day,
                                 @"device-b",
                                 @{@"owner" : @"z", @"repo" : @"r9"});
    result = LCUpdaterSyncMergeEntries(nil, @[ future ], now);
    NSDictionary *winner = FindEntry(result.entries, @"repo", @"z/r9");
    CHECK([winner[@"updatedAt"] longLongValue] == kSyncTestNow + 3600,
          "skewed entry clamped to now+1h before freeze");
    NSDictionary *futureTombstone =
        Tombstone(@"repo", @"z/r9", kSyncTestNow + 30 * day, @"device-b");
    LCUpdaterSyncMergeResult *clampedTombstone =
        LCUpdaterSyncMergeEntries(nil, @[ futureTombstone ], now);
    NSDictionary *meta = @{
        @"repo\nz/r9" :
            @{@"t" : @(kSyncTestNow), @"del" : @YES, @"d" : @"device-b"},
    };
    LCUpdaterSyncMergeResult *frozen =
        LCUpdaterSyncResultByFreezingClampedStamps(clampedTombstone, meta);
    CHECK([frozen.entries[0][@"updatedAt"] longLongValue] == kSyncTestNow,
          "clamped tombstone frozen at first-seen meta bound");
    NSDictionary *wrongMeta = @{
        @"repo\nz/r9" : @{@"t" : @(kSyncTestNow), @"h" : @"00"},
    };
    frozen = LCUpdaterSyncResultByFreezingClampedStamps(
        clampedTombstone, wrongMeta);
    CHECK([frozen.entries[0][@"updatedAt"] longLongValue] ==
              kSyncTestNow + 3600,
          "clamped stamp not frozen without matching meta state");

    // Password length counts grapheme clusters: eight emoji
    // are eight characters, not sixteen.
    NSString *emoji = @"\U0001F600\U0001F601\U0001F602\U0001F923"
                      @"\U0001F60A\U0001F60D\U0001F914\U0001F634";
    CHECK(!LCUpdaterSyncAssessPassword(emoji).isAcceptable &&
              (LCUpdaterSyncAssessPassword(emoji).issues &
               LCUpdaterSyncPasswordIssueTooShort) != 0,
          "eight emoji do not clear the 16-character exemption");
    NSMutableString *emoji16 = [NSMutableString string];
    NSArray *faces = @[ @"\U0001F600", @"\U0001F601", @"\U0001F602",
                        @"\U0001F923", @"\U0001F60A", @"\U0001F60D",
                        @"\U0001F914", @"\U0001F634" ];
    for (NSString *face in faces) {
        [emoji16 appendString:face];
        [emoji16 appendString:face];
    }
    // Sixteen graphemes but a tiled repeat of eight: the
    // repeat check may reject it; length alone must not be
    // the reason (no tooShort issue).
    CHECK((LCUpdaterSyncAssessPassword(emoji16).issues &
           LCUpdaterSyncPasswordIssueTooShort) == 0,
          "sixteen emoji graphemes pass the length floor");
}


int main(void) {
    @autoreleasepool {
        TestPasswordStrength();
        TestCrypto();
        TestMerge();
        TestSanitize();
        TestPayloadDictionary();
        TestEntriesEqualAndConflictLoss();
        TestCollectStamp();
        TestDroppedSplitAndPolicyHelpers();
        TestDroppedDecisionAndPendingCleanup();
        TestReviewFixes20261227();
        TestReviewFixesRound2();
        TestGistSyncEngineDecisions();
        TestSyncHardening20261227();
        TestSyncMajorMinor20261227();
        TestBatch1a20261228();
        if (failures) {
            NSLog(@"%d sync test(s) failed", failures);
            return 1;
        }
        NSLog(@"Sync tests passed");
        return 0;
    }
}
