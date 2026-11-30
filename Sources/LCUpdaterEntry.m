// LCAppUpdater — virtual Apps-list entry and host launch intercept.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterEntry.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterUI.h"
#import "LCUpdaterEntryIconData.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

NSString * const LCUpdaterEntryBundleIdentifier = @"com.lcappupdater.entry";
NSString * const LCUpdaterEntryFolderName = @"LCAppUpdater.app";
NSString * const LCUpdaterEntryDisplayName = @"软件源更新";
NSString * const LCUpdaterEntryDataUUID = @"LCAppUpdaterData";
NSString * const LCUpdaterShowFloatingButtonDefaultsKey = @"LCAppUpdaterShowFloatingButton";

static const NSInteger kLCUpdaterEntryPatchRevision = 8;
static const NSInteger kLCUpdaterIconRevision = 2;

static BOOL LCEntryPendingLaunch = NO;
static BOOL LCHooksInstalled = NO;
static NSTimeInterval LCLastPresentAt = 0;

#pragma mark - Identity

BOOL LCUpdaterIsEntryIdentifier(id value) {
    NSString *text = LCSafeString(value);
    if (text.length == 0) {
        return NO;
    }
    if ([text caseInsensitiveCompare:LCUpdaterEntryBundleIdentifier] == NSOrderedSame) {
        return YES;
    }
    if ([text caseInsensitiveCompare:LCUpdaterEntryFolderName] == NSOrderedSame) {
        return YES;
    }
    NSString *last = text.lastPathComponent;
    if (last.length && [last caseInsensitiveCompare:LCUpdaterEntryFolderName] == NSOrderedSame) {
        return YES;
    }
    return NO;
}

BOOL LCUpdaterIsEntryApp(NSString *bundleIdentifier, NSString *folderName) {
    return LCUpdaterIsEntryIdentifier(bundleIdentifier) || LCUpdaterIsEntryIdentifier(folderName);
}

BOOL LCUpdaterFloatingButtonEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:LCUpdaterShowFloatingButtonDefaultsKey];
}

void LCUpdaterSetFloatingButtonEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:LCUpdaterShowFloatingButtonDefaultsKey];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[LCUpdaterUI sharedUI] reloadOverlayPreference];
    });
}

#pragma mark - Paths

static NSString *LCEntryApplicationsRoot(void) {
    return [LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents/Applications"];
}

static NSString *LCEntryBundlePath(void) {
    return [LCEntryApplicationsRoot() stringByAppendingPathComponent:LCUpdaterEntryFolderName];
}

static NSString *LCEntryDataPath(void) {
    return [[LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents/Data/Application"] stringByAppendingPathComponent:LCUpdaterEntryDataUUID];
}

#pragma mark - Icon

// LiveContainer's LCAppInfo -iconIsDarkIcon: only looks for
// LCAppIconLight.png / LCAppIconDark.png in the .app folder. If a file
// exists but cannot be decoded, LC falls back to Icon Services (which
// needs CFBundleIcons) and then overwrites the cache. We therefore:
//   1) write known-good embedded PNGs (not runtime CoreGraphics),
//   2) also write CFBundleIcons files as a fallback,
//   3) bump LCAppUpdaterIconRevision so existing v1.1.1 caches are replaced.

static BOOL LCEntryWriteBytes(NSString *path, const unsigned char *bytes, unsigned int length) {
    if (!path.length || !bytes || length == 0) {
        return NO;
    }
    NSData *data = [NSData dataWithBytes:bytes length:length];
    return [data writeToFile:path atomically:YES];
}

static void LCEntryWriteAllIcons(NSString *bundlePath) {
    LCEntryWriteBytes([bundlePath stringByAppendingPathComponent:@"LCAppIconLight.png"], kLCEntryIconLight180, kLCEntryIconLight180Len);
    LCEntryWriteBytes([bundlePath stringByAppendingPathComponent:@"LCAppIconDark.png"], kLCEntryIconDark180, kLCEntryIconDark180Len);
    LCEntryWriteBytes([bundlePath stringByAppendingPathComponent:@"AppIcon.png"], kLCEntryIconLight180, kLCEntryIconLight180Len);
    LCEntryWriteBytes([bundlePath stringByAppendingPathComponent:@"AppIcon@2x.png"], kLCEntryIconLight120, kLCEntryIconLight120Len);
    LCEntryWriteBytes([bundlePath stringByAppendingPathComponent:@"AppIcon@3x.png"], kLCEntryIconLight180, kLCEntryIconLight180Len);
    LCEntryWriteBytes([bundlePath stringByAppendingPathComponent:@"AppIcon60x60@2x.png"], kLCEntryIconLight120, kLCEntryIconLight120Len);
    LCEntryWriteBytes([bundlePath stringByAppendingPathComponent:@"AppIcon60x60@3x.png"], kLCEntryIconLight180, kLCEntryIconLight180Len);
}

#pragma mark - Bundle on disk

static NSString *LCEntryDefaultRemark(NSUInteger updateCount) {
    if (updateCount == 0) {
        return LCLocalized(@"管理软件源与更新");
    }
    return LCLocalizedFormat(@"有 %lu 个更新", (unsigned long)updateCount);
}

void LCUpdaterEnsureEntryApp(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bundlePath = LCEntryBundlePath();
    NSString *appsRoot = LCEntryApplicationsRoot();
    [fm createDirectoryAtPath:appsRoot withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:bundlePath withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:LCEntryDataPath() withIntermediateDirectories:YES attributes:nil error:nil];

    NSString *infoPath = [bundlePath stringByAppendingPathComponent:@"Info.plist"];
    NSMutableDictionary *info = [[NSMutableDictionary alloc] initWithContentsOfFile:infoPath] ?: [NSMutableDictionary dictionary];
    NSString *displayName = LCLocalized(LCUpdaterEntryDisplayName);
    info[@"CFBundleDisplayName"] = displayName;
    info[@"CFBundleName"] = displayName;
    info[@"CFBundleIdentifier"] = LCUpdaterEntryBundleIdentifier;
    if (![info[@"CFBundleShortVersionString"] isKindOfClass:[NSString class]] ||
        ![info[@"CFBundleShortVersionString"] isEqualToString:LCUpdaterVersion]) {
        info[@"CFBundleShortVersionString"] = LCUpdaterVersion;
    }
    info[@"CFBundleVersion"] = info[@"CFBundleVersion"] ?: @"1";
    info[@"CFBundlePackageType"] = @"APPL";
    info[@"CFBundleInfoDictionaryVersion"] = @"6.0";
    info[@"MinimumOSVersion"] = @"15.0";
    info[@"CFBundleIconFile"] = @"AppIcon";
    info[@"CFBundleIcons"] = @{
        @"CFBundlePrimaryIcon": @{
            @"CFBundleIconName": @"AppIcon",
            @"CFBundleIconFiles": @[@"AppIcon60x60", @"AppIcon"]
        }
    };
    // Intentionally no CFBundleExecutable — this is a virtual entry, not a guest binary.
    [info writeToFile:infoPath atomically:YES];

    NSString *lcPath = [bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"];
    NSMutableDictionary *lc = [[NSMutableDictionary alloc] initWithContentsOfFile:lcPath] ?: [NSMutableDictionary dictionary];
    lc[@"dontSign"] = @YES;
    lc[@"dontInjectTweakLoader"] = @YES;
    lc[@"dontLoadTweakLoader"] = @YES;
    lc[@"is32bit"] = @NO;
    lc[@"isLocked"] = @NO;
    NSInteger revision = [lc[@"LCPatchRevision"] integerValue];
    if (revision < kLCUpdaterEntryPatchRevision) {
        lc[@"LCPatchRevision"] = @(kLCUpdaterEntryPatchRevision);
    }
    lc[@"LCDataUUID"] = LCUpdaterEntryDataUUID;
    lc[@"LCContainers"] = @[
        @{
            @"folderName": LCUpdaterEntryDataUUID,
            @"name": displayName
        }
    ];
    lc[@"LCAppUpdaterEntry"] = @YES;
    if (LCSafeString(lc[@"remark"]).length == 0) {
        lc[@"remark"] = LCEntryDefaultRemark(0);
    }
    NSInteger iconRevision = [lc[@"LCAppUpdaterIconRevision"] integerValue];
    BOOL upgradeIcons = iconRevision < kLCUpdaterIconRevision;
    if (upgradeIcons) {
        lc[@"LCAppUpdaterIconRevision"] = @(kLCUpdaterIconRevision);
    }
    // Do not force isHidden=NO if the user hid the icon; they can unhide it in LC.
    [lc writeToFile:lcPath atomically:YES];

    NSString *lightPath = [bundlePath stringByAppendingPathComponent:@"LCAppIconLight.png"];
    BOOL missingIcon = ![[NSFileManager defaultManager] fileExistsAtPath:lightPath]
        || [[[NSFileManager defaultManager] attributesOfItemAtPath:lightPath error:nil] fileSize] < 64;
    if (upgradeIcons || missingIcon) {
        LCEntryWriteAllIcons(bundlePath);
    }
}

void LCUpdaterUpdateEntryRemark(NSUInteger updateCount) {
    NSString *lcPath = [LCEntryBundlePath() stringByAppendingPathComponent:@"LCAppInfo.plist"];
    NSMutableDictionary *lc = [[NSMutableDictionary alloc] initWithContentsOfFile:lcPath] ?: [NSMutableDictionary dictionary];
    lc[@"remark"] = LCEntryDefaultRemark(updateCount);
    [lc writeToFile:lcPath atomically:YES];
}

void LCUpdaterClearStaleEntrySelection(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (LCUpdaterIsEntryIdentifier([defaults stringForKey:@"selected"])) {
        [defaults removeObjectForKey:@"selected"];
        [defaults removeObjectForKey:@"selectedContainer"];
        [defaults removeObjectForKey:@"launchAppUrlScheme"];
    }
}

#pragma mark - Present manager

static void LCUpdaterRequestOpenManager(void) {
    LCEntryPendingLaunch = YES;
    LCUpdaterClearStaleEntrySelection();
    void (^present)(void) = ^{
        NSTimeInterval now = CACurrentMediaTime();
        if (LCLastPresentAt > 0 && (now - LCLastPresentAt) < 0.45) {
            return;
        }
        LCLastPresentAt = now;
        LCEntryPendingLaunch = NO;
        [[LCUpdaterUI sharedUI] presentManager];
    };
    if ([NSThread isMainThread]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), present);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)), dispatch_get_main_queue(), present);
        });
    }
}

static BOOL LCShouldInterceptLaunch(NSString * _Nullable displayName) {
    if (LCEntryPendingLaunch) {
        return YES;
    }
    if (LCUpdaterIsEntryIdentifier([[NSUserDefaults standardUserDefaults] stringForKey:@"selected"])) {
        return YES;
    }
    NSString *localizedName = LCLocalized(LCUpdaterEntryDisplayName);
    if (displayName.length &&
        ([displayName isEqualToString:LCUpdaterEntryDisplayName] || [displayName isEqualToString:localizedName])) {
        return YES;
    }
    return NO;
}

#pragma mark - Hooks

static BOOL (*LCOrigLaunchClassic)(id, SEL, NSUInteger) = NULL;
static BOOL (*LCOrigLaunchURL)(id, SEL, id) = NULL;
static void (*LCOrigLaunchMultitask)(id, SEL, id, id) = NULL;
typedef void (*LCPatchExecIMP)(id, SEL, id, id, BOOL);
static LCPatchExecIMP LCOrigPatchExec = NULL;

static BOOL LCHookedLaunchClassic(id self, SEL sel, NSUInteger classicMode) {
    if (LCShouldInterceptLaunch(nil)) {
        LCUpdaterRequestOpenManager();
        return YES;
    }
    if (LCOrigLaunchClassic) {
        return LCOrigLaunchClassic(self, sel, classicMode);
    }
    return NO;
}

static BOOL LCHookedLaunchURL(id self, SEL sel, id url) {
    BOOL ours = NO;
    if ([url isKindOfClass:[NSURL class]]) {
        NSURLComponents *components = [NSURLComponents componentsWithURL:(NSURL *)url resolvingAgainstBaseURL:NO];
        if ([components.host isEqualToString:@"livecontainer-launch"]) {
            for (NSURLQueryItem *item in components.queryItems) {
                if ([item.name isEqualToString:@"bundle-name"] && LCUpdaterIsEntryIdentifier(item.value)) {
                    ours = YES;
                    break;
                }
            }
        }
    }
    if (ours || LCShouldInterceptLaunch(nil)) {
        LCUpdaterRequestOpenManager();
        return YES;
    }
    if (LCOrigLaunchURL) {
        return LCOrigLaunchURL(self, sel, url);
    }
    return NO;
}

static void LCHookedLaunchMultitask(id self, SEL sel, id displayName, id completion) {
    if (LCShouldInterceptLaunch(LCSafeString(displayName))) {
        LCUpdaterRequestOpenManager();
        if (completion) {
            void (^handler)(NSNumber *, NSError *) = completion;
            handler(nil, nil);
        }
        return;
    }
    if (LCOrigLaunchMultitask) {
        LCOrigLaunchMultitask(self, sel, displayName, completion);
    }
}

static void LCHookedPatchExec(id self, SEL sel, id completion, id progress, BOOL forceSign) {
    NSString *path = nil;
    NSString *bundle = nil;
    if ([self respondsToSelector:@selector(bundlePath)]) {
        path = ((id (*)(id, SEL))objc_msgSend)(self, @selector(bundlePath));
    }
    SEL bidSel = @selector(bundleIdentifier);
    if ([self respondsToSelector:bidSel]) {
        bundle = ((id (*)(id, SEL))objc_msgSend)(self, bidSel);
    }
    if (LCUpdaterIsEntryApp(bundle, path.lastPathComponent) || LCUpdaterIsEntryIdentifier(path)) {
        if (completion) {
            void (^handler)(bool, NSString *) = completion;
            handler(YES, nil);
        }
        return;
    }
    if (LCOrigPatchExec) {
        LCOrigPatchExec(self, sel, completion, progress, forceSign);
    }
}

static void LCReplaceMethod(Class cls, BOOL instance, SEL selector, IMP replacement, void **original) {
    if (!cls || !selector || !replacement || !original) {
        return;
    }
    Method method = instance ? class_getInstanceMethod(cls, selector) : class_getClassMethod(cls, selector);
    if (!method) {
        return;
    }
    *original = (void *)method_setImplementation(method, replacement);
}

void LCUpdaterInstallLaunchHooks(void) {
    if (LCHooksInstalled) {
        return;
    }
    LCHooksInstalled = YES;

    // Do not swizzle NSUserDefaults (class cluster; used heavily during UI startup).
    // Launch intercept + clearing `selected` is sufficient and safe.
    Class shared = NSClassFromString(@"LCSharedUtils");
    LCReplaceMethod(shared, NO, NSSelectorFromString(@"launchToGuestAppWithClassicMode:"), (IMP)LCHookedLaunchClassic, (void **)&LCOrigLaunchClassic);
    LCReplaceMethod(shared, NO, NSSelectorFromString(@"launchToGuestAppWithURL:"), (IMP)LCHookedLaunchURL, (void **)&LCOrigLaunchURL);

    Class utils = NSClassFromString(@"LCUtils");
    LCReplaceMethod(utils, NO, NSSelectorFromString(@"launchMultitaskGuestApp:completionHandler:"), (IMP)LCHookedLaunchMultitask, (void **)&LCOrigLaunchMultitask);

    Class appInfo = NSClassFromString(@"LCAppInfo");
    LCReplaceMethod(appInfo, YES, NSSelectorFromString(@"patchExecAndSignIfNeedWithCompletionHandler:progressHandler:forceSign:"), (IMP)LCHookedPatchExec, (void **)&LCOrigPatchExec);
}

#pragma mark - Fallback gesture

@interface LCUpdaterTabBarFallback : NSObject
+ (void)handleLongPress:(UILongPressGestureRecognizer *)hold;
@end

@implementation LCUpdaterTabBarFallback
+ (void)handleLongPress:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) {
        return;
    }
    if (!LCUpdaterIsHostUI()) {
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
