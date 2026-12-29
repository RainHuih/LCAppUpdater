// LCAppUpdater — macOS tests for diagnostics bundle redaction.
//
// The bundle is meant to be shared, so these tests pin the leak
// rules: credential-bearing URLs reduce to scheme + host, token /
// UDID / unlock-code shapes never survive free-text scrubbing,
// settings stay inside the whitelist with credential-looking keys
// dropped at any depth, and the rendered bundle contains none of
// the secrets it was handed for removal.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterDiagnosticsPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s\n", name); \
        failures++; \
    } else { \
        printf("PASS: %s\n", name); \
    } \
} while (0)

static BOOL LCContains(NSString *text, NSString *needle) {
    return [text containsString:needle];
}

int main(void) {
    @autoreleasepool {
        // --- URL redaction: host only, nothing credential-bearing.
        CHECK([LCUpdaterDiagnosticsRedactedURLString(
                   @"https://user:pass@Example.COM:8443/private/path"
                   @"?udid=ABC&code=XYZ#frag")
                   isEqualToString:@"https://example.com:8443"],
              "url drops userinfo path query fragment, keeps port");
        CHECK([LCUpdaterDiagnosticsRedactedURLString(
                   @"https://example.com/source.json?token=abc")
                   isEqualToString:@"https://example.com"],
              "url drops path and query");
        CHECK([LCUpdaterDiagnosticsRedactedURLString(
                   @"file:///var/mobile/Documents/source.json")
                   isEqualToString:@"file://<local>"],
              "file url hides local path");
        CHECK([LCUpdaterDiagnosticsRedactedURLString(@"not a url")
                   isEqualToString:@"<redacted-url>"],
              "garbage url redacted");
        CHECK([LCUpdaterDiagnosticsRedactedURLString(nil)
                   isEqualToString:@"<redacted-url>"],
              "nil url redacted");
        CHECK([LCUpdaterDiagnosticsRedactedURLString(
                   @"mailto:someone@example.com")
                   isEqualToString:@"mailto://<redacted>"],
              "hostless scheme redacted");

        // --- Free-text scrubbing.
        NSString *log = LCUpdaterDiagnosticsScrubbedText(
            @"fetch https://user:pass@src.example.com/a/b.json"
            @"?udid=00008110-001A2B3C4D5E6F70&code=UNLOCK99 failed");
        CHECK(!LCContains(log, @"pass") && !LCContains(log, @"UNLOCK99") &&
              !LCContains(log, @"00008110") &&
              LCContains(log, @"https://src.example.com"),
              "log url credentials and query secrets scrubbed");

        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"token ghp_1234567890abcdefghij1234567890abcd ok"),
                  @"ghp_"),
              "github classic token scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"github_pat_11ABCDEFG0aBcDeFgHiJkL_mNoPqRsTuVwXyZ"),
                  @"github_pat_"),
              "github fine-grained token scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"key sk-proj-1234567890abcdefghij1234 end"), @"sk-proj-"),
              "openai-style key scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"Authorization: Bearer abcdefghij.klmnopqrst.uvwxyz"),
                  @"abcdefghij"),
              "authorization bearer scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"api_key=supersecretvalue model=gpt-x"),
                  @"supersecretvalue"),
              "api_key assignment scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"{\"apiKey\": \"supersecretvalue\"}"),
                  @"supersecretvalue"),
              "json apiKey field scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"udid: 0123456789abcdef0123456789abcdef01234567"),
                  @"0123456789abcdef"),
              "legacy 40-hex UDID scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"device 00008110-001A2B3C4D5E6F70 seen"), @"00008110"),
              "modern grouped UDID scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"unlock code=ABC-123-XYZ redeemed"), @"ABC-123"),
              "unlock code assignment scrubbed");
        CHECK(LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"error code: 404 from source"), @"404"),
              "plain error code stays readable");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"udid 00008110-001A2B3C4D5E6F70 seen"), @"00008110"),
              "space-separated UDID scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"unlock code ABC-123-XYZ redeemed"), @"ABC-123"),
              "space-separated unlock code scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"Cookie: session=supersecretvalue; theme=dark"),
                  @"supersecretvalue"),
              "cookie header scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"Set-Cookie: session=supersecretvalue; HttpOnly"),
                  @"supersecretvalue"),
              "set-cookie header scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"path /var/mobile/Containers/Data/Application/"
                  @"123E4567-E89B-12D3-A456-426614174000/Documents"),
                  @"123E4567"),
              "container path uuid scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"mail someone@example.com please"), @"someone@"),
              "email scrubbed");
        // file: URLs in free text reduce to file://<local>,
        // with or without the // authority form; the local
        // path must not survive.
        NSString *fileText = LCUpdaterDiagnosticsScrubbedText(
            @"open file:///private/var/mobile/SECRET99.txt and "
            @"file:/private/tmp/SECRET99.txt done");
        CHECK(!LCContains(fileText, @"SECRET99") &&
              !LCContains(fileText, @"/private/") &&
              LCContains(fileText, @"file://<local>"),
              "file urls in text reduced to local");
        // A comma inside an unquoted credential value is part
        // of the value, not a separator.
        NSString *commaValue = LCUpdaterDiagnosticsScrubbedText(
            @"token=abc123,def456 end");
        CHECK(!LCContains(commaValue, @"abc123") &&
              !LCContains(commaValue, @"def456"),
              "comma in token value scrubbed whole");
        // SHA-256 payload hashes are diagnostics, not credentials.
        NSString *sha = @"e3b0c44298fc1c149afbf4c8996fb924"
                        @"27ae41e4649b934ca495991b7852b855";
        CHECK(LCContains(LCUpdaterDiagnosticsScrubbedText(
                  [NSString stringWithFormat:@"sha256 %@", sha]), sha),
              "sha256 hash kept");

        // Exact-secret removal, including an unusual shape.
        NSString *exact = LCUpdaterDiagnosticsScrubbedTextWithSecrets(
            @"saved value hunter2hunter2 in log", @[@"hunter2hunter2"]);
        CHECK(!LCContains(exact, @"hunter2"), "exact secret removed");
        // Prefix-related secrets, short first: the long
        // secret's tail must not survive.
        NSString *prefixPair =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"key abcd1234wxyz9876 rejected",
                @[@"abcd1234", @"abcd1234wxyz9876"]);
        CHECK(!LCContains(prefixPair, @"wxyz9876") &&
                  !LCContains(prefixPair, @"abcd1234"),
              "prefix-related secrets scrub whole");

        // Idempotent: scrubbing twice changes nothing.
        NSString *once = LCUpdaterDiagnosticsScrubbedText(
            @"Authorization: Bearer abcdefghijklmnop "
            @"https://u:p@h.example/x?token=t "
            @"udid=00008110-001A2B3C4D5E6F70");
        CHECK([LCUpdaterDiagnosticsScrubbedText(once) isEqualToString:once],
              "scrub is idempotent");

        // --- Settings whitelist filtering.
        NSDictionary *whitelist = @{
            @"LCAppUpdaterLanguage": [NSString class],
            @"LCAltStoreSourceURLs": [NSArray class],
            @"LCAppUpdaterTweakSources": [NSDictionary class],
            @"LCAppUpdaterBetaChannel": [NSNumber class],
            // Even if a credential key were whitelisted by mistake,
            // diagnostics must still drop it.
            @"LCAppUpdaterGitHubToken": [NSString class],
        };
        NSDictionary *values = @{
            @"LCAppUpdaterLanguage": @"zh-CN",
            @"LCAltStoreSourceURLs": @[
                @"https://user:pass@src.example.com/s.json?udid=X"],
            @"LCAppUpdaterTweakSources": @{
                @"Foo.dylib": @{
                    @"kind": @"direct",
                    @"url": @"https://cdn.example.com/Foo.dylib?sig=abc",
                    @"apiKey": @"supersecretvalue",
                },
            },
            @"LCAppUpdaterBetaChannel": @YES,
            @"LCAppUpdaterGitHubToken": @"ghp_shouldneverappear123456",
            @"LCAppUpdaterDeviceUDID": @"00008110-001A2B3C4D5E6F70",
            @"SomethingElse": @"not whitelisted",
        };
        NSDictionary *sanitized =
            LCUpdaterDiagnosticsSanitizedSettings(values, whitelist);
        CHECK([sanitized[@"LCAppUpdaterLanguage"] isEqualToString:@"zh-CN"],
              "whitelisted string kept");
        CHECK(sanitized[@"LCAppUpdaterGitHubToken"] == nil,
              "whitelisted-looking token key still dropped");
        CHECK(sanitized[@"LCAppUpdaterDeviceUDID"] == nil &&
              sanitized[@"SomethingElse"] == nil,
              "non-whitelisted keys dropped");
        CHECK([sanitized[@"LCAltStoreSourceURLs"][0]
                  isEqualToString:@"https://src.example.com"],
              "source url in settings reduced to host");
        NSDictionary *tweak = sanitized[@"LCAppUpdaterTweakSources"]
                                         [@"Foo.dylib"];
        CHECK(tweak[@"apiKey"] == nil &&
              [tweak[@"url"] isEqualToString:@"https://cdn.example.com"] &&
              [tweak[@"kind"] isEqualToString:@"direct"],
              "nested credential key dropped, url host-only");
        CHECK([NSJSONSerialization isValidJSONObject:sanitized],
              "sanitized settings are JSON-safe");
        // Wrong-class values are dropped, not coerced.
        NSDictionary *wrongClass = LCUpdaterDiagnosticsSanitizedSettings(
            @{@"LCAppUpdaterLanguage": @42}, whitelist);
        CHECK(wrongClass.count == 0, "wrong-class value dropped");

        // --- Whole bundle.
        NSMutableString *bigLog = [NSMutableString string];
        for (NSUInteger i = 0; i < 400; i++) {
            [bigLog appendFormat:@"line %lu\n", (unsigned long)i];
        }
        [bigLog appendString:@"last token ghp_1234567890abcdefghij1234\n"];
        NSString *bundle = LCUpdaterDiagnosticsBundleText(@{
            @"pluginVersion": @"1.5.24-beta.3",
            @"exportedAt": @"2026-12-19T14:00:00+08:00",
            @"iosVersion": @"26.2",
            @"deviceModel": @"iPhone16,2",
            @"hostBundleIdentifier": @"com.example.LiveContainer",
            @"hostVersion": @"3.5.0",
            @"hostBuild": @"123",
            @"counts": @{@"sources": @3, @"jsonSources": @2,
                         @"gitHubSources": @1, @"installedApps": @12,
                         @"tweaks": @5, @"downloads": @1,
                         @"archivedIPAs": @7},
            @"sources": @[
                @"https://user:pass@src.example.com/s.json?udid=X",
                @"github.com/owner/repo",
            ],
            @"settings": sanitized,
            @"log": bigLog,
            @"secrets": @[@"ghp_1234567890abcdefghij1234"],
        });
        CHECK(LCContains(bundle, @"Plugin version: 1.5.24-beta.3"),
              "bundle has plugin version");
        CHECK(LCContains(bundle, @"iOS: 26.2 (iPhone16,2)"),
              "bundle has iOS and model");
        CHECK(LCContains(bundle, @"Installed apps: 12") &&
              LCContains(bundle, @"Tweaks: 5"),
              "bundle has counts");
        CHECK(LCContains(bundle, @"- https://src.example.com") &&
              LCContains(bundle, @"- github.com/owner/repo"),
              "bundle sources host-only plus github owner/repo");
        CHECK(!LCContains(bundle, @"pass@") &&
              !LCContains(bundle, @"ghp_") &&
              !LCContains(bundle, @"supersecretvalue") &&
              !LCContains(bundle, @"00008110"),
              "bundle contains no secrets");
        CHECK(LCContains(bundle, @"last 300 of 401 lines"),
              "bundle log truncated to recent lines");
        CHECK(!LCContains(bundle, @"line 0\n") &&
              LCContains(bundle, @"line 399"),
              "bundle keeps newest log lines only");

        // Empty inputs still render a readable bundle.
        NSString *empty = LCUpdaterDiagnosticsBundleText(nil);
        CHECK(LCContains(empty, @"LCAppUpdater Diagnostics") &&
              LCContains(empty, @"(log is empty)"),
              "empty bundle renders");

        // --- D1-D5: compound names, schemes, quoting, URLs, codes.
        NSArray<NSArray<NSString *> *> *leakCases = @[
            @[@"access_token=FAKEVALUE123", @"FAKEVALUE123"],
            @[@"client_secret: FAKEVALUE123", @"FAKEVALUE123"],
            @[@"signing_key=FAKEVALUE123", @"FAKEVALUE123"],
            @[@"sig=FAKEVALUE123", @"FAKEVALUE123"],
            @[@"signature=FAKEVALUE123", @"FAKEVALUE123"],
            @[@"session=FAKEVALUE123", @"FAKEVALUE123"],
            @[@"auth=FAKEVALUE123", @"FAKEVALUE123"],
            @[@"json:ghraw:https://example.com/x?access_token=FAKEVALUE123",
              @"FAKEVALUE123"],
            @[@"Authorization: Token FAKEVALUE123", @"FAKEVALUE123"],
            @[@"Authorization: Digest username=x, response=FAKEVALUE123",
              @"FAKEVALUE123"],
            @[@"Authorization FAKEVALUE123", @"FAKEVALUE123"],
            @[@"{'access_token': 'FAKEVALUE123'}", @"FAKEVALUE123"],
            @[@"password='FAKE VALUE 123'", @"FAKE VALUE"],
            @[@"token=\"FAKE VALUE 123\"", @"FAKE VALUE"],
            @[@"Cookie FAKEVALUE123", @"FAKEVALUE123"],
            @[@"X-Api-Key FAKEVALUE123", @"FAKEVALUE123"],
            @[@"see //example.com/private/FAKEVALUE123 end",
              @"FAKEVALUE123"],
            @[@"see example.com/private/FAKEVALUE123?x=1 end",
              @"FAKEVALUE123"],
            @[@"see http://[2001:db8::1]/private/FAKEVALUE123 end",
              @"FAKEVALUE123"],
            @[@"(see https://example.com/a_(b)/FAKEVALUE123) end",
              @"FAKEVALUE123"],
            @[@"see \"https://example.com/my path/FAKEVALUE123\" end",
              @"FAKEVALUE123"],
            @[@"解锁码：FAKECODE123", @"FAKECODE123"],
            @[@"兑换码 FAKECODE123", @"FAKECODE123"],
            @[@"激活码=FAKECODE123", @"FAKECODE123"],
            @[@"设备码：FAKECODE123", @"FAKECODE123"],
            @[@"unlock code is FAKECODE123", @"FAKECODE123"],
            @[@"code ABCD-EFGH-IJKL-MNOP", @"ABCD-EFGH"],
            @[@"udid 00008110001A2B3C4D5E6F70", @"00008110001A"],
            @[@"udid 00008110001A2B3C4D5E6F7", @"00008110001A"],
            @[@"key gsk_FAKEVALUE123456", @"gsk_FAKE"],
            @[@"key hf_FAKEVALUE123456", @"hf_FAKE"],
            @[@"key glpat-FAKEVALUE123456", @"glpat-FAKE"],
            @[@"key npm_FAKEVALUE123456", @"npm_FAKE"],
            @[@"key xai-FAKEVALUE123456", @"xai-FAKE"],
            @[@"key ASIAFAKEVALUE12345", @"ASIAFAKE"],
            @[@"bot 123456789:AAFAKEVALUE1234567890abcdefghi",
              @"AAFAKEVALUE"],
        ];
        for (NSArray<NSString *> *testCase in leakCases) {
            NSString *scrubbed =
                LCUpdaterDiagnosticsScrubbedText(testCase[0]);
            CHECK(!LCContains(scrubbed, testCase[1]),
                  "diagnostics leak case scrubbed");
            CHECK([LCUpdaterDiagnosticsScrubbedText(scrubbed)
                      isEqualToString:scrubbed],
                  "diagnostics scrub idempotent");
        }
        CHECK(LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"author: someone error code: 404"),
                  @"author: someone"),
              "prose author preserved");
        CHECK(LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"source github.com/owner/repo ok"),
                  @"github.com/owner/repo"),
              "github owner/repo preserved");
        // Exact secrets: JSON-escaped spelling removed; settings
        // sanitized with secrets; credential keys and secret keys.
        NSString *secret = @"FAKE\"SECRET\\123";
        NSString *escaped = LCUpdaterDiagnosticsScrubbedTextWithSecrets(
            @"value FAKE\\\"SECRET\\\\123 end", @[secret]);
        CHECK(!LCContains(escaped, @"SECRET"),
              "json-escaped exact secret scrubbed");
        NSDictionary *settings =
            LCUpdaterDiagnosticsSanitizedSettingsWithSecrets(
                @{@"enabled": @YES,
                  @"authToken": @"FAKEVALUE123",
                  @"session_id": @"FAKEVALUE123",
                  @"unlockCode": @"FAKEVALUE123",
                  @"cookie": @"FAKEVALUE123",
                  @"verification": @"FAKEVALUE123",
                  @"author": @"someone",
                  @"nested": @{@"note": @"FAKEVALUE123",
                               @"FAKEVALUE123": @"x"}},
                @{@"enabled": [NSNumber class],
                  @"authToken": [NSString class],
                  @"session_id": [NSString class],
                  @"unlockCode": [NSString class],
                  @"cookie": [NSString class],
                  @"verification": [NSString class],
                  @"author": [NSString class],
                  @"nested": [NSDictionary class]},
                @[@"FAKEVALUE123"]);
        NSString *settingsText = settings.description;
        CHECK(!LCContains(settingsText, @"FAKEVALUE123") &&
              LCContains(settingsText, @"someone"),
              "settings secrets and credential keys dropped");

        // --- camelCase credential names and session cores.
        NSString *camel = LCUpdaterDiagnosticsScrubbedText(
            @"refreshToken=leak1 authToken: leak2 secretKey=leak3 "
            @"tokenValue=leak4 passwordHash=leak5 sessionId=leak6 "
            @"cookieValue=leak7 accessKeyId=leak8 AccountKey=leak9 "
            @"SharedAccessSignature=leak10 myRefreshTokenValue=leak11 "
            @"userPasswordHash=leak12");
        CHECK(!LCContains(camel, @"leak"),
              "camelCase credential names scrubbed");
        NSString *sessionNames = LCUpdaterDiagnosticsScrubbedText(
            @"PHPSESSID=leakA JSESSIONID=leakB connect.sid=leakC "
            @"_csrf=leakD passphrase=leakE csrf_token=leakF");
        CHECK(!LCContains(sessionNames, @"leak"),
              "session and csrf credential names scrubbed");
        NSString *bareCode = LCUpdaterDiagnosticsScrubbedText(
            @"code=UNLOCK99 error code: 404 author: Jane "
            @"authenticate: yes tokenize: no secretary: x");
        CHECK(!LCContains(bareCode, @"UNLOCK99") &&
              LCContains(bareCode, @"error code: 404") &&
              LCContains(bareCode, @"author: Jane") &&
              LCContains(bareCode, @"authenticate: yes"),
              "bare code= scrubbed, prose code/author preserved");
        NSString *quotedCamel = LCUpdaterDiagnosticsScrubbedText(
            @"\"refreshToken\": \"leak with spaces\" "
            @"code = 'leak too'");
        CHECK(!LCContains(quotedCamel, @"leak"),
              "quoted camelCase and code assignments scrubbed");

        // --- Review leaks: more credential names, *Key
        // compounds, all-caps/underscore/dotted spellings, PEM
        // blocks, escaped quotes, space/prose forms, numeric
        // values under secret keys.
        NSArray<NSArray<NSString *> *> *moreLeaks = @[
            @[@"passcode=leakA1", @"leakA1"],
            @[@"passCode: leakA2", @"leakA2"],
            @[@"otp=123456", @"123456"],
            @[@"{\"otp\":123456}", @"123456"],
            @[@"loginCode=leakA3", @"leakA3"],
            @[@"smsCode: leakA4", @"leakA4"],
            @[@"oneTimeCode=leakA5", @"leakA5"],
            @[@"pin=1234", @"1234"],
            @[@"sid=leakA6", @"leakA6"],
            @[@"sessid=leakA7", @"leakA7"],
            @[@"xsrf=leakA8", @"leakA8"],
            @[@"licenseKey=leakB1", @"leakB1"],
            @[@"encryptionKey: leakB2", @"leakB2"],
            @[@"masterKey=leakB3", @"leakB3"],
            @[@"consumerKey=leakB4", @"leakB4"],
            @[@"sshKey=leakB5", @"leakB5"],
            @[@"activationKey=leakB6", @"leakB6"],
            @[@"productKey=leakB7", @"leakB7"],
            @[@"license_key=leakB8", @"leakB8"],
            @[@"ACCESSTOKEN=leakC1", @"leakC1"],
            @[@"_refreshToken=leakC2", @"leakC2"],
            @[@"_token=leakC3", @"leakC3"],
            @[@"__secret=leakC4", @"leakC4"],
            @[@"\"_token\": \"leakC5\"", @"leakC5"],
            @[@"session.id=leakC6", @"leakC6"],
            @[@"session.id: leakC7", @"leakC7"],
            @[@"2faSecret=leakC8", @"leakC8"],
            @[@"refreshToken leakD1value", @"leakD1value"],
            @[@"password is leakD2value", @"leakD2value"],
            @[@"password: word1leak word2leak", @"word2leak"],
            @[@"password: word1leak word2leak", @"word1leak"],
            @[@"passphrase: word1leak word2leak", @"word2leak"],
            @[@"otp is 654321", @"654321"],
            @[@"pin 9876", @"9876"],
            @[@"licenseKey leakD3value", @"leakD3value"],
        ];
        for (NSArray<NSString *> *testCase in moreLeaks) {
            NSString *scrubbed =
                LCUpdaterDiagnosticsScrubbedText(testCase[0]);
            CHECK(!LCContains(scrubbed, testCase[1]),
                  "review leak case scrubbed");
            CHECK([LCUpdaterDiagnosticsScrubbedText(scrubbed)
                      isEqualToString:scrubbed],
                  "review leak scrub idempotent");
        }
        // PEM private key block: header, body and footer all go.
        NSString *pem = LCUpdaterDiagnosticsScrubbedText(
            @"key follows\n"
            @"-----BEGIN RSA PRIVATE KEY-----\n"
            @"MIIEowIBAAKCAQEAleakpemBODYleakpemBODY\n"
            @"leakpemBODYleakpemBODYleakpemBODY\n"
            @"-----END RSA PRIVATE KEY-----\n"
            @"done");
        CHECK(!LCContains(pem, @"leakpem") &&
              !LCContains(pem, @"PRIVATE KEY") &&
              LCContains(pem, @"done"),
              "PEM private key block scrubbed");
        NSString *pemOpen = LCUpdaterDiagnosticsScrubbedText(
            @"-----BEGIN PRIVATE KEY-----\nleakpemBODY");
        CHECK(!LCContains(pemOpen, @"leakpem"),
              "unterminated PEM block scrubbed");
        // Escaped quote inside a quoted value must not leave
        // the tail behind.
        NSString *escapedQuote = LCUpdaterDiagnosticsScrubbedText(
            @"password=\"leak\\\"tailleak\" end");
        CHECK(!LCContains(escapedQuote, @"leak"),
              "escaped quote in quoted value scrubbed whole");
        NSString *escapedSingle = LCUpdaterDiagnosticsScrubbedText(
            @"password='leak\\'tailleak' end");
        CHECK(!LCContains(escapedSingle, @"leak"),
              "escaped single quote in quoted value scrubbed whole");
        NSString *unterminated = LCUpdaterDiagnosticsScrubbedText(
            @"token=\"leakunterminated tail");
        CHECK(!LCContains(unterminated, @"leak"),
              "unterminated quoted value scrubbed to end of line");
        // Prose that merely mentions credentials stays readable.
        NSString *prose = LCUpdaterDiagnosticsScrubbedText(
            @"token expired, session ended, author: Jane, "
            @"error code: 404");
        CHECK(LCContains(prose, @"token expired") &&
              LCContains(prose, @"session ended") &&
              LCContains(prose, @"author: Jane") &&
              LCContains(prose, @"error code: 404"),
              "credential prose preserved");
        // Settings: secret keys drop at any depth whatever the
        // value type — numeric OTP/PIN included — and *Key
        // compounds / csrf / passphrase / sid / xsrf drop too.
        NSDictionary *secretSettings =
            LCUpdaterDiagnosticsSanitizedSettings(
                @{@"otp": @123456,
                  @"pin": @9876,
                  @"licenseKey": @"leakE1",
                  @"csrf": @"leakE2",
                  @"passphrase": @"leakE3",
                  @"passcode": @"leakE4",
                  @"sid": @"leakE5",
                  @"xsrf": @"leakE6",
                  @"ACCESSTOKEN": @"leakE7",
                  @"nested": @{@"otp": @111222,
                               @"masterKey": @333444,
                               @"note": @"keepme"}},
                @{@"otp": [NSNumber class],
                  @"pin": [NSNumber class],
                  @"licenseKey": [NSString class],
                  @"csrf": [NSString class],
                  @"passphrase": [NSString class],
                  @"passcode": [NSString class],
                  @"sid": [NSString class],
                  @"xsrf": [NSString class],
                  @"ACCESSTOKEN": [NSString class],
                  @"nested": [NSDictionary class]});
        NSString *secretText = secretSettings.description;
        CHECK(!LCContains(secretText, @"123456") &&
              !LCContains(secretText, @"9876") &&
              !LCContains(secretText, @"leakE") &&
              !LCContains(secretText, @"111222") &&
              !LCContains(secretText, @"333444") &&
              LCContains(secretText, @"keepme"),
              "numeric and *Key secret settings dropped");

        // --- B3: encoded forms must not slip past redaction.
        // Whole percent-encoded URL: no literal :// ? = for the
        // URL/assignment passes, yet trivially decodable.
        NSString *encodedURL = LCUpdaterDiagnosticsScrubbedText(
            @"fetch https%3A%2F%2Fsrc.example.com%2Fa.json"
            @"%3Fcode%3DSECRET99 failed");
        CHECK(!LCContains(encodedURL, @"SECRET99") &&
              !LCContains(encodedURL, @"a.json") &&
              LCContains(encodedURL, @"https://src.example.com"),
              "percent-encoded url reduced to host");
        NSString *encodedLower = LCUpdaterDiagnosticsScrubbedText(
            @"fetch https%3a%2f%2fsrc.example.com%2fa.json"
            @"%3ftoken%3dSECRET99 failed");
        CHECK(!LCContains(encodedLower, @"SECRET99"),
              "lowercase percent-encoded url scrubbed");
        NSString *doubleEncoded = LCUpdaterDiagnosticsScrubbedText(
            @"fetch https%253A%252F%252Fsrc.example.com%252Fa.json"
            @"%253Fcode%253DSECRET99 failed");
        CHECK(!LCContains(doubleEncoded, @"SECRET99"),
              "double percent-encoded url scrubbed");
        // Quadruple-encoded assignment: judged by its final
        // decoded form, not left encoded after a few rounds.
        NSString *quadEncoded = LCUpdaterDiagnosticsScrubbedText(
            @"retry token%2525253DSECRET99 later");
        CHECK(!LCContains(quadEncoded, @"SECRET99") &&
              !LCContains(quadEncoded, @"%2525253D"),
              "quadruple percent-encoded assignment scrubbed");
        NSString *encodedAssign = LCUpdaterDiagnosticsScrubbedText(
            @"retry token%3DSECRET99 later");
        CHECK(!LCContains(encodedAssign, @"SECRET99"),
              "percent-encoded assignment scrubbed");
        NSString *encodedUnlock = LCUpdaterDiagnosticsScrubbedText(
            @"unlock%20code%20SECRET99 redeemed");
        CHECK(!LCContains(encodedUnlock, @"SECRET99"),
              "percent-encoded unlock label scrubbed");
        // B3-1: decoded bare shapes — Basic base64, a bare
        // grouped unlock code, a known token shape — and a
        // partially encoded exact secret, whose decoded form
        // is the saved value itself.
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"auth Basic%20dXNlcjpwYXNz end"),
                  @"dXNlcjpwYXNz"),
              "percent-encoded Basic base64 scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"redeemed %41%42%43%44%2D%31%32%33%34 ok"),
                  @"%41%42%43%44"),
              "percent-encoded bare grouped code scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"key ghp%5F1234567890abcdefghij1234567890abcd end"),
                  @"ghp%5F"),
              "percent-encoded known token shape scrubbed");
        NSString *partialSecret =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"value hunt%65r2hunter2 end",
                @[@"hunter2hunter2"]);
        CHECK(!LCContains(partialSecret, @"hunt%65r2") &&
              LCContains(partialSecret, @"***"),
              "partially percent-encoded exact secret scrubbed");
        // Encoded prose and ordinary text survive.
        NSString *encodedProse = LCUpdaterDiagnosticsScrubbedText(
            @"hello%20world name%3DJohn coverage 100%25 done "
            @"Basic%20authentication%20enabled on 2026%2D12%2D25");
        CHECK(LCContains(encodedProse, @"hello%20world") &&
              LCContains(encodedProse, @"name%3DJohn") &&
              LCContains(encodedProse, @"100%25") &&
              LCContains(encodedProse,
                         @"Basic%20authentication%20enabled") &&
              LCContains(encodedProse, @"2026%2D12%2D25"),
              "percent-encoded prose preserved");
        CHECK(LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"see https://example.com/docs/page for help"),
                  @"https://example.com"),
              "normal url still host-only");
        // Bare Basic base64, with and without padding/label case.
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"auth Basic dXNlcjpwYXNzd29yZA== end"),
                  @"dXNlcjpwYXNzd29yZA"),
              "bare Basic base64 scrubbed");
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"basic dXNlcjpwYXNz end"), @"dXNlcjpwYXNz"),
              "lowercase basic base64 scrubbed");
        CHECK(LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"Basic authentication is enabled"),
                  @"Basic authentication is enabled"),
              "Basic prose preserved");
        // Bare two-group unlock-style code; dates/versions stay.
        CHECK(!LCContains(LCUpdaterDiagnosticsScrubbedText(
                  @"redeemed ABCD-1234 ok"), @"ABCD-1234"),
              "two-group unlock code scrubbed");
        NSString *dates = LCUpdaterDiagnosticsScrubbedText(
            @"on 2026-12-25 version 2.1-beta.5 build 1234");
        CHECK(LCContains(dates, @"2026-12-25") &&
              LCContains(dates, @"2.1-beta.5"),
              "dates and versions preserved");
        // Exact-secret encoded spellings: base64 (padded,
        // unpadded, URL-safe), full \u escape either hex case,
        // lowercase percent-hex, every-byte percent-encoding.
        NSString *exactSecret = @"hunter2hunter2";
        NSArray<NSString *> *spellings = @[
            @"aHVudGVyMmh1bnRlcjI=",          // base64 padded
            @"aHVudGVyMmh1bnRlcjI",           // base64 unpadded
            @"\\u0068\\u0075\\u006e\\u0074\\u0065\\u0072\\u0032\\u0068\\u0075\\u006e\\u0074\\u0065\\u0072\\u0032",
            @"\\u0068\\u0075\\u006E\\u0074\\u0065\\u0072\\u0032\\u0068\\u0075\\u006E\\u0074\\u0065\\u0072\\u0032",
            @"%68%75%6e%74%65%72%32%68%75%6e%74%65%72%32",
            @"%68%75%6E%74%65%72%32%68%75%6E%74%65%72%32",
        ];
        for (NSString *spelling in spellings) {
            NSString *scrubbed =
                LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                    [NSString stringWithFormat:@"value %@ end",
                        spelling],
                    @[exactSecret]);
            CHECK(!LCContains(scrubbed, spelling) &&
                  LCContains(scrubbed, @"***"),
                  "encoded exact-secret spelling scrubbed");
        }
        // URL-safe base64 differs when the secret encodes to
        // '+'/'/': "\x3f\x3f>>" -> "Pz8+Pg==" / "Pz8-Pg==".
        NSString *urlSafe = LCUpdaterDiagnosticsScrubbedTextWithSecrets(
            @"value Pz8-Pg== and Pz8-Pg end", @[@"\x3f\x3f>>"]);
        CHECK(!LCContains(urlSafe, @"Pz8-Pg"),
              "url-safe base64 exact secret scrubbed");
        NSString *lowerPercent =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"value a%2fb%3dc end", @[@"a/b=c"]);
        CHECK(!LCContains(lowerPercent, @"a%2fb"),
              "lowercase percent-hex exact secret scrubbed");
        // Idempotent on the new passes too.
        NSString *encodedOnce = LCUpdaterDiagnosticsScrubbedText(
            @"https%3A%2F%2Fsrc.example.com%2Fa%3Fcode%3DSECRET99 "
            @"Basic dXNlcjpwYXNz ABCD-1234");
        CHECK([LCUpdaterDiagnosticsScrubbedText(encodedOnce)
                  isEqualToString:encodedOnce],
              "encoded-form scrub idempotent");

        // Hex, folded base64, partial \u, and encoded
        // tokens judged decoded (offset embedding).
        NSString *hexScrubbed =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"value 68756e7465723268756e74657232 and "
                @"68756E7465723268756E74657232 end",
                @[exactSecret]);
        CHECK(!LCContains(hexScrubbed, @"68756"),
              "hex exact secret scrubbed either case");
        NSString *longSecret =
            @"hunter2hunter2hunter2hunter2hunter2hunter2"
            @"hunter2hunter2";
        NSString *foldedReal =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"aHVudGVyMmh1bnRlcjJodW50ZXIyaHVudGVyMmh1"
                @"bnRlcjJodW50ZXIyaHVudGVy\n"
                @"Mmh1bnRlcjI=",
                @[longSecret]);
        CHECK(!LCContains(foldedReal, @"aHVudGVy") &&
              !LCContains(foldedReal, @"Mmh1bnRlcjI="),
              "folded base64 exact secret scrubbed");
        NSString *partialUnicode =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"value hunter2hunter\\u0032 end",
                @[exactSecret]);
        CHECK(!LCContains(partialUnicode, @"hunter2"),
              "partial unicode escape scrubbed");
        NSString *offsetBase64 =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"value eHhodW50ZXIyaHVudGVyMnl5 end",
                @[exactSecret]);
        CHECK(!LCContains(offsetBase64, @"eHhodW50"),
              "offset-embedded base64 secret scrubbed");
        NSString *encodedProseNoSecret =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"value aGVsbG8gd29ybGQ= and "
                @"48656c6c6f576f726c64 end",
                @[exactSecret]);
        CHECK(LCContains(encodedProseNoSecret, @"aGVsbG8gd29ybGQ=") &&
              LCContains(encodedProseNoSecret, @"48656c6c6f576f726c64"),
              "encoded prose without secret preserved");
        // Offset-embedded encoded secret behind a name=
        // prefix (the common echo shape) scrubs too, while
        // the same prefix on encoded prose stays.
        NSString *prefixedOffset =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"value k=eHhodW50ZXIyaHVudGVyMnl5 end",
                @[exactSecret]);
        CHECK(!LCContains(prefixedOffset, @"eHhodW50"),
              "prefixed offset-embedded base64 secret scrubbed");
        NSString *prefixedProse =
            LCUpdaterDiagnosticsScrubbedTextWithSecrets(
                @"value k=aGVsbG8gd29ybGQ= end",
                @[exactSecret]);
        CHECK(LCContains(prefixedProse, @"k=aGVsbG8gd29ybGQ="),
              "prefixed encoded prose preserved");

        // Compound/camel code names and array values.
        NSString *compoundCode = LCUpdaterDiagnosticsScrubbedText(
            @"error_code: ERR123456 status-code: 404 "
            @"errorCode: XYZ987654 decode: DEC123456 "
            @"\"tokens\": [\"leakA1\", \"leakB2\"] "
            @"\"codes\": [\"leakC3\"] myTokens: leakD4");
        CHECK(!LCContains(compoundCode, @"ERR123456") &&
              LCContains(compoundCode, @"decode: DEC123456"),
              "compound code scrubbed, decode preserved");
        CHECK(!LCContains(compoundCode, @"XYZ987654") &&
              LCContains(compoundCode, @"status-code: 404") &&
              !LCContains(compoundCode, @"leakA1") &&
              !LCContains(compoundCode, @"leakB2") &&
              !LCContains(compoundCode, @"leakC3") &&
              !LCContains(compoundCode, @"leakD4"),
              "camel code, array values, camel plural scrubbed");

        // Nested object values: the scalar passes stopped at
        // the "{" and left every member readable.
        NSString *nestedObject = LCUpdaterDiagnosticsScrubbedText(
            @"{\"token\":{\"value\":\"leakObj1\"},\"x\":2} "
            @"{\"access_token\": {\"value\": \"leakObj2\"}} "
            @"{\"refreshToken\":{\"a\":{\"b\":\"leakObj3\"}}}");
        CHECK(!LCContains(nestedObject, @"leakObj1") &&
              !LCContains(nestedObject, @"leakObj2") &&
              !LCContains(nestedObject, @"leakObj3") &&
              LCContains(nestedObject, @"\"x\":2"),
              "nested object credential values scrubbed whole");
        NSString *nestedKept = LCUpdaterDiagnosticsScrubbedText(
            @"{\"author\":{\"name\":\"Jane\"},"
            @"\"note\":{\"value\":\"keepme\"}}");
        CHECK(LCContains(nestedKept, @"Jane") &&
              LCContains(nestedKept, @"keepme"),
              "non-credential object values preserved");
        CHECK([LCUpdaterDiagnosticsScrubbedText(nestedObject)
                  isEqualToString:nestedObject],
              "nested object scrub idempotent");

        // B3-m4: nested arrays scrub whole (balanced), for
        // snake, explicit and camel credential names; the
        // old first-']' regex leaked the second sub-array.
        NSString *nestedArray = LCUpdaterDiagnosticsScrubbedText(
            @"{\"tokens\":[[\"a\"],[\"FAKEARRAY1\"]],\"x\":2} "
            @"{\"codes\":[[[\"FAKEARRAY2\"]]]} "
            @"{\"refreshToken\":[[\"FAKEARRAY3\"]]} "
            @"{\"author\":[\"Jane\",[\"keepme\"]]}");
        CHECK(!LCContains(nestedArray, @"FAKEARRAY1") &&
              !LCContains(nestedArray, @"FAKEARRAY2") &&
              !LCContains(nestedArray, @"FAKEARRAY3") &&
              LCContains(nestedArray, @"\"x\":2") &&
              LCContains(nestedArray, @"Jane") &&
              LCContains(nestedArray, @"keepme"),
              "nested array credential values scrubbed whole");
        CHECK([LCUpdaterDiagnosticsScrubbedText(nestedArray)
                  isEqualToString:nestedArray],
              "nested array scrub idempotent");
        NSString *unterminatedArray =
            LCUpdaterDiagnosticsScrubbedText(
                @"log {\"tokens\":[[\"FAKEARRAY4\"");
        CHECK(!LCContains(unterminatedArray, @"FAKEARRAY4"),
              "unterminated credential array scrubbed to end");

        // Shared secret-spelling encoder: the diagnostics set
        // (NO) and the provider-error set (YES) differ only by
        // the unreserved-allowed percent spelling.
        NSArray<NSString *> *diagSpellings =
            LCUpdaterSecretSpellings(@"sk-abc.def~ghi/jkl", NO);
        NSArray<NSString *> *providerSpellings =
            LCUpdaterSecretSpellings(@"sk-abc.def~ghi/jkl", YES);
        CHECK([diagSpellings containsObject:@"sk-abc.def~ghi/jkl"] &&
              [diagSpellings containsObject:
                  @"sk%2Dabc%2Edef%7Eghi%2Fjkl"] &&
              ![diagSpellings containsObject:
                  @"sk-abc.def~ghi%2Fjkl"] &&
              [providerSpellings containsObject:
                  @"sk-abc.def~ghi%2Fjkl"] &&
              [providerSpellings containsObject:
                  @"sk%2Dabc%2Edef%7Eghi%2Fjkl"],
              "secret spellings differ only by unreserved percent");
        BOOL longestFirst = YES;
        for (NSUInteger i = 1; i < providerSpellings.count; i++) {
            if (providerSpellings[i].length >
                providerSpellings[i - 1].length) {
                longestFirst = NO;
            }
        }
        CHECK(longestFirst, "secret spellings longest first");

        if (failures) {
            fprintf(stderr, "%d diagnostics policy test(s) failed\n",
                    failures);
            return 1;
        }
        printf("Diagnostics policy tests passed\n");
    }
    return 0;
}
