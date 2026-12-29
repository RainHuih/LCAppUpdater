// LCAppUpdater — host tests for Follow / priority-alert policy.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterFollowPolicy.h"
#import "LCUpdaterVersionOrder.h"

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// Whether the ordinary notification should post: alerts enabled
/// and at least one visible identifier is new.
static BOOL LCUpdaterShouldNotifyOrdinarySet(
    BOOL enabled,
    NSArray<NSString *> *visibleIdentifiers,
    NSArray<NSString *> *seenIdentifiers) {
    return LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
        enabled, visibleIdentifiers, seenIdentifiers, nil);
}

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

static LCUpdaterFollowCandidate *Candidate(NSString *bundle,
                                           NSString *version,
                                           NSString *build,
                                           BOOL installed,
                                           BOOL ignored) {
    LCUpdaterFollowCandidate *candidate =
        [[LCUpdaterFollowCandidate alloc] init];
    candidate.bundleIdentifier = bundle;
    candidate.appName = @"App";
    candidate.version = version;
    candidate.buildVersion = build;
    candidate.installed = installed;
    candidate.ignored = ignored;
    return candidate;
}

int main(void) {
    @autoreleasepool {
        // Bundle-key canonicalization.
        CHECK([LCUpdaterFollowBundleKey(@"  Com.Example.App ")
                  isEqualToString:@"com.example.app"],
              "bundle key trims and lowercases");
        CHECK(LCUpdaterFollowBundleKey(@"   ") == nil,
              "blank bundle key is nil");
        CHECK(LCUpdaterFollowBundleKey(@42) == nil,
              "non-string bundle key is nil");
        CHECK(LCUpdaterFollowBundleKey(nil) == nil,
              "nil bundle key is nil");

        // Store sanitizing: malformed dropped, case dedupe, names.
        NSDictionary *sanitized = LCUpdaterSanitizedFollowedApps(@{
            @"Com.Example.App": @{@"appName": @" Example "},
            @"com.example.app": @{},
            @"com.other": @"Other",
            @"com.bad-number": @7,
            @"com.bad-array": @[@"x"],
            @"  ": @{@"appName": @"Blank"},
            @"com.noname": @{@"appName": @9},
        });
        CHECK(sanitized.count == 3, "malformed follows dropped");
        CHECK([sanitized[@"com.example.app"][@"appName"]
                  isEqualToString:@"Example"],
              "case-variant duplicate keeps the named entry");
        CHECK([sanitized[@"com.other"][@"appName"]
                  isEqualToString:@"Other"],
              "string value read as app name");
        CHECK(((NSDictionary *)sanitized[@"com.noname"]).count == 0,
              "non-string name dropped, follow kept");
        CHECK(LCUpdaterSanitizedFollowedApps(@"junk").count == 0,
              "non-dictionary store sanitizes empty");
        CHECK(LCUpdaterSanitizedFollowedApps(nil).count == 0,
              "nil store sanitizes empty");
        // A named duplicate wins even when it sorts second.
        NSDictionary *namedSecond = LCUpdaterSanitizedFollowedApps(@{
            @"COM.EXAMPLE.APP": @{},
            @"com.example.app": @{@"appName": @"Example"},
        });
        CHECK([namedSecond[@"com.example.app"][@"appName"]
                  isEqualToString:@"Example"],
              "named duplicate wins regardless of order");
        CHECK(LCUpdaterFollowedAppsContain(sanitized,
                                           @"COM.OTHER"),
              "contain is case-insensitive");
        CHECK(!LCUpdaterFollowedAppsContain(sanitized, @"com.nope"),
              "contain rejects unknown bundle");
        CHECK(!LCUpdaterFollowedAppsContain(sanitized, nil),
              "contain rejects nil bundle");

        // Baseline sanitizing.
        NSDictionary *baselines = LCUpdaterSanitizedFollowBaselines(@{
            @"Com.Example.App": @{@"version": @"1.2", @"build": @"3"},
            @"com.example.app": @{@"version": @"9.9"},
            @"com.noversion": @{@"build": @"1"},
            @"com.bad": @"1.0",
        });
        CHECK(baselines.count == 1, "malformed baselines dropped");
        // Newest wins, not the spelling that sorts first:
        // Com.Example.App (1.2) sorts before com.example.app
        // (9.9), but 9.9 is the floor that must survive.
        CHECK([baselines[@"com.example.app"][@"version"]
                  isEqualToString:@"9.9"],
              "baseline case duplicate keeps newest");
        NSDictionary *buildTie = LCUpdaterSanitizedFollowBaselines(@{
            @"Com.Example.App": @{@"version": @"1.2", @"build": @"3"},
            @"com.example.app": @{@"version": @"1.2", @"build": @"10"},
        });
        CHECK([buildTie[@"com.example.app"][@"build"]
                  isEqualToString:@"10"],
              "baseline case duplicate keeps newest build");

        // Seed-pending residue: unfollow removal and restore
        // filtering, case-insensitively.
        NSArray *pendingAfterUnfollow =
            LCUpdaterFollowSeedPendingKeysRemovingBundleKeys(
                @[@"Com.Example.App", @"com.other",
                  @"com.example.app", @""],
                @[@"COM.EXAMPLE.APP"]);
        CHECK([pendingAfterUnfollow isEqual:@[@"com.other"]],
              "unfollow clears its seed-pending entry");
        CHECK(LCUpdaterFollowSeedPendingKeysRemovingBundleKeys(
                  @[@"com.example.app"], @[]).count == 1,
              "seed-pending kept when nothing removed");
        // Still awaiting: followed with no baseline (own ID or
        // equivalent). Dropped: unfollowed by the restore, or
        // baselined under an equivalent.
        NSArray *stillAwaiting =
            LCUpdaterFollowSeedPendingKeysStillAwaitingSeed(
                @[@"com.waiting", @"com.gone", @"com.baselined",
                  @"com.dual"],
                @{@"com.waiting": @{},
                  @"com.baselined": @{},
                  @"com.dual.y": @{}},
                @{@"com.baselined.y": @{@"version": @"1.0"}},
                @[@[@"com.baselined", @"com.baselined.y"],
                  @[@"com.dual", @"com.dual.y"]]);
        NSArray *expectedAwaiting =
            @[@"com.waiting", @"com.dual"];
        CHECK([stillAwaiting isEqual:expectedAwaiting],
              "restore keeps only still-followed unbaselined pending");

        // Identities.
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"Com.Example.App", @"1.2", @"3")
                  isEqualToString:@"follow:com.example.app|1.2|3"],
              "priority identity shape");
        CHECK([LCUpdaterOrdinaryAppIdentifier(
                  @"Com.Example.App", @"1.2", nil)
                  isEqualToString:@"app:com.example.app|1.2|"],
              "ordinary identity shape matches stored fingerprint");
        CHECK(LCUpdaterFollowNotificationIdentifier(@"", @"1", nil)
                  == nil,
              "no bundle, no identity");

        NSDictionary *followed = @{
            @"com.example.app": @{@"appName": @"Example"},
            @"com.ignored": @{@"appName": @"Ignored"},
        };
        LCUpdaterFollowCandidate *followedUpdate =
            Candidate(@"com.example.app", @"2.0", @"20", YES, NO);
        LCUpdaterFollowCandidate *ignoredFollowed =
            Candidate(@"com.ignored", @"3.0", nil, YES, YES);
        LCUpdaterFollowCandidate *plain =
            Candidate(@"com.plain", @"1.0", nil, YES, NO);
        LCUpdaterFollowCandidate *ignoredPlain =
            Candidate(@"com.quiet", @"1.0", nil, YES, YES);
        NSArray *candidates = @[followedUpdate, ignoredFollowed,
                                plain, ignoredPlain];

        // Priority partition: followed only, ignore does not block.
        NSArray *priority = LCUpdaterPriorityFollowCandidates(
            candidates, followed, @{}, @[]);
        CHECK(priority.count == 2,
              "followed updates priority-notify, ignored included");
        CHECK([priority containsObject:ignoredFollowed],
              "follow wins over ignore");

        // Dedupe: same bundle+version+build never re-notifies
        // (unfollow/refollow included — the store is separate);
        // a new version or build notifies again.
        NSString *notifiedID = LCUpdaterFollowNotificationIdentifier(
            @"com.example.app", @"2.0", @"20");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[followedUpdate], followed, @{}, @[notifiedID])
                  .count == 0,
              "same version deduped");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.1", @"21",
                              YES, NO)],
                  followed, @{}, @[notifiedID]).count == 1,
              "new version notifies again");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"21",
                              YES, NO)],
                  followed, @{}, @[notifiedID]).count == 1,
              "new build notifies again");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"COM.EXAMPLE.APP", @"2.0", @"20",
                              YES, NO)],
                  followed, @{}, @[notifiedID]).count == 0,
              "dedupe is bundle-case-insensitive");

        // One candidate per bundle per wave; self plugin excluded.
        LCUpdaterFollowCandidate *selfPlugin =
            Candidate(@"com.example.app", @"2.0", @"20", YES, NO);
        selfPlugin.selfPlugin = YES;
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[followedUpdate,
                    Candidate(@"com.example.app", @"2.0", @"20",
                              YES, NO)],
                  followed, @{}, @[]).count == 1,
              "duplicate bundle posts once");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[selfPlugin], followed, @{}, @[]).count == 0,
              "self plugin never priority-notifies as an app");

        // Source-only follow: baseline version is not news, a
        // later version is; once installed the same version is an
        // update and alerts despite the baseline.
        NSDictionary *baseline = @{
            @"com.example.app": @{@"version": @"2.0",
                                  @"build": @"20"},
        };
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"20",
                              NO, NO)],
                  followed, baseline, @[]).count == 0,
              "baseline source version does not alert");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.1", @"21",
                              NO, NO)],
                  followed, baseline, @[]).count == 1,
              "new source version alerts before install");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"20",
                              YES, NO)],
                  followed, baseline, @[]).count == 1,
              "installed update alerts despite baseline");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"20",
                              NO, NO)],
                  followed, @{}, @[]).count == 1,
              "no baseline: source version alerts once");

        // Ordinary partition: followed and ignored excluded, so a
        // followed update is never also counted ordinarily.
        NSArray *visible = LCUpdaterOrdinaryVisibleAppIdentifiers(
            candidates, followed);
        CHECK([visible isEqual:@[@"app:com.plain|1.0|"]],
              "ordinary set excludes followed and ignored");
        NSArray *pending = LCUpdaterPendingAppIdentifiers(candidates);
        CHECK(pending.count == 4,
              "pending set keeps followed and ignored");

        // Ordinary firing: new identifiers only. Follow/unfollow
        // churn: X seen, then followed (leaves visible), then
        // unfollowed (back in visible) — never new again.
        NSArray *seen = @[@"app:com.example.app|2.0|20",
                          @"app:com.plain|1.0|"];
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  YES, @[@"app:com.plain|1.0|"], seen),
              "shrinking visible set does not renotify");
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  YES,
                  @[@"app:com.example.app|2.0|20",
                    @"app:com.plain|1.0|"],
                  seen),
              "unfollowed same version does not renotify");
        CHECK(LCUpdaterShouldNotifyOrdinarySet(
                  YES,
                  @[@"app:com.example.app|2.1|21",
                    @"app:com.plain|1.0|"],
                  seen),
              "new version is new");
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  NO, @[@"app:com.new|1.0|"], @[]),
              "disabled ordinary never fires");
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(YES, @[], @[]),
              "empty visible set never fires");

        // Seen-set storage: still-pending followed/ignored marks
        // survive an ordinary post; disappeared marks drop so a
        // reappearing update notifies again.
        NSArray *stored = LCUpdaterOrdinarySeenIdentifiersAfterNotify(
            @[@"app:com.plain|1.0|"],
            @[@"app:com.example.app|2.0|20",
              @"app:com.gone|1.0|",
              @"tweak:A.dylib|1.0|abc"],
            @[@"app:com.example.app|2.0|20",
              @"app:com.plain|1.0|",
              @"tweak:A.dylib|1.0|abc"]);
        CHECK(([stored isEqual:@[@"app:com.example.app|2.0|20",
                                @"app:com.plain|1.0|",
                                @"tweak:A.dylib|1.0|abc"]]),
              "seen keeps pending, drops disappeared");

        // Priority post marks the ordinary seen set, so a later
        // unfollow of the same version stays quiet ordinarily.
        NSArray *afterPriority =
            LCUpdaterOrdinarySeenIdentifiersAfterPriorityNotify(
                @[@"app:com.plain|1.0|"],
                @[@"app:com.example.app|2.0|20"]);
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  YES,
                  @[@"app:com.example.app|2.0|20",
                    @"app:com.plain|1.0|"],
                  afterPriority),
              "priority-notified version quiet after unfollow");

        // Follow entry gate (detail + Manage share it): blank
        // bundle or self plugin gets no entry.
        CHECK(LCUpdaterFollowEntryVisible(@"com.example.app", NO),
              "follow entry visible for normal app");
        CHECK(!LCUpdaterFollowEntryVisible(@"   ", NO),
              "follow entry hidden for blank bundle");
        CHECK(!LCUpdaterFollowEntryVisible(nil, NO),
              "follow entry hidden for nil bundle");
        CHECK(!LCUpdaterFollowEntryVisible(@"com.example.app", YES),
              "follow entry hidden for self plugin");

        // Source-only baseline is newer-only: respellings and
        // downgrades past the baseline do not alert, a newer
        // build of the same version does.
        NSDictionary *baselineV2 = @{
            @"com.example.app": @{@"version": @"2.0",
                                  @"build": @"20"},
        };
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"v2.0", @"20",
                              NO, NO)],
                  followed, baselineV2, @[]).count == 0,
              "v-prefixed respelling of baseline does not alert");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @" 2.0 ", @" 20 ",
                              NO, NO)],
                  followed, baselineV2, @[]).count == 0,
              "padded version/build of baseline does not alert");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"1.9", @"99",
                              NO, NO)],
                  followed, baselineV2, @[]).count == 0,
              "downgrade past baseline does not alert");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"19",
                              NO, NO)],
                  followed, baselineV2, @[]).count == 0,
              "older build of baseline version does not alert");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"21",
                              NO, NO)],
                  followed, baselineV2, @[]).count == 1,
              "newer build of baseline version alerts");
        // Padded baseline seed spelling compares trimmed too.
        NSDictionary *paddedBaseline = @{
            @"com.example.app": @{@"version": @" 2.0 ",
                                  @"build": @" 20 "},
        };
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"20",
                              NO, NO)],
                  followed, paddedBaseline, @[]).count == 0,
              "padded baseline seed does not alert on same version");

        // Source-only unavailable (locked/rejected/no download
        // URL): skipped, dedupe not burned — the same version
        // alerts once downloadable, and a downloadable duplicate
        // in the same wave is not blocked by the unavailable one.
        LCUpdaterFollowCandidate *lockedCandidate =
            Candidate(@"com.example.app", @"2.1", @"21", NO, NO);
        lockedCandidate.sourceDownloadUnavailable = YES;
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[lockedCandidate], followed, baselineV2, @[])
                  .count == 0,
              "locked source-only version does not alert");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.1", @"21",
                              NO, NO)],
                  followed, baselineV2, @[]).count == 1,
              "same version alerts once downloadable (no dedupe burn)");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[lockedCandidate,
                    Candidate(@"com.example.app", @"2.1", @"21",
                              NO, NO)],
                  followed, baselineV2, @[]).count == 1,
              "unavailable candidate does not claim the bundle");

        // Authoritative pruning: disappeared marks drop even when
        // nothing posts / only priority posts; still-pending
        // followed/ignored marks survive; unseen visible marks
        // are not added unless markVisibleSeen (enabled + no new).
        NSArray *pruned = LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
            @[@"app:com.plain|1.0|"],
            @[@"app:com.example.app|2.0|20",
              @"app:com.gone|1.0|",
              @"app:com.plain|1.0|",
              @"tweak:A.dylib|1.0|abc"],
            @[@"app:com.example.app|2.0|20",
              @"app:com.plain|1.0|",
              @"tweak:A.dylib|1.0|abc"],
            NO);
        CHECK(([pruned isEqual:@[@"app:com.example.app|2.0|20",
                                 @"app:com.plain|1.0|",
                                 @"tweak:A.dylib|1.0|abc"]]),
              "authoritative prune drops disappeared, keeps pending");
        NSArray *prunedUnseenVisible =
            LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
                @[@"app:com.new|1.0|"],
                @[@"app:com.gone|1.0|"],
                @[@"app:com.new|1.0|"],
                NO);
        CHECK(prunedUnseenVisible.count == 0,
              "prune does not mark unseen visible without posting");
        NSArray *prunedMarkVisible =
            LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
                @[@"app:com.plain|1.0|"],
                @[@"app:com.gone|1.0|"],
                @[@"app:com.plain|1.0|"],
                YES);
        CHECK(([prunedMarkVisible isEqual:@[@"app:com.plain|1.0|"]]),
              "prune with markVisibleSeen keeps visible, drops gone");
        // A disappeared update reappearing after pruning is new.
        CHECK(LCUpdaterShouldNotifyOrdinarySet(
                  YES, @[@"app:com.gone|1.0|"], pruned),
              "pruned disappeared update notifies on return");

        // Identifier injection: '|' / newline / '%' in bundle,
        // version or build cannot collide with another update,
        // split newline-joined storage, or suppress others.
        NSString *craftedA = LCUpdaterOrdinaryAppIdentifier(
            @"com.example|1.0", @"2", nil);
        NSString *craftedB = LCUpdaterOrdinaryAppIdentifier(
            @"com.example", @"1.0|2", nil);
        CHECK(![craftedA isEqualToString:craftedB],
              "crafted bundle/version identities do not collide");
        NSString *craftedNewline = LCUpdaterFollowNotificationIdentifier(
            @"com.example.app", @"2.0\napp:com.plain|1.0|", nil);
        CHECK([craftedNewline rangeOfString:@"\n"].location ==
                  NSNotFound,
              "crafted version identity carries no newline");
        CHECK(![LCUpdaterOrdinaryAppIdentifier(
                    @"com.example.app", @"1|2", nil)
                isEqualToString:LCUpdaterOrdinaryAppIdentifier(
                    @"com.example.app", @"1%7C2", nil)],
              "escaped pipe distinct from literal percent spelling");
        CHECK(![LCUpdaterPluginUpdateIdentifier(@"1\n2")
                isEqualToString:LCUpdaterPluginUpdateIdentifier(@"1")],
              "crafted plugin version is its own identity");
        // The crafted update dedupes against itself (no re-fire
        // every wave) and does not mark the plain update seen.
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app",
                              @"2.0\napp:com.plain|1.0|", nil,
                              YES, NO)],
                  followed, @{}, @[craftedNewline]).count == 0,
              "crafted identity dedupes against itself");
        CHECK(LCUpdaterShouldNotifyOrdinarySet(
                  YES, @[@"app:com.plain|1.0|"],
                  @[LCUpdaterOrdinaryAppIdentifier(
                      @"com.example.app",
                      @"2.0\napp:com.plain|1.0|", nil)]),
              "crafted identity does not suppress another update");

        // Legacy stored identities still parse/dedupe: padded
        // version, unescaped '%', and unescaped crafted '|' all
        // match the current candidate.
        CHECK([LCUpdaterCanonicalizedNotificationIdentifier(
                   @"app:com.example.app| 2.0 | 20 ")
                  isEqualToString:@"app:com.example.app|2.0|20"],
              "legacy padded identity canonicalizes trimmed");
        CHECK([LCUpdaterCanonicalizedNotificationIdentifier(
                   @"app:com.example.app|100%|")
                  isEqualToString:
                      LCUpdaterOrdinaryAppIdentifier(
                          @"com.example.app", @"100%", nil)],
              "legacy unescaped percent identity canonicalizes");
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  YES,
                  @[LCUpdaterOrdinaryAppIdentifier(
                      @"com.example.app", @"1|2", nil)],
                  @[@"app:com.example.app|1|2|"]),
              "legacy crafted-pipe mark still dedupes");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"1|2", nil,
                              YES, NO)],
                  followed, @{},
                  @[@"follow:com.example.app|1|2|"]).count == 0,
              "legacy crafted-pipe priority mark still dedupes");
        // Pruning keeps a still-pending mark stored in legacy
        // spelling, rewritten canonically.
        NSArray *prunedLegacy =
            LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
                @[],
                @[@"app:com.example.app|1|2|",
                  @"app:com.gone|1.0|"],
                @[LCUpdaterOrdinaryAppIdentifier(
                    @"com.example.app", @"1|2", nil)],
                NO);
        CHECK(([prunedLegacy isEqual:@[
                   LCUpdaterOrdinaryAppIdentifier(
                       @"com.example.app", @"1|2", nil)]]),
              "prune retains pending legacy mark canonically");

        // F2: dedupe identity normalization. Respellings of the
        // same version are one identity; a known different
        // build is a different update.
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"v2.0", @"20")
                  isEqualToString:
                      LCUpdaterFollowNotificationIdentifier(
                          @"com.example.app", @"2.0.0", @"020.0")],
              "v2.0 / 2.0.0 / build 020.0 normalize to one identity");
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"2", nil)
                  isEqualToString:@"follow:com.example.app|2.0|"],
              "bare major version pads to two components");
        CHECK(![LCUpdaterFollowNotificationIdentifier(
                   @"com.example.app", @"2.0", @"21")
                  isEqualToString:
                      LCUpdaterFollowNotificationIdentifier(
                          @"com.example.app", @"2.0", @"20")],
              "known different build is a different identity");
        CHECK([LCUpdaterCanonicalizedNotificationIdentifier(
                  @"app:com.example.app|v2.0.0|020")
                  isEqualToString:@"app:com.example.app|2.0|20"],
              "legacy respelled mark canonicalizes normalized");
        // Priority dedupe against legacy/respelled marks and
        // build unknown -> known (and known -> unknown): no
        // re-notify. A new build or version still notifies.
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0.0", @"20",
                              YES, NO)],
                  followed, @{},
                  @[@"follow:com.example.app|v2.0|"]).count == 0,
              "legacy v-spelled unknown-build mark dedupes known build");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", nil,
                              YES, NO)],
                  followed, @{},
                  @[@"follow:com.example.app|2.0.0|20"]).count == 0,
              "known-build mark dedupes later unknown build");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0", @"21",
                              YES, NO)],
                  followed, @{},
                  @[@"follow:com.example.app|v2.0|20"]).count == 1,
              "new known build notifies past respelled mark");
        CHECK(!LCUpdaterShouldNotifyOrdinarySet(
                  YES, @[@"app:com.example.app|2.0.0|20"],
                  @[@"app:com.example.app|v2.0|"]),
              "ordinary seen legacy respelling dedupes");

        // F1: baseline seeded from the newest downloadable
        // version (2.0), not the locked newest (3.0): unlocking
        // 3.0 alerts instead of comparing equal to its own
        // baseline. In one wave, an unavailable newest does not
        // hide an older downloadable update.
        NSDictionary *downloadableBaseline = @{
            @"com.example.app": @{@"version": @"2.0"},
        };
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"3.0", nil,
                              NO, NO)],
                  followed, downloadableBaseline, @[]).count == 1,
              "unlocked formerly-locked version alerts past downloadable baseline");
        LCUpdaterFollowCandidate *lockedNewest =
            Candidate(@"com.example.app", @"3.0", nil, NO, NO);
        lockedNewest.sourceDownloadUnavailable = YES;
        NSArray *mixedWave = LCUpdaterPriorityFollowCandidates(
            @[lockedNewest,
              Candidate(@"com.example.app", @"2.1", nil, NO, NO)],
            followed, downloadableBaseline, @[]);
        CHECK(mixedWave.count == 1 &&
                  [((LCUpdaterFollowCandidate *)mixedWave[0]).version
                      isEqualToString:@"2.1"],
              "unavailable newest does not hide downloadable update");

        // F3a: an unavailable source-only candidate stays
        // pending, so authoritative pruning keeps its ordinary
        // seen mark while it is locked.
        NSArray *unavailablePending =
            LCUpdaterPendingAppIdentifiers(@[lockedNewest]);
        CHECK([unavailablePending isEqual:
                  @[@"app:com.example.app|3.0|"]],
              "unavailable source-only candidate is pending");
        NSArray *keptWhileLocked =
            LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
                @[],
                @[@"app:com.example.app|3.0|"],
                unavailablePending, NO);
        CHECK([keptWhileLocked isEqual:
                  @[@"app:com.example.app|3.0|"]],
              "prune keeps seen mark while version locked");

        // F3b: priority-announced version disappears (ordinary
        // mark pruned), returns after unfollow: the follow
        // dedupe store still suppresses the ordinary re-fire,
        // in respelled/unknown-build form too. A genuinely new
        // version still fires.
        NSArray *prunedAfterDisappear =
            LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
                @[], @[@"app:com.example.app|2.0|20"], @[], NO);
        CHECK(prunedAfterDisappear.count == 0,
              "disappeared version ordinary mark pruned");
        CHECK(LCUpdaterShouldNotifyOrdinarySet(
                  YES, @[@"app:com.example.app|2.0|20"],
                  prunedAfterDisappear),
              "without follow store the return would re-fire");
        CHECK(!LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
                  YES, @[@"app:com.example.app|2.0.0|20"],
                  prunedAfterDisappear,
                  @[@"follow:com.example.app|v2.0|"]),
              "follow store suppresses ordinary re-fire after unfollow");
        CHECK(LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
                  YES, @[@"app:com.example.app|2.1|21"],
                  prunedAfterDisappear,
                  @[@"follow:com.example.app|v2.0|20"]),
              "new version fires past follow store");

        // Suffix respellings the comparator equates dedupe to
        // one identity: case, ':' separator, de-zeroed suffix
        // numeric runs, non-numeric case.
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"2.0-Beta", nil)
                  isEqualToString:
                      LCUpdaterFollowNotificationIdentifier(
                          @"com.example.app", @"v2.0:beta", nil)],
              "Beta / v2.0:beta respelling is one identity");
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"2.0-beta01", nil)
                  isEqualToString:
                      LCUpdaterFollowNotificationIdentifier(
                          @"com.example.app", @"2.0-Beta1", nil)],
              "beta01 / Beta1 respelling is one identity");
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"Beta", nil)
                  isEqualToString:
                      LCUpdaterFollowNotificationIdentifier(
                          @"com.example.app", @"beta", nil)],
              "non-numeric version case is one identity");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0-beta1",
                              nil, YES, NO)],
                  followed, @{},
                  @[@"follow:com.example.app|v2.0:beta01|"])
                  .count == 0,
              "stored respelled suffix mark dedupes");

        // Source-only selection across ALL versions: a hotfix
        // dated after a major does not hide the major, and a
        // locked newest does not hide an older downloadable
        // version in the same app.
        LCUpdaterFollowSourceVersion *(^sourceVersion)(
            NSString *, NSString *, BOOL) =
            ^LCUpdaterFollowSourceVersion *(NSString *version,
                                            NSString *build,
                                            BOOL downloadable) {
            LCUpdaterFollowSourceVersion *entry =
                [[LCUpdaterFollowSourceVersion alloc] init];
            entry.bundleIdentifier = @"com.example.app";
            entry.appName = @"Example";
            entry.version = version;
            entry.buildVersion = build;
            entry.downloadable = downloadable;
            return entry;
        };
        LCUpdaterFollowSourceSelection *hotfixSelection =
            LCUpdaterSelectFollowSourceVersions(@[
                sourceVersion(@"2.0.1", nil, YES),
                sourceVersion(@"3.0", nil, YES),
                sourceVersion(@"2.0", nil, YES),
            ]);
        CHECK([hotfixSelection.newestDownloadable.version
                  isEqualToString:@"3.0"] &&
              [hotfixSelection.newestOverall.version
                  isEqualToString:@"3.0"],
              "major selected over later-dated hotfix");
        LCUpdaterFollowSourceSelection *lockedSelection =
            LCUpdaterSelectFollowSourceVersions(@[
                sourceVersion(@"3.0", nil, NO),
                sourceVersion(@"2.1", nil, YES),
                sourceVersion(@"2.0", nil, YES),
            ]);
        CHECK([lockedSelection.newestDownloadable.version
                  isEqualToString:@"2.1"] &&
              [lockedSelection.newestOverall.version
                  isEqualToString:@"3.0"],
              "locked newest keeps older downloadable selectable");
        CHECK(LCUpdaterSelectFollowSourceVersions(@[
                  sourceVersion(@"", nil, YES)])
                  .newestOverall == nil,
              "blank versions never select");

        // Binding equivalence: installed X bound to source
        // bundle Y is one app. Following Y priority-alerts the
        // installed X candidate once and excludes it from the
        // ordinary set; a mark under either identity dedupes.
        NSArray *equivalents = LCUpdaterFollowEquivalentBundleKeys(
            @"Com.Example.X",
            @[@[@"com.example.x", @"com.example.y"],
              @[@"com.example.y", @"com.example.z"],
              @[@"com.other", @"com.else"]]);
        CHECK(([equivalents isEqual:@[@"com.example.x",
                                       @"com.example.y",
                                       @"com.example.z"]]),
              "binding equivalents close transitively");
        NSDictionary *followedY = @{
            @"com.example.y": @{@"appName": @"Example"},
        };
        LCUpdaterFollowCandidate *boundInstalled =
            Candidate(@"com.example.x", @"2.0", nil, YES, NO);
        boundInstalled.aliasBundleIdentifiers =
            @[@"com.example.y"];
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[boundInstalled], followedY, @{}, @[]).count == 1,
              "following source bundle alerts bound installed app");
        CHECK(LCUpdaterOrdinaryVisibleAppIdentifiers(
                  @[boundInstalled], followedY).count == 0,
              "bound followed app excluded from ordinary set");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[boundInstalled], followedY, @{},
                  @[@"follow:com.example.y|2.0|"]).count == 0,
              "alias dedupe mark suppresses bound candidate");
        CHECK(([LCUpdaterPendingAppIdentifiers(@[boundInstalled])
                  isEqual:@[@"app:com.example.x|2.0|",
                             @"app:com.example.y|2.0|"]]),
              "pending keeps marks under both identities");

        // Binding pairs are symmetric: every stored binding
        // resolves, so after X is uninstalled (no match, X
        // not installed — even though the library still lists
        // bundle X) the pair survives and Y's equivalents
        // close over X exactly as X's close over Y.
        NSArray *pairsAfterUninstall = LCUpdaterFollowBindingPairs(
            @[@[@"Com.Example.X", @"com.example.y"]],
            @[],
            @[@"com.example.y", @"com.example.x"]);
        NSArray *expectedPairXY =
            @[@[@"com.example.x", @"com.example.y"]];
        CHECK(([pairsAfterUninstall isEqual:expectedPairXY]),
              "uninstalled binding pair kept");
        NSArray *expectedEquivalentsXY =
            @[@"com.example.x", @"com.example.y"];
        CHECK(([LCUpdaterFollowEquivalentBundleKeys(
                    @"com.example.y", pairsAfterUninstall)
                isEqual:expectedEquivalentsXY]),
              "source identity closes over uninstalled bound app");
        CHECK(([LCUpdaterFollowEquivalentBundleKeys(
                    @"com.example.x", pairsAfterUninstall)
                isEqual:expectedEquivalentsXY]),
              "installed identity closes over source bundle");
        // Guard: installed X that the library also lists by
        // bundle ID bundle-matches, the binding is ignored,
        // and the pair must not merge identities. Installed
        // X with only Y listed is the bound match: kept.
        NSArray *guardedPairs = LCUpdaterFollowBindingPairs(
            @[@[@"com.example.x", @"com.example.y"]],
            @[@"COM.EXAMPLE.X"],
            @[@"com.example.x", @"com.example.y"]);
        CHECK((guardedPairs.count == 0),
              "bundle-matched installed binding pair dropped");
        NSArray *boundMatchPairs = LCUpdaterFollowBindingPairs(
            @[@[@"com.example.x", @"com.example.y"]],
            @[@"com.example.x"],
            @[@"com.example.y"]);
        CHECK(([boundMatchPairs isEqual:expectedPairXY]),
              "bound-match installed binding pair kept");
        // Reverse chain: X -> Y and Y -> Z close from Z back
        // to X, not only from X forward.
        NSArray *chainPairs = LCUpdaterFollowBindingPairs(
            @[@[@"com.example.x", @"com.example.y"],
              @[@"com.example.y", @"com.example.z"]],
            @[],
            @[@"com.example.y", @"com.example.z"]);
        NSArray *expectedChainEquivalents =
            @[@"com.example.x", @"com.example.y",
              @"com.example.z"];
        CHECK(([LCUpdaterFollowEquivalentBundleKeys(
                    @"com.example.z", chainPairs)
                isEqual:expectedChainEquivalents]),
              "binding chain closes in reverse");
        // Canonicalization: spellings collapse, duplicates
        // dedupe, self/malformed pairs drop.
        NSMutableArray *malformedPairs = [NSMutableArray array];
        [malformedPairs addObject:@[@42, @"com.example.y"]];
        [malformedPairs addObject:@"junk"];
        NSArray *canonicalPairs = LCUpdaterFollowBindingPairs(
            [@[@[@"  Com.Example.X ", @"COM.EXAMPLE.Y"],
               @[@"com.example.x", @"com.example.y"],
               @[@"com.example.x", @"COM.EXAMPLE.X"],
               @[@"com.example.only"],
               @[@"", @"com.example.y"]]
                arrayByAddingObjectsFromArray:malformedPairs],
            @[],
            @[@"com.example.y"]);
        CHECK(([canonicalPairs isEqual:expectedPairXY]),
              "binding pairs canonicalize dedupe drop malformed");
        CHECK((LCUpdaterFollowBindingPairs(nil, nil, nil).count
               == 0),
              "nil binding inputs yield no pairs");
        // Dual unfollow from the source identity: removing
        // Y's equivalents removes both follows and baselines.
        NSDictionary *dualFollowedXY = @{
            @"com.example.x": @{},
            @"com.example.y": @{},
            @"com.other": @{},
        };
        NSDictionary *dualBaselinesXY = @{
            @"com.example.x": @{@"version": @"1.0"},
            @"com.example.y": @{@"version": @"1.0"},
        };
        NSArray *sourceSideEquivalents =
            LCUpdaterFollowEquivalentBundleKeys(
                @"com.example.y", pairsAfterUninstall);
        NSDictionary *afterSourceUnfollow =
            LCUpdaterFollowedAppsRemovingBundleKeys(
                dualFollowedXY, sourceSideEquivalents);
        CHECK((afterSourceUnfollow.count == 1 &&
               afterSourceUnfollow[@"com.other"] != nil),
              "unfollow from source identity removes dual follow");
        CHECK((LCUpdaterFollowBaselinesRemovingBundleKeys(
                   dualBaselinesXY, sourceSideEquivalents).count
               == 0),
              "unfollow from source identity removes baselines");

        // Presentable: authorized with every surface off does
        // not post; any surface, or provisional, does.
        CHECK(!LCUpdaterNotificationSettingsPresentable(
                  YES, NO, NO, NO, NO),
              "authorized with all surfaces off not presentable");
        CHECK(LCUpdaterNotificationSettingsPresentable(
                  YES, NO, YES, NO, NO),
              "banner surface presentable");
        CHECK(LCUpdaterNotificationSettingsPresentable(
                  YES, NO, NO, YES, NO),
              "notification center surface presentable");
        CHECK(LCUpdaterNotificationSettingsPresentable(
                  YES, NO, NO, NO, YES),
              "lock screen surface presentable");
        CHECK(LCUpdaterNotificationSettingsPresentable(
                  YES, YES, NO, NO, NO),
              "provisional delivery presentable alone");
        CHECK(!LCUpdaterNotificationSettingsPresentable(
                  NO, YES, YES, YES, YES),
              "unauthorized never presentable");


        // Comparator respellings must not re-alert: identity,
        // dedupe and baseline all read the shared canonical
        // parse, so each pair below is one update.
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"2.0:beta", nil)
                  isEqualToString:
                      LCUpdaterFollowNotificationIdentifier(
                          @"com.example.app", @"2.0-beta", nil)],
              "2.0:beta / 2.0-beta is one identity");
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"2.0-beta.1", nil)
                  isEqualToString:
                      LCUpdaterFollowNotificationIdentifier(
                          @"com.example.app", @"2.0-beta1", nil)],
              "2.0-beta.1 / 2.0-beta1 is one identity");
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"2.0", @"20a")
                  isEqualToString:
                      LCUpdaterFollowNotificationIdentifier(
                          @"com.example.app", @"2.0", @"20b")],
              "build 20a / 20b is one identity");
        CHECK([LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"Beta01", nil)
                  isEqualToString:
                      LCUpdaterFollowNotificationIdentifier(
                          @"com.example.app", @"beta1", nil)],
              "Beta01 / beta1 is one identity");
        CHECK(LCUpdaterVersionCompare(@"2.0:beta", nil,
                                      @"2.0-beta", nil) ==
                  NSOrderedSame &&
              LCUpdaterVersionCompare(@"2.0-beta.1", nil,
                                      @"2.0-beta1", nil) ==
                  NSOrderedSame &&
              LCUpdaterVersionCompare(@"2.0", @"20a",
                                      @"2.0", @"20b") ==
                  NSOrderedSame &&
              LCUpdaterVersionCompare(@"Beta01", nil,
                                      @"beta1", nil) ==
                  NSOrderedSame &&
              LCUpdaterVersionCompare(@"2.0", @"Beta01",
                                      @"2.0", @"beta1") ==
                  NSOrderedSame,
              "comparator equates the same respellings");
        // Cross-class build tie: numeric "0" vs a known
        // non-numeric build are different builds, never the
        // same version; unknown build still ties with "0",
        // and a positive numeric build outranks non-numeric.
        CHECK(LCUpdaterVersionCompare(@"2.0", @"0",
                                      @"2.0", @"beta1") ==
                  NSOrderedAscending &&
              LCUpdaterVersionCompare(@"2.0", @"beta1",
                                      @"2.0", @"0") ==
                  NSOrderedDescending &&
              !LCUpdaterVersionMatchesInstalled(@"2.0", @"beta1",
                                               @"2.0", @"0") &&
              LCUpdaterVersionMatchesInstalled(@"2.0", nil,
                                              @"2.0", @"0") &&
              LCUpdaterVersionCompare(@"2.0", @"1",
                                      @"2.0", @"beta1") ==
                  NSOrderedDescending,
              "build 0 vs non-numeric build is not same version");
        // Overflow / suffix semantics (beta.22 review): >LLONG_MAX
        // components order distinctly; +build metadata is ignored;
        // hotfix is post-release, beta stays prerelease.
        CHECK(LCUpdaterVersionCompare(@"1.99999999999999999999", nil,
                                      @"1.99999999999999999998", nil) == NSOrderedDescending &&
              LCUpdaterVersionCompare(@"1.0+build1", nil, @"1.0", nil) == NSOrderedSame &&
              LCUpdaterVersionCompare(@"1.0-hotfix", nil, @"1.0", nil) == NSOrderedDescending &&
              LCUpdaterVersionCompare(@"1.0-beta", nil, @"1.0", nil) == NSOrderedAscending &&
              LCUpdaterVersionCompare(@"1.0", @"99999999999999999999",
                                      @"1.0", @"99999999999999999998") == NSOrderedDescending,
              "overflow, +build and hotfix ordering");
        // Self-update same-version guard (beta.8 log claimed a
        // newer version at the installed version): identical
        // beta versions are never older, in any spelling; the
        // next beta and the release are.
        CHECK(LCUpdaterVersionCompare(@"1.5.25-beta.8", nil,
                                      @"1.5.25-beta.8", nil) ==
                  NSOrderedSame &&
              !LCUpdaterVersionIsOlder(@"1.5.25-beta.8", nil,
                                       @"1.5.25-beta.8", nil) &&
              !LCUpdaterVersionIsOlder(@"1.5.25-beta.8", nil,
                                       @"v1.5.25-beta8", nil) &&
              !LCUpdaterVersionIsOlder(@"1.5.25-beta.9", nil,
                                       @"1.5.25-beta.8", nil),
              "same beta version is not newer");
        CHECK(LCUpdaterVersionIsOlder(@"1.5.25-beta.8", nil,
                                      @"1.5.25-beta.9", nil) &&
              LCUpdaterVersionIsOlder(@"1.5.25-beta.9", nil,
                                      @"1.5.25-beta.10", nil) &&
              LCUpdaterVersionIsOlder(@"1.5.25-beta.8", nil,
                                      @"1.5.25", nil) &&
              !LCUpdaterVersionIsOlder(@"1.5.25", nil,
                                       @"1.5.25-beta.9", nil),
              "next beta and release are newer, beta is not newer than release");
        // Baseline seeded in one spelling, source respells:
        // no source-only alert. Dedupe mark in one spelling,
        // candidate in the other: no re-alert.
        NSDictionary *respellBaseline = @{
            @"com.example.app": @{@"version": @"2.0:beta",
                                  @"build": @"20a"},
        };
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0-beta",
                              @"20b", NO, NO)],
                  followed, respellBaseline, @[]).count == 0,
              "respelled baseline version/build does not alert");
        NSDictionary *betaBaseline = @{
            @"com.example.app": @{@"version": @"2.0-beta.1"},
        };
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0-beta1",
                              nil, NO, NO)],
                  followed, betaBaseline, @[]).count == 0,
              "beta.1 baseline does not alert on beta1 respelling");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"beta1",
                              nil, YES, NO)],
                  followed, @{},
                  @[@"follow:com.example.app|Beta01|"]).count == 0,
              "Beta01 dedupe mark suppresses beta1 candidate");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.app", @"2.0-beta2",
                              nil, NO, NO)],
                  followed, betaBaseline, @[]).count == 1,
              "genuinely newer beta still alerts");

        // Dual equivalent follows: unfollow removes every
        // identity and every baseline; baselines reconcile
        // across equivalents with the newest winning.
        NSDictionary *dualFollowed = @{
            @"com.example.x": @{@"appName": @"Example"},
            @"com.example.y": @{@"appName": @"Example"},
            @"com.other": @{@"appName": @"Other"},
        };
        NSDictionary *dualBaselines = @{
            @"com.example.x": @{@"version": @"2.0"},
            @"com.example.y": @{@"version": @"2.1"},
            @"com.other": @{@"version": @"1.0"},
        };
        NSDictionary *afterUnfollow =
            LCUpdaterFollowedAppsRemovingBundleKeys(
                dualFollowed,
                @[@"Com.Example.X", @"com.example.y"]);
        CHECK(afterUnfollow.count == 1 &&
              afterUnfollow[@"com.other"] != nil,
              "unfollow removes all equivalent follows");
        NSDictionary *baselinesAfterUnfollow =
            LCUpdaterFollowBaselinesRemovingBundleKeys(
                dualBaselines,
                @[@"com.example.x", @"com.example.y"]);
        CHECK(baselinesAfterUnfollow.count == 1 &&
              baselinesAfterUnfollow[@"com.other"] != nil,
              "unfollow removes all equivalent baselines");
        NSDictionary *reconciledDual =
            LCUpdaterFollowBaselinesReconciledAcrossGroups(
                dualBaselines,
                @[@[@"com.example.x", @"com.example.y"]]);
        CHECK([reconciledDual[@"com.example.x"][@"version"]
                  isEqualToString:@"2.1"] &&
              [reconciledDual[@"com.example.y"][@"version"]
                  isEqualToString:@"2.1"],
              "baseline reconcile: newest wins under both keys");
        NSDictionary *seededLower =
            LCUpdaterFollowBaselinesByApplyingBaseline(
                dualBaselines,
                @[@"com.example.x", @"com.example.y"],
                @"1.9", nil);
        CHECK([seededLower[@"com.example.x"][@"version"]
                  isEqualToString:@"2.1"],
              "seeding an older version never lowers the floor");
        NSDictionary *advancedDual =
            LCUpdaterFollowBaselinesByApplyingBaseline(
                dualBaselines,
                @[@"com.example.x", @"com.example.y"],
                @"2.2", @"5");
        CHECK([advancedDual[@"com.example.x"][@"version"]
                  isEqualToString:@"2.2"] &&
              [advancedDual[@"com.example.y"][@"build"]
                  isEqualToString:@"5"],
              "advance applies under every equivalent");
        // Priority selection reads the newest floor even when
        // the stored baselines still diverge.
        LCUpdaterFollowCandidate *dualCandidate =
            Candidate(@"com.example.x", @"2.1", nil, NO, NO);
        dualCandidate.aliasBundleIdentifiers =
            @[@"com.example.y"];
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[dualCandidate], dualFollowed, dualBaselines,
                  @[]).count == 0,
              "divergent dual baselines: newest floor suppresses");
        CHECK(LCUpdaterPriorityFollowCandidates(
                  @[Candidate(@"com.example.x", @"2.2", nil,
                              NO, NO)],
                  dualFollowed, dualBaselines, @[]).count == 1,
              "version past newest dual floor alerts");

        // Config restore pair reconciliation.
        NSDictionary *restoredFollowsOut = nil;
        NSDictionary *restoredBaselinesOut = nil;
        NSArray *seedPendingOut = nil;
        // Backup carries follows only: orphan existing baseline
        // for a newly introduced follow drops, missing
        // baseline seeds from the current version.
        LCUpdaterReconcileRestoredFollowState(
            @{@"com.example.app": @{@"appName": @"Example"}},
            nil,
            @{},
            @{@"com.example.app": @{@"version": @"9.9"},
              @"com.orphan": @{@"version": @"9.9"}},
            @{@"com.example.app": @{@"version": @"2.0",
                                    @"build": @"20"}},
            @[],
            &restoredFollowsOut, &restoredBaselinesOut,
            &seedPendingOut);
        CHECK([restoredBaselinesOut[@"com.example.app"][@"version"]
                  isEqualToString:@"2.0"] &&
              restoredBaselinesOut[@"com.orphan"] == nil &&
              seedPendingOut.count == 0,
              "restore follows-only: orphan dropped, current seeded");
        // No current version known: seed pending, no orphan
        // floor inherited.
        LCUpdaterReconcileRestoredFollowState(
            @{@"com.example.app": @{@"appName": @"Example"}},
            nil, @{},
            @{@"com.example.app": @{@"version": @"9.9"}},
            @{}, @[],
            &restoredFollowsOut, &restoredBaselinesOut,
            &seedPendingOut);
        CHECK(restoredBaselinesOut.count == 0 &&
              [seedPendingOut isEqual:@[@"com.example.app"]],
              "restore unknown current: seed pending, orphan cleared");
        // Sources/bindings restored too: currentVersions is
        // withheld (the snapshot predates the restored
        // configuration), so a missing baseline stays
        // seed-pending for the post-refresh snapshot instead
        // of seeding from the stale one.
        LCUpdaterReconcileRestoredFollowState(
            @{@"com.example.app": @{@"appName": @"Example"}},
            @{}, @{}, @{}, nil, @[],
            &restoredFollowsOut, &restoredBaselinesOut,
            &seedPendingOut);
        CHECK(restoredBaselinesOut.count == 0 &&
              [seedPendingOut isEqual:@[@"com.example.app"]],
              "restore with stale snapshot: missing baseline pending");
        // Backup carries baselines only: non-followed baselines
        // drop, followed keep theirs, missing seeds current.
        LCUpdaterReconcileRestoredFollowState(
            nil,
            @{@"com.example.app": @{@"version": @"1.5"},
              @"com.orphan": @{@"version": @"9.9"}},
            @{@"com.example.app": @{@"appName": @"Example"},
              @"com.other": @{@"appName": @"Other"}},
            @{@"com.other": @{@"version": @"3.0"}},
            @{@"com.other": @{@"version": @"3.1"}},
            @[],
            &restoredFollowsOut, &restoredBaselinesOut,
            &seedPendingOut);
        CHECK(restoredFollowsOut.count == 2 &&
              [restoredBaselinesOut[@"com.example.app"][@"version"]
                  isEqualToString:@"1.5"] &&
              [restoredBaselinesOut[@"com.other"][@"version"]
                  isEqualToString:@"3.1"] &&
              restoredBaselinesOut[@"com.orphan"] == nil,
              "restore baselines-only: orphan dropped, missing seeded");
        // Both keys, dual equivalents divergent: newest floor
        // under both followed identities.
        LCUpdaterReconcileRestoredFollowState(
            dualFollowed, dualBaselines, @{}, @{}, @{},
            @[@[@"com.example.x", @"com.example.y"]],
            &restoredFollowsOut, &restoredBaselinesOut,
            &seedPendingOut);
        // com.other is followed with its own baseline in the
        // fixture, so it keeps 1.0 — only non-followed
        // baselines drop.
        CHECK([restoredBaselinesOut[@"com.example.x"][@"version"]
                  isEqualToString:@"2.1"] &&
              [restoredBaselinesOut[@"com.example.y"][@"version"]
                  isEqualToString:@"2.1"] &&
              [restoredBaselinesOut[@"com.other"][@"version"]
                  isEqualToString:@"1.0"] &&
              seedPendingOut.count == 0,
              "restore dual equivalents share newest baseline");
        // Already followed before restore, backup follows only:
        // the existing floor is trusted, not reseeded.
        LCUpdaterReconcileRestoredFollowState(
            @{@"com.example.app": @{@"appName": @"Example"}},
            nil,
            @{@"com.example.app": @{@"appName": @"Example"}},
            @{@"com.example.app": @{@"version": @"1.5"}},
            @{@"com.example.app": @{@"version": @"2.0"}},
            @[],
            &restoredFollowsOut, &restoredBaselinesOut,
            &seedPendingOut);
        CHECK([restoredBaselinesOut[@"com.example.app"][@"version"]
                  isEqualToString:@"1.5"],
              "restore keeps existing floor for already-followed app");
        // Neither key: stores untouched.
        LCUpdaterReconcileRestoredFollowState(
            nil, nil, dualFollowed, dualBaselines, @{}, @[],
            &restoredFollowsOut, &restoredBaselinesOut,
            &seedPendingOut);
        CHECK([restoredFollowsOut isEqual:dualFollowed] &&
              [restoredBaselinesOut isEqual:dualBaselines] &&
              seedPendingOut.count == 0,
              "restore without follow keys leaves stores untouched");


        // Sixth review round, finding 1: a stale (pre-restore)
        // snapshot contributes NO binding pairs to the restore
        // reconcile, so a baseline recorded under a pre-restore
        // binding equivalent does not transfer through it.
        NSArray *preRestorePairs =
            @[@[@"com.example.x", @"com.example.y"]];
        NSArray *stalePairs =
            LCUpdaterRestoreBindingPairs(YES, preRestorePairs);
        NSArray *freshPairs =
            LCUpdaterRestoreBindingPairs(NO, preRestorePairs);
        CHECK((stalePairs.count == 0),
              "stale snapshot restore uses no binding pairs");
        CHECK(([freshPairs isEqual:preRestorePairs]),
              "fresh snapshot restore keeps binding pairs");
        CHECK((LCUpdaterRestoreBindingPairs(NO, nil).count == 0),
              "nil binding pairs stay empty");
        // Baseline recorded only under the equivalent Y:
        // stale pairs cannot transfer it to the followed X,
        // fresh pairs can.
        NSDictionary *baselineUnderY = @{
            @"com.example.y": @{@"version": @"2.1"},
        };
        LCUpdaterReconcileRestoredFollowState(
            @{@"com.example.x": @{}}, baselineUnderY, @{}, @{},
            @{}, stalePairs,
            &restoredFollowsOut, &restoredBaselinesOut,
            &seedPendingOut);
        CHECK((restoredBaselinesOut.count == 0 &&
               [seedPendingOut isEqual:@[@"com.example.x"]]),
              "stale pairs: equivalent baseline does not transfer");
        LCUpdaterReconcileRestoredFollowState(
            @{@"com.example.x": @{}}, baselineUnderY, @{}, @{},
            @{}, freshPairs,
            &restoredFollowsOut, &restoredBaselinesOut,
            &seedPendingOut);
        CHECK(([restoredBaselinesOut[@"com.example.x"][@"version"]
                   isEqualToString:@"2.1"] &&
               seedPendingOut.count == 0),
              "fresh pairs: equivalent baseline transfers");
        // Still-awaiting with stale pairs: residue followed
        // only under the pre-restore equivalent drops, while
        // the reconcile's own pending entry (the followed
        // key) is what survives.
        NSArray *staleAwaiting =
            LCUpdaterFollowSeedPendingKeysStillAwaitingSeed(
                @[@"com.example.x"],
                @{@"com.example.y": @{}}, @{}, stalePairs);
        CHECK((staleAwaiting.count == 0),
              "stale pairs: pending residue does not ride equivalent");

        // Finding 2: a manual follow during the deferred
        // restore joins seed-pending instead of seeding from
        // the stale snapshot; otherwise pending is unchanged.
        NSArray *manualPending =
            LCUpdaterFollowSeedPendingKeysAfterManualFollow(
                @[@"com.other"], @"Com.Example.App", YES);
        NSArray *expectedManualPending =
            @[@"com.other", @"com.example.app"];
        CHECK(([manualPending isEqual:expectedManualPending]),
              "manual follow during deferral joins seed-pending");
        NSArray *manualPendingDeduped =
            LCUpdaterFollowSeedPendingKeysAfterManualFollow(
                manualPending, @"com.example.app", YES);
        CHECK(([manualPendingDeduped
                   isEqual:expectedManualPending]),
              "manual follow seed-pending dedupes");
        NSArray *manualNotDeferred =
            LCUpdaterFollowSeedPendingKeysAfterManualFollow(
                @[@"com.other"], @"com.example.app", NO);
        CHECK(([manualNotDeferred isEqual:@[@"com.other"]]),
              "manual follow without deferral seeds now");
        NSArray *manualBlank =
            LCUpdaterFollowSeedPendingKeysAfterManualFollow(
                @[], @"  ", YES);
        CHECK((manualBlank.count == 0),
              "manual follow blank bundle adds no pending");

        // Finding 3: a single-source merge publishes only
        // while its base is still the latest snapshot and
        // the base stamp, capture generation and current
        // generation all agree; any disagreement means a
        // full refresh instead of resurrecting the base.
        CHECK((LCUpdaterSingleSourceMergeCanPublish(YES, 7, 7, 7)),
              "single-source merge publishes when base current");
        CHECK((!LCUpdaterSingleSourceMergeCanPublish(NO, 7, 7, 7)),
              "single-source merge blocked when base superseded");
        CHECK((!LCUpdaterSingleSourceMergeCanPublish(YES, 7, 7, 8)),
              "single-source merge blocked when generation moved");
        CHECK((!LCUpdaterSingleSourceMergeCanPublish(NO, 7, 7, 8)),
              "single-source merge blocked when both moved");
        // Base already stale at capture: capture and current
        // agree (7), but the base predates the state change
        // (6) and no newer snapshot has published yet.
        CHECK((!LCUpdaterSingleSourceMergeCanPublish(YES, 6, 7, 7)),
              "single-source merge blocked when base stale at capture");

        // Finding 4: seed-pending seeds only from a
        // successfully fetched owning status. Cache/error
        // payloads (successfullyFetched NO — the disk-cache
        // relaunch case included, where usedCache is NO) keep
        // the app pending, and its source-only candidate is
        // suppressed while unseeded. Provenance also rests
        // on the fetch itself bypassing URLCache: under the
        // protocol cache policy a URLCache-served response
        // could pose as a network success and seed from
        // bytes older than the version current at follow
        // time, so source payloads always reload ignoring
        // the local cache.
        CHECK((LCUpdaterSourcePayloadCachePolicy() ==
               NSURLRequestReloadIgnoringLocalCacheData),
              "source payload fetch bypasses URLCache");
        LCUpdaterFollowSourceVersion *(^provenanceVersion)(
            NSString *, BOOL, BOOL) =
            ^LCUpdaterFollowSourceVersion *(NSString *version,
                                            BOOL downloadable,
                                            BOOL fetched) {
            LCUpdaterFollowSourceVersion *entry =
                [[LCUpdaterFollowSourceVersion alloc] init];
            entry.bundleIdentifier = @"com.example.app";
            entry.appName = @"Example";
            entry.version = version;
            entry.downloadable = downloadable;
            entry.successfullyFetched = fetched;
            return entry;
        };
        // Relaunch disk cache only: newest downloadable is
        // known, but nothing is seedable.
        LCUpdaterFollowSourceSelection *diskCacheSelection =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"2.0", YES, NO),
            ]);
        CHECK(([diskCacheSelection.newestDownloadable.version
                   isEqualToString:@"2.0"] &&
               diskCacheSelection.newestSeedableDownloadable == nil),
              "disk-cache payload does not seed pending baseline");
        // Newer downloadable in a cache/error payload, older
        // fetched: seeding the older floor would alert for
        // the cached current version, so nothing seeds.
        LCUpdaterFollowSourceSelection *cacheNewerSelection =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"1.0", YES, YES),
                provenanceVersion(@"2.0", YES, NO),
            ]);
        CHECK((cacheNewerSelection.newestSeedableDownloadable
                   == nil),
              "cache newer than fetched blocks seeding");
        // Newest downloadable fetched, older cache: seeds.
        LCUpdaterFollowSourceSelection *fetchedNewerSelection =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"1.0", YES, NO),
                provenanceVersion(@"2.0", YES, YES),
            ]);
        CHECK(([fetchedNewerSelection.newestSeedableDownloadable
                   .version isEqualToString:@"2.0"]),
              "fetched newest downloadable seeds pending baseline");
        // Same version in both: the fetched entry wins the
        // tie regardless of order, so pending can clear.
        LCUpdaterFollowSourceSelection *tieSelection =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"2.0", YES, NO),
                provenanceVersion(@"2.0", YES, YES),
            ]);
        CHECK((tieSelection.newestSeedableDownloadable != nil &&
               tieSelection.newestSeedableDownloadable
                   .successfullyFetched),
              "fetched entry wins provenance tie");
        // Locked fetched newest over downloadable cache: the
        // downloadable floor is still unproven, no seed.
        LCUpdaterFollowSourceSelection *lockedFetchedSelection =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"3.0", NO, YES),
                provenanceVersion(@"2.0", YES, NO),
            ]);
        CHECK((lockedFetchedSelection.newestSeedableDownloadable
                   == nil),
              "locked fetched newest does not seed cache floor");
        // Locked cache newest over downloadable fetched: the
        // downloadable floor seeds; the locked version alerts
        // when it becomes downloadable.
        LCUpdaterFollowSourceSelection *lockedCacheSelection =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"3.0", NO, NO),
                provenanceVersion(@"2.0", YES, YES),
            ]);
        CHECK(([lockedCacheSelection.newestSeedableDownloadable
                   .version isEqualToString:@"2.0"]),
              "downloadable fetched floor seeds under locked cache");
        // Present-but-locked in a fetched payload clears
        // seed-pending WITHOUT a baseline (mirror manual
        // follow): the signal distinguishes that fetched
        // answer from absent / cache-only, where the fetched
        // state is unknown and pending must stay — otherwise
        // the unlock itself seeded the floor and the version
        // never alerted.
        LCUpdaterFollowSourceSelection *lockedFetchedOnly =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"3.0", NO, YES),
            ]);
        CHECK((lockedFetchedOnly
                   .presentWithoutDownloadableInFetchedPayload &&
               lockedFetchedOnly.newestDownloadable == nil &&
               lockedFetchedOnly.newestSeedableDownloadable
                   == nil),
              "locked fetched payload clears pending, no baseline");
        LCUpdaterFollowSourceSelection *lockedCacheOnly =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"3.0", NO, NO),
            ]);
        CHECK((!lockedCacheOnly
                    .presentWithoutDownloadableInFetchedPayload),
              "locked cache-only payload keeps pending");
        CHECK((!LCUpdaterSelectFollowSourceVersions(@[])
                    .presentWithoutDownloadableInFetchedPayload),
              "absent app keeps pending");
        CHECK((!LCUpdaterSelectFollowSourceVersions(nil)
                    .presentWithoutDownloadableInFetchedPayload),
              "no versions at all keeps pending");
        // Locked fetched + downloadable cache: that cached
        // version may be current at restore time, so pending
        // stays until its fetch succeeds and seeds it.
        LCUpdaterFollowSourceSelection *lockedFetchedCacheDL =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"3.0", NO, YES),
                provenanceVersion(@"2.0", YES, NO),
            ]);
        CHECK((!lockedFetchedCacheDL
                    .presentWithoutDownloadableInFetchedPayload &&
               lockedFetchedCacheDL
                       .newestSeedableDownloadable == nil),
              "downloadable cache blocks locked-fetched clear");
        // Locked in both fetched and cache, nothing
        // downloadable anywhere: still the fetched answer.
        CHECK((LCUpdaterSelectFollowSourceVersions(@[
                    provenanceVersion(@"3.0", NO, NO),
                    provenanceVersion(@"2.0", NO, YES),
                ]).presentWithoutDownloadableInFetchedPayload),
              "locked fetched+cache clears pending");
        // Any downloadable fetched version seeds instead:
        // the signal stays off (locked newest over it alerts
        // on unlock past the seeded floor).
        LCUpdaterFollowSourceSelection *lockedOverFetchedDL =
            LCUpdaterSelectFollowSourceVersions(@[
                provenanceVersion(@"3.0", NO, YES),
                provenanceVersion(@"2.0", YES, YES),
            ]);
        CHECK((!lockedOverFetchedDL
                    .presentWithoutDownloadableInFetchedPayload &&
               [lockedOverFetchedDL.newestSeedableDownloadable
                   .version isEqualToString:@"2.0"]),
              "downloadable fetched seeds, no locked clear");
        // The unlock preflight / blank-code recovery fetch
        // publishes no snapshot, so its still-locked payload
        // must be fed to seed-pending as a fetched observation
        // explicitly — otherwise pending survived into the
        // post-unlock refresh, which seeded the unlocked
        // version as the baseline and the unlock never
        // alerted. Present locked with nothing downloadable
        // anywhere clears without a baseline; every other
        // combination keeps pending — including elsewhere
        // UNKNOWN (no snapshot yet, or a pre-restore stale
        // snapshot): its negative answer cannot rule out a
        // downloadable version in the current configuration.
        CHECK((LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                   YES, NO, NO, YES)),
              "still-locked unlock payload clears pending");
        CHECK((!LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                   YES, YES, NO, YES)),
              "already-unlocked payload keeps pending to seed");
        CHECK((!LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                   YES, NO, YES, YES)),
              "downloadable elsewhere keeps pending to seed");
        CHECK((!LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                   YES, YES, YES, YES)),
              "downloadable payload and elsewhere keeps pending");
        CHECK((!LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                   NO, NO, NO, YES)),
              "absent from unlock payload keeps pending");
        CHECK((!LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                   NO, YES, YES, YES)),
              "absent app never clears on unlock payload");
        CHECK((!LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                   YES, NO, NO, NO)),
              "stale/nil snapshot elsewhere unknown keeps pending");
        CHECK((!LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                   YES, NO, YES, NO)),
              "unknown elsewhere never clears either way");
        // Every seed-pending app in the same source is
        // observed, not only the unlock target: the target
        // and another locked app clear, an app downloadable
        // elsewhere and an absent app stay pending (and a
        // clearable spelling canonicalizes).
        NSArray *unlockPending = @[
            @"com.example.target", @"com.example.other-locked",
            @"com.example.elsewhere", @"com.example.absent",
        ];
        NSMutableArray *unlockClearable = [NSMutableArray array];
        if (LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                YES, NO, NO, YES)) {
            [unlockClearable addObject:@"COM.EXAMPLE.TARGET"];
        }
        if (LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                YES, NO, NO, YES)) {
            [unlockClearable addObject:@"com.example.other-locked"];
        }
        if (LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                YES, NO, YES, YES)) {
            [unlockClearable addObject:@"com.example.elsewhere"];
        }
        if (LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                NO, NO, NO, YES)) {
            [unlockClearable addObject:@"com.example.absent"];
        }
        CHECK(([LCUpdaterFollowSeedPendingKeysRemovingBundleKeys(
                    unlockPending, unlockClearable)
                   isEqual:@[@"com.example.elsewhere",
                             @"com.example.absent"]]),
              "unlock payload clears other locked pending apps");
        // Suppression while unseeded, through equivalents:
        // priority skips it without claiming, pending keeps
        // its ordinary mark, ordinary never sees it.
        CHECK((LCUpdaterFollowSeedPendingCoversBundleKeys(
                   @[@"com.example.y"],
                   @[@"com.example.x", @"com.example.y"])),
              "seed-pending covers binding equivalent");
        CHECK((!LCUpdaterFollowSeedPendingCoversBundleKeys(
                   @[@"com.example.y"], @[@"com.example.x"])),
              "seed-pending does not cover other apps");
        LCUpdaterFollowCandidate *pendingCandidate =
            Candidate(@"com.example.app", @"2.0", nil, NO, NO);
        pendingCandidate.baselineSeedPending = YES;
        CHECK((LCUpdaterPriorityFollowCandidates(
                   @[pendingCandidate], followed, @{}, @[])
                   .count == 0),
              "seed-pending source-only candidate suppressed");
        NSArray *pendingIdentifiers =
            LCUpdaterPendingAppIdentifiers(@[pendingCandidate]);
        CHECK(([pendingIdentifiers
                   isEqual:@[@"app:com.example.app|2.0|"]]),
              "seed-pending candidate stays pending for seen marks");
        CHECK((LCUpdaterOrdinaryVisibleAppIdentifiers(
                   @[pendingCandidate], followed).count == 0),
              "seed-pending candidate never ordinary-visible");
        // Once seeded at the current version it does not
        // alert; a genuinely newer version does.
        NSDictionary *seededBaseline = @{
            @"com.example.app": @{@"version": @"2.0"},
        };
        LCUpdaterFollowCandidate *seededCandidate =
            Candidate(@"com.example.app", @"2.0", nil, NO, NO);
        CHECK((LCUpdaterPriorityFollowCandidates(
                   @[seededCandidate], followed, seededBaseline,
                   @[]).count == 0),
              "seeded current version does not alert");
        LCUpdaterFollowCandidate *newerCandidate =
            Candidate(@"com.example.app", @"2.1", nil, NO, NO);
        CHECK((LCUpdaterPriorityFollowCandidates(
                   @[newerCandidate], followed, seededBaseline,
                   @[]).count == 1),
              "version past seeded baseline alerts");
        // An installed update is news even while the
        // source-only floor is still seed-pending.
        LCUpdaterFollowCandidate *installedPending =
            Candidate(@"com.example.app", @"2.0", nil, YES, NO);
        installedPending.baselineSeedPending = YES;
        CHECK((LCUpdaterPriorityFollowCandidates(
                   @[installedPending], followed, @{}, @[])
                   .count == 1),
              "installed update alerts despite seed-pending");

        // Downloadable semantics match the UI: the lock flag
        // alone never makes a version undownloadable
        // (post-unlock payloads keep lock:1 with real URLs);
        // only a rejected / policy-refused download does.
        CHECK((LCUpdaterFollowVersionIsDownloadable(
                   YES, NO, YES)),
              "locked-flagged downloadable version counts");
        CHECK((LCUpdaterFollowVersionIsDownloadable(
                   NO, NO, YES)),
              "unlocked downloadable version counts");
        CHECK((!LCUpdaterFollowVersionIsDownloadable(
                   YES, YES, YES)),
              "rejected download never counts");
        CHECK((!LCUpdaterFollowVersionIsDownloadable(
                   YES, NO, NO)),
              "policy-refused download never counts");
        CHECK((!LCUpdaterFollowVersionIsDownloadable(
                   NO, NO, NO)),
              "missing download never counts");

        // Recorded repo identities survive sanitizing;
        // malformed ones drop; case duplicates merge repos.
        NSDictionary *repoFollows = LCUpdaterSanitizedFollowedApps(@{
            @"Com.Example.App": @{
                @"appName": @"Example",
                @"sourceRepos": @[@"Owner/Repo", @"owner/repo",
                                  @"no-slash", @"has space/x",
                                  @"a/b/c", @"/repo", @"owner/",
                                  @7, @"  Other/App  "],
            },
            @"com.example.app": @{
                @"sourceRepos": @[@"Third/App"],
            },
            @"com.bad-repos": @{@"sourceRepos": @"Owner/Repo"},
        });
        CHECK(([[NSSet setWithArray:
                   repoFollows[@"com.example.app"][@"sourceRepos"]]
                   isEqual:[NSSet setWithArray:
                       @[@"Owner/Repo", @"Other/App",
                         @"Third/App"]]]),
              "source repos sanitized, deduped, merged");
        CHECK((repoFollows[@"com.bad-repos"][@"sourceRepos"] == nil),
              "non-array source repos dropped");

        // Source-app inclusion: bundle key, bound identity,
        // recorded repo with blank bundle; a recorded repo
        // listing another bundle is re-pointed and excluded.
        NSArray<NSString *> *wanted = @[@"com.example.app"];
        NSArray<NSString *> *repos = @[@"Owner/Repo"];
        CHECK((LCUpdaterFollowSourceAppIncluded(
                   @"com.example.app", NO, nil, wanted, repos, NO)),
              "bundle-key match included");
        CHECK((LCUpdaterFollowSourceAppIncluded(
                   nil, NO, nil, wanted, repos, YES)),
              "bound blank-bundle app included");
        CHECK((LCUpdaterFollowSourceAppIncluded(
                   @"", YES, @"owner/repo", wanted, repos, NO)),
              "recorded repo blank bundle included");
        CHECK((!LCUpdaterFollowSourceAppIncluded(
                   @"com.other.app", YES, @"Owner/Repo",
                   wanted, repos, NO)),
              "recorded repo re-pointed excluded");
        CHECK((!LCUpdaterFollowSourceAppIncluded(
                   nil, YES, @"Someone/Else", wanted, repos, NO)),
              "unrecorded repo blank bundle excluded");
        CHECK((!LCUpdaterFollowSourceAppIncluded(
                   nil, NO, nil, wanted, repos, NO)),
              "unbound blank-bundle app excluded");
        CHECK((!LCUpdaterFollowSourceAppIncluded(
                   @"com.other.app", NO, nil, wanted, repos, NO)),
              "other bundle excluded");

        // Binding identity gate mirrors the pair rule.
        CHECK((LCUpdaterFollowBindingIdentityUsable(NO, NO)),
              "binding usable when uninstalled unlisted");
        CHECK((LCUpdaterFollowBindingIdentityUsable(NO, YES)),
              "binding usable when uninstalled listed");
        CHECK((LCUpdaterFollowBindingIdentityUsable(YES, NO)),
              "binding usable when installed unlisted");
        CHECK((!LCUpdaterFollowBindingIdentityUsable(YES, YES)),
              "binding ignored when installed and listed");

        // 500-entry notified-identifier eviction (tail kept).
        CHECK(LCUpdaterIdentifiersCappedToLimit(nil, 500).count == 0,
              "cap nil empty");
        CHECK(LCUpdaterIdentifiersCappedToLimit(@[], 500).count == 0,
              "cap empty stays empty");
        CHECK(([LCUpdaterIdentifiersCappedToLimit(@[@"a", @"b"], 500)
                  isEqualToArray:@[@"a", @"b"]]),
              "cap under limit unchanged");
        CHECK(([LCUpdaterIdentifiersCappedToLimit(@[@"a", @"b"], 2)
                  isEqualToArray:@[@"a", @"b"]]),
              "cap exact limit unchanged");
        CHECK(([LCUpdaterIdentifiersCappedToLimit(@[@"a", @"b", @"c"], 2)
                  isEqualToArray:@[@"b", @"c"]]),
              "cap over limit keeps newest");
        CHECK(LCUpdaterIdentifiersCappedToLimit(@[@"a"], 0).count == 0,
              "cap zero limit empty");
        NSMutableArray<NSString *> *many = [NSMutableArray array];
        for (NSInteger i = 0; i < 501; i++) {
            [many addObject:[NSString stringWithFormat:@"id%ld", (long)i]];
        }
        NSArray<NSString *> *capped =
            LCUpdaterIdentifiersCappedToLimit(many, 500);
        CHECK(capped.count == 500 &&
                  [capped.firstObject isEqualToString:@"id1"] &&
                  [capped.lastObject isEqualToString:@"id500"],
              "cap 501 to newest 500");

        // Persisted write caps: sanitizers keep a
        // deterministic 1000 (sorted keys), case-variant
        // merges still apply to kept entries.
        {
            NSMutableDictionary *many = [NSMutableDictionary dictionary];
            for (NSUInteger i = 0; i < 1005; i++) {
                many[[NSString stringWithFormat:@"com.example.app%04lu",
                      (unsigned long)i]] = @{@"appName": @"App"};
            }
            NSDictionary *cappedFollows =
                LCUpdaterSanitizedFollowedApps(many);
            CHECK(cappedFollows.count == 1000 &&
                      cappedFollows[@"com.example.app0000"] &&
                      !cappedFollows[@"com.example.app1004"],
                  "followed apps capped at 1000 sorted");
            NSMutableDictionary *manyBaselines =
                [NSMutableDictionary dictionary];
            for (NSUInteger i = 0; i < 1005; i++) {
                manyBaselines[[NSString stringWithFormat:
                    @"com.example.app%04lu", (unsigned long)i]] =
                    @{@"version": @"1.0"};
            }
            CHECK(LCUpdaterSanitizedFollowBaselines(manyBaselines)
                      .count == 1000,
                  "follow baselines capped at 1000");
        }
        // Full-refresh publish sequence: base identity,
        // sequence and generation must all be unchanged.
        CHECK(LCUpdaterFullRefreshCanPublish(YES, 7, 7, 3, 3),
              "full refresh publishes over unchanged base");
        CHECK(!LCUpdaterFullRefreshCanPublish(NO, 7, 7, 3, 3),
              "full refresh blocked when base replaced");
        CHECK(!LCUpdaterFullRefreshCanPublish(YES, 7, 8, 3, 3),
              "full refresh blocked when sequence advanced");
        CHECK(!LCUpdaterFullRefreshCanPublish(YES, 7, 7, 3, 4),
              "full refresh blocked when generation moved");

        // Only the published snapshot may be applied/badged:
        // unpublished disk paint and superseded completions
        // are identity-unequal to latest, nil never applies.
        {
            NSObject *latest = [[NSObject alloc] init];
            NSObject *other = [[NSObject alloc] init];
            CHECK(LCUpdaterSnapshotIsPublished(latest, latest),
                  "published snapshot applies");
            CHECK(!LCUpdaterSnapshotIsPublished(other, latest),
                  "unpublished/superseded snapshot blocked");
            CHECK(!LCUpdaterSnapshotIsPublished(nil, latest),
                  "nil snapshot blocked");
            CHECK(!LCUpdaterSnapshotIsPublished(other, nil),
                  "snapshot blocked with nothing published");
            CHECK(!LCUpdaterSnapshotIsPublished(nil, nil),
                  "nil blocked with nothing published");
        }

        // Cache writes: a cache written at/after fetch start
        // is a newer fetch's and stands; past the deadline a
        // missing cache is never resurrected, while before it
        // a missing cache is the first write.
        {
            NSDate *start =
                [NSDate dateWithTimeIntervalSince1970:1000];
            NSDate *before =
                [NSDate dateWithTimeIntervalSince1970:999];
            NSDate *at =
                [NSDate dateWithTimeIntervalSince1970:1000];
            NSDate *after =
                [NSDate dateWithTimeIntervalSince1970:1001];
            CHECK(LCUpdaterCacheWriteAllowed(before, start, NO),
                  "cache older than fetch start writable");
            CHECK(LCUpdaterCacheWriteAllowed(before, start, YES),
                  "zombie may refresh pre-fetch cache");
            CHECK(!LCUpdaterCacheWriteAllowed(at, start, NO),
                  "cache written at fetch start stands");
            CHECK(!LCUpdaterCacheWriteAllowed(after, start, NO),
                  "newer cache not overwritten in-deadline");
            CHECK(!LCUpdaterCacheWriteAllowed(after, start, YES),
                  "newer cache not overwritten by zombie");
            CHECK(LCUpdaterCacheWriteAllowed(nil, start, NO),
                  "first cache write allowed");
            CHECK(!LCUpdaterCacheWriteAllowed(nil, start, YES),
                  "zombie never resurrects deleted cache");
            CHECK(LCUpdaterCacheWriteAllowed(after, nil, NO),
                  "legacy caller without fetch start writes");
            CHECK(!LCUpdaterCacheWriteAllowed(nil, nil, YES),
                  "legacy zombie missing cache blocked");
        }

        // Health/marker stamps are FETCH-START stamps: a
        // stamp newer than fetch start blocks the older-start
        // fetch; equal/older/no stamp and unconditional
        // writers pass. An older-start fetch that completed
        // late (stamp = its start, 900) must not block a
        // newer-start fetch (1000) finishing after it.
        {
            NSDate *start =
                [NSDate dateWithTimeIntervalSince1970:1000];
            CHECK(LCUpdaterStampWriteAllowed(0, start),
                  "no stored stamp allows");
            CHECK(LCUpdaterStampWriteAllowed(999, start),
                  "older stamp allows");
            CHECK(LCUpdaterStampWriteAllowed(1000, start),
                  "equal stamp allows");
            CHECK(!LCUpdaterStampWriteAllowed(1001, start),
                  "newer stamp blocks older-start fetch");
            CHECK(LCUpdaterStampWriteAllowed(1001, nil),
                  "unconditional writer always stamps");
            CHECK(LCUpdaterStampWriteAllowed(900, start),
                  "late completion of older-start fetch does not block newer start");
        }

        // Deletion tombstone: a fetch started before the
        // deletion is blocked (even after a re-add); one
        // started at/after it passes; no tombstone never
        // blocks; a nil start cannot prove it postdates
        // the deletion.
        {
            NSDate *deleted =
                [NSDate dateWithTimeIntervalSince1970:2000];
            NSDate *before =
                [NSDate dateWithTimeIntervalSince1970:1999];
            NSDate *at =
                [NSDate dateWithTimeIntervalSince1970:2000];
            NSDate *after =
                [NSDate dateWithTimeIntervalSince1970:2001];
            CHECK(LCUpdaterDeletionTombstoneBlocks(
                      deleted, before),
                  "pre-deletion fetch blocked by tombstone");
            CHECK(!LCUpdaterDeletionTombstoneBlocks(
                      deleted, at),
                  "fetch starting at deletion passes");
            CHECK(!LCUpdaterDeletionTombstoneBlocks(
                      deleted, after),
                  "post-deletion (re-added) fetch passes");
            CHECK(!LCUpdaterDeletionTombstoneBlocks(
                      nil, before),
                  "no tombstone never blocks");
            CHECK(LCUpdaterDeletionTombstoneBlocks(
                      deleted, nil),
                  "nil fetch start blocked by tombstone");
            CHECK(!LCUpdaterDeletionTombstoneBlocks(
                      nil, nil),
                  "no tombstone, nil start passes");
        }

        // IfNeeded reuse: only a clean success stands in
        // for a fetch; error, cache fallback, or a failure
        // newer than the last success forces a retry.
        {
            NSDate *success =
                [NSDate dateWithTimeIntervalSince1970:1000];
            NSDate *failureBefore =
                [NSDate dateWithTimeIntervalSince1970:999];
            NSDate *failureAfter =
                [NSDate dateWithTimeIntervalSince1970:1001];
            CHECK(LCUpdaterCachedStatusReusableForIfNeeded(
                      NO, NO, nil, success),
                  "clean cached success reusable");
            CHECK(LCUpdaterCachedStatusReusableForIfNeeded(
                      NO, NO, failureBefore, success),
                  "older failure does not block reuse");
            CHECK(LCUpdaterCachedStatusReusableForIfNeeded(
                      NO, NO, success, success),
                  "failure at last success reusable");
            CHECK(!LCUpdaterCachedStatusReusableForIfNeeded(
                      YES, NO, nil, success),
                  "error status not reusable");
            CHECK(!LCUpdaterCachedStatusReusableForIfNeeded(
                      NO, YES, nil, success),
                  "cache-fallback status not reusable");
            CHECK(!LCUpdaterCachedStatusReusableForIfNeeded(
                      NO, NO, failureAfter, success),
                  "failure newer than success not reusable");
            CHECK(!LCUpdaterCachedStatusReusableForIfNeeded(
                      NO, NO, failureAfter, nil),
                  "failure with no success not reusable");
            CHECK(LCUpdaterCachedStatusReusableForIfNeeded(
                      NO, NO, nil, nil),
                  "no error/failure facts reusable");
        }

        // Cache-only preference: newer previous status
        // beats older disk cache; undated previous never
        // wins; dated previous beats undated cache.
        {
            NSDate *older =
                [NSDate dateWithTimeIntervalSince1970:1000];
            NSDate *newer =
                [NSDate dateWithTimeIntervalSince1970:2000];
            CHECK(LCUpdaterCacheOnlyPrefersPrevious(
                      newer, older),
                  "newer previous beats older cache");
            CHECK(!LCUpdaterCacheOnlyPrefersPrevious(
                      older, newer),
                  "older previous loses to newer cache");
            CHECK(!LCUpdaterCacheOnlyPrefersPrevious(
                      older, older),
                  "equal times keep disk cache");
            CHECK(!LCUpdaterCacheOnlyPrefersPrevious(
                      nil, older),
                  "undated previous never wins");
            CHECK(LCUpdaterCacheOnlyPrefersPrevious(
                      older, nil),
                  "dated previous beats undated cache");
            CHECK(!LCUpdaterCacheOnlyPrefersPrevious(
                      nil, nil),
                  "both undated keep disk cache");
        }

        // Honest refreshedAt: newest lastSuccessAt among
        // successfully fetched sources only; nil when
        // none fetched; malformed facts ignored.
        {
            NSDate *t1 =
                [NSDate dateWithTimeIntervalSince1970:1000];
            NSDate *t2 =
                [NSDate dateWithTimeIntervalSince1970:2000];
            NSDate *t3 =
                [NSDate dateWithTimeIntervalSince1970:3000];
            CHECK([LCUpdaterRefreshedAtFromFetchFacts(@[
                      @{@"fetched": @YES,
                        @"lastSuccessAt": t1},
                      @{@"fetched": @YES,
                        @"lastSuccessAt": t2},
                      @{@"fetched": @NO,
                        @"lastSuccessAt": t3},
                  ]) isEqualToDate:t2],
                  "newest fetched success wins");
            CHECK(LCUpdaterRefreshedAtFromFetchFacts(@[
                      @{@"fetched": @NO,
                        @"lastSuccessAt": t3},
                  ]) == nil,
                  "none fetched means nil refreshedAt");
            CHECK(LCUpdaterRefreshedAtFromFetchFacts(@[]) == nil,
                  "no facts means nil refreshedAt");
            CHECK(LCUpdaterRefreshedAtFromFetchFacts(nil) == nil,
                  "nil facts means nil refreshedAt");
            // Untyped collection: the junk entry is an
            // intentional malformed fixture, and a typed
            // array literal would not compile under
            // -Werror literal conversion.
            NSMutableArray *malformedFacts =
                [NSMutableArray array];
            [malformedFacts addObject:@{@"fetched": @YES}];
            [malformedFacts addObject:@{@"fetched": @"yes",
                                        @"lastSuccessAt": t3}];
            [malformedFacts addObject:@"junk"];
            [malformedFacts addObject:@{@"fetched": @YES,
                                        @"lastSuccessAt": t1}];
            CHECK([LCUpdaterRefreshedAtFromFetchFacts(
                       malformedFacts) isEqualToDate:t1],
                  "malformed facts ignored");
        }

        // Bounded dispatcher refill: never past the cap.
        CHECK(LCUpdaterFetchDispatchCount(10, 0, 6) == 6,
              "dispatcher fills to cap");
        CHECK(LCUpdaterFetchDispatchCount(10, 4, 6) == 2,
              "dispatcher refills freed slots");
        CHECK(LCUpdaterFetchDispatchCount(10, 6, 6) == 0,
              "dispatcher starts nothing at cap");
        CHECK(LCUpdaterFetchDispatchCount(10, 7, 6) == 0,
              "dispatcher starts nothing over cap");
        CHECK(LCUpdaterFetchDispatchCount(3, 0, 6) == 3,
              "dispatcher starts only queued jobs");
        CHECK(LCUpdaterFetchDispatchCount(0, 0, 6) == 0,
              "dispatcher idle with empty queue");

        // Dirty-suffix canonical identity matches the
        // comparator: case, "v" prefix, zero padding,
        // separator edges and +metadata respellings are one
        // version, distinct dirty suffixes stay distinct.
        CHECK([LCUpdaterVersionCanonicalComponent(@"1.0-Beta!", NO)
                  isEqualToString:@"1.0-beta!"] &&
              [LCUpdaterVersionCanonicalComponent(@"v1.00-beta!", NO)
                  isEqualToString:@"1.0-beta!"] &&
              [LCUpdaterVersionCanonicalComponent(@"1.0--beta!+meta", NO)
                  isEqualToString:@"1.0-beta!"] &&
              [LCUpdaterVersionCanonicalComponent(@"1.0.0-BETA!", NO)
                  isEqualToString:@"1.0-beta!"] &&
              ![LCUpdaterVersionCanonicalComponent(@"1.0-beta?", NO)
                  isEqualToString:@"1.0-beta!"] &&
              LCUpdaterVersionCompare(@"1.0-Beta!", nil,
                                      @"v1.00-beta!", nil) ==
                  NSOrderedSame,
              "dirty suffix identity matches comparator");
        CHECK([LCUpdaterVersionCanonicalComponent(@"-Beta!", NO)
                  isEqualToString:@"beta!"] &&
              [LCUpdaterVersionCanonicalComponent(@"Beta!+meta", NO)
                  isEqualToString:@"beta!"] &&
              [LCUpdaterFollowNotificationIdentifier(
                  @"com.example.app", @"1.0-Beta!", nil)
                  isEqualToString:LCUpdaterFollowNotificationIdentifier(
                      @"com.example.app", @"v1.0-beta!", nil)],
              "non-numeric dirty identity and follow dedupe agree");

        // Manual-follow seed-pending decision: unknown current
        // version joins, seedable seeds now, fetched-locked
        // stays out.
        CHECK(LCUpdaterFollowManualFollowJoinsSeedPending(
                  NO, NO, NO, NO),
              "manual follow without snapshot joins seed-pending");
        CHECK(LCUpdaterFollowManualFollowJoinsSeedPending(
                  YES, NO, NO, NO),
              "manual follow absent from sources joins seed-pending");
        CHECK(LCUpdaterFollowManualFollowJoinsSeedPending(
                  YES, NO, YES, NO),
              "cache-only downloadable joins seed-pending");
        CHECK(!LCUpdaterFollowManualFollowJoinsSeedPending(
                  YES, YES, YES, NO),
              "seedable downloadable seeds now");
        CHECK(!LCUpdaterFollowManualFollowJoinsSeedPending(
                  YES, NO, NO, YES),
              "fetched locked does not join seed-pending");

        // Store length caps: oversized name drops alone,
        // oversized bundle key / baseline version / build
        // drop the entry, seed-pending caps at 1000.
        {
            NSString *longName = [@"" stringByPaddingToLength:300
                withString:@"n" startingAtIndex:0];
            NSString *longKey = [@"" stringByPaddingToLength:300
                withString:@"k" startingAtIndex:0];
            NSString *longVersion = [@"" stringByPaddingToLength:200
                withString:@"9" startingAtIndex:0];
            NSDictionary *cappedFollows =
                LCUpdaterSanitizedFollowedApps(@{
                    @"com.example.app": @{@"appName": longName},
                    longKey: @{@"appName": @"App"},
                });
            CHECK(cappedFollows.count == 1 &&
                  cappedFollows[@"com.example.app"] != nil &&
                  cappedFollows[@"com.example.app"][@"appName"] == nil,
                  "oversized app name drops, oversized key drops entry");
            NSDictionary *cappedBaselines =
                LCUpdaterSanitizedFollowBaselines(@{
                    @"com.example.a": @{@"version": longVersion},
                    @"com.example.b": @{@"version": @"1.0",
                                        @"build": longVersion},
                    @"com.example.c": @{@"version": @"1.0",
                                        @"build": @"42"},
                    longKey: @{@"version": @"1.0"},
                });
            CHECK(cappedBaselines.count == 1 &&
                  cappedBaselines[@"com.example.c"] != nil,
                  "oversized baseline version/build/key drop entry");
            NSMutableArray *manyPending = [NSMutableArray array];
            for (NSUInteger i = 0; i < 1005; i++) {
                [manyPending addObject:[NSString stringWithFormat:
                    @"com.example.app%lu", (unsigned long)i]];
            }
            NSArray *cappedPending =
                LCUpdaterFollowSeedPendingKeysAfterManualFollow(
                    manyPending, @"com.example.new", YES);
            CHECK(cappedPending.count == 1000 &&
                  [cappedPending containsObject:@"com.example.new"],
                  "seed-pending caps at 1000, new key admitted");
            NSDictionary *appliedOversized =
                LCUpdaterFollowBaselinesByApplyingBaseline(
                    @{}, @[@"com.example.app"], longVersion, nil);
            CHECK(appliedOversized.count == 0,
                  "oversized proposed baseline ignored");
        }

        if (failures) {
            NSLog(@"%d follow policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"Follow policy tests passed");
        return 0;
    }
}
