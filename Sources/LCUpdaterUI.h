// LCAppUpdater — host overlay and source/update manager UI.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import "LCUpdaterModel.h"

NS_ASSUME_NONNULL_BEGIN

@interface LCUpdaterUI : NSObject
+ (instancetype)sharedUI;
- (void)installOverlay;
- (void)removeOverlay;
- (void)reloadOverlayPreference;
- (void)updateBadgeWithSnapshot:(nullable LCUpdaterSnapshot *)snapshot;
- (void)presentManager;
- (void)hidePillUntilNextLaunch;
@end

NS_ASSUME_NONNULL_END
