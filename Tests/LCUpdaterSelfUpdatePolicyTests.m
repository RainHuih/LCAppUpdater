// LCAppUpdater — host tests for pure self-update decisions.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterSelfUpdatePolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
        // IsNewer
        CHECK(!LCUpdaterSelfUpdateVersionIsNewer(@"1.5.24", nil),
              "newer nil candidate");
        CHECK(!LCUpdaterSelfUpdateVersionIsNewer(@"1.5.24", @""),
              "newer empty candidate");
        CHECK(LCUpdaterSelfUpdateVersionIsNewer(nil, @"1.5.25"),
              "newer unknown installed");
        CHECK(LCUpdaterSelfUpdateVersionIsNewer(@"", @"1.5.25"),
              "newer empty installed");
        CHECK(!LCUpdaterSelfUpdateVersionIsNewer(@"1.5.25", @"1.5.25"),
              "newer equal is not newer");
        CHECK(!LCUpdaterSelfUpdateVersionIsNewer(@"1.5.25", @"v1.5.25"),
              "newer v-prefixed equal is not newer");
        CHECK(LCUpdaterSelfUpdateVersionIsNewer(@"1.5.24", @"1.5.25"),
              "newer patch bump");
        CHECK(!LCUpdaterSelfUpdateVersionIsNewer(@"1.5.25", @"1.5.24"),
              "newer downgrade is not newer");
        CHECK(LCUpdaterSelfUpdateVersionIsNewer(@"1.5.25-beta.31",
                                                @"1.5.25-beta.32"),
              "newer beta bump");
        CHECK(LCUpdaterSelfUpdateVersionIsNewer(@"1.5.25-beta.32",
                                                @"1.5.25"),
              "newer release over its beta");
        CHECK(!LCUpdaterSelfUpdateVersionIsNewer(@"1.5.25",
                                                 @"1.5.25-beta.32"),
              "newer beta under its release");

        // VersionFromTag
        CHECK([LCUpdaterSelfUpdateVersionFromTag(@"v1.5.25")
                  isEqualToString:@"1.5.25"], "tag v stripped");
        CHECK([LCUpdaterSelfUpdateVersionFromTag(@"V1.5.25")
                  isEqualToString:@"1.5.25"], "tag V stripped");
        CHECK([LCUpdaterSelfUpdateVersionFromTag(@"1.5.25")
                  isEqualToString:@"1.5.25"], "tag bare kept");
        CHECK([LCUpdaterSelfUpdateVersionFromTag(nil) isEqualToString:@""],
              "tag nil empty");
        CHECK([LCUpdaterSelfUpdateVersionFromTag(@[@"v1"])
                  isEqualToString:@""], "tag array empty");
        CHECK([LCUpdaterSelfUpdateVersionFromTag(@"v") isEqualToString:@""],
              "tag lone v empty");
        CHECK([LCUpdaterSelfUpdateVersionFromTag(@"version1")
                  isEqualToString:@"ersion1"],
              "tag leading v always stripped");

        // IsSHA256HexString
        NSString *hex64 =
            @"82424a14273fdfbab17caf67b417e469b17c2173fa547e45acbe1ee6b51691d1";
        CHECK(LCUpdaterIsSHA256HexString(hex64), "sha256 hex valid");
        CHECK(LCUpdaterIsSHA256HexString([hex64 uppercaseString]),
              "sha256 hex uppercase valid");
        CHECK(!LCUpdaterIsSHA256HexString(
                  [hex64 substringToIndex:63]), "sha256 hex 63 rejected");
        CHECK(!LCUpdaterIsSHA256HexString(
                  [hex64 stringByAppendingString:@"0"]),
              "sha256 hex 65 rejected");
        CHECK(!LCUpdaterIsSHA256HexString(
                  [@"g" stringByAppendingString:
                      [hex64 substringFromIndex:1]]),
              "sha256 hex non-hex rejected");
        CHECK(!LCUpdaterIsSHA256HexString(nil), "sha256 hex nil");
        CHECK(!LCUpdaterIsSHA256HexString(@""), "sha256 hex empty");

        // AssetSHA256FromDigest
        CHECK([LCUpdaterAssetSHA256FromDigest(
                   [@"sha256:" stringByAppendingString:hex64])
                  isEqualToString:hex64], "digest hex extracted");
        CHECK([LCUpdaterAssetSHA256FromDigest(@"sha256:abc")
                  isEqualToString:@"abc"],
              "digest extraction does not validate hex");
        CHECK([LCUpdaterAssetSHA256FromDigest(@"sha256:")
                  isEqualToString:@""], "digest empty hex extracted");
        CHECK(LCUpdaterAssetSHA256FromDigest(@"md5:abc") == nil,
              "digest other algorithm rejected");
        CHECK(LCUpdaterAssetSHA256FromDigest(@"SHA256:abc") == nil,
              "digest prefix case sensitive");
        CHECK(LCUpdaterAssetSHA256FromDigest(nil) == nil, "digest nil");
        CHECK(LCUpdaterAssetSHA256FromDigest(@42) == nil,
              "digest number rejected");

        if (failures) {
            NSLog(@"%d self-update policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"Self-update policy tests passed");
        return 0;
    }
}
