// LCAppUpdater — Tweaks takeover: scan, enable/disable, delete, rename,
// sign, update sources, check/install updates, import.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTweaks.h"
#import "LCUpdaterAutoCheckPolicy.h"
#import "LCUpdaterBadgePolicy.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterDeb.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterFileHashPolicy.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterMachO.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterNotifications.h"
#import "LCUpdaterRepoImportPolicy.h"
#import "LCUpdaterService.h"
#import "LCUpdaterStoragePolicy.h"
#import "LCUpdaterTweakConflictPolicy.h"
#import "LCUpdaterTweakMovePolicy.h"
#import "LCUpdaterUIAddOnsPolicy.h"
#import <arpa/inet.h>
#import <dlfcn.h>
#import <errno.h>
#import <fcntl.h>
#import <float.h>
#import <math.h>
#import <string.h>
#import <mach-o/loader.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <unistd.h>

NSString * const LCUpdaterTweakSourcesDefaultsKey = @"LCAppUpdaterTweakSources";
NSString * const LCUpdaterTweakUpdatesDidChangeNotification = @"LCUpdaterTweakUpdatesDidChange";
NSString * const LCUpdaterOrphanTransfersDidChangeNotification = @"LCUpdaterOrphanTransfersDidChange";

typedef id (*LCTweakIdImp)(id, SEL);
typedef id (*LCTweakSignFilesImp)(id, SEL, NSArray *, void (^)(BOOL, NSError *));

/// Name key for every dedupe/match/claim comparison: APFS is
/// normalization-insensitive, so NFC and NFD spellings of one
/// name are the same file. Lowercase alone let normalization
/// twins bypass dedupe and overwrite each other; canonical
/// composition first makes them one key.
static NSString *LCTweakNameKey(NSString *name) {
    return [[name precomposedStringWithCanonicalMapping]
        lowercaseString] ?: @"";
}

/// Cache freshness with a sane age: a timestamp in the
/// future (clock moved backwards after it was stamped)
/// has a negative age, which a plain `age < ttl` read as
/// fresh for as long as the clock stayed behind.
static BOOL LCTweakDateIsFresh(NSDate *date, NSTimeInterval ttl) {
    if (!date) {
        return NO;
    }
    NSTimeInterval age = -[date timeIntervalSinceNow];
    return age >= 0 && age < ttl;
}

/// Both spellings of a tweak path: enabled and disabled.
/// Orphan-binding checks must test both — building the
/// pair as @[key, stripped + ".disabled"] tested the
/// disabled spelling twice when the key itself was
/// ".disabled", so a surviving enabled twin read as
/// "old location gone" and its binding could transfer
/// away while it was still loading.
static NSArray<NSString *> *LCTweakOldLocationVariants(
    NSString *relativePath) {
    NSString *stripped =
        LCUpdaterTweakPathByStrippingDisabled(relativePath ?: @"");
    return @[stripped,
             [stripped stringByAppendingString:@".disabled"]];
}

/// Leaf name truncated to at most `maxBytes` UTF-8 bytes on a
/// composed-character boundary. Staging names append a suffix
/// to the tweak's own name ("<name>.lcXXXXXX" backup staging,
/// "<name>.<UUID>.rename" case-only rename): a legal
/// 247-255-byte file name overflowed NAME_MAX with the suffix
/// and the backup/rename failed every time. The suffix (with
/// its randomness) still distinguishes staging dirs; only the
/// copied prefix shortens.
static NSString *LCTweakLeafTruncatedToBytes(NSString *leaf,
                                             NSUInteger maxBytes) {
    if ([leaf lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <=
        maxBytes) {
        return leaf;
    }
    NSMutableString *out = [NSMutableString string];
    NSUInteger used = 0;
    NSUInteger index = 0;
    while (index < leaf.length) {
        NSRange range =
            [leaf rangeOfComposedCharacterSequenceAtIndex:index];
        NSString *piece = [leaf substringWithRange:range];
        NSUInteger bytes =
            [piece lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (used + bytes > maxBytes) {
            break;
        }
        [out appendString:piece];
        used += bytes;
        index = NSMaxRange(range);
    }
    // One composed sequence longer than the budget: keep a
    // plain marker so the staging name stays recognizable.
    return out.length ? out : @"lc";
}

/// Defined in LCUpdaterTweakState.m (not yet in its header):
/// keep-count prune that never deletes the named just-published
/// backup, even when future-dated backups sort newer than it.
extern BOOL LCUpdaterTweakPruneBackupsExemptingFile(
    NSString *backupsRoot, NSString *relativePath,
    NSUInteger keepCount, NSString *exemptFileName);

static NSError *LCTweakError(NSString *message) {
    return [NSError errorWithDomain:@"LCAppUpdater.Tweaks" code:1 userInfo:@{NSLocalizedDescriptionKey: message ?: LCLocalized(@"Unknown Error")}];
}

/// LiveContainer's loader and this plugin itself, by plain file
/// name in any letter case. The case-insensitive filesystem
/// treats "tweakloader.dylib" as the loader, so every guard
/// must too (a case-sensitive isTweakLoader flag let a
/// lowercase loader be disabled/deleted/renamed).
static BOOL LCTweakNameIsLoaderOrSelf(NSString *fileName) {
    NSString *lower = fileName.lastPathComponent.lowercaseString;
    if ([lower hasSuffix:@".disabled"]) {
        lower = [lower substringToIndex:lower.length - @".disabled".length];
    }
    return [lower isEqualToString:@"tweakloader.dylib"] ||
        [lower isEqualToString:@"lcappupdater.dylib"];
}

/// Defined with the file operations below; declared here so
/// registry/binding mutations can refuse secondary instances.
static BOOL LCTweakMultiLCGuardAllows(NSError **error);

/// A Tweaks-relative path made only of plain visible components:
/// no absolute prefix, no "." / ".." / dotfile components. Used
/// wherever a caller-supplied relative path is joined onto the
/// Tweaks root, so "../" can never address files outside it.
static BOOL LCTweakRelativePathIsSafe(NSString *relativePath) {
    if (!relativePath.length || [relativePath hasPrefix:@"/"]) {
        return NO;
    }
    for (NSString *component in
         [relativePath componentsSeparatedByString:@"/"]) {
        if (!component.length || [component hasPrefix:@"."]) {
            return NO;
        }
    }
    return YES;
}

/// Download URLs for tweak payloads: http/https with a host
/// only. A file:// (or ftp:/data:) URL handed to the download
/// pipeline would read local files / non-web schemes as if
/// they were a remote tweak.
static BOOL LCTweakURLIsWeb(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    return ([scheme isEqualToString:@"https"] ||
            [scheme isEqualToString:@"http"]) && url.host.length > 0;
}

/// Cleartext policy for tweak payloads (direct/.deb sources and
/// URL imports): plain http is refused for public hosts — a
/// network attacker could swap the dylib in transit — and is
/// allowed only for a provably local host (LAN / private /
/// loopback / link-local / reserved-local name), where the save-source
/// editor's existing "Insecure HTTP Source" confirmation is the
/// consent step and every fetch is logged as local-network
/// cleartext. A public name that merely resolves to a LAN
/// address is not provably local and must use https (or the
/// LAN name/IP). Weird inet_aton spellings (2130706433,
/// 0x08080808, 127.1, 0177.0.0.1) are never local here: they
/// can encode a public address while looking non-numeric, so
/// http to them is refused outright.
static BOOL LCTweakIPv4BytesAreLocal(const uint8_t b[4]) {
    if (b[0] == 10 || b[0] == 127) {
        return YES; // private, loopback
    }
    if (b[0] == 100 && (b[1] & 0xC0) == 0x40) {
        return YES; // 100.64.0.0/10 CGNAT (incl. Tailscale)
    }
    if (b[0] == 169 && b[1] == 254) {
        return YES; // link-local
    }
    if (b[0] == 172 && (b[1] & 0xF0) == 0x10) {
        return YES; // 172.16.0.0/12 private
    }
    if (b[0] == 192 && b[1] == 168) {
        return YES; // private
    }
    return NO;
}

static BOOL LCTweakHostIsLocal(NSString *rawHost) {
    NSString *host = rawHost.lowercaseString ?: @"";
    // Zone id (fe80::1%en0): judge the address, not the zone.
    NSRange zone = [host rangeOfString:@"%"];
    if (zone.location != NSNotFound) {
        host = [host substringToIndex:zone.location];
    }
    while ([host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    if (!host.length) {
        return NO;
    }
    if ([host containsString:@":"]) {
        struct in6_addr addr;
        if (inet_pton(AF_INET6, host.UTF8String, &addr) != 1) {
            return NO;
        }
        const uint8_t *b = addr.s6_addr;
        static const uint8_t mappedPrefix[12] = {
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF};
        if (memcmp(b, mappedPrefix, 12) == 0) {
            return LCTweakIPv4BytesAreLocal(b + 12);
        }
        BOOL loopback = b[15] == 1;
        for (int i = 0; i < 15; i++) {
            loopback = loopback && b[i] == 0;
        }
        return loopback || (b[0] & 0xFE) == 0xFC || // ::1, fc00::/7
            (b[0] == 0xFE && (b[1] & 0xC0) == 0x80); // fe80::/10
    }
    NSCharacterSet *numeric = [NSCharacterSet
        characterSetWithCharactersInString:@"0123456789."];
    if ([host rangeOfCharacterFromSet:
            numeric.invertedSet].location == NSNotFound) {
        NSArray<NSString *> *parts =
            [host componentsSeparatedByString:@"."];
        if (parts.count != 4) {
            return NO;
        }
        uint8_t bytes[4];
        for (NSUInteger i = 0; i < 4; i++) {
            NSString *part = parts[i];
            if (!part.length || part.length > 3 ||
                (part.length > 1 && [part hasPrefix:@"0"])) {
                return NO; // empty / octal-looking leading zero
            }
            NSInteger value = part.integerValue;
            if (value < 0 || value > 255) {
                return NO;
            }
            bytes[i] = (uint8_t)value;
        }
        return LCTweakIPv4BytesAreLocal(bytes);
    }
    if ([host hasPrefix:@"0x"]) {
        return NO; // hex inet_aton form
    }
    // Names: only suffixes that are reserved for local
    // use and cannot resolve on the public DNS —
    // localhost (RFC 6761), .local mDNS (RFC 6762),
    // home.arpa (RFC 8375), .internal (ICANN-reserved
    // for private use). Single-label hosts and
    // .home/.corp/.lan/.intranet/.private are NOT local:
    // nothing reserves them, a public resolver/search
    // domain can resolve them off-LAN, and plain HTTP to
    // them would ship a swappable payload. Use the LAN
    // IP, a .local name, or https for those.
    return [host isEqualToString:@"localhost"] ||
        [host isEqualToString:@"home.arpa"] ||
        [host hasSuffix:@".localhost"] ||
        [host hasSuffix:@".local"] ||
        [host hasSuffix:@".internal"] ||
        [host hasSuffix:@".home.arpa"];
}

static BOOL LCTweakURLIsPublicHTTP(NSURL *url) {
    return [url.scheme.lowercaseString isEqualToString:@"http"] &&
        url.host.length > 0 && !LCTweakHostIsLocal(url.host);
}

static BOOL LCTweakURLIsLocalHTTP(NSURL *url) {
    return [url.scheme.lowercaseString isEqualToString:@"http"] &&
        url.host.length > 0 && LCTweakHostIsLocal(url.host);
}

/// YES when a direct/.deb source points at public cleartext.
/// GitHub sources carry no URL (https API + asset policy).
static BOOL LCTweakSourceIsPublicHTTP(LCUpdaterTweakSource *source) {
    if (![source.kind isEqualToString:@"direct"] &&
        ![source.kind isEqualToString:@"deb"]) {
        return NO;
    }
    return LCTweakURLIsPublicHTTP(LCSafeURL(source.urlString, nil));
}

static NSString *LCTweakPublicHTTPMessage(void) {
    return LCLocalized(@"Public tweak sources must use HTTPS. Plain HTTP is only allowed for local network addresses.");
}

/// Local-network cleartext stays visible in the log (origin
/// only, credentials stripped) so an allowed LAN fetch is
/// never mistaken for an https one.
static void LCTweakLogLocalHTTP(NSURL *url, NSString *context) {
    LCUpdaterLog(@"Plain HTTP tweak %@ from local-network host %@ "
                 @"(public HTTP sources require HTTPS)",
                 context, LCUpdaterDiagnosticSourceOrigin(url));
}

/// The one dylib of a .deb that a single-tweak update may
/// install: the member matching the confirmed item's name, or
/// the sole member of a single-dylib .deb (renamed tweak).
/// nil when a multi-dylib .deb has no name match — the other
/// members were never confirmed for this item and must not
/// be installed by its update. (New .deb imports keep every
/// member; they go through prepareDebData:/installDebPlan:.)
static NSString *LCTweakMatchedDebDylibPath(
        NSArray<NSString *> *extracted, NSString *displayName) {
    NSString *wanted = LCTweakNameKey(displayName);
    for (NSString *path in extracted) {
        if ([LCTweakNameKey(path.lastPathComponent)
                isEqualToString:wanted]) {
            return path;
        }
    }
    return extracted.count == 1 ? extracted.firstObject : nil;
}

/// Root name key of an extracted .deb member: the extractor
/// renames a same-basename twin (rootless/rootful copies, or
/// NFC/NFD spellings of one name) to "<stem>-2.dylib",
/// "-3", ... instead of refusing it, so the twin matches no
/// existing copy and used to install beside the first as a
/// second enabled copy — the double injection the conflict
/// precheck exists to prevent, bypassed inside one package.
/// Strip a trailing "-<n>" (n >= 2) from the stem; the caller
/// only treats it as a twin when the unstripped root is also
/// present, so a lone legit "Foo-2.dylib" member is kept.
static NSString *LCTweakDebMemberRootKey(NSString *fileName) {
    NSString *key = LCTweakNameKey(fileName);
    if (![key hasSuffix:@".dylib"]) {
        return key;
    }
    NSString *stem = [key substringToIndex:
        key.length - @".dylib".length];
    NSRange hyphen = [stem rangeOfString:@"-"
                                 options:NSBackwardsSearch];
    if (hyphen.location == NSNotFound || hyphen.location == 0) {
        return key;
    }
    NSString *digits = [stem substringFromIndex:hyphen.location + 1];
    if (!digits.length || digits.length > 6) {
        return key;
    }
    for (NSUInteger i = 0; i < digits.length; i++) {
        unichar c = [digits characterAtIndex:i];
        if (c < '0' || c > '9') {
            return key;
        }
    }
    if (digits.integerValue < 2) {
        return key;
    }
    return [[stem substringToIndex:hyphen.location]
        stringByAppendingString:@".dylib"];
}

/// Drops same-root twins from an extracted .deb member list,
/// keeping one copy per root name (the member actually named
/// as the root when present, else the first) and reporting
/// the duplicated root display names so the duplicate card
/// can prompt before anything installs. Members whose root
/// appears only once — including a lone "Foo-2.dylib" — are
/// all kept, in extractor order.
static NSArray<NSString *> *LCTweakDebMembersDeduped(
        NSArray<NSString *> *extracted,
        NSArray<NSString *> **outDuplicateNames) {
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *>
        *byRoot = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *rootOrder = [NSMutableArray array];
    for (NSString *path in extracted) {
        NSString *root = LCTweakDebMemberRootKey(path.lastPathComponent);
        NSMutableArray<NSString *> *group = byRoot[root];
        if (!group) {
            group = [NSMutableArray array];
            byRoot[root] = group;
            [rootOrder addObject:root];
        }
        [group addObject:path];
    }
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    NSMutableArray<NSString *> *duplicates = [NSMutableArray array];
    for (NSString *root in rootOrder) {
        NSArray<NSString *> *group = byRoot[root];
        BOOL rootPresent = NO;
        for (NSString *path in group) {
            if ([LCTweakNameKey(path.lastPathComponent)
                    isEqualToString:root]) {
                rootPresent = YES;
                break;
            }
        }
        if (group.count == 1 || !rootPresent) {
            [kept addObjectsFromArray:group];
            continue;
        }
        NSString *chosen = nil;
        for (NSString *path in group) {
            if ([LCTweakNameKey(path.lastPathComponent)
                    isEqualToString:root]) {
                chosen = path;
                break;
            }
        }
        [kept addObject:chosen ?: group.firstObject];
        [duplicates addObject:
            (chosen ?: group.firstObject).lastPathComponent];
    }
    if (outDuplicateNames) {
        *outDuplicateNames = duplicates;
    }
    return kept;
}

/// In-flight operation key for a relative path: enabled and
/// disabled copies of one tweak share a key, letter case
/// folded, so operations on either spelling serialize.
static NSString *LCTweakOperationKey(NSString *relativePath) {
    NSString *key = LCTweakNameKey(relativePath);
    if ([key hasSuffix:@".disabled"]) {
        key = [key substringToIndex:key.length - @".disabled".length];
    }
    return key;
}

/// YES when every component of root/relativePath exists and
/// none is a symlink (intermediates must be directories).
/// Checking only the final component let "Link/Foo.dylib"
/// (Link -> outside the Tweaks root) validate as inside it:
/// delete/replace/backup then acted on the outside file.
/// The root itself may be a symlink (app-group /var alias);
/// only components below it are walked.
static BOOL LCTweakPathHasNoSymlinkComponents(NSString *root,
                                              NSString *relativePath) {
    NSArray<NSString *> *components =
        [relativePath componentsSeparatedByString:@"/"];
    NSString *cumulative = root;
    for (NSUInteger i = 0; i < components.count; i++) {
        cumulative = [cumulative
            stringByAppendingPathComponent:components[i]];
        struct stat componentStat;
        if (lstat(cumulative.fileSystemRepresentation,
                  &componentStat) != 0 ||
            S_ISLNK(componentStat.st_mode) ||
            (i + 1 < components.count &&
             !S_ISDIR(componentStat.st_mode))) {
            return NO;
        }
    }
    return components.count > 0;
}

/// Journal rollback only: ensure root/relativeParent
/// exists as real directories, recreating components the
/// failed install (or the user) deleted. Without this a
/// deleted parent folder failed the symlink walk forever:
/// the snapshot could never restore, the created file
/// could never be removed, and the journal retried (and
/// blocked) on every launch. Each component is judged
/// before it is created and re-judged after: an existing
/// symlink/file component is refused, never followed or
/// replaced; a missing one is mkdir'd singly (no
/// intermediate-directory creation through an unchecked
/// chain). The root itself may be a symlink (app-group
/// alias) but must exist as a directory; a missing root
/// is recreated the same way, component by component
/// from its parent.
static BOOL LCTweakEnsureParentDirectory(NSString *root,
                                         NSString *relativeParent) {
    if (!root.length) {
        return NO;
    }
    struct stat rootStat;
    if (lstat(root.fileSystemRepresentation, &rootStat) != 0) {
        if (errno != ENOENT) {
            return NO;
        }
        NSString *parent = root.stringByDeletingLastPathComponent;
        if (!parent.length ||
            [parent isEqualToString:root] ||
            !LCTweakEnsureParentDirectory(parent, @"") ||
            mkdir(root.fileSystemRepresentation, 0755) != 0) {
            return NO;
        }
        if (lstat(root.fileSystemRepresentation, &rootStat) != 0) {
            return NO;
        }
    }
    // stat (follow) for the root only: it may be an alias.
    struct stat followed;
    if (stat(root.fileSystemRepresentation, &followed) != 0 ||
        !S_ISDIR(followed.st_mode)) {
        return NO;
    }
    if (!relativeParent.length) {
        return YES;
    }
    NSString *cumulative = root;
    for (NSString *component in
         [relativeParent componentsSeparatedByString:@"/"]) {
        if (!component.length ||
            [component isEqualToString:@"."] ||
            [component isEqualToString:@".."]) {
            return NO;
        }
        cumulative = [cumulative
            stringByAppendingPathComponent:component];
        struct stat componentStat;
        if (lstat(cumulative.fileSystemRepresentation,
                  &componentStat) != 0) {
            if (errno != ENOENT ||
                mkdir(cumulative.fileSystemRepresentation,
                      0755) != 0 ||
                lstat(cumulative.fileSystemRepresentation,
                      &componentStat) != 0) {
                return NO;
            }
        }
        if (S_ISLNK(componentStat.st_mode) ||
            !S_ISDIR(componentStat.st_mode)) {
            return NO;
        }
    }
    return LCTweakPathHasNoSymlinkComponents(root,
                                             relativeParent);
}

/// Rest of `key` after `prefix` when key equals prefix or sits
/// under it (case/normalization-insensitive), else nil. The
/// rest is cut by component count, not character count: an
/// NFD key is longer than its NFC prefix, so substring by
/// prefix length would corrupt the migrated name.
static NSString *LCTweakRestAfterPrefix(NSString *key,
                                        NSString *prefix) {
    if (!key.length || !prefix.length) {
        return nil;
    }
    if ([LCTweakNameKey(key) isEqualToString:LCTweakNameKey(prefix)]) {
        return @"";
    }
    NSString *childPrefix = [prefix stringByAppendingString:@"/"];
    if (![LCTweakNameKey(key) hasPrefix:LCTweakNameKey(childPrefix)]) {
        return nil;
    }
    NSArray<NSString *> *keyParts =
        [key componentsSeparatedByString:@"/"];
    NSUInteger prefixParts =
        [prefix componentsSeparatedByString:@"/"].count;
    if (keyParts.count <= prefixParts) {
        return nil;
    }
    return [[keyParts subarrayWithRange:
        NSMakeRange(prefixParts, keyParts.count - prefixParts)]
        componentsJoinedByString:@"/"];
}

/// Moves every entry at/under oldPrefix to newPrefix in a
/// path-keyed dictionary (registry, source errors, hash stash).
/// Case-only rename hazard: the dictionary can hold BOTH
/// spellings (Foo.dylib and foo.dylib); a naive
/// assign-then-remove loop deleted the entry when the
/// target-spelling key was processed after the source key
/// (assign overwrote it, remove then removed the new key),
/// and which value survived depended on dictionary order.
/// Exact-spelling source keys win; a key already spelled as
/// its target is skipped (kept), and target variants are
/// deleted before the winning source value is assigned.
static BOOL LCTweakMigrateDictionaryPrefix(
        NSMutableDictionary *dict, NSString *oldPrefix,
        NSString *newPrefix) {
    if (!dict || !oldPrefix.length || !newPrefix.length ||
        [oldPrefix isEqualToString:newPrefix]) {
        return NO;
    }
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (id key in dict) {
        if ([key isKindOfClass:[NSString class]] &&
            LCTweakRestAfterPrefix((NSString *)key, oldPrefix)) {
            [keys addObject:(NSString *)key];
        }
    }
    if (!keys.count) {
        return NO;
    }
    NSString *exactChild = [oldPrefix stringByAppendingString:@"/"];
    [keys sortUsingComparator:^NSComparisonResult(NSString *a,
                                                  NSString *b) {
        BOOL aExact = [a isEqualToString:oldPrefix] ||
                      [a hasPrefix:exactChild];
        BOOL bExact = [b isEqualToString:oldPrefix] ||
                      [b hasPrefix:exactChild];
        if (aExact != bExact) {
            return aExact ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a compare:b];
    }];
    BOOL changed = NO;
    for (NSString *key in keys) {
        id value = dict[key];
        if (!value) {
            continue; // deleted as a target variant below
        }
        NSString *rest = LCTweakRestAfterPrefix(key, oldPrefix) ?: @"";
        NSString *newKey = rest.length
            ? [newPrefix stringByAppendingFormat:@"/%@", rest]
            : newPrefix;
        if ([key isEqualToString:newKey]) {
            continue; // already at the target spelling: keep it
        }
        // Delete every case/normalization variant of the
        // target first, so the assignment below is the only
        // entry for that path and the source removal cannot
        // delete it again.
        NSString *targetKey = LCTweakNameKey(newKey);
        for (id existing in dict.allKeys) {
            if ([existing isKindOfClass:[NSString class]] &&
                ![existing isEqualToString:key] &&
                [LCTweakNameKey((NSString *)existing)
                    isEqualToString:targetKey]) {
                [dict removeObjectForKey:existing];
                changed = YES;
            }
        }
        dict[newKey] = value;
        [dict removeObjectForKey:key];
        changed = YES;
    }
    return changed;
}

/// Deletes every case/normalization variant of relativePath
/// except the exact spelling (ambiguous variants included:
/// LCUpdaterRegistryKeyForPath refuses to guess among them,
/// which used to leave ghost entries beside the new exact
/// one). Returns YES when anything was removed.
static BOOL LCTweakDeletePathVariants(NSMutableDictionary *dict,
                                      NSString *relativePath) {
    NSString *targetKey = LCTweakNameKey(relativePath);
    BOOL changed = NO;
    for (id existing in dict.allKeys) {
        if ([existing isKindOfClass:[NSString class]] &&
            ![existing isEqualToString:relativePath] &&
            [LCTweakNameKey((NSString *)existing)
                isEqualToString:targetKey]) {
            [dict removeObjectForKey:existing];
            changed = YES;
        }
    }
    return changed;
}

/// Whole-file read caps for local imports, matching the
/// validators downstream (Mach-O dylib cap, .deb cap):
/// reading first and checking size after let a multi-GB
/// local file jetsam the plugin before any validation ran.
static const int64_t kLCTweakMaxDylibBytes = 32 * 1024 * 1024;
static const int64_t kLCTweakMaxDebBytes = 272 * 1024 * 1024;

/// YES when path is a regular file (a symlink is followed
/// for the size check only; callers that must not follow
/// links check that separately) with 0 < size <= cap.
/// lstat/stat first, so an oversized file is refused
/// without being read into memory.
static BOOL LCTweakFileSizeWithinCap(NSString *path, int64_t cap) {
    struct stat fileStat;
    if (!path.length ||
        lstat(path.fileSystemRepresentation, &fileStat) != 0) {
        return NO;
    }
    if (S_ISLNK(fileStat.st_mode) &&
        stat(path.fileSystemRepresentation, &fileStat) != 0) {
        return NO;
    }
    return S_ISREG(fileStat.st_mode) && fileStat.st_size > 0 &&
        fileStat.st_size <= cap;
}

static const int64_t kLCTweakMaxExtractedBytes = 256 * 1024 * 1024;
static const int64_t kLCTweakMaxManifestBytes = 4 * 1024 * 1024;
/// Backup metadata sidecar: a handful of keep-3 entries, each
/// a version/source/date triple. 256 KiB is far above any
/// legitimate sidecar; larger reads as absent (and the next
/// record rewrites it) instead of being read whole.
static const int64_t kLCTweakMaxBackupMetadataBytes = 256 * 1024;
static const int64_t kLCTweakMaxPlistBytes = 1024 * 1024;

/// Bounded whole-file read: open (no-follow unless the caller
/// picked the file itself), fstat regular + size within cap,
/// then read with the cap enforced during the read and the
/// byte count verified against the fstat size, so a file
/// growing/swapping between the size check and the read
/// cannot jetsam the plugin or return truncated bytes as
/// whole. nil on any failure; empty only when allowEmpty.
static NSData *LCTweakReadFileCapped(NSString *path, int64_t cap,
                                     BOOL followSymlink,
                                     BOOL allowEmpty) {
    if (!path.length || cap < 0) {
        return nil;
    }
    int fd = open(path.fileSystemRepresentation,
                  O_RDONLY | O_NONBLOCK | O_CLOEXEC |
                      (followSymlink ? 0 : O_NOFOLLOW));
    if (fd < 0) {
        return nil;
    }
    struct stat fileStat;
    if (fstat(fd, &fileStat) != 0 || !S_ISREG(fileStat.st_mode) ||
        fileStat.st_size < 0 || fileStat.st_size > cap ||
        (!allowEmpty && fileStat.st_size == 0)) {
        close(fd);
        return nil;
    }
    NSMutableData *data =
        [NSMutableData dataWithCapacity:(NSUInteger)fileStat.st_size];
    unsigned char buffer[65536];
    BOOL ok = YES;
    for (;;) {
        ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count < 0) {
            if (errno == EINTR) {
                continue;
            }
            ok = NO;
            break;
        }
        if (count == 0) {
            break;
        }
        if ((int64_t)data.length + count > cap) {
            ok = NO;
            break;
        }
        [data appendBytes:buffer length:(NSUInteger)count];
    }
    struct stat afterStat;
    if (ok && (fstat(fd, &afterStat) != 0 ||
               afterStat.st_dev != fileStat.st_dev ||
               afterStat.st_ino != fileStat.st_ino ||
               afterStat.st_size != fileStat.st_size ||
               (int64_t)data.length != fileStat.st_size)) {
        ok = NO;
    }
    close(fd);
    return ok ? [data copy] : nil;
}

static BOOL LCTweakImportFileNameIsValid(NSString *fileName);
static BOOL LCTweakImportFolderIsValid(NSString *folder);

/// YES when a Mach-O buffer is complete: every segment and the
/// code signature (when present) lie inside the buffer. The
/// header-only LCUpdaterDataIsMachODylib passes a backup copy
/// truncated mid-write; this is what keeps a half-written
/// backup from being rolled back over a working tweak.
static uint32_t LCTweakReadU32(const unsigned char *bytes,
                               NSUInteger offset, BOOL bigEndian) {
    uint32_t value = 0;
    memcpy(&value, bytes + offset, sizeof(value));
    return bigEndian ? CFSwapInt32BigToHost(value)
                     : CFSwapInt32LittleToHost(value);
}
static uint64_t LCTweakReadU64(const unsigned char *bytes,
                               NSUInteger offset, BOOL bigEndian) {
    uint64_t value = 0;
    memcpy(&value, bytes + offset, sizeof(value));
    return bigEndian ? CFSwapInt64BigToHost(value)
                     : CFSwapInt64LittleToHost(value);
}
static BOOL LCTweakMachOSliceIsComplete(const unsigned char *bytes,
                                        NSUInteger length) {
    if (length < 32) {
        return NO;
    }
    uint32_t ncmds = LCTweakReadU32(bytes, 16, NO);
    uint32_t sizeofcmds = LCTweakReadU32(bytes, 20, NO);
    if (ncmds > 65536 || (uint64_t)sizeofcmds > length - 32) {
        return NO;
    }
    NSUInteger offset = 32;
    NSUInteger commandsEnd = 32 + sizeofcmds;
    for (uint32_t i = 0; i < ncmds; i++) {
        if (offset + 8 > commandsEnd) {
            return NO;
        }
        uint32_t cmd = LCTweakReadU32(bytes, offset, NO);
        uint32_t cmdsize = LCTweakReadU32(bytes, offset + 4, NO);
        if (cmdsize < 8 || cmdsize > commandsEnd - offset) {
            return NO;
        }
        if (cmd == 0x19) { // LC_SEGMENT_64
            if (cmdsize < 72) {
                return NO;
            }
            uint64_t fileoff = LCTweakReadU64(bytes, offset + 40, NO);
            uint64_t filesize = LCTweakReadU64(bytes, offset + 48, NO);
            if (filesize > 0 &&
                (fileoff > length || filesize > length - fileoff)) {
                return NO;
            }
        } else if (cmd == 0x1d) { // LC_CODE_SIGNATURE
            if (cmdsize < 16) {
                return NO;
            }
            uint64_t dataoff = LCTweakReadU32(bytes, offset + 8, NO);
            uint64_t datasize = LCTweakReadU32(bytes, offset + 12, NO);
            // datasize 0 is an unsigned file with a reserved
            // (empty) signature command, not a truncation:
            // rejecting it quarantined valid unsigned backups.
            if (datasize > 0 &&
                (dataoff > length || datasize > length - dataoff)) {
                return NO;
            }
        }
        offset += cmdsize;
    }
    return offset == commandsEnd;
}
static BOOL LCTweakMachODataIsComplete(NSData *data) {
    if (data.length < 8) {
        return NO;
    }
    const unsigned char *bytes = data.bytes;
    uint32_t magic = 0;
    memcpy(&magic, bytes, sizeof(magic));
    if (magic == 0xfeedfacf) { // thin arm64, host byte order
        return LCTweakMachOSliceIsComplete(bytes, data.length);
    }
    BOOL fat64 = (magic == 0xbfbafeca);
    if (magic != 0xbebafeca && !fat64) {
        return NO;
    }
    // Fat header/arch entries are big-endian. Every slice must
    // lie inside the buffer, and the arm64 slice must itself
    // be complete.
    uint32_t count = LCTweakReadU32(bytes, 4, YES);
    NSUInteger archSize = fat64 ? 32 : 20;
    if (count == 0 || count > 64 ||
        (uint64_t)count * archSize > data.length - 8) {
        return NO;
    }
    BOOL sawArm64 = NO;
    for (uint32_t i = 0; i < count; i++) {
        NSUInteger entry = 8 + (NSUInteger)i * archSize;
        uint32_t cputype = LCTweakReadU32(bytes, entry, YES);
        uint64_t sliceOffset = fat64
            ? LCTweakReadU64(bytes, entry + 8, YES)
            : LCTweakReadU32(bytes, entry + 8, YES);
        uint64_t sliceSize = fat64
            ? LCTweakReadU64(bytes, entry + 16, YES)
            : LCTweakReadU32(bytes, entry + 12, YES);
        if (sliceSize < 32 || sliceOffset > data.length ||
            sliceSize > data.length - sliceOffset) {
            return NO;
        }
        if (cputype == 0x0100000c) { // CPU_TYPE_ARM64
            sawArm64 = YES;
            if (!LCTweakMachOSliceIsComplete(
                    bytes + (NSUInteger)sliceOffset,
                    (NSUInteger)sliceSize)) {
                return NO;
            }
        }
    }
    return sawArm64;
}

// ---------------------------------------------------------------------------
// rpath patch (best-effort): own 8-aligned insertion in
// LCUpdaterMachO.m; see LCUpdaterPatchRPathsAtPath.

static void LCTweakTryPatchRPath(NSString *path) {
    // Own 8-aligned insertion (LCUpdaterMachO.m): the host
    // LCPatchAddRPath writes 44/28-byte LC_RPATH commands
    // that our validator rejected, failing self-update
    // rpath-verify on device 2026-12-27.
    if (!LCUpdaterPatchRPathsAtPath(path)) {
        LCUpdaterLog(@"Tweak rpath patch skipped for %@: no header pad or not Mach-O",
                     path.lastPathComponent);
    }
}

// ---------------------------------------------------------------------------
// LCUpdaterTweakItem
// ---------------------------------------------------------------------------

@implementation LCUpdaterTweakItem
- (BOOL)isGlobal {
    // Host-loaded locations need an LC restart to take
    // effect: Tweaks root (old LC), global/ and UIAddOns/
    // (new LC). Root-only check lost the restart prompt
    // after the UIAddOns migration (Hui 2026-12-27).
    // Folder spelling is case-insensitive on APFS, so
    // "Global/Foo.dylib" is the same load location.
    NSString *path = self.relativePath ?: @"";
    NSString *lower = path.lowercaseString;
    return [path rangeOfString:@"/"].location == NSNotFound ||
        LCUpdaterRelativePathIsInGlobalFolder(path) ||
        [lower hasPrefix:@"uiaddons/"];
}
@end

@implementation LCUpdaterTweakUpdateInfo
@end

@interface LCUpdaterDebImportPlan ()
@property (nonatomic, copy) NSArray<NSString *> *extractedPaths;
@property (nonatomic, copy) NSString *tempDir;
@property (nonatomic, copy) NSString *folder;
@property (nonatomic, strong, nullable) LCUpdaterTweakSource *source;
@property (nonatomic, copy, nullable) NSString *version;
@property (nonatomic, copy, nullable) NSString *assetSHA256;
@property (nonatomic, copy, nullable) NSString *assetName;
/// Extracted index (NSNumber) -> matched existing copy to replace.
@property (nonatomic, copy) NSDictionary<NSNumber *, LCUpdaterTweakItem *> *targetsByIndex;
/// Extracted index (NSNumber) -> disabled conflict copies
/// beside the target (inner-name disabled copy and/or the
/// bound copy's disabled twin).
@property (nonatomic, copy) NSDictionary<NSNumber *, NSArray<LCUpdaterTweakItem *> *> *conflictsByIndex;
/// Extracted index (NSNumber) -> enabled same-name duplicates
/// beside a renamed bound target (see duplicateEnabledItems).
@property (nonatomic, copy) NSDictionary<NSNumber *, NSArray<LCUpdaterTweakItem *> *> *duplicatesByIndex;
@property (nonatomic, copy, readwrite) NSArray<LCUpdaterTweakItem *> *existingItems;
@property (nonatomic, copy, readwrite) NSArray<LCUpdaterTweakItem *> *conflictDisabledItems;
@property (nonatomic, copy, readwrite) NSArray<LCUpdaterTweakItem *> *duplicateEnabledItems;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *duplicateMemberNames;
@property (nonatomic, assign) BOOL consumed;
/// In-flight operation keys claimed for this plan's install.
@property (nonatomic, copy, nullable) NSArray<NSString *> *claimedKeys;
/// Rollback journal for this plan's install (see
/// journalSnapshotForDestinations:).
@property (nonatomic, strong, nullable) NSDictionary *installJournal;
@end

@implementation LCUpdaterDebImportPlan
- (BOOL)hasExistingCopies {
    // In-package twins count too: the plan installs only one
    // copy of each duplicated root name, and the duplicate
    // card must prompt for that instead of silently dropping
    // (or, before, silently double-installing) the twin.
    return self.existingItems.count > 0 ||
        self.duplicateEnabledItems.count > 0 ||
        self.duplicateMemberNames.count > 0;
}
- (BOOL)hasConflictPair {
    // Enabled duplicates count too: the card must offer the
    // explicit delete-duplicates choice, or installDebPlan:
    // refuses (installing would double-load the tweak).
    return self.conflictDisabledItems.count > 0 ||
        self.duplicateEnabledItems.count > 0;
}
- (NSArray<NSString *> *)existingDisplayNames {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in self.existingItems) {
        BOOL seen = NO;
        for (NSString *name in names) {
            if ([LCTweakNameKey(name) isEqualToString:
                    LCTweakNameKey(item.displayName)]) {
                seen = YES;
                break;
            }
        }
        if (!seen) {
            [names addObject:item.displayName];
        }
    }
    for (NSString *name in self.duplicateMemberNames ?: @[]) {
        BOOL seen = NO;
        for (NSString *existing in names) {
            if ([LCTweakNameKey(existing) isEqualToString:
                    LCTweakNameKey(name)]) {
                seen = YES;
                break;
            }
        }
        if (!seen) {
            [names addObject:name];
        }
    }
    return names;
}
- (void)discard {
    // Idempotent: install claims consumed at entry, finish and
    // preflight failure still discard to delete the temp dir.
    self.consumed = YES;
    if (self.tempDir.length) {
        [[NSFileManager defaultManager] removeItemAtPath:self.tempDir
                                                   error:nil];
    }
}
@end

// ---------------------------------------------------------------------------
// LCUpdaterTweakManager
// ---------------------------------------------------------------------------

@interface LCUpdaterTweakManager ()
- (nullable NSString *)ownRelativePath;
/// New LC (host tab API present): global tweaks live in
/// Tweaks/global, root dylibs never load. Old LC: the
/// root itself is the global set, behavior unchanged.
- (BOOL)usesGlobalTweakFolder;
/// Import destination normalization: nil/empty folder
/// (Global) lands in global/ on new LC, root on old LC.
- (nullable NSString *)normalizedImportFolder:
    (nullable NSString *)folder;
/// Creates Tweaks/global when missing. NO when the path
/// exists as a symlink or non-directory (never write
/// through a planted link at the global load path).
- (BOOL)ensureGlobalTweakFolder:(NSString *)root;
/// Move-to-folder with the disabled-twin allowance the
/// root->global auto-migration needs: an enabled/disabled
/// conflict pair at the root migrates together, so the
/// second half must not refuse against the twin that
/// just landed. Public moveItem: never allows it.
- (nullable LCUpdaterTweakItem *)moveItem:(LCUpdaterTweakItem *)item
                                 toFolder:(nullable NSString *)folder
                       allowDisabledTwin:(BOOL)allowDisabledTwin
                                    error:(NSError **)error;
/// Claims in-flight operation keys (relative paths, normalized
/// by LCTweakOperationKey). NO when any key — or a parent/child
/// path of it — is already claimed: the caller must refuse
/// instead of racing the running operation on the same file.
/// Claims are all-or-nothing and released by key list.
- (BOOL)claimOperationKeys:(NSArray<NSString *> *)relativePaths;
/// allowBackup: install/replace/rollback claims, whose own
/// pipeline takes the pre-replace backup through
/// backupDylibAtDestination: while the claim is held. Joining
/// requires the claim's internal authorization token, presented
/// only by installDylibData:toDestination:relativePath:... on
/// the installing thread: an external backup (Back Up All)
/// presenting no token is refused by ANY held claim, including
/// an install/rollback claim it used to join and race.
- (BOOL)claimOperationKeys:(NSArray<NSString *> *)relativePaths
               allowBackup:(BOOL)allowBackup;
- (void)releaseOperationKeys:(NSArray<NSString *> *)relativePaths;
/// Internal install entry: presents the claim's backup
/// authorization token on this thread for the synchronous
/// pre-replace backup inside LCUpdaterSelfUpdate, then drops
/// it. Every Tweaks install/replace/rollback goes through
/// here; backupDylibAtDestination: itself stays external.
- (void)installDylibData:(NSData *)data
           toDestination:(NSString *)destination
            relativePath:(NSString *)relativePath
            versionLabel:(nullable NSString *)versionLabel
            needsRestart:(BOOL)needsRestart
              completion:(void (^)(BOOL, NSString *, BOOL))completion;
- (void)withBackupAuthorizationForRelativePath:(NSString *)relativePath
                                         block:(void (^)(void))block;
/// Crash-recovery for persistent install journals plus
/// residue sweep; runs once per process before the first scan
/// returns items (see journalSnapshotForDestinations:).
- (void)recoverStaleJournalsAndResidueIfNeeded;
- (nullable NSString *)relativePathForDestination:(NSString *)destination;
/// The on-disk path for an item, or nil when the item does not
/// describe a plain file/folder under the Tweaks root (stale
/// or forged fullPath/relativePath, symlink, missing). Every
/// destructive operation resolves its target through here
/// instead of trusting item.fullPath blindly.
- (nullable NSString *)validatedFullPathForItem:(LCUpdaterTweakItem *)item;
- (nullable NSDictionary *)journalSnapshotForDestinations:
    (NSArray<NSString *> *)destinations;
- (BOOL)rollbackJournal:(NSDictionary *)journal;
- (BOOL)markJournalCommitted:(NSDictionary *)journal;
- (BOOL)discardJournal:(NSDictionary *)journal;
- (BOOL)deleteItem:(LCUpdaterTweakItem *)item
    claimOperation:(BOOL)claim
         allowSelf:(BOOL)allowSelf
             error:(NSError **)error;
- (BOOL)updateInfo:(LCUpdaterTweakUpdateInfo *)info
    matchesCurrentSourceForRelativePath:(NSString *)relativePath;
- (nullable NSString *)registryKeyForRelativePath:(NSString *)relativePath;
- (void)installUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                   reinstall:(BOOL)reinstall
            operationClaimed:(BOOL)operationClaimed
                  completion:(void (^)(BOOL, NSString *, BOOL))completion;
- (void)importDylibData:(NSData *)data
               fileName:(NSString *)fileName
             intoFolder:(nullable NSString *)relativeFolderPath
         claimOperation:(BOOL)claim
             completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion;
- (void)discardCachedUpdateResultsForRelativePath:(NSString *)relativePath
                                           notify:(BOOL)notify;
/// Internal save: requireExistingFile is the editor-facing
/// guard (a binding must not be written for a file that was
/// moved/deleted while the editor was open); internal record
/// paths pass NO because the binding already exists and only
/// its baseline is being updated. allowSecondaryInstance is
/// for those same record paths, whose entry points already
/// passed the multiLC guard.
- (BOOL)saveSource:(LCUpdaterTweakSource *)source
    forRelativePath:(NSString *)relativePath
    fillMissingSHA:(BOOL)fillMissingSHA
    requireExistingFile:(BOOL)requireExistingFile
    allowSecondaryInstance:(BOOL)allowSecondaryInstance;
- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item
    preserveCachedResultOnFailure:(BOOL)preserve
                completion:(void (^)(LCUpdaterTweakUpdateInfo *, NSError *))completion;
- (void)checkAllUpdatesForItems:(NSArray<LCUpdaterTweakItem *> *)items
    preserveCachedResultsOnFailure:(BOOL)preserve
                     completion:(void (^)(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *,
                                          NSDictionary<NSString *, NSError *> *))completion;
/// Every tweak on disk (root strays + global/ + each
/// folder), deduped by path, for cross-scope duplicate
/// detection. Synchronous scan; call off-main.
- (NSArray<LCUpdaterTweakItem *> *)scanAllTweakItems;
/// Enabled copies that would double-load with an enabled
/// install of `memberName` at `destinationPath`: same
/// inner name, or bound to the importing source as the
/// same .deb member, in an overlapping injection scope
/// (global <-> per-app included). Excludes the destination
/// itself and `excludedPaths` (target/conflict copies).
- (NSArray<LCUpdaterTweakItem *> *)
    enabledDuplicateItemsForMemberName:(NSString *)memberName
                       destinationPath:(NSString *)destinationPath
                                source:(nullable LCUpdaterTweakSource *)source
                             assetName:(nullable NSString *)assetName
                            amongItems:(NSArray<LCUpdaterTweakItem *> *)allItems
                         excludedPaths:(NSSet<NSString *> *)excludedPaths;
@end

@implementation LCUpdaterTweakManager {
    NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *_sharedUpdateResults;
    NSDictionary *_registryCache;
    // path -> [NSError, source fingerprint at failure time]
    NSMutableDictionary<NSString *, NSArray *> *_sharedSourceErrors;
    // Results held by an open confirm dialog or a running install (#7).
    // A recheck may replace the cache entry, but a pinned result's
    // extraction dir must survive until the confirm/install releases it.
    NSMutableSet<LCUpdaterTweakUpdateInfo *> *_pinnedUpdateResults;
    // 1.5.21: background badge check throttle / re-entry guard.
    BOOL _backgroundTweakCheckRunning;
    // YES only when the last finished background check succeeded
    // (no errors; nothing checkable counts), including a persisted
    // result restored after relaunch. An interval-skip with no
    // restored result and a check with errors both leave it NO, so
    // an empty update set is never mistaken for authoritative.
    BOOL _backgroundTweakCheckSucceeded;
    // Identifiers from the persisted last successful check, used
    // until a real check in this launch replaces them.
    NSArray<NSString *> *_restoredTweakUpdateIdentifiers;
    BOOL _restoredTweakCheckResultLoaded;
    NSRecursiveLock *_sharedStateLock; // B01
    // Directory scan cache: path -> @[dirMtime, scanDate,
    // items]. See scanItemsInDirectory:.
    NSMutableDictionary<NSString *, NSArray *> *_scanCache;
    // Lowercase registry key -> key (NSNull when case variants
    // are ambiguous), built with _registryCache so a lookup
    // miss is a hash probe, not a scan of every binding.
    NSDictionary<NSString *, id> *_registryKeyIndex;
    // Normalized relative paths with an operation in flight.
    NSMutableSet<NSString *> *_inFlightOperationKeys;
    // Operation key -> internal backup authorization token,
    // for claims taken by install/replace/rollback. Only the
    // installing thread presenting the token may join.
    NSMutableDictionary<NSString *, NSUUID *> *_backupAuthorizationTokens;
    // Keys with a backup copy running right now (one at a
    // time per tweak, even inside an install claim).
    NSMutableSet<NSString *> *_backupInFlightKeys;
    NSUInteger _badgeCacheGeneration;
    NSUInteger _badgeCachedCount;
    NSUInteger _badgeCachedGeneration;
    NSDate *_badgeCachedAt;
    BOOL _journalRecoveryDone;
    BOOL _residueSweepDone;
    NSLock *_journalRecoveryLock;
    // Root->global auto-migration (new LC): serialized,
    // re-checked only when the Tweaks root mtime moved
    // since the last check (a host-page import landing a
    // stray in the root moves it; our own moves are
    // recorded after the fact so conflicts left in place
    // do not retry + log on every scan).
    NSRecursiveLock *_globalMigrationLock;
    NSDate *_globalMigrationRootMtime;
    NSDate *_globalMigrationGlobalMtime;
    NSDate *_globalMigrationRetryAfter;
    BOOL _globalMigrationChecked;
    BOOL _globalMigrationInProgress;
    // Orphan-binding transfer prompts awaiting the UI.
    // Checked-path cache keyed by a signature of everything
    // the decision depends on (target identity, candidate
    // orphans and their recorded hashes, dismissed pairs):
    // a path is re-evaluated whenever that signature moves,
    // never latched for the whole launch. The 1s timestamp
    // only throttles signature recomputation while scrolling.
    NSMutableArray<NSDictionary<NSString *, NSString *> *>
        *_pendingOrphanTransfers;
    NSMutableDictionary<NSString *, NSString *>
        *_orphanCheckedSignatures;
    NSMutableDictionary<NSString *, NSDate *>
        *_orphanCheckedAt;
    NSMutableDictionary<NSString *, NSString *>
        *_orphanCheckInFlight;
    // Journal recovery: per-directory retry throttle for a
    // journal whose rollback/manifest read failed, and the
    // set of invalid journals already logged this launch.
    NSMutableDictionary<NSString *, NSDate *>
        *_journalRetryAfterByDir;
    NSMutableDictionary<NSString *, NSNumber *>
        *_journalRetryCountByDir;
    NSMutableSet<NSString *> *_journalInvalidLoggedDirs;
}

static NSString * const kLastTweakCheckResultKey =
    @"LCAppUpdaterLastTweakCheckResult";

/// Restore the persisted last background-check result once: the
/// succeeded flag and its available-update identifiers. Without
/// this, an interval-skip after relaunch had no result at all —
/// marking the leg completed anyway false-cleared the notification
/// dedupe fingerprint.
- (void)restorePersistedTweakCheckResultIfNeeded {
    if (_restoredTweakCheckResultLoaded) {
        return;
    }
    _restoredTweakCheckResultLoaded = YES;
    NSDictionary *stored = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:kLastTweakCheckResultKey];
    if (!LCSafeBool(stored[@"succeeded"], NO)) {
        return;
    }
    _backgroundTweakCheckSucceeded = YES;
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    for (id item in [stored[@"identifiers"] isKindOfClass:[NSArray class]]
             ? stored[@"identifiers"] : @[]) {
        if ([item isKindOfClass:[NSString class]] &&
            [(NSString *)item hasPrefix:@"tweak:"]) {
            [identifiers addObject:item];
        }
    }
    _restoredTweakUpdateIdentifiers = [identifiers copy];
}

- (void)persistTweakCheckResultSucceeded:(BOOL)succeeded
                             identifiers:(NSArray<NSString *> *)identifiers {
    [[NSUserDefaults standardUserDefaults] setObject:@{
        @"succeeded": @(succeeded),
        @"identifiers": succeeded ? (identifiers ?: @[]) : @[],
    } forKey:kLastTweakCheckResultKey];
}

/// Config restore replaced the tweak-source registry: the
/// persisted last-check result (and its restored identifiers)
/// describes the pre-restore sources, so it must not keep
/// counting updates — or marking the tweak leg completed —
/// against sources that may no longer exist. Drops the
/// in-memory and persisted result, prunes cached results /
/// source errors the new registry re-identifies, and posts
/// the badge change. The next real check repopulates it.
- (void)invalidateRestoredCheckResult {
    _restoredTweakUpdateIdentifiers = nil;
    _restoredTweakCheckResultLoaded = YES;
    _backgroundTweakCheckSucceeded = NO;
    [[NSUserDefaults standardUserDefaults]
        removeObjectForKey:kLastTweakCheckResultKey];
    [self pruneStaleUpdateResults];
    [self pruneStaleSourceErrors];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LCUpdaterTweakUpdatesDidChangeNotification
                      object:nil];
}

/// Enabled/disabled tweak paths (".disabled" stripped, lowercase)
/// across root + per-app folders, for filtering cached results of
/// tweaks the user has since disabled.
- (void)scanEnabledPaths:(NSMutableSet<NSString *> **)enabledOut
           disabledPaths:(NSMutableSet<NSString *> **)disabledOut {
    NSMutableSet<NSString *> *enabled = [NSMutableSet set];
    NSMutableSet<NSString *> *disabled = [NSMutableSet set];
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in [self scanRootItems]) {
        if (item.isFolder) {
            [all addObjectsFromArray:[self scanFolderItems:item.relativePath]];
        } else {
            [all addObject:item];
        }
    }
    for (LCUpdaterTweakItem *item in all) {
        NSString *path = LCTweakNameKey(
            LCUpdaterTweakPathByStrippingDisabled(item.relativePath));
        if (item.isEnabled) {
            [enabled addObject:path];
        } else {
            [disabled addObject:path];
        }
    }
    if (enabledOut) { *enabledOut = enabled; }
    if (disabledOut) { *disabledOut = disabled; }
}

- (BOOL)pathIsDisabled:(NSString *)relativePath
          enabledPaths:(NSSet<NSString *> *)enabled
         disabledPaths:(NSSet<NSString *> *)disabled {
    if ([relativePath.lowercaseString hasSuffix:@".disabled"]) {
        return YES;
    }
    NSString *path = LCTweakNameKey(
        LCUpdaterTweakPathByStrippingDisabled(relativePath));
    // Conflict pair (Foo.dylib + Foo.dylib.disabled): the enabled
    // file is the live tweak, so it still counts.
    return [disabled containsObject:path] &&
           ![enabled containsObject:path];
}

+ (instancetype)sharedManager {
    static LCUpdaterTweakManager *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [[LCUpdaterTweakManager alloc] init];
    });
    return instance;
}

- (NSRecursiveLock *)sharedStateLock {
    @synchronized (self) {
        if (!_sharedStateLock) { _sharedStateLock = [[NSRecursiveLock alloc] init]; }
        return _sharedStateLock;
    }
}
/// Per-item operation claim: two imports/replaces/deletes of
/// the same tweak used to interleave (both passed the exists
/// check, the second atomic write silently overwrote the
/// first, both signed/recorded). A second operation on a
/// claimed path — or on a parent folder / child of it — is
/// refused up front instead.
- (BOOL)claimOperationKeys:(NSArray<NSString *> *)relativePaths {
    return [self claimOperationKeys:relativePaths allowBackup:NO];
}

- (BOOL)claimOperationKeys:(NSArray<NSString *> *)relativePaths
               allowBackup:(BOOL)allowBackup {
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    for (NSString *path in relativePaths ?: @[]) {
        NSString *key = LCTweakOperationKey(path);
        if (key.length) {
            [keys addObject:key];
        }
    }
    if (!keys.count) {
        return YES;
    }
    @synchronized (self) {
        if (!_inFlightOperationKeys) {
            _inFlightOperationKeys = [NSMutableSet set];
        }
        for (NSString *key in keys) {
            for (NSString *held in _inFlightOperationKeys) {
                if ([held isEqualToString:key] ||
                    [held hasPrefix:[key stringByAppendingString:@"/"]] ||
                    [key hasPrefix:[held stringByAppendingString:@"/"]]) {
                    return NO;
                }
            }
        }
        [_inFlightOperationKeys unionSet:keys];
        if (allowBackup) {
            if (!_backupAuthorizationTokens) {
                _backupAuthorizationTokens = [NSMutableDictionary dictionary];
            }
            for (NSString *key in keys) {
                _backupAuthorizationTokens[key] = [NSUUID UUID];
            }
        }
        return YES;
    }
}

- (void)releaseOperationKeys:(NSArray<NSString *> *)relativePaths {
    @synchronized (self) {
        for (NSString *path in relativePaths ?: @[]) {
            NSString *key = LCTweakOperationKey(path);
            [_inFlightOperationKeys removeObject:key];
            [_backupAuthorizationTokens removeObjectForKey:key];
        }
    }
}

/// Thread-dictionary slot holding the backup authorization
/// tokens this thread currently presents (install entry only).
static NSString * const kLCTweakBackupTokenThreadKey =
    @"LCAppUpdaterBackupAuthorizationTokens";

- (void)installDylibData:(NSData *)data
           toDestination:(NSString *)destination
            relativePath:(NSString *)relativePath
            versionLabel:(nullable NSString *)versionLabel
            needsRestart:(BOOL)needsRestart
              completion:(void (^)(BOOL, NSString *, BOOL))completion {
    // The pre-replace backup runs synchronously inside this
    // call (before signing goes async), so presenting the
    // token for the call's duration authorizes exactly that
    // backup and nothing an external caller starts meanwhile
    // on another thread.
    [self withBackupAuthorizationForRelativePath:relativePath
                                           block:^{
        [[LCUpdaterSelfUpdate sharedUpdater]
            installDylibData:data
               toDestination:destination
                versionLabel:versionLabel
                needsRestart:needsRestart
                  completion:completion];
    }];
}

/// Presents the held claim's backup token on this thread for
/// the synchronous block only.
- (void)withBackupAuthorizationForRelativePath:(NSString *)relativePath
                                         block:(void (^)(void))block {
    NSString *key = LCTweakOperationKey(relativePath);
    NSUUID *token = nil;
    @synchronized (self) {
        token = _backupAuthorizationTokens[key];
    }
    NSMutableDictionary *threadState =
        [NSThread currentThread].threadDictionary;
    NSMutableSet<NSUUID *> *presented =
        threadState[kLCTweakBackupTokenThreadKey];
    BOOL added = NO;
    if (token) {
        if (!presented) {
            presented = [NSMutableSet set];
            threadState[kLCTweakBackupTokenThreadKey] = presented;
        }
        added = ![presented containsObject:token];
        [presented addObject:token];
    }
    if (block) {
        block();
    }
    if (added) {
        [presented removeObject:token];
    }
}

/// Claims one tweak for a backup copy. Unclaimed: the backup
/// takes the operation claim itself, so delete/rename/install
/// refuse while it copies (Back Up All used to race them).
/// Claimed: joins only when this thread presents the claim's
/// internal authorization token (the install pipeline's own
/// pre-replace copy, one backup at a time). An external
/// backup holds no token, so any held claim — install and
/// rollback included — refuses it as busy instead of letting
/// it copy a file mid-replace.
/// *outSelfClaimed says whether releaseBackupClaimForRelativePath:
/// must also drop the operation claim.
- (BOOL)claimBackupForRelativePath:(NSString *)relativePath
                      selfClaimed:(BOOL *)outSelfClaimed {
    if (outSelfClaimed) {
        *outSelfClaimed = NO;
    }
    NSString *key = LCTweakOperationKey(relativePath);
    if (!key.length) {
        return NO;
    }
    @synchronized (self) {
        if (!_inFlightOperationKeys) {
            _inFlightOperationKeys = [NSMutableSet set];
        }
        if (!_backupInFlightKeys) {
            _backupInFlightKeys = [NSMutableSet set];
        }
        for (NSString *held in _backupInFlightKeys) {
            if ([held isEqualToString:key] ||
                [held hasPrefix:[key stringByAppendingString:@"/"]] ||
                [key hasPrefix:[held stringByAppendingString:@"/"]]) {
                return NO;
            }
        }
        BOOL conflicting = NO;
        BOOL joinsInstall = NO;
        for (NSString *held in _inFlightOperationKeys) {
            if ([held isEqualToString:key]) {
                NSUUID *token = _backupAuthorizationTokens[held];
                NSSet<NSUUID *> *presented =
                    [NSThread currentThread].threadDictionary
                        [kLCTweakBackupTokenThreadKey];
                if (token && [presented containsObject:token]) {
                    joinsInstall = YES;
                } else {
                    conflicting = YES;
                }
            } else if ([held hasPrefix:
                           [key stringByAppendingString:@"/"]] ||
                       [key hasPrefix:
                           [held stringByAppendingString:@"/"]]) {
                conflicting = YES;
            }
        }
        if (conflicting) {
            return NO;
        }
        [_backupInFlightKeys addObject:key];
        if (!joinsInstall) {
            [_inFlightOperationKeys addObject:key];
            if (outSelfClaimed) {
                *outSelfClaimed = YES;
            }
        }
        return YES;
    }
}

- (void)releaseBackupClaimForRelativePath:(NSString *)relativePath
                              selfClaimed:(BOOL)selfClaimed {
    NSString *key = LCTweakOperationKey(relativePath);
    @synchronized (self) {
        [_backupInFlightKeys removeObject:key];
        if (selfClaimed) {
            [_inFlightOperationKeys removeObject:key];
            [_backupAuthorizationTokens removeObjectForKey:key];
        }
    }
}

/// dev/ino identity captured when the item was scanned,
/// stored as an associated object (the item class is shared
/// and carries no identity field). validatedFullPathForItem:
/// refuses an item whose file was swapped for a different
/// inode since the scan — same name, same type, different
/// tweak — which name/type checks alone cannot tell apart.
static const void *kLCTweakItemIdentityKey = &kLCTweakItemIdentityKey;

- (void)bindIdentityOfPath:(NSString *)path
                    toItem:(LCUpdaterTweakItem *)item {
    struct stat pathStat;
    if (!item || !path.length ||
        lstat(path.fileSystemRepresentation, &pathStat) != 0 ||
        S_ISLNK(pathStat.st_mode)) {
        return;
    }
    objc_setAssociatedObject(
        item, kLCTweakItemIdentityKey,
        @[@(pathStat.st_dev), @(pathStat.st_ino)],
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (nullable NSString *)validatedFullPathForItem:(LCUpdaterTweakItem *)item {
    if (!item || !LCTweakRelativePathIsSafe(item.relativePath)) {
        return nil;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return nil;
    }
    NSString *expected = [root stringByAppendingPathComponent:
        item.relativePath];
    // The item must describe exactly the file its relative
    // path names under the root: a stale item (renamed since
    // the scan) or a forged fullPath must not redirect a
    // delete/replace outside the Tweaks root or onto a
    // different tweak that took the name.
    if (!item.fullPath.length ||
        ![LCTweakNameKey(item.fullPath.stringByStandardizingPath)
            isEqualToString:
                LCTweakNameKey(expected.stringByStandardizingPath)]) {
        return nil;
    }
    // The item's own description must match the name its
    // relative path ends in: setItem:/rename build the new
    // path from displayName, so a forged "../" displayName
    // moved the file out of the root, and a stale isFolder
    // flag let a file swapped for a directory be deleted
    // recursively as if it were still the scanned dylib.
    NSString *onDiskName = item.relativePath.lastPathComponent;
    BOOL disabled = [LCTweakNameKey(onDiskName)
        hasSuffix:@".disabled"];
    NSString *displayName = disabled
        ? [onDiskName substringToIndex:
              onDiskName.length - @".disabled".length]
        : onDiskName;
    if (![LCTweakNameKey(item.fileName)
            isEqualToString:LCTweakNameKey(onDiskName)] ||
        ![LCTweakNameKey(item.displayName)
            isEqualToString:LCTweakNameKey(displayName)] ||
        item.isEnabled == disabled ||
        (item.isFolder && item.isFramework) ||
        (item.isFramework &&
         ![LCTweakNameKey(displayName) hasSuffix:@".framework"]) ||
        item.isTweakLoader !=
            (!item.isFolder && !item.isFramework &&
             [LCTweakNameKey(displayName)
                 isEqualToString:@"tweakloader.dylib"])) {
        return nil;
    }
    if (!LCTweakPathHasNoSymlinkComponents(root, item.relativePath)) {
        return nil;
    }
    struct stat finalStat;
    if (lstat(expected.fileSystemRepresentation, &finalStat) != 0 ||
        S_ISLNK(finalStat.st_mode) ||
        ((item.isFolder || item.isFramework)
             ? !S_ISDIR(finalStat.st_mode)
             : !S_ISREG(finalStat.st_mode))) {
        return nil;
    }
    // Bind to the scanned inode: a same-name replacement
    // since the scan (external edit, another app, a finished
    // install the UI has not rescanned yet) is a different
    // file than the row the user acted on. Items are only
    // built by itemForFileName:/createFolderWithName:, both
    // of which bind; an unbound item did not come from a
    // scan and is refused rather than trusted.
    NSArray *identity = objc_getAssociatedObject(
        item, kLCTweakItemIdentityKey);
    if (![identity isKindOfClass:[NSArray class]] ||
        identity.count != 2 ||
        [identity[0] unsignedLongLongValue] !=
            (unsigned long long)finalStat.st_dev ||
        [identity[1] unsignedLongLongValue] !=
            (unsigned long long)finalStat.st_ino) {
        return nil;
    }
    return expected;
}

/// B01: the live mutable collections below never escape the manager.
/// Creation is @synchronized; every read/write of their contents must
/// hold sharedStateLock (recursive, so locked helpers may nest).
- (NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)
    mutableSharedUpdateResults {
    @synchronized (self) {
        if (!_sharedUpdateResults) {
            _sharedUpdateResults = [NSMutableDictionary dictionary];
        }
        return _sharedUpdateResults;
    }
}
- (NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)sharedUpdateResults {
    return [self sharedUpdateResultsSnapshot];
}
- (NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)sharedUpdateResultsSnapshot {
    [[self sharedStateLock] lock];
    NSDictionary *copy = [[self mutableSharedUpdateResults] copy];
    [[self sharedStateLock] unlock];
    return copy;
}

- (NSMutableDictionary<NSString *, NSArray *> *)sharedSourceErrors {
    @synchronized (self) {
        if (!_sharedSourceErrors) {
            _sharedSourceErrors = [NSMutableDictionary dictionary];
        }
        return _sharedSourceErrors;
    }
}

- (nullable NSError *)sourceErrorForRelativePath:(NSString *)relativePath {
    if (!relativePath.length) {
        return nil;
    }
    [[self sharedStateLock] lock];
    NSArray *entry = [self sharedSourceErrors][relativePath];
    [[self sharedStateLock] unlock];
    if (!entry) {
        return nil;
    }
    // The warning belongs to the source that failed: once the
    // source is fixed (re-identified) or removed, it must not
    // keep flagging the row.
    LCUpdaterTweakSource *current =
        [self sourceForRelativePath:relativePath];
    NSString *fingerprint = entry.count > 1 ? entry[1] : @"";
    if (!current ||
        ![[LCUpdaterTweakManager fingerprintForSource:current]
            isEqualToString:fingerprint]) {
        // Remove only if nobody recorded a fresher error meanwhile.
        [[self sharedStateLock] lock];
        if ([self sharedSourceErrors][relativePath] == entry) {
            [[self sharedSourceErrors] removeObjectForKey:relativePath];
        }
        [[self sharedStateLock] unlock];
        return nil;
    }
    return [entry.firstObject isKindOfClass:[NSError class]]
        ? entry.firstObject : nil;
}

- (void)recordSourceError:(NSError *)error
        forRelativePath:(NSString *)relativePath {
    if (!error || !relativePath.length) {
        return;
    }
    LCUpdaterTweakSource *source =
        [self sourceForRelativePath:relativePath];
    [[self sharedStateLock] lock];
    [self sharedSourceErrors][relativePath] = @[
        error,
        [LCUpdaterTweakManager fingerprintForSource:source] ?: @"",
    ];
    [[self sharedStateLock] unlock];
}

- (void)clearSourceErrorForRelativePath:(NSString *)relativePath {
    if (relativePath.length) {
        [[self sharedStateLock] lock];
        [[self sharedSourceErrors] removeObjectForKey:relativePath];
        [[self sharedStateLock] unlock];
    }
}

- (void)pruneStaleSourceErrors {
    [[self sharedStateLock] lock];
    NSArray<NSString *> *keys = [self sharedSourceErrors].allKeys;
    [[self sharedStateLock] unlock];
    for (NSString *key in keys) {
        (void)[self sourceErrorForRelativePath:key];
    }
}

/// Moves recorded source errors with a rename / enable-disable,
/// so the warning follows the tweak instead of vanishing (or
/// flagging a different file that later takes the old name).
- (void)migrateSourceErrorsFromPrefix:(NSString *)oldPrefix
                             toPrefix:(NSString *)newPrefix {
    if (!oldPrefix.length || [oldPrefix isEqualToString:newPrefix]) {
        return;
    }
    [[self sharedStateLock] lock];
    // Shared migration: case-only rename with both spellings
    // present must not delete the entry (see helper).
    LCTweakMigrateDictionaryPrefix([self sharedSourceErrors],
                                   oldPrefix, newPrefix);
    [[self sharedStateLock] unlock];
}

- (void)removeSourceErrorsWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    [[self sharedStateLock] lock];
    NSMutableDictionary<NSString *, NSArray *> *errors =
        [self sharedSourceErrors];
    for (NSString *key in errors.allKeys) {
        if (LCTweakRestAfterPrefix(key, prefix)) {
            [errors removeObjectForKey:key];
        }
    }
    [[self sharedStateLock] unlock];
}

- (NSMutableSet<LCUpdaterTweakUpdateInfo *> *)pinnedUpdateResults {
    @synchronized (self) {
        if (!_pinnedUpdateResults) {
            _pinnedUpdateResults = [NSMutableSet set];
        }
        return _pinnedUpdateResults;
    }
}

- (void)pinUpdateResult:(LCUpdaterTweakUpdateInfo *)info {
    [[self sharedStateLock] lock];
    if (info) {
        [[self pinnedUpdateResults] addObject:info];
    }
    [[self sharedStateLock] unlock];
}

- (void)unpinUpdateResult:(LCUpdaterTweakUpdateInfo *)info {
    [[self sharedStateLock] lock];
    if (info) {
        [[self pinnedUpdateResults] removeObject:info];
    }
    [[self sharedStateLock] unlock];
}

/// Removes the cached results for a path — and, for folders, every
/// result underneath it — deleting extraction temp dirs unless the result
/// is pinned by an in-flight confirm/install (#6, #7). All cache removal
/// must go through here (or the UI's discard helper, which delegates).
- (void)discardCachedUpdateResultsForRelativePath:(NSString *)relativePath {
    [self discardCachedUpdateResultsForRelativePath:relativePath notify:YES];
}

- (void)discardCachedUpdateResultsForRelativePath:(NSString *)relativePath
                                           notify:(BOOL)notify {
    if (!relativePath.length) {
        return;
    }
    [[self sharedStateLock] lock];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in [self mutableSharedUpdateResults]) {
        if (LCTweakRestAfterPrefix(key, relativePath)) {
            [keys addObject:key];
        }
    }
    for (NSString *key in keys) {
        LCUpdaterTweakUpdateInfo *old = [self mutableSharedUpdateResults][key];
        if (old.extractionTempDir.length && ![[self pinnedUpdateResults] containsObject:old]) {
            [[NSFileManager defaultManager] removeItemAtPath:old.extractionTempDir error:nil];
        }
        [[self mutableSharedUpdateResults] removeObjectForKey:key];
    }
    _badgeCacheGeneration++;
    [[self sharedStateLock] unlock];
    if (notify && keys.count) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterTweakUpdatesDidChangeNotification object:nil];
    }
}

/// Stores a fresh check result, discarding (pin-aware) whatever it
/// replaces (#8: results live in the shared cache independently of the
/// initiating controller's lifetime).
- (void)storeUpdateResult:(LCUpdaterTweakUpdateInfo *)info forRelativePath:(NSString *)relativePath {
    [self storeUpdateResult:info
         forRelativePath:relativePath
                  notify:YES];
}

- (void)storeUpdateResult:(LCUpdaterTweakUpdateInfo *)info
        forRelativePath:(NSString *)relativePath
                 notify:(BOOL)notify {
    if (!info || !relativePath.length) {
        return;
    }
    [self discardCachedUpdateResultsForRelativePath:relativePath notify:NO];
    [[self sharedStateLock] lock];
    [self mutableSharedUpdateResults][relativePath] = info;
    _badgeCacheGeneration++;
    [[self sharedStateLock] unlock];
    if (notify) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterTweakUpdatesDidChangeNotification object:nil];
    }
}

/// Batch store for check-all: N results used to post N
/// change notifications in one runloop turn, each fanning
/// out to badge recompute + page reloads. Store silently,
/// post once at the end (only when something stored).
- (void)storeUpdateResults:(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)results
                   forKeys:(NSArray<NSString *> *)keys {
    BOOL stored = NO;
    for (NSString *key in keys) {
        LCUpdaterTweakUpdateInfo *info = results[key];
        if (!info || !key.length) {
            continue;
        }
        [self storeUpdateResult:info
             forRelativePath:key
                      notify:NO];
        stored = YES;
    }
    if (stored) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterTweakUpdatesDidChangeNotification object:nil];
    }
}

+ (NSString *)fingerprintForSource:(LCUpdaterTweakSource *)source {
    if (!source) {
        return @"";
    }
    return [source identityFingerprint];
}

/// YES only when the check result was produced against the
/// tweak's current source. The UI checks this at confirm
/// time, but a rebind between confirm and install (or a
/// caller skipping the UI) used to install source A's bytes
/// and record them against source B.
- (BOOL)updateInfo:(LCUpdaterTweakUpdateInfo *)info
    matchesCurrentSourceForRelativePath:(NSString *)relativePath {
    if (!info.sourceFingerprint.length) {
        return NO;
    }
    LCUpdaterTweakSource *current =
        [self sourceForRelativePath:relativePath];
    return current &&
        [info.sourceFingerprint isEqualToString:
            [LCUpdaterTweakManager fingerprintForSource:current]];
}

// Original payload hashes, keyed by relative path. The registry's
// installedSHA256 means "hash of the downloaded payload" (that's what
// direct/.deb checks compare against), NOT the hash of the file on disk
// after rpath patching + signing. Imports record the payload hash here
// so a later source save uses it instead of hashing the patched file.
static NSString * const LCUpdaterTweakOriginalSHA256DefaultsKey = @"LCAppUpdaterTweakOriginalPayloadSHA256";

- (nullable NSString *)originalPayloadHashForRelativePath:(NSString *)relativePath {
    if (!relativePath.length) {
        return nil;
    }
    id value = [[NSUserDefaults standardUserDefaults] objectForKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
    if (![value isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSString *key = LCUpdaterRegistryKeyForPath(
        (NSDictionary *)value, relativePath);
    NSString *sha = key ? LCSafeString(value[key]) : nil;
    return sha.length ? sha : nil;
}

/// The stash as a mutable dictionary, whatever defaults holds:
/// a corrupted/foreign non-dictionary value must start fresh,
/// not crash on the first subscript write through a mutable
/// copy of e.g. an NSString.
- (NSMutableDictionary *)mutableOriginalPayloadHashes {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
    return [stored isKindOfClass:[NSDictionary class]]
        ? [stored mutableCopy]
        : [NSMutableDictionary dictionary];
}

- (void)noteOriginalPayloadHash:(NSString *)sha forRelativePath:(NSString *)relativePath {
    if (!sha.length || !relativePath.length) {
        return;
    }
    // Read-modify-write under the shared lock: two installs
    // finishing together each copied the stash, added their
    // own hash and saved — the second save dropped the first.
    [[self sharedStateLock] lock];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [self mutableOriginalPayloadHashes];
    LCTweakDeletePathVariants(all, relativePath);
    all[relativePath] = sha;
    [defaults setObject:all forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
    [[self sharedStateLock] unlock];
}

- (void)migrateOriginalHashesFromPrefix:(NSString *)oldPrefix toPrefix:(NSString *)newPrefix {
    if (!oldPrefix.length || !newPrefix.length ||
        [oldPrefix isEqualToString:newPrefix]) {
        return;
    }
    [[self sharedStateLock] lock];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [self mutableOriginalPayloadHashes];
    if (!all.count) {
        [[self sharedStateLock] unlock];
        return;
    }
    if (LCTweakMigrateDictionaryPrefix(all, oldPrefix, newPrefix)) {
        [defaults setObject:all
                     forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
    }
    [[self sharedStateLock] unlock];
}

- (void)removeOriginalHashesWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    [[self sharedStateLock] lock];
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [self mutableOriginalPayloadHashes];
    if (!all.count) {
        [[self sharedStateLock] unlock];
        return;
    }
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in all) {
        if (LCTweakRestAfterPrefix(key, prefix)) {
            [keys addObject:key];
        }
    }
    if (keys.count == 0) {
        [[self sharedStateLock] unlock];
        return;
    }
    for (NSString *key in keys) {
        [all removeObjectForKey:key];
    }
    [defaults setObject:all forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
    [[self sharedStateLock] unlock];
}

// .deb member names, keyed by relative path: which member of
// the package each installed copy came from. The registry
// source alone cannot tell a renamed second copy of one
// member from a legit multi-dylib sibling (same source,
// different members), so conflict detection needs this.
// Recorded only by .deb installs; a hand-bound .deb source
// has no entry and stays unknown, never guessed from the
// file name (a renamed copy's name is exactly what differs).
static NSString * const LCUpdaterTweakDebMembersDefaultsKey =
    @"LCAppUpdaterTweakDebMemberNames";

- (NSMutableDictionary *)mutableDebMemberNames {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:LCUpdaterTweakDebMembersDefaultsKey];
    return [stored isKindOfClass:[NSDictionary class]]
        ? [stored mutableCopy]
        : [NSMutableDictionary dictionary];
}

- (nullable NSString *)debMemberNameForRelativePath:
    (NSString *)relativePath {
    if (!relativePath.length) {
        return nil;
    }
    NSDictionary *all = [self mutableDebMemberNames];
    NSString *key = LCUpdaterRegistryKeyForPath(all, relativePath);
    NSString *name = key ? LCSafeString(all[key]) : nil;
    return name.length ? name : nil;
}

- (NSDictionary<NSString *, NSString *> *)debMemberNamesSnapshot {
    NSMutableDictionary<NSString *, NSString *> *snapshot =
        [NSMutableDictionary dictionary];
    NSDictionary *all = [self mutableDebMemberNames];
    for (id key in all) {
        NSString *name = [key isKindOfClass:[NSString class]]
            ? LCSafeString(all[key]) : nil;
        if (name.length) {
            snapshot[(NSString *)key] = name;
        }
    }
    return [snapshot copy];
}

- (void)noteDebMemberName:(NSString *)memberName
        forRelativePath:(NSString *)relativePath {
    if (!memberName.length || !relativePath.length ||
        [memberName containsString:@"/"]) {
        return;
    }
    [[self sharedStateLock] lock];
    NSMutableDictionary *all = [self mutableDebMemberNames];
    LCTweakDeletePathVariants(all, relativePath);
    all[relativePath] = memberName;
    [[NSUserDefaults standardUserDefaults]
        setObject:all
           forKey:LCUpdaterTweakDebMembersDefaultsKey];
    [[self sharedStateLock] unlock];
}

- (void)migrateDebMembersFromPrefix:(NSString *)oldPrefix
                           toPrefix:(NSString *)newPrefix {
    if (!oldPrefix.length || !newPrefix.length ||
        [oldPrefix isEqualToString:newPrefix]) {
        return;
    }
    [[self sharedStateLock] lock];
    NSMutableDictionary *all = [self mutableDebMemberNames];
    if (all.count &&
        LCTweakMigrateDictionaryPrefix(all, oldPrefix, newPrefix)) {
        [[NSUserDefaults standardUserDefaults]
            setObject:all
               forKey:LCUpdaterTweakDebMembersDefaultsKey];
    }
    [[self sharedStateLock] unlock];
}

- (void)removeDebMembersWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    [[self sharedStateLock] lock];
    NSMutableDictionary *all = [self mutableDebMemberNames];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in all) {
        if (LCTweakRestAfterPrefix(key, prefix)) {
            [keys addObject:key];
        }
    }
    if (keys.count) {
        for (NSString *key in keys) {
            [all removeObjectForKey:key];
        }
        [[NSUserDefaults standardUserDefaults]
            setObject:all
               forKey:LCUpdaterTweakDebMembersDefaultsKey];
    }
    [[self sharedStateLock] unlock];
}

- (nullable NSString *)tweaksRootPath {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *home = [LCUpdaterHomePath() stringByAppendingPathComponent:@"Documents/Tweaks"];
    if ([fm fileExistsAtPath:home]) {
        return home;
    }
    NSString *group = LCUpdaterAppGroupPath();
    if (group.length) {
        NSString *groupTweaks = [[group stringByAppendingPathComponent:@"LiveContainer"] stringByAppendingPathComponent:@"Tweaks"];
        if ([fm fileExistsAtPath:groupTweaks]) {
            return groupTweaks;
        }
    }
    return home;
}

- (nullable LCUpdaterTweakItem *)itemForFileName:(NSString *)fileName
                                        fullPath:(NSString *)fullPath
                                    relativePath:(NSString *)relativePath {
    NSFileManager *fm = [NSFileManager defaultManager];
    // Symlinks inside the Tweaks root must not become
    // items: enable/delete/rename/import would act on
    // the target outside the root (global review
    // 2026-12-26). lstat, not fileExists (follows links).
    struct stat itemStat;
    if (lstat(fullPath.fileSystemRepresentation, &itemStat) != 0 ||
        S_ISLNK(itemStat.st_mode)) {
        return nil;
    }
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:fullPath isDirectory:&isDirectory]) {
        return nil;
    }
    LCUpdaterTweakItem *item = [[LCUpdaterTweakItem alloc] init];
    item.fileName = fileName;
    item.fullPath = fullPath;
    item.relativePath = relativePath;
    item.isEnabled = ![fileName.lowercaseString hasSuffix:@".disabled"];
    NSString *base = item.isEnabled ? fileName : [fileName substringToIndex:fileName.length - @".disabled".length];
    item.displayName = base;
    item.isFramework = isDirectory && [base.lowercaseString hasSuffix:@".framework"];
    item.isFolder = isDirectory && !item.isFramework;
    // Any letter case: the filesystem resolves
    // "tweakloader.dylib" to the loader itself.
    item.isTweakLoader = !isDirectory &&
        [base.lowercaseString isEqualToString:@"tweakloader.dylib"];
    item.isSelfPlugin = !isDirectory &&
        [self isSelfPluginRelativePath:relativePath];
    if (!isDirectory) {
        NSDictionary *attributes = [fm attributesOfItemAtPath:fullPath error:nil];
        item.size = LCSafeNumber(attributes[NSFileSize]);
        item.modificationDate = LCSafeDate(attributes[NSFileModificationDate]);
    }
    [self bindIdentityOfPath:fullPath toItem:item];
    return item;
}

- (NSArray<LCUpdaterTweakItem *> *)scanItemsInDirectory:(NSString *)directory
                                          relativePrefix:(NSString *)prefix {
    NSFileManager *fm = [NSFileManager defaultManager];
    // viewDidLoad + viewWillAppear both reload, and root
    // reload also scans every folder for counts: the same
    // directory was listed + stat'ed per file several
    // times per appearance on the main thread. Reuse a
    // scan younger than 1s whose directory mtime is
    // unchanged (add/remove/rename/replace all move it;
    // our own writes are move/atomic/copy). The TTL
    // bounds staleness from an in-place external edit to
    // size/date only, and pull-to-refresh (>1s later)
    // always rescans.
    NSDate *dirMtime = [fm attributesOfItemAtPath:directory
                                            error:nil]
        [NSFileModificationDate];
    @synchronized (self) {
        NSArray *cached = _scanCache[directory];
        if (cached && dirMtime &&
            [cached[0] isEqualToDate:dirMtime] &&
            LCTweakDateIsFresh(cached[1], 1.0)) {
            return cached[2];
        }
    }
    NSError *error = nil;
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:directory error:&error];
    if (!names) {
        return @[];
    }
    NSMutableArray<LCUpdaterTweakItem *> *items = [NSMutableArray array];
    for (NSString *fileName in names) {
        if ([fileName hasPrefix:@"."]) {
            continue;
        }
        // Tweaks/UIAddOns (host plugin storage, #39) is
        // listed as a folder like any other (Hui
        // 2026-12-27): users can see/toggle host plugins
        // here. Our own copy inside is marked self, so
        // update checks/badge never double-count it and
        // disable/delete warn before acting.
        NSString *fullPath = [directory stringByAppendingPathComponent:fileName];
        NSString *relativePath = prefix.length
            ? [prefix stringByAppendingFormat:@"/%@", fileName]
            : fileName;
        LCUpdaterTweakItem *item = [self itemForFileName:fileName fullPath:fullPath relativePath:relativePath];
        if (item) {
            [items addObject:item];
        }
    }
    [items sortUsingComparator:^NSComparisonResult(LCUpdaterTweakItem *a, LCUpdaterTweakItem *b) {
        return [a.displayName caseInsensitiveCompare:b.displayName];
    }];
    if (dirMtime) {
        @synchronized (self) {
            if (!_scanCache) {
                _scanCache = [NSMutableDictionary dictionary];
            }
            if (_scanCache.count >= 64 &&
                !_scanCache[directory]) {
                // Bound retained items; a full clear is fine
                // for a 1s cache.
                [_scanCache removeAllObjects];
            }
            _scanCache[directory] =
                @[dirMtime, [NSDate date], [items copy]];
        }
    }
    return items;
}

- (BOOL)usesGlobalTweakFolder {
    return LCUpdaterHostTabAPIPresent();
}

- (nullable NSString *)normalizedImportFolder:
    (nullable NSString *)folder {
    return LCUpdaterNormalizedImportFolder(
        folder, [self usesGlobalTweakFolder]);
}

- (BOOL)ensureGlobalTweakFolder:(NSString *)root {
    if (!root.length) {
        return NO;
    }
    NSString *globalDir = [root stringByAppendingPathComponent:
        LCUpdaterGlobalTweakFolderName];
    struct stat globalStat;
    if (lstat(globalDir.fileSystemRepresentation,
              &globalStat) == 0) {
        // lstat: a symlink to a directory is S_ISLNK, not
        // S_ISDIR — never write through a planted link at
        // the global load path.
        if (S_ISDIR(globalStat.st_mode)) {
            return YES;
        }
        LCUpdaterLog(@"Global tweak folder %@ is not a "
                     @"directory; leaving it alone",
                     globalDir.lastPathComponent);
        return NO;
    }
    NSError *createError = nil;
    if ([[NSFileManager defaultManager]
            createDirectoryAtPath:globalDir
      withIntermediateDirectories:NO
                       attributes:nil
                            error:&createError]) {
        return YES;
    }
    // Raced creation: accept a real directory that
    // appeared meanwhile, refuse anything else.
    if (lstat(globalDir.fileSystemRepresentation,
              &globalStat) == 0 &&
        S_ISDIR(globalStat.st_mode)) {
        return YES;
    }
    LCUpdaterLog(@"Could not create global tweak folder: %@",
                 createError);
    return NO;
}

/// New LC loads global tweaks only from Tweaks/global;
/// the host's own Tweaks page still imports into the root
/// (upstream lag), and pre-upgrade installs sit there too.
/// Move root strays into global/ before scanning, reusing
/// moveItem so bindings/Follow/Ignore/backups migrate
/// with rollback. Conflicts (same name, disabled variant,
/// case variant already in global/) stay in the root and
/// stay visible in the list for the user to resolve; a
/// failure never blocks the scan. Idempotent: re-checked
/// when the root OR global/ mtime moved since the last
/// check (resolving a conflict by deleting/moving the
/// global copy only moves global/'s mtime — gating on the
/// root alone left the stray unmigrated until relaunch),
/// or after a retry delay when copies were left behind.
- (void)migrateRootTweaksToGlobalFolderIfNeeded:(NSString *)root {
    if (!root.length || ![self usesGlobalTweakFolder]) {
        return;
    }
    @synchronized (self) {
        if (!_globalMigrationLock) {
            _globalMigrationLock = [[NSRecursiveLock alloc] init];
        }
    }
    // Recursive + in-progress flag: moveItem discards
    // cached results, which posts a change notification
    // whose badge recount scans the root synchronously on
    // this thread. The nested scan must skip migration
    // (partial state is fine for a count), not deadlock.
    [_globalMigrationLock lock];
    if (_globalMigrationInProgress) {
        [_globalMigrationLock unlock];
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSDate *rootMtime = [fm attributesOfItemAtPath:root
                                             error:nil]
        [NSFileModificationDate];
    if (!rootMtime) {
        // No Tweaks root yet: nothing to migrate, and
        // recording a check would only retry (and log)
        // on every scan until the host creates it.
        [_globalMigrationLock unlock];
        return;
    }
    NSString *globalDirPath = [root stringByAppendingPathComponent:
        LCUpdaterGlobalTweakFolderName];
    NSDate *globalMtime = [fm attributesOfItemAtPath:globalDirPath
                                               error:nil]
        [NSFileModificationDate];
    // A retry time implausibly far ahead (clock moved
    // backwards after it was stamped) counts as due, or
    // migration waits out the clock skew (m13).
    BOOL retryDue = _globalMigrationRetryAfter &&
        ([[NSDate date] compare:_globalMigrationRetryAfter] !=
             NSOrderedAscending ||
         [_globalMigrationRetryAfter timeIntervalSinceNow] >
             360.0);
    if (_globalMigrationChecked && !retryDue && rootMtime &&
        [rootMtime isEqualToDate:_globalMigrationRootMtime] &&
        ((globalMtime == nil &&
          _globalMigrationGlobalMtime == nil) ||
         [globalMtime isEqualToDate:_globalMigrationGlobalMtime])) {
        [_globalMigrationLock unlock];
        return;
    }
    _globalMigrationInProgress = YES;
    NSUInteger moved = 0;
    NSUInteger left = 0;
    if (![self ensureGlobalTweakFolder:root]) {
        // Counted as left behind so the retry delay below
        // re-checks (the blocking file/symlink may be
        // removed without either mtime gate noticing).
        left++;
    } else {
        NSString *globalDir = [root stringByAppendingPathComponent:
            LCUpdaterGlobalTweakFolderName];
        NSMutableArray<NSString *> *globalNames =
            [[fm contentsOfDirectoryAtPath:globalDir
                                     error:nil] mutableCopy]
            ?: [NSMutableArray array];
        NSArray<NSString *> *names =
            [[fm contentsOfDirectoryAtPath:root error:nil]
                sortedArrayUsingSelector:
                    @selector(caseInsensitiveCompare:)];
        NSMutableSet<NSString *> *movedBaseKeys =
            [NSMutableSet set];
        for (NSString *name in names ?: @[]) {
            NSString *fullPath =
                [root stringByAppendingPathComponent:name];
            struct stat itemStat;
            if (lstat(fullPath.fileSystemRepresentation,
                      &itemStat) != 0) {
                continue;
            }
            if (!LCUpdaterRootItemIsGlobalMigrationCandidate(
                    name, S_ISDIR(itemStat.st_mode),
                    S_ISLNK(itemStat.st_mode))) {
                continue;
            }
            LCUpdaterTweakItem *item =
                [self itemForFileName:name
                             fullPath:fullPath
                         relativePath:name];
            if (!item) {
                continue;
            }
            NSString *baseKey = LCTweakNameKey(item.displayName);
            BOOL twinMoved =
                [movedBaseKeys containsObject:baseKey];
            if (!twinMoved && !item.isEnabled) {
                // m1: the enabled half already migrated in an
                // earlier round (or the disabled twin landed
                // in root afterwards). A root disabled copy
                // beside a global enabled namesake is that
                // tweak's twin, not a conflict — it does not
                // load, and leaving it stranded it in root
                // retrying forever. Only when global holds
                // no disabled copy of the same name.
                BOOL globalEnabled = NO;
                BOOL globalDisabled = NO;
                for (NSString *globalName in globalNames) {
                    if (![LCTweakNameKey(
                            LCUpdaterTweakPathByStrippingDisabled(
                                globalName))
                            isEqualToString:baseKey]) {
                        continue;
                    }
                    if ([globalName.lowercaseString
                            hasSuffix:@".disabled"]) {
                        globalDisabled = YES;
                    } else {
                        globalEnabled = YES;
                    }
                }
                twinMoved = globalEnabled && !globalDisabled;
            }
            if (!twinMoved &&
                LCUpdaterTweakMoveNameConflicts(name,
                                                globalNames)) {
                LCUpdaterLog(@"Global migration: %@ already "
                             @"exists in global/, leaving "
                             @"the root copy in place", name);
                left++;
                continue;
            }
            NSError *moveError = nil;
            LCUpdaterTweakItem *movedItem =
                [self moveItem:item
                      toFolder:LCUpdaterGlobalTweakFolderName
            allowDisabledTwin:twinMoved
                         error:&moveError];
            if (movedItem) {
                moved++;
                [globalNames addObject:name];
                [movedBaseKeys addObject:baseKey];
            } else {
                left++;
                LCUpdaterLog(@"Global migration: could not "
                             @"move %@ into global/: %@",
                             name, moveError);
            }
        }
    }
    if (moved) {
        // Directory mtimes moved too, but a scan cached
        // inside the same mtime tick must not serve the
        // pre-migration listing.
        @synchronized (self) {
            [_scanCache removeAllObjects];
        }
        LCUpdaterLog(@"Global migration: moved %lu root "
                     @"tweak(s) into global/, %lu left in "
                     @"place", (unsigned long)moved,
                     (unsigned long)left);
    }
    _globalMigrationChecked = YES;
    _globalMigrationRootMtime =
        [fm attributesOfItemAtPath:root error:nil]
            [NSFileModificationDate];
    _globalMigrationGlobalMtime =
        [fm attributesOfItemAtPath:globalDirPath error:nil]
            [NSFileModificationDate];
    // Copies left behind (conflict or a failed move) retry
    // after a delay even when no mtime moved, instead of
    // waiting for relaunch; the delay keeps a permanent
    // conflict from re-logging on every scan.
    _globalMigrationRetryAfter = left
        ? [NSDate dateWithTimeIntervalSinceNow:300.0] : nil;
    _globalMigrationInProgress = NO;
    [_globalMigrationLock unlock];
}

- (NSArray<LCUpdaterTweakItem *> *)scanRootItems {
    [self recoverStaleJournalsAndResidueIfNeeded];
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return @[];
    }
    if (![self usesGlobalTweakFolder]) {
        // Old LC: the root itself is the global set.
        return [self scanItemsInDirectory:root relativePrefix:@""];
    }
    [self migrateRootTweaksToGlobalFolderIfNeeded:root];
    // New LC "Global Tweaks" = global/ contents. Root
    // strays that could not migrate (conflict/failure,
    // TweakLoader, the legacy self copy) stay listed so
    // they remain manageable; folders list as before
    // except global itself, which must not also expand
    // as a folder or every global tweak counts twice in
    // all-tweaks scans (check-all, badge, recommended).
    NSMutableArray<LCUpdaterTweakItem *> *tweaks =
        [NSMutableArray array];
    NSMutableArray<LCUpdaterTweakItem *> *folders =
        [NSMutableArray array];
    for (LCUpdaterTweakItem *item in
         [self scanItemsInDirectory:root relativePrefix:@""]) {
        if (!item.isFolder) {
            [tweaks addObject:item];
        } else if (!LCUpdaterIsGlobalTweakFolderName(
                       item.relativePath)) {
            [folders addObject:item];
        }
    }
    [tweaks addObjectsFromArray:
        [self scanFolderItems:LCUpdaterGlobalTweakFolderName]];
    [tweaks sortUsingComparator:
        ^NSComparisonResult(LCUpdaterTweakItem *a,
                            LCUpdaterTweakItem *b) {
            return [a.displayName
                caseInsensitiveCompare:b.displayName];
        }];
    [tweaks addObjectsFromArray:folders];
    return tweaks;
}

- (NSArray<LCUpdaterTweakItem *> *)scanFolderItems:(NSString *)relativeFolderPath {
    [self recoverStaleJournalsAndResidueIfNeeded];
    NSString *root = [self tweaksRootPath];
    if (!root.length || !LCTweakRelativePathIsSafe(relativeFolderPath)) {
        return @[];
    }
    NSString *directory = [root stringByAppendingPathComponent:relativeFolderPath];
    struct stat folderStat;
    if (!LCTweakPathHasNoSymlinkComponents(root, relativeFolderPath) ||
        lstat(directory.fileSystemRepresentation, &folderStat) != 0 ||
        !S_ISDIR(folderStat.st_mode)) {
        return @[];
    }
    return [self scanItemsInDirectory:directory relativePrefix:relativeFolderPath];
}

// ---------------------------------------------------------------------------
// Registry
// ---------------------------------------------------------------------------

/// Registry cache: sourceForRelativePath: runs per Tweaks
/// cell while scrolling and used to copy + re-parse the
/// whole defaults dictionary every call. Cached here;
/// invalidated by our own saveRegistry: and by any defaults
/// write (cloud-sync apply writes the key directly), via
/// NSUserDefaultsDidChangeNotification observed once.
- (NSDictionary *)loadRegistry {
    @synchronized (self) {
        if (!_registryCache) {
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                [[NSNotificationCenter defaultCenter]
                    addObserver:self
                       selector:@selector(registryDefaultsChanged)
                           name:NSUserDefaultsDidChangeNotification
                         object:nil];
            });
            NSDictionary *registry =
                [[NSUserDefaults standardUserDefaults]
                    dictionaryForKey:
                        LCUpdaterTweakSourcesDefaultsKey];
            _registryCache = registry ?: @{};
            _registryKeyIndex = nil;
        }
        return _registryCache;
    }
}

/// Registry key for a path via the cached lowercase index:
/// exact key wins, a unique case variant matches, ambiguous
/// variants never guess — same semantics as
/// LCUpdaterRegistryKeyForPath, but a miss (every unbound
/// tweak cell, every check-all filter) is a hash probe
/// instead of a scan of all bindings.
- (nullable NSString *)registryKeyForRelativePath:(NSString *)relativePath {
    if (!relativePath.length) {
        return nil;
    }
    NSDictionary *registry = [self loadRegistry];
    if (registry[relativePath]) {
        return relativePath;
    }
    NSDictionary<NSString *, id> *index = nil;
    @synchronized (self) {
        if (_registryCache == registry && !_registryKeyIndex) {
            NSMutableDictionary<NSString *, id> *built =
                [NSMutableDictionary dictionary];
            for (id key in registry) {
                if (![key isKindOfClass:[NSString class]]) {
                    continue;
                }
                NSString *lower = LCTweakNameKey((NSString *)key);
                id existing = built[lower];
                built[lower] = (existing &&
                                ![existing isEqual:key])
                    ? (id)[NSNull null] : (id)key;
            }
            _registryKeyIndex = [built copy];
        }
        index = _registryCache == registry ? _registryKeyIndex : nil;
    }
    id match = index[LCTweakNameKey(relativePath)];
    return [match isKindOfClass:[NSString class]] ? match : nil;
}

- (void)registryDefaultsChanged {
    @synchronized (self) {
        _registryCache = nil;
        _registryKeyIndex = nil;
    }
}

- (void)saveRegistry:(NSDictionary *)registry {
    [[NSUserDefaults standardUserDefaults] setObject:registry forKey:LCUpdaterTweakSourcesDefaultsKey];
    @synchronized (self) {
        _registryCache = registry;
        _registryKeyIndex = nil;
    }
}

- (BOOL)isSelfPluginRelativePath:(NSString *)relativePath {
    // Self moved to an ordinary folder (Move to Folder):
    // neither the root/UIAddOns shape nor dladdr (old
    // location while running) recognizes the rescan.
    // The move persists the destination; honor it (and
    // its .disabled twin) until it moves back.
    NSString *movedSelf = [[NSUserDefaults standardUserDefaults]
        stringForKey:@"LCUpdaterSelfMovedRelativePath"];
    if (movedSelf.length && relativePath.length &&
        ([relativePath caseInsensitiveCompare:movedSelf] ==
             NSOrderedSame ||
         [relativePath caseInsensitiveCompare:
             [movedSelf stringByAppendingString:@".disabled"]] ==
             NSOrderedSame ||
         [[relativePath stringByAppendingString:@".disabled"]
             caseInsensitiveCompare:movedSelf] ==
             NSOrderedSame)) {
        return YES;
    }
    if (LCUpdaterIsSelfPluginRelativePath(relativePath,
                                          [self ownRelativePath])) {
        return YES;
    }
    // Either load location is itself: legacy root copy
    // or UIAddOns copy (new LC), any case, enabled or
    // disabled. Both on disk: both marked self, so
    // checks/badge count the plugin once (self-update).
    return LCUpdaterRelativePathIsSelfPluginCopy(
        relativePath);
}

/// The persisted moved-self path (see isSelfPluginRelativePath:),
/// or nil. Folder rename/disable/delete must maintain it:
/// a stale prefix un-marks the real self copy (official
/// source lock and delete warnings gone) and marks whatever
/// later lands at the old path instead.
- (nullable NSString *)movedSelfRelativePath {
    NSString *movedSelf = [[NSUserDefaults standardUserDefaults]
        stringForKey:@"LCUpdaterSelfMovedRelativePath"];
    return movedSelf.length ? movedSelf : nil;
}

- (void)migrateMovedSelfFromPrefix:(NSString *)oldPrefix
                          toPrefix:(NSString *)newPrefix {
    NSString *movedSelf = [self movedSelfRelativePath];
    NSString *rest = movedSelf
        ? LCTweakRestAfterPrefix(movedSelf, oldPrefix) : nil;
    if (!rest) {
        return;
    }
    NSString *next = rest.length
        ? [newPrefix stringByAppendingFormat:@"/%@", rest]
        : newPrefix;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setObject:next
                 forKey:@"LCUpdaterSelfMovedRelativePath"];
    [defaults synchronize];
    LCUpdaterLog(@"Moved-self path follows rename: %@ -> %@",
                 movedSelf, next);
}

/// YES when the moved-self copy sits at/under `prefix`
/// (a folder about to be deleted, or the copy itself).
- (BOOL)movedSelfIsAtOrUnderPrefix:(NSString *)prefix {
    NSString *movedSelf = [self movedSelfRelativePath];
    if (!movedSelf || !prefix.length) {
        return NO;
    }
    return LCTweakRestAfterPrefix(movedSelf, prefix) != nil ||
        LCTweakRestAfterPrefix(
            [movedSelf stringByAppendingString:@".disabled"],
            prefix) != nil ||
        LCTweakRestAfterPrefix(movedSelf,
            [prefix stringByAppendingString:@".disabled"]) != nil;
}

- (void)clearMovedSelfIfAtOrUnderPrefix:(NSString *)prefix {
    if (![self movedSelfIsAtOrUnderPrefix:prefix]) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults removeObjectForKey:@"LCUpdaterSelfMovedRelativePath"];
    [defaults synchronize];
    LCUpdaterLog(@"Moved-self path cleared (deleted under %@)",
                 prefix);
}

/// #34: the plugin's own row binds the official repo by
/// construction. Synthesized on every read (installed version is
/// always the running build), never persisted.
- (LCUpdaterTweakSource *)officialSelfSource {
    LCUpdaterTweakSource *source =
        [LCUpdaterTweakSource sourceWithKind:@"github"];
    source.repo = LCUpdaterSelfUpdateDefaultRepo;
    source.assetName = @"LCAppUpdater.dylib";
    source.installedVersion = LCUpdaterVersion;
    source.installedSHA256 = @"";
    return source;
}

- (nullable LCUpdaterTweakUpdateInfo *)selfPluginUpdateInfo {
    LCUpdaterSelfUpdateInfo *info =
        [LCUpdaterSelfUpdate sharedUpdater].latestInfo;
    if (!info) {
        return nil;
    }
    LCUpdaterTweakUpdateInfo *result =
        [[LCUpdaterTweakUpdateInfo alloc] init];
    result.available = info.isNewer;
    result.unknownInstalled = NO;
    result.version = info.version;
    result.sha256 = info.assetSHA256;
    result.size = info.size;
    result.downloadURL = info.apiAssetURL ?: info.browserDownloadURL;
    result.notes = info.notes;
    result.releaseInfo = info;
    result.sourceFingerprint =
        [LCUpdaterTweakManager fingerprintForSource:
            [self officialSelfSource]];
    return result;
}

- (nullable LCUpdaterTweakSource *)sourceForRelativePath:(NSString *)relativePath {
    if (!relativePath.length) {
        return nil;
    }
    if ([self isSelfPluginRelativePath:relativePath]) {
        return [self officialSelfSource];
    }
    NSDictionary *registry = [self loadRegistry];
    // Case-only rename (in-app or external): the registry key's
    // letter case may lag the file's; the source still belongs
    // to this tweak.
    NSString *key = [self registryKeyForRelativePath:relativePath];
    if (!key) {
        key = [self migrateMovedBindingForRelativePath:relativePath];
        if (key) {
            registry = [self loadRegistry];
        }
    }
    return key ? [LCUpdaterTweakSource fromDictionary:registry[key]] : nil;
}

/// YES when `relativePath` currently names a plain tweak
/// file (or .framework bundle) under the root: no symlink
/// components, lstat type matching the suffix. An orphan
/// transfer target that was deleted or swapped for another
/// kind of file must not receive the binding — the next
/// same-name file would inherit it sight unseen.
- (BOOL)orphanTargetIsValidFile:(NSString *)relativePath
                           root:(NSString *)root {
    if (!root.length || !LCTweakRelativePathIsSafe(relativePath) ||
        !LCTweakPathHasNoSymlinkComponents(root, relativePath)) {
        return NO;
    }
    NSString *path = [root stringByAppendingPathComponent:relativePath];
    struct stat targetStat;
    if (lstat(path.fileSystemRepresentation, &targetStat) != 0 ||
        S_ISLNK(targetStat.st_mode)) {
        return NO;
    }
    NSString *base = LCUpdaterTweakPathByStrippingDisabled(
        relativePath.lastPathComponent).lowercaseString;
    if ([base hasSuffix:@".framework"]) {
        return S_ISDIR(targetStat.st_mode);
    }
    return S_ISREG(targetStat.st_mode);
}

/// Caller holds sharedStateLock.
- (void)removePendingOrphanTransferFrom:(NSString *)orphanKey
                                     to:(NSString *)relativePath {
    NSMutableArray *kept = [NSMutableArray array];
    for (NSDictionary *entry in _pendingOrphanTransfers ?: @[]) {
        if (!([entry[@"orphan"] isEqualToString:orphanKey] &&
              [entry[@"target"] isEqualToString:relativePath])) {
            [kept addObject:entry];
        }
    }
    _pendingOrphanTransfers = kept;
}

/// Caller holds sharedStateLock. Drops pairs that no longer
/// validate, so the UI never presents a stale prompt (the
/// second pair of a multi-pair queue is invalid the moment
/// the first transfer lands).
- (void)prunePendingOrphanTransfersLocked {
    if (!_pendingOrphanTransfers.count) {
        return;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return;
    }
    NSDictionary *registry = [self loadRegistry];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray *kept = [NSMutableArray array];
    for (NSDictionary *entry in _pendingOrphanTransfers) {
        NSString *orphanKey = entry[@"orphan"];
        NSString *target = entry[@"target"];
        BOOL valid = [orphanKey isKindOfClass:[NSString class]] &&
            [target isKindOfClass:[NSString class]] &&
            registry[orphanKey] != nil &&
            ![self registryKeyForRelativePath:target] &&
            [self orphanTargetIsValidFile:target root:root];
        if (valid) {
            for (NSString *variant in
                 LCTweakOldLocationVariants(orphanKey)) {
                if ([fm fileExistsAtPath:
                        [root stringByAppendingPathComponent:variant]]) {
                    valid = NO;
                }
            }
        }
        if (valid) {
            [kept addObject:entry];
        }
    }
    _pendingOrphanTransfers = kept;
}

/// Rename/move/delete of a path or folder invalidates the
/// orphan-check cache under it; the signature would catch
/// the change anyway, this just drops dead entries.
- (void)invalidateOrphanChecksWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    [[self sharedStateLock] lock];
    for (NSDictionary *dict in @[
             _orphanCheckedSignatures ?: @{},
             _orphanCheckedAt ?: @{},
             _orphanCheckInFlight ?: @{}]) {
        if (![dict isKindOfClass:[NSMutableDictionary class]]) {
            continue;
        }
        NSMutableArray *keys = [NSMutableArray array];
        for (NSString *key in dict) {
            // Cache keys are name keys (lowercase); compare
            // in the same space, component-boundary aware.
            NSString *rest = LCTweakRestAfterPrefix(
                key, LCTweakNameKey(prefix));
            if (rest) {
                [keys addObject:key];
            }
        }
        [(NSMutableDictionary *)dict removeObjectsForKeys:keys];
    }
    [[self sharedStateLock] unlock];
}

/// Pending pairs follow a rename/move of either side, so a
/// prompt queued before the rename still names live paths.
- (void)migratePendingOrphanTransfersFromPrefix:(NSString *)oldPrefix
                                       toPrefix:(NSString *)newPrefix {
    if (!oldPrefix.length || !newPrefix.length ||
        [oldPrefix isEqualToString:newPrefix]) {
        return;
    }
    [[self sharedStateLock] lock];
    NSMutableArray *migrated = [NSMutableArray array];
    for (NSDictionary *entry in _pendingOrphanTransfers ?: @[]) {
        NSMutableDictionary *next = [entry mutableCopy];
        for (NSString *field in @[@"orphan", @"target"]) {
            NSString *rest = LCTweakRestAfterPrefix(
                entry[field] ?: @"", oldPrefix);
            if (rest) {
                next[field] = rest.length
                    ? [newPrefix stringByAppendingFormat:@"/%@", rest]
                    : newPrefix;
            }
        }
        [migrated addObject:[next copy]];
    }
    _pendingOrphanTransfers = migrated;
    [[self sharedStateLock] unlock];
}

/// Manual move outside the app (root/global/UIAddOns/
/// folder): the binding (with Follow/Ignore inside it)
/// is keyed by the old relative path and the lookup
/// misses. Same name in several folders is legitimate
/// (different versions, different sources), so filename
/// alone never claims a binding — and neither does a
/// content-hash match: a pre-existing identical copy whose
/// bound twin was deleted cannot be told apart from the
/// bound file itself moved, so hash matches queue the
/// same user prompt as every other orphan candidate
/// (flagged hashMatch) instead of silently transferring.
/// Evaluation is signature-cached (re-run whenever the
/// target, the candidates, or their recorded hashes move)
/// and the hash runs on a background queue, never under
/// the shared lock or on the caller's (scrolling) thread.
/// Always returns nil: nothing is auto-claimed.
- (nullable NSString *)migrateMovedBindingForRelativePath:
    (NSString *)relativePath {
    if (!LCTweakRelativePathIsSafe(relativePath) ||
        LCTweakNameIsLoaderOrSelf(relativePath)) {
        return nil;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return nil;
    }
    NSString *checkedKey = LCTweakNameKey(relativePath);
    [[self sharedStateLock] lock];
    if (!_pendingOrphanTransfers) {
        _pendingOrphanTransfers = [NSMutableArray array];
        _orphanCheckedSignatures = [NSMutableDictionary dictionary];
        _orphanCheckedAt = [NSMutableDictionary dictionary];
        _orphanCheckInFlight = [NSMutableDictionary dictionary];
    }
    NSDate *checkedAt = _orphanCheckedAt[checkedKey];
    if (LCTweakDateIsFresh(checkedAt, 1.0)) {
        [[self sharedStateLock] unlock];
        return nil;
    }
    NSDictionary *registry = [self loadRegistry];
    NSArray<NSString *> *candidates =
        LCUpdaterRegistryBasenameKeys(registry, relativePath);
    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSString *> *orphans = [NSMutableArray array];
    NSMutableArray<NSString *> *signatureParts = [NSMutableArray array];
    // Target identity: a same-path replacement re-evaluates.
    struct stat targetStat;
    NSString *targetPath =
        [root stringByAppendingPathComponent:relativePath];
    if (lstat(targetPath.fileSystemRepresentation, &targetStat) == 0) {
        [signatureParts addObject:[NSString stringWithFormat:
            @"t:%llu:%llu:%lld:%lld.%ld",
            (unsigned long long)targetStat.st_dev,
            (unsigned long long)targetStat.st_ino,
            (long long)targetStat.st_size,
            (long long)targetStat.st_mtimespec.tv_sec,
            (long)targetStat.st_mtimespec.tv_nsec]];
    } else {
        [signatureParts addObject:@"t:absent"];
    }
    for (NSString *oldKey in candidates) {
        if (!LCTweakRelativePathIsSafe(oldKey)) {
            continue;
        }
        // Old location must be gone (enabled and disabled
        // spellings), else this is a second copy with its
        // own identity, not a move.
        BOOL oldGone = YES;
        for (NSString *variant in
             LCTweakOldLocationVariants(oldKey)) {
            if ([fm fileExistsAtPath:
                    [root stringByAppendingPathComponent:variant]]) {
                oldGone = NO;
            }
        }
        [signatureParts addObject:[NSString stringWithFormat:
            @"c:%@:%@", oldKey, oldGone ? @"gone" : @"present"]];
        if (oldGone) {
            [orphans addObject:oldKey];
        }
    }
    NSMutableArray<NSDictionary *> *actionable =
        [NSMutableArray array];
    if (orphans.count) {
        NSSet *dismissed = [NSSet setWithArray:
            [[NSUserDefaults standardUserDefaults]
                stringArrayForKey:
                    @"LCUpdaterOrphanTransferDismissed"] ?: @[]];
        NSDictionary *hashes = [self mutableOriginalPayloadHashes];
        for (NSString *oldKey in orphans) {
            LCUpdaterTweakSource *source =
                [LCUpdaterTweakSource
                    fromDictionary:registry[oldKey]];
            NSString *recorded =
                source.installedSHA256.length
                    ? source.installedSHA256 : hashes[oldKey];
            BOOL isDismissed = [dismissed containsObject:
                LCUpdaterOrphanTransferDismissKey(
                    oldKey, relativePath)];
            [signatureParts addObject:[NSString stringWithFormat:
                @"o:%@:%@:%@:%@", oldKey,
                [LCUpdaterTweakManager
                    fingerprintForSource:source],
                recorded ?: @"", isDismissed ? @"dismissed" : @"open"]];
            if (!isDismissed) {
                [actionable addObject:@{
                    @"orphan": oldKey,
                    @"recordedSHA": recorded ?: @""}];
            }
        }
    }
    NSString *signature =
        [signatureParts componentsJoinedByString:@"|"];
    if ([signature isEqualToString:
            _orphanCheckedSignatures[checkedKey]] ||
        [signature isEqualToString:
            _orphanCheckInFlight[checkedKey]]) {
        _orphanCheckedAt[checkedKey] = [NSDate date];
        [[self sharedStateLock] unlock];
        return nil;
    }
    if (!actionable.count) {
        _orphanCheckedSignatures[checkedKey] = signature;
        _orphanCheckedAt[checkedKey] = [NSDate date];
        [[self sharedStateLock] unlock];
        return nil;
    }
    _orphanCheckInFlight[checkedKey] = signature;
    [[self sharedStateLock] unlock];
    // Hash off the caller's thread and outside the lock,
    // streaming (never a whole-file read into memory).
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_UTILITY, 0), ^{
        LCUpdaterTweakManager *manager = weakSelf;
        if (!manager) {
            return;
        }
        NSString *fileSHA = nil;
        struct stat fileStat;
        if (LCTweakPathHasNoSymlinkComponents(root, relativePath) &&
            lstat(targetPath.fileSystemRepresentation,
                  &fileStat) == 0 &&
            S_ISREG(fileStat.st_mode) &&
            fileStat.st_size >= 0 &&
            fileStat.st_size <= kLCTweakMaxExtractedBytes) {
            fileSHA = LCSHA256HexOfFileAtPath(targetPath);
            // m2: the hash is only evidence about the file
            // that was hashed. If the target was swapped
            // while hashing, downgrade to a plain orphan
            // prompt instead of claiming a hash match for
            // different bytes.
            struct stat afterStat;
            if (fileSHA.length &&
                (lstat(targetPath.fileSystemRepresentation,
                       &afterStat) != 0 ||
                 afterStat.st_dev != fileStat.st_dev ||
                 afterStat.st_ino != fileStat.st_ino ||
                 afterStat.st_size != fileStat.st_size ||
                 afterStat.st_mtimespec.tv_sec !=
                     fileStat.st_mtimespec.tv_sec ||
                 afterStat.st_mtimespec.tv_nsec !=
                     fileStat.st_mtimespec.tv_nsec)) {
                fileSHA = nil;
            }
        }
        NSUInteger queued = 0;
        [[manager sharedStateLock] lock];
        BOOL wasInFlight = [signature isEqualToString:
            manager->_orphanCheckInFlight[checkedKey]];
        if (wasInFlight) {
            [manager->_orphanCheckInFlight
                removeObjectForKey:checkedKey];
            // Only the latest evaluation stamps the cache;
            // a stale completion must not overwrite a newer
            // signature and force a redundant re-check.
            manager->_orphanCheckedSignatures[checkedKey] =
                signature;
            manager->_orphanCheckedAt[checkedKey] = [NSDate date];
        }
        // Re-validate under the lock: the target may have
        // been bound, deleted, or swapped while hashing,
        // and an orphan's old file may be back.
        NSDictionary *currentRegistry = [manager loadRegistry];
        NSSet *dismissed = [NSSet setWithArray:
            [[NSUserDefaults standardUserDefaults]
                stringArrayForKey:
                    @"LCUpdaterOrphanTransferDismissed"] ?: @[]];
        BOOL targetOK =
            ![manager registryKeyForRelativePath:relativePath] &&
            [manager orphanTargetIsValidFile:relativePath
                                        root:root];
        if (targetOK) {
            for (NSDictionary *info in actionable) {
                NSString *oldKey = info[@"orphan"];
                if (!currentRegistry[oldKey] ||
                    [dismissed containsObject:
                        LCUpdaterOrphanTransferDismissKey(
                            oldKey, relativePath)]) {
                    continue;
                }
                BOOL oldGone = YES;
                for (NSString *variant in
                     LCTweakOldLocationVariants(oldKey)) {
                    if ([[NSFileManager defaultManager]
                            fileExistsAtPath:
                                [root stringByAppendingPathComponent:
                                          variant]]) {
                        oldGone = NO;
                    }
                }
                if (!oldGone) {
                    continue;
                }
                BOOL hashMatch = fileSHA.length > 0 &&
                    [info[@"recordedSHA"] length] > 0 &&
                    [[info[@"recordedSHA"] lowercaseString]
                        isEqualToString:fileSHA.lowercaseString];
                NSMutableDictionary *entry = [@{
                    @"orphan": oldKey,
                    @"target": relativePath} mutableCopy];
                if (hashMatch) {
                    entry[@"hashMatch"] = @"1";
                }
                BOOL alreadyQueued = NO;
                for (NSUInteger i = 0;
                     i < manager->_pendingOrphanTransfers.count;
                     i++) {
                    NSDictionary *existing =
                        manager->_pendingOrphanTransfers[i];
                    if ([existing[@"orphan"]
                            isEqualToString:oldKey] &&
                        [existing[@"target"]
                            isEqualToString:relativePath]) {
                        manager->_pendingOrphanTransfers[i] =
                            [entry copy];
                        alreadyQueued = YES;
                        break;
                    }
                }
                if (!alreadyQueued) {
                    [manager->_pendingOrphanTransfers
                        addObject:[entry copy]];
                    queued++;
                }
            }
        }
        [[manager sharedStateLock] unlock];
        if (queued) {
            LCUpdaterLog(@"Orphan binding prompt(s) queued "
                         @"for %@ (%lu candidate(s))",
                         relativePath, (unsigned long)queued);
            dispatch_async(dispatch_get_main_queue(), ^{
                [[NSNotificationCenter defaultCenter]
                    postNotificationName:
                        LCUpdaterOrphanTransfersDidChangeNotification
                                  object:nil];
            });
        }
    });
    return nil;
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)
    pendingOrphanBindingTransfers {
    [[self sharedStateLock] lock];
    [self prunePendingOrphanTransfersLocked];
    NSArray *result = [_pendingOrphanTransfers copy] ?: @[];
    [[self sharedStateLock] unlock];
    return result;
}

/// Caller holds sharedStateLock. Re-validates: orphan
/// still bound, target still unbound, old file still
/// gone, target still a plain tweak file of the expected
/// kind, and both sides share a display name — the prompt
/// may have sat open while things changed underneath, and
/// a binding must never land on a deleted/swapped target
/// for the next same-name file to inherit.
- (BOOL)transferOrphanBindingLockedFrom:(NSString *)orphanKey
                                     to:(NSString *)relativePath {
    if (!LCTweakRelativePathIsSafe(orphanKey) ||
        !LCTweakRelativePathIsSafe(relativePath) ||
        LCTweakNameIsLoaderOrSelf(relativePath) ||
        [self isSelfPluginRelativePath:relativePath]) {
        return NO;
    }
    NSString *orphanBase = LCTweakNameKey(
        LCUpdaterTweakPathByStrippingDisabled(
            orphanKey.lastPathComponent));
    NSString *targetBase = LCTweakNameKey(
        LCUpdaterTweakPathByStrippingDisabled(
            relativePath.lastPathComponent));
    if (![orphanBase isEqualToString:targetBase]) {
        return NO;
    }
    NSDictionary *registry = [self loadRegistry];
    if (!registry[orphanKey] ||
        [self registryKeyForRelativePath:relativePath]) {
        return NO;
    }
    NSString *root = [self tweaksRootPath];
    if (![self orphanTargetIsValidFile:relativePath root:root]) {
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *variant in
         LCTweakOldLocationVariants(orphanKey)) {
        if (root.length && [fm fileExistsAtPath:
                [root stringByAppendingPathComponent:variant]]) {
            return NO;
        }
    }
    NSMutableDictionary *moved = [registry mutableCopy];
    id entry = moved[orphanKey];
    [moved removeObjectForKey:orphanKey];
    LCTweakDeletePathVariants(moved, relativePath);
    moved[relativePath] = entry;
    [self saveRegistry:moved];
    // Original payload hash and .deb member name follow
    // the binding.
    NSMutableDictionary *hashes =
        [self mutableOriginalPayloadHashes];
    if (hashes[orphanKey]) {
        id hash = hashes[orphanKey];
        [hashes removeObjectForKey:orphanKey];
        hashes[relativePath] = hash;
        [[NSUserDefaults standardUserDefaults]
            setObject:hashes
               forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
    }
    [self migrateDebMembersFromPrefix:orphanKey
                             toPrefix:relativePath];
    // This pair and every pair it invalidates leave the
    // queue now, not at the next prompt presentation.
    [self removePendingOrphanTransferFrom:orphanKey
                                       to:relativePath];
    [self prunePendingOrphanTransfersLocked];
    LCUpdaterLog(@"Orphan binding transferred: %@ -> %@",
                 orphanKey, relativePath);
    return YES;
}

- (BOOL)transferOrphanBindingFrom:(NSString *)orphanKey
                               to:(NSString *)relativePath {
    // A secondary instance must not move bindings; the
    // pair stays queued for the main instance.
    if (!LCTweakMultiLCGuardAllows(nil)) {
        return NO;
    }
    [[self sharedStateLock] lock];
    BOOL ok = [self transferOrphanBindingLockedFrom:orphanKey
                                                 to:relativePath];
    if (!ok) {
        // Dequeue on failure: leaving the pair at the head
        // re-presented the same prompt forever with no
        // failure surfaced. The checked signature is kept,
        // so it only re-queues when something actually
        // changes (target restored, orphan state moves).
        [self removePendingOrphanTransferFrom:orphanKey
                                           to:relativePath];
        LCUpdaterLog(@"Orphan binding transfer failed and "
                     @"was dequeued: %@ -> %@",
                     orphanKey, relativePath);
    }
    [[self sharedStateLock] unlock];
    return ok;
}

- (void)dismissOrphanBindingFrom:(NSString *)orphanKey
                               to:(NSString *)relativePath {
    [[self sharedStateLock] lock];
    NSString *dismissKey = LCUpdaterOrphanTransferDismissKey(
        orphanKey, relativePath);
    NSMutableArray *dismissed = [([[NSUserDefaults
        standardUserDefaults]
        stringArrayForKey:@"LCUpdaterOrphanTransferDismissed"]
        ?: @[]) mutableCopy];
    if (![dismissed containsObject:dismissKey]) {
        [dismissed addObject:dismissKey];
        // Cap: oldest pairs fall off, worst case the
        // prompt returns once.
        while (dismissed.count > 200) {
            [dismissed removeObjectAtIndex:0];
        }
        [[NSUserDefaults standardUserDefaults]
            setObject:dismissed
               forKey:@"LCUpdaterOrphanTransferDismissed"];
    }
    [self removePendingOrphanTransferFrom:orphanKey ?: @""
                                       to:relativePath ?: @""];
    [[self sharedStateLock] unlock];
}

- (BOOL)saveSource:(LCUpdaterTweakSource *)source forRelativePath:(NSString *)relativePath {
    return [self saveSource:source forRelativePath:relativePath fillMissingSHA:YES];
}

- (BOOL)saveSource:(LCUpdaterTweakSource *)source
    forRelativePath:(NSString *)relativePath
    fillMissingSHA:(BOOL)fillMissingSHA {
    // Editor-facing entry: the file must still be at this
    // path (it may have been moved/deleted while the editor
    // was open — saving then wrote an orphan binding the
    // next same-name file would be prompted to inherit),
    // and a secondary LiveContainer must not edit bindings.
    return [self saveSource:source
        forRelativePath:relativePath
        fillMissingSHA:fillMissingSHA
        requireExistingFile:YES
        allowSecondaryInstance:NO];
}

- (BOOL)saveSource:(LCUpdaterTweakSource *)source
    forRelativePath:(NSString *)relativePath
    fillMissingSHA:(BOOL)fillMissingSHA
    requireExistingFile:(BOOL)requireExistingFile
    allowSecondaryInstance:(BOOL)allowSecondaryInstance {
    if (!source || !LCTweakRelativePathIsSafe(relativePath) ||
        LCTweakNameIsLoaderOrSelf(relativePath) ||
        [self isSelfPluginRelativePath:relativePath]) {
        // #34: the official self source is fixed; never persist a
        // registry entry that could re-point it.
        return NO;
    }
    if (!allowSecondaryInstance &&
        !LCTweakMultiLCGuardAllows(nil)) {
        return NO;
    }
    if (requireExistingFile &&
        ![self orphanTargetIsValidFile:relativePath
                                   root:[self tweaksRootPath]]) {
        LCUpdaterLog(@"Refused to save tweak source for %@ "
                     @"(file no longer at that path)",
                     relativePath);
        return NO;
    }
    if (LCTweakSourceIsPublicHTTP(source)) {
        // Public cleartext is never persisted, whoever calls:
        // the editor, an import's known-source binding, or a
        // restored registry re-save. LAN http was confirmed in
        // the editor ("Insecure HTTP Source") and is logged.
        LCUpdaterLog(@"Refused to save public HTTP tweak source %@ "
                     @"for %@ (HTTPS required)",
                     LCUpdaterDiagnosticSourceOrigin(
                         LCSafeURL(source.urlString, nil)),
                     relativePath);
        return NO;
    }
    NSURL *sourceURL = LCSafeURL(source.urlString, nil);
    if (LCTweakURLIsLocalHTTP(sourceURL)) {
        LCTweakLogLocalHTTP(sourceURL, @"source");
    }
    // Fill in the installed hash from the file on disk when unknown, so a
    // later direct/.deb check has something to compare against.
    // Prefer the recorded ORIGINAL payload hash: the on-disk file was
    // rpath-patched and re-signed at import, so its hash differs from the
    // downloaded payload and would report a phantom update immediately.
    if (fillMissingSHA && !source.installedSHA256.length) {
        NSString *stashed = [self originalPayloadHashForRelativePath:relativePath];
        if (stashed.length) {
            source.installedSHA256 = stashed;
        } else {
            // No symlink components, size-capped, streaming
            // hash: hashing through a planted link recorded
            // an outside file's hash as this tweak's payload,
            // and a huge swapped-in file was read whole.
            NSString *root = [self tweaksRootPath];
            NSString *path = root.length &&
                    LCTweakPathHasNoSymlinkComponents(root,
                                                      relativePath)
                ? [root stringByAppendingPathComponent:relativePath]
                : nil;
            struct stat fileStat;
            if (path.length &&
                lstat(path.fileSystemRepresentation,
                      &fileStat) == 0 &&
                S_ISREG(fileStat.st_mode) &&
                fileStat.st_size > 0 &&
                fileStat.st_size <= kLCTweakMaxExtractedBytes) {
                source.installedSHA256 =
                    LCSHA256HexOfFileAtPath(path) ?: @"";
            }
        }
    }
    // Registry read-modify-write under the shared lock (the
    // hash fill above stays outside: it reads a file). Two
    // concurrent saves each copied the registry and the
    // second save silently dropped the first binding.
    [[self sharedStateLock] lock];
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    NSString *oldKey =
        LCUpdaterRegistryKeyForPath(registry, relativePath);
    LCUpdaterTweakSource *oldSource = oldKey
        ? [LCUpdaterTweakSource fromDictionary:registry[oldKey]]
        : nil;
    // Drop every case-only variant key (ambiguous ones too)
    // so the entry lives under the file's current spelling
    // exactly once.
    LCTweakDeletePathVariants(registry, relativePath);
    registry[relativePath] = [source dictionaryValue];
    [self saveRegistry:registry];
    [[self sharedStateLock] unlock];
    // A changed binding invalidates any recorded .deb
    // member name for the path (the copy's provenance for
    // conflict detection is the new source now; a rebind
    // to a different .deb may carry a different member).
    // Same-source baseline updates keep it, and a .deb
    // install re-notes the member after recording, so its
    // note survives this cleanup.
    BOOL debLike = [source.kind isEqualToString:@"deb"] ||
        [source.assetName.lowercaseString hasSuffix:@".deb"];
    // Repo is part of identity: a GitHub .deb source moved
    // to another repo with the same asset name kept the old
    // member note, and conflict detection then judged
    // sibling/duplicate from the wrong package.
    BOOL sameSource = oldSource &&
        [oldSource.kind isEqualToString:source.kind ?: @""] &&
        [(oldSource.repo ?: @"")
            caseInsensitiveCompare:source.repo ?: @""] ==
            NSOrderedSame &&
        [(oldSource.urlString ?: @"")
            isEqualToString:source.urlString ?: @""] &&
        [(oldSource.assetName ?: @"")
            isEqualToString:source.assetName ?: @""];
    // No old binding + a .deb source keeps the note: a
    // fresh .deb import notes the member in its pending
    // records before the caller records the source here.
    if (!debLike || (oldSource && !sameSource)) {
        [self removeDebMembersWithPrefix:relativePath];
    }
    return YES;
}

- (void)removeSourceForRelativePath:(NSString *)relativePath {
    [self removeSourceForRelativePath:relativePath
                expectedFingerprint:nil];
}

- (BOOL)removeSourceForRelativePath:(NSString *)relativePath
              expectedFingerprint:(nullable NSString *)expectedFingerprint {
    if (!relativePath.length ||
        [self isSelfPluginRelativePath:relativePath]) {
        // #34: the official self source cannot be unbound.
        return NO;
    }
    if (!LCTweakMultiLCGuardAllows(nil)) {
        // Unbinding is a registry mutation like saveSource:;
        // a secondary instance must not edit bindings.
        return NO;
    }
    [[self sharedStateLock] lock];
    if (expectedFingerprint.length) {
        LCUpdaterTweakSource *current =
            [self sourceForRelativePath:relativePath];
        if (!current ||
            ![expectedFingerprint isEqualToString:
                  [LCUpdaterTweakManager
                      fingerprintForSource:current]]) {
            [[self sharedStateLock] unlock];
            return NO;
        }
    }
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    // Delete every case/normalization variant, ambiguous
    // ones included: removing only the unique match (or
    // nothing, when ambiguous) left a variant binding that
    // resurrected the source on the next read/sync collect.
    LCTweakDeletePathVariants(registry, relativePath);
    [registry removeObjectForKey:relativePath];
    [self saveRegistry:registry];
    [[self sharedStateLock] unlock];
    [self removeDebMembersWithPrefix:relativePath];
    return YES;
}

/// Atomically flip Follow/Ignore on the CURRENT bound
/// source. The Manage page used to mutate its whole-source
/// snapshot and save it back, rolling back any installed
/// version/SHA/HEAD baseline (or rebind) that landed since
/// the page loaded. `expectedFingerprint` pins the identity
/// the user saw: a rebind in between refuses instead of
/// toggling the new source. Returns the updated source,
/// or nil when unbound/rebound/self.
- (nullable LCUpdaterTweakSource *)
    setFollowed:(BOOL)followed
        ignored:(BOOL)ignored
    forRelativePath:(NSString *)relativePath
    expectedFingerprint:(nullable NSString *)expectedFingerprint {
    if (!relativePath.length ||
        [self isSelfPluginRelativePath:relativePath] ||
        !LCTweakMultiLCGuardAllows(nil)) {
        return nil;
    }
    [[self sharedStateLock] lock];
    LCUpdaterTweakSource *current =
        [self sourceForRelativePath:relativePath];
    if (!current ||
        (expectedFingerprint.length &&
         ![expectedFingerprint isEqualToString:
               [LCUpdaterTweakManager fingerprintForSource:current]])) {
        [[self sharedStateLock] unlock];
        return nil;
    }
    current.followed = followed;
    current.ignored = followed ? NO : ignored;
    // fillMissingSHA:NO — flag flip only; never hash the
    // file or infer a baseline under the lock.
    [self saveSource:current forRelativePath:relativePath
      fillMissingSHA:NO requireExistingFile:NO
      allowSecondaryInstance:YES];
    // saveSource can refuse (public HTTP): only report
    // success when the flags actually persisted.
    LCUpdaterTweakSource *saved =
        [self sourceForRelativePath:relativePath];
    BOOL persisted = saved && saved.followed == current.followed &&
        saved.ignored == current.ignored &&
        [saved hasSameIdentityAsSource:current];
    [[self sharedStateLock] unlock];
    return persisted ? saved : nil;
}

- (void)migrateRegistryFromPrefix:(NSString *)oldPrefix toPrefix:(NSString *)newPrefix {
    if (!oldPrefix.length || !newPrefix.length ||
        [oldPrefix isEqualToString:newPrefix]) {
        return;
    }
    [[self sharedStateLock] lock];
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    // Case/normalization-insensitive: a case-only rename
    // must still move its registry entry to the new
    // spelling, without the both-spellings-present loop
    // deleting it (see LCTweakMigrateDictionaryPrefix).
    if (LCTweakMigrateDictionaryPrefix(registry, oldPrefix,
                                       newPrefix)) {
        [self saveRegistry:registry];
    }
    [[self sharedStateLock] unlock];
}

- (void)removeRegistryKeysWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    [[self sharedStateLock] lock];
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in registry) {
        if (LCTweakRestAfterPrefix(key, prefix)) {
            [keys addObject:key];
        }
    }
    for (NSString *key in keys) {
        [registry removeObjectForKey:key];
    }
    if (keys.count > 0) {
        [self saveRegistry:registry];
    }
    [[self sharedStateLock] unlock];
}

// ---------------------------------------------------------------------------
// File operations
// ---------------------------------------------------------------------------

/// UIAddOns self copy (relative "UIAddOns/LCAppUpdater.dylib"
/// with optional .disabled): deleting/disabling it writes
/// the tombstone so root-copy migration and self-update
/// sibling sync never resurrect it; re-enabling clears it.
static BOOL LCTweakItemIsUIAddOnsSelf(LCUpdaterTweakItem *item) {
    return item.relativePath.length &&
        [item.relativePath.lowercaseString
            hasPrefix:@"uiaddons/"] &&
        LCUpdaterRelativePathIsSelfPluginCopy(item.relativePath);
}

static NSString *LCTweakRootForUIAddOnsSelfPath(NSString *fullPath) {
    // <root>/UIAddOns/<file> -> <root>
    return fullPath.stringByDeletingLastPathComponent
        .stringByDeletingLastPathComponent;
}

/// Non-main LiveContainer (multiLCStatus != 0): the host
/// hides its native tweaks tab there and tweak mutations
/// from a secondary instance can race the main one's
/// state. Refuse with a visible error instead of
/// silently half-applying. Unknown status (-1, old LC)
/// never guards.
static BOOL LCTweakMultiLCGuardAllows(NSError **error) {
    NSInteger status = LCUpdaterMultiLCStatus();
    if (status <= 0) {
        return YES;
    }
    LCUpdaterLog(@"Tweak mutation refused: multiLCStatus=%ld "
                 @"(non-main LiveContainer)", (long)status);
    if (error) {
        *error = LCTweakError(LCLocalized(
            @"Tweak changes are only available in the main LiveContainer. Open the main LiveContainer and try again."));
    }
    return NO;
}

- (BOOL)setItem:(LCUpdaterTweakItem *)item enabled:(BOOL)enabled error:(NSError **)error {
    return [self setItem:item enabled:enabled
               allowSelf:NO error:error];
}

- (BOOL)setItem:(LCUpdaterTweakItem *)item
        enabled:(BOOL)enabled
      allowSelf:(BOOL)allowSelf
          error:(NSError **)error {
    if (!item) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    if (item.isTweakLoader ||
        [item.displayName.lowercaseString isEqualToString:@"tweakloader.dylib"]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be disabled."));
        }
        return NO;
    }
    if (!allowSelf && (item.isSelfPlugin ||
        [self isSelfPluginRelativePath:item.relativePath])) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"LCAppUpdater cannot disable itself."));
        }
        return NO;
    }
    if (!LCTweakMultiLCGuardAllows(error)) {
        return NO;
    }
    // Claim first, validate inside: validating first left a
    // window where a concurrent rename/delete swapped the
    // file between the check and the move.
    if (!LCTweakRelativePathIsSafe(item.relativePath) ||
        ![self claimOperationKeys:@[item.relativePath]]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Another operation is in progress. Please try again later."));
        }
        return NO;
    }
    NSString *fullPath = [self validatedFullPathForItem:item];
    if (!fullPath) {
        [self releaseOperationKeys:@[item.relativePath]];
        if (error) {
            *error = LCTweakError(LCLocalized(@"The tweak file to replace was not found."));
        }
        return NO;
    }
    if (item.isEnabled == enabled) {
        // Already in the requested state — but only report
        // success for a file that still validates as the
        // scanned tweak; the old early return confirmed
        // stale/forged items without touching the disk.
        [self releaseOperationKeys:@[item.relativePath]];
        return YES;
    }
    NSString *newFileName = enabled
        ? item.displayName
        : [item.displayName stringByAppendingString:@".disabled"];
    NSString *newPath = [[fullPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:newFileName];
    NSString *parentPrefix = [item.relativePath stringByDeletingLastPathComponent];
    NSString *newRelativePath = [parentPrefix isEqualToString:@""]
        ? newFileName
        : [parentPrefix stringByAppendingFormat:@"/%@", newFileName];
    // Tombstone first, and its failure aborts the toggle:
    // reporting success over a failed marker write let the
    // next launch resurrect a copy the user just disabled
    // (or keep blocking one they re-enabled). A later
    // failure rolls the marker back with the file.
    BOOL uiAddOnsSelf = allowSelf && LCTweakItemIsUIAddOnsSelf(item);
    NSString *markerRoot = uiAddOnsSelf
        ? LCTweakRootForUIAddOnsSelfPath(fullPath) : nil;
    // Rollback restores the marker state from before this
    // operation, not the inverse write: enabling a copy
    // with no tombstone then failing used to manufacture
    // an opt-out, and disabling over an existing tombstone
    // then failing used to clear it.
    BOOL markerExistedBefore = uiAddOnsSelf &&
        LCUpdaterUIAddOnsTombstoneExists(markerRoot);
    if (uiAddOnsSelf) {
        BOOL markerOK = enabled
            ? LCUpdaterUIAddOnsClearTombstone(markerRoot)
            : LCUpdaterUIAddOnsWriteTombstone(markerRoot);
        LCUpdaterLog(@"UIAddOns self %@ tombstone %@ root=%@",
                     enabled ? @"enabled" : @"disabled",
                     markerOK ? @"updated" : @"FAILED",
                     markerRoot.lastPathComponent);
        if (!markerOK) {
            [self releaseOperationKeys:@[item.relativePath]];
            if (error) {
                *error = LCTweakError(LCLocalized(@"Unknown Error"));
            }
            return NO;
        }
    }
    void (^rollbackMarker)(void) = ^{
        if (!uiAddOnsSelf) {
            return;
        }
        BOOL markerOK = markerExistedBefore
            ? LCUpdaterUIAddOnsWriteTombstone(markerRoot)
            : LCUpdaterUIAddOnsClearTombstone(markerRoot);
        if (!markerOK) {
            LCUpdaterLog(@"UIAddOns self tombstone rollback "
                         @"FAILED root=%@",
                         markerRoot.lastPathComponent);
        }
    };
    NSError *moveError = nil;
    if (![[NSFileManager defaultManager] moveItemAtPath:fullPath toPath:newPath error:&moveError]) {
        rollbackMarker();
        [self releaseOperationKeys:@[item.relativePath]];
        if (error) {
            *error = moveError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    // Backups move before the registry: a failed migration
    // used to only log while the toggle reported success,
    // leaving rollback to find a split/orphaned backup set.
    // Now the file move rolls back and the failure surfaces.
    if (!LCUpdaterMoveTweakBackups([self tweakBackupsRootPath], item.relativePath, newRelativePath, item.isFolder)) {
        LCUpdaterLog(@"Backup migration failed for %@ -> %@", item.relativePath, newRelativePath);
        [[NSFileManager defaultManager] moveItemAtPath:newPath
                                                toPath:fullPath
                                                 error:nil];
        rollbackMarker();
        [self releaseOperationKeys:@[item.relativePath]];
        if (error) {
            *error = LCTweakError(LCLocalized(
                @"The tweak's backups could not be moved, so the change was cancelled."));
        }
        return NO;
    }
    [self migrateRegistryFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self migrateSourceErrorsFromPrefix:item.relativePath
                               toPrefix:newRelativePath];
    // Same as rename: the original-payload hash stash must follow the
    // enable/disable rename, or a later saved source falls back to the
    // patched on-disk hash and reports a phantom update.
    [self migrateOriginalHashesFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self migrateDebMembersFromPrefix:item.relativePath
                             toPrefix:newRelativePath];
    [self migrateMovedSelfFromPrefix:item.relativePath
                            toPrefix:newRelativePath];
    [self migratePendingOrphanTransfersFromPrefix:item.relativePath
                                         toPrefix:newRelativePath];
    [self invalidateOrphanChecksWithPrefix:item.relativePath];
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    [self releaseOperationKeys:@[item.relativePath]];
    return YES;
}

- (BOOL)deleteItem:(LCUpdaterTweakItem *)item error:(NSError **)error {
    return [self deleteItem:item claimOperation:YES
                  allowSelf:NO error:error];
}

- (BOOL)deleteItem:(LCUpdaterTweakItem *)item
         allowSelf:(BOOL)allowSelf
             error:(NSError **)error {
    return [self deleteItem:item claimOperation:YES
                  allowSelf:allowSelf error:error];
}

- (BOOL)deleteItem:(LCUpdaterTweakItem *)item
    claimOperation:(BOOL)claim
         allowSelf:(BOOL)allowSelf
             error:(NSError **)error {
    if (!item) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    if (item.isTweakLoader ||
        [item.displayName.lowercaseString isEqualToString:@"tweakloader.dylib"]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be deleted."));
        }
        return NO;
    }
    if (!allowSelf && (item.isSelfPlugin ||
        [self isSelfPluginRelativePath:item.relativePath])) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"LCAppUpdater cannot delete itself."));
        }
        return NO;
    }
    if (!LCTweakMultiLCGuardAllows(error)) {
        return NO;
    }
    if (item.isFolder &&
        [item.relativePath.lowercaseString
            isEqualToString:@"uiaddons"]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"The UIAddOns folder is LiveContainer's plugin storage and cannot be renamed or deleted."));
        }
        return NO;
    }
    if (item.isFolder &&
        LCUpdaterIsGlobalTweakFolderName(item.relativePath)) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"The global folder is LiveContainer's global tweak storage and cannot be renamed or deleted."));
        }
        return NO;
    }
    if (!allowSelf && item.isFolder &&
        [self movedSelfIsAtOrUnderPrefix:item.relativePath]) {
        // The folder holds the moved self copy: deleting it
        // wholesale bypassed every self warning, and the
        // stale moved-self path then marked the next file
        // landing there as the plugin.
        if (error) {
            *error = LCTweakError(LCLocalized(@"LCAppUpdater cannot delete itself."));
        }
        return NO;
    }
    // Claim first, validate inside (when the caller does not
    // already hold the claim): validating first left a window
    // where the file could be swapped before the delete.
    // Delete by validated path only: item.fullPath alone could
    // name a different file (stale scan, name reused) or a
    // path outside the Tweaks root entirely.
    if (claim && (!LCTweakRelativePathIsSafe(item.relativePath) ||
                  ![self claimOperationKeys:@[item.relativePath]])) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Another operation is in progress. Please try again later."));
        }
        return NO;
    }
    NSString *fullPath = [self validatedFullPathForItem:item];
    if (!fullPath) {
        if (claim) {
            [self releaseOperationKeys:@[item.relativePath]];
        }
        if (error) {
            *error = LCTweakError(LCLocalized(@"The tweak file to replace was not found."));
        }
        return NO;
    }
    // Enabled/disabled dylib twins share one backup directory
    // (the key strips ".disabled"): deleting one copy must not
    // delete the surviving copy's backups with it. Folders and
    // frameworks have no such shared key, so a ".disabled"
    // namesake must not preserve their backup tree either.
    BOOL isPlainDylib = !item.isFolder && !item.isFramework &&
        [item.displayName.lowercaseString hasSuffix:@".dylib"];
    NSString *twinPath = !isPlainDylib ? nil : (item.isEnabled
        ? [fullPath stringByAppendingString:@".disabled"]
        : ([fullPath.lowercaseString hasSuffix:@".disabled"]
               ? [fullPath substringToIndex:
                     fullPath.length - @".disabled".length]
               : nil));
    struct stat twinStat;
    BOOL twinExists = twinPath.length &&
        lstat(twinPath.fileSystemRepresentation, &twinStat) == 0 &&
        !S_ISLNK(twinStat.st_mode);
    // Tombstone before the delete, failure aborts: a
    // deleted UIAddOns self whose marker write failed was
    // resurrected by migration/self-update next launch
    // while this delete reported success.
    BOOL uiAddOnsSelf = allowSelf && LCTweakItemIsUIAddOnsSelf(item);
    NSString *markerRoot = uiAddOnsSelf
        ? LCTweakRootForUIAddOnsSelfPath(fullPath) : nil;
    BOOL markerExistedBefore = uiAddOnsSelf &&
        LCUpdaterUIAddOnsTombstoneExists(markerRoot);
    if (uiAddOnsSelf) {
        BOOL markerOK = LCUpdaterUIAddOnsWriteTombstone(markerRoot);
        LCUpdaterLog(@"UIAddOns self deleted tombstone %@ root=%@",
                     markerOK ? @"written" : @"FAILED",
                     markerRoot.lastPathComponent);
        if (!markerOK) {
            if (claim) {
                [self releaseOperationKeys:@[item.relativePath]];
            }
            if (error) {
                *error = LCTweakError(LCLocalized(@"Unknown Error"));
            }
            return NO;
        }
    }
    NSError *removeError = nil;
    if (![[NSFileManager defaultManager] removeItemAtPath:fullPath error:&removeError]) {
        if (uiAddOnsSelf &&
            !(markerExistedBefore
                  ? LCUpdaterUIAddOnsWriteTombstone(markerRoot)
                  : LCUpdaterUIAddOnsClearTombstone(markerRoot))) {
            LCUpdaterLog(@"UIAddOns self tombstone rollback "
                         @"FAILED root=%@",
                         markerRoot.lastPathComponent);
        }
        if (claim) {
            [self releaseOperationKeys:@[item.relativePath]];
        }
        if (error) {
            *error = removeError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    [self removeRegistryKeysWithPrefix:item.relativePath];
    [self removeSourceErrorsWithPrefix:item.relativePath];
    [self removeOriginalHashesWithPrefix:item.relativePath];
    [self removeDebMembersWithPrefix:item.relativePath];
    if (isPlainDylib && !twinExists) {
        // m3: no twin file survives, so state recorded
        // under the other spelling is a ghost: a same-name
        // file landing later would silently inherit its
        // binding/hash/member name. Clear both spellings.
        NSString *twinRelativePath = item.isEnabled
            ? [item.relativePath
                  stringByAppendingString:@".disabled"]
            : LCUpdaterTweakPathByStrippingDisabled(
                  item.relativePath);
        if (twinRelativePath.length &&
            ![LCTweakNameKey(twinRelativePath)
                isEqualToString:LCTweakNameKey(item.relativePath)]) {
            [self removeRegistryKeysWithPrefix:twinRelativePath];
            [self removeSourceErrorsWithPrefix:twinRelativePath];
            [self removeOriginalHashesWithPrefix:twinRelativePath];
            [self removeDebMembersWithPrefix:twinRelativePath];
        }
    }
    if (!twinExists) {
        // A surviving disabled twin is still the self copy;
        // clearing the marker would un-mark it.
        [self clearMovedSelfIfAtOrUnderPrefix:item.relativePath];
    }
    [self invalidateOrphanChecksWithPrefix:item.relativePath];
    (void)[self pendingOrphanBindingTransfers]; // prune stale pairs
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    if (!twinExists &&
        !LCUpdaterRemoveTweakBackups([self tweakBackupsRootPath], item.relativePath, item.isFolder)) {
        LCUpdaterLog(@"Backup cleanup failed for %@", item.relativePath);
    }
    if (claim) {
        [self releaseOperationKeys:@[item.relativePath]];
    }
    return YES;
}

/// 1.5.1: create a top-level per-app folder (LiveContainer's own
/// Tweaks page has this; the plugin's tab did not).
- (nullable LCUpdaterTweakItem *)createFolderWithName:(NSString *)name
                                               error:(NSError **)error {
    if (!LCTweakMultiLCGuardAllows(error)) {
        return nil;
    }
    NSString *trimmed = [LCSafeString(name) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || [trimmed containsString:@"/"] ||
        [trimmed hasPrefix:@"."] || [trimmed isEqualToString:@".."] ||
        // A folder named like a tweak/framework/disabled copy
        // scans as something it is not.
        [trimmed.lowercaseString hasSuffix:@".dylib"] ||
        [trimmed.lowercaseString hasSuffix:@".framework"] ||
        [trimmed.lowercaseString hasSuffix:@".disabled"] ||
        // Reserved load locations: a user folder with
        // either name becomes host plugin / global
        // storage, not a per-app folder.
        [trimmed.lowercaseString isEqualToString:@"uiaddons"] ||
        LCUpdaterIsGlobalTweakFolderName(trimmed)) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Enter a valid folder name (cannot be empty, cannot contain /, cannot start with .)."));
        }
        return nil;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Tweaks folder not found."));
        }
        return nil;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *listError = nil;
    NSArray<NSString *> *existing = [fm contentsOfDirectoryAtPath:root error:&listError];
    for (NSString *item in existing ?: @[]) {
        if ([LCTweakNameKey(item) isEqualToString:
                LCTweakNameKey(trimmed)]) {
            if (error) {
                *error = LCTweakError(LCLocalizedFormat(@"A file or folder with that name already exists: %@.", trimmed));
            }
            return nil;
        }
    }
    if (![self claimOperationKeys:@[trimmed]]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Another operation is in progress. Please try again later."));
        }
        return nil;
    }
    NSString *path = [root stringByAppendingPathComponent:trimmed];
    NSError *createError = nil;
    BOOL created = [fm createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:&createError];
    [self releaseOperationKeys:@[trimmed]];
    if (!created) {
        if (error) {
            *error = createError ?: LCTweakError(LCLocalized(@"Failed to create the folder."));
        }
        return nil;
    }
    LCUpdaterTweakItem *item = [[LCUpdaterTweakItem alloc] init];
    item.relativePath = trimmed;
    item.fileName = trimmed;
    item.displayName = trimmed;
    item.fullPath = path;
    item.isEnabled = YES;
    item.isFolder = YES;
    [self bindIdentityOfPath:path toItem:item];
    return item;
}

- (nullable LCUpdaterTweakItem *)renameItem:(LCUpdaterTweakItem *)item
                                     toName:(NSString *)name
                                      error:(NSError **)error {
    NSString *clean = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    // A leading dot hides the item from every scan (dotfiles are
    // skipped), exactly why createFolderWithName: rejects it:
    // renaming to ".Foo.dylib" made the tweak vanish from the UI
    // while still loading.
    if (!item || clean.length == 0 || [clean hasPrefix:@"."] ||
        [clean rangeOfString:@"/"].location != NSNotFound) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Enter a valid new name (no / allowed)."));
        }
        return nil;
    }
    if (item.isTweakLoader ||
        [item.displayName.lowercaseString isEqualToString:@"tweakloader.dylib"]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be renamed."));
        }
        return nil;
    }
    if (item.isSelfPlugin ||
        [self isSelfPluginRelativePath:item.relativePath]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"LCAppUpdater cannot rename itself."));
        }
        return nil;
    }
    BOOL protectedFolder = item.isFolder &&
        ([item.relativePath.lowercaseString
             isEqualToString:@"uiaddons"] ||
         LCUpdaterIsGlobalTweakFolderName(item.relativePath));
    BOOL protectedName =
        [clean.lowercaseString isEqualToString:@"uiaddons"] ||
        LCUpdaterIsGlobalTweakFolderName(clean);
    if (protectedFolder || protectedName) {
        BOOL globalName = protectedFolder
            ? LCUpdaterIsGlobalTweakFolderName(item.relativePath)
            : LCUpdaterIsGlobalTweakFolderName(clean);
        if (error) {
            *error = LCTweakError(LCLocalized(globalName
                ? @"The global folder is LiveContainer's global tweak storage and cannot be renamed or deleted."
                : @"The UIAddOns folder is LiveContainer's plugin storage and cannot be renamed or deleted."));
        }
        return nil;
    }
    // The target name is guarded too: renaming an ordinary
    // tweak onto the loader/plugin name (when that file is
    // absent) would plant a file LiveContainer loads as its
    // loader, or a second "self" the official source binds.
    if (!item.isFolder && LCTweakNameIsLoaderOrSelf(clean)) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"That name is reserved by LiveContainer."));
        }
        return nil;
    }
    if (item.isFolder &&
        ([clean.lowercaseString hasSuffix:@".dylib"] ||
         [clean.lowercaseString hasSuffix:@".framework"] ||
         [clean.lowercaseString hasSuffix:@".disabled"])) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Enter a valid new name (no / allowed)."));
        }
        return nil;
    }
    if (!LCTweakMultiLCGuardAllows(error)) {
        return nil;
    }
    if (!item.isFolder) {
        NSString *requiredSuffix = item.isFramework ? @".framework" : @".dylib";
        if (![clean.lowercaseString hasSuffix:requiredSuffix]) {
            if (error) {
                *error = LCTweakError(LCLocalizedFormat(@"The new name must end with %@.", requiredSuffix));
            }
            return nil;
        }
    }
    NSString *newFileName = item.isEnabled ? clean : [clean stringByAppendingString:@".disabled"];
    if ([newFileName isEqualToString:item.fileName]) {
        // No-op rename still validates: returning the item
        // unchecked confirmed a stale/swapped file as renamed.
        if (!LCTweakRelativePathIsSafe(item.relativePath) ||
            ![self claimOperationKeys:@[item.relativePath]]) {
            if (error) {
                *error = LCTweakError(LCLocalized(@"Another operation is in progress. Please try again later."));
            }
            return nil;
        }
        BOOL valid = [self validatedFullPathForItem:item] != nil;
        [self releaseOperationKeys:@[item.relativePath]];
        if (!valid) {
            if (error) {
                *error = LCTweakError(LCLocalized(@"The tweak file to replace was not found."));
            }
            return nil;
        }
        return item;
    }
    NSString *parentPrefix = [item.relativePath stringByDeletingLastPathComponent];
    NSString *newRelativePath = [parentPrefix isEqualToString:@""]
        ? newFileName
        : [parentPrefix stringByAppendingFormat:@"/%@", newFileName];
    // Claim both names first, validate inside: a concurrent
    // import/rename onto the target, or an operation on the
    // source, must not race the move and the registry
    // migration behind it — and the source must not be
    // swapped between validation and the move.
    if (!LCTweakRelativePathIsSafe(item.relativePath) ||
        ![self claimOperationKeys:@[item.relativePath, newRelativePath]]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Another operation is in progress. Please try again later."));
        }
        return nil;
    }
    NSString *fullPath = [self validatedFullPathForItem:item];
    if (!fullPath) {
        [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
        if (error) {
            *error = LCTweakError(LCLocalized(@"The tweak file to replace was not found."));
        }
        return nil;
    }
    NSString *newPath = [[fullPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:newFileName];
    // A case-only rename targets the same file on a
    // case-insensitive filesystem: fileExistsAtPath: says YES
    // and a direct move may refuse. Route it through a temp
    // name so the new spelling actually lands.
    BOOL caseOnlyRename =
        [LCTweakNameKey(newFileName) isEqualToString:
            LCTweakNameKey(item.fileName)];
    if (!caseOnlyRename &&
        [[NSFileManager defaultManager] fileExistsAtPath:newPath]) {
        [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
        if (error) {
            *error = LCTweakError(LCLocalized(@"A file with the same name already exists."));
        }
        return nil;
    }
    if (!item.isFolder && !caseOnlyRename) {
        // The .disabled twin of the target name counts too
        // (moveItem: already refused it): Foo -> Bar beside
        // an existing Bar.dylib.disabled silently created
        // an enabled/disabled conflict pair.
        NSString *twinName = item.isEnabled
            ? [clean stringByAppendingString:@".disabled"] : clean;
        NSString *twinPath = [[fullPath
            stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:twinName];
        struct stat twinStat;
        if (lstat(twinPath.fileSystemRepresentation,
                  &twinStat) == 0) {
            [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
            if (error) {
                *error = LCTweakError(LCLocalized(@"A file with the same name already exists."));
            }
            return nil;
        }
    }
    NSError *moveError = nil;
    BOOL moved = NO;
    if (caseOnlyRename) {
        // ".<UUID>.rename" is 44 bytes: truncate the copied
        // leaf prefix so a near-NAME_MAX name can still rename.
        NSString *tempName = [NSString stringWithFormat:@"%@.%@.rename",
            LCTweakLeafTruncatedToBytes(item.fileName, 255 - 44),
            NSUUID.UUID.UUIDString];
        NSString *tempPath = [[fullPath
            stringByDeletingLastPathComponent]
            stringByAppendingPathComponent:tempName];
        moved = [[NSFileManager defaultManager]
                    moveItemAtPath:fullPath
                            toPath:tempPath error:&moveError] &&
                [[NSFileManager defaultManager]
                    moveItemAtPath:tempPath
                            toPath:newPath error:&moveError];
        if (!moved &&
            [[NSFileManager defaultManager] fileExistsAtPath:tempPath] &&
            ![[NSFileManager defaultManager]
                fileExistsAtPath:fullPath]) {
            // Best effort: put the file back under its old name.
            [[NSFileManager defaultManager] moveItemAtPath:tempPath
                                                    toPath:fullPath
                                                     error:nil];
        }
    } else {
        moved = [[NSFileManager defaultManager]
                    moveItemAtPath:fullPath
                            toPath:newPath error:&moveError];
    }
    if (!moved) {
        [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
        if (error) {
            *error = moveError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return nil;
    }
    // Backups first (see setItem:enabled:): a failed backup
    // migration cancels the rename instead of reporting
    // success over a split backup set.
    if (!LCUpdaterMoveTweakBackups([self tweakBackupsRootPath], item.relativePath, newRelativePath, item.isFolder)) {
        LCUpdaterLog(@"Backup migration failed for %@ -> %@", item.relativePath, newRelativePath);
        [[NSFileManager defaultManager] moveItemAtPath:newPath
                                                toPath:fullPath
                                                 error:nil];
        [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
        if (error) {
            *error = LCTweakError(LCLocalized(
                @"The tweak's backups could not be moved, so the change was cancelled."));
        }
        return nil;
    }
    [self migrateRegistryFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self migrateSourceErrorsFromPrefix:item.relativePath
                               toPrefix:newRelativePath];
    [self migrateOriginalHashesFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self migrateDebMembersFromPrefix:item.relativePath
                             toPrefix:newRelativePath];
    // A folder rename carries the moved self copy with it;
    // the persisted path must follow or the copy loses its
    // self marking and the old path keeps it.
    [self migrateMovedSelfFromPrefix:item.relativePath
                            toPrefix:newRelativePath];
    [self migratePendingOrphanTransfersFromPrefix:item.relativePath
                                         toPrefix:newRelativePath];
    [self invalidateOrphanChecksWithPrefix:item.relativePath];
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    LCUpdaterTweakItem *renamed =
        [self itemForFileName:newFileName fullPath:newPath relativePath:newRelativePath];
    [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
    return renamed;
}

- (nullable LCUpdaterTweakItem *)moveItem:(LCUpdaterTweakItem *)item
                                 toFolder:(NSString *)folder
                                    error:(NSError **)error {
    return [self moveItem:item
                 toFolder:folder
       allowDisabledTwin:NO
                    error:error];
}

- (nullable LCUpdaterTweakItem *)moveItem:(LCUpdaterTweakItem *)item
                                 toFolder:(NSString *)folder
                       allowDisabledTwin:(BOOL)allowDisabledTwin
                                    error:(NSError **)error {
    if (!item || item.isFolder ||
        !LCUpdaterTweakMoveFolderIsValid(folder)) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Enter a valid folder name (cannot be empty, cannot contain /, cannot start with .)."));
        }
        return nil;
    }
    if (!LCTweakMultiLCGuardAllows(error)) {
        return nil;
    }
    if (item.isTweakLoader ||
        [item.displayName.lowercaseString isEqualToString:@"tweakloader.dylib"]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be moved."));
        }
        return nil;
    }
    NSString *newRelativePath =
        LCUpdaterTweakMoveTargetRelativePath(item.fileName, folder);
    if (!newRelativePath ||
        !LCTweakRelativePathIsSafe(item.relativePath) ||
        !LCTweakRelativePathIsSafe(newRelativePath)) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"The tweak file to replace was not found."));
        }
        return nil;
    }
    if ([newRelativePath caseInsensitiveCompare:
            item.relativePath] == NSOrderedSame) {
        // Already there (folder spelling case may differ,
        // e.g. Global/ vs global/): a move onto itself
        // would only conflict with its own name.
        return item;
    }
    if (folder.length &&
        ![folder.lowercaseString
            isEqualToString:@"uiaddons"] &&
        !LCUpdaterIsGlobalTweakFolderName(folder) &&
        (item.isSelfPlugin ||
         [self isSelfPluginRelativePath:item.relativePath])) {
        // m4: the moved-self marker is a single slot. Moving
        // a second self copy into an ordinary folder used
        // to overwrite it, un-marking the first copy (badge
        // / self-update accounting drifted, delete warnings
        // gone). Refuse while the marked copy still exists;
        // moving that copy back or deleting it frees the
        // slot. A stale marker (file gone) is overwritten.
        NSString *marked = [self movedSelfRelativePath];
        NSString *rootPath = [self tweaksRootPath];
        if (marked.length && rootPath.length &&
            ![LCTweakNameKey(
                LCUpdaterTweakPathByStrippingDisabled(marked))
                isEqualToString:LCTweakNameKey(
                    LCUpdaterTweakPathByStrippingDisabled(
                        item.relativePath))]) {
            struct stat markedStat;
            NSString *markedPath = [rootPath
                stringByAppendingPathComponent:marked];
            BOOL markedExists =
                lstat(markedPath.fileSystemRepresentation,
                      &markedStat) == 0 ||
                lstat([markedPath
                          stringByAppendingString:@".disabled"]
                          .fileSystemRepresentation,
                      &markedStat) == 0 ||
                ([marked.lowercaseString
                     hasSuffix:@".disabled"] &&
                 lstat([rootPath stringByAppendingPathComponent:
                            LCUpdaterTweakPathByStrippingDisabled(
                                marked)]
                           .fileSystemRepresentation,
                       &markedStat) == 0);
            if (markedExists) {
                if (error) {
                    *error = LCTweakError(LCLocalized(
                        @"Another copy of LCAppUpdater is already in a folder. Move it back or delete it first."));
                }
                return nil;
            }
        }
    }
    if (![self claimOperationKeys:@[item.relativePath, newRelativePath]]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Another operation is in progress. Please try again later."));
        }
        return nil;
    }
    NSString *fullPath = [self validatedFullPathForItem:item];
    NSString *root = [self tweaksRootPath];
    // Global target on new LC: the folder is host
    // storage, create it when missing (a fresh install
    // may not have one yet). A symlink/file there makes
    // ensure fail and the checks below refuse the move.
    if (root.length && [self usesGlobalTweakFolder] &&
        LCUpdaterIsGlobalTweakFolderName(folder)) {
        [self ensureGlobalTweakFolder:root];
    }
    NSString *targetDir = folder.length
        ? [root stringByAppendingPathComponent:folder] : root;
    BOOL isDir = NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    // Symlink target folder escapes the Tweaks root
    // (scan rejects these; move must too).
    BOOL targetSafe = !folder.length ||
        LCTweakPathHasNoSymlinkComponents(root, folder);
    // A non-self LCAppUpdater.dylib must not move into a
    // self load location and impersonate the plugin: the
    // Tweaks root (old LC's global set, and a self copy on
    // new LC too), UIAddOns, or global/ all read as self
    // in list/badge/source. The root was the gap: Move to
    // Global on old LC passes folder=nil.
    BOOL fakeSelf =
        (!folder.length ||
         [folder.lowercaseString isEqualToString:@"uiaddons"] ||
         LCUpdaterIsGlobalTweakFolderName(folder)) &&
        [item.displayName.lowercaseString
            isEqualToString:@"lcappupdater.dylib"] &&
        !item.isSelfPlugin;
    if (!fullPath || !root.length || !targetSafe || fakeSelf ||
        ![fm fileExistsAtPath:targetDir isDirectory:&isDir] || !isDir) {
        [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
        if (error) {
            *error = LCTweakError(LCLocalized(@"Tweaks folder not found."));
        }
        return nil;
    }
    NSError *listError = nil;
    NSArray<NSString *> *existing =
        [fm contentsOfDirectoryAtPath:targetDir error:&listError];
    if (!existing) {
        [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
        if (error) {
            *error = listError ?: LCTweakError(LCLocalized(@"Tweaks folder not found."));
        }
        return nil;
    }
    NSArray<NSString *> *conflictNames = existing;
    if (allowDisabledTwin) {
        // Auto-migration only: the enabled/disabled twin
        // that just landed is this tweak's other half,
        // not a conflict. An exact same-state namesake
        // still conflicts.
        NSMutableArray<NSString *> *filtered =
            [NSMutableArray array];
        NSString *baseKey = LCTweakNameKey(item.displayName);
        for (NSString *name in existing) {
            BOOL isTwin =
                [LCTweakNameKey(
                    LCUpdaterTweakPathByStrippingDisabled(name))
                    isEqualToString:baseKey] &&
                [name caseInsensitiveCompare:item.fileName] !=
                    NSOrderedSame;
            if (!isTwin) {
                [filtered addObject:name];
            }
        }
        conflictNames = filtered;
    }
    if (LCUpdaterTweakMoveNameConflicts(item.fileName,
                                        conflictNames)) {
        [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
        if (error) {
            *error = LCTweakError(LCLocalized(@"A file with the same name already exists in that folder."));
        }
        return nil;
    }
    NSString *newPath =
        [targetDir stringByAppendingPathComponent:item.fileName];
    // Tombstone before the move, failure aborts (same rule
    // as disable/delete): leaving UIAddOns is an opt-out
    // the marker must record, entering it clears the
    // opt-out. Reporting success over a failed marker let
    // migration resurrect — or keep blocking — the copy.
    BOOL selfItem = item.isSelfPlugin ||
        [self isSelfPluginRelativePath:item.relativePath];
    BOOL wasUIAddOns = selfItem && LCTweakItemIsUIAddOnsSelf(item);
    BOOL toUIAddOns = selfItem &&
        [folder caseInsensitiveCompare:@"UIAddOns"] ==
            NSOrderedSame;
    BOOL markerWrite = wasUIAddOns && !toUIAddOns;
    BOOL markerClear = toUIAddOns && !wasUIAddOns;
    BOOL markerExistedBefore =
        (markerWrite || markerClear) &&
        LCUpdaterUIAddOnsTombstoneExists(root);
    if (markerWrite || markerClear) {
        BOOL markerOK = markerWrite
            ? LCUpdaterUIAddOnsWriteTombstone(root)
            : LCUpdaterUIAddOnsClearTombstone(root);
        LCUpdaterLog(@"UIAddOns self moved %@ tombstone %@",
                     markerWrite ? @"out" : @"in",
                     markerOK ? @"updated" : @"FAILED");
        if (!markerOK) {
            [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
            if (error) {
                *error = LCTweakError(LCLocalized(@"Unknown Error"));
            }
            return nil;
        }
    }
    void (^rollbackMarker)(void) = ^{
        if (!markerWrite && !markerClear) {
            return;
        }
        // Restore the pre-move marker state, not the
        // inverse write (see the toggle path).
        BOOL markerOK = markerExistedBefore
            ? LCUpdaterUIAddOnsWriteTombstone(root)
            : LCUpdaterUIAddOnsClearTombstone(root);
        if (!markerOK) {
            LCUpdaterLog(@"UIAddOns self tombstone rollback FAILED");
        }
    };
    NSError *moveError = nil;
    if (![fm moveItemAtPath:fullPath toPath:newPath error:&moveError]) {
        rollbackMarker();
        [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
        if (error) {
            *error = moveError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return nil;
    }
    // Enabled/disabled twins share one backup directory:
    // if the twin stays behind, the backups stay with it
    // (same rule delete applies); moving them would strip
    // the surviving copy.
    NSString *twinFullPath = item.isEnabled
        ? [fullPath stringByAppendingString:@".disabled"]
        : ([fullPath.lowercaseString hasSuffix:@".disabled"]
               ? [fullPath substringToIndex:
                     fullPath.length - @".disabled".length]
               : nil);
    struct stat twinStat;
    BOOL twinStays = !item.isFolder && !item.isFramework &&
        twinFullPath.length &&
        lstat(twinFullPath.fileSystemRepresentation,
              &twinStat) == 0 &&
        !S_ISLNK(twinStat.st_mode);
    if (twinStays) {
        LCUpdaterLog(@"Move %@ -> %@: twin remains, "
                     @"backups stay with twin",
                     item.relativePath, newRelativePath);
    }
    if (!twinStays &&
        !LCUpdaterMoveTweakBackups([self tweakBackupsRootPath],
                                   item.relativePath, newRelativePath, NO)) {
        LCUpdaterLog(@"Backup migration failed for %@ -> %@",
                     item.relativePath, newRelativePath);
        NSError *rollbackError = nil;
        if (![fm moveItemAtPath:newPath toPath:fullPath
                           error:&rollbackError]) {
            LCUpdaterLog(@"Move rollback failed %@ -> %@: %@",
                         newPath, fullPath, rollbackError);
        }
        rollbackMarker();
        [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
        if (error) {
            *error = LCTweakError(LCLocalized(
                @"The tweak's backups could not be moved, so the change was cancelled."));
        }
        return nil;
    }
    [self migrateRegistryFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self migrateSourceErrorsFromPrefix:item.relativePath
                               toPrefix:newRelativePath];
    [self migrateOriginalHashesFromPrefix:item.relativePath
                                 toPrefix:newRelativePath];
    [self migrateDebMembersFromPrefix:item.relativePath
                             toPrefix:newRelativePath];
    [self migratePendingOrphanTransfersFromPrefix:item.relativePath
                                         toPrefix:newRelativePath];
    [self invalidateOrphanChecksWithPrefix:item.relativePath];
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    if (selfItem) {
        // Tombstone already handled before the move. The
        // moved-self marker is only for ordinary folders:
        // root/global/UIAddOns copies are recognized by
        // shape, and a stale marker for those locations
        // would mark a later namesake after this copy goes.
        NSUserDefaults *defaults =
            [NSUserDefaults standardUserDefaults];
        if (folder.length && !toUIAddOns &&
            !LCUpdaterIsGlobalTweakFolderName(folder)) {
            [defaults setObject:newRelativePath
                         forKey:@"LCUpdaterSelfMovedRelativePath"];
        } else {
            [defaults removeObjectForKey:
                @"LCUpdaterSelfMovedRelativePath"];
        }
        [defaults synchronize];
    }
    LCUpdaterTweakItem *moved =
        [self itemForFileName:item.fileName
                     fullPath:newPath
                 relativePath:newRelativePath];
    [self releaseOperationKeys:@[item.relativePath, newRelativePath]];
    return moved;
}

// ---------------------------------------------------------------------------
// Signing (same LCUtils selectors as self-update)
// ---------------------------------------------------------------------------

- (void)signFileURLs:(NSArray<NSURL *> *)urls
          completion:(void (^)(BOOL success, NSString * _Nullable message))completion {
    // Bounded wait: a signer that never calls back used to
    // hold the caller's operation claim (and the UI) for
    // the life of the process. The timeout completes as
    // failure once; a late signer callback is ignored.
    // Callers here are import/sign-all (no rollback over
    // the signed path), so completing on timeout cannot
    // race a restore — the replace pipeline has its own
    // soft/hard timeout in LCUpdaterSelfUpdate.
    __block BOOL finished = NO;
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (finished) {
                return;
            }
            finished = YES;
            if (completion) {
                completion(ok, message);
            }
        });
    };
    NSTimeInterval signTimeout =
        MIN(180.0 + 60.0 * (NSTimeInterval)MAX(urls.count, 1) - 60.0,
            15.0 * 60.0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(signTimeout *
                                           NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!finished) {
            LCUpdaterLog(@"Tweak signing timed out (%lu files)",
                         (unsigned long)urls.count);
            done(NO, LCLocalized(@"Signing did not finish in time."));
        }
    });
    Class utils = NSClassFromString(@"LCUtils");
    Class shared = NSClassFromString(@"LCSharedUtils");
    SEL signSel = NULL;
    LCUpdaterSigningReadiness readiness = LCUpdaterSigningReadinessForUtils(utils, shared, &signSel);
    if (readiness == LCUpdaterSigningNoAPI) {
        done(NO, LCLocalized(@"This LiveContainer version does not expose a signing API the plugin can use. Please update LiveContainer and try again."));
        return;
    }
    if (readiness != LCUpdaterSigningReady) {
        done(NO, LCLocalized(@"LiveContainer has no signing certificate available. Configure a certificate in LiveContainer first."));
        return;
    }
    if (!utils || !signSel || ![utils respondsToSelector:signSel]) {
        done(NO, LCLocalized(@"This LiveContainer version does not expose a signing API the plugin can use. Please update LiveContainer and try again."));
        return;
    }
    @try {
        ((LCTweakSignFilesImp)objc_msgSend)(utils, signSel, urls, ^(BOOL success, NSError *signError) {
            if (success) {
                done(YES, nil);
            } else {
                done(NO, LCUpdaterLocalizedErrorMessage(signError) ?: LCLocalized(@"Signing failed."));
            }
        });
    } @catch (NSException *exception) {
        done(NO, LCLocalized(@"LiveContainer's signing API raised an exception."));
    }
}

- (void)signAllInFolder:(NSString *)relativeFolderPath
             completion:(void (^)(BOOL, NSString *))completion {
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(NO, multiLCError.localizedDescription);
            }
        });
        return;
    }
    NSArray<LCUpdaterTweakItem *> *items = relativeFolderPath.length
        ? [self scanFolderItems:relativeFolderPath]
        : [self scanRootItems];
    NSMutableArray<LCUpdaterTweakItem *> *candidates =
        [NSMutableArray array];
    NSMutableArray<NSString *> *claimPaths = [NSMutableArray array];
    // Loader/self are never signed here (every other
    // operation refuses them too); count them and surface
    // the skip instead of silently including or dropping
    // them, so "signed: N" is never read as "everything".
    __block NSUInteger skipped = 0;
    for (LCUpdaterTweakItem *item in items) {
        if (item.isFolder || item.isFramework || !item.isEnabled) {
            continue;
        }
        if (![item.displayName.lowercaseString hasSuffix:@".dylib"]) {
            continue;
        }
        if (item.isTweakLoader || item.isSelfPlugin ||
            LCTweakNameIsLoaderOrSelf(item.displayName) ||
            [self isSelfPluginRelativePath:item.relativePath]) {
            skipped++;
            continue;
        }
        [candidates addObject:item];
        [claimPaths addObject:item.relativePath];
    }
    if (candidates.count == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(YES, skipped
                    ? LCLocalizedFormat(
                          @"Tweaks signed: %lu · skipped: %lu",
                          (unsigned long)0, (unsigned long)skipped)
                    : LCLocalized(@"There are no tweaks in this folder that need signing."));
            }
        });
        return;
    }
    // Claim first, validate inside: a file swapped between
    // validation and signing must not be signed in its place.
    if (![self claimOperationKeys:claimPaths]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(NO, LCLocalized(@"Another operation is in progress. Please try again later."));
            }
        });
        return;
    }
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in candidates) {
        NSString *fullPath = [self validatedFullPathForItem:item];
        if (fullPath) {
            [urls addObject:[NSURL fileURLWithPath:fullPath]];
        } else {
            // Swapped/stale since the scan: surface it in the
            // skipped count, never sign a substitute quietly.
            skipped++;
        }
    }
    if (urls.count == 0) {
        [self releaseOperationKeys:claimPaths];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(NO, LCLocalizedFormat(
                    @"Tweaks signed: %lu · skipped: %lu",
                    (unsigned long)0, (unsigned long)skipped));
            }
        });
        return;
    }
    [self signFileURLs:urls completion:^(BOOL success, NSString *message) {
        [self releaseOperationKeys:claimPaths];
        if (completion) {
            completion(success, success
                ? (skipped
                       ? LCLocalizedFormat(
                             @"Tweaks signed: %lu · skipped: %lu",
                             (unsigned long)urls.count,
                             (unsigned long)skipped)
                       : LCLocalizedFormat(@"Tweaks signed: %lu",
                                           (unsigned long)urls.count))
                : message);
        }
    }];
}

// ---------------------------------------------------------------------------
// Update checks
// ---------------------------------------------------------------------------

/// Pulls a displayable version out of a download file name, e.g.
/// "Foo_1.5.0.dylib" -> "1.5.0" or "Bar-2.3.1.deb" -> "2.3.1". Direct
/// sources have no Release metadata, so the file name is the only version
/// signal (1.5.16, Livebox idea). Returns nil when the name carries no
/// dotted version.
static NSString *LCUpdaterVersionFromFileName(NSString *fileName) {
    if (!fileName.length) {
        return nil;
    }
    static NSRegularExpression *regex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regex = [NSRegularExpression regularExpressionWithPattern:@"(\\d+(?:\\.\\d+){1,2})" options:0 error:nil];
    });
    NSTextCheckingResult *match = [regex firstMatchInString:fileName options:0 range:NSMakeRange(0, fileName.length)];
    if (!match || match.numberOfRanges < 2) {
        return nil;
    }
    return [fileName substringWithRange:[match rangeAtIndex:1]];
}

/// Strict Content-Length parse: the whole trimmed value must be
/// a non-negative integer. longLongValue accepted "123abc" and
/// "-5", which then compared equal to a stored baseline built
/// from the same malformed value. nil = unusable header.
static NSNumber *LCTweakContentLength(NSString *value) {
    NSString *trimmed = [value
        stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!trimmed.length) {
        return nil;
    }
    NSScanner *scanner = [NSScanner scannerWithString:trimmed];
    long long length = 0;
    if (![scanner scanLongLong:&length] || !scanner.atEnd ||
        length < 0) {
        return nil;
    }
    return @(length);
}

/// Header lookup that does not depend on the server's casing of the field
/// name (allHeaderFields preserves whatever the server sent).
- (nullable NSString *)headerValue:(NSString *)name fromResponse:(NSHTTPURLResponse *)response {
    for (NSString *key in response.allHeaderFields) {
        if ([key caseInsensitiveCompare:name] == NSOrderedSame) {
            id value = response.allHeaderFields[key];
            return [value isKindOfClass:[NSString class]] ? value : nil;
        }
    }
    return nil;
}

/// YES only when the source has a stored baseline AND every header the
/// server actually sent matches it. A response with none of ETag /
/// Last-Modified / Content-Length, or a source with no baseline, can never
/// prove the file is unchanged — the caller must download.
- (BOOL)headBaselineMatchesSource:(LCUpdaterTweakSource *)source response:(NSHTTPURLResponse *)response {
    BOOL sawETag = NO;
    BOOL sawModified = NO;
    BOOL sawLength = NO;
    NSString *etag = [self headerValue:@"ETag" fromResponse:response];
    if (etag.length) {
        sawETag = YES;
        if (!source.headETag.length || ![etag isEqualToString:source.headETag]) {
            return NO;
        }
    }
    NSString *modified = [self headerValue:@"Last-Modified" fromResponse:response];
    if (modified.length) {
        sawModified = YES;
        if (!source.headLastModified.length || ![modified isEqualToString:source.headLastModified]) {
            return NO;
        }
    }
    NSNumber *length = LCTweakContentLength(
        [self headerValue:@"Content-Length" fromResponse:response]);
    if (length) {
        sawLength = YES;
        if (!source.headContentLength ||
            source.headContentLength.longLongValue != length.longLongValue) {
            return NO;
        }
    }
    // Content-Length alone (or Last-Modified alone, second
    // granularity) cannot prove unchanged: a same-size rebuild
    // would read as no update forever. Require ETag, or both
    // Last-Modified and Content-Length matching.
    return sawETag || (sawModified && sawLength);
}

/// A binding made without installing (manual bind, Search
/// GitHub, orphan transfer of such a binding) records the
/// payload SHA but no installedVersion. When a check then
/// proves the installed bytes ARE the latest release (SHA
/// match), the latest version is the installed version:
/// backfill it, or Manage reads "Up to Date" up top and
/// "Unknown Version" below forever. Same identity guard as
/// the HEAD baseline: never resurrect/overwrite a rebind.
- (void)backfillInstalledVersion:(NSString *)version
                       forSource:(LCUpdaterTweakSource *)source
                    relativePath:(NSString *)relativePath {
    if (!version.length || !source || !relativePath.length ||
        source.installedVersion.length) {
        return;
    }
    [[self sharedStateLock] lock];
    LCUpdaterTweakSource *current =
        [self sourceForRelativePath:relativePath];
    NSString *root = [self tweaksRootPath];
    if (current && !current.installedVersion.length &&
        [current hasSameIdentityAsSource:source] &&
        root.length &&
        LCTweakRelativePathIsSafe(relativePath) &&
        LCTweakPathHasNoSymlinkComponents(root, relativePath)) {
        current.installedVersion = version;
        [self saveSource:current forRelativePath:relativePath
          fillMissingSHA:NO requireExistingFile:NO
          allowSecondaryInstance:YES];
        LCUpdaterLog(@"Backfilled installed version %@ for %@",
                     version, relativePath);
    }
    [[self sharedStateLock] unlock];
}

/// Records whatever the server sent (missing fields keep their old value)
/// and persists the source, so the next HEAD has something to compare
/// against. Called after a successful check that produced a result.
- (void)updateHeadBaselineForSource:(LCUpdaterTweakSource *)source
                       fromResponse:(nullable NSHTTPURLResponse *)response
                       relativePath:(NSString *)relativePath {
    if (!source || !response || !relativePath.length) {
        return;
    }
    // The check ran unclaimed: the tweak may have been
    // renamed (registry migrated to the new path) or replaced
    // by a different tweak under the old name while the
    // download was in flight. Writing the baseline then
    // resurrects a ghost binding at the old path. Only record
    // it when the same source is still bound there and the
    // file still exists under the root. The identity check
    // and the save hold sharedStateLock together: checking
    // first and saving after let a rebind land in between
    // and be overwritten by this baseline.
    [[self sharedStateLock] lock];
    LCUpdaterTweakSource *current =
        [self sourceForRelativePath:relativePath];
    NSString *root = [self tweaksRootPath];
    if (!current ||
        ![current hasSameIdentityAsSource:source] ||
        !root.length ||
        !LCTweakRelativePathIsSafe(relativePath) ||
        !LCTweakPathHasNoSymlinkComponents(root, relativePath)) {
        [[self sharedStateLock] unlock];
        return;
    }
    // Apply to the currently bound source, not the check's
    // snapshot: an install that landed meanwhile updated the
    // installed version/SHA, and saving the snapshot would
    // roll that back.
    NSString *etag = [self headerValue:@"ETag" fromResponse:response];
    if (etag.length) {
        current.headETag = etag;
    }
    NSString *modified = [self headerValue:@"Last-Modified" fromResponse:response];
    if (modified.length) {
        current.headLastModified = modified;
    }
    NSNumber *length = LCTweakContentLength(
        [self headerValue:@"Content-Length" fromResponse:response]);
    if (length) {
        current.headContentLength = length;
    }
    // fillMissingSHA:NO: baseline-only record, and no file
    // read/hash while holding sharedStateLock.
    [self saveSource:current forRelativePath:relativePath
      fillMissingSHA:NO requireExistingFile:NO
      allowSecondaryInstance:YES];
    [[self sharedStateLock] unlock];
}

/// 1.5.16 (Livebox idea): ask the server for headers first. When the
/// ETag / Last-Modified / Content-Length all match the baseline stored
/// from the last check, the file has not changed: report "no update"
/// without downloading it. Any HEAD failure, missing metadata, or mismatch
/// runs `download` instead — a HEAD problem must never be reported as
/// "no update".
- (void)checkDirectOrDebByHead:(LCUpdaterTweakItem *)item
                        source:(LCUpdaterTweakSource *)source
                           url:(NSURL *)url
                      download:(void (^)(NSHTTPURLResponse * _Nullable headResponse))download
                          done:(void (^)(LCUpdaterTweakUpdateInfo * _Nullable, NSError * _Nullable))done {
    __weak typeof(self) weakSelf = self;
    [[LCUpdaterSelfUpdate sharedUpdater] headRequestForURL:url completion:^(NSHTTPURLResponse *response, NSError *error) {
        LCUpdaterTweakManager *strongSelf = weakSelf;
        if (!strongSelf) {
            return;
        }
        if (!error && response.statusCode < 400 &&
            // The installed SHA must be known: with an unknown installed
            // file the remote being unchanged does not prove the installed
            // file matches it, so fall through to the download (which
            // reports "available" for an unknown install, as before).
            source.installedSHA256.length > 0 &&
            [strongSelf headBaselineMatchesSource:source response:response]) {
            // Unchanged since the last check: no download, no update.
            LCUpdaterLog(@"HEAD unchanged, skipped download: %@", LCUpdaterDiagnosticSourceOrigin(url));
            LCUpdaterTweakUpdateInfo *result = [[LCUpdaterTweakUpdateInfo alloc] init];
            result.available = NO;
            result.version = LCUpdaterVersionFromFileName(url.lastPathComponent);
            // Baseline was recorded on a SHA-equal check, so
            // unchanged + filename version = installed version.
            [strongSelf backfillInstalledVersion:result.version
                                       forSource:source
                                    relativePath:item.relativePath];
            result.sha256 = source.installedSHA256;
            result.size = source.headContentLength;
            result.downloadURL = url;
            done(result, nil);
            return;
        }
        if (download) {
            download(response);
        }
    }];
}

- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item
                completion:(void (^)(LCUpdaterTweakUpdateInfo *, NSError *))completion {
    [self checkUpdateForItem:item preserveCachedResultOnFailure:NO completion:completion];
}

/// A failed recheck (offline, rate limit, 5xx) must not
/// erase a previously confirmed update — background or
/// manual: the cached result is fingerprint-checked at
/// install and pruned when its source changes, so keeping
/// it cannot install a stale payload, while discarding it
/// on a transient failure dropped the badge and deleted
/// the extraction. preserveCachedResultOnFailure is kept
/// for call-site compatibility; failure always preserves.
- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item
    preserveCachedResultOnFailure:(BOOL)preserve
                completion:(void (^)(LCUpdaterTweakUpdateInfo *, NSError *))completion {
    // Stamp every result with the source it was checked against, so an
    // install can refuse a result that predates a source change.
    __block LCUpdaterTweakSource *source = nil;
    void (^done)(LCUpdaterTweakUpdateInfo *, NSError *) = ^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
        if (info) {
            info.sourceFingerprint = [LCUpdaterTweakManager fingerprintForSource:source];
        }
        (void)preserve;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(info, error);
            }
        });
    };
    if (!item || item.isFolder) {
        done(nil, LCTweakError(LCLocalized(@"Unknown Error")));
        return;
    }
    if (item.isTweakLoader) {
        done(nil, LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and is not checked for updates.")));
        return;
    }
    if (item.isFramework) {
        done(nil, LCTweakError(LCLocalized(@"Frameworks do not support update checks yet.")));
        return;
    }
    source = [self sourceForRelativePath:item.relativePath];
    if (!source) {
        done(nil, LCTweakError(LCLocalized(@"No update source is set for this tweak.")));
        return;
    }
    if (item.isSelfPlugin) {
        // #34: share the self-update check (beta channel, cached
        // offer, rate-limit backoff) instead of a parallel tweak
        // check against the same repo.
        [[LCUpdaterSelfUpdate sharedUpdater]
            checkForUpdateForced:YES
                      completion:^(LCUpdaterSelfUpdateInfo *info,
                                   NSError *error) {
            if (error) {
                done(nil, error);
                return;
            }
            if (!info) {
                // Throttled inside the attempt floor with no cached
                // offer: the self-update check answers nil/nil
                // (Settings reads that as up to date). Mirror it
                // instead of inventing a fetch error that would
                // flag the official source unavailable.
                LCUpdaterTweakUpdateInfo *result =
                    [[LCUpdaterTweakUpdateInfo alloc] init];
                result.available = NO;
                result.version = LCUpdaterVersion;
                done(result, nil);
                return;
            }
            LCUpdaterTweakUpdateInfo *result = [self selfPluginUpdateInfo];
            if (!result) {
                // The offer was invalidated between check and here
                // (channel switch / failed refresh): report the
                // captured info instead of dropping the answer.
                result = [[LCUpdaterTweakUpdateInfo alloc] init];
                result.available = info.isNewer;
                result.version = info.version;
                result.sha256 = info.assetSHA256;
                result.size = info.size;
                result.downloadURL =
                    info.apiAssetURL ?: info.browserDownloadURL;
                result.notes = info.notes;
                result.releaseInfo = info;
            }
            done(result, nil);
        }];
        return;
    }
    if ([source.kind isEqualToString:@"github"]) {
        NSString *installed = source.installedVersion ?: @"";
        [[LCUpdaterSelfUpdate sharedUpdater] fetchLatestReleaseForRepo:source.repo
                                                             assetName:source.assetName
                                                    preferredAssetName:item.displayName
                                                      installedVersion:installed
                                                            completion:^(LCUpdaterSelfUpdateInfo *info, NSError *error) {
            if (error || !info) {
                done(nil, error ?: LCTweakError(LCLocalized(@"Unable to fetch GitHub Releases.")));
                return;
            }
            LCUpdaterTweakUpdateInfo *result = [[LCUpdaterTweakUpdateInfo alloc] init];
            result.available = info.isNewer;
            // 1.5.11: one repo can hold several tweaks under one tag. If
            // the tag is newer but this asset's bytes are unchanged
            // (GitHub's digest matches the recorded payload SHA), there is
            // nothing to install for this tweak.
            BOOL shaMatched = info.assetSHA256.length && source.installedSHA256.length &&
                [info.assetSHA256 caseInsensitiveCompare:source.installedSHA256] == NSOrderedSame;
            if (result.available && shaMatched) {
                result.available = NO;
            }
            if (shaMatched && !result.available) {
                // Installed bytes are this release: its version
                // is the installed version (backfill + known).
                [self backfillInstalledVersion:info.version
                                     forSource:source
                                  relativePath:item.relativePath];
            }
            result.unknownInstalled = installed.length == 0 &&
                !(shaMatched && !result.available && info.version.length);
            result.version = info.version;
            result.size = info.size;
            result.downloadURL = info.apiAssetURL ?: info.browserDownloadURL;
            result.notes = info.notes;
            result.releaseInfo = info;
            done(result, nil);
        }];
        return;
    }
    if ([source.kind isEqualToString:@"direct"] || [source.kind isEqualToString:@"deb"]) {
        NSURL *url = LCSafeURL(source.urlString, nil);
        if (!LCTweakURLIsWeb(url)) {
            done(nil, LCTweakError(LCLocalized(@"That is not a valid URL.")));
            return;
        }
        if (LCTweakURLIsPublicHTTP(url)) {
            done(nil, LCTweakError(LCTweakPublicHTTPMessage()));
            return;
        }
        if (LCTweakURLIsLocalHTTP(url)) {
            LCTweakLogLocalHTTP(url, @"update check");
        }
        // 1.5.16: HEAD first — when the server's ETag / Last-Modified /
        // Content-Length still match the stored baseline, the file has not
        // changed and the full download below is skipped. The download
        // only runs when the HEAD says the file may have changed, or when
        // the server gives no usable HEAD metadata at all.
        void (^download)(NSHTTPURLResponse *) = ^(NSHTTPURLResponse *headResponse) {
            [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:url accept:@"*/*" completion:^(NSData *data, NSInteger status, NSError *error) {
            if (error || status >= 400 || !data.length) {
                done(nil, error ?: LCTweakError(LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status)));
                return;
            }
            if ([source.kind isEqualToString:@"direct"]) {
                if (!LCUpdaterDataIsMachODylib(data)) {
                    done(nil, LCTweakError(LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer.")));
                    return;
                }
                NSString *sha = LCSHA256HexOfData(data);
                LCUpdaterTweakUpdateInfo *result = [[LCUpdaterTweakUpdateInfo alloc] init];
                result.unknownInstalled = source.installedSHA256.length == 0;
                result.available = result.unknownInstalled ||
                    [sha caseInsensitiveCompare:source.installedSHA256] != NSOrderedSame;
                result.sha256 = sha;
                result.size = @(data.length);
                result.downloadURL = url;
                result.downloadedData = result.available ? data : nil;
                result.version = LCUpdaterVersionFromFileName(url.lastPathComponent);
                // 1.5.16 review: only record the HEAD baseline when there
                // is NO update pending. Recording it while an update is
                // available would make the next HEAD check report
                // "unchanged" and hide the pending update until the
                // remote changes again.
                if (!result.available) {
                    [self backfillInstalledVersion:result.version forSource:source relativePath:item.relativePath];
                    [self updateHeadBaselineForSource:source fromResponse:headResponse relativePath:item.relativePath];
                }
                done(result, nil);
                return;
            }
            // deb: extract and compare the dylib matching the installed file.
            NSError *debError = nil;
            NSArray<NSString *> *extracted = LCUpdaterDebExtractDylibs(data, &debError);
            if (!extracted) {
                done(nil, debError ?: LCTweakError(LCLocalized(@"Could not extract the .deb file.")));
                return;
            }
            NSString *match = LCTweakMatchedDebDylibPath(
                extracted, item.displayName);
            if (!match) {
                NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(nil, LCTweakError(LCLocalized(@"This .deb contains no .dylib with the same name as the installed file.")));
                return;
            }
            NSData *dylibData = LCTweakReadFileCapped(match,
                kLCTweakMaxExtractedBytes, NO, NO);
            if (!dylibData.length || !LCUpdaterDataIsMachODylib(dylibData)) {
                NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(nil, LCTweakError(LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")));
                return;
            }
            NSString *sha = LCSHA256HexOfData(dylibData);
            LCUpdaterTweakUpdateInfo *result = [[LCUpdaterTweakUpdateInfo alloc] init];
            result.unknownInstalled = source.installedSHA256.length == 0;
            result.available = result.unknownInstalled ||
                    [sha caseInsensitiveCompare:source.installedSHA256] != NSOrderedSame;
            result.sha256 = sha;
            result.size = @(dylibData.length);
            result.downloadURL = url;
            result.downloadedData = result.available ? data : nil;
            // Only the confirmed item's dylib: other members of
            // a multi-dylib .deb are not part of this update.
            result.extractedDylibPaths = @[match];
            NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
            if (result.available) {
                // Kept until the install runs (which removes it) or the
                // cached result is replaced/discarded by the UI.
                result.extractionTempDir = tempDir;
            } else {
                // Nothing to install from this extraction: delete it now
                // instead of leaking one temp dir per unchanged check.
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                result.extractedDylibPaths = nil;
            }
            result.version = LCUpdaterVersionFromFileName(url.lastPathComponent);
            // 1.5.16 review: same as the direct branch above — do not
            // record the baseline while an update is still pending, or
            // the next HEAD check would hide it.
            if (!result.available) {
                [self backfillInstalledVersion:result.version forSource:source relativePath:item.relativePath];
                [self updateHeadBaselineForSource:source fromResponse:headResponse relativePath:item.relativePath];
            }
            done(result, nil);
            }];
        };
        [self checkDirectOrDebByHead:item source:source url:url download:download done:done];
        return;
    }
    done(nil, LCTweakError(LCLocalized(@"Unknown update source type.")));
}

- (void)checkAllUpdatesForItems:(NSArray<LCUpdaterTweakItem *> *)items
                     completion:(void (^)(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *,
                                          NSDictionary<NSString *, NSError *> *))completion {
    [self checkAllUpdatesForItems:items
        preserveCachedResultsOnFailure:NO
                           completion:completion];
}

- (void)checkAllUpdatesForItems:(NSArray<LCUpdaterTweakItem *> *)items
    preserveCachedResultsOnFailure:(BOOL)preserve
                     completion:(void (^)(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *,
                                          NSDictionary<NSString *, NSError *> *))completion {
    NSMutableArray<LCUpdaterTweakItem *> *pending = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in items) {
        if (item.isFolder || item.isFramework || item.isTweakLoader) {
            continue;
        }
        if (![self sourceForRelativePath:item.relativePath]) {
            continue;
        }
        [pending addObject:item];
    }
    NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSError *> *errors = [NSMutableDictionary dictionary];
    if (!pending.count) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(results, errors);
            }
        });
        return;
    }
    // Bounded concurrency: every check can download a full
    // payload (direct/.deb), so firing all of them at once
    // multiplied memory and network pressure by the tweak
    // count. Four in flight, refilled as each completes.
    __block NSUInteger nextIndex = 0;
    __block NSUInteger inFlight = 0;
    __block void (^pump)(void) = nil;
    pump = ^{
        // Retain this block for the whole call: at finish the
        // self-reference below is the only other retain, and
        // clearing it mid-execution would free the block (and
        // its captures) under its own feet.
        void (^keepAlive)(void) = pump;
        NSMutableArray<LCUpdaterTweakItem *> *starting =
            [NSMutableArray array];
        BOOL finished = NO;
        @synchronized (results) {
            while (inFlight < 4 && nextIndex < pending.count) {
                [starting addObject:pending[nextIndex++]];
                inFlight++;
            }
            finished = nextIndex >= pending.count && inFlight == 0;
        }
        for (LCUpdaterTweakItem *item in starting) {
            [self checkUpdateForItem:item
                preserveCachedResultOnFailure:preserve
                completion:^(LCUpdaterTweakUpdateInfo *info,
                             NSError *error) {
                @synchronized (results) {
                    if (info) {
                        results[item.relativePath] = info;
                    } else if (error) {
                        errors[item.relativePath] = error;
                    }
                    inFlight--;
                }
                pump();
            }];
        }
        if (finished) {
            pump = nil; // break the block's self-reference
            NSDictionary *finalResults = [results copy];
            NSDictionary *finalErrors = [errors copy];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) {
                    completion(finalResults, finalErrors);
                }
            });
        }
        // Last use at scope end: ARC must keep the block
        // alive until here (see keepAlive above).
        (void)keepAlive;
    };
    pump();
}

/// LCAppUpdater's own path relative to the Tweaks root, or nil when the
/// loaded dylib is not under it. The badge excludes it: the self-update
/// check already counts the plugin itself (1.5.21, Issue #26).
- (nullable NSString *)ownRelativePath {
    NSString *root = [self tweaksRootPath];
    NSString *own = [LCUpdaterSelfUpdate sharedUpdater].installedDylibPath;
    if (!root.length || !own.length) {
        return nil;
    }
    NSString *prefix = [root stringByAppendingString:@"/"];
    if (![own hasPrefix:prefix]) {
        return nil;
    }
    NSString *relative = [own substringFromIndex:prefix.length];
    return relative.length ? relative : nil;
}

/// Cached results reduced to badge-policy entries (counting and
/// stale-pruning decisions live in LCUpdaterBadgePolicy, tested).
- (NSArray<LCUpdaterBadgePolicyEntry *> *)badgePolicyEntries {
    return [self badgePolicyEntriesForResults:[self sharedUpdateResultsSnapshot]];
}

- (NSArray<LCUpdaterBadgePolicyEntry *> *)badgePolicyEntriesForResults:
    (NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *)results {
    NSMutableSet<NSString *> *enabled = nil;
    NSMutableSet<NSString *> *disabled = nil;
    [self scanEnabledPaths:&enabled disabledPaths:&disabled];
    NSMutableArray<LCUpdaterBadgePolicyEntry *> *entries = [NSMutableArray array];
    for (NSString *key in results) {
        LCUpdaterTweakUpdateInfo *info = results[key];
        LCUpdaterBadgePolicyEntry *entry = [[LCUpdaterBadgePolicyEntry alloc] init];
        entry.relativePath = key;
        entry.available = info.available;
        entry.disabled = [self pathIsDisabled:key
                                 enabledPaths:enabled
                                disabledPaths:disabled];
        entry.resultFingerprint = info.sourceFingerprint ?: @"";
        LCUpdaterTweakSource *current = [self sourceForRelativePath:key];
        entry.currentFingerprint = current
            ? [LCUpdaterTweakManager fingerprintForSource:current] : nil;
        [entries addObject:entry];
    }
    return entries;
}

- (void)pruneStaleUpdateResults {
    NSArray<NSString *> *staleKeys =
        LCUpdaterBadgeStaleKeys([self badgePolicyEntries]);
    for (NSString *key in staleKeys) {
        [self discardCachedUpdateResultsForRelativePath:key notify:NO];
    }
    if (LCUpdaterBadgeShouldNotifyAfterPrune(staleKeys)) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:LCUpdaterTweakUpdatesDidChangeNotification object:nil];
    }
}

- (NSUInteger)availableTweakUpdateCount {
    // Cached 3s + generation: badge recomputed on every
    // snapshot publish (partial every 2s) with a full
    // prune+scan each time. Store/discard bump generation;
    // enable/disable/delete flows discard results, so they
    // invalidate too. TTL bounds any missed path.
    // Cache fields under the shared lock, and only cache
    // a count computed against the generation captured
    // before computing: a store/discard landing mid-scan
    // bumped the generation, and stamping the stale
    // count with the new generation served it as fresh.
    [[self sharedStateLock] lock];
    NSUInteger generation = _badgeCacheGeneration;
    BOOL fresh = _badgeCachedGeneration == generation &&
        LCTweakDateIsFresh(_badgeCachedAt, 3.0);
    NSUInteger cached = _badgeCachedCount;
    [[self sharedStateLock] unlock];
    if (fresh) {
        return cached;
    }
    NSUInteger count =
        [self availableTweakUpdateIdentifiers].count;
    [[self sharedStateLock] lock];
    if (_badgeCacheGeneration == generation) {
        _badgeCachedCount = count;
        _badgeCachedGeneration = generation;
        _badgeCachedAt = [NSDate date];
    }
    [[self sharedStateLock] unlock];
    return count;
}

- (NSArray<NSString *> *)availableTweakUpdateIdentifiers {
    return [self availableTweakUpdateIdentifiersPruningStale:YES];
}

/// pruningStale NO for callers that just pruned (check-all
/// completion): prune + identifiers each scan enabled paths
/// and re-derive badge entries, so the pair cost 2-3 full
/// scans in one main-queue turn.
- (NSArray<NSString *> *)availableTweakUpdateIdentifiersPruningStale:
    (BOOL)pruningStale {
    [self restorePersistedTweakCheckResultIfNeeded];
    if (pruningStale) {
        [self pruneStaleUpdateResults];
    }
    NSString *own = [self ownRelativePath];
    NSMutableSet<NSString *> *enabled = nil;
    NSMutableSet<NSString *> *disabled = nil;
    [self scanEnabledPaths:&enabled disabledPaths:&disabled];
    NSMutableArray<NSString *> *identifiers = [NSMutableArray array];
    NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results =
        [self sharedUpdateResultsSnapshot];
    for (NSString *key in results) {
        LCUpdaterTweakUpdateInfo *info = results[key];
        // Same self-exclusion as the badge count (own path, its
        // .disabled form, or the unresolved top-level plugin name):
        // the plugin update is announced separately, never also as
        // a tweak update. Disabled tweaks are excluded too.
        LCUpdaterTweakSource *boundSource =
            [self sourceForRelativePath:key];
        BOOL followed = boundSource.followed;
        // Follow means "always alert": a followed tweak
        // counts even while disabled (background check
        // includes it too), but never after deletion.
        NSString *baseKey = LCTweakNameKey(
            LCUpdaterTweakPathByStrippingDisabled(key));
        BOOL exists = [enabled containsObject:baseKey] ||
            [disabled containsObject:baseKey];
        if (!info.available || LCUpdaterBadgeKeyIsSelfPlugin(key, own) ||
            // Moved self in an ordinary folder: the badge
            // policy only knows load-location shapes + the
            // running copy's path, so a manual check result
            // for the moved copy double-counted with the
            // self-update count.
            [self isSelfPluginRelativePath:key] ||
            !boundSource || !exists ||
            (boundSource.ignored && !followed) ||
            (!followed &&
             [self pathIsDisabled:key enabledPaths:enabled
                         disabledPaths:disabled])) {
            continue;
        }
        NSString *version = info.version ?:
            info.releaseInfo.version ?: @"";
        NSString *sha = info.sha256.length ? info.sha256
            : info.releaseInfo.assetSHA256;
        NSString *identifier =
            LCUpdaterTweakUpdateIdentifier(key, version, sha);
        if (![identifiers containsObject:identifier]) {
            [identifiers addObject:identifier];
        }
    }
    // Restored identifiers from the last successful check stand in
    // until a real check this launch replaces them; a tweak
    // disabled (or the plugin itself) since then drops out.
    for (NSString *identifier in _restoredTweakUpdateIdentifiers ?: @[]) {
        // m8: the identifier percent-escapes '|' in the
        // path; splitting on '|' without unescaping
        // truncated paths that contain one.
        NSString *path =
            LCUpdaterTweakUpdateIdentifierPath(identifier) ?: @"";
        // Identifiers strip ".disabled": the binding may
        // live under the disabled spelling.
        LCUpdaterTweakSource *restoredSource =
            [self sourceForRelativePath:path] ?:
            [self sourceForRelativePath:
                      [path stringByAppendingString:@".disabled"]];
        NSString *restoredBase = LCTweakNameKey(
            LCUpdaterTweakPathByStrippingDisabled(path));
        BOOL restoredExists =
            [enabled containsObject:restoredBase] ||
            [disabled containsObject:restoredBase];
        if (LCUpdaterBadgeKeyIsSelfPlugin(path, own) ||
            [self isSelfPluginRelativePath:path] ||
            [self isSelfPluginRelativePath:
                [path stringByAppendingString:@".disabled"]] ||
            !restoredSource || !restoredExists ||
            (restoredSource.ignored && !restoredSource.followed) ||
            (!restoredSource.followed &&
             [self pathIsDisabled:path enabledPaths:enabled
                         disabledPaths:disabled])) {
            // Disabled, deleted, or source removed since the
            // persisted check: not a live update anymore.
            continue;
        }
        if (![identifiers containsObject:identifier]) {
            [identifiers addObject:identifier];
        }
    }
    return identifiers;
}

- (BOOL)backgroundUpdateCheckRunning {
    return _backgroundTweakCheckRunning;
}

- (BOOL)backgroundUpdateCheckCompleted {
    [self restorePersistedTweakCheckResultIfNeeded];
    return _backgroundTweakCheckSucceeded;
}

- (void)checkAllTweakUpdatesInBackgroundIfNeeded {
    [self checkAllTweakUpdatesInBackgroundForced:NO];
}
- (void)checkAllTweakUpdatesInBackgroundForced {
    [self checkAllTweakUpdatesInBackgroundForced:YES];
}
- (void)checkAllTweakUpdatesInBackgroundForced:(BOOL)force {
    if (_backgroundTweakCheckRunning) {
        return;
    }
    // Automatic checks obey the Settings auto-check interval
    // (persisted across launches; manual = never). A skip is not a
    // successful check: the leg counts as completed only when a
    // persisted result was restored, otherwise an empty set would
    // false-clear the notification dedupe fingerprint.
    if (!force && !LCUpdaterAutoCheckDueForLeg(LCUpdaterAutoCheckLegTweaks)) {
        [self restorePersistedTweakCheckResultIfNeeded];
        return;
    }
    // Entry scan off-main: root+folder scan + source lookup
    // per item ran on the caller's (main) thread.
    _backgroundTweakCheckRunning = YES;
    __weak typeof(self) entryWeakSelf = self;
    dispatch_async(
        dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        LCUpdaterTweakManager *self = entryWeakSelf;
        if (!self) {
            return;
        }
        NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
        for (LCUpdaterTweakItem *item in [self scanRootItems]) {
            if (item.isFolder) {
                [all addObjectsFromArray:[self scanFolderItems:item.relativePath]];
            } else {
                [all addObject:item];
            }
        }
        // Disabled tweaks are not checked in the background
        // unless followed: Follow promises "always alert",
        // and the badge counts a followed disabled tweak,
        // so skipping it here left that promise unkept
        // (stale result counted, fresh updates never seen).
        NSMutableArray<LCUpdaterTweakItem *> *checkable = [NSMutableArray array];
        for (LCUpdaterTweakItem *item in all) {
            LCUpdaterTweakSource *source =
                [self sourceForRelativePath:item.relativePath];
            if ((item.isEnabled || source.followed) &&
                !item.isFramework && !item.isTweakLoader &&
                !item.isSelfPlugin && source) {
                [checkable addObject:item];
            }
        }
        if (checkable.count == 0) {
            // Nothing checkable is an authoritative empty, not a
            // failure. Do not burn the throttle window either: a source
            // may be bound a minute later.
            _backgroundTweakCheckSucceeded = YES;
            _restoredTweakUpdateIdentifiers = nil;
            _restoredTweakCheckResultLoaded = YES;
            [self persistTweakCheckResultSucceeded:YES identifiers:@[]];
            _backgroundTweakCheckRunning = NO;
            return;
        }
        _backgroundTweakCheckRunning = YES;
        LCUpdaterAutoCheckMarkChecked(LCUpdaterAutoCheckLegTweaks);
        __weak typeof(self) weakSelf = self;
        [self checkAllUpdatesForItems:checkable preserveCachedResultsOnFailure:YES completion:^(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results, NSDictionary<NSString *, NSError *> *errors) {
            LCUpdaterTweakManager *manager = weakSelf;
            if (!manager) {
                return;
            }
            manager->_backgroundTweakCheckRunning = NO;
            // Succeeded means every checkable tweak answered; any error
            // makes the resulting set partial, never authoritative.
            manager->_backgroundTweakCheckSucceeded = errors.count == 0;
            manager->_restoredTweakUpdateIdentifiers = nil;
            manager->_restoredTweakCheckResultLoaded = YES;
            if (errors.count && !results.count) {
                // Every checkable tweak failed (offline, rate limit):
                // backdate the attempt stamp so the next automatic
                // attempt is one retry delay later, not a full interval.
                LCUpdaterAutoCheckMarkFailed(LCUpdaterAutoCheckLegTweaks);
            }
            // The tweak may have been deleted, renamed, or re-sourced
            // while the check ran; storing its result would leave a
            // ghost badge count with no row to act on. The store/drop
            // decision is policy (tested); this only applies it.
            NSArray<NSString *> *storeKeys = LCUpdaterBadgeMergeStoreKeys(
                [manager badgePolicyEntriesForResults:results]);
            [manager storeUpdateResults:results forKeys:storeKeys];
            // Sources deleted/renamed/re-identified since their result was
            // cached must not keep contributing to the badge.
            [manager pruneStaleUpdateResults];
            NSArray<NSString *> *identifiers =
                [manager availableTweakUpdateIdentifiersPruningStale:NO];
            [manager persistTweakCheckResultSucceeded:
                         manager->_backgroundTweakCheckSucceeded
                identifiers:identifiers];
            LCUpdaterLog(@"Background tweak update check: %lu available",
                         (unsigned long)identifiers.count);
            LCUpdaterEvaluateUpdateNotification();
        }];
        });
}

// ---------------------------------------------------------------------------
// Multi-dylib install journal
// ---------------------------------------------------------------------------
// A .deb can install several dylibs one by one; a failure
// halfway used to leave the earlier ones installed and
// recorded, with no way back. Before a multi install, every
// destination is snapshotted to a journal (existing bytes
// copied aside, absent destinations marked). Registry
// recording is deferred until all members land; on any
// failure the journal restores the exact original bytes
// (already patched/signed, so no re-sign is needed) and
// removes files the install created.
//
// The journal is persistent (sibling of the Tweaks root,
// like the backups root), not NSTemporaryDirectory: a crash
// or kill mid-install used to lose it, leaving a partial
// install with no rollback. The manifest (destination ->
// snapshot mapping) is written and fsynced before the first
// destination is touched; the next launch's first scan
// rolls any uncommitted journal back. A committed marker is
// written before the journal is discarded on success, so a
// crash during discard does not roll a finished install
// back. A journal with no manifest crashed during the
// snapshot phase, before anything was installed, and is
// simply removed.

static void LCTweakFsyncPath(NSString *path) {
    int fd = open(path.fileSystemRepresentation,
                  O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd >= 0) {
        fsync(fd);
        close(fd);
    }
}

- (nullable NSString *)tweakJournalsRootPath {
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return nil;
    }
    return [[root stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"LCAppUpdaterTweakJournals"];
}

- (nullable NSDictionary *)journalSnapshotForDestinations:
    (NSArray<NSString *> *)destinations {
    NSString *journalsRoot = [self tweakJournalsRootPath];
    if (!journalsRoot.length) {
        return nil;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    struct stat rootStat;
    if (lstat(journalsRoot.fileSystemRepresentation, &rootStat) != 0) {
        if (![fm createDirectoryAtPath:journalsRoot
           withIntermediateDirectories:YES
                            attributes:nil error:nil]) {
            return nil;
        }
    } else if (S_ISLNK(rootStat.st_mode) ||
               !S_ISDIR(rootStat.st_mode)) {
        // A planted symlink/file where journals live would
        // redirect snapshots (and recovery writes) elsewhere.
        return nil;
    }
    NSString *dir = [journalsRoot stringByAppendingPathComponent:
        NSUUID.UUID.UUIDString];
    if (![fm createDirectoryAtPath:dir
       withIntermediateDirectories:NO
                        attributes:nil error:nil]) {
        return nil;
    }
    NSMutableDictionary<NSString *, id> *snapshots =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *relativePaths =
        [NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    NSUInteger index = 0;
    for (NSString *destination in destinations) {
        if (snapshots[destination]) {
            continue;
        }
        NSString *relativePath =
            [self relativePathForDestination:destination];
        if (!relativePath.length ||
            LCTweakNameIsLoaderOrSelf(relativePath) ||
            [self isSelfPluginRelativePath:relativePath]) {
            // The loader/plugin are never journal destinations:
            // a journal naming them could only roll back over
            // LiveContainer's loader or this plugin itself.
            [fm removeItemAtPath:dir error:nil];
            return nil;
        }
        relativePaths[destination] = relativePath;
        struct stat destStat;
        if (lstat(destination.fileSystemRepresentation, &destStat) != 0) {
            if (errno == ENOENT) {
                snapshots[destination] = [NSNull null];
                [entries addObject:@{
                    @"destination": destination,
                    @"relativePath": relativePath,
                    @"snapshot": [NSNull null],
                }];
                continue;
            }
            [fm removeItemAtPath:dir error:nil];
            return nil;
        }
        if (!S_ISREG(destStat.st_mode) ||
            destStat.st_size < 0 ||
            destStat.st_size > kLCTweakMaxExtractedBytes) {
            // Snapshot must be restorable by the capped
            // rollback read; refuse the install up front
            // instead of journaling an unusable snapshot.
            [fm removeItemAtPath:dir error:nil];
            return nil;
        }
        NSString *snapshotName = [NSString stringWithFormat:@"%lu.dylib",
            (unsigned long)index++];
        NSString *snapshot =
            [dir stringByAppendingPathComponent:snapshotName];
        if (![fm copyItemAtPath:destination toPath:snapshot error:nil]) {
            [fm removeItemAtPath:dir error:nil];
            return nil;
        }
        struct stat snapshotStat;
        if (lstat(snapshot.fileSystemRepresentation,
                  &snapshotStat) != 0 ||
            !S_ISREG(snapshotStat.st_mode) ||
            snapshotStat.st_size != destStat.st_size) {
            // A truncated snapshot must fail the install
            // before anything is touched, not restore short
            // bytes on rollback.
            [fm removeItemAtPath:dir error:nil];
            return nil;
        }
        LCTweakFsyncPath(snapshot);
        snapshots[destination] = snapshot;
        [entries addObject:@{
            @"destination": destination,
            @"relativePath": relativePath,
            @"snapshot": snapshotName,
        }];
    }
    NSDictionary *manifest = @{@"version": @1, @"entries": entries};
    NSData *manifestData = [NSJSONSerialization
        dataWithJSONObject:manifest options:0 error:nil];
    NSString *manifestPath =
        [dir stringByAppendingPathComponent:@"manifest.json"];
    if (!manifestData.length ||
        ![manifestData writeToFile:manifestPath
                           options:NSDataWritingAtomic error:nil]) {
        [fm removeItemAtPath:dir error:nil];
        return nil;
    }
    LCTweakFsyncPath(manifestPath);
    LCTweakFsyncPath(dir);
    LCTweakFsyncPath(journalsRoot);
    return @{@"dir": dir, @"snapshots": [snapshots copy],
             @"relativePaths": [relativePaths copy]};
}

/// Identity fingerprint of a journal destination, for the
/// rollback-failure record below. Strings, not numbers:
/// dev/ino do not survive JSON number round-trips intact.
/// nil when the path is absent.
static NSDictionary *LCTweakJournalDestinationIdentity(
        NSString *path) {
    struct stat pathStat;
    if (!path.length ||
        lstat(path.fileSystemRepresentation, &pathStat) != 0) {
        return nil;
    }
    NSString *type = S_ISREG(pathStat.st_mode) ? @"file"
        : S_ISDIR(pathStat.st_mode) ? @"dir"
        : S_ISLNK(pathStat.st_mode) ? @"link" : @"other";
    NSMutableDictionary *identity = [@{
        @"type": type,
        @"dev": [NSString stringWithFormat:@"%llu",
                    (unsigned long long)pathStat.st_dev],
        @"ino": [NSString stringWithFormat:@"%llu",
                    (unsigned long long)pathStat.st_ino],
        @"size": [NSString stringWithFormat:@"%lld",
                     (long long)pathStat.st_size],
        @"mtimeSec": [NSString stringWithFormat:@"%lld",
                         (long long)pathStat.st_mtimespec.tv_sec],
        @"mtimeNsec": [NSString stringWithFormat:@"%ld",
                          (long)pathStat.st_mtimespec.tv_nsec],
    } mutableCopy];
    // Hash only up to the dylib cap: recovery runs on the
    // scanning (main) thread, and inode/size/mtime already
    // identify a larger destination for the gate.
    if (S_ISREG(pathStat.st_mode) &&
        pathStat.st_size >= 0 &&
        pathStat.st_size <= kLCTweakMaxDylibBytes) {
        NSString *sha = LCSHA256HexOfFileAtPath(path);
        if (sha.length) {
            identity[@"sha256"] = sha;
        }
    }
    return [identity copy];
}

/// A failed rollback retries on a later scan in this
/// launch (throttled), not only at next relaunch.
/// Exponential backoff (60s -> 300s -> 900s cap): a
/// permanently corrupt journal record otherwise retried
/// and logged every minute forever. The journal itself
/// is never blind-deleted — without a readable identity
/// record, discarding it is a data decision, not cleanup.
- (void)scheduleJournalRecoveryRetryForDir:(NSString *)dir {
    @synchronized (self) {
        if (!_journalRetryAfterByDir) {
            _journalRetryAfterByDir = [NSMutableDictionary dictionary];
            _journalRetryCountByDir = [NSMutableDictionary dictionary];
            _journalInvalidLoggedDirs = [NSMutableSet set];
        }
        if (dir.length) {
            NSUInteger attempts =
                _journalRetryCountByDir[dir].unsignedIntegerValue + 1;
            _journalRetryCountByDir[dir] = @(attempts);
            NSTimeInterval delay = attempts <= 1 ? 60.0
                : attempts == 2 ? 300.0 : 900.0;
            _journalRetryAfterByDir[dir] =
                [NSDate dateWithTimeIntervalSinceNow:delay];
        }
        _journalRecoveryDone = NO;
    }
}

/// Log a corrupt-journal condition once per launch per
/// journal (suffix distinguishes manifest vs failure
/// record); retries continue on the backoff above.
- (BOOL)journalLogOnceForDir:(NSString *)dir suffix:(NSString *)suffix {
    NSString *key = [dir stringByAppendingString:suffix];
    @synchronized (self) {
        if (!_journalInvalidLoggedDirs) {
            _journalInvalidLoggedDirs = [NSMutableSet set];
        }
        if ([_journalInvalidLoggedDirs containsObject:key]) {
            return NO;
        }
        [_journalInvalidLoggedDirs addObject:key];
        return YES;
    }
}

/// Persists, inside the journal dir, the identity of every
/// destination as this rollback attempt left it. A journal
/// whose rollback (or commit-marker discard) failed stays
/// on disk for a later retry — without this record the
/// retry rolled back blindly over whatever the user had
/// legitimately installed in the meantime. With it, the
/// retry only touches destinations still identical to the
/// failed attempt's leavings (or already restored, or now
/// absent); a changed destination is superseded and left
/// alone. NO when the record could not be written.
- (BOOL)writeRollbackFailedIdentitiesForJournal:(NSDictionary *)journal
                          failedRelativePaths:(NSSet<NSString *> *)failed {
    NSString *dir = journal[@"dir"];
    NSDictionary<NSString *, NSString *> *relativePaths =
        journal[@"relativePaths"];
    NSString *root = [self tweaksRootPath];
    if (!dir.length || !root.length) {
        return NO;
    }
    struct stat dirStat;
    if (lstat(dir.fileSystemRepresentation, &dirStat) != 0 ||
        S_ISLNK(dirStat.st_mode) || !S_ISDIR(dirStat.st_mode)) {
        return NO;
    }
    NSMutableDictionary *entries = [NSMutableDictionary dictionary];
    for (NSString *storedDestination in journal[@"snapshots"]) {
        NSString *relativePath = relativePaths[storedDestination] ?:
            [self relativePathForDestination:storedDestination];
        if (!relativePath.length) {
            continue;
        }
        NSString *destination =
            [root stringByAppendingPathComponent:relativePath];
        NSDictionary *identity =
            LCTweakJournalDestinationIdentity(destination);
        entries[relativePath] = @{
            @"identity": identity ?: [NSNull null],
            @"failed": @([failed containsObject:relativePath]),
        };
    }
    NSData *data = [NSJSONSerialization
        dataWithJSONObject:@{@"version": @1, @"entries": entries}
                   options:0 error:nil];
    NSString *path =
        [dir stringByAppendingPathComponent:@"rollback-failed.json"];
    if (!data.length ||
        ![data writeToFile:path options:NSDataWritingAtomic
                     error:nil]) {
        LCUpdaterLog(@"Install journal %@ rollback-failure "
                     @"identity record could not be written",
                     dir.lastPathComponent);
        return NO;
    }
    LCTweakFsyncPath(path);
    LCTweakFsyncPath(dir);
    return YES;
}

- (BOOL)rollbackJournal:(NSDictionary *)journal {
    // B1: stamp the attempt BEFORE touching any destination.
    // A failed attempt is gated on the identity record it
    // writes afterwards; if that write itself fails (disk
    // full, permission flap), the next recovery cannot tell
    // "first attempt" from "retry with no record" and used
    // to roll back blind over a legitimate reinstall. The
    // marker makes the distinction durable: marker present
    // but no identity record = never auto-roll-back. If the
    // marker cannot even be created, do not start.
    NSString *journalDir = journal[@"dir"];
    if (journalDir.length && !journal[@"failedIdentities"]) {
        NSString *marker = [journalDir
            stringByAppendingPathComponent:@"rollback-attempted"];
        struct stat dirStat;
        int markerFd = -1;
        if (lstat(journalDir.fileSystemRepresentation, &dirStat) == 0 &&
            S_ISDIR(dirStat.st_mode) && !S_ISLNK(dirStat.st_mode)) {
            markerFd = open(marker.fileSystemRepresentation,
                            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW |
                                O_CLOEXEC,
                            0644);
        }
        int markerError = errno;
        if (markerFd < 0) {
            if ([self journalLogOnceForDir:journalDir
                                    suffix:@"#attempted"]) {
                LCUpdaterLog(@"Install journal %@ rollback %@; "
                             @"not rolling back blind",
                             journalDir.lastPathComponent,
                             markerError == EEXIST
                                 ? @"was already attempted without "
                                   @"an identity record"
                                 : @"attempt marker could not be "
                                   @"written");
            }
            [self scheduleJournalRecoveryRetryForDir:journalDir];
            return NO;
        }
        fsync(markerFd);
        close(markerFd);
        LCTweakFsyncPath(journalDir);
    }
    NSDictionary<NSString *, id> *snapshots = journal[@"snapshots"];
    NSDictionary<NSString *, NSString *> *relativePaths =
        journal[@"relativePaths"];
    NSDictionary *failedIdentities = journal[@"failedIdentities"];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = [self tweaksRootPath];
    BOOL restored = YES;
    NSMutableSet<NSString *> *failedPaths = [NSMutableSet set];
    for (NSString *storedDestination in snapshots) {
        id snapshot = snapshots[storedDestination];
        // Rebuild the destination from relativePath + the
        // CURRENT root: the stored absolute path strands the
        // journal forever when the Tweaks root moved (home
        // vs app-group, container change) between crash and
        // recovery. Never write through a symlinked parent
        // folder, even one planted after the snapshot.
        NSString *relativePath = relativePaths[storedDestination] ?:
            [self relativePathForDestination:storedDestination];
        NSString *parent = [relativePath
            stringByDeletingLastPathComponent];
        if (!relativePath.length || !root.length ||
            !LCTweakRelativePathIsSafe(relativePath) ||
            LCTweakNameIsLoaderOrSelf(relativePath) ||
            [self isSelfPluginRelativePath:relativePath]) {
            restored = NO;
            if (relativePath.length) {
                [failedPaths addObject:relativePath];
            }
            continue;
        }
        NSString *destination = [root
            stringByAppendingPathComponent:relativePath];
        // Identity gate for a journal a previous attempt
        // already failed on: only roll back a destination
        // that is still exactly what that attempt left
        // (same inode/size/mtime/hash), is already restored
        // to the snapshot bytes, or is now absent (nothing
        // to overwrite). Anything else changed hands since
        // — a legitimate reinstall/update in the meantime —
        // and is superseded: left untouched, entry resolved.
        if (failedIdentities) {
            // m11: deep-validate the record entry. A parseable
            // but malformed entry (identity missing / wrong
            // type) used to read as "changed" and supersede,
            // discarding the journal without restoring; a
            // corrupt record must block, like an unreadable
            // one. The writer records every snapshot entry,
            // so a missing entry is malformed too.
            id rawEntry = failedIdentities[relativePath];
            NSDictionary *failedEntry =
                [rawEntry isKindOfClass:[NSDictionary class]]
                    ? rawEntry : nil;
            id recordedIdentity = failedEntry[@"identity"];
            BOOL identityValid =
                [recordedIdentity isKindOfClass:[NSNull class]];
            if ([recordedIdentity isKindOfClass:[NSDictionary class]]) {
                identityValid = YES;
                for (NSString *field in @[@"type", @"dev", @"ino",
                                          @"size", @"mtimeSec",
                                          @"mtimeNsec"]) {
                    if (![recordedIdentity[field]
                            isKindOfClass:[NSString class]]) {
                        identityValid = NO;
                        break;
                    }
                }
                id sha = recordedIdentity[@"sha256"];
                if (sha && ![sha isKindOfClass:[NSString class]]) {
                    identityValid = NO;
                }
            }
            if (!failedEntry || !identityValid ||
                ![failedEntry[@"failed"]
                    isKindOfClass:[NSNumber class]]) {
                LCUpdaterLog(@"Install journal rollback-failure "
                             @"record malformed for %@; not "
                             @"rolling back blind", relativePath);
                restored = NO;
                [failedPaths addObject:relativePath];
                continue;
            }
            NSDictionary *currentIdentity =
                LCTweakJournalDestinationIdentity(destination);
            if (currentIdentity == nil &&
                [recordedIdentity isKindOfClass:[NSDictionary class]]) {
                // M4: the destination existed when the failed
                // attempt left it and is gone now — the user
                // deleted it. Writing the snapshot back would
                // undo that intervention; the entry is
                // resolved, not restorable.
                LCUpdaterLog(@"Install journal rollback "
                             @"resolved for %@ (destination "
                             @"deleted since the failed "
                             @"attempt); not restoring it",
                             relativePath);
                continue;
            }
            BOOL unchanged =
                (currentIdentity == nil &&
                 [recordedIdentity isKindOfClass:[NSNull class]]) ||
                [currentIdentity isEqual:recordedIdentity];
            BOOL alreadyRestored = NO;
            if (!unchanged && currentIdentity[@"sha256"] &&
                [snapshot isKindOfClass:[NSString class]]) {
                NSString *snapshotSHA =
                    LCSHA256HexOfFileAtPath((NSString *)snapshot);
                alreadyRestored = snapshotSHA.length &&
                    [snapshotSHA isEqualToString:
                        currentIdentity[@"sha256"]];
            }
            if (!unchanged && !alreadyRestored) {
                LCUpdaterLog(@"Install journal rollback "
                             @"superseded for %@ (destination "
                             @"changed since the failed "
                             @"attempt); leaving it alone",
                             relativePath);
                continue;
            }
        }
        struct stat destStat;
        BOOL exists = lstat(destination.fileSystemRepresentation,
                            &destStat) == 0;
        if ([snapshot isKindOfClass:[NSNull class]] &&
            !exists) {
            // Created file (or its whole parent folder) is
            // already gone: nothing to remove, and no empty
            // parent is recreated just to delete from it.
            // A parent that still exists must pass the
            // symlink walk before any removal below.
            continue;
        }
        // Recreate a deleted parent chain (symlink-checked
        // component by component) so a snapshot can land
        // again instead of the journal sticking forever.
        if (!LCTweakEnsureParentDirectory(root, parent)) {
            restored = NO;
            [failedPaths addObject:relativePath];
            continue;
        }
        exists = lstat(destination.fileSystemRepresentation,
                       &destStat) == 0;
        if ([snapshot isKindOfClass:[NSNull class]]) {
            // Created by the failed install: remove it. A
            // symlink planted there meanwhile is removed as a
            // link, never followed. A directory swapped in is
            // not recursively deleted; the journal is kept.
            if (exists && S_ISDIR(destStat.st_mode) &&
                !S_ISLNK(destStat.st_mode)) {
                restored = NO;
                [failedPaths addObject:relativePath];
            } else if (exists &&
                       ![fm removeItemAtPath:destination error:nil]) {
                restored = NO;
                [failedPaths addObject:relativePath];
            }
            continue;
        }
        struct stat snapshotStat;
        if (lstat([(NSString *)snapshot fileSystemRepresentation],
                  &snapshotStat) != 0 ||
            !S_ISREG(snapshotStat.st_mode)) {
            restored = NO;
            [failedPaths addObject:relativePath];
            continue;
        }
        NSData *data = LCTweakReadFileCapped(
            (NSString *)snapshot, kLCTweakMaxExtractedBytes,
            NO, YES);
        // A 0-byte original is a valid snapshot: nil (read
        // failure) fails, empty data restores an empty file.
        if (!data) {
            restored = NO;
            [failedPaths addObject:relativePath];
            continue;
        }
        if (exists && S_ISLNK(destStat.st_mode)) {
            [fm removeItemAtPath:destination error:nil];
        } else if (exists && S_ISDIR(destStat.st_mode)) {
            restored = NO;
            [failedPaths addObject:relativePath];
            continue;
        }
        if (![data writeToFile:destination
                       options:NSDataWritingAtomic error:nil]) {
            restored = NO;
            [failedPaths addObject:relativePath];
            continue;
        }
        chmod(destination.fileSystemRepresentation, 0755);
    }
    if (restored) {
        if ([self discardJournal:journal]) {
            return YES;
        }
        // Restored but the journal could not be discarded
        // (commit marker failed): record identities so the
        // next launch's retry recognizes the restored state
        // — and a legitimate reinstall after it — instead
        // of rolling back over it.
        if (![self writeRollbackFailedIdentitiesForJournal:journal
                                     failedRelativePaths:failedPaths]) {
            // The attempted marker (stamped before this
            // rollback) keeps recovery from blind-retrying
            // without the identity record.
            LCUpdaterLog(@"Install journal identity record "
                         @"write failed; automatic rollback "
                         @"is blocked until it can be written");
        }
        [self scheduleJournalRecoveryRetryForDir:journal[@"dir"]];
        return NO;
    }
    // On failure the journal stays on disk for a later
    // retry, with the identity record above gating it.
    if (![self writeRollbackFailedIdentitiesForJournal:journal
                                 failedRelativePaths:failedPaths]) {
        LCUpdaterLog(@"Install journal identity record "
                     @"write failed; automatic rollback "
                     @"is blocked until it can be written");
    }
    [self scheduleJournalRecoveryRetryForDir:journal[@"dir"]];
    return NO;
}

/// Writes + fsyncs the committed marker. NO when the marker
/// could not be written: the caller must not proceed as if
/// the install were committed (registry recording / conflict
/// deletion after a failed marker would be rolled back over
/// at next launch). A journal dir already gone (recovery
/// swept a committed journal) counts as committed.
- (BOOL)markJournalCommitted:(NSDictionary *)journal {
    NSString *dir = journal[@"dir"];
    if (!dir.length) {
        return NO;
    }
    struct stat dirStat;
    if (lstat(dir.fileSystemRepresentation, &dirStat) != 0) {
        return errno == ENOENT;
    }
    if (S_ISLNK(dirStat.st_mode) || !S_ISDIR(dirStat.st_mode)) {
        return NO;
    }
    NSString *marker =
        [dir stringByAppendingPathComponent:@"committed"];
    NSError *markerError = nil;
    if (![[NSData data] writeToFile:marker
                            options:NSDataWritingAtomic
                              error:&markerError]) {
        LCUpdaterLog(@"Install journal commit marker failed: %@",
                     markerError.localizedDescription ?: @"unknown");
        return NO;
    }
    LCTweakFsyncPath(marker);
    LCTweakFsyncPath(dir);
    struct stat markerStat;
    return lstat(marker.fileSystemRepresentation, &markerStat) == 0 &&
           S_ISREG(markerStat.st_mode);
}

- (BOOL)discardJournal:(NSDictionary *)journal {
    NSString *dir = journal[@"dir"];
    if (!dir.length) {
        return NO;
    }
    // Committed marker first: a crash between here and the
    // removal must read as "finished", not roll back. When
    // the marker cannot be written the journal stays: the
    // next launch retries instead of the removal silently
    // discarding the only rollback copy. (After a rollback
    // that retry is idempotent.)
    if (![self markJournalCommitted:journal]) {
        LCUpdaterLog(@"Install journal kept: commit marker "
                     @"could not be written");
        return NO;
    }
    struct stat dirStat;
    if (lstat(dir.fileSystemRepresentation, &dirStat) != 0) {
        return errno == ENOENT;
    }
    return [[NSFileManager defaultManager] removeItemAtPath:dir
                                                      error:nil];
}

/// YES for a UUID-shaped name component (the replace/import
/// pipelines embed one in their residue file names).
static BOOL LCTweakComponentIsUUID(NSString *component) {
    if (component.length != 36) {
        return NO;
    }
    for (NSUInteger i = 0; i < component.length; i++) {
        unichar c = [component characterAtIndex:i];
        BOOL hyphen = (i == 8 || i == 13 || i == 18 || i == 23);
        if (hyphen ? c != '-'
                   : !((c >= '0' && c <= '9') ||
                       (c >= 'a' && c <= 'f') ||
                       (c >= 'A' && c <= 'F'))) {
            return NO;
        }
    }
    return YES;
}

/// The tweak name a residue file belongs to, or nil when the
/// name is not replace/import residue: ".<UUID>.lcimport"
/// staging and "<name>.<UUID>.rollback" replace copies.
static NSString *LCTweakResidueBaseName(NSString *name) {
    if ([name hasPrefix:@"."] && [name hasSuffix:@".lcimport"]) {
        NSString *middle = [name substringWithRange:
            NSMakeRange(1, name.length - 1 - @".lcimport".length)];
        return LCTweakComponentIsUUID(middle) ? @"" : nil;
    }
    if ([name hasSuffix:@".rollback"]) {
        NSString *stem = [name substringToIndex:
            name.length - @".rollback".length];
        NSString *uuid = stem.lastPathComponent;
        // stem is "<fileName>.<UUID>": lastPathComponent does
        // not split on dots, so cut at the final dot instead.
        NSRange dot = [stem rangeOfString:@"."
                                  options:NSBackwardsSearch];
        if (dot.location == NSNotFound) {
            return nil;
        }
        uuid = [stem substringFromIndex:dot.location + 1];
        NSString *base = [stem substringToIndex:dot.location];
        return LCTweakComponentIsUUID(uuid) && base.length
            ? base : nil;
    }
    return nil;
}

/// YES for a backup staging directory name ("<key>.lc" plus
/// the 6 hex chars backupDylibAtDestinationInUse: appends).
static BOOL LCTweakNameIsBackupStaging(NSString *name) {
    if (name.length <= 9) {
        return NO;
    }
    NSString *tail = [name substringFromIndex:name.length - 9];
    if (![tail hasPrefix:@".lc"]) {
        return NO;
    }
    for (NSUInteger i = 3; i < tail.length; i++) {
        unichar c = [tail characterAtIndex:i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
              (c >= 'A' && c <= 'F'))) {
            return NO;
        }
    }
    return YES;
}

/// YES when any operation claim sits in the folder named by
/// prefix ("" = root, claims there carry no "/"; otherwise
/// "Folder/"). A .lcimport staging name carries no tweak
/// name, so the folder claim is the only signal that an
/// import into that folder is running.
- (BOOL)operationClaimExistsInFolderPrefix:(NSString *)prefix {
    @synchronized (self) {
        for (NSString *held in _inFlightOperationKeys ?: @[]) {
            if (prefix.length
                    ? [held hasPrefix:LCTweakNameKey(prefix)]
                    : [held rangeOfString:@"/"].location ==
                          NSNotFound) {
                return YES;
            }
        }
    }
    return NO;
}

- (BOOL)operationKeyIsClaimed:(NSString *)relativePath {
    NSString *key = LCTweakOperationKey(relativePath);
    @synchronized (self) {
        for (NSString *held in _inFlightOperationKeys ?: @[]) {
            if ([held isEqualToString:key] ||
                [held hasPrefix:[key stringByAppendingString:@"/"]] ||
                [key hasPrefix:[held stringByAppendingString:@"/"]]) {
                return YES;
            }
        }
    }
    return NO;
}

/// One-time startup recovery, run before the first scan
/// returns items: roll back uncommitted install journals a
/// crash left behind, then sweep aged replace/import/backup
/// residue. Residue is age-gated (1h) and claim-checked so a
/// live operation's staging files are never swept.
- (void)recoverStaleJournalsAndResidueIfNeeded {
    // Serialize concurrent first scans: items must not be
    // handed out while a journal rollback is still running.
    NSLock *lock = nil;
    @synchronized (self) {
        if (!_journalRecoveryLock) {
            _journalRecoveryLock = [[NSLock alloc] init];
        }
        lock = _journalRecoveryLock;
    }
    [lock lock];
    @synchronized (self) {
        if (_journalRecoveryDone) {
            [lock unlock];
            return;
        }
        _journalRecoveryDone = YES;
    }
    [self recoverStaleJournalsAndResidueWork];
    [lock unlock];
}

- (void)recoverStaleJournalsAndResidueWork {
    if (!LCTweakMultiLCGuardAllows(nil)) {
        // Secondary instance: the main instance owns
        // journal recovery; both rolling back the same
        // journal races the destinations.
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = [self tweaksRootPath];
    BOOL retryLater = NO;
    NSString *journalsRoot = [self tweakJournalsRootPath];
    struct stat journalsStat;
    if (journalsRoot.length &&
        lstat(journalsRoot.fileSystemRepresentation,
              &journalsStat) == 0 &&
        S_ISDIR(journalsStat.st_mode) &&
        !S_ISLNK(journalsStat.st_mode)) {
        for (NSString *name in
             [fm contentsOfDirectoryAtPath:journalsRoot error:nil]
                 ?: @[]) {
            NSString *dir =
                [journalsRoot stringByAppendingPathComponent:name];
            struct stat dirStat;
            if (lstat(dir.fileSystemRepresentation, &dirStat) != 0 ||
                !S_ISDIR(dirStat.st_mode) ||
                S_ISLNK(dirStat.st_mode)) {
                continue;
            }
            // A journal whose rollback/manifest read failed
            // this launch retries after a delay, not on
            // every scan (identity hashing + log spam), but
            // it does retry in this launch — latching
            // recovery done left the destination free for a
            // legitimate reinstall that the next launch's
            // blind rollback then overwrote.
            @synchronized (self) {
                if (!_journalRetryAfterByDir) {
                    _journalRetryAfterByDir =
                        [NSMutableDictionary dictionary];
                    _journalInvalidLoggedDirs =
                        [NSMutableSet set];
                }
            }
            NSDate *retryAfter = nil;
            @synchronized (self) {
                retryAfter = _journalRetryAfterByDir[dir];
            }
            if (retryAfter &&
                [[NSDate date] compare:retryAfter] ==
                    NSOrderedAscending &&
                [retryAfter timeIntervalSinceNow] <= 960.0) {
                retryLater = YES;
                continue;
            }
            NSString *marker =
                [dir stringByAppendingPathComponent:@"committed"];
            NSString *manifestPath =
                [dir stringByAppendingPathComponent:@"manifest.json"];
            struct stat markerStat;
            if (lstat(marker.fileSystemRepresentation,
                      &markerStat) == 0) {
                [fm removeItemAtPath:dir error:nil];
                continue;
            }
            struct stat manifestStat;
            BOOL manifestExists =
                lstat(manifestPath.fileSystemRepresentation,
                      &manifestStat) == 0;
            if (!manifestExists && errno == ENOENT) {
                // No manifest: crashed while snapshotting,
                // before any destination was touched — OR an
                // install in this process is snapshotting right
                // now (recovery can run on a later scan). Only
                // aged journals are deleted; a fresh one is
                // kept and recovery retries on a later scan
                // instead of deleting a running install's
                // journal under it.
                if (dirStat.st_mtime <
                    (time_t)([NSDate date].timeIntervalSince1970 -
                             3600)) {
                    [fm removeItemAtPath:dir error:nil];
                } else {
                    retryLater = YES;
                }
                continue;
            }
            NSData *manifestData = manifestExists &&
                    S_ISREG(manifestStat.st_mode)
                ? LCTweakReadFileCapped(manifestPath,
                                        kLCTweakMaxManifestBytes,
                                        NO, NO)
                : nil;
            if (!manifestData.length) {
                if ([self journalLogOnceForDir:dir
                                       suffix:@"#manifest"]) {
                    LCUpdaterLog(@"Install journal %@ manifest is "
                                 @"unreadable; leaving it in place",
                                 name);
                }
                [self scheduleJournalRecoveryRetryForDir:dir];
                retryLater = YES;
                continue;
            }
            id parsed = [NSJSONSerialization
                JSONObjectWithData:manifestData options:0 error:nil];
            NSArray *entries = [parsed isKindOfClass:[NSDictionary class]]
                ? parsed[@"entries"] : nil;
            if (![entries isKindOfClass:[NSArray class]]) {
                // Structurally invalid: retrying cannot fix
                // it and it never rolls back, so no retry —
                // log once per launch.
                @synchronized (self) {
                    if (![_journalInvalidLoggedDirs
                            containsObject:dir]) {
                        [_journalInvalidLoggedDirs addObject:dir];
                        LCUpdaterLog(@"Install journal %@ is "
                                     @"unreadable; leaving it "
                                     @"in place", name);
                    }
                }
                continue;
            }
            NSMutableDictionary<NSString *, id> *snapshots =
                [NSMutableDictionary dictionary];
            NSMutableDictionary<NSString *, NSString *>
                *relativePaths = [NSMutableDictionary dictionary];
            NSMutableArray<NSString *> *claimPaths =
                [NSMutableArray array];
            NSMutableSet<NSString *> *seenRelative =
                [NSMutableSet set];
            BOOL valid = root.length > 0;
            for (id entry in entries) {
                if (![entry isKindOfClass:[NSDictionary class]]) {
                    valid = NO;
                    break;
                }
                NSString *destination = entry[@"destination"];
                NSString *relativePath = entry[@"relativePath"];
                id snapshotName = entry[@"snapshot"];
                // The stored absolute destination is NOT
                // trusted or required to match the current
                // root: a root change used to strand the
                // journal unrecoverable forever. The
                // destination is rebuilt from relativePath +
                // current root. Loader/self destinations are
                // rejected outright — recovery must never
                // roll back over LiveContainer's loader or
                // this plugin.
                if (![destination isKindOfClass:[NSString class]] ||
                    ![relativePath isKindOfClass:[NSString class]] ||
                    !LCTweakRelativePathIsSafe(relativePath) ||
                    LCTweakNameIsLoaderOrSelf(relativePath) ||
                    [self isSelfPluginRelativePath:relativePath] ||
                    [seenRelative containsObject:
                        LCTweakNameKey(relativePath)]) {
                    valid = NO;
                    break;
                }
                [seenRelative addObject:LCTweakNameKey(relativePath)];
                NSString *rebuilt = [root
                    stringByAppendingPathComponent:relativePath];
                relativePaths[rebuilt] = relativePath;
                if ([snapshotName isKindOfClass:[NSNull class]]) {
                    snapshots[rebuilt] = [NSNull null];
                } else if ([snapshotName isKindOfClass:[NSString class]] &&
                           [snapshotName hasSuffix:@".dylib"] &&
                           [snapshotName rangeOfString:@"/"].location ==
                               NSNotFound &&
                           ![snapshotName hasPrefix:@"."]) {
                    snapshots[rebuilt] =
                        [dir stringByAppendingPathComponent:snapshotName];
                } else {
                    valid = NO;
                    break;
                }
                [claimPaths addObject:relativePath];
            }
            if (!valid) {
                @synchronized (self) {
                    if (![_journalInvalidLoggedDirs
                            containsObject:dir]) {
                        [_journalInvalidLoggedDirs addObject:dir];
                        LCUpdaterLog(@"Install journal %@ failed "
                                     @"validation; leaving it "
                                     @"in place", name);
                    }
                }
                continue;
            }
            if (![self claimOperationKeys:claimPaths]) {
                retryLater = YES;
                continue;
            }
            // Identity record from a previous failed
            // attempt, when present: rollbackJournal: gates
            // each destination on it. An unreadable record
            // is treated as absent only when the file does
            // not exist; a present-but-corrupt record must
            // not downgrade to a blind rollback.
            NSDictionary *failedIdentities = nil;
            NSString *failedPath = [dir
                stringByAppendingPathComponent:
                    @"rollback-failed.json"];
            struct stat failedStat;
            if (lstat(failedPath.fileSystemRepresentation,
                      &failedStat) == 0) {
                NSData *failedData =
                    S_ISREG(failedStat.st_mode)
                    ? LCTweakReadFileCapped(failedPath,
                                            kLCTweakMaxManifestBytes,
                                            NO, NO)
                    : nil;
                id failedParsed = failedData.length
                    ? [NSJSONSerialization
                          JSONObjectWithData:failedData
                                     options:0 error:nil]
                    : nil;
                NSDictionary *failedEntries =
                    [failedParsed isKindOfClass:[NSDictionary class]]
                    ? failedParsed[@"entries"] : nil;
                if (![failedEntries
                        isKindOfClass:[NSDictionary class]]) {
                    [self releaseOperationKeys:claimPaths];
                    if ([self journalLogOnceForDir:dir
                                           suffix:@"#failed"]) {
                        LCUpdaterLog(@"Install journal %@ rollback-"
                                     @"failure record unreadable; "
                                     @"not rolling back blind",
                                     name);
                    }
                    [self scheduleJournalRecoveryRetryForDir:dir];
                    retryLater = YES;
                    continue;
                }
                failedIdentities = failedEntries;
            }
            NSMutableDictionary *journal = [@{
                @"dir": dir, @"snapshots": [snapshots copy],
                @"relativePaths": [relativePaths copy]}
                mutableCopy];
            if (failedIdentities) {
                journal[@"failedIdentities"] = failedIdentities;
            }
            BOOL rolledBack = [self rollbackJournal:journal];
            [self releaseOperationKeys:claimPaths];
            if (!rolledBack) {
                [self scheduleJournalRecoveryRetryForDir:dir];
                retryLater = YES;
            } else {
                @synchronized (self) {
                    [_journalRetryAfterByDir removeObjectForKey:dir];
                    [_journalRetryCountByDir removeObjectForKey:dir];
                }
            }
            if (rolledBack ||
                [self journalLogOnceForDir:dir
                                   suffix:@"#rollback"]) {
                LCUpdaterLog(@"Recovered install journal %@: %@",
                             name, rolledBack ? @"rolled back"
                                              : @"rollback failed, kept");
            }
        }
    }
    @synchronized (self) {
        if (retryLater) {
            // Busy destination, fresh snapshotting journal,
            // or a failed rollback/manifest read (throttled
            // per journal above): retry on a later scan in
            // this launch instead of latching done.
            _journalRecoveryDone = NO;
        }
        if (_residueSweepDone) {
            return;
        }
        _residueSweepDone = YES;
    }
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-3600];
    // Pre-persistent journals in the temp directory carry no
    // destination mapping; aged ones are pure residue.
    NSString *tempDir = NSTemporaryDirectory();
    for (NSString *name in
         [fm contentsOfDirectoryAtPath:tempDir error:nil] ?: @[]) {
        if (![name hasPrefix:@"LCAppUpdaterTweakJournal-"]) {
            continue;
        }
        NSString *path = [tempDir stringByAppendingPathComponent:name];
        NSDictionary *attrs =
            [fm attributesOfItemAtPath:path error:nil];
        if ([attrs[NSFileType] isEqualToString:NSFileTypeDirectory] &&
            [attrs[NSFileModificationDate] compare:cutoff] ==
                NSOrderedAscending) {
            [fm removeItemAtPath:path error:nil];
        }
    }
    if (!root.length) {
        return;
    }
    // .rollback / .lcimport residue in the root and its
    // per-app folders (one level; frameworks are bundles,
    // not replace destinations).
    NSMutableArray<NSString *> *directories =
        [NSMutableArray arrayWithObject:root];
    for (NSString *name in
         [fm contentsOfDirectoryAtPath:root error:nil] ?: @[]) {
        NSString *path = [root stringByAppendingPathComponent:name];
        struct stat entryStat;
        if (lstat(path.fileSystemRepresentation, &entryStat) == 0 &&
            S_ISDIR(entryStat.st_mode) &&
            !S_ISLNK(entryStat.st_mode) &&
            ![LCTweakNameKey(name) hasSuffix:@".framework"]) {
            [directories addObject:path];
        }
    }
    for (NSString *directory in directories) {
        NSString *prefix = [directory isEqualToString:root]
            ? @"" : [[directory lastPathComponent]
                        stringByAppendingString:@"/"];
        for (NSString *name in
             [fm contentsOfDirectoryAtPath:directory error:nil]
                 ?: @[]) {
            NSString *base = LCTweakResidueBaseName(name);
            if (!base) {
                continue;
            }
            NSString *path =
                [directory stringByAppendingPathComponent:name];
            struct stat entryStat;
            if (lstat(path.fileSystemRepresentation, &entryStat) != 0 ||
                !S_ISREG(entryStat.st_mode) ||
                S_ISLNK(entryStat.st_mode) ||
                entryStat.st_nlink != 1 ||
                entryStat.st_uid != getuid() ||
                entryStat.st_size <= 0 ||
                [[NSDate dateWithTimeIntervalSince1970:
                      entryStat.st_mtime] compare:cutoff] !=
                    NSOrderedAscending) {
                continue;
            }
            if (base.length) {
                // A rollback whose destination is gone may be
                // the only surviving copy: name+age alone
                // must not delete it.
                NSString *destinationPath = [directory
                    stringByAppendingPathComponent:base];
                struct stat destinationStat;
                if (lstat(destinationPath.fileSystemRepresentation,
                          &destinationStat) != 0 ||
                    !S_ISREG(destinationStat.st_mode)) {
                    continue;
                }
            }
            if (base.length
                    ? [self operationKeyIsClaimed:
                          [prefix stringByAppendingString:base]]
                    : [self operationClaimExistsInFolderPrefix:
                          prefix]) {
                // .rollback: its tweak is claimed. .lcimport
                // (empty base): an import into this folder is
                // claimed — its staging file is live, however
                // old its mtime looks.
                continue;
            }
            // Unlink only the inode just judged stale.
            struct stat nowStat;
            if (lstat(path.fileSystemRepresentation, &nowStat) == 0 &&
                S_ISREG(nowStat.st_mode) &&
                nowStat.st_dev == entryStat.st_dev &&
                nowStat.st_ino == entryStat.st_ino &&
                nowStat.st_mtime == entryStat.st_mtime &&
                nowStat.st_size == entryStat.st_size) {
                unlink(path.fileSystemRepresentation);
            }
        }
    }
    // Backup staging directories (".lcXXXXXX") under the
    // backups root, one folder level deep. Only removed
    // when aged and holding nothing but timestamped backup
    // files, so a lookalike real backup tree survives.
    NSString *backupsRoot = [self tweakBackupsRootPath];
    if (!backupsRoot.length) {
        return;
    }
    NSMutableArray<NSString *> *backupParents =
        [NSMutableArray arrayWithObject:backupsRoot];
    for (NSString *name in
         [fm contentsOfDirectoryAtPath:backupsRoot error:nil] ?: @[]) {
        NSString *path =
            [backupsRoot stringByAppendingPathComponent:name];
        struct stat entryStat;
        if (lstat(path.fileSystemRepresentation, &entryStat) == 0 &&
            S_ISDIR(entryStat.st_mode) &&
            !S_ISLNK(entryStat.st_mode)) {
            [backupParents addObject:path];
        }
    }
    for (NSString *parent in backupParents) {
        for (NSString *name in
             [fm contentsOfDirectoryAtPath:parent error:nil] ?: @[]) {
            if (!LCTweakNameIsBackupStaging(name)) {
                continue;
            }
            NSString *path =
                [parent stringByAppendingPathComponent:name];
            struct stat entryStat;
            if (lstat(path.fileSystemRepresentation, &entryStat) != 0 ||
                !S_ISDIR(entryStat.st_mode) ||
                S_ISLNK(entryStat.st_mode) ||
                [[NSDate dateWithTimeIntervalSince1970:
                      entryStat.st_mtime] compare:cutoff] !=
                    NSOrderedAscending) {
                continue;
            }
            BOOL onlyBackups = YES;
            for (NSString *child in
                 [fm contentsOfDirectoryAtPath:path error:nil] ?: @[]) {
                if (child.length < 21 ||
                    ![LCTweakNameKey(child) hasSuffix:@".dylib"] ||
                    [child characterAtIndex:8] != '-') {
                    onlyBackups = NO;
                    break;
                }
            }
            if (onlyBackups) {
                [fm removeItemAtPath:path error:nil];
            }
        }
    }
}

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// Update backups (1.5.16, Livebox idea)
// ---------------------------------------------------------------------------

- (nullable NSString *)tweakBackupsRootPath {
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return nil;
    }
    return [[root stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"LCAppUpdaterTweakBackups"];
}

- (nullable NSDate *)dateFromBackupFileName:(NSString *)name {
    // "20261208-130500.dylib" (or "20261208-130500-2.dylib" on a
    // same-second collision): the first 15 characters are the timestamp.
    if (name.length < 15) {
        return nil;
    }
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    return [formatter dateFromString:[name substringToIndex:15]];
}

- (nullable NSDate *)latestBackupDateForRelativePath:(NSString *)relativePath {
    NSString *path = LCUpdaterTweakLatestBackupPath([self tweakBackupsRootPath], relativePath);
    if (!path.length) {
        return nil;
    }
    return [self dateFromBackupFileName:path.lastPathComponent];
}

/// Backup sidecar: <backupDir>/metadata.json mapping
/// backup file name -> {version, source, date}. Written
/// best-effort after a backup publishes (and on the
/// dedupe hit, where the bytes already exist); a failed
/// sidecar never fails the backup. Old backups without
/// an entry read as nil metadata, date-only in the UI.
- (void)recordBackupMetadataForRelativePath:(NSString *)relativePath
                                   fileName:(NSString *)fileName {
    if (!relativePath.length || !fileName.length) {
        return;
    }
    NSString *path = LCUpdaterTweakLatestBackupPath(
        [self tweakBackupsRootPath], relativePath);
    NSString *dir = path.stringByDeletingLastPathComponent;
    if (!dir.length) {
        return;
    }
    LCUpdaterTweakSource *source =
        [self sourceForRelativePath:relativePath];
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    if (source.installedVersion.length) {
        entry[@"version"] = source.installedVersion;
    }
    NSString *origin = [source.kind isEqualToString:@"github"]
        ? source.repo : source.urlString;
    if (origin.length) {
        entry[@"source"] = origin;
    }
    entry[@"date"] = @([[NSDate date]
        timeIntervalSinceReferenceDate]);
    NSString *sidecar =
        [dir stringByAppendingPathComponent:@"metadata.json"];
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    NSData *existing = LCTweakReadFileCapped(
        sidecar, kLCTweakMaxBackupMetadataBytes, NO, NO);
    if (existing.length) {
        id json = [NSJSONSerialization JSONObjectWithData:existing
                                                  options:0
                                                    error:nil];
        if ([json isKindOfClass:[NSDictionary class]]) {
            [all addEntriesFromDictionary:json];
        }
    }
    all[fileName] = entry;
    // Entries only ever accumulated: prune deleted the
    // timestamp .dylib files (keep-3) but never their
    // metadata, so the sidecar grew without bound. Drop
    // entries whose backup file is gone, then cap the rest
    // (a listing failure keeps the count cap as backstop).
    NSArray<NSString *> *present =
        [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:dir error:nil];
    if (present) {
        NSSet<NSString *> *presentSet = [NSSet setWithArray:present];
        for (NSString *key in [all.allKeys copy]) {
            if (![key isEqualToString:fileName] &&
                ![presentSet containsObject:key]) {
                [all removeObjectForKey:key];
            }
        }
    }
    while (all.count > 32) {
        NSString *oldestKey = nil;
        double oldestDate = DBL_MAX;
        for (NSString *key in all) {
            if ([key isEqualToString:fileName]) {
                continue;
            }
            id date = [all[key] isKindOfClass:[NSDictionary class]]
                ? ((NSDictionary *)all[key])[@"date"] : nil;
            double value = [date isKindOfClass:[NSNumber class]]
                ? [(NSNumber *)date doubleValue] : 0;
            // m6: a crafted sidecar date (inf/NaN/absurd)
            // is never "oldest" by comparison — NaN loses
            // every < — so the cap cleanup stalled. Invalid
            // dates prune first.
            if (!isfinite(value) || value < -978307200.0 ||
                value > [NSDate date]
                            .timeIntervalSinceReferenceDate +
                            86400.0) {
                value = -DBL_MAX;
            }
            if (value < oldestDate) {
                oldestDate = value;
                oldestKey = key;
            }
        }
        if (!oldestKey) {
            break;
        }
        [all removeObjectForKey:oldestKey];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:all
                                                   options:0
                                                     error:nil];
    if (data.length) {
        [data writeToFile:sidecar atomically:YES];
    }
}
- (nullable NSDictionary<NSString *, id> *)
    latestBackupMetadataForRelativePath:(NSString *)relativePath {
    NSString *path = LCUpdaterTweakLatestBackupPath(
        [self tweakBackupsRootPath], relativePath);
    if (!path.length) {
        return nil;
    }
    NSString *sidecar = [path.stringByDeletingLastPathComponent
        stringByAppendingPathComponent:@"metadata.json"];
    NSData *data = LCTweakReadFileCapped(
        sidecar, kLCTweakMaxBackupMetadataBytes, NO, NO);
    if (!data.length) {
        return nil;
    }
    id json = [NSJSONSerialization JSONObjectWithData:data
                                              options:0
                                                error:nil];
    if (![json isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    id entry = ((NSDictionary *)json)[path.lastPathComponent];
    if (![entry isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"version", @"source"]) {
        id value = ((NSDictionary *)entry)[key];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length]) {
            out[key] = value;
        }
    }
    id date = ((NSDictionary *)entry)[@"date"];
    if ([date isKindOfClass:[NSNumber class]]) {
        double value = [(NSNumber *)date doubleValue];
        // m6: only a finite, plausible backup date reaches
        // the UI; inf/NaN/absurd values read as no date.
        if (isfinite(value) && value >= -978307200.0 &&
            value <= [NSDate date]
                         .timeIntervalSinceReferenceDate +
                         86400.0) {
            out[@"date"] = [NSDate
                dateWithTimeIntervalSinceReferenceDate:value];
        }
    }
    return out.count ? out : nil;
}

- (NSString *)relativePathForDestination:(NSString *)destination {
    NSString *root = [self tweaksRootPath];
    if (!root.length || !destination.length) {
        return nil;
    }
    NSString *prefix = [root stringByAppendingString:@"/"];
    if (![destination hasPrefix:prefix]) {
        return nil;
    }
    NSString *relativePath =
        [destination substringFromIndex:prefix.length];
    // "Root/../Foo" carries the prefix but names a file
    // outside the root. (String-only on purpose: begin/end
    // backup-use marking must pair up even if the file is
    // replaced mid-operation; the backup copy itself checks
    // symlink components before reading.)
    return LCTweakRelativePathIsSafe(relativePath)
        ? relativePath : nil;
}

- (void)beginBackupUseForDestination:(NSString *)destination {
    LCUpdaterTweakBackupMarkInUse([self tweakBackupsRootPath],
        [self relativePathForDestination:destination]);
}

- (void)endBackupUseForDestination:(NSString *)destination {
    LCUpdaterTweakBackupUnmarkInUse([self tweakBackupsRootPath],
        [self relativePathForDestination:destination]);
}

- (BOOL)backupDylibAtDestination:(NSString *)destination {
    if (!destination.length) {
        return NO;
    }
    // Claim the tweak for the copy: Back Up All used to back
    // up files while a delete/rename/install was moving them
    // (and two backups of one tweak could interleave their
    // staging/prune). Busy counts as a failed backup for
    // that item; an install's own pre-replace backup joins
    // its claim instead (see claimBackupForRelativePath:).
    NSString *relativePath =
        [self relativePathForDestination:destination];
    BOOL selfClaimed = NO;
    if (!relativePath.length ||
        ![self claimBackupForRelativePath:relativePath
                              selfClaimed:&selfClaimed]) {
        return NO;
    }
    [self beginBackupUseForDestination:destination];
    BOOL result = [self backupDylibAtDestinationInUse:destination];
    [self endBackupUseForDestination:destination];
    [self releaseBackupClaimForRelativePath:relativePath
                                selfClaimed:selfClaimed];
    return result;
}

- (BOOL)backupDylibAtDestinationInUse:(NSString *)destination {
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return NO;
    }
    NSString *prefix = [root stringByAppendingString:@"/"];
    if (![destination hasPrefix:prefix]) {
        return NO;
    }
    NSString *relativePath = [destination substringFromIndex:prefix.length];
    if (!LCTweakRelativePathIsSafe(relativePath) ||
        !LCTweakPathHasNoSymlinkComponents(root, relativePath)) {
        return NO;
    }
    struct stat destinationStat;
    if (lstat(destination.fileSystemRepresentation, &destinationStat) != 0 ||
        !S_ISREG(destinationStat.st_mode)) {
        return NO;
    }
    // Dedupe: when the newest backup already holds exactly the current
    // bytes, creating another copy only burns one of the 3 slots (and
    // Back Up All would count the same tweak again). That is a success:
    // a backup of the current bytes exists.
    NSString *backupsRoot = [self tweakBackupsRootPath];
    NSData *latestBackup = LCUpdaterTweakReadLatestBackupData(backupsRoot,
                                                               relativePath, nil);
    if (latestBackup.length &&
        (int64_t)latestBackup.length == (int64_t)destinationStat.st_size) {
        NSData *current = LCTweakReadFileCapped(destination,
                (int64_t)latestBackup.length, NO, NO);
        if (current.length && [current isEqualToData:latestBackup]) {
            NSString *latestPath = LCUpdaterTweakLatestBackupPath(
                backupsRoot, relativePath);
            [self recordBackupMetadataForRelativePath:relativePath
                fileName:latestPath.lastPathComponent];
            return YES;
        }
    }
    // Atomic publish: LCUpdaterTweakCreateBackup writes the
    // final timestamp name directly, so a crash/kill mid-copy
    // left a truncated file that rollback then selected as
    // the newest backup. Create under a staging key instead
    // (same hardened copy), fsync, then publish by rename /
    // link — the final name only ever appears complete.
    NSString *key = LCUpdaterTweakBackupKey(relativePath, NO);
    if (!backupsRoot.length || !key.length) {
        return NO;
    }
    // ".lc" + 6 hex = 9 bytes: a 247-255-byte leaf name is
    // legal on disk but overflowed NAME_MAX as a staging key,
    // so its backup failed deterministically. Truncate the
    // copied leaf prefix to fit; the final backup directory
    // keeps the full name.
    NSString *stagingParent =
        [relativePath stringByDeletingLastPathComponent];
    NSString *stagingLeaf = [NSString stringWithFormat:@"%@.lc%@",
        LCTweakLeafTruncatedToBytes(relativePath.lastPathComponent,
                                    255 - 9),
        [NSUUID.UUID.UUIDString substringToIndex:6]];
    NSString *stagingRelative = stagingParent.length
        ? [stagingParent stringByAppendingFormat:@"/%@",
              stagingLeaf]
        : stagingLeaf;
    NSString *stagingKey = LCUpdaterTweakBackupKey(stagingRelative, NO);
    if (!stagingKey.length) {
        return NO;
    }
    NSString *createdName = nil;
    NSFileManager *fm = [NSFileManager defaultManager];
    if (!LCUpdaterTweakCreateBackup(backupsRoot, stagingRelative,
                                    destination, [NSDate date], 1,
                                    &createdName) ||
        !createdName.length) {
        NSString *orphanDir =
            [backupsRoot stringByAppendingPathComponent:stagingKey];
        struct stat orphanStat;
        if (lstat(orphanDir.fileSystemRepresentation, &orphanStat) == 0 &&
            S_ISDIR(orphanStat.st_mode) &&
            !S_ISLNK(orphanStat.st_mode)) {
            [fm removeItemAtPath:orphanDir error:nil];
        }
        LCUpdaterLog(@"Backup failed for %@: unsafe backup path or copy failed", relativePath);
        return NO;
    }
    NSString *stagingDir =
        [backupsRoot stringByAppendingPathComponent:stagingKey];
    NSString *stagingFile =
        [stagingDir stringByAppendingPathComponent:createdName];
    NSString *finalDir =
        [backupsRoot stringByAppendingPathComponent:key];
    // Real durability barrier, result enforced: the old
    // O_RDONLY fsync fails on Darwin and its result was
    // ignored, so a "published" backup could be truncated
    // after power loss. Files open O_RDWR, directories
    // O_RDONLY|O_DIRECTORY, both no-follow.
    BOOL (^fsyncPath)(NSString *, BOOL) =
        ^BOOL(NSString *path, BOOL isDirectory) {
        int fd = open(path.fileSystemRepresentation,
                      (isDirectory
                           ? (O_RDONLY | O_DIRECTORY)
                           : O_RDWR) |
                          O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) {
            return NO;
        }
        BOOL ok = NO;
#if defined(F_FULLFSYNC)
        ok = fcntl(fd, F_FULLFSYNC) == 0;
#endif
        if (!ok) {
            ok = fsync(fd) == 0;
        }
        close(fd);
        return ok;
    };
    if (!fsyncPath(stagingFile, NO) ||
        !fsyncPath(stagingDir, YES)) {
        struct stat stagingStat;
        if (lstat(stagingDir.fileSystemRepresentation,
                  &stagingStat) == 0 &&
            S_ISDIR(stagingStat.st_mode) &&
            !S_ISLNK(stagingStat.st_mode)) {
            [fm removeItemAtPath:stagingDir error:nil];
        }
        LCUpdaterLog(@"Backup sync failed for %@", relativePath);
        return NO;
    }
    struct stat finalStat;
    BOOL finalExists =
        lstat(finalDir.fileSystemRepresentation, &finalStat) == 0;
    BOOL published = NO;
    NSString *publishedName = nil;
    if (!finalExists) {
        // First backup for this tweak: rename the whole
        // staging directory into place atomically. A
        // concurrent backup may create the final directory
        // first; then fall through to the link publish.
        published = rename(stagingDir.fileSystemRepresentation,
                           finalDir.fileSystemRepresentation) == 0;
        if (published) {
            publishedName = createdName;
            if (!fsyncPath(finalDir, YES) ||
                !fsyncPath(
                    finalDir.stringByDeletingLastPathComponent,
                    YES)) {
                // Published but not durable: undo rather
                // than report a backup power loss can take.
                [fm removeItemAtPath:finalDir error:nil];
                published = NO;
                publishedName = nil;
                finalExists = NO;
            }
        } else {
            finalExists =
                lstat(finalDir.fileSystemRepresentation,
                      &finalStat) == 0;
        }
    }
    if (!published && finalExists &&
        S_ISDIR(finalStat.st_mode) &&
        !S_ISLNK(finalStat.st_mode)) {
        // link() publishes without overwriting: on a
        // same-second name collision it fails EEXIST and the
        // next suffix is tried, exactly like create did.
        NSString *stamp = createdName.length >= 15
            ? [createdName substringToIndex:15] : createdName;
        for (NSUInteger suffix = 1; suffix <= 10000 && !published;
             suffix++) {
            NSString *candidate = suffix == 1
                ? [stamp stringByAppendingString:@".dylib"]
                : [NSString stringWithFormat:@"%@-%lu.dylib", stamp,
                      (unsigned long)suffix];
            NSString *target =
                [finalDir stringByAppendingPathComponent:candidate];
            if (link(stagingFile.fileSystemRepresentation,
                     target.fileSystemRepresentation) == 0) {
                published = YES;
                publishedName = candidate;
            } else if (errno != EEXIST) {
                break;
            }
        }
        if (published && !fsyncPath(finalDir, YES)) {
            unlink([finalDir
                stringByAppendingPathComponent:publishedName]
                       .fileSystemRepresentation);
            published = NO;
            publishedName = nil;
        }
    }
    if (!published) {
        struct stat stagingStat;
        if (lstat(stagingDir.fileSystemRepresentation, &stagingStat) == 0 &&
            S_ISDIR(stagingStat.st_mode) &&
            !S_ISLNK(stagingStat.st_mode)) {
            [fm removeItemAtPath:stagingDir error:nil];
        }
        LCUpdaterLog(@"Backup publish failed for %@", relativePath);
        return NO;
    }
    // Staging file/dir cleanup (the rename path moved the
    // directory, so this is a no-op there).
    struct stat stagingStat;
    if (lstat(stagingDir.fileSystemRepresentation, &stagingStat) == 0 &&
        S_ISDIR(stagingStat.st_mode) &&
        !S_ISLNK(stagingStat.st_mode)) {
        [fm removeItemAtPath:stagingDir error:nil];
    }
    // Exempt the just-published file: future-dated backups
    // (clock skew) sort newer, and plain keep-3 deleted the
    // backup that had just been created.
    (void)LCUpdaterTweakPruneBackupsExemptingFile(
        backupsRoot, relativePath, 3, publishedName);
    [self recordBackupMetadataForRelativePath:relativePath
                                     fileName:publishedName];
    return YES;
}

- (void)rollbackItem:(LCUpdaterTweakItem *)item
          completion:(void (^)(BOOL, NSString *, BOOL))completion {
    // Backup read/quarantine loop is synchronous file IO
    // (up to 64 capped reads); off the caller's (main)
    // queue, like importFrameworkAtURL:. done() already
    // delivers completion on main.
    if ([NSThread isMainThread]) {
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
            [self rollbackItem:item completion:completion];
        });
        return;
    }
    __block BOOL backupUseMarked = NO;
    __block BOOL operationClaimed = NO;
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        if (backupUseMarked) {
            backupUseMarked = NO;
            LCUpdaterTweakBackupUnmarkInUse(
                [self tweakBackupsRootPath], item.relativePath);
        }
        if (operationClaimed) {
            operationClaimed = NO;
            [self releaseOperationKeys:@[item.relativePath]];
        }
        if (item) {
            LCUpdaterLog(@"Rollback %@: %@", item.displayName, ok ? @"succeeded" : (message ?: @"failed"));
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message, restart);
            }
        });
    };
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        done(NO, multiLCError.localizedDescription, NO);
        return;
    }
    if (!item || item.isFolder || item.isFramework || item.isTweakLoader ||
        [item.displayName.lowercaseString isEqualToString:@"tweakloader.dylib"] ||
        item.isSelfPlugin ||
        [self isSelfPluginRelativePath:item.relativePath]) {
        // The loader and the plugin itself roll back through
        // their own pipelines, never the generic tweak one.
        done(NO, LCLocalized(@"This tweak cannot be rolled back."), NO);
        return;
    }
    // Claim first (allowBackup: the replace pipeline takes
    // its own pre-rollback backup under this claim), then
    // validate inside it.
    if (!LCTweakRelativePathIsSafe(item.relativePath) ||
        ![self claimOperationKeys:@[item.relativePath]
                      allowBackup:YES]) {
        done(NO, LCLocalized(@"Another operation is in progress. Please try again later."), NO);
        return;
    }
    operationClaimed = YES;
    NSString *fullPath = [self validatedFullPathForItem:item];
    if (!fullPath) {
        done(NO, LCLocalized(@"The tweak file to replace was not found."), NO);
        return;
    }
    LCUpdaterTweakBackupMarkInUse([self tweakBackupsRootPath],
                                  item.relativePath);
    backupUseMarked = YES;
    // Newest complete backup wins. A truncated half-copy
    // (crash during an older direct-write backup) is moved
    // aside — preserved, not deleted — so it stops shadowing
    // the older complete backups behind it.
    NSString *backupName = nil;
    NSData *data = nil;
    // Quarantine every incomplete backup shadowing a
    // complete one (4 attempts stopped short when several
    // truncated copies stacked up), quarantining exactly
    // the file that was read: name must match, inode is
    // rechecked, and the quarantine name is a full UUID
    // that must not already exist (rename would overwrite
    // a previous quarantine).
    for (NSUInteger attempt = 0; attempt < 64; attempt++) {
        backupName = nil;
        data = LCUpdaterTweakReadLatestBackupData(
            [self tweakBackupsRootPath], item.relativePath, &backupName);
        if (!backupName.length) {
            break;
        }
        if (data.length && LCUpdaterDataIsMachODylib(data) &&
            LCTweakMachODataIsComplete(data)) {
            break;
        }
        NSString *latestPath = LCUpdaterTweakLatestBackupPath(
            [self tweakBackupsRootPath], item.relativePath);
        struct stat latestInfo;
        memset(&latestInfo, 0, sizeof(latestInfo));
        NSString *quarantine = latestPath.length
            ? [latestPath stringByAppendingFormat:@".incomplete-%@",
                  NSUUID.UUID.UUIDString]
            : nil;
        struct stat quarantineInfo;
        if (!quarantine.length ||
            ![latestPath.lastPathComponent
                isEqualToString:backupName] ||
            lstat(latestPath.fileSystemRepresentation,
                  &latestInfo) != 0 ||
            !S_ISREG(latestInfo.st_mode) ||
            lstat(quarantine.fileSystemRepresentation,
                  &quarantineInfo) == 0 ||
            rename(latestPath.fileSystemRepresentation,
                   quarantine.fileSystemRepresentation) != 0) {
            break;
        }
        struct stat quarantinedInfo;
        if (lstat(quarantine.fileSystemRepresentation,
                  &quarantinedInfo) != 0 ||
            quarantinedInfo.st_dev != latestInfo.st_dev ||
            quarantinedInfo.st_ino != latestInfo.st_ino) {
            break;
        }
        LCUpdaterLog(@"Quarantined incomplete backup %@ for %@",
                     backupName, item.relativePath);
        data = nil;
        backupName = nil;
    }
    if (!backupName.length) {
        done(NO, LCLocalized(@"No backup available to roll back to."), NO);
        return;
    }
    NSDate *backupDate = [self dateFromBackupFileName:backupName];
    if (!data.length || !LCUpdaterDataIsMachODylib(data) ||
        !LCTweakMachODataIsComplete(data)) {
        done(NO, LCLocalized(@"The backup file is damaged and cannot be restored."), NO);
        return;
    }
    BOOL needsRestart = item.isGlobal;
    // Same date+time format as the Manage page's backup row.
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = LCUpdaterUILocale();
    formatter.dateStyle = NSDateFormatterMediumStyle;
    formatter.timeStyle = NSDateFormatterShortStyle;
    NSString *label = [formatter stringFromDate:backupDate ?: [NSDate date]];
    [self installDylibData:data
             toDestination:fullPath
              relativePath:item.relativePath
              versionLabel:nil
              needsRestart:needsRestart
                completion:^(BOOL success, NSString *message, BOOL restart) {
        if (!success) {
            done(NO, message, NO);
            return;
        }
        // The backup's version is unknown: clear the recorded version and
        // SHA, the direct/.deb HEAD baseline, and the stashed payload hash
        // so the next check offers the update again instead of reporting
        // "up to date" for a version that is no longer installed. Do not
        // backfill a SHA from the newly re-signed file on disk.
        [self removeOriginalHashesWithPrefix:item.relativePath];
        LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
        if (source) {
            [source resetInstalledState];
            [self saveSource:source forRelativePath:item.relativePath fillMissingSHA:NO requireExistingFile:NO allowSecondaryInstance:YES];
        }
        [self discardCachedUpdateResultsForRelativePath:item.relativePath];
        NSString *result = needsRestart
            ? LCLocalizedFormat(@"Rolled back to the backup from %@. Restart LiveContainer for it to take effect.", label)
            : LCLocalizedFormat(@"Rolled back to the backup from %@. It will take effect the next time the app starts.", label);
        done(YES, result, restart);
    }];
}

// Install
// ---------------------------------------------------------------------------

- (void)recordInstalledSource:(LCUpdaterTweakSource *)source
                relativePath:(NSString *)relativePath
                     version:(NSString *)version
                       sha256:(NSString *)sha256 {
    // The payload hash is recorded even when there is no source to update
    // (#3): a .deb import that replaces an existing dylib passes source:nil,
    // but a source saved for that tweak afterwards must still use the
    // payload hash, not the patched on-disk hash.
    if (sha256.length) {
        [self noteOriginalPayloadHash:sha256 forRelativePath:relativePath];
    }
    if (!source) {
        return;
    }
    // `source` is a snapshot from before the download/signing
    // window. Saving it whole rolled back a Follow/Ignore
    // toggle (or HEAD baseline) that landed meanwhile — the
    // completion identity check cannot see flags. Re-read the
    // bound source under the lock and record onto it when the
    // identity still matches; when it does not, the snapshot
    // is the importing binding that wins, but the per-tweak
    // Follow/Ignore intent still carries over.
    [[self sharedStateLock] lock];
    LCUpdaterTweakSource *current =
        [self sourceForRelativePath:relativePath];
    LCUpdaterTweakSource *record = source;
    if (current && [current hasSameIdentityAsSource:source]) {
        record = current;
    } else if (current) {
        source.followed = current.followed;
        source.ignored = current.followed ? NO : current.ignored;
    }
    if (version.length) {
        record.installedVersion = version;
    }
    if (sha256.length) {
        record.installedSHA256 = sha256;
    }
    [self saveSource:record forRelativePath:relativePath fillMissingSHA:YES requireExistingFile:NO allowSecondaryInstance:YES];
    [[self sharedStateLock] unlock];
}

/// Registry bookkeeping after a replace lands on an existing
/// copy. A bound copy must not keep its old version/SHA (the
/// next check would report a phantom update, or miss a real
/// one): with a known importing source its entry moves to that
/// source with the known version/SHA; a local replace refreshes
/// the installed SHA and clears the HEAD baseline (the remote
/// file did not change, the installed one did) while keeping
/// the recorded version — never a fabricated one. An unbound
/// copy is left unbound for the save-source offer to decide,
/// except when the binding sat on the disabled conflict copy:
/// it transfers to the enabled copy that was just replaced.
/// `existingSource` / `conflictSource` are captured before any
/// disabled-copy deletion. Call only after the replace succeeds.
- (void)recordReplaceAtRelativePath:(NSString *)relativePath
                     existingSource:(nullable LCUpdaterTweakSource *)existingSource
                     conflictSource:(nullable LCUpdaterTweakSource *)conflictSource
               conflictRelativePath:(nullable NSString *)conflictRelativePath
                        knownSource:(nullable LCUpdaterTweakSource *)knownSource
                            version:(nullable NSString *)version
                        registrySHA:(nullable NSString *)registrySHA
                         payloadSHA:(nullable NSString *)payloadSHA {
    // existingSource/conflictSource were captured before the
    // replace; a rebind during it (save-source does not take
    // the operation claim) must not be overwritten by a
    // record derived from the stale capture. Recheck identity
    // under sharedStateLock and hold it through the save:
    // when the binding changed, the CURRENT binding is the
    // base (its identity survives, SHA/baseline refresh for
    // the bytes just installed); a known importing source
    // still wins, since those are the installed bytes.
    [[self sharedStateLock] lock];
    if (payloadSHA.length) {
        [self noteOriginalPayloadHash:payloadSHA
                      forRelativePath:relativePath];
    }
    LCUpdaterTweakSource *currentExisting =
        [self sourceForRelativePath:relativePath];
    LCUpdaterTweakSource *currentConflict =
        conflictRelativePath.length
            ? [self sourceForRelativePath:conflictRelativePath]
            : nil;
    BOOL existingChanged =
        (currentExisting == nil) != (existingSource == nil) ||
        (currentExisting && existingSource &&
         ![currentExisting hasSameIdentityAsSource:existingSource]);
    BOOL conflictChanged =
        (currentConflict == nil) != (conflictSource == nil) ||
        (currentConflict && conflictSource &&
         ![currentConflict hasSameIdentityAsSource:conflictSource]);
    // An unbind during the replace is a change too: bound
    // stays nil instead of resurrecting via the conflict copy.
    LCUpdaterTweakSource *bound = existingChanged
        ? currentExisting
        : (existingSource ?:
           (conflictChanged ? currentConflict : conflictSource));
    if (bound) {
        LCUpdaterTweakSource *updated = nil;
        if (knownSource) {
            updated = [LCUpdaterTweakSource
                sourceWithKind:knownSource.kind];
            updated.repo = knownSource.repo;
            updated.urlString = knownSource.urlString;
            updated.assetName = knownSource.assetName;
            updated.installedVersion = version.length ? version
                : ([bound hasSameIdentityAsSource:knownSource]
                       ? bound.installedVersion : @"");
            updated.installedSHA256 =
                registrySHA.length ? registrySHA : (payloadSHA ?: @"");
        } else {
            updated = [LCUpdaterTweakSource sourceWithKind:bound.kind];
            updated.repo = bound.repo;
            updated.urlString = bound.urlString;
            updated.assetName = bound.assetName;
            updated.installedVersion = bound.installedVersion;
            updated.installedSHA256 = payloadSHA ?: bound.installedSHA256;
        }
        // Follow/Ignore are per-tweak user intent, not source
        // identity (LCUpdaterPrepareTweakSourceForSave keeps
        // them on re-point): the fresh `updated` defaulted both
        // to NO, so every replace/deb install silently cleared
        // the badge/notification semantics. `bound` was just
        // re-read under the lock, so its flags are current.
        updated.followed = bound.followed;
        updated.ignored = bound.followed ? NO : bound.ignored;
        // HEAD baseline describes the remote file against the old
        // installed bytes; either replace invalidates that pairing.
        updated.headETag = nil;
        updated.headLastModified = nil;
        updated.headContentLength = nil;
        [self saveSource:updated forRelativePath:relativePath
          fillMissingSHA:NO requireExistingFile:NO
          allowSecondaryInstance:YES];
        if (!existingSource && !existingChanged &&
            !conflictChanged &&
            conflictRelativePath.length &&
            ![conflictRelativePath isEqualToString:relativePath]) {
            // Transferred off the disabled copy. Only when
            // neither binding changed meanwhile: removing a
            // binding the user just set on the conflict copy
            // would undo their rebind.
            [self removeSourceForRelativePath:conflictRelativePath];
        }
    }
    [self discardCachedUpdateResultsForRelativePath:relativePath];
    if (conflictRelativePath.length) {
        [self discardCachedUpdateResultsForRelativePath:
            conflictRelativePath];
    }
    [self clearSourceErrorForRelativePath:relativePath];
    [[self sharedStateLock] unlock];
}

- (void)recordPluginSelfUpdateToVersion:(NSString *)version
                                 sha256:(NSString *)sha256
                            destination:(NSString *)destination {
    // The cached-result discard mutates sharedUpdateResults, which is
    // main-queue only; the registry writes are UserDefaults (thread-safe)
    // but ride along so the whole record is one main-queue step.
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self recordPluginSelfUpdateToVersion:version sha256:sha256 destination:destination];
        });
        return;
    }
    NSString *root = [self tweaksRootPath];
    if (!destination.length || !root.length) { return; }
    NSString *prefix = [root stringByAppendingString:@"/"];
    if (![destination hasPrefix:prefix]) { return; }
    NSString *relativePath = [destination substringFromIndex:prefix.length];
    // Every self load shape records: root, global/, UIAddOns/
    // (the copy self-update actually writes on new LC), and
    // the moved-self ordinary-folder copy. Root-only
    // recording left the UIAddOns row showing the stale
    // "update available" result and no payload hash. A
    // nested LCAppUpdater.dylib that is none of those is
    // not the plugin; record nothing for it.
    if (!relativePath.length ||
        ![self isSelfPluginRelativePath:relativePath]) {
        return;
    }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:relativePath];
    [self recordInstalledSource:source relativePath:relativePath version:version sha256:sha256];
    // Drop any cached "update available" result from a check that ran
    // before this self-update, so the Tweaks tab cannot keep showing the
    // stale badge until the next manual recheck. All self
    // spellings: a result cached under a sibling copy's path
    // is the same plugin update.
    NSMutableSet<NSString *> *selfPaths = [NSMutableSet setWithObjects:
        relativePath, @"LCAppUpdater.dylib",
        @"global/LCAppUpdater.dylib",
        @"UIAddOns/LCAppUpdater.dylib", nil];
    NSString *movedSelf = [self movedSelfRelativePath];
    if (movedSelf.length) {
        [selfPaths addObject:movedSelf];
    }
    for (NSString *path in selfPaths) {
        [self discardCachedUpdateResultsForRelativePath:path];
        [self discardCachedUpdateResultsForRelativePath:
            [path stringByAppendingString:@".disabled"]];
    }
}

- (void)autoMatchSHAForItem:(LCUpdaterTweakItem *)item
                 completion:(void (^)(BOOL, NSString *))completion {
    __block BOOL operationClaimed = NO;
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        if (operationClaimed) {
            operationClaimed = NO;
            [self releaseOperationKeys:@[item.relativePath]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message);
            }
        });
    };
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        done(NO, multiLCError.localizedDescription);
        return;
    }
    if (!item || item.isFolder || item.isFramework || item.isTweakLoader ||
        item.isSelfPlugin) {
        done(NO, LCLocalized(@"Unknown Error"));
        return;
    }
    if (![self claimOperationKeys:@[item.relativePath]]) {
        done(NO, LCLocalized(@"Another operation is in progress. Please try again later."));
        return;
    }
    operationClaimed = YES;
    LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
    if (!source || (![source.kind isEqualToString:@"direct"] && ![source.kind isEqualToString:@"deb"])) {
        done(NO, LCLocalized(@"Not a direct or .deb update source."));
        return;
    }
    NSURL *url = LCSafeURL(source.urlString, nil);
    if (!LCTweakURLIsWeb(url)) {
        done(NO, LCLocalized(@"That is not a valid URL."));
        return;
    }
    if (LCTweakURLIsPublicHTTP(url)) {
        done(NO, LCTweakPublicHTTPMessage());
        return;
    }
    if (LCTweakURLIsLocalHTTP(url)) {
        LCTweakLogLocalHTTP(url, @"SHA match");
    }
    [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:url accept:@"*/*" completion:^(NSData *data, NSInteger status, NSError *error) {
        if (error || status >= 400 || !data.length) {
            done(NO, LCUpdaterLocalizedErrorMessage(error) ?: LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status));
            return;
        }
        NSString *sha = nil;
        if ([source.kind isEqualToString:@"direct"]) {
            if (!LCUpdaterDataIsMachODylib(data)) {
                done(NO, LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer."));
                return;
            }
            sha = LCSHA256HexOfData(data);
        } else {
            // deb: mirror the update check — hash the extracted .dylib
            // matching the installed file name, not the .deb itself.
            NSError *debError = nil;
            NSArray<NSString *> *extracted = LCUpdaterDebExtractDylibs(data, &debError);
            if (!extracted) {
                NSString *message = LCUpdaterLocalizedErrorMessage(debError);
                done(NO, message.length ? message : LCLocalized(@"Could not extract the .deb file."));
                return;
            }
            NSString *match = LCTweakMatchedDebDylibPath(
                extracted, item.displayName);
            NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
            if (!match) {
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(NO, LCLocalized(@"This .deb contains no .dylib with the same name as the installed file."));
                return;
            }
            NSData *dylibData = LCTweakReadFileCapped(match,
                kLCTweakMaxExtractedBytes, NO, NO);
            [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
            if (!dylibData.length || !LCUpdaterDataIsMachODylib(dylibData)) {
                done(NO, LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak."));
                return;
            }
            sha = LCSHA256HexOfData(dylibData);
        }
        // Record on the main queue (sharedUpdateResults is main-only).
        // version:nil keeps the recorded version; only the SHA is matched.
        // The payload hash is also noted, so a source saved later for this
        // tweak uses it instead of the patched on-disk hash.
        dispatch_async(dispatch_get_main_queue(), ^{
            LCUpdaterTweakSource *current = [self sourceForRelativePath:item.relativePath];
            if (!current || ![current hasSameIdentityAsSource:source]) {
                done(NO, LCLocalized(@"This tweak's update source changed. Please check for updates again."));
                return;
            }
            NSString *installedPayload = [self originalPayloadHashForRelativePath:item.relativePath];
            if (!LCUpdaterTweakAutoMatchShouldRecordRemoteSHA(installedPayload, sha)) {
                // The remote payload differs from the bytes that installed
                // the current file. Keep that factual baseline so the
                // immediate re-check offers the update instead of treating
                // the installed file as up to date.
                current.installedSHA256 = installedPayload;
                current.headETag = nil;
                current.headLastModified = nil;
                current.headContentLength = nil;
                [self saveSource:current forRelativePath:item.relativePath fillMissingSHA:NO requireExistingFile:NO allowSecondaryInstance:YES];
            } else {
                [self recordInstalledSource:current relativePath:item.relativePath version:nil sha256:sha];
            }
            [self discardCachedUpdateResultsForRelativePath:item.relativePath];
            done(YES, nil);
        });
    }];
}

- (void)prepareUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                  completion:(void (^)(BOOL, NSString *))completion {
    [self prepareUpdateForItem:item updateInfo:info
                     reinstall:NO completion:completion];
}

- (void)prepareUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                   reinstall:(BOOL)reinstall
                  completion:(void (^)(BOOL, NSString *))completion {
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message);
            }
        });
    };
    if (!item || !info || (!info.available && !reinstall)) {
        done(NO, LCLocalized(@"No installable update is available. Check for an update first."));
        return;
    }
    if (![self updateInfo:info
        matchesCurrentSourceForRelativePath:item.relativePath]) {
        done(NO, LCLocalized(@"This tweak's update source changed. Please check for updates again."));
        return;
    }
    if (item.isSelfPlugin) {
        // #34: nothing to pre-download; installInfo: streams the
        // asset and enforces the mandatory SHA-256 digest itself.
        done(YES, nil);
        return;
    }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
    if (LCTweakSourceIsPublicHTTP(source)) {
        done(NO, LCTweakPublicHTTPMessage());
        return;
    }
    // Reinstall of an up-to-date direct/.deb tweak: the
    // check discarded the unchanged payload (HEAD hit or
    // same SHA), so download it again here — otherwise
    // install has no bytes and Reinstall always fails.
    if (reinstall && !info.downloadedData.length &&
        ([source.kind isEqualToString:@"direct"] ||
         [source.kind isEqualToString:@"deb"])) {
        NSURL *url = LCSafeURL(source.urlString, nil);
        if (!LCTweakURLIsWeb(url)) {
            done(NO, LCLocalized(@"That is not a valid URL."));
            return;
        }
        if (LCTweakURLIsPublicHTTP(url)) {
            done(NO, LCTweakPublicHTTPMessage());
            return;
        }
        if (LCTweakURLIsLocalHTTP(url)) {
            LCTweakLogLocalHTTP(url, @"reinstall");
        }
        BOOL debKind = [source.kind isEqualToString:@"deb"];
        [[LCUpdaterSelfUpdate sharedUpdater]
            downloadDataFromURL:url accept:@"*/*"
            completion:^(NSData *data, NSInteger status,
                         NSError *error) {
            if (error || status >= 400 || !data.length) {
                done(NO, LCUpdaterLocalizedErrorMessage(error) ?:
                    LCLocalizedFormat(@"Download failed (HTTP %ld).",
                                      (long)status));
                return;
            }
            if (![self updateInfo:info
                matchesCurrentSourceForRelativePath:
                    item.relativePath]) {
                done(NO, LCLocalized(@"This tweak's update source changed. Please check for updates again."));
                return;
            }
            if (!debKind) {
                if (!LCUpdaterDataIsMachODylib(data)) {
                    done(NO, LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer."));
                    return;
                }
                info.sha256 = LCSHA256HexOfData(data);
                info.size = @(data.length);
                info.downloadedData = data;
                done(YES, nil);
                return;
            }
            NSError *debError = nil;
            NSArray<NSString *> *extracted =
                LCUpdaterDebExtractDylibs(data, &debError);
            if (!extracted) {
                done(NO, LCUpdaterLocalizedErrorMessage(debError) ?:
                    LCLocalized(@"Could not extract the .deb file."));
                return;
            }
            NSString *tempDir = [[extracted.firstObject
                stringByDeletingLastPathComponent] copy];
            NSString *match = LCTweakMatchedDebDylibPath(
                extracted, item.displayName);
            NSData *dylibData = match
                ? LCTweakReadFileCapped(match,
                      kLCTweakMaxExtractedBytes, NO, NO)
                : nil;
            if (!match || !dylibData.length ||
                !LCUpdaterDataIsMachODylib(dylibData)) {
                [[NSFileManager defaultManager]
                    removeItemAtPath:tempDir error:nil];
                done(NO, match
                    ? LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")
                    : LCLocalized(@"This .deb contains no .dylib with the same name as the installed file."));
                return;
            }
            info.sha256 = LCSHA256HexOfData(dylibData);
            info.size = @(dylibData.length);
            info.downloadedData = data;
            info.extractedDylibPaths = @[match];
            info.extractionTempDir = tempDir;
            done(YES, nil);
        }];
        return;
    }
    BOOL githubDebAsset = [source.kind isEqualToString:@"github"] &&
        [source.assetName.lowercaseString hasSuffix:@".deb"];
    if (![source.kind isEqualToString:@"github"] ||
        (info.downloadedData.length &&
         (!githubDebAsset || info.extractedDylibPaths.count))) {
        done(YES, nil);
        return;
    }
    NSURL *assetURL = info.downloadURL;
    if (!assetURL) {
        done(NO, LCLocalized(@"Unable to fetch GitHub Releases."));
        return;
    }
    // The asset URL is payload-controlled: same boundary the
    // self-update installer applies — https GitHub hosts only,
    // so a tampered/misparsed release payload cannot point
    // this download at a private or cleartext URL.
    if (!LCUpdaterGitHubAssetURLAllowed(assetURL)) {
        done(NO, LCLocalized(@"Unable to fetch GitHub Releases."));
        return;
    }
    NSString *accept = info.releaseInfo.apiAssetURL ? @"application/octet-stream" : @"*/*";
    // A GitHub source naming a .deb asset (unified import,
    // Issue #30) downloads the .deb, not a bare .dylib: verify
    // it against the Release metadata, then extract and
    // validate the tweak inside, exactly like a .deb-kind
    // source check does.
    BOOL debAsset = [source.assetName.lowercaseString hasSuffix:@".deb"];
    [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:assetURL accept:accept completion:^(NSData *data, NSInteger status, NSError *error) {
        if (error || status >= 400 || !data.length) {
            done(NO, LCUpdaterLocalizedErrorMessage(error) ?: LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status));
            return;
        }
        if (!debAsset && !LCUpdaterDataIsMachODylib(data)) {
            done(NO, LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer."));
            return;
        }
        if (info.releaseInfo.size && info.releaseInfo.size.longLongValue > 0 &&
            (int64_t)data.length != info.releaseInfo.size.longLongValue) {
            done(NO, LCLocalized(@"The download size does not match the GitHub Release metadata. Replacement was cancelled."));
            return;
        }
        NSString *sha = LCSHA256HexOfData(data);
        if (info.releaseInfo.assetSHA256.length &&
            [sha caseInsensitiveCompare:info.releaseInfo.assetSHA256] != NSOrderedSame) {
            done(NO, LCLocalized(@"The downloaded file does not match the SHA-256 declared by the GitHub Release. Replacement was cancelled."));
            return;
        }
        if (debAsset) {
            NSError *debError = nil;
            NSArray<NSString *> *extracted = LCUpdaterDebExtractDylibs(data, &debError);
            if (!extracted) {
                done(NO, LCUpdaterLocalizedErrorMessage(debError) ?: LCLocalized(@"Could not extract the .deb file."));
                return;
            }
            NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
            NSString *match = LCTweakMatchedDebDylibPath(
                extracted, item.displayName);
            NSData *dylibData = match ? LCTweakReadFileCapped(match,
                kLCTweakMaxExtractedBytes, NO, NO) : nil;
            if (!match) {
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(NO, LCLocalized(@"This .deb contains no .dylib with the same name as the installed file."));
                return;
            }
            if (!dylibData.length || !LCUpdaterDataIsMachODylib(dylibData)) {
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(NO, LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak."));
                return;
            }
            // Kept until the install runs (which removes it) or
            // the cached result is replaced/discarded by the UI,
            // same as a .deb-kind check. Only the confirmed
            // item's dylib, never the whole multi-dylib .deb.
            info.extractedDylibPaths = @[match];
            info.extractionTempDir = tempDir;
        }
        // The source may have been rebound while downloading:
        // never attach these bytes to a result the install
        // would then record against the new source.
        if (![self updateInfo:info
            matchesCurrentSourceForRelativePath:item.relativePath]) {
            if (debAsset && info.extractionTempDir.length) {
                [[NSFileManager defaultManager]
                    removeItemAtPath:info.extractionTempDir error:nil];
                info.extractionTempDir = nil;
                info.extractedDylibPaths = nil;
            }
            done(NO, LCLocalized(@"This tweak's update source changed. Please check for updates again."));
            return;
        }
        // Keep the verified bytes on the (pinned) result: cancel at the
        // confirm sheet keeps them, the next attempt reuses them.
        info.downloadedData = data;
        done(YES, nil);
    }];
}

- (void)installUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                  completion:(void (^)(BOOL, NSString *, BOOL))completion {
    [self installUpdateForItem:item updateInfo:info
                     reinstall:NO completion:completion];
}

- (void)installUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                   reinstall:(BOOL)reinstall
                  completion:(void (^)(BOOL, NSString *, BOOL))completion {
    [self installUpdateForItem:item
                    updateInfo:info
                     reinstall:reinstall
              operationClaimed:NO
                    completion:completion];
}

- (void)installUpdateForItem:(LCUpdaterTweakItem *)item
                  updateInfo:(LCUpdaterTweakUpdateInfo *)info
                   reinstall:(BOOL)reinstall
            operationClaimed:(BOOL)operationClaimed
                  completion:(void (^)(BOOL, NSString *, BOOL))completion {
    __block BOOL claimHeld = operationClaimed;
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        if (claimHeld) {
            claimHeld = NO;
            [self releaseOperationKeys:@[item.relativePath]];
        }
        if (item) {
            LCUpdaterLog(@"Install %@: %@", item.displayName, ok ? @"succeeded" : (message ?: @"failed"));
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message, restart);
            }
        });
    };
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        done(NO, multiLCError.localizedDescription, NO);
        return;
    }
    if (!item || !info || (!info.available && !reinstall) ||
        item.isTweakLoader ||
        [item.displayName.lowercaseString isEqualToString:@"tweakloader.dylib"]) {
        done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
        return;
    }
    // Refuse a result checked against a source that has since
    // been rebound: installing A's bytes and recording them
    // against B corrupts B's version/SHA baseline.
    if (![self updateInfo:info
        matchesCurrentSourceForRelativePath:item.relativePath]) {
        done(NO, LCLocalized(@"This tweak's update source changed. Please check for updates again."), NO);
        return;
    }
    BOOL needsRestart = item.isGlobal;
    if (item.isSelfPlugin) {
        // #34: install through the self-update pipeline (mandatory
        // SHA-256 digest, on-disk streaming, backup/rollback), not
        // the generic tweak replace.
        if (!info.releaseInfo) {
            done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
            return;
        }
        if (!claimHeld &&
            ![self claimOperationKeys:@[item.relativePath]
                          allowBackup:YES]) {
            done(NO, LCLocalized(@"Another operation is in progress. Please try again later."), NO);
            return;
        }
        claimHeld = YES;
        // installInfo downloads async, so its pre-replace
        // backup cannot present this claim's token and will
        // be refused as external. Take the backup now, under
        // the token, while the claim freezes the file; the
        // later attempt then has nothing new to copy.
        NSString *selfPath = [self validatedFullPathForItem:item];
        if (selfPath) {
            [self withBackupAuthorizationForRelativePath:
                      item.relativePath
                                                   block:^{
                [self backupDylibAtDestination:selfPath];
            }];
        }
        [[LCUpdaterSelfUpdate sharedUpdater] installInfo:info.releaseInfo
                                               reinstall:reinstall
                                                progress:nil
                                              completion:^(BOOL success,
                                                           NSString *message,
                                                           BOOL restart) {
            done(success, message, restart);
        }];
        return;
    }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
    if (LCTweakSourceIsPublicHTTP(source)) {
        // A result cached before this policy (or against a
        // restored public-http binding) must not install
        // cleartext-fetched bytes without a fresh check.
        done(NO, LCTweakPublicHTTPMessage(), NO);
        return;
    }
    // A GitHub source naming a .deb asset installs through the
    // extracted-dylib path below, like a .deb-kind source.
    BOOL githubDebAsset = [source.kind isEqualToString:@"github"] &&
        [source.assetName.lowercaseString hasSuffix:@".deb"];
    BOOL debInstall = [source.kind isEqualToString:@"deb"] || githubDebAsset;
    // The .deb path claims every destination it touches in
    // installExtractedDylibs; single-file paths claim here.
    if (!debInstall && !claimHeld) {
        if (![self claimOperationKeys:@[item.relativePath]
                          allowBackup:YES]) {
            done(NO, LCLocalized(@"Another operation is in progress. Please try again later."), NO);
            return;
        }
        claimHeld = YES;
    }
    NSString *fullPath = debInstall ? nil
        : [self validatedFullPathForItem:item];
    if (!debInstall && !fullPath) {
        done(NO, LCLocalized(@"The tweak file to replace was not found."), NO);
        return;
    }
    if ([source.kind isEqualToString:@"github"] && !githubDebAsset) {
        if (!info.downloadedData.length) {
            // Back-compat path (no prepare step): download, then retry.
            [self prepareUpdateForItem:item updateInfo:info
                             reinstall:reinstall
                            completion:^(BOOL prepared, NSString *message) {
                if (!prepared) {
                    done(NO, message, NO);
                    return;
                }
                [self installUpdateForItem:item updateInfo:info reinstall:reinstall operationClaimed:claimHeld completion:completion];
            }];
            return;
        }
        NSData *data = info.downloadedData;
        NSString *sha = LCSHA256HexOfData(data);
        [self installDylibData:data
                 toDestination:fullPath
                  relativePath:item.relativePath
                  versionLabel:info.version
                                                 needsRestart:needsRestart
                                                   completion:^(BOOL success, NSString *message, BOOL restart) {
            if (success &&
                [self updateInfo:info
                    matchesCurrentSourceForRelativePath:item.relativePath]) {
                [self recordInstalledSource:source relativePath:item.relativePath version:info.version sha256:sha];
            } else if (success) {
                // Rebound mid-install: keep the payload hash,
                // never write A's version onto B's entry.
                [self noteOriginalPayloadHash:sha
                              forRelativePath:item.relativePath];
                [self discardCachedUpdateResultsForRelativePath:item.relativePath];
            }
            done(success, message, restart);
        }];
        return;
    }
    if ([source.kind isEqualToString:@"direct"]) {
        NSData *data = info.downloadedData;
        if (!data.length) {
            // Reinstall (or a payload lost since check):
            // prepare re-downloads, then retry once.
            [self prepareUpdateForItem:item updateInfo:info
                             reinstall:YES
                            completion:^(BOOL prepared, NSString *message) {
                if (!prepared || !info.downloadedData.length) {
                    done(NO, message ?: LCLocalized(@"No installable update is available. Check for an update first."), NO);
                    return;
                }
                [self installUpdateForItem:item updateInfo:info reinstall:reinstall operationClaimed:claimHeld completion:completion];
            }];
            return;
        }
        [self installDylibData:data
                 toDestination:fullPath
                  relativePath:item.relativePath
                  versionLabel:nil
                                                 needsRestart:needsRestart
                                                   completion:^(BOOL success, NSString *message, BOOL restart) {
            if (success &&
                [self updateInfo:info
                    matchesCurrentSourceForRelativePath:item.relativePath]) {
                [self recordInstalledSource:source relativePath:item.relativePath version:nil sha256:info.sha256];
            } else if (success) {
                [self noteOriginalPayloadHash:info.sha256
                              forRelativePath:item.relativePath];
                [self discardCachedUpdateResultsForRelativePath:item.relativePath];
            }
            done(success, message, restart);
        }];
        return;
    }
    if ([source.kind isEqualToString:@"deb"] || githubDebAsset) {
        NSArray<NSString *> *extracted = info.extractedDylibPaths;
        if (extracted.count == 0) {
            // Back-compat / reinstall path (no prepare step,
            // or the unchanged .deb was discarded): download,
            // extract, then retry once.
            [self prepareUpdateForItem:item updateInfo:info
                             reinstall:YES
                            completion:^(BOOL prepared, NSString *message) {
                if (!prepared || !info.extractedDylibPaths.count) {
                    done(NO, message ?: LCLocalized(@"No installable update is available. Check for an update first."), NO);
                    return;
                }
                [self installUpdateForItem:item updateInfo:info reinstall:reinstall operationClaimed:claimHeld completion:completion];
            }];
            return;
        }
        NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
        NSString *folder = [item.relativePath stringByDeletingLastPathComponent];
        NSString *root = [self tweaksRootPath];
        // Single-tweak update: install only the dylib matching
        // the confirmed item (or the sole member). Other
        // members of a multi-dylib .deb were never confirmed
        // for this item and must not be installed or recorded.
        NSString *match = LCTweakMatchedDebDylibPath(
            extracted, item.displayName);
        if (!match) {
            [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
            done(NO, LCLocalized(@"This .deb contains no .dylib with the same name as the installed file."), NO);
            return;
        }
        [self installExtractedDylibs:@[match]
                              folder:folder
                                root:root
                              source:source
                  targetRelativePath:item.relativePath
                       needsRestart:needsRestart
                          completion:^(NSUInteger installedCount, NSError *installError) {
            [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
            if (installError) {
                done(NO, LCUpdaterLocalizedErrorMessage(installError), NO);
                return;
            }
            if (githubDebAsset &&
                [self updateInfo:info
                    matchesCurrentSourceForRelativePath:item.relativePath]) {
                // The extracted installer recorded each dylib's
                // own hash; the GitHub check compares the .deb
                // asset's digest and tag version, so record
                // those for the bound tweak or the next check
                // would offer this same Release again.
                NSString *debSHA = info.releaseInfo.assetSHA256.length
                    ? info.releaseInfo.assetSHA256
                    : LCSHA256HexOfData(info.downloadedData);
                [self recordInstalledSource:source
                             relativePath:item.relativePath
                                  version:info.version
                                   sha256:debSHA];
            }
            NSString *message = installedCount == 1
                ? LCLocalizedFormat(@"Updated to %@ and signed.",
                      githubDebAsset && info.version.length
                          ? info.version : LCLocalized(@"new version"))
                : LCLocalizedFormat(@"Tweaks updated and signed: %lu.", (unsigned long)installedCount);
            // Sentence separator: English needs the space, Chinese not.
            NSString *separator = LCUpdaterUsesEnglish() ? @" " : @"";
            if (!needsRestart) {
                message = [message stringByAppendingFormat:@"%@%@", separator,
                           LCLocalized(@"Takes effect the next time the app launches.")];
            } else {
                message = [message stringByAppendingFormat:@"%@%@", separator,
                           LCLocalized(@"Restart LiveContainer to take effect.")];
            }
            done(YES, message, needsRestart);
        }];
        return;
    }
    done(NO, LCTweakError(LCLocalized(@"Unknown update source type.")).localizedDescription, NO);
}

// Installer for the dylibs extracted from one .deb.
// targetRelativePath (nil for imports): when updating one selected tweak
// from a single-dylib .deb, install to that item's actual path (#4).
// All destinations are resolved and validated before anything
// installs, claimed against concurrent operations, and
// journaled: a failure partway rolls every earlier member
// back instead of leaving a partial, half-recorded install.
- (void)installExtractedDylibs:(NSArray<NSString *> *)paths
                        folder:(NSString *)folder
                          root:(NSString *)root
                        source:(LCUpdaterTweakSource *)source
            targetRelativePath:(nullable NSString *)targetRelativePath
                 needsRestart:(BOOL)needsRestart
                    completion:(void (^)(NSUInteger installedCount, NSError * _Nullable error))completion {
    // Preflight reads every member whole; off the caller's
    // (main) queue, like prepareDebData:.
    if ([NSThread isMainThread]) {
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
            [self installExtractedDylibs:paths
                                  folder:folder
                                    root:root
                                  source:source
                      targetRelativePath:targetRelativePath
                           needsRestart:needsRestart
                              completion:completion];
        });
        return;
    }
    void (^fail)(NSError *) = ^(NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(0, error);
            }
        });
    };
    if (!root.length || !LCTweakImportFolderIsValid(folder)) {
        fail(LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    if (targetRelativePath.length && paths.count != 1) {
        // A targeted (single-tweak) update installs exactly
        // the one matched dylib; callers filter first. Refuse
        // a whole multi-dylib .deb here so no future caller
        // can reintroduce installing unconfirmed members.
        fail(LCTweakError(LCLocalized(@"This .deb contains no .dylib with the same name as the installed file.")));
        return;
    }
    // Same-root twins ("Foo.dylib" + extractor-renamed
    // "Foo-2.dylib") must never both install enabled; the
    // plan path dedupes and prompts, this installer refuses.
    NSArray<NSString *> *duplicateMembers = nil;
    (void)LCTweakDebMembersDeduped(paths, &duplicateMembers);
    if (duplicateMembers.count) {
        fail(LCTweakError(LCLocalized(
            @"A file with the same name already exists.")));
        return;
    }
    // Preflight: resolve every destination first. A loader /
    // self / hidden / invalid member, a duplicate destination,
    // or a stale target fails the whole install before any
    // file is touched.
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    NSMutableSet<NSString *> *seenDestinations = [NSMutableSet set];
    NSArray<LCUpdaterTweakItem *> *folderItems = folder.length
        ? [self scanFolderItems:folder] : [self scanRootItems];
    // Cross-scope duplicates (global/ vs per-app) need
    // every folder, like prepareDebData:.
    NSArray<LCUpdaterTweakItem *> *allItems =
        [self scanAllTweakItems];
    for (NSUInteger index = 0; index < paths.count; index++) {
        NSString *path = paths[index];
        NSString *fileName = [path lastPathComponent];
        if (!LCTweakImportFileNameIsValid(fileName)) {
            fail(LCTweakError(LCLocalized(
                [fileName.lowercaseString isEqualToString:@"tweakloader.dylib"]
                    ? @"TweakLoader.dylib is LiveContainer's built-in loader and cannot be installed from a .deb."
                    : @"This .deb contains a file that cannot be installed as a tweak.")));
            return;
        }
        NSData *data = LCTweakReadFileCapped(path,
                kLCTweakMaxExtractedBytes, NO, NO);
        if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
            fail(LCTweakError(LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")));
            return;
        }
        NSString *relativePath = [folder isEqualToString:@""]
            ? fileName
            : [folder stringByAppendingFormat:@"/%@", fileName];
        NSString *destination =
            [root stringByAppendingPathComponent:relativePath];
        BOOL exists = NO;
        // #4: when updating one selected tweak from a
        // single-dylib .deb, install to the selected item's
        // actual path (renamed / conflict-pair safe).
        BOOL targetUsed = NO;
        BOOL destinationEnabled = YES;
        if (index == 0 && paths.count == 1 &&
            targetRelativePath.length > 0) {
            NSString *targetBase =
                [targetRelativePath lastPathComponent].lowercaseString;
            NSString *targetStem = [targetBase hasSuffix:@".disabled"]
                ? [targetBase substringToIndex:targetBase.length - 9]
                : targetBase;
            if (!LCTweakRelativePathIsSafe(targetRelativePath) ||
                ![targetStem hasSuffix:@".dylib"] ||
                LCTweakNameIsLoaderOrSelf(targetStem)) {
                fail(LCTweakError(LCLocalized(@"The tweak file to replace was not found.")));
                return;
            }
            // Resolve through the scanned item and
            // validatedFullPathForItem:, like every other
            // replace target: lstat on the final component
            // alone let an intermediate symlink folder
            // ("Link/Foo.dylib", Link -> outside the root)
            // redirect the install outside the Tweaks root.
            NSString *targetFolder =
                [targetRelativePath stringByDeletingLastPathComponent];
            NSArray<LCUpdaterTweakItem *> *targetItems =
                [targetFolder isEqualToString:folder]
                    ? folderItems
                    : (targetFolder.length
                           ? [self scanFolderItems:targetFolder]
                           : [self scanRootItems]);
            LCUpdaterTweakItem *targetItem = nil;
            for (LCUpdaterTweakItem *candidate in targetItems) {
                if (!candidate.isFolder && !candidate.isFramework &&
                    [LCTweakNameKey(candidate.relativePath)
                        isEqualToString:
                            LCTweakNameKey(targetRelativePath)]) {
                    targetItem = candidate;
                    break;
                }
            }
            NSString *targetDestination = targetItem &&
                    !targetItem.isTweakLoader &&
                    !targetItem.isSelfPlugin
                ? [self validatedFullPathForItem:targetItem] : nil;
            if (!targetDestination) {
                fail(LCTweakError(LCLocalized(@"The tweak file to replace was not found.")));
                return;
            }
            destination = targetDestination;
            relativePath = targetItem.relativePath;
            destinationEnabled = targetItem.isEnabled;
            exists = YES;
            targetUsed = YES;
        }
        if (!targetUsed) {
            // Match the actual existing copy: a disabled-only
            // copy is replaced in place; a conflict pair
            // replaces the ENABLED copy.
            LCUpdaterTweakItem *enabledCopy = nil;
            LCUpdaterTweakItem *disabledCopy = nil;
            for (LCUpdaterTweakItem *candidate in folderItems) {
                if (candidate.isFolder || candidate.isFramework ||
                    candidate.isTweakLoader || candidate.isSelfPlugin ||
                    ![LCTweakNameKey(candidate.displayName)
                        isEqualToString:LCTweakNameKey(fileName)]) {
                    continue;
                }
                if (candidate.isEnabled) {
                    enabledCopy = enabledCopy ?: candidate;
                } else {
                    disabledCopy = disabledCopy ?: candidate;
                }
            }
            LCUpdaterTweakItem *matched = nil;
            switch (LCUpdaterExistingCopyTargetForState(
                        enabledCopy != nil, disabledCopy != nil)) {
                case LCUpdaterExistingCopyTargetEnabled:
                case LCUpdaterExistingCopyTargetConflictEnabled:
                    matched = enabledCopy;
                    break;
                case LCUpdaterExistingCopyTargetDisabled:
                    matched = disabledCopy;
                    break;
                case LCUpdaterExistingCopyTargetNone:
                    break;
            }
            if (matched) {
                NSString *matchedPath =
                    [self validatedFullPathForItem:matched];
                if (!matchedPath) {
                    fail(LCTweakError(LCLocalized(@"The tweak file to replace was not found.")));
                    return;
                }
                destination = matchedPath;
                relativePath = matched.relativePath;
                destinationEnabled = matched.isEnabled;
                exists = YES;
            } else {
                struct stat destStat;
                if (lstat(destination.fileSystemRepresentation,
                          &destStat) == 0 ||
                    lstat([destination stringByAppendingString:@".disabled"]
                              .fileSystemRepresentation,
                          &destStat) == 0) {
                    fail(LCTweakError(LCLocalized(@"A file with the same name already exists.")));
                    return;
                }
            }
        }
        if (destinationEnabled &&
            [self enabledDuplicateItemsForMemberName:fileName
                                     destinationPath:relativePath
                                              source:source
                                           assetName:nil
                                          amongItems:allItems
                                       excludedPaths:[NSSet set]].count) {
            // Enabled duplicate in an overlapping scope
            // (same folder, or global/ vs per-app): no card
            // on this path, so refuse instead of silently
            // double-loading the tweak.
            fail(LCTweakError(LCLocalized(
                @"A file with the same name already exists.")));
            return;
        }
        NSString *destinationKey = LCTweakNameKey(destination);
        if ([seenDestinations containsObject:destinationKey]) {
            fail(LCTweakError(LCLocalized(@"This .deb contains a file that cannot be installed as a tweak.")));
            return;
        }
        [seenDestinations addObject:destinationKey];
        [entries addObject:@{
            @"path": path,
            @"fileName": fileName,
            @"destination": destination,
            @"relativePath": relativePath,
            @"exists": @(exists),
        }];
    }
    NSMutableArray<NSString *> *claimPaths = [NSMutableArray array];
    NSMutableArray<NSString *> *destinations = [NSMutableArray array];
    for (NSDictionary *entry in entries) {
        [claimPaths addObject:entry[@"relativePath"]];
        [destinations addObject:entry[@"destination"]];
    }
    if (![self claimOperationKeys:claimPaths allowBackup:YES]) {
        fail(LCTweakError(LCLocalized(@"Another operation is in progress. Please try again later.")));
        return;
    }
    // Revalidate inside the claim: preflight ran unclaimed, so
    // an existing destination could have been swapped for a
    // symlink (or a directory) since it was checked.
    for (NSDictionary *entry in entries) {
        if (![entry[@"exists"] boolValue]) {
            continue;
        }
        struct stat entryStat;
        if (!LCTweakPathHasNoSymlinkComponents(
                root, entry[@"relativePath"]) ||
            lstat([entry[@"destination"] fileSystemRepresentation],
                  &entryStat) != 0 ||
            !S_ISREG(entryStat.st_mode)) {
            [self releaseOperationKeys:claimPaths];
            fail(LCTweakError(LCLocalized(
                @"The tweak file to replace was not found.")));
            return;
        }
    }
    // Journal snapshot copies every destination: keep that
    // file IO off the caller's (main) queue. The claim above
    // is already held, so nothing can race the snapshot.
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *journal =
            [self journalSnapshotForDestinations:destinations];
        if (!journal) {
            [self releaseOperationKeys:claimPaths];
            fail(LCTweakError(LCLocalized(@"Unable to back up the current tweak. Update cancelled.")));
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installExtractedEntriesWithJournal:journal
                                             entries:entries
                                              folder:folder
                                              source:source
                                targetRelativePath:targetRelativePath
                                      needsRestart:needsRestart
                                         claimPaths:claimPaths
                                         completion:completion];
        });
    });
}

- (void)installExtractedEntriesWithJournal:(NSDictionary *)journal
                                   entries:(NSArray<NSDictionary *> *)entries
                                    folder:(NSString *)folder
                                    source:(LCUpdaterTweakSource *)source
                      targetRelativePath:(nullable NSString *)targetRelativePath
                            needsRestart:(BOOL)needsRestart
                               claimPaths:(NSArray<NSString *> *)claimPaths
                               completion:(void (^)(NSUInteger, NSError *))completion {
    NSMutableArray<void (^)(void)> *pendingRecords =
        [NSMutableArray array];
    NSMutableArray<NSString *> *importedPaths = [NSMutableArray array];
    [self installExtractedEntries:entries
                            index:0
                           folder:folder
                           source:source
               targetRelativePath:targetRelativePath
                    needsRestart:needsRestart
                   pendingRecords:pendingRecords
                    importedPaths:importedPaths
                          success:0
                       completion:^(NSUInteger installedCount,
                                    NSError *entryError) {
        __block NSError *installError = entryError;
        // Marker fsync, registry recording (streaming
        // hash in saveSource) and journal discard are
        // synchronous file IO on what was the main queue.
        // Whole finish segment runs off-main; the error
        // branch hops again for rollback, and completion
        // is still delivered on main below.
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
        // Committed marker BEFORE registry recording: a crash
        // after recording but before the marker rolled the
        // finished install back over its own registry entry.
        // Marker first, a crash leaves new files with the old
        // registry (next check re-offers), never the reverse.
        // A marker that cannot be written fails the install
        // into the rollback path below, unrecorded.
        if (!installError &&
            ![self markJournalCommitted:journal]) {
            installError = LCTweakError(LCLocalized(
                @"Unable to back up the current tweak. Update cancelled."));
        }
        if (installError) {
            // Rollback rewrites every destination: off the
            // main queue, claim held until it finishes.
            dispatch_async(dispatch_get_global_queue(
                               QOS_CLASS_USER_INITIATED, 0), ^{
                BOOL rolledBack = [self rollbackJournal:journal];
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (NSString *imported in importedPaths) {
                        [self removeOriginalHashesWithPrefix:imported];
                        [self discardCachedUpdateResultsForRelativePath:imported];
                    }
                    [self releaseOperationKeys:claimPaths];
                    NSError *error = rolledBack ? installError
                        : LCTweakError([NSString stringWithFormat:@"%@ %@",
                              LCUpdaterLocalizedErrorMessage(installError) ?: @"",
                              LCLocalized(@"Automatic signing failed and rollback did not succeed.")]);
                    if (completion) {
                        completion(0, error);
                    }
                });
            });
            return;
        }
        // Every member landed and the journal is committed:
        // only now record registry state, then discard.
        for (void (^record)(void) in pendingRecords) {
            record();
        }
        [self discardJournal:journal];
        [self releaseOperationKeys:claimPaths];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(installedCount, nil);
            }
        });
        });
    }];
}

- (void)installExtractedEntries:(NSArray<NSDictionary *> *)entries
                          index:(NSUInteger)index
                         folder:(NSString *)folder
                         source:(LCUpdaterTweakSource *)source
             targetRelativePath:(nullable NSString *)targetRelativePath
                  needsRestart:(BOOL)needsRestart
                 pendingRecords:(NSMutableArray<void (^)(void)> *)pendingRecords
                  importedPaths:(NSMutableArray<NSString *> *)importedPaths
                        success:(NSUInteger)successCount
                     completion:(void (^)(NSUInteger, NSError *))completion {
    if (index >= entries.count) {
        completion(successCount, nil);
        return;
    }
    NSDictionary *entry = entries[index];
    NSString *relativePath = entry[@"relativePath"];
    // Member read + hash off the main queue; the install
    // step itself stays on main, as before.
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *data = LCTweakReadFileCapped(entry[@"path"],
                    kLCTweakMaxExtractedBytes, NO, NO);
        NSString *sha = data.length
            ? LCSHA256HexOfData(data) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        completion(successCount, LCTweakError(LCLocalized(
            @"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")));
        return;
    }
    void (^record)(void) = ^{
        // Rebound mid-install: keep the payload hash, never
        // write the old source's entry over the new binding.
        LCUpdaterTweakSource *current = targetRelativePath.length
            ? [self sourceForRelativePath:targetRelativePath] : source;
        if (source && targetRelativePath.length &&
            ![current hasSameIdentityAsSource:source]) {
            [self noteOriginalPayloadHash:sha
                          forRelativePath:relativePath];
            [self noteDebMemberName:entry[@"fileName"]
                  forRelativePath:relativePath];
            return;
        }
        [self recordInstalledSource:source
                     relativePath:relativePath
                          version:nil
                           sha256:sha];
        [self noteDebMemberName:entry[@"fileName"]
              forRelativePath:relativePath];
    };
    void (^next)(NSError *) = ^(NSError *error) {
        if (error) {
            completion(successCount, error);
            return;
        }
        [pendingRecords addObject:record];
        [self installExtractedEntries:entries
                                index:index + 1
                               folder:folder
                               source:source
                   targetRelativePath:targetRelativePath
                        needsRestart:needsRestart
                       pendingRecords:pendingRecords
                        importedPaths:importedPaths
                              success:successCount + 1
                           completion:completion];
    };
    if ([entry[@"exists"] boolValue]) {
        [self installDylibData:data
                 toDestination:entry[@"destination"]
                  relativePath:entry[@"relativePath"]
                  versionLabel:nil
                needsRestart:needsRestart
                  completion:^(BOOL ok, NSString *message,
                               __unused BOOL restart) {
            next(ok ? nil : LCTweakError(message));
        }];
        return;
    }
    [self importDylibData:data
                 fileName:entry[@"fileName"]
               intoFolder:folder.length ? folder : nil
           claimOperation:NO
               completion:^(LCUpdaterTweakItem *newItem,
                            NSError *importError) {
        if (newItem) {
            [importedPaths addObject:relativePath];
        }
        // In a multi install an unsigned member is a failure:
        // the journal rolls the whole set back rather than
        // leaving a partial install behind.
        next(newItem && !importError ? nil
             : (importError ?: LCTweakError(LCLocalized(@"Unknown Error"))));
    }];
        });
    });
}

// ---------------------------------------------------------------------------
// Import
// ---------------------------------------------------------------------------

/// Plain tweak file name for an import destination: no path
/// separators or traversal, no leading dot (scans skip dotfiles,
/// so the import would be invisible), a .dylib suffix, and never
/// LiveContainer's own loader (the .deb paths already refuse it;
/// a direct/GitHub/local import must not replace it either).
static BOOL LCTweakImportFileNameIsValid(NSString *fileName) {
    return fileName.length > @".dylib".length &&
        ![fileName hasPrefix:@"."] &&
        [fileName rangeOfString:@"/"].location == NSNotFound &&
        [fileName.lowercaseString hasSuffix:@".dylib"] &&
        !LCTweakNameIsLoaderOrSelf(fileName);
}

/// Folder for an import destination, relative to the Tweaks
/// root: nil/empty is the root; every component must be a plain
/// visible name (no "..", ".", absolute or empty components).
static BOOL LCTweakImportFolderIsValid(NSString *folder) {
    if (!folder.length) {
        return YES;
    }
    if ([folder hasPrefix:@"/"]) {
        return NO;
    }
    for (NSString *component in
         [folder componentsSeparatedByString:@"/"]) {
        if (!component.length || [component hasPrefix:@"."]) {
            return NO;
        }
    }
    return YES;
}

- (void)importDylibData:(NSData *)data
               fileName:(NSString *)fileName
             intoFolder:(NSString *)relativeFolderPath
             completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
    // Public entry: nil/empty folder is Global — global/
    // on new LC (root dylibs never load there), root on
    // old LC. The claimOperation: variant stays literal:
    // internal .deb installs pass the target's real
    // folder, root included, for in-place updates.
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(nil, multiLCError);
            }
        });
        return;
    }
    [self importDylibData:data
                 fileName:fileName
               intoFolder:[self normalizedImportFolder:
                               relativeFolderPath]
           claimOperation:YES
               completion:completion];
}

- (void)importDylibData:(NSData *)data
               fileName:(NSString *)fileName
             intoFolder:(NSString *)relativeFolderPath
         claimOperation:(BOOL)claim
             completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
    // Write + rpath patch + re-read is synchronous file IO
    // over the whole payload; off the caller's (main) queue.
    if ([NSThread isMainThread]) {
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
            [self importDylibData:data
                         fileName:fileName
                       intoFolder:relativeFolderPath
                   claimOperation:claim
                       completion:completion];
        });
        return;
    }
    NSString *relativePath = relativeFolderPath.length
        ? [relativeFolderPath stringByAppendingFormat:@"/%@", fileName ?: @""]
        : (fileName ?: @"");
    __block BOOL operationClaimed = NO;
    void (^done)(LCUpdaterTweakItem *, NSError *) = ^(LCUpdaterTweakItem *item, NSError *error) {
        if (operationClaimed) {
            operationClaimed = NO;
            [self releaseOperationKeys:@[relativePath]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(item, error);
            }
        });
    };
    if (!LCUpdaterIsHostUI()) {
        done(nil, LCTweakError(LCLocalized(@"Please import the tweak from the LiveContainer main screen.")));
        return;
    }
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        done(nil, LCTweakError(LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer.")));
        return;
    }
    if (!LCTweakImportFileNameIsValid(fileName) ||
        !LCTweakImportFolderIsValid(relativeFolderPath)) {
        done(nil, LCTweakError(LCLocalized(@"Enter a valid new name (no / allowed).")));
        return;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        done(nil, LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    // Claim before the exists check: two same-name imports
    // both passed it and the second atomic write overwrote
    // the first while both signed and recorded hashes.
    if (claim) {
        if (![self claimOperationKeys:@[relativePath]]) {
            done(nil, LCTweakError(LCLocalized(@"Another operation is in progress. Please try again later.")));
            return;
        }
        operationClaimed = YES;
    }
    NSString *directory = relativeFolderPath.length ? [root stringByAppendingPathComponent:relativeFolderPath] : root;
    // A symlinked folder component would redirect the import
    // outside the Tweaks root. Create/check component by
    // component (single mkdir, re-judged after) instead of
    // createDirectory intermediates through an unchecked
    // chain (m14).
    if (!LCTweakEnsureParentDirectory(root,
                                      relativeFolderPath ?: @"") ||
        (relativeFolderPath.length &&
         !LCTweakPathHasNoSymlinkComponents(
             root, relativeFolderPath))) {
        done(nil, LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    NSString *destination = [directory stringByAppendingPathComponent:fileName];
    // A disabled copy counts as existing: importing an enabled
    // twin beside it would silently create a conflict pair.
    // Callers offer enable/replace before reaching here.
    // lstat, not fileExists: a dangling symlink twin is still
    // a twin (fileExists follows the link and misses it).
    struct stat destinationStat;
    if (lstat(destination.fileSystemRepresentation,
              &destinationStat) == 0 ||
        lstat([destination stringByAppendingString:@".disabled"]
                  .fileSystemRepresentation,
              &destinationStat) == 0) {
        done(nil, LCTweakError(LCLocalized(@"A file with the same name already exists.")));
        return;
    }
    if (claim &&
        [self enabledDuplicateItemsForMemberName:fileName
                                 destinationPath:relativePath
                                          source:nil
                                       assetName:nil
                                      amongItems:
                                          [self scanAllTweakItems]
                                   excludedPaths:[NSSet set]].count) {
        // Fresh enabled install beside an enabled copy in
        // an overlapping scope (global/ vs per-app): the
        // folder-local duplicate card cannot see it, and
        // installing would double-load with no prompt.
        // Internal .deb installs (claim:NO) already ran
        // the plan's delete-duplicates card.
        done(nil, LCTweakError(LCLocalized(@"A file with the same name already exists.")));
        return;
    }
    // A05: atomic write needs data.length free (temp + rename).
    int64_t freeBytes = LCUpdaterFreeDiskBytesAtPath(directory);
    if (!LCUpdaterFreeSpaceAllowsBytes(freeBytes, freeBytes >= 0,
                                       (int64_t)data.length)) {
        done(nil, LCTweakError(LCLocalized(@"Not enough free space to install this update.")));
        return;
    }
    // Publish by link, not atomic rename: rename would
    // silently overwrite a file created after the exists
    // check above; link fails EEXIST instead.
    NSString *temporary = [directory stringByAppendingPathComponent:
        [NSString stringWithFormat:@".%@.lcimport",
            NSUUID.UUID.UUIDString]];
    NSError *writeError = nil;
    if (![data writeToFile:temporary options:0 error:&writeError]) {
        [[NSFileManager defaultManager] removeItemAtPath:temporary
                                                   error:nil];
        done(nil, writeError ?: LCTweakError(LCLocalized(@"Unable to write the temporary file.")));
        return;
    }
    chmod(temporary.fileSystemRepresentation, 0755);
    struct stat prePatchStat;
    memset(&prePatchStat, 0, sizeof(prePatchStat));
    BOOL prePatchKnown =
        lstat(temporary.fileSystemRepresentation,
              &prePatchStat) == 0;
    LCTweakTryPatchRPath(temporary);
    // Recompute after the patch: it rewrites bytes after
    // the payload validation, so a corrupting patch (or a
    // swap during it) must not publish on the old check.
    struct stat postPatchStat;
    memset(&postPatchStat, 0, sizeof(postPatchStat));
    NSData *patchedData = LCTweakReadFileCapped(
        temporary, kLCTweakMaxDylibBytes, NO, NO);
    if (!prePatchKnown ||
        lstat(temporary.fileSystemRepresentation,
              &postPatchStat) != 0 ||
        !S_ISREG(postPatchStat.st_mode) ||
        postPatchStat.st_nlink != 1 ||
        postPatchStat.st_dev != prePatchStat.st_dev ||
        postPatchStat.st_ino != prePatchStat.st_ino ||
        !patchedData.length ||
        !LCUpdaterDataIsMachODylib(patchedData) ||
        !LCTweakMachODataIsComplete(patchedData)) {
        [[NSFileManager defaultManager] removeItemAtPath:temporary
                                                   error:nil];
        done(nil, LCTweakError(LCLocalized(@"The download is not a valid arm64 Mach-O tweak (it may be a login page or error JSON). Replacement was cancelled to avoid damaging LiveContainer.")));
        return;
    }
    if (link(temporary.fileSystemRepresentation,
             destination.fileSystemRepresentation) != 0) {
        int linkError = errno;
        [[NSFileManager defaultManager] removeItemAtPath:temporary
                                                   error:nil];
        done(nil, LCTweakError(LCLocalized(linkError == EEXIST
            ? @"A file with the same name already exists."
            : @"Unable to write the temporary file.")));
        return;
    }
    [[NSFileManager defaultManager] removeItemAtPath:temporary
                                               error:nil];
    // Record the ORIGINAL payload hash now: the file on disk has just been
    // rpath-patched and is about to be re-signed, so hashing it later
    // would not match the downloaded payload (see saveSource:).
    [self noteOriginalPayloadHash:LCSHA256HexOfData(data) forRelativePath:relativePath];
    LCUpdaterTweakItem *item = [self itemForFileName:fileName fullPath:destination relativePath:relativePath];
    [self signFileURLs:@[[NSURL fileURLWithPath:destination]] completion:^(BOOL success, NSString *message) {
        if (success) {
            done(item, nil);
        } else {
            // The file is imported; only signing failed, like a manual
            // import through LC's Tweaks page (LC signs before launch).
            done(item, LCTweakError(LCLocalizedFormat(@"Imported, but signing failed: %@", message ?: LCLocalized(@"Signing failed."))));
        }
    }];
}

/// Existing enabled/disabled copies of a display name in a
/// folder (case-insensitive), either may be nil.
- (void)existingCopiesInFolder:(nullable NSString *)folder
                   displayName:(NSString *)displayName
                       enabled:(LCUpdaterTweakItem **)enabledOut
                      disabled:(LCUpdaterTweakItem **)disabledOut {
    LCUpdaterTweakItem *enabled = nil;
    LCUpdaterTweakItem *disabled = nil;
    NSArray<LCUpdaterTweakItem *> *items = folder.length
        ? [self scanFolderItems:folder] : [self scanRootItems];
    for (LCUpdaterTweakItem *item in items) {
        if (item.isFolder || item.isFramework || item.isTweakLoader ||
            item.isSelfPlugin ||
            ![LCTweakNameKey(item.displayName)
                isEqualToString:LCTweakNameKey(displayName)]) {
            continue;
        }
        // Root scan on new LC merges global/ items with
        // root strays: the global copy is the loaded one,
        // so it wins the slot over a same-name root stray
        // (replace must update the copy that loads).
        BOOL itemIsGlobal =
            LCUpdaterRelativePathIsInGlobalFolder(
                item.relativePath);
        if (item.isEnabled) {
            if (!enabled || (itemIsGlobal &&
                !LCUpdaterRelativePathIsInGlobalFolder(
                    enabled.relativePath))) {
                enabled = item;
            }
        } else {
            if (!disabled || (itemIsGlobal &&
                !LCUpdaterRelativePathIsInGlobalFolder(
                    disabled.relativePath))) {
                disabled = item;
            }
        }
    }
    // m10: the root scan merges global/ copies with root
    // strays, and each slot independently preferred the
    // global copy — an enabled root stray paired with a
    // disabled global namesake read as one conflict pair,
    // and replace transferred the global copy's binding
    // onto the stray. A pair must share a scope; on
    // mismatch keep the enabled target, drop the disabled
    // half (it is named by its own scan, not this pair).
    if (enabled && disabled &&
        LCUpdaterRelativePathIsInGlobalFolder(
            enabled.relativePath) !=
            LCUpdaterRelativePathIsInGlobalFolder(
                disabled.relativePath)) {
        disabled = nil;
    }
    if (enabledOut) { *enabledOut = enabled; }
    if (disabledOut) { *disabledOut = disabled; }
}

- (void)replaceDylibData:(NSData *)data
              targetItem:(LCUpdaterTweakItem *)targetItem
    conflictDisabledItem:(nullable LCUpdaterTweakItem *)conflictDisabledItem
                  source:(nullable LCUpdaterTweakSource *)source
                 version:(nullable NSString *)version
                  sha256:(nullable NSString *)sha256
              completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
    __block BOOL operationClaimed = NO;
    NSMutableArray<NSString *> *claimPaths = [NSMutableArray array];
    if (targetItem.relativePath.length) {
        [claimPaths addObject:targetItem.relativePath];
    }
    if (conflictDisabledItem.relativePath.length) {
        [claimPaths addObject:conflictDisabledItem.relativePath];
    }
    void (^done)(LCUpdaterTweakItem *, NSError *) =
        ^(LCUpdaterTweakItem *item, NSError *error) {
        if (operationClaimed) {
            operationClaimed = NO;
            [self releaseOperationKeys:claimPaths];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(item, error);
            }
        });
    };
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        done(nil, multiLCError);
        return;
    }
    if (!targetItem || targetItem.isFolder || targetItem.isFramework ||
        targetItem.isTweakLoader || targetItem.isSelfPlugin ||
        [self isSelfPluginRelativePath:targetItem.relativePath] ||
        LCTweakNameIsLoaderOrSelf(targetItem.displayName) ||
        !LCTweakRelativePathIsSafe(targetItem.relativePath)) {
        done(nil, LCTweakError(LCLocalized(
            @"The tweak file to replace was not found.")));
        return;
    }
    if (LCTweakSourceIsPublicHTTP(source)) {
        done(nil, LCTweakError(LCTweakPublicHTTPMessage()));
        return;
    }
    // Claim first (allowBackup for the pipeline's own
    // pre-replace backup), validate inside: the target — and
    // the conflict copy whose binding may transfer — must
    // not be swapped between validation and the replace.
    if (![self claimOperationKeys:claimPaths allowBackup:YES]) {
        done(nil, LCTweakError(LCLocalized(
            @"Another operation is in progress. Please try again later.")));
        return;
    }
    operationClaimed = YES;
    NSString *fullPath = [self validatedFullPathForItem:targetItem];
    if (!fullPath ||
        (conflictDisabledItem &&
         ![self validatedFullPathForItem:conflictDisabledItem])) {
        done(nil, LCTweakError(LCLocalized(
            @"The tweak file to replace was not found.")));
        return;
    }
    if (targetItem.isEnabled) {
        // Enabled duplicate in an overlapping scope (inner
        // asset name or same bound source, global/ vs
        // per-app included): replacing only this copy
        // leaves the tweak double-loaded with no prompt,
        // the single-file form of the .deb duplicate gate.
        NSString *memberName =
            [source.assetName.lowercaseString
                hasSuffix:@".dylib"]
            ? source.assetName : targetItem.displayName;
        NSMutableSet<NSString *> *excluded = [NSMutableSet set];
        if (conflictDisabledItem.relativePath.length) {
            [excluded addObject:LCTweakNameKey(
                conflictDisabledItem.relativePath)];
        }
        if ([self enabledDuplicateItemsForMemberName:memberName
                                     destinationPath:
                                         targetItem.relativePath
                                              source:source
                                           assetName:
                                               source.assetName
                                          amongItems:
                                              [self scanAllTweakItems]
                                       excludedPaths:excluded].count) {
            done(nil, LCTweakError(LCLocalized(
                @"A file with the same name already exists.")));
            return;
        }
    }
    // Capture registry state before the replace: the entry that
    // must move to the new bytes (and, in a conflict pair, the
    // binding that may sit on the disabled copy).
    LCUpdaterTweakSource *existingSource =
        [self sourceForRelativePath:targetItem.relativePath];
    LCUpdaterTweakSource *conflictSource = conflictDisabledItem
        ? [self sourceForRelativePath:conflictDisabledItem.relativePath]
        : nil;
    NSString *payloadSHA = LCSHA256HexOfData(data);
    [self installDylibData:data
             toDestination:fullPath
              relativePath:targetItem.relativePath
              versionLabel:version
            needsRestart:targetItem.isGlobal
              completion:^(BOOL ok, NSString *message, BOOL restart) {
        (void)restart;
        if (!ok) {
            // Signing failure restores the old file; registry and
            // hash stash stay with the old bytes.
            done(nil, LCTweakError(message));
            return;
        }
        [self recordReplaceAtRelativePath:targetItem.relativePath
                           existingSource:existingSource
                           conflictSource:conflictSource
                     conflictRelativePath:
                         conflictDisabledItem.relativePath
                              knownSource:source
                                  version:version
                              registrySHA:sha256.length ? sha256
                                                        : payloadSHA
                               payloadSHA:payloadSHA];
        done([self itemForFileName:targetItem.fileName
                          fullPath:fullPath
                      relativePath:targetItem.relativePath], nil);
    }];
}

- (void)replaceDylibData:(NSData *)data
                fileName:(NSString *)fileName
              intoFolder:(nullable NSString *)relativeFolderPath
              completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(nil, multiLCError);
            }
        });
        return;
    }
    relativeFolderPath =
        [self normalizedImportFolder:relativeFolderPath];
    // Resolve the actual matched copy first (exact filename and
    // state preserved; conflict pair -> enabled copy). Only a
    // genuinely new name falls back to a plain import.
    LCUpdaterTweakItem *enabled = nil;
    LCUpdaterTweakItem *disabled = nil;
    [self existingCopiesInFolder:relativeFolderPath
                     displayName:fileName
                         enabled:&enabled disabled:&disabled];
    LCUpdaterTweakItem *target = enabled ?: disabled;
    if (!target) {
        [self importDylibData:data
                     fileName:fileName
                   intoFolder:relativeFolderPath
                   completion:completion];
        return;
    }
    [self replaceDylibData:data
                targetItem:target
      conflictDisabledItem:enabled ? disabled : nil
                    source:nil
                   version:nil
                    sha256:nil
                completion:completion];
}

/// YES when `item`'s registered source is the importing source
/// (GitHub repo + asset, or .deb URL), or — local file, no known
/// source — when it is bound to a same-named .deb asset.
- (BOOL)item:(LCUpdaterTweakItem *)item
    isBoundToImportSource:(nullable LCUpdaterTweakSource *)source
                assetName:(nullable NSString *)assetName {
    LCUpdaterTweakSource *bound =
        [self sourceForRelativePath:item.relativePath];
    if (!bound) {
        return NO;
    }
    if (!source) {
        // Length checks first: messaging nil for
        // caseInsensitiveCompare: returns NSOrderedSame, so
        // a binding with no asset name wildcard-matched
        // every import (M1).
        return assetName.length && bound.assetName.length &&
            [LCTweakNameKey(bound.assetName)
                isEqualToString:LCTweakNameKey(assetName)];
    }
    if (![bound.kind isEqualToString:source.kind]) {
        return NO;
    }
    if ([source.kind isEqualToString:@"github"]) {
        NSString *wantedAsset = source.assetName.length
            ? source.assetName : assetName;
        return bound.repo.length && source.repo.length &&
            wantedAsset.length && bound.assetName.length &&
            [LCTweakNameKey(bound.repo)
                isEqualToString:LCTweakNameKey(source.repo)] &&
            [LCTweakNameKey(bound.assetName)
                isEqualToString:LCTweakNameKey(wantedAsset)];
    }
    return source.urlString.length &&
        [bound.urlString isEqualToString:source.urlString];
}

- (NSArray<LCUpdaterTweakItem *> *)scanAllTweakItems {
    NSMutableArray<LCUpdaterTweakItem *> *all =
        [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (LCUpdaterTweakItem *item in [self scanRootItems]) {
        NSArray<LCUpdaterTweakItem *> *items = item.isFolder
            ? [self scanFolderItems:item.relativePath]
            : @[item];
        for (LCUpdaterTweakItem *candidate in items) {
            NSString *key = LCTweakNameKey(candidate.relativePath);
            if (key.length && ![seen containsObject:key]) {
                [seen addObject:key];
                [all addObject:candidate];
            }
        }
    }
    return all;
}

- (NSArray<LCUpdaterTweakItem *> *)
    enabledDuplicateItemsForMemberName:(NSString *)memberName
                       destinationPath:(NSString *)destinationPath
                                source:(LCUpdaterTweakSource *)source
                             assetName:(NSString *)assetName
                            amongItems:(NSArray<LCUpdaterTweakItem *> *)allItems
                         excludedPaths:(NSSet<NSString *> *)excludedPaths {
    NSMutableArray<LCUpdaterTweakItem *> *duplicates =
        [NSMutableArray array];
    if (!memberName.length || !destinationPath.length) {
        return duplicates;
    }
    BOOL newHost = [self usesGlobalTweakFolder];
    NSString *memberKey = LCTweakNameKey(memberName);
    NSString *destinationKey = LCTweakNameKey(destinationPath);
    for (LCUpdaterTweakItem *item in allItems) {
        if (item.isFolder || item.isFramework ||
            item.isTweakLoader || item.isSelfPlugin ||
            !item.isEnabled) {
            continue;
        }
        NSString *pathKey = LCTweakNameKey(item.relativePath);
        if ([pathKey isEqualToString:destinationKey] ||
            [excludedPaths containsObject:pathKey]) {
            continue;
        }
        // Scope overlap is the whole point: a global/ copy
        // and a per-app target inject into the same guest,
        // so same-folder-only detection double-loaded the
        // tweak with no prompt. A root stray on new LC
        // loads nowhere and overlaps nothing.
        if (!LCUpdaterTweakConflictScopesOverlapForHost(
                destinationPath, item.relativePath, newHost)) {
            continue;
        }
        BOOL innerNameMatch =
            [LCTweakNameKey(item.displayName)
                isEqualToString:memberKey];
        BOOL boundMatch = NO;
        if (!innerNameMatch &&
            [self item:item isBoundToImportSource:source
                                        assetName:assetName]) {
            NSString *knownMember =
                [self debMemberNameForRelativePath:
                    item.relativePath];
            if (knownMember.length) {
                boundMatch = [LCTweakNameKey(knownMember)
                    isEqualToString:memberKey];
            } else {
                // Unknown member (M5): a same-folder bound
                // copy may be a legitimate sibling or a
                // renamed copy of this very member — with no
                // recorded member name they are
                // indistinguishable, and silently presuming
                // sibling double-loaded the renamed copy.
                // Count it as a duplicate; the .deb prepare
                // path excludes copies whose display name is
                // another extracted member (known siblings),
                // so a real multi-member install is not
                // gated on deleting its own siblings.
                boundMatch = YES;
            }
        }
        if (innerNameMatch || boundMatch) {
            [duplicates addObject:item];
        }
    }
    return duplicates;
}

- (void)prepareDebData:(NSData *)data
            intoFolder:(nullable NSString *)relativeFolderPath
            targetItem:(nullable LCUpdaterTweakItem *)targetItem
                source:(nullable LCUpdaterTweakSource *)source
               version:(nullable NSString *)version
           assetSHA256:(nullable NSString *)assetSHA256
             assetName:(nullable NSString *)assetName
            completion:(void (^)(LCUpdaterDebImportPlan *, NSError *))completion {
    // Extraction + folder matching is synchronous file IO
    // over up to the .deb cap; it ran on the caller's
    // (main) queue and froze the UI. Completion is main.
    if ([NSThread isMainThread]) {
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
            [self prepareDebData:data
                      intoFolder:relativeFolderPath
                      targetItem:targetItem
                          source:source
                         version:version
                     assetSHA256:assetSHA256
                       assetName:assetName
                      completion:completion];
        });
        return;
    }
    void (^done)(LCUpdaterDebImportPlan *, NSError *) =
        ^(LCUpdaterDebImportPlan *plan, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(plan, error);
            }
        });
    };
    if (!targetItem) {
        // Fresh import: nil/empty folder is Global
        // (global/ on new LC). With a targetItem the
        // folder stays literal — matched copies replace
        // in place at their real path.
        relativeFolderPath =
            [self normalizedImportFolder:relativeFolderPath];
    }
    if (targetItem && (targetItem.isFolder || targetItem.isFramework ||
        targetItem.isTweakLoader || targetItem.isSelfPlugin ||
        [self isSelfPluginRelativePath:targetItem.relativePath] ||
        LCTweakNameIsLoaderOrSelf(targetItem.displayName) ||
        ![self validatedFullPathForItem:targetItem])) {
        done(nil, LCTweakError(LCLocalized(
            @"The tweak file to replace was not found.")));
        return;
    }
    if (!LCTweakImportFolderIsValid(relativeFolderPath)) {
        done(nil, LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    if (LCTweakSourceIsPublicHTTP(source)) {
        done(nil, LCTweakError(LCTweakPublicHTTPMessage()));
        return;
    }
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        done(nil, multiLCError);
        return;
    }
    NSError *debError = nil;
    NSArray<NSString *> *extracted =
        LCUpdaterDebExtractDylibs(data, &debError);
    if (!extracted) {
        done(nil, debError ?: LCTweakError(LCLocalized(
            @"Could not extract the .deb file.")));
        return;
    }
    NSString *tempDir = [[extracted.firstObject
        stringByDeletingLastPathComponent] copy];
    NSString *folder = relativeFolderPath ?: @"";
    NSArray<LCUpdaterTweakItem *> *items = folder.length
        ? [self scanFolderItems:folder] : [self scanRootItems];
    NSMutableArray<LCUpdaterTweakItem *> *tweaks = [NSMutableArray array];
    // Display-name hash index: matching each extracted dylib
    // used to rescan every tweak in the folder.
    NSMutableDictionary<NSString *, NSMutableArray<LCUpdaterTweakItem *> *>
        *tweaksByName = [NSMutableDictionary dictionary];
    for (LCUpdaterTweakItem *item in items) {
        if (!item.isFolder && !item.isFramework && !item.isTweakLoader &&
            !item.isSelfPlugin) {
            [tweaks addObject:item];
            NSString *key = LCTweakNameKey(item.displayName);
            NSMutableArray<LCUpdaterTweakItem *> *bucket =
                tweaksByName[key];
            if (!bucket) {
                bucket = [NSMutableArray array];
                tweaksByName[key] = bucket;
            }
            [bucket addObject:item];
        }
    }
    for (NSString *path in extracted) {
        if (!LCTweakImportFileNameIsValid(path.lastPathComponent)) {
            [[NSFileManager defaultManager] removeItemAtPath:tempDir
                                                       error:nil];
            done(nil, LCTweakError(LCLocalized(
                @"This .deb contains a file that cannot be installed as a tweak.")));
            return;
        }
    }
    // Same-basename twins inside the package (extractor
    // renamed the second "-2"): keep one copy per root name
    // and surface the duplicate on the plan, so the card
    // prompts and only one copy ever installs enabled.
    NSArray<NSString *> *duplicateMemberNames = nil;
    extracted = LCTweakDebMembersDeduped(extracted,
                                         &duplicateMemberNames);
    if (duplicateMemberNames.count) {
        LCUpdaterLog(@"Deb contains duplicate member(s) %@; "
                     @"installing one copy each",
                     [duplicateMemberNames
                         componentsJoinedByString:@", "]);
    }
    // The bound copy this .deb belongs to: the explicit target,
    // else the folder item bound to the importing source. Several
    // distinct bound tweaks for one asset cannot be told apart.
    LCUpdaterTweakItem *boundItem = targetItem;
    if (!boundItem) {
        NSMutableArray<LCUpdaterTweakItem *> *bound =
            [NSMutableArray array];
        for (LCUpdaterTweakItem *item in tweaks) {
            if ([self item:item isBoundToImportSource:source
                                        assetName:assetName]) {
                [bound addObject:item];
            }
        }
        NSMutableSet<NSString *> *boundNames = [NSMutableSet set];
        for (LCUpdaterTweakItem *item in bound) {
            [boundNames addObject:LCTweakNameKey(item.displayName)];
        }
        // M2: several bound copies are the normal end state
        // of a multi-member .deb install, not ambiguity —
        // when every bound display name matches a distinct
        // extracted member, each member replaces its own
        // copy by name below and there is no single bound
        // target. A bound name matching no member (renamed
        // copy among siblings) stays ambiguous.
        BOOL boundAreMembers = boundNames.count > 1;
        if (boundAreMembers) {
            NSMutableSet<NSString *> *memberKeys =
                [NSMutableSet set];
            for (NSString *path in extracted) {
                [memberKeys addObject:
                    LCTweakNameKey(path.lastPathComponent)];
            }
            boundAreMembers =
                [boundNames isSubsetOfSet:memberKeys];
        }
        if (boundNames.count > 1 && !boundAreMembers) {
            [[NSFileManager defaultManager] removeItemAtPath:tempDir
                                                       error:nil];
            done(nil, LCTweakError(LCLocalized(
                @"This .deb contains multiple tweaks, and the imported copy could not be matched to one of them. Rename it back to the .deb's file name, then try again.")));
            return;
        }
        if (!boundAreMembers) {
            for (LCUpdaterTweakItem *item in bound) {
                if (item.isEnabled) {
                    boundItem = item;
                    break;
                }
                boundItem = boundItem ?: item;
            }
        }
    }
    NSMutableArray<NSString *> *extractedNames = [NSMutableArray array];
    NSMutableArray<NSNumber *> *nameMatchExists = [NSMutableArray array];
    for (NSString *path in extracted) {
        NSString *name = path.lastPathComponent;
        [extractedNames addObject:name];
        [nameMatchExists addObject:
            @(tweaksByName[LCTweakNameKey(name)] != nil)];
    }
    NSInteger boundIndex = LCUpdaterDebBoundTargetIndex(
        extractedNames, boundItem.displayName, nameMatchExists);
    if (boundIndex == -2) {
        [[NSFileManager defaultManager] removeItemAtPath:tempDir
                                                   error:nil];
        done(nil, LCTweakError(LCLocalized(
            @"This .deb contains multiple tweaks, and the imported copy could not be matched to one of them. Rename it back to the .deb's file name, then try again.")));
        return;
    }
    // Cross-scope duplicate detection needs every folder,
    // not just the destination's: a global/ enabled copy
    // beside a per-app target (or the reverse) injects
    // into the same guest. Already off-main here.
    NSArray<LCUpdaterTweakItem *> *allItems =
        [self scanAllTweakItems];
    NSMutableDictionary<NSNumber *, LCUpdaterTweakItem *> *targets =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSArray<LCUpdaterTweakItem *> *>
        *conflicts = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSArray<LCUpdaterTweakItem *> *>
        *duplicates = [NSMutableDictionary dictionary];
    NSMutableArray<LCUpdaterTweakItem *> *existing =
        [NSMutableArray array];
    NSMutableArray<LCUpdaterTweakItem *> *conflictItems =
        [NSMutableArray array];
    NSMutableArray<LCUpdaterTweakItem *> *duplicateItems =
        [NSMutableArray array];
    for (NSUInteger i = 0; i < extracted.count; i++) {
        NSString *name = extractedNames[i];
        LCUpdaterTweakItem *enabled = nil;
        LCUpdaterTweakItem *disabled = nil;
        for (LCUpdaterTweakItem *item in
             tweaksByName[LCTweakNameKey(name)] ?: @[]) {
            if (item.isEnabled) {
                enabled = enabled ?: item;
            } else {
                disabled = disabled ?: item;
            }
        }
        LCUpdaterTweakItem *target = nil;
        NSMutableArray<LCUpdaterTweakItem *> *conflictList =
            [NSMutableArray array];
        NSMutableArray<LCUpdaterTweakItem *> *duplicateList =
            [NSMutableArray array];
        if ((NSInteger)i == boundIndex && boundItem) {
            // The matched bound copy, filename/state preserved —
            // unless it is the disabled half of a conflict pair:
            // then the enabled copy is the live tweak to replace,
            // and the bound disabled copy is the named conflict.
            LCUpdaterTweakItem *twinEnabled = nil;
            LCUpdaterTweakItem *twinDisabled = nil;
            for (LCUpdaterTweakItem *item in
                 tweaksByName[LCTweakNameKey(boundItem.displayName)] ?: @[]) {
                if (item.isEnabled) {
                    twinEnabled = twinEnabled ?: item;
                } else {
                    twinDisabled = twinDisabled ?: item;
                }
            }
            if (twinEnabled && twinDisabled) {
                target = twinEnabled;
                [conflictList addObject:twinDisabled];
            } else {
                target = boundItem;
            }
            // A disabled copy under the member's inner name
            // is also explicit, even when the bound copy is
            // renamed and no enabled inner-name copy exists.
            if (disabled &&
                ![disabled.relativePath
                    isEqualToString:target.relativePath] &&
                ![conflictList containsObject:disabled]) {
                [conflictList addObject:disabled];
            }
        } else {
            switch (LCUpdaterExistingCopyTargetForState(
                        enabled != nil, disabled != nil)) {
                case LCUpdaterExistingCopyTargetEnabled:
                    target = enabled;
                    break;
                case LCUpdaterExistingCopyTargetConflictEnabled:
                    target = enabled;
                    [conflictList addObject:disabled];
                    break;
                case LCUpdaterExistingCopyTargetDisabled:
                    target = disabled;
                    break;
                case LCUpdaterExistingCopyTargetNone:
                    break;
            }
        }
        // Enabled duplicates in any overlapping scope: the
        // same-folder renamed-target case, plus cross-scope
        // (global/ copy vs per-app destination and the
        // reverse, fresh installs included). Installing an
        // enabled destination while one stays enabled loads
        // the tweak twice, so these gate the install behind
        // the explicit delete-duplicates choice. A disabled
        // destination creates no double load; its enabled
        // copies are only named on the card.
        NSString *destinationPath = target
            ? target.relativePath
            : (folder.length
                   ? [folder stringByAppendingFormat:@"/%@", name]
                   : name);
        BOOL destinationEnabled = target ? target.isEnabled : YES;
        NSMutableSet<NSString *> *excludedPaths =
            [NSMutableSet set];
        if (target) {
            [excludedPaths addObject:
                LCTweakNameKey(target.relativePath)];
        }
        // Known siblings of this package: folder copies
        // whose display name is another extracted member
        // are replaced as that member's own target, not
        // duplicates of this one (M5: unknown-member bound
        // copies otherwise count as duplicates).
        for (NSString *memberName in extractedNames) {
            if ([LCTweakNameKey(memberName)
                    isEqualToString:LCTweakNameKey(name)]) {
                continue;
            }
            for (LCUpdaterTweakItem *sibling in
                 tweaksByName[LCTweakNameKey(memberName)] ?: @[]) {
                [excludedPaths addObject:
                    LCTweakNameKey(sibling.relativePath)];
            }
        }
        for (LCUpdaterTweakItem *conflict in conflictList) {
            [excludedPaths addObject:
                LCTweakNameKey(conflict.relativePath)];
        }
        NSArray<LCUpdaterTweakItem *> *enabledCopies =
            [self enabledDuplicateItemsForMemberName:name
                                     destinationPath:destinationPath
                                              source:source
                                           assetName:assetName
                                          amongItems:allItems
                                       excludedPaths:excludedPaths];
        NSArray<LCUpdaterTweakItem *> *namedEnabledCopies = @[];
        if (destinationEnabled) {
            [duplicateList addObjectsFromArray:enabledCopies];
        } else {
            namedEnabledCopies = enabledCopies;
        }
        {
            NSMutableArray<LCUpdaterTweakItem *> *named =
                [NSMutableArray array];
            if (target) {
                targets[@(i)] = target;
                [named addObject:target];
            }
            [named addObjectsFromArray:duplicateList];
            // Disabled target, enabled copy elsewhere: no
            // double load, but the card must name the
            // enabled copy that keeps loading.
            [named addObjectsFromArray:namedEnabledCopies];
            for (LCUpdaterTweakItem *namedItem in named) {
                BOOL seen = NO;
                for (LCUpdaterTweakItem *item in existing) {
                    if ([LCTweakNameKey(item.relativePath)
                            isEqualToString:
                                LCTweakNameKey(
                                    namedItem.relativePath)]) {
                        seen = YES;
                        break;
                    }
                }
                if (!seen) {
                    [existing addObject:namedItem];
                }
            }
        }
        if (conflictList.count) {
            conflicts[@(i)] = [conflictList copy];
            for (LCUpdaterTweakItem *conflict in conflictList) {
                BOOL seen = NO;
                for (LCUpdaterTweakItem *item in conflictItems) {
                    if ([item.relativePath
                            isEqualToString:conflict.relativePath]) {
                        seen = YES;
                        break;
                    }
                }
                if (!seen) {
                    [conflictItems addObject:conflict];
                }
            }
        }
        if (duplicateList.count) {
            duplicates[@(i)] = [duplicateList copy];
            for (LCUpdaterTweakItem *duplicate in duplicateList) {
                BOOL seen = NO;
                for (LCUpdaterTweakItem *item in duplicateItems) {
                    if ([item.relativePath
                            isEqualToString:duplicate.relativePath]) {
                        seen = YES;
                        break;
                    }
                }
                if (!seen) {
                    [duplicateItems addObject:duplicate];
                }
            }
        }
    }
    LCUpdaterDebImportPlan *plan = [[LCUpdaterDebImportPlan alloc] init];
    plan.extractedPaths = extracted;
    plan.tempDir = tempDir;
    plan.folder = folder;
    plan.source = source;
    plan.version = version;
    plan.assetSHA256 = assetSHA256;
    plan.assetName = assetName;
    plan.targetsByIndex = targets;
    plan.conflictsByIndex = conflicts;
    plan.duplicatesByIndex = duplicates;
    plan.existingItems = existing;
    plan.conflictDisabledItems = conflictItems;
    plan.duplicateEnabledItems = duplicateItems;
    plan.duplicateMemberNames = duplicateMemberNames ?: @[];
    done(plan, nil);
}

- (void)installDebPlan:(LCUpdaterDebImportPlan *)plan
  deleteDisabledCopies:(BOOL)deleteDisabledCopies
            completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSError *))completion {
    if (!plan || plan.consumed) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(nil, LCTweakError(LCLocalized(
                    @"Could not extract the .deb file.")));
            }
        });
        return;
    }
    // Claim the plan now: a second install of the same plan
    // must not run concurrently and race discard/temp deletion.
    plan.consumed = YES;
    // Preflight reads every member whole; keep it off the
    // caller's (main) queue. The install itself hops back
    // to main after the journal snapshot, as before.
    if ([NSThread isMainThread]) {
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
            [self installDebPlanPreflight:plan
                     deleteDisabledCopies:deleteDisabledCopies
                               completion:completion];
        });
        return;
    }
    [self installDebPlanPreflight:plan
             deleteDisabledCopies:deleteDisabledCopies
                       completion:completion];
}

- (void)installDebPlanPreflight:(LCUpdaterDebImportPlan *)plan
           deleteDisabledCopies:(BOOL)deleteDisabledCopies
                     completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSError *))completion {
    if (LCTweakSourceIsPublicHTTP(plan.source)) {
        [plan discard];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(nil, LCTweakError(LCTweakPublicHTTPMessage()));
            }
        });
        return;
    }
    void (^fail)(NSError *) = ^(NSError *error) {
        [plan discard];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(nil, error);
            }
        });
    };
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        fail(multiLCError);
        return;
    }
    if (plan.duplicateEnabledItems.count && !deleteDisabledCopies) {
        // Enabled inner-name duplicate beside the renamed
        // bound target: installing without deleting it
        // double-loads the tweak. Only the explicit
        // delete-duplicates choice proceeds.
        fail(LCTweakError(LCLocalized(
            @"A file with the same name already exists.")));
        return;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length || !LCTweakImportFolderIsValid(plan.folder)) {
        fail(LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    // Preflight every extracted dylib and every destination
    // before installing or deleting anything, so an invalid
    // member, a stale target, or a duplicate destination
    // cannot leave a partial install behind. Same-root twins
    // were deduped at prepare time; re-check so no plan can
    // install both copies enabled.
    NSArray<NSString *> *duplicateMembers = nil;
    (void)LCTweakDebMembersDeduped(plan.extractedPaths,
                                   &duplicateMembers);
    if (duplicateMembers.count) {
        fail(LCTweakError(LCLocalized(
            @"A file with the same name already exists.")));
        return;
    }
    NSMutableSet<NSString *> *seenDestinations = [NSMutableSet set];
    NSMutableArray<NSString *> *claimPaths = [NSMutableArray array];
    NSMutableArray<NSString *> *destinations = [NSMutableArray array];
    for (NSUInteger index = 0; index < plan.extractedPaths.count;
         index++) {
        NSString *path = plan.extractedPaths[index];
        NSString *fileName = path.lastPathComponent;
        BOOL isLoader = [fileName.lowercaseString
            isEqualToString:@"tweakloader.dylib"];
        NSData *data = LCTweakImportFileNameIsValid(fileName)
            ? LCTweakReadFileCapped(path,
                                    kLCTweakMaxExtractedBytes,
                                    NO, NO)
            : nil;
        if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
            fail(LCTweakError(LCLocalized(isLoader
                ? @"TweakLoader.dylib is LiveContainer's built-in loader and cannot be installed from a .deb."
                : @"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")));
            return;
        }
        LCUpdaterTweakItem *target = plan.targetsByIndex[@(index)];
        NSArray<LCUpdaterTweakItem *> *conflicts =
            plan.conflictsByIndex[@(index)] ?: @[];
        NSArray<LCUpdaterTweakItem *> *duplicates =
            plan.duplicatesByIndex[@(index)] ?: @[];
        NSString *destination = nil;
        NSString *relativePath = nil;
        if (target) {
            if (target.isFolder || target.isFramework ||
                target.isTweakLoader || target.isSelfPlugin ||
                [self isSelfPluginRelativePath:target.relativePath] ||
                LCTweakNameIsLoaderOrSelf(target.displayName)) {
                fail(LCTweakError(LCLocalized(
                    @"The tweak file to replace was not found.")));
                return;
            }
            destination = [self validatedFullPathForItem:target];
            relativePath = target.relativePath;
            if (!destination) {
                fail(LCTweakError(LCLocalized(
                    @"The tweak file to replace was not found.")));
                return;
            }
        } else {
            relativePath = plan.folder.length
                ? [plan.folder stringByAppendingFormat:@"/%@", fileName]
                : fileName;
            destination =
                [root stringByAppendingPathComponent:relativePath];
            struct stat destStat;
            if (lstat(destination.fileSystemRepresentation,
                      &destStat) == 0 ||
                lstat([destination stringByAppendingString:@".disabled"]
                          .fileSystemRepresentation,
                      &destStat) == 0) {
                fail(LCTweakError(LCLocalized(
                    @"A file with the same name already exists.")));
                return;
            }
        }
        for (LCUpdaterTweakItem *extra in
             [conflicts arrayByAddingObjectsFromArray:duplicates]) {
            if (extra.isTweakLoader || extra.isSelfPlugin ||
                [self isSelfPluginRelativePath:extra.relativePath] ||
                ![self validatedFullPathForItem:extra]) {
                fail(LCTweakError(LCLocalized(
                    @"The tweak file to replace was not found.")));
                return;
            }
        }
        NSString *destinationKey = LCTweakNameKey(destination);
        if ([seenDestinations containsObject:destinationKey]) {
            fail(LCTweakError(LCLocalized(
                @"This .deb contains a file that cannot be installed as a tweak.")));
            return;
        }
        [seenDestinations addObject:destinationKey];
        [destinations addObject:destination];
        [claimPaths addObject:relativePath];
        for (LCUpdaterTweakItem *extra in
             [conflicts arrayByAddingObjectsFromArray:duplicates]) {
            if (extra.relativePath.length) {
                [claimPaths addObject:extra.relativePath];
            }
        }
    }
    if (![self claimOperationKeys:claimPaths allowBackup:YES]) {
        fail(LCTweakError(LCLocalized(
            @"Another operation is in progress. Please try again later.")));
        return;
    }
    // Revalidate inside the claim: preflight ran unclaimed,
    // so a target/conflict could have been swapped since.
    NSMutableArray<LCUpdaterTweakItem *> *claimedItems =
        [NSMutableArray array];
    [claimedItems addObjectsFromArray:
        plan.targetsByIndex.allValues];
    for (NSArray *items in plan.conflictsByIndex.allValues) {
        [claimedItems addObjectsFromArray:items];
    }
    for (NSArray *items in plan.duplicatesByIndex.allValues) {
        [claimedItems addObjectsFromArray:items];
    }
    for (LCUpdaterTweakItem *claimed in claimedItems) {
        if (![self validatedFullPathForItem:claimed]) {
            [self releaseOperationKeys:claimPaths];
            fail(LCTweakError(LCLocalized(
                @"The tweak file to replace was not found.")));
            return;
        }
    }
    // M3: the duplicate gate was a prepare-time snapshot.
    // A same-name enabled copy that appeared in an
    // overlapping scope while the confirm card sat open
    // (host page, another flow) was neither deleted nor
    // named, and installing double-loaded it. Re-scan
    // inside the claim; any duplicate the card did not
    // name refuses the install for re-confirmation.
    {
        NSArray<LCUpdaterTweakItem *> *allItems =
            [self scanAllTweakItems];
        NSMutableSet<NSString *> *siblingPaths =
            [NSMutableSet set];
        for (LCUpdaterTweakItem *sibling in
             plan.targetsByIndex.allValues) {
            [siblingPaths addObject:
                LCTweakNameKey(sibling.relativePath)];
        }
        BOOL staleDuplicates = NO;
        for (NSUInteger index = 0;
             index < plan.extractedPaths.count && !staleDuplicates;
             index++) {
            LCUpdaterTweakItem *target =
                plan.targetsByIndex[@(index)];
            if (target && !target.isEnabled) {
                continue; // disabled destination: no double load
            }
            NSString *memberName =
                plan.extractedPaths[index].lastPathComponent;
            NSString *destinationPath = target
                ? target.relativePath
                : (plan.folder.length
                       ? [plan.folder
                             stringByAppendingFormat:@"/%@",
                                                     memberName]
                       : memberName);
            NSMutableSet<NSString *> *excluded =
                [siblingPaths mutableCopy];
            for (LCUpdaterTweakItem *conflict in
                 plan.conflictsByIndex[@(index)] ?: @[]) {
                [excluded addObject:
                    LCTweakNameKey(conflict.relativePath)];
            }
            NSMutableSet<NSString *> *knownDuplicates =
                [NSMutableSet set];
            for (LCUpdaterTweakItem *duplicate in
                 plan.duplicatesByIndex[@(index)] ?: @[]) {
                [knownDuplicates addObject:
                    LCTweakNameKey(duplicate.relativePath)];
            }
            for (LCUpdaterTweakItem *fresh in
                 [self enabledDuplicateItemsForMemberName:memberName
                                          destinationPath:destinationPath
                                                   source:plan.source
                                                assetName:plan.assetName
                                               amongItems:allItems
                                            excludedPaths:excluded]) {
                if (![knownDuplicates containsObject:
                        LCTweakNameKey(fresh.relativePath)]) {
                    staleDuplicates = YES;
                    break;
                }
            }
        }
        if (staleDuplicates) {
            [self releaseOperationKeys:claimPaths];
            fail(LCTweakError(LCLocalized(
                @"A file with the same name already exists.")));
            return;
        }
    }
    plan.claimedKeys = claimPaths;
    // Journal snapshot copies every destination: off the
    // caller's (main) queue, claim already held.
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        plan.installJournal =
            [self journalSnapshotForDestinations:destinations];
        if (!plan.installJournal) {
            [self releaseOperationKeys:claimPaths];
            plan.claimedKeys = nil;
            fail(LCTweakError(LCLocalized(
                @"Unable to back up the current tweak. Update cancelled.")));
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installDebPlan:plan
                           index:0
                       installed:[NSMutableArray array]
                  pendingRecords:[NSMutableArray array]
                   importedPaths:[NSMutableArray array]
            deleteDisabledCopies:deleteDisabledCopies
                      completion:completion];
        });
    });
}

- (void)installDebPlan:(LCUpdaterDebImportPlan *)plan
                 index:(NSUInteger)index
             installed:(NSMutableArray<LCUpdaterTweakItem *> *)installed
        pendingRecords:(NSMutableArray<void (^)(void)> *)pendingRecords
         importedPaths:(NSMutableArray<NSString *> *)importedPaths
  deleteDisabledCopies:(BOOL)deleteDisabledCopies
            completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSError *))completion {
    __block void (^finish)(NSError *) = nil;
    __weak __typeof__(finish) weakFinish = nil;
    finish = ^(NSError *error) {
        if (error) {
            // Roll the whole plan back: earlier members return
            // to their original bytes, created files are
            // removed, and no registry entry was recorded yet.
            // The disabled conflict copies were never deleted
            // (that now happens only after full success), so
            // they and their backups survive a failed replace.
            NSDictionary *journal = plan.installJournal;
            NSArray<NSString *> *claimedKeys = plan.claimedKeys;
            plan.claimedKeys = nil;
            plan.installJournal = nil;
            // Rollback rewrites every destination: off the
            // main queue, claim held until it finishes.
            dispatch_async(dispatch_get_global_queue(
                               QOS_CLASS_USER_INITIATED, 0), ^{
                BOOL rolledBack = [self rollbackJournal:journal];
                dispatch_async(dispatch_get_main_queue(), ^{
                    for (NSString *imported in importedPaths) {
                        [self removeOriginalHashesWithPrefix:imported];
                        [self discardCachedUpdateResultsForRelativePath:imported];
                    }
                    NSError *finalError = rolledBack ? error
                        : LCTweakError([NSString stringWithFormat:@"%@ %@",
                            LCUpdaterLocalizedErrorMessage(error) ?: @"",
                            LCLocalized(@"Automatic signing failed and rollback did not succeed.")]);
                    [self releaseOperationKeys:claimedKeys];
                    [plan discard];
                    if (completion) {
                        completion(nil, finalError);
                    }
                });
            });
            return;
        }
        // Marker fsync, registry recording (streaming
        // hash), conflict/duplicate deletion and journal
        // discard are synchronous file IO; finish is
        // reached on main, so the success tail hops
        // off-main. A marker failure re-enters finish with
        // an error from there (rollback already hops
        // off-main); completion stays on main.
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
        // Committed marker BEFORE registry recording and
        // conflict deletion: recording/deleting first and
        // crashing before the marker rolled the finished
        // install back over its registry entry with the
        // conflict copies already gone. A marker that cannot
        // be written fails into the rollback path above,
        // unrecorded, conflicts intact.
        if (![self markJournalCommitted:plan.installJournal]) {
            weakFinish(LCTweakError(LCLocalized(
                @"Unable to back up the current tweak. Update cancelled.")));
            return;
        }
        for (void (^record)(void) in pendingRecords) {
            record();
        }
        // Only now, with every replace landed, committed and
        // recorded, delete the disabled conflict copies the
        // user chose to remove. Deleting them first (with
        // their backups) made a failed replace irreversible.
        NSError *deleteError = nil;
        if (deleteDisabledCopies) {
            NSMutableSet<NSString *> *deleted = [NSMutableSet set];
            NSMutableArray<LCUpdaterTweakItem *> *toDelete =
                [NSMutableArray array];
            for (NSArray *items in plan.conflictsByIndex.allValues) {
                [toDelete addObjectsFromArray:items];
            }
            // The same explicit choice deletes the enabled
            // duplicates; without it preflight refused.
            for (NSArray *items in plan.duplicatesByIndex.allValues) {
                [toDelete addObjectsFromArray:items];
            }
            for (LCUpdaterTweakItem *conflict in toDelete) {
                NSString *conflictKey =
                    LCTweakNameKey(conflict.relativePath);
                if (!conflictKey.length ||
                    [deleted containsObject:conflictKey]) {
                    continue;
                }
                [deleted addObject:conflictKey];
                NSError *oneError = nil;
                if (![self deleteItem:conflict
                       claimOperation:NO
                            allowSelf:NO
                                error:&oneError] && !deleteError) {
                    deleteError = oneError;
                }
            }
        }
        NSDictionary *journal = plan.installJournal;
        [self discardJournal:journal];
        [self releaseOperationKeys:plan.claimedKeys];
        plan.claimedKeys = nil;
        plan.installJournal = nil;
        [plan discard];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(installed.count ? [installed copy] : nil,
                           deleteError);
            }
        });
        });
    };
    weakFinish = finish;
    if (index >= plan.extractedPaths.count) {
        finish(nil);
        return;
    }
    NSString *path = plan.extractedPaths[index];
    NSString *fileName = path.lastPathComponent;
    // Member read + payload hash off the main queue; the
    // install step itself stays on main, as before.
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
        NSData *data = LCTweakReadFileCapped(path,
                    kLCTweakMaxExtractedBytes, NO, NO);
        NSString *payloadSHA = data.length
            ? LCSHA256HexOfData(data) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        finish(LCTweakError(LCLocalized(
            @"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")));
        return;
    }
    LCUpdaterTweakItem *target = plan.targetsByIndex[@(index)];
    LCUpdaterTweakItem *conflict =
        plan.conflictsByIndex[@(index)].firstObject;
    // Capture registry state before any disabled-copy deletion.
    LCUpdaterTweakSource *existingSource = target
        ? [self sourceForRelativePath:target.relativePath] : nil;
    LCUpdaterTweakSource *conflictSource = conflict
        ? [self sourceForRelativePath:conflict.relativePath] : nil;
    void (^next)(NSError *) = ^(NSError *error) {
        if (error) {
            finish(error);
            return;
        }
        [self installDebPlan:plan
                       index:index + 1
                   installed:installed
              pendingRecords:pendingRecords
               importedPaths:importedPaths
        deleteDisabledCopies:deleteDisabledCopies
                  completion:completion];
    };
    if (!target) {
        NSString *relativePath = plan.folder.length
            ? [plan.folder stringByAppendingFormat:@"/%@", fileName]
            : fileName;
        [self importDylibData:data
                     fileName:fileName
                   intoFolder:plan.folder.length ? plan.folder : nil
               claimOperation:NO
                   completion:^(LCUpdaterTweakItem *item,
                                NSError *importError) {
            if (item) {
                [installed addObject:item];
                [importedPaths addObject:relativePath];
                if (!importError) {
                    [pendingRecords addObject:^{
                        [self noteDebMemberName:fileName
                              forRelativePath:relativePath];
                    }];
                }
            }
            // An unsigned member fails the plan; the journal
            // rolls every earlier member back.
            next(item && !importError ? nil
                 : (importError ?: LCTweakError(LCLocalized(
                        @"Unknown Error"))));
        }];
        return;
    }
    // GitHub .deb checks compare the asset digest + tag version;
    // every other source compares the extracted payload SHA.
    BOOL githubDeb = [plan.source.kind isEqualToString:@"github"];
    NSString *registrySHA = githubDeb && plan.assetSHA256.length
        ? plan.assetSHA256 : payloadSHA;
    NSString *fullPath = [self validatedFullPathForItem:target];
    if (!fullPath) {
        finish(LCTweakError(LCLocalized(
            @"The tweak file to replace was not found.")));
        return;
    }
    [self installDylibData:data
             toDestination:fullPath
              relativePath:target.relativePath
              versionLabel:plan.version
            needsRestart:target.isGlobal
              completion:^(BOOL ok, NSString *message, BOOL restart) {
        (void)restart;
        if (!ok) {
            next(LCTweakError(message));
            return;
        }
        [pendingRecords addObject:^{
            [self recordReplaceAtRelativePath:target.relativePath
                               existingSource:existingSource
                               conflictSource:conflictSource
                         conflictRelativePath:conflict.relativePath
                                  knownSource:plan.source
                                      version:plan.version
                                  registrySHA:registrySHA
                                   payloadSHA:payloadSHA];
            [self noteDebMemberName:fileName
                  forRelativePath:target.relativePath];
        }];
        LCUpdaterTweakItem *refreshed =
            [self itemForFileName:target.fileName
                         fullPath:fullPath
                     relativePath:target.relativePath];
        if (refreshed) {
            [installed addObject:refreshed];
        }
        next(nil);
    }];
        });
    });
}

/// Extracts and installs every .dylib in .deb data without a
/// duplicate card (callers that must ask first use
/// prepareDebData: / installDebPlan:). Matched copies are still
/// replaced in place — enabled copy in a conflict pair, never
/// only the disabled one — and bound registry entries updated.
- (void)importDebData:(NSData *)data
           intoFolder:(nullable NSString *)relativeFolderPath
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSError *))completion {
    [self prepareDebData:data
              intoFolder:relativeFolderPath
              targetItem:nil
                  source:nil
                 version:nil
             assetSHA256:nil
               assetName:nil
              completion:^(LCUpdaterDebImportPlan *plan,
                           NSError *error) {
        if (!plan) {
            if (completion) {
                completion(nil, error);
            }
            return;
        }
        [self installDebPlan:plan
        deleteDisabledCopies:NO
                  completion:completion];
    }];
}

- (void)importFromURL:(NSURL *)url
           intoFolder:(NSString *)relativeFolderPath
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *))completion {
    [self importFromURL:url
             intoFolder:relativeFolderPath
        replaceExisting:NO
             completion:completion];
}

- (void)importFromURL:(NSURL *)url
           intoFolder:(NSString *)relativeFolderPath
      replaceExisting:(BOOL)replaceExisting
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *))completion {
    [self importFromURL:url
             intoFolder:relativeFolderPath
             targetItem:nil
        replaceExisting:replaceExisting
             completion:completion];
}

- (void)importFromURL:(NSURL *)url
           intoFolder:(NSString *)relativeFolderPath
           targetItem:(nullable LCUpdaterTweakItem *)targetItem
      replaceExisting:(BOOL)replaceExisting
           completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *))completion {
    if (!targetItem) {
        // Fresh import: nil/empty folder is Global
        // (global/ on new LC). A targetItem replaces in
        // place; its folder stays literal.
        relativeFolderPath =
            [self normalizedImportFolder:relativeFolderPath];
    }
    void (^done)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *) = ^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(items, kind, error);
            }
        });
    };
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        done(nil, nil, multiLCError);
        return;
    }
    // http/https only: a file:// URL would make the download
    // pipeline read a local file as a remote tweak.
    if (!LCTweakURLIsWeb(url)) {
        done(nil, nil, LCTweakError(LCLocalized(@"That is not a valid URL.")));
        return;
    }
    if (LCTweakURLIsPublicHTTP(url)) {
        done(nil, nil, LCTweakError(LCTweakPublicHTTPMessage()));
        return;
    }
    if (LCTweakURLIsLocalHTTP(url)) {
        LCTweakLogLocalHTTP(url, @"import");
    }
    if (targetItem && (targetItem.isTweakLoader ||
        targetItem.isSelfPlugin ||
        LCTweakNameIsLoaderOrSelf(targetItem.displayName))) {
        done(nil, nil, LCTweakError(LCLocalized(
            @"The tweak file to replace was not found.")));
        return;
    }
    NSString *suffix = [url.path.lowercaseString copy];
    NSString *kind = nil;
    if ([suffix hasSuffix:@".deb"]) {
        kind = @"deb";
    } else if ([suffix hasSuffix:@".dylib"]) {
        kind = @"direct";
    } else {
        done(nil, nil, LCTweakError(LCLocalized(@"Only .dylib and .deb links are supported.")));
        return;
    }
    [[LCUpdaterSelfUpdate sharedUpdater] downloadDataFromURL:url accept:@"*/*" completion:^(NSData *data, NSInteger status, NSError *error) {
        if (error || status >= 400 || !data.length) {
            done(nil, kind, error ?: LCTweakError(LCLocalizedFormat(@"Download failed (HTTP %ld).", (long)status)));
            return;
        }
        if ([kind isEqualToString:@"direct"]) {
            NSString *fileName = [url.lastPathComponent copy];
            void (^install)(NSData *, NSString *, NSString *,
                            void (^)(LCUpdaterTweakItem *, NSError *)) =
                ^(NSData *bytes, NSString *name, NSString *folder,
                  void (^handler)(LCUpdaterTweakItem *, NSError *)) {
                    if (!replaceExisting) {
                        [self importDylibData:bytes fileName:name
                                   intoFolder:folder completion:handler];
                        return;
                    }
                    // Replace the actual matched copy (the UI's
                    // target, else the same-named copy here), and
                    // record this URL as the known source so a
                    // bound registry entry follows the new bytes.
                    LCUpdaterTweakItem *enabled = nil;
                    LCUpdaterTweakItem *disabled = nil;
                    [self existingCopiesInFolder:folder
                                     displayName:name
                                         enabled:&enabled
                                        disabled:&disabled];
                    LCUpdaterTweakItem *target =
                        targetItem ?: (enabled ?: disabled);
                    if (!target) {
                        [self importDylibData:bytes fileName:name
                                   intoFolder:folder completion:handler];
                        return;
                    }
                    LCUpdaterTweakSource *known =
                        [LCUpdaterTweakSource sourceWithKind:@"direct"];
                    known.urlString = url.absoluteString;
                    [self replaceDylibData:bytes
                                targetItem:target
                      conflictDisabledItem:
                          target.isEnabled ? disabled : nil
                                    source:known
                                   version:nil
                                    sha256:nil
                                completion:handler];
                };
            install(data, fileName, relativeFolderPath, ^(LCUpdaterTweakItem *item, NSError *importError) {
                if (!item) {
                    done(nil, kind, importError);
                    return;
                }
                // An import that also failed to sign still counts as
                // imported; surface the signing problem alongside it.
                done(@[item], kind, importError);
            });
            return;
        }
        LCUpdaterTweakSource *known =
            [LCUpdaterTweakSource sourceWithKind:@"deb"];
        known.urlString = url.absoluteString;
        [self prepareDebData:data
                  intoFolder:relativeFolderPath
                  targetItem:targetItem
                      source:known
                     version:nil
                 assetSHA256:nil
                   assetName:url.lastPathComponent
                  completion:^(LCUpdaterDebImportPlan *plan,
                               NSError *planError) {
            if (!plan) {
                done(nil, kind, planError);
                return;
            }
            [self installDebPlan:plan
            deleteDisabledCopies:NO
                      completion:^(NSArray<LCUpdaterTweakItem *> *items,
                                   NSError *importError) {
                done(items, kind, importError);
            }];
        }];
    }];
}

/// YES when any symlink inside a bundle resolves outside it.
/// Only the executable was checked before; a Resources or
/// nested-library link pointing out of the bundle would be
/// copied verbatim and followed at load time.
static BOOL LCTweakBundleHasEscapingSymlink(NSString *bundlePath) {
    NSString *canonicalBundle =
        [bundlePath stringByResolvingSymlinksInPath];
    NSDirectoryEnumerator<NSString *> *enumerator =
        [[NSFileManager defaultManager] enumeratorAtPath:bundlePath];
    for (NSString *relative in enumerator) {
        NSString *full =
            [bundlePath stringByAppendingPathComponent:relative];
        struct stat entryStat;
        if (lstat(full.fileSystemRepresentation, &entryStat) != 0) {
            return YES;
        }
        if (S_ISREG(entryStat.st_mode) &&
            entryStat.st_nlink > 1) {
            return YES;
        }
        if (!S_ISLNK(entryStat.st_mode)) {
            continue;
        }
        NSString *resolved = [full stringByResolvingSymlinksInPath];
        // Case-insensitive: the filesystem is, and a link
        // spelled with different letter case still resolves
        // inside the bundle.
        NSString *resolvedLower = LCTweakNameKey(resolved);
        NSString *bundleLower = LCTweakNameKey(canonicalBundle);
        if (![resolvedLower isEqualToString:bundleLower] &&
            ![resolvedLower hasPrefix:
                [bundleLower stringByAppendingString:@"/"]]) {
            return YES;
        }
    }
    return NO;
}

/// Bundle size/count caps: only the executable was capped
/// before, so a multi-GB Resources payload (or a million
/// tiny files) was copied whole into the Tweaks root.
/// Regular-file bytes total at most the .deb member cap,
/// entries and depth bounded, special files (FIFO/device/
/// socket) refused. Symlinks count as their link size; the
/// escaping-symlink check bounds where they point, and an
/// in-bundle target is counted at its own entry.
static BOOL LCTweakBundleWithinCaps(NSString *bundlePath) {
    NSDirectoryEnumerator<NSString *> *enumerator =
        [[NSFileManager defaultManager] enumeratorAtPath:bundlePath];
    if (!enumerator) {
        return NO;
    }
    int64_t total = 0;
    NSUInteger entries = 0;
    for (NSString *relative in enumerator) {
        if (++entries > 10000 ||
            [relative componentsSeparatedByString:@"/"].count > 32) {
            return NO;
        }
        NSString *full =
            [bundlePath stringByAppendingPathComponent:relative];
        struct stat entryStat;
        if (lstat(full.fileSystemRepresentation, &entryStat) != 0) {
            return NO;
        }
        if (S_ISDIR(entryStat.st_mode)) {
            continue;
        }
        if (!S_ISREG(entryStat.st_mode) &&
            !S_ISLNK(entryStat.st_mode)) {
            return NO;
        }
        if (entryStat.st_size < 0 ||
            total > kLCTweakMaxExtractedBytes - entryStat.st_size) {
            return NO;
        }
        total += entryStat.st_size;
    }
    return YES;
}

/// Imports a .framework bundle directory: copies the whole bundle,
/// validates its executable is a real arm64 Mach-O, then attempts the
/// same rpath patch + ZSign flow as a .dylib import. A signing failure
/// still returns the item together with an error, so the UI never
/// claims a clean success for an unsigned framework.
- (void)importFrameworkAtURL:(NSURL *)fileURL
                  intoFolder:(NSString *)relativeFolderPath
                  completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
    // Bundle enumeration (x4) + whole-bundle copy is
    // synchronous file IO; off the caller's (main) queue.
    if ([NSThread isMainThread]) {
        dispatch_async(dispatch_get_global_queue(
                           QOS_CLASS_USER_INITIATED, 0), ^{
            [self importFrameworkAtURL:fileURL
                            intoFolder:relativeFolderPath
                            completion:completion];
        });
        return;
    }
    __block BOOL operationClaimed = NO;
    __block NSString *claimedPath = nil;
    void (^done)(LCUpdaterTweakItem *, NSError *) = ^(LCUpdaterTweakItem *item, NSError *error) {
        if (operationClaimed) {
            operationClaimed = NO;
            [self releaseOperationKeys:@[claimedPath]];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(item, error);
            }
        });
    };
    if (!LCUpdaterIsHostUI()) {
        done(nil, LCTweakError(LCLocalized(@"Please import the tweak from the LiveContainer main screen.")));
        return;
    }
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        // Framework import writes into the shared Tweaks
        // root like every other import; a secondary
        // instance must not race the main one.
        done(nil, multiLCError);
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    struct stat sourceStat;
    BOOL isDirectory = NO;
    if (!fileURL.isFileURL ||
        lstat(fileURL.path.fileSystemRepresentation, &sourceStat) != 0 ||
        S_ISLNK(sourceStat.st_mode) || !S_ISDIR(sourceStat.st_mode) ||
        ![fm fileExistsAtPath:fileURL.path isDirectory:&isDirectory] || !isDirectory) {
        done(nil, LCTweakError(LCLocalized(@"Not a valid .framework folder.")));
        return;
    }
    NSString *bundleName = fileURL.lastPathComponent;
    if (!bundleName.length || [bundleName hasPrefix:@"."] ||
        ![bundleName.lowercaseString hasSuffix:@".framework"] ||
        !LCTweakImportFolderIsValid(relativeFolderPath)) {
        done(nil, LCTweakError(LCLocalized(@"Not a valid .framework folder.")));
        return;
    }
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        done(nil, LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    // Claim before creating/checking anything at the
    // destination, like the dylib import path.
    claimedPath = relativeFolderPath.length
        ? [relativeFolderPath stringByAppendingFormat:@"/%@", bundleName]
        : bundleName;
    if (![self claimOperationKeys:@[claimedPath]]) {
        done(nil, LCTweakError(LCLocalized(@"Another operation is in progress. Please try again later.")));
        return;
    }
    operationClaimed = YES;
    NSString *directory = relativeFolderPath.length ? [root stringByAppendingPathComponent:relativeFolderPath] : root;
    // Component-by-component create/check, as the dylib
    // import (m14): no intermediate-directory creation
    // through an unchecked (possibly symlinked) chain.
    if (!LCTweakEnsureParentDirectory(root,
                                      relativeFolderPath ?: @"") ||
        (relativeFolderPath.length &&
         !LCTweakPathHasNoSymlinkComponents(
             root, relativeFolderPath))) {
        done(nil, LCTweakError(LCLocalized(@"Tweaks folder not found.")));
        return;
    }
    NSString *destination = [directory stringByAppendingPathComponent:bundleName];
    struct stat destinationStat;
    if (lstat(destination.fileSystemRepresentation,
              &destinationStat) == 0 ||
        lstat([destination stringByAppendingString:@".disabled"]
                  .fileSystemRepresentation,
              &destinationStat) == 0) {
        done(nil, LCTweakError(LCLocalized(@"A file with the same name already exists.")));
        return;
    }
    // m9: an enabled same-name framework in an overlapping
    // scope (global/ vs per-app) double-loads exactly like
    // a dylib duplicate; the folder-local exists check
    // above cannot see it.
    for (LCUpdaterTweakItem *existing in
         [self scanAllTweakItems]) {
        if (existing.isFramework && existing.isEnabled &&
            [LCTweakNameKey(existing.displayName)
                isEqualToString:LCTweakNameKey(bundleName)] &&
            ![LCTweakNameKey(existing.relativePath)
                isEqualToString:LCTweakNameKey(claimedPath)] &&
            LCUpdaterTweakConflictScopesOverlapForHost(
                claimedPath, existing.relativePath,
                [self usesGlobalTweakFolder])) {
            done(nil, LCTweakError(LCLocalized(
                @"A file with the same name already exists.")));
            return;
        }
    }
    if (LCTweakBundleHasEscapingSymlink(fileURL.path)) {
        done(nil, LCTweakError(LCLocalized(@"The executable in this .framework points outside the bundle. Import cancelled.")));
        return;
    }
    if (!LCTweakBundleWithinCaps(fileURL.path)) {
        done(nil, LCTweakError(LCLocalized(@"Not a valid .framework folder.")));
        return;
    }
    // The executable is CFBundleExecutable from Info.plist, or the file
    // named like the bundle when the plist is missing. The
    // plist is read capped + no-follow: a huge or symlinked
    // Info.plist was parsed whole from wherever it pointed.
    NSString *executableName = nil;
    NSData *plistData = LCTweakReadFileCapped(
        [fileURL.path stringByAppendingPathComponent:@"Info.plist"],
        kLCTweakMaxPlistBytes, NO, NO);
    id infoPlist = plistData.length
        ? [NSPropertyListSerialization
              propertyListWithData:plistData
                           options:NSPropertyListImmutable
                            format:nil error:nil]
        : nil;
    if ([infoPlist isKindOfClass:[NSDictionary class]]) {
        executableName = LCSafeString(infoPlist[@"CFBundleExecutable"]);
    }
    if (!executableName.length) {
        executableName = [bundleName stringByDeletingPathExtension];
    }
    // #5: CFBundleExecutable comes from the package itself, so it must be
    // a plain file name. A ".." or "sub/dir" value would make the reads
    // below — and the chmod/patch/sign after the copy — touch files
    // outside the framework.
    if ([executableName containsString:@"/"] ||
        [executableName isEqualToString:@"."] ||
        [executableName isEqualToString:@".."]) {
        done(nil, LCTweakError(LCLocalized(@"Invalid executable name in this .framework.")));
        return;
    }
    NSString *executablePath = [fileURL.path stringByAppendingPathComponent:executableName];
    // The executable may itself be a symlink: resolve it and require the
    // target to stay inside the source framework before reading it.
    NSString *canonicalSource = [executablePath stringByResolvingSymlinksInPath];
    NSString *canonicalFramework = [fileURL.path stringByResolvingSymlinksInPath];
    // Name-key prefix: the canonical spelling's case may
    // differ from the bundle path's on a case-insensitive
    // volume; exact hasPrefix: refused legal bundles (m9).
    if (![LCTweakNameKey(canonicalSource)
            hasPrefix:[LCTweakNameKey(canonicalFramework)
                          stringByAppendingString:@"/"]]) {
        done(nil, LCTweakError(LCLocalized(@"The executable in this .framework points outside the bundle. Import cancelled.")));
        return;
    }
    if (!LCTweakFileSizeWithinCap(canonicalSource,
                                  kLCTweakMaxDylibBytes)) {
        done(nil, LCTweakError(LCLocalized(@"This .framework does not contain a valid arm64 Mach-O executable.")));
        return;
    }
    NSData *executableData = LCTweakReadFileCapped(
        canonicalSource, kLCTweakMaxDylibBytes, NO, NO);
    // Complete, not header-only: segments/code signature must
    // lie inside the buffer, or a truncated executable was
    // copied, patched and signed as if whole.
    if (!executableData.length ||
        !LCUpdaterDataIsMachODylib(executableData) ||
        !LCTweakMachODataIsComplete(executableData)) {
        done(nil, LCTweakError(LCLocalized(@"This .framework does not contain a valid arm64 Mach-O executable.")));
        return;
    }
    NSError *copyError = nil;
    if (![fm copyItemAtPath:fileURL.path toPath:destination error:&copyError]) {
        // A failed copy can leave a partial bundle behind;
        // remove it (it did not exist before the claim) so a
        // retry is not blocked by "already exists" forever.
        struct stat partialStat;
        if (lstat(destination.fileSystemRepresentation,
                  &partialStat) == 0 &&
            !S_ISLNK(partialStat.st_mode)) {
            [fm removeItemAtPath:destination error:nil];
        }
        done(nil, copyError ?: LCTweakError(LCLocalized(@"Unable to write the temporary file.")));
        return;
    }
    if (LCTweakBundleHasEscapingSymlink(destination) ||
        !LCTweakBundleWithinCaps(destination)) {
        [fm removeItemAtPath:destination error:nil];
        done(nil, LCTweakError(LCLocalized(@"Not a valid .framework folder.")));
        return;
    }
    NSString *destinationExecutable = [destination stringByAppendingPathComponent:executableName];
    // Same check on the copied bundle: a symlinked executable must resolve
    // inside it before anything modifies it. Never chmod/patch/sign a
    // file outside the copied bundle.
    NSString *canonicalDestination = [destinationExecutable stringByResolvingSymlinksInPath];
    NSString *canonicalBundle = [destination stringByResolvingSymlinksInPath];
    if (![LCTweakNameKey(canonicalDestination)
            hasPrefix:[LCTweakNameKey(canonicalBundle)
                          stringByAppendingString:@"/"]]) {
        [[NSFileManager defaultManager] removeItemAtPath:destination error:nil];
        done(nil, LCTweakError(LCLocalized(@"The executable in this .framework points outside the bundle. Import cancelled.")));
        return;
    }
    // Reverify the copied executable, not just the source:
    // a truncated/swapped copy was chmodded, patched and
    // signed on the source check alone.
    NSData *copiedData = LCTweakReadFileCapped(
        canonicalDestination, kLCTweakMaxDylibBytes, NO, NO);
    if (!copiedData.length ||
        !LCUpdaterDataIsMachODylib(copiedData) ||
        !LCTweakMachODataIsComplete(copiedData)) {
        [fm removeItemAtPath:destination error:nil];
        done(nil, LCTweakError(LCLocalized(@"This .framework does not contain a valid arm64 Mach-O executable.")));
        return;
    }
    chmod(destinationExecutable.fileSystemRepresentation, 0755);
    struct stat prePatchStat;
    memset(&prePatchStat, 0, sizeof(prePatchStat));
    BOOL prePatchKnown =
        lstat(canonicalDestination.fileSystemRepresentation,
              &prePatchStat) == 0;
    LCTweakTryPatchRPath(destinationExecutable);
    // Recompute after the patch (same inode, complete
    // Mach-O) before signing/publishing the bundle.
    struct stat postPatchStat;
    memset(&postPatchStat, 0, sizeof(postPatchStat));
    NSData *patchedData = LCTweakReadFileCapped(
        canonicalDestination, kLCTweakMaxDylibBytes, NO, NO);
    if (!prePatchKnown ||
        lstat(canonicalDestination.fileSystemRepresentation,
              &postPatchStat) != 0 ||
        !S_ISREG(postPatchStat.st_mode) ||
        postPatchStat.st_dev != prePatchStat.st_dev ||
        postPatchStat.st_ino != prePatchStat.st_ino ||
        !patchedData.length ||
        !LCUpdaterDataIsMachODylib(patchedData) ||
        !LCTweakMachODataIsComplete(patchedData)) {
        [fm removeItemAtPath:destination error:nil];
        done(nil, LCTweakError(LCLocalized(@"This .framework does not contain a valid arm64 Mach-O executable.")));
        return;
    }
    NSString *relativePath = relativeFolderPath.length
        ? [relativeFolderPath stringByAppendingFormat:@"/%@", bundleName]
        : bundleName;
    LCUpdaterTweakItem *item = [self itemForFileName:bundleName fullPath:destination relativePath:relativePath];
    [self signFileURLs:@[[NSURL fileURLWithPath:destinationExecutable]] completion:^(BOOL success, NSString *message) {
        if (success) {
            done(item, nil);
        } else {
            done(item, LCTweakError(LCLocalizedFormat(@"Imported, but signing failed: %@", message ?: LCLocalized(@"Signing failed."))));
        }
    }];
}

- (void)importLocalFileAtURL:(NSURL *)fileURL
                  intoFolder:(NSString *)relativeFolderPath
                  completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *))completion {
    // nil/empty folder is Global (global/ on new LC);
    // covers .dylib, .deb and .framework alike.
    relativeFolderPath =
        [self normalizedImportFolder:relativeFolderPath];
    void (^done)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *) = ^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(items, kind, error);
            }
        });
    };
    NSError *multiLCError = nil;
    if (!LCTweakMultiLCGuardAllows(&multiLCError)) {
        done(nil, nil, multiLCError);
        return;
    }
    if (!fileURL.isFileURL) {
        done(nil, nil, LCTweakError(LCLocalized(@"Not a valid local file.")));
        return;
    }
    NSString *suffix = [fileURL.path.lowercaseString copy];
    NSString *kind = nil;
    if ([suffix hasSuffix:@".deb"]) {
        kind = @"deb";
    } else if ([suffix hasSuffix:@".dylib"]) {
        kind = @"direct";
    } else if ([suffix hasSuffix:@".framework"]) {
        kind = @"framework";
    } else {
        done(nil, nil, LCTweakError(LCLocalized(@"Only .dylib, .deb and .framework files are supported.")));
        return;
    }
    if ([kind isEqualToString:@"framework"]) {
        [self importFrameworkAtURL:fileURL intoFolder:relativeFolderPath completion:^(LCUpdaterTweakItem *item, NSError *importError) {
            if (!item) {
                done(nil, kind, importError);
                return;
            }
            done(@[item], kind, importError);
        }];
        return;
    }
    // Size-check + read off the caller's (main) queue:
    // a .deb at the cap is a quarter-GB synchronous read.
    dispatch_async(dispatch_get_global_queue(
                       QOS_CLASS_USER_INITIATED, 0), ^{
    // Size-check by lstat before reading: a multi-GB local
    // file used to be loaded whole (jetsam) before the
    // Mach-O/.deb caps downstream ever saw it.
    int64_t cap = [kind isEqualToString:@"deb"]
        ? kLCTweakMaxDebBytes : kLCTweakMaxDylibBytes;
    if (!LCTweakFileSizeWithinCap(fileURL.path, cap)) {
        done(nil, kind, LCTweakError(LCLocalized(@"Could not read this file.")));
        return;
    }
    NSData *data = LCTweakReadFileCapped(fileURL.path, cap,
                                         YES, NO);
    if (!data.length || (int64_t)data.length > cap) {
        done(nil, kind, LCTweakError(LCLocalized(@"Could not read this file.")));
        return;
    }
    if ([kind isEqualToString:@"direct"]) {
        [self importDylibData:data fileName:fileURL.lastPathComponent intoFolder:relativeFolderPath completion:^(LCUpdaterTweakItem *item, NSError *importError) {
            if (!item) {
                done(nil, kind, importError);
                return;
            }
            done(@[item], kind, importError);
        }];
        return;
    }
    [self importDebData:data intoFolder:relativeFolderPath completion:^(NSArray<LCUpdaterTweakItem *> *items, NSError *importError) {
        done(items, kind, importError);
    }];
    });
}

@end
