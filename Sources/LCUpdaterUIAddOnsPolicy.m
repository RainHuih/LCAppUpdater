// LCAppUpdater — UIAddOns migration decisions.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIAddOnsPolicy.h"
#import <fcntl.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *LCNormalized(NSString *path) {
    NSString *standard = path.stringByStandardizingPath;
    // /var and /private/var (likewise /tmp) spell the
    // same container: dladdr, NSHomeDirectory and the
    // app-group path disagree on the spelling, and a
    // mismatch read as "outside Tweaks" / "not UIAddOns".
    if ([standard hasPrefix:@"/private/var/"]) {
        return [standard substringFromIndex:@"/private".length];
    }
    if ([standard hasPrefix:@"/private/tmp/"]) {
        return [standard substringFromIndex:@"/private".length];
    }
    return standard;
}

static BOOL LCPathIsUnderRoot(NSString *path, NSString *root) {
    if (!path.length || !root.length) {
        return NO;
    }
    NSString *p = LCNormalized(path);
    NSString *r = LCNormalized(root);
    return [p hasPrefix:[r stringByAppendingString:@"/"]];
}

NSArray<NSString *> *LCUpdaterHiddenTabsByApplying(
    BOOL hideSourcesAndTweaks, NSArray *existing) {
    NSMutableArray<NSString *> *result =
        [NSMutableArray array];
    for (id entry in existing ?: @[]) {
        if (![entry isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *tabID = entry;
        if (!hideSourcesAndTweaks &&
            ([tabID isEqualToString:@"sources"] ||
             [tabID isEqualToString:@"tweaks"])) {
            continue;
        }
        if (![result containsObject:tabID]) {
            [result addObject:tabID];
        }
    }
    if (hideSourcesAndTweaks) {
        for (NSString *tabID in @[@"sources", @"tweaks"]) {
            if (![result containsObject:tabID]) {
                [result addObject:tabID];
            }
        }
    }
    return [result copy];
}

BOOL LCUpdaterRelativePathIsSelfPluginCopy(
    NSString *relativePath) {
    if (!relativePath.length) {
        return NO;
    }
    NSString *lower = relativePath.lowercaseString;
    if ([lower hasSuffix:@".disabled"]) {
        lower = [lower substringToIndex:
            lower.length - @".disabled".length];
    }
    return [lower isEqualToString:@"lcappupdater.dylib"] ||
        [lower isEqualToString:
            @"uiaddons/lcappupdater.dylib"];
}

BOOL LCUpdaterHostTabSuppressesOverlay(BOOL helperPresent,
                                       BOOL tabRegistered) {
    return helperPresent && tabRegistered;
}

BOOL LCUpdaterPathIsInUIAddOns(NSString *path,
                              NSString *tweaksRoot) {
    if (!path.length || !tweaksRoot.length) {
        return NO;
    }
    NSString *dir = LCNormalized(
        path.stringByDeletingLastPathComponent);
    NSString *addOns = LCNormalized([tweaksRoot
        stringByAppendingPathComponent:@"UIAddOns"]);
    return [dir isEqualToString:addOns];
}

NSString *LCUpdaterUIAddOnsTargetPath(NSString *tweaksRoot) {
    if (!tweaksRoot.length) {
        return nil;
    }
    return [[tweaksRoot stringByAppendingPathComponent:@"UIAddOns"]
        stringByAppendingPathComponent:@"LCAppUpdater.dylib"];
}

NSString *LCUpdaterUIAddOnsSiblingPath(NSString *destination,
                                      NSString *tweaksRoot) {
    if (!destination.length || !tweaksRoot.length ||
        ![destination.lastPathComponent
            isEqualToString:@"LCAppUpdater.dylib"]) {
        return nil;
    }
    if (LCUpdaterPathIsInUIAddOns(destination, tweaksRoot)) {
        return [tweaksRoot stringByAppendingPathComponent:
            @"LCAppUpdater.dylib"];
    }
    NSString *dir = LCNormalized(
        destination.stringByDeletingLastPathComponent);
    if ([dir isEqualToString:LCNormalized(tweaksRoot)]) {
        return LCUpdaterUIAddOnsTargetPath(tweaksRoot);
    }
    return nil;
}

LCUpdaterUIAddOnsMigrationAction
LCUpdaterUIAddOnsMigrationDecision(NSString *selfPath,
                                  NSString *tweaksRoot,
                                  BOOL disabledCopyExists,
                                  BOOL targetExists,
                                  BOOL targetIdentical,
                                  BOOL tombstoneExists,
                                  BOOL targetIsSymlink,
                                  BOOL targetNewer) {
    if (LCUpdaterPathIsInUIAddOns(selfPath, tweaksRoot)) {
        return LCUpdaterUIAddOnsMigrationSkipAlreadyThere;
    }
    if (!LCPathIsUnderRoot(selfPath, tweaksRoot)) {
        return LCUpdaterUIAddOnsMigrationSkipOutsideTweaks;
    }
    // A present target beats the tombstone: the user
    // manually reinstalled into UIAddOns (the caller
    // clears the marker). Only a missing target with a
    // tombstone is a deliberate deletion to honour.
    if (tombstoneExists && !targetExists &&
        !targetIsSymlink) {
        return LCUpdaterUIAddOnsMigrationSkipTombstone;
    }
    if (disabledCopyExists) {
        return LCUpdaterUIAddOnsMigrationSkipDisabled;
    }
    if (targetIsSymlink) {
        return LCUpdaterUIAddOnsMigrationSkipTargetSymlink;
    }
    if (targetExists && targetIdentical) {
        return LCUpdaterUIAddOnsMigrationSkipIdentical;
    }
    if (targetExists && targetNewer) {
        return LCUpdaterUIAddOnsMigrationSkipTargetNewer;
    }
    return LCUpdaterUIAddOnsMigrationCopy;
}

NSString *LCUpdaterUIAddOnsTombstonePath(NSString *tweaksRoot) {
    if (!tweaksRoot.length) {
        return nil;
    }
    return [[tweaksRoot stringByAppendingPathComponent:@"UIAddOns"]
        stringByAppendingPathComponent:@".lcappupdater-removed"];
}

BOOL LCUpdaterUIAddOnsTombstoneExists(NSString *tweaksRoot) {
    NSString *path = LCUpdaterUIAddOnsTombstonePath(tweaksRoot);
    struct stat info;
    return path.length &&
        lstat(path.fileSystemRepresentation, &info) == 0 &&
        S_ISREG(info.st_mode);
}

BOOL LCUpdaterUIAddOnsWriteTombstone(NSString *tweaksRoot) {
    NSString *path = LCUpdaterUIAddOnsTombstonePath(tweaksRoot);
    if (!path.length) {
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = path.stringByDeletingLastPathComponent;
    if (![fm createDirectoryAtPath:dir
       withIntermediateDirectories:YES
                        attributes:nil
                             error:nil]) {
        return NO;
    }
    struct stat info;
    if (lstat(path.fileSystemRepresentation, &info) == 0 &&
        !S_ISREG(info.st_mode)) {
        // Planted symlink/other at the marker path:
        // never write through it.
        return NO;
    }
    NSString *body = [NSString stringWithFormat:@"%@\n",
        [NSDate date]];
    return [body writeToFile:path
                  atomically:YES
                    encoding:NSUTF8StringEncoding
                       error:nil];
}

BOOL LCUpdaterUIAddOnsClearTombstone(NSString *tweaksRoot) {
    NSString *path = LCUpdaterUIAddOnsTombstonePath(tweaksRoot);
    if (!path.length) {
        return NO;
    }
    struct stat info;
    if (lstat(path.fileSystemRepresentation, &info) != 0) {
        return YES; // already gone
    }
    // removeItem unlinks the entry itself, symlink or not.
    return [[NSFileManager defaultManager]
        removeItemAtPath:path error:nil];
}

BOOL LCUpdaterUIAddOnsTargetIsNewer(BOOL targetExists,
                                    BOOL targetIdentical,
                                    NSTimeInterval targetModified,
                                    NSTimeInterval selfModified) {
    return targetExists && !targetIdentical &&
        targetModified > selfModified;
}

BOOL LCUpdaterTabBarItemsContainTag(NSArray *items,
                                    NSString *tag) {
    if (![items isKindOfClass:[NSArray class]] ||
        !tag.length) {
        return NO;
    }
    for (id item in items) {
        if ([item isKindOfClass:[NSString class]]) {
            if ([item isEqualToString:tag]) {
                return YES;
            }
            continue;
        }
        if ([item isKindOfClass:[NSDictionary class]]) {
            for (NSString *key in @[@"tag", @"id",
                                    @"identifier"]) {
                id value = [(NSDictionary *)item objectForKey:key];
                if ([value isKindOfClass:[NSString class]] &&
                    [value isEqualToString:tag]) {
                    return YES;
                }
            }
            continue;
        }
        for (NSString *name in @[@"tag", @"identifier",
                                 @"tabTag"]) {
            SEL sel = NSSelectorFromString(name);
            if (![item respondsToSelector:sel]) {
                continue;
            }
            id value = nil;
            @try {
                value = ((id (*)(id, SEL))objc_msgSend)(item, sel);
            } @catch (__unused NSException *exception) {
                value = nil;
            }
            if ([value isKindOfClass:[NSString class]] &&
                [value isEqualToString:tag]) {
                return YES;
            }
        }
    }
    return NO;
}

static BOOL LCReadMultiLCStatus(id target, BOOL isClass,
                                NSInteger *outStatus) {
    SEL sel = NSSelectorFromString(@"multiLCStatus");
    Method method = isClass
        ? class_getClassMethod([target class], sel)
        : class_getInstanceMethod([target class], sel);
    if (!method) {
        return NO;
    }
    const char *encoding = method_getTypeEncoding(method);
    if (!encoding || !encoding[0]) {
        return NO;
    }
    @try {
        if (encoding[0] == '@') {
            id value = ((id (*)(id, SEL))objc_msgSend)(
                target, sel);
            if (![value isKindOfClass:[NSNumber class]]) {
                return NO;
            }
            *outStatus = [(NSNumber *)value integerValue];
            return YES;
        }
        if (strchr("qilcs", encoding[0])) {
            *outStatus = ((NSInteger (*)(id, SEL))objc_msgSend)(
                target, sel);
            return YES;
        }
    } @catch (__unused NSException *exception) {
        return NO;
    }
    return NO;
}

NSInteger LCUpdaterMultiLCStatus(void) {
    Class utils = objc_getClass("LCSharedUtils");
    if (!utils) {
        return -1;
    }
    NSInteger status = -1;
    if (LCReadMultiLCStatus(utils, YES, &status)) {
        return status;
    }
    for (NSString *name in @[@"sharedInstance",
                             @"sharedUtils", @"shared"]) {
        SEL sel = NSSelectorFromString(name);
        if (![utils respondsToSelector:sel]) {
            continue;
        }
        id instance = nil;
        @try {
            instance = ((id (*)(id, SEL))objc_msgSend)(
                utils, sel);
        } @catch (__unused NSException *exception) {
            instance = nil;
        }
        if (instance &&
            LCReadMultiLCStatus(instance, NO, &status)) {
            return status;
        }
    }
    return -1;
}

BOOL LCUpdaterAtomicCopyFile(NSString *source,
                             NSString *destination) {
    if (!source.length || !destination.length) {
        return NO;
    }
    // Never copy through a symlink on either side: the
    // source must be the regular file itself, and an
    // existing destination must be a regular file (a
    // planted link at the load path is refused, not
    // silently replaced).
    struct stat sourceInfo;
    if (lstat(source.fileSystemRepresentation, &sourceInfo) != 0 ||
        !S_ISREG(sourceInfo.st_mode)) {
        return NO;
    }
    struct stat destinationInfo;
    if (lstat(destination.fileSystemRepresentation,
              &destinationInfo) == 0 &&
        !S_ISREG(destinationInfo.st_mode)) {
        return NO;
    }
    NSString *dir = destination.stringByDeletingLastPathComponent;
    NSString *temp = [dir stringByAppendingPathComponent:
        [NSString stringWithFormat:@".%@.%@.tmp",
            destination.lastPathComponent,
            NSUUID.UUID.UUIDString]];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *error = nil;
    if (![fm copyItemAtPath:source toPath:temp error:&error]) {
        return NO;
    }
    BOOL ok = NO;
    int fd = open(temp.fileSystemRepresentation,
                  O_RDWR | O_NOFOLLOW | O_CLOEXEC);
    if (fd >= 0) {
        struct stat info;
        ok = fstat(fd, &info) == 0 && S_ISREG(info.st_mode) &&
            fsync(fd) == 0;
        close(fd);
    }
    if (ok) {
        // Race re-check: a symlink/other swapped in after
        // the first lstat must not be renamed over.
        struct stat racedInfo;
        if (lstat(destination.fileSystemRepresentation,
                  &racedInfo) == 0 &&
            !S_ISREG(racedInfo.st_mode)) {
            ok = NO;
        }
    }
    if (ok) {
        ok = rename(temp.fileSystemRepresentation,
                    destination.fileSystemRepresentation) == 0;
    }
    if (ok) {
        int dirFd = open(dir.fileSystemRepresentation,
                         O_RDONLY | O_CLOEXEC);
        if (dirFd >= 0) {
            fsync(dirFd);
            close(dirFd);
        }
    } else {
        [fm removeItemAtPath:temp error:nil];
    }
    return ok;
}
