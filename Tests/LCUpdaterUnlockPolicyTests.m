// LCAppUpdater — locked source unlock protocol tests.
#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterUnlockPolicy.h"

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// Status-less convenience (treated as HTTP 200); production redeem
/// must use the status-aware variant.
static BOOL LCUpdaterParseUnlockResponse(NSData *data, NSString **message) {
    return LCUpdaterParseUnlockResponseWithStatus(data, 200, message);
}

static int failures = 0;
static void Check(BOOL condition, NSString *name) {
    if (!condition) {
        failures++;
        fprintf(stderr, "FAIL: %s\n", name.UTF8String);
    }
}
static NSData *JSON(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}

int main(void) {
    @autoreleasepool {
        Check(LCUpdaterSourceAppIsLocked(@{@"lock": @"1"}), @"lock string 1");
        Check(LCUpdaterSourceAppIsLocked(@{@"lock": @1}), @"lock number 1");
        Check(LCUpdaterSourceAppIsLocked(@{@"locked": @"true"}), @"locked true");
        Check(!LCUpdaterSourceAppIsLocked(@{@"lock": @"0"}), @"lock 0");
        Check(!LCUpdaterSourceAppIsLocked(@{}), @"no lock key");
        Check(!LCUpdaterSourceAppIsLocked(nil), @"nil dict");

        NSURL *redeem = LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"https://xt.example.com/unlock.php?udid="],
            @"00008110-000A1B2C3D4E5F60", @"ABC 123");
        Check([redeem.absoluteString isEqualToString:
            @"https://xt.example.com/unlock.php?udid=00008110-000A1B2C3D4E5F60&code=ABC%20123"],
            @"redeem fills udid= and appends code");

        NSURL *bare = LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"https://h.example.com/unlock"],
            @"UDID1", @"CODE1");
        Check([bare.absoluteString isEqualToString:
            @"https://h.example.com/unlock?udid=UDID1&code=CODE1"],
            @"redeem bare URL");

        Check(LCUpdaterUnlockRedeemURL(nil, @"u", @"c") == nil, @"nil unlock URL");
        Check(LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"https://h/u"], @" ", @"c") == nil, @"blank udid");
        Check(LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"file:///etc/passwd"], @"u", @"c") == nil,
            @"non-http rejected");
        Check(LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"http://h.example.com/unlock.php?udid="],
            @"u", @"c") == nil,
            @"http redeem rejected (UDID/code never in clear)");

        // '+' and query delimiters are strict-encoded in both values,
        // so a PHP backend cannot decode '+' as a space or split the
        // value at '&'/'='/'#'.
        NSURL *plus = LCUpdaterUnlockRedeemURL(
            [NSURL URLWithString:@"https://h.example.com/unlock.php?udid=&x=1"],
            @"UD+ID/1", @"A+B&C=D#E%F");
        Check([plus.absoluteString isEqualToString:
            @"https://h.example.com/unlock.php?udid=UD%2BID%2F1&x=1&code=A%2BB%26C%3DD%23E%25F"],
            @"redeem strict-encodes + and delimiters");

        NSURL *appended = LCUpdaterURLByAppendingUDID(
            [NSURL URLWithString:@"https://h/appstore"], @"UDID1");
        Check([appended.absoluteString isEqualToString:
            @"https://h/appstore?udid=UDID1"], @"append udid");
        NSURL *replaced = LCUpdaterURLByAppendingUDID(
            [NSURL URLWithString:@"https://h/appstore?udid=OLD"], @"NEW");
        Check([replaced.absoluteString isEqualToString:
            @"https://h/appstore?udid=NEW"], @"stale udid replaced");
        NSURL *filled = LCUpdaterURLByAppendingUDID(
            [NSURL URLWithString:@"https://h/appstore?udid=&a=b"], @"NEW");
        Check([filled.absoluteString isEqualToString:
            @"https://h/appstore?udid=NEW&a=b"], @"empty udid replaced");
        NSURL *dupes = LCUpdaterURLByAppendingUDID(
            [NSURL URLWithString:@"https://h/appstore?UDID=OLD&udid=OLDER"],
            @"N+EW");
        Check([dupes.absoluteString isEqualToString:
            @"https://h/appstore?udid=N%2BEW"],
            @"duplicate udids collapse, + encoded");

        // Exact authorization identity: variants never share a key.
        NSString *exact = LCUpdaterUnlockAuthorizationKey(
            [NSURL URLWithString:@"https://example.com/appstore"]);
        Check([exact isEqualToString:@"unlock:v1:https://example.com/appstore"],
            @"authorization key shape");
        Check([exact isEqualToString:LCUpdaterUnlockAuthorizationKey(
            [NSURL URLWithString:@"https://EXAMPLE.com:443/appstore"])],
            @"host case and default port normalize");
        Check(![exact isEqualToString:LCUpdaterUnlockAuthorizationKey(
            [NSURL URLWithString:@"https://www.example.com/appstore"])],
            @"www variant is a different authorization");
        Check(![exact isEqualToString:LCUpdaterUnlockAuthorizationKey(
            [NSURL URLWithString:@"https://proxy.example.com/https://example.com/appstore"])],
            @"proxy variant is a different authorization");
        Check(![exact isEqualToString:LCUpdaterUnlockAuthorizationKey(
            [NSURL URLWithString:@"https://example.com:8443/appstore"])],
            @"non-default port is a different authorization");
        Check(![exact isEqualToString:LCUpdaterUnlockAuthorizationKey(
            [NSURL URLWithString:@"https://example.com/appstore?token=1"])],
            @"query is part of the exact identity");
        Check(LCUpdaterUnlockAuthorizationKey(
            [NSURL URLWithString:@"http://example.com/appstore"]) == nil,
            @"http source can never be authorized");
        Check(LCUpdaterUnlockAuthorizationKey(
            [NSURL URLWithString:@"https://user:pass@example.com/appstore"]) == nil,
            @"userinfo refused in authorization identity");

        // Http-configured locked source: authorization binds to
        // the https variant and the ?udid= fetch upgrades scheme,
        // instead of authorizing nothing and consuming the code.
        Check([LCUpdaterUnlockAuthorizationKeyForSourceURL(
                   [NSURL URLWithString:@"http://example.com/appstore"])
                  isEqualToString:exact],
              @"http source authorizes via https variant key");
        Check([LCUpdaterUnlockAuthorizationKeyForSourceURL(
                   [NSURL URLWithString:@"http://example.com:80/appstore"])
                  isEqualToString:exact],
              @"http default port drops in https variant key");
        Check([LCUpdaterUnlockHTTPSVariantURL(
                   [NSURL URLWithString:@"http://example.com:8080/appstore?a=b"])
                  .absoluteString
                  isEqualToString:@"https://example.com:8080/appstore?a=b"],
              @"https variant keeps non-default port and query");
        Check([LCUpdaterUnlockFetchURL(
                   [NSURL URLWithString:@"http://example.com/appstore"],
                   @"UDID1").absoluteString
                  isEqualToString:@"https://example.com/appstore?udid=UDID1"],
              @"unlock fetch upgrades http and appends udid");
        Check(LCUpdaterUnlockAuthorizationKeyForSourceURL(
                  [NSURL URLWithString:@"https://user:pass@example.com/appstore"]) == nil,
              @"userinfo source cannot be authorized (redeem refused first)");
        Check(LCUpdaterUnlockFetchURL(
                  [NSURL URLWithString:@"ftp://example.com/appstore"],
                  @"UDID1") == nil,
              @"non-http(s) source has no unlock fetch URL");
        Check(LCUpdaterUnlockFetchURL(
                  [NSURL URLWithString:@"https://example.com/appstore"],
                  @" ") == nil,
              @"blank udid has no unlock fetch URL");

        // U1: a ysign refetch derived from an http-configured
        // source (signature already stripped, other query kept)
        // is rebuilt as an unlock fetch: https variant + udid,
        // never http without the UDID (locked payload poisoning
        // the unlocked cache).
        Check([LCUpdaterUnlockFetchURL(
                   [NSURL URLWithString:
                       @"http://example.com/appstore?channel=paid"],
                   @"UDID1").absoluteString
                  isEqualToString:
                      @"https://example.com/appstore?channel=paid&udid=UDID1"],
              @"ysign refetch upgrades http and carries udid");
        // A relative unlockURL resolves against the https
        // variant of an http-configured source, not http.
        NSURL *relativeUnlock = [NSURL
            URLWithString:@"/unlock.php?udid="
            relativeToURL:LCUpdaterUnlockHTTPSVariantURL(
                [NSURL URLWithString:
                    @"http://example.com/appstore"])].absoluteURL;
        Check([relativeUnlock.absoluteString
                  isEqualToString:
                      @"https://example.com/unlock.php?udid="],
              @"relative unlockURL resolves against https variant");

        // UDID-only recovery decision: target downloadable is
        // the proof; another locked app downloadable only
        // proves it when the target is absent.
        Check(LCUpdaterUnlockRecoveryShouldMark(YES, YES, NO),
              @"recovery marks when target app downloadable");
        Check(LCUpdaterUnlockRecoveryShouldMark(NO, NO, YES),
              @"recovery marks on locked app when target absent");
        Check(!LCUpdaterUnlockRecoveryShouldMark(YES, NO, YES),
              @"present locked target not marked on other app");
        Check(!LCUpdaterUnlockRecoveryShouldMark(YES, NO, NO),
              @"recovery marks nothing while still locked");
        Check(!LCUpdaterUnlockRecoveryShouldMark(NO, NO, NO),
              @"recovery marks nothing on empty payload");
        // Payload-level target identity: an exact bundle-ID
        // listing is the target; a name match only stands in
        // when no exact-bundle app is present, and only on a
        // blank-bundle listing.
        BOOL factsTargetPresent = NO;
        BOOL factsAnyLockedPresent = NO;
        Check(LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"bundleIdentifier": @"Com.Example.App",
                      @"name": @"Other",
                      @"locked": @YES, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"exact bundle downloadable marks recovery");
        // Two same-name apps: the exact-bundle target still
        // locked beside a downloadable same-named neighbour
        // (different bundle, and blank-bundle variant) must
        // not prove recovery — that false recovery gated
        // the redeem that would unlock the target.
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"bundleIdentifier": @"com.example.app",
                      @"name": @"Example",
                      @"locked": @YES, @"downloadable": @NO},
                    @{@"bundleIdentifier": @"com.other.app",
                      @"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"same-name downloadable neighbour does not mark");
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES},
                    @{@"bundleIdentifier": @"com.example.app",
                      @"name": @"Example",
                      @"locked": @YES, @"downloadable": @NO}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent,
              @"blank-bundle same-name does not outrank exact");
        // No exact-bundle app: a blank-bundle same-name
        // listing is the target stand-in.
        Check(LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @" example ",
                      @"locked": @YES, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"blank-bundle name match marks without exact");
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @YES, @"downloadable": @NO}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"blank-bundle name match still locked");
        // Blank-bundle name twins: the locked, still-
        // undownloadable listing beside a free downloadable
        // same-name twin is the still-locked target beside
        // its free twin — the free twin must not mark
        // recovery (either order, and with a blank target
        // bundle ID too).
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @YES, @"downloadable": @NO},
                    @{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"blank twins: free twin does not mark recovery");
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES},
                    @{@"name": @"Example",
                      @"locked": @YES, @"downloadable": @NO}],
                  nil, @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"blank twins, blank target bundle: no recovery");
        // A free downloadable blank-bundle name listing
        // alone, WITHOUT the known pre-state, proves
        // nothing: it was downloadable before any unlock.
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && !factsAnyLockedPresent,
              @"free blank-bundle name match alone marks nothing");
        // With the pre-state (Unlock is only offered for a
        // locked, undownloadable target), the same listing
        // is a server that dropped lock:"1" on unlock and
        // filled downloadURL: it proves recovery, so the
        // authorization persists instead of re-locking.
        // Blank target bundle ID too.
        Check(LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  YES, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && !factsAnyLockedPresent,
              @"free blank-bundle marks with locked pre-state");
        Check(LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES}],
                  nil, @"Example",
                  YES, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && !factsAnyLockedPresent,
              @"free blank-bundle, blank target bundle, pre-state");
        // The pre-state does not weaken the twin guard: a
        // locked undownloadable same-name twin beside the
        // free downloadable one is still the still-locked
        // target beside its free twin (either order).
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @YES, @"downloadable": @NO},
                    @{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  YES, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"pre-state: locked twin still blocks free twin");
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES},
                    @{@"name": @"Example",
                      @"locked": @YES, @"downloadable": @NO}],
                  nil, @"Example",
                  YES, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"pre-state: locked twin blocks, blank bundle");
        // Nor does it outrank an exact-bundle still-locked
        // target beside a free blank-bundle neighbour.
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES},
                    @{@"bundleIdentifier": @"com.example.app",
                      @"name": @"Example",
                      @"locked": @YES, @"downloadable": @NO}],
                  @"com.example.app", @"Example",
                  YES, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"pre-state: exact still-locked outranks free name");
        // A free listing that is not downloadable proves
        // nothing even with the pre-state.
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @NO, @"downloadable": @NO}],
                  @"com.example.app", @"Example",
                  YES, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && !factsAnyLockedPresent,
              @"pre-state: free undownloadable marks nothing");
        // Locked downloadable twin beside the locked
        // undownloadable one: the locked downloadable
        // listing is the proof.
        Check(LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"name": @"Example",
                      @"locked": @YES, @"downloadable": @NO},
                    @{@"name": @"Example",
                      @"locked": @YES, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  factsTargetPresent && factsAnyLockedPresent,
              @"blank twins: locked downloadable marks recovery");
        // A different-bundle same-name app alone is not the
        // target: absent, so only a locked downloadable app
        // could mark — this free one cannot.
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"bundleIdentifier": @"com.other.app",
                      @"name": @"Example",
                      @"locked": @NO, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  !factsTargetPresent && !factsAnyLockedPresent,
              @"different-bundle same-name is not target");
        // Target absent entirely: another locked app
        // downloadable still proves the source unlocked.
        Check(LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  @[@{@"bundleIdentifier": @"com.other.app",
                      @"name": @"Other",
                      @"locked": @YES, @"downloadable": @YES}],
                  @"com.example.app", @"Example",
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  !factsTargetPresent && factsAnyLockedPresent,
              @"locked downloadable marks when target absent");
        Check(!LCUpdaterUnlockRecoveryShouldMarkForAppFacts(
                  nil, nil, nil,
                  NO, &factsTargetPresent, &factsAnyLockedPresent) &&
                  !factsTargetPresent && !factsAnyLockedPresent,
              @"blank target and empty payload mark nothing");

        // Post-unlock rebind: name-only (blank bundle ID)
        // must prefer the locked-flagged candidate over a
        // free downloadable twin, and refuse ambiguity
        // instead of installing a twin.
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @NO, @"exactSource": @YES,
                    @"usable": @YES},
                  @{@"locked": @YES, @"exactSource": @YES,
                    @"usable": @YES},
              ], YES) == 1,
              @"rebind name-only prefers locked over free twin");
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @YES, @"exactSource": @YES,
                    @"usable": @YES},
                  @{@"locked": @NO, @"exactSource": @YES,
                    @"usable": @YES},
              ], YES) == 0,
              @"rebind name-only locked first stays chosen");
        // Locked target still undownloadable + free twin
        // usable: the twin is not installed in its place.
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @YES, @"exactSource": @YES,
                    @"usable": @NO},
                  @{@"locked": @NO, @"exactSource": @YES,
                    @"usable": @YES},
              ], YES) == -1,
              @"rebind name-only free twin of locked refused");
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @NO, @"exactSource": @YES,
                    @"usable": @YES},
                  @{@"locked": @NO, @"exactSource": @YES,
                    @"usable": @YES},
              ], YES) == -1,
              @"rebind name-only ambiguous free twins refused");
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @YES, @"exactSource": @YES,
                    @"usable": @YES},
                  @{@"locked": @YES, @"exactSource": @YES,
                    @"usable": @YES},
              ], YES) == -1,
              @"rebind name-only two locked twins refused");
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @YES, @"exactSource": @NO,
                    @"usable": @YES},
                  @{@"locked": @YES, @"exactSource": @YES,
                    @"usable": @YES},
              ], YES) == 1,
              @"rebind name-only exact source disambiguates");
        // Lock flag dropped on unlock: a single usable
        // name candidate is the target.
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @NO, @"exactSource": @YES,
                    @"usable": @YES},
              ], YES) == 0,
              @"rebind name-only single usable chosen");
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @YES, @"exactSource": @YES,
                    @"usable": @NO},
              ], YES) == -1,
              @"rebind nothing usable installs nothing");
        Check(LCUpdaterUnlockRebindCandidateIndex(nil, YES) == -1,
              @"rebind no candidates installs nothing");
        // Bundle-ID match: identity exact, first usable
        // wins with exact-source preference; a free
        // candidate is fine (same app, lock flag dropped).
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @NO, @"exactSource": @NO,
                    @"usable": @YES},
                  @{@"locked": @YES, @"exactSource": @YES,
                    @"usable": @YES},
              ], NO) == 1,
              @"rebind bundle match prefers exact source");
        Check(LCUpdaterUnlockRebindCandidateIndex(@[
                  @{@"locked": @NO, @"exactSource": @YES,
                    @"usable": @YES},
                  @{@"locked": @NO, @"exactSource": @YES,
                    @"usable": @YES},
              ], NO) == 0,
              @"rebind bundle match first usable wins");

        Check(LCUpdaterPayURLIsAllowed(
            [NSURL URLWithString:@"https://pay.example.com/buy"]), @"https pay allowed");
        Check(!LCUpdaterPayURLIsAllowed(
            [NSURL URLWithString:@"http://pay.example.com/buy"]), @"http pay refused");
        Check(!LCUpdaterPayURLIsAllowed(
            [NSURL URLWithString:@"alipay://pay"]), @"app-scheme pay refused");
        Check(!LCUpdaterPayURLIsAllowed(nil), @"nil pay refused");

        Check(!LCUpdaterUnlockRedirectIsAllowed(
            [NSURL URLWithString:@"https://h/unlock?udid=U&code=C"],
            [NSURL URLWithString:@"http://h/unlock?udid=U&code=C"]),
            @"redeem downgrade refused");
        Check(!LCUpdaterUnlockRedirectIsAllowed(
            [NSURL URLWithString:@"https://h/unlock?udid=U&code=C"],
            [NSURL URLWithString:@"https://other.example/unlock?udid=U&code=C"]),
            @"redeem cross-host refused");
        Check(LCUpdaterUnlockRedirectIsAllowed(
            [NSURL URLWithString:@"https://h/unlock?udid=U&code=C"],
            [NSURL URLWithString:@"https://h/unlock2?udid=U&code=C"]),
            @"redeem same-host https redirect allowed");
        Check(!LCUpdaterUnlockRedirectIsAllowed(
            [NSURL URLWithString:@"https://h/appstore?udid=U"],
            [NSURL URLWithString:@"http://cdn.example/appstore?udid=U"]),
            @"udid refresh downgrade refused");
        Check(LCUpdaterUnlockRedirectIsAllowed(
            [NSURL URLWithString:@"https://h/appstore"],
            [NSURL URLWithString:@"http://cdn.example/appstore"]),
            @"plain source redirect untouched");
        Check(!LCUpdaterUnlockRedirectIsAllowed(
            [NSURL URLWithString:@"https://h/appstore?udid=U"],
            [NSURL URLWithString:@"https://other.example/appstore?udid=U"]),
            @"udid cross-host refused");

        NSString *message = nil;
        NSData *ok = JSON(@"{\"code\":1,\"msg\":\"解锁成功\"}");
        Check(LCUpdaterParseUnlockResponse(ok, &message), @"code 1 success");
        Check([message isEqualToString:@"解锁成功"], @"success msg");
        NSData *bad = JSON(@"{\"code\":0,\"msg\":\"解锁码不存在\"}");
        Check(!LCUpdaterParseUnlockResponse(bad, &message), @"code 0 failure");
        Check([message isEqualToString:@"解锁码不存在"], @"failure msg");
        Check(!LCUpdaterParseUnlockResponse(nil, &message), @"nil data failure");
        Check(message == nil, @"nil data no msg");

        // HTTP status is part of success.
        Check(!LCUpdaterParseUnlockResponseWithStatus(ok, 500, &message),
              @"code 1 on HTTP 500 fails");
        Check(!LCUpdaterParseUnlockResponseWithStatus(ok, 404, &message),
              @"code 1 on HTTP 404 fails");
        Check(!LCUpdaterParseUnlockResponseWithStatus(ok, 0, &message),
              @"code 1 with no HTTP response fails");
        Check(LCUpdaterParseUnlockResponseWithStatus(ok, 201, &message),
              @"code 1 on HTTP 201 succeeds");

        // Negated messages never count, with or without a code.
        for (NSString *msg in @[@"不成功", @"未成功", @"解锁不成功",
                                @"兑换未成功", @"unsuccessful",
                                @"Unlock unsuccessful"]) {
            NSString *body = [NSString stringWithFormat:
                @"{\"msg\":\"%@\"}", msg];
            Check(!LCUpdaterParseUnlockResponse(JSON(body), &message),
                  [NSString stringWithFormat:@"negated msg-only fails: %@", msg]);
            NSString *coded = [NSString stringWithFormat:
                @"{\"code\":1,\"msg\":\"%@\"}", msg];
            Check(!LCUpdaterParseUnlockResponse(JSON(coded), &message),
                  [NSString stringWithFormat:@"code 1 with negated msg fails: %@", msg]);
        }
        // A non-1 code decides even when the msg says 成功.
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":0,\"msg\":\"解锁成功\"}"), &message),
            @"code 0 with success msg fails");
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":\"0\",\"msg\":\"success\"}"), &message),
            @"string code 0 fails");
        Check(LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":\"1\",\"msg\":\"ok\"}"), &message),
            @"string code 1 succeeds");
        // Strict numeric 1 only: JSON true (BOOL-typed,
        // integerValue 1) and 1.9 (truncates to 1) are not
        // the success code, even with a success msg — an
        // explicit code decides.
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":true,\"msg\":\"解锁成功\"}"), &message),
            @"bool code true fails");
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":false,\"msg\":\"解锁成功\"}"), &message),
            @"bool code false fails");
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":1.9,\"msg\":\"解锁成功\"}"), &message),
            @"code 1.9 fails");
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":0.5,\"msg\":\"解锁成功\"}"), &message),
            @"code 0.5 fails");
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":2,\"msg\":\"解锁成功\"}"), &message),
            @"code 2 fails");
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":-1,\"msg\":\"解锁成功\"}"), &message),
            @"code -1 fails");
        Check(LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":1.0,\"msg\":\"解锁成功\"}"), &message),
            @"code 1.0 succeeds");
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"code\":\"1.0\",\"msg\":\"解锁成功\"}"), &message),
            @"string code 1.0 fails");
        // Msg-only servers: anchored exact success only.
        Check(LCUpdaterParseUnlockResponse(
            JSON(@"{\"msg\":\"解锁成功\"}"), &message), @"msg-only 解锁成功");
        Check(LCUpdaterParseUnlockResponse(
            JSON(@"{\"msg\":\"解锁成功！\"}"), &message), @"msg-only 解锁成功！");
        Check(LCUpdaterParseUnlockResponse(
            JSON(@"{\"msg\":\"Success\"}"), &message), @"msg-only Success");
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"msg\":\"解锁码不存在，兑换成功后重试\"}"), &message),
            @"success as substring fails");
        Check(!LCUpdaterParseUnlockResponse(
            JSON(@"{\"msg\":\"successful-ish\"}"), &message),
            @"near-success fails");


        // Configured http URL embedding ?udid=/?code=: never
        // fetched verbatim in cleartext. Https upgrade keeps
        // the query; no https variant strips the items.
        Check([LCUpdaterSafeFetchURLForConfiguredSourceURL(
                   [NSURL URLWithString:
                       @"http://example.com/appstore?udid=ABC"])
                  .absoluteString
                  isEqualToString:
                      @"https://example.com/appstore?udid=ABC"],
              @"http embedded udid upgrades to https");
        Check([LCUpdaterSafeFetchURLForConfiguredSourceURL(
                   [NSURL URLWithString:
                       @"http://example.com:80/appstore?x=1&code=XYZ"])
                  .absoluteString
                  isEqualToString:
                      @"https://example.com/appstore?x=1&code=XYZ"],
              @"http embedded code upgrades, port 80 dropped");
        Check([LCUpdaterSafeFetchURLForConfiguredSourceURL(
                   [NSURL URLWithString:
                       @"http://user@example.com/appstore?udid=ABC&x=1"])
                  .absoluteString
                  isEqualToString:
                      @"http://user@example.com/appstore?x=1"],
              @"no https variant: udid stripped, rest kept");
        Check([LCUpdaterSafeFetchURLForConfiguredSourceURL(
                   [NSURL URLWithString:
                       @"http://example.com/appstore?UDID=ABC"])
                  .scheme isEqualToString:@"https"],
              @"embedded item name matches case-insensitively");
        Check([LCUpdaterSafeFetchURLForConfiguredSourceURL(
                   [NSURL URLWithString:
                       @"http://example.com/appstore?x=1"])
                  .absoluteString
                  isEqualToString:
                      @"http://example.com/appstore?x=1"],
              @"plain http source passes through verbatim");
        Check([LCUpdaterSafeFetchURLForConfiguredSourceURL(
                   [NSURL URLWithString:
                       @"https://example.com/appstore?udid=ABC"])
                  .absoluteString
                  isEqualToString:
                      @"https://example.com/appstore?udid=ABC"],
              @"https embedded udid passes through verbatim");

        // Cached-status reuse guard: unlock state and UDID
        // hash must both match the fetch as it would run now.
        Check(LCUpdaterCachedStatusUsableForFetch(
                  NO, nil, NO, nil),
              @"locked status reusable for locked fetch");
        Check(!LCUpdaterCachedStatusUsableForFetch(
                  NO, nil, YES, @"hash-a"),
              @"locked status not reusable after redeem");
        Check(!LCUpdaterCachedStatusUsableForFetch(
                  YES, @"hash-a", NO, nil),
              @"unlocked status not reusable after auth removal");
        Check(LCUpdaterCachedStatusUsableForFetch(
                  YES, @"hash-a", YES, @"hash-a"),
              @"unlocked status reusable for same UDID");
        Check(!LCUpdaterCachedStatusUsableForFetch(
                  YES, @"hash-a", YES, @"hash-b"),
              @"old UDID payload not reusable after UDID change");
        Check(!LCUpdaterCachedStatusUsableForFetch(
                  YES, nil, YES, @"hash-a"),
              @"unlocked status without hash not reusable");

        // Redeem preflight, every scheme: never spend the
        // code before the https-variant fetch proves the
        // payload, and never spend a second code when this
        // UDID is already authorized (https sources included
        // — re-entering a code after a successful redeem
        // whose refresh was cancelled must recover, not
        // redeem again).
        Check(LCUpdaterUnlockPreflightDecide(NO, NO, NO) ==
                  LCUpdaterUnlockPreflightRefuseCodeUntouched,
              @"unfetchable payload refuses, code untouched");
        Check(LCUpdaterUnlockPreflightDecide(NO, YES, YES) ==
                  LCUpdaterUnlockPreflightRefuseCodeUntouched,
              @"unfetchable payload never recovers");
        Check(LCUpdaterUnlockPreflightDecide(YES, YES, YES) ==
                  LCUpdaterUnlockPreflightRecoveredWithoutCode,
              @"already authorized recovers without code");
        Check(LCUpdaterUnlockPreflightDecide(YES, YES, NO) ==
                  LCUpdaterUnlockPreflightProceedToRedeem,
              @"fetchable still-locked proceeds to redeem");
        // Fetchable is not enough: {}, apps: [] and error
        // objects parse as a successful fetch with zero
        // apps, and a wrong variant can list only unrelated
        // free apps. Neither is this source, so neither may
        // proceed to redeem.
        Check(LCUpdaterUnlockPreflightDecide(YES, NO, NO) ==
                  LCUpdaterUnlockPreflightRefuseCodeUntouched,
              @"empty/error payload refuses, code untouched");

        // Is-this-source gate: non-empty apps AND (target
        // present OR a locked app present).
        Check(!LCUpdaterUnlockPreflightPayloadIsSource(
                  0, NO, NO),
              @"empty payload is not this source");
        Check(!LCUpdaterUnlockPreflightPayloadIsSource(
                  0, YES, YES),
              @"zero apps is not this source despite flags");
        Check(!LCUpdaterUnlockPreflightPayloadIsSource(
                  5, NO, NO),
              @"unrelated free apps are not this source");
        Check(LCUpdaterUnlockPreflightPayloadIsSource(
                  5, YES, NO),
              @"target present is this source");
        Check(LCUpdaterUnlockPreflightPayloadIsSource(
                  5, NO, YES),
              @"locked app present is this source");
        Check(LCUpdaterUnlockPreflightPayloadIsSource(
                  1, YES, YES),
              @"locked target alone is this source");

        // UDID format: 40 hex or 8-16 hex, either case.
        Check(LCUpdaterUDIDIsValid(
                  @"0123456789abcdef0123456789abcdef01234567"),
              @"40-hex UDID valid");
        Check(LCUpdaterUDIDIsValid(
                  @"01234567-89ABCDEF01234567"),
              @"dashed UDID valid");
        Check(LCUpdaterUDIDIsValid(
                  @" 01234567-89abcdef01234567 "),
              @"UDID whitespace trimmed");
        // ';'-separated items are items too (PHP separator):
        // a stale ;udid= must be replaced, a ;udid= in an
        // http URL must not travel cleartext, and a
        // ;code= original must not redirect cross-host.
        Check([LCUpdaterURLByAppendingUDID(
                   [NSURL URLWithString:
                       @"https://h/appstore?a=1;udid=OLD"],
                   @"NEW").absoluteString
                  isEqualToString:
                      @"https://h/appstore?a=1&udid=NEW"],
              @"semicolon udid replaced");
        Check([LCUpdaterSafeFetchURLForConfiguredSourceURL(
                   [NSURL URLWithString:
                       @"http://example.com/appstore?a=1;udid=ABC"])
                  .scheme isEqualToString:@"https"],
              @"semicolon udid upgrades to https");
        Check([LCUpdaterSafeFetchURLForConfiguredSourceURL(
                   [NSURL URLWithString:
                       @"http://user@example.com/appstore?a=1;udid=ABC"])
                  .absoluteString
                  isEqualToString:
                      @"http://user@example.com/appstore?a=1"],
              @"semicolon udid stripped without https variant");
        Check(!LCUpdaterUnlockRedirectIsAllowed(
                  [NSURL URLWithString:
                      @"https://h/unlock?a=1;code=C"],
                  [NSURL URLWithString:
                      @"https://other.example/unlock?a=1;code=C"]),
              @"semicolon code cross-host redirect refused");
        Check(!LCUpdaterUDIDIsValid(@"0123456789abcdef"),
              @"short UDID refused");
        Check(!LCUpdaterUDIDIsValid(
                  @"0123456789abcdef0123456789abcdef0123456g"),
              @"non-hex UDID refused");
        Check(!LCUpdaterUDIDIsValid(
                  @"0123456789abcdef-1234567"),
              @"misplaced dash refused");
        Check(!LCUpdaterUDIDIsValid(@"unlock-code-1234"),
              @"pasted unlock code refused as UDID");
        Check(!LCUpdaterUDIDIsValid(@"") &&
              !LCUpdaterUDIDIsValid(nil),
              @"empty UDID refused");

        if (failures) {
            NSLog(@"%d unlock policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"All unlock policy tests passed.");
        return 0;
    }
}
