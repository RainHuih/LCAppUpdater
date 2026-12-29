// LCAppUpdater — IPA download management for installed apps
// (1.5.17, Livebox idea).
//
// What it does, and what it deliberately does not do:
// - Downloads an app IPA to a file (never into memory — IPAs are big),
//   with progress, pause/resume (resume data in Caches, like Livebox),
//   and cancel. The download session is ephemeral with a 60s request
//   timeout (the plugin's 30s default is too short for IPAs).
// - Archives finished IPAs at Documents/LCAppUpdaterDownloads/
//   <App>_<version>.ipa, per-app keep count (Settings, default 2) plus
//   a 2 GB global cap, oldest pruned first. Archive work never blocks
//   the main thread.
// - Hands the ARCHIVE file itself to the existing install handoff:
//   LiveContainer's installFromUrl has an explicit isFileURL branch
//   (LCAppListView.swift:835), and LC only deletes source IPAs inside
//   Documents/Inbox/ — the archive is NOT deleted, so no staging copy
//   is needed (unlike Livebox's LCBoxInstall staging, which exists
//   because Livebox hands the file over from a guest app).
// - The GitHub token only ever goes to https://api.github.com (same
//   rule as the self-update session, initial request and redirects).
// - No app snapshots, no .app-folder swapping: rollback is reinstalling
//   an archived IPA through LiveContainer's own replace flow. Before
//   an update, the archived copy of the installed version (when one
//   exists) is designated the pre-update backup and protected from
//   automatic pruning/cleanup until the update is confirmed
//   installed; with no such archive there is no backup, and the
//   confirm sheet says so instead of fabricating one.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterAppDownloadsInternal.h"
#import <UIKit/UIKit.h>
#import "LCUpdaterDownloadSpeedPolicy.h"
#import "LCUpdaterRangeDownloadPolicy.h"
#import "LCUpdaterReleaseAliasPolicy.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterBackgroundDownloadPolicy.h"
#import "LCUpdaterArchiveProvenance.h"
#import "LCUpdaterArchiveStore.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterIPAInfo.h"
#import "LCUpdaterMachO.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterRollbackPolicy.h"
#import "LCUpdaterService.h"
#import "LCUpdaterUserDefaultsStorage.h"
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <sys/param.h>
#import <math.h>
#import <sys/stat.h>
#import <unistd.h>

NSString * const LCUpdaterAppDownloadsDidChangeNotification = @"LCUpdaterAppDownloadsDidChange";
NSString * const LCUpdaterAppDownloadsProgressKey = @"progress";
NSString * const LCUpdaterAppArchiveKeepCountDefaultsKey = @"LCAppUpdaterAppArchiveKeepCount";
NSString * const LCUpdaterAppDownloadResumeMapDefaultsKey = @"LCAppUpdaterDownloadResumeMap";
NSString * const LCUpdaterAppDownloadedIPAsDefaultsKey = @"LCAppUpdaterDownloadedIPAs";
NSString * const LCUpdaterAppDownloadsDeleteErrorDomain = @"LCAppUpdater.AppDownloads.Delete";
const int64_t LCUpdaterAppArchiveMaxBytes = 2LL * 1024 * 1024 * 1024;
static NSString * const kInstallHandoffsDefaultsKey = @"LCAppUpdaterInstallHandoffs";

/// Bundle identity an archive is keyed by everywhere backup /
/// rollback / reconcile / retention decisions are made: actual
/// internal bundle when known, else declared (#32).
NSString *LCUpdaterEffectiveBundleForArchivedIPA(
    LCUpdaterArchivedIPA *item) {
    return LCUpdaterEffectiveArchiveBundleIdentifier(
        item.actualBundleIdentifier, item.bundleIdentifier);
}
static BOOL LCUpdaterIndexEntryBackupDeletePending(
    NSDictionary *entry) {
    return LCUpdaterPersistedBoolIsTrue(
        entry[LCUpdaterPreUpdateBackupDeletePendingIndexKey]);
}

NSUInteger LCUpdaterAppArchiveKeepCount(void) {
    return LCUpdaterNormalizeAppArchiveKeepCount(
        LCUpdaterTypedNumber([[NSUserDefaults standardUserDefaults]
            objectForKey:LCUpdaterAppArchiveKeepCountDefaultsKey]));
}

static NSString * const kResumeDataDirectoryName = @"LCAppUpdaterResumeData";
/// Upper bound on how long an unconfirmed install handoff protects a file.
/// Successful installs release it earlier once LiveContainer records them.
static const NSTimeInterval LCUpdaterPruneProtectionInterval = 30 * 60;
/// In-flight exemption bridging archive commit -> confirm pin /
/// persisted pending outcome registration on the main queue.
/// Registered synchronously on the manager queue at commit, so
/// a prune landing in that window cannot delete the IPA before
/// its confirm exists. Transferred away when the confirm pin
/// or install handoff takes over; expiry is only a backstop.
static const NSTimeInterval LCUpdaterInFlightExemptionInterval =
    15 * 60;
/// Grace an in-flight exemption is renewed to on foreground
/// return (and while the app is not active): suspension must
/// not let it lapse before the main queue registers the
/// confirm/pending outcome it bridges to.
static const NSTimeInterval LCUpdaterInFlightRenewalGraceInterval =
    120.0;
/// Confirm-pin backstop expiry: a pin leaked by a
/// programmatic dismiss (or a verify completion that never
/// fires) must not exempt the archive forever. Aligns with
/// the pending-outcome lifetime.
const NSTimeInterval LCUpdaterConfirmPinInterval =
    24 * 60 * 60;
/// How long a handed-off IPA stays prune/commit protected:
/// LiveContainer's replace prompt can wait far past the
/// 60-minute attribution window, and deleting the IPA under
/// it breaks the install. A finished marker ends it at
/// once; a cancelled install's archive prunes after this
/// bound (aligns with the pending-outcome lifetime).
static const NSTimeInterval LCUpdaterHandoffPruneProtectionInterval =
    24 * 60 * 60;
static const NSTimeInterval LCUpdaterReconcileTimerInterval = 1.0;
static const NSTimeInterval LCUpdaterMarkerScanFastWindow = 30.0;
static const NSTimeInterval LCUpdaterMarkerScanSlowInterval = 15.0;
/// Extra time an expired identified handoff still counts toward
/// backup attribution ambiguity before it decays (see
/// LCUpdaterHandoffCountsForAmbiguity).
static const NSTimeInterval LCUpdaterHandoffAmbiguityGraceInterval =
    30 * 60;
/// Release-alias attribution window: a marker only records an
/// alias for a handoff when the install finished within the
/// 24h after that handoff (aligns with handoff prune
/// protection: a replace prompt can wait that long). A same-version install days
/// later, from another route after this handoff was cancelled,
/// must not record an alias for a never-installed source; the
/// handoff record is likewise retained for alias purposes only
/// inside this window. A confirmation merely OBSERVED late
/// still records, because the marker's own installation date is
/// what is compared to the handoff.
const NSTimeInterval LCUpdaterAliasAttributionWindow =
    24 * 60 * 60;
/// Finished-delete ambiguity deferral stays short: keep 0
/// deletes after this even if attribution is still ambiguous.
static const NSTimeInterval LCUpdaterFinishedAmbiguityWindow =
    LCUpdaterPruneProtectionInterval +
    LCUpdaterHandoffAmbiguityGraceInterval;

#pragma mark - Helpers




/// Structured download error: key + arguments ride in userInfo so
/// a failed download's message re-renders after a UI language
/// switch instead of degrading to "Unknown Error".
NSError *LCUpdaterDownloadErrorWithKey(NSString *messageKey,
                                              NSArray *arguments) {
    return LCUpdaterStructuredError(@"LCAppUpdater.AppDownloads", 1,
                                    messageKey.length ? messageKey
                                                      : @"Download Failed",
                                    arguments);
}

NSString *LCUpdaterFormatRetryDate(NSDate *date) {
    if (!date) {
        return @"";
    }
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = LCUpdaterUILocale();
    formatter.dateStyle = NSDateFormatterShortStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    return [formatter stringFromDate:date];
}

NSError *LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorCode code,
                                            NSString *message,
                                            NSError *underlying) {
    NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
    userInfo[NSLocalizedDescriptionKey] = message.length
        ? message
        : LCLocalizedFormat(@"Could not delete the IPA: %@. Please try again later.", LCLocalized(@"Unknown Error"));
    if (underlying) {
        userInfo[NSUnderlyingErrorKey] = underlying;
    }
    return [NSError errorWithDomain:LCUpdaterAppDownloadsDeleteErrorDomain code:code userInfo:userInfo];
}

NSError *LCUpdaterProtectedArchiveError(NSDate *expiry) {
    NSString *message = LCLocalizedFormat(
        @"This IPA is still protected while LiveContainer may be using it. Wait for the installation to finish, then try again; protection is automatically released no later than %@.",
        LCUpdaterFormatRetryDate(expiry));
    return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorProtected, message, nil);
}

NSError *LCUpdaterArchiveRemovalError(NSError *rawError) {
    switch (LCUpdaterClassifyArchiveDeleteError(rawError)) {
        case LCUpdaterArchiveDeleteFailureNotFound:
            return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorNotFound,
                                               LCLocalized(@"This IPA file no longer exists. The list has been refreshed."),
                                               rawError);
        case LCUpdaterArchiveDeleteFailureBusy:
            return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorBusy,
                                               LCLocalized(@"This IPA file is currently in use. Wait for the operation using it to finish, then try again."),
                                               rawError);
        case LCUpdaterArchiveDeleteFailurePermissionDenied:
            return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorPermissionDenied,
                                               LCLocalized(@"You do not have permission to delete this IPA file. Check its permissions and try again."),
                                               rawError);
        case LCUpdaterArchiveDeleteFailureIdentityMismatch:
            // Containment/identity/swap refusal, not permissions.
            return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorFailed,
                                               LCLocalized(@"This IPA file changed or its path no longer matches the download record, so it was not deleted. Refresh the list and try again."),
                                               rawError);
        case LCUpdaterArchiveDeleteFailureOther:
        case LCUpdaterArchiveDeleteFailureNone:
        default: {
            NSString *detail = LCUpdaterLocalizedErrorMessage(rawError) ?: LCLocalized(@"Unknown Error");
            return LCUpdaterArchiveDeleteError(LCUpdaterAppDownloadsDeleteErrorFailed,
                                               LCLocalizedFormat(@"Could not delete the IPA: %@. Please try again later.", detail),
                                               rawError);
        }
    }
}

/// Path identity key: standardized, NFC, lowercased.
/// The archive volume folds case and Unicode
/// normalization, so spellings differing only that way
/// name one file; keying on the raw spelling split one
/// archive into two identities and exempt/scan lookups
/// missed designated backups (route-A part2 M2). Every
/// producer and consumer of archive path keys goes
/// through here, so the folded form is consistent. A key
/// is identity only, never a file-system path: containment
/// matching is case-sensitive and the archive directory
/// has uppercase components, so key-as-path failed every
/// contained check/delete (manual delete, Clear All,
/// prune, Storage clean; Hui 2026-12-28). File-system
/// operations take the original spelling, or resolve a
/// stored key via LCUpdaterResolveContainedPathForIdentityKey.
NSString *LCUpdaterArchivePathKey(NSString *path) {
    return LCUpdaterArchivePathIdentityKey(path);
}

NSString *LCUpdaterArchiveFileNameKey(NSString *fileName) {
    return fileName.length
        ? fileName.precomposedStringWithCanonicalMapping
              .lowercaseString
        : @"";
}

/// Marker bundle match accepting the alternate (original)
/// bundle ID LiveContainer rewrote away from
/// (doUseLCBundleId): handoffs/archives key on the original,
/// markers observe the rewritten ID.
static BOOL LCUpdaterMarkerMatchesBundleID(
    LCUpdaterInstalledAppMarker *marker, NSString *bundleID) {
    if (!bundleID.length) {
        return NO;
    }
    if ([marker.bundleIdentifier
            caseInsensitiveCompare:bundleID] == NSOrderedSame) {
        return YES;
    }
    return marker.alternateBundleIdentifier.length &&
        [marker.alternateBundleIdentifier
            caseInsensitiveCompare:bundleID] == NSOrderedSame;
}

/// Present-but-malformed declared size/SHA (see ArchiveStore):
/// fail closed instead of silently disabling verification.
static BOOL LCUpdaterRequestMetadataIsMalformed(
    NSNumber *expectedSize, NSString *expectedSHA256) {
    if (expectedSize &&
        !LCUpdaterNormalizedDeclaredSize(expectedSize)) {
        return YES;
    }
    if ([expectedSHA256 isKindOfClass:[NSString class]]) {
        NSString *trimmed =
            [expectedSHA256 stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        return trimmed.length > 0 &&
            !LCUpdaterNormalizedDeclaredSHA256(expectedSHA256)
                 .length;
    }
    return expectedSHA256 != nil;
}

static NSDictionary *LCUpdaterReadPlistAtDirectoryFD(int directoryFd,
                                                     NSString *fileName,
                                                     struct stat *outStat) {
    int fd = openat(directoryFd, fileName.fileSystemRepresentation,
                    O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        return nil;
    }
    struct stat info;
    memset(&info, 0, sizeof(info));
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) ||
        info.st_size <= 0 || info.st_size > 8 * 1024 * 1024) {
        close(fd);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)info.st_size];
    unsigned char *bytes = data.mutableBytes;
    size_t total = 0;
    while (total < (size_t)info.st_size) {
        ssize_t count = read(fd, bytes + total, (size_t)info.st_size - total);
        if (count < 0 && errno == EINTR) {
            continue;
        }
        if (count <= 0) {
            break;
        }
        total += (size_t)count;
    }
    close(fd);
    if (total != (size_t)info.st_size) {
        return nil;
    }
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:0
                                                          format:NULL
                                                           error:nil];
    if (![plist isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    if (outStat) {
        *outStat = info;
    }
    return (NSDictionary *)plist;
}

static BOOL LCUpdaterResolvedPathIsStrictDescendant(const char *candidate,
                                                    const char *directory) {
    if (!candidate || !directory || !candidate[0] || !directory[0]) {
        return NO;
    }
    size_t directoryLength = strlen(directory);
    if (strcmp(candidate, directory) == 0 ||
        strncmp(candidate, directory, directoryLength) != 0) {
        return NO;
    }
    return directory[directoryLength - 1] == '/' || candidate[directoryLength] == '/';
}

static void LCUpdaterCollectInstalledMarkersAtRoot(
    NSString *root,
    NSSet<NSString *> *wantedBundleIDs,
    NSDate *modifiedAfter,
    NSMutableArray<LCUpdaterInstalledAppMarker *> *markers) {
    const char *rootPath = root.fileSystemRepresentation;
    char canonicalRoot[PATH_MAX];
    if (!rootPath || !rootPath[0] || !realpath(rootPath, canonicalRoot)) {
        return;
    }
    struct stat rootStat;
    if (lstat(canonicalRoot, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) {
        return;
    }
    int rootFd = open(canonicalRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rootFd < 0) {
        return;
    }
    if (![NSString stringWithUTF8String:canonicalRoot].length) {
        close(rootFd);
        return;
    }
    int scanFd = dup(rootFd);
    DIR *directory = scanFd >= 0 ? fdopendir(scanFd) : NULL;
    if (!directory) {
        if (scanFd >= 0) {
            close(scanFd);
        }
        close(rootFd);
        return;
    }
    struct dirent *entry = NULL;
    while ((entry = readdir(directory)) != NULL) {
        NSString *name = [NSString stringWithUTF8String:entry->d_name];
        if (!name.length || ![name hasSuffix:@".app"] || [name hasPrefix:@"."] ||
            [name rangeOfString:@"/"].location != NSNotFound) {
            continue;
        }
        int bundleFd = openat(rootFd, entry->d_name,
                              O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (bundleFd < 0) {
            continue;
        }
        char resolvedBundle[MAXPATHLEN];
        BOOL bundleContained = fcntl(bundleFd, F_GETPATH, resolvedBundle) == 0 &&
            LCUpdaterResolvedPathIsStrictDescendant(resolvedBundle, canonicalRoot);
        if (!bundleContained) {
            close(bundleFd);
            continue;
        }
        // Cost gates before any plist read/parse: reconcile
        // rescans every installed bundle on its throttle
        // interval, and reading+parsing both plists of
        // every bundle first made each scan O(all apps x
        // plist size). fstatat the LCAppInfo mtime first
        // (the modifiedAfter gate needs nothing else),
        // then LCAppInfo alone (installationDate gate),
        // and only then Info.plist for bundles still in
        // play. Same verdicts, in the same order of
        // evidence: a bundle failing any gate was skipped
        // before too.
        if (modifiedAfter) {
            struct stat lcStat;
            memset(&lcStat, 0, sizeof(lcStat));
            if (fstatat(bundleFd, "LCAppInfo.plist", &lcStat,
                        AT_SYMLINK_NOFOLLOW) != 0 ||
                !S_ISREG(lcStat.st_mode)) {
                close(bundleFd);
                continue;
            }
            NSTimeInterval modifiedSeconds = (NSTimeInterval)lcStat.st_mtimespec.tv_sec +
                (NSTimeInterval)lcStat.st_mtimespec.tv_nsec / 1000000000.0;
            if (modifiedSeconds <
                modifiedAfter.timeIntervalSince1970) {
                close(bundleFd);
                continue;
            }
        }
        NSDictionary *lcInfo = LCUpdaterReadPlistAtDirectoryFD(bundleFd, @"LCAppInfo.plist", NULL);
        if (!lcInfo) {
            close(bundleFd);
            continue;
        }
        NSDate *installed = LCSafeDate(lcInfo[@"installationDate"]);
        if (!installed) {
            close(bundleFd);
            continue;
        }
        NSDictionary *info = LCUpdaterReadPlistAtDirectoryFD(bundleFd, @"Info.plist", NULL);
        if (!info) {
            close(bundleFd);
            continue;
        }
        NSString *bundle = LCUpdaterObservedInstalledBundleIdentifier(info[@"CFBundleIdentifier"], lcInfo);
        if (!bundle.length) {
            close(bundleFd);
            continue;
        }
        // doUseLCBundleId: LiveContainer rewrote the bundle
        // ID; the original is the handoff's identity.
        NSString *alternateBundle = nil;
        id useLC = lcInfo[@"doUseLCBundleId"];
        if ([useLC isKindOfClass:[NSNumber class]] &&
            LCUpdaterPersistedBoolIsTrue(useLC)) {
            alternateBundle = LCSafeString(
                lcInfo[@"LCOrignalBundleIdentifier"]);
            if ([alternateBundle caseInsensitiveCompare:bundle] ==
                    NSOrderedSame) {
                alternateBundle = nil;
            }
        }
        if (wantedBundleIDs.count > 0 &&
            ![wantedBundleIDs containsObject:bundle.lowercaseString] &&
            !(alternateBundle.length &&
              [wantedBundleIDs containsObject:
                  alternateBundle.lowercaseString])) {
            close(bundleFd);
            continue;
        }
        id rawExecutable = info[@"CFBundleExecutable"];
        NSString *executableName = [rawExecutable isKindOfClass:[NSString class]]
            ? (NSString *)rawExecutable
            : nil;
        BOOL installationSucceeded = executableName.length > 0 &&
            LCUpdaterBundleMainExecutableIsValidAtDirectoryFD(bundleFd, executableName);
        close(bundleFd);
        NSString *bundlePath = [[NSString stringWithUTF8String:resolvedBundle] copy];
        LCUpdaterInstalledAppMarker *marker =
            [LCUpdaterInstalledAppMarker markerWithBundleIdentifier:bundle
                                                  installationDate:installed
                                                        bundlePath:bundlePath
                                             installationSucceeded:installationSucceeded];
        marker.alternateBundleIdentifier = alternateBundle;
        marker.installedBuild = LCSafeString(info[@"CFBundleVersion"]);
        // No CFBundleShortVersionString: fall back to the build,
        // mirroring LCUpdaterReadIPAInfo, so the handoff target
        // recorded from the IPA still matches its marker.
        marker.installedVersion =
            LCUpdaterInstalledVersionWithBuildFallback(
                LCSafeString(info[@"CFBundleShortVersionString"]),
                marker.installedBuild);
        [markers addObject:marker];
    }
    closedir(directory);
    close(rootFd);
}

/// Read installation timestamps from LiveContainer's installed app metadata.
/// LiveContainer writes installationDate to LCAppInfo.plist after it has
/// moved the bundle and finished its install/sign pass. Invalid archives,
/// extraction failures and cancelling the replace prompt return before that
/// write. LiveContainer also writes installationDate after a signing error,
/// so success is verified only from the bundle's actual main executable:
/// symlink-free bundle and executable traversal, the installed bundle's
/// Info.plist identity, and a regular signed arm64 MH_EXECUTE accepted by the
/// same kernel check LiveContainer uses. App-bundle dontSign/is32bit metadata
/// and LCAppInfo bundle-ID overrides are untrusted and never grant success.
/// This helper does no UIKit work and is safe on the serial queue.
NSArray<LCUpdaterInstalledAppMarker *> *LCUpdaterInstalledAppMarkers(
    NSSet<NSString *> *wantedBundleIDs,
    NSDate * _Nullable modifiedAfter) {
    NSMutableArray<LCUpdaterInstalledAppMarker *> *markers = [NSMutableArray array];
    NSString *home = LCUpdaterHomePath();
    if (home.length) {
        NSString *root = [home stringByAppendingPathComponent:@"Documents/Applications"];
        LCUpdaterCollectInstalledMarkersAtRoot(root, wantedBundleIDs, modifiedAfter, markers);
    }
    NSString *group = LCUpdaterAppGroupPath();
    if (group.length) {
        NSString *root = [[group stringByAppendingPathComponent:@"LiveContainer"]
            stringByAppendingPathComponent:@"Applications"];
        LCUpdaterCollectInstalledMarkersAtRoot(root, wantedBundleIDs, modifiedAfter, markers);
    }
    return markers;
}

/// Declared bundle from an archive index entry, or nil when
/// the entry is legacy (pre-schema-2 stamped the INSTALLED
/// bundle, not the declared one) and its declared version
/// differs from the actual: that stamp proves nothing and
/// must not kill self-heal/auto-bind as a declared match.
static NSString *LCUpdaterDeclaredBundleFromIndexEntry(
    NSDictionary *entry, NSString *actualBundle,
    NSString *actualVersion) {
    NSString *declared = LCSafeString(entry[@"bundleIdentifier"]);
    id schema = entry[LCUpdaterArchiveIndexSchemaKey];
    BOOL legacyEntry =
        ![schema isKindOfClass:[NSNumber class]] ||
        [(NSNumber *)schema integerValue] <
            LCUpdaterArchiveProvenanceSchemaVersion;
    NSString *declaredVersion =
        LCSafeString(entry[@"declaredVersion"]);
    if (legacyEntry && declared.length && actualBundle.length &&
        [declared caseInsensitiveCompare:actualBundle] ==
            NSOrderedSame &&
        declaredVersion.length && actualVersion.length &&
        [declaredVersion caseInsensitiveCompare:actualVersion] !=
            NSOrderedSame) {
        return nil;
    }
    return declared;
}


@implementation LCUpdaterInstallHandoff
- (NSDate *)protectionExpiry {
    // Future handoffDate (clock skew / restored backup)
    // clamps to now: protection runs one interval from now,
    // not until a future start plus the interval, and the
    // record is not expired outright for being future-dated.
    NSDate *now = [NSDate date];
    NSDate *start = [self.handoffDate compare:now] ==
            NSOrderedDescending ? now : self.handoffDate;
    return [start dateByAddingTimeInterval:LCUpdaterPruneProtectionInterval];
}
- (NSDictionary *)dictionaryValue {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    if (self.path.length) { dict[@"path"] = self.path; }
    if (self.bundleIdentifier.length) { dict[@"bundleIdentifier"] = self.bundleIdentifier; }
    if (self.targetVersion.length) { dict[@"targetVersion"] = self.targetVersion; }
    if (self.targetBuild.length) { dict[@"targetBuild"] = self.targetBuild; }
    if (self.declaredVersion.length) { dict[@"declaredVersion"] = self.declaredVersion; }
    if (self.declaredBuild.length) { dict[@"declaredBuild"] = self.declaredBuild; }
    if (self.sourceKey.length) { dict[@"sourceKey"] = self.sourceKey; }
    if (self.assetKey.length) { dict[@"assetKey"] = self.assetKey; }
    if (self.aliasRecorded) { dict[@"aliasRecorded"] = @YES; }
    if (self.completedProven) { dict[@"completedProven"] = @YES; }
    if (self.ambiguousFinished) { dict[@"ambiguousFinished"] = @YES; }
    if (self.installInProgress) { dict[@"installInProgress"] = @YES; }
    if (self.backupFile.length) { dict[@"backupFile"] = self.backupFile; }
    if (self.backupDesignation.length) { dict[@"backupDesignation"] = self.backupDesignation; }
    if (self.deleteAttempts) { dict[@"deleteAttempts"] = @(self.deleteAttempts); }
    if (self.fileFingerprint.count) {
        dict[@"fileFingerprint"] = self.fileFingerprint;
    }
    dict[@"handoffDate"] = @([self.handoffDate timeIntervalSince1970]);
    dict[@"completed"] = @(self.completed);
    return dict;
}
@end

static NSError *LCUpdaterDownloadCancelledError(void); // defined with the delegate, used by cancelDownload:

/// Actual-vs-declared identity gate for committing/reusing
/// an archive: the package's own bundle and version must be
/// readable and non-empty. A readable bundle that differs
/// from the declared one still commits/reuses (the index
/// records the actual bundle): the confirm card shows
/// expected vs actual and the user decides — hard-rejecting
/// here made a stale/synthetic listing bundle unfixable.
/// Only an empty/unreadable actual identity is refused: it
/// would poison the provenance slot with a package nobody
/// can identify on the card.
static BOOL LCUpdaterActualIdentityMatchesDeclared(
    NSString *actualBundle, NSString *actualVersion,
    NSString *actualBuild, NSString *declaredBundle,
    NSString *declaredVersion, NSString *declaredBuild) {
    NSCharacterSet *ws =
        [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSString *bundle =
        [actualBundle stringByTrimmingCharactersInSet:ws];
    NSString *version =
        [actualVersion stringByTrimmingCharactersInSet:ws];
    NSString *build =
        [actualBuild stringByTrimmingCharactersInSet:ws];
    if (!bundle.length || !version.length) {
        return NO;
    }
    // Declared bundle/version/build are source-side labels:
    // a mismatch against any of them is for the confirm card
    // (expected vs actual) and alias/binding recording, not
    // a rejection. Declared SHA-256, when present, is still
    // enforced at commit.
    (void)declaredBundle;
    (void)declaredVersion;
    (void)declaredBuild;
    (void)build;
    return YES;
}

/// One in-flight (or planned) range chunk / the range probe.
/// Queue-only state; the data-task delegate hops to _queue before
/// touching it.
@implementation LCUpdaterRangeTaskContext
@end

@interface LCUpdaterAppDownload ()
/// Provenance key captured at registration. completeDownload:
/// must use this stored key, never recompute it from mutable
/// public fields (a recompute that yields nil leaks waiters).
@property (nonatomic, copy, nullable) NSString *provenanceKey;
/// Live task, or nil when paused/finished/failed.
@property (nonatomic, strong, nullable) NSURLSessionDownloadTask *task;
/// Resume-data file name in Caches/LCAppUpdaterResumeData, or nil.
@property (nonatomic, copy, nullable) NSString *resumeFileName;
/// Last progress notification, for throttling.
@property (nonatomic, strong, nullable) NSDate *lastProgressNote;
/// Temp location handed over by didFinishDownloadingToURL, verified and
/// moved to the archive there; nil until the download finishes.
@property (nonatomic, copy, nullable) NSString *verifiedArchivePath;
/// Staging copy of the finished download (archive dir, ".part"
/// suffix), awaiting the async SHA/prune pass (S7); nil otherwise.
@property (nonatomic, copy, nullable) NSString *stagedPath;
/// YES while the async verification pass (S7) owns the download's
/// completion: didCompleteWithError: and pause/cancel defer to it.
@property (nonatomic, assign) BOOL verifying;
/// Structured failure recorded by didFinishDownloadingToURL: /
/// verification, completed by didCompleteWithError:. An NSError
/// (not a pre-localized string) so it re-renders in the UI
/// language current at completion / relocalization time.
@property (nonatomic, strong, nullable) NSError *finishError;
/// YES while cancelByProducingResumeData: is in flight: the session
/// also calls didCompleteWithError: for that cancel, which must not
/// finalize the download — the resume-data block owns the transition.
@property (nonatomic, assign) BOOL pausing;
/// Cancel requested while a pause (or a cancel already in
/// flight) owns the transition: the pause block / completion
/// must complete as cancelled instead of resurrecting the
/// download as Paused with its waiters never called.
@property (nonatomic, assign) BOOL cancelRequested;
/// Pause requested (set synchronously by pauseDownload:,
/// before its queue block runs, so a verification pass
/// already queued ahead of it still sees the request):
/// stage/verify must park the finished .part as Paused
/// instead of committing — or dropping it, which lost a
/// fully-downloaded file when the pause callback landed
/// Paused first and verification deleted the staging file.
@property (nonatomic, assign) BOOL pauseRequested;
@property (nonatomic, assign) NSTimeInterval lastSpeedSampleTime;
@property (nonatomic, assign) int64_t lastSpeedSampleBytes;
/// Multi-thread range state (LCUpdaterRangeDownloadPolicy).
/// multiTotalBytes > 0 means a partial assembled file exists (or
/// is being built) at multiPartialPath in the resume directory;
/// completed chunk indices survive pause/relaunch via the resume
/// map. generation invalidates stale data-task callbacks after
/// pause/cancel/fallback-to-single.
@property (nonatomic, strong, nullable) NSURLSessionDataTask *probeTask;
@property (nonatomic, assign) NSUInteger multiGeneration;
@property (nonatomic, assign) int64_t multiTotalBytes;
@property (nonatomic, copy, nullable) NSString *multiPartialPath;
@property (nonatomic, copy, nullable) NSString *multiETag;
@property (nonatomic, copy, nullable) NSString *multiLastModified;
@property (nonatomic, strong, nullable) NSArray<LCUpdaterRangeChunk *> *multiChunks;
@property (nonatomic, strong, nullable) NSMutableSet<NSNumber *> *multiCompletedChunks;
@property (nonatomic, strong, nullable) NSMutableDictionary<NSNumber *, LCUpdaterRangeTaskContext *> *multiActiveChunks;
@property (nonatomic, strong, nullable) NSFileHandle *multiHandle;
@property (nonatomic, strong, nullable) NSURL *multiResolvedURL;
/// Chunk indices waiting out a retry delay: worker launch must
/// not immediately relaunch them with attempts reset.
@property (nonatomic, strong, nullable) NSMutableSet<NSNumber *> *multiRetryPendingChunks;
/// Failed-attempt count per chunk index, preserved across the
/// retry delay and pause/resume so worker launch (which enforces
/// the connection cap) relaunches retries with their count
/// instead of the retry timer launching past the cap.
@property (nonatomic, strong, nullable) NSMutableDictionary<NSNumber *, NSNumber *> *multiChunkAttempts;
@end

@implementation LCUpdaterArchivedIPA
- (void)setBundleIdentifier:(NSString *)bundleIdentifier {
    _bundleIdentifier = [LCTrimmedBundleIdentifier(bundleIdentifier) copy];
}
@end

@implementation LCUpdaterAppDownload
- (void)setBundleIdentifier:(NSString *)bundleIdentifier {
    _bundleIdentifier = [LCTrimmedBundleIdentifier(bundleIdentifier) copy];
}
- (double)progress {
    if (self.expectedBytes > 0 && self.receivedBytes >= 0) {
        // receivedBytes/expectedBytes are written on _queue but read on
        // main: clamp, so a torn read can never show more than 100% (N6).
        double value = (double)self.receivedBytes / (double)self.expectedBytes;
        if (value < 0) {
            return 0;
        }
        if (value > 1) {
            return 1;
        }
        return value;
    }
    return -1;
}
- (double)etaSeconds { return LCUpdaterDownloadETASeconds(self.receivedBytes,self.expectedBytes,self.speedBytesPerSecond); }
@end

@implementation LCUpdaterAppDownloadRequest
- (void)setBundleIdentifier:(NSString *)bundleIdentifier {
    _bundleIdentifier = [LCTrimmedBundleIdentifier(bundleIdentifier) copy];
}
+ (instancetype)requestWithAppName:(NSString *)appName
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                           version:(NSString *)version
                         remoteURL:(NSURL *)remoteURL
                      expectedSize:(nullable NSNumber *)expectedSize
                    expectedSHA256:(nullable NSString *)expectedSHA256 {
    return [self requestWithAppName:appName
                   bundleIdentifier:bundleIdentifier
                            version:version
                          remoteURL:remoteURL
                          sourceURL:nil
                     sourceIsGitHub:NO
                       expectedSize:expectedSize
                     expectedSHA256:expectedSHA256];
}

+ (instancetype)requestWithAppName:(NSString *)appName
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                           version:(NSString *)version
                         remoteURL:(NSURL *)remoteURL
                         sourceURL:(nullable NSURL *)sourceURL
                    sourceIsGitHub:(BOOL)sourceIsGitHub
                      expectedSize:(nullable NSNumber *)expectedSize
                    expectedSHA256:(nullable NSString *)expectedSHA256 {
    LCUpdaterAppDownloadRequest *request = [[LCUpdaterAppDownloadRequest alloc] init];
    request.appName = appName;
    request.bundleIdentifier = bundleIdentifier;
    request.version = version;
    request.remoteURL = remoteURL;
    request.sourceURL = sourceURL;
    request.sourceIsGitHub = sourceIsGitHub;
    request.sourceName = nil;
    request.sourceKey = nil;
    // Declared size/SHA ride raw: normalizing here would make
    // a present-but-malformed digest indistinguishable from
    // none, silently disabling verification. The download
    // entry points fail closed on malformed values and
    // normalize valid ones when adopting them.
    request.expectedSize = expectedSize;
    request.expectedSHA256 = expectedSHA256;
    request.canonicalSourceURL = LCUpdaterCanonicalArchiveURLString(sourceURL);
    request.canonicalDownloadURL = LCUpdaterCanonicalArchiveURLString(remoteURL);
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterEvaluateArchiveDownloadURL(remoteURL, sourceURL, sourceIsGitHub);
    request.downloadScheme = policy.allowed ? policy.resolvedURL.scheme.lowercaseString : nil;
    return request;
}
@end

#pragma mark - Manager


static const char LCUpdaterAppDownloadsQueueSpecificKey;

@implementation LCUpdaterAppDownloadManager

+ (instancetype)sharedManager {
    static LCUpdaterAppDownloadManager *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterAppDownloadManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.lcappupdater.appdownloads", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(_queue,
            &LCUpdaterAppDownloadsQueueSpecificKey,
            (__bridge void *)self, NULL);
        _writeQueue = dispatch_queue_create(
            "com.lcappupdater.appdownloads.write",
            DISPATCH_QUEUE_SERIAL);
        _cacheLock = [[NSLock alloc] init];
        _archiveCacheStale = YES;
        _downloads = [NSMutableArray array];
        _byURL = [NSMutableDictionary dictionary];
        _byTask = [NSMutableDictionary dictionary];
        _byDataTask = [NSMutableDictionary dictionary];
        _singleTaskDeclaredBytes =
            [NSMutableDictionary dictionary];
        _waitersByURL = [NSMutableDictionary dictionary];
        _handoffs = [NSMutableDictionary dictionary];
        _confirmPresentingCounts = [NSMutableDictionary dictionary];
        _confirmPresentingExpiries = [NSMutableDictionary dictionary];
        _inFlightExemptionExpiries = [NSMutableDictionary dictionary];
        _pruneRetryAttempts = [NSMutableDictionary dictionary];
        _pruneRetryNextDates = [NSMutableDictionary dictionary];
        _handledExemptionExpiries = [NSMutableSet set];
        LCUpdaterUserDefaultsStorage *storage =
            [[LCUpdaterUserDefaultsStorage alloc] initWithUserDefaults:[NSUserDefaults standardUserDefaults]];
        _archiveStore = [[LCUpdaterArchiveStore alloc]
            initWithArchiveDirectory:[self archiveDirectory]
                              storage:storage
                      indexDefaultsKey:LCUpdaterAppDownloadedIPAsDefaultsKey];
        __weak typeof(self) weakSelfForStore = self;
        _archiveStore.destinationProtectionChecker = ^BOOL(NSString *destinationPath) {
            // Commit verification runs on the manager's serial queue, the
            // same queue that owns _handoffs, so this read is consistent.
            LCUpdaterAppDownloadManager *manager = weakSelfForStore;
            return manager &&
                [manager commitDestinationProtectedAtPath:destinationPath];
        };
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        // 1.5.17: 60s — the plugin's 30s default is too short for IPAs,
        // which routinely take minutes on a slow link. The
        // resource timeout bounds a whole transfer (default
        // 7 days): 12 h still covers a throttled 8 GB IPA
        // while eventually reaping a wedged task.
        config.timeoutIntervalForRequest = 60;
        config.timeoutIntervalForResource = 12 * 60 * 60;
        // Downloads are one-shot byte fetches: no cache may
        // serve a stale IPA, and no cookie jar may collect
        // or replay credentials across sources. Ephemeral
        // already isolates storage; say so explicitly.
        config.requestCachePolicy =
            NSURLRequestReloadIgnoringLocalCacheData;
        config.URLCache = nil;
        config.HTTPCookieStorage = nil;
        config.HTTPShouldSetCookies = NO;
        config.HTTPCookieAcceptPolicy =
            NSHTTPCookieAcceptPolicyNever;
        config.HTTPAdditionalHeaders = @{@"User-Agent": [NSString stringWithFormat:@"LCAppUpdater/%@ (LiveContainer; iOS)", LCUpdaterVersion]};
        _session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:nil];
        // Restore on the manager queue, not synchronously in
        // init (which runs on the caller's — usually main —
        // thread and scanned/hardened the whole resume
        // directory there). Enqueued first, so any download
        // request dispatched after init still serializes
        // behind the restored paused entries.
        dispatch_async(_queue, ^{
            [self restorePausedDownloads];
            [self reconnectInFlightTasks];
            [self->_archiveStore sanitizePersistedIndexEntries];
            [self restoreInFlightExemptionsOnQueue];
            [self restoreInstallHandoffsOnQueue];
            // Settle commit-backup residue for every slot,
            // not just ones a later lookup touches: a crash
            // mid-commit otherwise leaks a whole IPA under a
            // hidden name forever (route-A part2 m3).
            [self->_archiveStore recoverAllCommitBackups];
            [self removeStaleStagingFiles];
            BOOL pending = [self reconcileInstallHandoffsOnQueueForce:YES];
            [self syncReconcileTimerForPending:pending];
        });
    }
    return self;
}

static NSDictionary *LCUpdaterArchiveFileFingerprint(NSString *path);

/// Queue-only: stamp/clear the confirmed-backup delete-pending
/// flag (see LCUpdaterPreUpdateBackupDeletePendingIndexKey).
- (void)setBackupDeletePending:(BOOL)pending
                   forFileName:(NSString *)fileName {
    if (!fileName.length) {
        return;
    }
    if (pending) {
        BOOL updated = [self.archiveStore
            updateIndexEntryForFileName:fileName
            fields:@{LCUpdaterPreUpdateBackupDeletePendingIndexKey: @YES}
            removingKeys:@[]];
        if (!updated) {
            // Unindexed archive (Files copy / legacy / lost index):
            // create a minimal entry so delete-pending is not a
            // silent no-op stranding the file at keep 0.
            NSMutableDictionary *entry = [@{
                @"file": fileName,
                LCUpdaterPreUpdateBackupDeletePendingIndexKey: @YES,
            } mutableCopy];
            NSDictionary *fingerprint = LCUpdaterArchiveFileFingerprint(
                [[self archiveDirectory]
                    stringByAppendingPathComponent:fileName]);
            if (fingerprint) [entry addEntriesFromDictionary:fingerprint];
            [self.archiveStore putIndexEntry:entry];
        }
    } else {
        [self.archiveStore updateIndexEntryForFileName:fileName
            fields:@{}
            removingKeys:@[
                LCUpdaterPreUpdateBackupDeletePendingIndexKey]];
    }
}

/// Queue-only: YES while deleting this backup automatically
/// would cross a live exemption (its own unfinished handoff,
/// a confirm card, a pending outcome, an in-flight exemption
/// or a pending alias recording). The backup designation
/// itself is excluded: the caller is releasing it, and the
/// delete is deferred (delete-pending) until the exemption
/// ends instead of destroying a file still in use.
- (BOOL)handoffBlocksBackupDeleteAtPath:(NSString *)path
                                    now:(NSDate *)now {
    return [self handoffBlocksBackupDeleteAtPath:path
                                             now:now
                                   finishedPaths:nil];
}
- (BOOL)handoffBlocksBackupDeleteAtPath:(NSString *)path
                                    now:(NSDate *)now
                          finishedPaths:(NSSet<NSString *> *)finishedPaths {
    NSDictionary<NSString *, NSNumber *> *exempt =
        [self exemptArchivePathsAtDate:now
                         finishedPaths:finishedPaths
                            nextExpiry:NULL
                      expiredExemption:NULL];
    NSUInteger reasons =
        exempt[LCUpdaterArchivePathKey(path)].unsignedIntegerValue;
    return (reasons & ~LCUpdaterArchiveExemptionBackup) != 0;
}

/// Queue-only: register the in-flight exemption synchronously
/// at archive commit / completion / reusable-archive lookup,
/// before any main-queue confirm or pending-outcome
/// registration can race a prune. Arms the reconcile timer so
/// the exemption's expiry prunes promptly at keep 0 (or
/// re-applies cap retention above 0) instead of stranding the
/// archive until the next foreground.
- (void)persistInFlightExemptionsOnQueue {
    NSMutableDictionary<NSString *, NSNumber *> *stored =
        [NSMutableDictionary dictionary];
    for (NSString *path in _inFlightExemptionExpiries) {
        stored[path] = @(_inFlightExemptionExpiries[path]
                             .timeIntervalSince1970);
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (stored.count) {
        [defaults setObject:stored
                     forKey:@"LCAppUpdaterInFlightExemptions"];
    } else {
        [defaults removeObjectForKey:
            @"LCAppUpdaterInFlightExemptions"];
    }
    // Same kill-process durability as the handoff/resume
    // journals: an unsynced exemption lost to process death
    // lets the launch prune delete the IPA it bridges for.
    [defaults synchronize];
}
/// Queue-only: restore persisted in-flight exemptions after
/// process death, renewed by the foreground grace so the
/// launch prune cannot delete an IPA whose confirm/pending
/// registration died with the previous process before the
/// user has a chance to install it from Downloads.
- (void)restoreInFlightExemptionsOnQueue {
    NSDictionary *stored = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:@"LCAppUpdaterInFlightExemptions"];
    NSDate *now = [NSDate date];
    NSString *archiveDir = [self archiveDirectory];
    for (id key in stored ?: @{}) {
        id value = stored[key];
        if (![key isKindOfClass:[NSString class]] ||
            ![value isKindOfClass:[NSNumber class]] ||
            !LCUpdaterConfigNumberIsValid(value)) {
            continue;
        }
        NSString *path = LCUpdaterArchivePathKey(key);
        // Stored keys are folded identity; containment takes
        // the resolved on-disk spelling.
        if (!LCUpdaterResolveContainedPathForIdentityKey(
                path, archiveDir)) {
            continue;
        }
        NSDate *expiry = [NSDate dateWithTimeIntervalSince1970:
            [(NSNumber *)value doubleValue]];
        // A far-future expiry (clock skew / restored backup)
        // would exempt the archive until that date; cap it at
        // one exemption interval from now.
        NSDate *expiryCap = [now dateByAddingTimeInterval:
            LCUpdaterInFlightExemptionInterval];
        if ([expiry compare:expiryCap] == NSOrderedDescending) {
            expiry = expiryCap;
        }
        _inFlightExemptionExpiries[path] =
            LCUpdaterExemptionRenewedExpiry(
                expiry, now,
                LCUpdaterInFlightRenewalGraceInterval, YES);
    }
    [self persistInFlightExemptionsOnQueue];
}
- (void)noteInFlightExemptionForPath:(nullable NSString *)path {
    if (!path.length) return;
    _inFlightExemptionExpiries[LCUpdaterArchivePathKey(path)] =
        [NSDate dateWithTimeIntervalSinceNow:
            LCUpdaterInFlightExemptionInterval];
    [self persistInFlightExemptionsOnQueue];
    NSTimeInterval current = _desiredReconcileInterval > 0
        ? _desiredReconcileInterval : INFINITY;
    _desiredReconcileInterval = LCUpdaterNextReconcileInterval(
        current, LCUpdaterInFlightExemptionInterval);
    [self syncReconcileTimerForPending:YES];
}
/// Queue-only: transfer away (confirm pin / handoff took
/// over, or the file is gone).
- (void)removeInFlightExemptionForPath:(nullable NSString *)path {
    if (!path.length) return;
    NSString *key = LCUpdaterArchivePathKey(path);
    if (_inFlightExemptionExpiries[key]) {
        [_inFlightExemptionExpiries removeObjectForKey:key];
        [self persistInFlightExemptionsOnQueue];
    }
}
- (void)renewInFlightExemptionsForForeground {
    // Async: the foreground caller is on the main queue and
    // must not wait behind a SHA/prune on the manager queue.
    // Ordering is preserved — reconcileInstallHandoffs
    // enqueues after this on the same serial queue.
    dispatch_async(_queue, ^{
        if (!self->_inFlightExemptionExpiries.count) return;
        NSDate *now = [NSDate date];
        for (NSString *path in
             self->_inFlightExemptionExpiries.allKeys) {
            self->_inFlightExemptionExpiries[path] =
                LCUpdaterExemptionRenewedExpiry(
                    self->_inFlightExemptionExpiries[path], now,
                    LCUpdaterInFlightRenewalGraceInterval, YES);
        }
        [self persistInFlightExemptionsOnQueue];
        NSTimeInterval current =
            self->_desiredReconcileInterval > 0
                ? self->_desiredReconcileInterval : INFINITY;
        self->_desiredReconcileInterval =
            LCUpdaterNextReconcileInterval(
                current, LCUpdaterInFlightRenewalGraceInterval);
        [self syncReconcileTimerForPending:YES];
    });
}

- (BOOL)aliasRecordPendingForHandoff:(LCUpdaterInstallHandoff *)handoff
                               atDate:(NSDate *)now {
    if (LCUpdaterAliasRecordPending(
            handoff.aliasRecorded, handoff.sourceKey,
            handoff.assetKey, handoff.declaredVersion,
            handoff.declaredBuild, handoff.targetVersion,
            handoff.targetBuild, handoff.handoffDate, now,
            LCUpdaterAliasAttributionWindow)) {
        return YES;
    }
    // Past the window but owed the final boundary marker scan:
    // retain the record until that scan has run.
    return LCUpdaterAliasRecordPending(
               handoff.aliasRecorded, handoff.sourceKey,
               handoff.assetKey, handoff.declaredVersion,
               handoff.declaredBuild, handoff.targetVersion,
               handoff.targetBuild, handoff.handoffDate, now,
               INFINITY) &&
        LCUpdaterHandoffFinalMarkerScanPending(
            handoff.handoffDate, handoff.bundleIdentifier, now,
            _lastMarkerScanDate, LCUpdaterAliasAttributionWindow,
            YES);
}

- (NSDictionary<NSString *, NSNumber *> *)
    exemptArchivePathsAtDate:(NSDate *)now
               finishedPaths:(NSSet<NSString *> *)finishedPaths
                  nextExpiry:(NSDate **)nextExpiry
            expiredExemption:(BOOL *)expiredExemption {
    NSMutableDictionary<NSNumber *, NSMutableSet<NSString *> *>
        *pathsByReason = [NSMutableDictionary dictionary];
    NSMutableArray<NSDate *> *expiries = [NSMutableArray array];
    NSMutableArray<NSString *> *expiryKeys = [NSMutableArray array];
    void (^addPath)(LCUpdaterArchiveExemptionReason, NSString *) =
        ^(LCUpdaterArchiveExemptionReason reason, NSString *path) {
            if (!path.length) return;
            NSMutableSet<NSString *> *paths =
                pathsByReason[@(reason)];
            if (!paths) {
                paths = [NSMutableSet set];
                pathsByReason[@(reason)] = paths;
            }
            [paths addObject:LCUpdaterArchivePathKey(path)];
        };
    void (^addExpiry)(NSString *, NSDate *) =
        ^(NSString *path, NSDate *expiry) {
            if (!path.length || !expiry) return;
            [expiries addObject:expiry];
            [expiryKeys addObject:[NSString stringWithFormat:
                @"%@|%.0f", LCUpdaterArchivePathKey(path),
                expiry.timeIntervalSince1970]];
        };
    // Designated pre-update backups with a pending designation,
    // read fresh from the index (a scanned item's flag may be
    // stale after a release earlier in the same round).
    NSString *archiveDir = [self archiveDirectory];
    for (id item in [self.archiveStore indexEntries]) {
        NSDictionary *entry = LCSafeDictionary(item);
        NSString *fileName = LCSafeString(entry[@"file"]);
        if (!entry || !fileName.length ||
            ![fileName.lastPathComponent isEqualToString:fileName]) {
            continue;
        }
        NSArray<LCUpdaterBackupDesignation *> *records =
            LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
                entry);
        if (!LCUpdaterBackupDesignationsPending(records, now)) {
            continue;
        }
        NSString *path =
            [archiveDir stringByAppendingPathComponent:fileName];
        addPath(LCUpdaterArchiveExemptionBackup, path);
        for (LCUpdaterBackupDesignation *record in records) {
            if (record.handoffDate) {
                addExpiry(path, [record.handoffDate
                    dateByAddingTimeInterval:7 * 24 * 60 * 60]);
            } else if (record.designatedSince) {
                addExpiry(path, [record.designatedSince
                    dateByAddingTimeInterval:24 * 60 * 60]);
            }
        }
    }
    // Install handoffs still in progress, and alias-pending
    // handoffs whose install has neither finished nor
    // completed (narrow predicate: declared == actual records
    // no alias and exempts nothing).
    for (NSString *path in _handoffs) {
        LCUpdaterInstallHandoff *handoff = _handoffs[path];
        BOOL finished = [finishedPaths containsObject:path];
        if (LCUpdaterHandoffArchivePruneProtected(
                handoff.handoffDate, handoff.completed,
                handoff.ambiguousFinished, finished, now,
                LCUpdaterHandoffPruneProtectionInterval, 0,
                handoff.installInProgress)) {
            addPath(LCUpdaterArchiveExemptionHandoff, path);
        }
        if ((!handoff.completed || handoff.installInProgress) &&
            handoff.handoffDate) {
            // Wake at the attribution boundary (alias/ambiguity
            // decay) and at the prune-protection boundary
            // (replace-wait protection ends): the round that
            // first observes either expiry owes a prune
            // (one-shot via _handledExemptionExpiries).
            addExpiry(path, [handoff.handoffDate
                dateByAddingTimeInterval:
                    LCUpdaterAliasAttributionWindow]);
            addExpiry(path, [handoff.handoffDate
                dateByAddingTimeInterval:
                    LCUpdaterHandoffPruneProtectionInterval]);
        }
        if (LCUpdaterAliasPendingExempt(
                handoff.aliasRecorded, handoff.sourceKey,
                handoff.assetKey, handoff.declaredVersion,
                handoff.declaredBuild, handoff.targetVersion,
                handoff.targetBuild, handoff.handoffDate, now,
                LCUpdaterAliasAttributionWindow,
                handoff.completed, finished)) {
            addPath(LCUpdaterArchiveExemptionAliasPending, path);
        }
    }
    // Confirm card on screen/queued, with a backstop expiry
    // so a leaked pin cannot exempt the archive forever.
    [_cacheLock lock];
    NSDictionary *pinCounts = [_confirmPresentingCounts copy];
    NSDictionary *pinExpiries = [_confirmPresentingExpiries copy];
    [_cacheLock unlock];
    for (NSString *path in pinCounts.allKeys) {
        NSDate *expiry = pinExpiries[path];
        if (expiry) {
            addExpiry(path, expiry);
            if ([expiry timeIntervalSinceDate:now] <= 0) {
                [_cacheLock lock];
                // Only drop if still the expired pin (a fresh
                // pin may have replaced it meanwhile).
                if ([_confirmPresentingExpiries[path]
                        isEqualToDate:expiry]) {
                    [_confirmPresentingCounts
                        removeObjectForKey:path];
                    [_confirmPresentingExpiries
                        removeObjectForKey:path];
                }
                [_cacheLock unlock];
                LCUpdaterLog(@"Confirm pin expired (leaked pin?): %@",
                             path.lastPathComponent);
                continue;
            }
        }
        addPath(LCUpdaterArchiveExemptionConfirm, path);
    }
    // In-flight exemptions; expired entries drop here, and
    // their expiry is reported once (below) so that round
    // prunes the archive they protected.
    BOOL appActive = [UIApplication sharedApplication]
        .applicationState == UIApplicationStateActive;
    for (NSString *path in
         _inFlightExemptionExpiries.allKeys) {
        NSDate *expiry = _inFlightExemptionExpiries[path];
        if (!LCUpdaterResolveContainedPathForIdentityKey(
                path, archiveDir)) {
            [self removeInFlightExemptionForPath:path];
            continue;
        }
        // While the app is not active the main queue may not
        // have registered the confirm/pending outcome yet
        // (suspension): renew instead of lapsing, so a
        // background/foreground prune cannot delete the IPA
        // out from under the queued registration.
        expiry = LCUpdaterExemptionRenewedExpiry(
            expiry, now, LCUpdaterInFlightRenewalGraceInterval,
            !appActive);
        if (![expiry isEqualToDate:
                _inFlightExemptionExpiries[path]]) {
            _inFlightExemptionExpiries[path] = expiry;
            [self persistInFlightExemptionsOnQueue];
        }
        addExpiry(path, expiry);
        if ([expiry timeIntervalSinceDate:now] > 0) {
            addPath(LCUpdaterArchiveExemptionInFlight, path);
        } else {
            [self removeInFlightExemptionForPath:path];
        }
    }
    // Pending background-download outcomes (archive + backup).
    NSDictionary<NSString *, NSNumber *> *pendingDates =
        [self pendingOutcomePathDatesAtDate:now];
    for (NSString *path in pendingDates) {
        addPath(LCUpdaterArchiveExemptionPendingOutcome, path);
        addExpiry(path, [NSDate dateWithTimeIntervalSince1970:
            pendingDates[path].doubleValue +
                LCUpdaterPendingDownloadOutcomeLifetime]);
    }
    // Expired pending records still report their expiry once,
    // so the wake at expiry prunes instead of stranding.
    NSDictionary *pendingRecords =
        [[NSUserDefaults standardUserDefaults]
            dictionaryForKey:
                @"LCAppUpdaterPendingDownloadOutcomes"];
    for (id identifier in pendingRecords) {
        NSDictionary *record = pendingRecords[identifier];
        if (![record isKindOfClass:[NSDictionary class]] ||
            ![record[@"success"] isKindOfClass:[NSNumber class]] ||
            ![record[@"success"] boolValue] ||
            ![record[@"createdAt"] isKindOfClass:[NSNumber class]]) {
            continue;
        }
        NSDate *expiry = [NSDate dateWithTimeIntervalSince1970:
            [record[@"createdAt"] doubleValue] +
                LCUpdaterPendingDownloadOutcomeLifetime];
        for (NSString *field in @[@"archivePath", @"backupPath"]) {
            NSString *path = record[field];
            if ([path isKindOfClass:[NSString class]] &&
                path.length) {
                addExpiry(path, expiry);
            }
        }
    }
    if (nextExpiry) {
        *nextExpiry = LCUpdaterNextExemptionExpiry(expiries, now);
    }
    if (expiredExemption) {
        BOOL expired = NO;
        for (NSUInteger i = 0; i < expiries.count; i++) {
            if ([expiries[i] timeIntervalSinceDate:now] <= 0 &&
                ![_handledExemptionExpiries
                    containsObject:expiryKeys[i]]) {
                [_handledExemptionExpiries addObject:expiryKeys[i]];
                expired = YES;
            }
        }
        *expiredExemption = expired;
    }
    return LCUpdaterArchiveExemptionsByPath(pathsByReason);
}

- (NSDictionary<NSString *, NSNumber *> *)
    exemptArchivePathsAtDate:(NSDate *)now {
    return [self exemptArchivePathsAtDate:now
                            finishedPaths:nil
                               nextExpiry:NULL
                         expiredExemption:NULL];
}

- (NSSet<NSString *> *)supersededBackupDesignationPathsForArchives:
        (NSArray<LCUpdaterArchivedIPA *> *)archives
        keep:(NSUInteger)keep
        exceptPath:(NSString *)exceptPath
        now:(NSDate *)now {
    NSDictionary<NSString *, NSDictionary *> *index =
        [self archiveIndexByFileName];
    NSMutableSet<NSString *> *designatedPaths = [NSMutableSet set];
    NSMutableSet<NSString *> *handedOffPaths = [NSMutableSet set];
    NSMutableArray<LCUpdaterArchivePlanEntry *> *entries =
        [NSMutableArray arrayWithCapacity:archives.count];
    for (LCUpdaterArchivedIPA *item in archives) {
        NSString *pathKey = LCUpdaterArchivePathKey(item.filePath);
        NSString *effectiveBundle =
            LCUpdaterEffectiveBundleForArchivedIPA(item);
        [entries addObject:[LCUpdaterArchivePlanEntry
            entryWithPath:pathKey
                 groupKey:effectiveBundle.length
                     ? effectiveBundle : item.appName
                     size:item.size]];
        NSArray<LCUpdaterBackupDesignation *> *records =
            LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
                index[LCUpdaterArchiveFileNameKey(item.fileName)]);
        for (LCUpdaterBackupDesignation *record in records) {
            if (LCUpdaterPreUpdateBackupDesignationExpired(
                    record.designatedSince, record.handoffDate,
                    now)) {
                continue;
            }
            [designatedPaths addObject:pathKey];
            if (record.handoffDate) {
                [handedOffPaths addObject:pathKey];
            }
        }
    }
    return LCUpdaterSupersededBackupDesignationPaths(
        entries, keep, designatedPaths, handedOffPaths,
        exceptPath.length
            ? LCUpdaterArchivePathKey(exceptPath) : nil);
}

- (BOOL)overRetentionForArchives:(NSArray<LCUpdaterArchivedIPA *> *)archives
                          exempt:(NSDictionary<NSString *, NSNumber *> *)exempt
                            keep:(NSUInteger)keep {
    NSMutableArray<LCUpdaterArchivePlanEntry *> *entries =
        [NSMutableArray arrayWithCapacity:archives.count];
    for (LCUpdaterArchivedIPA *item in archives) {
        NSString *effectiveBundle =
            LCUpdaterEffectiveBundleForArchivedIPA(item);
        LCUpdaterArchivePlanEntry *entry =
            [LCUpdaterArchivePlanEntry
                entryWithPath:LCUpdaterArchivePathKey(item.filePath)
                     groupKey:effectiveBundle.length
                         ? effectiveBundle : item.appName
                         size:item.size];
        entry.fileSystemPath = item.filePath;
        [entries addObject:entry];
    }
    // A superseded older backup's exemption must not gate the
    // prune round that clears its designation: discount paths
    // whose only exemption is that designation, or two
    // designated backups at keep 1 read as "nothing to prune"
    // forever and never converge.
    NSMutableSet<NSString *> *protectedPaths =
        [NSMutableSet setWithArray:exempt.allKeys];
    NSSet<NSString *> *superseded =
        [self supersededBackupDesignationPathsForArchives:archives
                                                     keep:keep
                                               exceptPath:nil
                                                      now:[NSDate date]];
    for (NSString *path in superseded) {
        if (exempt[path].unsignedIntegerValue ==
            LCUpdaterArchiveExemptionBackup) {
            [protectedPaths removeObject:path];
        }
    }
    return LCUpdaterPlanArchivePruning(
               entries, keep, LCUpdaterAppArchiveMaxBytes,
               protectedPaths, nil).count > 0;
}

- (NSTimeInterval)secondsUntilNextExpiry:(NSDate *)nextExpiry
                                     now:(NSDate *)now {
    NSTimeInterval seconds = nextExpiry
        ? [nextExpiry timeIntervalSinceDate:now] : INFINITY;
    for (NSString *path in _pruneRetryNextDates) {
        seconds = MIN(seconds,
            [_pruneRetryNextDates[path] timeIntervalSinceDate:now]);
    }
    return seconds;
}

- (NSDate *)nextExemptionExpiryAtDate:(NSDate *)now {
    NSDate *next = nil;
    [self exemptArchivePathsAtDate:now
                     finishedPaths:nil
                        nextExpiry:&next
                  expiredExemption:NULL];
    return next;
}

/// Queue-only: pending background-download outcome paths
/// (standardized) with creation times, for prune exemptions.
- (NSDictionary<NSString *, NSNumber *> *)
    standardizedPendingDates:(NSDictionary<NSString *, NSNumber *> *)dates {
    NSMutableDictionary<NSString *, NSNumber *> *standardized =
        [NSMutableDictionary dictionary];
    for (NSString *path in dates) {
        NSString *key = LCUpdaterArchivePathKey(path);
        NSNumber *existing = standardized[key];
        // Latest creation wins when two spellings of one path
        // merge (see LCUpdaterPendingOutcomeProtectedPathDates).
        if (!existing ||
            dates[path].doubleValue > existing.doubleValue) {
            standardized[key] = dates[path];
        }
    }
    return standardized;
}
- (NSDictionary *)pendingOutcomeRecords {
    return [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:@"LCAppUpdaterPendingDownloadOutcomes"];
}
- (NSDictionary<NSString *, NSNumber *> *)
    pendingOutcomePathDatesAtDate:(NSDate *)now {
    return [self standardizedPendingDates:
        LCUpdaterPendingOutcomeProtectedPathDates(
            [self pendingOutcomeRecords],
            now.timeIntervalSince1970)];
}
- (NSDictionary<NSString *, NSNumber *> *)
    pendingOutcomeArchivePathDatesAtDate:(NSDate *)now {
    return [self standardizedPendingDates:
        LCUpdaterPendingOutcomeArchivePathDates(
            [self pendingOutcomeRecords],
            now.timeIntervalSince1970)];
}
- (NSDictionary<NSString *, NSNumber *> *)
    pendingOutcomeBackupPathDatesAtDate:(NSDate *)now {
    return [self standardizedPendingDates:
        LCUpdaterPendingOutcomeBackupPathDates(
            [self pendingOutcomeRecords],
            now.timeIntervalSince1970)];
}
/// Queue-only: a failed prune delete is owed, not forgotten:
/// persist delete-pending (survives relaunch at keep 0),
/// schedule a backoff retry through the reconcile timer, and
/// refresh Download Manager so the row state is honest.
/// Retries stop at 20 attempts (delete-pending stays for the
/// next forced prune, which clears the counter); only the
/// first failure posts a change notification, so a permanently
/// undeletable file cannot churn the UI every backoff tick.
- (void)recordPruneDeleteFailureForPath:(NSString *)path
                                  error:(nullable NSError *)error {
    NSString *key = LCUpdaterArchivePathKey(path);
    if (!key.length) return;
    NSString *fsPath =
        LCUpdaterResolveContainedPathForIdentityKey(
            key, [self archiveDirectory]);
    [self setBackupDeletePending:YES
                     forFileName:(fsPath ?: path).lastPathComponent];
    NSUInteger attempts = MIN(
        _pruneRetryAttempts[key].unsignedIntegerValue + 1, 20);
    _pruneRetryAttempts[key] = @(attempts);
    if (attempts >= 20) {
        [_pruneRetryNextDates removeObjectForKey:key];
        LCUpdaterLog(@"Archive prune delete failed %lu times, "
                     @"retry stopped until forced prune: %@ (%@)",
                     (unsigned long)attempts,
                     key.lastPathComponent,
                     LCUpdaterLocalizedErrorMessage(error)
                         ?: @"unknown error");
        return;
    }
    NSTimeInterval backoff =
        LCUpdaterAutoDeleteRetryBackoff(attempts);
    _pruneRetryNextDates[key] = [NSDate
        dateWithTimeIntervalSinceNow:backoff];
    NSTimeInterval current = _desiredReconcileInterval > 0
        ? _desiredReconcileInterval : INFINITY;
    _desiredReconcileInterval =
        LCUpdaterNextReconcileInterval(current, backoff);
    [self syncReconcileTimerForPending:YES];
    if (attempts == 1) {
        [self postChangeNotification];
    }
    LCUpdaterLog(@"Archive prune delete failed, retry %lu "
                 @"scheduled: %@ (%@)",
                 (unsigned long)attempts, key.lastPathComponent,
                 LCUpdaterLocalizedErrorMessage(error)
                     ?: @"unknown error");
}
/// Queue-only: YES only when a retry is truly due. A future
/// retry keeps the timer alive (pending) but must not make
/// every reconcile tick prune — prune skips future-retry
/// paths, and the timer wakes at the retry date.
- (BOOL)pruneRetryDueAtDate:(NSDate *)now {
    for (NSString *path in _pruneRetryNextDates) {
        if ([_pruneRetryNextDates[path]
                timeIntervalSinceDate:now] <= 0) {
            return YES;
        }
    }
    return NO;
}
/// Queue-only: persist actual bundle -> source as an AUTO
/// binding for a proven install, per
/// LCUpdaterAutoBindingDecisionFor (declared nil/mismatch
/// creates, declared match only repoints a stale auto,
/// manual/tombstone never crossed). JSON sources bind by
/// canonical URL + app name (the name picks the listing
/// inside the shared source). Posts the alias-change refresh
/// when it changes anything: actual == declared records no
/// alias, so without this the new binding would not
/// reclassify the snapshot.
- (BOOL)autoBindProvenSourceKey:(nullable NSString *)sourceKey
              installedBundle:(nullable NSString *)installedBundle
               declaredBundle:(nullable NSString *)declaredBundle
                      appName:(nullable NSString *)appName
                      boundAt:(NSTimeInterval)boundAt {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSDictionary *existing =
        [service appBindingForBundleIdentifier:installedBundle];
    LCUpdaterAutoBindingDecision decision =
        LCUpdaterAutoBindingDecisionFor(
            existing, declaredBundle, installedBundle, sourceKey,
            LCUpdaterInstalledReleaseAliasUnlinkBlocks(
                installedBundle, sourceKey));
    if (decision == LCUpdaterAutoBindingDecisionNone) {
        return NO;
    }
    NSDictionary *binding = nil;
    NSString *label = nil;
    if ([sourceKey hasPrefix:@"gh:"]) {
        NSString *repo = [sourceKey substringFromIndex:3];
        label = repo;
        binding = @{
            @"kind": @"github",
            @"repo": repo,
            @"sourceName": [NSString stringWithFormat:
                @"GitHub \u00b7 %@", repo],
            @"appName": appName ?: @"",
        };
    } else if (appName.length ||
               (declaredBundle.length &&
                [declaredBundle caseInsensitiveCompare:
                    installedBundle] == NSOrderedSame)) {
        // Without the listing name a JSON binding is still
        // safe when the listing declares the installed
        // bundle: bound matching then requires that declared
        // bundle, never the source's first listing. This is
        // the fork -> official-JSON switch, where refusing
        // left the stale fork binding in place.
        label = [NSURL URLWithString:sourceKey].host ?: sourceKey;
        binding = @{
            @"kind": @"json",
            @"url": sourceKey,
            @"sourceName": label,
            @"appName": appName ?: @"",
        };
    } else {
        // A JSON binding without the listing name (and no
        // declared-bundle match to key on) would claim the
        // source's first listing; exact-asset alias
        // attribution covers this install instead.
        return NO;
    }
    BOOL changed = [service saveAutoAppBinding:binding
                       forBundleIdentifier:installedBundle
                                   boundAt:boundAt];
    if (changed) {
        LCUpdaterLog(@"Auto-bound %@ -> %@ (%@)",
                     installedBundle, label,
                     decision == LCUpdaterAutoBindingDecisionRepoint
                         ? @"repoint" : @"create");
        LCUpdaterPostInstalledReleaseAliasDidChange();
    }
    return changed;
}

/// File fingerprint recorded in the index at commit/adoption:
/// inode + mtime + size. An externally replaced file at the
/// same path (different inode, or rewritten in place) must not
/// inherit the entry's designation / delete-pending / identity.
static NSDictionary *LCUpdaterArchiveFileFingerprint(NSString *path) {
    struct stat info;
    if (!path.length ||
        lstat(path.fileSystemRepresentation, &info) != 0 ||
        !S_ISREG(info.st_mode)) {
        return nil;
    }
    return @{
        @"fileInode": @((unsigned long long)info.st_ino),
        @"fileMtime": @((double)info.st_mtimespec.tv_sec +
                        (double)info.st_mtimespec.tv_nsec / 1e9),
        @"fileSize": @((long long)info.st_size),
    };
}
static BOOL LCUpdaterIndexEntryHasFingerprint(NSDictionary *entry) {
    return LCUpdaterConfigNumberIsValid(entry[@"fileInode"]) &&
        LCUpdaterConfigNumberIsValid(entry[@"fileMtime"]) &&
        LCUpdaterConfigNumberIsValid(entry[@"fileSize"]) &&
        [(NSNumber *)entry[@"fileInode"] unsignedLongLongValue] > 0 &&
        [(NSNumber *)entry[@"fileMtime"] doubleValue] > 0 &&
        [(NSNumber *)entry[@"fileSize"] longLongValue] >= 0;
}
static BOOL LCUpdaterIndexEntryFingerprintMatches(
    NSDictionary *entry, NSDictionary *fingerprint) {
    if (!LCUpdaterIndexEntryHasFingerprint(entry) || !fingerprint) {
        return NO;
    }
    return [(NSNumber *)entry[@"fileInode"] unsignedLongLongValue] ==
            [(NSNumber *)fingerprint[@"fileInode"]
                unsignedLongLongValue] &&
        fabs([(NSNumber *)entry[@"fileMtime"] doubleValue] -
             [(NSNumber *)fingerprint[@"fileMtime"] doubleValue]) <
            0.001 &&
        [(NSNumber *)entry[@"fileSize"] longLongValue] ==
            [(NSNumber *)fingerprint[@"fileSize"] longLongValue];
}

/// Queue-only: record the current file fingerprint in its
/// index entry (at commit, when the bytes are known ours).
- (void)stampArchiveFingerprintForFileName:(NSString *)fileName
                                      path:(NSString *)path {
    NSDictionary *fingerprint =
        LCUpdaterArchiveFileFingerprint(path);
    if (!fileName.length || !fingerprint) {
        return;
    }
    [self.archiveStore updateIndexEntryForFileName:fileName
                                            fields:fingerprint
                                      removingKeys:@[]];
}

/// Queue-only: drop index entries whose file is gone or was
/// replaced externally, so designation / delete-pending /
/// identity state is never inherited by a different file at
/// the same path or a later same-name file. Legacy entries
/// adopt the current fingerprint once, unless the recorded
/// actual size already proves the bytes changed.
- (void)sweepArchiveIndexFingerprintsOnQueue {
    BOOL droppedVisibleState = NO;
    NSString *archiveDir = [self archiveDirectory];
    for (id item in [self.archiveStore indexEntries]) {
        NSDictionary *entry = LCSafeDictionary(item);
        NSString *fileName = LCSafeString(entry[@"file"]);
        if (!entry || !fileName.length ||
            ![fileName.lastPathComponent isEqualToString:fileName]) {
            continue;
        }
        NSString *path = [archiveDir
            stringByAppendingPathComponent:fileName];
        NSDictionary *fingerprint =
            LCUpdaterArchiveFileFingerprint(path);
        // No recorded actual size (legacy/minimal entry, e.g.
        // a delete-pending or backup-designation entry created
        // for an unindexed archive) proves nothing about the
        // bytes: adopt/keep, never drop the entry and its
        // designation with it.
        BOOL recordedSizeMatches = LCUpdaterRecordedSizeMatches(
            entry[@"actualSize"],
            fingerprint
                ? [(NSNumber *)fingerprint[@"fileSize"]
                      longLongValue]
                : -1);
        LCUpdaterArchiveIndexFingerprintAction action =
            LCUpdaterArchiveIndexFingerprintActionFor(
                fingerprint != nil,
                LCUpdaterIndexEntryHasFingerprint(entry),
                LCUpdaterIndexEntryFingerprintMatches(entry,
                                                      fingerprint),
                recordedSizeMatches);
        switch (action) {
            case LCUpdaterArchiveIndexFingerprintKeep:
                break;
            case LCUpdaterArchiveIndexFingerprintAdopt:
                [self stampArchiveFingerprintForFileName:fileName
                                                    path:path];
                break;
            case LCUpdaterArchiveIndexFingerprintDropEntry: {
                NSString *key = LCUpdaterArchivePathKey(path);
                if (fingerprint &&
                    ![self aliasRecordPendingForHandoff:
                          _handoffs[key] atDate:[NSDate date]]) {
                    // A different file sits at our path: its
                    // bytes are not ours to delete or attribute.
                    // An alias-pending record stays for the
                    // recording alone.
                    [_handoffs removeObjectForKey:key];
                }
                [self removeArchiveIndexForFileName:fileName];
                droppedVisibleState = YES;
                LCUpdaterLog(@"Archive index dropped (%@): %@",
                             fingerprint ? @"file replaced externally"
                                         : @"file missing",
                             fileName);
                break;
            }
        }
    }
    // Handoffs for unindexed archives carry their own
    // fingerprint: a replaced file drops the handoff instead
    // of being auto-deleted as if it were the handed-off IPA.
    for (NSString *path in _handoffs.allKeys) {
        LCUpdaterInstallHandoff *handoff = _handoffs[path];
        if (!handoff.fileFingerprint.count) {
            continue;
        }
        NSString *fsPath =
            LCUpdaterResolveContainedPathForIdentityKey(
                path, archiveDir);
        NSDictionary *fingerprint = fsPath
            ? LCUpdaterArchiveFileFingerprint(fsPath) : nil;
        if (fingerprint &&
            !LCUpdaterIndexEntryFingerprintMatches(
                handoff.fileFingerprint, fingerprint) &&
            ![self aliasRecordPendingForHandoff:handoff
                                         atDate:[NSDate date]]) {
            [_handoffs removeObjectForKey:path];
            droppedVisibleState = YES;
            LCUpdaterLog(@"Install handoff dropped "
                         @"(file replaced externally): %@",
                         path.lastPathComponent);
        }
    }
    if (droppedVisibleState) {
        // An externally deleted/replaced archive changes what
        // Downloads shows (row, backup flag, protection): post
        // the structural change so the list refreshes instead
        // of keeping the stale row until an unrelated change.
        [self postChangeNotification];
    }
}

/// Queue-only retention re-evaluation after the last backup
/// designation goes away (release, expiry, or a deferred
/// delete-pending retry): a prior confirmed install at keep 0
/// deletes the backup now instead of stranding it (keep-0
/// pruning alone never deletes archives); otherwise ordinary
/// keep-count/cap pruning applies again. Returns YES when the
/// file was deleted.
- (BOOL)reevaluateBackupRetentionForFileName:(NSString *)fileName
                                        path:(NSString *)path {
    // Retention may delete this file on the index's say-so:
    // sweep first so an externally replaced file never
    // inherits the old entry's delete-pending/designation.
    [self sweepArchiveIndexFingerprintsOnQueue];
    NSDictionary *entry =
        [self.archiveStore indexEntryForFileName:fileName];
    if (!entry) {
        return NO;
    }
    NSDate *now = [NSDate date];
    NSArray<LCUpdaterBackupDesignation *> *records =
        LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(entry);
    BOOL designationPending =
        LCUpdaterBackupDesignationsPending(records, now);
    BOOL deletePending =
        LCUpdaterIndexEntryBackupDeletePending(entry);
    LCUpdaterBackupReleaseRetention action =
        LCUpdaterBackupReleaseRetentionAction(
            LCUpdaterAppArchiveKeepCount(), deletePending,
            designationPending,
            [self handoffBlocksBackupDeleteAtPath:path now:now]);
    switch (action) {
        case LCUpdaterBackupReleaseRetentionKeepProtected:
            return NO;
        case LCUpdaterBackupReleaseRetentionDeleteDeferred:
            LCUpdaterLog(@"Pre-update backup delete deferred "
                         @"(pending handoff): %@", fileName);
            return NO;
        case LCUpdaterBackupReleaseRetentionDelete: {
            NSString *key = LCUpdaterArchivePathKey(path);
            // Delete-pending retries share the prune-delete
            // backoff and 20-attempt cap: retrying on every
            // reconcile tick bypassed both and could attempt
            // the delete every second forever. A forced prune
            // clears the counter and retries immediately.
            if (_pruneRetryAttempts[key].unsignedIntegerValue >=
                    20 ||
                [_pruneRetryNextDates[key]
                    timeIntervalSinceDate:now] > 0) {
                return NO;
            }
            NSError *rawError = nil;
            NSString *fsPath =
                LCUpdaterPathIsContainedInDirectory(
                    path.stringByStandardizingPath,
                    [self archiveDirectory], YES)
                ? path.stringByStandardizingPath
                : LCUpdaterResolveContainedPathForIdentityKey(
                      key, [self archiveDirectory]);
            if (!fsPath) {
                // No contained spelling: truly missing cleans
                // up below; present-but-unsafe (symlink,
                // identity mismatch) must not silently
                // succeed and drop the index over a live file.
                struct stat presentStat;
                if (lstat(path.stringByStandardizingPath
                              .fileSystemRepresentation,
                          &presentStat) == 0) {
                    rawError = [NSError
                        errorWithDomain:NSPOSIXErrorDomain
                                   code:EPERM userInfo:nil];
                    [self recordPruneDeleteFailureForPath:key
                                                    error:rawError];
                    LCUpdaterLog(
                        @"Pre-update backup delete refused "
                        @"(containment identity mismatch): %@",
                        fileName);
                    return NO;
                }
            }
            if ((fsPath &&
                 LCUpdaterRemoveContainedRegularFile(
                    fsPath, [self archiveDirectory], &rawError)) ||
                !fsPath ||
                LCUpdaterClassifyArchiveDeleteError(rawError) ==
                    LCUpdaterArchiveDeleteFailureNotFound) {
                [self removeArchiveIndexForFileName:fileName];
                [_handoffs removeObjectForKey:key];
                [_pruneRetryAttempts removeObjectForKey:key];
                [_pruneRetryNextDates removeObjectForKey:key];
                [self removeInFlightExemptionForPath:key];
                LCUpdaterLog(@"Pre-update backup deleted after "
                             @"designation release (keep 0): %@",
                             fileName);
                [self postChangeNotification];
                return YES;
            }
            [self recordPruneDeleteFailureForPath:key
                                            error:rawError];
            LCUpdaterLog(@"Pre-update backup delete deferred "
                         @"(keep 0): %@ (%@)", fileName,
                         LCUpdaterLocalizedErrorMessage(rawError)
                             ?: @"unknown error");
            return NO;
        }
        case LCUpdaterBackupReleaseRetentionPrune:
        default:
            // Keep count above 0: ordinary retention for now,
            // but the confirmed-install delete-pending flag
            // stays dormant — lowering keep to 0 later must
            // still delete this archive instead of stranding
            // it forever.
            [self pruneArchivesExceptPath:nil];
            return NO;
    }
}

/// Queue-only commit-destination protection, with stale-index
/// self-healing: a backup designation whose file was deleted
/// externally can never confirm, so its index entry is dropped
/// instead of blocking this commit slot forever; designations
/// that all expired unhanded are cleared the same way. A
/// present backup file with a pending designation, a
/// backup-linked update archive, and a retained handoff record
/// still protect the destination exactly as before.
- (BOOL)commitDestinationProtectedAtPath:(NSString *)destinationPath {
    NSString *archiveDir = [self archiveDirectory];
    NSString *key = LCUpdaterArchivePathKey(destinationPath);
    NSString *fileName = key.lastPathComponent;
    NSDate *now = [NSDate date];
    // A confirm card on screen, a pending background-download
    // outcome, an in-flight exemption awaiting its confirm
    // registration, or a pending alias recording all reference
    // this exact archive: committing over it would hand those
    // flows bytes the user never confirmed (or erase the file
    // a notification tap is about to install). The unified
    // exemption map is the same set prune honors; the backup
    // and handoff reasons get their detailed handling below.
    NSUInteger exemptReasons =
        [self exemptArchivePathsAtDate:now][key]
            .unsignedIntegerValue;
    if (exemptReasons &
        (LCUpdaterArchiveExemptionConfirm |
         LCUpdaterArchiveExemptionPendingOutcome |
         LCUpdaterArchiveExemptionInFlight |
         LCUpdaterArchiveExemptionAliasPending)) {
        return YES;
    }
    // A designated pre-update backup is never overwritten by a
    // re-download of the same slot while its install is
    // pending; commit would also drop the index flag.
    NSDictionary *entry =
        [self.archiveStore indexEntryForFileName:fileName];
    NSArray<LCUpdaterBackupDesignation *> *records =
        LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(entry);
    BOOL pending =
        LCUpdaterBackupDesignationsPending(records, now);
    LCUpdaterStaleBackupIndexAction action =
        LCUpdaterStaleBackupIndexActionFor(
            LCUpdaterPathIsContainedInDirectory(
                destinationPath.stringByStandardizingPath,
                archiveDir, YES),
            pending);
    if (action == LCUpdaterStaleBackupIndexProtect) {
        return YES;
    }
    if (action == LCUpdaterStaleBackupIndexDropEntry) {
        LCUpdaterLog(@"Stale backup index dropped (backup file "
                     @"missing): %@", fileName);
        [self removeArchiveIndexForFileName:fileName];
    } else if (records.count) {
        NSArray<LCUpdaterBackupDesignation *> *remaining =
            LCUpdaterBackupDesignationsByExpiring(records, now);
        if (remaining.count != records.count) {
            [self writeBackupDesignations:remaining
                              forFileName:fileName];
        }
    }
    LCUpdaterInstallHandoff *handoff = _handoffs[key];
    // Backup-linked: this file is the update archive a flagged
    // backup's designation points at, or the handoff's own
    // backup is still flagged. Either way confirmation reads
    // this exact content, so a same-slot re-download must not
    // replace it while the designation stands — even after the
    // handoff record itself has decayed or been dropped.
    BOOL backupLinked = NO;
    for (id item in [self.archiveStore indexEntries]) {
        NSDictionary *candidate = LCSafeDictionary(item);
        NSString *candidateFile =
            LCSafeString(candidate[@"file"]);
        if (!candidate || !candidateFile.length ||
            ![candidateFile.lastPathComponent
                isEqualToString:candidateFile]) {
            continue;
        }
        NSArray<LCUpdaterBackupDesignation *> *candidateRecords =
            LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
                candidate);
        BOOL candidatePending =
            LCUpdaterBackupDesignationsPending(candidateRecords, now);
        NSString *candidatePath = [archiveDir
            stringByAppendingPathComponent:candidateFile];
        LCUpdaterStaleBackupIndexAction candidateAction =
            LCUpdaterStaleBackupIndexActionFor(
                LCUpdaterPathIsContainedInDirectory(
                    candidatePath, archiveDir, YES),
                candidatePending);
        if (candidateAction ==
            LCUpdaterStaleBackupIndexDropEntry) {
            LCUpdaterLog(@"Stale backup index dropped (backup "
                         @"file missing): %@", candidateFile);
            [self removeArchiveIndexForFileName:candidateFile];
            continue;
        }
        if (candidateAction == LCUpdaterStaleBackupIndexIgnore) {
            if (candidateRecords.count) {
                NSArray<LCUpdaterBackupDesignation *> *remaining =
                    LCUpdaterBackupDesignationsByExpiring(
                        candidateRecords, now);
                if (remaining.count != candidateRecords.count) {
                    [self writeBackupDesignations:remaining
                                      forFileName:candidateFile];
                }
            }
            continue;
        }
        if (handoff.backupFile.length &&
            [LCUpdaterArchiveFileNameKey(candidateFile)
                isEqualToString:LCUpdaterArchiveFileNameKey(
                                    handoff.backupFile)]) {
            backupLinked = YES;
            break;
        }
        for (LCUpdaterBackupDesignation *record in
             candidateRecords) {
            if ([LCUpdaterArchiveFileNameKey(record.updateFile)
                    isEqualToString:
                        LCUpdaterArchiveFileNameKey(fileName)]) {
                backupLinked = YES;
                break;
            }
        }
        if (backupLinked) {
            break;
        }
    }
    if (!handoff) {
        return backupLinked;
    }
    // A retained record still acts on this path past protection
    // expiry — completed (deferred keep-0 delete), grace-window,
    // backup-linked, final-scan or ambiguous-finished retry —
    // so the destination stays protected until the record
    // drops/decays, not just while it is unexpired. Otherwise
    // the old record would delete or misattribute the new bytes.
    BOOL finalScanPending = !handoff.completed &&
        LCUpdaterHandoffFinalMarkerScanPending(
            handoff.handoffDate, handoff.bundleIdentifier, now,
            _lastMarkerScanDate, LCUpdaterAliasAttributionWindow,
            LCUpdaterAppArchiveKeepCount() == 0 ||
                (!handoff.aliasRecorded &&
                 LCUpdaterReleaseAliasKey(
                     handoff.bundleIdentifier, handoff.sourceKey,
                     handoff.declaredVersion, handoff.declaredBuild,
                     handoff.assetKey).length > 0));
    // Protection runs the full prune-protection window: a
    // same-slot re-download must not overwrite the IPA while
    // LiveContainer's replace prompt may still read it, long
    // after the attribution window ends.
    return LCUpdaterHandoffProtectsCommitDestination(
        handoff.handoffDate, handoff.bundleIdentifier, now,
        LCUpdaterHandoffPruneProtectionInterval, 0,
        handoff.completed,
        backupLinked, finalScanPending, handoff.ambiguousFinished);
}

/// Bundle recorded in the archive index / provenance slot:
/// the source-declared bundle when known (@"" = declared
/// none), never the effective installed bundle the flow
/// keyed on. Stamping the installed bundle made a
/// declared-nil/mismatched source look declared-correct, so
/// auto-binding/self-heal skipped it and a repack fell back
/// to "No matching source" (#32). Legacy requests with no
/// declared field fall back to the effective bundle.
static NSString *LCUpdaterIndexBundleForDeclared(
    NSString *declaredBundleIdentifier,
    NSString *effectiveBundleIdentifier) {
    if (declaredBundleIdentifier) {
        return declaredBundleIdentifier.length
            ? declaredBundleIdentifier : nil;
    }
    return effectiveBundleIdentifier;
}

- (nullable LCUpdaterArchiveIdentity *)identityForRequest:(LCUpdaterAppDownloadRequest *)request {
    if (!request) {
        return nil;
    }
    // Local import: identity keys on the stable content
    // identity URL (its own source context); the fetch
    // policy for the picked file is judged separately in
    // downloadAppOnQueue.
    NSURL *identityURL = request.identityURL;
    LCUpdaterDownloadURLPolicyResult *policy = identityURL
        ? LCUpdaterEvaluateArchiveDownloadURL(identityURL, identityURL, NO)
        : LCUpdaterEvaluateArchiveDownloadURL(request.remoteURL, request.sourceURL, request.sourceIsGitHub);
    if (!policy.allowed || !policy.resolvedURL) {
        return nil;
    }
    LCUpdaterArchiveIdentity *identity =
        [LCUpdaterArchiveIdentity identityWithAppName:request.appName
                                     bundleIdentifier:
                                         LCUpdaterIndexBundleForDeclared(
                                             request.declaredBundleIdentifier,
                                             request.bundleIdentifier)
                                              version:request.version
                                            sourceURL:identityURL ?: request.sourceURL
                                          downloadURL:policy.resolvedURL
                                       downloadScheme:policy.resolvedURL.scheme];
    [self stampAliasMetadataOnIdentity:identity
                             sourceKey:request.sourceKey
                        archiveVersion:request.version];
    return identity;
}

/// Alias-recording metadata for the archive index record:
/// source key + declared version/build split from the archive
/// version ("1.2.7 (7)") + asset identity (canonical download
/// URL). Not part of the provenance slot identity.
- (void)stampAliasMetadataOnIdentity:(LCUpdaterArchiveIdentity *)identity
                           sourceKey:(NSString *)sourceKey
                      archiveVersion:(NSString *)archiveVersion {
    if (!identity) {
        return;
    }
    identity.sourceKey = LCUpdaterNormalizedSourceKey(sourceKey)
        ?: LCUpdaterSourceKeyFromCanonicalSourceURL(
               identity.canonicalSourceURL);
    NSString *declaredClean = nil;
    NSString *declaredBuild = nil;
    LCUpdaterSplitArchiveVersion(archiveVersion, &declaredClean,
                                 &declaredBuild);
    identity.declaredVersion =
        declaredClean.length ? declaredClean : nil;
    identity.declaredBuild = declaredBuild;
    identity.assetKey = identity.canonicalDownloadURL;
}

- (nullable LCUpdaterArchiveIdentity *)identityForDownload:(LCUpdaterAppDownload *)download {
    if (!download) {
        return nil;
    }
    NSURL *identityURL = download.identityURL;
    LCUpdaterDownloadURLPolicyResult *policy = identityURL
        ? LCUpdaterEvaluateArchiveDownloadURL(identityURL, identityURL, NO)
        : LCUpdaterEvaluateArchiveDownloadURL(download.remoteURL, download.sourceURL, download.sourceIsGitHub);
    if (!policy.allowed || !policy.resolvedURL) {
        return nil;
    }
    LCUpdaterArchiveIdentity *identity =
        [LCUpdaterArchiveIdentity identityWithAppName:download.appName
                                     bundleIdentifier:
                                         LCUpdaterIndexBundleForDeclared(
                                             download.declaredBundleIdentifier,
                                             download.bundleIdentifier)
                                              version:download.version
                                            sourceURL:identityURL ?: download.sourceURL
                                          downloadURL:policy.resolvedURL
                                       downloadScheme:policy.resolvedURL.scheme];
    [self stampAliasMetadataOnIdentity:identity
                             sourceKey:download.sourceKey
                        archiveVersion:download.version];
    return identity;
}

- (nullable NSString *)provenanceKeyForIdentity:(LCUpdaterArchiveIdentity *)identity {
    return identity.isValid ? identity.provenanceDigest : nil;
}

/// A crash during async verification (S7) can leave a ".part" staging
/// file behind; it is never listed or counted, but clean it up so it
/// cannot accumulate. Must be called on _queue.
- (void)removeStaleStagingFiles {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [self archiveDirectory];
    // Parked staged downloads journal their .part in the
    // resume map (route-A part2 m4); those are explicit
    // user pauses, not crash residue.
    NSMutableSet<NSString *> *journaled = [NSMutableSet set];
    NSDictionary *map = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
    for (id key in map ?: @{}) {
        NSDictionary *entry = LCSafeDictionary(map[key]);
        if (LCSafeDictionary(entry[@"staged"])) {
            NSString *file = LCSafeString(entry[@"file"]);
            if (file.length) {
                // Folded key, like every other archive-name
                // lookup: a journal spelling differing from
                // disk only in case/NFC still protects its
                // parked .part from this sweep.
                [journaled addObject:
                    LCUpdaterArchiveFileNameKey(file)];
            }
        }
    }
    for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil] ?: @[]) {
        if ([name hasSuffix:@".part"] &&
            ![journaled containsObject:
                LCUpdaterArchiveFileNameKey(name)]) {
            NSString *path = [dir stringByAppendingPathComponent:name];
            LCUpdaterRemoveContainedRegularFile(path, dir, nil);
        }
    }
}

/// CacheLock-guarded declared-size record for the single-
/// connection delegate's synchronous limit checks. Keyed
/// by taskIdentifier (unique per session); removed when
/// the task unregisters so a reused identifier never
/// inherits a stale declaration.
- (void)noteSingleTask:(NSURLSessionDownloadTask *)task
         declaredBytes:(int64_t)declaredBytes {
    if (!task) {
        return;
    }
    [_cacheLock lock];
    _singleTaskDeclaredBytes[@(task.taskIdentifier)] =
        @(declaredBytes);
    [_cacheLock unlock];
}

- (void)forgetSingleTask:(nullable NSURLSessionDownloadTask *)task {
    if (!task) {
        return;
    }
    [_cacheLock lock];
    [_singleTaskDeclaredBytes
        removeObjectForKey:@(task.taskIdentifier)];
    [_cacheLock unlock];
}

/// Re-attach to tasks still alive in this session (only possible when
/// the manager is recreated in the same process — the singleton normally
/// lives as long as LiveContainer does). A task whose URL matches a
/// restored paused download is re-linked to it; anything else is
/// cancelled, so a stray task can never download to nowhere.
- (void)reconnectInFlightTasks {
    __weak typeof(self) weakSelf = self;
    [_session getTasksWithCompletionHandler:^(NSArray<NSURLSessionDataTask *> *dataTasks,
                                             NSArray<NSURLSessionUploadTask *> *uploadTasks,
                                             NSArray<NSURLSessionDownloadTask *> *downloadTasks) {
        LCUpdaterAppDownloadManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        dispatch_async(strongSelf->_queue, ^{
            for (NSURLSessionDownloadTask *task in downloadTasks) {
                NSString *key = task.taskDescription;
                LCUpdaterAppDownload *download = key.length ? strongSelf->_byURL[key] : nil;
                if (download && download.state == LCUpdaterAppDownloadStatePaused) {
                    download.task = task;
                    download.state = LCUpdaterAppDownloadStateDownloading;
                    strongSelf->_byTask[task] = download;
                    [strongSelf noteSingleTask:task
                                 declaredBytes:download.expectedSize.longLongValue];
                    LCUpdaterLog(@"Download reconnected: %@ %@", download.appName, download.version);
                } else {
                    [task cancel];
                }
            }
            (void)dataTasks;
            (void)uploadTasks;
        });
    }];
}

#pragma mark - Requests (token rule)

/// Same token rule as the self-update session: the saved GitHub token
/// only ever goes to https://api.github.com. Direct IPA links go to
/// arbitrary hosts and must never carry it (the redirect delegate
/// strips it again if a redirect leaves api.github.com).
- (NSMutableURLRequest *)requestForURL:(NSURL *)url {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = @"GET";
    [request setValue:@"*/*" forHTTPHeaderField:@"Accept"];
    NSString *token = [[LCUpdaterService sharedService] gitHubToken];
    BOOL isGitHubAPI = [url.scheme.lowercaseString isEqualToString:@"https"] &&
                       [url.host.lowercaseString isEqualToString:@"api.github.com"] &&
                       (!url.port || url.port.integerValue == 443);
    if (isGitHubAPI && token.length) {
        [request setValue:[NSString stringWithFormat:@"Bearer %@", token] forHTTPHeaderField:@"Authorization"];
    }
    return request;
}

/// The URL a fresh request must actually fetch: the download
/// policy's resolved URL (http upgraded to https, relative
/// resolved), not the raw remoteURL. Identity/canonical forms
/// already used the resolved URL, but the initial single task
/// and range probe fetched remoteURL verbatim, so an http
/// download URL went out in cleartext despite the policy.
/// Restored paused downloads benefit too: their stored URL is
/// re-resolved here instead of trusted as-is.
- (NSURL *)effectiveDownloadURLForDownload:(LCUpdaterAppDownload *)download {
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterEvaluateArchiveDownloadURL(download.remoteURL,
                                            download.sourceURL,
                                            download.sourceIsGitHub);
    return policy.allowed && policy.resolvedURL
        ? policy.resolvedURL
        : download.remoteURL;
}

/// Range request: same token rule as requestForURL:, plus the
/// Range header and identity encoding (a gzip-encoded range body
/// would not line up with byte offsets). If-Range pins the
/// resource version the probe measured: if it changed, the server
/// answers 200 and the chunk validation falls back to single.
- (NSMutableURLRequest *)rangeRequestForDownload:(LCUpdaterAppDownload *)download
                                     rangeHeader:(NSString *)rangeHeader {
    NSMutableURLRequest *request = [self
        requestForURL:download.multiResolvedURL ?:
                      [self effectiveDownloadURLForDownload:download]];
    [request setValue:rangeHeader forHTTPHeaderField:@"Range"];
    [request setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
    // If-Range requires a strong validator: a weak ETag must
    // never be sent (a compliant server answers 200, a lax one
    // may splice versions), so fall through to Last-Modified.
    NSString *usableETag = LCUpdaterRangeUsableETag(download.multiETag);
    if (usableETag.length) {
        [request setValue:usableETag forHTTPHeaderField:@"If-Range"];
    }
    return request;
}

- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    __block LCUpdaterAppDownload *download = nil;
    dispatch_sync(_queue, ^{
        download = self->_byTask[(NSURLSessionDownloadTask *)task];
        if (!download && [task isKindOfClass:[NSURLSessionDataTask class]]) {
            download = self->_byDataTask[(NSURLSessionDataTask *)task].download;
        }
    });
    BOOL hopOK = LCUpdaterHTTPRedirectAllowed(
        response.URL ?: task.originalRequest.URL, request.URL);
    BOOL dnsOK = LCUpdaterURLHostResolvesOnlyPublic(request.URL);
    BOOL limitOK = LCUpdaterRedirectHopWithinLimit(task);
    LCUpdaterLog(@"Redirect %ld %@ -> %@ hop=%d dns=%d limit=%d",
                 (long)response.statusCode,
                 response.URL.host ?: @"?",
                 request.URL.host ?: @"?",
                 hopOK, dnsOK, limitOK);
    if (!hopOK || !dnsOK || !limitOK) {
        // A public download must not bounce at a private /
        // loopback target, downgrade https -> http, or land
        // on a public name that resolves into the LAN (DNS
        // rebinding); the loopback plaintext exemption is
        // for the user-configured initial URL only (SSRF).
        if (download) {
            dispatch_sync(_queue, ^{
                download.finishError = LCUpdaterDownloadErrorWithKey(@"Download unavailable", nil);
            });
        }
        completionHandler(nil);
        return;
    }
    if (download) {
        LCUpdaterDownloadURLPolicyResult *policy =
            LCUpdaterEvaluateArchiveDownloadURL(request.URL, download.sourceURL, download.sourceIsGitHub);
        if (!policy.allowed) {
            dispatch_sync(_queue, ^{
                download.finishError = LCUpdaterDownloadErrorWithKey(@"Download unavailable", nil);
            });
            completionHandler(nil);
            return;
        }
    }
    NSMutableURLRequest *next = [request mutableCopy];
    if (download) {
        // Apply the policy's resolved URL, not just its
        // verdict (https -> http hops were refused above;
        // this normalizes the surviving hop).
        LCUpdaterDownloadURLPolicyResult *policy =
            LCUpdaterEvaluateArchiveDownloadURL(request.URL, download.sourceURL, download.sourceIsGitHub);
        if (policy.resolvedURL) {
            next.URL = policy.resolvedURL;
        }
    }
    BOOL api = [next.URL.scheme.lowercaseString isEqualToString:@"https"] &&
               [next.URL.host.lowercaseString isEqualToString:@"api.github.com"] &&
               (!next.URL.port || next.URL.port.integerValue == 443);
    if (!api) {
        [next setValue:nil forHTTPHeaderField:@"Authorization"];
    }
    completionHandler(next);
}

#pragma mark - Archive paths

- (NSString *)archiveDirectory {
    return [[LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:@"LCAppUpdaterDownloads"];
}

- (NSString *)resumeDataDirectory {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *dir = caches.firstObject ?: NSTemporaryDirectory();
    return [dir stringByAppendingPathComponent:kResumeDataDirectoryName];
}

/// Resume blobs archive the request that produced them, so the
/// directory is owner-only (0700) however it was created: an
/// existing directory from before this hardening is tightened
/// in place, not just fresh ones.
- (NSString *)ensureResumeDataDirectory {
    NSString *dir = [self resumeDataDirectory];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES
                   attributes:@{NSFilePosixPermissions: @(0700)}
                        error:nil];
    // The journal directory itself must be a real
    // directory: a planted symlink leaf would redirect
    // every resume blob/partial write and read outside
    // Caches. Refuse (nil) instead of following it;
    // callers fail the pause/resume, never the target.
    struct stat dirStat;
    if (lstat(dir.fileSystemRepresentation, &dirStat) != 0 ||
        !S_ISDIR(dirStat.st_mode)) {
        LCUpdaterLog(
            @"Resume directory is not a real directory; "
            @"refusing to use it");
        return nil;
    }
    [fm setAttributes:@{NSFilePosixPermissions: @(0700)}
         ofItemAtPath:dir error:nil];
    return dir;
}

/// 0600 + complete-until-first-unlock protection for one resume
/// file (blob or multi partial). Applied after the write (an
/// atomic write renames a temp file over the target, dropping
/// attributes set beforehand) and to pre-existing files at
/// restore time.
- (void)hardenResumeFileAtPath:(NSString *)path {
    if (!path.length) {
        return;
    }
    // Never follow a symlink leaf: setAttributes would chmod /
    // re-protect the link TARGET outside the resume directory.
    // Pin the inode with O_NOFOLLOW and fchmod that fd; a
    // non-regular leaf (symlink, directory, fifo) is left alone
    // for the restore validation / orphan sweep to drop.
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st) != 0 ||
        !S_ISREG(st.st_mode)) {
        return;
    }
    int fd = open(path.fileSystemRepresentation,
                  O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        return;
    }
    struct stat fdStat;
    if (fstat(fd, &fdStat) == 0 && S_ISREG(fdStat.st_mode) &&
        fdStat.st_ino == st.st_ino) {
        fchmod(fd, 0600);
#if defined(F_SETPROTECTIONCLASS) && defined(PROTECTION_CLASS_C)
        fcntl(fd, F_SETPROTECTIONCLASS, PROTECTION_CLASS_C);
#endif
    }
    close(fd);
#if !defined(F_SETPROTECTIONCLASS) || !defined(PROTECTION_CLASS_C)
    // No fd protection API: set it by path only while the leaf
    // is still the same regular inode just pinned above.
    struct stat again;
    if (lstat(path.fileSystemRepresentation, &again) == 0 &&
        S_ISREG(again.st_mode) && again.st_ino == st.st_ino) {
        [[NSFileManager defaultManager] setAttributes:@{
            NSFileProtectionKey:
                NSFileProtectionCompleteUntilFirstUserAuthentication,
        } ofItemAtPath:path error:nil];
    }
#endif
}

/// YES when the task's request carries a credential a resume
/// blob would archive verbatim: an Authorization (or Cookie)
/// header, or a credential-bearing URL — the original URL, or
/// the current one after a redirect to a signed asset URL.
/// Such downloads pause without a persisted blob and restart
/// from scratch on resume; the token is re-added by
/// requestForURL: at that point, never read back from disk.
- (BOOL)taskRequestCarriesCredentials:(NSURLSessionTask *)task {
    for (NSURLRequest *request in @[task.originalRequest ?: [NSNull null],
                                    task.currentRequest ?: [NSNull null]]) {
        if (![request isKindOfClass:[NSURLRequest class]]) {
            continue;
        }
        if ([request valueForHTTPHeaderField:@"Authorization"].length ||
            [request valueForHTTPHeaderField:@"Cookie"].length ||
            LCUpdaterURLCarriesCredentials(request.URL)) {
            return YES;
        }
    }
    return NO;
}

/// Split an archive file name into lossy display strings. The pure parser
/// recognizes origin slots as well as legacy forms, so index loss cannot
/// strand origin archives outside list/prune grouping.
+ (void)parseArchiveFileName:(NSString *)fileName appName:(NSString **)appName version:(NSString **)version {
    LCUpdaterParseArchiveFileName(fileName, appName, version);
}

/// File-name key -> full index entry, from UserDefaults.
/// Keyed by LCUpdaterArchiveFileNameKey (NFC + lowercase):
/// the index spelling and the disk spelling may differ by
/// case or normalization for the same file, and an exact
/// map silently dropped its bundle/backup metadata in
/// scan (route-A part2 M2). Lookups must key the same way.
/// The directory scan is authoritative for what exists;
/// the index only adds metadata the file name cannot carry.
- (NSDictionary<NSString *, NSDictionary *> *)archiveIndexByFileName {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    for (id item in [self.archiveStore indexEntries]) {
        NSDictionary *d = LCSafeDictionary(item);
        NSString *file = LCSafeString(d[@"file"]);
        if (file.length) {
            map[LCUpdaterArchiveFileNameKey(file)] = d;
        }
    }
    return map;
}

/// Index entry for an archived file name, or nil.
- (nullable NSDictionary *)archiveIndexEntryForFileName:(NSString *)fileName {
    if (!fileName.length) {
        return nil;
    }
    return [self.archiveStore indexEntryForFileName:fileName];
}

- (void)removeArchiveIndexForFileName:(NSString *)fileName {
    [self.archiveStore removeIndexEntryForFileName:fileName];
}

- (void)removeArchiveIndexForFileNames:(NSSet<NSString *> *)fileNames {
    [self.archiveStore removeIndexEntriesForFileNames:fileNames];
}

/// Queue-only: learn a legacy archive's actual internal
/// identity from the package and backfill it into the index
/// (and onto `item`), whatever bundle the index declares.
/// Gating the read on the declared bundle matching the wanted
/// app stranded exactly the #32 archives — index declares Y,
/// IPA actually is the installed X — so they never appeared
/// as X's rollback/backup candidate and their direction was
/// judged by the declared tag. Bounded: a complete identity
/// is never re-read, the backfill makes the read once-ever
/// for indexed archives, and an in-memory stamp cache
/// (path+size+mtime) keeps unindexed/unreadable archives from
/// being re-read on every scan; a replaced file re-reads.
- (void)backfillActualIdentityForArchivedIPA:
    (LCUpdaterArchivedIPA *)item {
    if (!item.filePath.length ||
        !LCUpdaterArchiveActualIdentityNeedsRead(
            item.actualBundleIdentifier, item.actualVersion)) {
        return;
    }
    static NSMutableDictionary<NSString *, id> *readCache;
    static NSMutableArray<NSString *> *readCacheOrder;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        readCache = [NSMutableDictionary dictionary];
        readCacheOrder = [NSMutableArray array];
    });
    NSString *stamp = [NSString stringWithFormat:@"%@|%lld|%.6f",
        item.filePath, (long long)item.size,
        item.modifiedDate.timeIntervalSince1970];
    // The cache is process-static while _queue is per-instance,
    // so queue confinement alone does not serialize it (a second
    // manager, e.g. in tests, has its own queue). Short locked
    // sections around the containers; the package read itself
    // stays outside the lock.
    id cached;
    @synchronized (readCache) {
        cached = readCache[stamp];
    }
    LCUpdaterIPAInfo *info =
        [cached isKindOfClass:[LCUpdaterIPAInfo class]]
            ? cached : nil;
    if (!cached) {
        info = LCUpdaterReadIPAInfo(item.filePath);
        @synchronized (readCache) {
            if (!readCache[stamp]) {
                // B08 FIFO: evict oldest stamps, not the
                // whole cache.
                while (readCache.count >= 512 &&
                       readCacheOrder.count) {
                    [readCache
                        removeObjectForKey:readCacheOrder.firstObject];
                    [readCacheOrder removeObjectAtIndex:0];
                }
                readCache[stamp] = info ?: [NSNull null];
                [readCacheOrder addObject:stamp];
            }
        }
    }
    NSDictionary<NSString *, NSString *> *fields =
        LCUpdaterArchiveActualIdentityBackfillFields(
            item.actualBundleIdentifier, item.actualVersion,
            info.bundleIdentifier, info.version,
            info.buildVersion);
    if (!fields.count) {
        return;
    }
    if (fields[@"actualBundleIdentifier"]) {
        item.actualBundleIdentifier =
            fields[@"actualBundleIdentifier"];
    }
    if (fields[@"actualVersion"]) {
        item.actualVersion = fields[@"actualVersion"];
        item.actualBuild = fields[@"actualBuild"];
    }
    BOOL completeRead = info.bundleIdentifier.length &&
        info.version.length;
    [self.archiveStore
        updateIndexEntryForFileName:item.fileName
                             fields:fields
                       removingKeys:completeRead &&
                               !info.buildVersion.length
                           ? @[@"actualBuild"] : @[]];
}

/// Directory scan. Must be called on _queue (file I/O, never main).
- (NSArray<LCUpdaterArchivedIPA *> *)scanArchivedIPAs {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [self archiveDirectory];
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:dir error:nil];
    NSDictionary<NSString *, NSDictionary *> *index = [self archiveIndexByFileName];
    NSMutableArray<LCUpdaterArchivedIPA *> *out = [NSMutableArray array];
    for (NSString *name in names ?: @[]) {
        NSString *lower = name.lowercaseString;
        if (![lower hasSuffix:@".ipa"] && ![lower hasSuffix:@".tipa"]) {
            continue;
        }
        NSString *path = [dir stringByAppendingPathComponent:name];
        struct stat fileStat;
        memset(&fileStat, 0, sizeof(fileStat));
        if (lstat(path.fileSystemRepresentation, &fileStat) != 0 ||
            !S_ISREG(fileStat.st_mode)) {
            continue;
        }
        LCUpdaterArchivedIPA *archived = [[LCUpdaterArchivedIPA alloc] init];
        NSDictionary *entry =
            index[LCUpdaterArchiveFileNameKey(name)];
        NSString *appName = LCSafeString(entry[@"appName"]);
        NSString *version = LCSafeString(entry[@"version"]);
        if (!appName.length || !version.length) {
            // Unindexed file (e.g. a legacy 1.5.17 archive): fall back
            // to parsing the file name.
            [LCUpdaterAppDownloadManager parseArchiveFileName:name appName:&appName version:&version];
        }
        archived.appName = appName ?: name;
        archived.version = version ?: @"";
        NSString *archiveClean = nil;
        NSString *archiveBuild = nil;
        LCUpdaterSplitArchiveVersion(archived.version, &archiveClean,
                                     &archiveBuild);
        archived.buildVersion = archiveBuild;
        archived.filePath = path;
        archived.fileName = name;
        archived.size = (int64_t)fileStat.st_size;
        archived.fileInode = (uint64_t)fileStat.st_ino;
        archived.fileMtimeSec =
            (int64_t)fileStat.st_mtimespec.tv_sec;
        archived.fileMtimeNsec =
            (int64_t)fileStat.st_mtimespec.tv_nsec;
        archived.modifiedDate = [NSDate dateWithTimeIntervalSince1970:
            (NSTimeInterval)fileStat.st_mtimespec.tv_sec +
            (NSTimeInterval)fileStat.st_mtimespec.tv_nsec / 1000000000.0];
        archived.bundleIdentifier = LCSafeString(entry[@"bundleIdentifier"]);
        archived.actualBundleIdentifier =
            LCSafeString(entry[@"actualBundleIdentifier"]);
        archived.actualVersion =
            LCSafeString(entry[@"actualVersion"]);
        archived.actualBuild = LCSafeString(entry[@"actualBuild"]);
        // Legacy archives (committed before the actual identity
        // was recorded) learn it here, once, so every consumer
        // of the scan — Downloads labelling, Manage rollback,
        // backup selection, retention grouping — keys on the
        // IPA's actual bundle/version, not the declared tag.
        [self backfillActualIdentityForArchivedIPA:archived];
        NSString *backupForVersion = nil;
        archived.preUpdateBackup =
            LCUpdaterPreUpdateBackupProtectionFromIndexEntry(
                entry, &backupForVersion, NULL, NULL, NULL);
        archived.preUpdateBackupForVersion =
            archived.preUpdateBackup ? backupForVersion : nil;
        NSString *canonicalSource = LCSafeString(entry[@"canonicalSourceURL"]);
        if (canonicalSource.length) {
            NSURL *sourceURL = [NSURL URLWithString:canonicalSource];
            NSString *host = sourceURL.host.lowercaseString;
            if ([host isEqualToString:@"github.com"] &&
                sourceURL.pathComponents.count >= 3) {
                archived.sourceLabel = [NSString stringWithFormat:@"%@/%@",
                    sourceURL.pathComponents[1], sourceURL.pathComponents[2]];
            } else if (host.length) {
                archived.sourceLabel = host;
            }
        }
        [out addObject:archived];
    }
    // Newest first.
    return [out sortedArrayUsingComparator:^NSComparisonResult(LCUpdaterArchivedIPA *a, LCUpdaterArchivedIPA *b) {
        NSDate *da = a.modifiedDate ?: [NSDate distantPast];
        NSDate *db = b.modifiedDate ?: [NSDate distantPast];
        return [db compare:da];
    }];
}

/// Cache signature over what rendering/backup rows show, so
/// an async refresh only re-notifies when something visible
/// actually changed (no reload loop with structural posts).
- (NSString *)archiveCacheSignatureForArchives:
    (NSArray<LCUpdaterArchivedIPA *> *)archives {
    NSMutableString *signature = [NSMutableString string];
    for (LCUpdaterArchivedIPA *item in archives) {
        [signature appendFormat:@"%@|%lld|%.3f|%d|%@|%@\n",
            item.fileName ?: @"", (long long)item.size,
            item.modifiedDate.timeIntervalSince1970,
            item.preUpdateBackup ? 1 : 0,
            item.actualBundleIdentifier ?: @"",
            item.actualVersion ?: @""];
    }
    return signature;
}

/// Manager-queue only: publish a fresh scan into the cache.
/// Returns YES when the visible signature changed.
- (BOOL)storeArchivedIPAsCache:(NSArray<LCUpdaterArchivedIPA *> *)archives {
    int64_t total = 0;
    for (LCUpdaterArchivedIPA *item in archives) {
        total += item.size;
    }
    NSString *signature =
        [self archiveCacheSignatureForArchives:archives];
    [_cacheLock lock];
    BOOL changed = ![_archiveCacheSignature isEqualToString:signature];
    _cachedArchivedIPAs = archives;
    _cachedArchivedBytes = total;
    _archiveCacheDate = [NSDate date];
    _archiveCacheStale = NO;
    _archiveCacheSignature = signature;
    [_cacheLock unlock];
    return changed;
}

- (NSArray<LCUpdaterArchivedIPA *> *)archivedIPAs {
    __block NSArray<LCUpdaterArchivedIPA *> *result = nil;
    dispatch_sync(_queue, ^{
        result = [self scanArchivedIPAs];
        [self storeArchivedIPAsCache:result];
    });
    return result ?: @[];
}

- (int64_t)totalArchivedBytes {
    int64_t total = 0;
    for (LCUpdaterArchivedIPA *item in [self archivedIPAs]) {
        total += item.size;
    }
    return total;
}

- (void)refreshArchivedIPAsCacheWithCompletion:
    (nullable void (^)(NSArray<LCUpdaterArchivedIPA *> *))completion {
    [self refreshArchivedIPAsCacheNotify:YES completion:completion];
}

/// notify NO for invalidation-driven refreshes: the
/// structural post that invalidated already tells observers
/// to reload, and a second post from the refresh would
/// reload every page twice. Notify YES when a cached read
/// discovered staleness (external change, no post coming).
///
/// Completion semantics (route-A part2 M3): a non-nil
/// completion always receives a scan that BEGAN after the
/// call, so main-thread flows (install confirm) can await
/// fresh backup/archive state without the synchronous
/// archivedIPAs scan. A refresh requested while one is in
/// flight queues its completion and one trailing scan
/// serves every queued completion; answering with the
/// stale cache (the old behavior) made the async API
/// unusable for exact callers.
- (void)refreshArchivedIPAsCacheNotify:(BOOL)notify
    completion:
    (nullable void (^)(NSArray<LCUpdaterArchivedIPA *> *))completion {
    [_cacheLock lock];
    if (completion) {
        if (!_archiveRefreshPendingCompletions) {
            _archiveRefreshPendingCompletions =
                [NSMutableArray array];
        }
        [_archiveRefreshPendingCompletions addObject:completion];
    }
    if (_archiveRefreshInFlight) {
        if (notify) {
            _archiveRefreshNotifyPending = YES;
        }
        [_cacheLock unlock];
        return;
    }
    _archiveRefreshInFlight = YES;
    NSUInteger generation = _archiveCacheGeneration;
    NSUInteger pendingAtStart =
        _archiveRefreshPendingCompletions.count;
    [_cacheLock unlock];
    __weak typeof(self) weakSelf = self;
    dispatch_async(_queue, ^{
        LCUpdaterAppDownloadManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        NSArray<LCUpdaterArchivedIPA *> *archives =
            [strongSelf scanArchivedIPAs];
        BOOL changed =
            [strongSelf storeArchivedIPAsCache:archives];
        [strongSelf->_cacheLock lock];
        strongSelf->_archiveRefreshInFlight = NO;
        if (strongSelf->_archiveCacheGeneration != generation) {
            strongSelf->_archiveCacheStale = YES;
        }
        // A structural change during the scan, or a
        // completion that arrived during it (owed a scan
        // begun after its call): one trailing refresh
        // covers both instead of serving this scan as
        // fresh to either. Completions already pending
        // when this scan began are owed exactly this scan
        // and are delivered now even when a trailing scan
        // follows — holding them for the trailing round
        // starved them under continuous arrivals, each new
        // completion pushing delivery one more scan out.
        BOOL again = strongSelf->_archiveCacheStale ||
            strongSelf->_archiveRefreshPendingCompletions.count >
                pendingAtStart;
        BOOL notifyPending =
            strongSelf->_archiveRefreshNotifyPending;
        if (!again) {
            strongSelf->_archiveRefreshNotifyPending = NO;
        }
        NSArray *deliver = nil;
        // Structural staleness still holds everyone for the
        // trailing scan: this scan may predate the change.
        NSUInteger deliverCount =
            strongSelf->_archiveCacheStale ? 0 : MIN(
                pendingAtStart,
                strongSelf->
                    _archiveRefreshPendingCompletions.count);
        if (deliverCount) {
            deliver = [strongSelf->_archiveRefreshPendingCompletions
                subarrayWithRange:NSMakeRange(0, deliverCount)];
            [strongSelf->_archiveRefreshPendingCompletions
                removeObjectsInRange:
                    NSMakeRange(0, deliverCount)];
        }
        [strongSelf->_cacheLock unlock];
        if (changed && (notify || notifyPending)) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter]
                    postNotificationName:
                        LCUpdaterAppDownloadsDidChangeNotification
                                  object:nil
                                userInfo:nil];
            });
        }
        for (void (^pending)(NSArray<LCUpdaterArchivedIPA *> *)
                 in deliver ?: @[]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                pending(archives);
            });
        }
        if (again) {
            [strongSelf refreshArchivedIPAsCacheNotify:notify
                                           completion:nil];
        }
    });
}

/// Mark the archive cache stale and refresh it off the
/// caller's queue. Structural changes only; progress ticks
/// never touch archives.
- (void)invalidateArchivedIPAsCache {
    [_cacheLock lock];
    _archiveCacheStale = YES;
    _archiveCacheGeneration++;
    [_cacheLock unlock];
    [self refreshArchivedIPAsCacheNotify:NO completion:nil];
}

- (NSArray<LCUpdaterArchivedIPA *> *)archivedIPAsCached {
    [_cacheLock lock];
    NSArray<LCUpdaterArchivedIPA *> *cached =
        _cachedArchivedIPAs;
    BOOL stale = _archiveCacheStale || !_archiveCacheDate ||
        [[NSDate date] timeIntervalSinceDate:_archiveCacheDate] > 30;
    [_cacheLock unlock];
    if (stale) {
        [self refreshArchivedIPAsCacheWithCompletion:nil];
    }
    return cached ?: @[];
}

- (int64_t)totalArchivedBytesCached {
    (void)[self archivedIPAsCached];
    [_cacheLock lock];
    int64_t total = _cachedArchivedBytes;
    [_cacheLock unlock];
    return total;
}

#pragma mark - Pre-update backup / rollback

/// Queue-only candidate view of the current archives for the pure
/// selection policy. Candidates carry the IPA's ACTUAL internal
/// bundle/version/build whenever known: comparing the installed
/// app against the archive's declared tag would miss the backup
/// copy of the installed version exactly when tag and internal
/// version differ (#32), and would misjudge rollback direction.
/// Archives committed before the actual identity was recorded
/// are read from the package and backfilled whatever bundle
/// the index declares: gating that read on the declared bundle
/// already matching the wanted app excluded the legacy archive
/// whose index declares Y while the IPA actually is the
/// installed X, so it was never a rollback/backup candidate
/// for X (the scan normally backfills first; this covers
/// archive objects built any other way).
- (NSArray<LCUpdaterRollbackArchiveCandidate *> *)rollbackCandidatesFromArchives:
    (NSArray<LCUpdaterArchivedIPA *> *)archives
    forBundleIdentifier:(NSString *)bundleIdentifier {
    (void)bundleIdentifier;
    NSMutableArray<LCUpdaterRollbackArchiveCandidate *> *candidates =
        [NSMutableArray array];
    for (LCUpdaterArchivedIPA *item in archives) {
        [self backfillActualIdentityForArchivedIPA:item];
        [candidates addObject:
            [LCUpdaterRollbackArchiveCandidate
                candidateWithPath:LCUpdaterArchivePathKey(item.filePath)
                 bundleIdentifier:
                     LCUpdaterEffectiveBundleForArchivedIPA(item)
                          version:item.actualVersion.length
                              ? item.actualVersion : item.version
                     buildVersion:item.actualVersion.length
                              ? item.actualBuild : item.buildVersion
                     modifiedDate:item.modifiedDate
                             size:item.size]];
    }
    return candidates;
}

/// Queue-only: drop every backup-protection field from one index
/// entry. Returns YES when an entry existed to update.
- (BOOL)clearPreUpdateBackupFlagForFileName:(NSString *)fileName {
    return [self.archiveStore updateIndexEntryForFileName:fileName
                                                   fields:@{}
                                             removingKeys:
        LCUpdaterBackupProtectionIndexKeys()];
}

/// Queue-only: persist a designation list as the entry's backup
/// protection (empty list clears every protection field). The
/// shared mirror fields are rewritten from the records, so a
/// handoff mirror left by a removed confirming flow clears
/// while other flows' records keep the flag.
- (BOOL)writeBackupDesignations:
            (NSArray<LCUpdaterBackupDesignation *> *)designations
                    forFileName:(NSString *)fileName {
    if (!designations.count) {
        return [self clearPreUpdateBackupFlagForFileName:fileName];
    }
    // Future designation/handoff instants (clock skew /
    // restored backup) clamp to now at write time: expiry
    // computations clamp their start to now on every call,
    // so an unclamped future record stayed pending forever.
    NSDate *writeNow = [NSDate date];
    for (LCUpdaterBackupDesignation *record in designations) {
        if ([record.designatedSince compare:writeNow] ==
            NSOrderedDescending) {
            record.designatedSince = writeNow;
        }
        if ([record.handoffDate compare:writeNow] ==
            NSOrderedDescending) {
            record.handoffDate = writeNow;
        }
    }
    NSDictionary<NSString *, id> *fields =
        LCUpdaterBackupIndexFieldsForDesignations(designations);
    NSMutableArray<NSString *> *removing = [NSMutableArray array];
    for (NSString *key in LCUpdaterBackupProtectionIndexKeys()) {
        if (!fields[key]) {
            [removing addObject:key];
        }
    }
    if ([self.archiveStore updateIndexEntryForFileName:fileName
                                                fields:fields
                                          removingKeys:removing]) {
        return YES;
    }
    // Unindexed archive (legacy/manual copy): create a
    // minimal entry carrying the designation, or the backup
    // protection silently never persists and keep-0 prune
    // deletes the rollback copy. The fingerprint sweep
    // adopts the file identity on its next pass.
    NSString *path = [[self archiveDirectory]
        stringByAppendingPathComponent:fileName ?: @""];
    if (!fileName.length ||
        !LCUpdaterPathIsContainedInDirectory(
            path, [self archiveDirectory], YES)) {
        return NO;
    }
    NSMutableDictionary *entry = [fields mutableCopy];
    entry[@"file"] = fileName;
    NSDictionary *fingerprint =
        LCUpdaterArchiveFileFingerprint(path);
    for (NSString *key in fingerprint ?: @{}) {
        entry[key] = fingerprint[key];
    }
    [self.archiveStore putIndexEntry:entry];
    return YES;
}

/// Queue-only: first candidate whose actual IPA identity (its
/// own Info.plist, not the archive index) matches the expected
/// bundle/version/build. Duplicates whose file content disagrees
/// with their index entry fall through to the next copy instead
/// of being designated (or offered) as a backup they are not.
- (nullable LCUpdaterArchivedIPA *)verifiedArchiveFromCandidates:
        (NSArray<LCUpdaterRollbackArchiveCandidate *> *)candidates
        archives:(NSArray<LCUpdaterArchivedIPA *> *)archives
        bundleIdentifier:(NSString *)bundleIdentifier
        expectedVersionForCandidate:
            (NSString * (^)(LCUpdaterRollbackArchiveCandidate *))
                expectedVersion
        expectedBuildForCandidate:
            (NSString * (^)(LCUpdaterRollbackArchiveCandidate *))
                expectedBuild
        requireActualBuild:(BOOL)requireActualBuild {
    NSMutableDictionary<NSString *, LCUpdaterArchivedIPA *> *byPath =
        [NSMutableDictionary dictionary];
    for (LCUpdaterArchivedIPA *item in archives) {
        byPath[LCUpdaterArchivePathKey(item.filePath)] = item;
    }
    for (LCUpdaterRollbackArchiveCandidate *candidate in candidates) {
        LCUpdaterArchivedIPA *item = byPath[candidate.path];
        if (!item) {
            continue;
        }
        LCUpdaterIPAInfo *info = LCUpdaterReadIPAInfo(item.filePath);
        if (LCUpdaterArchiveActualIdentityMatches(
                bundleIdentifier,
                expectedVersion ? expectedVersion(candidate) : nil,
                expectedBuild ? expectedBuild(candidate) : nil,
                info.bundleIdentifier, info.version,
                info.buildVersion, requireActualBuild)) {
            return item;
        }
        LCUpdaterLog(@"Archive identity mismatch, skipping backup "
                     @"candidate: %@ (index %@ %@, actual %@ %@ (%@))",
                     item.fileName, candidate.bundleIdentifier ?: @"?",
                     candidate.version ?: @"?",
                     info.bundleIdentifier ?: @"?",
                     info.version ?: @"?",
                     info.buildVersion ?: @"?");
    }
    return nil;
}

- (nullable LCUpdaterArchivedIPA *)preparePreUpdateBackupForBundleIdentifier:(NSString *)bundleIdentifier
                                                             currentVersion:(NSString *)currentVersion
                                                               currentBuild:(NSString *)currentBuild
                                                              targetVersion:(NSString *)targetVersion
                                                                targetBuild:(NSString *)targetBuild
                                                              excludingPath:(NSString *)excludingPath
                                                               outProtected:(BOOL *)outProtected
                                                           outDesignation:(NSString **)outDesignation {
    return [self preparePreUpdateBackupForBundleIdentifier:bundleIdentifier
                                            currentVersion:currentVersion
                                              currentBuild:currentBuild
                                             targetVersion:targetVersion
                                               targetBuild:targetBuild
                                             excludingPath:excludingPath
                                               speculative:NO
                                              outProtected:outProtected
                                          outDesignation:outDesignation];
}

- (nullable LCUpdaterArchivedIPA *)prepareSpeculativePreUpdateBackupForBundleIdentifier:(NSString *)bundleIdentifier
                                                             currentVersion:(NSString *)currentVersion
                                                               currentBuild:(NSString *)currentBuild
                                                              targetVersion:(NSString *)targetVersion
                                                                targetBuild:(NSString *)targetBuild
                                                              excludingPath:(NSString *)excludingPath
                                                               outProtected:(BOOL *)outProtected
                                                           outDesignation:(NSString **)outDesignation {
    return [self preparePreUpdateBackupForBundleIdentifier:bundleIdentifier
                                            currentVersion:currentVersion
                                              currentBuild:currentBuild
                                             targetVersion:targetVersion
                                               targetBuild:targetBuild
                                             excludingPath:excludingPath
                                               speculative:YES
                                              outProtected:outProtected
                                          outDesignation:outDesignation];
}

- (nullable LCUpdaterArchivedIPA *)preparePreUpdateBackupForBundleIdentifier:(NSString *)bundleIdentifier
                                                             currentVersion:(NSString *)currentVersion
                                                               currentBuild:(NSString *)currentBuild
                                                              targetVersion:(NSString *)targetVersion
                                                                targetBuild:(NSString *)targetBuild
                                                              excludingPath:(NSString *)excludingPath
                                                               speculative:(BOOL)speculative
                                                               outProtected:(BOOL *)outProtected
                                                           outDesignation:(NSString **)outDesignation {
    if (outProtected) {
        *outProtected = NO;
    }
    if (outDesignation) {
        *outDesignation = nil;
    }
    if (!bundleIdentifier.length || !currentVersion.length ||
        (!speculative &&
         !LCUpdaterInstallReplacesInstalledVersionBuild(
             currentVersion, currentBuild, targetVersion,
             targetBuild))) {
        return nil;
    }
    __block LCUpdaterArchivedIPA *result = nil;
    __block BOOL protectedFlag = NO;
    __block NSString *designation = nil;
    dispatch_sync(_queue, ^{
        // Sweep before reading candidates or writing a
        // designation: an externally replaced file must not
        // inherit (or be newly stamped under) the old entry's
        // identity/designation state.
        [self sweepArchiveIndexFingerprintsOnQueue];
        NSArray<LCUpdaterArchivedIPA *> *archives = [self scanArchivedIPAs];
        NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates =
            LCUpdaterOrderedPreUpdateBackupCandidates(
                [self rollbackCandidatesFromArchives:archives
                                 forBundleIdentifier:bundleIdentifier],
                bundleIdentifier,
                currentVersion,
                currentBuild,
                excludingPath.length
                    ? LCUpdaterArchivePathKey(excludingPath) : nil);
        // Verify the actual package: the index alone cannot
        // prove this file is the installed bundle/version/build.
        // When the installed build is known, a copy whose actual
        // build is unknown or different is excluded (never
        // labelled a verified backup of that build).
        NSString *currentSuffixBuild = nil;
        LCUpdaterSplitArchiveVersion(currentVersion, NULL,
                                     &currentSuffixBuild);
        NSString *installedBuild = currentBuild.length
            ? currentBuild : currentSuffixBuild;
        result = [self verifiedArchiveFromCandidates:candidates
            archives:archives
            bundleIdentifier:bundleIdentifier
            expectedVersionForCandidate:
                ^NSString *(LCUpdaterRollbackArchiveCandidate *c) {
                    (void)c;
                    return currentVersion;
                }
            expectedBuildForCandidate:
                ^NSString *(LCUpdaterRollbackArchiveCandidate *c) {
                    return installedBuild ?: c.buildVersion;
                }
            requireActualBuild:installedBuild.length > 0];
        if (!result) {
            return;
        }
        NSDictionary<NSString *, NSDictionary *> *index =
            [self archiveIndexByFileName];
        NSDate *now = [NSDate date];
        // Token-aware refcount: this flow always adds its own
        // record, even when another flow already handed this
        // backup off. Expired unhanded records from abandoned
        // flows drop out in the same write; handed-off and
        // recent records are untouched.
        NSArray<LCUpdaterBackupDesignation *> *existing =
            LCUpdaterBackupDesignationsByExpiring(
                LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
                    index[LCUpdaterArchiveFileNameKey(result.fileName)]),
                now);
        NSString *targetClean = nil;
        NSString *targetSuffixBuild = nil;
        LCUpdaterSplitArchiveVersion(targetVersion, &targetClean,
                                     &targetSuffixBuild);
        NSString *effectiveTargetBuild = targetBuild.length
            ? targetBuild : targetSuffixBuild;
        NSString *token = [NSUUID UUID].UUIDString;
        LCUpdaterBackupDesignation *record =
            [LCUpdaterBackupDesignation
                designationWithToken:token
                     designatedSince:now
                          forVersion:targetClean
                            forBuild:effectiveTargetBuild];
        NSArray<LCUpdaterBackupDesignation *> *designations =
            [existing arrayByAddingObject:record];
        protectedFlag = [self writeBackupDesignations:designations
                                          forFileName:result.fileName];
        designation = protectedFlag ? token : nil;
        result.preUpdateBackup = protectedFlag;
        result.preUpdateBackupForVersion =
            protectedFlag ? targetClean : nil;
        LCUpdaterLog(@"Pre-update backup %@: %@ %@ (for %@)",
                     protectedFlag ? @"protected" : @"unprotected",
                     result.appName, result.version,
                     targetVersion ?: @"?");
    });
    if (outProtected) {
        *outProtected = protectedFlag;
    }
    if (outDesignation) {
        *outDesignation = designation;
    }
    if (protectedFlag) {
        [self postChangeNotification];
        // An unexpired designation keeps reconciliation (and its
        // expiry) alive even if this flow never hands off.
        [self reconcileInstallHandoffs];
    }
    return result;
}

- (void)releasePreUpdateBackupAtPath:(NSString *)path
                        designation:(NSString *)designation {
    if (!path.length || !designation.length) {
        return;
    }
    NSString *key = LCUpdaterArchivePathKey(path);
    dispatch_async(_queue, ^{
        // Sweep first: releasing (and the retention delete it
        // may trigger) must act on the file the index actually
        // describes, not an externally replaced namesake.
        [self sweepArchiveIndexFingerprintsOnQueue];
        NSDictionary *entry = [self.archiveStore
            indexEntryForFileName:key.lastPathComponent];
        NSArray<LCUpdaterBackupDesignation *> *designations =
            LCUpdaterBackupDesignationsFromIndexEntry(entry);
        LCUpdaterBackupDesignation *own = nil;
        for (LCUpdaterBackupDesignation *record in designations) {
            if ([record.token isEqualToString:designation]) {
                own = record;
                break;
            }
        }
        if (!own || own.handoffDate) {
            // Not this flow's record, or this flow already handed
            // off (reconciliation owns release after confirmed
            // success). Another flow's handoff never blocks
            // releasing this flow's own unhanded record. Still
            // schedule reconciliation: a deferred delete-pending
            // retry must keep its timer either way.
            [self reconcileInstallHandoffs];
            return;
        }
        NSArray<LCUpdaterBackupDesignation *> *remaining =
            LCUpdaterBackupDesignationsRemovingToken(designations,
                                                     designation);
        if ([self writeBackupDesignations:remaining
                              forFileName:key.lastPathComponent]) {
            LCUpdaterLog(@"Pre-update backup designation released "
                         @"(%lu flow(s) remain): %@",
                         (unsigned long)remaining.count,
                         key.lastPathComponent);
            if (!remaining.count) {
                // Last designation gone: re-evaluate retention
                // now. A sibling's earlier confirmed install
                // may owe a keep-0 delete; otherwise ordinary
                // pruning applies again. Without this the
                // backup was stranded in Downloads forever.
                [self reevaluateBackupRetentionForFileName:
                          path.lastPathComponent
                                                      path:path];
            }
            [self postChangeNotification];
        }
        // A deferred retention delete (busy / handoff-blocked),
        // a sibling designation, or a dormant delete-pending
        // all still owe work: reconcile so the retry timer is
        // (re)scheduled instead of stranding the archive.
        [self reconcileInstallHandoffs];
    });
}

- (nullable LCUpdaterArchivedIPA *)rollbackArchiveForBundleIdentifier:(NSString *)bundleIdentifier
                                                      installedVersion:(NSString *)installedVersion
                                                        installedBuild:(NSString *)installedBuild {
    if (!bundleIdentifier.length || !installedVersion.length) {
        return nil;
    }
    __block LCUpdaterArchivedIPA *result = nil;
    dispatch_sync(_queue, ^{
        NSArray<LCUpdaterArchivedIPA *> *archives = [self scanArchivedIPAs];
        NSArray<LCUpdaterRollbackArchiveCandidate *> *candidates =
            LCUpdaterOrderedRollbackCandidates(
                [self rollbackCandidatesFromArchives:archives
                                 forBundleIdentifier:bundleIdentifier],
                bundleIdentifier, installedVersion, installedBuild);
        result = [self verifiedArchiveFromCandidates:candidates
            archives:archives
            bundleIdentifier:bundleIdentifier
            expectedVersionForCandidate:
                ^NSString *(LCUpdaterRollbackArchiveCandidate *c) {
                    return c.version;
                }
            expectedBuildForCandidate:
                ^NSString *(LCUpdaterRollbackArchiveCandidate *c) {
                    return c.buildVersion;
                }
            requireActualBuild:NO];
    });
    return result;
}

- (BOOL)isRollbackArchive:(LCUpdaterArchivedIPA *)archived
         installedVersion:(NSString *)installedVersion
           installedBuild:(NSString *)installedBuild {
    // Actual internal version decides direction when known:
    // a declared tag newer than installed can still carry an
    // older IPA (#32), which is a rollback, not an install.
    return LCUpdaterEffectiveBundleForArchivedIPA(archived).length > 0 &&
        LCUpdaterArchiveVersionBuildIsRollback(
            archived.actualVersion.length
                ? archived.actualVersion : archived.version,
            archived.actualVersion.length
                ? archived.actualBuild : archived.buildVersion,
            installedVersion, installedBuild);
}

/// Manager-queue only: publish the downloads list + active
/// count into the cache main-thread readers use.
- (void)storeDownloadsCacheOnQueue {
    NSArray<LCUpdaterAppDownload *> *copy = [_downloads copy];
    NSUInteger active = 0;
    for (LCUpdaterAppDownload *download in copy) {
        if (download.state ==
            LCUpdaterAppDownloadStateDownloading) {
            active++;
        }
    }
    [_cacheLock lock];
    _cachedDownloads = copy;
    _cachedDownloadsKnown = YES;
    _cachedActiveDownloadCount = active;
    [_cacheLock unlock];
}

- (NSArray<LCUpdaterAppDownload *> *)allDownloads {
    __block NSArray<LCUpdaterAppDownload *> *result = nil;
    dispatch_sync(_queue, ^{
        result = [_downloads copy];
        [self storeDownloadsCacheOnQueue];
    });
    return result ?: @[];
}

- (NSArray<LCUpdaterAppDownload *> *)allDownloadsCached {
    [_cacheLock lock];
    NSArray<LCUpdaterAppDownload *> *cached = _cachedDownloads;
    BOOL known = _cachedDownloadsKnown;
    [_cacheLock unlock];
    if (!known) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(_queue, ^{
            [weakSelf storeDownloadsCacheOnQueue];
        });
    }
    return cached ?: @[];
}

- (void)relocalizeDownloadErrorMessages {
    // Async: language switch tap must not wait out a busy
    // manager queue (SHA/prune) just to re-render strings;
    // the change post below re-renders observers.
    dispatch_async(_queue, ^{
        for (LCUpdaterAppDownload *download in self->_downloads) {
            if (!download.errorMessage.length) {
                continue;
            }
            // Structured own errors and foreign (system) errors
            // both re-render in the current language; the stored
            // key + arguments cover failures with no error object.
            // Only a truly unstructured message degrades to the
            // generic current-language text.
            NSString *detail = download.error
                ? LCUpdaterLocalizedErrorMessage(download.error) : nil;
            download.errorMessage = detail.length ? detail
                : download.errorMessageKey.length
                    ? LCUpdaterRenderLocalizedMessageKey(
                          download.errorMessageKey,
                          download.errorMessageArguments)
                    : LCLocalized(@"Unknown Error");
        }
        [self postChangeNotification];
    });
}

- (void)persistHandoffsOnQueue {
    NSArray<LCUpdaterInstallHandoff *> *sorted = [[_handoffs allValues] sortedArrayUsingComparator:^NSComparisonResult(LCUpdaterInstallHandoff *a, LCUpdaterInstallHandoff *b) {
        return [a.path compare:b.path];
    }];
    NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:sorted.count];
    for (LCUpdaterInstallHandoff *handoff in sorted) {
        [items addObject:[handoff dictionaryValue]];
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:items forKey:kInstallHandoffsDefaultsKey];
    // Handoff records are crash-recovery state: if the process
    // dies during LiveContainer's install, a lost record strands
    // the keep-0 archive (and its backup designation, written to
    // the same defaults domain) with nothing to reconcile.
    // Flush now; this runs on the serial queue at state
    // transitions, never on a progress path.
    [defaults synchronize];
}

- (void)restoreInstallHandoffsOnQueue {
    NSString *archiveDir = [self archiveDirectory];
    NSArray *stored = [[NSUserDefaults standardUserDefaults] arrayForKey:kInstallHandoffsDefaultsKey] ?: @[];
    for (id item in stored) {
        NSString *key = nil;
        NSString *bundleIdentifier = nil;
        NSDate *handoffDate = nil;
        NSString *targetVersion = nil;
        NSString *targetBuild = nil;
        NSString *backupFile = nil;
        NSString *backupDesignation = nil;
        NSString *declaredVersion = nil;
        NSString *declaredBuild = nil;
        NSString *sourceKey = nil;
        NSString *assetKey = nil;
        if (!LCUpdaterParseInstallHandoffRecordEx2(
                item, archiveDir, &key, &bundleIdentifier,
                &handoffDate, &targetVersion, &targetBuild,
                &backupFile, &backupDesignation,
                &declaredVersion, &declaredBuild, &sourceKey,
                &assetKey)) {
            continue;
        }
        // Re-key under the normalized path identity: a
        // record persisted before NFC/lowercase folding (or
        // with a case-variant spelling) must be found by
        // the normalized lookups prune/reconcile make.
        key = LCUpdaterArchivePathKey(key);
        LCUpdaterInstallHandoff *handoff = [[LCUpdaterInstallHandoff alloc] init];
        handoff.path = key;
        handoff.bundleIdentifier = bundleIdentifier;
        // Future handoffDate (clock skew / restored backup):
        // clamp to now ONCE and persist the corrected value
        // (restore re-persists below). Clamping only inside
        // age/expiry computations slides with every call, so
        // protection never expired (global review 2026-12-26).
        NSDate *restoreNow = [NSDate date];
        handoff.handoffDate =
            [handoffDate compare:restoreNow] == NSOrderedDescending
                ? restoreNow : handoffDate;
        handoff.targetVersion = targetVersion;
        handoff.targetBuild = targetBuild;
        handoff.declaredVersion = declaredVersion;
        handoff.declaredBuild = declaredBuild;
        handoff.sourceKey = LCUpdaterNormalizedSourceKey(sourceKey);
        handoff.assetKey =
            LCUpdaterCanonicalArchiveURLStringFromString(assetKey);
        handoff.aliasRecorded =
            [item isKindOfClass:[NSDictionary class]] &&
            LCUpdaterPersistedBoolIsTrue(
                ((NSDictionary *)item)[@"aliasRecorded"]);
        handoff.ambiguousFinished =
            [item isKindOfClass:[NSDictionary class]] &&
            LCUpdaterPersistedBoolIsTrue(
                ((NSDictionary *)item)[@"ambiguousFinished"]);
        handoff.completed =
            [item isKindOfClass:[NSDictionary class]] &&
            LCUpdaterPersistedBoolIsTrue(
                ((NSDictionary *)item)[@"completed"]);
        handoff.completedProven = handoff.completed &&
            [item isKindOfClass:[NSDictionary class]] &&
            LCUpdaterPersistedBoolIsTrue(
                ((NSDictionary *)item)[@"completedProven"]);
        handoff.installInProgress =
            [item isKindOfClass:[NSDictionary class]] &&
            LCUpdaterPersistedBoolIsTrue(
                ((NSDictionary *)item)[@"installInProgress"]);
        handoff.backupFile = backupFile;
        handoff.backupDesignation = backupDesignation;
        id attemptsValue = [item isKindOfClass:[NSDictionary class]]
            ? ((NSDictionary *)item)[@"deleteAttempts"] : nil;
        if ([attemptsValue isKindOfClass:[NSNumber class]] &&
            strcmp([(NSNumber *)attemptsValue objCType],
                   @encode(BOOL)) != 0) {
            double attempts = [(NSNumber *)attemptsValue doubleValue];
            if (attempts > 0 && attempts <= 1000 &&
                attempts == floor(attempts)) {
                handoff.deleteAttempts = (NSUInteger)attempts;
            }
        }
        id fingerprintValue =
            [item isKindOfClass:[NSDictionary class]]
                ? ((NSDictionary *)item)[@"fileFingerprint"] : nil;
        if ([fingerprintValue isKindOfClass:[NSDictionary class]] &&
            LCUpdaterIndexEntryHasFingerprint(
                (NSDictionary *)fingerprintValue)) {
            handoff.fileFingerprint =
                (NSDictionary *)fingerprintValue;
        }
        // Migrate pre-actual-target records: their targetVersion
        // was the declared tag. Re-read the archive's actual
        // identity so strict matching can confirm this install
        // (and release its backup) instead of stranding both.
        if (!handoff.declaredVersion.length) {
            LCUpdaterIPAInfo *info = LCUpdaterReadIPAInfo(
                LCUpdaterResolveContainedPathForIdentityKey(
                    key, archiveDir) ?: key);
            if (info.version.length) {
                handoff.declaredVersion = targetVersion;
                handoff.declaredBuild = targetBuild;
                handoff.targetVersion = info.version;
                handoff.targetBuild = info.buildVersion;
                if (info.bundleIdentifier.length) {
                    handoff.bundleIdentifier = info.bundleIdentifier;
                }
            } else {
                // No actual identity: fail closed.
                handoff.declaredVersion = targetVersion;
                handoff.declaredBuild = targetBuild;
                handoff.targetVersion = nil;
                handoff.targetBuild = nil;
            }
        }
        // Persisted completed was proven before the kill; trust it
        // like deletePending (marker may be gone after guest-app
        // deletion, and distrust stranded the archive forever).
        _handoffs[key] = handoff;
    }
    if (stored.count > 0) {
        [self persistHandoffsOnQueue];
    }
}

- (NSTimeInterval)markerScanIntervalForYoungestAge:(NSTimeInterval)youngestAge {
    // Poll quickly while an install normally finishes, then
    // back off in tiers: a handoff deferred for hours/days
    // (replace wait, ambiguous attribution) must not force
    // full reconcile scans every few seconds. Manual
    // deletion and foreground activation force a scan.
    return LCUpdaterMarkerScanIntervalForAge(youngestAge);
}

- (void)syncReconcileTimerForPending:(BOOL)pending {
    if (![NSThread isMainThread]) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf syncReconcileTimerForPending:pending];
        });
        return;
    }
    if (pending) {
        NSTimeInterval interval = _desiredReconcileInterval > 0
            ? _desiredReconcileInterval
            : LCUpdaterReconcileTimerInterval;
        if (_reconcileTimer &&
            fabs(_reconcileTimer.timeInterval - interval) < 0.1) {
            return;
        }
        [_reconcileTimer invalidate];
        __weak typeof(self) weakSelf = self;
        NSTimer *timer = [NSTimer timerWithTimeInterval:interval repeats:YES block:^(__unused NSTimer *timer) {
            LCUpdaterAppDownloadManager *strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            // Coalesce ticks: a reconcile scan (archive scan
            // + fingerprint sweep) can outlast the 1s fast
            // interval while the queue is busy; queueing a
            // scan per tick then starves downloads behind
            // back-to-back reconciles. The running scan's
            // verdict re-arms the timer, so skipping a tick
            // only delays detection to the next interval.
            [strongSelf->_cacheLock lock];
            if (strongSelf->_reconcileTickQueued) {
                [strongSelf->_cacheLock unlock];
                return;
            }
            strongSelf->_reconcileTickQueued = YES;
            [strongSelf->_cacheLock unlock];
            dispatch_async(strongSelf->_queue, ^{
                BOOL stillPending = [strongSelf reconcileInstallHandoffsOnQueueForce:NO];
                [strongSelf->_cacheLock lock];
                strongSelf->_reconcileTickQueued = NO;
                [strongSelf->_cacheLock unlock];
                [strongSelf syncReconcileTimerForPending:stillPending];
            });
        }];
        timer.tolerance = MIN(0.2, interval * 0.1);
        [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
        _reconcileTimer = timer;
    } else {
        [_reconcileTimer invalidate];
        _reconcileTimer = nil;
    }
}

- (void)beginInstallHandoffForPath:(NSString *)path
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                     targetVersion:(nullable NSString *)targetVersion
                       targetBuild:(nullable NSString *)targetBuild
                        backupPath:(nullable NSString *)backupPath
                 backupDesignation:(nullable NSString *)backupDesignation {
    [self beginInstallHandoffForPath:path
                    bundleIdentifier:bundleIdentifier
                       targetVersion:targetVersion
                         targetBuild:targetBuild
                           sourceKey:nil
                          backupPath:backupPath
                   backupDesignation:backupDesignation];
}

- (void)beginInstallHandoffForPath:(NSString *)path
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                     targetVersion:(nullable NSString *)targetVersion
                       targetBuild:(nullable NSString *)targetBuild
                         sourceKey:(nullable NSString *)sourceKey
                        backupPath:(nullable NSString *)backupPath
                 backupDesignation:(nullable NSString *)backupDesignation {
    [self beginInstallHandoffForPath:path
                    bundleIdentifier:bundleIdentifier
                       targetVersion:targetVersion
                         targetBuild:targetBuild
                           sourceKey:sourceKey
                            assetKey:nil
                          backupPath:backupPath
                   backupDesignation:backupDesignation];
}

- (void)beginInstallHandoffForPath:(NSString *)path
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                     targetVersion:(nullable NSString *)targetVersion
                       targetBuild:(nullable NSString *)targetBuild
                         sourceKey:(nullable NSString *)sourceKey
                          assetKey:(nullable NSString *)assetKey
                        backupPath:(nullable NSString *)backupPath
                 backupDesignation:(nullable NSString *)backupDesignation {
    [self beginInstallHandoffForPath:path
                    bundleIdentifier:bundleIdentifier
                       targetVersion:targetVersion
                         targetBuild:targetBuild
                           sourceKey:sourceKey
                            assetKey:assetKey
                          backupPath:backupPath
                   backupDesignation:backupDesignation
                          completion:nil
                               async:NO];
}

- (void)beginInstallHandoffForPath:(NSString *)path
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                     targetVersion:(nullable NSString *)targetVersion
                       targetBuild:(nullable NSString *)targetBuild
                         sourceKey:(nullable NSString *)sourceKey
                          assetKey:(nullable NSString *)assetKey
                        backupPath:(nullable NSString *)backupPath
                 backupDesignation:(nullable NSString *)backupDesignation
                        completion:(void (^)(void))completion {
    [self beginInstallHandoffForPath:path
                    bundleIdentifier:bundleIdentifier
                       targetVersion:targetVersion
                         targetBuild:targetBuild
                           sourceKey:sourceKey
                            assetKey:assetKey
                          backupPath:backupPath
                   backupDesignation:backupDesignation
                          completion:completion
                               async:YES];
}

- (void)beginInstallHandoffForPath:(NSString *)path
                  bundleIdentifier:(nullable NSString *)bundleIdentifier
                     targetVersion:(nullable NSString *)targetVersion
                       targetBuild:(nullable NSString *)targetBuild
                         sourceKey:(nullable NSString *)sourceKey
                          assetKey:(nullable NSString *)assetKey
                        backupPath:(nullable NSString *)backupPath
                 backupDesignation:(nullable NSString *)backupDesignation
                        completion:(void (^)(void))completion
                             async:(BOOL)async {
    if (!path.length) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
        return;
    }
    NSString *key = LCUpdaterArchivePathKey(path);
    LCUpdaterInstallHandoff *handoff = [[LCUpdaterInstallHandoff alloc] init];
    handoff.path = key;
    handoff.bundleIdentifier = bundleIdentifier.length ? bundleIdentifier : nil;
    NSString *declaredClean = nil;
    NSString *declaredSuffixBuild = nil;
    LCUpdaterSplitArchiveVersion(targetVersion, &declaredClean,
                                 &declaredSuffixBuild);
    handoff.declaredVersion = declaredClean.length ? declaredClean : nil;
    handoff.declaredBuild = targetBuild.length
        ? targetBuild : declaredSuffixBuild;
    handoff.sourceKey = LCUpdaterNormalizedSourceKey(sourceKey);
    handoff.assetKey =
        LCUpdaterCanonicalArchiveURLStringFromString(assetKey);
    // Actual identity is read on the queue below; until then the
    // attribution target stays nil (fail closed).
    handoff.backupFile = backupPath.length
        ? LCUpdaterArchivePathKey(backupPath).lastPathComponent : nil;
    handoff.backupDesignation = backupDesignation.length
        ? backupDesignation : nil;
    // Capture the timestamp on the caller's thread so a busy serial queue can
    // never make the handoff appear newer than an immediately finished install.
    handoff.handoffDate = [NSDate date];
    handoff.completed = NO;
    handoff.installInProgress = YES;
    NSDate *flowHandoffDate = handoff.handoffDate;
    // Persist synchronously before returning: callers trigger
    // the install immediately after this call, and a queued
    // async record could be lost to queue delay + process
    // death, stranding alias/backup attribution. (Already on
    // the queue: run inline instead of deadlocking.)
    void (^recordHandoff)(void) = ^{
        // A fresh install flow supersedes any dormant
        // confirmed-install delete-pending from an earlier
        // flow: if this install fails, the archive stays for
        // retry/rollback; confirmation re-records the flag.
        [self setBackupDeletePending:NO
                         forFileName:path.lastPathComponent];
        handoff.fileFingerprint =
            LCUpdaterArchiveFileFingerprint(
                path.stringByStandardizingPath);
        LCUpdaterIPAInfo *info = LCUpdaterReadIPAInfo(
            path.stringByStandardizingPath);
        if (info.version.length) {
            handoff.targetVersion = info.version;
            handoff.targetBuild = info.buildVersion;
            if (info.bundleIdentifier.length) {
                handoff.bundleIdentifier = info.bundleIdentifier;
            }
        }
        // Same-path second handoff while the first is still
        // unfinished (reinstall, protect-from-pruning, another
        // flow): merge instead of overwriting, so the earliest
        // attribution facts survive — alias declared/source/
        // asset identity not yet recorded, the backup link,
        // and the original handoff instant markers are judged
        // against. A fingerprint mismatch means the bytes at
        // this path changed: the old record describes a
        // different file and must not merge.
        LCUpdaterInstallHandoff *existing = self->_handoffs[key];
        BOOL existingSameFile = existing &&
            (!existing.fileFingerprint.count ||
             !handoff.fileFingerprint ||
             LCUpdaterIndexEntryFingerprintMatches(
                 existing.fileFingerprint,
                 handoff.fileFingerprint));
        if (existing && existingSameFile) {
            // Preserve proven state across a same-path reinstall:
            // cancelling the second install must not destroy the
            // first install's completed/ambiguous attribution.
            handoff.completed = existing.completed;
            handoff.completedProven = existing.completedProven;
            handoff.ambiguousFinished = existing.ambiguousFinished;
            handoff.deleteAttempts = existing.deleteAttempts;
            // Attribution window judged from the latest handoff:
            // a cancelled first attempt must not age out a fresh
            // reinstall of the same archive.
            if (!handoff.bundleIdentifier.length) {
                handoff.bundleIdentifier =
                    existing.bundleIdentifier;
            }
            if (!handoff.targetVersion.length) {
                handoff.targetVersion = existing.targetVersion;
                handoff.targetBuild = existing.targetBuild;
            }
            NSString *existingAliasKey =
                LCUpdaterReleaseAliasKey(
                    existing.bundleIdentifier,
                    existing.sourceKey,
                    existing.declaredVersion,
                    existing.declaredBuild,
                    existing.assetKey);
            NSString *newAliasKey = LCUpdaterReleaseAliasKey(
                handoff.bundleIdentifier, handoff.sourceKey,
                handoff.declaredVersion, handoff.declaredBuild,
                handoff.assetKey);
            switch (LCUpdaterHandoffMergeAliasDecisionFor(
                        existing.aliasRecorded,
                        existingAliasKey, newAliasKey,
                        existing.targetVersion,
                        existing.targetBuild,
                        handoff.targetVersion,
                        handoff.targetBuild)) {
                case LCUpdaterHandoffMergeAliasAdoptExisting:
                    handoff.declaredVersion =
                        existing.declaredVersion;
                    handoff.declaredBuild =
                        existing.declaredBuild;
                    handoff.sourceKey = existing.sourceKey;
                    handoff.assetKey = existing.assetKey;
                    handoff.aliasRecorded =
                        existing.aliasRecorded;
                    break;
                case LCUpdaterHandoffMergeAliasAlreadyRecorded:
                    handoff.aliasRecorded = YES;
                    break;
                case LCUpdaterHandoffMergeAliasKeepNew:
                default:
                    // The new flow's own identity wins: a
                    // different source/asset must not be
                    // attributed to the old flow, and a repack
                    // (same asset, new actual target) owes a
                    // fresh alias recording.
                    handoff.aliasRecorded = NO;
                    break;
            }
            if (existing.backupFile.length &&
                (!handoff.backupFile.length ||
                 existing.backupDesignation.length)) {
                // Earliest backup link wins the single handoff
                // slot; this flow's own designation record is
                // still stamped below and reconciles on its
                // own recorded target.
                if (!handoff.backupFile.length ||
                    ![existing.backupFile
                        isEqualToString:handoff.backupFile] ||
                    ![existing.backupDesignation ?: @""
                        isEqualToString:
                            handoff.backupDesignation ?: @""]) {
                    handoff.backupFile = existing.backupFile;
                    handoff.backupDesignation =
                        existing.backupDesignation;
                }
            }
            LCUpdaterLog(@"Install handoff merged with "
                         @"unfinished same-path handoff: %@",
                         key.lastPathComponent);
        }
        self->_handoffs[key] = handoff;
        [self removeInFlightExemptionForPath:key];
        self->_lastMarkerScanDate = nil;
        // Stamp exactly this flow's designation record, so
        // reconciliation can hold its protection until this
        // install is confirmed successful — including after the
        // 30-minute handoff record itself expires, and even when
        // another flow already handed the same backup off (each
        // record carries its own handoff/target). The backup is
        // never the file being installed, and no other flagged
        // archive for the bundle is touched.
        if (backupPath.length && backupDesignation.length) {
            NSString *backupKey = LCUpdaterArchivePathKey(backupPath);
            if (![backupKey isEqualToString:key]) {
                NSDictionary *entry = [self.archiveStore
                    indexEntryForFileName:backupKey.lastPathComponent];
                NSArray<LCUpdaterBackupDesignation *> *designations =
                    LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(entry);
                BOOL stamped = NO;
                for (LCUpdaterBackupDesignation *record in
                     designations) {
                    if ([record.token
                            isEqualToString:backupDesignation] &&
                        !record.handoffDate) {
                        // This flow's own instant, not a merged
                        // earlier handoff's: the designation
                        // confirms against markers from when
                        // this install was actually handed off.
                        record.handoffDate = flowHandoffDate;
                        record.updateFile = key.lastPathComponent;
                        // Actual target only; unreadable IPA
                        // clears the declared values so direct
                        // proof fails closed.
                        record.forVersion = handoff.targetVersion;
                        record.forBuild = handoff.targetBuild;
                        record.actualTarget = YES;
                        stamped = YES;
                        break;
                    }
                }
                if (stamped &&
                    [self writeBackupDesignations:designations
                                      forFileName:
                                          backupKey.lastPathComponent]) {
                    LCUpdaterLog(@"Pre-update backup awaiting install "
                                 @"confirmation: %@",
                                 backupKey.lastPathComponent);
                }
            }
        }
        // Persist after stamping: the synchronize inside
        // flushes the handoff record and the backup designation
        // (same defaults domain) together, so a process death
        // mid-install cannot keep one and lose the other.
        [self persistHandoffsOnQueue];
        LCUpdaterLog(@"Install handoff recorded: %@ (bundle %@)", key.lastPathComponent, handoff.bundleIdentifier ?: @"unknown");
        self->_desiredReconcileInterval =
            LCUpdaterReconcileTimerInterval;
        [self syncReconcileTimerForPending:YES];
    };
    void (^recordAndComplete)(void) = ^{
        recordHandoff();
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), completion);
        }
    };
    if (dispatch_get_specific(
            &LCUpdaterAppDownloadsQueueSpecificKey) ==
        (__bridge void *)self) {
        recordAndComplete();
    } else if (async) {
        dispatch_async(_queue, recordAndComplete);
    } else {
        dispatch_sync(_queue, recordAndComplete);
    }
}

- (void)reconcileInstallHandoffs {
    // Coalesce bursts (five foreground notifications land in
    // one runloop turn, each asking for a full reconcile
    // scan): one queued scan covers them all. A request
    // arriving while a scan runs queues exactly one more.
    [_cacheLock lock];
    if (_reconcileQueued) {
        [_cacheLock unlock];
        return;
    }
    _reconcileQueued = YES;
    [_cacheLock unlock];
    __weak typeof(self) weakSelf = self;
    dispatch_async(_queue, ^{
        LCUpdaterAppDownloadManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf->_cacheLock lock];
        strongSelf->_reconcileQueued = NO;
        [strongSelf->_cacheLock unlock];
        BOOL pending =
            [strongSelf reconcileInstallHandoffsOnQueueForce:YES];
        [strongSelf syncReconcileTimerForPending:pending];
    });
}

/// Inspect LiveContainer's installed-app metadata and advance every handoff.
/// Must be called on _queue. Returns YES while another reconcile is needed:
/// a pending handoff, a backup awaiting confirmation, or an unexpired
/// backup designation all keep the reconcile timer alive.
- (BOOL)reconcileInstallHandoffsOnQueueForce:(BOOL)force {
    NSDate *now = [NSDate date];
    NSString *archiveDir = [self archiveDirectory];
    // A clock rollback after beginInstallHandoff (or a record
    // restored before clamping existed) leaves handoffDate in
    // the future: every age/expiry computation clamps its
    // start to now, sliding forever, so protection never
    // expires and markers never match. Clamp the stored
    // instant once, here on the queue, and persist it.
    BOOL clampedFutureHandoff = NO;
    for (LCUpdaterInstallHandoff *handoff in _handoffs.allValues) {
        if ([handoff.handoffDate compare:now] ==
            NSOrderedDescending) {
            handoff.handoffDate = now;
            clampedFutureHandoff = YES;
        }
    }
    if (clampedFutureHandoff) {
        [self persistHandoffsOnQueue];
    }
    // Designated pre-update backups awaiting install confirmation
    // are reconciled here too, even after their handoff record has
    // expired or been released: protection ends only on confirmed
    // success, whenever that is next observed.
    [self sweepArchiveIndexFingerprintsOnQueue];
    NSDictionary<NSString *, NSDictionary *> *indexByFileName =
        [self archiveIndexByFileName];
    NSMutableArray<LCUpdaterArchivedIPA *> *backups = [NSMutableArray array];
    NSMutableArray<LCUpdaterArchivedIPA *> *deletePendingBackups =
        [NSMutableArray array];
    NSArray<LCUpdaterArchivedIPA *> *allArchives =
        [self scanArchivedIPAs];
    for (LCUpdaterArchivedIPA *item in allArchives) {
        if (item.preUpdateBackup) {
            if (!item.actualBundleIdentifier.length) {
                // Legacy backup committed before the actual
                // identity was recorded: read it from the
                // package so reconcile keys on the actual
                // bundle, not a declared nil/synthetic one.
                LCUpdaterIPAInfo *info =
                    LCUpdaterReadIPAInfo(item.filePath);
                if (info.bundleIdentifier.length) {
                    item.actualBundleIdentifier =
                        info.bundleIdentifier;
                }
                if (!item.actualVersion.length &&
                    info.version.length) {
                    item.actualVersion = info.version;
                    item.actualBuild = info.buildVersion;
                }
            }
            [backups addObject:item];
        } else if (LCUpdaterIndexEntryBackupDeletePending(
                       indexByFileName[LCUpdaterArchiveFileNameKey(item.fileName)])) {
            [deletePendingBackups addObject:item];
        }
    }
    // Self-heal existing installs from archive-index
    // provenance: an app installed before auto-binding existed
    // (or whose handoff record is gone) still links when the
    // index proves an origin and the installed marker matches
    // the archive's actual identity. Runs before the early
    // return and before any keep-0 prune below, so the
    // binding persists even if the archive then prunes.
    // Candidates are tried newest-first per bundle until one
    // binds, under LCUpdaterSelfHealCandidateEligible: the
    // archive must predate the install marker (a copy
    // downloaded after the install is not its origin), a
    // newer auto binding is not repointed back to an older
    // archive (flip-flop), a declared-match candidate only
    // repoints an existing auto binding (fork -> official
    // switch recovery), and an unbindable newest candidate
    // does not block an older bindable one.
    {
        NSMutableArray<LCUpdaterArchivedIPA *> *candidates =
            [NSMutableArray array];
        NSMutableArray<NSString *> *candidateSourceKeys =
            [NSMutableArray array];
        NSMutableArray<NSString *> *candidateDeclared =
            [NSMutableArray array];
        NSMutableSet<NSString *> *wanted = [NSMutableSet set];
        for (LCUpdaterArchivedIPA *item in allArchives) {
            NSDictionary *entry = indexByFileName[LCUpdaterArchiveFileNameKey(item.fileName)];
            NSString *sourceKey =
                LCUpdaterNormalizedSourceKey(
                    LCSafeString(entry[@"sourceKey"]))
                ?: LCUpdaterSourceKeyFromCanonicalSourceURL(
                       LCSafeString(entry[@"canonicalSourceURL"]));
            if (!sourceKey.length ||
                !item.actualBundleIdentifier.length ||
                !item.actualVersion.length) {
                continue;
            }
            NSString *declared =
                LCUpdaterDeclaredBundleFromIndexEntry(
                    entry, item.actualBundleIdentifier,
                    item.actualVersion);
            [candidates addObject:item];
            [candidateSourceKeys addObject:sourceKey];
            [candidateDeclared addObject:declared ?: @""];
            [wanted addObject:
                item.actualBundleIdentifier.lowercaseString];
        }
        if (candidates.count) {
            NSArray<LCUpdaterInstalledAppMarker *> *healMarkers =
                LCUpdaterInstalledAppMarkers(wanted, nil);
            NSMutableArray<NSDictionary *> *matching =
                [NSMutableArray array];
            NSMutableArray<NSNumber *> *matchingIndexes =
                [NSMutableArray array];
            NSMutableArray<NSDate *> *matchingMarkerDates =
                [NSMutableArray array];
            LCUpdaterService *service =
                [LCUpdaterService sharedService];
            for (NSUInteger i = 0; i < candidates.count; i++) {
                LCUpdaterArchivedIPA *item = candidates[i];
                NSDate *markerDate = nil;
                for (LCUpdaterInstalledAppMarker *marker in
                     healMarkers) {
                    if (!marker.installationSucceeded ||
                        !marker.installationDate ||
                        !LCUpdaterMarkerMatchesBundleID(
                            marker,
                            item.actualBundleIdentifier) ||
                        !LCUpdaterMarkerMatchesTargetVersion(
                            item.actualVersion, item.actualBuild,
                            marker.installedVersion,
                            marker.installedBuild)) {
                        continue;
                    }
                    if (!markerDate ||
                        [marker.installationDate
                            compare:markerDate] ==
                            NSOrderedAscending) {
                        markerDate = marker.installationDate;
                    }
                }
                if (!markerDate) continue;
                NSDictionary *entry =
                    indexByFileName[LCUpdaterArchiveFileNameKey(item.fileName)];
                NSString *declared = candidateDeclared[i];
                BOOL declaredMatches = declared.length &&
                    [declared caseInsensitiveCompare:
                         item.actualBundleIdentifier] ==
                        NSOrderedSame;
                NSDictionary *binding = [service
                    appBindingForBundleIdentifier:
                        item.actualBundleIdentifier];
                NSString *boundSource =
                    LCUpdaterBindingSourceKey(binding);
                NSString *candidateSource =
                    LCUpdaterReleaseAliasNormalizedSourceKey(
                        candidateSourceKeys[i]);
                id boundAtValue = binding[@"boundAt"];
                NSTimeInterval boundAt =
                    [boundAtValue isKindOfClass:[NSNumber class]]
                        ? [(NSNumber *)boundAtValue doubleValue]
                        : 0;
                NSString *appName =
                    LCSafeString(entry[@"appName"]);
                BOOL bindable =
                    [candidateSourceKeys[i] hasPrefix:@"gh:"] ||
                    appName.length > 0 || declaredMatches;
                if (!LCUpdaterSelfHealCandidateEligible(
                        item.modifiedDate.timeIntervalSince1970,
                        markerDate.timeIntervalSince1970,
                        declaredMatches,
                        binding.count > 0,
                        LCUpdaterBindingIsAuto(binding),
                        boundSource.length &&
                            [boundSource isEqualToString:
                                candidateSource],
                        boundAt,
                        LCUpdaterInstalledReleaseAliasUnlinkBlocks(
                            item.actualBundleIdentifier,
                            candidateSourceKeys[i]),
                        bindable)) {
                    continue;
                }
                [matching addObject:@{
                    @"bundle": item.actualBundleIdentifier,
                    @"sourceKey": candidateSourceKeys[i],
                    @"modifiedAt":
                        @(item.modifiedDate
                              .timeIntervalSince1970),
                    @"fileName": item.fileName ?: @"",
                }];
                [matchingIndexes addObject:@(i)];
                [matchingMarkerDates addObject:markerDate];
            }
            NSMutableSet<NSString *> *healedBundles =
                [NSMutableSet set];
            for (NSNumber *pick in
                 LCUpdaterSelfHealCandidateOrderIndexes(matching)) {
                NSUInteger i = matchingIndexes[
                    pick.unsignedIntegerValue].unsignedIntegerValue;
                LCUpdaterArchivedIPA *item = candidates[i];
                NSString *bundleKey =
                    item.actualBundleIdentifier.lowercaseString;
                if ([healedBundles containsObject:bundleKey]) {
                    continue;
                }
                NSDictionary *entry =
                    indexByFileName[LCUpdaterArchiveFileNameKey(item.fileName)];
                NSDate *markerDate = matchingMarkerDates[
                    pick.unsignedIntegerValue];
                if ([self autoBindProvenSourceKey:
                            candidateSourceKeys[i]
                            installedBundle:
                                item.actualBundleIdentifier
                             declaredBundle:
                                 candidateDeclared[i].length
                                     ? candidateDeclared[i] : nil
                                      appName:
                                 LCSafeString(entry[@"appName"])
                                  boundAt:
                                 markerDate.timeIntervalSince1970]) {
                    [healedBundles addObject:bundleKey];
                    // Record the alias too: binding alone left
                    // declared-vs-actual suppression unrecorded
                    // for installs predating alias recording.
                    NSString *declaredVersion =
                        LCSafeString(entry[@"declaredVersion"]);
                    NSString *assetKey =
                        LCSafeString(entry[@"assetKey"]);
                    if (!assetKey.length) {
                        assetKey = LCSafeString(
                            entry[@"canonicalDownloadURL"]);
                    }
                    if (declaredVersion.length && assetKey.length &&
                        [declaredVersion
                            caseInsensitiveCompare:
                                item.actualVersion] !=
                            NSOrderedSame) {
                        LCUpdaterRecordInstalledReleaseAlias(
                            item.actualBundleIdentifier,
                            candidateSourceKeys[i],
                            declaredVersion,
                            LCSafeString(entry[@"declaredBuild"]),
                            assetKey, item.actualVersion,
                            item.actualBuild);
                    }
                }
            }
        }
    }
    // Unified exemptions for this round: unexpired ones keep
    // the reconcile timer alive (their expiry must prune), an
    // expiry first observed now owes this round a prune, and
    // a due prune-delete retry does too — all through the
    // decision gate below / at the end, at every keep count.
    NSDate *nextExemptionExpiry = nil;
    BOOL expiredExemption = NO;
    NSDictionary<NSString *, NSNumber *> *exemptAtStart =
        [self exemptArchivePathsAtDate:now
                         finishedPaths:nil
                            nextExpiry:&nextExemptionExpiry
                      expiredExemption:&expiredExemption];
    BOOL pruneRetryDue = [self pruneRetryDueAtDate:now];
    if (_handoffs.count == 0 && backups.count == 0 &&
        (LCUpdaterAppArchiveKeepCount() > 0 ||
         deletePendingBackups.count == 0)) {
        NSUInteger keep = LCUpdaterAppArchiveKeepCount();
        // No handoff/backup state left, but retention still
        // applies: a plain archive can strand at keep 0
        // (installed and confirmed before an upgrade, or
        // confirmation missed entirely), and keep-count/cap
        // excess above 0 prunes on launch / foreground /
        // Downloads open too. The gate keeps timer ticks from
        // rescanning when nothing changed.
        if (LCUpdaterReconcileShouldPrune(
                force, pruneRetryDue, expiredExemption, NO,
                keep, allArchives.count,
                [self overRetentionForArchives:allArchives
                                        exempt:exemptAtStart
                                          keep:keep])) {
            [self pruneArchivesExceptPath:nil
                               forceRetry:NO
                          scannedArchives:allArchives];
        }
        NSDictionary<NSString *, NSNumber *> *exemptNow =
            [self exemptArchivePathsAtDate:now
                             finishedPaths:nil
                                nextExpiry:&nextExemptionExpiry
                          expiredExemption:NULL];
        BOOL pending = exemptNow.count > 0 ||
            _pruneRetryNextDates.count > 0;
        _desiredReconcileInterval = LCUpdaterNextReconcileInterval(
            INFINITY,
            [self secondsUntilNextExpiry:nextExemptionExpiry
                                     now:now]);
        for (NSDate *retryDate in _pruneRetryNextDates.allValues) {
            _desiredReconcileInterval =
                LCUpdaterNextReconcileInterval(
                    _desiredReconcileInterval,
                    [self secondsUntilNextExpiry:retryDate
                                             now:now]);
        }
        return pending;
    }

    // Designation records per backup file. A legacy flag with no
    // tokens becomes one synthetic record from the shared fields
    // so expiry/confirmation still apply to it. The synthetic
    // record carries a real persistable token, so writing it
    // back (e.g. after legacy target migration) stores it once
    // instead of re-synthesizing and re-migrating every round.
    NSMutableDictionary<NSString *,
        NSArray<LCUpdaterBackupDesignation *> *> *recordsByFile =
        [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *backupUpdatePaths = [NSMutableSet set];
    NSMutableSet<NSString *> *flaggedBackupFiles = [NSMutableSet set];
    NSDate *earliestHandoffDate = nil;
    NSTimeInterval youngestHandedAge = -1;
    BOOL hasBackupAwaitingConfirmation = NO;
    for (LCUpdaterArchivedIPA *item in backups) {
        [flaggedBackupFiles addObject:LCUpdaterArchiveFileNameKey(item.fileName)];
        NSArray<LCUpdaterBackupDesignation *> *records =
            LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
                indexByFileName[LCUpdaterArchiveFileNameKey(item.fileName)]);
        recordsByFile[item.fileName] = records;
        for (LCUpdaterBackupDesignation *record in records) {
            if (!record.handoffDate) {
                continue;
            }
            hasBackupAwaitingConfirmation = YES;
            if (record.updateFile.length) {
                [backupUpdatePaths addObject:LCUpdaterArchivePathKey(
                    [archiveDir stringByAppendingPathComponent:
                        record.updateFile])];
            }
            if (!earliestHandoffDate ||
                [record.handoffDate compare:earliestHandoffDate] ==
                    NSOrderedAscending) {
                earliestHandoffDate = record.handoffDate;
            }
            NSTimeInterval age = MAX(0,
                [now timeIntervalSinceDate:record.handoffDate]);
            if (youngestHandedAge < 0 || age < youngestHandedAge) {
                youngestHandedAge = age;
            }
        }
    }

    NSUInteger keep = LCUpdaterAppArchiveKeepCount();
    NSMutableArray<LCUpdaterPendingHandoffSummary *> *allHandoffs =
        [NSMutableArray array];
    // Handoffs that still create attribution ambiguity. Expired
    // records decay: identified ones count only through the
    // grace window, unidentified ones only through the
    // protection window, completed ones not at all. A backup's
    // own handoff always counts for its own confirmation, as
    // does an ambiguous-finished keep-0 record retained for
    // retry (marker-relative and co-proven rules in the policy
    // keep it from deadlocking confirmations).
    NSMutableArray<LCUpdaterPendingHandoffSummary *> *ambiguityHandoffs =
        [NSMutableArray array];
    NSMutableSet<NSString *> *backupLinkedPaths = [NSMutableSet set];
    // Handoffs owed one final marker scan at the attribution
    // window boundary (throttled scans must not drop them
    // unchecked); they still count for ambiguity in that scan.
    NSMutableSet<NSString *> *finalScanPendingPaths =
        [NSMutableSet set];
    BOOL hasIdentifiedPending = NO;
    for (NSString *path in _handoffs) {
        LCUpdaterInstallHandoff *handoff = _handoffs[path];
        LCUpdaterPendingHandoffSummary *summary =
            [LCUpdaterPendingHandoffSummary summaryWithPath:path
                                           bundleIdentifier:handoff.bundleIdentifier
                                                handoffDate:handoff.handoffDate];
        // Unreadable IPA at handoff: declared version is the
        // only target evidence; a marker matching it proves
        // the install instead of missing attribution forever.
        summary.targetVersion = handoff.targetVersion ?:
            handoff.declaredVersion;
        summary.targetBuild = handoff.targetVersion
            ? handoff.targetBuild : handoff.declaredBuild;
        summary.backupFile = handoff.backupFile;
        summary.backupDesignation = handoff.backupDesignation;
        summary.ambiguousFinished = handoff.ambiguousFinished;
        summary.sourceKey = handoff.sourceKey;
        if (!handoff.aliasRecorded) {
            summary.aliasKey = LCUpdaterReleaseAliasKey(
                handoff.bundleIdentifier, handoff.sourceKey,
                handoff.declaredVersion, handoff.declaredBuild,
                handoff.assetKey);
        }
        [allHandoffs addObject:summary];
        BOOL backupLinked =
            [backupUpdatePaths containsObject:path] ||
            (handoff.backupFile.length &&
             [flaggedBackupFiles containsObject:LCUpdaterArchiveFileNameKey(handoff.backupFile)]);
        if (backupLinked) {
            [backupLinkedPaths addObject:path];
        }
        BOOL finalScanPending = !handoff.completed &&
            LCUpdaterHandoffFinalMarkerScanPending(
                handoff.handoffDate, handoff.bundleIdentifier, now,
                _lastMarkerScanDate,
                LCUpdaterAliasAttributionWindow,
                keep == 0 || summary.aliasKey.length > 0);
        if (finalScanPending) {
            [finalScanPendingPaths addObject:path];
        }
        if (!handoff.completed &&
            (backupLinked || finalScanPending ||
             // Ambiguous-finished retry: stays in the pending
             // set past grace so it can become eligible when
             // its blocker decays (co-proven blockers do not
             // block each other in the auto-delete policy).
             handoff.ambiguousFinished ||
             LCUpdaterHandoffCountsForAmbiguity(
                 handoff.handoffDate, handoff.bundleIdentifier, now,
                 LCUpdaterPruneProtectionInterval,
                 LCUpdaterHandoffAmbiguityGraceInterval))) {
            [ambiguityHandoffs addObject:summary];
        }
        if (handoff.bundleIdentifier.length) {
            if (!earliestHandoffDate ||
                [handoff.handoffDate compare:earliestHandoffDate] ==
                    NSOrderedAscending) {
                earliestHandoffDate = handoff.handoffDate;
            }
            if (!handoff.completed &&
                [handoff.protectionExpiry timeIntervalSinceDate:now] > 0) {
                hasIdentifiedPending = YES;
                NSTimeInterval age = MAX(0,
                    [now timeIntervalSinceDate:handoff.handoffDate]);
                if (youngestHandedAge < 0 ||
                    age < youngestHandedAge) {
                    youngestHandedAge = age;
                }
            }
        }
    }

    NSArray<LCUpdaterInstalledAppMarker *> *markers = nil;
    if (hasIdentifiedPending || hasBackupAwaitingConfirmation ||
        allHandoffs.count > 0) {
        NSTimeInterval interval =
            [self markerScanIntervalForYoungestAge:youngestHandedAge];
        NSDate *lastScan = _lastMarkerScanDate;
        // Crossing the attribution window forces a scan even
        // inside the throttle interval, so a marker written just
        // inside the window is checked before the record drops.
        if (force || finalScanPendingPaths.count > 0 || !lastScan ||
            [now timeIntervalSinceDate:lastScan] >= interval) {
            NSMutableSet<NSString *> *wantedBundles = [NSMutableSet set];
            for (LCUpdaterPendingHandoffSummary *summary in allHandoffs) {
                if (summary.bundleIdentifier.length) {
                    [wantedBundles addObject:summary.bundleIdentifier.lowercaseString];
                }
            }
            for (LCUpdaterArchivedIPA *item in backups) {
                if (LCUpdaterEffectiveBundleForArchivedIPA(item).length) {
                    [wantedBundles addObject:LCUpdaterEffectiveBundleForArchivedIPA(item).lowercaseString];
                }
            }
            NSDate *modifiedAfter = earliestHandoffDate
                ? [earliestHandoffDate dateByAddingTimeInterval:-2.0]
                : nil;
            markers = LCUpdaterInstalledAppMarkers(wantedBundles, modifiedAfter);
            _lastMarkerScanDate = now;
        }
    }

    BOOL changed = NO;
    // Superseded handed designations: a later proven success of
    // the same bundle (cancelled v2, then successful v3) ends an
    // older handed record's protection instead of sticking the
    // backup — and, through its retained handoff's ambiguity,
    // keep-0 auto-delete — forever. Computed before the
    // succeeded/ambiguity sets so the superseded flow's retained
    // handoff is dropped and no longer blocks the newer
    // install's confirmation in this same round. The backup
    // loop below removes the records themselves.
    NSMutableSet<NSString *> *supersededRecordKeys =
        [NSMutableSet set];
    if (markers) {
        NSMutableArray<LCUpdaterPendingHandoffSummary *> *evidence =
            [allHandoffs mutableCopy];
        for (LCUpdaterArchivedIPA *item in backups) {
            for (LCUpdaterBackupDesignation *record in
                 recordsByFile[item.fileName] ?: @[]) {
                if (!record.handoffDate || !record.actualTarget ||
                    !record.forVersion.length) {
                    continue;
                }
                LCUpdaterPendingHandoffSummary *summary =
                    [LCUpdaterPendingHandoffSummary
                        summaryWithPath:item.filePath
                       bundleIdentifier:LCUpdaterEffectiveBundleForArchivedIPA(item)
                            handoffDate:record.handoffDate];
                summary.targetVersion = record.forVersion;
                summary.targetBuild = record.forBuild;
                [evidence addObject:summary];
            }
        }
        for (LCUpdaterArchivedIPA *item in backups) {
            // The backup's ACTUAL internal version/build, read
            // from the backup IPA itself: supersession requires
            // a proven install strictly newer than this, so a
            // rollback/reinstall of the backup version (or an
            // older/unknown install) never releases it. An
            // unreadable backup fails closed (nil version).
            LCUpdaterIPAInfo *backupInfo = nil;
            BOOL backupInfoRead = NO;
            for (LCUpdaterBackupDesignation *record in
                 recordsByFile[item.fileName] ?: @[]) {
                if (!record.handoffDate) {
                    continue;
                }
                if (!backupInfoRead) {
                    backupInfo =
                        LCUpdaterReadIPAInfo(item.filePath);
                    backupInfoRead = YES;
                }
                if (!LCUpdaterHandedInstallSupersededByMarkers(
                        LCUpdaterEffectiveBundleForArchivedIPA(item), record.handoffDate,
                        record.forVersion, record.forBuild,
                        record.actualTarget,
                        backupInfo.version, backupInfo.buildVersion,
                        markers, evidence)) {
                    continue;
                }
                [supersededRecordKeys addObject:
                    [NSString stringWithFormat:@"%@\n%@\n%f",
                        item.fileName, record.token ?: @"",
                        record.handoffDate.timeIntervalSince1970]];
                // Drop the superseded flow's retained handoff:
                // its own designation stamp, or the update
                // archive's handoff from the same moment. A
                // later reinstall of the same archive under a
                // different designation is never dropped.
                NSString *updatePath = record.updateFile.length
                    ? LCUpdaterArchivePathKey(
                          [archiveDir stringByAppendingPathComponent:
                              record.updateFile])
                    : nil;
                BOOL legacyToken =
                    [record.token isEqualToString:
                        LCUpdaterLegacyBackupDesignationToken];
                for (NSString *path in _handoffs.allKeys) {
                    LCUpdaterInstallHandoff *handoff =
                        _handoffs[path];
                    BOOL stamped =
                        !legacyToken && record.token.length &&
                        [LCUpdaterArchiveFileNameKey(
                             handoff.backupFile)
                            isEqualToString:
                                LCUpdaterArchiveFileNameKey(
                                    item.fileName)] &&
                        [handoff.backupDesignation
                            isEqualToString:record.token];
                    BOOL sameMoment =
                        updatePath.length &&
                        [path isEqualToString:updatePath] &&
                        fabs([handoff.handoffDate
                                 timeIntervalSinceDate:
                                     record.handoffDate]) <= 1.0 &&
                        (legacyToken ||
                         !handoff.backupDesignation.length ||
                         [handoff.backupDesignation
                             isEqualToString:record.token]);
                    if (!stamped && !sameMoment) {
                        continue;
                    }
                    [_handoffs removeObjectForKey:path];
                    [backupLinkedPaths removeObject:path];
                    for (NSMutableArray *list in
                         @[allHandoffs, ambiguityHandoffs]) {
                        for (LCUpdaterPendingHandoffSummary *summary
                             in [list copy]) {
                            if ([summary.path
                                    isEqualToString:path]) {
                                [list removeObject:summary];
                            }
                        }
                    }
                    changed = YES;
                    LCUpdaterLog(@"Install handoff dropped "
                                 @"(superseded by later install): %@",
                                 path.lastPathComponent);
                }
            }
        }
    }
    NSSet<NSString *> *finishedPaths = markers
        ? LCUpdaterFinishedHandoffPaths(allHandoffs, markers)
        : [NSSet set];
    // Confirmed-successful, uniquely attributed installs among
    // the handoffs that still count for ambiguity, for every
    // keep count: keep 0 uses it for auto-delete, and backup
    // protection release depends on it too. A merely finished
    // install (signing failed) is in finishedPaths, never here.
    NSSet<NSString *> *succeededPaths = markers
        ? LCUpdaterAutoDeleteHandoffPaths(ambiguityHandoffs, markers)
        : [NSSet set];
    NSSet<NSString *> *autoDeletePaths = keep == 0
        ? succeededPaths : [NSSet set];
    // Retained records the marker already proves installed no
    // longer create ambiguity and are dropped below.
    // Finished but attribution-ambiguous: another counted
    // handoff could have produced the finishing marker, so
    // the finished delete defers until the attribution
    // window ends instead of deleting a concurrent
    // same-bundle+version handoff's archive (or this one on
    // the other's marker).
    NSSet<NSString *> *ambiguousFinishedPaths = markers
        ? LCUpdaterAmbiguousFinishedHandoffPaths(ambiguityHandoffs,
                                                 markers)
        : [NSSet set];
    NSSet<NSString *> *provenPaths = markers
        ? LCUpdaterHandoffPathsProvenInstalledByMarkers(allHandoffs,
                                                        markers)
        : [NSSet set];
    // Record declared(tag) -> actual IPA version aliases only
    // for proven installs that are uniquely attributable inside
    // the attribution window (see LCUpdaterAliasAttributionWindow
    // and LCUpdaterUniquelyProvenHandoffPaths): overlapping
    // handoffs that could have produced the same marker, and
    // same-version installs long after a cancelled handoff,
    // record nothing. Keyed by installed bundle + source +
    // declared version/build + asset, once per handoff; a later
    // proven repack overwrites the record and extends expiry.
    NSSet<NSString *> *aliasPaths = markers
        ? LCUpdaterUniquelyProvenHandoffPaths(
              allHandoffs, markers, LCUpdaterAliasAttributionWindow)
        : [NSSet set];
    for (NSString *path in aliasPaths) {
        LCUpdaterInstallHandoff *done = _handoffs[path];
        if (!done || done.aliasRecorded ||
            !done.bundleIdentifier.length ||
            !done.declaredVersion.length ||
            !done.sourceKey.length ||
            !done.assetKey.length) {
            continue;
        }
        LCUpdaterRecordInstalledReleaseAlias(
            done.bundleIdentifier, done.sourceKey,
            done.declaredVersion, done.declaredBuild,
            done.assetKey,
            // Unreadable IPA: marker proved declared version.
            done.targetVersion ?: done.declaredVersion,
            done.targetVersion ? done.targetBuild
                               : done.declaredBuild);
        done.aliasRecorded = YES;
        changed = YES;
    }
    // Auto-binding decoupled from alias eligibility: a proven
    // install binds actual bundle -> source even when no
    // alias records (actual == declared, no asset identity,
    // alias already recorded). Unique source attribution only;
    // declared bundle from the archive index decides whether a
    // binding is needed at all.
    NSSet<NSString *> *autoBindPaths = markers
        ? LCUpdaterUniquelyProvenSourceHandoffPaths(
              allHandoffs, markers, LCUpdaterAliasAttributionWindow)
        : [NSSet set];
    for (NSString *path in autoBindPaths) {
        LCUpdaterInstallHandoff *done = _handoffs[path];
        if (!done || !done.bundleIdentifier.length ||
            !done.sourceKey.length) {
            continue;
        }
        NSDictionary *entry =
            indexByFileName[LCUpdaterArchiveFileNameKey(path.lastPathComponent)];
        // Explicit reinstall from a source after unlink is a
        // relink: clear its tombstone, or auto-bind stays
        // blocked forever. (Self-heal never clears: a merely
        // downloaded archive must not bypass unlink.)
        LCUpdaterClearInstalledReleaseAliasUnlink(
            done.bundleIdentifier, done.sourceKey);
        if ([self autoBindProvenSourceKey:done.sourceKey
                        installedBundle:done.bundleIdentifier
                         declaredBundle:
                             LCUpdaterDeclaredBundleFromIndexEntry(
                                 entry, done.bundleIdentifier,
                                 done.targetVersion)
                                  appName:
                             LCSafeString(entry[@"appName"])
                                  boundAt:0]) {
            changed = YES;
        }
    }
    // Exemption snapshot for the completed-delete checks
    // below, computed once at the first completed handoff
    // (route-A part2 M4: recomputing the full exempt table
    // per handoff was O(handoffs x index) on the manager
    // queue). For queue-owned exemptions (handoff,
    // alias-pending, in-flight) loop mutations only remove,
    // so the snapshot is a superset — it can retain one
    // round longer, never delete under a live exemption.
    // Three exemptions can ARRIVE mid-loop from outside
    // this queue and are re-checked live per candidate
    // below: a confirm pin (main thread, under cacheLock,
    // held through the unlink), a pending-download outcome
    // (written synchronously to defaults by the outcome
    // flow), and a backup designation (landed in the index
    // by another flow). The live checks are per-path and
    // cheap (defaults dict / single index entry), so the
    // snapshot still avoids the quadratic full-table cost.
    NSDictionary<NSString *, NSNumber *> *exemptSnapshot = nil;
    NSDictionary<NSString *, NSNumber *> *pendingArchiveDates =
        nil;
    for (NSString *path in _handoffs.allKeys) {
        LCUpdaterInstallHandoff *handoff = _handoffs[path];
        BOOL wasAmbiguousFinished = handoff.ambiguousFinished;
        NSDate *expiry = handoff.protectionExpiry;
        BOOL expired = [expiry timeIntervalSinceDate:now] <= 0;
        // Alias-eligible until the attribution window ends —
        // and, if no marker scan has run since the boundary,
        // until that final scan has had its chance to record
        // from a marker written inside the window.
        BOOL finalScanPending =
            [finalScanPendingPaths containsObject:path] && !markers;
        // Narrow alias predicate: declared == actual records
        // no alias and exempts/retains nothing. The record
        // itself is retained while recording is owed (even
        // finished/completed, even with the file deleted);
        // only the file exemption ends at finish/completion.
        BOOL aliasRecordPending =
            [self aliasRecordPendingForHandoff:handoff atDate:now];
        // `path` is the folded identity key; every
        // file-system use below takes the resolved spelling.
        NSString *fsPath =
            LCUpdaterResolveContainedPathForIdentityKey(
                path, archiveDir);
        if (!fsPath) {
            if (aliasRecordPending) {
                // Archive gone (finished keep-0 delete, manual
                // delete) but the alias recording is still
                // owed; keep the record solely for that.
                continue;
            }
            [_handoffs removeObjectForKey:path];
            [self removeArchiveIndexForFileName:path.lastPathComponent];
            changed = YES;
            LCUpdaterLog(@"Install handoff dropped (archive missing or unsafe): %@", path.lastPathComponent);
            continue;
        }
        // Ambiguous finished keep-0 retry: proven succeeded but
        // attribution still blocked. Retain the record (instead
        // of discarding it at finish) until the blocker decays,
        // then it becomes auto-delete eligible below. The flag
        // bridges throttled scans (markers nil) and relaunches
        // past the grace window; it only ever retains, deletion
        // still requires fresh marker eligibility.
        BOOL blockerStillCounts = NO;
        for (LCUpdaterPendingHandoffSummary *summary in
             ambiguityHandoffs) {
            if ([summary.path isEqualToString:path]) {
                continue;
            }
            if (summary.bundleIdentifier.length == 0 ||
                (handoff.bundleIdentifier.length &&
                 [summary.bundleIdentifier
                     caseInsensitiveCompare:
                         handoff.bundleIdentifier] ==
                     NSOrderedSame)) {
                blockerStillCounts = YES;
                break;
            }
        }
        if (handoff.installInProgress &&
            ((markers &&
              [finishedPaths containsObject:path]) ||
             MAX(0, [now timeIntervalSinceDate:handoff.handoffDate]) >=
                 LCUpdaterHandoffPruneProtectionInterval)) {
            // The (re)install this handoff protects has
            // finished, or the bounded protection window
            // ended: the file is deletable again.
            handoff.installInProgress = NO;
            changed = YES;
        }
        if (markers) {
            BOOL ambiguousNow = keep == 0 &&
                !handoff.completed &&
                [finishedPaths containsObject:path] &&
                [ambiguousFinishedPaths containsObject:path] &&
                MAX(0, [now timeIntervalSinceDate:handoff.handoffDate]) <
                    LCUpdaterFinishedAmbiguityWindow;
            if (ambiguousNow != handoff.ambiguousFinished) {
                if (wasAmbiguousFinished && !ambiguousNow &&
                    keep > 0 &&
                    [finishedPaths containsObject:path] &&
                    [provenPaths containsObject:path]) {
                    // Keep count raised above 0: the ambiguous
                    // keep-0 retry state ends, but the proven
                    // install must not be forgotten — record
                    // delete-pending so lowering keep back to
                    // 0 still deletes this archive.
                    [self setBackupDeletePending:YES
                                     forFileName:
                                         path.lastPathComponent];
                }
                handoff.ambiguousFinished = ambiguousNow;
                changed = YES;
                if (ambiguousNow) {
                    LCUpdaterLog(@"Install finished but attribution "
                                 @"ambiguous; retaining handoff for "
                                 @"keep-0 retry: %@",
                                 path.lastPathComponent);
                }
            }
        }
        BOOL ambiguousRetain =
            LCUpdaterShouldRetainAmbiguousFinishedHandoff(
                keep,
                markers ? [finishedPaths containsObject:path]
                        : handoff.ambiguousFinished,
                markers ? [ambiguousFinishedPaths
                              containsObject:path]
                        : handoff.ambiguousFinished,
                NO,
                handoff.handoffDate, handoff.bundleIdentifier, now,
                LCUpdaterFinishedAmbiguityWindow,
                LCUpdaterHandoffAmbiguityGraceInterval,
                blockerStillCounts);
        if (expired &&
            !LCUpdaterExpiredHandoffFallsThrough(
                keep, handoff.completed,
                [autoDeletePaths containsObject:path])) {
            // Retention decays with ambiguity: keep an expired
            // record only while an alias recording is pending, a
            // final boundary scan is owed, it is a flagged
            // backup's own handoff, an identified keep-0 handoff
            // is inside the grace window (a confirmation
            // observed after protection expiry must still
            // auto-delete instead of stranding the archive), or
            // an identified same-bundle handoff inside the grace
            // window still creates backup ambiguity.
            // Unidentified records are never retained past the
            // protection window, and a record whose target the
            // marker proves installed is dropped outright —
            // unless its keep-0 auto-delete is still blocked by
            // ambiguity, in which case it is retained for the
            // retry until the blocker decays.
            // Protection itself has expired. A completed handoff
            // (deferred busy delete) and a keep-0 handoff
            // confirmed after expiry fall through below instead
            // of being stranded by this branch.
            BOOL sameBundleBackup = NO;
            if (handoff.bundleIdentifier.length) {
                for (LCUpdaterArchivedIPA *backup in backups) {
                    if ([LCUpdaterEffectiveBundleForArchivedIPA(backup)
                            caseInsensitiveCompare:
                                handoff.bundleIdentifier] ==
                        NSOrderedSame) {
                        sameBundleBackup = YES;
                        break;
                    }
                }
            }
            BOOL retain = LCUpdaterShouldRetainExpiredHandoff(
                handoff.handoffDate, handoff.bundleIdentifier, now,
                LCUpdaterPruneProtectionInterval,
                LCUpdaterHandoffAmbiguityGraceInterval,
                keep, aliasRecordPending,
                [backupLinkedPaths containsObject:path],
                sameBundleBackup,
                [provenPaths containsObject:path],
                finalScanPending,
                ambiguousRetain,
                // Still waiting on LiveContainer (not
                // finished): retain through the protection
                // window. A finished handoff falls through
                // to its delete instead of stranding to 24h.
                !handoff.completed &&
                    !(markers &&
                      [finishedPaths containsObject:path]) &&
                    MAX(0, [now timeIntervalSinceDate:
                         handoff.handoffDate]) <
                        LCUpdaterHandoffPruneProtectionInterval);
            if (!retain) {
                if (wasAmbiguousFinished && keep > 0) {
                    // Same keep-raise preservation as above,
                    // reached via expiry before a marker scan
                    // could clear the flag.
                    [self setBackupDeletePending:YES
                                     forFileName:
                                         path.lastPathComponent];
                }
                [_handoffs removeObjectForKey:path];
                changed = YES;
                LCUpdaterLog(@"Install handoff protection expired: %@",
                             path.lastPathComponent);
            }
            continue;
        }
        if (!handoff.completed) {
            if (![finishedPaths containsObject:path]) {
                continue;
            }
            if (keep == 0 && ambiguousRetain &&
                MAX(0, [now timeIntervalSinceDate:handoff.handoffDate]) <
                    LCUpdaterFinishedAmbiguityWindow) {
                // Finished, but the marker could belong to a
                // concurrent handoff: defer the delete until
                // the attribution window ends (bounded), then
                // keep 0 deletes regardless of the blocker.
                continue;
            }
            if (LCUpdaterKeepZeroFinishedHandoffShouldDelete(
                    keep, YES)) {
                // Finished = LiveContainer wrote installationDate
                // for this bundle/version/build after the handoff,
                // so it is no longer reading the IPA. Keep 0
                // retains none: delete even when success is not
                // proven (dontSign / signing failure / invalid
                // executable) or attribution is ambiguous.
                // Requiring proven-unique success stranded exactly
                // those archives: prune exempted the unexpired
                // handoff, then the 30-minute mtime grace, so a
                // just-installed archive sat in Download Manager
                // for half an hour or more (beta.3 device report).
                // A pending backup designation still defers the
                // delete below (cross-protection).
                handoff.completed = YES;
                handoff.completedProven =
                    [autoDeletePaths containsObject:path] ||
                    [provenPaths containsObject:path] ||
                    wasAmbiguousFinished;
                handoff.ambiguousFinished = NO;
                changed = YES;
                LCUpdaterLog(@"Install handoff finished (keep 0, %@): %@",
                             [autoDeletePaths containsObject:path]
                                 ? @"proven"
                                 : (ambiguousRetain ? @"ambiguous"
                                                    : @"unproven"),
                             path.lastPathComponent);
            } else if (ambiguousRetain) {
                // Proven succeeded but attribution is still
                // ambiguous: keep the record for retry instead of
                // discarding it now and stranding the archive at
                // keep 0. It auto-deletes once the blocker decays
                // (or drops past grace with no blocker counting).
                continue;
            } else {
                // LiveContainer wrote installationDate, so it is no longer
                // reading the IPA. Release manual protection, but retain the
                // archive when signing failed or the keep count is
                // non-zero. A proven success records delete-pending
                // so lowering keep to 0 later still deletes it.
                if ([succeededPaths containsObject:path] ||
                    (wasAmbiguousFinished && keep > 0)) {
                    [self setBackupDeletePending:YES
                                     forFileName:path.lastPathComponent];
                }
                if (aliasRecordPending) {
                    // Finished, but alias recording still owed
                    // (attribution not yet unique): retain the
                    // record; the file exemption has ended.
                    continue;
                }
                [_handoffs removeObjectForKey:path];
                changed = YES;
                LCUpdaterLog(@"Install finished; releasing protection and retaining archive: %@",
                             path.lastPathComponent);
                continue;
            }
        }
        if (!handoff.completed) {
            continue;
        }
        BOOL recentlyAttempted = handoff.lastDeleteAttempt &&
            MAX(0, [now timeIntervalSinceDate:handoff.lastDeleteAttempt]) <
                LCUpdaterAutoDeleteRetryBackoff(
                    handoff.deleteAttempts);
        if (!LCUpdaterShouldAutoDeleteAfterInstall(keep, handoff.completed, recentlyAttempted)) {
            if (keep > 0) {
                // Raising keep releases the handoff. Only a
                // PROVEN completed install preserves
                // delete-pending (lowering keep back to 0 must
                // still delete it); an unproven finished
                // install owes no delete.
                if (handoff.completedProven ||
                    [succeededPaths containsObject:path] ||
                    [provenPaths containsObject:path]) {
                    [self setBackupDeletePending:YES
                                     forFileName:
                                         path.lastPathComponent];
                }
                if (aliasRecordPending) {
                    continue;
                }
                [_handoffs removeObjectForKey:path];
                changed = YES;
                LCUpdaterLog(@"Install handoff released (retaining %lu): %@", (unsigned long)keep, path.lastPathComponent);
            }
            continue;
        }
        // Cross-protection via the unified exemption helper:
        // this archive may have been designated a pre-update
        // backup after its handoff was retained, a confirm
        // card may be presenting it, a pending outcome may
        // reference it, or it may be inside an in-flight
        // exemption. Deleting it now would break that flow;
        // defer (completed retry keeps it owed) until no
        // exemption stands. Its own completed handoff and
        // alias-pending state exempt nothing here.
        if (handoff.installInProgress) {
            // Same-path reinstall in flight: the earlier
            // flow's completed delete must not remove the
            // IPA LiveContainer is installing now.
            continue;
        }
        if (!exemptSnapshot) {
            exemptSnapshot =
                [self exemptArchivePathsAtDate:now
                                 finishedPaths:finishedPaths
                                    nextExpiry:NULL
                              expiredExemption:NULL];
            pendingArchiveDates =
                [self pendingOutcomeArchivePathDatesAtDate:now];
        }
        NSUInteger exemptReasons =
            exemptSnapshot[path].unsignedIntegerValue;
        [_cacheLock lock];
        if ([self confirmPinActiveForPathKeyLocked:path]) {
            exemptReasons |= LCUpdaterArchiveExemptionConfirm;
        }
        [_cacheLock unlock];
        // Live arrival re-checks (see snapshot comment): a
        // pending outcome or backup designation that landed
        // after the snapshot must defer this delete exactly
        // as if the snapshot had seen it.
        pendingArchiveDates =
            [self pendingOutcomeArchivePathDatesAtDate:now];
        if ([self pendingOutcomePathDatesAtDate:now][path]) {
            exemptReasons |=
                LCUpdaterArchiveExemptionPendingOutcome;
        }
        NSDictionary *liveEntry = [self.archiveStore
            indexEntryForFileName:path.lastPathComponent];
        if (liveEntry &&
            LCUpdaterBackupDesignationsPending(
                LCUpdaterBackupDesignationsFromIndexEntryIncludingLegacy(
                    liveEntry),
                now)) {
            exemptReasons |= LCUpdaterArchiveExemptionBackup;
        }
        // Pending-outcome parity with prune: a pending record
        // created before the succeeded marker matching this
        // archive's actual identity is stale and does not
        // defer the delete (24h/7d strand). Archive path
        // only; a claimed backup never goes stale this way.
        BOOL pendingOutcomeStale = NO;
        if (exemptReasons &
            LCUpdaterArchiveExemptionPendingOutcome) {
            NSNumber *created = pendingArchiveDates[path];
            NSDictionary *entry = liveEntry ?:
                indexByFileName[LCUpdaterArchiveFileNameKey(path.lastPathComponent)];
            NSString *actualBundle =
                LCSafeString(entry[@"actualBundleIdentifier"]);
            NSString *actualVersion =
                LCSafeString(entry[@"actualVersion"]);
            NSString *actualBuild =
                LCSafeString(entry[@"actualBuild"]);
            if (created && markers && actualBundle.length &&
                actualVersion.length) {
                for (LCUpdaterInstalledAppMarker *marker in
                     markers) {
                    if (marker.installationSucceeded &&
                        marker.installationDate &&
                        LCUpdaterMarkerMatchesBundleID(
                            marker, actualBundle) &&
                        LCUpdaterMarkerMatchesTargetVersion(
                            actualVersion, actualBuild,
                            marker.installedVersion,
                            marker.installedBuild) &&
                        marker.installationDate
                                .timeIntervalSince1970 >
                            created.doubleValue) {
                        pendingOutcomeStale = YES;
                        break;
                    }
                }
            }
        }
        if (LCUpdaterCompletedDeleteBlockedByExemptions(
                exemptReasons, pendingOutcomeStale)) {
            LCUpdaterLog(@"Keep-0 auto-delete deferred "
                         @"(exempt %lu): %@",
                         (unsigned long)exemptReasons,
                         path.lastPathComponent);
            continue;
        }
        if (handoff.fileFingerprint.count &&
            !LCUpdaterIndexEntryFingerprintMatches(
                handoff.fileFingerprint,
                LCUpdaterArchiveFileFingerprint(fsPath))) {
            if (!aliasRecordPending) {
                [_handoffs removeObjectForKey:path];
            }
            changed = YES;
            LCUpdaterLog(@"Install handoff dropped "
                         @"(file replaced): %@",
                         path.lastPathComponent);
            continue;
        }
        // Final confirm-pin check under cacheLock, held
        // through the unlink (same discipline as prune):
        // a pin landing after the exemption checks above
        // either is seen here or blocks in
        // beginConfirmPresenting until the delete is done —
        // it cannot slip between check and unlink.
        NSError *rawError = nil;
        [_cacheLock lock];
        BOOL confirmPinned =
            [self confirmPinActiveForPathKeyLocked:path];
        BOOL removed = NO;
        if (!confirmPinned) {
            handoff.lastDeleteAttempt = now;
            removed = LCUpdaterRemoveContainedRegularFile(
                fsPath, archiveDir, &rawError);
        }
        [_cacheLock unlock];
        if (confirmPinned) {
            LCUpdaterLog(@"Keep-0 auto-delete deferred "
                         @"(confirm pin): %@",
                         path.lastPathComponent);
            continue;
        }
        if (removed) {
            [self removeArchiveIndexForFileName:path.lastPathComponent];
            // Finished delete: file goes, alias-pending record
            // stays (persisted via `changed` below).
            if (!aliasRecordPending) {
                [_handoffs removeObjectForKey:path];
            }
            changed = YES;
            LCUpdaterLog(@"Archive auto-deleted after confirmed install (keep 0): %@", path.lastPathComponent);
        } else {
            LCUpdaterArchiveDeleteFailure failure = LCUpdaterClassifyArchiveDeleteError(rawError);
            if (failure == LCUpdaterArchiveDeleteFailureBusy &&
                LCUpdaterAutoDeleteShouldRetry(
                    failure, handoff.deleteAttempts)) {
                // Busy retries count too: an unbounded busy
                // retry at the minimum backoff spins forever.
                handoff.deleteAttempts++;
                changed = YES;
                LCUpdaterLog(@"Auto-delete deferred (busy, attempt %lu): %@",
                             (unsigned long)handoff.deleteAttempts,
                             path.lastPathComponent);
            } else if (LCUpdaterAutoDeleteShouldRetry(
                           failure, handoff.deleteAttempts)) {
                // Non-busy failures retry too: releasing the
                // handoff here stranded the archive at keep 0
                // with nothing left to delete it.
                handoff.deleteAttempts++;
                changed = YES;
                LCUpdaterLog(@"Auto-delete deferred (attempt %lu): %@ (%@)",
                             (unsigned long)handoff.deleteAttempts,
                             path.lastPathComponent,
                             LCUpdaterLocalizedErrorMessage(rawError)
                                 ?: @"unknown error");
            } else {
                if (failure == LCUpdaterArchiveDeleteFailureNotFound) {
                    [self removeArchiveIndexForFileName:path.lastPathComponent];
                } else if (handoff.completedProven) {
                    // Retry bound exhausted: hand the owed
                    // delete to delete-pending so reconcile
                    // retention keeps retrying instead of
                    // stranding the archive at keep 0 with
                    // no record left. Unproven completed
                    // writes none; unconditional keep-0 prune
                    // is its cleanup path.
                    [self setBackupDeletePending:YES
                                     forFileName:
                                         path.lastPathComponent];
                }
                if (!aliasRecordPending) {
                    [_handoffs removeObjectForKey:path];
                }
                changed = YES;
                LCUpdaterLog(@"Auto-delete failed; retained file and released handoff: %@ (%@)",
                             path.lastPathComponent, LCUpdaterLocalizedErrorMessage(rawError) ?: @"unknown error");
            }
        }
    }
    // Pre-update backups, per designation record: a record's
    // protection ends when its own install is confirmed
    // successful, or when a later proven install supersedes it
    // (above). Finished-but-failed signing keeps it (that is
    // when rollback is needed), as does an ambiguous overlap
    // that has not decayed; confirming one flow removes only
    // its record, other flows keep the flag (and the shared
    // handoff mirror clears with the confirming record).
    BOOL pruneAfterBackupRelease = NO;
    BOOL backupPending = NO;
    BOOL handedBackupPending = NO;
    for (LCUpdaterArchivedIPA *item in backups) {
        NSArray<LCUpdaterBackupDesignation *> *records =
            recordsByFile[item.fileName] ?: @[];
        NSArray<LCUpdaterBackupDesignation *> *remaining =
            LCUpdaterBackupDesignationsByExpiring(records, now);
        // A future designation/handoff instant never expires
        // under the sliding clamp; write the records back so
        // writeBackupDesignations clamps them to now once.
        BOOL hasFutureDesignation = NO;
        for (LCUpdaterBackupDesignation *record in remaining) {
            if ([record.designatedSince compare:now] ==
                    NSOrderedDescending ||
                [record.handoffDate compare:now] ==
                    NSOrderedDescending) {
                hasFutureDesignation = YES;
                break;
            }
        }
        if (remaining.count != records.count ||
            hasFutureDesignation) {
            // Expiry drops only the old unhanded records; a
            // recent or handed-off sibling keeps the flag.
            if ([self writeBackupDesignations:remaining
                                  forFileName:item.fileName]) {
                changed = YES;
                if (!remaining.count) {
                    // Last designation expired: re-evaluate
                    // retention (a sibling's confirmed install
                    // may owe a keep-0 delete that pruning
                    // alone would never perform).
                    [self reevaluateBackupRetentionForFileName:
                              item.fileName
                                                          path:
                              LCUpdaterArchivePathKey(item.filePath)];
                }
                if (remaining.count != records.count) {
                    LCUpdaterLog(@"Pre-update backup designation(s) "
                                 @"expired before handoff: %@ "
                                 @"(%lu remain)",
                                 item.fileName,
                                 (unsigned long)remaining.count);
                }
            } else {
                remaining = records;
            }
        }
        if (!remaining.count) {
            continue;
        }
        if (LCUpdaterEffectiveBundleForArchivedIPA(item).length && markers) {
            for (LCUpdaterBackupDesignation *record in
                 [remaining copy]) {
                if (!record.handoffDate) {
                    continue;
                }
                NSString *updatePath = record.updateFile.length
                    ? LCUpdaterArchivePathKey(
                          [archiveDir stringByAppendingPathComponent:
                              record.updateFile])
                    : nil;
                BOOL superseded = [supersededRecordKeys
                    containsObject:
                        [NSString stringWithFormat:@"%@\n%@\n%f",
                            item.fileName, record.token ?: @"",
                            record.handoffDate
                                .timeIntervalSince1970]];
                if (!superseded && !record.actualTarget &&
                    updatePath.length) {
                    // Legacy designation: forVersion was the
                    // declared tag. Migrate once from the update
                    // archive's actual identity so confirmation
                    // is not stranded by a tag/internal mismatch.
                    // A missing/unreadable archive migrates
                    // nothing: the declared target is kept and a
                    // later round retries, instead of burning
                    // forVersion=nil + actualTarget=YES.
                    LCUpdaterIPAInfo *info =
                        LCUpdaterReadIPAInfo(
                            [archiveDir
                                stringByAppendingPathComponent:
                                    record.updateFile]);
                    if (LCUpdaterBackupDesignationMigrateLegacyTarget(
                            record, info.version,
                            info.buildVersion) &&
                        [self writeBackupDesignations:remaining
                                          forFileName:
                                              item.fileName]) {
                        changed = YES;
                    }
                }
                // The handoff summary for the update archive, and
                // whether it is this record's own flow. The
                // succeeded-path shortcut and the ambiguity
                // exemption both require that linkage: a later
                // reinstall of the same archive file under a
                // different flow must not release this record.
                LCUpdaterPendingHandoffSummary *linkedSummary = nil;
                for (LCUpdaterPendingHandoffSummary *summary in
                     allHandoffs) {
                    if (updatePath.length &&
                        [summary.path isEqualToString:updatePath]) {
                        linkedSummary = summary;
                        break;
                    }
                }
                BOOL linkedMatches =
                    LCUpdaterHandoffSummaryMatchesBackupRecord(
                        linkedSummary, item.fileName,
                        [record.token isEqualToString:
                            LCUpdaterLegacyBackupDesignationToken]
                            ? nil : record.token,
                        LCUpdaterEffectiveBundleForArchivedIPA(item), record.handoffDate,
                        record.forVersion, record.forBuild,
                        record.actualTarget);
                // The earliest marker proving this record's
                // install: the linked flow's actual target when
                // linked, else the record's recorded actual
                // target. Ambiguity is judged against this
                // instant — a blocker handed off after it cannot
                // have produced the marker, so a backup-linked
                // handoff retained past decay no longer deadlocks
                // a confirmation that predates it.
                NSString *proofTargetVersion = nil;
                NSString *proofTargetBuild = nil;
                if (linkedMatches &&
                    linkedSummary.targetVersion.length) {
                    proofTargetVersion =
                        linkedSummary.targetVersion;
                    proofTargetBuild = linkedSummary.targetBuild;
                } else if (record.actualTarget) {
                    proofTargetVersion = record.forVersion;
                    proofTargetBuild = record.forBuild;
                }
                NSDate *proofMarkerDate =
                    proofTargetVersion.length
                        ? LCUpdaterEarliestProvenMarkerDate(
                              LCUpdaterEffectiveBundleForArchivedIPA(item),
                              proofTargetVersion, proofTargetBuild,
                              record.handoffDate, markers)
                        : nil;
                // Ambiguity for this record: another still-counted
                // handoff for the bundle that could have produced
                // the same marker (same or unknown target), or an
                // unidentified one. A sibling flow to a different
                // target version/build does not block this record,
                // and neither does a blocker handed off after the
                // proving marker.
                BOOL ambiguous = NO;
                for (LCUpdaterPendingHandoffSummary *summary in
                     ambiguityHandoffs) {
                    if (LCUpdaterHandoffCreatesBackupAmbiguity(
                            summary, LCUpdaterEffectiveBundleForArchivedIPA(item),
                            record.forVersion, record.forBuild,
                            record.actualTarget, proofMarkerDate,
                            linkedMatches &&
                                summary == linkedSummary,
                            [backupLinkedPaths
                                containsObject:summary.path])) {
                        ambiguous = YES;
                        break;
                    }
                }
                BOOL confirmed = linkedMatches &&
                    [succeededPaths containsObject:updatePath];
                if (!confirmed && !ambiguous) {
                    // The handoff record is gone (released, decayed
                    // or unidentified) but the marker still proves
                    // a successful install of the recorded ACTUAL
                    // target at or after this record's handoff. A
                    // failed signing never sets
                    // installationSucceeded, and a different
                    // version/build never matches. Without a
                    // recorded actual target there is no direct
                    // proof (fail closed).
                    if (record.actualTarget &&
                        record.forVersion.length &&
                        proofMarkerDate) {
                        confirmed = YES;
                    }
                }
                if (!superseded && (!confirmed || ambiguous)) {
                    continue;
                }
                if (superseded) {
                    LCUpdaterLog(@"Pre-update backup designation "
                                 @"superseded by later install: %@",
                                 item.fileName);
                }
                NSArray<LCUpdaterBackupDesignation *> *afterRemoval =
                    LCUpdaterBackupDesignationsRemovingToken(
                        remaining, record.token);
                if (record.token.length == 0) {
                    // Tokenless record (pre-token persisted form):
                    // removing it clears the whole flag.
                    afterRemoval = @[];
                }
                if (keep == 0 && afterRemoval.count == 0) {
                    NSString *backupPath =
                        LCUpdaterArchivePathKey(item.filePath);
                    NSString *backupFSPath = item.filePath;
                    // Cross-protection: this file may itself be
                    // a pending rollback/install handoff target.
                    // Deleting it on backup confirmation while
                    // LiveContainer may still read it breaks
                    // that install; defer via the delete-
                    // pending flag until the handoff finishes.
                    if ([self handoffBlocksBackupDeleteAtPath:
                                  backupPath now:now
                              finishedPaths:finishedPaths]) {
                        if ([self writeBackupDesignations:@[]
                                              forFileName:
                                                  item.fileName]) {
                            [self setBackupDeletePending:YES
                                             forFileName:
                                                 item.fileName];
                            remaining = @[];
                            changed = YES;
                        }
                        LCUpdaterLog(@"Pre-update backup delete "
                                     @"deferred (exempt): %@",
                                     item.fileName);
                    } else {
                        NSError *rawError = nil;
                        if (LCUpdaterRemoveContainedRegularFile(
                                backupFSPath, archiveDir, &rawError)) {
                            [self removeArchiveIndexForFileName:
                                item.fileName];
                            if (![self aliasRecordPendingForHandoff:
                                      _handoffs[backupPath]
                                                             atDate:now]) {
                                [_handoffs removeObjectForKey:backupPath];
                            }
                            remaining = @[];
                            changed = YES;
                            LCUpdaterLog(@"Pre-update backup deleted "
                                         @"after %@ (keep 0): %@",
                                         superseded
                                             ? @"superseding install"
                                             : @"confirmed install",
                                         item.fileName);
                        } else if (LCUpdaterClassifyArchiveDeleteError(
                                       rawError) ==
                                   LCUpdaterArchiveDeleteFailureNotFound) {
                            [self removeArchiveIndexForFileName:
                                item.fileName];
                            if (![self aliasRecordPendingForHandoff:
                                      _handoffs[backupPath]
                                                             atDate:now]) {
                                [_handoffs removeObjectForKey:backupPath];
                            }
                            remaining = @[];
                            changed = YES;
                        } else {
                            // Deferred delete: clear the
                            // designation, keep the delete-
                            // pending flag for reconcile retry.
                            if ([self writeBackupDesignations:@[]
                                                  forFileName:
                                                      item.fileName]) {
                                [self setBackupDeletePending:YES
                                                 forFileName:
                                                     item.fileName];
                                remaining = @[];
                                changed = YES;
                            }
                            LCUpdaterLog(@"Pre-update backup delete "
                                         @"deferred (keep 0): %@ (%@)",
                                         item.fileName,
                                         LCUpdaterLocalizedErrorMessage(
                                             rawError)
                                             ?: @"unknown error");
                        }
                    }
                } else if ([self writeBackupDesignations:afterRemoval
                                             forFileName:
                                                 item.fileName]) {
                    remaining = afterRemoval;
                    changed = YES;
                    // Remember this confirmation at any keep
                    // count: siblings' release/expiry, or a
                    // later keep-count drop to 0, re-evaluates
                    // retention instead of stranding the backup.
                    [self setBackupDeletePending:YES
                                     forFileName:item.fileName];
                    if (!remaining.count) {
                        pruneAfterBackupRelease = YES;
                    }
                    LCUpdaterLog(@"Pre-update backup released after "
                                 @"%@ (retaining %lu, "
                                 @"%lu designation(s) remain): %@",
                                 superseded
                                     ? @"superseding install"
                                     : @"confirmed install",
                                 (unsigned long)keep,
                                 (unsigned long)remaining.count,
                                 item.fileName);
                }
                if (!remaining.count) {
                    break;
                }
            }
        }
        if (LCUpdaterBackupDesignationsPending(remaining, now)) {
            backupPending = YES;
            for (LCUpdaterBackupDesignation *record in remaining) {
                if (record.handoffDate) {
                    handedBackupPending = YES;
                    break;
                }
            }
        }
    }
    // Deferred confirmed-backup deletes (blocked by a pending
    // handoff, a busy file, or a sibling designation that has
    // since gone): retry retention now; anything still owed
    // keeps reconcile alive.
    for (LCUpdaterArchivedIPA *item in
         (keep == 0 ? deletePendingBackups : @[])) {
        if (![self reevaluateBackupRetentionForFileName:item.fileName
                                                    path:item.filePath]) {
            NSDictionary *entry =
                [self.archiveStore indexEntryForFileName:item.fileName];
            NSString *key = LCUpdaterArchivePathKey(item.filePath);
            // Exhausted retries stop keeping the timer alive;
            // the flag survives for the next forced prune.
            if (LCUpdaterIndexEntryBackupDeletePending(entry) &&
                _pruneRetryAttempts[key].unsignedIntegerValue <
                    20) {
                backupPending = YES;
            }
        } else {
            changed = YES;
        }
    }
    if (keep == 0 && !backupPending) {
        // Delete-pending owed as of THIS round — a confirmed
        // backup whose designation just cleared to remaining
        // @[] with the delete deferred, an exhausted auto-
        // delete, a keep-raise preservation — was not in the
        // deletePendingBackups list built at round start, so
        // nothing above kept the timer alive for its retry.
        // Re-read the index: any surviving delete-pending on a
        // present file keeps reconciliation scheduled.
        NSDictionary<NSString *, NSDictionary *> *index =
            [self archiveIndexByFileName];
        for (NSString *fileKey in index) {
            NSDictionary *entry = index[fileKey];
            if (!LCUpdaterIndexEntryBackupDeletePending(entry)) {
                continue;
            }
            // The map key is the folded name; build the path
            // from the entry's actual on-disk spelling.
            NSString *fileName = LCSafeString(entry[@"file"]);
            if (!fileName.length ||
                ![fileName.lastPathComponent
                    isEqualToString:fileName]) {
                continue;
            }
            NSString *path = [archiveDir
                stringByAppendingPathComponent:fileName];
            if (LCUpdaterPathIsContainedInDirectory(
                    path, archiveDir, YES) &&
                _pruneRetryAttempts[
                    LCUpdaterArchivePathKey(path)]
                        .unsignedIntegerValue < 20) {
                backupPending = YES;
                break;
            }
        }
    }
    if (changed) {
        [self persistHandoffsOnQueue];
        [self postChangeNotification];
    }
    // Retention prune at every keep count, decision-gated:
    // forced rounds, a due prune-delete retry, an exemption
    // expiry first observed this round, or retention state
    // changed (handoff/backup released, completed, dropped)
    // prune; a plain timer tick with nothing changed does
    // not rescan. The round's own scan is passed through.
    NSDate *nextExpiryAtEnd = nil;
    BOOL expiredAtEnd = NO;
    NSDictionary<NSString *, NSNumber *> *exemptAtEnd =
        [self exemptArchivePathsAtDate:now
                         finishedPaths:finishedPaths
                            nextExpiry:&nextExpiryAtEnd
                      expiredExemption:&expiredAtEnd];
    if (LCUpdaterReconcileShouldPrune(
            force, pruneRetryDue,
            expiredExemption || expiredAtEnd,
            changed || pruneAfterBackupRelease,
            keep, allArchives.count,
            [self overRetentionForArchives:allArchives
                                    exempt:exemptAtEnd
                                      keep:keep])) {
        [self pruneArchivesExceptPath:nil
                           forceRetry:NO
                      scannedArchives:allArchives];
        exemptAtEnd = [self exemptArchivePathsAtDate:now
                                       finishedPaths:finishedPaths
                                          nextExpiry:&nextExpiryAtEnd
                                    expiredExemption:NULL];
    }
    BOOL handoffPending = NO;
    BOOL completedDeletePending = NO;
    for (LCUpdaterInstallHandoff *handoff in [_handoffs allValues]) {
        if (handoff.completed) {
            // Deferred keep-0 delete: fast retry only while
            // the delete is actually attemptable. Exempt,
            // in-progress, or backing-off deletes wake at
            // their expiry/backoff instead of rescanning
            // every second for up to 7 days. A completed
            // record retained only for alias recording (file
            // already deleted) polls at marker cadence.
            handoffPending = YES;
            if (!handoff.installInProgress &&
                LCUpdaterResolveContainedPathForIdentityKey(
                    handoff.path, archiveDir) &&
                (!handoff.lastDeleteAttempt ||
                 [now timeIntervalSinceDate:
                      handoff.lastDeleteAttempt] >=
                     LCUpdaterAutoDeleteRetryBackoff(
                         handoff.deleteAttempts)) &&
                !LCUpdaterCompletedDeleteBlockedByExemptions(
                    exemptAtEnd[handoff.path]
                        .unsignedIntegerValue, NO)) {
                completedDeletePending = YES;
            }
            continue;
        }
        BOOL aliasEligible =
            [self aliasRecordPendingForHandoff:handoff atDate:now];
        NSTimeInterval age = MAX(0,
            [now timeIntervalSinceDate:handoff.handoffDate]);
        if ([handoff.protectionExpiry timeIntervalSinceDate:now] > 0 ||
            // Ambiguous finished keep-0 retry: keep reconciling
            // until the blocker decays and it auto-deletes.
            (keep == 0 && handoff.ambiguousFinished) ||
            // Retained past expiry: alias recording, keep-0
            // auto-delete through the grace window, or the
            // final boundary marker scan still owed.
            ((aliasEligible ||
              (keep == 0 && handoff.bundleIdentifier.length)) &&
             age < LCUpdaterAliasAttributionWindow) ||
            LCUpdaterHandoffFinalMarkerScanPending(
                handoff.handoffDate, handoff.bundleIdentifier, now,
                _lastMarkerScanDate,
                LCUpdaterAliasAttributionWindow,
                keep == 0 || aliasEligible)) {
            handoffPending = YES;
        }
    }
    // A flagged backup keeps reconciliation alive on its own:
    // awaiting confirmation it needs marker scans, and an
    // unexpired designation needs its expiry observed. The
    // timer slows down when nothing is in the fast window.
    // Unexpired exemptions (confirm, pending outcome,
    // in-flight, alias-pending) and prune-delete retries keep
    // it alive too, waking at the next expiry/retry.
    NSTimeInterval markerInterval;
    if (completedDeletePending ||
        (handoffPending &&
         youngestHandedAge >= 0 &&
         youngestHandedAge < LCUpdaterMarkerScanFastWindow)) {
        markerInterval = LCUpdaterReconcileTimerInterval;
    } else if (handoffPending || handedBackupPending) {
        markerInterval = youngestHandedAge >= 0
            ? [self markerScanIntervalForYoungestAge:youngestHandedAge]
            : LCUpdaterMarkerScanSlowInterval;
    } else if (backupPending) {
        markerInterval = youngestHandedAge >= 0
            ? [self markerScanIntervalForYoungestAge:
                   youngestHandedAge]
            : 300.0;
    } else {
        markerInterval = INFINITY;
    }
    _desiredReconcileInterval = LCUpdaterNextReconcileInterval(
        markerInterval,
        [self secondsUntilNextExpiry:nextExpiryAtEnd now:now]);
    // A due prune-delete retry wakes at its backoff time,
    // not at the marker cadence.
    for (NSDate *retryDate in _pruneRetryNextDates.allValues) {
        _desiredReconcileInterval = LCUpdaterNextReconcileInterval(
            _desiredReconcileInterval,
            [self secondsUntilNextExpiry:retryDate now:now]);
    }
    return handoffPending || backupPending ||
        exemptAtEnd.count > 0 ||
        _pruneRetryNextDates.count > 0;
}

#pragma mark - Downloads

- (void)postChangeNotification {
    [self postChangeNotificationProgressOnly:NO];
}
/// Progress-only posts carry LCUpdaterAppDownloadsProgressKey so
/// observers can skip the archive rescan; structural posts omit
/// it and must reload archives (a keep-0 auto-delete with an
/// unrelated download still listed otherwise left the deleted
/// IPA's row in Download Manager).
- (void)postChangeNotificationProgressOnly:(BOOL)progressOnly {
    // Keep the main-thread caches current at the one funnel
    // every membership/state change posts through. On the
    // manager queue this is a small copy; off-queue callers
    // schedule the seed instead of touching queue state.
    if (dispatch_get_specific(
            &LCUpdaterAppDownloadsQueueSpecificKey)) {
        [self storeDownloadsCacheOnQueue];
    } else {
        __weak typeof(self) weakSelf = self;
        dispatch_async(_queue, ^{
            [weakSelf storeDownloadsCacheOnQueue];
        });
    }
    if (!progressOnly) {
        [self invalidateArchivedIPAsCache];
    }
    [self syncDownloadBackgroundTask];
    NSDictionary *userInfo = progressOnly
        ? @{LCUpdaterAppDownloadsProgressKey: @YES} : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterAppDownloadsDidChangeNotification
                          object:nil
                        userInfo:userInfo];
    });
}
/// Hold a background task while any download is in the
/// downloading state, release otherwise. The active count
/// is computed on the manager queue (coalesced: progress
/// posts arrive 4x/sec/download) and applied on the main
/// queue — the old shape called allDownloads from main,
/// dispatch_sync-ing behind SHA/prune/write work on the
/// manager queue and freezing scrolling every 250ms while
/// a large IPA verified.
- (void)syncDownloadBackgroundTask {
    [_cacheLock lock];
    if (_backgroundTaskSyncScheduled) {
        _backgroundTaskSyncAgain = YES;
        [_cacheLock unlock];
        return;
    }
    _backgroundTaskSyncScheduled = YES;
    [_cacheLock unlock];
    __weak typeof(self) weakSelf = self;
    dispatch_async(_queue, ^{
        LCUpdaterAppDownloadManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        [strongSelf storeDownloadsCacheOnQueue];
        [strongSelf->_cacheLock lock];
        NSUInteger activeCount =
            strongSelf->_cachedActiveDownloadCount;
        [strongSelf->_cacheLock unlock];
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL active = activeCount > 0 ||
                strongSelf.pendingCompletionDeliveries > 0;
            UIApplication *app =
                [UIApplication sharedApplication];
            if (active && !strongSelf.downloadBackgroundTaskHeld) {
                strongSelf.downloadBackgroundTask = [app
                    beginBackgroundTaskWithName:
                        @"LCAppUpdater.Download"
                    expirationHandler:^{
                        if (strongSelf.downloadBackgroundTaskHeld) {
                            strongSelf.downloadBackgroundTaskHeld = NO;
                            [app endBackgroundTask:
                                strongSelf.downloadBackgroundTask];
                            strongSelf.downloadBackgroundTask =
                                UIBackgroundTaskInvalid;
                        }
                    }];
                strongSelf.downloadBackgroundTaskHeld =
                    strongSelf.downloadBackgroundTask !=
                        UIBackgroundTaskInvalid;
            } else if (!active &&
                       strongSelf.downloadBackgroundTaskHeld) {
                strongSelf.downloadBackgroundTaskHeld = NO;
                [app endBackgroundTask:
                    strongSelf.downloadBackgroundTask];
                strongSelf.downloadBackgroundTask =
                    UIBackgroundTaskInvalid;
            }
            [strongSelf->_cacheLock lock];
            strongSelf->_backgroundTaskSyncScheduled = NO;
            BOOL again = strongSelf->_backgroundTaskSyncAgain;
            strongSelf->_backgroundTaskSyncAgain = NO;
            [strongSelf->_cacheLock unlock];
            if (again) {
                [strongSelf syncDownloadBackgroundTask];
            }
        });
    });
}

- (void)beginBackgroundWork {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.pendingCompletionDeliveries++;
        [self syncDownloadBackgroundTask];
    });
}
- (void)endBackgroundWork {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.pendingCompletionDeliveries > 0) {
            self.pendingCompletionDeliveries--;
        }
        [self syncDownloadBackgroundTask];
    });
}
/// Throttled progress notification: globally at most
/// ~4/second across ALL downloads (per-download throttling
/// let N parallel downloads post 4N/sec, each fanning out
/// to every observer). A suppressed post schedules one
/// trailing post so the final progress still lands.
- (void)postProgressNotificationForDownload:(LCUpdaterAppDownload *)download {
    NSDate *now = [NSDate date];
    download.lastProgressNote = now;
    [_cacheLock lock];
    NSTimeInterval since = _lastProgressPostDate
        ? [now timeIntervalSinceDate:_lastProgressPostDate]
        : 1.0;
    if (since < 0.25) {
        BOOL schedule = !_progressPostScheduled;
        _progressPostScheduled = YES;
        [_cacheLock unlock];
        if (schedule) {
            __weak typeof(self) weakSelf = self;
            dispatch_after(
                dispatch_time(DISPATCH_TIME_NOW,
                    (int64_t)((0.25 - since) * NSEC_PER_SEC)),
                _queue, ^{
                    LCUpdaterAppDownloadManager *strongSelf =
                        weakSelf;
                    if (!strongSelf) {
                        return;
                    }
                    [strongSelf->_cacheLock lock];
                    strongSelf->_progressPostScheduled = NO;
                    strongSelf->_lastProgressPostDate =
                        [NSDate date];
                    [strongSelf->_cacheLock unlock];
                    [strongSelf
                        postChangeNotificationProgressOnly:YES];
                });
        }
        return;
    }
    _lastProgressPostDate = now;
    [_cacheLock unlock];
    [self postChangeNotificationProgressOnly:YES];
}

- (void)completeDownload:(LCUpdaterAppDownload *)download archivedFileURL:(nullable NSURL *)fileURL error:(nullable NSError *)error {
    // Called on _queue. Deliver every waiter on the main queue, then
    // drop the finished/failed download from the in-flight tables.
    // Failed downloads stay in _downloads (the Downloads page offers
    // Retry); finished and cancelled ones leave — they are archives now,
    // or gone.
    NSString *key = download.provenanceKey.length
        ? download.provenanceKey
        : [self provenanceKeyForIdentity:[self identityForDownload:download]];
    // A stale object (e.g. an old Failed row) completing after a
    // newer download took over the same provenance slot must not
    // steal the new download's waiters or registration.
    LCUpdaterAppDownload *slotOwner = key.length ? _byURL[key] : nil;
    BOOL ownsSlot = !slotOwner || slotOwner == download;
    NSMutableArray *waiters =
        (key.length && ownsSlot) ? _waitersByURL[key] : nil;
    if (key.length && ownsSlot) {
        [_waitersByURL removeObjectForKey:key];
        [_byURL removeObjectForKey:key];
    }
    // Terminal state: the resume record has no further use.
    // Success via verify, SHA/HTTP/stage failure and cancel all
    // land here; leaving the blob/map behind resurrects a ghost
    // Paused entry after relaunch (multi already cleared its
    // entry in finishMultiDownload:, single never did). The
    // map-entry clear is file-name matched, so a stale object
    // cannot delete a newer download's record.
    [self clearResumeDataForDownload:download];
    download.resumeFileName = nil;
    download.pauseRequested = NO;
    download.cancelRequested = NO;
    download.pausing = NO;
    if (error && download.stagedPath.length) {
        // Terminal failure/cancel owns the staging file too
        // (parked-pause cancel lands here with a .part).
        LCUpdaterRemoveContainedRegularFile(
            download.stagedPath, [self archiveDirectory], nil);
        download.stagedPath = nil;
        download.verifying = NO;
    }
    if (download.task) {
        [_byTask removeObjectForKey:download.task];
        [self forgetSingleTask:download.task];
        download.task = nil;
    }
    if (error) {
        download.state = ([error.domain isEqualToString:@"LCAppUpdater.AppDownloads"] && error.code == -999)
            ? LCUpdaterAppDownloadStateCancelled : LCUpdaterAppDownloadStateFailed;
        download.error = error;
        // Keep the structured form alongside the rendered text:
        // relocalization re-renders from error / key + arguments,
        // never from the frozen errorMessage.
        id structuredKey =
            error.userInfo[LCUpdaterErrorMessageKeyUserInfoKey];
        id structuredArguments =
            error.userInfo[LCUpdaterErrorMessageArgumentsUserInfoKey];
        download.errorMessageKey =
            [structuredKey isKindOfClass:[NSString class]]
                ? structuredKey : nil;
        download.errorMessageArguments =
            [structuredArguments isKindOfClass:[NSArray class]]
                ? structuredArguments : nil;
        download.errorMessage = LCUpdaterLocalizedErrorMessage(error);
        if (download.state == LCUpdaterAppDownloadStateCancelled) {
            [_downloads removeObject:download];
            LCUpdaterLog(@"Download cancelled: %@ %@", download.appName, download.version);
        } else {
            LCUpdaterLog(@"Download failed: %@ %@ (%@)", download.appName, download.version, LCUpdaterLocalizedErrorMessage(error));
        }
    } else {
        download.state = LCUpdaterAppDownloadStateFinished;
        download.archivedFileURL = fileURL;
        [self noteInFlightExemptionForPath:fileURL.path];
        [_downloads removeObject:download];
        LCUpdaterLog(@"Download finished: %@ %@ -> %@", download.appName, download.version, fileURL.lastPathComponent ?: @"");
    }
    NSArray *blocks = [waiters copy] ?: @[];
    if (blocks.count) {
        // Increment before the change notification syncs the
        // background task, decrement after every waiter ran:
        // the task is released only once completion handling
        // (verify, notification, confirm queueing) has started.
        dispatch_async(dispatch_get_main_queue(), ^{
            self.pendingCompletionDeliveries++;
            [self syncDownloadBackgroundTask];
        });
    }
    [self postChangeNotification];
    dispatch_async(dispatch_get_main_queue(), ^{
        for (void (^block)(LCUpdaterAppDownload *, NSURL * _Nullable, NSError * _Nullable) in blocks) {
            block(download, fileURL, error);
        }
        if (blocks.count) {
            if (self.pendingCompletionDeliveries > 0) {
                self.pendingCompletionDeliveries--;
            }
            [self syncDownloadBackgroundTask];
        }
    });
}

- (LCUpdaterAppDownload *)downloadApp:(LCUpdaterAppDownloadRequest *)request
                           completion:(void (^)(LCUpdaterAppDownload *download, NSURL * _Nullable archivedFileURL, NSError * _Nullable error))completion {
    __block LCUpdaterAppDownload *result = nil;
    dispatch_sync(_queue, ^{
        result = [self downloadAppOnQueue:request completion:completion];
    });
    return result;
}

- (void)downloadAppAsync:(LCUpdaterAppDownloadRequest *)request
               onStarted:(void (^)(LCUpdaterAppDownload *))onStarted
              completion:(void (^)(LCUpdaterAppDownload *, NSURL *,
                                    NSError *))completion {
    // Gate on main: the core may dispatch its completion
    // before returning the started object (cached archive /
    // fast failure), so hold a completion that lands before
    // onStarted has run.
    __block BOOL startedDelivered = !onStarted;
    __block void (^pendingCompletion)(void) = nil;
    void (^wrapped)(LCUpdaterAppDownload *, NSURL *,
                     NSError *) =
        ^(LCUpdaterAppDownload *download, NSURL *fileURL,
          NSError *error) {
            void (^deliver)(void) = ^{
                if (completion) {
                    completion(download, fileURL, error);
                }
            };
            if (startedDelivered) {
                deliver();
            } else {
                pendingCompletion = deliver;
            }
        };
    dispatch_async(_queue, ^{
        LCUpdaterAppDownload *started =
            [self downloadAppOnQueue:request
                          completion:wrapped];
        if (onStarted) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (started) {
                    onStarted(started);
                }
                startedDelivered = YES;
                void (^pending)(void) = pendingCompletion;
                pendingCompletion = nil;
                if (pending) {
                    pending();
                }
            });
        }
    });
}

/// Queue-private core of downloadApp:. Must be called on _queue (the
/// public method wraps it in dispatch_sync).
- (LCUpdaterAppDownload *)downloadAppOnQueue:(LCUpdaterAppDownloadRequest *)request
                                  completion:(void (^)(LCUpdaterAppDownload *download, NSURL * _Nullable archivedFileURL, NSError * _Nullable error))completion {
    LCUpdaterDownloadURLPolicyResult *policy =
        LCUpdaterEvaluateArchiveDownloadURL(request.remoteURL, request.sourceURL, request.sourceIsGitHub);
    LCUpdaterArchiveIdentity *identity = [self identityForRequest:request];
    NSString *key = [self provenanceKeyForIdentity:identity];
    BOOL malformedMetadata = LCUpdaterRequestMetadataIsMalformed(
        request.expectedSize, request.expectedSHA256);
    if (!policy.allowed || !identity.isValid || key.length == 0 ||
        malformedMetadata) {
        // Present-but-malformed declared size/SHA fails closed
        // here, before attach/reuse/start: normalizing it away
        // silently disabled the verification the source
        // claimed to carry.
        NSString *messageKey = malformedMetadata
            ? @"The source's declared size or SHA-256 is invalid. Not downloaded."
            : (policy.allowed ? @"Archive source information is missing." : @"Download unavailable");
        NSString *message = LCLocalized(messageKey);
        NSError *error = LCUpdaterDownloadErrorWithKey(messageKey, nil);
        LCUpdaterAppDownload *failed = [[LCUpdaterAppDownload alloc] init];
        failed.appName = request.appName;
        failed.bundleIdentifier = request.bundleIdentifier;
        failed.declaredBundleIdentifier =
            request.declaredBundleIdentifier;
        failed.version = request.version;
        failed.remoteURL = request.remoteURL;
        failed.sourceURL = request.sourceURL;
        failed.sourceIsGitHub = request.sourceIsGitHub;
        failed.sourceName = request.sourceName;
        failed.sourceKey = LCUpdaterNormalizedSourceKey(request.sourceKey);
        failed.identityURL = request.identityURL;
        failed.canonicalSourceURL = request.canonicalSourceURL;
        failed.canonicalDownloadURL = request.canonicalDownloadURL;
        failed.downloadScheme = request.downloadScheme;
        failed.expectedSize = LCUpdaterNormalizedDeclaredSize(request.expectedSize);
        failed.expectedSHA256 = LCUpdaterNormalizedDeclaredSHA256(request.expectedSHA256);
        failed.state = LCUpdaterAppDownloadStateFailed;
        failed.error = error;
        failed.errorMessage = message;
        failed.errorMessageKey = messageKey;
        failed.errorMessageArguments = nil;
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(failed, nil, error);
            });
        }
        return failed;
    }
    LCUpdaterAppDownload *existing = _byURL[key];
    BOOL restartAfterAttach = NO;
    if (existing &&
        (existing.state == LCUpdaterAppDownloadStateDownloading ||
         existing.state == LCUpdaterAppDownloadStatePaused ||
         existing.state == LCUpdaterAppDownloadStateFailed)) {
        // Attach must not ignore fresher declared metadata: the
        // same provenance slot can be re-requested after the
        // source corrected its size/SHA, and verifying the
        // in-flight (or resumed) bytes against the stale values
        // fails a good download — or worse, passes bytes the
        // source no longer declares. Adopt any declared value
        // the new request carries; an undeclared field keeps the
        // existing one. A size change on a multi-thread
        // download invalidates its chunk plan (planned against
        // the old total), paused or in flight alike, so that
        // partial is discarded and the download re-probes /
        // restarts against the corrected metadata. Adopting
        // only expectedSize/SHA mid-flight would splice the
        // old-total plan and then verify/archive wrong bytes.
        if (existing.state !=
                LCUpdaterAppDownloadStateDownloading &&
            request.remoteURL) {
            // Paused/Failed attach adopts the fresh request URL:
            // a restored credential-URL download carries only
            // the redacted canonical URL, and without adoption
            // every re-request from its source re-hit the
            // redaction guard and could never resume its
            // partial (credential multi-resume trap). The
            // provenance key already matched, so this is the
            // same slot with fresh credentials. In-flight
            // downloads keep the URL their tasks are fetching.
            existing.remoteURL = request.remoteURL;
            if (request.sourceURL) {
                existing.sourceURL = request.sourceURL;
            }
            if (request.identityURL) {
                existing.identityURL = request.identityURL;
            }
            existing.sourceIsGitHub = request.sourceIsGitHub;
        }
        NSNumber *newSize =
            LCUpdaterNormalizedDeclaredSize(request.expectedSize);
        NSString *newSHA =
            LCUpdaterNormalizedDeclaredSHA256(request.expectedSHA256);
        BOOL sizeChanged = newSize &&
            ![newSize isEqualToNumber:existing.expectedSize ?: @0];
        BOOL shaChanged = newSHA.length &&
            ![newSHA isEqualToString:existing.expectedSHA256 ?: @""];
        if (newSHA.length) {
            existing.expectedSHA256 = newSHA;
        }
        if (newSize) {
            existing.expectedSize = newSize;
            if (existing.multiTotalBytes == 0) {
                existing.expectedBytes = newSize.longLongValue;
            }
        }
        if ((sizeChanged || shaChanged) &&
            existing.state == LCUpdaterAppDownloadStatePaused) {
            // Paused bytes were fetched against the old declared
            // metadata: a single-connection resume blob would
            // splice the old partial onto the corrected resource
            // (multi already dropped its partial on size change).
            // Drop the resume state; the attach below restarts
            // fresh against the corrected size/SHA.
            if (existing.multiTotalBytes > 0) {
                [self discardMultiDownload:existing];
            } else {
                [self clearResumeDataForDownload:existing];
                existing.resumeFileName = nil;
            }
            existing.receivedBytes = 0;
            existing.expectedBytes =
                existing.expectedSize.longLongValue;
        } else if ((sizeChanged || shaChanged) &&
                   existing.state ==
                       LCUpdaterAppDownloadStateDownloading &&
                   !existing.verifying) {
            // Corrected size OR SHA invalidates the bytes in
            // flight (chunk plan / single response fetched
            // against the old declaration): adopting the new
            // SHA alone guaranteed a verify failure — or a
            // spliced multi partial — instead of fetching the
            // corrected resource. Restart after the attach
            // below registers its waiter: startTask can
            // complete synchronously (disk precheck), and that
            // completion must reach the new waiter too.
            // Verifying downloads are exempt: verification owns
            // completion and the adopted SHA still gates it.
            restartAfterAttach = YES;
        } else if (sizeChanged && existing.multiTotalBytes > 0 &&
                   existing.state !=
                       LCUpdaterAppDownloadStateDownloading) {
            // Paused handled above; this is Failed (resume
            // restarts from scratch anyway). Downloading +
            // verifying must not discard under verification.
            [self discardMultiDownload:existing];
            existing.receivedBytes = 0;
            existing.expectedBytes = newSize.longLongValue;
        }
    }
    if (existing) {
        if (existing.state == LCUpdaterAppDownloadStateDownloading) {
            // Already in flight: attach instead of downloading twice.
            if (completion) {
                NSMutableArray *waiters = _waitersByURL[key];
                if (!waiters) {
                    waiters = [NSMutableArray array];
                    _waitersByURL[key] = waiters;
                }
                [waiters addObject:[completion copy]];
            }
            if (restartAfterAttach) {
                // Corrected declared size/SHA invalidated the
                // in-flight bytes: stop the chunks (generation
                // bump in discard makes their callbacks no-ops)
                // or the single task (unregister first so its
                // cancellation completion is ignored), drop any
                // partial/resume state, and restart fresh — the
                // same discard+re-probe the paused path gets on
                // resume, done now because no resume is coming.
                LCUpdaterLog(@"Download metadata corrected "
                             @"mid-flight, restarting: %@ %@",
                             existing.appName, existing.version);
                if (existing.multiTotalBytes > 0 ||
                    existing.probeTask) {
                    [self discardMultiDownload:existing];
                } else {
                    if (existing.task) {
                        [_byTask removeObjectForKey:existing.task];
                        [self forgetSingleTask:existing.task];
                        [existing.task cancel];
                        existing.task = nil;
                    }
                    // A pause in flight owns nothing now: its
                    // callback sees a superseded task and must
                    // not resurrect Paused under the restart.
                    existing.pausing = NO;
                    [self clearResumeDataForDownload:existing];
                    existing.resumeFileName = nil;
                }
                // The re-request supersedes a cancel/failure
                // recorded against the old in-flight attempt.
                existing.cancelRequested = NO;
                existing.finishError = nil;
                existing.receivedBytes = 0;
                existing.expectedBytes =
                    existing.expectedSize.longLongValue;
                existing.speedBytesPerSecond = 0;
                existing.lastSpeedSampleTime = 0;
                existing.lastSpeedSampleBytes = 0;
                [self startTaskForDownload:existing resumeData:nil];
                [self postChangeNotification];
            }
            return existing;
        }
        if (existing.state == LCUpdaterAppDownloadStatePaused || existing.state == LCUpdaterAppDownloadStateFailed) {
            // Paused or failed: attach, then resume/restart it.
            if (completion) {
                NSMutableArray *waiters = _waitersByURL[key];
                if (!waiters) {
                    waiters = [NSMutableArray array];
                    _waitersByURL[key] = waiters;
                }
                [waiters addObject:[completion copy]];
            }
            [self resumeDownload:existing];
            return existing;
        }
    }
    // A stale failed entry for the same URL must not sit next to the
    // fresh download in the list.
    for (LCUpdaterAppDownload *old in [_downloads copy]) {
        NSString *oldKey = [self provenanceKeyForIdentity:[self identityForDownload:old]];
        if (old.state == LCUpdaterAppDownloadStateFailed && [oldKey isEqualToString:key]) {
            [self clearResumeDataForDownload:old];
            old.resumeFileName = nil;
            [_downloads removeObject:old];
        }
    }
    // Provenance-matched content already archived: no network at all.
    LCUpdaterArchiveLookupResult *lookup =
        [self.archiveStore lookupReusableArchiveForIdentity:identity
                                               expectedSize:request.expectedSize
                                             expectedSHA256:request.expectedSHA256];
    NSURL *archived = lookup.status == LCUpdaterArchiveStoreLookupReusable ? lookup.fileURL : nil;
    if (archived &&
        (!LCUpdaterActualIdentityMatchesDeclared(
             lookup.record.actualBundleIdentifier,
             lookup.record.actualVersion,
             lookup.record.actualBuild,
             identity.bundleIdentifier,
             identity.declaredVersion,
             identity.declaredBuild) ||
         !LCUpdaterFileLooksLikeIPAArchive(archived.path))) {
        // Slot poisoned before structural/identity staging
        // checks (truncated/PK-garbage body, empty .app
        // shell, or an unreadable identity whose recorded
        // hash matches itself): re-download over it instead
        // of skipping forever. A readable bundle mismatch
        // reuses: the confirm card warns expected vs actual.
        LCUpdaterLog(@"Download archived copy is not a complete IPA, re-downloading: %@ %@",
                     request.appName, request.version);
        archived = nil;
    }
    if (archived) {
        LCUpdaterLog(@"Download skipped (already archived): %@ %@", request.appName, request.version);
        // A stale paused/failed entry for the same URL must not sit
        // next to the archived IPA on the Downloads page (N3) — the
        // download is done; drop the entry and its resume data.
        LCUpdaterAppDownload *stale = _byURL[key];
        if (stale && (stale.state == LCUpdaterAppDownloadStatePaused || stale.state == LCUpdaterAppDownloadStateFailed)) {
            [self clearResumeDataForDownload:stale];
            stale.resumeFileName = nil;
            [_downloads removeObject:stale];
            [_byURL removeObjectForKey:key];
        }
        for (LCUpdaterAppDownload *old in [_downloads copy]) {
            NSString *oldKey = [self provenanceKeyForIdentity:[self identityForDownload:old]];
            if ((old.state == LCUpdaterAppDownloadStatePaused || old.state == LCUpdaterAppDownloadStateFailed) &&
                [oldKey isEqualToString:key]) {
                [self clearResumeDataForDownload:old];
                old.resumeFileName = nil;
                [_downloads removeObject:old];
            }
        }
        LCUpdaterAppDownload *done = [[LCUpdaterAppDownload alloc] init];
        done.appName = request.appName;
        done.bundleIdentifier = request.bundleIdentifier;
        done.declaredBundleIdentifier =
            request.declaredBundleIdentifier;
        done.version = request.version;
        done.remoteURL = request.remoteURL;
        done.sourceURL = request.sourceURL;
        done.sourceIsGitHub = request.sourceIsGitHub;
        done.sourceName = request.sourceName;
        done.sourceKey = LCUpdaterNormalizedSourceKey(request.sourceKey);
        done.identityURL = request.identityURL;
        done.canonicalSourceURL = identity.canonicalSourceURL;
        done.canonicalDownloadURL = identity.canonicalDownloadURL;
        done.downloadScheme = identity.downloadScheme;
        done.expectedSize = LCUpdaterNormalizedDeclaredSize(request.expectedSize);
        done.expectedSHA256 = LCUpdaterNormalizedDeclaredSHA256(request.expectedSHA256);
        done.state = LCUpdaterAppDownloadStateFinished;
        done.archivedFileURL = archived;
        [self noteInFlightExemptionForPath:archived.path];
        done.receivedBytes = done.expectedBytes =
            done.expectedSize.longLongValue;
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(done, archived, nil);
            });
        }
        return done;
    }
    LCUpdaterAppDownload *download = [[LCUpdaterAppDownload alloc] init];
    download.appName = request.appName;
    download.bundleIdentifier = request.bundleIdentifier;
    download.declaredBundleIdentifier =
        request.declaredBundleIdentifier;
    download.version = request.version;
    download.remoteURL = request.remoteURL;
    download.sourceURL = request.sourceURL;
    download.sourceIsGitHub = request.sourceIsGitHub;
    download.sourceName = request.sourceName;
    download.sourceKey = LCUpdaterNormalizedSourceKey(request.sourceKey);
    download.identityURL = request.identityURL;
    download.canonicalSourceURL = identity.canonicalSourceURL;
    download.canonicalDownloadURL = identity.canonicalDownloadURL;
    download.downloadScheme = identity.downloadScheme;
    download.expectedSize = LCUpdaterNormalizedDeclaredSize(request.expectedSize);
    download.expectedSHA256 = LCUpdaterNormalizedDeclaredSHA256(request.expectedSHA256);
    download.state = LCUpdaterAppDownloadStateDownloading;
    download.expectedBytes = download.expectedSize.longLongValue;
    [_downloads insertObject:download atIndex:0];
    download.provenanceKey = key;
    _byURL[key] = download;
    if (completion) {
        NSMutableArray *waiters = [NSMutableArray arrayWithObject:[completion copy]];
        _waitersByURL[key] = waiters;
    }
    LCUpdaterLog(@"Download started: %@ %@", request.appName, request.version);
    [self startTaskForDownload:download resumeData:nil];
    [self postChangeNotification];
    return download;
}

/// Queue-only: bytes other in-flight downloads still have to
/// write. Free-space checks that ignore this let N concurrent
/// downloads each pass against the same free bytes and fill
/// the volume together; chunked/resume paths skipped the
/// check entirely (global review 2026-12-26). Paused
/// downloads reserve nothing: their partial bytes are already
/// on disk (counted in free space) and resume re-gates.
- (int64_t)reservedDownloadBytesExcluding:
    (LCUpdaterAppDownload *)excluded {
    int64_t reserved = 0;
    for (LCUpdaterAppDownload *other in _downloads) {
        if (other == excluded ||
            other.state != LCUpdaterAppDownloadStateDownloading) {
            continue;
        }
        int64_t total = other.multiTotalBytes > 0
            ? other.multiTotalBytes
            : (other.expectedBytes > 0
                   ? other.expectedBytes
                   : other.expectedSize.longLongValue);
        int64_t remaining = total - other.receivedBytes;
        if (remaining <= 0) {
            continue;
        }
        reserved = remaining > INT64_MAX / 2 - reserved
            ? INT64_MAX / 2 : reserved + remaining;
    }
    return reserved;
}

/// Queue-only free-space gate including other downloads'
/// reservations. Unknown free space allows (existing policy:
/// a volume that cannot report free bytes must not block
/// every download).
- (BOOL)freeSpaceAllowsDownload:(LCUpdaterAppDownload *)download
                         needed:(int64_t)needed
                         atPath:(NSString *)path {
    if (needed <= 0) {
        return YES;
    }
    int64_t freeBytes = LCUpdaterFreeDiskBytesAtPath(path);
    if (freeBytes < 0) {
        return YES;
    }
    int64_t reserved =
        [self reservedDownloadBytesExcluding:download];
    int64_t total = needed > INT64_MAX / 2 - reserved
        ? INT64_MAX / 2 : needed + reserved;
    return LCUpdaterFreeSpaceAllowsBytes(freeBytes, YES, total);
}

/// Start the URLSession task for a download. Must be called on _queue.
- (void)startTaskForDownload:(LCUpdaterAppDownload *)download resumeData:(nullable NSData *)resumeData {
    // DNS-rebinding SSRF on the FIRST hop: the download URL
    // is source-controlled, so a public-named download host
    // that is not the configured source's own origin
    // (scheme+host+effective port) must resolve only to
    // public addresses. The source's own origin stays
    // exempt (a configured LAN source may serve its own
    // downloads), as do IP literals (judged by the
    // archive policy). Resume paths are NOT exempt: a name
    // that resolved public at first download can rebind
    // into the LAN by resume time, and the resume blob /
    // chunk requests fetch it again. A failed check parks
    // a resume as Paused (blob/partial kept) instead of
    // completing Failed, which would delete both.
    {
        NSURL *effective = download.multiResolvedURL ?:
            [self effectiveDownloadURLForDownload:download];
        // The exemption is same ORIGIN, not same host: a
        // split-DNS source name naming another scheme/port
        // on itself is naming another (possibly LAN)
        // service, and must pass the public-resolution
        // check like any other public name.
        if (effective.host.length &&
            !LCUpdaterURLsShareOrigin(effective,
                                      download.sourceURL) &&
            !LCUpdaterURLHostResolvesOnlyPublic(effective)) {
            if (resumeData.length ||
                download.multiTotalBytes > 0) {
                download.state = LCUpdaterAppDownloadStatePaused;
                download.speedBytesPerSecond = 0;
                NSString *messageKey = @"Download unavailable";
                download.error = LCUpdaterDownloadErrorWithKey(
                    messageKey, nil);
                download.errorMessageKey = messageKey;
                download.errorMessageArguments = nil;
                download.errorMessage = LCLocalized(messageKey);
                LCUpdaterLog(@"Download resume DNS check failed, parked paused: %@ %@",
                             download.appName, download.version);
                [self postChangeNotification];
            } else {
                [self completeDownload:download
                       archivedFileURL:nil
                                 error:LCUpdaterDownloadErrorWithKey(
                                     @"Download unavailable", nil)];
            }
            return;
        }
    }
    LCUpdaterArchiveIdentity *identity = [self identityForDownload:download];
    NSString *provenanceKey = [self provenanceKeyForIdentity:identity];
    if (!identity.isValid || provenanceKey.length == 0) {
        [self completeDownload:download archivedFileURL:nil
                         error:LCUpdaterDownloadErrorWithKey(@"Download unavailable", nil)];
        return;
    }
    BOOL redactedURL = [download.remoteURL.absoluteString containsString:@"__lc_query_sha256="] ||
        [download.remoteURL.absoluteString containsString:@"__lc_userinfo_sha256="] ||
        [download.remoteURL.absoluteString containsString:@"__lc_path_sha256="];
    if (!resumeData.length && redactedURL) {
        // Restored paused downloads carry only the credential-free
        // canonical URL. Resume data can still resume the original
        // request; a fresh fetch of the redacted URL cannot, so say so
        // instead of downloading from a bogus address.
        if (download.multiTotalBytes > 0 &&
            download.multiPartialPath.length) {
            // Multi partial: completing as Failed would delete
            // the partial + resume record (completeDownload:
            // clears both), trapping the download — every
            // retry lost gigabytes and re-hit this guard.
            // Stay Paused with the partial and journal intact;
            // re-requesting from the source adopts the fresh
            // credential URL on attach and resumes the chunks.
            download.state = LCUpdaterAppDownloadStatePaused;
            download.speedBytesPerSecond = 0;
            NSString *messageKey =
                @"The download link is no longer usable. Start the download again from its source.";
            download.error = LCUpdaterDownloadErrorWithKey(
                messageKey, nil);
            download.errorMessageKey = messageKey;
            download.errorMessageArguments = nil;
            download.errorMessage = LCLocalized(messageKey);
            LCUpdaterLog(@"Download range resume needs a fresh "
                         @"link, partial kept: %@ %@",
                         download.appName, download.version);
            [self postChangeNotification];
            return;
        }
        [self clearResumeDataForDownload:download];
        download.resumeFileName = nil;
        [self completeDownload:download archivedFileURL:nil
                         error:LCUpdaterDownloadErrorWithKey(@"The download link is no longer usable. Start the download again from its source.", nil)];
        return;
    }
    if (!resumeData.length && download.multiTotalBytes > 0 &&
        download.multiPartialPath.length) {
        if (!LCUpdaterRangeUsableETag(download.multiETag).length) {
            // Partial assembled without a usable validator
            // (pre-fix record, weak-ETag-only, or a probe that
            // captured none): its chunks
            // cannot be proven to be one resource version, and
            // resuming would splice in more. Discard it and let
            // the fresh path below re-probe (which now requires
            // a validator) or download single-connection.
            LCUpdaterLog(@"Download range partial discarded (no validator): %@ %@",
                         download.appName, download.version);
            [self discardMultiDownload:download];
            download.receivedBytes = 0;
            download.expectedBytes = download.expectedSize.longLongValue;
        } else {
            // Paused multi-thread download: resume the missing
            // chunks. The partial is preallocated at full size
            // but sparse: the missing chunks still need real
            // blocks, so gate the remaining bytes (plus other
            // downloads' reservations) like a fresh download.
            int64_t remaining = download.multiTotalBytes -
                download.receivedBytes;
            if (![self freeSpaceAllowsDownload:download
                                        needed:remaining
                                        atPath:[self resumeDataDirectory]]) {
                LCUpdaterLog(@"Download range resume disk precheck failed: %@ need %lld",
                             download.appName, remaining);
                [self failMultiDownload:download
                                  error:LCUpdaterDownloadErrorWithKey(
                                      @"Not enough free space to download this app.", nil)];
                return;
            }
            [self startChunkWorkersForDownload:download];
            return;
        }
    }
    if (download.expectedSize.longLongValue > 0) {
        // A05: fresh download (single or range probe) needs the
        // declared size on the archive volume; a resume-data
        // download needs the declared remainder. Both count
        // other in-flight downloads' reservations, so
        // concurrent downloads cannot each pass against the
        // same free bytes. Unknown-size downloads gate in
        // didWriteData once the server reveals the total.
        int64_t needed = resumeData.length
            ? download.expectedSize.longLongValue -
                  download.receivedBytes
            : download.expectedSize.longLongValue;
        if (![self freeSpaceAllowsDownload:download
                                    needed:needed
                                    atPath:[self archiveDirectory]]) {
            LCUpdaterLog(@"Download disk precheck failed: %@ need %lld",
                         download.appName, needed);
            if (resumeData.length) {
                [self clearResumeDataForDownload:download];
                download.resumeFileName = nil;
            }
            [self completeDownload:download archivedFileURL:nil
                             error:LCUpdaterDownloadErrorWithKey(
                                 @"Not enough free space to download this app.", nil)];
            return;
        }
    }
    if (!resumeData.length &&
        LCUpdaterRangeDownloadShouldProbe(
            LCUpdaterMultiThreadDownloadEnabled(),
            download.expectedSize.longLongValue)) {
        [self startRangeProbeForDownload:download];
        return;
    }
    [self startSingleTaskForDownload:download
                          resumeData:resumeData
                       provenanceKey:provenanceKey
                         redactedURL:redactedURL];
}

/// Single-connection path (the original download task). Must be
/// called on _queue.
- (void)startSingleTaskForDownload:(LCUpdaterAppDownload *)download
                        resumeData:(nullable NSData *)resumeData
                     provenanceKey:(NSString *)provenanceKey
                       redactedURL:(BOOL)redactedURL {
    NSURLSessionDownloadTask *task = nil;
    BOOL taskFromResumeBlob = NO;
    if (resumeData.length) {
        @try {
            task = [_session downloadTaskWithResumeData:resumeData];
            taskFromResumeBlob = task != nil;
        } @catch (NSException *exception) {
            // Corrupt resume data throws NSInvalidArgumentException and
            // would kill the whole LiveContainer process on this serial
            // queue — drop it and start fresh instead (B2).
            LCUpdaterLog(@"Download resume data corrupt, starting fresh: %@ %@ (%@)", download.appName, download.version, exception.reason ?: @"");
            [self clearResumeDataForDownload:download];
            download.resumeFileName = nil;
            if (redactedURL) {
                [self completeDownload:download archivedFileURL:nil
                                 error:LCUpdaterDownloadErrorWithKey(@"The download link is no longer usable. Start the download again from its source.", nil)];
                return;
            }
            task = [_session downloadTaskWithRequest:
                        [self requestForURL:
                                  [self effectiveDownloadURLForDownload:
                                            download]]];
        }
    } else {
        task = [_session downloadTaskWithRequest:
                    [self requestForURL:
                              [self effectiveDownloadURLForDownload:
                                        download]]];
    }
    if (taskFromResumeBlob && !task.currentRequest.URL) {
        // A blob whose task carries no request can never
        // resume; parking Paused with the blob kept retries
        // the same failure forever. Treat it as corrupt:
        // drop the blob and start fresh (or fail honestly
        // when only the redacted URL remains).
        [task cancel];
        task = nil;
        taskFromResumeBlob = NO;
        [self clearResumeDataForDownload:download];
        download.resumeFileName = nil;
        if (redactedURL) {
            [self completeDownload:download archivedFileURL:nil
                             error:LCUpdaterDownloadErrorWithKey(@"The download link is no longer usable. Start the download again from its source.", nil)];
            return;
        }
        task = [_session downloadTaskWithRequest:
                    [self requestForURL:
                              [self effectiveDownloadURLForDownload:
                                        download]]];
    }
    if (taskFromResumeBlob && task) {
        // The resume blob archives the REDIRECTED request:
        // its host is not the effective URL startTask
        // DNS-checked (route-A part2 m1). Judge the actual
        // request the blob will fetch by the same rule —
        // source-origin exempt, otherwise public-only —
        // before resuming. Failure parks Paused with the
        // blob kept, like the startTask resume gate. A
        // non-http(s) scheme in a crafted blob never
        // resumes at all. (A fresh task after a corrupt
        // blob skips this: its URL is the effective URL
        // startTask already judged, and the blob is gone.)
        NSURL *resumeURL = task.currentRequest.URL;
        NSString *resumeScheme =
            resumeURL.scheme.lowercaseString;
        if (!resumeURL.host.length ||
            (![resumeScheme isEqualToString:@"http"] &&
             ![resumeScheme isEqualToString:@"https"]) ||
            (!LCUpdaterURLsShareOrigin(resumeURL,
                                       download.sourceURL) &&
             !LCUpdaterURLHostResolvesOnlyPublic(resumeURL))) {
            [task cancel];
            download.state = LCUpdaterAppDownloadStatePaused;
            download.speedBytesPerSecond = 0;
            NSString *messageKey = @"Download unavailable";
            download.error = LCUpdaterDownloadErrorWithKey(
                messageKey, nil);
            download.errorMessageKey = messageKey;
            download.errorMessageArguments = nil;
            download.errorMessage = LCLocalized(messageKey);
            LCUpdaterLog(@"Download resume blob host DNS check "
                         @"failed, parked paused: %@ %@",
                         download.appName, download.version);
            [self postChangeNotification];
            return;
        }
    }
    if (!task) {
        [self completeDownload:download archivedFileURL:nil
                         error:LCUpdaterDownloadErrorWithKey(
                             @"Download unavailable", nil)];
        return;
    }
    task.taskDescription = provenanceKey;
    download.task = task;
    _byTask[task] = download;
    [self noteSingleTask:task
           declaredBytes:download.expectedSize.longLongValue];
    [task resume];
}

#pragma mark - Multi-thread range download

/// 1-byte Range probe. Any outcome other than a proven 206 falls
/// back to the single-connection task, which surfaces real HTTP
/// errors itself. Must be called on _queue.
- (void)startRangeProbeForDownload:(LCUpdaterAppDownload *)download {
    LCUpdaterRangeTaskContext *context = [[LCUpdaterRangeTaskContext alloc] init];
    context.download = download;
    context.isProbe = YES;
    context.generation = ++download.multiGeneration;
    context.probeDecision = LCUpdaterRangeProbeUseSingle;
    NSMutableURLRequest *request =
        [self rangeRequestForDownload:download rangeHeader:@"bytes=0-0"];
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request];
    download.probeTask = task;
    _byDataTask[task] = context;
    LCUpdaterLog(@"Download range probe: %@ %@", download.appName, download.version);
    [task resume];
}

/// Set up the partial file + chunk plan after a successful probe,
/// then launch workers. Must be called on _queue.
- (void)beginMultiDownload:(LCUpdaterAppDownload *)download
                totalBytes:(int64_t)totalBytes
                      eTag:(nullable NSString *)eTag
              lastModified:(nullable NSString *)lastModified
               resolvedURL:(nullable NSURL *)resolvedURL {
    // Hostile/corrupt probed total: reject before allocating a
    // chunk plan or preallocating the partial file. A total far
    // above the declared size is not the file we asked for.
    if (totalBytes > LCUpdaterRangeDownloadMaxBytes ||
        (download.expectedBytes > 0 &&
         download.expectedBytes <= LCUpdaterRangeDownloadMaxBytes / 2 &&
         totalBytes > download.expectedBytes * 2 + 64LL * 1024 * 1024)) {
        LCUpdaterLog(@"Download range total rejected: %@ probed %lld expected %lld",
                     download.appName, totalBytes, download.expectedBytes);
        [self completeDownload:download archivedFileURL:nil
                         error:LCUpdaterDownloadErrorWithKey(
                             @"The download size does not match the source metadata.", nil)];
        return;
    }
    // A weak ETag is no validator (semantic equivalence only,
    // not byte identity): normalize it away so the gate, the
    // stored state and If-Range all see only a strong ETag or
    // Last-Modified. Weak-only therefore goes single-connection.
    eTag = LCUpdaterRangeUsableETag(eTag);
    if (!eTag.length) {
        // No validator: chunks could splice two versions of a
        // same-size resource replaced mid-download. Ranges are
        // only a speed-up; without proof of one version the
        // single-connection path is the correct download.
        LCUpdaterLog(@"Download range probe has no validator, single connection: %@ %@",
                     download.appName, download.version);
        [self startSingleTaskForDownload:download resumeData:nil
                           provenanceKey:[self provenanceKeyForIdentity:
                                              [self identityForDownload:download]]
                             redactedURL:NO];
        return;
    }
    NSArray<LCUpdaterRangeChunk *> *chunks = LCUpdaterRangeDownloadPlan(totalBytes);
    NSString *dir = [self ensureResumeDataDirectory];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (!dir) {
        [self startSingleTaskForDownload:download resumeData:nil
                           provenanceKey:[self provenanceKeyForIdentity:
                                              [self identityForDownload:download]]
                             redactedURL:NO];
        return;
    }
    NSString *fileName = [[NSUUID UUID].UUIDString
        stringByAppendingString:@".multipart"];
    NSString *path = [dir stringByAppendingPathComponent:fileName];
    if (!chunks.count || ![fm createFileAtPath:path contents:nil
        attributes:@{NSFilePosixPermissions: @(0600),
                     NSFileProtectionKey:
                         NSFileProtectionCompleteUntilFirstUserAuthentication}]) {
        [self startSingleTaskForDownload:download resumeData:nil
                           provenanceKey:[self provenanceKeyForIdentity:
                                              [self identityForDownload:download]]
                             redactedURL:NO];
        return;
    }
    // A05: free-disk precheck before preallocating the partial
    // file. The probed total can exceed the declared size the
    // startTask precheck used. Known-insufficient space fails
    // the download: falling back to single-connection would
    // need the same bytes and fail later, less clearly.
    if (![self freeSpaceAllowsDownload:download
                                needed:totalBytes
                                atPath:dir]) {
        LCUpdaterLog(@"Download range disk precheck failed: %@ need %lld", download.appName, totalBytes);
        [fm removeItemAtPath:path error:nil];
        [self completeDownload:download archivedFileURL:nil
                         error:LCUpdaterDownloadErrorWithKey(
                             @"Not enough free space to download this app.", nil)];
        return;
    }
    // Open by fd without following symlinks: a path swap
    // between create and open must not redirect chunk writes.
    int partialFd = open(path.fileSystemRepresentation,
                         O_WRONLY | O_NOFOLLOW | O_CLOEXEC);
    NSFileHandle *handle = partialFd >= 0
        ? [[NSFileHandle alloc]
              initWithFileDescriptor:partialFd
                     closeOnDealloc:YES]
        : nil;
    if (!handle) {
        [fm removeItemAtPath:path error:nil];
        [self startSingleTaskForDownload:download resumeData:nil
                           provenanceKey:[self provenanceKeyForIdentity:
                                              [self identityForDownload:download]]
                             redactedURL:NO];
        return;
    }
    @try {
        [handle truncateFileAtOffset:(unsigned long long)totalBytes];
    } @catch (NSException *exception) {
        LCUpdaterLog(@"Download range preallocate failed: %@ (%@)",
                     download.appName, exception.reason ?: @"");
        [handle closeFile];
        [fm removeItemAtPath:path error:nil];
        [self startSingleTaskForDownload:download resumeData:nil
                           provenanceKey:[self provenanceKeyForIdentity:
                                              [self identityForDownload:download]]
                             redactedURL:NO];
        return;
    }
    download.multiTotalBytes = totalBytes;
    download.multiPartialPath = path;
    download.resumeFileName = fileName;
    download.multiETag = eTag;
    download.multiLastModified = lastModified;
    download.multiResolvedURL = resolvedURL;
    download.multiRetryPendingChunks = [NSMutableSet set];
    download.multiChunkAttempts = [NSMutableDictionary dictionary];
    download.multiChunks = chunks;
    download.multiCompletedChunks = [NSMutableSet set];
    download.multiActiveChunks = [NSMutableDictionary dictionary];
    download.multiHandle = handle;
    download.receivedBytes = 0;
    download.expectedBytes = totalBytes;
    download.lastSpeedSampleTime = 0;
    download.lastSpeedSampleBytes = 0;
    LCUpdaterLog(@"Download multi-thread: %@ %@ (%lld bytes, %lu chunks)",
                 download.appName, download.version, totalBytes,
                 (unsigned long)chunks.count);
    // Persist immediately + per completed chunk: process death
    // mid-download must restore as paused with progress, not lose it.
    [self storeMultiResumeStateForDownload:download];
    [self startChunkWorkersForDownload:download];
}

/// Launch chunk workers up to the connection cap. Also the resume
/// entry: completed chunks are skipped, in-flight state rebuilt.
/// Must be called on _queue.
- (void)startChunkWorkersForDownload:(LCUpdaterAppDownload *)download {
    if (!download.multiChunks.count) {
        download.multiChunks =
            LCUpdaterRangeDownloadPlan(download.multiTotalBytes);
    }
    if (!download.multiCompletedChunks) {
        download.multiCompletedChunks = [NSMutableSet set];
    }
    if (!download.multiActiveChunks) {
        download.multiActiveChunks = [NSMutableDictionary dictionary];
    }
    if (!download.multiRetryPendingChunks) {
        download.multiRetryPendingChunks = [NSMutableSet set];
    }
    if (!download.multiChunkAttempts) {
        download.multiChunkAttempts = [NSMutableDictionary dictionary];
    }
    if (!download.multiHandle && download.multiPartialPath.length) {
        // Resume reopens the partial by path: validate it is
        // still the preallocated regular file and open the fd
        // without following symlinks, so a partial swapped
        // for a symlink (restore/pause window) cannot redirect
        // chunk writes onto the link target. The fd pins the
        // inode for every later chunk write.
        struct stat partialStat;
        const char *partialPath =
            download.multiPartialPath.fileSystemRepresentation;
        int partialFd = -1;
        if (lstat(partialPath, &partialStat) == 0 &&
            S_ISREG(partialStat.st_mode) &&
            partialStat.st_size == download.multiTotalBytes) {
            partialFd = open(partialPath,
                             O_WRONLY | O_NOFOLLOW | O_CLOEXEC);
        }
        if (partialFd >= 0) {
            download.multiHandle = [[NSFileHandle alloc]
                initWithFileDescriptor:partialFd
                       closeOnDealloc:YES];
        }
    }
    if (!download.multiChunks.count || !download.multiHandle) {
        [self failMultiDownload:download
                          error:LCUpdaterDownloadErrorWithKey(
                              @"Could not save the downloaded IPA file.", nil)];
        return;
    }
    download.expectedBytes = download.multiTotalBytes;
    [self updateMultiReceivedBytes:download];
    if (download.multiCompletedChunks.count >= download.multiChunks.count) {
        [self finishMultiDownload:download];
        return;
    }
    NSUInteger generation = download.multiGeneration;
    for (NSUInteger i = 0; i < download.multiChunks.count &&
         download.multiActiveChunks.count <
             LCUpdaterRangeDownloadMaxConnections; i++) {
        if ([download.multiCompletedChunks containsObject:@(i)] ||
            download.multiActiveChunks[@(i)] ||
            [download.multiRetryPendingChunks containsObject:@(i)]) {
            continue;
        }
        [self launchChunk:i forDownload:download
               generation:generation
                 attempts:download.multiChunkAttempts[@(i)]
                              .unsignedIntegerValue];
    }
    [self postChangeNotification];
}

- (void)launchChunk:(NSUInteger)index
        forDownload:(LCUpdaterAppDownload *)download
         generation:(NSUInteger)generation
           attempts:(NSUInteger)attempts {
    LCUpdaterRangeChunk *chunk = download.multiChunks[index];
    LCUpdaterRangeTaskContext *context = [[LCUpdaterRangeTaskContext alloc] init];
    context.download = download;
    context.generation = generation;
    context.chunk = chunk;
    context.chunkIndex = index;
    context.attempts = attempts;
    NSMutableURLRequest *request =
        [self rangeRequestForDownload:download
                          rangeHeader:chunk.rangeHeaderValue];
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:request];
    download.multiActiveChunks[@(index)] = context;
    _byDataTask[task] = context;
    [task resume];
}

/// receivedBytes = completed chunks + in-flight attempt bytes.
- (void)updateMultiReceivedBytes:(LCUpdaterAppDownload *)download {
    int64_t received = 0;
    for (NSNumber *index in download.multiCompletedChunks) {
        if (index.unsignedIntegerValue < download.multiChunks.count) {
            received += download.multiChunks[index.unsignedIntegerValue].length;
        }
    }
    for (LCUpdaterRangeTaskContext *context in
         download.multiActiveChunks.allValues) {
        received += MIN(context.receivedInAttempt, context.chunk.length);
    }
    download.receivedBytes = received;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (download.lastSpeedSampleTime > 0 &&
        now > download.lastSpeedSampleTime &&
        received >= download.lastSpeedSampleBytes) {
        double dt = now - download.lastSpeedSampleTime;
        if (dt >= 0.25) {
            double sample = (double)(received - download.lastSpeedSampleBytes) / dt;
            download.speedBytesPerSecond =
                LCUpdaterSmoothedSpeed(download.speedBytesPerSecond, sample);
            download.lastSpeedSampleTime = now;
            download.lastSpeedSampleBytes = received;
        }
    } else if (download.lastSpeedSampleTime == 0) {
        download.lastSpeedSampleTime = now;
        download.lastSpeedSampleBytes = received;
    }
}

/// Cancel probe/chunk tasks and close the partial handle without
/// touching the partial file or resume record. Must be on _queue.
- (void)stopMultiTasksForDownload:(LCUpdaterAppDownload *)download {
    download.multiGeneration++;
    [self drainMultiWritesOnQueue];
    if (download.probeTask) {
        [_byDataTask removeObjectForKey:download.probeTask];
        [download.probeTask cancel];
        download.probeTask = nil;
    }
    for (LCUpdaterRangeTaskContext *context in
         download.multiActiveChunks.allValues) {
        // The task itself is the _byDataTask key; find and cancel.
        for (NSURLSessionDataTask *task in _byDataTask.allKeys) {
            if (_byDataTask[task] == context) {
                [_byDataTask removeObjectForKey:task];
                [task cancel];
            }
        }
    }
    [download.multiActiveChunks removeAllObjects];
    // A retry-delayed chunk must be launchable again on resume;
    // its scheduled block only removes the marker and checks the
    // (now stale) generation.
    [download.multiRetryPendingChunks removeAllObjects];
    [download.multiHandle closeFile];
    download.multiHandle = nil;
}

/// Drop all multi state and the partial file + resume record.
/// Must be called on _queue.
- (void)discardMultiDownload:(LCUpdaterAppDownload *)download {
    [self stopMultiTasksForDownload:download];
    if (download.multiPartialPath.length) {
        [[NSFileManager defaultManager]
            removeItemAtPath:download.multiPartialPath error:nil];
    }
    download.multiPartialPath = nil;
    download.multiTotalBytes = 0;
    download.multiChunks = nil;
    download.multiCompletedChunks = nil;
    download.multiActiveChunks = nil;
    download.multiETag = nil;
    download.multiLastModified = nil;
    download.multiResolvedURL = nil;
    download.multiRetryPendingChunks = nil;
    download.multiChunkAttempts = nil;
    [self clearResumeDataForDownload:download];
    download.resumeFileName = nil;
}

/// Ranges stopped working mid-download: restart single-connection.
/// This is never a download failure by itself. On _queue.
- (void)fallBackToSingleForDownload:(LCUpdaterAppDownload *)download {
    LCUpdaterLog(@"Download ranges rejected, single connection: %@ %@",
                 download.appName, download.version);
    [self discardMultiDownload:download];
    download.receivedBytes = 0;
    download.expectedBytes = download.expectedSize.longLongValue;
    download.speedBytesPerSecond = 0;
    download.lastSpeedSampleTime = 0;
    download.lastSpeedSampleBytes = 0;
    [self startSingleTaskForDownload:download resumeData:nil
                       provenanceKey:[self provenanceKeyForIdentity:
                                          [self identityForDownload:download]]
                         redactedURL:NO];
    [self postChangeNotification];
}

- (void)failMultiDownload:(LCUpdaterAppDownload *)download
                    error:(NSError *)error {
    [self discardMultiDownload:download];
    [self completeDownload:download archivedFileURL:nil error:error];
}

/// All chunks in: stage the assembled file exactly like a finished
/// single download (ZIP magic, declared-size advisory, SHA-256 at
/// commit, archive handoff). Must be called on _queue.
- (void)finishMultiDownload:(LCUpdaterAppDownload *)download {
    [self drainMultiWritesOnQueue];
    [download.multiHandle closeFile];
    download.multiHandle = nil;
    NSString *partial = download.multiPartialPath;
    NSDictionary *attrs = [[NSFileManager defaultManager]
        attributesOfItemAtPath:partial error:nil];
    int64_t size = [(NSNumber *)attrs[NSFileSize] longLongValue];
    if (!partial.length || size != download.multiTotalBytes) {
        [self failMultiDownload:download
                          error:LCUpdaterDownloadErrorWithKey(
                              @"The download finished but no file was received.", nil)];
        return;
    }
    download.receivedBytes = size;
    download.expectedBytes = size;
    // The partial becomes the staging file; only the resume-map
    // entry goes away (clearResumeData would delete the file).
    download.multiPartialPath = nil;
    download.multiTotalBytes = 0;
    download.multiChunks = nil;
    download.multiCompletedChunks = nil;
    download.multiActiveChunks = nil;
    // Same validator/URL cleanup as discardMultiDownload: a
    // stage failure lands in Failed, and its retry must probe
    // fresh, not send If-Range / fetch the stale resolved URL
    // from the finished attempt. Staging needs none of these.
    download.multiETag = nil;
    download.multiLastModified = nil;
    download.multiResolvedURL = nil;
    download.multiRetryPendingChunks = nil;
    download.multiChunkAttempts = nil;
    [self clearResumeMapEntryForDownload:download];
    download.resumeFileName = nil;
    if (![self stageFinishedFileAtPath:partial download:download]) {
        [[NSFileManager defaultManager] removeItemAtPath:partial error:nil];
        [self completeDownload:download archivedFileURL:nil
                         error:download.finishError ?:
                             LCUpdaterDownloadErrorWithKey(
                                 @"The download finished but no file was received.", nil)];
    }
}

#pragma mark - Data-task delegate (probe + chunks)

- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    NSHTTPURLResponse *http =
        [response isKindOfClass:[NSHTTPURLResponse class]]
            ? (NSHTTPURLResponse *)response : nil;
    // Async hop: the session delegate queue must not wait
    // behind SHA/prune on the manager queue. Serial _queue
    // preserves response -> data -> complete ordering, and
    // the completion handler may be called from here.
    dispatch_async(_queue, ^{
        LCUpdaterRangeTaskContext *context = _byDataTask[dataTask];
        if (!context) {
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
        context.statusCode = http ? http.statusCode : 0;
        // Header casing in allHeaderFields is whatever the
        // server/CDN sent; look every Range header up
        // case-insensitively or a legal "Content-range" /
        // "ETAG" spelling silently disables ranges.
        NSString *contentRange = LCUpdaterRangeHeaderValue(
            http.allHeaderFields, @"Content-Range");
        NSString *contentEncoding = LCUpdaterRangeHeaderValue(
            http.allHeaderFields, @"Content-Encoding");
        if (context.isProbe) {
            int64_t total = 0;
            context.probeDecision =
                LCUpdaterRangeContentEncodingIsIdentity(
                    contentEncoding)
                ? LCUpdaterRangeProbeDecide(
                      context.statusCode, contentRange, &total)
                : LCUpdaterRangeProbeUseSingle;
            context.probeTotalBytes = total;
            context.probeETag = LCUpdaterRangeHeaderValue(
                http.allHeaderFields, @"ETag");
            context.probeLastModified =
                LCUpdaterRangeHeaderValue(
                    http.allHeaderFields, @"Last-Modified");
            context.probeFinalURL = response.URL;
            // The 1-byte body is never needed.
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
        context.responseValid = LCUpdaterRangeChunkResponseValid(
            context.statusCode, contentRange, context.chunk,
            context.download.multiTotalBytes) &&
            // Identity encoding was requested; a gzip body
            // written at chunk offsets splices compressed
            // bytes into the partial (route-A part2 m7).
            LCUpdaterRangeContentEncodingIsIdentity(
                contentEncoding) &&
            // If-Range only binds compliant servers; a CDN node
            // or origin that ignores it can serve a replaced
            // resource's chunk with a perfectly valid
            // Content-Range. The chunk must repeat the probe's
            // validator or the whole download falls back to
            // single-connection instead of splicing versions.
            LCUpdaterRangeValidatorsMatch(
                context.download.multiETag,
                context.download.multiLastModified,
                LCUpdaterRangeHeaderValue(
                    http.allHeaderFields, @"ETag"),
                LCUpdaterRangeHeaderValue(
                    http.allHeaderFields, @"Last-Modified"));
        completionHandler(context.responseValid
            ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
    });
}

- (void)URLSession:(__unused NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    // Synchronous accounting first: count these bytes as
    // queued BEFORE dispatching, so a manager queue blocked
    // behind SHA/prune cannot accumulate unbounded NSData
    // in dispatched blocks (the overshoot check inside the
    // block only runs when the queue drains). Past the
    // soft cap, wait here (session delegate queue, the
    // same sync hop the redirect delegate already makes)
    // for the queue to consume what is queued — TCP
    // backpressure instead of memory. A single delivery
    // past the hard cap is not a chunk body at all:
    // cancel synchronously and drop it.
    const int64_t queuedSoftCap = 32LL * 1024 * 1024;
    const int64_t queuedHardCap = 64LL * 1024 * 1024;
    [_cacheLock lock];
    _queuedMultiDataBytes += (int64_t)data.length;
    int64_t queuedBytes = _queuedMultiDataBytes;
    int64_t pendingWrites = _pendingMultiWriteBytes;
    [_cacheLock unlock];
    if ((int64_t)data.length > queuedHardCap) {
        [_cacheLock lock];
        _queuedMultiDataBytes -= (int64_t)data.length;
        [_cacheLock unlock];
        [dataTask cancel];
        return;
    }
    if (queuedBytes > queuedSoftCap) {
        dispatch_sync(_queue, ^{});
    }
    // Backpressure: if the write queue is >32MB behind, wait
    // for it here instead of buffering unbounded chunk data
    // in memory. The manager queue itself only validates +
    // reserves offsets.
    if (pendingWrites > 32LL * 1024 * 1024) {
        dispatch_sync(_writeQueue, ^{});
    }
    dispatch_async(_queue, ^{
        [_cacheLock lock];
        _queuedMultiDataBytes -= (int64_t)data.length;
        [_cacheLock unlock];
        LCUpdaterRangeTaskContext *context = _byDataTask[dataTask];
        LCUpdaterAppDownload *download = context.download;
        if (!context || context.isProbe || !context.responseValid ||
            context.generation != download.multiGeneration ||
            download.state != LCUpdaterAppDownloadStateDownloading) {
            return;
        }
        if (context.receivedInAttempt + (int64_t)data.length >
            context.chunk.length) {
            // More bytes than the range promised: never write past
            // the chunk boundary into the next chunk's territory.
            context.overflow = YES;
            context.responseValid = NO;
            [dataTask cancel];
            return;
        }
        NSFileHandle *handle = download.multiHandle;
        if (!handle) {
            download.finishError = LCUpdaterDownloadErrorWithKey(
                @"Could not save the downloaded IPA file.", nil);
            [dataTask cancel];
            return;
        }
        int64_t offset =
            context.chunk.offset + context.receivedInAttempt;
        NSUInteger generation = context.generation;
        context.receivedInAttempt += (int64_t)data.length;
        [_cacheLock lock];
        _pendingMultiWriteBytes += (int64_t)data.length;
        [_cacheLock unlock];
        __weak typeof(self) weakSelf = self;
        dispatch_async(_writeQueue, ^{
            LCUpdaterAppDownloadManager *strongSelf = weakSelf;
            NSException *failure = nil;
            @try {
                [handle seekToFileOffset:
                    (unsigned long long)offset];
                [handle writeData:data];
            } @catch (NSException *exception) {
                failure = exception;
            }
            if (strongSelf) {
                [strongSelf->_cacheLock lock];
                strongSelf->_pendingMultiWriteBytes -=
                    (int64_t)data.length;
                [strongSelf->_cacheLock unlock];
            }
            if (failure) {
                // Synchronous record first: completion drains
                // the write queue, so this flag is guaranteed
                // visible there even when the async hop below
                // lands after the completion block.
                context.writeFailed = YES;
            }
            if (failure && strongSelf) {
                LCUpdaterLog(
                    @"Download range write failed: %@ (%@)",
                    download.appName, failure.reason ?: @"");
                dispatch_async(strongSelf->_queue, ^{
                    if (generation == download.multiGeneration &&
                        download.state ==
                            LCUpdaterAppDownloadStateDownloading &&
                        !download.finishError) {
                        download.finishError =
                            LCUpdaterDownloadErrorWithKey(
                                @"Could not save the downloaded IPA file.",
                                nil);
                        [dataTask cancel];
                    }
                });
            }
        });
        [self updateMultiReceivedBytes:download];
        [self postProgressNotificationForDownload:download];
    });
}

/// Manager-queue only: wait for queued chunk writes before
/// closing the partial handle or judging a chunk complete
/// (receivedInAttempt counts reserved bytes, which may not
/// be on disk yet). Write errors land back on the manager
/// queue asynchronously, so draining cannot deadlock.
- (void)drainMultiWritesOnQueue {
    dispatch_sync(_writeQueue, ^{});
}

- (void)handleRangeTaskCompletion:(LCUpdaterRangeTaskContext *)context
                             task:(NSURLSessionDataTask *)task
                            error:(nullable NSError *)error {
    // Called on _queue from didCompleteWithError:.
    if (!context.isProbe) {
        [self drainMultiWritesOnQueue];
    }
    [_byDataTask removeObjectForKey:task];
    LCUpdaterAppDownload *download = context.download;
    if (context.isProbe) {
        if (download.probeTask == task) {
            download.probeTask = nil;
        }
        if (context.generation != download.multiGeneration ||
            download.state != LCUpdaterAppDownloadStateDownloading) {
            return; // paused/cancelled while probing
        }
        if (download.finishError) {
            // Redirect policy rejected the URL: a real failure,
            // not a range fallback.
            NSError *failure = download.finishError;
            download.finishError = nil;
            [self completeDownload:download archivedFileURL:nil error:failure];
            return;
        }
        if (context.probeDecision == LCUpdaterRangeProbeUseRanges) {
            [self beginMultiDownload:download
                          totalBytes:context.probeTotalBytes
                                eTag:context.probeETag
                        lastModified:context.probeLastModified
                         resolvedURL:context.probeFinalURL];
        } else {
            [self startSingleTaskForDownload:download resumeData:nil
                               provenanceKey:[self provenanceKeyForIdentity:
                                                  [self identityForDownload:download]]
                                 redactedURL:NO];
        }
        [self postChangeNotification];
        return;
    }
    [download.multiActiveChunks removeObjectForKey:@(context.chunkIndex)];
    if (context.generation != download.multiGeneration ||
        download.state != LCUpdaterAppDownloadStateDownloading) {
        return; // paused/cancelled/fell back meanwhile
    }
    if (context.writeFailed && !download.finishError) {
        // Drained above, so the write queue's synchronous
        // failure record is final here — never mark this
        // chunk complete on reserved-but-unwritten bytes.
        download.finishError = LCUpdaterDownloadErrorWithKey(
            @"Could not save the downloaded IPA file.", nil);
    }
    if (download.finishError) {
        NSError *failure = download.finishError;
        download.finishError = nil;
        [self failMultiDownload:download error:failure];
        return;
    }
    BOOL chunkComplete = !error && context.responseValid &&
        context.receivedInAttempt == context.chunk.length;
    if (chunkComplete) {
        [download.multiCompletedChunks addObject:@(context.chunkIndex)];
        [download.multiChunkAttempts
            removeObjectForKey:@(context.chunkIndex)];
        [self updateMultiReceivedBytes:download];
        // Journal every 4th chunk (storeMultiResumeState
        // fsyncs the partial + defaults): per-chunk fsync of
        // an 8 MB chunk stalled the manager queue, and a
        // crash losing <=3 journaled chunks only re-fetches
        // them (ETag still proves one resource version).
        // Pause and finish always journal.
        if (download.multiCompletedChunks.count % 4 == 0 ||
            download.multiCompletedChunks.count >=
                download.multiChunks.count) {
            [self storeMultiResumeStateForDownload:download];
        }
        if (download.multiCompletedChunks.count >=
            download.multiChunks.count) {
            [self finishMultiDownload:download];
        } else {
            [self startChunkWorkersForDownload:download];
        }
        [self postChangeNotification];
        return;
    }
    // Failure: classify. A response we cancelled for being invalid
    // arrives as NSURLErrorCancelled — the recorded status/validity
    // decides, not the cancellation.
    NSUInteger attempts = context.attempts + 1;
    LCUpdaterRangeChunkFailureAction action =
        LCUpdaterRangeChunkFailureDecide(context.statusCode,
                                         context.responseValid,
                                         attempts);
    if (context.overflow) {
        action = LCUpdaterRangeChunkFallBackToSingle;
    }
    switch (action) {
        case LCUpdaterRangeChunkFallBackToSingle:
            [self fallBackToSingleForDownload:download];
            return;
        case LCUpdaterRangeChunkRetry: {
            NSUInteger generation = download.multiGeneration;
            NSUInteger index = context.chunkIndex;
            [download.multiRetryPendingChunks addObject:@(index)];
            if (!download.multiChunkAttempts) {
                download.multiChunkAttempts =
                    [NSMutableDictionary dictionary];
            }
            download.multiChunkAttempts[@(index)] = @(attempts);
            [self updateMultiReceivedBytes:download];
            [self startChunkWorkersForDownload:download];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(1.0 * NSEC_PER_SEC)),
                           _queue, ^{
                // Generation check BEFORE removing the marker:
                // a stale timer (pause/discard/restart bumped
                // the generation) must not clear a marker the
                // new generation re-added for the same chunk,
                // or that chunk relaunches without its delay.
                if (generation != download.multiGeneration) {
                    return;
                }
                [download.multiRetryPendingChunks removeObject:@(index)];
                if (
                    download.state == LCUpdaterAppDownloadStateDownloading &&
                    ![download.multiCompletedChunks containsObject:@(index)] &&
                    !download.multiActiveChunks[@(index)]) {
                    // Relaunch through worker launch, never
                    // directly: the freed slot may already have
                    // been refilled, and a direct launch here
                    // pushed active chunks past the connection
                    // cap (up to 2x). Attempts ride in
                    // multiChunkAttempts.
                    [self startChunkWorkersForDownload:download];
                }
            });
            return;
        }
        case LCUpdaterRangeChunkFailDownload: {
            NSError *failure;
            if (context.statusCode >= 400) {
                failure = LCUpdaterDownloadErrorWithKey(
                    @"Download failed (HTTP %ld).", @[@(context.statusCode)]);
            } else if (error &&
                       !(error.code == NSURLErrorCancelled &&
                         [error.domain isEqualToString:NSURLErrorDomain])) {
                failure = error;
            } else {
                failure = LCUpdaterDownloadErrorWithKey(
                    @"The download finished but no file was received.", nil);
            }
            [self failMultiDownload:download error:failure];
            return;
        }
    }
}

- (void)pauseDownload:(LCUpdaterAppDownload *)download {
    [self pauseDownload:download completion:nil];
}
- (void)pauseDownload:(LCUpdaterAppDownload *)download
           completion:(nullable void (^)(LCUpdaterDownloadControlOutcome))completion {
    __block BOOL finished = NO;
    void (^finish)(LCUpdaterDownloadControlOutcome) =
        ^(LCUpdaterDownloadControlOutcome outcome) {
        if (finished) { return; }
        finished = YES;
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(outcome);
            });
        }
    };
    if (!download) {
        finish(LCUpdaterDownloadControlIgnoredState);
        return;
    }
    // Recorded synchronously, before the queue block: a
    // verification pass already queued ahead of this pause
    // must still see it and park the .part instead of
    // committing (or being deleted under a Paused state).
    if (download.state == LCUpdaterAppDownloadStateDownloading) {
        download.pauseRequested = YES;
    }
    dispatch_async(_queue, ^{
        if (download.verifying || download.stagedPath.length) {
            if (download.cancelRequested) {
                download.pauseRequested = NO;
                finish(LCUpdaterDownloadControlIgnoredState);
                return;
            }
            // Fully downloaded, verification pending/running:
            // verifyStagedDownload: parks the .part as Paused
            // (resume re-verifies it) instead of committing.
            download.pauseRequested = YES;
            LCUpdaterLog(@"Download pause parks staged file: %@ %@", download.appName, download.version);
            finish(LCUpdaterDownloadControlApplied);
            return;
        }
        if (download.state != LCUpdaterAppDownloadStateDownloading) {
            download.pauseRequested = NO;
            finish(LCUpdaterDownloadControlIgnoredState);
            return;
        }
        if (download.pausing) {
            // Double-tap: state stays Downloading until the
            // resume-data block lands, and a second
            // cancelByProducingResumeData: on the same task
            // delivers nil data that would clear the blob the
            // first pause just stored.
            finish(LCUpdaterDownloadControlIgnoredState);
            return;
        }
        if (download.cancelRequested) {
            // Cancel already owns this transition; pausing now
            // would resurrect it as Paused after the cancel
            // completion and strand its waiters.
            download.pauseRequested = NO;
            finish(LCUpdaterDownloadControlIgnoredState);
            return;
        }
        if (download.probeTask || download.multiTotalBytes > 0) {
            // Probe pause: nothing downloaded yet, resume re-probes.
            // Chunk pause: partial file + completed indices persist.
            BOOL hadChunks = download.multiTotalBytes > 0;
            BOOL chunkWriteFailed = NO;
            for (LCUpdaterRangeTaskContext *active in
                 download.multiActiveChunks.allValues) {
                chunkWriteFailed =
                    chunkWriteFailed || active.writeFailed;
            }
            [self stopMultiTasksForDownload:download];
            if (chunkWriteFailed) {
                // The failed chunk was never marked complete,
                // so resume re-fetches it; its finishError
                // must not fail the resumed download later.
                download.finishError = nil;
            }
            download.pauseRequested = NO;
            download.state = LCUpdaterAppDownloadStatePaused;
            download.speedBytesPerSecond = 0;
            download.lastSpeedSampleTime = 0;
            if (hadChunks) {
                [self updateMultiReceivedBytes:download];
                [self storeMultiResumeStateForDownload:download];
            }
            LCUpdaterLog(@"Download paused: %@ %@", download.appName, download.version);
            [self postChangeNotification];
            finish(LCUpdaterDownloadControlApplied);
            return;
        }
        if (!download.task) {
            download.pauseRequested = NO;
            finish(LCUpdaterDownloadControlIgnoredState);
            return;
        }
        NSURLSessionDownloadTask *task = download.task;
        download.pausing = YES;
        // Captured before the cancel: the resume blob archives
        // this request, so a credential-bearing one (GitHub
        // Bearer, signed redirect URL, …) must not be persisted.
        BOOL credentialBearing =
            [self taskRequestCarriesCredentials:task] ||
            LCUpdaterURLCarriesCredentials(download.remoteURL);
        LCUpdaterLog(@"Download paused: %@ %@", download.appName, download.version);
        [task cancelByProducingResumeData:^(NSData *resumeData) {
            dispatch_async(self->_queue, ^{
                [self->_byTask removeObjectForKey:task];
                [self forgetSingleTask:task];
                if (download.task != task) {
                    // Superseded (or already completed by the
                    // didComplete pausing branch): this block
                    // owns nothing; never nil a newer task or
                    // transition state under it.
                    if (!download.task) {
                        download.pausing = NO;
                    }
                    finish(LCUpdaterDownloadControlIgnoredState);
                    return;
                }
                download.task = nil;
                download.pausing = NO;
                if (download.state == LCUpdaterAppDownloadStateFinished) {
                    // Already completed (the finish window): nothing to pause.
                    [self postChangeNotification];
                    finish(LCUpdaterDownloadControlIgnoredState);
                    return;
                }
                if (download.verifiedArchivePath.length) {
                    // The download finished in the window between
                    // didFinishDownloadingToURL: and this callback —
                    // complete it as a success instead of leaving it
                    // Paused forever (S2).
                    [self clearResumeDataForDownload:download];
                    download.resumeFileName = nil;
                    [self completeDownload:download archivedFileURL:[NSURL fileURLWithPath:download.verifiedArchivePath] error:nil];
                    finish(LCUpdaterDownloadControlIgnoredState);
                    return;
                }
                if (download.cancelRequested &&
                    download.state !=
                        LCUpdaterAppDownloadStateFinished) {
                    // Cancel arrived while the pause was in
                    // flight: it was recorded, not acted on
                    // (the task was already cancelling), so
                    // complete as cancelled here instead of
                    // resurrecting Paused with waiters stranded.
                    [self clearResumeDataForDownload:download];
                    download.resumeFileName = nil;
                    [self completeDownload:download
                         archivedFileURL:nil
                                   error:LCUpdaterDownloadCancelledError()];
                    finish(LCUpdaterDownloadControlIgnoredState);
                    return;
                }
                if (download.stagedPath.length ||
                    download.verifying) {
                    // The file finished downloading while the
                    // pause was in flight: verification owns
                    // the .part and parks it as Paused. Setting
                    // Paused here first made verification delete
                    // the fully-downloaded staging file.
                    download.pauseRequested = YES;
                    finish(LCUpdaterDownloadControlApplied);
                    return;
                }
                if (download.state != LCUpdaterAppDownloadStateDownloading) {
                    // Already failed/cancelled by another path; do not overwrite.
                    download.pauseRequested = NO;
                    [self postChangeNotification];
                    finish(LCUpdaterDownloadControlIgnoredState);
                    return;
                }
                download.pauseRequested = NO;
                download.state = LCUpdaterAppDownloadStatePaused; download.speedBytesPerSecond = 0; download.lastSpeedSampleTime = 0;
                if (resumeData.length && credentialBearing) {
                    // Never persist a blob archiving a credential:
                    // pause keeps the entry, resume restarts from
                    // scratch (requestForURL: re-adds the token).
                    // Clear any older blob/map entry too, so no
                    // dangling resume record survives.
                    [self clearResumeDataForDownload:download];
                    download.resumeFileName = nil;
                    download.receivedBytes = 0;
                    LCUpdaterLog(@"Download pause kept no resume data (credential-bearing request): %@ %@", download.appName, download.version);
                } else if (resumeData.length) {
                    if (![self storeResumeData:resumeData
                                   forDownload:download]) {
                        download.receivedBytes = 0;
                    }
                } else {
                    // The server does not support resuming: pause keeps
                    // the entry, but resuming restarts from scratch.
                    [self clearResumeDataForDownload:download];
                    download.resumeFileName = nil;
                    LCUpdaterLog(@"Download pause has no resume data (server does not support ranges): %@ %@", download.appName, download.version);
                }
                [self postChangeNotification];
                finish(LCUpdaterDownloadControlApplied);
            });
        }];
    });
}

- (void)resumeDownload:(LCUpdaterAppDownload *)download {
    [self resumeDownload:download completion:nil];
}
- (void)resumeDownload:(LCUpdaterAppDownload *)download
            completion:(nullable void (^)(LCUpdaterDownloadControlOutcome))completion {
    __block BOOL finished = NO;
    void (^finish)(LCUpdaterDownloadControlOutcome) =
        ^(LCUpdaterDownloadControlOutcome outcome) {
        if (finished) { return; }
        finished = YES;
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(outcome);
            });
        }
    };
    if (!download) {
        finish(LCUpdaterDownloadControlIgnoredState);
        return;
    }
    dispatch_async(_queue, ^{
        if (download.state != LCUpdaterAppDownloadStatePaused && download.state != LCUpdaterAppDownloadStateFailed) {
            finish(LCUpdaterDownloadControlIgnoredState);
            return;
        }
        {
            // Stale row: a newer download owns this provenance
            // slot. Resuming the stale object would overwrite
            // _byURL and hijack the live download's waiters;
            // dismiss the stale row instead.
            NSString *slotKey = download.provenanceKey.length
                ? download.provenanceKey
                : [self provenanceKeyForIdentity:
                      [self identityForDownload:download]];
            LCUpdaterAppDownload *slotOwner =
                slotKey.length ? self->_byURL[slotKey] : nil;
            if (slotOwner && slotOwner != download) {
                [self->_downloads removeObject:download];
                [self clearResumeDataForDownload:download];
                download.resumeFileName = nil;
                [self postChangeNotification];
                finish(LCUpdaterDownloadControlIgnoredState);
                return;
            }
        }
        // Parked staged file (pause during verification):
        // resume re-verifies the .part, no network at all.
        if (download.state == LCUpdaterAppDownloadStatePaused &&
            download.stagedPath.length) {
            if (LCUpdaterPathIsContainedInDirectory(
                    download.stagedPath,
                    [self archiveDirectory], YES)) {
                download.state =
                    LCUpdaterAppDownloadStateDownloading;
                download.pauseRequested = NO;
                download.cancelRequested = NO;
                download.pausing = NO;
                download.error = nil;
                download.errorMessage = nil;
                download.finishError = nil;
                download.verifying = YES;
                __weak typeof(self) weakSelf = self;
                dispatch_async(self->_queue, ^{
                    LCUpdaterAppDownloadManager *strongSelf =
                        weakSelf;
                    if (strongSelf) {
                        [strongSelf verifyStagedDownload:download];
                    }
                });
                [self postChangeNotification];
                finish(LCUpdaterDownloadControlApplied);
                return;
            }
            download.stagedPath = nil; // gone: restart below
        }
        // A failed download restarts from scratch (retry); a paused one
        // resumes when resume data survived, else also restarts.
        BOOL restart = download.state == LCUpdaterAppDownloadStateFailed;
        NSData *resumeData = nil;
        if (!restart && download.multiTotalBytes == 0) {
            resumeData = [self resumeDataForDownload:download];
        }
        download.state = LCUpdaterAppDownloadStateDownloading;
        download.speedBytesPerSecond = 0; download.lastSpeedSampleTime = 0; download.lastSpeedSampleBytes = 0;
        download.errorMessage = nil;
        download.error = nil;
        download.errorMessageKey = nil;
        download.errorMessageArguments = nil;
        download.finishError = nil;
        download.cancelRequested = NO;
        download.pauseRequested = NO;
        download.pausing = NO;
        // Re-register: failed downloads left _byURL in completeDownload:,
        // and a resumed download must be findable again (a second
        // downloadApp: for the same URL attaches instead of duplicating).
        NSString *key = [self provenanceKeyForIdentity:[self identityForDownload:download]];
        if (key.length) {
            download.provenanceKey = key;
            self->_byURL[key] = download;
            if (!self->_waitersByURL[key]) {
                self->_waitersByURL[key] = [NSMutableArray array];
            }
        }
        if (restart) {
            download.receivedBytes = 0;
            download.expectedBytes = download.expectedSize.longLongValue;
            if (download.multiTotalBytes > 0 || download.probeTask) {
                [self discardMultiDownload:download];
            } else {
                [self clearResumeDataForDownload:download];
                download.resumeFileName = nil;
            }
        }
        if (!resumeData.length && download.multiTotalBytes == 0) {
            download.receivedBytes = 0;
        }
        LCUpdaterLog(@"Download %@ : %@ %@", restart ? @"restarted" : @"resumed", download.appName, download.version);
        [self startTaskForDownload:download resumeData:resumeData];
        [self postChangeNotification];
        finish(LCUpdaterDownloadControlApplied);
    });
}

- (void)cancelDownload:(LCUpdaterAppDownload *)download {
    [self cancelDownload:download completion:nil];
}
- (void)cancelDownload:(LCUpdaterAppDownload *)download
            completion:(nullable void (^)(LCUpdaterDownloadControlOutcome))completion {
    __block BOOL finished = NO;
    void (^finish)(LCUpdaterDownloadControlOutcome) =
        ^(LCUpdaterDownloadControlOutcome outcome) {
        if (finished) { return; }
        finished = YES;
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(outcome);
            });
        }
    };
    if (!download) {
        finish(LCUpdaterDownloadControlIgnoredState);
        return;
    }
    // Synchronous, like pause: a queued verification pass
    // must see the cancel and drop the .part instead of
    // archiving a download the user just cancelled.
    if (download.state != LCUpdaterAppDownloadStateFinished &&
        download.state != LCUpdaterAppDownloadStateCancelled) {
        download.cancelRequested = YES;
        download.pauseRequested = NO;
    }
    dispatch_async(_queue, ^{
        if (download.verifying || download.stagedPath.length) {
            if (download.state ==
                    LCUpdaterAppDownloadStatePaused &&
                !download.verifying) {
                // Parked staged file: fall through, the
                // no-task path completes as cancelled and
                // completeDownload: deletes the .part.
            } else {
                download.cancelRequested = YES;
                download.pauseRequested = NO;
                LCUpdaterLog(@"Download cancel intercepts verification: %@ %@", download.appName, download.version);
                finish(LCUpdaterDownloadControlApplied);
                return;
            }
        }
        if (download.state == LCUpdaterAppDownloadStateFinished || download.state == LCUpdaterAppDownloadStateCancelled) {
            finish(LCUpdaterDownloadControlIgnoredState);
            return;
        }
        if (download.state == LCUpdaterAppDownloadStatePaused ||
            download.state == LCUpdaterAppDownloadStateFailed) {
            // Stale row with a newer download in the same slot:
            // dismiss only this row. Completing it would steal
            // the live download's waiters/registration and
            // clearing by key would delete its resume record
            // (the map clear is file-matched as a second guard).
            NSString *slotKey = download.provenanceKey.length
                ? download.provenanceKey
                : [self provenanceKeyForIdentity:
                      [self identityForDownload:download]];
            LCUpdaterAppDownload *slotOwner =
                slotKey.length ? self->_byURL[slotKey] : nil;
            if (slotOwner && slotOwner != download) {
                [self->_downloads removeObject:download];
                download.state = LCUpdaterAppDownloadStateCancelled;
                [self clearResumeDataForDownload:download];
                download.resumeFileName = nil;
                [self postChangeNotification];
                finish(LCUpdaterDownloadControlApplied);
                return;
            }
        }
        LCUpdaterLog(@"Download cancelled: %@ %@", download.appName, download.version);
        // Recorded before cancelling: if a pause is in flight
        // the task is already cancelling and didComplete will
        // not finalize — the pause callback (or the pausing
        // branch of didComplete) completes as cancelled.
        download.cancelRequested = YES;
        if (download.probeTask || download.multiTotalBytes > 0) {
            [self discardMultiDownload:download];
            [self completeDownload:download archivedFileURL:nil
                             error:LCUpdaterDownloadCancelledError()];
            finish(LCUpdaterDownloadControlApplied);
            return;
        }
        [self clearResumeDataForDownload:download];
        download.resumeFileName = nil;
        NSURLSessionDownloadTask *task = download.task;
        if (task) {
            [task cancel];
            // didCompleteWithError: will fire with a cancellation error
            // and complete the download as cancelled.
        } else {
            // Paused download with no live task: complete it directly.
            [self completeDownload:download archivedFileURL:nil error:LCUpdaterDownloadCancelledError()];
        }
        // Accepted: cancelRequested is recorded and the task
        // (if any) is cancelling; didComplete / the pause
        // callback completes it as cancelled.
        finish(LCUpdaterDownloadControlApplied);
    });
}

#pragma mark - Resume data (Caches, UUID files)

/// Resume file names are UUID basenames we minted. Anything
/// else — a path, "..", a separator — is refused here, at
/// the one place names become paths, so a crafted journal
/// record can never read/write/delete outside the resume
/// directory through any caller.
- (NSString *)resumeFilePathForFileName:(NSString *)fileName {
    if (!fileName.length ||
        ![fileName isEqualToString:fileName.lastPathComponent] ||
        [fileName isEqualToString:@"."] ||
        [fileName isEqualToString:@".."] ||
        [fileName containsString:@"/"] ||
        [fileName containsString:@"\\"]) {
        return nil;
    }
    return [[self resumeDataDirectory]
        stringByAppendingPathComponent:fileName];
}

/// Persist one resume blob + its redacted map entry. Returns NO
/// (persisting nothing, and clearing any older blob/entry so the
/// map never dangles) when the download URL itself carries a
/// credential — defense in depth behind the pause-time request
/// check — or when the write or identity fails.
- (BOOL)storeResumeData:(NSData *)data forDownload:(LCUpdaterAppDownload *)download {
    if (LCUpdaterURLCarriesCredentials(download.remoteURL)) {
        [self clearResumeDataForDownload:download];
        download.resumeFileName = nil;
        LCUpdaterLog(@"Download pause kept no resume data (credential-bearing URL): %@ %@", download.appName, download.version);
        return NO;
    }
    if (![self ensureResumeDataDirectory]) {
        [self clearResumeDataForDownload:download];
        download.resumeFileName = nil;
        return NO;
    }
    NSString *fileName = download.resumeFileName;
    if (!fileName.length) {
        fileName = [[NSUUID UUID].UUIDString stringByAppendingString:@".resume"];
        download.resumeFileName = fileName;
    }
    NSString *path = [self resumeFilePathForFileName:fileName];
    if (!path) {
        [self clearResumeDataForDownload:download];
        download.resumeFileName = nil;
        return NO;
    }
    NSError *writeError = nil;
    if (![data writeToFile:path
                   options:NSDataWritingAtomic |
                       NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication
                     error:&writeError]) {
        LCUpdaterLog(@"Download pause failed to save resume data: %@ %@", download.appName, download.version);
        [self clearResumeDataForDownload:download];
        download.resumeFileName = nil;
        return NO;
    }
    [self hardenResumeFileAtPath:path];
    NSMutableDictionary *map = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey] ?: @{} mutableCopy];
    LCUpdaterArchiveIdentity *identity = [self identityForDownload:download];
    NSString *key = [self provenanceKeyForIdentity:identity];
    if (key.length == 0) {
        [self clearResumeDataForDownload:download];
        download.resumeFileName = nil;
        return NO;
    }
    map[key] = @{
        @"file": fileName,
        @"appName": download.appName ?: @"",
        @"version": download.version ?: @"",
        @"bundleIdentifier": download.bundleIdentifier ?: @"",
        @"declaredBundleIdentifier":
            download.declaredBundleIdentifier ?: [NSNull null],
        @"sourceURL": identity.canonicalSourceURL,
        @"canonicalSourceURL": identity.canonicalSourceURL,
        @"canonicalDownloadURL": identity.canonicalDownloadURL,
        @"downloadScheme": identity.downloadScheme,
        @"sourceIsGitHub": @(download.sourceIsGitHub),
        @"sourceName": download.sourceName ?: @"",
        @"sourceKey": LCUpdaterNormalizedSourceKey(download.sourceKey) ?: @"",
        @"provenanceVersion": @(LCUpdaterArchiveProvenanceSchemaVersion),
        @"size": LCUpdaterNormalizedDeclaredSize(download.expectedSize) ?: [NSNull null],
        @"sha256": LCUpdaterNormalizedDeclaredSHA256(download.expectedSHA256) ?: @"",
        @"received": @(download.receivedBytes)
    };
    [[NSUserDefaults standardUserDefaults] setObject:map forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
    // Kill-process durability, same as the multi journal: a
    // blob on disk whose map entry never reached defaults
    // restores as nothing.
    [[NSUserDefaults standardUserDefaults] synchronize];
    return YES;
}

- (nullable NSData *)resumeDataForDownload:(LCUpdaterAppDownload *)download {
    if (!download.resumeFileName.length) {
        return nil;
    }
    NSString *path =
        [self resumeFilePathForFileName:download.resumeFileName];
    if (!path) {
        return nil;
    }
    // Resume blobs are small plists we wrote ourselves. A
    // symlinked or oversized leaf is not ours: open the
    // exact inode no-follow and read from the fd, so a
    // swap between check and read cannot substitute the
    // blob handed to the session.
    int fd = open(path.fileSystemRepresentation,
                  O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        return nil;
    }
    struct stat resumeStat;
    NSData *data = nil;
    if (fstat(fd, &resumeStat) == 0 &&
        S_ISREG(resumeStat.st_mode) &&
        resumeStat.st_size > 0 &&
        resumeStat.st_size <= 16 * 1024 * 1024) {
        NSMutableData *buffer = [NSMutableData
            dataWithLength:(NSUInteger)resumeStat.st_size];
        NSUInteger readTotal = 0;
        while (readTotal < buffer.length) {
            ssize_t count = read(
                fd,
                (uint8_t *)buffer.mutableBytes + readTotal,
                buffer.length - readTotal);
            if (count <= 0) {
                break;
            }
            readTotal += (NSUInteger)count;
        }
        if (readTotal == buffer.length) {
            data = buffer;
        }
    }
    close(fd);
    return data;
}

- (void)clearResumeMapEntryForDownload:(LCUpdaterAppDownload *)download {
    // Stored registration key first (completeDownload:'s rule:
    // never recompute from mutable fields alone), recomputed
    // key as well so an entry journaled under either is found.
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    if (download.provenanceKey.length) {
        [keys addObject:download.provenanceKey];
    }
    NSString *computedKey = [self provenanceKeyForIdentity:
        [self identityForDownload:download]];
    if (computedKey.length &&
        ![keys containsObject:computedKey]) {
        [keys addObject:computedKey];
    }
    if (!keys.count) {
        return;
    }
    NSMutableDictionary *map = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey] ?: @{} mutableCopy];
    BOOL removed = NO;
    for (NSString *key in keys) {
        NSDictionary *entry = LCSafeDictionary(map[key]);
        if (!entry) {
            continue;
        }
        // The entry belongs to whichever download's file it
        // names. A stale object clearing by key alone would
        // delete a newer same-slot download's resume record;
        // only remove the entry when it names this download's
        // file (or, with no file, when no newer download owns
        // the slot).
        NSString *entryFile = LCSafeString(entry[@"file"]);
        if (download.resumeFileName.length) {
            if (entryFile.length &&
                ![entryFile isEqualToString:download.resumeFileName]) {
                continue;
            }
        } else {
            LCUpdaterAppDownload *slotOwner = _byURL[key];
            if (slotOwner && slotOwner != download) {
                continue;
            }
        }
        [map removeObjectForKey:key];
        removed = YES;
    }
    if (!removed) {
        return;
    }
    [[NSUserDefaults standardUserDefaults] setObject:map forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
    // Same kill-process durability as the store paths: an
    // unsynced removal resurrects a ghost Paused on relaunch.
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)clearResumeDataForDownload:(LCUpdaterAppDownload *)download {
    NSString *path = [self
        resumeFilePathForFileName:download.resumeFileName];
    if (path) {
        [[NSFileManager defaultManager]
            removeItemAtPath:path error:nil];
    }
    [self clearResumeMapEntryForDownload:download];
}

/// Persist a paused multi-thread download: the partial assembled
/// file stays in the resume directory, the map record carries the
/// proven total and completed chunk indices so a relaunch can
/// resume only the missing ranges. No credentials: the record
/// holds the same canonical (redacted) URLs as single resume.
- (void)storeMultiResumeStateForDownload:(LCUpdaterAppDownload *)download {
    LCUpdaterArchiveIdentity *identity = [self identityForDownload:download];
    NSString *key = [self provenanceKeyForIdentity:identity];
    if (key.length == 0 || !download.resumeFileName.length) {
        return;
    }
    // Durability before journaling completed chunks. The
    // pause path stops tasks (closing multiHandle) before
    // calling here, so synchronizeFile on the nil handle
    // silently did nothing and the journal claimed chunks
    // a power loss could zero. Sync by fd instead —
    // reopening the partial no-follow when the handle is
    // already closed — and journal no completed chunks
    // when the sync fails (resume re-fetches them).
    BOOL partialSynced = NO;
    if (download.multiPartialPath.length) {
        int partialFd = download.multiHandle
            ? download.multiHandle.fileDescriptor
            : open(download.multiPartialPath.fileSystemRepresentation,
                   O_RDWR | O_NOFOLLOW | O_CLOEXEC);
        if (partialFd >= 0) {
#if defined(F_FULLFSYNC)
            partialSynced = fcntl(partialFd, F_FULLFSYNC) == 0;
#endif
            if (!partialSynced) {
                partialSynced = fsync(partialFd) == 0;
            }
            if (!download.multiHandle) {
                close(partialFd);
            }
        }
    }
    if (!partialSynced) {
        LCUpdaterLog(@"Download multi partial sync failed, "
                     @"journaling no completed chunks: %@",
                     download.appName);
    }
    NSMutableDictionary *map = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey] ?: @{} mutableCopy];
    NSMutableArray<NSNumber *> *completed = partialSynced
        ? ([download.multiCompletedChunks.allObjects mutableCopy]
               ?: [NSMutableArray array])
        : [NSMutableArray array];
    [completed sortUsingSelector:@selector(compare:)];
    map[key] = @{
        @"file": download.resumeFileName,
        @"appName": download.appName ?: @"",
        @"version": download.version ?: @"",
        @"bundleIdentifier": download.bundleIdentifier ?: @"",
        @"declaredBundleIdentifier":
            download.declaredBundleIdentifier ?: [NSNull null],
        @"sourceURL": identity.canonicalSourceURL,
        @"canonicalSourceURL": identity.canonicalSourceURL,
        @"canonicalDownloadURL": identity.canonicalDownloadURL,
        @"downloadScheme": identity.downloadScheme,
        @"sourceIsGitHub": @(download.sourceIsGitHub),
        @"sourceName": download.sourceName ?: @"",
        @"sourceKey": LCUpdaterNormalizedSourceKey(download.sourceKey) ?: @"",
        @"provenanceVersion": @(LCUpdaterArchiveProvenanceSchemaVersion),
        @"size": LCUpdaterNormalizedDeclaredSize(download.expectedSize) ?: [NSNull null],
        @"sha256": LCUpdaterNormalizedDeclaredSHA256(download.expectedSHA256) ?: @"",
        @"received": @(partialSynced ? download.receivedBytes : 0),
        @"multi": @{
            @"total": @(download.multiTotalBytes),
            @"chunkBytes": @(LCUpdaterRangeDownloadChunkBytes),
            @"completed": completed,
            @"etag": download.multiETag ?: @"",
            @"lastModified": download.multiLastModified ?: @"",
        },
    };
    [[NSUserDefaults standardUserDefaults] setObject:map forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
    // Kill-process durability: defaults cache must reach disk.
    [[NSUserDefaults standardUserDefaults] synchronize];
}

/// Persist a verify-stage paused download: the finished
/// .part stays in the archive directory (commit requires a
/// contained staged file), the resume-map record carries
/// its basename + size so a relaunch restores the Paused
/// entry and resume re-verifies without network
/// (route-A part2 m4). Same credential-free canonical
/// fields as the multi journal.
- (BOOL)storeStagedResumeStateForDownload:
    (LCUpdaterAppDownload *)download {
    NSString *staged = download.stagedPath;
    NSString *fileName = staged.lastPathComponent;
    if (!staged.length || !fileName.length ||
        ![fileName hasSuffix:@".part"] ||
        !LCUpdaterPathIsContainedInDirectory(
            staged, [self archiveDirectory], YES)) {
        return NO;
    }
    LCUpdaterArchiveIdentity *identity =
        [self identityForDownload:download];
    NSString *key = [self provenanceKeyForIdentity:identity];
    if (key.length == 0) {
        return NO;
    }
    // Durability before journaling: sync the staged bytes
    // so the record never claims a file power loss zeroed.
    int stagedFd = open(staged.fileSystemRepresentation,
                        O_RDWR | O_NOFOLLOW | O_CLOEXEC);
    BOOL synced = NO;
    int64_t size = 0;
    if (stagedFd >= 0) {
        struct stat info;
        if (fstat(stagedFd, &info) == 0 &&
            S_ISREG(info.st_mode) && info.st_size > 0) {
            size = (int64_t)info.st_size;
#if defined(F_FULLFSYNC)
            synced = fcntl(stagedFd, F_FULLFSYNC) == 0;
#endif
            if (!synced) {
                synced = fsync(stagedFd) == 0;
            }
        }
        close(stagedFd);
    }
    if (!synced || size <= 0) {
        return NO;
    }
    download.resumeFileName = fileName;
    NSMutableDictionary *map = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey] ?: @{} mutableCopy];
    map[key] = @{
        @"file": fileName,
        @"appName": download.appName ?: @"",
        @"version": download.version ?: @"",
        @"bundleIdentifier": download.bundleIdentifier ?: @"",
        @"declaredBundleIdentifier":
            download.declaredBundleIdentifier ?: [NSNull null],
        @"sourceURL": identity.canonicalSourceURL,
        @"canonicalSourceURL": identity.canonicalSourceURL,
        @"canonicalDownloadURL": identity.canonicalDownloadURL,
        @"downloadScheme": identity.downloadScheme,
        @"sourceIsGitHub": @(download.sourceIsGitHub),
        @"sourceName": download.sourceName ?: @"",
        @"sourceKey": LCUpdaterNormalizedSourceKey(download.sourceKey) ?: @"",
        @"provenanceVersion": @(LCUpdaterArchiveProvenanceSchemaVersion),
        @"size": LCUpdaterNormalizedDeclaredSize(download.expectedSize) ?: [NSNull null],
        @"sha256": LCUpdaterNormalizedDeclaredSHA256(download.expectedSHA256) ?: @"",
        @"received": @(size),
        @"staged": @{
            @"size": @(size),
        },
    };
    [[NSUserDefaults standardUserDefaults] setObject:map forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    return YES;
}

/// Delete resume-directory files no map record references
/// (crash between blob/partial write and journal, superseded
/// single blob after a multi restart, …): partials are
/// preallocated at full IPA size, so orphans are gigabytes.
/// The directory is exclusively ours, so every non-kept leaf
/// goes — .resume/.multipart, legacy-named blobs, and atomic-
/// write temps (hidden/.tmp/.part) a crash stranded — not
/// just the two current suffixes. Only regular files/symlink
/// leaves, only past an age guard so a file a live path just
/// wrote (journal not yet landed, atomic write in flight) is
/// never swept. Called at restore (init, before any download
/// starts) with the kept file names.
- (void)sweepOrphanResumeFilesInDirectory:(NSString *)resumeDir
                        keepingFileNames:(NSSet<NSString *> *)kept {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-3600];
    NSUInteger swept = 0;
    int64_t sweptBytes = 0;
    for (NSString *name in [fm contentsOfDirectoryAtPath:resumeDir
                                                   error:nil] ?: @[]) {
        if (!name.length ||
            ![name isEqualToString:name.lastPathComponent] ||
            [name isEqualToString:@"."] ||
            [name isEqualToString:@".."] ||
            [kept containsObject:name]) {
            continue;
        }
        NSString *path =
            [resumeDir stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(path.fileSystemRepresentation, &st) != 0 ||
            !(S_ISREG(st.st_mode) || S_ISLNK(st.st_mode)) ||
            st.st_mtime >= (time_t)cutoff.timeIntervalSince1970) {
            continue;
        }
        if ([fm removeItemAtPath:path error:nil]) {
            swept++;
            if (S_ISREG(st.st_mode) && st.st_size > 0) {
                sweptBytes += (int64_t)st.st_size;
            }
        }
    }
    if (swept) {
        LCUpdaterLog(@"Resume orphan sweep: %lu files, %lld bytes",
                     (unsigned long)swept, sweptBytes);
    }
}

/// Rebuild paused entries from the resume map, so a paused download
/// survives a LiveContainer relaunch and can be resumed from the
/// Downloads page. Records are rewritten credential-free; legacy,
/// malformed or identity-mismatched records (including pre-redaction
/// canonical URLs) are dropped with their resume file. Archived IPAs are
/// never touched by this migration.
- (void)restorePausedDownloads {
    // Tighten a pre-hardening resume directory and every file
    // in it (blobs written before 0700/0600 + protection
    // existed) before anything reads them back.
    NSString *resumeDir = [self ensureResumeDataDirectory];
    if (!resumeDir) {
        return; // symlinked journal dir: restore nothing
    }
    for (NSString *name in [[NSFileManager defaultManager]
             contentsOfDirectoryAtPath:resumeDir error:nil] ?: @[]) {
        if ([name isEqualToString:name.lastPathComponent]) {
            [self hardenResumeFileAtPath:
                [resumeDir stringByAppendingPathComponent:name]];
        }
    }
    NSDictionary *map = [[NSUserDefaults standardUserDefaults] dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
    if (!map.count) {
        // No records: every aged resume file is an orphan.
        [self sweepOrphanResumeFilesInDirectory:resumeDir
                              keepingFileNames:[NSSet set]];
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableDictionary *cleaned = [NSMutableDictionary dictionary];
    // File names already claimed by an accepted record: two
    // records naming one file would share a partial/blob and
    // cross-write each other's bytes on resume.
    NSMutableSet<NSString *> *claimedFileNames = [NSMutableSet set];
    BOOL changed = NO;
    for (NSString *mapKey in map) {
        NSDictionary *d = LCSafeDictionary(map[mapKey]);
        NSString *sourceString = LCSafeString(d[@"canonicalSourceURL"]);
        if (!sourceString.length) {
            sourceString = LCSafeString(d[@"sourceURL"]);
        }
        NSString *downloadString = LCSafeString(d[@"canonicalDownloadURL"]);
        NSString *canonicalSource = LCUpdaterCanonicalArchiveURLStringFromString(sourceString);
        NSString *canonicalDownload = LCUpdaterCanonicalArchiveURLStringFromString(downloadString);
        NSURL *url = canonicalDownload.length ? [NSURL URLWithString:canonicalDownload] : nil;
        NSURL *sourceURL = canonicalSource.length ? [NSURL URLWithString:canonicalSource] : nil;
        NSString *fileName = LCSafeString(d[@"file"]);
        NSNumber *version = LCSafeNumber(d[@"provenanceVersion"]);
        BOOL fileNameSafe = fileName.length &&
            [fileName isEqualToString:fileName.lastPathComponent] &&
            ![fileName isEqualToString:@"."] && ![fileName isEqualToString:@".."];
        if (fileNameSafe &&
            [claimedFileNames containsObject:fileName]) {
            // Duplicate file claim: drop this record only; the
            // file belongs to the accepted record and must not
            // be deleted or shared.
            changed = YES;
            continue;
        }
        // Present-but-malformed declared size/SHA must drop the
        // record, not normalize to nil: nil silently disables
        // the SHA check the record claimed to carry. NSNull /
        // empty string are the stored "undeclared" forms.
        id sizeRaw = d[@"size"];
        id shaRaw = d[@"sha256"];
        BOOL metadataMalformed =
            (sizeRaw && sizeRaw != [NSNull null] &&
             !LCUpdaterNormalizedDeclaredSize(sizeRaw)) ||
            (shaRaw && shaRaw != [NSNull null] &&
             (![shaRaw isKindOfClass:[NSString class]] ||
              ([(NSString *)shaRaw
                    stringByTrimmingCharactersInSet:
                        [NSCharacterSet
                            whitespaceAndNewlineCharacterSet]].length &&
               !LCUpdaterNormalizedDeclaredSHA256(shaRaw))));
        // Verify-stage paused record (route-A part2 m4):
        // its file is the finished .part in the ARCHIVE
        // directory, not a resume blob. Both shapes at once
        // is malformed.
        NSDictionary *stagedRecord = LCSafeDictionary(d[@"staged"]);
        BOOL isStaged = stagedRecord != nil;
        NSString *stagedPath = isStaged && fileNameSafe
            ? [[self archiveDirectory]
                  stringByAppendingPathComponent:fileName]
            : nil;
        BOOL stagedFileOK = isStaged &&
            [fileName hasSuffix:@".part"] &&
            LCUpdaterPathIsContainedInDirectory(
                stagedPath, [self archiveDirectory], YES);
        if (!url || !sourceURL || !fileNameSafe || metadataMalformed ||
            version.integerValue != LCUpdaterArchiveProvenanceSchemaVersion ||
            (isStaged && LCSafeDictionary(d[@"multi"])) ||
            (isStaged ? !stagedFileOK
                      : ![fm fileExistsAtPath:[self resumeFilePathForFileName:fileName]])) {
            if (fileNameSafe && isStaged) {
                LCUpdaterRemoveContainedRegularFile(
                    stagedPath, [self archiveDirectory], nil);
            } else if (fileNameSafe) {
                [fm removeItemAtPath:[self resumeFilePathForFileName:fileName] error:nil];
            }
            changed = YES;
            continue;
        }
        LCUpdaterAppDownload *download = [[LCUpdaterAppDownload alloc] init];
        download.appName = LCSafeString(d[@"appName"]) ?: @"";
        download.bundleIdentifier = LCSafeString(d[@"bundleIdentifier"]);
        download.declaredBundleIdentifier =
            [d[@"declaredBundleIdentifier"] isKindOfClass:[NSString class]]
                ? d[@"declaredBundleIdentifier"] : nil;
        download.version = LCSafeString(d[@"version"]) ?: @"";
        download.remoteURL = url;
        download.sourceURL = sourceURL;
        download.sourceIsGitHub = [LCSafeNumber(d[@"sourceIsGitHub"]) boolValue];
        download.sourceName = LCSafeString(d[@"sourceName"]);
        download.sourceKey = LCUpdaterNormalizedSourceKey(LCSafeString(d[@"sourceKey"]));
        download.canonicalSourceURL = canonicalSource;
        download.canonicalDownloadURL = canonicalDownload;
        download.downloadScheme = LCSafeString(d[@"downloadScheme"]);
        download.expectedSize = LCUpdaterNormalizedDeclaredSize(d[@"size"]);
        download.expectedSHA256 = LCUpdaterNormalizedDeclaredSHA256(d[@"sha256"]);
        download.state = LCUpdaterAppDownloadStatePaused;
        download.resumeFileName = fileName;
        download.expectedBytes = download.expectedSize.longLongValue;
        // Clamp received into [0, total]: a corrupt record must
        // not restore >100% progress or a negative/overflowing
        // byte count into the free-space and resume math.
        int64_t restoredReceived =
            [LCSafeNumber(d[@"received"]) longLongValue];
        int64_t receivedCap = download.expectedBytes > 0
            ? download.expectedBytes
            : LCUpdaterRangeDownloadMaxBytes;
        download.receivedBytes = restoredReceived < 0
            ? 0 : MIN(restoredReceived, receivedCap);
        LCUpdaterArchiveIdentity *identity = [self identityForDownload:download];
        NSString *computedKey = [self provenanceKeyForIdentity:identity];
        // Local-import records persisted before the content-
        // only identity (route-A r2 M1) carry a file-name-
        // bound provenance key: rekey them to the computed
        // content key instead of dropping the record and
        // deleting its staged/resume file. A second record
        // already claiming the computed key wins; this one
        // is a duplicate of the same bytes and drops.
        BOOL localImportRecord = identity.isValid &&
            LCUpdaterIsLocalImportSourceKey(download.sourceKey) &&
            [identity.canonicalSourceURL
                hasPrefix:@"file:///local-import/"] &&
            [identity.canonicalSourceURL
                isEqualToString:identity.canonicalDownloadURL];
        NSString *effectiveKey = mapKey;
        if (identity.isValid &&
            ![computedKey isEqualToString:mapKey] &&
            localImportRecord && computedKey.length &&
            !cleaned[computedKey] && !_byURL[computedKey]) {
            effectiveKey = computedKey;
            changed = YES;
        }
        if (localImportRecord) {
            download.canonicalSourceURL =
                identity.canonicalSourceURL;
            download.canonicalDownloadURL =
                identity.canonicalDownloadURL;
        }
        if (!identity.isValid ||
            ![computedKey isEqualToString:effectiveKey]) {
            if (isStaged) {
                LCUpdaterRemoveContainedRegularFile(
                    stagedPath, [self archiveDirectory], nil);
            } else {
                [fm removeItemAtPath:[self resumeFilePathForFileName:fileName] error:nil];
            }
            changed = YES;
            continue;
        }
        // Staged record: the .part must be exactly the size
        // journaled at park time; resume re-verifies its
        // structure/identity/SHA before commit.
        NSDictionary *sanitizedStaged = nil;
        if (isStaged) {
            int64_t stagedSize = 0;
            struct stat stagedStat;
            BOOL stagedValid =
                LCUpdaterRangeStrictInteger(stagedRecord[@"size"],
                                            &stagedSize) &&
                stagedSize > 0 &&
                stagedSize <= LCUpdaterRangeDownloadMaxBytes &&
                lstat(stagedPath.fileSystemRepresentation,
                      &stagedStat) == 0 &&
                S_ISREG(stagedStat.st_mode) &&
                (int64_t)stagedStat.st_size == stagedSize;
            if (!stagedValid) {
                LCUpdaterRemoveContainedRegularFile(
                    stagedPath, [self archiveDirectory], nil);
                changed = YES;
                continue;
            }
            download.stagedPath = stagedPath;
            download.receivedBytes = stagedSize;
            download.expectedBytes = stagedSize;
            sanitizedStaged = @{@"size": @(stagedSize)};
        }
        // Multi-thread record: validate the partial file and the
        // completed-chunk list before trusting either. Anything
        // malformed drops the record (and partial) like other
        // corrupt resume state; the download restarts cleanly.
        NSDictionary *multi = LCSafeDictionary(d[@"multi"]);
        NSDictionary *sanitizedMulti = nil;
        if (multi) {
            // Strict integers only: 2.5 / "2.5" / -0.5 must
            // not truncate into a completed chunk index (the
            // preallocated zeros would count as downloaded).
            int64_t total = 0;
            int64_t chunkBytes = 0;
            BOOL totalOK = LCUpdaterRangeStrictInteger(
                multi[@"total"], &total);
            BOOL chunkBytesOK = LCUpdaterRangeStrictInteger(
                multi[@"chunkBytes"], &chunkBytes);
            NSArray<LCUpdaterRangeChunk *> *plan =
                LCUpdaterRangeDownloadPlan(total);
            NSString *partialPath = [self resumeFilePathForFileName:fileName];
            NSDictionary *attrs = [fm attributesOfItemAtPath:partialPath error:nil];
            // The partial is opened for writing at chunk offsets
            // on resume; a planted symlink would redirect those
            // writes outside the resume directory. The file name
            // is already basename-checked, so reject a symlinked
            // (or non-regular) leaf itself via lstat.
            struct stat partialStat;
            BOOL partialIsRegular =
                lstat(partialPath.fileSystemRepresentation,
                      &partialStat) == 0 &&
                S_ISREG(partialStat.st_mode);
            NSSet<NSNumber *> *completed =
                LCUpdaterRangeCompletedChunkIndices(
                    multi[@"completed"], plan.count);
            BOOL multiValid = totalOK && chunkBytesOK &&
                plan.count > 0 &&
                chunkBytes == LCUpdaterRangeDownloadChunkBytes &&
                completed != nil && partialIsRegular &&
                // Completed chunks are only resumable under
                // a strong ETag: a record without one (or
                // Last-Modified only) cannot prove the
                // remaining chunks are the same version.
                LCUpdaterRangeUsableETag(
                    LCSafeString(multi[@"etag"])).length > 0 &&
                [(NSNumber *)attrs[NSFileSize] longLongValue] == total;
            if (!multiValid) {
                [fm removeItemAtPath:partialPath error:nil];
                changed = YES;
                continue;
            }
            download.multiTotalBytes = total;
            download.multiPartialPath = partialPath;
            download.multiChunks = plan;
            download.multiCompletedChunks =
                [completed mutableCopy];
            download.multiActiveChunks = [NSMutableDictionary dictionary];
            download.multiChunkAttempts = [NSMutableDictionary dictionary];
            download.multiETag = LCSafeString(multi[@"etag"]);
            download.multiLastModified = LCSafeString(multi[@"lastModified"]);
            download.expectedBytes = total;
            int64_t received = 0;
            for (NSNumber *index in completed) {
                received += plan[index.unsignedIntegerValue].length;
            }
            download.receivedBytes = received;
            NSMutableArray<NSNumber *> *completedSorted =
                [completed.allObjects mutableCopy];
            [completedSorted sortUsingSelector:@selector(compare:)];
            sanitizedMulti = @{
                @"total": @(total),
                @"chunkBytes": @(chunkBytes),
                @"completed": completedSorted,
                @"etag": download.multiETag ?: @"",
                @"lastModified": download.multiLastModified ?: @"",
            };
        }
        [claimedFileNames addObject:fileName];
        [_downloads addObject:download];
        download.provenanceKey = effectiveKey;
        _byURL[effectiveKey] = download;
        NSMutableDictionary *sanitized = [@{
            @"file": fileName,
            @"appName": download.appName ?: @"",
            @"version": download.version ?: @"",
            @"bundleIdentifier": download.bundleIdentifier ?: @"",
            @"declaredBundleIdentifier":
                download.declaredBundleIdentifier ?: [NSNull null],
            @"sourceURL": download.canonicalSourceURL ?: canonicalSource,
            @"canonicalSourceURL": download.canonicalSourceURL ?: canonicalSource,
            @"canonicalDownloadURL": download.canonicalDownloadURL ?: canonicalDownload,
            @"downloadScheme": identity.downloadScheme ?: @"",
            @"sourceIsGitHub": @(download.sourceIsGitHub),
            @"sourceName": download.sourceName ?: @"",
            @"sourceKey": download.sourceKey ?: @"",
            @"provenanceVersion": @(LCUpdaterArchiveProvenanceSchemaVersion),
            @"size": download.expectedSize ?: [NSNull null],
            @"sha256": download.expectedSHA256 ?: @"",
            @"received": @(download.receivedBytes)
        } mutableCopy];
        if (sanitizedMulti) {
            sanitized[@"multi"] = sanitizedMulti;
        }
        if (sanitizedStaged) {
            sanitized[@"staged"] = sanitizedStaged;
        }
        cleaned[effectiveKey] = sanitized;
        if (![sanitized isEqualToDictionary:d]) {
            changed = YES;
        }
    }
    if (changed) {
        [[NSUserDefaults standardUserDefaults] setObject:cleaned forKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
        // Dropped/sanitized records must not resurrect on the
        // next launch if the process dies before defaults flush.
        [[NSUserDefaults standardUserDefaults] synchronize];
    }
    [self sweepOrphanResumeFilesInDirectory:resumeDir
                          keepingFileNames:claimedFileNames];
    // Restore runs async on the manager queue now: publish
    // the rebuilt paused list when it lands.
    [self postChangeNotification];
}

#pragma mark - Session delegate

static NSError *LCUpdaterDownloadCancelledError(void) {
    return LCUpdaterStructuredError(@"LCAppUpdater.AppDownloads", -999,
                                    @"Cancelled", nil);
}

- (void)URLSession:(__unused NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    // Synchronous limit enforcement: the queue block below
    // re-judges everything, but a manager queue blocked
    // behind SHA/prune must not let the system temp file
    // grow past the ceiling/overshoot bound meanwhile.
    // The declared size comes from the cacheLock-guarded
    // record taken at task start (a mid-flight correction
    // restarts the task and re-records it).
    [_cacheLock lock];
    int64_t syncDeclaredBytes =
        _singleTaskDeclaredBytes[@(downloadTask.taskIdentifier)]
            .longLongValue;
    [_cacheLock unlock];
    BOOL syncOverLimit =
        totalBytesWritten > LCUpdaterRangeDownloadMaxBytes ||
        (syncDeclaredBytes > 0 &&
         syncDeclaredBytes <=
             LCUpdaterRangeDownloadMaxBytes / 2 &&
         totalBytesWritten >
             syncDeclaredBytes * 2 + 64LL * 1024 * 1024);
    // Revealed-total space gate, synchronous half: without
    // other downloads' reservations (queue-owned state),
    // remaining bytes alone must fit the volume's free
    // space; the queue block below re-judges with
    // reservations. Same 64 MB cadence as the async gate.
    BOOL syncSpaceExceeded = NO;
    if (!syncOverLimit &&
        totalBytesExpectedToWrite > totalBytesWritten &&
        (totalBytesWritten < 1024 * 1024 ||
         totalBytesWritten % (64LL * 1024 * 1024) <
             bytesWritten)) {
        int64_t remaining =
            totalBytesExpectedToWrite - totalBytesWritten;
        int64_t freeBytes = LCUpdaterFreeDiskBytesAtPath(
            [self archiveDirectory]);
        syncSpaceExceeded = freeBytes >= 0 &&
            !LCUpdaterFreeSpaceAllowsBytes(freeBytes, YES,
                                           remaining);
    }
    if (syncOverLimit || syncSpaceExceeded) {
        // Record the failure before cancelling: this block
        // is enqueued ahead of didCompleteWithError:'s, so
        // completion reports the real failure, not a user
        // cancel.
        NSString *failureKey = syncSpaceExceeded
            ? @"Not enough free space to download this app."
            : @"The download size does not match the source metadata.";
        dispatch_async(_queue, ^{
            LCUpdaterAppDownload *download =
                self->_byTask[downloadTask];
            if (download &&
                download.state ==
                    LCUpdaterAppDownloadStateDownloading &&
                !download.finishError) {
                download.finishError =
                    LCUpdaterDownloadErrorWithKey(failureKey,
                                                 nil);
            }
        });
        [downloadTask cancel];
        return;
    }
    dispatch_async(_queue, ^{
        LCUpdaterAppDownload *download = self->_byTask[downloadTask];
        if (!download || download.state != LCUpdaterAppDownloadStateDownloading) {
            return;
        }
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (download.lastSpeedSampleTime > 0 && now > download.lastSpeedSampleTime && totalBytesWritten >= download.lastSpeedSampleBytes) {
            double dt = now - download.lastSpeedSampleTime;
            if (dt >= 0.25) {
                double sample = (double)(totalBytesWritten - download.lastSpeedSampleBytes) / dt;
                download.speedBytesPerSecond = LCUpdaterSmoothedSpeed(download.speedBytesPerSecond, sample);
                download.lastSpeedSampleTime = now;
                download.lastSpeedSampleBytes = totalBytesWritten;
            }
        } else {
            download.lastSpeedSampleTime = now;
            download.lastSpeedSampleBytes = totalBytesWritten;
        }
        download.receivedBytes = totalBytesWritten;
        if (totalBytesExpectedToWrite > 0) {
            download.expectedBytes = totalBytesExpectedToWrite;
        }
        // Once the server reveals the total, apply the same
        // free-space gate (remaining bytes + headroom) the
        // start precheck applied — including declared-size
        // downloads, whose precheck only trusted the
        // declaration: a revealed total up to the overshoot
        // bound could otherwise fill the volume unchecked.
        // Reservations exclude this download, whose own
        // remaining bytes are the `needed` here.
        if (totalBytesExpectedToWrite > totalBytesWritten &&
            (totalBytesWritten < 1024 * 1024 ||
             totalBytesWritten % (64LL * 1024 * 1024) < bytesWritten)) {
            int64_t remaining =
                totalBytesExpectedToWrite - totalBytesWritten;
            if (![self freeSpaceAllowsDownload:download
                                        needed:remaining
                                        atPath:[self archiveDirectory]]) {
                download.finishError = LCUpdaterDownloadErrorWithKey(
                    @"Not enough free space to download this app.", nil);
                [downloadTask cancel];
                return;
            }
        }
        // Declared-size overshoot: the start precheck and the
        // unknown-size gate above both trust the declared size,
        // so a server sending far more than declared could fill
        // the device up to the absolute ceiling. Mirror the
        // range path's bound (declared*2 + 64 MB, generous for
        // rounded encrypted-source sizes). Declared sizes above
        // half the ceiling are already governed by the ceiling
        // itself; the comparison stays overflow-free.
        int64_t declaredBytes = download.expectedSize.longLongValue;
        if (declaredBytes > 0 &&
            declaredBytes <= LCUpdaterRangeDownloadMaxBytes / 2 &&
            totalBytesWritten >
                declaredBytes * 2 + 64LL * 1024 * 1024) {
            download.finishError = LCUpdaterDownloadErrorWithKey(
                @"The download size does not match the source metadata.", nil);
            [downloadTask cancel];
            return;
        }
        // Absolute ceiling: an unknown-size download must not be
        // able to fill the device. Same 8 GB bound as range plans.
        if (totalBytesWritten > LCUpdaterRangeDownloadMaxBytes) {
            download.finishError = LCUpdaterDownloadErrorWithKey(
                @"The download size does not match the source metadata.", nil);
            [downloadTask cancel];
            return;
        }
        [self postProgressNotificationForDownload:download];
    });
}

/// The temp file is deleted after this returns, so it is first
/// renamed (same volume, instant) to a ".part" staging file next to
/// the archive. The expensive work — SHA-256 and pruning — then runs
/// asynchronously on _queue (S7): doing it here, synchronously on the
/// session delegate queue, froze other parallel downloads' progress
/// for 1-2s on a 1 GB IPA. didCompleteWithError: defers to that pass.
- (void)URLSession:(__unused NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)downloadTask
didFinishDownloadingToURL:(NSURL *)location {
    dispatch_sync(_queue, ^{
        LCUpdaterAppDownload *download = self->_byTask[downloadTask];
        if (!download) {
            return;
        }
        // A fast server can finish before a recorded
        // limit failure's cancel lands: finishError must
        // win over staging (global review 2026-12-26).
        if (download.finishError) {
            return;
        }
        // An HTTP error body (e.g. a JSON error page) still arrives
        // here — never archive it as an IPA.
        NSHTTPURLResponse *http = [downloadTask.response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)downloadTask.response : nil;
        if (http && http.statusCode >= 400) {
            download.finishError = LCUpdaterDownloadErrorWithKey(@"Download failed (HTTP %ld).", @[@(http.statusCode)]);
            return;
        }
        [self stageFinishedFileAtPath:location.path download:download];
    });
}

/// Stage a finished download file (single task temp file or the
/// assembled multi-thread partial): ZIP-magic check, move next to
/// the archive as ".part", async SHA/prune verification owns the
/// completion. Returns NO with finishError set on failure; the
/// single path lets didCompleteWithError: complete from it, the
/// multi path completes itself. Must be called on _queue.
- (BOOL)stageFinishedFileAtPath:(NSString *)path
                       download:(LCUpdaterAppDownload *)download {
    if (download.cancelRequested) {
        // Cancel landed before staging: never stage (and
        // therefore never archive) a cancelled download.
        // Pause is different: stage, then verify parks it.
        download.finishError = LCUpdaterDownloadCancelledError();
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    int64_t size = [(NSNumber *)attrs[NSFileSize] longLongValue];
    // Final size gate at staging, same bounds as the
    // streaming checks, in case they raced the finish.
    int64_t declaredBytes = download.expectedSize.longLongValue;
    if (size > LCUpdaterRangeDownloadMaxBytes ||
        (declaredBytes > 0 &&
         declaredBytes <= LCUpdaterRangeDownloadMaxBytes / 2 &&
         size > declaredBytes * 2 + 64LL * 1024 * 1024)) {
        download.finishError = LCUpdaterDownloadErrorWithKey(
            @"The download size does not match the source metadata.", nil);
        return NO;
    }
    if (size <= 0) {
        download.finishError = LCUpdaterDownloadErrorWithKey(@"The download finished but no file was received.", nil);
        return NO;
    }
    // Structural IPA check (complete ZIP central directory
    // with a Payload/*.app entry), not just PK magic: a
    // truncated body or PK-prefixed garbage archived here
    // poisons the provenance slot — its recorded hash
    // matches itself, so lookup would reuse it forever.
    // Also catches HTML error pages past the status check.
    if (!LCUpdaterFileLooksLikeIPAArchive(path)) {
        unsigned char magic[4] = {0};
        NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
        NSData *head = [fh readDataOfLength:4];
        [fh closeFile];
        [head getBytes:magic length:MIN(head.length, 4)];
        LCUpdaterLog(@"Download IPA structure reject: size=%lld magic=%02x%02x%02x%02x %@ %@",
                     size, magic[0], magic[1], magic[2], magic[3],
                     download.appName ?: @"", download.version ?: @"");
        download.finishError = LCUpdaterDownloadErrorWithKey(@"The download is not a valid IPA file (it may be a login or error page). Not saved.", nil);
        return NO;
    }
    NSNumber *declaredSize = LCUpdaterNormalizedDeclaredSize(download.expectedSize);
    if (declaredSize && size != declaredSize.longLongValue) {
        // Advisory only: encrypted sources may declare a
        // rounded size. Keep the file; the confirm sheet
        // warns with declared vs actual. SHA-256 (when
        // declared) is still enforced at commit.
        LCUpdaterLog(@"Download size differs from declared (%lld != %lld), keeping: %@ %@",
                     size, declaredSize.longLongValue,
                     download.appName ?: @"", download.version ?: @"");
    }
    NSString *dir = [self archiveDirectory];
    if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) {
        download.finishError = LCUpdaterDownloadErrorWithKey(@"Could not create the download directory.", nil);
        return NO;
    }
    LCUpdaterArchiveIdentity *identity = [self identityForDownload:download];
    NSString *fileName = identity.isValid ? [identity slotFileName] : nil;
    if (fileName.length == 0) {
        download.finishError = LCUpdaterDownloadErrorWithKey(@"Download unavailable", nil);
        return NO;
    }
    // Unique staging name per download: the deterministic
    // "<slot>.part" let two downloads of one slot (re-tag,
    // second source) delete/replace each other's staged
    // file, and the first verification then committed the
    // second download's bytes under its own identity.
    NSString *staged = [[dir stringByAppendingPathComponent:fileName]
        stringByAppendingFormat:@".%@.part",
            NSUUID.UUID.UUIDString];
    NSError *moveError = nil;
    if (![fm moveItemAtPath:path toPath:staged error:&moveError]) {
        LCUpdaterLog(@"Download stage move failed: %@ (%@)",
                     download.appName,
                     moveError.localizedDescription ?: @"unknown");
        download.finishError = LCUpdaterDownloadErrorWithKey(@"Could not save the downloaded IPA file.", nil);
        return NO;
    }
    download.stagedPath = staged;
    download.receivedBytes = size;
    download.expectedBytes = size;
    // The verification pass below is enqueued before
    // didCompleteWithError:'s block (the session calls it after
    // this returns), so it always runs first on the serial queue —
    // and it owns the completion. The ".part" file is invisible to
    // the archive scan and is cleaned up at launch if a crash
    // leaves it behind.
    download.verifying = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_async(self->_queue, ^{
        LCUpdaterAppDownloadManager *strongSelf = weakSelf;
        if (strongSelf) {
            [strongSelf verifyStagedDownload:download];
        }
    });
    return YES;
}

/// SHA-256 check, move to the archive, index, prune, complete. Must be
/// called on _queue (dispatched from didFinishDownloadingToURL:).
- (void)verifyStagedDownload:(LCUpdaterAppDownload *)download {
    NSString *staged = download.stagedPath;
    if (!staged.length) {
        return; // already handled (pause/cancel path owns the state)
    }
    NSString *archiveDir = [self archiveDirectory];
    if (download.cancelRequested) {
        // Cancel during stage/verify: drop the .part and
        // complete cancelled — never archive it.
        LCUpdaterRemoveContainedRegularFile(staged, archiveDir, nil);
        download.stagedPath = nil;
        download.verifying = NO;
        [self completeDownload:download archivedFileURL:nil
                         error:LCUpdaterDownloadCancelledError()];
        return;
    }
    if (download.pauseRequested || download.pausing) {
        // Pause during stage/verify: park the finished .part
        // as Paused; resume re-verifies it. Deleting it here
        // (the old state!=Downloading drop) lost a fully
        // downloaded file.
        download.state = LCUpdaterAppDownloadStatePaused;
        download.speedBytesPerSecond = 0;
        download.lastSpeedSampleTime = 0;
        download.verifying = NO;
        download.pausing = NO;
        // Journal the parked .part (route-A part2 m4):
        // without a record the launch staging sweep deleted
        // the fully-downloaded file and the Paused entry
        // never restored, forcing a whole re-download.
        if (![self storeStagedResumeStateForDownload:download]) {
            LCUpdaterLog(@"Staged download park journal failed, "
                         @"pause is in-memory only: %@ %@",
                         download.appName, download.version);
        }
        LCUpdaterLog(@"Staged download parked paused: %@ %@",
                     download.appName, download.version);
        [self postChangeNotification];
        return;
    }
    if (download.state != LCUpdaterAppDownloadStateDownloading) {
        // Superseded/failed while verification was queued.
        LCUpdaterRemoveContainedRegularFile(staged, archiveDir, nil);
        download.stagedPath = nil;
        download.verifying = NO;
        LCUpdaterLog(@"Staged download dropped (no longer downloading): %@ %@", download.appName, download.version);
        return;
    }
    // Re-judge the staged bytes themselves: the structural
    // check in stageFinishedFileAtPath: ran on the pre-move
    // path, and a swap between that check and the move
    // would otherwise commit unverified bytes under this
    // identity (declared SHA is only enforced when present).
    if (!LCUpdaterFileLooksLikeIPAArchive(staged)) {
        LCUpdaterRemoveContainedRegularFile(staged, archiveDir, nil);
        download.stagedPath = nil;
        download.verifying = NO;
        download.finishError =
            LCUpdaterDownloadErrorWithKey(
                @"The download is not a valid IPA file (it may be a login or error page). Not saved.",
                nil);
        [self completeDownload:download archivedFileURL:nil
                         error:download.finishError];
        return;
    }
    LCUpdaterArchiveIdentity *identity = [self identityForDownload:download];
    // Stamp the package's actual internal identity so the
    // index record carries it for backup/rollback selection
    // (declared tag may differ, #32). Unreadable package:
    // fields stay nil and selection reads the file itself.
    LCUpdaterIPAInfo *stagedInfo = LCUpdaterReadIPAInfo(staged);
    identity.actualBundleIdentifier = stagedInfo.bundleIdentifier;
    identity.actualVersion = stagedInfo.version;
    identity.actualBuild = stagedInfo.buildVersion;
    // Identity gate: actual bundle/version must be readable.
    // A readable bundle mismatch commits (index records the
    // actual bundle; confirm card warns expected vs actual);
    // an unreadable package would poison the slot.
    if (!LCUpdaterActualIdentityMatchesDeclared(
            stagedInfo.bundleIdentifier, stagedInfo.version,
            stagedInfo.buildVersion, identity.bundleIdentifier,
            identity.declaredVersion, identity.declaredBuild)) {
        LCUpdaterLog(@"Download identity unreadable (declared %@ %@, actual %@ %@), not saved: %@",
                     identity.bundleIdentifier ?: @"-",
                     identity.declaredVersion ?: @"-",
                     stagedInfo.bundleIdentifier ?: @"-",
                     stagedInfo.version ?: @"-",
                     download.appName ?: @"");
        LCUpdaterRemoveContainedRegularFile(staged, archiveDir, nil);
        download.stagedPath = nil;
        download.verifying = NO;
        download.finishError =
            LCUpdaterDownloadErrorWithKey(
                @"The download is not a valid IPA file (it may be a login or error page). Not saved.",
                nil);
        [self completeDownload:download archivedFileURL:nil
                         error:download.finishError];
        return;
    }
    // Pause/cancel may have landed during the structural +
    // identity reads above (flags are set synchronously):
    // re-judge before the commit rename.
    if (download.cancelRequested || download.pauseRequested ||
        download.pausing) {
        download.verifying = YES; // re-enter the gate above
        [self verifyStagedDownload:download];
        return;
    }
    NSURL *committedURL = nil;
    NSError *commitError = nil;
    // Abort-aware commit (route-A part2 M1): a cancel
    // landing during the commit SHA/rename rolls back to
    // the previous slot archive + index inside the store,
    // while its commit-backup still exists. The old
    // caller-side rollback deleted the destination and
    // its index, destroying the pre-existing archive.
    BOOL committed = identity.isValid &&
        [self.archiveStore commitStagedFileAtPath:staged
                                        identity:identity
                                    declaredSize:download.expectedSize
                                  declaredSHA256:download.expectedSHA256
                                   abortChecker:^BOOL{
                                       return download.cancelRequested;
                                   }
                                       finalURL:&committedURL
                                          error:&commitError];
    NSString *dest = committedURL.path;
    download.stagedPath = nil;
    download.verifying = NO;
    if (!committed) {
        BOOL protectedDestination =
            [commitError.domain isEqualToString:LCUpdaterArchiveStoreErrorDomain] &&
            commitError.code == LCUpdaterArchiveStoreErrorDestinationProtected;
        BOOL shaMismatch =
            [commitError.domain isEqualToString:LCUpdaterArchiveStoreErrorDomain] &&
            commitError.code == LCUpdaterArchiveStoreErrorSHAMismatch;
        BOOL commitCancelled =
            [commitError.domain isEqualToString:LCUpdaterArchiveStoreErrorDomain] &&
            commitError.code == LCUpdaterArchiveStoreErrorCancelled;
        NSString *failureKey = protectedDestination
            ? @"This IPA is still install-protected, so the new download did not overwrite it. Try again after installation finishes."
            : (shaMismatch
                ? @"The download does not match the source's declared SHA-256. Not saved."
                : @"Could not save the downloaded IPA file.");
        if (!protectedDestination && !shaMismatch &&
            !commitCancelled) {
            LCUpdaterLog(@"Download commit failed: %@ %@ (%@)",
                         download.appName, download.version,
                         commitError.localizedDescription ?: @"unknown");
        }
        if (protectedDestination) {
            LCUpdaterLog(@"Download commit refused (install-protected destination): %@ %@",
                         download.appName, download.version);
        }
        LCUpdaterRemoveContainedRegularFile(staged, archiveDir, nil);
        if (commitCancelled) {
            // The store already restored the previous slot
            // archive and index; only the staged copy goes.
            [self completeDownload:download archivedFileURL:nil
                             error:LCUpdaterDownloadCancelledError()];
            return;
        }
        download.finishError =
            LCUpdaterDownloadErrorWithKey(failureKey, nil);
        [self completeDownload:download archivedFileURL:nil
                         error:download.finishError];
        return;
    }
    if (download.cancelRequested) {
        // Cancel landed after the commit's final abort
        // checkpoint: the archive is published and indexed,
        // and the previous slot copy is already superseded.
        // Deleting the destination here would destroy the
        // only copy (route-A part2 M1) — keep the archive,
        // exempt it in-flight like a finished download, and
        // complete as cancelled without a confirm flow.
        [self noteInFlightExemptionForPath:dest];
        [self stampArchiveFingerprintForFileName:dest.lastPathComponent
                                            path:dest];
        [self completeDownload:download archivedFileURL:nil
                         error:LCUpdaterDownloadCancelledError()];
        return;
    }
    download.verifiedArchivePath = dest;
    // In-flight exemption registered synchronously at commit,
    // before completion reaches the main queue: no prune in
    // the commit->confirm/pending window can delete this IPA.
    [self noteInFlightExemptionForPath:dest];
    [self stampArchiveFingerprintForFileName:dest.lastPathComponent
                                        path:dest];
    [self pruneArchivesExceptPath:dest];
    [self completeDownload:download archivedFileURL:[NSURL fileURLWithPath:dest] error:nil];
}

- (void)URLSession:(__unused NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(nullable NSError *)error {
    dispatch_async(_queue, ^{
        if ([task isKindOfClass:[NSURLSessionDataTask class]]) {
            LCUpdaterRangeTaskContext *context =
                self->_byDataTask[(NSURLSessionDataTask *)task];
            if (context) {
                [self handleRangeTaskCompletion:context
                                           task:(NSURLSessionDataTask *)task
                                          error:error];
            }
            return;
        }
        LCUpdaterAppDownload *download = self->_byTask[(NSURLSessionDownloadTask *)task];
        if (!download) {
            return; // already handled (the pause path owns its transition)
        }
        if (download.verifying) {
            // The async verification pass (S7) was enqueued before this
            // block and owns the completion; it always completes.
            return;
        }
        if (download.pausing) {
            // Pause landed after the file was already archived (the
            // finish/completion window): complete as a success, not
            // as a pause (S2).
            if (download.verifiedArchivePath.length) {
                download.pausing = NO;
                [self clearResumeDataForDownload:download];
                download.resumeFileName = nil;
                [self completeDownload:download archivedFileURL:[NSURL fileURLWithPath:download.verifiedArchivePath] error:nil];
            } else if (download.cancelRequested) {
                // Cancel during the pause: complete now; the
                // resume-data block later sees Cancelled and
                // does not resurrect Paused.
                download.pausing = NO;
                [self clearResumeDataForDownload:download];
                download.resumeFileName = nil;
                [self completeDownload:download
                     archivedFileURL:nil
                               error:LCUpdaterDownloadCancelledError()];
            }
            return; // otherwise the resume-data block owns the transition
        }
        if (download.finishError) {
            [self completeDownload:download archivedFileURL:nil
                             error:download.finishError];
            return;
        }
        if (error) {
            if (error.code == NSURLErrorCancelled && [error.domain isEqualToString:NSURLErrorDomain]) {
                [self completeDownload:download archivedFileURL:nil error:LCUpdaterDownloadCancelledError()];
            } else {
                NSHTTPURLResponse *http = [task.response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)task.response : nil;
                // HTTP specifics as a structured error; otherwise
                // the original (system) error itself, unwrapped, so
                // relocalization re-maps it instead of freezing the
                // text rendered here.
                NSError *failure = (http && http.statusCode >= 400)
                    ? LCUpdaterDownloadErrorWithKey(
                          @"Download failed (HTTP %ld).",
                          @[@(http.statusCode)])
                    : error;
                [self completeDownload:download archivedFileURL:nil
                                 error:failure];
            }
            return;
        }
        if (download.verifiedArchivePath.length) {
            [self clearResumeDataForDownload:download];
            download.resumeFileName = nil;
            [self completeDownload:download archivedFileURL:[NSURL fileURLWithPath:download.verifiedArchivePath] error:nil];
        } else {
            [self completeDownload:download archivedFileURL:nil error:LCUpdaterDownloadErrorWithKey(@"The download finished but no file was received.", nil)];
        }
    });
}

@end
