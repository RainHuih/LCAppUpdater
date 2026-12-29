// LCAppUpdater — macOS tests for storage cleanup eligibility.
//
// Pins the explicit-clean safety rules: archives an active flow
// still needs (pending install handoff, in-progress download)
// are never eligible, but a designated pre-update backup alone
// is — Clean Selected is confirmed by the user, like Clear All.
// Duplicate cleanup keeps the newest copy — or a protected copy
// when one exists — and category totals split eligible/protected
// without double-counting duplicates.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterStoragePolicy.h"

// Test-only convenience wrappers over the production
// variants (moved out of Sources/ in the dead-code
// cleanup; production calls the fuller entry points).

/// Duplicate category summary: total = redundant copies (keeper
/// excluded), split into eligible/protected.
static LCUpdaterStorageSummary *LCUpdaterStorageDuplicateSummary(
    NSArray<LCUpdaterStorageItem *> *archiveItems) {
    return LCUpdaterStorageCategorySummary(
        LCUpdaterStorageDuplicateItems(archiveItems));
}

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL: %s\n", name); \
        failures++; \
    } else { \
        printf("PASS: %s\n", name); \
    } \
} while (0)

static LCUpdaterStorageItem *Item(NSString *path, int64_t size,
                                  NSTimeInterval modified,
                                  NSString *bundle, NSString *version,
                                  LCUpdaterStorageProtection protection) {
    LCUpdaterStorageItem *item = [LCUpdaterStorageItem
        itemWithPath:path
                size:size
        modifiedDate:[NSDate dateWithTimeIntervalSince1970:modified]
    bundleIdentifier:bundle
             version:version
          protection:protection];
    item.buildVersion = @"10";
    // A real 64-hex actual SHA-256: duplicates are proven by
    // hash alone, so fixtures carry one unless a case clears it.
    item.sha256 = @"e3b0c44298fc1c149afbf4c8996fb924"
                  @"27ae41e4649b934ca495991b7852b855";
    return item;
}

static NSSet<NSString *> *Paths(NSArray<LCUpdaterStorageItem *> *items) {
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    for (LCUpdaterStorageItem *item in items) {
        [paths addObject:item.path];
    }
    return paths;
}

int main(void) {
    @autoreleasepool {
        NSDate *now = [NSDate dateWithTimeIntervalSince1970:1000000];

        // --- Protection mask from live archive state.
        CHECK(LCUpdaterStorageArchiveProtection(NO, nil, now, NO) ==
                  LCUpdaterStorageProtectionNone,
              "plain archive unprotected");
        CHECK(LCUpdaterStorageArchiveProtection(
                  NO, [now dateByAddingTimeInterval:600], now, NO) ==
                  LCUpdaterStorageProtectionInstallHandoff,
              "pending handoff inside window protects");
        CHECK(LCUpdaterStorageArchiveProtection(
                  NO, [now dateByAddingTimeInterval:-1], now, NO) ==
                  LCUpdaterStorageProtectionNone,
              "expired handoff no longer protects");
        CHECK(LCUpdaterStorageArchiveProtection(
                  NO, [now dateByAddingTimeInterval:600], nil, NO) ==
                  LCUpdaterStorageProtectionInstallHandoff,
              "unknown now fails closed for handoff");
        CHECK(LCUpdaterStorageArchiveProtection(YES, nil, now, NO) ==
                  LCUpdaterStorageProtectionPreUpdateBackup,
              "pre-update backup flag protects");
        CHECK(LCUpdaterStorageArchiveProtection(NO, nil, now, YES) ==
                  LCUpdaterStorageProtectionInUse,
              "active download match protects");
        LCUpdaterStorageProtection all = LCUpdaterStorageArchiveProtection(
            YES, [now dateByAddingTimeInterval:60], now, YES);
        CHECK((all & LCUpdaterStorageProtectionPreUpdateBackup) &&
                  (all & LCUpdaterStorageProtectionInstallHandoff) &&
                  (all & LCUpdaterStorageProtectionInUse),
              "protections combine");
        // Exemption bits are distinct and each protects.
        LCUpdaterStorageProtection exemptionBits =
            LCUpdaterStorageProtectionConfirmPresenting |
            LCUpdaterStorageProtectionPendingOutcome |
            LCUpdaterStorageProtectionInFlightExemption |
            LCUpdaterStorageProtectionAliasPending;
        CHECK(exemptionBits != LCUpdaterStorageProtectionNone &&
              (exemptionBits &
               LCUpdaterStorageProtectionInstallHandoff) == 0 &&
              (exemptionBits &
               LCUpdaterStorageProtectionPreUpdateBackup) == 0 &&
              (exemptionBits &
               LCUpdaterStorageProtectionInUse) == 0 &&
              Item(@"/x.ipa", 10, 100, @"com.example.app", @"1.0",
                   LCUpdaterStorageProtectionConfirmPresenting)
                  .isProtected &&
              Item(@"/y.ipa", 10, 100, @"com.example.app", @"1.0",
                   LCUpdaterStorageProtectionAliasPending)
                  .isProtected,
              "storage exemption protection bits");

        // Path identity folds case and NFC/NFD: the same
        // file listed under two spellings, one protected,
        // is never eligible under the other spelling.
        {
            NSArray *spellingVariants = @[
                Item(@"/archives/Caf\u00e9.ipa", 100, 900000,
                     @"com.example.app", @"1.0",
                     LCUpdaterStorageProtectionNone),
                Item(@"/archives/cafe\u0301.ipa", 100, 900000,
                     @"com.example.app", @"1.0",
                     LCUpdaterStorageProtectionInstallHandoff),
            ];
            CHECK(LCUpdaterStorageEligibleItems(
                      spellingVariants).count == 0,
                  "storage path identity folds case and NFC/NFD");
        }

        // --- Category summary: protected excluded from eligible.
        NSArray<LCUpdaterStorageItem *> *archives = @[
            Item(@"/a/one.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone),
            Item(@"/a/two.ipa", 200, 20, @"com.b", @"2.0",
                 LCUpdaterStorageProtectionPreUpdateBackup),
            Item(@"/a/three.ipa", 300, 30, @"com.c", @"3.0",
                 LCUpdaterStorageProtectionInstallHandoff),
            Item(@"/a/four.ipa", 400, 40, @"com.d", @"4.0",
                 LCUpdaterStorageProtectionInUse),
        ];
        LCUpdaterStorageSummary *summary =
            LCUpdaterStorageCategorySummary(archives);
        CHECK(summary.totalCount == 4 && summary.totalBytes == 1000,
              "archive total counts everything");
        // Explicit clean: the backup-only archive is eligible
        // (the user confirmed the clean); handoff/in-use stay.
        CHECK(summary.eligibleCount == 2 && summary.eligibleBytes == 300,
              "backup-only archive eligible for explicit clean");
        CHECK(summary.protectedCount == 2 && summary.protectedBytes == 700,
              "protected split reported");
        CHECK(([Paths(LCUpdaterStorageEligibleItems(archives))
                  isEqualToSet:[NSSet setWithObjects:@"/a/one.ipa",
                                                     @"/a/two.ipa", nil]]),
              "eligible set excludes active-flow protection only");
        CHECK(Item(@"/a/b.ipa", 10, 10, @"com.a", @"1.0",
                   LCUpdaterStorageProtectionPreUpdateBackup)
                  .isProtected &&
              !Item(@"/a/b.ipa", 10, 10, @"com.a", @"1.0",
                    LCUpdaterStorageProtectionPreUpdateBackup)
                   .isProtectedFromExplicitClean &&
              Item(@"/a/b.ipa", 10, 10, @"com.a", @"1.0",
                   LCUpdaterStorageProtectionPreUpdateBackup |
                       LCUpdaterStorageProtectionInstallHandoff)
                  .isProtectedFromExplicitClean,
              "backup bit alone never blocks explicit clean");

        // Duplicate paths and junk entries never double-count.
        LCUpdaterStorageSummary *deduped = LCUpdaterStorageCategorySummary(@[
            Item(@"/a/one.ipa", 100, 10, nil, nil,
                 LCUpdaterStorageProtectionNone),
            Item(@"/a/one.ipa", 100, 10, nil, nil,
                 LCUpdaterStorageProtectionNone),
            Item(@"", 999, 10, nil, nil, LCUpdaterStorageProtectionNone),
            Item(@"/a/neg.ipa", -50, 10, nil, nil,
                 LCUpdaterStorageProtectionNone),
        ]);
        CHECK(deduped.totalCount == 2 && deduped.totalBytes == 100,
              "duplicate paths once, empty path ignored, size clamped");
        CHECK(LCUpdaterStorageCategorySummary(nil).totalCount == 0,
              "nil items summarize to zero");

        // --- Duplicate grouping key normalization.
        CHECK([LCUpdaterStorageDuplicateGroupKey(@" Com.A ", @"v1.2")
                  isEqualToString:
                      LCUpdaterStorageDuplicateGroupKey(@"com.a", @"1.2")],
              "bundle case/space and leading v normalize");
        CHECK(LCUpdaterStorageDuplicateGroupKey(nil, @"1.2") == nil &&
                  LCUpdaterStorageDuplicateGroupKey(@"com.a", @"") == nil &&
                  LCUpdaterStorageDuplicateGroupKey(@"  ", @"1.2") == nil,
              "missing bundle or version is never a duplicate");
        CHECK(![LCUpdaterStorageDuplicateGroupKey(@"com.a", @"1.2")
                   isEqualToString:
                       LCUpdaterStorageDuplicateGroupKey(@"com.a", @"1.3")],
              "different versions are different groups");
        // Newline boundary shift must not collide groups.
        CHECK(![LCUpdaterStorageDuplicateGroupKey(@"com.a\n1.0", @"2")
                   isEqualToString:
                       LCUpdaterStorageDuplicateGroupKey(@"com.a", @"1.0\n2")],
              "newline in bundle/version does not collide groups");

        // --- Duplicate keeper: newest wins when nothing protected.
        NSArray<LCUpdaterStorageItem *> *dupes = @[
            Item(@"/a/old.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone),
            Item(@"/a/new.ipa", 100, 30, @"com.a", @"v1.0",
                 LCUpdaterStorageProtectionNone),
            Item(@"/a/mid.ipa", 100, 20, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone),
            Item(@"/a/other.ipa", 500, 40, @"com.a", @"2.0",
                 LCUpdaterStorageProtectionNone),
            Item(@"/a/unknown.ipa", 600, 50, nil, @"1.0",
                 LCUpdaterStorageProtectionNone),
        ];
        NSArray<LCUpdaterStorageItem *> *redundant =
            LCUpdaterStorageDuplicateItems(dupes);
        CHECK(([Paths(redundant) isEqualToSet:
                   [NSSet setWithObjects:@"/a/old.ipa", @"/a/mid.ipa", nil]]),
              "newest copy kept, older copies redundant, singles untouched");
        LCUpdaterStorageSummary *dupeSummary =
            LCUpdaterStorageDuplicateSummary(dupes);
        CHECK(dupeSummary.totalCount == 2 &&
                  dupeSummary.eligibleBytes == 200 &&
                  dupeSummary.protectedCount == 0,
              "duplicate summary totals redundant copies only");

        // --- Protected copy is the keeper, even when a newer
        // unprotected copy exists; other protected copies stay too.
        NSArray<LCUpdaterStorageItem *> *protectedDupes = @[
            Item(@"/a/backup.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionPreUpdateBackup),
            Item(@"/a/newer.ipa", 100, 30, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone),
            Item(@"/a/handoff.ipa", 100, 20, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionInstallHandoff),
        ];
        NSArray<LCUpdaterStorageItem *> *protectedRedundant =
            LCUpdaterStorageDuplicateItems(protectedDupes);
        CHECK(([Paths(protectedRedundant) isEqualToSet:
                   [NSSet setWithObjects:@"/a/backup.ipa",
                                         @"/a/newer.ipa", nil]]),
              "newest protected copy is keeper, rest redundant");
        // The backup-only redundant copy is eligible: the
        // handoff keeper holds identical bytes.
        CHECK(([Paths(LCUpdaterStorageEligibleItems(protectedRedundant))
                  isEqualToSet:[NSSet setWithObjects:@"/a/backup.ipa",
                                                     @"/a/newer.ipa", nil]]),
              "backup-only redundant copy eligible, keeper stays");
        CHECK(([LCUpdaterStorageDuplicateEligiblePaths(
                   protectedDupes,
                   @[@"/a/backup.ipa", @"/a/newer.ipa",
                     @"/a/handoff.ipa"])
                  isEqualToSet:[NSSet setWithObjects:@"/a/backup.ipa",
                                                     @"/a/newer.ipa", nil]]),
              "duplicate clean eligibility matches explicit clean");
        LCUpdaterStorageSummary *protectedSummary =
            LCUpdaterStorageDuplicateSummary(protectedDupes);
        CHECK(protectedSummary.eligibleCount == 2 &&
                  protectedSummary.protectedCount == 0,
              "duplicate summary splits eligible and protected");

        // Same-date copies: deterministic keeper by path.
        NSArray<LCUpdaterStorageItem *> *sameDate = @[
            Item(@"/a/aaa.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone),
            Item(@"/a/bbb.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone),
        ];
        CHECK([Paths(LCUpdaterStorageDuplicateItems(sameDate))
                  isEqualToSet:[NSSet setWithObject:@"/a/aaa.ipa"]],
              "same-date keeper is deterministic");

        // --- Grand total excludes the duplicate subset.
        LCUpdaterStorageSummary *tweakBackups =
            LCUpdaterStorageCategorySummary(@[
                Item(@"/b/x.dylib", 50, 10, nil, nil,
                     LCUpdaterStorageProtectionNone),
                Item(@"/b/y.dylib", 70, 10, nil, nil,
                     LCUpdaterStorageProtectionInUse),
            ]);
        int64_t grand = LCUpdaterStorageGrandTotalBytes(
            @[summary, tweakBackups]);
        CHECK(grand == 1120, "grand total sums category totals");
        CHECK(LCUpdaterStorageGrandTotalBytes(nil) == 0,
              "nil summaries total zero");

        // --- D6: duplicates need equal size (and SHA when indexed).
        NSArray *diffSize = @[
            Item(@"/a/new.ipa", 200, 30, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone),
            Item(@"/a/old.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone),
        ];
        CHECK(LCUpdaterStorageDuplicateItems(diffSize).count == 0,
              "different size is not a duplicate");
        LCUpdaterStorageItem *shaKeeper =
            Item(@"/a/new.ipa", 100, 30, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        shaKeeper.sha256 = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
                        @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        LCUpdaterStorageItem *shaSame =
            Item(@"/a/old.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        shaSame.sha256 = @"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
                      @"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
        LCUpdaterStorageItem *shaDiff =
            Item(@"/a/diff.ipa", 100, 20, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        shaDiff.sha256 = @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
                      @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
        CHECK([Paths(LCUpdaterStorageDuplicateItems(
                   @[shaKeeper, shaSame, shaDiff]))
                  isEqualToSet:[NSSet setWithObject:@"/a/old.ipa"]],
              "duplicate requires matching indexed SHA");
        // Keeper race: fresh snapshot where the old keeper is gone
        // makes the requested path the keeper, so it is kept.
        NSSet *eligible = LCUpdaterStorageDuplicateEligiblePaths(
            @[shaSame], @[@"/a/old.ipa"]);
        CHECK(eligible.count == 0,
              "former duplicate turned keeper is kept on fresh check");
        eligible = LCUpdaterStorageDuplicateEligiblePaths(
            @[shaKeeper, shaSame], @[@"/a/old.ipa", @"/a/new.ipa"]);
        CHECK([eligible isEqualToSet:
                   [NSSet setWithObject:@"/a/old.ipa"]],
              "fresh eligibility only redundant copies");
        // --- D8: atomic temp names excluded.
        CHECK(LCUpdaterStorageIsAtomicTempFileName(@".hidden") &&
              LCUpdaterStorageIsAtomicTempFileName(@"x.tmp") &&
              LCUpdaterStorageIsAtomicTempFileName(@"x.part") &&
              LCUpdaterStorageIsAtomicTempFileName(@"x.tmp.123") &&
              LCUpdaterStorageIsAtomicTempFileName(@"x~") &&
              !LCUpdaterStorageIsAtomicTempFileName(@"20261219-120000.dylib"),
              "atomic temp file names recognized");

        // --- Duplicate proof includes build; SHA required when
        // build unknown or differing.
        LCUpdaterStorageItem *unknownA =
            Item(@"/a/ua.ipa", 100, 30, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        unknownA.buildVersion = nil;
        LCUpdaterStorageItem *unknownB =
            Item(@"/a/ub.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        unknownB.buildVersion = nil;
        unknownA.sha256 = nil;
        unknownB.sha256 = nil;
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[unknownA, unknownB]).count == 0,
              "unknown build without SHA is not a proven duplicate");
        unknownA.sha256 = @"cccccccccccccccccccccccccccccccc"
                       @"cccccccccccccccccccccccccccccccc";
        unknownB.sha256 = @"cccccccccccccccccccccccccccccccc"
                       @"cccccccccccccccccccccccccccccccc";
        CHECK([Paths(LCUpdaterStorageDuplicateItems(
                   @[unknownA, unknownB]))
                  isEqualToSet:[NSSet setWithObject:@"/a/ub.ipa"]],
              "unknown build with equal SHA is a duplicate");
        LCUpdaterStorageItem *buildA =
            Item(@"/a/ba.ipa", 100, 30, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        LCUpdaterStorageItem *buildB =
            Item(@"/a/bb.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        buildB.buildVersion = @"11";
        buildA.sha256 = nil;
        buildB.sha256 = nil;
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[buildA, buildB]).count == 0,
              "differing builds without SHA are not duplicates");
        buildA.sha256 = @"dddddddddddddddddddddddddddddddd"
                     @"dddddddddddddddddddddddddddddddd";
        buildB.sha256 = @"dddddddddddddddddddddddddddddddd"
                     @"dddddddddddddddddddddddddddddddd";
        CHECK([Paths(LCUpdaterStorageDuplicateItems(@[buildA, buildB]))
                  isEqualToSet:[NSSet setWithObject:@"/a/bb.ipa"]],
              "differing builds with equal SHA are duplicates");
        buildB.sha256 = @"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
                     @"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee";
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[buildA, buildB]).count == 0,
              "differing builds with differing SHA are not duplicates");
        LCUpdaterStorageItem *sameBuildDiffSHA =
            Item(@"/a/sb.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        sameBuildDiffSHA.sha256 =
            @"ffffffffffffffffffffffffffffffff"
            @"ffffffffffffffffffffffffffffffff";
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[buildA, sameBuildDiffSHA]).count == 0,
              "same build with differing SHA is not a duplicate");
        // Different-build subgroup: copies among themselves can
        // still be redundant behind another build's keeper.
        LCUpdaterStorageItem *subKeeper =
            Item(@"/a/sub-new.ipa", 100, 40, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        LCUpdaterStorageItem *subOld1 =
            Item(@"/a/sub-old1.ipa", 100, 20, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        subOld1.buildVersion = @"11";
        LCUpdaterStorageItem *subOld2 =
            Item(@"/a/sub-old2.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        subOld2.buildVersion = @"11";
        // The build-11 copies are byte-identical to each other
        // but not to the keeper: their own subgroup keeper stays.
        NSString *subSHA = @"11111111111111111111111111111111"
                           @"11111111111111111111111111111111";
        subOld1.sha256 = subSHA;
        subOld2.sha256 = subSHA;
        CHECK([Paths(LCUpdaterStorageDuplicateItems(
                   @[subKeeper, subOld1, subOld2]))
                  isEqualToSet:[NSSet setWithObject:@"/a/sub-old2.ipa"]],
              "different-build subgroup keeps its own keeper");

        // --- Proof strength: build alone, one-sided, short, and
        // non-hex SHA values never prove a duplicate.
        LCUpdaterStorageItem *buildOnlyA =
            Item(@"/a/boa.ipa", 100, 30, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        LCUpdaterStorageItem *buildOnlyB =
            Item(@"/a/bob.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        buildOnlyA.sha256 = nil;
        buildOnlyB.sha256 = nil;
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[buildOnlyA, buildOnlyB]).count == 0,
              "same bundle/version/size/build without SHA is not a duplicate");
        buildOnlyA.sha256 = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
                            @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[buildOnlyA, buildOnlyB]).count == 0,
              "one-sided SHA is not a duplicate");
        buildOnlyB.sha256 = @"aaaa";
        buildOnlyA.sha256 = @"aaaa";
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[buildOnlyA, buildOnlyB]).count == 0,
              "short equal SHA strings are not proof");
        buildOnlyA.sha256 = @"gggggggggggggggggggggggggggggggg"
                            @"gggggggggggggggggggggggggggggggg";
        buildOnlyB.sha256 = buildOnlyA.sha256;
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[buildOnlyA, buildOnlyB]).count == 0,
              "64-char non-hex SHA strings are not proof");
        buildOnlyA.sha256 = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
                            @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        buildOnlyB.sha256 = buildOnlyA.sha256;
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[buildOnlyA, buildOnlyB]).count == 0,
              "63-hex SHA strings are not proof");
        buildOnlyA.sha256 = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
                            @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        buildOnlyB.sha256 = buildOnlyA.sha256;
        CHECK(LCUpdaterStorageDuplicateItems(
                  @[buildOnlyA, buildOnlyB]).count == 0,
              "65-hex SHA strings are not proof");

        // Saturating sums: huge sizes never wrap negative.
        LCUpdaterStorageItem *hugeA = [LCUpdaterStorageItem
            itemWithPath:@"/a" size:INT64_MAX - 10
            modifiedDate:nil bundleIdentifier:@"com.example.a"
            version:@"1" protection:LCUpdaterStorageProtectionNone];
        LCUpdaterStorageItem *hugeB = [LCUpdaterStorageItem
            itemWithPath:@"/b" size:INT64_MAX - 10
            modifiedDate:nil bundleIdentifier:@"com.example.b"
            version:@"1" protection:LCUpdaterStorageProtectionInUse];
        LCUpdaterStorageSummary *hugeSummary =
            LCUpdaterStorageCategorySummary(@[hugeA, hugeB]);
        CHECK(hugeSummary.totalBytes == INT64_MAX &&
              hugeSummary.eligibleBytes == INT64_MAX - 10 &&
              hugeSummary.protectedBytes == INT64_MAX - 10 &&
              LCUpdaterStorageGrandTotalBytes(
                  @[hugeSummary, hugeSummary]) == INT64_MAX,
              "storage byte sums saturate at INT64_MAX");

        // A05 disk precheck decision.
        CHECK(!LCUpdaterFreeSpaceAllowsBytes(100, YES, 100) &&
              LCUpdaterFreeSpaceAllowsBytes(100 + 1024 * 1024, YES, 100) &&
              !LCUpdaterFreeSpaceAllowsBytes(99, YES, 100) &&
              !LCUpdaterFreeSpaceAllowsBytes(0, YES, 1) &&
              LCUpdaterFreeSpaceAllowsBytes(0, NO, 1000000) &&
              LCUpdaterFreeSpaceAllowsBytes(0, YES, 0) &&
              !LCUpdaterFreeSpaceAllowsBytes(INT64_MAX, YES, INT64_MAX) &&
              !LCUpdaterFreeSpaceAllowsBytes(INT64_MAX, YES,
                                             INT64_MAX - 1024) &&
              LCUpdaterFreeDiskBytesAtPath(nil) == -1 &&
              LCUpdaterFreeDiskBytesAtPath(@"/") >= 0,
              "A05 free-space precheck decision");

        // --- Clean Selected toggle + total (Hui video:
        // 101 -> 82.9 -> 62.5 -> 82.9, never back to 101).
        // The total is a full recompute from the selection
        // set; repeated toggles must round-trip exactly.
        {
            LCUpdaterStorageSummary *source =
                [[LCUpdaterStorageSummary alloc] init];
            source.eligibleCount = 3;
            source.eligibleBytes = 18100000;
            LCUpdaterStorageSummary *icon =
                [[LCUpdaterStorageSummary alloc] init];
            icon.eligibleCount = 5;
            icon.eligibleBytes = 19500000;
            LCUpdaterStorageSummary *rest =
                [[LCUpdaterStorageSummary alloc] init];
            rest.eligibleCount = 9;
            rest.eligibleBytes = 63400000;
            NSDictionary *summaries = @{
                @(LCUpdaterStorageCategorySourceCache): source,
                @(LCUpdaterStorageCategoryIconCache): icon,
                @(LCUpdaterStorageCategoryOtherCaches): rest,
            };
            NSSet *sel = [NSSet setWithObjects:
                @(LCUpdaterStorageCategorySourceCache),
                @(LCUpdaterStorageCategoryIconCache),
                @(LCUpdaterStorageCategoryOtherCaches), nil];
            int64_t full = LCUpdaterStorageSelectedEligibleBytes(
                sel, summaries);
            CHECK(full == 101000000,
                  "selected total sums eligible bytes");
            sel = LCUpdaterStorageToggleSelection(
                sel, LCUpdaterStorageCategorySourceCache, YES);
            CHECK(LCUpdaterStorageSelectedEligibleBytes(
                      sel, summaries) == 82900000,
                  "deselect source subtracts exactly its bytes");
            // A tap on the unselected row re-selects it;
            // the total returns to the original value.
            sel = LCUpdaterStorageToggleSelection(
                sel, LCUpdaterStorageCategorySourceCache, YES);
            CHECK(LCUpdaterStorageSelectedEligibleBytes(
                      sel, summaries) == full,
                  "toggle round-trip returns to original total");
            // Deselect works even when the category is
            // momentarily uncleanable (transient protection):
            // the tap is never swallowed.
            sel = LCUpdaterStorageToggleSelection(
                sel, LCUpdaterStorageCategorySourceCache, NO);
            CHECK(![sel containsObject:
                      @(LCUpdaterStorageCategorySourceCache)] &&
                  LCUpdaterStorageSelectedEligibleBytes(
                      sel, summaries) == 82900000,
                  "deselect ignores transient uncleanable");
            // Selecting an uncleanable category is a no-op.
            NSSet *before = sel;
            sel = LCUpdaterStorageToggleSelection(
                sel, LCUpdaterStorageCategorySourceCache, NO);
            CHECK([sel isEqualToSet:before],
                  "uncleanable category cannot join selection");
            // A refresh that zeroes eligible bytes must not
            // mutate the selection set; the total just
            // reflects the current summaries.
            source.eligibleBytes = 0;
            sel = LCUpdaterStorageToggleSelection(
                sel, LCUpdaterStorageCategorySourceCache, YES);
            CHECK([sel containsObject:
                      @(LCUpdaterStorageCategorySourceCache)] &&
                  LCUpdaterStorageSelectedEligibleBytes(
                      sel, summaries) == 82900000,
                  "transient zero eligible keeps selection");
            source.eligibleBytes = 18100000;
            CHECK(LCUpdaterStorageSelectedEligibleBytes(
                      sel, summaries) == full,
                  "eligible restored, total back to full");

            // Downloaded/Duplicate mutual exclusion, both
            // directions, and no double-count if a stale
            // set somehow holds both.
            LCUpdaterStorageSummary *downloaded =
                [[LCUpdaterStorageSummary alloc] init];
            downloaded.eligibleBytes = 50000000;
            LCUpdaterStorageSummary *duplicate =
                [[LCUpdaterStorageSummary alloc] init];
            duplicate.eligibleBytes = 20000000;
            NSDictionary *archiveSummaries = @{
                @(LCUpdaterStorageCategoryDownloadedIPAs):
                    downloaded,
                @(LCUpdaterStorageCategoryDuplicateIPAs):
                    duplicate,
            };
            NSSet *archiveSel = LCUpdaterStorageToggleSelection(
                [NSSet set],
                LCUpdaterStorageCategoryDuplicateIPAs, YES);
            archiveSel = LCUpdaterStorageToggleSelection(
                archiveSel,
                LCUpdaterStorageCategoryDownloadedIPAs, YES);
            CHECK(archiveSel.count == 1 &&
                  [archiveSel containsObject:
                      @(LCUpdaterStorageCategoryDownloadedIPAs)],
                  "selecting downloaded evicts duplicate");
            archiveSel = LCUpdaterStorageToggleSelection(
                archiveSel,
                LCUpdaterStorageCategoryDuplicateIPAs, YES);
            CHECK(archiveSel.count == 1 &&
                  [archiveSel containsObject:
                      @(LCUpdaterStorageCategoryDuplicateIPAs)],
                  "selecting duplicate evicts downloaded");
            NSSet *both = [NSSet setWithObjects:
                @(LCUpdaterStorageCategoryDownloadedIPAs),
                @(LCUpdaterStorageCategoryDuplicateIPAs), nil];
            CHECK(LCUpdaterStorageSelectedEligibleBytes(
                      both, archiveSummaries) == 50000000,
                  "both selected never double-counts subset");
            // Saturation.
            downloaded.eligibleBytes = INT64_MAX - 10;
            icon.eligibleBytes = INT64_MAX - 10;
            NSDictionary *hugeSummaries = @{
                @(LCUpdaterStorageCategoryDownloadedIPAs):
                    downloaded,
                @(LCUpdaterStorageCategoryIconCache): icon,
            };
            NSSet *hugeSel = [NSSet setWithObjects:
                @(LCUpdaterStorageCategoryDownloadedIPAs),
                @(LCUpdaterStorageCategoryIconCache), nil];
            CHECK(LCUpdaterStorageSelectedEligibleBytes(
                      hugeSel, hugeSummaries) == INT64_MAX,
                  "selected total saturates at INT64_MAX");
        }

        // --- Handoff expiry beyond 24 h is a corrupt/
        // future-dated record and does not protect; exactly
        // 24 h still does.
        CHECK(LCUpdaterStorageArchiveProtection(
                  NO, [now dateByAddingTimeInterval:24 * 3600],
                  now, NO) ==
                  LCUpdaterStorageProtectionInstallHandoff,
              "handoff expiry at 24h protects");
        CHECK(LCUpdaterStorageArchiveProtection(
                  NO, [now dateByAddingTimeInterval:24 * 3600 + 1],
                  now, NO) == LCUpdaterStorageProtectionNone,
              "handoff expiry past 24h is corrupt, no protection");
        CHECK(LCUpdaterStorageArchiveProtection(
                  NO, [now dateByAddingTimeInterval:365 * 24 * 3600],
                  now, NO) == LCUpdaterStorageProtectionNone,
              "far-future handoff expiry does not protect forever");

        // --- Duplicate path listings merge: protection from
        // any copy (any order, standardized/case-variant
        // spelling) protects the file; it counts once.
        LCUpdaterStorageSummary *mergedProtected =
            LCUpdaterStorageCategorySummary(@[
                Item(@"/a//One.ipa", 100, 10, nil, nil,
                     LCUpdaterStorageProtectionNone),
                Item(@"/a/one.ipa", 100, 10, nil, nil,
                     LCUpdaterStorageProtectionInUse),
            ]);
        CHECK(mergedProtected.totalCount == 1 &&
              mergedProtected.totalBytes == 100 &&
              mergedProtected.eligibleCount == 0 &&
              mergedProtected.protectedCount == 1,
              "protected duplicate listing protects merged path");
        CHECK((LCUpdaterStorageEligibleItems(@[
                  Item(@"/a/one.ipa", 100, 10, nil, nil,
                       LCUpdaterStorageProtectionInUse),
                  Item(@"/a/./one.ipa", 100, 10, nil, nil,
                       LCUpdaterStorageProtectionNone),
              ]).count == 0),
              "merge protection independent of listing order");
        // Listings that disagree on size, date, build, or
        // identity protect the file instead of completing a
        // proof neither listing supported alone.
        LCUpdaterStorageItem *conflictBuild =
            Item(@"/a/c.ipa", 100, 10, @"com.a", @"1.0",
                 LCUpdaterStorageProtectionNone);
        conflictBuild.buildVersion = @"11";
        CHECK((LCUpdaterStorageEligibleItems(@[
                  Item(@"/a/c.ipa", 100, 10, @"com.a", @"1.0",
                       LCUpdaterStorageProtectionNone),
                  conflictBuild,
              ]).count == 0),
              "conflicting build listings protect");
        CHECK((LCUpdaterStorageEligibleItems(@[
                  Item(@"/a/c.ipa", 100, 10, nil, nil,
                       LCUpdaterStorageProtectionNone),
                  Item(@"/a/c.ipa", 200, 10, nil, nil,
                       LCUpdaterStorageProtectionNone),
              ]).count == 0),
              "conflicting size listings protect");
        CHECK((LCUpdaterStorageEligibleItems(@[
                  Item(@"/a/c.ipa", 100, 10, nil, nil,
                       LCUpdaterStorageProtectionNone),
                  Item(@"/a/c.ipa", 100, 20, nil, nil,
                       LCUpdaterStorageProtectionNone),
              ]).count == 0),
              "conflicting date listings protect");
        // Unknown (non-positive) size fills in without a
        // conflict, and identity fields fill from either copy.
        NSArray<LCUpdaterStorageItem *> *filled =
            LCUpdaterStorageEligibleItems(@[
                Item(@"/a/f.ipa", 0, 10, nil, nil,
                     LCUpdaterStorageProtectionNone),
                Item(@"/a/f.ipa", 100, 10, @"com.a", @"1.0",
                     LCUpdaterStorageProtectionNone),
            ]);
        CHECK(filled.count == 1 && filled.firstObject.size == 100 &&
              [filled.firstObject.bundleIdentifier
                  isEqualToString:@"com.a"],
              "duplicate listings fill unknown fields");
        // Fresh duplicate eligibility matches by path
        // identity, not spelling, and returns the snapshot's
        // own spelling.
        NSSet *spellingEligible =
            LCUpdaterStorageDuplicateEligiblePaths(
                @[shaKeeper, shaSame], @[@"/a//OLD.ipa"]);
        CHECK([spellingEligible isEqualToSet:
                   [NSSet setWithObject:@"/a/old.ipa"]],
              "duplicate eligibility matches path spelling variants");

        if (failures) {
            fprintf(stderr, "%d storage policy test(s) failed\n", failures);
            return 1;
        }
        printf("Storage policy tests passed\n");
    }
    return 0;
}
