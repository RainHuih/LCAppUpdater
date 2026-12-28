// LCAppUpdater — cloud sync engine over a private GitHub Gist (#35).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// The synced configuration is encrypted with the user's sync
// password (LCUpdaterSyncCrypto) and stored as the single file
// lcappupdater-sync.json in a private Gist, using the saved GitHub
// token (which needs the Gist permission). Entries merge
// last-writer-wins per item (LCUpdaterSyncPayload), so two devices
// converge without a server of our own.
//
// Thread contract: every completion runs on the main queue. All
// engine work (network, PBKDF2, collect/merge/apply) runs on one
// serial queue, so operations never overlap. The readonly
// properties read UserDefaults and are safe from any queue.
//
// Message contract: every message handed to a completion (and
// lastErrorText) is an English localization key; the UI localizes
// it with LCLocalized and supplies its own fallback when the
// message is nil. Keys are plain sentences with no footer text.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN


/// Pure engine decisions, Foundation-only and host-tested via
/// Tests/LCUpdaterSyncTests.m (the engine itself needs UIKit).
/// What a pending translation purge must do with the merged
/// entries about to be pushed.
typedef NS_ENUM(NSInteger, LCUpdaterGistSyncPurgeAction) {
    /// No purge pending, or the layer is included again.
    LCUpdaterGistSyncPurgeNone = 0,
    /// Replace any pre-toggle live translation entry with the
    /// purge tombstone and push normally (no existing Gist to
    /// erase history from: the copy is being created).
    LCUpdaterGistSyncPurgeTombstoneOnly,
    /// Tombstone as above, but write to a NEW private Gist and
    /// delete the old one plus duplicates: PATCHing the old
    /// Gist would keep the pre-purge envelope, API keys
    /// included, in its revision history.
    LCUpdaterGistSyncPurgeRotateToNewGist,
    /// A live translation entry stamped after the toggle means
    /// the keys were re-added after the purge was requested;
    /// the purge is superseded and must not delete them.
    LCUpdaterGistSyncPurgeSuperseded,
};
static inline LCUpdaterGistSyncPurgeAction
LCUpdaterGistSyncPurgeActionFor(BOOL purgePending,
                                BOOL translationIncluded,
                                BOOL hasLiveTranslationEntry,
                                long long liveEntryStamp,
                                long long purgeAt,
                                BOOL hasExistingGist,
                                BOOL currentGistAlreadyPurgedCopy) {
    if (!purgePending || translationIncluded) {
        return LCUpdaterGistSyncPurgeNone;
    }
    if (hasLiveTranslationEntry && liveEntryStamp > purgeAt) {
        return LCUpdaterGistSyncPurgeSuperseded;
    }
    if (hasExistingGist && !currentGistAlreadyPurgedCopy) {
        return LCUpdaterGistSyncPurgeRotateToNewGist;
    }
    return LCUpdaterGistSyncPurgeTombstoneOnly;
}

/// Whether this device has synced before, from any surviving
/// evidence. An empty meta store alone must not read as
/// "never synced": meta can be legitimately empty (empty
/// configuration) or lost, and either way treating the device
/// as a first join defers genuine local edits to epoch 1 and
/// skips the account-change confirmation on create.
static inline BOOL LCUpdaterGistSyncHasSyncedBefore(
    BOOL hasGistId, NSUInteger metaCount, BOOL hasLastSyncDate,
    BOOL metaEstablished) {
    return hasGistId || metaCount > 0 || hasLastSyncDate ||
           metaEstablished;
}
/// Defer unseen local entries to epoch 1 only on a true first
/// join (no meta and no evidence of a previous sync).
static inline BOOL LCUpdaterGistSyncDeferUnseenForJoin(
    NSUInteger metaCount, BOOL hasSyncedBefore) {
    return metaCount == 0 && !hasSyncedBefore;
}

/// Duplicate-copy discovery is throttled: listing every Gist
/// on every sync round is wasteful, but never listing while a
/// stored id exists means duplicates (including public
/// copies) created elsewhere are never discovered at all.
static inline BOOL LCUpdaterGistSyncDuplicateCheckDue(
    double lastCheckAt, double now, double interval) {
    return lastCheckAt <= 0 || now < lastCheckAt ||
           now - lastCheckAt >= interval;
}

/// Whether disable-with-delete may delete the listed sync
/// copies. When the stored copy is not among them and cannot
/// be proven gone from this account, the token may belong to
/// a different account and the listed copies are another
/// lineage: deleting them would remove the wrong account's
/// copy while the real one survives. The same applies with
/// no stored id on a device that synced before.
static inline BOOL LCUpdaterGistSyncMayDeleteListedCopies(
    BOOL hasStoredGistId, BOOL storedGistListed,
    BOOL storedGistProvenGone, BOOL hasSyncedBefore) {
    if (storedGistListed) {
        return YES;
    }
    if (hasStoredGistId) {
        return storedGistProvenGone;
    }
    return !hasSyncedBefore;
}

/// Apply preservation: a local item survives apply unless a
/// merged entry actually produced a replacement for it
/// (covered) or a tombstone deletes it. A live entry whose
/// value apply cannot use (narrowed/malformed) must not
/// delete the local item by merely naming its key.
static inline BOOL LCUpdaterGistSyncApplyPreservesLocal(
    BOOL coveredByAppliedEntry, BOOL tombstoned) {
    return !coveredByAppliedEntry && !tombstoned;
}

/// An operation captured before the user turned sync off must
/// not push after the toggle: disable bumps the generation
/// synchronously, and in-flight rounds check it before every
/// push instead of landing after the switch went off.
static inline BOOL LCUpdaterGistSyncOperationSuperseded(
    NSUInteger capturedGeneration, NSUInteger currentGeneration) {
    return capturedGeneration != currentGeneration;
}

/// Exact sync-Gist identity from a GET /gists/:id response:
/// the id must be the one asked for, the description exact,
/// and the file set exactly the one sync file. A stored id
/// reused for an ordinary Gist (or a sync Gist with a file
/// added / description changed) is not a sync copy this
/// engine may read, PATCH or delete. Public copies match
/// only when `allowPublic` (merge-before-delete / listed
/// cleanup); adoption and writes never allow them.
static inline BOOL LCUpdaterGistSyncGistIdentityMatches(
    NSDictionary *_Nullable gist, NSString *_Nullable expectedId,
    NSString *_Nullable description, NSString *_Nullable fileName,
    BOOL allowPublic) {
    if (![gist isKindOfClass:[NSDictionary class]] ||
        !expectedId.length || !description.length ||
        !fileName.length) {
        return NO;
    }
    id gistId = gist[@"id"];
    id gistDescription = gist[@"description"];
    id files = gist[@"files"];
    id publicFlag = gist[@"public"];
    if (![gistId isKindOfClass:[NSString class]] ||
        ![gistId isEqualToString:expectedId] ||
        ![gistDescription isKindOfClass:[NSString class]] ||
        ![gistDescription isEqualToString:description] ||
        ![files isKindOfClass:[NSDictionary class]] ||
        [(NSDictionary *)files count] != 1 ||
        ![(NSDictionary *)files objectForKey:fileName] ||
        ![publicFlag isKindOfClass:[NSNumber class]]) {
        return NO;
    }
    return allowPublic || ![publicFlag boolValue];
}

/// Whether a purge-rotation copy is still proven purged for
/// a later purge: the marker must still be valid (re-opening
/// translation, or a live translation entry re-uploaded
/// after the marker's purge stamp, invalidates it — the
/// copy's revision history then holds keys again and the
/// next purge must rotate, not tombstone-PATCH).
static inline BOOL LCUpdaterGistSyncPurgeCopyStillPurged(
    BOOL markerValid, long long markerPurgeAt,
    long long liveTranslationStamp) {
    return markerValid && markerPurgeAt > 1 &&
           liveTranslationStamp <= markerPurgeAt;
}

/// Duplicate cleanup is complete only when the listing was
/// not truncated, the keep copy was listed in this account,
/// every known/expected old copy was proven gone, every
/// duplicate was merged (or already recorded merged) before
/// deletion, and no deletion failed. A known id missing
/// from the listing is unproven, never complete.
static inline BOOL LCUpdaterGistSyncCleanupComplete(
    BOOL truncated, BOOL keepListed, NSUInteger unprovenExpectedCount,
    NSUInteger unmergedDuplicateCount, NSUInteger failedDeleteCount) {
    return !truncated && keepListed &&
           unprovenExpectedCount == 0 &&
           unmergedDuplicateCount == 0 && failedDeleteCount == 0;
}

/// Whether a 404 probe proves a known sync copy is gone.
/// With other candidates listed in this account (or the
/// account proven to be the sync account), a successful
/// untruncated listing plus 404 means the copy was deleted
/// (e.g. by hand in GitHub). When no sync account id was
/// ever recorded there is nothing for the current account
/// to contradict, and the same 404 + listing is accepted:
/// requiring listed candidates unconditionally made
/// disable-delete never complete after the user deleted
/// every copy by hand on a device that never recorded its
/// account id, which is exactly the state it must
/// recognize. With a recorded account id that the token
/// does not match, 404 still proves nothing.
static inline BOOL LCUpdaterGistSyncProbe404ProvesGone(
    BOOL accountProvenSame, NSUInteger listedCandidateCount,
    BOOL listingTruncated, BOOL listingSucceeded,
    BOOL storedAccountKnown) {
    return listingSucceeded && !listingTruncated &&
           (accountProvenSame || listedCandidateCount > 0 ||
            !storedAccountKnown);
}

/// Account provenance from the stored GitHub account id and
/// the token's current account id (0 = unknown/unrecorded).
typedef NS_ENUM(NSInteger, LCUpdaterGistSyncAccountProvenance) {
    LCUpdaterGistSyncAccountUnknown = 0,
    LCUpdaterGistSyncAccountSame,
    LCUpdaterGistSyncAccountDifferent,
};
static inline LCUpdaterGistSyncAccountProvenance
LCUpdaterGistSyncAccountProvenanceFor(long long storedAccountId,
                                      long long currentAccountId) {
    if (storedAccountId <= 0 || currentAccountId <= 0) {
        return LCUpdaterGistSyncAccountUnknown;
    }
    return storedAccountId == currentAccountId
               ? LCUpdaterGistSyncAccountSame
               : LCUpdaterGistSyncAccountDifferent;
}

@interface LCUpdaterGistSync : NSObject

+ (instancetype)sharedSync;

/// YES after a successful enable (or confirm) until disable.
/// While NO, the engine performs zero network traffic: start,
/// foreground and defaults-change observers all check this first.
@property (nonatomic, readonly) BOOL enabled;
/// Sync translation settings including per-provider API keys.
/// Default YES. Persisted. Turning it off stops this device
/// sending/applying the layer AND purges it from the cloud
/// copy: the next sync round writes the merged non-translation
/// data (plus a translation tombstone stamped at the toggle
/// time, capped like every collect stamp) to a NEW private
/// Gist, verifies it, and only then deletes the old Gist and
/// every duplicate. PATCHing the old Gist would leave the
/// previous envelope — API keys included — in its revision
/// history, still decryptable with the sync password, so a
/// tombstone PATCH alone never purges anything. If the new
/// copy cannot be created or verified, the old copy and the
/// pending purge stay in place for the next round; if the old
/// copy cannot be deleted, a warning says it may still
/// contain the removed keys until it is deleted. Local keys
/// are kept on this
/// device; another device still including translation keeps
/// its local keys too and defers to the tombstone until its
/// translation settings are edited, which re-uploads them.
/// Keys re-added on another device after the toggle stamp
/// survive the purge. Turning it back on before the purge
/// lands cancels the purge. Turning a layer off also
/// captures its local baseline synchronously (a per-kind hash
/// snapshot), so an edit made while excluded is never mistaken
/// for the exclusion-time state.
@property (nonatomic, assign) BOOL includeTranslation;
/// Sync UI preferences (language, entry mode, browse layout/sort,
/// source-detail sort, archive keep count). Default NO. Persisted;
/// turning it off captures the same baseline snapshot as above.
@property (nonatomic, assign) BOOL includeUIPrefs;
/// Last successful sync (pull-merge-apply-push, enable, confirm,
/// password change or reset), or nil when never synced.
@property (nonatomic, readonly, nullable) NSDate *lastSyncDate;
/// English localization key of the last failure or warning
/// (for example a clock-clamp warning after an otherwise
/// successful sync), or nil when the last sync was clean.
@property (nonatomic, readonly, nullable) NSString *lastErrorText;
/// The private Gist holding the encrypted copy, when known.
@property (nonatomic, readonly, nullable) NSString *gistId;
/// First characters of this install's random sync device id, for
/// telling same-model devices apart in local UI only. Empty when
/// sync was never enabled here. Never a hardware identifier.
@property (nonatomic, readonly) NSString *shortDeviceId;

/// Install the foreground and defaults-change observers
/// (idempotent) and pull when enabled and the last sync is older
/// than five minutes. Foreground pulls use the same five-minute
/// gate; a defaults change debounces five seconds into a
/// pull-merge-apply-push, and only when collectable configuration
/// actually changed. No network at all while disabled.
- (void)start;

/// Turn sync on with `password`. When no cloud copy exists, one is
/// created from this device's configuration (the password must
/// satisfy LCUpdaterSyncAssessPassword) — unless this device
/// synced before, in which case creating a copy in what may be a
/// different GitHub account needs confirmation first. When a
/// cloud copy exists, the password must decrypt it (strength is
/// not re-checked for joining); nothing is applied yet — the
/// completion reports success=YES, needsConfirmation=YES and
/// counts @{@"local", @"remote", @"merged"} (live item counts,
/// plus optional @"accountChanged" / @"createNew" /
/// @"duplicateGists" flags), and
/// confirmPendingEnableWithCompletion: re-fetches, re-merges and
/// performs the merge. A wrong password fails without touching
/// local or remote data. Edits made while sync was off defer to
/// cloud edits made in the meantime.
- (void)enableWithPassword:(NSString *)password
                completion:(void (^)(BOOL success, BOOL needsConfirmation,
                                     NSDictionary *_Nullable counts,
                                     NSString *_Nullable message))completion;

/// Apply and push the merge prepared by enableWithPassword: when
/// it reported needsConfirmation. The cloud copy is re-fetched
/// and re-merged first, so a stale pending snapshot never
/// overwrites concurrent syncs. Fails when no merge is pending
/// (for example after an app restart — enable again). A
/// pending merge expires fifteen minutes after it was
/// prepared: a timer then discards it and its retained key
/// material whether or not confirm is ever tapped, and a
/// confirm after expiry fails the same way.
- (void)confirmPendingEnableWithCompletion:
    (void (^)(BOOL success, NSString *_Nullable message))completion;

/// Discard a pending first-enable merge and its retained key
/// material (the user cancelled the confirmation). A pending
/// merge also expires on its own after fifteen minutes: the
/// expiry timer clears the same state, key material included,
/// without waiting for a confirm or cancel.
- (void)cancelPendingEnable;

/// Pull, merge, apply and push now. Fails when sync is off, the
/// token is missing, or the cached key no longer opens the cloud
/// copy (the password was changed or reset on another device —
/// enable again with the new password, or reset).
- (void)syncNowWithCompletion:
    (void (^)(BOOL success, NSString *_Nullable message))completion;

/// Verify `oldPassword` against the cloud copy, then re-encrypt
/// the merged configuration under `newPassword` (fresh salt) in
/// a NEW private Gist, verify it by reading it back, persist the
/// new Gist id, and only then delete the old Gist and every
/// duplicate sync copy (public ones included). The old Gist is
/// never PATCHed: a PATCH would leave the old ciphertext in its
/// revision history, still decryptable with the old password.
/// A deletion failure is reported as a warning (the new copy is
/// already in use; the old one may still open with the old
/// password until deleted). Other devices must enable again
/// with the new password; their cached key stops working.
- (void)changePassword:(NSString *)oldPassword
           newPassword:(NSString *)newPassword
            completion:(void (^)(BOOL success,
                                 NSString *_Nullable message))completion;

/// Turn sync off on this device and forget the cached key. With
/// deleteRemote, every sync copy in the account (duplicates and
/// public copies included) is deleted too; the completion
/// then reports whether the deletion succeeded, but sync is off
/// either way and calling again with deleteRemote=YES retries the
/// deletion. Local configuration is never removed.
- (void)disableDeletingRemote:(BOOL)deleteRemote
                   completion:(void (^)(BOOL success,
                                        NSString *_Nullable message))completion;

/// Forgotten-password reset: write this device's configuration
/// under `password` to a NEW private Gist (never PATCH the old
/// one, whose revision history would keep the old ciphertext),
/// verify it by reading it back, persist the new Gist id, then
/// delete the old Gist and every duplicate sync copy; a deletion
/// failure is reported as a warning. Turns sync on. Layers this
/// device excludes or cannot read are carried over when the
/// cached key still opens the old copy; otherwise they are
/// wiped. The old cloud copy is unrecoverable afterwards; other
/// devices must enable again with the new password.
- (void)resetWithNewPassword:(NSString *)password
                  completion:(void (^)(BOOL success,
                                       NSString *_Nullable message))completion;

@end

NS_ASSUME_NONNULL_END
