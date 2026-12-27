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
        CHECK(LCUpdaterTweakConflictsForCandidates(@[a1], @[a2]).count == 1,
              "nil asset wildcards");
        // .deb siblings: different names sharing package binding ok,
        // same name still duplicate.
        LCUpdaterTweakConflictDescriptor *d1 = D(@"Sib1.dylib.disabled", @"Sib1.dylib", NO, gh1);
        d1.sourceAssetName = @"pkg.deb"; d1.sourceIsDebPackage = YES;
        LCUpdaterTweakConflictDescriptor *d2 = D(@"Sib2.dylib", @"Sib2.dylib", YES, gh1);
        d2.sourceAssetName = @"pkg.deb"; d2.sourceIsDebPackage = YES;
        CHECK(LCUpdaterTweakConflictsForCandidates(@[d1], @[d2]).count == 0,
              "deb siblings ok");
        d2.displayName = @"Sib1.dylib";
        CHECK(LCUpdaterTweakConflictsForCandidates(@[d1], @[d2]).count >= 1,
              "deb same name warns");
        // Batch internal flag.
        conflicts = LCUpdaterTweakConflictsForCandidates(
            @[D(@"Foo.dylib.disabled", @"Foo.dylib", NO, nil),
              D(@"YouTube/Foo.dylib.disabled", @"Foo.dylib", NO, nil)], @[]);
        CHECK(conflicts.count == 1 && !conflicts[0].existingIsEnabled,
              "batch internal not enabled");

        if (failures) {
            NSLog(@"%d tweak conflict policy test(s) failed", failures);
            return 1;
        }
        NSLog(@"tweak conflict policy tests passed");
        return 0;
    }
}
