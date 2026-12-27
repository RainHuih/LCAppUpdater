// LCAppUpdater — constructor, host-UI detection, and lifecycle.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns YES only when running inside LiveContainer's own host UI
/// (not a guest app and not LiveProcess). Conservative: missing LC APIs → NO.
BOOL LCUpdaterIsHostUI(void);

/// YES when the official host tab (LCUITweakHelper,
/// LiveContainer 3.8.17+) registered successfully. The
/// Sources overlay is suppressed then; old LC keeps it.
BOOL LCUpdaterHostTabRegistered(void);

/// Select our official host tab via LCUITabSelection.
/// NO when unavailable or the user hid the tab (caller
/// falls back to presenting the manager sheet).
BOOL LCUpdaterSelectHostTab(void);

/// YES when the official host tab (LCUITweakHelper,
/// LiveContainer 3.8.17+) registered successfully. The
/// Sources overlay is suppressed then; old LC keeps it.
BOOL LCUpdaterHostTabRegistered(void);

/// Select our official host tab via LCUITabSelection.
/// NO when unavailable or the user hid the tab (caller
/// falls back to presenting the manager sheet).
BOOL LCUpdaterSelectHostTab(void);

/// Select the host Apps tab (close/install handoff from
/// our official tab). NO when unavailable.
BOOL LCUpdaterSelectHostAppsTab(void);

/// YES when the new-LC host tab API exists (helper class
/// present), regardless of registration outcome. Gates
/// new-LC-only settings rows.
BOOL LCUpdaterHostTabAPIPresent(void);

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
LCUpdaterSigningReadiness LCUpdaterSigningReadinessForUtils(Class _Nullable utils, Class _Nullable shared, SEL _Nullable * _Nullable outSelector);

/// App Group container path (without the `LiveContainer` suffix), or nil.
NSString * _Nullable LCUpdaterAppGroupPath(void);

/// LiveContainer host home directory (`LC_HOME_PATH`, falling back to
/// `NSHomeDirectory()` in the host UI) — never a guest app's container
/// and never `$HOME`. Always non-empty.
NSString *LCUpdaterHomePath(void);

@interface LCUpdaterCore : NSObject
+ (instancetype)sharedCore;
- (void)start;
- (void)refreshInBackground;
/// Re-evaluate the apps auto-check gate immediately after the
/// Settings interval changes, bypassing the 120 s foreground
/// throttle (the interval gate itself still applies).
- (void)refreshInBackgroundAfterIntervalChange;
@end

NS_ASSUME_NONNULL_END
