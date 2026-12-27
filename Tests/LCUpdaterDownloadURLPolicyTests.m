// LCAppUpdater — macOS tests for archive download scheme policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterDownloadURLPolicy.h"

static int LCFail(NSString *name) {
    fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    return 1;
}

static int LCPass(NSString *name) {
    printf("PASS: %s\n", name.UTF8String);
    return 0;
}

static int LCCheck(BOOL condition, NSString *name) {
    return condition ? LCPass(name) : LCFail(name);
}

static BOOL LCEvaluate(NSString *download,
                       NSString *source,
                       BOOL github,
                       BOOL expectedAllowed,
                       LCUpdaterDownloadURLDecision expectedDecision,
                       NSString *expectedResolved) {
    NSURL *downloadURL = download ? [NSURL URLWithString:download] : nil;
    NSURL *sourceURL = source ? [NSURL URLWithString:source] : nil;
    LCUpdaterDownloadURLPolicyResult *result =
        LCUpdaterEvaluateArchiveDownloadURL(downloadURL, sourceURL, github);
    return result.allowed == expectedAllowed &&
        result.decision == expectedDecision &&
        (expectedResolved == nil ||
         [result.resolvedURL.absoluteString isEqualToString:expectedResolved]);
}

int main(void) {
    int failures = 0;

    failures += LCCheck(LCEvaluate(@"https://downloads.example/app.ipa",
                                   @"https://source.example/index.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"HTTPS download from HTTPS source is allowed");
    failures += LCCheck(LCEvaluate(@"HTTP://downloads.example/app.ipa",
                                   @"https://source.example/index.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"HTTP downloads remain allowed and scheme matching is case-insensitive");
    failures += LCCheck(LCEvaluate(@"https://downloads.example/app.ipa",
                                   @"http://source.example/index.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"HTTP JSON source may advertise an HTTPS download");

    NSURL *remoteBase = [NSURL URLWithString:@"https://source.example/feeds/apps.json"];
    LCUpdaterDownloadURLPolicyResult *relative =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"../assets/app.ipa", remoteBase, NO);
    failures += LCCheck(relative.allowed &&
                        [relative.resolvedURL.absoluteString isEqualToString:
                            @"https://source.example/assets/app.ipa"],
                        @"relative download resolves against the source before classification");

    LCUpdaterDownloadURLPolicyResult *spaced =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"https://downloads.example/My App 1.0.ipa",
                                               remoteBase, NO);
    failures += LCCheck(spaced.allowed &&
                        [spaced.resolvedURL.absoluteString isEqualToString:
                            @"https://downloads.example/My%20App%201.0.ipa"],
                        @"unencoded spaces in download URL are percent-encoded");
    LCUpdaterDownloadURLPolicyResult *spacedRelative =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"../assets/My App.ipa", remoteBase, NO);
    failures += LCCheck(spacedRelative.allowed &&
                        [spacedRelative.resolvedURL.absoluteString isEqualToString:
                            @"https://source.example/assets/My%20App.ipa"],
                        @"unencoded spaces in relative download URL are percent-encoded");
    LCUpdaterDownloadURLPolicyResult *preEncoded =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"https://downloads.example/My%20App.ipa",
                                               remoteBase, NO);
    failures += LCCheck(preEncoded.allowed &&
                        [preEncoded.resolvedURL.absoluteString isEqualToString:
                            @"https://downloads.example/My%20App.ipa"],
                        @"existing %20 in download URL is not double-encoded");

    NSURL *localBase = [NSURL URLWithString:@"file:///sources/apps.json"];
    LCUpdaterDownloadURLPolicyResult *localRelative =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"ipas/app.ipa", localBase, NO);
    failures += LCCheck(localRelative.allowed &&
                        [localRelative.resolvedURL.absoluteString isEqualToString:
                            @"file:///sources/ipas/app.ipa"],
                        @"relative file download from an explicit local JSON source remains supported");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"file:///sources/apps.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"absolute local file asset from local JSON source is allowed");
    failures += LCCheck(LCEvaluate(@"file://localhost/Volumes/Shared/app.ipa",
                                   @"file://localhost/sources/apps.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
                        @"file://localhost is the same local file and is allowed");
    failures += LCCheck(LCEvaluate(@"file://evil.example/Volumes/Shared/app.ipa",
                                   @"file:///sources/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"file://host/path download is rejected");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"file://evil.example/sources/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"file://host/path source cannot enable local files");

    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"remote HTTP JSON source cannot request a local file");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"https://github.com/owner/repo",
                                   YES, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"GitHub source cannot request a local file");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   nil,
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"file download without a local source is rejected");
    failures += LCCheck(LCEvaluate(@"file:///Volumes/Shared/app.ipa",
                                   @"custom://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionLocalFileNotAllowed, nil),
                        @"custom-scheme source cannot enable local files");

    const char *blockedSchemes[] = {"data:text/plain,hello", "javascript:alert(1)",
                                    "ftp://downloads.example/app.ipa",
                                    "custom://downloads.example/app.ipa"};
    for (NSUInteger i = 0; i < sizeof(blockedSchemes) / sizeof(blockedSchemes[0]); i++) {
        NSString *url = [NSString stringWithUTF8String:blockedSchemes[i]];
        failures += LCCheck(LCEvaluate(url, @"https://source.example/apps.json", NO, NO,
                                      LCUpdaterDownloadURLDecisionUnsupportedScheme, nil),
                            [@"non-HTTP scheme rejected: " stringByAppendingString:url]);
    }

    failures += LCCheck(LCEvaluate(@"relative/app.ipa", @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionRelative, nil),
                        @"unresolved relative URL is rejected by the scheme policy");
    LCUpdaterDownloadURLPolicyResult *unresolved =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"relative/app.ipa", nil, NO);
    failures += LCCheck(!unresolved.allowed &&
                        unresolved.decision == LCUpdaterDownloadURLDecisionRelative,
                        @"raw relative URL with no source is rejected");
    failures += LCCheck(LCEvaluate(@"https:///missing-host.ipa",
                                   @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionInvalidHost, nil),
                        @"HTTP download without a host is rejected");
    failures += LCCheck(LCEvaluate(nil, @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionMissing, nil),
                        @"missing download URL is reported separately");
    LCUpdaterDownloadURLPolicyResult *missing =
        LCUpdaterEvaluateRawArchiveDownloadURL(@"   \n", remoteBase, NO);
    failures += LCCheck(!missing.allowed &&
                        missing.decision == LCUpdaterDownloadURLDecisionMissing,
                        @"blank raw download URL is a missing target");

    LCUpdaterDownloadURLPolicyResult *sourceUnchanged =
        LCUpdaterEvaluateArchiveDownloadURL([NSURL URLWithString:@"https://downloads.example/app.ipa"],
                                            [NSURL URLWithString:@"custom://source.example/apps.json"],
                                            NO);
    failures += LCCheck(sourceUnchanged.allowed,
                        @"policy classifies downloads without excluding HTTP from custom source metadata");

    // Initial download URL is source-controlled: a public
    // source must not point it at the LAN (SSRF), a LAN
    // source may serve its own downloads.
    failures += LCCheck(LCEvaluate(@"http://192.168.1.1/app.ipa",
                                   @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionPrivateHostNotAllowed, nil),
                        @"public source cannot point download at private host");
    failures += LCCheck(LCEvaluate(@"http://127.0.0.1:8080/app.ipa",
                                   @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionPrivateHostNotAllowed, nil),
                        @"public source cannot point download at loopback");
    failures += LCCheck(LCEvaluate(@"http://[fe80::1]/app.ipa",
                                   @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionPrivateHostNotAllowed, nil),
                        @"public source cannot point download at link-local");
    failures += LCCheck(LCEvaluate(@"http://nas.local/app.ipa",
                                   @"https://source.example/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionPrivateHostNotAllowed, nil),
                        @"public source cannot point download at intranet name");
    failures += LCCheck(LCEvaluate(@"http://192.168.1.10:8080/app.ipa",
                                   @"https://github.com/owner/repo",
                                   YES, NO, LCUpdaterDownloadURLDecisionPrivateHostNotAllowed, nil),
                        @"GitHub source cannot point download at private host");
    failures += LCCheck(LCEvaluate(@"http://192.168.1.10/app.ipa",
                                   nil,
                                   NO, NO, LCUpdaterDownloadURLDecisionPrivateHostNotAllowed, nil),
                        @"private download without source context is rejected");
    failures += LCCheck(LCEvaluate(@"http://192.168.1.10:8080/app.ipa",
                                   @"http://192.168.1.10:8080/apps.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed,
                                   @"http://192.168.1.10:8080/app.ipa"),
                        @"LAN source may serve its own download over plain http");
    failures += LCCheck(LCEvaluate(@"http://192.168.1.10:2375/app.ipa",
                                   @"http://192.168.1.10:8080/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionPrivateHostNotAllowed, nil),
                        @"LAN source cannot point download at another port on its host");
    failures += LCCheck(LCEvaluate(@"http://192.168.1.1/app.ipa",
                                   @"http://192.168.1.10/apps.json",
                                   NO, NO, LCUpdaterDownloadURLDecisionPrivateHostNotAllowed, nil),
                        @"LAN source cannot point download at a different LAN host");
    failures += LCCheck(LCEvaluate(@"http://nas.local/app.ipa",
                                   @"http://nas.local/apps.json",
                                   NO, YES, LCUpdaterDownloadURLDecisionAllowed,
                                   @"http://nas.local/app.ipa"),
                        @"intranet-named source may serve its own download");
    LCUpdaterDownloadURLPolicyResult *lanRelative =
        LCUpdaterEvaluateRawArchiveDownloadURL(
            @"app.ipa",
            [NSURL URLWithString:@"http://192.168.1.10:8080/apps.json"],
            NO);
    failures += LCCheck(lanRelative.allowed &&
                        [lanRelative.resolvedURL.absoluteString isEqualToString:
                            @"http://192.168.1.10:8080/app.ipa"],
                        @"relative download from a LAN source stays allowed");
    LCUpdaterDownloadURLPolicyResult *publicToPrivate =
        LCUpdaterEvaluateRawArchiveDownloadURL(
            @"http://10.0.0.1/app.ipa", remoteBase, NO);
    failures += LCCheck(!publicToPrivate.allowed &&
                        publicToPrivate.decision ==
                            LCUpdaterDownloadURLDecisionPrivateHostNotAllowed,
                        @"raw private download from a public source is rejected");

    // GitHub asset URLs from API payloads: https GitHub
    // hosts only.
    failures += LCCheck(LCUpdaterGitHubAssetURLAllowed(
                            [NSURL URLWithString:@"https://api.github.com/repos/o/r/releases/assets/1"]) &&
                        LCUpdaterGitHubAssetURLAllowed(
                            [NSURL URLWithString:@"https://github.com/o/r/releases/download/v1/app.dylib"]) &&
                        LCUpdaterGitHubAssetURLAllowed(
                            [NSURL URLWithString:@"https://objects.githubusercontent.com/x/app.dylib"]),
                        @"GitHub asset hosts are allowed");
    failures += LCCheck(!LCUpdaterGitHubAssetURLAllowed(
                            [NSURL URLWithString:@"http://192.168.1.1/app.dylib"]) &&
                        !LCUpdaterGitHubAssetURLAllowed(
                            [NSURL URLWithString:@"https://evil.example/app.dylib"]) &&
                        !LCUpdaterGitHubAssetURLAllowed(
                            [NSURL URLWithString:@"http://github.com/o/r/app.dylib"]) &&
                        !LCUpdaterGitHubAssetURLAllowed(nil),
                        @"non-GitHub or cleartext asset URLs are rejected");

    NSString *sanitizedOrigin = LCUpdaterDiagnosticSourceOrigin(
        [NSURL URLWithString:@"https://user:pass@alpha.example/apps.json?signature=signed-secret#fragment"]);
    failures += LCCheck([sanitizedOrigin isEqualToString:@"https://alpha.example"] &&
                        ![sanitizedOrigin containsString:@"user"] &&
                        ![sanitizedOrigin containsString:@"pass"] &&
                        ![sanitizedOrigin containsString:@"signed-secret"] &&
                        ![sanitizedOrigin containsString:@"fragment"],
                        @"diagnostic origin strips userinfo, query, and fragment");
    failures += LCCheck([LCUpdaterDiagnosticSourceOrigin(
                            [NSURL URLWithString:@"file:///tmp/apps.json?token=signed-secret#fragment"])
                            isEqualToString:@"file://<local>"] &&
                        [LCUpdaterDiagnosticSourceOrigin(nil) isEqualToString:@"unknown source"],
                        @"diagnostic origin handles local files and missing URLs safely");

    // Resume-blob credential gate: a credential-bearing URL must
    // never be persisted inside an NSURLSession resume blob.
    const char *credentialURLs[] = {
        "https://user:pass@downloads.example/app.ipa",
        "https://user@downloads.example/app.ipa",
        "https://downloads.example/app.ipa?token=abc",
        "https://downloads.example/app.ipa?access_token=abc&v=2",
        "https://downloads.example/app.ipa?authToken=abc",
        "https://downloads.example/app.ipa?download_token=abc",
        "https://downloads.example/app.ipa?api_key=abc",
        "https://downloads.example/app.ipa?X-Amz-Signature=abc&X-Amz-Expires=60",
        "https://downloads.example/app.ipa?sig=abc&se=2030-01-01",
        "https://downloads.example/app.ipa?Signature=abc&Key-Pair-Id=K1",
        "https://downloads.example/app.ipa?code=abc&udid=00008110-ABC",
        "https://downloads.example/app.ipa#access_token=abc",
    };
    for (NSUInteger i = 0;
         i < sizeof(credentialURLs) / sizeof(credentialURLs[0]); i++) {
        NSString *url = [NSString stringWithUTF8String:credentialURLs[i]];
        failures += LCCheck(
            LCUpdaterURLCarriesCredentials([NSURL URLWithString:url]),
            [@"credential URL detected: " stringByAppendingString:url]);
    }
    const char *cleanURLs[] = {
        "https://downloads.example/app.ipa",
        "https://downloads.example/app.ipa?v=2&channel=beta",
        "https://api.github.com/repos/o/r/releases/assets/1",
        // Redaction markers are hashes, not credentials.
        "https://downloads.example/app.ipa?__lc_query_sha256=0123abcd",
        "https://downloads.example/app.ipa?token=",
        "https://downloads.example/app.ipa?token",
    };
    for (NSUInteger i = 0;
         i < sizeof(cleanURLs) / sizeof(cleanURLs[0]); i++) {
        NSString *url = [NSString stringWithUTF8String:cleanURLs[i]];
        failures += LCCheck(
            !LCUpdaterURLCarriesCredentials([NSURL URLWithString:url]),
            [@"clean URL not flagged: " stringByAppendingString:url]);
    }
    failures += LCCheck(
        LCUpdaterURLCarriesCredentials([NSURL URLWithString:
            @"https://downloads.example/unlock/SECRET99/app.ipa"]) &&
        LCUpdaterURLCarriesCredentials([NSURL URLWithString:
            @"https://downloads.example/dl/token=SECRET99/app.ipa"]) &&
        LCUpdaterURLCarriesCredentials([NSURL URLWithString:
            @"https://downloads.example/dl/app.ipa;secret=SECRET99"]) &&
        !LCUpdaterURLCarriesCredentials([NSURL URLWithString:
            @"https://downloads.example/apps/monkey/app.ipa"]) &&
        !LCUpdaterURLCarriesCredentials([NSURL URLWithString:
            @"https://downloads.example/unlock/__lc_path_sha256=0123abcd/app.ipa"]),
        @"path credential forms detected, marker/monkey clean");
    failures += LCCheck(!LCUpdaterURLCarriesCredentials(nil),
                        @"missing URL carries no credentials");

    // Redirect base: final response URL wins, credentials
    // stripped; unusable response falls back to the
    // configured URL, likewise stripped.
    failures += LCCheck(
        [LCUpdaterSourceRedirectBaseURL(
             [NSURL URLWithString:
                 @"https://cdn.example/new/apps.json?token=secret#x"],
             [NSURL URLWithString:
                 @"https://old.example/apps.json"])
            .absoluteString
            isEqualToString:@"https://cdn.example/new/apps.json"],
        @"redirect base is final URL without credentials");
    failures += LCCheck(
        [LCUpdaterSourceRedirectBaseURL(
             [NSURL URLWithString:@"ftp://cdn.example/apps.json"],
             [NSURL URLWithString:
                 @"https://user:pass@old.example/apps.json?udid=1"])
            .absoluteString
            isEqualToString:@"https://old.example/apps.json"],
        @"redirect base falls back stripped configured URL");
    failures += LCCheck(
        LCUpdaterSourceRedirectBaseURL(nil, nil) == nil,
        @"redirect base nil without usable URLs");
    // Relative download resolves under the redirect base.
    failures += LCCheck(
        LCUpdaterEvaluateRawArchiveDownloadURL(
            @"app.ipa",
            LCUpdaterSourceRedirectBaseURL(
                [NSURL URLWithString:
                    @"https://cdn.example/new/apps.json"],
                [NSURL URLWithString:
                    @"https://old.example/apps.json"]),
            NO).resolvedURL.absoluteString
            .length &&
        [LCUpdaterEvaluateRawArchiveDownloadURL(
             @"app.ipa",
             [NSURL URLWithString:
                 @"https://cdn.example/new/apps.json"],
             NO).resolvedURL.absoluteString
            isEqualToString:@"https://cdn.example/new/app.ipa"],
        @"relative download resolves under redirect base");

    // Icon URLs: public http/https only; file, LAN,
    // loopback, metadata, intranet names rejected.
    for (NSString *allowed in @[
             @"https://cdn.example.com/icon.png",
             @"http://cdn.example.com/icon.png",
             @"https://8.8.8.8/icon.png",
             @"https://[2606:4700:4700::1111]/icon.png",
             // Lookalike names are public: the intranet
             // suffix must be the final label, and
             // home.arpa matching is exact-or-subdomain.
             @"https://home.example.com/icon.png",
             @"https://example.home.com/icon.png",
             @"https://corp.example.com/icon.png",
             @"https://nothome.arpa/icon.png",
             // Transition forms embedding a public IPv4.
             @"https://[64:ff9b::808:808]/icon.png",
             @"https://[2002:808:808::]/icon.png",
             @"https://[2001:0:808:808:0:0:f7f7:f7f7]/icon.png",
             @"https://[::808:808]/icon.png",
             @"https://[::ffff:0:808:808]/icon.png"]) {
        failures += LCCheck(
            LCUpdaterIconURLAllowed(
                [NSURL URLWithString:allowed]),
            [@"icon allowed: "
                stringByAppendingString:allowed]);
    }
    for (NSString *rejected in @[
             @"file:///var/mobile/icon.png",
             @"https://127.0.0.1/icon.png",
             @"https://2130706433/icon.png",
             @"https://0x7f000001/icon.png",
             @"https://0177.0.0.1/icon.png",
             @"http://192.168.1.1/icon.png",
             @"http://10.0.0.5/icon.png",
             @"http://172.16.0.9/icon.png",
             @"http://169.254.169.254/latest/meta-data",
             @"http://100.64.0.1/icon.png",
             @"https://[::1]/icon.png",
             @"https://[fe80::1]/icon.png",
             @"https://[fd00::1]/icon.png",
             @"https://[::ffff:127.0.0.1]/icon.png",
             @"https://localhost/icon.png",
             @"https://nas.local/icon.png",
             @"https://nas.home/icon.png",
             @"https://host.corp/icon.png",
             @"https://wiki.intranet/icon.png",
             @"https://nas.private/icon.png",
             @"https://home.arpa/icon.png",
             @"https://nas.home.arpa/icon.png",
             // Transition forms embedding a private IPv4:
             // NAT64, local-use NAT64, 6to4, Teredo
             // (private server, then private client),
             // IPv4-compatible, IPv4-translated.
             @"https://[64:ff9b::c0a8:101]/icon.png",
             @"https://[64:ff9b:1::808:808]/icon.png",
             @"https://[2002:c0a8:101::]/icon.png",
             @"https://[2001:0:c0a8:101:0:0:f7f7:f7f7]/icon.png",
             @"https://[2001:0:808:808:0:0:3f57:fefe]/icon.png",
             @"https://[::c0a8:101]/icon.png",
             @"https://[::ffff:0:c0a8:101]/icon.png",
             @"https://router/icon.png",
             @"https://user:pass@cdn.example.com/icon.png",
             @"ftp://cdn.example.com/icon.png"]) {
        failures += LCCheck(
            !LCUpdaterIconURLAllowed(
                [NSURL URLWithString:rejected]),
            [@"icon rejected: "
                stringByAppendingString:rejected]);
    }
    failures += LCCheck(!LCUpdaterIconURLAllowed(nil),
                        @"icon nil rejected");

    // Redirect hops: initial URL is user-configured (LAN
    // legal), but a server must not bounce cross-host at a
    // private/loopback target or downgrade cross-host.
    struct { NSString *from; NSString *to; BOOL allowed; } hops[] = {
        // Cross-host private / loopback / link-local: refused.
        {@"https://cdn.example.com/app.ipa",
         @"https://192.168.1.1/admin", NO},
        {@"https://cdn.example.com/app.ipa",
         @"http://127.0.0.1:8080/admin", NO},
        {@"http://cdn.example.com/app.ipa",
         @"http://localhost/admin", NO},
        {@"https://cdn.example.com/app.ipa",
         @"https://169.254.169.254/latest/meta-data", NO},
        {@"https://cdn.example.com/app.ipa",
         @"https://nas.local/app.ipa", NO},
        {@"https://cdn.example.com/app.ipa",
         @"https://[::1]/admin", NO},
        {@"https://cdn.example.com/app.ipa",
         @"https://2130706433/admin", NO},
        // https -> http downgrade: refused cross-host and
        // same-host alike (cleartext hop can be swapped).
        {@"https://cdn.example.com/app.ipa",
         @"http://mirror.example.com/app.ipa", NO},
        {@"https://cdn.example.com/app.ipa",
         @"http://cdn.example.com/app.ipa", NO},
        {@"https://192.168.1.10/app.ipa",
         @"http://192.168.1.10/app.ipa", NO},
        // Public cross-host https and http->https: allowed.
        {@"https://example.com/app.ipa",
         @"https://cdn.example.com/app.ipa", YES},
        {@"http://example.com/app.ipa",
         @"https://cdn.example.com/app.ipa", YES},
        {@"http://example.com/app.ipa",
         @"http://cdn.example.com/app.ipa", YES},
        // Configured LAN service redirecting within itself:
        // allowed; another port on it is a different target.
        {@"http://192.168.1.10:8080/apps.json",
         @"http://192.168.1.10:8080/apps2.json", YES},
        {@"http://192.168.1.10/apps.json",
         @"http://192.168.1.10/other.json", YES},
        {@"http://192.168.1.10:8080/apps.json",
         @"http://192.168.1.10:22/admin", NO},
        {@"http://127.0.0.1:8080/app.ipa",
         @"http://127.0.0.1:8080/app2.ipa", YES},
        // LAN bouncing to a different private host: refused.
        {@"http://192.168.1.10/apps.json",
         @"http://192.168.1.1/admin", NO},
        // Non-http(s) targets: refused.
        {@"https://cdn.example.com/app.ipa",
         @"file:///var/mobile/app.ipa", NO},
    };
    for (NSUInteger i = 0; i < sizeof(hops) / sizeof(hops[0]); i++) {
        failures += LCCheck(
            LCUpdaterHTTPRedirectAllowed(
                [NSURL URLWithString:hops[i].from],
                [NSURL URLWithString:hops[i].to]) ==
                hops[i].allowed,
            [NSString stringWithFormat:@"redirect %@ -> %@",
                hops[i].from, hops[i].to]);
    }
    // DNS answers: public passes, proxy fake-IP pool
    // (198.18.0.0/15, every answer) passes, mixed
    // fake-IP + private (rebinding shape) and plain
    // private refuse. GitHub asset redirect hop itself
    // is policy-allowed (api -> signed asset host).
    failures += LCCheck(
        LCUpdaterDNSAnswersAllowed(@[@"140.82.112.3"]) &&
        LCUpdaterDNSAnswersAllowed(@[@"198.18.0.23"]) &&
        LCUpdaterDNSAnswersAllowed(
            @[@"198.18.0.23", @"198.19.255.1"]) &&
        !LCUpdaterDNSAnswersAllowed(
            @[@"198.18.0.23", @"192.168.1.1"]) &&
        !LCUpdaterDNSAnswersAllowed(@[@"192.168.1.1"]) &&
        !LCUpdaterDNSAnswersAllowed(@[]) &&
        !LCUpdaterDNSAnswersAllowed(@[@"not-an-ip"]) &&
        LCUpdaterHTTPRedirectAllowed(
            [NSURL URLWithString:
                @"https://api.github.com/repos/o/r/releases/assets/1"],
            [NSURL URLWithString:
                @"https://release-assets.githubusercontent.com/x?sig=y"]),
        @"dns answers public/fake-ip/mixed and github asset hop");
    failures += LCCheck(!LCUpdaterHTTPRedirectAllowed(nil,
        [NSURL URLWithString:@"https://cdn.example.com/a"]),
        @"redirect nil from rejected");
    // Initial LAN/loopback download URL itself stays legal
    // (user-configured); only redirect hops are judged.
    failures += LCCheck(LCEvaluate(
        @"http://192.168.1.10:8080/app.ipa",
        @"http://192.168.1.10:8080/apps.json",
        NO, YES, LCUpdaterDownloadURLDecisionAllowed, nil),
        @"initial LAN download allowed");

    // Scheme-mismatched LAN origin, credential name forms,
    // opaque diagnostic origins, userinfo GitHub assets.
    failures += LCCheck(LCEvaluate(
        @"https://192.168.1.10:80/app.ipa",
        @"http://192.168.1.10/apps.json",
        NO, NO, LCUpdaterDownloadURLDecisionPrivateHostNotAllowed, nil),
        @"LAN source cannot name other-scheme download on its port");
    failures += LCCheck(
        LCUpdaterURLCarriesCredentials([NSURL URLWithString:
            @"https://downloads.example/app.ipa?key=abc"]) &&
        LCUpdaterURLCarriesCredentials([NSURL URLWithString:
            @"https://downloads.example/app.ipa?v=2;token=abc"]) &&
        LCUpdaterURLCarriesCredentials([NSURL URLWithString:
            @"https://downloads.example/app.ipa#v=2;access_token=abc"]) &&
        LCUpdaterURLCarriesCredentials([NSURL URLWithString:
            @"https://downloads.example/app.ipa?private_key=abc"]),
        @"key/semicolon credential forms detected");
    failures += LCCheck(
        [LCUpdaterDiagnosticSourceOrigin([NSURL URLWithString:
            @"custom://host/unlock/SECRET99/apps.json"])
            isEqualToString:@"custom://<redacted>"] &&
        [LCUpdaterDiagnosticSourceOrigin([NSURL URLWithString:
            @"https:///unlock/SECRET99/apps.json"])
            isEqualToString:@"https://<redacted>"],
        @"diagnostic origin opaque/hostless redacted");
    failures += LCCheck(!LCUpdaterGitHubAssetURLAllowed(
        [NSURL URLWithString:
            @"https://user:pass@github.com/o/r/app.dylib"]) &&
        !LCUpdaterHTTPRedirectAllowed(
            [NSURL URLWithString:@"file:///tmp/apps.json"],
            [NSURL URLWithString:@"https://cdn.example.com/a"]),
        @"github asset userinfo and file redirect rejected");

    // Same-origin exemption: scheme + host + effective
    // port. Same host on another port/scheme is another
    // service (split-DNS LAN target), never exempt.
    failures += LCCheck(
        LCUpdaterURLsShareOrigin(
            [NSURL URLWithString:
                @"https://source.example/apps.json"],
            [NSURL URLWithString:
                @"https://source.example:443/app.ipa"]) &&
        LCUpdaterURLsShareOrigin(
            [NSURL URLWithString:
                @"http://source.example./apps.json"],
            [NSURL URLWithString:
                @"http://SOURCE.example/app.ipa"]) &&
        !LCUpdaterURLsShareOrigin(
            [NSURL URLWithString:
                @"https://source.example/apps.json"],
            [NSURL URLWithString:
                @"https://source.example:2375/app.ipa"]) &&
        !LCUpdaterURLsShareOrigin(
            [NSURL URLWithString:
                @"https://source.example/apps.json"],
            [NSURL URLWithString:
                @"http://source.example/app.ipa"]) &&
        !LCUpdaterURLsShareOrigin(
            [NSURL URLWithString:
                @"https://source.example/apps.json"],
            [NSURL URLWithString:
                @"https://other.example/app.ipa"]) &&
        !LCUpdaterURLsShareOrigin(nil,
            [NSURL URLWithString:
                @"https://source.example/app.ipa"]) &&
        !LCUpdaterURLsShareOrigin(
            [NSURL URLWithString:@"file:///tmp/apps.json"],
            [NSURL URLWithString:@"file:///tmp/app.ipa"]),
        @"same origin requires scheme host and port");

    return failures == 0 ? 0 : 1;
}
