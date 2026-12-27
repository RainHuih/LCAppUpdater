// LCAppUpdater — automatic update-check interval policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterAutoCheckPolicy.h"
#import "LCUpdaterPreferenceStorage.h"

NSString * const LCUpdaterAutoCheckIntervalDefaultsKey = @"LCAppUpdaterAutoCheckInterval";

const NSTimeInterval LCUpdaterAutoCheckManualInterval = -1;
const NSTimeInterval LCUpdaterAutoCheckDefaultInterval = 60 * 60;
static const NSTimeInterval kAutoCheckForcedFloorSeconds = 5;
static const NSTimeInterval kAutoCheckManualFloorSeconds = 120;
static const NSTimeInterval kAutoCheckAutomaticFloorSeconds = 60;

NSArray<NSNumber *> *LCUpdaterAutoCheckIntervalChoices(void) {
    return @[@(1 * 60 * 60), @(3 * 60 * 60), @(6 * 60 * 60),
             @(12 * 60 * 60), @(24 * 60 * 60),
             @(LCUpdaterAutoCheckManualInterval)];
}

NSTimeInterval LCUpdaterAutoCheckIntervalFromStoredValue(id stored) {
    if ([stored isKindOfClass:[NSNumber class]]) {
        NSTimeInterval value = [(NSNumber *)stored doubleValue];
        for (NSNumber *choice in LCUpdaterAutoCheckIntervalChoices()) {
            if (value == choice.doubleValue) {
                return value;
            }
        }
    }
    return LCUpdaterAutoCheckDefaultInterval;
}

BOOL LCUpdaterAutoCheckIsDue(NSTimeInterval interval,
                             NSDate *lastCheck,
                             NSDate *now) {
    if (interval == LCUpdaterAutoCheckManualInterval) {
        return NO;
    }
    if (!lastCheck) {
        return YES;
    }
    NSTimeInterval elapsed = [now timeIntervalSinceDate:lastCheck];
    if (elapsed < 0) {
        return YES; // future timestamp: self-heal instead of locking out
    }
    return elapsed >= interval;
}

NSDate *LCUpdaterAutoCheckFailureStampDate(NSTimeInterval interval,
                                           NSDate *now) {
    NSTimeInterval resolved =
        LCUpdaterAutoCheckIntervalFromStoredValue(@(interval));
    if (resolved == LCUpdaterAutoCheckManualInterval) {
        return now;
    }
    NSTimeInterval retryDelay = MIN(15 * 60, resolved);
    return [now dateByAddingTimeInterval:-(resolved - retryDelay)];
}

LCUpdaterAutoCheckAttemptResolution
LCUpdaterAutoCheckResolveAttempt(NSTimeInterval interval,
                                 NSDate *attemptStart,
                                 NSDate *now,
                                 BOOL startedThisProcess) {
    if (!attemptStart) {
        return LCUpdaterAutoCheckAttemptNone;
    }
    if (startedThisProcess) {
        return LCUpdaterAutoCheckAttemptConfirmed;
    }
    NSTimeInterval resolved =
        LCUpdaterAutoCheckIntervalFromStoredValue(@(interval));
    if (resolved == LCUpdaterAutoCheckManualInterval) {
        // No automatic retry exists under manual; the attempt
        // start is the stamp a later interval change sees.
        return LCUpdaterAutoCheckAttemptConfirmed;
    }
    NSTimeInterval age = [now timeIntervalSinceDate:attemptStart];
    if (age < 0) {
        return LCUpdaterAutoCheckAttemptConfirmed;
    }
    // First seen by a new process inside the retry window:
    // the previous process may have died mid-check, so treat
    // it as interrupted (due one retry delay after the
    // attempt start — at most one early re-check if it had
    // in fact just succeeded). Past the window the attempt
    // is assumed to have completed before the process ended:
    // every leg's check is deadline-bounded well inside
    // 15 minutes, and assuming interruption forever would
    // re-check on every relaunch.
    NSTimeInterval retryDelay = MIN(15 * 60, resolved);
    return age < retryDelay
        ? LCUpdaterAutoCheckAttemptInterrupted
        : LCUpdaterAutoCheckAttemptConfirmed;
}

static NSString *LCUpdaterAutoCheckLastCheckKey(LCUpdaterAutoCheckLeg leg) {
    switch (leg) {
        case LCUpdaterAutoCheckLegSelfUpdate:
            return @"LCAppUpdaterLastAutoCheckSelfUpdate";
        case LCUpdaterAutoCheckLegTweaks:
            return @"LCAppUpdaterLastAutoCheckTweaks";
        case LCUpdaterAutoCheckLegApps:
        default:
            return @"LCAppUpdaterLastAutoCheckApps";
    }
}

NSTimeInterval LCUpdaterAutoCheckInterval(void) {
    return LCUpdaterAutoCheckIntervalFromStoredValue(
        LCUpdaterTypedNumber([[NSUserDefaults standardUserDefaults]
            objectForKey:LCUpdaterAutoCheckIntervalDefaultsKey]));
}

void LCUpdaterSetAutoCheckInterval(NSTimeInterval interval) {
    NSTimeInterval normalized =
        LCUpdaterAutoCheckIntervalFromStoredValue(@(interval));
    [[NSUserDefaults standardUserDefaults] setObject:@(normalized)
                                              forKey:LCUpdaterAutoCheckIntervalDefaultsKey];
}

NSDate *LCUpdaterAutoCheckLastCheckDate(LCUpdaterAutoCheckLeg leg) {
    return LCUpdaterTypedDate([[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterAutoCheckLastCheckKey(leg)]);
}

static NSString *LCUpdaterAutoCheckAttemptKey(LCUpdaterAutoCheckLeg leg) {
    return [LCUpdaterAutoCheckLastCheckKey(leg)
        stringByAppendingString:@"Attempt"];
}

/// Legs whose attempt this process started (or already
/// resolved): their marker is not a previous process's
/// leftover. Guarded by the set itself as the lock.
static NSMutableSet<NSNumber *> *LCUpdaterAutoCheckStartedLegs(void) {
    static NSMutableSet<NSNumber *> *legs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        legs = [NSMutableSet set];
    });
    return legs;
}

void LCUpdaterAutoCheckMarkChecked(LCUpdaterAutoCheckLeg leg) {
    NSDate *now = [NSDate date];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // Provisional stamp + attempt marker (see the header):
    // a process death before the completion re-stamp leaves
    // an interrupted attempt, not a full interval of silence.
    [defaults setObject:LCUpdaterAutoCheckFailureStampDate(
                            LCUpdaterAutoCheckInterval(), now)
                 forKey:LCUpdaterAutoCheckLastCheckKey(leg)];
    [defaults setObject:now
                 forKey:LCUpdaterAutoCheckAttemptKey(leg)];
    NSMutableSet<NSNumber *> *started =
        LCUpdaterAutoCheckStartedLegs();
    @synchronized (started) {
        [started addObject:@(leg)];
    }
}

void LCUpdaterAutoCheckMarkFailed(LCUpdaterAutoCheckLeg leg) {
    NSDate *stamp = LCUpdaterAutoCheckFailureStampDate(
        LCUpdaterAutoCheckInterval(), [NSDate date]);
    NSDate *existing = LCUpdaterAutoCheckLastCheckDate(leg);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // The attempt finished (with failure): its marker must
    // not resolve as an interruption in a later process.
    [defaults removeObjectForKey:LCUpdaterAutoCheckAttemptKey(leg)];
    if (existing && [existing compare:stamp] != NSOrderedDescending) {
        return; // already due at or before the retry time
    }
    [defaults setObject:stamp
                 forKey:LCUpdaterAutoCheckLastCheckKey(leg)];
}

BOOL LCUpdaterAutoCheckDueForLeg(LCUpdaterAutoCheckLeg leg) {
    NSTimeInterval interval = LCUpdaterAutoCheckInterval();
    NSDate *now = [NSDate date];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSDate *attemptStart = LCUpdaterTypedDate(
        [defaults objectForKey:LCUpdaterAutoCheckAttemptKey(leg)]);
    NSMutableSet<NSNumber *> *started =
        LCUpdaterAutoCheckStartedLegs();
    BOOL startedThisProcess;
    @synchronized (started) {
        startedThisProcess = [started containsObject:@(leg)];
    }
    switch (LCUpdaterAutoCheckResolveAttempt(
                interval, attemptStart, now, startedThisProcess)) {
        case LCUpdaterAutoCheckAttemptConfirmed:
            if (!startedThisProcess) {
                // A previous process's attempt, assumed
                // completed: settle the stamp at its start
                // and clear the marker once, so later calls
                // (and processes) read a plain last-check.
                [defaults setObject:attemptStart
                             forKey:LCUpdaterAutoCheckLastCheckKey(leg)];
                [defaults removeObjectForKey:
                    LCUpdaterAutoCheckAttemptKey(leg)];
                @synchronized (started) {
                    [started addObject:@(leg)];
                }
            }
            return LCUpdaterAutoCheckIsDue(interval, attemptStart,
                                           now);
        case LCUpdaterAutoCheckAttemptInterrupted: {
            // Died mid-check (or just after): keep the
            // provisional stamp — recomputed under the
            // current interval — so the leg retries one
            // retry delay after the attempt start, and clear
            // the marker so the resolution happens once.
            NSDate *stamp = LCUpdaterAutoCheckFailureStampDate(
                interval, attemptStart);
            [defaults setObject:stamp
                         forKey:LCUpdaterAutoCheckLastCheckKey(leg)];
            [defaults removeObjectForKey:
                LCUpdaterAutoCheckAttemptKey(leg)];
            @synchronized (started) {
                [started addObject:@(leg)];
            }
            return LCUpdaterAutoCheckIsDue(interval, stamp, now);
        }
        case LCUpdaterAutoCheckAttemptNone:
        default:
            return LCUpdaterAutoCheckIsDue(
                interval, LCUpdaterAutoCheckLastCheckDate(leg), now);
    }
}

BOOL LCUpdaterSelfUpdateCheckShouldStart(BOOL forced,
                                         BOOL hasCompletion,
                                         BOOL channelRerun,
                                         NSTimeInterval secondsSinceLastAttempt) {
    if (channelRerun || secondsSinceLastAttempt < 0) {
        return YES;
    }
    if (forced && hasCompletion) {
        return secondsSinceLastAttempt >= kAutoCheckForcedFloorSeconds;
    }
    if (forced) {
        return secondsSinceLastAttempt >= kAutoCheckManualFloorSeconds;
    }
    return secondsSinceLastAttempt >= kAutoCheckAutomaticFloorSeconds;
}
