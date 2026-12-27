// LCAppUpdater — macOS tests for source identity, toolbar fit and text bounds.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterPresentationPolicy.h"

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

static LCUpdaterSourceIdentityInput *LCInput(NSString *key,
                                             NSString *name,
                                             NSString *url) {
    return [LCUpdaterSourceIdentityInput inputWithStableKey:key
                                                 humanName:name
                                                 sourceURL:[NSURL URLWithString:url]
                                                  isGitHub:NO
                                            gitHubFullName:nil];
}

static LCUpdaterSourceIdentityInput *LCGitHubInput(NSString *key,
                                                   NSString *name,
                                                   NSString *fullName) {
    return [LCUpdaterSourceIdentityInput inputWithStableKey:key
                                                 humanName:name
                                                 sourceURL:[NSURL URLWithString:
                                                     [@"https://github.com/" stringByAppendingString:fullName]]
                                                  isGitHub:YES
                                            gitHubFullName:fullName];
}

int main(void) {
    int failures = 0;

    NSArray<LCUpdaterSourceDisplayIdentity *> *differentHosts =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(@"https://alpha.example/apps.json", @"Community",
                    @"https://alpha.example/apps.json"),
            LCInput(@"https://beta.example/apps.json", @"Community",
                    @"https://beta.example/apps.json")
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck(differentHosts.count == 2 &&
                        differentHosts[0].collisionMarked &&
                        differentHosts[1].collisionMarked &&
                        [differentHosts[0].marker isEqualToString:@"alpha.example"] &&
                        [differentHosts[1].marker isEqualToString:@"beta.example"] &&
                        [differentHosts[0].wideDisplayName isEqualToString:@"alpha.example · Community"] &&
                        [differentHosts[0].gridDisplayName isEqualToString:@"alpha.example"] &&
                        [differentHosts[0].stableKey isEqualToString:@"https://alpha.example/apps.json"] &&
                        [differentHosts[0].accessibleLabel containsString:@"Community"] &&
                        [differentHosts[0].accessibleLabel containsString:@"alpha.example/apps.json"] &&
                        [differentHosts[1].accessibleLabel containsString:@"beta.example/apps.json"],
                        @"duplicate names on different hosts get marker-first display and full spoken origins");

    NSArray<LCUpdaterSourceDisplayIdentity *> *unique =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(@"https://unique.example/apps.json", @"Unique",
                    @"https://unique.example/apps.json")
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck(unique.count == 1 && !unique[0].collisionMarked &&
                        [unique[0].wideDisplayName isEqualToString:@"Unique"] &&
                        [unique[0].gridDisplayName isEqualToString:@"Unique"] &&
                        [unique[0].accessibleLabel containsString:@"unique.example/apps.json"],
                        @"unique name has no marker but still includes its spoken origin");

    NSArray<LCUpdaterSourceDisplayIdentity *> *sameHost =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(@"https://apps.example/orgs/alpha/releases.json", @"Community",
                    @"https://apps.example/orgs/alpha/releases.json"),
            LCInput(@"https://apps.example/orgs/beta/releases.json", @"Community",
                    @"https://apps.example/orgs/beta/releases.json")
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck(sameHost.count == 2 &&
                        [sameHost[0].marker hasPrefix:@"alpha"] &&
                        [sameHost[1].marker hasPrefix:@"beta"] &&
                        [sameHost[0].marker containsString:@"apps.example"] &&
                        [sameHost[1].marker containsString:@"apps.example"],
                        @"same-host different paths put the distinguishing path component first");

    NSArray<LCUpdaterSourceDisplayIdentity *> *gitHubOwners =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCGitHubInput(@"fixture-alice/Repo", @"Community", @"alice/Repo"),
            LCGitHubInput(@"fixture-bob/Repo", @"Community", @"bob/Repo")
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck(gitHubOwners.count == 2 &&
                        [gitHubOwners[0].marker isEqualToString:@"Repo · alice"] &&
                        [gitHubOwners[1].marker isEqualToString:@"Repo · bob"] &&
                        [gitHubOwners[0].spokenOrigin isEqualToString:@"github.com/alice/Repo"] &&
                        [gitHubOwners[1].spokenOrigin isEqualToString:@"github.com/bob/Repo"] &&
                        [gitHubOwners[0].accessibleLabel containsString:@"Community"] &&
                        [gitHubOwners[0].accessibleLabel containsString:@"github.com/alice/Repo"],
                        @"GitHub collisions use repository then owner and preserve full spoken origin");

    NSArray<LCUpdaterSourceDisplayIdentity *> *gitHubRepos =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCGitHubInput(@"fixture-alice/RepoA", @"Community", @"alice/RepoA"),
            LCGitHubInput(@"fixture-alice/RepoB", @"Community", @"alice/RepoB")
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck([gitHubRepos[0].marker isEqualToString:@"RepoA"] &&
                        [gitHubRepos[1].marker isEqualToString:@"RepoB"] &&
                        [gitHubRepos[0].accessibleLabel containsString:@"github.com/alice/RepoA"],
                        @"GitHub repositories with different names stay distinct by repository");

    NSArray<LCUpdaterSourceDisplayIdentity *> *sharedPrefix =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(@"https://one.example/apps.json", @"Community Alpha",
                    @"https://one.example/apps.json"),
            LCInput(@"https://two.example/apps.json", @"Community Beta",
                    @"https://two.example/apps.json")
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck(sharedPrefix[0].collisionMarked && sharedPrefix[1].collisionMarked,
                        @"names sharing the first eight grapheme clusters are preflight-marked");

    NSDictionary<NSString *, NSString *> *measuredHeads = @{
        @"https://one.example/apps.json": @"Long ap…",
        @"https://two.example/apps.json": @"long AP…",
    };
    NSArray<LCUpdaterSourceDisplayIdentity *> *measured =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(@"https://one.example/apps.json", @"One",
                    @"https://one.example/apps.json"),
            LCInput(@"https://two.example/apps.json", @"Two",
                    @"https://two.example/apps.json")
        ], measuredHeads, @"Unnamed source", @"Source");
    failures += LCCheck(measured[0].collisionMarked && measured[1].collisionMarked,
                        @"measured identical visible heads create a surface collision");

    NSArray<LCUpdaterSourceDisplayIdentity *> *surfaceUnion =
        LCUpdaterResolveSourceDisplayIdentitiesForSurfaces(@[
            LCInput(@"https://one.example/apps.json", @"Alpha One",
                    @"https://one.example/apps.json"),
            LCInput(@"https://two.example/apps.json", @"Alpha Two",
                    @"https://two.example/apps.json")
        ], @[
            @{
                @"https://one.example/apps.json": @"Alpha One",
                @"https://two.example/apps.json": @"Alpha Two",
            },
            @{
                @"https://one.example/apps.json": @"Alpha…",
                @"https://two.example/apps.json": @"alpha…",
            }
        ], @"Unnamed source", @"Source");
    failures += LCCheck(surfaceUnion[0].collisionMarked && surfaceUnion[1].collisionMarked,
                        @"a collision on any concrete surface marks the shared identity map");

    NSArray<LCUpdaterSourceDisplayIdentity *> *surfaceDistinct =
        LCUpdaterResolveSourceDisplayIdentitiesForSurfaces(@[
            LCInput(@"https://one.example/apps.json", @"Alpha One",
                    @"https://one.example/apps.json"),
            LCInput(@"https://two.example/apps.json", @"Alpha Two",
                    @"https://two.example/apps.json")
        ], @[
            @{
                @"https://one.example/apps.json": @"Alpha One",
                @"https://two.example/apps.json": @"Alpha Two",
            },
            @{
                @"https://one.example/apps.json": @"Alpha O…",
                @"https://two.example/apps.json": @"Alpha T…",
            }
        ], @"Unnamed source", @"Source");
    failures += LCCheck(!surfaceDistinct[0].collisionMarked && !surfaceDistinct[1].collisionMarked,
                        @"different visible heads on every surface do not create a collision");

    NSArray<LCUpdaterSourceDisplayIdentity *> *unicode =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(@"https://one.example/apps.json", @"Café",
                    @"https://one.example/apps.json"),
            LCInput(@"https://two.example/apps.json", @"ＣＡＦＥ",
                    @"https://two.example/apps.json")
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck(unicode[0].collisionMarked && unicode[1].collisionMarked,
                        @"collision normalization folds case, width and diacritics");

    NSString *longRepo = @"this-repository-name-is-deliberately-longer-than-thirty-two-characters";
    NSArray<LCUpdaterSourceDisplayIdentity *> *ordinalForward =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCGitHubInput([@"fixture-alice/" stringByAppendingString:longRepo], @"Community",
                          [@"alice/" stringByAppendingString:longRepo]),
            LCGitHubInput([@"fixture-bob/" stringByAppendingString:longRepo], @"Community",
                          [@"bob/" stringByAppendingString:longRepo])
        ], nil, @"Unnamed source", @"Source");
    NSArray<LCUpdaterSourceDisplayIdentity *> *ordinalReverse =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCGitHubInput([@"fixture-bob/" stringByAppendingString:longRepo], @"Community",
                          [@"bob/" stringByAppendingString:longRepo]),
            LCGitHubInput([@"fixture-alice/" stringByAppendingString:longRepo], @"Community",
                          [@"alice/" stringByAppendingString:longRepo])
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck([ordinalForward[0].marker isEqualToString:@"Source 1"] &&
                        [ordinalForward[1].marker isEqualToString:@"Source 2"] &&
                        [ordinalReverse[0].marker isEqualToString:@"Source 2"] &&
                        [ordinalReverse[1].marker isEqualToString:@"Source 1"] &&
                        [ordinalForward[0].stableKey hasPrefix:@"fixture-alice/"],
                        @"overlong markers fall back to deterministic lexical ordinals without changing keys");

    NSArray<LCUpdaterSourceDisplayIdentity *> *sanitized =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(@"https://fixture-user:@alpha.example./apps.json?token=query-secret#fragment",
                    @" Community   Feed ",
                    @"https://fixture-user:@alpha.example./apps.json?token=query-secret#fragment")
        ], nil, @"Unnamed source", @"Source");
    LCUpdaterSourceDisplayIdentity *safe = sanitized.firstObject;
    NSString *visibleAndSpoken = [NSString stringWithFormat:@"%@|%@|%@",
                                  safe.wideDisplayName ?: @"",
                                  safe.spokenOrigin ?: @"",
                                  safe.accessibleLabel ?: @""];
    failures += LCCheck([safe.humanName isEqualToString:@"Community Feed"] &&
                        [safe.spokenOrigin isEqualToString:@"alpha.example/apps.json"] &&
                        [safe.accessibleLabel containsString:@"Community Feed"] &&
                        [safe.accessibleLabel containsString:@"alpha.example/apps.json"] &&
                        ![visibleAndSpoken containsString:@"fixture-user"] &&
                        ![visibleAndSpoken containsString:@"fixture-user"] &&
                        ![visibleAndSpoken containsString:@"query-secret"] &&
                        ![visibleAndSpoken containsString:@"fragment"] &&
                        ![safe.spokenOrigin hasSuffix:@"."],
                        @"display identity collapses names and strips userinfo, query, fragment and trailing host dot");

    NSString *queryKeyA = @"https://apps.example/feed.json?channel=alpha";
    NSString *queryKeyB = @"https://apps.example/feed.json?channel=beta";
    NSArray<LCUpdaterSourceDisplayIdentity *> *sameOriginForward =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(queryKeyA, @"Community", queryKeyA),
            LCInput(queryKeyB, @"Community", queryKeyB)
        ], nil, @"Unnamed source", @"Source");
    NSArray<LCUpdaterSourceDisplayIdentity *> *sameOriginReverse =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(queryKeyB, @"Community", queryKeyB),
            LCInput(queryKeyA, @"Community", queryKeyA)
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck(sameOriginForward.count == 2 &&
                        sameOriginReverse.count == 2 &&
                        [sameOriginForward[0].stableKey isEqualToString:queryKeyA] &&
                        [sameOriginForward[1].stableKey isEqualToString:queryKeyB] &&
                        [sameOriginReverse[0].stableKey isEqualToString:queryKeyB] &&
                        [sameOriginReverse[1].stableKey isEqualToString:queryKeyA] &&
                        [sameOriginForward[0].accessibleLabel containsString:@"Source 1"] &&
                        [sameOriginForward[1].accessibleLabel containsString:@"Source 2"] &&
                        ![sameOriginForward[0].accessibleLabel
                            isEqualToString:sameOriginForward[1].accessibleLabel] &&
                        ![sameOriginReverse[0].accessibleLabel
                            isEqualToString:sameOriginReverse[1].accessibleLabel] &&
                        [sameOriginForward[0].accessibleLabel containsString:@"Community"] &&
                        [sameOriginForward[0].accessibleLabel containsString:@"apps.example/feed.json"] &&
                        ![sameOriginForward[0].accessibleLabel containsString:@"channel=alpha"] &&
                        ![sameOriginForward[1].accessibleLabel containsString:@"channel=beta"],
                        @"equal names and sanitized origins get distinct accessible ordinals in both source orders");

    NSString *portKeyA = @"https://apps.example:8080/feed.json";
    NSString *portKeyB = @"https://apps.example:9090/feed.json";
    NSArray<LCUpdaterSourceDisplayIdentity *> *sameOriginPorts =
        LCUpdaterResolveSourceDisplayIdentities(@[
            LCInput(portKeyA, @"Community", portKeyA),
            LCInput(portKeyB, @"Community", portKeyB)
        ], nil, @"Unnamed source", @"Source");
    failures += LCCheck(sameOriginPorts.count == 2 &&
                        [sameOriginPorts[0].accessibleLabel containsString:@"Source 1"] &&
                        [sameOriginPorts[1].accessibleLabel containsString:@"Source 2"] &&
                        [sameOriginPorts[0].accessibleLabel containsString:@"apps.example/feed.json"] &&
                        ![sameOriginPorts[0].accessibleLabel containsString:@":8080"] &&
                        ![sameOriginPorts[1].accessibleLabel containsString:@":9090"],
                        @"different nondefault ports also use distinct accessible ordinals without leaking ports");

    NSString *gridKeyA = @"https://updates.longcommonprefix-a.test/feed.json";
    NSString *gridKeyB = @"https://updates.longcommonprefix-b.test/feed.json";
    NSDictionary<NSString *, NSNumber *> *tightBudgets = @{gridKeyA: @10, gridKeyB: @10};
    NSArray<LCUpdaterSourceDisplayIdentity *> *gridTight =
        LCUpdaterResolveSourceDisplayIdentitiesForSurfacesWithGridMarkerBudgets(@[
            LCInput(gridKeyA, @"Community", gridKeyA),
            LCInput(gridKeyB, @"Community", gridKeyB)
        ], nil, tightBudgets, @"Unnamed source", @"Source");
    NSArray<LCUpdaterSourceDisplayIdentity *> *gridRoomy =
        LCUpdaterResolveSourceDisplayIdentitiesForSurfacesWithGridMarkerBudgets(@[
            LCInput(gridKeyA, @"Community", gridKeyA),
            LCInput(gridKeyB, @"Community", gridKeyB)
        ], nil, @{gridKeyA: @40, gridKeyB: @40}, @"Unnamed source", @"Source");
    failures += LCCheck(gridTight.count == 2 &&
                        [gridTight[0].marker hasPrefix:@"updates.longcommonprefix-a"] &&
                        [gridTight[1].marker hasPrefix:@"updates.longcommonprefix-b"] &&
                        [gridTight[0].gridDisplayName isEqualToString:@"Source 1"] &&
                        [gridTight[1].gridDisplayName isEqualToString:@"Source 2"] &&
                        [gridRoomy[0].gridDisplayName hasPrefix:@"updates.longcommonprefix-a"] &&
                        [gridRoomy[1].gridDisplayName hasPrefix:@"updates.longcommonprefix-b"] &&
                        [gridTight[0].stableKey isEqualToString:gridKeyA] &&
                        [gridTight[1].stableKey isEqualToString:gridKeyB] &&
                        [gridTight[0].accessibleLabel containsString:@"updates.longcommonprefix-a.test/feed.json"],
                        @"final grid markers fall back to short ordinals only when the supplied budget cannot fit them");

    NSString *ordinaryGridA = @"https://apps.example/feed.json?channel=alpha";
    NSString *ordinaryGridB = @"https://apps.example/feed.json?channel=beta";
    NSString *overlongGridA =
        @"https://updates.longcommonprefix-a.verylongsubdomain.test/feed.json";
    NSString *overlongGridB =
        @"https://updates.longcommonprefix-b.verylongsubdomain.test/feed.json";
    NSString *budgetGridA = @"https://updates.longcommonprefix-a.test/feed.json";
    NSString *budgetGridB = @"https://updates.longcommonprefix-b.test/feed.json";
    NSArray<LCUpdaterSourceIdentityInput *> *crossGroupInputs = @[
        LCInput(ordinaryGridA, @"Community", ordinaryGridA),
        LCInput(ordinaryGridB, @"Community", ordinaryGridB),
        LCInput(overlongGridA, @"Toolkit", overlongGridA),
        LCInput(overlongGridB, @"Toolkit", overlongGridB),
        LCInput(budgetGridA, @"Library", budgetGridA),
        LCInput(budgetGridB, @"Library", budgetGridB)
    ];
    NSDictionary<NSString *, NSNumber *> *crossGroupBudgets =
        @{budgetGridA: @10, budgetGridB: @10};
    NSArray<LCUpdaterSourceDisplayIdentity *> *crossGroupForward =
        LCUpdaterResolveSourceDisplayIdentitiesForSurfacesWithGridMarkerBudgets(
            crossGroupInputs, nil, crossGroupBudgets, @"Unnamed source", @"Source");
    NSArray<LCUpdaterSourceIdentityInput *> *crossGroupReversed =
        [[crossGroupInputs reverseObjectEnumerator] allObjects];
    NSArray<LCUpdaterSourceDisplayIdentity *> *crossGroupReverse =
        LCUpdaterResolveSourceDisplayIdentitiesForSurfacesWithGridMarkerBudgets(
            crossGroupReversed, nil, crossGroupBudgets, @"Unnamed source", @"Source");
    NSMutableDictionary<NSString *, NSString *> *forwardGrid =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *reverseGrid =
        [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *forwardAccessible = [NSMutableSet set];
    for (LCUpdaterSourceDisplayIdentity *identity in crossGroupForward) {
        forwardGrid[identity.stableKey] = identity.gridDisplayName;
        [forwardAccessible addObject:identity.accessibleLabel];
    }
    for (LCUpdaterSourceDisplayIdentity *identity in crossGroupReverse) {
        reverseGrid[identity.stableKey] = identity.gridDisplayName;
    }
    BOOL crossGroupStable = YES;
    BOOL crossGroupAllOrdinal = YES;
    for (NSString *key in forwardGrid) {
        NSString *forward = forwardGrid[key];
        NSString *reverse = reverseGrid[key];
        if (![forward isEqualToString:reverse]) {
            crossGroupStable = NO;
        }
        if (![forward hasPrefix:@"Source "]) {
            crossGroupAllOrdinal = NO;
        }
    }
    failures += LCCheck(crossGroupForward.count == 6 &&
                        crossGroupReverse.count == 6 &&
                        [NSSet setWithArray:forwardGrid.allValues].count == 6 &&
                        forwardAccessible.count == 6 &&
                        crossGroupStable &&
                        crossGroupAllOrdinal &&
                        [forwardGrid[ordinaryGridA] hasPrefix:@"Source "] &&
                        [forwardGrid[overlongGridA] hasPrefix:@"Source "] &&
                        [forwardGrid[budgetGridA] hasPrefix:@"Source "] &&
                        ![forwardGrid[ordinaryGridA] containsString:@"channel=alpha"] &&
                        ![forwardGrid[ordinaryGridB] containsString:@"channel=beta"],
                        @"grid fallback ordinals are globally unique and stable across independent source groups");

    failures += LCCheck(LCUpdaterToolbarFit(320, 180, 180, 64, 8, YES) ==
                            LCUpdaterToolbarArrangementStacked &&
                        LCUpdaterToolbarFit(400, 160, 160, 56, 8, YES) ==
                            LCUpdaterToolbarArrangementSingleRow &&
                        LCUpdaterToolbarFit(300, 140, 140, 100, 8, YES) ==
                            LCUpdaterToolbarArrangementSplitCount &&
                        LCUpdaterToolbarFit(300, 140, 140, 0, 8, YES) ==
                            LCUpdaterToolbarArrangementSingleRow &&
                        LCUpdaterToolbarFit(250, 140, 140, 100, 8, NO) ==
                            LCUpdaterToolbarArrangementStacked &&
                        LCUpdaterToolbarFit(288, 140, 140, 100, 8, NO) ==
                            LCUpdaterToolbarArrangementSingleRow,
                        @"toolbar fit chooses single, split-count or stacked from measured widths without shrink");
    failures += LCCheck(LCUpdaterToolbarFit(296, 100, 100, 80, 8, YES) ==
                            LCUpdaterToolbarArrangementSingleRow &&
                        LCUpdaterToolbarFit(208, 100, 100, 80, 8, YES) ==
                            LCUpdaterToolbarArrangementSplitCount &&
                        LCUpdaterToolbarFit(207, 100, 100, 80, 8, NO) ==
                            LCUpdaterToolbarArrangementStacked,
                        @"toolbar fit honors exact gap boundaries");
    failures += LCCheck(LCUpdaterPillScrollOffset(14, 90, 393, 900, 14) == 0 &&
                        LCUpdaterPillScrollOffset(500, 90, 393, 900, 14) == 348.5 &&
                        LCUpdaterPillScrollOffset(800, 90, 393, 900, 14) == 507 &&
                        LCUpdaterPillScrollOffset(400, 380, 393, 900, 14) == 386 &&
                        LCUpdaterPillScrollOffset(100, 90, 393, 300, 14) == 0,
                        @"pill scroll offset centers, aligns long pills, clamps range");

    NSString *ordinary = @"A👩🏽‍💻🇺🇸e\u0301B";
    BOOL truncated = YES;
    NSString *ordinaryOut = LCUpdaterBoundedTextPrefix(ordinary, 64, 10, @"…", &truncated);
    failures += LCCheck([ordinaryOut isEqualToString:ordinary] && !truncated,
                        @"ordinary accents, flags and modifier sequences remain intact below caps");

    NSString *surrogate = @"A😀B";
    BOOL surrogateTruncated = NO;
    NSString *surrogateOut =
        LCUpdaterBoundedTextPrefix(surrogate, 2, 10, nil, &surrogateTruncated);
    failures += LCCheck([surrogateOut isEqualToString:@"A"] && surrogateTruncated &&
                        surrogateOut.length == 1,
                        @"a UTF-16 cap inside a composite sequence never emits a partial surrogate");

    NSString *family = @"A👨‍👩‍👧‍👦B";
    BOOL familyTruncated = NO;
    NSString *familyOut =
        LCUpdaterBoundedTextPrefix(family, 64, 2, nil, &familyTruncated);
    failures += LCCheck([familyOut isEqualToString:@"A👨‍👩‍👧‍👦"] && familyTruncated,
                        @"grapheme ceiling keeps whole emoji clusters");

    NSMutableString *combiningCluster = [NSMutableString stringWithString:@"A😀"];
    for (NSUInteger i = 0; i < 5000; i++) {
        [combiningCluster appendString:@"\u0301"];
    }
    [combiningCluster appendString:@"B"];
    BOOL largeTruncated = NO;
    NSString *largeOut =
        LCUpdaterBoundedTextPrefix(combiningCluster, 100, 10, nil, &largeTruncated);
    BOOL ellipsisTruncated = NO;
    NSString *ellipsisOut =
        LCUpdaterBoundedTextPrefix(combiningCluster, 100, 10, @"…", &ellipsisTruncated);
    failures += LCCheck([largeOut isEqualToString:@"A"] && largeTruncated &&
                        [ellipsisOut isEqualToString:@"A…"] && ellipsisTruncated,
                        @"a cluster larger than the entire cap is omitted while preceding graphemes remain");
    NSMutableString *oversizedCluster = [NSMutableString string];
    for (NSUInteger i = 0; i < 5000; i++) {
        [oversizedCluster appendString:@"\u0301"];
    }
    BOOL onlyClusterTruncated = NO;
    NSString *onlyClusterOut =
        LCUpdaterBoundedTextPrefix(oversizedCluster, 100, 10, @"…", &onlyClusterTruncated);
    BOOL emptyClusterTruncated = NO;
    NSString *emptyClusterOut =
        LCUpdaterBoundedTextPrefix(oversizedCluster, 100, 10, nil, &emptyClusterTruncated);
    failures += LCCheck([onlyClusterOut isEqualToString:@"…"] && onlyClusterTruncated &&
                        emptyClusterOut.length == 0 && emptyClusterTruncated,
                        @"an oversized cluster is omitted or replaced by a fitting ellipsis");

    NSMutableString *capBeforeCluster = [NSMutableString stringWithString:@"ABC"];
    for (NSUInteger i = 0; i < 5000; i++) {
        [capBeforeCluster appendString:@"\u0301"];
    }
    BOOL boundaryTruncated = NO;
    NSString *boundaryOut =
        LCUpdaterBoundedTextPrefix(capBeforeCluster, 20, 10, nil, &boundaryTruncated);
    failures += LCCheck([boundaryOut isEqualToString:@"AB"] && boundaryTruncated,
                        @"raw ceiling immediately before a large cluster retains preceding graphemes only");

    // Fast path: length within both ceilings returns the
    // original object (no rebuild), reports no truncation,
    // and never appends the ellipsis — including when the
    // UTF-16 length equals the tighter ceiling exactly.
    BOOL fastTruncated = YES;
    NSString *fastInput = [NSString stringWithFormat:@"%@%@",
        @"fast", @"-path"];
    NSString *fastOut = LCUpdaterBoundedTextPrefix(
        fastInput, fastInput.length, fastInput.length + 10,
        @"\u2026", &fastTruncated);
    failures += LCCheck(fastOut == fastInput && !fastTruncated,
                        @"within both ceilings returns the original string untruncated");
    BOOL fastGraphemeTruncated = YES;
    NSString *fastGraphemeOut = LCUpdaterBoundedTextPrefix(
        fastInput, fastInput.length + 10, fastInput.length,
        @"\u2026", &fastGraphemeTruncated);
    failures += LCCheck(fastGraphemeOut == fastInput &&
                        !fastGraphemeTruncated,
                        @"length equal to the grapheme ceiling still takes the fast path");

    BOOL exactTruncated = YES;
    NSString *exact = LCUpdaterBoundedTextPrefix(@"abc", 3, 3, @"…", &exactTruncated);
    failures += LCCheck([exact isEqualToString:@"abc"] && !exactTruncated,
                        @"exact text-fit reports no truncation and does not add ellipsis");
    BOOL fitTruncated = NO;
    NSString *fit = LCUpdaterBoundedTextPrefix(@"abcdef", 5, 5, @"…", &fitTruncated);
    failures += LCCheck([fit isEqualToString:@"abcd…"] && fitTruncated,
                        @"ellipsis is included inside both raw-unit and grapheme budgets");
    BOOL minimalTruncated = NO;
    NSString *minimal = LCUpdaterBoundedTextPrefix(@"abcdef", 1, 1, @"…", &minimalTruncated);
    failures += LCCheck([minimal isEqualToString:@"…"] && minimalTruncated,
                        @"one-unit budget can emit only the fitting ellipsis");

    // --- Operation guards: unified per destination ---
    NSString *fileA = LCUpdaterFileGuardKey(@"FolderA/Foo.dylib");
    failures += LCCheck([fileA isEqualToString:@"file:foldera/foo.dylib"],
                        @"file guard key normalized");
    failures += LCCheck(LCUpdaterGuardKeysConflict(
                            fileA, LCUpdaterFileGuardKey(@"foldera/foo.DYLIB")),
                        @"same file conflicts across operation types/case");
    failures += LCCheck(!LCUpdaterGuardKeysConflict(
                            fileA, LCUpdaterFileGuardKey(@"FolderA/Bar.dylib")),
                        @"different files in one folder do not conflict");
    failures += LCCheck(LCUpdaterGuardKeysConflict(
                            LCUpdaterFolderGuardKey(@"FolderA"), fileA),
                        @"folder sign/import conflicts with file inside it");
    failures += LCCheck(!LCUpdaterGuardKeysConflict(
                            LCUpdaterFolderGuardKey(@"FolderB"), fileA),
                        @"other folder does not conflict with file");
    failures += LCCheck(LCUpdaterGuardKeysConflict(
                            LCUpdaterFolderGuardKey(nil), fileA) &&
                        LCUpdaterGuardKeysConflict(
                            LCUpdaterFolderGuardKey(@""), LCUpdaterFolderGuardKey(@"FolderA")),
                        @"root folder (self-update/sign-all) conflicts with everything");
    failures += LCCheck(LCUpdaterGuardKeysConflict(
                            LCUpdaterFolderGuardKey(@"FolderA"),
                            LCUpdaterFolderGuardKey(@"FolderA/Sub")) &&
                        !LCUpdaterGuardKeysConflict(
                            LCUpdaterFolderGuardKey(@"FolderA"),
                            LCUpdaterFolderGuardKey(@"FolderAB")),
                        @"nested folders conflict, prefix-sibling folders do not");
    failures += LCCheck(LCUpdaterGuardKeysConflict(
                            @"tweak-import-repo:o/r", @"tweak-import-repo:o/r") &&
                        !LCUpdaterGuardKeysConflict(
                            @"tweak-import-repo:o/r", fileA),
                        @"non-destination keys conflict only with themselves");

    // --- Guard expiry: file-replace never expires ---
    NSDate *longAgo = [NSDate dateWithTimeIntervalSinceNow:-3600];
    NSDate *now = [NSDate date];
    failures += LCCheck(!LCUpdaterGuardEntryExpired(fileA, longAgo, now) &&
                        !LCUpdaterGuardEntryExpired(
                            LCUpdaterFolderGuardKey(@"FolderA"), longAgo, now),
                        @"destination guards never expire (no replace-under-running-op)");
    failures += LCCheck(LCUpdaterGuardEntryExpired(
                            @"tweak-import-repo:o/r", longAgo, now) &&
                        !LCUpdaterGuardEntryExpired(
                            @"tweak-import-repo:o/r",
                            [NSDate dateWithTimeIntervalSinceNow:-60], now),
                        @"non-destination guard expires after 180s only");

    // --- Onboarding existing-user heuristic ---
    failures += LCCheck((!LCUpdaterDefaultsIndicateExistingUser(@{})),
                        @"empty defaults: new user");
    failures += LCCheck((!LCUpdaterDefaultsIndicateExistingUser(@{
                            @"LCAppUpdaterLastAutoCheckApps": @123,
                            @"LCAppUpdaterSourceHealth": @{@"x": @1},
                            @"LCAppUpdaterReopenHintShown": @YES,
                            @"LCAppUpdaterOnboardingSeen": @NO,
                            @"AppleLanguages": @[@"en"],
                        })),
                        @"automatic keys only: still a new user");
    failures += LCCheck((!LCUpdaterDefaultsIndicateExistingUser(@{
                            @"LCAppUpdaterEntryMode": @"sourcesOverlay",
                            @"LCAppUpdaterNativeTab": @YES,
                            @"LCAppUpdaterReplaceSourcesTab": @NO,
                        })),
                        @"automatic entry-mode migration: still a new user");
    failures += LCCheck((LCUpdaterDefaultsIndicateExistingUser(@{
                            @"LCAppUpdaterEntryMode": @"replaceSources",
                        })),
                        @"replace-sources entry mode proves prior use");
    failures += LCCheck((LCUpdaterDefaultsIndicateExistingUser(@{
                            @"LCAppUpdaterEntryMode": @"sourcesOverlayHideTweaks",
                        })),
                        @"overlay-hide-tweaks entry mode proves prior use");
    failures += LCCheck((LCUpdaterDefaultsIndicateExistingUser(@{
                            @"LCAppUpdaterBetaChannel": @YES,
                        })),
                        @"settings-only user (beta toggle) is existing");
    failures += LCCheck((LCUpdaterDefaultsIndicateExistingUser(@{
                            @"LCAppUpdaterLanguage": @"zh",
                            @"LCAppUpdaterLastAutoCheckApps": @123,
                        })),
                        @"settings-only user (language) is existing");
    failures += LCCheck((LCUpdaterDefaultsIndicateExistingUser(@{
                            @"LCAppUpdaterNotifyUpdates": @NO,
                        })),
                        @"explicitly-off setting still proves prior use");
    failures += LCCheck((!LCUpdaterDefaultsIndicateExistingUser(@{
                            @"LCAltStoreSourceURLs": @[],
                            @"LCAppUpdaterAppBindings": @{},
                        })),
                        @"emptied collections do not count");
    failures += LCCheck((LCUpdaterDefaultsIndicateExistingUser(@{
                            @"LCAltStoreSourceURLs": @[@"https://x.example/a.json"],
                        })),
                        @"added source counts");
    failures += LCCheck(!LCUpdaterDefaultsIndicateExistingUser(nil),
                        @"nil defaults: new user");

    // B06 indexed grouping: transitive union via prefix + measured
    // head across many unrelated inputs; only the chain collides.
    NSMutableArray<LCUpdaterSourceIdentityInput *> *many = [NSMutableArray array];
    for (NSUInteger i = 0; i < 200; i++) {
        NSString *key = [NSString stringWithFormat:
            @"https://h%lu.example/a.json", (unsigned long)i];
        [many addObject:LCInput(key,
            [NSString stringWithFormat:@"%08lu Source", (unsigned long)i],
            key)];
    }
    [many addObject:LCInput(@"https://x.example/a.json",
                            @"Community Alpha", @"https://x.example/a.json")];
    [many addObject:LCInput(@"https://y.example/a.json",
                            @"Community Beta", @"https://y.example/a.json")];
    [many addObject:LCInput(@"https://z.example/a.json",
                            @"Different Name", @"https://z.example/a.json")];
    NSArray<LCUpdaterSourceDisplayIdentity *> *grouped = LCUpdaterResolveSourceDisplayIdentities(
        many,
        @{@"https://y.example/a.json": @"Same Head",
          @"https://z.example/a.json": @"same head"},
        @"Unnamed source", @"Source");
    NSUInteger marked = 0;
    for (LCUpdaterSourceDisplayIdentity *identity in grouped) {
        marked += identity.collisionMarked ? 1 : 0;
    }
    failures += LCCheck(grouped.count == 203 && marked == 3 &&
                        grouped[200].collisionMarked &&
                        grouped[201].collisionMarked &&
                        grouped[202].collisionMarked,
                        @"B06 indexed grouping unions transitively");

    // Non-NSString input must not crash on the outTruncated
    // branch (it has no length to ask), and a non-NSString
    // ellipsis is ignored instead of crashing.
    {
        BOOL badTruncated = YES;
        NSString *badOut = LCUpdaterBoundedTextPrefix(
            (NSString *)@42, 64, 10, @"…", &badTruncated);
        BOOL badArrayTruncated = YES;
        NSString *badArrayOut = LCUpdaterBoundedTextPrefix(
            (NSString *)@[@"x"], 64, 10, nil, &badArrayTruncated);
        BOOL badDictTruncated = YES;
        NSString *badDictOut = LCUpdaterBoundedTextPrefix(
            (NSString *)@{@"x": @1}, 0, 0, nil, &badDictTruncated);
        BOOL ellipsisTruncated = NO;
        NSString *ellipsisOut = LCUpdaterBoundedTextPrefix(
            @"abcdef", 3, 3, (NSString *)@42, &ellipsisTruncated);
        failures += LCCheck(
            [badOut isEqualToString:@""] && !badTruncated &&
            [badArrayOut isEqualToString:@""] && !badArrayTruncated &&
            [badDictOut isEqualToString:@""] && !badDictTruncated &&
            ellipsisOut.length > 0 && ellipsisTruncated,
            @"BoundedTextPrefix tolerates non-NSString input");
    }

    return failures == 0 ? 0 : 1;
}
