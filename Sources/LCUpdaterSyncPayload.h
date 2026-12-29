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
extern const NSTimeInterval LCUpdaterSyncTombstoneRetention; // 365 days
/// Remote timestamps further than this ahead of local time are
/// clamped to now + this interval instead of winning forever.
extern const NSTimeInterval LCUpdaterSyncMaxClockSkew;    // 1 hour

extern NSString *const LCUpdaterSyncPayloadErrorDomain;

typedef NS_ENUM(NSInteger, LCUpdaterSyncPayloadError) {
    LCUpdaterSyncPayloadErrorInvalidPayload = 1,
    LCUpdaterSyncPayloadErrorTooManyEntries,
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
/// entries dropped by the LCUpdaterSyncMaxEntries cap. The split
/// below matters: a dropped remote entry must fail closed (pushing
/// the merge would delete it from the cloud copy), while a dropped
/// local-only entry can be quarantined on this device.
@property (nonatomic, readonly) NSUInteger droppedEntryCount;
@property (nonatomic, readonly) NSUInteger droppedLocalEntryCount;
@property (nonatomic, readonly) NSUInteger droppedRemoteEntryCount;
/// Entries trimmed by the LCUpdaterSyncMaxEntries cap after the
/// merge (side is no longer attributable).
@property (nonatomic, readonly) NSUInteger droppedOverCapEntryCount;
/// Sanitized "kind/id" descriptors of dropped entries, at most
/// eight per side, for user-facing messages and logs. Kinds that
/// are not allowed report as "unknown"; ids are control-stripped
/// and truncated, so a hostile payload cannot inject text.
@property (nonatomic, readonly) NSArray<NSString *> *droppedLocalDescriptors;
@property (nonatomic, readonly) NSArray<NSString *> *droppedRemoteDescriptors;
/// Exact "kind\nid" keys of dropped local entries (only when both
/// were readable strings), for overlap checks against the remote
/// copy and the meta store before quarantining.
@property (nonatomic, readonly) NSArray<NSString *> *droppedLocalKeys;
/// Dropped local entries whose kind/id were not readable, so
/// non-overlap with the cloud copy cannot be proven.
@property (nonatomic, readonly) NSUInteger droppedLocalUnreadableCount;
/// Canonical JSON of {"v": originalValue} for dropped local
/// entries, keyed by the same "kind\nid" keys as
/// droppedLocalKeys, captured at merge time. Quarantine hashes
/// must come from the value that was actually dropped: hashing
/// a later recollect instead would quarantine whatever the
/// entry was edited to during the round-trip (a valid edit
/// would then defer silently). Memory only — hash it, never
/// persist or log it. Absent when the original value was not
/// JSON-serializable or exceeded the size cap; such an entry
/// is not quarantined and warns again next round.
@property (nonatomic, readonly)
    NSDictionary<NSString *, NSString *> *droppedLocalValueCanonicalJSONs;
/// Expired tombstones removed after merging.
@property (nonatomic, readonly) NSUInteger prunedTombstoneCount;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Test-only: preset over file-static LCSanitizedEntryInternal; cannot move without exposing it.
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

/// Config-backup sanitizer for the tweak-source registry
/// (path -> source dictionary), shared by backup export and
/// restore: sensitive keys / bare credentials stripped,
/// credential-bearing URLs, schema violations and unsafe
/// registry paths dropped whole (counted in `droppedCount`
/// when non-NULL). Ordinary source URLs pass unchanged.
NSDictionary<NSString *, id> *LCUpdaterSanitizedTweakSources(
    id _Nullable raw, NSUInteger *_Nullable droppedCount);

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

/// YES when a pending translation purge has landed (or been
/// superseded) in a pushed merge: the translation entry is
/// absent or a tombstone, a live entry stamped after the
/// toggle (re-added after the purge), or — when the layer
/// has been re-included — a live entry stamped in the same
/// second as the toggle, which is the re-inclusion itself.
/// A live same-second entry while still excluded means the
/// merge collected before the toggle and pushed the keys
/// back; the purge stays pending for the follow-up round,
/// whose recorded purge tombstone wins the same-second tie.
BOOL LCUpdaterSyncPurgeLanded(BOOL translationIncluded,
                              BOOL hasTranslationEntry,
                              BOOL entryDeleted, long long entryStamp,
                              long long purgeAt);

/// Stamp for the translation-purge tombstone: the fixed
/// toggle-time stamp, capped like every other collect stamp.
/// The stored toggle stamp bypassed the cap, so a device whose
/// clock was far ahead at toggle-off (or a tampered defaults
/// value) emitted a far-future tombstone that deleted keys
/// re-added at real times and never cleared as landed.
long long LCUpdaterSyncPurgeStamp(long long purgeAt, long long now);

/// YES when a recollected order value is what applying the
/// merged order legitimately produces: per list, the ids both
/// sides name keep their relative order, while ids may drop
/// out (the merged order names a tombstoned/absent entry apply
/// cannot place) and extra ids may appear (preserved local
/// items apply appends). That recollected order is the local
/// truth and must converge-push, not read as an apply mismatch
/// deferring to the cloud order forever. A reordering of the
/// common ids, an id moving between the json/repos lists
/// (cross-field total-set check), or a malformed list, is
/// not convergent.
BOOL LCUpdaterSyncOrderRecollectConverges(
    NSDictionary<NSString *, id> *_Nullable mergedValue,
    NSDictionary<NSString *, id> *_Nullable recollectedValue);

/// Order value with the given ids removed from the json /
/// repos lists (other fields preserved). Used to compare
/// merged vs recollected orders modulo quarantined entries:
/// a quarantined source/repo is preserved locally and apply
/// appends it, so its id appearing/moving in the recollected
/// order must not converge-push an order naming an entry
/// that cannot sync, ping-ponging with devices that drop it.
NSDictionary<NSString *, id> *LCUpdaterSyncOrderValueRemovingIDs(
    NSDictionary<NSString *, id> *_Nullable value,
    NSSet<NSString *> *_Nullable jsonIDs,
    NSSet<NSString *> *_Nullable repoIDs);

/// Bool from a defaults/meta value of untrusted type: only
/// NSNumber and NSString answer boolValue safely (an NSArray
/// or NSDictionary stored under the key would crash on it);
/// anything else, including nil, yields `fallback`.
BOOL LCUpdaterSyncSafeBoolValue(id _Nullable value, BOOL fallback);

/// YES when `candidate` should survive over `existing` for two
/// spellings of one canonical JSON source, by survivor rank:
/// direct https > proxy https > direct http > proxy http.
/// Collecting duplicates never syncs the weaker transport
/// just because it was stored first; a proxy spelling ranks
/// below the direct spelling of its scheme but an https
/// proxy still beats a direct http spelling.
BOOL LCUpdaterSyncHTTPSURLReplacesHTTP(NSString *_Nullable existing,
                                       NSString *_Nullable candidate);

/// YES when a freshly collected entry that differs from the
/// merged snapshot must be re-stamped before the final merge
/// (to MAX(now, snapshot + 1), capped, by the caller): under
/// deferUnseen/deferChanged its deferral stamp (epoch 1 /
/// last-synced+1) is for pre-existing local state, not for an
/// edit made during the round-trip. `changedFromBaseline`
/// distinguishes the two: the fresh entry must also differ
/// from the initial collect that fed the merge. A fresh entry
/// identical to that baseline but different from the merged
/// snapshot already lost the initial merge to the cloud copy;
/// restamping it would crown the loser and push the stale
/// local value back over the intervening cloud edit.
BOOL LCUpdaterSyncFreshEntryNeedsRestamp(BOOL differs,
                                         BOOL hasSnapshot,
                                         BOOL deferring,
                                         BOOL changedFromBaseline,
                                         long long entryStamp,
                                         long long snapshotStamp);

/// HTTP status the engine may act on: a transport error or an
/// oversized (cancelled) body voids the response, so the
/// status reads 0 even when response headers carried a 200 —
/// callers checking status == 200 must not parse a truncated
/// body as a complete copy.
NSInteger LCUpdaterSyncHTTPStatusForDelegate(NSInteger status,
                                             BOOL hasError,
                                             BOOL tooLarge);

LCUpdaterSyncMergeResult *LCUpdaterSyncMergeEntries(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable localEntries,
    NSArray<NSDictionary<NSString *, id> *> *_Nullable remoteEntries, NSDate *now);

/// A copy of a parse result with clock-clamped stamps frozen
/// at the bound first recorded in `metaRecords` (the engine's
/// meta store: "kind\\nid" -> {t, h, del?}). Re-clamping a
/// skewed peer's far-future stamp to a moving now+skew bound
/// every round, while the equality check skipped pushing the
/// clamped stamp back, let that entry suppress local edits
/// indefinitely: each round its bound moved ahead of the
/// edit. When the meta record for the same key carries the
/// same value hash (or the same deleted state) at an earlier
/// stamp, that stamp is the first-seen bound and the entry
/// keeps it, so a local edit stamped just past it wins.
/// Entries without a matching record keep the parse bound;
/// the next round's meta then freezes them.
LCUpdaterSyncMergeResult *LCUpdaterSyncResultByFreezingClampedStamps(
    LCUpdaterSyncMergeResult *result,
    NSDictionary<NSString *, NSDictionary<NSString *, id> *> *_Nullable
        metaRecords);

/// Test-only: preset over file-static LCEntriesEqualWithClampLimit; cannot move without exposing it.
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
/// Returns nil for an invalid deviceId or timestamp, and when
/// sanitization would drop any entry (invalid or over the cap):
/// writing the truncated set would delete those entries from
/// the cloud copy, so the write fails closed instead.
NSDictionary<NSString *, id> *_Nullable LCUpdaterSyncPayloadDictionary(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable entries, NSString *deviceId,
    NSDate *updatedAt);

/// Parses a decrypted remote payload dictionary. Entries are
/// treated as remote: sanitized, clock-clamped against `now`
/// and deduplicated. Expired tombstones are retained so they
/// can still beat a local live entry in the subsequent merge,
/// which prunes them after winning. Returns nil with an error for a
/// structurally invalid payload or one over the entry cap;
/// individually invalid entries are dropped and counted instead.
LCUpdaterSyncMergeResult *_Nullable LCUpdaterSyncParsePayloadDictionary(
    NSDictionary<NSString *, id> *_Nullable payload, NSDate *now,
    NSError *_Nullable *_Nullable error);

/// YES when a sync round may take the ETag 304 fast path: meta
/// exists, nothing local changed, and every included layer was
/// read faithfully. An incomplete collect (for example a
/// translation key bound to a previous origin) must force a full
/// fetch: 304 would certify a state this device never merged.
BOOL LCUpdaterSyncETagFastPathAllowed(BOOL metaEmpty, BOOL dirty,
                                      NSUInteger incompleteKindCount);

/// YES when an enable-form confirm field is present and matches.
/// Required even when joining an existing copy: the form cannot
/// know whether a cloud copy exists before enabling, and creating
/// one under a mistyped password locks every other device out.
BOOL LCUpdaterSyncEnableConfirmMatches(NSString *_Nullable password,
                                       NSString *_Nullable confirm);

/// Plaintext budget for one sync envelope. The Gist file must stay
/// under 1,000,000 bytes or the API truncates it on read; base64
/// ciphertext expands plaintext by 4/3, so the entries JSON is
/// budgeted well below that. There is deliberately no compression:
/// a compressed envelope would be unreadable by older builds, and
/// mixed-version devices must keep syncing the same copy.
extern const NSUInteger LCUpdaterSyncEnvelopePlaintextBudget; // 720000

/// Size report for merge entries: @{ @"totalBytes", @"overBudget",
/// @"largestKinds": @[ @{ @"kind", @"bytes", @"count" } ] } with
/// largestKinds sorted by bytes descending (kind ascending on
/// ties), at most three. Bytes are canonical-JSON lengths, the
/// same measure the envelope budget is checked against.
NSDictionary<NSString *, id> *LCUpdaterSyncEntrySizeReport(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable entries,
    NSUInteger budget);

/// Gist ids to delete after a password change/reset created a new
/// private copy: every candidate except the new copy, deduplicated
/// in candidate order. Candidates are dictionaries with an @"id"
/// string (the engine's listing shape); anything else is ignored.
/// Deleting the old copy (instead of PATCHing it) is what removes
/// the old ciphertext from Gist revision history.
NSArray<NSString *> *LCUpdaterSyncGistIdsToDeleteAfterRotation(
    NSArray<NSDictionary<NSString *, id> *> *_Nullable candidates,
    NSString *_Nullable keepGistId);

/// What the engine must do about entries dropped while
/// sanitizing a merge/parse, before anything is pushed.
typedef NS_ENUM(NSInteger, LCUpdaterSyncDroppedDecision) {
    /// Nothing dropped, or nothing that blocks the push.
    LCUpdaterSyncDroppedProceed = 0,
    /// A remote entry this build cannot read would be deleted
    /// from the cloud copy by pushing the merge: fail closed.
    LCUpdaterSyncDroppedFailRemote,
    /// The merge exceeded the entry cap: fail closed.
    LCUpdaterSyncDroppedFailOverCap,
    /// A dropped local entry overlaps the cloud copy or a live
    /// meta record (or its identity is unreadable, so
    /// non-overlap cannot be proven): fail closed, applying
    /// would overwrite it or meta would certify the remote
    /// entry over it.
    LCUpdaterSyncDroppedFailLocalOverlap,
    /// Dropped local entries provably do not overlap: push,
    /// quarantining them on this device with a warning.
    LCUpdaterSyncDroppedQuarantineLocal,
};

/// Pure dropped-entry decision, extracted from the engine so
/// the converge/reset re-read paths (which once passed a nil
/// parse and pushed the deletion of unreadable remote entries)
/// are host-testable. Counts are the parse result's plus the
/// merge result's, as the engine sums them. `droppedLocalKeys`
/// are exact "kind\nid" keys; `remoteKeys` the parsed remote
/// entry keys; `metaLiveKeys` the keys with a live (non-deleted)
/// meta record.
LCUpdaterSyncDroppedDecision LCUpdaterSyncDroppedDecisionForCounts(
    NSUInteger remoteDroppedCount, NSUInteger overCapDroppedCount,
    NSUInteger localDroppedCount, NSUInteger localUnreadableCount,
    NSArray<NSString *> *_Nullable droppedLocalKeys,
    NSSet<NSString *> *_Nullable remoteKeys,
    NSSet<NSString *> *_Nullable metaLiveKeys);

/// Pending rotation-cleanup state. A recorded marker always
/// owes the user the old-copy warning until the cleanup is
/// confirmed done, even when it cannot be acted on from here:
/// a marker naming a copy this device no longer points at
/// (account switch, crash between marker and persist, orphan
/// from a failed rotation) is Stranded — warn, never delete
/// (deleting "everything except the marker" in the wrong
/// account would remove that account's live copy). It becomes
/// actionable again if this device re-adopts the marker copy.
typedef NS_ENUM(NSInteger, LCUpdaterSyncPendingCleanupState) {
    LCUpdaterSyncPendingCleanupNone = 0,
    LCUpdaterSyncPendingCleanupRetry,
    LCUpdaterSyncPendingCleanupStranded,
    LCUpdaterSyncPendingCleanupVerifyBlocked,
};
LCUpdaterSyncPendingCleanupState LCUpdaterSyncPendingCleanupStateFor(
    NSString *_Nullable pendingCleanupGistId,
    NSString *_Nullable storedGistId, BOOL verifyFailed);
/// Test-only: pending-cleanup warning spec; production checks inline.
/// YES while the old-copy warning must stay pinned: any
/// recorded marker, actionable or stranded.
BOOL LCUpdaterSyncPendingCleanupShouldWarn(
    NSString *_Nullable pendingCleanupGistId);
/// YES when a pending rotation cleanup may delete the old
/// copies now: a marker is recorded, it names the copy this
/// device currently points at (a rotation that died before
/// persisting its new id must not delete the still-current
/// copy), and the current copy has been verified — after a
/// readback verify failure the old copy is the only verified
/// one and must stay.
BOOL LCUpdaterSyncPendingCleanupShouldRetry(
    NSString *_Nullable pendingCleanupGistId,
    NSString *_Nullable storedGistId, BOOL verifyFailed);

/// The marker is a SET of rotated-to copy ids, not a single
/// slot: a second rotation (or a failed rotation's orphan)
/// must not overwrite a stranded marker from an earlier one,
/// or that old-password copy loses its tracking and its
/// warning. Each id leaves the set only when its cleanup is
/// proven: the duplicate deletion for that copy completed, or
/// the copy itself was actually deleted (candidate-list delete
/// or a 404-proven probe). A marker stranded in another
/// account is never proven by deleting this account's copies.
/// Normalize the stored value: the legacy single NSString
/// migrates to a one-element set; arrays keep order, drop
/// non-strings/empties and dedupe. Anything else is empty.
NSArray<NSString *> *LCUpdaterSyncPendingCleanupIdsFromStoredValue(
    id _Nullable storedValue);
/// Append one id (no-op when already recorded or empty);
/// never drops existing stranded ids.
NSArray<NSString *> *LCUpdaterSyncPendingCleanupIdsByAddingId(
    NSArray<NSString *> *_Nullable pendingIds,
    NSString *_Nullable gistId);
/// Remove exactly the proven ids; unproven (stranded) ids
/// stay recorded and keep warning.
NSArray<NSString *> *LCUpdaterSyncPendingCleanupIdsByRemovingIds(
    NSArray<NSString *> *_Nullable pendingIds,
    NSSet<NSString *> *_Nullable provenIds);
/// Set state: Retry/VerifyBlocked when the stored copy is in
/// the set, Stranded when only other copies are recorded,
/// None when the set is empty.
LCUpdaterSyncPendingCleanupState LCUpdaterSyncPendingCleanupStateForIds(
    NSArray<NSString *> *_Nullable pendingIds,
    NSString *_Nullable storedGistId, BOOL verifyFailed);
BOOL LCUpdaterSyncPendingCleanupShouldWarnIds(
    NSArray<NSString *> *_Nullable pendingIds);
BOOL LCUpdaterSyncPendingCleanupShouldRetryIds(
    NSArray<NSString *> *_Nullable pendingIds,
    NSString *_Nullable storedGistId, BOOL verifyFailed);

/// YES when a translation blob names a provider this build does
/// not know, either as the selected provider or in `providers`.
/// Applying such a blob as a known provider would clear the
/// known providers' keys/models and then push the degraded blob
/// back, deleting the future provider's key/model from the cloud.
BOOL LCUpdaterSyncTranslationValueHasUnknownProvider(
    NSDictionary<NSString *, id> *_Nullable value,
    NSArray<NSString *> *_Nullable knownProviders);

/// YES when a UI-prefs blob carries an enum value this build
/// does not know (entryMode / browseLayout / browseSort).
/// Legacy spellings this build migrates are known; a future
/// spelling must be preserved, not normalized to the default
/// and pushed back over the future device's choice.
BOOL LCUpdaterSyncUIPrefsValueHasUnknownEnum(
    NSDictionary<NSString *, id> *_Nullable value);

/// `value` plus any fields of `remoteValue` whose keys are not
/// in `knownKeys` and not already present: future fields ride
/// through a local edit of a singleton blob instead of being
/// dropped by this build's collect/apply reconstruction.
NSDictionary<NSString *, id> *LCUpdaterSyncValueByPreservingUnknownFields(
    NSDictionary<NSString *, id> *_Nullable value,
    NSDictionary<NSString *, id> *_Nullable remoteValue,
    NSSet<NSString *> *_Nullable knownKeys);

/// Known-field projection of a singleton blob (translation /
/// uiPrefs), in exactly the shape collect reproduces after
/// apply: unknown top-level fields, unknown translation
/// providers and unknown per-provider fields are dropped, as
/// are empty optional values collect omits. Comparing a
/// recollected value against this projection (instead of the
/// grafted merged value) is what stops future fields from
/// reading as a permanent apply mismatch. Other kinds return
/// `value` unchanged.
NSDictionary<NSString *, id> *LCUpdaterSyncKnownFieldsValue(
    NSString *_Nullable kind,
    NSDictionary<NSString *, id> *_Nullable value,
    NSArray<NSString *> *_Nullable knownProviders);


/// YES when a stored/returned Gist id is safe to interpolate
/// into an API path: 1-64 chars of [A-Za-z0-9_-] only. A
/// crafted id (slash, dot-dot, whitespace, query) must never
/// reach request construction. Moved out of the GistSync
/// engine so the gate has host tests (route-E r2 M4).
BOOL LCUpdaterSyncGistIDValid(NSString * _Nullable gistID);

NS_ASSUME_NONNULL_END
