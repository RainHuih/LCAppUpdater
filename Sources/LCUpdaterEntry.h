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

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
