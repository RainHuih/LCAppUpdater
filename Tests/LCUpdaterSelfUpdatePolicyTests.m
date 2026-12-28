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


        // Normalized repo: trailing/interior newline must
        // reject, not flow into a nil URL (M1).
        CHECK([LCUpdaterNormalizedRepoFullName(@"owner/repo")
                  isEqualToString:@"owner/repo"], "repo plain");
        CHECK(LCUpdaterNormalizedRepoFullName(@"owner\n/repo") == nil,
              "repo interior newline rejected");
        CHECK(LCUpdaterNormalizedRepoFullName(@"owner/repo\n") ==
                  nil ||
              [LCUpdaterNormalizedRepoFullName(@"owner/repo\n")
                  isEqualToString:@"owner/repo"],
              "repo trailing newline never kept");
        CHECK(LCUpdaterNormalizedRepoFullName(@"owner /repo") == nil,
              "repo interior space rejected");
        CHECK(LCUpdaterNormalizedRepoFullName(@"owner/repo\r") ==
                  nil ||
              [LCUpdaterNormalizedRepoFullName(@"owner/repo\r")
                  isEqualToString:@"owner/repo"],
              "repo trailing CR never kept");
        CHECK([LCUpdaterNormalizedRepoFullName(
                   @"https://github.com/owner/repo.git")
                  isEqualToString:@"owner/repo"], "repo URL .git");
        CHECK([LCUpdaterNormalizedRepoFullName(@"owner/foo.git")
                  isEqualToString:@"owner/foo.git"],
              "repo plain .git literal");
        CHECK(LCUpdaterNormalizedRepoFullName(@"../repo") == nil,
              "repo dotdot rejected");
        CHECK(LCUpdaterNormalizedRepoFullName(nil) == nil,
              "repo nil rejected");

        // Prerelease tag shape (m2).
        CHECK(LCUpdaterTagLooksLikePrerelease(@"v2.0.0-beta.3"),
              "tag beta prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"1.0rc1"),
              "tag rc prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"v1.0-nightly"),
              "tag nightly prerelease");
        CHECK(!LCUpdaterTagLooksLikePrerelease(@"v2.0.0"),
              "tag stable not prerelease");
        CHECK(!LCUpdaterTagLooksLikePrerelease(@"v1.0-precise"),
              "tag precise not prerelease");
        CHECK(!LCUpdaterTagLooksLikePrerelease(nil),
              "tag nil not prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"v1.0-test.2"),
              "tag test prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"v1.0-staging"),
              "tag staging prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"v1.0-internal.1"),
              "tag internal prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"v1.0-debug"),
              "tag debug prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"v1.0-unstable"),
              "tag unstable prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"v1.0-experimental"),
              "tag experimental prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"1.0a1"),
              "tag compact alpha prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"2.0b1"),
              "tag compact beta prerelease");
        CHECK(LCUpdaterTagLooksLikePrerelease(@"v2.0b3.1"),
              "tag compact beta dotted prerelease");
        CHECK(!LCUpdaterTagLooksLikePrerelease(@"v1.0-latest"),
              "tag latest not prerelease");
        CHECK(!LCUpdaterTagLooksLikePrerelease(@"2024a1"),
              "tag bare build a1 not prerelease");

        // Redirect: github.com original confined (m1).
        CHECK(!LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:
                      @"https://github.com/o/r/releases/download/v1/a.dylib"],
                  [NSURL URLWithString:@"https://evil.example/a.dylib"]),
              "github.com redirect off-github refused");
        CHECK(LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:
                      @"https://github.com/o/r/releases/download/v1/a.dylib"],
                  [NSURL URLWithString:
                      @"https://objects.githubusercontent.com/x?sig=y"]),
              "github.com redirect to asset host allowed");
        CHECK(!LCUpdaterSelfRedirectOriginAllowed(
                  [NSURL URLWithString:@"https://codeload.github.com/o/r"],
                  [NSURL URLWithString:@"https://evil.example/x"]),
              "codeload redirect off-github refused");

        // Symlink components below root (M5).
        {
            NSString *base = [NSTemporaryDirectory()
                stringByAppendingPathComponent:
                    [NSString stringWithFormat:@"lc-self-test-%@",
                        NSUUID.UUID.UUIDString]];
            NSString *root = [base stringByAppendingPathComponent:
                @"Tweaks"];
            NSString *addOns = [root stringByAppendingPathComponent:
                @"UIAddOns"];
            NSString *outside = [base stringByAppendingPathComponent:
                @"Outside"];
            NSFileManager *fm = [NSFileManager defaultManager];
            [fm createDirectoryAtPath:addOns
                withIntermediateDirectories:YES
                                 attributes:nil error:nil];
            [fm createDirectoryAtPath:outside
                withIntermediateDirectories:YES
                                 attributes:nil error:nil];
            NSString *file = [addOns stringByAppendingPathComponent:
                @"LCAppUpdater.dylib"];
            [@"x" writeToFile:file atomically:YES
                     encoding:NSUTF8StringEncoding error:nil];
            CHECK(LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                      file, root),
                  "real UIAddOns components accepted");
            [fm removeItemAtPath:addOns error:nil];
            [fm createSymbolicLinkAtPath:addOns
                     withDestinationPath:outside error:nil];
            CHECK(!LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                      file, root),
                  "symlinked UIAddOns rejected");
            CHECK(!LCUpdaterPathHasNoSymlinkComponentsBelowRoot(
                      [outside stringByAppendingPathComponent:
                          @"LCAppUpdater.dylib"], root),
                  "path outside root rejected");
            [fm removeItemAtPath:base error:nil];
        }

        if (failures) {
            NSLog(@"%d self-update policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"Self-update policy tests passed");
        return 0;
    }
}
