// LCAppUpdater — macOS tests for pre-update backup / rollback policy.
//
// Covers the rules the update flow relies on: a backup is only an
// already-archived exact bundle ID + installed-version copy (never
// fabricated, never guessed from a name), rollback targets the
// highest archived version below installed, protection parses
// strictly from the archive index, and protection ends only on a
// confirmed-successful, unambiguous install — then keep 1-3
// returns the backup to pruning and keep 0 deletes it. The prune
// planner is exercised with a protected backup path to prove
// keep-count and cap pruning skip it while everything else prunes.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterRollbackPolicy.h"
#import "LCUpdaterVersionOrder.h"

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// YES when an install from `currentVersion` to `targetVersion`
/// replaces the installed version, so a pre-update backup status
/// applies. Fresh installs (no current version) and reinstalls of
/// the same version have no backup status.
static BOOL LCUpdaterInstallReplacesInstalledVersion(NSString *currentVersion,
                                              NSString *targetVersion) {
    return LCUpdaterInstallReplacesInstalledVersionBuild(
        currentVersion, nil, targetVersion, nil);
}

/// The archive to keep as the pre-update backup: same bundle ID
/// (trimmed, case-insensitive) and a version matching the installed
/// version, excluding the file being installed. Among duplicates
/// (same version from several sources) the newest wins. Nil when
/// no such archive exists — there is no backup to keep.
static LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectPreUpdateBackup(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *currentVersion,
    NSString *excludingPath) {
    return LCUpdaterSelectPreUpdateBackupWithBuild(
        candidates, bundleIdentifier, currentVersion, nil,
        excludingPath);
}

/// YES when `version` is a comparable version strictly older than
/// the installed version. Equal, newer, missing and incomparable
/// versions are never labelled rollback.
static BOOL LCUpdaterArchiveVersionIsRollback(NSString *version,
                                       NSString *installedVersion) {
    return LCUpdaterArchiveVersionBuildIsRollback(
        version, nil, installedVersion, nil);
}

/// The one-tap rollback target: same bundle ID, strictly older
/// than installed, highest such version first (the previous
/// version), newest copy among duplicates. Nil when no previous
/// version is archived.
static LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectRollbackArchive(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *installedVersion) {
    return LCUpdaterSelectRollbackArchiveWithBuild(
        candidates, bundleIdentifier, installedVersion, nil);
}

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCExpect(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

static LCUpdaterRollbackArchiveCandidate *LCArchive(
    NSString *path, NSString *bundle, NSString *version,
    NSTimeInterval modified) {
    return [LCUpdaterRollbackArchiveCandidate
        candidateWithPath:path
         bundleIdentifier:bundle
                  version:version
             modifiedDate:[NSDate dateWithTimeIntervalSince1970:modified]
                     size:100];
}

int main(void) {
    @autoreleasepool {
        int failures = 0;
        NSString *bundle = @"com.example.app";

        // --- Backup eligibility: exact installed version only ---
        LCUpdaterRollbackArchiveCandidate *current =
            LCArchive(@"/a/current.ipa", bundle, @"1.2.3", 100);
        LCUpdaterRollbackArchiveCandidate *older =
            LCArchive(@"/a/older.ipa", bundle, @"1.2.2", 200);
        LCUpdaterRollbackArchiveCandidate *newer =
            LCArchive(@"/a/newer.ipa", bundle, @"1.3.0", 300);
        NSArray *archives = @[older, newer, current];
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackup(archives, bundle, @"1.2.3",
                                           nil) == current,
            @"exact installed-version archive is the backup");
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackup(archives, bundle, @"1.2.4",
                                           nil) == nil,
            @"no exact copy means no backup (never fabricated)");
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackup(
                @[LCArchive(@"/a/x.ipa", nil, @"1.2.3", 100)],
                bundle, @"1.2.3", nil) == nil,
            @"unindexed archive (unknown bundle) is never a backup");
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackup(
                @[LCArchive(@"/a/x.ipa", @"com.other.app", @"1.2.3", 100)],
                bundle, @"1.2.3", nil) == nil,
            @"another app's archive is never a backup");
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackup(archives, bundle, @"1.2.3",
                                           @"/a/current.ipa") == nil,
            @"the file being installed cannot be its own backup");
        // Bundle match is trimmed/case-insensitive; version match
        // ignores a leading v like the rest of the app.
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackup(
                @[LCArchive(@"/a/x.ipa", @" Com.Example.App ",
                            @"v1.2.3", 100)],
                bundle, @"1.2.3", nil) != nil,
            @"bundle/version matching follows app conventions");
        // Duplicates of the same version: newest copy wins.
        LCUpdaterRollbackArchiveCandidate *dupOld =
            LCArchive(@"/a/dup-old.ipa", bundle, @"1.2.3", 100);
        LCUpdaterRollbackArchiveCandidate *dupNew =
            LCArchive(@"/a/dup-new.ipa", bundle, @"1.2.3", 200);
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackup(@[dupOld, dupNew], bundle,
                                           @"1.2.3", nil) == dupNew,
            @"newest duplicate copy is the backup");
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackup(
                @[[LCUpdaterRollbackArchiveCandidate
                      candidateWithPath:@"/a/empty.ipa"
                       bundleIdentifier:bundle
                                version:@"1.2.3"
                           modifiedDate:nil
                                   size:0]],
                bundle, @"1.2.3", nil) == nil,
            @"empty archive is never a backup");

        // --- Which installs get a backup status at all ---
        failures += LCExpect(
            LCUpdaterInstallReplacesInstalledVersion(@"1.2.3", @"1.3.0"),
            @"update replaces installed version");
        failures += LCExpect(
            LCUpdaterInstallReplacesInstalledVersion(@"1.3.0", @"1.2.3"),
            @"rollback replaces installed version");
        failures += LCExpect(
            !LCUpdaterInstallReplacesInstalledVersion(nil, @"1.3.0"),
            @"fresh install has no backup status");
        failures += LCExpect(
            !LCUpdaterInstallReplacesInstalledVersion(@"1.2.3", @"1.2.3"),
            @"reinstall has no backup status");
        failures += LCExpect(
            !LCUpdaterInstallReplacesInstalledVersion(@"1.2.3", nil),
            @"missing target has no backup status");

        // --- Rollback eligibility: strictly older, highest first ---
        failures += LCExpect(
            LCUpdaterArchiveVersionIsRollback(@"1.2.2", @"1.2.3"),
            @"older version is rollback");
        failures += LCExpect(
            !LCUpdaterArchiveVersionIsRollback(@"1.2.3", @"1.2.3"),
            @"same version is not rollback");
        failures += LCExpect(
            !LCUpdaterArchiveVersionIsRollback(@"1.3.0", @"1.2.3"),
            @"newer version is not rollback");
        failures += LCExpect(
            !LCUpdaterArchiveVersionIsRollback(@"beta", @"1.2.3"),
            @"incomparable version is never labelled rollback");
        failures += LCExpect(
            !LCUpdaterArchiveVersionIsRollback(@"1.2.2", nil),
            @"unknown installed version is never labelled rollback");
        LCUpdaterRollbackArchiveCandidate *prev =
            LCArchive(@"/a/prev.ipa", bundle, @"1.2.2", 100);
        LCUpdaterRollbackArchiveCandidate *ancient =
            LCArchive(@"/a/ancient.ipa", bundle, @"1.0.0", 999);
        failures += LCExpect(
            LCUpdaterSelectRollbackArchive(
                @[ancient, current, newer, prev], bundle, @"1.2.3") ==
                prev,
            @"rollback targets highest version below installed");
        LCUpdaterRollbackArchiveCandidate *prevNewerCopy =
            LCArchive(@"/a/prev2.ipa", bundle, @"1.2.2", 200);
        failures += LCExpect(
            LCUpdaterSelectRollbackArchive(@[prev, prevNewerCopy],
                                           bundle, @"1.2.3") ==
                prevNewerCopy,
            @"newest copy of the previous version wins");
        failures += LCExpect(
            LCUpdaterSelectRollbackArchive(@[current, newer], bundle,
                                           @"1.2.3") == nil,
            @"no previous version archived means no rollback row");
        failures += LCExpect(
            LCUpdaterSelectRollbackArchive(
                @[LCArchive(@"/a/x.ipa", nil, @"1.0.0", 100)],
                bundle, @"1.2.3") == nil,
            @"unindexed archive is never a rollback target");

        // --- Protection flag parsing from the archive index ---
        NSString *forVersion = nil;
        NSDate *since = nil;
        NSDate *handoff = nil;
        NSString *updateFile = nil;
        NSDictionary *entry = @{
            LCUpdaterPreUpdateBackupIndexKey: @YES,
            LCUpdaterPreUpdateBackupForVersionIndexKey: @"1.3.0",
            LCUpdaterPreUpdateBackupSinceIndexKey: @1000,
            LCUpdaterPreUpdateBackupHandoffDateIndexKey: @2000,
            LCUpdaterPreUpdateBackupUpdateFileIndexKey: @"new.ipa",
        };
        failures += LCExpect(
            LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
                entry, &forVersion, &since, &handoff, &updateFile) &&
            [forVersion isEqualToString:@"1.3.0"] &&
            since.timeIntervalSince1970 == 1000 &&
            handoff.timeIntervalSince1970 == 2000 &&
            [updateFile isEqualToString:@"new.ipa"],
            @"well-formed protection fields parse");
        failures += LCExpect(
            !LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
                @{}, NULL, NULL, NULL, NULL),
            @"missing flag means not protected");
        failures += LCExpect(
            !LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
                @{LCUpdaterPreUpdateBackupIndexKey: @NO},
                NULL, NULL, NULL, NULL),
            @"false flag means not protected");
        failures += LCExpect(
            !LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
                @{LCUpdaterPreUpdateBackupIndexKey: @"yes"},
                NULL, NULL, NULL, NULL),
            @"non-number flag is not trusted");
        NSDictionary *malformed = @{
            LCUpdaterPreUpdateBackupIndexKey: @YES,
            LCUpdaterPreUpdateBackupSinceIndexKey: @"soon",
            LCUpdaterPreUpdateBackupHandoffDateIndexKey: @-5,
            LCUpdaterPreUpdateBackupUpdateFileIndexKey: @"../evil.ipa",
        };
        since = nil; handoff = nil; updateFile = nil;
        failures += LCExpect(
            LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
                malformed, NULL, &since, &handoff, &updateFile) &&
            since == nil && handoff == nil && updateFile == nil,
            @"malformed companion fields are dropped, flag kept");

        // --- Protection lifetime ---
        NSDate *now = [NSDate dateWithTimeIntervalSince1970:100000];
        failures += LCExpect(
            LCUpdaterBackupRetentionActionAfterInstall(2, NO, NO) ==
                LCUpdaterBackupRetentionKeepProtected,
            @"unconfirmed install keeps backup protected");
        failures += LCExpect(
            LCUpdaterBackupRetentionActionAfterInstall(0, NO, NO) ==
                LCUpdaterBackupRetentionKeepProtected,
            @"keep 0 still protects until install confirmed");
        failures += LCExpect(
            LCUpdaterBackupRetentionActionAfterInstall(2, YES, YES) ==
                LCUpdaterBackupRetentionKeepProtected,
            @"ambiguous attribution keeps backup protected");
        failures += LCExpect(
            LCUpdaterBackupRetentionActionAfterInstall(2, YES, NO) ==
                LCUpdaterBackupRetentionReleaseToPruning,
            @"confirmed install releases backup to keep-count pruning");
        failures += LCExpect(
            LCUpdaterBackupRetentionActionAfterInstall(1, YES, NO) ==
                LCUpdaterBackupRetentionReleaseToPruning,
            @"keep 1 releases (then prunes) after confirmation");
        failures += LCExpect(
            LCUpdaterBackupRetentionActionAfterInstall(0, YES, NO) ==
                LCUpdaterBackupRetentionDeleteAfterConfirm,
            @"keep 0 deletes backup after confirmation");
        failures += LCExpect(
            !LCUpdaterPreUpdateBackupDesignationExpired(
                [now dateByAddingTimeInterval:-3600], nil, now),
            @"fresh designation does not expire");
        failures += LCExpect(
            LCUpdaterPreUpdateBackupDesignationExpired(
                [now dateByAddingTimeInterval:-25 * 3600], nil, now),
            @"stale pre-handoff designation expires");
        failures += LCExpect(
            !LCUpdaterPreUpdateBackupDesignationExpired(
                [now dateByAddingTimeInterval:-25 * 3600],
                [now dateByAddingTimeInterval:-24 * 3600], now),
            @"handed-off protection survives a day");
        failures += LCExpect(
            LCUpdaterPreUpdateBackupDesignationExpired(
                [now dateByAddingTimeInterval:-8 * 24 * 3600],
                [now dateByAddingTimeInterval:-8 * 24 * 3600], now),
            @"abandoned handed-off backup expires after a week");
        failures += LCExpect(
            LCUpdaterPreUpdateBackupDesignationExpired(nil, nil, now),
            @"flag without a designation time does not protect forever");
        // Future start timestamps clamp to now: not expired
        // outright for being future-dated.
        failures += LCExpect(
            !LCUpdaterPreUpdateBackupDesignationExpired(
                [now dateByAddingTimeInterval:3600],
                nil, now) &&
            !LCUpdaterPreUpdateBackupDesignationExpired(
                nil,
                [now dateByAddingTimeInterval:3600],
                now) &&
            LCUpdaterPreUpdateBackupDesignationExpired(
                [now dateByAddingTimeInterval:365 * 24 * 3600],
                nil, now),
            @"near-future clamps, far-future designation expires");
        failures += LCExpect(
            LCUpdaterPreUpdateBackupDesignationExpired(
                nil,
                [now dateByAddingTimeInterval:365 * 24 * 3600],
                now),
            @"far-future handoff expires");

        // --- Prune planner honours the protected backup ---
        // Newest first: new version, backup (previous), ancient.
        // Keep 1 would normally prune both older files; the cap
        // alone would prune oldest first. The protected backup
        // must survive both, everything else still prunes.
        NSArray<LCUpdaterArchivePlanEntry *> *planEntries = @[
            [LCUpdaterArchivePlanEntry entryWithPath:@"/a/new.ipa"
                                            groupKey:bundle size:100],
            [LCUpdaterArchivePlanEntry entryWithPath:@"/a/backup.ipa"
                                            groupKey:bundle size:100],
            [LCUpdaterArchivePlanEntry entryWithPath:@"/a/ancient.ipa"
                                            groupKey:bundle size:100],
        ];
        NSSet *protected = [NSSet setWithObject:@"/a/backup.ipa"];
        NSArray<LCUpdaterArchivePlanEntry *> *keepPlan = LCUpdaterPlanArchivePruning(
            planEntries, 1, INT64_MAX, protected, nil);
        failures += LCExpect(
            keepPlan.count == 1 &&
            [keepPlan.firstObject.path isEqualToString:@"/a/ancient.ipa"],
            @"keep-count pruning skips protected backup, prunes rest");
        // The just-archived file is excepted, as in the real prune
        // after a download commit; the protected backup can keep
        // the total over cap until its install is confirmed.
        NSArray<LCUpdaterArchivePlanEntry *> *capPlan = LCUpdaterPlanArchivePruning(
            planEntries, 3, 150, protected, @"/a/new.ipa");
        BOOL capPrunesBackup = NO;
        for (LCUpdaterArchivePlanEntry *entry in capPlan) {
            if ([entry.path isEqualToString:@"/a/backup.ipa"]) {
                capPrunesBackup = YES;
            }
        }
        failures += LCExpect(
            !capPrunesBackup && capPlan.count == 1,
            @"cap pruning skips protected backup, prunes oldest other");
        NSArray<LCUpdaterArchivePlanEntry *> *releasedPlan = LCUpdaterPlanArchivePruning(
            planEntries, 1, INT64_MAX, [NSSet set], nil);
        failures += LCExpect(
            releasedPlan.count == 2,
            @"released backup returns to ordinary keep-count pruning");

        // --- B1: build-suffixed archive versions split clean+build.
        NSString *clean = nil;
        NSString *build = nil;
        LCUpdaterVersionSplitBuildSuffix(@"  ", &clean, &build);
        failures += LCExpect(
            [clean isEqualToString:@""] && build == nil,
            @"shared split blank version is empty clean, no build");
        LCUpdaterVersionSplitBuildSuffix(nil, &clean, &build);
        failures += LCExpect(
            clean == nil && build == nil,
            @"shared split nil version is nil/nil");
        LCUpdaterVersionSplitBuildSuffix(@"1.2 (beta build)",
                                         &clean, &build);
        failures += LCExpect(
            [clean isEqualToString:@"1.2 (beta build)"] &&
            build == nil,
            @"shared split keeps spaced suffix in version");
        LCUpdaterSplitArchiveVersion(@"1.2.3 (45)", &clean, &build);
        failures += LCExpect(
            [clean isEqualToString:@"1.2.3"] &&
            [build isEqualToString:@"45"],
            @"archive version splits into clean and build");
        LCUpdaterRollbackArchiveCandidate *suffixed =
            LCArchive(@"/a/suffixed.ipa", bundle, @"1.2.3 (45)", 400);
        failures += LCExpect(
            [suffixed.version isEqualToString:@"1.2.3"] &&
            [suffixed.buildVersion isEqualToString:@"45"],
            @"candidate factory splits build suffix");
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackupWithBuild(
                @[suffixed], bundle, @"1.2.3", @"45", nil) == suffixed,
            @"build-suffixed archive backs up installed clean version");
        LCUpdaterRollbackArchiveCandidate *otherBuild =
            LCArchive(@"/a/other.ipa", bundle, @"1.2.3 (44)", 500);
        LCUpdaterRollbackArchiveCandidate *unknownBuild =
            LCArchive(@"/a/unknown.ipa", bundle, @"1.2.3", 600);
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackupWithBuild(
                @[otherBuild, unknownBuild, suffixed], bundle,
                @"1.2.3", @"45", nil) == suffixed,
            @"exact build preferred over unknown and other builds");
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackupWithBuild(
                @[otherBuild], bundle, @"1.2.3", @"45", nil) == nil,
            @"known different build is not the backup");
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackupWithBuild(
                @[otherBuild, unknownBuild], bundle, @"1.2.3",
                @"45", nil) == unknownBuild,
            @"build-unknown copy is the fallback backup");
        failures += LCExpect(
            LCUpdaterArchiveVersionBuildIsRollback(
                @"1.2.3", @"44", @"1.2.3", @"45") &&
            !LCUpdaterArchiveVersionBuildIsRollback(
                @"1.2.3", @"45", @"1.2.3", @"45") &&
            !LCUpdaterArchiveVersionBuildIsRollback(
                @"1.2.3", @"46", @"1.2.3", @"45") &&
            !LCUpdaterArchiveVersionBuildIsRollback(
                @"1.2.3", nil, @"1.2.3", @"45") &&
            LCUpdaterArchiveVersionBuildIsRollback(
                @"1.2.2", nil, @"1.2.3", @"45"),
            @"same-version rollback only with strictly older build");
        failures += LCExpect(
            LCUpdaterInstallReplacesInstalledVersionBuild(
                @"1.2.3", @"45", @"1.2.3", @"46") &&
            !LCUpdaterInstallReplacesInstalledVersionBuild(
                @"1.2.3", @"45", @"1.2.3", @"45"),
            @"same version different build replaces installed copy");
        // Designations parse as a UUID token list (refcount).
        NSDictionary *designatedEntry = @{
            LCUpdaterPreUpdateBackupIndexKey: @YES,
            LCUpdaterPreUpdateBackupForVersionIndexKey: @"1.3.0",
            LCUpdaterPreUpdateBackupForBuildIndexKey: @"50",
            LCUpdaterPreUpdateBackupSinceIndexKey: @1000,
            LCUpdaterPreUpdateBackupDesignationsIndexKey:
                @[@"UUID-ONE", @"UUID-TWO"],
        };
        NSString *targetVersion = nil;
        NSString *targetBuild = nil;
        NSArray<NSString *> *designations = nil;
        failures += LCExpect(
            LCUpdaterPreUpdateBackupProtectionFromIndexEntryEx(
                designatedEntry, &targetVersion, &targetBuild,
                NULL, NULL, NULL, &designations) &&
            [targetVersion isEqualToString:@"1.3.0"] &&
            [targetBuild isEqualToString:@"50"] &&
            designations.count == 2,
            @"backup entry parses target build and designations");

        // --- Ordered candidates for actual-identity fall-through ---
        LCUpdaterRollbackArchiveCandidate *exactOld =
            [LCUpdaterRollbackArchiveCandidate
                candidateWithPath:@"/a/exact-old.ipa"
                 bundleIdentifier:bundle version:@"1.2.3"
                     buildVersion:@"45"
                     modifiedDate:[NSDate dateWithTimeIntervalSince1970:100]
                             size:100];
        LCUpdaterRollbackArchiveCandidate *exactNew =
            [LCUpdaterRollbackArchiveCandidate
                candidateWithPath:@"/a/exact-new.ipa"
                 bundleIdentifier:bundle version:@"1.2.3"
                     buildVersion:@"45"
                     modifiedDate:[NSDate dateWithTimeIntervalSince1970:300]
                             size:100];
        NSArray<LCUpdaterRollbackArchiveCandidate *> *ordered =
            LCUpdaterOrderedPreUpdateBackupCandidates(
                @[unknownBuild, exactOld, otherBuild, exactNew],
                bundle, @"1.2.3", @"45", nil);
        failures += LCExpect(
            ordered.count == 3 && ordered[0] == exactNew &&
            ordered[1] == exactOld && ordered[2] == unknownBuild,
            @"backup candidates ordered exact-build newest, then unknown");
        NSArray<LCUpdaterRollbackArchiveCandidate *> *orderedRollback =
            LCUpdaterOrderedRollbackCandidates(
                @[LCArchive(@"/a/r1.ipa", bundle, @"1.2.0", 300),
                  LCArchive(@"/a/r2.ipa", bundle, @"1.2.2", 100),
                  LCArchive(@"/a/r3.ipa", bundle, @"1.2.2", 200)],
                bundle, @"1.2.3", nil);
        failures += LCExpect(
            orderedRollback.count == 3 &&
            [orderedRollback[0].path isEqualToString:@"/a/r3.ipa"] &&
            [orderedRollback[2].path isEqualToString:@"/a/r1.ipa"],
            @"rollback candidates ordered highest older, newest duplicate");

        // --- Actual IPA identity verification ---
        failures += LCExpect(
            LCUpdaterArchiveActualIdentityMatches(
                bundle, @"1.2.3", @"45",
                @"Com.Example.App", @"1.2.3", @"45", YES),
            @"actual identity exact match");
        failures += LCExpect(
            !LCUpdaterArchiveActualIdentityMatches(
                bundle, @"1.2.3", @"45",
                @"com.other.app", @"1.2.3", @"45", YES) &&
            !LCUpdaterArchiveActualIdentityMatches(
                bundle, @"1.2.3", @"45",
                bundle, @"1.2.4", @"45", YES) &&
            !LCUpdaterArchiveActualIdentityMatches(
                bundle, @"1.2.3", @"45",
                bundle, @"1.2.3", @"46", YES) &&
            !LCUpdaterArchiveActualIdentityMatches(
                bundle, @"1.2.3", @"45",
                bundle, @"1.2.3", nil, YES) &&
            !LCUpdaterArchiveActualIdentityMatches(
                bundle, @"1.2.3", nil,
                bundle, @"1.2.3", nil, YES) &&
            !LCUpdaterArchiveActualIdentityMatches(
                bundle, @"1.2.3", nil, nil, nil, nil, NO),
            @"actual identity mismatch or unverified build excluded");
        failures += LCExpect(
            LCUpdaterArchiveActualIdentityMatches(
                bundle, @"1.2.3", nil,
                bundle, @"v1.2.3", @"45", NO),
            @"actual identity without expected build matches version");

        // --- Token-aware designation records ---
        NSDate *t0 = [NSDate dateWithTimeIntervalSince1970:1000000];
        LCUpdaterBackupDesignation *recA =
            [LCUpdaterBackupDesignation
                designationWithToken:@"TOKEN-A"
                     designatedSince:t0
                          forVersion:@"1.3.0" forBuild:@"50"];
        recA.handoffDate = [t0 dateByAddingTimeInterval:60];
        recA.updateFile = @"update-a.ipa";
        LCUpdaterBackupDesignation *recB =
            [LCUpdaterBackupDesignation
                designationWithToken:@"TOKEN-B"
                     designatedSince:[t0 dateByAddingTimeInterval:120]
                          forVersion:@"1.3.1" forBuild:@"51"];
        NSDictionary *recordEntry = @{
            LCUpdaterPreUpdateBackupIndexKey: @YES,
            LCUpdaterPreUpdateBackupDesignationsIndexKey:
                @[[recA dictionaryValue], [recB dictionaryValue]],
        };
        NSArray<LCUpdaterBackupDesignation *> *records =
            LCUpdaterBackupDesignationsFromIndexEntry(recordEntry);
        failures += LCExpect(
            records.count == 2 &&
            records[0].handoffDate != nil &&
            records[1].handoffDate == nil &&
            [records[1].forVersion isEqualToString:@"1.3.1"],
            @"designation records parse with per-flow handoff");
        // Confirming flow A removes only its record; B keeps the
        // flag and the shared handoff mirror clears.
        NSArray<LCUpdaterBackupDesignation *> *afterConfirm =
            LCUpdaterBackupDesignationsRemovingToken(records,
                                                     @"TOKEN-A");
        NSDictionary *mirror =
            LCUpdaterBackupIndexFieldsForDesignations(afterConfirm);
        failures += LCExpect(
            afterConfirm.count == 1 &&
            [mirror[LCUpdaterPreUpdateBackupIndexKey] boolValue] &&
            mirror[LCUpdaterPreUpdateBackupHandoffDateIndexKey] == nil &&
            mirror[LCUpdaterPreUpdateBackupUpdateFileIndexKey] == nil &&
            [mirror[LCUpdaterPreUpdateBackupForVersionIndexKey]
                isEqualToString:@"1.3.1"],
            @"confirmed flow removal keeps other token, clears handoff mirror");
        // Expiry drops only old unhanded records.
        LCUpdaterBackupDesignation *stale =
            [LCUpdaterBackupDesignation
                designationWithToken:@"TOKEN-STALE"
                     designatedSince:[t0 dateByAddingTimeInterval:
                                         -25 * 60 * 60]
                          forVersion:@"1.3.0" forBuild:nil];
        NSArray<LCUpdaterBackupDesignation *> *afterExpiry =
            LCUpdaterBackupDesignationsByExpiring(
                @[stale, recA, recB], t0);
        failures += LCExpect(
            afterExpiry.count == 2 &&
            LCUpdaterBackupDesignationsPending(afterExpiry, t0) &&
            !LCUpdaterBackupDesignationsPending(@[stale], t0),
            @"expiry drops old unhanded token only, recent/handed survive");
        // Handed designation older than 7 days is no longer
        // pending (must not block keep-0 auto-delete forever).
        LCUpdaterBackupDesignation *staleHanded =
            [LCUpdaterBackupDesignation
                designationWithToken:@"TOKEN-STALE-HANDED"
                     designatedSince:[t0 dateByAddingTimeInterval:
                                         -8 * 24 * 60 * 60]
                          forVersion:@"1.3.0" forBuild:nil];
        staleHanded.handoffDate =
            [t0 dateByAddingTimeInterval:-8 * 24 * 60 * 60];
        failures += LCExpect(
            !LCUpdaterBackupDesignationsPending(@[staleHanded], t0),
            @"handed designation expires after 7 days");
        // Legacy bare tokens: shared handoff attributed to first.
        NSArray<LCUpdaterBackupDesignation *> *legacyRecords =
            LCUpdaterBackupDesignationsFromIndexEntry(@{
                LCUpdaterPreUpdateBackupIndexKey: @YES,
                LCUpdaterPreUpdateBackupSinceIndexKey: @1000,
                LCUpdaterPreUpdateBackupHandoffDateIndexKey: @2000,
                LCUpdaterPreUpdateBackupUpdateFileIndexKey:
                    @"new.ipa",
                LCUpdaterPreUpdateBackupDesignationsIndexKey:
                    @[@"UUID-ONE", @"UUID-TWO"],
            });
        failures += LCExpect(
            legacyRecords.count == 2 &&
            legacyRecords[0].handoffDate != nil &&
            legacyRecords[1].handoffDate == nil,
            @"legacy tokens parse, handoff on first only");

        // --- Ambiguity decay ---
        NSDate *handoffAt = [NSDate dateWithTimeIntervalSince1970:2000000];
        failures += LCExpect(
            LCUpdaterHandoffCountsForAmbiguity(
                handoffAt, bundle,
                [handoffAt dateByAddingTimeInterval:29 * 60],
                30 * 60, 30 * 60) &&
            LCUpdaterHandoffCountsForAmbiguity(
                handoffAt, bundle,
                [handoffAt dateByAddingTimeInterval:59 * 60],
                30 * 60, 30 * 60) &&
            !LCUpdaterHandoffCountsForAmbiguity(
                handoffAt, bundle,
                [handoffAt dateByAddingTimeInterval:61 * 60],
                30 * 60, 30 * 60),
            @"identified handoff ambiguity decays after grace");
        failures += LCExpect(
            LCUpdaterHandoffCountsForAmbiguity(
                handoffAt, nil,
                [handoffAt dateByAddingTimeInterval:29 * 60],
                30 * 60, 30 * 60) &&
            !LCUpdaterHandoffCountsForAmbiguity(
                handoffAt, nil,
                [handoffAt dateByAddingTimeInterval:31 * 60],
                30 * 60, 30 * 60),
            @"unidentified handoff ambiguity ends with protection window");
        LCUpdaterPendingHandoffSummary *provenSummary =
            [LCUpdaterPendingHandoffSummary
                summaryWithPath:@"/a/update.ipa"
               bundleIdentifier:bundle
                    handoffDate:handoffAt];
        provenSummary.targetVersion = @"1.3.0";
        provenSummary.targetBuild = @"50";
        LCUpdaterInstalledAppMarker *provenMarker =
            [LCUpdaterInstalledAppMarker
                markerWithBundleIdentifier:bundle
                         installationDate:
                             [handoffAt dateByAddingTimeInterval:300]
                               bundlePath:nil
                    installationSucceeded:YES];
        provenMarker.installedVersion = @"1.3.0";
        provenMarker.installedBuild = @"50";
        failures += LCExpect(
            [LCUpdaterHandoffPathsProvenInstalledByMarkers(
                 @[provenSummary], @[provenMarker])
                containsObject:@"/a/update.ipa"],
            @"marker proving target installed drops retained handoff");
        provenMarker.installedBuild = @"51";
        failures += LCExpect(
            LCUpdaterHandoffPathsProvenInstalledByMarkers(
                @[provenSummary], @[provenMarker]).count == 0,
            @"marker with different build does not prove handoff");

        // --- Legacy synthetic record: persistable, migrate once. ---
        NSDictionary *legacyFlagEntry = @{
            LCUpdaterPreUpdateBackupIndexKey: @YES,
            LCUpdaterPreUpdateBackupSinceIndexKey: @1000,
            LCUpdaterPreUpdateBackupHandoffDateIndexKey: @2000,
            LCUpdaterPreUpdateBackupUpdateFileIndexKey:
                @"update.ipa",
            LCUpdaterPreUpdateBackupForVersionIndexKey: @"2.0",
        };
        NSArray<LCUpdaterBackupDesignation *> *synthetic =
            LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
                legacyFlagEntry);
        failures += LCExpect(
            synthetic.count == 1 &&
            [synthetic[0].token isEqualToString:
                LCUpdaterLegacyBackupDesignationToken] &&
            synthetic[0].handoffDate != nil &&
            [synthetic[0].forVersion isEqualToString:@"2.0"] &&
            !synthetic[0].actualTarget,
            @"legacy flag synthesizes persistable record");
        // Missing/unreadable update archive: migration burns
        // nothing, declared target kept for a later retry.
        failures += LCExpect(
            !LCUpdaterBackupDesignationMigrateLegacyTarget(
                synthetic[0], nil, nil) &&
            [synthetic[0].forVersion isEqualToString:@"2.0"] &&
            !synthetic[0].actualTarget,
            @"legacy migration with missing archive burns nothing");
        // Readable archive migrates once to the actual identity;
        // a second migration never overwrites it.
        failures += LCExpect(
            LCUpdaterBackupDesignationMigrateLegacyTarget(
                synthetic[0], @"1.9.0", @"19") &&
            [synthetic[0].forVersion isEqualToString:@"1.9.0"] &&
            synthetic[0].actualTarget &&
            !LCUpdaterBackupDesignationMigrateLegacyTarget(
                synthetic[0], @"9.9.9", @"99") &&
            [synthetic[0].forVersion isEqualToString:@"1.9.0"],
            @"legacy migration happens exactly once");
        // Written back, the synthetic record re-parses as itself
        // (token + actualTarget preserved), not re-synthesized.
        NSDictionary *persistedFields =
            LCUpdaterBackupIndexFieldsForDesignations(synthetic);
        NSMutableDictionary *persistedEntry =
            [persistedFields mutableCopy];
        NSArray<LCUpdaterBackupDesignation *> *reparsed =
            LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
                persistedEntry);
        failures += LCExpect(
            reparsed.count == 1 &&
            [reparsed[0].token isEqualToString:
                LCUpdaterLegacyBackupDesignationToken] &&
            reparsed[0].actualTarget &&
            [reparsed[0].forVersion isEqualToString:@"1.9.0"] &&
            reparsed[0].handoffDate != nil,
            @"migrated legacy record persists and re-parses");
        // actualTarget type-check: only genuine @YES counts.
        LCUpdaterBackupDesignation *boolRecord =
            [LCUpdaterBackupDesignation
                designationWithToken:@"TOKEN-BOOL"
                     designatedSince:t0
                          forVersion:@"2.0" forBuild:nil];
        NSMutableDictionary *boolDict =
            [[boolRecord dictionaryValue] mutableCopy];
        boolDict[@"actualTarget"] = @"yes";
        NSArray<LCUpdaterBackupDesignation *> *boolParsed =
            LCUpdaterBackupDesignationsFromIndexEntry(@{
                LCUpdaterPreUpdateBackupIndexKey: @YES,
                LCUpdaterPreUpdateBackupDesignationsIndexKey:
                    @[boolDict],
            });
        boolDict[@"actualTarget"] = @2;
        NSArray<LCUpdaterBackupDesignation *> *boolParsed2 =
            LCUpdaterBackupDesignationsFromIndexEntry(@{
                LCUpdaterPreUpdateBackupIndexKey: @YES,
                LCUpdaterPreUpdateBackupDesignationsIndexKey:
                    @[boolDict],
            });
        boolRecord.actualTarget = YES;
        NSArray<LCUpdaterBackupDesignation *> *boolParsed3 =
            LCUpdaterBackupDesignationsFromIndexEntry(@{
                LCUpdaterPreUpdateBackupIndexKey: @YES,
                LCUpdaterPreUpdateBackupDesignationsIndexKey:
                    @[[boolRecord dictionaryValue]],
            });
        failures += LCExpect(
            boolParsed.count == 1 && !boolParsed[0].actualTarget &&
            boolParsed2.count == 1 && !boolParsed2[0].actualTarget &&
            boolParsed3.count == 1 && boolParsed3[0].actualTarget,
            @"actualTarget accepts only genuine persisted true");

        // #32 effective archive bundle: actual wins over a
        // declared nil/synthetic bundle; declared is only the
        // fallback when the actual identity is unknown.
        failures += LCExpect(
            [LCUpdaterEffectiveArchiveBundleIdentifier(
                 @"app.actual", @"app.synthetic")
                isEqualToString:@"app.actual"] &&
            [LCUpdaterEffectiveArchiveBundleIdentifier(
                 @"app.actual", nil)
                isEqualToString:@"app.actual"] &&
            [LCUpdaterEffectiveArchiveBundleIdentifier(
                 nil, @"app.declared")
                isEqualToString:@"app.declared"] &&
            LCUpdaterEffectiveArchiveBundleIdentifier(
                nil, nil) == nil &&
            [LCUpdaterEffectiveArchiveBundleIdentifier(
                 @"  ", @" app.declared ")
                isEqualToString:@"app.declared"],
            @"effective archive bundle prefers actual (#32)");

        // #23 cross-protection: each keep-0 delete defers to
        // the other's pending state, and only to that.
        failures += LCExpect(
            LCUpdaterHandoffAutoDeleteBlockedByBackup(YES) &&
            !LCUpdaterHandoffAutoDeleteBlockedByBackup(NO) &&
            LCUpdaterBackupDeleteBlockedByHandoff(YES) &&
            !LCUpdaterBackupDeleteBlockedByHandoff(NO),
            @"keep-0 deletes cross-protect backup/handoff");

        // #23 release/expiry retention: a confirmed backup
        // held by a sibling designation deletes at keep 0 once
        // the last designation goes, defers behind a pending
        // handoff, and returns to pruning at keep 1-3.
        failures += LCExpect(
            LCUpdaterBackupReleaseRetentionAction(
                0, YES, NO, NO) ==
                LCUpdaterBackupReleaseRetentionDelete &&
            LCUpdaterBackupReleaseRetentionAction(
                0, YES, NO, YES) ==
                LCUpdaterBackupReleaseRetentionDeleteDeferred &&
            LCUpdaterBackupReleaseRetentionAction(
                0, YES, YES, NO) ==
                LCUpdaterBackupReleaseRetentionKeepProtected &&
            LCUpdaterBackupReleaseRetentionAction(
                2, YES, NO, NO) ==
                LCUpdaterBackupReleaseRetentionPrune &&
            LCUpdaterBackupReleaseRetentionAction(
                0, NO, NO, NO) ==
                LCUpdaterBackupReleaseRetentionPrune,
            @"backup release re-evaluates retention");

        // #23 stale backup index: a pending designation on a
        // missing file drops the entry; present protects;
        // expired/none never blocks.
        failures += LCExpect(
            LCUpdaterStaleBackupIndexActionFor(YES, YES) ==
                LCUpdaterStaleBackupIndexProtect &&
            LCUpdaterStaleBackupIndexActionFor(NO, YES) ==
                LCUpdaterStaleBackupIndexDropEntry &&
            LCUpdaterStaleBackupIndexActionFor(YES, NO) ==
                LCUpdaterStaleBackupIndexIgnore &&
            LCUpdaterStaleBackupIndexActionFor(NO, NO) ==
                LCUpdaterStaleBackupIndexIgnore,
            @"stale backup index self-heals");

        // #32 post-download backup: declared == installed but
        // actual replaces keeps/prepares the backup; actual
        // same/different/unreadable releases the speculative
        // hold; fresh installs never designate.
        failures += LCExpect(
            LCUpdaterPostDownloadBackupActionFor(
                YES, YES, YES, YES) ==
                LCUpdaterPostDownloadBackupKeepSpeculative &&
            LCUpdaterPostDownloadBackupActionFor(
                YES, YES, NO, NO) ==
                LCUpdaterPostDownloadBackupPrepare &&
            LCUpdaterPostDownloadBackupActionFor(
                YES, YES, YES, NO) ==
                LCUpdaterPostDownloadBackupNone &&
            LCUpdaterPostDownloadBackupActionFor(
                YES, NO, YES, YES) ==
                LCUpdaterPostDownloadBackupReleaseSpeculative &&
            LCUpdaterPostDownloadBackupActionFor(
                YES, NO, YES, NO) ==
                LCUpdaterPostDownloadBackupNone &&
            LCUpdaterPostDownloadBackupActionFor(
                NO, YES, NO, NO) ==
                LCUpdaterPostDownloadBackupNone,
            @"post-download backup designation decision");

        // #32 legacy actual-identity backfill: an incomplete
        // recorded identity always needs a package read (the
        // declared bundle never gates it — index Y / actual X
        // is the stranded case); a complete one never does.
        failures += LCExpect(
            LCUpdaterArchiveActualIdentityNeedsRead(nil, nil) &&
            LCUpdaterArchiveActualIdentityNeedsRead(
                @"app.actual", nil) &&
            LCUpdaterArchiveActualIdentityNeedsRead(
                nil, @"1.1.5") &&
            LCUpdaterArchiveActualIdentityNeedsRead(
                @"  ", @"1.1.5") &&
            !LCUpdaterArchiveActualIdentityNeedsRead(
                @"app.actual", @"1.1.5"),
            @"legacy archive identity read gate");
        // Complete read backfills bundle+version+build and
        // overwrites a partial recorded identity that
        // disagrees; no package build means no build field
        // (caller removes the stale recorded build).
        NSDictionary *backfill =
            LCUpdaterArchiveActualIdentityBackfillFields(
                nil, nil, @"app.actual", @"1.1.5", @"42");
        NSDictionary *backfillOverwrite =
            LCUpdaterArchiveActualIdentityBackfillFields(
                @"app.wrong", @"9.9.9",
                @"app.actual", @"1.1.5", nil);
        failures += LCExpect(
            [backfill[@"actualBundleIdentifier"]
                isEqualToString:@"app.actual"] &&
            [backfill[@"actualVersion"]
                isEqualToString:@"1.1.5"] &&
            [backfill[@"actualBuild"] isEqualToString:@"42"] &&
            [backfillOverwrite[@"actualBundleIdentifier"]
                isEqualToString:@"app.actual"] &&
            [backfillOverwrite[@"actualVersion"]
                isEqualToString:@"1.1.5"] &&
            backfillOverwrite[@"actualBuild"] == nil,
            @"legacy backfill complete read is authoritative");
        // Direction-crossing legacy archive: declared tag
        // 2.0 (newer than installed 1.5) but actual 1.1.5 —
        // after backfill the candidate identity is a rollback,
        // not an install, and matches the installed bundle.
        failures += LCExpect(
            LCUpdaterArchiveVersionBuildIsRollback(
                backfill[@"actualVersion"],
                backfill[@"actualBuild"], @"1.5.0", nil) &&
            [LCUpdaterEffectiveArchiveBundleIdentifier(
                 backfill[@"actualBundleIdentifier"],
                 @"app.declared")
                isEqualToString:@"app.actual"],
            @"backfilled legacy archive is rollback for actual bundle");
        // Partial reads fill only the missing piece; an
        // unreadable package learns nothing.
        NSDictionary *bundleOnly =
            LCUpdaterArchiveActualIdentityBackfillFields(
                nil, @"1.1.5", @"app.actual", nil, nil);
        NSDictionary *versionOnly =
            LCUpdaterArchiveActualIdentityBackfillFields(
                @"app.actual", nil, nil, @"1.1.5", @"42");
        failures += LCExpect(
            bundleOnly.count == 1 &&
            [bundleOnly[@"actualBundleIdentifier"]
                isEqualToString:@"app.actual"] &&
            versionOnly.count == 2 &&
            [versionOnly[@"actualVersion"]
                isEqualToString:@"1.1.5"] &&
            LCUpdaterArchiveActualIdentityBackfillFields(
                nil, nil, nil, nil, nil).count == 0 &&
            LCUpdaterArchiveActualIdentityBackfillFields(
                @"app.actual", nil,
                @"app.other", nil, nil).count == 0,
            @"legacy backfill partial read fills missing only");

        // Same file under standardized spellings dedupes to
        // the best-ranked copy; the excluded file cannot
        // re-enter under a ./ or case spelling.
        NSArray<LCUpdaterRollbackArchiveCandidate *> *dupPaths =
            LCUpdaterOrderedRollbackCandidates(
                @[LCArchive(@"/a/./same.ipa", bundle, @"1.2.0", 100),
                  LCArchive(@"/a/same.ipa", bundle, @"1.2.2", 50),
                  LCArchive(@"/A/SAME.ipa", bundle, @"1.2.1", 300)],
                bundle, @"1.2.3", nil);
        failures += LCExpect(
            dupPaths.count == 1 &&
            [dupPaths[0].version isEqualToString:@"1.2.2"],
            @"rollback dedupes standardized path, highest wins");
        failures += LCExpect(
            LCUpdaterSelectPreUpdateBackup(
                @[LCArchive(@"/a/./current.ipa", bundle, @"1.2.3", 100)],
                bundle, @"1.2.3", @"/a/current.ipa") == nil,
            @"excluded backup cannot re-enter via ./ spelling");

        if (failures) {
            fprintf(stderr, "%d rollback policy test(s) failed\n",
                    failures);
            return 1;
        }
        printf("Rollback policy tests passed\n");
    }
    return 0;
}
