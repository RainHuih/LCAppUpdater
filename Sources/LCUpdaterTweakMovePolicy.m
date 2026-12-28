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

NSString * const LCUpdaterGlobalTweakFolderName = @"global";

BOOL LCUpdaterIsGlobalTweakFolderName(NSString *name) {
    return [name.lowercaseString
        isEqualToString:LCUpdaterGlobalTweakFolderName];
}

BOOL LCUpdaterRelativePathIsInGlobalFolder(NSString *relativePath) {
    if (!relativePath.length) {
        return NO;
    }
    // Directly in global/ only, per the header: the host
    // loads global non-recursively, so "global/Sub/Foo.dylib"
    // is not a global tweak. A prefix check read it as one
    // and fired the restart-needed prompt for a file that
    // never loads.
    NSArray<NSString *> *parts =
        [relativePath componentsSeparatedByString:@"/"];
    return parts.count == 2 &&
        LCUpdaterIsGlobalTweakFolderName(parts[0]) &&
        [parts[1] length] > 0;
}

NSString *LCUpdaterNormalizedImportFolder(NSString *folder,
                                          BOOL newHost) {
    if (folder.length) {
        return folder;
    }
    return newHost ? LCUpdaterGlobalTweakFolderName : nil;
}

NSString *LCUpdaterGlobalMoveTargetFolder(BOOL newHost) {
    return newHost ? LCUpdaterGlobalTweakFolderName : nil;
}

BOOL LCUpdaterRootItemIsGlobalMigrationCandidate(
        NSString *fileName, BOOL isDirectory, BOOL isSymlink) {
    if (!fileName.length || isSymlink ||
        [fileName hasPrefix:@"."] ||
        [fileName containsString:@"/"]) {
        return NO;
    }
    NSString *base = fileName.lowercaseString;
    if ([base hasSuffix:@".disabled"]) {
        base = [base substringToIndex:
            base.length - @".disabled".length];
    }
    // The loader and the plugin itself keep their root /
    // UIAddOns load locations; migrating either into
    // global/ would change what the host injects where.
    if ([base isEqualToString:@"tweakloader.dylib"] ||
        [base isEqualToString:@"lcappupdater.dylib"]) {
        return NO;
    }
    if ([base hasSuffix:@".dylib"]) {
        return !isDirectory && base.length > @".dylib".length;
    }
    if ([base hasSuffix:@".framework"]) {
        return isDirectory && base.length > @".framework".length;
    }
    return NO;
}

NSString *LCUpdaterInstallFolderGlobalChoice(BOOL newHost) {
    return newHost ? LCUpdaterGlobalTweakFolderName : @"";
}

NSString *LCUpdaterResolvedInstallFolderHighlight(
        NSString *lastChoice,
        NSArray<NSString *> *existingFolders,
        BOOL newHost) {
    NSString *global = LCUpdaterInstallFolderGlobalChoice(newHost);
    if (![lastChoice isKindOfClass:[NSString class]] ||
        !lastChoice.length) {
        // Nothing remembered, or the old-LC root choice.
        return global;
    }
    if (!LCUpdaterTweakMoveFolderIsValid(lastChoice)) {
        return global;
    }
    if (newHost && LCUpdaterIsGlobalTweakFolderName(lastChoice)) {
        return global;
    }
    if ([lastChoice.lowercaseString isEqualToString:@"uiaddons"]) {
        return @"UIAddOns";
    }
    for (NSString *folder in existingFolders ?: @[]) {
        if ([folder isKindOfClass:[NSString class]] &&
            [folder.lowercaseString
                isEqualToString:lastChoice.lowercaseString]) {
            if (newHost &&
                LCUpdaterIsGlobalTweakFolderName(folder)) {
                return global;
            }
            if ([folder.lowercaseString
                    isEqualToString:@"uiaddons"]) {
                return @"UIAddOns";
            }
            return folder;
        }
    }
    // Remembered folder was deleted/renamed since.
    return global;
}
