// LCAppUpdater — cloud-sync payload merge and sanitization (#35).
// Foundation only, host-testable. Entries are JSON-compatible
// dictionaries so the merged result serializes straight into the
// encrypted envelope plaintext.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Entry kinds allowed to sync. Anything else is dropped during
/// sanitization, so a hostile or future payload cannot smuggle
/// state into kinds this build does not understand.
extern NSString *const LCUpdaterSyncKindSource;
extern NSString *const LCUpdaterSyncKindRepo;
extern NSString *const LCUpdaterSyncKindTweakSource;
extern NSString *const LCUpdaterSyncKindBinding;
extern NSString *const LCUpdaterSyncKindFollow;
extern NSString *const LCUpdaterSyncKindIgnored;
extern NSString *const LCUpdaterSyncKindOrder;
extern NSString *const LCUpdaterSyncKindTranslation;
extern NSString *const LCUpdaterSyncKindUIPrefs;
extern NSString *const LCUpdaterSyncKindDisabledSources;

NSSet<NSString *> *LCUpdaterSyncAllowedKinds(void);

/// Caps applied during sanitization / merge.
extern const NSUInteger LCUpdaterSyncMaxEntries;          // 10000
extern const NSUInteger LCUpdaterSyncMaxEntryIDLength;    // 512
extern const NSUInteger LCUpdaterSyncMaxDeviceIDLength;   // 128
extern const NSUInteger LCUpdaterSyncMaxStringLength;     // 65536
extern const NSUInteger LCUpdaterSyncMaxValueDepth;       // 16
extern const NSUInteger LCUpdaterSyncMaxArrayLength;      // 10000
extern const NSUInteger LCUpdaterSyncMaxDictionaryKeys;   // 1000
/// Tombstones are kept this long so deletions propagate, then pruned.
extern const NSTimeInterval LCUpdaterSyncTombstoneRetention; // 90 days
/// Remote timestamps further than this ahead of local time are
/// clamped to now + this interval instead of winning forever.
extern const NSTimeInterval LCUpdaterSyncMaxClockSkew;    // 24 hours

extern NSString *const LCUpdaterSyncPayloadErrorDomain;

typedef NS_ENUM(NSInteger, LCUpdaterSyncPayloadError) {
    LCUpdaterSyncPayloadErrorInvalidPayload = 1,
    LCUpdaterSyncPayloadErrorTooManyEntries,
    LCUpdaterSyncPayloadErrorInvalidArgument,
};

/// Outcome of a merge or a remote-payload parse.
@interface LCUpdaterSyncMergeResult : NSObject
/// Winning entries, sorted by (kind, id). Each entry is a sanitized
/// dictionary: { kind, id, updatedAt (epoch seconds), deviceId,
/// deleted?: @YES, value? } — `value` is absent on tombstones and
/// `deleted` is absent on live entries.
@property (nonatomic, readonly) NSArray<NSDictionary<NSString *, id> *> *entries;
/// YES when at least one remote entry was clock-clamped.
@property (nonatomic, readonly) BOOL clockClamped;
@property (nonatomic, readonly) NSUInteger clampedEntryCount;
/// Epoch-second bound remote timestamps were clamped to in this
/// parse/merge (now + LCUpdaterSyncMaxClockSkew). Readback
/// verification must compare against this exact bound, not a
/// later "now", or its own clamped stamp drifts by the elapsed
/// seconds and reads as an overwrite.
@property (nonatomic, readonly) long long clockClampLimit;
/// Invalid entries dropped during sanitization (either side), plus
/// entries dropped by the LCUpdaterSyncMaxEntries cap.
@property (nonatomic, readonly) NSUInteger droppedEntryCount;
/// Expired tombstones removed after merging.
@property (nonatomic, readonly) NSUInteger prunedTombstoneCount;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Sanitizes one entry, or returns nil when it is invalid:
/// unknown kind, missing/oversized id or deviceId, invalid
/// timestamp, non-JSON value, or a value exceeding the caps.
/// Unknown top-level keys are stripped. Inside `value`, keys whose
/// normalized name contains token, udid, unlock, password, passwd,
/// secret, credential, authorization/authentication, cookie,
/// privateKey, accessKey, bearer/session/jwt markers or apiKey are
/// stripped recursively — except the translation API key, the one
/// credential the user explicitly syncs, which is canonicalized to
/// the single spelling `apiKey`. Singleton kinds (order,
/// translation, uiPrefs) are forced to their fixed ids so variants
/// dedupe. Live values must match a basic per-kind schema (for
/// example a source needs a string `url`). Tombstone values are
/// removed. Timestamps are normalized to integer epoch seconds.
NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncSanitizedEntry(
    NSDictionary<NSString *, id> *_Nullable entry);

/// Last-writer-wins merge of local and remote entry arrays.
/// Both sides are sanitized; remote entries stamped more than
/// LCUpdaterSyncMaxClockSkew ahead of `now` are clamped to
/// now + LCUpdaterSyncMaxClockSkew and flagged in the result.
/// The winner per (kind, id) is the entry with the greatest
/// updatedAt; same-second ties go to a tombstone over a live
/// entry, then to the greater deviceId, then by the
/// greater canonical JSON, so both devices converge regardless of
/// merge order. Tombstones compete like live entries; expired
/// tombstones (older than LCUpdaterSyncTombstoneRetention) are
/// pruned only after winning, so an expired tombstone in the same
/// merge cannot resurrect an older live entry.
/// Stamp for a locally changed entry at collect time.
/// `deferChanged` (re-enabling after sync was off) stamps
/// just past the last synced stamp — for a resurrected
/// entry (meta record deleted, value live again) too, so
/// it cannot clobber another device's intervening edit by
/// being stamped "now". Without deferral, an edit stamps
/// now, but always beats the last synced stamp.
long long LCUpdaterSyncCollectStamp(
    NSDictionary<NSString *, id> *_Nullable metaRecord,
    BOOL deferChanged, long long now);

/// Cap a collect-time stamp at now + LCUpdaterSyncMaxClockSkew.
/// Every stamp collect emits (unchanged carried stamp,
/// just-past-carried +1, deferral, re-stamp) goes through
/// this: a meta record stamped far in the future (skewed
/// peer, clamped remote stamp re-collected) must not keep
/// ratcheting +1 per edit and win every merge forever.
long long LCUpdaterSyncCappedCollectStamp(long long stamp,
                                          long long now);

LCUpdaterSyncMergeResult *LCUpdaterSyncMergeEntries(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable localEntries,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable remoteEntries, NSDate *now);

/// YES when two entry arrays hold the same sanitized entries,
/// regardless of order. Used to verify a pushed copy by reading
/// it back: a mismatch means another device overwrote it.
BOOL LCUpdaterSyncEntriesEqual(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable lhs,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable rhs);

/// As above, except timestamps beyond `clampLimit` (a merge
/// result's clockClampLimit) are clamped to it on both sides
/// before comparing.
/// A readback of a copy this device just pushed parses remote
/// entries through that clamp, so a future-stamped entry it wrote
/// itself reads back with a smaller stamp; that stamp-only
/// difference is not an overwrite. Any other difference (value,
/// deleted state, device, or a missing/extra entry) still counts,
/// including one carried by a clock-clamped entry, so a concurrent
/// overwrite cannot hide behind the clamp.
BOOL LCUpdaterSyncEntriesEqualWithClockClampLimit(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable lhs,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable rhs,
    long long clampLimit);

/// How many genuinely locally edited entries lost the merge:
/// entries in `localEntries` whose key ("kind\\nid") is in
/// `genuineKeys` and whose value/deleted state differs from the
/// merged winner (or which vanished from `mergedEntries`).
/// Entries the user did not edit since the last sync are not
/// counted, so normal remote updates never look like conflicts.
NSUInteger LCUpdaterSyncConflictLossCount(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable localEntries,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable mergedEntries,
    NSSet<NSString *> *_Nullable genuineKeys);

/// Builds the plaintext payload dictionary to encrypt:
/// { v: 1, deviceId, updatedAt (epoch seconds), entries: [...] }.
/// Entries are sanitized, deduplicated by the merge rules and
/// expired tombstones pruned relative to `updatedAt`.
/// Returns nil for an invalid deviceId or timestamp.
NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncPayloadDictionary(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable entries, NSString *deviceId,
    NSDate *updatedAt);

/// Parses a decrypted remote payload dictionary. Entries are
/// treated as remote: sanitized, clock-clamped against `now`,
/// deduplicated and pruned. Returns nil with an error for a
/// structurally invalid payload or one over the entry cap;
/// individually invalid entries are dropped and counted instead.
LCUpdaterSyncMergeResult *_Nullable LCUpdaterSyncParsePayloadDictionary(
    NSDictionary<NSString *, id> *_Nullable payload, NSDate *now,
    NSError *_Nullable *_Nullable error);

NS_ASSUME_NONNULL_END
