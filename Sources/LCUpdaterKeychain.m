// LCAppUpdater — shared generic-password Keychain primitives.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterKeychain.h"

NSMutableDictionary *LCUpdaterKeychainQuery(NSString *service,
                                            NSString *account) {
    return [@{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: service,
        (__bridge id)kSecAttrAccount: account,
    } mutableCopy];
}

id LCUpdaterKeychainReadRaw(NSString *service,
                            NSString *account,
                            OSStatus *outStatus) {
    if (!service || !account) {
        if (outStatus) {
            *outStatus = errSecParam;
        }
        return nil;
    }
    NSMutableDictionary *query = LCUpdaterKeychainQuery(service, account);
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
    return CFBridgingRelease(result);
}

NSData *LCUpdaterKeychainReadData(NSString *service,
                                  NSString *account,
                                  OSStatus *outStatus) {
    id result = LCUpdaterKeychainReadRaw(service, account, outStatus);
    return [result isKindOfClass:[NSData class]] ? result : nil;
}

BOOL LCUpdaterKeychainItemExists(NSString *service,
                                 NSString *account) {
    if (!service || !account) {
        return NO;
    }
    NSMutableDictionary *query = LCUpdaterKeychainQuery(service, account);
    query[(__bridge id)kSecReturnAttributes] = @YES;
    query[(__bridge id)kSecMatchLimit] =
        (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching(
        (__bridge CFDictionaryRef)query, &result);
    if (result) {
        CFRelease(result);
    }
    return status == errSecSuccess;
}

static NSDictionary *LCUpdaterKeychainAttributes(
    NSData *data, BOOL includeAccessibility) {
    if (!includeAccessibility) {
        return @{(__bridge id)kSecValueData: data};
    }
    return @{
        (__bridge id)kSecValueData: data,
        (__bridge id)kSecAttrAccessible:
            (__bridge id)
                kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
}

OSStatus LCUpdaterKeychainUpdateData(NSString *service,
                                     NSString *account,
                                     NSData *data,
                                     BOOL includeAccessibility) {
    if (!service || !account || !data) {
        return errSecParam;
    }
    return SecItemUpdate(
        (__bridge CFDictionaryRef)
            LCUpdaterKeychainQuery(service, account),
        (__bridge CFDictionaryRef)LCUpdaterKeychainAttributes(
            data, includeAccessibility));
}

OSStatus LCUpdaterKeychainWriteData(NSString *service,
                                    NSString *account,
                                    NSData *data,
                                    BOOL replaceOnUpdateFailure) {
    if (!service || !account || !data) {
        return errSecParam;
    }
    NSDictionary *attributes =
        LCUpdaterKeychainAttributes(data, YES);
    OSStatus status = SecItemUpdate(
        (__bridge CFDictionaryRef)
            LCUpdaterKeychainQuery(service, account),
        (__bridge CFDictionaryRef)attributes);
    if (status == errSecSuccess ||
        (!replaceOnUpdateFailure &&
         status != errSecItemNotFound)) {
        return status;
    }
    if (replaceOnUpdateFailure) {
        // Preserve the sync-key recovery exactly: any failed
        // update deletes the possibly stale item before add,
        // including an item-not-found update.
        (void)LCUpdaterKeychainDelete(service, account);
    }
    NSMutableDictionary *item =
        LCUpdaterKeychainQuery(service, account);
    [item addEntriesFromDictionary:attributes];
    return SecItemAdd((__bridge CFDictionaryRef)item, NULL);
}

OSStatus LCUpdaterKeychainDelete(NSString *service,
                                 NSString *account) {
    if (!service || !account) {
        return errSecParam;
    }
    return SecItemDelete(
        (__bridge CFDictionaryRef)
            LCUpdaterKeychainQuery(service, account));
}
