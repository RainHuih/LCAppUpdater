// LCAppUpdater — host tests for token consent gate decisions.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterTokenPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
        // Trimmed value
        CHECK([LCUpdaterTokenTrimmedValue(@"  abc123 \n")
                  isEqualToString:@"abc123"], "token trimmed");
        CHECK([LCUpdaterTokenTrimmedValue(@"abc123")
                  isEqualToString:@"abc123"], "token unpadded kept");
        CHECK(LCUpdaterTokenTrimmedValue(@"") == nil, "token empty nil");
        CHECK(LCUpdaterTokenTrimmedValue(@"  \n ") == nil,
              "token whitespace only nil");
        CHECK(LCUpdaterTokenTrimmedValue(nil) == nil, "token nil");
        CHECK(LCUpdaterTokenTrimmedValue(@42) == nil,
              "token number rejected");
        CHECK(LCUpdaterTokenTrimmedValue(@[@"abc"]) == nil,
              "token array rejected");

        // Consent gate truth table
        CHECK(LCUpdaterTokenWriteDecision(YES, NO) ==
                  LCUpdaterTokenWriteActionKeychain,
              "gate keychain success without consent");
        CHECK(LCUpdaterTokenWriteDecision(YES, YES) ==
                  LCUpdaterTokenWriteActionKeychain,
              "gate keychain success with consent");
        CHECK(LCUpdaterTokenWriteDecision(NO, YES) ==
                  LCUpdaterTokenWriteActionPlaintextConsented,
              "gate keychain failure with consent saves plaintext");
        CHECK(LCUpdaterTokenWriteDecision(NO, NO) ==
                  LCUpdaterTokenWriteActionNeedsPlaintextConsent,
              "gate keychain failure without consent saves nothing");

        // Clear retryable: a failed Keychain delete keeps
        // the cache retryable so the next read retries the
        // delete in-process; success caches definitively.
        CHECK(LCUpdaterTokenClearCacheRetryable(NO),
              "clear delete failure stays retryable");
        CHECK(!LCUpdaterTokenClearCacheRetryable(YES),
              "clear delete success caches");

        if (failures) {
            NSLog(@"%d token policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"Token policy tests passed");
        return 0;
    }
}
