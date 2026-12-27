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

@interface LCUpdaterGistSync : NSObject

+ (instancetype)sharedSync;

/// YES after a successful enable (or confirm) until disable.
/// While NO, the engine performs zero network traffic: start,
/// foreground and defaults-change observers all check this first.
@property (nonatomic, readonly) BOOL enabled;
/// Sync translation settings including per-provider API keys.
/// Default YES. Persisted. Turning it off stops this device
/// sending/applying the layer AND purges it from the cloud
/// copy: the next sync round pushes a translation tombstone
/// stamped at the toggle time (capped like every collect
/// stamp), so the API keys already in the cloud copy are
/// removed, not merely stopped. Local keys are kept on this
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
