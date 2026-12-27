// LCAppUpdater — tweak move-to-folder / global-folder
// policy (Foundation only, host-testable).
//
// New LiveContainer (host tab API present) loads global
// tweaks only from Tweaks/global (non-recursive) plus the
// per-app LCTweakFolder; dylibs sitting in the Tweaks root
// are never loaded. Old LC loads the root itself as the
// global set. Every "Global Tweaks" decision below takes
// the new-host flag so old-LC behavior stays identical.
#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
/// nil/empty folder = Tweaks root (Global on old LC).
BOOL LCUpdaterTweakMoveFolderIsValid(NSString *_Nullable folder);
NSString *_Nullable LCUpdaterTweakMoveTargetRelativePath(NSString *fileName,
                                                         NSString *_Nullable folder);
/// Same-name conflict, case-insensitive, ".disabled" variant counts.
BOOL LCUpdaterTweakMoveNameConflicts(NSString *fileName,
                                     NSArray<NSString *> *existingNames);

/// The global tweak folder name on new LC: @"global".
FOUNDATION_EXPORT NSString * const LCUpdaterGlobalTweakFolderName;
/// YES for the global folder name itself, any letter case
/// (APFS resolves "Global" to the same directory).
BOOL LCUpdaterIsGlobalTweakFolderName(NSString *_Nullable name);
/// YES when relativePath sits directly in global/
/// ("global/Foo.dylib", any case of the folder spelling).
BOOL LCUpdaterRelativePathIsInGlobalFolder(
    NSString *_Nullable relativePath);
/// Import/install destination folder: an explicit folder
/// always wins; nil/empty means Global, which is global/
/// on new LC and the Tweaks root (nil) on old LC.
NSString *_Nullable LCUpdaterNormalizedImportFolder(
    NSString *_Nullable folder, BOOL newHost);
/// Move-to-folder "Global Tweaks" target: global/ on new
/// LC, the Tweaks root (nil) on old LC.
NSString *_Nullable LCUpdaterGlobalMoveTargetFolder(BOOL newHost);
/// Root stray that auto-migrates into global/ on new LC:
/// a .dylib file or .framework bundle, enabled or
/// .disabled. Never TweakLoader, never LCAppUpdater
/// itself (its load locations are root/UIAddOns), never a
/// symlink, never an ordinary file or plain folder.
BOOL LCUpdaterRootItemIsGlobalMigrationCandidate(
    NSString *_Nullable fileName, BOOL isDirectory, BOOL isSymlink);

/// Install-to-folder picker choice for Global Tweaks:
/// @"global" on new LC, @"" (the Tweaks root) on old LC.
/// Never nil: nil is the picker's Cancel result, so the
/// root choice needs its own spelling. intoFolder treats
/// @"" exactly like nil (see LCUpdaterNormalizedImportFolder).
NSString *LCUpdaterInstallFolderGlobalChoice(BOOL newHost);
/// Which picker row the remembered last choice highlights:
/// the last choice when it still names an offered row
/// (Global, UIAddOns — always offered, created on install
/// when missing — or an existing folder, returned in its
/// on-disk spelling), otherwise Global. A choice stored
/// on old LC (@"" root) highlights Global after upgrade;
/// a stored @"global" on old LC only highlights when a
/// plain folder of that name exists. Garbage (nested,
/// dot-prefixed, non-string) falls back to Global.
NSString *LCUpdaterResolvedInstallFolderHighlight(
    NSString *_Nullable lastChoice,
    NSArray<NSString *> *_Nullable existingFolders,
    BOOL newHost);
NS_ASSUME_NONNULL_END
