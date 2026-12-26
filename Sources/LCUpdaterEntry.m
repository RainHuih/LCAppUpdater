// LCAppUpdater — entry preference, legacy cleanup, and fallback gesture.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterEntry.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterUI.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString * const LCUpdaterShowFloatingButtonDefaultsKey = @"LCAppUpdaterShowFloatingButton";

static NSString * const LCUpdaterLegacyEntryBundleIdentifier = @"com.lcappupdater.entry";
static NSString * const LCUpdaterLegacyEntryFolderName = @"LCAppUpdater.app";
static NSString * const LCUpdaterLegacyEntryDataUUID = @"LCAppUpdaterData";

static BOOL LCUpdaterIsLegacyEntryIdentifier(id value) {
    NSString *text = LCSafeString(value);
    if (text.length == 0) {
        return NO;
    }
    if ([text caseInsensitiveCompare:LCUpdaterLegacyEntryBundleIdentifier] == NSOrderedSame) {
        return YES;
    }
    if ([text caseInsensitiveCompare:LCUpdaterLegacyEntryFolderName] == NSOrderedSame) {
        return YES;
    }
    NSString *last = text.lastPathComponent;
    return last.length && [last caseInsensitiveCompare:LCUpdaterLegacyEntryFolderName] == NSOrderedSame;
}

void LCUpdaterClearLegacyFloatingButtonPreference(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults removeObjectForKey:LCUpdaterShowFloatingButtonDefaultsKey];
    [defaults removeObjectForKey:@"LCAppUpdaterFloatingPageMode"];
    [defaults removeObjectForKey:@"LCAppUpdater.pillSnapRight"];
    [defaults removeObjectForKey:@"LCAppUpdater.pillY"];
}

/// Pure read: no defaults writes on the getter path (callers on
/// hot paths poll this). Legacy/unknown stored values resolve to
/// the current default in memory; persistence is the explicit
/// migration below, run once at startup / Settings entry.
LCUpdaterEntryMode LCUpdaterEntryModeGet(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterEntryModeDefaultsKey];
    return LCUpdaterEntryModeFromStoredValue(stored);
}

void LCUpdaterEntryModeMigrateIfNeeded(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id stored = [defaults objectForKey:LCUpdaterEntryModeDefaultsKey];
    // Preserve existing-user evidence before migration
    // overwrites it: a legacy "replaceSources" mode or a
    // Replace Sources bool of YES proves prior use (the
    // onboarding policy counts both), but the writes below
    // normalize them to sourcesOverlay / NO, after which a
    // long-time user would look brand-new and get onboarded.
    // Only this evidence is honored here — plain legacy
    // nativeTab/floating values are also written by older
    // automatic migration, so they prove nothing. Key is
    // kOnboardingSeenKey (LCUpdaterUI.m); literal here to
    // avoid importing the UI-internal header.
    BOOL legacyReplaceEvidence =
        ([stored isKindOfClass:[NSString class]] &&
         [(NSString *)stored isEqualToString:@"replaceSources"]) ||
        [defaults boolForKey:LCUpdaterReplaceSourcesTabDefaultsKey];
    if (legacyReplaceEvidence &&
        ![defaults boolForKey:@"LCAppUpdaterOnboardingSeen"]) {
        [defaults setBool:YES forKey:@"LCAppUpdaterOnboardingSeen"];
    }
    if (LCUpdaterEntryModeMigrationNeeded(stored)) {
        LCUpdaterEntryModeSet(LCUpdaterEntryModeFromStoredValue(stored));
        return;
    }
    // Entry mode already stored: still materialize the legacy
    // bools. They are backup-compatibility mirrors of the
    // locked overlay entry (NativeTab always YES, Replace
    // Sources always NO); leaving NativeTab absent let config
    // export materialize it as @NO, and a stale NO from an
    // old build would export inverted the same way.
    [defaults setBool:YES forKey:LCUpdaterNativeTabDefaultsKey];
    [defaults setBool:NO
               forKey:LCUpdaterReplaceSourcesTabDefaultsKey];
}

void LCUpdaterEntryModeSet(LCUpdaterEntryMode mode) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:LCUpdaterEntryModeStoredValue(mode)
                 forKey:LCUpdaterEntryModeDefaultsKey];
    [defaults setBool:YES forKey:LCUpdaterNativeTabDefaultsKey];
    [defaults setBool:NO
               forKey:LCUpdaterReplaceSourcesTabDefaultsKey];
}

BOOL LCUpdaterSourcesOverlayHideTweaksEnabled(void) {
    return LCUpdaterEntryModeGet() ==
        LCUpdaterEntryModeSourcesOverlayHideTweaks;
}

void LCUpdaterRemoveLegacyEntryApp(void) {
    NSString *home = LCUpdaterHomePath();
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundlePath = [[home stringByAppendingPathComponent:@"Documents/Applications"]
        stringByAppendingPathComponent:LCUpdaterLegacyEntryFolderName];
    NSString *dataPath = [[home stringByAppendingPathComponent:@"Documents/Data/Application"]
        stringByAppendingPathComponent:LCUpdaterLegacyEntryDataUUID];
    for (NSString *path in @[bundlePath, dataPath]) {
        NSError *error = nil;
        if ([fm fileExistsAtPath:path] &&
            ![fm removeItemAtPath:path error:&error]) {
            LCUpdaterLog(@"legacy entry removal failed for %@: %@",
                         path.lastPathComponent, error.localizedDescription);
        }
    }
}

void LCUpdaterClearStaleEntrySelection(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (LCUpdaterIsLegacyEntryIdentifier([defaults stringForKey:@"selected"])) {
        [defaults removeObjectForKey:@"selected"];
        [defaults removeObjectForKey:@"selectedContainer"];
        [defaults removeObjectForKey:@"launchAppUrlScheme"];
    }
}

// ---------------------------------------------------------------------------
// Fallback entry: long-press LiveContainer's bottom bar to reopen the plugin.
//
// Why two mechanisms exist (user-confirmed on device: long-press did nothing):
//  1. UITabBar recognizer (original): only works if LC's host UI actually uses
//     a UITabBar. If LC uses a SwiftUI TabView or a custom bottom bar there is
//     no UITabBar instance to attach to, so nothing was ever attached.
//  2. Window-level recognizer (since 1.3.0): attached to each normal UIWindow.
//     Its delegate only lets it begin when the touch is inside the bottom
//     ~100pt band (the tab-bar band — LC's app grid sits above it), so it works
//     whatever the bottom bar is made of. cancelsTouchesInView = NO and the
//     delegate allows simultaneous recognition, so the tab bar's own touches
//     still work; the handler only fires once, on Began.
// Recovery if both fail: Sources Overlay is the primary entry; if the
// overlay cannot attach, the dock fallback button is shown. Last
// resort: delete LCAppUpdater.dylib from Documents/Tweaks and
// re-import it (see README, Troubleshooting).
// ---------------------------------------------------------------------------

/// Height of the bottom tab-bar band (above the home-indicator
/// safe area) where the window-level fallback long-press begins.
static const CGFloat LCUpdaterFallbackBandHeight = 100.0;

static NSTimeInterval LCUpdaterFallbackLastAttachTime = 0;

@interface LCUpdaterTabBarFallback : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)sharedFallback;
+ (void)handleLongPress:(UILongPressGestureRecognizer *)hold;
+ (void)handleWindowLongPress:(UILongPressGestureRecognizer *)hold;
@end

@implementation LCUpdaterTabBarFallback
+ (instancetype)sharedFallback {
    static LCUpdaterTabBarFallback *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[LCUpdaterTabBarFallback alloc] init]; });
    return instance;
}
/// Long-press is a fallback entry only: when the Sources
/// Overlay attached successfully it must not open the modal
/// sheet (duplicate entry, Hui 2026-12-26).
+ (BOOL)longPressShouldOpen {
    if ([[LCUpdaterUI sharedUI] sourcesOverlayAttached]) {
        LCUpdaterLog(@"long-press suppressed: overlay attached");
        return NO;
    }
    LCUpdaterLog(@"long-press fallback: overlay not attached");
    return YES;
}
+ (void)handleLongPress:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan || !LCUpdaterIsHostUI()) {
        return;
    }
    if (![self longPressShouldOpen]) {
        return;
    }
    [[LCUpdaterUI sharedUI] presentManager];
}
+ (void)handleWindowLongPress:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan || !LCUpdaterIsHostUI()) {
        return;
    }
    UIView *view = hold.view;
    if (![view isKindOfClass:[UIWindow class]]) {
        return;
    }
    // Bottom ~100pt band only: the tab-bar band. Anything higher is app
    // content and must never open the plugin.
    CGPoint point = [hold locationInView:view];
    CGFloat band = LCUpdaterFallbackBandHeight + view.safeAreaInsets.bottom;
    if (point.y < CGRectGetHeight(view.bounds) - band) {
        return;
    }
    if (![self longPressShouldOpen]) {
        return;
    }
    [[LCUpdaterUI sharedUI] presentManager];
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    // Let the tab bar's own tap/long-press handling run alongside ours;
    // otherwise the tab item can swallow the touch and this never fires.
    (void)gestureRecognizer; (void)otherGestureRecognizer;
    return YES;
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if ([gestureRecognizer.view isKindOfClass:[UIWindow class]] &&
        [gestureRecognizer isKindOfClass:[UILongPressGestureRecognizer class]]) {
        CGPoint point = [(UILongPressGestureRecognizer *)gestureRecognizer locationInView:gestureRecognizer.view];
        // Reject early so a long-press on app content never even begins.
        CGFloat band = LCUpdaterFallbackBandHeight + gestureRecognizer.view.safeAreaInsets.bottom;
        return point.y >= CGRectGetHeight(gestureRecognizer.view.bounds) - band;
    }
    return YES;
}
@end

static void LCAttachLongPressToTabBarDepth(UIView *view,
                                           NSUInteger depth) {
    if (!view || depth > 64 ||
        [view isKindOfClass:[UICollectionViewCell class]] ||
        [view isKindOfClass:[UITableViewCell class]]) {
        // A host tab bar never lives inside a cell; pruning
        // keeps the scan out of a 512-app grid, and the depth
        // cap bounds a pathological hierarchy.
        return;
    }
    if ([view isKindOfClass:[UITabBar class]]) {
        static const void *kFlag = &kFlag;
        if (!objc_getAssociatedObject(view, kFlag)) {
            UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:[LCUpdaterTabBarFallback class] action:@selector(handleLongPress:)];
            hold.minimumPressDuration = 0.65;
            hold.cancelsTouchesInView = NO;
            hold.delegate = [LCUpdaterTabBarFallback sharedFallback];
            [view addGestureRecognizer:hold];
            objc_setAssociatedObject(view, kFlag, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    for (UIView *child in view.subviews) {
        LCAttachLongPressToTabBarDepth(child, depth + 1);
    }
}
static void LCAttachLongPressToTabBar(UIView *view) {
    LCAttachLongPressToTabBarDepth(view, 0);
}

static void LCAttachWindowFallbackToWindow(UIWindow *window) {
    static const void *kWindowFlag = &kWindowFlag;
    if (objc_getAssociatedObject(window, kWindowFlag)) {
        return;
    }
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:[LCUpdaterTabBarFallback class] action:@selector(handleWindowLongPress:)];
    hold.minimumPressDuration = 0.65;
    hold.cancelsTouchesInView = NO;
    hold.delegate = [LCUpdaterTabBarFallback sharedFallback];
    [window addGestureRecognizer:hold];
    objc_setAssociatedObject(window, kWindowFlag, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void LCUpdaterAttachFallbackGestures(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterAttachFallbackGestures();
        });
        return;
    }
    // Throttle: this is now also called from the overlay visibility path,
    // which runs often. Re-scanning more than once every 2s buys nothing —
    // a tab bar that appears later is picked up on the next call after the
    // window, and the associated-object flags prevent duplicate recognizers.
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - LCUpdaterFallbackLastAttachTime < 2.0) {
        return;
    }
    UIWindowScene *scene = LCUpdaterActiveScene();
    if (!scene) {
        // Do not consume the throttle window on a scene-less
        // call: the next call (scene up) must attach at once,
        // not up to 2s later.
        return;
    }
    LCUpdaterFallbackLastAttachTime = now;
    for (UIWindow *window in scene.windows) {
        if (window.hidden || window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        LCAttachWindowFallbackToWindow(window);
        LCAttachLongPressToTabBar(window);
    }
}
