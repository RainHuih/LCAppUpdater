// LCAppUpdater — optional local notification for background update
// checks. Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterNotifications.h"
#import "LCUpdaterBadgePolicy.h"
#import "LCUpdaterFollowPolicy.h"
#import "LCUpdaterBackgroundDownloadPolicy.h"
#import "LCUpdaterBatchPolicy.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterSelfUpdate.h"
#import "LCUpdaterService.h"
#import "LCUpdaterTweaks.h"
#import "LCUpdaterVersionOrder.h"
#import "LCUpdaterUI.h"
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <objc/runtime.h>

NSString * const LCUpdaterNotifyUpdatesDefaultsKey =
    @"LCAppUpdaterNotifyUpdates";
/// Transient dedupe state, deliberately not in the config-backup
/// whitelist: restoring a backup must not suppress a notification
/// for updates this device has never announced. The ordinary key
/// predates follows: it stored the newline-joined identifier set
/// of the last notified update set. It now stores an array of
/// identifiers (a crafted version/bundle containing a newline
/// split the joined form into phantom marks); the legacy
/// newline-joined string is still read and migrated on write.
static NSString * const kLastNotifiedFingerprintKey =
    @"LCAppUpdaterLastNotifiedUpdateSet";
/// Priority dedupe store: every followed-app update identity
/// ("follow:<bundle>|<version>|<build>") already announced. Never
/// cleared — unfollow/refollow of the same version must not
/// re-notify, and a new version is a new identity. Not in the
/// config-backup whitelist, like the ordinary seen set.
static NSString * const kFollowNotifiedIdentifiersKey =
    @"LCAppUpdaterFollowNotifiedUpdates";
static NSString * const kNotificationIdentifier =
    @"LCAppUpdater.updates";
static NSString * const kFollowNotificationIdentifierPrefix =
    @"LCAppUpdater.follow.";
/// Restored follows still waiting for a baseline seed (their
/// source version was unknown at restore) live under
/// LCUpdaterFollowBaselineSeedPendingDefaultsKey. Persisted
/// so a relaunch before the source appears cannot alert for
/// the version current at restore; seeded (and cleared) at
/// the first evaluation where the source is known. Transient
/// state, deliberately not in the config-backup whitelist;
/// unfollowing clears an app's entry (LCUpdaterService).

/// Deferred evaluation after a sources/bindings restore:
/// snapshots stamped with an older state generation than
/// `kDeferredRestoreGeneration` were built from the
/// pre-restore configuration and must neither seed pending
/// baselines nor drive a notification wave. The post-restore
/// refresh publishes a snapshot stamped at or after it,
/// which clears the deferral. Main queue only, like the
/// evaluation itself.
static BOOL kDeferredRestoreEvaluation = NO;
static NSUInteger kDeferredRestoreGeneration = 0;

void LCUpdaterDeferUpdateEvaluationUntilRefreshedSnapshot(void) {
    kDeferredRestoreGeneration =
        [[LCUpdaterService sharedService]
            noteRestoredConfiguration];
    kDeferredRestoreEvaluation = YES;
}

static BOOL LCUpdaterSnapshotPredatesDeferredRestore(
    LCUpdaterSnapshot *snapshot) {
    return kDeferredRestoreEvaluation &&
        (!snapshot ||
         snapshot.stateGeneration < kDeferredRestoreGeneration);
}

static void LCUpdaterClearDeferredRestoreIfRefreshed(
    LCUpdaterSnapshot *snapshot) {
    if (kDeferredRestoreEvaluation && snapshot &&
        snapshot.stateGeneration >= kDeferredRestoreGeneration) {
        kDeferredRestoreEvaluation = NO;
    }
}

BOOL LCUpdaterNotifyUpdatesEnabled(void) {
    return [[NSUserDefaults standardUserDefaults]
        boolForKey:LCUpdaterNotifyUpdatesDefaultsKey];
}

void LCUpdaterSetNotifyUpdatesEnabled(BOOL enabled) {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
        forKey:LCUpdaterNotifyUpdatesDefaultsKey];
}

static void (^kDownloadNotificationTapHandler)(NSString *, NSString *);

void LCUpdaterSetDownloadNotificationTapHandler(
    void (^handler)(NSString *identifier, NSString *token)) {
    kDownloadNotificationTapHandler = [handler copy];
    LCUpdaterInstallUpdateNotificationDelegate();
}

/// Foreground presentation: without a delegate, iOS suppresses
/// banners while LiveContainer is in the foreground, so an update
/// alert scheduled from a foreground check was invisible. This
/// delegate presents our alert (banner/list/sound) and chains any
/// host delegate instead of clobbering it.
@interface LCUpdaterNotificationDelegate
    : NSObject <UNUserNotificationCenterDelegate>
@property (nonatomic, weak, nullable) id<UNUserNotificationCenterDelegate> hostDelegate;
/// Notifications/responses currently being forwarded to the
/// host delegate. A chaining delegate on the other side can
/// form a cycle (theirs chains ours, ours chains theirs);
/// re-entering with the same notification/response breaks
/// the cycle instead of recursing to a stack overflow.
@property (nonatomic, strong) NSMutableSet *forwarding;
+ (instancetype)sharedDelegate;
@end

@implementation LCUpdaterNotificationDelegate
- (instancetype)init {
    self = [super init];
    if (self) {
        _forwarding = [NSMutableSet set];
    }
    return self;
}
/// YES (and records the object) when forwarding may proceed;
/// NO when this exact notification/response is already being
/// forwarded — a delegate cycle re-entering us.
- (BOOL)beginForwarding:(id)object {
    @synchronized (self) {
        if ([self.forwarding containsObject:object]) {
            return NO;
        }
        [self.forwarding addObject:object];
        return YES;
    }
}
- (void)endForwarding:(id)object {
    @synchronized (self) {
        [self.forwarding removeObject:object];
    }
}
+ (instancetype)sharedDelegate {
    static LCUpdaterNotificationDelegate *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterNotificationDelegate alloc] init];
    });
    return instance;
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    NSString *requestIdentifier = notification.request.identifier;
    BOOL ours = [requestIdentifier
            isEqualToString:kNotificationIdentifier] ||
        [requestIdentifier hasPrefix:
            kFollowNotificationIdentifierPrefix] ||
        [requestIdentifier hasPrefix:@"LCAppUpdater.download."];
    UNNotificationPresentationOptions oursOptions =
        UNNotificationPresentationOptionBanner |
        UNNotificationPresentationOptionList |
        UNNotificationPresentationOptionSound;
    id<UNUserNotificationCenterDelegate> host = self.hostDelegate;
    if (host == self) {
        host = nil;
    }
    if ([host respondsToSelector:
            @selector(userNotificationCenter:willPresentNotification:withCompletionHandler:)] &&
        [self beginForwarding:notification]) {
        __block BOOL completed = NO;
        [host userNotificationCenter:center
             willPresentNotification:notification
               withCompletionHandler:^(UNNotificationPresentationOptions options) {
            if (!completed) {
                completed = YES;
                [self endForwarding:notification];
                completionHandler(ours ? (options | oursOptions) : options);
            }
        }];
        return;
    }
    // No host decision: present ours, preserve the system's
    // foreground suppression for the host's own notifications.
    completionHandler(ours ? oursOptions
                           : UNNotificationPresentationOptionNone);
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))completionHandler {
    if (![self beginForwarding:response]) {
        // Delegate cycle re-entering us: complete without
        // re-running the tap handler or forwarding again.
        completionHandler();
        return;
    }
    NSString *identifier = response.notification.request.identifier;
    BOOL downloadTap =
        [identifier hasPrefix:@"LCAppUpdater.download."] &&
        [response.actionIdentifier
            isEqualToString:UNNotificationDefaultActionIdentifier];
    BOOL updateTap =
        ([identifier isEqualToString:kNotificationIdentifier] ||
         [identifier hasPrefix:
             kFollowNotificationIdentifierPrefix]) &&
        [response.actionIdentifier
            isEqualToString:UNNotificationDefaultActionIdentifier];
    if (updateTap) {
        // Jump to the manager: official host tab on new
        // LC (presentManager selectTabs), sheet/overlay
        // guards on old LC.
        dispatch_async(dispatch_get_main_queue(), ^{
            [[LCUpdaterUI sharedUI] presentManager];
        });
    }
    if (downloadTap && kDownloadNotificationTapHandler) {
        // Present the pending outcome card now, on the tap —
        // the card is built fresh against the current host, so
        // no stale host/action target from before backgrounding
        // is involved. Still chain the host delegate below.
        void (^handler)(NSString *, NSString *) =
            kDownloadNotificationTapHandler;
        NSString *token = response.notification.request.content
            .userInfo[@"LCAppUpdaterDownloadToken"];
        dispatch_async(dispatch_get_main_queue(), ^{
            handler(identifier,
                    [token isKindOfClass:[NSString class]]
                        ? token : nil);
        });
    }
    id<UNUserNotificationCenterDelegate> host = self.hostDelegate;
    if (host == self) {
        host = nil;
    }
    if ([host respondsToSelector:
            @selector(userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:)]) {
        __block BOOL completed = NO;
        [host userNotificationCenter:center
            didReceiveNotificationResponse:response
                     withCompletionHandler:^{
            if (!completed) {
                completed = YES;
                [self endForwarding:response];
                completionHandler();
            }
        }];
        return;
    }
    [self endForwarding:response];
    completionHandler();
}
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    openSettingsForNotification:(UNNotification *)notification {
    id<UNUserNotificationCenterDelegate> host = self.hostDelegate;
    if (host == self) {
        host = nil;
    }
    if ([host respondsToSelector:
            @selector(userNotificationCenter:openSettingsForNotification:)] &&
        [self beginForwarding:notification]) {
        [host userNotificationCenter:center
            openSettingsForNotification:notification];
        [self endForwarding:notification];
    }
}
@end

void LCUpdaterInstallUpdateNotificationDelegate(void) {
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    LCUpdaterNotificationDelegate *delegate =
        [LCUpdaterNotificationDelegate sharedDelegate];
    if (center.delegate == delegate) {
        return;
    }
    // Install once, chaining whoever held the slot then.
    // If another delegate has since taken the slot, it may
    // already chain us; stealing the slot back and chaining
    // it in return forms A->B->A, and two such delegates
    // re-installing on every evaluation ping-pong forever.
    // The successor owns the slot now — background delivery
    // is unaffected, and if it chains us we still present.
    // Only a cleared (nil) slot is reclaimed.
    static BOOL installedOnce = NO;
    if (installedOnce && center.delegate != nil) {
        return;
    }
    // Chain the host delegate; never clobber it. A nil slot
    // clears any stale chain from a previous install.
    delegate.hostDelegate = center.delegate;
    center.delegate = delegate;
    installedOnce = YES;
}

/// Shared presentable check: authorized AND a presentation
/// surface actually enabled. Authorized with banners,
/// Notification Center and lock screen all off would post
/// alerts nobody sees while recording dedupe, burning the
/// announcement. Provisional (quiet) delivery counts alone.
static BOOL LCUpdaterNotificationSettingsArePresentable(
    UNNotificationSettings *settings) {
    UNAuthorizationStatus status = settings.authorizationStatus;
    BOOL authorized =
        status == UNAuthorizationStatusAuthorized ||
        status == UNAuthorizationStatusProvisional ||
        status == UNAuthorizationStatusEphemeral;
    return LCUpdaterNotificationSettingsPresentable(
        authorized,
        status == UNAuthorizationStatusProvisional,
        settings.alertSetting == UNNotificationSettingEnabled,
        settings.notificationCenterSetting ==
            UNNotificationSettingEnabled,
        settings.lockScreenSetting == UNNotificationSettingEnabled);
}

void LCUpdaterUpdateNotificationAuthorization(
    void (^completion)(BOOL authorized, BOOL determined)) {
    [[UNUserNotificationCenter currentNotificationCenter]
        getNotificationSettingsWithCompletionHandler:
            ^(UNNotificationSettings *settings) {
        // "Authorized" here means presentable (see above): the
        // Settings toggle and the follow denied-card must not
        // claim alerts work when every surface is off.
        BOOL authorized =
            LCUpdaterNotificationSettingsArePresentable(settings);
        BOOL determined = settings.authorizationStatus !=
            UNAuthorizationStatusNotDetermined;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(authorized, determined);
            }
        });
    }];
}

void LCUpdaterRequestUpdateNotificationPermission(
    void (^completion)(BOOL granted)) {
    LCUpdaterInstallUpdateNotificationDelegate();
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    [center requestAuthorizationWithOptions:
        (UNAuthorizationOptionAlert | UNAuthorizationOptionSound |
         UNAuthorizationOptionBadge)
        completionHandler:^(BOOL granted, NSError * _Nullable error) {
            if (error) {
                LCUpdaterLog(@"Notification permission request failed: %@",
                             LCUpdaterLocalizedErrorMessage(error));
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) {
                    completion(granted);
                }
            });
        }];
}

void LCUpdaterRemoveDeliveredDownloadNotification(NSString *identifier) {
    if (!identifier.length) { return; }
    [[UNUserNotificationCenter currentNotificationCenter]
        removeDeliveredNotificationsWithIdentifiers:@[identifier]];
}
void LCUpdaterPostDownloadNotification(NSString *appName,
                                       NSString *version,
                                       NSString *bundleIdentifier,
                                       BOOL success,
                                       NSString *message,
                                       NSString *token,
                                       void (^completion)(BOOL posted)) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterPostDownloadNotification(appName, version,
                bundleIdentifier, success, message, token, completion);
        });
        return;
    }
    LCUpdaterInstallUpdateNotificationDelegate();
    // Hold a background task across the async settings/add
    // round-trip: the download's own task may already have ended,
    // and suspension here would lose the notification.
    __block UIBackgroundTaskIdentifier task =
        UIBackgroundTaskInvalid;
    __block BOOL finished = NO;
    void (^finish)(BOOL) = ^(BOOL posted) {
        if (finished) {
            return;
        }
        finished = YES;
        if (task != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:task];
            task = UIBackgroundTaskInvalid;
        }
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(posted);
            });
        }
    };
    void (^endTask)(void) = ^{ finish(NO); };
    task = [[UIApplication sharedApplication]
        beginBackgroundTaskWithName:@"LCAppUpdater.DownloadNotify"
        expirationHandler:^{ endTask(); }];
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    void (^post)(void) = ^{
        if (finished) { return; } // expiry already fell back in-app
        [center getNotificationSettingsWithCompletionHandler:
            ^(UNNotificationSettings *settings) {
            if (finished) { return; }
            // Provisional / alerts-off would hide the confirm
            // behind an invisible notification: fall back in-app.
            BOOL authorized =
                settings.authorizationStatus ==
                    UNAuthorizationStatusAuthorized ||
                settings.authorizationStatus ==
                    UNAuthorizationStatusEphemeral;
            if (!LCUpdaterDownloadNotificationTappable(
                    authorized,
                    settings.authorizationStatus ==
                        UNAuthorizationStatusProvisional,
                    settings.alertSetting ==
                        UNNotificationSettingEnabled)) {
                finish(NO);
                return;
            }
            UNMutableNotificationContent *content =
                [[UNMutableNotificationContent alloc] init];
            NSString *name = appName.length ? appName
                : LCLocalized(@"Download App");
            content.title = success
                ? LCLocalizedFormat(@"%@ Downloaded", name)
                : LCLocalizedFormat(@"%@ Download Failed", name);
            content.body = message.length ? message
                : (version.length
                    ? LCLocalizedFormat(
                        @"Version %@ is ready to install.", version)
                    : LCLocalized(@"Ready to install."));
            content.sound = [UNNotificationSound defaultSound];
            NSString *identifier =
                LCUpdaterDownloadNotificationIdentifier(bundleIdentifier,
                                                        appName, version);
            content.userInfo = @{@"LCAppUpdaterDownloadIdentifier":
                                     identifier,
                                 @"LCAppUpdaterDownloadToken":
                                     token ?: @""};
            UNNotificationRequest *request = [UNNotificationRequest
                requestWithIdentifier:identifier
                              content:content
                              trigger:nil];
            [center addNotificationRequest:request
                     withCompletionHandler:^(NSError * _Nullable error) {
                if (error) {
                    LCUpdaterLog(@"Download notification failed: %@",
                                 LCUpdaterLocalizedErrorMessage(error));
                }
                finish(error == nil);
            }];
        }];
    };
    // Permission race: the user backgrounded the download and the
    // authorization prompt from that tap may still be undecided
    // when a fast download finishes. If still undetermined, ask
    // now and post on grant instead of silently dropping it.
    [center getNotificationSettingsWithCompletionHandler:
        ^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus ==
                UNAuthorizationStatusNotDetermined) {
            LCUpdaterRequestUpdateNotificationPermission(
                ^(BOOL granted) {
                if (finished) { return; }
                if (granted) {
                    post();
                } else {
                    finish(NO);
                }
            });
            return;
        }
        post();
    }];
}

/// One evaluation posts at a time (main queue only): the fingerprint
/// is stored only after the async settings/add round-trip, so two
/// overlapping evaluations of the same set would otherwise both pass
/// the dedupe check and post twice. An evaluation that arrives while
/// one is in flight is replayed once it finishes, against the then
/// current set.
static BOOL kNotificationEvaluationInFlight = NO;
static BOOL kNotificationEvaluationPending = NO;

/// Coalescing: a background wave lands in legs — app refresh,
/// plugin check and tweak check each call LCUpdaterEvaluate… as
/// they finish, seconds apart. Evaluating each leg immediately
/// posted one notification per growing set (fingerprint changed
/// every leg). Instead every call (re)arms a ~3s debounce; only
/// the quiet-period expiry evaluates, once, against the whole set.
/// If a leg is still running at expiry, wait another interval
/// (bounded, so a hung check cannot suppress notifications
/// forever) rather than announcing a partial set.
static NSTimer *kNotificationDebounceTimer = nil;
static NSUInteger kNotificationDebounceWaits = 0;
static const NSTimeInterval kNotificationDebounceInterval = 3.0;
static const NSUInteger kNotificationDebounceMaxWaits = 10;

static void LCUpdaterEvaluateUpdateNotificationNow(void);
@class LCUpdaterFollowSelectionContext;
static LCUpdaterFollowSelectionContext *
LCUpdaterFollowSelectionContextForSnapshot(
    LCUpdaterSnapshot *snapshot);

/// Background task held across the debounce + evaluation, so
/// backgrounding the app mid-debounce does not lose the alert.
/// The timer also runs in common modes, so it fires while the
/// run loop is tracking (scrolling, modal presentation).
// UIBackgroundTaskInvalid is an extern const, not a compile-time
// constant, so it cannot initialize a file-scope variable; track
// "held" separately instead of using it as the sentinel value.
static UIBackgroundTaskIdentifier kNotificationBackgroundTask;
static BOOL kNotificationBackgroundTaskHeld = NO;

static void LCUpdaterEndNotificationBackgroundTask(void) {
    if (kNotificationBackgroundTaskHeld) {
        kNotificationBackgroundTaskHeld = NO;
        [[UIApplication sharedApplication]
            endBackgroundTask:kNotificationBackgroundTask];
        kNotificationBackgroundTask = UIBackgroundTaskInvalid;
    }
}

static void LCUpdaterBeginNotificationBackgroundTask(void) {
    if (kNotificationBackgroundTaskHeld) {
        return;
    }
    kNotificationBackgroundTask = [[UIApplication sharedApplication]
        beginBackgroundTaskWithName:@"LCAppUpdater.UpdateAlerts"
                  expirationHandler:^{
        // Time is up: evaluate what we have now rather than losing
        // the alert with the suspended debounce timer.
        UIBackgroundTaskIdentifier expiring = kNotificationBackgroundTask;
        BOOL wasHeld = kNotificationBackgroundTaskHeld;
        kNotificationBackgroundTaskHeld = NO;
        kNotificationBackgroundTask = UIBackgroundTaskInvalid;
        if (kNotificationDebounceTimer) {
            [kNotificationDebounceTimer invalidate];
            kNotificationDebounceTimer = nil;
            kNotificationDebounceWaits = kNotificationDebounceMaxWaits;
            LCUpdaterEvaluateUpdateNotificationNow();
        }
        if (wasHeld && expiring != UIBackgroundTaskInvalid) {
            [[UIApplication sharedApplication] endBackgroundTask:expiring];
        }
    }];
    kNotificationBackgroundTaskHeld =
        kNotificationBackgroundTask != UIBackgroundTaskInvalid;
}

static void LCUpdaterArmNotificationDebounce(void) {
    LCUpdaterBeginNotificationBackgroundTask();
    // Prebuild selection index + binding pairs off-main during
    // the 3s debounce: first evaluation otherwise built both
    // (8879 entries) on the main queue in one frame.
    LCUpdaterSnapshot *prebuildSnapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    if (prebuildSnapshot) {
        dispatch_async(
            dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                (void)LCUpdaterFollowSelectionContextForSnapshot(
                    prebuildSnapshot);
                (void)[[LCUpdaterService sharedService]
                    followBindingPairsForSnapshot:
                        prebuildSnapshot];
            });
    }
    [kNotificationDebounceTimer invalidate];
    kNotificationDebounceTimer = [NSTimer
        timerWithTimeInterval:kNotificationDebounceInterval
                      repeats:NO
                        block:^(__unused NSTimer *timer) {
        kNotificationDebounceTimer = nil;
        LCUpdaterEvaluateUpdateNotificationNow();
    }];
    [[NSRunLoop mainRunLoop] addTimer:kNotificationDebounceTimer
                              forMode:NSRunLoopCommonModes];
}

static void LCUpdaterFinishNotificationEvaluation(void) {
    kNotificationEvaluationInFlight = NO;
    LCUpdaterEndNotificationBackgroundTask();
    if (kNotificationEvaluationPending) {
        kNotificationEvaluationPending = NO;
        LCUpdaterArmNotificationDebounce();
    }
}

void LCUpdaterEvaluateUpdateNotification(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterEvaluateUpdateNotification();
        });
        return;
    }
    LCUpdaterInstallUpdateNotificationDelegate();
    if (kNotificationEvaluationInFlight) {
        kNotificationEvaluationPending = YES;
        return;
    }
    LCUpdaterArmNotificationDebounce();
}

/// YES when an empty update set can be trusted as "nothing
/// pending": every leg of the wave has finished successfully.
/// A partial/failed empty (source error, tweak/plugin check not
/// run yet or failed) must not clear the dedupe fingerprint —
/// clearing would renotify the same updates once the missing leg
/// lands.
static BOOL LCUpdaterUpdateSetIsAuthoritative(
    LCUpdaterSnapshot *snapshot) {
    if (!snapshot ||
        [LCUpdaterService sharedService].refreshInFlight) {
        return NO;
    }
    for (LCSourceStatus *status in snapshot.jsonStatuses ?: @[]) {
        if (status.errorMessage.length) {
            return NO;
        }
    }
    for (LCSourceStatus *status in snapshot.gitHubStatuses ?: @[]) {
        if (status.errorMessage.length) {
            return NO;
        }
    }
    LCUpdaterTweakManager *tweaks = [LCUpdaterTweakManager sharedManager];
    if (tweaks.backgroundUpdateCheckRunning ||
        !tweaks.backgroundUpdateCheckCompleted) {
        return NO;
    }
    LCUpdaterSelfUpdate *plugin = [LCUpdaterSelfUpdate sharedUpdater];
    if (plugin.updateCheckInFlight || !plugin.lastUpdateCheckSucceeded) {
        return NO;
    }
    return YES;
}

/// Stored ordinary seen set: an array of identifiers. The legacy
/// newline-joined string (the pre-follow fingerprint format) is
/// read once and migrated to the array on the next write; every
/// stored identifier is canonicalized on read so a mark stored
/// with a padded version or an unescaped '%' still matches the
/// current candidate instead of re-notifying.
static NSArray<NSString *> *LCUpdaterOrdinarySeenIdentifiers(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kLastNotifiedFingerprintKey];
    NSArray *raw = nil;
    if ([stored isKindOfClass:[NSArray class]]) {
        raw = (NSArray *)stored;
    } else if ([stored isKindOfClass:[NSString class]] &&
               [(NSString *)stored length]) {
        raw = [(NSString *)stored
            componentsSeparatedByString:@"\n"];
    } else {
        return @[];
    }
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id entry in raw) {
        if (![entry isKindOfClass:[NSString class]] ||
            ![(NSString *)entry length]) {
            continue;
        }
        NSString *canonical =
            LCUpdaterCanonicalizedNotificationIdentifier(entry);
        if (canonical.length &&
            ![seen containsObject:canonical]) {
            [seen addObject:canonical];
            [identifiers addObject:canonical];
        }
    }
    return identifiers;
}

static void LCUpdaterStoreOrdinarySeenIdentifiers(
    NSArray<NSString *> *identifiers) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    // Cap far above any plausible pending-update count:
    // the stored array is sorted, so tail truncation at
    // 500 dropped marks lexicographically — alphabetically
    // early apps re-notified on every evaluation while
    // their update stayed pending.
    identifiers = LCUpdaterIdentifiersCappedToLimit(identifiers, 10000);
    if (identifiers.count) {
        [defaults setObject:identifiers
                     forKey:kLastNotifiedFingerprintKey];
    } else {
        [defaults removeObjectForKey:kLastNotifiedFingerprintKey];
    }
}

static NSArray<NSString *> *LCUpdaterFollowNotifiedIdentifiers(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kFollowNotifiedIdentifiersKey];
    if (![stored isKindOfClass:[NSArray class]]) {
        return @[];
    }
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id entry in (NSArray *)stored) {
        if (![entry isKindOfClass:[NSString class]] ||
            ![(NSString *)entry length]) {
            continue;
        }
        NSString *canonical =
            LCUpdaterCanonicalizedNotificationIdentifier(entry);
        if (canonical.length &&
            ![seen containsObject:canonical]) {
            [seen addObject:canonical];
            [identifiers addObject:canonical];
        }
    }
    return identifiers;
}

static void LCUpdaterRecordFollowNotifiedIdentifier(
    NSString *identifier) {
    if (!identifier.length) {
        return;
    }
    NSMutableArray<NSString *> *identifiers =
        [LCUpdaterFollowNotifiedIdentifiers() mutableCopy];
    if (![identifiers containsObject:identifier]) {
        [identifiers addObject:identifier];
        // Chronological append, tail = newest; cap above
        // the 1000-follow store cap so a still-current
        // followed version's mark is not evicted into a
        // re-notify.
        identifiers = [LCUpdaterIdentifiersCappedToLimit(identifiers, 5000)
            mutableCopy];
        [[NSUserDefaults standardUserDefaults] setObject:identifiers
            forKey:kFollowNotifiedIdentifiersKey];
    }
}

static NSDictionary<NSString *, NSDictionary *> *
LCUpdaterFollowBaselines(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id stored = [defaults
        objectForKey:LCUpdaterFollowBaselinesDefaultsKey];
    NSDictionary *sanitized =
        LCUpdaterSanitizedFollowBaselines(stored);
    if (stored && ![sanitized isEqual:stored]) {
        // One-time writeback, as in followedApps: oversized
        // imported fields must not stay in defaults being
        // re-parsed on every read.
        if (sanitized.count) {
            [defaults setObject:sanitized
                         forKey:LCUpdaterFollowBaselinesDefaultsKey];
        } else {
            [defaults removeObjectForKey:
                LCUpdaterFollowBaselinesDefaultsKey];
        }
    }
    return sanitized;
}

static void LCUpdaterStoreFollowBaselines(
    NSDictionary<NSString *, NSDictionary *> *baselines) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (baselines.count) {
        [defaults setObject:baselines
                     forKey:LCUpdaterFollowBaselinesDefaultsKey];
    } else {
        [defaults removeObjectForKey:
            LCUpdaterFollowBaselinesDefaultsKey];
    }
}

static NSString *LCUpdaterTrimmedVersionComponent(NSString *value) {
    NSString *trimmed = [value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length ? trimmed : nil;
}

/// Manual-binding identity pairs in this snapshot, from the
/// service's one shared builder: every stored binding
/// resolved against the library (an uninstalled X bound to
/// source bundle Y keeps its pair, so the equivalence is
/// symmetric from Y's side), minus a binding ignored
/// because installed X also bundle-matches.
static NSArray<NSArray<NSString *> *> *
LCUpdaterBindingPairs(LCUpdaterSnapshot *snapshot) {
    return [[LCUpdaterService sharedService]
        followBindingPairsForSnapshot:snapshot];
}

/// Bundle keys naming the same app as `bundleKey` through
/// manual bindings, symmetric from either identity (the
/// source identity Y resolves to X even after X is
/// uninstalled and no match remains).
static NSArray<NSString *> *LCUpdaterEquivalentBundleKeys(
    LCUpdaterSnapshot *snapshot, NSString *bundleKey) {
    return [[LCUpdaterService sharedService]
        followEquivalentBundleKeysForBundleIdentifier:bundleKey
                                           inSnapshot:snapshot];
}

/// Repo identities recorded on the follow entries for these
/// keys (dual follows under binding equivalents union theirs,
/// so either identity's selection sees the same sources).
static NSArray<NSString *> *LCUpdaterFollowSourceReposForKeys(
    NSDictionary<NSString *, NSDictionary *> *followedApps,
    NSArray<NSString *> *bundleKeys) {
    NSMutableArray<NSString *> *repos = [NSMutableArray array];
    for (NSString *key in bundleKeys ?: @[]) {
        id stored = followedApps[
            LCUpdaterFollowBundleKey(key) ?: @""];
        if ([stored isKindOfClass:[NSDictionary class]]) {
            id entryRepos = ((NSDictionary *)stored)[@"sourceRepos"];
            if ([entryRepos isKindOfClass:[NSArray class]]) {
                [repos addObjectsFromArray:entryRepos];
            }
        }
    }
    return repos;
}

/// Newest source versions of an app across ALL versions of
/// every matching source app, by version comparator — never
/// just each app's date-ordered latestVersion, where a hotfix
/// published after a major hides the major and a locked
/// newest hides an older downloadable version in the same
/// app. Downloadable is per-version
/// (LCUpdaterFollowVersionIsDownloadable): a policy-allowed
/// download URL counts even on a lock-flagged app, matching
/// the UI (post-unlock payloads keep lock:1 with real URLs;
/// Unlock is offered only when nothing downloads). Matching
/// is by bundle key, by usable manual-binding identity (a
/// bound source app whose bundle is blank), or by repo
/// identity recorded on the follow (a GitHub repo whose
/// bundle was only suggested from the installed apps carries
/// a blank bundle after uninstall) — see
/// LCUpdaterFollowSourceAppIncluded. Nil when ANY matching
/// source is LCAppUpdater's own repo: picking the next mirror
/// instead would defeat the self-plugin exclusion (the plugin
/// update is announced by the self-update check, never as a
/// followed app).
///
/// Iterates the snapshot's source statuses, not the flat
/// library, so every version carries its owning status's
/// provenance: `successfullyFetched` only when that status's
/// payload came from a successful network fetch — not a
/// disk-cache read (relaunch/TTL, where usedCache is NO),
/// not a URLCache-served response (source-payload fetches
/// bypass URLCache via LCUpdaterSourcePayloadCachePolicy),
/// not an error fallback serving cached bytes, and not a
/// disabled source (whose apps the library excludes too).
/// Seed-pending baselines seed only from such a version.
/// Per-snapshot index for source selection: evaluation used
/// to rescan every status app (and rebuild the wanted-key
/// set inside the inclusion check) once per followed app —
/// O(follows x library) on the main queue. The index is
/// built once per snapshot (associated object, so its
/// lifetime is the snapshot's) and validated by a cheap
/// fingerprint (generation + counts + display signature)
/// in case a status was toggled in place. Entries keep
/// scan order (seq) so version collection order — and
/// every tie-break downstream — is unchanged.
@interface LCUpdaterFollowSelectionContext : NSObject
@property (nonatomic, strong) NSSet<NSString *> *installedKeys;
@property (nonatomic, strong) NSSet<NSString *> *libraryKeys;
@property (nonatomic, strong) NSDictionary<NSString *, NSArray<NSDictionary *> *> *byBundleKey;
@property (nonatomic, strong) NSDictionary<NSString *, NSArray<NSDictionary *> *> *byRepo;
@property (nonatomic, strong) NSDictionary<NSValue *, NSDictionary *> *byAppPointer;
@property (nonatomic, copy) NSString *fingerprint;
@end
@implementation LCUpdaterFollowSelectionContext
@end

static NSString *LCUpdaterFollowSelectionFingerprint(
    LCUpdaterSnapshot *snapshot) {
    NSUInteger apps = 0;
    NSUInteger fetched = 0;
    for (LCSourceStatus *status in
         [(snapshot.jsonStatuses ?: @[])
             arrayByAddingObjectsFromArray:
                 snapshot.gitHubStatuses ?: @[]]) {
        apps += status.apps.count;
        if (status.payloadSuccessfullyFetched &&
            !status.usedCache && !status.errorMessage.length) {
            fetched++;
        }
    }
    return [NSString stringWithFormat:@"%lu|%lu|%lu|%lu|%lu|%@",
        (unsigned long)snapshot.stateGeneration,
        (unsigned long)apps, (unsigned long)fetched,
        (unsigned long)snapshot.library.count,
        (unsigned long)snapshot.installedApps.count,
        snapshot.displaySignature ?: @""];
}

static LCUpdaterFollowSelectionContext *
LCUpdaterFollowSelectionContextForSnapshot(
    LCUpdaterSnapshot *snapshot) {
    static const char kContextKey;
    NSString *fingerprint =
        LCUpdaterFollowSelectionFingerprint(snapshot);
    LCUpdaterFollowSelectionContext *context =
        objc_getAssociatedObject(snapshot, &kContextKey);
    if (context &&
        [context.fingerprint isEqualToString:fingerprint]) {
        return context;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    NSMutableSet<NSString *> *installedKeys = [NSMutableSet set];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        NSString *key =
            LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (key) {
            [installedKeys addObject:key];
        }
    }
    NSMutableSet<NSString *> *libraryKeys = [NSMutableSet set];
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        NSString *key =
            LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (key) {
            [libraryKeys addObject:key];
        }
    }
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *>
        *byBundleKey = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *>
        *byRepo = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSValue *, NSDictionary *> *byAppPointer =
        [NSMutableDictionary dictionary];
    NSUInteger seq = 0;
    NSArray<LCSourceStatus *> *statuses =
        [(snapshot.jsonStatuses ?: @[])
            arrayByAddingObjectsFromArray:
                snapshot.gitHubStatuses ?: @[]];
    for (LCSourceStatus *status in statuses) {
        if (![service isSourceEnabled:status]) {
            continue;
        }
        BOOL successfullyFetched =
            status.payloadSuccessfullyFetched &&
            !status.usedCache && !status.errorMessage.length;
        for (LCSourceApp *app in status.apps ?: @[]) {
            NSDictionary *entry = @{
                @"app": app,
                @"seq": @(seq++),
                @"fetched": @(successfullyFetched),
            };
            byAppPointer[[NSValue valueWithPointer:
                (__bridge void *)app]] = entry;
            NSString *key =
                LCUpdaterFollowBundleKey(app.bundleIdentifier);
            if (key) {
                if (!byBundleKey[key]) {
                    byBundleKey[key] = [NSMutableArray array];
                }
                [byBundleKey[key] addObject:entry];
            } else if (app.isGitHub &&
                       app.gitHubFullName.length) {
                NSString *repo = [app.gitHubFullName
                    stringByTrimmingCharactersInSet:
                        [NSCharacterSet
                            whitespaceAndNewlineCharacterSet]]
                    .lowercaseString;
                if (repo.length) {
                    if (!byRepo[repo]) {
                        byRepo[repo] = [NSMutableArray array];
                    }
                    [byRepo[repo] addObject:entry];
                }
            }
        }
    }
    context = [[LCUpdaterFollowSelectionContext alloc] init];
    context.installedKeys = installedKeys;
    context.libraryKeys = libraryKeys;
    context.byBundleKey = byBundleKey;
    context.byRepo = byRepo;
    context.byAppPointer = byAppPointer;
    context.fingerprint = fingerprint;
    objc_setAssociatedObject(snapshot, &kContextKey, context,
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return context;
}

static LCUpdaterFollowSourceSelection *
LCUpdaterSourceSelectionForBundleKeys(
    LCUpdaterSnapshot *snapshot, NSArray<NSString *> *bundleKeys,
    NSArray<NSString *> *sourceRepos) {
    NSMutableArray<LCUpdaterFollowSourceVersion *> *versions =
        [NSMutableArray array];
    LCUpdaterService *service = [LCUpdaterService sharedService];
    LCUpdaterFollowSelectionContext *context =
        LCUpdaterFollowSelectionContextForSnapshot(snapshot);
    // Bound source apps for the wanted keys, by pointer: the
    // binding identity is what a blank-bundle source app has
    // instead of a bundle key. Gated by the same rule that
    // drops the binding pair (installed + bundle-listed means
    // the binding is ignored for matching). No stored binding
    // means no library scan at all.
    NSMutableSet<NSValue *> *boundApps = [NSMutableSet set];
    for (NSString *bundleKey in bundleKeys ?: @[]) {
        NSString *key = LCUpdaterFollowBundleKey(bundleKey);
        if (!key ||
            !LCUpdaterFollowBindingIdentityUsable(
                [context.installedKeys containsObject:key],
                [context.libraryKeys containsObject:key]) ||
            ![service appBindingForBundleIdentifier:key]) {
            continue;
        }
        LCInstalledApp *probe = [[LCInstalledApp alloc] init];
        probe.bundleIdentifier = key;
        LCSourceApp *bound = [service
            boundSourceAppForInstalledApp:probe
                                inLibrary:snapshot.library ?: @[]];
        if (bound) {
            [boundApps addObject:
                [NSValue valueWithPointer:(__bridge void *)bound]];
        }
    }
    // Matched entries from the index, restored to scan order.
    NSMutableDictionary<NSNumber *, NSDictionary *> *matched =
        [NSMutableDictionary dictionary];
    for (NSString *bundleKey in bundleKeys ?: @[]) {
        NSString *key = LCUpdaterFollowBundleKey(bundleKey);
        for (NSDictionary *entry in
             key ? context.byBundleKey[key] : nil) {
            matched[entry[@"seq"]] = entry;
        }
    }
    for (id repoValue in sourceRepos ?: @[]) {
        if (![repoValue isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *repo = [(NSString *)repoValue
            stringByTrimmingCharactersInSet:
                [NSCharacterSet
                    whitespaceAndNewlineCharacterSet]]
            .lowercaseString;
        for (NSDictionary *entry in context.byRepo[repo]) {
            matched[entry[@"seq"]] = entry;
        }
    }
    for (NSValue *pointer in boundApps) {
        NSDictionary *entry = context.byAppPointer[pointer];
        if (entry) {
            matched[entry[@"seq"]] = entry;
        }
    }
    NSArray<NSNumber *> *orderedSeqs =
        [matched.allKeys sortedArrayUsingSelector:
            @selector(compare:)];
    // A matching app listed by a successfully fetched status
    // counts as present even when it carries no usable
    // version entry (empty/blank versions produce none
    // below): seed-pending must distinguish that fetched
    // "present, nothing downloadable" answer from absent /
    // cache-only, where the fetched state is still unknown.
    BOOL presentInFetchedPayload = NO;
    for (NSNumber *seq in orderedSeqs) {
        NSDictionary *entry = matched[seq];
        LCSourceApp *app = entry[@"app"];
        BOOL successfullyFetched = [entry[@"fetched"] boolValue];
        BOOL bound = [boundApps containsObject:
            [NSValue valueWithPointer:(__bridge void *)app]];
        if (!LCUpdaterFollowSourceAppIncluded(
                app.bundleIdentifier, app.isGitHub,
                app.gitHubFullName, bundleKeys, sourceRepos,
                bound)) {
            continue;
        }
        if (LCUpdaterAppMatchIsSelfPlugin(app.gitHubFullName,
                app.sourceURL.absoluteString)) {
            return nil;
        }
        if (successfullyFetched) {
            presentInFetchedPayload = YES;
        }
        for (LCSourceVersion *version in app.versions ?: @[]) {
            if (!LCUpdaterTrimmedVersionComponent(
                    version.version)) {
                continue;
            }
            LCUpdaterFollowSourceVersion *versionEntry =
                [[LCUpdaterFollowSourceVersion alloc] init];
            versionEntry.bundleIdentifier = app.bundleIdentifier;
            versionEntry.appName = app.name;
            versionEntry.version =
                LCUpdaterTrimmedVersionComponent(version.version);
            versionEntry.buildVersion =
                LCUpdaterTrimmedVersionComponent(
                    version.buildVersion);
            versionEntry.downloadable =
                LCUpdaterFollowVersionIsDownloadable(
                    app.locked, version.downloadRejected,
                    LCUpdaterEvaluateArchiveDownloadURL(
                        version.downloadURL,
                        version.sourceURL ?: app.sourceURL,
                        app.isGitHub).allowed);
            versionEntry.successfullyFetched = successfullyFetched;
            [versions addObject:versionEntry];
        }
    }
    LCUpdaterFollowSourceSelection *selection =
        LCUpdaterSelectFollowSourceVersions(versions);
    // App-level presence (above) on top of the policy's
    // version-level signal: a fetched listing with no usable
    // version is still present-with-nothing-downloadable,
    // unless a downloadable version exists in some other
    // payload — then pending waits for that fetch to seed.
    if (presentInFetchedPayload &&
        !selection.newestDownloadable) {
        selection.presentWithoutDownloadableInFetchedPayload =
            YES;
    }
    return selection;
}

/// Every source identity behind an aggregate match: the display
/// (metadata) source, the locked source, the resolution's target
/// and metadata sources, every version's source, and every
/// library source carrying the bundle. The self-plugin flag is
/// set when ANY of them is the plugin's own repo — checking the
/// metadata source alone let an aggregate mirror defeat it.
static BOOL LCUpdaterMatchIsSelfPlugin(
    LCAppUpdateMatch *match, LCUpdaterSnapshot *snapshot) {
    NSMutableArray<LCUpdaterSourceIdentity *> *identities =
        [NSMutableArray array];
    void (^add)(NSString *, NSString *) =
        ^(NSString *gitHubFullName, NSString *sourceURLString) {
        [identities addObject:
            [LCUpdaterSourceIdentity
                identityWithGitHubFullName:gitHubFullName
                         sourceURLString:sourceURLString]];
    };
    add(match.sourceApp.gitHubFullName,
        match.sourceApp.sourceURL.absoluteString);
    add(match.lockedSourceApp.gitHubFullName,
        match.lockedSourceApp.sourceURL.absoluteString);
    LCUpdaterTargetResolution *resolution = match.targetResolution;
    add(resolution.targetSource.gitHubFullName,
        resolution.targetSource.sourceURL.absoluteString);
    add(resolution.metadataSource.gitHubFullName,
        resolution.metadataSource.sourceURL.absoluteString);
    add(resolution.metadataGitHubFullName,
        resolution.metadataSourceURL.absoluteString);
    for (LCSourceVersion *version in match.allVersions ?: @[]) {
        add(nil, version.sourceURL.absoluteString);
    }
    NSMutableSet<NSString *> *bundleKeys = [NSMutableSet set];
    for (NSString *bundle in @[match.installed.bundleIdentifier ?: @"",
                               match.sourceApp.bundleIdentifier ?: @""]) {
        NSString *key = LCUpdaterFollowBundleKey(bundle);
        if (key) {
            // Binding equivalents too: installed X bound to
            // source bundle Y must see Y's library sources.
            [bundleKeys addObjectsFromArray:
                LCUpdaterEquivalentBundleKeys(snapshot, key)];
        }
    }
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        NSString *key = LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (key && [bundleKeys containsObject:key]) {
            add(app.gitHubFullName, app.sourceURL.absoluteString);
        }
    }
    return LCUpdaterAnySourceIdentityIsSelfPlugin(identities);
}

static NSArray<NSString *> *LCUpdaterBaselineSeedPendingKeys(void);
static void LCUpdaterStoreBaselineSeedPendingKeys(
    NSArray<NSString *> *keys);

/// Join seed-pending (synchronized, so a relaunch before the
/// seeding snapshot keeps the entry).
static void LCUpdaterJoinBaselineSeedPending(NSString *key) {
    LCUpdaterStoreBaselineSeedPendingKeys(
        LCUpdaterFollowSeedPendingKeysAfterManualFollow(
            LCUpdaterBaselineSeedPendingKeys(), key, YES));
    [[NSUserDefaults standardUserDefaults] synchronize];
}

void LCUpdaterSeedFollowBaselineForBundleIdentifier(
    NSString *bundleIdentifier) {
    NSString *key = LCUpdaterFollowBundleKey(bundleIdentifier);
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    if (!key) {
        return;
    }
    if (LCUpdaterSnapshotPredatesDeferredRestore(snapshot)) {
        // Follow tapped while a sources/bindings restore is
        // still waiting for its refresh: this snapshot (or
        // its absence) predates the restored configuration,
        // so seeding from it would floor the follow at a
        // version the restored sources may not list, and the
        // version current at follow time would alert once
        // the refresh lands. Join seed-pending instead —
        // under the followed key only, since the stale
        // snapshot's binding equivalents are equally
        // untrusted — and seed from the post-restore
        // snapshot like a restored follow. Synchronized so
        // a relaunch before that refresh keeps the entry.
        LCUpdaterJoinBaselineSeedPending(key);
        return;
    }
    if (!snapshot) {
        // Followed before the first snapshot published: the
        // current version is unknown, so join seed-pending
        // like a restored follow instead of leaving no
        // baseline for the version current at follow time to
        // alert against once a source lists it.
        if (LCUpdaterFollowManualFollowJoinsSeedPending(
                NO, NO, NO, NO)) {
            LCUpdaterJoinBaselineSeedPending(key);
        }
        return;
    }
    // Seed even when installed: the policy only applies the
    // baseline to source-only candidates, so a pending installed
    // update still alerts, and uninstalling later does not
    // re-alert the version current at follow time. Seed from
    // the newest *downloadable* version only: seeding from a
    // locked/undownloadable newest version made that version
    // the baseline, so unlocking it later never alerted (not
    // strictly newer than itself). With nothing downloadable
    // there is no seed (an existing baseline is left alone):
    // the locked version alerts once it becomes downloadable.
    // Same all-versions selector as alert selection, across
    // binding-equivalent bundle IDs (following installed X
    // bound to source bundle Y seeds from Y's versions), and
    // the seed lands under every equivalent identity with the
    // newest baseline winning, so a dual follow's two floors
    // can never diverge.
    //
    // Seedable only, like seed-pending: a newest downloadable
    // version known only from a disk-cache/error payload
    // (relaunch cache snapshot included) may be older than
    // the version current at follow time, so seeding it
    // would alert for that already-current version once a
    // fetch succeeds. Join seed-pending instead and seed
    // from the first successful fetch; the source-only
    // candidate is suppressed meanwhile.
    NSArray<NSString *> *equivalentKeys =
        LCUpdaterEquivalentBundleKeys(snapshot, key);
    LCUpdaterFollowSourceSelection *selection =
        LCUpdaterSourceSelectionForBundleKeys(
            snapshot, equivalentKeys,
            LCUpdaterFollowSourceReposForKeys(
                [[LCUpdaterService sharedService] followedApps],
                equivalentKeys));
    LCUpdaterFollowSourceVersion *newest =
        selection.newestSeedableDownloadable;
    if (!newest) {
        // Cache/error-only downloadable, absent, and
        // cache/error-only locked are all "current version
        // unknown": join seed-pending so the first known
        // version seeds as the floor. Only present-but-locked
        // in a fetched payload stays out — that fetched
        // answer means the version alerts once unlocking
        // makes it downloadable.
        if (LCUpdaterFollowManualFollowJoinsSeedPending(
                YES, NO, selection.newestDownloadable != nil,
                selection
                    .presentWithoutDownloadableInFetchedPayload)) {
            LCUpdaterJoinBaselineSeedPending(key);
        }
        return;
    }
    NSString *version = LCUpdaterTrimmedVersionComponent(
        newest.version);
    if (!version) {
        return;
    }
    LCUpdaterStoreFollowBaselines(
        LCUpdaterFollowBaselinesByApplyingBaseline(
            LCUpdaterFollowBaselines(), equivalentKeys, version,
            LCUpdaterTrimmedVersionComponent(newest.buildVersion)));
}

/// Advance a source-only follow baseline after its priority
/// notification posts, so the announced version becomes the new
/// floor: a later downgrade/respelling past it cannot alert, and
/// only a strictly newer source version does. Applied under
/// every equivalent identity, newest winning.
static void LCUpdaterAdvanceFollowBaseline(
    LCUpdaterFollowCandidate *candidate) {
    NSString *version =
        LCUpdaterTrimmedVersionComponent(candidate.version);
    NSMutableArray<NSString *> *bundleKeys = [NSMutableArray array];
    NSString *ownKey =
        LCUpdaterFollowBundleKey(candidate.bundleIdentifier);
    if (ownKey) {
        [bundleKeys addObject:ownKey];
    }
    for (NSString *alias in candidate.aliasBundleIdentifiers ?: @[]) {
        NSString *aliasKey = LCUpdaterFollowBundleKey(alias);
        if (aliasKey && ![bundleKeys containsObject:aliasKey]) {
            [bundleKeys addObject:aliasKey];
        }
    }
    if (!bundleKeys.count || !version) {
        return;
    }
    LCUpdaterStoreFollowBaselines(
        LCUpdaterFollowBaselinesByApplyingBaseline(
            LCUpdaterFollowBaselines(), bundleKeys, version,
            LCUpdaterTrimmedVersionComponent(
                candidate.buildVersion)));
}

static NSArray<NSString *> *LCUpdaterBaselineSeedPendingKeys(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterFollowBaselineSeedPendingDefaultsKey];
    if (![stored isKindOfClass:[NSArray class]]) {
        return @[];
    }
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id entry in (NSArray *)stored) {
        NSString *key = LCUpdaterFollowBundleKey(entry);
        // Same caps the policy layer enforces on write: a
        // crafted store cannot make every evaluation walk an
        // unbounded pending list.
        if (key.length && key.length <= 256 &&
            ![seen containsObject:key]) {
            [seen addObject:key];
            [keys addObject:key];
            if (keys.count >= 1000) {
                break;
            }
        }
    }
    if (![keys isEqual:stored]) {
        // Canonicalize/cap on disk once (see baselines).
        LCUpdaterStoreBaselineSeedPendingKeys(keys);
    }
    return keys;
}

static void LCUpdaterStoreBaselineSeedPendingKeys(
    NSArray<NSString *> *keys) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (keys.count > 1000) {
        keys = [keys subarrayWithRange:
            NSMakeRange(keys.count - 1000, 1000)];
    }
    if (keys.count) {
        [defaults setObject:keys forKey:LCUpdaterFollowBaselineSeedPendingDefaultsKey];
    } else {
        [defaults removeObjectForKey:LCUpdaterFollowBaselineSeedPendingDefaultsKey];
    }
}

/// Seed baselines for restored follows that had none at
/// restore time, as soon as their source version is known
/// from a successfully fetched owning status. Runs before
/// priority selection in every evaluation, once at restore,
/// and — via LCUpdaterSeedPendingFollowBaselinesFromSnapshot
/// — at every fetched snapshot's publication, so a manual /
/// single-source / post-unlock refresh seeds even when it
/// never evaluates (manual auto-check included) and a later
/// cache-only foreground rebuild cannot destroy the fetched
/// provenance before seeding happens. A pending key that is
/// no longer followed, or already has a baseline under any
/// equivalent, clears; a key whose newest downloadable
/// version is still unknown, or known only from a
/// disk-cache/error payload (relaunch cache snapshot
/// included — usedCache is NO there, so provenance is
/// per-version), stays pending, so the version current when
/// a fetch first succeeds is the baseline, never an
/// immediate alert. The one fetched answer that clears
/// pending WITHOUT a baseline: the app is present in a
/// successfully fetched payload with no downloadable
/// version anywhere (locked) — mirroring a manual follow of
/// a locked app, which never joins seed-pending, so the
/// version alerts once it becomes downloadable instead of
/// being seeded as the floor at unlock and swallowed.
/// While pending, the app's source-only candidate is
/// suppressed below.
static void LCUpdaterSeedPendingFollowBaselines(
    LCUpdaterSnapshot *snapshot) {
    if (LCUpdaterSnapshotPredatesDeferredRestore(snapshot)) {
        // Built from the pre-restore sources/bindings: seeding
        // from it would floor restored follows at versions the
        // restored configuration may not even list. Stay
        // pending until the post-refresh snapshot.
        return;
    }
    LCUpdaterClearDeferredRestoreIfRefreshed(snapshot);
    if (!snapshot) {
        return;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    // Record GitHub repo identities while their bundle ID is
    // still observable (suggested from an installed app), so
    // the follow survives the uninstall that blanks it. Runs
    // even with nothing seed-pending.
    [service recordFollowedSourceIdentitiesFromSnapshot:snapshot];
    NSArray<NSString *> *pending =
        LCUpdaterBaselineSeedPendingKeys();
    if (!pending.count) {
        return;
    }
    NSDictionary *followedApps = [service followedApps];
    NSMutableArray<NSString *> *remaining = [NSMutableArray array];
    for (NSString *key in pending) {
        NSArray<NSString *> *equivalentKeys =
            LCUpdaterEquivalentBundleKeys(snapshot, key);
        BOOL followed = NO;
        for (NSString *equivalent in equivalentKeys) {
            if (followedApps[equivalent]) {
                followed = YES;
                break;
            }
        }
        if (!followed) {
            continue; // unfollowed meanwhile: nothing to seed
        }
        NSDictionary *baselines = LCUpdaterFollowBaselines();
        BOOL hasBaseline = NO;
        for (NSString *equivalent in equivalentKeys) {
            if (baselines[equivalent]) {
                hasBaseline = YES;
                break;
            }
        }
        if (hasBaseline) {
            // Reconcile the existing floor across equivalents.
            LCUpdaterStoreFollowBaselines(
                LCUpdaterFollowBaselinesByApplyingBaseline(
                    baselines, equivalentKeys, nil, nil));
            continue;
        }
        // Seedable only: the newest downloadable version
        // from a successfully fetched owning status. A
        // cache/error payload listing it (or a newer one)
        // keeps the app pending instead of clearing it.
        LCUpdaterFollowSourceSelection *selection =
            LCUpdaterSourceSelectionForBundleKeys(
                snapshot, equivalentKeys,
                LCUpdaterFollowSourceReposForKeys(
                    followedApps, equivalentKeys));
        LCUpdaterFollowSourceVersion *newest =
            selection.newestSeedableDownloadable;
        NSString *version = LCUpdaterTrimmedVersionComponent(
            newest.version);
        if (!version) {
            if (selection
                    .presentWithoutDownloadableInFetchedPayload) {
                // Fetched payload lists the app, nothing
                // downloadable anywhere (locked): clear
                // pending with NO baseline, like a manual
                // follow of a locked app. Keeping it pending
                // suppressed the candidate until unlock,
                // then seeded the unlocked version as the
                // baseline — the unlock never alerted. Absent
                // / cache-only / error keeps pending below:
                // the fetched state is still unknown there.
                continue;
            }
            [remaining addObject:key];
            continue;
        }
        LCUpdaterStoreFollowBaselines(
            LCUpdaterFollowBaselinesByApplyingBaseline(
                baselines, equivalentKeys, version,
                LCUpdaterTrimmedVersionComponent(
                    newest.buildVersion)));
    }
    LCUpdaterStoreBaselineSeedPendingKeys(remaining);
}

/// Seed-only entry for snapshot publication (see header):
/// seeding and identity recording, never an alert — the
/// version seeded here is the floor, and a strictly newer
/// version in a later snapshot still alerts through the
/// normal evaluation.
void LCUpdaterSeedPendingFollowBaselinesFromSnapshot(
    LCUpdaterSnapshot *snapshot) {
    if (!snapshot) {
        return;
    }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterSeedPendingFollowBaselinesFromSnapshot(
                snapshot);
        });
        return;
    }
    LCUpdaterSeedPendingFollowBaselines(snapshot);
}

/// Fetched unlock payload as a seed-pending observation (see
/// header): the redeem preflight and the blank-code recovery
/// fetch successfully fetch the still-locked payload but
/// publish no snapshot, so snapshot seeding never saw that
/// answer — pending survived into the post-unlock refresh,
/// which seeded the unlocked version as the baseline and
/// the unlock never alerted. Every seed-pending app the
/// payload lists is observed, not only the unlock target:
/// another followed app locked in the same source clears
/// here too, instead of seeding at its own later unlock.
/// Matching mirrors LCUpdaterSourceSelectionForBundleKeys
/// (bundle equivalents, usable manual-binding identity for a
/// blank-bundle app, recorded repo identity, per-version
/// downloadable semantics, self-plugin exclusion), and a
/// downloadable version anywhere in the current snapshot —
/// cache/error payloads included — keeps pending, exactly
/// as presentWithoutDownloadableInFetchedPayload requires.
/// With no snapshot, or a pre-restore (stale) one,
/// downloadable-elsewhere is unknown rather than NO: the
/// stale snapshot's equivalents are untrusted and its
/// negative answer describes the pre-restore configuration,
/// so nothing clears until a fresh snapshot answers.
/// `stillConfiguredAndEnabled` is the caller's source gate,
/// evaluated HERE on the main queue immediately before the
/// pending store is mutated — evaluating it on the caller's
/// background queue before the dispatch_sync left a window
/// where a removal/disable landing on the main queue in
/// between was ignored and the clear applied anyway. A nil
/// gate clears nothing.
void LCUpdaterClearSeedPendingFollowsForFetchedUnlockStatus(
    LCSourceStatus *status,
    BOOL (^stillConfiguredAndEnabled)(void)) {
    if (!status || !status.payloadSuccessfullyFetched ||
        status.usedCache || status.errorMessage.length) {
        return;
    }
    if (![NSThread isMainThread]) {
        // Synchronous, unlike snapshot seeding: the caller
        // redeems/refreshes next, and the clear must be
        // durable before that — a kill or a failed redeem
        // must not resurrect the pending entry. Serializing
        // on the main queue also keeps the read-modify-write
        // atomic against the main-queue seed-pending writers
        // (follow join, restore merge, snapshot seeding).
        dispatch_sync(dispatch_get_main_queue(), ^{
            LCUpdaterClearSeedPendingFollowsForFetchedUnlockStatus(
                status, stillConfiguredAndEnabled);
        });
        return;
    }
    NSArray<NSString *> *pending =
        LCUpdaterBaselineSeedPendingKeys();
    if (!pending.count) {
        return;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    LCUpdaterSnapshot *snapshot = service.latestSnapshot;
    BOOL snapshotStale =
        LCUpdaterSnapshotPredatesDeferredRestore(snapshot);
    NSDictionary *followedApps = [service followedApps];
    NSDictionary *baselines = LCUpdaterFollowBaselines();
    NSMutableSet<NSString *> *installedKeys =
        [NSMutableSet set];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        NSString *key =
            LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (key) {
            [installedKeys addObject:key];
        }
    }
    NSMutableSet<NSString *> *libraryKeys = [NSMutableSet set];
    for (LCSourceApp *app in snapshot.library ?: @[]) {
        NSString *key =
            LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (key) {
            [libraryKeys addObject:key];
        }
    }
    NSMutableArray<NSString *> *clearable =
        [NSMutableArray array];
    for (NSString *key in pending) {
        NSArray<NSString *> *equivalentKeys = snapshotStale
            ? @[key]
            : LCUpdaterEquivalentBundleKeys(snapshot, key);
        if (!equivalentKeys.count) {
            equivalentKeys = @[key];
        }
        BOOL followed = NO;
        BOOL hasBaseline = NO;
        for (NSString *equivalent in equivalentKeys) {
            if (followedApps[equivalent]) {
                followed = YES;
            }
            if (baselines[equivalent]) {
                hasBaseline = YES;
            }
        }
        if (!followed || hasBaseline) {
            // Residue the snapshot seeding path reconciles;
            // an unlock observation never drops it on
            // possibly-stale equivalents.
            continue;
        }
        NSArray<NSString *> *sourceRepos =
            LCUpdaterFollowSourceReposForKeys(
                followedApps, equivalentKeys);
        // Bound payload apps by pointer, resolved against
        // the payload itself (the snapshot's library objects
        // are different instances): the binding identity is
        // what a blank-bundle locked app has instead of a
        // bundle key, gated by the same usability rule.
        NSMutableSet<NSValue *> *boundApps = [NSMutableSet set];
        for (NSString *equivalent in equivalentKeys) {
            if (!LCUpdaterFollowBindingIdentityUsable(
                    [installedKeys containsObject:equivalent],
                    [libraryKeys containsObject:equivalent])) {
                continue;
            }
            LCInstalledApp *probe = [[LCInstalledApp alloc] init];
            probe.bundleIdentifier = equivalent;
            LCSourceApp *bound = [service
                boundSourceAppForInstalledApp:probe
                                    inLibrary:status.apps ?: @[]];
            if (bound) {
                [boundApps addObject:
                    [NSValue valueWithPointer:
                        (__bridge void *)bound]];
            }
        }
        BOOL presentInPayload = NO;
        BOOL downloadableInPayload = NO;
        BOOL selfPlugin = NO;
        for (LCSourceApp *app in status.apps ?: @[]) {
            BOOL bound = [boundApps containsObject:
                [NSValue valueWithPointer:
                    (__bridge void *)app]];
            if (!LCUpdaterFollowSourceAppIncluded(
                    app.bundleIdentifier, app.isGitHub,
                    app.gitHubFullName, equivalentKeys,
                    sourceRepos, bound)) {
                continue;
            }
            if (LCUpdaterAppMatchIsSelfPlugin(
                    app.gitHubFullName,
                    app.sourceURL.absoluteString)) {
                selfPlugin = YES;
                continue;
            }
            presentInPayload = YES;
            for (LCSourceVersion *version in
                     app.versions ?: @[]) {
                if (LCUpdaterFollowVersionIsDownloadable(
                        app.locked, version.downloadRejected,
                        LCUpdaterEvaluateArchiveDownloadURL(
                            version.downloadURL,
                            version.sourceURL ?: app.sourceURL,
                            app.isGitHub).allowed)) {
                    downloadableInPayload = YES;
                    break;
                }
            }
        }
        if (selfPlugin) {
            // Mirror the selection helper's nil: the plugin's
            // own update is announced by the self-update
            // check, never cleared into a follow alert here.
            presentInPayload = NO;
        }
        // Elsewhere is only known from a current snapshot:
        // nil (none published yet) or stale (pre-restore)
        // leaves it unknown, and unknown keeps pending —
        // a downloadable version in another source of the
        // current configuration may be the version current
        // at follow/restore time.
        BOOL downloadableElsewhereKnown =
            snapshot && !snapshotStale;
        BOOL downloadableElsewhere = NO;
        if (presentInPayload && !downloadableInPayload &&
            downloadableElsewhereKnown) {
            downloadableElsewhere =
                LCUpdaterSourceSelectionForBundleKeys(
                    snapshot, equivalentKeys, sourceRepos)
                    .newestDownloadable != nil;
        }
        if (LCUpdaterFollowSeedPendingClearsOnFetchedUnlockObservation(
                presentInPayload, downloadableInPayload,
                downloadableElsewhere,
                downloadableElsewhereKnown)) {
            [clearable addObject:key];
        }
    }
    if (!clearable.count) {
        return;
    }
    // The still-configured/enabled gate, evaluated on the
    // main queue immediately before the mutation: a source
    // removed or disabled while the preflight fetch ran (or
    // while this clear waited for the main queue) observes
    // nothing. No lock is held across the dispatch_sync
    // above; main-queue serialization is what makes this
    // check-and-clear atomic against the main-queue
    // removal/disable and seed-pending writers.
    if (!stillConfiguredAndEnabled ||
        !stillConfiguredAndEnabled()) {
        return;
    }
    // No baseline is written: the locked observation is the
    // answer, so the version alerts once it becomes
    // downloadable instead of being seeded as the floor.
    // Synchronized before returning (see above).
    LCUpdaterStoreBaselineSeedPendingKeys(
        LCUpdaterFollowSeedPendingKeysRemovingBundleKeys(
            pending, clearable));
    [[NSUserDefaults standardUserDefaults] synchronize];
}

void LCUpdaterApplyRestoredFollowState(
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredFollows,
    NSDictionary<NSString *, NSDictionary *> * _Nullable restoredBaselines) {
    if (!restoredFollows && !restoredBaselines) {
        return;
    }
    LCUpdaterService *service = [LCUpdaterService sharedService];
    LCUpdaterSnapshot *snapshot = service.latestSnapshot;
    // The backup also replaced sources/bindings: this snapshot
    // predates them, so its versions must not seed baselines.
    // Missing baselines fall through to seed-pending and seed
    // from the post-refresh snapshot instead.
    BOOL snapshotStale =
        LCUpdaterSnapshotPredatesDeferredRestore(snapshot);
    // Current seed versions from the snapshot as it stands:
    // newest seedable downloadable across each follow's
    // equivalents. A version known only from a cache/error
    // payload is withheld, so the reconcile leaves that
    // follow seed-pending instead of flooring it at a
    // possibly stale version.
    NSMutableDictionary<NSString *, NSDictionary *> *currentVersions =
        [NSMutableDictionary dictionary];
    NSDictionary *seedSource = restoredFollows
        ?: [service followedApps];
    if (snapshot && !snapshotStale) {
        for (NSString *key in seedSource) {
            NSString *canonical = LCUpdaterFollowBundleKey(key);
            if (!canonical || currentVersions[canonical]) {
                continue;
            }
            NSArray<NSString *> *equivalentKeys =
                LCUpdaterEquivalentBundleKeys(snapshot, canonical);
            LCUpdaterFollowSourceVersion *newest =
                LCUpdaterSourceSelectionForBundleKeys(
                    snapshot, equivalentKeys,
                    LCUpdaterFollowSourceReposForKeys(
                        LCUpdaterSanitizedFollowedApps(seedSource),
                        equivalentKeys))
                    .newestSeedableDownloadable;
            NSString *version = LCUpdaterTrimmedVersionComponent(
                newest.version);
            if (!version) {
                continue;
            }
            NSString *build = LCUpdaterTrimmedVersionComponent(
                newest.buildVersion);
            currentVersions[canonical] = build
                ? @{@"version": version, @"build": build}
                : @{@"version": version};
        }
    }
    // A stale snapshot's binding pairs are pre-restore
    // equivalences: neither the reconcile nor the
    // still-awaiting filter below may transfer a baseline
    // or keep pending residue through them. Pass no pairs;
    // equivalences resolve again on the post-refresh
    // snapshot when the pending seeds run.
    NSArray<NSArray<NSString *> *> *bindingPairs =
        LCUpdaterRestoreBindingPairs(
            snapshotStale,
            snapshot ? LCUpdaterBindingPairs(snapshot) : @[]);
    NSDictionary *follows = nil;
    NSDictionary *baselines = nil;
    NSArray<NSString *> *seedPending = nil;
    LCUpdaterReconcileRestoredFollowState(
        restoredFollows, restoredBaselines,
        [service followedApps], LCUpdaterFollowBaselines(),
        currentVersions, bindingPairs,
        &follows, &baselines, &seedPending);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (follows.count) {
        [defaults setObject:follows
                     forKey:LCUpdaterFollowedAppsDefaultsKey];
    } else {
        [defaults removeObjectForKey:LCUpdaterFollowedAppsDefaultsKey];
    }
    LCUpdaterStoreFollowBaselines(baselines);
    // Pending seeds merge with any already waiting (an earlier
    // restore's source may still be unknown) — but only the
    // ones still followed with no baseline after this
    // reconcile; residue for apps this restore unfollowed or
    // baselined drops instead of unioning forever.
    NSMutableArray<NSString *> *pending =
        [LCUpdaterFollowSeedPendingKeysStillAwaitingSeed(
            LCUpdaterBaselineSeedPendingKeys(), follows, baselines,
            bindingPairs)
            mutableCopy];
    for (NSString *key in seedPending ?: @[]) {
        if (![pending containsObject:key]) {
            [pending addObject:key];
        }
    }
    LCUpdaterStoreBaselineSeedPendingKeys(pending);
    [defaults synchronize];
    if (snapshot && !snapshotStale) {
        LCUpdaterSeedPendingFollowBaselines(snapshot);
    }
}

/// Followed under its own bundle ID or a binding alias.
static BOOL LCUpdaterCandidateStillFollowed(
    LCUpdaterFollowCandidate *candidate) {
    LCUpdaterService *service = [LCUpdaterService sharedService];
    if ([service followedEntryForBundleIdentifier:
            candidate.bundleIdentifier]) {
        return YES;
    }
    for (NSString *alias in
         candidate.aliasBundleIdentifiers ?: @[]) {
        if ([service followedEntryForBundleIdentifier:alias]) {
            return YES;
        }
    }
    return NO;
}

/// Post the priority notifications one at a time (each followed
/// app gets exactly one, under its own request identifier so they
/// never replace each other), recording dedupe + ordinary-seen
/// marks per success, then run `completion` on the main queue.
/// A failed post records nothing, so the next wave retries it.
static void LCUpdaterPostPriorityNotifications(
    NSArray<LCUpdaterFollowCandidate *> *candidates,
    NSUInteger index,
    void (^completion)(void)) {
    if (index >= candidates.count) {
        completion();
        return;
    }
    LCUpdaterFollowCandidate *candidate = candidates[index];
    // Recheck the follow right before posting: the wave was
    // computed seconds ago (debounce + permission round-trip),
    // and an unfollow meanwhile must not still get the alert —
    // nor burn dedupe/baseline for a later refollow.
    if (!LCUpdaterCandidateStillFollowed(candidate)) {
        LCUpdaterPostPriorityNotifications(candidates, index + 1,
                                           completion);
        return;
    }
    NSString *name = candidate.appName.length
        ? candidate.appName : candidate.bundleIdentifier;
    NSString *version = candidate.version.length
        ? candidate.version : (candidate.buildVersion ?: @"");
    UNMutableNotificationContent *content =
        [[UNMutableNotificationContent alloc] init];
    content.title = LCLocalizedFormat(@"%@ Update Available", name);
    content.body = version.length
        ? LCLocalizedFormat(@"%@ %@ is available.", name, version)
        : LCLocalizedFormat(@"A new version of %@ is available.",
                           name);
    content.sound = [UNNotificationSound defaultSound];
    content.threadIdentifier =
        LCUpdaterFollowBundleKey(candidate.bundleIdentifier);
    NSString *requestIdentifier =
        [kFollowNotificationIdentifierPrefix stringByAppendingString:
            LCUpdaterFollowBundleKey(candidate.bundleIdentifier)
                ?: @""];
    UNNotificationRequest *request =
        [UNNotificationRequest requestWithIdentifier:requestIdentifier
                                             content:content
                                             trigger:nil];
    [[UNUserNotificationCenter currentNotificationCenter]
        addNotificationRequest:request
        withCompletionHandler:^(NSError * _Nullable error) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error) {
                    LCUpdaterLog(
                        @"Follow notification failed: %@",
                        LCUpdaterLocalizedErrorMessage(error));
                } else {
                    // Record dedupe + ordinary-seen marks under
                    // every identity (own + binding aliases), so
                    // the same version cannot re-alert under the
                    // other ID after an unfollow/refollow or an
                    // install/uninstall identity switch.
                    NSMutableArray<NSString *> *bundleKeys =
                        [NSMutableArray array];
                    NSString *ownKey = LCUpdaterFollowBundleKey(
                        candidate.bundleIdentifier);
                    if (ownKey) {
                        [bundleKeys addObject:ownKey];
                    }
                    for (NSString *alias in
                         candidate.aliasBundleIdentifiers ?: @[]) {
                        NSString *aliasKey =
                            LCUpdaterFollowBundleKey(alias);
                        if (aliasKey &&
                            ![bundleKeys containsObject:aliasKey]) {
                            [bundleKeys addObject:aliasKey];
                        }
                    }
                    NSMutableArray<NSString *> *ordinaryIdentifiers =
                        [NSMutableArray array];
                    for (NSString *bundleKey in bundleKeys) {
                        LCUpdaterRecordFollowNotifiedIdentifier(
                            LCUpdaterFollowNotificationIdentifier(
                                bundleKey, candidate.version,
                                candidate.buildVersion));
                        NSString *ordinaryIdentifier =
                            LCUpdaterOrdinaryAppIdentifier(
                                bundleKey, candidate.version,
                                candidate.buildVersion);
                        if (ordinaryIdentifier) {
                            [ordinaryIdentifiers
                                addObject:ordinaryIdentifier];
                        }
                    }
                    if (ordinaryIdentifiers.count) {
                        LCUpdaterStoreOrdinarySeenIdentifiers(
                            LCUpdaterOrdinarySeenIdentifiersAfterPriorityNotify(
                                LCUpdaterOrdinarySeenIdentifiers(),
                                ordinaryIdentifiers));
                    }
                    if (!candidate.installed &&
                        LCUpdaterCandidateStillFollowed(candidate)) {
                        LCUpdaterAdvanceFollowBaseline(candidate);
                    }
                }
                LCUpdaterPostPriorityNotifications(candidates,
                                                   index + 1,
                                                   completion);
            });
        }];
}

/// Recompute installed candidates' ignored flag from the
/// ignored store as it stands now, returning whether any
/// flag changed. `match.ignored` is classification stamped
/// when the snapshot was built, so a classification-only
/// config restore (ignored apps, or the legacy per-version
/// store, restored without sources/bindings) left the
/// current snapshot describing the pre-restore ignored
/// set — and the restore's own evaluation, proceeding
/// immediately because sources/bindings are unchanged and
/// follow baseline seeding from that snapshot is still
/// correct, alerted an app the backup had just ignored
/// (or stayed silent for one it had un-ignored). Reading
/// the store fresh here — ignoredApps also merges/migrates
/// a restored legacy store — fixes that wave and any
/// background wave landing before the post-restore refresh
/// publishes, without deferring evaluation or seeding.
/// Same identity as the snapshot build: the installed
/// bundle ID only, never a binding alias. Source-only
/// candidates are never ordinary-visible and keep NO.
static BOOL LCUpdaterRefreshCandidateIgnoredState(
    NSArray<LCUpdaterFollowCandidate *> *candidates) {
    NSDictionary<NSString *, NSDictionary *> *ignoredApps =
        [[LCUpdaterService sharedService] ignoredApps];
    BOOL changed = NO;
    for (LCUpdaterFollowCandidate *candidate in candidates) {
        if (!candidate.installed) {
            continue;
        }
        NSString *key = LCUpdaterFollowBundleKey(
            candidate.bundleIdentifier);
        BOOL ignored = key && ignoredApps[key] != nil;
        if (candidate.ignored != ignored) {
            candidate.ignored = ignored;
            changed = YES;
        }
    }
    return changed;
}

static void LCUpdaterEvaluateUpdateNotificationNow(void) {
    if (kNotificationEvaluationInFlight) {
        kNotificationEvaluationPending = YES;
        return;
    }
    LCUpdaterBeginNotificationBackgroundTask();
    LCUpdaterTweakManager *tweaks = [LCUpdaterTweakManager sharedManager];
    LCUpdaterSelfUpdate *pluginUpdater = [LCUpdaterSelfUpdate sharedUpdater];
    if ((tweaks.backgroundUpdateCheckRunning ||
         pluginUpdater.updateCheckInFlight ||
         [LCUpdaterService sharedService].refreshInFlight) &&
        kNotificationDebounceWaits < kNotificationDebounceMaxWaits) {
        kNotificationDebounceWaits++;
        LCUpdaterArmNotificationDebounce();
        return;
    }
    kNotificationDebounceWaits = 0;
    LCUpdaterSnapshot *snapshot =
        [LCUpdaterService sharedService].latestSnapshot;
    if (!snapshot) {
        // No app snapshot yet (self-update/tweak check landed first):
        // the set is partial, so neither store nor clear any dedupe
        // state — clearing here would renotify the same updates
        // once the refresh lands, and storing a plugin-only set would
        // double-notify. The refresh completion re-evaluates whole.
        LCUpdaterEndNotificationBackgroundTask();
        return;
    }
    if (LCUpdaterSnapshotPredatesDeferredRestore(snapshot)) {
        // A sources/bindings restore is waiting on its refresh:
        // this snapshot predates the restored configuration, so
        // seeding or alerting from it could floor/alert
        // restored follows at versions the restored sources do
        // not list. The refresh completion re-evaluates against
        // the post-restore snapshot.
        LCUpdaterEndNotificationBackgroundTask();
        return;
    }
    LCUpdaterClearDeferredRestoreIfRefreshed(snapshot);

    LCUpdaterService *service = [LCUpdaterService sharedService];
    // Restored follows waiting for a baseline seed first: the
    // version current when their source appears is the floor,
    // never an immediate alert in this wave. Any still
    // pending after that (app absent, or newest downloadable
    // known only from a cache/error payload, relaunch disk
    // cache included) suppress their source-only candidate
    // below until a successful fetch seeds the baseline. A
    // fetched-but-locked listing clears pending with no
    // baseline instead, so its unlock alerts.
    LCUpdaterSeedPendingFollowBaselines(snapshot);
    // Pending identities expanded through their equivalents:
    // a pending installed key X bound to source bundle Y
    // must suppress Y's source-only candidate too, even when
    // X is uninstalled (the binding pair survives the
    // uninstall, so the equivalence resolves from either
    // identity).
    NSMutableSet<NSString *> *seedPendingEquivalentKeys =
        [NSMutableSet set];
    for (NSString *pendingKey in
         LCUpdaterBaselineSeedPendingKeys()) {
        [seedPendingEquivalentKeys addObjectsFromArray:
            LCUpdaterEquivalentBundleKeys(snapshot, pendingKey)];
    }
    NSDictionary<NSString *, NSDictionary *> *followedApps =
        [service followedApps];

    // Installed update candidates. Ignored matches stay in the
    // list: the policy decides (follow wins over ignore for
    // priority; ignored alone stays out of the ordinary set). The
    // self plugin is flagged, not dropped, for the same reason:
    // LCAppUpdater bound/added as an app source is announced once
    // below as the plugin update, never also as an app update
    // (double count seen on device).
    NSMutableArray<LCUpdaterFollowCandidate *> *candidates =
        [NSMutableArray array];
    // Installed identities include binding equivalents:
    // installed X bound to source bundle Y means Y is
    // installed too, so following Y takes the installed path
    // (one priority alert), never also the source-only path.
    NSArray<NSArray<NSString *> *> *bindingPairs =
        LCUpdaterBindingPairs(snapshot);
    NSMutableSet<NSString *> *installedBundleKeys =
        [NSMutableSet set];
    for (LCInstalledApp *app in snapshot.installedApps ?: @[]) {
        NSString *key = LCUpdaterFollowBundleKey(app.bundleIdentifier);
        if (key) {
            [installedBundleKeys addObjectsFromArray:
                LCUpdaterFollowEquivalentBundleKeys(key,
                                                   bindingPairs)];
        }
    }
    for (LCAppUpdateMatch *match in snapshot.updates ?: @[]) {
        LCUpdaterFollowCandidate *candidate =
            [[LCUpdaterFollowCandidate alloc] init];
        candidate.bundleIdentifier = match.installed.bundleIdentifier;
        candidate.appName = match.installed.displayName.length
            ? match.installed.displayName : match.sourceApp.name;
        // Stable identity only: version + build. displayVersion also
        // carries the asset name and a localized pre-release tag,
        // either of which would renotify an unchanged update.
        LCUpdaterTargetCandidate *target =
            match.targetResolution.targetCandidate;
        candidate.version = LCUpdaterTrimmedVersionComponent(
            target.version.length ? target.version
                : match.sourceApp.latestVersion.version) ?: @"";
        candidate.buildVersion = LCUpdaterTrimmedVersionComponent(
            target.version.length
                ? target.buildVersion
                : match.sourceApp.latestVersion.buildVersion);
        candidate.installed = YES;
        NSMutableArray<NSString *> *aliases =
            [LCUpdaterFollowEquivalentBundleKeys(
                match.installed.bundleIdentifier, bindingPairs)
                mutableCopy];
        [aliases removeObject:LCUpdaterFollowBundleKey(
            match.installed.bundleIdentifier) ?: @""];
        candidate.aliasBundleIdentifiers = aliases;
        // Snapshot-stamped classification; refreshed from
        // the current ignored store below before selection.
        candidate.ignored = match.ignored;
        candidate.selfPlugin =
            LCUpdaterMatchIsSelfPlugin(match, snapshot);
        [candidates addObject:candidate];
    }
    // Followed apps that are not installed: the newest source
    // version is the candidate, so following from Sources alerts
    // on new source versions even before install. An installed
    // bundle (or its binding equivalent) never takes this path
    // — its match (or lack of an update) is authoritative, so a
    // source version the target resolution rejected cannot
    // alert around it.
    NSMutableSet<NSString *> *processedFollowKeys =
        [NSMutableSet set];
    for (NSString *key in followedApps) {
        if ([processedFollowKeys containsObject:key]) {
            // Same app followed under a binding-equivalent ID
            // too: one candidate set, not one per spelling.
            continue;
        }
        NSArray<NSString *> *equivalentKeys =
            LCUpdaterEquivalentBundleKeys(snapshot, key);
        [processedFollowKeys addObjectsFromArray:equivalentKeys];
        BOOL installedEquivalent = NO;
        for (NSString *equivalent in equivalentKeys) {
            if ([installedBundleKeys containsObject:equivalent]) {
                installedEquivalent = YES;
                break;
            }
        }
        if (installedEquivalent) {
            continue;
        }
        // All versions of all matching source apps, selected by
        // version comparator: a hotfix dated after a major, or
        // a locked newest, must not hide the major / an older
        // downloadable version in the same app.
        LCUpdaterFollowSourceSelection *selection =
            LCUpdaterSourceSelectionForBundleKeys(
                snapshot, equivalentKeys,
                LCUpdaterFollowSourceReposForKeys(
                    followedApps, equivalentKeys));
        if (!selection.newestOverall) {
            continue;
        }
        LCUpdaterFollowSourceVersion *downloadable =
            selection.newestDownloadable;
        LCUpdaterFollowSourceVersion *newest =
            selection.newestOverall;
        // The alert candidate is the newest downloadable
        // version. When the newest overall cannot be downloaded
        // yet (locked/paid, rejected download, no download URL)
        // it is still emitted, flagged unavailable: the policy
        // skips it for priority without burning dedupe or
        // claiming the bundle (the same version alerts once
        // unlocking/a fixed source makes it downloadable), and
        // it stays pending so an ordinary seen mark survives
        // while it is locked.
        NSMutableArray<LCUpdaterFollowSourceVersion *> *selected =
            [NSMutableArray array];
        if (downloadable) {
            [selected addObject:downloadable];
        }
        if (newest != downloadable && !newest.downloadable) {
            NSString *newestIdentity = LCUpdaterOrdinaryAppIdentifier(
                key, newest.version, newest.buildVersion);
            NSString *downloadableIdentity = downloadable
                ? LCUpdaterOrdinaryAppIdentifier(
                      key, downloadable.version,
                      downloadable.buildVersion)
                : nil;
            // A locked mirror of the downloadable version is
            // the same update, not a second pending candidate.
            if (!downloadableIdentity ||
                ![newestIdentity isEqualToString:
                      downloadableIdentity]) {
                [selected addObject:newest];
            }
        }
        NSMutableArray<NSString *> *aliases =
            [equivalentKeys mutableCopy];
        [aliases removeObject:key];
        for (LCUpdaterFollowSourceVersion *entry in selected) {
            LCUpdaterFollowCandidate *candidate =
                [[LCUpdaterFollowCandidate alloc] init];
            // Candidate identity is the followed key (baseline
            // and dedupe stay under the identity the user
            // followed); aliases carry the equivalents.
            candidate.bundleIdentifier = key;
            candidate.aliasBundleIdentifiers = aliases;
            candidate.appName = entry.appName.length
                ? entry.appName
                : (followedApps[key][@"appName"] ?: key);
            candidate.version = entry.version ?: @"";
            candidate.buildVersion = entry.buildVersion;
            candidate.installed = NO;
            candidate.sourceDownloadUnavailable =
                !entry.downloadable;
            candidate.baselineSeedPending =
                LCUpdaterFollowSeedPendingCoversBundleKeys(
                    seedPendingEquivalentKeys.allObjects,
                    equivalentKeys);
            [candidates addObject:candidate];
        }
    }

    // Ignored state as it stands now, not as the snapshot
    // was classified: a classification-only restore may
    // have replaced it since (see the helper above).
    (void)LCUpdaterRefreshCandidateIgnoredState(candidates);

    // Reconcile baselines across equivalent identities before
    // selection: a dual follow whose floors diverged (recorded
    // before reconciliation, or restored that way) shares the
    // newest floor under both identities from this wave on.
    NSMutableArray<NSArray<NSString *> *> *baselineGroups =
        [NSMutableArray array];
    for (LCUpdaterFollowCandidate *candidate in candidates) {
        NSMutableArray<NSString *> *group = [NSMutableArray array];
        NSString *ownKey =
            LCUpdaterFollowBundleKey(candidate.bundleIdentifier);
        if (ownKey) {
            [group addObject:ownKey];
        }
        for (NSString *alias in
             candidate.aliasBundleIdentifiers ?: @[]) {
            NSString *aliasKey = LCUpdaterFollowBundleKey(alias);
            if (aliasKey && ![group containsObject:aliasKey]) {
                [group addObject:aliasKey];
            }
        }
        // Followed apps only: reconciling a non-followed
        // bound app would propagate an orphan baseline to its
        // equivalent identity.
        BOOL groupFollowed = NO;
        for (NSString *groupKey in group) {
            if (followedApps[groupKey]) {
                groupFollowed = YES;
                break;
            }
        }
        if (group.count > 1 && groupFollowed) {
            [baselineGroups addObject:group];
        }
    }
    NSDictionary *storedBaselines = LCUpdaterFollowBaselines();
    NSDictionary *reconciledBaselines =
        LCUpdaterFollowBaselinesReconciledAcrossGroups(
            storedBaselines, baselineGroups);
    if (![reconciledBaselines isEqual:storedBaselines]) {
        LCUpdaterStoreFollowBaselines(reconciledBaselines);
    }

    NSArray<LCUpdaterFollowCandidate *> *priorityCandidates =
        LCUpdaterPriorityFollowCandidates(
            candidates, followedApps, reconciledBaselines,
            LCUpdaterFollowNotifiedIdentifiers());

    // Ordinary visible set: non-followed, non-ignored app updates
    // plus tweak and plugin updates. Followed apps are announced
    // by their priority notification only.
    __block NSArray<NSString *> *visibleAppIdentifiers =
        LCUpdaterOrdinaryVisibleAppIdentifiers(candidates,
                                               followedApps);
    __block NSArray<NSString *> *tweakIdentifiers =
        [[LCUpdaterTweakManager sharedManager]
            availableTweakUpdateIdentifiers];
    __block LCUpdaterSelfUpdateInfo *plugin =
        [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    __block BOOL pluginUpdate =
        plugin.isNewer && plugin.version.length;
    __block NSMutableArray<NSString *> *visibleIdentifiers =
        [visibleAppIdentifiers mutableCopy];
    [visibleIdentifiers addObjectsFromArray:tweakIdentifiers];
    if (pluginUpdate) {
        [visibleIdentifiers addObject:
            LCUpdaterPluginUpdateIdentifier(plugin.version)];
    }
    // Pending includes source-only candidates, unavailable
    // (locked) ones too, so pruning keeps their ordinary seen
    // marks while they are current or merely locked.
    __block NSMutableArray<NSString *> *pendingIdentifiers =
        [LCUpdaterPendingAppIdentifiers(candidates) mutableCopy];
    [pendingIdentifiers addObjectsFromArray:tweakIdentifiers];
    if (pluginUpdate) {
        [pendingIdentifiers addObject:
            LCUpdaterPluginUpdateIdentifier(plugin.version)];
    }

    NSArray<NSString *> *seenIdentifiers =
        LCUpdaterOrdinarySeenIdentifiers();
    BOOL ordinaryEnabled = LCUpdaterNotifyUpdatesEnabled();
    // Consult the follow dedupe store too: a priority-announced
    // version whose ordinary mark was pruned while it had
    // disappeared/locked must not re-fire ordinarily when it
    // returns after an unfollow.
    __block BOOL ordinaryShouldNotify =
        LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
            ordinaryEnabled, visibleIdentifiers, seenIdentifiers,
            LCUpdaterFollowNotifiedIdentifiers());

    if (LCUpdaterUpdateSetIsAuthoritative(snapshot)) {
        // Authoritative wave (every leg succeeded): prune the
        // ordinary seen set to still-pending marks on every
        // evaluation — even when nothing posts or only priority
        // notifications post — so a disappeared update's mark
        // does not linger and suppress its return. A partial/
        // failed wave never prunes (a missing leg would look
        // like a disappearance). Visible identifiers are marked
        // only when alerts are enabled and none is new (already
        // seen); marking unseen visible updates without posting
        // would suppress the alert when the user later enables
        // alerts or grants permission. The priority dedupe store
        // is never pruned.
        LCUpdaterStoreOrdinarySeenIdentifiers(
            LCUpdaterOrdinarySeenIdentifiersAfterAuthoritativeEvaluation(
                visibleIdentifiers, seenIdentifiers,
                pendingIdentifiers,
                ordinaryEnabled && !ordinaryShouldNotify));
    }

    if (priorityCandidates.count == 0 && !ordinaryShouldNotify) {
        LCUpdaterEndNotificationBackgroundTask();
        return;
    }

    NSString *(^ordinaryBodyForVisibleApps)(NSArray<NSString *> *) =
        ^NSString *(NSArray<NSString *> *visibleApps) {
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        if (visibleApps.count > 0) {
            [parts addObject:LCLocalizedFormat(@"App updates: %lu",
                (unsigned long)visibleApps.count)];
        }
        if (tweakIdentifiers.count > 0) {
            [parts addObject:LCLocalizedFormat(@"Tweak updates: %lu",
                (unsigned long)tweakIdentifiers.count)];
        }
        if (pluginUpdate) {
            [parts addObject:LCLocalizedFormat(
                @"LCAppUpdater update: %@", plugin.version)];
        }
        return [parts componentsJoinedByString:@" · "];
    };
    __block NSString *ordinaryBody =
        ordinaryBodyForVisibleApps(visibleAppIdentifiers);
    kNotificationEvaluationInFlight = YES;
    UNUserNotificationCenter *center =
        [UNUserNotificationCenter currentNotificationCenter];
    [center getNotificationSettingsWithCompletionHandler:
        ^(UNNotificationSettings *settings) {
            BOOL allowed =
                LCUpdaterNotificationSettingsArePresentable(settings);
            if (!allowed) {
                // Never prompt from a background check; the toggle
                // and follow flows own the permission request. No
                // announcement is marked seen, so granting
                // permission later lets the next check announce
                // these updates.
                dispatch_async(dispatch_get_main_queue(), ^{
                    LCUpdaterFinishNotificationEvaluation();
                });
                return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                LCUpdaterPostPriorityNotifications(
                    priorityCandidates, 0, ^{
                    // Follow/unfollow during this in-flight wave
                    // (settings round-trip + priority posts):
                    // the ordinary set was computed from the old
                    // follow state, so posting it as-is would
                    // double-announce an app followed meanwhile
                    // (ordinary now, priority on the replay), or
                    // stay silent for one unfollowed meanwhile.
                    // Recompute the ordinary set from the current
                    // follow state before posting, and replay
                    // the evaluation so a newly followed app
                    // gets its priority alert from a fresh wave.
                    // An ignored-set change meanwhile (a
                    // classification-only restore landing in
                    // this window) recomputes the same way,
                    // but needs no replay: ignore never gates
                    // priority (follow wins), so the ordinary
                    // set alone decides.
                    NSDictionary *currentFollowedApps =
                        [[LCUpdaterService sharedService]
                            followedApps];
                    BOOL followsChanged =
                        ![currentFollowedApps
                            isEqual:followedApps];
                    BOOL ignoredChanged =
                        LCUpdaterRefreshCandidateIgnoredState(
                            candidates);
                    if (followsChanged) {
                        kNotificationEvaluationPending = YES;
                    }
                    if (followsChanged || ignoredChanged) {
                        visibleAppIdentifiers =
                            LCUpdaterOrdinaryVisibleAppIdentifiers(
                                candidates, currentFollowedApps);
                    }
                    // The tweak/plugin legs are recomputed
                    // unconditionally, like follow/ignored: a
                    // tweak update installed away (or a plugin
                    // check landing) during the settings /
                    // priority-post window must not leave the
                    // ordinary body counting a vanished update,
                    // nor mark a just-appeared plugin version
                    // seen without announcing it.
                    tweakIdentifiers =
                        [[LCUpdaterTweakManager sharedManager]
                            availableTweakUpdateIdentifiers];
                    plugin = [LCUpdaterSelfUpdate
                        sharedUpdater].latestInfo;
                    pluginUpdate =
                        plugin.isNewer && plugin.version.length;
                    visibleIdentifiers =
                        [visibleAppIdentifiers mutableCopy];
                    [visibleIdentifiers
                        addObjectsFromArray:tweakIdentifiers];
                    pendingIdentifiers =
                        [LCUpdaterPendingAppIdentifiers(candidates)
                            mutableCopy];
                    [pendingIdentifiers
                        addObjectsFromArray:tweakIdentifiers];
                    if (pluginUpdate) {
                        NSString *pluginIdentifier =
                            LCUpdaterPluginUpdateIdentifier(
                                plugin.version);
                        [visibleIdentifiers
                            addObject:pluginIdentifier];
                        [pendingIdentifiers
                            addObject:pluginIdentifier];
                    }
                    ordinaryShouldNotify =
                        LCUpdaterShouldNotifyOrdinarySetWithFollowNotified(
                            LCUpdaterNotifyUpdatesEnabled(),
                            visibleIdentifiers,
                            LCUpdaterOrdinarySeenIdentifiers(),
                            LCUpdaterFollowNotifiedIdentifiers());
                    ordinaryBody = ordinaryBodyForVisibleApps(
                        visibleAppIdentifiers);
                    if (!ordinaryShouldNotify) {
                        LCUpdaterFinishNotificationEvaluation();
                        return;
                    }
                    UNMutableNotificationContent *content =
                        [[UNMutableNotificationContent alloc] init];
                    content.title =
                        LCLocalized(@"Updates Available");
                    content.body = ordinaryBody;
                    content.sound =
                        [UNNotificationSound defaultSound];
                    UNNotificationRequest *request =
                        [UNNotificationRequest
                            requestWithIdentifier:
                                kNotificationIdentifier
                            content:content trigger:nil];
                    [center addNotificationRequest:request
                        withCompletionHandler:
                            ^(NSError * _Nullable error) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            if (error) {
                                LCUpdaterLog(
                                    @"Update notification failed: %@",
                                    LCUpdaterLocalizedErrorMessage(
                                        error));
                            } else {
                                // Merge over the seen set as it
                                // stands now (priority posts above
                                // may have added marks): visible
                                // plus still-pending marks.
                                LCUpdaterStoreOrdinarySeenIdentifiers(
                                    LCUpdaterOrdinarySeenIdentifiersAfterNotify(
                                        visibleIdentifiers,
                                        LCUpdaterOrdinarySeenIdentifiers(),
                                        pendingIdentifiers));
                            }
                            LCUpdaterFinishNotificationEvaluation();
                        });
                    }];
                });
            });
        }];
}
