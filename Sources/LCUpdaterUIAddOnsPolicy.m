// LCAppUpdater — UIAddOns migration decisions.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIAddOnsPolicy.h"
#import <fcntl.h>
#import <sys/stat.h>
#import <unistd.h>

static NSString *LCNormalized(NSString *path) {
    return path.stringByStandardizingPath;
}

static BOOL LCPathIsUnderRoot(NSString *path, NSString *root) {
    if (!path.length || !root.length) {
        return NO;
    }
    NSString *p = LCNormalized(path);
    NSString *r = LCNormalized(root);
    return [p hasPrefix:[r stringByAppendingString:@"/"]];
}

BOOL LCUpdaterHostTabSuppressesOverlay(BOOL helperPresent,
                                       BOOL tabRegistered) {
    return helperPresent && tabRegistered;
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
                                  BOOL targetIdentical) {
    if (LCUpdaterPathIsInUIAddOns(selfPath, tweaksRoot)) {
        return LCUpdaterUIAddOnsMigrationSkipAlreadyThere;
    }
    if (!LCPathIsUnderRoot(selfPath, tweaksRoot)) {
        return LCUpdaterUIAddOnsMigrationSkipOutsideTweaks;
    }
    if (disabledCopyExists) {
        return LCUpdaterUIAddOnsMigrationSkipDisabled;
    }
    if (targetExists && targetIdentical) {
        return LCUpdaterUIAddOnsMigrationSkipIdentical;
    }
    return LCUpdaterUIAddOnsMigrationCopy;
}

BOOL LCUpdaterAtomicCopyFile(NSString *source,
                             NSString *destination) {
    if (!source.length || !destination.length) {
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
