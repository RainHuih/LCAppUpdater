// LCAppUpdater — host tab-bar hook adapter (split from
// LCUpdaterUINativeTab.m, 2.0 clearance round).
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.
//
// ALL runtime method replacement for the Hide Tweaks entry
// variant lives in this file and nowhere else: the
// method_setImplementation sites (base + host-subclass
// hooks for setViewControllers:/setTabs:/selection setters)
// plus the original-IMP registry. Everything else in the
// plugin talks to the host through ordinary APIs; if an iOS
// update changes these setters, this is the only file that
// should need to change. Plain Sources Overlay installs no
// filtering: while the flag below is off every hook passes
// straight through to the original implementation.

#import "LCUpdaterUIInternal.h"

typedef void (*LCUpdaterSetViewControllersImp)(id, SEL, NSArray *);
typedef void (*LCUpdaterSetViewControllersAnimatedImp)(id, SEL, NSArray *, BOOL);
static LCUpdaterSetViewControllersImp LCUpdaterOrigSetViewControllers;
static LCUpdaterSetViewControllersAnimatedImp LCUpdaterOrigSetViewControllersAnimated;
static LCUpdaterSetViewControllersImp LCUpdaterOrigSetTabs;
static LCUpdaterSetViewControllersAnimatedImp LCUpdaterOrigSetTabsAnimated;
// Sources Overlay + Hide Tweaks: while set, the tab-list
// setters filter the host Tweaks tab out of incoming lists
// synchronously. Without this the hide was poll-only and a
// SwiftUI rebuild (tab switch / foreground) rendered Tweaks
// until the next reconcile tick (1Hz in steady state).
// Atomic: the swizzled setters can be entered from any
// thread (they bail to the original off-main), while
// syncNativeTab writes this on the main thread.
_Atomic BOOL LCUpdaterHideTweaksActiveFlag;

// Hot swizzle paths: log a guard/filter exception once per site
// (a persistent exception silently disables Hide Tweaks otherwise).
static void LCUpdaterLogHookExceptionOnce(const char *site,
                                          NSException *exception) {
    static _Atomic int logged[6];
    int index = site[0] - '0';
    if (index < 0 || index >= 6) { return; }
    if (atomic_exchange_explicit(&logged[index], 1,
                                 memory_order_relaxed)) { return; }
    LCUpdaterLog(@"Hook guard exception at %s: %@", site + 1,
                 exception.reason ?: exception.name);
}

// Original-IMP registry (defined with the selection setters
// below): a host subclass overriding a tab-list setter
// without calling super bypasses the base swizzle, so
// setViewControllers:/setTabs: resolve their original per
// class exactly like the selection setters. Calling the base
// original directly from a subclass hook would also skip the
// subclass's own logic.
static IMP LCUpdaterResolveSelectionOrigImp(id object, SEL sel, IMP fallback);
static void LCUpdaterCallSelectionOrig(id object, SEL sel, IMP imp,
                                       void (^call)(IMP));
static NSArray *LCUpdaterFilteredControllersForSet(id self,
                                                   NSArray *controllers,
                                                   const char *site) {
    if (!atomic_load_explicit(&LCUpdaterHideTweaksActiveFlag,
                              memory_order_relaxed) ||
        ![NSThread isMainThread]) {
        return nil;
    }
    @try {
        return [[LCUpdaterUI sharedUI]
            overlayFilteredNativeTabControllers:controllers
                                        forHost:(UITabBarController *)self];
    } @catch (NSException *exception) {
        LCUpdaterLogHookExceptionOnce(site, exception);
        return nil;
    }
}
static void LCUpdaterSwizzledSetViewControllers(id self, SEL _cmd,
                                                NSArray *controllers) {
    NSArray *filtered = LCUpdaterFilteredControllersForSet(
        self, controllers, "0 setViewControllers");
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetViewControllers);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetViewControllersImp)imp)(self, _cmd,
                                              filtered ?: controllers);
    });
}

static void LCUpdaterSwizzledSetViewControllersAnimated(id self, SEL _cmd,
                                                        NSArray *controllers,
                                                        BOOL animated) {
    NSArray *filtered = LCUpdaterFilteredControllersForSet(
        self, controllers, "1 setViewControllersAnimated");
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetViewControllersAnimated);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetViewControllersAnimatedImp)imp)(
            self, _cmd, filtered ?: controllers, animated);
    });
}

// iOS 18+ tabs API: SwiftUI's UIKitTabBarController installs
// [UITab] through setTabs:animated: (viewControllers stays
// empty), so filter there exactly like the viewControllers
// setter. Selectors resolved dynamically: pre-iOS18 systems
// simply have no such methods to swizzle. A host subclass
// overriding setTabs: without calling super bypasses the
// base swizzle (host rebuild re-adds Tweaks), so subclass
// overrides are hooked too and originals resolved per class
// through the same registry as the selection setters.
static NSArray *LCUpdaterFilteredTabsForSetTabs(id self, NSArray *tabs) {
    if (![NSThread isMainThread] ||
        !atomic_load_explicit(&LCUpdaterHideTweaksActiveFlag,
                              memory_order_relaxed)) {
        return nil;
    }
    @try {
        return [[LCUpdaterUI sharedUI]
            overlayFilteredNativeTabs:tabs
                              forHost:(UITabBarController *)self];
    } @catch (NSException *exception) {
        LCUpdaterLogHookExceptionOnce("2 setTabs", exception);
        return nil;
    }
}
static void LCUpdaterSwizzledSetTabs(id self, SEL _cmd,
                                     NSArray *tabs) {
    NSArray *filtered = LCUpdaterFilteredTabsForSetTabs(self, tabs);
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetTabs);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetViewControllersImp)imp)(self, _cmd,
                                              filtered ?: tabs);
    });
}

static void LCUpdaterSwizzledSetTabsAnimated(id self, SEL _cmd,
                                             NSArray *tabs, BOOL animated) {
    NSArray *filtered = LCUpdaterFilteredTabsForSetTabs(self, tabs);
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetTabsAnimated);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetViewControllersAnimatedImp)imp)(
            self, _cmd, filtered ?: tabs, animated);
    });
}

typedef void (*LCUpdaterSetSelectedTabImp)(id, SEL, id);
typedef void (*LCUpdaterSetSelectedIndexImp)(id, SEL, NSUInteger);
static LCUpdaterSetSelectedTabImp LCUpdaterOrigSetSelectedTab;
static LCUpdaterSetSelectedIndexImp LCUpdaterOrigSetSelectedIndex;
static LCUpdaterSetSelectedTabImp LCUpdaterOrigSetSelectedViewController;
// Original IMPs per class (base + any host subclass that
// overrides a selection setter without calling super, e.g.
// SwiftUI.UIKitTabBarController): a base-only swizzle is
// bypassed entirely by such an override, so the selection
// guard never sees the reset. Keyed by class pointer ->
// selector name -> IMP. In-progress entries let a subclass
// original that calls super fall through to the next
// registered IMP instead of recursing into itself.
// Copy-on-write C registry: registrations are few (base +
// host subclasses x 7 setters) and happen once, while
// resolve/call run on every swizzled setter. Readers load
// the snapshot pointer atomically and scan plain structs —
// no @synchronized, NSValue/NSStringFromSelector
// allocations, or dictionary hashing in the setter path.
// Superseded snapshots are intentionally leaked (bounded by
// the registration count) so lock-free readers never race a
// free. Selector pointer equality is exact: selectors are
// uniqued by the runtime.
typedef struct {
    Class cls;
    SEL sel;
    IMP imp;
} LCUpdaterOrigImpEntry;
typedef struct {
    NSUInteger count;
    LCUpdaterOrigImpEntry entries[];
} LCUpdaterOrigImpRegistry;
static _Atomic(LCUpdaterOrigImpRegistry *) LCUpdaterOrigImpRegistryPtr;
static void LCUpdaterRegisterSelectionOrigImp(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel || !imp) { return; }
    @synchronized ([UITabBarController class]) {
        LCUpdaterOrigImpRegistry *old = atomic_load_explicit(
            &LCUpdaterOrigImpRegistryPtr, memory_order_relaxed);
        NSUInteger oldCount = old ? old->count : 0;
        BOOL replaces = NO;
        for (NSUInteger i = 0; i < oldCount; i++) {
            if (old->entries[i].cls == cls &&
                old->entries[i].sel == sel) {
                replaces = YES;
                break;
            }
        }
        NSUInteger count = oldCount + (replaces ? 0 : 1);
        LCUpdaterOrigImpRegistry *registry = malloc(
            sizeof(LCUpdaterOrigImpRegistry) +
            count * sizeof(LCUpdaterOrigImpEntry));
        if (!registry) { return; }
        registry->count = count;
        BOOL written = NO;
        for (NSUInteger i = 0; i < oldCount; i++) {
            registry->entries[i] = old->entries[i];
            if (old->entries[i].cls == cls &&
                old->entries[i].sel == sel) {
                registry->entries[i].imp = imp;
                written = YES;
            }
        }
        if (!written) {
            registry->entries[oldCount] =
                (LCUpdaterOrigImpEntry){ cls, sel, imp };
        }
        atomic_store_explicit(&LCUpdaterOrigImpRegistryPtr, registry,
                              memory_order_release);
    }
}
// In-progress originals on a thread-local stack: a subclass
// original calling super re-enters the swizzle on the same
// thread, and resolve must fall through to the next
// registered IMP instead of recursing. Thread-local also
// drops the old global array's cross-thread false positives
// for the same object.
typedef struct {
    void *object;
    SEL sel;
    IMP imp;
} LCUpdaterInProgressEntry;
static __thread LCUpdaterInProgressEntry
    LCUpdaterInProgressStack[32];
static __thread NSUInteger LCUpdaterInProgressDepth;
static IMP LCUpdaterResolveSelectionOrigImp(id object, SEL sel, IMP fallback) {
    LCUpdaterOrigImpRegistry *registry = atomic_load_explicit(
        &LCUpdaterOrigImpRegistryPtr, memory_order_acquire);
    IMP firstInProgress = NULL;
    if (registry) {
        for (Class cls = [object class]; cls;
             cls = class_getSuperclass(cls)) {
            IMP imp = NULL;
            for (NSUInteger i = 0; i < registry->count; i++) {
                if (registry->entries[i].cls == cls &&
                    registry->entries[i].sel == sel) {
                    imp = registry->entries[i].imp;
                    break;
                }
            }
            if (!imp) { continue; }
            BOOL inProgress = NO;
            for (NSUInteger i = 0; i < LCUpdaterInProgressDepth; i++) {
                if (LCUpdaterInProgressStack[i].object ==
                        (__bridge void *)object &&
                    LCUpdaterInProgressStack[i].sel == sel &&
                    LCUpdaterInProgressStack[i].imp == imp) {
                    inProgress = YES;
                    break;
                }
            }
            if (!inProgress) { return imp; }
            if (!firstInProgress) { firstInProgress = imp; }
        }
    }
    // No next IMP to fall through to and no base fallback
    // (subclass-only setter, e.g. setSelectedTab: before the
    // base class had it): re-entering the in-progress original
    // is ordinary recursion semantics, while returning NULL
    // would silently drop the setter call entirely. The
    // original cannot be calling super in this configuration
    // (there is no super implementation to call), so this
    // cannot recurse through the swizzle.
    return fallback ?: firstInProgress;
}
static void LCUpdaterCallSelectionOrig(id object, SEL sel, IMP imp,
                                       void (^call)(IMP)) {
    if (!imp) { return; }
    if (LCUpdaterInProgressDepth >=
        sizeof(LCUpdaterInProgressStack) /
            sizeof(LCUpdaterInProgressStack[0])) {
        // Pathological nesting: call untracked rather than
        // dropping the setter.
        call(imp);
        return;
    }
    NSUInteger slot = LCUpdaterInProgressDepth++;
    LCUpdaterInProgressStack[slot] = (LCUpdaterInProgressEntry){
        (__bridge void *)object, sel, imp };
    @try { call(imp); } @finally {
        // Pop this entry (normally the top; search keeps the
        // stack consistent if a nested call unwound oddly).
        for (NSUInteger i = LCUpdaterInProgressDepth; i > 0; i--) {
            if (LCUpdaterInProgressStack[i - 1].object ==
                    (__bridge void *)object &&
                LCUpdaterInProgressStack[i - 1].sel == sel &&
                LCUpdaterInProgressStack[i - 1].imp == imp) {
                memmove(&LCUpdaterInProgressStack[i - 1],
                        &LCUpdaterInProgressStack[i],
                        (LCUpdaterInProgressDepth - i) *
                            sizeof(LCUpdaterInProgressEntry));
                LCUpdaterInProgressDepth--;
                break;
            }
        }
    }
}
static BOOL LCUpdaterSelectionGuardActive(void) {
    // Hide Tweaks guards selection: SwiftUI may select the
    // (filtered-out) Tweaks tab right after a rebuild.
    return atomic_load_explicit(&LCUpdaterHideTweaksActiveFlag,
                                memory_order_relaxed) &&
        [NSThread isMainThread];
}
static void LCUpdaterSwizzledSetSelectedTab(id self, SEL _cmd, id tab) {
    id guarded = tab;
    if (LCUpdaterSelectionGuardActive()) {
        @try {
            guarded = [[LCUpdaterUI sharedUI] guardedSelectedTab:tab
                forHost:(UITabBarController *)self];
        } @catch (NSException *exception) {
            LCUpdaterLogHookExceptionOnce("3 setSelectedTab", exception);
            guarded = tab;
        }
    }
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetSelectedTab);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetSelectedTabImp)imp)(self, _cmd, guarded);
    });
}
static void LCUpdaterSwizzledSetSelectedIndex(id self, SEL _cmd,
                                              NSUInteger index) {
    NSUInteger guarded = index;
    if (LCUpdaterSelectionGuardActive()) {
        @try {
            guarded = [[LCUpdaterUI sharedUI] guardedSelectedIndex:index
                forHost:(UITabBarController *)self];
        } @catch (NSException *exception) {
            LCUpdaterLogHookExceptionOnce("4 setSelectedIndex", exception);
            guarded = index;
        }
    }
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetSelectedIndex);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetSelectedIndexImp)imp)(self, _cmd, guarded);
    });
}
static void LCUpdaterSwizzledSetSelectedViewController(id self, SEL _cmd,
                                                       id controller) {
    id guarded = controller;
    if (LCUpdaterSelectionGuardActive()) {
        @try {
            guarded = [[LCUpdaterUI sharedUI]
                guardedSelectedViewController:controller
                forHost:(UITabBarController *)self];
        } @catch (NSException *exception) {
            LCUpdaterLogHookExceptionOnce("5 setSelectedViewController", exception);
            guarded = controller;
        }
    }
    IMP orig = LCUpdaterResolveSelectionOrigImp(
        self, _cmd, (IMP)LCUpdaterOrigSetSelectedViewController);
    LCUpdaterCallSelectionOrig(self, _cmd, orig, ^(IMP imp) {
        ((LCUpdaterSetSelectedTabImp)imp)(self, _cmd, guarded);
    });
}
/// Hook selection setters on the actual host class chain when
/// a subclass overrides them (base swizzle bypassed). Logs the
/// host class + overridden selectors once per class so device
/// diagnostics show whether SwiftUI's controller overrides.
void LCUpdaterInstallSelectionGuardForHostClass(Class hostClass) {
    if (!hostClass ||
        ![hostClass isSubclassOfClass:[UITabBarController class]]) {
        return;
    }
    // Fast path for the 0.15s sync ticks: last hooked host
    // class, checked atomically before the synchronized set.
    static _Atomic(Class) lastHookedClass;
    if (atomic_load_explicit(&lastHookedClass,
                             memory_order_relaxed) == hostClass) {
        return;
    }
    static NSMutableSet<NSValue *> *loggedClasses;
    @synchronized ([UITabBarController class]) {
        if (!loggedClasses) { loggedClasses = [NSMutableSet set]; }
        NSValue *hostKey = [NSValue valueWithPointer:(void *)hostClass];
        if ([loggedClasses containsObject:hostKey]) {
            atomic_store_explicit(&lastHookedClass, hostClass,
                                  memory_order_relaxed);
            return; // already logged + hooked (sync ticks at 0.15s)
        }
        {
            NSMutableArray<NSString *> *overrides = [NSMutableArray array];
            NSMutableArray<NSString *> *setTabsOverrides =
                [NSMutableArray array];
            for (Class cls = hostClass;
                 cls && cls != [UITabBarController class];
                 cls = class_getSuperclass(cls)) {
                unsigned int count = 0;
                Method *methods = class_copyMethodList(cls, &count);
                for (unsigned int i = 0; i < count; i++) {
                    NSString *name = NSStringFromSelector(
                        method_getName(methods[i]));
                    if ([name isEqualToString:@"setSelectedTab:"] ||
                        [name isEqualToString:@"setSelectedIndex:"] ||
                        [name isEqualToString:@"setSelectedViewController:"] ||
                        [name isEqualToString:@"setViewControllers:"] ||
                        [name isEqualToString:@"setViewControllers:animated:"] ||
                        [name isEqualToString:@"setTabs:"] ||
                        [name isEqualToString:@"setTabs:animated:"]) {
                        NSString *entry = [NSString stringWithFormat:
                            @"%@.%@", NSStringFromClass(cls), name];
                        [overrides addObject:entry];
                        if ([name hasPrefix:@"setTabs:"]) {
                            [setTabsOverrides addObject:entry];
                        }
                    }
                }
                free(methods);
            }
            // IMP-owning class per selector: diagnostics show
            // whether setTabs:/selection setters live on the
            // SwiftUI subclass (base swizzle bypassed) or base.
            LCUpdaterLog(@"Native tab host class %@ selection overrides: %@",
                NSStringFromClass(hostClass),
                overrides.count ? [overrides componentsJoinedByString:@", "]
                                : @"none");
            LCUpdaterLog(@"Native tab setTabs IMP class: %@",
                setTabsOverrides.count
                    ? [setTabsOverrides componentsJoinedByString:@", "]
                    : @"UITabBarController (base)");
        }
    // Hooking stays inside the lock: marking the class
    // logged before hooks land let a concurrent caller
    // return believing it was hooked, and two callers
    // could register a swizzled IMP as the original.
    struct { SEL sel; IMP swizzled; } hooks[] = {
        { NSSelectorFromString(@"setSelectedTab:"),
          (IMP)LCUpdaterSwizzledSetSelectedTab },
        { @selector(setSelectedIndex:),
          (IMP)LCUpdaterSwizzledSetSelectedIndex },
        { @selector(setSelectedViewController:),
          (IMP)LCUpdaterSwizzledSetSelectedViewController },
        { NSSelectorFromString(@"setTabs:"),
          (IMP)LCUpdaterSwizzledSetTabs },
        { NSSelectorFromString(@"setTabs:animated:"),
          (IMP)LCUpdaterSwizzledSetTabsAnimated },
        // Same bypass on the viewControllers representation:
        // a subclass override that never calls super would
        // rebuild the host list with Tweaks back, unfiltered.
        { @selector(setViewControllers:),
          (IMP)LCUpdaterSwizzledSetViewControllers },
        { @selector(setViewControllers:animated:),
          (IMP)LCUpdaterSwizzledSetViewControllersAnimated },
    };
    for (Class cls = hostClass;
         cls && cls != [UITabBarController class];
         cls = class_getSuperclass(cls)) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(cls, &count);
        for (unsigned int i = 0; i < count; i++) {
            SEL sel = method_getName(methods[i]);
            for (unsigned int h = 0;
                 h < sizeof(hooks) / sizeof(hooks[0]); h++) {
                if (sel != hooks[h].sel) { continue; }
                IMP current = method_getImplementation(methods[i]);
                if (current == hooks[h].swizzled) { continue; }
                LCUpdaterRegisterSelectionOrigImp(cls, sel, current);
                method_setImplementation(methods[i], hooks[h].swizzled);
            }
        }
        free(methods);
    }
    // Mark only after hooks land: an exception above
    // must leave the class retryable, not logged-but-
    // unhooked. Concurrent callers block on the lock.
    [loggedClasses addObject:hostKey];
    atomic_store_explicit(&lastHookedClass, hostClass,
                          memory_order_relaxed);
    }
}

void LCUpdaterInstallNativeTabSwizzle(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method plain = class_getInstanceMethod(
            [UITabBarController class], @selector(setViewControllers:));
        Method animated = class_getInstanceMethod(
            [UITabBarController class],
            @selector(setViewControllers:animated:));
        if (plain) {
            LCUpdaterOrigSetViewControllers =
                (LCUpdaterSetViewControllersImp)method_getImplementation(plain);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                @selector(setViewControllers:),
                (IMP)LCUpdaterOrigSetViewControllers);
            method_setImplementation(
                plain, (IMP)LCUpdaterSwizzledSetViewControllers);
        }
        if (animated) {
            LCUpdaterOrigSetViewControllersAnimated =
                (LCUpdaterSetViewControllersAnimatedImp)
                    method_getImplementation(animated);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                @selector(setViewControllers:animated:),
                (IMP)LCUpdaterOrigSetViewControllersAnimated);
            method_setImplementation(
                animated, (IMP)LCUpdaterSwizzledSetViewControllersAnimated);
        }
        // Base swizzle + per-subclass hooks (installed with
        // the selection guard): a subclass overriding setTabs:
        // without calling super otherwise rebuilds the host
        // tabs with Tweaks back and filtering never runs.
        Method tabsPlain = class_getInstanceMethod(
            [UITabBarController class],
            NSSelectorFromString(@"setTabs:"));
        Method tabsAnimated = class_getInstanceMethod(
            [UITabBarController class],
            NSSelectorFromString(@"setTabs:animated:"));
        if (tabsPlain) {
            LCUpdaterOrigSetTabs =
                (LCUpdaterSetViewControllersImp)
                    method_getImplementation(tabsPlain);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                NSSelectorFromString(@"setTabs:"),
                (IMP)LCUpdaterOrigSetTabs);
            method_setImplementation(
                tabsPlain, (IMP)LCUpdaterSwizzledSetTabs);
        }
        if (tabsAnimated) {
            LCUpdaterOrigSetTabsAnimated =
                (LCUpdaterSetViewControllersAnimatedImp)
                    method_getImplementation(tabsAnimated);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                NSSelectorFromString(@"setTabs:animated:"),
                (IMP)LCUpdaterOrigSetTabsAnimated);
            method_setImplementation(
                tabsAnimated, (IMP)LCUpdaterSwizzledSetTabsAnimated);
        }
        Method selTab = class_getInstanceMethod(
            [UITabBarController class],
            NSSelectorFromString(@"setSelectedTab:"));
        if (selTab) {
            LCUpdaterOrigSetSelectedTab =
                (LCUpdaterSetSelectedTabImp)
                    method_getImplementation(selTab);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                NSSelectorFromString(@"setSelectedTab:"),
                (IMP)LCUpdaterOrigSetSelectedTab);
            method_setImplementation(
                selTab, (IMP)LCUpdaterSwizzledSetSelectedTab);
        }
        Method selIndex = class_getInstanceMethod(
            [UITabBarController class], @selector(setSelectedIndex:));
        if (selIndex) {
            LCUpdaterOrigSetSelectedIndex =
                (LCUpdaterSetSelectedIndexImp)
                    method_getImplementation(selIndex);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class], @selector(setSelectedIndex:),
                (IMP)LCUpdaterOrigSetSelectedIndex);
            method_setImplementation(
                selIndex, (IMP)LCUpdaterSwizzledSetSelectedIndex);
        }
        Method selVC = class_getInstanceMethod(
            [UITabBarController class],
            @selector(setSelectedViewController:));
        if (selVC) {
            LCUpdaterOrigSetSelectedViewController =
                (LCUpdaterSetSelectedTabImp)
                    method_getImplementation(selVC);
            LCUpdaterRegisterSelectionOrigImp(
                [UITabBarController class],
                @selector(setSelectedViewController:),
                (IMP)LCUpdaterOrigSetSelectedViewController);
            method_setImplementation(
                selVC, (IMP)LCUpdaterSwizzledSetSelectedViewController);
        }
    });
}
