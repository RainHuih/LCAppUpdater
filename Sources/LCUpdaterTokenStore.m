// LCAppUpdater — GitHub token storage (Keychain, UserDefaults fallback).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTokenStore.h"
#import "LCUpdaterTokenPolicy.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterModel.h"
#import <Security/Security.h>

static NSString * const kKeychainService = @"LCAppUpdater";
static NSString * const kKeychainAccount = @"GitHubToken";

static NSMutableDictionary *LCKeychainQueryForAccount(
    NSString *account) {
    return [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kKeychainService,
        (__bridge id)kSecAttrAccount: account,
    } mutableCopy];
}

static NSMutableDictionary *LCKeychainQuery(void) {
    return LCKeychainQueryForAccount(kKeychainAccount);
}

/// Keychain token, or nil when absent/unreadable. A non-not-found
/// error is reported via outStatus so the caller can log it (status
/// only — never the token) and fall back to UserDefaults.
static NSString *LCKeychainReadToken(OSStatus *outStatus) {
    NSMutableDictionary *query = LCKeychainQuery();
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query,
                                          &result);
    if (outStatus) {
        *outStatus = status;
    }
    if (status != errSecSuccess || !result) {
        if (result) {
            CFRelease(result);
        }
        return nil;
    }
    NSData *data = CFBridgingRelease(result);
    if (![data isKindOfClass:[NSData class]]) {
        return nil;
    }
    return LCUpdaterTokenTrimmedValue([[NSString alloc] initWithData:data
                                                 encoding:NSUTF8StringEncoding]);
}

static BOOL LCKeychainWriteToken(NSString *token, OSStatus *outStatus) {
    NSData *data = [token dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible:
            (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)LCKeychainQuery(),
                                    (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = LCKeychainQuery();
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (outStatus) {
        *outStatus = status;
    }
    return status == errSecSuccess;
}

static BOOL LCKeychainDeleteToken(OSStatus *outStatus) {
    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)LCKeychainQuery());
    if (outStatus) {
        *outStatus = status;
    }
    return status == errSecSuccess || status == errSecItemNotFound;
}

static NSObject *LCTokenLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [[NSObject alloc] init];
    });
    return lock;
}

// Guarded by LCTokenLock. The cache is populated before any logging:
// LCUpdaterLog redacts by reading the token back through here, so a
// log line emitted mid-migration must see the resolved value instead
// of re-entering the migration. gCacheRetryable marks a resolution
// that failed transiently (Keychain unreadable, no fallback): the
// cached nil is served only until the next read, which re-resolves
// instead of losing the token for the whole process lifetime.
// gLoggedTransientFailure keeps that retry from logging (and, via
// the log redactor, re-entering) on every log line.
static NSString *gCachedToken;
static BOOL gCacheLoaded;
static BOOL gCacheRetryable;
static BOOL gLoggedTransientFailure;

NSString *LCUpdaterGitHubTokenRead(void) {
    NSString *logLine = nil;
    NSString *resolved = nil;
    @synchronized (LCTokenLock()) {
        if (gCacheLoaded && !gCacheRetryable) {
            return gCachedToken;
        }
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        id legacyRaw = [defaults objectForKey:LCUpdaterGitHubTokenDefaultsKey];
        NSString *legacy = LCUpdaterTokenTrimmedValue(
            [legacyRaw isKindOfClass:[NSString class]] ? legacyRaw : nil);
        // An empty/whitespace defaults value is a clear tombstone:
        // the user removed the token but the Keychain delete failed.
        BOOL tombstone = [legacyRaw isKindOfClass:[NSString class]] && !legacy;
        OSStatus readStatus = errSecSuccess;
        NSString *keychain = LCKeychainReadToken(&readStatus);
        BOOL retryable = NO;
        if (tombstone) {
            // Never resurrect a cleared token. Retry the delete;
            // keep the tombstone until it succeeds.
            OSStatus deleteStatus = errSecSuccess;
            BOOL deleted = LCKeychainDeleteToken(&deleteStatus);
            // A still-failing delete must stay retryable:
            // caching this nil as definitive pinned the
            // surviving Keychain copy for the whole process
            // and the promised next-read retry never ran.
            retryable =
                LCUpdaterTokenClearCacheRetryable(deleted);
            if (deleted) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
                            logLine = @"GitHub token: cleared Keychain copy left by an earlier failed delete";
            } else if (!gLoggedTransientFailure) {
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain delete still failing (OSStatus %d); token stays cleared",
                    (int)deleteStatus];
                gLoggedTransientFailure = YES;
            }
            resolved = nil;
        } else if (legacy && [legacy isEqualToString:keychain]) {
            // Identical copies (migration interrupted between the
            // Keychain write and the defaults delete): drop legacy.
            [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
                    resolved = keychain;
            logLine = @"GitHub token: removed legacy UserDefaults copy (Keychain copy kept)";
        } else if (legacy &&
                   readStatus != errSecSuccess &&
                   readStatus != errSecItemNotFound) {
            // Keychain read failed transiently (locked device,
            // entitlement): keychain==nil here does not mean
            // "no Keychain copy", so the legacy copy cannot be
            // judged the newer write. Migrating it back could
            // overwrite a newer Keychain token with a stale
            // downgrade-era defaults copy. Serve legacy for
            // this read only, keep it in place, and retry the
            // comparison on the next read.
            retryable = YES;
            if (!gLoggedTransientFailure) {
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain read failed (OSStatus %d); serving UserDefaults copy without migrating it",
                    (int)readStatus];
                gLoggedTransientFailure = YES;
            }
            resolved = legacy;
        } else if (legacy) {
            // No Keychain copy, or a different one. A differing
            // defaults copy is the newer write — a fallback save
            // after a failed Keychain write, or a downgrade
            // re-saving to defaults — so it wins and is (re)migrated;
            // deleting it here would silently revert the token.
            OSStatus writeStatus = errSecSuccess;
            if (LCKeychainWriteToken(legacy, &writeStatus)) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
                            logLine = keychain
                    ? @"GitHub token: UserDefaults copy was newer; migrated it to Keychain"
                    : @"GitHub token: migrated UserDefaults -> Keychain";
            } else {
                // Fallback: keep the defaults copy so the token is
                // never lost; migration retries next launch.
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain write failed (OSStatus %d); keeping UserDefaults fallback",
                    (int)writeStatus];
            }
            resolved = legacy;
        } else {
            resolved = keychain;
            if (!keychain && readStatus != errSecSuccess &&
                readStatus != errSecItemNotFound) {
                // Transient (locked device, entitlement): do not
                // cache the nil for the process lifetime.
                retryable = YES;
                if (!gLoggedTransientFailure) {
                    logLine = [NSString stringWithFormat:
                        @"GitHub token: Keychain read failed (OSStatus %d); will retry on next read",
                        (int)readStatus];
                    gLoggedTransientFailure = YES;
                }
            }
        }
        if (!retryable) {
            gLoggedTransientFailure = NO;
        }
        gCachedToken = [resolved copy];
        gCacheLoaded = YES;
        gCacheRetryable = retryable;
    }
    if (logLine) {
        LCUpdaterLog(@"%@", logLine);
    }
    return resolved;
}

LCUpdaterTokenWriteResult LCUpdaterGitHubTokenWrite(NSString *token,
                                                   BOOL allowPlaintext) {
    // Rotated/cleared token must enter (or leave) write-time
    // log redaction now, not after the cache window.
    LCUpdaterLogInvalidateExactSecrets();
    NSString *trimmed = LCUpdaterTokenTrimmedValue(token);
    NSString *logLine = nil;
    LCUpdaterTokenWriteResult result = LCUpdaterTokenWriteKeychain;
    @synchronized (LCTokenLock()) {
        NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
        if (!trimmed) {
            gCachedToken = nil;
            gCacheLoaded = YES;
            OSStatus status = errSecSuccess;
            BOOL deleted = LCKeychainDeleteToken(&status);
            // Failed delete: the tombstone below only stops
            // resurrection; the cache must stay retryable so
            // the next read retries the delete in-process
            // (the header contract), not just next launch.
            gCacheRetryable =
                LCUpdaterTokenClearCacheRetryable(deleted);
            // The write's own log line already reports a
            // failed delete; suppress the read-retry's
            // duplicate until a retry succeeds.
            gLoggedTransientFailure = !deleted;
            if (deleted) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
            } else {
                [defaults setObject:@"" forKey:LCUpdaterGitHubTokenDefaultsKey];
                result = LCUpdaterTokenWriteClearFailed;
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain delete failed (OSStatus %d); clear tombstone saved",
                    (int)status];
            }
        } else {
            OSStatus status = errSecSuccess;
            LCUpdaterTokenWriteAction action = LCUpdaterTokenWriteDecision(
                LCKeychainWriteToken(trimmed, &status), allowPlaintext);
            if (action == LCUpdaterTokenWriteActionKeychain) {
                [defaults removeObjectForKey:LCUpdaterGitHubTokenDefaultsKey];
                gCachedToken = [trimmed copy];
                gCacheLoaded = YES;
                gCacheRetryable = NO;
                gLoggedTransientFailure = NO;
            } else if (action ==
                       LCUpdaterTokenWriteActionPlaintextConsented) {
                // Explicitly consented plaintext fallback. A stale
                // Keychain copy may remain; the differing defaults
                // copy wins on the next read (see above).
                [defaults setObject:trimmed
                             forKey:LCUpdaterGitHubTokenDefaultsKey];
                gCachedToken = [trimmed copy];
                gCacheLoaded = YES;
                gCacheRetryable = NO;
                gLoggedTransientFailure = NO;
                result = LCUpdaterTokenWritePlaintextConsented;
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain write failed (OSStatus %d); saved to UserDefaults after user consent",
                    (int)status];
            } else {
                // Gate: never persist plaintext without consent,
                // and do not touch cache/previous token.
                result = LCUpdaterTokenWriteNeedsPlaintextConsent;
                logLine = [NSString stringWithFormat:
                    @"GitHub token: Keychain write failed (OSStatus %d); plaintext fallback not consented, token not saved",
                    (int)status];
            }
        }
    }
    if (logLine) {
        LCUpdaterLog(@"%@", logLine);
    }
    return result;
}


NSArray<NSString *> *LCUpdaterGitHubTokenAllStoredCopies(void) {
    // Resolve/migrate first (takes the lock itself), then read both
    // stores under the lock so a concurrent write cannot tear the set.
    NSString *resolved = LCUpdaterGitHubTokenRead();
    NSMutableSet<NSString *> *copies = [NSMutableSet set];
    @synchronized (LCTokenLock()) {
        NSString *keychain = LCKeychainReadToken(NULL);
        if (keychain.length) {
            [copies addObject:keychain];
        }
        id legacyRaw = [[NSUserDefaults standardUserDefaults]
            objectForKey:LCUpdaterGitHubTokenDefaultsKey];
        NSString *legacy = LCUpdaterTokenTrimmedValue(
            [legacyRaw isKindOfClass:[NSString class]] ? legacyRaw : nil);
        if (legacy.length) {
            [copies addObject:legacy];
        }
        if (resolved.length) {
            [copies addObject:resolved];
        }
        if (gCachedToken.length) {
            [copies addObject:gCachedToken];
        }
    }
    return [copies allObjects];
}

BOOL LCUpdaterGitHubTokenStoredInFallback(void) {
    // Trigger migration first: a legacy copy that can move to the
    // Keychain is removed by the read, so only a copy that truly
    // could not migrate (or a fallback save) remains plaintext.
    (void)LCUpdaterGitHubTokenRead();
    @synchronized (LCTokenLock()) {
        id raw = [[NSUserDefaults standardUserDefaults]
            objectForKey:LCUpdaterGitHubTokenDefaultsKey];
        return LCUpdaterTokenTrimmedValue(
            [raw isKindOfClass:[NSString class]] ? raw : nil) != nil;
    }
}

// ---------------------------------------------------------------------------
// Device UDID (Keychain only; see header). Separate lock/cache
// from the token so a UDID read never re-enters token migration.
// ---------------------------------------------------------------------------

static NSString * const kDeviceUDIDAccount = @"DeviceUDID";
static NSString * const kPendingDeviceUDIDAccount =
    @"PendingDeviceUDID";
static NSString * const kLegacyDeviceUDIDDefaultsKey =
    @"LCAppUpdaterDeviceUDID";
static NSString * const kLegacyPendingDeviceUDIDDefaultsKey =
    @"LCAppUpdaterPendingDeviceUDID";

static NSObject *LCUDIDLock(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [[NSObject alloc] init];
    });
    return lock;
}

static NSString *LCKeychainReadAccount(NSString *account,
                                       OSStatus *outStatus) {
    NSMutableDictionary *query =
        LCKeychainQueryForAccount(account);
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] =
        (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching(
        (__bridge CFDictionaryRef)query, &result);
    if (outStatus) {
        *outStatus = status;
    }
    if (status != errSecSuccess || !result) {
        if (result) {
            CFRelease(result);
        }
        return nil;
    }
    NSData *data = CFBridgingRelease(result);
    if (![data isKindOfClass:[NSData class]]) {
        return nil;
    }
    NSString *value = [[NSString alloc]
        initWithData:data encoding:NSUTF8StringEncoding];
    NSString *trimmed = [value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

static BOOL LCKeychainWriteAccount(NSString *account,
                                   NSString *value,
                                   OSStatus *outStatus) {
    if (!value.length) {
        OSStatus status = SecItemDelete(
            (__bridge CFDictionaryRef)
                LCKeychainQueryForAccount(account));
        if (outStatus) {
            *outStatus = status;
        }
        return status == errSecSuccess ||
            status == errSecItemNotFound;
    }
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData:
            [value dataUsingEncoding:NSUTF8StringEncoding],
        (__bridge id)kSecAttrAccessible:
            (__bridge id)
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    OSStatus status = SecItemUpdate(
        (__bridge CFDictionaryRef)
            LCKeychainQueryForAccount(account),
        (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item =
            LCKeychainQueryForAccount(account);
        [item addEntriesFromDictionary:attributes];
        status = SecItemAdd(
            (__bridge CFDictionaryRef)item, NULL);
    }
    if (outStatus) {
        *outStatus = status;
    }
    return status == errSecSuccess;
}

// Guarded by LCUDIDLock. g*Retryable marks a resolution that
// failed transiently (Keychain unreadable, or a legacy copy
// that could not migrate yet): the cached value serves this
// read, but the next read re-resolves instead of pinning a
// nil/stale value for the whole process lifetime.
static __strong NSString *gCachedDeviceUDID;
static BOOL gDeviceUDIDLoaded;
static BOOL gDeviceUDIDRetryable;
static __strong NSString *gCachedPendingDeviceUDID;
static BOOL gPendingDeviceUDIDLoaded;
static BOOL gPendingDeviceUDIDRetryable;
// Log-once guards for retryable UDID failures, mirroring
// the token's gLoggedTransientFailure: a retryable read
// re-resolves on every call (source fetch calls it often),
// and an unguarded log per call flooded the 256KB log and
// rotated real diagnostics away. Reset on a clean resolve.
static BOOL gDeviceUDIDLoggedFailure;
static BOOL gPendingDeviceUDIDLoggedFailure;

static NSString *LCUDIDRead(NSString *account,
                            NSString *legacyKey,
                            __strong NSString **cache,
                            BOOL *loaded,
                            BOOL *retryable,
                            BOOL *loggedFailure) {
    @synchronized (LCUDIDLock()) {
        if (*loaded && !*retryable) {
            return *cache;
        }
        NSUserDefaults *defaults =
            [NSUserDefaults standardUserDefaults];
        id legacyRaw = [defaults objectForKey:legacyKey];
        NSString *legacy = nil;
        if ([legacyRaw isKindOfClass:[NSString class]]) {
            legacy = [(NSString *)legacyRaw
                stringByTrimmingCharactersInSet:
                    [NSCharacterSet
                        whitespaceAndNewlineCharacterSet]];
            if (!legacy.length) {
                legacy = nil;
            }
        }
        // An empty/whitespace defaults value is a clear
        // tombstone: the user cleared the UDID but the
        // Keychain delete failed (see LCUDIDWrite).
        BOOL tombstone =
            [legacyRaw isKindOfClass:[NSString class]] && !legacy;
        OSStatus readStatus = errSecSuccess;
        NSString *keychain =
            LCKeychainReadAccount(account, &readStatus);
        BOOL readFailed = readStatus != errSecSuccess &&
            readStatus != errSecItemNotFound;
        NSString *resolved = nil;
        BOOL retry = NO;
        if (tombstone) {
            // Never resurrect a cleared UDID. Retry the
            // delete; keep the tombstone until it succeeds.
            OSStatus deleteStatus = errSecSuccess;
            BOOL deleted = LCKeychainWriteAccount(
                account, nil, &deleteStatus);
            retry = LCUpdaterTokenClearCacheRetryable(deleted);
            if (deleted) {
                [defaults removeObjectForKey:legacyKey];
            } else if (!*loggedFailure) {
                *loggedFailure = YES;
                LCUpdaterLog(
                    @"Device UDID: Keychain delete still "
                    @"failing (OSStatus %d); UDID stays cleared",
                    (int)deleteStatus);
            }
            resolved = nil;
        } else if (legacy) {
            // A defaults copy is the newer write (a legacy
            // save, or a migration that never landed), so it
            // wins over any differing Keychain copy AND is
            // what this process caches: resolving to the
            // Keychain value while writing legacy over it
            // flipped the UDID on the next launch. Migrate,
            // and only delete the plaintext copy once the
            // Keychain holds the same value — deleting it
            // after a failed write (or a transient read
            // failure) destroyed the only copy.
            resolved = legacy;
            if ([legacy isEqualToString:keychain]) {
                [defaults removeObjectForKey:legacyKey];
            } else if (readFailed) {
                // Keychain state unknown: do not write over
                // a copy we could not read, do not delete
                // legacy; retry on the next read.
                retry = YES;
                if (!*loggedFailure) {
                    *loggedFailure = YES;
                    LCUpdaterLog(
                        @"Device UDID: Keychain read failed "
                        @"(OSStatus %d); defaults copy kept "
                        @"for retry",
                        (int)readStatus);
                }
            } else {
                OSStatus writeStatus = errSecSuccess;
                if (LCKeychainWriteAccount(account, legacy,
                                           &writeStatus)) {
                    [defaults removeObjectForKey:legacyKey];
                } else {
                    retry = YES;
                    if (!*loggedFailure) {
                        *loggedFailure = YES;
                        LCUpdaterLog(
                            @"Device UDID: Keychain migration "
                            @"failed (OSStatus %d); defaults "
                            @"copy kept for retry",
                            (int)writeStatus);
                    }
                }
            }
        } else {
            if (legacyRaw &&
                ![legacyRaw isKindOfClass:[NSString class]]) {
                // Malformed legacy value: not a UDID, drop it.
                [defaults removeObjectForKey:legacyKey];
            }
            resolved = keychain;
            if (!keychain && readFailed) {
                // Transient failure with no legacy copy:
                // caching this nil as loaded lost the UDID
                // for the whole process. Retry next read.
                retry = YES;
                if (!*loggedFailure) {
                    *loggedFailure = YES;
                    LCUpdaterLog(
                        @"Device UDID: Keychain read failed "
                        @"(OSStatus %d); will retry on next read",
                        (int)readStatus);
                }
            }
        }
        if (!retry) {
            *loggedFailure = NO;
        }
        *cache = [resolved copy];
        *loaded = YES;
        *retryable = retry;
        return *cache;
    }
}

static void LCUDIDWrite(NSString *account,
                        NSString *legacyKey,
                        NSString *value,
                        __strong NSString **cache,
                        BOOL *loaded,
                        BOOL *retryable,
                        BOOL *loggedFailure) {
    LCUpdaterLogInvalidateExactSecrets();
    NSString *trimmed = [value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) {
        trimmed = nil;
    }
    @synchronized (LCUDIDLock()) {
        OSStatus writeStatus = errSecSuccess;
        BOOL written = LCKeychainWriteAccount(account, trimmed,
                                              &writeStatus);
        NSUserDefaults *defaults =
            [NSUserDefaults standardUserDefaults];
        if (written) {
            [defaults removeObjectForKey:legacyKey];
        } else if (!trimmed) {
            // Clear whose Keychain delete failed: leave an
            // empty tombstone so the old UDID is not
            // resurrected next launch (LCUDIDRead retries
            // the delete and keeps reporting cleared).
            [defaults setObject:@"" forKey:legacyKey];
            // The read-retry's duplicate stays suppressed
            // until a retry succeeds.
            *loggedFailure = YES;
            LCUpdaterLog(
                @"Device UDID: Keychain delete failed "
                @"(OSStatus %d); clear tombstone saved",
                (int)writeStatus);
        } else {
            // No plaintext fallback, ever. The in-memory
            // cache still serves this process; the next
            // launch re-asks (re-enterable) instead of
            // reading a UDID out of a defaults backup. Drop
            // any stale legacy copy so it cannot win over
            // the Keychain copy on the next launch.
            [defaults removeObjectForKey:legacyKey];
            LCUpdaterLog(
                @"Device UDID: Keychain write failed "
                @"(OSStatus %d); kept for this process only, "
                @"not written to UserDefaults",
                (int)writeStatus);
        }
        *cache = [trimmed copy];
        *loaded = YES;
        // A clear whose delete failed stays retryable so
        // the next read retries the delete in-process
        // (tombstone branch above). A non-clear write
        // failure must NOT be retryable: re-resolving
        // would drop the in-memory value for the stale
        // stored copy.
        *retryable = !trimmed &&
            LCUpdaterTokenClearCacheRetryable(written);
        if (written) {
            *loggedFailure = NO;
        }
    }
}

NSString *LCUpdaterDeviceUDIDRead(void) {
    return LCUDIDRead(kDeviceUDIDAccount,
                      kLegacyDeviceUDIDDefaultsKey,
                      &gCachedDeviceUDID, &gDeviceUDIDLoaded,
                      &gDeviceUDIDRetryable,
                      &gDeviceUDIDLoggedFailure);
}

void LCUpdaterDeviceUDIDWrite(NSString *udid) {
    LCUDIDWrite(kDeviceUDIDAccount,
                kLegacyDeviceUDIDDefaultsKey, udid,
                &gCachedDeviceUDID, &gDeviceUDIDLoaded,
                &gDeviceUDIDRetryable,
                &gDeviceUDIDLoggedFailure);
}

NSString *LCUpdaterPendingDeviceUDIDRead(void) {
    return LCUDIDRead(kPendingDeviceUDIDAccount,
                      kLegacyPendingDeviceUDIDDefaultsKey,
                      &gCachedPendingDeviceUDID,
                      &gPendingDeviceUDIDLoaded,
                      &gPendingDeviceUDIDRetryable,
                      &gPendingDeviceUDIDLoggedFailure);
}

void LCUpdaterPendingDeviceUDIDWrite(NSString *udid) {
    LCUDIDWrite(kPendingDeviceUDIDAccount,
                kLegacyPendingDeviceUDIDDefaultsKey, udid,
                &gCachedPendingDeviceUDID,
                &gPendingDeviceUDIDLoaded,
                &gPendingDeviceUDIDRetryable,
                &gPendingDeviceUDIDLoggedFailure);
}

NSArray<NSString *> *LCUpdaterDeviceUDIDAllStoredCopies(void) {
    // Raw stores, not the resolving reads: a clear whose
    // Keychain delete failed leaves the copy behind a
    // tombstone and the read reports nil, but diagnostics
    // exact-secret removal must still know the value.
    // Includes the pending UDID, whose Keychain copy the
    // diagnostics collector previously missed (it only
    // checked the legacy defaults keys).
    NSMutableSet<NSString *> *copies = [NSMutableSet set];
    @synchronized (LCUDIDLock()) {
        for (NSString *account in @[kDeviceUDIDAccount,
                                     kPendingDeviceUDIDAccount]) {
            NSString *keychain =
                LCKeychainReadAccount(account, NULL);
            if (keychain.length) {
                [copies addObject:keychain];
            }
        }
        NSUserDefaults *defaults =
            [NSUserDefaults standardUserDefaults];
        for (NSString *legacyKey in
                 @[kLegacyDeviceUDIDDefaultsKey,
                   kLegacyPendingDeviceUDIDDefaultsKey]) {
            id raw = [defaults objectForKey:legacyKey];
            if ([raw isKindOfClass:[NSString class]]) {
                NSString *trimmed = [(NSString *)raw
                    stringByTrimmingCharactersInSet:
                        [NSCharacterSet
                            whitespaceAndNewlineCharacterSet]];
                if (trimmed.length) {
                    [copies addObject:trimmed];
                }
            }
        }
        if (gCachedDeviceUDID.length) {
            [copies addObject:gCachedDeviceUDID];
        }
        if (gCachedPendingDeviceUDID.length) {
            [copies addObject:gCachedPendingDeviceUDID];
        }
    }
    return [copies allObjects];
}
