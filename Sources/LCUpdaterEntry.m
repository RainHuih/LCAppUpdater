// LCAppUpdater — floating-button preference, legacy cleanup, and fallback gesture.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterEntry.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterUI.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

NSString * const LCUpdaterShowFloatingButtonDefaultsKey = @"LCAppUpdaterShowFloatingButton";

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

BOOL LCUpdaterFloatingButtonEnabled(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![defaults objectForKey:LCUpdaterShowFloatingButtonDefaultsKey]) {
        return YES;
    }
    return [defaults boolForKey:LCUpdaterShowFloatingButtonDefaultsKey];
}

void LCUpdaterSetFloatingButtonEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:LCUpdaterShowFloatingButtonDefaultsKey];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[LCUpdaterUI sharedUI] reloadOverlayPreference];
    });
}

void LCUpdaterRemoveLegacyEntryApp(void) {
    NSString *home = LCUpdaterHomePath();
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundlePath = [[home stringByAppendingPathComponent:@"Documents/Applications"]
        stringByAppendingPathComponent:LCUpdaterLegacyEntryFolderName];
    NSString *dataPath = [[home stringByAppendingPathComponent:@"Documents/Data/Application"]
        stringByAppendingPathComponent:LCUpdaterLegacyEntryDataUUID];
    [fm removeItemAtPath:bundlePath error:nil];
    [fm removeItemAtPath:dataPath error:nil];
}

void LCUpdaterClearStaleEntrySelection(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (LCUpdaterIsLegacyEntryIdentifier([defaults stringForKey:@"selected"])) {
        [defaults removeObjectForKey:@"selected"];
        [defaults removeObjectForKey:@"selectedContainer"];
        [defaults removeObjectForKey:@"launchAppUrlScheme"];
    }
}

@interface LCUpdaterTabBarFallback : NSObject
+ (void)handleLongPress:(UILongPressGestureRecognizer *)hold;
@end

@implementation LCUpdaterTabBarFallback
+ (void)handleLongPress:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan || !LCUpdaterIsHostUI()) {
        return;
    }
    [[LCUpdaterUI sharedUI] presentManager];
}
@end

static void LCAttachLongPressToTabBar(UIView *view) {
    if (!view) {
        return;
    }
    if ([view isKindOfClass:[UITabBar class]]) {
        static const void *kFlag = &kFlag;
        if (!objc_getAssociatedObject(view, kFlag)) {
            UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:[LCUpdaterTabBarFallback class] action:@selector(handleLongPress:)];
            hold.minimumPressDuration = 0.65;
            [view addGestureRecognizer:hold];
            objc_setAssociatedObject(view, kFlag, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    for (UIView *child in view.subviews) {
        LCAttachLongPressToTabBar(child);
    }
}

void LCUpdaterAttachFallbackGestures(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterAttachFallbackGestures();
        });
        return;
    }
    UIWindowScene *scene = LCUpdaterActiveScene();
    if (!scene) {
        return;
    }
    for (UIWindow *window in scene.windows) {
        if (window.hidden || window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        if ([window isKindOfClass:NSClassFromString(@"LCUpdaterPassThroughWindow")]) {
            continue;
        }
        LCAttachLongPressToTabBar(window);
    }
}
