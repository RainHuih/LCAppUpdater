// LCAppUpdater — automatic update-check interval policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// One Settings choice (1/3/6/12/24 hours, or manual only) throttles
// every background/badge check leg: app sources (Core foreground
// refresh), the plugin self-update check, and the managed-tweak badge
// check. Each leg persists its own last-check date, so the interval
// survives relaunches — the previous in-memory throttles (120 s /
// 30 min / 60 min) reset on every cold launch, which would have made
// a 24-hour setting meaningless. Manual checks are never gated; a
// manual self-update / forced tweak check still stamps its leg, so
// the next automatic check is a full interval later.
//
// The pure decision (interval resolution + due check) is Foundation
// only and covered by Tests/LCUpdaterAutoCheckPolicyTests.m; the
// defaults-backed accessors below it are the wiring the legs call.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Stored as an NSNumber of seconds in UserDefaults. -1 = manual only
/// (no automatic network checks at all). Missing/invalid = default.
FOUNDATION_EXPORT NSString * const LCUpdaterAutoCheckIntervalDefaultsKey;

/// Sentinel interval for "Manual only".
FOUNDATION_EXTERN const NSTimeInterval LCUpdaterAutoCheckManualInterval;
/// Interval used when nothing valid is stored: 1 hour, the shortest
/// choice and the closest to the pre-setting tweak throttle.
FOUNDATION_EXTERN const NSTimeInterval LCUpdaterAutoCheckDefaultInterval;

/// The Settings choices, in display order (seconds; last is manual).
NSArray<NSNumber *> *LCUpdaterAutoCheckIntervalChoices(void);

/// Resolve a stored value to a valid interval. Anything that is not
/// exactly one of the choices (wrong type, 0, arbitrary seconds from
/// a hand-edited backup) resolves to the default.
NSTimeInterval LCUpdaterAutoCheckIntervalFromStoredValue(id _Nullable stored);

/// Whether an automatic check is due: never for manual, always when
/// it has never run, otherwise once the interval has elapsed. A
/// last-check date in the future (clock moved backwards) counts as
/// due so a bad timestamp cannot suppress checks indefinitely.
BOOL LCUpdaterAutoCheckIsDue(NSTimeInterval interval,
                             NSDate * _Nullable lastCheck,
                             NSDate *now);

/// Stamp to persist after a check that failed outright (offline,
/// every source errored): backdated so the leg is due again after a
/// short retry delay (15 minutes, capped by the interval) instead of
/// a full interval later — one offline foreground must not suppress
/// a 24-hour setting's checks for a day. Manual (or invalid) stamps
/// `now`: no automatic retry is ever scheduled under manual.
NSDate *LCUpdaterAutoCheckFailureStampDate(NSTimeInterval interval,
                                           NSDate *now);

/// How an unconfirmed attempt marker (persisted by
/// MarkChecked at attempt start) resolves when a leg's due
/// state is consulted. `startedThisProcess` distinguishes an
/// attempt this process began (running, or finished without
/// a failure re-stamp) from one a previous process left
/// behind (the process died mid-check, or after it).
typedef NS_ENUM(NSInteger, LCUpdaterAutoCheckAttemptResolution) {
    /// No marker: the persisted stamp stands as-is.
    LCUpdaterAutoCheckAttemptNone = 0,
    /// The attempt counts as a check at its start.
    LCUpdaterAutoCheckAttemptConfirmed,
    /// The attempt counts as interrupted: the leg is due
    /// again one retry delay after the attempt start.
    LCUpdaterAutoCheckAttemptInterrupted,
};
LCUpdaterAutoCheckAttemptResolution
LCUpdaterAutoCheckResolveAttempt(NSTimeInterval interval,
                                 NSDate * _Nullable attemptStart,
                                 NSDate *now,
                                 BOOL startedThisProcess);

/// The three background-check legs, each with its own persisted
/// last-check date.
typedef NS_ENUM(NSInteger, LCUpdaterAutoCheckLeg) {
    LCUpdaterAutoCheckLegApps = 0,
    LCUpdaterAutoCheckLegSelfUpdate,
    LCUpdaterAutoCheckLegTweaks,
};

/// Effective interval from UserDefaults.
NSTimeInterval LCUpdaterAutoCheckInterval(void);
/// Store a choice (normalized through the resolver above).
void LCUpdaterSetAutoCheckInterval(NSTimeInterval interval);

/// Persisted last-check date for a leg, or nil if it never ran.
/// While an attempt is unconfirmed (see MarkChecked) this is
/// the provisional failure stamp, not the attempt start.
NSDate * _Nullable LCUpdaterAutoCheckLastCheckDate(LCUpdaterAutoCheckLeg leg);
/// Stamp a leg as checked now (automatic or manual network
/// check), at attempt START so concurrent triggers do not
/// double-start. The stamp is provisional — the failure
/// stamp, due again after the retry delay — and an attempt
/// marker records the start: if the process dies mid-check,
/// the next process resolves the unconfirmed attempt as
/// interrupted (retry after the delay, not a full interval
/// later) instead of the start stamp silently suppressing
/// checks for up to 24 hours. Within the starting process
/// the attempt counts as checked at its start, and an
/// attempt first seen by a later process after the retry
/// window counts as completed (checks are deadline-bounded
/// well inside it), so a successful check followed by a
/// relaunch does not re-check early. A failed completion
/// re-stamps via MarkFailed, which clears the marker.
void LCUpdaterAutoCheckMarkChecked(LCUpdaterAutoCheckLeg leg);
/// Re-stamp a leg after its check failed outright, so the next
/// automatic attempt is one retry delay later (see
/// LCUpdaterAutoCheckFailureStampDate). Never moves an existing
/// stamp forwards: a stamp already older than the failure stamp
/// (already due sooner) is left alone.
void LCUpdaterAutoCheckMarkFailed(LCUpdaterAutoCheckLeg leg);
/// Whether a leg's automatic check is due right now. Also
/// settles a previous process's unconfirmed attempt marker
/// (see MarkChecked) the first time it is seen.
BOOL LCUpdaterAutoCheckDueForLeg(LCUpdaterAutoCheckLeg leg);

/// In-memory floor between plugin self-update network attempts,
/// independent of the persisted interval: device beta.8 logged
/// a check (and its result line) about every second, so no
/// trigger path — foreground notifications, badge poll,
/// refresh-after-install, visibility tick — may start network
/// checks back-to-back even when it asks forced. A forced
/// check with a completion (manual Settings tap) may retry
/// after 5s; a forced fire-and-forget check (nil completion,
/// the badge/refresh paths) only after 120s; an automatic
/// check after 60s (the persisted interval still applies on
/// top). `secondsSinceLastAttempt` < 0 means never attempted.
/// `channelRerun` (beta channel flipped mid-check, result
/// discarded) always starts: it is one bounded re-run, and
/// the attempt stamp it sets re-arms the floor.
BOOL LCUpdaterSelfUpdateCheckShouldStart(BOOL forced,
                                         BOOL hasCompletion,
                                         BOOL channelRerun,
                                         NSTimeInterval secondsSinceLastAttempt);

NS_ASSUME_NONNULL_END
