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
    }
    return failures ? 1 : 0;
}
