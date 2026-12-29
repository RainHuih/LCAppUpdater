// LCAppUpdater — background download policy tests.
#import <Foundation/Foundation.h>
#import <math.h>
#import "LCUpdaterBackgroundDownloadPolicy.h"

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// Archive/backup paths an unexpired successful pending outcome
/// still references: keep-0 pruning must not delete the IPA its
/// confirm card will install (or the backup it claims) before
/// the notification is tapped or the record expires. Expired,
/// failed and malformed records protect nothing.
static NSSet<NSString *> *LCUpdaterPendingOutcomeProtectedPaths(
    NSDictionary *records, NSTimeInterval now) {
    return [NSSet setWithArray:
        LCUpdaterPendingOutcomeProtectedPathDates(records, now)
            .allKeys];
}
static int failures = 0;
#define CHECK(cond, name) do { if (!(cond)) { failures++; \
    printf("::error::FAIL %s\n", name); } } while (0)
int main(void) {
    @autoreleasepool {
        CHECK(LCUpdaterShouldNotifyDownloadOutcome(YES, LCUpdaterDownloadOutcomeSucceeded), "bg success notifies");
        CHECK(LCUpdaterShouldNotifyDownloadOutcome(YES, LCUpdaterDownloadOutcomeFailed), "bg failure notifies");
        CHECK(!LCUpdaterShouldNotifyDownloadOutcome(YES, LCUpdaterDownloadOutcomeCancelled), "cancel silent");
        CHECK(!LCUpdaterShouldNotifyDownloadOutcome(YES, LCUpdaterDownloadOutcomePaused), "pause silent");
        CHECK(!LCUpdaterShouldNotifyDownloadOutcome(NO, LCUpdaterDownloadOutcomeSucceeded), "fg success silent");
        CHECK(!LCUpdaterShouldNotifyDownloadOutcome(NO, LCUpdaterDownloadOutcomeFailed), "fg failure silent");
        NSString *ident = LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"1.0");
        CHECK([ident hasPrefix:@"LCAppUpdater.download.com.example.app."], "identifier");
        CHECK([ident isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"1.0")], "identifier stable");
        CHECK(![LCUpdaterDownloadNotificationIdentifier(nil, @"\u6b32\u671b\u5973\u795e", @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(nil, @"\u522b\u7684\u5e94\u7528", @"1.0")], "chinese names distinct");
        CHECK(![LCUpdaterDownloadNotificationIdentifier(@"a|b", nil, @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"a-b", nil, @"1.0")], "separator collision distinct");
        CHECK([LCUpdaterDownloadNotificationIdentifier(@"Com.Example.App", nil, @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", nil, @"1.0")], "bundle case same");
        NSString *longA = [@"" stringByPaddingToLength:200 withString:@"a" startingAtIndex:0];
        CHECK(![LCUpdaterDownloadNotificationIdentifier([longA stringByAppendingString:@"1"], nil, @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier([longA stringByAppendingString:@"2"], nil, @"1.0")], "truncation distinct");
        NSString *evil = LCUpdaterDownloadNotificationIdentifier(@"a|b\nc d", nil, @"1.0");
        CHECK([evil rangeOfString:@"|"].location == NSNotFound &&
              [evil rangeOfString:@"\n"].location == NSNotFound &&
              [evil rangeOfString:@" "].location == NSNotFound, "identifier sanitized");
        CHECK(LCUpdaterDownloadNotificationIdentifier(nil, nil, @"1.0").length > 0, "identifier fallback");
        CHECK([LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"Renamed", @"1.0")], "name spelling no split");
        CHECK(![LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"1.0") isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"com.example.app", @"App", @"2.0")], "version distinct");
        CHECK(LCUpdaterDownloadNotificationTappable(YES, NO, YES), "tappable");
        CHECK(!LCUpdaterDownloadNotificationTappable(YES, YES, YES), "provisional hidden");
        CHECK(!LCUpdaterDownloadNotificationTappable(YES, NO, NO), "alerts off hidden");
        CHECK(!LCUpdaterDownloadNotificationTappable(NO, NO, YES), "unauthorized hidden");
        CHECK(!LCUpdaterPendingDownloadOutcomeExpired(1000, 1000 + 3600), "fresh pending");
        CHECK(LCUpdaterPendingDownloadOutcomeExpired(1000, 1000 + 25*3600), "expired pending");
        CHECK(LCUpdaterPendingDownloadOutcomeExpired(0, 1000), "no timestamp expired");
        // Future createdAt within the lifetime (clock skew /
        // restored backup) clamps to now: not expired
        // outright. Beyond the lifetime it is corrupt: the
        // stateless clamp would otherwise keep it at age 0
        // (protecting forever) until the clock catches up.
        CHECK(!LCUpdaterPendingDownloadOutcomeExpired(1000 + 3600, 1000), "near-future pending not expired");
        CHECK(LCUpdaterPendingDownloadOutcomeExpired(1000 + 365*24*3600, 1000), "far-future pending expired");
        CHECK(LCUpdaterPendingDownloadOutcomeExpired(NAN, 1000), "nan pending expired");
        NSDictionary *futureRecords = @{@"k": @{
            @"success": @YES, @"createdAt": @(1000 + 3600),
            @"archivePath": @"/tmp/App.ipa",
            @"backupPath": @"/tmp/old.ipa"}};
        NSDictionary *futureDates =
            LCUpdaterPendingOutcomeProtectedPathDates(futureRecords, 1000);
        CHECK([futureDates[@"/tmp/App.ipa"] doubleValue] == 1000 &&
              [futureDates[@"/tmp/old.ipa"] doubleValue] == 1000,
              "future pending path dates clamp to now");
        NSDictionary *farFutureRecords = @{@"k": @{
            @"success": @YES, @"createdAt": @(1000 + 365*24*3600),
            @"archivePath": @"/tmp/App.ipa"}};
        CHECK(LCUpdaterPendingOutcomeProtectedPaths(
                  farFutureRecords, 1000).count == 0,
              "far-future pending protects nothing");
        // Whitespace-only bundle ID falls back to app name.
        CHECK(![LCUpdaterDownloadNotificationIdentifier(@"   ", @"AppOne", @"1.0")
                  isEqualToString:LCUpdaterDownloadNotificationIdentifier(@"   ", @"AppTwo", @"1.0")],
              "whitespace bundle falls back to name");
        // Non-string / non-finite record fields persist as
        // empty/zero, never verbatim.
        NSDictionary *junkRecord = LCUpdaterPendingDownloadOutcomeRecord(
            nil, (NSString *)@42, nil, nil, YES,
            (NSString *)@42, NAN, (NSString *)@42);
        CHECK([junkRecord[@"appName"] isEqualToString:@""] &&
              [junkRecord[@"message"] isEqualToString:@""] &&
              [junkRecord[@"token"] isEqualToString:@""] &&
              [junkRecord[@"createdAt"] doubleValue] == 0,
              "junk record fields sanitized");
        // Pending record: display version is presentation only;
        // declared version/build + source + asset persist for
        // reconstruction handoff (never the display string).
        NSDictionary *record = LCUpdaterPendingDownloadOutcomeRecord(
            @{@"archivePath": @"/tmp/App.ipa",
              @"backupPath": @"/tmp/old.ipa",
              @"backupDesignation": @"TOKEN",
              @"declaredVersion": @"177.1",
              @"declaredBuild": @"42",
              @"actualVersion": @"176.5",
              @"actualBuild": @"41",
              @"sourceKey": @"gh:owner/repo",
              @"assetKey": @"https://example.com/App.ipa",
              @"fromVersion": @"176.0",
              @"fromBuild": @"40",
              @"strictIdentity": @YES},
            @"App", @"2.2.6 \u00b7 App.ipa \u00b7 Pre-release",
            @"com.example.app", YES, nil, 1000, @"tok");
        CHECK([record[@"version"] hasPrefix:@"2.2.6"], "display version stored for card");
        CHECK([LCUpdaterPendingOutcomeDeclaredVersion(record) isEqualToString:@"177.1"], "declared version persisted, not display");
        CHECK([LCUpdaterPendingOutcomeDeclaredBuild(record) isEqualToString:@"42"], "declared build persisted");
        // Actual internal version/build persist for the
        // reconstructed badge poll target (#32).
        CHECK([LCUpdaterPendingOutcomeActualVersion(record) isEqualToString:@"176.5"], "actual version persisted");
        CHECK([LCUpdaterPendingOutcomeActualBuild(record) isEqualToString:@"41"], "actual build persisted");
        CHECK(LCUpdaterPendingOutcomeActualVersion(@{@"version": @"1.0"}) == nil, "legacy actual version nil");
        CHECK([LCUpdaterPendingOutcomeSourceKey(record) isEqualToString:@"gh:owner/repo"], "source key persisted");
        CHECK([LCUpdaterPendingOutcomeAssetKey(record) isEqualToString:@"https://example.com/App.ipa"], "asset key persisted");
        CHECK([record[@"archivePath"] isEqualToString:@"/tmp/App.ipa"], "archive path preserved");
        // Confirm identity facts persist for reconstruction:
        // from-version/build + strictness survive process death.
        CHECK([LCUpdaterPendingOutcomeFromVersion(record) isEqualToString:@"176.0"], "from version persisted");
        CHECK([LCUpdaterPendingOutcomeFromBuild(record) isEqualToString:@"40"], "from build persisted");
        CHECK(LCUpdaterPendingOutcomeStrictIdentity(record), "strict identity persisted");
        // Legacy backup-guarded record (no flag) is still
        // strict; a plain legacy record is not; a malformed
        // strict value drops instead of trusting truthiness.
        CHECK(LCUpdaterPendingOutcomeStrictIdentity(@{@"backupPath": @"/tmp/old.ipa"}), "legacy backup record strict");
        CHECK(!LCUpdaterPendingOutcomeStrictIdentity(@{@"version": @"1.0"}), "legacy plain record not strict");
        NSDictionary *badStrict = LCUpdaterPendingDownloadOutcomeRecord(
            @{@"strictIdentity": @"yes"}, @"App", @"1.0",
            @"com.example.app", YES, nil, 1000, @"t");
        CHECK(!LCUpdaterPendingOutcomeStrictIdentity(badStrict), "malformed strict dropped");
        // Legacy record with only the display version: declared
        // is nil (fail closed), never the display string.
        NSDictionary *legacy = @{@"version": @"2.2.6 \u00b7 App.ipa"};
        CHECK(LCUpdaterPendingOutcomeDeclaredVersion(legacy) == nil, "legacy declared nil");
        CHECK(LCUpdaterPendingOutcomeFromVersion(legacy) == nil, "legacy from version nil");
        // Malformed facts drop individually.
        NSDictionary *malformed = LCUpdaterPendingDownloadOutcomeRecord(
            @{@"declaredVersion": @123, @"assetKey": @""},
            @"App", @"1.0", @"com.example.app", YES, nil, 1000, @"t");
        CHECK(LCUpdaterPendingOutcomeDeclaredVersion(malformed) == nil &&
              LCUpdaterPendingOutcomeAssetKey(malformed) == nil, "malformed facts dropped");
        CHECK(LCUpdaterPendingOutcomeDeclaredVersion(nil) == nil, "nil record declared nil");
        // Keep-0 prune exemption: only unexpired successful
        // pending outcomes protect their archive/backup paths.
        NSDictionary *pendingRecords = @{
            @"fresh": @{@"success": @YES, @"createdAt": @1000,
                        @"archivePath": @"/tmp/new.ipa",
                        @"backupPath": @"/tmp/old.ipa"},
            @"expired": @{@"success": @YES, @"createdAt": @1000,
                          @"archivePath": @"/tmp/stale.ipa"},
            @"failed": @{@"success": @NO, @"createdAt": @1000,
                         @"archivePath": @"/tmp/failed.ipa"},
            @"malformed": @{@"success": @"yes", @"createdAt": @"soon",
                            @"archivePath": @"/tmp/bad.ipa"},
            @"junk": @"not-a-record",
        };
        NSSet *protectedPaths = LCUpdaterPendingOutcomeProtectedPaths(
            pendingRecords, 1000 + 3600);
        CHECK([protectedPaths containsObject:@"/tmp/new.ipa"] &&
              [protectedPaths containsObject:@"/tmp/old.ipa"] &&
              ![protectedPaths containsObject:@"/tmp/failed.ipa"] &&
              ![protectedPaths containsObject:@"/tmp/bad.ipa"],
              "pending outcome protects archive+backup");
        CHECK(LCUpdaterPendingOutcomeProtectedPaths(
                  pendingRecords, 1000 + 25 * 3600).count == 0,
              "expired pending outcome protects nothing");
        CHECK(LCUpdaterPendingOutcomeProtectedPaths(nil, 1000).count == 0,
              "nil pending records protect nothing");
        NSDictionary *pathDates =
            LCUpdaterPendingOutcomeProtectedPathDates(
                pendingRecords, 1000 + 3600);
        CHECK([pathDates[@"/tmp/new.ipa"] doubleValue] == 1000 &&
              [pathDates[@"/tmp/old.ipa"] doubleValue] == 1000 &&
              pathDates[@"/tmp/failed.ipa"] == nil,
              "pending path dates carry creation time");
        // Same path referenced by two pending outcomes: the
        // LATEST creation wins, so a marker between the two
        // cannot stale the newer confirm.
        NSDictionary *overlapRecords = @{
            @"older": @{@"success": @YES, @"createdAt": @1000,
                        @"archivePath": @"/tmp/same.ipa"},
            @"newer": @{@"success": @YES, @"createdAt": @2000,
                        @"archivePath": @"/tmp/same.ipa",
                        @"backupPath": @"/tmp/same.ipa"},
        };
        NSDictionary *overlapDates =
            LCUpdaterPendingOutcomeProtectedPathDates(
                overlapRecords, 3000);
        CHECK([overlapDates[@"/tmp/same.ipa"] doubleValue] == 2000,
              "pending path dates take latest creation");
        NSDictionary *splitRecords = @{
            @"a": @{@"success": @YES, @"createdAt": @1000,
                    @"archivePath": @"/tmp/arch.ipa",
                    @"backupPath": @"/tmp/back.ipa"},
            @"b": @{@"success": @YES, @"createdAt": @2000,
                    @"archivePath": @"/tmp/arch.ipa"},
            @"failed": @{@"success": @NO, @"createdAt": @2000,
                         @"archivePath": @"/tmp/fail.ipa",
                         @"backupPath": @"/tmp/failback.ipa"},
        };
        NSDictionary *archDates =
            LCUpdaterPendingOutcomeArchivePathDates(
                splitRecords, 3000);
        NSDictionary *backDates =
            LCUpdaterPendingOutcomeBackupPathDates(
                splitRecords, 3000);
        CHECK([archDates[@"/tmp/arch.ipa"] doubleValue] == 2000 &&
              archDates[@"/tmp/back.ipa"] == nil &&
              archDates[@"/tmp/fail.ipa"] == nil,
              "pending archive dates archive-only latest");
        CHECK([backDates[@"/tmp/back.ipa"] doubleValue] == 1000 &&
              backDates[@"/tmp/arch.ipa"] == nil &&
              backDates[@"/tmp/failback.ipa"] == nil,
              "pending backup dates backup-only");
        // Direct fields are length-capped like facts.
        NSString *huge = [@"" stringByPaddingToLength:5000
                                           withString:@"x"
                                      startingAtIndex:0];
        NSDictionary *cappedRecord =
            LCUpdaterPendingDownloadOutcomeRecord(
                nil, huge, huge, huge, YES, huge, 1000, huge);
        CHECK([cappedRecord[@"appName"] length] == 2048 &&
              [cappedRecord[@"version"] length] == 2048 &&
              [cappedRecord[@"bundleIdentifier"] length] == 2048 &&
              [cappedRecord[@"message"] length] == 2048 &&
              [cappedRecord[@"token"] length] == 2048,
              "direct pending-outcome fields capped");

        // Global-review follow-ups: strict bool, cap align,
        // protected-path spelling normalization.
        CHECK(!LCUpdaterPendingOutcomeStrictIdentity(
                  @{@"strictIdentity": @2}), "strictIdentity @2 not strict");
        CHECK(!LCUpdaterPendingOutcomeStrictIdentity(
                  @{@"strictIdentity": @1}), "strictIdentity @1 not strict");
        CHECK(LCUpdaterPendingOutcomeStrictIdentity(
                  @{@"strictIdentity": @YES}), "strictIdentity @YES strict");
        NSString *longKey = [@"" stringByPaddingToLength:5000
                                              withString:@"k"
                                         startingAtIndex:0];
        NSDictionary *longRecord = LCUpdaterPendingDownloadOutcomeRecord(
            @{@"sourceKey": longKey, @"assetKey": longKey,
              @"strictIdentity": @2},
            @"App", @"1.0", @"com.example.app", YES, @"ok", 1000, @"t");
        CHECK([longRecord[@"sourceKey"] length] == 5000 &&
              [longRecord[@"assetKey"] length] == 5000 &&
              longRecord[@"strictIdentity"] == nil &&
              [LCUpdaterPendingOutcomeSourceKey(longRecord) length] == 5000,
              "pending source/asset key cap aligns with index");
        NSDictionary *spellingRecords = @{
            @"a": @{@"success": @YES, @"createdAt": @1000,
                    @"archivePath": @"/tmp//dir/./App.ipa"},
            @"b": @{@"success": @YES, @"createdAt": @2000,
                    @"archivePath": @"/tmp/dir/App.ipa"},
            @"c": @{@"success": @2, @"createdAt": @2000,
                    @"archivePath": @"/tmp/dir/Other.ipa"}};
        NSDictionary *spellingDates =
            LCUpdaterPendingOutcomeProtectedPathDates(
                spellingRecords, 3000);
        CHECK(spellingDates.count == 1 &&
              [spellingDates[@"/tmp/dir/App.ipa"] doubleValue] == 2000,
              "protected path spelling normalized, strict success");
        if (failures) { NSLog(@"%d background download test(s) failed", failures); return 1; }
        NSLog(@"background download policy tests passed");
    }
    return 0;
}
