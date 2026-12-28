// LCAppUpdater — provenance-bound archive lookup, verification, and commit.
// Copyright (c) 2026 LCAppUpdater contributors. MIT License.

#import "LCUpdaterArchiveStore.h"
#import "LCUpdaterArchivePolicy.h"
#import "LCUpdaterFileHashPolicy.h"
#import <errno.h>
#import <limits.h>
#import <math.h>
#import <fcntl.h>
#import <unistd.h>
#import <stdio.h>
#import <string.h>
#import <sys/stat.h>

NSString * const LCUpdaterArchiveStoreErrorDomain = @"LCAppUpdater.ArchiveStore";

@implementation LCUpdaterArchiveLookupResult
- (BOOL)provenanceMiss {
    return self.status != LCUpdaterArchiveStoreLookupReusable;
}
@end

static NSError *LCUpdaterArchiveStoreError(NSString *message) {
    return [NSError errorWithDomain:LCUpdaterArchiveStoreErrorDomain
                               code:LCUpdaterArchiveStoreErrorGeneric
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"archive store error"}];
}
/// Durability barrier for one fd (file or directory):
/// F_FULLFSYNC where the platform offers it (plain fsync
/// on Darwin does not guarantee the data reached the
/// platter), fsync elsewhere. Commit must not publish an
/// index record for bytes a power loss can still take.
static BOOL LCUpdaterArchiveStoreSyncFD(int fd) {
    if (fd < 0) {
        return NO;
    }
#if defined(F_FULLFSYNC)
    if (fcntl(fd, F_FULLFSYNC) == 0) {
        return YES;
    }
#endif
    return fsync(fd) == 0;
}

static NSError *LCUpdaterArchiveStoreCancelledError(void) {
    return [NSError errorWithDomain:LCUpdaterArchiveStoreErrorDomain
                               code:LCUpdaterArchiveStoreErrorCancelled
                           userInfo:@{NSLocalizedDescriptionKey:
                               @"archive commit cancelled"}];
}

/// File-name identity key: NFC + lowercase. The archive
/// volume folds both case and Unicode normalization, so an
/// index spelling that differs from the disk spelling only
/// by case or NFC/NFD names the same slot file; keying on
/// the raw (or merely lowercased) spelling split one file
/// into two identities and let exempt/scan lookups miss a
/// designated backup (route-A part2 M2).
static NSString *LCUpdaterIndexFileNameKey(NSString *fileName) {
    return fileName.precomposedStringWithCanonicalMapping
        .lowercaseString ?: @"";
}

static NSError *LCUpdaterArchiveStoreSHAError(NSString *message) {
    return [NSError errorWithDomain:LCUpdaterArchiveStoreErrorDomain
                               code:LCUpdaterArchiveStoreErrorSHAMismatch
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"archive SHA-256 mismatch"}];
}

/// A declared fact that is present but malformed (non-empty
/// non-hex SHA, zero/fractional/negative size) must fail
/// closed, never silently disable verification: normalizing
/// it to nil made a source's broken digest indistinguishable
/// from no digest at all (global review 2026-12-26). Absent
/// (nil / empty string) stays undeclared.
static BOOL LCUpdaterDeclaredSHA256IsMalformed(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) {
        return value != nil;
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 &&
        !LCUpdaterNormalizedDeclaredSHA256(value).length;
}
static BOOL LCUpdaterDeclaredSizeIsMalformed(NSNumber *value) {
    return value != nil &&
        !LCUpdaterNormalizedDeclaredSize(value);
}

/// Index sanitizer: key whitelist + type/length caps. The
/// previous copy-through persisted unknown nested values
/// verbatim (credential URLs inside nested dicts included),
/// with no length or nesting bound. Only fields a reader
/// actually consumes survive, each in its expected type;
/// URL fields are canonicalized (persisted-marker form) and
/// a non-string URL drops instead of persisting.
/// Integral field in [min, LLONG_MAX]: fractional, Boolean,
/// negative-where-forbidden and non-number values drop.
static NSNumber *LCUpdaterIndexIntegralField(id value,
                                             long long min) {
    if (!LCUpdaterConfigNumberIsValid(value)) {
        return nil;
    }
    NSNumber *number = (NSNumber *)value;
    double d = number.doubleValue;
    if (d != floor(d) || d < (double)min ||
        d >= 9223372036854775808.0) {
        return nil;
    }
    // Preserve exact unsigned inodes above LLONG_MAX? The
    // fingerprint compares unsignedLongLongValue; keep the
    // original object when it is integral-typed.
    return CFNumberIsFloatType((CFNumberRef)number)
        ? @((long long)d) : number;
}
static NSNumber *LCUpdaterIndexDateField(id value) {
    if (!LCUpdaterConfigNumberIsValid(value)) {
        return nil;
    }
    double d = [(NSNumber *)value doubleValue];
    return d >= 0 ? (NSNumber *)value : nil;
}
/// freshURLs: the entry is caller-supplied (putIndexEntry),
/// so URL/sourceKey fields are fresh-canonicalized (marker
/// spellings hashed). Persisted entries (index read, commit
/// record) keep their canonical marker identity.
static NSDictionary *LCUpdaterArchiveStoreSanitizedIndexEntry(
    NSDictionary *entry, BOOL freshURLs) {
    if (![entry isKindOfClass:[NSDictionary class]]) {
        return @{};
    }
    NSMutableDictionary *copy = [NSMutableDictionary dictionary];
    NSDictionary<NSString *, NSNumber *> *stringCaps = @{
        @"file": @(LCUpdaterArchiveIndexMaxFileLength),
        @"appName": @(LCUpdaterArchiveIndexMaxAppNameLength),
        @"bundleIdentifier":
            @(LCUpdaterArchiveIndexMaxBundleIDLength),
        @"version": @(LCUpdaterArchiveIndexMaxVersionLength),
        @"downloadScheme": @16,
        @"declaredVersion":
            @(LCUpdaterArchiveIndexMaxDeclaredFieldLength),
        @"declaredBuild":
            @(LCUpdaterArchiveIndexMaxDeclaredFieldLength),
        @"actualBundleIdentifier":
            @(LCUpdaterArchiveIndexMaxBundleIDLength),
        @"actualVersion":
            @(LCUpdaterArchiveIndexMaxDeclaredFieldLength),
        @"actualBuild":
            @(LCUpdaterArchiveIndexMaxDeclaredFieldLength),
        @"preUpdateBackupForVersion": @512,
        @"preUpdateBackupForBuild": @512,
        @"preUpdateBackupUpdateFile": @512,
    };
    for (NSString *key in stringCaps) {
        id value = entry[key];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0 &&
            [(NSString *)value length] <=
                stringCaps[key].unsignedIntegerValue) {
            copy[key] = value;
        }
    }
    for (NSString *key in @[@"canonicalSourceURL", @"canonicalDownloadURL",
                            @"sourceURL", @"downloadURL", @"url",
                            @"assetKey"]) {
        id value = entry[key];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0 &&
            [(NSString *)value length] <=
                LCUpdaterArchiveIndexMaxURLLength) {
            NSString *canonical = freshURLs
                ? LCUpdaterCanonicalArchiveURLStringFromFreshString((NSString *)value)
                : LCUpdaterCanonicalArchiveURLStringFromPersistedString((NSString *)value);
            if (canonical.length) {
                copy[key] = canonical;
            }
        }
        // Non-string / over-long URL: dropped, never persisted.
    }
    id sourceKey = entry[@"sourceKey"];
    if ([sourceKey isKindOfClass:[NSString class]] &&
        [(NSString *)sourceKey length] <=
            LCUpdaterArchiveIndexMaxSourceKeyLength) {
        NSString *normalized = freshURLs
            ? LCUpdaterNormalizedFreshSourceKey((NSString *)sourceKey)
            : LCUpdaterNormalizedPersistedSourceKey((NSString *)sourceKey);
        if (normalized.length) {
            copy[@"sourceKey"] = normalized;
        }
    }
    // Numeric fields, validated per field: integral inode/
    // size, non-negative dates, non-Boolean finite numbers.
    // A present-but-invalid schemaVersion keeps an NSNull
    // sentinel: dropping it would reclassify a corrupt
    // schema-2 record as a legacy entry.
    if (entry[LCUpdaterArchiveIndexSchemaKey]) {
        NSNumber *schema = LCUpdaterIndexIntegralField(
            entry[LCUpdaterArchiveIndexSchemaKey], 0);
        copy[LCUpdaterArchiveIndexSchemaKey] =
            schema ?: [NSNull null];
    }
    NSNumber *fileInode =
        LCUpdaterIndexIntegralField(entry[@"fileInode"], 1);
    if (fileInode) {
        copy[@"fileInode"] = fileInode;
    }
    NSNumber *fileSize =
        LCUpdaterIndexIntegralField(entry[@"fileSize"], 0);
    if (fileSize) {
        copy[@"fileSize"] = fileSize;
    }
    for (NSString *key in @[@"fileMtime",
                            @"preUpdateBackupSince",
                            @"preUpdateBackupHandoffDate"]) {
        NSNumber *date = LCUpdaterIndexDateField(entry[key]);
        if (date) {
            copy[key] = date;
        }
    }
    // actualSize: a valid integral size is kept; any other
    // present value (NSNull, Boolean, fractional, string,
    // container) becomes the NSNull sentinel. Dropping it
    // would turn a present-but-malformed recorded size into
    // an absent one, and the fingerprint sweep would adopt
    // instead of dropping the entry.
    if (entry[@"actualSize"]) {
        NSNumber *actualSize =
            LCUpdaterIndexIntegralField(entry[@"actualSize"], 1);
        copy[@"actualSize"] = actualSize ?: [NSNull null];
    }
    NSString *actualSHA =
        LCUpdaterNormalizedDeclaredSHA256(entry[@"actualSHA256"]);
    if (actualSHA.length) {
        copy[@"actualSHA256"] = actualSHA;
    }
    for (NSString *key in @[@"preUpdateBackup",
                            @"preUpdateBackupDeletePending"]) {
        // Genuine Boolean or legacy 0/1 only; @2/@0.5/NSNull
        // are malformed and drop, never pass -boolValue.
        NSNumber *flag = LCUpdaterConfigNormalizedBool(entry[key]);
        if (flag) {
            copy[key] = flag;
        }
    }
    // Backup designations: bounded array of bounded records
    // (or legacy bare token strings), whitelisted fields.
    id designations = entry[@"preUpdateBackupDesignations"];
    if ([designations isKindOfClass:[NSArray class]]) {
        NSMutableArray *kept = [NSMutableArray array];
        for (id element in (NSArray *)designations) {
            if (kept.count >= 64) {
                break;
            }
            if ([element isKindOfClass:[NSString class]] &&
                [(NSString *)element length] > 0 &&
                [(NSString *)element length] <= 128) {
                [kept addObject:element];
            } else if ([element isKindOfClass:[NSDictionary class]]) {
                NSDictionary *record = (NSDictionary *)element;
                NSMutableDictionary *clean =
                    [NSMutableDictionary dictionary];
                for (NSString *key in @[@"token", @"forVersion",
                                        @"forBuild", @"updateFile"]) {
                    id value = record[key];
                    NSUInteger cap =
                        [key isEqualToString:@"token"] ? 128 : 512;
                    if ([value isKindOfClass:[NSString class]] &&
                        [(NSString *)value length] > 0 &&
                        [(NSString *)value length] <= cap) {
                        clean[key] = value;
                    }
                }
                for (NSString *key in @[@"since", @"handoff"]) {
                    NSNumber *date =
                        LCUpdaterIndexDateField(record[key]);
                    if (date) {
                        clean[key] = date;
                    }
                }
                NSNumber *actualTarget =
                    LCUpdaterConfigNormalizedBool(
                        record[@"actualTarget"]);
                if (actualTarget) {
                    clean[@"actualTarget"] = actualTarget;
                }
                if (clean.count) {
                    [kept addObject:clean];
                }
            }
        }
        if (kept.count) {
            copy[@"preUpdateBackupDesignations"] = kept;
        }
    }
    NSNumber *declaredSize = LCUpdaterNormalizedDeclaredSize(entry[@"declaredSize"]);
    if (declaredSize) {
        copy[@"declaredSize"] = declaredSize;
        copy[@"size"] = declaredSize;
    } else if (!entry[LCUpdaterArchiveIndexSchemaKey]) {
        // No schema key at all = legacy (a present-but-invalid
        // schema, incl. NSNull, is not legacy). `size` is only
        // a compatibility projection of declaredSize in
        // schema-2 records; legacy entries keep their own size field
        // (normalized, never verbatim).
        NSNumber *legacySize =
            LCUpdaterNormalizedDeclaredSize(entry[@"size"]);
        if (legacySize) {
            copy[@"size"] = legacySize;
        }
    }
    NSString *declaredSHA = LCUpdaterNormalizedDeclaredSHA256(entry[@"declaredSHA256"]);
    if (declaredSHA.length) {
        copy[@"declaredSHA256"] = declaredSHA;
        copy[@"sha256"] = declaredSHA;
    } else if (!entry[LCUpdaterArchiveIndexSchemaKey]) {
        NSString *legacySHA =
            LCUpdaterNormalizedDeclaredSHA256(entry[@"sha256"]);
        if (legacySHA.length) {
            copy[@"sha256"] = legacySHA;
        }
    }
    return copy;
}

/// YES when the entry carries protection state that only
/// exists in the index: a pre-update backup designation
/// (current array or legacy fields) or a delete-pending
/// flag. Cap eviction must never drop these — the file
/// would lose its protection while the install it guards
/// is still pending. Works on raw and sanitized entries.
static BOOL LCUpdaterArchiveIndexEntryIsProtected(
    NSDictionary *entry) {
    if (![entry isKindOfClass:[NSDictionary class]]) {
        return NO;
    }
    if ([LCUpdaterConfigNormalizedBool(
             entry[@"preUpdateBackup"]) boolValue] ||
        [LCUpdaterConfigNormalizedBool(
             entry[@"preUpdateBackupDeletePending"])
                boolValue]) {
        return YES;
    }
    id designations = entry[@"preUpdateBackupDesignations"];
    if ([designations isKindOfClass:[NSArray class]] &&
        [(NSArray *)designations count] > 0) {
        return YES;
    }
    for (NSString *key in @[@"preUpdateBackupForVersion",
                            @"preUpdateBackupForBuild",
                            @"preUpdateBackupUpdateFile"]) {
        id value = entry[key];
        if ([value isKindOfClass:[NSString class]] &&
            [(NSString *)value length] > 0) {
            return YES;
        }
    }
    return NO;
}

/// Index file-name identity is case-insensitive: the
/// archive volume is, so a case-variant spelling is the
/// same slot file and must find/dedupe/remove the same
/// entry.
static BOOL LCUpdaterIndexFileNameMatches(id file,
                                          NSString *fileName) {
    return [file isKindOfClass:[NSString class]] &&
        [fileName isKindOfClass:[NSString class]] &&
        [LCUpdaterIndexFileNameKey((NSString *)file)
            isEqualToString:
                LCUpdaterIndexFileNameKey(fileName)];
}

/// Duplicate entries for one file (restored/hand-edited
/// index): the LAST occurrence wins, matching the reader
/// and put's replace. Collapsing on read and write keeps
/// updateIndexEntry's single merge visible to the reader
/// instead of writing designation state into a shadowed
/// older duplicate and reporting success. Entries with
/// no file identity are kept as-is.
static NSArray<NSDictionary *> *
LCUpdaterArchiveStoreDedupedIndexEntries(
    NSArray<NSDictionary *> *entries) {
    NSMutableDictionary<NSString *, NSNumber *> *keptIndexByKey =
        [NSMutableDictionary dictionaryWithCapacity:entries.count];
    NSMutableArray<NSDictionary *> *reversed =
        [NSMutableArray arrayWithCapacity:entries.count];
    for (NSDictionary *entry in entries.reverseObjectEnumerator) {
        id file = [entry isKindOfClass:[NSDictionary class]]
            ? entry[@"file"] : nil;
        if ([file isKindOfClass:[NSString class]] &&
            [(NSString *)file length]) {
            NSString *key =
                LCUpdaterIndexFileNameKey((NSString *)file);
            NSNumber *keptIndex = keptIndexByKey[key];
            if (keptIndex) {
                // The shadowed duplicate may carry protection
                // state the winner lacks — or only part of
                // it: a winner protected for one app must
                // not shadow another app's designation, and
                // an explicit @NO/@[]/@"" in the winner is
                // absence, not a decision to unprotect.
                // Fold every meaningful protection field
                // from the shadowed entry into the winner
                // (designations union) instead of dropping
                // protection with the duplicate.
                if (LCUpdaterArchiveIndexEntryIsProtected(entry)) {
                    NSDictionary *winner =
                        reversed[keptIndex.unsignedIntegerValue];
                    NSMutableDictionary *merged =
                        [winner mutableCopy];
                    for (NSString *field in @[
                             @"preUpdateBackup",
                             @"preUpdateBackupDeletePending"]) {
                        if ([LCUpdaterConfigNormalizedBool(
                                 entry[field]) boolValue]) {
                            merged[field] = @YES;
                        }
                    }
                    id shadowedDesignations =
                        entry[@"preUpdateBackupDesignations"];
                    if ([shadowedDesignations
                            isKindOfClass:[NSArray class]] &&
                        [(NSArray *)shadowedDesignations count]) {
                        NSMutableArray *unioned =
                            [NSMutableArray array];
                        id winnerDesignations =
                            merged[@"preUpdateBackupDesignations"];
                        if ([winnerDesignations
                                isKindOfClass:[NSArray class]]) {
                            [unioned addObjectsFromArray:
                                (NSArray *)winnerDesignations];
                        }
                        for (id designation in
                             (NSArray *)shadowedDesignations) {
                            if (unioned.count >= 64) {
                                break;
                            }
                            if (![unioned containsObject:
                                      designation]) {
                                [unioned addObject:designation];
                            }
                        }
                        merged[@"preUpdateBackupDesignations"] =
                            unioned;
                    }
                    for (NSString *field in @[
                             @"preUpdateBackupForVersion",
                             @"preUpdateBackupForBuild",
                             @"preUpdateBackupUpdateFile"]) {
                        id winnerValue = merged[field];
                        id shadowedValue = entry[field];
                        if (!([winnerValue
                                  isKindOfClass:[NSString class]] &&
                              [(NSString *)winnerValue length]) &&
                            [shadowedValue
                                isKindOfClass:[NSString class]] &&
                            [(NSString *)shadowedValue length]) {
                            merged[field] = shadowedValue;
                        }
                    }
                    for (NSString *field in @[
                             @"preUpdateBackupSince",
                             @"preUpdateBackupHandoffDate"]) {
                        if (!merged[field] && entry[field]) {
                            merged[field] = entry[field];
                        }
                    }
                    reversed[keptIndex.unsignedIntegerValue] =
                        merged;
                }
                continue;
            }
            keptIndexByKey[key] = @(reversed.count);
        }
        [reversed addObject:entry];
    }
    return [[reversed reverseObjectEnumerator] allObjects];
}

/// Upper bound on one entry's binary-plist size: every
/// string at UTF-16 width (the widest binary-plist string
/// form) plus fixed per-item overhead for the object table,
/// references and length markers. Overestimating is safe —
/// it only falls back to exact serialization sooner.
static NSUInteger LCUpdaterIndexValueSizeUpperBound(id value,
                                                    NSUInteger depth) {
    if (depth > 8) {
        return 4096;
    }
    if ([value isKindOfClass:[NSString class]]) {
        return 32 + [(NSString *)value length] * 2;
    }
    if ([value isKindOfClass:[NSData class]]) {
        return 32 + [(NSData *)value length];
    }
    if ([value isKindOfClass:[NSArray class]]) {
        NSUInteger total = 32;
        for (id item in (NSArray *)value) {
            total += LCUpdaterIndexValueSizeUpperBound(item,
                                                      depth + 1);
        }
        return total;
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        NSUInteger total = 32;
        for (id key in (NSDictionary *)value) {
            total += LCUpdaterIndexValueSizeUpperBound(key,
                                                      depth + 1);
            total += LCUpdaterIndexValueSizeUpperBound(
                ((NSDictionary *)value)[key], depth + 1);
        }
        return total;
    }
    return 32; // number / bool / date / null
}
static NSUInteger LCUpdaterIndexEntrySizeUpperBound(
    NSDictionary *entry) {
    return LCUpdaterIndexValueSizeUpperBound(entry, 0);
}

/// Count + total byte caps (the count cap alone allowed
/// 2000 maximal entries): drop oldest UNPROTECTED entries
/// until both fit. Protected entries (designation /
/// delete-pending) are exempt — if they alone exceed a
/// cap, the cap yields and the overflow is logged, since
/// dropping one unprotects a pending backup. A dropped
/// unprotected entry only orphans its archive file.
static NSArray<NSDictionary *> *
LCUpdaterArchiveStoreCappedIndexEntries(
    NSArray<NSDictionary *> *entries) {
    NSMutableArray<NSDictionary *> *kept =
        [LCUpdaterArchiveStoreDedupedIndexEntries(entries)
            mutableCopy] ?: [NSMutableArray array];
    const NSUInteger countCap = 2000;
    const NSUInteger byteCap = 4 * 1024 * 1024;
    // Fast path: serializing every entry to measure it made
    // each index write O(index bytes) of plist encoding
    // (route-A part2 m8). A generous upper-bound estimate —
    // strings at UTF-16 width plus per-item overhead, the
    // binary-plist worst case — proves the byte cap cannot
    // bind for ordinary indexes; only an estimate over the
    // cap pays for exact serialization below.
    if (kept.count <= countCap) {
        NSUInteger estimate = 0;
        for (NSDictionary *entry in kept) {
            estimate += LCUpdaterIndexEntrySizeUpperBound(entry);
            if (estimate > byteCap) {
                break;
            }
        }
        if (estimate <= byteCap) {
            return kept;
        }
    }
    NSMutableArray<NSNumber *> *sizes =
        [NSMutableArray arrayWithCapacity:kept.count];
    NSUInteger total = 0;
    for (NSDictionary *entry in kept) {
        NSData *data = [NSPropertyListSerialization
            dataWithPropertyList:entry
                          format:NSPropertyListBinaryFormat_v1_0
                         options:0
                           error:nil];
        NSUInteger size = data.length ?: 4096;
        [sizes addObject:@(size)];
        total += size;
    }
    NSUInteger dropped = 0;
    NSUInteger index = 0;
    while ((kept.count > countCap || total > byteCap) &&
           index < kept.count) {
        if (LCUpdaterArchiveIndexEntryIsProtected(kept[index])) {
            index++;
            continue;
        }
        total -= sizes[index].unsignedIntegerValue;
        [kept removeObjectAtIndex:index];
        [sizes removeObjectAtIndex:index];
        dropped++;
    }
    if (dropped) {
        // Never silent: a dropped entry orphans its archive
        // file (listing stays directory-authoritative, but
        // provenance reuse for it is gone).
        NSLog(@"LCAppUpdater archive index cap: dropped %lu "
              @"oldest entries (%lu kept)",
              (unsigned long)dropped,
              (unsigned long)kept.count);
    }
    if (kept.count > countCap || total > byteCap) {
        NSLog(@"LCAppUpdater archive index cap: %lu "
              @"protected entries exceed the cap and are kept",
              (unsigned long)kept.count);
    }
    return kept;
}

@interface LCUpdaterArchiveStore ()
/// Sanitized-index cache: indexEntries used to re-sanitize
/// (and callers re-scan) the whole index on every lookup,
/// and prune/clean removed entries one rewrite at a time —
/// O(N^2) sanitizing + serializing. The cache keys on the
/// stored object (pointer, then equality so an external
/// defaults write still invalidates) and is refreshed by
/// every write through this store.
@property (nonatomic, strong, nullable)
    NSArray<NSDictionary *> *cachedIndexEntries;
@property (nonatomic, strong, nullable) id cachedStoredIndex;
@property (nonatomic, strong, nullable)
    NSDictionary<NSString *, NSDictionary *> *cachedIndexByFile;
- (void)putIndexEntry:(NSDictionary *)entry freshURLs:(BOOL)freshURLs;
- (void)recoverCommitBackupForSlotLocked:(NSString *)slot;
- (void)recoverCommitBackupForSlotLocked:(NSString *)slot
                            knownBackups:(nullable NSArray<NSString *> *)knownBackups;
- (BOOL)commitStagedFileAtPathLocked:(NSString *)stagedPath
                            identity:(LCUpdaterArchiveIdentity *)identity
                        declaredSize:(NSNumber *)declaredSize
                      declaredSHA256:(NSString *)declaredSHA256
                       abortChecker:(BOOL (^)(void))abortChecker
                           finalURL:(NSURL **)outFinalURL
                              error:(NSError **)error;
- (LCUpdaterArchiveLookupResult *)
    lookupReusableArchiveForIdentity:(LCUpdaterArchiveIdentity *)identity
                        expectedSize:(NSNumber *)expectedSize
                      expectedSHA256:(NSString *)expectedSHA256
                         hashContent:(BOOL)hashContent;
@end

/// Open the archive root bound to the directory it
/// resolves to NOW: canonicalize first, open the
/// canonical path no-follow, and verify the fd's own
/// path is that canonical root. Opening the configured
/// path directly let a parent-component swap between
/// the containment check and the open redirect hash /
/// commit / recovery outside the root; the canonical
/// open + F_GETPATH verify binds every later dirfd
/// operation to the checked directory. (A swap already
/// in place before canonicalization is indistinguishable
/// from a legit symlinked parent, e.g. /var ->
/// /private/var, and stays the caller's configured root.)
/// Returns an owned fd or -1.
static int LCUpdaterArchiveStoreOpenRootFD(NSString *directory) {
    if (![directory isKindOfClass:[NSString class]] ||
        !directory.length) {
        return -1;
    }
    char canonicalRoot[PATH_MAX];
    if (!realpath(directory.fileSystemRepresentation,
                  canonicalRoot)) {
        return -1;
    }
    struct stat rootStat;
    memset(&rootStat, 0, sizeof(rootStat));
    if (lstat(canonicalRoot, &rootStat) != 0 ||
        !S_ISDIR(rootStat.st_mode)) {
        return -1;
    }
    int rootFd = open(canonicalRoot,
                      O_RDONLY | O_DIRECTORY | O_NOFOLLOW |
                          O_CLOEXEC);
    if (rootFd < 0) {
        return -1;
    }
    char resolved[PATH_MAX];
    if (fcntl(rootFd, F_GETPATH, resolved) != 0 ||
        strcmp(resolved, canonicalRoot) != 0) {
        close(rootFd);
        return -1;
    }
    return rootFd;
}

@implementation LCUpdaterArchiveStore
- (instancetype)initWithArchiveDirectory:(NSString *)archiveDirectory
                                 storage:(id<LCUpdaterPreferenceStorage>)storage
                         indexDefaultsKey:(NSString *)indexDefaultsKey {
    self = [super init];
    if (self) {
        _archiveDirectory = [archiveDirectory copy] ?: @"";
        _storage = storage;
        _indexDefaultsKey = [indexDefaultsKey copy] ?: @"";
    }
    return self;
}

- (NSArray<NSDictionary *> *)indexEntries {
    // A07 typed storage: wrong-class index reads as empty.
    NSArray *stored = LCUpdaterStorageArray(self.storage,
                                            self.indexDefaultsKey);
    if (!stored) {
        self.cachedIndexEntries = nil;
        self.cachedStoredIndex = nil;
        self.cachedIndexByFile = nil;
        return @[];
    }
    if (self.cachedIndexEntries &&
        (self.cachedStoredIndex == stored ||
         [self.cachedStoredIndex isEqual:stored])) {
        self.cachedStoredIndex = stored;
        return self.cachedIndexEntries;
    }
    // Bound the scan: newest entries sit at the end, so a
    // crafted oversized store only ever sanitizes what
    // the write cap would keep — the newest unprotected
    // entries plus EVERY protected entry, however old
    // (dropping a designation here unprotects its backup
    // exactly as cap eviction would). The protected test
    // runs on the raw entry, so skipped entries are never
    // sanitized.
    NSIndexSet *keepIndexes = nil;
    if (stored.count > 2000) {
        NSMutableIndexSet *keep = [NSMutableIndexSet indexSet];
        NSUInteger protectedCount = 0;
        for (NSUInteger i = 0; i < stored.count; i++) {
            id item = stored[i];
            if ([item isKindOfClass:[NSDictionary class]] &&
                LCUpdaterArchiveIndexEntryIsProtected(
                    (NSDictionary *)item)) {
                [keep addIndex:i];
                protectedCount++;
            }
        }
        NSUInteger unprotectedBudget =
            protectedCount < 2000 ? 2000 - protectedCount : 0;
        for (NSUInteger i = stored.count;
             i > 0 && unprotectedBudget > 0; i--) {
            if (![keep containsIndex:i - 1]) {
                [keep addIndex:i - 1];
                unprotectedBudget--;
            }
        }
        keepIndexes = keep;
    }
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < stored.count; i++) {
        if (keepIndexes && ![keepIndexes containsIndex:i]) {
            continue;
        }
        id item = stored[i];
        if ([item isKindOfClass:[NSDictionary class]]) {
            [out addObject:LCUpdaterArchiveStoreSanitizedIndexEntry((NSDictionary *)item, NO)];
        }
    }
    self.cachedIndexEntries =
        LCUpdaterArchiveStoreDedupedIndexEntries(out);
    self.cachedStoredIndex = stored;
    self.cachedIndexByFile = nil;
    return self.cachedIndexEntries;
}

- (nullable NSDictionary *)indexEntryForFileName:(NSString *)fileName {
    if (![fileName isKindOfClass:[NSString class]] ||
        fileName.length == 0) {
        return nil;
    }
    NSArray<NSDictionary *> *entries = [self indexEntries];
    if (!self.cachedIndexByFile) {
        NSMutableDictionary<NSString *, NSDictionary *> *byFile =
            [NSMutableDictionary dictionaryWithCapacity:entries.count];
        for (NSDictionary *entry in entries) {
            id file = entry[@"file"];
            if ([file isKindOfClass:[NSString class]] &&
                [(NSString *)file length]) {
                // Newest (last) wins, matching put's replace.
                byFile[LCUpdaterIndexFileNameKey((NSString *)file)] = entry;
            }
        }
        self.cachedIndexByFile = [byFile copy];
    }
    return self.cachedIndexByFile[LCUpdaterIndexFileNameKey(fileName)];
}

- (void)setIndexEntries:(NSArray<NSDictionary *> *)entries {
    // Write cap: the index is one defaults value rewritten
    // whole; a restored/corrupted store must not grow it
    // without bound. The cap drops oldest unprotected
    // entries (protected designations are exempt); a
    // dropped entry only orphans its archive file
    // (listing is directory-authoritative, provenance
    // miss never deletes).
    NSMutableArray<NSDictionary *> *sanitized = [NSMutableArray arrayWithCapacity:entries.count];
    for (NSDictionary *entry in entries) {
        [sanitized addObject:LCUpdaterArchiveStoreSanitizedIndexEntry(entry, NO)];
    }
    NSArray<NSDictionary *> *capped =
        LCUpdaterArchiveStoreCappedIndexEntries(sanitized);
    [self.storage setObject:capped forKey:self.indexDefaultsKey];
    self.cachedIndexEntries = capped;
    self.cachedStoredIndex = capped;
    self.cachedIndexByFile = nil;
}

- (void)sanitizePersistedIndexEntries {
    NSArray *stored = LCUpdaterStorageArray(self.storage,
                                            self.indexDefaultsKey);
    if (!stored) {
        return;
    }
    NSArray<NSDictionary *> *sanitized =
        LCUpdaterArchiveStoreCappedIndexEntries(
            [self indexEntries]);
    if (![sanitized isEqualToArray:(NSArray *)stored]) {
        [self.storage setObject:sanitized forKey:self.indexDefaultsKey];
        self.cachedIndexEntries = sanitized;
        self.cachedStoredIndex = sanitized;
        self.cachedIndexByFile = nil;
    }
}

- (void)removeIndexEntryForFileName:(NSString *)fileName {
    if (![fileName isKindOfClass:[NSString class]] ||
        fileName.length == 0) {
        return;
    }
    NSMutableArray *kept = [NSMutableArray array];
    BOOL changed = NO;
    for (NSDictionary *entry in [self indexEntries]) {
        if (LCUpdaterIndexFileNameMatches(entry[@"file"], fileName)) {
            changed = YES;
        } else {
            [kept addObject:entry];
        }
    }
    if (changed) {
        [self setIndexEntries:kept];
    }
}

- (void)removeIndexEntriesForFileNames:(NSSet<NSString *> *)fileNames {
    if (!fileNames.count) {
        return;
    }
    NSMutableSet<NSString *> *lower = [NSMutableSet set];
    for (id name in fileNames) {
        if ([name isKindOfClass:[NSString class]] &&
            [(NSString *)name length]) {
            [lower addObject:LCUpdaterIndexFileNameKey((NSString *)name)];
        }
    }
    if (!lower.count) {
        return;
    }
    NSMutableArray *kept = [NSMutableArray array];
    BOOL changed = NO;
    for (NSDictionary *entry in [self indexEntries]) {
        id file = entry[@"file"];
        if ([file isKindOfClass:[NSString class]] &&
            [lower containsObject:LCUpdaterIndexFileNameKey((NSString *)file)]) {
            changed = YES;
        } else {
            [kept addObject:entry];
        }
    }
    if (changed) {
        [self setIndexEntries:kept];
    }
}

- (BOOL)updateIndexEntryForFileName:(NSString *)fileName
                             fields:(NSDictionary *)fields
                       removingKeys:(NSArray<NSString *> *)removingKeys {
    if (![fileName isKindOfClass:[NSString class]] ||
        fileName.length == 0) {
        return NO;
    }
    NSMutableArray<NSDictionary *> *next = [NSMutableArray array];
    BOOL found = NO;
    for (NSDictionary *old in [self indexEntries]) {
        id oldFile = old[@"file"];
        if (!found &&
            LCUpdaterIndexFileNameMatches(oldFile, fileName)) {
            NSMutableDictionary *merged = [old mutableCopy];
            // Provenance/declared/actual facts are commit-time
            // record, never metadata: this merge must not
            // rewrite or drop them (a caller passing a whole
            // entry dictionary could otherwise rebind the
            // slot to another source or forge its digest).
            // Backup designations, delete-pending, file
            // fingerprint and the actual-identity backfill
            // (actualBundleIdentifier/Version/Build, read from
            // the package itself) stay updatable.
            static NSSet<NSString *> *provenanceKeys;
            static dispatch_once_t once;
            dispatch_once(&once, ^{
                provenanceKeys = [NSSet setWithArray:@[
                    LCUpdaterArchiveIndexSchemaKey, @"appName",
                    @"bundleIdentifier", @"version",
                    @"canonicalSourceURL",
                    @"canonicalDownloadURL", @"downloadScheme",
                    @"declaredSize", @"size", @"declaredSHA256",
                    @"sha256", @"actualSize", @"actualSHA256",
                    @"sourceKey", @"declaredVersion",
                    @"declaredBuild", @"assetKey",
                    // Legacy URL aliases of the canonical
                    // fields: rewriting/removing them through
                    // metadata merge rebinds the slot just as
                    // surely as rewriting the canonical keys.
                    @"sourceURL", @"downloadURL", @"url",
                ]];
            });
            for (id key in removingKeys ?: @[]) {
                if ([key isKindOfClass:[NSString class]] &&
                    ![provenanceKeys containsObject:key]) {
                    [merged removeObjectForKey:key];
                }
            }
            for (id key in fields ?: @{}) {
                if ([key isKindOfClass:[NSString class]] &&
                    ![provenanceKeys containsObject:key] &&
                    fields[key]) {
                    merged[key] = fields[key];
                }
            }
            // The file identity itself is not updatable through here.
            merged[@"file"] = fileName;
            [next addObject:merged];
            found = YES;
        } else {
            [next addObject:old];
        }
    }
    if (!found) {
        return NO;
    }
    [self setIndexEntries:next];
    return YES;
}

- (void)putIndexEntry:(NSDictionary *)entry {
    // Caller-supplied entry: URL fields are fresh input.
    [self putIndexEntry:entry freshURLs:YES];
}

- (void)putIndexEntry:(NSDictionary *)entry freshURLs:(BOOL)freshURLs {
    if (![entry isKindOfClass:[NSDictionary class]]) {
        return;
    }
    id fileValue = entry[@"file"];
    if (![fileValue isKindOfClass:[NSString class]] ||
        [(NSString *)fileValue length] == 0 ||
        [(NSString *)fileValue length] >
            LCUpdaterArchiveIndexMaxFileLength) {
        // No file identity: never append (a nil entry crashed
        // addObject:, a file-less entry is unfindable junk).
        return;
    }
    NSString *file = (NSString *)fileValue;
    NSMutableArray *next = [NSMutableArray array];
    for (NSDictionary *old in [self indexEntries]) {
        if (!LCUpdaterIndexFileNameMatches(old[@"file"], file)) {
            [next addObject:old];
        }
    }
    [next addObject:LCUpdaterArchiveStoreSanitizedIndexEntry(
                        entry, freshURLs)];
    [self setIndexEntries:next];
}

- (nullable NSString *)SHA256OfContainedFileAtPath:(NSString *)path {
    if (!LCUpdaterPathIsContainedInDirectory(path, self.archiveDirectory, YES)) {
        return nil;
    }
    // Hash the exact inode opened no-follow UNDER the
    // bound root fd (component walk), then require that
    // inode to still be the leaf under the same parent
    // fd: opening by path let a parent-component swap
    // between the containment check and the open hash a
    // file outside the root and call it contained
    // (install TOCTOU).
    // Derive the relative components from canonical
    // spellings of BOTH root and path: either may be
    // spelled through a symlinked parent (e.g. /var ->
    // /private/var), and matching one spelling against
    // the other falsely rejected contained files. The
    // containment check above already proved the leaf
    // itself is not a symlink, so realpath(path) names
    // the same inode; the dirfd walk below re-proves
    // containment component by component.
    char canonicalRootBuffer[PATH_MAX];
    char canonicalPathBuffer[PATH_MAX];
    if (!realpath(
            self.archiveDirectory.fileSystemRepresentation,
            canonicalRootBuffer) ||
        !realpath(path.fileSystemRepresentation,
                  canonicalPathBuffer)) {
        return nil;
    }
    NSString *canonicalRoot =
        [NSString stringWithUTF8String:canonicalRootBuffer];
    NSString *canonicalPath =
        [NSString stringWithUTF8String:canonicalPathBuffer];
    NSString *rootPrefix =
        [canonicalRoot isEqualToString:@"/"]
            ? @"/"
            : [canonicalRoot stringByAppendingString:@"/"];
    if (![canonicalPath hasPrefix:rootPrefix]) {
        return nil;
    }
    NSArray<NSString *> *components =
        [[canonicalPath substringFromIndex:rootPrefix.length]
            componentsSeparatedByString:@"/"];
    if (!components.count) {
        return nil;
    }
    for (NSString *component in components) {
        if (!component.length ||
            [component isEqualToString:@"."] ||
            [component isEqualToString:@".."]) {
            return nil;
        }
    }
    int rootFd =
        LCUpdaterArchiveStoreOpenRootFD(self.archiveDirectory);
    if (rootFd < 0) {
        return nil;
    }
    int parentFd = rootFd;
    BOOL parentIsRoot = YES;
    for (NSUInteger i = 0; i + 1 < components.count; i++) {
        int nextFd = openat(parentFd,
            components[i].fileSystemRepresentation,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (nextFd < 0) {
            if (!parentIsRoot) { close(parentFd); }
            close(rootFd);
            return nil;
        }
        if (!parentIsRoot) { close(parentFd); }
        parentFd = nextFd;
        parentIsRoot = NO;
    }
    NSString *leafName = components.lastObject;
    int fd = openat(parentFd, leafName.fileSystemRepresentation,
                    O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        return nil;
    }
    struct stat info;
    memset(&info, 0, sizeof(info));
    NSString *sha = nil;
    if (fstat(fd, &info) == 0 && S_ISREG(info.st_mode) &&
        info.st_size > 0) {
        sha = LCSHA256HexOfFileDescriptor(fd);
    }
    struct stat leaf;
    memset(&leaf, 0, sizeof(leaf));
    BOOL stillLeaf = sha.length &&
        fstatat(parentFd, leafName.fileSystemRepresentation,
                &leaf, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(leaf.st_mode) &&
        leaf.st_dev == info.st_dev &&
        leaf.st_ino == info.st_ino &&
        leaf.st_size == info.st_size &&
        leaf.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec &&
        leaf.st_mtimespec.tv_nsec ==
            info.st_mtimespec.tv_nsec;
    close(fd);
    if (!parentIsRoot) { close(parentFd); }
    close(rootFd);
    return stillLeaf ? sha : nil;
}

/// Crash recovery for an interrupted commit: commit keeps
/// the old slot as `<slot>.<UUID>.commit-backup` (hardlink)
/// until the new index record lands. If the index already
/// describes the slot bytes, the commit landed and the
/// backup is residue. If the index still describes the
/// backup bytes, the rename outran the index: restore
/// the old slot so file and record agree again. No
/// index record (or a backup the index does not
/// describe) is ambiguous and is left alone.
- (void)recoverCommitBackupForSlot:(NSString *)slot {
    @synchronized (self) {
        [self recoverCommitBackupForSlotLocked:slot];
    }
}

- (void)recoverCommitBackupForSlotLocked:(NSString *)slot {
    [self recoverCommitBackupForSlotLocked:slot knownBackups:nil];
}

- (void)recoverCommitBackupForSlotLocked:(NSString *)slot
                            knownBackups:(NSArray<NSString *> *)knownBackups {
    if (!slot.length || !self.archiveDirectory.length) {
        return;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *prefix = [slot stringByAppendingString:@"."];
    NSMutableArray<NSString *> *backups = [NSMutableArray array];
    // recoverAll already enumerated the directory once;
    // re-enumerating per slot made many-residue launches
    // quadratic in directory size.
    for (NSString *name in knownBackups ?:
         [fm contentsOfDirectoryAtPath:self.archiveDirectory
                                 error:nil] ?: @[]) {
        if (![name hasPrefix:prefix] ||
            ![name hasSuffix:@".commit-backup"]) {
            continue;
        }
        NSString *middle = [name substringWithRange:NSMakeRange(
            prefix.length,
            name.length - prefix.length -
                @".commit-backup".length)];
        if ([[NSUUID alloc] initWithUUIDString:middle]) {
            [backups addObject:name];
        }
    }
    if (!backups.count) {
        return;
    }
    int rootFd =
        LCUpdaterArchiveStoreOpenRootFD(self.archiveDirectory);
    if (rootFd < 0) {
        return;
    }
    NSString *slotPath =
        [self.archiveDirectory stringByAppendingPathComponent:slot];
    NSDictionary *indexEntry = [self indexEntryForFileName:slot];
    NSString *indexSHA = LCUpdaterNormalizedDeclaredSHA256(
        indexEntry[@"actualSHA256"]);
    if (!indexSHA.length) {
        // Ambiguous by definition (see below): hashing the
        // slot and every backup proves nothing and, for
        // GB-scale residue left every launch, cost a full
        // read of each file on every launch.
        close(rootFd);
        return;
    }
    NSNumber *indexSize =
        [indexEntry[@"actualSize"] isKindOfClass:[NSNumber class]]
            ? indexEntry[@"actualSize"] : nil;
    int64_t indexedSize = indexSize.longLongValue;
    // Size prefilter: a slot/backup whose size differs
    // from the indexed size cannot be the indexed bytes,
    // so skip its full-file hash.
    struct stat slotInfo;
    memset(&slotInfo, 0, sizeof(slotInfo));
    BOOL slotSizeMatches = indexedSize <= 0 ||
        (fstatat(rootFd, slot.fileSystemRepresentation,
                 &slotInfo, AT_SYMLINK_NOFOLLOW) == 0 &&
         S_ISREG(slotInfo.st_mode) &&
         (int64_t)slotInfo.st_size == indexedSize);
    NSString *slotSHA = slotSizeMatches
        ? [self SHA256OfContainedFileAtPath:slotPath] : nil;
    // Snapshot BEFORE the loop: a restore below makes the
    // slot match the index, and judging later backups
    // against that new state reclassifies every remaining
    // backup as landed-commit residue and deletes it —
    // multi-backup recovery must touch only the indexed
    // backup. Residue cleanup applies only when the slot
    // already matched on entry.
    BOOL slotMatchedIndexOnEntry = indexSHA.length &&
        slotSHA.length &&
        [slotSHA caseInsensitiveCompare:indexSHA] ==
            NSOrderedSame;
    for (NSString *name in backups) {
        NSString *backupPath = [self.archiveDirectory
            stringByAppendingPathComponent:name];
        struct stat backupInfo;
        if (fstatat(rootFd, name.fileSystemRepresentation,
                    &backupInfo, AT_SYMLINK_NOFOLLOW) != 0 ||
            !S_ISREG(backupInfo.st_mode)) {
            continue;
        }
        if (slotMatchedIndexOnEntry) {
            // Commit landed; only backup cleanup was lost.
            struct stat now;
            if (fstatat(rootFd, name.fileSystemRepresentation,
                        &now, AT_SYMLINK_NOFOLLOW) == 0 &&
                now.st_dev == backupInfo.st_dev &&
                now.st_ino == backupInfo.st_ino) {
                unlinkat(rootFd, name.fileSystemRepresentation, 0);
                LCUpdaterArchiveStoreSyncFD(rootFd);
            }
            continue;
        }
        NSString *backupSHA = (indexedSize <= 0 ||
                (int64_t)backupInfo.st_size == indexedSize)
            ? [self SHA256OfContainedFileAtPath:backupPath]
            : nil;
        // Restore ONLY the backup the index describes.
        // A missing index SHA proves nothing about which
        // backup (if any) belongs in the slot: restoring
        // an arbitrary one overwrote a newer complete
        // slot, and several backups overwrote each other
        // in enumeration order. Ambiguous residue is left
        // alone, as the header promises.
        BOOL backupIsIndexed = indexSHA.length &&
            backupSHA.length &&
            [backupSHA caseInsensitiveCompare:indexSHA] ==
                NSOrderedSame;
        if (!backupIsIndexed) {
            continue;
        }
        // The hashed inode must still be the backup leaf
        // immediately before the rename it authorizes.
        struct stat now;
        memset(&now, 0, sizeof(now));
        if (fstatat(rootFd, name.fileSystemRepresentation,
                    &now, AT_SYMLINK_NOFOLLOW) != 0 ||
            !S_ISREG(now.st_mode) ||
            now.st_dev != backupInfo.st_dev ||
            now.st_ino != backupInfo.st_ino ||
            now.st_size != backupInfo.st_size ||
            now.st_mtimespec.tv_sec !=
                backupInfo.st_mtimespec.tv_sec ||
            now.st_mtimespec.tv_nsec !=
                backupInfo.st_mtimespec.tv_nsec) {
            continue;
        }
        if (renameat(rootFd, name.fileSystemRepresentation,
                     rootFd, slot.fileSystemRepresentation) == 0) {
            LCUpdaterArchiveStoreSyncFD(rootFd);
            NSLog(@"LCAppUpdater archive commit recovered: %@",
                  slot);
            // One indexed backup restored: stop. Remaining
            // backups are not this recovery's to judge —
            // continuing would delete or overwrite with
            // them now that the slot matches the index.
            break;
        }
    }
    close(rootFd);
}

- (void)recoverAllCommitBackups {
    @synchronized (self) {
        if (!self.archiveDirectory.length) {
            return;
        }
        // Distinct slots with residue, from the same
        // `<slot>.<UUID>.commit-backup` naming the per-slot
        // recovery recognizes. Per-slot recovery decides
        // restore vs residue-delete vs leave-ambiguous;
        // this only makes sure every slot gets judged once
        // at launch instead of leaking until its next
        // lookup/commit (route-A part2 m3).
        NSMutableDictionary<NSString *,
            NSMutableArray<NSString *> *> *backupsBySlot =
            [NSMutableDictionary dictionary];
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *name in
             [fm contentsOfDirectoryAtPath:self.archiveDirectory
                                     error:nil] ?: @[]) {
            if (![name hasSuffix:@".commit-backup"]) {
                continue;
            }
            NSString *stem = [name substringToIndex:
                name.length - @".commit-backup".length];
            NSRange dot = [stem rangeOfString:@"."
                                      options:NSBackwardsSearch];
            if (dot.location == NSNotFound || dot.location == 0) {
                continue;
            }
            NSString *uuid = [stem substringFromIndex:
                dot.location + 1];
            if ([[NSUUID alloc] initWithUUIDString:uuid]) {
                NSString *slot =
                    [stem substringToIndex:dot.location];
                NSMutableArray<NSString *> *names =
                    backupsBySlot[slot];
                if (!names) {
                    names = [NSMutableArray array];
                    backupsBySlot[slot] = names;
                }
                [names addObject:name];
            }
        }
        for (NSString *slot in backupsBySlot) {
            [self recoverCommitBackupForSlotLocked:slot
                                      knownBackups:
                                          backupsBySlot[slot]];
        }
    }
}

- (LCUpdaterArchiveLookupResult *)lookupReusableArchiveForIdentity:(LCUpdaterArchiveIdentity *)identity
                                                      expectedSize:(NSNumber *)expectedSize
                                                    expectedSHA256:(NSString *)expectedSHA256 {
    return [self lookupReusableArchiveForIdentity:identity
                                     expectedSize:expectedSize
                                   expectedSHA256:expectedSHA256
                                      hashContent:YES];
}

- (LCUpdaterArchiveLookupResult *)
    lookupReusableArchiveForIdentity:(LCUpdaterArchiveIdentity *)identity
                        expectedSize:(NSNumber *)expectedSize
                      expectedSHA256:(NSString *)expectedSHA256
                         hashContent:(BOOL)hashContent {
    LCUpdaterArchiveLookupResult *result = [[LCUpdaterArchiveLookupResult alloc] init];
    result.status = LCUpdaterArchiveStoreLookupMiss;
    result.provenanceMatch = LCUpdaterArchiveProvenanceMatchMalformed;
    if (!identity.isValid || self.archiveDirectory.length == 0) {
        return result;
    }
    NSString *slot = [identity slotFileName];
    if (slot.length == 0) {
        return result;
    }
    [self recoverCommitBackupForSlot:slot];
    NSDictionary *rawRecord = [self indexEntryForFileName:slot];
    LCUpdaterArchiveProvenanceMatch match =
        LCUpdaterCompareArchiveRecord(rawRecord, identity, slot);
    result.provenanceMatch = match;
    if (match != LCUpdaterArchiveProvenanceMatchExact) {
        return result;
    }
    LCUpdaterArchiveRecord *record = LCUpdaterArchiveRecordFromDictionary(rawRecord);
    if (!record) {
        return result;
    }
    result.record = record;
    NSString *path = [self.archiveDirectory stringByAppendingPathComponent:slot];
    if (!LCUpdaterPathIsContainedInDirectory(path, self.archiveDirectory, YES)) {
        result.status = LCUpdaterArchiveStoreLookupUnsafePath;
        return result;
    }
    struct stat info;
    if (lstat(path.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode)) {
        result.status = LCUpdaterArchiveStoreLookupUnsafePath;
        return result;
    }
    if (info.st_size <= 0 || info.st_size != record.actualSize.longLongValue) {
        result.status = LCUpdaterArchiveStoreLookupContentConflict;
        return result;
    }
    // Declared size is advisory only (may be rounded/approximate):
    // a declared-vs-actual size difference never conflicts reuse;
    // the confirm sheet warns. Recorded actual size vs the file
    // above, and SHA-256 below, stay strict integrity checks.
    if (record.declaredSHA256.length &&
        [record.declaredSHA256 caseInsensitiveCompare:record.actualSHA256] != NSOrderedSame) {
        result.status = LCUpdaterArchiveStoreLookupContentConflict;
        return result;
    }
    // A changed trusted digest declaration conflicts with the
    // recorded facts; a changed declared size does not (advisory,
    // warned at confirm). A present-but-malformed declaration
    // (0/float size, bad hex) conflicts too: it must not
    // silently disable the verification it claims to carry.
    if (LCUpdaterDeclaredSizeIsMalformed(expectedSize) ||
        LCUpdaterDeclaredSHA256IsMalformed(expectedSHA256)) {
        result.status = LCUpdaterArchiveStoreLookupContentConflict;
        return result;
    }
    NSString *normalizedExpectedSHA = LCUpdaterNormalizedDeclaredSHA256(expectedSHA256);
    if (normalizedExpectedSHA.length &&
        [normalizedExpectedSHA caseInsensitiveCompare:record.actualSHA256] != NSOrderedSame) {
        result.status = LCUpdaterArchiveStoreLookupContentConflict;
        return result;
    }
    // Reusable means the bytes on disk still are the recorded
    // bytes: size alone let a same-size replacement/corruption
    // reuse (and install) under the recorded digest. Hash the
    // actual file before offering it (global review
    // 2026-12-26). verifyQueued passes hashContent:NO and
    // hashes once itself, so the queued path does not hash
    // the whole archive twice back to back.
    if (hashContent) {
        NSString *actualSHA = [self SHA256OfContainedFileAtPath:path];
        if (!actualSHA.length ||
            [actualSHA caseInsensitiveCompare:record.actualSHA256] !=
                NSOrderedSame) {
            result.status = LCUpdaterArchiveStoreLookupContentConflict;
            return result;
        }
    }
    result.status = LCUpdaterArchiveStoreLookupReusable;
    result.fileURL = [NSURL fileURLWithPath:path];
    return result;
}

- (BOOL)verifyQueuedArchiveForIdentity:(LCUpdaterArchiveIdentity *)identity
                          expectedSize:(NSNumber *)expectedSize
                        expectedSHA256:(NSString *)expectedSHA256
                              fileURL:(NSURL **)outFileURL
                                error:(NSError **)error {
    if (error) {
        *error = nil;
    }
    if (outFileURL) {
        *outFileURL = nil;
    }
    LCUpdaterArchiveLookupResult *lookup =
        [self lookupReusableArchiveForIdentity:identity
                                  expectedSize:expectedSize
                                expectedSHA256:expectedSHA256
                                   hashContent:NO];
    if (lookup.status != LCUpdaterArchiveStoreLookupReusable || !lookup.fileURL) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"archive provenance miss");
        }
        return NO;
    }
    NSString *sha = [self SHA256OfContainedFileAtPath:lookup.fileURL.path];
    if (!sha || [sha caseInsensitiveCompare:lookup.record.actualSHA256] != NSOrderedSame) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"archive content no longer matches its recorded digest");
        }
        return NO;
    }
    if (outFileURL) {
        *outFileURL = lookup.fileURL;
    }
    return YES;
}

- (BOOL)commitStagedFileAtPath:(NSString *)stagedPath
                      identity:(LCUpdaterArchiveIdentity *)identity
                  declaredSize:(NSNumber *)declaredSize
                declaredSHA256:(NSString *)declaredSHA256
                     finalURL:(NSURL **)outFinalURL
                        error:(NSError **)error {
    return [self commitStagedFileAtPath:stagedPath
                               identity:identity
                           declaredSize:declaredSize
                         declaredSHA256:declaredSHA256
                          abortChecker:nil
                               finalURL:outFinalURL
                                  error:error];
}

- (BOOL)commitStagedFileAtPath:(NSString *)stagedPath
                      identity:(LCUpdaterArchiveIdentity *)identity
                  declaredSize:(NSNumber *)declaredSize
                declaredSHA256:(NSString *)declaredSHA256
                 abortChecker:(BOOL (^)(void))abortChecker
                     finalURL:(NSURL **)outFinalURL
                        error:(NSError **)error {
    // Serialized with commit-backup recovery: recovery
    // judging a live commit's backup would delete it
    // (pre-rename) or restore over it (post-rename).
    @synchronized (self) {
        return [self commitStagedFileAtPathLocked:stagedPath
                                         identity:identity
                                     declaredSize:declaredSize
                                   declaredSHA256:declaredSHA256
                                    abortChecker:abortChecker
                                        finalURL:outFinalURL
                                           error:error];
    }
}

- (BOOL)commitStagedFileAtPathLocked:(NSString *)stagedPath
                            identity:(LCUpdaterArchiveIdentity *)identity
                        declaredSize:(NSNumber *)declaredSize
                      declaredSHA256:(NSString *)declaredSHA256
                       abortChecker:(BOOL (^)(void))abortChecker
                           finalURL:(NSURL **)outFinalURL
                              error:(NSError **)error {
    if (error) {
        *error = nil;
    }
    if (outFinalURL) {
        *outFinalURL = nil;
    }
    if (!identity.isValid) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"invalid archive identity");
        }
        return NO;
    }
    NSString *slot = [identity slotFileName];
    if (slot.length == 0 ||
        !LCUpdaterPathIsContainedInDirectory(stagedPath, self.archiveDirectory, YES)) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"staging file is outside the archive root or is not a regular file");
        }
        return NO;
    }
    // Publish by descriptor, not by path: hash the exact
    // inode opened here, recheck that inode still names
    // the staged leaf immediately before renameat, and
    // verify the destination inode after. Hashing by path
    // then renaming by path published whatever a swap
    // put at the staged path in between, under the
    // verified record. All steps run on directory fds
    // (canonical root fd + no-follow component walk), so
    // a swapped path component cannot redirect the
    // commit either.
    NSString *standardRoot =
        self.archiveDirectory.stringByStandardizingPath;
    NSString *standardStaged =
        stagedPath.stringByStandardizingPath;
    NSString *rootPrefix =
        [standardRoot stringByAppendingString:@"/"];
    if (![standardStaged hasPrefix:rootPrefix]) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"staging file is outside the archive root or is not a regular file");
        }
        return NO;
    }
    NSArray<NSString *> *components =
        [[standardStaged substringFromIndex:rootPrefix.length]
            componentsSeparatedByString:@"/"];
    int rootFd =
        LCUpdaterArchiveStoreOpenRootFD(self.archiveDirectory);
    if (rootFd < 0 || components.count == 0) {
        if (rootFd >= 0) { close(rootFd); }
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"archive root is unsafe");
        }
        return NO;
    }
    int parentFd = rootFd;
    BOOL parentIsRoot = YES;
    for (NSUInteger i = 0; i + 1 < components.count; i++) {
        int nextFd = openat(parentFd,
            components[i].fileSystemRepresentation,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (nextFd < 0) {
            if (!parentIsRoot) { close(parentFd); }
            close(rootFd);
            if (error) {
                *error = LCUpdaterArchiveStoreError(@"staging file is outside the archive root or is not a regular file");
            }
            return NO;
        }
        if (!parentIsRoot) { close(parentFd); }
        parentFd = nextFd;
        parentIsRoot = NO;
    }
    NSString *leaf = components.lastObject;
    int stagedFd = leaf.length
        ? openat(parentFd, leaf.fileSystemRepresentation,
                 O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        : -1;
    struct stat info;
    memset(&info, 0, sizeof(info));
    if (stagedFd < 0 || fstat(stagedFd, &info) != 0 ||
        !S_ISREG(info.st_mode) || info.st_size <= 0) {
        if (stagedFd >= 0) { close(stagedFd); }
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"staged archive is empty or unsafe");
        }
        return NO;
    }
    int64_t actualSize = (int64_t)info.st_size;
    NSNumber *normalizedDeclaredSize = LCUpdaterNormalizedDeclaredSize(declaredSize);
    NSString *normalizedDeclaredSHA = LCUpdaterNormalizedDeclaredSHA256(declaredSHA256);
    if (LCUpdaterDeclaredSizeIsMalformed(declaredSize) ||
        LCUpdaterDeclaredSHA256IsMalformed(declaredSHA256)) {
        // Present-but-malformed declared facts fail closed:
        // archiving with the digest silently dropped would
        // publish unverified bytes as a verified slot.
        close(stagedFd);
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreSHAError(@"declared archive metadata is malformed");
        }
        return NO;
    }
    // Declared size mismatch alone never rejects the archive; it
    // is recorded as declared and warned about at confirm.
    // Declared SHA-256 below stays a hard integrity check.
    NSString *actualSHA = LCSHA256HexOfFileDescriptor(stagedFd);
    // The hashed inode must still be the staged leaf: a
    // swap during hashing leaves the verified bytes
    // unlinked and different bytes at the leaf.
    struct stat leafStat;
    memset(&leafStat, 0, sizeof(leafStat));
    BOOL leafIsHashed = actualSHA.length &&
        fstatat(parentFd, leaf.fileSystemRepresentation,
                &leafStat, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(leafStat.st_mode) &&
        leafStat.st_dev == info.st_dev &&
        leafStat.st_ino == info.st_ino &&
        leafStat.st_size == info.st_size &&
        leafStat.st_mtimespec.tv_sec ==
            info.st_mtimespec.tv_sec &&
        leafStat.st_mtimespec.tv_nsec ==
            info.st_mtimespec.tv_nsec;
    // Post-hash baseline for the final recheck: ctime is
    // compared against this, not the pre-hash stat (the
    // hash read itself may move atime/ctime). Any write or
    // utimens mtime-reset after this point moves ctime.
    struct stat hashedStat = leafStat;
    // The staged bytes must be durable before the rename
    // publishes them: a crash after rename + index write
    // otherwise leaves a slot whose recorded SHA names
    // bytes that never reached disk (zero-filled or
    // truncated on recovery, yet indexed as verified).
    BOOL stagedSynced = leafIsHashed &&
        LCUpdaterArchiveStoreSyncFD(stagedFd);
    close(stagedFd);
    if (leafIsHashed && !stagedSynced) {
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(
                @"staged archive could not be synced to disk");
        }
        return NO;
    }
    if (!leafIsHashed) {
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(actualSHA.length
                ? @"staged archive changed while being verified"
                : @"unable to hash the staged archive");
        }
        return NO;
    }
    if (normalizedDeclaredSHA.length &&
        [normalizedDeclaredSHA caseInsensitiveCompare:actualSHA] != NSOrderedSame) {
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreSHAError(@"archive SHA-256 does not match the declared digest");
        }
        return NO;
    }
    // Abort checkpoint 1 (route-A part2 M1): a cancel that
    // landed during the staged hash stops here, before the
    // protection check (which may mutate stale index state)
    // and before anything is published. The previous slot
    // archive and its record are untouched.
    if (abortChecker && abortChecker()) {
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreCancelledError();
        }
        return NO;
    }
    NSString *destination = [self.archiveDirectory stringByAppendingPathComponent:slot];
    if (self.destinationProtectionChecker &&
        self.destinationProtectionChecker(destination)) {
        // An unexpired install handoff may still be reading this exact
        // file, and keep-0 reconciliation may auto-delete this path.
        // Refuse without touching the archive or its index record.
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = [NSError errorWithDomain:LCUpdaterArchiveStoreErrorDomain
                                         code:LCUpdaterArchiveStoreErrorDestinationProtected
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         @"archive destination is protected by a pending install"}];
        }
        return NO;
    }
    // Already under @synchronized (self) via the commit
    // wrapper; call the Locked variant directly.
    [self recoverCommitBackupForSlotLocked:slot];
    struct stat existing;
    memset(&existing, 0, sizeof(existing));
    BOOL existingIsFile =
        fstatat(rootFd, slot.fileSystemRepresentation,
                &existing, AT_SYMLINK_NOFOLLOW) == 0;
    if (existingIsFile && !S_ISREG(existing.st_mode)) {
        // A symlink/directory planted at the slot: rename
        // would replace the entry itself, but refuse
        // rather than publish over a planted entry.
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"archive destination is unsafe");
        }
        return NO;
    }
    // Final recheck on the parent fd, immediately before
    // the rename it authorizes: same inode AND same
    // size/mtime/ctime as the hashed file (inode alone let
    // a same-size in-place tamper publish bytes whose SHA
    // no longer matched the record).
    memset(&leafStat, 0, sizeof(leafStat));
    if (fstatat(parentFd, leaf.fileSystemRepresentation,
                &leafStat, AT_SYMLINK_NOFOLLOW) != 0 ||
        !S_ISREG(leafStat.st_mode) ||
        leafStat.st_dev != hashedStat.st_dev ||
        leafStat.st_ino != hashedStat.st_ino ||
        leafStat.st_size != hashedStat.st_size ||
        leafStat.st_mtimespec.tv_sec !=
            hashedStat.st_mtimespec.tv_sec ||
        leafStat.st_mtimespec.tv_nsec !=
            hashedStat.st_mtimespec.tv_nsec ||
        leafStat.st_ctimespec.tv_sec !=
            hashedStat.st_ctimespec.tv_sec ||
        leafStat.st_ctimespec.tv_nsec !=
            hashedStat.st_ctimespec.tv_nsec) {
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"staged archive changed while being verified");
        }
        return NO;
    }
    // Atomicity: rename-over destroys the old slot before
    // the index record lands, so any failure after it
    // (verify, directory sync, index write, crash) lost
    // the previously archived IPA. Hardlink the old slot
    // aside first and keep it until the new record is
    // proven landed; recoverCommitBackupForSlot: settles
    // a crash in between. No backup, no publish.
    NSDictionary *oldIndexEntry =
        [self indexEntryForFileName:slot];
    NSString *commitBackupName = nil;
    if (existingIsFile) {
        commitBackupName = [NSString stringWithFormat:
            @"%@.%@.commit-backup", slot,
            NSUUID.UUID.UUIDString];
        if (linkat(rootFd, slot.fileSystemRepresentation,
                   rootFd, commitBackupName.fileSystemRepresentation,
                   0) != 0 ||
            !LCUpdaterArchiveStoreSyncFD(rootFd)) {
            unlinkat(rootFd,
                     commitBackupName.fileSystemRepresentation, 0);
            if (!parentIsRoot) { close(parentFd); }
            close(rootFd);
            if (error) {
                *error = LCUpdaterArchiveStoreError(
                    @"archive commit could not preserve the previous archive");
            }
            return NO;
        }
    }
    // Restore helper for every post-rename failure: put the
    // old slot back (or drop the new one when there was no
    // old), sync, and optionally restore the old record.
    BOOL (^restorePreviousSlot)(BOOL) = ^BOOL(BOOL restoreIndex) {
        BOOL restored = YES;
        if (commitBackupName.length) {
            restored = renameat(
                rootFd, commitBackupName.fileSystemRepresentation,
                rootFd, slot.fileSystemRepresentation) == 0;
        } else {
            struct stat current;
            memset(&current, 0, sizeof(current));
            if (fstatat(rootFd, slot.fileSystemRepresentation,
                        &current, AT_SYMLINK_NOFOLLOW) == 0 &&
                current.st_dev == info.st_dev &&
                current.st_ino == info.st_ino) {
                restored = unlinkat(
                    rootFd, slot.fileSystemRepresentation, 0) == 0;
            }
        }
        if (restored) {
            restored = LCUpdaterArchiveStoreSyncFD(rootFd);
        }
        if (restoreIndex) {
            if (oldIndexEntry) {
                [self putIndexEntry:oldIndexEntry freshURLs:NO];
            } else {
                [self removeIndexEntryForFileName:slot];
            }
        }
        return restored;
    };
    if (renameat(parentFd, leaf.fileSystemRepresentation,
                 rootFd, slot.fileSystemRepresentation) != 0) {
        int savedErrno = errno;
        if (commitBackupName.length) {
            unlinkat(rootFd,
                     commitBackupName.fileSystemRepresentation, 0);
            LCUpdaterArchiveStoreSyncFD(rootFd);
        }
        if (!parentIsRoot) { close(parentFd); }
        close(rootFd);
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:savedErrno userInfo:nil];
        }
        return NO;
    }
    // Sync the source directory so the staged name's
    // removal is durable with the rename; the destination
    // directory is synced below, before indexing. A failed
    // directory sync is a failed commit, not a footnote:
    // the rename may not survive power loss while the
    // index record does.
    BOOL parentSynced = YES;
    if (!parentIsRoot) {
        parentSynced = LCUpdaterArchiveStoreSyncFD(parentFd);
        close(parentFd);
    }
    if (!parentSynced) {
        restorePreviousSlot(NO);
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(
                @"archive directory could not be synced to disk");
        }
        return NO;
    }
    // The published entry must be the hashed inode. If a
    // swap landed between the recheck and the rename,
    // trash the published entry (only while it is still
    // that same mismatched inode) instead of leaving
    // unverified bytes at the slot with no index record.
    struct stat published;
    memset(&published, 0, sizeof(published));
    BOOL publishedIsHashed =
        fstatat(rootFd, slot.fileSystemRepresentation,
                &published, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(published.st_mode) &&
        published.st_dev == info.st_dev &&
        published.st_ino == info.st_ino &&
        published.st_size == info.st_size &&
        // Rename preserves mtime (ctime changes, so it
        // cannot be checked here): a same-size in-place
        // tamper after hashing moves mtime and must not
        // publish under the hashed record.
        published.st_mtimespec.tv_sec ==
            hashedStat.st_mtimespec.tv_sec &&
        published.st_mtimespec.tv_nsec ==
            hashedStat.st_mtimespec.tv_nsec;
    if (!publishedIsHashed) {
        restorePreviousSlot(NO);
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"published archive failed verification and was discarded");
        }
        return NO;
    }
    // Rehash the published inode before indexing it. The
    // ctime baseline above is taken after the staged hash,
    // so a same-size in-place tamper during hashing with
    // mtime reset afterwards moved ctime before the baseline
    // was captured and passed every stat check while the
    // published bytes no longer matched the hashed record.
    // Only the bytes themselves settle it.
    int publishedFd = openat(rootFd,
        slot.fileSystemRepresentation,
        O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    struct stat publishedFdStat;
    memset(&publishedFdStat, 0, sizeof(publishedFdStat));
    NSString *publishedSHA = nil;
    if (publishedFd >= 0 &&
        fstat(publishedFd, &publishedFdStat) == 0 &&
        S_ISREG(publishedFdStat.st_mode) &&
        publishedFdStat.st_dev == info.st_dev &&
        publishedFdStat.st_ino == info.st_ino &&
        publishedFdStat.st_size == info.st_size) {
        publishedSHA = LCSHA256HexOfFileDescriptor(publishedFd);
    }
    struct stat publishedAfter;
    memset(&publishedAfter, 0, sizeof(publishedAfter));
    BOOL publishedStillHashed = publishedSHA.length &&
        [publishedSHA caseInsensitiveCompare:actualSHA] ==
            NSOrderedSame &&
        fstatat(rootFd, slot.fileSystemRepresentation,
                &publishedAfter, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(publishedAfter.st_mode) &&
        publishedAfter.st_dev == info.st_dev &&
        publishedAfter.st_ino == info.st_ino &&
        publishedAfter.st_size == info.st_size &&
        publishedAfter.st_mtimespec.tv_sec ==
            hashedStat.st_mtimespec.tv_sec &&
        publishedAfter.st_mtimespec.tv_nsec ==
            hashedStat.st_mtimespec.tv_nsec;
    if (publishedFd >= 0) { close(publishedFd); }
    // Directory sync is mandatory before indexing: a record
    // that survives power loss naming a rename that did
    // not is a verified index entry for vanished bytes.
    BOOL rootSynced = publishedStillHashed &&
        LCUpdaterArchiveStoreSyncFD(rootFd);
    if (!publishedStillHashed || !rootSynced) {
        restorePreviousSlot(NO);
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(publishedStillHashed
                ? @"archive directory could not be synced to disk"
                : @"published archive failed verification and was discarded");
        }
        return NO;
    }
    LCUpdaterArchiveRecord *record = [[LCUpdaterArchiveRecord alloc] init];
    record.schemaVersion = LCUpdaterArchiveProvenanceSchemaVersion;
    record.file = slot;
    record.appName = identity.appName;
    record.bundleIdentifier = identity.bundleIdentifier;
    record.version = identity.version;
    record.canonicalSourceURL = identity.canonicalSourceURL;
    record.canonicalDownloadURL = identity.canonicalDownloadURL;
    record.downloadScheme = identity.downloadScheme;
    record.declaredSize = normalizedDeclaredSize;
    record.declaredSHA256 = normalizedDeclaredSHA;
    record.actualSize = @(actualSize);
    record.actualSHA256 = actualSHA;
    // Alias-recording metadata rides into the index so a later
    // Downloads reinstall of this archive can record the
    // declared -> actual alias for its source/asset.
    record.sourceKey = identity.sourceKey;
    record.declaredVersion = identity.declaredVersion;
    record.declaredBuild = identity.declaredBuild;
    record.assetKey = identity.assetKey.length
        ? identity.assetKey : identity.canonicalDownloadURL;
    // Actual internal identity read from the staged package:
    // backup/rollback selection compares this against the
    // installed app, never the declared tag (#32).
    record.actualBundleIdentifier =
        identity.actualBundleIdentifier;
    record.actualVersion = identity.actualVersion;
    record.actualBuild = identity.actualBuild;
    NSMutableDictionary *recordEntry =
        [[record dictionaryValue] mutableCopy];
    // Carry the previous record's backup-designation state
    // into the replacement record: putIndexEntry replaces
    // the whole entry, so a same-slot re-download silently
    // dropped the designation protecting this archive as a
    // pre-update backup (route-A part2 M1). Delete-pending
    // is deliberately NOT carried: an explicit re-download
    // supersedes the owed delete of the old copy. (The
    // abort-restore path below restores the old record
    // whole, delete-pending included.)
    // Carry only when the replacement is the same app: a
    // designation inherited by a different bundle's bytes
    // protects (and would roll back to) the wrong app.
    // Same bundle, different version still carries — the
    // old bytes are gone either way, and the designation
    // at least keeps the slot from pruning.
    NSString *oldActualBundle =
        [oldIndexEntry[@"actualBundleIdentifier"]
            isKindOfClass:[NSString class]]
            ? oldIndexEntry[@"actualBundleIdentifier"] : nil;
    BOOL sameActualBundle = !oldActualBundle.length ||
        !identity.actualBundleIdentifier.length ||
        [oldActualBundle caseInsensitiveCompare:
            identity.actualBundleIdentifier] == NSOrderedSame;
    if (oldIndexEntry && sameActualBundle &&
        LCUpdaterArchiveIndexEntryIsProtected(oldIndexEntry)) {
        for (NSString *field in @[
                 @"preUpdateBackup",
                 @"preUpdateBackupDesignations",
                 @"preUpdateBackupForVersion",
                 @"preUpdateBackupForBuild",
                 @"preUpdateBackupUpdateFile",
                 @"preUpdateBackupSince",
                 @"preUpdateBackupHandoffDate"]) {
            if (!recordEntry[field] && oldIndexEntry[field]) {
                recordEntry[field] = oldIndexEntry[field];
            }
        }
    }
    [self putIndexEntry:recordEntry freshURLs:NO];
    // Rename-then-index is not atomic (defaults has no
    // transaction with the filesystem): prove the record
    // landed for these exact bytes, or roll the published
    // file back instead of leaving an unindexed slot the
    // next lookup treats as a provenance miss and the next
    // download overwrites blind.
    NSDictionary *landed = [self indexEntryForFileName:slot];
    NSString *landedSHA =
        LCUpdaterNormalizedDeclaredSHA256(landed[@"actualSHA256"]);
    if (!landedSHA.length ||
        [landedSHA caseInsensitiveCompare:actualSHA] !=
            NSOrderedSame) {
        restorePreviousSlot(YES);
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreError(
                @"archive index write did not land; commit rolled back");
        }
        return NO;
    }
    // Abort checkpoint 2 (route-A part2 M1): a cancel that
    // landed during the publish/re-hash/index window rolls
    // back to the exact previous slot bytes and record
    // while the commit-backup hardlink still exists.
    // Deleting the destination here (the old caller-side
    // rollback) destroyed the pre-existing archive too.
    if (abortChecker && abortChecker()) {
        if (!restorePreviousSlot(YES) &&
            !restorePreviousSlot(YES)) {
            NSLog(@"LCAppUpdater archive commit abort "
                  @"restore incomplete: %@", slot);
            // Slot may still hold the new bytes while the
            // index was restored to the old record: scan
            // metadata then describes bytes that are gone.
            // If the slot is still the published inode,
            // re-land the new record so index and bytes
            // agree (designation carry included) until
            // recovery/next commit settles the backup.
            struct stat current;
            memset(&current, 0, sizeof(current));
            if (fstatat(rootFd, slot.fileSystemRepresentation,
                        &current, AT_SYMLINK_NOFOLLOW) == 0 &&
                current.st_dev == info.st_dev &&
                current.st_ino == info.st_ino) {
                [self putIndexEntry:recordEntry freshURLs:NO];
            }
        }
        close(rootFd);
        if (error) {
            *error = LCUpdaterArchiveStoreCancelledError();
        }
        return NO;
    }
    // Record landed for these bytes: the old slot backup
    // can go. Cleanup failure only leaves residue the
    // recovery pass deletes (index already matches slot).
    if (commitBackupName.length) {
        if (unlinkat(rootFd,
                     commitBackupName.fileSystemRepresentation,
                     0) != 0 ||
            !LCUpdaterArchiveStoreSyncFD(rootFd)) {
            NSLog(@"LCAppUpdater archive commit backup cleanup "
                  @"deferred: %@", slot);
        }
    }
    close(rootFd);
    if (outFinalURL) {
        *outFinalURL = [NSURL fileURLWithPath:destination];
    }
    return YES;
}

- (BOOL)verifyExplicitArchiveAtPath:(NSString *)path
                       expectedSize:(NSNumber *)expectedSize
                     expectedSHA256:(NSString *)expectedSHA256
                              error:(NSError **)error {
    if (error) {
        *error = nil;
    }
    if (!LCUpdaterPathIsContainedInDirectory(path, self.archiveDirectory, YES)) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"selected archive is outside the archive root or unsafe");
        }
        return NO;
    }
    struct stat info;
    if (lstat(path.fileSystemRepresentation, &info) != 0 || !S_ISREG(info.st_mode) || info.st_size <= 0) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"selected archive is missing or unsafe");
        }
        return NO;
    }
    // Explicit-archive verification compares against the recorded
    // actual size/digest (Downloads install integrity), not a
    // source declaration, so both stay strict here.
    NSNumber *normalizedExpectedSize = LCUpdaterNormalizedDeclaredSize(expectedSize);
    NSString *normalizedExpectedSHA = LCUpdaterNormalizedDeclaredSHA256(expectedSHA256);
    if (LCUpdaterDeclaredSizeIsMalformed(expectedSize) ||
        LCUpdaterDeclaredSHA256IsMalformed(expectedSHA256)) {
        if (error) {
            *error = LCUpdaterArchiveStoreSHAError(@"selected archive metadata is malformed");
        }
        return NO;
    }
    if (normalizedExpectedSize &&
        normalizedExpectedSize.longLongValue != info.st_size) {
        if (error) {
            *error = LCUpdaterArchiveStoreError(@"selected archive size does not match");
        }
        return NO;
    }
    if (normalizedExpectedSHA.length) {
        NSString *sha = [self SHA256OfContainedFileAtPath:path];
        if (!sha || [sha caseInsensitiveCompare:normalizedExpectedSHA] != NSOrderedSame) {
            if (error) {
                *error = LCUpdaterArchiveStoreSHAError(@"selected archive SHA-256 does not match");
            }
            return NO;
        }
    }
    return YES;
}
@end
