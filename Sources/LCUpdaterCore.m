// LCAppUpdater — constructor, host-UI detection, and lifecycle.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterCore.h"
#import "LCUpdaterHostAppsPolicy.h"
#import "LCUpdaterAppDownloads.h"
#import "LCUpdaterDisplayPolicy.h"
#import "LCUpdaterAutoCheckPolicy.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterNotifications.h"
#import "LCUpdaterService.h"
#import "LCUpdaterUI.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterTweaks.h"
#import "LCUpdaterEntry.h"
#import "LCUpdaterGistSync.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterUIAddOnsPolicy.h"
#import "LCUpdaterFileHashPolicy.h"
#import <dlfcn.h>
#import <sys/stat.h>
#import <objc/message.h>
#import <objc/runtime.h>

extern NSString * const LCUpdaterSnapshotDidRefreshNotification;

typedef id (*LCIdImp)(id, SEL);
typedef bool (*LCBoolImp)(id, SEL);

static id LCCallClass(Class cls, SEL sel) {
    if (!cls || !sel || ![cls respondsToSelector:sel]) {
        return nil;
    }
    @try {
        return ((LCIdImp)objc_msgSend)(cls, sel);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static BOOL LCCallClassBool(Class cls, SEL sel) {
    if (!cls || !sel || ![cls respondsToSelector:sel]) {
        return NO;
    }
    @try {
        return ((LCBoolImp)objc_msgSend)(cls, sel);
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

LCUpdaterSigningReadiness LCUpdaterSigningReadinessForUtils(Class utils, Class shared, SEL *outSelector) {
    if (outSelector) {
        *outSelector = NULL;
    }
    if (!utils) {
        LCUpdaterLog(@"Signing API unavailable");
        return LCUpdaterSigningNoAPI;
    }
    // 1.5.18: LC renamed the signing entry — current LC exposes
    // signFilesWithURLs:completionHandler:; the ZSign-named one only
    // exists on old LC. The old name made canSign always NO on current
    // LC, so self-update failed with a misleading "no certificate" error
    // even with a valid certificate imported. Try the new selector first.
    SEL newSel = NSSelectorFromString(@"signFilesWithURLs:completionHandler:");
    SEL oldSel = NSSelectorFromString(@"signFilesWithZSignWithURLs:completionHandler:");
    SEL signSel = NULL;
    if ([utils respondsToSelector:newSel]) {
        signSel = newSel;
    } else if ([utils respondsToSelector:oldSel]) {
        signSel = oldSel;
    } else {
        LCUpdaterLog(@"Signing API unavailable");
        return LCUpdaterSigningNoAPI;
    }
    SEL certSel = NSSelectorFromString(@"certificateData");
    SEL passSel = NSSelectorFromString(@"certificatePassword");
    if (![utils respondsToSelector:certSel] || !shared || ![shared respondsToSelector:passSel]) {
        LCUpdaterLog(@"Signing certificate unavailable");
        return LCUpdaterSigningNoCertificate;
    }
    NSData *cert = nil;
    NSString *pass = nil;
    @try {
        cert = ((LCIdImp)objc_msgSend)(utils, certSel);
        pass = ((LCIdImp)objc_msgSend)(shared, passSel);
    } @catch (__unused NSException *exception) {
        LCUpdaterLog(@"Signing certificate unavailable");
        return LCUpdaterSigningNoCertificate;
    }
    if (![cert isKindOfClass:[NSData class]] || cert.length == 0 ||
        ![pass isKindOfClass:[NSString class]] || pass.length == 0) {
        LCUpdaterLog(@"Signing certificate unavailable");
        return LCUpdaterSigningNoCertificate;
    }
    if (outSelector) {
        *outSelector = signSel;
    }
    LCUpdaterLog(@"Signing selector resolved: %@", NSStringFromSelector(signSel));
    return LCUpdaterSigningReady;
}

BOOL LCUpdaterIsHostUI(void) {
    Class defaults = [NSUserDefaults class];
    SEL liveSel = NSSelectorFromString(@"isLiveProcess");
    if (![defaults respondsToSelector:liveSel]) {
        return NO;
    }
    if (LCCallClassBool(defaults, liveSel)) {
        return NO;
    }
    SEL sideSel = NSSelectorFromString(@"isSideStore");
    if (LCCallClassBool(defaults, sideSel)) {
        return NO;
    }
    id guest = LCCallClass(defaults, NSSelectorFromString(@"guestAppInfo"));
    if ([guest isKindOfClass:[NSDictionary class]] &&
        [(NSDictionary *)guest count] > 0) {
        // LiveContainer 3.8.17 Nightly plugin manager
        // (#39): host UIAddOns load sets guestAppInfo to
        // exactly @{LCTweakFolder: UIAddOns}. A real guest
        // carries the full LCAppInfo.plist dictionary
        // (LCDataUUID etc.) and lcGuestAppId below. Only
        // the single-key UIAddOns shape is host UI.
        NSDictionary *guestInfo = (NSDictionary *)guest;
        BOOL isUIAddOns = guestInfo.count == 1 &&
            [guestInfo[@"LCTweakFolder"]
                isKindOfClass:[NSString class]] &&
            [guestInfo[@"LCTweakFolder"]
                isEqualToString:@"UIAddOns"];
        static dispatch_once_t hostLogOnce;
        dispatch_once(&hostLogOnce, ^{
            LCUpdaterLog(
                @"IsHostUI guestAppInfo keys=%@ uiAddOns=%d",
                [guestInfo.allKeys
                    componentsJoinedByString:@","],
                isUIAddOns);
        });
        if (!isUIAddOns) {
            return NO;
        }
    }
    // 1.5.4: LCGridLayout's LGHost() gate. lcGuestAppId is set to the
    // guest bundle ID whenever a guest app is loaded in-process
    // (LCBootstrap invokeAppMain), even when guestAppInfo is empty, so
    // it is the reliable guest indicator. The guestAppInfo check above
    // stays as defence in depth.
    id guestId = LCCallClass(defaults, NSSelectorFromString(@"lcGuestAppId"));
    if ([guestId isKindOfClass:[NSString class]] && [(NSString *)guestId length] > 0) {
        static dispatch_once_t guestLogOnce;
        dispatch_once(&guestLogOnce, ^{
            LCUpdaterLog(@"IsHostUI rejected: lcGuestAppId set");
        });
        return NO;
    }
    id hostBundle = LCCallClass(defaults, NSSelectorFromString(@"lcMainBundle"));
    if (![hostBundle isKindOfClass:[NSBundle class]]) {
        return NO;
    }
    if (![[(NSBundle *)hostBundle bundlePath] isEqualToString:[NSBundle mainBundle].bundlePath]) {
        return NO;
    }
    return YES;
}

UIWindowScene *LCUpdaterActiveScene(void) {
    if (@available(iOS 13.0, *)) {
        // Rank every connected window scene instead of only
        // active/inactive: device beta.8 logged no-active-scene
        // while the host UI was on screen (scene momentarily
        // background/unattached in connectedScenes), which
        // starved overlay/host discovery. Any scene with windows
        // beats nil; a key window breaks ties. Callers still
        // gate on IsHostUI + normal-level root windows, so a
        // background fallback cannot surface UI in a guest.
        UIWindowScene *best = nil;
        NSInteger bestRank = -1;
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) {
                continue;
            }
            UIWindowScene *windowScene = (UIWindowScene *)scene;
            BOOL hasKeyWindow = NO;
            for (UIWindow *window in windowScene.windows) {
                if (window.isKeyWindow) {
                    hasKeyWindow = YES;
                    break;
                }
            }
            NSInteger rank = LCUpdaterSceneFallbackRank(
                (NSInteger)windowScene.activationState,
                windowScene.windows.count > 0, hasKeyWindow);
            if (rank > bestRank) {
                bestRank = rank;
                best = windowScene;
            }
        }
        return best;
    }
    return nil;
}

UIViewController *LCUpdaterHostTopViewController(void) {
    UIWindowScene *scene = LCUpdaterActiveScene();
    if (!scene) {
        return nil;
    }
    UIWindow *host = nil;
    for (UIWindow *window in scene.windows) {
        if (window.hidden || !window.rootViewController) {
            continue;
        }
        if (window.windowLevel != UIWindowLevelNormal) {
            continue;
        }
        host = window;
        if (window.isKeyWindow) {
            break;
        }
    }
    UIViewController *controller = host.rootViewController;
    while (controller.presentedViewController) {
        controller = controller.presentedViewController;
    }
    return controller;
}

NSString *LCUpdaterHostURLScheme(void) {
    id scheme = LCCallClass([NSUserDefaults class], NSSelectorFromString(@"lcAppUrlScheme"));
    if ([scheme isKindOfClass:[NSString class]] && [(NSString *)scheme length] > 0) {
        return (NSString *)scheme;
    }
    return @"livecontainer";
}

NSString *LCUpdaterAppGroupPath(void) {
    id path = LCCallClass([NSUserDefaults class], NSSelectorFromString(@"lcAppGroupPath"));
    if ([path isKindOfClass:[NSString class]] && [(NSString *)path length] > 0) {
        return (NSString *)path;
    }
    Class utils = NSClassFromString(@"LCSharedUtils");
    id url = LCCallClass(utils, NSSelectorFromString(@"appGroupPath"));
    if ([url isKindOfClass:[NSURL class]]) {
        return [(NSURL *)url path];
    }
    return nil;
}

NSString *LCUpdaterHomePath(void) {
    // Host (LiveContainer's own) container, never a guest app's: every
    // caller appends host-only paths (Documents/Applications,
    // Documents/Tweaks, Documents/LCAppUpdaterDownloads, …). Prefer
    // LC_HOME_PATH, which LC preserves for tweaks; do not substitute
    // $HOME, which a guest launch can redirect to the guest's data
    // container. The NSHomeDirectory fallback is only reached from
    // host-gated entry points (see LCUpdaterIsHostUI), where it is the
    // host home. Always returns a non-empty string: the header is
    // NS_ASSUME_NONNULL and several callers insert the result (or a
    // path derived from it) into arrays/dictionaries.
    const char *home = getenv("LC_HOME_PATH");
    if (home && home[0]) {
        NSString *path = [NSString stringWithUTF8String:home];
        if (path.length) {
            return path;
        }
    }
    NSString *nsHome = NSHomeDirectory();
    return nsHome.length ? nsHome : @"/";
}

@implementation LCUpdaterCore {
    NSMutableArray *_observers;
    BOOL _started;
    NSDate *_lastBackgroundRefresh;
}

+ (instancetype)sharedCore {
    static LCUpdaterCore *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterCore alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _observers = [NSMutableArray array];
    }
    return self;
}

- (void)start {
    NSAssert([NSThread isMainThread], @"LCUpdaterCore must start on the main thread");
    if (_started || !LCUpdaterIsHostUI()) {
        return;
    }
    _started = YES;
    // Foreground update alerts need a presentation delegate;
    // installing chains (never clobbers) any host delegate.
    LCUpdaterInstallUpdateNotificationDelegate();
    // Legacy floating/entry-app cleanup already ran in the
    // constructor below (the only caller of -start).
    LCUpdaterAttachFallbackGestures();
    [[LCUpdaterUI sharedUI] installOverlay];
            [[LCUpdaterGistSync sharedSync] start];
    [[LCUpdaterAppDownloadManager sharedManager] reconcileInstallHandoffs];
    // 1.5.16: paint from the shared on-disk source caches first (no network),
    // then let the cache-respecting refresh below update the stale sources.
    [[LCUpdaterService sharedService] loadCachedSnapshotWithCompletion:^(LCUpdaterSnapshot *snapshot) {
        if (snapshot) {
            [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
            // No re-post: publishSnapshot is the sole broadcast.
            // This completion can hold an unpublished cache paint
            // (refresh already in flight) or a superseded
            // snapshot; re-posting it regressed every page.
            // Pages paint the cache provisionally themselves and
            // the publish broadcast replaces it.
        }
    }];
    [self refreshInBackground];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!LCUpdaterIsHostUI()) {
            return;
        }
        [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO
            completion:^(__unused LCUpdaterSelfUpdateInfo *info,
                         __unused NSError *error) {
                LCUpdaterEvaluateUpdateNotification();
            }];
        // 1.5.21 (Issue #26): managed tweak updates feed the same
        // badge; check them in the background too (auto-check
        // interval throttle inside, results shared with the Tweaks tab).
        [[LCUpdaterTweakManager sharedManager] checkAllTweakUpdatesInBackgroundIfNeeded];
    });
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    NSArray<NSNotificationName> *names = @[
        UIApplicationDidBecomeActiveNotification,
        UIApplicationWillEnterForegroundNotification,
        UIWindowDidBecomeVisibleNotification,
        UISceneDidActivateNotification,
        UISceneWillEnterForegroundNotification
    ];
    __weak typeof(self) weakSelf = self;
    for (NSNotificationName name in names) {
        id token = [center addObserverForName:name object:nil queue:[NSOperationQueue mainQueue] usingBlock:^(__unused NSNotification *note) {
            LCUpdaterCore *core = weakSelf;
            if (!core || !LCUpdaterIsHostUI()) {
                return;
            }
            LCUpdaterAttachFallbackGestures();
            [[LCUpdaterUI sharedUI] installOverlay];
            // Renew before reconciling: a suspension longer
            // than the in-flight window must not let the
            // foreground prune delete an IPA whose confirm
            // registration is still queued on the main queue.
            [[LCUpdaterAppDownloadManager sharedManager]
                renewInFlightExemptionsForForeground];
            [[LCUpdaterAppDownloadManager sharedManager] reconcileInstallHandoffs];
            if (![name isEqualToString:UIWindowDidBecomeVisibleNotification]) {
                [core refreshInBackground];
                // 1.5.21 (Issue #26): re-check for a plugin update on
                // foreground too, not only at cold launch, so a
                // long-lived LiveContainer still badges a new release.
                // checkForUpdateForced:NO throttles to the Settings
                // auto-check interval (manual = no automatic check).
                [[LCUpdaterSelfUpdate sharedUpdater] checkForUpdateForced:NO
                    completion:^(__unused LCUpdaterSelfUpdateInfo *info,
                                 __unused NSError *error) {
                        LCUpdaterEvaluateUpdateNotification();
                    }];
                [[LCUpdaterTweakManager sharedManager] checkAllTweakUpdatesInBackgroundIfNeeded];
            }
        }];
        if (token) {
            [_observers addObject:token];
        }
    }
    // Non-main LiveContainer (multiLCStatus != 0): the
    // host hides its native Sources/Tweaks tabs there;
    // tweaks mutations are guarded in the tweak manager.
    // Log the probed status once (-1 = host does not
    // expose it; no guard then).
    LCUpdaterLog(@"multiLCStatus=%ld",
                 (long)LCUpdaterMultiLCStatus());
    // LCAppModel alignment (migration doc PR3): parse host
    // apps/hiddenApps defensively and log element class +
    // field hits once; consumption happens in scanInstalledApps
    // (hidden-state annotation + supplement), scan stays fallback.
    {
        Class helper = objc_getClass("LCUITweakHelper");
        for (NSString *name in @[@"apps", @"hiddenApps"]) {
            SEL sel = NSSelectorFromString(name);
            if (helper && [helper respondsToSelector:sel]) {
                id value = nil;
                @try {
                    value = ((id (*)(id, SEL))objc_msgSend)(
                        helper, sel);
                } @catch (__unused NSException *exception) {
                    value = nil;
                }
                NSMutableDictionary *stats =
                    [NSMutableDictionary dictionary];
                NSArray *records =
                    LCUpdaterHostAppRecordsFromValue(
                        value,
                        [name isEqualToString:@"hiddenApps"],
                        stats);
                LCUpdaterLog(@"Host %@ probe: records=%lu "
                             @"stats=%@", name,
                             (unsigned long)records.count, stats);
            } else {
                LCUpdaterLog(@"Host %@ probe: unavailable", name);
            }
        }
    }
    // Official app-list change (new LC): refresh the
    // installed snapshot promptly instead of waiting
    // for the next foreground/120s throttle window.
    // Cache-only unless an auto-check is due (the
    // interval gate inside still applies); bursts
    // (batch install) coalesce into one refresh.
    __block BOOL appListRefreshPending = NO;
    id appListToken = [center
        addObserverForName:@"LCUIAppListDidChangeNotification"
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(__unused NSNotification *note) {
        if (!LCUpdaterIsHostUI() || appListRefreshPending) {
            return;
        }
        appListRefreshPending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            appListRefreshPending = NO;
            LCUpdaterCore *core = weakSelf;
            if (!core || !LCUpdaterIsHostUI()) {
                return;
            }
            LCUpdaterLog(@"LCUIAppListDidChange: "
                         @"refreshing installed");
            [core refreshInBackgroundBypassingThrottle:YES];
        });
    }];
    if (appListToken) {
        [_observers addObject:appListToken];
    }
}

- (void)refreshInBackground {
    [self refreshInBackgroundBypassingThrottle:NO];
}

/// Settings interval change: the user just shortened the interval (or
/// left manual), so the apps leg must re-evaluate its gate now, not
/// whenever the 120 s foreground throttle next lets a refresh
/// through. The interval gate itself still applies.
- (void)refreshInBackgroundAfterIntervalChange {
    [self refreshInBackgroundBypassingThrottle:YES];
}

- (void)refreshInBackgroundBypassingThrottle:(BOOL)bypassThrottle {
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    NSDate *last = _lastBackgroundRefresh;
    if (!bypassThrottle && last &&
        [[NSDate date] timeIntervalSinceDate:last] < 120) {
        return;
    }
    _lastBackgroundRefresh = [NSDate date];
    // Auto-check interval: the network refresh runs at most once per
    // interval (never, when set to manual). Between automatic checks
    // a cache-only rebuild still rescans installed apps, so the badge
    // stays correct after installs without touching the network. The
    // per-source cache TTL still applies on top of the interval.
    BOOL autoCheckDue = LCUpdaterAutoCheckDueForLeg(LCUpdaterAutoCheckLegApps);
    if (autoCheckDue) {
        LCUpdaterAutoCheckMarkChecked(LCUpdaterAutoCheckLegApps);
    }
    __weak typeof(self) weakSelf = self;
    void (^completion)(LCUpdaterSnapshot *) = ^(LCUpdaterSnapshot *snapshot) {
        LCUpdaterCore *core = weakSelf;
        if (!core) {
            return;
        }
        if (autoCheckDue) {
            // Every configured source errored (offline at launch):
            // backdate the attempt stamp so the next automatic
            // attempt is one retry delay later, not a full interval.
            // A partial success, a fresh-cache serve, or no sources
            // at all keeps the attempt stamp.
            NSArray<LCSourceStatus *> *statuses =
                [(snapshot.jsonStatuses ?: @[])
                    arrayByAddingObjectsFromArray:snapshot.gitHubStatuses ?: @[]];
            BOOL allFailed = statuses.count > 0;
            for (LCSourceStatus *status in statuses) {
                if (!status.errorMessage.length) {
                    allFailed = NO;
                    break;
                }
            }
            if (allFailed) {
                LCUpdaterAutoCheckMarkFailed(LCUpdaterAutoCheckLegApps);
            }
        }
        [[LCUpdaterUI sharedUI] updateBadgeWithSnapshot:snapshot];
        // No re-post (see loadCachedSnapshot above): the
        // publish broadcast already carried this snapshot, or
        // a newer publish superseded it.
        LCUpdaterEvaluateUpdateNotification();
    };
    if (autoCheckDue) {
        [[LCUpdaterService sharedService] refreshAllIfNeededWithCompletion:completion];
    } else {
        [[LCUpdaterService sharedService] refreshCacheOnlyWithCompletion:completion];
    }
}

@end

// B3-M2: the constructor is the only entry, and a single
// host-UI check there lost the whole session when it raced
// (LC API not ready yet, or a guest loaded before the main
// queue ran start). Attempt start on foregrounding too:
// -start re-checks LCUpdaterIsHostUI itself, so attempts
// inside a guest are no-ops, and _started makes repeats
// free. Legacy cleanup runs once, on the first attempt
// that sees the host UI.

// #39 follow-up: LiveContainer 3.8.17+ loads host UI
// plugins only from Tweaks/UIAddOns. Copy ourselves there
// on host start so upgrading LiveContainer needs no manual
// file move. Best-effort on a utility queue; failure logs
// and never blocks startup. A .disabled copy or a
// tombstone (user deleted the UIAddOns copy in our
// Tweaks page) means the user turned us off: never
// resurrect. A newer manual UIAddOns install is never
// downgraded; a symlinked target is never followed.
static void LCAppUpdaterMigrateToUIAddOns(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_UTILITY, 0), ^{
            Dl_info info;
            if (!dladdr((const void *)LCUpdaterIsHostUI,
                        &info) || !info.dli_fname) {
                LCUpdaterLog(@"UIAddOns migration skipped: "
                             @"no self path");
                return;
            }
            NSString *selfPath =
                [NSString stringWithUTF8String:info.dli_fname];
            struct stat selfStat;
            if (lstat(selfPath.fileSystemRepresentation,
                      &selfStat) != 0 ||
                !S_ISREG(selfStat.st_mode)) {
                LCUpdaterLog(@"UIAddOns migration skipped: "
                             @"self not a regular file");
                return;
            }
            NSMutableArray<NSString *> *roots =
                [NSMutableArray arrayWithObject:
                    [LCUpdaterHomePath()
                        stringByAppendingPathComponent:
                            @"Documents/Tweaks"]];
            NSString *group = LCUpdaterAppGroupPath();
            if (group.length) {
                [roots addObject:[group
                    stringByAppendingPathComponent:
                        @"LiveContainer/Tweaks"]];
            }
            NSFileManager *fm = [NSFileManager defaultManager];
            for (NSString *root in roots) {
                NSString *target =
                    LCUpdaterUIAddOnsTargetPath(root);
                NSString *disabled = [target
                    stringByAppendingString:@".disabled"];
                struct stat disabledStat;
                BOOL disabledExists =
                    lstat(disabled.fileSystemRepresentation,
                          &disabledStat) == 0;
                struct stat targetStat;
                BOOL targetPresent =
                    lstat(target.fileSystemRepresentation,
                          &targetStat) == 0;
                BOOL targetIsSymlink = targetPresent &&
                    S_ISLNK(targetStat.st_mode);
                BOOL targetExists = targetPresent &&
                    S_ISREG(targetStat.st_mode);
                BOOL tombstone =
                    LCUpdaterUIAddOnsTombstoneExists(root);
                if (targetExists && tombstone) {
                    // Manual reinstall into UIAddOns: the
                    // deletion marker no longer applies.
                    LCUpdaterUIAddOnsClearTombstone(root);
                    tombstone = NO;
                    LCUpdaterLog(@"UIAddOns tombstone cleared: "
                                 @"copy present again");
                }
                BOOL identical = NO;
                NSString *selfSHA = nil;
                if (targetExists && !disabledExists) {
                    selfSHA = LCSHA256HexOfFileAtPath(selfPath);
                    NSString *targetSHA =
                        LCSHA256HexOfFileAtPath(target);
                    identical = selfSHA.length &&
                        [selfSHA isEqualToString:targetSHA];
                }
                BOOL targetNewer =
                    LCUpdaterUIAddOnsTargetIsNewer(
                        targetExists, identical,
                        targetExists
                            ? (NSTimeInterval)targetStat.st_mtime
                            : 0,
                        (NSTimeInterval)selfStat.st_mtime);
                LCUpdaterUIAddOnsMigrationAction action =
                    LCUpdaterUIAddOnsMigrationDecision(
                        selfPath, root, disabledExists,
                        targetExists, identical, tombstone,
                        targetIsSymlink, targetNewer);
                if (action != LCUpdaterUIAddOnsMigrationCopy) {
                    LCUpdaterLog(
                        @"UIAddOns migration skipped "
                        @"action=%ld root=%@",
                        (long)action, root.lastPathComponent);
                    continue;
                }
                NSError *error = nil;
                NSString *dir =
                    target.stringByDeletingLastPathComponent;
                if (![fm createDirectoryAtPath:dir
                   withIntermediateDirectories:YES
                                    attributes:nil
                                         error:&error]) {
                    LCUpdaterLog(
                        @"UIAddOns migration failed: "
                        @"mkdir %@", error);
                    continue;
                }
                // Race re-check after mkdir: a tombstone or
                // symlink landing since the decision wins
                // over the copy.
                struct stat racedStat;
                BOOL racedPresent =
                    lstat(target.fileSystemRepresentation,
                          &racedStat) == 0;
                if ((LCUpdaterUIAddOnsTombstoneExists(root) &&
                     !racedPresent) ||
                    (racedPresent &&
                     !S_ISREG(racedStat.st_mode))) {
                    LCUpdaterLog(@"UIAddOns migration skipped: "
                                 @"tombstone/symlink raced in");
                    continue;
                }
                BOOL ok = LCUpdaterAtomicCopyFile(selfPath,
                                                  target);
                if (ok) {
                    // Atomic rename landed; verify the bytes
                    // are ours, not a racer's replacement.
                    if (!selfSHA.length) {
                        selfSHA =
                            LCSHA256HexOfFileAtPath(selfPath);
                    }
                    NSString *copiedSHA =
                        LCSHA256HexOfFileAtPath(target);
                    ok = selfSHA.length &&
                        [selfSHA isEqualToString:copiedSHA];
                    if (!ok) {
                        LCUpdaterLog(
                            @"UIAddOns migration verify "
                            @"failed: SHA mismatch after copy");
                    }
                }
                LCUpdaterLog(@"UIAddOns migration %@ -> %@",
                             ok ? @"copied" : @"failed",
                             target);
            }
        });
    });
}

// Official host tab API (LiveContainer 3.8.17+,
// LCUITweakHelper registerTabBarItem:...). Resolved
// dynamically: older LiveContainer has no such class and
// keeps the Sources overlay (single build, auto-split).
// Device-verified 2026-12-27 (1ed8ee2): the Update tab
// appears and the overlay capsule coexisted, so a
// verified registration suppresses the overlay.
// The official tab has no badge API: new LC shows no
// update-count badge on the tab (accepted; counts stay
// visible inside the manager). Do not keep the overlay
// alive just for the badge.
static BOOL LCAppUpdaterHostTabRegisteredFlag = NO;

BOOL LCUpdaterHostTabRegistered(void) {
    return LCAppUpdaterHostTabRegisteredFlag;
}

static BOOL LCAppUpdaterSelectHostTabNamed(NSString *tag) {
    Class helper = objc_getClass("LCUITweakHelper");
    SEL sel = NSSelectorFromString(@"selectTab:");
    if (!helper || ![helper respondsToSelector:sel]) {
        return NO;
    }
    @try {
        BOOL ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(
            helper, sel, tag);
        LCUpdaterLog(@"Host tab selectTab %@ %@",
                     tag, ok ? @"ok" : @"rejected");
        return ok;
    } @catch (NSException *exception) {
        LCUpdaterLog(@"Host tab selectTab %@ failed: %@",
                     tag, exception);
        return NO;
    }
}

BOOL LCUpdaterSelectHostTab(void) {
    return LCAppUpdaterSelectHostTabNamed(@"lcappupdater");
}

BOOL LCUpdaterSelectHostAppsTab(void) {
    return LCAppUpdaterSelectHostTabNamed(@"apps");
}

BOOL LCUpdaterHostTabAPIPresent(void) {
    Class helper = objc_getClass("LCUITweakHelper");
    return helper && [helper respondsToSelector:
        NSSelectorFromString(
            @"registerTabBarItem:tag:tabBarText:"
            @"tabBarSystemImage:")];
}

// Hide host Sources/Tweaks tabs (Hui opt-in switch).
// No official API: LCTabLayout persists hidden ids in
// UserDefaults LCHiddenTabs and SharedModel reads it at
// launch, after our constructor. Merge only our two
// ids; the user's other hidden tabs stay untouched.
// Turning the switch off removes exactly those two
// (a Sources/Tweaks the user hid in host settings
// themselves comes back — the settings footer says so).
static NSString * const LCUpdaterHideHostTabsKey =
    @"LCAppUpdaterHideHostTabs";
static NSString * const LCUpdaterHostHiddenTabsKey =
    @"LCHiddenTabs";

BOOL LCUpdaterHideHostTabsEnabled(void) {
    return [[NSUserDefaults standardUserDefaults]
        boolForKey:LCUpdaterHideHostTabsKey];
}


/// Native-path attempt: LCTabLayout is a Swift struct cached
/// in SharedModel at init; writing defaults after that init
/// leaves the live layout stale (and a host persist can
/// overwrite our key). Reach DataManager.shared.model via
/// runtime class lookup and try to mutate tabLayout through
/// KVC/selectors. Every step is guarded and logged; failure
/// leaves the defaults write (next cold launch) as fallback.
/// Upstream verified 2026-12-27: LCTabLayout persists
/// UserDefaults.standard "LCHiddenTabs" (same suite/key we
/// write); ids are "sources"/"tweaks".
static void LCAppUpdaterApplyHideHostTabsNative(BOOL hide) {
    @try {
        Class dataManager = nil;
        unsigned int count = 0;
        Class *classes = objc_copyClassList(&count);
        for (unsigned int i = 0; i < count; i++) {
            NSString *name =
                NSStringFromClass(classes[i]);
            if ([name hasSuffix:@".DataManager"] ||
                [name isEqualToString:@"DataManager"]) {
                dataManager = classes[i];
                break;
            }
        }
        if (classes) {
            free(classes);
        }
        if (!dataManager) {
            LCUpdaterLog(@"HiddenTabs native: DataManager "
                         @"class not found");
            return;
        }
        id shared = nil;
        for (NSString *name in @[@"shared", @"sharedInstance"]) {
            SEL sel = NSSelectorFromString(name);
            if ([dataManager respondsToSelector:sel]) {
                shared = ((id (*)(id, SEL))objc_msgSend)(
                    dataManager, sel);
                break;
            }
        }
        id model = nil;
        if (shared) {
            @try {
                model = [shared valueForKey:@"model"];
            } @catch (__unused NSException *e) {
            }
        }
        if (!model) {
            LCUpdaterLog(@"HiddenTabs native: model "
                         @"unavailable shared=%@", shared);
            return;
        }
        id layout = nil;
        @try {
            layout = [model valueForKey:@"tabLayout"];
        } @catch (__unused NSException *e) {
        }
        LCUpdaterLog(@"HiddenTabs native: model=%@ "
                     @"layout=%@ layoutClass=%@",
                     NSStringFromClass([model class]), layout,
                     layout ? NSStringFromClass([layout class])
                            : @"(null)");
        if (!layout) {
            return;
        }
        // Swift struct boxed by KVC: try mutating selector
        // spellings, then write the value back so @Published
        // fires and the host persists Array(hidden) itself.
        BOOL mutated = NO;
        for (NSString *tabID in @[@"sources", @"tweaks"]) {
            for (NSString *name in
                 @[@"setVisible:for:", @"setVisible:forID:",
                   @"setVisible:forId:"]) {
                SEL sel = NSSelectorFromString(name);
                if ([layout respondsToSelector:sel]) {
                    ((void (*)(id, SEL, BOOL, id))objc_msgSend)(
                        layout, sel, !hide, tabID);
                    mutated = YES;
                    break;
                }
            }
        }
        if (mutated) {
            @try {
                [model setValue:layout forKey:@"tabLayout"];
                LCUpdaterLog(@"HiddenTabs native: layout "
                             @"mutated hide=%d", hide);
            } @catch (NSException *e) {
                LCUpdaterLog(@"HiddenTabs native: setValue "
                             @"failed %@", e.reason);
            }
        } else {
            LCUpdaterLog(@"HiddenTabs native: no setVisible "
                         @"selector on layout");
        }
    } @catch (NSException *e) {
        LCUpdaterLog(@"HiddenTabs native: exception %@",
                     e.reason);
    }
}

static void LCAppUpdaterApplyHideHostTabs(void) {
    // No HostTabAPIPresent gate: at constructor time the
    // Swift helper class may not be registered yet, and
    // gating on it silently dropped the write (Hide
    // switch "stopped working", 2026-12-27). The
    // hide/everOn check below is the real opt-in gate;
    // writing LCHiddenTabs on an old host is inert.
    BOOL hide = LCUpdaterHideHostTabsEnabled();
    NSUserDefaults *defaults =
        [NSUserDefaults standardUserDefaults];
    // Never touch the host key unless our switch was ever
    // on: OFF-by-default must not un-hide tabs the user
    // hid in host settings (review 2026-12-27).
    BOOL everOn = [defaults boolForKey:
        @"LCAppUpdaterHideHostTabsEverOn"];
    if (!hide && !everOn) {
        return;
    }
    NSArray *existing =
        [defaults arrayForKey:LCUpdaterHostHiddenTabsKey];
    NSArray<NSString *> *merged =
        LCUpdaterHiddenTabsByApplying(hide, existing);
    LCUpdaterLog(@"HiddenTabs hide=%d before=%@ after=%@",
                 hide, existing ?: @[], merged);
    if (![merged isEqualToArray:existing ?: @[]]) {
        [defaults setObject:merged
                     forKey:LCUpdaterHostHiddenTabsKey];
        [defaults synchronize];
    }
    // Read-back verification against the native suite/key
    // (UserDefaults.standard / LCHiddenTabs, upstream
    // LCTabLayout). A mismatch means another writer (host
    // layout persist) clobbered us; log it, re-assert once.
    NSArray<NSString *> *readback =
        [defaults stringArrayForKey:LCUpdaterHostHiddenTabsKey];
    BOOL ok = hide
        ? ([readback containsObject:@"sources"] &&
           [readback containsObject:@"tweaks"])
        : (![readback containsObject:@"sources"] &&
           ![readback containsObject:@"tweaks"]);
    LCUpdaterLog(@"HiddenTabs readback=%@ ok=%d",
                 readback ?: @[], ok);
    if (!ok) {
        [defaults setObject:merged
                     forKey:LCUpdaterHostHiddenTabsKey];
        [defaults synchronize];
        LCUpdaterLog(@"HiddenTabs re-asserted readback=%@",
                     [defaults stringArrayForKey:
                         LCUpdaterHostHiddenTabsKey] ?: @[]);
    }
    static NSInteger lastNativeHide = -1;
    if (lastNativeHide != (NSInteger)hide) {
        lastNativeHide = (NSInteger)hide;
        LCAppUpdaterApplyHideHostTabsNative(hide);
    }
}

void LCUpdaterSetHideHostTabsEnabled(BOOL enabled) {
    NSUserDefaults *defaults =
        [NSUserDefaults standardUserDefaults];
    [defaults setBool:enabled forKey:LCUpdaterHideHostTabsKey];
    if (enabled) {
        [defaults setBool:YES
                   forKey:@"LCAppUpdaterHideHostTabsEverOn"];
    }
    LCAppUpdaterApplyHideHostTabs();
    if (!enabled) {
        // One-shot restore done; stop touching host key.
        [defaults removeObjectForKey:
            @"LCAppUpdaterHideHostTabsEverOn"];
        [defaults synchronize];
    }
}

// Registration has no return value, so "registered" was
// an assumption: a host that silently dropped the item
// (hidden, duplicate tag, layout race) left no entry at
// all once the overlay suppressed. Verify against the
// host's tabBarItems (class or shared instance, several
// spellings) and only then suppress the overlay; not
// found keeps the overlay and logs. The host may build
// its layout after our constructor, so re-probe briefly.
static NSArray *LCAppUpdaterHostTabBarItems(Class helper) {
    NSArray<NSString *> *names = @[
        @"tabBarItems", @"registeredTabBarItems",
        @"tabItems", @"allTabBarItems", @"tabs"];
    NSMutableArray *targets = [NSMutableArray array];
    if (helper) {
        [targets addObject:helper];
    }
    for (NSString *name in @[@"sharedInstance",
                             @"sharedHelper", @"shared"]) {
        SEL sel = NSSelectorFromString(name);
        if (helper && [helper respondsToSelector:sel]) {
            id instance = LCCallClass(helper, sel);
            if (instance) {
                [targets addObject:instance];
            }
        }
    }
    for (id target in targets) {
        for (NSString *name in names) {
            SEL sel = NSSelectorFromString(name);
            if (![target respondsToSelector:sel]) {
                continue;
            }
            id value = nil;
            @try {
                value = ((LCIdImp)objc_msgSend)(target, sel);
            } @catch (__unused NSException *exception) {
                value = nil;
            }
            if ([value isKindOfClass:[NSArray class]]) {
                return value;
            }
        }
        // Swift property not exposed as a selector may
        // still answer KVC.
        @try {
            id value = [target valueForKey:@"tabBarItems"];
            if ([value isKindOfClass:[NSArray class]]) {
                return value;
            }
        } @catch (__unused NSException *exception) {
        }
    }
    return nil;
}

static BOOL LCAppUpdaterVerifyHostTabRegistration(
    Class helper, BOOL helperPresent) {
    NSArray *items = LCAppUpdaterHostTabBarItems(helper);
    BOOL found = LCUpdaterTabBarItemsContainTag(
        items, @"lcappupdater");
    LCAppUpdaterHostTabRegisteredFlag =
        LCUpdaterHostTabSuppressesOverlay(helperPresent,
                                          found);
    LCUpdaterLog(@"Host tab verify items=%@ tagFound=%d "
                 @"overlaySuppressed=%d",
                 items ? @(items.count) : @"unavailable",
                 found, LCAppUpdaterHostTabRegisteredFlag);
    if (found) {
        // Late verification (layout built after the
        // constructor): re-run overlay install so the
        // capsule path stands down for the official tab.
        dispatch_async(dispatch_get_main_queue(), ^{
            [[LCUpdaterUI sharedUI] installOverlay];
        });
    }
    return found;
}

static void LCAppUpdaterRegisterHostTab(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class helper = objc_getClass("LCUITweakHelper");
        SEL sel = NSSelectorFromString(
            @"registerTabBarItem:tag:tabBarText:"
            @"tabBarSystemImage:");
        BOOL helperPresent =
            helper && [helper respondsToSelector:sel];
        if (!helperPresent) {
            LCUpdaterLog(@"Host tab API unavailable, "
                         @"overlay only");
            return;
        }
        UIViewController * (^builder)(void) = ^{
            return [[LCUpdaterUI sharedUI]
                makeManagerViewController];
        };
        @try {
            ((void (*)(id, SEL, id, id, id, id))objc_msgSend)(
                helper, sel, builder, @"lcappupdater",
                LCLocalized(@"Update"),
                @"arrow.down.circle.fill");
            // No return value: verify the tag actually
            // landed in tabBarItems before suppressing
            // the overlay. Unverified keeps the overlay
            // (possible double entry beats no entry);
            // re-probe while the host builds its layout.
            if (!LCAppUpdaterVerifyHostTabRegistration(
                    helper, helperPresent)) {
                LCUpdaterLog(@"Host tab registration "
                             @"unverified; overlay kept, "
                             @"re-probing");
                for (NSNumber *delay in @[@0.5, @2, @5]) {
                    dispatch_after(
                        dispatch_time(
                            DISPATCH_TIME_NOW,
                            (int64_t)(delay.doubleValue *
                                      NSEC_PER_SEC)),
                        dispatch_get_main_queue(), ^{
                            if (!LCAppUpdaterHostTabRegisteredFlag) {
                                LCAppUpdaterVerifyHostTabRegistration(
                                    helper, helperPresent);
                            }
                        });
                }
            }
        } @catch (NSException *exception) {
            LCUpdaterLog(@"Host tab registration failed: %@, "
                         @"overlay kept", exception);
            return;
        }
        // Plugin-manager settings page (same helper).
        // Builder must be a block defined in this image:
        // the host derives our identifier from dladdr.
        SEL settingsSel = NSSelectorFromString(
            @"registerSettingsPage:");
        if ([helper respondsToSelector:settingsSel]) {
            UIViewController * (^settingsBuilder)(void) = ^{
                return [[LCUpdaterUI sharedUI]
                    makeSettingsViewController];
            };
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(
                    helper, settingsSel, settingsBuilder);
                LCUpdaterLog(@"Host settings page registered");
            } @catch (NSException *exception) {
                LCUpdaterLog(@"Host settings page "
                             @"registration failed: %@",
                             exception);
            }
        }
    });
}

static void LCAppUpdaterAttemptStart(void) {
    static BOOL cleanupDone = NO;
    if (!LCUpdaterIsHostUI()) {
        return;
    }
    if (!cleanupDone) {
        cleanupDone = YES;
        // Entry is locked to Sources Overlay. Clear legacy
        // floating preferences and remove the old virtual
        // .app before LiveContainer scans
        // Documents/Applications.
        LCUpdaterClearLegacyFloatingButtonPreference();
        LCUpdaterEntryModeMigrateIfNeeded();
        LCUpdaterClearStaleEntrySelection();
        LCUpdaterRemoveLegacyEntryApp();
        LCAppUpdaterMigrateToUIAddOns();
        LCAppUpdaterRegisterHostTab();
    }
    // Every attempt, not just first cleanup: if the
    // constructor ran before host-UI was detectable, the
    // foreground retry must still re-assert LCHiddenTabs
    // before the next launch reads it.
    LCAppUpdaterApplyHideHostTabs();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!LCUpdaterIsHostUI()) {
            return;
        }
        [[LCUpdaterCore sharedCore] start];
    });
}

__attribute__((constructor))
static void LCAppUpdaterEntry(void) {
    // Before anything else: SharedModel reads
    // LCHiddenTabs when the host builds its tab layout,
    // which can precede our first host-UI detection.
    LCAppUpdaterApplyHideHostTabs();
    LCAppUpdaterAttemptStart();
    // Retry on every foregrounding until start lands.
    // Registered unconditionally: in a guest process the
    // attempt is gated out by LCUpdaterIsHostUI.
    NSNotificationCenter *center =
        [NSNotificationCenter defaultCenter];
    for (NSNotificationName name in @[
             UIApplicationDidBecomeActiveNotification,
             UIApplicationWillEnterForegroundNotification]) {
        [center addObserverForName:name
                            object:nil
                             queue:[NSOperationQueue mainQueue]
                        usingBlock:^(__unused NSNotification *note) {
                            LCAppUpdaterAttemptStart();
                        }];
    }
}
