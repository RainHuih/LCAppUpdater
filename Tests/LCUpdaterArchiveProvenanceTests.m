// LCAppUpdater — macOS tests for archive provenance, reuse and storage.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterArchiveStore.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import <CommonCrypto/CommonDigest.h>
#import <limits.h>
#import <math.h>

@interface LCMemoryStorage : NSObject <LCUpdaterPreferenceStorage>
@property (nonatomic, strong) NSMutableDictionary *values;
@end

@implementation LCMemoryStorage
- (instancetype)init {
    self = [super init];
    if (self) {
        _values = [NSMutableDictionary dictionary];
    }
    return self;
}
- (id)objectForKey:(NSString *)key {
    return self.values[key];
}
- (void)setObject:(id)value forKey:(NSString *)key {
    if (value) {
        self.values[key] = value;
    } else {
        [self.values removeObjectForKey:key];
    }
}
- (void)removeObjectForKey:(NSString *)key {
    [self.values removeObjectForKey:key];
}
@end

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCCheck(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

static NSString *LCSHA256(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    return hex;
}

static BOOL LCWriteData(NSString *path, NSString *text) {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent
  withIntermediateDirectories:YES
                   attributes:nil
                        error:nil];
    return [[text dataUsingEncoding:NSUTF8StringEncoding] writeToFile:path atomically:YES];
}

static NSString *LCReadText(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

static LCUpdaterArchiveIdentity *LCIdentity(NSString *app,
                                            NSString *bundle,
                                            NSString *version,
                                            NSString *source,
                                            NSString *download,
                                            NSString *scheme) {
    return [LCUpdaterArchiveIdentity identityWithAppName:app
                                        bundleIdentifier:bundle
                                                 version:version
                                               sourceURL:[NSURL URLWithString:source]
                                             downloadURL:[NSURL URLWithString:download]
                                          downloadScheme:scheme];
}

static NSDictionary *LCPersistedRecord(LCMemoryStorage *storage, NSString *key, NSString *file) {
    for (NSDictionary *entry in [storage objectForKey:key] ?: @[]) {
        if ([entry[@"file"] isEqualToString:file]) {
            return entry;
        }
    }
    return nil;
}

static void LCSetIndexEntry(LCMemoryStorage *storage, NSString *key, NSDictionary *entry) {
    NSString *file = entry[@"file"];
    NSMutableArray *entries = [[storage objectForKey:key] mutableCopy] ?: [NSMutableArray array];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSDictionary *old in entries) {
        if (![old[@"file"] isEqualToString:file]) {
            [kept addObject:old];
        }
    }
    [kept addObject:entry];
    [storage setObject:kept forKey:key];
}

int main(void) {
    int failures = 0;

    // Canonical identity distinguishes query/userinfo by hash only.
    NSURL *complex = [NSURL URLWithString:
        @"HTTPS://Example.COM:443/a/./b/../Case?Z=1&a=2&a=3&empty=&plus=a+b&sep=%2F#fragment"];
    NSString *canonical = LCUpdaterCanonicalArchiveURLString(complex);
    failures += LCCheck([canonical hasPrefix:@"https://example.com/a/Case?__lc_query_sha256="] &&
                        ![canonical containsString:@"Z=1"] &&
                        [LCUpdaterCanonicalArchiveURLStringFromString(canonical)
                            isEqualToString:canonical],
                        @"canonicalizer hashes the query and is idempotent");
    // Marker forgery: a NEW url whose literal query is the
    // marker spelling must hash that spelling, not collide
    // with the legit canonical form. Persisted validation
    // (FromString) still recognizes the stored marker.
    failures += LCCheck(
        ![LCUpdaterCanonicalArchiveURLString(
              [NSURL URLWithString:canonical])
            isEqualToString:canonical] &&
        [LCUpdaterCanonicalArchiveURLStringFromString(canonical)
            isEqualToString:canonical],
        @"new URL marker spelling hashed, persisted marker kept");
    NSString *credentialA = LCUpdaterCanonicalArchiveURLString(
        [NSURL URLWithString:@"https://user:pass-a@example.com/apps.json?token=secret-a"]);
    NSString *credentialB = LCUpdaterCanonicalArchiveURLString(
        [NSURL URLWithString:@"https://user:pass-b@example.com/apps.json?token=secret-a"]);
    NSString *credentialC = LCUpdaterCanonicalArchiveURLString(
        [NSURL URLWithString:@"https://user:pass-a@example.com/apps.json?token=secret-b"]);
    failures += LCCheck(credentialA.length && credentialB.length && credentialC.length &&
                        ![credentialA isEqualToString:credentialB] &&
                        ![credentialA isEqualToString:credentialC] &&
                        ![credentialA containsString:@"pass-a"] &&
                        ![credentialA containsString:@"secret-a"] &&
                        [LCUpdaterCanonicalArchiveURLStringFromString(credentialA)
                            isEqualToString:credentialA],
                        @"userinfo/query distinguish identity only as hashes, never plaintext");
    failures += LCCheck(
        ![LCUpdaterCanonicalArchiveURLString(
              [NSURL URLWithString:credentialA])
            isEqualToString:credentialA] &&
        [LCUpdaterCanonicalArchiveURLStringFromString(credentialA)
            isEqualToString:credentialA] &&
        // A forged-marker source URL must not match a binding
        // stored for the legit credential-bearing source.
        !LCUpdaterBindingMatchesSource(
            @{@"kind": @"json", @"url": credentialA},
            NO, nil, [NSURL URLWithString:credentialA], @"App"),
        @"userinfo marker forgery does not collide or bind");
    failures += LCCheck([LCUpdaterCanonicalArchiveURLString(
                            [NSURL URLWithString:@"file://LOCALHOST/tmp/app.ipa"])
                            isEqualToString:@"file:///tmp/app.ipa"] &&
                        LCUpdaterCanonicalArchiveURLString(
                            [NSURL URLWithString:@"file://evil.example/tmp/app.ipa"]) == nil,
                        @"file localhost normalizes to empty host; other file hosts reject");
    // Path-carried credentials hash like query/userinfo:
    // /unlock/<secret>/app.ipa must never persist the secret
    // into resume/index/assetKey, yet distinct secrets stay
    // distinct identities and the marker is idempotent only
    // on the persisted path.
    NSString *pathA = LCUpdaterCanonicalArchiveURLString(
        [NSURL URLWithString:
            @"https://example.com/unlock/SECRET-A/app.ipa"]);
    NSString *pathB = LCUpdaterCanonicalArchiveURLString(
        [NSURL URLWithString:
            @"https://example.com/unlock/SECRET-B/app.ipa"]);
    NSString *pathKV = LCUpdaterCanonicalArchiveURLString(
        [NSURL URLWithString:
            @"https://example.com/dl/token=SECRET-A/app.ipa"]);
    NSString *pathMatrix = LCUpdaterCanonicalArchiveURLString(
        [NSURL URLWithString:
            @"https://example.com/dl/app.ipa;token=SECRET-A"]);
    failures += LCCheck(
        [pathA hasPrefix:
            @"https://example.com/unlock/__lc_path_sha256="] &&
        [pathA hasSuffix:@"/app.ipa"] &&
        ![pathA containsString:@"SECRET-A"] &&
        ![pathA isEqualToString:pathB] &&
        ![pathKV containsString:@"SECRET-A"] &&
        [pathKV containsString:@"token=__lc_path_sha256="] &&
        ![pathMatrix containsString:@"SECRET-A"] &&
        [LCUpdaterCanonicalArchiveURLStringFromString(pathA)
            isEqualToString:pathA] &&
        ![LCUpdaterCanonicalArchiveURLString(
              [NSURL URLWithString:pathA])
            isEqualToString:pathA],
        @"path credential segments hashed, distinct, marker rules");
    failures += LCCheck(
        [LCUpdaterCanonicalArchiveURLString([NSURL URLWithString:
            @"https://example.com/apps/monkey/app.ipa"])
            isEqualToString:
            @"https://example.com/apps/monkey/app.ipa"],
        @"non-credential path segments untouched");
    // A3-07: empty segments must not clear the keyword
    // state — /unlock//SECRET/ persisted the secret.
    NSString *pathEmptySeg = LCUpdaterCanonicalArchiveURLString(
        [NSURL URLWithString:
            @"https://example.com/unlock//FAKESECRET9/app.ipa"]);
    NSString *pathEmptySegs = LCUpdaterCanonicalArchiveURLString(
        [NSURL URLWithString:
            @"https://example.com/token///FAKESECRET10/app.ipa"]);
    failures += LCCheck(
        ![pathEmptySeg containsString:@"FAKESECRET9"] &&
        [pathEmptySeg containsString:@"__lc_path_sha256="] &&
        ![pathEmptySegs containsString:@"FAKESECRET10"] &&
        [LCUpdaterCanonicalArchiveURLStringFromString(pathEmptySeg)
            isEqualToString:pathEmptySeg],
        @"A3-07 empty segment does not bypass path redaction");
    // A3-11: non-"://" credential shapes never persist
    // verbatim as source keys or binding values; plain
    // identities pass through untouched.
    NSDictionary *opaqueBinding = LCUpdaterSanitizedFreshAppBinding(@{
        @"kind": @"json",
        @"url": @"//user:FAKEPASS11@example.com/apps.json?sig=FAKESECRET11",
        @"sourceName": @"//user:FAKEPASS11@example.com/apps.json",
        @"appName": @"App",
        @"nested": @{@"mirror": @"/unlock/FAKESECRET12/app.ipa",
                     @"note": @"token=FAKESECRET13",
                     @"plain": @"owner/repo"},
    });
    NSString *opaqueText = [opaqueBinding description];
    failures += LCCheck(
        ![opaqueText containsString:@"FAKEPASS11"] &&
        ![opaqueText containsString:@"FAKESECRET11"] &&
        ![opaqueText containsString:@"FAKESECRET12"] &&
        ![opaqueText containsString:@"FAKESECRET13"] &&
        [opaqueBinding[@"sourceName"] isEqualToString:@"example.com"] &&
        [opaqueBinding[@"nested"][@"plain"]
            isEqualToString:@"owner/repo"] &&
        [LCUpdaterSanitizedAppBinding(opaqueBinding)
            isEqualToDictionary:opaqueBinding],
        @"A3-11 protocol-relative/relative/assignment binding scrubbed");
    failures += LCCheck(
        ![LCUpdaterNormalizedFreshSourceKey(
              @"//example.com/unlock/FAKESECRET14/apps.json")
            containsString:@"FAKESECRET14"] &&
        ![LCUpdaterNormalizedFreshSourceKey(
              @"example.com/apps.json?sig=FAKESECRET15")
            containsString:@"FAKESECRET15"] &&
        ![LCUpdaterNormalizedFreshSourceKey(
              @"https:example.com/unlock/FAKESECRET16/apps.json")
            containsString:@"FAKESECRET16"] &&
        ![LCUpdaterNormalizedFreshSourceKey(@"token:FAKESECRET17")
            containsString:@"FAKESECRET17"] &&
        [LCUpdaterNormalizedFreshSourceKey(@"owner/repo")
            isEqualToString:@"owner/repo"] &&
        [LCUpdaterNormalizedFreshSourceKey(@"example.com/apps.json")
            isEqualToString:@"example.com/apps.json"],
        @"A3-11 opaque source keys hashed, plain keys untouched");

    failures += LCCheck([LCUpdaterGitHubSourceKey(@"Owner/Repo")
                            isEqualToString:@"gh:owner/repo"] &&
                        [LCUpdaterNormalizedSourceKey(@"gh:Owner/Repo")
                            isEqualToString:@"gh:owner/repo"] &&
                        ![LCUpdaterNormalizedSourceKey(
                            @"https://user:pass@example.com/apps.json?token=secret")
                            containsString:@"secret"],
                        @"source keys normalize GitHub case and redact JSON credentials");
    failures += LCCheck(LCUpdaterBindingMatchesSource(
                            @{@"kind": @"github", @"repo": @"Owner/Repo"},
                            YES, @"owner/repo", nil, @"App") &&
                        LCUpdaterBindingMatchesSource(
                            @{@"kind": @"json",
                              @"url": @"https://EXAMPLE.com:443/apps.json?token=a",
                              @"appName": @"App"},
                            NO, nil,
                            [NSURL URLWithString:@"https://example.com/apps.json?token=a"],
                            @"app") &&
                        !LCUpdaterBindingMatchesSource(
                            @{@"kind": @"json",
                              @"url": @"https://example.com/apps.json?token=a"},
                            NO, nil,
                            [NSURL URLWithString:@"https://example.com/apps.json?token=b"],
                            @"App"),
                        @"binding identity matches GitHub case and canonical JSON query");
    NSDictionary *namedBinding = @{
        @"kind": @"json",
        @"url": @"https://example.com/apps.json",
        @"appName": @"App",
    };
    NSDictionary *unnamedBinding = @{
        @"kind": @"json",
        @"url": @"https://example.com/apps.json",
    };
    failures += LCCheck(!LCUpdaterBindingMatchesSource(
                            namedBinding, NO, nil,
                            [NSURL URLWithString:@"https://example.com/apps.json"],
                            nil) &&
                        !LCUpdaterBindingMatchesSource(
                            namedBinding, NO, nil,
                            [NSURL URLWithString:@"https://example.com/apps.json"],
                            @"") &&
                        LCUpdaterBindingMatchesSource(
                            unnamedBinding, NO, nil,
                            [NSURL URLWithString:@"https://example.com/apps.json"],
                            nil),
                        @"named binding never matches a nil or empty app name");
    NSDictionary *legacyBindings = @{
        @"Com.Example.One": @{
            @"kind": @"json",
            @"url": @"https://user:pass-one@example.com/apps.json?token=secret-one",
            @"sourceName": @"https://user:pass-one@example.com/apps.json?token=secret-one",
            @"appName": @"App",
            @"nested": @{@"mirror": @"https://user:pass-two@example.net/a.json?token=secret-two"},
        },
        @"com.example.two": @{
            @"kind": @"github",
            @"repo": @"https://user:pass-three@github.com/Owner/Repo.git?token=secret-three",
            @"sourceName": @"GitHub · Owner/Repo",
            @"appName": @"Other",
        },
        @"com.example.malformed": @"not-a-binding",
    };
    NSDictionary *sanitizedBindings = LCUpdaterSanitizedAppBindings(legacyBindings);
    NSString *sanitizedText = [sanitizedBindings description];
    failures += LCCheck(sanitizedBindings.count == 2 &&
                        sanitizedBindings[@"com.example.one"] != nil &&
                        ![sanitizedText containsString:@"pass-one"] &&
                        ![sanitizedText containsString:@"secret-one"] &&
                        ![sanitizedText containsString:@"pass-two"] &&
                        ![sanitizedText containsString:@"secret-two"] &&
                        ![sanitizedText containsString:@"pass-three"] &&
                        ![sanitizedText containsString:@"secret-three"] &&
                        [sanitizedBindings[@"com.example.one"][@"sourceName"]
                            isEqualToString:@"example.com"] &&
                        [sanitizedBindings[@"com.example.two"][@"repo"]
                            isEqualToString:@"Owner/Repo"] &&
                        [LCUpdaterSanitizedAppBindings(sanitizedBindings)
                            isEqualToDictionary:sanitizedBindings] &&
                        LCUpdaterBindingMatchesSource(
                            sanitizedBindings[@"com.example.one"], NO, nil,
                            [NSURL URLWithString:
                                @"https://user:pass-one@example.com/apps.json?token=secret-one"],
                            @"app") &&
                        LCUpdaterBindingMatchesSource(
                            sanitizedBindings[@"com.example.two"], YES,
                            @"owner/repo", nil, @"Other"),
                        @"all legacy bindings migrate without plaintext credentials");
    failures += LCCheck(
        LCUpdaterSanitizedAppBindings(@{
            @" Com.Example.Padded ": @{
                @"kind": @"json",
                @"url": @"https://example.com/apps.json",
            },
        })[@"com.example.padded"] != nil,
        @"sanitized binding keys are trimmed");
    failures += LCCheck(LCUpdaterNormalizedDeclaredSize(@0) == nil &&
                        LCUpdaterNormalizedDeclaredSize(@2.5) == nil &&
                        [LCUpdaterNormalizedDeclaredSize(@123.0) isEqualToNumber:@123] &&
                        [LCUpdaterNormalizedDeclaredSize(@"123") isEqualToNumber:@123] &&
                        LCUpdaterNormalizedDeclaredSize(@"12.5") == nil &&
                        LCUpdaterNormalizedDeclaredSize(@YES) == nil &&
                        [LCUpdaterNormalizedDeclaredSize(@(LLONG_MAX))
                            isEqualToNumber:@(LLONG_MAX)] &&
                        LCUpdaterNormalizedDeclaredSize(@9223372036854775808.0) == nil &&
                        [LCUpdaterNormalizedDeclaredSize(@"9223372036854775807")
                            isEqualToNumber:@(LLONG_MAX)] &&
                        LCUpdaterNormalizedDeclaredSize(@"9223372036854775808") == nil &&
                        LCUpdaterNormalizedDeclaredSHA256(@"not-hex") == nil &&
                        LCUpdaterNormalizedDeclaredSHA256(
                            @"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA").length == 64,
                        @"declared size/SHA normalization drops invalid advisory facts");
    failures += LCCheck(
        [LCUpdaterDeclaredSizeFromDictionary(@{@"size": @100, @"fileSize": @200})
            isEqualToNumber:@100] &&
        LCUpdaterDeclaredSizeFromDictionary(@{@"fileSize": @200}) == nil &&
        LCUpdaterDeclaredSizeFromDictionary(@{@"downloadSize": @"300"}) == nil &&
        LCUpdaterDeclaredSizeFromDictionary(
            @{@"size": @0, @"fileSize": @200, @"downloadSize": @300}) == nil &&
        LCUpdaterDeclaredSizeFromDictionary(
            @{@"size": @2.5, @"downloadSize": @YES}) == nil &&
        LCUpdaterDeclaredSizeFromDictionary(@{@"size": @-1}) == nil &&
        LCUpdaterDeclaredSizeFromDictionary(@{}) == nil &&
        LCUpdaterDeclaredSizeFromDictionary(nil) == nil,
        @"verification size reads canonical size only, alternates never verify");
    failures += LCCheck(
        [LCUpdaterDisplayDeclaredSizeFromDictionary(
            @{@"size": @100, @"fileSize": @200}) isEqualToNumber:@100] &&
        [LCUpdaterDisplayDeclaredSizeFromDictionary(@{@"fileSize": @200})
            isEqualToNumber:@200] &&
        [LCUpdaterDisplayDeclaredSizeFromDictionary(
            @{@"downloadSize": @"300"}) isEqualToNumber:@300] &&
        [LCUpdaterDisplayDeclaredSizeFromDictionary(
            @{@"size": @0, @"fileSize": @200, @"downloadSize": @300})
            isEqualToNumber:@200] &&
        LCUpdaterDisplayDeclaredSizeFromDictionary(
            @{@"size": @2.5, @"downloadSize": @YES}) == nil &&
        LCUpdaterDisplayDeclaredSizeFromDictionary(@{}) == nil &&
        LCUpdaterDisplayDeclaredSizeFromDictionary(nil) == nil,
        @"display size reads size/fileSize/downloadSize, invalid values fall through");
    failures += LCCheck([LCUpdaterCanonicalArchiveURLString(
                            [NSURL URLWithString:@"http://Example.com:8080/a//b/%2E%2E/c"]) isEqualToString:
                            @"http://example.com:8080/a//b/%2E%2E/c"],
                        @"canonicalizer keeps nondefault ports, repeated slashes and encoded dot segments");
    failures += LCCheck([LCUpdaterCanonicalArchiveURLString(
                            [NSURL URLWithString:@"https://example.com/a#frag#tail"]) isEqualToString:
                            @"https://example.com/a"],
                        @"canonicalizer ignores the fragment");
    failures += LCCheck(LCUpdaterCanonicalArchiveURLString(nil) == nil &&
                        LCUpdaterCanonicalArchiveURLString([NSURL URLWithString:@"/relative"]) == nil &&
                        LCUpdaterCanonicalArchiveURLString([NSURL URLWithString:@"https:///missing"]) == nil,
                        @"canonicalizer rejects missing, relative and hostless HTTP identities");

    NSString *archiveDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"LCUpdaterArchiveTests-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:archiveDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    LCMemoryStorage *storage = [[LCMemoryStorage alloc] init];
    NSString *indexKey = @"LCAppUpdaterDownloadedIPAs";
    LCUpdaterArchiveStore *store =
        [[LCUpdaterArchiveStore alloc] initWithArchiveDirectory:archiveDir
                                                         storage:storage
                                                indexDefaultsKey:indexKey];

    LCUpdaterArchiveIdentity *identityA =
        LCIdentity(@"Community", @"com.example.community", @"1.0",
                   @"https://alpha.example/apps.json",
                   @"https://cdn.example/app.ipa?channel=stable",
                   @"https");
    LCUpdaterArchiveIdentity *identityAEquivalent =
        LCIdentity(@"Community", @"com.example.community", @"1.0",
                   @"HTTPS://ALPHA.EXAMPLE:443/x/../apps.json#frag",
                   @"HTTPS://CDN.EXAMPLE:443/app.ipa?channel=stable",
                   @"HTTPS");
    failures += LCCheck(identityA.isValid &&
                        [identityA.slotFileName isEqualToString:identityAEquivalent.slotFileName],
                        @"canonical URL variants resolve to the same provenance slot");
    failures += LCCheck([identityA.slotFileName hasPrefix:@"origin_"] &&
                        ![identityA.slotFileName containsString:@"/"],
                        @"provenance slot has a new prefix and is contained");

    NSString *dataA = @"ALPHA_DATA_1234";
    NSString *shaA = LCSHA256([dataA dataUsingEncoding:NSUTF8StringEncoding]);
    NSString *stagedA = [archiveDir stringByAppendingPathComponent:@"a.part"];
    LCWriteData(stagedA, dataA);
    NSURL *finalA = nil;
    NSError *commitError = nil;
    BOOL committedA =
        [store commitStagedFileAtPath:stagedA identity:identityA
                          declaredSize:@(dataA.length)
                         declaredSHA256:shaA
                              finalURL:&finalA
                                 error:&commitError];
    NSDictionary *recordA = LCPersistedRecord(storage, indexKey, identityA.slotFileName);
    failures += LCCheck(committedA && finalA.isFileURL &&
                        [LCReadText(finalA.path) isEqualToString:dataA],
                        @"verified staging file publishes to the identity slot");
    failures += LCCheck([recordA[LCUpdaterArchiveIndexSchemaKey] integerValue] ==
                            LCUpdaterArchiveProvenanceSchemaVersion &&
                        [recordA[@"actualSHA256"] isEqualToString:shaA] &&
                        [recordA[@"declaredSHA256"] isEqualToString:shaA] &&
                        [recordA[@"actualSize"] isEqualToNumber:@(dataA.length)] &&
                        [recordA[@"canonicalSourceURL"] isEqualToString:identityA.canonicalSourceURL] &&
                        [recordA[@"canonicalDownloadURL"] isEqualToString:identityA.canonicalDownloadURL],
                        @"commit records versioned origin identity and actual content digest");

    LCUpdaterArchiveLookupResult *lookupA =
        [store lookupReusableArchiveForIdentity:identityA
                                   expectedSize:@(dataA.length)
                                 expectedSHA256:shaA];
    failures += LCCheck(lookupA.status == LCUpdaterArchiveStoreLookupReusable &&
                        [lookupA.fileURL.path isEqualToString:finalA.path],
                        @"exact provenance and compatible declared facts reuse the archive");
    failures += LCCheck([store lookupReusableArchiveForIdentity:identityA
                                                  expectedSize:@(dataA.length + 1)
                                                expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupReusable &&
                        [store lookupReusableArchiveForIdentity:identityA
                                                  expectedSize:nil
                                                expectedSHA256:@"0000000000000000000000000000000000000000000000000000000000000000"].status ==
                            LCUpdaterArchiveStoreLookupContentConflict,
                        @"declared size mismatch alone reuses (warns at confirm); trusted digest conflict rejects reuse without deleting");
    // Commit with a wrong declared size succeeds and reuses;
    // declared SHA-256 remains a hard rejection.
    LCUpdaterArchiveIdentity *identitySizeWarn =
        LCIdentity(@"SizeWarn", @"com.example.sizewarn", @"1.0",
                   @"https://sizewarn.example/apps.json",
                   @"https://cdn.example/sizewarn.ipa", @"https");
    NSString *stagedSizeWarn =
        [archiveDir stringByAppendingPathComponent:@"sizewarn.part"];
    LCWriteData(stagedSizeWarn, @"SIZE_WARN_DATA");
    NSURL *finalSizeWarn = nil;
    failures += LCCheck([store commitStagedFileAtPath:stagedSizeWarn
                                             identity:identitySizeWarn
                                         declaredSize:@999999
                                       declaredSHA256:nil
                                             finalURL:&finalSizeWarn
                                                error:nil] &&
                        finalSizeWarn &&
                        [store lookupReusableArchiveForIdentity:identitySizeWarn
                                                   expectedSize:@999999
                                                 expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupReusable,
                        @"wrong declared size commits and reuses (warn-only)");
    NSString *stagedBadSHA =
        [archiveDir stringByAppendingPathComponent:@"badsha.part"];
    LCWriteData(stagedBadSHA, @"BAD_SHA_DATA");
    failures += LCCheck(![store commitStagedFileAtPath:stagedBadSHA
                                              identity:identitySizeWarn
                                          declaredSize:nil
                                        declaredSHA256:@"0000000000000000000000000000000000000000000000000000000000000000"
                                              finalURL:nil
                                                 error:nil],
                        @"declared SHA-256 mismatch still rejects commit");

    LCUpdaterArchiveIdentity *identityB =
        LCIdentity(@"Community", @"com.example.community", @"1.0",
                   @"https://beta.example/apps.json",
                   @"https://cdn.example/app.ipa?channel=stable",
                   @"https");
    failures += LCCheck(![identityA.slotFileName isEqualToString:identityB.slotFileName] &&
                        [store lookupReusableArchiveForIdentity:identityB
                                                   expectedSize:nil
                                                 expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupMiss,
                        @"different source with the same download URL is a cache miss");
    NSString *dataB = @"BRAVO_DATA_9999";
    NSString *shaB = LCSHA256([dataB dataUsingEncoding:NSUTF8StringEncoding]);
    NSString *stagedB = [archiveDir stringByAppendingPathComponent:@"b.part"];
    LCWriteData(stagedB, dataB);
    NSURL *finalB = nil;
    BOOL committedB =
        [store commitStagedFileAtPath:stagedB identity:identityB
                          declaredSize:@(dataB.length)
                         declaredSHA256:shaB
                              finalURL:&finalB
                                 error:nil];
    failures += LCCheck(committedB &&
                        ![finalA.path isEqualToString:finalB.path] &&
                        [LCReadText(finalA.path) isEqualToString:dataA] &&
                        [LCReadText(finalB.path) isEqualToString:dataB],
                        @"publishing origin B coexists with origin A and leaves A unchanged");
    failures += LCCheck([LCPersistedRecord(storage, indexKey, identityB.slotFileName)[@"actualSHA256"]
                            isEqualToString:shaB],
                        @"origin B records its own actual digest");

    LCUpdaterArchiveIdentity *identitySameSourceDownloadA =
        LCIdentity(@"Community", @"com.example.community", @"1.0",
                   @"https://gamma.example/apps.json",
                   @"https://cdn.example/app-a.ipa", @"https");
    LCUpdaterArchiveIdentity *identitySameSourceDownloadB =
        LCIdentity(@"Community", @"com.example.community", @"1.0",
                   @"https://gamma.example/apps.json",
                   @"https://cdn.example/app-b.ipa", @"https");
    failures += LCCheck(![identitySameSourceDownloadA.slotFileName
                            isEqualToString:identitySameSourceDownloadB.slotFileName],
                        @"changing only the download URL changes the provenance slot");
    NSString *dataDownloadA = @"DOWNLOAD_A_BYTES";
    NSString *shaDownloadA = LCSHA256([dataDownloadA dataUsingEncoding:NSUTF8StringEncoding]);
    NSString *stagedDownloadA = [archiveDir stringByAppendingPathComponent:@"download-a.part"];
    LCWriteData(stagedDownloadA, dataDownloadA);
    NSURL *finalDownloadA = nil;
    BOOL committedDownloadA =
        [store commitStagedFileAtPath:stagedDownloadA identity:identitySameSourceDownloadA
                         declaredSize:@(dataDownloadA.length)
                       declaredSHA256:shaDownloadA
                            finalURL:&finalDownloadA
                               error:nil];
    NSDictionary *recordDownloadA =
        LCPersistedRecord(storage, indexKey, identitySameSourceDownloadA.slotFileName);
    failures += LCCheck(committedDownloadA &&
                        [recordDownloadA[@"canonicalDownloadURL"]
                            isEqualToString:identitySameSourceDownloadA.canonicalDownloadURL] &&
                        [LCReadText(finalDownloadA.path) isEqualToString:dataDownloadA],
                        @"same-source A publishes its download-bound archive");
    failures += LCCheck([store lookupReusableArchiveForIdentity:identitySameSourceDownloadB
                                                  expectedSize:nil
                                                expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupMiss &&
                        [LCReadText(finalDownloadA.path) isEqualToString:dataDownloadA] &&
                        [[store indexEntryForFileName:identitySameSourceDownloadA.slotFileName]
                            isEqualToDictionary:recordDownloadA],
                        @"same-source B is a miss before publication and preserves A");
    NSString *dataDownloadB = @"DOWNLOAD_B_BYTES";
    NSString *shaDownloadB = LCSHA256([dataDownloadB dataUsingEncoding:NSUTF8StringEncoding]);
    NSString *stagedDownloadB = [archiveDir stringByAppendingPathComponent:@"download-b.part"];
    LCWriteData(stagedDownloadB, dataDownloadB);
    NSURL *finalDownloadB = nil;
    BOOL committedDownloadB =
        [store commitStagedFileAtPath:stagedDownloadB identity:identitySameSourceDownloadB
                         declaredSize:@(dataDownloadB.length)
                       declaredSHA256:shaDownloadB
                            finalURL:&finalDownloadB
                               error:nil];
    failures += LCCheck(committedDownloadB &&
                        ![finalDownloadA.path isEqualToString:finalDownloadB.path] &&
                        [LCReadText(finalDownloadA.path) isEqualToString:dataDownloadA] &&
                        [LCReadText(finalDownloadB.path) isEqualToString:dataDownloadB] &&
                        [[store indexEntryForFileName:identitySameSourceDownloadA.slotFileName]
                            isEqualToDictionary:recordDownloadA] &&
                        [store lookupReusableArchiveForIdentity:identitySameSourceDownloadA
                                                  expectedSize:nil
                                                expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupReusable,
                        @"same-source A/B download URLs publish independently and preserve A reuse");

    LCUpdaterArchiveIdentity *identityDifferentSourceDownload =
        LCIdentity(@"Community", @"com.example.community", @"1.0",
                   @"https://delta.example/apps.json",
                   @"https://cdn.example/delta.ipa", @"https");
    NSString *dataDelta = @"DELTA_DATA_4321";
    NSString *shaDelta = LCSHA256([dataDelta dataUsingEncoding:NSUTF8StringEncoding]);
    NSString *stagedDelta = [archiveDir stringByAppendingPathComponent:@"delta.part"];
    LCWriteData(stagedDelta, dataDelta);
    NSURL *finalDelta = nil;
    BOOL committedDelta =
        [store commitStagedFileAtPath:stagedDelta identity:identityDifferentSourceDownload
                         declaredSize:@(dataDelta.length)
                       declaredSHA256:shaDelta
                            finalURL:&finalDelta
                               error:nil];
    failures += LCCheck(committedDelta &&
                        ![identityDifferentSourceDownload.slotFileName
                            isEqualToString:identityA.slotFileName] &&
                        ![finalDelta.path isEqualToString:finalA.path] &&
                        [LCReadText(finalA.path) isEqualToString:dataA] &&
                        [LCReadText(finalDelta.path) isEqualToString:dataDelta],
                        @"different source and download URL reproduce the A/B origin isolation");

    NSString *dataANew = @"ALPHA_NEW__5678";
    NSString *shaANew = LCSHA256([dataANew dataUsingEncoding:NSUTF8StringEncoding]);
    NSString *stagedANew = [archiveDir stringByAppendingPathComponent:@"anew.part"];
    LCWriteData(stagedANew, dataANew);
    NSURL *finalANew = nil;
    BOOL committedANew =
        [store commitStagedFileAtPath:stagedANew identity:identityA
                          declaredSize:@(dataANew.length)
                         declaredSHA256:shaANew
                              finalURL:&finalANew
                                 error:nil];
    failures += LCCheck(committedANew &&
                        [finalANew.path isEqualToString:finalA.path] &&
                        [LCReadText(finalB.path) isEqualToString:dataB] &&
                        [LCPersistedRecord(storage, indexKey, identityA.slotFileName)[@"actualSHA256"]
                            isEqualToString:shaANew],
                        @"same-origin replacement updates only that origin slot");

    NSString *badStaged = [archiveDir stringByAppendingPathComponent:@"bad.part"];
    LCWriteData(badStaged, @"INVALID_REPLACEMENT");
    NSError *badCommitError = nil;
    NSURL *badFinal = nil;
    BOOL badCommit =
        [store commitStagedFileAtPath:badStaged identity:identityA
                          declaredSize:nil
                         declaredSHA256:shaANew
                              finalURL:&badFinal
                                 error:&badCommitError];
    failures += LCCheck(!badCommit && badCommitError != nil &&
                        [LCReadText(finalA.path) isEqualToString:dataANew],
                        @"declared SHA conflict fails publication and preserves the owned slot");
    LCUpdaterArchiveRecord *badRecord = [[LCUpdaterArchiveRecord alloc] init];
    badRecord.schemaVersion = LCUpdaterArchiveProvenanceSchemaVersion;
    badRecord.file = identityA.slotFileName;
    badRecord.appName = identityA.appName;
    badRecord.bundleIdentifier = identityA.bundleIdentifier;
    badRecord.version = identityA.version;
    badRecord.canonicalSourceURL = identityA.canonicalSourceURL;
    badRecord.canonicalDownloadURL = identityA.canonicalDownloadURL;
    badRecord.downloadScheme = identityA.downloadScheme;
    badRecord.actualSize = @(dataANew.length);
    badRecord.actualSHA256 = shaANew;
    NSMutableDictionary *mutated = [badRecord.dictionaryValue mutableCopy];
    NSString *slotA = identityA.slotFileName;

    NSMutableDictionary *legacyRecord = [mutated mutableCopy];
    [legacyRecord removeObjectForKey:LCUpdaterArchiveIndexSchemaKey];
    failures += LCCheck(LCUpdaterCompareArchiveRecord(legacyRecord, identityA, slotA) ==
                            LCUpdaterArchiveProvenanceMatchLegacy,
                        @"legacy index record is classified separately");
    NSMutableDictionary *unknownSchema = [mutated mutableCopy];
    unknownSchema[LCUpdaterArchiveIndexSchemaKey] = @99;
    failures += LCCheck(LCUpdaterCompareArchiveRecord(unknownSchema, identityA, slotA) ==
                            LCUpdaterArchiveProvenanceMatchUnknownSchema,
                        @"unknown schema is a miss rather than migration");
    NSMutableDictionary *tupleMismatch = [mutated mutableCopy];
    tupleMismatch[@"appName"] = @"Other";
    failures += LCCheck(LCUpdaterCompareArchiveRecord(tupleMismatch, identityA, slotA) ==
                            LCUpdaterArchiveProvenanceMatchTupleMismatch,
                        @"tuple mismatch is rejected");
    NSMutableDictionary *originMismatch = [mutated mutableCopy];
    originMismatch[@"canonicalSourceURL"] = @"https://other.example/apps.json";
    failures += LCCheck(LCUpdaterCompareArchiveRecord(originMismatch, identityA, slotA) ==
                            LCUpdaterArchiveProvenanceMatchOriginMismatch,
                        @"source/download mismatch is rejected");
    NSMutableDictionary *slotMismatch = [mutated mutableCopy];
    slotMismatch[@"file"] = @"origin_other.ipa";
    failures += LCCheck(LCUpdaterCompareArchiveRecord(slotMismatch, identityA, slotA) ==
                            LCUpdaterArchiveProvenanceMatchSlotMismatch,
                        @"index/slot filename mismatch is rejected");
    NSMutableDictionary *malformedRecord = [mutated mutableCopy];
    malformedRecord[@"canonicalDownloadURL"] = @"";
    failures += LCCheck(LCUpdaterCompareArchiveRecord(malformedRecord, identityA, slotA) ==
                            LCUpdaterArchiveProvenanceMatchMalformed,
                        @"malformed provenance record is rejected");

    // Malformed schema-2 records with invalid digests or fractional
    // schema/size values are cache misses. The manager's provenance-miss
    // signal must stay YES so the existing file is never classified as
    // provenance-matched corruption and deleted before re-download.
    LCUpdaterArchiveIdentity *identityMalformed =
        LCIdentity(@"Malformed", @"com.example.malformed", @"1.0",
                   @"https://malformed.example/apps.json",
                   @"https://cdn.example/malformed.ipa", @"https");
    NSString *malformedData = @"MALFORMED_KEEP_ME";
    NSString *malformedSHA = LCSHA256([malformedData dataUsingEncoding:NSUTF8StringEncoding]);
    NSString *malformedPath =
        [archiveDir stringByAppendingPathComponent:identityMalformed.slotFileName];
    LCWriteData(malformedPath, malformedData);
    NSDictionary *validMalformedRecord = @{
        LCUpdaterArchiveIndexSchemaKey: @(LCUpdaterArchiveProvenanceSchemaVersion),
        @"file": identityMalformed.slotFileName,
        @"appName": identityMalformed.appName,
        @"bundleIdentifier": identityMalformed.bundleIdentifier,
        @"version": identityMalformed.version,
        @"canonicalSourceURL": identityMalformed.canonicalSourceURL,
        @"canonicalDownloadURL": identityMalformed.canonicalDownloadURL,
        @"downloadScheme": identityMalformed.downloadScheme,
        @"actualSize": @(malformedData.length),
        @"actualSHA256": malformedSHA
    };
    NSString *invalidDigest = [@"" stringByPaddingToLength:64
                                                withString:@"Z"
                                           startingAtIndex:0];

    NSMutableDictionary *badDigestRecord = [validMalformedRecord mutableCopy];
    badDigestRecord[@"actualSHA256"] = invalidDigest;
    LCSetIndexEntry(storage, indexKey, badDigestRecord);
    LCUpdaterArchiveLookupResult *badDigestLookup =
        [store lookupReusableArchiveForIdentity:identityMalformed
                                   expectedSize:nil expectedSHA256:nil];
    failures += LCCheck(badDigestLookup.status == LCUpdaterArchiveStoreLookupMiss &&
                        badDigestLookup.provenanceMatch == LCUpdaterArchiveProvenanceMatchMalformed &&
                        badDigestLookup.provenanceMiss &&
                        [LCReadText(malformedPath) isEqualToString:malformedData],
                        @"non-hex actual digest is a safe miss and preserves the archive");

    NSMutableDictionary *fractionalSchemaRecord = [validMalformedRecord mutableCopy];
    fractionalSchemaRecord[LCUpdaterArchiveIndexSchemaKey] = @2.5;
    LCSetIndexEntry(storage, indexKey, fractionalSchemaRecord);
    LCUpdaterArchiveLookupResult *fractionalSchemaLookup =
        [store lookupReusableArchiveForIdentity:identityMalformed
                                   expectedSize:nil expectedSHA256:nil];
    failures += LCCheck(fractionalSchemaLookup.status == LCUpdaterArchiveStoreLookupMiss &&
                        fractionalSchemaLookup.provenanceMiss &&
                        [LCReadText(malformedPath) isEqualToString:malformedData],
                        @"fractional schema value is a safe miss and preserves the archive");

    NSMutableDictionary *fractionalSizeRecord = [validMalformedRecord mutableCopy];
    fractionalSizeRecord[@"actualSize"] = @(malformedData.length + 0.5);
    LCSetIndexEntry(storage, indexKey, fractionalSizeRecord);
    LCUpdaterArchiveLookupResult *fractionalSizeLookup =
        [store lookupReusableArchiveForIdentity:identityMalformed
                                   expectedSize:nil expectedSHA256:nil];
    failures += LCCheck(fractionalSizeLookup.status == LCUpdaterArchiveStoreLookupMiss &&
                        fractionalSizeLookup.provenanceMiss &&
                        [LCReadText(malformedPath) isEqualToString:malformedData],
                        @"fractional actual size is a safe miss and preserves the archive");

    NSMutableDictionary *fractionalDeclaredSizeRecord = [validMalformedRecord mutableCopy];
    fractionalDeclaredSizeRecord[@"declaredSize"] = @(malformedData.length + 0.5);
    LCSetIndexEntry(storage, indexKey, fractionalDeclaredSizeRecord);
    LCUpdaterArchiveLookupResult *fractionalDeclaredSizeLookup =
        [store lookupReusableArchiveForIdentity:identityMalformed
                                   expectedSize:nil expectedSHA256:nil];
    failures += LCCheck(fractionalDeclaredSizeLookup.status == LCUpdaterArchiveStoreLookupReusable &&
                        [LCReadText(malformedPath) isEqualToString:malformedData],
                        @"fractional declared size is dropped; sound actual facts still reuse");

    LCSetIndexEntry(storage, indexKey, validMalformedRecord);
    failures += LCCheck([store lookupReusableArchiveForIdentity:identityMalformed
                                                  expectedSize:nil expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupReusable,
                        @"valid schema-2 record with hex digest and integral size still reuses");

    // Legacy tuple files and their old index records stay byte-for-byte intact.
    NSString *legacyName = @"Community_12345678_1.0.ipa";
    NSString *legacyPath = [archiveDir stringByAppendingPathComponent:legacyName];
    NSString *legacyData = @"LEGACY_KEEP_ME";
    LCWriteData(legacyPath, legacyData);
    NSDictionary *legacyEntry = @{@"file": legacyName,
                                  @"bundleIdentifier": @"com.example.community",
                                  @"appName": @"Community",
                                  @"version": @"1.0",
                                  @"size": @(legacyData.length),
                                  @"sha256": LCSHA256([legacyData dataUsingEncoding:NSUTF8StringEncoding])};
    NSMutableArray *entries = [[storage objectForKey:indexKey] mutableCopy] ?: [NSMutableArray array];
    [entries addObject:legacyEntry];
    [storage setObject:entries forKey:indexKey];
    LCUpdaterArchiveIdentity *identityLegacy =
        LCIdentity(@"Community", @"com.example.community", @"2.0",
                   @"https://legacy.example/apps.json",
                   @"https://cdn.example/legacy.ipa", @"https");
    LCUpdaterArchiveLookupResult *legacyLookup =
        [store lookupReusableArchiveForIdentity:identityLegacy
                                   expectedSize:nil expectedSHA256:nil];
    failures += LCCheck(legacyLookup.status == LCUpdaterArchiveStoreLookupMiss &&
                        [LCReadText(legacyPath) isEqualToString:legacyData] &&
                        [[store indexEntryForFileName:legacyName] isEqualToDictionary:legacyEntry],
                        @"missing legacy provenance is a miss and preserves file and record");
    failures += LCCheck([store verifyExplicitArchiveAtPath:legacyPath
                                             expectedSize:@(legacyData.length)
                                           expectedSHA256:legacyEntry[@"sha256"]
                                                    error:nil] &&
                        [LCReadText(legacyPath) isEqualToString:legacyData],
                        @"explicit selection verifies its own facts without creating provenance");

    // An unindexed file whose name looks like a provenance slot is not cache.
    LCUpdaterArchiveIdentity *identityUnindexed =
        LCIdentity(@"Unindexed", @"com.example.unindexed", @"1.0",
                   @"https://unindexed.example/apps.json",
                   @"https://cdn.example/unindexed.ipa", @"https");
    NSString *unindexedPath =
        [archiveDir stringByAppendingPathComponent:identityUnindexed.slotFileName];
    LCWriteData(unindexedPath, @"UNINDEXED_BYTES");
    failures += LCCheck([store lookupReusableArchiveForIdentity:identityUnindexed
                                                  expectedSize:nil expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupMiss &&
                        [LCReadText(unindexedPath) isEqualToString:@"UNINDEXED_BYTES"],
                        @"unindexed provenance-looking filename is never automatic cache");

    // Unknown-schema entries are not rewritten or treated as content failures.
    LCUpdaterArchiveIdentity *identitySchema =
        LCIdentity(@"Schema", @"com.example.schema", @"1.0",
                   @"https://schema.example/apps.json",
                   @"https://cdn.example/schema.ipa", @"https");
    NSString *schemaPath =
        [archiveDir stringByAppendingPathComponent:identitySchema.slotFileName];
    LCWriteData(schemaPath, @"SCHEMA_BYTES");
    NSDictionary *schemaEntry = @{LCUpdaterArchiveIndexSchemaKey: @99,
                                  @"file": identitySchema.slotFileName,
                                  @"appName": @"Schema",
                                  @"version": @"1.0",
                                  @"canonicalSourceURL": identitySchema.canonicalSourceURL,
                                  @"canonicalDownloadURL": identitySchema.canonicalDownloadURL,
                                  @"downloadScheme": @"https",
                                  @"actualSize": @12,
                                  @"actualSHA256": LCSHA256([@"SCHEMA_BYTES" dataUsingEncoding:NSUTF8StringEncoding])};
    entries = [[storage objectForKey:indexKey] mutableCopy];
    [entries addObject:schemaEntry];
    [storage setObject:entries forKey:indexKey];
    failures += LCCheck([store lookupReusableArchiveForIdentity:identitySchema
                                                  expectedSize:nil expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupMiss &&
                        [[store indexEntryForFileName:identitySchema.slotFileName]
                            isEqualToDictionary:schemaEntry],
                        @"unknown schema remains untouched and unusable");

    // Current digest verification re-hashes queued content even when URLs and
    // size are unchanged; the documented unchanged-URL/no-digest boundary is
    // only that lookup alone cannot detect the byte change.
    LCUpdaterArchiveIdentity *identityRehash =
        LCIdentity(@"Rehash", @"com.example.rehash", @"1.0",
                   @"https://rehash.example/apps.json",
                   @"https://cdn.example/rehash.ipa", @"https");
    NSString *rehashStage = [archiveDir stringByAppendingPathComponent:@"rehash.part"];
    LCWriteData(rehashStage, @"HASH_ONE_123456");
    NSURL *rehashFinal = nil;
    [store commitStagedFileAtPath:rehashStage identity:identityRehash
                     declaredSize:nil declaredSHA256:nil
                          finalURL:&rehashFinal error:nil];
    LCWriteData(rehashFinal.path, @"HASH_TWO_654321");
    NSURL *verifiedURL = nil;
    NSError *verifyError = nil;
    BOOL rehashed = [store verifyQueuedArchiveForIdentity:identityRehash
                                             expectedSize:nil expectedSHA256:nil
                                                  fileURL:&verifiedURL error:&verifyError];
    failures += LCCheck(!rehashed && verifyError != nil && verifiedURL == nil &&
                        [LCReadText(rehashFinal.path) isEqualToString:@"HASH_TWO_654321"],
                        @"queued verification recomputes the actual digest without deleting changed bytes");

    // Symlink and traversal checks fail closed and never touch outside files.
    NSString *outsidePath = [archiveDir.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:[@"outside-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    LCWriteData(outsidePath, @"OUTSIDE_SECRET");
    LCUpdaterArchiveIdentity *identityLink =
        LCIdentity(@"Link", @"com.example.link", @"1.0",
                   @"https://link.example/apps.json",
                   @"https://cdn.example/link.ipa", @"https");
    NSString *linkStage = [archiveDir stringByAppendingPathComponent:@"link.part"];
    LCWriteData(linkStage, @"LINK_OWNED_DATA");
    NSURL *linkFinal = nil;
    [store commitStagedFileAtPath:linkStage identity:identityLink
                     declaredSize:nil declaredSHA256:nil
                          finalURL:&linkFinal error:nil];
    [[NSFileManager defaultManager] removeItemAtPath:linkFinal.path error:nil];
    [[NSFileManager defaultManager] createSymbolicLinkAtPath:linkFinal.path
                                         withDestinationPath:outsidePath error:nil];
    LCUpdaterArchiveLookupResult *unsafe =
        [store lookupReusableArchiveForIdentity:identityLink expectedSize:nil expectedSHA256:nil];
    failures += LCCheck(unsafe.status == LCUpdaterArchiveStoreLookupUnsafePath &&
                        [LCReadText(outsidePath) isEqualToString:@"OUTSIDE_SECRET"],
                        @"symlinked provenance slot is unsafe and outside content is untouched");
    failures += LCCheck(![store verifyExplicitArchiveAtPath:
                            [archiveDir stringByAppendingPathComponent:@"../outside.ipa"]
                                                       expectedSize:nil expectedSHA256:nil error:nil] &&
                        ![store verifyExplicitArchiveAtPath:linkFinal.path
                                               expectedSize:nil expectedSHA256:nil error:nil],
                        @"explicit file verification rejects traversal and symlink paths");
    [[NSFileManager defaultManager] removeItemAtPath:outsidePath error:nil];

    // Altered signed query changes origin identity even with the same tuple/download.
    LCUpdaterArchiveIdentity *identityQueryB =
        LCIdentity(@"Community", @"com.example.community", @"1.0",
                   @"https://alpha.example/apps.json?token=b",
                   @"https://cdn.example/app.ipa?channel=stable", @"https");
    failures += LCCheck(![identityA.slotFileName isEqualToString:identityQueryB.slotFileName] &&
                        [store lookupReusableArchiveForIdentity:identityQueryB
                                                   expectedSize:nil expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupMiss,
                        @"different raw query identity cannot reuse another origin");

    // Legacy-only identity lookup is a miss and leaves the manually supplied file.
    LCWriteData(legacyPath, legacyData);
    failures += LCCheck([store lookupReusableArchiveForIdentity:identityLegacy
                                                  expectedSize:nil expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupMiss &&
                        [LCReadText(legacyPath) isEqualToString:legacyData],
                        @"a different identity cannot fall back to a legacy tuple filename");


    // B2 regression: declared size 0 / fractional / invalid SHA must not
    // poison the archive. Commit drops them; lookup stays reusable even
    // when the source keeps declaring the same invalid facts.
    NSArray<NSDictionary *> *declaredVariants = @[
        @{@"name": @"zero", @"size": @0, @"sha": @""},
        @{@"name": @"float", @"size": @12.5, @"sha": @""},
        @{@"name": @"badsha", @"size": @0, @"sha": @"not-a-sha"},
    ];
    for (NSDictionary *variant in declaredVariants) {
        NSString *variantName = variant[@"name"];
        LCUpdaterArchiveIdentity *identity =
            LCIdentity([@"Declared" stringByAppendingString:variantName],
                       [@"com.example.declared." stringByAppendingString:variantName],
                       @"1.0",
                       [NSString stringWithFormat:@"https://%@.example/apps.json", variantName],
                       @"https://cdn.example/declared.ipa", @"https");
        NSString *data = [@"DECLARED_" stringByAppendingString:variantName];
        NSString *staged = [archiveDir stringByAppendingPathComponent:
            [variantName stringByAppendingString:@".part"]];
        LCWriteData(staged, data);
        NSURL *finalURL = nil;
        BOOL committed = [store commitStagedFileAtPath:staged identity:identity
                                          declaredSize:variant[@"size"]
                                        declaredSHA256:variant[@"sha"]
                                              finalURL:&finalURL error:nil];
        NSDictionary *record = LCPersistedRecord(storage, indexKey, identity.slotFileName);
        // Present-but-malformed declared facts fail closed
        // at commit (global review 2026-12-26): nothing is
        // archived under a silently dropped digest.
        failures += LCCheck(!committed && !finalURL &&
                            record == nil &&
                            [store lookupReusableArchiveForIdentity:identity
                                                       expectedSize:variant[@"size"]
                                                     expectedSHA256:variant[@"sha"]].status !=
                                LCUpdaterArchiveStoreLookupReusable,
                            [@"invalid declared facts rejected at commit: "
                                stringByAppendingString:variantName]);
    }
    failures += LCCheck([LCUpdaterNormalizedDeclaredSize(@"12345")
                            isEqualToNumber:@12345],
                        @"string declared size normalizes to an integer");

    // B3 regression: a handoff-protected destination refuses commit with a
    // distinguishable error and keeps old bytes + index record.
    LCUpdaterArchiveIdentity *identityProtected =
        LCIdentity(@"Protected", @"com.example.protected", @"1.0",
                   @"https://protected.example/apps.json",
                   @"https://cdn.example/protected.ipa", @"https");
    NSString *protectedStage1 = [archiveDir stringByAppendingPathComponent:@"protected1.part"];
    LCWriteData(protectedStage1, @"PROTECTED_OLD");
    NSURL *protectedFinal = nil;
    [store commitStagedFileAtPath:protectedStage1 identity:identityProtected
                     declaredSize:nil declaredSHA256:nil
                          finalURL:&protectedFinal error:nil];
    NSDictionary *protectedRecord =
        LCPersistedRecord(storage, indexKey, identityProtected.slotFileName);
    store.destinationProtectionChecker = ^BOOL(NSString *destinationPath) {
        return [destinationPath isEqualToString:protectedFinal.path];
    };
    NSString *protectedStage2 = [archiveDir stringByAppendingPathComponent:@"protected2.part"];
    LCWriteData(protectedStage2, @"PROTECTED_NEW_BYTES");
    NSError *protectedError = nil;
    NSURL *protectedFinal2 = nil;
    BOOL protectedCommit = [store commitStagedFileAtPath:protectedStage2
                                                identity:identityProtected
                                            declaredSize:nil declaredSHA256:nil
                                                finalURL:&protectedFinal2
                                                   error:&protectedError];
    failures += LCCheck(!protectedCommit && protectedFinal2 == nil &&
                        [protectedError.domain isEqualToString:LCUpdaterArchiveStoreErrorDomain] &&
                        protectedError.code == LCUpdaterArchiveStoreErrorDestinationProtected &&
                        [LCReadText(protectedFinal.path) isEqualToString:@"PROTECTED_OLD"] &&
                        [LCPersistedRecord(storage, indexKey, identityProtected.slotFileName)
                            isEqualToDictionary:protectedRecord],
                        @"protected destination refuses commit and preserves archive/record");
    store.destinationProtectionChecker = nil;

    // Persisted-index migration: credential-bearing canonical fields are
    // rewritten redacted; the archive file itself is untouched.
    NSString *migrationName = @"origin_Migration_1.0_0123456789abcdef0123456789abcdef.ipa";
    NSString *migrationPath = [archiveDir stringByAppendingPathComponent:migrationName];
    LCWriteData(migrationPath, @"MIGRATION_KEEP");
    LCSetIndexEntry(storage, indexKey, @{
        LCUpdaterArchiveIndexSchemaKey: @(LCUpdaterArchiveProvenanceSchemaVersion),
        @"file": migrationName,
        @"appName": @"Migration",
        @"version": @"1.0",
        @"canonicalSourceURL": @"https://user:pass@example.com/apps.json?token=secret",
        @"canonicalDownloadURL": @"https://cdn.example/app.ipa?signature=signed",
        @"downloadScheme": @"https",
        @"sourceKey": @"gh:Owner/Repo",
        @"declaredSize": @0,
        @"declaredSHA256": @"bad",
        @"actualSize": @14,
        @"actualSHA256": LCSHA256([@"MIGRATION_KEEP" dataUsingEncoding:NSUTF8StringEncoding])
    });
    [store sanitizePersistedIndexEntries];
    NSDictionary *migrated = LCPersistedRecord(storage, indexKey, migrationName);
    NSString *migratedText = migrated.description;
    failures += LCCheck(![migratedText containsString:@"pass"] &&
                        ![migratedText containsString:@"secret"] &&
                        ![migratedText containsString:@"signed"] &&
                        [migrated[@"sourceKey"] isEqualToString:@"gh:owner/repo"] &&
                        migrated[@"declaredSize"] == nil &&
                        migrated[@"declaredSHA256"] == nil &&
                        [LCReadText(migrationPath) isEqualToString:@"MIGRATION_KEEP"],
                        @"index migration redacts credentials without touching archives");

    // Integration-style wiring: keep-0 auto-delete selects only its own
    // provenance archive; prune across sources honors protection; legacy
    // archives coexist until prune explicitly selects them.
    NSString *integrationDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [@"LCUpdaterIntegrationTests-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    [[NSFileManager defaultManager] createDirectoryAtPath:integrationDir
                              withIntermediateDirectories:YES attributes:nil error:nil];
    LCMemoryStorage *integrationStorage = [[LCMemoryStorage alloc] init];
    LCUpdaterArchiveStore *integrationStore =
        [[LCUpdaterArchiveStore alloc] initWithArchiveDirectory:integrationDir
                                                         storage:integrationStorage
                                                indexDefaultsKey:indexKey];
    LCUpdaterArchiveIdentity *integrationA =
        LCIdentity(@"Integration", @"com.example.integration", @"1.0",
                   @"https://a.integration.example/apps.json",
                   @"https://cdn.example/integration.ipa", @"https");
    LCUpdaterArchiveIdentity *integrationB =
        LCIdentity(@"Integration", @"com.example.integration", @"1.0",
                   @"https://b.integration.example/apps.json",
                   @"https://cdn.example/integration.ipa", @"https");
    NSString *integrationStageA = [integrationDir stringByAppendingPathComponent:@"ia.part"];
    NSString *integrationStageB = [integrationDir stringByAppendingPathComponent:@"ib.part"];
    LCWriteData(integrationStageA, @"INTEGRATION_A");
    LCWriteData(integrationStageB, @"INTEGRATION_B");
    NSURL *integrationFinalA = nil;
    NSURL *integrationFinalB = nil;
    [integrationStore commitStagedFileAtPath:integrationStageA identity:integrationA
                               declaredSize:nil declaredSHA256:nil
                                    finalURL:&integrationFinalA error:nil];
    [integrationStore commitStagedFileAtPath:integrationStageB identity:integrationB
                               declaredSize:nil declaredSHA256:nil
                                    finalURL:&integrationFinalB error:nil];
    NSString *integrationLegacyName = @"Integration_87654321_0.9.ipa";
    NSString *integrationLegacyPath =
        [integrationDir stringByAppendingPathComponent:integrationLegacyName];
    LCWriteData(integrationLegacyPath, @"INTEGRATION_LEGACY");
    LCSetIndexEntry(integrationStorage, indexKey, @{
        @"file": integrationLegacyName,
        @"bundleIdentifier": @"com.example.integration",
        @"appName": @"Integration",
        @"version": @"0.9"
    });
    NSDate *handoffDate = [NSDate dateWithTimeIntervalSince1970:1704067200];
    LCUpdaterPendingHandoffSummary *summaryA =
        [LCUpdaterPendingHandoffSummary summaryWithPath:integrationFinalA.path
                                       bundleIdentifier:@"com.example.integration"
                                            handoffDate:handoffDate];
    LCUpdaterInstalledAppMarker *marker =
        [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"com.example.integration"
                                               installationDate:[handoffDate dateByAddingTimeInterval:60]
                                                     bundlePath:@"/tmp/Integration.app"
                                          installationSucceeded:YES];
    summaryA.targetVersion = @"1.0";
    marker.installedVersion = @"1.0";
    NSSet<NSString *> *autoDelete =
        LCUpdaterAutoDeleteHandoffPaths(@[summaryA], @[marker]);
    failures += LCCheck([autoDelete isEqualToSet:[NSSet setWithObject:integrationFinalA.path]] &&
                        LCUpdaterShouldAutoDeleteAfterInstall(0, YES, NO),
                        @"keep-0 auto-delete selects only the handed-off provenance archive");
    for (NSString *path in autoDelete) {
        LCUpdaterRemoveContainedRegularFile(path, integrationDir, nil);
        [integrationStore removeIndexEntryForFileName:path.lastPathComponent];
    }
    failures += LCCheck(![[NSFileManager defaultManager] fileExistsAtPath:integrationFinalA.path] &&
                        [LCReadText(integrationFinalB.path) isEqualToString:@"INTEGRATION_B"] &&
                        [LCReadText(integrationLegacyPath) isEqualToString:@"INTEGRATION_LEGACY"] &&
                        [integrationStore lookupReusableArchiveForIdentity:integrationB
                                                              expectedSize:nil
                                                            expectedSHA256:nil].status ==
                            LCUpdaterArchiveStoreLookupReusable,
                        @"keep-0 deletion leaves other-source and legacy archives reusable/intact");

    NSString *integrationStageA2 = [integrationDir stringByAppendingPathComponent:@"ia2.part"];
    LCWriteData(integrationStageA2, @"INTEGRATION_A2");
    NSURL *integrationFinalA2 = nil;
    [integrationStore commitStagedFileAtPath:integrationStageA2 identity:integrationA
                               declaredSize:nil declaredSHA256:nil
                                    finalURL:&integrationFinalA2 error:nil];
    NSArray<LCUpdaterArchivePlanEntry *> *pruneEntries = @[
        [LCUpdaterArchivePlanEntry entryWithPath:integrationFinalB.path
                                        groupKey:@"com.example.integration" size:13],
        [LCUpdaterArchivePlanEntry entryWithPath:integrationFinalA2.path
                                        groupKey:@"com.example.integration" size:14],
        [LCUpdaterArchivePlanEntry entryWithPath:integrationLegacyPath
                                        groupKey:@"com.example.integration" size:18],
    ];
    NSArray<LCUpdaterArchivePlanEntry *> *prunePlan =
        LCUpdaterPlanArchivePruning(pruneEntries, 1, INT64_MAX,
                                    [NSSet setWithObject:integrationFinalB.path], nil);
    NSMutableSet<NSString *> *prunePaths = [NSMutableSet set];
    for (LCUpdaterArchivePlanEntry *entry in prunePlan) {
        [prunePaths addObject:entry.path];
        LCUpdaterRemoveContainedRegularFile(entry.path, integrationDir, nil);
        [integrationStore removeIndexEntryForFileName:entry.path.lastPathComponent];
    }
    failures += LCCheck([prunePaths isEqualToSet:[NSSet setWithObjects:
                            integrationFinalA2.path, integrationLegacyPath, nil]] &&
                        [LCReadText(integrationFinalB.path) isEqualToString:@"INTEGRATION_B"] &&
                        [integrationStore indexEntryForFileName:integrationB.slotFileName] != nil &&
                        [integrationStore indexEntryForFileName:integrationA.slotFileName] == nil &&
                        [integrationStore indexEntryForFileName:integrationLegacyName] == nil,
                        @"prune across sources deletes overflow + legacy, keeps protected provenance");
    [[NSFileManager defaultManager] removeItemAtPath:integrationDir error:nil];

    // Archive commit persists alias metadata (source key +
    // declared version/build + asset identity) in the index, so
    // a Downloads reinstall can record the release alias. The
    // metadata is not part of the slot identity: the same
    // identity without it still reuses the archive.
    {
        LCUpdaterArchiveIdentity *aliasIdentity =
            LCIdentity(@"AliasApp", @"com.example.alias", @"1.2.7 (7)",
                       @"https://github.com/Owner/Repo",
                       @"https://github.com/Owner/Repo/releases/download/v1.2.7/App-A.ipa",
                       @"https");
        aliasIdentity.sourceKey = @"gh:Owner/Repo";
        aliasIdentity.declaredVersion = @"1.2.7";
        aliasIdentity.declaredBuild = @"7";
        aliasIdentity.assetKey = aliasIdentity.canonicalDownloadURL;
        // Actual internal identity differs from the tag (#32):
        // it persists beside the declared facts so backup /
        // rollback selection compares actual versions.
        aliasIdentity.actualBundleIdentifier = @"com.example.alias";
        aliasIdentity.actualVersion = @"1.1.5";
        aliasIdentity.actualBuild = @"42";
        NSString *aliasStage =
            [archiveDir stringByAppendingPathComponent:@"alias.part"];
        LCWriteData(aliasStage, @"ALIAS_IPA");
        NSURL *aliasFinal = nil;
        BOOL aliasCommitted =
            [store commitStagedFileAtPath:aliasStage
                                 identity:aliasIdentity
                             declaredSize:nil declaredSHA256:nil
                                 finalURL:&aliasFinal error:nil];
        NSDictionary *aliasEntry =
            LCPersistedRecord(storage, indexKey,
                              aliasIdentity.slotFileName);
        failures += LCCheck(
            aliasCommitted &&
            [aliasEntry[@"sourceKey"] isEqualToString:@"gh:owner/repo"] &&
            [aliasEntry[@"declaredVersion"] isEqualToString:@"1.2.7"] &&
            [aliasEntry[@"declaredBuild"] isEqualToString:@"7"] &&
            [aliasEntry[@"assetKey"] isEqualToString:
                aliasIdentity.canonicalDownloadURL] &&
            [aliasEntry[@"actualBundleIdentifier"]
                isEqualToString:@"com.example.alias"] &&
            [aliasEntry[@"actualVersion"] isEqualToString:@"1.1.5"] &&
            [aliasEntry[@"actualBuild"] isEqualToString:@"42"],
            @"archive commit persists source/declared/asset for alias");
        LCUpdaterArchiveRecord *aliasRecord =
            LCUpdaterArchiveRecordFromDictionary(aliasEntry);
        failures += LCCheck(
            aliasRecord &&
            [aliasRecord.sourceKey isEqualToString:@"gh:owner/repo"] &&
            [aliasRecord.declaredVersion isEqualToString:@"1.2.7"] &&
            [aliasRecord.assetKey isEqualToString:
                aliasIdentity.canonicalDownloadURL] &&
            [aliasRecord.actualVersion isEqualToString:@"1.1.5"] &&
            [aliasRecord.actualBuild isEqualToString:@"42"],
            @"archive record parses alias metadata");
        LCUpdaterArchiveIdentity *bareIdentity =
            LCIdentity(@"AliasApp", @"com.example.alias", @"1.2.7 (7)",
                       @"https://github.com/Owner/Repo",
                       @"https://github.com/Owner/Repo/releases/download/v1.2.7/App-A.ipa",
                       @"https");
        failures += LCCheck(
            [bareIdentity.slotFileName
                isEqualToString:aliasIdentity.slotFileName] &&
            [store lookupReusableArchiveForIdentity:bareIdentity
                                       expectedSize:nil
                                     expectedSHA256:nil].status ==
                LCUpdaterArchiveStoreLookupReusable,
            @"alias metadata does not change slot identity or reuse");
        // Malformed optional alias fields drop, record survives.
        NSMutableDictionary *malformed =
            [aliasEntry mutableCopy];
        malformed[@"sourceKey"] = @42;
        malformed[@"declaredVersion"] = @42;
        malformed[@"assetKey"] = @42;
        malformed[@"actualVersion"] = @42;
        malformed[@"actualBuild"] = @42;
        LCUpdaterArchiveRecord *malformedRecord =
            LCUpdaterArchiveRecordFromDictionary(malformed);
        failures += LCCheck(
            malformedRecord && !malformedRecord.sourceKey &&
            !malformedRecord.declaredVersion &&
            !malformedRecord.assetKey &&
            !malformedRecord.actualVersion &&
            !malformedRecord.actualBuild,
            @"malformed alias metadata drops without invalidating record");
    }
    // Legacy archives: source key derives from canonical source.
    failures += LCCheck(
        [LCUpdaterSourceKeyFromCanonicalSourceURL(
             @"https://github.com/Owner/Repo")
            isEqualToString:@"gh:owner/repo"] &&
        [LCUpdaterSourceKeyFromCanonicalSourceURL(
             @"https://example.com/apps.json")
            isEqualToString:@"https://example.com/apps.json"] &&
        LCUpdaterSourceKeyFromCanonicalSourceURL(nil) == nil &&
        LCUpdaterSourceKeyFromCanonicalSourceURL(@"") == nil,
        @"legacy source key derives from canonical source URL");
    // Only exactly /owner/repo is a GitHub source: a JSON file
    // hosted under a repo path keeps its URL identity.
    failures += LCCheck(
        [LCUpdaterSourceKeyFromCanonicalSourceURL(
             @"https://github.com/Owner/Repo/apps.json")
            isEqualToString:
                @"https://github.com/Owner/Repo/apps.json"] &&
        [LCUpdaterSourceKeyFromCanonicalSourceURL(
             @"https://github.com/Owner/Repo/releases")
            isEqualToString:
                @"https://github.com/Owner/Repo/releases"] &&
        [LCUpdaterSourceKeyFromCanonicalSourceURL(
             @"https://github.com/Owner/Repo/")
            isEqualToString:@"gh:owner/repo"],
        @"github JSON URL does not derive gh:owner/repo");
    // Non-default port / userinfo is a different origin:
    // no gh: derivation.
    failures += LCCheck(
        ![LCUpdaterSourceKeyFromCanonicalSourceURL(
              @"https://github.com:8443/Owner/Repo")
            isEqualToString:@"gh:owner/repo"] &&
        ![LCUpdaterSourceKeyFromCanonicalSourceURL(
              @"https://__lc_userinfo_sha256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@github.com/Owner/Repo")
            isEqualToString:@"gh:owner/repo"],
        @"github port/userinfo source does not derive gh key");
    // Binding sanitizer byte budget: unbounded NSData drops,
    // and many large strings cannot exceed the byte cap.
    {
        NSMutableArray *blobs = [NSMutableArray array];
        NSString *chunk = [@"" stringByPaddingToLength:60000
                                            withString:@"b"
                                       startingAtIndex:0];
        for (NSUInteger i = 0; i < 20; i++) {
            [blobs addObject:chunk];
        }
        NSDictionary *fat = LCUpdaterSanitizedAppBinding(@{
            @"kind": @"json",
            @"url": @"https://example.com/apps.json",
            @"blob": [NSMutableData dataWithLength:1024 * 1024],
            @"nested": blobs,
        });
        NSUInteger keptBytes = 0;
        for (id item in fat[@"nested"] ?: @[]) {
            if ([item isKindOfClass:[NSString class]]) {
                keptBytes += [(NSString *)item length];
            }
        }
        failures += LCCheck(fat[@"blob"] == nil &&
                            keptBytes <= 256 * 1024,
                            @"binding sanitizer byte budget bounds data/strings");
    }

    failures += LCCheck(
        [LCUpdaterCanonicalArchiveURLStringFromString(
             @"https://example.com/a%2Bb.ipa")
            isEqualToString:
                LCUpdaterCanonicalArchiveURLStringFromString(
                    @"https://example.com/a+b.ipa")] &&
        ![LCUpdaterCanonicalArchiveURLStringFromString(
              @"https://example.com/a%2Fb.ipa")
             isEqualToString:
                 LCUpdaterCanonicalArchiveURLStringFromString(
                     @"https://example.com/a/b.ipa")] &&
        [LCUpdaterCanonicalArchiveURLStringFromString(
             @"https://example.com/a.ipa?x=%7E")
            isEqualToString:
                LCUpdaterCanonicalArchiveURLStringFromString(
                    @"https://example.com/a.ipa?x=~")],
        @"canonical URL percent-encoding equivalence");

    // Binding write cap: manual bindings outrank auto
    // ones (manual carries no boundAt), newest auto next.
    {
        NSMutableDictionary *many =
            [NSMutableDictionary dictionary];
        for (NSUInteger i = 0; i < 1005; i++) {
            many[[NSString stringWithFormat:
                @"com.example.auto%04lu", (unsigned long)i]] =
                @{@"kind": @"github", @"repo": @"o/r",
                  @"auto": @YES, @"boundAt": @(1000 + i)};
        }
        many[@"com.example.manual"] =
            @{@"kind": @"github", @"repo": @"o/r"};
        NSDictionary *capped =
            LCUpdaterSanitizedAppBindings(many);
        failures += LCCheck(
            capped.count == 1000 &&
                capped[@"com.example.manual"] &&
                capped[@"com.example.auto1004"] &&
                !capped[@"com.example.auto0000"],
            @"binding cap keeps manual then newest auto");
    }
    // Commit refuses a planted symlink at the destination
    // slot and leaves it untouched.
    {
        LCUpdaterArchiveIdentity *identity =
            LCIdentity(@"Symlink", @"com.example.symlink",
                       @"1.0", @"https://alpha.example/apps.json",
                       @"https://cdn.example/symlink.ipa",
                       @"https");
        NSString *slotPath = [archiveDir
            stringByAppendingPathComponent:identity.slotFileName];
        NSString *targetPath = [archiveDir
            stringByAppendingPathComponent:@"symlink-target"];
        LCWriteData(targetPath, @"TARGET");
        [[NSFileManager defaultManager]
            createSymbolicLinkAtPath:slotPath
                 withDestinationPath:targetPath error:nil];
        NSString *staged = [archiveDir
            stringByAppendingPathComponent:@"symlink.part"];
        LCWriteData(staged, @"STAGED");
        NSError *symlinkError = nil;
        failures += LCCheck(
            ![store commitStagedFileAtPath:staged
                                  identity:identity
                              declaredSize:nil
                            declaredSHA256:nil
                                  finalURL:nil
                                     error:&symlinkError] &&
                [LCReadText(targetPath)
                    isEqualToString:@"TARGET"] &&
                [LCReadText(staged)
                    isEqualToString:@"STAGED"],
            @"commit refuses planted symlink destination");
        [[NSFileManager defaultManager]
            removeItemAtPath:slotPath error:nil];
        // Same commit succeeds once the slot is clear, and
        // the published file is the staged bytes.
        NSURL *committedURL = nil;
        failures += LCCheck(
            [store commitStagedFileAtPath:staged
                                 identity:identity
                             declaredSize:nil
                           declaredSHA256:nil
                                 finalURL:&committedURL
                                    error:nil] &&
                [LCReadText(committedURL.path)
                    isEqualToString:@"STAGED"],
            @"commit publishes staged bytes after slot clears");
    }
    // Archive index write cap keeps the newest 2000.
    {
        NSMutableArray *seed = [NSMutableArray array];
        for (NSUInteger i = 0; i < 2005; i++) {
            [seed addObject:@{
                @"file": [NSString stringWithFormat:
                    @"cap%04lu.ipa", (unsigned long)i]}];
        }
        [storage setObject:seed forKey:indexKey];
        [store putIndexEntry:@{@"file": @"cap2005.ipa"}];
        NSArray *entries = [store indexEntries];
        failures += LCCheck(
            entries.count == 2000 &&
                [entries.lastObject[@"file"]
                    isEqualToString:@"cap2005.ipa"],
            @"archive index capped at newest 2000");
    }
    // Index sanitizer whitelist: nested credential URLs,
    // unknown keys, non-string URLs and over-long fields
    // never persist; malformed actualSize is preserved so
    // the fingerprint sweep drops rather than adopts.
    {
        [store putIndexEntry:@{
            @"file": @"evil.ipa",
            @"appName": [@"" stringByPaddingToLength:5000
                                          withString:@"a"
                                     startingAtIndex:0],
            @"canonicalSourceURL": @42,
            @"nested": @{@"mirror":
                @"https://user:pass@example.com/a.json?token=secret"},
            @"unknownKey": @"https://user:pass@example.com/",
            @"actualSize": @0,
        }];
        NSDictionary *evil =
            [store indexEntryForFileName:@"evil.ipa"];
        NSString *evilText = evil.description;
        failures += LCCheck(evil &&
            evil[@"canonicalSourceURL"] == nil &&
            evil[@"nested"] == nil &&
            evil[@"unknownKey"] == nil &&
            evil[@"appName"] == nil &&
            evil[@"actualSize"] == [NSNull null] &&
            ![evilText containsString:@"secret"] &&
            ![evilText containsString:@"pass"],
            @"index sanitizer whitelist drops nested/non-string/unknown");
    }
    // Index byte cap: count alone is not the bound.
    {
        NSMutableArray *seed = [NSMutableArray array];
        NSString *fatKey = [@"" stringByPaddingToLength:8000
                                             withString:@"k"
                                        startingAtIndex:0];
        for (NSUInteger i = 0; i < 600; i++) {
            [seed addObject:@{
                @"file": [NSString stringWithFormat:
                    @"fat%04lu.ipa", (unsigned long)i],
                @"sourceKey": fatKey}];
        }
        [storage setObject:seed forKey:indexKey];
        [store sanitizePersistedIndexEntries];
        NSArray *entries = [store indexEntries];
        failures += LCCheck(entries.count < 600 &&
            [entries.lastObject[@"file"]
                isEqualToString:@"fat0599.ipa"],
            @"archive index byte cap drops oldest");
    }


    // Cap eviction exempts protected entries: the oldest
    // entry carries a backup designation and must survive
    // while newer unprotected entries drop.
    {
        LCMemoryStorage *capStorage =
            [[LCMemoryStorage alloc] init];
        LCUpdaterArchiveStore *capStore =
            [[LCUpdaterArchiveStore alloc]
                initWithArchiveDirectory:archiveDir
                                 storage:capStorage
                         indexDefaultsKey:@"capIndex"];
        NSMutableArray *seed = [NSMutableArray array];
        [seed addObject:@{
            @"file": @"protected.ipa",
            @"preUpdateBackupDesignations": @[@{
                @"token": @"tok-1",
                @"forVersion": @"2.0"}]}];
        for (NSUInteger i = 0; i < 2004; i++) {
            [seed addObject:@{
                @"file": [NSString stringWithFormat:
                    @"cap%04lu.ipa", (unsigned long)i]}];
        }
        [capStorage setObject:seed forKey:@"capIndex"];
        [capStore putIndexEntry:@{@"file": @"newest.ipa"}];
        NSArray *entries = [capStore indexEntries];
        failures += LCCheck(
            entries.count == 2000 &&
            [capStore indexEntryForFileName:@"protected.ipa"] != nil &&
            [capStore indexEntryForFileName:@"cap0000.ipa"] == nil &&
            [entries.lastObject[@"file"]
                isEqualToString:@"newest.ipa"],
            @"index cap exempts designation entries");
    }
    // Duplicate index entries: last wins for the reader,
    // protection folds into the winner, and an update is
    // visible to the reader (no shadowed write).
    {
        LCMemoryStorage *dupStorage =
            [[LCMemoryStorage alloc] init];
        LCUpdaterArchiveStore *dupStore =
            [[LCUpdaterArchiveStore alloc]
                initWithArchiveDirectory:archiveDir
                                 storage:dupStorage
                         indexDefaultsKey:@"dupIndex"];
        [dupStorage setObject:@[
            @{@"file": @"dup.ipa",
              @"preUpdateBackup": @YES,
              @"preUpdateBackupDesignations": @[@{
                  @"token": @"tok-2",
                  @"forVersion": @"2.0"}]},
            @{@"file": @"DUP.ipa", @"appName": @"New",
              // Explicit absence + a different app's
              // designation: neither may shadow the older
              // duplicate's protection state.
              @"preUpdateBackup": @NO,
              @"preUpdateBackupDesignations": @[@{
                  @"token": @"tok-3",
                  @"forVersion": @"3.0"}]}]
                       forKey:@"dupIndex"];
        NSDictionary *winner =
            [dupStore indexEntryForFileName:@"dup.ipa"];
        failures += LCCheck(
            [dupStore indexEntries].count == 1 &&
            [winner[@"appName"] isEqualToString:@"New"] &&
            [winner[@"preUpdateBackup"] isEqual:@YES] &&
            [winner[@"preUpdateBackupDesignations"] count] == 2,
            @"duplicate index entries collapse last-wins");
        [dupStore updateIndexEntryForFileName:@"dup.ipa"
            fields:@{@"preUpdateBackupDeletePending": @YES}
            removingKeys:@[]];
        failures += LCCheck(
            [[dupStore indexEntryForFileName:@"dup.ipa"]
                [@"preUpdateBackupDeletePending"]
                    isEqual:@YES],
            @"duplicate update visible to reader");
    }
    // Commit-backup recovery: only the backup the index
    // describes restores; a missing index record leaves
    // slot and backups untouched.
    {
        NSString *recoverDir = [archiveDir
            stringByAppendingPathComponent:@"recover"];
        [[NSFileManager defaultManager]
            createDirectoryAtPath:recoverDir
            withIntermediateDirectories:YES
                             attributes:nil error:nil];
        LCMemoryStorage *recoverStorage =
            [[LCMemoryStorage alloc] init];
        LCUpdaterArchiveStore *recoverStore =
            [[LCUpdaterArchiveStore alloc]
                initWithArchiveDirectory:recoverDir
                                 storage:recoverStorage
                         indexDefaultsKey:@"recoverIndex"];
        LCUpdaterArchiveIdentity *identity =
            LCIdentity(@"Recover", @"com.example.recover",
                       @"1.0",
                       @"https://recover.example/apps.json",
                       @"https://cdn.example/recover.ipa",
                       @"https");
        NSString *slot = identity.slotFileName;
        NSString *slotPath =
            [recoverDir stringByAppendingPathComponent:slot];
        NSString *backupName = [NSString stringWithFormat:
            @"%@.%@.commit-backup", slot,
            NSUUID.UUID.UUIDString];
        NSString *backupPath = [recoverDir
            stringByAppendingPathComponent:backupName];
        // No index record: arbitrary backup must not
        // overwrite the slot.
        LCWriteData(slotPath, @"NEW_SLOT");
        LCWriteData(backupPath, @"OLD_BACKUP");
        [recoverStore lookupReusableArchiveForIdentity:identity
                                          expectedSize:nil
                                        expectedSHA256:nil];
        failures += LCCheck(
            [LCReadText(slotPath) isEqualToString:@"NEW_SLOT"] &&
            [[NSFileManager defaultManager]
                fileExistsAtPath:backupPath],
            @"commit-backup without index record left alone");
        // Index describes the backup: restore it, even
        // beside a second unrelated backup.
        NSString *staged =
            [recoverDir stringByAppendingPathComponent:
                @"recover.part"];
        LCWriteData(staged, @"OLD_BACKUP");
        NSURL *committed = nil;
        NSError *recoverCommitError = nil;
        BOOL recoverCommitted =
            [recoverStore commitStagedFileAtPath:staged
                                        identity:identity
                                    declaredSize:nil
                                  declaredSHA256:nil
                                        finalURL:&committed
                                           error:&recoverCommitError];
        // Setup proof: the index must describe OLD_BACKUP
        // before the crash simulation, or the recovery
        // assertion below tests nothing.
        failures += LCCheck(
            recoverCommitted &&
            [LCPersistedRecord(recoverStorage,
                               @"recoverIndex",
                               slot)[@"actualSHA256"]
                isEqualToString:LCSHA256(
                    [@"OLD_BACKUP"
                        dataUsingEncoding:
                            NSUTF8StringEncoding])],
            @"commit-backup setup index describes backup");
        NSString *otherBackup = [recoverDir
            stringByAppendingPathComponent:
                [NSString stringWithFormat:
                    @"%@.%@.commit-backup", slot,
                    NSUUID.UUID.UUIDString]];
        LCWriteData(otherBackup, @"OTHER_BACKUP");
        LCWriteData(backupPath, @"OLD_BACKUP");
        LCWriteData(slotPath, @"CRASHED_NEW");
        [recoverStore lookupReusableArchiveForIdentity:identity
                                          expectedSize:nil
                                        expectedSHA256:nil];
        failures += LCCheck(
            [LCReadText(slotPath) isEqualToString:@"OLD_BACKUP"] &&
            ![[NSFileManager defaultManager]
                fileExistsAtPath:backupPath] &&
            [[NSFileManager defaultManager]
                fileExistsAtPath:otherBackup],
            @"commit-backup restores only indexed backup");
    }

    // Route-A part2 M1/m3/M2: abort-aware commit restores
    // the previous slot + record; designation carries into
    // a replacement record, delete-pending does not;
    // recoverAllCommitBackups settles residue; index file
    // identity folds case and NFC/NFD.
    {
        NSString *abortDir = [archiveDir
            stringByAppendingPathComponent:@"abort"];
        [[NSFileManager defaultManager]
            createDirectoryAtPath:abortDir
            withIntermediateDirectories:YES
                             attributes:nil error:nil];
        LCMemoryStorage *abortStorage =
            [[LCMemoryStorage alloc] init];
        LCUpdaterArchiveStore *abortStore =
            [[LCUpdaterArchiveStore alloc]
                initWithArchiveDirectory:abortDir
                                 storage:abortStorage
                         indexDefaultsKey:@"abortIndex"];
        LCUpdaterArchiveIdentity *identity =
            LCIdentity(@"Abort", @"com.example.abort",
                       @"1.0",
                       @"https://abort.example/apps.json",
                       @"https://cdn.example/abort.ipa",
                       @"https");
        NSString *slot = identity.slotFileName;
        NSString *slotPath =
            [abortDir stringByAppendingPathComponent:slot];
        NSString *stagedOld = [abortDir
            stringByAppendingPathComponent:@"old.part"];
        LCWriteData(stagedOld, @"OLD_BYTES");
        failures += LCCheck(
            [abortStore commitStagedFileAtPath:stagedOld
                                      identity:identity
                                  declaredSize:nil
                                declaredSHA256:nil
                                      finalURL:nil
                                         error:nil],
            @"abort setup commit");
        [abortStore updateIndexEntryForFileName:slot
            fields:@{@"preUpdateBackup": @YES,
                     @"preUpdateBackupDeletePending": @YES}
            removingKeys:@[]];
        // Cancel lands after publish (second checkpoint):
        // previous bytes and record come back whole.
        NSString *stagedNew = [abortDir
            stringByAppendingPathComponent:@"new.part"];
        LCWriteData(stagedNew, @"NEW_BYTES");
        __block NSUInteger abortCalls = 0;
        NSError *abortError = nil;
        BOOL aborted = [abortStore
            commitStagedFileAtPath:stagedNew
                          identity:identity
                      declaredSize:nil
                    declaredSHA256:nil
                     abortChecker:^BOOL{
                         return ++abortCalls > 1;
                     }
                          finalURL:nil
                             error:&abortError];
        NSDictionary *restored =
            [abortStore indexEntryForFileName:slot];
        failures += LCCheck(
            !aborted &&
            abortError.code ==
                LCUpdaterArchiveStoreErrorCancelled &&
            [LCReadText(slotPath) isEqualToString:@"OLD_BYTES"] &&
            [restored[@"actualSHA256"] isEqualToString:
                LCSHA256([@"OLD_BYTES"
                    dataUsingEncoding:NSUTF8StringEncoding])] &&
            [restored[@"preUpdateBackupDeletePending"]
                isEqual:@YES],
            @"cancel during commit restores previous archive");
        // Cancel before publish (first checkpoint): nothing
        // changes either.
        LCWriteData(stagedNew, @"NEW_BYTES");
        abortError = nil;
        failures += LCCheck(
            ![abortStore commitStagedFileAtPath:stagedNew
                                       identity:identity
                                   declaredSize:nil
                                 declaredSHA256:nil
                                  abortChecker:^BOOL{ return YES; }
                                       finalURL:nil
                                          error:&abortError] &&
            abortError.code ==
                LCUpdaterArchiveStoreErrorCancelled &&
            [LCReadText(slotPath) isEqualToString:@"OLD_BYTES"],
            @"cancel before publish keeps previous archive");
        // A completed re-download carries the designation
        // but not the owed delete.
        LCWriteData(stagedNew, @"NEW_BYTES");
        failures += LCCheck(
            [abortStore commitStagedFileAtPath:stagedNew
                                      identity:identity
                                  declaredSize:nil
                                declaredSHA256:nil
                                      finalURL:nil
                                         error:nil] &&
            [LCReadText(slotPath) isEqualToString:@"NEW_BYTES"] &&
            [[abortStore indexEntryForFileName:slot]
                [@"preUpdateBackup"] isEqual:@YES] &&
            [abortStore indexEntryForFileName:slot]
                [@"preUpdateBackupDeletePending"] == nil,
            @"recommit carries designation, not delete-pending");
        // Residue the index already superseded settles at
        // launch recovery; ambiguous residue stays.
        NSString *residue = [abortDir
            stringByAppendingPathComponent:
                [NSString stringWithFormat:
                    @"%@.%@.commit-backup", slot,
                    NSUUID.UUID.UUIDString]];
        LCWriteData(residue, @"OLD_BYTES");
        NSString *ambiguous = [abortDir
            stringByAppendingPathComponent:
                [NSString stringWithFormat:
                    @"ghost.ipa.%@.commit-backup",
                    NSUUID.UUID.UUIDString]];
        LCWriteData(ambiguous, @"GHOST");
        [abortStore recoverAllCommitBackups];
        failures += LCCheck(
            ![[NSFileManager defaultManager]
                fileExistsAtPath:residue] &&
            [[NSFileManager defaultManager]
                fileExistsAtPath:ambiguous] &&
            [LCReadText(slotPath) isEqualToString:@"NEW_BYTES"],
            @"recoverAll settles residue, keeps ambiguous");
        // Index identity: NFC/case spelling variants find
        // the same entry.
        [abortStore putIndexEntry:@{
            @"file": @"Caf\u00e9.ipa",
            @"appName": @"Cafe",
        }];
        failures += LCCheck(
            [abortStore indexEntryForFileName:
                @"cafe\u0301.ipa"] != nil &&
            [abortStore indexEntryForFileName:
                @"CAF\u00c9.IPA"] != nil,
            @"index lookup folds case and NFC/NFD");
    }

    // --- Global-review follow-up fixes ---
    {
        // Binding repo URL form: github.com only.
        NSDictionary *evilRepo = LCUpdaterSanitizedAppBinding(@{
            @"kind": @"github",
            @"repo": @"https://evil.example/Owner/Repo"});
        NSDictionary *spoofRepo = LCUpdaterSanitizedAppBinding(@{
            @"kind": @"github",
            @"repo": @"https://github.com@evil.example/Owner/Repo"});
        NSDictionary *scpEvil = LCUpdaterSanitizedAppBinding(@{
            @"kind": @"github",
            @"repo": @"git@evil.example:Owner/Repo"});
        NSDictionary *deepRepo = LCUpdaterSanitizedAppBinding(@{
            @"kind": @"github",
            @"repo": @"https://github.com/Owner/Repo/releases"});
        NSDictionary *bareHost = LCUpdaterSanitizedAppBinding(@{
            @"kind": @"github", @"repo": @"github.com/Owner/Repo"});
        failures += LCCheck(evilRepo[@"repo"] == nil &&
                            spoofRepo[@"repo"] == nil &&
                            scpEvil[@"repo"] == nil &&
                            [deepRepo[@"repo"]
                                isEqualToString:@"Owner/Repo"] &&
                            [bareHost[@"repo"]
                                isEqualToString:@"Owner/Repo"],
                            @"binding repo URL host must be github.com");
        // Fresh vs persisted marker entry points.
        NSString *markerURL = credentialA;
        failures += LCCheck(
            ![LCUpdaterCanonicalArchiveURLStringFromFreshString(markerURL)
                isEqualToString:markerURL] &&
            [LCUpdaterCanonicalArchiveURLStringFromPersistedString(markerURL)
                isEqualToString:markerURL] &&
            ![LCUpdaterNormalizedFreshSourceKey(markerURL)
                isEqualToString:markerURL] &&
            [LCUpdaterNormalizedPersistedSourceKey(markerURL)
                isEqualToString:markerURL],
            @"fresh marker hashed, persisted marker kept (split entry)");
        NSDictionary *freshBinding = LCUpdaterSanitizedFreshAppBinding(@{
            @"kind": @"json", @"url": markerURL, @"appName": @"App"});
        failures += LCCheck(
            ![freshBinding[@"url"] isEqualToString:markerURL] &&
            !LCUpdaterBindingMatchesSource(
                freshBinding, NO, nil,
                [NSURL URLWithString:
                    @"https://user:pass-a@example.com/apps.json?token=<redacted>"],
                @"App"),
            @"fresh binding marker cannot alias credential source");
        // Migration contract: legacy spellings == persisted entry,
        // persisted is idempotent, fresh is deterministic, and the
        // plural fresh sanitizer hashes markers like the singular.
        failures += LCCheck(
            [LCUpdaterNormalizedSourceKey(markerURL)
                isEqualToString:
                    LCUpdaterNormalizedPersistedSourceKey(markerURL)] &&
            [LCUpdaterCanonicalArchiveURLStringFromString(markerURL)
                isEqualToString:markerURL] &&
            [LCUpdaterNormalizedPersistedSourceKey(
                LCUpdaterNormalizedPersistedSourceKey(markerURL))
                isEqualToString:markerURL] &&
            [LCUpdaterNormalizedFreshSourceKey(markerURL)
                isEqualToString:
                    LCUpdaterNormalizedFreshSourceKey(markerURL)] &&
            [LCUpdaterSanitizedAppBinding(@{
                @"kind": @"json", @"url": markerURL,
                @"appName": @"App"})[@"url"]
                isEqualToString:markerURL],
            @"legacy=persisted, persisted idempotent, fresh deterministic");
        NSDictionary *freshBindings = LCUpdaterSanitizedFreshAppBindings(@{
            @"Com.Example.App": @{@"kind": @"json", @"url": markerURL,
                                  @"appName": @"App"},
            @"bad": @"not-a-dict"});
        failures += LCCheck(
            freshBindings.count == 1 &&
            ![freshBindings[@"com.example.app"][@"url"]
                isEqualToString:markerURL] &&
            [LCUpdaterSanitizedAppBindings(@{
                @"com.example.app": @{@"kind": @"json",
                                      @"url": markerURL,
                                      @"appName": @"App"}})
                [@"com.example.app"][@"url"]
                isEqualToString:markerURL],
            @"plural fresh sanitizer hashes marker, persisted keeps it");
        // gh source key charset + https-only derivation.
        failures += LCCheck(
            LCUpdaterGitHubSourceKey(@"owner/repo?token=x") == nil &&
            LCUpdaterGitHubSourceKey(@"-owner/repo") == nil &&
            LCUpdaterGitHubSourceKey(@"own--er/repo") == nil &&
            LCUpdaterGitHubSourceKey(@"owner/re po") == nil &&
            LCUpdaterGitHubSourceKey(
                [@"a" stringByPaddingToLength:40
                                   withString:@"a"
                              startingAtIndex:0]) == nil &&
            ![LCUpdaterSourceKeyFromCanonicalSourceURL(
                @"http://github.com/Owner/Repo")
                isEqualToString:@"gh:owner/repo"] &&
            [LCUpdaterSourceKeyFromCanonicalSourceURL(
                @"https://github.com/Owner/Repo")
                isEqualToString:@"gh:owner/repo"],
            @"gh source key charset and https-only derivation");
        // Identity caps align with index caps.
        NSString *longName = [@"" stringByPaddingToLength:2049
                                               withString:@"a"
                                          startingAtIndex:0];
        NSString *longBundle = [@"" stringByPaddingToLength:513
                                                 withString:@"a"
                                            startingAtIndex:0];
        failures += LCCheck(
            LCIdentity(longName, @"com.example.app", @"1.0",
                       @"https://example.com/apps.json",
                       @"https://example.com/app.ipa",
                       @"https") == nil &&
            LCIdentity(@"App", longBundle, @"1.0",
                       @"https://example.com/apps.json",
                       @"https://example.com/app.ipa",
                       @"https") == nil &&
            LCIdentity(@"App", @"com.example.app", longName,
                       @"https://example.com/apps.json",
                       @"https://example.com/app.ipa",
                       @"https") == nil &&
            LCIdentity([longName substringToIndex:2048],
                       @"com.example.app", @"1.0",
                       @"https://example.com/apps.json",
                       @"https://example.com/app.ipa",
                       @"https") != nil,
            @"identity rejects fields over index caps");
        // Binding byte budget charged once, NaN dropped.
        NSString *fatValue = [@"" stringByPaddingToLength:60000
                                               withString:@"x"
                                          startingAtIndex:0];
        NSDictionary *fatBinding = LCUpdaterSanitizedAppBinding(@{
            @"a": fatValue, @"b": fatValue,
            @"c": fatValue, @"d": fatValue});
        NSDictionary *nanBinding = LCUpdaterSanitizedAppBinding(@{
            @"kind": @"json", @"boundAt": @(NAN)});
        failures += LCCheck(fatBinding.count == 4 &&
                            nanBinding[@"boundAt"] == nil,
                            @"binding budget single-charge, NaN dropped");
        // Index sanitizer numeric/NSNull validation, case
        // matching, put nil safety, legacy alias protection.
        LCMemoryStorage *fixStorage = [[LCMemoryStorage alloc] init];
        LCUpdaterArchiveStore *fixStore =
            [[LCUpdaterArchiveStore alloc]
                initWithArchiveDirectory:archiveDir
                                 storage:fixStorage
                         indexDefaultsKey:@"fixIndex"];
        NSDictionary *nilEntry = nil;
        [fixStore putIndexEntry:nilEntry];
        [fixStore putIndexEntry:@{@"appName": @"NoFile"}];
        [fixStore putIndexEntry:@{
            @"file": @"Case.ipa",
            @"schemaVersion": [NSNull null],
            @"actualSize": @YES,
            @"fileInode": @YES,
            @"fileSize": @-5,
            @"fileMtime": @-1,
            @"preUpdateBackup": @2,
            @"preUpdateBackupDeletePending": @1,
            @"sourceURL": @"https://example.com/apps.json?token=<redacted>",
        }];
        NSDictionary *fixEntry =
            [fixStore indexEntryForFileName:@"case.ipa"];
        failures += LCCheck(
            fixEntry != nil &&
            fixEntry[@"schemaVersion"] == [NSNull null] &&
            fixEntry[@"actualSize"] == [NSNull null] &&
            fixEntry[@"fileInode"] == nil &&
            fixEntry[@"fileSize"] == nil &&
            fixEntry[@"fileMtime"] == nil &&
            fixEntry[@"preUpdateBackup"] == nil &&
            [fixEntry[@"preUpdateBackupDeletePending"]
                isEqual:@YES] &&
            ![fixEntry[@"sourceURL"] containsString:@"secret"],
            @"index sanitizer numeric/NSNull/case/put-nil");
        [fixStore putIndexEntry:@{@"file": @"CASE.ipa",
                                  @"appName": @"New"}];
        failures += LCCheck(
            [fixStore indexEntries].count == 1 &&
            [[fixStore indexEntryForFileName:@"case.IPA"][@"appName"]
                isEqualToString:@"New"],
            @"index put dedupes filename case variants");
        [fixStore putIndexEntry:@{
            @"file": @"Case.ipa",
            @"sourceURL": @"https://example.com/apps.json"}];
        [fixStore updateIndexEntryForFileName:@"case.ipa"
            fields:@{@"sourceURL": @"https://evil.example/x.json",
                     @"url": @"https://evil.example/y.json"}
            removingKeys:@[@"sourceURL"]];
        NSDictionary *afterAlias =
            [fixStore indexEntryForFileName:@"Case.ipa"];
        failures += LCCheck(
            [afterAlias[@"sourceURL"]
                isEqualToString:@"https://example.com/apps.json"] &&
            afterAlias[@"url"] == nil,
            @"updateIndexEntry cannot rewrite legacy URL aliases");
    }

    // Batch 7 direct-link placeholder identity: derived
    // name/version + link as its own source context forms a
    // valid slot, and the signed query never lands in the
    // canonical identity in clear.
    {
        NSURL *signedURL = [NSURL URLWithString:
            @"https://downloads.example/My_App.ipa?token=SECRET99"];
        LCUpdaterArchiveIdentity *direct = LCIdentity(
            LCUpdaterDirectIPAAppNameForURL(signedURL), nil,
            LCUpdaterDirectIPAPlaceholderVersionForURL(signedURL),
            signedURL.absoluteString, signedURL.absoluteString,
            @"https");
        failures += LCCheck(
            direct.isValid &&
            [direct.appName isEqualToString:@"My App"] &&
            [direct.version isEqualToString:@"direct"] &&
            ![direct.canonicalSourceURL
                containsString:@"SECRET99"] &&
            ![direct.canonicalDownloadURL
                containsString:@"SECRET99"] &&
            [direct.slotFileName containsString:@"_direct_"],
            @"direct-link placeholder identity valid, token hashed");
        NSURL *httpURL = [NSURL URLWithString:
            @"http://downloads.example/App_1.0.ipa"];
        LCUpdaterDownloadURLPolicyResult *upgraded =
            LCUpdaterEvaluateDirectIPADownloadURL(httpURL);
        // The request carries the policy-resolved URL as
        // BOTH source and download context, so the http and
        // https spellings of one public link land in the
        // same archive slot instead of downloading twice.
        LCUpdaterArchiveIdentity *upgradedIdentity = LCIdentity(
            LCUpdaterDirectIPAAppNameForURL(httpURL), nil,
            LCUpdaterDirectIPAPlaceholderVersionForURL(httpURL),
            upgraded.resolvedURL.absoluteString,
            upgraded.resolvedURL.absoluteString, @"https");
        NSURL *httpsURL = [NSURL URLWithString:
            @"https://downloads.example/App_1.0.ipa"];
        LCUpdaterDownloadURLPolicyResult *httpsPolicy =
            LCUpdaterEvaluateDirectIPADownloadURL(httpsURL);
        LCUpdaterArchiveIdentity *httpsIdentity = LCIdentity(
            LCUpdaterDirectIPAAppNameForURL(httpsURL), nil,
            LCUpdaterDirectIPAPlaceholderVersionForURL(httpsURL),
            httpsPolicy.resolvedURL.absoluteString,
            httpsPolicy.resolvedURL.absoluteString, @"https");
        failures += LCCheck(
            upgraded.allowed && upgradedIdentity.isValid &&
            [upgradedIdentity.canonicalSourceURL
                hasPrefix:@"https://"] &&
            [upgradedIdentity.canonicalDownloadURL
                hasPrefix:@"https://"] &&
            httpsPolicy.allowed && httpsIdentity.isValid &&
            [upgradedIdentity.canonicalSourceURL
                isEqualToString:
                    httpsIdentity.canonicalSourceURL] &&
            [upgradedIdentity.canonicalDownloadURL
                isEqualToString:
                    httpsIdentity.canonicalDownloadURL] &&
            [upgradedIdentity.slotFileName
                isEqualToString:httpsIdentity.slotFileName],
            @"direct-link http/https spellings share one slot");
    }

    // Local import rename dedup (route-A r2 M1): same bytes
    // under a different file name (different placeholder
    // appName/version) share digest and slot; a record
    // written by the first pick — including the legacy
    // canonical form with the /<file name> tail — compares
    // exact against the renamed re-import.
    {
        NSString *hash = [@"" stringByPaddingToLength:64
            withString:@"b" startingAtIndex:0];
        NSString *identityString =
            [@"file:///local-import/" stringByAppendingString:hash];
        LCUpdaterArchiveIdentity *first = LCIdentity(
            @"Example", nil, @"1.0",
            identityString, identityString, @"file");
        LCUpdaterArchiveIdentity *renamed = LCIdentity(
            @"Example (1)", nil, @"local",
            identityString, identityString, @"file");
        NSString *legacyString = [identityString
            stringByAppendingString:@"/Example_1.0.ipa"];
        LCUpdaterArchiveIdentity *legacy = LCIdentity(
            @"Example", nil, @"1.0",
            legacyString, legacyString, @"file");
        failures += LCCheck(
            first.isValid && renamed.isValid && legacy.isValid &&
            [first.provenanceDigest
                isEqualToString:renamed.provenanceDigest] &&
            [first.slotFileName
                isEqualToString:renamed.slotFileName] &&
            [legacy.canonicalSourceURL
                isEqualToString:identityString] &&
            [legacy.slotFileName
                isEqualToString:first.slotFileName],
            @"local-import renamed copy shares slot/digest");
        NSDictionary *record = @{
            @"schemaVersion": @(LCUpdaterArchiveProvenanceSchemaVersion),
            @"file": first.slotFileName,
            @"appName": @"Example",
            @"version": @"1.0",
            @"canonicalSourceURL": legacyString,
            @"canonicalDownloadURL": legacyString,
            @"downloadScheme": @"file",
            @"actualSize": @1234,
            @"actualSHA256": hash,
        };
        failures += LCCheck(
            LCUpdaterCompareArchiveRecord(
                record, renamed, renamed.slotFileName) ==
                LCUpdaterArchiveProvenanceMatchExact,
            @"local-import record matches renamed re-import");
        // Different content still splits.
        NSString *otherHash = [@"" stringByPaddingToLength:64
            withString:@"c" startingAtIndex:0];
        NSString *otherString =
            [@"file:///local-import/" stringByAppendingString:otherHash];
        LCUpdaterArchiveIdentity *other = LCIdentity(
            @"Example", nil, @"1.0",
            otherString, otherString, @"file");
        failures += LCCheck(
            ![other.slotFileName isEqualToString:first.slotFileName] &&
            LCUpdaterCompareArchiveRecord(
                record, other, other.slotFileName) !=
                LCUpdaterArchiveProvenanceMatchExact,
            @"local-import different content, different slot");
    }

    [[NSFileManager defaultManager] removeItemAtPath:archiveDir error:nil];
    return failures == 0 ? 0 : 1;
}
