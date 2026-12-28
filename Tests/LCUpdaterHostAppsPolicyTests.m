// LCAppUpdater — macOS tests for host app-list parsing policy.

#import <Foundation/Foundation.h>
#include <math.h>
#include <stdio.h>
#import "LCUpdaterHostAppsPolicy.h"

static int LCExpect(BOOL condition, const char *name) {
    if (condition) {
        printf("PASS: %s\n", name);
        return 0;
    }
    fprintf(stderr, "FAIL: %s\n", name);
    return 1;
}

/// Stand-in for the host's LCAppModel (object shape).
@interface LCFakeHostApp : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *containerFolderName;
@property (nonatomic, assign) BOOL isHidden;
@end

/// Host model exposing hidden as a plain int.
@interface LCIntHiddenHostApp : NSObject
@property (nonatomic, copy) NSString *bundleIdentifier;
@property (nonatomic, assign) int hidden;
@end
@implementation LCIntHiddenHostApp
@end
@implementation LCFakeHostApp
@end

/// Getter that throws: parsing must survive it.
@interface LCThrowingHostApp : NSObject
@end
@implementation LCThrowingHostApp
- (NSString *)bundleIdentifier {
    [NSException raise:@"boom" format:@"boom"];
    return nil;
}
- (NSString *)bundlePath {
    return @"/tmp/Applications/Boom.app";
}
@end

int main(void) {
    @autoreleasepool {
        int failures = 0;

        // Non-array / nil values parse to empty, never throw.
        failures += LCExpect(
            LCUpdaterHostAppRecordsFromValue(nil, NO, nil).count == 0,
            "nil value empty");
        failures += LCExpect(
            LCUpdaterHostAppRecordsFromValue(@"nope", NO, nil).count == 0,
            "string value empty");
        failures += LCExpect(
            LCUpdaterHostAppRecordsFromValue(@{}, NO, nil).count == 0,
            "dict value empty");

        // Dictionary elements with mixed aliases.
        NSMutableDictionary *stats = [NSMutableDictionary dictionary];
        NSArray *records = LCUpdaterHostAppRecordsFromValue(@[
            @{@"bundleId": @"com.example.a", @"name": @"A",
              @"containerFolder": @"UUID-1", @"version": @"1.2"},
            @{@"CFBundleIdentifier": @"com.example.b",
              @"url": [NSURL fileURLWithPath:
                          @"/tmp/Applications/B.app"],
              @"isHidden": @YES},
            @{@"unrelated": @"x"},
            @"junk",
            @42,
        ], NO, stats);
        failures += LCExpect(records.count == 2, "dict elements parsed");
        failures += LCExpect(
            [stats[@"skipped"] integerValue] == 3, "junk skipped counted");
        LCUpdaterHostAppRecord *a = records.firstObject;
        failures += LCExpect(
            [a.bundleIdentifier isEqualToString:@"com.example.a"] &&
            [a.containerFolder isEqualToString:@"UUID-1"] &&
            !a.hidden && !a.hasHiddenValue,
            "dict aliases + default hidden");
        LCUpdaterHostAppRecord *b = records.lastObject;
        failures += LCExpect(
            [b.bundlePath isEqualToString:@"/tmp/Applications/B.app"] &&
            b.hidden && b.hasHiddenValue,
            "url path + explicit hidden");

        // hiddenApps default marks records hidden.
        NSArray *hidden = LCUpdaterHostAppRecordsFromValue(
            @[@{@"bundleIdentifier": @"com.example.c"}], YES, nil);
        failures += LCExpect(
            hidden.count == 1 &&
            [(LCUpdaterHostAppRecord *)hidden.firstObject hidden],
            "hiddenApps default hidden");

        // Model-object elements.
        LCFakeHostApp *model = [[LCFakeHostApp alloc] init];
        model.bundleIdentifier = @"com.example.d";
        model.name = @"D";
        model.containerFolderName = @"D.app";
        model.isHidden = YES;
        NSArray *models = LCUpdaterHostAppRecordsFromValue(
            @[model], NO, nil);
        failures += LCExpect(
            models.count == 1 &&
            [[(LCUpdaterHostAppRecord *)models.firstObject
                displayName] isEqualToString:@"D"] &&
            [(LCUpdaterHostAppRecord *)models.firstObject hidden],
            "model object parsed");

        // Throwing getter does not crash; other fields still read.
        NSArray *throwing = LCUpdaterHostAppRecordsFromValue(
            @[[[LCThrowingHostApp alloc] init]], NO, nil);
        failures += LCExpect(
            throwing.count == 1 &&
            [(LCUpdaterHostAppRecord *)throwing.firstObject
                bundlePath] != nil,
            "throwing getter survived");

        // Relative bundle paths are rejected as identity.
        NSArray *relative = LCUpdaterHostAppRecordsFromValue(
            @[@{@"path": @"Applications/E.app"}], NO, nil);
        failures += LCExpect(relative.count == 0,
                             "relative path rejected");

        // Strict matching: path and container folder, not bundle id.
        LCUpdaterHostAppRecord *byPath =
            [[LCUpdaterHostAppRecord alloc] init];
        byPath.bundlePath = @"/tmp/Applications/B.app/";
        failures += LCExpect(
            LCUpdaterHostRecordMatchesInstalled(
                byPath, @"com.other", @"B.app",
                @"/tmp/Applications/B.app"),
            "match by standardized path");
        LCUpdaterHostAppRecord *byFolder =
            [[LCUpdaterHostAppRecord alloc] init];
        byFolder.containerFolder = @"B.app";
        // Exact container name alone is clone-ambiguous
        // (private/shared clones share it): without a
        // corroborating bundle identifier it must not
        // claim the first clone.
        failures += LCExpect(
            !LCUpdaterHostRecordMatchesInstalled(
                byFolder, nil, @"B.app", nil),
            "exact container name alone does not match");
        byFolder.bundleIdentifier = @"com.example.b";
        failures += LCExpect(
            LCUpdaterHostRecordMatchesInstalled(
                byFolder, @"com.example.b", @"B.app", nil),
            "exact container name with bundle id matches");
        byFolder.bundleIdentifier = nil;
        // Bare container name alone is clone-ambiguous: it
        // needs a corroborating bundle identifier.
        byFolder.containerFolder = @"B";
        failures += LCExpect(
            !LCUpdaterHostRecordMatchesInstalled(
                byFolder, nil, @"B.app", nil),
            "bare container name alone does not match");
        byFolder.bundleIdentifier = @"com.example.b";
        failures += LCExpect(
            LCUpdaterHostRecordMatchesInstalled(
                byFolder, @"com.example.b", @"B.app", nil),
            "bare container name with bundle id matches");
        failures += LCExpect(
            !LCUpdaterHostRecordMatchesInstalled(
                byFolder, @"com.example.other", @"B.app", nil),
            "differing bundle id never matches");
        // Known-but-different bundle paths are different
        // clones; container name must not override.
        LCUpdaterHostAppRecord *clone =
            [[LCUpdaterHostAppRecord alloc] init];
        clone.bundleIdentifier = @"com.example.b";
        clone.containerFolder = @"B.app";
        clone.bundlePath = @"/tmp/Shared/B.app";
        failures += LCExpect(
            !LCUpdaterHostRecordMatchesInstalled(
                clone, @"com.example.b", @"B.app",
                @"/tmp/Private/B.app"),
            "different bundle path is a different clone");
        clone.bundlePath = @"/private/var/Applications/B.app";
        failures += LCExpect(
            LCUpdaterHostRecordMatchesInstalled(
                clone, @"com.example.b", @"B.app",
                @"/var/Applications/B.app"),
            "private-var path spelling matches");
        // int-typed hidden getter is read, not defaulted.
        LCIntHiddenHostApp *intHidden =
            [[LCIntHiddenHostApp alloc] init];
        intHidden.bundleIdentifier = @"com.example.int";
        intHidden.hidden = 1;
        NSArray *intRecords = LCUpdaterHostAppRecordsFromValue(
            @[intHidden], NO, nil);
        failures += LCExpect(
            intRecords.count == 1 &&
            [(LCUpdaterHostAppRecord *)intRecords.firstObject hidden] &&
            [(LCUpdaterHostAppRecord *)intRecords.firstObject
                hasHiddenValue],
            "int hidden getter parsed");
        // NaN hidden is not a flag: defaults, not hidden.
        NSArray *nanRecords = LCUpdaterHostAppRecordsFromValue(
            @[@{@"bundleIdentifier": @"com.example.nan",
                @"isHidden": @(NAN)}], NO, nil);
        failures += LCExpect(
            nanRecords.count == 1 &&
            ![(LCUpdaterHostAppRecord *)nanRecords.firstObject hidden] &&
            ![(LCUpdaterHostAppRecord *)nanRecords.firstObject
                hasHiddenValue],
            "NaN hidden defaults");
        // Truncation past 2000 is counted in stats.
        NSMutableArray *many = [NSMutableArray array];
        for (NSUInteger i = 0; i < 2001; i++) {
            [many addObject:@{@"bundleIdentifier":
                [NSString stringWithFormat:@"com.example.%lu",
                    (unsigned long)i]}];
        }
        NSMutableDictionary *manyStats =
            [NSMutableDictionary dictionary];
        NSArray *manyRecords = LCUpdaterHostAppRecordsFromValue(
            many, NO, manyStats);
        failures += LCExpect(
            manyRecords.count == 2000 &&
            [manyStats[@"truncated"] integerValue] == 1 &&
            [manyStats[@"count"] integerValue] == 2001,
            "truncation counted in stats");
        LCUpdaterHostAppRecord *byBundleOnly =
            [[LCUpdaterHostAppRecord alloc] init];
        byBundleOnly.bundleIdentifier = @"com.example.b";
        failures += LCExpect(
            !LCUpdaterHostRecordMatchesInstalled(
                byBundleOnly, @"com.example.b", @"B.app",
                @"/tmp/Applications/B.app"),
            "bundle-id-only is not strict match");

        if (failures) {
            fprintf(stderr, "%d failures\n", failures);
            return 1;
        }
        printf("all host-apps policy tests passed\n");
        return 0;
    }
}
