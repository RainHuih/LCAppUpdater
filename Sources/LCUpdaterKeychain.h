// LCAppUpdater — shared generic-password Keychain primitives.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// Callers own their storage policy (UserDefaults fallback,
// tombstones, origin binding, memoization and log-redaction
// invalidation). This helper only preserves the exact SecItem
// operations those policies were built on.

#import <Foundation/Foundation.h>
#import <Security/Security.h>

NS_ASSUME_NONNULL_BEGIN

/// Base query for one generic-password item. Callers may add
/// return/match keys when they need a specialized probe.
NSMutableDictionary *LCUpdaterKeychainQuery(NSString *service,
                                            NSString *account);

/// Read item data. Returns nil for absence, failure, a missing
/// result, or a non-NSData result; outStatus always receives
/// the raw SecItemCopyMatching status when non-NULL.
NSData * _Nullable LCUpdaterKeychainReadData(NSString *service,
                                             NSString *account,
                                             OSStatus * _Nullable outStatus);

/// Raw SecItemCopyMatching result for the one caller that
/// distinguishes a malformed stored object (latch + delete)
/// from success with no result (retry). Other callers use
/// LCUpdaterKeychainReadData.
id _Nullable LCUpdaterKeychainReadRaw(NSString *service,
                                      NSString *account,
                                      OSStatus * _Nullable outStatus);

/// Whether SecItemCopyMatching with kSecReturnAttributes
/// reports the item present, without reading its secret.
BOOL LCUpdaterKeychainItemExists(NSString *service,
                                 NSString *account);

/// Update an existing item's data. When includeAccessibility
/// is YES the item is also pinned to
/// AfterFirstUnlockThisDeviceOnly, matching normal writes;
/// rollback writes pass NO so they touch data only.
OSStatus LCUpdaterKeychainUpdateData(NSString *service,
                                     NSString *account,
                                     NSData *data,
                                     BOOL includeAccessibility);

/// Write item data with AfterFirstUnlockThisDeviceOnly.
/// Normal mode adds only after errSecItemNotFound. Replace
/// mode deletes and re-adds after any update failure (the
/// sync-key cache's stale-item recovery). Returns the final
/// SecItem status.
OSStatus LCUpdaterKeychainWriteData(NSString *service,
                                    NSString *account,
                                    NSData *data,
                                    BOOL replaceOnUpdateFailure);

/// Delete an item and return the raw SecItemDelete status.
/// Callers decide whether errSecItemNotFound is success for
/// their policy.
OSStatus LCUpdaterKeychainDelete(NSString *service,
                                 NSString *account);

NS_ASSUME_NONNULL_END
