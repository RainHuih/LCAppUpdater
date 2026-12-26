// LCAppUpdater — Tweaks takeover: scan, enable/disable, delete, rename,
// sign, update sources, check/install updates, import.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterTweaks.h"
#import "LCUpdaterAutoCheckPolicy.h"
#import "LCUpdaterBadgePolicy.h"
#import "LCUpdaterCore.h"
#import "LCUpdaterDownloadURLPolicy.h"
#import "LCUpdaterDeb.h"
#import "LCUpdaterLocalization.h"
#import "LCUpdaterLog.h"
#import "LCUpdaterMachO.h"
#import "LCUpdaterModel.h"
#import "LCUpdaterNotifications.h"
#import "LCUpdaterRepoImportPolicy.h"
#import "LCUpdaterService.h"
#import "LCUpdaterStoragePolicy.h"
#import <dlfcn.h>
#import <mach-o/loader.h>
#import <objc/message.h>
#import <sys/stat.h>
#import <unistd.h>

NSString * const LCUpdaterTweakSourcesDefaultsKey = @"LCAppUpdaterTweakSources";
NSString * const LCUpdaterTweakUpdatesDidChangeNotification = @"LCUpdaterTweakUpdatesDidChange";

typedef id (*LCTweakIdImp)(id, SEL);
typedef id (*LCTweakSignFilesImp)(id, SEL, NSArray *, void (^)(BOOL, NSError *));

static NSError *LCTweakError(NSString *message) {
    return [NSError errorWithDomain:@"LCAppUpdater.Tweaks" code:1 userInfo:@{NSLocalizedDescriptionKey: message ?: LCLocalized(@"Unknown Error")}];
}

// ---------------------------------------------------------------------------
// rpath patch (best-effort)
// ---------------------------------------------------------------------------
// Signatures verified against LiveContainer's LCMachOUtils.h:
//   NSString *LCParseMachO(const char *path, bool readOnly,
//                          LCParseMachOCallback callback);
//   void LCPatchAddRPath(const char *path, struct mach_header_64 *header);
// Both are resolved from the host binary at runtime. If LiveContainer ever
// stops exporting them, patching is skipped silently — the file still
// imports and signs; only CydiaSubstrate-linked tweaks might then fail to
// load, exactly as with a manual import through LC's Tweaks page.

typedef void (^LCTweakParseMachOCallback)(const char *path, struct mach_header_64 *header, int fd, void *filePtr);
typedef NSString * (*LCTweakParseMachOImp)(const char *, bool, LCTweakParseMachOCallback);
typedef void (*LCTweakPatchAddRPathImp)(const char *, struct mach_header_64 *);

static void LCTweakTryPatchRPath(NSString *path) {
    LCTweakParseMachOImp parse = (LCTweakParseMachOImp)dlsym(RTLD_DEFAULT, "LCParseMachO");
    LCTweakPatchAddRPathImp patch = (LCTweakPatchAddRPathImp)dlsym(RTLD_DEFAULT, "LCPatchAddRPath");
    if (!parse || !patch) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            LCUpdaterLog(@"Tweak rpath patch unavailable (LCParseMachO/LCPatchAddRPath missing)");
        });
        return;
    }
    @try {
        parse(path.fileSystemRepresentation, false, ^(const char *p, struct mach_header_64 *header, __unused int fd, __unused void *filePtr) {
            if (p && header) {
                patch(p, header);
            }
        });
    } @catch (NSException *exception) {
        // Patching is best-effort; never fail an import over it.
        LCUpdaterLog(@"Tweak rpath patch failed for %@: %@",
                     path.lastPathComponent,
                     exception.reason ?: exception.name);
    }
}

// ---------------------------------------------------------------------------
// LCUpdaterTweakItem
// ---------------------------------------------------------------------------

@implementation LCUpdaterTweakItem
- (BOOL)isGlobal {
    return [self.relativePath rangeOfString:@"/"].location == NSNotFound;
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
/// Extracted index (NSNumber) -> disabled conflict copy beside
/// the target, when both copies exist.
@property (nonatomic, copy) NSDictionary<NSNumber *, LCUpdaterTweakItem *> *conflictsByIndex;
@property (nonatomic, copy, readwrite) NSArray<LCUpdaterTweakItem *> *existingItems;
@property (nonatomic, copy, readwrite) NSArray<LCUpdaterTweakItem *> *conflictDisabledItems;
@property (nonatomic, assign) BOOL consumed;
@end

@implementation LCUpdaterDebImportPlan
- (BOOL)hasExistingCopies {
    return self.existingItems.count > 0;
}
- (BOOL)hasConflictPair {
    return self.conflictDisabledItems.count > 0;
}
- (NSArray<NSString *> *)existingDisplayNames {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in self.existingItems) {
        BOOL seen = NO;
        for (NSString *name in names) {
            if ([name caseInsensitiveCompare:item.displayName] ==
                    NSOrderedSame) {
                seen = YES;
                break;
            }
        }
        if (!seen) {
            [names addObject:item.displayName];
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
- (void)discardCachedUpdateResultsForRelativePath:(NSString *)relativePath
                                           notify:(BOOL)notify;
- (void)checkUpdateForItem:(LCUpdaterTweakItem *)item
    preserveCachedResultOnFailure:(BOOL)preserve
                completion:(void (^)(LCUpdaterTweakUpdateInfo *, NSError *))completion;
- (void)checkAllUpdatesForItems:(NSArray<LCUpdaterTweakItem *> *)items
    preserveCachedResultsOnFailure:(BOOL)preserve
                     completion:(void (^)(NSDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *,
                                          NSDictionary<NSString *, NSError *> *))completion;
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
        NSString *path = LCUpdaterTweakPathByStrippingDisabled(
            item.relativePath).lowercaseString;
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
    NSString *path = LCUpdaterTweakPathByStrippingDisabled(
        relativePath).lowercaseString;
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
    NSMutableDictionary<NSString *, NSArray *> *errors =
        [self sharedSourceErrors];
    NSString *childPrefix = [oldPrefix stringByAppendingString:@"/"];
    for (NSString *key in errors.allKeys) {
        if (![key isEqualToString:oldPrefix] &&
            ![key hasPrefix:childPrefix]) {
            continue;
        }
        NSString *rest = [key isEqualToString:oldPrefix]
            ? @"" : [key substringFromIndex:childPrefix.length];
        NSString *newKey = rest.length
            ? [newPrefix stringByAppendingFormat:@"/%@", rest]
            : newPrefix;
        errors[newKey] = errors[key];
        [errors removeObjectForKey:key];
    }
    [[self sharedStateLock] unlock];
}

- (void)removeSourceErrorsWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    [[self sharedStateLock] lock];
    NSMutableDictionary<NSString *, NSArray *> *errors =
        [self sharedSourceErrors];
    NSString *childPrefix = [prefix stringByAppendingString:@"/"];
    for (NSString *key in errors.allKeys) {
        if ([key isEqualToString:prefix] ||
            [key hasPrefix:childPrefix]) {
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
    NSString *childPrefix = [relativePath stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in [self mutableSharedUpdateResults]) {
        if ([key isEqualToString:relativePath] || [key hasPrefix:childPrefix]) {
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
    if (!info || !relativePath.length) {
        return;
    }
    [self discardCachedUpdateResultsForRelativePath:relativePath notify:NO];
    [[self sharedStateLock] lock];
    [self mutableSharedUpdateResults][relativePath] = info;
    [[self sharedStateLock] unlock];
    [[NSNotificationCenter defaultCenter]
        postNotificationName:LCUpdaterTweakUpdatesDidChangeNotification object:nil];
}

+ (NSString *)fingerprintForSource:(LCUpdaterTweakSource *)source {
    if (!source) {
        return @"";
    }
    return [source identityFingerprint];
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
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [self mutableOriginalPayloadHashes];
    NSString *variant = LCUpdaterRegistryKeyForPath(all, relativePath);
    if (variant && ![variant isEqualToString:relativePath]) {
        [all removeObjectForKey:variant];
    }
    all[relativePath] = sha;
    [defaults setObject:all forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
}

- (void)migrateOriginalHashesFromPrefix:(NSString *)oldPrefix toPrefix:(NSString *)newPrefix {
    if (!oldPrefix.length || !newPrefix.length ||
        [oldPrefix isEqualToString:newPrefix]) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [self mutableOriginalPayloadHashes];
    if (!all.count) {
        return;
    }
    NSString *childPrefix = [oldPrefix stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in all) {
        if ([key caseInsensitiveCompare:oldPrefix] == NSOrderedSame ||
            [key.lowercaseString hasPrefix:childPrefix.lowercaseString]) {
            [keys addObject:key];
        }
    }
    if (keys.count == 0) {
        return;
    }
    for (NSString *key in keys) {
        NSString *rest = key.length == oldPrefix.length ? @"" : [key substringFromIndex:childPrefix.length];
        NSString *newKey = rest.length ? [newPrefix stringByAppendingFormat:@"/%@", rest] : newPrefix;
        all[newKey] = all[key];
        [all removeObjectForKey:key];
    }
    [defaults setObject:all forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
}

- (void)removeOriginalHashesWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary *all = [self mutableOriginalPayloadHashes];
    if (!all.count) {
        return;
    }
    NSString *childPrefix = [prefix stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    for (NSString *key in all) {
        if ([key caseInsensitiveCompare:prefix] == NSOrderedSame ||
            [key.lowercaseString hasPrefix:childPrefix.lowercaseString]) {
            [keys addObject:key];
        }
    }
    if (keys.count == 0) {
        return;
    }
    for (NSString *key in keys) {
        [all removeObjectForKey:key];
    }
    [defaults setObject:all forKey:LCUpdaterTweakOriginalSHA256DefaultsKey];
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
    item.isEnabled = ![fileName hasSuffix:@".disabled"];
    NSString *base = item.isEnabled ? fileName : [fileName substringToIndex:fileName.length - @".disabled".length];
    item.displayName = base;
    item.isFramework = isDirectory && [base.lowercaseString hasSuffix:@".framework"];
    item.isFolder = isDirectory && !item.isFramework;
    item.isTweakLoader = !isDirectory && [base isEqualToString:@"TweakLoader.dylib"];
    item.isSelfPlugin = !isDirectory &&
        [self isSelfPluginRelativePath:relativePath];
    if (!isDirectory) {
        NSDictionary *attributes = [fm attributesOfItemAtPath:fullPath error:nil];
        item.size = LCSafeNumber(attributes[NSFileSize]);
        item.modificationDate = LCSafeDate(attributes[NSFileModificationDate]);
    }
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
            -[cached[1] timeIntervalSinceNow] < 1.0) {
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
            _scanCache[directory] =
                @[dirMtime, [NSDate date], [items copy]];
        }
    }
    return items;
}

- (NSArray<LCUpdaterTweakItem *> *)scanRootItems {
    NSString *root = [self tweaksRootPath];
    if (!root.length) {
        return @[];
    }
    return [self scanItemsInDirectory:root relativePrefix:@""];
}

- (NSArray<LCUpdaterTweakItem *> *)scanFolderItems:(NSString *)relativeFolderPath {
    NSString *root = [self tweaksRootPath];
    if (!root.length || !relativeFolderPath.length) {
        return @[];
    }
    NSString *directory = [root stringByAppendingPathComponent:relativeFolderPath];
    struct stat folderStat;
    if (lstat(directory.fileSystemRepresentation, &folderStat) != 0 ||
        S_ISLNK(folderStat.st_mode) || !S_ISDIR(folderStat.st_mode)) {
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
        }
        return _registryCache;
    }
}

- (void)registryDefaultsChanged {
    @synchronized (self) {
        _registryCache = nil;
    }
}

- (void)saveRegistry:(NSDictionary *)registry {
    [[NSUserDefaults standardUserDefaults] setObject:registry forKey:LCUpdaterTweakSourcesDefaultsKey];
    @synchronized (self) {
        _registryCache = registry;
    }
}

- (BOOL)isSelfPluginRelativePath:(NSString *)relativePath {
    return LCUpdaterIsSelfPluginRelativePath(relativePath,
                                             [self ownRelativePath]);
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
    NSString *key = LCUpdaterRegistryKeyForPath(registry, relativePath);
    return key ? [LCUpdaterTweakSource fromDictionary:registry[key]] : nil;
}

- (void)saveSource:(LCUpdaterTweakSource *)source forRelativePath:(NSString *)relativePath {
    [self saveSource:source forRelativePath:relativePath fillMissingSHA:YES];
}

- (void)saveSource:(LCUpdaterTweakSource *)source
    forRelativePath:(NSString *)relativePath
    fillMissingSHA:(BOOL)fillMissingSHA {
    if (!source || !relativePath.length ||
        [self isSelfPluginRelativePath:relativePath]) {
        // #34: the official self source is fixed; never persist a
        // registry entry that could re-point it.
        return;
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
            NSString *root = [self tweaksRootPath];
            NSString *path = root.length ? [root stringByAppendingPathComponent:relativePath] : nil;
            NSData *data = path.length ? [NSData dataWithContentsOfFile:path] : nil;
            if (data.length) {
                source.installedSHA256 = LCSHA256HexOfData(data);
            }
        }
    }
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    // Drop a case-only variant key so the entry lives under the
    // file's current spelling exactly once.
    NSString *variant = LCUpdaterRegistryKeyForPath(registry, relativePath);
    if (variant && ![variant isEqualToString:relativePath]) {
        [registry removeObjectForKey:variant];
    }
    registry[relativePath] = [source dictionaryValue];
    [self saveRegistry:registry];
}

- (void)removeSourceForRelativePath:(NSString *)relativePath {
    if (!relativePath.length ||
        [self isSelfPluginRelativePath:relativePath]) {
        // #34: the official self source cannot be unbound.
        return;
    }
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    NSString *key = LCUpdaterRegistryKeyForPath(registry, relativePath);
    if (key) {
        [registry removeObjectForKey:key];
    }
    [self saveRegistry:registry];
}

- (void)migrateRegistryFromPrefix:(NSString *)oldPrefix toPrefix:(NSString *)newPrefix {
    if (!oldPrefix.length || !newPrefix.length ||
        [oldPrefix isEqualToString:newPrefix]) {
        return;
    }
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSString *childPrefix = [oldPrefix stringByAppendingString:@"/"];
    for (NSString *key in registry) {
        // Case-insensitive: a case-only rename must still move
        // its registry entry to the new spelling.
        if ([key caseInsensitiveCompare:oldPrefix] == NSOrderedSame ||
            [key.lowercaseString hasPrefix:childPrefix.lowercaseString]) {
            [keys addObject:key];
        }
    }
    if (keys.count == 0) {
        return;
    }
    for (NSString *key in keys) {
        NSString *rest = key.length == oldPrefix.length ? @"" : [key substringFromIndex:childPrefix.length];
        NSString *newKey = rest.length ? [newPrefix stringByAppendingFormat:@"/%@", rest] : newPrefix;
        registry[newKey] = registry[key];
        [registry removeObjectForKey:key];
    }
    [self saveRegistry:registry];
}

- (void)removeRegistryKeysWithPrefix:(NSString *)prefix {
    if (!prefix.length) {
        return;
    }
    NSMutableDictionary *registry = [[self loadRegistry] mutableCopy];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSString *childPrefix = [prefix stringByAppendingString:@"/"];
    for (NSString *key in registry) {
        if ([key caseInsensitiveCompare:prefix] == NSOrderedSame ||
            [key.lowercaseString hasPrefix:childPrefix.lowercaseString]) {
            [keys addObject:key];
        }
    }
    for (NSString *key in keys) {
        [registry removeObjectForKey:key];
    }
    if (keys.count > 0) {
        [self saveRegistry:registry];
    }
}

// ---------------------------------------------------------------------------
// File operations
// ---------------------------------------------------------------------------

- (BOOL)setItem:(LCUpdaterTweakItem *)item enabled:(BOOL)enabled error:(NSError **)error {
    if (!item) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    if (item.isTweakLoader) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be disabled."));
        }
        return NO;
    }
    if (item.isEnabled == enabled) {
        return YES;
    }
    NSString *newFileName = enabled
        ? item.displayName
        : [item.displayName stringByAppendingString:@".disabled"];
    NSString *newPath = [[item.fullPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:newFileName];
    NSError *moveError = nil;
    if (![[NSFileManager defaultManager] moveItemAtPath:item.fullPath toPath:newPath error:&moveError]) {
        if (error) {
            *error = moveError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    NSString *parentPrefix = [item.relativePath stringByDeletingLastPathComponent];
    NSString *newRelativePath = [parentPrefix isEqualToString:@""]
        ? newFileName
        : [parentPrefix stringByAppendingFormat:@"/%@", newFileName];
    [self migrateRegistryFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self migrateSourceErrorsFromPrefix:item.relativePath
                               toPrefix:newRelativePath];
    // Same as rename: the original-payload hash stash must follow the
    // enable/disable rename, or a later saved source falls back to the
    // patched on-disk hash and reports a phantom update.
    [self migrateOriginalHashesFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    if (!LCUpdaterMoveTweakBackups([self tweakBackupsRootPath], item.relativePath, newRelativePath, item.isFolder)) {
        LCUpdaterLog(@"Backup migration failed for %@ -> %@", item.relativePath, newRelativePath);
    }
    return YES;
}

- (BOOL)deleteItem:(LCUpdaterTweakItem *)item error:(NSError **)error {
    if (!item) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    if (item.isTweakLoader) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be deleted."));
        }
        return NO;
    }
    NSError *removeError = nil;
    if (![[NSFileManager defaultManager] removeItemAtPath:item.fullPath error:&removeError]) {
        if (error) {
            *error = removeError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return NO;
    }
    [self removeRegistryKeysWithPrefix:item.relativePath];
    [self removeSourceErrorsWithPrefix:item.relativePath];
    [self removeOriginalHashesWithPrefix:item.relativePath];
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    if (!LCUpdaterRemoveTweakBackups([self tweakBackupsRootPath], item.relativePath, item.isFolder)) {
        LCUpdaterLog(@"Backup cleanup failed for %@", item.relativePath);
    }
    return YES;
}

/// 1.5.1: create a top-level per-app folder (LiveContainer's own
/// Tweaks page has this; the plugin's tab did not).
- (nullable LCUpdaterTweakItem *)createFolderWithName:(NSString *)name
                                               error:(NSError **)error {
    NSString *trimmed = [LCSafeString(name) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || [trimmed containsString:@"/"] ||
        [trimmed hasPrefix:@"."] || [trimmed isEqualToString:@".."]) {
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
        if ([item caseInsensitiveCompare:trimmed] == NSOrderedSame) {
            if (error) {
                *error = LCTweakError(LCLocalizedFormat(@"A file or folder with that name already exists: %@.", trimmed));
            }
            return nil;
        }
    }
    NSString *path = [root stringByAppendingPathComponent:trimmed];
    NSError *createError = nil;
    if (![fm createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:&createError]) {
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
    if (item.isTweakLoader) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be renamed."));
        }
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
        return item;
    }
    NSString *newPath = [[item.fullPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:newFileName];
    // A case-only rename targets the same file on a
    // case-insensitive filesystem: fileExistsAtPath: says YES
    // and a direct move may refuse. Route it through a temp
    // name so the new spelling actually lands.
    BOOL caseOnlyRename =
        [newFileName caseInsensitiveCompare:item.fileName] ==
            NSOrderedSame;
    if (!caseOnlyRename &&
        [[NSFileManager defaultManager] fileExistsAtPath:newPath]) {
        if (error) {
            *error = LCTweakError(LCLocalized(@"A file with the same name already exists."));
        }
        return nil;
    }
    NSError *moveError = nil;
    BOOL moved = NO;
    if (caseOnlyRename) {
        NSString *tempPath = [item.fullPath stringByAppendingFormat:
            @".%@.rename", NSUUID.UUID.UUIDString];
        moved = [[NSFileManager defaultManager]
                    moveItemAtPath:item.fullPath
                            toPath:tempPath error:&moveError] &&
                [[NSFileManager defaultManager]
                    moveItemAtPath:tempPath
                            toPath:newPath error:&moveError];
        if (!moved &&
            [[NSFileManager defaultManager] fileExistsAtPath:tempPath] &&
            ![[NSFileManager defaultManager]
                fileExistsAtPath:item.fullPath]) {
            // Best effort: put the file back under its old name.
            [[NSFileManager defaultManager] moveItemAtPath:tempPath
                                                    toPath:item.fullPath
                                                     error:nil];
        }
    } else {
        moved = [[NSFileManager defaultManager]
                    moveItemAtPath:item.fullPath
                            toPath:newPath error:&moveError];
    }
    if (!moved) {
        if (error) {
            *error = moveError ?: LCTweakError(LCLocalized(@"Unknown Error"));
        }
        return nil;
    }
    NSString *parentPrefix = [item.relativePath stringByDeletingLastPathComponent];
    NSString *newRelativePath = [parentPrefix isEqualToString:@""]
        ? newFileName
        : [parentPrefix stringByAppendingFormat:@"/%@", newFileName];
    [self migrateRegistryFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self migrateSourceErrorsFromPrefix:item.relativePath
                               toPrefix:newRelativePath];
    [self migrateOriginalHashesFromPrefix:item.relativePath toPrefix:newRelativePath];
    [self discardCachedUpdateResultsForRelativePath:item.relativePath];
    if (!LCUpdaterMoveTweakBackups([self tweakBackupsRootPath], item.relativePath, newRelativePath, item.isFolder)) {
        LCUpdaterLog(@"Backup migration failed for %@ -> %@", item.relativePath, newRelativePath);
    }
    return [self itemForFileName:newFileName fullPath:newPath relativePath:newRelativePath];
}

// ---------------------------------------------------------------------------
// Signing (same LCUtils selectors as self-update)
// ---------------------------------------------------------------------------

- (void)signFileURLs:(NSArray<NSURL *> *)urls
          completion:(void (^)(BOOL success, NSString * _Nullable message))completion {
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message);
            }
        });
    };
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
    NSArray<LCUpdaterTweakItem *> *items = relativeFolderPath.length
        ? [self scanFolderItems:relativeFolderPath]
        : [self scanRootItems];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in items) {
        if (item.isFolder || item.isFramework || !item.isEnabled) {
            continue;
        }
        if (![item.displayName.lowercaseString hasSuffix:@".dylib"]) {
            continue;
        }
        [urls addObject:[NSURL fileURLWithPath:item.fullPath]];
    }
    if (urls.count == 0) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(YES, LCLocalized(@"There are no tweaks in this folder that need signing."));
            }
        });
        return;
    }
    [self signFileURLs:urls completion:^(BOOL success, NSString *message) {
        if (completion) {
            completion(success, success
                ? LCLocalizedFormat(@"Tweaks signed: %lu", (unsigned long)urls.count)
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

/// Records whatever the server sent (missing fields keep their old value)
/// and persists the source, so the next HEAD has something to compare
/// against. Called after a successful check that produced a result.
- (void)updateHeadBaselineForSource:(LCUpdaterTweakSource *)source
                       fromResponse:(nullable NSHTTPURLResponse *)response
                       relativePath:(NSString *)relativePath {
    if (!source || !response || !relativePath.length) {
        return;
    }
    NSString *etag = [self headerValue:@"ETag" fromResponse:response];
    if (etag.length) {
        source.headETag = etag;
    }
    NSString *modified = [self headerValue:@"Last-Modified" fromResponse:response];
    if (modified.length) {
        source.headLastModified = modified;
    }
    NSNumber *length = LCTweakContentLength(
        [self headerValue:@"Content-Length" fromResponse:response]);
    if (length) {
        source.headContentLength = length;
    }
    [self saveSource:source forRelativePath:relativePath];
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

/// preserveCachedResultOnFailure (background badge checks, 1.5.21): a
/// failed recheck (offline, rate limit, 5xx) must not erase a previously
/// confirmed update from the badge. Manual checks keep the old
/// clear-on-failure behaviour.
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
        dispatch_async(dispatch_get_main_queue(), ^{
            if ((!info || error) && !preserve) {
                [self discardCachedUpdateResultsForRelativePath:item.relativePath];
            }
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
            if (result.available && info.assetSHA256.length && source.installedSHA256.length &&
                [info.assetSHA256 caseInsensitiveCompare:source.installedSHA256] == NSOrderedSame) {
                result.available = NO;
            }
            result.unknownInstalled = installed.length == 0;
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
        if (!url) {
            done(nil, LCTweakError(LCLocalized(@"That is not a valid URL.")));
            return;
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
            NSString *wanted = [item.displayName lowercaseString];
            NSString *match = nil;
            for (NSString *path in extracted) {
                if ([[path lastPathComponent].lowercaseString isEqualToString:wanted]) {
                    match = path;
                    break;
                }
            }
            if (!match && extracted.count == 1) {
                match = extracted.firstObject;
            }
            if (!match) {
                NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(nil, LCTweakError(LCLocalized(@"This .deb contains no .dylib with the same name as the installed file.")));
                return;
            }
            NSData *dylibData = [NSData dataWithContentsOfFile:match];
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
            result.extractedDylibPaths = extracted;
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
    dispatch_group_t group = dispatch_group_create();
    NSMutableDictionary<NSString *, LCUpdaterTweakUpdateInfo *> *results = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSError *> *errors = [NSMutableDictionary dictionary];
    for (LCUpdaterTweakItem *item in items) {
        if (item.isFolder || item.isFramework || item.isTweakLoader) {
            continue;
        }
        if (![self sourceForRelativePath:item.relativePath]) {
            continue;
        }
        dispatch_group_enter(group);
        [self checkUpdateForItem:item preserveCachedResultOnFailure:preserve completion:^(LCUpdaterTweakUpdateInfo *info, NSError *error) {
            @synchronized (results) {
                if (info) {
                    results[item.relativePath] = info;
                } else if (error) {
                    errors[item.relativePath] = error;
                }
            }
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        if (completion) {
            completion(results, errors);
        }
    });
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
    // One set for badge and notifications, disabled tweaks and
    // restored identifiers included consistently.
    return [self availableTweakUpdateIdentifiers].count;
}

- (NSArray<NSString *> *)availableTweakUpdateIdentifiers {
    [self restorePersistedTweakCheckResultIfNeeded];
    [self pruneStaleUpdateResults];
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
        if (!info.available || LCUpdaterBadgeKeyIsSelfPlugin(key, own) ||
            [self pathIsDisabled:key enabledPaths:enabled
                        disabledPaths:disabled]) {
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
        NSString *rest = [identifier substringFromIndex:@"tweak:".length];
        NSString *path = [rest componentsSeparatedByString:@"|"].firstObject ?: @"";
        if (LCUpdaterBadgeKeyIsSelfPlugin(path, own) ||
            [self pathIsDisabled:path enabledPaths:enabled
                        disabledPaths:disabled] ||
            ![enabled containsObject:path.lowercaseString] ||
            ![self sourceForRelativePath:path]) {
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
    NSMutableArray<LCUpdaterTweakItem *> *all = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in [self scanRootItems]) {
        if (item.isFolder) {
            [all addObjectsFromArray:[self scanFolderItems:item.relativePath]];
        } else {
            [all addObject:item];
        }
    }
    // Disabled tweaks are not checked in the background: their
    // updates neither count nor notify until re-enabled.
    NSMutableArray<LCUpdaterTweakItem *> *checkable = [NSMutableArray array];
    for (LCUpdaterTweakItem *item in all) {
        if (item.isEnabled && !item.isFramework && !item.isTweakLoader &&
            !item.isSelfPlugin &&
            [self sourceForRelativePath:item.relativePath]) {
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
        for (NSString *key in storeKeys) {
            [manager storeUpdateResult:results[key] forRelativePath:key];
        }
        // Sources deleted/renamed/re-identified since their result was
        // cached must not keep contributing to the badge.
        [manager pruneStaleUpdateResults];
        [manager persistTweakCheckResultSucceeded:
                     manager->_backgroundTweakCheckSucceeded
            identifiers:[manager availableTweakUpdateIdentifiers]];
        LCUpdaterLog(@"Background tweak update check: %lu available",
                     (unsigned long)[manager availableTweakUpdateCount]);
        LCUpdaterEvaluateUpdateNotification();
    }];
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
    return relativePath.length ? relativePath : nil;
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
    [self beginBackupUseForDestination:destination];
    BOOL result = [self backupDylibAtDestinationInUse:destination];
    [self endBackupUseForDestination:destination];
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
    if (!relativePath.length) {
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
        NSData *current = [NSData dataWithContentsOfFile:destination];
        if (current.length && [current isEqualToData:latestBackup]) {
            return YES;
        }
    }
    NSString *createdName = nil;
    if (!LCUpdaterTweakCreateBackup(backupsRoot, relativePath,
                                    destination, [NSDate date], 3, &createdName)) {
        LCUpdaterLog(@"Backup failed for %@: unsafe backup path or copy failed", relativePath);
        return NO;
    }
    return YES;
}

- (void)rollbackItem:(LCUpdaterTweakItem *)item
          completion:(void (^)(BOOL, NSString *, BOOL))completion {
    __block BOOL backupUseMarked = NO;
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        if (backupUseMarked) {
            backupUseMarked = NO;
            LCUpdaterTweakBackupUnmarkInUse(
                [self tweakBackupsRootPath], item.relativePath);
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
    if (!item || item.isFolder || item.isFramework || item.isTweakLoader) {
        done(NO, LCLocalized(@"This tweak cannot be rolled back."), NO);
        return;
    }
    LCUpdaterTweakBackupMarkInUse([self tweakBackupsRootPath],
                                  item.relativePath);
    backupUseMarked = YES;
    NSString *backupName = nil;
    NSData *data = LCUpdaterTweakReadLatestBackupData([self tweakBackupsRootPath],
                                                       item.relativePath, &backupName);
    if (!backupName.length) {
        done(NO, LCLocalized(@"No backup available to roll back to."), NO);
        return;
    }
    NSDate *backupDate = [self dateFromBackupFileName:backupName];
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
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
    [[LCUpdaterSelfUpdate sharedUpdater] installDylibData:data
                                            toDestination:item.fullPath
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
            [self saveSource:source forRelativePath:item.relativePath fillMissingSHA:NO];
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
    if (version.length) {
        source.installedVersion = version;
    }
    if (sha256.length) {
        source.installedSHA256 = sha256;
    }
    [self saveSource:source forRelativePath:relativePath];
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
    if (payloadSHA.length) {
        [self noteOriginalPayloadHash:payloadSHA
                      forRelativePath:relativePath];
    }
    LCUpdaterTweakSource *bound = existingSource ?: conflictSource;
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
        // HEAD baseline describes the remote file against the old
        // installed bytes; either replace invalidates that pairing.
        updated.headETag = nil;
        updated.headLastModified = nil;
        updated.headContentLength = nil;
        [self saveSource:updated forRelativePath:relativePath
          fillMissingSHA:NO];
        if (!existingSource && conflictRelativePath.length &&
            ![conflictRelativePath isEqualToString:relativePath]) {
            // Transferred off the disabled copy.
            [self removeSourceForRelativePath:conflictRelativePath];
        }
    }
    [self discardCachedUpdateResultsForRelativePath:relativePath];
    if (conflictRelativePath.length) {
        [self discardCachedUpdateResultsForRelativePath:
            conflictRelativePath];
    }
    [self clearSourceErrorForRelativePath:relativePath];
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
    // The plugin itself is a top-level (global) tweak. A nested path
    // would mean the install went somewhere the Tweaks tab does not list
    // as the plugin itself; record nothing rather than a wrong entry.
    if (!relativePath.length || [relativePath rangeOfString:@"/"].location != NSNotFound) { return; }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:relativePath];
    [self recordInstalledSource:source relativePath:relativePath version:version sha256:sha256];
    // Drop any cached "update available" result from a check that ran
    // before this self-update, so the Tweaks tab cannot keep showing the
    // stale badge until the next manual recheck.
    [self discardCachedUpdateResultsForRelativePath:relativePath];
}

- (void)autoMatchSHAForItem:(LCUpdaterTweakItem *)item
                 completion:(void (^)(BOOL, NSString *))completion {
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message);
            }
        });
    };
    if (!item || item.isFolder || item.isFramework || item.isTweakLoader) {
        done(NO, LCLocalized(@"Unknown Error"));
        return;
    }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
    if (!source || (![source.kind isEqualToString:@"direct"] && ![source.kind isEqualToString:@"deb"])) {
        done(NO, LCLocalized(@"Not a direct or .deb update source."));
        return;
    }
    NSURL *url = LCSafeURL(source.urlString, nil);
    if (!url) {
        done(NO, LCLocalized(@"That is not a valid URL."));
        return;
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
            NSString *wanted = [item.displayName lowercaseString];
            NSString *match = nil;
            for (NSString *path in extracted) {
                if ([[path lastPathComponent].lowercaseString isEqualToString:wanted]) {
                    match = path;
                    break;
                }
            }
            if (!match && extracted.count == 1) {
                match = extracted.firstObject;
            }
            NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
            if (!match) {
                [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
                done(NO, LCLocalized(@"This .deb contains no .dylib with the same name as the installed file."));
                return;
            }
            NSData *dylibData = [NSData dataWithContentsOfFile:match];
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
                [self saveSource:current forRelativePath:item.relativePath fillMissingSHA:NO];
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
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message);
            }
        });
    };
    if (!item || !info || !info.available) {
        done(NO, LCLocalized(@"No installable update is available. Check for an update first."));
        return;
    }
    if (item.isSelfPlugin) {
        // #34: nothing to pre-download; installInfo: streams the
        // asset and enforces the mandatory SHA-256 digest itself.
        done(YES, nil);
        return;
    }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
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
            NSString *wanted = item.displayName.lowercaseString;
            NSString *match = nil;
            for (NSString *path in extracted) {
                if ([path.lastPathComponent.lowercaseString isEqualToString:wanted]) {
                    match = path;
                    break;
                }
            }
            if (!match && extracted.count == 1) {
                match = extracted.firstObject;
            }
            NSData *dylibData = match ? [NSData dataWithContentsOfFile:match] : nil;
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
            // same as a .deb-kind check.
            info.extractedDylibPaths = extracted;
            info.extractionTempDir = tempDir;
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
    void (^done)(BOOL, NSString *, BOOL) = ^(BOOL ok, NSString *message, BOOL restart) {
        if (item) {
            LCUpdaterLog(@"Install %@: %@", item.displayName, ok ? @"succeeded" : (message ?: @"failed"));
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(ok, message, restart);
            }
        });
    };
    if (!item || !info || !info.available) {
        done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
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
        [[LCUpdaterSelfUpdate sharedUpdater] installInfo:info.releaseInfo
                                                progress:nil
                                              completion:^(BOOL success,
                                                           NSString *message,
                                                           BOOL restart) {
            done(success, message, restart);
        }];
        return;
    }
    LCUpdaterTweakSource *source = [self sourceForRelativePath:item.relativePath];
    // A GitHub source naming a .deb asset installs through the
    // extracted-dylib path below, like a .deb-kind source.
    BOOL githubDebAsset = [source.kind isEqualToString:@"github"] &&
        [source.assetName.lowercaseString hasSuffix:@".deb"];
    if ([source.kind isEqualToString:@"github"] && !githubDebAsset) {
        if (!info.downloadedData.length) {
            // Back-compat path (no prepare step): download, then retry.
            [self prepareUpdateForItem:item updateInfo:info
                            completion:^(BOOL prepared, NSString *message) {
                if (!prepared) {
                    done(NO, message, NO);
                    return;
                }
                [self installUpdateForItem:item updateInfo:info completion:completion];
            }];
            return;
        }
        NSData *data = info.downloadedData;
        NSString *sha = LCSHA256HexOfData(data);
        [[LCUpdaterSelfUpdate sharedUpdater] installDylibData:data
                                                toDestination:item.fullPath
                                                 versionLabel:info.version
                                                 needsRestart:needsRestart
                                                   completion:^(BOOL success, NSString *message, BOOL restart) {
            if (success) {
                [self recordInstalledSource:source relativePath:item.relativePath version:info.version sha256:sha];
            }
            done(success, message, restart);
        }];
        return;
    }
    if ([source.kind isEqualToString:@"direct"]) {
        NSData *data = info.downloadedData;
        if (!data.length) {
            done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
            return;
        }
        [[LCUpdaterSelfUpdate sharedUpdater] installDylibData:data
                                                toDestination:item.fullPath
                                                 versionLabel:nil
                                                 needsRestart:needsRestart
                                                   completion:^(BOOL success, NSString *message, BOOL restart) {
            if (success) {
                [self recordInstalledSource:source relativePath:item.relativePath version:nil sha256:info.sha256];
            }
            done(success, message, restart);
        }];
        return;
    }
    if ([source.kind isEqualToString:@"deb"] || githubDebAsset) {
        NSArray<NSString *> *extracted = info.extractedDylibPaths;
        if (extracted.count == 0) {
            if (githubDebAsset) {
                // Back-compat path (no prepare step): download,
                // extract, then retry.
                [self prepareUpdateForItem:item updateInfo:info
                                completion:^(BOOL prepared, NSString *message) {
                    if (!prepared) {
                        done(NO, message, NO);
                        return;
                    }
                    [self installUpdateForItem:item updateInfo:info completion:completion];
                }];
                return;
            }
            done(NO, LCLocalized(@"No installable update is available. Check for an update first."), NO);
            return;
        }
        NSString *tempDir = [[extracted.firstObject stringByDeletingLastPathComponent] copy];
        NSString *folder = [item.relativePath stringByDeletingLastPathComponent];
        NSString *root = [self tweaksRootPath];
        // Install every extracted dylib into the same folder, one by one.
        // The selected item's path is the install target for a single
        // dylib (#4); multi-dylib debs keep basename mapping.
        [self installExtractedDylibs:extracted
                              folder:folder
                                root:root
                              source:source
                  targetRelativePath:item.relativePath
                       needsRestart:needsRestart
                               index:0
                             success:0
                               error:nil
                          completion:^(NSUInteger installedCount, NSError *installError) {
            [[NSFileManager defaultManager] removeItemAtPath:tempDir error:nil];
            if (installError) {
                done(NO, LCUpdaterLocalizedErrorMessage(installError), NO);
                return;
            }
            if (githubDebAsset) {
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

// Recursive installer for the dylibs extracted from one .deb.
// targetRelativePath (nil for imports): when updating one selected tweak
// from a single-dylib .deb, install to that item's actual path (#4).
- (void)installExtractedDylibs:(NSArray<NSString *> *)paths
                        folder:(NSString *)folder
                          root:(NSString *)root
                        source:(LCUpdaterTweakSource *)source
            targetRelativePath:(nullable NSString *)targetRelativePath
                 needsRestart:(BOOL)needsRestart
                         index:(NSUInteger)index
                       success:(NSUInteger)successCount
                         error:(NSError *)error
                    completion:(void (^)(NSUInteger installedCount, NSError * _Nullable error))completion {
    if (error || index >= paths.count) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(successCount, error);
            }
        });
        return;
    }
    NSString *path = paths[index];
    NSString *fileName = [path lastPathComponent];
    // A .deb must never replace LiveContainer's loader
    // or this plugin itself, nor install hidden files
    // the scan cannot see (global review 2026-12-26).
    if ([fileName hasPrefix:@"."] ||
        [fileName.lowercaseString isEqualToString:@"lcappupdater.dylib"]) {
        [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount error:LCTweakError(LCLocalized(@"This .deb contains a file that cannot be installed as a tweak.")) completion:completion];
        return;
    }
    if ([fileName.lowercaseString isEqualToString:@"tweakloader.dylib"]) {
        [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount error:LCTweakError(LCLocalized(@"TweakLoader.dylib is LiveContainer's built-in loader and cannot be installed from a .deb.")) completion:completion];
        return;
    }
    NSString *relativePath = [folder isEqualToString:@""]
        ? fileName
        : [folder stringByAppendingFormat:@"/%@", fileName];
    NSString *destination = [root stringByAppendingPathComponent:relativePath];
    NSString *installDestination = destination;
    NSString *installRelativePath = relativePath;
    // #4: when updating one selected tweak from a single-dylib .deb,
    // install to the selected item's actual path. The basename rule below
    // gets it wrong when both Foo.dylib and Foo.dylib.disabled exist (it
    // always picks the disabled copy) and when the item was renamed (it
    // installs the archive's original name beside the renamed file).
    BOOL targetUsed = NO;
    if (index == 0 && paths.count == 1 && targetRelativePath.length > 0) {
        NSString *targetBase = [targetRelativePath lastPathComponent].lowercaseString;
        NSString *targetStem = [targetBase hasSuffix:@".disabled"]
            ? [targetBase substringToIndex:targetBase.length - 9] : targetBase;
        BOOL targetIsDylib = [targetStem hasSuffix:@".dylib"];
        BOOL targetIsLoader = [targetStem isEqualToString:@"tweakloader.dylib"] ||
            [targetStem isEqualToString:@"lcappupdater.dylib"];
        NSString *targetDestination = (targetIsDylib && !targetIsLoader)
            ? [root stringByAppendingPathComponent:targetRelativePath] : nil;
        if (targetDestination.length &&
            [[NSFileManager defaultManager] fileExistsAtPath:targetDestination]) {
            installDestination = targetDestination;
            installRelativePath = targetRelativePath;
            targetUsed = YES;
        }
    }
    if (!targetUsed) {
        // Match the actual existing copy (exact filename/case):
        // a disabled-only copy is replaced in place, preserving
        // its state instead of installing an enabled twin; a
        // conflict pair replaces the ENABLED copy — updating
        // only the disabled one would leave the live tweak stale
        // with no sign anything was wrong.
        NSArray<LCUpdaterTweakItem *> *folderItems = folder.length
            ? [self scanFolderItems:folder] : [self scanRootItems];
        LCUpdaterTweakItem *enabledCopy = nil;
        LCUpdaterTweakItem *disabledCopy = nil;
        for (LCUpdaterTweakItem *candidate in folderItems) {
            if (candidate.isFolder || candidate.isFramework ||
                candidate.isTweakLoader ||
                [candidate.displayName caseInsensitiveCompare:fileName] !=
                    NSOrderedSame) {
                continue;
            }
            if (candidate.isEnabled) {
                enabledCopy = enabledCopy ?: candidate;
            } else {
                disabledCopy = disabledCopy ?: candidate;
            }
        }
        LCUpdaterTweakItem *matched = nil;
        switch (LCUpdaterExistingCopyTargetForState(enabledCopy != nil,
                                                    disabledCopy != nil)) {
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
            installDestination = matched.fullPath;
            installRelativePath = matched.relativePath;
        }
    }
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount error:LCTweakError(LCLocalized(@"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")) completion:completion];
        return;
    }
    NSString *sha = LCSHA256HexOfData(data);
    if ([[NSFileManager defaultManager] fileExistsAtPath:installDestination]) {
        [[LCUpdaterSelfUpdate sharedUpdater] installDylibData:data
                                                toDestination:installDestination
                                                 versionLabel:nil
                                                 needsRestart:needsRestart
                                                   completion:^(BOOL ok, NSString *message, __unused BOOL restart) {
            if (!ok) {
                [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount error:LCTweakError(message) completion:completion];
                return;
            }
            [self recordInstalledSource:source relativePath:installRelativePath version:nil sha256:sha];
            [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount + 1 error:nil completion:completion];
        }];
    } else {
        [self importDylibData:data fileName:fileName intoFolder:folder.length ? folder : nil completion:^(LCUpdaterTweakItem *newItem, NSError *importError) {
            if (!newItem) {
                [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount error:importError completion:completion];
                return;
            }
            [self recordInstalledSource:source relativePath:relativePath version:nil sha256:sha];
            // The file is imported even when signing failed: count it,
            // but carry the error so the caller reports the unsigned file
            // instead of claiming a clean success.
            [self installExtractedDylibs:paths folder:folder root:root source:source targetRelativePath:targetRelativePath needsRestart:needsRestart index:index + 1 success:successCount + 1 error:importError completion:completion];
        }];
    }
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
        ![fileName.lowercaseString isEqualToString:@"tweakloader.dylib"];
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
    void (^done)(LCUpdaterTweakItem *, NSError *) = ^(LCUpdaterTweakItem *item, NSError *error) {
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
    NSString *directory = relativeFolderPath.length ? [root stringByAppendingPathComponent:relativeFolderPath] : root;
    NSError *dirError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirError]) {
        done(nil, dirError ?: LCTweakError(LCLocalized(@"Unknown Error")));
        return;
    }
    NSString *destination = [directory stringByAppendingPathComponent:fileName];
    // A disabled copy counts as existing: importing an enabled
    // twin beside it would silently create a conflict pair.
    // Callers offer enable/replace before reaching here.
    if ([[NSFileManager defaultManager] fileExistsAtPath:destination] ||
        [[NSFileManager defaultManager]
            fileExistsAtPath:[destination stringByAppendingString:@".disabled"]]) {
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
    NSError *writeError = nil;
    if (![data writeToFile:destination options:NSDataWritingAtomic error:&writeError]) {
        done(nil, writeError ?: LCTweakError(LCLocalized(@"Unable to write the temporary file.")));
        return;
    }
    chmod(destination.fileSystemRepresentation, 0755);
    LCTweakTryPatchRPath(destination);
    NSString *relativePath = relativeFolderPath.length
        ? [relativeFolderPath stringByAppendingFormat:@"/%@", fileName]
        : fileName;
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
            [item.displayName caseInsensitiveCompare:displayName] !=
                NSOrderedSame) {
            continue;
        }
        if (item.isEnabled) {
            enabled = enabled ?: item;
        } else {
            disabled = disabled ?: item;
        }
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
    void (^done)(LCUpdaterTweakItem *, NSError *) =
        ^(LCUpdaterTweakItem *item, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(item, error);
            }
        });
    };
    if (!targetItem || targetItem.isFolder || targetItem.isFramework ||
        targetItem.isTweakLoader ||
        ![[NSFileManager defaultManager]
            fileExistsAtPath:targetItem.fullPath]) {
        done(nil, LCTweakError(LCLocalized(
            @"The tweak file to replace was not found.")));
        return;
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
    [[LCUpdaterSelfUpdate sharedUpdater]
        installDylibData:data
           toDestination:targetItem.fullPath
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
                          fullPath:targetItem.fullPath
                      relativePath:targetItem.relativePath], nil);
    }];
}

- (void)replaceDylibData:(NSData *)data
                fileName:(NSString *)fileName
              intoFolder:(nullable NSString *)relativeFolderPath
              completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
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
        return assetName.length &&
            [bound.assetName caseInsensitiveCompare:assetName] ==
                NSOrderedSame;
    }
    if (![bound.kind isEqualToString:source.kind]) {
        return NO;
    }
    if ([source.kind isEqualToString:@"github"]) {
        return [bound.repo caseInsensitiveCompare:source.repo] ==
                   NSOrderedSame &&
               [bound.assetName caseInsensitiveCompare:
                   source.assetName.length ? source.assetName
                                           : assetName] ==
                   NSOrderedSame;
    }
    return source.urlString.length &&
        [bound.urlString isEqualToString:source.urlString];
}

- (void)prepareDebData:(NSData *)data
            intoFolder:(nullable NSString *)relativeFolderPath
            targetItem:(nullable LCUpdaterTweakItem *)targetItem
                source:(nullable LCUpdaterTweakSource *)source
               version:(nullable NSString *)version
           assetSHA256:(nullable NSString *)assetSHA256
             assetName:(nullable NSString *)assetName
            completion:(void (^)(LCUpdaterDebImportPlan *, NSError *))completion {
    void (^done)(LCUpdaterDebImportPlan *, NSError *) =
        ^(LCUpdaterDebImportPlan *plan, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(plan, error);
            }
        });
    };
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
    for (LCUpdaterTweakItem *item in items) {
        if (!item.isFolder && !item.isFramework && !item.isTweakLoader) {
            [tweaks addObject:item];
        }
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
            [boundNames addObject:item.displayName.lowercaseString];
        }
        if (boundNames.count > 1) {
            [[NSFileManager defaultManager] removeItemAtPath:tempDir
                                                       error:nil];
            done(nil, LCTweakError(LCLocalized(
                @"This .deb contains multiple tweaks, and the imported copy could not be matched to one of them. Rename it back to the .deb's file name, then try again.")));
            return;
        }
        for (LCUpdaterTweakItem *item in bound) {
            if (item.isEnabled) {
                boundItem = item;
                break;
            }
            boundItem = boundItem ?: item;
        }
    }
    NSMutableArray<NSString *> *extractedNames = [NSMutableArray array];
    NSMutableArray<NSNumber *> *nameMatchExists = [NSMutableArray array];
    for (NSString *path in extracted) {
        NSString *name = path.lastPathComponent;
        [extractedNames addObject:name];
        BOOL matched = NO;
        for (LCUpdaterTweakItem *item in tweaks) {
            if ([item.displayName caseInsensitiveCompare:name] ==
                    NSOrderedSame) {
                matched = YES;
                break;
            }
        }
        [nameMatchExists addObject:@(matched)];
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
    NSMutableDictionary<NSNumber *, LCUpdaterTweakItem *> *targets =
        [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, LCUpdaterTweakItem *> *conflicts =
        [NSMutableDictionary dictionary];
    NSMutableArray<LCUpdaterTweakItem *> *existing =
        [NSMutableArray array];
    NSMutableArray<LCUpdaterTweakItem *> *conflictItems =
        [NSMutableArray array];
    for (NSUInteger i = 0; i < extracted.count; i++) {
        NSString *name = extractedNames[i];
        LCUpdaterTweakItem *enabled = nil;
        LCUpdaterTweakItem *disabled = nil;
        for (LCUpdaterTweakItem *item in tweaks) {
            if ([item.displayName caseInsensitiveCompare:name] !=
                    NSOrderedSame) {
                continue;
            }
            if (item.isEnabled) {
                enabled = enabled ?: item;
            } else {
                disabled = disabled ?: item;
            }
        }
        LCUpdaterTweakItem *target = nil;
        LCUpdaterTweakItem *conflict = nil;
        if ((NSInteger)i == boundIndex && boundItem) {
            // The matched bound copy, filename/state preserved —
            // unless it is the disabled half of a conflict pair:
            // then the enabled copy is the live tweak to replace,
            // and the bound disabled copy is the named conflict.
            LCUpdaterTweakItem *twinEnabled = nil;
            LCUpdaterTweakItem *twinDisabled = nil;
            for (LCUpdaterTweakItem *item in tweaks) {
                if ([item.displayName caseInsensitiveCompare:
                        boundItem.displayName] != NSOrderedSame) {
                    continue;
                }
                if (item.isEnabled) {
                    twinEnabled = twinEnabled ?: item;
                } else {
                    twinDisabled = twinDisabled ?: item;
                }
            }
            if (twinEnabled && twinDisabled) {
                target = twinEnabled;
                conflict = twinDisabled;
            } else {
                target = boundItem;
            }
            // A same-named conflict pair for the inner name is
            // also explicit, even when the bound copy is renamed.
            if (!conflict && enabled && disabled &&
                ![enabled.relativePath
                    isEqualToString:target.relativePath]) {
                conflict = disabled;
            }
        } else {
            switch (LCUpdaterExistingCopyTargetForState(
                        enabled != nil, disabled != nil)) {
                case LCUpdaterExistingCopyTargetEnabled:
                    target = enabled;
                    break;
                case LCUpdaterExistingCopyTargetConflictEnabled:
                    target = enabled;
                    conflict = disabled;
                    break;
                case LCUpdaterExistingCopyTargetDisabled:
                    target = disabled;
                    break;
                case LCUpdaterExistingCopyTargetNone:
                    break;
            }
        }
        if (target) {
            targets[@(i)] = target;
            BOOL seen = NO;
            for (LCUpdaterTweakItem *item in existing) {
                if ([item.relativePath
                        isEqualToString:target.relativePath]) {
                    seen = YES;
                    break;
                }
            }
            if (!seen) {
                [existing addObject:target];
            }
        }
        if (conflict) {
            conflicts[@(i)] = conflict;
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
    plan.existingItems = existing;
    plan.conflictDisabledItems = conflictItems;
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
    // Preflight every extracted dylib before installing or
    // deleting anything, so a TweakLoader/invalid member cannot
    // leave a partial install behind.
    for (NSString *path in plan.extractedPaths) {
        BOOL isLoader = [path.lastPathComponent.lowercaseString
            isEqualToString:@"tweakloader.dylib"];
        // Name validity too, before anything installs: an
        // invisible dotfile member must fail the whole plan
        // here, not after earlier members already landed.
        BOOL badName = !LCTweakImportFileNameIsValid(
            path.lastPathComponent);
        NSData *data = (isLoader || badName)
            ? nil : [NSData dataWithContentsOfFile:path];
        if (isLoader || badName || !data.length || !LCUpdaterDataIsMachODylib(data)) {
            [plan discard];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) {
                    completion(nil, LCTweakError(LCLocalized(isLoader
                        ? @"TweakLoader.dylib is LiveContainer's built-in loader and cannot be installed from a .deb."
                        : @"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")));
                }
            });
            return;
        }
    }
    [self installDebPlan:plan
                   index:0
               installed:[NSMutableArray array]
    deleteDisabledCopies:deleteDisabledCopies
              completion:completion];
}

- (void)installDebPlan:(LCUpdaterDebImportPlan *)plan
                 index:(NSUInteger)index
             installed:(NSMutableArray<LCUpdaterTweakItem *> *)installed
  deleteDisabledCopies:(BOOL)deleteDisabledCopies
            completion:(void (^)(NSArray<LCUpdaterTweakItem *> *, NSError *))completion {
    void (^finish)(NSError *) = ^(NSError *error) {
        [plan discard];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(installed.count ? [installed copy] : nil,
                           error);
            }
        });
    };
    if (index >= plan.extractedPaths.count) {
        finish(nil);
        return;
    }
    NSString *path = plan.extractedPaths[index];
    NSString *fileName = path.lastPathComponent;
    if ([fileName.lowercaseString isEqualToString:@"tweakloader.dylib"]) {
        finish(LCTweakError(LCLocalized(
            @"TweakLoader.dylib is LiveContainer's built-in loader and cannot be installed from a .deb.")));
        return;
    }
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length || !LCUpdaterDataIsMachODylib(data)) {
        finish(LCTweakError(LCLocalized(
            @"The .dylib in this .deb is not a valid arm64 Mach-O tweak.")));
        return;
    }
    LCUpdaterTweakItem *target = plan.targetsByIndex[@(index)];
    LCUpdaterTweakItem *conflict = plan.conflictsByIndex[@(index)];
    // Capture registry state before any disabled-copy deletion.
    LCUpdaterTweakSource *existingSource = target
        ? [self sourceForRelativePath:target.relativePath] : nil;
    LCUpdaterTweakSource *conflictSource = conflict
        ? [self sourceForRelativePath:conflict.relativePath] : nil;
    if (deleteDisabledCopies && conflict) {
        NSError *deleteError = nil;
        if (![self deleteItem:conflict error:&deleteError]) {
            finish(deleteError ?: LCTweakError(LCLocalized(
                @"Unknown Error")));
            return;
        }
    }
    void (^next)(NSError *) = ^(NSError *error) {
        if (error) {
            finish(error);
            return;
        }
        [self installDebPlan:plan
                       index:index + 1
                   installed:installed
        deleteDisabledCopies:deleteDisabledCopies
                  completion:completion];
    };
    if (!target) {
        [self importDylibData:data
                     fileName:fileName
                   intoFolder:plan.folder.length ? plan.folder : nil
                   completion:^(LCUpdaterTweakItem *item,
                                NSError *importError) {
            if (item) {
                [installed addObject:item];
            }
            // Imported but unsigned still counts, with the error.
            next(item ? importError
                      : (importError ?: LCTweakError(LCLocalized(
                            @"Unknown Error"))));
        }];
        return;
    }
    NSString *payloadSHA = LCSHA256HexOfData(data);
    // GitHub .deb checks compare the asset digest + tag version;
    // every other source compares the extracted payload SHA.
    BOOL githubDeb = [plan.source.kind isEqualToString:@"github"];
    NSString *registrySHA = githubDeb && plan.assetSHA256.length
        ? plan.assetSHA256 : payloadSHA;
    [[LCUpdaterSelfUpdate sharedUpdater]
        installDylibData:data
           toDestination:target.fullPath
            versionLabel:plan.version
            needsRestart:target.isGlobal
              completion:^(BOOL ok, NSString *message, BOOL restart) {
        (void)restart;
        if (!ok) {
            next(LCTweakError(message));
            return;
        }
        [self recordReplaceAtRelativePath:target.relativePath
                           existingSource:existingSource
                           conflictSource:conflictSource
                     conflictRelativePath:conflict.relativePath
                              knownSource:plan.source
                                  version:plan.version
                              registrySHA:registrySHA
                               payloadSHA:payloadSHA];
        LCUpdaterTweakItem *refreshed =
            [self itemForFileName:target.fileName
                         fullPath:target.fullPath
                     relativePath:target.relativePath];
        if (refreshed) {
            [installed addObject:refreshed];
        }
        next(nil);
    }];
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
    void (^done)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *) = ^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(items, kind, error);
            }
        });
    };
    if (!url) {
        done(nil, nil, LCTweakError(LCLocalized(@"That is not a valid URL.")));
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

/// Imports a .framework bundle directory: copies the whole bundle,
/// validates its executable is a real arm64 Mach-O, then attempts the
/// same rpath patch + ZSign flow as a .dylib import. A signing failure
/// still returns the item together with an error, so the UI never
/// claims a clean success for an unsigned framework.
- (void)importFrameworkAtURL:(NSURL *)fileURL
                  intoFolder:(NSString *)relativeFolderPath
                  completion:(void (^)(LCUpdaterTweakItem *, NSError *))completion {
    void (^done)(LCUpdaterTweakItem *, NSError *) = ^(LCUpdaterTweakItem *item, NSError *error) {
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
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    if (![fm fileExistsAtPath:fileURL.path isDirectory:&isDirectory] || !isDirectory) {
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
    NSString *directory = relativeFolderPath.length ? [root stringByAppendingPathComponent:relativeFolderPath] : root;
    NSError *dirError = nil;
    if (![fm createDirectoryAtPath:directory
       withIntermediateDirectories:YES
                        attributes:nil
                             error:&dirError]) {
        done(nil, dirError ?: LCTweakError(LCLocalized(@"Unknown Error")));
        return;
    }
    NSString *destination = [directory stringByAppendingPathComponent:bundleName];
    if ([fm fileExistsAtPath:destination]) {
        done(nil, LCTweakError(LCLocalized(@"A file with the same name already exists.")));
        return;
    }
    // The executable is CFBundleExecutable from Info.plist, or the file
    // named like the bundle when the plist is missing.
    NSString *executableName = nil;
    NSDictionary *infoPlist = [NSDictionary dictionaryWithContentsOfFile:[fileURL.path stringByAppendingPathComponent:@"Info.plist"]];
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
    if (![canonicalSource hasPrefix:[canonicalFramework stringByAppendingString:@"/"]]) {
        done(nil, LCTweakError(LCLocalized(@"The executable in this .framework points outside the bundle. Import cancelled.")));
        return;
    }
    NSData *executableData = [NSData dataWithContentsOfFile:canonicalSource];
    if (!executableData.length || !LCUpdaterDataIsMachODylib(executableData)) {
        done(nil, LCTweakError(LCLocalized(@"This .framework does not contain a valid arm64 Mach-O executable.")));
        return;
    }
    NSError *copyError = nil;
    if (![fm copyItemAtPath:fileURL.path toPath:destination error:&copyError]) {
        done(nil, copyError ?: LCTweakError(LCLocalized(@"Unable to write the temporary file.")));
        return;
    }
    NSString *destinationExecutable = [destination stringByAppendingPathComponent:executableName];
    // Same check on the copied bundle: a symlinked executable must resolve
    // inside it before anything modifies it. Never chmod/patch/sign a
    // file outside the copied bundle.
    NSString *canonicalDestination = [destinationExecutable stringByResolvingSymlinksInPath];
    NSString *canonicalBundle = [destination stringByResolvingSymlinksInPath];
    if (![canonicalDestination hasPrefix:[canonicalBundle stringByAppendingString:@"/"]]) {
        [[NSFileManager defaultManager] removeItemAtPath:destination error:nil];
        done(nil, LCTweakError(LCLocalized(@"The executable in this .framework points outside the bundle. Import cancelled.")));
        return;
    }
    chmod(destinationExecutable.fileSystemRepresentation, 0755);
    LCTweakTryPatchRPath(destinationExecutable);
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
    void (^done)(NSArray<LCUpdaterTweakItem *> *, NSString *, NSError *) = ^(NSArray<LCUpdaterTweakItem *> *items, NSString *kind, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion(items, kind, error);
            }
        });
    };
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
    NSData *data = [NSData dataWithContentsOfURL:fileURL];
    if (!data.length) {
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
}

@end
