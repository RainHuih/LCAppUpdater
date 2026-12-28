// LCAppUpdater — pre-update backup and rollback eligibility policy.
// See the header for the protection semantics. Foundation only.

#import "LCUpdaterRollbackPolicy.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterVersionOrder.h"
#import <math.h>

NSString * const LCUpdaterPreUpdateBackupIndexKey = @"preUpdateBackup";
NSString * const LCUpdaterPreUpdateBackupForVersionIndexKey =
    @"preUpdateBackupForVersion";
NSString * const LCUpdaterPreUpdateBackupSinceIndexKey =
    @"preUpdateBackupSince";
NSString * const LCUpdaterPreUpdateBackupHandoffDateIndexKey =
    @"preUpdateBackupHandoffDate";
NSString * const LCUpdaterPreUpdateBackupUpdateFileIndexKey =
    @"preUpdateBackupUpdateFile";
NSString * const LCUpdaterPreUpdateBackupDesignationsIndexKey =
    @"preUpdateBackupDesignations";
NSString * const LCUpdaterPreUpdateBackupForBuildIndexKey =
    @"preUpdateBackupForBuild";
NSString * const LCUpdaterLegacyBackupDesignationToken =
    @"legacy-backup";
NSString * const LCUpdaterPreUpdateBackupDeletePendingIndexKey =
    @"preUpdateBackupDeletePending";

static NSString *LCUpdaterArchiveIdentityTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

NSString *LCUpdaterEffectiveArchiveBundleIdentifier(
    NSString *actualBundleIdentifier,
    NSString *declaredBundleIdentifier) {
    return LCUpdaterArchiveIdentityTrimmed(actualBundleIdentifier) ?:
        LCUpdaterArchiveIdentityTrimmed(declaredBundleIdentifier);
}

BOOL LCUpdaterArchiveActualIdentityNeedsRead(
    NSString *actualBundleIdentifier,
    NSString *actualVersion) {
    return !LCUpdaterArchiveIdentityTrimmed(actualBundleIdentifier) ||
        !LCUpdaterArchiveIdentityTrimmed(actualVersion);
}

NSDictionary<NSString *, NSString *> *
LCUpdaterArchiveActualIdentityBackfillFields(
    NSString *recordedBundleIdentifier,
    NSString *recordedVersion,
    NSString *readBundleIdentifier,
    NSString *readVersion,
    NSString *readBuild) {
    NSString *readBundle =
        LCUpdaterArchiveIdentityTrimmed(readBundleIdentifier);
    NSString *readCleanVersion =
        LCUpdaterArchiveIdentityTrimmed(readVersion);
    NSString *readCleanBuild =
        LCUpdaterArchiveIdentityTrimmed(readBuild);
    NSMutableDictionary<NSString *, NSString *> *fields =
        [NSMutableDictionary dictionary];
    if (readBundle && readCleanVersion) {
        // Complete read: the package is authoritative, even
        // over a partially recorded identity that disagrees.
        fields[@"actualBundleIdentifier"] = readBundle;
        fields[@"actualVersion"] = readCleanVersion;
        if (readCleanBuild) {
            fields[@"actualBuild"] = readCleanBuild;
        }
        return [fields copy];
    }
    if (readBundle &&
        !LCUpdaterArchiveIdentityTrimmed(recordedBundleIdentifier)) {
        fields[@"actualBundleIdentifier"] = readBundle;
    }
    if (readCleanVersion &&
        !LCUpdaterArchiveIdentityTrimmed(recordedVersion)) {
        fields[@"actualVersion"] = readCleanVersion;
        if (readCleanBuild) {
            fields[@"actualBuild"] = readCleanBuild;
        }
    }
    return [fields copy];
}

BOOL LCUpdaterHandoffAutoDeleteBlockedByBackup(
    BOOL backupDesignationPending) {
    return backupDesignationPending;
}

BOOL LCUpdaterBackupDeleteBlockedByHandoff(
    BOOL handoffPendingUnfinished) {
    return handoffPendingUnfinished;
}

LCUpdaterBackupReleaseRetention
LCUpdaterBackupReleaseRetentionAction(NSUInteger keepCount,
                                      BOOL deletePending,
                                      BOOL designationPending,
                                      BOOL handoffBlocksDelete) {
    if (designationPending) {
        return LCUpdaterBackupReleaseRetentionKeepProtected;
    }
    if (deletePending && keepCount == 0) {
        return handoffBlocksDelete
            ? LCUpdaterBackupReleaseRetentionDeleteDeferred
            : LCUpdaterBackupReleaseRetentionDelete;
    }
    return LCUpdaterBackupReleaseRetentionPrune;
}

LCUpdaterStaleBackupIndexAction
LCUpdaterStaleBackupIndexActionFor(BOOL backupFileExists,
                                   BOOL designationPending) {
    if (!designationPending) {
        return LCUpdaterStaleBackupIndexIgnore;
    }
    return backupFileExists
        ? LCUpdaterStaleBackupIndexProtect
        : LCUpdaterStaleBackupIndexDropEntry;
}

LCUpdaterPostDownloadBackupAction
LCUpdaterPostDownloadBackupActionFor(BOOL hasInstalledVersion,
                                     BOOL actualReplacesInstalled,
                                     BOOL backupHeld,
                                     BOOL backupSpeculative) {
    if (!hasInstalledVersion) {
        return LCUpdaterPostDownloadBackupNone;
    }
    if (actualReplacesInstalled) {
        if (backupHeld && backupSpeculative) {
            return LCUpdaterPostDownloadBackupKeepSpeculative;
        }
        return backupHeld
            ? LCUpdaterPostDownloadBackupNone
            : LCUpdaterPostDownloadBackupPrepare;
    }
    return (backupHeld && backupSpeculative)
        ? LCUpdaterPostDownloadBackupReleaseSpeculative
        : LCUpdaterPostDownloadBackupNone;
}


void LCUpdaterSplitArchiveVersion(NSString *version,
                                  NSString **outCleanVersion,
                                  NSString **outBuildVersion) {
    if (outCleanVersion) { *outCleanVersion = nil; }
    if (outBuildVersion) { *outBuildVersion = nil; }
    if (![version isKindOfClass:[NSString class]]) {
        return;
    }
    NSString *trimmed = [version stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *clean = trimmed;
    NSString *build = nil;
    // Archive versions carry the build as a trailing " (build)"
    // (LCUpdaterArchiveVersionForSourceVersion). Only a final
    // parenthesised group with no nested parens/space inside is a
    // build; anything else is part of the version as written.
    if ([trimmed hasSuffix:@")"]) {
        NSRange open = [trimmed rangeOfString:@" ("
                                      options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location > 0) {
            NSString *inner = [trimmed substringWithRange:
                NSMakeRange(open.location + 2,
                            trimmed.length - open.location - 3)];
            NSString *innerTrimmed = [inner
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]];
            if (innerTrimmed.length &&
                [innerTrimmed rangeOfCharacterFromSet:
                    [NSCharacterSet characterSetWithCharactersInString:
                        @"() \t"]].location == NSNotFound) {
                clean = [trimmed substringToIndex:open.location];
                build = innerTrimmed;
            }
        }
    }
    if (outCleanVersion) { *outCleanVersion = clean; }
    if (outBuildVersion) { *outBuildVersion = build; }
}

@implementation LCUpdaterRollbackArchiveCandidate
+ (instancetype)candidateWithPath:(NSString *)path
                 bundleIdentifier:(NSString *)bundleIdentifier
                          version:(NSString *)version
                     modifiedDate:(NSDate *)modifiedDate
                             size:(int64_t)size {
    return [self candidateWithPath:path
                  bundleIdentifier:bundleIdentifier
                           version:version
                      buildVersion:nil
                      modifiedDate:modifiedDate
                              size:size];
}
+ (instancetype)candidateWithPath:(NSString *)path
                 bundleIdentifier:(NSString *)bundleIdentifier
                          version:(NSString *)version
                     buildVersion:(NSString *)buildVersion
                     modifiedDate:(NSDate *)modifiedDate
                             size:(int64_t)size {
    LCUpdaterRollbackArchiveCandidate *candidate =
        [[LCUpdaterRollbackArchiveCandidate alloc] init];
    NSString *clean = nil;
    NSString *suffixBuild = nil;
    LCUpdaterSplitArchiveVersion(version, &clean, &suffixBuild);
    candidate.path = path ?: @"";
    candidate.bundleIdentifier = bundleIdentifier;
    candidate.version = clean ?: @"";
    NSString *explicitBuild = [buildVersion
        isKindOfClass:[NSString class]]
        ? [buildVersion stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    candidate.buildVersion =
        explicitBuild.length ? explicitBuild : suffixBuild;
    candidate.modifiedDate = modifiedDate;
    candidate.size = size;
    return candidate;
}
@end

static NSString *LCUpdaterRollbackTrimmed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return @"";
    }
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static BOOL LCUpdaterRollbackBundleMatches(NSString *candidateBundle,
                                           NSString *bundleIdentifier) {
    NSString *wanted = LCUpdaterRollbackTrimmed(bundleIdentifier);
    NSString *actual = LCUpdaterRollbackTrimmed(candidateBundle);
    return wanted.length > 0 && actual.length > 0 &&
        [actual caseInsensitiveCompare:wanted] == NSOrderedSame;
}

/// Identity of a candidate path for exclusion/dedupe:
/// standardized (., .., duplicate slashes, trailing slash),
/// symlinks resolved (/var vs /private/var, a symlink to the
/// file being installed), case-folded (the app container is
/// case-insensitive). Standardizing alone left symlink
/// spellings of the excluded file eligible as its own backup.
static NSString *LCUpdaterRollbackPathKey(NSString *path) {
    return path.stringByStandardizingPath
        .stringByResolvingSymlinksInPath
        .precomposedStringWithCanonicalMapping.lowercaseString;
}

/// Newest-first ordering shared by both selections; the path tie
/// break keeps duplicate copies deterministic.
/// Consistent newest-first comparator: equal date+path is
/// Same both ways (the old IsNewer-only form returned
/// Descending in both directions for duplicates, which
/// sortUsingComparator: does not tolerate).
static NSComparisonResult LCUpdaterRollbackNewestFirst(
    LCUpdaterRollbackArchiveCandidate *a,
    LCUpdaterRollbackArchiveCandidate *b) {
    if (a == b) {
        return NSOrderedSame;
    }
    NSDate *dateA = a.modifiedDate ?: [NSDate distantPast];
    NSDate *dateB = b.modifiedDate ?: [NSDate distantPast];
    NSComparisonResult order = [dateB compare:dateA];
    if (order != NSOrderedSame) {
        return order;
    }
    return [b.path compare:a.path];
}

/// Drop later duplicates of one path, keeping the first
/// (best-ranked) occurrence. Callers sort first: deduping
/// before sorting kept whichever metadata copy came first
/// in scan order, not the newest/highest.
static NSArray<LCUpdaterRollbackArchiveCandidate *> *
LCUpdaterRollbackDedupedByPath(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates) {
    NSMutableArray<LCUpdaterRollbackArchiveCandidate *> *result =
        [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (LCUpdaterRollbackArchiveCandidate *candidate in candidates) {
        NSString *key = LCUpdaterRollbackPathKey(candidate.path);
        if ([seen containsObject:key]) {
            continue;
        }
        [seen addObject:key];
        [result addObject:candidate];
    }
    return [result copy];
}

BOOL LCUpdaterInstallReplacesInstalledVersionBuild(
    NSString *currentVersion, NSString *currentBuild,
    NSString *targetVersion, NSString *targetBuild) {
    NSString *currentClean = nil;
    NSString *currentSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(currentVersion, &currentClean,
                                 &currentSuffixBuild);
    NSString *targetClean = nil;
    NSString *targetSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(targetVersion, &targetClean,
                                 &targetSuffixBuild);
    if (!currentClean.length || !targetClean.length) {
        return NO;
    }
    NSString *effectiveCurrentBuild =
        LCUpdaterRollbackTrimmed(currentBuild).length
            ? LCUpdaterRollbackTrimmed(currentBuild)
            : currentSuffixBuild;
    NSString *effectiveTargetBuild =
        LCUpdaterRollbackTrimmed(targetBuild).length
            ? LCUpdaterRollbackTrimmed(targetBuild)
            : targetSuffixBuild;
    return !LCUpdaterVersionMatchesInstalled(
        targetClean, effectiveTargetBuild,
        currentClean, effectiveCurrentBuild);
}

BOOL LCUpdaterInstallReplacesInstalledVersion(NSString *currentVersion,
                                              NSString *targetVersion) {
    return LCUpdaterInstallReplacesInstalledVersionBuild(
        currentVersion, nil, targetVersion, nil);
}

NSArray<LCUpdaterRollbackArchiveCandidate *> *
LCUpdaterOrderedPreUpdateBackupCandidates(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *currentVersion,
    NSString *currentBuild,
    NSString *excludingPath) {
    NSString *currentClean = nil;
    NSString *currentSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(currentVersion, &currentClean,
                                 &currentSuffixBuild);
    if (!currentClean.length) {
        return @[];
    }
    NSString *wantedBuild =
        LCUpdaterRollbackTrimmed(currentBuild).length
            ? LCUpdaterRollbackTrimmed(currentBuild)
            : currentSuffixBuild;
    NSMutableArray<LCUpdaterRollbackArchiveCandidate *> *exactBuild =
        [NSMutableArray array];
    NSMutableArray<LCUpdaterRollbackArchiveCandidate *> *unknownBuild =
        [NSMutableArray array];
    for (LCUpdaterRollbackArchiveCandidate *candidate in candidates ?: @[]) {
        if (candidate.path.length == 0 || candidate.size <= 0 ||
            !LCUpdaterRollbackBundleMatches(candidate.bundleIdentifier,
                                            bundleIdentifier) ||
            !LCUpdaterVersionMatchesInstalled(candidate.version, nil,
                                              currentClean, nil)) {
            continue;
        }
        if (excludingPath.length &&
            [LCUpdaterRollbackPathKey(candidate.path)
                isEqualToString:
                    LCUpdaterRollbackPathKey(excludingPath)]) {
            continue;
        }
        NSString *candidateBuild =
            LCUpdaterRollbackTrimmed(candidate.buildVersion);
        if (wantedBuild.length && candidateBuild.length &&
            ![candidateBuild isEqualToString:wantedBuild]) {
            // Same version, different build: not a copy of the
            // installed build, so it cannot restore it.
            continue;
        }
        if (wantedBuild.length &&
            [candidateBuild isEqualToString:wantedBuild]) {
            [exactBuild addObject:candidate];
        } else {
            [unknownBuild addObject:candidate];
        }
    }
    // Newest first within each preference tier.
    [exactBuild sortUsingComparator:
        ^NSComparisonResult(LCUpdaterRollbackArchiveCandidate *a,
                            LCUpdaterRollbackArchiveCandidate *b) {
            return LCUpdaterRollbackNewestFirst(a, b);
        }];
    [unknownBuild sortUsingComparator:
        ^NSComparisonResult(LCUpdaterRollbackArchiveCandidate *a,
                            LCUpdaterRollbackArchiveCandidate *b) {
            return LCUpdaterRollbackNewestFirst(a, b);
        }];
    [exactBuild addObjectsFromArray:unknownBuild];
    // One entry per file: exact-build copy of a path beats
    // its unknown-build duplicate, newest beats older.
    return LCUpdaterRollbackDedupedByPath(exactBuild);
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectPreUpdateBackupWithBuild(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *currentVersion,
    NSString *currentBuild,
    NSString *excludingPath) {
    return LCUpdaterOrderedPreUpdateBackupCandidates(
        candidates, bundleIdentifier, currentVersion, currentBuild,
        excludingPath).firstObject;
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectPreUpdateBackup(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *currentVersion,
    NSString *excludingPath) {
    return LCUpdaterSelectPreUpdateBackupWithBuild(
        candidates, bundleIdentifier, currentVersion, nil,
        excludingPath);
}

BOOL LCUpdaterArchiveVersionBuildIsRollback(NSString *version,
                                            NSString *buildVersion,
                                            NSString *installedVersion,
                                            NSString *installedBuild) {
    NSString *clean = nil;
    NSString *suffixBuild = nil;
    LCUpdaterSplitArchiveVersion(version, &clean, &suffixBuild);
    NSString *installedClean = nil;
    NSString *installedSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(installedVersion, &installedClean,
                                 &installedSuffixBuild);
    if (!clean.length || !installedClean.length ||
        !LCUpdaterVersionsAreComparable(clean, installedClean)) {
        return NO;
    }
    NSString *effectiveBuild =
        LCUpdaterRollbackTrimmed(buildVersion).length
            ? LCUpdaterRollbackTrimmed(buildVersion) : suffixBuild;
    NSString *effectiveInstalledBuild =
        LCUpdaterRollbackTrimmed(installedBuild).length
            ? LCUpdaterRollbackTrimmed(installedBuild)
            : installedSuffixBuild;
    NSComparisonResult cleanOrder = LCUpdaterVersionCompare(
        clean, nil, installedClean, nil);
    if (cleanOrder != NSOrderedSame) {
        return cleanOrder == NSOrderedAscending;
    }
    // Same clean version: only a known, strictly older build is a
    // rollback. Unknown builds cannot prove it.
    if (!effectiveBuild.length || !effectiveInstalledBuild.length) {
        return NO;
    }
    return LCUpdaterVersionCompare(clean, effectiveBuild,
                                   installedClean,
                                   effectiveInstalledBuild) ==
        NSOrderedAscending;
}

BOOL LCUpdaterArchiveVersionIsRollback(NSString *version,
                                       NSString *installedVersion) {
    return LCUpdaterArchiveVersionBuildIsRollback(
        version, nil, installedVersion, nil);
}

NSArray<LCUpdaterRollbackArchiveCandidate *> *
LCUpdaterOrderedRollbackCandidates(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *installedVersion,
    NSString *installedBuild) {
    NSMutableArray<LCUpdaterRollbackArchiveCandidate *> *eligible =
        [NSMutableArray array];
    for (LCUpdaterRollbackArchiveCandidate *candidate in candidates ?: @[]) {
        if (candidate.path.length == 0 || candidate.size <= 0 ||
            !LCUpdaterRollbackBundleMatches(candidate.bundleIdentifier,
                                            bundleIdentifier) ||
            !LCUpdaterArchiveVersionBuildIsRollback(
                candidate.version, candidate.buildVersion,
                installedVersion, installedBuild)) {
            continue;
        }
        [eligible addObject:candidate];
    }
    [eligible sortUsingComparator:
        ^NSComparisonResult(LCUpdaterRollbackArchiveCandidate *a,
                            LCUpdaterRollbackArchiveCandidate *b) {
            if (a == b) {
                return NSOrderedSame;
            }
            NSComparisonResult order = LCUpdaterVersionCompare(
                a.version, a.buildVersion, b.version, b.buildVersion);
            if (order != NSOrderedSame) {
                // Highest older version first.
                return order == NSOrderedDescending
                    ? NSOrderedAscending : NSOrderedDescending;
            }
            return LCUpdaterRollbackNewestFirst(a, b);
        }];
    return LCUpdaterRollbackDedupedByPath(eligible);
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectRollbackArchiveWithBuild(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *installedVersion,
    NSString *installedBuild) {
    return LCUpdaterOrderedRollbackCandidates(
        candidates, bundleIdentifier, installedVersion,
        installedBuild).firstObject;
}

LCUpdaterRollbackArchiveCandidate *LCUpdaterSelectRollbackArchive(
    NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates,
    NSString *bundleIdentifier,
    NSString *installedVersion) {
    return LCUpdaterSelectRollbackArchiveWithBuild(
        candidates, bundleIdentifier, installedVersion, nil);
}

BOOL LCUpdaterPreUpdateBackupProtectionFromIndexEntryEx(
    NSDictionary *entry,
    NSString **outForVersion,
    NSString **outForBuild,
    NSDate **outDesignatedSince,
    NSDate **outHandoffDate,
    NSString **outUpdateFile,
    NSArray<NSString *> **outDesignations) {
    if (outForVersion) { *outForVersion = nil; }
    if (outForBuild) { *outForBuild = nil; }
    if (outDesignations) { *outDesignations = @[]; }
    if (outDesignatedSince) { *outDesignatedSince = nil; }
    if (outHandoffDate) { *outHandoffDate = nil; }
    if (outUpdateFile) { *outUpdateFile = nil; }
    if (![entry isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    id flag = entry[LCUpdaterPreUpdateBackupIndexKey];
    if (![flag isKindOfClass:[NSNumber class]] ||
        ![(NSNumber *)flag boolValue]) {
        return NO;
    }
    if (outForVersion) {
        id value = entry[LCUpdaterPreUpdateBackupForVersionIndexKey];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0) {
            *outForVersion = value;
        }
    }
    if (outDesignatedSince) {
        id value = entry[LCUpdaterPreUpdateBackupSinceIndexKey];
        if ([value isKindOfClass:[NSNumber class]]) {
            double seconds = [(NSNumber *)value doubleValue];
            if (isfinite(seconds) && seconds > 0) {
                *outDesignatedSince =
                    [NSDate dateWithTimeIntervalSince1970:seconds];
            }
        }
    }
    if (outHandoffDate) {
        id value = entry[LCUpdaterPreUpdateBackupHandoffDateIndexKey];
        if ([value isKindOfClass:[NSNumber class]]) {
            double seconds = [(NSNumber *)value doubleValue];
            if (isfinite(seconds) && seconds > 0) {
                *outHandoffDate =
                    [NSDate dateWithTimeIntervalSince1970:seconds];
            }
        }
    }
    if (outUpdateFile) {
        id value = entry[LCUpdaterPreUpdateBackupUpdateFileIndexKey];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0 &&
            [(NSString *)value rangeOfString:@"/"].location ==
                NSNotFound) {
            *outUpdateFile = value;
        }
    }
    if (outForBuild) {
        id value = entry[LCUpdaterPreUpdateBackupForBuildIndexKey];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0) {
            *outForBuild = value;
        }
    }
    if (outDesignations) {
        id value = entry[LCUpdaterPreUpdateBackupDesignationsIndexKey];
        if ([value isKindOfClass:[NSArray class]]) {
            NSMutableArray<NSString *> *tokens = [NSMutableArray array];
            NSUInteger scanned = 0;
            for (id element in (NSArray *)value) {
                if (++scanned > 512) {
                    break; // tampered index: bound the scan
                }
                // Records persist as dictionaries; legacy entries
                // are bare token strings.
                id token = [element isKindOfClass:[NSDictionary class]]
                    ? ((NSDictionary *)element)[@"token"] : element;
                if ([token isKindOfClass:[NSString class]] &&
                    [(NSString *)token length] > 0 &&
                    [(NSString *)token length] <= 128 &&
                    ![tokens containsObject:token]) {
                    [tokens addObject:token];
                }
                if (tokens.count >= 64) {
                    break;
                }
            }
            *outDesignations = [tokens copy];
        }
    }
    return YES;
}

BOOL LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
    NSDictionary *entry,
    NSString **outForVersion,
    NSDate **outDesignatedSince,
    NSDate **outHandoffDate,
    NSString **outUpdateFile) {
    return LCUpdaterPreUpdateBackupProtectionFromIndexEntryEx(
        entry, outForVersion, NULL, outDesignatedSince,
        outHandoffDate, outUpdateFile, NULL);
}

LCUpdaterBackupRetentionAction
LCUpdaterBackupRetentionActionAfterInstall(NSUInteger keepCount,
                                           BOOL installConfirmedSucceeded,
                                           BOOL attributionAmbiguous) {
    if (!installConfirmedSucceeded || attributionAmbiguous) {
        return LCUpdaterBackupRetentionKeepProtected;
    }
    return keepCount == 0
        ? LCUpdaterBackupRetentionDeleteAfterConfirm
        : LCUpdaterBackupRetentionReleaseToPruning;
}

BOOL LCUpdaterPreUpdateBackupDesignationExpired(NSDate *designatedSince,
                                                NSDate *handoffDate,
                                                NSDate *now) {
    if (!now) {
        return NO;
    }
    // Future start timestamps (clock skew / restored backup)
    // clamp to now: age 0, not expired outright. But the
    // clamp is stateless — re-clamping on every check keeps
    // a far-future record at age 0 until the clock reaches
    // it, so the backup would never expire. Futurity beyond
    // the protection window itself is corrupt, not skew,
    // and expires at once; skew inside the window still
    // expires one window after the recorded start.
    BOOL (^expired)(NSDate *, NSTimeInterval) =
        ^BOOL(NSDate *start, NSTimeInterval window) {
            NSTimeInterval futurity =
                [start timeIntervalSinceDate:now];
            if (futurity > window) {
                return YES;
            }
            NSDate *clamped = futurity > 0 ? now : start;
            return [now timeIntervalSinceDate:clamped] > window;
        };
    if (handoffDate) {
        // Handed-off but never confirmed (cancelled / signing
        // failed / abandoned): protection cannot be forever.
        return expired(handoffDate, 7 * 24 * 60 * 60);
    }
    if (!designatedSince) {
        // Our own designations always record the time; a flag
        // without one is malformed and must not protect forever.
        return YES;
    }
    return expired(designatedSince, 24 * 60 * 60);
}


#pragma mark - Token-aware designation records

static NSDate *LCUpdaterBackupDateFromValue(id value) {
    if (![value isKindOfClass:[NSNumber class]]) {
        return nil;
    }
    double seconds = [(NSNumber *)value doubleValue];
    if (!isfinite(seconds) || seconds <= 0) {
        return nil;
    }
    return [NSDate dateWithTimeIntervalSince1970:seconds];
}

static NSString *LCUpdaterBackupStringFromValue(id value,
                                                BOOL fileNameOnly) {
    if (![value isKindOfClass:[NSString class]] ||
        [(NSString *)value length] == 0 ||
        [(NSString *)value length] > 512 ||
        (fileNameOnly &&
         [(NSString *)value rangeOfString:@"/"].location !=
             NSNotFound)) {
        return nil;
    }
    return value;
}

@implementation LCUpdaterBackupDesignation
+ (instancetype)designationWithToken:(NSString *)token
                     designatedSince:(NSDate *)designatedSince
                          forVersion:(NSString *)forVersion
                            forBuild:(NSString *)forBuild {
    LCUpdaterBackupDesignation *designation =
        [[LCUpdaterBackupDesignation alloc] init];
    designation.token = token ?: @"";
    designation.designatedSince = designatedSince;
    designation.forVersion = forVersion.length ? forVersion : nil;
    designation.forBuild = forBuild.length ? forBuild : nil;
    return designation;
}
- (NSDictionary *)dictionaryValue {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    dict[@"token"] = self.token ?: @"";
    if (self.designatedSince) {
        dict[@"since"] =
            @(self.designatedSince.timeIntervalSince1970);
    }
    if (self.handoffDate) {
        dict[@"handoff"] =
            @(self.handoffDate.timeIntervalSince1970);
    }
    if (self.updateFile.length) {
        dict[@"updateFile"] = self.updateFile;
    }
    if (self.forVersion.length) {
        dict[@"forVersion"] = self.forVersion;
    }
    if (self.forBuild.length) {
        dict[@"forBuild"] = self.forBuild;
    }
    if (self.actualTarget) {
        dict[@"actualTarget"] = @YES;
    }
    return [dict copy];
}
@end

BOOL LCUpdaterBackupDesignationMigrateLegacyTarget(
    LCUpdaterBackupDesignation *record,
    NSString *actualVersion,
    NSString *actualBuild) {
    NSString *trimmedVersion =
        LCUpdaterArchiveIdentityTrimmed(actualVersion);
    if (!record || record.actualTarget || !trimmedVersion) {
        return NO;
    }
    record.forVersion = trimmedVersion;
    record.forBuild =
        [actualBuild isKindOfClass:[NSString class]] &&
            actualBuild.length > 0
        ? actualBuild : nil;
    record.actualTarget = YES;
    return YES;
}

NSArray<LCUpdaterBackupDesignation *> *
LCUpdaterBackupDesignationsFromIndexEntry(NSDictionary *entry) {
    NSString *sharedForVersion = nil;
    NSString *sharedForBuild = nil;
    NSDate *sharedSince = nil;
    NSDate *sharedHandoff = nil;
    NSString *sharedUpdateFile = nil;
    if (!LCUpdaterPreUpdateBackupProtectionFromIndexEntryEx(
            entry, &sharedForVersion, &sharedForBuild, &sharedSince,
            &sharedHandoff, &sharedUpdateFile, NULL)) {
        return @[];
    }
    id value = entry[LCUpdaterPreUpdateBackupDesignationsIndexKey];
    if (![value isKindOfClass:[NSArray class]]) {
        return @[];
    }
    NSMutableArray<LCUpdaterBackupDesignation *> *records =
        [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    BOOL legacyHandoffAttributed = NO;
    NSUInteger scanned = 0;
    for (id element in (NSArray *)value) {
        if (++scanned > 512) {
            break; // tampered index: bound the scan
        }
        LCUpdaterBackupDesignation *record = nil;
        if ([element isKindOfClass:[NSDictionary class]]) {
            NSDictionary *dict = (NSDictionary *)element;
            NSString *token =
                LCUpdaterBackupStringFromValue(dict[@"token"], NO);
            if (!token || token.length > 128) {
                continue;
            }
            record = [LCUpdaterBackupDesignation
                designationWithToken:token
                     designatedSince:LCUpdaterBackupDateFromValue(
                                         dict[@"since"])
                          forVersion:LCUpdaterBackupStringFromValue(
                                         dict[@"forVersion"], NO)
                            forBuild:LCUpdaterBackupStringFromValue(
                                         dict[@"forBuild"], NO)];
            record.actualTarget =
                LCUpdaterPersistedBoolIsTrue(dict[@"actualTarget"]);
            record.handoffDate =
                LCUpdaterBackupDateFromValue(dict[@"handoff"]);
            record.updateFile =
                LCUpdaterBackupStringFromValue(dict[@"updateFile"],
                                               YES);
            if (!record.handoffDate) {
                record.updateFile = nil;
            }
        } else if ([element isKindOfClass:[NSString class]] &&
                   [(NSString *)element length] > 0 &&
                   [(NSString *)element length] <= 128) {
            // Legacy bare token: the shared fields are all that
            // was recorded. The shared handoff belongs to one
            // flow only, so attribute it to the first legacy
            // token; the rest stay unhanded (releasable and
            // expirable on their own) instead of every token
            // awaiting a confirmation that is not theirs.
            record = [LCUpdaterBackupDesignation
                designationWithToken:(NSString *)element
                     designatedSince:sharedSince
                          forVersion:sharedForVersion
                            forBuild:sharedForBuild];
            if (sharedHandoff && !legacyHandoffAttributed) {
                record.handoffDate = sharedHandoff;
                record.updateFile = sharedUpdateFile;
                legacyHandoffAttributed = YES;
            }
        }
        if (!record || [seen containsObject:record.token]) {
            continue;
        }
        [seen addObject:record.token];
        [records addObject:record];
        if (records.count >= 64) {
            break;
        }
    }
    return [records copy];
}

NSArray<LCUpdaterBackupDesignation *> *
LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
    NSDictionary *entry) {
    NSArray<LCUpdaterBackupDesignation *> *records =
        LCUpdaterBackupDesignationsFromIndexEntry(entry);
    if (records.count) {
        return records;
    }
    NSString *forVersion = nil;
    NSString *forBuild = nil;
    NSDate *since = nil;
    NSDate *handoffDate = nil;
    NSString *updateFile = nil;
    if (!LCUpdaterPreUpdateBackupProtectionFromIndexEntryEx(
            entry, &forVersion, &forBuild, &since, &handoffDate,
            &updateFile, NULL)) {
        return @[];
    }
    LCUpdaterBackupDesignation *legacy =
        [LCUpdaterBackupDesignation
            designationWithToken:
                LCUpdaterLegacyBackupDesignationToken
                 designatedSince:since
                      forVersion:forVersion
                        forBuild:forBuild];
    legacy.handoffDate = handoffDate;
    legacy.updateFile = updateFile;
    return @[legacy];
}

NSArray<NSString *> *LCUpdaterBackupProtectionIndexKeys(void) {
    return @[
        LCUpdaterPreUpdateBackupIndexKey,
        LCUpdaterPreUpdateBackupForVersionIndexKey,
        LCUpdaterPreUpdateBackupSinceIndexKey,
        LCUpdaterPreUpdateBackupHandoffDateIndexKey,
        LCUpdaterPreUpdateBackupUpdateFileIndexKey,
        LCUpdaterPreUpdateBackupDesignationsIndexKey,
        LCUpdaterPreUpdateBackupForBuildIndexKey,
    ];
}

NSDictionary<NSString *, id> *
LCUpdaterBackupIndexFieldsForDesignations(
    NSArray<LCUpdaterBackupDesignation *> *designations) {
    if (!designations.count) {
        return @{};
    }
    // Same 64-record bound the reader enforces, deduped by
    // token, applied before mirror selection so the shared
    // fields never mirror a record that was not stored.
    NSMutableArray<LCUpdaterBackupDesignation *> *kept =
        [NSMutableArray array];
    NSMutableSet<NSString *> *keptTokens = [NSMutableSet set];
    for (LCUpdaterBackupDesignation *record in designations) {
        if (kept.count >= 64 ||
            (record.token.length &&
             [keptTokens containsObject:record.token])) {
            continue;
        }
        if (record.token.length) {
            [keptTokens addObject:record.token];
        }
        [kept addObject:record];
    }
    // Mirror record: earliest handed-off, else earliest. The
    // shared handoff fields therefore clear as soon as the
    // confirming flow's record is removed and only unhanded
    // records remain.
    LCUpdaterBackupDesignation *mirror = nil;
    for (LCUpdaterBackupDesignation *record in kept) {
        if (!record.handoffDate) {
            continue;
        }
        if (!mirror ||
            [record.handoffDate compare:mirror.handoffDate] ==
                NSOrderedAscending) {
            mirror = record;
        }
    }
    if (!mirror) {
        for (LCUpdaterBackupDesignation *record in kept) {
            if (!mirror) {
                mirror = record;
                continue;
            }
            NSDate *candidate = record.designatedSince;
            NSDate *current = mirror.designatedSince;
            if (candidate &&
                (!current ||
                 [candidate compare:current] ==
                     NSOrderedAscending)) {
                mirror = record;
            }
        }
    }
    NSMutableArray<NSDictionary *> *stored =
        [NSMutableArray arrayWithCapacity:kept.count];
    for (LCUpdaterBackupDesignation *record in kept) {
        [stored addObject:[record dictionaryValue]];
    }
    NSMutableDictionary<NSString *, id> *fields =
        [NSMutableDictionary dictionary];
    fields[LCUpdaterPreUpdateBackupIndexKey] = @YES;
    fields[LCUpdaterPreUpdateBackupDesignationsIndexKey] =
        [stored copy];
    if (mirror.designatedSince) {
        fields[LCUpdaterPreUpdateBackupSinceIndexKey] =
            @(mirror.designatedSince.timeIntervalSince1970);
    }
    if (mirror.forVersion.length) {
        fields[LCUpdaterPreUpdateBackupForVersionIndexKey] =
            mirror.forVersion;
    }
    if (mirror.forBuild.length) {
        fields[LCUpdaterPreUpdateBackupForBuildIndexKey] =
            mirror.forBuild;
    }
    if (mirror.handoffDate) {
        fields[LCUpdaterPreUpdateBackupHandoffDateIndexKey] =
            @(mirror.handoffDate.timeIntervalSince1970);
        if (mirror.updateFile.length) {
            fields[LCUpdaterPreUpdateBackupUpdateFileIndexKey] =
                mirror.updateFile;
        }
    }
    return [fields copy];
}

NSArray<LCUpdaterBackupDesignation *> *
LCUpdaterBackupDesignationsRemovingToken(
    NSArray<LCUpdaterBackupDesignation *> *designations,
    NSString *token) {
    if (!token.length) {
        return designations ?: @[];
    }
    NSMutableArray<LCUpdaterBackupDesignation *> *remaining =
        [NSMutableArray array];
    for (LCUpdaterBackupDesignation *record in designations ?: @[]) {
        if (![record.token isEqualToString:token]) {
            [remaining addObject:record];
        }
    }
    return [remaining copy];
}

NSArray<LCUpdaterBackupDesignation *> *
LCUpdaterBackupDesignationsByExpiring(
    NSArray<LCUpdaterBackupDesignation *> *designations,
    NSDate *now) {
    NSMutableArray<LCUpdaterBackupDesignation *> *remaining =
        [NSMutableArray array];
    for (LCUpdaterBackupDesignation *record in designations ?: @[]) {
        if (!LCUpdaterPreUpdateBackupDesignationExpired(
                record.designatedSince, record.handoffDate, now)) {
            [remaining addObject:record];
        }
    }
    return [remaining copy];
}

BOOL LCUpdaterBackupDesignationsPending(
    NSArray<LCUpdaterBackupDesignation *> *designations,
    NSDate *now) {
    for (LCUpdaterBackupDesignation *record in designations ?: @[]) {
        // Handed records expire after 7 days, unhanded after
        // 24h; a handed record must not stay pending forever
        // (it blocked keep-0 auto-delete cross-protection).
        if (!LCUpdaterPreUpdateBackupDesignationExpired(
                record.designatedSince, record.handoffDate, now)) {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterArchiveActualIdentityMatches(
    NSString *expectedBundleIdentifier,
    NSString *expectedVersion,
    NSString *expectedBuild,
    NSString *actualBundleIdentifier,
    NSString *actualVersion,
    NSString *actualBuild,
    BOOL requireActualBuild) {
    if (!LCUpdaterRollbackBundleMatches(actualBundleIdentifier,
                                        expectedBundleIdentifier)) {
        return NO;
    }
    NSString *expectedClean = nil;
    NSString *expectedSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(expectedVersion, &expectedClean,
                                 &expectedSuffixBuild);
    NSString *actualClean = nil;
    NSString *actualSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(actualVersion, &actualClean,
                                 &actualSuffixBuild);
    if (!expectedClean.length || !actualClean.length ||
        !LCUpdaterVersionMatchesInstalled(actualClean, nil,
                                          expectedClean, nil)) {
        return NO;
    }
    NSString *wantedBuild =
        LCUpdaterRollbackTrimmed(expectedBuild).length
            ? LCUpdaterRollbackTrimmed(expectedBuild)
            : expectedSuffixBuild;
    NSString *actualTrimmedBuild =
        LCUpdaterRollbackTrimmed(actualBuild).length
            ? LCUpdaterRollbackTrimmed(actualBuild)
            : actualSuffixBuild;
    if (wantedBuild.length) {
        return [actualTrimmedBuild isEqualToString:wantedBuild];
    }
    // No expected build to compare: when the installed build is
    // known the archive must still prove its own build, so an
    // identity without one is unverified, not a match.
    return !requireActualBuild || actualTrimmedBuild.length > 0;
}
