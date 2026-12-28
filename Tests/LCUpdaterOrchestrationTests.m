// LCAppUpdater — orchestration sequence tests (route-E E-M2).
//
// The big orchestration files (GistSync / SelfUpdate /
// Service, each thousands of lines with UIKit + network)
// cannot link into the Foundation host tests, and forcing
// them in would test the harness, not the logic. What CAN
// be pinned here is the multi-step decision sequence those
// files compose: each scenario walks the same pure
// decisions in the same order the engine does (merge ->
// readback -> purge rotation -> duplicate cleanup;
// tag -> version -> digest -> redirect -> name -> signed
// file) and asserts the composed outcome, so a decision
// change that breaks the sequence fails here even when
// every single-decision test still passes.
//
// Route-E r2 M4 increment: two decisions that used to live
// only inside the engines moved down to policy/payload and
// are exercised here in sequence — the Gist-id gate that
// guards every sync API path (LCUpdaterSyncGistIDValid, was
// static in GistSync) and the replace-residue name
// classifier that decides what the startup sweep may touch
// (LCUpdaterReplaceResidueSuffix, was static in SelfUpdate).
//
// Still untested by construction (gap list, route-E E-M2):
// GistSync network legs (PATCH/readback/pagination against
// a real Gist), SelfUpdate download/rename/rpath execution,
// Service fetch/parse/cache invalidation, TokenStore
// Keychain I/O, Entry UIAddOns registration. Those need a
// device or a fake transport the engine does not have yet;
// do not read this file as covering them.

#import <Foundation/Foundation.h>
#include <stdio.h>
#import "LCUpdaterGistSync.h"
#import "LCUpdaterSelfUpdatePolicy.h"
#import "LCUpdaterSyncPayload.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { printf("PASS: %s\n", name); } \
} while (0)

static const long long kNow = 1700000000LL;

static NSDictionary *Entry(NSString *kind, NSString *entryID,
                           long long updatedAt, NSString *deviceID,
                           id value) {
    return @{@"kind" : kind, @"id" : entryID,
             @"updatedAt" : @(updatedAt), @"deviceId" : deviceID,
             @"value" : value};
}

static NSDictionary *Tombstone(NSString *kind, NSString *entryID,
                               long long updatedAt, NSString *deviceID) {
    return @{@"kind" : kind, @"id" : entryID,
             @"updatedAt" : @(updatedAt), @"deviceId" : deviceID,
             @"deleted" : @YES};
}

static NSDictionary *Find(NSArray *entries, NSString *kind,
                          NSString *entryID) {
    for (NSDictionary *entry in entries) {
        if ([entry[@"kind"] isEqualToString:kind] &&
            [entry[@"id"] isEqualToString:entryID]) {
            return entry;
        }
    }
    return nil;
}

/// Two devices edit offline, sync in both directions, then
/// sync again: the merged state must converge, stay put on
/// re-merge (idempotent push/readback), and a delete on one
/// side must not resurrect from the other side's stale copy.
static void TestSyncConvergenceSequence(void) {
    NSDate *now = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)kNow];
    // Device A renames a source; device B follows an app and
    // deletes a repo A still has live (older stamp).
    NSArray *deviceA = @[
        Entry(@"source", @"s1", kNow - 50, @"device-a",
              @{@"url" : @"https://example.com/feed.json",
                @"name" : @"renamed"}),
        Entry(@"repo", @"owner/repo", kNow - 500, @"device-a",
              @{@"name" : @"repo"}),
    ];
    NSArray *deviceB = @[
        Entry(@"source", @"s1", kNow - 400, @"device-b",
              @{@"url" : @"https://example.com/feed.json",
                @"name" : @"old"}),
        Entry(@"follow", @"f1", kNow - 60, @"device-b",
              @{@"name" : @"app"}),
        Tombstone(@"repo", @"owner/repo", kNow - 40, @"device-b"),
    ];
    NSArray *mergedAB =
        LCUpdaterSyncMergeEntries(deviceA, deviceB, now).entries;
    NSArray *mergedBA =
        LCUpdaterSyncMergeEntries(deviceB, deviceA, now).entries;
    CHECK(LCUpdaterSyncEntriesEqual(mergedAB, mergedBA),
          "orchestration: two-device merge converges both ways");
    NSString *sourceID =
        LCUpdaterSyncSanitizedEntry(deviceA[0])[@"id"];
    CHECK([Find(mergedAB, @"source", sourceID)[@"value"][@"name"]
              isEqualToString:@"renamed"],
          "orchestration: newer rename survives convergence");
    CHECK(Find(mergedAB, @"follow", @"f1") != nil,
          "orchestration: disjoint edit survives convergence");
    CHECK([Find(mergedAB, @"repo", @"owner/repo")[@"deleted"] boolValue],
          "orchestration: delete beats stale live copy");

    // Readback: pushing the merged set and merging it with
    // itself (the next round on either device) is a no-op,
    // so the engine's equality check suppresses the re-push.
    NSArray *remerged =
        LCUpdaterSyncMergeEntries(mergedAB, mergedBA, now).entries;
    CHECK(LCUpdaterSyncEntriesEqual(mergedAB, remerged),
          "orchestration: re-merge is idempotent (no ping-pong)");

    // A genuine local edit that lost counts as a conflict
    // loss; an untouched stale copy does not.
    NSSet *genuine = [NSSet setWithObject:
        [NSString stringWithFormat:@"source\n%@",
            sourceID]];
    CHECK(LCUpdaterSyncConflictLossCount(deviceB, mergedAB, genuine) == 1,
          "orchestration: losing genuine edit counted once");
    CHECK(LCUpdaterSyncConflictLossCount(deviceB, mergedAB,
                                         [NSSet set]) == 0,
          "orchestration: stale copy is not a conflict loss");
}

/// Readback verification after a push: a stamp-only clamp
/// difference is our own write coming back; a value change
/// under the same clamp is a concurrent overwrite.
static void TestReadbackSequence(void) {
    NSArray *pushed = @[
        Entry(@"follow", @"f1", kNow + 7200, @"device-a",
              @{@"name" : @"app"}),
    ];
    NSArray *readback = @[
        Entry(@"follow", @"f1", kNow + 3600, @"device-a",
              @{@"name" : @"app"}),
    ];
    CHECK(LCUpdaterSyncEntriesEqualWithClockClampLimit(
              pushed, readback, kNow + 3600),
          "orchestration: clamped readback is not an overwrite");
    NSArray *overwritten = @[
        Entry(@"follow", @"f1", kNow + 3600, @"device-a",
              @{@"name" : @"other"}),
    ];
    CHECK(!LCUpdaterSyncEntriesEqualWithClockClampLimit(
              pushed, overwritten, kNow + 3600),
          "orchestration: value change under clamp is an overwrite");
    CHECK(LCUpdaterSyncHTTPStatusForDelegate(200, NO, YES) == 0 &&
          LCUpdaterSyncHTTPStatusForDelegate(200, NO, NO) == 200,
          "orchestration: oversized body voids the 200");
}

/// Translation purge lifecycle: toggle off with an existing
/// copy rotates; the rotated copy then serves the next
/// purge by tombstone only; re-adding keys after the toggle
/// supersedes the purge instead of deleting the new keys.
static void TestPurgeLifecycleSequence(void) {
    long long purgeAt = kNow - 100;
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, NO, YES, purgeAt - 10,
                                          purgeAt, YES, NO) ==
              LCUpdaterGistSyncPurgeRotateToNewGist,
          "orchestration: purge with history rotates the Gist");
    // After rotation the marker proves the copy purged, so a
    // second purge tombstones in place.
    CHECK(LCUpdaterGistSyncPurgeCopyStillPurged(YES, purgeAt,
                                                purgeAt - 10),
          "orchestration: rotated copy still proven purged");
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, NO, NO, 0,
                                          purgeAt, YES, YES) ==
              LCUpdaterGistSyncPurgeTombstoneOnly,
          "orchestration: proven-purged copy tombstones only");
    // Keys re-added after the toggle: marker invalid, purge
    // superseded, new keys survive.
    CHECK(!LCUpdaterGistSyncPurgeCopyStillPurged(YES, purgeAt,
                                                 purgeAt + 10),
          "orchestration: re-added keys invalidate purge marker");
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, NO, YES, purgeAt + 10,
                                          purgeAt, YES, NO) ==
              LCUpdaterGistSyncPurgeSuperseded,
          "orchestration: re-added keys supersede the purge");
    CHECK(LCUpdaterGistSyncPurgeActionFor(YES, YES, YES, purgeAt - 10,
                                          purgeAt, YES, NO) ==
              LCUpdaterGistSyncPurgeNone,
          "orchestration: re-including translation cancels purge");
}

/// Duplicate-copy cleanup: discovery throttling, identity,
/// merge-before-delete and account provenance compose into
/// "may delete" only when every leg is proven.
static void TestDuplicateCleanupSequence(void) {
    CHECK(LCUpdaterGistSyncDuplicateCheckDue(0, kNow, 3600) &&
          !LCUpdaterGistSyncDuplicateCheckDue(kNow - 60, kNow, 3600),
          "orchestration: duplicate discovery is throttled");
    NSDictionary *gist = @{
        @"id" : @"abc123", @"description" : @"LCAppUpdater sync",
        @"public" : @NO,
        @"files" : @{@"lcappupdater-sync.json" : @{}},
    };
    CHECK(LCUpdaterGistSyncGistIdentityMatches(
              gist, @"abc123", @"LCAppUpdater sync",
              @"lcappupdater-sync.json", NO),
          "orchestration: exact sync Gist identity matches");
    CHECK(!LCUpdaterGistSyncCleanupComplete(YES, YES, 0, 0, 0),
          "orchestration: truncated listing never completes cleanup");
    CHECK(!LCUpdaterGistSyncCleanupComplete(NO, YES, 0, 1, 0),
          "orchestration: unmerged duplicate blocks cleanup");
    CHECK(LCUpdaterGistSyncCleanupComplete(NO, YES, 0, 0, 0),
          "orchestration: proven cleanup completes");
    // Wrong-account token: listed copies are another lineage.
    CHECK(LCUpdaterGistSyncAccountProvenanceFor(111, 222) ==
              LCUpdaterGistSyncAccountDifferent &&
          !LCUpdaterGistSyncMayDeleteListedCopies(YES, NO, NO, YES),
          "orchestration: other account's copies are not deletable");
    CHECK(LCUpdaterGistSyncMayDeleteListedCopies(YES, YES, NO, YES),
          "orchestration: listed stored copy is deletable");
    // Generation gate: a round captured before disable must
    // not push after it.
    CHECK(LCUpdaterGistSyncOperationSuperseded(3, 4) &&
          !LCUpdaterGistSyncOperationSuperseded(4, 4),
          "orchestration: disable supersedes in-flight round");
}

/// Self-update gate chain in engine order: tag channel,
/// version, digest, redirect origin, file name, path root,
/// post-sign acceptance. The happy path passes every gate;
/// flipping any single gate blocks the install.
static void TestSelfUpdateGateSequence(void) {
    NSString *tag = @"v2.1-beta.12";
    NSString *version = LCUpdaterSelfUpdateVersionFromTag(tag);
    CHECK(version.length > 0 &&
          LCUpdaterTagLooksLikePrerelease(tag),
          "orchestration: beta tag parses as prerelease");
    CHECK(LCUpdaterSelfUpdateVersionIsNewer(@"2.0.1", version),
          "orchestration: beta is newer than stable");
    NSString *digest = LCUpdaterAssetSHA256FromDigest(
        @"sha256:0123456789abcdef0123456789abcdef"
        @"0123456789abcdef0123456789abcdef");
    CHECK(LCUpdaterIsSHA256HexString(digest),
          "orchestration: asset digest parses to SHA-256 hex");
    CHECK(LCUpdaterAssetSHA256FromDigest(@"md5:abc") == nil,
          "orchestration: non-SHA digest blocks install");
    NSURL *original = [NSURL URLWithString:
        @"https://github.com/RainHuih/LCAppUpdater/releases/"
        @"download/v2.1-beta.12/LCAppUpdater.dylib"];
    NSURL *cdn = [NSURL URLWithString:
        @"https://objects.githubusercontent.com/asset"];
    NSURL *downgrade = [NSURL URLWithString:
        @"http://github.com/RainHuih/LCAppUpdater/asset"];
    CHECK(LCUpdaterSelfRedirectOriginAllowed(original, cdn),
          "orchestration: https CDN redirect allowed");
    CHECK(!LCUpdaterSelfRedirectOriginAllowed(original, downgrade),
          "orchestration: https-to-http redirect blocks install");
    CHECK(LCUpdaterSelfUpdateDylibNameAllowed(@"LCAppUpdater.dylib") &&
          !LCUpdaterSelfUpdateDylibNameAllowed(@"LCAppUpdaterEvil.dylib"),
          "orchestration: only the plugin's own name installs");
    CHECK(LCUpdaterSelfUpdatePathIsUnderRoot(
              @"/data/Tweaks/UIAddOns/LCAppUpdater.dylib",
              @"/data/Tweaks") &&
          !LCUpdaterSelfUpdatePathIsUnderRoot(
              @"/data/Guest/Tweaks/LCAppUpdater.dylib",
              @"/data/Tweaks"),
          "orchestration: install path confined to Tweaks root");
    CHECK(LCUpdaterSignedFileAcceptable(YES, YES, 1, YES, YES),
          "orchestration: signed replacement accepted");
    CHECK(!LCUpdaterSignedFileAcceptable(YES, YES, 2, YES, YES) &&
          !LCUpdaterSignedFileAcceptable(NO, YES, 1, YES, YES) &&
          !LCUpdaterSignedFileAcceptable(YES, YES, 1, YES, NO),
          "orchestration: hardlink/unbound/bad-signature blocks");
}

/// Engine decisions moved down in route-E r2 M4, composed
/// the way the engines compose them: a stored Gist id is
/// gated before it can name the sync copy, and a directory
/// listing is classified before the residue sweep stats
/// anything.
static void TestEngineDecisionSequence(void) {
    CHECK(LCUpdaterSyncGistIDValid(@"a1b2C3-_x") &&
          LCUpdaterSyncGistIDValid(@"abc123"),
          "orchestration: well-formed Gist ids pass the gate");
    CHECK(!LCUpdaterSyncGistIDValid(nil) &&
          !LCUpdaterSyncGistIDValid(@"") &&
          !LCUpdaterSyncGistIDValid(@"../etc") &&
          !LCUpdaterSyncGistIDValid(@"a/b") &&
          !LCUpdaterSyncGistIDValid(@"a b") &&
          !LCUpdaterSyncGistIDValid(@"a?x=1") &&
          !LCUpdaterSyncGistIDValid(@"a.b"),
          "orchestration: crafted Gist ids never reach a path");
    NSString *longID = [@"" stringByPaddingToLength:65
                                         withString:@"a"
                                    startingAtIndex:0];
    NSString *maxID = [@"" stringByPaddingToLength:64
                                        withString:@"a"
                                   startingAtIndex:0];
    CHECK(LCUpdaterSyncGistIDValid(maxID) &&
          !LCUpdaterSyncGistIDValid(longID),
          "orchestration: Gist id length cap is 64");
    // Identity match only counts for an id that passed the
    // gate: the engine checks validity before identity.
    NSDictionary *gist = @{
        @"id" : @"a/b", @"description" : @"LCAppUpdater sync",
        @"public" : @NO,
        @"files" : @{@"lcappupdater-sync.json" : @{}},
    };
    CHECK(!LCUpdaterSyncGistIDValid(gist[@"id"]),
          "orchestration: invalid listed id stops before identity");

    CHECK([LCUpdaterReplaceResidueSuffix(
               @"LCAppUpdater.dylib.1234.rollback")
              isEqualToString:@".rollback"] &&
          [LCUpdaterReplaceResidueSuffix(
               @"LCAppUpdater.dylib.1234.tmp")
              isEqualToString:@".tmp"] &&
          [LCUpdaterReplaceResidueSuffix(
               @"LCAppUpdater.dylib.1234.signing-quarantine")
              isEqualToString:@".signing-quarantine"],
          "orchestration: residue names classify by suffix");
    CHECK(LCUpdaterReplaceResidueSuffix(@"LCAppUpdater.dylib") == nil &&
          LCUpdaterReplaceResidueSuffix(@"Foo.rollback.dylib") == nil &&
          LCUpdaterReplaceResidueSuffix(@"Foo.tmp.disabled") == nil &&
          LCUpdaterReplaceResidueSuffix(nil) == nil &&
          LCUpdaterReplaceResidueSuffix(@"") == nil,
          "orchestration: live tweak names are not residue");
}

int main(void) {
    @autoreleasepool {
        TestSyncConvergenceSequence();
        TestReadbackSequence();
        TestPurgeLifecycleSequence();
        TestDuplicateCleanupSequence();
        TestSelfUpdateGateSequence();
        TestEngineDecisionSequence();
        if (failures) {
            fprintf(stderr, "%d orchestration test(s) failed\n",
                    failures);
            return 1;
        }
        printf("All orchestration tests passed\n");
        return 0;
    }
}
