// LCAppUpdater — GitHub token storage (Keychain, UserDefaults fallback).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// The token used to live in LiveContainer's UserDefaults
// (LCAppUpdaterGitHubToken). It now lives in the Keychain as a generic
// password (service "LCAppUpdater", account "GitHubToken",
// AfterFirstUnlockThisDeviceOnly so background checks work after the
// first unlock and the token never leaves this device via backup).
//
// Migration is lazy, on first read: a legacy UserDefaults token is
// written to the Keychain and the defaults copy deleted only after
// that write succeeds. Fallback: this dylib runs inside the
// LiveContainer host process, whose keychain entitlements it does not
// control — if any Keychain operation fails (e.g.
// errSecMissingEntitlement), the token stays in / returns to
// UserDefaults exactly as before, so it is never lost and checks keep
// working; migration is retried on the next launch. When both copies
// exist and differ, the UserDefaults copy is the newer write (a
// fallback save after a failed Keychain write, or a downgrade
// re-saving there) and wins; identical copies just drop the legacy
// one. Clearing with a failing Keychain delete leaves an empty-string
// tombstone in UserDefaults so the token cannot resurrect on the
// next launch. A transient Keychain read failure (device still
// locked) is not cached for the process lifetime: the next read
// retries.
//
// The resolved token is cached in memory after first read: callers
// include the log redactor, which runs on every log line and must not
// hit the Keychain each time.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// B09 thread contract: all functions in this header are
/// lock-guarded and safe to call from any queue.
///
/// Current token (trimmed), or nil when none is saved. Triggers the
/// one-time UserDefaults → Keychain migration described above.
NSString * _Nullable LCUpdaterGitHubTokenRead(void);

typedef NS_ENUM(NSInteger, LCUpdaterTokenWriteResult) {
    /// Saved to the Keychain (or cleared).
    LCUpdaterTokenWriteKeychain = 0,
    /// Saved to plaintext UserDefaults after explicit user consent.
    LCUpdaterTokenWritePlaintextConsented,
    /// Keychain unavailable and plaintext not consented: nothing
    /// was saved; the previous token (if any) is untouched. The
    /// caller must ask the user before retrying with consent.
    LCUpdaterTokenWriteNeedsPlaintextConsent,
    /// Clear requested but the Keychain delete failed: a
    /// tombstone keeps the token from resurrecting on read and
    /// the delete retries on the next read, but the stored
    /// copy still exists. Callers must not report a clean
    /// clear.
    LCUpdaterTokenWriteClearFailed,
};

/// Save a token (nil/empty clears both stores). Plaintext
/// UserDefaults fallback happens ONLY when allowPlaintext is YES
/// (explicit user consent in Settings); otherwise a Keychain
/// failure saves nothing and reports NeedsPlaintextConsent.
LCUpdaterTokenWriteResult LCUpdaterGitHubTokenWrite(NSString * _Nullable token,
                                                   BOOL allowPlaintext);

/// Every stored copy of the token (Keychain and UserDefaults
/// fallback, which may differ after a failed write), for
/// diagnostics exact-secret removal only. Never rendered.
NSArray<NSString *> *LCUpdaterGitHubTokenAllStoredCopies(void);

/// YES when a plaintext UserDefaults copy of the token exists because
/// the Keychain was unavailable. The settings UI surfaces this
/// explicitly — fallback storage must never be silent.
BOOL LCUpdaterGitHubTokenStoredInFallback(void);

/// Device UDID storage: Keychain only; new writes never
/// go to plaintext UserDefaults. A legacy plaintext copy
/// under LCAppUpdaterDeviceUDID /
/// LCAppUpdaterPendingDeviceUDID is migrated on first
/// read and the defaults copy is deleted only once the
/// Keychain holds the same value: a failed migration (or
/// a transient Keychain read failure) keeps the defaults
/// copy and retries on the next read, rather than
/// destroying the only copy — so a plaintext legacy copy
/// can survive until the Keychain recovers. Writes with
/// a nil/empty value clear the Keychain item and any
/// legacy copy; a clear whose Keychain delete fails
/// leaves an empty tombstone, reports cleared, and
/// retries the delete on the next read in-process. The
/// pending UDID is the not-yet-proven submit value kept
/// only to prefill the Unlock dialog.
NSString * _Nullable LCUpdaterDeviceUDIDRead(void);
void LCUpdaterDeviceUDIDWrite(NSString * _Nullable udid);
NSString * _Nullable LCUpdaterPendingDeviceUDIDRead(void);
void LCUpdaterPendingDeviceUDIDWrite(NSString * _Nullable udid);

/// Every stored copy of both UDIDs (device + pending,
/// Keychain and legacy defaults, including a copy left
/// behind a clear tombstone), for diagnostics/log
/// exact-secret removal only. Never rendered.
NSArray<NSString *> *LCUpdaterDeviceUDIDAllStoredCopies(void);

NS_ASSUME_NONNULL_END
