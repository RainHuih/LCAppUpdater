// LCAppUpdater — macOS tests for host app-list parsing policy.

#import <Foundation/Foundation.h>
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
        byFolder.containerFolder = @"B";
        failures += LCExpect(
            LCUpdaterHostRecordMatchesInstalled(
                byFolder, nil, @"B.app", nil),
            "match by container folder bare name");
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
