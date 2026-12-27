// LCAppUpdater — tweak move-to-folder policy (Foundation only).
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// nil/empty folder = Tweaks root (Global).
BOOL LCUpdaterTweakMoveFolderIsValid(NSString *_Nullable folder);
NSString *_Nullable LCUpdaterTweakMoveTargetRelativePath(NSString *fileName,
                                                         NSString *_Nullable folder);
/// Same-name conflict, case-insensitive, ".disabled" variant counts.
BOOL LCUpdaterTweakMoveNameConflicts(NSString *fileName,
                                     NSArray<NSString *> *existingNames);
NS_ASSUME_NONNULL_END
