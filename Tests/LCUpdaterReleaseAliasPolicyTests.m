#import <Foundation/Foundation.h>
#import <stdio.h>
#import "LCUpdaterReleaseAliasPolicy.h"
static int failures=0;
static void Expect(BOOL c, NSString *m){ if(!c){ failures++; fprintf(stderr, "FAIL: %s\n", m.UTF8String); printf("::error::FAIL %s\n",m.UTF8String); fflush(stdout);} }
int main(void){ @autoreleasepool{
  NSTimeInterval now=1000000;
  NSString *assetA=@"https://github.com/owner/repo/releases/download/v1.2.7/App-A.ipa";
  NSString *assetB=@"https://github.com/owner/repo/releases/download/v1.2.7/App-B.ipa";
  NSDictionary *aliases=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"Com.Example.App",@"gh:Owner/Repo",@"v1.2.7",@"7",assetA,
      @"1.1.5",@"42",now);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now),@"alias matches installed bundle+source+declared+asset");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.other.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now),@"other bundle not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:other/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now),@"other source not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"8",assetA,@"1.1.5",@"42",now),@"other declared build not suppressed");
  // Multi-asset same tag: variant B is not suppressed by variant A.
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetB,@"1.1.5",@"42",now),@"other asset variant not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.8",@"7",assetA,@"1.1.5",@"42",now),@"newer tag not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.4",@"42",now),@"different installed not suppressed");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"43",now),@"actual build mismatch");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+365*24*60*60),@"alias does not expire into false update");
  // Canonical identity: respelled declared/actual version
  // and build (trailing zero, leading zeros) still match.
  NSDictionary *canon=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.canon",@"gh:owner/repo",@"1.2.0",@"007",assetA,
      @"1.1.0",@"042",now);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(canon,@"com.example.canon",@"gh:owner/repo",@"v01.02",@"7",assetA,@"1.1",@"42",now),@"alias canonical version/build respelling matches");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(canon,@"com.example.canon",@"gh:owner/repo",@"1.2",@"8",assetA,@"1.1",@"42",now),@"alias canonical other build not suppressed");
  // Legacy record keyed by pre-canonical spelling (declared
  // "1.2.0" build "007", asset unnormalized) still matches
  // via the legacy key, with old-spelling actual fields.
  NSString *legacyCanonKey=[NSString stringWithFormat:@"%@|%@|%@|%@|%@",
      @"17:com.example.canon",@"13:gh:owner/repo",@"5:1.2.0",@"3:007",
      [NSString stringWithFormat:@"%lu:%@",(unsigned long)assetA.length,assetA]];
  NSDictionary *legacyCanon=@{legacyCanonKey:@{@"actualVersion":@"1.1.0",
      @"actualBuild":@"042",@"recordedAt":@(now),
      @"expiresAt":@(now+365*24*60*60)}};
  Expect(LCUpdaterReleaseAliasDictionaryMatches(legacyCanon,@"com.example.canon",@"gh:owner/repo",@"1.2.0",@"007",assetA,@"1.1",@"42",now),@"legacy-spelling alias record still matches");
  // Future-dated record (clock skew / restored backup):
  // expiresAt clamps by its start, so it is not expired
  // outright; recordedAt clamps to now for ranking instead
  // of outranking every real alias/binding until the clock
  // catches up.
  NSString *futureKey=LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA);
  NSDictionary *futureAliases=@{futureKey:@{
      @"actualVersion":@"1.1.5", @"actualBuild":@"42",
      @"recordedAt":@(now+10*365*24*60*60),
      @"expiresAt":@(now+10*365*24*60*60)}};
  Expect(LCUpdaterReleaseAliasDictionaryMatches(futureAliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now),@"future alias not expired outright");
  NSTimeInterval futureRecordedAt=0;
  Expect([LCUpdaterReleaseAliasDictionaryMostRecentSourceKeyWithRecordedAt(futureAliases,nil,@"com.example.app",now,&futureRecordedAt) isEqualToString:@"gh:owner/repo"] && futureRecordedAt==now,@"future alias recordedAt clamps to now");
  Expect(LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(futureAliases,nil,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,now)==now,@"future exact-asset recordedAt clamps to now");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(nil,@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,assetA,@"1.1.5",nil,now),@"nil aliases");
  // No asset identity: never records, never matches (legacy
  // records keyed without an asset fail closed).
  NSDictionary *noAsset=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",nil,
      @"1.1.5",@"42",now);
  Expect(noAsset.count==0,@"no asset no alias");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",nil,@"1.1.5",@"42",now),@"no asset no match");
  Expect(LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",nil)==nil,@"no asset no key");
  // Proven repack overwrites and extends expiry: the new actual
  // replaces the first one seen, past the original expiry.
  NSDictionary *repacked=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,
      @"1.1.6",@"43",now+20*24*60*60);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(repacked,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.6",@"43",now+20*24*60*60),@"repack overwrites actual");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(repacked,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+20*24*60*60),@"repack drops stale actual");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(repacked,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.6",@"43",now+31*24*60*60),@"repack extends expiry");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(repacked,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.6",@"43",now+51*24*60*60),@"repack alias persists");
  // Variant B records independently of variant A.
  NSDictionary *both=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetB,
      @"1.1.7",@"44",now+60);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(both,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+60) &&
         LCUpdaterReleaseAliasDictionaryMatches(both,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetB,@"1.1.7",@"44",now+60),@"asset variants record independently");
  // actual == declared (version and build) clears the alias.
  NSDictionary *cleared=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,
      @"1.2.7",@"7",now+120);
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(cleared,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+120),@"actual==declared clears");
  // actual == declared version but a different build updates the
  // record to that build instead of clearing or keeping stale.
  NSDictionary *buildOnly=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,
      @"1.2.7",@"8",now+180);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(buildOnly,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.2.7",@"8",now+180),@"actual==declared different build records build");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(buildOnly,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+180),@"different build drops stale actual");
  // Alias-derived source match: proves origin when the source
  // declares no bundle and no manual binding exists.
  Expect(LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.example.app",@"gh:owner/repo",@"1.1.5",@"42",now),@"alias proves source for installed");
  Expect(LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"COM.EXAMPLE.APP",@"gh:Owner/Repo",@"v1.1.5",@"42",now),@"alias source match case-insensitive");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.other.app",@"gh:owner/repo",@"1.1.5",@"42",now),@"alias source other bundle");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.example.app",@"gh:other/repo",@"1.1.5",@"42",now),@"alias source other repo");
  // Version-independent attribution: upgrade/rollback through
  // another route keeps the link; exact Matches still gates
  // update suppression on the installed version/build.
  Expect(LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.example.app",@"gh:owner/repo",@"1.1.4",@"42",now),@"alias source survives rollback version");
  Expect(LCUpdaterReleaseAliasDictionaryHasSource(aliases,@"com.example.app",@"gh:owner/repo",@"9.9.9",@"43",now),@"alias source survives upgrade version");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"9.9.9",@"43",now),@"suppression still version-exact");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSource(nil,@"com.example.app",@"gh:owner/repo",@"1.1.5",@"42",now),@"alias source nil");
  // Legacy string record never matches.
  NSDictionary *legacy=@{@"com.example.app|1.2.7":@"1.1.5 (42)"};
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(legacy,@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,assetA,@"1.1.5",@"42",now),@"legacy record fail-closed");
  // No source: never records.
  NSDictionary *nosrc=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",nil,@"1.2.7",nil,assetA,@"1.1.5",nil,now);
  Expect(nosrc.count==0,@"no source no alias");
  // Declared build suffix: "1.2.7 (7)" with no separate build
  // keys exactly like "1.2.7" + build 7, in both directions
  // (record split / query raw and record raw / query split).
  Expect([LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA)],
      @"declared suffix build keys like split build");
  NSDictionary *suffixRecorded=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,
      @"1.1.5",@"42",now);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(suffixRecorded,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now),
      @"record suffix, query split matches");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,@"1.1.5",@"42",now),
      @"record split, query suffix matches");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7 (8)",nil,assetA,@"1.1.5",@"42",now),
      @"other suffix build not suppressed");
  // Explicit declared build wins over a conflicting suffix.
  Expect([LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",@"8",assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",@"8",assetA)],
      @"explicit build wins over suffix");
  // Arbitrary parenthesised text is not stripped: a spaced
  // suffix stays part of the version, and a single-token suffix
  // is retained as the build component, never dropped.
  Expect(![LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (beta build)",nil,assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,assetA)] &&
      ![LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (beta build)",nil,assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (other build)",nil,assetA)],
      @"spaced parenthesised suffix not stripped");
  Expect(![LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7 (beta)",nil,assetA)
      isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.2.7",nil,assetA)],
      @"beta suffix retained, not stripped");
  // Suffix-declared actual==declared (incl. build) clears;
  // a different actual build records instead of clearing.
  NSDictionary *suffixCleared=LCUpdaterReleaseAliasDictionaryRecording(
      suffixRecorded,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,
      @"1.2.7",@"7",now+60);
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(suffixCleared,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+60),
      @"suffix actual==declared clears");
  NSDictionary *suffixBuildOnly=LCUpdaterReleaseAliasDictionaryRecording(
      suffixRecorded,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,
      @"1.2.7",@"8",now+120);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(suffixBuildOnly,@"com.example.app",@"gh:owner/repo",@"1.2.7 (7)",nil,assetA,@"1.2.7",@"8",now+120),
      @"suffix different actual build records");
  // JSON whole-source false match: a JSON source key is
  // shared by every listing, so reverse attribution is
  // GitHub-only even when an alias was recorded for it.
  NSDictionary *jsonAliases=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",@"https://example.com/apps.json",@"1.2.7",nil,assetA,
      @"1.1.5",@"42",now);
  Expect(jsonAliases.count==1,@"json alias still records for suppression");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSource(jsonAliases,@"com.example.app",@"https://example.com/apps.json",@"1.1.5",@"42",now),@"json source never reverse-matches");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(jsonAliases,@"com.example.app",@"https://example.com/apps.json",@"1.2.7",nil,assetA,@"1.1.5",@"42",now),@"json exact alias still suppresses");
  Expect(LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(jsonAliases,nil,@"com.example.app",now)==nil,@"json source never most-recent");
  // Most-recent single source: fork recorded first, official
  // later — only the official repo may reverse-match.
  NSDictionary *forkThenOfficial=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",@"gh:fork/repo",@"1.2.7",nil,assetA,@"1.1.5",@"42",now);
  forkThenOfficial=LCUpdaterReleaseAliasDictionaryRecording(
      forkThenOfficial,@"com.example.app",@"gh:official/repo",@"1.3.0",nil,assetB,@"1.2.0",@"50",now+100);
  Expect([LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(forkThenOfficial,nil,@"com.example.app",now+100) isEqualToString:@"gh:official/repo"],@"most recent source wins");
  Expect([LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(forkThenOfficial,nil,@"com.other.app",now+100) length]==0,@"most recent other bundle nil");
  // Unlink tombstone: reverse attribution cleared and
  // auto-rebind blocked, exact suppression kept; explicit
  // Link (clear) restores attribution.
  NSDictionary *tombstones=LCUpdaterReleaseAliasTombstonesRecording(
      nil,@"com.example.app",@"gh:official/repo",now+200);
  Expect(LCUpdaterReleaseAliasTombstoneBlocks(tombstones,@"COM.EXAMPLE.APP",@"gh:Official/Repo"),@"tombstone blocks bundle+source");
  Expect(!LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(forkThenOfficial,tombstones,@"com.example.app",@"gh:official/repo",now+200),@"tombstone clears reverse match");
  Expect([LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(forkThenOfficial,tombstones,@"com.example.app",now+200) isEqualToString:@"gh:fork/repo"],@"tombstoned source skipped for most-recent");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(forkThenOfficial,@"com.example.app",@"gh:official/repo",@"1.3.0",nil,assetB,@"1.2.0",@"50",now+200),@"tombstone keeps exact suppression");
  NSDictionary *clearedTombstones=LCUpdaterReleaseAliasTombstonesClearing(
      tombstones,@"com.example.app",nil);
  Expect(clearedTombstones.count==0 && !LCUpdaterReleaseAliasTombstoneBlocks(clearedTombstones,@"com.example.app",@"gh:official/repo"),@"explicit link clears tombstone");
  // Auto-binding decision: declared match never binds; nil/
  // mismatch creates; auto repoints, manual never; tombstone
  // and JSON block.
  Expect(LCUpdaterAutoBindingDecisionFor(nil,@"com.example.app",@"com.example.app",@"gh:owner/repo",NO)==LCUpdaterAutoBindingDecisionNone,@"declared match no auto-bind");
  Expect(LCUpdaterAutoBindingDecisionFor(nil,nil,@"com.example.app",@"gh:owner/repo",NO)==LCUpdaterAutoBindingDecisionCreate,@"declared nil auto-binds");
  Expect(LCUpdaterAutoBindingDecisionFor(nil,@"com.declared.other",@"com.example.app",@"gh:owner/repo",NO)==LCUpdaterAutoBindingDecisionCreate,@"declared mismatch auto-binds");
  NSDictionary *autoBinding=@{@"kind":@"github",@"repo":@"fork/repo",@"auto":@YES};
  NSDictionary *manualBinding=@{@"kind":@"github",@"repo":@"fork/repo"};
  Expect(LCUpdaterBindingIsAuto(autoBinding) && !LCUpdaterBindingIsAuto(manualBinding),@"auto marker genuine bool");
  Expect(!LCUpdaterBindingIsAuto(@{@"auto":@1}),@"auto marker @1 is manual");
  Expect(LCUpdaterAutoBindingDecisionFor(autoBinding,nil,@"com.example.app",@"gh:official/repo",NO)==LCUpdaterAutoBindingDecisionRepoint,@"auto binding repoints to official");
  Expect(LCUpdaterAutoBindingDecisionFor(autoBinding,nil,@"com.example.app",@"gh:fork/repo",NO)==LCUpdaterAutoBindingDecisionNone,@"auto binding same repo no-op");
  Expect(LCUpdaterAutoBindingDecisionFor(manualBinding,nil,@"com.example.app",@"gh:official/repo",NO)==LCUpdaterAutoBindingDecisionNone,@"manual binding never repointed");
  Expect(LCUpdaterAutoBindingDecisionFor(nil,nil,@"com.example.app",@"gh:owner/repo",YES)==LCUpdaterAutoBindingDecisionNone,@"tombstone blocks auto-bind");
  Expect(LCUpdaterAutoBindingDecisionFor(nil,nil,@"com.example.app",@"https://example.com/apps.json",NO)==LCUpdaterAutoBindingDecisionCreate,@"json declared nil auto-binds");
  Expect(LCUpdaterAutoBindingDecisionFor(nil,@"com.declared.other",@"com.example.app",@"https://example.com/apps.json",NO)==LCUpdaterAutoBindingDecisionCreate,@"json declared mismatch auto-binds");
  // Declared-match proven install: no create (no lock-in),
  // but a stale auto binding repoints to the proven source;
  // manual and same-source stay untouched.
  Expect(LCUpdaterAutoBindingDecisionFor(autoBinding,@"com.example.app",@"com.example.app",@"gh:official/repo",NO)==LCUpdaterAutoBindingDecisionRepoint,@"declared match repoints stale auto");
  Expect(LCUpdaterAutoBindingDecisionFor(autoBinding,@"com.example.app",@"com.example.app",@"gh:fork/repo",NO)==LCUpdaterAutoBindingDecisionNone,@"declared match same auto no-op");
  Expect(LCUpdaterAutoBindingDecisionFor(manualBinding,@"com.example.app",@"com.example.app",@"gh:official/repo",NO)==LCUpdaterAutoBindingDecisionNone,@"declared match manual untouched");
  NSDictionary *jsonAuto=@{@"kind":@"json",@"url":@"https://example.com/apps.json",@"appName":@"App",@"auto":@YES,@"boundAt":@(now)};
  Expect([LCUpdaterBindingSourceKey(jsonAuto) isEqualToString:@"https://example.com/apps.json"],@"json binding source key");
  Expect([LCUpdaterBindingSourceKey(autoBinding) isEqualToString:@"gh:fork/repo"],@"github binding source key");
  Expect(LCUpdaterAutoBindingDecisionFor(jsonAuto,nil,@"com.example.app",@"https://example.com/apps.json",NO)==LCUpdaterAutoBindingDecisionNone,@"json auto same source no-op");
  Expect(LCUpdaterAutoBindingDecisionFor(jsonAuto,nil,@"com.example.app",@"gh:official/repo",NO)==LCUpdaterAutoBindingDecisionRepoint,@"json auto repoints to github");
  Expect(LCUpdaterAutoBindingDecisionFor(autoBinding,nil,@"com.example.app",@"https://example.com/apps.json",NO)==LCUpdaterAutoBindingDecisionRepoint,@"github auto repoints to json");
  // Attribution ranking: stale auto loses to a newer alias,
  // fresh auto and manual win, legacy auto (no boundAt)
  // loses to any timed alias.
  Expect(LCUpdaterAttributionPrefersAlias(autoBinding,@"gh:official/repo",now+100),@"legacy auto loses to newer alias");
  NSDictionary *freshAuto=@{@"kind":@"github",@"repo":@"fork/repo",@"auto":@YES,@"boundAt":@(now+200)};
  Expect(!LCUpdaterAttributionPrefersAlias(freshAuto,@"gh:official/repo",now+100),@"fresh auto beats older alias");
  Expect(LCUpdaterAttributionPrefersAlias(freshAuto,@"gh:official/repo",now+300),@"newer alias beats auto");
  Expect(!LCUpdaterAttributionPrefersAlias(manualBinding,@"gh:official/repo",now+300),@"manual beats alias");
  Expect(!LCUpdaterAttributionPrefersAlias(freshAuto,@"gh:fork/repo",now+300),@"same-source alias no preference");
  Expect(LCUpdaterAttributionPrefersAlias(nil,@"gh:official/repo",now),@"no binding alias stands");
  Expect(!LCUpdaterAttributionPrefersAlias(nil,nil,now),@"no alias no preference");
  // Unlink stickiness: every alias source is listed for
  // tombstoning, so blocking the newest cannot revive an
  // older source; manual Link clearing one source leaves
  // the other tombstone standing.
  NSArray<NSString *> *allSources=LCUpdaterReleaseAliasDictionarySourceKeys(forkThenOfficial,@"com.example.app",now+200);
  Expect(allSources.count==2 && [allSources containsObject:@"gh:fork/repo"] && [allSources containsObject:@"gh:official/repo"],@"all alias sources listed");
  NSDictionary *allTombstones=nil;
  for (NSString *src in allSources) {
    allTombstones=LCUpdaterReleaseAliasTombstonesRecording(allTombstones,@"com.example.app",src,now+200);
  }
  Expect(LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(forkThenOfficial,allTombstones,@"com.example.app",now+200)==nil,@"unlink all alias sources sticky");
  NSDictionary *oneCleared=LCUpdaterReleaseAliasTombstonesClearing(allTombstones,@"com.example.app",@"gh:official/repo");
  Expect(!LCUpdaterReleaseAliasTombstoneBlocks(oneCleared,@"com.example.app",@"gh:official/repo") &&
         LCUpdaterReleaseAliasTombstoneBlocks(oneCleared,@"com.example.app",@"gh:fork/repo"),@"manual link clears only linked tombstone");
  Expect([LCUpdaterReleaseAliasDictionaryMostRecentSourceKey(forkThenOfficial,oneCleared,@"com.example.app",now+200) isEqualToString:@"gh:official/repo"],@"linked source attributes again");
  // JSON exact-asset attribution: the listing whose asset
  // was proven-installed attributes; another listing in the
  // same JSON source (different asset) does not, and a
  // tombstone blocks it. Version-independent.
  Expect(LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(jsonAliases,nil,@"com.example.app",@"https://example.com/apps.json",@"1.2.7",nil,assetA,now)==now,@"json exact asset attributes");
  Expect(LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(jsonAliases,nil,@"com.example.app",@"https://example.com/apps.json",@"1.2.7",nil,assetB,now)==0,@"json other listing asset no attribution");
  Expect(LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(jsonAliases,nil,@"com.other.app",@"https://example.com/apps.json",@"1.2.7",nil,assetA,now)==0,@"json exact asset other bundle");
  NSDictionary *jsonTombstone=LCUpdaterReleaseAliasTombstonesRecording(nil,@"com.example.app",@"https://example.com/apps.json",now);
  Expect(LCUpdaterReleaseAliasDictionaryExactAssetRecordedAt(jsonAliases,jsonTombstone,@"com.example.app",@"https://example.com/apps.json",@"1.2.7",nil,assetA,now)==0,@"json exact asset tombstone blocks");
  NSTimeInterval recordedAt=0;
  Expect([LCUpdaterReleaseAliasDictionaryMostRecentSourceKeyWithRecordedAt(forkThenOfficial,nil,@"com.example.app",now+100,&recordedAt) isEqualToString:@"gh:official/repo"] && recordedAt==now+100,@"most recent with recordedAt");
  // Self-heal selection: newest archive per bundle wins
  // regardless of scan order; one index per bundle; ties
  // break deterministically by file name.
  NSArray<NSDictionary *> *heal=@[
    @{@"bundle":@"com.example.app",@"sourceKey":@"gh:new/repo",@"modifiedAt":@(now+300),@"fileName":@"b.ipa"},
    @{@"bundle":@"com.example.app",@"sourceKey":@"gh:old/repo",@"modifiedAt":@(now+100),@"fileName":@"a.ipa"},
    @{@"bundle":@"com.other.app",@"sourceKey":@"gh:other/repo",@"modifiedAt":@(now+50),@"fileName":@"c.ipa"},
    @{@"bundle":@"COM.EXAMPLE.APP",@"sourceKey":@"gh:mid/repo",@"modifiedAt":@(now+200),@"fileName":@"d.ipa"},
  ];
  NSArray<NSNumber *> *healIndexes=LCUpdaterSelfHealCandidateIndexes(heal);
  Expect(healIndexes.count==2 && [healIndexes containsObject:@0] && [healIndexes containsObject:@2],@"self-heal newest per bundle");
  NSArray<NSDictionary *> *healTie=@[
    @{@"bundle":@"com.example.app",@"sourceKey":@"gh:b/repo",@"modifiedAt":@(now),@"fileName":@"b.ipa"},
    @{@"bundle":@"com.example.app",@"sourceKey":@"gh:a/repo",@"modifiedAt":@(now),@"fileName":@"a.ipa"},
  ];
  Expect([LCUpdaterSelfHealCandidateIndexes(healTie) isEqualToArray:@[@1]],@"self-heal tie deterministic");
  Expect(LCUpdaterSelfHealCandidateIndexes(nil).count==0,@"self-heal nil empty");
  // Recording posts the change notification observers use to
  // refresh snapshot/badge/detail; a no-op record (no asset
  // identity) posts nothing, and clearing posts again.
  __block int aliasChanges=0;
  id observer=[[NSNotificationCenter defaultCenter]
      addObserverForName:LCUpdaterInstalledReleaseAliasDidChangeNotification
      object:nil queue:nil
      usingBlock:^(__unused NSNotification *note){ aliasChanges++; }];
  NSString *notifyAsset=@"https://github.com/owner/repo/releases/download/v3.0.0/App-notify.ipa";
  NSUInteger aliasGeneration=LCUpdaterInstalledReleaseAliasGeneration();
  LCUpdaterRecordInstalledReleaseAlias(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,notifyAsset,@"2.9.0",@"9");
  Expect(aliasChanges==1,@"alias record posts change notification");
  Expect(LCUpdaterInstalledReleaseAliasGeneration()==aliasGeneration+1,@"alias record bumps alias generation");
  Expect(LCUpdaterInstalledReleaseAliasMatches(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,notifyAsset,@"2.9.0",@"9"),@"recorded alias matches");
  LCUpdaterRecordInstalledReleaseAlias(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,nil,@"2.9.0",@"9");
  Expect(aliasChanges==1,@"no-op alias record posts nothing");
  Expect(LCUpdaterInstalledReleaseAliasGeneration()==aliasGeneration+1,@"no-op alias record keeps alias generation");
  LCUpdaterRecordInstalledReleaseAlias(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,notifyAsset,@"3.0.0",nil);
  Expect(aliasChanges==2,@"alias clear posts change notification");
  Expect(!LCUpdaterInstalledReleaseAliasMatches(@"com.example.notify",@"gh:owner/repo",@"3.0.0",nil,notifyAsset,@"2.9.0",@"9"),@"cleared alias no longer matches");
  [[NSNotificationCenter defaultCenter] removeObserver:observer];
  // JSON spelling normalization.
  NSString *jsonBase=LCUpdaterReleaseAliasNormalizedSourceKey(@"https://example.com/apps.json");
  Expect([jsonBase isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(@"http://www.example.com/apps.json/")],@"json http/www/slash spelling");
  Expect([jsonBase isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(@"https://proxy.example.net/https://example.com/apps.json")],@"json proxy spelling");
  Expect(![jsonBase isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(@"https://example.com:8443/apps.json")],@"json non-default port distinct");
  NSString *raw=LCUpdaterReleaseAliasNormalizedSourceKey(@"https://raw.githubusercontent.com/Owner/Repo/main/apps.json");
  Expect([raw isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(@"https://github.com/owner/repo/raw/refs/heads/main/apps.json")],@"raw vs github raw spelling");
  Expect([raw isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(@"https://cdn.jsdelivr.net/gh/owner/repo@main/apps.json")],@"raw vs jsdelivr spelling");
  Expect([LCUpdaterReleaseAliasNormalizedSourceKey(@"https://example.com/a%2Bb.json") isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(@"https://example.com/a+b.json")],@"json percent spelling");
  // Legacy-spelling alias record still matches; recording supersedes it.
  NSDictionary *legacySpelling=LCUpdaterReleaseAliasDictionaryRecording(nil,@"com.example.legacy",@"http://www.example.com/apps.json",@"2.0",nil,@"https://example.com/app.ipa",@"1.9",nil,now);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(legacySpelling,@"com.example.legacy",@"https://example.com/apps.json",@"2.0",nil,@"https://example.com/app.ipa",@"1.9",nil,now),@"legacy spelling alias matches normalized");
  // HasSource is GitHub-only (JSON reverse-match would claim
  // every listing); legacy gh spelling still has-source.
  NSDictionary *legacyGh=LCUpdaterReleaseAliasDictionaryRecording(nil,@"com.example.legacy",@"gh:Owner/Repo/",@"2.0",nil,@"https://example.com/app.ipa",@"1.9",nil,now);
  Expect(LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(legacyGh,nil,@"com.example.legacy",@"gh:owner/repo",now),@"legacy spelling has-source");
  NSDictionary *tomb=LCUpdaterReleaseAliasTombstonesRecording(nil,@"com.example.legacy",@"http://www.example.com/apps.json",now);
  Expect(LCUpdaterReleaseAliasTombstoneBlocks(tomb,@"com.example.legacy",@"https://example.com/apps.json"),@"legacy tombstone blocks normalized");
  Expect(!LCUpdaterReleaseAliasTombstoneBlocks(LCUpdaterReleaseAliasTombstonesClearing(tomb,@"com.example.legacy",@"https://example.com/apps.json"),@"com.example.legacy",@"http://www.example.com/apps.json"),@"clearing normalized removes legacy tombstone");
  // Exact-asset evidence ranking.
  NSDictionary *evAliases=LCUpdaterReleaseAliasDictionaryRecording(nil,@"com.example.ev",@"https://a.example.com/apps.json",@"2.0",nil,@"https://a.example.com/app.ipa",@"1.9",nil,now);
  evAliases=LCUpdaterReleaseAliasDictionaryRecording(evAliases,@"com.example.ev",@"https://b.example.com/apps.json",@"2.0",nil,@"https://b.example.com/app.ipa",@"1.9",nil,now+100);
  NSDictionary *evidence=LCUpdaterReleaseAliasDictionaryExactAssetEvidence(evAliases,nil,@"com.example.ev",@[
      @{@"sourceKey":@"https://a.example.com/apps.json",@"declaredVersion":@"2.0",@"declaredBuild":@"",@"assetKey":@"https://a.example.com/app.ipa"},
      @{@"sourceKey":@"https://b.example.com/apps.json",@"declaredVersion":@"2.0",@"declaredBuild":@"",@"assetKey":@"https://b.example.com/app.ipa"}],now+200);
  Expect([evidence[@"index"] unsignedIntegerValue]==1 && [evidence[@"recordedAt"] doubleValue]==now+100,@"exact asset evidence freshest wins");
  // Self-heal eligibility/order.
  Expect(LCUpdaterSelfHealCandidateEligible(100,200,NO,NO,NO,NO,0,NO,YES),@"self-heal archive predates marker");
  Expect(!LCUpdaterSelfHealCandidateEligible(300,200,NO,NO,NO,NO,0,NO,YES),@"self-heal archive after marker rejected");
  Expect(!LCUpdaterSelfHealCandidateEligible(100,200,NO,YES,YES,NO,150,NO,YES),@"self-heal newer auto binding not repointed back");
  Expect(!LCUpdaterSelfHealCandidateEligible(100,200,NO,YES,NO,NO,0,NO,YES),@"self-heal manual binding never crossed");
  Expect(!LCUpdaterSelfHealCandidateEligible(100,200,YES,NO,NO,NO,0,NO,YES),@"self-heal declared match no binding skipped");
  Expect(LCUpdaterSelfHealCandidateEligible(100,200,YES,YES,YES,NO,50,NO,YES),@"self-heal declared match repoints auto");
  Expect(!LCUpdaterSelfHealCandidateEligible(100,200,NO,NO,NO,NO,0,YES,YES),@"self-heal tombstone blocks");
  Expect(!LCUpdaterSelfHealCandidateEligible(100,200,NO,NO,NO,NO,0,NO,NO),@"self-heal unbindable skipped");
  NSArray *order=LCUpdaterSelfHealCandidateOrderIndexes(@[
      @{@"bundle":@"app.x",@"sourceKey":@"gh:o/a",@"modifiedAt":@100,@"fileName":@"a.ipa"},
      @{@"bundle":@"app.x",@"sourceKey":@"gh:o/b",@"modifiedAt":@200,@"fileName":@"b.ipa"},
      @{@"bundle":@"app.y",@"sourceKey":@"gh:o/c",@"modifiedAt":@150,@"fileName":@"c.ipa"}]);
  Expect(order.count==3 && [order[0] unsignedIntegerValue]==1,@"self-heal order newest first per bundle");
  // B2: declared-match proven install supersedes fork alias.
  NSDictionary *forkAlias=LCUpdaterReleaseAliasDictionaryRecording(nil,@"com.example.switch",@"gh:fork/repo",@"2.0",nil,@"https://example.com/fork.ipa",@"1.9",nil,now);
  NSDictionary *afterSwitch=LCUpdaterReleaseAliasDictionaryRecording(forkAlias,@"com.example.switch",@"gh:official/repo",@"2.0",nil,@"https://example.com/official.ipa",@"2.0",nil,now+100);
  Expect(!LCUpdaterReleaseAliasDictionaryHasSourceWithTombstones(afterSwitch,nil,@"com.example.switch",@"gh:fork/repo",now+200),@"declared-match install supersedes fork alias");
  // B4: asset URL spelling keys alike.
  Expect([LCUpdaterReleaseAliasKey(@"com.example.x",@"gh:o/r",@"2.0",nil,@"http://www.example.com/a%2Bb.ipa") isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.x",@"gh:o/r",@"2.0",nil,@"https://example.com/a+b.ipa")],@"asset spelling alias key");
  Expect([LCUpdaterReleaseAliasKey(@"com.example.x",@"gh:o/r",@"2.0",nil,@"https://proxy.example.net/https://example.com/a.ipa") isEqualToString:LCUpdaterReleaseAliasKey(@"com.example.x",@"gh:o/r",@"2.0",nil,@"https://example.com/a.ipa")],@"asset proxy spelling alias key");
  // Query/userinfo identity: hashed, never plaintext, and
  // idempotent under re-clean (stored key fields are
  // re-cleaned on every lookup/tombstone check).
  NSString *querySource=LCUpdaterReleaseAliasNormalizedSourceKey(@"https://example.com/apps.json?b=2&token=SECRET99&a=1");
  Expect(![querySource containsString:@"SECRET99"] &&
      [querySource isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(@"https://example.com/apps.json?a=1&b=2&token=SECRET99")] &&
      [querySource isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(querySource)],
      @"query hashed, sorted, idempotent");
  NSString *userinfoSource=LCUpdaterReleaseAliasNormalizedSourceKey(@"https://user:SECRET99@example.com/apps.json");
  Expect(![userinfoSource containsString:@"SECRET99"] &&
      [userinfoSource isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(userinfoSource)],
      @"userinfo hashed and idempotent");
  NSDictionary *queryAliases=LCUpdaterReleaseAliasDictionaryRecording(nil,@"com.example.q",@"https://example.com/apps.json?token=SECRET99",@"2.0",nil,@"https://example.com/app.ipa?sig=SECRET88",@"1.9",nil,now);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(queryAliases,@"com.example.q",@"https://example.com/apps.json?token=SECRET99",@"2.0",nil,@"https://example.com/app.ipa?sig=SECRET88",@"1.9",nil,now),
      @"query source+asset alias matches");
  NSDictionary *queryTomb=LCUpdaterReleaseAliasTombstonesRecording(nil,@"com.example.q",@"https://example.com/apps.json?token=SECRET99",now);
  Expect(LCUpdaterReleaseAliasTombstoneBlocks(queryTomb,@"com.example.q",@"https://example.com/apps.json?token=SECRET99") &&
      LCUpdaterReleaseAliasTombstonesClearing(queryTomb,@"com.example.q",@"https://example.com/apps.json?token=SECRET99").count==0,
      @"query tombstone blocks and clears");
  Expect([LCUpdaterReleaseAliasNormalizedSourceKey(@"https://example.com/apps.json#SECRET99") isEqualToString:jsonBase] &&
      [LCUpdaterReleaseAliasNormalizedSourceKey(@"https://www.cdn.jsdelivr.net/gh/owner/repo@main/apps.json") isEqualToString:raw] &&
      [LCUpdaterReleaseAliasNormalizedSourceKey(@"https://github.com/Owner/Repo") isEqualToString:LCUpdaterReleaseAliasNormalizedSourceKey(@"http://www.github.com/owner/repo/")],
      @"fragment dropped, www jsdelivr and bare github mirror canonical");
  // Restore: sanitizes untrusted shapes, bumps generation
  // only on an actual change.
  NSUInteger restoreGeneration=LCUpdaterInstalledReleaseAliasGeneration();
  LCUpdaterRestoreInstalledReleaseAliasStore(@"LCAppUpdaterInstalledReleaseAliases", @{@42:@"junk", @"k":@{@"actualVersion":@"1.0"}});
  Expect(LCUpdaterInstalledReleaseAliasGeneration()==restoreGeneration+1,
      @"restore change bumps generation");
  LCUpdaterRestoreInstalledReleaseAliasStore(@"LCAppUpdaterInstalledReleaseAliases", @{@"k":@{@"actualVersion":@"1.0"}});
  Expect(LCUpdaterInstalledReleaseAliasGeneration()==restoreGeneration+1,
      @"restore no-op keeps generation");
  LCUpdaterRestoreInstalledReleaseAliasStore(@"LCAppUpdaterInstalledReleaseAliases", nil);
  Expect(LCUpdaterInstalledReleaseAliasGeneration()==restoreGeneration+2,
      @"restore remove bumps generation");
  LCUpdaterRestoreInstalledReleaseAliasStore(@"LCAppUpdaterInstalledReleaseAliases", nil);
  Expect(LCUpdaterInstalledReleaseAliasGeneration()==restoreGeneration+2,
      @"restore remove absent keeps generation");
  // Unknown actual build: matches only an equally unknown
  // installed build. A known installed build of the same
  // version (rollback/repack) must not be suppressed forever.
  NSDictionary *unknownBuild=LCUpdaterReleaseAliasDictionaryRecording(
      nil,@"com.example.app",@"gh:owner/repo",@"1.3.0",nil,assetA,
      @"1.2.0",nil,now);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(unknownBuild,@"com.example.app",@"gh:owner/repo",@"1.3.0",nil,assetA,@"1.2.0",nil,now),@"unknown-build alias matches unknown installed build");
  Expect(LCUpdaterReleaseAliasDictionaryMatches(unknownBuild,@"com.example.app",@"gh:owner/repo",@"1.3.0",nil,assetA,@"1.2.0",@"  ",now),@"unknown-build alias matches blank installed build");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(unknownBuild,@"com.example.app",@"gh:owner/repo",@"1.3.0",nil,assetA,@"1.2.0",@"42",now),@"unknown-build alias does not suppress known build");
  // A pre-existing no-actualBuild record (written before the
  // semantics change) resolves the same way, no migration.
  NSString *unknownKey=LCUpdaterReleaseAliasKey(@"com.example.app",@"gh:owner/repo",@"1.3.0",nil,assetA);
  NSDictionary *legacyUnknown=@{unknownKey:@{@"actualVersion":@"1.2.0",
      @"recordedAt":@(now),@"expiresAt":@(now+365*24*60*60)}};
  Expect(LCUpdaterReleaseAliasDictionaryMatches(legacyUnknown,@"com.example.app",@"gh:owner/repo",@"1.3.0",nil,assetA,@"1.2.0",nil,now) &&
      !LCUpdaterReleaseAliasDictionaryMatches(legacyUnknown,@"com.example.app",@"gh:owner/repo",@"1.3.0",nil,assetA,@"1.2.0",@"42",now),
      @"legacy no-build record matches unknown build only");
  // Re-recording with an unreadable build must not downgrade
  // a live record that knows the build for the same version.
  NSDictionary *downgraded=LCUpdaterReleaseAliasDictionaryRecording(
      aliases,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,
      @"1.1.5",nil,now+120);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(downgraded,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",@"42",now+120),@"unknown-build re-record preserves known build");
  Expect(!LCUpdaterReleaseAliasDictionaryMatches(downgraded,@"com.example.app",@"gh:owner/repo",@"1.2.7",@"7",assetA,@"1.1.5",nil,now+120),@"preserved build still fail-closed on unknown installed");
  // Sweep across build-knownness: recording the same
  // identity with a known declared build supersedes the
  // older unknown-build record, so it cannot resurrect
  // suppression after the canonical record is cleared.
  NSDictionary *knownAfterUnknown=LCUpdaterReleaseAliasDictionaryRecording(
      unknownBuild,@"com.example.app",@"gh:owner/repo",@"1.3.0",@"7",assetA,
      @"1.2.0",@"42",now+60);
  Expect(LCUpdaterReleaseAliasDictionaryMatches(knownAfterUnknown,@"com.example.app",@"gh:owner/repo",@"1.3.0",@"7",assetA,@"1.2.0",@"42",now+60) &&
      !LCUpdaterReleaseAliasDictionaryMatches(knownAfterUnknown,@"com.example.app",@"gh:owner/repo",@"1.3.0",nil,assetA,@"1.2.0",nil,now+60),
      @"known-build recording sweeps unknown-build record");
  if(failures) return 1; NSLog(@"alias tests passed"); return 0;
}}
