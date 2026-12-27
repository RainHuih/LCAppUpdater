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
    }
    return failures ? 1 : 0;
}
