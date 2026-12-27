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

        // Redirect origin confinement
        CHECK(LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"http://192.168.1.5:8080/a.dylib"],
                  [NSURL URLWithString:@"http://192.168.1.5:8080/b.dylib"]),
              "http local same host/port redirect allowed");
        CHECK(!LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"http://192.168.1.5/a.dylib"],
                  [NSURL URLWithString:@"https://evil.example/a.dylib"]),
              "http local cross-host https redirect refused");
        CHECK(!LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"http://nas.local/a.dylib"],
                  [NSURL URLWithString:@"http://192.168.1.9/a.dylib"]),
              "http local cross-host http redirect refused");
        CHECK(LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"http://nas.local/a.dylib"],
                  [NSURL URLWithString:@"https://nas.local/a.dylib"]),
              "http same-host https upgrade allowed");
        CHECK(!LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"http://nas.local:8080/a.dylib"],
                  [NSURL URLWithString:@"http://nas.local:9090/a.dylib"]),
              "http same-host port change refused");
        CHECK(LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"https://api.github.com/repos/o/r/releases/assets/1"],
                  [NSURL URLWithString:@"https://objects.githubusercontent.com/x?sig=y"]),
              "github api to asset host allowed");
        CHECK(!LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"https://api.github.com/repos/o/r"],
                  [NSURL URLWithString:@"https://evil.example/x"]),
              "github api off-github refused");
        CHECK(!LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"https://api.github.com/repos/o/r"],
                  [NSURL URLWithString:@"https://api.github.com.evil.example/x"]),
              "github lookalike refused");
        CHECK(!LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"https://cdn.example/a.dylib"],
                  [NSURL URLWithString:@"http://cdn.example/a.dylib"]),
              "https downgrade refused");
        CHECK(LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"https://cdn.example/a.dylib"],
                  [NSURL URLWithString:@"https://mirror.example/a.dylib"]),
              "https cross-host CDN allowed");
        CHECK(!LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"https://cdn.example/a.dylib"],
                  [NSURL URLWithString:@"https://user@mirror.example/a.dylib"]),
              "redirect userinfo refused");

        // Strict self file name / root
        CHECK(LCUpdaterSelfUpdateDylibNameAllowed(
                  @"LCAppUpdater.dylib"), "self exact name");
        CHECK(LCUpdaterSelfUpdateDylibNameAllowed(
                  @"LCAppUpdater (1).dylib"), "self duplicate name");
        CHECK(!LCUpdaterSelfUpdateDylibNameAllowed(
                  @"LCAppUpdaterEvil.dylib"), "self prefix name refused");
        CHECK(!LCUpdaterSelfUpdateDylibNameAllowed(
                  @"LCAppUpdater (1) copy.dylib"),
              "self non-duplicate suffix refused");
        CHECK(!LCUpdaterSelfUpdateDylibNameAllowed(
                  @"LCAppUpdater ().dylib"), "self empty suffix refused");
        CHECK(LCUpdaterSelfUpdatePathIsUnderRoot(
                  @"/var/mobile/Containers/Data/Application/UUID/Documents/Tweaks/LCAppUpdater.dylib",
                  @"/var/mobile/Containers/Data/Application/UUID/Documents/Tweaks"),
              "path under host tweaks root");
        CHECK(!LCUpdaterSelfUpdatePathIsUnderRoot(
                  @"/var/mobile/Containers/Data/Application/GUEST/Documents/Tweaks/LCAppUpdater.dylib",
                  @"/var/mobile/Containers/Data/Application/UUID/Documents/Tweaks"),
              "guest tweaks path not under host root");
        CHECK(!LCUpdaterSelfUpdatePathIsUnderRoot(
                  @"/a/TweaksEvil/LCAppUpdater.dylib", @"/a/Tweaks"),
              "root prefix needs component boundary");

        // SignedFileAcceptable: signer temp+rename changes
        // the inode; acceptance is path+content, not inode.
        CHECK(LCUpdaterSignedFileAcceptable(YES, YES, 1, YES, YES),
              "signed renamed inode accepted");
        CHECK(!LCUpdaterSignedFileAcceptable(NO, YES, 1, YES, YES),
              "signed outside bound parent refused");
        CHECK(!LCUpdaterSignedFileAcceptable(YES, NO, 1, YES, YES),
              "signed symlink/non-regular refused");
        CHECK(!LCUpdaterSignedFileAcceptable(YES, YES, 2, YES, YES),
              "signed hardlink alias refused");
        CHECK(!LCUpdaterSignedFileAcceptable(YES, YES, 1, NO, YES),
              "signed malformed macho refused");
        CHECK(!LCUpdaterSignedFileAcceptable(YES, YES, 1, YES, NO),
              "signed bad signature refused");

        if (failures) {
            NSLog(@"%d self-update policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"Self-update policy tests passed");
        return 0;
    }
}
