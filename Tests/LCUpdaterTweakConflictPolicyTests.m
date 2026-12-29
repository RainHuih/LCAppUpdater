// LCAppUpdater — tweak enable-conflict precheck tests.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterTweakConflictPolicy.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { failures++; fprintf(stderr, "FAIL: %s\n", name); } \
} while (0)

static LCUpdaterTweakConflictDescriptor *D(NSString *path, NSString *name,
                                           BOOL enabled, NSString *identity) {
    return [LCUpdaterTweakConflictDescriptor
        descriptorWithRelativePath:path displayName:name
                         isEnabled:enabled isFolder:NO
                     isTweakLoader:NO sourceIdentity:identity];
}

int main(void) {
    @autoreleasepool {
        // Scope overlap: global overlaps all, folders only
        // themselves (plus global, covered by the first rule).
        CHECK(LCUpdaterTweakConflictScopesOverlap(@"Foo.dylib", @"Bar/Baz.dylib"),
              "global overlaps folder");
        CHECK(LCUpdaterTweakConflictScopesOverlap(@"A/Foo.dylib", @"a/Bar.dylib"),
              "same folder overlaps case-insensitively");
        CHECK(!LCUpdaterTweakConflictScopesOverlap(@"A/Foo.dylib", @"B/Foo.dylib"),
              "different folders do not overlap");
        CHECK(LCUpdaterTweakConflictScopesOverlap(@"Foo.dylib", @"Bar.dylib"),
              "global overlaps global");

        // Name normalization.
        CHECK([LCUpdaterTweakConflictNormalizedName(@" Foo.dylib.disabled ")
                  isEqualToString:@"foo.dylib"], "disabled stripped");
        CHECK([LCUpdaterTweakConflictNormalizedName(@"FOO.DYLIB.DISABLED")
                  isEqualToString:@"foo.dylib"], "case folded");

        // Source identity normalization.
        NSString *gh1 = LCUpdaterTweakConflictSourceIdentity(
            @"github", @"Owner/Repo", nil);
        NSString *gh2 = LCUpdaterTweakConflictSourceIdentity(
            @"GitHub", @"https://github.com/owner/repo.git", nil);
        CHECK([gh1 isEqualToString:gh2], "github repo normalized");
        NSString *direct1 = LCUpdaterTweakConflictSourceIdentity(
            @"direct", nil, @"HTTPS://Example.COM/Foo.dylib");
        NSString *direct2 = LCUpdaterTweakConflictSourceIdentity(
            @"direct", nil, @"https://example.com/Foo.dylib/");
        CHECK([direct1 isEqualToString:direct2], "direct URL normalized");
        CHECK(![direct1 isEqualToString:
                   LCUpdaterTweakConflictSourceIdentity(
                       @"deb", nil, @"https://example.com/Foo.dylib")],
              "kind is part of identity");
        CHECK(LCUpdaterTweakConflictSourceIdentity(@"github", @"", nil) == nil,
              "empty repo is unbound");
        CHECK(LCUpdaterTweakConflictSourceIdentity(nil, @"a/b", nil) == nil,
              "empty kind is unbound");

        // Unicode canonical equivalence: NFC/NFD spellings are
        // one file on APFS, so name, scope and asset keys must
        // compose before comparing (lowercase alone missed
        // the twin and the duplicate went unreported).
        CHECK([LCUpdaterTweakConflictNormalizedName(@"Caf\u00e9.dylib")
                  isEqualToString:
                      LCUpdaterTweakConflictNormalizedName(
                          @"Cafe\u0301.dylib.disabled")],
              "NFC/NFD names normalize equal");
        CHECK(LCUpdaterTweakConflictScopesOverlap(
                  @"Caf\u00e9/Foo.dylib", @"Cafe\u0301/Bar.dylib"),
              "NFC/NFD folder scopes overlap");
        NSArray<LCUpdaterTweakConflict *> *conflicts =
            LCUpdaterTweakConflictsForCandidates(
            @[D(@"App/Cafe\u0301.dylib.disabled",
                @"Cafe\u0301.dylib", NO, nil)],
            @[D(@"Caf\u00e9.dylib", @"Caf\u00e9.dylib", YES, nil)]);
        CHECK(conflicts.count == 1 &&
              conflicts[0].kind == LCUpdaterTweakConflictDuplicateName,
              "NFC global vs NFD folder duplicate warns");

        // Default port / fragment / percent-escape spellings
        // of one URL are one source; a non-default port is not.
        NSString *plain = LCUpdaterTweakConflictSourceIdentity(
            @"direct", nil, @"https://example.com/Foo.dylib");
        CHECK([plain isEqualToString:
                   LCUpdaterTweakConflictSourceIdentity(
                       @"direct", nil,
                       @"https://example.com:443/Foo.dylib#frag")],
              ":443 and fragment normalize away");
        CHECK([LCUpdaterTweakConflictSourceIdentity(
                   @"deb", nil, @"http://example.com:80/a%2fb.deb")
                  isEqualToString:
                      LCUpdaterTweakConflictSourceIdentity(
                          @"deb", nil,
                          @"http://example.com/a%2Fb.deb")],
              ":80 and percent hex normalize away");
        CHECK(![plain isEqualToString:
                    LCUpdaterTweakConflictSourceIdentity(
                        @"direct", nil,
                        @"https://example.com:8443/Foo.dylib")],
              "non-default port stays distinct");
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Renamed.dylib.disabled", @"Renamed.dylib", NO,
                LCUpdaterTweakConflictSourceIdentity(
                    @"direct", nil,
                    @"https://example.com:443/Foo.dylib#x"))],
            @[D(@"Original.dylib", @"Original.dylib", YES, plain)]);
        CHECK(conflicts.count == 1 &&
              conflicts[0].kind == LCUpdaterTweakConflictSameSource,
              "equivalent URL spelling warns same-source");

        // (a) Duplicate name in overlapping scope.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"YouTube/Foo.dylib.disabled", @"Foo.dylib", NO, nil)],
            @[D(@"Foo.dylib", @"foo.dylib", YES, nil),
              D(@"YouTube/Foo.dylib.disabled", @"Foo.dylib", NO, nil)]);
        CHECK(conflicts.count == 1 &&
              conflicts[0].kind == LCUpdaterTweakConflictDuplicateName,
              "global duplicate warns for folder candidate");

        // Disabled twin beside the enabled copy is not self.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Foo.dylib.disabled", @"Foo.dylib", NO, nil)],
            @[D(@"Foo.dylib", @"Foo.dylib", YES, nil)]);
        CHECK(conflicts.count == 1, "disabled twin warns");

        // Same name in a different folder: no conflict.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"A/Foo.dylib.disabled", @"Foo.dylib", NO, nil)],
            @[D(@"B/Foo.dylib", @"Foo.dylib", YES, nil)]);
        CHECK(conflicts.count == 0, "other folder same name ok");

        // Disabled existing copy does not conflict; self neither.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Foo.dylib.disabled", @"Foo.dylib", NO, nil)],
            @[D(@"Foo.dylib.disabled", @"Foo.dylib", NO, nil),
              D(@"Bar/Foo.dylib.disabled", @"Foo.dylib", NO, nil)]);
        CHECK(conflicts.count == 0, "disabled existing and self ignored");

        // (b) Same source bound to another enabled tweak.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Renamed.dylib.disabled", @"Renamed.dylib", NO, gh1)],
            @[D(@"Original.dylib", @"Original.dylib", YES, gh2)]);
        CHECK(conflicts.count == 1 &&
              conflicts[0].kind == LCUpdaterTweakConflictSameSource,
              "same source warns despite different names");

        // Both rules on one pair: two entries.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Foo.dylib.disabled", @"Foo.dylib", NO, gh1)],
            @[D(@"Foo.dylib", @"Foo.dylib", YES, gh1)]);
        CHECK(conflicts.count == 2, "name and source both reported");

        // Folders and TweakLoader never conflict.
        LCUpdaterTweakConflictDescriptor *loader = D(
            @"TweakLoader.dylib", @"TweakLoader.dylib", YES, gh1);
        loader.isTweakLoader = YES;
        LCUpdaterTweakConflictDescriptor *folder = D(
            @"Foo.dylib", @"Foo.dylib", YES, gh1);
        folder.isFolder = YES;
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Foo.dylib.disabled", @"Foo.dylib", NO, gh1)],
            @[loader, folder]);
        CHECK(conflicts.count == 0, "loader and folder excluded");

        // Already-enabled candidate: no-op, no warning.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Foo.dylib", @"Foo.dylib", YES, nil)],
            @[D(@"Bar/Foo.dylib", @"Foo.dylib", YES, nil)]);
        CHECK(conflicts.count == 0, "enabled candidate skipped");

        // Batch: two disabled candidates colliding with each
        // other warn once, even with nothing enabled.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Foo.dylib.disabled", @"Foo.dylib", NO, nil),
              D(@"YouTube/Foo.dylib.disabled", @"Foo.dylib", NO, nil)],
            @[]);
        CHECK(conflicts.count == 1, "batch candidate pair warns once");

        // Batch in disjoint folders: no warning.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"A/Foo.dylib.disabled", @"Foo.dylib", NO, nil),
              D(@"B/Foo.dylib.disabled", @"Foo.dylib", NO, nil)],
            @[]);
        CHECK(conflicts.count == 0, "batch disjoint folders ok");

        // Asset-aware same source: different assets in one repo ok,
        // same asset (case-insensitive) warns, nil asset wildcards.
        LCUpdaterTweakConflictDescriptor *a1 = D(@"A.dylib.disabled", @"A.dylib", NO, gh1);
        a1.sourceAssetName = @"Foo.dylib";
        LCUpdaterTweakConflictDescriptor *a2 = D(@"B.dylib", @"B.dylib", YES, gh1);
        a2.sourceAssetName = @"Bar.dylib";
        CHECK(LCUpdaterTweakConflictsForCandidates(@[a1], @[a2]).count == 0,
              "same repo different asset ok");
        a2.sourceAssetName = @"foo.DYLIB";
        conflicts = LCUpdaterTweakConflictsForCandidates(@[a1], @[a2]);
        CHECK(conflicts.count == 1 && conflicts[0].existingIsEnabled,
              "same asset warns, existing enabled flag");
        a2.sourceAssetName = nil;
        CHECK(LCUpdaterTweakConflictsForCandidates(@[a1], @[a2]).count == 0,
              "one nil asset is not same-asset proof");
        a1.sourceAssetName = nil;
        CHECK(LCUpdaterTweakConflictsForCandidates(@[a1], @[a2]).count == 1,
              "both nil assets match");
        // .deb siblings with known distinct members sharing
        // a package binding are ok; unknown members warn
        // (M5: indistinguishable from a renamed copy), and
        // the same name still duplicates.
        LCUpdaterTweakConflictDescriptor *d1 = D(@"Sib1.dylib.disabled", @"Sib1.dylib", NO, gh1);
        d1.sourceAssetName = @"pkg.deb"; d1.sourceIsDebPackage = YES;
        LCUpdaterTweakConflictDescriptor *d2 = D(@"Sib2.dylib", @"Sib2.dylib", YES, gh1);
        d2.sourceAssetName = @"pkg.deb"; d2.sourceIsDebPackage = YES;
        CHECK(LCUpdaterTweakConflictsForCandidates(@[d1], @[d2]).count == 1,
              "unknown-member deb siblings warn");
        d1.sourceMemberName = @"Sib1.dylib";
        d2.sourceMemberName = @"Sib2.dylib";
        CHECK(LCUpdaterTweakConflictsForCandidates(@[d1], @[d2]).count == 0,
              "known-member deb siblings ok");
        d2.displayName = @"Sib1.dylib";
        CHECK(LCUpdaterTweakConflictsForCandidates(@[d1], @[d2]).count >= 1,
              "deb same name warns");
        // Batch internal flag.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Foo.dylib.disabled", @"Foo.dylib", NO, nil),
              D(@"YouTube/Foo.dylib.disabled", @"Foo.dylib", NO, nil)], @[]);
        CHECK(conflicts.count == 1 && !conflicts[0].existingIsEnabled,
              "batch internal not enabled");


        // M1 (new host): global/ overlaps every scope,
        // UIAddOns/ is host-only, nested paths are ordinary
        // folder scope, root strays load nowhere.
        CHECK(LCUpdaterTweakConflictScopesOverlapForHost(
                  @"global/Foo.dylib", @"App/Foo.dylib", YES),
              "new host global overlaps per-app folder");
        CHECK(LCUpdaterTweakConflictScopesOverlapForHost(
                  @"Global/Foo.dylib", @"UIAddOns/Foo.dylib", YES),
              "new host global overlaps UIAddOns any case");
        CHECK(LCUpdaterTweakConflictScopesOverlapForHost(
                  @"UIAddOns/Foo.dylib", @"uiaddons/Bar.dylib", YES),
              "new host UIAddOns overlaps UIAddOns any case");
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"UIAddOns/Foo.dylib", @"App/Foo.dylib", YES),
              "new host UIAddOns does not overlap per-app folder");
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"global/Sub/Foo.dylib", @"App/Foo.dylib", YES),
              "new host nested global is folder scope");
        CHECK(LCUpdaterTweakConflictScopesOverlapForHost(
                  @"global/Sub/Foo.dylib", @"global/Sub/Bar.dylib", YES),
              "new host nested global same folder overlaps");
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"Foo.dylib", @"global/Foo.dylib", YES),
              "new host root stray overlaps nothing");
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"Foo.dylib", @"App/Foo.dylib", YES),
              "new host root stray vs folder no overlap");
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"Foo.dylib", @"Bar.dylib", YES),
              "new host root strays do not overlap each other");
        conflicts = LCUpdaterTweakConflictsForCandidatesForHost(
            @[D(@"App/Foo.dylib.disabled", @"Foo.dylib", NO, gh1)],
            @[D(@"global/Foo.dylib", @"Foo.dylib", YES, gh1)], YES);
        CHECK(conflicts.count == 2,
              "new host global copy warns name+source for folder candidate");
        conflicts = LCUpdaterTweakConflictsForCandidatesForHost(
            @[D(@"App/Foo.dylib.disabled", @"Foo.dylib", NO, nil)],
            @[D(@"UIAddOns/Foo.dylib", @"Foo.dylib", YES, nil)], YES);
        CHECK(conflicts.count == 0,
              "new host UIAddOns copy does not warn for folder candidate");
        conflicts = LCUpdaterTweakConflictsForCandidatesForHost(
            @[D(@"App/Foo.dylib.disabled", @"Foo.dylib", NO, nil)],
            @[D(@"Foo.dylib", @"Foo.dylib", YES, nil)], YES);
        CHECK(conflicts.count == 0,
              "new host root stray does not warn");

        // Old host: root is everywhere; global/ and
        // UIAddOns/ are ordinary folders.
        CHECK(LCUpdaterTweakConflictScopesOverlapForHost(
                  @"Foo.dylib", @"App/Foo.dylib", NO),
              "old host root overlaps folder");
        CHECK(LCUpdaterTweakConflictScopesOverlapForHost(
                  @"Foo.dylib", @"global/Foo.dylib", NO),
              "old host root overlaps global folder");
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"global/Foo.dylib", @"App/Foo.dylib", NO),
              "old host global is plain folder");
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"UIAddOns/Foo.dylib", @"App/Foo.dylib", NO),
              "old host UIAddOns is plain folder");
        CHECK(LCUpdaterTweakConflictScopesOverlapForHost(
                  @"global/Foo.dylib", @"global/Bar.dylib", NO),
              "old host same global folder overlaps");

        // Malformed paths: empty leaf loads nowhere;
        // empty components collapse.
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"global/", @"App/Foo.dylib", YES),
              "trailing slash empty leaf no scope");
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"", @"App/Foo.dylib", YES),
              "empty path no scope");
        CHECK(LCUpdaterTweakConflictScopesOverlapForHost(
                  @"/Foo.dylib", @"App/Foo.dylib", NO),
              "leading slash is root on old host");
        CHECK(!LCUpdaterTweakConflictScopesOverlapForHost(
                  @"/Foo.dylib", @"App/Foo.dylib", YES),
              "leading slash is root stray on new host");
        CHECK(LCUpdaterTweakConflictScopesOverlapForHost(
                  @"App//Foo.dylib", @"App/Bar.dylib", YES),
              "double slash collapses to folder");

        // m11: unreserved escapes decode, query order folds.
        CHECK([LCUpdaterTweakConflictSourceIdentity(
                   @"direct", nil,
                   @"https://example.com/%7Euser/Foo.dylib?b=2&a=1")
                  isEqualToString:
                      LCUpdaterTweakConflictSourceIdentity(
                          @"direct", nil,
                          @"https://example.com/~user/Foo.dylib?a=1&b=2")],
              "%7E and query order normalize");
        CHECK(![LCUpdaterTweakConflictSourceIdentity(
                    @"direct", nil,
                    @"https://example.com/a%2Fb.dylib")
                   isEqualToString:
                       LCUpdaterTweakConflictSourceIdentity(
                           @"direct", nil,
                           @"https://example.com/a/b.dylib")],
              "%2F stays escaped");

        // M12: deb member names decide; unknown members only
        // suppress inside one folder.
        LCUpdaterTweakConflictDescriptor *m1 =
            D(@"App/FooCopy.dylib.disabled", @"FooCopy.dylib", NO, gh1);
        m1.sourceAssetName = @"pkg.deb";
        m1.sourceIsDebPackage = YES;
        m1.sourceMemberName = @"Foo.dylib";
        LCUpdaterTweakConflictDescriptor *m2 =
            D(@"App/Foo.dylib", @"Foo.dylib", YES, gh1);
        m2.sourceAssetName = @"pkg.deb";
        m2.sourceIsDebPackage = YES;
        m2.sourceMemberName = @"foo.DYLIB";
        conflicts = LCUpdaterTweakConflictsForCandidates(@[m1], @[m2]);
        CHECK(conflicts.count == 1 &&
              conflicts[0].kind == LCUpdaterTweakConflictSameSource,
              "renamed deb member warns same-source");
        m2.sourceMemberName = @"Bar.dylib";
        CHECK(LCUpdaterTweakConflictsForCandidates(@[m1], @[m2]).count == 0,
              "different deb members are siblings");
        m1.sourceMemberName = nil;
        m2.sourceMemberName = nil;
        m1.relativePath = @"global/FooCopy.dylib.disabled";
        conflicts = LCUpdaterTweakConflictsForCandidatesForHost(
            @[m1], @[m2], YES);
        CHECK(conflicts.count == 1 &&
              conflicts[0].kind == LCUpdaterTweakConflictSameSource,
              "unknown-member deb across folders warns");

        // Shared escape normalizer (conflict precheck +
        // stored-binding identity in TweakState).
        CHECK([LCUpdaterNormalizedPercentEscapes(@"%7e%2f%41")
                  isEqualToString:@"~%2FA"],
              "normalized escapes decode unreserved only");

        if (failures) {
            NSLog(@"%d tweak conflict policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"tweak conflict policy tests passed");
        return 0;
    }
}
