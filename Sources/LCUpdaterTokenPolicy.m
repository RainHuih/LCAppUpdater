// LCAppUpdater — pure token-storage decision helpers.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTokenPolicy.h"

NSString *LCUpdaterTokenTrimmedValue(id value) {
    if (![value isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [(NSString *)value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

LCUpdaterTokenWriteAction LCUpdaterTokenWriteDecision(
    BOOL keychainWriteSucceeded, BOOL allowPlaintext) {
    if (keychainWriteSucceeded) {
        return LCUpdaterTokenWriteActionKeychain;
    }
    return allowPlaintext
        ? LCUpdaterTokenWriteActionPlaintextConsented
        : LCUpdaterTokenWriteActionNeedsPlaintextConsent;
}

BOOL LCUpdaterTokenClearCacheRetryable(
        BOOL keychainDeleteSucceeded) {
    return !keychainDeleteSucceeded;
}
