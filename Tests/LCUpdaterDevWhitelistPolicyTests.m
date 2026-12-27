// LCAppUpdater — macOS tests for Dev whitelist policy.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterDevWhitelistPolicy.h"

static int LCExpect(BOOL condition, const char *name) {
    if (condition) {
        printf("PASS: %s\n", name);
        return 0;
    }
    fprintf(stderr, "FAIL: %s\n", name);
    return 1;
}

static NSData *LCData(NSString *json) {
    return [json dataUsingEncoding:NSUTF8StringEncoding];
}

int main(void) {
    @autoreleasepool {
        int failures = 0;

        NSSet *users = LCUpdaterDevWhitelistUsersFromData(
            LCData(@"{ \"users\": [\"RainHuih\", \" alice-1 \"] }"));
        failures += LCExpect(users.count == 2, "parse two users");
        failures += LCExpect(
            LCUpdaterDevWhitelistContains(users, @"RAINHUIH"),
            "contains case-insensitive");
        failures += LCExpect(
            !LCUpdaterDevWhitelistContains(users, @"mallory"),
            "contains rejects stranger");
        failures += LCExpect(
            !LCUpdaterDevWhitelistContains(users, nil),
            "contains nil account");
        failures += LCExpect(
            !LCUpdaterDevWhitelistContains(nil, @"rainhuih"),
            "contains nil set");

        failures += LCExpect(
            LCUpdaterDevWhitelistUsersFromData(nil) == nil,
            "nil data invalid");
        failures += LCExpect(
            LCUpdaterDevWhitelistUsersFromData(LCData(@"[]")) == nil,
            "bare array invalid");
        failures += LCExpect(
            LCUpdaterDevWhitelistUsersFromData(
                LCData(@"{ \"users\": \"rainhuih\" }")) == nil,
            "users not array invalid");
        failures += LCExpect(
            LCUpdaterDevWhitelistUsersFromData(
                LCData(@"{ \"users\": [\"bad name!\", 42] }")) == nil,
            "all-invalid entries garbage");
        NSSet *empty = LCUpdaterDevWhitelistUsersFromData(
            LCData(@"{ \"users\": [] }"));
        failures += LCExpect(empty != nil && empty.count == 0,
                             "empty list is revoke-all");
        NSSet *mixed = LCUpdaterDevWhitelistUsersFromData(
            LCData(@"{ \"users\": [\"ok-user\", \"-bad\", \"bad-\","
                    " \"a--b\", 7] }"));
        failures += LCExpect(mixed.count == 1 &&
                                 [mixed containsObject:@"ok-user"],
                             "invalid entries dropped");

        NSDate *now = [NSDate date];
        failures += LCExpect(
            LCUpdaterDevWhitelistFetchDue(nil, nil, now),
            "fetch due never fetched");
        failures += LCExpect(
            !LCUpdaterDevWhitelistFetchDue(now, now, now),
            "fetch not due fresh");
        failures += LCExpect(
            LCUpdaterDevWhitelistFetchDue(
                [now dateByAddingTimeInterval:-7 * 3600],
                [now dateByAddingTimeInterval:-7 * 3600], now),
            "fetch due past TTL");
        failures += LCExpect(
            !LCUpdaterDevWhitelistFetchDue(
                nil, [now dateByAddingTimeInterval:-60], now),
            "fetch throttled after failed attempt");
        failures += LCExpect(
            LCUpdaterDevWhitelistFetchDue(
                [now dateByAddingTimeInterval:3600], nil, now),
            "fetch due future timestamp");
        failures += LCExpect(
            !LCUpdaterDevWhitelistFetchDue(
                [now dateByAddingTimeInterval:-7 * 3600],
                [now dateByAddingTimeInterval:-60], now),
            "stale cache throttled after failed retry");

        failures += LCExpect(
            LCUpdaterDevRowVisible(YES, NO, nil, nil),
            "row visible dev already on");
        failures += LCExpect(
            !LCUpdaterDevRowVisible(NO, NO, @"rainhuih", users),
            "row hidden without token");
        failures += LCExpect(
            LCUpdaterDevRowVisible(NO, YES, @"alice-1", users),
            "row visible whitelisted");
        failures += LCExpect(
            !LCUpdaterDevRowVisible(NO, YES, @"mallory", users),
            "row hidden stranger");
        failures += LCExpect(
            LCUpdaterDevRowVisible(NO, YES, @"RainHuih", nil),
            "owner fallback no list");
        failures += LCExpect(
            !LCUpdaterDevRowVisible(NO, YES, @"alice-1", nil),
            "no fallback for non-owner");
        failures += LCExpect(
            !LCUpdaterDevRowVisible(NO, YES, @"rainhuih", empty),
            "fetched empty list governs");

        if (failures) {
            fprintf(stderr, "%d failures\n", failures);
            return 1;
        }
        printf("all pass\n");
        return 0;
    }
}
