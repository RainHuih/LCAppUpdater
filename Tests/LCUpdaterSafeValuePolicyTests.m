// LCAppUpdater — host tests for defensive JSON value parsing.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <math.h>
#include <stdio.h>
#import "LCUpdaterSafeValuePolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
        // LCSafeString
        CHECK([LCSafeString(@"text") isEqualToString:@"text"],
              "safe string passthrough");
        CHECK([LCSafeString(@42) isEqualToString:@"42"],
              "safe string from number");
        CHECK(LCSafeString(nil) == nil, "safe string nil");
        CHECK(LCSafeString([NSNull null]) == nil, "safe string NSNull");
        CHECK(LCSafeString(@[@"x"]) == nil, "safe string array rejected");
        CHECK(LCSafeString(@{@"k": @"v"}) == nil,
              "safe string dictionary rejected");

        // LCSafeArray / LCSafeDictionary
        CHECK([LCSafeArray(@[@1]) isEqualToArray:@[@1]],
              "safe array passthrough");
        CHECK(LCSafeArray(@"x") == nil, "safe array string rejected");
        CHECK(LCSafeArray(nil) == nil, "safe array nil");
        CHECK([LCSafeDictionary(@{@"k": @1}) isEqualToDictionary:@{@"k": @1}],
              "safe dictionary passthrough");
        CHECK(LCSafeDictionary(@[@1]) == nil,
              "safe dictionary array rejected");
        CHECK(LCSafeDictionary([NSNull null]) == nil,
              "safe dictionary NSNull");

        // LCSafeNumber
        CHECK([LCSafeNumber(@3) isEqualToNumber:@3],
              "safe number passthrough");
        CHECK([LCSafeNumber(@"3.5") isEqualToNumber:@3.5],
              "safe number from string");
        CHECK([LCSafeNumber(@"1e3") isEqualToNumber:@1000],
              "safe number exponent string");
        CHECK(LCSafeNumber(@"3x") == nil, "safe number trailing junk");
        CHECK(LCSafeNumber(@"x3") == nil, "safe number leading junk");
        CHECK(LCSafeNumber(@"") == nil, "safe number empty string");
        CHECK(LCSafeNumber(nil) == nil, "safe number nil");
        CHECK(LCSafeNumber(@[@3]) == nil, "safe number array rejected");
        // Non-finite never passes (route-A r2 m1), from
        // either an NSNumber or a numeric string.
        CHECK(LCSafeNumber(@(INFINITY)) == nil,
              "safe number +inf NSNumber rejected");
        CHECK(LCSafeNumber(@(-INFINITY)) == nil,
              "safe number -inf NSNumber rejected");
        CHECK(LCSafeNumber(@(NAN)) == nil,
              "safe number NaN NSNumber rejected");
        CHECK(LCSafeNumber(@"inf") == nil,
              "safe number inf string rejected");
        CHECK(LCSafeNumber(@"nan") == nil,
              "safe number nan string rejected");
        CHECK(LCSafeNumber(@"1e999") == nil,
              "safe number overflow string rejected");
        CHECK([LCSafeNumber(@"1e308") doubleValue] > 0,
              "safe number huge finite string passes");

        // LCSafeBool whitelist + fallback
        CHECK(LCSafeBool(@YES, NO) == YES, "safe bool number true");
        CHECK(LCSafeBool(@0, YES) == NO, "safe bool number false");
        CHECK(LCSafeBool(@"true", NO) == YES, "safe bool string true");
        CHECK(LCSafeBool(@"0", YES) == NO, "safe bool string zero");
        CHECK(LCSafeBool(@[@"x"], YES) == YES,
              "safe bool array yields fallback true");
        CHECK(LCSafeBool(@{@"k": @1}, NO) == NO,
              "safe bool dictionary yields fallback false");
        CHECK(LCSafeBool([NSNull null], YES) == YES,
              "safe bool NSNull yields fallback");
        CHECK(LCSafeBool(nil, NO) == NO, "safe bool nil yields fallback");

        // LCSafeDate
        NSDate *epoch = [NSDate dateWithTimeIntervalSince1970:0];
        CHECK([LCSafeDate(epoch) isEqualToDate:epoch],
              "safe date passthrough");
        CHECK(LCSafeDate(@"2026-12-22T10:00:00Z") != nil,
              "safe date ISO8601");
        CHECK(LCSafeDate(@"2026-12-22T10:00:00.500Z") != nil,
              "safe date ISO8601 fractional");
        CHECK(LCSafeDate(@"2026-12-22") != nil, "safe date yyyy-MM-dd");
        CHECK(LCSafeDate(@"not a date") == nil, "safe date garbage");
        CHECK(LCSafeDate(@"") == nil, "safe date empty");
        CHECK(LCSafeDate(nil) == nil, "safe date nil");
        CHECK(LCSafeDate(@2026) == nil, "safe date bare number rejected");

        // LCSafeURL
        CHECK([LCSafeURL(@"https://example.com/a.ipa", nil).absoluteString
                  isEqualToString:@"https://example.com/a.ipa"],
              "safe url absolute");
        CHECK([LCSafeURL(@"  https://example.com/a.ipa \n", nil)
                  .absoluteString
                  isEqualToString:@"https://example.com/a.ipa"],
              "safe url trimmed");
        CHECK([LCSafeURL(@"https://example.com/my icon.png", nil)
                  .absoluteString
                  isEqualToString:@"https://example.com/my%20icon.png"],
              "safe url spaces encoded");
        CHECK(LCSafeURL(@"relative/path.ipa", nil) == nil,
              "safe url relative without base");
        NSURL *base = [NSURL URLWithString:@"https://example.com/dir/"];
        CHECK([LCSafeURL(@"path.ipa", base).absoluteString
                  isEqualToString:@"https://example.com/dir/path.ipa"],
              "safe url relative with base");
        CHECK(LCSafeURL(@"", nil) == nil, "safe url empty");
        CHECK(LCSafeURL(@"   ", nil) == nil, "safe url whitespace only");
        CHECK(LCSafeURL(nil, base) == nil, "safe url nil");
        CHECK(LCSafeURL(@42, nil) == nil,
              "safe url number without scheme or base");
        CHECK(LCSafeURL(@[@"https://example.com"], nil) == nil,
              "safe url array rejected");

        // LCTrimmedBundleIdentifier
        CHECK([LCTrimmedBundleIdentifier(@" com.example.app ")
                  isEqualToString:@"com.example.app"],
              "trimmed bundle padded");
        CHECK([LCTrimmedBundleIdentifier(@"   ") isEqualToString:@""],
              "trimmed bundle whitespace only");
        CHECK(LCTrimmedBundleIdentifier(nil) == nil,
              "trimmed bundle nil stays nil");
        CHECK(LCTrimmedBundleIdentifier((NSString *)@42) == nil,
              "trimmed bundle non-string rejected");

        if (failures) {
            NSLog(@"%d safe value policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"Safe value policy tests passed");
        return 0;
    }
}
