// LCAppUpdater — injected key/value storage for preferences and archive index.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// B09 thread contract: implementations must be safe to call
/// from any queue (the NSUserDefaults adapter is). Individual
/// calls are atomic; read-modify-write sequences are NOT — a
/// caller doing load-then-save must serialize itself.
/// A-07: writes accept property-list values only (NSString /
/// NSNumber / NSDate / NSData / NSArray / NSDictionary with
/// string keys, nested); anything else is dropped, never
/// stored. Reads are untyped at this layer — callers must use
/// the LCUpdaterTyped*/LCUpdaterStorage* helpers below.
@protocol LCUpdaterPreferenceStorage <NSObject>
- (nullable id)objectForKey:(NSString *)key;
- (void)setObject:(nullable id)value forKey:(NSString *)key;
- (void)removeObjectForKey:(NSString *)key;
@end

// A07/A11: typed restore helpers — externally rewritten records
// never flow into callers as the wrong class. The value forms are
// for direct NSUserDefaults reads; the storage forms wrap them for
// injected storage. Wrong class (incl. NSNull) yields nil, never a
// coerced value: callers apply their own default/migration.
static inline NSString * _Nullable LCUpdaterTypedString(id _Nullable v) {
    return [v isKindOfClass:[NSString class]] ? v : nil;
}
static inline NSNumber * _Nullable LCUpdaterTypedNumber(id _Nullable v) {
    return [v isKindOfClass:[NSNumber class]] ? v : nil;
}
static inline NSArray * _Nullable LCUpdaterTypedArray(id _Nullable v) {
    return [v isKindOfClass:[NSArray class]] ? v : nil;
}
static inline NSDictionary * _Nullable LCUpdaterTypedDictionary(id _Nullable v) {
    return [v isKindOfClass:[NSDictionary class]] ? v : nil;
}
static inline NSDate * _Nullable LCUpdaterTypedDate(id _Nullable v) {
    return [v isKindOfClass:[NSDate class]] ? v : nil;
}
static inline NSString * _Nullable LCUpdaterStorageString(id<LCUpdaterPreferenceStorage> _Nullable s, NSString *k) {
    return LCUpdaterTypedString([s objectForKey:k]);
}
static inline NSNumber * _Nullable LCUpdaterStorageNumber(id<LCUpdaterPreferenceStorage> _Nullable s, NSString *k) {
    return LCUpdaterTypedNumber([s objectForKey:k]);
}
static inline NSArray * _Nullable LCUpdaterStorageArray(id<LCUpdaterPreferenceStorage> _Nullable s, NSString *k) {
    return LCUpdaterTypedArray([s objectForKey:k]);
}
NS_ASSUME_NONNULL_END
