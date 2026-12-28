// LCAppUpdater — UIAddOns migration decisions.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterUIAddOnsPolicy.h"
#import <errno.h>
#import <fcntl.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <string.h>
#import <sys/stat.h>
#import <unistd.h>

/// Durability barrier: F_FULLFSYNC where available
/// (plain fsync on Darwin may not reach the platter and
/// fails on O_RDONLY directory fds), fsync elsewhere.
static BOOL LCFsyncFd(int fd) {
#if defined(F_FULLFSYNC)
    if (fcntl(fd, F_FULLFSYNC) == 0) {
        return YES;
    }
#endif
    return fsync(fd) == 0;
}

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

/// Comparison key for a path: standardized, /private
/// spelling folded, canonically composed and lowercased.
/// The container filesystem is case- and normalization-
/// insensitive, so "uiaddons" and "UIAddOns" (or NFC/NFD
/// spellings) are one directory; exact string equality read
/// a differently-spelled copy as a different location.
static NSString *LCPathKey(NSString *path) {
    return [[LCNormalized(path)
        precomposedStringWithCanonicalMapping] lowercaseString]
        ?: @"";
}

static BOOL LCPathIsUnderRoot(NSString *path, NSString *root) {
    if (!path.length || !root.length) {
        return NO;
    }
    NSString *p = LCPathKey(path);
    NSString *r = LCPathKey(root);
    return [p hasPrefix:[r stringByAppendingString:@"/"]];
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
    // global/ too: a copy there (host Tweaks page import
    // or a manual move) injects into host + every guest
    // on new LC, and must still read as self so checks /
    // badge never count the plugin twice.
    return [lower isEqualToString:@"lcappupdater.dylib"] ||
        [lower isEqualToString:
            @"uiaddons/lcappupdater.dylib"] ||
        [lower isEqualToString:
            @"global/lcappupdater.dylib"];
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
    NSString *dir = LCPathKey(
        path.stringByDeletingLastPathComponent);
    NSString *addOns = LCPathKey([tweaksRoot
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
        ![destination.lastPathComponent.lowercaseString
            isEqualToString:@"lcappupdater.dylib"]) {
        return nil;
    }
    // Contract check: tweaksRoot must actually be a Tweaks
    // root. Deriving it from the destination's parent (the
    // self-update caller) turned a global/ or ordinary-
    // folder destination into its own "root" and mirrored
    // into a nested fake UIAddOns that reported success
    // while the real copy stayed stale. Every real root
    // ends in "Tweaks" (Documents/Tweaks,
    // LiveContainer/Tweaks); anything else is a derivation
    // bug and gets no sibling rather than a fake one. One
    // recovery is unambiguous: a lowercase "uiaddons"
    // parent under a Tweaks root (the caller's exact-case
    // UIAddOns check missed it) — the real root is its
    // parent and the sibling is the root copy.
    if (![tweaksRoot.lastPathComponent.lowercaseString
            isEqualToString:@"tweaks"]) {
        NSString *parent = tweaksRoot
            .stringByDeletingLastPathComponent;
        if ([tweaksRoot.lastPathComponent.lowercaseString
                isEqualToString:@"uiaddons"] &&
            [parent.lastPathComponent.lowercaseString
                isEqualToString:@"tweaks"] &&
            [LCPathKey(destination
                .stringByDeletingLastPathComponent)
                isEqualToString:LCPathKey(tweaksRoot)]) {
            return [parent stringByAppendingPathComponent:
                @"LCAppUpdater.dylib"];
        }
        return nil;
    }
    if (LCUpdaterPathIsInUIAddOns(destination, tweaksRoot)) {
        return [tweaksRoot stringByAppendingPathComponent:
            @"LCAppUpdater.dylib"];
    }
    NSString *dir = LCPathKey(
        destination.stringByDeletingLastPathComponent);
    if ([dir isEqualToString:LCPathKey(tweaksRoot)]) {
        return LCUpdaterUIAddOnsTargetPath(tweaksRoot);
    }
    // global/ and ordinary folders have no sibling: a
    // global copy already loads in host + guests, and
    // creating a UIAddOns mirror would double-load the
    // host; a per-app copy is not ours to broaden.
    return nil;
}

LCUpdaterUIAddOnsMigrationAction
LCUpdaterUIAddOnsMigrationDecisionWithGlobalCopy(
                                  NSString *selfPath,
                                  NSString *tweaksRoot,
                                  BOOL disabledCopyExists,
                                  BOOL targetExists,
                                  BOOL targetIdentical,
                                  BOOL tombstoneExists,
                                  BOOL targetIsSymlink,
                                  BOOL targetNewer,
                                  BOOL globalCopyExists) {
    if (LCUpdaterPathIsInUIAddOns(selfPath, tweaksRoot)) {
        return LCUpdaterUIAddOnsMigrationSkipAlreadyThere;
    }
    if (!LCPathIsUnderRoot(selfPath, tweaksRoot)) {
        return LCUpdaterUIAddOnsMigrationSkipOutsideTweaks;
    }
    // Only the legacy root copy migrates. A copy loaded
    // from global/ already injects into host + guests;
    // copying it into UIAddOns without removing it loads
    // the plugin twice in the host. A per-app-folder copy
    // must not be broadened into a host plugin either.
    if (![LCPathKey(selfPath.stringByDeletingLastPathComponent)
            isEqualToString:LCPathKey(tweaksRoot)]) {
        return LCUpdaterUIAddOnsMigrationSkipNotLegacyRoot;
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
    if (globalCopyExists && !targetExists) {
        // Creating UIAddOns beside an existing global/ copy
        // makes three copies and double-loads the host
        // (global injects there, UIAddOns loads there).
        // Updating an existing UIAddOns copy creates
        // nothing, so that path above still copies.
        return LCUpdaterUIAddOnsMigrationSkipGlobalCopyExists;
    }
    return LCUpdaterUIAddOnsMigrationCopy;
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
    return LCUpdaterUIAddOnsMigrationDecisionWithGlobalCopy(
        selfPath, tweaksRoot, disabledCopyExists, targetExists,
        targetIdentical, tombstoneExists, targetIsSymlink,
        targetNewer, NO);
}

NSString *LCUpdaterUIAddOnsTombstonePath(NSString *tweaksRoot) {
    if (!tweaksRoot.length) {
        return nil;
    }
    return [[tweaksRoot stringByAppendingPathComponent:@"UIAddOns"]
        stringByAppendingPathComponent:@".lcappupdater-removed"];
}

/// Opens the UIAddOns directory itself, refusing a symlink:
/// every tombstone/copy operation below pins this fd, so a
/// planted link at <root>/UIAddOns can never redirect a
/// write outside the Tweaks root (checking only the target
/// file's lstat missed the directory component). Creates
/// the directory when `create` is set, then re-opens with
/// O_NOFOLLOW so a link swapped in during creation is
/// still refused. Returns an owned fd or -1.
static int LCOpenUIAddOnsDirectory(NSString *tweaksRoot,
                                   BOOL create) {
    if (!tweaksRoot.length) {
        return -1;
    }
    NSString *dir = [tweaksRoot
        stringByAppendingPathComponent:@"UIAddOns"];
    int fd = open(dir.fileSystemRepresentation,
                  O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd >= 0 || !create) {
        return fd;
    }
    if (errno != ENOENT) {
        return -1; // symlink / non-directory / unreadable
    }
    if (![[NSFileManager defaultManager]
            createDirectoryAtPath:dir
      withIntermediateDirectories:YES
                       attributes:nil
                            error:nil]) {
        return -1;
    }
    return open(dir.fileSystemRepresentation,
                O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
}

BOOL LCUpdaterUIAddOnsTombstoneExists(NSString *tweaksRoot) {
    int dirFd = LCOpenUIAddOnsDirectory(tweaksRoot, NO);
    if (dirFd < 0) {
        return NO;
    }
    struct stat info;
    BOOL exists = fstatat(dirFd, ".lcappupdater-removed",
                          &info, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(info.st_mode);
    close(dirFd);
    return exists;
}

BOOL LCUpdaterUIAddOnsWriteTombstone(NSString *tweaksRoot) {
    int dirFd = LCOpenUIAddOnsDirectory(tweaksRoot, YES);
    if (dirFd < 0) {
        return NO;
    }
    // O_NOFOLLOW: a planted symlink at the marker path is
    // refused, never written through.
    int fd = openat(dirFd, ".lcappupdater-removed",
                    O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW |
                        O_CLOEXEC,
                    0644);
    if (fd < 0) {
        close(dirFd);
        return NO;
    }
    NSString *body = [NSString stringWithFormat:@"%@\n",
        [NSDate date]];
    const char *bytes = body.UTF8String;
    size_t length = strlen(bytes);
    size_t written = 0;
    BOOL ok = YES;
    while (written < length) {
        ssize_t count = write(fd, bytes + written,
                              length - written);
        if (count <= 0) {
            ok = NO;
            break;
        }
        written += (size_t)count;
    }
    if (ok) {
        ok = LCFsyncFd(fd);
    }
    if (close(fd) != 0) {
        ok = NO;
    }
    if (ok) {
        // Directory-entry durability is part of the marker:
        // a power loss that drops the entry resurrects the
        // copy the user deleted, so report it, not success.
        ok = LCFsyncFd(dirFd);
    }
    close(dirFd);
    return ok;
}

BOOL LCUpdaterUIAddOnsClearTombstone(NSString *tweaksRoot) {
    if (!tweaksRoot.length) {
        return NO;
    }
    int dirFd = LCOpenUIAddOnsDirectory(tweaksRoot, NO);
    if (dirFd < 0) {
        // No UIAddOns directory: no marker to clear. A
        // symlinked directory is different — report failure
        // rather than unlink through it or claim success.
        NSString *dir = [tweaksRoot
            stringByAppendingPathComponent:@"UIAddOns"];
        struct stat info;
        return lstat(dir.fileSystemRepresentation, &info) != 0 &&
            errno == ENOENT;
    }
    // unlinkat removes the entry itself, symlink or not,
    // inside the pinned real directory.
    BOOL ok = unlinkat(dirFd, ".lcappupdater-removed", 0) == 0 ||
        errno == ENOENT;
    if (ok) {
        ok = LCFsyncFd(dirFd);
    }
    close(dirFd);
    return ok;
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
    NSString *dir = destination.stringByDeletingLastPathComponent;
    if (!dir.length) {
        dir = @".";
    }
    NSString *leaf = destination.lastPathComponent;
    if (!leaf.length ||
        [leaf isEqualToString:@"."] ||
        [leaf isEqualToString:@".."]) {
        return NO;
    }
    // Pin the destination directory by fd with O_NOFOLLOW:
    // a symlinked destination directory (e.g. a planted
    // UIAddOns link) must never receive the copy outside
    // the Tweaks root, and a directory swapped after the
    // check cannot redirect the temp/rename either.
    int dirFd = open(dir.fileSystemRepresentation,
                     O_RDONLY | O_DIRECTORY | O_NOFOLLOW |
                         O_CLOEXEC);
    if (dirFd < 0) {
        return NO;
    }
    // Never copy through a symlink on either side: the
    // source must be the regular file itself, and an
    // existing destination must be a regular file (a
    // planted link at the load path is refused, not
    // silently replaced).
    int sourceFd = open(source.fileSystemRepresentation,
                        O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    struct stat sourceInfo;
    if (sourceFd < 0 ||
        fstat(sourceFd, &sourceInfo) != 0 ||
        !S_ISREG(sourceInfo.st_mode)) {
        if (sourceFd >= 0) {
            close(sourceFd);
        }
        close(dirFd);
        return NO;
    }
    struct stat destinationInfo;
    if (fstatat(dirFd, leaf.fileSystemRepresentation,
                &destinationInfo, AT_SYMLINK_NOFOLLOW) == 0 &&
        !S_ISREG(destinationInfo.st_mode)) {
        close(sourceFd);
        close(dirFd);
        return NO;
    }
    // m12: leaf + UUID + ".tmp" can exceed NAME_MAX for a
    // long leaf, failing every copy. Truncate the leaf
    // prefix (UTF-8 bytes, on a character boundary) so
    // the temp name always fits; the UUID keeps it unique.
    NSString *tempLeaf = leaf;
    while ([[NSString stringWithFormat:@".%@.%@.tmp", tempLeaf,
                                       NSUUID.UUID.UUIDString]
               lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >
               255 &&
           tempLeaf.length > 1) {
        // Cut on a composed-character boundary: a raw
        // UTF-16 cut can split a surrogate pair and make
        // the temp name unencodable.
        NSUInteger cut = [tempLeaf
            rangeOfComposedCharacterSequenceAtIndex:
                tempLeaf.length - 1].location;
        if (cut == 0) {
            break;
        }
        tempLeaf = [tempLeaf substringToIndex:cut];
    }
    NSString *temp = [NSString stringWithFormat:@".%@.%@.tmp",
        tempLeaf, NSUUID.UUID.UUIDString];
    int tempFd = openat(dirFd, temp.fileSystemRepresentation,
                        O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW |
                            O_CLOEXEC,
                        0644);
    if (tempFd < 0) {
        close(sourceFd);
        close(dirFd);
        return NO;
    }
    BOOL ok = YES;
    unsigned long long copiedBytes = 0;
    unsigned char buffer[65536];
    for (;;) {
        ssize_t readCount = read(sourceFd, buffer, sizeof(buffer));
        if (readCount < 0) {
            if (errno == EINTR) {
                continue;
            }
            ok = NO;
            break;
        }
        if (readCount == 0) {
            break;
        }
        copiedBytes += (unsigned long long)readCount;
        size_t offset = 0;
        while (offset < (size_t)readCount) {
            ssize_t writeCount = write(
                tempFd, buffer + offset,
                (size_t)readCount - offset);
            if (writeCount < 0) {
                if (errno == EINTR) {
                    continue;
                }
                ok = NO;
                break;
            }
            if (writeCount == 0) {
                ok = NO;
                break;
            }
            offset += (size_t)writeCount;
        }
        if (!ok) {
            break;
        }
    }
    if (ok && copiedBytes !=
                  (unsigned long long)sourceInfo.st_size) {
        // m12: source shrank/grew mid-copy (or the copy
        // was truncated): never publish a byte count the
        // source stat did not promise.
        ok = NO;
    }
    if (ok) {
        struct stat tempInfo;
        ok = fstat(tempFd, &tempInfo) == 0 &&
            tempInfo.st_size == sourceInfo.st_size;
    }
    if (ok) {
        // Preserve the source mode (executable bit on a
        // dylib copy) before the rename publishes it.
        fchmod(tempFd, (mode_t)(sourceInfo.st_mode & 0777));
        ok = LCFsyncFd(tempFd);
    }
    if (close(tempFd) != 0) {
        ok = NO;
    }
    close(sourceFd);
    if (ok) {
        // Race re-check: a symlink/other swapped in after
        // the first check must not be renamed over.
        struct stat racedInfo;
        if (fstatat(dirFd, leaf.fileSystemRepresentation,
                    &racedInfo, AT_SYMLINK_NOFOLLOW) == 0 &&
            !S_ISREG(racedInfo.st_mode)) {
            ok = NO;
        }
    }
    if (ok) {
        ok = renameat(dirFd, temp.fileSystemRepresentation,
                      dirFd, leaf.fileSystemRepresentation) == 0;
    }
    if (ok) {
        // The rename is only durable once the directory is:
        // reporting success without it lets a power loss
        // roll the destination back to the stale copy.
        ok = LCFsyncFd(dirFd);
    } else {
        unlinkat(dirFd, temp.fileSystemRepresentation, 0);
    }
    close(dirFd);
    return ok;
}
