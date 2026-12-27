// LCAppUpdater — background download notification policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, LCUpdaterDownloadOutcome) {
    LCUpdaterDownloadOutcomeSucceeded = 0,
    LCUpdaterDownloadOutcomeFailed,
    LCUpdaterDownloadOutcomeCancelled,
    LCUpdaterDownloadOutcomePaused,
};
/// Notify only when the user backgrounded the download dialog and
/// the download reached a terminal success/failure.
BOOL LCUpdaterShouldNotifyDownloadOutcome(BOOL backgrounded,
                                          LCUpdaterDownloadOutcome outcome);
/// Stable notification identifier for one app+version outcome.
/// Bundle ID (when present) is the identity — app-name spelling
/// must not split one app into two notifications; version is part
/// of it so a newer outcome never collides with a stale one.
/// Sanitized + FNV hash of full identity (no truncation collisions).
NSString *LCUpdaterDownloadNotificationIdentifier(
    NSString * _Nullable bundleIdentifier, NSString * _Nullable appName,
    NSString * _Nullable version);
/// A download outcome parked behind its notification is only
/// reachable if the notification is actually visible/tappable:
/// provisional (quiet, Notification-Center-only) or alerts-off
/// settings would hide the confirm. Those must fall back to
/// in-app presentation instead of posting.
BOOL LCUpdaterDownloadNotificationTappable(BOOL authorized,
                                           BOOL provisional,
                                           BOOL alertEnabled);
/// Pending outcomes expire so a dismissed notification cannot
/// leak backup protection or pop a stale confirm forever. A
/// createdAt slightly in the future (clock skew) clamps to
/// now; one more than the lifetime ahead is corrupt and
/// reads as expired, as does a non-finite timestamp.
extern const NSTimeInterval LCUpdaterPendingDownloadOutcomeLifetime;
BOOL LCUpdaterPendingDownloadOutcomeExpired(NSTimeInterval createdAt,
                                            NSTimeInterval now);
/// Persisted pending-outcome record for post-relaunch
/// reconstruction. `displayVersion` is presentation text only
/// (absoluteVersion / asset name / pre-release suffix) and is
/// stored under @"version"; the source-DECLARED version/build,
/// source key and asset identity ride in `facts`
/// (declaredVersion/declaredBuild/sourceKey/assetKey) and are
/// preserved verbatim when well-formed, so reconstruction hands
/// off the true declared version — never the display string —
/// for release-alias recording. The confirm identity facts
/// (fromVersion/fromBuild/strictIdentity) ride along too, so a
/// reconstructed confirm keeps the original backup/rollback
/// strictness and direction check instead of silently
/// downgrading to warn-and-allow after process death.
NSDictionary *LCUpdaterPendingDownloadOutcomeRecord(
    NSDictionary * _Nullable facts,
    NSString * _Nullable appName,
    NSString * _Nullable displayVersion,
    NSString * _Nullable bundleIdentifier,
    BOOL success,
    NSString * _Nullable message,
    NSTimeInterval createdAt,
    NSString * _Nullable token);
/// Declared facts from a persisted record, type-checked. The
/// declared version is nil for legacy records that only carry
/// the display @"version" (alias recording then fails closed
/// instead of recording the display string as declared).
NSString * _Nullable LCUpdaterPendingOutcomeDeclaredVersion(
    NSDictionary * _Nullable record);
NSString * _Nullable LCUpdaterPendingOutcomeDeclaredBuild(
    NSDictionary * _Nullable record);
NSString * _Nullable LCUpdaterPendingOutcomeSourceKey(
    NSDictionary * _Nullable record);
NSString * _Nullable LCUpdaterPendingOutcomeAssetKey(
    NSDictionary * _Nullable record);
/// Installed version/build the download was replacing, for the
/// reconstructed confirm's direction check. Nil for legacy
/// records.
NSString * _Nullable LCUpdaterPendingOutcomeFromVersion(
    NSDictionary * _Nullable record);
NSString * _Nullable LCUpdaterPendingOutcomeFromBuild(
    NSDictionary * _Nullable record);
/// YES when the reconstructed confirm must keep strict
/// identity (backup-guarded or rollback download). Legacy
/// records without the flag still count as strict when they
/// carry a backup path — that install was backup-guarded.
BOOL LCUpdaterPendingOutcomeStrictIdentity(
    NSDictionary * _Nullable record);
/// The IPA's ACTUAL internal version/build read before the
/// outcome was parked, for the reconstructed handoff's badge
/// poll target (#32: polling for the declared tag never lands
/// when the package carries a different internal version).
/// Nil for legacy records; the caller then falls back to the
/// archive index's recorded actual identity, then declared.
NSString * _Nullable LCUpdaterPendingOutcomeActualVersion(
    NSDictionary * _Nullable record);
NSString * _Nullable LCUpdaterPendingOutcomeActualBuild(
    NSDictionary * _Nullable record);
/// Archive/backup paths an unexpired successful pending outcome
/// still references: keep-0 pruning must not delete the IPA its
/// confirm card will install (or the backup it claims) before
/// the notification is tapped or the record expires. Expired,
/// failed and malformed records protect nothing.
NSSet<NSString *> *LCUpdaterPendingOutcomeProtectedPaths(
    NSDictionary * _Nullable records, NSTimeInterval now);
/// Same protected paths with the latest pending-outcome
/// creation time referencing each: keep-0 pruning lets a
/// matches-installed archive go only when the proving marker
/// postdates the pending outcome that references it.
NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomeProtectedPathDates(
    NSDictionary * _Nullable records, NSTimeInterval now);
/// Archive-path-only and backup-path-only creation dates.
/// The stale-pending exception (installed after the pending
/// outcome was created) applies only to the confirm's own
/// archive, never to the backup it claims: deleting the
/// backup on that exception would break the rollback the
/// pending confirm still promises.
NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomeArchivePathDates(
    NSDictionary * _Nullable records, NSTimeInterval now);
NSDictionary<NSString *, NSNumber *> *
LCUpdaterPendingOutcomeBackupPathDates(
    NSDictionary * _Nullable records, NSTimeInterval now);
NS_ASSUME_NONNULL_END
