// LCAppUpdater — floating-button preference, legacy cleanup, and fallback gesture.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterShowFloatingButtonDefaultsKey; // LCAppUpdaterShowFloatingButton

#ifdef __cplusplus
extern "C" {
#endif

/// Delete the old virtual Apps-list entry and its data container.
void LCUpdaterRemoveLegacyEntryApp(void);

/// If a previous launch left `selected` pointing at our entry, clear it.
void LCUpdaterClearStaleEntrySelection(void);

/// Attach a long-press on the host tab bar as a fallback entry.
void LCUpdaterAttachFallbackGestures(void);

BOOL LCUpdaterFloatingButtonEnabled(void);
void LCUpdaterSetFloatingButtonEnabled(BOOL enabled);
void LCUpdaterClearLegacyFloatingButtonPreference(void);

/// Diagnostic state for the long-press fallback entry (Settings shows this).
/// tabBarFound = a real UITabBar was found and got a recognizer; windowAttached
/// = the window-level fallback recognizer (bottom ~100pt band) is installed.
/// At least one of the two must be YES for "long-press the bottom bar" to work.
BOOL LCUpdaterFallbackTabBarFound(void);
BOOL LCUpdaterFallbackWindowAttached(void);

/// Product decision (1.3.0): the floating pill is always shown on LC's Apps
/// page and cannot be hidden. LCUpdaterFloatingButtonEnabled() therefore
/// always returns YES; the old LCAppUpdaterShowFloatingButton default is
/// ignored and deleted at startup (see LCUpdaterClearLegacyFloatingButtonPreference).
/// LCUpdaterSetFloatingButtonEnabled() is kept as a no-op for source
/// compatibility only. The long-press tab-bar entry remains as a backup.

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
