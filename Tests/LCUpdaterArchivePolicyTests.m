// LCAppUpdater — macOS tests for archive retention, handoff and delete policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterArchivePolicy.h"
#import <errno.h>
#import <sys/stat.h>

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// Validate and decode one persisted install-handoff record. The archive path
/// must exist as a regular file strictly contained under `archiveDirectory`
/// without symlink components. `handoffDate` must be a finite non-Boolean
/// number, and `bundleIdentifier` (when present) must be a string. The
/// persisted `completed` flag is intentionally ignored so restored handoffs
/// must pass fresh reconciliation before any automatic deletion.
static BOOL LCUpdaterParseInstallHandoffRecord(
    id record,
    NSString *archiveDirectory,
    NSString **outPath,
    NSString **outBundleIdentifier,
    NSDate **outHandoffDate) {
    return LCUpdaterParseInstallHandoffRecordEx(
        record, archiveDirectory, outPath, outBundleIdentifier,
        outHandoffDate, NULL, NULL, NULL, NULL);
}

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    printf("::error::FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCExpect(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

static BOOL LCWriteText(NSString *path, NSString *text) {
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

static LCUpdaterArchivePlanEntry *LCEntry(NSString *path, NSString *group, int64_t size) {
    return [LCUpdaterArchivePlanEntry entryWithPath:path groupKey:group size:size];
}

static NSArray<NSString *> *LCPaths(NSArray<LCUpdaterArchivePlanEntry *> *entries) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (LCUpdaterArchivePlanEntry *entry in entries) {
        [paths addObject:entry.path];
    }
    return paths;
}

static int LCExpectPaths(NSString *name,
                         NSArray<LCUpdaterArchivePlanEntry *> *input,
                         NSUInteger keep,
                         int64_t cap,
                         NSSet<NSString *> *protectedPaths,
                         NSString *exceptPath,
                         NSArray<NSString *> *expected) {
    NSArray<LCUpdaterArchivePlanEntry *> *plan = LCUpdaterPlanArchivePruning(
        input, keep, cap, protectedPaths, exceptPath);
    NSArray<NSString *> *actual = LCPaths(plan);
    if (![actual isEqual:expected]) {
        fprintf(stderr, "  expected %s, got %s\n",
                expected.description.UTF8String, actual.description.UTF8String);
        return LCFail(name);
    }
    return LCPass(name);
}

int main(void) {
    int failures = 0;

    // Stored preference normalization and migration compatibility.
    struct { id value; NSUInteger expected; NSString *name; } keepCases[] = {
        { nil, 2, @"missing keep count defaults to 2" },
        { @0, 0, @"0 copies is accepted" },
        { @1, 1, @"1 copy is accepted" },
        { @2, 2, @"2 copies is accepted" },
        { @3, 3, @"3 copies is accepted" },
        { @(-1), 2, @"negative keep count falls back to 2" },
        { @4, 2, @"out-of-range keep count falls back to 2" },
        { @1.5, 2, @"fractional keep count falls back to 2" },
        { @(NAN), 2, @"non-finite keep count falls back to 2" },
        { @(INFINITY), 2, @"infinite keep count falls back to 2" },
        { @(-INFINITY), 2, @"negative infinite keep count falls back to 2" },
        { @NO, 2, @"Boolean false keep count falls back to 2" },
        { @YES, 2, @"Boolean true keep count falls back to 2" },
        { @"0", 2, @"non-number keep count falls back to 2" },
        { @"false", 2, @"numeric string false keep count falls back to 2" },
    };
    for (NSUInteger i = 0; i < sizeof(keepCases) / sizeof(keepCases[0]); i++) {
        NSUInteger actual = LCUpdaterNormalizeAppArchiveKeepCount(keepCases[i].value);
        if (actual != keepCases[i].expected) {
            failures += LCFail(keepCases[i].name);
        } else {
            failures += LCPass(keepCases[i].name);
        }
    }

    struct { id value; BOOL expected; NSString *name; } numericCases[] = {
        { @0, YES, @"numeric zero is a valid finite config number" },
        { @1.5, YES, @"finite fractional config number is valid" },
        { @(-3), YES, @"finite negative config number is valid for range checks" },
        { @NO, NO, @"JSON/Objective-C Boolean false is rejected as numeric config" },
        { @YES, NO, @"JSON/Objective-C Boolean true is rejected as numeric config" },
        { @"false", NO, @"string false is rejected as numeric config" },
        { @"12", NO, @"numeric string is rejected as numeric config" },
        { [NSNull null], NO, @"null is rejected as numeric config" },
        { nil, NO, @"missing numeric config is rejected" },
        { @(NAN), NO, @"NaN is rejected as numeric config" },
        { @(INFINITY), NO, @"positive infinity is rejected as numeric config" },
        { @(-INFINITY), NO, @"negative infinity is rejected as numeric config" },
    };
    for (NSUInteger i = 0; i < sizeof(numericCases) / sizeof(numericCases[0]); i++) {
        BOOL actual = LCUpdaterConfigNumberIsValid(numericCases[i].value);
        failures += LCExpect(actual == numericCases[i].expected, numericCases[i].name);
    }

    // Config-backup bool toggles: CFBoolean (setBool:/JSON) and
    // legacy numeric 0/1 normalize; everything else is skipped.
    failures += LCExpect(
        [LCUpdaterConfigNormalizedBool(@YES) isEqual:@YES] &&
        [LCUpdaterConfigNormalizedBool(@NO) isEqual:@NO],
        @"config bool accepts genuine CFBoolean");
    failures += LCExpect(
        [LCUpdaterConfigNormalizedBool(@1) isEqual:@YES] &&
        [LCUpdaterConfigNormalizedBool(@0) isEqual:@NO],
        @"config bool accepts legacy numeric 0/1");
    failures += LCExpect(
        LCUpdaterConfigNormalizedBool(@2) == nil &&
        LCUpdaterConfigNormalizedBool(@0.5) == nil &&
        LCUpdaterConfigNormalizedBool(@"yes") == nil &&
        LCUpdaterConfigNormalizedBool([NSNull null]) == nil &&
        LCUpdaterConfigNormalizedBool(nil) == nil,
        @"config bool rejects non-boolean values");
    {
        // JSON round-trip shape: true/false decode as CFBoolean and
        // must survive normalize (the old numeric gate dropped them).
        NSData *json = [@"{\"on\":true,\"off\":false}"
            dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *decoded = [NSJSONSerialization
            JSONObjectWithData:json options:0 error:nil];
        failures += LCExpect(
            [LCUpdaterConfigNormalizedBool(decoded[@"on"]) isEqual:@YES] &&
            [LCUpdaterConfigNormalizedBool(decoded[@"off"]) isEqual:@NO],
            @"config bool survives JSON true/false decode");
    }

    NSArray<LCUpdaterArchivePlanEntry *> *twoPerApp = @[
        LCEntry(@"/a/v3.ipa", @"app.a", 100),
        LCEntry(@"/a/v2.ipa", @"app.a", 100),
        LCEntry(@"/a/v1.ipa", @"app.a", 100),
        LCEntry(@"/b/v2.ipa", @"app.b", 100),
        LCEntry(@"/b/v1.ipa", @"app.b", 100),
    ];
    failures += LCExpectPaths(@"keep=0 never prunes per app", twoPerApp, 0, 100000,
                              [NSSet set], nil, @[]);
    failures += LCExpectPaths(@"keep=1 removes older versions per app", twoPerApp, 1, 100000,
                              [NSSet set], nil, @[@"/a/v2.ipa", @"/a/v1.ipa", @"/b/v1.ipa"]);
    failures += LCExpectPaths(@"keep=2 removes only the per-app overflow", twoPerApp, 2, 100000,
                              [NSSet set], nil, @[@"/a/v1.ipa"]);
    failures += LCExpectPaths(@"keep=3 keeps up to three versions", twoPerApp, 3, 100000,
                              [NSSet set], nil, @[]);

    failures += LCExpectPaths(@"just-archived file is never pruned", twoPerApp, 0, 250,
                              [NSSet set], @"/a/v3.ipa",
                              @[@"/b/v1.ipa", @"/b/v2.ipa", @"/a/v1.ipa"]);
    failures += LCExpectPaths(@"protected files are skipped during per-app pruning", twoPerApp, 1, 100000,
                              [NSSet setWithObject:@"/a/v2.ipa"], nil, @[@"/a/v1.ipa", @"/b/v1.ipa"]);
    failures += LCExpectPaths(@"protected files are skipped during global cap pruning", twoPerApp, 0, 250,
                              [NSSet setWithArray:@[@"/a/v1.ipa", @"/b/v1.ipa"]], nil,
                              @[@"/b/v2.ipa", @"/a/v2.ipa", @"/a/v3.ipa"]);
    failures += LCExpectPaths(@"global cap compares by bytes, not entry count", @[
        LCEntry(@"/c.ipa", @"c", 400),
        LCEntry(@"/b.ipa", @"b", 300),
        LCEntry(@"/a.ipa", @"a", 300),
    ], 0, 600, [NSSet set], nil, @[@"/a.ipa", @"/b.ipa"]);
    failures += LCExpectPaths(@"total equal to cap is allowed", @[
        LCEntry(@"/b.ipa", @"b", 300),
        LCEntry(@"/a.ipa", @"a", 300),
    ], 0, 600, [NSSet set], nil, @[]);
    failures += LCExpectPaths(@"keep=0 still enforces the 2 GB-style global cap", @[
        LCEntry(@"/new.ipa", @"a", 60),
        LCEntry(@"/old.ipa", @"a", 60),
    ], 0, 60, [NSSet set], @"/new.ipa", @[@"/old.ipa"]);
    failures += LCExpectPaths(@"empty archive list is safe", @[], 0, 0, [NSSet set], nil, @[]);
    // >cap single archive: keep>0 retains the newest per app
    // (8 GB download ceiling vs 2 GB aggregate cap); older
    // copies still prune around it.
    failures += LCExpectPaths(@"keep>0 newest per app exempt from cap", @[
        LCEntry(@"/big/new.ipa", @"big", 3000),
        LCEntry(@"/big/old.ipa", @"big", 3000),
        LCEntry(@"/small/new.ipa", @"small", 100),
    ], 2, 2000, [NSSet set], nil, @[@"/big/old.ipa"]);

    // Superseded backup designations: two handed-off updates of
    // one app designate two backups; keep 1 must not strand
    // both. The older designation supersedes, the newer stays.
    {
        NSArray<LCUpdaterArchivePlanEntry *> *twoBackups = @[
            LCEntry(@"/a/v2.ipa", @"app.a", 100),
            LCEntry(@"/a/v1.ipa", @"App.A", 100),
            LCEntry(@"/b/v1.ipa", @"app.b", 100),
        ];
        NSSet<NSString *> *designated = [NSSet setWithArray:
            @[@"/a/v2.ipa", @"/a/v1.ipa", @"/b/v1.ipa"]];
        failures += LCExpect(
            [LCUpdaterSupersededBackupDesignationPaths(
                 twoBackups, 1, designated, designated, nil)
                isEqualToSet:[NSSet setWithObject:@"/a/v1.ipa"]],
            @"older backup superseded by newer handed-off backup");
        // A merely prepared (not handed-off) newer designation
        // supersedes nothing: cancelling it must not strand
        // the older rollback.
        failures += LCExpect(
            LCUpdaterSupersededBackupDesignationPaths(
                twoBackups, 1, designated,
                [NSSet setWithObject:@"/a/v1.ipa"], nil).count == 0,
            @"prepared newer backup supersedes nothing");
        // Within the keep count both designations stay.
        failures += LCExpect(
            LCUpdaterSupersededBackupDesignationPaths(
                twoBackups, 2, designated, designated, nil)
                .count == 0,
            @"backups within keep count keep designations");
        // Keep 0: the older backup still supersedes.
        failures += LCExpect(
            [LCUpdaterSupersededBackupDesignationPaths(
                 twoBackups, 0, designated, designated, nil)
                isEqualToSet:[NSSet setWithObject:@"/a/v1.ipa"]],
            @"keep 0 older backup superseded");
        // The excepted (just-archived) path is never stripped.
        failures += LCExpect(
            LCUpdaterSupersededBackupDesignationPaths(
                twoBackups, 1, designated, designated,
                @"/a/v1.ipa").count == 0,
            @"excepted backup keeps designation");
        // A plain newer archive does not supersede: only a
        // newer handed-off backup does.
        failures += LCExpect(
            LCUpdaterSupersededBackupDesignationPaths(
                twoBackups, 1,
                [NSSet setWithObject:@"/a/v1.ipa"],
                [NSSet setWithObject:@"/a/v1.ipa"], nil).count == 0,
            @"no newer handed-off backup, no supersession");
    }

    NSDate *handoff = [NSDate dateWithTimeIntervalSince1970:1000];
    NSDate *before = [NSDate dateWithTimeIntervalSince1970:999];
    NSDate *at = [NSDate dateWithTimeIntervalSince1970:1000];
    NSDate *after = [NSDate dateWithTimeIntervalSince1970:1001];

    LCUpdaterInstalledAppMarker *oldMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                      installationDate:before
                                                                                            bundlePath:nil
                                                                                 installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *atMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                     installationDate:at
                                                                                           bundlePath:nil
                                                                                installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *newMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                      installationDate:after
                                                                                            bundlePath:nil
                                                                                 installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *signFailedMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                            installationDate:after
                                                                                                  bundlePath:nil
                                                                                       installationSucceeded:NO];
    LCUpdaterInstalledAppMarker *otherMarker = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.b"
                                                                                        installationDate:after
                                                                                              bundlePath:nil
                                                                                   installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *nilDate = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                 installationDate:nil
                                                                                       bundlePath:nil
                                                                            installationSucceeded:YES];

    if (LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[oldMarker])) {
        failures += LCFail(@"older installation does not confirm handoff");
    } else {
        failures += LCPass(@"older installation does not confirm handoff");
    }
    if (!LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[atMarker])) {
        failures += LCFail(@"installation at handoff timestamp confirms handoff");
    } else {
        failures += LCPass(@"installation at handoff timestamp confirms handoff");
    }
    if (!LCUpdaterInstallHandoffFinished(@"APP.A", handoff, @[newMarker])) {
        failures += LCFail(@"matching bundle is case-insensitive");
    } else {
        failures += LCPass(@"matching bundle is case-insensitive");
    }
    if (LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[otherMarker])) {
        failures += LCFail(@"other app completion does not confirm handoff");
    } else {
        failures += LCPass(@"other app completion does not confirm handoff");
    }
    if (!LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[nilDate, otherMarker, newMarker])) {
        failures += LCFail(@"valid marker after nil/other markers confirms handoff");
    } else {
        failures += LCPass(@"valid marker after nil/other markers confirms handoff");
    }
    if (LCUpdaterInstallHandoffFinished(nil, handoff, @[otherMarker])) {
        failures += LCFail(@"handoff without bundle ID never confirms an install");
    } else {
        failures += LCPass(@"handoff without bundle ID never confirms an install");
    }
    if (LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[nilDate])) {
        failures += LCFail(@"missing installation date never confirms handoff");
    } else {
        failures += LCPass(@"missing installation date never confirms handoff");
    }
    if (!LCUpdaterInstallHandoffFinished(@"app.a", handoff, @[signFailedMarker])) {
        failures += LCFail(@"finished install releases manual-delete protection even if signing failed");
    } else {
        failures += LCPass(@"finished install releases manual-delete protection even if signing failed");
    }
    if (LCUpdaterInstallHandoffSucceeded(@"app.a", handoff, @[signFailedMarker])) {
        failures += LCFail(@"signature-failed install is not confirmed successful");
    } else {
        failures += LCPass(@"signature-failed install is not confirmed successful");
    }
    if (!LCUpdaterInstallHandoffSucceeded(@"app.a", handoff, @[newMarker])) {
        failures += LCFail(@"verified install is confirmed successful");
    } else {
        failures += LCPass(@"verified install is confirmed successful");
    }

    struct {
        BOOL executableExists;
        BOOL signingSkipped;
        BOOL signatureValid;
        BOOL expected;
        NSString *name;
    } usableCases[] = {
        { YES, NO, YES, YES, @"valid signature makes the bundle usable" },
        { YES, NO, NO, NO, @"invalid signature keeps the bundle unconfirmed" },
        { YES, YES, NO, NO, @"untrusted skipped-signing flag does not confirm success" },
        { NO, NO, YES, NO, @"missing executable is never usable" },
        { NO, YES, YES, NO, @"missing executable is not rescued by skipped signing" },
    };
    for (NSUInteger i = 0; i < sizeof(usableCases) / sizeof(usableCases[0]); i++) {
        BOOL actual = LCUpdaterInstalledBundleIsUsable(
            usableCases[i].executableExists,
            usableCases[i].signingSkipped,
            usableCases[i].signatureValid);
        if (actual != usableCases[i].expected) {
            failures += LCFail(usableCases[i].name);
        } else {
            failures += LCPass(usableCases[i].name);
        }
    }

    NSDictionary *forgedSkipMetadata = @{
        @"doUseLCBundleId": @YES,
        @"LCOrignalBundleIdentifier": @"app.a",
        @"dontSign": @YES,
        @"is32bit": @YES,
    };
    NSString *observedForgedIdentity =
        LCUpdaterObservedInstalledBundleIdentifier(@"com.example.other", forgedSkipMetadata);
    LCUpdaterInstalledAppMarker *forgedIdentityMarker =
        [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:observedForgedIdentity ?: @""
                                              installationDate:after
                                                    bundlePath:nil
                                         installationSucceeded:YES];
    failures += LCExpect([observedForgedIdentity isEqualToString:@"com.example.other"] &&
                         !LCUpdaterInstallHandoffSucceeded(@"app.a", handoff, @[forgedIdentityMarker]),
                         @"LCAppInfo bundle-ID override cannot forge an expected handoff match");
    NSString *observedLegitimateIdentity =
        LCUpdaterObservedInstalledBundleIdentifier(@"app.a", forgedSkipMetadata);
    LCUpdaterInstalledAppMarker *legitimateIdentityMarker =
        [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:observedLegitimateIdentity ?: @""
                                              installationDate:after
                                                    bundlePath:nil
                                         installationSucceeded:YES];
    failures += LCExpect([observedLegitimateIdentity isEqualToString:@"app.a"] &&
                         LCUpdaterInstallHandoffSucceeded(@"app.a", handoff, @[legitimateIdentityMarker]),
                         @"installed Info.plist identity still matches its expected handoff");

    // An install completion releases manual protection for every handoff
    // whose bundle finished, but keep=0 auto-deletion requires unambiguous
    // attribution: exactly one pending handoff for that bundle and a
    // verified usable installation. Overlapping handoffs for the same bundle
    // retain every archive instead of guessing which one LiveContainer used.
    LCUpdaterPendingHandoffSummary *olderA =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/a/v1.ipa"
                                       bundleIdentifier:@"app.a"
                                            handoffDate:handoff];
    LCUpdaterPendingHandoffSummary *newerA =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/a/v2.ipa"
                                       bundleIdentifier:@"APP.A"
                                            handoffDate:at];
    LCUpdaterPendingHandoffSummary *futureA =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/a/v3.ipa"
                                       bundleIdentifier:@"app.a"
                                            handoffDate:[NSDate dateWithTimeIntervalSince1970:1002]];
    LCUpdaterPendingHandoffSummary *otherB =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/b/v1.ipa"
                                       bundleIdentifier:@"app.b"
                                            handoffDate:handoff];
    LCUpdaterPendingHandoffSummary *missingBundle =
        [LCUpdaterPendingHandoffSummary summaryWithPath:@"/missing.ipa"
                                       bundleIdentifier:nil
                                            handoffDate:after];
    LCUpdaterInstalledAppMarker *finishedA = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.a"
                                                                                    installationDate:after
                                                                                          bundlePath:nil
                                                                               installationSucceeded:YES];
    LCUpdaterInstalledAppMarker *finishedB = [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:@"app.b"
                                                                                    installationDate:after
                                                                                          bundlePath:nil
                                                                               installationSucceeded:YES];
    finishedA.installedVersion = @"1.0";
    finishedB.installedVersion = @"1.0";
    olderA.targetVersion = @"1.0";
    newerA.targetVersion = @"1.0";
    futureA.targetVersion = @"1.0";
    otherB.targetVersion = @"1.0";
    NSArray<LCUpdaterPendingHandoffSummary *> *overlappingPending = @[olderA, newerA, futureA, otherB, missingBundle];
    NSSet<NSString *> *finishedPaths = LCUpdaterFinishedHandoffPaths(overlappingPending, @[finishedA, finishedB]);
    if (![finishedPaths isEqualToSet:[NSSet setWithArray:@[@"/a/v1.ipa", @"/a/v2.ipa", @"/b/v1.ipa"]]]) {
        failures += LCFail(@"finished handoffs release protection by bundle and time");
    } else {
        failures += LCPass(@"finished handoffs release protection by bundle and time");
    }
    NSSet<NSString *> *ambiguousAutoDelete = LCUpdaterAutoDeleteHandoffPaths(overlappingPending, @[finishedA, finishedB]);
    if (![ambiguousAutoDelete isEqualToSet:[NSSet set]]) {
        failures += LCFail(@"bundle-less pending overlap blocks identified auto-delete");
    } else {
        failures += LCPass(@"bundle-less pending overlap blocks identified auto-delete");
    }
    NSArray<LCUpdaterPendingHandoffSummary *> *identifiedOnly = @[olderA, newerA, futureA, otherB];
    NSSet<NSString *> *resolvedAmbiguityAutoDelete =
        LCUpdaterAutoDeleteHandoffPaths(identifiedOnly, @[finishedA, finishedB]);
    if (![resolvedAmbiguityAutoDelete isEqualToSet:[NSSet setWithObject:@"/b/v1.ipa"]]) {
        failures += LCFail(@"identified auto-delete resumes when bundle-less ambiguity is gone");
    } else {
        failures += LCPass(@"identified auto-delete resumes when bundle-less ambiguity is gone");
    }
    NSSet<NSString *> *uniqueAutoDelete = LCUpdaterAutoDeleteHandoffPaths(@[olderA, otherB], @[finishedA, finishedB]);
    if (![uniqueAutoDelete isEqualToSet:[NSSet setWithArray:@[@"/a/v1.ipa", @"/b/v1.ipa"]]]) {
        failures += LCFail(@"unique verified handoff is eligible for auto-delete");
    } else {
        failures += LCPass(@"unique verified handoff is eligible for auto-delete");
    }
    NSSet<NSString *> *failedSignAutoDelete = LCUpdaterAutoDeleteHandoffPaths(@[olderA, otherB], @[signFailedMarker, finishedB]);
    if (![failedSignAutoDelete isEqualToSet:[NSSet setWithObject:@"/b/v1.ipa"]]) {
        failures += LCFail(@"unverified signing blocks keep=0 auto-delete");
    } else {
        failures += LCPass(@"unverified signing blocks keep=0 auto-delete");
    }

    struct { NSUInteger keep; BOOL confirmed; BOOL busy; BOOL expected; NSString *name; } autoDeleteCases[] = {
        { 0, YES, NO, YES, @"keep=0 confirmed idle file auto-deletes" },
        { 0, NO, NO, NO, @"keep=0 failed/cancelled/unconfirmed keeps file" },
        { 0, YES, YES, NO, @"keep=0 busy file is kept for retry" },
        { 1, YES, NO, NO, @"keep=1 confirmed install keeps file" },
        { 2, YES, NO, NO, @"keep=2 confirmed install keeps file" },
        { 3, YES, NO, NO, @"keep=3 confirmed install keeps file" },
    };
    for (NSUInteger i = 0; i < sizeof(autoDeleteCases) / sizeof(autoDeleteCases[0]); i++) {
        BOOL actual = LCUpdaterShouldAutoDeleteAfterInstall(
            autoDeleteCases[i].keep,
            autoDeleteCases[i].confirmed,
            autoDeleteCases[i].busy);
        if (actual != autoDeleteCases[i].expected) {
            failures += LCFail(autoDeleteCases[i].name);
        } else {
            failures += LCPass(autoDeleteCases[i].name);
        }
    }

    // Deletion error classification, including wrapped POSIX errors.
    NSError *enoent = [NSError errorWithDomain:NSPOSIXErrorDomain code:ENOENT userInfo:nil];
    NSError *ebusy = [NSError errorWithDomain:NSPOSIXErrorDomain code:EBUSY userInfo:nil];
    NSError *eacces = [NSError errorWithDomain:NSPOSIXErrorDomain code:EACCES userInfo:nil];
    NSError *erofs = [NSError errorWithDomain:NSPOSIXErrorDomain code:EROFS userInfo:nil];
    NSError *eperm = [NSError errorWithDomain:NSPOSIXErrorDomain code:EPERM userInfo:nil];
    NSError *cocoaMissing = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:nil];
    NSError *cocoaPermission = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteNoPermissionError userInfo:nil];
    NSError *cocoaLocked = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileLockingError userInfo:nil];
    NSError *wrappedBusy = [NSError errorWithDomain:NSCocoaErrorDomain
                                                code:NSFileWriteUnknownError
                                            userInfo:@{NSUnderlyingErrorKey: ebusy}];
    NSError *other = [NSError errorWithDomain:@"Test" code:1 userInfo:nil];
    struct { NSError *error; LCUpdaterArchiveDeleteFailure expected; NSString *name; } errorCases[] = {
        { enoent, LCUpdaterArchiveDeleteFailureNotFound, @"ENOENT is not-found" },
        { ebusy, LCUpdaterArchiveDeleteFailureBusy, @"EBUSY is busy" },
        { eacces, LCUpdaterArchiveDeleteFailurePermissionDenied, @"EACCES is permission denied" },
        { erofs, LCUpdaterArchiveDeleteFailurePermissionDenied, @"EROFS is permission denied" },
        { eperm, LCUpdaterArchiveDeleteFailureIdentityMismatch, @"EPERM is identity mismatch, not permission" },
        { cocoaMissing, LCUpdaterArchiveDeleteFailureNotFound, @"Cocoa missing-file error is not-found" },
        { cocoaPermission, LCUpdaterArchiveDeleteFailurePermissionDenied, @"Cocoa permission error is permission denied" },
        { cocoaLocked, LCUpdaterArchiveDeleteFailureBusy, @"Cocoa locking error is busy" },
        { wrappedBusy, LCUpdaterArchiveDeleteFailureBusy, @"wrapped POSIX EBUSY is busy" },
        { other, LCUpdaterArchiveDeleteFailureOther, @"unknown errors stay generic" },
        { nil, LCUpdaterArchiveDeleteFailureOther, @"nil errors stay generic" },
    };
    for (NSUInteger i = 0; i < sizeof(errorCases) / sizeof(errorCases[0]); i++) {
        LCUpdaterArchiveDeleteFailure actual = LCUpdaterClassifyArchiveDeleteError(errorCases[i].error);
        if (actual != errorCases[i].expected) {
            failures += LCFail(errorCases[i].name);
        } else {
            failures += LCPass(errorCases[i].name);
        }
    }

    // Archive containment uses a canonical root and rejects symlinks below
    // it. Deletion revalidates the complete path via directory descriptors and
    // unlinks only a regular file, leaving outside sentinels untouched.
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tempRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lcappupdater-archive-policy-%@", NSUUID.UUID.UUIDString]];
    NSString *archiveRoot = [tempRoot stringByAppendingPathComponent:@"LCAppUpdaterDownloads"];
    NSString *outsideRoot = [tempRoot stringByAppendingPathComponent:@"Outside"];
    [fm createDirectoryAtPath:archiveRoot withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:outsideRoot withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *regularArchive = [archiveRoot stringByAppendingPathComponent:@"App_12345678_1.0.ipa"];
    NSString *nestedArchive = [archiveRoot stringByAppendingPathComponent:@"Safe/Nested.ipa"];
    LCWriteText(regularArchive, @"regular-ipa");
    LCWriteText(nestedArchive, @"nested-ipa");
    failures += LCExpect(LCUpdaterPathIsContainedInDirectory(regularArchive, archiveRoot, YES) &&
                         LCUpdaterPathIsContainedInDirectory(nestedArchive, archiveRoot, YES) &&
                         !LCUpdaterPathIsContainedInDirectory(archiveRoot, archiveRoot, YES) &&
                         !LCUpdaterPathIsContainedInDirectory([tempRoot stringByAppendingPathComponent:@"Missing.ipa"],
                                                              archiveRoot, YES),
                         @"archive containment accepts regular descendants and rejects root/missing paths");

    NSString *outsideSentinel = [outsideRoot stringByAppendingPathComponent:@"Sentinel.ipa"];
    LCWriteText(outsideSentinel, @"keep-outside");
    NSString *ancestorLink = [archiveRoot stringByAppendingPathComponent:@"LinkedDir"];
    [fm createSymbolicLinkAtPath:ancestorLink withDestinationPath:outsideRoot error:nil];
    NSString *throughAncestor = [ancestorLink stringByAppendingPathComponent:@"Sentinel.ipa"];
    NSError *removeError = nil;
    BOOL refusedAncestor = !LCUpdaterPathIsContainedInDirectory(throughAncestor, archiveRoot, YES) &&
        !LCUpdaterRemoveContainedRegularFile(throughAncestor, archiveRoot, &removeError) &&
        [LCReadText(outsideSentinel) isEqualToString:@"keep-outside"];
    failures += LCExpect(refusedAncestor,
                         @"archive containment/removal rejects symlinked ancestor without deleting outside file");

    NSString *finalLink = [archiveRoot stringByAppendingPathComponent:@"FinalLink.ipa"];
    [fm createSymbolicLinkAtPath:finalLink withDestinationPath:outsideSentinel error:nil];
    removeError = nil;
    BOOL refusedFinalLink = !LCUpdaterPathIsContainedInDirectory(finalLink, archiveRoot, YES) &&
        !LCUpdaterRemoveContainedRegularFile(finalLink, archiveRoot, &removeError) &&
        [LCReadText(outsideSentinel) isEqualToString:@"keep-outside"];
    failures += LCExpect(refusedFinalLink,
                         @"archive containment/removal rejects a symlinked final file");

    NSString *regularDir = [archiveRoot stringByAppendingPathComponent:@"RegularDir"];
    NSString *insideRegularDir = [regularDir stringByAppendingPathComponent:@"child.ipa"];
    LCWriteText(insideRegularDir, @"child");
    removeError = nil;
    failures += LCExpect(!LCUpdaterRemoveContainedRegularFile(regularDir, archiveRoot, &removeError) &&
                         [LCReadText(insideRegularDir) isEqualToString:@"child"],
                         @"archive removal refuses directories instead of recursively deleting them");

    removeError = nil;
    BOOL removedRegular = LCUpdaterRemoveContainedRegularFile(regularArchive, archiveRoot, &removeError);
    removeError = nil;
    BOOL removedMissing = LCUpdaterRemoveContainedRegularFile(regularArchive, archiveRoot, &removeError);
    failures += LCExpect(removedRegular && !removedMissing &&
                         LCUpdaterClassifyArchiveDeleteError(removeError) == LCUpdaterArchiveDeleteFailureNotFound,
                         @"archive removal deletes a regular file and reports missing retries as ENOENT");

    // Regression (Hui 2026-12-28): the folded identity key
    // used as a file-system path. Uppercase archive dir +
    // mixed-case file name: containment of the key fails
    // (case-sensitive prefix) and must classify as identity
    // mismatch, never not-found/permission; resolving the
    // key back to the on-disk spelling deletes for real.
    NSString *mixedArchive = [archiveRoot
        stringByAppendingPathComponent:@"Origin_MixedCase_1.0.ipa"];
    LCWriteText(mixedArchive, @"mixed-ipa");
    NSString *mixedKey = LCUpdaterArchivePathIdentityKey(mixedArchive);
    NSError *containedError = nil;
    BOOL keyContained = LCUpdaterPathIsContainedInDirectoryWithError(
        mixedKey, archiveRoot, YES, &containedError);
    failures += LCExpect(!keyContained &&
                         LCUpdaterClassifyArchiveDeleteError(containedError) ==
                             LCUpdaterArchiveDeleteFailureIdentityMismatch &&
                         [fm fileExistsAtPath:mixedArchive],
                         @"folded identity key is not contained and classifies as identity mismatch");
    NSString *resolvedMixed =
        LCUpdaterResolveContainedPathForIdentityKey(mixedKey, archiveRoot);
    failures += LCExpect([resolvedMixed isEqualToString:
                              mixedArchive.stringByStandardizingPath] &&
                         LCUpdaterResolveContainedPathForIdentityKey(
                             LCUpdaterArchivePathIdentityKey(
                                 [archiveRoot stringByAppendingPathComponent:
                                     @"NoSuchFile.ipa"]),
                             archiveRoot) == nil &&
                         LCUpdaterResolveContainedPathForIdentityKey(
                             LCUpdaterArchivePathIdentityKey(outsideSentinel),
                             archiveRoot) == nil,
                         @"identity key resolves to on-disk spelling; missing/outside keys resolve nil");
    // A handoff record persisted with the folded key as its
    // path (pre-fix builds) still restores, resolved.
    NSDictionary *keyRecord = @{
        @"path": mixedKey,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    NSString *keyParsedPath = nil;
    BOOL keyParsed = LCUpdaterParseInstallHandoffRecord(
        keyRecord, archiveRoot, &keyParsedPath, NULL, NULL);
    failures += LCExpect(keyParsed &&
                         [keyParsedPath isEqualToString:
                              mixedArchive.stringByStandardizingPath],
                         @"handoff record persisted as identity key restores resolved");
    removeError = nil;
    failures += LCExpect(
        LCUpdaterRemoveContainedRegularFile(resolvedMixed, archiveRoot,
                                            &removeError) &&
            ![fm fileExistsAtPath:mixedArchive],
        @"resolved identity-key path deletes the mixed-case archive");

    NSDictionary *validRecord = @{
        @"path": nestedArchive,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    NSString *parsedPath = nil;
    NSString *parsedBundle = nil;
    NSDate *parsedDate = nil;
    BOOL parsedValid = LCUpdaterParseInstallHandoffRecord(validRecord, archiveRoot,
                                                         &parsedPath, &parsedBundle, &parsedDate);
    failures += LCExpect(parsedValid &&
                         [parsedPath isEqualToString:nestedArchive.stringByStandardizingPath] &&
                         [parsedBundle isEqualToString:@"app.example"] &&
                         (NSInteger)[parsedDate timeIntervalSince1970] == 1000,
                         @"valid handoff record parses with normalized path/identity/date");

    NSDictionary *tamperedOutside = @{
        @"path": outsideSentinel,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    NSDictionary *tamperedSymlink = @{
        @"path": throughAncestor,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    NSDictionary *tamperedBooleanDate = @{
        @"path": nestedArchive,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @YES,
        @"completed": @YES,
    };
    NSDictionary *tamperedNonFiniteDate = @{
        @"path": nestedArchive,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @(NAN),
        @"completed": @YES,
    };
    NSDictionary *tamperedBundleType = @{
        @"path": nestedArchive,
        @"bundleIdentifier": @42,
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    NSDictionary *tamperedDirectory = @{
        @"path": regularDir,
        @"bundleIdentifier": @"app.example",
        @"handoffDate": @1000,
        @"completed": @YES,
    };
    failures += LCExpect(!LCUpdaterParseInstallHandoffRecord(tamperedOutside, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedSymlink, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedBooleanDate, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedNonFiniteDate, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedBundleType, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(tamperedDirectory, archiveRoot, NULL, NULL, NULL) &&
                         !LCUpdaterParseInstallHandoffRecord(@"not-a-dictionary", archiveRoot, NULL, NULL, NULL),
                         @"restored handoffs reject outside/symlink paths, nonregular targets, and tampered fields");

    NSString *parsedApp = nil;
    NSString *parsedVersion = nil;
    LCUpdaterParseArchiveFileName(
        @"origin_My_App_1.2.3_0123456789abcdef0123456789abcdef.ipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"My_App"] &&
                         [parsedVersion isEqualToString:@"1.2.3"],
                         @"origin slot filename parses app/version without the digest");
    LCUpdaterParseArchiveFileName(
        @"origin_App_2.0_123_0123456789abcdef0123456789abcdef.tipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"App"] &&
                         [parsedVersion isEqualToString:@"2.0_123"],
                         @"origin slot filename keeps underscored version suffix");
    LCUpdaterParseArchiveFileName(
        @"origin_My_App_2.0_beta_123_0123456789abcdef0123456789abcdef.ipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"My_App"] &&
                         [parsedVersion isEqualToString:@"2.0_beta_123"],
                         @"origin slot filename keeps app and version underscores");
    LCUpdaterParseArchiveFileName(
        @"origin_App_1.0_deadbeef_0123456789abcdef0123456789abcdef.ipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"App"] &&
                         [parsedVersion isEqualToString:@"1.0_deadbeef"],
                         @"origin slot filename keeps hex-like version suffix");
    LCUpdaterParseArchiveFileName(
        @"origin_App_1.2_3.4_0123456789abcdef0123456789abcdef.ipa",
        &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"App"] &&
                         [parsedVersion isEqualToString:@"1.2_3.4"],
                         @"origin slot filename keeps repeated dotted version suffix");
    LCUpdaterParseArchiveFileName(@"Legacy_12345678_8.0.60_123.ipa",
                                  &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"Legacy"] &&
                         [parsedVersion isEqualToString:@"8.0.60_123"],
                         @"legacy hash filename still parses");
    LCUpdaterParseArchiveFileName(@"Plain_1.0.ipa", &parsedApp, &parsedVersion);
    failures += LCExpect([parsedApp isEqualToString:@"Plain"] &&
                         [parsedVersion isEqualToString:@"1.0"],
                         @"plain legacy filename still parses");

    // --- B3: marker target version/build attribution.
    failures += LCExpect(
        LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", @"50",
                                            @"1.3.0", @"50") &&
        !LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", @"50",
                                             @"1.3.0", @"49") &&
        !LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", @"50",
                                             @"1.2.0", @"50") &&
        !LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", @"50",
                                             @"1.3.0", nil) &&
        // Unknown target build matches only an unknown
        // installed build: a marker carrying a build proves a
        // different build of the same version (keep-0 must not
        // delete that build's rollback copy).
        !LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", nil,
                                             @"1.3.0", @"49") &&
        LCUpdaterMarkerMatchesTargetVersion(@"1.3.0", nil,
                                            @"1.3.0", nil) &&
        !LCUpdaterMarkerMatchesTargetVersion(nil, nil,
                                            @"9.9", @"1"),
        @"marker matches target version and build exactly");
    // Finished/auto-delete require target match when recorded.
    {
        NSDate *handoffDate =
            [NSDate dateWithTimeIntervalSince1970:2000];
        LCUpdaterPendingHandoffSummary *summary =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/update.ipa"
               bundleIdentifier:@"app.a"
                    handoffDate:handoffDate];
        summary.targetVersion = @"1.3.0";
        summary.targetBuild = @"50";
        LCUpdaterInstalledAppMarker *wrongBuild =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.a"
                          installationDate:
                              [NSDate dateWithTimeIntervalSince1970:3000]
                                bundlePath:@"/apps/a.app"
                     installationSucceeded:YES];
        wrongBuild.installedVersion = @"1.3.0";
        wrongBuild.installedBuild = @"49";
        // Strict actual target: a different installed build
        // (cancelled handoff + other-route install) must not
        // finish/auto-delete this archive.
        failures += LCExpect(
            ![LCUpdaterFinishedHandoffPaths(@[summary],
                                           @[wrongBuild])
                containsObject:@"/a/update.ipa"] &&
            ![LCUpdaterAutoDeleteHandoffPaths(@[summary],
                                             @[wrongBuild])
                containsObject:@"/a/update.ipa"],
            @"wrong actual build never finishes/deletes");
        // No actual target recorded: fail closed.
        summary.targetVersion = nil;
        summary.targetBuild = nil;
        wrongBuild.installedBuild = @"50";
        failures += LCExpect(
            ![LCUpdaterFinishedHandoffPaths(@[summary],
                                           @[wrongBuild])
                containsObject:@"/a/update.ipa"] &&
            ![LCUpdaterAutoDeleteHandoffPaths(@[summary],
                                             @[wrongBuild])
                containsObject:@"/a/update.ipa"],
            @"legacy no-actual-target fail-closed");
        summary.targetVersion = @"1.3.0";
        summary.targetBuild = @"50";
        wrongBuild.installedBuild = @"50";
        failures += LCExpect(
            [LCUpdaterAutoDeleteHandoffPaths(@[summary],
                                             @[wrongBuild])
                containsObject:@"/a/update.ipa"],
            @"exact target marker auto-deletes");
    }
    // --- D7: unchanged fd delete.
    {
        NSString *root = [tempRoot
            stringByAppendingPathComponent:@"unchanged"];
        NSString *file = [root stringByAppendingPathComponent:@"f.bin"];
        LCWriteText(file, @"hello");
        struct stat st;
        memset(&st, 0, sizeof(st));
        lstat(file.fileSystemRepresentation, &st);
        failures += LCExpect(
            !LCUpdaterRemoveContainedRegularFileIfUnchanged(
                file, root, (uint64_t)st.st_ino + 1, 5,
                (int64_t)st.st_mtimespec.tv_sec,
                (int64_t)st.st_mtimespec.tv_nsec, nil) &&
            [fm fileExistsAtPath:file],
            @"changed inode kept by unchanged delete");
        failures += LCExpect(
            LCUpdaterRemoveContainedRegularFileIfUnchanged(
                file, root, (uint64_t)st.st_ino, 5,
                (int64_t)st.st_mtimespec.tv_sec,
                (int64_t)st.st_mtimespec.tv_nsec, nil) &&
            ![fm fileExistsAtPath:file],
            @"unchanged file deleted by fd");
        NSString *outside = [tempRoot
            stringByAppendingPathComponent:@"outside.bin"];
        LCWriteText(outside, @"secret");
        NSString *link = [root stringByAppendingPathComponent:@"link.bin"];
        [fm createSymbolicLinkAtPath:link
                 withDestinationPath:outside error:nil];
        struct stat linkStat;
        memset(&linkStat, 0, sizeof(linkStat));
        lstat(link.fileSystemRepresentation, &linkStat);
        failures += LCExpect(
            !LCUpdaterRemoveContainedRegularFileIfUnchanged(
                link, root, (uint64_t)linkStat.st_ino,
                (int64_t)linkStat.st_size,
                (int64_t)linkStat.st_mtimespec.tv_sec,
                (int64_t)linkStat.st_mtimespec.tv_nsec, nil) &&
            [fm fileExistsAtPath:outside],
            @"symlink escape never deletes outside file");
        // Single-file root (translation cache shape).
        NSString *single = [tempRoot
            stringByAppendingPathComponent:@"single.json"];
        LCWriteText(single, @"{}");
        memset(&st, 0, sizeof(st));
        lstat(single.fileSystemRepresentation, &st);
        failures += LCExpect(
            LCUpdaterRemoveContainedRegularFileIfUnchanged(
                single, single, (uint64_t)st.st_ino, 2,
                (int64_t)st.st_mtimespec.tv_sec,
                (int64_t)st.st_mtimespec.tv_nsec, nil),
            @"single-file root unchanged delete");
        // Deferring variant (delete under a lock, sweep
        // after): same identity checks, file removed.
        NSString *deferred = [root
            stringByAppendingPathComponent:@"deferred.bin"];
        LCWriteText(deferred, @"bye");
        memset(&st, 0, sizeof(st));
        lstat(deferred.fileSystemRepresentation, &st);
        failures += LCExpect(
            LCUpdaterRemoveContainedRegularFileIfUnchangedDeferringOrphanSweep(
                deferred, root, (uint64_t)st.st_ino, 3,
                (int64_t)st.st_mtimespec.tv_sec,
                (int64_t)st.st_mtimespec.tv_nsec, nil) &&
            ![fm fileExistsAtPath:deferred],
            @"deferring-sweep unchanged delete");
        // Quarantine delete leaves no .lc-delete residue.
        BOOL residue = NO;
        for (NSString *name in
             [fm contentsOfDirectoryAtPath:root error:nil]) {
            residue = residue ||
                [name hasPrefix:@".lc-delete-"];
        }
        failures += LCExpect(!residue,
            @"quarantine delete leaves no residue");
    }
    // Prune planner: bundle-ID group keys are case-insensitive.
    failures += LCExpectPaths(
        @"prune group key bundle case shares keep count",
        @[LCEntry(@"/a/new.ipa", @"Com.Example.App", 10),
          LCEntry(@"/a/old.ipa", @"com.example.app", 10)],
        1, INT64_MAX, nil, nil, @[@"/a/old.ipa"]);

    // --- Alias attribution: unique + inside window only. ---
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:3000000];
        LCUpdaterPendingHandoffSummary *aliasA =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/alias-a.ipa"
               bundleIdentifier:@"app.alias"
                    handoffDate:t0];
        aliasA.targetVersion = @"1.1.5";
        aliasA.targetBuild = @"42";
        aliasA.aliasKey = @"key-a";
        LCUpdaterInstalledAppMarker *aliasMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.alias"
                         installationDate:
                             [t0 dateByAddingTimeInterval:600]
                               bundlePath:nil
                    installationSucceeded:YES];
        aliasMarker.installedVersion = @"1.1.5";
        aliasMarker.installedBuild = @"42";
        failures += LCExpect(
            [LCUpdaterUniquelyProvenHandoffPaths(
                 @[aliasA], @[aliasMarker], 3600)
                containsObject:@"/a/alias-a.ipa"],
            @"unique proven handoff records alias");
        // dontSign / signing-failed finish still proves origin
        // for alias/bind (backup/delete keep succeeded gates).
        aliasMarker.installationSucceeded = NO;
        failures += LCExpect(
            [LCUpdaterUniquelyProvenHandoffPaths(
                 @[aliasA], @[aliasMarker], 3600)
                containsObject:@"/a/alias-a.ipa"],
            @"finished unsigned install still attributes origin");
        aliasMarker.installationSucceeded = YES;
        // doUseLCBundleId: marker observes rewritten bundle,
        // alternate carries the original handoff identity.
        aliasMarker.bundleIdentifier = @"app.alias.lc";
        aliasMarker.alternateBundleIdentifier = @"app.alias";
        failures += LCExpect(
            [LCUpdaterUniquelyProvenHandoffPaths(
                 @[aliasA], @[aliasMarker], 3600)
                containsObject:@"/a/alias-a.ipa"],
            @"alternate original bundle matches handoff");
        aliasMarker.bundleIdentifier = @"app.alias";
        aliasMarker.alternateBundleIdentifier = nil;
        // Same version installed days later (another route after
        // a cancelled handoff): outside the window, no alias.
        LCUpdaterInstalledAppMarker *lateMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.alias"
                         installationDate:
                             [t0 dateByAddingTimeInterval:
                                 3 * 24 * 3600]
                               bundlePath:nil
                    installationSucceeded:YES];
        lateMarker.installedVersion = @"1.1.5";
        lateMarker.installedBuild = @"42";
        failures += LCExpect(
            LCUpdaterUniquelyProvenHandoffPaths(
                @[aliasA], @[lateMarker], 3600).count == 0,
            @"late same-version install records no alias");
        // Overlapping handoff from another source/asset that
        // could have produced the marker blocks both.
        LCUpdaterPendingHandoffSummary *aliasB =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/alias-b.ipa"
               bundleIdentifier:@"app.alias"
                    handoffDate:[t0 dateByAddingTimeInterval:60]];
        aliasB.targetVersion = @"1.1.5";
        aliasB.targetBuild = @"42";
        aliasB.aliasKey = @"key-b";
        failures += LCExpect(
            LCUpdaterUniquelyProvenHandoffPaths(
                @[aliasA, aliasB], @[aliasMarker], 3600).count == 0,
            @"ambiguous proven handoffs record no alias");
        // Same asset handed off twice attributes to the one key.
        aliasB.aliasKey = @"key-a";
        failures += LCExpect(
            LCUpdaterUniquelyProvenHandoffPaths(
                @[aliasA, aliasB], @[aliasMarker], 3600).count == 2,
            @"same-asset duplicate handoffs still attribute");
        // Unidentified handoff inside the window blocks.
        LCUpdaterPendingHandoffSummary *unknown =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/unknown.ipa"
               bundleIdentifier:nil
                    handoffDate:t0];
        failures += LCExpect(
            LCUpdaterUniquelyProvenHandoffPaths(
                @[aliasA, unknown], @[aliasMarker], 3600)
                .count == 0,
            @"unidentified handoff blocks alias recording");
        // Different-target sibling does not block.
        LCUpdaterPendingHandoffSummary *otherTarget =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/other.ipa"
               bundleIdentifier:@"app.alias"
                    handoffDate:t0];
        otherTarget.targetVersion = @"9.9.9";
        otherTarget.aliasKey = @"key-other";
        failures += LCExpect(
            [LCUpdaterUniquelyProvenHandoffPaths(
                 @[aliasA, otherTarget], @[aliasMarker], 3600)
                containsObject:@"/a/alias-a.ipa"],
            @"different-target sibling does not block alias");
        // Same version, unknown build: could have produced
        // the marker, so it blocks (possibility semantics;
        // the strict match would wrongly rule it out).
        otherTarget.targetVersion = @"1.1.5";
        otherTarget.targetBuild = nil;
        failures += LCExpect(
            LCUpdaterUniquelyProvenHandoffPaths(
                @[aliasA, otherTarget], @[aliasMarker], 3600)
                .count == 0,
            @"unknown-build same-version sibling blocks alias");
        // No alias key: never eligible.
        aliasA.aliasKey = nil;
        failures += LCExpect(
            LCUpdaterUniquelyProvenHandoffPaths(
                @[aliasA], @[aliasMarker], 3600).count == 0,
            @"handoff without alias key never records");
        // Auto-binding attribution is decoupled from alias
        // eligibility: source key alone (no alias key, e.g.
        // actual == declared) still uniquely proves origin;
        // a different-repo sibling blocks, same-repo does not.
        aliasA.sourceKey = @"gh:official/repo";
        failures += LCExpect(
            [LCUpdaterUniquelyProvenSourceHandoffPaths(
                 @[aliasA], @[aliasMarker], 3600)
                containsObject:@"/a/alias-a.ipa"],
            @"source-proven handoff auto-binds without alias key");
        aliasB.aliasKey = nil;
        aliasB.sourceKey = @"gh:fork/repo";
        failures += LCExpect(
            LCUpdaterUniquelyProvenSourceHandoffPaths(
                @[aliasA, aliasB], @[aliasMarker], 3600).count == 0,
            @"different-repo sibling blocks auto-bind");
        aliasB.sourceKey = @"gh:official/repo";
        failures += LCExpect(
            LCUpdaterUniquelyProvenSourceHandoffPaths(
                @[aliasA, aliasB], @[aliasMarker], 3600).count == 2,
            @"same-repo duplicate handoffs still auto-bind");
    }

    // Two proof markers, two handoffs: the first marker is
    // ambiguous (both handoffs could have produced it), the
    // second is outside the other handoff's window, so the
    // first handoff still attributes via the second marker.
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:3500000];
        LCUpdaterPendingHandoffSummary *first =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/first.ipa"
               bundleIdentifier:@"app.two"
                    handoffDate:t0];
        first.targetVersion = @"1.1.5";
        first.targetBuild = @"42";
        first.aliasKey = @"key-first";
        LCUpdaterPendingHandoffSummary *second =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/second.ipa"
               bundleIdentifier:@"app.two"
                    handoffDate:[t0 dateByAddingTimeInterval:-3600]];
        second.targetVersion = @"1.1.5";
        second.targetBuild = @"42";
        second.aliasKey = @"key-second";
        LCUpdaterInstalledAppMarker *ambiguousMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.two"
                         installationDate:
                             [t0 dateByAddingTimeInterval:600]
                               bundlePath:nil
                    installationSucceeded:YES];
        ambiguousMarker.installedVersion = @"1.1.5";
        ambiguousMarker.installedBuild = @"42";
        LCUpdaterInstalledAppMarker *clearMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.two"
                         installationDate:
                             [t0 dateByAddingTimeInterval:1800]
                               bundlePath:nil
                    installationSucceeded:YES];
        clearMarker.installedVersion = @"1.1.5";
        clearMarker.installedBuild = @"42";
        // Window 4500: the second handoff (t0-3600) can explain
        // the t0+600 marker (delay 4200) but not the t0+1800
        // marker (delay 5400, outside its window).
        failures += LCExpect(
            LCUpdaterUniquelyProvenHandoffPaths(
                @[first, second], @[ambiguousMarker], 4500)
                .count == 0,
            @"first proof marker ambiguous for both handoffs");
        NSSet<NSString *> *twoMarker =
            LCUpdaterUniquelyProvenHandoffPaths(
                @[first, second],
                @[ambiguousMarker, clearMarker], 4500);
        failures += LCExpect(
            [twoMarker containsObject:@"/a/first.ipa"] &&
                ![twoMarker containsObject:@"/a/second.ipa"],
            @"later unambiguous proof marker still attributes");
    }

    // --- Superseded handed designation. ---
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:4000000];
        LCUpdaterInstalledAppMarker *v3 =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:YES];
        v3.installedVersion = @"3.0";
        v3.installedBuild = @"30";
        failures += LCExpect(
            LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[v3], @[]),
            @"cancelled v2 superseded by successful v3");
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"3.0", @"30", YES,
                @"1.0", @"10", @[v3], @[]),
            @"marker matching target confirms, not supersedes");
        LCUpdaterInstalledAppMarker *failed =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:NO];
        failed.installedVersion = @"3.0";
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[failed], @[]),
            @"failed signing never supersedes");
        LCUpdaterInstalledAppMarker *before =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:-60]
                               bundlePath:nil
                    installationSucceeded:YES];
        before.installedVersion = @"3.0";
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[before], @[]),
            @"marker before handoff does not supersede");
        // Legacy declared-only target: difference alone does not
        // supersede (marker may be that install's internal
        // version); newer proven evidence does.
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", nil, NO,
                @"1.0", @"10", @[v3], @[]),
            @"legacy declared target not superseded by difference");
        LCUpdaterPendingHandoffSummary *newer =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/v3.ipa"
               bundleIdentifier:@"app.super"
                    handoffDate:[t0 dateByAddingTimeInterval:3600]];
        newer.targetVersion = @"3.0";
        newer.targetBuild = @"30";
        failures += LCExpect(
            LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, nil, nil, YES,
                @"1.0", @"10", @[v3], @[newer]),
            @"unknown target superseded by newer proven install");
        failures += LCExpect(
            LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", nil, NO,
                @"1.0", @"10", @[v3], @[newer]),
            @"legacy target superseded by newer proven install");
    }

    // Supersession requires strictly newer than the BACKUP:
    // rollback/reinstall of the backup version, an older
    // install, and unknown versions never supersede.
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:4500000];
        LCUpdaterInstalledAppMarker *rollback =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:YES];
        rollback.installedVersion = @"1.0";
        rollback.installedBuild = @"10";
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[rollback], @[]),
            @"rollback to backup version does not supersede");
        // Same version as the actual target, unknown target
        // build: the marker could be that install itself, so
        // it never supersedes (possibility semantics).
        LCUpdaterInstalledAppMarker *sameVersion =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:YES];
        sameVersion.installedVersion = @"2.0";
        sameVersion.installedBuild = @"20";
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", nil, YES,
                @"1.0", @"10", @[sameVersion], @[]),
            @"unknown-build same-version marker does not supersede");
        LCUpdaterInstalledAppMarker *older =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:YES];
        older.installedVersion = @"0.9";
        older.installedBuild = @"9";
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[older], @[]),
            @"older install does not supersede backup");
        LCUpdaterInstalledAppMarker *unknown =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:YES];
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[unknown], @[]) &&
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                nil, nil, @[rollback], @[]),
            @"unknown marker/backup version fails closed");
        // Evidence older than (or equal to) the backup does not
        // supersede; evidence strictly newer does.
        LCUpdaterPendingHandoffSummary *rollbackEvidence =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/rollback.ipa"
               bundleIdentifier:@"app.super"
                    handoffDate:[t0 dateByAddingTimeInterval:3600]];
        rollbackEvidence.targetVersion = @"1.0";
        rollbackEvidence.targetBuild = @"10";
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[rollback],
                @[rollbackEvidence]),
            @"evidence equal to backup does not supersede");
        LCUpdaterPendingHandoffSummary *olderEvidence =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/older.ipa"
               bundleIdentifier:@"app.super"
                    handoffDate:[t0 dateByAddingTimeInterval:3600]];
        olderEvidence.targetVersion = @"0.9";
        olderEvidence.targetBuild = @"9";
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[older], @[olderEvidence]),
            @"evidence older than backup does not supersede");
        LCUpdaterInstalledAppMarker *newerMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:YES];
        newerMarker.installedVersion = @"3.0";
        newerMarker.installedBuild = @"30";
        LCUpdaterPendingHandoffSummary *newerEvidence =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/v3.ipa"
               bundleIdentifier:@"app.super"
                    handoffDate:[t0 dateByAddingTimeInterval:3600]];
        newerEvidence.targetVersion = @"3.0";
        newerEvidence.targetBuild = @"30";
        failures += LCExpect(
            LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[newerMarker],
                @[newerEvidence]),
            @"evidence strictly newer than backup supersedes");
        // Evidence for the SAME target as the record is that
        // install confirming, not superseding it: a co-proven
        // same-target handoff must not drop the first handoff
        // and strand its keep-0 archive. Unknown evidence
        // build still counts as same target; a proven
        // different build is a different install.
        LCUpdaterInstalledAppMarker *sameMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:YES];
        sameMarker.installedVersion = @"2.0";
        sameMarker.installedBuild = @"20";
        LCUpdaterPendingHandoffSummary *sameEvidence =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/v2-again.ipa"
               bundleIdentifier:@"app.super"
                    handoffDate:[t0 dateByAddingTimeInterval:3600]];
        sameEvidence.targetVersion = @"2.0";
        sameEvidence.targetBuild = @"20";
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[sameMarker],
                @[sameEvidence]),
            @"same-target evidence does not supersede");
        sameEvidence.targetBuild = nil;
        failures += LCExpect(
            !LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[sameMarker],
                @[sameEvidence]),
            @"same-target unknown-build evidence does not supersede");
        LCUpdaterInstalledAppMarker *diffBuildMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:YES];
        diffBuildMarker.installedVersion = @"2.0";
        diffBuildMarker.installedBuild = @"21";
        sameEvidence.targetBuild = @"21";
        failures += LCExpect(
            LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[diffBuildMarker],
                @[sameEvidence]),
            @"different-build evidence supersedes");

        // Same version, newer build than the backup supersedes;
        // same version and build does not.
        LCUpdaterInstalledAppMarker *newBuild =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.super"
                         installationDate:
                             [t0 dateByAddingTimeInterval:7200]
                               bundlePath:nil
                    installationSucceeded:YES];
        newBuild.installedVersion = @"1.0";
        newBuild.installedBuild = @"11";
        failures += LCExpect(
            LCUpdaterHandedInstallSupersededByMarkers(
                @"app.super", t0, @"2.0", @"20", YES,
                @"1.0", @"10", @[newBuild], @[]),
            @"newer build of backup version supersedes");
    }

    // --- Keep-0 residue after protection expiry (30m) ---
    // Success confirmed at t0+45m: the identified keep-0
    // handoff is retained through the 60m grace, counts for
    // ambiguity, is uniquely attributed, and falls through the
    // expired branch to auto-delete; the linked backup record
    // confirms from the same succeeded set (keep 0 deletes it).
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:6000000];
        NSDate *t45 = [t0 dateByAddingTimeInterval:45 * 60];
        LCUpdaterPendingHandoffSummary *update =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/update.ipa"
               bundleIdentifier:@"app.keep0"
                    handoffDate:t0];
        update.targetVersion = @"2.0";
        update.targetBuild = @"20";
        update.backupFile = @"backup.ipa";
        update.backupDesignation = @"TOKEN-K0";
        LCUpdaterInstalledAppMarker *marker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.keep0"
                         installationDate:t45
                               bundlePath:nil
                    installationSucceeded:YES];
        marker.installedVersion = @"2.0";
        marker.installedBuild = @"20";
        failures += LCExpect(
            LCUpdaterShouldRetainExpiredHandoff(
                t0, @"app.keep0", t45, 30 * 60, 30 * 60,
                0, NO, NO, NO, NO, NO, NO, NO) &&
            !LCUpdaterShouldRetainExpiredHandoff(
                t0, @"app.keep0",
                [t0 dateByAddingTimeInterval:61 * 60],
                30 * 60, 30 * 60, 0, NO, NO, NO, NO, NO, NO, NO) &&
            !LCUpdaterShouldRetainExpiredHandoff(
                t0, nil, t45, 30 * 60, 30 * 60,
                0, NO, NO, NO, NO, NO, NO, NO) &&
            !LCUpdaterShouldRetainExpiredHandoff(
                t0, @"app.keep0", t45, 30 * 60, 30 * 60,
                2, NO, NO, NO, NO, NO, NO, NO),
            @"identified keep-0 handoff retained through grace only");
        NSSet<NSString *> *succeeded =
            LCUpdaterAutoDeleteHandoffPaths(@[update], @[marker]);
        failures += LCExpect(
            [succeeded containsObject:@"/a/update.ipa"] &&
            LCUpdaterExpiredHandoffFallsThrough(0, NO, YES) &&
            LCUpdaterHandoffSummaryMatchesBackupRecord(
                update, @"backup.ipa", @"TOKEN-K0",
                @"app.keep0", t0, @"2.0", @"20", YES),
            @"t0+45 keep-0 archive and backup delete-eligible");
        failures += LCExpect(
            LCUpdaterExpiredHandoffFallsThrough(0, YES, NO) &&
            LCUpdaterExpiredHandoffFallsThrough(2, YES, NO) &&
            !LCUpdaterExpiredHandoffFallsThrough(0, NO, NO) &&
            !LCUpdaterExpiredHandoffFallsThrough(2, NO, YES),
            @"completed busy-delete retries past expiry");
        // Final boundary scan: owed when the window ended with
        // no scan at/after the boundary; satisfied by one.
        failures += LCExpect(
            LCUpdaterHandoffFinalMarkerScanPending(
                t0, @"app.keep0",
                [t0 dateByAddingTimeInterval:3601],
                [t0 dateByAddingTimeInterval:3590],
                3600, YES) &&
            !LCUpdaterHandoffFinalMarkerScanPending(
                t0, @"app.keep0",
                [t0 dateByAddingTimeInterval:3601],
                [t0 dateByAddingTimeInterval:3600],
                3600, YES) &&
            !LCUpdaterHandoffFinalMarkerScanPending(
                t0, @"app.keep0",
                [t0 dateByAddingTimeInterval:3599],
                nil, 3600, YES) &&
            LCUpdaterHandoffFinalMarkerScanPending(
                t0, @"app.keep0",
                [t0 dateByAddingTimeInterval:7200],
                nil, 3600, YES) &&
            !LCUpdaterHandoffFinalMarkerScanPending(
                t0, @"app.keep0",
                [t0 dateByAddingTimeInterval:7200],
                nil, 3600, NO) &&
            LCUpdaterShouldRetainExpiredHandoff(
                t0, @"app.keep0",
                [t0 dateByAddingTimeInterval:3601],
                30 * 60, 30 * 60, 2, NO, NO, NO, NO, YES, NO, NO),
            @"alias-eligible retained until final boundary scan");
        // Marker version falls back to build without a short
        // version, matching the IPA-recorded target.
        failures += LCExpect(
            [LCUpdaterInstalledVersionWithBuildFallback(nil, @"42")
                isEqualToString:@"42"] &&
            [LCUpdaterInstalledVersionWithBuildFallback(
                 @"  ", @"42") isEqualToString:@"42"] &&
            [LCUpdaterInstalledVersionWithBuildFallback(
                 @"1.2", @"42") isEqualToString:@"1.2"] &&
            LCUpdaterInstalledVersionWithBuildFallback(
                 nil, nil) == nil &&
            LCUpdaterMarkerMatchesTargetVersion(
                @"42", @"42",
                LCUpdaterInstalledVersionWithBuildFallback(
                    nil, @"42"),
                @"42"),
            @"marker installedVersion falls back to build");
    }

    // --- Succeeded shortcut linkage + persisted bool. ---
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:5000000];
        LCUpdaterPendingHandoffSummary *linked =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/update.ipa"
               bundleIdentifier:@"app.link"
                    handoffDate:t0];
        linked.targetVersion = @"2.0";
        linked.targetBuild = @"20";
        linked.backupFile = @"backup.ipa";
        linked.backupDesignation = @"TOKEN-1";
        failures += LCExpect(
            LCUpdaterHandoffSummaryMatchesBackupRecord(
                linked, @"backup.ipa", @"TOKEN-1", @"app.link",
                t0, @"2.0", @"20", YES),
            @"linked handoff matches its backup record");
        failures += LCExpect(
            !LCUpdaterHandoffSummaryMatchesBackupRecord(
                linked, @"backup.ipa", @"TOKEN-2", @"app.link",
                t0, @"2.0", @"20", YES),
            @"different designation does not match record");
        failures += LCExpect(
            !LCUpdaterHandoffSummaryMatchesBackupRecord(
                linked, @"backup.ipa", @"TOKEN-1", @"app.link",
                t0, @"2.1", @"20", YES),
            @"different record target does not match");
        failures += LCExpect(
            !LCUpdaterHandoffSummaryMatchesBackupRecord(
                linked, @"backup.ipa", @"TOKEN-1", @"app.other",
                t0, @"2.0", @"20", YES),
            @"different bundle does not match record");
        failures += LCExpect(
            !LCUpdaterHandoffSummaryMatchesBackupRecord(
                linked, @"backup.ipa", @"TOKEN-1", @"app.link",
                [t0 dateByAddingTimeInterval:3600],
                @"2.0", @"20", YES),
            @"handoff before record does not match");
        // Synthetic legacy record: shared timestamp linkage.
        LCUpdaterPendingHandoffSummary *legacyHandoff =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/update.ipa"
               bundleIdentifier:@"app.link"
                    handoffDate:t0];
        legacyHandoff.targetVersion = @"2.0";
        failures += LCExpect(
            LCUpdaterHandoffSummaryMatchesBackupRecord(
                legacyHandoff, @"backup.ipa", nil, @"app.link",
                t0, @"2.0", nil, YES) &&
            !LCUpdaterHandoffSummaryMatchesBackupRecord(
                legacyHandoff, @"backup.ipa", nil, @"app.link",
                [t0 dateByAddingTimeInterval:3600],
                @"2.0", nil, YES),
            @"legacy record matches only same-moment handoff");
        failures += LCExpect(
            LCUpdaterPersistedBoolIsTrue(@YES) &&
            !LCUpdaterPersistedBoolIsTrue(@NO) &&
            !LCUpdaterPersistedBoolIsTrue(@1) &&
            !LCUpdaterPersistedBoolIsTrue(@2) &&
            !LCUpdaterPersistedBoolIsTrue(@"yes") &&
            !LCUpdaterPersistedBoolIsTrue(nil),
            @"persisted bool accepts only genuine true");
    }

    // --- Marker-after blocker + ambiguous keep-0 retry +
    // commit-destination protection. ---
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:7000000];
        NSDate *markerDate = [t0 dateByAddingTimeInterval:600];
        LCUpdaterPendingHandoffSummary *update =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/update.ipa"
               bundleIdentifier:@"app.deadlock"
                    handoffDate:t0];
        update.targetVersion = @"2.0";
        update.targetBuild = @"20";
        LCUpdaterInstalledAppMarker *marker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.deadlock"
                         installationDate:markerDate
                               bundlePath:nil
                    installationSucceeded:YES];
        marker.installedVersion = @"2.0";
        marker.installedBuild = @"20";
        // Blocker handed off after the proving marker (e.g. a
        // later backup-linked reinstall retained past decay)
        // cannot have produced it: no deadlock.
        LCUpdaterPendingHandoffSummary *lateBlocker =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/reinstall.ipa"
               bundleIdentifier:@"APP.DEADLOCK"
                    handoffDate:[markerDate
                        dateByAddingTimeInterval:60]];
        lateBlocker.targetVersion = @"2.0";
        lateBlocker.targetBuild = @"20";
        LCUpdaterPendingHandoffSummary *lateUnidentified =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/unknown.ipa"
               bundleIdentifier:nil
                    handoffDate:[markerDate
                        dateByAddingTimeInterval:60]];
        failures += LCExpect(
            [LCUpdaterAutoDeleteHandoffPaths(
                 @[update, lateBlocker], @[marker])
                containsObject:@"/a/update.ipa"] &&
            [LCUpdaterAutoDeleteHandoffPaths(
                 @[update, lateUnidentified], @[marker])
                containsObject:@"/a/update.ipa"],
            @"blocker handed after marker does not block auto-delete");
        // Blocker at or before the marker still blocks.
        LCUpdaterPendingHandoffSummary *earlyBlocker =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/other.ipa"
               bundleIdentifier:@"app.deadlock"
                    handoffDate:markerDate];
        earlyBlocker.targetVersion = @"2.0";
        LCUpdaterPendingHandoffSummary *earlyUnidentified =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/unknown2.ipa"
               bundleIdentifier:nil
                    handoffDate:t0];
        failures += LCExpect(
            ![LCUpdaterAutoDeleteHandoffPaths(
                  @[update, earlyBlocker], @[marker])
                 containsObject:@"/a/update.ipa"] &&
            ![LCUpdaterAutoDeleteHandoffPaths(
                  @[update, earlyUnidentified], @[marker])
                 containsObject:@"/a/update.ipa"],
            @"blocker at/before marker still blocks auto-delete");
        // Same unknown-build blocker: the update is finished
        // but ambiguous, never unambiguous.
        failures += LCExpect(
            [LCUpdaterAmbiguousFinishedHandoffPaths(
                 @[update, earlyBlocker], @[marker])
                containsObject:@"/a/update.ipa"],
            @"unknown-build blocker keeps finish ambiguous");
        // Co-proven retained pair: both finished+proven by the
        // same marker, neither blocks the other past grace.
        LCUpdaterPendingHandoffSummary *coProven =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/copy.ipa"
               bundleIdentifier:@"app.deadlock"
                    handoffDate:t0];
        coProven.targetVersion = @"2.0";
        coProven.targetBuild = @"20";
        coProven.ambiguousFinished = YES;
        update.ambiguousFinished = YES;
        NSSet<NSString *> *coProvenPaths =
            LCUpdaterAutoDeleteHandoffPaths(
                @[update, coProven], @[marker]);
        failures += LCExpect(
            [coProvenPaths containsObject:@"/a/update.ipa"] &&
            [coProvenPaths containsObject:@"/a/copy.ipa"],
            @"co-proven ambiguous pair both auto-delete");
        // A blocker whose recorded actual target does not
        // match the proving marker cannot have produced it
        // and does not block, retained or not: a cancelled
        // different-version handoff kept alive by its backup
        // must not deadlock keep-0 cleanup of the version
        // that did install. A different build likewise.
        coProven.targetVersion = @"3.0";
        coProven.ambiguousFinished = NO;
        failures += LCExpect(
            [LCUpdaterAutoDeleteHandoffPaths(
                 @[update, coProven], @[marker])
                containsObject:@"/a/update.ipa"],
            @"different-target blocker does not block auto-delete");
        coProven.targetVersion = @"2.0";
        coProven.targetBuild = @"21";
        failures += LCExpect(
            [LCUpdaterAutoDeleteHandoffPaths(
                 @[update, coProven], @[marker])
                containsObject:@"/a/update.ipa"],
            @"different-build blocker does not block auto-delete");
        // An unidentified blocker with a known different
        // target likewise cannot have produced the marker;
        // an unknown target still blocks (fail closed).
        earlyUnidentified.targetVersion = @"3.0";
        failures += LCExpect(
            [LCUpdaterAutoDeleteHandoffPaths(
                 @[update, earlyUnidentified], @[marker])
                containsObject:@"/a/update.ipa"],
            @"unidentified different-target blocker does not block");
        earlyUnidentified.targetVersion = nil;
        coProven.targetBuild = @"20";
        coProven.ambiguousFinished = YES;
        earlyUnidentified.ambiguousFinished = YES;
        failures += LCExpect(
            ![LCUpdaterAutoDeleteHandoffPaths(
                  @[update, earlyUnidentified], @[marker])
                 containsObject:@"/a/update.ipa"],
            @"retained unidentified blocker still blocks");
        update.ambiguousFinished = NO;
        earlyUnidentified.ambiguousFinished = NO;
        // Earliest proven marker date is the ambiguity instant.
        LCUpdaterInstalledAppMarker *laterMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.deadlock"
                         installationDate:
                             [markerDate
                                 dateByAddingTimeInterval:3600]
                               bundlePath:nil
                    installationSucceeded:YES];
        laterMarker.installedVersion = @"2.0";
        laterMarker.installedBuild = @"20";
        failures += LCExpect(
            [LCUpdaterEarliestProvenMarkerDate(
                 @"app.deadlock", @"2.0", @"20", t0,
                 @[laterMarker, marker])
                isEqualToDate:markerDate] &&
            LCUpdaterEarliestProvenMarkerDate(
                @"app.deadlock", @"3.0", @"30", t0,
                @[marker]) == nil &&
            LCUpdaterEarliestProvenMarkerDate(
                @"app.deadlock", @"2.0", @"20",
                [markerDate dateByAddingTimeInterval:1],
                @[marker]) == nil,
            @"earliest proven marker date");
        // Backup ambiguity predicate: marker-after blocker and
        // the linked flow never block; pre-marker same/unknown
        // target does; different target does not; unidentified
        // blocks unless itself backup-linked; a nil proof date
        // stays conservative.
        failures += LCExpect(
            !LCUpdaterHandoffCreatesBackupAmbiguity(
                 lateBlocker, @"app.deadlock", @"2.0", @"20",
                 YES, markerDate, NO, NO) &&
            LCUpdaterHandoffCreatesBackupAmbiguity(
                 earlyBlocker, @"app.deadlock", @"2.0", @"20",
                 YES, markerDate, NO, NO) &&
            !LCUpdaterHandoffCreatesBackupAmbiguity(
                 earlyBlocker, @"app.deadlock", @"2.0", @"20",
                 YES, markerDate, YES, NO) &&
            LCUpdaterHandoffCreatesBackupAmbiguity(
                 lateBlocker, @"app.deadlock", @"2.0", @"20",
                 YES, nil, NO, NO),
            @"backup ambiguity is marker-relative");
        LCUpdaterPendingHandoffSummary *differentTarget =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/v3.ipa"
               bundleIdentifier:@"app.deadlock"
                    handoffDate:t0];
        differentTarget.targetVersion = @"3.0";
        LCUpdaterPendingHandoffSummary *unknownTarget =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/vx.ipa"
               bundleIdentifier:@"app.deadlock"
                    handoffDate:t0];
        failures += LCExpect(
            !LCUpdaterHandoffCreatesBackupAmbiguity(
                 differentTarget, @"app.deadlock", @"2.0",
                 @"20", YES, markerDate, NO, NO) &&
            LCUpdaterHandoffCreatesBackupAmbiguity(
                 unknownTarget, @"app.deadlock", @"2.0", @"20",
                 YES, markerDate, NO, NO) &&
            LCUpdaterHandoffCreatesBackupAmbiguity(
                 differentTarget, @"app.deadlock", @"2.0",
                 @"20", NO, markerDate, NO, NO) &&
            LCUpdaterHandoffCreatesBackupAmbiguity(
                 earlyUnidentified, @"app.deadlock", @"2.0",
                 @"20", YES, markerDate, NO, NO) &&
            !LCUpdaterHandoffCreatesBackupAmbiguity(
                 earlyUnidentified, @"app.deadlock", @"2.0",
                 @"20", YES, markerDate, NO, YES) &&
            !LCUpdaterHandoffCreatesBackupAmbiguity(
                 lateUnidentified, @"app.deadlock", @"2.0",
                 @"20", YES, markerDate, NO, NO),
            @"backup ambiguity target/unidentified rules");
        // Ambiguous finished keep-0 retention: inside the
        // attribution window only (bounded even while a
        // blocker still counts), signing-failed included;
        // never for keep > 0 or unambiguous.
        NSDate *t45 = [t0 dateByAddingTimeInterval:45 * 60];
        NSDate *t90 = [t0 dateByAddingTimeInterval:90 * 60];
        failures += LCExpect(
            LCUpdaterShouldRetainAmbiguousFinishedHandoff(
                0, YES, YES, NO, t0, @"app.deadlock", t45,
                30 * 60, 30 * 60, NO) &&
            !LCUpdaterShouldRetainAmbiguousFinishedHandoff(
                0, YES, YES, NO, t0, @"app.deadlock", t90,
                30 * 60, 30 * 60, YES) &&
            !LCUpdaterShouldRetainAmbiguousFinishedHandoff(
                0, YES, YES, NO, t0, @"app.deadlock", t90,
                30 * 60, 30 * 60, NO) &&
            !LCUpdaterShouldRetainAmbiguousFinishedHandoff(
                2, YES, YES, NO, t0, @"app.deadlock", t45,
                30 * 60, 30 * 60, YES) &&
            !LCUpdaterShouldRetainAmbiguousFinishedHandoff(
                0, YES, NO, NO, t0, @"app.deadlock", t45,
                30 * 60, 30 * 60, YES) &&
            !LCUpdaterShouldRetainAmbiguousFinishedHandoff(
                0, YES, YES, YES, t0, @"app.deadlock", t45,
                30 * 60, 30 * 60, YES) &&
            !LCUpdaterShouldRetainAmbiguousFinishedHandoff(
                0, NO, YES, NO, t0, @"app.deadlock", t45,
                30 * 60, 30 * 60, YES) &&
            !LCUpdaterShouldRetainAmbiguousFinishedHandoff(
                0, YES, YES, NO, t0, nil, t45,
                30 * 60, 30 * 60, YES),
            @"ambiguous finished keep-0 retained for retry");
        // Proven-but-ambiguous expired record retained despite
        // provenInstalled; proven without pending retry drops.
        failures += LCExpect(
            LCUpdaterShouldRetainExpiredHandoff(
                t0, @"app.deadlock", t90, 30 * 60, 30 * 60,
                0, NO, NO, NO, YES, NO, YES, NO) &&
            !LCUpdaterShouldRetainExpiredHandoff(
                t0, @"app.deadlock", t90, 30 * 60, 30 * 60,
                0, NO, NO, NO, YES, NO, NO, NO),
            @"proven ambiguous expired handoff retained");
        // Commit-destination protection: completed / grace /
        // backup-linked / final-scan / ambiguous-finished all
        // protect past protection expiry; a decayed plain
        // record does not; unidentified grace does not extend.
        failures += LCExpect(
            LCUpdaterHandoffProtectsCommitDestination(
                t0, @"app.deadlock", t45, 30 * 60, 30 * 60,
                NO, NO, NO, NO) &&
            !LCUpdaterHandoffProtectsCommitDestination(
                t0, @"app.deadlock", t90, 30 * 60, 30 * 60,
                NO, NO, NO, NO) &&
            LCUpdaterHandoffProtectsCommitDestination(
                t0, @"app.deadlock", t90, 30 * 60, 30 * 60,
                YES, NO, NO, NO) &&
            LCUpdaterHandoffProtectsCommitDestination(
                t0, @"app.deadlock", t90, 30 * 60, 30 * 60,
                NO, YES, NO, NO) &&
            LCUpdaterHandoffProtectsCommitDestination(
                t0, @"app.deadlock", t90, 30 * 60, 30 * 60,
                NO, NO, YES, NO) &&
            LCUpdaterHandoffProtectsCommitDestination(
                t0, @"app.deadlock", t90, 30 * 60, 30 * 60,
                NO, NO, NO, YES) &&
            !LCUpdaterHandoffProtectsCommitDestination(
                t0, nil, t45, 30 * 60, 30 * 60,
                NO, NO, NO, NO),
            @"commit destination protection past expiry");
    }

    // External replace/delete: index state must not be
    // inherited by a different file at the same path, or by a
    // later same-name file after external deletion.
    failures += LCExpect(
        LCUpdaterArchiveIndexFingerprintActionFor(NO, YES, YES, YES) ==
            LCUpdaterArchiveIndexFingerprintDropEntry &&
        LCUpdaterArchiveIndexFingerprintActionFor(YES, YES, NO, YES) ==
            LCUpdaterArchiveIndexFingerprintDropEntry &&
        LCUpdaterArchiveIndexFingerprintActionFor(YES, YES, YES, NO) ==
            LCUpdaterArchiveIndexFingerprintDropEntry &&
        LCUpdaterArchiveIndexFingerprintActionFor(YES, NO, NO, NO) ==
            LCUpdaterArchiveIndexFingerprintDropEntry &&
        LCUpdaterArchiveIndexFingerprintActionFor(YES, NO, NO, YES) ==
            LCUpdaterArchiveIndexFingerprintAdopt &&
        LCUpdaterArchiveIndexFingerprintActionFor(YES, YES, YES, YES) ==
            LCUpdaterArchiveIndexFingerprintKeep,
        @"archive index fingerprint actions");
    // Keep-0 auto-delete: non-busy failures retry (bounded),
    // NotFound does not; backoff grows and caps.
    failures += LCExpect(
        LCUpdaterAutoDeleteShouldRetry(
            LCUpdaterArchiveDeleteFailureBusy, 0) &&
        LCUpdaterAutoDeleteShouldRetry(
            LCUpdaterArchiveDeleteFailurePermissionDenied, 0) &&
        LCUpdaterAutoDeleteShouldRetry(
            LCUpdaterArchiveDeleteFailureOther, 19) &&
        !LCUpdaterAutoDeleteShouldRetry(
            LCUpdaterArchiveDeleteFailureOther, 20) &&
        !LCUpdaterAutoDeleteShouldRetry(
            LCUpdaterArchiveDeleteFailureNotFound, 0) &&
        !LCUpdaterAutoDeleteShouldRetry(
            LCUpdaterArchiveDeleteFailureNone, 0) &&
        LCUpdaterAutoDeleteRetryBackoff(0) == 1.5 &&
        LCUpdaterAutoDeleteRetryBackoff(1) == 3.0 &&
        LCUpdaterAutoDeleteRetryBackoff(100) == 60.0,
        @"auto-delete retry policy");

    // Keep-0 residue prune (no handoff state): actual identity
    // matches the proven installed copy; declared identity is
    // only a fallback for an unreadable package, so a synthetic
    // declared bundle never matches; signing failure and known
    // build mismatch never delete.
    failures += LCExpect(
        LCUpdaterKeepZeroArchiveMatchesInstalled(
            @"com.synthetic.app1", @"1.2.7", nil,
            @"com.example.app", @"1.1.5", @"15",
            @"com.example.app", @"1.1.5", @"15", YES) &&
        LCUpdaterKeepZeroArchiveMatchesInstalled(
            @"com.example.app", @"1.1.5", nil,
            nil, nil, nil,
            @"COM.EXAMPLE.APP", @"1.1.5", @"15", YES) &&
        !LCUpdaterKeepZeroArchiveMatchesInstalled(
            @"com.synthetic.app1", @"1.1.5", nil,
            nil, nil, nil,
            @"com.example.app", @"1.1.5", @"15", YES) &&
        !LCUpdaterKeepZeroArchiveMatchesInstalled(
            @"com.example.app", @"1.1.5", nil,
            @"com.example.app", @"1.1.5", @"15",
            @"com.example.app", @"1.1.5", @"15", NO) &&
        !LCUpdaterKeepZeroArchiveMatchesInstalled(
            @"com.example.app", @"1.1.5", nil,
            @"com.example.app", @"1.1.5", @"16",
            @"com.example.app", @"1.1.5", @"15", YES) &&
        !LCUpdaterKeepZeroArchiveMatchesInstalled(
            @"com.example.app", @"1.1.4", nil,
            @"com.example.app", @"1.1.4", nil,
            @"com.example.app", @"1.1.5", @"15", YES) &&
        // Known actual build, unreadable actual version:
        // declared fallback must not prune the rollback.
        !LCUpdaterKeepZeroArchiveMatchesInstalled(
            @"com.example.app", @"1.1.5", @"15",
            @"com.example.app", nil, @"999",
            @"com.example.app", @"1.1.5", @"15", YES) &&
        // Known actual bundle only: still authoritative.
        !LCUpdaterKeepZeroArchiveMatchesInstalled(
            @"com.example.app", @"1.1.5", @"15",
            @"com.example.app", nil, nil,
            @"com.example.app", @"1.1.5", @"15", YES) &&
        // Fully unreadable actual identity: declared
        // fallback still matches.
        LCUpdaterKeepZeroArchiveMatchesInstalled(
            @"com.example.app", @"1.1.5", @"15",
            nil, nil, nil,
            @"com.example.app", @"1.1.5", @"15", YES),
        @"keep-0 installed archive match");

    // Keep 0 retains none, unconditionally: any non-exempt
    // archive prunes regardless of age or matching; only
    // backup / in-progress handoff / exceptPath / pending
    // confirm (not yet installed) survive.
    {
        // Params: backup, handoff, except, pending, matches,
        // confirm, installedAfterPending, inFlight, aliasPending.
        failures += LCExpect(
            LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, NO, NO, NO, NO, NO, NO, NO) &&
            LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, NO, NO, YES, NO, NO, NO, NO) &&
            !LCUpdaterKeepZeroShouldPruneArchive(
                YES, NO, NO, NO, YES, NO, NO, NO, NO) &&
            !LCUpdaterKeepZeroShouldPruneArchive(
                NO, YES, NO, NO, YES, NO, NO, NO, NO) &&
            !LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, YES, NO, YES, NO, NO, NO, NO) &&
            // Pending wins over matches-installed unless the
            // marker postdates the pending outcome.
            !LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, NO, YES, YES, NO, NO, NO, NO) &&
            LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, NO, YES, YES, NO, YES, NO, NO) &&
            !LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, NO, YES, NO, NO, YES, NO, NO) &&
            // Confirm card on screen: never prune its IPA,
            // installed-matching or not.
            !LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, NO, NO, NO, YES, NO, NO, NO) &&
            !LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, NO, YES, YES, YES, YES, NO, NO) &&
            // In-flight exemption (just committed) and
            // alias-pending handoff archive survive prune.
            !LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, NO, NO, YES, NO, NO, YES, NO) &&
            !LCUpdaterKeepZeroShouldPruneArchive(
                NO, NO, NO, NO, YES, NO, NO, NO, YES),
            @"keep-0 prune-all unconditional exemptions");
        // Handed archive protection: through protection+grace,
        // ended by finished marker/completion, decays after.
        {
            NSDate *handed = [NSDate dateWithTimeIntervalSince1970:100000];
            failures += LCExpect(
                LCUpdaterHandoffArchivePruneProtected(
                    handed, NO, NO, NO,
                    [handed dateByAddingTimeInterval:31 * 60],
                    30 * 60, 30 * 60, NO) &&
                !LCUpdaterHandoffArchivePruneProtected(
                    handed, NO, NO, NO,
                    [handed dateByAddingTimeInterval:61 * 60],
                    30 * 60, 30 * 60, NO) &&
                !LCUpdaterHandoffArchivePruneProtected(
                    handed, NO, NO, YES,
                    [handed dateByAddingTimeInterval:10 * 60],
                    30 * 60, 30 * 60, NO) &&
                !LCUpdaterHandoffArchivePruneProtected(
                    handed, YES, NO, NO,
                    [handed dateByAddingTimeInterval:10 * 60],
                    30 * 60, 30 * 60, NO) &&
                !LCUpdaterHandoffArchivePruneProtected(
                    nil, NO, NO, NO, handed, 30 * 60, 30 * 60, NO) &&
                // Reinstall in progress re-protects even a
                // completed handoff inside the window.
                LCUpdaterHandoffArchivePruneProtected(
                    handed, YES, NO, NO,
                    [handed dateByAddingTimeInterval:10 * 60],
                    30 * 60, 30 * 60, YES),
                @"handed archive prune protection window");
        }
        // Future handoffDate (clock skew / restored backup)
        // clamps to now: age 0, so it still counts/protects
        // inside a real window, but a zero window no longer
        // passes on a negative age, and the final-scan
        // boundary runs from now instead of the future start.
        {
            NSDate *futureNow =
                [NSDate dateWithTimeIntervalSince1970:200000];
            NSDate *futureHandoff =
                [futureNow dateByAddingTimeInterval:3600];
            failures += LCExpect(
                LCUpdaterHandoffCountsForAmbiguity(
                    futureHandoff, @"app.keep0", futureNow,
                    30 * 60, 30 * 60) &&
                LCUpdaterHandoffArchivePruneProtected(
                    futureHandoff, NO, NO, NO, futureNow,
                    30 * 60, 30 * 60, NO) &&
                !LCUpdaterHandoffArchivePruneProtected(
                    futureHandoff, NO, NO, NO, futureNow,
                    0, 0, NO) &&
                LCUpdaterAliasRecordPending(
                    NO, @"gh:owner/repo", @"asset", @"2.0", nil,
                    @"1.9", nil, futureHandoff, futureNow, 3600) &&
                !LCUpdaterAliasRecordPending(
                    NO, @"gh:owner/repo", @"asset", @"2.0", nil,
                    @"1.9", nil, futureHandoff, futureNow, 0) &&
                !LCUpdaterHandoffFinalMarkerScanPending(
                    futureHandoff, @"app.keep0", futureNow,
                    nil, 3600, YES) &&
                LCUpdaterHandoffFinalMarkerScanPending(
                    futureHandoff, @"app.keep0", futureNow,
                    nil, 0, YES),
                @"near-future handoff timestamp clamps to now");
        }
        failures += LCExpect(
            LCUpdaterKeepZeroFinishedHandoffShouldDelete(0, YES) &&
            !LCUpdaterKeepZeroFinishedHandoffShouldDelete(0, NO) &&
            !LCUpdaterKeepZeroFinishedHandoffShouldDelete(1, YES),
            @"keep-0 finished handoff deletes unproven/ambiguous");
    }

    // Unified exemption map: reasons merge per path,
    // malformed entries drop, next expiry is the earliest
    // future one, expired detection is exact.
    {
        // Malformed non-NSNumber key injected through an
        // untyped mutable dictionary, as persisted data
        // would arrive; a typed literal cannot express it.
        NSMutableDictionary *pathsByReason = [@{
            @(LCUpdaterArchiveExemptionBackup):
                [NSSet setWithObjects:@"/a.ipa", @"/b.ipa", nil],
            @(LCUpdaterArchiveExemptionConfirm):
                [NSSet setWithObject:@"/a.ipa"],
            @(LCUpdaterArchiveExemptionPendingOutcome):
                [NSSet setWithObjects:@"/c.ipa", @"", nil],
            @(LCUpdaterArchiveExemptionNone):
                [NSSet setWithObject:@"/d.ipa"],
        } mutableCopy];
        pathsByReason[@"junk"] = [NSSet setWithObject:@"/e.ipa"];
        NSDictionary<NSString *, NSNumber *> *exempt =
            LCUpdaterArchiveExemptionsByPath(pathsByReason);
        NSDate *now = [NSDate dateWithTimeIntervalSince1970:100000];
        failures += LCExpect(
            exempt[@"/a.ipa"].unsignedIntegerValue ==
                (LCUpdaterArchiveExemptionBackup |
                 LCUpdaterArchiveExemptionConfirm) &&
            exempt[@"/b.ipa"].unsignedIntegerValue ==
                LCUpdaterArchiveExemptionBackup &&
            exempt[@"/c.ipa"].unsignedIntegerValue ==
                LCUpdaterArchiveExemptionPendingOutcome &&
            exempt[@"/d.ipa"] == nil && exempt[@"/e.ipa"] == nil &&
            LCUpdaterArchiveExemptionsByPath(nil).count == 0,
            @"exemption reasons merge by path");
        NSDate *past = [now dateByAddingTimeInterval:-10];
        NSDate *soon = [now dateByAddingTimeInterval:60];
        NSDate *later = [now dateByAddingTimeInterval:3600];
        failures += LCExpect(
            [LCUpdaterNextExemptionExpiry(
                 @[later, past, soon], now) isEqual:soon] &&
            LCUpdaterNextExemptionExpiry(@[past], now) == nil &&
            LCUpdaterNextExemptionExpiry(nil, now) == nil &&
            LCUpdaterHasExpiredExemption(@[soon, past], now) &&
            !LCUpdaterHasExpiredExemption(@[soon, later], now) &&
            !LCUpdaterHasExpiredExemption(nil, now),
            @"next/expired exemption expiry");
    }
    // Alias-pending narrow predicate: declared != actual (or
    // build differs) inside the window only; declared ==
    // actual, recorded, missing identity and past-window
    // never pend; finished/completed ends the file exemption
    // but not the record's retention predicate.
    {
        NSDate *handed = [NSDate dateWithTimeIntervalSince1970:100000];
        NSDate *now = [handed dateByAddingTimeInterval:600];
        failures += LCExpect(
            LCUpdaterAliasRecordPending(
                NO, @"gh:a/b", @"asset", @"1.2.7", nil,
                @"1.1.5", @"15", handed, now, 3600) &&
            LCUpdaterAliasRecordPending(
                NO, @"gh:a/b", @"asset", @"1.1.5", @"16",
                @"1.1.5", @"15", handed, now, 3600) &&
            !LCUpdaterAliasRecordPending(
                NO, @"gh:a/b", @"asset", @"1.1.5", @"15",
                @"1.1.5", @"15", handed, now, 3600) &&
            !LCUpdaterAliasRecordPending(
                NO, @"gh:a/b", @"asset", @"V1.1.5", nil,
                @"v1.1.5", nil, handed, now, 3600) &&
            !LCUpdaterAliasRecordPending(
                YES, @"gh:a/b", @"asset", @"1.2.7", nil,
                @"1.1.5", @"15", handed, now, 3600) &&
            !LCUpdaterAliasRecordPending(
                NO, nil, @"asset", @"1.2.7", nil,
                @"1.1.5", @"15", handed, now, 3600) &&
            !LCUpdaterAliasRecordPending(
                NO, @"gh:a/b", nil, @"1.2.7", nil,
                @"1.1.5", @"15", handed, now, 3600) &&
            !LCUpdaterAliasRecordPending(
                NO, @"gh:a/b", @"asset", @"1.2.7", nil,
                @"1.1.5", @"15", handed,
                [handed dateByAddingTimeInterval:3600], 3600) &&
            LCUpdaterAliasPendingExempt(
                NO, @"gh:a/b", @"asset", @"1.2.7", nil,
                @"1.1.5", @"15", handed, now, 3600, NO, NO) &&
            !LCUpdaterAliasPendingExempt(
                NO, @"gh:a/b", @"asset", @"1.2.7", nil,
                @"1.1.5", @"15", handed, now, 3600, NO, YES) &&
            !LCUpdaterAliasPendingExempt(
                NO, @"gh:a/b", @"asset", @"1.2.7", nil,
                @"1.1.5", @"15", handed, now, 3600, YES, NO),
            @"alias-pending narrow predicate");
    }
    // Reconcile interval: sooner of marker cadence and next
    // expiry, clamped 1...3600; non-finite means not owed.
    failures += LCExpect(
        LCUpdaterNextReconcileInterval(15, 900) == 15 &&
        LCUpdaterNextReconcileInterval(60, 30) == 30 &&
        LCUpdaterNextReconcileInterval(1, 0) == 1 &&
        LCUpdaterNextReconcileInterval(1, -50) == 1 &&
        LCUpdaterNextReconcileInterval(INFINITY, 86400) == 3600 &&
        LCUpdaterNextReconcileInterval(0, INFINITY) == 3600 &&
        LCUpdaterNextReconcileInterval(900, INFINITY) == 900 &&
        LCUpdaterNextReconcileInterval(0.2, 0.5) == 1,
        @"next reconcile interval clamp");
    // Reconcile prune decision: gated on change, all keep
    // counts, something deletable required.
    failures += LCExpect(
        // Timer tick, nothing changed: no prune even over cap.
        !LCUpdaterReconcileShouldPrune(
            NO, NO, NO, NO, 2, 5, YES) &&
        !LCUpdaterReconcileShouldPrune(
            NO, NO, NO, NO, 0, 5, NO) &&
        // Forced / retry-due / expired / changed prune.
        LCUpdaterReconcileShouldPrune(
            YES, NO, NO, NO, 2, 5, YES) &&
        LCUpdaterReconcileShouldPrune(
            NO, YES, NO, NO, 2, 5, YES) &&
        LCUpdaterReconcileShouldPrune(
            NO, NO, YES, NO, 0, 1, NO) &&
        LCUpdaterReconcileShouldPrune(
            NO, NO, NO, YES, 0, 1, NO) &&
        // Nothing deletable: no prune.
        !LCUpdaterReconcileShouldPrune(
            YES, YES, YES, YES, 0, 0, NO) &&
        !LCUpdaterReconcileShouldPrune(
            YES, NO, NO, NO, 2, 2, NO),
        @"reconcile prune decision gate");
    // Downloads reload decision: progress ignored, structural
    // reloads or marks dirty while blocked.
    failures += LCExpect(
        LCUpdaterDownloadsReloadDecisionFor(YES, NO) ==
            LCUpdaterDownloadsReloadIgnoreProgress &&
        LCUpdaterDownloadsReloadDecisionFor(YES, YES) ==
            LCUpdaterDownloadsReloadIgnoreProgress &&
        LCUpdaterDownloadsReloadDecisionFor(NO, NO) ==
            LCUpdaterDownloadsReloadNow &&
        LCUpdaterDownloadsReloadDecisionFor(NO, YES) ==
            LCUpdaterDownloadsReloadMarkDirty,
        @"downloads reload decision");

    // Beta.4 keep-0 blocking policies.
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:200000];
        NSDate *t10 = [t0 dateByAddingTimeInterval:600];
        LCUpdaterPendingHandoffSummary *h1 =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/one.ipa"
               bundleIdentifier:@"app.x" handoffDate:t0];
        h1.targetVersion = @"2.0";
        LCUpdaterPendingHandoffSummary *h2 =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/two.ipa"
               bundleIdentifier:@"app.x" handoffDate:t0];
        h2.targetVersion = @"2.0";
        LCUpdaterPendingHandoffSummary *h3 =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/three.ipa"
               bundleIdentifier:@"app.x" handoffDate:t0];
        h3.targetVersion = @"3.0";
        LCUpdaterInstalledAppMarker *m =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.x"
                         installationDate:t10 bundlePath:nil
                    installationSucceeded:NO];
        m.installedVersion = @"2.0";
        NSSet *amb = LCUpdaterAmbiguousFinishedHandoffPaths(
            @[h1, h2, h3], @[m]);
        failures += LCExpect(
            [amb containsObject:@"/a/one.ipa"] &&
            [amb containsObject:@"/a/two.ipa"] &&
            ![amb containsObject:@"/a/three.ipa"] &&
            LCUpdaterAmbiguousFinishedHandoffPaths(
                @[h1, h3], @[m]).count == 0,
            @"ambiguous finished: concurrent same target only");
        // Absent adopts; present-but-malformed drops (it is
        // not absent, so it must not adopt the fingerprint).
        failures += LCExpect(
            LCUpdaterRecordedSizeMatches(nil, 100) &&
            !LCUpdaterRecordedSizeMatches(@"x", 100) &&
            !LCUpdaterRecordedSizeMatches(@YES, 100) &&
            !LCUpdaterRecordedSizeMatches(@0, 100) &&
            !LCUpdaterRecordedSizeMatches(@100.5, 100) &&
            !LCUpdaterRecordedSizeMatches([NSNull null], 100) &&
            LCUpdaterRecordedSizeMatches(@100, 100) &&
            !LCUpdaterRecordedSizeMatches(@99, 100),
            @"recorded size: absent adopts, malformed/mismatch drops");
        failures += LCExpect(
            !LCUpdaterCompletedDeleteBlockedByExemptions(
                LCUpdaterArchiveExemptionPendingOutcome, YES) &&
            LCUpdaterCompletedDeleteBlockedByExemptions(
                LCUpdaterArchiveExemptionPendingOutcome, NO) &&
            LCUpdaterCompletedDeleteBlockedByExemptions(
                LCUpdaterArchiveExemptionPendingOutcome |
                    LCUpdaterArchiveExemptionBackup, YES) &&
            !LCUpdaterCompletedDeleteBlockedByExemptions(0, NO),
            @"completed delete pending-stale parity");
        NSDate *expiry = [t0 dateByAddingTimeInterval:60];
        failures += LCExpect(
            [LCUpdaterExemptionRenewedExpiry(
                expiry, t10, 120, YES)
                isEqualToDate:[t10 dateByAddingTimeInterval:120]] &&
            [LCUpdaterExemptionRenewedExpiry(
                expiry, t0, 120, YES)
                isEqualToDate:[t0 dateByAddingTimeInterval:120]] &&
            [LCUpdaterExemptionRenewedExpiry(
                [t0 dateByAddingTimeInterval:3600], t0, 120, YES)
                isEqualToDate:[t0 dateByAddingTimeInterval:3600]] &&
            [LCUpdaterExemptionRenewedExpiry(
                expiry, t10, 120, NO) isEqualToDate:expiry],
            @"exemption renewal grace");
        failures += LCExpect(
            LCUpdaterMarkerScanIntervalForAge(-1) == 1 &&
            LCUpdaterMarkerScanIntervalForAge(10) == 1 &&
            LCUpdaterMarkerScanIntervalForAge(60) == 5 &&
            LCUpdaterMarkerScanIntervalForAge(600) == 15 &&
            LCUpdaterMarkerScanIntervalForAge(7200) == 60 &&
            LCUpdaterMarkerScanIntervalForAge(86400) == 300,
            @"marker scan cadence tiers");
        NSString *keyA = @"alias-key-a";
        NSString *keyB = @"alias-key-b";
        failures += LCExpect(
            LCUpdaterHandoffMergeAliasDecisionFor(
                YES, keyA, nil, @"2.0", nil, @"2.0", nil) ==
                LCUpdaterHandoffMergeAliasAdoptExisting &&
            LCUpdaterHandoffMergeAliasDecisionFor(
                YES, keyA, keyB, @"2.0", nil, @"2.0", nil) ==
                LCUpdaterHandoffMergeAliasKeepNew &&
            LCUpdaterHandoffMergeAliasDecisionFor(
                YES, keyA, keyA, @"2.0", nil, @"2.0", nil) ==
                LCUpdaterHandoffMergeAliasAlreadyRecorded &&
            LCUpdaterHandoffMergeAliasDecisionFor(
                YES, keyA, keyA, @"2.0", nil, @"2.1", nil) ==
                LCUpdaterHandoffMergeAliasKeepNew &&
            LCUpdaterHandoffMergeAliasDecisionFor(
                NO, keyA, keyA, @"2.0", nil, @"2.0", nil) ==
                LCUpdaterHandoffMergeAliasKeepNew,
            @"handoff merge alias identity/repack");
        failures += LCExpect(
            LCUpdaterShouldRetainExpiredHandoff(
                t0, @"app.x", t10, 1800, 1800,
                0, NO, NO, NO, NO, NO, NO, YES),
            @"expired handoff retained while install protected");
    }

    // Config-backup restore caps: byte size, per-
    // collection count, and total count each reject
    // whole; a normal backup passes.
    failures += LCExpect(
        LCUpdaterConfigBackupExceedsCaps(17 * 1024 * 1024, nil),
        @"config backup over byte cap rejected");
    failures += LCExpect(
        !LCUpdaterConfigBackupExceedsCaps(1024, @{@"a": @[@1, @2]}),
        @"normal config backup within caps");
    {
        NSMutableArray *big = [NSMutableArray array];
        for (NSUInteger i = 0; i < 2001; i++) {
            [big addObject:@(i)];
        }
        failures += LCExpect(
            LCUpdaterConfigBackupExceedsCaps(1024, @{@"a": big}),
            @"config backup collection over cap rejected");
        NSMutableDictionary *wide =
            [NSMutableDictionary dictionary];
        for (NSUInteger i = 0; i < 11; i++) {
            wide[[NSString stringWithFormat:@"k%lu",
                  (unsigned long)i]] =
                [big subarrayWithRange:NSMakeRange(0, 2000)];
        }
        failures += LCExpect(
            LCUpdaterConfigBackupExceedsCaps(1024, wide),
            @"config backup total over cap rejected");
    }

    // Alternate (original) bundle ID confirms a handoff on
    // every path, not just alias recording; a nil alternate
    // must not match ([nil caseInsensitiveCompare:] == Same).
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:6000000];
        LCUpdaterPendingHandoffSummary *alt =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/alt.ipa"
               bundleIdentifier:@"app.alt"
                    handoffDate:t0];
        alt.targetVersion = @"2.0";
        alt.targetBuild = @"20";
        LCUpdaterInstalledAppMarker *altMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.alt.lc"
                         installationDate:
                             [t0 dateByAddingTimeInterval:60]
                               bundlePath:nil
                    installationSucceeded:YES];
        altMarker.alternateBundleIdentifier = @"app.alt";
        altMarker.installedVersion = @"2.0";
        altMarker.installedBuild = @"20";
        LCUpdaterInstalledAppMarker *noAltMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:@"app.other"
                         installationDate:
                             [t0 dateByAddingTimeInterval:60]
                               bundlePath:nil
                    installationSucceeded:YES];
        noAltMarker.installedVersion = @"2.0";
        noAltMarker.installedBuild = @"20";
        failures += LCExpect(
            [LCUpdaterFinishedHandoffPaths(
                 @[alt], @[altMarker])
                containsObject:@"/a/alt.ipa"] &&
            LCUpdaterInstallHandoffFinished(
                @"app.alt", t0, @[altMarker]) &&
            LCUpdaterFinishedHandoffPaths(
                @[alt], @[noAltMarker]).count == 0,
            @"alternate bundle confirms finished handoff");
        // 2^63 recorded size: (double)INT64_MAX rounds up to
        // it; must be treated as malformed, not cast (UB).
        failures += LCExpect(
            !LCUpdaterRecordedSizeMatches(
                @(9223372036854775808.0), 100),
            @"recorded size 2^63 malformed, no UB cast");
    }

    // Structural IPA check: complete ZIP + Payload/*.app
    // passes; truncated / PK-garbage / no-Payload fails.
    {
        NSData *(^makeZip)(NSString *) = ^NSData *(NSString *name) {
            NSMutableData *zip = [NSMutableData data];
            void (^a16)(uint16_t) = ^(uint16_t v) {
                uint8_t b[2] = {(uint8_t)v, (uint8_t)(v >> 8)};
                [zip appendBytes:b length:2];
            };
            void (^a32)(uint32_t) = ^(uint32_t v) {
                uint8_t b[4] = {(uint8_t)v, (uint8_t)(v >> 8),
                                (uint8_t)(v >> 16),
                                (uint8_t)(v >> 24)};
                [zip appendBytes:b length:4];
            };
            NSData *nameData =
                [name dataUsingEncoding:NSUTF8StringEncoding];
            a32(0x04034b50); a16(20); a16(0); a16(0); a16(0);
            a16(0); a32(0); a32(1); a32(1);
            a16((uint16_t)nameData.length); a16(0);
            [zip appendData:nameData];
            [zip appendBytes:"x" length:1];
            NSUInteger cdOffset = zip.length;
            a32(0x02014b50); a16(20); a16(20); a16(0); a16(0);
            a16(0); a16(0); a32(0); a32(1); a32(1);
            a16((uint16_t)nameData.length); a16(0); a16(0);
            a16(0); a16(0); a32(0); a32(0);
            [zip appendData:nameData];
            NSUInteger cdSize = zip.length - cdOffset;
            a32(0x06054b50); a16(0); a16(0); a16(1); a16(1);
            a32((uint32_t)cdSize); a32((uint32_t)cdOffset);
            a16(0);
            return zip;
        };
        NSString *validPath =
            [tempRoot stringByAppendingPathComponent:@"valid.ipa"];
        NSString *truncPath =
            [tempRoot stringByAppendingPathComponent:@"trunc.ipa"];
        NSString *garbagePath =
            [tempRoot stringByAppendingPathComponent:@"garbage.ipa"];
        NSString *noPayloadPath =
            [tempRoot stringByAppendingPathComponent:@"plain.zip"];
        NSData *valid =
            makeZip(@"Payload/Test.app/Info.plist");
        [valid writeToFile:validPath atomically:YES];
        [[valid subdataWithRange:
              NSMakeRange(0, valid.length / 2)]
            writeToFile:truncPath atomically:YES];
        [@"PK\x03\x04garbagegarbagegarbage"
            writeToFile:garbagePath atomically:YES
               encoding:NSUTF8StringEncoding error:nil];
        [makeZip(@"README.txt") writeToFile:noPayloadPath
                                 atomically:YES];
        // CD-only fake: intact EOCD/CD naming Payload/*.app
        // but no local header. Name/method mismatches too.
        NSMutableData *cdOnly = [valid mutableCopy];
        memset(cdOnly.mutableBytes, 0, 4);
        NSString *cdOnlyPath =
            [tempRoot stringByAppendingPathComponent:@"cdonly.ipa"];
        [cdOnly writeToFile:cdOnlyPath atomically:YES];
        NSMutableData *nameMismatch = [valid mutableCopy];
        ((uint8_t *)nameMismatch.mutableBytes)[30] ^= 0xFF;
        NSString *nameMismatchPath =
            [tempRoot stringByAppendingPathComponent:@"name.ipa"];
        [nameMismatch writeToFile:nameMismatchPath atomically:YES];
        NSMutableData *methodMismatch = [valid mutableCopy];
        ((uint8_t *)methodMismatch.mutableBytes)[8] = 8;
        NSString *methodMismatchPath =
            [tempRoot stringByAppendingPathComponent:@"method.ipa"];
        [methodMismatch writeToFile:methodMismatchPath
                         atomically:YES];
        // Info.plist alone (no executable) is an .app shell:
        // rejected. The two-entry zip-ok case below is the
        // structural pass.
        failures += LCExpect(
            !LCUpdaterFileLooksLikeIPAArchive(validPath) &&
            !LCUpdaterFileLooksLikeIPAArchive(truncPath) &&
            !LCUpdaterFileLooksLikeIPAArchive(garbagePath) &&
            !LCUpdaterFileLooksLikeIPAArchive(noPayloadPath) &&
            !LCUpdaterFileLooksLikeIPAArchive(cdOnlyPath) &&
            !LCUpdaterFileLooksLikeIPAArchive(nameMismatchPath) &&
            !LCUpdaterFileLooksLikeIPAArchive(methodMismatchPath) &&
            !LCUpdaterFileLooksLikeIPAArchive(
                [tempRoot stringByAppendingPathComponent:
                              @"missing.ipa"]),
            @"structural IPA check complete/truncated/garbage/CD-only");
        // Encrypted flag, disk fields, overlapping locals.
        NSUInteger nameLen = [@"Payload/Test.app/Info.plist" length];
        NSUInteger cdStart = 30 + nameLen + 1;
        NSMutableData *encrypted = [valid mutableCopy];
        ((uint8_t *)encrypted.mutableBytes)[6] = 1;
        ((uint8_t *)encrypted.mutableBytes)[cdStart + 8] = 1;
        NSString *encryptedPath =
            [tempRoot stringByAppendingPathComponent:@"enc.ipa"];
        [encrypted writeToFile:encryptedPath atomically:YES];
        NSMutableData *diskEOCD = [valid mutableCopy];
        ((uint8_t *)diskEOCD.mutableBytes)[valid.length - 22 + 4] = 1;
        NSString *diskPath =
            [tempRoot stringByAppendingPathComponent:@"disk.ipa"];
        [diskEOCD writeToFile:diskPath atomically:YES];
        NSMutableData *diskCD = [valid mutableCopy];
        ((uint8_t *)diskCD.mutableBytes)[cdStart + 34] = 1;
        NSString *diskCDPath =
            [tempRoot stringByAppendingPathComponent:@"diskcd.ipa"];
        [diskCD writeToFile:diskCDPath atomically:YES];
        // Second CD entry claiming the same local range.
        NSMutableData *overlap = [NSMutableData data];
        NSUInteger eocdStart = valid.length - 22;
        [overlap appendData:
            [valid subdataWithRange:NSMakeRange(0, eocdStart)]];
        [overlap appendData:[valid subdataWithRange:
            NSMakeRange(cdStart, eocdStart - cdStart)]];
        NSMutableData *eocd = [[valid subdataWithRange:
            NSMakeRange(eocdStart, 22)] mutableCopy];
        uint8_t *eocdBytes = eocd.mutableBytes;
        eocdBytes[8] = 2; eocdBytes[10] = 2;
        uint32_t newCDSize =
            (uint32_t)(2 * (eocdStart - cdStart));
        eocdBytes[12] = (uint8_t)newCDSize;
        eocdBytes[13] = (uint8_t)(newCDSize >> 8);
        eocdBytes[14] = (uint8_t)(newCDSize >> 16);
        eocdBytes[15] = (uint8_t)(newCDSize >> 24);
        [overlap appendData:eocd];
        NSString *overlapPath =
            [tempRoot stringByAppendingPathComponent:@"overlap.ipa"];
        [overlap writeToFile:overlapPath atomically:YES];
        failures += LCExpect(
            !LCUpdaterFileLooksLikeIPAArchive(encryptedPath) &&
            !LCUpdaterFileLooksLikeIPAArchive(diskPath) &&
            !LCUpdaterFileLooksLikeIPAArchive(diskCDPath) &&
            !LCUpdaterFileLooksLikeIPAArchive(overlapPath),
            @"ZIP encrypted/disk/overlap rejected");
        // Entry-target safety: traversal, symlink type,
        // duplicate names, and a second Payload/*.app root
        // are refused even beside a valid app entry.
        NSData *(^makeZipEntries)(NSArray<NSString *> *,
                                  uint32_t) =
            ^NSData *(NSArray<NSString *> *names,
                      uint32_t externalAttrs) {
            NSMutableData *zip = [NSMutableData data];
            NSMutableArray<NSNumber *> *offsets =
                [NSMutableArray array];
            void (^a16)(uint16_t) = ^(uint16_t v) {
                uint8_t b[2] = {(uint8_t)v, (uint8_t)(v >> 8)};
                [zip appendBytes:b length:2];
            };
            void (^a32)(uint32_t) = ^(uint32_t v) {
                uint8_t b[4] = {(uint8_t)v, (uint8_t)(v >> 8),
                                (uint8_t)(v >> 16),
                                (uint8_t)(v >> 24)};
                [zip appendBytes:b length:4];
            };
            for (NSString *name in names) {
                [offsets addObject:@(zip.length)];
                NSData *nameData = [name
                    dataUsingEncoding:NSUTF8StringEncoding];
                a32(0x04034b50); a16(20); a16(0); a16(0);
                a16(0); a16(0); a32(0x8CDC1683); a32(1); a32(1);
                a16((uint16_t)nameData.length); a16(0);
                [zip appendData:nameData];
                [zip appendBytes:"x" length:1];
            }
            NSUInteger cdOffset = zip.length;
            for (NSUInteger i = 0; i < names.count; i++) {
                NSData *nameData = [names[i]
                    dataUsingEncoding:NSUTF8StringEncoding];
                a32(0x02014b50);
                a16((uint16_t)((3 << 8) | 20)); // Unix creator
                a16(20); a16(0); a16(0); a16(0); a16(0);
                a32(0x8CDC1683); a32(1); a32(1);
                a16((uint16_t)nameData.length); a16(0); a16(0);
                a16(0); a16(0);
                a32(i == names.count - 1 ? externalAttrs : 0);
                a32((uint32_t)offsets[i].unsignedIntegerValue);
                [zip appendData:nameData];
            }
            NSUInteger cdSize = zip.length - cdOffset;
            a32(0x06054b50); a16(0); a16(0);
            a16((uint16_t)names.count);
            a16((uint16_t)names.count);
            a32((uint32_t)cdSize); a32((uint32_t)cdOffset);
            a16(0);
            return zip;
        };
        NSString *appEntry = @"Payload/Test.app/Info.plist";
        struct { NSString *file; NSData *zip; BOOL ok; }
            zipCases[] = {
            {@"zip-ok.ipa",
             makeZipEntries(@[appEntry,
                              @"Payload/Test.app/Test"], 0),
             YES},
            {@"zip-traversal.ipa",
             makeZipEntries(@[appEntry, @"../evil"], 0), NO},
            {@"zip-absolute.ipa",
             makeZipEntries(@[appEntry, @"/evil"], 0), NO},
            {@"zip-backslash.ipa",
             makeZipEntries(@[appEntry, @"Payload\\evil"], 0),
             NO},
            {@"zip-duplicate.ipa",
             makeZipEntries(@[appEntry,
                              @"payload/test.app/info.plist"], 0),
             NO},
            // NFC vs NFD spellings are one extraction target.
            {@"zip-nfd-duplicate.ipa",
             makeZipEntries(@[appEntry,
                              @"Payload/Test.app/Test",
                              @"Payload/Test.app/Caf\u00e9",
                              @"Payload/Test.app/Cafe\u0301"], 0),
             NO},
            // Non-ASCII case pair likewise.
            {@"zip-unicode-case.ipa",
             makeZipEntries(@[appEntry,
                              @"Payload/Test.app/Test",
                              @"Payload/Test.app/\u00c9tude",
                              @"Payload/Test.app/\u00e9tude"], 0),
             NO},
            {@"zip-multiapp.ipa",
             makeZipEntries(@[appEntry,
                              @"Payload/Other.app/Info.plist"], 0),
             NO},
            // Symlink Unix type (0120777 << 16) on last entry.
            {@"zip-symlink.ipa",
             makeZipEntries(@[appEntry,
                              @"Payload/Test.app/link"],
                            (uint32_t)(0120777 << 16)),
             NO},
            {@"zip-exec-only.ipa",
             makeZipEntries(@[@"Payload/Test.app/Test"], 0), NO},
            {@"zip-nested-exec.ipa",
             makeZipEntries(@[appEntry,
                              @"Payload/Test.app/Frameworks/F.framework/F"], 0),
             NO},
            {@"zip-pkginfo-only.ipa",
             makeZipEntries(@[appEntry,
                              @"Payload/Test.app/PkgInfo"], 0), NO},
            // Regular Unix type (0100644 << 16) stays valid.
            {@"zip-regular.ipa",
             makeZipEntries(@[appEntry,
                              @"Payload/Test.app/Test"],
                            (uint32_t)(0100644 << 16)),
             YES},
        };
        for (NSUInteger i = 0;
             i < sizeof(zipCases) / sizeof(zipCases[0]); i++) {
            NSString *path = [tempRoot
                stringByAppendingPathComponent:zipCases[i].file];
            [zipCases[i].zip writeToFile:path atomically:YES];
            failures += LCExpect(
                LCUpdaterFileLooksLikeIPAArchive(path) ==
                    zipCases[i].ok,
                [NSString stringWithFormat:
                    @"ZIP entry safety %@", zipCases[i].file]);
        }
        // Stored Info.plist with a flipped byte: CD CRC no
        // longer matches the bytes, structure alone must not pass.
        NSMutableData *badCRC = [makeZipEntries(
            @[appEntry, @"Payload/Test.app/Test"], 0) mutableCopy];
        ((uint8_t *)badCRC.mutableBytes)[30 + appEntry.length] ^= 0xFF;
        NSString *badCRCPath =
            [tempRoot stringByAppendingPathComponent:@"badcrc.ipa"];
        [badCRC writeToFile:badCRCPath atomically:YES];
        failures += LCExpect(
            !LCUpdaterFileLooksLikeIPAArchive(badCRCPath),
            @"stored Info.plist CRC mismatch rejected");
        // Unsupported compression method (deflate64 = 9)
        // on the executable, local and CD agreeing: the
        // installer cannot extract it, structure refuses.
        {
            NSMutableData *method9 = [makeZipEntries(
                @[appEntry, @"Payload/Test.app/Test"], 0)
                mutableCopy];
            uint8_t *bytes = method9.mutableBytes;
            NSUInteger secondLocal = 30 + appEntry.length + 1;
            NSUInteger cdStart = secondLocal + 30 +
                [@"Payload/Test.app/Test" length] + 1;
            bytes[secondLocal + 8] = 9;
            bytes[cdStart + 46 + appEntry.length + 10] = 9;
            NSString *method9Path = [tempRoot
                stringByAppendingPathComponent:@"method9.ipa"];
            [method9 writeToFile:method9Path atomically:YES];
            failures += LCExpect(
                !LCUpdaterFileLooksLikeIPAArchive(method9Path),
                @"ZIP deflate64 method rejected");
        }
        // Zip bomb: ten deflate entries each declaring
        // 4 GB uncompressed (40 GB total, over the cap)
        // behind 1-byte compressed bodies.
        {
            NSMutableArray<NSString *> *names =
                [NSMutableArray arrayWithObjects:
                    appEntry, @"Payload/Test.app/Test", nil];
            for (NSUInteger i = 0; i < 8; i++) {
                [names addObject:[NSString stringWithFormat:
                    @"Payload/Test.app/f%lu", (unsigned long)i]];
            }
            NSMutableData *bomb =
                [makeZipEntries(names, 0) mutableCopy];
            uint8_t *bytes = bomb.mutableBytes;
            NSUInteger localOffset = 0;
            NSMutableArray<NSNumber *> *localOffsets =
                [NSMutableArray array];
            for (NSString *name in names) {
                [localOffsets addObject:@(localOffset)];
                localOffset += 30 + name.length + 1;
            }
            NSUInteger cdOffset = localOffset;
            for (NSUInteger i = 0; i < names.count; i++) {
                NSUInteger local =
                    localOffsets[i].unsignedIntegerValue;
                bytes[local + 8] = 8;
                uint32_t uncomp = 4000000000U;
                memcpy(bytes + local + 22, &uncomp, 4);
                bytes[cdOffset + 10] = 8;
                memcpy(bytes + cdOffset + 24, &uncomp, 4);
                cdOffset += 46 + names[i].length;
            }
            NSString *bombPath = [tempRoot
                stringByAppendingPathComponent:@"bomb.ipa"];
            [bomb writeToFile:bombPath atomically:YES];
            failures += LCExpect(
                !LCUpdaterFileLooksLikeIPAArchive(bombPath),
                @"ZIP uncompressed total over cap rejected");
        }
        // Ratio bomb under the absolute cap: two deflate
        // entries declaring 200 MB each behind 1-byte
        // bodies (>100x + slack) are refused.
        {
            NSArray<NSString *> *names = @[
                appEntry, @"Payload/Test.app/Test"];
            NSMutableData *ratio =
                [makeZipEntries(names, 0) mutableCopy];
            uint8_t *bytes = ratio.mutableBytes;
            NSUInteger localOffset = 0;
            NSMutableArray<NSNumber *> *localOffsets =
                [NSMutableArray array];
            for (NSString *name in names) {
                [localOffsets addObject:@(localOffset)];
                localOffset += 30 + name.length + 1;
            }
            NSUInteger cdOffset = localOffset;
            for (NSUInteger i = 0; i < names.count; i++) {
                NSUInteger local =
                    localOffsets[i].unsignedIntegerValue;
                bytes[local + 8] = 8;
                uint32_t uncomp = 200000000U;
                memcpy(bytes + local + 22, &uncomp, 4);
                bytes[cdOffset + 10] = 8;
                memcpy(bytes + cdOffset + 24, &uncomp, 4);
                cdOffset += 46 + names[i].length;
            }
            NSString *ratioPath = [tempRoot
                stringByAppendingPathComponent:@"ratio.ipa"];
            [ratio writeToFile:ratioPath atomically:YES];
            failures += LCExpect(
                !LCUpdaterFileLooksLikeIPAArchive(ratioPath),
                @"ZIP compression ratio over bound rejected");
        }
    }

    // Clean-version comparisons: "v1.2" / "1.2 (45)" are
    // the same target as "1.2" build 45 for ambiguity,
    // summary match, keep-0 and alias purposes.
    {
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:7000000];
        LCUpdaterPendingHandoffSummary *sibling =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/sibling.ipa"
               bundleIdentifier:@"com.example.app"
                    handoffDate:t0];
        sibling.targetVersion = @"v1.2";
        failures += LCExpect(
            LCUpdaterHandoffCreatesBackupAmbiguity(
                sibling, @"com.example.app", @"1.2", @"45",
                YES, nil, NO, NO) &&
            LCUpdaterHandoffCreatesBackupAmbiguity(
                sibling, @"com.example.app", @"1.2 (45)", nil,
                YES, nil, NO, NO) &&
            !LCUpdaterHandoffCreatesBackupAmbiguity(
                sibling, @"com.example.app", @"1.3", nil,
                YES, nil, NO, NO),
            @"ambiguity compares clean versions");
        sibling.targetVersion = @"1.2 (45)";
        sibling.targetBuild = nil;
        failures += LCExpect(
            LCUpdaterHandoffSummaryMatchesBackupRecord(
                sibling, nil, nil, @"com.example.app", t0,
                @"v1.2", @"45", YES) &&
            !LCUpdaterHandoffSummaryMatchesBackupRecord(
                sibling, nil, nil, @"com.example.app", t0,
                @"1.2", @"46", YES),
            @"summary match compares clean versions");
        failures += LCExpect(
            LCUpdaterKeepZeroArchiveMatchesInstalled(
                @"com.example.app", @"v1.2", nil,
                nil, nil, nil,
                @"com.example.app", @"1.2", @"45", YES) &&
            LCUpdaterKeepZeroArchiveMatchesInstalled(
                @"com.example.app", @"1.2 (45)", nil,
                @"com.example.app", @"1.2 (45)", nil,
                @"com.example.app", @"1.2", @"45", YES) &&
            !LCUpdaterKeepZeroArchiveMatchesInstalled(
                @"com.example.app", @"1.2 (46)", nil,
                @"com.example.app", @"1.2 (46)", nil,
                @"com.example.app", @"1.2", @"45", YES),
            @"keep-0 match compares clean versions");
        NSDate *now = [t0 dateByAddingTimeInterval:600];
        failures += LCExpect(
            !LCUpdaterAliasRecordPending(
                NO, @"src", @"asset", @"v1.2", nil,
                @"1.2", nil, t0, now, 3600) &&
            !LCUpdaterAliasRecordPending(
                NO, @"src", @"asset", @"1.2 (45)", nil,
                @"1.2", @"45", t0, now, 3600) &&
            LCUpdaterAliasRecordPending(
                NO, @"src", @"asset", @"1.2 (46)", nil,
                @"1.2", @"45", t0, now, 3600),
            @"alias pending compares clean versions");
    }

    // Quarantine orphan sweep + marker suffix handling.
    {
        NSString *orphan = [tempRoot stringByAppendingPathComponent:
            @".lc-delete-12345678-1234-1234-1234-1234567890AB"];
        NSString *notOrphan = [tempRoot
            stringByAppendingPathComponent:@".lc-delete-keepme"];
        LCWriteText(orphan, @"orphan");
        LCWriteText(notOrphan, @"keep");
        NSUInteger swept =
            LCUpdaterCleanupQuarantineOrphans(tempRoot, 0);
        // The orphan is parked under a visible recovered
        // name with its bytes intact, never deleted: it
        // may never have been authorized for deletion.
        BOOL recoveredFound = NO;
        for (NSString *name in [[NSFileManager defaultManager]
                 contentsOfDirectoryAtPath:tempRoot error:nil]) {
            if ([name containsString:@".lc-recovered-"]) {
                NSString *text = [NSString
                    stringWithContentsOfFile:
                        [tempRoot stringByAppendingPathComponent:name]
                                    encoding:NSUTF8StringEncoding
                                       error:nil];
                recoveredFound =
                    [text isEqualToString:@"orphan"];
            }
        }
        failures += LCExpect(
            swept == 1 &&
            ![[NSFileManager defaultManager]
                fileExistsAtPath:orphan] &&
            recoveredFound &&
            [[NSFileManager defaultManager]
                fileExistsAtPath:notOrphan] &&
            LCUpdaterCleanupQuarantineOrphans(tempRoot, 3600) == 0,
            @"quarantine orphan sweep recovers, never deletes");
        failures += LCExpect(
            !LCUpdaterMarkerMatchesTargetVersion(
                @"1.2", nil, @"1.2 (999)", nil) &&
            LCUpdaterMarkerMatchesTargetVersion(
                @"1.2 (999)", nil, @"1.2", @"999") &&
            !LCUpdaterMarkerMatchesTargetVersion(
                @"1.2 (999)", nil, @"1.2 (999)", @"999"),
            @"marker installed suffix is not stripped as build");
    }

    [fm removeItemAtPath:tempRoot error:nil];

    return failures == 0 ? 0 : 1;
}
