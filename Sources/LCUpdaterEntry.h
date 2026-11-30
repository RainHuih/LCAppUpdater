// LCAppUpdater — virtual Apps-list entry and host launch intercept.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const LCUpdaterEntryBundleIdentifier; // com.lcappupdater.entry
FOUNDATION_EXPORT NSString * const LCUpdaterEntryFolderName;       // LCAppUpdater.app
FOUNDATION_EXPORT NSString * const LCUpdaterEntryDisplayName;      // 软件源更新
FOUNDATION_EXPORT NSString * const LCUpdaterEntryDataUUID;         // LCAppUpdaterData
FOUNDATION_EXPORT NSString * const LCUpdaterShowFloatingButtonDefaultsKey; // LCAppUpdaterShowFloatingButton

#ifdef __cplusplus
extern "C" {
#endif

/// YES when `value` is our entry folder name, bundle id, or a path ending in them.
BOOL LCUpdaterIsEntryIdentifier(id _Nullable value);

/// YES when the installed-app bundle id or folder name belongs to our entry.
BOOL LCUpdaterIsEntryApp(NSString * _Nullable bundleIdentifier, NSString * _Nullable folderName);

/// Create or refresh Documents/Applications/LCAppUpdater.app (synchronous, safe before UI).
void LCUpdaterEnsureEntryApp(void);

/// Update the entry's `remark` so the Apps list can show "有 N 个更新".
void LCUpdaterUpdateEntryRemark(NSUInteger updateCount);

/// Install ObjC launch hooks. Must run in the host constructor before SwiftUI main.
void LCUpdaterInstallLaunchHooks(void);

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
