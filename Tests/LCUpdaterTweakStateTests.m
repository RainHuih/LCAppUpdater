// LCAppUpdater — macOS tests for tweak source state and backup lifecycle.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterTweakState.h"

// Defined in LCUpdaterTweakState.m; header declaration pending.
extern BOOL LCUpdaterTweakPruneBackupsExemptingFile(
    NSString *backupsRoot, NSString *relativePath,
    NSUInteger keepCount, NSString *exemptFileName);
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>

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

static LCUpdaterTweakSource *LCMakeSource(NSString *kind,
                                          NSString *repo,
                                          NSString *urlString,
                                          NSString *assetName) {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakSource alloc] init];
    source.kind = kind;
    source.repo = repo;
    source.urlString = urlString;
    source.assetName = assetName;
    source.installedVersion = @"";
    source.installedSHA256 = @"";
    return source;
}

static void LCSetInstalledState(LCUpdaterTweakSource *source, NSString *version, NSString *sha) {
    source.installedVersion = version;
    source.installedSHA256 = sha;
    source.headETag = @"\"etag-1\"";
    source.headLastModified = @"Wed, 09 Dec 2026 00:00:00 GMT";
    source.headContentLength = @(4096);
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
    if (!data) {
        return nil;
    }
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSString *LCBackupStamp(NSDate *date) {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    return [formatter stringFromDate:date];
}

static NSSet<NSString *> *LCFileNamesInDirectory(NSString *directory) {
    NSArray<NSString *> *names = [[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:directory error:nil] ?: @[];
    return [NSSet setWithArray:names];
}

static NSSet<NSString *> *LCExpectedOutsideBackupNames(void) {
    return [NSSet setWithObjects:
        @"20260101-010000.dylib",
        @"20260101-020000.dylib",
        @"20260101-030000.dylib",
        @"20260101-040000.dylib",
        @"20991231-235959.dylib",
        nil];
}

static void LCWriteOutsideBackupSet(NSString *directory) {
    LCWriteText([directory stringByAppendingPathComponent:@"20260101-010000.dylib"], @"outside-1");
    LCWriteText([directory stringByAppendingPathComponent:@"20260101-020000.dylib"], @"outside-2");
    LCWriteText([directory stringByAppendingPathComponent:@"20260101-030000.dylib"], @"outside-3");
    LCWriteText([directory stringByAppendingPathComponent:@"20260101-040000.dylib"], @"outside-4");
    LCWriteText([directory stringByAppendingPathComponent:@"20991231-235959.dylib"], @"outside-sentinel");
}

int main(void) {
    int failures = 0;

    LCUpdaterTweakSource *roundTrip = LCMakeSource(@"direct", nil, @"https://example.com/Foo.dylib", nil);
    LCSetInstalledState(roundTrip, @"2.1.0", @"abc123");
    LCUpdaterTweakSource *decoded = [LCUpdaterTweakSource fromDictionary:roundTrip.dictionaryValue];
    BOOL roundTripOK = decoded &&
        [decoded.kind isEqualToString:@"direct"] &&
        [decoded.urlString isEqualToString:@"https://example.com/Foo.dylib"] &&
        [decoded.installedVersion isEqualToString:@"2.1.0"] &&
        [decoded.installedSHA256 isEqualToString:@"abc123"] &&
        [decoded.headETag isEqualToString:@"\"etag-1\""] &&
        [decoded.headLastModified isEqualToString:@"Wed, 09 Dec 2026 00:00:00 GMT"] &&
        [decoded.headContentLength isEqualToNumber:@(4096)];
    failures += LCExpect(roundTripOK, @"source dictionary round-trips installed and HEAD state");
    roundTrip.followed = YES;
    LCUpdaterTweakSource *flagDecoded =
        [LCUpdaterTweakSource fromDictionary:roundTrip.dictionaryValue];
    failures += LCExpect(flagDecoded.followed && !flagDecoded.ignored,
                         @"follow flag round-trips, ignore stays off");
    LCUpdaterTweakSource *repointed =
        LCMakeSource(@"github", @"other/repo", nil, nil);
    LCUpdaterPrepareTweakSourceForSave(repointed, flagDecoded);
    failures += LCExpect(repointed.followed,
                         @"follow survives source re-point");
    LCUpdaterTweakSource *bothTrue = [LCUpdaterTweakSource fromDictionary:@{
        @"kind": @"github", @"repo": @"owner/repo",
        @"followed": @YES, @"ignored": @YES,
    }];
    failures += LCExpect(bothTrue.followed && !bothTrue.ignored &&
                         bothTrue.dictionaryValue[@"ignored"] == nil,
                         @"followed+ignored both-true normalizes to follow");
    LCUpdaterTweakSource *bothSet =
        LCMakeSource(@"github", @"owner/repo", nil, nil);
    bothSet.followed = YES;
    bothSet.ignored = YES;
    LCUpdaterPrepareTweakSourceForSave(bothSet, nil);
    failures += LCExpect(bothSet.followed && !bothSet.ignored,
                         @"prepare clears ignore when followed");
    failures += LCExpect([LCUpdaterTweakSource fromDictionary:@{@"kind": @"unknown"}] == nil,
                         @"unknown source kind is rejected");
    // Fingerprint fields cannot collide across boundaries, and
    // a crafted headContentLength must be a finite length.
    LCUpdaterTweakSource *fpA = LCMakeSource(@"github", @"a|b", @"c", nil);
    LCUpdaterTweakSource *fpB = LCMakeSource(@"github", @"a", @"b|c", nil);
    failures += LCExpect(![fpA.identityFingerprint
                             isEqualToString:fpB.identityFingerprint],
                         @"identity fingerprint has no boundary collision");
    for (id badLength in @[@"inf", @"nan", @(-5), @(1e308)]) {
        LCUpdaterTweakSource *bad = [LCUpdaterTweakSource fromDictionary:@{
            @"kind": @"direct",
            @"url": @"https://example.com/Foo.dylib",
            @"headContentLength": badLength,
        }];
        failures += LCExpect(bad && bad.headContentLength == nil,
                             @"non-finite/negative head length dropped");
    }

    LCUpdaterTweakSource *newSource = LCMakeSource(@"github", @"owner/repo", nil, @"Foo.dylib");
    newSource.installedVersion = @"1.4.0";
    BOOL allowNewBackfill = LCUpdaterPrepareTweakSourceForSave(newSource, nil);
    failures += LCExpect(allowNewBackfill &&
                         [newSource.installedVersion isEqualToString:@"1.4.0"] &&
                         newSource.installedSHA256.length == 0,
                         @"new source keeps preset version and allows SHA backfill");

    LCUpdaterTweakSource *existing = LCMakeSource(@"github", @"owner/repo", nil, nil);
    LCSetInstalledState(existing, @"2.0.0", @"old-sha");
    LCUpdaterTweakSource *sameIdentity = LCMakeSource(@"github", @"owner/repo", nil, @"");
    BOOL allowSameBackfill = LCUpdaterPrepareTweakSourceForSave(sameIdentity, existing);
    failures += LCExpect(allowSameBackfill &&
                         [sameIdentity hasSameIdentityAsSource:existing] &&
                         [sameIdentity.installedVersion isEqualToString:@"2.0.0"] &&
                         [sameIdentity.installedSHA256 isEqualToString:@"old-sha"] &&
                         [sameIdentity.headETag isEqualToString:@"\"etag-1\""] &&
                         [sameIdentity.headLastModified isEqualToString:@"Wed, 09 Dec 2026 00:00:00 GMT"] &&
                         [sameIdentity.headContentLength isEqualToNumber:@(4096)],
                         @"same source identity preserves installed and HEAD state");

    LCUpdaterTweakSource *sameIdentityPreset = LCMakeSource(@"github", @"owner/repo", nil, @"");
    sameIdentityPreset.installedVersion = @"9.9.9";
    LCUpdaterTweakSource *existingWithoutVersion = LCMakeSource(@"github", @"owner/repo", nil, nil);
    existingWithoutVersion.installedVersion = @"";
    existingWithoutVersion.installedSHA256 = @"";
    LCUpdaterPrepareTweakSourceForSave(sameIdentityPreset, existingWithoutVersion);
    failures += LCExpect([sameIdentityPreset.installedVersion isEqualToString:@"9.9.9"],
                         @"same identity does not erase a known preset version");

    LCUpdaterTweakSource *oldDirect = LCMakeSource(@"direct", nil, @"https://example.com/old.dylib", nil);
    LCSetInstalledState(oldDirect, @"1.5.0", @"stale-hash");
    LCUpdaterTweakSource *newDirect = LCMakeSource(@"direct", nil, @"https://example.com/new.dylib", nil);
    LCSetInstalledState(newDirect, @"1.5.0", @"stale-hash");
    BOOL allowChangedURLBackfill = LCUpdaterPrepareTweakSourceForSave(newDirect, oldDirect);
    failures += LCExpect(!allowChangedURLBackfill &&
                         newDirect.installedVersion.length == 0 &&
                         newDirect.installedSHA256.length == 0 &&
                         newDirect.headETag == nil &&
                         newDirect.headLastModified == nil &&
                         newDirect.headContentLength == nil,
                         @"changed URL clears installed state and disables SHA backfill");

    LCUpdaterTweakSource *changedKind = LCMakeSource(@"deb", nil, @"https://example.com/old.dylib", nil);
    LCSetInstalledState(changedKind, @"1.5.0", @"stale-hash");
    BOOL allowKindBackfill = LCUpdaterPrepareTweakSourceForSave(changedKind, oldDirect);
    failures += LCExpect(!allowKindBackfill && changedKind.installedSHA256.length == 0,
                         @"changed source kind clears installed state");

    LCUpdaterTweakSource *changedRepo = LCMakeSource(@"github", @"other/repo", nil, @"Foo.dylib");
    LCSetInstalledState(changedRepo, @"3.0.0", @"stale-hash");
    BOOL allowRepoBackfill = LCUpdaterPrepareTweakSourceForSave(changedRepo, existing);
    failures += LCExpect(!allowRepoBackfill && changedRepo.installedVersion.length == 0,
                         @"changed GitHub repo clears installed state");

    LCUpdaterTweakSource *changedAsset = LCMakeSource(@"github", @"owner/repo", nil, @"Bar.dylib");
    LCSetInstalledState(changedAsset, @"3.0.0", @"stale-hash");
    BOOL allowAssetBackfill = LCUpdaterPrepareTweakSourceForSave(changedAsset, existing);
    failures += LCExpect(!allowAssetBackfill && changedAsset.installedSHA256.length == 0,
                         @"changed GitHub asset clears installed state");

    LCUpdaterTweakSource *rolledBack = LCMakeSource(@"direct", nil, @"https://example.com/old.dylib", nil);
    LCSetInstalledState(rolledBack, @"3.0.0", @"v3-sha");
    [rolledBack resetInstalledState];
    failures += LCExpect(rolledBack.installedVersion.length == 0 &&
                         rolledBack.installedSHA256.length == 0 &&
                         rolledBack.headETag == nil &&
                         rolledBack.headLastModified == nil &&
                         rolledBack.headContentLength == nil,
                         @"rollback reset clears version, SHA and HEAD baseline");

    failures += LCExpect(LCUpdaterTweakAutoMatchShouldRecordRemoteSHA(nil, @"remote-sha") &&
                         LCUpdaterTweakAutoMatchShouldRecordRemoteSHA(@"abc123", @"ABC123") &&
                         !LCUpdaterTweakAutoMatchShouldRecordRemoteSHA(@"old-sha", @"new-sha") &&
                         !LCUpdaterTweakAutoMatchShouldRecordRemoteSHA(@"old-sha", @""),
                         @"auto-match preserves a known installed payload when remote differs");

    // Equivalent spellings are one identity (repo case,
    // pasted URL, host case/default port/fragment/trailing
    // slash, %7E, asset case): no phantom re-point.
    failures += LCExpect(
        [LCMakeSource(@"github", @"Owner/Repo", nil, @"Foo.dylib")
            hasSameIdentityAsSource:
                LCMakeSource(@"GitHub",
                    @"https://github.com/owner/repo.git/",
                    nil, @"foo.DYLIB")] &&
        [LCMakeSource(@"direct", nil,
            @"HTTPS://Example.COM:443/%7Euser/Foo.dylib#frag", nil)
            hasSameIdentityAsSource:
                LCMakeSource(@"direct", nil,
                    @"https://example.com/~user/Foo.dylib/", nil)] &&
        ![LCMakeSource(@"github", @"owner/foo.git", nil, nil)
            hasSameIdentityAsSource:
                LCMakeSource(@"github", @"owner/foo", nil, nil)] &&
        ![LCMakeSource(@"direct", nil,
            @"https://example.com:8443/Foo.dylib", nil)
            hasSameIdentityAsSource:
                LCMakeSource(@"direct", nil,
                    @"https://example.com/Foo.dylib", nil)],
        @"identity folds equivalent spellings only");
    LCUpdaterTweakSource *respelled =
        LCMakeSource(@"github", @"OWNER/REPO", nil, nil);
    failures += LCExpect(
        LCUpdaterPrepareTweakSourceForSave(respelled, existing) &&
        [respelled.installedVersion isEqualToString:@"2.0.0"],
        @"respelled repo preserves installed state");

    failures += LCExpect([LCUpdaterTweakBackupKey(@"Foo.dylib.disabled", NO) isEqualToString:@"Foo.dylib"] &&
                         [LCUpdaterTweakBackupKey(@"App/Foo.dylib.disabled", NO) isEqualToString:@"App/Foo.dylib"] &&
                         [LCUpdaterTweakBackupKey(@"Foo.DYLIB.disabled", NO) isEqualToString:@"Foo.DYLIB"],
                         @"disabled dylib backup keys normalize to the enabled path");
    failures += LCExpect([LCUpdaterTweakBackupKey(@"Open.dylib.disabled", YES) isEqualToString:@"Open.dylib.disabled"] &&
                         [LCUpdaterTweakBackupKey(@"../Escape", NO) isEqualToString:@""] &&
                         [LCUpdaterTweakBackupKey(@"/tmp/Escape", NO) isEqualToString:@""] &&
                         [LCUpdaterTweakBackupKey(@"App//Foo.dylib", NO) isEqualToString:@""] &&
                         [LCUpdaterTweakBackupKey(@"App/..", NO) isEqualToString:@""],
                         @"backup keys leave folders alone and reject unsafe paths");

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tempRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"lcappupdater-tweak-state-%@", NSUUID.UUID.UUIDString]];
    NSString *backupsRoot = [tempRoot stringByAppendingPathComponent:@"LCAppUpdaterTweakBackups"];
    [fm createDirectoryAtPath:backupsRoot withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *oldFileDir = [backupsRoot stringByAppendingPathComponent:@"App/Old.dylib"];
    LCWriteText([oldFileDir stringByAppendingPathComponent:@"20261208-130500.dylib"], @"backup-1");
    LCWriteText([oldFileDir stringByAppendingPathComponent:@"20261208-140000.dylib"], @"backup-2");
    BOOL movedFileBackups = LCUpdaterMoveTweakBackups(backupsRoot, @"App/Old.dylib", @"App/New.dylib", NO);
    NSString *newFileDir = [backupsRoot stringByAppendingPathComponent:@"App/New.dylib"];
    failures += LCExpect(movedFileBackups &&
                         ![fm fileExistsAtPath:oldFileDir] &&
                         [LCReadText([newFileDir stringByAppendingPathComponent:@"20261208-130500.dylib"]) isEqualToString:@"backup-1"] &&
                         [LCReadText([newFileDir stringByAppendingPathComponent:@"20261208-140000.dylib"]) isEqualToString:@"backup-2"],
                         @"renaming a tweak moves its backup directory");

    BOOL sameKeyMove = LCUpdaterMoveTweakBackups(backupsRoot, @"App/New.dylib.disabled", @"App/New.dylib", NO);
    failures += LCExpect(sameKeyMove && [fm fileExistsAtPath:newFileDir],
                         @"enable/disable rename keeps the shared backup directory");

    NSString *oldFolderDir = [backupsRoot stringByAppendingPathComponent:@"OldFolder"];
    LCWriteText([oldFolderDir stringByAppendingPathComponent:@"One.dylib/20261208-130500.dylib"], @"one");
    LCWriteText([oldFolderDir stringByAppendingPathComponent:@"Sub/Two.dylib/20261208-140000.dylib"], @"two");
    BOOL movedFolderBackups = LCUpdaterMoveTweakBackups(backupsRoot, @"OldFolder", @"NewFolder", YES);
    NSString *newFolderDir = [backupsRoot stringByAppendingPathComponent:@"NewFolder"];
    failures += LCExpect(movedFolderBackups &&
                         ![fm fileExistsAtPath:oldFolderDir] &&
                         [LCReadText([newFolderDir stringByAppendingPathComponent:@"One.dylib/20261208-130500.dylib"]) isEqualToString:@"one"] &&
                         [LCReadText([newFolderDir stringByAppendingPathComponent:@"Sub/Two.dylib/20261208-140000.dylib"]) isEqualToString:@"two"],
                         @"renaming a folder moves nested child backups");

    NSString *mergeOld = [backupsRoot stringByAppendingPathComponent:@"MergeOld/Foo.dylib"];
    NSString *mergeNew = [backupsRoot stringByAppendingPathComponent:@"MergeNew/Foo.dylib"];
    LCWriteText([mergeOld stringByAppendingPathComponent:@"20261208-130500.dylib"], @"incoming");
    LCWriteText([mergeNew stringByAppendingPathComponent:@"20261208-130500.dylib"], @"existing");
    BOOL mergedBackups = LCUpdaterMoveTweakBackups(backupsRoot, @"MergeOld", @"MergeNew", YES);
    // The colliding incoming backup continues the numeric sequence for its
    // second ("-2"), so it sorts as the newest backup of that second and
    // latest-backup lookup returns it.
    NSString *mergedLatest = LCUpdaterTweakLatestBackupPath(backupsRoot, @"MergeNew/Foo.dylib");
    failures += LCExpect(mergedBackups &&
                         ![fm fileExistsAtPath:[backupsRoot stringByAppendingPathComponent:@"MergeOld"]] &&
                         [LCReadText([mergeNew stringByAppendingPathComponent:@"20261208-130500.dylib"]) isEqualToString:@"existing"] &&
                         [LCReadText([mergeNew stringByAppendingPathComponent:@"20261208-130500-2.dylib"]) isEqualToString:@"incoming"] &&
                         [mergedLatest.lastPathComponent isEqualToString:@"20261208-130500-2.dylib"] &&
                         [LCReadText(mergedLatest) isEqualToString:@"incoming"],
                         @"backup migration preserves conflicting destination backups with numeric suffixes");

    // Mid-merge failure rolls the whole merge back: the long
    // name's collision candidate ("-migrated") overflows
    // NAME_MAX, so merging fails after sibling entries may
    // already have moved. Nothing may stay split between the
    // old and new keys.
    NSString *longName = [[@"" stringByPaddingToLength:245
                                            withString:@"L"
                                       startingAtIndex:0]
        stringByAppendingString:@".dylib"];
    NSString *splitOld = [backupsRoot stringByAppendingPathComponent:@"SplitOld/Foo.dylib"];
    NSString *splitNew = [backupsRoot stringByAppendingPathComponent:@"SplitNew/Foo.dylib"];
    LCWriteText([splitOld stringByAppendingPathComponent:@"20261208-130500.dylib"], @"moved-first");
    LCWriteText([splitOld stringByAppendingPathComponent:longName], @"incoming-long");
    LCWriteText([splitNew stringByAppendingPathComponent:longName], @"existing-long");
    BOOL splitMerged = LCUpdaterMoveTweakBackups(backupsRoot, @"SplitOld", @"SplitNew", YES);
    failures += LCExpect(!splitMerged &&
                         [LCReadText([splitOld stringByAppendingPathComponent:@"20261208-130500.dylib"]) isEqualToString:@"moved-first"] &&
                         [LCReadText([splitOld stringByAppendingPathComponent:longName]) isEqualToString:@"incoming-long"] &&
                         [LCReadText([splitNew stringByAppendingPathComponent:longName]) isEqualToString:@"existing-long"] &&
                         ![fm fileExistsAtPath:[splitNew stringByAppendingPathComponent:@"20261208-130500.dylib"]],
                         @"failed backup merge rolls back, nothing split");

    NSString *deleteApp = [backupsRoot stringByAppendingPathComponent:@"DeleteApp"];
    LCWriteText([deleteApp stringByAppendingPathComponent:@"Foo.dylib/backup.dylib"], @"foo");
    LCWriteText([deleteApp stringByAppendingPathComponent:@"Keep.dylib/backup.dylib"], @"keep");
    BOOL removedDisabledBackup = LCUpdaterRemoveTweakBackups(backupsRoot, @"DeleteApp/Foo.dylib.disabled", NO);
    failures += LCExpect(removedDisabledBackup &&
                         ![fm fileExistsAtPath:[deleteApp stringByAppendingPathComponent:@"Foo.dylib"]] &&
                         [fm fileExistsAtPath:[deleteApp stringByAppendingPathComponent:@"Keep.dylib"]],
                         @"deleting a disabled tweak removes only its normalized backup");

    NSString *deleteFolder = [backupsRoot stringByAppendingPathComponent:@"DeleteFolder"];
    LCWriteText([deleteFolder stringByAppendingPathComponent:@"Child.dylib/backup.dylib"], @"child");
    LCWriteText([backupsRoot stringByAppendingPathComponent:@"OtherFolder/Child.dylib/backup.dylib"], @"other");
    BOOL removedFolderBackups = LCUpdaterRemoveTweakBackups(backupsRoot, @"DeleteFolder", YES);
    failures += LCExpect(removedFolderBackups &&
                         ![fm fileExistsAtPath:deleteFolder] &&
                         [fm fileExistsAtPath:[backupsRoot stringByAppendingPathComponent:@"OtherFolder/Child.dylib/backup.dylib"]],
                         @"deleting a folder removes its whole backup tree");

    NSString *outsideMarker = [tempRoot stringByAppendingPathComponent:@"Outside/marker.dylib"];
    LCWriteText(outsideMarker, @"keep-outside");
    LCUpdaterRemoveTweakBackups(backupsRoot, @"../Outside", NO);
    LCUpdaterMoveTweakBackups(backupsRoot, @"../Outside", @"../Moved", NO);
    failures += LCExpect([LCReadText(outsideMarker) isEqualToString:@"keep-outside"],
                         @"backup helpers never operate outside the backups root");

    failures += LCExpect(LCUpdaterMoveTweakBackups(backupsRoot, @"Missing.dylib", @"Renamed.dylib", NO) &&
                         LCUpdaterRemoveTweakBackups(backupsRoot, @"Missing.dylib", NO),
                         @"missing backup cleanup and migration are no-ops");

    // Symlink containment: no component below the canonical backups root may
    // be followed. Unsafe operations fail closed without touching outside
    // sentinels or unrelated backup entries.
    NSString *outsideMove = [tempRoot stringByAppendingPathComponent:@"OutsideMove"];
    NSString *outsideMoveFile = [outsideMove stringByAppendingPathComponent:@"Foo.dylib/victim.dylib"];
    LCWriteText(outsideMoveFile, @"outside-move");
    NSString *unrelatedMove = [backupsRoot stringByAppendingPathComponent:@"Unrelated/Keep.dylib/backup.dylib"];
    LCWriteText(unrelatedMove, @"unrelated");
    NSString *linkedSourceParent = [backupsRoot stringByAppendingPathComponent:@"LinkedSourceApp"];
    [fm createSymbolicLinkAtPath:linkedSourceParent withDestinationPath:outsideMove error:nil];
    BOOL refusedMoveSourceLink = !LCUpdaterMoveTweakBackups(backupsRoot,
                                                            @"LinkedSourceApp/Foo.dylib",
                                                            @"MovedFromLinked/Foo.dylib", NO) &&
        [LCReadText(outsideMoveFile) isEqualToString:@"outside-move"] &&
        [LCReadText(unrelatedMove) isEqualToString:@"unrelated"] &&
        ![fm fileExistsAtPath:[backupsRoot stringByAppendingPathComponent:@"MovedFromLinked/Foo.dylib"]];
    failures += LCExpect(refusedMoveSourceLink,
                         @"move refuses a symlinked intermediate source and leaves outside/unrelated files intact");

    NSString *outsideDest = [tempRoot stringByAppendingPathComponent:@"OutsideDest"];
    NSString *outsideDestFile = [outsideDest stringByAppendingPathComponent:@"Bar.dylib/victim.dylib"];
    LCWriteText(outsideDestFile, @"outside-dest");
    NSString *moveSafeSource = [backupsRoot stringByAppendingPathComponent:@"MoveSafeSource/Bar.dylib/backup.dylib"];
    LCWriteText(moveSafeSource, @"safe-source");
    NSString *linkedDestParent = [backupsRoot stringByAppendingPathComponent:@"LinkedDestApp"];
    [fm createSymbolicLinkAtPath:linkedDestParent withDestinationPath:outsideDest error:nil];
    BOOL refusedMoveDestLink = !LCUpdaterMoveTweakBackups(backupsRoot,
                                                          @"MoveSafeSource/Bar.dylib",
                                                          @"LinkedDestApp/Bar.dylib", NO) &&
        [LCReadText(outsideDestFile) isEqualToString:@"outside-dest"] &&
        [LCReadText(moveSafeSource) isEqualToString:@"safe-source"];
    failures += LCExpect(refusedMoveDestLink,
                         @"move refuses a symlinked intermediate destination without modifying either side");

    NSString *outsideFinalDest = [tempRoot stringByAppendingPathComponent:@"OutsideFinalDest"];
    NSString *outsideFinalDestFile = [outsideFinalDest stringByAppendingPathComponent:@"victim.dylib"];
    LCWriteText(outsideFinalDestFile, @"outside-final-dest");
    NSString *finalMoveSource = [backupsRoot stringByAppendingPathComponent:@"FinalMoveSource/Foo.dylib/backup.dylib"];
    LCWriteText(finalMoveSource, @"final-source");
    [fm createDirectoryAtPath:[backupsRoot stringByAppendingPathComponent:@"FinalDestApp"]
  withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *finalDestLink = [backupsRoot stringByAppendingPathComponent:@"FinalDestApp/Foo.dylib"];
    [fm createSymbolicLinkAtPath:finalDestLink withDestinationPath:outsideFinalDest error:nil];
    BOOL refusedMoveFinalLink = !LCUpdaterMoveTweakBackups(backupsRoot,
                                                           @"FinalMoveSource/Foo.dylib",
                                                           @"FinalDestApp/Foo.dylib", NO) &&
        [LCReadText(outsideFinalDestFile) isEqualToString:@"outside-final-dest"] &&
        [LCReadText(finalMoveSource) isEqualToString:@"final-source"];
    failures += LCExpect(refusedMoveFinalLink,
                         @"move refuses a symlinked final destination entry");

    NSString *outsideMergeSource = [tempRoot stringByAppendingPathComponent:@"OutsideMergeSource"];
    NSString *outsideMergeSourceFile = [outsideMergeSource stringByAppendingPathComponent:@"Foo.dylib/incoming.dylib"];
    LCWriteText(outsideMergeSourceFile, @"outside-merge-source");
    NSString *mergeDestExisting = [backupsRoot stringByAppendingPathComponent:@"MergeSafeDest/Foo.dylib/existing.dylib"];
    LCWriteText(mergeDestExisting, @"merge-dest-existing");
    NSString *linkedMergeSource = [backupsRoot stringByAppendingPathComponent:@"LinkedMergeSource"];
    [fm createSymbolicLinkAtPath:linkedMergeSource withDestinationPath:outsideMergeSource error:nil];
    BOOL refusedMergeSourceLink = !LCUpdaterMoveTweakBackups(backupsRoot,
                                                             @"LinkedMergeSource/Foo.dylib",
                                                             @"MergeSafeDest/Foo.dylib", NO) &&
        [LCReadText(outsideMergeSourceFile) isEqualToString:@"outside-merge-source"] &&
        [LCReadText(mergeDestExisting) isEqualToString:@"merge-dest-existing"] &&
        ![fm fileExistsAtPath:[backupsRoot stringByAppendingPathComponent:@"MergeSafeDest/Foo.dylib/incoming.dylib"]];
    failures += LCExpect(refusedMergeSourceLink,
                         @"merge refuses a symlinked intermediate source and preserves outside/destination backups");

    NSString *outsideMergeDest = [tempRoot stringByAppendingPathComponent:@"OutsideMergeDest"];
    NSString *outsideMergeDestFile = [outsideMergeDest stringByAppendingPathComponent:@"Foo.dylib/outside-existing.dylib"];
    LCWriteText(outsideMergeDestFile, @"outside-merge-dest");
    NSString *mergeSafeSourceFile = [backupsRoot stringByAppendingPathComponent:@"MergeSafeSource/Foo.dylib/incoming.dylib"];
    LCWriteText(mergeSafeSourceFile, @"merge-safe-source");
    NSString *linkedMergeDest = [backupsRoot stringByAppendingPathComponent:@"LinkedMergeDest"];
    [fm createSymbolicLinkAtPath:linkedMergeDest withDestinationPath:outsideMergeDest error:nil];
    BOOL refusedMergeDestLink = !LCUpdaterMoveTweakBackups(backupsRoot,
                                                           @"MergeSafeSource/Foo.dylib",
                                                           @"LinkedMergeDest/Foo.dylib", NO) &&
        [LCReadText(outsideMergeDestFile) isEqualToString:@"outside-merge-dest"] &&
        [LCReadText(mergeSafeSourceFile) isEqualToString:@"merge-safe-source"] &&
        ![fm fileExistsAtPath:[outsideMergeDest stringByAppendingPathComponent:@"Foo.dylib/incoming.dylib"]] &&
        ![fm fileExistsAtPath:[outsideMergeDest stringByAppendingPathComponent:@"Foo.dylib/incoming-migrated.dylib"]];
    failures += LCExpect(refusedMergeDestLink,
                         @"merge refuses a symlinked intermediate destination and leaves outside backup untouched");

    NSString *outsideDelete = [tempRoot stringByAppendingPathComponent:@"OutsideDelete"];
    NSString *outsideDeleteFile = [outsideDelete stringByAppendingPathComponent:@"Foo.dylib/sentinel.dylib"];
    LCWriteText(outsideDeleteFile, @"outside-delete");
    NSString *deleteUnrelated = [backupsRoot stringByAppendingPathComponent:@"DeleteUnrelated/Keep.dylib/backup.dylib"];
    LCWriteText(deleteUnrelated, @"delete-unrelated");
    NSString *linkedDeleteParent = [backupsRoot stringByAppendingPathComponent:@"LinkedDeleteApp"];
    [fm createSymbolicLinkAtPath:linkedDeleteParent withDestinationPath:outsideDelete error:nil];
    BOOL refusedDeleteLink = !LCUpdaterRemoveTweakBackups(backupsRoot, @"LinkedDeleteApp/Foo.dylib", NO) &&
        [LCReadText(outsideDeleteFile) isEqualToString:@"outside-delete"] &&
        [LCReadText(deleteUnrelated) isEqualToString:@"delete-unrelated"] &&
        [fm fileExistsAtPath:linkedDeleteParent];
    failures += LCExpect(refusedDeleteLink,
                         @"delete refuses a symlinked intermediate path and leaves outside sentinel intact");

    NSString *outsideDeleteFinal = [tempRoot stringByAppendingPathComponent:@"OutsideDeleteFinal"];
    NSString *outsideDeleteFinalFile = [outsideDeleteFinal stringByAppendingPathComponent:@"sentinel.dylib"];
    LCWriteText(outsideDeleteFinalFile, @"outside-delete-final");
    NSString *finalDeleteLink = [backupsRoot stringByAppendingPathComponent:@"FinalDelete.dylib"];
    [fm createSymbolicLinkAtPath:finalDeleteLink withDestinationPath:outsideDeleteFinal error:nil];
    BOOL refusedDeleteFinalLink = !LCUpdaterRemoveTweakBackups(backupsRoot, @"FinalDelete.dylib", NO) &&
        [LCReadText(outsideDeleteFinalFile) isEqualToString:@"outside-delete-final"] &&
        [fm fileExistsAtPath:finalDeleteLink];
    failures += LCExpect(refusedDeleteFinalLink,
                         @"delete refuses a symlinked final entry without deleting the outside target");

    NSString *nestedDelete = [backupsRoot stringByAppendingPathComponent:@"NestedDelete"];
    NSString *nestedRegular = [nestedDelete stringByAppendingPathComponent:@"Regular.dylib/backup.dylib"];
    LCWriteText(nestedRegular, @"nested-regular");
    NSString *nestedLink = [nestedDelete stringByAppendingPathComponent:@"Linked.dylib"];
    [fm createSymbolicLinkAtPath:nestedLink withDestinationPath:outsideDeleteFinal error:nil];
    BOOL refusedNestedDelete = !LCUpdaterRemoveTweakBackups(backupsRoot, @"NestedDelete", YES) &&
        [LCReadText(outsideDeleteFinalFile) isEqualToString:@"outside-delete-final"] &&
        [LCReadText(nestedRegular) isEqualToString:@"nested-regular"];
    failures += LCExpect(refusedNestedDelete,
                         @"recursive delete refuses a tree containing symlinks without partial deletion");

    NSString *realRoot = [tempRoot stringByAppendingPathComponent:@"RealBackups"];
    NSString *rootLink = [tempRoot stringByAppendingPathComponent:@"BackupsRootLink"];
    LCWriteText([realRoot stringByAppendingPathComponent:@"SymRootOld/Foo.dylib/backup.dylib"], @"root-link");
    [fm createSymbolicLinkAtPath:rootLink withDestinationPath:realRoot error:nil];
    BOOL movedThroughCanonicalRoot = LCUpdaterMoveTweakBackups(rootLink,
                                                               @"SymRootOld/Foo.dylib",
                                                               @"SymRootNew/Foo.dylib", NO) &&
        [LCReadText([realRoot stringByAppendingPathComponent:@"SymRootNew/Foo.dylib/backup.dylib"])
            isEqualToString:@"root-link"] &&
        ![fm fileExistsAtPath:[realRoot stringByAppendingPathComponent:@"SymRootOld/Foo.dylib"]];
    failures += LCExpect(movedThroughCanonicalRoot,
                         @"trusted backup root symlink is canonicalized while normal move still succeeds");

    // SEC-6: backup creation, pruning, latest lookup, and rollback reads must
    // use the canonical root and reject symlinks below it.
    NSDate *backupDate1 = [NSDate dateWithTimeIntervalSince1970:1796700000];
    NSDate *backupDate2 = [NSDate dateWithTimeIntervalSince1970:1796700060];
    NSDate *backupDate3 = [NSDate dateWithTimeIntervalSince1970:1796700120];
    NSDate *backupDate4 = [NSDate dateWithTimeIntervalSince1970:1796700180];
    NSDate *backupDate5 = [NSDate dateWithTimeIntervalSince1970:1796700240];
    NSString *stamp1 = LCBackupStamp(backupDate1);
    NSString *fileName1 = [stamp1 stringByAppendingString:@".dylib"];
    NSString *fileName2 = [LCBackupStamp(backupDate2) stringByAppendingString:@".dylib"];
    NSString *fileName3 = [LCBackupStamp(backupDate3) stringByAppendingString:@".dylib"];
    NSString *fileName4 = [LCBackupStamp(backupDate4) stringByAppendingString:@".dylib"];
    NSString *fileName5 = [LCBackupStamp(backupDate5) stringByAppendingString:@".dylib"];

    NSString *opsRoot = [tempRoot stringByAppendingPathComponent:@"BackupOpsRoot"];
    NSString *opsSourceDir = [tempRoot stringByAppendingPathComponent:@"BackupOpsSources"];
    [fm createDirectoryAtPath:opsSourceDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *backupSource1 = [opsSourceDir stringByAppendingPathComponent:@"v1.dylib"];
    NSString *backupSource2 = [opsSourceDir stringByAppendingPathComponent:@"v2.dylib"];
    NSString *backupSource3 = [opsSourceDir stringByAppendingPathComponent:@"v3.dylib"];
    NSString *backupSource4 = [opsSourceDir stringByAppendingPathComponent:@"v4.dylib"];
    NSString *backupSource5 = [opsSourceDir stringByAppendingPathComponent:@"v5.dylib"];
    LCWriteText(backupSource1, @"backup-v1-bytes");
    LCWriteText(backupSource2, @"backup-v2-bytes");
    LCWriteText(backupSource3, @"backup-v3-bytes");
    LCWriteText(backupSource4, @"backup-v4-bytes");
    LCWriteText(backupSource5, @"backup-v5-bytes");

    NSString *created1 = nil;
    BOOL createdFirst = LCUpdaterTweakCreateBackup(opsRoot, @"App/Foo.dylib",
                                                   backupSource1, backupDate1, 3, &created1);
    NSString *fooBackupDir = [opsRoot stringByAppendingPathComponent:@"App/Foo.dylib"];
    failures += LCExpect(createdFirst &&
                         [created1 isEqualToString:fileName1] &&
                         [LCReadText([fooBackupDir stringByAppendingPathComponent:fileName1])
                             isEqualToString:@"backup-v1-bytes"],
                         @"ordinary backup creation writes expected bytes inside the canonical root");

    NSString *created2 = nil;
    NSString *created3 = nil;
    NSString *created4 = nil;
    LCUpdaterTweakCreateBackup(opsRoot, @"App/Foo.dylib", backupSource2, backupDate2, 3, &created2);
    LCUpdaterTweakCreateBackup(opsRoot, @"App/Foo.dylib", backupSource3, backupDate3, 3, &created3);
    BOOL createdFourth = LCUpdaterTweakCreateBackup(opsRoot, @"App/Foo.dylib",
                                                    backupSource4, backupDate4, 3, &created4);
    NSSet<NSString *> *expectedAfterFour = [NSSet setWithObjects:fileName2, fileName3, fileName4, nil];
    failures += LCExpect(createdFourth &&
                         [created4 isEqualToString:fileName4] &&
                         [LCFileNamesInDirectory(fooBackupDir) isEqualToSet:expectedAfterFour] &&
                         ![fm fileExistsAtPath:[fooBackupDir stringByAppendingPathComponent:fileName1]] &&
                         [LCReadText([fooBackupDir stringByAppendingPathComponent:fileName4])
                             isEqualToString:@"backup-v4-bytes"],
                         @"backup creation prunes to the newest three regular backups");

    NSString *created5 = nil;
    BOOL createdDisabledKey = LCUpdaterTweakCreateBackup(opsRoot, @"App/Foo.dylib.disabled",
                                                         backupSource5, backupDate5, 3, &created5);
    NSSet<NSString *> *expectedAfterFive = [NSSet setWithObjects:fileName3, fileName4, fileName5, nil];
    failures += LCExpect(createdDisabledKey &&
                         [created5 isEqualToString:fileName5] &&
                         [LCFileNamesInDirectory(fooBackupDir) isEqualToSet:expectedAfterFive] &&
                         [LCReadText([fooBackupDir stringByAppendingPathComponent:fileName5])
                             isEqualToString:@"backup-v5-bytes"],
                         @"disabled backup key shares the enabled directory and keeps three newest backups");

    // A 251-byte leaf name is a legal backup key (the staging
    // suffix overflow is handled by truncating the staging
    // copy in LCUpdaterTweaks, pinned by source contract).
    NSString *longLeaf = [[@"" stringByPaddingToLength:245
                                            withString:@"L"
                                       startingAtIndex:0]
        stringByAppendingString:@".dylib"];
    NSString *createdLong = nil;
    BOOL createdLongBackup = LCUpdaterTweakCreateBackup(
        opsRoot, longLeaf, backupSource1, backupDate1, 3,
        &createdLong);
    failures += LCExpect(createdLongBackup && createdLong.length &&
                         LCUpdaterTweakLatestBackupPath(opsRoot, longLeaf).length,
                         @"near-NAME_MAX leaf name backs up under its full key");

    NSString *latestFoo = LCUpdaterTweakLatestBackupPath(opsRoot, @"App/Foo.dylib");
    NSString *latestFooDisabled = LCUpdaterTweakLatestBackupPath(opsRoot, @"App/Foo.dylib.disabled");
    NSString *readLatestName = nil;
    NSData *latestFooData = LCUpdaterTweakReadLatestBackupData(opsRoot, @"App/Foo.dylib", &readLatestName);
    failures += LCExpect(latestFoo.length &&
                         [latestFoo.lastPathComponent isEqualToString:fileName5] &&
                         latestFooDisabled.length &&
                         [latestFooDisabled.lastPathComponent isEqualToString:fileName5] &&
                         [LCReadText(latestFoo) isEqualToString:@"backup-v5-bytes"] &&
                         latestFooData.length &&
                         [readLatestName isEqualToString:fileName5] &&
                         [[[NSString alloc] initWithData:latestFooData encoding:NSUTF8StringEncoding]
                             isEqualToString:@"backup-v5-bytes"],
                         @"ordinary latest backup lookup and rollback read return the newest valid regular backup");

    NSString *collision1 = nil;
    NSString *collision2 = nil;
    NSString *collision3 = nil;
    BOOL collisionOK = LCUpdaterTweakCreateBackup(opsRoot, @"App/Collision.dylib",
                                                  backupSource1, backupDate1, 3, &collision1) &&
        LCUpdaterTweakCreateBackup(opsRoot, @"App/Collision.dylib",
                                   backupSource2, backupDate1, 3, &collision2) &&
        LCUpdaterTweakCreateBackup(opsRoot, @"App/Collision.dylib",
                                   backupSource3, backupDate1, 3, &collision3);
    NSString *collisionDir = [opsRoot stringByAppendingPathComponent:@"App/Collision.dylib"];
    failures += LCExpect(collisionOK &&
                         [collision1 isEqualToString:fileName1] &&
                         [collision2 isEqualToString:[stamp1 stringByAppendingString:@"-2.dylib"]] &&
                         [collision3 isEqualToString:[stamp1 stringByAppendingString:@"-3.dylib"]] &&
                         [LCReadText([collisionDir stringByAppendingPathComponent:collision1])
                             isEqualToString:@"backup-v1-bytes"] &&
                         [LCReadText([collisionDir stringByAppendingPathComponent:collision2])
                             isEqualToString:@"backup-v2-bytes"] &&
                         [LCReadText([collisionDir stringByAppendingPathComponent:collision3])
                             isEqualToString:@"backup-v3-bytes"],
                         @"backup creation preserves same-timestamp backups with numbered suffixes");

    // Regression: candidate ordering used localizedStandardCompare:, which
    // ignores punctuation and sorted the unsuffixed (oldest) name after
    // "-2"/"-3"/"-4". Latest lookup returned the oldest backup of the
    // second and keep-3 pruning deleted "-2" while keeping the oldest.
    NSString *order1 = nil;
    NSString *order2 = nil;
    NSString *order3 = nil;
    NSString *order4 = nil;
    BOOL orderCreated = LCUpdaterTweakCreateBackup(opsRoot, @"App/CollisionOrder.dylib",
                                                   backupSource1, backupDate1, 10, &order1) &&
        LCUpdaterTweakCreateBackup(opsRoot, @"App/CollisionOrder.dylib",
                                   backupSource2, backupDate1, 10, &order2) &&
        LCUpdaterTweakCreateBackup(opsRoot, @"App/CollisionOrder.dylib",
                                   backupSource3, backupDate1, 10, &order3) &&
        LCUpdaterTweakCreateBackup(opsRoot, @"App/CollisionOrder.dylib",
                                   backupSource4, backupDate1, 10, &order4);
    NSString *orderDir = [opsRoot stringByAppendingPathComponent:@"App/CollisionOrder.dylib"];
    NSString *orderLatestBeforePrune = LCUpdaterTweakLatestBackupPath(opsRoot, @"App/CollisionOrder.dylib");
    BOOL orderPruned = LCUpdaterTweakPruneBackups(opsRoot, @"App/CollisionOrder.dylib", 3);
    NSSet<NSString *> *expectedOrderAfterPrune = [NSSet setWithObjects:order2, order3, order4, nil];
    NSString *orderLatestName = nil;
    NSData *orderLatestData = LCUpdaterTweakReadLatestBackupData(opsRoot, @"App/CollisionOrder.dylib",
                                                                 &orderLatestName);
    failures += LCExpect(orderCreated &&
                         [order1 isEqualToString:fileName1] &&
                         [order4 isEqualToString:[stamp1 stringByAppendingString:@"-4.dylib"]] &&
                         [orderLatestBeforePrune.lastPathComponent isEqualToString:order4] &&
                         [LCReadText(orderLatestBeforePrune) isEqualToString:@"backup-v4-bytes"] &&
                         orderPruned &&
                         [LCFileNamesInDirectory(orderDir) isEqualToSet:expectedOrderAfterPrune] &&
                         ![fm fileExistsAtPath:[orderDir stringByAppendingPathComponent:order1]] &&
                         [orderLatestName isEqualToString:order4] &&
                         [[[NSString alloc] initWithData:orderLatestData encoding:NSUTF8StringEncoding]
                             isEqualToString:@"backup-v4-bytes"],
                         @"same-second collision backups prune to and resolve the newest three");

    // Planted invalid-stamp entries are not backups and
    // must not hide real ones. (A valid-stamp symlink as
    // newest fails closed instead; see SEC-6 below.)
    LCWriteText([orderDir stringByAppendingPathComponent:
                    @"99999999-999999.dylib"], @"planted");
    LCWriteText([orderDir stringByAppendingPathComponent:
                    @"20991231-235959evil.dylib"], @"planted");
    NSString *shadowLatest =
        LCUpdaterTweakLatestBackupPath(opsRoot,
                                       @"App/CollisionOrder.dylib");
    failures += LCExpect(
        [shadowLatest.lastPathComponent isEqualToString:order4],
        @"planted invalid-stamp backups do not shadow latest");

    NSString *danglingDir = [opsRoot stringByAppendingPathComponent:@"App/Dangling.dylib"];
    [fm createDirectoryAtPath:danglingDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *danglingTarget = [tempRoot stringByAppendingPathComponent:@"OutsideDanglingTarget.dylib"];
    NSString *danglingLink = [danglingDir stringByAppendingPathComponent:fileName1];
    [fm createSymbolicLinkAtPath:danglingLink withDestinationPath:danglingTarget error:nil];
    NSString *danglingCreated = nil;
    BOOL createdAfterDangling = LCUpdaterTweakCreateBackup(opsRoot, @"App/Dangling.dylib",
                                                           backupSource2, backupDate1, 3,
                                                           &danglingCreated);
    failures += LCExpect(createdAfterDangling &&
                         [danglingCreated isEqualToString:[stamp1 stringByAppendingString:@"-2.dylib"]] &&
                         [[fm destinationOfSymbolicLinkAtPath:danglingLink error:nil]
                             isEqualToString:danglingTarget] &&
                         ![fm fileExistsAtPath:danglingTarget] &&
                         [LCReadText([danglingDir stringByAppendingPathComponent:danglingCreated])
                             isEqualToString:@"backup-v2-bytes"],
                         @"backup creation treats a dangling symlink entry as a collision without following it");

    NSString *pruneDir = [opsRoot stringByAppendingPathComponent:@"App/Pruned.dylib"];
    [fm createDirectoryAtPath:pruneDir withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSUInteger index = 1; index <= 5; index++) {
        NSString *name = [NSString stringWithFormat:@"20261201-00000%lu.dylib", (unsigned long)index];
        LCWriteText([pruneDir stringByAppendingPathComponent:name],
                    [NSString stringWithFormat:@"pruned-%lu", (unsigned long)index]);
    }
    BOOL prunedOrdinary = LCUpdaterTweakPruneBackups(opsRoot, @"App/Pruned.dylib", 3);
    failures += LCExpect(prunedOrdinary &&
                         ![fm fileExistsAtPath:[pruneDir stringByAppendingPathComponent:@"20261201-000001.dylib"]] &&
                         ![fm fileExistsAtPath:[pruneDir stringByAppendingPathComponent:@"20261201-000002.dylib"]] &&
                         [LCReadText([pruneDir stringByAppendingPathComponent:@"20261201-000003.dylib"])
                             isEqualToString:@"pruned-3"] &&
                         [LCReadText([pruneDir stringByAppendingPathComponent:@"20261201-000004.dylib"])
                             isEqualToString:@"pruned-4"] &&
                         [LCReadText([pruneDir stringByAppendingPathComponent:@"20261201-000005.dylib"])
                             isEqualToString:@"pruned-5"],
                         @"ordinary backup pruning keeps the newest three regular backups");

    NSString *missingReadName = @"unexpected";
    NSString *missingCreated = @"unexpected";
    BOOL missingOK = LCUpdaterTweakPruneBackups(opsRoot, @"App/Missing.dylib", 3) &&
        LCUpdaterTweakLatestBackupPath(opsRoot, @"App/Missing.dylib") == nil &&
        LCUpdaterTweakReadLatestBackupData(opsRoot, @"App/Missing.dylib", &missingReadName) == nil &&
        missingReadName == nil &&
        !LCUpdaterTweakCreateBackup(opsRoot, @"App/Missing.dylib",
                                    [tempRoot stringByAppendingPathComponent:@"NoSuchSource.dylib"],
                                    backupDate1, 3, &missingCreated) &&
        missingCreated == nil;
    failures += LCExpect(missingOK,
                         @"missing backup paths remain no-ops and nil lookups");

    NSString *secRoot = [tempRoot stringByAppendingPathComponent:@"BackupSecOpsRoot"];
    [fm createDirectoryAtPath:secRoot withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *outsideInter = [tempRoot stringByAppendingPathComponent:@"OutsideInterBackups"];
    LCWriteOutsideBackupSet(outsideInter);
    NSString *interLink = [secRoot stringByAppendingPathComponent:@"App"];
    [fm createSymbolicLinkAtPath:interLink withDestinationPath:outsideInter error:nil];
    NSString *interCreated = nil;
    BOOL interCreateOK = LCUpdaterTweakCreateBackup(secRoot, @"App/Foo.dylib",
                                                    backupSource1, backupDate1, 3, &interCreated);
    failures += LCExpect(!interCreateOK && interCreated == nil &&
                         [LCFileNamesInDirectory(outsideInter) isEqualToSet:LCExpectedOutsideBackupNames()] &&
                         [LCReadText([outsideInter stringByAppendingPathComponent:@"20991231-235959.dylib"])
                             isEqualToString:@"outside-sentinel"],
                         @"intermediate symlink refuses backup creation and leaves outside files unchanged");
    BOOL interPruneOK = LCUpdaterTweakPruneBackups(secRoot, @"App/Foo.dylib", 1);
    failures += LCExpect(!interPruneOK &&
                         [LCFileNamesInDirectory(outsideInter) isEqualToSet:LCExpectedOutsideBackupNames()] &&
                         [LCReadText([outsideInter stringByAppendingPathComponent:@"20991231-235959.dylib"])
                             isEqualToString:@"outside-sentinel"],
                         @"intermediate symlink refuses pruning and leaves outside files unchanged");
    failures += LCExpect(LCUpdaterTweakLatestBackupPath(secRoot, @"App/Foo.dylib") == nil,
                         @"intermediate symlink makes latest backup lookup fail closed");
    NSString *interReadName = @"unexpected";
    NSData *interReadData = LCUpdaterTweakReadLatestBackupData(secRoot, @"App/Foo.dylib", &interReadName);
    failures += LCExpect(interReadData == nil && interReadName == nil &&
                         [LCFileNamesInDirectory(outsideInter) isEqualToSet:LCExpectedOutsideBackupNames()] &&
                         [LCReadText([outsideInter stringByAppendingPathComponent:@"20991231-235959.dylib"])
                             isEqualToString:@"outside-sentinel"],
                         @"intermediate symlink makes rollback read fail closed without touching outside files");

    NSString *outsideFinal = [tempRoot stringByAppendingPathComponent:@"OutsideFinalBackupDir"];
    LCWriteOutsideBackupSet(outsideFinal);
    NSString *finalLink = [secRoot stringByAppendingPathComponent:@"Final.dylib"];
    [fm createSymbolicLinkAtPath:finalLink withDestinationPath:outsideFinal error:nil];
    NSString *finalCreated = nil;
    BOOL finalCreateOK = LCUpdaterTweakCreateBackup(secRoot, @"Final.dylib",
                                                    backupSource1, backupDate1, 3, &finalCreated);
    failures += LCExpect(!finalCreateOK && finalCreated == nil &&
                         [LCFileNamesInDirectory(outsideFinal) isEqualToSet:LCExpectedOutsideBackupNames()] &&
                         [LCReadText([outsideFinal stringByAppendingPathComponent:@"20991231-235959.dylib"])
                             isEqualToString:@"outside-sentinel"],
                         @"final symlink directory refuses backup creation and leaves outside files unchanged");
    BOOL finalPruneOK = LCUpdaterTweakPruneBackups(secRoot, @"Final.dylib", 1);
    failures += LCExpect(!finalPruneOK &&
                         [LCFileNamesInDirectory(outsideFinal) isEqualToSet:LCExpectedOutsideBackupNames()] &&
                         [LCReadText([outsideFinal stringByAppendingPathComponent:@"20991231-235959.dylib"])
                             isEqualToString:@"outside-sentinel"],
                         @"final symlink directory refuses pruning and leaves outside files unchanged");
    failures += LCExpect(LCUpdaterTweakLatestBackupPath(secRoot, @"Final.dylib") == nil,
                         @"final symlink directory makes latest backup lookup fail closed");
    NSString *finalReadName = @"unexpected";
    NSData *finalReadData = LCUpdaterTweakReadLatestBackupData(secRoot, @"Final.dylib", &finalReadName);
    failures += LCExpect(finalReadData == nil && finalReadName == nil &&
                         [LCFileNamesInDirectory(outsideFinal) isEqualToSet:LCExpectedOutsideBackupNames()] &&
                         [LCReadText([outsideFinal stringByAppendingPathComponent:@"20991231-235959.dylib"])
                             isEqualToString:@"outside-sentinel"],
                         @"final symlink directory makes rollback read fail closed without touching outside files");

    NSString *linkedFileDir = [secRoot stringByAppendingPathComponent:@"LinkedFile.dylib"];
    [fm createDirectoryAtPath:linkedFileDir withIntermediateDirectories:YES attributes:nil error:nil];
    LCWriteText([linkedFileDir stringByAppendingPathComponent:@"20260101-010000.dylib"], @"inside-oldest");
    LCWriteText([linkedFileDir stringByAppendingPathComponent:@"20260101-020000.dylib"], @"inside-newer");
    NSString *outsideFileTarget = [tempRoot stringByAppendingPathComponent:@"OutsideBackupTarget.dylib"];
    LCWriteText(outsideFileTarget, @"outside-secret-bytes");
    NSString *symlinkBackupEntry = [linkedFileDir stringByAppendingPathComponent:@"20991231-235959.dylib"];
    [fm createSymbolicLinkAtPath:symlinkBackupEntry withDestinationPath:outsideFileTarget error:nil];
    failures += LCExpect(LCUpdaterTweakLatestBackupPath(secRoot, @"LinkedFile.dylib") == nil,
                         @"symlinked backup file is not returned as latest backup");
    NSString *linkedReadName = @"unexpected";
    NSData *linkedReadData = LCUpdaterTweakReadLatestBackupData(secRoot, @"LinkedFile.dylib", &linkedReadName);
    failures += LCExpect(linkedReadData == nil && linkedReadName == nil &&
                         [LCReadText(outsideFileTarget) isEqualToString:@"outside-secret-bytes"],
                         @"symlinked backup file is not read by rollback data lookup");
    BOOL prunedLinkedFile = LCUpdaterTweakPruneBackups(secRoot, @"LinkedFile.dylib", 1);
    failures += LCExpect(prunedLinkedFile &&
                         ![fm fileExistsAtPath:[linkedFileDir stringByAppendingPathComponent:@"20260101-010000.dylib"]] &&
                         [LCReadText([linkedFileDir stringByAppendingPathComponent:@"20260101-020000.dylib"])
                             isEqualToString:@"inside-newer"] &&
                         [[fm destinationOfSymbolicLinkAtPath:symlinkBackupEntry error:nil]
                             isEqualToString:outsideFileTarget] &&
                         [LCReadText(outsideFileTarget) isEqualToString:@"outside-secret-bytes"],
                         @"pruning ignores symlinked backup entry and keeps outside target intact");

    NSString *fifoDir = [secRoot stringByAppendingPathComponent:@"FifoFile.dylib"];
    [fm createDirectoryAtPath:fifoDir withIntermediateDirectories:YES attributes:nil error:nil];
    LCWriteText([fifoDir stringByAppendingPathComponent:@"20260101-010000.dylib"], @"inside-regular");
    NSString *fifoEntry = [fifoDir stringByAppendingPathComponent:@"20991231-235959.dylib"];
    BOOL madeFifo = mkfifo(fifoEntry.fileSystemRepresentation, 0600) == 0;
    NSString *fifoReadName = @"unexpected";
    NSData *fifoData = LCUpdaterTweakReadLatestBackupData(secRoot, @"FifoFile.dylib", &fifoReadName);
    failures += LCExpect(madeFifo &&
                         LCUpdaterTweakLatestBackupPath(secRoot, @"FifoFile.dylib") == nil &&
                         fifoData == nil && fifoReadName == nil,
                         @"FIFO backup entry is rejected without blocking lookup or rollback read");

    NSString *opsRealRoot = [tempRoot stringByAppendingPathComponent:@"RealBackupOpsRoot"];
    [fm createDirectoryAtPath:opsRealRoot withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *opsRootLink = [tempRoot stringByAppendingPathComponent:@"BackupOpsRootLink"];
    [fm createSymbolicLinkAtPath:opsRootLink withDestinationPath:opsRealRoot error:nil];
    NSString *rootCreated1 = nil;
    NSString *rootCreated2 = nil;
    BOOL rootCreate1 = LCUpdaterTweakCreateBackup(opsRootLink, @"LinkedRoot/Foo.dylib",
                                                  backupSource1, backupDate1, 3, &rootCreated1);
    BOOL rootCreate2 = LCUpdaterTweakCreateBackup(opsRootLink, @"LinkedRoot/Foo.dylib",
                                                  backupSource2, backupDate2, 3, &rootCreated2);
    NSString *realFooDir = [opsRealRoot stringByAppendingPathComponent:@"LinkedRoot/Foo.dylib"];
    BOOL rootWrittenInsideReal = rootCreate1 && rootCreate2 &&
        [LCReadText([realFooDir stringByAppendingPathComponent:rootCreated1])
            isEqualToString:@"backup-v1-bytes"] &&
        [LCReadText([realFooDir stringByAppendingPathComponent:rootCreated2])
            isEqualToString:@"backup-v2-bytes"];
    NSString *rootLatest = LCUpdaterTweakLatestBackupPath(opsRootLink, @"LinkedRoot/Foo.dylib");
    NSString *rootReadName = nil;
    NSData *rootReadData = LCUpdaterTweakReadLatestBackupData(opsRootLink, @"LinkedRoot/Foo.dylib",
                                                              &rootReadName);
    BOOL rootLookupOK = rootLatest.length &&
        [rootLatest.lastPathComponent isEqualToString:rootCreated2] &&
        rootReadData.length &&
        [rootReadName isEqualToString:rootCreated2] &&
        [[[NSString alloc] initWithData:rootReadData encoding:NSUTF8StringEncoding]
            isEqualToString:@"backup-v2-bytes"];
    BOOL rootPruneOK = LCUpdaterTweakPruneBackups(opsRootLink, @"LinkedRoot/Foo.dylib", 1) &&
        ![fm fileExistsAtPath:[realFooDir stringByAppendingPathComponent:rootCreated1]] &&
        [LCReadText([realFooDir stringByAppendingPathComponent:rootCreated2])
            isEqualToString:@"backup-v2-bytes"];
    failures += LCExpect(rootWrittenInsideReal && rootLookupOK && rootPruneOK,
                         @"trusted backup root symlink is canonicalized for create, lookup, read, and prune");

    // Case-only rename: registry lookup finds the case variant,
    // exact key wins, ambiguous variants never guess, and the
    // enabled/disabled conflict keys stay distinct.
    NSDictionary *registry = @{@"Foo.dylib": @1,
                               @"Bar.dylib.disabled": @2};
    failures += LCExpect(
        [LCUpdaterRegistryKeyForPath(registry, @"Foo.dylib")
            isEqualToString:@"Foo.dylib"] &&
        [LCUpdaterRegistryKeyForPath(registry, @"foo.DYLIB")
            isEqualToString:@"Foo.dylib"] &&
        [LCUpdaterRegistryKeyForPath(registry, @"bar.dylib.DISABLED")
            isEqualToString:@"Bar.dylib.disabled"] &&
        LCUpdaterRegistryKeyForPath(registry, @"Bar.dylib") == nil &&
        LCUpdaterRegistryKeyForPath(registry, @"Missing.dylib") == nil &&
        LCUpdaterRegistryKeyForPath(
            @{@"Foo.dylib": @1, @"foo.dylib": @2}, @"FOO.dylib") == nil,
        @"registry key case-only lookup");

    // Delete side (route-E r2 M3): every case/NFC variant
    // except the exact spelling is removed, ambiguous
    // double variants included, so a deleted binding cannot
    // resurrect from its variant on the next read/sync.
    {
        NSMutableDictionary *reg = [@{
            @"Foo.dylib": @1, @"foo.DYLIB": @2,
            @"Bar.dylib": @3, @"global/Foo.dylib": @4,
        } mutableCopy];
        BOOL removed = LCUpdaterDeleteRegistryPathVariants(
            reg, @"Foo.dylib");
        failures += LCExpect(
            removed && reg.count == 3 &&
            [reg[@"Foo.dylib"] isEqual:@1] &&
            reg[@"foo.DYLIB"] == nil &&
            [reg[@"Bar.dylib"] isEqual:@3] &&
            [reg[@"global/Foo.dylib"] isEqual:@4],
            @"delete variants keeps exact, drops case variant only");
        failures += LCExpect(
            !LCUpdaterDeleteRegistryPathVariants(reg, @"Foo.dylib") &&
            reg.count == 3,
            @"delete variants is a no-op once variants are gone");
        // Ambiguous pair with no exact key: both go (the
        // lookup side refuses to guess; leaving either would
        // resurrect the binding).
        NSMutableDictionary *amb = [@{
            @"Foo.dylib": @1, @"foo.dylib": @2, @"Bar.dylib": @3,
        } mutableCopy];
        failures += LCExpect(
            LCUpdaterDeleteRegistryPathVariants(amb, @"FOO.dylib") &&
            amb.count == 1 && amb[@"Bar.dylib"] != nil,
            @"delete variants removes ambiguous double variant");
        // NFC/NFD twin is a variant of the exact NFC key.
        NSMutableDictionary *nfc = [@{
            @"Caf\u00e9.dylib": @1, @"Cafe\u0301.dylib": @2,
        } mutableCopy];
        failures += LCExpect(
            LCUpdaterDeleteRegistryPathVariants(
                nfc, @"Caf\u00e9.dylib") &&
            nfc.count == 1 && nfc[@"Caf\u00e9.dylib"] != nil,
            @"delete variants removes NFC/NFD twin");
        // Unrelated keys (incl. .disabled sibling) untouched;
        // nil/empty inputs remove nothing.
        NSMutableDictionary *sib = [@{
            @"Foo.dylib": @1, @"Foo.dylib.disabled": @2,
        } mutableCopy];
        failures += LCExpect(
            !LCUpdaterDeleteRegistryPathVariants(sib, @"Foo.dylib") &&
            sib.count == 2 &&
            !LCUpdaterDeleteRegistryPathVariants(nil, @"Foo.dylib") &&
            !LCUpdaterDeleteRegistryPathVariants(sib, @"") &&
            !LCUpdaterDeleteRegistryPathVariants(sib, nil),
            @"delete variants leaves siblings, nil/empty no-op");
    }

    // Manual move root/global/UIAddOns: unique basename
    // fallback, ambiguous same-name never guesses, exact
    // path hit means no fallback needed.
    failures += LCExpect(
        [LCUpdaterRegistryUniqueBasenameKey(
            @{@"LCFloatingMenu.dylib": @1},
            @"UIAddOns/LCFloatingMenu.dylib")
            isEqualToString:@"LCFloatingMenu.dylib"] &&
        [LCUpdaterRegistryUniqueBasenameKey(
            @{@"global/Foo.dylib.disabled": @1}, @"Foo.dylib")
            isEqualToString:@"global/Foo.dylib.disabled"] &&
        LCUpdaterRegistryUniqueBasenameKey(
            @{@"Foo.dylib": @1, @"global/Foo.dylib": @2},
            @"UIAddOns/Foo.dylib") == nil &&
        LCUpdaterRegistryUniqueBasenameKey(
            @{@"UIAddOns/Foo.dylib": @1},
            @"UIAddOns/Foo.dylib") == nil &&
        LCUpdaterRegistryUniqueBasenameKey(
            @{@"Bar.dylib": @1}, @"UIAddOns/Foo.dylib") == nil,
        @"registry unique basename fallback for manual moves");

    // Orphan transfer candidates: all same-name keys
    // listed for the user to pick (never auto-claimed by
    // filename), exact-bound path yields none, dismiss
    // key stable per pair.
    failures += LCExpect(
        [LCUpdaterRegistryBasenameKeys(
            @{@"Foo.dylib": @1, @"global/Foo.dylib": @2,
              @"Bar.dylib": @3},
            @"UIAddOns/Foo.dylib")
            isEqualToArray:@[@"Foo.dylib",
                             @"global/Foo.dylib"]] &&
        LCUpdaterRegistryBasenameKeys(
            @{@"UIAddOns/Foo.dylib": @1},
            @"UIAddOns/Foo.dylib").count == 0 &&
        [LCUpdaterOrphanTransferDismissKey(
            @"Foo.dylib", @"UIAddOns/Foo.dylib")
            isEqualToString:
            LCUpdaterOrphanTransferDismissKey(
                @"foo.DYLIB", @"uiaddons/foo.dylib")] &&
        ![LCUpdaterOrphanTransferDismissKey(
            @"Foo.dylib", @"UIAddOns/Foo.dylib")
            isEqualToString:
            LCUpdaterOrphanTransferDismissKey(
                @"global/Foo.dylib", @"UIAddOns/Foo.dylib")],
        @"orphan transfer candidates and dismiss key");

    // B10: unbalanced unmark reports underflow, balanced pairs OK.
    LCUpdaterTweakBackupMarkInUse(tempRoot, @"B10.dylib");
    LCUpdaterTweakBackupMarkInUse(tempRoot, @"B10.dylib");
    failures += LCExpect(
        LCUpdaterTweakBackupUnmarkInUse(tempRoot, @"B10.dylib") &&
        LCUpdaterTweakBackupPathIsInUse(
            [tempRoot stringByAppendingPathComponent:@"B10.dylib"]) &&
        LCUpdaterTweakBackupUnmarkInUse(tempRoot, @"B10.dylib") &&
        !LCUpdaterTweakBackupUnmarkInUse(tempRoot, @"B10.dylib") &&
        !LCUpdaterTweakBackupUnmarkInUse(tempRoot, @"NeverMarked.dylib"),
        @"B10 backup in-use underflow is reported");

    // In-use matching folds case: a case-only rename does
    // not drop storage-cleanup protection.
    LCUpdaterTweakBackupMarkInUse(tempRoot, @"CaseMark.dylib");
    failures += LCExpect(
        LCUpdaterTweakBackupPathIsInUse(
            [tempRoot stringByAppendingPathComponent:
                @"casemark.DYLIB/20260101-010000.dylib"]) &&
        LCUpdaterTweakBackupUnmarkInUse(tempRoot, @"CASEMARK.dylib") &&
        !LCUpdaterTweakBackupPathIsInUse(
            [tempRoot stringByAppendingPathComponent:
                @"CaseMark.dylib"]),
        @"backup in-use matching folds case");

    // NFC/NFD twins are one file on APFS: registry lookup
    // and backup keys must fold normalization, not just case.
    failures += LCExpect(
        [LCUpdaterRegistryKeyForPath(
            @{@"Cafe\u0301.dylib": @1}, @"Caf\u00e9.dylib")
            isEqualToString:@"Cafe\u0301.dylib"] &&
        LCUpdaterRegistryKeyForPath(
            @{@"Caf\u00e9.dylib": @1, @"Cafe\u0301.dylib": @2},
            @"CAF\u00c9.dylib") == nil &&
        [LCUpdaterTweakBackupKey(@"Cafe\u0301.dylib.disabled", NO)
            isEqualToString:
                LCUpdaterTweakBackupKey(@"Caf\u00e9.dylib", NO)],
        @"registry and backup keys fold Unicode normalization");
    // Case double-key: identical values resolve, divergent
    // values refuse, own variants are not orphan candidates.
    failures += LCExpect(
        [LCUpdaterRegistryKeyForPath(
            @{@"Foo.dylib": @1, @"foo.dylib": @1}, @"FOO.dylib")
            isEqualToString:@"Foo.dylib"] &&
        LCUpdaterRegistryKeyForPath(
            @{@"Foo.dylib": @1, @"foo.dylib": @2},
            @"FOO.dylib") == nil &&
        LCUpdaterRegistryBasenameKeys(
            @{@"Foo.dylib": @1, @"foo.dylib": @2},
            @"FOO.dylib").count == 0 &&
        [LCUpdaterRegistryBasenameKeys(
            @{@"Foo.dylib": @1, @"foo.dylib": @2,
              @"App/Foo.dylib": @3},
            @"FOO.dylib")
            isEqualToArray:@[@"App/Foo.dylib"]],
        @"registry double-key resolves identical, excludes own variants");

    // Future-dated backups (clock skew) sort newer than a
    // just-created one: keep-3 prune must not delete the
    // backup that was just published.
    {
        NSString *futureRoot =
            [tempRoot stringByAppendingPathComponent:@"FutureRoot"];
        NSDate *future1 = [NSDate dateWithTimeIntervalSince1970:4102444800]; // 2100
        NSDate *future2 = [future1 dateByAddingTimeInterval:3600];
        NSDate *future3 = [future1 dateByAddingTimeInterval:7200];
        NSDate *nowDate = [NSDate dateWithTimeIntervalSince1970:1798761600]; // 2027
        NSString *createdFuture = nil;
        BOOL seeded =
            LCUpdaterTweakCreateBackup(futureRoot, @"Foo.dylib",
                backupSource1, future1, 10, &createdFuture) &&
            LCUpdaterTweakCreateBackup(futureRoot, @"Foo.dylib",
                backupSource1, future2, 10, &createdFuture) &&
            LCUpdaterTweakCreateBackup(futureRoot, @"Foo.dylib",
                backupSource1, future3, 10, &createdFuture);
        NSString *createdNow = nil;
        BOOL created = LCUpdaterTweakCreateBackup(futureRoot,
            @"Foo.dylib", backupSource2, nowDate, 3, &createdNow);
        NSString *futureDir =
            [futureRoot stringByAppendingPathComponent:@"Foo.dylib"];
        NSSet<NSString *> *names = LCFileNamesInDirectory(futureDir);
        failures += LCExpect(seeded && created && createdNow.length &&
            [names containsObject:createdNow] &&
            names.count == 3 &&
            [LCReadText([futureDir
                stringByAppendingPathComponent:createdNow])
                isEqualToString:@"backup-v2-bytes"],
            @"create-backup prune keeps just-created backup despite future-dated backups");

        // Same exemption through the publish-then-prune path:
        // an older-named file exempted explicitly survives.
        NSString *exemptName = createdNow;
        BOOL pruned = LCUpdaterTweakPruneBackupsExemptingFile(
            futureRoot, @"Foo.dylib", 2, exemptName);
        names = LCFileNamesInDirectory(futureDir);
        failures += LCExpect(pruned &&
            [names containsObject:exemptName] && names.count == 2,
            @"exempting prune keeps the just-published backup");
    }

    // Future-dated and invalid-calendar stamps never shadow
    // a real backup as latest.
    {
        NSString *stampRoot =
            [tempRoot stringByAppendingPathComponent:@"StampRoot"];
        NSString *stampDir = [stampRoot
            stringByAppendingPathComponent:@"Foo.dylib"];
        LCWriteText([stampDir stringByAppendingPathComponent:
            @"20260101-010000.dylib"], @"real");
        LCWriteText([stampDir stringByAppendingPathComponent:
            @"20991231-235959.dylib"], @"future");
        LCWriteText([stampDir stringByAppendingPathComponent:
            @"20260231-010000.dylib"], @"invalid-date");
        NSString *latestStamp =
            LCUpdaterTweakLatestBackupPath(stampRoot, @"Foo.dylib");
        failures += LCExpect(
            [latestStamp.lastPathComponent
                isEqualToString:@"20260101-010000.dylib"],
            @"future/invalid stamps do not shadow latest backup");
    }

    // Oversize backup handling (sparse files, no real IO):
    // creating from a >256MB source is refused, and reading
    // a >256MB latest backup reports damaged (name set, data
    // nil) instead of loading it whole.
    {
        NSString *bigRoot =
            [tempRoot stringByAppendingPathComponent:@"BigRoot"];
        NSString *bigSource =
            [tempRoot stringByAppendingPathComponent:@"big.dylib"];
        int bigFd = open(bigSource.fileSystemRepresentation,
                         O_WRONLY | O_CREAT | O_TRUNC, 0644);
        BOOL sparse = bigFd >= 0 &&
            ftruncate(bigFd, 257 * 1024 * 1024) == 0;
        if (bigFd >= 0) {
            close(bigFd);
        }
        NSString *bigCreated = nil;
        BOOL bigRefused = sparse &&
            !LCUpdaterTweakCreateBackup(bigRoot, @"Foo.dylib",
                bigSource, [NSDate date], 3, &bigCreated) &&
            bigCreated == nil;
        failures += LCExpect(bigRefused,
            @"backup create refuses oversize source");

        NSString *bigDir = [bigRoot
            stringByAppendingPathComponent:@"Foo.dylib"];
        [fm createDirectoryAtPath:bigDir
      withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *bigBackup = [bigDir stringByAppendingPathComponent:
            @"20260101-010000.dylib"];
        int backupFd = open(bigBackup.fileSystemRepresentation,
                            O_WRONLY | O_CREAT | O_TRUNC, 0644);
        sparse = backupFd >= 0 &&
            ftruncate(backupFd, 257 * 1024 * 1024) == 0;
        if (backupFd >= 0) {
            close(backupFd);
        }
        NSString *bigReadName = nil;
        NSData *bigData = sparse
            ? LCUpdaterTweakReadLatestBackupData(bigRoot,
                  @"Foo.dylib", &bigReadName)
            : nil;
        failures += LCExpect(sparse && bigData == nil &&
            [bigReadName isEqualToString:@"20260101-010000.dylib"],
            @"oversize latest backup reads as damaged, not whole");
    }

    // URL identity: a trailing slash inside the query is
    // data, not path spelling — ?a=b/ and ?a=b differ,
    // while a trailing path slash still folds.
    {
        LCUpdaterTweakSource *q1 = LCMakeSource(
            @"direct", nil, @"https://example.com/Foo.dylib?a=b/", nil);
        LCUpdaterTweakSource *q2 = LCMakeSource(
            @"direct", nil, @"https://example.com/Foo.dylib?a=b", nil);
        LCUpdaterTweakSource *p1 = LCMakeSource(
            @"direct", nil, @"https://example.com/Foo.dylib/", nil);
        LCUpdaterTweakSource *p2 = LCMakeSource(
            @"direct", nil, @"https://example.com/Foo.dylib", nil);
        failures += LCExpect(
            ![q1.identityFingerprint
                isEqualToString:q2.identityFingerprint] &&
            [p1.identityFingerprint
                isEqualToString:p2.identityFingerprint],
            @"query trailing slash is identity, path slash folds");
    }

    // Prune: future-dated backups are deleted before real
    // ones and do not consume keepCount slots.
    {
        NSString *pruneRoot =
            [tempRoot stringByAppendingPathComponent:@"PruneRoot"];
        NSString *pruneDir = [pruneRoot
            stringByAppendingPathComponent:@"Foo.dylib"];
        LCWriteText([pruneDir stringByAppendingPathComponent:
            @"20260101-010000.dylib"], @"old-real");
        LCWriteText([pruneDir stringByAppendingPathComponent:
            @"20260201-010000.dylib"], @"new-real");
        LCWriteText([pruneDir stringByAppendingPathComponent:
            @"20990101-010000.dylib"], @"future");
        BOOL pruned = LCUpdaterTweakPruneBackups(
            pruneRoot, @"Foo.dylib", 2);
        NSSet<NSString *> *names = LCFileNamesInDirectory(pruneDir);
        failures += LCExpect(pruned && names.count == 2 &&
            [names containsObject:@"20260101-010000.dylib"] &&
            [names containsObject:@"20260201-010000.dylib"],
            @"prune deletes future-dated before real backups");
    }

    // Latest backup: a future-dated symlink must fail
    // closed (no latest), not skip to the older real
    // backup past the symlink check.
    {
        NSString *linkRoot =
            [tempRoot stringByAppendingPathComponent:@"LinkRoot"];
        NSString *linkDir = [linkRoot
            stringByAppendingPathComponent:@"Foo.dylib"];
        LCWriteText([linkDir stringByAppendingPathComponent:
            @"20260101-010000.dylib"], @"real");
        [fm createSymbolicLinkAtPath:
                [linkDir stringByAppendingPathComponent:
                    @"20990101-010000.dylib"]
                 withDestinationPath:
                     [linkDir stringByAppendingPathComponent:
                         @"20260101-010000.dylib"]
                               error:nil];
        failures += LCExpect(
            LCUpdaterTweakLatestBackupPath(linkRoot, @"Foo.dylib")
                == nil,
            @"future-dated symlink latest fails closed");
    }

    [fm removeItemAtPath:tempRoot error:nil];
    return failures == 0 ? 0 : 1;
}
