#import <Foundation/Foundation.h>
#import "../Sources/LCUpdaterTweakMovePolicy.h"
static int failures = 0;
#define CHECK(cond, name) do { if (!(cond)) { failures++; NSLog(@"FAIL %s", name); } } while (0)
int main(void) {
    @autoreleasepool {
        CHECK(([LCUpdaterTweakMoveTargetRelativePath(@"A.dylib", nil) isEqualToString:@"A.dylib"]), "root target");
        CHECK(([LCUpdaterTweakMoveTargetRelativePath(@"A.dylib", @"App") isEqualToString:@"App/A.dylib"]), "folder target");
        CHECK((LCUpdaterTweakMoveTargetRelativePath(@"A.dylib", @"a/b") == nil), "nested folder rejected");
        CHECK((LCUpdaterTweakMoveTargetRelativePath(@"A.dylib", @".hidden") == nil), "dot folder rejected");
        CHECK((LCUpdaterTweakMoveNameConflicts(@"A.dylib", (@[@"a.DYLIB"]))), "case conflict");
        CHECK((LCUpdaterTweakMoveNameConflicts(@"A.dylib", (@[@"A.dylib.disabled"]))), "disabled conflict");
        CHECK((LCUpdaterTweakMoveNameConflicts(@"A.dylib.disabled", (@[@"A.dylib"]))), "enabled conflict");
        CHECK((!LCUpdaterTweakMoveNameConflicts(@"A.dylib", (@[@"B.dylib"]))), "no conflict");
        CHECK((LCUpdaterTweakMoveFolderIsValid(@"UIAddOns")), "uiaddons valid");
        CHECK((!LCUpdaterTweakMoveFolderIsValid(@"x.framework")), "framework folder rejected");
        // Global folder: new LC lands Global in global/,
        // old LC keeps the root (nil). Explicit folder wins.
        CHECK(([LCUpdaterNormalizedImportFolder(nil, YES) isEqualToString:@"global"]), "new host import nil -> global");
        CHECK(([LCUpdaterNormalizedImportFolder(@"", YES) isEqualToString:@"global"]), "new host import empty -> global");
        CHECK((LCUpdaterNormalizedImportFolder(nil, NO) == nil), "old host import nil -> root");
        CHECK((LCUpdaterNormalizedImportFolder(@"", NO) == nil), "old host import empty -> root");
        CHECK(([LCUpdaterNormalizedImportFolder(@"App", YES) isEqualToString:@"App"]), "explicit folder wins new host");
        CHECK(([LCUpdaterNormalizedImportFolder(@"UIAddOns", YES) isEqualToString:@"UIAddOns"]), "uiaddons folder wins");
        CHECK(([LCUpdaterGlobalMoveTargetFolder(YES) isEqualToString:@"global"]), "new host global move target");
        CHECK((LCUpdaterGlobalMoveTargetFolder(NO) == nil), "old host global move target root");
        CHECK((LCUpdaterIsGlobalTweakFolderName(@"global")), "global name");
        CHECK((LCUpdaterIsGlobalTweakFolderName(@"Global")), "global name any case");
        CHECK((!LCUpdaterIsGlobalTweakFolderName(@"global2")), "global2 not global");
        CHECK((!LCUpdaterIsGlobalTweakFolderName(nil)), "nil not global");
        CHECK((LCUpdaterRelativePathIsInGlobalFolder(@"global/A.dylib")), "in global");
        CHECK((LCUpdaterRelativePathIsInGlobalFolder(@"Global/A.dylib.disabled")), "in global any case");
        CHECK((!LCUpdaterRelativePathIsInGlobalFolder(@"A.dylib")), "root not in global");
        CHECK((!LCUpdaterRelativePathIsInGlobalFolder(@"global")), "folder itself not in global");
        CHECK((!LCUpdaterRelativePathIsInGlobalFolder(@"App/global/A.dylib")), "nested global not in global");
        CHECK((!LCUpdaterRelativePathIsInGlobalFolder(@"global/Sub/A.dylib")), "below global not directly in global");
        CHECK((!LCUpdaterRelativePathIsInGlobalFolder(@"global/")), "global slash alone not in global");
        CHECK((LCUpdaterRelativePathIsInGlobalFolder(@"GLOBAL/A.framework")), "framework directly in global any case");
        // Migration candidates: dylib/framework, enabled or
        // disabled; never loader/self/symlink/plain files.
        CHECK((LCUpdaterRootItemIsGlobalMigrationCandidate(@"A.dylib", NO, NO)), "dylib candidate");
        CHECK((LCUpdaterRootItemIsGlobalMigrationCandidate(@"A.dylib.disabled", NO, NO)), "disabled dylib candidate");
        CHECK((LCUpdaterRootItemIsGlobalMigrationCandidate(@"A.framework", YES, NO)), "framework candidate");
        CHECK((LCUpdaterRootItemIsGlobalMigrationCandidate(@"A.framework.disabled", YES, NO)), "disabled framework candidate");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"TweakLoader.dylib", NO, NO)), "loader excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"tweakloader.dylib.disabled", NO, NO)), "disabled loader excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"LCAppUpdater.dylib", NO, NO)), "self excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"LCAppUpdater.dylib.disabled", NO, NO)), "disabled self excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"A.dylib", NO, YES)), "symlink excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"A.framework", YES, YES)), "framework symlink excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"notes.txt", NO, NO)), "plain file excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"App", YES, NO)), "plain folder excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"UIAddOns", YES, NO)), "uiaddons folder excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"global", YES, NO)), "global folder excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"A.dylib", YES, NO)), "dylib directory excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@"A.framework", NO, NO)), "framework file excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(@".hidden.dylib", NO, NO)), "dotfile excluded");
        CHECK((!LCUpdaterRootItemIsGlobalMigrationCandidate(nil, NO, NO)), "nil excluded");
        // Migration conflict against global/ contents:
        // same name, disabled variant, case variant all stay.
        CHECK((LCUpdaterTweakMoveNameConflicts(@"A.dylib", (@[@"A.dylib"]))), "global same-name conflict");
        CHECK((LCUpdaterTweakMoveNameConflicts(@"A.dylib", (@[@"a.dylib.disabled"]))), "global disabled-variant conflict");
        CHECK((LCUpdaterTweakMoveNameConflicts(@"A.framework.disabled", (@[@"a.framework"]))), "global framework case conflict");
        CHECK((!LCUpdaterTweakMoveNameConflicts(@"A.dylib", (@[@"B.dylib", @"C.framework"]))), "global no conflict");
        // Install-folder picker: Global choice spelling and
        // remembered-choice highlight resolution.
        CHECK(([LCUpdaterInstallFolderGlobalChoice(YES) isEqualToString:@"global"]), "install global choice new host");
        CHECK(([LCUpdaterInstallFolderGlobalChoice(NO) isEqualToString:@""]), "install global choice old host root");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(nil, (@[@"App"]), YES) isEqualToString:@"global"]), "no last choice highlights global new");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(nil, (@[@"App"]), NO) isEqualToString:@""]), "no last choice highlights global old");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"", (@[@"App"]), YES) isEqualToString:@"global"]), "old root choice highlights global after upgrade");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"App", (@[@"App", @"Other"]), YES) isEqualToString:@"App"]), "existing last folder highlights");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"app", (@[@"App"]), YES) isEqualToString:@"App"]), "last folder case resolves to on-disk spelling");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"Gone", (@[@"App"]), YES) isEqualToString:@"global"]), "deleted last folder falls back global new");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"Gone", (@[@"App"]), NO) isEqualToString:@""]), "deleted last folder falls back global old");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"UIAddOns", (@[@"App"]), YES) isEqualToString:@"UIAddOns"]), "uiaddons highlights even when folder missing");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"uiaddons", (@[]), NO) isEqualToString:@"UIAddOns"]), "uiaddons any case canonical");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"Global", (@[@"App"]), YES) isEqualToString:@"global"]), "global any case new host");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"global", (@[@"global"]), NO) isEqualToString:@"global"]), "plain global folder old host highlights itself");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"global", (@[@"App"]), NO) isEqualToString:@""]), "stored global without folder old host falls back root");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@"a/b", (@[@"a/b"]), YES) isEqualToString:@"global"]), "nested last choice rejected");
        CHECK(([LCUpdaterResolvedInstallFolderHighlight(@".hidden", (@[@".hidden"]), YES) isEqualToString:@"global"]), "dot last choice rejected");
    }
    return failures ? 1 : 0;
}
