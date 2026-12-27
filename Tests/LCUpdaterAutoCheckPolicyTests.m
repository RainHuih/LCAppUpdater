// LCAppUpdater — macOS tests for the auto-check interval policy.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterAutoCheckPolicy.h"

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

int main(void) {
    @autoreleasepool {
        int failures = 0;
        NSDate *now = [NSDate dateWithTimeIntervalSinceReferenceDate:1000000];

        // Choices are exactly 1/3/6/12/24h + manual, in order.
        NSArray<NSNumber *> *choices = LCUpdaterAutoCheckIntervalChoices();
        failures += LCExpect(choices.count == 6 &&
                             choices[0].doubleValue == 3600 &&
                             choices[1].doubleValue == 10800 &&
                             choices[2].doubleValue == 21600 &&
                             choices[3].doubleValue == 43200 &&
                             choices[4].doubleValue == 86400 &&
                             choices[5].doubleValue == LCUpdaterAutoCheckManualInterval,
                             @"choices are 1/3/6/12/24h + manual");

        // Stored-value resolution: valid choices pass through,
        // anything else (missing, wrong type, 0, arbitrary) defaults.
        failures += LCExpect(LCUpdaterAutoCheckIntervalFromStoredValue(@(21600)) == 21600,
                             @"stored 6h resolves to 6h");
        failures += LCExpect(LCUpdaterAutoCheckIntervalFromStoredValue(@(-1)) ==
                                 LCUpdaterAutoCheckManualInterval,
                             @"stored -1 resolves to manual");
        failures += LCExpect(LCUpdaterAutoCheckIntervalFromStoredValue(nil) ==
                                 LCUpdaterAutoCheckDefaultInterval,
                             @"missing value defaults to 1h");
        failures += LCExpect(LCUpdaterAutoCheckIntervalFromStoredValue(@"6") ==
                                 LCUpdaterAutoCheckDefaultInterval,
                             @"wrong type defaults to 1h");
        failures += LCExpect(LCUpdaterAutoCheckIntervalFromStoredValue(@(0)) ==
                                 LCUpdaterAutoCheckDefaultInterval,
                             @"0 defaults to 1h (not always-refresh)");
        failures += LCExpect(LCUpdaterAutoCheckIntervalFromStoredValue(@(7200)) ==
                                 LCUpdaterAutoCheckDefaultInterval,
                             @"non-choice 2h defaults to 1h");

        // Due decision.
        failures += LCExpect(!LCUpdaterAutoCheckIsDue(LCUpdaterAutoCheckManualInterval, nil, now),
                             @"manual is never due, even if never checked");
        failures += LCExpect(!LCUpdaterAutoCheckIsDue(LCUpdaterAutoCheckManualInterval,
                                                      [now dateByAddingTimeInterval:-999999], now),
                             @"manual is never due, however old the last check");
        failures += LCExpect(LCUpdaterAutoCheckIsDue(3600, nil, now),
                             @"never checked is due");
        failures += LCExpect(!LCUpdaterAutoCheckIsDue(3600,
                                                      [now dateByAddingTimeInterval:-3599], now),
                             @"inside the interval is not due");
        failures += LCExpect(LCUpdaterAutoCheckIsDue(3600,
                                                     [now dateByAddingTimeInterval:-3600], now),
                             @"exactly at the interval is due");
        failures += LCExpect(LCUpdaterAutoCheckIsDue(86400,
                                                     [now dateByAddingTimeInterval:-90000], now),
                             @"past 24h is due");
        failures += LCExpect(!LCUpdaterAutoCheckIsDue(86400,
                                                      [now dateByAddingTimeInterval:-43200], now),
                             @"12h into a 24h interval is not due");
        failures += LCExpect(LCUpdaterAutoCheckIsDue(3600,
                                                     [now dateByAddingTimeInterval:3600], now),
                             @"future last-check (clock skew) is due, not locked out");

        // Failure stamp: due again after the 15-minute retry delay,
        // not a full interval later; manual never schedules a retry.
        NSDate *failed24 = LCUpdaterAutoCheckFailureStampDate(86400, now);
        failures += LCExpect(!LCUpdaterAutoCheckIsDue(
                                 86400, failed24,
                                 [now dateByAddingTimeInterval:899]),
                             @"failed 24h check is not due before the retry delay");
        failures += LCExpect(LCUpdaterAutoCheckIsDue(
                                 86400, failed24,
                                 [now dateByAddingTimeInterval:900]),
                             @"failed 24h check is due after the retry delay");
        NSDate *failed1 = LCUpdaterAutoCheckFailureStampDate(3600, now);
        failures += LCExpect(LCUpdaterAutoCheckIsDue(
                                 3600, failed1,
                                 [now dateByAddingTimeInterval:900]),
                             @"failed 1h check is due after the retry delay");
        failures += LCExpect([LCUpdaterAutoCheckFailureStampDate(
                                  LCUpdaterAutoCheckManualInterval, now)
                                 isEqualToDate:now],
                             @"manual failure stamp is now (no auto retry)");

        // Self-update network-attempt floor (beta.8 per-second
        // check/log spam): no trigger path starts back-to-back.
        failures += LCExpect(LCUpdaterSelfUpdateCheckShouldStart(YES, NO, NO, -1),
                             @"first self-update check starts");
        failures += LCExpect(!LCUpdaterSelfUpdateCheckShouldStart(YES, NO, NO, 1),
                             @"forced fire-and-forget check throttled at 1s");
        failures += LCExpect(!LCUpdaterSelfUpdateCheckShouldStart(YES, NO, NO, 119),
                             @"forced fire-and-forget check throttled before 120s");
        failures += LCExpect(LCUpdaterSelfUpdateCheckShouldStart(YES, NO, NO, 120),
                             @"forced fire-and-forget check allowed at 120s");
        failures += LCExpect(!LCUpdaterSelfUpdateCheckShouldStart(YES, YES, NO, 1),
                             @"manual check throttled at 1s");
        failures += LCExpect(LCUpdaterSelfUpdateCheckShouldStart(YES, YES, NO, 5),
                             @"manual check allowed at 5s");
        failures += LCExpect(!LCUpdaterSelfUpdateCheckShouldStart(NO, YES, NO, 30),
                             @"automatic check throttled before 60s floor");
        failures += LCExpect(LCUpdaterSelfUpdateCheckShouldStart(NO, YES, NO, 60),
                             @"automatic check allowed at 60s floor");
        failures += LCExpect(LCUpdaterSelfUpdateCheckShouldStart(YES, NO, YES, 1),
                             @"channel-flip re-run always starts");

        // Unconfirmed attempt resolution: a previous process's
        // attempt inside the retry window is interrupted
        // (retry after the delay, not a full interval), past
        // it counts as completed, and this process's own
        // attempt always counts as checked at its start.
        failures += LCExpect(
            LCUpdaterAutoCheckResolveAttempt(
                86400, [now dateByAddingTimeInterval:-60], now, NO) ==
                LCUpdaterAutoCheckAttemptInterrupted,
            @"previous-process attempt inside retry window interrupted");
        failures += LCExpect(
            LCUpdaterAutoCheckResolveAttempt(
                86400, [now dateByAddingTimeInterval:-899], now, NO) ==
                LCUpdaterAutoCheckAttemptInterrupted,
            @"attempt at 899s still interrupted");
        failures += LCExpect(
            LCUpdaterAutoCheckResolveAttempt(
                86400, [now dateByAddingTimeInterval:-900], now, NO) ==
                LCUpdaterAutoCheckAttemptConfirmed,
            @"attempt past retry window counts completed");
        failures += LCExpect(
            LCUpdaterAutoCheckResolveAttempt(
                86400, [now dateByAddingTimeInterval:-60], now, YES) ==
                LCUpdaterAutoCheckAttemptConfirmed,
            @"own-process attempt counts checked");
        failures += LCExpect(
            LCUpdaterAutoCheckResolveAttempt(86400, nil, now, NO) ==
                LCUpdaterAutoCheckAttemptNone,
            @"no attempt marker resolves none");
        failures += LCExpect(
            LCUpdaterAutoCheckResolveAttempt(
                LCUpdaterAutoCheckManualInterval,
                [now dateByAddingTimeInterval:-60], now, NO) ==
                LCUpdaterAutoCheckAttemptConfirmed,
            @"manual attempt counts checked, no auto retry");
        failures += LCExpect(
            LCUpdaterAutoCheckResolveAttempt(
                86400, [now dateByAddingTimeInterval:60], now, NO) ==
                LCUpdaterAutoCheckAttemptConfirmed,
            @"future attempt (clock skew) counts checked");

        if (failures) {
            fprintf(stderr, "%d failure(s)\n", failures);
            return 1;
        }
        printf("All auto-check policy tests passed.\n");
        return 0;
    }
}
