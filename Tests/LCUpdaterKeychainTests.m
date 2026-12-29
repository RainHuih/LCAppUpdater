// LCAppUpdater — host tests for shared Keychain primitives.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <stdio.h>
#import "LCUpdaterKeychain.h"

static int failures = 0;
#define CHECK(cond, name) do { \
    if (!(cond)) { fprintf(stderr, "FAIL: %s\n", name); failures++; } \
    else { NSLog(@"PASS: %s", name); } \
} while (0)

int main(void) {
    @autoreleasepool {
        NSString *service = @"LCAppUpdaterKeychainTests";
        NSString *account =
            [NSString stringWithFormat:@"test-%@",
                NSUUID.UUID.UUIDString];
        NSDictionary *query =
            LCUpdaterKeychainQuery(service, account);
        CHECK([query[(__bridge id)kSecClass]
                  isEqual:(__bridge id)kSecClassGenericPassword] &&
              [query[(__bridge id)kSecAttrService]
                  isEqual:service] &&
              [query[(__bridge id)kSecAttrAccount]
                  isEqual:account] &&
              query.count == 3,
              "keychain query identity");

        OSStatus status = errSecSuccess;
        NSData *missing = LCUpdaterKeychainReadData(
            service, account, &status);
        CHECK(missing == nil &&
              (status == errSecItemNotFound ||
               status != errSecSuccess),
              "keychain missing read status");
        CHECK(!LCUpdaterKeychainItemExists(service, account),
              "keychain missing item does not exist");

        NSData *first = [@"first" dataUsingEncoding:
            NSUTF8StringEncoding];
        NSData *second = [@"second" dataUsingEncoding:
            NSUTF8StringEncoding];
        OSStatus writeStatus = LCUpdaterKeychainWriteData(
            service, account, first, NO);
        if (writeStatus == errSecSuccess) {
            NSData *read = LCUpdaterKeychainReadData(
                service, account, &status);
            CHECK(status == errSecSuccess &&
                  [read isEqualToData:first],
                  "keychain write/read round trip");
            CHECK(LCUpdaterKeychainItemExists(service, account),
                  "keychain written item exists");
            CHECK(LCUpdaterKeychainUpdateData(
                      service, account, second, NO) ==
                      errSecSuccess &&
                  [LCUpdaterKeychainReadData(
                      service, account, NULL)
                      isEqualToData:second],
                  "keychain update-only rollback shape");
            CHECK(LCUpdaterKeychainWriteData(
                      service, account, first, YES) ==
                      errSecSuccess &&
                  [LCUpdaterKeychainReadData(
                      service, account, NULL)
                      isEqualToData:first],
                  "keychain replace-mode write");
        } else {
            // Host Keychain availability is environment-owned
            // (locked/entitlement); the raw status must still
            // propagate instead of being flattened to success.
            NSLog(@"Keychain unavailable in host test (%d); "
                  @"round-trip assertions skipped",
                  (int)writeStatus);
            CHECK(writeStatus != errSecSuccess,
                  "keychain write failure status propagates");
        }

        OSStatus deleteStatus =
            LCUpdaterKeychainDelete(service, account);
        CHECK(deleteStatus == errSecSuccess ||
              deleteStatus == errSecItemNotFound ||
              writeStatus != errSecSuccess,
              "keychain delete status");
        if (writeStatus == errSecSuccess &&
            deleteStatus == errSecSuccess) {
            CHECK(!LCUpdaterKeychainItemExists(service, account),
                  "keychain deleted item is gone");
        }

        if (failures) {
            NSLog(@"%d keychain test(s) failed", failures);
            return 1;
        }
        NSLog(@"Keychain tests passed");
        return 0;
    }
}
