// LCAppUpdater — pure token-storage decision helpers
// (Foundation only, host-testable). The Keychain/UserDefaults
// machinery stays in LCUpdaterTokenStore.m.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Trimmed token value, or nil for non-string / empty /
/// whitespace-only input (a clear, or a tombstone).
NSString * _Nullable LCUpdaterTokenTrimmedValue(id _Nullable value);

typedef NS_ENUM(NSInteger, LCUpdaterTokenWriteAction) {
    /// Keychain write succeeded: drop any plaintext copy.
    LCUpdaterTokenWriteActionKeychain = 0,
    /// Keychain failed but the user consented: save plaintext.
    LCUpdaterTokenWriteActionPlaintextConsented,
    /// Keychain failed and no consent: save nothing, ask first.
    LCUpdaterTokenWriteActionNeedsPlaintextConsent,
};

/// The plaintext-consent gate for a non-empty token write:
/// plaintext UserDefaults storage happens ONLY on explicit
/// consent; without it a Keychain failure saves nothing.
LCUpdaterTokenWriteAction LCUpdaterTokenWriteDecision(
    BOOL keychainWriteSucceeded, BOOL allowPlaintext);

/// Whether a cleared secret's cache entry must stay
/// retryable: a failed Keychain delete leaves the stored
/// copy behind a defaults tombstone, so the next read must
/// re-resolve (and retry the delete) instead of serving
/// the cached nil for the whole process lifetime. A
/// successful delete is definitive and caches normally.
BOOL LCUpdaterTokenClearCacheRetryable(
    BOOL keychainDeleteSucceeded);

NS_ASSUME_NONNULL_END
