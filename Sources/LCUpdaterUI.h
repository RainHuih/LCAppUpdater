// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCUpdaterModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterUI : NSObject <UITabBarControllerDelegate>
+ (instancetype)sharedUI;
- (void)installOverlay;
- (void)reloadOverlayPreference;
/// YES when the overlay is not attached and the dock /
/// long-press fallback is the visible entry (Settings notice).
- (BOOL)entryFallbackActive;
/// YES when the Sources Overlay is attached (primary entry
/// live). Long-press fallback must not open the modal sheet
/// then; it is only for attach failure / no Sources page.
- (BOOL)sourcesOverlayAttached;
- (void)updateBadgeWithSnapshot:(nullable LCUpdaterSnapshot *)snapshot;
- (void)presentManager;
/// Fresh manager container for the host's official tab API
/// (LCUITweakHelper registerTabBarItem, LiveContainer
/// 3.8.17+). Embeds its pages on first appear like the
/// overlay container.
- (UIViewController *)makeManagerViewController;
/// Fresh settings page for the host plugin manager
/// (registerSettingsPage, LiveContainer 3.8.17+).
- (UIViewController *)makeSettingsViewController;
/// Close from a plugin root page: dismiss the fallback sheet,
/// or switch back to the previous LiveContainer tab when the plugin
/// is embedded in the Sources overlay container.
- (void)closeManagerFromController:(UIViewController *)controller;
/// Rebuild the manager UI in place after a language change, in
/// whichever entry (sheet or overlay) is currently showing it.
- (void)rebuildManagerForLanguageFromController:(UIViewController *)controller;
/// Mark that an install was handed off (app IPA jump or tweak
/// replace): on the next foreground return the snapshot and tweak
/// updates are force-refreshed so badges do not stay stale.
/// As above, carrying the install target when the caller knows it:
/// the badge poll then stops as soon as the installed version matches
/// the target (update-count change remains the fallback signal).
- (void)noteInstallHandoffForBundleIdentifier:(nullable NSString *)bundleIdentifier
                                targetVersion:(nullable NSString *)targetVersion
                           targetBuildVersion:(nullable NSString *)targetBuildVersion;
/// Install handoff from inside the overlay (no modal to
/// dismiss): switch the host back to the previous LiveContainer
/// tab so its install UI is what the user sees.
- (void)switchHostTabAwayFromNativeTabForInstall;
/// The entry mode changed: forget any strip circuit-breaker
/// state so the new overlay variant gets a fresh attempt.
- (void)resetNativeTabCircuitBreaker;
/// Language changed: replace the overlay container (title +
/// pages) in place. Without `replacingSelected`, a container the
/// user is currently in is left alone (config restore from inside
/// it keeps the relaunch-note behavior); a non-selected container
/// is replaced without stealing the host selection.
- (void)invalidateNativeTabContainerForLanguageChangeReplacingSelected:
    (BOOL)replacingSelected;
/// Force snapshot + tweak-update refresh and badge recompute now,
/// bypassing the background throttles.
- (void)refreshBadgeAfterInstall;
@end

NS_ASSUME_NONNULL_END
