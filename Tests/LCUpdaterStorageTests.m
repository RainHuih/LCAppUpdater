// LCAppUpdater — host tests for the typed-storage contract
// (A-07): typed reads reject wrong classes, and the
// NSUserDefaults adapter drops non-property-list writes
// instead of letting NSUserDefaults raise.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterPreferenceStorage.h"
#import "LCUpdaterUserDefaultsStorage.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
        // Typed reads: exact class or nil, never coerced.
        CHECK([LCUpdaterTypedString(@"x") isEqualToString:@"x"],
              "typed string kept");
        CHECK(LCUpdaterTypedString(@42) == nil, "typed string rejects number");
        CHECK(LCUpdaterTypedString([NSNull null]) == nil,
              "typed string rejects NSNull");
        CHECK(LCUpdaterTypedString(nil) == nil, "typed string nil");
        CHECK([LCUpdaterTypedNumber(@42) isEqualToNumber:@42],
              "typed number kept");
        CHECK(LCUpdaterTypedNumber(@"42") == nil,
              "typed number rejects string");
        CHECK(LCUpdaterTypedArray(@[]) != nil, "typed array kept");
        CHECK(LCUpdaterTypedArray(@{}) == nil, "typed array rejects dict");
        CHECK(LCUpdaterTypedDictionary(@{}) != nil, "typed dict kept");
        CHECK(LCUpdaterTypedDictionary(@[]) == nil, "typed dict rejects array");
        CHECK(LCUpdaterTypedDate([NSDate date]) != nil, "typed date kept");
        CHECK(LCUpdaterTypedDate(@0) == nil, "typed date rejects number");

        // Adapter write contract against a scratch suite.
        NSString *suite = @"LCUpdaterStorageTests.scratch";
        NSUserDefaults *defaults =
            [[NSUserDefaults alloc] initWithSuiteName:suite];
        [defaults removePersistentDomainForName:suite];
        LCUpdaterUserDefaultsStorage *storage =
            [[LCUpdaterUserDefaultsStorage alloc]
                initWithUserDefaults:defaults];

        [storage setObject:@"v" forKey:@"s"];
        CHECK([[storage objectForKey:@"s"] isEqualToString:@"v"],
              "plist string stored");
        [storage setObject:@{@"a": @[@1, @"x", @{@"b": @YES}]}
                    forKey:@"nested"];
        CHECK([storage objectForKey:@"nested"] != nil,
              "nested plist stored");
        [storage setObject:[NSDate date] forKey:@"d"];
        CHECK([storage objectForKey:@"d"] != nil, "plist date stored");

        // Non-plist writes are dropped, existing value kept.
        [storage setObject:[[NSObject alloc] init] forKey:@"s"];
        CHECK([[storage objectForKey:@"s"] isEqualToString:@"v"],
              "non-plist object dropped");
        [storage setObject:@[[[NSObject alloc] init]] forKey:@"bad"];
        CHECK([storage objectForKey:@"bad"] == nil,
              "nested non-plist dropped");
        [storage setObject:@{@1: @"x"} forKey:@"badkey"];
        CHECK([storage objectForKey:@"badkey"] == nil,
              "non-string dict key dropped");
        [storage setObject:[NSNull null] forKey:@"null"];
        CHECK([storage objectForKey:@"null"] == nil, "NSNull dropped");

        // Cyclic structure hits the depth cap, no hang/crash.
        NSMutableArray *cycle = [NSMutableArray array];
        NSMutableArray *holder = [NSMutableArray arrayWithObject:cycle];
        [cycle addObject:holder];
        [storage setObject:cycle forKey:@"cycle"];
        CHECK([storage objectForKey:@"cycle"] == nil, "cyclic dropped");

        // nil/empty keys are fail-soft, never an exception.
        // Via a variable: the key parameters are nonnull, so a
        // literal nil is a compile error under -Werror.
        NSString *nilKey = nil;
        [storage setObject:@"x" forKey:nilKey];
        [storage setObject:@"x" forKey:@""];
        CHECK([storage objectForKey:nilKey] == nil, "nil key read safe");
        CHECK([storage objectForKey:@""] == nil, "empty key read safe");
        [storage removeObjectForKey:nilKey];

        // nil removes.
        [storage setObject:nil forKey:@"s"];
        CHECK([storage objectForKey:@"s"] == nil, "nil removes key");

        // Typed storage reads over the adapter.
        [storage setObject:@7 forKey:@"n"];
        CHECK([LCUpdaterTypedNumber([storage objectForKey:@"n"])
                  isEqualToNumber:@7],
              "storage number read");
        CHECK(LCUpdaterTypedString([storage objectForKey:@"n"]) == nil,
              "storage string rejects stored number");
        CHECK(LCUpdaterTypedString([(id<LCUpdaterPreferenceStorage>)nil objectForKey:@"n"]) == nil,
              "storage nil adapter safe");

        [defaults removePersistentDomainForName:suite];
        if (failures) {
            NSLog(@"%d failures", failures);
            return 1;
        }
        NSLog(@"all storage tests passed");
        return 0;
    }
}
