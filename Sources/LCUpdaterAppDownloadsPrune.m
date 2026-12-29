// LCAppUpdater — archive prune / delete / storage cleanup
// (split from LCUpdaterAppDownloads.m, structural batch 5;
// pure move into a category, behavior unchanged).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterAppDownloadsInternal.h"
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <math.h>
#import <sys/stat.h>
#import <unistd.h>

/// Manual-delete handoff protection window. Must match
/// LCUpdaterHandoffPruneProtectionInterval in
/// LCUpdaterAppDownloads.m: prune protects a handed-off IPA
/// for 24h because LiveContainer's replace prompt may still
/// read it, so manual deletion must refuse for the same
/// window — the 30-minute protectionExpiry alone let a manual
/// delete unlink the IPA mid-install at minute 31.
static const NSTimeInterval LCUpdaterManualDeleteProtectionInterval =
    24 * 60 * 60;

@interface LCUpdaterAppDownloadManager (PruneDuplicateClean)
- (void)finishCleanStorageArchivesAtPaths:(NSArray<NSString *> *)paths
                           duplicatesOnly:(BOOL)duplicatesOnly
                        duplicateEligible:(nullable NSSet<NSString *> *)duplicateEligible
                         verifiedKeepers:(nullable NSDictionary<NSString *, LCUpdaterStorageItem *> *)verifiedKeepers
                         hashedSnapshots:(nullable NSDictionary<NSString *, LCUpdaterStorageItem *> *)hashedSnapshots
                               completion:(nullable void (^)(NSUInteger, int64_t, NSUInteger, NSUInteger))completion;
@end

/// Delete exactly the scanned file: inode + size + mtime
/// must still match the scan snapshot, rechecked on the
/// quarantined entry before unlink. A swapped-in file at
/// the same path fails with EPERM and is kept — the next
/// scan judges it on its own merits.
static BOOL LCUpdaterPruneDeleteScannedFile(
    NSString *path, NSString *archiveDir,
    uint64_t inode, int64_t size,
    int64_t mtimeSec, int64_t mtimeNsec,
    NSError **error) {
    if (inode == 0) {
        // No scan identity (should not happen for scanned
        // archives): fail closed rather than delete by
        // name alone.
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:EPERM
                                     userInfo:nil];
        }
        return NO;
    }
    // Deferring variant: automatic deleters call this
    // under cacheLock (confirm-pin recheck), and the
    // orphan sweep scans up to 20,000 directory entries —
    // that scan must not block pin/cache readers. Callers
    // sweep the parent after releasing the lock.
    return LCUpdaterRemoveContainedRegularFileIfUnchangedDeferringOrphanSweep(
        path, archiveDir, inode, size, mtimeSec, mtimeNsec,
        error);
}

static BOOL LCUpdaterPruneDeleteWasSwap(NSError *error) {
    return [error.domain isEqualToString:NSPOSIXErrorDomain] &&
        error.code == EPERM;
}

// confirmPinActiveForPathKeyLocked: is declared in
// LCUpdaterAppDownloadsInternal.h (PruneInternal). Caller
// must hold cacheLock: automatic deleters check this and
// delete under the same lock hold, so a pin landing after
// the exemption snapshot (beginConfirm records
// synchronously under cacheLock) either is seen here or
// blocks until the delete is done — it can never slip
// between check and unlink.

@implementation LCUpdaterAppDownloadManager (Prune)

- (BOOL)confirmPinActiveForPathKeyLocked:(NSString *)pathKey {
    if (!pathKey.length ||
        self.confirmPresentingCounts[pathKey]
                .unsignedIntegerValue == 0) {
        return NO;
    }
    NSDate *expiry = self.confirmPresentingExpiries[pathKey];
    return !expiry ||
        [expiry timeIntervalSinceNow] > 0;
}

#pragma mark - Prune

/// Per-app keep count, then the 2 GB global cap (oldest first).
/// Never deletes an archive the unified exemption helper marks
/// (designated backup, in-progress handoff, confirm card,
/// pending outcome, in-flight exemption, alias-pending), the
/// just-archived exceptPath, or a path whose prune-delete
/// retry is still in the future (unless `forceRetry`).
/// Groups by bundle ID (B1) — two apps that sanitize to the
/// same display name are different apps; unindexed files fall
/// back to the parsed display name. `scannedArchives` lets a
/// reconcile round pass its own scan instead of rescanning;
/// entries whose file has since gone are dropped. Must be
/// called on self.queue.
- (void)pruneArchivesExceptPath:(nullable NSString *)exceptPath {
    [self pruneArchivesExceptPath:exceptPath
                       forceRetry:NO
                  scannedArchives:nil];
}

- (void)pruneArchivesExceptPath:(nullable NSString *)exceptPath
                     forceRetry:(BOOL)forceRetry
                scannedArchives:(nullable NSArray<LCUpdaterArchivedIPA *> *)scannedArchives {
    // Retention deletes on index/handoff protection state:
    // sweep first so replaced files neither inherit
    // protection nor a delete-pending they never earned.
    [self sweepArchiveIndexFingerprintsOnQueue];
    NSUInteger keep = LCUpdaterAppArchiveKeepCount();
    NSDate *now = [NSDate date];
    NSString *archiveDir = [self archiveDirectory];
    NSArray<LCUpdaterArchivedIPA *> *scanned = scannedArchives
        ?: [self scanArchivedIPAs]; // newest first
    NSMutableArray<LCUpdaterArchivedIPA *> *all =
        [NSMutableArray array];
    for (LCUpdaterArchivedIPA *item in scanned) {
        if (LCUpdaterPathIsContainedInDirectory(
                item.filePath, archiveDir, YES)) {
            [all addObject:item];
        }
    }
    // Future prune-delete retries are skipped this round; the
    // reconcile timer wakes at the retry date. A forced prune
    // (pruneArchivesNow) clears and retries immediately.
    NSMutableSet<NSString *> *futureRetryPaths = [NSMutableSet set];
    if (!forceRetry) {
        for (NSString *path in self.pruneRetryNextDates) {
            if ([self.pruneRetryNextDates[path]
                    timeIntervalSinceDate:now] > 0) {
                [futureRetryPaths addObject:path];
            }
        }
    }
    NSString *exceptKey = LCUpdaterArchivePathKey(exceptPath);
    // Superseded backup designations: two updates of one app
    // handed off before either confirmed designate two backups,
    // and each pending designation exempts its file below, so
    // keep 1 stranded both (device report 2026-12-29). The
    // newer handed-off backup is the rollback copy for the
    // install in flight; an older designated backup beyond the
    // keep count loses its designation here and returns to
    // ordinary pruning in this same round. Grouping uses the
    // effective (actual) bundle, so a source-declared bundle
    // that differs from the IPA's own never splits one app
    // into two keep groups.
    {
        NSSet<NSString *> *superseded =
            [self supersededBackupDesignationPathsForArchives:all
                                                         keep:keep
                                                   exceptPath:exceptPath
                                                          now:now];
        for (LCUpdaterArchivedIPA *item in all) {
            if (![superseded containsObject:
                    LCUpdaterArchivePathKey(item.filePath)]) {
                continue;
            }
            if ([self writeBackupDesignations:@[]
                                  forFileName:item.fileName]) {
                item.preUpdateBackup = NO;
                item.preUpdateBackupForVersion = nil;
                LCUpdaterLog(
                    @"Pre-update backup designation superseded "
                    @"by a newer handed-off backup: %@",
                    item.fileName);
            }
        }
    }
    BOOL prunedAny = NO;
    __block BOOL handoffsChanged = NO;
    NSMutableSet<NSString *> *deletedPaths = [NSMutableSet set];
    // Index removals batch into one rewrite at round end:
    // one remove+rewrite per deleted archive was O(N^2).
    NSMutableSet<NSString *> *deletedIndexNames =
        [NSMutableSet set];
    // Deleting a finished install's file must not destroy a
    // handoff record whose alias recording is still owed.
    void (^dropHandoffUnlessAliasPending)(NSString *) =
        ^(NSString *pathKey) {
            LCUpdaterInstallHandoff *handoff =
                self.handoffs[pathKey];
            if (!handoff) return;
            if ([self aliasRecordPendingForHandoff:handoff
                                            atDate:now]) {
                handoffsChanged = YES; // persist the retention
                return;
            }
            [self.handoffs removeObjectForKey:pathKey];
            handoffsChanged = YES;
        };
    NSDictionary<NSString *, NSNumber *> *exempt = nil;
    NSDictionary<NSString *, NSNumber *> *pendingDates =
        [self pendingOutcomePathDatesAtDate:now];
    if (keep == 0) {
        // Keep 0 means retain none, unconditionally (Hui
        // 2026-12-21 simplify): prune every archive except the
        // in-progress exemptions — designated backup, install
        // handoff still in progress, just-archived exceptPath,
        // pending background-download confirm not yet tapped
        // (unless already proven installed), confirm card,
        // in-flight exemption, alias-pending. No mtime grace,
        // no matching requirement; those layers stranded
        // residuals across beta.1-beta.3.
        NSArray<LCUpdaterInstalledAppMarker *> *markers =
            LCUpdaterInstalledAppMarkers(nil, nil);
        // Finished-marker recheck: a handed archive whose
        // install already finished loses prune protection at
        // once (reconcile's completed delete is the other path).
        NSMutableArray<LCUpdaterPendingHandoffSummary *> *summaries =
            [NSMutableArray array];
        for (NSString *path in self.handoffs) {
            LCUpdaterInstallHandoff *handoff = self.handoffs[path];
            LCUpdaterPendingHandoffSummary *summary =
                [LCUpdaterPendingHandoffSummary
                    summaryWithPath:path
                   bundleIdentifier:handoff.bundleIdentifier
                        handoffDate:handoff.handoffDate];
            summary.targetVersion = handoff.targetVersion;
            summary.targetBuild = handoff.targetBuild;
            [summaries addObject:summary];
        }
        NSSet<NSString *> *finishedPaths =
            LCUpdaterFinishedHandoffPaths(summaries, markers);
        exempt = [self exemptArchivePathsAtDate:now
                                  finishedPaths:finishedPaths
                                     nextExpiry:NULL
                               expiredExemption:NULL];
        // Index markers by bundle (primary + alternate) once:
        // scanning every installed marker per archive was
        // O(archives x markers) on every reconcile tick.
        NSMutableDictionary<NSString *,
            NSMutableArray<LCUpdaterInstalledAppMarker *> *>
            *markersByBundle = [NSMutableDictionary dictionary];
        for (LCUpdaterInstalledAppMarker *marker in markers) {
            for (NSString *bundle in @[
                     marker.bundleIdentifier ?: @"",
                     marker.alternateBundleIdentifier ?: @""]) {
                if (!bundle.length) continue;
                NSString *key = [bundle
                    stringByTrimmingCharactersInSet:
                        [NSCharacterSet
                            whitespaceAndNewlineCharacterSet]]
                    .lowercaseString;
                if (!markersByBundle[key]) {
                    markersByBundle[key] = [NSMutableArray array];
                }
                if (![markersByBundle[key]
                        containsObject:marker]) {
                    [markersByBundle[key] addObject:marker];
                }
            }
        }
        for (LCUpdaterArchivedIPA *item in all) {
            NSString *pathKey = LCUpdaterArchivePathKey(item.filePath);
            NSString *declaredVersion = nil;
            NSString *declaredBuild = nil;
            LCUpdaterSplitArchiveVersion(item.version,
                                         &declaredVersion,
                                         &declaredBuild);
            BOOL matchesInstalled = NO;
            BOOL installedAfterPending = NO;
            NSNumber *pendingCreated = pendingDates[pathKey];
            NSMutableArray<LCUpdaterInstalledAppMarker *>
                *candidateMarkers = [NSMutableArray array];
            for (NSString *bundle in @[
                     item.bundleIdentifier ?: @"",
                     item.actualBundleIdentifier ?: @""]) {
                for (LCUpdaterInstalledAppMarker *marker in
                     markersByBundle[[bundle
                         stringByTrimmingCharactersInSet:
                             [NSCharacterSet
                                 whitespaceAndNewlineCharacterSet]]
                         .lowercaseString] ?: @[]) {
                    if (![candidateMarkers containsObject:marker]) {
                        [candidateMarkers addObject:marker];
                    }
                }
            }
            for (LCUpdaterInstalledAppMarker *marker in candidateMarkers) {
                // doUseLCBundleId: the marker's alternate ID is
                // the archive's original bundle; matching only
                // the rewritten ID never staled the pending
                // outcome for such installs.
                if (LCUpdaterKeepZeroArchiveMatchesInstalled(
                        item.bundleIdentifier, declaredVersion,
                        declaredBuild.length ? declaredBuild
                                             : item.buildVersion,
                        item.actualBundleIdentifier,
                        item.actualVersion, item.actualBuild,
                        marker.bundleIdentifier,
                        marker.installedVersion,
                        marker.installedBuild,
                        marker.installationSucceeded) ||
                    (marker.alternateBundleIdentifier.length &&
                     LCUpdaterKeepZeroArchiveMatchesInstalled(
                        item.bundleIdentifier, declaredVersion,
                        declaredBuild.length ? declaredBuild
                                             : item.buildVersion,
                        item.actualBundleIdentifier,
                        item.actualVersion, item.actualBuild,
                        marker.alternateBundleIdentifier,
                        marker.installedVersion,
                        marker.installedBuild,
                        marker.installationSucceeded))) {
                    matchesInstalled = YES;
                    if (pendingCreated && marker.installationDate &&
                        marker.installationDate.timeIntervalSince1970 >
                            pendingCreated.doubleValue) {
                        installedAfterPending = YES;
                    }
                }
            }
            NSUInteger reasons =
                exempt[pathKey].unsignedIntegerValue;
            BOOL retryFuture =
                [futureRetryPaths containsObject:pathKey];
            if (retryFuture ||
                !LCUpdaterKeepZeroShouldPruneArchive(
                    (reasons &
                        LCUpdaterArchiveExemptionBackup) != 0,
                    (reasons &
                        LCUpdaterArchiveExemptionHandoff) != 0,
                    [pathKey isEqualToString:exceptKey],
                    (reasons &
                        LCUpdaterArchiveExemptionPendingOutcome) != 0,
                    matchesInstalled,
                    (reasons &
                        LCUpdaterArchiveExemptionConfirm) != 0,
                    installedAfterPending,
                    (reasons &
                        LCUpdaterArchiveExemptionInFlight) != 0,
                    (reasons &
                        LCUpdaterArchiveExemptionAliasPending) != 0)) {
                // Diagnostics: a keep-0 residual must say why it
                // survived (beta.1-beta.3 device reports had no
                // log line distinguishing the exemptions).
                // Throttled per file+reason: prune runs on every
                // reconcile tick while a handoff is pending.
                NSString *reason =
                    (reasons & LCUpdaterArchiveExemptionBackup)
                        ? @"backup"
                    : (reasons & LCUpdaterArchiveExemptionHandoff)
                        ? @"handoff"
                    : (reasons & LCUpdaterArchiveExemptionConfirm)
                        ? @"confirm"
                    : (reasons & LCUpdaterArchiveExemptionInFlight)
                        ? @"in-flight"
                    : (reasons &
                          LCUpdaterArchiveExemptionAliasPending)
                        ? @"alias-pending"
                    : (reasons &
                          LCUpdaterArchiveExemptionPendingOutcome)
                        ? @"pending-outcome"
                    : retryFuture ? @"retry-backoff"
                    : @"except";
                static NSMutableDictionary<NSString *, NSDate *>
                    *keptLogDates;
                if (!keptLogDates) {
                    keptLogDates = [NSMutableDictionary dictionary];
                }
                NSString *logKey = [NSString stringWithFormat:
                    @"%@|%@", pathKey, reason];
                NSDate *lastLogged = keptLogDates[logKey];
                if (!lastLogged ||
                    [now timeIntervalSinceDate:lastLogged] >= 60.0) {
                    keptLogDates[logKey] = now;
                    LCUpdaterLog(
                        @"Keep-0 archive kept (%@): %@ age=%.0fs "
                        @"matchesInstalled=%d",
                        reason, item.fileName,
                        item.modifiedDate
                            ? [now timeIntervalSinceDate:
                                       item.modifiedDate]
                            : -1.0,
                        matchesInstalled);
                }
                continue;
            }
            // Pin recheck under cacheLock, held through
            // the delete: a confirm pin that landed after
            // the exemption snapshot wins over this round.
            [self.cacheLock lock];
            BOOL confirmPinned =
                [self confirmPinActiveForPathKeyLocked:pathKey];
            NSError *rawError = nil;
            BOOL deleted = !confirmPinned &&
                LCUpdaterPruneDeleteScannedFile(
                    item.filePath, archiveDir, item.fileInode,
                    item.size, item.fileMtimeSec,
                    item.fileMtimeNsec, &rawError);
            [self.cacheLock unlock];
            if (!confirmPinned) {
                LCUpdaterCleanupQuarantineOrphans(
                    archiveDir, 3600);
            }
            if (confirmPinned) {
                LCUpdaterLog(
                    @"Keep-0 archive kept (confirm pin): %@",
                    item.fileName);
                continue;
            }
            if (deleted) {
                [deletedIndexNames addObject:item.fileName];
                dropHandoffUnlessAliasPending(pathKey);
                [self.pruneRetryAttempts removeObjectForKey:pathKey];
                [self.pruneRetryNextDates removeObjectForKey:pathKey];
                [deletedPaths addObject:pathKey];
                prunedAny = YES;
                LCUpdaterLog(@"Keep-0 archive pruned (%@): %@",
                             matchesInstalled ? @"installed"
                                              : @"residual",
                             item.fileName);
            } else if (LCUpdaterClassifyArchiveDeleteError(
                           rawError) ==
                       LCUpdaterArchiveDeleteFailureNotFound) {
                [deletedIndexNames addObject:item.fileName];
                dropHandoffUnlessAliasPending(pathKey);
                [deletedPaths addObject:pathKey];
            } else if (LCUpdaterPruneDeleteWasSwap(rawError)) {
                // Replaced since the scan: keep the new
                // file and its index/handoff state; the
                // next round re-judges it. No retry backoff
                // — nothing failed.
                LCUpdaterLog(
                    @"Keep-0 archive kept (replaced since "
                    @"scan): %@", item.fileName);
            } else {
                [self recordPruneDeleteFailureForPath:pathKey
                                                error:rawError];
            }
        }
    } else {
        exempt = [self exemptArchivePathsAtDate:now];
    }
    NSMutableArray<LCUpdaterArchivePlanEntry *> *entries =
        [NSMutableArray arrayWithCapacity:all.count];
    for (LCUpdaterArchivedIPA *item in all) {
        NSString *entryPath = LCUpdaterArchivePathKey(item.filePath);
        if ([deletedPaths containsObject:entryPath]) {
            continue;
        }
        NSString *effectiveBundle =
            LCUpdaterEffectiveBundleForArchivedIPA(item);
        NSString *key = effectiveBundle.length ? effectiveBundle : item.appName;
        LCUpdaterArchivePlanEntry *planEntry =
            [LCUpdaterArchivePlanEntry entryWithPath:entryPath
                                           groupKey:key
                                               size:item.size];
        planEntry.fileSystemPath = item.filePath;
        planEntry.fileInode = item.fileInode;
        planEntry.fileMtimeSec = item.fileMtimeSec;
        planEntry.fileMtimeNsec = item.fileMtimeNsec;
        [entries addObject:planEntry];
    }
    NSMutableSet<NSString *> *protectedPaths =
        [NSMutableSet setWithArray:exempt.allKeys];
    [protectedPaths unionSet:futureRetryPaths];
    NSArray<LCUpdaterArchivePlanEntry *> *plan = LCUpdaterPlanArchivePruning(
        entries,
        keep,
        LCUpdaterAppArchiveMaxBytes,
        protectedPaths,
        exceptKey.length ? exceptKey : nil);
    for (LCUpdaterArchivePlanEntry *entry in plan) {
        [self.cacheLock lock];
        BOOL confirmPinned =
            [self confirmPinActiveForPathKeyLocked:entry.path];
        NSError *rawError = nil;
        NSString *entryFSPath = entry.fileSystemPath.length
            ? entry.fileSystemPath : entry.path;
        BOOL deleted = !confirmPinned &&
            LCUpdaterPruneDeleteScannedFile(
                entryFSPath, archiveDir, entry.fileInode,
                entry.size, entry.fileMtimeSec,
                entry.fileMtimeNsec, &rawError);
        [self.cacheLock unlock];
        if (!confirmPinned) {
            LCUpdaterCleanupQuarantineOrphans(
                archiveDir, 3600);
        }
        if (confirmPinned) {
            LCUpdaterLog(
                @"Archive kept (confirm pin): %@",
                entry.path.lastPathComponent);
            continue;
        }
        if (deleted) {
            [deletedIndexNames addObject:entryFSPath.lastPathComponent];
            dropHandoffUnlessAliasPending(entry.path);
            [self.pruneRetryAttempts removeObjectForKey:entry.path];
            [self.pruneRetryNextDates removeObjectForKey:entry.path];
            prunedAny = YES;
            LCUpdaterLog(@"Archive pruned: %@", entryFSPath.lastPathComponent);
        } else if (LCUpdaterClassifyArchiveDeleteError(rawError) == LCUpdaterArchiveDeleteFailureNotFound) {
            [deletedIndexNames addObject:entryFSPath.lastPathComponent];
            dropHandoffUnlessAliasPending(entry.path);
        } else if (LCUpdaterPruneDeleteWasSwap(rawError)) {
            LCUpdaterLog(
                @"Archive kept (replaced since scan): %@",
                entryFSPath.lastPathComponent);
        } else {
            [self recordPruneDeleteFailureForPath:entry.path
                                            error:rawError];
        }
    }
    // Due retries this round did not delete: an exempt (or
    // excepted) path reschedules by its backoff instead of
    // staying due and re-pruning every timer tick; a path
    // retention no longer wants (keep-count/cap satisfied
    // meanwhile) drops its retry state — delete-pending stays
    // dormant in the index for a later keep-0.
    for (NSString *path in self.pruneRetryNextDates.allKeys) {
        if ([self.pruneRetryNextDates[path]
                timeIntervalSinceDate:now] > 0) {
            continue;
        }
        if (!LCUpdaterResolveContainedPathForIdentityKey(
                path, archiveDir)) {
            [self.pruneRetryAttempts removeObjectForKey:path];
            [self.pruneRetryNextDates removeObjectForKey:path];
        } else if (exempt[path] ||
                   [path isEqualToString:exceptKey]) {
            self.pruneRetryNextDates[path] = [NSDate
                dateWithTimeIntervalSinceNow:
                    LCUpdaterAutoDeleteRetryBackoff(
                        self.pruneRetryAttempts[path]
                            .unsignedIntegerValue)];
        } else if (keep > 0) {
            [self.pruneRetryAttempts removeObjectForKey:path];
            [self.pruneRetryNextDates removeObjectForKey:path];
        }
    }
    [self removeArchiveIndexForFileNames:deletedIndexNames];
    if (handoffsChanged) {
        [self persistHandoffsOnQueue];
    }
    if (prunedAny) {
        // Structural change: Downloads must drop the deleted
        // rows even when prune ran from reconcile (launch /
        // foreground / page open), not only from pruneArchivesNow.
        [self postChangeNotification];
    }
}

#pragma mark - Delete / clear

- (void)pruneArchivesNow {
    dispatch_async(self.queue, ^{
        // Forced prune retries failed deletes immediately:
        // clear the backoff/counter first (a fresh failure
        // re-records attempt 1). Keep the reconcile timer
        // scheduled for any deferred backup/delete-pending
        // retry this round still owes; discarding the pending
        // result stranded it.
        [self.pruneRetryAttempts removeAllObjects];
        [self.pruneRetryNextDates removeAllObjects];
        BOOL pending = [self reconcileInstallHandoffsOnQueueForce:YES];
        [self pruneArchivesExceptPath:nil
                           forceRetry:YES
                      scannedArchives:nil];
        [self syncReconcileTimerForPending:pending ||
            self.pruneRetryNextDates.count > 0];
        [self postChangeNotification];
    });
}

- (void)beginConfirmPresentingForArchiveAtPath:(NSString *)path {
    if (!path.length) { return; }
    NSString *key = LCUpdaterArchivePathKey(path);
    // Pin recorded synchronously under cacheLock (prune reads
    // it under the same lock), so no queue wait on the tap
    // and no prune can slip between pin and protection.
    [self.cacheLock lock];
    NSUInteger count =
        self.confirmPresentingCounts[key].unsignedIntegerValue;
    self.confirmPresentingCounts[key] = @(count + 1);
    // Backstop expiry: a leaked pin (programmatic dismiss
    // without a handler) must not exempt forever.
    self.confirmPresentingExpiries[key] =
        [NSDate dateWithTimeIntervalSinceNow:
            LCUpdaterConfirmPinInterval];
    [self.cacheLock unlock];
    // Confirm pin takes over from the in-flight exemption:
    // cancelling the confirm must not leave a stale
    // exemption keeping the archive at keep 0.
    dispatch_async(self.queue, ^{
        [self removeInFlightExemptionForPath:key];
    });
}

- (void)endConfirmPresentingForArchiveAtPath:(NSString *)path {
    if (!path.length) { return; }
    NSString *key = LCUpdaterArchivePathKey(path);
    BOOL released = NO;
    [self.cacheLock lock];
    NSUInteger count =
        self.confirmPresentingCounts[key].unsignedIntegerValue;
    if (count <= 1) {
        [self.confirmPresentingCounts removeObjectForKey:key];
        [self.confirmPresentingExpiries removeObjectForKey:key];
        released = count == 1;
    } else {
        self.confirmPresentingCounts[key] = @(count - 1);
    }
    [self.cacheLock unlock];
    // Last pin gone (cancelled confirm, or handoff took over):
    // at keep 0 the archive is deletable now unless another
    // exemption holds it — prune instead of stranding it until
    // the next foreground. Async: endConfirm runs inside
    // confirm handlers that may still be unwinding.
    if (released && LCUpdaterAppArchiveKeepCount() == 0) {
        dispatch_async(self.queue, ^{
            [self pruneArchivesExceptPath:nil];
        });
    }
}

- (void)deleteArchivedIPA:(LCUpdaterArchivedIPA *)archived completion:(nullable void (^)(NSError * _Nullable error))completion {
    [self deleteArchivedFileAtPath:archived.filePath completion:completion];
}

- (void)deleteArchivedFileAtPath:(NSString *)path completion:(nullable void (^)(NSError * _Nullable error))completion {
    if (!path.length) {
        // Nothing named, nothing to delete: the requested
        // end state already holds, so this is success, not
        // an error card (Hui 2026-12-28).
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil);
            });
        }
        return;
    }
    NSString *key = LCUpdaterArchivePathKey(path);
    // File-system spelling (standardized, case preserved);
    // `key` is identity only and must never reach a
    // containment/remove call.
    __block NSString *fsPath = path.stringByStandardizingPath;
    dispatch_async(self.queue, ^{
        NSString *archiveDir = [self archiveDirectory];
        NSMutableSet<NSString *> *deletedIndexNames =
            [NSMutableSet set];
        NSError *containedError = nil;
        BOOL existedBefore =
            LCUpdaterPathIsContainedInDirectoryWithError(
                fsPath, archiveDir, YES, &containedError);
        BOOL pending = [self reconcileInstallHandoffsOnQueueForce:YES];
        [self syncReconcileTimerForPending:pending];
        NSError *result = nil;
        BOOL changed = NO;
        LCUpdaterInstallHandoff *handoff = self.handoffs[key];
        // An ambiguous-finished record is retained only for the
        // keep-0 auto-delete retry: LiveContainer already
        // finished reading the IPA, so manual deletion is safe
        // and must not be refused as still-installing. A merged
        // record is the exception: completed/ambiguousFinished
        // describe the EARLIER install, installInProgress the
        // same-path reinstall LiveContainer may still be
        // reading — deleting then unlinks the IPA mid-install
        // (global review 2026-12-26).
        NSDate *manualProtectionExpiry = nil;
        if (handoff.handoffDate) {
            // Future handoffDate clamps to now, like
            // protectionExpiry: one window from now, never a
            // future start plus the window.
            NSDate *now = [NSDate date];
            NSDate *start = [handoff.handoffDate compare:now] ==
                    NSOrderedDescending ? now : handoff.handoffDate;
            manualProtectionExpiry = [start dateByAddingTimeInterval:
                LCUpdaterManualDeleteProtectionInterval];
        }
        if (handoff &&
            ((!handoff.completed && !handoff.ambiguousFinished) ||
             handoff.installInProgress) &&
            [manualProtectionExpiry timeIntervalSinceNow] > 0) {
            result = LCUpdaterProtectedArchiveError(manualProtectionExpiry);
        } else if (LCUpdaterPathIsContainedInDirectoryWithError(
                       fsPath, archiveDir, YES,
                       &containedError) ||
                   (fsPath = LCUpdaterResolveContainedPathForIdentityKey(
                        key, archiveDir)) != nil) {
            // Second leg: caller spelling differed from disk
            // only in case/NFC — delete the resolved file
            // instead of refusing. Symlink/outside/missing
            // resolve nil and fall through to the classified
            // refusal / already-gone branches below.
            NSError *rawError = nil;
            if (LCUpdaterRemoveContainedRegularFile(fsPath, archiveDir, &rawError)) {
                [deletedIndexNames addObject:fsPath.lastPathComponent];
                if (![self aliasRecordPendingForHandoff:handoff
                                                 atDate:[NSDate date]]) {
                    [self.handoffs removeObjectForKey:key];
                }
                [self persistHandoffsOnQueue];
                changed = YES;
                LCUpdaterLog(@"Archive deleted: %@", fsPath.lastPathComponent);
            } else {
                LCUpdaterArchiveDeleteFailure failure = LCUpdaterClassifyArchiveDeleteError(rawError);
                // Already gone (pruned/externally removed
                // between scan and tap): clean the index
                // below and report success — the list
                // refreshing is the whole feedback, no
                // error card for a satisfied end state.
                result = failure == LCUpdaterArchiveDeleteFailureNotFound
                    ? nil : LCUpdaterArchiveRemovalError(rawError);
                if (failure == LCUpdaterArchiveDeleteFailureNotFound) {
                    LCUpdaterLog(@"Archive already gone, index cleaned: %@", fsPath.lastPathComponent);
                    [deletedIndexNames addObject:fsPath.lastPathComponent];
                    if (![self aliasRecordPendingForHandoff:handoff
                                                     atDate:[NSDate date]]) {
                        [self.handoffs removeObjectForKey:key];
                    }
                    [self persistHandoffsOnQueue];
                    changed = YES;
                } else {
                    LCUpdaterLog(@"Archive delete failed: %@ (class=%ld errno=%ld %@)", fsPath.lastPathComponent, (long)failure, (long)rawError.code, LCUpdaterLocalizedErrorMessage(rawError) ?: @"unknown error");
                }
            }
        } else if (containedError &&
                   LCUpdaterClassifyArchiveDeleteError(
                       containedError) !=
                       LCUpdaterArchiveDeleteFailureNotFound) {
            // Present-or-unsafe, not missing: containment
            // refused (identity/path mismatch, symlink,
            // non-regular). Never silent success — that hid
            // the key-as-path bug behind a Deleted toast
            // while the file stayed. Keep index/handoff,
            // report the classified failure.
            result = LCUpdaterArchiveRemovalError(containedError);
            LCUpdaterLog(
                @"Archive delete refused (containment "
                @"class=%ld errno=%ld existedBefore=%d): %@",
                (long)LCUpdaterClassifyArchiveDeleteError(
                    containedError),
                (long)containedError.code, existedBefore,
                fsPath.lastPathComponent);
        } else {
            // Truly missing at delete time (ENOENT: reconcile
            // auto-delete, prune, or external removal after
            // the scan): index/handoff cleanup below + list
            // refresh is the feedback. Success, no error card.
            result = nil;
            if (!existedBefore) {
                LCUpdaterLog(@"Archive already gone, index cleaned: %@", fsPath.lastPathComponent);
            }
            [deletedIndexNames addObject:fsPath.lastPathComponent];
            if (handoff) {
                if (![self aliasRecordPendingForHandoff:handoff
                                                 atDate:[NSDate date]]) {
                    [self.handoffs removeObjectForKey:key];
                }
                [self persistHandoffsOnQueue];
            }
            changed = YES;
        }
        [self removeArchiveIndexForFileNames:deletedIndexNames];
        if (changed) {
            [self postChangeNotification];
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(result);
            });
        }
    });
}

/// Verify an archived file before installing it (S1): recorded
/// actual size and SHA-256 (integrity), not source declarations.
/// Archives recorded before 1.5.17 carry no expected values, so they
/// only get the basic sanity check (exists, non-empty). Runs on
/// self.queue; completion runs on the main queue.
- (void)verifyArchivedFileAtPath:(NSString *)path
                    expectedSize:(nullable NSNumber *)expectedSize
                  expectedSHA256:(nullable NSString *)expectedSHA256
                      completion:(void (^)(BOOL valid))completion {
    if (!path.length) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO);
            });
        }
        return;
    }
    dispatch_async(self.queue, ^{
        NSError *verifyError = nil;
        BOOL valid = [self.archiveStore verifyExplicitArchiveAtPath:path
                                                       expectedSize:expectedSize
                                                     expectedSHA256:expectedSHA256
                                                              error:&verifyError];
        if (!valid) {
            LCUpdaterLog(@"Archive verification failed: %@ (%@)",
                         path.lastPathComponent,
                         LCUpdaterLocalizedErrorMessage(verifyError) ?: @"unsupported content");
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(valid);
            });
        }
    });
}

- (void)lookupReusableArchiveForRequest:(LCUpdaterAppDownloadRequest *)request
                             completion:(void (^)(NSURL * _Nullable, BOOL, NSError * _Nullable))completion {
    dispatch_async(self.queue, ^{
        LCUpdaterArchiveIdentity *identity = [self identityForRequest:request];
        if (!identity.isValid) {
            if (completion) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion(nil, NO, LCUpdaterDownloadErrorWithKey(@"Download unavailable", nil));
                });
            }
            return;
        }
        LCUpdaterArchiveLookupResult *lookup =
            [self.archiveStore lookupReusableArchiveForIdentity:identity
                                                   expectedSize:request.expectedSize
                                                 expectedSHA256:request.expectedSHA256];
        NSURL *url = lookup.status == LCUpdaterArchiveStoreLookupReusable ? lookup.fileURL : nil;
        BOOL conflict = lookup.status == LCUpdaterArchiveStoreLookupContentConflict;
        if (url &&
            (!lookup.record.actualBundleIdentifier.length ||
             !lookup.record.actualVersion.length) &&
            !LCUpdaterFileLooksLikeIPAArchive(url.path)) {
            // A slot archived before structural staging checks
            // (truncated/PK-garbage body, recorded hash matching
            // the garbage) must not keep reusing: report a
            // conflict so the caller re-downloads over it.
            // Records with a complete actual identity were
            // readable IPAs at commit; the lookup hash check
            // already proves those bytes unchanged.
            url = nil;
            conflict = YES;
        }
        if (url) {
            // Exempt before the completion hops to main: the
            // confirm/pending registration happens there, and
            // a keep-0 prune in between deleted the reusable
            // archive the confirm was about to present.
            [self noteInFlightExemptionForPath:url.path];
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(url, conflict, nil);
            });
        }
    });
}

- (void)verifyArchiveForRequest:(LCUpdaterAppDownloadRequest *)request
                       filePath:(NSString *)filePath
                     completion:(void (^)(BOOL, BOOL))completion {
    dispatch_async(self.queue, ^{
        LCUpdaterArchiveIdentity *identity = [self identityForRequest:request];
        BOOL provenanceMiss = YES;
        BOOL valid = NO;
        if (identity.isValid) {
            LCUpdaterArchiveLookupResult *lookup =
                [self.archiveStore lookupReusableArchiveForIdentity:identity
                                                       expectedSize:request.expectedSize
                                                     expectedSHA256:request.expectedSHA256];
            provenanceMiss = lookup.provenanceMiss;
            if (!provenanceMiss) {
                NSError *verifyError = nil;
                valid = [self.archiveStore verifyQueuedArchiveForIdentity:identity
                                                              expectedSize:request.expectedSize
                                                            expectedSHA256:request.expectedSHA256
                                                                  fileURL:NULL
                                                                    error:&verifyError] &&
                    [LCUpdaterArchivePathKey(filePath)
                        isEqualToString:LCUpdaterArchivePathKey(
                                            lookup.fileURL.path)];
            }
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(valid, provenanceMiss);
            });
        }
    });
}

- (void)clearAllArchivesWithCompletion:(nullable void (^)(NSUInteger deletedCount, NSArray<NSString *> *skippedMessages))completion {
    dispatch_async(self.queue, ^{
        BOOL pending = [self reconcileInstallHandoffsOnQueueForce:YES];
        [self syncReconcileTimerForPending:pending];
        NSString *archiveDir = [self archiveDirectory];
        NSDate *now = [NSDate date];
        // Clear All is explicit and confirmed, so it deletes
        // designated pre-update backups too: the backup flag
        // only exempts the rollback copy from automatic
        // pruning, it does not override the user (device
        // report 2026-12-29: Clear All kept both backups and
        // told the user to delete them individually). What
        // still skips, with a reason, is an archive another
        // flow is actively using: an in-progress handoff, a
        // confirm card's IPA, a pending outcome's archive, an
        // in-flight exemption, an alias-pending handoff.
        NSDictionary<NSString *, NSNumber *> *exempt =
            [self exemptArchivePathsAtDate:now];
        NSUInteger deleted = 0;
        NSMutableArray<NSString *> *skipped = [NSMutableArray array];
        NSMutableSet<NSString *> *deletedIndexNames =
            [NSMutableSet set];
        BOOL handoffsChanged = NO;
        for (LCUpdaterArchivedIPA *item in [self scanArchivedIPAs]) {
            NSString *key = LCUpdaterArchivePathKey(item.filePath);
            LCUpdaterInstallHandoff *handoff = self.handoffs[key];
            NSUInteger reasons = exempt[key].unsignedIntegerValue;
            if (reasons & LCUpdaterArchiveExemptionHandoff) {
                NSDate *release = handoff.handoffDate
                    ? [handoff.handoffDate dateByAddingTimeInterval:
                          LCUpdaterAliasAttributionWindow]
                    : now;
                [skipped addObject:LCLocalizedFormat(
                    @"%@ is still protected while LiveContainer may be using it. Try again after installation finishes; protection is automatically released no later than %@.",
                    item.fileName,
                    LCUpdaterFormatRetryDate(release))];
                continue;
            }
            if (reasons & LCUpdaterArchiveExemptionConfirm) {
                [skipped addObject:LCLocalizedFormat(
                    @"%@ is kept because its install confirmation is still on screen. Answer or dismiss it, then try again.",
                    item.fileName)];
                continue;
            }
            if (reasons &
                LCUpdaterArchiveExemptionPendingOutcome) {
                [skipped addObject:LCLocalizedFormat(
                    @"%@ is kept because a download completion notification for it has not been opened yet. Open the notification or wait for it to expire, then try again.",
                    item.fileName)];
                continue;
            }
            if (reasons & LCUpdaterArchiveExemptionInFlight) {
                [skipped addObject:LCLocalizedFormat(
                    @"%@ was just downloaded and is kept until its install confirmation appears. Try again in a moment.",
                    item.fileName)];
                continue;
            }
            if (reasons &
                LCUpdaterArchiveExemptionAliasPending) {
                [skipped addObject:LCLocalizedFormat(
                    @"%@ is kept while its install is still being matched to its source. Try again after installation finishes.",
                    item.fileName)];
                continue;
            }
            [self.cacheLock lock];
            BOOL confirmPinned =
                [self confirmPinActiveForPathKeyLocked:key];
            NSError *rawError = nil;
            BOOL removedFile = !confirmPinned &&
                LCUpdaterPruneDeleteScannedFile(
                    item.filePath, archiveDir, item.fileInode,
                    item.size, item.fileMtimeSec,
                    item.fileMtimeNsec, &rawError);
            [self.cacheLock unlock];
            if (!confirmPinned) {
                LCUpdaterCleanupQuarantineOrphans(
                    archiveDir, 3600);
            }
            if (confirmPinned) {
                [skipped addObject:LCLocalizedFormat(
                    @"%@ is kept because its install confirmation is still on screen. Answer or dismiss it, then try again.",
                    item.fileName)];
                continue;
            }
            if (removedFile ||
                LCUpdaterClassifyArchiveDeleteError(rawError) == LCUpdaterArchiveDeleteFailureNotFound) {
                deleted++;
                [deletedIndexNames addObject:item.fileName];
                if (handoff &&
                    ![self aliasRecordPendingForHandoff:handoff
                                                 atDate:now]) {
                    [self.handoffs removeObjectForKey:key];
                }
                if (handoff) {
                    handoffsChanged = YES;
                }
            } else {
                NSError *localized = LCUpdaterArchiveRemovalError(rawError);
                [skipped addObject:LCLocalizedFormat(@"%@: %@", item.fileName, LCUpdaterLocalizedErrorMessage(localized))];
            }
        }
        [self removeArchiveIndexForFileNames:deletedIndexNames];
        if (handoffsChanged) {
            [self persistHandoffsOnQueue];
        }
        LCUpdaterLog(@"Archive cleared: %lu deleted, %lu skipped", (unsigned long)deleted, (unsigned long)skipped.count);
        [self postChangeNotification];
        if (completion) {
            NSArray<NSString *> *messages = [skipped copy];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(deleted, messages);
            });
        }
    });
}

#pragma mark - Storage cleanup (Settings > Data > Storage)

/// Queue-only: archived IPAs as storage-policy items with live
/// protection from the unified exemption helper (backup,
/// handoff, confirm, pending outcome, in-flight, alias-
/// pending — the same set prune honors; the policy decides
/// that the backup bit alone does not block an explicit
/// Clean Selected), plus a download of
/// the same bundle ID + version in progress, paused, pausing
/// or verifying (including the staged/verified file itself).
- (NSArray<LCUpdaterStorageItem *> *)storageArchiveItemsOnQueue {
    NSMutableSet<NSString *> *activeKeys = [NSMutableSet set];
    NSMutableSet<NSString *> *activePaths = [NSMutableSet set];
    for (LCUpdaterAppDownload *download in self.downloads) {
        BOOL active = download.state == LCUpdaterAppDownloadStateDownloading ||
            download.state == LCUpdaterAppDownloadStatePaused ||
            download.verifying || download.pausing;
        if (!active) {
            continue;
        }
        NSString *key = LCUpdaterStorageDuplicateGroupKey(
            download.bundleIdentifier, download.version);
        if (key) {
            [activeKeys addObject:key];
        }
        for (NSString *path in @[download.stagedPath ?: @"",
                                 download.verifiedArchivePath ?: @"",
                                 download.archivedFileURL.path ?: @""]) {
            if (path.length) {
                [activePaths addObject:LCUpdaterArchivePathKey(path)];
            }
        }
    }
    NSDate *now = [NSDate date];
    NSDictionary<NSString *, NSNumber *> *exempt =
        [self exemptArchivePathsAtDate:now];
    NSDictionary<NSString *, NSDictionary *> *index =
        [self archiveIndexByFileName];
    NSMutableArray<LCUpdaterStorageItem *> *items = [NSMutableArray array];
    for (LCUpdaterArchivedIPA *archived in [self scanArchivedIPAs]) {
        NSString *pathKey = LCUpdaterArchivePathKey(archived.filePath);
        NSUInteger reasons = exempt[pathKey].unsignedIntegerValue;
        NSString *groupKey = LCUpdaterStorageDuplicateGroupKey(
            LCUpdaterEffectiveBundleForArchivedIPA(archived),
            archived.version);
        BOOL activeDownload = [activePaths containsObject:pathKey] ||
            (groupKey && [activeKeys containsObject:groupKey]);
        NSString *cleanVersion = nil;
        NSString *suffixBuild = nil;
        LCUpdaterSplitArchiveVersion(archived.version, &cleanVersion,
                                     &suffixBuild);
        LCUpdaterStorageItem *item = [LCUpdaterStorageItem
            itemWithPath:pathKey
                    size:archived.size
            modifiedDate:archived.modifiedDate
        bundleIdentifier:LCUpdaterEffectiveBundleForArchivedIPA(archived)
                 version:cleanVersion ?: archived.version
              protection:(activeDownload
                      ? LCUpdaterStorageProtectionInUse
                      : LCUpdaterStorageProtectionNone) |
                  ((reasons & LCUpdaterArchiveExemptionBackup)
                      ? LCUpdaterStorageProtectionPreUpdateBackup : 0) |
                  ((reasons & LCUpdaterArchiveExemptionHandoff)
                      ? LCUpdaterStorageProtectionInstallHandoff : 0) |
                  ((reasons & LCUpdaterArchiveExemptionConfirm)
                      ? LCUpdaterStorageProtectionConfirmPresenting : 0) |
                  ((reasons &
                      LCUpdaterArchiveExemptionPendingOutcome)
                      ? LCUpdaterStorageProtectionPendingOutcome : 0) |
                  ((reasons & LCUpdaterArchiveExemptionInFlight)
                      ? LCUpdaterStorageProtectionInFlightExemption : 0) |
                  ((reasons &
                      LCUpdaterArchiveExemptionAliasPending)
                      ? LCUpdaterStorageProtectionAliasPending : 0)];
        item.fileSystemPath = archived.filePath;
        NSDictionary *entry = index[LCUpdaterArchiveFileNameKey(archived.fileName)];
        item.buildVersion = archived.buildVersion.length
            ? archived.buildVersion : suffixBuild;
        // Duplicate proof rests on the actual hash recorded at
        // archive time only, validated as 64 hex digits. The
        // declared @"sha256" is what the source claimed, not
        // what this file is, so it is never a fallback here.
        item.sha256 = LCUpdaterNormalizedDeclaredSHA256(
            entry[@"actualSHA256"]);
        struct stat fileStat;
        memset(&fileStat, 0, sizeof(fileStat));
        if (lstat(archived.filePath.fileSystemRepresentation, &fileStat) == 0 &&
            S_ISREG(fileStat.st_mode)) {
            item.inode = (uint64_t)fileStat.st_ino;
            item.mtimeSec = (int64_t)fileStat.st_mtimespec.tv_sec;
            item.mtimeNsec = (int64_t)fileStat.st_mtimespec.tv_nsec;
        }
        [items addObject:item];
    }
    return items;
}

- (void)storageArchiveItemsWithCompletion:(void (^)(NSArray<LCUpdaterStorageItem *> *))completion {
    dispatch_async(self.queue, ^{
        BOOL pending = [self reconcileInstallHandoffsOnQueueForce:YES];
        [self syncReconcileTimerForPending:pending];
        NSArray<LCUpdaterStorageItem *> *items =
            [self storageArchiveItemsOnQueue];
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(items);
            });
        }
    });
}

- (void)cleanStorageArchivesAtPaths:(NSArray<NSString *> *)paths
                         completion:(nullable void (^)(NSUInteger, int64_t, NSUInteger, NSUInteger))completion {
    [self cleanStorageArchivesAtPaths:paths
                     duplicatesOnly:NO
                           completion:completion];
}

- (void)cleanStorageDuplicateArchivesAtPaths:(NSArray<NSString *> *)paths
                                  completion:(nullable void (^)(NSUInteger, int64_t, NSUInteger, NSUInteger))completion {
    [self cleanStorageArchivesAtPaths:paths
                     duplicatesOnly:YES
                           completion:completion];
}

- (void)cancelDuplicateStorageClean {
    dispatch_async(self.queue, ^{
        self.duplicateCleanGeneration++;
    });
}

- (void)cleanStorageArchivesAtPaths:(NSArray<NSString *> *)paths
                     duplicatesOnly:(BOOL)duplicatesOnly
                         completion:(nullable void (^)(NSUInteger, int64_t, NSUInteger, NSUInteger))completion {
    dispatch_async(self.queue, ^{
        if (!duplicatesOnly) {
            // finish… reconciles + re-snapshots on this queue.
            [self finishCleanStorageArchivesAtPaths:paths
                                     duplicatesOnly:NO
                                  duplicateEligible:nil
                                   verifiedKeepers:nil
                                   hashedSnapshots:nil
                                         completion:completion];
            return;
        }
        // A new duplicate clean supersedes any in-flight one:
        // its hash loop sees the generation move and aborts.
        NSUInteger cleanGeneration =
            ++self.duplicateCleanGeneration;
        BOOL pending = [self reconcileInstallHandoffsOnQueueForce:YES];
        [self syncReconcileTimerForPending:pending];
        // Duplicate clean: snapshot eligibility on the queue,
        // hash OFF the queue (candidates + keepers can be
        // gigabytes; hashing them here froze every download /
        // prune / reconcile behind the serial queue), then
        // re-verify on the queue before any delete.
        NSArray<LCUpdaterStorageItem *> *freshItems =
            [self storageArchiveItemsOnQueue];
        NSMutableArray<NSString *> *requestedKeys =
            [NSMutableArray array];
        for (NSString *path in paths ?: @[]) {
            if ([path isKindOfClass:[NSString class]] && path.length) {
                [requestedKeys addObject:LCUpdaterArchivePathKey(path)];
            }
        }
        NSSet<NSString *> *eligible =
            LCUpdaterStorageDuplicateEligiblePaths(freshItems,
                                                   requestedKeys);
        if (!eligible.count) {
            [self finishCleanStorageArchivesAtPaths:paths
                                     duplicatesOnly:YES
                                  duplicateEligible:eligible
                                   verifiedKeepers:@{}
                                   hashedSnapshots:@{}
                                         completion:completion];
            return;
        }
        // Snapshot every file whose actual hash decides the
        // clean: eligible candidates plus each potential
        // keeper (same size + recorded SHA, not itself
        // eligible). Fingerprints (inode/size/mtime) ride
        // along so the queue-side finish can prove the hashed
        // bytes are still the bytes on disk.
        NSMutableDictionary<NSString *, LCUpdaterStorageItem *>
            *snapshots = [NSMutableDictionary dictionary];
        for (LCUpdaterStorageItem *item in freshItems) {
            if ([eligible containsObject:item.path]) {
                snapshots[item.path] = item;
            }
        }
        {
            // Keeper candidates by (size, recorded SHA) once,
            // not eligible x items nested scans.
            NSMutableSet<NSString *> *wantedKeys = [NSMutableSet set];
            for (NSString *key in eligible) {
                LCUpdaterStorageItem *candidate = snapshots[key];
                if (candidate.sha256.length) {
                    [wantedKeys addObject:[NSString stringWithFormat:
                        @"%lld|%@", candidate.size,
                        candidate.sha256.lowercaseString]];
                }
            }
            for (LCUpdaterStorageItem *item in freshItems) {
                if (snapshots[item.path] || !item.sha256.length) {
                    continue;
                }
                NSString *wanted = [NSString stringWithFormat:
                    @"%lld|%@", item.size,
                    item.sha256.lowercaseString];
                if ([wantedKeys containsObject:wanted]) {
                    snapshots[item.path] = item;
                }
            }
        }
        LCUpdaterArchiveStore *store = self.archiveStore;
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            // Duplicate eligibility rests on the RECORDED
            // actual SHA-256 of both copies. A file replaced
            // or corrupted since archiving (same size, fresh
            // mtime) keeps its recorded hash, so recorded-only
            // proof could delete the only copy of different
            // bytes — or delete a copy whose keeper no longer
            // holds the recorded bytes either. Verify the
            // actual hash of the candidate AND of a surviving
            // keeper before deleting; unverified copies are
            // kept. A file that changes while hashing (stat
            // before != after, or != snapshot) verifies
            // nothing.
            NSMutableDictionary<NSString *, NSString *>
                *actualHashes = [NSMutableDictionary dictionary];
            NSString *(^actualHash)(NSString *) =
                ^NSString *(NSString *path) {
                    NSString *cached = actualHashes[path];
                    if (!cached) {
                        LCUpdaterStorageItem *snap = snapshots[path];
                        NSString *fsPath = snap.fileSystemPath.length
                            ? snap.fileSystemPath : path;
                        struct stat before;
                        memset(&before, 0, sizeof(before));
                        BOOL stable = snap && snap.inode &&
                            lstat(fsPath.fileSystemRepresentation,
                                  &before) == 0 &&
                            S_ISREG(before.st_mode) &&
                            (uint64_t)before.st_ino == snap.inode &&
                            (int64_t)before.st_size == snap.size &&
                            (int64_t)before.st_mtimespec.tv_sec ==
                                snap.mtimeSec &&
                            (int64_t)before.st_mtimespec.tv_nsec ==
                                snap.mtimeNsec;
                        NSString *hash = stable
                            ? [store SHA256OfContainedFileAtPath:fsPath]
                            : nil;
                        struct stat after;
                        memset(&after, 0, sizeof(after));
                        if (!hash.length ||
                            lstat(fsPath.fileSystemRepresentation,
                                  &after) != 0 ||
                            after.st_ino != before.st_ino ||
                            after.st_size != before.st_size ||
                            after.st_mtimespec.tv_sec !=
                                before.st_mtimespec.tv_sec ||
                            after.st_mtimespec.tv_nsec !=
                                before.st_mtimespec.tv_nsec) {
                            hash = @"";
                        }
                        cached = hash;
                        actualHashes[path] = cached;
                    }
                    return cached;
                };
            NSMutableSet<NSString *> *verified =
                [NSMutableSet set];
            NSMutableDictionary<NSString *, LCUpdaterStorageItem *>
                *keepers = [NSMutableDictionary dictionary];
            for (NSString *key in eligible) {
                if (self.duplicateCleanGeneration !=
                    cleanGeneration) {
                    // Cancelled/superseded between files:
                    // delete nothing, still complete.
                    if (completion) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            completion(0, 0, paths.count, 0);
                        });
                    }
                    return;
                }
                LCUpdaterStorageItem *item = snapshots[key];
                NSString *recorded = item.sha256;
                if (!recorded.length ||
                    [actualHash(key)
                        caseInsensitiveCompare:recorded] !=
                        NSOrderedSame) {
                    continue;
                }
                for (NSString *keeperPath in snapshots) {
                    LCUpdaterStorageItem *candidate =
                        snapshots[keeperPath];
                    if ([keeperPath isEqualToString:key] ||
                        [eligible containsObject:keeperPath] ||
                        candidate.size != item.size ||
                        ![candidate.sha256
                            isEqualToString:recorded]) {
                        continue;
                    }
                    if ([actualHash(keeperPath)
                            caseInsensitiveCompare:recorded] ==
                        NSOrderedSame) {
                        keepers[key] = candidate;
                        break;
                    }
                }
                if (keepers[key]) {
                    [verified addObject:key];
                }
            }
            NSSet<NSString *> *verifiedCopy = [verified copy];
            NSDictionary *keepersCopy = [keepers copy];
            NSDictionary *snapshotsCopy = [snapshots copy];
            dispatch_async(self.queue, ^{
                [self finishCleanStorageArchivesAtPaths:paths
                                         duplicatesOnly:YES
                                      duplicateEligible:verifiedCopy
                                       verifiedKeepers:keepersCopy
                                       hashedSnapshots:snapshotsCopy
                                             completion:completion];
            });
        });
    });
}

/// Queue-only finish of a storage archive clean. Protection
/// and (for duplicates) eligibility are re-evaluated on this
/// fresh snapshot: the confirm card's snapshot may be stale,
/// and a file that became a pending-install archive since
/// then must be kept, not deleted. Becoming a designated
/// pre-update backup does not keep it: Clean Selected is
/// explicit and confirmed, like Clear All.
/// A duplicate additionally needs its off-queue hash proof to
/// still hold: candidate and keeper fingerprints unchanged
/// since hashing, keeper still present and not itself being
/// deleted — anything that moved is kept.
- (void)finishCleanStorageArchivesAtPaths:(NSArray<NSString *> *)paths
                           duplicatesOnly:(BOOL)duplicatesOnly
                        duplicateEligible:(nullable NSSet<NSString *> *)duplicateEligible
                         verifiedKeepers:(nullable NSDictionary<NSString *, LCUpdaterStorageItem *> *)verifiedKeepers
                         hashedSnapshots:(nullable NSDictionary<NSString *, LCUpdaterStorageItem *> *)hashedSnapshots
                               completion:(nullable void (^)(NSUInteger, int64_t, NSUInteger, NSUInteger))completion {
    BOOL pending = [self reconcileInstallHandoffsOnQueueForce:YES];
    [self syncReconcileTimerForPending:pending];
    NSArray<LCUpdaterStorageItem *> *freshItems =
        [self storageArchiveItemsOnQueue];
    NSMutableDictionary<NSString *, LCUpdaterStorageItem *> *byPath =
        [NSMutableDictionary dictionary];
    for (LCUpdaterStorageItem *item in freshItems) {
        byPath[item.path] = item;
    }
    if (duplicatesOnly) {
        NSMutableArray<NSString *> *requestedKeys =
            [NSMutableArray array];
        for (NSString *path in paths ?: @[]) {
            if ([path isKindOfClass:[NSString class]] &&
                path.length) {
                [requestedKeys addObject:
                    LCUpdaterArchivePathKey(path)];
            }
        }
        NSSet<NSString *> *stillEligible =
            LCUpdaterStorageDuplicateEligiblePaths(freshItems,
                                                   requestedKeys);
        NSMutableSet<NSString *> *verified =
            [NSMutableSet set];
        for (NSString *key in duplicateEligible ?: @[]) {
            LCUpdaterStorageItem *item = byPath[key];
            LCUpdaterStorageItem *snap = hashedSnapshots[key];
            LCUpdaterStorageItem *keeperSnap =
                verifiedKeepers[key];
            LCUpdaterStorageItem *keeper =
                keeperSnap ? byPath[keeperSnap.path] : nil;
            BOOL unchanged = item && snap && keeper &&
                keeperSnap &&
                item.inode && item.inode == snap.inode &&
                item.size == snap.size &&
                item.mtimeSec == snap.mtimeSec &&
                item.mtimeNsec == snap.mtimeNsec &&
                [item.sha256 isEqualToString:snap.sha256 ?: @""]
                && keeper.inode &&
                keeper.inode == keeperSnap.inode &&
                keeper.size == keeperSnap.size &&
                keeper.mtimeSec == keeperSnap.mtimeSec &&
                keeper.mtimeNsec == keeperSnap.mtimeNsec &&
                [keeper.sha256
                    isEqualToString:keeperSnap.sha256 ?: @""] &&
                ![stillEligible containsObject:keeper.path] &&
                ![duplicateEligible containsObject:keeper.path];
            if (unchanged &&
                [stillEligible containsObject:key]) {
                [verified addObject:key];
            }
        }
        duplicateEligible = [verified copy];
    }
    NSString *archiveDir = [self archiveDirectory];
    NSUInteger deleted = 0;
    NSUInteger keptProtected = 0;
    NSUInteger failed = 0;
    int64_t freed = 0;
    BOOL handoffsChanged = NO;
    NSMutableSet<NSString *> *deletedIndexNames =
        [NSMutableSet set];
    NSMutableSet<NSString *> *requested = [NSMutableSet set];
    for (NSString *path in paths ?: @[]) {
        if (![path isKindOfClass:[NSString class]] || !path.length) {
            continue;
        }
        NSString *key = LCUpdaterArchivePathKey(path);
        if ([requested containsObject:key]) {
            continue;
        }
        [requested addObject:key];
        LCUpdaterStorageItem *item = byPath[key];
        if (!item) {
            // Already gone (pruned, deleted, or reconciled
            // away): nothing freed, nothing failed.
            continue;
        }
        if (item.isProtectedFromExplicitClean ||
            (duplicatesOnly &&
             ![duplicateEligible containsObject:key])) {
            keptProtected++;
            continue;
        }
        // Confirm pin recheck under cacheLock, held
        // through the delete (the fresh snapshot's
        // protection can stale within this loop).
        [self.cacheLock lock];
        BOOL confirmPinned =
            [self confirmPinActiveForPathKeyLocked:key];
        NSError *rawError = nil;
        // Delete only the exact file the fresh snapshot
        // enumerated: a file swapped or rewritten since then
        // is kept, never deleted on the snapshot's say-so.
        NSString *itemFSPath = item.fileSystemPath.length
            ? item.fileSystemPath : path;
        BOOL removedFile = !confirmPinned &&
            LCUpdaterRemoveContainedRegularFileIfUnchangedDeferringOrphanSweep(
                itemFSPath, archiveDir, item.inode, item.size,
                item.mtimeSec, item.mtimeNsec, &rawError);
        [self.cacheLock unlock];
        if (!confirmPinned) {
            LCUpdaterCleanupQuarantineOrphans(
                archiveDir, 3600);
        }
        if (confirmPinned) {
            keptProtected++;
            continue;
        }
        if (removedFile) {
            deleted++;
            freed += item.size > 0 ? item.size : 0;
            [deletedIndexNames addObject:itemFSPath.lastPathComponent];
            if (self.handoffs[key]) {
                if (![self aliasRecordPendingForHandoff:
                          self.handoffs[key] atDate:[NSDate date]]) {
                    [self.handoffs removeObjectForKey:key];
                }
                handoffsChanged = YES;
            }
        } else if (LCUpdaterClassifyArchiveDeleteError(rawError) ==
                   LCUpdaterArchiveDeleteFailureNotFound) {
            [deletedIndexNames addObject:itemFSPath.lastPathComponent];
        } else if (LCUpdaterClassifyArchiveDeleteError(rawError) ==
                       LCUpdaterArchiveDeleteFailurePermissionDenied ||
                   LCUpdaterClassifyArchiveDeleteError(rawError) ==
                       LCUpdaterArchiveDeleteFailureIdentityMismatch) {
            // Changed since the snapshot (or identity
            // unknown): kept, not a failure.
            keptProtected++;
        } else {
            failed++;
            LCUpdaterLog(@"Storage clean failed: %@ (%@)",
                         key.lastPathComponent,
                         LCUpdaterLocalizedErrorMessage(rawError)
                             ?: @"unknown error");
        }
    }
    [self removeArchiveIndexForFileNames:deletedIndexNames];
    if (handoffsChanged) {
        [self persistHandoffsOnQueue];
    }
    if (deleted > 0) {
        LCUpdaterLog(@"Storage clean: %lu archives deleted, %lld bytes freed, %lu protected kept",
                     (unsigned long)deleted, (long long)freed,
                     (unsigned long)keptProtected);
        [self postChangeNotification];
    }
    if (completion) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(deleted, freed, keptProtected, failed);
        });
    }
}

- (NSSet<NSString *> *)protectedResumeFileNamesOnQueue {
    NSMutableSet<NSString *> *protectedNames = [NSMutableSet set];
    for (LCUpdaterAppDownload *download in self.downloads) {
        if (download.resumeFileName.length) {
            [protectedNames addObject:download.resumeFileName];
        }
    }
    NSDictionary *map = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:LCUpdaterAppDownloadResumeMapDefaultsKey];
    for (NSString *mapKey in map ?: @{}) {
        NSString *fileName =
            LCSafeString(LCSafeDictionary(map[mapKey])[@"file"]);
        if (fileName.length &&
            [fileName isEqualToString:fileName.lastPathComponent]) {
            [protectedNames addObject:fileName];
        }
    }
    return protectedNames;
}

- (void)cleanStorageOtherCacheItems:(NSArray<LCUpdaterStorageItem *> *)items
                              roots:(NSArray<NSString *> *)roots
                         completion:(nullable void (^)(NSUInteger, int64_t, NSUInteger, NSUInteger))completion {
    dispatch_async(self.queue, ^{
        // Recheck + delete in one manager-queue turn: resume-data
        // protection cannot change between the check and the
        // unlink, so a download paused after the snapshot keeps
        // its resume file.
        NSSet<NSString *> *protectedNames =
            [self protectedResumeFileNamesOnQueue];
        NSString *resumeDirectory = [self resumeDataDirectory];
        NSUInteger deleted = 0;
        NSUInteger keptProtected = 0;
        int64_t freed = 0;
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        for (LCUpdaterStorageItem *item in items ?: @[]) {
            if (![item isKindOfClass:[LCUpdaterStorageItem class]] ||
                !item.path.length || [seen containsObject:item.path]) {
                continue;
            }
            [seen addObject:item.path];
            NSString *path = item.path.stringByStandardizingPath;
            BOOL inResumeDirectory =
                [path hasPrefix:[resumeDirectory
                    .stringByStandardizingPath
                    stringByAppendingString:@"/"]];
            if (item.isProtectedFromExplicitClean ||
                (inResumeDirectory &&
                 [protectedNames containsObject:
                     path.lastPathComponent]) ||
                LCUpdaterStorageIsAtomicTempFileName(
                    path.lastPathComponent)) {
                keptProtected++;
                continue;
            }
            BOOL removed = NO;
            BOOL changedOrGone = NO;
            for (NSString *root in roots ?: @[]) {
                if (!root.length) {
                    continue;
                }
                NSError *rawError = nil;
                if (LCUpdaterRemoveContainedRegularFileIfUnchanged(
                        path, root, item.inode, item.size,
                        item.mtimeSec, item.mtimeNsec, &rawError)) {
                    removed = YES;
                    break;
                }
                if (LCUpdaterClassifyArchiveDeleteError(rawError) ==
                    LCUpdaterArchiveDeleteFailureNotFound) {
                    changedOrGone = YES;
                }
            }
            if (removed) {
                deleted++;
                freed += item.size > 0 ? item.size : 0;
            } else if (!changedOrGone) {
                // Changed since snapshot, swapped, or outside the
                // roots: kept, not a failure to report as freed.
                keptProtected++;
            }
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                // Changed/protected items count as kept, never
                // failed: the failed count is always 0 here.
                completion(deleted, freed, keptProtected, 0);
            });
        }
    });
}

- (void)storageResumeDataWithCompletion:(void (^)(NSString *, NSSet<NSString *> *))completion {
    dispatch_async(self.queue, ^{
        // Tracked downloads plus the persisted resume map (a
        // paused download restored after relaunch reads its file
        // through it) own the protected resume files.
        NSSet<NSString *> *protectedNames =
            [self protectedResumeFileNamesOnQueue];
        NSString *directory = [self resumeDataDirectory];
        if (completion) {
            NSSet<NSString *> *names = [protectedNames copy];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(directory, names);
            });
        }
    });
}


@end
