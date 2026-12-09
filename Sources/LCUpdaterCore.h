// LCAppUpdater — constructor, host-UI detection, and lifecycle.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns YES only when running inside LiveContainer's own host UI
/// (not a guest app and not LiveProcess). Conservative: missing LC APIs → NO.
BOOL LCUpdaterIsHostUI(void);

/// Active foreground window scene, or nil.
UIWindowScene * _Nullable LCUpdaterActiveScene(void);

/// Top-most view controller in the host's normal-level window.
UIViewController * _Nullable LCUpdaterHostTopViewController(void);

/// LiveContainer URL scheme (`livecontainer`, `livecontainer2`, …).
NSString *LCUpdaterHostURLScheme(void);

/// Whether LiveContainer can sign files right now, and why not.
/// `LCUpdaterSigningReady` means a signing selector exists and a
/// certificate + password are present.
typedef NS_ENUM(NSInteger, LCUpdaterSigningReadiness) {
    LCUpdaterSigningReady,
    LCUpdaterSigningNoAPI,          // LC exposes neither signing selector
    LCUpdaterSigningNoCertificate   // selector exists, cert or password missing
};

/// Resolves LiveContainer's file-signing selector dynamically and checks
/// signing readiness in one place (1.5.18). Current LC exposes
/// `signFilesWithURLs:completionHandler:` on LCUtils; older LC exposed
/// `signFilesWithZSignWithURLs:completionHandler:` instead — the new one
/// is tried first. Both take (NSArray<NSURL *> *, void (^)(BOOL,
/// NSError *)) and return NSProgress, so the argument layout is identical
/// and callers can use either through the same objc_msgSend cast.
/// `utils` is LCUtils, `shared` is LCSharedUtils; either may be nil.
/// On return, *outSelector is the usable selector, or NULL when none
/// exists. Also logs which selector was resolved (diagnostics).
LCUpdaterSigningReadiness LCUpdaterSigningReadinessForUtils(Class _Nullable utils, Class _Nullable shared, SEL * _Nullable outSelector);

/// App Group container path (without the `LiveContainer` suffix), or nil.
NSString * _Nullable LCUpdaterAppGroupPath(void);

/// LC home directory (`LC_HOME_PATH` / `$HOME`).
NSString *LCUpdaterHomePath(void);

@interface LCUpdaterCore : NSObject
+ (instancetype)sharedCore;
- (void)start;
- (void)refreshInBackground;
@end

NS_ASSUME_NONNULL_END
