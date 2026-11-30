// LCAppUpdater — virtual Apps-list entry and host launch intercept.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterEntry.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterUI.h"
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <math.h>
#import <objc/message.h>
#import <objc/runtime.h>

NSString * const LCUpdaterEntryBundleIdentifier = @"com.lcappupdater.entry";
NSString * const LCUpdaterEntryFolderName = @"LCAppUpdater.app";
NSString * const LCUpdaterEntryDisplayName = @"软件源更新";
NSString * const LCUpdaterEntryDataUUID = @"LCAppUpdaterData";
NSString * const LCUpdaterShowFloatingButtonDefaultsKey = @"LCAppUpdaterShowFloatingButton";

static const NSInteger kLCUpdaterEntryPatchRevision = 7;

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

// Constructor-safe icon writer: CoreGraphics + ImageIO only. UIKit
// (UIGraphics, UIImage, UIColor, SF Symbols) must not run before UIApplicationMain.
static void LCAddRoundedRect(CGMutablePathRef path, CGRect rect, CGFloat radius) {
    CGFloat x = rect.origin.x;
    CGFloat y = rect.origin.y;
    CGFloat w = rect.size.width;
    CGFloat h = rect.size.height;
    CGPathMoveToPoint(path, NULL, x + radius, y);
    CGPathAddArcToPoint(path, NULL, x + w, y, x + w, y + h, radius);
    CGPathAddArcToPoint(path, NULL, x + w, y + h, x, y + h, radius);
    CGPathAddArcToPoint(path, NULL, x, y + h, x, y, radius);
    CGPathAddArcToPoint(path, NULL, x, y, x + w, y, radius);
    CGPathCloseSubpath(path);
}

static BOOL LCEntryWritePNGAtPath(NSString *path, BOOL dark) {
    const size_t size = 180;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    if (!space) {
        return NO;
    }
    CGContextRef ctx = CGBitmapContextCreate(NULL, size, size, 8, 0, space, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    if (!ctx) {
        CGColorSpaceRelease(space);
        return NO;
    }

    CGMutablePathRef clip = CGPathCreateMutable();
    LCAddRoundedRect(clip, CGRectMake(0, 0, (CGFloat)size, (CGFloat)size), 40.0);
    CGContextAddPath(ctx, clip);
    CGContextClip(ctx);
    CGPathRelease(clip);

    // Bitmap contexts have the origin at the bottom-left.
    CGFloat components[8];
    if (dark) {
        components[0] = 0.08; components[1] = 0.18; components[2] = 0.52; components[3] = 1.0;
        components[4] = 0.14; components[5] = 0.32; components[6] = 0.82; components[7] = 1.0;
    } else {
        components[0] = 0.10; components[1] = 0.28; components[2] = 0.82; components[3] = 1.0;
        components[4] = 0.20; components[5] = 0.44; components[6] = 1.00; components[7] = 1.0;
    }
    CGFloat locations[2] = {0.0, 1.0};
    CGGradientRef gradient = CGGradientCreateWithColorComponents(space, components, locations, 2);
    if (gradient) {
        CGContextDrawLinearGradient(ctx, gradient, CGPointMake((CGFloat)size / 2.0, 0), CGPointMake((CGFloat)size / 2.0, (CGFloat)size), 0);
        CGGradientRelease(gradient);
    }

    CGContextSetRGBStrokeColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextSetRGBFillColor(ctx, 1.0, 1.0, 1.0, 1.0);
    CGContextSetLineWidth(ctx, 11.0);
    CGContextSetLineCap(ctx, kCGLineCapRound);
    CGContextSetLineJoin(ctx, kCGLineJoinRound);
    CGFloat cx = (CGFloat)size / 2.0;
    CGFloat cy = (CGFloat)size / 2.0;
    CGFloat radius = 38.0;
    CGContextAddArc(ctx, cx, cy, radius, (CGFloat)(-M_PI * 0.20), (CGFloat)(M_PI * 1.45), 0);
    CGContextStrokePath(ctx);

    // Arrow head at the end of the arc.
    CGFloat angle = (CGFloat)(M_PI * 1.45);
    CGFloat tipX = cx + radius * (CGFloat)cos(angle);
    CGFloat tipY = cy + radius * (CGFloat)sin(angle);
    CGFloat dir = angle + (CGFloat)(M_PI * 0.5);
    CGFloat back = 16.0;
    CGFloat side = 11.0;
    CGContextMoveToPoint(ctx, tipX, tipY);
    CGContextAddLineToPoint(ctx, tipX - back * (CGFloat)cos(dir) + side * (CGFloat)cos(dir + (CGFloat)M_PI_2),
                            tipY - back * (CGFloat)sin(dir) + side * (CGFloat)sin(dir + (CGFloat)M_PI_2));
    CGContextAddLineToPoint(ctx, tipX - back * (CGFloat)cos(dir) - side * (CGFloat)cos(dir + (CGFloat)M_PI_2),
                            tipY - back * (CGFloat)sin(dir) - side * (CGFloat)sin(dir + (CGFloat)M_PI_2));
    CGContextClosePath(ctx);
    CGContextFillPath(ctx);

    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    CGColorSpaceRelease(space);
    if (!image) {
        return NO;
    }

    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    BOOL ok = NO;
    if (dest) {
        CGImageDestinationAddImage(dest, image, NULL);
        ok = CGImageDestinationFinalize(dest);
        CFRelease(dest);
    }
    CGImageRelease(image);
    return ok;
}

static void LCEntryWriteIconIfNeeded(NSString *bundlePath, NSString *name, BOOL dark) {
    NSString *path = [bundlePath stringByAppendingPathComponent:name];
    if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
        return;
    }
    LCEntryWritePNGAtPath(path, dark);
}

#pragma mark - Bundle on disk

static NSString *LCEntryDefaultRemark(NSUInteger updateCount) {
    if (updateCount == 0) {
        return @"管理软件源与更新";
    }
    return [NSString stringWithFormat:@"有 %lu 个更新", (unsigned long)updateCount];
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
    info[@"CFBundleDisplayName"] = LCUpdaterEntryDisplayName;
    info[@"CFBundleName"] = LCUpdaterEntryDisplayName;
    info[@"CFBundleIdentifier"] = LCUpdaterEntryBundleIdentifier;
    if (![info[@"CFBundleShortVersionString"] isKindOfClass:[NSString class]]) {
        info[@"CFBundleShortVersionString"] = LCUpdaterVersion;
    }
    info[@"CFBundleVersion"] = info[@"CFBundleVersion"] ?: @"1";
    info[@"CFBundlePackageType"] = @"APPL";
    info[@"CFBundleInfoDictionaryVersion"] = @"6.0";
    info[@"MinimumOSVersion"] = @"15.0";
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
            @"name": LCUpdaterEntryDisplayName
        }
    ];
    lc[@"LCAppUpdaterEntry"] = @YES;
    if (LCSafeString(lc[@"remark"]).length == 0) {
        lc[@"remark"] = LCEntryDefaultRemark(0);
    }
    // Do not force isHidden=NO if the user hid the icon; they can unhide it in LC.
    [lc writeToFile:lcPath atomically:YES];

    LCEntryWriteIconIfNeeded(bundlePath, @"LCAppIconLight.png", NO);
    LCEntryWriteIconIfNeeded(bundlePath, @"LCAppIconDark.png", YES);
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
    if (displayName.length && [displayName isEqualToString:LCUpdaterEntryDisplayName]) {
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
