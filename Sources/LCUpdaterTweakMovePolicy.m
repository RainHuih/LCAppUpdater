#import "LCUpdaterTweakMovePolicy.h"

static NSString *LCUpdaterTweakMoveNameKey(NSString *name) {
    NSString *key = (name.precomposedStringWithCanonicalMapping
        ?: @"").lowercaseString; // NFC: NFD twin must conflict
    if ([key hasSuffix:@".disabled"]) {
        key = [key substringToIndex:key.length - @".disabled".length];
    }
    return key;
}

BOOL LCUpdaterTweakMoveFolderIsValid(NSString *folder) {
    if (!folder.length) {
        return YES;
    }
    return ![folder containsString:@"/"] &&
           ![folder hasPrefix:@"."] &&
           ![folder.lowercaseString hasSuffix:@".dylib"] &&
           ![folder.lowercaseString hasSuffix:@".framework"] &&
           ![folder.lowercaseString hasSuffix:@".disabled"];
}

NSString *LCUpdaterTweakMoveTargetRelativePath(NSString *fileName,
                                               NSString *folder) {
    if (!fileName.length || [fileName containsString:@"/"] ||
        !LCUpdaterTweakMoveFolderIsValid(folder)) {
        return nil;
    }
    return folder.length
        ? [folder stringByAppendingFormat:@"/%@", fileName]
        : fileName;
}

BOOL LCUpdaterTweakMoveNameConflicts(NSString *fileName,
                                     NSArray<NSString *> *existingNames) {
    NSString *key = LCUpdaterTweakMoveNameKey(fileName);
    if (!key.length) {
        return YES;
    }
    for (NSString *existing in existingNames ?: @[]) {
        if ([LCUpdaterTweakMoveNameKey(existing) isEqualToString:key]) {
            return YES;
        }
    }
    return NO;
}
