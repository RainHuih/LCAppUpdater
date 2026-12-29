// LCAppUpdater — pure archive retention, install-handoff and deletion policy.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterVersionOrder.h"
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/param.h>
#import <sys/stat.h>
#import <unistd.h>

static const NSUInteger LCUpdaterDefaultAppArchiveKeepCount = 2;

/// Bundle IDs store/compare trimmed (padded IDs are the same app).
static NSString *LCUpdaterTrimmedBundleID(NSString *bundleIdentifier) {
    if (![bundleIdentifier isKindOfClass:[NSString class]]) {
        return nil;
    }
    return [bundleIdentifier stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

BOOL LCUpdaterConfigNumberIsValid(id stored) {
    if (![stored isKindOfClass:[NSNumber class]]) {
        return NO;
    }
    if (CFGetTypeID((__bridge CFTypeRef)stored) == CFBooleanGetTypeID()) {
        return NO;
    }
    return isfinite([(NSNumber *)stored doubleValue]);
}

NSNumber *LCUpdaterConfigNormalizedBool(id value) {
    if (![value isKindOfClass:[NSNumber class]]) {
        return nil;
    }
    if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) {
        return @([(NSNumber *)value boolValue]);
    }
    double number = [(NSNumber *)value doubleValue];
    if (number == 0.0) {
        return @NO;
    }
    if (number == 1.0) {
        return @YES;
    }
    return nil;
}

BOOL LCUpdaterPersistedBoolIsTrue(id value) {
    return [value isKindOfClass:[NSNumber class]] &&
        CFGetTypeID((__bridge CFTypeRef)value) ==
            CFBooleanGetTypeID() &&
        [(NSNumber *)value boolValue];
}

static BOOL LCUpdaterConfigCollectionExceedsCaps(
    id value, NSUInteger depth, NSUInteger *total) {
    NSUInteger count = 0;
    NSArray *children = nil;
    if ([value isKindOfClass:[NSDictionary class]]) {
        count = [(NSDictionary *)value count];
        children = [(NSDictionary *)value allValues];
    } else if ([value isKindOfClass:[NSArray class]]) {
        count = [(NSArray *)value count];
        children = (NSArray *)value;
    } else {
        return NO;
    }
    if (count > 2000) {
        return YES;
    }
    *total += count;
    if (*total > 20000) {
        return YES;
    }
    if (depth >= 6) {
        // Deeper nesting than any whitelisted shape: the
        // byte cap already bounds it, and the sanitizers
        // drop unknown structure; do not recurse forever
        // on a crafted document.
        return NO;
    }
    for (id child in children) {
        if (LCUpdaterConfigCollectionExceedsCaps(
                child, depth + 1, total)) {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterConfigBackupExceedsCaps(
    NSUInteger byteCount, NSDictionary *preferences) {
    if (byteCount > 16 * 1024 * 1024) {
        return YES;
    }
    if (![preferences isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    NSUInteger total = 0;
    return LCUpdaterConfigCollectionExceedsCaps(
        preferences, 0, &total);
}

NSUInteger LCUpdaterNormalizeAppArchiveKeepCount(id stored) {
    if (!LCUpdaterConfigNumberIsValid(stored)) {
        return LCUpdaterDefaultAppArchiveKeepCount;
    }
    double value = [(NSNumber *)stored doubleValue];
    if (value < 0.0 || value > 3.0 || value != floor(value)) {
        return LCUpdaterDefaultAppArchiveKeepCount;
    }
    return (NSUInteger)value;
}

static BOOL LCUpdaterArchiveNameIsHex(NSString *text) {
    if (text.length == 0) {
        return NO;
    }
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        BOOL hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
            (c >= 'A' && c <= 'F');
        if (!hex) {
            return NO;
        }
    }
    return YES;
}

static BOOL LCUpdaterArchiveNameIsDigit(unichar c) {
    return c >= '0' && c <= '9';
}

static BOOL LCUpdaterArchiveSegmentStartsVersionLike(NSString *segment) {
    if (segment.length == 0) {
        return NO;
    }
    unichar first = [segment characterAtIndex:0];
    if (LCUpdaterArchiveNameIsDigit(first)) {
        return YES;
    }
    return (first == 'v' || first == 'V') && segment.length > 1 &&
        LCUpdaterArchiveNameIsDigit([segment characterAtIndex:1]);
}

static BOOL LCUpdaterArchiveSegmentIsDottedVersionCore(NSString *segment) {
    if (!LCUpdaterArchiveSegmentStartsVersionLike(segment)) {
        return NO;
    }
    NSRange dot = [segment rangeOfString:@"."];
    if (dot.location == NSNotFound || dot.location == 0 ||
        dot.location + 1 >= segment.length) {
        return NO;
    }
    NSUInteger start = ([segment characterAtIndex:0] == 'v' ||
                        [segment characterAtIndex:0] == 'V') ? 1 : 0;
    for (NSUInteger i = start; i < dot.location; i++) {
        if (!LCUpdaterArchiveNameIsDigit([segment characterAtIndex:i])) {
            return NO;
        }
    }
    return YES;
}

static BOOL LCUpdaterArchiveSegmentIsPureAlpha(NSString *segment) {
    if (segment.length == 0) {
        return NO;
    }
    for (NSUInteger i = 0; i < segment.length; i++) {
        unichar c = [segment characterAtIndex:i];
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))) {
            return NO;
        }
    }
    return YES;
}

static BOOL LCUpdaterArchiveSegmentIsKnownVersionWord(NSString *segment) {
    NSString *word = segment.lowercaseString;
    return [word isEqualToString:@"alpha"] || [word isEqualToString:@"beta"] ||
        [word isEqualToString:@"rc"] || [word isEqualToString:@"preview"] ||
        [word isEqualToString:@"dev"] || [word isEqualToString:@"build"] ||
        [word isEqualToString:@"final"] || [word isEqualToString:@"stable"] ||
        [word isEqualToString:@"release"];
}

/// Origin slot names sanitize both app and version with underscores, so
/// without the index there is no unambiguous split. Score every candidate
/// instead of taking the rightmost digit-led suffix: a dotted version core
/// (`2.0_123`, `1.0_deadbeef`) must win over treating its last numeric or
/// hex-like segment as the whole version, while underscores that are part
/// of the app name (`My_App_1.2.3`) still stay with the app. Ties prefer
/// the later split, preserving more of the app name.
static NSInteger LCUpdaterArchiveOriginSplitScore(NSString *appName,
                                                  NSString *version) {
    NSArray<NSString *> *versionSegments =
        [version componentsSeparatedByString:@"_"];
    NSInteger score = 0;
    if (LCUpdaterArchiveSegmentStartsVersionLike(versionSegments.firstObject)) {
        score += 100;
    }
    if (LCUpdaterArchiveSegmentIsDottedVersionCore(versionSegments.firstObject)) {
        score += 50;
    }
    BOOL allLaterSegmentsDigitLed = versionSegments.count > 1;
    for (NSUInteger i = 1; i < versionSegments.count; i++) {
        NSString *segment = versionSegments[i];
        if (segment.length && LCUpdaterArchiveNameIsDigit([segment characterAtIndex:0])) {
            score += 5;
        } else {
            allLaterSegmentsDigitLed = NO;
            if (LCUpdaterArchiveSegmentIsPureAlpha(segment) &&
                !LCUpdaterArchiveSegmentIsKnownVersionWord(segment)) {
                score -= 10;
            }
        }
    }
    if (allLaterSegmentsDigitLed) {
        score += 20;
    }
    NSString *lastAppSegment = [appName componentsSeparatedByString:@"_"].lastObject;
    if (LCUpdaterArchiveSegmentIsDottedVersionCore(lastAppSegment)) {
        // `App_2.0` is much more likely to be app `App` plus version core
        // `2.0` than an app name ending in a dotted version.
        score -= 30;
    }
    return score;
}

void LCUpdaterParseArchiveFileName(NSString *fileName,
                                   NSString **outAppName,
                                   NSString **outVersion) {
    NSString *base = [fileName isKindOfClass:[NSString class]]
        ? [fileName stringByDeletingPathExtension] : @"";
    NSString *appName = base;
    NSString *version = @"";
    if ([base hasPrefix:@"origin_"]) {
        NSString *rest = [base substringFromIndex:@"origin_".length];
        NSRange digestSeparator = [rest rangeOfString:@"_" options:NSBackwardsSearch];
        if (digestSeparator.location != NSNotFound) {
            NSString *digest = [rest substringFromIndex:digestSeparator.location + 1];
            if (digest.length == 32 && LCUpdaterArchiveNameIsHex(digest)) {
                NSString *appAndVersion = [rest substringToIndex:digestSeparator.location];
                // App and version are both sanitized with underscores, so
                // the split is inherently ambiguous. Score every candidate
                // (see LCUpdaterArchiveOriginSplitScore): the rightmost
                // digit-led suffix alone would turn version `2.0_123` into
                // app `App_2.0` + version `123`. Either way the digest is
                // stripped and grouping stays stable.
                NSUInteger split = NSNotFound;
                NSInteger bestScore = NSIntegerMin;
                for (NSUInteger i = 1; i + 1 < appAndVersion.length; i++) {
                    if ([appAndVersion characterAtIndex:i] != '_') {
                        continue;
                    }
                    NSString *candidateApp = [appAndVersion substringToIndex:i];
                    NSString *candidateVersion =
                        [appAndVersion substringFromIndex:i + 1];
                    NSInteger score = LCUpdaterArchiveOriginSplitScore(candidateApp,
                                                                       candidateVersion);
                    if (split == NSNotFound || score >= bestScore) {
                        split = i;
                        bestScore = score;
                    }
                }
                if (split != NSNotFound && split > 0 &&
                    split + 1 < appAndVersion.length) {
                    appName = [appAndVersion substringToIndex:split];
                    version = [appAndVersion substringFromIndex:split + 1];
                } else {
                    appName = appAndVersion;
                    version = @"";
                }
                if (outAppName) { *outAppName = appName; }
                if (outVersion) { *outVersion = version; }
                return;
            }
        }
    }
    NSUInteger len = base.length;
    for (NSUInteger i = 0; i + 10 <= len; i++) {
        if ([base characterAtIndex:i] != '_' || [base characterAtIndex:i + 9] != '_') {
            continue;
        }
        NSString *hash = [base substringWithRange:NSMakeRange(i + 1, 8)];
        if (LCUpdaterArchiveNameIsHex(hash)) {
            appName = [base substringToIndex:i];
            version = [base substringFromIndex:i + 10];
            if (outAppName) { *outAppName = appName; }
            if (outVersion) { *outVersion = version; }
            return;
        }
    }
    NSRange unknown = [base rangeOfString:@"_unknown_"];
    if (unknown.location != NSNotFound) {
        appName = [base substringToIndex:unknown.location];
        version = [base substringFromIndex:NSMaxRange(unknown)];
        if (outAppName) { *outAppName = appName; }
        if (outVersion) { *outVersion = version; }
        return;
    }
    NSRange underscore = [base rangeOfString:@"_" options:NSBackwardsSearch];
    if (underscore.location != NSNotFound && underscore.location > 0) {
        appName = [base substringToIndex:underscore.location];
        version = [base substringFromIndex:underscore.location + 1];
    }
    if (outAppName) { *outAppName = appName; }
    if (outVersion) { *outVersion = version; }
}

static BOOL LCUpdaterPathComponentIsSafe(NSString *component) {
    if (![component isKindOfClass:[NSString class]] || component.length == 0 ||
        [component isEqualToString:@"."] || [component isEqualToString:@".."] ||
        [component rangeOfString:@"/"].location != NSNotFound) {
        return NO;
    }
    for (NSUInteger i = 0; i < component.length; i++) {
        if ([component characterAtIndex:i] == 0) {
            return NO;
        }
    }
    const char *name = component.fileSystemRepresentation;
    return name && name[0] != '\0' && strlen(name) <= NAME_MAX;
}

static NSString *LCUpdaterRelativeDescendantPath(NSString *standardPath, NSString *base) {
    if (base.length == 0) {
        return nil;
    }
    if ([base isEqualToString:@"/"]) {
        if (standardPath.length <= 1 || [standardPath characterAtIndex:0] != '/') {
            return nil;
        }
        return [standardPath substringFromIndex:1];
    }
    if (![standardPath hasPrefix:base] || standardPath.length <= base.length + 1 ||
        [standardPath characterAtIndex:base.length] != '/') {
        return nil;
    }
    return [standardPath substringFromIndex:base.length + 1];
}

static BOOL LCUpdaterFDPathIsWithinRoot(int fd, const char *canonicalRoot) {
    char resolved[MAXPATHLEN];
    if (fd < 0 || !canonicalRoot || !canonicalRoot[0] ||
        fcntl(fd, F_GETPATH, resolved) != 0) {
        return NO;
    }
    size_t rootLength = strlen(canonicalRoot);
    if (strcmp(resolved, canonicalRoot) == 0) {
        return YES;
    }
    if (strncmp(resolved, canonicalRoot, rootLength) != 0) {
        return NO;
    }
    return canonicalRoot[rootLength - 1] == '/' || resolved[rootLength] == '/';
}

static void LCUpdaterSetPOSIXError(NSError * _Nullable * _Nullable error, int code) {
    if (error) {
        *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                     code:code > 0 ? code : EPERM
                                 userInfo:nil];
    }
}

/// Opens the parent directory of a strict descendant of rootDirectory without
/// following any symlink below the canonical root. On success returns an owned
/// directory fd and the validated final component. On failure returns -1 and
/// leaves errno set to the POSIX reason.
static int LCUpdaterOpenContainedParent(NSString *path,
                                        NSString *rootDirectory,
                                        BOOL requireRegularFinal,
                                        NSString **outLeaf,
                                        struct stat *outLeafStat) {
    if (![path isKindOfClass:[NSString class]] || path.length == 0 ||
        ![rootDirectory isKindOfClass:[NSString class]] || rootDirectory.length == 0) {
        errno = EINVAL;
        return -1;
    }
    NSString *standardPath = path.stringByStandardizingPath;
    NSString *standardRoot = rootDirectory.stringByStandardizingPath;
    if (![standardPath isAbsolutePath] || ![standardRoot isAbsolutePath]) {
        errno = EINVAL;
        return -1;
    }

    const char *rootFileSystemPath = rootDirectory.fileSystemRepresentation;
    char canonicalRoot[PATH_MAX];
    if (!rootFileSystemPath || !rootFileSystemPath[0] ||
        !realpath(rootFileSystemPath, canonicalRoot)) {
        if (errno == 0) {
            errno = ENOENT;
        }
        return -1;
    }
    struct stat rootStat;
    if (lstat(canonicalRoot, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) {
        errno = ENOTDIR;
        return -1;
    }

    NSString *relative = LCUpdaterRelativeDescendantPath(standardPath, standardRoot);
    if (!relative.length) {
        NSString *canonicalString = [NSString stringWithUTF8String:canonicalRoot];
        NSString *standardCanonical = canonicalString.stringByStandardizingPath;
        relative = LCUpdaterRelativeDescendantPath(standardPath, standardCanonical);
    }
    if (!relative.length) {
        errno = EPERM;
        return -1;
    }
    NSArray<NSString *> *components = [relative componentsSeparatedByString:@"/"];
    if (components.count == 0) {
        errno = EINVAL;
        return -1;
    }
    for (NSString *component in components) {
        if (!LCUpdaterPathComponentIsSafe(component)) {
            errno = EINVAL;
            return -1;
        }
    }

    int rootFd = open(canonicalRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rootFd < 0) {
        return -1;
    }
    if (!LCUpdaterFDPathIsWithinRoot(rootFd, canonicalRoot)) {
        close(rootFd);
        errno = EPERM;
        return -1;
    }

    int parentFd = rootFd;
    BOOL ownsParent = NO;
    for (NSUInteger i = 0; i + 1 < components.count; i++) {
        const char *component = components[i].fileSystemRepresentation;
        int nextFd = openat(parentFd, component,
                            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (nextFd < 0) {
            int saved = errno;
            if (ownsParent) {
                close(parentFd);
            } else {
                close(rootFd);
            }
            errno = saved;
            return -1;
        }
        if (!LCUpdaterFDPathIsWithinRoot(nextFd, canonicalRoot)) {
            close(nextFd);
            if (ownsParent) {
                close(parentFd);
            } else {
                close(rootFd);
            }
            errno = EPERM;
            return -1;
        }
        if (ownsParent) {
            close(parentFd);
        } else {
            close(rootFd);
        }
        parentFd = nextFd;
        ownsParent = YES;
    }

    NSString *leaf = components.lastObject;
    struct stat leafStat;
    memset(&leafStat, 0, sizeof(leafStat));
    if (fstatat(parentFd, leaf.fileSystemRepresentation, &leafStat, AT_SYMLINK_NOFOLLOW) != 0) {
        int saved = errno;
        close(parentFd);
        errno = saved;
        return -1;
    }
    if (S_ISLNK(leafStat.st_mode)) {
        close(parentFd);
        errno = ELOOP;
        return -1;
    }
    if (requireRegularFinal && !S_ISREG(leafStat.st_mode)) {
        close(parentFd);
        errno = EINVAL;
        return -1;
    }
    if (outLeaf) {
        *outLeaf = [leaf copy];
    }
    if (outLeafStat) {
        *outLeafStat = leafStat;
    }
    return parentFd;
}

BOOL LCUpdaterPathIsContainedInDirectoryWithError(
        NSString *path, NSString *rootDirectory,
        BOOL requireRegularFile, NSError **error) {
    if (error) {
        *error = nil;
    }
    NSString *leaf = nil;
    struct stat leafStat;
    memset(&leafStat, 0, sizeof(leafStat));
    int parentFd = LCUpdaterOpenContainedParent(path, rootDirectory,
                                                requireRegularFile,
                                                &leaf, &leafStat);
    if (parentFd < 0) {
        LCUpdaterSetPOSIXError(error, errno);
        return NO;
    }
    close(parentFd);
    return YES;
}

BOOL LCUpdaterPathIsContainedInDirectory(NSString *path,
                                         NSString *rootDirectory,
                                         BOOL requireRegularFile) {
    return LCUpdaterPathIsContainedInDirectoryWithError(
        path, rootDirectory, requireRegularFile, nil);
}

NSString *LCUpdaterArchivePathIdentityKey(NSString *path) {
    return [path isKindOfClass:[NSString class]] && path.length
        ? path.stringByStandardizingPath
              .precomposedStringWithCanonicalMapping
              .lowercaseString
        : @"";
}

NSString *LCUpdaterResolveContainedPathForIdentityKey(
        NSString *identityKey, NSString *rootDirectory) {
    if (![identityKey isKindOfClass:[NSString class]] ||
        ![rootDirectory isKindOfClass:[NSString class]] ||
        !identityKey.length || !rootDirectory.length) {
        return nil;
    }
    NSString *key = LCUpdaterArchivePathIdentityKey(identityKey);
    NSString *rootKey = LCUpdaterArchivePathIdentityKey(rootDirectory);
    NSString *prefix = [rootKey stringByAppendingString:@"/"];
    if (![key hasPrefix:prefix]) {
        return nil;
    }
    NSString *relative = [key substringFromIndex:prefix.length];
    NSArray<NSString *> *components =
        [relative componentsSeparatedByString:@"/"];
    if (!components.count) {
        return nil;
    }
    // Walk the listing component by component: the key's
    // spelling is folded, so only the directory itself can
    // say how the entry is actually spelled. A component
    // with no folded match means the named file is not
    // there (missing, or never under this root).
    NSString *current = rootDirectory.stringByStandardizingPath;
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *component in components) {
        if (!LCUpdaterPathComponentIsSafe(component)) {
            return nil;
        }
        NSString *match = nil;
        for (NSString *name in
             [fm contentsOfDirectoryAtPath:current error:nil] ?: @[]) {
            if ([LCUpdaterArchivePathIdentityKey(name)
                    isEqualToString:component]) {
                match = name;
                break;
            }
        }
        if (!match) {
            return nil;
        }
        current = [current stringByAppendingPathComponent:match];
    }
    return LCUpdaterPathIsContainedInDirectory(
               current, rootDirectory, YES)
        ? current : nil;
}

/// Park a quarantined file under a visible recovered name
/// instead of leaving it hidden (route-A part2 m2): the
/// file was never authorized for deletion (a swap put it at
/// the leaf), or its delete was interrupted, so the sweep
/// must not destroy it after a grace period. The recovered
/// name keeps the original leaf recognizable, carries no
/// .ipa suffix (never re-enters the archive scan/prune),
/// and is renamed exclusively — never overwriting.
static BOOL LCUpdaterParkQuarantineRecovered(int parentFd,
                                             NSString *quarantine,
                                             NSString *leaf) {
    // A leaf near the 255-byte name limit plus the
    // ".lc-recovered-<UUID>" suffix (50 bytes) overflowed
    // ENAMETOOLONG, leaving the file hidden and every
    // sweep retrying the same failing rename. Truncate
    // the recognizable prefix (whole composed sequences)
    // so the recovered name always fits.
    NSString *prefix = leaf.length ? leaf : @"LCAppUpdater";
    while (prefix.length &&
           [prefix lengthOfBytesUsingEncoding:
               NSUTF8StringEncoding] > 200) {
        NSRange last = [prefix
            rangeOfComposedCharacterSequenceAtIndex:
                prefix.length - 1];
        prefix = [prefix substringToIndex:last.location];
    }
    if (!prefix.length) {
        prefix = @"LCAppUpdater";
    }
    for (int attempt = 0; attempt < 8; attempt++) {
        NSString *recovered = [NSString stringWithFormat:
            @"%@.lc-recovered-%@", prefix,
            NSUUID.UUID.UUIDString];
        if (renameatx_np(parentFd,
                         quarantine.fileSystemRepresentation,
                         parentFd,
                         recovered.fileSystemRepresentation,
                         RENAME_EXCL) == 0) {
            return YES;
        }
        if (errno != EEXIST) {
            return NO;
        }
    }
    return NO;
}

/// Delete-by-name race fix: verifying the leaf with
/// fstatat and then unlinkat(leaf) deletes whatever a swap
/// put at that name in between. Instead rename the leaf to
/// an unpredictable quarantine name in the same directory
/// (RENAME_EXCL: never overwrites), verify the quarantined
/// entry is the exact inode (and fingerprint, when given)
/// that was authorized, and only then unlink it. A mismatch
/// renames back (exclusively; if the leaf name was recreated
/// meanwhile the quarantined file is left in place rather
/// than deleted or overwriting the new entry).
static BOOL LCUpdaterQuarantineDeleteContained(
    int parentFd, NSString *leaf, dev_t expectedDev,
    ino_t expectedInode, BOOL checkFingerprint,
    int64_t expectedSize, int64_t expectedMtimeSec,
    int64_t expectedMtimeNsec, NSError **error) {
    for (int attempt = 0; attempt < 8; attempt++) {
        NSString *quarantine = [NSString stringWithFormat:
            @".lc-delete-%@", NSUUID.UUID.UUIDString];
        if (renameatx_np(parentFd, leaf.fileSystemRepresentation,
                         parentFd,
                         quarantine.fileSystemRepresentation,
                         RENAME_EXCL) != 0) {
            if (errno == EEXIST) {
                continue;
            }
            LCUpdaterSetPOSIXError(error, errno);
            return NO;
        }
        struct stat quarantined;
        memset(&quarantined, 0, sizeof(quarantined));
        BOOL matches =
            fstatat(parentFd, quarantine.fileSystemRepresentation,
                    &quarantined, AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISREG(quarantined.st_mode) &&
            quarantined.st_dev == expectedDev &&
            quarantined.st_ino == expectedInode &&
            (!checkFingerprint ||
             ((int64_t)quarantined.st_size == expectedSize &&
              (int64_t)quarantined.st_mtimespec.tv_sec ==
                  expectedMtimeSec &&
              (int64_t)quarantined.st_mtimespec.tv_nsec ==
                  expectedMtimeNsec));
        if (!matches) {
            // Not the authorized file: put it back under its
            // name if that name is still free; if the leaf was
            // recreated meanwhile, park it under a visible
            // recovered name — leaving it hidden let the
            // orphan sweep delete a never-authorized file.
            if (renameatx_np(parentFd,
                             quarantine.fileSystemRepresentation,
                             parentFd,
                             leaf.fileSystemRepresentation,
                             RENAME_EXCL) != 0) {
                LCUpdaterParkQuarantineRecovered(parentFd,
                                                 quarantine,
                                                 leaf);
            }
            LCUpdaterSetPOSIXError(error, EPERM);
            return NO;
        }
        if (unlinkat(parentFd,
                     quarantine.fileSystemRepresentation,
                     0) != 0) {
            int saved = errno;
            if (renameatx_np(parentFd,
                             quarantine.fileSystemRepresentation,
                             parentFd,
                             leaf.fileSystemRepresentation,
                             RENAME_EXCL) != 0) {
                LCUpdaterParkQuarantineRecovered(parentFd,
                                                 quarantine,
                                                 leaf);
            }
            LCUpdaterSetPOSIXError(error, saved);
            return NO;
        }
        return YES;
    }
    LCUpdaterSetPOSIXError(error, EEXIST);
    return NO;
}

static BOOL LCUpdaterIsQuarantineOrphanName(NSString *name) {
    // ".lc-delete-" + UUID (8-4-4-4-12 hex).
    if (![name hasPrefix:@".lc-delete-"] ||
        name.length != 11 + 36) {
        return NO;
    }
    NSString *uuid = [name substringFromIndex:11];
    for (NSUInteger i = 0; i < uuid.length; i++) {
        unichar c = [uuid characterAtIndex:i];
        BOOL dash = i == 8 || i == 13 || i == 18 || i == 23;
        BOOL hex = (c >= '0' && c <= '9') ||
            (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (dash ? c != '-' : !hex) {
            return NO;
        }
    }
    return YES;
}

/// Settle stale quarantine orphans in one directory. Age is
/// judged by ctime, which the quarantine rename sets, so a
/// just-orphaned file survives the grace period and an
/// in-flight delete is never swept. An orphan is renamed
/// to a visible recovered name, never deleted: it may be a
/// swapped-in file that was never authorized for deletion
/// (route-A part2 m2), and an interrupted authorized delete
/// resurrecting visibly is the safe direction. The rename
/// re-verifies the inode first, so a swapped orphan name
/// is left alone.
static NSUInteger LCUpdaterSweepQuarantineOrphans(
    int parentFd, NSTimeInterval olderThan) {
    int scanFd = dup(parentFd);
    if (scanFd < 0) {
        return 0;
    }
    DIR *dir = fdopendir(scanFd);
    if (!dir) {
        close(scanFd);
        return 0;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    struct dirent *entry;
    NSUInteger scanned = 0;
    while ((entry = readdir(dir)) != NULL && scanned < 20000) {
        scanned++;
        NSString *name =
            [NSString stringWithUTF8String:entry->d_name];
        if (name && LCUpdaterIsQuarantineOrphanName(name)) {
            [names addObject:name];
        }
    }
    closedir(dir);
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSUInteger removed = 0;
    for (NSString *name in names) {
        struct stat info;
        memset(&info, 0, sizeof(info));
        if (fstatat(parentFd, name.fileSystemRepresentation,
                    &info, AT_SYMLINK_NOFOLLOW) != 0 ||
            !S_ISREG(info.st_mode) ||
            now - (NSTimeInterval)info.st_ctimespec.tv_sec <
                olderThan) {
            continue;
        }
        struct stat now;
        memset(&now, 0, sizeof(now));
        if (fstatat(parentFd, name.fileSystemRepresentation,
                    &now, AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISREG(now.st_mode) &&
            now.st_dev == info.st_dev &&
            now.st_ino == info.st_ino &&
            LCUpdaterParkQuarantineRecovered(parentFd, name,
                                             @"LCAppUpdater")) {
            removed++;
        }
    }
    return removed;
}

NSUInteger LCUpdaterCleanupQuarantineOrphans(
    NSString *directory, NSTimeInterval olderThan) {
    if (![directory isKindOfClass:[NSString class]] ||
        !directory.length || olderThan < 0) {
        return 0;
    }
    int fd = open(directory.fileSystemRepresentation,
                  O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        return 0;
    }
    NSUInteger removed =
        LCUpdaterSweepQuarantineOrphans(fd, olderThan);
    close(fd);
    return removed;
}

BOOL LCUpdaterRemoveContainedRegularFile(NSString *path,
                                         NSString *rootDirectory,
                                         NSError **error) {
    if (error) {
        *error = nil;
    }
    NSString *leaf = nil;
    struct stat leafStat;
    memset(&leafStat, 0, sizeof(leafStat));
    int parentFd = LCUpdaterOpenContainedParent(path, rootDirectory, YES, &leaf, &leafStat);
    if (parentFd < 0) {
        LCUpdaterSetPOSIXError(error, errno);
        return NO;
    }

    // Revalidate, then delete via quarantine rename (below):
    // a plain unlinkat(leaf) would remove whatever a swap put
    // at that name after the check.
    struct stat checkStat;
    memset(&checkStat, 0, sizeof(checkStat));
    if (fstatat(parentFd, leaf.fileSystemRepresentation, &checkStat, AT_SYMLINK_NOFOLLOW) != 0) {
        int saved = errno;
        close(parentFd);
        LCUpdaterSetPOSIXError(error, saved);
        return NO;
    }
    if (!S_ISREG(checkStat.st_mode) ||
        checkStat.st_dev != leafStat.st_dev ||
        checkStat.st_ino != leafStat.st_ino) {
        close(parentFd);
        LCUpdaterSetPOSIXError(error, EPERM);
        return NO;
    }
    BOOL removed = LCUpdaterQuarantineDeleteContained(
        parentFd, leaf, leafStat.st_dev, leafStat.st_ino,
        NO, 0, 0, 0, error);
    LCUpdaterSweepQuarantineOrphans(parentFd, 3600);
    close(parentFd);
    return removed;
}

static BOOL LCUpdaterRemoveContainedRegularFileIfUnchangedImpl(
    NSString *path, NSString *rootDirectory,
    uint64_t expectedInode, int64_t expectedSize,
    int64_t expectedMtimeSec, int64_t expectedMtimeNsec,
    NSError **error, BOOL sweepOrphans) {
    if (error) {
        *error = nil;
    }
    if (expectedInode == 0) {
        LCUpdaterSetPOSIXError(error, EPERM);
        return NO;
    }
    NSString *root = rootDirectory;
    if ([path isKindOfClass:[NSString class]] &&
        [root isKindOfClass:[NSString class]] &&
        [path.stringByStandardizingPath
            isEqualToString:root.stringByStandardizingPath]) {
        // Single-file root (e.g. the translation cache file).
        root = path.stringByDeletingLastPathComponent;
    }
    NSString *leaf = nil;
    struct stat leafStat;
    memset(&leafStat, 0, sizeof(leafStat));
    int parentFd = LCUpdaterOpenContainedParent(path, root, YES,
                                                &leaf, &leafStat);
    if (parentFd < 0) {
        LCUpdaterSetPOSIXError(error, errno);
        return NO;
    }
    // The enumerated snapshot must still be this exact file:
    // same inode, size and mtime, rechecked on the parent fd
    // and again on the quarantined entry before unlink, so a
    // swapped-in symlink or a rewritten cache file is kept,
    // never deleted.
    struct stat checkStat;
    memset(&checkStat, 0, sizeof(checkStat));
    if (fstatat(parentFd, leaf.fileSystemRepresentation, &checkStat,
                AT_SYMLINK_NOFOLLOW) != 0) {
        int saved = errno;
        close(parentFd);
        LCUpdaterSetPOSIXError(error, saved);
        return NO;
    }
    if (!S_ISREG(checkStat.st_mode) ||
        (uint64_t)checkStat.st_ino != expectedInode ||
        (int64_t)checkStat.st_size != expectedSize ||
        (int64_t)checkStat.st_mtimespec.tv_sec != expectedMtimeSec ||
        (int64_t)checkStat.st_mtimespec.tv_nsec != expectedMtimeNsec ||
        checkStat.st_dev != leafStat.st_dev ||
        checkStat.st_ino != leafStat.st_ino) {
        close(parentFd);
        LCUpdaterSetPOSIXError(error, EPERM);
        return NO;
    }
    BOOL removed = LCUpdaterQuarantineDeleteContained(
        parentFd, leaf, leafStat.st_dev, leafStat.st_ino,
        YES, expectedSize, expectedMtimeSec,
        expectedMtimeNsec, error);
    if (sweepOrphans) {
        LCUpdaterSweepQuarantineOrphans(parentFd, 3600);
    }
    close(parentFd);
    return removed;
}

BOOL LCUpdaterRemoveContainedRegularFileIfUnchanged(
    NSString *path, NSString *rootDirectory,
    uint64_t expectedInode, int64_t expectedSize,
    int64_t expectedMtimeSec, int64_t expectedMtimeNsec,
    NSError **error) {
    return LCUpdaterRemoveContainedRegularFileIfUnchangedImpl(
        path, rootDirectory, expectedInode, expectedSize,
        expectedMtimeSec, expectedMtimeNsec, error, YES);
}

BOOL LCUpdaterRemoveContainedRegularFileIfUnchangedDeferringOrphanSweep(
    NSString *path, NSString *rootDirectory,
    uint64_t expectedInode, int64_t expectedSize,
    int64_t expectedMtimeSec, int64_t expectedMtimeNsec,
    NSError **error) {
    return LCUpdaterRemoveContainedRegularFileIfUnchangedImpl(
        path, rootDirectory, expectedInode, expectedSize,
        expectedMtimeSec, expectedMtimeNsec, error, NO);
}

static uint16_t LCUpdaterZipLE16(const uint8_t *p) {
    return (uint16_t)(p[0] | ((uint16_t)p[1] << 8));
}
static uint32_t LCUpdaterZipLE32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
        ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static uint64_t LCUpdaterZipLE64(const uint8_t *p) {
    uint64_t value = 0;
    for (int i = 7; i >= 0; i--) {
        value = (value << 8) | p[i];
    }
    return value;
}
static BOOL LCUpdaterReadFullyAt(int fd, uint64_t offset,
                                 void *buffer, size_t length) {
    uint8_t *bytes = (uint8_t *)buffer;
    size_t total = 0;
    while (total < length) {
        ssize_t count = pread(fd, bytes + total, length - total,
                              (off_t)(offset + total));
        if (count < 0 && errno == EINTR) {
            continue;
        }
        if (count <= 0) {
            return NO;
        }
        total += (size_t)count;
    }
    return YES;
}

/// A central directory alone proves nothing: a CD-only fake
/// (EOCD + CD naming Payload/*.app, no local data) passed the
/// structural check and poisoned the slot. Every CD entry
/// must have a matching local header: signature, identical
/// name and method, and compressed data bounded by the CD
/// start. CD sizes/offset may be ZIP64-sentinel values
/// resolved from the CD extra field by the caller.
static BOOL LCUpdaterZipLocalHeaderMatches(
    int fd, uint64_t cdOffset, uint64_t localOffset,
    const uint8_t *name, uint16_t nameLength,
    uint16_t method, uint16_t flags, uint64_t compressedSize,
    uint64_t *outRangeEnd) {
    // Encrypted entries (bit 0, strong encryption bit 6) are
    // not installable IPAs, in either header.
    if (flags & 0x41) {
        return NO;
    }
    uint8_t local[30];
    if (localOffset > cdOffset || cdOffset - localOffset < sizeof(local) ||
        !LCUpdaterReadFullyAt(fd, localOffset, local, sizeof(local)) ||
        LCUpdaterZipLE32(local) != 0x04034b50 ||
        LCUpdaterZipLE16(local + 8) != method ||
        (LCUpdaterZipLE16(local + 6) & 0x41) != 0 ||
        (LCUpdaterZipLE16(local + 6) & 0x08) != (flags & 0x08) ||
        LCUpdaterZipLE16(local + 26) != nameLength) {
        return NO;
    }
    uint64_t dataStart = localOffset + sizeof(local) + nameLength +
        LCUpdaterZipLE16(local + 28);
    if (dataStart > cdOffset ||
        compressedSize > cdOffset - dataStart) {
        return NO;
    }
    // Without a data descriptor the local compressed size is
    // authoritative too and must agree (ZIP64 sentinel in the
    // local header defers to the CD value used for bounds).
    uint32_t localCompressed = LCUpdaterZipLE32(local + 18);
    if (!(flags & 0x08) && localCompressed != 0xFFFFFFFF &&
        (uint64_t)localCompressed != compressedSize) {
        return NO;
    }
    if (outRangeEnd) {
        *outRangeEnd = dataStart + compressedSize;
    }
    if (nameLength == 0) {
        return YES;
    }
    NSMutableData *localName =
        [NSMutableData dataWithLength:nameLength];
    return LCUpdaterReadFullyAt(fd, localOffset + sizeof(local),
                                localName.mutableBytes,
                                nameLength) &&
        memcmp(localName.bytes, name, nameLength) == 0;
}

typedef struct {
    uint64_t start;
    uint64_t end;
} LCUpdaterZipRange;
static int LCUpdaterZipRangeCompare(const void *a, const void *b) {
    uint64_t sa = ((const LCUpdaterZipRange *)a)->start;
    uint64_t sb = ((const LCUpdaterZipRange *)b)->start;
    return sa < sb ? -1 : (sa > sb ? 1 : 0);
}

/// One ZIP entry name as an extraction target. Rejects
/// empty/absolute names, backslashes (a separator to some
/// extractors), control bytes, and "." / ".." / empty
/// components — anything that could land outside the
/// extraction root or alias another entry's path.
static BOOL LCUpdaterZipEntryNameIsSafe(const uint8_t *name,
                                        uint16_t nameLength) {
    if (!name || nameLength == 0 || name[0] == '/') {
        return NO;
    }
    NSUInteger componentStart = 0;
    for (NSUInteger i = 0; i <= nameLength; i++) {
        uint8_t c = i < nameLength ? name[i] : (uint8_t)'/';
        if (c == '\\' || c < 0x20 || c == 0x7F) {
            return NO;
        }
        if (c == '/') {
            NSUInteger componentLength = i - componentStart;
            BOOL trailingSlash = i == nameLength &&
                nameLength > 0 && name[nameLength - 1] == '/';
            if (componentLength == 0 && !trailingSlash) {
                return NO; // "//" or a leading slash
            }
            if ((componentLength == 1 &&
                 name[componentStart] == '.') ||
                (componentLength == 2 &&
                 name[componentStart] == '.' &&
                 name[componentStart + 1] == '.')) {
                return NO;
            }
            componentStart = i + 1;
        }
    }
    return YES;
}

/// Normalized copy of an entry name (or one path
/// component) for duplicate / app-root comparison: the
/// destination volume folds case and Unicode
/// normalization, so "A.plist"/"a.plist", NFC/NFD
/// spellings and non-ASCII case pairs are one extraction
/// target (route-A part2 m5). ASCII-only lowering let
/// Unicode variants through to overwrite each other at
/// extraction, splitting the identity read from the
/// installed bytes. Non-UTF-8 names (legacy code pages)
/// fall back to ASCII lowering of the raw bytes.
static NSData *LCUpdaterZipNormalizedNameKey(
    const uint8_t *bytes, NSUInteger length) {
    NSString *name = [[NSString alloc]
        initWithBytes:bytes
               length:length
             encoding:NSUTF8StringEncoding];
    if (name) {
        return [name.precomposedStringWithCanonicalMapping
                    .lowercaseString
            dataUsingEncoding:NSUTF8StringEncoding];
    }
    NSMutableData *out = [NSMutableData dataWithLength:length];
    uint8_t *target = out.mutableBytes;
    for (NSUInteger i = 0; i < length; i++) {
        uint8_t c = bytes[i];
        target[i] = (c >= 'A' && c <= 'Z')
            ? (uint8_t)(c - 'A' + 'a') : c;
    }
    return out;
}

/// CRC-32 (ZIP polynomial) over a stored entry's bytes, read
/// in chunks from the already-open fd. Only the identity-
/// bearing entries (Info.plist / main executable) are
/// CRC-checked, and only when stored: deflated entries are
/// proven by the plist parse at verify time, and inflating
/// every entry here would make the structural scan O(file).
static BOOL LCUpdaterZipStoredEntryCRCMatches(
    int fd, uint64_t dataStart, uint64_t length,
    uint32_t expectedCRC) {
    static uint32_t table[256];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (int k = 0; k < 8; k++) {
                c = (c & 1) ? (0xEDB88320U ^ (c >> 1))
                            : (c >> 1);
            }
            table[i] = c;
        }
    });
    uint32_t crc = 0xFFFFFFFFU;
    uint64_t remaining = length;
    uint64_t cursor = dataStart;
    uint8_t buffer[65536];
    while (remaining > 0) {
        size_t chunk = remaining > sizeof(buffer)
            ? sizeof(buffer) : (size_t)remaining;
        if (!LCUpdaterReadFullyAt(fd, cursor, buffer, chunk)) {
            return NO;
        }
        for (size_t i = 0; i < chunk; i++) {
            crc = table[(crc ^ buffer[i]) & 0xFF] ^ (crc >> 8);
        }
        cursor += chunk;
        remaining -= chunk;
    }
    return (crc ^ 0xFFFFFFFFU) == expectedCRC;
}

BOOL LCUpdaterFileLooksLikeIPAArchive(NSString *path) {
    if (![path isKindOfClass:[NSString class]] || !path.length) {
        return NO;
    }
    int fd = open(path.fileSystemRepresentation,
                  O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        return NO;
    }
    BOOL looks = NO;
    struct stat info;
    memset(&info, 0, sizeof(info));
    if (fstat(fd, &info) != 0 || !S_ISREG(info.st_mode) ||
        info.st_size < 22) {
        close(fd);
        return NO;
    }
    uint64_t fileSize = (uint64_t)info.st_size;
    uint64_t tailLength = fileSize < 65557 ? fileSize : 65557;
    NSMutableData *tail =
        [NSMutableData dataWithLength:(NSUInteger)tailLength];
    if (!LCUpdaterReadFullyAt(fd, fileSize - tailLength,
                              tail.mutableBytes,
                              (size_t)tailLength)) {
        close(fd);
        return NO;
    }
    const uint8_t *tailBytes = (const uint8_t *)tail.bytes;
    int64_t eocd = -1;
    for (int64_t i = (int64_t)tailLength - 22; i >= 0; i--) {
        if (LCUpdaterZipLE32(tailBytes + i) == 0x06054b50 &&
            i + 22 + LCUpdaterZipLE16(tailBytes + i + 20) ==
                (int64_t)tailLength) {
            eocd = i;
            break;
        }
    }
    if (eocd < 0) {
        close(fd);
        return NO;
    }
    uint64_t eocdOffset = fileSize - tailLength + (uint64_t)eocd;
    // Single-disk only: disk number, CD-start disk and the
    // entries-on-this-disk count must describe this file.
    if (LCUpdaterZipLE16(tailBytes + eocd + 4) != 0 ||
        LCUpdaterZipLE16(tailBytes + eocd + 6) != 0 ||
        (LCUpdaterZipLE16(tailBytes + eocd + 10) != 0xFFFF &&
         LCUpdaterZipLE16(tailBytes + eocd + 8) !=
             LCUpdaterZipLE16(tailBytes + eocd + 10))) {
        close(fd);
        return NO;
    }
    uint64_t entries = LCUpdaterZipLE16(tailBytes + eocd + 10);
    uint64_t cdSize = LCUpdaterZipLE32(tailBytes + eocd + 12);
    uint64_t cdOffset = LCUpdaterZipLE32(tailBytes + eocd + 16);
    uint64_t cdEnd = eocdOffset;
    if (entries == 0xFFFF || cdSize == 0xFFFFFFFF ||
        cdOffset == 0xFFFFFFFF) {
        // Zip64: locator immediately before the EOCD, record
        // immediately before the locator, central directory
        // immediately before the record.
        uint8_t locator[20];
        uint8_t record[56];
        if (eocdOffset < 20 ||
            !LCUpdaterReadFullyAt(fd, eocdOffset - 20, locator,
                                  sizeof(locator)) ||
            LCUpdaterZipLE32(locator) != 0x07064b50 ||
            LCUpdaterZipLE32(locator + 4) != 0 ||
            LCUpdaterZipLE32(locator + 16) != 1) {
            close(fd);
            return NO;
        }
        uint64_t zip64Offset = LCUpdaterZipLE64(locator + 8);
        if (zip64Offset > eocdOffset - 20 ||
            eocdOffset - 20 - zip64Offset < sizeof(record) ||
            !LCUpdaterReadFullyAt(fd, zip64Offset, record,
                                  sizeof(record)) ||
            LCUpdaterZipLE32(record) != 0x06064b50 ||
            zip64Offset + LCUpdaterZipLE64(record + 4) + 12 !=
                eocdOffset - 20 ||
            LCUpdaterZipLE32(record + 16) != 0 ||
            LCUpdaterZipLE32(record + 20) != 0 ||
            LCUpdaterZipLE64(record + 24) !=
                LCUpdaterZipLE64(record + 32)) {
            close(fd);
            return NO;
        }
        entries = LCUpdaterZipLE64(record + 32);
        cdSize = LCUpdaterZipLE64(record + 40);
        cdOffset = LCUpdaterZipLE64(record + 48);
        cdEnd = zip64Offset;
    }
    // Exact bounds: a truncated body loses the EOCD or leaves
    // the central directory short; PK-prefixed garbage has no
    // consistent directory at all. The entry cap bounds the
    // scan (real IPAs carry far fewer entries).
    // 262144 entries is far above any real IPA; a million-
    // entry directory made this scan (ranges + name set)
    // allocate tens of MB and walk for seconds per check,
    // and it runs at stage, verify and reuse.
    if (entries == 0 || entries > 262144 ||
        cdOffset > cdEnd || cdSize != cdEnd - cdOffset) {
        close(fd);
        return NO;
    }
    BOOL foundPayloadApp = NO;
    BOOL foundInfoPlist = NO;
    BOOL foundExecutable = NO;
    NSData *payloadAppRoot = nil;
    NSMutableSet<NSData *> *seenEntryNames =
        [NSMutableSet set];
    uint64_t totalNameBytes = 0;
    uint64_t totalUncompressedBytes = 0;
    uint64_t totalCompressedBytes = 0;
    // Installer-supported methods are stored (0) and
    // deflate (8) — the identity reader accepts only
    // those, and real IPAs carry nothing else. A
    // deflate64/bzip2/LZMA entry would pass structure,
    // commit, and fail (or worse, half-extract) at
    // install. The uncompressed total cap (4x the 8 GB
    // download ceiling) bounds zip-bomb expansion the
    // compressed-size limits cannot see.
    const uint64_t maxTotalUncompressedBytes =
        32ULL * 1024 * 1024 * 1024;
    uint64_t offset = cdOffset;
    uint64_t parsed = 0;
    // Local ranges must not overlap each other: two CD
    // entries claiming the same/overlapping local bytes is
    // a crafted archive whose extracted content depends on
    // which entry the installer believes.
    LCUpdaterZipRange *ranges =
        calloc((size_t)entries, sizeof(LCUpdaterZipRange));
    if (!ranges) {
        close(fd);
        return NO;
    }
    while (offset < cdEnd) {
        uint8_t header[46];
        if (cdEnd - offset < sizeof(header) ||
            !LCUpdaterReadFullyAt(fd, offset, header,
                                  sizeof(header)) ||
            LCUpdaterZipLE32(header) != 0x02014b50) {
            free(ranges);
            close(fd);
            return NO;
        }
        if (LCUpdaterZipLE16(header + 34) != 0) {
            // Entry starts on another disk (incl. the ZIP64
            // sentinel): not a single-file IPA.
            free(ranges);
            close(fd);
            return NO;
        }
        uint16_t nameLength = LCUpdaterZipLE16(header + 28);
        uint16_t extraLength = LCUpdaterZipLE16(header + 30);
        uint64_t entryLength = 46 + (uint64_t)nameLength +
            extraLength + LCUpdaterZipLE16(header + 32);
        if (entryLength > cdEnd - offset) {
            free(ranges);
            close(fd);
            return NO;
        }
        uint64_t compressedSize = LCUpdaterZipLE32(header + 20);
        uint64_t uncompressedSize = LCUpdaterZipLE32(header + 24);
        uint64_t localOffset = LCUpdaterZipLE32(header + 42);
        if (compressedSize == 0xFFFFFFFF ||
            LCUpdaterZipLE32(header + 24) == 0xFFFFFFFF ||
            localOffset == 0xFFFFFFFF) {
            // ZIP64 extra field (id 0x0001): 8-byte values in
            // uncompressed, compressed, local-offset order,
            // present only for sentinel fields.
            BOOL resolved = NO;
            uint64_t extraOffset = offset + 46 + nameLength;
            uint64_t extraEnd = extraOffset + extraLength;
            while (extraEnd - extraOffset >= 4) {
                uint8_t field[4];
                if (!LCUpdaterReadFullyAt(fd, extraOffset, field,
                                          sizeof(field))) {
                    break;
                }
                uint16_t fieldID = LCUpdaterZipLE16(field);
                uint16_t fieldSize = LCUpdaterZipLE16(field + 2);
                if ((uint64_t)fieldSize > extraEnd - extraOffset - 4) {
                    break;
                }
                if (fieldID == 0x0001) {
                    uint64_t cursor = extraOffset + 4;
                    uint64_t fieldEnd = cursor + fieldSize;
                    BOOL ok = YES;
                    uint64_t *slots[3] = {NULL, NULL, NULL};
                    if (LCUpdaterZipLE32(header + 24) ==
                        0xFFFFFFFF) {
                        slots[0] = &uncompressedSize;
                    }
                    if (compressedSize == 0xFFFFFFFF) {
                        slots[1] = &compressedSize;
                    }
                    if (localOffset == 0xFFFFFFFF) {
                        slots[2] = &localOffset;
                    }
                    for (int i = 0; i < 3 && ok; i++) {
                        if (!slots[i]) {
                            continue;
                        }
                        uint8_t value[8];
                        ok = fieldEnd - cursor >= 8 &&
                            LCUpdaterReadFullyAt(fd, cursor, value,
                                                 sizeof(value));
                        if (ok) {
                            *slots[i] = LCUpdaterZipLE64(value);
                            cursor += 8;
                        }
                    }
                    resolved = ok;
                    break;
                }
                extraOffset += 4 + fieldSize;
            }
            if (!resolved) {
                free(ranges);
                close(fd);
                return NO;
            }
        }
        if (localOffset >= cdOffset && cdOffset > 0) {
            free(ranges);
            close(fd);
            return NO;
        }
        uint16_t method = LCUpdaterZipLE16(header + 10);
        if ((method != 0 && method != 8) ||
            (method == 0 && compressedSize != uncompressedSize) ||
            uncompressedSize >
                maxTotalUncompressedBytes -
                    totalUncompressedBytes) {
            free(ranges);
            close(fd);
            return NO;
        }
        totalUncompressedBytes += uncompressedSize;
        totalCompressedBytes += compressedSize;
        NSMutableData *nameData =
            [NSMutableData dataWithLength:nameLength];
        if (nameLength &&
            !LCUpdaterReadFullyAt(fd, offset + 46,
                                  nameData.mutableBytes,
                                  nameLength)) {
            free(ranges);
            close(fd);
            return NO;
        }
        const uint8_t *name = (const uint8_t *)nameData.bytes;
        // Extraction-target safety for EVERY entry, not
        // just the app plist: traversal names, symlink /
        // special-file types, duplicates, and a second
        // Payload/*.app root are all refused here, before
        // the archive can be staged or reused.
        totalNameBytes += nameLength;
        if (totalNameBytes > 32 * 1024 * 1024 ||
            !LCUpdaterZipEntryNameIsSafe(name, nameLength)) {
            free(ranges);
            close(fd);
            return NO;
        }
        uint32_t entryUnixMode = 0;
        {
            // Unix mode rides in the high half of the
            // external attributes when the creator host is
            // Unix (3); some writers stamp it regardless.
            // A present file type must be regular or
            // directory: symlink (0120000), fifo, socket
            // and device entries extract as escapes or
            // traps, never as app content.
            uint16_t madeBy = LCUpdaterZipLE16(header + 4);
            uint32_t externalAttrs =
                LCUpdaterZipLE32(header + 38);
            uint32_t unixMode = externalAttrs >> 16;
            entryUnixMode = unixMode;
            uint32_t fileType = unixMode & 0170000;
            if ((madeBy >> 8) == 3 || unixMode != 0) {
                if (fileType != 0 && fileType != 0100000 &&
                    fileType != 0040000) {
                    free(ranges);
                    close(fd);
                    return NO;
                }
            }
            NSData *nameKey =
                LCUpdaterZipNormalizedNameKey(name, nameLength);
            if ([seenEntryNames containsObject:nameKey]) {
                free(ranges);
                close(fd);
                return NO; // duplicate extraction target
            }
            [seenEntryNames addObject:nameKey];
        }
        uint64_t rangeEnd = 0;
        if (!LCUpdaterZipLocalHeaderMatches(
                fd, cdOffset, localOffset, name, nameLength,
                method,
                LCUpdaterZipLE16(header + 8), compressedSize,
                &rangeEnd)) {
            free(ranges);
            close(fd);
            return NO;
        }
        if (nameLength > 12 &&
            memcmp(name, "Payload/", 8) == 0) {
            const uint8_t *component = name + 8;
            NSUInteger componentLength = nameLength - 8;
            const uint8_t *slash =
                memchr(component, '/', componentLength);
            if (slash) {
                componentLength =
                    (NSUInteger)(slash - component);
            }
            if (componentLength > 4 &&
                memcmp(component + componentLength - 4,
                       ".app", 4) == 0) {
                // Exactly one app root: a second
                // Payload/*.app makes which bundle the
                // installer picks (and which identity was
                // verified) ambiguous.
                NSData *rootKey = LCUpdaterZipNormalizedNameKey(
                    component, componentLength);
                if (payloadAppRoot &&
                    ![payloadAppRoot isEqualToData:rootKey]) {
                    free(ranges);
                    close(fd);
                    return NO;
                }
                payloadAppRoot = rootKey;
                foundPayloadApp = YES;
                // Direct children of the .app only: the
                // bundle's Info.plist and its main executable
                // live there. A Payload/*.app shell with
                // neither (or empty ones) is not installable
                // and must not commit/poison the slot; the
                // executable name itself is proven against
                // CFBundleExecutable by the identity read,
                // here any plausible direct-child binary
                // (extensionless, or carrying an exec bit)
                // counts.
                const uint8_t *rest = slash ? slash + 1 : NULL;
                NSUInteger restLength = slash
                    ? nameLength - 8 - componentLength - 1 : 0;
                if (rest && restLength > 0 &&
                    !memchr(rest, '/', restLength) &&
                    uncompressedSize > 0) {
                    NSData *restKey = LCUpdaterZipNormalizedNameKey(
                        rest, restLength);
                    NSString *restName = [[NSString alloc]
                        initWithData:restKey
                            encoding:NSUTF8StringEncoding];
                    BOOL isInfoPlist =
                        [restName isEqualToString:@"info.plist"];
                    BOOL isExecutable = !isInfoPlist &&
                        ![restName isEqualToString:@"pkginfo"] &&
                        ![restName isEqualToString:
                            @"embedded.mobileprovision"] &&
                        ![restName isEqualToString:@".ds_store"] &&
                        (!memchr(rest, '.', restLength) ||
                         (entryUnixMode & 0111) != 0);
                    if (isInfoPlist || isExecutable) {
                        // Stored identity entries: prove the
                        // bytes match the CD CRC, so a bit-
                        // flipped plist/executable cannot pass
                        // on directory structure alone.
                        if (method == 0 &&
                            !LCUpdaterZipStoredEntryCRCMatches(
                                fd, rangeEnd - compressedSize,
                                compressedSize,
                                LCUpdaterZipLE32(header + 16))) {
                            free(ranges);
                            close(fd);
                            return NO;
                        }
                        if (isInfoPlist) {
                            foundInfoPlist = YES;
                        } else {
                            foundExecutable = YES;
                        }
                    }
                }
            }
        }
        if (parsed < entries) {
            ranges[parsed].start = localOffset;
            ranges[parsed].end = rangeEnd;
        }
        offset += entryLength;
        parsed++;
        if (parsed > entries) {
            free(ranges);
            close(fd);
            return NO;
        }
    }
    // Compression-ratio bound on top of the absolute cap
    // (route-A part2 m5): a small download must not declare
    // an extraction many times its own size. 100x total
    // (plus slack for small archives) is far above real IPA
    // ratios; the 32 GB absolute cap still bounds the
    // large-download case.
    BOOL ratioOK = totalUncompressedBytes <=
        totalCompressedBytes * 100 + 256ULL * 1024 * 1024;
    looks = parsed == entries && foundPayloadApp &&
        foundInfoPlist && foundExecutable && ratioOK;
    if (looks) {
        qsort(ranges, (size_t)parsed, sizeof(LCUpdaterZipRange),
              LCUpdaterZipRangeCompare);
        for (uint64_t i = 1; i < parsed; i++) {
            if (ranges[i].start < ranges[i - 1].end) {
                looks = NO;
                break;
            }
        }
    }
    free(ranges);
    close(fd);
    return looks;
}

@implementation LCUpdaterArchivePlanEntry
+ (instancetype)entryWithPath:(NSString *)path
                     groupKey:(NSString *)groupKey
                         size:(int64_t)size {
    LCUpdaterArchivePlanEntry *entry = [[LCUpdaterArchivePlanEntry alloc] init];
    entry.path = path ?: @"";
    entry.fileSystemPath = path ?: @"";
    entry.groupKey = groupKey ?: @"";
    entry.size = size;
    return entry;
}
@end

NSArray<LCUpdaterArchivePlanEntry *> *LCUpdaterPlanArchivePruning(
    NSArray<LCUpdaterArchivePlanEntry *> *newestFirst,
    NSUInteger keepCount,
    int64_t maxBytes,
    NSSet<NSString *> *protectedPaths,
    NSString *exceptPath) {
    NSMutableArray<LCUpdaterArchivePlanEntry *> *plan = [NSMutableArray array];
    NSMutableSet<NSString *> *selectedPaths = [NSMutableSet set];

    // Path identity, not spelling: protection recorded as
    // "/a/x.ipa" must lock the entry scanned as "/a//x.ipa"
    // or "/A/x.ipa" (case-insensitive volume), and a path
    // listed twice is one archive — counting it twice ate a
    // keep-count slot and inflated the cap total, pruning
    // real archives early. Dedupe first (newest occurrence
    // wins, size takes the max), then group and total.
    NSString *(^pathKey)(NSString *) = ^NSString *(NSString *path) {
        return LCUpdaterArchivePathIdentityKey(path);
    };
    NSMutableSet<NSString *> *protectedKeys = [NSMutableSet set];
    for (id path in protectedPaths ?: [NSSet set]) {
        if ([path isKindOfClass:[NSString class]] &&
            [(NSString *)path length]) {
            [protectedKeys addObject:pathKey(path)];
        }
    }
    NSString *exceptKey = pathKey(exceptPath);
    NSMutableArray<LCUpdaterArchivePlanEntry *> *entries =
        [NSMutableArray array];
    NSMutableDictionary<NSString *, LCUpdaterArchivePlanEntry *>
        *entryByKey = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *indexByKey =
        [NSMutableDictionary dictionary];
    for (LCUpdaterArchivePlanEntry *entry in newestFirst ?: @[]) {
        if (![entry isKindOfClass:
                [LCUpdaterArchivePlanEntry class]] ||
            entry.path.length == 0) {
            continue;
        }
        NSString *key = pathKey(entry.path);
        LCUpdaterArchivePlanEntry *existing = entryByKey[key];
        if (existing) {
            if (entry.size > existing.size) {
                LCUpdaterArchivePlanEntry *merged =
                    [LCUpdaterArchivePlanEntry
                        entryWithPath:existing.path
                             groupKey:existing.groupKey
                                 size:entry.size];
                // The merged entry deletes the existing
                // path, so it carries that scan identity.
                merged.fileSystemPath = existing.fileSystemPath;
                merged.fileInode = existing.fileInode;
                merged.fileMtimeSec = existing.fileMtimeSec;
                merged.fileMtimeNsec = existing.fileMtimeNsec;
                entryByKey[key] = merged;
                [entries replaceObjectAtIndex:
                    indexByKey[key].unsignedIntegerValue
                                   withObject:merged];
            }
            continue;
        }
        entryByKey[key] = entry;
        indexByKey[key] = @(entries.count);
        [entries addObject:entry];
    }

    BOOL (^isLocked)(LCUpdaterArchivePlanEntry *) = ^BOOL(LCUpdaterArchivePlanEntry *entry) {
        if (entry.path.length == 0) {
            return YES;
        }
        NSString *key = pathKey(entry.path);
        return [key isEqualToString:exceptKey] ||
            [protectedKeys containsObject:key];
    };

    if (keepCount > 0) {
        NSMutableDictionary<NSString *, NSMutableArray<LCUpdaterArchivePlanEntry *> *> *groups = [NSMutableDictionary dictionary];
        NSMutableArray<NSString *> *groupOrder = [NSMutableArray array];
        for (LCUpdaterArchivePlanEntry *entry in entries) {
            // Group keys are bundle IDs: case variants are
            // the same app and share one keep-count group
            // (path fallback is already lowercased by
            // pathKey when it is the key elsewhere).
            NSString *key = entry.groupKey.length
                ? entry.groupKey.lowercaseString
                : pathKey(entry.path);
            NSMutableArray<LCUpdaterArchivePlanEntry *> *group = groups[key];
            if (!group) {
                group = [NSMutableArray array];
                groups[key] = group;
                [groupOrder addObject:key];
            }
            [group addObject:entry];
        }
        for (NSString *key in groupOrder) {
            NSMutableArray<LCUpdaterArchivePlanEntry *> *group = groups[key];
            for (NSUInteger i = keepCount; i < group.count; i++) {
                LCUpdaterArchivePlanEntry *entry = group[i];
                if (isLocked(entry) ||
                    [selectedPaths containsObject:pathKey(entry.path)]) {
                    continue;
                }
                [selectedPaths addObject:pathKey(entry.path)];
                [plan addObject:entry];
            }
        }
    }

    NSMutableArray<LCUpdaterArchivePlanEntry *> *remaining = [NSMutableArray array];
    int64_t total = 0;
    for (LCUpdaterArchivePlanEntry *entry in entries) {
        if ([selectedPaths containsObject:pathKey(entry.path)]) {
            continue;
        }
        [remaining addObject:entry];
        int64_t size = entry.size > 0 ? entry.size : 0;
        total = (total > INT64_MAX - size) ? INT64_MAX : total + size;
    }

    // Retention semantics vs the download ceiling: a single
    // IPA may legally be up to 8 GB while the aggregate cap
    // is 2 GB. With keepCount > 0 the newest archive of
    // each app is the retained copy the keep count promises,
    // so the cap prunes older copies around it instead of
    // deleting the just-kept >2 GB archive on the next round
    // (total may then exceed the cap by those newest copies).
    // keepCount == 0 retains none and gets no exemption.
    NSMutableSet<NSString *> *newestPerGroup = [NSMutableSet set];
    if (keepCount > 0) {
        NSMutableSet<NSString *> *seenGroups = [NSMutableSet set];
        for (LCUpdaterArchivePlanEntry *entry in remaining) {
            NSString *group = entry.groupKey.length
                ? entry.groupKey.lowercaseString
                : pathKey(entry.path);
            if (![seenGroups containsObject:group]) {
                [seenGroups addObject:group];
                [newestPerGroup addObject:pathKey(entry.path)];
            }
        }
    }
    for (NSInteger i = (NSInteger)remaining.count - 1; i >= 0 && total > maxBytes; i--) {
        LCUpdaterArchivePlanEntry *entry = remaining[(NSUInteger)i];
        if ([newestPerGroup containsObject:pathKey(entry.path)] ||
            isLocked(entry) ||
            [selectedPaths containsObject:pathKey(entry.path)]) {
            continue;
        }
        [selectedPaths addObject:pathKey(entry.path)];
        [plan addObject:entry];
        int64_t size = entry.size > 0 ? entry.size : 0;
        total -= size;
    }
    return [plan copy];
}

NSSet<NSString *> *LCUpdaterSupersededBackupDesignationPaths(
    NSArray<LCUpdaterArchivePlanEntry *> *newestFirst,
    NSUInteger keepCount,
    NSSet<NSString *> *designatedPaths,
    NSSet<NSString *> *handedOffPaths,
    NSString *exceptPath) {
    NSMutableSet<NSString *> *designatedKeys =
        [NSMutableSet set];
    for (id path in designatedPaths ?: [NSSet set]) {
        if ([path isKindOfClass:[NSString class]] &&
            [(NSString *)path length]) {
            [designatedKeys addObject:
                LCUpdaterArchivePathIdentityKey(path)];
        }
    }
    NSMutableSet<NSString *> *handedOffKeys =
        [NSMutableSet set];
    for (id path in handedOffPaths ?: [NSSet set]) {
        if ([path isKindOfClass:[NSString class]] &&
            [(NSString *)path length]) {
            [handedOffKeys addObject:
                LCUpdaterArchivePathIdentityKey(path)];
        }
    }
    if (!designatedKeys.count || !handedOffKeys.count) {
        return [NSSet set];
    }
    NSString *exceptKey =
        LCUpdaterArchivePathIdentityKey(exceptPath);
    NSMutableSet<NSString *> *superseded = [NSMutableSet set];
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];
    NSMutableDictionary<NSString *, NSNumber *> *groupCounts =
        [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *groupsWithHandedBackup =
        [NSMutableSet set];
    for (LCUpdaterArchivePlanEntry *entry in newestFirst ?: @[]) {
        if (![entry isKindOfClass:
                [LCUpdaterArchivePlanEntry class]] ||
            entry.path.length == 0) {
            continue;
        }
        NSString *key =
            LCUpdaterArchivePathIdentityKey(entry.path);
        if ([seenPaths containsObject:key]) {
            continue; // one archive listed twice is one slot
        }
        [seenPaths addObject:key];
        NSString *group = entry.groupKey.length
            ? entry.groupKey.lowercaseString : key;
        NSUInteger index =
            groupCounts[group].unsignedIntegerValue;
        groupCounts[group] = @(index + 1);
        if (index >= keepCount &&
            [designatedKeys containsObject:key] &&
            [groupsWithHandedBackup containsObject:group] &&
            ![key isEqualToString:exceptKey]) {
            [superseded addObject:entry.path];
        }
        // Record after judging this entry: a backup never
        // supersedes itself, only strictly older ones.
        if ([handedOffKeys containsObject:key]) {
            [groupsWithHandedBackup addObject:group];
        }
    }
    return [superseded copy];
}

@implementation LCUpdaterInstalledAppMarker
+ (instancetype)markerWithBundleIdentifier:(NSString *)bundleIdentifier
                          installationDate:(NSDate *)installationDate
                                bundlePath:(NSString *)bundlePath
                     installationSucceeded:(BOOL)installationSucceeded {
    LCUpdaterInstalledAppMarker *marker = [[LCUpdaterInstalledAppMarker alloc] init];
    marker.bundleIdentifier =
        LCUpdaterTrimmedBundleID(bundleIdentifier) ?: @"";
    marker.installationDate = installationDate;
    marker.bundlePath = bundlePath;
    marker.installationSucceeded = installationSucceeded;
    return marker;
}
@end

NSString *LCUpdaterInstalledVersionWithBuildFallback(
    NSString *shortVersion, NSString *buildVersion) {
    for (NSString *candidate in
         @[shortVersion ?: @"", buildVersion ?: @""]) {
        if (![candidate isKindOfClass:[NSString class]]) {
            continue;
        }
        NSString *trimmed = [candidate
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length) {
            return trimmed;
        }
    }
    return nil;
}

static NSString *LCUpdaterCleanVersionString(NSString *version,
                                             NSString **outBuild) {
    if (outBuild) { *outBuild = nil; }
    if (![version isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *trimmed = [version stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // The " (build)" suffix is extracted only when the
    // caller asks for it (target side). The installed side
    // passes outBuild=NULL: its parenthesised tail is part
    // of CFBundleShortVersionString, and stripping it made
    // installed "1.2 (999)" match target "1.2" with no build.
    if (outBuild && [trimmed hasSuffix:@")"]) {
        NSRange open = [trimmed rangeOfString:@" ("
                                      options:NSBackwardsSearch];
        if (open.location != NSNotFound && open.location > 0) {
            NSString *inner = [trimmed substringWithRange:
                NSMakeRange(open.location + 2,
                            trimmed.length - open.location - 3)];
            if (inner.length &&
                [inner rangeOfCharacterFromSet:
                    [NSCharacterSet characterSetWithCharactersInString:
                        @"() \t"]].location == NSNotFound) {
                if (outBuild) { *outBuild = inner; }
                trimmed = [trimmed substringToIndex:open.location];
            }
        }
    }
    if (([trimmed hasPrefix:@"v"] || [trimmed hasPrefix:@"V"]) &&
        trimmed.length > 1) {
        unichar next = [trimmed characterAtIndex:1];
        if (next >= '0' && next <= '9') {
            trimmed = [trimmed substringFromIndex:1];
        }
    }
    return trimmed.length ? trimmed : nil;
}

/// Clean-version equality for target/declared spellings:
/// "v1.2", "1.2" and "1.2 (45)" (build 45) are one
/// version. Raw string comparison judged them different
/// versions, which let a sibling handoff look
/// unambiguous and released its backup early. Effective
/// builds (explicit, else the parenthesised suffix) are
/// returned trimmed for the caller's build rule; a nil
/// out means that side's build is unknown. When
/// stripSecondSuffix is NO the second version's
/// parenthesised tail stays part of the version (the
/// installed-side rule in MarkerMatchesTargetVersion).
static BOOL LCUpdaterCleanVersionsEqual(
    NSString *firstVersion, NSString *firstBuild,
    NSString *secondVersion, NSString *secondBuild,
    BOOL stripSecondSuffix,
    NSString **outFirstBuild, NSString **outSecondBuild) {
    NSString *firstSuffix = nil;
    NSString *secondSuffix = nil;
    NSString *firstClean =
        LCUpdaterCleanVersionString(firstVersion, &firstSuffix);
    NSString *secondClean = stripSecondSuffix
        ? LCUpdaterCleanVersionString(secondVersion,
                                      &secondSuffix)
        : LCUpdaterCleanVersionString(secondVersion, NULL);
    if (outFirstBuild) {
        NSString *trimmed = [firstBuild isKindOfClass:[NSString class]]
            ? [firstBuild stringByTrimmingCharactersInSet:
                  [NSCharacterSet
                      whitespaceAndNewlineCharacterSet]]
            : nil;
        *outFirstBuild = trimmed.length ? trimmed : firstSuffix;
    }
    if (outSecondBuild) {
        NSString *trimmed = [secondBuild isKindOfClass:[NSString class]]
            ? [secondBuild stringByTrimmingCharactersInSet:
                  [NSCharacterSet
                      whitespaceAndNewlineCharacterSet]]
            : nil;
        *outSecondBuild = trimmed.length ? trimmed : secondSuffix;
    }
    return firstClean.length && secondClean.length &&
        [firstClean caseInsensitiveCompare:secondClean] ==
            NSOrderedSame;
}

BOOL LCUpdaterMarkerMatchesTargetVersion(NSString *targetVersion,
                                         NSString *targetBuild,
                                         NSString *installedVersion,
                                         NSString *installedBuild) {
    NSString *suffixBuild = nil;
    NSString *targetClean =
        LCUpdaterCleanVersionString(targetVersion, &suffixBuild);
    if (!targetClean.length) {
        return NO; // no actual target recorded: fail closed
    }
    NSString *installedClean =
        LCUpdaterCleanVersionString(installedVersion, NULL);
    if (!installedClean.length ||
        [installedClean caseInsensitiveCompare:targetClean] !=
            NSOrderedSame) {
        return NO;
    }
    NSString *wantedBuild = [targetBuild isKindOfClass:[NSString class]]
        ? [targetBuild stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    if (!wantedBuild.length) {
        wantedBuild = suffixBuild;
    }
    NSString *actualBuild =
        [installedBuild isKindOfClass:[NSString class]]
        ? [installedBuild stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    if (!wantedBuild.length) {
        // The recorded target carried no build (the IPA had no
        // CFBundleVersion): only a marker with no build either
        // can be that install. A marker carrying a build is a
        // different build of the same version and must not
        // finish/auto-delete/release a rollback copy on
        // version alone (global review 2026-12-26).
        return !actualBuild.length;
    }
    return actualBuild.length &&
        [actualBuild isEqualToString:wantedBuild];
}

// Possibility semantics, the mirror of the strict match
// above: could this recorded target have produced a marker
// with the installed version/build? An unknown version or
// build on either side could still be that install, so it
// counts as possible. Only a known version mismatch, or two
// known different builds, rules it out. Used where ruling a
// handoff out releases a guard (blocker exemption); the
// strict match stays for proving a handoff's own install.
static BOOL LCUpdaterTargetCouldMatchMarker(
    NSString *targetVersion, NSString *targetBuild,
    NSString *installedVersion, NSString *installedBuild) {
    NSString *targetSuffixBuild = nil;
    NSString *targetClean =
        LCUpdaterCleanVersionString(targetVersion,
                                    &targetSuffixBuild);
    // No suffix build from the installed side, matching the
    // strict match: installedVersion is the raw
    // CFBundleShortVersionString, so a parenthesised tail is
    // part of the version, never a build to rule guards out
    // on.
    NSString *installedClean =
        LCUpdaterCleanVersionString(installedVersion, NULL);
    if (!targetClean.length || !installedClean.length) {
        return YES;
    }
    if ([installedClean caseInsensitiveCompare:targetClean] !=
        NSOrderedSame) {
        return NO;
    }
    NSString *wantedBuild =
        [targetBuild isKindOfClass:[NSString class]]
        ? [targetBuild stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    if (!wantedBuild.length) {
        wantedBuild = targetSuffixBuild;
    }
    NSString *actualBuild =
        [installedBuild isKindOfClass:[NSString class]]
        ? [installedBuild stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    return !wantedBuild.length || !actualBuild.length ||
        [actualBuild isEqualToString:wantedBuild];
}

static BOOL LCUpdaterInstallHandoffMatches(
    NSString *expectedBundleIdentifier,
    NSDate *handoffDate,
    NSArray<LCUpdaterInstalledAppMarker *> *markers,
    BOOL requireSuccess,
    NSString *targetVersion,
    NSString *targetBuild,
    BOOL requireVersionMatch) {
    expectedBundleIdentifier =
        LCUpdaterTrimmedBundleID(expectedBundleIdentifier);
    if (!handoffDate || expectedBundleIdentifier.length == 0) {
        return NO;
    }
    for (LCUpdaterInstalledAppMarker *marker in markers) {
        if (!marker.installationDate || marker.bundleIdentifier.length == 0) {
            continue;
        }
        // doUseLCBundleId: the marker observes the rewritten
        // bundle, alternateBundleIdentifier carries the
        // original the handoff keys on. Matching only the
        // observed ID stranded every such handoff (never
        // finished, never auto-deleted, backup never
        // released) while the alias/auto-delete paths already
        // accepted the alternate.
        NSString *alternateBundle =
            LCUpdaterTrimmedBundleID(marker.alternateBundleIdentifier);
        if ([LCUpdaterTrimmedBundleID(marker.bundleIdentifier)
                caseInsensitiveCompare:expectedBundleIdentifier] != NSOrderedSame &&
            !(alternateBundle.length &&
              [alternateBundle
                  caseInsensitiveCompare:expectedBundleIdentifier] ==
                  NSOrderedSame)) {
            continue;
        }
        // Strict actual-version/build equality is required for
        // finish/auto-delete/backup attribution: the handoff
        // target is the IPA's internal version recorded at
        // handoff time, so a declared-tag mismatch (#32) still
        // matches its own install, while an unrelated install of
        // the same bundle (cancelled handoff, other route) can
        // never delete this archive or release its backup.
        // Success additionally needs the marker's succeeded flag
        // (valid main executable); signing failure leaves it
        // unset. Uniqueness is enforced by callers that delete.
        if ([marker.installationDate compare:handoffDate] != NSOrderedAscending &&
            (!requireSuccess || marker.installationSucceeded) &&
            (!requireVersionMatch ||
             LCUpdaterMarkerMatchesTargetVersion(
                targetVersion, targetBuild,
                marker.installedVersion, marker.installedBuild))) {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterInstallHandoffFinished(
    NSString *expectedBundleIdentifier,
    NSDate *handoffDate,
    NSArray<LCUpdaterInstalledAppMarker *> *markers) {
    return LCUpdaterInstallHandoffMatches(expectedBundleIdentifier, handoffDate, markers, NO, nil, nil, NO);
}

BOOL LCUpdaterInstallHandoffSucceeded(
    NSString *expectedBundleIdentifier,
    NSDate *handoffDate,
    NSArray<LCUpdaterInstalledAppMarker *> *markers) {
    return LCUpdaterInstallHandoffMatches(expectedBundleIdentifier, handoffDate, markers, YES, nil, nil, NO);
}

NSString *LCUpdaterObservedInstalledBundleIdentifier(id infoBundleIdentifier,
                                                     NSDictionary *lcAppInfo) {
    (void)lcAppInfo;
    if (![infoBundleIdentifier isKindOfClass:[NSString class]]) {
        return nil;
    }
    NSString *bundle =
        LCUpdaterTrimmedBundleID((NSString *)infoBundleIdentifier);
    return bundle.length ? bundle : nil;
}

BOOL LCUpdaterInstalledBundleIsUsable(
    BOOL executableExists,
    BOOL signingIntentionallySkipped,
    BOOL codeSignatureValid) {
    (void)signingIntentionallySkipped;
    return executableExists && codeSignatureValid;
}

@implementation LCUpdaterPendingHandoffSummary
+ (instancetype)summaryWithPath:(NSString *)path
               bundleIdentifier:(NSString *)bundleIdentifier
                    handoffDate:(NSDate *)handoffDate {
    LCUpdaterPendingHandoffSummary *summary = [[LCUpdaterPendingHandoffSummary alloc] init];
    summary.path = path ?: @"";
    summary.bundleIdentifier =
        LCUpdaterTrimmedBundleID(bundleIdentifier);
    summary.handoffDate = handoffDate;
    return summary;
}
@end

BOOL LCUpdaterParseInstallHandoffRecordEx2(
    id record,
    NSString *archiveDirectory,
    NSString **outPath,
    NSString **outBundleIdentifier,
    NSDate **outHandoffDate,
    NSString **outTargetVersion,
    NSString **outTargetBuild,
    NSString **outBackupFile,
    NSString **outBackupDesignation,
    NSString **outDeclaredVersion,
    NSString **outDeclaredBuild,
    NSString **outSourceKey,
    NSString **outAssetKey) {
    if (outPath) {
        *outPath = nil;
    }
    if (outDeclaredVersion) { *outDeclaredVersion = nil; }
    if (outDeclaredBuild) { *outDeclaredBuild = nil; }
    if (outSourceKey) { *outSourceKey = nil; }
    if (outAssetKey) { *outAssetKey = nil; }
    if (outBundleIdentifier) {
        *outBundleIdentifier = nil;
    }
    if (outHandoffDate) {
        *outHandoffDate = nil;
    }
    if (outTargetVersion) { *outTargetVersion = nil; }
    if (outTargetBuild) { *outTargetBuild = nil; }
    if (outBackupFile) { *outBackupFile = nil; }
    if (outBackupDesignation) { *outBackupDesignation = nil; }
    if (![record isKindOfClass:[NSDictionary class]] ||
        ![archiveDirectory isKindOfClass:[NSString class]] ||
        archiveDirectory.length == 0) {
        return NO;
    }
    NSDictionary *dict = (NSDictionary *)record;
    id rawPath = dict[@"path"];
    if (![rawPath isKindOfClass:[NSString class]] || [(NSString *)rawPath length] == 0) {
        return NO;
    }
    NSString *path = [(NSString *)rawPath stringByStandardizingPath];
    if (![path isAbsolutePath]) {
        return NO;
    }
    if (!LCUpdaterPathIsContainedInDirectory(path, archiveDirectory, YES)) {
        // Records persisted by builds that stored the folded
        // identity key as the path: resolve it back to the
        // on-disk spelling instead of dropping every handoff
        // at relaunch (containment prefix is case-sensitive,
        // the key is all-lowercase).
        path = LCUpdaterResolveContainedPathForIdentityKey(
            path, archiveDirectory);
        if (!path) {
            return NO;
        }
    }

    id rawTimestamp = dict[@"handoffDate"];
    if (!LCUpdaterConfigNumberIsValid(rawTimestamp)) {
        return NO;
    }
    double timestamp = [(NSNumber *)rawTimestamp doubleValue];
    if (timestamp < 0.0) {
        return NO;
    }
    NSDate *handoffDate = [NSDate dateWithTimeIntervalSince1970:timestamp];
    if (!handoffDate) {
        return NO;
    }

    NSString *bundleIdentifier = nil;
    id rawBundle = dict[@"bundleIdentifier"];
    if (rawBundle != nil) {
        if (![rawBundle isKindOfClass:[NSString class]]) {
            return NO;
        }
        if ([(NSString *)rawBundle length] > 0) {
            bundleIdentifier =
                LCUpdaterTrimmedBundleID((NSString *)rawBundle);
        }
    }

    if (outPath) {
        *outPath = path;
    }
    if (outBundleIdentifier) {
        *outBundleIdentifier = bundleIdentifier;
    }
    if (outHandoffDate) {
        *outHandoffDate = handoffDate;
    }
    // Optional attribution fields: malformed values are dropped
    // individually, never trusted and never fatal to the record.
    NSString *optionalKeys[] = {
        @"targetVersion", @"targetBuild", @"backupFile",
        @"backupDesignation", @"declaredVersion", @"declaredBuild",
        @"sourceKey", @"assetKey",
    };
    NSString *__autoreleasing *optionalOuts[] = {
        outTargetVersion, outTargetBuild, outBackupFile,
        outBackupDesignation, outDeclaredVersion, outDeclaredBuild,
        outSourceKey, outAssetKey,
    };
    BOOL optionalFileNameOnly[] = {
        NO, NO, YES, NO, NO, NO, NO, NO
    };
    // Source/asset keys are canonical URLs and can run long;
    // the short fields keep the tighter bound.
    NSUInteger optionalMaxLength[] = {
        512, 512, 512, 512, 512, 512, 2048, 2048
    };
    for (NSUInteger i = 0;
         i < sizeof(optionalKeys) / sizeof(optionalKeys[0]); i++) {
        if (!optionalOuts[i]) {
            continue;
        }
        id value = dict[optionalKeys[i]];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0 &&
            [(NSString *)value length] <= optionalMaxLength[i] &&
            (!optionalFileNameOnly[i] ||
             [(NSString *)value rangeOfString:@"/"].location ==
                 NSNotFound)) {
            *optionalOuts[i] = value;
        }
    }
    return YES;
}

BOOL LCUpdaterParseInstallHandoffRecordEx(
    id record,
    NSString *archiveDirectory,
    NSString **outPath,
    NSString **outBundleIdentifier,
    NSDate **outHandoffDate,
    NSString **outTargetVersion,
    NSString **outTargetBuild,
    NSString **outBackupFile,
    NSString **outBackupDesignation) {
    return LCUpdaterParseInstallHandoffRecordEx2(
        record, archiveDirectory, outPath, outBundleIdentifier,
        outHandoffDate, outTargetVersion, outTargetBuild,
        outBackupFile, outBackupDesignation, NULL, NULL, NULL,
        NULL);
}

BOOL LCUpdaterParseInstallHandoffRecord(
    id record,
    NSString *archiveDirectory,
    NSString **outPath,
    NSString **outBundleIdentifier,
    NSDate **outHandoffDate) {
    return LCUpdaterParseInstallHandoffRecordEx(
        record, archiveDirectory, outPath, outBundleIdentifier,
        outHandoffDate, NULL, NULL, NULL, NULL);
}

static NSDictionary<NSString *, NSArray<LCUpdaterPendingHandoffSummary *> *> *
LCUpdaterPendingHandoffsByBundle(NSArray<LCUpdaterPendingHandoffSummary *> *pending) {
    NSMutableDictionary<NSString *, NSMutableArray<LCUpdaterPendingHandoffSummary *> *> *groups = [NSMutableDictionary dictionary];
    for (LCUpdaterPendingHandoffSummary *summary in pending) {
        if (summary.path.length == 0 || summary.bundleIdentifier.length == 0 || !summary.handoffDate) {
            continue;
        }
        NSString *bundleKey = summary.bundleIdentifier.lowercaseString;
        NSMutableArray<LCUpdaterPendingHandoffSummary *> *group = groups[bundleKey];
        if (!group) {
            group = [NSMutableArray array];
            groups[bundleKey] = group;
        }
        [group addObject:summary];
    }
    return groups;
}

static BOOL LCUpdaterMarkerBundleMatches(
    LCUpdaterInstalledAppMarker *marker, NSString *bundleIdentifier) {
    NSString *expected = LCUpdaterTrimmedBundleID(bundleIdentifier);
    NSString *observed =
        LCUpdaterTrimmedBundleID(marker.bundleIdentifier);
    NSString *alternate =
        LCUpdaterTrimmedBundleID(marker.alternateBundleIdentifier);
    return expected.length > 0 &&
        ((observed.length > 0 &&
          [observed caseInsensitiveCompare:expected] ==
              NSOrderedSame) ||
         (alternate.length > 0 &&
          [alternate caseInsensitiveCompare:expected] ==
              NSOrderedSame));
}

NSSet<NSString *> *LCUpdaterFinishedHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers) {
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    NSDictionary<NSString *, NSArray<LCUpdaterPendingHandoffSummary *> *> *groups =
        LCUpdaterPendingHandoffsByBundle(pending);
    for (NSArray<LCUpdaterPendingHandoffSummary *> *group in groups.allValues) {
        for (LCUpdaterPendingHandoffSummary *summary in group) {
            if (LCUpdaterInstallHandoffMatches(summary.bundleIdentifier, summary.handoffDate, markers, NO, summary.targetVersion, summary.targetBuild, YES)) {
                [paths addObject:summary.path];
            }
        }
    }
    return [paths copy];
}

NSSet<NSString *> *LCUpdaterAutoDeleteHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers) {
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    for (LCUpdaterPendingHandoffSummary *summary in pending ?: @[]) {
        if (summary.path.length == 0 ||
            summary.bundleIdentifier.length == 0 ||
            !summary.handoffDate) {
            continue;
        }
        // Every marker that proves this handoff: succeeded,
        // exact actual target, installed at or after the
        // handoff. Any ONE proof no blocker could have produced
        // makes the handoff eligible. A blocker is another
        // same-bundle (case-insensitive) handoff, or a
        // bundle-less one that could belong to any bundle,
        // handed off at or before that marker: a blocker handed
        // off after the marker cannot have produced it, so a
        // later (e.g. backup-linked, undecayed) handoff never
        // deadlocks a confirmation that predates it.
        for (LCUpdaterInstalledAppMarker *proof in markers ?: @[]) {
            if (!proof.installationSucceeded ||
                !proof.installationDate ||
                [proof.installationDate
                    compare:summary.handoffDate] ==
                    NSOrderedAscending ||
                !LCUpdaterMarkerBundleMatches(
                    proof, summary.bundleIdentifier) ||
                !LCUpdaterMarkerMatchesTargetVersion(
                    summary.targetVersion, summary.targetBuild,
                    proof.installedVersion,
                    proof.installedBuild)) {
                continue;
            }
            BOOL blocked = NO;
            for (LCUpdaterPendingHandoffSummary *other in pending) {
                if (other == summary ||
                    other.path.length == 0 ||
                    !other.handoffDate ||
                    [other.handoffDate
                        compare:proof.installationDate] ==
                        NSOrderedDescending) {
                    continue;
                }
                if (other.bundleIdentifier.length == 0 ||
                    [other.bundleIdentifier
                        caseInsensitiveCompare:
                            summary.bundleIdentifier] ==
                        NSOrderedSame) {
                    // A blocker whose recorded actual target
                    // cannot have produced this proof marker
                    // (a known different version, or two known
                    // different builds) does not block: a
                    // cancelled different-version handoff —
                    // retained indefinitely while backup-linked —
                    // must not deadlock keep-0 cleanup of the
                    // version that did install. Possibility
                    // semantics, not the strict match: an
                    // unknown target version/build could still
                    // be this install and still blocks (fail
                    // closed), as in the alias/backup ambiguity
                    // rules.
                    if (!LCUpdaterTargetCouldMatchMarker(
                            other.targetVersion, other.targetBuild,
                            proof.installedVersion,
                            proof.installedBuild)) {
                        continue;
                    }
                    // Co-proven retained blocker: itself finished
                    // and proven by this same marker, so both
                    // archives are copies of the installed
                    // version and keep 0 deletes both instead of
                    // each blocking the other past grace.
                    if (other.ambiguousFinished &&
                        LCUpdaterMarkerBundleMatches(
                            proof, other.bundleIdentifier) &&
                        LCUpdaterMarkerMatchesTargetVersion(
                            other.targetVersion, other.targetBuild,
                            proof.installedVersion,
                            proof.installedBuild)) {
                        continue;
                    }
                    blocked = YES;
                    break;
                }
            }
            if (!blocked) {
                [paths addObject:summary.path];
                break;
            }
        }
    }
    return [paths copy];
}

NSDate *LCUpdaterEarliestProvenMarkerDate(
    NSString *bundleIdentifier,
    NSString *targetVersion,
    NSString *targetBuild,
    NSDate *notBefore,
    NSArray<LCUpdaterInstalledAppMarker *> *markers) {
    NSDate *earliest = nil;
    for (LCUpdaterInstalledAppMarker *marker in markers ?: @[]) {
        if (!marker.installationSucceeded ||
            !marker.installationDate ||
            (notBefore &&
             [marker.installationDate compare:notBefore] ==
                 NSOrderedAscending) ||
            !LCUpdaterMarkerBundleMatches(
                marker, bundleIdentifier) ||
            !LCUpdaterMarkerMatchesTargetVersion(
                targetVersion, targetBuild,
                marker.installedVersion, marker.installedBuild)) {
            continue;
        }
        if (!earliest ||
            [marker.installationDate compare:earliest] ==
                NSOrderedAscending) {
            earliest = marker.installationDate;
        }
    }
    return earliest;
}

BOOL LCUpdaterHandoffCreatesBackupAmbiguity(
    LCUpdaterPendingHandoffSummary *summary,
    NSString *backupBundleIdentifier,
    NSString *recordTargetVersion,
    NSString *recordTargetBuild,
    BOOL targetIsActual,
    NSDate *proofMarkerDate,
    BOOL summaryIsLinkedFlow,
    BOOL summaryBackupLinked) {
    if (!summary || !summary.handoffDate || summaryIsLinkedFlow) {
        return NO;
    }
    if (proofMarkerDate &&
        [summary.handoffDate compare:proofMarkerDate] ==
            NSOrderedDescending) {
        // Handed off after the marker that proves this record's
        // install: it cannot have produced that marker, however
        // long its own (backup-linked) retention lasts.
        return NO;
    }
    if (summary.bundleIdentifier.length == 0) {
        // Unidentified: could belong to any bundle, unless it is
        // itself a flagged backup's handoff.
        return !summaryBackupLinked;
    }
    NSString *backupBundle =
        LCUpdaterTrimmedBundleID(backupBundleIdentifier);
    if (backupBundle.length == 0 ||
        [summary.bundleIdentifier
            caseInsensitiveCompare:backupBundle] !=
            NSOrderedSame) {
        return NO;
    }
    // A sibling flow to a different target version/build does
    // not block this record; an unknown target on either side,
    // or a record target that is only the declared tag, could
    // still be this install.
    if (!targetIsActual ||
        summary.targetVersion.length == 0 ||
        recordTargetVersion.length == 0) {
        return YES;
    }
    NSString *summaryBuild = nil;
    NSString *recordBuild = nil;
    return LCUpdaterCleanVersionsEqual(
               summary.targetVersion, summary.targetBuild,
               recordTargetVersion, recordTargetBuild, YES,
               &summaryBuild, &recordBuild) &&
        (!summaryBuild.length || !recordBuild.length ||
         [summaryBuild isEqualToString:recordBuild]);
}

/// Age of a handoff record with its start clamped to now:
/// a future handoffDate (clock skew / restored backup) counts
/// as just handed off (age 0), never as a negative age that
/// satisfies every "< limit" test even at a zero limit. But
/// the clamp is stateless — re-clamping on every check would
/// keep a far-future record at age 0 until the clock reaches
/// it, protecting the archive (and blocking keep 0) for
/// years. Futurity beyond the longest handoff window (24 h)
/// is a corrupt record, not skew: it reads as long expired.
static NSTimeInterval LCUpdaterHandoffClampedAge(
    NSDate *handoffDate, NSDate *now) {
    NSTimeInterval futurity =
        [handoffDate timeIntervalSinceDate:now];
    if (futurity > 24 * 60 * 60) {
        return HUGE_VAL;
    }
    NSDate *start = futurity > 0 ? now : handoffDate;
    return [now timeIntervalSinceDate:start];
}

BOOL LCUpdaterHandoffCountsForAmbiguity(
    NSDate *handoffDate,
    NSString *bundleIdentifier,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval) {
    if (!handoffDate || !now) {
        return NO;
    }
    NSTimeInterval age =
        LCUpdaterHandoffClampedAge(handoffDate, now);
    BOOL identified =
        LCUpdaterTrimmedBundleID(bundleIdentifier).length > 0;
    NSTimeInterval limit = protectionInterval +
        (identified ? MAX(0, graceInterval) : 0);
    return age <= limit;
}

NSSet<NSString *> *LCUpdaterHandoffPathsProvenInstalledByMarkers(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers) {
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    for (LCUpdaterPendingHandoffSummary *summary in pending ?: @[]) {
        if (summary.path.length == 0 ||
            summary.bundleIdentifier.length == 0 ||
            !summary.handoffDate ||
            summary.targetVersion.length == 0) {
            continue;
        }
        if (LCUpdaterInstallHandoffMatches(
                summary.bundleIdentifier, summary.handoffDate,
                markers, YES, summary.targetVersion,
                summary.targetBuild, YES)) {
            [paths addObject:summary.path];
        }
    }
    return [paths copy];
}

static NSSet<NSString *> *LCUpdaterUniquelyProvenPathsGroupedBy(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers,
    NSTimeInterval maxInstallDelay,
    BOOL groupBySourceKey) {
    NSMutableSet<NSString *> *eligible = [NSMutableSet set];
    if (maxInstallDelay < 0) {
        return [eligible copy];
    }
    for (LCUpdaterPendingHandoffSummary *summary in pending ?: @[]) {
        if (summary.path.length == 0 ||
            summary.bundleIdentifier.length == 0 ||
            !summary.handoffDate ||
            summary.targetVersion.length == 0 ||
            (groupBySourceKey ? summary.sourceKey.length == 0
                              : summary.aliasKey.length == 0)) {
            continue;
        }
        // Every marker that proves this handoff's origin:
        // finished (installationDate written; dontSign /
        // signing-failed installs still came from this
        // source, and alias/bind attribution is about origin,
        // not usability — backup release and auto-delete
        // keep their own succeeded-marker gates), exact
        // actual target, inside the attribution window. Any ONE unambiguous proof makes the handoff
        // eligible — an earlier proof that another handoff
        // could also have produced must not block a later proof
        // only this handoff can explain (e.g. two installs of
        // the same version, the second after the other
        // handoff's window closed).
        for (LCUpdaterInstalledAppMarker *proof in markers ?: @[]) {
            if (!proof.installationDate ||
                !LCUpdaterMarkerBundleMatches(
                    proof, summary.bundleIdentifier)) {
                continue;
            }
            NSTimeInterval delay =
                [proof.installationDate
                    timeIntervalSinceDate:summary.handoffDate];
            if (delay < 0 || delay > maxInstallDelay) {
                continue;
            }
            if (!LCUpdaterMarkerMatchesTargetVersion(
                    summary.targetVersion, summary.targetBuild,
                    proof.installedVersion,
                    proof.installedBuild)) {
                continue;
            }
            // Uniqueness for this proof: any other handoff that
            // could have produced this marker blocks recording
            // unless it attributes to the identical alias key.
            BOOL ambiguous = NO;
            for (LCUpdaterPendingHandoffSummary *other in pending) {
                if (other == summary || !other.handoffDate) {
                    continue;
                }
                NSTimeInterval otherDelay =
                    [proof.installationDate
                        timeIntervalSinceDate:other.handoffDate];
                if (otherDelay < 0 ||
                    otherDelay > maxInstallDelay) {
                    continue;
                }
                if (other.bundleIdentifier.length > 0 &&
                    !LCUpdaterMarkerBundleMatches(
                        proof, other.bundleIdentifier)) {
                    continue;
                }
                BOOL couldProduce =
                    LCUpdaterTargetCouldMatchMarker(
                        other.targetVersion, other.targetBuild,
                        proof.installedVersion,
                        proof.installedBuild);
                if (!couldProduce) {
                    continue;
                }
                NSString *otherKey = groupBySourceKey
                    ? other.sourceKey : other.aliasKey;
                NSString *summaryKey = groupBySourceKey
                    ? summary.sourceKey : summary.aliasKey;
                if (![otherKey isEqualToString:summaryKey]) {
                    ambiguous = YES;
                    break;
                }
            }
            if (!ambiguous) {
                [eligible addObject:summary.path];
                break;
            }
        }
    }
    return [eligible copy];
}
NSSet<NSString *> *LCUpdaterUniquelyProvenHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers,
    NSTimeInterval maxInstallDelay) {
    return LCUpdaterUniquelyProvenPathsGroupedBy(
        pending, markers, maxInstallDelay, NO);
}
NSSet<NSString *> *LCUpdaterUniquelyProvenSourceHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers,
    NSTimeInterval maxInstallDelay) {
    return LCUpdaterUniquelyProvenPathsGroupedBy(
        pending, markers, maxInstallDelay, YES);
}

/// YES only when `candidateVersion`/`candidateBuild` is known,
/// comparable with the backup's actual version, and strictly
/// newer than it. Unknown or incomparable versions fail closed:
/// a rollback/reinstall of the backup version (equal), an older
/// install, or an unversioned marker must never release (and,
/// at keep 0, delete) the backup.
static BOOL LCUpdaterVersionStrictlyNewerThanBackup(
    NSString *candidateVersion, NSString *candidateBuild,
    NSString *backupVersion, NSString *backupBuild) {
    NSString *candidate = [candidateVersion
        isKindOfClass:[NSString class]]
        ? [candidateVersion stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    NSString *backup = [backupVersion isKindOfClass:[NSString class]]
        ? [backupVersion stringByTrimmingCharactersInSet:
              [NSCharacterSet whitespaceAndNewlineCharacterSet]]
        : nil;
    if (!candidate.length || !backup.length ||
        !LCUpdaterVersionsAreComparable(backup, candidate)) {
        return NO;
    }
    return LCUpdaterVersionIsOlder(backup, backupBuild,
                                   candidate, candidateBuild);
}

BOOL LCUpdaterHandedInstallSupersededByMarkers(
    NSString *bundleIdentifier,
    NSDate *handoffDate,
    NSString *targetVersion,
    NSString *targetBuild,
    BOOL targetIsActual,
    NSString *backupVersion,
    NSString *backupBuild,
    NSArray<LCUpdaterInstalledAppMarker *> *markers,
    NSArray<LCUpdaterPendingHandoffSummary *> *newerEvidence) {
    if (!handoffDate ||
        LCUpdaterTrimmedBundleID(bundleIdentifier).length == 0) {
        return NO;
    }
    for (LCUpdaterInstalledAppMarker *marker in markers ?: @[]) {
        if (!marker.installationSucceeded ||
            !marker.installationDate ||
            !LCUpdaterMarkerBundleMatches(marker, bundleIdentifier) ||
            [marker.installationDate compare:handoffDate] !=
                NSOrderedDescending) {
            continue;
        }
        if (targetIsActual &&
            !LCUpdaterTargetCouldMatchMarker(
                targetVersion, targetBuild,
                marker.installedVersion, marker.installedBuild) &&
            LCUpdaterVersionStrictlyNewerThanBackup(
                marker.installedVersion, marker.installedBuild,
                backupVersion, backupBuild)) {
            return YES;
        }
        for (LCUpdaterPendingHandoffSummary *evidence in
             newerEvidence ?: @[]) {
            if (!evidence.handoffDate ||
                evidence.targetVersion.length == 0 ||
                [evidence.handoffDate compare:handoffDate] !=
                    NSOrderedDescending ||
                !LCUpdaterMarkerBundleMatches(
                    marker, evidence.bundleIdentifier) ||
                [marker.installationDate
                    compare:evidence.handoffDate] ==
                    NSOrderedAscending) {
                continue;
            }
            // Evidence for the SAME target as this record is
            // that install confirming, never a later install
            // superseding it: treating a co-proven same-target
            // handoff as supersession dropped the first
            // handoff (stranding its keep-0 archive) instead of
            // letting both confirm and delete.
            NSString *recordSuffixBuild = nil;
            NSString *recordClean =
                LCUpdaterCleanVersionString(targetVersion,
                                            &recordSuffixBuild);
            NSString *evidenceSuffixBuild = nil;
            NSString *evidenceClean =
                LCUpdaterCleanVersionString(
                    evidence.targetVersion, &evidenceSuffixBuild);
            NSString *recordBuild = [targetBuild
                isKindOfClass:[NSString class]]
                ? [targetBuild stringByTrimmingCharactersInSet:
                      [NSCharacterSet
                          whitespaceAndNewlineCharacterSet]]
                : nil;
            if (!recordBuild.length) {
                recordBuild = recordSuffixBuild;
            }
            NSString *evidenceBuild = [evidence.targetBuild
                isKindOfClass:[NSString class]]
                ? [evidence.targetBuild
                      stringByTrimmingCharactersInSet:
                          [NSCharacterSet
                              whitespaceAndNewlineCharacterSet]]
                : nil;
            if (!evidenceBuild.length) {
                evidenceBuild = evidenceSuffixBuild;
            }
            BOOL sameTarget = recordClean.length &&
                evidenceClean.length &&
                [recordClean caseInsensitiveCompare:evidenceClean] ==
                    NSOrderedSame &&
                !(recordBuild.length && evidenceBuild.length &&
                  ![recordBuild isEqualToString:evidenceBuild]);
            if (sameTarget) {
                continue;
            }
            if (LCUpdaterMarkerMatchesTargetVersion(
                    evidence.targetVersion, evidence.targetBuild,
                    marker.installedVersion,
                    marker.installedBuild) &&
                LCUpdaterVersionStrictlyNewerThanBackup(
                    evidence.targetVersion, evidence.targetBuild,
                    backupVersion, backupBuild)) {
                return YES;
            }
        }
    }
    return NO;
}

BOOL LCUpdaterExpiredHandoffFallsThrough(
    NSUInteger keepCount,
    BOOL completed,
    BOOL autoDeleteEligible) {
    // A completed handoff always falls through so a deferred
    // (busy) keep-0 delete retries — and a keep-count increase
    // releases it — instead of stranding at expiry. An
    // uncompleted keep-0 handoff falls through only when its
    // success is confirmed and uniquely attributed.
    return completed || (keepCount == 0 && autoDeleteEligible);
}

BOOL LCUpdaterHandoffFinalMarkerScanPending(
    NSDate *handoffDate,
    NSString *bundleIdentifier,
    NSDate *now,
    NSDate *lastMarkerScanDate,
    NSTimeInterval attributionWindow,
    BOOL eligible) {
    if (!eligible || !handoffDate || !now ||
        attributionWindow < 0 ||
        LCUpdaterTrimmedBundleID(bundleIdentifier).length == 0) {
        return NO;
    }
    // Future handoffDate clamps to now (see
    // LCUpdaterHandoffClampedAge): the attribution window
    // runs from now, not from a future start that would
    // defer the final scan until the clock catches up.
    // Futurity beyond 24 h is corrupt, not skew: the window
    // counts as already ended so the final scan runs instead
    // of being deferred on every check.
    NSTimeInterval futurity =
        [handoffDate timeIntervalSinceDate:now];
    NSDate *start = futurity > 24 * 60 * 60
        ? [now dateByAddingTimeInterval:-attributionWindow - 1]
        : (futurity > 0 ? now : handoffDate);
    NSDate *windowEnd =
        [start dateByAddingTimeInterval:attributionWindow];
    if ([now compare:windowEnd] == NSOrderedAscending) {
        return NO;
    }
    return !lastMarkerScanDate ||
        [lastMarkerScanDate compare:windowEnd] ==
            NSOrderedAscending;
}

BOOL LCUpdaterShouldRetainAmbiguousFinishedHandoff(
    NSUInteger keepCount,
    BOOL finished,
    BOOL ambiguousFinished,
    BOOL autoDeleteEligible,
    NSDate *handoffDate,
    NSString *bundleIdentifier,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval,
    BOOL blockerStillCounts) {
    if (keepCount != 0 || !finished || !ambiguousFinished ||
        autoDeleteEligible || !handoffDate || !now ||
        LCUpdaterTrimmedBundleID(bundleIdentifier).length == 0) {
        return NO;
    }
    // Bounded retry: inside this handoff's own protection +
    // grace window only. A blocker that still counts past
    // the window (e.g. backup-linked) must not defer the
    // finished delete forever; past the window keep 0
    // deletes regardless of attribution.
    (void)blockerStillCounts;
    return LCUpdaterHandoffCountsForAmbiguity(
        handoffDate, bundleIdentifier, now,
        protectionInterval, graceInterval);
}

BOOL LCUpdaterHandoffProtectsCommitDestination(
    NSDate *handoffDate,
    NSString *bundleIdentifier,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval,
    BOOL completed,
    BOOL backupLinked,
    BOOL finalScanPending,
    BOOL ambiguousFinished) {
    if (completed || backupLinked || finalScanPending ||
        ambiguousFinished) {
        // A retained record still acts on this exact path: a
        // completed record's deferred keep-0 delete, a
        // backup-linked record's confirmation reading the update
        // archive, a final boundary scan, or an ambiguous
        // finished record's retry delete would all hit the new
        // bytes a same-slot re-download committed over it.
        return YES;
    }
    return LCUpdaterHandoffCountsForAmbiguity(
        handoffDate, bundleIdentifier, now,
        protectionInterval, graceInterval);
}

BOOL LCUpdaterShouldRetainExpiredHandoff(
    NSDate *handoffDate,
    NSString *bundleIdentifier,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval,
    NSUInteger keepCount,
    BOOL aliasPending,
    BOOL backupLinked,
    BOOL sameBundleBackup,
    BOOL provenInstalled,
    BOOL finalScanPending,
    BOOL ambiguousAutoDeletePending,
    BOOL installStillProtected) {
    if (ambiguousAutoDeletePending) {
        // Proven installed but keep-0 auto-delete still blocked
        // by ambiguity: retain for the retry (bounded by
        // LCUpdaterShouldRetainAmbiguousFinishedHandoff) instead
        // of stranding the archive.
        return YES;
    }
    if (provenInstalled) {
        // The marker proves the target installed; the record no
        // longer creates ambiguity and is dropped outright.
        return NO;
    }
    if (aliasPending || finalScanPending ||
        installStillProtected) {
        // installStillProtected: the IPA may still be waiting
        // on LiveContainer's replace prompt; dropping the
        // record here would let prune delete it mid-wait.
        return YES;
    }
    BOOL identified =
        LCUpdaterTrimmedBundleID(bundleIdentifier).length > 0;
    if (!identified) {
        // Unidentified records are never retained past the
        // protection window (alias/final-scan retention above
        // already requires identification to be useful).
        return NO;
    }
    if (backupLinked) {
        return YES;
    }
    if (!LCUpdaterHandoffCountsForAmbiguity(
            handoffDate, bundleIdentifier, now,
            protectionInterval, graceInterval)) {
        return NO;
    }
    // Inside the grace window: keep-0 handoffs are retained so a
    // confirmation observed after protection expiry can still
    // auto-delete, and same-bundle handoffs are retained while
    // they still create backup attribution ambiguity.
    return keepCount == 0 || sameBundleBackup;
}

BOOL LCUpdaterHandoffSummaryMatchesBackupRecord(
    LCUpdaterPendingHandoffSummary *summary,
    NSString *backupFile,
    NSString *backupDesignation,
    NSString *bundleIdentifier,
    NSDate *handoffDate,
    NSString *targetVersion,
    NSString *targetBuild,
    BOOL targetIsActual) {
    if (!summary || !summary.handoffDate || !handoffDate ||
        summary.bundleIdentifier.length == 0 ||
        LCUpdaterTrimmedBundleID(bundleIdentifier).length == 0 ||
        [LCUpdaterTrimmedBundleID(summary.bundleIdentifier)
            caseInsensitiveCompare:
                LCUpdaterTrimmedBundleID(bundleIdentifier)] !=
            NSOrderedSame) {
        return NO;
    }
    if ([summary.handoffDate timeIntervalSinceDate:handoffDate] <
        -1.0) {
        return NO;
    }
    if (backupDesignation.length > 0) {
        if (![summary.backupDesignation
                isEqualToString:backupDesignation]) {
            return NO;
        }
        if (backupFile.length > 0 &&
            ![summary.backupFile
                  .precomposedStringWithCanonicalMapping
                  .lowercaseString
                isEqualToString:backupFile
                    .precomposedStringWithCanonicalMapping
                    .lowercaseString]) {
            return NO;
        }
    } else {
        // Synthetic legacy record: the shared handoff timestamp
        // is the linkage (the stamp copies the handoff date).
        if (fabs([summary.handoffDate
                     timeIntervalSinceDate:handoffDate]) > 1.0) {
            return NO;
        }
        if (summary.backupFile.length > 0 &&
            backupFile.length > 0 &&
            ![summary.backupFile
                  .precomposedStringWithCanonicalMapping
                  .lowercaseString
                isEqualToString:backupFile
                    .precomposedStringWithCanonicalMapping
                    .lowercaseString]) {
            return NO;
        }
    }
    if (targetIsActual && targetVersion.length > 0) {
        NSString *summaryBuild = nil;
        NSString *wantedBuild = nil;
        if (summary.targetVersion.length == 0 ||
            !LCUpdaterCleanVersionsEqual(
                summary.targetVersion, summary.targetBuild,
                targetVersion, targetBuild, YES,
                &summaryBuild, &wantedBuild)) {
            return NO;
        }
        if (wantedBuild.length > 0 &&
            ![summaryBuild isEqualToString:wantedBuild]) {
            return NO;
        }
    }
    return YES;
}

BOOL LCUpdaterKeepZeroArchiveMatchesInstalled(
    NSString *declaredBundleIdentifier,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *actualBundleIdentifier,
    NSString *actualVersion,
    NSString *actualBuild,
    NSString *installedBundleIdentifier,
    NSString *installedVersion,
    NSString *installedBuild,
    BOOL installationSucceeded) {
    if (!installationSucceeded) {
        return NO;
    }
    NSString *actualBundle =
        LCUpdaterTrimmedBundleID(actualBundleIdentifier);
    NSString *version = [actualVersion
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *build = [actualBuild
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // Any known actual field makes the actual identity
    // authoritative: a known actual build (999) with an
    // unreadable actual version must not fall back to the
    // declared version/build and prune the rollback copy.
    // Declared fallback is only for a fully unreadable
    // package (no actual bundle, version or build).
    BOOL actualAuthoritative = actualBundle.length > 0 ||
        version.length > 0 || build.length > 0;
    NSString *bundle = actualBundle;
    if (!actualAuthoritative) {
        bundle = LCUpdaterTrimmedBundleID(declaredBundleIdentifier);
        version = [declaredVersion
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        build = [declaredBuild
            stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    }
    NSString *installedBundle =
        LCUpdaterTrimmedBundleID(installedBundleIdentifier);
    if (!bundle.length || !installedBundle.length ||
        [bundle caseInsensitiveCompare:installedBundle] !=
            NSOrderedSame) {
        return NO;
    }
    // Clean comparison: an archive recorded as "v1.2" or
    // "1.2 (45)" is the installed "1.2" (build 45). The
    // installed side keeps its parenthesised tail as
    // part of the version (marker rule), so only the
    // archive side strips the build suffix.
    NSString *archiveBuild = nil;
    NSString *installedBuildTrimmed = nil;
    if (!version.length ||
        !LCUpdaterCleanVersionsEqual(
            version, build, installedVersion, installedBuild,
            NO, &archiveBuild, &installedBuildTrimmed)) {
        return NO;
    }
    build = archiveBuild;
    if (actualAuthoritative) {
        // The archive's actual identity is authoritative: an
        // actual build unknown on one side matches only an
        // unknown build on the other. Version-only matching
        // deleted a different build's rollback copy at keep 0
        // (global review 2026-12-26). The declared fallback
        // below stays lenient: a source tag without a build
        // says nothing about the package's build.
        if (!build.length || !installedBuildTrimmed.length) {
            return !build.length && !installedBuildTrimmed.length;
        }
        return [build isEqualToString:installedBuildTrimmed];
    }
    return !build.length || !installedBuildTrimmed.length ||
        [build isEqualToString:installedBuildTrimmed];
}

BOOL LCUpdaterKeepZeroShouldPruneArchive(
    BOOL preUpdateBackup,
    BOOL protectedHandoff,
    BOOL isExceptPath,
    BOOL referencedByPendingOutcome,
    BOOL matchesInstalled,
    BOOL confirmPresenting,
    BOOL installedAfterPendingOutcome,
    BOOL inFlightExempt,
    BOOL aliasPending) {
    if (preUpdateBackup || protectedHandoff || isExceptPath ||
        confirmPresenting || inFlightExempt || aliasPending) {
        return NO;
    }
    if (referencedByPendingOutcome &&
        !(matchesInstalled && installedAfterPendingOutcome)) {
        // Confirm awaiting notification tap keeps its IPA.
        // Matching the installed copy alone does not stale it
        // (reinstall of the same version): only a marker
        // written after the pending outcome was created proves
        // the user installed it another way meanwhile.
        return NO;
    }
    return YES;
}

BOOL LCUpdaterHandoffArchivePruneProtected(
    NSDate *handoffDate,
    BOOL completed,
    BOOL ambiguousFinished,
    BOOL finishedMarker,
    NSDate *now,
    NSTimeInterval protectionInterval,
    NSTimeInterval graceInterval,
    BOOL installInProgress) {
    if (!handoffDate || !now || finishedMarker) {
        return NO;
    }
    if ((completed || ambiguousFinished) && !installInProgress) {
        // The delete is owed / the install already finished:
        // no prune protection. A same-path reinstall in
        // progress is the exception: the merged completed/
        // ambiguous state describes the EARLIER install, and
        // LiveContainer may still be reading the file for
        // the new one.
        return NO;
    }
    NSTimeInterval age =
        LCUpdaterHandoffClampedAge(handoffDate, now);
    return age < protectionInterval + graceInterval;
}

NSSet<NSString *> *LCUpdaterAmbiguousFinishedHandoffPaths(
    NSArray<LCUpdaterPendingHandoffSummary *> *pending,
    NSArray<LCUpdaterInstalledAppMarker *> *markers) {
    NSMutableSet<NSString *> *paths = [NSMutableSet set];
    for (LCUpdaterPendingHandoffSummary *summary in pending ?: @[]) {
        if (summary.path.length == 0 ||
            summary.bundleIdentifier.length == 0 ||
            !summary.handoffDate) {
            continue;
        }
        BOOL finished = NO;
        BOOL unambiguous = NO;
        for (LCUpdaterInstalledAppMarker *marker in markers ?: @[]) {
            if (!marker.installationDate ||
                [marker.installationDate
                    compare:summary.handoffDate] ==
                    NSOrderedAscending ||
                !LCUpdaterMarkerBundleMatches(
                    marker, summary.bundleIdentifier) ||
                !LCUpdaterMarkerMatchesTargetVersion(
                    summary.targetVersion, summary.targetBuild,
                    marker.installedVersion,
                    marker.installedBuild)) {
                continue;
            }
            finished = YES;
            BOOL blocked = NO;
            for (LCUpdaterPendingHandoffSummary *other in pending) {
                if (other == summary || other.path.length == 0 ||
                    !other.handoffDate ||
                    [other.handoffDate
                        compare:marker.installationDate] ==
                        NSOrderedDescending) {
                    continue;
                }
                if (other.bundleIdentifier.length > 0 &&
                    [other.bundleIdentifier
                        caseInsensitiveCompare:
                            summary.bundleIdentifier] !=
                        NSOrderedSame) {
                    continue;
                }
                if (!LCUpdaterTargetCouldMatchMarker(
                        other.targetVersion, other.targetBuild,
                        marker.installedVersion,
                        marker.installedBuild)) {
                    continue;
                }
                blocked = YES;
                break;
            }
            if (!blocked) {
                unambiguous = YES;
                break;
            }
        }
        if (finished && !unambiguous) {
            [paths addObject:summary.path];
        }
    }
    return [paths copy];
}

BOOL LCUpdaterKeepZeroFinishedHandoffShouldDelete(
    NSUInteger keepCount,
    BOOL finished) {
    return keepCount == 0 && finished;
}

BOOL LCUpdaterShouldAutoDeleteAfterInstall(
    NSUInteger keepCount,
    BOOL installSucceeded,
    BOOL fileBusy) {
    return keepCount == 0 && installSucceeded && !fileBusy;
}

LCUpdaterArchiveIndexFingerprintAction
LCUpdaterArchiveIndexFingerprintActionFor(BOOL fileExists,
                                         BOOL hasFingerprint,
                                         BOOL fingerprintMatches,
                                         BOOL recordedSizeMatches) {
    if (!fileExists || !recordedSizeMatches) {
        return LCUpdaterArchiveIndexFingerprintDropEntry;
    }
    if (!hasFingerprint) {
        return LCUpdaterArchiveIndexFingerprintAdopt;
    }
    return fingerprintMatches
        ? LCUpdaterArchiveIndexFingerprintKeep
        : LCUpdaterArchiveIndexFingerprintDropEntry;
}

BOOL LCUpdaterAutoDeleteShouldRetry(
    LCUpdaterArchiveDeleteFailure failure, NSUInteger attemptsSoFar) {
    if (failure == LCUpdaterArchiveDeleteFailureNone ||
        failure == LCUpdaterArchiveDeleteFailureNotFound) {
        return NO;
    }
    return attemptsSoFar < 20;
}

NSTimeInterval LCUpdaterAutoDeleteRetryBackoff(
    NSUInteger attemptsSoFar) {
    NSTimeInterval backoff = 1.5;
    for (NSUInteger i = 0; i < attemptsSoFar && backoff < 60.0; i++) {
        backoff *= 2.0;
    }
    return MIN(backoff, 60.0);
}

LCUpdaterArchiveDeleteFailure LCUpdaterClassifyArchiveDeleteError(NSError *error) {
    if (![error isKindOfClass:[NSError class]]) {
        return LCUpdaterArchiveDeleteFailureOther;
    }
    NSError *current = error;
    for (NSUInteger depth = 0; current && depth < 4; depth++) {
        if ([current.domain isEqualToString:NSPOSIXErrorDomain]) {
            switch (current.code) {
                case ENOENT:
                case ENOTDIR:
                    return LCUpdaterArchiveDeleteFailureNotFound;
                case EBUSY:
                case EAGAIN:
#ifdef ETXTBSY
                case ETXTBSY:
#endif
                    return LCUpdaterArchiveDeleteFailureBusy;
                case EPERM:
                    // Internal containment/identity/swap code
                    // (see the enum): never a permissions
                    // problem the user can fix.
                    return LCUpdaterArchiveDeleteFailureIdentityMismatch;
                case EACCES:
                case EROFS:
                    return LCUpdaterArchiveDeleteFailurePermissionDenied;
                default:
                    break;
            }
        } else if ([current.domain isEqualToString:NSCocoaErrorDomain]) {
            if (current.code == NSFileNoSuchFileError || current.code == NSFileReadNoSuchFileError) {
                return LCUpdaterArchiveDeleteFailureNotFound;
            }
            if (current.code == NSFileWriteNoPermissionError ||
                current.code == NSFileReadNoPermissionError ||
                current.code == NSFileWriteVolumeReadOnlyError) {
                return LCUpdaterArchiveDeleteFailurePermissionDenied;
            }
            if (current.code == NSFileLockingError) {
                return LCUpdaterArchiveDeleteFailureBusy;
            }
        }
        id underlying = current.userInfo[NSUnderlyingErrorKey];
        current = [underlying isKindOfClass:[NSError class]] ? underlying : nil;
    }
    return LCUpdaterArchiveDeleteFailureOther;
}

NSDictionary<NSString *, NSNumber *> *
LCUpdaterArchiveExemptionsByPath(
    NSDictionary<NSNumber *, NSSet<NSString *> *> *pathsByReason) {
    NSMutableDictionary<NSString *, NSNumber *> *result =
        [NSMutableDictionary dictionary];
    if (![pathsByReason isKindOfClass:[NSDictionary class]]) {
        return [result copy];
    }
    for (id key in pathsByReason) {
        if (![key isKindOfClass:[NSNumber class]]) {
            continue;
        }
        NSUInteger reason = [(NSNumber *)key unsignedIntegerValue];
        if (reason == LCUpdaterArchiveExemptionNone) {
            continue;
        }
        id paths = pathsByReason[key];
        if (![paths isKindOfClass:[NSSet class]] &&
            ![paths isKindOfClass:[NSArray class]]) {
            continue;
        }
        for (id path in paths) {
            if (![path isKindOfClass:[NSString class]] ||
                [(NSString *)path length] == 0) {
                continue;
            }
            NSUInteger mask =
                result[path].unsignedIntegerValue | reason;
            result[path] = @(mask);
        }
    }
    return [result copy];
}

NSDate *LCUpdaterNextExemptionExpiry(
    NSArray<NSDate *> *expiries, NSDate *now) {
    if (!now) {
        return nil;
    }
    NSDate *next = nil;
    for (id expiry in expiries ?: @[]) {
        if (![expiry isKindOfClass:[NSDate class]] ||
            [(NSDate *)expiry timeIntervalSinceDate:now] <= 0) {
            continue;
        }
        if (!next || [(NSDate *)expiry compare:next] ==
                         NSOrderedAscending) {
            next = expiry;
        }
    }
    return next;
}

BOOL LCUpdaterHasExpiredExemption(
    NSArray<NSDate *> *expiries, NSDate *now) {
    if (!now) {
        return NO;
    }
    for (id expiry in expiries ?: @[]) {
        if ([expiry isKindOfClass:[NSDate class]] &&
            [(NSDate *)expiry timeIntervalSinceDate:now] <= 0) {
            return YES;
        }
    }
    return NO;
}

BOOL LCUpdaterAliasRecordPending(
    BOOL aliasRecorded,
    NSString *sourceKey,
    NSString *assetKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *targetVersion,
    NSString *targetBuild,
    NSDate *handoffDate,
    NSDate *now,
    NSTimeInterval attributionWindow) {
    if (aliasRecorded || !sourceKey.length || !assetKey.length ||
        !declaredVersion.length || !targetVersion.length ||
        !handoffDate || !now) {
        return NO;
    }
    NSString *declaredEffectiveBuild = nil;
    NSString *targetEffectiveBuild = nil;
    BOOL versionDiffers = !LCUpdaterCleanVersionsEqual(
        declaredVersion, declaredBuild,
        targetVersion, targetBuild, YES,
        &declaredEffectiveBuild, &targetEffectiveBuild);
    BOOL buildDiffers = declaredEffectiveBuild.length &&
        ![declaredEffectiveBuild
            isEqualToString:targetEffectiveBuild ?: @""];
    if (!versionDiffers && !buildDiffers) {
        return NO;
    }
    return LCUpdaterHandoffClampedAge(handoffDate, now) <
        attributionWindow;
}

BOOL LCUpdaterAliasPendingExempt(
    BOOL aliasRecorded,
    NSString *sourceKey,
    NSString *assetKey,
    NSString *declaredVersion,
    NSString *declaredBuild,
    NSString *targetVersion,
    NSString *targetBuild,
    NSDate *handoffDate,
    NSDate *now,
    NSTimeInterval attributionWindow,
    BOOL completed,
    BOOL finished) {
    if (completed || finished) {
        return NO;
    }
    return LCUpdaterAliasRecordPending(
        aliasRecorded, sourceKey, assetKey, declaredVersion,
        declaredBuild, targetVersion, targetBuild, handoffDate,
        now, attributionWindow);
}

NSTimeInterval LCUpdaterNextReconcileInterval(
    NSTimeInterval markerInterval,
    NSTimeInterval secondsUntilNextExpiry) {
    NSTimeInterval marker =
        (isfinite(markerInterval) && markerInterval > 0)
            ? markerInterval : 3600.0;
    NSTimeInterval expiry = isfinite(secondsUntilNextExpiry)
        ? secondsUntilNextExpiry : 3600.0;
    NSTimeInterval interval = MIN(marker, expiry);
    if (!(interval >= 1.0)) {
        return 1.0;
    }
    return MIN(interval, 3600.0);
}

BOOL LCUpdaterReconcileShouldPrune(
    BOOL force,
    BOOL pruneRetryDue,
    BOOL expiredExemption,
    BOOL retentionStateChanged,
    NSUInteger keepCount,
    NSUInteger archiveCount,
    BOOL overRetention) {
    if (!force && !pruneRetryDue && !expiredExemption &&
        !retentionStateChanged) {
        return NO;
    }
    if (keepCount == 0) {
        return archiveCount > 0;
    }
    return overRetention;
}

BOOL LCUpdaterRecordedSizeMatches(id recordedSize,
                                  int64_t currentSize) {
    // Absent (legacy/minimal entry) proves nothing: adopt.
    // Present-but-malformed (@0, @YES, @"x", @100.5, huge)
    // is not absent: it must drop the entry instead of
    // adopting the current fingerprint under a recorded
    // size that never validated.
    if (!recordedSize) {
        return YES;
    }
    if (!LCUpdaterConfigNumberIsValid(recordedSize)) {
        return NO;
    }
    double value = [(NSNumber *)recordedSize doubleValue];
    // (double)INT64_MAX rounds up to exactly 2^63, so the
    // bound must be >=: value == 2^63 passed a > test and
    // converting it to int64_t below was undefined behavior
    // (global review 2026-12-26).
    if (!(value > 0) || value != floor(value) ||
        value >= (double)INT64_MAX) {
        return NO;
    }
    return (int64_t)value == currentSize;
}

BOOL LCUpdaterCompletedDeleteBlockedByExemptions(
    NSUInteger exemptionReasons, BOOL pendingOutcomeStale) {
    NSUInteger reasons = exemptionReasons;
    if (pendingOutcomeStale) {
        reasons &= ~LCUpdaterArchiveExemptionPendingOutcome;
    }
    return reasons != 0;
}

NSDate *LCUpdaterExemptionRenewedExpiry(NSDate *expiry,
                                        NSDate *now,
                                        NSTimeInterval graceInterval,
                                        BOOL renew) {
    if (!expiry || !now || !renew || graceInterval <= 0) {
        return expiry;
    }
    NSDate *floorDate =
        [now dateByAddingTimeInterval:graceInterval];
    return [expiry compare:floorDate] == NSOrderedAscending
        ? floorDate : expiry;
}

NSTimeInterval LCUpdaterMarkerScanIntervalForAge(
    NSTimeInterval youngestAge) {
    if (youngestAge < 0 || youngestAge < 30.0) {
        return 1.0;
    }
    if (youngestAge < 300.0) {
        return 5.0;
    }
    if (youngestAge < 3600.0) {
        return 15.0;
    }
    if (youngestAge < 6 * 3600.0) {
        return 60.0;
    }
    return 300.0;
}

LCUpdaterHandoffMergeAliasDecision
LCUpdaterHandoffMergeAliasDecisionFor(
    BOOL existingAliasRecorded,
    NSString *existingAliasKey,
    NSString *newAliasKey,
    NSString *existingTargetVersion,
    NSString *existingTargetBuild,
    NSString *newTargetVersion,
    NSString *newTargetBuild) {
    if (!newAliasKey.length) {
        return existingAliasKey.length
            ? LCUpdaterHandoffMergeAliasAdoptExisting
            : LCUpdaterHandoffMergeAliasKeepNew;
    }
    if (!existingAliasKey.length ||
        ![existingAliasKey isEqualToString:newAliasKey]) {
        return LCUpdaterHandoffMergeAliasKeepNew;
    }
    if (!existingAliasRecorded) {
        return LCUpdaterHandoffMergeAliasKeepNew;
    }
    BOOL sameTarget =
        existingTargetVersion.length &&
        newTargetVersion.length &&
        [existingTargetVersion
            caseInsensitiveCompare:newTargetVersion] ==
            NSOrderedSame &&
        [(existingTargetBuild ?: @"")
            isEqualToString:newTargetBuild ?: @""];
    // Same asset, different actual target: a repack. The
    // recorded alias describes the old bytes; recording is
    // owed again so the proven reinstall overwrites/clears it.
    return sameTarget
        ? LCUpdaterHandoffMergeAliasAlreadyRecorded
        : LCUpdaterHandoffMergeAliasKeepNew;
}

LCUpdaterDownloadsReloadDecision
LCUpdaterDownloadsReloadDecisionFor(BOOL progressOnly, BOOL blocked) {
    if (progressOnly) {
        return LCUpdaterDownloadsReloadIgnoreProgress;
    }
    return blocked ? LCUpdaterDownloadsReloadMarkDirty
                   : LCUpdaterDownloadsReloadNow;
}
