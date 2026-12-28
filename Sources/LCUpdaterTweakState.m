// LCAppUpdater — Foundation-only state for tweak update sources and backups.

#import "LCUpdaterTweakState.h"
#import <ctype.h>
#import <dirent.h>
#import <errno.h>
#import <fcntl.h>
#import <limits.h>
#import <stdbool.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <sys/param.h>
#import <math.h>
#import <sys/stat.h>
#import <time.h>
#import <unistd.h>

static NSString *LCTweakStateSafeString(id value) {
    if ([value isKindOfClass:[NSString class]]) {
        return (NSString *)value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value stringValue];
    }
    return nil;
}

static NSDictionary *LCTweakStateSafeDictionary(id value) {
    return [value isKindOfClass:[NSDictionary class]] ? (NSDictionary *)value : nil;
}

static NSNumber *LCTweakStateSafeNumber(id value) {
    // Only consumer is headContentLength: a finite, non-negative
    // length. "inf"/"nan" strings and negative or non-finite
    // numbers (crafted registry/backup) are not lengths, and a
    // non-finite NSNumber is not a valid plist value to write
    // back into defaults.
    NSNumber *number = nil;
    if ([value isKindOfClass:[NSNumber class]]) {
        number = (NSNumber *)value;
    } else if ([value isKindOfClass:[NSString class]]) {
        NSScanner *scanner = [NSScanner scannerWithString:(NSString *)value];
        double parsed = 0;
        if ([scanner scanDouble:&parsed] && scanner.atEnd) {
            number = @(parsed);
        }
    }
    if (!number || !isfinite(number.doubleValue) ||
        number.doubleValue < 0 ||
        // m7: a huge finite value (1e308) passed and then
        // overflowed longLongValue at compare/display. No
        // content length approaches 2^62; reject beyond it
        // instead of clamping to a fabricated length.
        number.doubleValue > (double)(1LL << 62)) {
        return nil;
    }
    return number;
}

/// Name key: APFS is normalization-insensitive, so NFC/NFD
/// spellings are one file; lowercase alone treated twins as
/// distinct keys. Compose canonically, then fold case.
static NSString *LCTweakStateNameKey(NSString *name) {
    return [[name precomposedStringWithCanonicalMapping]
        lowercaseString] ?: @"";
}

/// Durability barrier: F_FULLFSYNC where the platform
/// offers it (plain fsync on Darwin may not reach the
/// platter, and fsync on an O_RDONLY directory fd fails
/// outright), fsync elsewhere.
static BOOL LCTweakFsyncFd(int fd) {
#if defined(F_FULLFSYNC)
    if (fcntl(fd, F_FULLFSYNC) == 0) {
        return YES;
    }
#endif
    return fsync(fd) == 0;
}

NSString *LCUpdaterRegistryKeyForPath(NSDictionary *registry,
                                      NSString *relativePath) {
    if (![registry isKindOfClass:[NSDictionary class]] ||
        !relativePath.length) {
        return nil;
    }
    if (registry[relativePath]) {
        return relativePath;
    }
    NSString *match = nil;
    NSString *wanted = LCTweakStateNameKey(relativePath);
    for (id key in registry) {
        if ([key isKindOfClass:[NSString class]] &&
            [LCTweakStateNameKey((NSString *)key)
                isEqualToString:wanted]) {
            if (match) {
                // Case/NFC double-key (cloud-sync merge, a
                // rename synced from another device): the
                // variants name one file on this filesystem.
                // Identical values are one binding spelled
                // twice — resolve deterministically instead
                // of dropping the binding. Divergent values
                // are a real conflict: never guess.
                if (![registry[match] isEqual:registry[key]]) {
                    return nil;
                }
                if ([(NSString *)key compare:match] ==
                        NSOrderedAscending) {
                    match = (NSString *)key;
                }
                continue;
            }
            match = (NSString *)key;
        }
    }
    return match;
}

BOOL LCUpdaterDeleteRegistryPathVariants(
        NSMutableDictionary *registry, NSString *relativePath) {
    if (![registry isKindOfClass:[NSMutableDictionary class]] ||
        !relativePath.length) {
        return NO;
    }
    NSString *targetKey = LCTweakStateNameKey(relativePath);
    BOOL changed = NO;
    for (id existing in registry.allKeys) {
        if ([existing isKindOfClass:[NSString class]] &&
            ![existing isEqualToString:relativePath] &&
            [LCTweakStateNameKey((NSString *)existing)
                isEqualToString:targetKey]) {
            [registry removeObjectForKey:existing];
            changed = YES;
        }
    }
    return changed;
}

static NSString *LCTweakStateBasenameKey(NSString *path) {
    NSString *name = path.lastPathComponent ?: @"";
    if ([name.lowercaseString hasSuffix:@".disabled"]) {
        name = [name substringToIndex:name.length - 9];
    }
    return LCTweakStateNameKey(name);
}

NSString *LCUpdaterRegistryUniqueBasenameKey(NSDictionary *registry,
                                             NSString *relativePath) {
    if (![registry isKindOfClass:[NSDictionary class]] ||
        !relativePath.length ||
        LCUpdaterRegistryKeyForPath(registry, relativePath)) {
        return nil;
    }
    NSString *wanted = LCTweakStateBasenameKey(relativePath);
    if (!wanted.length) {
        return nil;
    }
    NSString *selfKey = LCTweakStateNameKey(relativePath);
    NSString *match = nil;
    for (id key in registry) {
        if ([key isKindOfClass:[NSString class]] &&
            // A case/NFC variant of this very path is this
            // file's own binding, not a moved orphan.
            ![LCTweakStateNameKey((NSString *)key)
                isEqualToString:selfKey] &&
            [LCTweakStateBasenameKey((NSString *)key)
                isEqualToString:wanted]) {
            if (match) {
                return nil; // same name twice: never guess
            }
            match = (NSString *)key;
        }
    }
    return match;
}

NSArray<NSString *> *LCUpdaterRegistryBasenameKeys(
    NSDictionary *registry, NSString *relativePath) {
    if (![registry isKindOfClass:[NSDictionary class]] ||
        !relativePath.length ||
        LCUpdaterRegistryKeyForPath(registry, relativePath)) {
        return @[];
    }
    NSString *wanted = LCTweakStateBasenameKey(relativePath);
    if (!wanted.length) {
        return @[];
    }
    NSMutableArray<NSString *> *matches =
        [NSMutableArray array];
    NSString *selfKey = LCTweakStateNameKey(relativePath);
    for (id key in registry) {
        if ([key isKindOfClass:[NSString class]] &&
            // Exclude case/NFC variants of this very path:
            // on a case-insensitive filesystem the "old
            // location" is this file, so the caller's
            // old-location-gone check could never pass and
            // the pair queued as a phantom orphan.
            ![LCTweakStateNameKey((NSString *)key)
                isEqualToString:selfKey] &&
            [LCTweakStateBasenameKey((NSString *)key)
                isEqualToString:wanted]) {
            [matches addObject:(NSString *)key];
        }
    }
    return [matches sortedArrayUsingSelector:
        @selector(caseInsensitiveCompare:)];
}

NSString *LCUpdaterOrphanTransferDismissKey(
    NSString *orphanKey, NSString *relativePath) {
    return [NSString stringWithFormat:@"%@\n%@",
        LCTweakStateNameKey(orphanKey ?: @""),
        LCTweakStateNameKey(relativePath ?: @"")];
}

/// Identity normalization: the same update target spelled
/// differently (repo letter case, a pasted github.com URL,
/// URL host case / default port / fragment / trailing slash
/// / "%7E" vs "~", asset letter case) is one identity.
/// Exact comparison read a respelling as a re-point and
/// cleared installedVersion/SHA/HEAD, producing a phantom
/// update and a full re-download — while the conflict
/// policy already normalized the same spellings.
static NSString *LCTweakStateTrimmed(NSString *value) {
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

static NSString *LCTweakStateNormalizedRepo(NSString *repo) {
    NSString *value = LCTweakStateTrimmed(repo);
    BOOL wasURL = NO;
    for (NSString *prefix in @[@"https://www.github.com/",
                               @"http://www.github.com/",
                               @"https://github.com/",
                               @"http://github.com/",
                               @"www.github.com/",
                               @"github.com/",
                               @"git@github.com:"]) {
        if ([value.lowercaseString hasPrefix:prefix]) {
            value = [value substringFromIndex:prefix.length];
            wasURL = YES;
            break;
        }
    }
    while ([value hasSuffix:@"/"]) {
        value = [value substringToIndex:value.length - 1];
    }
    // ".git" strips only in URL form: a bare "owner/foo.git"
    // may be a repo literally named foo.git, distinct from
    // "owner/foo".
    if (wasURL && [value.lowercaseString hasSuffix:@".git"]) {
        value = [value substringToIndex:value.length - 4];
        while ([value hasSuffix:@"/"]) {
            value = [value substringToIndex:value.length - 1];
        }
    }
    return LCTweakStateNameKey(value);
}

/// Decodes percent-escapes of unreserved characters
/// ("%7E" -> "~") and uppercases the hex of the rest.
/// Reserved bytes stay escaped ("%2F" is not "/").
static NSString *LCTweakStateNormalizedEscapes(NSString *value) {
    if (![value containsString:@"%"]) {
        return value;
    }
    NSMutableString *out =
        [NSMutableString stringWithCapacity:value.length];
    NSCharacterSet *hex = [NSCharacterSet
        characterSetWithCharactersInString:@"0123456789abcdefABCDEF"];
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (c == '%' && i + 2 < value.length &&
            [hex characterIsMember:[value characterAtIndex:i + 1]] &&
            [hex characterIsMember:[value characterAtIndex:i + 2]]) {
            unichar hi = [value characterAtIndex:i + 1];
            unichar lo = [value characterAtIndex:i + 2];
            unsigned byte = (unsigned)strtoul(
                [[NSString stringWithFormat:@"%C%C", hi, lo]
                    UTF8String], NULL, 16);
            BOOL unreserved =
                (byte >= 'A' && byte <= 'Z') ||
                (byte >= 'a' && byte <= 'z') ||
                (byte >= '0' && byte <= '9') ||
                byte == '-' || byte == '.' || byte == '_' ||
                byte == '~';
            if (unreserved) {
                [out appendFormat:@"%C", (unichar)byte];
            } else {
                [out appendFormat:@"%%%C%C",
                    (unichar)toupper(hi), (unichar)toupper(lo)];
            }
            i += 2;
        } else {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

static NSString *LCTweakStateNormalizedURL(NSString *urlString) {
    NSString *value = LCTweakStateTrimmed(urlString);
    if (!value.length) {
        return @"";
    }
    NSURLComponents *components =
        [NSURLComponents componentsWithString:value];
    if (components.scheme.length && components.host.length) {
        components.scheme = components.scheme.lowercaseString;
        components.host = LCTweakStateNameKey(components.host);
        // Fragment never reaches the server; an explicit
        // default port names the same endpoint. Query order
        // stays significant here (unlike the conflict
        // warning): this identity preserves HEAD baselines,
        // and a reordered signed query is not proven the
        // same request.
        components.fragment = nil;
        if (!components.query.length) {
            components.query = nil;
        }
        NSInteger defaultPort = 0;
        if ([components.scheme isEqualToString:@"http"] ||
            [components.scheme isEqualToString:@"ws"]) {
            defaultPort = 80;
        } else if ([components.scheme isEqualToString:@"https"] ||
                   [components.scheme isEqualToString:@"wss"]) {
            defaultPort = 443;
        } else if ([components.scheme isEqualToString:@"ftp"]) {
            defaultPort = 21;
        }
        if (defaultPort &&
            components.port.integerValue == defaultPort) {
            components.port = nil;
        }
        NSString *path = LCTweakStateNormalizedEscapes(
            components.percentEncodedPath ?: @"");
        // Trailing path slashes are spelling, not identity —
        // but only in the path: stripping the whole string
        // also ate a query ending in "/" ("?a=b/" vs "?a=b"
        // are different signed requests).
        while ([path hasSuffix:@"/"]) {
            path = [path substringToIndex:path.length - 1];
        }
        components.percentEncodedPath = path;
        if (components.percentEncodedQuery.length) {
            components.percentEncodedQuery =
                LCTweakStateNormalizedEscapes(
                    components.percentEncodedQuery);
        }
        NSString *normalized = components.string;
        if (normalized.length) {
            return normalized;
        }
    }
    // Unparseable value: strip trailing slashes only from
    // the part before any query/fragment.
    NSRange query = [value rangeOfCharacterFromSet:
        [NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    NSString *head = query.location == NSNotFound
        ? value : [value substringToIndex:query.location];
    NSString *tail = query.location == NSNotFound
        ? @"" : [value substringFromIndex:query.location];
    while ([head hasSuffix:@"/"]) {
        head = [head substringToIndex:head.length - 1];
    }
    return [head stringByAppendingString:tail];
}

/// The four identity components, normalized. Kind and asset
/// fold case (asset lookup elsewhere is case-insensitive);
/// repo and URL normalize as above.
static NSArray<NSString *> *LCTweakStateIdentityComponents(
    LCUpdaterTweakSource *source) {
    return @[
        LCTweakStateNameKey(LCTweakStateTrimmed(source.kind)),
        LCTweakStateNormalizedRepo(source.repo),
        LCTweakStateNormalizedURL(source.urlString),
        LCTweakStateNameKey(LCTweakStateTrimmed(source.assetName)),
    ];
}

@implementation LCUpdaterTweakSource
+ (instancetype)sourceWithKind:(NSString *)kind {
    LCUpdaterTweakSource *source = [[LCUpdaterTweakSource alloc] init];
    source.kind = kind.length ? kind : @"github";
    source.installedVersion = @"";
    source.installedSHA256 = @"";
    return source;
}

- (NSDictionary *)dictionaryValue {
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    dict[@"kind"] = self.kind ?: @"github";
    if (self.repo.length) {
        dict[@"repo"] = self.repo;
    }
    if (self.urlString.length) {
        dict[@"url"] = self.urlString;
    }
    if (self.assetName.length) {
        dict[@"assetName"] = self.assetName;
    }
    dict[@"installedVersion"] = self.installedVersion ?: @"";
    dict[@"installedSHA256"] = self.installedSHA256 ?: @"";
    if (self.headETag.length) {
        dict[@"headETag"] = self.headETag;
    }
    if (self.headLastModified.length) {
        dict[@"headLastModified"] = self.headLastModified;
    }
    if (self.headContentLength) {
        dict[@"headContentLength"] = self.headContentLength;
    }
    // Follow and Ignore are mutually exclusive user intent
    // (the Manage toggles clear the other). A stored/synced
    // both-true value must never round-trip: follow wins,
    // matching badge/notification semantics.
    if (self.followed) {
        dict[@"followed"] = @YES;
    } else if (self.ignored) {
        dict[@"ignored"] = @YES;
    }
    return dict;
}

+ (nullable instancetype)fromDictionary:(id)dict {
    NSDictionary *d = LCTweakStateSafeDictionary(dict);
    if (!d) {
        return nil;
    }
    NSString *kind = LCTweakStateSafeString(d[@"kind"]);
    if (![kind isEqualToString:@"github"] && ![kind isEqualToString:@"direct"] && ![kind isEqualToString:@"deb"]) {
        return nil;
    }
    LCUpdaterTweakSource *source = [[LCUpdaterTweakSource alloc] init];
    source.kind = kind;
    source.repo = LCTweakStateSafeString(d[@"repo"]);
    source.urlString = LCTweakStateSafeString(d[@"url"]);
    source.assetName = LCTweakStateSafeString(d[@"assetName"]);
    source.installedVersion = LCTweakStateSafeString(d[@"installedVersion"]) ?: @"";
    source.installedSHA256 = LCTweakStateSafeString(d[@"installedSHA256"]) ?: @"";
    source.headETag = LCTweakStateSafeString(d[@"headETag"]);
    source.headLastModified = LCTweakStateSafeString(d[@"headLastModified"]);
    source.headContentLength = LCTweakStateSafeNumber(d[@"headContentLength"]);
    id followed = d[@"followed"];
    source.followed = [followed isKindOfClass:[NSNumber class]] &&
        [(NSNumber *)followed boolValue];
    id ignored = d[@"ignored"];
    source.ignored = !source.followed &&
        [ignored isKindOfClass:[NSNumber class]] &&
        [(NSNumber *)ignored boolValue];
    return source;
}

- (NSString *)identityFingerprint {
    // Length-prefixed components: a plain "|" join let crafted
    // fields collide across boundaries (repo "a|b" + url "c"
    // vs repo "a" + url "b|c"), so a cached result/error for
    // one source could be read as another's. The fingerprint
    // is in-memory only; changing its shape invalidates cached
    // results once, never persisted state.
    NSMutableString *fingerprint = [NSMutableString string];
    for (NSString *component in
             LCTweakStateIdentityComponents(self)) {
        [fingerprint appendFormat:@"%lu:%@",
            (unsigned long)component.length, component];
    }
    return fingerprint;
}

- (BOOL)hasSameIdentityAsSource:(nullable LCUpdaterTweakSource *)other {
    if (!other) {
        return NO;
    }
    return [LCTweakStateIdentityComponents(self)
        isEqualToArray:LCTweakStateIdentityComponents(other)];
}

- (void)resetInstalledState {
    self.installedVersion = @"";
    self.installedSHA256 = @"";
    self.headETag = nil;
    self.headLastModified = nil;
    self.headContentLength = nil;
}
@end

BOOL LCUpdaterPrepareTweakSourceForSave(LCUpdaterTweakSource *source,
                                        LCUpdaterTweakSource *existing) {
    if (!source) {
        return NO;
    }
    if (source.followed) {
        source.ignored = NO;
    }
    if (!existing) {
        return YES;
    }
    // Follow/Ignore are per-tweak user intent, not
    // source identity: editing/re-pointing the source
    // must not silently drop them.
    source.followed = existing.followed;
    source.ignored = existing.followed ? NO : existing.ignored;
    if (![source hasSameIdentityAsSource:existing]) {
        [source resetInstalledState];
        return NO;
    }
    if (existing.installedVersion.length) {
        source.installedVersion = existing.installedVersion;
    }
    if (existing.installedSHA256.length) {
        source.installedSHA256 = existing.installedSHA256;
    }
    if (existing.headETag.length && !source.headETag.length) {
        source.headETag = existing.headETag;
    }
    if (existing.headLastModified.length && !source.headLastModified.length) {
        source.headLastModified = existing.headLastModified;
    }
    if (existing.headContentLength && !source.headContentLength) {
        source.headContentLength = existing.headContentLength;
    }
    return YES;
}

BOOL LCUpdaterTweakAutoMatchShouldRecordRemoteSHA(NSString *installedPayloadSHA,
                                                  NSString *remotePayloadSHA) {
    if (!remotePayloadSHA.length) {
        return NO;
    }
    if (!installedPayloadSHA.length) {
        return YES;
    }
    return [installedPayloadSHA caseInsensitiveCompare:remotePayloadSHA] == NSOrderedSame;
}

static BOOL LCTweakComponentIsSafeName(NSString *component) {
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

static BOOL LCTweakBackupKeyIsSafe(NSString *key) {
    if (!key.length || [key hasPrefix:@"/"]) {
        return NO;
    }
    for (NSString *component in [key componentsSeparatedByString:@"/"]) {
        if (!LCTweakComponentIsSafeName(component)) {
            return NO;
        }
    }
    return YES;
}

NSString *LCUpdaterTweakBackupKey(NSString *relativePath, BOOL isFolder) {
    if (!relativePath.length) {
        return @"";
    }
    NSString *key = relativePath;
    NSString *disabledSuffix = @".dylib.disabled";
    if (!isFolder && relativePath.length > disabledSuffix.length &&
        [relativePath.lowercaseString hasSuffix:disabledSuffix]) {
        key = [relativePath substringToIndex:relativePath.length - @".disabled".length];
    }
    // Canonical composition: NFC/NFD twins share one backup
    // directory key (and one in-use mark), matching the
    // normalization-insensitive filesystem underneath.
    key = [key precomposedStringWithCanonicalMapping] ?: key;
    return LCTweakBackupKeyIsSafe(key) ? key : @"";
}

static BOOL LCTweakResolveRoot(NSString *backupsRoot,
                               char canonicalRoot[PATH_MAX],
                               BOOL *outExists) {
    if (outExists) {
        *outExists = NO;
    }
    if (![backupsRoot isKindOfClass:[NSString class]] || backupsRoot.length == 0) {
        return NO;
    }
    const char *fileSystemPath = backupsRoot.fileSystemRepresentation;
    if (!fileSystemPath || !fileSystemPath[0]) {
        return NO;
    }
    if (!realpath(fileSystemPath, canonicalRoot)) {
        if (errno == ENOENT || errno == ENOTDIR) {
            return YES;
        }
        return NO;
    }
    struct stat rootStat;
    if (lstat(canonicalRoot, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) {
        return NO;
    }
    if (outExists) {
        *outExists = YES;
    }
    return YES;
}

static BOOL LCTweakFDIsWithinRoot(int fd, const char *canonicalRoot) {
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

/// Opens the parent directory of `key` below the canonical root without
/// following any symlink. When `createIntermediates` is YES, missing
/// intermediate directories are created with mkdirat only after each existing
/// prefix component has been verified as a real directory. Returns an owned
/// descriptor or -1 with errno set.
static int LCTweakOpenParentDirectory(int rootFd,
                                      const char *canonicalRoot,
                                      NSString *key,
                                      BOOL createIntermediates,
                                      NSString **outLeaf) {
    if (!LCTweakBackupKeyIsSafe(key)) {
        errno = EINVAL;
        return -1;
    }
    NSArray<NSString *> *components = [key componentsSeparatedByString:@"/"];
    if (components.count == 0) {
        errno = EINVAL;
        return -1;
    }
    int parentFd = dup(rootFd);
    if (parentFd < 0) {
        return -1;
    }
    if (!LCTweakFDIsWithinRoot(parentFd, canonicalRoot)) {
        close(parentFd);
        errno = EPERM;
        return -1;
    }
    for (NSUInteger i = 0; i + 1 < components.count; i++) {
        NSString *component = components[i];
        if (!LCTweakComponentIsSafeName(component)) {
            close(parentFd);
            errno = EINVAL;
            return -1;
        }
        const char *name = component.fileSystemRepresentation;
        int nextFd = openat(parentFd, name,
                            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (nextFd < 0 && errno == ENOENT && createIntermediates) {
            if (mkdirat(parentFd, name, 0755) != 0 && errno != EEXIST) {
                int saved = errno;
                close(parentFd);
                errno = saved;
                return -1;
            }
            nextFd = openat(parentFd, name,
                            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        }
        if (nextFd < 0) {
            int saved = errno;
            close(parentFd);
            errno = saved;
            return -1;
        }
        if (!LCTweakFDIsWithinRoot(nextFd, canonicalRoot)) {
            close(nextFd);
            close(parentFd);
            errno = EPERM;
            return -1;
        }
        close(parentFd);
        parentFd = nextFd;
    }
    if (outLeaf) {
        *outLeaf = [components.lastObject copy];
    }
    return parentFd;
}

typedef NS_ENUM(NSInteger, LCTweakPathState) {
    LCTweakPathMissing = 0,
    LCTweakPathFound,
    LCTweakPathUnsafe,
};

static LCTweakPathState LCTweakInspectPath(int rootFd,
                                           const char *canonicalRoot,
                                           NSString *key,
                                           struct stat *outStat,
                                           BOOL *outIsDirectory) {
    NSString *leaf = nil;
    int parentFd = LCTweakOpenParentDirectory(rootFd, canonicalRoot, key, NO, &leaf);
    if (parentFd < 0) {
        return errno == ENOENT ? LCTweakPathMissing : LCTweakPathUnsafe;
    }
    struct stat entryStat;
    memset(&entryStat, 0, sizeof(entryStat));
    if (fstatat(parentFd, leaf.fileSystemRepresentation, &entryStat,
                AT_SYMLINK_NOFOLLOW) != 0) {
        int saved = errno;
        close(parentFd);
        return saved == ENOENT ? LCTweakPathMissing : LCTweakPathUnsafe;
    }
    close(parentFd);
    if (S_ISLNK(entryStat.st_mode)) {
        return LCTweakPathUnsafe;
    }
    if (outStat) {
        *outStat = entryStat;
    }
    if (outIsDirectory) {
        *outIsDirectory = S_ISDIR(entryStat.st_mode);
    }
    return LCTweakPathFound;
}

static BOOL LCTweakCollectEntryNames(int directoryFd,
                                     NSMutableArray<NSString *> *outNames);
static BOOL LCTweakNameIsBackupCandidate(NSString *name);

// === LCUpdater portable core begin ===
// Plain C, no Foundation: backup candidate name ordering. Extracted verbatim
// by the Linux test harness.
//
// Backup names are "<yyyyMMdd-HHmmss><suffix>.dylib": the first backup of a
// second is unsuffixed, same-second collisions take "-2", "-3", ... Order
// is the fixed-width timestamp first (lexicographic = chronological), then
// the numeric collision suffix with the unsuffixed name counting as 1 —
// the oldest of its second. localizedStandardCompare: must not be used for
// this: it ignores punctuation, so the unsuffixed name compares as if it
// were "2dylib"/"3dylib" and sorts AFTER "-2"/"-3", which made
// latest-backup lookup return the oldest backup of a colliding second and
// keep-count pruning delete newer backups while keeping the oldest.
// Legacy "-migrated" collision names (written by migration before it took
// numeric suffixes) rank after the native names of the same second, in
// their own collision order; anything unrecognized ranks last. The final
// strcmp makes the order total and deterministic for every input.
typedef struct {
    int group;          // 0 native, 1 legacy migrated, 2 unrecognized
    uint32_t base;      // collision number; unsuffixed counts as 1
    uint32_t migrated;  // legacy migration collision number
} LCTweakBackupNameRank;

static bool LCTweakParseUnsigned(const char **cursor, const char *end, uint32_t *out) {
    if (*cursor >= end || **cursor < '0' || **cursor > '9') {
        return false;
    }
    uint64_t value = 0;
    while (*cursor < end && **cursor >= '0' && **cursor <= '9') {
        value = value * 10 + (uint64_t)(**cursor - '0');
        if (value > 1000000000ULL) {
            value = 1000000000ULL;
        }
        (*cursor)++;
    }
    *out = (uint32_t)value;
    return true;
}

// Parses the part of a backup name between the 15-character timestamp and
// ".dylib": "" (first of the second), "-N", "-migrated[-M]", or
// "-N-migrated[-M]". Returns false for anything else.
static bool LCTweakParseBackupSuffix(const char *middle,
                                     size_t length,
                                     LCTweakBackupNameRank *outRank) {
    const char *cursor = middle;
    const char *end = middle + length;
    outRank->group = 0;
    outRank->base = 1;
    outRank->migrated = 0;
    if (cursor == end) {
        return true;
    }
    if (*cursor != '-') {
        return false;
    }
    cursor++;
    uint32_t number = 0;
    if (LCTweakParseUnsigned(&cursor, end, &number)) {
        outRank->base = number;
        if (cursor == end) {
            return true;
        }
        if (*cursor != '-') {
            return false;
        }
        cursor++;
    }
    static const char marker[] = "migrated";
    if ((size_t)(end - cursor) < sizeof(marker) - 1 ||
        memcmp(cursor, marker, sizeof(marker) - 1) != 0) {
        return false;
    }
    cursor += sizeof(marker) - 1;
    outRank->group = 1;
    outRank->migrated = 1;
    if (cursor == end) {
        return true;
    }
    if (*cursor != '-') {
        return false;
    }
    cursor++;
    return LCTweakParseUnsigned(&cursor, end, &outRank->migrated) && cursor == end;
}

static int LCTweakBackupNameCompare(const char *a, const char *b) {
    size_t aLength = strlen(a);
    size_t bLength = strlen(b);
    if (aLength < 21 || bLength < 21) {
        return strcmp(a, b);
    }
    int stampCompare = memcmp(a, b, 15);
    if (stampCompare != 0) {
        return stampCompare;
    }
    LCTweakBackupNameRank aRank;
    LCTweakBackupNameRank bRank;
    if (!LCTweakParseBackupSuffix(a + 15, aLength - 21, &aRank)) {
        aRank.group = 2;
        aRank.base = 0;
        aRank.migrated = 0;
    }
    if (!LCTweakParseBackupSuffix(b + 15, bLength - 21, &bRank)) {
        bRank.group = 2;
        bRank.base = 0;
        bRank.migrated = 0;
    }
    if (aRank.group != bRank.group) {
        return aRank.group < bRank.group ? -1 : 1;
    }
    if (aRank.base != bRank.base) {
        return aRank.base < bRank.base ? -1 : 1;
    }
    if (aRank.migrated != bRank.migrated) {
        return aRank.migrated < bRank.migrated ? -1 : 1;
    }
    return strcmp(a, b);
}
// === LCUpdater portable core end ===

static NSString *LCTweakUniqueCollisionName(int destinationDirectoryFd, NSString *name) {
    if (LCTweakNameIsBackupCandidate(name)) {
        // A colliding backup continues the numeric sequence for its second
        // instead of taking a "-migrated" name: candidate ordering is
        // timestamp, then numeric suffix, so the migrated backup must carry
        // the next number to sort — and prune — as the newest backup of
        // that second. The caller's RENAME_EXCL retry recomputes this on
        // every attempt, so a racing entry only costs one retry.
        NSString *stamp = [name substringToIndex:15];
        NSMutableArray<NSString *> *existing = [NSMutableArray array];
        if (!LCTweakCollectEntryNames(destinationDirectoryFd, existing)) {
            return nil;
        }
        uint32_t maxBase = 1;
        for (NSString *entry in existing) {
            if (![entry hasPrefix:stamp] || !LCTweakNameIsBackupCandidate(entry)) {
                continue;
            }
            const char *entryName = entry.fileSystemRepresentation;
            size_t entryLength = entryName ? strlen(entryName) : 0;
            LCTweakBackupNameRank rank;
            if (entryLength >= 21 &&
                LCTweakParseBackupSuffix(entryName + 15, entryLength - 21, &rank) &&
                rank.group == 0 && rank.base > maxBase) {
                maxBase = rank.base;
            }
        }
        NSString *candidate = [NSString stringWithFormat:@"%@-%u.dylib", stamp, maxBase + 1];
        return LCTweakComponentIsSafeName(candidate) ? candidate : nil;
    }
    NSString *extension = name.pathExtension;
    NSString *stem = extension.length ? name.stringByDeletingPathExtension : name;
    for (NSUInteger suffix = 1; suffix <= 100000; suffix++) {
        NSString *tag = suffix == 1
            ? @"-migrated"
            : [NSString stringWithFormat:@"-migrated-%lu", (unsigned long)suffix];
        NSString *candidateName = [stem stringByAppendingString:tag];
        if (extension.length) {
            candidateName = [candidateName stringByAppendingPathExtension:extension];
        }
        if (!LCTweakComponentIsSafeName(candidateName)) {
            return nil;
        }
        struct stat candidateStat;
        if (fstatat(destinationDirectoryFd, candidateName.fileSystemRepresentation,
                    &candidateStat, AT_SYMLINK_NOFOLLOW) == 0) {
            continue;
        }
        if (errno == ENOENT) {
            return candidateName;
        }
        return nil;
    }
    return nil;
}

static BOOL LCTweakMoveEntryToUniqueCollision(int sourceDirectoryFd,
                                              NSString *sourceName,
                                              int destinationDirectoryFd,
                                              NSString *destinationName,
                                              const char *canonicalRoot,
                                              NSString **outCandidateName) {
    for (NSUInteger attempt = 0; attempt < 1024; attempt++) {
        if (!LCTweakFDIsWithinRoot(sourceDirectoryFd, canonicalRoot) ||
            !LCTweakFDIsWithinRoot(destinationDirectoryFd, canonicalRoot)) {
            return NO;
        }
        NSString *candidate = LCTweakUniqueCollisionName(destinationDirectoryFd, destinationName);
        if (!candidate.length) {
            return NO;
        }
        if (renameatx_np(sourceDirectoryFd, sourceName.fileSystemRepresentation,
                         destinationDirectoryFd, candidate.fileSystemRepresentation,
                         RENAME_EXCL) == 0) {
            if (outCandidateName) {
                *outCandidateName = candidate;
            }
            return YES;
        }
        if (errno != EEXIST) {
            return NO;
        }
    }
    return NO;
}

static BOOL LCTweakCollectEntryNames(int directoryFd,
                                     NSMutableArray<NSString *> *outNames) {
    // Open a fresh directory description so scanning never shares or advances
    // the offset of the descriptor used for subsequent fd-relative operations.
    int scanFd = openat(directoryFd, ".",
                        O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (scanFd < 0) {
        return NO;
    }
    DIR *directory = fdopendir(scanFd);
    if (!directory) {
        close(scanFd);
        return NO;
    }
    BOOL ok = YES;
    struct dirent *entry = NULL;
    // readdir returns NULL at end-of-directory AND on error;
    // without the errno check a failed scan read as a
    // complete (shorter) listing, and prune/merge then acted
    // on entries it never saw.
    errno = 0;
    while ((entry = readdir(directory)) != NULL) {
        if (strcmp(entry->d_name, ".") == 0 || strcmp(entry->d_name, "..") == 0) {
            continue;
        }
        NSString *name = [NSString stringWithUTF8String:entry->d_name];
        if (!LCTweakComponentIsSafeName(name)) {
            ok = NO;
            break;
        }
        [outNames addObject:name];
        errno = 0;
    }
    if (ok && errno != 0) {
        ok = NO;
    }
    closedir(directory);
    return ok;
}

static BOOL LCTweakTreeHasNoSymlinks(int directoryFd,
                                     const char *canonicalRoot,
                                     NSUInteger depth) {
    if (depth > 128 || !LCTweakFDIsWithinRoot(directoryFd, canonicalRoot)) {
        return NO;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    if (!LCTweakCollectEntryNames(directoryFd, names)) {
        return NO;
    }
    for (NSString *name in names) {
        struct stat entryStat;
        if (fstatat(directoryFd, name.fileSystemRepresentation, &entryStat,
                    AT_SYMLINK_NOFOLLOW) != 0) {
            return NO;
        }
        if (S_ISLNK(entryStat.st_mode)) {
            return NO;
        }
        if (S_ISDIR(entryStat.st_mode)) {
            int childFd = openat(directoryFd, name.fileSystemRepresentation,
                                 O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (childFd < 0) {
                return NO;
            }
            BOOL safe = LCTweakTreeHasNoSymlinks(childFd, canonicalRoot, depth + 1);
            close(childFd);
            if (!safe) {
                return NO;
            }
        }
    }
    return YES;
}

/// Merge journal entries (dictionaries): a moved entry is
/// @{@"src": components, @"dst": components} relative to the
/// merge roots; a source directory removed after its contents
/// merged is @{@"mkdir": components}. On any mid-merge
/// failure the caller replays the journal in reverse, so a
/// failed migration leaves every backup where it started
/// instead of split between the old and new keys (rollback
/// then picked whichever half held the newest name).
static BOOL LCTweakMergeDirectoryContents(int sourceDirectoryFd,
                                          int destinationDirectoryFd,
                                          const char *canonicalRoot,
                                          NSUInteger depth,
                                          NSArray<NSString *> *sourcePath,
                                          NSArray<NSString *> *destinationPath,
                                          NSMutableArray<NSDictionary *> *journal) {
    if (depth > 128 ||
        !LCTweakFDIsWithinRoot(sourceDirectoryFd, canonicalRoot) ||
        !LCTweakFDIsWithinRoot(destinationDirectoryFd, canonicalRoot)) {
        return NO;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    if (!LCTweakCollectEntryNames(sourceDirectoryFd, names)) {
        return NO;
    }
    for (NSString *name in names) {
        if (!LCTweakFDIsWithinRoot(sourceDirectoryFd, canonicalRoot) ||
            !LCTweakFDIsWithinRoot(destinationDirectoryFd, canonicalRoot)) {
            return NO;
        }
        const char *entryName = name.fileSystemRepresentation;
        struct stat sourceStat;
        memset(&sourceStat, 0, sizeof(sourceStat));
        if (fstatat(sourceDirectoryFd, entryName, &sourceStat, AT_SYMLINK_NOFOLLOW) != 0 ||
            S_ISLNK(sourceStat.st_mode)) {
            return NO;
        }
        struct stat destinationStat;
        memset(&destinationStat, 0, sizeof(destinationStat));
        BOOL destinationExists =
            fstatat(destinationDirectoryFd, entryName, &destinationStat,
                    AT_SYMLINK_NOFOLLOW) == 0;
        if (!destinationExists && errno != ENOENT) {
            return NO;
        }
        if (destinationExists && S_ISLNK(destinationStat.st_mode)) {
            return NO;
        }
        if (!destinationExists) {
            if (renameatx_np(sourceDirectoryFd, entryName,
                             destinationDirectoryFd, entryName, RENAME_EXCL) == 0) {
                [journal addObject:@{
                    @"src": [sourcePath arrayByAddingObject:name],
                    @"dst": [destinationPath arrayByAddingObject:name],
                }];
                continue;
            }
            if (errno != EEXIST) {
                return NO;
            }
            if (fstatat(destinationDirectoryFd, entryName, &destinationStat,
                        AT_SYMLINK_NOFOLLOW) != 0 ||
                S_ISLNK(destinationStat.st_mode)) {
                return NO;
            }
            struct stat recheckedSource;
            if (fstatat(sourceDirectoryFd, entryName, &recheckedSource,
                        AT_SYMLINK_NOFOLLOW) != 0 ||
                S_ISLNK(recheckedSource.st_mode) ||
                recheckedSource.st_dev != sourceStat.st_dev ||
                recheckedSource.st_ino != sourceStat.st_ino) {
                return NO;
            }
        }
        if (S_ISDIR(sourceStat.st_mode) && S_ISDIR(destinationStat.st_mode)) {
            int sourceChildFd = openat(sourceDirectoryFd, entryName,
                                       O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (sourceChildFd < 0) {
                return NO;
            }
            int destinationChildFd = openat(destinationDirectoryFd, entryName,
                                            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (destinationChildFd < 0) {
                close(sourceChildFd);
                return NO;
            }
            struct stat currentSource;
            BOOL sameSourceDirectory =
                LCTweakFDIsWithinRoot(sourceChildFd, canonicalRoot) &&
                LCTweakFDIsWithinRoot(destinationChildFd, canonicalRoot) &&
                fstatat(sourceDirectoryFd, entryName, &currentSource,
                        AT_SYMLINK_NOFOLLOW) == 0 &&
                S_ISDIR(currentSource.st_mode) &&
                currentSource.st_dev == sourceStat.st_dev &&
                currentSource.st_ino == sourceStat.st_ino;
            BOOL merged = sameSourceDirectory &&
                LCTweakMergeDirectoryContents(sourceChildFd, destinationChildFd,
                                              canonicalRoot, depth + 1,
                                              [sourcePath arrayByAddingObject:name],
                                              [destinationPath arrayByAddingObject:name],
                                              journal);
            close(sourceChildFd);
            close(destinationChildFd);
            if (!merged) {
                return NO;
            }
            struct stat sourceAfterMerge;
            if (!LCTweakFDIsWithinRoot(sourceDirectoryFd, canonicalRoot) ||
                fstatat(sourceDirectoryFd, entryName, &sourceAfterMerge,
                        AT_SYMLINK_NOFOLLOW) != 0 ||
                !S_ISDIR(sourceAfterMerge.st_mode) ||
                sourceAfterMerge.st_dev != sourceStat.st_dev ||
                sourceAfterMerge.st_ino != sourceStat.st_ino ||
                unlinkat(sourceDirectoryFd, entryName, AT_REMOVEDIR) != 0) {
                return NO;
            }
            [journal addObject:@{
                @"mkdir": [sourcePath arrayByAddingObject:name],
            }];
            continue;
        }
        struct stat recheckedSource;
        if (fstatat(sourceDirectoryFd, entryName, &recheckedSource,
                    AT_SYMLINK_NOFOLLOW) != 0 ||
            S_ISLNK(recheckedSource.st_mode) ||
            recheckedSource.st_dev != sourceStat.st_dev ||
            recheckedSource.st_ino != sourceStat.st_ino) {
            return NO;
        }
        NSString *candidateName = nil;
        if (!LCTweakMoveEntryToUniqueCollision(sourceDirectoryFd, name,
                                               destinationDirectoryFd, name,
                                               canonicalRoot,
                                               &candidateName)) {
            return NO;
        }
        [journal addObject:@{
            @"src": [sourcePath arrayByAddingObject:name],
            @"dst": [destinationPath
                arrayByAddingObject:candidateName ?: name],
        }];
    }
    return YES;
}

/// Opens the subdirectory named by `components` below `rootFd`
/// without following symlinks. Empty components dup the root.
/// Returns an owned descriptor or -1.
static int LCTweakOpenSubdirectory(int rootFd,
                                   NSArray<NSString *> *components,
                                   const char *canonicalRoot) {
    int fd = dup(rootFd);
    if (fd < 0) {
        return -1;
    }
    for (NSString *component in components) {
        if (!LCTweakComponentIsSafeName(component) ||
            !LCTweakFDIsWithinRoot(fd, canonicalRoot)) {
            close(fd);
            return -1;
        }
        int nextFd = openat(fd, component.fileSystemRepresentation,
                            O_RDONLY | O_DIRECTORY | O_NOFOLLOW |
                                O_CLOEXEC);
        close(fd);
        if (nextFd < 0) {
            return -1;
        }
        fd = nextFd;
    }
    if (!LCTweakFDIsWithinRoot(fd, canonicalRoot)) {
        close(fd);
        return -1;
    }
    return fd;
}

/// Replays a merge journal in reverse: removed source
/// directories are recreated, moved entries rename back
/// (RENAME_EXCL, never overwriting). Best-effort per entry —
/// one failure does not strand the rest — and reports
/// whether everything returned.
static BOOL LCTweakRollbackMergeJournal(
        NSArray<NSDictionary *> *journal,
        int sourceRootFd,
        int destinationRootFd,
        const char *canonicalRoot) {
    BOOL ok = YES;
    for (NSDictionary *entry in journal.reverseObjectEnumerator) {
        NSArray<NSString *> *mkdirPath = entry[@"mkdir"];
        if (mkdirPath.count) {
            int parentFd = LCTweakOpenSubdirectory(
                sourceRootFd,
                [mkdirPath subarrayWithRange:
                    NSMakeRange(0, mkdirPath.count - 1)],
                canonicalRoot);
            if (parentFd < 0) {
                ok = NO;
                continue;
            }
            const char *leaf =
                mkdirPath.lastObject.fileSystemRepresentation;
            if (mkdirat(parentFd, leaf, 0755) != 0 &&
                errno != EEXIST) {
                ok = NO;
            }
            close(parentFd);
            continue;
        }
        NSArray<NSString *> *src = entry[@"src"];
        NSArray<NSString *> *dst = entry[@"dst"];
        if (!src.count || !dst.count) {
            ok = NO;
            continue;
        }
        int sourceParentFd = LCTweakOpenSubdirectory(
            sourceRootFd,
            [src subarrayWithRange:NSMakeRange(0, src.count - 1)],
            canonicalRoot);
        int destinationParentFd = LCTweakOpenSubdirectory(
            destinationRootFd,
            [dst subarrayWithRange:NSMakeRange(0, dst.count - 1)],
            canonicalRoot);
        if (sourceParentFd < 0 || destinationParentFd < 0 ||
            renameatx_np(destinationParentFd,
                         dst.lastObject.fileSystemRepresentation,
                         sourceParentFd,
                         src.lastObject.fileSystemRepresentation,
                         RENAME_EXCL) != 0) {
            ok = NO;
        }
        if (sourceParentFd >= 0) {
            close(sourceParentFd);
        }
        if (destinationParentFd >= 0) {
            close(destinationParentFd);
        }
    }
    return ok;
}

static BOOL LCTweakRemoveDirectoryContents(int directoryFd,
                                           const char *canonicalRoot,
                                           NSUInteger depth) {
    if (depth > 128 || !LCTweakFDIsWithinRoot(directoryFd, canonicalRoot)) {
        return NO;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    if (!LCTweakCollectEntryNames(directoryFd, names)) {
        return NO;
    }
    for (NSString *name in names) {
        if (!LCTweakFDIsWithinRoot(directoryFd, canonicalRoot)) {
            return NO;
        }
        const char *entryName = name.fileSystemRepresentation;
        struct stat entryStat;
        memset(&entryStat, 0, sizeof(entryStat));
        if (fstatat(directoryFd, entryName, &entryStat, AT_SYMLINK_NOFOLLOW) != 0 ||
            S_ISLNK(entryStat.st_mode)) {
            return NO;
        }
        if (S_ISDIR(entryStat.st_mode)) {
            int childFd = openat(directoryFd, entryName,
                                 O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
            if (childFd < 0) {
                return NO;
            }
            struct stat current;
            BOOL sameDirectory =
                LCTweakFDIsWithinRoot(childFd, canonicalRoot) &&
                fstatat(directoryFd, entryName, &current, AT_SYMLINK_NOFOLLOW) == 0 &&
                S_ISDIR(current.st_mode) &&
                current.st_dev == entryStat.st_dev &&
                current.st_ino == entryStat.st_ino;
            BOOL removedContents = sameDirectory &&
                LCTweakRemoveDirectoryContents(childFd, canonicalRoot, depth + 1);
            close(childFd);
            if (!removedContents ||
                !LCTweakFDIsWithinRoot(directoryFd, canonicalRoot) ||
                fstatat(directoryFd, entryName, &current, AT_SYMLINK_NOFOLLOW) != 0 ||
                !S_ISDIR(current.st_mode) ||
                current.st_dev != entryStat.st_dev ||
                current.st_ino != entryStat.st_ino ||
                unlinkat(directoryFd, entryName, AT_REMOVEDIR) != 0) {
                return NO;
            }
        } else {
            struct stat current;
            if (!LCTweakFDIsWithinRoot(directoryFd, canonicalRoot) ||
                fstatat(directoryFd, entryName, &current, AT_SYMLINK_NOFOLLOW) != 0 ||
                S_ISLNK(current.st_mode) ||
                current.st_dev != entryStat.st_dev ||
                current.st_ino != entryStat.st_ino ||
                unlinkat(directoryFd, entryName, 0) != 0) {
                return NO;
            }
        }
    }
    return YES;
}

/// Directory fd a merge-journal rollback should write
/// into so the backups end up reachable under the old key.
/// oldDirFd pins the original directory, but if its name
/// was swapped or removed mid-merge that fd is detached:
/// rolling back into it stranded the backups in a nameless
/// directory. When the name still names the original,
/// dup it; when the name is gone, recreate it; when a
/// different real directory sits at the name, roll back
/// into that one (it is where the old key now resolves),
/// provided its tree has no symlinks. -1 when no safe
/// reachable target exists (caller leaves the merged set
/// under the new key instead of stranding it).
static int LCTweakMergeRollbackTargetFd(int oldParentFd,
                                        NSString *oldLeaf,
                                        const struct stat *oldStat,
                                        int oldDirFd,
                                        const char *canonicalRoot) {
    struct stat current;
    memset(&current, 0, sizeof(current));
    if (fstatat(oldParentFd, oldLeaf.fileSystemRepresentation,
                &current, AT_SYMLINK_NOFOLLOW) == 0) {
        if (S_ISDIR(current.st_mode) &&
            current.st_dev == oldStat->st_dev &&
            current.st_ino == oldStat->st_ino) {
            return dup(oldDirFd);
        }
        if (!S_ISDIR(current.st_mode)) {
            return -1;
        }
        int swappedFd = openat(oldParentFd,
            oldLeaf.fileSystemRepresentation,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (swappedFd < 0) {
            return -1;
        }
        struct stat recheck;
        BOOL safe = LCTweakFDIsWithinRoot(swappedFd,
                                          canonicalRoot) &&
            fstatat(oldParentFd,
                    oldLeaf.fileSystemRepresentation,
                    &recheck, AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISDIR(recheck.st_mode) &&
            recheck.st_dev == current.st_dev &&
            recheck.st_ino == current.st_ino &&
            LCTweakTreeHasNoSymlinks(swappedFd, canonicalRoot, 0);
        if (!safe) {
            close(swappedFd);
            return -1;
        }
        return swappedFd;
    }
    if (errno != ENOENT) {
        return -1;
    }
    if (mkdirat(oldParentFd, oldLeaf.fileSystemRepresentation,
                0755) != 0 && errno != EEXIST) {
        return -1;
    }
    int recreatedFd = openat(oldParentFd,
        oldLeaf.fileSystemRepresentation,
        O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (recreatedFd < 0 ||
        !LCTweakFDIsWithinRoot(recreatedFd, canonicalRoot)) {
        if (recreatedFd >= 0) {
            close(recreatedFd);
        }
        return -1;
    }
    return recreatedFd;
}

BOOL LCUpdaterMoveTweakBackups(NSString *backupsRoot,
                               NSString *oldRelativePath,
                               NSString *newRelativePath,
                               BOOL isFolder) {
    NSString *oldKey = LCUpdaterTweakBackupKey(oldRelativePath, isFolder);
    NSString *newKey = LCUpdaterTweakBackupKey(newRelativePath, isFolder);
    if (!backupsRoot.length || !oldKey.length || !newKey.length || [oldKey isEqualToString:newKey]) {
        return YES;
    }

    char canonicalRoot[PATH_MAX];
    BOOL rootExists = NO;
    if (!LCTweakResolveRoot(backupsRoot, canonicalRoot, &rootExists)) {
        return NO;
    }
    if (!rootExists) {
        return YES;
    }

    int rootFd = open(canonicalRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rootFd < 0 || !LCTweakFDIsWithinRoot(rootFd, canonicalRoot)) {
        if (rootFd >= 0) {
            close(rootFd);
        }
        return NO;
    }

    struct stat oldStat;
    BOOL oldIsDirectory = NO;
    LCTweakPathState oldState = LCTweakInspectPath(rootFd, canonicalRoot, oldKey,
                                                   &oldStat, &oldIsDirectory);
    if (oldState == LCTweakPathMissing) {
        close(rootFd);
        return YES;
    }
    if (oldState != LCTweakPathFound) {
        close(rootFd);
        return NO;
    }

    struct stat newStat;
    BOOL newIsDirectory = NO;
    LCTweakPathState newState = LCTweakInspectPath(rootFd, canonicalRoot, newKey,
                                                   &newStat, &newIsDirectory);
    if (newState == LCTweakPathUnsafe) {
        close(rootFd);
        return NO;
    }

    NSString *oldLeaf = nil;
    int oldParentFd = LCTweakOpenParentDirectory(rootFd, canonicalRoot, oldKey, NO, &oldLeaf);
    if (oldParentFd < 0) {
        BOOL missing = (errno == ENOENT);
        close(rootFd);
        return missing;
    }
    NSString *newLeaf = nil;
    int newParentFd = LCTweakOpenParentDirectory(rootFd, canonicalRoot, newKey, YES, &newLeaf);
    if (newParentFd < 0) {
        close(oldParentFd);
        close(rootFd);
        return NO;
    }

    BOOL result = NO;
    struct stat currentOld;
    if (fstatat(oldParentFd, oldLeaf.fileSystemRepresentation, &currentOld,
                AT_SYMLINK_NOFOLLOW) != 0) {
        result = (errno == ENOENT);
        goto cleanup;
    }
    if (S_ISLNK(currentOld.st_mode) ||
        currentOld.st_dev != oldStat.st_dev ||
        currentOld.st_ino != oldStat.st_ino) {
        goto cleanup;
    }

    struct stat currentNew;
    memset(&currentNew, 0, sizeof(currentNew));
    BOOL destinationExists =
        fstatat(newParentFd, newLeaf.fileSystemRepresentation, &currentNew,
                AT_SYMLINK_NOFOLLOW) == 0;
    if (!destinationExists && errno != ENOENT) {
        goto cleanup;
    }
    if (destinationExists && S_ISLNK(currentNew.st_mode)) {
        goto cleanup;
    }
    if (destinationExists &&
        currentOld.st_dev == currentNew.st_dev &&
        currentOld.st_ino == currentNew.st_ino) {
        result = YES;
        goto cleanup;
    }
    if (!destinationExists) {
        struct stat immediateOld;
        if (!LCTweakFDIsWithinRoot(oldParentFd, canonicalRoot) ||
            !LCTweakFDIsWithinRoot(newParentFd, canonicalRoot) ||
            fstatat(oldParentFd, oldLeaf.fileSystemRepresentation, &immediateOld,
                    AT_SYMLINK_NOFOLLOW) != 0 ||
            S_ISLNK(immediateOld.st_mode) ||
            immediateOld.st_dev != oldStat.st_dev ||
            immediateOld.st_ino != oldStat.st_ino) {
            goto cleanup;
        }
        if (renameatx_np(oldParentFd, oldLeaf.fileSystemRepresentation,
                         newParentFd, newLeaf.fileSystemRepresentation,
                         RENAME_EXCL) == 0) {
            result = YES;
            goto cleanup;
        }
        if (errno != EEXIST) {
            goto cleanup;
        }
        memset(&currentNew, 0, sizeof(currentNew));
        if (fstatat(newParentFd, newLeaf.fileSystemRepresentation, &currentNew,
                    AT_SYMLINK_NOFOLLOW) != 0 ||
            S_ISLNK(currentNew.st_mode)) {
            goto cleanup;
        }
        if (currentOld.st_dev == currentNew.st_dev &&
            currentOld.st_ino == currentNew.st_ino) {
            result = YES;
            goto cleanup;
        }
    }

    BOOL oldIsDirNow = S_ISDIR(currentOld.st_mode);
    BOOL newIsDirNow = S_ISDIR(currentNew.st_mode);
    if (oldIsDirNow && newIsDirNow) {
        int oldDirFd = openat(oldParentFd, oldLeaf.fileSystemRepresentation,
                              O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        int newDirFd = openat(newParentFd, newLeaf.fileSystemRepresentation,
                              O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (oldDirFd < 0 || newDirFd < 0) {
            if (oldDirFd >= 0) {
                close(oldDirFd);
            }
            if (newDirFd >= 0) {
                close(newDirFd);
            }
            goto cleanup;
        }
        struct stat recheckOld;
        BOOL safeTrees =
            LCTweakFDIsWithinRoot(oldDirFd, canonicalRoot) &&
            LCTweakFDIsWithinRoot(newDirFd, canonicalRoot) &&
            fstatat(oldParentFd, oldLeaf.fileSystemRepresentation, &recheckOld,
                    AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISDIR(recheckOld.st_mode) &&
            recheckOld.st_dev == oldStat.st_dev &&
            recheckOld.st_ino == oldStat.st_ino &&
            LCTweakTreeHasNoSymlinks(oldDirFd, canonicalRoot, 0) &&
            LCTweakTreeHasNoSymlinks(newDirFd, canonicalRoot, 0);
        NSMutableArray<NSDictionary *> *mergeJournal =
            [NSMutableArray array];
        BOOL merged = safeTrees &&
            LCTweakMergeDirectoryContents(oldDirFd, newDirFd, canonicalRoot, 0,
                                          @[], @[], mergeJournal);
        if (!merged && mergeJournal.count) {
            // Mid-merge failure: put every already-moved backup
            // back under the old key instead of leaving the set
            // split (the newest name might sit in either half).
            // The rollback target is the directory the old key
            // resolves to now, not just the pinned original:
            // if the name was swapped/removed mid-merge, the
            // pinned fd is detached and writing there strands
            // the backups where no lookup finds them.
            int rollbackFd = LCTweakMergeRollbackTargetFd(
                oldParentFd, oldLeaf, &oldStat, oldDirFd,
                canonicalRoot);
            if (rollbackFd >= 0) {
                (void)LCTweakRollbackMergeJournal(
                    mergeJournal, rollbackFd, newDirFd,
                    canonicalRoot);
                close(rollbackFd);
            }
        }
        if (merged) {
            struct stat afterMerge;
            if (LCTweakFDIsWithinRoot(oldParentFd, canonicalRoot) &&
                fstatat(oldParentFd, oldLeaf.fileSystemRepresentation, &afterMerge,
                        AT_SYMLINK_NOFOLLOW) == 0 &&
                S_ISDIR(afterMerge.st_mode) &&
                afterMerge.st_dev == oldStat.st_dev &&
                afterMerge.st_ino == oldStat.st_ino &&
                unlinkat(oldParentFd, oldLeaf.fileSystemRepresentation, AT_REMOVEDIR) == 0) {
                result = YES;
            } else if (mergeJournal.count) {
                // Merge landed but the old directory could not
                // be removed (a file raced into it, or it was
                // swapped): reporting failure while the backups
                // sit under the new key splits file (rolled
                // back by the caller) from backups. Replay the
                // journal back under the old key, into the
                // directory that key resolves to now (the
                // pinned original may be detached after a
                // swap), so failure leaves the set reachable
                // where it started. Best-effort: a raced-in
                // name that collides stays under the new key.
                int rollbackFd = LCTweakMergeRollbackTargetFd(
                    oldParentFd, oldLeaf, &oldStat, oldDirFd,
                    canonicalRoot);
                if (rollbackFd >= 0) {
                    (void)LCTweakRollbackMergeJournal(
                        mergeJournal, rollbackFd, newDirFd,
                        canonicalRoot);
                    close(rollbackFd);
                }
            }
        }
        close(oldDirFd);
        close(newDirFd);
        goto cleanup;
    }

    struct stat recheckOld;
    if (fstatat(oldParentFd, oldLeaf.fileSystemRepresentation, &recheckOld,
                AT_SYMLINK_NOFOLLOW) != 0 ||
        S_ISLNK(recheckOld.st_mode) ||
        recheckOld.st_dev != oldStat.st_dev ||
        recheckOld.st_ino != oldStat.st_ino) {
        goto cleanup;
    }
    result = LCTweakMoveEntryToUniqueCollision(oldParentFd, oldLeaf, newParentFd, newLeaf,
                                               canonicalRoot, NULL);

cleanup:
    close(newParentFd);
    close(oldParentFd);
    close(rootFd);
    return result;
}

BOOL LCUpdaterRemoveTweakBackups(NSString *backupsRoot,
                                 NSString *relativePath,
                                 BOOL isFolder) {
    NSString *key = LCUpdaterTweakBackupKey(relativePath, isFolder);
    if (!backupsRoot.length || !key.length) {
        return YES;
    }

    char canonicalRoot[PATH_MAX];
    BOOL rootExists = NO;
    if (!LCTweakResolveRoot(backupsRoot, canonicalRoot, &rootExists)) {
        return NO;
    }
    if (!rootExists) {
        return YES;
    }

    int rootFd = open(canonicalRoot, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (rootFd < 0 || !LCTweakFDIsWithinRoot(rootFd, canonicalRoot)) {
        if (rootFd >= 0) {
            close(rootFd);
        }
        return NO;
    }

    struct stat pathStat;
    BOOL isDirectory = NO;
    LCTweakPathState state = LCTweakInspectPath(rootFd, canonicalRoot, key,
                                                &pathStat, &isDirectory);
    if (state == LCTweakPathMissing) {
        close(rootFd);
        return YES;
    }
    if (state != LCTweakPathFound) {
        close(rootFd);
        return NO;
    }

    NSString *leaf = nil;
    int parentFd = LCTweakOpenParentDirectory(rootFd, canonicalRoot, key, NO, &leaf);
    close(rootFd);
    if (parentFd < 0) {
        return errno == ENOENT;
    }

    struct stat current;
    if (fstatat(parentFd, leaf.fileSystemRepresentation, &current,
                AT_SYMLINK_NOFOLLOW) != 0 ||
        S_ISLNK(current.st_mode) ||
        current.st_dev != pathStat.st_dev ||
        current.st_ino != pathStat.st_ino) {
        close(parentFd);
        return NO;
    }

    BOOL result = NO;
    if (S_ISDIR(current.st_mode)) {
        int targetFd = openat(parentFd, leaf.fileSystemRepresentation,
                              O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (targetFd < 0) {
            close(parentFd);
            return NO;
        }
        struct stat targetStat;
        struct stat targetAfter;
        BOOL safeTree =
            LCTweakFDIsWithinRoot(targetFd, canonicalRoot) &&
            fstatat(parentFd, leaf.fileSystemRepresentation, &targetStat,
                    AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISDIR(targetStat.st_mode) &&
            targetStat.st_dev == pathStat.st_dev &&
            targetStat.st_ino == pathStat.st_ino &&
            LCTweakTreeHasNoSymlinks(targetFd, canonicalRoot, 0) &&
            LCTweakRemoveDirectoryContents(targetFd, canonicalRoot, 0);
        close(targetFd);
        if (safeTree &&
            LCTweakFDIsWithinRoot(parentFd, canonicalRoot) &&
            fstatat(parentFd, leaf.fileSystemRepresentation, &targetAfter,
                    AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISDIR(targetAfter.st_mode) &&
            targetAfter.st_dev == pathStat.st_dev &&
            targetAfter.st_ino == pathStat.st_ino &&
            unlinkat(parentFd, leaf.fileSystemRepresentation, AT_REMOVEDIR) == 0) {
            result = YES;
        }
    } else {
        struct stat fileAfter;
        if (LCTweakFDIsWithinRoot(parentFd, canonicalRoot) &&
            fstatat(parentFd, leaf.fileSystemRepresentation, &fileAfter,
                    AT_SYMLINK_NOFOLLOW) == 0 &&
            S_ISREG(fileAfter.st_mode) &&
            fileAfter.st_dev == pathStat.st_dev &&
            fileAfter.st_ino == pathStat.st_ino &&
            unlinkat(parentFd, leaf.fileSystemRepresentation, 0) == 0) {
            result = YES;
        }
    }
    close(parentFd);
    return result;
}

// ---------------------------------------------------------------------------
// Canonical no-follow backup creation, pruning, and rollback reads (1.5.19)
// ---------------------------------------------------------------------------

/// Opens the trusted backup root, canonicalizing the root path itself with
/// realpath() when it exists. When createIfMissing is YES, a missing root is
/// created via mkdirat relative to its canonical parent and never through a
/// symlink at the root entry itself.
static int LCTweakOpenRootDirectory(NSString *backupsRoot,
                                    BOOL createIfMissing,
                                    char canonicalRoot[PATH_MAX]) {
    if (![backupsRoot isKindOfClass:[NSString class]] || backupsRoot.length == 0) {
        errno = EINVAL;
        return -1;
    }
    const char *rootPath = backupsRoot.fileSystemRepresentation;
    if (!rootPath || !rootPath[0]) {
        errno = EINVAL;
        return -1;
    }
    char resolved[PATH_MAX];
    if (realpath(rootPath, resolved)) {
        struct stat rootStat;
        if (lstat(resolved, &rootStat) != 0 || !S_ISDIR(rootStat.st_mode)) {
            errno = ENOTDIR;
            return -1;
        }
        int rootFd = open(resolved, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (rootFd < 0) {
            return -1;
        }
        char fdPath[MAXPATHLEN];
        if (fcntl(rootFd, F_GETPATH, fdPath) != 0 || strcmp(fdPath, resolved) != 0) {
            close(rootFd);
            errno = EPERM;
            return -1;
        }
        size_t length = strlen(resolved);
        if (length >= PATH_MAX) {
            close(rootFd);
            errno = ENAMETOOLONG;
            return -1;
        }
        memcpy(canonicalRoot, resolved, length + 1);
        return rootFd;
    }
    int saved = errno;
    if (!createIfMissing) {
        errno = saved;
        return -1;
    }
    if (saved != ENOENT) {
        errno = saved;
        return -1;
    }

    // Do not create through a dangling/looping symlink at the trusted root.
    struct stat rootEntryStat;
    if (lstat(rootPath, &rootEntryStat) == 0 || errno != ENOENT) {
        errno = EPERM;
        return -1;
    }

    NSString *standardPath = backupsRoot.stringByStandardizingPath;
    if (![standardPath isAbsolutePath]) {
        errno = EINVAL;
        return -1;
    }
    NSString *parentPath = standardPath.stringByDeletingLastPathComponent;
    NSString *leaf = standardPath.lastPathComponent;
    if (!parentPath.length || !LCTweakComponentIsSafeName(leaf)) {
        errno = EINVAL;
        return -1;
    }

    char resolvedParent[PATH_MAX];
    if (!realpath(parentPath.fileSystemRepresentation, resolvedParent)) {
        return -1;
    }
    struct stat parentStat;
    if (lstat(resolvedParent, &parentStat) != 0 || !S_ISDIR(parentStat.st_mode)) {
        errno = ENOTDIR;
        return -1;
    }
    int parentFd = open(resolvedParent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (parentFd < 0) {
        return -1;
    }
    if (mkdirat(parentFd, leaf.fileSystemRepresentation, 0755) != 0 && errno != EEXIST) {
        saved = errno;
        close(parentFd);
        errno = saved;
        return -1;
    }
    int rootFd = openat(parentFd, leaf.fileSystemRepresentation,
                        O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    saved = errno;
    close(parentFd);
    if (rootFd < 0) {
        errno = saved;
        return -1;
    }

    struct stat createdStat;
    char fdPath[MAXPATHLEN];
    if (fstat(rootFd, &createdStat) != 0 || !S_ISDIR(createdStat.st_mode) ||
        fcntl(rootFd, F_GETPATH, fdPath) != 0 ||
        !LCTweakFDIsWithinRoot(rootFd, resolvedParent) ||
        strcmp(fdPath, resolvedParent) == 0) {
        close(rootFd);
        errno = EPERM;
        return -1;
    }
    size_t length = strlen(fdPath);
    if (length >= PATH_MAX) {
        close(rootFd);
        errno = ENAMETOOLONG;
        return -1;
    }
    memcpy(canonicalRoot, fdPath, length + 1);
    return rootFd;
}

/// Opens the per-tweak backup directory `<root>/<key>` without following any
/// symlink below the canonical root. When createIfMissing is YES, missing
/// intermediate directories and the final directory are created only after
/// each existing prefix has been validated as a real directory.
static int LCTweakOpenBackupDirectory(int rootFd,
                                      const char *canonicalRoot,
                                      NSString *key,
                                      BOOL createIfMissing) {
    NSString *leaf = nil;
    int parentFd = LCTweakOpenParentDirectory(rootFd, canonicalRoot, key,
                                              createIfMissing, &leaf);
    if (parentFd < 0) {
        return -1;
    }
    const char *leafName = leaf.fileSystemRepresentation;
    struct stat entryStat;
    memset(&entryStat, 0, sizeof(entryStat));
    if (fstatat(parentFd, leafName, &entryStat, AT_SYMLINK_NOFOLLOW) != 0) {
        int saved = errno;
        if (saved != ENOENT || !createIfMissing) {
            close(parentFd);
            errno = saved;
            return -1;
        }
        if (mkdirat(parentFd, leafName, 0755) != 0) {
            saved = errno;
            close(parentFd);
            errno = saved;
            return -1;
        }
    } else if (!S_ISDIR(entryStat.st_mode)) {
        int code = S_ISLNK(entryStat.st_mode) ? ELOOP : ENOTDIR;
        close(parentFd);
        errno = code;
        return -1;
    }

    int dirFd = openat(parentFd, leafName,
                       O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (dirFd < 0) {
        int saved = errno;
        close(parentFd);
        errno = saved;
        return -1;
    }
    struct stat dirStat;
    struct stat afterStat;
    memset(&dirStat, 0, sizeof(dirStat));
    memset(&afterStat, 0, sizeof(afterStat));
    if (fstat(dirFd, &dirStat) != 0 || !S_ISDIR(dirStat.st_mode) ||
        fstatat(parentFd, leafName, &afterStat, AT_SYMLINK_NOFOLLOW) != 0 ||
        !S_ISDIR(afterStat.st_mode) ||
        dirStat.st_dev != afterStat.st_dev || dirStat.st_ino != afterStat.st_ino ||
        !LCTweakFDIsWithinRoot(dirFd, canonicalRoot)) {
        close(dirFd);
        close(parentFd);
        errno = EPERM;
        return -1;
    }
    close(parentFd);
    return dirFd;
}

static BOOL LCTweakNameIsBackupCandidate(NSString *name) {
    if (![name isKindOfClass:[NSString class]] || name.length < 21 ||
        ![name.lowercaseString hasSuffix:@".dylib"]) {
        return NO;
    }
    for (NSUInteger i = 0; i < 15; i++) {
        unichar character = [name characterAtIndex:i];
        if (i == 8) {
            if (character != '-') {
                return NO;
            }
        } else if (character < '0' || character > '9') {
            return NO;
        }
    }
    // A real backup stamp is a valid date/time and the
    // suffix is one the writer produces ("", "-N",
    // "-migrated[-M]"). Anything else (99999999-999999,
    // "...evil.dylib") is not a backup: counting it let a
    // planted future-dated file shadow every real backup
    // as "latest" for rollback.
    int year = [[name substringWithRange:NSMakeRange(0, 4)]
        intValue];
    int month = [[name substringWithRange:NSMakeRange(4, 2)]
        intValue];
    int day = [[name substringWithRange:NSMakeRange(6, 2)]
        intValue];
    int hour = [[name substringWithRange:NSMakeRange(9, 2)]
        intValue];
    int minute = [[name substringWithRange:NSMakeRange(11, 2)]
        intValue];
    int second = [[name substringWithRange:NSMakeRange(13, 2)]
        intValue];
    if (month < 1 || month > 12 || day < 1 ||
        hour > 23 || minute > 59 || second > 60) {
        return NO;
    }
    // Real calendar date: Feb 31 / Apr 31 sort as plausible
    // stamps but no writer produces them.
    static const int daysInMonth[12] = {
        31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    int maxDay = daysInMonth[month - 1];
    if (month == 2 &&
        ((year % 4 == 0 && year % 100 != 0) || year % 400 == 0)) {
        maxDay = 29;
    }
    if (day > maxDay) {
        return NO;
    }
    const char *entryName = name.fileSystemRepresentation;
    size_t entryLength = entryName ? strlen(entryName) : 0;
    LCTweakBackupNameRank rank;
    return entryLength >= 21 &&
        LCTweakParseBackupSuffix(entryName + 15,
                                 entryLength - 21, &rank);
}

/// Collects timestamp-named .dylib entries in a validated backup directory.
/// When regularOnly is YES, symlinks and other non-regular entries are skipped
/// and their validated fstat identities are stored in outIdentities so callers
/// can revalidate device/inode before unlinking.
static NSArray<NSString *> *LCTweakBackupCandidateNames(
    int directoryFd,
    BOOL regularOnly,
    NSMutableDictionary<NSString *, NSValue *> *outIdentities,
    BOOL *outScanOK) {
    if (outScanOK) {
        *outScanOK = NO;
    }
    NSMutableArray<NSString *> *allNames = [NSMutableArray array];
    if (!LCTweakCollectEntryNames(directoryFd, allNames)) {
        return nil;
    }
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    for (NSString *name in allNames) {
        if (!LCTweakNameIsBackupCandidate(name)) {
            continue;
        }
        struct stat entryStat;
        if (fstatat(directoryFd, name.fileSystemRepresentation, &entryStat,
                    AT_SYMLINK_NOFOLLOW) != 0) {
            continue;
        }
        if (regularOnly && !S_ISREG(entryStat.st_mode)) {
            continue;
        }
        [candidates addObject:name];
        if (outIdentities && S_ISREG(entryStat.st_mode)) {
            outIdentities[name] = [NSValue valueWithBytes:&entryStat
                                                 objCType:@encode(struct stat)];
        }
    }
    // Timestamp, then numeric collision suffix (unsuffixed = 1, oldest of
    // its second). See LCTweakBackupNameCompare for why
    // localizedStandardCompare: cannot be used here.
    [candidates sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        int order = LCTweakBackupNameCompare(a.fileSystemRepresentation,
                                             b.fileSystemRepresentation);
        return order < 0 ? NSOrderedAscending
             : order > 0 ? NSOrderedDescending
                         : NSOrderedSame;
    }];
    if (outScanOK) {
        *outScanOK = YES;
    }
    return candidates;
}

static BOOL LCTweakBackupNameIsFutureDated(NSString *name);

static BOOL LCTweakPruneBackupDirectoryExempting(
                                        int directoryFd,
                                        const char *canonicalRoot,
                                        NSUInteger keepCount,
                                        NSString *exemptName) {
    if (!LCTweakFDIsWithinRoot(directoryFd, canonicalRoot)) {
        return NO;
    }
    NSMutableDictionary<NSString *, NSValue *> *identities = [NSMutableDictionary dictionary];
    BOOL scanOK = NO;
    NSArray<NSString *> *sorted = LCTweakBackupCandidateNames(directoryFd, YES,
                                                              identities, &scanOK);
    if (!scanOK || !sorted) {
        return NO;
    }
    if (sorted.count <= keepCount) {
        return YES;
    }
    // The exempt (just-published) backup counts toward
    // keepCount but is never the one removed: with
    // future-dated backups sorting newer than it, plain
    // keep-newest deleted the backup that was just created.
    // Future-dated names are removed first, then the oldest
    // real ones: a planted 2099 stamp used to occupy a
    // keepCount slot forever while real backups rotated
    // out under it (latest-selection already ignores it).
    // When every candidate is future-dated (skewed clock),
    // this still removes the oldest and keeps the newest.
    NSMutableArray<NSString *> *removalOrder =
        [NSMutableArray array];
    for (NSString *name in sorted) {
        if (LCTweakBackupNameIsFutureDated(name)) {
            [removalOrder addObject:name];
        }
    }
    for (NSString *name in sorted) {
        if (!LCTweakBackupNameIsFutureDated(name)) {
            [removalOrder addObject:name];
        }
    }
    NSUInteger removeCount = sorted.count - keepCount;
    NSUInteger removed = 0;
    for (NSUInteger i = 0; i < removalOrder.count &&
         removed < removeCount; i++) {
        NSString *name = removalOrder[i];
        if (exemptName.length &&
            [name isEqualToString:exemptName]) {
            continue;
        }
        removed++;
        NSValue *identity = identities[name];
        if (!identity || !LCTweakFDIsWithinRoot(directoryFd, canonicalRoot)) {
            return NO;
        }
        struct stat expected;
        struct stat current;
        memset(&expected, 0, sizeof(expected));
        memset(&current, 0, sizeof(current));
        [identity getValue:&expected];
        if (fstatat(directoryFd, name.fileSystemRepresentation, &current,
                    AT_SYMLINK_NOFOLLOW) != 0 ||
            !S_ISREG(current.st_mode) ||
            current.st_dev != expected.st_dev ||
            current.st_ino != expected.st_ino ||
            unlinkat(directoryFd, name.fileSystemRepresentation, 0) != 0) {
            return NO;
        }
    }
    return YES;
}

static BOOL LCTweakPruneBackupDirectory(int directoryFd,
                                        const char *canonicalRoot,
                                        NSUInteger keepCount) {
    return LCTweakPruneBackupDirectoryExempting(directoryFd,
                                                canonicalRoot,
                                                keepCount, nil);
}

/// YES when a candidate stamp is future-dated beyond 48h
/// (timezone travel / clock-skew grace; stamps are local
/// time). Future candidates stay prunable candidates —
/// a skewed-clock backup is still a real backup — but
/// they must not shadow real backups as "latest".
static BOOL LCTweakBackupNameIsFutureDated(NSString *name) {
    struct tm stampTime;
    memset(&stampTime, 0, sizeof(stampTime));
    stampTime.tm_year =
        [[name substringWithRange:NSMakeRange(0, 4)] intValue] - 1900;
    stampTime.tm_mon =
        [[name substringWithRange:NSMakeRange(4, 2)] intValue] - 1;
    stampTime.tm_mday =
        [[name substringWithRange:NSMakeRange(6, 2)] intValue];
    stampTime.tm_hour =
        [[name substringWithRange:NSMakeRange(9, 2)] intValue];
    stampTime.tm_min =
        [[name substringWithRange:NSMakeRange(11, 2)] intValue];
    int second =
        [[name substringWithRange:NSMakeRange(13, 2)] intValue];
    stampTime.tm_sec = second > 59 ? 59 : second;
    stampTime.tm_isdst = -1;
    time_t stampEpoch = mktime(&stampTime);
    return stampEpoch != (time_t)-1 &&
        stampEpoch > time(NULL) + 48 * 60 * 60;
}

static NSString *LCTweakNewestBackupName(int directoryFd,
                                         struct stat *outExpectedStat) {
    BOOL scanOK = NO;
    NSArray<NSString *> *all = LCTweakBackupCandidateNames(directoryFd, NO, nil, &scanOK);
    if (!scanOK || !all || all.count == 0) {
        return nil;
    }
    // Newest non-future candidate wins: one planted 2099
    // stamp otherwise becomes "latest" forever and rollback
    // restores it over every real backup. When every
    // candidate is future-dated (device clock was skewed
    // when they were written), the newest still wins rather
    // than reporting no backup at all.
    NSString *newestUsable = nil;
    for (NSString *name in all.reverseObjectEnumerator) {
        if (!LCTweakBackupNameIsFutureDated(name)) {
            newestUsable = name;
            break;
        }
    }
    // Fail closed (SEC-6): if the newest candidate is a
    // symlink/FIFO/other non-regular entry, report no
    // usable backup instead of silently falling back to
    // an older one — a planted entry must not redirect
    // or mask rollback state. A future-dated symlink is
    // still the newest entry: skipping it for the newest
    // usable real backup bypassed the fail-closed rule.
    struct stat newestStat;
    memset(&newestStat, 0, sizeof(newestStat));
    if (fstatat(directoryFd,
                all.lastObject.fileSystemRepresentation,
                &newestStat, AT_SYMLINK_NOFOLLOW) != 0 ||
        !S_ISREG(newestStat.st_mode)) {
        return nil;
    }
    NSString *candidate = newestUsable ?: all.lastObject;
    struct stat entryStat;
    memset(&entryStat, 0, sizeof(entryStat));
    if (fstatat(directoryFd,
                candidate.fileSystemRepresentation,
                &entryStat, AT_SYMLINK_NOFOLLOW) != 0 ||
        !S_ISREG(entryStat.st_mode)) {
        return nil;
    }
    if (outExpectedStat) {
        *outExpectedStat = entryStat;
    }
    return candidate;
}

static NSString *LCTweakCanonicalBackupPath(const char *canonicalRoot,
                                            NSString *key,
                                            NSString *fileName) {
    if (!canonicalRoot || !canonicalRoot[0] || !key.length || !fileName.length) {
        return nil;
    }
    NSString *root = [NSString stringWithUTF8String:canonicalRoot];
    if (!root.length) {
        return nil;
    }
    return [[root stringByAppendingPathComponent:key]
        stringByAppendingPathComponent:fileName];
}

static NSMutableDictionary<NSString *, NSNumber *> *
LCTweakBackupInUseCounts(void) {
    static NSMutableDictionary<NSString *, NSNumber *> *counts;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        counts = [NSMutableDictionary dictionary];
    });
    return counts;
}

/// First-seen on-disk spelling per normalized in-use key, so
/// LCUpdaterTweakBackupInUseDirectories keeps returning real
/// paths while matching itself is spelling-insensitive.
static NSMutableDictionary<NSString *, NSString *> *
LCTweakBackupInUseSpellings(void) {
    static NSMutableDictionary<NSString *, NSString *> *spellings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        spellings = [NSMutableDictionary dictionary];
    });
    return spellings;
}

/// In-use comparison key: standardized, "/private/var" and
/// "/private/tmp" folded, canonically composed, lowercased.
/// Marks are built from the backup key's spelling while
/// storage cleanup enumerates the directory's on-disk
/// spelling; after a case-only rename those differed and
/// cleanup no longer recognised the directory as in use.
static NSString *LCTweakBackupInUseKey(NSString *path) {
    NSString *standard = path.stringByStandardizingPath;
    if ([standard hasPrefix:@"/private/var/"]) {
        standard = [standard substringFromIndex:@"/private".length];
    } else if ([standard hasPrefix:@"/private/tmp/"]) {
        standard = [standard substringFromIndex:@"/private".length];
    }
    return [[standard precomposedStringWithCanonicalMapping]
        lowercaseString] ?: @"";
}

static NSString *LCTweakBackupDirectoryForUse(NSString *backupsRoot,
                                              NSString *relativePath) {
    NSString *key = LCUpdaterTweakBackupKey(relativePath, NO);
    if (!backupsRoot.length || !key.length) {
        return nil;
    }
    return [[backupsRoot stringByAppendingPathComponent:key]
        stringByStandardizingPath];
}

void LCUpdaterTweakBackupMarkInUse(NSString *backupsRoot,
                                   NSString *relativePath) {
    NSString *directory =
        LCTweakBackupDirectoryForUse(backupsRoot, relativePath);
    if (!directory.length) {
        return;
    }
    NSString *key = LCTweakBackupInUseKey(directory);
    NSMutableDictionary<NSString *, NSNumber *> *counts =
        LCTweakBackupInUseCounts();
    NSMutableDictionary<NSString *, NSString *> *spellings =
        LCTweakBackupInUseSpellings();
    @synchronized (counts) {
        counts[key] = @(counts[key].integerValue + 1);
        if (!spellings[key]) {
            spellings[key] = directory;
        }
    }
}

BOOL LCUpdaterTweakBackupUnmarkInUse(NSString *backupsRoot,
                                     NSString *relativePath) {
    NSString *directory =
        LCTweakBackupDirectoryForUse(backupsRoot, relativePath);
    if (!directory.length) {
        return NO;
    }
    NSString *key = LCTweakBackupInUseKey(directory);
    NSMutableDictionary<NSString *, NSNumber *> *counts =
        LCTweakBackupInUseCounts();
    NSMutableDictionary<NSString *, NSString *> *spellings =
        LCTweakBackupInUseSpellings();
    @synchronized (counts) {
        NSInteger current = counts[key].integerValue;
        if (current <= 0) {
            // B10: underflow diagnostic — an unmark without a
            // matching mark means a begin/end pair is unbalanced
            // somewhere; log it instead of silently absorbing.
            NSLog(@"LCAppUpdater: backup in-use underflow for %@ "
                  @"(unmark without mark)", relativePath ?: @"?");
            [counts removeObjectForKey:key];
            [spellings removeObjectForKey:key];
            return NO;
        }
        if (current == 1) {
            [counts removeObjectForKey:key];
            [spellings removeObjectForKey:key];
        } else {
            counts[key] = @(current - 1);
        }
        return YES;
    }
}

NSSet<NSString *> *LCUpdaterTweakBackupInUseDirectories(void) {
    NSMutableDictionary<NSString *, NSNumber *> *counts =
        LCTweakBackupInUseCounts();
    NSMutableDictionary<NSString *, NSString *> *spellings =
        LCTweakBackupInUseSpellings();
    NSMutableSet<NSString *> *directories = [NSMutableSet set];
    @synchronized (counts) {
        for (NSString *key in counts) {
            [directories addObject:spellings[key] ?: key];
        }
    }
    // The storage scan compares these against paths it
    // enumerates from disk, spelling-sensitively. The
    // first-seen spelling can differ from the on-disk one
    // ("/private/var" vs "/var", case-only rename since the
    // mark), and then an in-use backup directory read as
    // cleanable. Add the resolved on-disk spelling and the
    // /private-flipped variant of each; the scan matches
    // whichever spelling it enumerates.
    NSMutableSet<NSString *> *variants =
        [NSMutableSet setWithSet:directories];
    for (NSString *directory in directories) {
        char resolved[PATH_MAX];
        if (realpath(directory.fileSystemRepresentation,
                     resolved)) {
            [variants addObject:
                [NSString stringWithUTF8String:resolved]];
        }
        for (NSString *base in [variants copy]) {
            if ([base hasPrefix:@"/private/var/"] ||
                [base hasPrefix:@"/private/tmp/"]) {
                [variants addObject:
                    [base substringFromIndex:@"/private".length]];
            } else if ([base hasPrefix:@"/var/"] ||
                       [base hasPrefix:@"/tmp/"]) {
                [variants addObject:
                    [@"/private" stringByAppendingString:base]];
            }
        }
    }
    return [variants copy];
}

BOOL LCUpdaterTweakBackupPathIsInUse(NSString *path) {
    if (!path.length) {
        return NO;
    }
    NSString *key = LCTweakBackupInUseKey(path);
    NSMutableDictionary<NSString *, NSNumber *> *counts =
        LCTweakBackupInUseCounts();
    @synchronized (counts) {
        for (NSString *directoryKey in counts) {
            if ([key isEqualToString:directoryKey] ||
                [key hasPrefix:
                    [directoryKey stringByAppendingString:@"/"]]) {
                return YES;
            }
        }
    }
    return NO;
}

BOOL LCUpdaterTweakCreateBackup(NSString *backupsRoot,
                                NSString *relativePath,
                                NSString *sourcePath,
                                NSDate *date,
                                NSUInteger keepCount,
                                NSString **outFileName) {
    if (outFileName) {
        *outFileName = nil;
    }
    NSString *key = LCUpdaterTweakBackupKey(relativePath, NO);
    if (!backupsRoot.length || !key.length || !sourcePath.length || !date) {
        return NO;
    }
    int sourceFd = open(sourcePath.fileSystemRepresentation,
                        O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (sourceFd < 0) {
        return NO;
    }
    struct stat sourceStat;
    memset(&sourceStat, 0, sizeof(sourceStat));
    if (fstat(sourceFd, &sourceStat) != 0 || !S_ISREG(sourceStat.st_mode) ||
        sourceStat.st_size < 0 ||
        sourceStat.st_size > 256 * 1024 * 1024) {
        // Cap matches the .deb member ceiling: an unbounded
        // source was copied whole however large it had grown.
        close(sourceFd);
        return NO;
    }

    char canonicalRoot[PATH_MAX];
    int rootFd = LCTweakOpenRootDirectory(backupsRoot, YES, canonicalRoot);
    if (rootFd < 0) {
        close(sourceFd);
        return NO;
    }
    int dirFd = LCTweakOpenBackupDirectory(rootFd, canonicalRoot, key, YES);
    if (dirFd < 0) {
        close(rootFd);
        close(sourceFd);
        return NO;
    }
    if (!LCTweakFDIsWithinRoot(dirFd, canonicalRoot)) {
        close(dirFd);
        close(rootFd);
        close(sourceFd);
        return NO;
    }

    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *stamp = [formatter stringFromDate:date];
    if (!stamp.length) {
        close(dirFd);
        close(rootFd);
        close(sourceFd);
        return NO;
    }

    int targetFd = -1;
    NSString *candidateName = nil;
    mode_t fileMode = (mode_t)(sourceStat.st_mode & 0777);
    if (fileMode == 0) {
        fileMode = 0644;
    }
    for (NSUInteger suffix = 1; suffix <= 100000; suffix++) {
        if (!LCTweakFDIsWithinRoot(dirFd, canonicalRoot)) {
            break;
        }
        // suffix 1 is the unsuffixed timestamp name; collisions use -2, -3...
        NSString *name = suffix == 1
            ? [stamp stringByAppendingString:@".dylib"]
            : [NSString stringWithFormat:@"%@-%lu.dylib", stamp, (unsigned long)suffix];
        int fd = openat(dirFd, name.fileSystemRepresentation,
                        O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                        fileMode);
        if (fd >= 0) {
            targetFd = fd;
            candidateName = name;
            break;
        }
        if (errno != EEXIST) {
            break;
        }
    }
    if (targetFd < 0 || !candidateName.length) {
        close(dirFd);
        close(rootFd);
        close(sourceFd);
        return NO;
    }

    BOOL copied = YES;
    int64_t copiedBytes = 0;
    unsigned char buffer[65536];
    for (;;) {
        ssize_t readCount = read(sourceFd, buffer, sizeof(buffer));
        if (readCount < 0) {
            if (errno == EINTR) {
                continue;
            }
            copied = NO;
            break;
        }
        if (readCount == 0) {
            break;
        }
        copiedBytes += readCount;
        if (copiedBytes > sourceStat.st_size) {
            // Source grew during the copy: the backup would
            // be a torn mix of two versions.
            copied = NO;
            break;
        }
        size_t offset = 0;
        while (offset < (size_t)readCount) {
            ssize_t writeCount = write(targetFd, buffer + offset, (size_t)readCount - offset);
            if (writeCount < 0) {
                if (errno == EINTR) {
                    continue;
                }
                copied = NO;
                break;
            }
            if (writeCount == 0) {
                copied = NO;
                break;
            }
            offset += (size_t)writeCount;
        }
        if (!copied) {
            break;
        }
    }
    if (copied && !LCTweakFsyncFd(targetFd)) {
        // Durability before success (and before pruning the
        // older backups): close alone left the newest backup
        // possibly truncated after power loss, with the
        // older ones already pruned. AtomicCopyFile already
        // fsyncs; this path did not.
        copied = NO;
    }
    if (close(targetFd) != 0) {
        // A delayed write error surfacing at close must not
        // leave a truncated backup reported as created.
        copied = NO;
    }
    // Size-verify the copy against the source as opened: a
    // short copy (source truncated mid-read) or a source
    // whose size changed under us is not a backup of any
    // single version. The written file's size must match
    // the byte count too.
    struct stat sourceAfter;
    struct stat targetAfter;
    memset(&sourceAfter, 0, sizeof(sourceAfter));
    memset(&targetAfter, 0, sizeof(targetAfter));
    if (copied &&
        (copiedBytes != sourceStat.st_size ||
         fstat(sourceFd, &sourceAfter) != 0 ||
         sourceAfter.st_dev != sourceStat.st_dev ||
         sourceAfter.st_ino != sourceStat.st_ino ||
         sourceAfter.st_size != sourceStat.st_size ||
         fstatat(dirFd, candidateName.fileSystemRepresentation,
                 &targetAfter, AT_SYMLINK_NOFOLLOW) != 0 ||
         !S_ISREG(targetAfter.st_mode) ||
         targetAfter.st_size != copiedBytes)) {
        copied = NO;
    }
    if (!copied) {
        unlinkat(dirFd, candidateName.fileSystemRepresentation, 0);
        close(dirFd);
        close(rootFd);
        close(sourceFd);
        return NO;
    }

    if (keepCount == 0) {
        keepCount = 1;
    }
    // The directory entry must be durable before older
    // backups are pruned, or power loss can drop the new
    // entry after the old ones are gone. If the directory
    // fsync fails, keep the older backups (skip pruning);
    // the new backup itself is already fsynced.
    if (LCTweakFsyncFd(dirFd)) {
        // Pruning is best-effort: the new backup was created
        // safely even if an older entry cannot be removed.
        (void)LCTweakPruneBackupDirectoryExempting(dirFd, canonicalRoot,
                                                  keepCount, candidateName);
    }
    if (outFileName) {
        *outFileName = [candidateName copy];
    }
    close(dirFd);
    close(rootFd);
    close(sourceFd);
    return YES;
}

BOOL LCUpdaterTweakPruneBackups(NSString *backupsRoot,
                                NSString *relativePath,
                                NSUInteger keepCount) {
    NSString *key = LCUpdaterTweakBackupKey(relativePath, NO);
    if (!backupsRoot.length || !key.length) {
        return NO;
    }
    char canonicalRoot[PATH_MAX];
    int rootFd = LCTweakOpenRootDirectory(backupsRoot, NO, canonicalRoot);
    if (rootFd < 0) {
        return errno == ENOENT ? YES : NO;
    }
    int dirFd = LCTweakOpenBackupDirectory(rootFd, canonicalRoot, key, NO);
    if (dirFd < 0) {
        int saved = errno;
        close(rootFd);
        return saved == ENOENT ? YES : NO;
    }
    BOOL ok = LCTweakPruneBackupDirectory(dirFd, canonicalRoot, keepCount);
    close(dirFd);
    close(rootFd);
    return ok;
}

/// Keep-count prune that never deletes exemptFileName (the
/// backup just published by the caller), even when
/// future-dated backups sort newer than it. Declared for
/// callers in LCUpdaterTweaks.m until the header catches up.
BOOL LCUpdaterTweakPruneBackupsExemptingFile(NSString *backupsRoot,
                                            NSString *relativePath,
                                            NSUInteger keepCount,
                                            NSString *exemptFileName) {
    NSString *key = LCUpdaterTweakBackupKey(relativePath, NO);
    if (!backupsRoot.length || !key.length) {
        return NO;
    }
    char canonicalRoot[PATH_MAX];
    int rootFd = LCTweakOpenRootDirectory(backupsRoot, NO, canonicalRoot);
    if (rootFd < 0) {
        return errno == ENOENT ? YES : NO;
    }
    int dirFd = LCTweakOpenBackupDirectory(rootFd, canonicalRoot, key, NO);
    if (dirFd < 0) {
        int saved = errno;
        close(rootFd);
        return saved == ENOENT ? YES : NO;
    }
    BOOL ok = LCTweakPruneBackupDirectoryExempting(dirFd, canonicalRoot,
                                                   keepCount,
                                                   exemptFileName);
    close(dirFd);
    close(rootFd);
    return ok;
}

NSString *LCUpdaterTweakLatestBackupPath(NSString *backupsRoot,
                                         NSString *relativePath) {
    NSString *key = LCUpdaterTweakBackupKey(relativePath, NO);
    if (!backupsRoot.length || !key.length) {
        return nil;
    }
    char canonicalRoot[PATH_MAX];
    int rootFd = LCTweakOpenRootDirectory(backupsRoot, NO, canonicalRoot);
    if (rootFd < 0) {
        return nil;
    }
    int dirFd = LCTweakOpenBackupDirectory(rootFd, canonicalRoot, key, NO);
    if (dirFd < 0) {
        close(rootFd);
        return nil;
    }
    NSString *name = LCTweakNewestBackupName(dirFd, NULL);
    NSString *path = name ? LCTweakCanonicalBackupPath(canonicalRoot, key, name) : nil;
    close(dirFd);
    close(rootFd);
    return path;
}

NSData *LCUpdaterTweakReadLatestBackupData(NSString *backupsRoot,
                                           NSString *relativePath,
                                           NSString **outFileName) {
    if (outFileName) {
        *outFileName = nil;
    }
    NSString *key = LCUpdaterTweakBackupKey(relativePath, NO);
    if (!backupsRoot.length || !key.length) {
        return nil;
    }
    char canonicalRoot[PATH_MAX];
    int rootFd = LCTweakOpenRootDirectory(backupsRoot, NO, canonicalRoot);
    if (rootFd < 0) {
        return nil;
    }
    int dirFd = LCTweakOpenBackupDirectory(rootFd, canonicalRoot, key, NO);
    if (dirFd < 0) {
        close(rootFd);
        return nil;
    }
    struct stat expectedStat;
    memset(&expectedStat, 0, sizeof(expectedStat));
    NSString *name = LCTweakNewestBackupName(dirFd, &expectedStat);
    if (!name.length) {
        close(dirFd);
        close(rootFd);
        return nil;
    }
    if (!LCTweakFDIsWithinRoot(dirFd, canonicalRoot)) {
        close(dirFd);
        close(rootFd);
        return nil;
    }
    int fileFd = openat(dirFd, name.fileSystemRepresentation,
                        O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fileFd < 0) {
        close(dirFd);
        close(rootFd);
        return nil;
    }
    struct stat openedStat;
    struct stat currentStat;
    memset(&openedStat, 0, sizeof(openedStat));
    memset(&currentStat, 0, sizeof(currentStat));
    BOOL regularAndStable =
        fstat(fileFd, &openedStat) == 0 &&
        S_ISREG(openedStat.st_mode) &&
        openedStat.st_dev == expectedStat.st_dev &&
        openedStat.st_ino == expectedStat.st_ino &&
        fstatat(dirFd, name.fileSystemRepresentation, &currentStat,
                AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(currentStat.st_mode) &&
        currentStat.st_dev == expectedStat.st_dev &&
        currentStat.st_ino == expectedStat.st_ino &&
        LCTweakFDIsWithinRoot(dirFd, canonicalRoot);
    if (!regularAndStable) {
        close(fileFd);
        close(dirFd);
        close(rootFd);
        return nil;
    }
    // Name is reported only for a backup actually opened and
    // validated: callers read a name with nil data as "damaged
    // backup", which must not mask "no usable backup".
    if (outFileName) {
        *outFileName = [name copy];
    }

    // Cap the whole-file read (256 MB, the .deb member
    // ceiling): a backup grown/swapped to multi-GB was read
    // into memory whole before any validation. Oversize
    // returns nil with the name set, i.e. "damaged backup",
    // so rollback quarantines it instead of jetsamming.
    if (openedStat.st_size < 0 ||
        openedStat.st_size > 256 * 1024 * 1024) {
        close(fileFd);
        close(dirFd);
        close(rootFd);
        return nil;
    }
    NSMutableData *data =
        [NSMutableData dataWithCapacity:(NSUInteger)openedStat.st_size];
    BOOL readOK = YES;
    unsigned char buffer[65536];
    for (;;) {
        ssize_t readCount = read(fileFd, buffer, sizeof(buffer));
        if (readCount < 0) {
            if (errno == EINTR) {
                continue;
            }
            readOK = NO;
            break;
        }
        if (readCount == 0) {
            break;
        }
        if ((int64_t)data.length + readCount > openedStat.st_size) {
            readOK = NO;
            break;
        }
        [data appendBytes:buffer length:(NSUInteger)readCount];
    }
    struct stat afterStat;
    memset(&afterStat, 0, sizeof(afterStat));
    if (readOK &&
        ((int64_t)data.length != openedStat.st_size ||
         fstat(fileFd, &afterStat) != 0 ||
         afterStat.st_dev != openedStat.st_dev ||
         afterStat.st_ino != openedStat.st_ino ||
         afterStat.st_size != openedStat.st_size)) {
        readOK = NO;
    }
    close(fileFd);
    close(dirFd);
    close(rootFd);
    return readOK ? [data copy] : nil;
}
